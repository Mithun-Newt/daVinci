import AppKit
import Carbon.HIToolbox

/// Registers the global shortcuts with the system. A global chord reaches the
/// app from any application because the system owns the hot key; the app only
/// performs the action when the system calls back. Carbon's hot key API is
/// public, needs no accessibility trust and leaves no event tap behind.
@MainActor
public final class GlobalHotkeyController {
    /// The one controller the app registers hot keys through, so a second
    /// Carbon handler cannot replace the first's callback.
    public static let shared = GlobalHotkeyController()

    /// The four-character signature that marks our hot keys.
    private static let signature: OSType = 0x6461_5669

    /// Runs on the main thread from the Carbon event target, so it can hop
    /// into the main actor and perform the action.
    nonisolated(unsafe) private static weak var active: GlobalHotkeyController?

    public private(set) var registered: [GlobalShortcutAction: ShortcutBinding] = [:]
    public var onAction: ((GlobalShortcutAction) -> Void)?

    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var actionsByID: [UInt32: GlobalShortcutAction] = [:]
    private var nextID: UInt32 = 1

    public init() {
        installHandler()
        Self.active = self
    }

    /// Replace every registration in one step. Called at launch and after the
    /// shortcuts file changes; unregistering first means a removed or rebound
    /// chord never stays hot. The app owns one controller for its lifetime and
    /// calls `stop()` at quit, so the handler and its hot keys never outlive it.
    public func register(_ bindings: [GlobalShortcutAction: ShortcutBinding]) {
        unregisterAll()
        for (action, binding) in bindings.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let id = nextID
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(binding.key.keyCode),
                Self.carbonModifiers(binding.modifiers),
                EventHotKeyID(signature: Self.signature, id: id),
                GetApplicationEventTarget(),
                0,
                &ref
            )
            guard status == noErr, let ref else { continue }
            nextID += 1
            refs.append(ref)
            actionsByID[id] = action
            registered[action] = binding
        }
    }

    /// Gives every chord back to the system, such as at quit.
    public func stop() {
        unregisterAll()
    }

    /// The Carbon modifier mask for a binding. Exposed for the checks, which
    /// cannot register a system hot key in a test process.
    public static func carbonModifiers(_ modifiers: ShortcutModifiers) -> UInt32 {
        var value: UInt32 = 0
        if modifiers.contains(.command) { value |= UInt32(cmdKey) }
        if modifiers.contains(.option) { value |= UInt32(optionKey) }
        if modifiers.contains(.control) { value |= UInt32(controlKey) }
        if modifiers.contains(.shift) { value |= UInt32(shiftKey) }
        return value
    }

    private func unregisterAll() {
        for ref in refs {
            UnregisterEventHotKey(ref)
        }
        refs.removeAll()
        actionsByID.removeAll()
        registered.removeAll()
    }

    private func installHandler() {
        guard handler == nil else { return }
        var specs = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
        ]
        InstallEventHandler(
            GetApplicationEventTarget(),
            Self.callback,
            specs.count,
            &specs,
            nil,
            &handler
        )
    }

    private nonisolated static let callback: EventHandlerUPP = { _, event, _ in
        guard let event else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &id
        )
        guard status == noErr else { return OSStatus(eventNotHandledErr) }
        MainActor.assumeIsolated {
            guard let controller = active else { return }
            // A Settings recorder owns the next chord; the system hot key
            // stays registered but does not fire while the recorder listens.
            guard !ShortcutRecordingSession.isActive else { return }
            guard let action = controller.actionsByID[id.id] else { return }
            controller.onAction?(action)
        }
        return noErr
    }
}
