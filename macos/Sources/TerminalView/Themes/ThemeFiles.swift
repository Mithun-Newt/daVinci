import Foundation

/// The three theme file shapes the importer accepts. The format names describe
/// a file extension or a plain palette, never another application.
public enum ThemeFileFormat: String, Sendable {
    case davinci
    case palette
    case itermcolors
}

public enum ThemeFileError: Error, Equatable, Sendable, CustomStringConvertible {
    case tooLarge
    case notText
    case missing(String)
    case invalid(String)
    case unreadable

    public var description: String {
        switch self {
        case .tooLarge: "the file is too large to be a theme"
        case .notText: "the file is not a text theme"
        case .missing(let field): "the theme is missing \(field)"
        case .invalid(let field): "the theme has an invalid \(field)"
        case .unreadable: "the theme file could not be read"
        }
    }
}

/// Reads and writes the theme files the Settings gallery owns. The input is
/// untrusted: a parser validates every colour and every count before a theme
/// reaches the library. The writer emits the format `render` documents.
public enum ThemeFile {
    public static let maxBytes = 256 * 1024

    public static func format(fileName: String, data: Data) -> ThemeFileFormat {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext == "itermcolors" || data.starts(with: Array("bplist".utf8))
            || data.starts(with: Array("<?xml".utf8))
        {
            return .itermcolors
        }
        if ext == "toml" { return .davinci }
        return .palette
    }

    public static func parse(data: Data, fileName: String) throws -> TerminalThemeDefinition {
        guard data.count <= maxBytes else { throw ThemeFileError.tooLarge }
        let format = format(fileName: fileName, data: data)
        switch format {
        case .itermcolors:
            return try parsePropertyList(data, fallbackName: fallbackName(for: fileName))
        case .davinci, .palette:
            guard let text = String(data: data, encoding: .utf8) else {
                throw ThemeFileError.notText
            }
            return try parseText(text, fallbackName: fallbackName(for: fileName))
        }
    }

    public static func render(_ theme: TerminalThemeDefinition) -> String {
        let palette = theme.palette
        let ansi = palette.ansi.map { "\"\($0.hexString)\"" }.joined(separator: ", ")
        let extended = palette.explicitExtended.keys.sorted().map { index in
            "palette.\(index) = \"\(palette.explicitExtended[index]?.hexString ?? "")\""
        }
        let entries = extended.isEmpty ? "" : extended.joined(separator: "\n") + "\n"
        return """
        # daVinci theme. Every colour is #rrggbb.
        name = "\(escape(theme.name))"
        background = "\(palette.background.hexString)"
        foreground = "\(palette.foreground.hexString)"
        cursor = "\(palette.cursor.hexString)"
        selection = "\(palette.selection.hexString)"
        palette = [\(ansi)]
        \(entries)
        """
    }

    /// The name a file without a `name` key gets. It is the user's own file
    /// name with the separators read as spaces.
    public static func fallbackName(for fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        let words = base.split { $0 == "-" || $0 == "_" || $0 == " " }
        let name = words.map { $0.prefix(1).uppercased() + String($0.dropFirst()) }
            .joined(separator: " ")
        return name.isEmpty ? "Untitled Theme" : String(name.prefix(80))
    }

    // MARK: - Text formats

    private struct Fields {
        var name: String?
        var background: String?
        var foreground: String?
        var cursor: String?
        var selection: String?
        var palette: [Int: String] = [:]
    }

    private static func parseText(
        _ text: String,
        fallbackName: String
    ) throws -> TerminalThemeDefinition {
        var fields = Fields()
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = stripComment(String(rawLine)).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let rawValue = line[line.index(after: equals)...]
                .trimmingCharacters(in: .whitespaces)
            guard !rawValue.isEmpty else { continue }
            switch key {
            case "name":
                fields.name = try stringValue(rawValue, field: "name")
            case "background":
                fields.background = try unquoted(rawValue, field: "background")
            case "foreground":
                fields.foreground = try unquoted(rawValue, field: "foreground")
            case "cursor", "cursor-color":
                fields.cursor = try unquoted(rawValue, field: "cursor")
            case "selection", "selection-background":
                fields.selection = try unquoted(rawValue, field: "selection")
            case "palette":
                try parsePalette(rawValue, into: &fields)
            default:
                if key.hasPrefix("palette.") {
                    let index = String(key.dropFirst("palette.".count))
                    try storePalette(index: index, value: rawValue, into: &fields)
                }
            }
        }

        guard let background = fields.background else {
            throw ThemeFileError.missing("background")
        }
        guard let foreground = fields.foreground else {
            throw ThemeFileError.missing("foreground")
        }
        let colors = try palette(
            background: color(background, field: "background"),
            foreground: color(foreground, field: "foreground"),
            cursor: try fields.cursor.map { try color($0, field: "cursor") },
            selection: try fields.selection.map { try color($0, field: "selection") },
            entries: fields.palette
        )
        let name = (fields.name ?? fallbackName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ThemeFileError.missing("name") }
        return definition(name: String(name.prefix(80)), palette: colors)
    }

    private static func parsePalette(_ value: String, into fields: inout Fields) throws {
        guard value.hasPrefix("[") else {
            // `palette = 0=#rrggbb` is one entry of the plain format.
            if let equals = value.firstIndex(of: "=") {
                try storePalette(
                    index: String(value[..<equals]),
                    value: String(value[value.index(after: equals)...]),
                    into: &fields
                )
                return
            }
            throw ThemeFileError.invalid("palette")
        }
        guard value.hasSuffix("]") else { throw ThemeFileError.invalid("palette") }
        let inner = value.dropFirst().dropLast()
        var index = 0
        for item in splitList(String(inner)) {
            let color = try unquoted(item, field: "palette entry")
            guard index < 256 else { throw ThemeFileError.invalid("palette count") }
            fields.palette[index] = color
            index += 1
        }
    }

    private static func storePalette(index: String, value: String, into fields: inout Fields) throws {
        let trimmed = index.trimmingCharacters(in: .whitespaces)
        guard let number = Int(trimmed), (0..<256).contains(number) else {
            throw ThemeFileError.invalid("palette index")
        }
        fields.palette[number] = try unquoted(value, field: "palette entry")
    }

    /// A quoted list element, tolerating commas and whitespace around it.
    private static func splitList(_ text: String) -> [String] {
        var items: [String] = []
        var current = ""
        var inString = false
        var escaped = false
        for character in text {
            if inString {
                current.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
                current.append(character)
            } else if character == "," {
                let item = current.trimmingCharacters(in: .whitespaces)
                if !item.isEmpty { items.append(item) }
                current = ""
            } else {
                current.append(character)
            }
        }
        let item = current.trimmingCharacters(in: .whitespaces)
        if !item.isEmpty { items.append(item) }
        return items
    }

    // MARK: - Property list

    private static func parsePropertyList(
        _ data: Data,
        fallbackName: String
    ) throws -> TerminalThemeDefinition {
        guard
            let object = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            ),
            let dictionary = object as? [String: Any]
        else {
            throw ThemeFileError.unreadable
        }
        func color(_ key: String) throws -> RGBAColor {
            guard let entry = dictionary[key] as? [String: Any] else {
                throw ThemeFileError.missing(key)
            }
            func component(_ name: String) throws -> CGFloat {
                guard let value = entry[name] as? NSNumber else {
                    throw ThemeFileError.missing("\(key) \(name)")
                }
                let number = value.doubleValue
                guard number.isFinite, (0...1).contains(number) else {
                    throw ThemeFileError.invalid("\(key) \(name)")
                }
                return CGFloat(number)
            }
            return RGBAColor(
                red: try component("Red Component"),
                green: try component("Green Component"),
                blue: try component("Blue Component")
            )
        }

        let background = try color("Background Color")
        let foreground = try color("Foreground Color")
        let cursor = try? color("Cursor Color")
        let selection = try? color("Selection Color") ?? (try? color("Selection Background Color"))
        var entries: [Int: String] = [:]
        for index in 0..<256 {
            if let value = try? color("Ansi \(index) Color") {
                entries[index] = value.hexString
            }
        }
        let palette = try palette(
            background: background,
            foreground: foreground,
            cursor: cursor,
            selection: selection,
            entries: entries
        )
        let name = (dictionary["name"] as? String) ?? fallbackName
        return definition(name: String(name.prefix(80)), palette: palette)
    }

    // MARK: - Values

    private static func palette(
        background: RGBAColor,
        foreground: RGBAColor,
        cursor: RGBAColor?,
        selection: RGBAColor?,
        entries: [Int: String]
    ) throws -> TerminalPalette {
        let base = fallbackANSI(background: background, foreground: foreground)
        var ansi = base
        var extended: [UInt8: RGBAColor] = [:]
        for (index, raw) in entries {
            let parsed = try color(raw, field: "palette entry")
            if index < 16 {
                ansi[index] = parsed
            } else if let key = UInt8(exactly: index) {
                extended[key] = parsed
            } else {
                throw ThemeFileError.invalid("palette index")
            }
        }
        return PaletteBuilder.palette(
            background: background,
            foreground: foreground,
            cursor: cursor,
            selection: selection,
            ansi: ansi,
            extended: extended
        )
    }

    private static func definition(
        name: String,
        palette: TerminalPalette
    ) -> TerminalThemeDefinition {
        TerminalThemeDefinition(
            name: name,
            variant: ThemeContrast.relativeLuminance(palette.background) > 0.5 ? .light : .dark,
            palette: palette,
            source: .custom
        )
    }

    /// A complete palette for a file that names only a background and a
    /// foreground. It starts from our own original base values and moves each
    /// entry until it reads on the imported background.
    private static func fallbackANSI(
        background: RGBAColor,
        foreground: RGBAColor
    ) -> [RGBAColor] {
        let lightBackground = ThemeContrast.relativeLuminance(background) > 0.5
        let base = lightBackground
            ? TerminalTheme.palette(for: .light).ansi
            : TerminalPalette.reference.ansi
        var ansi = base.map { readable($0, on: background) }
        ansi[0] = readable(background.blended(withFraction: 0.35, of: foreground) ?? foreground, on: background)
        ansi[7] = readable(background.blended(withFraction: 0.65, of: foreground) ?? foreground, on: background)
        ansi[8] = readable(foreground.dimmed(0.85), on: background)
        ansi[15] = readable(foreground, on: background)
        return ansi
    }

    /// Move a colour toward white on a dark background or black on a light
    /// one until it clears the readable-text floor. A colour that already
    /// reads stays exactly as written.
    private static func readable(_ color: RGBAColor, on background: RGBAColor) -> RGBAColor {
        let minimum = Tone.minimumTextContrast
        guard ThemeContrast.ratio(color, background) < minimum else { return color }
        let target: RGBAColor = ThemeContrast.relativeLuminance(background) > 0.5
            ? RGBAColor(gray: 0)
            : RGBAColor(gray: 1)
        func moved(_ fraction: CGFloat) -> RGBAColor {
            RGBAColor(
                red: color.red + (target.red - color.red) * fraction,
                green: color.green + (target.green - color.green) * fraction,
                blue: color.blue + (target.blue - color.blue) * fraction,
                alpha: color.alpha
            )
        }
        var low: CGFloat = 0
        var high: CGFloat = 1
        for _ in 0..<20 {
            let middle = (low + high) / 2
            if ThemeContrast.ratio(moved(middle), background) >= minimum {
                high = middle
            } else {
                low = middle
            }
        }
        return moved(high)
    }

    private static func color(_ raw: String, field: String) throws -> RGBAColor {
        let value = try unquoted(raw, field: field)
        let digits = value.hasPrefix("#") ? String(value.dropFirst()) : value
        guard digits.count == 6,
              digits.allSatisfy({ $0.isHexDigit }),
              let number = UInt32(digits, radix: 16)
        else {
            throw ThemeFileError.invalid(field)
        }
        return RGBAColor(
            red: CGFloat((number >> 16) & 0xFF) / 255,
            green: CGFloat((number >> 8) & 0xFF) / 255,
            blue: CGFloat(number & 0xFF) / 255
        )
    }

    private static func unquoted(_ raw: String, field: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("\"") else { return trimmed }
        return try stringValue(trimmed, field: field)
    }

    private static func stringValue(_ raw: String, field: String) throws -> String {
        guard raw.hasPrefix("\""), raw.hasSuffix("\""), raw.count >= 2 else {
            throw ThemeFileError.invalid(field)
        }
        var result = ""
        var escaped = false
        for character in raw.dropFirst().dropLast() {
            if escaped {
                switch character {
                case "\\": result.append("\\")
                case "\"": result.append("\"")
                default: throw ThemeFileError.invalid(field)
                }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                throw ThemeFileError.invalid(field)
            } else {
                result.append(character)
            }
        }
        guard !escaped else { throw ThemeFileError.invalid(field) }
        return result
    }

    /// A `#` starts a comment at the beginning of a line or after
    /// whitespace. A hex value such as `#rrggbb` follows `=` or a quote and
    /// stays part of the value, so the plain palette format needs no quoting.
    private static func stripComment(_ line: String) -> String {
        var inString = false
        var escaped = false
        var previous: Character = " "
        for (offset, character) in line.enumerated() {
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "#", previous == " " || previous == "\t" {
                return String(line.prefix(offset))
            }
            previous = character
        }
        return line
    }

    private static func escape(_ name: String) -> String {
        name.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
