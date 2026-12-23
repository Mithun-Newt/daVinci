import AppKit
import Foundation

/// One selectable terminal theme. Built-in themes ship with daVinci; custom
/// themes are loaded from the user's themes directory. The palette is the
/// complete set of colours the renderer and the daemon's colour queries use.
public struct TerminalThemeDefinition: Equatable, Sendable, Identifiable {
    public enum Source: Equatable, Sendable {
        case builtIn
        case custom
    }

    public var name: String
    /// The appearance whose gallery lists the theme. It is derived from the
    /// background's luminance for an imported theme.
    public var variant: TerminalThemeVariant
    public var palette: TerminalPalette
    public var source: Source

    public init(
        name: String,
        variant: TerminalThemeVariant,
        palette: TerminalPalette,
        source: Source
    ) {
        self.name = name
        self.variant = variant
        self.palette = palette
        self.source = source
    }

    public var id: String { name }
    public var isBuiltIn: Bool { source == .builtIn }
}

/// The themes that ship with daVinci. Each is an original palette checked by
/// the theme tests for the foreground and the normal ANSI entries at or above
/// `Tone.minimumTextContrast`. Daylight and Midnight are the defaults and keep
/// the live system colours; the rest are fixed palettes.
public enum BuiltInThemes {
    public static let defaultLightName = "Daylight"
    public static let defaultDarkName = "Midnight"

    public static var light: [TerminalThemeDefinition] {
        [daylight] + fixedLight
    }

    public static var dark: [TerminalThemeDefinition] {
        [midnight] + fixedDark
    }

    public static var all: [TerminalThemeDefinition] { light + dark }

    public static func named(_ name: String, variant: TerminalThemeVariant? = nil) -> TerminalThemeDefinition? {
        let pool = variant == .dark ? dark : variant == .light ? light : all
        return pool.first { $0.name == name }
    }

    public static var daylight: TerminalThemeDefinition {
        TerminalThemeDefinition(
            name: defaultLightName,
            variant: .light,
            palette: TerminalTheme.palette(for: .light),
            source: .builtIn
        )
    }

    public static var midnight: TerminalThemeDefinition {
        TerminalThemeDefinition(
            name: defaultDarkName,
            variant: .dark,
            palette: TerminalTheme.palette(for: .dark),
            source: .builtIn
        )
    }

    private struct Spec {
        let name: String
        let variant: TerminalThemeVariant
        let background: String
        let foreground: String
        let cursor: String
        let selection: String
        let ansi: [String]

        var definition: TerminalThemeDefinition {
            TerminalThemeDefinition(
                name: name,
                variant: variant,
                palette: PaletteBuilder.palette(
                    background: RGBAColor(hex: background),
                    foreground: RGBAColor(hex: foreground),
                    cursor: RGBAColor(hex: cursor),
                    selection: RGBAColor(hex: selection),
                    ansi: ansi.map { RGBAColor(hex: $0) }
                ),
                source: .builtIn
            )
        }
    }

    private static let fixedLight: [TerminalThemeDefinition] = [
        Spec(
            name: "Paper Lantern",
            variant: .light,
            background: "#F7F1E4",
            foreground: "#2B2620",
            cursor: "#B9722F",
            selection: "#E7D8C0",
            ansi: [
                "#3A352E", "#A9363B", "#3D6638", "#846000",
                "#2A5894", "#74487F", "#1E676C", "#6B6156",
                "#6E675E", "#C24E52", "#538348", "#9C7A1E",
                "#4473B5", "#8F63A0", "#358186", "#8A8074",
            ]
        ),
        Spec(
            name: "Morning Fog",
            variant: .light,
            background: "#EEF2F5",
            foreground: "#23282D",
            cursor: "#4A7FA8",
            selection: "#D6E2EA",
            ansi: [
                "#374049", "#A83A40", "#3B663B", "#83601A",
                "#2A5B96", "#774A82", "#1F666C", "#616A73",
                "#697079", "#C04B52", "#518146", "#9B7729",
                "#4371B0", "#8D6399", "#378083", "#858C93",
            ]
        ),
        Spec(
            name: "Alpine Meadow",
            variant: .light,
            background: "#F1F5EC",
            foreground: "#232A22",
            cursor: "#4E7D4F",
            selection: "#DCE6D5",
            ansi: [
                "#363D35", "#A7373C", "#396A39", "#7F5D17",
                "#2C5B8F", "#71477B", "#216668", "#62695F",
                "#687062", "#BE4A4E", "#4C8148", "#987528",
                "#4570A5", "#8B6194", "#37807F", "#7C8378",
            ]
        ),
        Spec(
            name: "Linen Garden",
            variant: .light,
            background: "#F7F0F2",
            foreground: "#2C2528",
            cursor: "#A85C74",
            selection: "#EAD8DD",
            ansi: [
                "#3B3336", "#A83640", "#3D663C", "#836011",
                "#2C5794", "#7A4785", "#1D666D", "#6A6065",
                "#70656A", "#C04C55", "#54824A", "#9A7625",
                "#4671B2", "#91649E", "#368186", "#867A7F",
            ]
        ),
        Spec(
            name: "Warm Quartz",
            variant: .light,
            background: "#F5EEF0",
            foreground: "#2B2527",
            cursor: "#B06877",
            selection: "#E8D7DB",
            ansi: [
                "#3B3436", "#A9363E", "#3C663B", "#81600F",
                "#2B5793", "#784682", "#1E656B", "#696064",
                "#6E6367", "#C14C54", "#538248", "#9A7623",
                "#4570B0", "#8F639B", "#358085", "#857A7E",
            ]
        ),
        Spec(
            name: "Sea Glass",
            variant: .light,
            background: "#EBF4F1",
            foreground: "#22302D",
            cursor: "#2F7E73",
            selection: "#D2E7E1",
            ansi: [
                "#33413E", "#A53B40", "#2F6B3F", "#7E5C18",
                "#2B5899", "#704A85", "#156A6B", "#5F6E6A",
                "#63736E", "#BE4E52", "#44874F", "#97762A",
                "#4571B7", "#8B659E", "#2B8381", "#78857F",
            ]
        ),
        Spec(
            name: "Apricot Haze",
            variant: .light,
            background: "#FBF1E6",
            foreground: "#31261F",
            cursor: "#C4763A",
            selection: "#EFDDC8",
            ansi: [
                "#3F332B", "#AB373C", "#3D6636", "#8A6400",
                "#2B5894", "#7A4880", "#1F666B", "#6D6258",
                "#73675D", "#C44F53", "#548249", "#A17C22",
                "#4573B4", "#9064A0", "#378186", "#8C8175",
            ]
        ),
    ].map(\.definition)

    private static let fixedDark: [TerminalThemeDefinition] = [
        Spec(
            name: "Deep Current",
            variant: .dark,
            background: "#10181D",
            foreground: "#D6E4E9",
            cursor: "#5FC2B8",
            selection: "#23373F",
            ansi: [
                "#8897A0", "#E0757B", "#7FCB86", "#DDBA6B",
                "#74B2F2", "#C08FE8", "#64D2CE", "#C9D8DD",
                "#5D6D75", "#F09296", "#9ADFA0", "#EFD085",
                "#93C6FA", "#D5ACF5", "#84E8E1", "#EFF7F9",
            ]
        ),
        Spec(
            name: "Ember Room",
            variant: .dark,
            background: "#1A1413",
            foreground: "#EADDD5",
            cursor: "#E0935B",
            selection: "#3A2A24",
            ansi: [
                "#94837B", "#E57A76", "#93C97B", "#DEC06C",
                "#7FAEE8", "#C795E3", "#63CFC3", "#D9CCC4",
                "#6F5D56", "#F39A93", "#ADDC94", "#F0D68C",
                "#9BC4F4", "#DCB2F0", "#85E4D6", "#F6EFE9",
            ]
        ),
        Spec(
            name: "Forest Night",
            variant: .dark,
            background: "#0F1712",
            foreground: "#D8E7DA",
            cursor: "#76BE86",
            selection: "#23392A",
            ansi: [
                "#809382", "#DE7A7C", "#89CE84", "#DDBB68",
                "#78B0EA", "#BD93E4", "#63D1C8", "#CBDCCD",
                "#5C705F", "#F09494", "#A4E19E", "#EFD285",
                "#99C7F6", "#D6B0F2", "#84E5DA", "#EFF8F0",
            ]
        ),
        Spec(
            name: "Cobalt Well",
            variant: .dark,
            background: "#0E1420",
            foreground: "#D6E1F2",
            cursor: "#6FA8FF",
            selection: "#1F2E48",
            ansi: [
                "#7E8CA6", "#E07480", "#83CA8B", "#DDBB69",
                "#76B0F7", "#BC92E8", "#60CFD0", "#C7D5E9",
                "#5E6C85", "#F0929A", "#9FDFA6", "#EFD184",
                "#96C5FF", "#D5AEF7", "#82E4E2", "#EDF4FE",
            ]
        ),
        Spec(
            name: "Aubergine Sky",
            variant: .dark,
            background: "#17101D",
            foreground: "#E7DAEC",
            cursor: "#C38FE6",
            selection: "#332442",
            ansi: [
                "#9688A2", "#E47B84", "#8DCB89", "#DEBD6C",
                "#7FAEF2", "#C495EC", "#64D0CE", "#D8CCE1",
                "#6C5E79", "#F1949C", "#A6E1A0", "#F0D48B",
                "#9AC5FB", "#DCB4F8", "#84E5E0", "#F3ECF7",
            ]
        ),
        Spec(
            name: "Copper Cave",
            variant: .dark,
            background: "#1A1310",
            foreground: "#EEDFD2",
            cursor: "#D68D58",
            selection: "#3B2A20",
            ansi: [
                "#99897D", "#E3796E", "#8FCA7D", "#DFC06A",
                "#7CAEE7", "#C393E2", "#62D0C3", "#DCCEC1",
                "#705D51", "#F2988B", "#A9DE94", "#F0D68A",
                "#98C4F3", "#DAB0EF", "#83E3D5", "#F8F0E8",
            ]
        ),
        Spec(
            name: "Rain Barrel",
            variant: .dark,
            background: "#12171A",
            foreground: "#D9E3E8",
            cursor: "#8DB9C9",
            selection: "#25343A",
            ansi: [
                "#829097", "#DF7B7E", "#8ACB88", "#DEBC6C",
                "#7CB0EE", "#C093E6", "#64D0CC", "#CBDADF",
                "#5F6F76", "#F09496", "#A3DFA0", "#F0D388",
                "#99C6F9", "#D7B1F4", "#83E4DE", "#EFF6F8",
            ]
        ),
    ].map(\.definition)
}

/// The app's current theme choice for each appearance. The Settings pane and
/// the app delegate set it from `config.toml`; every pane and the settings
/// gallery resolve through it, so a change repaints without a relaunch.
@MainActor
public enum TerminalThemeSelection {
    /// The name `.davinciThemeSelectionDidChange` carries. A change repaints
    /// the open panes and re-declares the colours to the daemon.
    public static let didChange = Notification.Name("davinci.theme.selectionDidChange")

    public private(set) static var lightName = BuiltInThemes.defaultLightName
    public private(set) static var darkName = BuiltInThemes.defaultDarkName
    public private(set) static var customThemes: [TerminalThemeDefinition] = []
    private static var systemColorsObserver: NSObjectProtocol?

    /// Follow the system highlight colour. The post uses the same change
    /// notification as a theme switch, so every open pane re-resolves its
    /// palette and redraws through the existing path.
    public static func observeSystemColors() {
        guard systemColorsObserver == nil else { return }
        systemColorsObserver = NotificationCenter.default.addObserver(
            forName: NSColor.systemColorsDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    NotificationCenter.default.post(name: didChange, object: nil)
                }
            }
        }
    }

    /// Install the names from `config.toml` and the custom themes found on
    /// disk. A name that no longer resolves falls back to the shipped default.
    /// Repeating the same selection is a no-op, so an unrelated config save
    /// cannot repaint every pane twice.
    @discardableResult
    public static func configure(
        lightName: String,
        darkName: String,
        customThemes: [TerminalThemeDefinition]
    ) -> Bool {
        observeSystemColors()
        let sorted = customThemes.sorted { $0.name < $1.name }
        let resolvedLight = resolvedName(lightName, variant: .light, custom: sorted)
        let resolvedDark = resolvedName(darkName, variant: .dark, custom: sorted)
        let previousLight = self.lightName
        let previousDark = self.darkName
        let previousThemes = self.customThemes
        self.customThemes = sorted
        self.lightName = resolvedLight
        self.darkName = resolvedDark
        let changed = previousLight != resolvedLight
            || previousDark != resolvedDark
            || previousThemes != sorted
        if changed {
            NotificationCenter.default.post(name: didChange, object: nil)
        }
        return changed
    }

    public static func setCustomThemes(_ themes: [TerminalThemeDefinition]) {
        configure(lightName: lightName, darkName: darkName, customThemes: themes)
    }

    public static func name(for variant: TerminalThemeVariant) -> String {
        variant == .dark ? darkName : lightName
    }

    public static func definition(for variant: TerminalThemeVariant) -> TerminalThemeDefinition {
        let fallbackName = variant == .dark
            ? BuiltInThemes.defaultDarkName
            : BuiltInThemes.defaultLightName
        return definition(named: name(for: variant), variant: variant)
            ?? definition(named: fallbackName, variant: variant)
            ?? (variant == .dark ? BuiltInThemes.midnight : BuiltInThemes.daylight)
    }

    public static func palette(for variant: TerminalThemeVariant) -> TerminalPalette {
        definition(for: variant).palette
    }

    public static func themes(for variant: TerminalThemeVariant) -> [TerminalThemeDefinition] {
        builtInThemes(for: variant) + customThemes.filter { $0.variant == variant }
    }

    public static func builtInThemes(for variant: TerminalThemeVariant) -> [TerminalThemeDefinition] {
        variant == .dark ? BuiltInThemes.dark : BuiltInThemes.light
    }

    public static func definition(
        named name: String,
        variant: TerminalThemeVariant
    ) -> TerminalThemeDefinition? {
        guard let base = customThemes.first(where: { $0.name == name && $0.variant == variant })
            ?? builtInThemes(for: variant).first(where: { $0.name == name })
        else { return nil }
        // Resolve the selection again on every lookup so a system highlight
        // change reaches every theme, including imported ones already parsed.
        return TerminalThemeDefinition(
            name: base.name,
            variant: base.variant,
            palette: TerminalTheme.applyingSystemSelection(to: base.palette, variant: base.variant),
            source: base.source
        )
    }

    /// Resolve a stored name against the current library. A custom theme is
    /// only visible in the gallery of its own appearance, so a name moved
    /// between appearances falls back rather than showing the wrong one.
    private static func resolvedName(
        _ name: String,
        variant: TerminalThemeVariant,
        custom: [TerminalThemeDefinition]
    ) -> String {
        let pool = builtInThemes(for: variant) + custom.filter { $0.variant == variant }
        return pool.first { $0.name == name }?.name
            ?? (variant == .dark ? BuiltInThemes.defaultDarkName : BuiltInThemes.defaultLightName)
    }
}

enum PaletteBuilder {
    /// Fill the values a theme file does not need to carry: the cursor text
    /// picks the readable ink over the cursor, and the selection derives a
    /// quiet step from the background toward the foreground when absent.
    static func palette(
        background: RGBAColor,
        foreground: RGBAColor,
        cursor: RGBAColor?,
        selection: RGBAColor?,
        ansi: [RGBAColor],
        extended: [UInt8: RGBAColor] = [:]
    ) -> TerminalPalette {
        let resolvedCursor = cursor ?? foreground
        let inks = [RGBAColor(gray: 0), RGBAColor(gray: 1), foreground, background]
        let cursorText = inks.max {
            ThemeContrast.ratio($0, resolvedCursor) < ThemeContrast.ratio($1, resolvedCursor)
        } ?? RGBAColor(gray: 0)
        let resolvedSelection =
            selection
            ?? background.blended(withFraction: 0.22, of: foreground)
            ?? background
        let palette = TerminalPalette(
            foreground: foreground,
            background: background,
            cursor: resolvedCursor,
            cursorText: cursorText,
            selection: resolvedSelection,
            selectionInactive: resolvedSelection,
            ansi: ansi,
            explicitExtended: extended
        )
        let variant: TerminalThemeVariant =
            ThemeContrast.relativeLuminance(background) > 0.5 ? .light : .dark
        return TerminalTheme.applyingSystemSelection(to: palette, variant: variant)
    }
}

extension RGBAColor {
    /// A fixed sRGB colour from `#rrggbb`. Theme files are untrusted, so a
    /// malformed string is rejected by the parser before this is reached.
    public init(hex: String, alpha: CGFloat = 1) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = UInt32(digits, radix: 16) ?? 0
        self.init(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }

    public var hexString: String {
        func channel(_ value: CGFloat) -> Int {
            Int((min(max(value, 0), 1) * 255).rounded())
        }
        return String(
            format: "#%02x%02x%02x",
            channel(red),
            channel(green),
            channel(blue)
        )
    }

    /// A quiet blend used for a derived selection.
    func blended(withFraction fraction: CGFloat, of other: RGBAColor) -> RGBAColor? {
        guard (0...1).contains(fraction) else { return nil }
        return RGBAColor(
            red: red + (other.red - red) * fraction,
            green: green + (other.green - green) * fraction,
            blue: blue + (other.blue - blue) * fraction,
            alpha: alpha + (other.alpha - alpha) * fraction
        )
    }
}
