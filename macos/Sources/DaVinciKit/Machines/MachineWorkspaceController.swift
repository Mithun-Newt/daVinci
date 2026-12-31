import AppKit
import Foundation

/// One selectable session in the File menu's Sessions list. A window with one
/// session has no tab index; a window showing several daemon tabs carries the
/// index so the menu can select the exact one.
public struct MachineSessionSummary: Equatable, Sendable {
    public let machine: MachineID
    public let windowID: WindowID
    public let title: String
    public let tabIndex: Int?
    public let isSelected: Bool
    public let isVisible: Bool

    public init(
        machine: MachineID,
        windowID: WindowID,
        title: String,
        tabIndex: Int?,
        isSelected: Bool,
        isVisible: Bool
    ) {
        self.machine = machine
        self.windowID = windowID
        self.title = title
        self.tabIndex = tabIndex
        self.isSelected = isSelected
        self.isVisible = isVisible
    }
}

/// Owns the app's machines and the windows bound to them. The ⌘K panel asks
/// this controller for rows and hands the chosen action back to it.
@MainActor
public final class MachineWorkspaceController: NSObject, FinderSource {
    /// Posted after any change the Sessions menu shows: a window bound or
    /// released, a machine state or a saved host. No view polls.
    public static let didChangeNotification = Notification.Name(
        "DaVinciMachineWorkspaceDidChange"
    )

    public private(set) var workspace: MachineWorkspace
    private let version: String
    private weak var windowMenu: WindowMenuController?
    private var bindings: [ObjectIdentifier: (window: WindowID, machine: MachineID, title: String)] = [:]
    private var windows: [MachineID: [NSWindow]] = [:]
    private var hideDelegates: [ObjectIdentifier: WindowHideDelegate] = [:]
    /// One session per window. Keeping it here is what lets the terminal keep
    /// drawing after the local variable that opened the window goes away.
    private var sessions: [ObjectIdentifier: TerminalWindowSession] = [:]
    /// Windows that are opening a remote connection. They stay out of the
    /// Window menu, the Sessions menu and the screen until SSH succeeds.
    private var connecting: Set<ObjectIdentifier> = []
    /// The app shell owns the first local session and any extra local windows,
    /// so it lends them to the Sessions menu instead of duplicating the
    /// registry. It also provides a local window when a connection starts with
    /// no window at all.
    public var windowSession: ((NSWindow) -> TerminalWindowSession?)?
    public var makeLocalWindow: (() -> NSWindow?)?
    /// Open Settings on one section by its raw name, from the command palette.
    public var openSettings: ((String) -> Void)?
    /// The live shortcut registry, so a rebuilt Sessions menu shows the chords
    /// a user recorded.
    public var shortcuts: ShortcutRegistry = .defaults

    public init(version: String, windowMenu: WindowMenuController?) {
        self.version = version
        self.workspace = MachineWorkspace()
        self.windowMenu = windowMenu
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(workspaceChanged(_:)),
            name: Self.didChangeNotification,
            object: self
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Remote hosts

    /// File › Add Remote Host… opens the quick-connect panel. Connecting
    /// saves the host so it appears below the field next time.
    public func addRemoteHost(from parent: NSWindow?) {
        QuickConnectPanel.present(from: parent) { [weak self] machine in
            SavedMachineStore.save(machine)
            self?.notifyChanged()
            self?.connect(to: machine.host, from: parent)
        }
    }

    public var localMachineID: MachineID { workspace.localMachineID }

    /// The session that owns a window. Remote sessions live here; the app
    /// shell lends its local sessions so tab commands and the Sessions menu act
    /// on the key window whichever machine it belongs to.
    public func session(for window: NSWindow) -> TerminalWindowSession? {
        sessions[ObjectIdentifier(window)] ?? windowSession?(window)
    }

    /// Read-only machines in workspace order, with the local Mac first.
    public var machinesInOrder: [Machine] {
        workspace.order.compactMap { workspace.machine($0) }
    }

    /// The machine a window belongs to, or the local Mac before the first bind.
    public func machine(for window: NSWindow) -> Machine {
        guard let binding = bindings[ObjectIdentifier(window)],
              let machine = workspace.machine(binding.machine)
        else {
            return workspace.machine(localMachineID)
                ?? Machine(id: localMachineID, host: nil, state: .connected)
        }
        return machine
    }

    public func windowID(for window: NSWindow) -> WindowID? {
        bindings[ObjectIdentifier(window)]?.window
    }

    /// Every session the Sessions menu can show for a machine, in window
    /// order. A window that is still connecting is not on screen yet, so it
    /// contributes no row.
    public func sessions(for machine: MachineID) -> [MachineSessionSummary] {
        (windows[machine] ?? []).flatMap { window -> [MachineSessionSummary] in
            guard !connecting.contains(ObjectIdentifier(window)) else { return [] }
            guard let windowID = bindings[ObjectIdentifier(window)]?.window else { return [] }
            if let session = session(for: window), !session.sessionNames.isEmpty {
                let selected = session.selectedTabIndex
                return session.sessionNames.enumerated().map { index, name in
                    MachineSessionSummary(
                        machine: machine,
                        windowID: windowID,
                        title: name,
                        tabIndex: index,
                        isSelected: index == selected,
                        isVisible: window.isVisible
                    )
                }
            }
            return [
                MachineSessionSummary(
                    machine: machine,
                    windowID: windowID,
                    title: window.title.isEmpty ? "Session" : window.title,
                    tabIndex: nil,
                    isSelected: true,
                    isVisible: window.isVisible
                ),
            ]
        }
    }

    /// Bring a session forward from the device menu. Selecting a tab only
    /// chooses a daemon tab in its existing window; no program restarts.
    @discardableResult
    public func selectSession(windowID: WindowID, tabIndex: Int?) -> Bool {
        guard let window = window(with: windowID) else { return false }
        if let tabIndex, let session = session(for: window) {
            session.selectTab(at: tabIndex)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        windowMenu?.refresh()
        return true
    }

    /// A saved host is shown until a machine is open for it.
    public func savedRemoteHosts() -> [MachineHost] {
        SavedMachineStore.load().map(\.host)
    }

    /// Registers a discovered local container or VM target as a machine.
    @discardableResult
    public func connect(to target: LocalRuntimeTarget) -> MachineID {
        let machineID = workspace.connect(to: target)
        notifyChanged()
        return machineID
    }

    /// Marks a container or VM machine stopped and updates any bound window
    /// titles immediately instead of retrying or hanging.
    public func markStopped(_ machine: MachineID) {
        workspace.markStopped(machine)
        for window in windows[machine] ?? [] {
            guard let binding = bindings[ObjectIdentifier(window)] else { continue }
            window.title = workspace.title(tabTitle: binding.title, for: binding.window)
        }
        notifyChanged()
    }

    /// Discovers running local containers and VMs off the main actor.
    public nonisolated static func discoverLocalRuntimes(
        using discovery: LocalRuntimeDiscovery = LocalRuntimeDiscovery()
    ) -> [LocalRuntimeTarget] {
        discovery.discoverAll()
    }

    /// Take ownership of a window created by the app shell. The initial
    /// window belongs to this Mac.
    public func adopt(_ window: NSWindow, machine: MachineID? = nil) {
        let id = machine ?? workspace.localMachineID
        let windowID = register(window, machine: id, title: window.title)
        window.title = workspace.title(tabTitle: window.title, for: windowID)
    }

    /// Connect from the quick-connect panel, the Finder or the Sessions menu,
    /// or reuse the machine if this host is already known. The window is
    /// created now but stays off screen until the session reports connected.
    @discardableResult
    public func connect(to host: MachineHost) -> NSWindow {
        connect(to: host, from: nil)
    }

    /// The same connect with an explicit origin, used by the quick-connect
    /// panel and the Sessions menu so the toast lands in the window the
    /// action ran from.
    @discardableResult
    public func connect(to host: MachineHost, from origin: NSWindow?) -> NSWindow {
        let machineID = workspace.connect(to: host)
        if let existing = windows[machineID]?.first {
            if connecting.contains(ObjectIdentifier(existing)) { return existing }
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return existing
        }
        let anchor = connectionAnchor(preferred: origin)
        if let anchor {
            ConnectionToast.showConnecting(host: host.displayName, in: anchor)
        }
        return openWindow(for: machineID, host: host, anchor: anchor)
    }

    /// Reconnect a known remote machine from the Sessions menu. Its daemon
    /// kept the programs; this opens a fresh attachment window for the
    /// machine, again off screen until it connects.
    @discardableResult
    public func connect(
        _ machine: MachineID,
        from origin: NSWindow? = nil
    ) -> NSWindow? {
        guard let host = workspace.machine(machine)?.host else { return nil }
        if let existing = windows[machine]?.first {
            if connecting.contains(ObjectIdentifier(existing)) { return existing }
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return existing
        }
        setState(.connecting(attempt: 1), for: machine)
        let anchor = connectionAnchor(preferred: origin)
        if let anchor {
            ConnectionToast.showConnecting(host: host.displayName, in: anchor)
        }
        return openWindow(for: machine, host: host, anchor: anchor)
    }

    /// Leave a remote machine without ending its programs. Its windows are
    /// released, which closes the client transport; the daemon on the other
    /// machine keeps running. The machine stays in the menu so it can be
    /// connected again.
    public func disconnect(_ machine: MachineID) {
        guard machine != workspace.localMachineID,
              let value = workspace.machine(machine),
              !value.isLocal
        else { return }
        for window in windows[machine] ?? [] {
            release(window)
        }
        windows.removeValue(forKey: machine)
        setState(.disconnected(reason: .closed), for: machine)
        notifyChanged()
    }

    private func openWindow(
        for machine: MachineID,
        host: MachineHost,
        anchor: NSWindow?
    ) -> NSWindow {
        let window = AppWindow.make(version: version)
        let windowID = register(
            window,
            machine: machine,
            title: "",
            showsInWindowMenu: false
        )
        window.title = workspace.title(tabTitle: "", for: windowID)
        window.isExcludedFromWindowsMenu = true
        let key = ObjectIdentifier(window)
        connecting.insert(key)

        do {
            let session = try TerminalWindowSession(endpoint: .remote(host))
            session.onConnectionStateChange = { [weak self, weak window] state in
                guard let self, let window else { return }
                self.setState(state, for: machine)
                if state == .connected {
                    self.connected(window, host: host, anchor: anchor)
                }
            }
            session.onStartFailure = { [weak self, weak window] failure in
                guard let self, let window else { return }
                self.failed(window, host: host, failure: failure, anchor: anchor)
            }
            session.onWindowEmpty = { [weak self, weak window] in
                guard let self, let window else { return }
                DispatchQueue.main.async {
                    self.removeWindow(window, machine: machine)
                    self.release(window)
                }
            }
            session.attach(to: window)
            sessions[key] = session
            session.start()
        } catch {
            let failure = TerminalFailure.remoteUnreachable(
                detail: "The client library could not allocate a connection for this host."
            )
            setState(.disconnected(reason: .network), for: machine)
            release(window)
            removeWindow(window, machine: machine)
            show(failure, host: host, anchor: anchor)
        }

        notifyChanged()
        return window
    }

    /// The first successful connection puts the remote window on screen and
    /// into the Window menu. Until then it is not a window a user can reach.
    private func connected(
        _ window: NSWindow,
        host: MachineHost,
        anchor: NSWindow?
    ) {
        guard connecting.remove(ObjectIdentifier(window)) != nil else { return }
        if let anchor {
            ConnectionToast.dismiss(host: host.displayName, in: anchor)
        }
        window.isExcludedFromWindowsMenu = false
        windowMenu?.register(window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        notifyChanged()
    }

    /// A first connection that failed never becomes a window. The hidden
    /// window is released and the anchor window shows the reason in place.
    private func failed(
        _ window: NSWindow,
        host: MachineHost,
        failure: TerminalFailure,
        anchor: NSWindow?
    ) {
        guard connecting.remove(ObjectIdentifier(window)) != nil else { return }
        let machine = bindings[ObjectIdentifier(window)]?.machine ?? workspace.localMachineID
        release(window)
        removeWindow(window, machine: machine)
        setState(.disconnected(reason: .network), for: machine)
        show(failure, host: host, anchor: anchor)
        notifyChanged()
    }

    private func show(
        _ failure: TerminalFailure,
        host: MachineHost,
        anchor: NSWindow?
    ) {
        let target = connectionAnchor(preferred: anchor)
        guard let target else { return }
        ConnectionToast.showFailure(
            host: host.displayName,
            reason: failure.connectionReason(port: host.port),
            in: target
        ) { [weak self] in
            self?.connect(to: host, from: target)
        }
    }

    private func removeWindow(_ window: NSWindow, machine: MachineID) {
        windows[machine]?.removeAll { $0 === window }
        if windows[machine]?.isEmpty == true {
            windows.removeValue(forKey: machine)
        }
    }

    private func release(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        connecting.remove(key)
        window.delegate = nil
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        bindings.removeValue(forKey: key)
        hideDelegates.removeValue(forKey: key)
        sessions.removeValue(forKey: key)
        windowMenu?.refresh()
    }

    private func window(with id: WindowID) -> NSWindow? {
        windows.values.joined().first { window in
            bindings[ObjectIdentifier(window)]?.window == id
        }
    }

    /// The Window menu groups hidden windows with this label.
    public func machineLabel(for window: NSWindow) -> String? {
        guard let binding = bindings[ObjectIdentifier(window)] else { return nil }
        return workspace.machine(binding.machine)?.displayName
    }

    public func setState(_ state: MachineConnectionState, for machine: MachineID) {
        workspace.setState(state, for: machine)
        for window in windows[machine] ?? [] {
            guard let binding = bindings[ObjectIdentifier(window)] else { continue }
            // The session owns the name once it has one; the machine title is
            // only the fallback while a window is still empty.
            let tabTitle = session(for: window)?.selectedSessionName ?? binding.title
            window.title = workspace.title(tabTitle: tabTitle, for: binding.window)
        }
        notifyChanged()
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    // MARK: - FinderSource

    public func finderItems() -> [FinderItem] {
        let hidden = windowMenu?.hiddenWindows ?? []
        var entries: [HiddenWindowEntry] = []
        for window in hidden {
            guard let binding = bindings[ObjectIdentifier(window)] else { continue }
            entries.append(
                HiddenWindowEntry(
                    id: binding.window,
                    title: window.title,
                    isFullScreen: window.styleMask.contains(.fullScreen)
                )
            )
        }
        return [FinderItem.connectMachinePrompt()]
            + workspace.finderItems(hiddenWindows: entries)
            + FinderCommandCatalog.items
    }

    public func performFinderAction(_ action: FinderAction) -> Bool {
        switch action {
        case .promptConnectMachine:
            let anchor = NSApp.mainWindow ?? NSApp.keyWindow
            QuickConnectPanel.present(from: anchor) { [weak self] machine in
                SavedMachineStore.save(machine)
                self?.connect(to: machine.host, from: anchor)
            }
            return true
        case let .connectMachine(host):
            _ = connect(to: host)
            return true
        case let .focusMachine(machine):
            guard let window = (windows[machine] ?? []).first(where: {
                !connecting.contains(ObjectIdentifier($0))
            }) else { return false }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return true
        case let .showHiddenWindow(id):
            guard let window = windows.values.joined().first(where: { window in
                bindings[ObjectIdentifier(window)]?.window.rawValue == id
            }) else { return false }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            windowMenu?.refresh()
            return true
        case let .runCommand(name):
            guard let action = ShortcutAction(rawValue: name) else { return false }
            switch action {
            case .agentsSettings:
                guard let openSettings else { return false }
                openSettings(SettingsPane.agents.rawValue)
                return true
            default:
                if let section = action.settingsSection, let openSettings {
                    openSettings(section)
                    return true
                }
                return false
            }
        case .focusPane, .selectTab, .openDirectory:
            return false
        }
    }

    // MARK: - Windows

    /// The window a connection started from: the key window when the action
    /// ran, or the main window. A panel is never an anchor.
    public func anchorWindow() -> NSWindow? {
        for candidate in [NSApp.keyWindow, NSApp.mainWindow] {
            guard let candidate, !(candidate is NSPanel), candidate.isVisible else { continue }
            return candidate
        }
        return nil
    }

    /// A connection with no window at all opens a local window first, as the
    /// app does at launch, so its progress and result have somewhere to appear.
    private func connectionAnchor(preferred: NSWindow? = nil) -> NSWindow? {
        if let preferred, !(preferred is NSPanel) {
            return preferred
        }
        if let anchor = anchorWindow() { return anchor }
        return makeLocalWindow?()
    }

    private func register(
        _ window: NSWindow,
        machine: MachineID,
        title: String,
        showsInWindowMenu: Bool = true
    ) -> WindowID {
        let key = ObjectIdentifier(window)
        let windowID = bindings[key]?.window ?? WindowID()
        try? workspace.bind(window: windowID, to: machine)
        bindings[key] = (windowID, machine, title)
        if !(windows[machine] ?? []).contains(where: { $0 === window }) {
            windows[machine, default: []].append(window)
        }

        let hide = WindowHideDelegate()
        hide.onHide = { [weak self] _ in
            self?.windowMenu?.refresh()
        }
        window.delegate = hide
        hideDelegates[key] = hide
        if showsInWindowMenu {
            windowMenu?.register(window)
        }
        notifyChanged()
        return windowID
    }

    // MARK: - Sessions menu

    /// Rebuild File › Sessions immediately before the menu opens. The rows come
    /// from the same model the old title-bar control used, so the grouping,
    /// checkmarks and connect commands stay testable without a window.
    public func rebuildSessionsMenu(_ menu: NSMenu, currentWindow: NSWindow?) {
        menu.removeAllItems()
        let currentMachine = currentWindow.map { machine(for: $0).id }
            ?? workspace.localMachineID
        let currentWindowID = currentWindow.flatMap { windowID(for: $0) }
        let devices = machinesInOrder.map { value in
            MachineMenuDevice(
                id: value.id,
                displayName: value.displayName,
                state: value.state,
                isLocal: value.isLocal,
                host: value.host,
                sessions: sessions(for: value.id)
            )
        }
        let sections = MachineMenuModel.sections(
            currentMachine: currentMachine,
            devices: devices,
            savedHosts: savedRemoteHosts(),
            currentWindow: currentWindowID
        )

        var sessionSlot = 0
        for (index, section) in sections.enumerated() {
            if !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            if let title = section.title {
                menu.addItem(.sectionHeader(title: title))
            }
            for item in section.items {
                let menuItem = menuItem(for: item)
                if index == 0, case .selectSession = item.command, sessionSlot < 9 {
                    let action = ShortcutAction.openSession(at: sessionSlot + 1)
                    if let action {
                        menuItem.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
                        MainMenuBuilder.fixKeyEquivalent(
                            of: menuItem,
                            binding: shortcuts.binding(for: action)
                        )
                    }
                }
                if case .selectSession = item.command {
                    sessionSlot += 1
                }
                menu.addItem(menuItem)
            }
        }
    }

    private func menuItem(for item: MachineMenuItem) -> NSMenuItem {
        let menuItem = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
        if let command = item.command {
            menuItem.action = #selector(performMachineMenuCommand(_:))
            menuItem.target = self
            menuItem.representedObject = CommandBox(command)
            menuItem.isEnabled = item.isEnabled
        } else {
            menuItem.isEnabled = false
        }
        menuItem.state = item.isChecked ? .on : .off
        return menuItem
    }

    @objc private func performMachineMenuCommand(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CommandBox else { return }
        let anchor = anchorWindow()
        switch box.command {
        case let .selectSession(windowID, tabIndex):
            selectSession(windowID: windowID, tabIndex: tabIndex)
        case .addRemoteHost:
            addRemoteHost(from: anchor)
        case let .connect(machine):
            connect(machine, from: anchor)
        case let .disconnect(machine):
            disconnect(machine)
        case let .connectHost(host):
            connect(to: host, from: anchor)
        }
        notifyChanged()
    }

    @objc private func workspaceChanged(_ notification: Notification) {
        // An open menu must show a connection state that just changed. The
        // rows are rebuilt when the menu opens too, so nothing polls.
        sessionsMenu()?.update()
    }

    private func sessionsMenu() -> NSMenu? {
        NSApp.mainMenu?.items.first { $0.submenu?.title == "Sessions" }?.submenu
    }

    /// Commands travel through the menu item's represented object; the enum
    /// itself is not an `NSObject`.
    private final class CommandBox: NSObject {
        let command: MachineMenuCommand

        init(_ command: MachineMenuCommand) {
            self.command = command
        }
    }
}
