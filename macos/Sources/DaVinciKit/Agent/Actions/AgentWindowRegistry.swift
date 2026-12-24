import AppKit
import Foundation

/// The terminal windows and sessions the app has attached, so agent calls can
/// find the window behind a pane ID and list live state. AppKit windows and
/// sessions are not `Sendable`; everything here is main-actor state.
@MainActor
public final class AgentWindowRegistry {
    public static let shared = AgentWindowRegistry()

    private final class Box {
        weak var window: NSWindow?
        weak var session: TerminalWindowSession?
    }

    private var boxes: [ObjectIdentifier: Box] = [:]
    private var order: [ObjectIdentifier] = []

    /// The configuration the app is currently running with. The app delegate
    /// wires this to its live `ConfigStore`; tests set it directly.
    public var configuration: () -> AppConfig = { .default }

    /// Reload the app's live settings at once after an agent writes the file.
    /// The app delegate wires this to `ConfigStore.reload()`.
    public var reloadConfiguration: () -> Void = {}

    /// The app's machine controller, for the `machine.*` endpoint methods.
    /// The app delegate installs it; tests replace this directly.
    public var machineController: () -> MachineWorkspaceController? = { nil }

    public init() {}

    public func register(session: TerminalWindowSession, window: NSWindow) {
        let key = ObjectIdentifier(window)
        let box = Box()
        box.window = window
        box.session = session
        boxes[key] = box
        order.removeAll { $0 == key }
        order.append(key)
    }

    /// Live entries, newest first, pruned of windows or sessions the app
    /// released.
    public var entries: [(window: NSWindow, session: TerminalWindowSession)] {
        var result: [(NSWindow, TerminalWindowSession)] = []
        for key in order.reversed() {
            guard let box = boxes[key] else { continue }
            guard let window = box.window, let session = box.session else {
                boxes.removeValue(forKey: key)
                order.removeAll { $0 == key }
                continue
            }
            result.append((window, session))
        }
        return result
    }

    public func session(for window: NSWindow) -> TerminalWindowSession? {
        boxes[ObjectIdentifier(window)]?.session
    }

    public func window(for session: TerminalWindowSession) -> NSWindow? {
        boxes.values.first { $0.session === session }?.window
    }

    /// The window and session that hold `paneID`, when one is attached.
    public func host(ofPane paneID: String) -> (window: NSWindow, session: TerminalWindowSession)? {
        for (window, session) in entries where session.ownsAgentPane(paneID) {
            return (window, session)
        }
        return nil
    }

    /// A visible terminal window to show confirmations in, preferring the
    /// pane's own window, then the key window, then the main window.
    public func targetWindow(forPane paneID: String?) -> NSWindow? {
        if let paneID, let host = host(ofPane: paneID) {
            return host.window
        }
        if let key = NSApp.keyWindow, session(for: key) != nil {
            return key
        }
        return entries.first(where: { $0.window.isVisible })?.window ?? entries.first?.window
    }
}
