import AppKit
import BrowserPane
import DaVinciKit
import TerminalView

/// Clickable chrome takes the arrow; only editable text and the terminal grid
/// take the I-beam.
@MainActor
enum PointerChecks {
    static func run(_ check: (String, Bool) -> Void) {
        quickConnectClearButtonChecks(check)
        findBarChecks(check)
        coverChecks(check)
        chromeProseChecks(check)
    }

    /// The field editor installs the I-beam over its frame. On the borderless
    /// quick-connect field it must stop at the text, so the clear button and
    /// the magnifier keep the arrow.
    private static func quickConnectClearButtonChecks(_ check: (String, Bool) -> Void) {
        let panel = QuickConnectPanel()
        defer { panel.close() }
        guard let window = panel.window, let content = window.contentView else {
            check("pointer: the quick-connect panel has a window", false)
            return
        }
        let field = panel.fieldView
        field.stringValue = "build.example"
        _ = window.makeFirstResponder(field)
        content.layoutSubtreeIfNeeded()
        field.layoutSubtreeIfNeeded()

        let clear = field.cancelButtonRect
        let text = field.textPointerRect
        check(
            "pointer: the quick-connect field is editing",
            field.currentEditor() != nil
        )
        check(
            "pointer: the quick-connect clear button sits outside the I-beam",
            !clear.isEmpty && !text.isEmpty && !text.intersects(clear)
        )
        if let editor = field.currentEditor(), let clip = editor.superview {
            let editorRect = field.convert(clip.bounds, from: clip)
            check(
                "pointer: the live field editor stops short of the clear button",
                !editorRect.intersects(clear)
            )
        } else {
            check("pointer: the quick-connect field has an editor to measure", false)
        }
        // The magnifier's rect carries padding the text rect overlaps, as on
        // a bezeled field; its glyph stays outside the I-beam.
        let cell = field.cell as? NSSearchFieldCell
        let magnifier = cell?.searchButtonRect(forBounds: field.bounds) ?? .zero
        let glyphWidth = cell?.searchButtonCell?.image?.size.width ?? 0
        check(
            "pointer: the quick-connect magnifier glyph sits outside the I-beam",
            !magnifier.isEmpty && magnifier.midX + glyphWidth / 2 <= text.minX
        )
    }

    /// The find bar is a subview of the terminal it searches; the terminal's
    /// I-beam leaves it out, and comes back whole once the bar closes.
    private static func findBarChecks(_ check: (String, Bool) -> Void) {
        let window = makeWindow()
        defer { window.orderOut(nil) }
        guard let content = window.contentView else { return }
        let terminal = TerminalView(frame: content.bounds)
        content.addSubview(terminal)
        let find = FindBarController(host: terminal, source: nil)
        find.show()
        terminal.layoutSubtreeIfNeeded()
        settle()

        let bar = find.barView.frame
        let regions = terminal.installedCursorRegions()
        check("pointer: the find bar has a frame", !bar.isEmpty)
        check(
            "pointer: the terminal's I-beam leaves the find bar out",
            !regions.isEmpty
                && regions.allSatisfy { !$0.rect.intersects(bar.insetBy(dx: 0.5, dy: 0.5)) }
        )
        check(
            "pointer: the terminal keeps its I-beam beside the find bar",
            regions.contains { $0.cursor == .iBeam && $0.rect.contains(NSPoint(x: 1, y: 1)) }
        )

        find.hide()
        // The departure plays on a snapshot that removes itself.
        settle()
        check(
            "pointer: the terminal gets its whole I-beam back once find closes",
            terminal.installedCursorRegions() == terminal.cursorRegions()
        )
    }

    /// Every chrome cover over a terminal cuts the same hole out of the
    /// terminal's I-beam, and the whole grid comes back when it goes.
    private static func coverChecks(_ check: (String, Bool) -> Void) {
        let window = makeWindow()
        defer { window.orderOut(nil) }
        guard let content = window.contentView else { return }
        let terminal = TerminalView(frame: content.bounds)
        content.addSubview(terminal)

        let toast = UndoToastView()
        let item = ClosedItem(
            id: UUID(),
            scope: .pane,
            title: "build",
            sequence: 1,
            closedAt: 0
        )
        toast.apply(UndoToast(item: item, at: 0))
        toast.frame = NSRect(x: 120, y: 100, width: 300, height: UndoToastView.height)
        content.addSubview(toast)
        let toastFrame = toast.convert(toast.bounds, to: terminal)
        let withToast = terminal.installedCursorRegions()
        check(
            "pointer: the terminal's I-beam leaves the undo toast out",
            !withToast.isEmpty
                && withToast.allSatisfy {
                    !$0.rect.intersects(toastFrame.insetBy(dx: 0.5, dy: 0.5))
                }
        )
        check(
            "pointer: the terminal keeps its I-beam beside the undo toast",
            withToast.contains { $0.cursor == .iBeam && $0.rect.contains(NSPoint(x: 1, y: 1)) }
        )
        toast.removeFromSuperview()
        check(
            "pointer: the terminal gets its whole I-beam back once the undo toast goes",
            terminal.installedCursorRegions() == terminal.cursorRegions()
        )

        let failure = PaneFailureOverlay()
        failure.apply(.exited(.exited(code: 1)))
        content.addSubview(failure)
        content.layoutSubtreeIfNeeded()
        let banner = failure.convert(failure.bounds, to: terminal)
        let withBanner = terminal.installedCursorRegions()
        check(
            "pointer: the terminal's I-beam leaves the failure banner out",
            !banner.isEmpty
                && withBanner.allSatisfy {
                    !$0.rect.intersects(banner.insetBy(dx: 0.5, dy: 0.5))
                }
        )
        check(
            "pointer: the terminal keeps its I-beam above the failure banner",
            withBanner.contains {
                $0.cursor == .iBeam && $0.rect.contains(NSPoint(x: 1, y: content.bounds.maxY - 1))
            }
        )
        failure.removeFromSuperview()
        check(
            "pointer: the terminal gets its whole I-beam back once the banner goes",
            terminal.installedCursorRegions() == terminal.cursorRegions()
        )
    }

    /// Selectable prose shows the I-beam. Chrome prose is not selectable, so
    /// only a field the user can edit takes the text pointer.
    private static func chromeProseChecks(_ check: (String, Bool) -> Void) {
        let about = AboutWindowController(clientVersion: "0.0.1")
        defer { about.close() }
        if let content = about.window?.contentView {
            let fields = textFields(in: content)
            check("pointer: the About window has prose fields", !fields.isEmpty)
            check(
                "pointer: no About prose is selectable or editable",
                fields.allSatisfy { !$0.isSelectable && !$0.isEditable }
            )
        } else {
            check("pointer: the About window has a content view", false)
        }

        let browser = BrowserPaneView()
        check(
            "pointer: the browser's limitation prose is not selectable",
            !browser.limitsLabel.isSelectable && !browser.limitsLabel.isEditable
        )
    }

    private static func textFields(in view: NSView) -> [NSTextField] {
        var fields: [NSTextField] = []
        if let field = view as? NSTextField {
            fields.append(field)
        }
        for subview in view.subviews {
            fields.append(contentsOf: textFields(in: subview))
        }
        return fields
    }

    /// Let the overlay transitions finish.
    private static func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    }

    private static func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }
}
