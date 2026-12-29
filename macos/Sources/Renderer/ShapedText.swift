import CoreGraphics
import CoreText
import Foundation

public struct ShapedGlyph: Equatable, Sendable {
    public let glyph: CGGlyph
    public let name: String
    public let position: CGPoint
    public let advance: CGSize

    public init(
        glyph: CGGlyph,
        name: String,
        position: CGPoint,
        advance: CGSize
    ) {
        self.glyph = glyph
        self.name = name
        self.position = position
        self.advance = advance
    }
}

public struct ShapedRun: Equatable, Sendable {
    public let text: String
    public let postScriptName: String
    public let source: ResolvedFace.Source
    public let syntheticBold: Bool
    public let syntheticItalic: Bool
    public let glyphs: [ShapedGlyph]

    public init(
        text: String,
        postScriptName: String,
        source: ResolvedFace.Source,
        syntheticBold: Bool,
        syntheticItalic: Bool,
        glyphs: [ShapedGlyph]
    ) {
        self.text = text
        self.postScriptName = postScriptName
        self.source = source
        self.syntheticBold = syntheticBold
        self.syntheticItalic = syntheticItalic
        self.glyphs = glyphs
    }

    public var advanceWidth: CGFloat {
        glyphs.reduce(0) { $0 + $1.advance.width }
    }
}

public struct ShapedText: Equatable, Sendable {
    public let runs: [ShapedRun]

    public init(runs: [ShapedRun]) {
        self.runs = runs
    }

    public var advanceWidth: CGFloat {
        runs.reduce(0) { $0 + $1.advanceWidth }
    }
}

extension FontCatalog {
    /// Splits a string by resolved face, then lets CoreText shape each run.
    /// Shaping the whole run (rather than each cluster) is what produces Arabic
    /// joining forms and keeps combining marks attached to their base.
    public func shape(_ text: String, style: FontStyle = .regular) -> ShapedText {
        var groups: [(face: ResolvedFace, text: String)] = []
        for character in text {
            let cluster = String(character)
            let face = resolve(cluster, style: style)
            if var last = groups.last, sameFace(last.face, face) {
                last.text += cluster
                groups[groups.count - 1] = last
            } else {
                groups.append((face, cluster))
            }
        }

        var runs: [ShapedRun] = []
        for group in groups {
            let attributes: [NSAttributedString.Key: Any] = [
                kCTFontAttributeName as NSAttributedString.Key: group.face.font,
            ]
            let attributed = NSAttributedString(string: group.text, attributes: attributes)
            let line = CTLineCreateWithAttributedString(attributed)
            let lineRuns = CTLineGetGlyphRuns(line) as NSArray
            for case let run as CTRun in lineRuns {
                runs.append(
                    makeRun(
                        run,
                        text: group.text,
                        fallbackFace: group.face
                    )
                )
            }
        }
        return ShapedText(runs: runs)
    }

    private func sameFace(_ lhs: ResolvedFace, _ rhs: ResolvedFace) -> Bool {
        lhs.postScriptName == rhs.postScriptName
            && lhs.syntheticBold == rhs.syntheticBold
            && lhs.syntheticItalic == rhs.syntheticItalic
    }

    private func makeRun(
        _ run: CTRun,
        text: String,
        fallbackFace: ResolvedFace
    ) -> ShapedRun {
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        var advances = [CGSize](repeating: .zero, count: count)
        let range = CFRange(location: 0, length: count)
        if count > 0 {
            CTRunGetGlyphs(run, range, &glyphs)
            CTRunGetPositions(run, range, &positions)
            CTRunGetAdvances(run, range, &advances)
        }

        let attributes = CTRunGetAttributes(run) as NSDictionary
        let runFont = attributes[kCTFontAttributeName].map { $0 as! CTFont } ?? fallbackFace.font
        let runName = CTFontCopyPostScriptName(runFont) as String
        var shaped: [ShapedGlyph] = []
        shaped.reserveCapacity(count)
        for index in 0..<count {
            let name = CTFontCopyNameForGlyph(runFont, glyphs[index]) as String?
            shaped.append(
                ShapedGlyph(
                    glyph: glyphs[index],
                    name: name ?? "g\(glyphs[index])",
                    position: positions[index],
                    advance: advances[index]
                )
            )
        }

        return ShapedRun(
            text: text,
            postScriptName: runName,
            source: fallbackFace.source,
            syntheticBold: fallbackFace.syntheticBold,
            syntheticItalic: fallbackFace.syntheticItalic,
            glyphs: shaped
        )
    }
}
