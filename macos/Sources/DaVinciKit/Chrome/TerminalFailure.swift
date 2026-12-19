import Foundation

/// The failure surfaces the first window can show. Each one names the actual
/// cause, never a blank pane, and every retryable case exposes one action the
/// overlay can bind to a fresh connection attempt.
public enum TerminalFailure: Equatable, Sendable {
    case daemonDown
    case daemonStartFailed
    case versionMismatch(detail: String)
    case remoteUnreachable(detail: String)
    case unsupported(detail: String)
    case invalidLayout(detail: String)
    case interrupted(detail: String)

    public var title: String {
        switch self {
        case .daemonDown:
            "The daemon is not available"
        case .daemonStartFailed:
            "The daemon could not start"
        case .versionMismatch:
            "The daemon uses a different terminal engine"
        case .remoteUnreachable:
            "The remote machine cannot be reached"
        case .unsupported:
            "The daemon cannot attach a terminal"
        case .invalidLayout:
            "The daemon returned no terminal pane"
        case .interrupted:
            "The terminal connection was interrupted"
        }
    }

    public var detail: String {
        switch self {
        case .daemonDown:
            "Start daVinci's background daemon, or run `davinci` once in a terminal, then retry."
        case .daemonStartFailed:
            "The bundled daemon did not open its socket in time. Its log is beside the socket in Application Support."
        case .versionMismatch(let detail), .remoteUnreachable(let detail),
             .unsupported(let detail), .invalidLayout(let detail),
             .interrupted(let detail):
            detail
        }
    }

    /// Every case offers Retry. A version mismatch keeps the old daemon and
    /// its sessions running; retrying only rechecks the connection.
    public var actionTitle: String {
        switch self {
        case .interrupted:
            "Reconnect"
        default:
            "Retry"
        }
    }

    public var isRetryable: Bool { true }

    /// The local background service stopped answering. The window says it in
    /// the owner's words and offers Reconnect, which starts the daemon again.
    public var isServiceFailure: Bool {
        switch self {
        case .daemonDown, .daemonStartFailed, .interrupted:
            true
        default:
            false
        }
    }

    /// VoiceOver hears the same cause and action as the screen.
    public var accessibilityHelp: String {
        "\(actionTitle) connects this window to the daemon again."
    }

    /// One plain sentence for a failed connection toast. The session reports
    /// the SSH cause in `detail`; a recognised cause becomes one sentence and
    /// unknown text is shown exactly as reported, never a generic phrase.
    public func connectionReason(port: UInt16? = nil) -> String {
        let text = Self.normalizeLine(detail)
        if Self.matches(text, [
            "host key", "identification has changed", "verification failed",
            "possible dns spoofing",
        ]) {
            return "The saved host key does not match this machine."
        }
        if Self.matches(text, [
            "authenticity of host", "are you sure you want to continue",
        ]) {
            return "This machine's host key is not yet trusted."
        }
        if Self.matches(text, [
            "could not resolve", "nodename nor servname", "name or service not known",
            "host not found", "unknown host",
        ]) {
            return "The host name could not be found."
        }
        if Self.matches(text, ["connection refused"]) {
            guard let port else { return "The connection was refused." }
            return "The connection was refused on port \(port)."
        }
        if Self.matches(text, ["operation timed out", "timed out", "timeout"]) {
            return "The connection timed out."
        }
        if Self.matches(text, [
            "permission denied", "authentication failed", "too many authentication failures",
        ]) {
            return "The server rejected the login."
        }
        return text
    }

    private static func normalizeLine(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            if scalar.value == 0x20 || scalar.value == 0x09
                || scalar.value == 0x0A || scalar.value == 0x0D
            {
                if !result.isEmpty { pendingSpace = true }
                continue
            }
            if scalar.value < 0x20 || scalar.value == 0x7F {
                continue
            }
            if pendingSpace {
                result.append(" ")
                pendingSpace = false
            }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    private static func matches(_ text: String, _ phrases: [String]) -> Bool {
        phrases.contains { text.range(of: $0, options: .caseInsensitive) != nil }
    }
}
