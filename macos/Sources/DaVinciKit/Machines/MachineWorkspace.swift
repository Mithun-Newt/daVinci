import Foundation

/// Hidden windows that belong to the same machine. The Window menu shows one
/// submenu per group so two windows called "Build" on two Macs stay distinct.
public struct MachineWindowGroup: Equatable, Sendable {
    public let machine: MachineID
    public let displayName: String
    public let isLocal: Bool
    public let windows: [HiddenWindowEntry]

    public init(machine: MachineID, displayName: String, isLocal: Bool, windows: [HiddenWindowEntry]) {
        self.machine = machine
        self.displayName = displayName
        self.isLocal = isLocal
        self.windows = windows
    }
}

public enum MachineWorkspaceError: Error, Equatable, Sendable {
    case unknownMachine(MachineID)
}

/// The app-side registry of machines and the windows that belong to them.
///
/// A window belongs to exactly one machine. Connecting again to a host reuses
/// its machine and connection instead of creating a second one.
public struct MachineWorkspace: Equatable, Sendable {
    public private(set) var machines: [MachineID: Machine]
    public private(set) var order: [MachineID]
    public private(set) var windowMachines: [WindowID: MachineID]
    public let localMachineID: MachineID

    public init(localMachineID: MachineID = MachineID()) {
        self.localMachineID = localMachineID
        self.machines = [
            localMachineID: Machine(id: localMachineID, host: nil, state: .connected)
        ]
        self.order = [localMachineID]
        self.windowMachines = [:]
    }

    public func machine(_ id: MachineID) -> Machine? {
        machines[id]
    }

    public var remoteMachines: [Machine] {
        order.compactMap { machines[$0] }.filter { !$0.isLocal }
    }

    /// Add a host and return its machine. A host already connected by this
    /// app keeps the same identity, so one machine never becomes two windows'
    /// separate connections.
    @discardableResult
    public mutating func connect(
        to host: MachineHost,
        id: MachineID = MachineID()
    ) -> MachineID {
        if let existing = order.first(where: { machines[$0]?.host == host }) {
            return existing
        }
        machines[id] = Machine(id: id, host: host, state: .connecting(attempt: 1))
        order.append(id)
        return id
    }

    /// Add a local container or VM target, reusing its existing machine if present.
    @discardableResult
    public mutating func connect(
        to target: LocalRuntimeTarget,
        id: MachineID = MachineID()
    ) -> MachineID {
        if let existing = order.first(where: { machines[$0]?.runtimeTarget == target }) {
            return existing
        }
        machines[id] = Machine(
            id: id,
            host: nil,
            runtimeTarget: target,
            state: .connecting(attempt: 1)
        )
        order.append(id)
        return id
    }

    /// Marks a container or VM machine stopped so its windows stop retrying and
    /// show "Stopped" instead of hanging.
    public mutating func markStopped(_ id: MachineID) {
        guard var value = machines[id], !value.isLocal else { return }
        value.state = .disconnected(reason: .stopped)
        machines[id] = value
    }

    public mutating func removeMachine(_ id: MachineID) {
        guard id != localMachineID else { return }
        machines.removeValue(forKey: id)
        order.removeAll { $0 == id }
        windowMachines = windowMachines.filter { $0.value != id }
    }

    /// Put a window on a machine. A window can only be on one machine at a
    /// time, so rebinding replaces its previous machine.
    public mutating func bind(window: WindowID, to machine: MachineID) throws {
        guard machines[machine] != nil else { throw MachineWorkspaceError.unknownMachine(machine) }
        windowMachines[window] = machine
    }

    public mutating func unbind(window: WindowID) {
        windowMachines.removeValue(forKey: window)
    }

    /// Unbound windows belong to this Mac, which is also the case before the
    /// first `bind` after launch.
    public func machine(for window: WindowID) -> Machine {
        let id = windowMachines[window] ?? localMachineID
        return machines[id]
            ?? Machine(id: localMachineID, host: nil, state: .connected)
    }

    public func windows(for machine: MachineID) -> [WindowID] {
        windowMachines
            .filter { $0.value == machine }
            .keys
            .sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }
    }

    /// The window title: the tab title, the machine and, while it is not
    /// connected, the reconnect state. A local window is unchanged.
    public func title(tabTitle: String, for window: WindowID) -> String {
        title(tabTitle: tabTitle, machine: machine(for: window))
    }

    public func title(tabTitle: String, machine: Machine) -> String {
        guard !machine.isLocal else { return tabTitle }
        var parts = [tabTitle, machine.displayName].filter { !$0.isEmpty }
        if machine.state != .connected {
            parts.append(machine.state.label)
        }
        return parts.joined(separator: " — ")
    }

    public mutating func setState(_ state: MachineConnectionState, for machine: MachineID) {
        guard var value = machines[machine] else { return }
        value.state = state
        machines[machine] = value
    }

    /// Group hidden windows by their machine, in machine creation order with
    /// this Mac first. A group only appears when it has a hidden window.
    public func hiddenGroups(from entries: [HiddenWindowEntry]) -> [MachineWindowGroup] {
        guard !entries.isEmpty else { return [] }
        var grouped: [MachineID: [HiddenWindowEntry]] = [:]
        for entry in entries {
            grouped[machine(for: entry.id).id, default: []].append(entry)
        }
        return order.compactMap { id in
            guard let windows = grouped[id], !windows.isEmpty, let value = machines[id] else {
                return nil
            }
            return MachineWindowGroup(
                machine: id,
                displayName: value.displayName,
                isLocal: value.isLocal,
                windows: windows
            )
        }
    }
}
