import CoreGraphics
import CoreText
import Foundation

/// Coverage masks for the CoreText draw path when `terminal.font.thickness`
/// is not neutral. CoreText draws through a device mask, so the same coverage
/// curve the Metal shader applies is applied to each cached glyph mask here.
@MainActor
final class TerminalGlyphCoverageCache {
    struct Entry {
        let image: CGImage
        /// The mask's bounds from the glyph origin, in points, y-up.
        let rect: CGRect
    }

    struct FontKey: Hashable {
        let postScriptName: String
        let traits: UInt32
        let size: CGFloat
    }

    private struct Key: Hashable {
        let font: FontKey
        let glyph: CGGlyph
        let scale: Int
        let thickness: Int
    }

    private var entries: [Key: Entry] = [:]
    private var order: [Key] = []
    private let limit = 4096

    func fontKey(for font: CTFont) -> FontKey {
        FontKey(
            postScriptName: CTFontCopyPostScriptName(font) as String,
            traits: CTFontGetSymbolicTraits(font).rawValue,
            size: CTFontGetSize(font)
        )
    }

    func entry(
        for glyph: CGGlyph,
        font: CTFont,
        fontKey: FontKey,
        scale: CGFloat,
        thickness: CGFloat
    ) -> Entry? {
        let scaleValue = max(1, scale)
        let bias = TerminalFontThickness.bias(for: thickness)
        guard bias != 0 else { return nil }
        let key = Key(
            font: fontKey,
            glyph: glyph,
            scale: Int((scaleValue * 1000).rounded()),
            thickness: Int((TerminalFontThickness.clamped(thickness) * 100).rounded())
        )
        if let entry = entries[key] { return entry }
        guard let entry = rasterize(glyph, font: font, scale: scaleValue, bias: bias)
        else { return nil }
        if order.count >= limit, let oldest = order.first {
            entries.removeValue(forKey: oldest)
            order.removeFirst()
        }
        entries[key] = entry
        order.append(key)
        return entry
    }

    private func rasterize(
        _ glyph: CGGlyph,
        font: CTFont,
        scale: CGFloat,
        bias: Float
    ) -> Entry? {
        let pixelFont = CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * scale, nil, nil)
        var glyphs = glyph
        var bounds = CGRect.zero
        _ = CTFontGetBoundingRectsForGlyphs(pixelFont, .horizontal, &glyphs, &bounds, 1)
        let minX = Int(bounds.minX.rounded(.down))
        let minY = Int(bounds.minY.rounded(.down))
        let maxX = Int(bounds.maxX.rounded(.up))
        let maxY = Int(bounds.maxY.rounded(.up))
        let width = maxX - minX
        let height = maxY - minY
        guard width > 0, height > 0 else { return nil }

        var pixels = [UInt8](repeating: 0, count: width * height)
        let created: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(gray: 1, alpha: 1)
            context.setShouldAntialias(true)
            context.setShouldSmoothFonts(false)
            context.setAllowsFontSubpixelPositioning(false)
            context.setAllowsFontSubpixelQuantization(false)
            var drawn = glyph
            var position = CGPoint(x: -minX, y: -minY)
            CTFontDrawGlyphs(pixelFont, &drawn, &position, 1, context)
            return true
        }
        guard created else { return nil }
        for index in pixels.indices {
            let coverage = Float(pixels[index]) / 255
            let shaped = TerminalFontThickness.coverage(coverage, bias: bias)
            pixels[index] = UInt8((min(1, max(0, shaped)) * 255).rounded())
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 8,
                  bytesPerRow: width,
                  space: CGColorSpaceCreateDeviceGray(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              )
        else { return nil }
        return Entry(
            image: image,
            rect: CGRect(
                x: CGFloat(minX) / scale,
                y: CGFloat(minY) / scale,
                width: CGFloat(width) / scale,
                height: CGFloat(height) / scale
            )
        )
    }
}

extension CoreTextTerminalRenderer {
    /// Draw a run's placed glyphs, reshaping coverage for
    /// `terminal.font.thickness`.
    func drawCoverageShapedGlyphs(
        _ glyphs: [CGGlyph],
        positions: [CGPoint],
        font: CTFont,
        color: RGBAColor,
        scale: CGFloat,
        context: CGContext
    ) {
        let thickness = self.font.thicknessPercent
        guard thickness != TerminalFontThickness.neutralPercent else {
            CTFontDrawGlyphs(font, glyphs, positions, glyphs.count, context)
            return
        }
        let key = glyphCoverage.fontKey(for: font)
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(cgColor(color))
        for index in glyphs.indices {
            let glyph = glyphs[index]
            let position = positions[index]
            if let entry = glyphCoverage.entry(
                for: glyph,
                font: font,
                fontKey: key,
                scale: scale,
                thickness: thickness
            ) {
                let rect = CGRect(
                    x: position.x + entry.rect.minX,
                    y: position.y + entry.rect.minY,
                    width: entry.rect.width,
                    height: entry.rect.height
                )
                context.saveGState()
                context.clip(to: rect, mask: entry.image)
                context.fill(rect)
                context.restoreGState()
            } else {
                var single = glyph
                var at = position
                CTFontDrawGlyphs(font, &single, &at, 1, context)
            }
        }
    }
}
