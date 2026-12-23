import Foundation

/// Every command a user can rebind. The raw value is the stable name used as
/// `shortcut.<name>` in the settings file, so a binding survives renames of
/// the menu title. Raw values never change once shipped; `new-tab` keeps its
/// name although the app now calls it a session.
///
/// Every action has a handler: a menu item in the menu where it belongs, or a
/// responder-chain selector on the focused terminal. The catalogue and the
/// menu bar are checked against each other in `ShortcutChecks` and
/// `MenuChecks`, so a command cannot exist in only one of them.
public enum ShortcutAction: String, CaseIterable, Hashable, Sendable, Identifiable {
    // App
    case about = "about"
    case checkForUpdates = "check-for-updates"
    case settings = "settings"
    case commandPalette = "finder"
    case ask = "ask"
    case showMainWindow = "show-main-window"
    case hide = "hide"
    case hideOthers = "hide-others"
    case showAll = "show-all"
    case quit = "quit"

    // Window
    case newWindow = "new-window"
    case closeWindow = "close-window"
    case minimizeWindow = "minimize-window"
    case zoomWindow = "zoom-window"
    case toggleFullScreen = "toggle-full-screen"
    case bringAllToFront = "bring-all-to-front"
    case nextWindow = "next-window"
    case previousWindow = "previous-window"
    case minimizeAllWindows = "minimize-all-windows"

    // Session
    case newTab = "new-tab"
    case closeSession = "close-session"
    case renameSession = "rename-session"
    case nextTab = "next-tab"
    case previousTab = "previous-tab"
    case firstSession = "first-session"
    case lastSession = "last-session"
    case openSession1 = "open-session-1"
    case openSession2 = "open-session-2"
    case openSession3 = "open-session-3"
    case openSession4 = "open-session-4"
    case openSession5 = "open-session-5"
    case openSession6 = "open-session-6"
    case openSession7 = "open-session-7"
    case openSession8 = "open-session-8"
    case openSession9 = "open-session-9"
    case goToDirectory = "go-to-directory"

    // Pane
    case splitRight = "split-right"
    case splitDown = "split-down"
    case splitLeft = "split-left"
    case splitUp = "split-up"
    case closePane = "close-pane"
    case reopenClosedPane = "reopen-closed-pane"
    case zoomPane = "zoom-pane"
    case equalizePanes = "equalize-panes"
    case focusLeft = "focus-left"
    case focusRight = "focus-right"
    case focusUp = "focus-up"
    case focusDown = "focus-down"
    case focusNextPane = "focus-next-pane"
    case focusPreviousPane = "focus-previous-pane"
    case resizeLeft = "resize-pane-left"
    case resizeRight = "resize-pane-right"
    case resizeUp = "resize-pane-up"
    case resizeDown = "resize-pane-down"

    // View
    case toggleDimInactivePanes = "toggle-dim-inactive-panes"
    case toggleGlassPanes = "toggle-glass-panes"
    case togglePaneHeaderControls = "toggle-pane-header-controls"

    // Terminal
    case find = "find"
    case findNext = "find-next"
    case findPrevious = "find-previous"
    case useSelectionForFind = "use-selection-for-find"
    case increaseFontSize = "increase-font-size"
    case decreaseFontSize = "decrease-font-size"
    case resetFontSize = "reset-font-size"
    case copy = "copy"
    case paste = "paste"
    case selectAll = "select-all"
    case scrollToTop = "scroll-to-top"
    case scrollToBottom = "scroll-to-bottom"
    case scrollPageUp = "scroll-page-up"
    case scrollPageDown = "scroll-page-down"

    // Settings: one action per pane the window really has.
    case settingsServer = "settings-server"
    case settingsGeneral = "settings-general"
    case settingsInterface = "settings-interface"
    case settingsTerminal = "settings-terminal"
    case settingsShortcuts = "settings-shortcuts"
    case settingsNotifications = "settings-notifications"
    case settingsAsk = "settings-ask"
    case agentsSettings = "agents-settings"
    case settingsRemoteHosts = "settings-remote-hosts"
    case settingsDeveloper = "settings-developer"

    // Remote
    case addRemoteHost = "add-remote-host"

    // Help
    case help = "help"
    case keyboardShortcuts = "keyboard-shortcuts"
    case diagnostics = "diagnostics"

    /// The old Swift name for the command palette action, kept for callers
    /// that predate the rename.
    public static let finder = ShortcutAction.commandPalette

    public var id: String { rawValue }

    /// The session number in the name, or nil for another action. The first
    /// nine open-session actions fill the numbered half of the Session group.
    public var sessionNumber: Int? {
        switch self {
        case .openSession1: 1
        case .openSession2: 2
        case .openSession3: 3
        case .openSession4: 4
        case .openSession5: 5
        case .openSession6: 6
        case .openSession7: 7
        case .openSession8: 8
        case .openSession9: 9
        default: nil
        }
    }

    /// The Settings pane this action opens, when it is one of the pane
    /// commands. The value is `SettingsPane.rawValue`.
    public var settingsSection: String? {
        switch self {
        case .settingsServer: "server"
        case .settingsGeneral: "general"
        case .settingsInterface: "interface"
        case .settingsTerminal: "terminal"
        case .settingsShortcuts: "shortcuts"
        case .settingsNotifications: "notifications"
        case .settingsAsk: "ask"
        case .agentsSettings: "agents"
        case .settingsRemoteHosts: "machines"
        case .settingsDeveloper: "developer"
        default: nil
        }
    }

    /// The settings sections, in the order the Shortcuts page shows them.
    /// Window leads because its commands are the ones people re-record most
    /// often; Find is its own section rather than part of the terminal block.
    /// The page's Global and Custom sections are not actions.
    public enum Group: String, CaseIterable, Sendable, Identifiable {
        case window = "Window"
        case app = "App"
        case session = "Sessions"
        case pane = "Panes"
        case terminal = "Terminal"
        case find = "Find"
        case settings = "Settings"

        public var id: String { rawValue }

        public var actions: [ShortcutAction] {
            ShortcutAction.allCases.filter { $0.group == self }
        }
    }

    public var group: Group {
        switch self {
        case .about, .checkForUpdates, .settings, .commandPalette, .ask, .showMainWindow,
             .hide, .hideOthers, .showAll, .quit,
             .help, .keyboardShortcuts, .diagnostics:
            .app
        case .newWindow, .closeWindow, .minimizeWindow, .zoomWindow, .toggleFullScreen,
             .bringAllToFront, .nextWindow, .previousWindow, .minimizeAllWindows:
            .window
        case .newTab, .closeSession, .renameSession, .nextTab, .previousTab, .firstSession,
             .lastSession, .openSession1, .openSession2, .openSession3, .openSession4,
             .openSession5, .openSession6, .openSession7, .openSession8, .openSession9,
             .goToDirectory, .addRemoteHost:
            .session
        case .splitRight, .splitDown, .splitLeft, .splitUp, .closePane, .reopenClosedPane,
             .zoomPane, .equalizePanes, .focusLeft, .focusRight, .focusUp, .focusDown,
             .focusNextPane, .focusPreviousPane, .resizeLeft, .resizeRight, .resizeUp,
             .resizeDown, .toggleDimInactivePanes, .toggleGlassPanes,
             .togglePaneHeaderControls:
            .pane
        case .increaseFontSize, .decreaseFontSize, .resetFontSize, .copy, .paste,
             .selectAll, .scrollToTop, .scrollToBottom, .scrollPageUp, .scrollPageDown:
            .terminal
        case .find, .findNext, .findPrevious, .useSelectionForFind:
            .find
        case .settingsServer, .settingsGeneral, .settingsInterface,
             .settingsTerminal, .settingsShortcuts, .settingsNotifications,
             .settingsAsk, .agentsSettings, .settingsRemoteHosts, .settingsDeveloper:
            .settings
        }
    }

    public var title: String {
        switch self {
        case .about: "About daVinci"
        case .checkForUpdates: "Check for Updates\u{2026}"
        case .settings: "Settings\u{2026}"
        case .commandPalette: "Command Palette\u{2026}"
        case .ask: "Ask daVinci\u{2026}"
        case .showMainWindow: "Show Main Window"
        case .hide: "Hide daVinci"
        case .hideOthers: "Hide Others"
        case .showAll: "Show All"
        case .quit: "Quit daVinci"
        case .newWindow: "New Window"
        case .closeWindow: "Close Window"
        case .minimizeWindow: "Minimize Window"
        case .zoomWindow: "Zoom Window"
        case .toggleFullScreen: "Toggle Full Screen"
        case .bringAllToFront: "Bring All to Front"
        case .nextWindow: "Next Window"
        case .previousWindow: "Previous Window"
        case .minimizeAllWindows: "Minimize All Windows"
        case .newTab: "New Session"
        case .closeSession: "Close Session"
        case .renameSession: "Rename Session\u{2026}"
        case .nextTab: "Next Session"
        case .previousTab: "Previous Session"
        case .firstSession: "First Session"
        case .lastSession: "Last Session"
        case .openSession1: "Session 1"
        case .openSession2: "Session 2"
        case .openSession3: "Session 3"
        case .openSession4: "Session 4"
        case .openSession5: "Session 5"
        case .openSession6: "Session 6"
        case .openSession7: "Session 7"
        case .openSession8: "Session 8"
        case .openSession9: "Session 9"
        case .goToDirectory: "Go to Directory\u{2026}"
        case .splitRight: "Split Right"
        case .splitDown: "Split Down"
        case .splitLeft: "Split Left"
        case .splitUp: "Split Up"
        case .closePane: "Close Pane"
        case .reopenClosedPane: "Reopen Closed Pane"
        case .zoomPane: "Zoom Pane"
        case .equalizePanes: "Equalize Panes"
        case .focusLeft: "Focus Pane Left"
        case .focusRight: "Focus Pane Right"
        case .focusUp: "Focus Pane Above"
        case .focusDown: "Focus Pane Below"
        case .focusNextPane: "Focus Next Pane"
        case .focusPreviousPane: "Focus Previous Pane"
        case .resizeLeft: "Move Divider Left"
        case .resizeRight: "Move Divider Right"
        case .resizeUp: "Move Divider Up"
        case .resizeDown: "Move Divider Down"
        case .toggleDimInactivePanes: "Dim Inactive Panes"
        case .toggleGlassPanes: "Use Glass Panes"
        case .togglePaneHeaderControls: "Always Show Pane Header Controls"
        case .find: "Find\u{2026}"
        case .findNext: "Find Next"
        case .findPrevious: "Find Previous"
        case .useSelectionForFind: "Use Selection for Find"
        case .increaseFontSize: "Increase Font Size"
        case .decreaseFontSize: "Decrease Font Size"
        case .resetFontSize: "Actual Size"
        case .copy: "Copy"
        case .paste: "Paste"
        case .selectAll: "Select All"
        case .scrollToTop: "Scroll to Top"
        case .scrollToBottom: "Scroll to Bottom"
        case .scrollPageUp: "Scroll Page Up"
        case .scrollPageDown: "Scroll Page Down"
        case .settingsServer: "Server"
        case .settingsGeneral: "General"
        case .settingsInterface: "Interface"
        case .settingsTerminal: "Terminal"
        case .settingsShortcuts: "Shortcuts"
        case .settingsNotifications: "Notifications"
        case .settingsAsk: "Ask daVinci"
        case .agentsSettings: "Agents Settings\u{2026}"
        case .settingsRemoteHosts: "Remote Hosts"
        case .settingsDeveloper: "Developer"
        case .addRemoteHost: "Add Remote Host\u{2026}"
        case .help: "daVinci Help"
        case .keyboardShortcuts: "Keyboard Shortcuts"
        case .diagnostics: "Diagnostics"
        }
    }

    public var detail: String {
        switch self {
        case .about: "Show the app version and credits"
        case .checkForUpdates: "Look for a newer daVinci now"
        case .settings: "Open the Settings window"
        case .commandPalette: "Search every pane, session, window, directory and command"
        case .ask: "Type a request or command"
        case .showMainWindow: "Bring the main window forward"
        case .hide: "Hide every daVinci window"
        case .hideOthers: "Hide every other app"
        case .showAll: "Show the windows hidden with Hide Others"
        case .quit: "Quit daVinci"
        case .newWindow: "Open another window"
        case .closeWindow: "Put the window away; its programs keep running"
        case .minimizeWindow: "Minimize the window to the Dock"
        case .zoomWindow: "Let the window fill the screen area"
        case .toggleFullScreen: "Fill the screen with this window"
        case .bringAllToFront: "Bring every daVinci window forward"
        case .nextWindow: "Show the next window"
        case .previousWindow: "Show the previous window"
        case .minimizeAllWindows: "Minimize every terminal window"
        case .newTab: "Start a session in this window"
        case .closeSession: "End the session and its programs"
        case .renameSession: "Give the session a new name"
        case .nextTab: "Show the next session"
        case .previousTab: "Show the previous session"
        case .firstSession: "Show the first session"
        case .lastSession: "Show the last session"
        case .openSession1, .openSession2, .openSession3, .openSession4, .openSession5,
             .openSession6, .openSession7, .openSession8, .openSession9:
            "Show a session by its position"
        case .goToDirectory: "Open a directory in a new session"
        case .splitRight: "Split the focused pane to the right"
        case .splitDown: "Split the focused pane below"
        case .splitLeft: "Split the focused pane to the left"
        case .splitUp: "Split the focused pane above"
        case .closePane: "Close the focused pane"
        case .reopenClosedPane: "Bring back the last pane or session you closed"
        case .zoomPane: "Show only the focused pane, or show all again"
        case .equalizePanes: "Give every pane the same size"
        case .focusLeft: "Focus the pane to the left"
        case .focusRight: "Focus the pane to the right"
        case .focusUp: "Focus the pane above"
        case .focusDown: "Focus the pane below"
        case .focusNextPane: "Focus the next pane in reading order"
        case .focusPreviousPane: "Focus the previous pane in reading order"
        case .resizeLeft: "Move the nearest vertical divider left"
        case .resizeRight: "Move the nearest vertical divider right"
        case .resizeUp: "Move the nearest horizontal divider up"
        case .resizeDown: "Move the nearest horizontal divider down"
        case .toggleDimInactivePanes: "Dim panes that do not have focus"
        case .toggleGlassPanes: "Draw pane paper as glass or as opaque paper"
        case .togglePaneHeaderControls: "Show the header controls on every pane"
        case .find: "Search the screen and history"
        case .findNext: "Select the next match"
        case .findPrevious: "Select the previous match"
        case .useSelectionForFind: "Search for the selected text"
        case .increaseFontSize: "Make terminal text larger"
        case .decreaseFontSize: "Make terminal text smaller"
        case .resetFontSize: "Return to the configured font size"
        case .copy: "Copy the selection to the clipboard"
        case .paste: "Paste the clipboard into the program"
        case .selectAll: "Select every retained line"
        case .scrollToTop: "Show the oldest retained line"
        case .scrollToBottom: "Return to live output"
        case .scrollPageUp: "Move back by one screen"
        case .scrollPageDown: "Move forward by one screen"
        case .settingsServer: "Open Settings on Server"
        case .settingsGeneral: "Open Settings on General"
        case .settingsInterface: "Open Settings on Interface"
        case .settingsTerminal: "Open Settings on Terminal"
        case .settingsShortcuts: "Open Settings on Shortcuts"
        case .settingsNotifications: "Open Settings on Notifications"
        case .settingsAsk: "Open Settings on Ask daVinci"
        case .agentsSettings: "Open Settings on Agents"
        case .settingsRemoteHosts: "Open Settings on Remote Hosts"
        case .settingsDeveloper: "Open Settings on Developer"
        case .addRemoteHost: "Connect to a machine over SSH"
        case .help: "Open the user guide"
        case .keyboardShortcuts: "Open the shortcut catalogue"
        case .diagnostics: "Open the daemon diagnostics in Settings"
        }
    }

    /// Defaults use hardware keys, so they read the same on every layout.
    /// `nil` ships unbound; the user can record one in Settings.
    public var defaultBinding: ShortcutBinding? {
        switch self {
        case .about, .checkForUpdates, .showMainWindow, .showAll,
             .ask, .agentsSettings,
             .zoomWindow, .bringAllToFront, .minimizeAllWindows,
             .renameSession, .firstSession, .lastSession,
             .splitLeft, .splitUp,
             .toggleDimInactivePanes, .toggleGlassPanes, .togglePaneHeaderControls,
             .settingsServer, .settingsGeneral, .settingsInterface,
             .settingsTerminal, .settingsShortcuts, .settingsNotifications,
             .settingsAsk, .settingsRemoteHosts, .settingsDeveloper, .addRemoteHost,
             .keyboardShortcuts, .diagnostics:
            nil
        case .settings: ShortcutBinding(.command, .comma)
        case .commandPalette: ShortcutBinding(.command, .k)
        case .hide: ShortcutBinding(.command, .h)
        case .hideOthers: ShortcutBinding([.command, .option], .h)
        case .quit: ShortcutBinding(.command, .q)
        case .newWindow: ShortcutBinding([.command, .shift], .n)
        case .closeWindow: ShortcutBinding(.command, .w)
        case .minimizeWindow: ShortcutBinding(.command, .m)
        case .toggleFullScreen: ShortcutBinding([.control, .command], .f)
        case .nextWindow: ShortcutBinding(.command, .backquote)
        case .previousWindow: ShortcutBinding([.command, .shift], .backquote)
        case .newTab: ShortcutBinding(.command, .n)
        case .closeSession: ShortcutBinding([.command, .shift], .w)
        case .nextTab: ShortcutBinding(.control, .tab)
        case .previousTab: ShortcutBinding([.control, .shift], .tab)
        case .openSession1: ShortcutBinding(.command, .digit1)
        case .openSession2: ShortcutBinding(.command, .digit2)
        case .openSession3: ShortcutBinding(.command, .digit3)
        case .openSession4: ShortcutBinding(.command, .digit4)
        case .openSession5: ShortcutBinding(.command, .digit5)
        case .openSession6: ShortcutBinding(.command, .digit6)
        case .openSession7: ShortcutBinding(.command, .digit7)
        case .openSession8: ShortcutBinding(.command, .digit8)
        case .openSession9: ShortcutBinding(.command, .digit9)
        case .goToDirectory: ShortcutBinding([.command, .shift], .o)
        case .splitRight: ShortcutBinding(.command, .d)
        case .splitDown: ShortcutBinding([.command, .shift], .d)
        case .closePane: ShortcutBinding([.command, .option], .w)
        case .reopenClosedPane: ShortcutBinding([.command, .shift], .t)
        case .zoomPane: ShortcutBinding([.command, .shift], .returnKey)
        case .equalizePanes: ShortcutBinding([.control, .command], .equal)
        case .focusLeft: ShortcutBinding([.command, .option], .left)
        case .focusRight: ShortcutBinding([.command, .option], .right)
        case .focusUp: ShortcutBinding([.command, .option], .up)
        case .focusDown: ShortcutBinding([.command, .option], .down)
        case .focusNextPane: ShortcutBinding(.command, .rightBracket)
        case .focusPreviousPane: ShortcutBinding(.command, .leftBracket)
        case .resizeLeft: ShortcutBinding([.control, .command], .left)
        case .resizeRight: ShortcutBinding([.control, .command], .right)
        case .resizeUp: ShortcutBinding([.control, .command], .up)
        case .resizeDown: ShortcutBinding([.control, .command], .down)
        case .find: ShortcutBinding(.command, .f)
        case .findNext: ShortcutBinding(.command, .g)
        case .findPrevious: ShortcutBinding([.command, .shift], .g)
        case .useSelectionForFind: ShortcutBinding(.command, .e)
        case .increaseFontSize: ShortcutBinding(.command, .equal)
        case .decreaseFontSize: ShortcutBinding(.command, .minus)
        case .resetFontSize: ShortcutBinding(.command, .digit0)
        case .copy: ShortcutBinding(.command, .c)
        case .paste: ShortcutBinding(.command, .v)
        case .selectAll: ShortcutBinding(.command, .a)
        case .scrollToTop: ShortcutBinding(.command, .up)
        case .scrollToBottom: ShortcutBinding(.command, .down)
        case .scrollPageUp: ShortcutBinding(.option, .pageUp)
        case .scrollPageDown: ShortcutBinding(.option, .pageDown)
        case .help: ShortcutBinding([.command, .shift], .slash)
        }
    }
}

public extension Notification.Name {
    /// Posted when a bound shortcut fires. Workspace code observes this and
    /// performs the action; the shortcut module owns no panes or tabs.
    static let davinciShortcutAction = Notification.Name("davinci.shortcut.action")
}
