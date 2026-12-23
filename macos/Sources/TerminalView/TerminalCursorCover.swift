import AppKit

/// A view that floats over terminals, such as a window toast, and sets its own
/// pointer. AppKit does not clip a view's cursor rectangles to the views drawn
/// above it, and a terminal re-adds its I-beam rectangle whenever its hover
/// state changes, so without this the I-beam would win over the cover.
/// Terminals leave every cover's frame out of their own cursor rectangles.
@MainActor
public protocol TerminalCursorCover: NSView {}

/// A chrome overlay with no editable text that floats over terminals, such as
/// a failure banner or the undo toast. It takes the arrow over its whole
/// frame, and tells the terminals underneath to rebuild their cursor rects
/// whenever it appears, moves, resizes or goes, so no overlay has to remember.
///
/// All access is main-actor isolated; `Sendable` lets a cover that plays its
/// own animation pass itself through AppKit's completion closure.
@MainActor
open class TerminalCursorCoverView: NSView, TerminalCursorCover, @unchecked Sendable {
    /// The rectangles this cover installs, in its own coordinates. AppKit has
    /// no public way to read a window's cursor rectangles, so a check reads
    /// this record instead of moving the real pointer.
    public private(set) var installedCursorRects: [TerminalCursorRegion] = []

    open override func resetCursorRects() {
        super.resetCursorRects()
        installedCursorRects = [TerminalCursorRegion(rect: bounds, cursor: .arrow)]
        addCursorRect(bounds, cursor: .arrow)
    }

    open override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window, newWindow !== window {
            TerminalCursorCovers.invalidate(in: window)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        invalidateTerminals()
    }

    open override func viewDidHide() {
        super.viewDidHide()
        invalidateTerminals()
    }

    open override func viewDidUnhide() {
        super.viewDidUnhide()
        invalidateTerminals()
    }

    open override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        invalidateTerminals()
    }

    open override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        invalidateTerminals()
    }

    private func invalidateTerminals() {
        guard let window else { return }
        TerminalCursorCovers.invalidate(in: window)
    }
}

@MainActor
public enum TerminalCursorCovers {
    /// Ask every terminal in `window` to rebuild its cursor rectangles, after
    /// a cover appeared, moved, resized or went away.
    public static func invalidate(in window: NSWindow) {
        guard let root = window.contentView else { return }
        var pending: [NSView] = [root]
        while let view = pending.popLast() {
            if view is TerminalView {
                window.invalidateCursorRects(for: view)
                continue
            }
            pending.append(contentsOf: view.subviews)
        }
    }

    /// The visible covers' frames in `view`'s coordinates.
    static func frames(over view: NSView) -> [CGRect] {
        guard let root = view.window?.contentView else { return [] }
        var frames: [CGRect] = []
        var pending: [NSView] = [root]
        while let candidate = pending.popLast() {
            if candidate === view || candidate.isHiddenOrHasHiddenAncestor { continue }
            if candidate is TerminalCursorCover {
                frames.append(candidate.convert(candidate.bounds, to: view))
                continue
            }
            pending.append(contentsOf: candidate.subviews)
        }
        return frames
    }

    /// `rect` minus every rectangle in `holes`, as non-overlapping pieces.
    static func subtract(_ holes: [CGRect], from rect: CGRect) -> [CGRect] {
        var pieces = [rect]
        for hole in holes where !hole.isEmpty {
            pieces = pieces.flatMap { piece -> [CGRect] in
                let cut = piece.intersection(hole)
                guard !cut.isNull, !cut.isEmpty else { return [piece] }
                return [
                    CGRect(x: piece.minX, y: piece.minY, width: piece.width, height: cut.minY - piece.minY),
                    CGRect(x: piece.minX, y: cut.maxY, width: piece.width, height: piece.maxY - cut.maxY),
                    CGRect(x: piece.minX, y: cut.minY, width: cut.minX - piece.minX, height: cut.height),
                    CGRect(x: cut.maxX, y: cut.minY, width: piece.maxX - cut.maxX, height: cut.height),
                ].filter { $0.width > 0 && $0.height > 0 }
            }
        }
        return pieces
    }
}
