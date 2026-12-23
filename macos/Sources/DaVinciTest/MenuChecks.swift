import AppKit
@testable import DaVinciKit
import Foundation
import Input

@MainActor
enum MenuChecks {
    static func run(_ check: (String, Bool) -> Void) {
        structureChecks(check)
        findChecks(check)
        bindingChecks(check)
        liveMenuChecks(check)
        activeWindowChecks(check)
        keyEquivalentChecks(check)
        symbolChecks(check)
        clipboardChecks(check)
    }

    // MARK: - Structure

    private static func structureChecks(_ check: (String, Bool) -> Void) {
        let delegate = AppDelegate()
        MainMenuBuilder.install(into: NSApp, delegate: delegate, appName: "daVinci")
        guard let menu = NSApp.mainMenu else {
            check("menu: the menu bar installs", false)
            return
        }

        let titles = menu.items.compactMap { $0.submenu?.title }
        check(
            "menu: the bar is App, File, Edit, View, Window and Help",
            titles == ["daVinci", "File", "Edit", "View", "Window", "Help"]
        )

        check(
            "menu: the app menu lists the standard items in order",
            itemTitles(menu.items[0].submenu) == [
                "About daVinci", "Check for Updates\u{2026}", "Settings\u{2026}",
                "Ask daVinci\u{2026}", "Agents Settings\u{2026}",
                "Services", "Hide daVinci", "Hide Others", "Show All", "Quit daVinci",
            ]
        )
        let settings = menu.items[0].submenu?.items.first { $0.title == "Settings\u{2026}" }
        check(
            "menu: Settings is one plain Command-comma item",
            settings?.submenu == nil
                && settings?.keyEquivalent == ","
                && settings?.action == #selector(AppDelegate.showSettings(_:))
                && settings?.identifier?.rawValue == ShortcutAction.settings.rawValue
        )
        check(
            "menu: File keeps the session list and adds the navigation commands",
            itemTitles(menu.items[1].submenu) == [
                "New Session", "New Window", "Add Remote Host\u{2026}",
                "Go to Directory\u{2026}", "Sessions", "Next Session",
                "Previous Session", "First Session", "Last Session",
                "Rename Session\u{2026}", "Close Session",
                "Close Pane", "Close Window", "Reopen Closed Pane",
            ]
        )
        check(
            "menu: Sessions offers nine numbered placeholders before a daemon answers",
            (submenu(titled: "Sessions", in: menu)?.items ?? []).map(\.title)
                == (1...9).map { "Session \($0)" }
        )
        check(
            "menu: Edit has the standard editing commands and a Find submenu",
            itemTitles(menu.items[2].submenu) == [
                "Undo", "Redo", "Cut", "Copy", "Paste", "Select All", "Find",
            ]
        )
        check(
            "menu: View has palette, panes, text size, scrolling and full screen",
            itemTitles(menu.items[3].submenu) == [
                "Command Palette\u{2026}", "Split Right", "Split Down", "Split Left",
                "Split Up", "Zoom Pane", "Equalize Panes", "Panes", "Bigger",
                "Smaller", "Actual Size", "Scroll to Top", "Scroll to Bottom",
                "Scroll Page Up", "Scroll Page Down", "Dim Inactive Panes",
                "Use Glass Panes", "Always Show Pane Header Controls",
                "Enter Full Screen",
            ]
        )
        check(
            "menu: View has no Appearance item",
            !itemTitles(menu.items[3].submenu).contains("Appearance")
                && submenu(titled: "Appearance", in: menu) == nil
        )
        let panes = submenu(titled: "Panes", in: menu)
        check(
            "menu: Panes holds focus and divider commands",
            itemTitles(panes) == [
                "Focus Pane Left", "Focus Pane Right", "Focus Pane Above",
                "Focus Pane Below", "Focus Next Pane", "Focus Previous Pane",
                "Move Divider Left", "Move Divider Right", "Move Divider Up",
                "Move Divider Down",
            ]
        )
        // AppKit appends its own window list after the app's items.
        check(
            "menu: Window has the window commands",
            Array(itemTitles(menu.items[4].submenu).prefix(7)) == [
                "Minimize", "Zoom", "Show Main Window", "Next Window",
                "Previous Window", "Minimize All", "Bring All to Front",
            ]
        )
        check(
            "menu: Help has Help, Keyboard Shortcuts and Diagnostics",
            itemTitles(menu.items[5].submenu)
                == ["daVinci Help", "Keyboard Shortcuts", "Diagnostics"]
        )

        let identifiers = allItems(in: menu).compactMap(\.identifier?.rawValue)
        // The per-pane Settings commands left the menu with the single
        // Settings… item. They stay in the catalogue so a recorded binding
        // still opens its pane.
        let settingsPaneActions: Set<ShortcutAction> = [
            .settingsServer, .settingsGeneral, .settingsInterface,
            .settingsTerminal, .settingsShortcuts, .settingsNotifications,
            .settingsAsk, .settingsRemoteHosts, .settingsDeveloper,
        ]
        let missing = ShortcutAction.allCases
            .filter { !settingsPaneActions.contains($0) }
            .map(\.rawValue)
            .filter { !identifiers.contains($0) }
        check("menu: every other shortcut action has a menu item", missing.isEmpty)
        check(
            "menu: the Settings pane commands stay in the catalogue",
            settingsPaneActions.allSatisfy { ShortcutAction(rawValue: $0.rawValue) == $0 }
        )
        let actionIdentifiers = identifiers.filter { ShortcutAction(rawValue: $0) != nil }
        check(
            "menu: no shortcut action has two menu items",
            Set(actionIdentifiers).count == actionIdentifiers.count
        )
        check(
            "menu: every command item has an accessibility title",
            allItems(in: menu)
                .filter { ShortcutAction(rawValue: $0.identifier?.rawValue ?? "") != nil }
                .allSatisfy { !$0.title.isEmpty }
        )

        let bindings = ShortcutAction.allCases.compactMap {
            ShortcutRegistry.defaults.binding(for: $0)
        }
        check("menu: no two default shortcuts collide", Set(bindings).count == bindings.count)
    }

    // MARK: - Find

    private static func findChecks(_ check: (String, Bool) -> Void) {
        let menu = MainMenuBuilder.make(appName: "daVinci")
        let find = submenu(titled: "Find", in: menu)
        check(
            "menu: Find lists the four search commands",
            itemTitles(find) == [
                "Find\u{2026}", "Find Next", "Find Previous", "Use Selection for Find",
            ]
        )
        check(
            "menu: Find uses Command-F",
            shortcut(named: "find", in: menu)?.keyEquivalent == "f"
                && shortcut(named: "find", in: menu)?.keyEquivalentModifierMask == [.command]
        )
        check(
            "menu: Find Next uses Command-G",
            shortcut(named: "find-next", in: menu)?.keyEquivalent == "g"
                && shortcut(named: "find-next", in: menu)?.keyEquivalentModifierMask == [.command]
        )
        check(
            "menu: Find Previous uses Shift-Command-G",
            shortcut(named: "find-previous", in: menu)?.keyEquivalent == "g"
                && shortcut(named: "find-previous", in: menu)?.keyEquivalentModifierMask
                    == [.command, .shift]
        )
        check(
            "menu: Use Selection for Find uses Command-E",
            shortcut(named: "use-selection-for-find", in: menu)?.keyEquivalent == "e"
                && shortcut(named: "use-selection-for-find", in: menu)?
                    .keyEquivalentModifierMask == [.command]
        )
        check(
            "menu: the find items route through the responder chain",
            shortcut(named: "find", in: menu)?.target == nil
                && shortcut(named: "find", in: menu)?.action
                    == #selector(FindBarController.showFind(_:))
                && shortcut(named: "find-next", in: menu)?.action
                    == #selector(TerminalPaneView.findNext(_:))
        )
    }

    // MARK: - Live bindings

    private static func bindingChecks(_ check: (String, Bool) -> Void) {
        let menu = MainMenuBuilder.make(appName: "daVinci")

        check(
            "menu: the install shows the defaults",
            shortcut(named: "new-tab", in: menu)?.keyEquivalent == "n"
                && shortcut(named: "split-right", in: menu)?.keyEquivalent == "d"
                && shortcut(named: "minimize-window", in: menu)?.keyEquivalent == "m"
        )
        check(
            "menu: Go to Directory avoids Shift-Command-G",
            shortcut(named: "go-to-directory", in: menu)?.keyEquivalent == "o"
                && shortcut(named: "go-to-directory", in: menu)?.keyEquivalentModifierMask
                    == [.command, .shift]
        )

        let rebound = ShortcutRegistry.defaults.applying([
            ShortcutOverride(
                line: 1,
                action: .splitRight,
                binding: try? ShortcutBinding.parse("ctrl+1")
            ),
            ShortcutOverride(line: 2, action: .newTab, binding: nil),
            ShortcutOverride(
                line: 3,
                action: .openSession1,
                binding: try? ShortcutBinding.parse("ctrl+2")
            ),
        ]).registry
        MainMenuBuilder.applyShortcuts(rebound, to: menu)
        check(
            "menu: a rebind updates the item",
            shortcut(named: "split-right", in: menu)?.keyEquivalent == "1"
                && shortcut(named: "split-right", in: menu)?.keyEquivalentModifierMask
                    == [.control]
        )
        check(
            "menu: an unbound action clears its item",
            shortcut(named: "new-tab", in: menu)?.keyEquivalent == ""
        )
        check(
            "menu: a numbered session rebinds its item",
            shortcut(named: "open-session-1", in: menu)?.keyEquivalent == "2"
                && shortcut(named: "open-session-1", in: menu)?
                    .keyEquivalentModifierMask == [.control]
        )
        check(
            "menu: a Settings pane command is not a menu item",
            shortcut(named: "settings-general", in: menu) == nil
                && ShortcutAction(rawValue: "settings-general") != nil
        )

        MainMenuBuilder.applyShortcuts(.defaults, to: menu)
        check(
            "menu: applying the defaults again restores the item",
            shortcut(named: "new-tab", in: menu)?.keyEquivalent == "n"
        )
    }


    // MARK: - Live settings reload

    private static func liveMenuChecks(_ check: (String, Bool) -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-menu-checks-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.toml")
        _ = ConfigWriter.write([], to: url)

        let menu = MainMenuBuilder.make(appName: "daVinci")
        let store = ConfigStore(url: url)
        store.onChange = { config in
            MainMenuBuilder.applyShortcuts(config.shortcuts, to: menu)
        }
        store.start()
        waitUntil { store.config == .default }
        let model = SettingsModel(url: url, config: store.config)
        check(
            "menu: a fresh store shows the default chord",
            shortcut(named: "split-right", in: menu)?.keyEquivalent == "d"
        )

        model.setShortcut(.splitRight, to: ShortcutBinding([.control], .digit1))
        waitUntil { !model.isSaving }
        store.reload()
        check(
            "menu: a settings save updates the menu after reload",
            waitUntil {
                shortcut(named: "split-right", in: menu)?.keyEquivalent == "1"
                    && shortcut(named: "split-right", in: menu)?
                        .keyEquivalentModifierMask == [.control]
            }
        )

        model.setShortcut(.splitRight, to: nil)
        waitUntil { !model.isSaving }
        store.reload()
        check(
            "menu: an unbound setting clears the menu item",
            waitUntil {
                shortcut(named: "split-right", in: menu)?.keyEquivalent == ""
            }
        )
        store.stop()
    }

    private static func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    // MARK: - Key-window routing

    private static func activeWindowChecks(_ check: (String, Bool) -> Void) {
        guard let daemon = try? TemporaryDaemon() else {
            check("menu: key-window test peer starts", false)
            return
        }
        defer { daemon.stop() }
        guard let session = try? TerminalWindowSession(socketPath: daemon.path) else {
            check("menu: key-window test session allocates", false)
            return
        }

        let previousKey = NSApp.keyWindow
        let window = AppWindow.make(version: "test")
        window.isReleasedWhenClosed = false
        session.attach(to: window)
        let delegate = AppDelegate(window: window, terminalSession: session)
        defer {
            window.orderOut(nil)
            previousKey?.makeKeyAndOrderFront(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        session.start()
        let ready = waitUntil {
            NSApp.keyWindow === window && session.isReady
                && session.tabCount == 1 && session.selectedPaneView != nil
        }
        check("menu: terminal window is key and ready", ready)
        guard ready else { return }

        func item(_ command: MenuCommand) -> NSMenuItem {
            let item = NSMenuItem(title: command.rawValue, action: nil, keyEquivalent: "")
            item.representedObject = command.rawValue
            return item
        }
        func perform(_ command: MenuCommand) {
            delegate.performMenuCommand(item(command))
        }
        let scoped: [MenuCommand] = [
            .newSession, .newTab, .closeSession, .closeTab, .renameSession, .goToDirectory,
            .nextTab, .previousTab, .firstSession, .lastSession, .reopen,
            .splitRight, .splitDown, .splitLeft, .splitUp, .closePane,
            .focusLeft, .focusRight, .focusUp, .focusDown,
            .focusNextPane, .focusPreviousPane,
            .resizeLeft, .resizeRight, .resizeUp, .resizeDown,
            .zoomPane, .equalizePanes, .find,
            .scrollToTop, .scrollToBottom, .scrollPageUp, .scrollPageDown,
        ]
        check(
            "menu: key terminal enables session and pane commands",
            scoped.allSatisfy { delegate.validateMenuItem(item($0)) }
        )
        perform(.newSession)
        let twoTabs = waitUntil {
            session.tabCount == 2 && daemon.tabCount() == 2
                && session.selectedPaneView != nil
        }
        check("menu: New Session reaches the key terminal", twoTabs)
        guard twoTabs else { return }

        perform(.firstSession)
        check("menu: First Session selects the first tab", session.selectedTabIndex == 0)
        perform(.nextTab)
        check("menu: Next Session selects the second tab", session.selectedTabIndex == 1)
        perform(.previousTab)
        check("menu: Previous Session selects the first tab", session.selectedTabIndex == 0)

        // Use the real Settings controller with a scratch config; do not
        // start the application's config store, launch agent or hotkeys.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-menu-focus-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.toml")
        _ = ConfigWriter.write([], to: url)
        let settings = SettingsWindowController(model: SettingsModel(url: url, config: .default))
        defer { settings.window?.orderOut(nil) }
        settings.show()
        let settingsKey = waitUntil {
            settings.window != nil && NSApp.keyWindow === settings.window
        }
        check("menu: Settings takes key status", settingsKey)
        guard settingsKey else { return }

        check(
            "menu: Settings disables every scoped session and pane command",
            scoped.allSatisfy { !delegate.validateMenuItem(item($0)) }
        )
        check(
            "menu: Settings leaves global and window commands enabled",
            [MenuCommand.newWindow, .settings, .help, .closeWindow].allSatisfy {
                delegate.validateMenuItem(item($0))
            }
        )

        let tabsBefore = daemon.tabIDs()
        let panesBefore = daemon.panes
        let selectedBefore = session.selectedTabIndex
        let zoomBefore = session.selectedWorkspaceView?.splitLayout.zoomed
        // Invoke the action directly as well as validating it. An action
        // delivered with stale menu state must not reach the background tab.
        perform(.nextTab)
        check("menu: direct Next Session cannot change background selection",
              session.selectedTabIndex == selectedBefore)
        perform(.lastSession)
        check("menu: direct Last Session cannot change background selection",
              session.selectedTabIndex == selectedBefore)
        let windowsBeforeDirectory = Set(NSApp.windows.filter { $0.isVisible }.map { ObjectIdentifier($0) })
        perform(.goToDirectory)
        let directoryPanelOpened = waitUntil(timeout: 0.5) {
            Set(NSApp.windows.filter { $0.isVisible }.map { ObjectIdentifier($0) }) != windowsBeforeDirectory
                || NSApp.keyWindow !== settings.window
        }
        check("menu: direct Go to Directory cannot open a panel without a terminal", !directoryPanelOpened)
        if directoryPanelOpened {
            // Avoid leaving a modal panel behind if the regression returns.
            for panel in NSApp.windows.compactMap({ $0 as? NSOpenPanel }) where panel.isVisible {
                panel.cancel(nil)
            }
            return
        }
        perform(.newSession)
        perform(.closeSession)
        perform(.splitRight)
        perform(.closePane)
        perform(.zoomPane)
        let mutated = waitUntil(timeout: 0.5) {
            daemon.tabIDs() != tabsBefore || daemon.panes != panesBefore
                || session.tabCount != tabsBefore.count
                || session.selectedTabIndex != selectedBefore
                || session.selectedWorkspaceView?.splitLayout.zoomed != zoomBefore
        }
        check("menu: direct commands leave background tabs and panes unchanged", !mutated)

        settings.window?.orderOut(nil)
        window.makeKeyAndOrderFront(nil)
        let terminalKey = waitUntil { NSApp.keyWindow === window }
        check("menu: terminal regains key status", terminalKey)
        guard terminalKey else { return }
        check(
            "menu: returning to terminal re-enables scoped commands",
            scoped.allSatisfy { delegate.validateMenuItem(item($0)) }
        )
        perform(.lastSession)
        check("menu: Last Session works after focus returns", session.selectedTabIndex == 1)
        perform(.closeSession)
        check(
            "menu: Close Session works after focus returns",
            waitUntil { session.tabCount == 1 && daemon.tabCount() == 1 }
        )
    }

    // MARK: - Key equivalents

    private static func keyEquivalentChecks(_ check: (String, Bool) -> Void) {
        let target = CommandTarget()
        let menu = MainMenuBuilder.make(appName: "daVinci", commandTarget: target)
        let saved = NSApp.mainMenu
        NSApp.mainMenu = menu
        defer { NSApp.mainMenu = saved }

        let view = TerminalInputView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        let split = event(characters: "d", keyCode: 0x02, flags: [.command])
        check(
            "menu: the terminal declines a menu chord",
            view.performKeyEquivalent(with: split) == false
        )
        check(
            "menu: the menu bar takes the declined chord",
            menu.performKeyEquivalent(with: split) && target.commands.contains("splitRight")
        )

        let plain = event(characters: "d", keyCode: 0x02, flags: [])
        check(
            "menu: the menu bar ignores plain typing",
            !menu.performKeyEquivalent(with: plain)
        )
    }

    // MARK: - Symbols

    private static func symbolChecks(_ check: (String, Bool) -> Void) {
        let names = [
            "plus.rectangle", "macwindow.badge.plus", "xmark.rectangle",
            "rectangle.split.2x1", "rectangle.split.1x2",
            "arrow.up.left.and.arrow.down.right", "command", "folder", "pencil",
            "network", "arrow.uturn.backward",
        ]
        let missing = names.filter {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil
        }
        check("menu: every command symbol resolves", missing.isEmpty)

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let menu = MainMenuBuilder.make(appName: "daVinci")
            let custom = ["new-tab", "new-window", "close-session", "split-right",
                          "split-down", "zoom-pane", "finder", "go-to-directory",
                          "rename-session", "add-remote-host", "reopen-closed-pane"]
            check(
                "menu: macOS 26 custom items carry their symbol",
                custom.allSatisfy { shortcut(named: $0, in: menu)?.image != nil }
            )
            let settings = menu.items.first?.submenu?.items
                .first { $0.title == "Settings\u{2026}" }
            check(
                "menu: Settings shows the spoked gear on macOS 26 and later",
                settings?.image != nil
                    && settings?.image?.accessibilityDescription == "Settings"
            )
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) {
                check(
                    "menu: Settings asks AppKit to keep its image visible",
                    settings?.preferredImageVisibility == .visible
                )
            }
            #endif
        }
        #endif
    }

    // MARK: - Responder chain

    private static func clipboardChecks(_ check: (String, Bool) -> Void) {
        let menu = MainMenuBuilder.make(appName: "daVinci")
        let edit = menu.items.first { $0.submenu?.title == "Edit" }?.submenu
        check(
            "menu: Copy and Paste keep the standard selector and a nil target",
            edit?.items.contains {
                $0.action == #selector(NSText.copy(_:)) && $0.target == nil
            } == true
                && edit?.items.contains {
                    $0.action == #selector(NSText.paste(_:)) && $0.target == nil
                } == true
        )

        check(
            "menu: the terminal pane answers copy: and paste:",
            TerminalPaneView.instancesRespond(to: #selector(NSText.copy(_:)))
                && TerminalPaneView.instancesRespond(to: #selector(NSText.paste(_:)))
        )
    }

    // MARK: - Helpers

    private static func itemTitles(_ menu: NSMenu?) -> [String] {
        (menu?.items ?? []).filter { !$0.isSeparatorItem }.map(\.title)
    }

    private static func submenu(titled title: String, in menu: NSMenu) -> NSMenu? {
        for item in menu.items {
            if let submenu = item.submenu {
                if submenu.title == title { return submenu }
                if let found = self.submenu(titled: title, in: submenu) { return found }
            }
        }
        return nil
    }

    private static func allItems(in menu: NSMenu) -> [NSMenuItem] {
        menu.items + menu.items.compactMap(\.submenu).flatMap(allItems)
    }

    private static func shortcut(named name: String, in menu: NSMenu) -> NSMenuItem? {
        allItems(in: menu).first { $0.identifier?.rawValue == name }
    }

    private static func event(
        characters: String,
        keyCode: UInt16,
        flags: NSEvent.ModifierFlags
    ) -> NSEvent {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ) else {
            fatalError("could not build a synthetic key event")
        }
        return event
    }

    @MainActor
    private final class CommandTarget: NSObject {
        var commands: [String] = []

        @objc func performMenuCommand(_ sender: Any?) {
            if let raw = (sender as? NSMenuItem)?.representedObject as? String {
                commands.append(raw)
            }
        }
    }
}
