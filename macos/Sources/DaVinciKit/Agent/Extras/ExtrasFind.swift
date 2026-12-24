import Foundation

/// One `ui.find` search over a pane's retained rows.
struct AgentFindOutcome: Equatable, Sendable {
    let matches: Int
    let current: Int?
}

enum AgentPaneFinder {
    /// Runs the same incremental search the find bar uses, off the main
    /// actor, and reports the match count and the 1-based current match.
    static func find(
        lines: [FindLine],
        version: UInt64,
        query: String
    ) async -> AgentFindOutcome {
        await Task.detached(priority: .userInitiated) {
            guard !query.isEmpty, !lines.isEmpty else {
                return AgentFindOutcome(matches: 0, current: nil)
            }
            var session = FindSession()
            session.setContent(lines, version: version)
            session.update(query: query)
            while session.searchStep(budgetSeconds: 0.01) {}
            let matches = min(session.matchCount, Int(UInt32.max))
            return AgentFindOutcome(
                matches: matches,
                current: session.currentIndex.map { $0 + 1 }
            )
        }.value
    }
}

/// `ui.find {pane, query}` (docs/protocol.md#app-methods): match count and
/// current match for one pane, never the matched text.
@MainActor
struct UIFindHandler: AgentHandler {
    let method = "ui.find"
    let effect: AgentEffect = .readContent

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentExtrasValidation.object(params)
        let pane = try AgentExtrasValidation.pane(object["pane"])
        guard let query = object["query"]?.stringValue else {
            throw AgentError(code: "invalid_params", message: "query must be a string")
        }
        guard let host = AgentWindowRegistry.shared.host(ofPane: pane),
              let view = host.session.paneView(forPaneID: pane)
        else {
            throw AgentError(code: "not_found", message: "no such pane")
        }
        let version = view.findContentVersion
        var outcome = await AgentPaneFinder.find(
            lines: view.findContentLines(),
            version: version,
            query: query
        )
        if outcome.matches == 0, !query.isEmpty {
            // The app mirror can lag the daemon by a frame while a window is
            // occluded or just after output. Fall back to the daemon's screen.
            let params = try JSONSerialization.data(withJSONObject: [
                "pane_id": pane, "source": "screen",
            ])
            if let data = try? await host.session.agentRequest(
                method: "pane.read",
                paramsJSON: params
            ),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let text = object["text"] as? String
            {
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                    .enumerated()
                    .map { FindLine(id: LineID(UInt64($0.offset + 1)), text: String($0.element)) }
                outcome = await AgentPaneFinder.find(
                    lines: lines,
                    version: version &+ 1,
                    query: query
                )
            }
        }
        var result: [String: JSONValue] = ["matches": .number(Double(outcome.matches))]
        if let current = outcome.current {
            result["current"] = .number(Double(current))
        }
        return .object(result)
    }
}
