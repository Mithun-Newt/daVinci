import AppKit
import SwiftUI

/// The settings sections in sidebar order. Each pane lists only controls the
/// app actually reads, so search terms come from those controls.
enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case server
    case general
    case machines
    case interface
    case terminal
    case shortcuts
    case notifications
    case agents
    case developer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .server: "Server"
        case .general: "General"
        case .interface: "Interface"
        case .terminal: "Terminal"
        case .shortcuts: "Shortcuts"
        case .notifications: "Notifications"
        case .agents: "Agents"
        case .machines: "Remote Hosts"
        case .developer: "Developer"
        }
    }

    /// The sidebar row's SF Symbol. Every pane gets its own glyph, so a glance
    /// reads the section before the title does. The symbols are Apple's own SF
    /// Symbols; no pane shares one. Shortcuts uses the Command key, as the
    /// system presents a chord, and Developer uses the hammer Apple's
    /// developer tools present. Terminal has none: its tile draws a light
    /// `>_` prompt on the dark screen itself, like the macOS Terminal icon, so
    /// it is the one documented exception.
    var symbol: String? {
        switch self {
        case .server: "server.rack"
        case .general: "gear"
        case .interface: "rectangle.split.2x1.fill"
        case .terminal: nil
        case .shortcuts: "command"
        case .notifications: "bell.badge.fill"
        case .agents: "person.2.wave.2"
        case .machines: "network"
        case .developer: "hammer.fill"
        }
    }

    /// A tile's colour family: the neutral grey of macOS's utility settings,
    /// one system category colour, or the graphite family of the Terminal.
    enum TileStyle: Equatable {
        case grey
        case system(NSColor)
        case graphite
    }

    var tileStyle: TileStyle {
        switch self {
        case .server, .general, .shortcuts: .grey
        case .machines: .system(DesignTokens.Color.settingsTileBlue)
        case .interface: .system(DesignTokens.Color.settingsTileIndigo)
        case .terminal: .graphite
        case .notifications: .system(DesignTokens.Color.settingsTileRed)
        case .agents: .system(DesignTokens.Color.settingsTileGreen)
        case .developer: .system(DesignTokens.Color.settingsTileBlue)
        }
    }

    /// The family colour the colour-style tile ramps from.
    var tileTint: NSColor {
        switch tileStyle {
        case .grey: DesignTokens.Color.settingsTileGrey
        case .system(let color): color
        case .graphite: DesignTokens.Color.settingsTileDark
        }
    }

    /// A per-symbol optical scale on the shared tile symbol size. The result is
    /// always a whole 0.5 pt step, so the glyph's frame lands on whole pixels
    /// at 2× and its edges stay crisp. Terminal's scale sets its prompt's
    /// monospaced point size, measured so the two characters' ink is about
    /// 0.53 of the tile wide.
    var tileSymbolScale: CGFloat {
        switch self {
        case .server, .general: 11.5 / DesignTokens.Settings.tileSymbol
        case .machines: 13 / DesignTokens.Settings.tileSymbol
        case .interface: 10.5 / DesignTokens.Settings.tileSymbol
        case .terminal: 10 / DesignTokens.Settings.tileSymbol
        case .shortcuts: 14 / DesignTokens.Settings.tileSymbol
        case .notifications: 12.5 / DesignTokens.Settings.tileSymbol
        case .agents: 9 / DesignTokens.Settings.tileSymbol
        case .developer: 11.5 / DesignTokens.Settings.tileSymbol
        }
    }

    /// A per-symbol optical offset in points, in 0.5 pt steps, measured from
    /// the 2× render so each glyph's ink lands where its tile recipe places
    /// it: the centre for a symbol, the upper-left quadrant for Terminal's
    /// prompt. Positive x moves the ink right and positive y down.
    var tileSymbolOffset: CGSize {
        switch self {
        case .server: .zero
        case .general: .zero
        case .machines: .zero
        case .interface: .zero
        case .terminal: .zero
        case .shortcuts: .zero
        // The 2× render put the bell 1 px right and 2 px low, and the
        // hammer's colour-style ink 1 px low; both correct by 0.5 pt.
        case .notifications: CGSize(width: -0.5, height: -0.5)
        case .agents: .zero
        case .developer: CGSize(width: 0, height: -0.5)
        }
    }

    /// The representative tile colour, for checks that every row has a tile.
    var tileColor: NSColor { tileTint }

    /// The controls the pane presents. Checks use this to keep a setting in
    /// one pane, and the search terms are derived from the same list.
    var controls: Set<SettingsControl> {
        switch self {
        case .server: []
        case .general: [.showWindowOnLaunch]
        case .interface: [
            .appearance, .tintWithTheme, .paneMaterial, .paneSpacing,
            .dimInactivePanes, .paneDimAmount, .paneHeaderControls,
            .restoreWindowFrames,
        ]
        case .terminal: [
            .fontFamily, .fontStyle, .fontSize, .fontLineHeight, .fontThickness,
            .copyOnSelect, .saveHistory, .cursorColor, .cursorStyle,
            .cursorBlink, .cursorForceStyle, .minimumContrast, .displayP3,
            .hidePointerWhileTyping,
        ]
        case .machines: [.sshAgent]
        case .notifications: [
            .notificationPosition, .notificationSystem, .notificationBadge,
            .notificationSounds, .notificationVolume,
        ]
        case .agents: [.agentsAutoSetup]
        case .shortcuts: []
        case .developer: [.developerMode]
        }
    }

    /// The first sidebar row. It is drawn as a two-line status row rather than
    /// one of the group rows, so Server appears once and leads the list.
    static let statusPane: SettingsPane = .server

    /// Sidebar groups, separated by a gap as in System Settings. Server is not
    /// here; the status row above the groups owns it.
    static let groups: [[SettingsPane]] = [
        [.general, .machines],
        [.interface],
        [.terminal, .shortcuts, .notifications, .agents],
        [.developer],
    ]

    private var sectionKeywords: [String] {
        switch self {
        case .server: ["daemon", "server", "local", "status", "socket", "log", "version", "pid", "running"]
        case .general:
            ["version", "update", "check", "launch", "window", "start", "login", "open at login"]
        case .interface:
            ["window", "restore", "position", "size", "appearance", "tint", "theme", "spacing", "dim"]
        case .terminal: [
            "family", "size", "line", "height", "monospaced", "weight", "text",
            "thickness", "stroke", "lighter",
            "cursor", "selection", "history", "scrollback", "contrast", "display", "p3",
        ]
        case .shortcuts:
            ["keyboard", "keys", "binding", "chord", "record"]
                + ShortcutAction.allCases.map(\.title)
        case .notifications: [
            "toast", "position", "alerts", "activity", "progress", "badge",
            "dock", "sound", "volume", "working", "failed", "done",
            "permission", "system",
        ]
        case .agents: ["agents", "mcp", "setup", "harness", "skill", "preview"]
        case .machines: ["ssh", "remote", "machines", "host", "identity", "key", "connect", "agent"]
        case .developer: ["config", "toml", "file", "finder", "socket", "diagnostics", "debug", "log"]
        }
    }

    private var keywords: [String] {
        sectionKeywords + controls.flatMap(\.keywords)
    }

    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return ([title] + keywords).contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

/// One editable setting. The raw name is the search term and the check label;
/// the view presents it with a system control.
enum SettingsControl: String, CaseIterable, Sendable {
    case appearance
    case tintWithTheme
    case restoreWindowFrames
    case dimInactivePanes
    case paneDimAmount
    case paneMaterial
    case paneHeaderControls
    case paneSpacing
    case fontFamily
    case fontStyle
    case fontSize
    case fontLineHeight
    case fontThickness
    case copyOnSelect
    case saveHistory
    case cursorColor
    case cursorStyle
    case cursorBlink
    case cursorForceStyle
    case minimumContrast
    case displayP3
    case hidePointerWhileTyping
    case sshAgent
    case showWindowOnLaunch
    case developerMode
    case notificationPosition
    case notificationSystem
    case notificationBadge
    case notificationSounds
    case notificationVolume
    case agentsAutoSetup

    var keywords: [String] {
        switch self {
        case .appearance: ["appearance", "light", "dark", "system", "auto", "mode"]
        case .tintWithTheme: ["tint", "theme", "background", "neutral", "chrome"]
        case .restoreWindowFrames: ["remember", "restore", "position", "size"]
        case .dimInactivePanes: ["dim", "inactive", "focus", "unfocused", "panes"]
        case .paneDimAmount: ["dim", "amount", "strength", "inactive", "focus", "panes"]
        case .paneMaterial: ["material", "glass", "paper", "translucent", "transparent", "panes"]
        case .paneHeaderControls: ["header", "controls", "hover", "focused", "always", "panes"]
        case .paneSpacing: ["spacing", "gap", "comfortable", "compact", "panes"]
        case .fontFamily: ["font", "family", "choose", "monospaced"]
        case .fontStyle: ["font", "style", "face", "weight", "regular", "bold"]
        case .fontSize: ["font", "size", "points", "text"]
        case .fontLineHeight: ["line", "height", "spacing", "leading", "rows"]
        case .fontThickness: ["thickness", "stroke", "weight", "lighter", "ink", "text"]
        case .copyOnSelect: ["copy", "selection", "clipboard"]
        case .saveHistory: ["save", "history", "scrollback", "restore"]
        case .cursorColor: ["cursor", "colour", "color", "accent", "text"]
        case .cursorStyle: ["cursor", "style", "shape", "block", "bar", "underline"]
        case .cursorBlink: ["cursor", "blink", "animation", "speed", "slow", "fast"]
        case .cursorForceStyle: ["cursor", "force", "style", "shape", "program"]
        case .minimumContrast: ["contrast", "readability", "text", "colours", "colors"]
        case .displayP3: ["display", "p3", "colour", "color", "gamut", "wide"]
        case .hidePointerWhileTyping: ["pointer", "mouse", "cursor", "typing", "hide"]
        case .sshAgent: ["ssh", "agent", "socket", "keys", "identity", "authentication"]
        case .showWindowOnLaunch: ["launch", "startup", "window", "show"]
        case .developerMode: ["developer", "debug", "diagnostics"]
        case .notificationPosition: ["toast", "position", "corner", "placement", "alert"]
        case .notificationSystem: ["system", "notification", "alert", "permission"]
        case .notificationBadge: ["badge", "dock", "icon", "count"]
        case .notificationSounds: ["sound", "audio", "alert", "play"]
        case .notificationVolume: ["volume", "sound", "loud", "quiet"]
        case .agentsAutoSetup: ["agent", "agents", "setup", "automatic", "auto", "mcp", "skill", "harness"]
        }
    }
}

extension AppearanceMode {
    var settingsTitle: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}
