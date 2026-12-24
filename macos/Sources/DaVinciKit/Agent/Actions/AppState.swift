import AppKit
import Foundation
import Workspace

/// The live facts about one pane `app.state` reports, never terminal text.
public struct AgentPaneDetails: Equatable, Sendable {
    public var title: String
    public var cwd: String?
    public var program: String?

    public init(title: String, cwd: String?, program: String?) {
        self.title = title
        self.cwd = cwd
        self.program = program
    }
}

/// `app.state` (docs/protocol.md#app-methods): windows, tabs and panes using
/// the daemon's IDs, focus, zoom, open UI, appearance, font size and pane
/// material. It never includes terminal text.
@MainActor
enum AgentAppState {
    static func snapshot() -> JSONValue {
        let registry = AgentWindowRegistry.shared
        let config = registry.configuration()
        var windowValues: [JSONValue] = []
        var firstFocusedPane: String?
        var firstWindowID: String?

        for (window, session) in registry.entries {
            guard let windowID = session.agentWindowID else { continue }
            if firstWindowID == nil { firstWindowID = windowID }
            var tabValues: [JSONValue] = []
            for (index, tab) in session.tabs.enumerated() {
                let paneIDs =
                    index == session.selectedTabIndex
                    ? session.selectedTabPaneIDs
                    : tab.paneIDs
                let selectedPane = index == session.selectedTabIndex ? session.selectedPaneID : nil
                var paneValues: [JSONValue] = []
                for paneID in paneIDs {
                    let details = session.agentPaneDetails(paneID: paneID)
                    var pane: [String: JSONValue] = [
                        "pane_id": .string(paneID),
                        "kind": .string(paneKind(session: session, paneID: paneID)),
                        "title": .string(details?.title ?? ""),
                        "focused": .bool(paneID == selectedPane),
                    ]
                    if let cwd = details?.cwd, !cwd.isEmpty { pane["cwd"] = .string(cwd) }
                    if let program = details?.program, !program.isEmpty {
                        pane["program"] = .string(program)
                    }
                    paneValues.append(.object(pane))
                }
                let tabTitle = session.sessionName(at: index) ?? tab.tab.title.explicitName ?? ""
                tabValues.append(
                    .object([
                        "tab_id": .string(tab.daemonTabID),
                        "title": .string(tabTitle),
                        "panes": .array(paneValues),
                    ])
                )
            }
            var entry: [String: JSONValue] = [
                "window_id": .string(windowID),
                "title": .string(window.title),
                "tabs": .array(tabValues),
            ]
            if let zoomed = session.agentZoomedPaneID {
                entry["zoomed_pane"] = .string(zoomed)
            }
            windowValues.append(.object(entry))
            if firstFocusedPane == nil, let pane = session.selectedPaneID {
                firstFocusedPane = pane
            }
        }

        let keySession = NSApp.keyWindow.flatMap { registry.session(for: $0) }
        let keyWindowID = keySession?.agentWindowID
        let focusedPane = keySession?.selectedPaneID ?? firstFocusedPane

        var state: [String: JSONValue] = [
            "windows": .array(windowValues),
            "appearance": .string(effectiveAppearance()),
            "font_size": .number(config.terminalFontSize),
            "pane_material": .string(config.paneMaterial.rawValue),
        ]
        if let keyWindowID { state["key_window"] = .string(keyWindowID) }
        if let focusedPane { state["focused_pane"] = .string(focusedPane) }
        if let openUI = openUI() { state["open_ui"] = .string(openUI) }
        state["machines"] = AgentMachineAccess.summary()["machines"]
        return .object(state)
    }

    private static func paneKind(session: TerminalWindowSession, paneID: String) -> String {
        session.agentPaneKind(paneID: paneID)
    }

    private static func effectiveAppearance() -> String {
        let appearance = NSApp.keyWindow?.effectiveAppearance ?? NSApp.effectiveAppearance
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
    }

    private static func openUI() -> String? {
        if FinderPanelController.shared.window?.isVisible == true {
            return "palette"
        }
        if NSApp.windows.contains(where: {
            $0.identifier?.rawValue == "settings" && $0.isVisible
        }) {
            let page = UserDefaults.standard.string(forKey: SettingsSelection.lastPaneKey) ?? "general"
            return "settings:\(page)"
        }
        if let sheet = NSApp.keyWindow?.attachedSheet {
            return "sheet:\(sheet.title)"
        }
        return nil
    }
}
