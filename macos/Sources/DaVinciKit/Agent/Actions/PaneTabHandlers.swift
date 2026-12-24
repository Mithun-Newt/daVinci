import AppKit
import Foundation
import Workspace

enum AgentPaneTabHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        router.register(AppSyncHandler())
        router.register(PaneFocusHandler())
        router.register(PaneResizeHandler())
        router.register(PaneZoomHandler())
        router.register(PaneEqualizeHandler())
        router.register(PaneSwapHandler())
        router.register(PaneMoveHandler())
        router.register(SessionSelectHandler())
        router.register(SessionRenameHandler())
        router.register(TabCloseHandler())
        router.register(WindowNewHandler())
        router.register(WindowSelectHandler())
        router.register(WindowCloseHandler())
        router.register(WindowRenameHandler())
    }
}

@MainActor
enum AgentPaneTabAccess {
    static func object(_ params: JSONValue) throws -> [String: JSONValue] {
        guard let object = params.objectValue else {
            throw AgentError(code: "invalid_params", message: "params must be an object")
        }
        return object
    }

    static func paneID(_ value: JSONValue?, name: String = "pane") throws -> String {
        guard let text = value?.stringValue, WorkspaceID(text) != nil else {
            throw AgentError(code: "invalid_params", message: "\(name) must be a 32-digit id")
        }
        return text
    }

    static func tabTarget(
        object: [String: JSONValue]
    ) throws -> (window: NSWindow, session: TerminalWindowSession, index: Int, tabID: String) {
        if let rawTab = object["tab_id"] {
            guard let tabID = rawTab.stringValue, WorkspaceID(tabID) != nil else {
                throw AgentError(code: "invalid_params", message: "tab_id must be a 32-digit id")
            }
            for (window, session) in AgentWindowRegistry.shared.entries {
                if let index = session.tabs.firstIndex(where: { $0.daemonTabID == tabID }) {
                    return (window, session, index, tabID)
                }
            }
            throw AgentError(code: "not_found", message: "no such tab")
        }
        let pane = try paneID(object["pane"])
        guard let host = AgentWindowRegistry.shared.host(ofPane: pane) else {
            throw AgentError(code: "not_found", message: "no such pane")
        }
        guard let index = host.session.tabs.firstIndex(where: { $0.paneIDs.contains(pane) }) else {
            throw AgentError(code: "not_found", message: "no such pane")
        }
        return (host.window, host.session, index, host.session.tabs[index].daemonTabID)
    }

    static func paneTarget(
        _ raw: JSONValue?,
        name: String = "pane"
    ) throws -> (window: NSWindow, session: TerminalWindowSession, index: Int, paneID: String) {
        let pane = try paneID(raw, name: name)
        guard let host = AgentWindowRegistry.shared.host(ofPane: pane) else {
            throw AgentError(code: "not_found", message: "no such pane")
        }
        guard let index = host.session.tabs.firstIndex(where: { $0.paneIDs.contains(pane) }) else {
            throw AgentError(code: "not_found", message: "no such pane")
        }
        return (host.window, host.session, index, pane)
    }

    static func number(_ raw: JSONValue?, name: String) throws -> Double? {
        guard let raw else { return nil }
        guard let value = raw.numberValue, value.isFinite else {
            throw AgentError(code: "invalid_params", message: "\(name) must be a number")
        }
        return value
    }

    static func direction(_ raw: JSONValue?, default fallback: WorkspaceDirection) throws -> WorkspaceDirection {
        guard let raw else { return fallback }
        guard let text = raw.stringValue, let value = WorkspaceDirection(rawValue: text) else {
            throw AgentError(code: "invalid_params", message: "direction must be left, right, up or down")
        }
        return value
    }
}

@MainActor
private struct AppSyncHandler: AgentHandler {
    let method = "app.sync"
    let effect: AgentEffect = .view

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        _ = try AgentPaneTabAccess.object(params)
        var count = 0
        for (_, session) in AgentWindowRegistry.shared.entries {
            session.agentReload()
            count += 1
        }
        return .object(["synced": .number(Double(count))])
    }
}

@MainActor
private struct PaneFocusHandler: AgentHandler {
    let method = "pane.focus"
    let effect: AgentEffect = .view

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        let target = try AgentPaneTabAccess.paneTarget(object["pane"])
        target.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if target.session.selectedTabIndex != target.index {
            target.session.selectTab(at: target.index)
        }
        target.session.focusPane(target.paneID)
        if let view = target.session.paneView(forPaneID: target.paneID) {
            target.window.makeFirstResponder(view)
        }
        var result: [String: JSONValue] = [
            "pane_id": .string(target.paneID),
            "focused_pane": .string(target.paneID),
        ]
        if let windowID = target.session.agentWindowID {
            result["window_id"] = .string(windowID)
        }
        return .object(result)
    }
}

@MainActor
private struct PaneResizeHandler: AgentHandler {
    let method = "pane.resize"
    let effect: AgentEffect = .view

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        let target = try AgentPaneTabAccess.paneTarget(object["pane"])
        if target.session.selectedTabIndex != target.index {
            target.session.selectTab(at: target.index)
        }
        guard let view = target.session.selectedWorkspaceView,
              let pane = WorkspaceID(target.paneID)
        else {
            throw AgentError(code: "not_found", message: "no such pane")
        }
        let layout = view.splitLayout
        let ratio = try AgentPaneTabAccess.number(object["ratio"], name: "ratio")
        let amount = try AgentPaneTabAccess.number(object["amount"], name: "amount") ?? 0.05
        guard amount > 0, amount <= 1 else {
            throw AgentError(code: "invalid_params", message: "amount must be between 0 and 1")
        }
        let split: WorkspaceSplit?
        let nextRatio: Double
        if let ratio {
            guard ratio > 0, ratio < 1 else {
                throw AgentError(code: "invalid_params", message: "ratio must be between 0 and 1")
            }
            split = layout.parentSplit(of: pane)
            nextRatio = ratio
        } else {
            let direction = try AgentPaneTabAccess.direction(object["direction"], default: .right)
            var node = pane
            var found: WorkspaceSplit?
            while let parent = layout.parentSplit(of: node) {
                if parent.axis == direction.axis {
                    found = parent
                    break
                }
                node = parent.id
            }
            split = found
            let delta = (direction == .right || direction == .down) ? amount : -amount
            nextRatio = (found?.ratio ?? 0.5) + delta
        }
        guard let split else {
            throw AgentError(code: "invalid_params", message: "the pane has no divider to move")
        }
        view.previewDividerRatio(split.id, ratio: nextRatio)
        view.flushResizes()
        let finalRatio = view.splitLayout.splitNode(split.id)?.ratio ?? nextRatio
        return .object([
            "pane_id": .string(target.paneID),
            "split": .string(split.id.description),
            "ratio": .number(finalRatio),
        ])
    }
}

@MainActor
private struct PaneZoomHandler: AgentHandler {
    let method = "pane.zoom"
    let effect: AgentEffect = .view

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        let window: NSWindow
        let session: TerminalWindowSession
        var pane: String?
        var index: Int?
        if object["pane"] != nil {
            let target = try AgentPaneTabAccess.paneTarget(object["pane"])
            window = target.window
            session = target.session
            pane = target.paneID
            index = target.index
        } else if let key = NSApp.keyWindow,
                  let found = AgentWindowRegistry.shared.session(for: key)
        {
            window = key
            session = found
        } else if let first = AgentWindowRegistry.shared.entries.first {
            window = first.window
            session = first.session
        } else {
            throw AgentError(code: "not_found", message: "no window")
        }
        if let index, session.selectedTabIndex != index {
            session.selectTab(at: index)
        }
        if let pane { session.focusPane(pane) }
        let view: SplitWorkspaceView?
        if let workspace = session.selectedWorkspaceView {
            view = workspace
        } else {
            throw AgentError(code: "not_found", message: "no active tab")
        }
        guard let view else {
            throw AgentError(code: "not_found", message: "no active tab")
        }
        let requested: Bool
        if let raw = object["zoomed"] {
            guard let flag = raw.boolValue else {
                throw AgentError(code: "invalid_params", message: "zoomed must be a boolean")
            }
            requested = flag
        } else {
            requested = !view.splitLayout.zoomed
        }
        view.setZoom(requested)
        view.flushResizes()
        window.makeKeyAndOrderFront(nil)
        return .object([
            "zoomed": .bool(view.splitLayout.zoomed),
            "pane_id": .string(session.selectedPaneID ?? pane ?? ""),
        ])
    }
}

@MainActor
private struct PaneEqualizeHandler: AgentHandler {
    let method = "pane.equalize"
    let effect: AgentEffect = .view

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        let session: TerminalWindowSession
        if object["pane"] != nil {
            let target = try AgentPaneTabAccess.paneTarget(object["pane"])
            if target.session.selectedTabIndex != target.index {
                target.session.selectTab(at: target.index)
            }
            session = target.session
        } else if let key = NSApp.keyWindow,
                  let found = AgentWindowRegistry.shared.session(for: key)
        {
            session = found
        } else if let first = AgentWindowRegistry.shared.entries.first {
            session = first.session
        } else {
            throw AgentError(code: "not_found", message: "no window")
        }
        guard let view = session.selectedWorkspaceView else {
            throw AgentError(code: "not_found", message: "no active tab")
        }
        view.equalize()
        view.flushResizes()
        return .object(["equalized": .bool(true)])
    }
}

@MainActor
private struct PaneSwapHandler: AgentHandler {
    let method = "pane.swap"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        let first = try AgentPaneTabAccess.paneTarget(object["pane"])
        let second = try AgentPaneTabAccess.paneTarget(object["other"], name: "other")
        guard first.session === second.session, first.index == second.index else {
            throw AgentError(
                code: "invalid_params",
                message: "panes must be in the same tab"
            )
        }
        if first.session.selectedTabIndex != first.index {
            first.session.selectTab(at: first.index)
        }
        guard let view = first.session.selectedWorkspaceView,
              let a = WorkspaceID(first.paneID),
              let b = WorkspaceID(second.paneID)
        else {
            throw AgentError(code: "not_found", message: "no such pane")
        }
        var layout = view.splitLayout
        do {
            try layout.swapPanes(a, b)
        } catch {
            throw AgentError(code: "invalid_params", message: "the panes could not be swapped")
        }
        view.setLayout(layout)
        view.flushResizes()
        return .object([
            "pane_id": .string(first.paneID),
            "other": .string(second.paneID),
            "swapped": .bool(true),
        ])
    }
}

@MainActor
private struct PaneMoveHandler: AgentHandler {
    let method = "pane.move"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        let first = try AgentPaneTabAccess.paneTarget(object["pane"])
        let second = try AgentPaneTabAccess.paneTarget(object["beside"], name: "beside")
        guard first.session === second.session, first.index == second.index else {
            throw AgentError(
                code: "invalid_params",
                message: "panes must be in the same tab"
            )
        }
        let direction = try AgentPaneTabAccess.direction(object["direction"], default: .right)
        if first.session.selectedTabIndex != first.index {
            first.session.selectTab(at: first.index)
        }
        guard let view = first.session.selectedWorkspaceView,
              let moving = WorkspaceID(first.paneID),
              let target = WorkspaceID(second.paneID)
        else {
            throw AgentError(code: "not_found", message: "no such pane")
        }
        var layout = view.splitLayout
        do {
            try layout.movePane(moving, beside: target, direction: direction)
        } catch {
            throw AgentError(code: "invalid_params", message: "the pane could not be moved")
        }
        view.setLayout(layout)
        view.flushResizes()
        return .object([
            "pane_id": .string(first.paneID),
            "beside": .string(second.paneID),
            "direction": .string(direction.rawValue),
            "moved": .bool(true),
        ])
    }
}

@MainActor
private struct SessionSelectHandler: AgentHandler {
    let method = "session.select"
    let effect: AgentEffect = .view

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        let target = try AgentPaneTabAccess.tabTarget(object: object)
        target.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        target.session.selectTab(at: target.index)
        let firstPane = target.session.tabs[target.index].paneID
        target.session.focusPane(firstPane)
        if let view = target.session.paneView(forPaneID: firstPane) {
            target.window.makeFirstResponder(view)
        }
        var result: [String: JSONValue] = [
            "tab_id": .string(target.tabID),
            "focused_pane": .string(target.session.selectedPaneID ?? firstPane),
        ]
        if let windowID = target.session.agentWindowID {
            result["window_id"] = .string(windowID)
        }
        return .object(result)
    }
}

@MainActor
private struct SessionRenameHandler: AgentHandler {
    let method = "session.rename"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        guard let raw = object["name"] ?? object["title"],
              let name = raw.stringValue,
              !name.isEmpty
        else {
            throw AgentError(code: "invalid_params", message: "name is required")
        }
        let target = try AgentPaneTabAccess.tabTarget(object: object)
        if target.session.selectedTabIndex != target.index {
            target.session.selectTab(at: target.index)
        }
        switch target.session.renameSelectedSession(to: name) {
        case .success(let stored):
            var result: [String: JSONValue] = [
                "tab_id": .string(target.tabID),
                "name": .string(stored),
            ]
            if let windowID = target.session.agentWindowID {
                result["window_id"] = .string(windowID)
            }
            return .object(result)
        case .failure(let error):
            throw AgentError(code: "invalid_params", message: error.message)
        }
    }
}

@MainActor
private struct TabCloseHandler: AgentHandler {
    let method = "tab.close"
    let effect: AgentEffect = .destructive

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        let target = try AgentPaneTabAccess.tabTarget(object: object)
        if target.session.selectedTabIndex != target.index {
            target.session.selectTab(at: target.index)
        }
        target.session.closeSelectedTab()
        let closed = await AgentPaneTabWait.until(timeout: 5) {
            !target.session.tabs.contains(where: { $0.daemonTabID == target.tabID })
        }
        guard closed else {
            throw AgentError(code: "internal", message: "the tab could not be closed")
        }
        return .object(["closed": .bool(true), "tab_id": .string(target.tabID)])
    }
}

@MainActor
enum AgentPaneTabWait {
    static func until(
        timeout: TimeInterval,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

@MainActor
private struct WindowNewHandler: AgentHandler {
    let method = "window.new"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        _ = try AgentPaneTabAccess.object(params)
        let before = Set(AgentWindowRegistry.shared.entries.map { ObjectIdentifier($0.window) })
        let ran = AgentActionCatalog.invoke(.newWindow, session: nil, window: nil)
        guard ran else {
            throw AgentError(code: "internal", message: "the window could not be created")
        }
        let appeared = await AgentPaneTabWait.until(timeout: 6) {
            AgentWindowRegistry.shared.entries.contains { entry in
                !before.contains(ObjectIdentifier(entry.window))
                    && entry.session.agentWindowID != nil
                    && !entry.session.tabs.isEmpty
            }
        }
        guard appeared,
              let entry = AgentWindowRegistry.shared.entries.first(where: {
                  !before.contains(ObjectIdentifier($0.window))
                      && $0.session.agentWindowID != nil
                      && !$0.session.tabs.isEmpty
              }),
              let windowID = entry.session.agentWindowID
        else {
            throw AgentError(code: "internal", message: "the window did not open")
        }
        let tab = entry.session.tabs[0]
        return .object([
            "window_id": .string(windowID),
            "tab_id": .string(tab.daemonTabID),
            "pane_id": .string(tab.paneID),
        ])
    }
}

@MainActor
private struct WindowSelectHandler: AgentHandler {
    let method = "window.select"
    let effect: AgentEffect = .view

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        guard let windowID = object["window_id"]?.stringValue, WorkspaceID(windowID) != nil else {
            throw AgentError(code: "invalid_params", message: "window_id must be a 32-digit id")
        }
        guard let entry = AgentWindowRegistry.shared.entries.first(where: {
            $0.session.agentWindowID == windowID
        }) else {
            throw AgentError(code: "not_found", message: "no such window")
        }
        entry.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        var result: [String: JSONValue] = ["window_id": .string(windowID)]
        if let pane = entry.session.selectedPaneID {
            result["focused_pane"] = .string(pane)
        }
        return .object(result)
    }
}

@MainActor
private struct WindowCloseHandler: AgentHandler {
    let method = "window.close"
    let effect: AgentEffect = .destructive

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        let entry: (window: NSWindow, session: TerminalWindowSession)?
        if let raw = object["window_id"] {
            guard let windowID = raw.stringValue, WorkspaceID(windowID) != nil else {
                throw AgentError(code: "invalid_params", message: "window_id must be a 32-digit id")
            }
            guard let found = AgentWindowRegistry.shared.entries.first(where: {
                $0.session.agentWindowID == windowID
            }) else {
                throw AgentError(code: "not_found", message: "no such window")
            }
            entry = found
        } else if let key = NSApp.keyWindow,
                  let session = AgentWindowRegistry.shared.session(for: key)
        {
            entry = (key, session)
        } else {
            entry = AgentWindowRegistry.shared.entries.first
        }
        guard let entry else {
            throw AgentError(code: "not_found", message: "no window")
        }
        let windowID = entry.session.agentWindowID ?? ""
        entry.window.performClose(nil)
        var result: [String: JSONValue] = ["closed": .bool(true)]
        if !windowID.isEmpty { result["window_id"] = .string(windowID) }
        return .object(result)
    }
}

@MainActor
private struct WindowRenameHandler: AgentHandler {
    let method = "window.rename"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        guard let raw = object["title"] ?? object["name"], let title = raw.stringValue, !title.isEmpty else {
            throw AgentError(code: "invalid_params", message: "title is required")
        }
        let entry: (window: NSWindow, session: TerminalWindowSession)
        if let rawWindow = object["window_id"] {
            guard let windowID = rawWindow.stringValue, WorkspaceID(windowID) != nil else {
                throw AgentError(code: "invalid_params", message: "window_id must be a 32-digit id")
            }
            guard let found = AgentWindowRegistry.shared.entries.first(where: {
                $0.session.agentWindowID == windowID
            }) else {
                throw AgentError(code: "not_found", message: "no such window")
            }
            entry = found
        } else if let key = NSApp.keyWindow,
                  let session = AgentWindowRegistry.shared.session(for: key)
        {
            entry = (key, session)
        } else if let first = AgentWindowRegistry.shared.entries.first {
            entry = first
        } else {
            throw AgentError(code: "not_found", message: "no window")
        }
        guard let tabID = entry.session.tabs.indices.contains(entry.session.selectedTabIndex)
            ? entry.session.tabs[entry.session.selectedTabIndex].daemonTabID : nil
        else {
            throw AgentError(code: "not_found", message: "no tab to name")
        }
        switch entry.session.renameSelectedSession(to: title) {
        case .success(let stored):
            var result: [String: JSONValue] = [
                "tab_id": .string(tabID),
                "title": .string(stored),
            ]
            if let windowID = entry.session.agentWindowID {
                result["window_id"] = .string(windowID)
            }
            return .object(result)
        case .failure(let error):
            throw AgentError(code: "invalid_params", message: error.message)
        }
    }
}
