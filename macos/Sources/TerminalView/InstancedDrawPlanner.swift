import CoreGraphics
import CoreText
import Foundation

/// The subset of the font stack the draw planner needs. `FontCatalog` already
/// provides exactly this, and a test can substitute a spy to observe shaping.
public protocol GlyphShapingProviding: AnyObject {
    func face(_ style: FontStyle) -> ResolvedFace
    func shape(_ text: String, style: FontStyle) -> ShapedText
}

extension FontCatalog: GlyphShapingProviding {}

/// Per-frame work counts. Tests use them to prove a row is reused rather than
/// rebuilt and that an ASCII row never enters the shaper.
public struct DrawStats: Equatable, Sendable {
    public var rebuiltRows = 0
    public var reusedRows = 0
    public var fastPathRuns = 0
    public var shapedRuns = 0
    public var glyphInstances = 0
    public var instanceCount = 0
}

/// Turns a `TerminalRenderPlan` into instanced quads. The reference plan owns
/// style, wide-cell, scrollback and cursor semantics; this planner only turns
/// its rows into rectangles and glyph quads.
///
/// Row instances are cached by `DrawRowKey`. A row is rebuilt only when its
/// cells, the cursor on that row, or a selection or image intersecting it
/// change, so typing on one line does not touch the other rows.
///
/// Quads use a top-left, y-down point space. `TerminalMetrics` is y-up, so the
/// planner flips once here and the shader can map directly to clip space.
@MainActor
public final class InstancedDrawPlanner {
    public let reference: CoreTextTerminalRenderer
    public let catalog: any GlyphShapingProviding
    public let atlas: GlyphAtlas
    public let pixelScale: CGFloat

    /// Selection bands supplied by the app. Rectangles are in the reference
    /// plan's y-up space.
    public var selections: [DrawSelection] = []
    /// Explicit image quads with a texture already resolved.
    public var images: [DrawImage] = []
    /// Colour for an image placement with no resolved texture. The reference
    /// draws a placeholder rather than nothing.
    public var imagePlaceholderColor = RGBAColor(gray: 0.16, alpha: 0.9)

    public private(set) var stats = DrawStats()
    public private(set) var cursorRowKey: DrawRowKey?

    private struct RowSignature: Equatable {
        var row: TerminalRow
        var cursor: TerminalCursorPlan?
        var selections: [DrawSelection]
        var images: [RowImage]
    }

    private struct RowImage: Equatable {
        var rect: CGRect
        var color: RGBAColor
        var page: Int32
        var texture: SIMD4<Float>
        var textured: Bool
    }

    private var cache: [DrawRowKey: [DrawInstance]] = [:]
    private var signatures: [DrawRowKey: RowSignature] = [:]
    private var layoutBounds: CGRect?

    public init(
        reference: CoreTextTerminalRenderer,
        catalog: any GlyphShapingProviding,
        atlas: GlyphAtlas,
        pixelScale: CGFloat = 1
    ) {
        self.reference = reference
        self.catalog = catalog
        self.atlas = atlas
        self.pixelScale = max(0.5, pixelScale)
    }

    /// Discard every cached row after a font, scale, theme or atlas change.
    public func invalidate() {
        cache.removeAll(keepingCapacity: true)
        signatures.removeAll(keepingCapacity: true)
        layoutBounds = nil
    }

    public func build(_ frame: TerminalFrame, in bounds: CGRect) -> DrawList {
        let plan = reference.plan(frame, in: bounds)
        let metrics = plan.metrics
        let rows = plan.resolved.rows

        if layoutBounds != bounds {
            invalidate()
            layoutBounds = bounds
        }
        stats = DrawStats()
        cursorRowKey = nil

        var byRow = RowPlan(rows: rows.count)
        for background in plan.backgrounds {
            guard let row = rowIndex(for: background.rect, metrics: metrics, bounds: bounds, rows: rows.count)
            else { continue }
            byRow.backgrounds[row].append(background)
        }
        for decoration in plan.decorations {
            guard let row = rowIndex(for: decoration.rect, metrics: metrics, bounds: bounds, rows: rows.count)
            else { continue }
            byRow.decorations[row].append(decoration)
        }
        for run in plan.runs where run.row >= 0 && run.row < rows.count {
            byRow.runs[run.row].append(run)
        }

        var instances: [DrawInstance] = []
        var keys: [DrawRowKey] = []
        var seen = Set<DrawRowKey>()
        let suppliedImageIDs = Set(images.compactMap(\.id))

        for rowIndex in rows.indices where rowIndex < frame.rows {
            let row = rows[rowIndex]
            let key = rowKey(frame: frame, plan: plan, row: rowIndex)
            keys.append(key)
            seen.insert(key)

            let cursor = plan.cursor.flatMap { $0.row == rowIndex ? $0 : nil }
            if cursor != nil {
                cursorRowKey = key
            }
            let band = rowBand(rowIndex, metrics: metrics, bounds: bounds)
            let rowSelections = selections.filter { !$0.rect.intersection(band).isNull }
            let rowImages = imagesInRow(
                band: band,
                plan: plan,
                suppliedImageIDs: suppliedImageIDs
            )
            let signature = RowSignature(
                row: row,
                cursor: cursor,
                selections: rowSelections,
                images: rowImages
            )
            if signatures[key] == signature, let cached = cache[key] {
                instances.append(contentsOf: cached)
                stats.reusedRows += 1
                continue
            }

            let quads = buildRow(
                rowIndex: rowIndex,
                plan: plan,
                byRow: byRow,
                cursor: cursor,
                selections: rowSelections,
                images: rowImages
            )
            cache[key] = quads
            signatures[key] = signature
            instances.append(contentsOf: quads)
            stats.rebuiltRows += 1
        }

        cache = cache.filter { seen.contains($0.key) }
        signatures = signatures.filter { seen.contains($0.key) }

        stats.instanceCount = instances.count + 1
        let background = solid(.background, bounds, reference.palette.background, in: bounds)
        return DrawList(
            bounds: bounds,
            background: background,
            instances: instances,
            rows: keys
        )
    }

    // MARK: - Row building

    private func buildRow(
        rowIndex: Int,
        plan: TerminalRenderPlan,
        byRow: RowPlan,
        cursor: TerminalCursorPlan?,
        selections: [DrawSelection],
        images: [RowImage]
    ) -> [DrawInstance] {
        var out: [DrawInstance] = []
        let bounds = plan.bounds

        for background in byRow.backgrounds[rowIndex] {
            out.append(solid(.background, background.rect, background.color, in: bounds))
        }

        for selection in selections {
            let band = rowBand(rowIndex, metrics: plan.metrics, bounds: bounds)
            let clipped = selection.rect.intersection(band)
            guard !clipped.isNull, !clipped.isEmpty else { continue }
            out.append(solid(.selection, clipped, selection.color, in: bounds))
        }

        for image in images {
            let band = rowBand(rowIndex, metrics: plan.metrics, bounds: bounds)
            let clipped = image.rect.intersection(band)
            guard !clipped.isNull, !clipped.isEmpty else { continue }
            let full = image.rect
            let u0 = image.texture.x
                + Float((clipped.minX - full.minX) / full.width) * image.texture.z
            let v0 = image.texture.y
                + Float((clipped.minY - full.minY) / full.height) * image.texture.w
            let u1 = u0 + Float(clipped.width / full.width) * image.texture.z
            let v1 = v0 + Float(clipped.height / full.height) * image.texture.w
            out.append(
                quad(
                    kind: .image,
                    rect: clipped,
                    in: bounds,
                    color: image.color.drawColor,
                    texture: image.textured
                        ? SIMD4<Float>(u0, v0, u1 - u0, v1 - v0)
                        : .zero,
                    page: image.page,
                    flags: image.textured ? DrawInstance.textured : 0
                )
            )
        }

        if let cursor, cursor.placement == .behindText {
            out.append(solid(.cursor, cursor.rect, cursor.color, in: bounds))
        }

        for decoration in byRow.decorations[rowIndex] {
            out.append(solid(.decoration, decoration.rect, decoration.color, in: bounds))
        }

        let cursorColumn = cursor?.row == rowIndex ? cursor?.column : nil
        for run in byRow.runs[rowIndex] {
            out.append(contentsOf: glyphInstances(
                for: run,
                row: plan.resolved.rows[rowIndex],
                cursorColumn: cursorColumn,
                bounds: bounds
            ))
        }

        if let cursor, cursor.placement == .aboveText {
            if cursor.stroked {
                out.append(contentsOf: strokedCursor(cursor.rect, color: cursor.color, in: bounds))
            } else {
                out.append(solid(.cursor, cursor.rect, cursor.color, in: bounds))
            }
        }

        return out
    }

    private func rowIndex(
        for rect: CGRect,
        metrics: TerminalMetrics,
        bounds: CGRect,
        rows: Int
    ) -> Int? {
        guard metrics.cellHeight > 0 else { return nil }
        let index = Int(((bounds.maxY - rect.maxY) / metrics.cellHeight).rounded())
        guard index >= 0 && index < rows else { return nil }
        return index
    }

    private func rowKey(frame: TerminalFrame, plan: TerminalRenderPlan, row: Int) -> DrawRowKey {
        let source: Int
        switch frame.screen {
        case .alternate:
            source = row
        case .primary:
            source = plan.resolved.firstSourceRow + row
        }
        return DrawRowKey(screen: frame.screen, sourceRow: source)
    }

    private func rowBand(_ row: Int, metrics: TerminalMetrics, bounds: CGRect) -> CGRect {
        metrics.cellRect(
            column: 0,
            row: row,
            width: max(1, Int((bounds.width / max(1, metrics.cellWidth)).rounded())),
            in: bounds
        )
    }

    private func imagesInRow(
        band: CGRect,
        plan: TerminalRenderPlan,
        suppliedImageIDs: Set<UInt32>
    ) -> [RowImage] {
        var out: [RowImage] = []
        for image in images where !image.rect.intersection(band).isNull {
            out.append(
                RowImage(
                    rect: image.rect,
                    color: image.color,
                    page: image.page,
                    texture: image.texture,
                    textured: true
                )
            )
        }
        for painted in plan.images
        where !painted.rect.intersection(band).isNull && !suppliedImageIDs.contains(painted.id) {
            out.append(
                RowImage(
                    rect: painted.rect,
                    color: imagePlaceholderColor,
                    page: 0,
                    texture: .zero,
                    textured: false
                )
            )
        }
        return out
    }

    // MARK: - Glyphs

    private func glyphInstances(
        for run: TerminalTextRun,
        row: TerminalRow,
        cursorColumn: Int?,
        bounds: CGRect
    ) -> [DrawInstance] {
        let style = FontStyle.style(
            bold: run.attributes.contains(.bold),
            italic: run.attributes.contains(.italic)
        )
        let color = run.foreground.drawColor

        if isASCII(run.text) {
            stats.fastPathRuns += 1
            let face = catalog.face(style)
            return asciiInstances(
                run: run,
                face: face,
                style: style,
                color: color,
                bounds: bounds
            )
        }

        stats.shapedRuns += 1
        var out: [DrawInstance] = []
        let segments = split(run: run, row: row, at: cursorColumn)
        for segment in segments {
            let shaped = catalog.shape(segment.text, style: style)
            for shapedRun in shaped.runs {
                for glyph in shapedRun.glyphs where glyph.glyph != 0 {
                    let pen = CGPoint(
                        x: segment.origin.x + glyph.position.x,
                        y: segment.origin.y + glyph.position.y
                    )
                    if let quad = glyphQuad(
                        postScriptName: shapedRun.postScriptName,
                        glyph: glyph.glyph,
                        style: style,
                        pen: pen,
                        color: color,
                        bounds: bounds
                    ) {
                        out.append(quad)
                    }
                }
            }
        }
        return out
    }

    private struct GlyphSegment {
        var text: String
        var origin: CGPoint
    }

    /// Split a shaped run into three pieces at the cursor cell: before it, the
    /// cursor cell, and after it. Shaping each piece separately makes a font's
    /// ligature end at the cursor instead of swallowing the cell. ASCII runs
    /// already take the per-glyph fast path, so they never ligate and need no
    /// split.
    private func split(
        run: TerminalTextRun,
        row: TerminalRow,
        at cursorColumn: Int?
    ) -> [GlyphSegment] {
        let baselineOrigin = CGPoint(x: run.origin.x, y: run.baseline)
        let whole = GlyphSegment(text: run.text, origin: baselineOrigin)
        guard let cursorColumn,
              cursorColumn >= run.column,
              cursorColumn < run.column + run.cellWidth
        else { return [whole] }

        var clusters: [(text: String, column: Int)] = []
        var column = run.column
        var index = 0
        let clustersInRun = Array(run.text)
        while column < run.column + run.cellWidth && index < clustersInRun.count {
            let cell = column < row.cells.count ? row.cells[column] : .blank
            clusters.append((String(clustersInRun[index]), column))
            column += max(1, Int(cell.width))
            index += 1
        }
        guard let cursorCluster = clusters.firstIndex(where: {
            $0.column == cursorColumn
        }) else { return [whole] }

        let cellWidth = reference.metrics.cellWidth
        var segments: [GlyphSegment] = []
        func append(_ range: Range<Int>) {
            guard !range.isEmpty else { return }
            let start = clusters[range.lowerBound].column
            let text = range.map { clusters[$0].text }.joined()
            segments.append(
                GlyphSegment(
                    text: text,
                    origin: CGPoint(
                        x: run.origin.x + CGFloat(start - run.column) * cellWidth,
                        y: run.baseline
                    )
                )
            )
        }
        append(0..<cursorCluster)
        append(cursorCluster..<(cursorCluster + 1))
        append((cursorCluster + 1)..<clusters.count)
        return segments
    }

    private func asciiInstances(
        run: TerminalTextRun,
        face: ResolvedFace,
        style: FontStyle,
        color: SIMD4<Float>,
        bounds: CGRect
    ) -> [DrawInstance] {
        var characters = Array(run.text.utf16)
        guard !characters.isEmpty else { return [] }
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard CTFontGetGlyphsForCharacters(face.font, &characters, &glyphs, characters.count) else {
            stats.shapedRuns += 1
            let shaped = catalog.shape(run.text, style: style)
            return shapedInstances(
                shaped,
                origin: CGPoint(x: run.origin.x, y: run.baseline),
                style: style,
                color: color,
                bounds: bounds
            )
        }
        var out: [DrawInstance] = []
        out.reserveCapacity(glyphs.count)
        var pen = CGPoint(x: run.origin.x, y: run.baseline)
        for index in glyphs.indices {
            let glyph = glyphs[index]
            if glyph != 0,
               let quad = glyphQuad(
                   postScriptName: face.postScriptName,
                   glyph: glyph,
                   style: style,
                   pen: pen,
                   color: color,
                   bounds: bounds
               ) {
                out.append(quad)
            }
            // One cell per character on this path; advancing by the cell
            // keeps text on the same grid as backgrounds and the reference.
            pen.x = run.origin.x + CGFloat(index + 1) * reference.metrics.cellWidth
        }
        return out
    }

    private func shapedInstances(
        _ shaped: ShapedText,
        origin: CGPoint,
        style: FontStyle,
        color: SIMD4<Float>,
        bounds: CGRect
    ) -> [DrawInstance] {
        var out: [DrawInstance] = []
        for shapedRun in shaped.runs {
            for glyph in shapedRun.glyphs where glyph.glyph != 0 {
                let pen = CGPoint(
                    x: origin.x + glyph.position.x,
                    y: origin.y + glyph.position.y
                )
                if let quad = glyphQuad(
                    postScriptName: shapedRun.postScriptName,
                    glyph: glyph.glyph,
                    style: style,
                    pen: pen,
                    color: color,
                    bounds: bounds
                ) {
                    out.append(quad)
                }
            }
        }
        return out
    }

    private func glyphQuad(
        postScriptName: String,
        glyph: CGGlyph,
        style: FontStyle,
        pen: CGPoint,
        color: SIMD4<Float>,
        bounds: CGRect
    ) -> DrawInstance? {
        let key = GlyphKey(
            font: postScriptName,
            glyph: glyph,
            scale: pixelScale,
            style: style
        )
        guard let entry = atlas.entry(for: key) else { return nil }
        stats.glyphInstances += 1

        // Snapping the cell origin and baseline to the backing grid maps the
        // quad 1:1 onto its atlas texels; a fractional origin made the GPU
        // interpolate an already anti-aliased mask, which blurred and
        // thickened every stem.
        let pixelX = ((pen.x - bounds.minX) * pixelScale).rounded() + CGFloat(entry.bearingX)
        let pixelY = ((bounds.maxY - pen.y) * pixelScale).rounded() + CGFloat(entry.bearingY)
        var flags = DrawInstance.textured | DrawInstance.nearestTexel
        let isColor = entry.format == .bgra
        if isColor {
            flags |= DrawInstance.colorGlyph
        }
        return DrawInstance(
            kind: .glyph,
            origin: SIMD2<Float>(Float(pixelX / pixelScale), Float(pixelY / pixelScale)),
            size: SIMD2<Float>(
                Float(CGFloat(entry.width) / pixelScale),
                Float(CGFloat(entry.height) / pixelScale)
            ),
            color: isColor ? SIMD4<Float>(1, 1, 1, 1) : color,
            texture: SIMD4<Float>(
                entry.u0,
                entry.v0,
                entry.u1 - entry.u0,
                entry.v1 - entry.v0
            ),
            page: Int32(entry.pageID),
            flags: flags
        )
    }

    private func isASCII(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if scalar.value < 0x20 || scalar.value > 0x7E {
                return false
            }
        }
        return !text.isEmpty
    }

    // MARK: - Quads

    private func solid(
        _ kind: DrawKind,
        _ rect: CGRect,
        _ color: RGBAColor,
        in bounds: CGRect
    ) -> DrawInstance {
        quad(kind: kind, rect: rect, in: bounds, color: color.drawColor)
    }

    private func quad(
        kind: DrawKind,
        rect: CGRect,
        in bounds: CGRect,
        color: SIMD4<Float>,
        texture: SIMD4<Float> = .zero,
        page: Int32 = 0,
        flags: UInt32 = 0
    ) -> DrawInstance {
        DrawInstance(
            kind: kind,
            origin: SIMD2<Float>(
                Float(rect.minX - bounds.minX),
                Float(bounds.maxY - rect.maxY)
            ),
            size: SIMD2<Float>(Float(rect.width), Float(rect.height)),
            color: color,
            texture: texture,
            page: page,
            flags: flags
        )
    }

    private func strokedCursor(
        _ rect: CGRect,
        color: RGBAColor,
        in bounds: CGRect
    ) -> [DrawInstance] {
        let width = max(1, reference.metrics.cellHeight * 0.08)
        return [
            solid(.cursor, CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: width), color, in: bounds),
            solid(.cursor, CGRect(x: rect.minX, y: rect.maxY - width, width: rect.width, height: width), color, in: bounds),
            solid(.cursor, CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height), color, in: bounds),
            solid(.cursor, CGRect(x: rect.maxX - width, y: rect.minY, width: width, height: rect.height), color, in: bounds),
        ]
    }

    private struct RowPlan {
        var backgrounds: [[PaintedRect]]
        var decorations: [[PaintedDecoration]]
        var runs: [[TerminalTextRun]]

        init(rows: Int) {
            backgrounds = Array(repeating: [], count: rows)
            decorations = Array(repeating: [], count: rows)
            runs = Array(repeating: [], count: rows)
        }
    }
}
