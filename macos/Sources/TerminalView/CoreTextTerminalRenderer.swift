import CoreGraphics
import CoreText
import Foundation

public enum DecorationKind: String, Equatable, Sendable {
    case underline
    case strikethrough
    /// A cell the engine marks as part of a hyperlink. P9 resolves the target;
    /// drawing only needs the same underline geometry with its own kind so a
    /// theme can distinguish it from explicit underline.
    case hyperlink
}

public struct PaintedRect: Equatable, Sendable {
    public var rect: CGRect
    public var color: RGBAColor

    public init(rect: CGRect, color: RGBAColor) {
        self.rect = rect
        self.color = color
    }
}

public struct PaintedDecoration: Equatable, Sendable {
    public var rect: CGRect
    public var color: RGBAColor
    public var kind: DecorationKind

    public init(rect: CGRect, color: RGBAColor, kind: DecorationKind) {
        self.rect = rect
        self.color = color
        self.kind = kind
    }
}

/// One inline image placement after clipping. `hasPixels` tells the draw step
/// whether the cache may have decoded content; when false it draws a
/// deliberate placeholder rather than nothing.
public struct PaintedImage: Equatable, Sendable {
    public var rect: CGRect
    public var id: UInt32
    public var layer: UInt32
    public var z: Int
    public var hasPixels: Bool

    public init(rect: CGRect, id: UInt32, layer: UInt32, z: Int, hasPixels: Bool) {
        self.rect = rect
        self.id = id
        self.layer = layer
        self.z = z
        self.hasPixels = hasPixels
    }
}

/// One engine cell inside a text run: its text and the cells the engine gave
/// it.
public struct TerminalRunCell: Equatable, Sendable {
    public var text: String
    public var width: Int

    public init(text: String, width: Int) {
        self.text = text
        self.width = width
    }
}

/// A contiguous styled stretch of one row. Text is already a grapheme-cluster
/// string; `cellWidth` is where the next run resumes, not a font measurement.
/// `cells` keeps each engine cell's text and width, so the renderer places
/// every glyph where the engine put it instead of re-deriving widths.
public struct TerminalTextRun: Equatable, Sendable {
    public var row: Int
    public var column: Int
    public var text: String
    public var attributes: CellAttributes
    public var foreground: RGBAColor
    public var font: FontRole
    public var cellWidth: Int
    public var origin: CGPoint
    public var baseline: CGFloat
    public var cells: [TerminalRunCell]

    public init(
        row: Int,
        column: Int,
        text: String,
        attributes: CellAttributes,
        foreground: RGBAColor,
        font: FontRole,
        cellWidth: Int,
        origin: CGPoint,
        baseline: CGFloat,
        cells: [TerminalRunCell]
    ) {
        self.row = row
        self.column = column
        self.text = text
        self.attributes = attributes
        self.foreground = foreground
        self.font = font
        self.cellWidth = cellWidth
        self.origin = origin
        self.baseline = baseline
        self.cells = cells
    }
}

public struct TerminalCursorPlan: Equatable, Sendable {
    public enum Placement: String, Codable, Equatable, Sendable {
        /// Filled behind the glyph so a block cursor can invert its text.
        case behindText = "behind-text"
        /// Drawn after the glyph so a bar, underline or outline stays sharp.
        case aboveText = "above-text"
    }

    public var row: Int
    public var column: Int
    public var shape: CursorShape
    public var rect: CGRect
    public var color: RGBAColor
    public var textColor: RGBAColor
    public var placement: Placement
    public var stroked: Bool
    public var widthCells: CGFloat
    public var heightCells: CGFloat

    public init(
        row: Int,
        column: Int,
        shape: CursorShape,
        rect: CGRect,
        color: RGBAColor,
        textColor: RGBAColor,
        placement: Placement,
        stroked: Bool,
        widthCells: CGFloat,
        heightCells: CGFloat
    ) {
        self.row = row
        self.column = column
        self.shape = shape
        self.rect = rect
        self.color = color
        self.textColor = textColor
        self.placement = placement
        self.stroked = stroked
        self.widthCells = widthCells
        self.heightCells = heightCells
    }
}

/// Everything the renderer will draw. Tests compare this plan, so style
/// mapping, wide-cell skipping, scrollback resolution and cursor geometry are
/// verified without depending on a display or a font rasterizer.
public struct TerminalRenderPlan: Equatable, Sendable {
    public var bounds: CGRect
    public var metrics: TerminalMetrics
    public var background: RGBAColor
    public var resolved: ResolvedFrame
    public var backgrounds: [PaintedRect]
    public var decorations: [PaintedDecoration]
    public var images: [PaintedImage]
    public var runs: [TerminalTextRun]
    public var cursor: TerminalCursorPlan?

    public init(
        bounds: CGRect,
        metrics: TerminalMetrics,
        background: RGBAColor,
        resolved: ResolvedFrame,
        backgrounds: [PaintedRect],
        decorations: [PaintedDecoration],
        images: [PaintedImage] = [],
        runs: [TerminalTextRun],
        cursor: TerminalCursorPlan?
    ) {
        self.bounds = bounds
        self.metrics = metrics
        self.background = background
        self.resolved = resolved
        self.backgrounds = backgrounds
        self.decorations = decorations
        self.images = images
        self.runs = runs
        self.cursor = cursor
    }

    public var textRows: [String] { resolved.textRows }
}

/// The one cursor geometry rule. The renderer and the Settings cursor preview
/// both call it, so the preview draws the shape, size and position the grid
/// draws instead of approximating them.
public enum TerminalCursorGeometry {
    /// The cursor's rectangle inside one cell. A block fills the whole square
    /// cell; a bar and an underline take the shared fractional thickness; a
    /// hollow block insets so its outline stays inside the cell.
    public static func rect(
        for shape: CursorShape,
        cell: CGRect,
        metrics: TerminalMetrics
    ) -> CGRect {
        switch shape {
        case .block:
            return cell
        case .bar:
            let width = max(1, metrics.cellWidth * 0.14)
            return CGRect(x: cell.minX, y: cell.minY, width: width, height: cell.height)
        case .underline:
            let height = max(1, metrics.cellHeight * 0.1)
            return CGRect(x: cell.minX, y: cell.minY, width: cell.width, height: height)
        case .hollowBlock:
            let insetX = max(1, metrics.cellWidth * 0.08)
            let insetY = max(1, metrics.cellHeight * 0.08)
            return cell.insetBy(dx: insetX, dy: insetY)
        }
    }

    /// A hollow block draws as an outline; every other shape is filled.
    public static func isStroked(_ shape: CursorShape) -> Bool {
        shape == .hollowBlock
    }

    /// A block fills behind its glyph so the glyph inverts; every other shape
    /// draws above the text and stays sharp.
    public static func placement(for shape: CursorShape) -> TerminalCursorPlan.Placement {
        shape == .block ? .behindText : .aboveText
    }
}

/// The CoreText reference renderer. It is deliberately simple: one measured
/// cell, styled runs whose glyphs are placed on the cell grid, box drawing as
/// geometry, manual decoration rectangles and a cursor plan. P8.3 must match this output, so behaviour changes here need
/// fixture updates.
@MainActor
public final class CoreTextTerminalRenderer {
    public private(set) var font: TerminalFont
    public var palette: TerminalPalette
    /// `terminal.cursor.color = "accent"`: fill the cursor with the accent
    /// instead of the foreground colour.
    public var cursorUsesAccentColor = false
    /// `terminal.colors.minimumContrast`: lift a cell foreground that falls
    /// under `Tone.minimumTextContrast` against its own background.
    public var minimumContrastEnabled = false
    /// `terminal.colors.displayP3`: interpret palette and program components
    /// in Display P3. Every CGColor the renderer makes and the view's paper
    /// use the same space, so a wide-gamut display shows the wider gamut.
    public var displayP3Enabled = false

    /// The colour space every drawn colour is tagged in.
    public var colorSpace: CGColorSpace {
        if displayP3Enabled,
           let p3 = CGColorSpace(name: CGColorSpace.displayP3) {
            return p3
        }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    public func cgColor(_ color: RGBAColor) -> CGColor {
        color.cgColor(in: colorSpace)
    }
    /// Plans built since the renderer was created. One frame draws one plan;
    /// the counter lets a test prove the frame is not planned twice.
    public private(set) var planBuilds = 0
    public private(set) var metrics: TerminalMetrics
    /// Backing pixels per point. Cell edges round to this grid, so a window
    /// moved to another display must report its new scale.
    public private(set) var displayScale: CGFloat
    let glyphCoverage = TerminalGlyphCoverageCache()

    public init(
        font: TerminalFont = TerminalFont(),
        palette: TerminalPalette = .reference,
        displayScale: CGFloat = 2
    ) {
        self.font = font
        self.palette = palette
        self.displayScale = max(1, displayScale)
        self.metrics = TerminalMetrics(font: font, displayScale: self.displayScale)
    }

    /// Replace the measured face and cell geometry. The caller invalidates the
    /// view after this, because every cached row depends on the old metrics.
    public func setFont(_ font: TerminalFont) {
        self.font = font
        self.metrics = TerminalMetrics(font: font, displayScale: displayScale)
    }

    /// Re-measure for a new backing scale. Returns true when the cell grid
    /// changed, so the caller can invalidate and report a new pane size.
    @discardableResult
    public func setDisplayScale(_ scale: CGFloat) -> Bool {
        let scale = max(1, scale)
        guard scale != displayScale else { return false }
        displayScale = scale
        metrics = TerminalMetrics(font: font, displayScale: scale)
        return true
    }

    public func plan(
        _ frame: TerminalFrame,
        in bounds: CGRect,
        showCursor: Bool = true
    ) -> TerminalRenderPlan {
        planBuilds += 1
        let resolved = frame.resolve()
        let background = palette.resolve(
            frame.defaultBackground,
            frameForeground: frame.defaultForeground,
            frameBackground: frame.defaultBackground
        )

        var plan = TerminalRenderPlan(
            bounds: bounds,
            metrics: metrics,
            background: background,
            resolved: resolved,
            backgrounds: [],
            decorations: [],
            images: [],
            runs: [],
            cursor: nil
        )

        let cursorPlan = showCursor
            ? makeCursorPlan(frame: frame, resolved: resolved, bounds: bounds)
            : nil
        plan.cursor = cursorPlan

        for (rowIndex, row) in resolved.rows.enumerated() {
            appendRow(
                row,
                rowIndex: rowIndex,
                frame: frame,
                background: background,
                cursor: cursorPlan,
                plan: &plan
            )
        }

        for image in frame.images {
            if let painted = makeImagePlan(image, frame: frame, bounds: bounds) {
                plan.images.append(painted)
            }
        }
        return plan
    }

    public func draw(
        _ frame: TerminalFrame,
        in context: CGContext,
        bounds: CGRect,
        showCursor: Bool = true,
        imageCache: TerminalImageCache? = nil
    ) {
        draw(
            plan(frame, in: bounds, showCursor: showCursor),
            in: context,
            imageCache: imageCache
        )
    }

    /// Draw a plan the caller already built. Selection bands sit behind the
    /// glyphs so the text keeps its own colour; the find highlight is drawn
    /// later by the view, above the text.
    public func draw(
        _ plan: TerminalRenderPlan,
        in context: CGContext,
        imageCache: TerminalImageCache? = nil,
        selections: [PaintedRect] = []
    ) {
        context.saveGState()
        defer { context.restoreGState() }

        context.setFillColor(cgColor(plan.background))
        context.fill(plan.bounds)

        for painted in plan.backgrounds {
            context.setFillColor(cgColor(painted.color))
            context.fill(painted.rect)
        }

        for painted in selections {
            context.setFillColor(cgColor(painted.color))
            context.fill(painted.rect)
        }

        for image in plan.images {
            if let cached = imageCache?.image(for: image.id) {
                draw(cached, in: image.rect, context: context)
            } else {
                drawImagePlaceholder(in: image.rect, context: context)
            }
        }

        if let cursor = plan.cursor, cursor.placement == .behindText {
            context.setFillColor(cgColor(cursor.color))
            context.fill(cursor.rect)
        }

        for decoration in plan.decorations {
            context.setFillColor(cgColor(decoration.color))
            context.fill(decoration.rect)
        }

        for run in plan.runs {
            draw(run, in: context)
        }

        if let cursor = plan.cursor, cursor.placement == .aboveText {
            if cursor.stroked {
                context.setStrokeColor(cgColor(cursor.color))
                context.setLineWidth(max(1, metrics.cellHeight * 0.08))
                context.stroke(cursor.rect)
            } else {
                context.setFillColor(cgColor(cursor.color))
                context.fill(cursor.rect)
            }
        }
    }

    private func appendRow(
        _ row: TerminalRow,
        rowIndex: Int,
        frame: TerminalFrame,
        background: RGBAColor,
        cursor: TerminalCursorPlan?,
        plan: inout TerminalRenderPlan
    ) {
        guard rowIndex < frame.rows else { return }
        var column = 0
        var active: TerminalTextRun?

        func flush() {
            if let run = active {
                plan.runs.append(run)
                active = nil
            }
        }

        let baseline = metrics.baselineY(rowIndex, in: plan.bounds)
        while column < frame.columns, column < row.cells.count {
            let cell = row.cells[column]
            if cell.isContinuation {
                column += 1
                continue
            }

            let width = max(1, Int(cell.width))
            let style = resolvedStyle(cell: cell, frame: frame)
            let cellRect = metrics.cellRect(
                column: column,
                row: rowIndex,
                width: width,
                in: plan.bounds
            )

            if style.background != background {
                plan.backgrounds.append(PaintedRect(rect: cellRect, color: style.background))
            }

            let decorationFace = font.face(style.font)
            if style.attributes.contains(.underline) {
                plan.decorations.append(
                    decoration(
                        FontDecorationMetrics.underline(of: decorationFace),
                        in: cellRect,
                        baseline: baseline,
                        color: style.foreground,
                        kind: .underline
                    )
                )
            } else if cell.isHyperlink, !style.attributes.contains(.hidden) {
                plan.decorations.append(
                    decoration(
                        FontDecorationMetrics.underline(of: decorationFace),
                        in: cellRect,
                        baseline: baseline,
                        color: style.foreground,
                        kind: .hyperlink
                    )
                )
            }
            if style.attributes.contains(.strikethrough) {
                plan.decorations.append(
                    decoration(
                        FontDecorationMetrics.strikethrough(of: decorationFace),
                        in: cellRect,
                        baseline: baseline,
                        color: style.foreground,
                        kind: .strikethrough
                    )
                )
            }

            // A blank cell needs only its background or decoration; drawing a
            // space glyph would create pointless runs and fixture noise.
            let drawable = !cell.isContinuation
                && !cell.text.isEmpty
                && cell.text != " "
                && !style.attributes.contains(.hidden)
            if drawable {
                var glyphColor = style.foreground
                if let cursor, cursor.shape == .block,
                   cursor.row == rowIndex,
                   column >= cursor.column,
                   column < cursor.column + max(1, Int(cell.width)) {
                    glyphColor = cursor.textColor
                }

                if let current = active,
                   current.foreground == glyphColor,
                   current.attributes == style.attributes,
                   current.font == style.font,
                   current.column + current.cellWidth == column {
                    active?.text += cell.text
                    active?.cellWidth += width
                    active?.cells.append(TerminalRunCell(text: cell.text, width: width))
                } else {
                    flush()
                    active = TerminalTextRun(
                        row: rowIndex,
                        column: column,
                        text: cell.text,
                        attributes: style.attributes,
                        foreground: glyphColor,
                        font: style.font,
                        cellWidth: width,
                        origin: CGPoint(x: cellRect.minX, y: cellRect.minY),
                        baseline: metrics.baselineY(rowIndex, in: plan.bounds),
                        cells: [TerminalRunCell(text: cell.text, width: width)]
                    )
                }
            } else {
                flush()
            }
            column += width
        }
        flush()
    }

    private struct ResolvedStyle {
        var foreground: RGBAColor
        var background: RGBAColor
        var attributes: CellAttributes
        var font: FontRole
    }

    private func resolvedStyle(cell: TerminalCell, frame: TerminalFrame) -> ResolvedStyle {
        var foreground = palette.resolve(
            cell.foreground,
            frameForeground: frame.defaultForeground,
            frameBackground: frame.defaultBackground
        )
        var background = palette.resolve(
            cell.background,
            frameForeground: frame.defaultForeground,
            frameBackground: frame.defaultBackground
        )
        var attributes = cell.attributes
        if attributes.contains(.inverse) {
            swap(&foreground, &background)
            attributes.remove(.inverse)
        }
        if attributes.contains(.dim) {
            foreground = foreground.dimmed(0.65)
        }
        if minimumContrastEnabled {
            foreground = Tone.legibleText(foreground, against: background)
        }
        return ResolvedStyle(
            foreground: foreground,
            background: background,
            attributes: attributes,
            font: TerminalFont.role(
                bold: attributes.contains(.bold),
                italic: attributes.contains(.italic)
            )
        )
    }

    private func makeCursorPlan(
        frame: TerminalFrame,
        resolved: ResolvedFrame,
        bounds: CGRect
    ) -> TerminalCursorPlan? {
        guard let cursor = frame.cursor,
              cursor.visible,
              let row = resolved.cursorRow,
              cursor.column >= 0,
              cursor.column < frame.columns,
              row >= 0,
              row < frame.rows
        else { return nil }

        let cell = metrics.cellRect(column: cursor.column, row: row, in: bounds)
        let rect = TerminalCursorGeometry.rect(for: cursor.shape, cell: cell, metrics: metrics)
        let placement = TerminalCursorGeometry.placement(for: cursor.shape)
        let stroked = TerminalCursorGeometry.isStroked(cursor.shape)
        let widthCells = rect.width / metrics.cellWidth
        let heightCells = rect.height / metrics.cellHeight

        let cursorColor = cursor.color.map {
            palette.resolve(
                $0,
                frameForeground: frame.defaultForeground,
                frameBackground: frame.defaultBackground
            )
        } ?? (cursorUsesAccentColor ? palette.cursor : palette.foreground)

        return TerminalCursorPlan(
            row: row,
            column: cursor.column,
            shape: cursor.shape,
            rect: rect,
            color: cursorColor,
            textColor: cursorInk(on: cursorColor),
            placement: placement,
            stroked: stroked,
            widthCells: widthCells,
            heightCells: heightCells
        )
    }

    /// A block cursor inverts the glyph beneath it to whichever of the
    /// background and foreground colours reads best on the fill. With the
    /// default foreground fill that is the background colour.
    private func cursorInk(on fill: RGBAColor) -> RGBAColor {
        ThemeContrast.ratio(palette.background, fill)
            >= ThemeContrast.ratio(palette.foreground, fill)
            ? palette.background
            : palette.foreground
    }

    /// Clip an image's cell rectangle to the visible frame. Placements outside
    /// the viewport cost nothing and cannot contribute pixels to the plan.
    private func makeImagePlan(
        _ image: TerminalImage,
        frame: TerminalFrame,
        bounds: CGRect
    ) -> PaintedImage? {
        guard image.width > 0, image.height > 0,
              image.row < frame.rows, image.row + image.height > 0,
              image.column < frame.columns, image.column + image.width > 0
        else { return nil }
        let rect = CGRect(
            x: bounds.minX + CGFloat(image.column) * metrics.cellWidth,
            y: bounds.maxY - CGFloat(image.row + image.height) * metrics.cellHeight,
            width: CGFloat(image.width) * metrics.cellWidth,
            height: CGFloat(image.height) * metrics.cellHeight
        )
        let clipped = rect.intersection(bounds)
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        return PaintedImage(
            rect: clipped,
            id: image.id,
            layer: image.layer,
            z: image.z,
            hasPixels: image.data != nil
        )
    }

    private func draw(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.interpolationQuality = .high
        // The plan is y-up; CGImage draws in its own y-down pixel space, so
        // flip inside the destination rect rather than the whole context.
        context.translateBy(x: rect.minX, y: rect.minY + rect.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
    }

    /// A decoration rectangle from the face's own line metrics. The line's
    /// top sits at the face's reported position above the baseline; one
    /// device pixel is the thinnest a line may get.
    private func decoration(
        _ line: FontDecorationMetrics.Line,
        in cell: CGRect,
        baseline: CGFloat,
        color: RGBAColor,
        kind: DecorationKind
    ) -> PaintedDecoration {
        let thickness = max(1 / metrics.scale, line.thickness)
        return PaintedDecoration(
            rect: CGRect(
                x: cell.minX,
                y: baseline + line.top - thickness,
                width: cell.width,
                height: thickness
            ),
            color: color,
            kind: kind
        )
    }

    private func drawImagePlaceholder(in rect: CGRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(cgColor(RGBAColor(gray: 0.16, alpha: 0.9)))
        context.fill(rect)
        context.setStrokeColor(cgColor(RGBAColor(gray: 0.3, alpha: 0.9)))
        context.setLineWidth(max(1, metrics.cellHeight * 0.05))
        context.stroke(rect.insetBy(dx: 1, dy: 1))
    }

    /// Draws a run one cell at a time. CoreText would lay the run out with
    /// the face's own advance, which drifts from the measured cell width and
    /// from any fallback face, so every glyph is placed at its cell's origin.
    /// Every character is drawn from the face the lookup chose, including
    /// box-drawing and block characters: their design belongs to the font.
    private func draw(_ run: TerminalTextRun, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = .identity

        let face = font.face(run.font)
        drawSnapped(run.cells, firstCell: 0, run: run, face: face, context: context)
    }

    private func drawSnapped(
        _ cells: [TerminalRunCell],
        firstCell: Int,
        run: TerminalTextRun,
        face: CTFont,
        context: CGContext
    ) {
        let text = cells.map(\.text).joined()
        let attributes: [NSAttributedString.Key: Any] = [
            kCTFontAttributeName as NSAttributedString.Key: face,
            kCTForegroundColorAttributeName as NSAttributedString.Key: cgColor(run.foreground),
        ]
        let attributed = NSMutableAttributedString(string: text, attributes: attributes)
        let line = TerminalFallbackFonts.resolvingLastResort(
            in: attributed,
            line: CTLineCreateWithAttributedString(attributed)
        )

        // The engine cell each UTF-16 offset belongs to, relative to the
        // run, and how many cells the engine gave it.
        var cellForOffset: [Int] = []
        var spanForOffset: [Int] = []
        cellForOffset.reserveCapacity(text.utf16.count)
        spanForOffset.reserveCapacity(text.utf16.count)
        var column = firstCell
        for cell in cells {
            for _ in 0..<cell.text.utf16.count {
                cellForOffset.append(column)
                spanForOffset.append(cell.width)
            }
            column += cell.width
        }
        guard !cellForOffset.isEmpty else { return }

        let cellWidth = metrics.cellWidth
        guard let glyphRuns = CTLineGetGlyphRuns(line) as? [CTRun] else { return }
        for glyphRun in glyphRuns {
            let shaped = CTRunGetGlyphCount(glyphRun)
            guard shaped > 0 else { continue }
            let range = CFRange(location: 0, length: shaped)
            var glyphs = [CGGlyph](repeating: 0, count: shaped)
            var indices = [CFIndex](repeating: 0, count: shaped)
            var advances = [CGSize](repeating: .zero, count: shaped)
            CTRunGetGlyphs(glyphRun, range, &glyphs)
            CTRunGetStringIndices(glyphRun, range, &indices)
            CTRunGetAdvances(glyphRun, range, &advances)
            let runFont = Self.font(of: glyphRun) ?? face
            context.setFillColor(cgColor(run.foreground))

            if let fills = Self.lineBoxGlyphs(
                font: runFont,
                glyphs: glyphs,
                advances: advances,
                tolerance: 0.5 / metrics.scale
            ) {
                var kept: [Int] = []
                for glyph in 0..<shaped {
                    guard fills[glyph] else {
                        kept.append(glyph)
                        continue
                    }
                    let offset = min(max(0, indices[glyph]), cellForOffset.count - 1)
                    drawLineBox(
                        glyphs[glyph],
                        font: runFont,
                        advance: advances[glyph].width,
                        cell: cellForOffset[offset],
                        span: spanForOffset[offset],
                        run: run,
                        context: context
                    )
                }
                guard !kept.isEmpty else { continue }
                glyphs = kept.map { glyphs[$0] }
                indices = kept.map { indices[$0] }
                advances = kept.map { advances[$0] }
            }
            let count = glyphs.count

            if Self.isInstalledFallback(glyphRun)
                || Self.isPrivateUseFallback(glyphRun, font: runFont, face: face, text: text) {
                drawFitted(
                    font: runFont,
                    glyphs: glyphs,
                    indices: indices,
                    advances: advances,
                    cellForOffset: cellForOffset,
                    spanForOffset: spanForOffset,
                    run: run,
                    context: context
                )
                continue
            }

            // Glyphs of one cluster (a base and its marks) keep their relative
            // advances; each cluster starts at its cell's leading edge.
            var positions = [CGPoint](repeating: .zero, count: count)
            var currentIndex = -1
            var penX: CGFloat = 0
            for glyph in 0..<count {
                let index = indices[glyph]
                if index != currentIndex {
                    currentIndex = index
                    let cell = cellForOffset[min(max(0, index), cellForOffset.count - 1)]
                    penX = run.origin.x + CGFloat(cell) * cellWidth
                }
                positions[glyph] = CGPoint(x: penX, y: run.baseline)
                penX += advances[glyph].width
            }
            // Glyph drawing paints with the context fill, not the attribute.
            drawCoverageShapedGlyphs(
                glyphs,
                positions: positions,
                font: runFont,
                color: run.foreground,
                scale: metrics.scale,
                context: context
            )
        }
    }

    /// Which glyphs of a run fill their face's whole line box: ink across the
    /// glyph's advance and from the face's descent to its ascent. A font
    /// draws a glyph that way so it joins the cells beside, above and below
    /// it, so the renderer maps that box onto the cell box instead of drawing
    /// it at a size and baseline chosen for another face or another line
    /// height. Nil when no glyph in the run does, which is every run of
    /// ordinary text. Half a device pixel absorbs rounding in the outlines.
    static func lineBoxGlyphs(
        font: CTFont,
        glyphs: [CGGlyph],
        advances: [CGSize],
        tolerance: CGFloat
    ) -> [Bool]? {
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        guard ascent + descent > 0, !glyphs.isEmpty else { return nil }
        var outlines = glyphs
        var ink = [CGRect](repeating: .zero, count: glyphs.count)
        let union = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &outlines, &ink, glyphs.count)
        guard union.maxY >= ascent - tolerance, union.minY <= tolerance - descent else { return nil }
        let fills = ink.indices.map { glyph -> Bool in
            let rect = ink[glyph]
            let advance = advances[glyph].width
            return advance > 0 && !rect.isEmpty
                && rect.minX <= tolerance && rect.maxX >= advance - tolerance
                && rect.minY <= tolerance - descent && rect.maxY >= ascent - tolerance
        }
        return fills.contains(true) ? fills : nil
    }

    /// Maps a glyph's line box, its advance by its face's descent-to-ascent
    /// height, onto the cells the engine gave it. Ink the font drew past that
    /// box to avoid seams keeps its proportion and overlaps the neighbour by
    /// the same fraction.
    private func drawLineBox(
        _ glyph: CGGlyph,
        font: CTFont,
        advance: CGFloat,
        cell: Int,
        span: Int,
        run: TerminalTextRun,
        context: CGContext
    ) {
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        context.saveGState()
        context.translateBy(x: run.origin.x + CGFloat(cell) * metrics.cellWidth, y: run.origin.y)
        context.scaleBy(
            x: CGFloat(span) * metrics.cellWidth / advance,
            y: metrics.cellHeight / (ascent + descent)
        )
        var drawn = glyph
        var position = CGPoint(x: 0, y: descent)
        CTFontDrawGlyphs(font, &drawn, &position, 1, context)
        context.restoreGState()
    }

    /// Draws a run whose face was found for coverage, not chosen for the
    /// grid. The face's line box is fitted to the cell's height, and a
    /// cluster whose advance or ink is still wider than its cells is scaled
    /// down further rather than spilling into the next cell.
    private func drawFitted(
        font: CTFont,
        glyphs: [CGGlyph],
        indices: [CFIndex],
        advances: [CGSize],
        cellForOffset: [Int],
        spanForOffset: [Int],
        run: TerminalTextRun,
        context: CGContext
    ) {
        let cellWidth = metrics.cellWidth
        func offset(_ glyph: Int) -> Int {
            min(max(0, indices[glyph]), cellForOffset.count - 1)
        }
        // The face's designer placed every glyph inside its line box. A box
        // taller than the cell is scaled to the cell's height, never up, so
        // the face's glyphs keep the sizes and positions it gave them.
        let descent = CTFontGetDescent(font)
        let faceLine = CTFontGetAscent(font) + descent
        let lineScale = faceLine > metrics.cellHeight ? metrics.cellHeight / faceLine : 1
        var start = 0
        while start < glyphs.count {
            let cell = cellForOffset[offset(start)]
            var end = start + 1
            while end < glyphs.count, cellForOffset[offset(end)] == cell { end += 1 }

            var clusterGlyphs = Array(glyphs[start..<end])
            var positions: [CGPoint] = []
            positions.reserveCapacity(clusterGlyphs.count)
            var inkRects = [CGRect](repeating: .zero, count: clusterGlyphs.count)
            CTFontGetBoundingRectsForGlyphs(
                font,
                .horizontal,
                &clusterGlyphs,
                &inkRects,
                clusterGlyphs.count
            )
            var penX: CGFloat = 0
            var inkRight: CGFloat = 0
            for (index, glyph) in (start..<end).enumerated() {
                positions.append(CGPoint(x: penX, y: 0))
                if !inkRects[index].isEmpty {
                    inkRight = max(inkRight, penX + inkRects[index].maxX)
                }
                penX += advances[glyph].width
            }
            let width = max(penX, inkRight)
            let available = CGFloat(spanForOffset[offset(start)]) * cellWidth
            let scale = min(lineScale, width > 0 ? available / width : 1)
            // The face's line box is centred in the cell the way the cell
            // centres the terminal face's own line.
            let baseline = run.origin.y
                + (metrics.cellHeight - faceLine * scale) / 2
                + descent * scale

            context.saveGState()
            context.translateBy(
                x: run.origin.x + CGFloat(cell) * cellWidth,
                y: (baseline * metrics.scale).rounded() / metrics.scale
            )
            context.scaleBy(x: scale, y: scale)
            CTFontDrawGlyphs(font, clusterGlyphs, positions, clusterGlyphs.count, context)
            context.restoreGState()
            start = end
        }
    }

    /// A private-use character has no standard shape or width, so a face
    /// CoreText's cascade picked for one can draw it at any size. Only text
    /// from a face other than the terminal's own is fitted; the terminal
    /// face was chosen for the grid.
    private static func isPrivateUseFallback(
        _ glyphRun: CTRun,
        font: CTFont,
        face: CTFont,
        text: String
    ) -> Bool {
        guard CTFontCopyPostScriptName(font) as String != CTFontCopyPostScriptName(face) as String
        else { return false }
        let range = CTRunGetStringRange(glyphRun)
        let characters = text as NSString
        guard range.location != kCFNotFound, range.location < characters.length else { return false }
        let cluster = characters.substring(
            with: characters.rangeOfComposedCharacterSequence(at: range.location)
        )
        return cluster.unicodeScalars.first?.properties.generalCategory == .privateUse
    }

    private static func isInstalledFallback(_ glyphRun: CTRun) -> Bool {
        let attributes = CTRunGetAttributes(glyphRun) as NSDictionary
        return attributes[TerminalFallbackFonts.runAttribute.rawValue] != nil
    }

    private static func font(of glyphRun: CTRun) -> CTFont? {
        let attributes = CTRunGetAttributes(glyphRun) as NSDictionary
        guard let value = attributes[kCTFontAttributeName as String] else { return nil }
        let object = value as CFTypeRef
        guard CFGetTypeID(object) == CTFontGetTypeID() else { return nil }
        return unsafeDowncast(object, to: CTFont.self)
    }
}
