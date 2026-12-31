import Foundation

/// App-side machine identity. It survives a daemon restart; a daemon ID never
/// crosses a machine boundary.
public struct MachineID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID

    public init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue.uuidString }
}

/// The exact view a remote daemon snapshots for a pane.
public struct MachineViewSize: Equatable, Sendable {
    public let cols: UInt16
    public let rows: UInt16
    public let cellWidth: UInt16
    public let cellHeight: UInt16

    public init(cols: UInt16, rows: UInt16, cellWidth: UInt16 = 1, cellHeight: UInt16 = 1) {
        self.cols = cols
        self.rows = rows
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
    }

    public static let standard = MachineViewSize(cols: 80, rows: 24)

    public var isValid: Bool {
        cols > 0 && rows > 0 && cellWidth > 0 && cellHeight > 0
    }
}

/// The last screen a pane displayed. A reconnect replaces it wholesale with
/// the daemon's snapshot instead of merging live events into stale cells.
public struct MachineScreen: Equatable, Sendable {
    public let paneID: UUID
    public let viewSize: MachineViewSize
    public let sequence: UInt64
    public let cells: [UInt32]

    public init(paneID: UUID, viewSize: MachineViewSize, sequence: UInt64, cells: [UInt32]) {
        self.paneID = paneID
        self.viewSize = viewSize
        self.sequence = sequence
        self.cells = cells
    }

    public static func blank(
        paneID: UUID,
        viewSize: MachineViewSize = .standard,
        sequence: UInt64 = 0
    ) -> MachineScreen {
        MachineScreen(
            paneID: paneID,
            viewSize: viewSize,
            sequence: sequence,
            cells: Array(repeating: 0x20, count: Int(viewSize.cols) * Int(viewSize.rows))
        )
    }
}

public enum MachineDisconnectReason: String, Equatable, Sendable {
    case network
    case sleep
    case appQuit
    case hostKeyChanged
    case authentication
    case closed
    case daemonRestarted
    case stopped

    public var label: String {
        switch self {
        case .network: "Network lost"
        case .sleep: "Mac asleep"
        case .appQuit: "App quit"
        case .hostKeyChanged: "Host key changed"
        case .authentication: "Authentication failed"
        case .closed: "Disconnected"
        case .daemonRestarted: "Daemon restarted"
        case .stopped: "Stopped"
        }
    }
}

/// What the user sees for a machine. Keys typed while disconnected are
/// rejected rather than queued, so they can never be replayed later.
public enum MachineConnectionState: Equatable, Sendable {
    case connecting(attempt: Int)
    case connected
    case reconnecting(attempt: Int, delayMilliseconds: UInt64)
    case suspended
    case disconnected(reason: MachineDisconnectReason)

    public var acceptsInput: Bool {
        if case .connected = self { return true }
        return false
    }

    public var isReconnecting: Bool {
        switch self {
        case .connecting, .reconnecting, .suspended: true
        case .connected, .disconnected: false
        }
    }

    public var label: String {
        switch self {
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case let .reconnecting(_, delay): "Reconnecting in \(Self.describe(delay))"
        case .suspended: "Suspended"
        case let .disconnected(reason): reason.label
        }
    }

    private static func describe(_ milliseconds: UInt64) -> String {
        if milliseconds < 1_000 { return "\(milliseconds) ms" }
        return "\(milliseconds / 1_000) s"
    }
}

/// A machine the app knows how to reach. A machine with neither an SSH host
/// nor a local runtime target is this Mac.
public struct Machine: Equatable, Sendable {
    public let id: MachineID
    public let host: MachineHost?
    public let runtimeTarget: LocalRuntimeTarget?
    public var state: MachineConnectionState

    public init(
        id: MachineID = MachineID(),
        host: MachineHost?,
        runtimeTarget: LocalRuntimeTarget? = nil,
        state: MachineConnectionState = .connecting(attempt: 1)
    ) {
        self.id = id
        self.host = host
        self.runtimeTarget = runtimeTarget
        self.state = state
    }

    public var isLocal: Bool { host == nil && runtimeTarget == nil }

    /// The local machine's user-visible name. macOS reports the computer name
    /// through `Host`; "This Mac" is only the fallback when the system gives
    /// no name at all.
    public static var localDisplayName: String {
        if let name = Host.current().localizedName,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return "This Mac"
    }

    public var displayName: String {
        host?.displayName ?? runtimeTarget?.displayName ?? Machine.localDisplayName
    }
}
