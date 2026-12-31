import Foundation

/// What a reconnect must ask the daemon for. The pane and view size are fixed
/// while the window exists, so a reconnect returns to the same screen instead
/// of opening a new shell.
public struct MachineAttachRequest: Equatable, Sendable {
    public let machine: MachineID
    public let paneID: UUID
    public let viewSize: MachineViewSize
    public let lastSequence: UInt64

    public init(machine: MachineID, paneID: UUID, viewSize: MachineViewSize, lastSequence: UInt64) {
        self.machine = machine
        self.paneID = paneID
        self.viewSize = viewSize
        self.lastSequence = lastSequence
    }
}

public enum MachineSessionEvent: Equatable, Sendable {
    case appQuit
    case appLaunch
    case networkLost
    case networkRestored
    case sleep
    case wake
    case attachSucceeded(MachineScreen)
    case attachFailed
    case targetStopped
}

public enum MachineSessionEffect: Equatable, Sendable {
    /// Drop the transport. The remote daemon keeps every program running.
    case detach
    /// Ask the daemon to attach to this pane at this size.
    case attach(MachineAttachRequest)
    /// Keep the last screen on screen, dimmed and marked reconnecting.
    case keepScreen
}

/// One pane's connection to one machine.
///
/// The app never merges live events into a stale screen. While reconnecting it
/// keeps the last snapshot visible, rejects input, and adopts the daemon's
/// next snapshot as a whole. That makes app quit, network loss and sleep all
/// return to the exact remote screen.
public struct MachineSession: Equatable, Sendable {
    public let machine: MachineID
    public let paneID: UUID
    public private(set) var viewSize: MachineViewSize
    public private(set) var state: MachineConnectionState
    public private(set) var screen: MachineScreen?
    public private(set) var droppedInputBytes: Int

    private var attempts: Int
    private let initialDelayMilliseconds: UInt64
    private let maximumDelayMilliseconds: UInt64

    public init(
        machine: MachineID,
        paneID: UUID,
        viewSize: MachineViewSize = .standard,
        state: MachineConnectionState = .connecting(attempt: 1),
        initialDelayMilliseconds: UInt64 = 250,
        maximumDelayMilliseconds: UInt64 = 30_000
    ) {
        self.machine = machine
        self.paneID = paneID
        self.viewSize = viewSize
        self.state = state
        self.screen = nil
        self.droppedInputBytes = 0
        self.attempts = 1
        self.initialDelayMilliseconds = initialDelayMilliseconds
        self.maximumDelayMilliseconds = maximumDelayMilliseconds
    }

    /// True when the last exact screen is still being drawn while the
    /// connection is down.
    public var showsLastScreen: Bool {
        screen != nil && state != .connected
    }

    public var attachRequest: MachineAttachRequest {
        MachineAttachRequest(
            machine: machine,
            paneID: paneID,
            viewSize: viewSize,
            lastSequence: screen?.sequence ?? 0
        )
    }

    /// Returns true only when the input may be sent now. Input while
    /// disconnected is counted and dropped, never queued for a later replay.
    @discardableResult
    public mutating func sendInput(_ bytes: [UInt8]) -> Bool {
        guard state.acceptsInput else {
            droppedInputBytes += bytes.count
            return false
        }
        return true
    }

    public mutating func apply(_ event: MachineSessionEvent) -> [MachineSessionEffect] {
        switch event {
        case .appQuit:
            guard state != .disconnected(reason: .appQuit) else { return [] }
            state = .disconnected(reason: .appQuit)
            return [.detach, .keepScreen]

        case .appLaunch:
            guard case let .disconnected(reason) = state, reason == .appQuit || reason == .closed else {
                return []
            }
            attempts = 1
            state = .connecting(attempt: attempts)
            return [.attach(attachRequest)]

        case .networkLost:
            if case .disconnected = state { return [] }
            attempts = 1
            state = .reconnecting(attempt: attempts, delayMilliseconds: delay(for: attempts))
            return [.detach, .keepScreen]

        case .networkRestored:
            switch state {
            case .reconnecting, .suspended:
                attempts = 1
                state = .connecting(attempt: attempts)
                return [.attach(attachRequest)]
            default:
                return []
            }

        case .sleep:
            if case .disconnected = state { return [] }
            state = .suspended
            return [.detach, .keepScreen]

        case .wake:
            guard state == .suspended else { return [] }
            attempts = 1
            state = .connecting(attempt: attempts)
            return [.attach(attachRequest)]

        case let .attachSucceeded(snapshot):
            guard snapshot.paneID == paneID, snapshot.viewSize.isValid else {
                return retryAfterFailure()
            }
            if let current = screen, snapshot.sequence < current.sequence {
                return retryAfterFailure()
            }
            screen = snapshot
            viewSize = snapshot.viewSize
            attempts = 0
            state = .connected
            return []

        case .attachFailed:
            if case .disconnected(reason: .stopped) = state { return [] }
            return retryAfterFailure()

        case .targetStopped:
            guard state != .disconnected(reason: .stopped) else { return [] }
            state = .disconnected(reason: .stopped)
            return [.detach, .keepScreen]
        }
    }

    private mutating func retryAfterFailure() -> [MachineSessionEffect] {
        attempts += 1
        state = .reconnecting(attempt: attempts, delayMilliseconds: delay(for: attempts))
        return [.keepScreen]
    }

    private func delay(for attempt: Int) -> UInt64 {
        guard attempt > 1 else { return initialDelayMilliseconds }
        var value = initialDelayMilliseconds
        var remaining = attempt - 1
        while remaining > 0 && value < maximumDelayMilliseconds {
            if value > maximumDelayMilliseconds / 2 {
                value = maximumDelayMilliseconds
                break
            }
            value *= 2
            remaining -= 1
        }
        return min(value, maximumDelayMilliseconds)
    }
}
