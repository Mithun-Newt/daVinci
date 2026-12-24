import AppKit
import Foundation
import Workspace

enum AgentMachineHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        router.register(MachineListHandler())
        router.register(MachineAddHandler())
        router.register(MachineRemoveHandler())
        router.register(MachineConnectHandler())
        router.register(MachineDisconnectHandler())
        router.register(MachineOpenHandler())
    }
}

@MainActor
enum AgentMachineAccess {
    static func machineController() -> MachineWorkspaceController? {
        AgentWindowRegistry.shared.machineController()
    }

    static func host(_ raw: JSONValue?) throws -> MachineHost {
        guard let text = raw?.stringValue, !text.isEmpty else {
            throw AgentError(code: "invalid_params", message: "host is required")
        }
        guard let machine = QuickConnectPanel.machine(fromDestination: text) else {
            throw AgentError(
                code: "invalid_params",
                message: "host must be user@host or host, without options or spaces"
            )
        }
        return machine.host
    }

    static func machineID(_ raw: JSONValue?) -> MachineID? {
        guard let text = raw?.stringValue, let uuid = UUID(uuidString: text) else { return nil }
        return MachineID(uuid)
    }

    static func savedHosts() async -> [SavedMachine] {
        await Task.detached(priority: .utility) {
            SavedMachineStore.load()
        }.value
    }

    static func savedURL() -> URL {
        SavedMachineStore.defaultURL()
    }

    static func machineJSON(_ machine: Machine) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(machine.id.rawValue.uuidString),
            "display_name": .string(machine.displayName),
            "local": .bool(machine.isLocal),
            "state": .string(machine.state.label),
        ]
        if let host = machine.host {
            object["host"] = .string(host.rawValue)
        }
        return .object(object)
    }

    static func summary() -> JSONValue {
        guard let controller = AgentMachineAccess.machineController() else {
            return .object([
                "machines": .array([
                    .object([
                        "id": .string("local"),
                        "display_name": .string(Machine.localDisplayName),
                        "local": .bool(true),
                        "state": .string("Connected"),
                    ]),
                ]),
            ])
        }
        return .object([
            "machines": .array(controller.machinesInOrder.map(machineJSON)),
        ])
    }
}

@MainActor
private struct MachineListHandler: AgentHandler {
    let method = "machine.list"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        _ = try AgentPaneTabAccess.object(params)
        let saved = await AgentMachineAccess.savedHosts()
        var savedValues: [JSONValue] = []
        for entry in saved {
            var object: [String: JSONValue] = [
                "host": .string(entry.host.rawValue),
                "display_name": .string(entry.host.displayName),
            ]
            if let identity = entry.identityFile {
                object["identity"] = .string(identity)
            }
            savedValues.append(.object(object))
        }
        var result: [String: JSONValue] = ["saved": .array(savedValues)]
        if let controller = AgentMachineAccess.machineController() {
            result["machines"] = .array(controller.machinesInOrder.map(AgentMachineAccess.machineJSON))
        } else {
            result["machines"] = .array([
                .object([
                    "id": .string("local"),
                    "display_name": .string(Machine.localDisplayName),
                    "local": .bool(true),
                    "state": .string("Connected"),
                ]),
            ])
        }
        return .object(result)
    }
}

@MainActor
private struct MachineAddHandler: AgentHandler {
    let method = "machine.add"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        var machine: SavedMachine?
        if object["host"] != nil {
            guard let raw = object["host"]?.stringValue,
                  let parsed = QuickConnectPanel.machine(fromDestination: raw)
            else {
                throw AgentError(
                    code: "invalid_params",
                    message: "host must be user@host or host, without options or spaces"
                )
            }
            var identity: String?
            if let rawIdentity = object["identity"] {
                guard let text = rawIdentity.stringValue else {
                    throw AgentError(code: "invalid_params", message: "identity must be a string")
                }
                guard text.isEmpty || ((text.hasPrefix("/") || text.hasPrefix("~/"))
                    && !text.contains("\n") && !text.contains("\""))
                else {
                    throw AgentError(
                        code: "invalid_params",
                        message: "identity must be an absolute path starting with / or ~/"
                    )
                }
                identity = text.isEmpty ? nil : text
            }
            machine = SavedMachine(host: parsed.host, identityFile: identity)
        } else {
            let address = object["address"]?.stringValue ?? ""
            let user = object["user"]?.stringValue ?? ""
            let port = object["port"]?.stringValue ?? ""
            let identity = object["identity"]?.stringValue ?? ""
            guard let built = SavedMachine.make(
                address: address,
                user: user,
                port: port,
                identityFile: identity
            ) else {
                throw AgentError(
                    code: "invalid_params",
                    message: "a machine needs an address and valid user, port and identity"
                )
            }
            machine = built
        }
        guard let machine else {
            throw AgentError(code: "invalid_params", message: "host is required")
        }
        let saved = machine
        let url = AgentMachineAccess.savedURL()
        let ok = await Task.detached(priority: .utility) {
            SavedMachineStore.save(saved, to: url)
        }.value
        guard ok else {
            throw AgentError(code: "internal", message: "the machine could not be saved")
        }
        if let controller = AgentMachineAccess.machineController() {
            NotificationCenter.default.post(
                name: MachineWorkspaceController.didChangeNotification,
                object: controller
            )
        }
        var result: [String: JSONValue] = [
            "saved": .bool(true),
            "host": .string(machine.host.rawValue),
            "display_name": .string(machine.host.displayName),
        ]
        if let identity = machine.identityFile {
            result["identity"] = .string(identity)
        }
        return .object(result)
    }
}

@MainActor
private struct MachineRemoveHandler: AgentHandler {
    let method = "machine.remove"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        guard let raw = object["host"]?.stringValue ?? object["display_name"]?.stringValue,
              !raw.isEmpty
        else {
            throw AgentError(code: "invalid_params", message: "host is required")
        }
        let url = AgentMachineAccess.savedURL()
        let removedHost: String? = await Task.detached(priority: .utility) {
            let machines = SavedMachineStore.load(from: url)
            let kept = machines.filter {
                $0.host.rawValue != raw && $0.host.displayName != raw
            }
            if kept.count == machines.count { return nil }
            do {
                try ConfigFile.write(Data(SavedMachineStore.render(kept).utf8), to: url)
                return raw
            } catch {
                return nil
            }
        }.value
        guard let removedHost else {
            throw AgentError(code: "not_found", message: "no saved machine with that host")
        }
        if let controller = AgentMachineAccess.machineController() {
            for machine in controller.machinesInOrder {
                guard let host = machine.host,
                      host.rawValue == raw || host.displayName == raw
                else { continue }
                controller.disconnect(machine.id)
            }
            NotificationCenter.default.post(
                name: MachineWorkspaceController.didChangeNotification,
                object: controller
            )
        }
        return .object(["removed": .bool(true), "host": .string(removedHost)])
    }
}

@MainActor
private struct MachineConnectHandler: AgentHandler {
    let method = "machine.connect"
    let effect: AgentEffect = .needsPerson

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        guard let controller = AgentMachineAccess.machineController() else {
            throw AgentError(code: "internal", message: "the app has no machine controller")
        }
        let window: NSWindow
        let machineID: MachineID
        let hostText: String
        if let id = AgentMachineAccess.machineID(object["machine_id"]),
           let machine = controller.workspace.machine(id),
           let host = machine.host
        {
            machineID = id
            hostText = host.rawValue
            window = controller.connect(id) ?? controller.connect(to: host)
        } else {
            let host = try AgentMachineAccess.host(object["host"])
            window = controller.connect(to: host)
            hostText = host.rawValue
            machineID =
                controller.workspace.order.first(where: {
                    controller.workspace.machine($0)?.host == host
                }) ?? controller.localMachineID
        }
        var result: [String: JSONValue] = [
            "machine_id": .string(machineID.rawValue.uuidString),
            "host": .string(hostText),
            "connecting": .bool(true),
        ]
        if let windowID = controller.windowID(for: window) {
            result["window_id"] = .string(windowID.rawValue.uuidString)
        }
        return .object(result)
    }
}

@MainActor
private struct MachineDisconnectHandler: AgentHandler {
    let method = "machine.disconnect"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        guard let controller = AgentMachineAccess.machineController() else {
            throw AgentError(code: "internal", message: "the app has no machine controller")
        }
        var id = AgentMachineAccess.machineID(object["machine_id"])
        if id == nil, let raw = object["host"]?.stringValue {
            id = controller.workspace.order.first(where: {
                guard let machine = controller.workspace.machine($0) else { return false }
                return machine.host?.rawValue == raw || machine.host?.displayName == raw
            })
        }
        guard let id, id != controller.localMachineID,
              let machine = controller.workspace.machine(id), !machine.isLocal
        else {
            throw AgentError(code: "not_found", message: "no such machine")
        }
        controller.disconnect(id)
        return .object([
            "disconnected": .bool(true),
            "machine_id": .string(id.rawValue.uuidString),
        ])
    }
}

@MainActor
private struct MachineOpenHandler: AgentHandler {
    let method = "machine.open"
    let effect: AgentEffect = .needsPerson

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentPaneTabAccess.object(params)
        guard let controller = AgentMachineAccess.machineController() else {
            throw AgentError(code: "internal", message: "the app has no machine controller")
        }
        let host: MachineHost
        if let id = AgentMachineAccess.machineID(object["machine_id"]),
           let machine = controller.workspace.machine(id),
           let found = machine.host
        {
            host = found
        } else {
            host = try AgentMachineAccess.host(object["host"])
        }
        let window = controller.connect(to: host)
        let connected = await AgentPaneTabWait.until(timeout: 15) {
            if let session = controller.session(for: window), session.isReady,
               controller.machine(for: window).state == .connected
            {
                return true
            }
            return false
        }
        guard connected,
              let session = controller.session(for: window),
              let windowID = session.agentWindowID
        else {
            if case let .disconnected(reason) = controller.machine(for: window).state {
                throw AgentError(
                    code: "error",
                    message: "the machine could not be reached: \(reason.label)"
                )
            }
            throw AgentError(code: "timeout", message: "the machine did not connect")
        }
        let kind = object["kind"]?.stringValue ?? "pane"
        guard ["window", "tab", "pane"].contains(kind) else {
            throw AgentError(code: "invalid_params", message: "kind must be window, tab or pane")
        }
        let countValue = object["count"]?.numberValue
        let count = max(1, min(64, Int(countValue ?? 1)))
        var direction = "right"
        if let raw = object["direction"] {
            guard let text = raw.stringValue,
                  ["left", "right", "up", "down"].contains(text)
            else {
                throw AgentError(
                    code: "invalid_params",
                    message: "direction must be left, right, up or down"
                )
            }
            direction = text
        }
        let explicitDirection = object["direction"] != nil
        var cwd: String?
        if let raw = object["cwd"] {
            guard let text = raw.stringValue, !text.isEmpty, !text.contains("\n") else {
                throw AgentError(code: "invalid_params", message: "cwd must be a directory path")
            }
            cwd = text
        }
        var title: String?
        if let raw = object["title"] {
            guard let text = raw.stringValue else {
                throw AgentError(code: "invalid_params", message: "title must be a string")
            }
            title = text
        }
        var command: String?
        if let raw = object["command"] {
            guard let text = raw.stringValue else {
                throw AgentError(code: "invalid_params", message: "command must be a string")
            }
            command = text
        }

        var createdPanes: [String] = []
        var tabID: String
        var basePane: String
        switch kind {
        case "tab":
            var params: [String: Any] = ["window_id": windowID, "index": session.tabs.count]
            if let title { params["title"] = title }
            if let cwd { params["new_pane"] = ["cwd": cwd] }
            let result = try await session.agentRequest(
                method: "tab.create",
                paramsJSON: try JSONSerialization.data(withJSONObject: params)
            )
            let decoded = (try? JSONSerialization.jsonObject(with: result) as? [String: Any]) ?? [:]
            guard let newTab = decoded["tab_id"] as? String,
                  let newPane = decoded["pane_id"] as? String
            else {
                throw AgentError(code: "internal", message: "the tab was not created")
            }
            tabID = newTab
            basePane = newPane
            createdPanes = [newPane]
            if count > 1 {
                createdPanes += try await AgentMachinePanes.split(
                    session: session,
                    anchor: newPane,
                    count: count - 1,
                    direction: explicitDirection ? direction : nil,
                    cwd: cwd
                )
            }
        case "pane":
            let requested = object["pane"]?.stringValue
            let anchor: String
            if let requested, session.ownsAgentPane(requested) {
                anchor = requested
            } else {
                anchor = session.selectedPaneID ?? session.tabs.first?.paneID ?? ""
            }
            guard !anchor.isEmpty else {
                throw AgentError(code: "not_found", message: "no pane to split on the machine")
            }
            basePane = anchor
            tabID = session.tabs.first(where: { $0.paneIDs.contains(anchor) })?.daemonTabID
                ?? session.tabs.first?.daemonTabID ?? ""
            createdPanes = try await AgentMachinePanes.split(
                session: session,
                anchor: anchor,
                count: count,
                direction: explicitDirection ? direction : nil,
                cwd: cwd
            )
        default:
            let anchor = session.selectedPaneID ?? session.tabs.first?.paneID ?? ""
            guard !anchor.isEmpty else {
                throw AgentError(code: "not_found", message: "no pane on the machine")
            }
            basePane = anchor
            tabID = session.tabs.first(where: { $0.paneIDs.contains(anchor) })?.daemonTabID
                ?? session.tabs.first?.daemonTabID ?? ""
            createdPanes = [anchor]
            if count > 1 {
                createdPanes += try await AgentMachinePanes.split(
                    session: session,
                    anchor: anchor,
                    count: count - 1,
                    direction: explicitDirection ? direction : nil,
                    cwd: cwd
                )
            }
        }
        if let command {
            for pane in createdPanes {
                try? await AgentMachinePanes.run(session: session, pane: pane, command: command)
            }
        }
        session.agentReload()
        let expected = Set(createdPanes)
        _ = await AgentPaneTabWait.until(timeout: 2) {
            let live = Set(session.tabs.flatMap(\.paneIDs))
            return expected.isSubset(of: live)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let paneIDs: [JSONValue] = createdPanes.map { .string($0) }
        return .object([
            "machine_id": .string(controller.machine(for: window).id.rawValue.uuidString),
            "host": .string(host.rawValue),
            "window_id": .string(windowID),
            "tab_id": .string(tabID),
            "pane_id": .string(createdPanes.first ?? basePane),
            "pane_ids": .array(paneIDs),
        ])
    }
}

@MainActor
enum AgentMachinePanes {
    static func split(
        session: TerminalWindowSession,
        anchor: String,
        count: Int,
        direction: String?,
        cwd: String?
    ) async throws -> [String] {
        guard count > 0 else { return [] }
        var paramsBase: [String: Any] = [:]
        if let cwd { paramsBase["new_pane"] = ["cwd": cwd] }
        if let direction {
            var created: [String] = []
            var target = anchor
            for _ in 0..<count {
                let pane = try await splitOnce(
                    session: session,
                    pane: target,
                    direction: direction,
                    base: paramsBase
                )
                created.append(pane)
                target = pane
            }
            return created
        }
        let total = count + 1
        let columns = Int(ceil(Double(total).squareRoot()))
        var rowTargets: [String] = [anchor]
        var created: [String] = []
        while rowTargets.count < columns {
            let pane = try await splitOnce(
                session: session,
                pane: rowTargets[rowTargets.count - 1],
                direction: "right",
                base: paramsBase
            )
            created.append(pane)
            rowTargets.append(pane)
        }
        var remaining = total - rowTargets.count
        var columnHead = rowTargets
        while remaining > 0 {
            let inRow = min(columns, remaining)
            for column in 0..<inRow {
                let pane = try await splitOnce(
                    session: session,
                    pane: columnHead[column],
                    direction: "down",
                    base: paramsBase
                )
                created.append(pane)
                columnHead[column] = pane
            }
            remaining -= inRow
        }
        return created
    }

    static func run(session: TerminalWindowSession, pane: String, command: String) async throws {
        _ = try await session.agentRequest(
            method: "pane.send",
            paramsJSON: JSONSerialization.data(withJSONObject: ["pane_id": pane, "text": command])
        )
        let enter: [String: Any] = [
            "action": 1, "flags": 0, "mods": 0, "consumed_mods": 0, "key": 58, "unshifted": 0,
        ]
        _ = try await session.agentRequest(
            method: "pane.send",
            paramsJSON: JSONSerialization.data(withJSONObject: ["pane_id": pane, "key": enter])
        )
    }

    private static func splitOnce(
        session: TerminalWindowSession,
        pane: String,
        direction: String,
        base: [String: Any]
    ) async throws -> String {
        var params = base
        params["pane_id"] = pane
        params["direction"] = direction
        let data = try await session.agentRequest(
            method: "pane.split",
            paramsJSON: try JSONSerialization.data(withJSONObject: params)
        )
        let decoded = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard let created = decoded["pane_id"] as? String else {
            throw AgentError(code: "internal", message: "the pane was not created")
        }
        return created
    }
}
