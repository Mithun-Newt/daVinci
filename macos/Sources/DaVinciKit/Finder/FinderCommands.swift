import Foundation

/// Named workspace commands the finder can surface.
///
/// The catalog owns names and shortcuts only. Choosing one hands its raw value
/// to `FinderAction.runCommand`, and the host decides whether it can act. That
/// keeps the finder independent of the tab, split and window implementations.
public enum FinderCommand: String, CaseIterable, Sendable {
    case newTab = "new-tab"
    case newWindow = "new-window"
    case splitRight = "split-right"
    case splitDown = "split-down"
    case closePane = "close-pane"
    case nextTab = "next-tab"
    case previousTab = "previous-tab"
    case find = "find"
    case finder = "finder"
    case ask = "ask"
    case settingsAsk = "settings-ask"
    case agentsSettings = "agents-settings"
    case toggleFullScreen = "toggle-full-screen"

    public var title: String {
        switch self {
        case .newTab: "New Tab"
        case .newWindow: "New Window"
        case .splitRight: "Split Right"
        case .splitDown: "Split Down"
        case .closePane: "Close Pane"
        case .nextTab: "Next Tab"
        case .previousTab: "Previous Tab"
        case .find: "Find in Terminal"
        case .finder: "Command Palette"
        case .ask: "Ask daVinci"
        case .settingsAsk: "Ask daVinci Settings"
        case .agentsSettings: "Agents Settings"
        case .toggleFullScreen: "Toggle Full Screen"
        }
    }

    public var detail: String {
        switch self {
        case .newTab: "Open a tab in this window"
        case .newWindow: "Open another window"
        case .splitRight: "Split the focused pane to the right"
        case .splitDown: "Split the focused pane below"
        case .closePane: "Close the focused pane"
        case .nextTab: "Select the next tab"
        case .previousTab: "Select the previous tab"
        case .find: "Search screen and history"
        case .finder: "Search every pane, tab, window, directory and command"
        case .ask: "Type a request or command"
        case .settingsAsk: "Open Settings on Ask daVinci"
        case .agentsSettings: "Open Settings on Agents"
        case .toggleFullScreen: "Fill the screen with this window"
        }
    }

    public var keywords: [String] {
        switch self {
        case .newTab: ["create", "open", "tab"]
        case .newWindow: ["create", "open", "window"]
        case .splitRight: ["divide", "pane", "vertical", "right"]
        case .splitDown: ["divide", "pane", "horizontal", "below"]
        case .closePane: ["quit", "pane", "remove"]
        case .nextTab: ["tab", "forward", "cycle"]
        case .previousTab: ["tab", "back", "cycle"]
        case .find: ["search", "text", "history"]
        case .finder: ["command", "palette", "search", "jump"]
        case .ask: ["ask", "type", "voice", "talk", "request"]
        case .settingsAsk: ["ask", "voice", "ai", "brain", "settings"]
        case .agentsSettings: ["agents", "mcp", "setup", "settings"]
        case .toggleFullScreen: ["window", "screen", "zoom"]
        }
    }

    /// The shortcut currently bound to this command. A device-bound action
    /// has one at all times; the optional result keeps the row honest if a
    /// future command has no default.
    public func shortcut(using registry: ShortcutRegistry) -> FinderShortcut? {
        guard let action = ShortcutAction(rawValue: rawValue) else { return nil }
        return registry.binding(for: action)?.finderShortcut
    }

    /// The default catalog row. Kept for callers that only need the built-in
    /// chord table.
    public var shortcut: FinderShortcut {
        shortcut(using: .defaults)
            ?? ShortcutAction(rawValue: rawValue)?.defaultBinding?.finderShortcut
            ?? FinderShortcut("", .command)
    }

    public var item: FinderItem {
        item(shortcuts: .defaults)
    }

    public func item(shortcuts: ShortcutRegistry) -> FinderItem {
        FinderItem(
            id: .command(rawValue),
            kind: .command,
            title: title,
            detail: detail,
            shortcut: shortcut(using: shortcuts),
            keywords: keywords,
            action: .runCommand(rawValue)
        )
    }
}

/// The built-in command rows, in catalog order.
public enum FinderCommandCatalog {
    public static var items: [FinderItem] {
        items(shortcuts: .defaults)
    }

    /// Rows that show the user's live bindings, so a rebound or freed action
    /// is reflected the next time the Finder opens.
    public static func items(shortcuts: ShortcutRegistry) -> [FinderItem] {
        FinderCommand.allCases.map { $0.item(shortcuts: shortcuts) }
    }
}
