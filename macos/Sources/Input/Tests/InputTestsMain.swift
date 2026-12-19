import AppKit
import Darwin

@main
struct InputTestsMain {
    @MainActor
    static func main() {
        _ = NSApplication.shared

        var failures = 0
        func check(_ name: String, _ condition: Bool) {
            if condition {
                print("ok: \(name)")
            } else {
                print("FAIL: \(name)")
                failures += 1
            }
        }

        func event(
            keyCode: UInt16,
            characters: String = "",
            ignoring: String? = nil,
            flags: NSEvent.ModifierFlags = [],
            isARepeat: Bool = false,
            type: NSEvent.EventType = .keyDown,
            windowNumber: Int = 0
        ) -> NSEvent {
            guard let event = NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: ignoring ?? characters,
                isARepeat: isARepeat,
                keyCode: keyCode
            ) else {
                fatalError("could not build a synthetic key event")
            }
            return event
        }

        func flags(_ base: NSEvent.ModifierFlags, deviceBits: UInt) -> NSEvent.ModifierFlags {
            NSEvent.ModifierFlags(rawValue: base.rawValue | deviceBits)
        }

        let map = TerminalPhysicalKeyMap.self
        check("map A", map.ghosttyKey(forVirtualKey: 0x00) == 20)
        check("map Z", map.ghosttyKey(forVirtualKey: 0x06) == 45)
        check("map digit 1", map.ghosttyKey(forVirtualKey: 0x12) == 7)
        check("map return", map.ghosttyKey(forVirtualKey: 0x24) == 58)
        check("map escape", map.ghosttyKey(forVirtualKey: 0x35) == 120)
        check("map arrow left", map.ghosttyKey(forVirtualKey: 0x7B) == 76)
        check("map arrow up", map.ghosttyKey(forVirtualKey: 0x7E) == 78)
        check("map F1", map.ghosttyKey(forVirtualKey: 0x7A) == 121)
        check("map keypad 0", map.ghosttyKey(forVirtualKey: 0x52) == 80)
        check("map JIS yen", map.ghosttyKey(forVirtualKey: 0x5D) == 19)
        check("map ISO section", map.ghosttyKey(forVirtualKey: 0x0A) == 17)
        check("map unknown is unidentified", map.ghosttyKey(forVirtualKey: 0x7F) == 0)

        check("option none is never alt", !OptionAsAlt.none.includes(right: false) && !OptionAsAlt.none.includes(right: true))
        check("option left is left only", OptionAsAlt.left.includes(right: false) && !OptionAsAlt.left.includes(right: true))
        check("option right is right only", !OptionAsAlt.right.includes(right: false) && OptionAsAlt.right.includes(right: true))
        check("option both is both", OptionAsAlt.both.includes(right: false) && OptionAsAlt.both.includes(right: true))

        let plain = TerminalKeyTranslator()
        let shiftedA = plain.translate(event(keyCode: 0x00, characters: "A", ignoring: "A", flags: [.shift]))
        check("shifted A keeps physical key", shiftedA.key == 20)
        check("shifted A reports unshifted scalar", shiftedA.unshifted == 97)
        check("shifted A carries text", shiftedA.text == "A")
        check("shifted A consumes shift", shiftedA.consumedMods == .shift)
        check("shifted A reports shift", shiftedA.mods.contains(.shift))

        let rightShift = event(keyCode: 0x3C, characters: "", flags: [.shift])
        check("right shift sets side bit", plain.modifiers(for: rightShift).contains([.shift, .shiftRight]))

        let controlC = plain.translate(event(keyCode: 0x08, characters: "\u{03}", ignoring: "c", flags: [.control]))
        check("control C maps physical C", controlC.key == 22)
        check("control C keeps layout text", controlC.text == "c")
        check("control C reports control", controlC.mods.contains(.control))

        let leftOptionBits: UInt = 0x20
        let rightOptionBits: UInt = 0x40
        let leftOptionF = event(
            keyCode: 0x03,
            characters: "ƒ",
            ignoring: "f",
            flags: flags([.option], deviceBits: leftOptionBits)
        )
        let rightOptionF = event(
            keyCode: 0x03,
            characters: "ƒ",
            ignoring: "f",
            flags: flags([.option], deviceBits: rightOptionBits)
        )
        let optionLeft = TerminalKeyTranslator(optionAsAlt: .left)
        check("left option is direct with left policy", optionLeft.route(for: leftOptionF, hasMarkedText: false) == .direct)
        check("right option composes with left policy", optionLeft.route(for: rightOptionF, hasMarkedText: false) == .interpret)
        let altF = optionLeft.translate(leftOptionF)
        check("option-as-alt keeps base text", altF.text == "f")
        check("option-as-alt reports alt", altF.mods.contains(.option))
        check("left option sets side bit", !altF.mods.contains(.optionRight))
        let rightAlt = TerminalKeyTranslator(optionAsAlt: .right).translate(rightOptionF)
        check("right option sets side bit", rightAlt.mods.contains([.option, .optionRight]))
        check("option none composes", TerminalKeyTranslator(optionAsAlt: .none).route(for: leftOptionF, hasMarkedText: false) == .interpret)

        check("plain text goes to the input method", plain.route(for: event(keyCode: 0x00, characters: "a"), hasMarkedText: false) == .interpret)
        check("return is a terminal key", plain.route(for: event(keyCode: 0x24, characters: "\r"), hasMarkedText: false) == .direct)
        check("arrow is a terminal key", plain.route(for: event(keyCode: 0x7B, characters: ""), hasMarkedText: false) == .direct)
        check("control is a terminal key", plain.route(for: event(keyCode: 0x08, characters: "\u{03}", flags: [.control]), hasMarkedText: false) == .direct)
        check("command is an application shortcut", plain.route(for: event(keyCode: 0x01, characters: "s", flags: [.command]), hasMarkedText: false) == .application)
        check("marked text keeps keys in the input method", plain.route(for: event(keyCode: 0x24, characters: "\r"), hasMarkedText: true) == .interpret)

        let repeated = plain.translate(event(keyCode: 0x00, characters: "a", isARepeat: true))
        check("repeat action is preserved", repeated.action == .keyRepeat)
        let released = plain.translate(event(keyCode: 0x00, characters: "a", type: .keyUp), action: .release)
        check("release action is preserved", released.action == .release)
        check("release carries no text", released.text.isEmpty)

        let functionKey = plain.translate(event(keyCode: 0x7A, characters: "\u{F704}", ignoring: "\u{F704}"))
        check("function key text is dropped", functionKey.text.isEmpty)
        check("function key keeps physical key", functionKey.key == 121)

        let sink = RecordingSink()
        let controller = TerminalInputController(sink: sink)
        let _: any NSTextInputClient = controller

        controller.commitText("a", for: event(keyCode: 0x00, characters: "a"))
        check("plain commit becomes a key event", sink.events.last == .key(TerminalKeyEvent(action: .press, key: 20, unshifted: 97, text: "a")))

        controller.commitText("A", for: event(keyCode: 0x00, characters: "A", ignoring: "A", flags: [.shift]))
        if case .key(let key)? = sink.events.last {
            check("shifted commit keeps text and shift", key.text == "A" && key.consumedMods == .shift)
        } else {
            check("shifted commit keeps text and shift", false)
        }

        controller.commitText("a", for: event(keyCode: 0x00, characters: "a", isARepeat: true))
        if case .key(let key)? = sink.events.last {
            check("repeat commit stays repeated", key.action == .keyRepeat)
        } else {
            check("repeat commit stays repeated", false)
        }

        controller.commitText("é", for: event(keyCode: 0x0E, characters: "é", ignoring: "e", flags: [.option]))
        check("option composition commits text", sink.events.last == .text("é"))

        controller.commitText("😀")
        check("emoji picker commits text", sink.events.last == .text("😀"))

        controller.setMarkedText("にほん", selectedRange: NSRange(location: 1, length: 1), replacementRange: NSRange(location: NSNotFound, length: 0))
        check("marked text is active", controller.hasMarkedText())
        check("marked range uses UTF-16", controller.markedRange() == NSRange(location: 0, length: 3))
        check("marked selection is clamped", controller.selectedRange() == NSRange(location: 1, length: 1))
        check(
            "marked substring is exposed",
            controller.attributedSubstring(forProposedRange: NSRange(location: 0, length: 1), actualRange: nil)?.string == "に"
        )
        controller.unmarkText()
        check("unmark clears marked text", !controller.hasMarkedText())
        check("no marked selection after unmark", controller.selectedRange() == NSRange(location: NSNotFound, length: 0))
        check("no marked substring after unmark", controller.attributedSubstring(forProposedRange: NSRange(location: 0, length: 1), actualRange: nil) == nil)

        let imeCases: [(String, String, String)] = [
            ("Japanese", "にほん", "日本"),
            ("Chinese", "zhong", "中文"),
            ("Korean", "한", "한국"),
            ("Vietnamese", "tie", "tiếng"),
        ]
        for (name, preedit, commit) in imeCases {
            let imeSink = RecordingSink()
            let ime = TerminalInputController(sink: imeSink)
            ime.setMarkedText(preedit, selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            ime.insertText(commit, replacementRange: NSRange(location: NSNotFound, length: 0))
            check("\(name) IME commits literal text", imeSink.events.last == .text(commit))
            check("\(name) IME clears preedit", !ime.hasMarkedText())
        }

        let preeditSink = RecordingSink()
        let preedit = TerminalInputController(sink: preeditSink)
        var markedChanges: [String] = []
        preedit.markedTextDidChange = { markedChanges.append($0) }
        preedit.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        preedit.unmarkText()
        check("preedit changes are reported", markedChanges == ["にほん", ""])
        check("preedit is never sent before commit", preeditSink.events.isEmpty)

        let reasonSink = RecordingSink()
        let reason = TerminalInputController(sink: reasonSink)
        reason.commitText("日本語", for: event(keyCode: 0x24, characters: "\r"))
        check("commit on a non-text key is literal text", reasonSink.events.last == .text("日本語"))

        let invalidSink = RecordingSink()
        let invalid = TerminalInputController(sink: invalidSink)
        invalid.insertText(42, replacementRange: NSRange(location: 0, length: 0))
        check("non-text insert is ignored", invalidSink.events.isEmpty)
        invalid.insertText(NSAttributedString(string: "attributed"), replacementRange: NSRange(location: 0, length: 0))
        check("attributed insert is accepted", invalidSink.events.last == .text("attributed"))

        let commandSink = RecordingSink()
        let command = TerminalInputController(sink: commandSink)
        command.doCommand(by: NSSelectorFromString("insertNewline:"))
        check("command selector maps to return", commandSink.events.last == .key(TerminalKeyEvent(action: .press, key: 58)))
        command.doCommand(by: NSSelectorFromString("insertBacktab:"))
        if case .key(let key)? = commandSink.events.last {
            check("backtab selector carries shift", key.key == 64 && key.mods.contains(.shift))
        } else {
            check("backtab selector carries shift", false)
        }

        let flagSink = RecordingSink()
        let flagController = TerminalInputController(sink: flagSink)
        flagController.handleFlagsChanged(event(keyCode: 0x3C, flags: [.shift], type: .flagsChanged))
        if case .key(let key)? = flagSink.events.last {
            check("right shift press is reported", key.action == .press && key.mods.contains([.shift, .shiftRight]))
        } else {
            check("right shift press is reported", false)
        }
        flagController.handleFlagsChanged(event(keyCode: 0x3C, flags: [], type: .flagsChanged))
        if case .key(let key)? = flagSink.events.last {
            check("right shift release is reported", key.action == .release && !key.mods.contains(.shift))
        } else {
            check("right shift release is reported", false)
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let view = TerminalInputView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        window.contentView = view
        window.makeFirstResponder(view)
        let interpretSink = RecordingSink()
        view.input.sink = interpretSink
        view.keyDown(with: event(keyCode: 0x00, characters: "a", windowNumber: window.windowNumber))
        check("interpret path emits typed text", interpretSink.events.last == .key(TerminalKeyEvent(action: .press, key: 20, unshifted: 97, text: "a")))

        view.input.caretRectProvider = { NSRect(x: 10, y: 20, width: 2, height: 16) }
        view.input.setMarkedText("日", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        var actual = NSRange(location: 0, length: 0)
        let candidate = view.input.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: &actual)
        check("candidate rect keeps caret size", candidate.width == 2 && candidate.height == 16)
        check("candidate rect echoes the range", actual == NSRange(location: 0, length: 1))
        check("marked attributes include underline", view.input.validAttributesForMarkedText().contains(.underlineStyle))
        check("character index is stable", view.input.characterIndex(for: .zero) == 0)

        let forwardingSink = RecordingSink()
        let forwarding = TerminalInputView(frame: NSRect(x: 0, y: 0, width: 10, height: 10), sink: forwardingSink)
        check("input view accepts first responder", forwarding.acceptsFirstResponder)
        forwarding.keyDown(with: event(keyCode: 0x24, characters: "\r"))
        check("input view forwards key events", forwardingSink.events.last == .key(TerminalKeyEvent(action: .press, key: 58)))

        let terminal = TerminalView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        let hostedSink = RecordingSink()
        let host = TerminalInputView(
            frame: NSRect(x: 0, y: 0, width: 200, height: 120),
            sink: hostedSink,
            contentView: terminal
        )
        window.contentView = host
        window.makeFirstResponder(host)
        check("host fills its content view", terminal.frame == host.bounds)
        check("host installs its content view", terminal.superview === host)
        host.keyDown(with: event(keyCode: 0x00, characters: "a", windowNumber: window.windowNumber))
        check(
            "host forwards keys through the real terminal view",
            hostedSink.events.last == .key(TerminalKeyEvent(action: .press, key: 20, unshifted: 97, text: "a"))
        )

        MouseChecks.run(check)

        let focusWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let focusContainer = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        focusWindow.contentView = focusContainer
        let focusView = TerminalInputView(frame: NSRect(x: 0, y: 0, width: 100, height: 120))
        var focusEvents: [Bool] = []
        focusView.onFocusChange = { focusEvents.append($0) }
        focusContainer.addSubview(focusView)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: focusWindow)
        check("focus: no spurious initial false before focus", focusEvents.isEmpty)

        _ = focusWindow.makeFirstResponder(focusView)
        check("focus: responder in non-key window emits nothing", focusEvents.isEmpty)

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: focusWindow)
        check("focus: becoming key while responder emits true", focusEvents == [true])

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: focusWindow)
        _ = focusView.becomeFirstResponder()
        check("focus: duplicate focus gains are suppressed", focusEvents == [true])

        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: focusWindow)
        check("focus: resigning key while responder emits false", focusEvents == [true, false])

        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: focusWindow)
        _ = focusView.resignFirstResponder()
        check("focus: duplicate focus losses are suppressed", focusEvents == [true, false])

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: focusWindow)
        check("focus: becoming key while not responder emits nothing", focusEvents == [true, false])

        _ = focusWindow.makeFirstResponder(focusView)
        check("focus: becoming responder in key window emits true", focusEvents == [true, false, true])

        let otherView = TerminalInputView(frame: NSRect(x: 100, y: 0, width: 100, height: 120))
        var otherEvents: [Bool] = []
        otherView.onFocusChange = { otherEvents.append($0) }
        focusContainer.addSubview(otherView)
        _ = focusWindow.makeFirstResponder(otherView)
        check("focus: switching responder emits false then true", focusEvents == [true, false, true, false] && otherEvents == [true])

        otherView.removeFromSuperview()
        check("focus: removing focused view from window emits false", otherEvents == [true, false])

        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: focusWindow)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: focusWindow)
        check("focus: removed view unregisters window observers", otherEvents == [true, false])

        let resyncView = TerminalInputView(frame: NSRect(x: 0, y: 0, width: 100, height: 120))
        var resyncEvents: [Bool] = []
        focusContainer.addSubview(resyncView)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: focusWindow)
        _ = focusWindow.makeFirstResponder(resyncView)
        resyncView.onFocusChange = { resyncEvents.append($0) }
        resyncView.resetFocusTracking(syncToCurrent: true)
        _ = resyncView.resignFirstResponder()
        check("focus: synced already-focused view emits false on resign", resyncEvents == [false])

        if failures == 0 {
            print("all input tests passed")
            exit(0)
        }
        print("\(failures) input test(s) failed")
        exit(1)
    }
}

@MainActor
private final class RecordingSink: TerminalInputSink {
    var events: [TerminalInputEvent] = []

    func send(_ event: TerminalInputEvent) {
        events.append(event)
    }
}
