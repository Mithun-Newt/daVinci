import AppKit
import Foundation

/// One typed parameter in an action's catalogue entry.
public struct ActionParam: Equatable, Sendable {
    public let name: String
    public let type: String
    public let required: Bool

    public init(name: String, type: String, required: Bool) {
        self.name = name
        self.type = type
        self.required = required
    }

    public var json: JSONValue {
        .object([
            "name": .string(name),
            "type": .string(type),
            "required": .bool(required),
        ])
    }
}

public extension ActionParam {
    /// A pane-targeted action accepts an optional pane ID; `actions.invoke`
    /// focuses it before running the action.
    static let pane = ActionParam(name: "pane", type: "id", required: false)
}

/// How an action is undone, named by the call that reverses it.
public enum ActionUndo {
    /// `pane.undo` restores the closed pane, session or window within 30 s.
    public static let close = "pane.undo"
    /// `config.undo` restores the previous value of the changed setting.
    public static let config = "config.undo"
}

public extension ShortcutAction {
    /// The consent class of running the action (docs/agents.md#consent-and-safety).
    /// Exhaustive so a new action cannot compile until it is classified.
    var effect: AgentEffect {
        switch self {
        // Free navigation, focus and layout.
        case .about, .checkForUpdates, .settings, .commandPalette, .ask, .showMainWindow,
             .hide, .hideOthers, .showAll,
             .minimizeWindow, .zoomWindow, .toggleFullScreen, .bringAllToFront,
             .nextWindow, .previousWindow, .minimizeAllWindows,
             .nextTab, .previousTab, .firstSession, .lastSession,
             .openSession1, .openSession2, .openSession3, .openSession4, .openSession5,
             .openSession6, .openSession7, .openSession8, .openSession9,
             .zoomPane, .equalizePanes, .focusLeft, .focusRight, .focusUp, .focusDown,
             .focusNextPane, .focusPreviousPane,
             .resizeLeft, .resizeRight, .resizeUp, .resizeDown,
             .find, .findNext, .findPrevious, .useSelectionForFind,
             .increaseFontSize, .decreaseFontSize, .resetFontSize,
             .selectAll, .scrollToTop, .scrollToBottom, .scrollPageUp, .scrollPageDown,
             .settingsServer, .settingsGeneral, .settingsInterface, .settingsTerminal,
             .settingsShortcuts, .settingsNotifications, .settingsAsk, .agentsSettings,
             .settingsRemoteHosts, .settingsDeveloper,
             .help, .keyboardShortcuts, .diagnostics:
            .view

        // Reads the selection into the clipboard.
        case .copy:
            .read

        // Free, undoable model or config changes.
        case .newWindow, .newTab, .renameSession, .goToDirectory,
             .splitRight, .splitDown, .splitLeft, .splitUp, .reopenClosedPane,
             .toggleDimInactivePanes, .toggleGlassPanes, .togglePaneHeaderControls:
            .change

        // Types into the focused program.
        case .paste:
            .input

        // Allowed with the normal 30-second undo.
        case .closeWindow, .closeSession, .closePane:
            .destructive

        // A person must confirm.
        case .quit, .addRemoteHost:
            .needsPerson
        }
    }

    /// Extra parameters beyond the common optional target pane. Empty for
    /// most actions; the target pane is carried by `actions.invoke`'s `pane`.
    var catalogParams: [ActionParam] {
        switch self {
        case .splitRight, .splitDown, .splitLeft, .splitUp, .closePane, .zoomPane,
             .equalizePanes, .focusLeft, .focusRight, .focusUp, .focusDown,
             .focusNextPane, .focusPreviousPane, .resizeLeft, .resizeRight,
             .resizeUp, .resizeDown, .find, .findNext, .findPrevious,
             .useSelectionForFind, .increaseFontSize, .decreaseFontSize,
             .resetFontSize, .copy, .paste, .selectAll, .scrollToTop,
             .scrollToBottom, .scrollPageUp, .scrollPageDown:
            [.pane]
        default:
            []
        }
    }

    /// The call that undoes this action, when one exists.
    var undo: String? {
        switch self {
        case .closeWindow, .closeSession, .closePane:
            ActionUndo.close
        case .toggleDimInactivePanes, .toggleGlassPanes, .togglePaneHeaderControls:
            ActionUndo.config
        default:
            nil
        }
    }
}
