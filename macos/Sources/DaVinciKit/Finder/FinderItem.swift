import Foundation

/// Stable identity for a finder row.
///
/// Hosts build IDs from their own identity (`pane:<uuid>`, `tab:<uuid>`,
/// `command:<name>`, `directory:<path>`) so a row keeps its identity while the
/// query changes and a rebuilt index does not reorder equal results.
public struct FinderItemID: Hashable, Sendable, Comparable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public static func < (lhs: FinderItemID, rhs: FinderItemID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public static func pane(_ id: UUID) -> FinderItemID { .init("pane:\(id.uuidString)") }
    public static func tab(_ id: UUID) -> FinderItemID { .init("tab:\(id.uuidString)") }
    public static func window(_ id: UUID) -> FinderItemID { .init("window:\(id.uuidString)") }
    public static func directory(_ path: String) -> FinderItemID { .init("directory:\(path)") }
    public static func command(_ name: String) -> FinderItemID { .init("command:\(name)") }
    public static func bookmark(_ id: UUID) -> FinderItemID { .init("bookmark:\(id.uuidString)") }
    public static func browserHistory(_ id: UUID) -> FinderItemID { .init("browser-history:\(id.uuidString)") }
    public static func machine(_ host: MachineHost) -> FinderItemID { .init("machine:\(host.rawValue)") }
    public static let connectMachine = FinderItemID("machine:connect")
}

/// What a finder row points at. The order is the order rows are grouped in
/// when a host supplies them together.
public enum FinderItemKind: String, CaseIterable, Sendable {
    case pane
    case tab
    case hiddenWindow
    case recentDirectory
    case bookmark
    case browserHistory
    case command
    case machine

    /// Short label shown at the leading edge of a row.
    public var label: String {
        switch self {
        case .pane: "Pane"
        case .tab: "Tab"
        case .hiddenWindow: "Window"
        case .recentDirectory: "Directory"
        case .bookmark: "Bookmark"
        case .browserHistory: "History"
        case .command: "Command"
        case .machine: "Machine"
        }
    }
}

/// A keyboard shortcut displayed next to a result.
///
/// The daemon encodes keys; this value only describes a shortcut for the
/// picker. `display` is the menu form (Control, Option, Shift, Command) so the
/// finder never invents a different order from the menu bar.
public struct FinderShortcut: Hashable, Sendable {
    public enum Modifier: String, CaseIterable, Sendable {
        case control
        case option
        case shift
        case command

        public var symbol: String {
            switch self {
            case .control: "\u{2303}" // ⌃
            case .option: "\u{2325}" // ⌥
            case .shift: "\u{21E7}" // ⇧
            case .command: "\u{2318}" // ⌘
            }
        }
    }

    public let modifiers: Set<Modifier>
    public let key: String

    public init(_ key: String, _ modifiers: Modifier...) {
        self.init(key: key, modifiers: Set(modifiers))
    }

    public init(key: String, modifiers: Set<Modifier>) {
        self.key = key
        self.modifiers = modifiers
    }

    /// Modifiers in menu order, then the key glyph or upper-case letter.
    public var display: String {
        let symbols = Modifier.allCases
            .filter { modifiers.contains($0) }
            .map(\.symbol)
            .joined()
        return symbols + Self.displayKey(key)
    }

    private static func displayKey(_ key: String) -> String {
        switch key.lowercased() {
        case "return", "enter": "\u{21A9}" // ↩
        case "escape", "esc": "\u{238B}" // ⎋
        case "tab": "\u{21E5}" // ⇥
        case "space": "Space"
        case "delete", "backspace": "\u{232B}" // ⌫
        case "up": "\u{2191}"
        case "down": "\u{2193}"
        case "left": "\u{2190}"
        case "right": "\u{2192}"
        default: key.uppercased()
        }
    }
}

/// What choosing a result asks the host to do.
///
/// These are opaque locations and commands, not references to a split tree or
/// command implementation. The host resolves them against the objects it
/// owns, so the finder itself never mutates workspace state.
public enum FinderAction: Equatable, Sendable {
    case focusPane(UUID)
    case selectTab(UUID)
    case showHiddenWindow(UUID)
    case openDirectory(String)
    case openURL(URL)
    case runCommand(String)
    /// Open a window on an existing machine.
    case focusMachine(MachineID)
    /// Connect to a host typed into the field.
    case connectMachine(MachineHost)
    /// Ask for a host, then connect.
    case promptConnectMachine
}

/// One searchable row.
public struct FinderItem: Identifiable, Equatable, Sendable {
    /// True when choosing the row opens a further choice instead of acting,
    /// so the palette shows `›` in place of a shortcut.
    public var opensSubmenu: Bool { action == .promptConnectMachine }

    public let id: FinderItemID
    public let kind: FinderItemKind
    public let title: String
    public let detail: String
    public let shortcut: FinderShortcut?
    public let keywords: [String]
    public let action: FinderAction

    public init(
        id: FinderItemID,
        kind: FinderItemKind,
        title: String,
        detail: String = "",
        shortcut: FinderShortcut? = nil,
        keywords: [String] = [],
        action: FinderAction
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.shortcut = shortcut
        self.keywords = keywords
        self.action = action
    }
}

extension FinderItem {
    public static func pane(id: UUID, title: String, directory: String) -> FinderItem {
        FinderItem(
            id: .pane(id),
            kind: .pane,
            title: title,
            detail: directory,
            action: .focusPane(id)
        )
    }

    public static func tab(id: UUID, title: String, detail: String = "") -> FinderItem {
        FinderItem(
            id: .tab(id),
            kind: .tab,
            title: title,
            detail: detail,
            action: .selectTab(id)
        )
    }

    public static func hiddenWindow(id: UUID, title: String, detail: String = "") -> FinderItem {
        FinderItem(
            id: .window(id),
            kind: .hiddenWindow,
            title: title,
            detail: detail,
            action: .showHiddenWindow(id)
        )
    }

    /// The always-present row that starts the connect flow from ⌘K. It opens
    /// the same quick-connect panel as File › Add Remote Host….
    public static func connectMachinePrompt() -> FinderItem {
        FinderItem(
            id: .connectMachine,
            kind: .machine,
            title: "Connect to a Host…",
            detail: "Type user@host, ssh://user@host or pick a saved host",
            keywords: ["ssh", "remote", "host", "machine", "connect"],
            action: .promptConnectMachine
        )
    }

    /// A row for a host the user typed into the same field.
    public static func connectMachine(host: MachineHost) -> FinderItem {
        FinderItem(
            id: .machine(host),
            kind: .machine,
            title: "Connect to \(host.displayName)",
            detail: host.rawValue,
            keywords: ["ssh", "remote", "host", "machine", "connect"],
            action: .connectMachine(host)
        )
    }

    public static func machine(_ machine: Machine, hiddenWindows: Int = 0) -> FinderItem {
        FinderItem(
            id: .init("machine:\(machine.id)"),
            kind: .machine,
            title: machine.displayName,
            detail: machine.isLocal
                ? Machine.localDisplayName
                : "\(machine.state.label)\(hiddenWindows > 0 ? " · \(hiddenWindows) hidden" : "")",
            keywords: ["ssh", "remote", "host", "machine"],
            action: .focusMachine(machine.id)
        )
    }

    public static func bookmark(
        id: UUID,
        url: URL,
        title: String,
        folder: String? = nil,
        tags: [String] = []
    ) -> FinderItem {
        var keywords: [String] = []
        if let host = url.host, !host.isEmpty { keywords.append(host) }
        if let folder, !folder.isEmpty { keywords.append(folder) }
        keywords.append(contentsOf: tags)
        return FinderItem(
            id: .bookmark(id),
            kind: .bookmark,
            title: title.isEmpty ? (url.host ?? url.absoluteString) : title,
            detail: url.absoluteString,
            keywords: keywords,
            action: .openURL(url)
        )
    }

    public static func browserHistory(
        id: UUID,
        url: URL,
        title: String
    ) -> FinderItem {
        var keywords: [String] = []
        if let host = url.host, !host.isEmpty { keywords.append(host) }
        return FinderItem(
            id: .browserHistory(id),
            kind: .browserHistory,
            title: title.isEmpty ? (url.host ?? url.absoluteString) : title,
            detail: url.absoluteString,
            keywords: keywords,
            action: .openURL(url)
        )
    }
}
