import AppKit
import CoreGraphics
import Foundation

/// The 256-colour grey ramp (indices 232...255) derived from the theme, the
/// fixed ramp when `terminal.palette.adaptiveGreys` is off, explicit theme
/// entries and the rendered prompt's grey segments in Daylight and Midnight.
@MainActor
enum GreyRampChecks {
    static func run(_ check: (String, Bool, String) -> Void) {
        paletteChecks(check)
        themeFileChecks(check)
        renderedPromptChecks(check)
        if let directory = ProcessInfo.processInfo.environment["DAVINCI_GREY_RAMP_SHOTS"] {
            writeEvidence(to: URL(fileURLWithPath: directory, isDirectory: true))
        }
    }

    private static func grey(_ palette: TerminalPalette, _ index: UInt8) -> RGBAColor {
        palette.resolve(
            .indexed(index),
            frameForeground: .defaultForeground,
            frameBackground: .defaultBackground
        )
    }

    private static func level(_ color: RGBAColor) -> Double {
        Double((color.red + color.green + color.blue) / 3 * 255)
    }

    private static func xtermLevel(_ position: Int) -> Double {
        (0.05 + Double(position) / 23 * 0.9) * 255
    }

    // MARK: - Palette

    private static func paletteChecks(_ check: (String, Bool, String) -> Void) {
        let dark = TerminalTheme.palette(for: .dark)
        let light = TerminalTheme.palette(for: .light)

        let fixedExact = (0..<TerminalGreyRamp.count).allSatisfy { position in
            TerminalGreyRamp.fixedEntry(position) == RGBAColor(gray: 0.05 + CGFloat(position) / 23 * 0.9)
        }
        check("grey ramp: fixed entries keep today's xterm values exactly", fixedExact, "")

        // Dark: derived from the live Midnight foreground and paper; every
        // entry stays close to the fixed xterm ramp it replaces.
        var darkLevels: [String] = []
        var darkMaxDifference = 0.0
        for position in 0..<TerminalGreyRamp.count {
            let actual = level(grey(dark, UInt8(232 + position)))
            let difference = abs(actual - xtermLevel(position))
            darkMaxDifference = max(darkMaxDifference, difference)
            darkLevels.append(String(format: "%.0f", actual.rounded()))
        }
        check(
            "grey ramp: dark stays within about 12 levels of the xterm ramp",
            darkMaxDifference <= 13,
            String(format: "max %.2f levels: %@", darkMaxDifference, darkLevels.joined(separator: ","))
        )
        check(
            "grey ramp: dark 232 is a small step off the paper",
            level(grey(dark, 232)) - level(dark.background) >= 1
                && level(grey(dark, 232)) - level(dark.background) <= 8,
            "\(level(grey(dark, 232)) - level(dark.background))"
        )
        check(
            "grey ramp: dark 255 is the foreground's own RGB",
            grey(dark, 255).red == dark.foreground.red
                && grey(dark, 255).green == dark.foreground.green
                && grey(dark, 255).blue == dark.foreground.blue,
            "\(grey(dark, 255)) vs \(dark.foreground)"
        )

        // Light: the ramp flips, from a step below the paper down to the
        // dark ink it actually paints.
        var lightMonotonic = true
        var previous = 256.0
        var lightLevels: [String] = []
        for position in 0..<TerminalGreyRamp.count {
            let actual = level(grey(light, UInt8(232 + position)))
            lightLevels.append(String(format: "%.0f", actual.rounded()))
            if !(actual < previous - 0.0001) { lightMonotonic = false }
            previous = actual
        }
        check(
            "grey ramp: light is monotonic from the paper to the ink",
            lightMonotonic,
            lightLevels.joined(separator: ",")
        )
        check(
            "grey ramp: light 232 is a small step off the paper",
            level(light.background) - level(grey(light, 232)) >= 1
                && level(light.background) - level(grey(light, 232)) <= 8,
            "\(level(light.background) - level(grey(light, 232)))"
        )
        check(
            "grey ramp: light 234 is a light grey within 20 levels of the paper",
            level(light.background) - level(grey(light, 234)) <= 20,
            String(format: "%.2f below", Double(255) - level(grey(light, 234)))
        )
        let lightInk = light.foreground.alpha * light.foreground.red
            + (1 - light.foreground.alpha) * light.background.red
        check(
            "grey ramp: light 255 is the softened foreground resolved over the paper",
            abs(grey(light, 255).red - lightInk) < 0.001,
            "\(grey(light, 255)) vs ink \(lightInk)"
        )

        let darkContrast = ThemeContrast.ratio(grey(dark, 255), grey(dark, 234))
        let lightContrast = ThemeContrast.ratio(grey(light, 255), grey(light, 234))
        check(
            "grey ramp: 255 on 234 reads at least 4.5:1 in both appearances",
            darkContrast >= 4.5 && lightContrast >= 4.5,
            String(format: "dark %.2f:1, light %.2f:1", darkContrast, lightContrast)
        )

        let blue = grey(light, 75)
        check(
            "grey ramp: cube entry 75 keeps its fixed value",
            abs(blue.red - 0.373) < 0.0001
                && abs(blue.green - 0.686) < 0.0001
                && abs(blue.blue - 1) < 0.0001,
            "\(blue)"
        )
        let darkSeventyFive = ThemeContrast.ratio(grey(dark, 75), grey(dark, 237))
        let lightSeventyFive = ThemeContrast.ratio(grey(light, 75), grey(light, 237))
        print(
            String(
                format: "grey ramp: 75 on 237 is %.2f:1 dark, %.2f:1 light; dark 232-255 = %@; light 232-255 = %@; 255 on 234 = %.2f:1 dark, %.2f:1 light",
                darkSeventyFive,
                lightSeventyFive,
                darkLevels.joined(separator: ","),
                lightLevels.joined(separator: ","),
                darkContrast,
                lightContrast
            )
        )

        for variant in TerminalThemeVariant.allCases {
            let adaptive = TerminalTheme.palette(for: variant)
            var off = adaptive
            off.adaptiveGreys = false
            let fixedMatches = (0..<TerminalGreyRamp.count).allSatisfy { position in
                grey(off, UInt8(232 + position)) == TerminalGreyRamp.fixedEntry(position)
            }
            check(
                "grey ramp: adaptiveGreys = false restores today's ramp exactly (\(variant.rawValue))",
                fixedMatches,
                "\(variant)"
            )
            let lowerUnchanged = (0...231).allSatisfy { index in
                grey(adaptive, UInt8(index)) == grey(off, UInt8(index))
            }
            check(
                "grey ramp: ANSI 0-15 and the cube 16-231 do not move (\(variant.rawValue))",
                lowerUnchanged,
                "\(variant)"
            )
        }

        let neutralCube: [(UInt8, CGFloat)] = [
            (16, 0), (59, 0.373), (102, 0.529), (145, 0.686), (188, 0.843), (231, 1),
        ]
        let cubeFixed = neutralCube.allSatisfy { index, value in
            grey(dark, index) == RGBAColor(gray: value) && grey(light, index) == RGBAColor(gray: value)
        }
        check("grey ramp: the six neutral cube greys stay fixed", cubeFixed, "")
    }

    // MARK: - Theme files

    private static func themeFileChecks(_ check: (String, Bool, String) -> Void) {
        let text = """
        name = "Explicit Greys"
        background = "#101418"
        foreground = "#e8e8e8"
        palette.234 = "#123456"
        palette.255 = "#abcdef"
        """
        do {
            let parsed = try ThemeFile.parse(data: Data(text.utf8), fileName: "explicit-greys.toml")
            var palette = parsed.palette
            let explicit = grey(palette, 234).hexString == "#123456"
                && grey(palette, 255).hexString == "#abcdef"
            check("grey ramp: an explicit theme entry wins over the derived ramp", explicit, "")
            let derived = TerminalGreyRamp.adaptiveEntry(
                1,
                background: palette.background,
                foreground: palette.foreground
            )
            check(
                "grey ramp: entries a theme file omits stay derived from its paper and ink",
                grey(palette, 233) == derived,
                "\(grey(palette, 233)) vs \(derived)"
            )
            palette.adaptiveGreys = false
            check(
                "grey ramp: an explicit theme entry also wins with adaptiveGreys off",
                grey(palette, 234).hexString == "#123456"
                    && grey(palette, 233) == TerminalGreyRamp.fixedEntry(1),
                ""
            )
            let rendered = ThemeFile.render(parsed)
            let reparsed = try ThemeFile.parse(
                data: Data(rendered.utf8),
                fileName: "explicit-greys-again.toml"
            )
            check(
                "grey ramp: an explicit entry round-trips through our theme format",
                reparsed.palette.explicitExtended == parsed.palette.explicitExtended
                    && grey(reparsed.palette, 234).hexString == "#123456"
                    && grey(reparsed.palette, 255).hexString == "#abcdef",
                rendered
            )
        } catch {
            check("grey ramp: explicit theme entries parse", false, "\(error)")
        }
    }

    // MARK: - Rendered prompt

    private static let columns = 32
    private static let rows = 2

    private static func promptFrame() -> TerminalFrame {
        let first = " user ~"
        let second = " main "
        let cells = (0..<columns).map { column -> TerminalCell in
            switch column {
            case 0..<16:
                let offset = column - 1
                let text = offset >= 0 && offset < first.count
                    ? String(Array(first)[offset])
                    : " "
                return TerminalCell(
                    text: text,
                    foreground: .indexed(255),
                    background: .indexed(234)
                )
            case 16..<28:
                let offset = column - 17
                let text = offset >= 0 && offset < second.count
                    ? String(Array(second)[offset])
                    : " "
                return TerminalCell(
                    text: text,
                    foreground: .indexed(75),
                    background: .indexed(237)
                )
            default:
                return TerminalCell(text: " ")
            }
        }
        return TerminalFrame(
            columns: columns,
            rows: rows,
            screenRows: [TerminalRow(cells: cells), TerminalRow.blank(columns: columns)],
            cursor: nil
        )
    }

    private struct Rendered {
        var pixels: [UInt8]
        var width: Int
        var height: Int
        var cellWidth: CGFloat
        var cellHeight: CGFloat
        var scale: CGFloat

        func pixelGray(atColumn column: Int, row: Int) -> Int {
            let x = min(width - 1, Int((CGFloat(column) * cellWidth + cellWidth / 2) * scale))
            let y = min(height - 1, Int((CGFloat(row) * cellHeight + cellHeight / 2) * scale))
            let offset = y * width * 4 + x * 4
            return Int(
                ((Double(pixels[offset]) + Double(pixels[offset + 1]) + Double(pixels[offset + 2])) / 3).rounded()
            )
        }
    }

    private static func render(_ variant: TerminalThemeVariant, adaptive: Bool) -> Rendered? {
        var palette = TerminalTheme.palette(for: variant)
        palette.adaptiveGreys = adaptive
        let scale: CGFloat = 2
        let renderer = CoreTextTerminalRenderer(
            font: TerminalFont(family: "Menlo", size: TerminalFont.defaultSize),
            palette: palette,
            displayScale: scale
        )
        let metrics = renderer.metrics
        let bounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(columns) * metrics.cellWidth,
            height: CGFloat(rows) * metrics.cellHeight
        )
        let width = Int((bounds.width * scale).rounded())
        let height = Int((bounds.height * scale).rounded())
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        let frame = promptFrame()
        let created: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            context.setShouldAntialias(true)
            context.setShouldSmoothFonts(false)
            context.scaleBy(x: scale, y: scale)
            renderer.draw(frame, in: context, bounds: bounds, showCursor: false)
            return true
        }
        guard created else { return nil }
        return Rendered(
            pixels: pixels,
            width: width,
            height: height,
            cellWidth: metrics.cellWidth,
            cellHeight: metrics.cellHeight,
            scale: scale
        )
    }

    private static func renderedPromptChecks(_ check: (String, Bool, String) -> Void) {
        guard let light = render(.light, adaptive: true),
              let dark = render(.dark, adaptive: true)
        else {
            check("grey ramp: the prompt line renders", false, "")
            return
        }
        let lightPalette = TerminalTheme.palette(for: .light)
        let darkPalette = TerminalTheme.palette(for: .dark)
        let lightPaper = light.pixelGray(atColumn: 30, row: 0)
        let lightSegments = light.pixelGray(atColumn: 0, row: 0)
        let lightSecond = light.pixelGray(atColumn: 16, row: 0)
        check(
            "grey ramp render: Daylight 234 sits within 20 levels below the paper",
            lightSegments <= lightPaper && lightPaper - lightSegments <= 20,
            "paper \(lightPaper), 234 \(lightSegments), 237 \(lightSecond)"
        )
        check(
            "grey ramp render: Daylight draws the theme's derived 234",
            abs(Double(lightSegments) - level(grey(lightPalette, 234))) <= 1,
            "\(lightSegments) vs \(level(grey(lightPalette, 234)))"
        )

        let darkPaper = dark.pixelGray(atColumn: 30, row: 0)
        let darkSegments = dark.pixelGray(atColumn: 0, row: 0)
        let darkSecond = dark.pixelGray(atColumn: 16, row: 0)
        check(
            "grey ramp render: Midnight 234 and 237 stay within 12 levels of the xterm greys",
            abs(Double(darkSegments) - xtermLevel(2)) <= 12
                && abs(Double(darkSecond) - xtermLevel(5)) <= 12,
            "paper \(darkPaper), 234 \(darkSegments), 237 \(darkSecond)"
        )
        check(
            "grey ramp render: Midnight draws the theme's derived 234",
            abs(Double(darkSegments) - level(grey(darkPalette, 234))) <= 1,
            "\(darkSegments) vs \(level(grey(darkPalette, 234)))"
        )
        print(
            String(
                format: "grey ramp render: Daylight paper %d, 234 %d, 237 %d; Midnight paper %d, 234 %d, 237 %d",
                lightPaper, lightSegments, lightSecond, darkPaper, darkSegments, darkSecond
            )
        )
    }

    private static func writeEvidence(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for variant in TerminalThemeVariant.allCases {
            for adaptive in [false, true] {
                guard let rendered = render(variant, adaptive: adaptive),
                      let png = pngData(rendered)
                else { continue }
                let name = "prompt-\(variant.rawValue)-\(adaptive ? "after" : "before").png"
                try? png.write(to: directory.appendingPathComponent(name))
            }
        }
    }

    private static func pngData(_ rendered: Rendered) -> Data? {
        var pixels = rendered.pixels
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        let created: CGImage? = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: rendered.width,
                height: rendered.height,
                bitsPerComponent: 8,
                bytesPerRow: rendered.width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return nil }
            return context.makeImage()
        }
        guard let image = created else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .png, properties: [:])
    }
}
