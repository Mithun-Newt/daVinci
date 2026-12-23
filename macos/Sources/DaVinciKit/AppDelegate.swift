import AppKit
import CDavinci
import Darwin
import TerminalView

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate,
    ObservableObject
{
    private var window: NSWindow?
    private var settingsWindowController: SettingsWindowController?
    private var aboutWindowController: AboutWindowController?
    var configStore: ConfigStore?
    private var themeStore: ThemeStore?
    private var themeController: SystemThemeController?
    private var hideDelegate: WindowHideDelegate?
    private var windowMenuController: WindowMenuController?
    private var shortcuts: ShortcutDispatcher?
    private var shortcutPreferences: ShortcutPreferencesStore?
    private var globalHotkeys: GlobalHotkeyController?
    /// The Settings scene's model, made once the config file has loaded.
    @Published public private(set) var settingsModel: SettingsModel?
    /// The Developer menu, present only while developer mode is on.
    private var developerMenu: DeveloperMenuController?
    private var machines: MachineWorkspaceController?
    private var launchAgent: LaunchAgentController?
    private var terminalSession: TerminalWindowSession?
    private var extraWindows: [NSWindow] = []
    private var extraSessions: [ObjectIdentifier: TerminalWindowSession] = [:]
    private var askStatusItem: AskStatusItem?
    private var extraHideDelegates: [ObjectIdentifier: WindowHideDelegate] = [:]
    private var restoration: WindowRestorationController?
    private var firstRunGate = FirstRunGate()
    private let configWrite = ConfigWriteService()
    private let launchAgentQueue = DispatchQueue(label: "davinci.launch-agent")

    public var quitsAfterLaunch = false
    public private(set) var version = ""

    public override init() {
        quitsAfterLaunch = CommandLine.arguments.contains("--smoke-test")
        super.init()
    }

    /// Construct the menu router around an existing window/session without
    /// starting app-wide services, as the menu integration checks do.
    convenience init(window: NSWindow, terminalSession: TerminalWindowSession) {
        self.init()
        self.window = window
        self.terminalSession = terminalSession
    }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        MainMenuBuilder.install(into: NSApplication.shared, delegate: self)
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        guard let raw = davinci_client_version() else {
            fail("davinci_client_version() returned NULL")
        }
        version = String(cString: raw)
        guard !version.isEmpty else {
            fail("davinci_client_version() returned an empty string")
        }

        startConfig()
        startLaunchAgent()
        // A font installed while the app runs is used at once: panes rebuild
        // their faces and redraw, so a glyph that had no face picks one up.
        TerminalFontSet.startObserving()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(fontSetDidChange),
            name: TerminalFontSet.didChange,
            object: nil
        )

        let window = AppWindow.make(version: version)
        let hideDelegate = WindowHideDelegate()
        hideDelegate.onHide = { [weak self] _ in
            self?.windowMenuController?.refresh()
        }
        window.delegate = hideDelegate
        self.hideDelegate = hideDelegate

        if let menu = NSApp.windowsMenu {
            let controller = WindowMenuController(menu: menu)
            controller.register(window)
            windowMenuController = controller
        }

        let machines = MachineWorkspaceController(version: version, windowMenu: windowMenuController)
        machines.adopt(window)
        windowMenuController?.machineName = { [weak machines] window in
            machines?.machineLabel(for: window)
        }
        FinderPanelController.shared.source = machines
        FinderPanelController.shared.connectionCandidate = { query in
            MachineHost.candidate(from: query).map { FinderItem.connectMachine(host: $0) }
        }
        // The Sessions menu lists this Mac's sessions too. They live on the
        // delegate, so lend them to the controller instead of copying the
        // window registry.
        machines.windowSession = { [weak self] candidate in
            guard let self else { return nil }
            if candidate === self.window { return self.terminalSession }
            return self.extraSessions[ObjectIdentifier(candidate)]
        }
        machines.makeLocalWindow = { [weak self] in self?.openWindow() }
        machines.openSettings = { [weak self] section in self?.showSettings(section: section) }
        machines.shortcuts = configStore?.config.shortcuts ?? .defaults
        self.machines = machines

        let container = NSView(frame: window.contentLayoutRect)
        if let session = try? TerminalWindowSession() {
            session.attach(to: window)
            session.onWindowEmpty = { [weak self, weak window] in
                guard let self, let window else { return }
                DispatchQueue.main.async { self.forgetClosedWindow(window) }
            }
            terminalSession = session
            if !quitsAfterLaunch {
                if firstRunGate.isFirstRun {
                    session.showFirstRun { [weak self, weak session] in
                        self?.firstRunGate.complete()
                        session?.start()
                    }
                } else {
                    session.start()
                }
            }
        } else {
            let overlay = TerminalStatusOverlay()
            overlay.frame = container.bounds
            overlay.autoresizingMask = [.width, .height]
            overlay.show(
                title: "daVinci could not open a terminal",
                detail: "The client library could not allocate a connection."
            )
            container.addSubview(overlay)
            window.contentView = container
        }

        let restoration = WindowRestorationController(
            store: WindowRestorationController.defaultStore()
        )
        restoration.attach(to: window)
        restoration.isEnabled = configStore?.config.restoreWindowFrames ?? true
        restoration.restore()
        self.restoration = restoration

        // A first run always shows its welcome; otherwise the user may start
        // with sessions running and no window until File > New Window.
        let showsWindow = quitsAfterLaunch || firstRunGate.isFirstRun
            || (configStore?.config.showWindowOnLaunch ?? true)
        if showsWindow {
            window.makeKeyAndOrderFront(nil)
        }
        self.window = window
        startTheme(for: window)
        applyChromeConfig(configStore?.config ?? .default)
        if showsWindow {
            NSApp.activate()
        }
        if !quitsAfterLaunch {
            // The welcome keeps focus so Return starts the shell rather than
            // typing into a terminal that is not connected yet.
            if let firstRun = terminalSession?.firstRunView, firstRun.isShowing {
                window.makeFirstResponder(firstRun)
            } else {
                window.makeFirstResponder(terminalSession?.paneView)
            }
            terminalSession?.paneView.refresh()
        }

        if quitsAfterLaunch {
            print("daVinci: window opened with client version \(version)")
            // Let the window reach the server before terminating, so the
            // smoke test proves it opened rather than only constructed.
            perform(#selector(quitAfterLaunchSmokeTest), with: nil, afterDelay: 0.25)
        }
    }

    /// Clicking the Dock icon brings back the main window when none is
    /// showing, including after a launch with `window.showOnLaunch = false`.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows else { return true }
        if let window {
            window.makeKeyAndOrderFront(nil)
        } else if let hidden = extraWindows.last {
            hidden.makeKeyAndOrderFront(nil)
        } else if configStore != nil {
            // The last session closed its window. A Dock click opens a fresh
            // one; the app itself keeps running with no window.
            openWindow()
        }
        return true
    }

    /// A window whose last session ended is closed and forgotten, so nothing
    /// can bring back a stale empty window from the Window menu or a Dock
    /// click.
    private func forgetClosedWindow(_ closed: NSWindow) {
        let key = ObjectIdentifier(closed)
        if window === closed {
            window = nil
            terminalSession = nil
            hideDelegate = nil
        }
        extraWindows.removeAll { $0 === closed }
        extraSessions.removeValue(forKey: key)
        extraHideDelegates.removeValue(forKey: key)
        windowMenuController?.refresh()
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // The red button hides a window and its programs keep running. Quit is
        // an explicit Command-Q, never the side effect of putting a window away.
        false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        restoration?.save()
        globalHotkeys?.stop()
    }

    @objc private func quitAfterLaunchSmokeTest() {
        NSApp.terminate(nil)
    }

    @objc public func showSettings(_ sender: Any?) {
        showSettings(section: nil)
    }

    /// Opens Settings on the Ask daVinci page, for the status item and the
    /// first-run cards' "More in Settings".
    @objc public func showAskSettings(_ sender: Any?) {
        showSettings(section: SettingsPane.ask.rawValue)
    }

    /// Open Settings, optionally on one pane. A window that is already open
    /// replaces its root view so the requested pane is shown immediately.
    private func showSettings(section: String?) {
        guard let model = settingsModel else { return }
        if let section {
            if let controller = settingsWindowController {
                controller.hosting.rootView = SettingsView(model: model, section: section)
                controller.show()
            } else {
                let controller = SettingsWindowController(model: model, section: section)
                settingsWindowController = controller
                controller.show()
            }
            return
        }
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(model: model)
        }
        settingsWindowController?.show()
    }

    // MARK: - Menus

    /// Every custom menu item routes here with its `MenuCommand` in
    /// `representedObject`. Workspace commands leave through notifications so
    /// this file never reaches into a tab, split or pane.
    @objc public func performMenuCommand(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? String,
              let command = MenuCommand(rawValue: raw)
        else { return }
        perform(command)
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let raw = menuItem.representedObject as? String,
              let command = MenuCommand(rawValue: raw)
        else { return true }

        let context = menuContext
        menuItem.state = MenuValidation.isChecked(command, in: context) ? .on : .off
        if command == .goToDirectory && activeTerminalSession == nil { return false }
        return MenuValidation.isEnabled(command, in: context)
    }

    /// The session behind the key window. A remote machine window keeps its
    /// session inside `MachineWorkspaceController`; the first local window
    /// stays on the delegate.
    private var activeWindow: NSWindow? {
        NSApp.keyWindow ?? window
    }

    private var activeTerminalSession: TerminalWindowSession? {
        // Settings, sheets and other non-terminal windows must not borrow
        // the primary session. The same lookup drives validation and actions.
        guard let key = NSApp.keyWindow, key.attachedSheet == nil else { return nil }
        return sessionShown(in: key)
    }

    private var allSessions: [TerminalWindowSession] {
        [terminalSession].compactMap { $0 } + Array(extraSessions.values)
    }

    private var menuContext: MenuContext {
        let config = configStore?.config ?? .default
        let session = activeTerminalSession
        return MenuContext(
            hasWindow: activeWindow != nil,
            hasPane: session?.selectedPaneView != nil,
            canPaste: NSPasteboard.general.string(forType: .string)?.isEmpty == false,
            hasSelection: session?.selectedPaneView?.hasSelection ?? false,
            canReopen: session != nil,
            isZoomed: session?.selectedWorkspaceView?.splitLayout.zoomed ?? false,
            isFullScreen: activeWindow?.styleMask.contains(.fullScreen) ?? false,
            appearance: config.appearance,
            paneDimInactive: config.paneDimInactive,
            paneMaterial: config.paneMaterial,
            paneHeaderControls: config.paneHeaderControls,
            fontSize: config.terminalFontSize,
            hasUpdates: UpdateConfiguration.current() != nil
        )
    }

    private func perform(_ command: MenuCommand) {
        switch command {
        case .about:
            showAbout()
        case .settings:
            showSettings(section: nil)
        case .ask:
            AskSession.shared.openTyped()
        case .agentsSettings:
            showSettings(section: ShortcutAction.agentsSettings.settingsSection)
        case .checkForUpdates:
            UpdateMenuController.shared.checkForUpdates(nil)
        case .showMainWindow:
            if let window {
                window.makeKeyAndOrderFront(nil)
            } else {
                openWindow()
            }
            NSApp.activate()
        case .hide:
            NSApp.hide(nil)
        case .hideOthers:
            NSApp.hideOtherApplications(nil)
        case .showAll:
            NSApp.unhideAllApplications(nil)
        case .quit:
            NSApp.terminate(nil)
        case .help:
            showHelp()
        case .keyboardShortcuts:
            showSettings(section: ShortcutAction.settingsShortcuts.settingsSection)
        case .diagnostics:
            showSettings(section: ShortcutAction.settingsDeveloper.settingsSection)
        case .settingsGeneral:
            showSettings(section: ShortcutAction.settingsGeneral.settingsSection)
        case .settingsInterface:
            showSettings(section: ShortcutAction.settingsInterface.settingsSection)
        case .settingsTerminal:
            showSettings(section: ShortcutAction.settingsTerminal.settingsSection)
        case .settingsShortcuts:
            showSettings(section: ShortcutAction.settingsShortcuts.settingsSection)
        case .settingsNotifications:
            showSettings(section: ShortcutAction.settingsNotifications.settingsSection)
        case .settingsAsk:
            showSettings(section: ShortcutAction.settingsAsk.settingsSection)
        case .settingsRemoteHosts:
            showSettings(section: ShortcutAction.settingsRemoteHosts.settingsSection)
        case .settingsDeveloper:
            showSettings(section: ShortcutAction.settingsDeveloper.settingsSection)
        case .appearanceSystem:
            setAppearance(.system)
        case .appearanceLight:
            setAppearance(.light)
        case .appearanceDark:
            setAppearance(.dark)
        case .increaseFont:
            adjustFont(increasing: true)
        case .decreaseFont:
            adjustFont(increasing: false)
        case .resetFont:
            writeFontSize(MenuValidation.defaultFontSize)
        case .closeWindow:
            activeWindow?.performClose(nil)
        case .minimizeWindow:
            activeWindow?.performMiniaturize(nil)
        case .zoomWindow:
            activeWindow?.performZoom(nil)
        case .toggleFullScreen:
            activeWindow?.toggleFullScreen(nil)
        case .bringAllToFront:
            NSApp.arrangeInFront(nil)
        case .minimizeAll:
            for window in terminalWindows where window.isVisible {
                window.performMiniaturize(nil)
            }
        case .nextWindow:
            cycleWindow(by: 1)
        case .previousWindow:
            cycleWindow(by: -1)
        case .reopen:
            activeTerminalSession?.reopenClosedItem()
        case .find:
            NSApp.sendAction(#selector(FindBarController.showFind(_:)), to: nil, from: nil)
        case .newWindow:
            openMainWindow()
        case .newSession, .newTab:
            newSession()
        case .closeTab, .closeSession:
            activeTerminalSession?.closeSelectedTab()
        case .renameSession:
            renameSession()
        case .goToDirectory:
            goToDirectory()
        case .addRemoteHost:
            machines?.addRemoteHost(from: activeWindow)
        case .nextTab:
            selectRelativeSession(1)
        case .previousTab:
            selectRelativeSession(-1)
        case .firstSession:
            activeTerminalSession?.selectTab(at: 0)
        case .lastSession:
            if let session = activeTerminalSession, !session.tabs.isEmpty {
                session.selectTab(at: session.tabs.count - 1)
            }
        case .splitRight, .splitDown, .splitLeft, .splitUp, .closePane,
             .focusLeft, .focusRight, .focusUp, .focusDown,
             .focusNextPane, .focusPreviousPane,
             .resizeLeft, .resizeRight, .resizeUp, .resizeDown:
            guard activeTerminalSession != nil else { return }
            NotificationCenter.default.post(
                name: .davinciShortcutAction,
                object: workspaceAction(for: command)
            )
        case .zoomPane, .equalizePanes:
            guard activeTerminalSession != nil else { return }
            NotificationCenter.default.post(
                name: .davinciMenuCommand, object: command.rawValue
            )
        case .toggleDimInactivePanes:
            toggleDimInactivePanes()
        case .toggleGlassPanes:
            toggleGlassPanes()
        case .togglePaneHeaderControls:
            togglePaneHeaderControls()
        case .copy:
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        case .paste:
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        case .selectAll:
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        case .undo:
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
        case .redo:
            NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
        case .scrollToTop:
            activeTerminalSession?.selectedPaneView?.scrollToTop()
        case .scrollToBottom:
            activeTerminalSession?.selectedPaneView?.scrollToBottom()
        case .scrollPageUp:
            activeTerminalSession?.selectedPaneView?.scrollPage(up: true)
        case .scrollPageDown:
            activeTerminalSession?.selectedPaneView?.scrollPage(up: false)
        case .finder:
            FinderPanelController.shared.showFinder(nil)
        }
    }

    /// The shortcut action behind a pane menu command. The workspace observes
    /// the same notification as the dispatcher, so a click and a chord cannot
    /// diverge.
    private func workspaceAction(for command: MenuCommand) -> ShortcutAction {
        switch command {
        case .splitRight: .splitRight
        case .splitDown: .splitDown
        case .splitLeft: .splitLeft
        case .splitUp: .splitUp
        case .closePane: .closePane
        case .focusLeft: .focusLeft
        case .focusRight: .focusRight
        case .focusUp: .focusUp
        case .focusDown: .focusDown
        case .focusNextPane: .focusNextPane
        case .focusPreviousPane: .focusPreviousPane
        case .resizeLeft: .resizeLeft
        case .resizeRight: .resizeRight
        case .resizeUp: .resizeUp
        case .resizeDown: .resizeDown
        default: .splitRight
        }
    }

    /// Every window that owns a terminal session. Settings and panels are
    /// not part of the window cycle or Minimize All.
    private var terminalWindows: [NSWindow] {
        var result: [NSWindow] = []
        func append(_ candidate: NSWindow?) {
            guard let candidate, !result.contains(where: { $0 === candidate }) else { return }
            result.append(candidate)
        }
        append(window)
        for extra in extraWindows { append(extra) }
        for candidate in NSApp.windows where machines?.session(for: candidate) != nil {
            append(candidate)
        }
        return result
    }

    private func cycleWindow(by delta: Int) {
        let windows = terminalWindows.filter(\.isVisible)
        guard windows.count > 1, let key = NSApp.keyWindow,
              let index = windows.firstIndex(where: { $0 === key })
        else { return }
        let next = windows[(index + delta + windows.count) % windows.count]
        next.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func openMainWindow() {
        if let firstRun = terminalSession?.firstRunView, firstRun.isShowing {
            firstRun.start()
            return
        }
        openWindow()
    }

    private func newSession() {
        guard let session = activeTerminalSession else { return }
        if session.firstRunView.isShowing {
            session.firstRunView.start()
        } else {
            session.newTab()
        }
    }

    private func selectSession(_ number: Int) {
        guard number > 0, let session = activeTerminalSession,
              number <= session.tabs.count
        else { return }
        session.selectTab(at: number - 1)
        activeWindow?.makeKeyAndOrderFront(nil)
    }

    private func toggleDimInactivePanes() {
        guard let store = configStore else { return }
        writeConfigValue(.boolean("pane.dimInactive", !store.config.paneDimInactive))
    }

    private func toggleGlassPanes() {
        guard let store = configStore else { return }
        let next: PaneMaterial = store.config.paneMaterial == .glass ? .paper : .glass
        writeConfigValue(.string("pane.material", next.rawValue))
    }

    private func togglePaneHeaderControls() {
        guard let store = configStore else { return }
        let next: PaneHeaderControls = store.config.paneHeaderControls == .focused
            ? .always : .focused
        writeConfigValue(.string("pane.headerControls", next.rawValue))
    }

    private func writeConfigValue(_ edit: ConfigEdit) {
        guard let store = configStore else { return }
        configWrite.write([edit], to: store.fileURL) { [weak self] result in
            Task { @MainActor [weak self] in
                switch result {
                case .success:
                    self?.configStore?.reload()
                case .failure(let error):
                    self?.reportConfigError(error.description)
                }
            }
        }
    }

    // MARK: - Sessions

    /// Rebuild File › Sessions from the machine workspace. AppKit calls this
    /// just before the menu appears, so no polling is needed. The controller
    /// assigns the live numbered chords, so a rebind shows here too.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu.title == "Sessions" else { return }
        machines?.rebuildSessionsMenu(menu, currentWindow: activeWindow)
    }

    private func selectRelativeSession(_ delta: Int) {
        guard let session = activeTerminalSession, !session.tabs.isEmpty else { return }
        let count = session.tabs.count
        let index = ((session.selectedTabIndex + delta) % count + count) % count
        session.selectTab(at: index)
    }

    private func renameSession() {
        guard let session = activeTerminalSession,
              let window = window(hosting: session),
              let current = session.selectedSessionName
        else { return }
        let panel = RenameSessionPanel(currentName: current) { [weak session] name in
            guard let session else { return "That session is closed." }
            switch session.renameSelectedSession(to: name) {
            case .success:
                return nil
            case let .failure(error):
                return error.message
            }
        }
        panel.present(from: window)
    }

    /// The window that shows `session`, so a sheet attaches to it even when a
    /// Settings window or the palette holds key status.
    private func window(hosting session: TerminalWindowSession) -> NSWindow? {
        if let key = NSApp.keyWindow, sessionShown(in: key) === session {
            return key
        }
        if let mainWindow = window, sessionShown(in: mainWindow) === session {
            return mainWindow
        }
        return extraWindows.first { sessionShown(in: $0) === session }
    }

    private func sessionShown(in window: NSWindow) -> TerminalWindowSession? {
        if let remote = machines?.session(for: window) {
            return remote
        }
        if let local = extraSessions[ObjectIdentifier(window)] {
            return local
        }
        return window === self.window ? terminalSession : nil
    }

    private func goToDirectory() {
        // The open panel becomes key itself; remember the initiating session
        // instead of consulting the key window when the user confirms.
        guard let targetWindow = NSApp.keyWindow,
              let targetSession = activeTerminalSession
        else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.begin { [weak self, weak targetWindow, weak targetSession] response in
            guard response == .OK, let url = panel.url, let self else { return }
            if let session = targetSession, let window = targetWindow,
               self.sessionShown(in: window) === session
            {
                session.newTab(directory: url.path)
            }
        }
    }

    /// A second window starts its own daemon window instead of adopting the
    /// first one, so each window shows one session.
    @discardableResult
    private func openWindow() -> NSWindow {
        let newWindow = AppWindow.make(version: version)
        newWindow.backgroundColor = .clear
        let hide = WindowHideDelegate()
        hide.onHide = { [weak self] _ in
            self?.windowMenuController?.refresh()
        }
        newWindow.delegate = hide
        extraHideDelegates[ObjectIdentifier(newWindow)] = hide
        extraWindows.append(newWindow)
        windowMenuController?.register(newWindow)
        // The local Mac's extra windows are sessions the device menu can list.
        machines?.adopt(newWindow)

        do {
            let session = try TerminalWindowSession(forceNewWindow: true)
            session.attach(to: newWindow)
            session.onWindowEmpty = { [weak self, weak newWindow] in
                guard let self, let newWindow else { return }
                DispatchQueue.main.async { self.forgetClosedWindow(newWindow) }
            }
            extraSessions[ObjectIdentifier(newWindow)] = session
            session.start()
            applyChromeConfig(configStore?.config ?? .default)
            newWindow.makeFirstResponder(session.paneView)
        } catch {
            let container = NSView(frame: newWindow.contentLayoutRect)
            let overlay = TerminalStatusOverlay()
            overlay.frame = container.bounds
            overlay.autoresizingMask = [.width, .height]
            overlay.show(
                title: "daVinci could not open a terminal",
                detail: "The client library could not allocate a connection."
            )
            container.addSubview(overlay)
            newWindow.contentView = container
        }

        newWindow.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return newWindow
    }

    private func showAbout() {
        if aboutWindowController == nil {
            aboutWindowController = AboutWindowController(clientVersion: version)
        }
        aboutWindowController?.show()
        aboutWindowController?.loadDaemonVersion()
    }

    private func showHelp() {
        let alert = NSAlert()
        alert.messageText = "daVinci Help"
        alert.informativeText = """
        A window shows one session from the background daemon. Closing the \
        window hides it and keeps its shells running.

        Command-N opens a session, Shift-Command-N opens a window, Command-D \
        splits right, Command-Shift-D splits down, Command-K searches \
        everything, and Command-comma opens Settings. The full reference is \
        in docs/ in the daVinci repository.
        """
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func setAppearance(_ mode: AppearanceMode) {
        guard let store = configStore, store.config.appearance != mode else { return }
        configWrite.write([.string("appearance", mode.rawValue)], to: store.fileURL) {
            [weak self] result in
            Task { @MainActor [weak self] in
                switch result {
                case .success:
                    self?.configStore?.reload()
                case .failure(let error):
                    self?.reportConfigError(error.description)
                }
            }
        }
    }

    private func adjustFont(increasing: Bool) {
        let current = configStore?.config.terminalFontSize ?? MenuValidation.defaultFontSize
        writeFontSize(MenuValidation.adjustedFontSize(current, increasing: increasing))
    }

    private func writeFontSize(_ size: Double) {
        guard let store = configStore, store.config.terminalFontSize != size else { return }
        configWrite.write([.number("terminal.font.size", size)], to: store.fileURL) {
            [weak self] result in
            Task { @MainActor [weak self] in
                switch result {
                case .success:
                    self?.configStore?.reload()
                case .failure(let error):
                    self?.reportConfigError(error.description)
                }
            }
        }
    }

    /// Runs a bound shortcut through the same path as its menu item, so a
    /// rebinding and the menu can never disagree about what an action does.
    private func run(_ action: ShortcutAction) {
        if let number = action.sessionNumber {
            selectSession(number)
            return
        }
        if let section = action.settingsSection {
            showSettings(section: section)
            return
        }
        switch action {
        case .findNext:
            NSApp.sendAction(#selector(TerminalPaneView.findNext(_:)), to: nil, from: nil)
        case .findPrevious:
            NSApp.sendAction(#selector(TerminalPaneView.findPrevious(_:)), to: nil, from: nil)
        case .useSelectionForFind:
            NSApp.sendAction(#selector(TerminalPaneView.useSelectionForFind(_:)), to: nil, from: nil)
        default:
            perform(menuCommand(for: action))
        }
    }

    /// The menu command behind a catalogue action. Keeping one mapping means
    /// a chord and its menu item always take the same path.
    private func menuCommand(for action: ShortcutAction) -> MenuCommand {
        switch action {
        case .about: .about
        case .checkForUpdates: .checkForUpdates
        case .settings: .settings
        case .ask: .ask
        case .agentsSettings: .agentsSettings
        case .commandPalette: .finder
        case .showMainWindow: .showMainWindow
        case .hide: .hide
        case .hideOthers: .hideOthers
        case .showAll: .showAll
        case .quit: .quit
        case .newWindow: .newWindow
        case .closeWindow: .closeWindow
        case .minimizeWindow: .minimizeWindow
        case .zoomWindow: .zoomWindow
        case .toggleFullScreen: .toggleFullScreen
        case .bringAllToFront: .bringAllToFront
        case .nextWindow: .nextWindow
        case .previousWindow: .previousWindow
        case .minimizeAllWindows: .minimizeAll
        case .newTab: .newTab
        case .closeSession: .closeSession
        case .renameSession: .renameSession
        case .nextTab: .nextTab
        case .previousTab: .previousTab
        case .firstSession: .firstSession
        case .lastSession: .lastSession
        case .goToDirectory: .goToDirectory
        case .splitRight: .splitRight
        case .splitDown: .splitDown
        case .splitLeft: .splitLeft
        case .splitUp: .splitUp
        case .closePane: .closePane
        case .reopenClosedPane: .reopen
        case .zoomPane: .zoomPane
        case .equalizePanes: .equalizePanes
        case .focusLeft: .focusLeft
        case .focusRight: .focusRight
        case .focusUp: .focusUp
        case .focusDown: .focusDown
        case .focusNextPane: .focusNextPane
        case .focusPreviousPane: .focusPreviousPane
        case .resizeLeft: .resizeLeft
        case .resizeRight: .resizeRight
        case .resizeUp: .resizeUp
        case .resizeDown: .resizeDown
        case .toggleDimInactivePanes: .toggleDimInactivePanes
        case .toggleGlassPanes: .toggleGlassPanes
        case .togglePaneHeaderControls: .togglePaneHeaderControls
        case .find: .find
        case .increaseFontSize: .increaseFont
        case .decreaseFontSize: .decreaseFont
        case .resetFontSize: .resetFont
        case .copy: .copy
        case .paste: .paste
        case .selectAll: .selectAll
        case .scrollToTop: .scrollToTop
        case .scrollToBottom: .scrollToBottom
        case .scrollPageUp: .scrollPageUp
        case .scrollPageDown: .scrollPageDown
        case .settingsServer: .settings
        case .settingsGeneral: .settingsGeneral
        case .settingsInterface: .settingsInterface
        case .settingsTerminal: .settingsTerminal
        case .settingsShortcuts: .settingsShortcuts
        case .settingsNotifications: .settingsNotifications
        case .settingsAsk: .settingsAsk
        case .settingsRemoteHosts: .settingsRemoteHosts
        case .settingsDeveloper: .settingsDeveloper
        case .addRemoteHost: .addRemoteHost
        case .help: .help
        case .keyboardShortcuts: .keyboardShortcuts
        case .diagnostics: .diagnostics
        case .openSession1, .openSession2, .openSession3, .openSession4, .openSession5,
             .openSession6, .openSession7, .openSession8, .openSession9,
             .findNext, .findPrevious, .useSelectionForFind:
            .finder
        }
    }

    private func reportConfigError(_ message: String) {
        // The line and reason are safe to print; values are not.
        FileHandle.standardError.write(Data("daVinci: config \(message)\n".utf8))
    }

    /// Builds the Developer menu once and lets it follow the live flag. The
    /// menu is installed before Window and removed when the flag is off.
    private func installDeveloperMenu(for model: SettingsModel) {
        let controller = DeveloperMenuController()
        controller.mainMenu = NSApp.mainMenu
        controller.handler = { [weak self] action in
            self?.performDeveloperAction(action)
        }
        controller.observe(model)
        developerMenu = controller
    }

    private func performDeveloperAction(_ action: DeveloperMenuAction) {
        guard let store = configStore else { return }
        let socketPath = TerminalDaemonLocator.selectedSocketPath()
        let socketURL = URL(fileURLWithPath: socketPath)
        switch action {
        case .reloadConfiguration:
            store.reload()
        case .openConfigurationFile:
            NSWorkspace.shared.open(store.fileURL)
        case .revealSocket:
            NSWorkspace.shared.activateFileViewerSelecting([socketURL])
        case .openLog:
            let log = socketURL.deletingLastPathComponent()
                .appendingPathComponent("davincid.log")
            NSWorkspace.shared.open(log)
        case .copySocketPath:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(socketPath, forType: .string)
        }
    }

    private func startConfig() {
        let store = ConfigStore(url: ConfigFile.defaultURL())
        ActivityNotificationCenter.shared.configureSystemDelivery()
        let dispatcher = ShortcutDispatcher(registry: store.config.shortcuts)
        dispatcher.handler = { [weak self] action in
            self?.run(action)
        }
        // Shortcuts act on terminal windows. In Settings or a sheet the chord
        // falls through to the menu and text fields, so Command-W closes the
        // window in front and typing in a field is never swallowed.
        dispatcher.isActive = { [weak self] in
            guard let self, let key = NSApp.keyWindow, key.attachedSheet == nil else { return false }
            return key === self.window || self.extraWindows.contains(key)
                || self.machines?.session(for: key) != nil
        }
        dispatcher.start()
        shortcuts = dispatcher
        FinderPanelController.shared.shortcuts = store.config.shortcuts
        if let menu = NSApp.mainMenu {
            MainMenuBuilder.applyShortcuts(store.config.shortcuts, to: menu)
        }
        store.onChange = { [weak self] config in
            NSApp.appearance = config.appearance.nsAppearance
            SSHAgentEnvironment.apply(config.sshAgent, socket: config.sshAgentSocket)
            self?.shortcuts?.registry = config.shortcuts
            if let menu = NSApp.mainMenu {
                MainMenuBuilder.applyShortcuts(config.shortcuts, to: menu)
            }
            FinderPanelController.shared.shortcuts = config.shortcuts
            self?.machines?.shortcuts = config.shortcuts
            self?.settingsModel?.applyExternal(config)
            self?.startAgentFeatures(config)
            self?.reloadThemes()
            self?.applyChromeConfig(config)
        }
        store.onError = { [weak self] error in
            self?.settingsModel?.applyExternalError(error)
            guard let error else { return }
            // The line is the useful part. Never print setting values, which
            // may become passwords or tokens in a later format.
            FileHandle.standardError.write(Data("daVinci: config \(error.description)\n".utf8))
        }
        configStore = store
        let preferences = ShortcutPreferencesStore()
        shortcutPreferences = preferences
        preferences.onChange = { [weak self] next in
            self?.applyShortcutPreferences(next)
        }
        let model = SettingsModel(
            url: store.fileURL,
            config: store.config,
            shortcutPreferences: preferences
        )
        settingsModel = model
        AgentWindowRegistry.shared.configuration = { [weak self] in
            self?.configStore?.config ?? .default
        }
        AgentWindowRegistry.shared.reloadConfiguration = { [weak self] in
            self?.configStore?.reload()
        }
        installDeveloperMenu(for: model)
        SSHAgentEnvironment.apply(
            store.config.sshAgent,
            socket: store.config.sshAgentSocket
        )
        let themeStore = ThemeStore(directory: ThemeStore.defaultDirectory())
        self.themeStore = themeStore
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(themeLibraryDidChange),
            name: ThemeStore.didChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(themeSelectionDidChange),
            name: TerminalThemeSelection.didChange,
            object: nil
        )
        reloadThemes()
        applyShortcutPreferences(preferences.preferences)
        startAgentFeatures(store.config)
        store.start()
    }

    /// Start the app-owned agent surfaces once each. Both keys are person-only
    /// settings, so a reload is the only way they change while the app runs.
    private func startAgentFeatures(_ config: AppConfig) {
        if config.agentEndpoint {
            AppEndpoint.start()
        } else {
            AppEndpoint.stop()
        }
        if config.ask.enabled, askStatusItem == nil {
            askStatusItem = AskStatusItem()
        }
        LiveModeController.shared.apply(config)
    }

    /// The global keys live beside `config.toml`. Every change re-registers
    /// the hot keys, so a removed shortcut stops working at once. Custom rows
    /// stay in the file for compatibility but no longer run.
    private func applyShortcutPreferences(_ preferences: ShortcutPreferences) {
        if globalHotkeys == nil {
            let controller = GlobalHotkeyController.shared
            controller.onAction = { [weak self] action in
                self?.runGlobalShortcut(action)
            }
            globalHotkeys = controller
        }
        globalHotkeys?.register(preferences.global)
    }

    /// A global chord. The system delivers it with daVinci in the background,
    /// so the action first brings the app forward.
    private func runGlobalShortcut(_ action: GlobalShortcutAction) {
        NSApp.unhide(nil)
        switch action {
        case .toggleVisibility:
            if NSApp.isActive, !NSApp.isHidden,
               terminalWindows.contains(where: { $0.isVisible })
            {
                NSApp.hide(nil)
            } else {
                NSApp.activate()
                if let window {
                    window.makeKeyAndOrderFront(nil)
                } else {
                    openMainWindow()
                }
            }
        case .newWindow:
            NSApp.activate()
            openMainWindow()
        case .commandPalette:
            NSApp.activate()
            if let window {
                window.makeKeyAndOrderFront(nil)
            }
            FinderPanelController.shared.showFinder(nil)
        }
    }

    /// Open a new session in a local terminal window and run a command in it.
    /// Settings' Set Up buttons use this; the Settings window is key when they
    /// fire, so the action cannot borrow the key window's session.
    public func runInNewPane(_ command: String) {
        if window == nil, extraWindows.isEmpty { _ = openWindow() }
        guard let host = terminalWindows.first(where: { sessionShown(in: $0) != nil }),
              let session = sessionShown(in: host)
        else { return }
        let previous = session.selectedPaneView
        session.newTab()
        deliver(CustomShortcutText.command(command), to: session, from: previous, attempt: 0)
        host.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Open a pane, then type the command into it through the shell. The new
    /// pane arrives from the daemon a moment later; the command waits for the
    /// focused pane to become the new one so it can never run in the old one.
    private func runCommand(_ command: String, target: RunCommandTarget) {
        guard let session = activeTerminalSession else {
            NSSound.beep()
            return
        }
        let previous = session.selectedPaneView
        switch target {
        case .newSession:
            session.newTab()
        case .splitRight:
            session.splitFocusedPane(.right)
        case .splitDown:
            session.splitFocusedPane(.down)
        }
        deliver(CustomShortcutText.command(command), to: session, from: previous, attempt: 0)
    }

    private func deliver(
        _ text: String,
        to session: TerminalWindowSession,
        from previous: TerminalPaneView?,
        attempt: Int
    ) {
        if let view = session.selectedPaneView, view !== previous {
            view.insertPasteText(text)
            return
        }
        guard attempt < 40 else {
            session.selectedPaneView?.insertPasteText(text)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.deliver(text, to: session, from: previous, attempt: attempt + 1)
        }
    }

    /// Re-read the themes folder off the main thread, then install the config
    /// names and the library together. The selection posts its own change
    /// only when something differs, so this cannot repaint twice.
    private func reloadThemes() {
        guard let themeStore else { return }
        Task { [weak self] in
            let themes = await Task.detached { themeStore.load() }.value
            guard let self else { return }
            let config = self.configStore?.config ?? .default
            TerminalThemeSelection.configure(
                lightName: config.themeLight,
                darkName: config.themeDark,
                customThemes: themes
            )
        }
    }

    @objc private func themeLibraryDidChange() {
        reloadThemes()
    }

    @objc private func fontSetDidChange() {
        for session in allSessions {
            session.reloadFonts()
        }
    }

    @objc private func themeSelectionDidChange() {
        applyChromeConfig(configStore?.config ?? .default)
    }

    private func startLaunchAgent() {
        // Registration validates and rewrites small files; keep that off the
        // main thread and report only the result here.
        launchAgentQueue.async { [weak self] in
            guard let controller = LaunchAgentController.standard() else { return }
            let state = controller.ensureRegistered()
            let warning = controller.lastWarning
            DispatchQueue.main.async { [weak self] in
                self?.launchAgent = controller
                self?.reportLaunchAgent(state, warning: warning)
            }
        }
    }

    private func reportLaunchAgent(
        _ state: LaunchAgentState,
        warning: LaunchAgentError?
    ) {
        switch state {
        case .registered:
            break
        case .requiresApproval:
            FileHandle.standardError.write(
                Data("daVinci: launch agent needs approval in Login Items\n".utf8)
            )
        case let .failed(error):
            FileHandle.standardError.write(
                Data("daVinci: launch agent \(error.code)\n".utf8)
            )
        case .idle, .disabled:
            break
        }
        if let warning {
            FileHandle.standardError.write(
                Data("daVinci: launch agent record \(warning.code)\n".utf8)
            )
        }
    }

    private func startTheme(for window: NSWindow) {
        let controller = SystemThemeController()
        apply(theme: controller.theme, to: window)
        controller.onChange = { [weak self] theme in
            self?.applyThemeToAllWindows(theme)
        }
        controller.start()
        themeController = controller
    }

    private func applyThemeToAllWindows(_ theme: SystemTheme) {
        for window in [window].compactMap({ $0 }) + extraWindows {
            apply(theme: theme, to: window)
        }
        for session in allSessions {
            session.apply(theme: theme)
        }
    }

    private func apply(theme: SystemTheme, to window: NSWindow) {
        // The window itself stays clear so the workspace's behind-window
        // material can blur the desktop; the base colour lives in the
        // workspace so a theme switch is one redraw.
        window.backgroundColor = .clear
        window.contentView?.needsDisplay = true
        terminalSession?.apply(theme: theme)
    }

    /// Push the current file values into the live window. A settings save and a
    /// hand edit both arrive here, so a theme or font change takes effect
    /// without reopening the app.
    private func applyChromeConfig(_ config: AppConfig) {
        ActivityNotificationCenter.shared.apply(config.notifications)
        restoration?.isEnabled = config.restoreWindowFrames
        for session in allSessions {
            session.apply(config: config, theme: themeController?.theme ?? .dark)
        }
    }

    private func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("daVinci: \(message)\n".utf8))
        exit(1)
    }
}
