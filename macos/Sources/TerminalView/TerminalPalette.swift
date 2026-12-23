import CoreGraphics
import Foundation

/// A device-independent colour with components in 0...1. The renderer plans
/// and tests against this value; only the draw step turns it into a CGColor.
public struct RGBAColor: Equatable, Hashable, Sendable {
    public var red: CGFloat
    public var green: CGFloat
    public var blue: CGFloat
    public var alpha: CGFloat

    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init(gray: CGFloat, alpha: CGFloat = 1) {
        self.init(red: gray, green: gray, blue: gray, alpha: alpha)
    }

    public var cgColor: CGColor { cgColor(in: nil) }

    /// The same components in a chosen colour space. `nil` is sRGB, the
    /// renderer's default; `terminal.colors.displayP3` passes Display P3 so
    /// theme and program values are interpreted, not converted, in the wider
    /// space.
    public func cgColor(in colorSpace: CGColorSpace?) -> CGColor {
        CGColor(
            colorSpace: colorSpace
                ?? CGColorSpace(name: CGColorSpace.sRGB)
                ?? CGColorSpaceCreateDeviceRGB(),
            components: [red, green, blue, alpha]
        ) ?? CGColor(gray: red, alpha: alpha)
    }

    public func dimmed(_ factor: CGFloat) -> RGBAColor {
        RGBAColor(
            red: red * factor,
            green: green * factor,
            blue: blue * factor,
            alpha: alpha
        )
    }
}

/// The neutral greys at indices 232...255 of the 256-colour palette. A theme
/// derives the ramp from its own paper and ink so a program's grey prompt
/// segments follow light and dark: 232 sits one small step off the paper, 255
/// lands on the ink, and the 23 steps between are even sRGB component blends.
/// `fixed` is the conventional fixed xterm ramp, used when
/// `terminal.palette.adaptiveGreys` is off.
public enum TerminalGreyRamp {
    public static let firstIndex = 232
    public static let lastIndex = 255
    public static let count = 24

    /// The first entry starts this share of the way from the paper to the
    /// ink, so 232 reads as its own step without hugging the paper.
    public static let firstStepShare: CGFloat = 0.01

    /// The conventional 24 fixed xterm greys: `0.05 + level * 0.9`.
    public static func fixed() -> [RGBAColor] {
        (0..<count).map(fixedEntry)
    }

    public static func fixedEntry(_ position: Int) -> RGBAColor {
        let level = CGFloat(position) / CGFloat(count - 1)
        return RGBAColor(gray: 0.05 + level * 0.9)
    }

    /// The 24-entry ramp derived from one theme's paper and ink.
    public static func adaptive(background: RGBAColor, foreground: RGBAColor) -> [RGBAColor] {
        (0..<count).map { adaptiveEntry($0, background: background, foreground: foreground) }
    }

    public static func adaptiveEntry(
        _ position: Int,
        background: RGBAColor,
        foreground: RGBAColor
    ) -> RGBAColor {
        let ink = ink(from: background, foreground: foreground)
        let progress = firstStepShare
            + (1 - firstStepShare) * CGFloat(position) / CGFloat(count - 1)
        return blend(background, toward: ink, by: progress)
    }

    /// The opaque ink the ramp ends on. A dark theme's foreground is the
    /// light ink and keeps its own RGB, so Midnight's white reaches the top
    /// of the ramp rather than the label's alpha dimming it over the paper.
    /// A light theme's foreground is the dark, translucent softened label, so
    /// it is resolved over the paper: that composite is the ink the terminal
    /// paints.
    private static func ink(from background: RGBAColor, foreground: RGBAColor) -> RGBAColor {
        if ThemeContrast.relativeLuminance(foreground) > ThemeContrast.relativeLuminance(background) {
            return RGBAColor(red: foreground.red, green: foreground.green, blue: foreground.blue)
        }
        let alpha = min(max(foreground.alpha, 0), 1)
        return RGBAColor(
            red: foreground.red * alpha + background.red * (1 - alpha),
            green: foreground.green * alpha + background.green * (1 - alpha),
            blue: foreground.blue * alpha + background.blue * (1 - alpha)
        )
    }

    private static func blend(_ from: RGBAColor, toward to: RGBAColor, by fraction: CGFloat) -> RGBAColor {
        let share = min(max(fraction, 0), 1)
        return RGBAColor(
            red: from.red + (to.red - from.red) * share,
            green: from.green + (to.green - from.green) * share,
            blue: from.blue + (to.blue - from.blue) * share
        )
    }
}

/// The view's declared colours. The daemon's terminal never sees this; it
/// only reports symbolic defaults, so each client can draw its own theme.
public struct TerminalPalette: Equatable, Sendable {
    public var foreground: RGBAColor
    public var background: RGBAColor
    public var cursor: RGBAColor
    public var cursorText: RGBAColor
    /// Selection fill for a key window, drawn behind the glyphs.
    public var selection: RGBAColor
    /// Selection fill for a window that is not key, drawn behind the glyphs.
    public var selectionInactive: RGBAColor
    public var ansi: [RGBAColor]
    /// Explicit extended entries (indices 16...255) a theme file supplies.
    /// They are painted verbatim and win over the cube and the grey ramp.
    public var explicitExtended: [UInt8: RGBAColor]
    /// Whether indices 232...255 not named in `explicitExtended` follow the
    /// theme's paper and ink; false keeps the fixed xterm ramp.
    public var adaptiveGreys: Bool

    public init(
        foreground: RGBAColor,
        background: RGBAColor,
        cursor: RGBAColor,
        cursorText: RGBAColor,
        selection: RGBAColor? = nil,
        selectionInactive: RGBAColor? = nil,
        ansi: [RGBAColor],
        explicitExtended: [UInt8: RGBAColor] = [:],
        adaptiveGreys: Bool = true
    ) {
        precondition(ansi.count == 16, "the reference palette has 16 ANSI entries")
        self.foreground = foreground
        self.background = background
        self.cursor = cursor
        self.cursorText = cursorText
        self.selection = selection ?? cursor
        self.selectionInactive = selectionInactive ?? self.selection
        self.ansi = ansi
        self.explicitExtended = explicitExtended
        self.adaptiveGreys = adaptiveGreys
    }

    /// A light background keeps the darker of selection and grid so text
    /// stays dark; a dark one keeps the lighter so text stays light.
    public var selectionBlendsDarker: Bool {
        ThemeContrast.relativeLuminance(background) > 0.5
    }

    /// An original neutral palette used by the reference renderer and its
    /// fixtures. Themes in P13 replace it; this is not a copy of another
    /// terminal's artwork.
    public static let reference = TerminalPalette(
        foreground: RGBAColor(red: 0.843, green: 0.855, blue: 0.878),
        background: RGBAColor(red: 0.063, green: 0.071, blue: 0.086),
        cursor: RGBAColor(red: 0.498, green: 0.831, blue: 0.757),
        cursorText: RGBAColor(red: 0.063, green: 0.071, blue: 0.086),
        ansi: [
            RGBAColor(red: 0.090, green: 0.102, blue: 0.129),
            RGBAColor(red: 0.878, green: 0.424, blue: 0.459),
            RGBAColor(red: 0.596, green: 0.765, blue: 0.475),
            RGBAColor(red: 0.847, green: 0.702, blue: 0.416),
            RGBAColor(red: 0.424, green: 0.714, blue: 1.000),
            RGBAColor(red: 0.780, green: 0.573, blue: 0.918),
            RGBAColor(red: 0.337, green: 0.784, blue: 0.784),
            RGBAColor(red: 0.784, green: 0.800, blue: 0.831),
            RGBAColor(red: 0.357, green: 0.392, blue: 0.447),
            RGBAColor(red: 1.000, green: 0.541, blue: 0.580),
            RGBAColor(red: 0.706, green: 0.878, blue: 0.541),
            RGBAColor(red: 0.941, green: 0.820, blue: 0.541),
            RGBAColor(red: 0.549, green: 0.784, blue: 1.000),
            RGBAColor(red: 0.851, green: 0.667, blue: 1.000),
            RGBAColor(red: 0.525, green: 0.878, blue: 0.878),
            RGBAColor(red: 1.000, green: 1.000, blue: 1.000),
        ]
    )

    public func resolve(
        _ color: TerminalColor,
        frameForeground: TerminalColor,
        frameBackground: TerminalColor
    ) -> RGBAColor {
        switch color {
        case .defaultForeground:
            if case .defaultForeground = frameForeground { return self.foreground }
            return resolve(
                frameForeground,
                frameForeground: frameForeground,
                frameBackground: frameBackground
            )
        case .defaultBackground:
            if case .defaultBackground = frameBackground { return self.background }
            return resolve(
                frameBackground,
                frameForeground: frameForeground,
                frameBackground: frameBackground
            )
        case .indexed(let index):
            return extendedColor(index)
        case .rgb(let red, let green, let blue):
            return RGBAColor(
                red: CGFloat(red) / 255,
                green: CGFloat(green) / 255,
                blue: CGFloat(blue) / 255
            )
        }
    }

    /// Standard 256-colour indexing. Indices 0...15 come from the palette and
    /// 16...231 use the conventional cube unless a theme file names an entry.
    /// Indices 232...255 follow the theme's derived grey ramp, or today's
    /// fixed xterm ramp when adaptive greys are off.
    private func extendedColor(_ index: UInt8) -> RGBAColor {
        switch index {
        case 0...15:
            return ansi[Int(index)]
        case 16...231:
            if let explicit = explicitExtended[index] { return explicit }
            let value = Int(index) - 16
            let steps: [CGFloat] = [0, 0.373, 0.529, 0.686, 0.843, 1]
            return RGBAColor(
                red: steps[(value / 36) % 6],
                green: steps[(value / 6) % 6],
                blue: steps[value % 6]
            )
        default:
            if let explicit = explicitExtended[index] { return explicit }
            let position = Int(index) - TerminalGreyRamp.firstIndex
            if adaptiveGreys {
                return TerminalGreyRamp.adaptiveEntry(
                    position,
                    background: background,
                    foreground: foreground
                )
            }
            return TerminalGreyRamp.fixedEntry(position)
        }
    }
}
