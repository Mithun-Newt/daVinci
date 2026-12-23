import AppKit
import CoreText
@testable import DaVinciKit
import Foundation
import SwiftUI
import TerminalView

@MainActor
enum SettingsChecks {
    static func run(_ check: (String, Bool) -> Void) {
        sidebarChecks(check)
        shellTokenChecks(check)
        shellKitChecks(check)
        historyChecks(check)
        sidebarStatusChecks(check)
        searchFilterChecks(check)
        sidebarNavigationChecks(check)
        selectionColorChecks(check)
        sidebarTileChecks(check)
        sourceChecks(check)
        terminalCatalogChecks(check)
        terminalSettingsChecks(check)
        paneMaterialChecks(check)
        segmentedControlChecks(check)
        shortcutDisplayChecks(check)
        roundTripChecks(check)
        migrationChecks(check)
        patchChecks(check)
        mergeChecks(check)
        modelChecks(check)
        recorderChecks(check)
        machineChecks(check)
        serverChecks(check)
        notificationPermissionChecks(check)
        developerChecks(check)
        consistencyChecks(check)
        parityChecks(check)
        askLayoutChecks(check)
    }

    private static func sidebarChecks(_ check: (String, Bool) -> Void) {
        let expected = [
            ["general", "machines"],
            ["interface"],
            ["terminal", "shortcuts", "notifications", "ask", "agents"],
            ["developer"],
        ]
        check(
            "settings sidebar: the groups and their order",
            SettingsView.sectionGroups == expected
        )
        check(
            "settings sidebar: every section appears once",
            SettingsView.sectionNames.count == 10
                && Set(SettingsView.sectionNames).count == 10
        )

        let sections = SettingsView.sectionNames
        let appearanceSections = sections.filter {
            SettingsView.controls(in: $0).contains("appearance")
        }
        check(
            "settings sidebar: appearance is only in Interface",
            appearanceSections == ["interface"]
                && !SettingsView.controls(in: "interface").contains("themeImport")
                && !SettingsView.sectionNames.contains("themes")
        )
        let controlCounts = Dictionary(grouping: sections.flatMap {
            SettingsView.controls(in: $0).map { $0 }
        }) { $0 }.mapValues(\.count)
        check(
            "settings sidebar: each control lives in one pane",
            controlCounts.values.allSatisfy { $0 == 1 }
        )

        let panes = SettingsPane.allCases
        let symbols = panes.compactMap(\.symbol)
        check(
            "settings sidebar: every symbol resolves and is distinct, Terminal excepted",
            SettingsPane.terminal.symbol == nil
                && symbols.count == panes.count - 1
                && Set(symbols).count == symbols.count
                && symbols.allSatisfy {
                    NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil
                }
        )
        check(
            "settings sidebar: the icon set is our own SF Symbols",
            symbols == [
                "server.rack", "gear", "network",
                "rectangle.split.2x1.fill", "command",
                "bell.badge.fill", "waveform", "person.2.wave.2",
                "hammer.fill",
            ]
        )
        check(
            "settings sidebar: the window title follows the pane",
            SettingsView.title(for: "machines") == "Remote Hosts"
                && SettingsView.title(for: "interface") == "Interface"
        )

        let tiles = sections.compactMap { SettingsView.tileColor(for: $0) }
        check(
            "settings sidebar: every row has a category tint",
            tiles.count == sections.count && tiles.allSatisfy { $0 != .clear }
        )
        check(
            "settings sidebar: the selected row uses the quiet system fill",
            DesignTokens.Color.settingsSelection.isEqual(
                NSColor.unemphasizedSelectedContentBackgroundColor
            )
        )

        check(
            "settings search: a control keyword keeps its pane",
            SettingsView.matches("material", section: "interface")
                && SettingsView.matches("font", section: "terminal")
                && SettingsView.matches("appearance", section: "interface")
                && SettingsView.matches("theme", section: "interface")
                && !SettingsView.matches("import", section: "interface")
                && SettingsView.matches("socket", section: "server")
                && SettingsView.matches("ssh", section: "machines")
        )
        check(
            "settings search: an unrelated word keeps no pane",
            !SettingsView.matches("no such setting", section: "general")
                && !SettingsView.matches("no such setting", section: "interface")
        )
        check(
            "settings sidebar: the Server status row leads and is not repeated",
            SettingsView.statusSection == "server"
                && SettingsView.sectionNames.first == "server"
                && !SettingsView.sectionGroups.flatMap { $0 }.contains("server")
        )
        check(
            "settings sidebar: the section order follows the contract",
            SettingsView.sectionNames == [
                "server", "general", "machines", "interface",
                "terminal", "shortcuts", "notifications", "ask", "agents",
                "developer",
            ]
        )
    }

    private static func shellTokenChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings shell: the window, sidebar and tile sizes",
            DesignTokens.Size.settingsWindow.width == 899
                && DesignTokens.Size.settingsWindow.height == 739
                && DesignTokens.Size.settingsWindowMinimum.width == 760
                && DesignTokens.Size.settingsWindowMinimum.height == 560
                && DesignTokens.Size.settingsSidebar == 214
                && DesignTokens.Size.settingsTile == 20
                && DesignTokens.Size.settingsStatusTile == 28
                && DesignTokens.Size.settingsStatusDot == 7
        )
        check(
            "settings shell: rows, cards and their spacing use the contract",
            DesignTokens.Height.settingsRow == 32
                && DesignTokens.Settings.selectionHeight == 31
                && DesignTokens.Settings.searchWidth == 194
                && DesignTokens.Settings.searchFieldHeight == 29
                && DesignTokens.Settings.searchTop == 64
                && DesignTokens.Radius.settingsCard == 10
                && DesignTokens.Space.settingsCard == 16
        )
        check(
            "settings shell: the status fill is the tile plus equal gaps",
            DesignTokens.Settings.statusSelectionHeight
                == DesignTokens.Size.settingsStatusTile
                    + 2 * (DesignTokens.Settings.statusLeading
                        - DesignTokens.Settings.selectionInset)
                && DesignTokens.Settings.statusSelectionHeight == 38
        )
        check(
            "settings shell: one search height serves both fields",
            DesignTokens.Settings.searchFieldHeight == 29
                && DesignTokens.Settings.filterFocusRing == 3
        )
        check(
            "settings shell: a light window always draws the colour tile style",
            SettingsIconStyle.resolve(theme: "RegularDark", windowIsDark: false) == .colour
                && SettingsIconStyle.resolve(theme: "ClearDark", windowIsDark: false) == .colour
                && SettingsIconStyle.resolve(theme: "TintedAutomatic", windowIsDark: false) == .colour
                && SettingsIconStyle.resolve(theme: "RegularLight", windowIsDark: false) == .colour
                && SettingsIconStyle.resolve(theme: nil, windowIsDark: false) == .colour
        )
        check(
            "settings shell: a dark window keeps the system icon style",
            SettingsIconStyle.resolve(theme: "RegularDark", windowIsDark: true) == .dark
                && SettingsIconStyle.resolve(theme: "ClearDark", windowIsDark: true) == .dark
                && SettingsIconStyle.resolve(theme: "TintedAutomatic", windowIsDark: true) == .dark
                && SettingsIconStyle.resolve(theme: "RegularLight", windowIsDark: true) == .colour
                && SettingsIconStyle.resolve(theme: nil, windowIsDark: true) == .colour
        )
        check(
            "settings shell: the render icon-style override still wins",
            SettingsIconStyle.resolve(
                theme: "RegularLight",
                windowIsDark: false,
                override: "dark"
            ) == .dark
                && SettingsIconStyle.resolve(
                    theme: "RegularDark",
                    windowIsDark: true,
                    override: "colour"
                ) == .colour
        )
        let light = DesignRenderChecks.Appearance.light
        let dark = DesignRenderChecks.Appearance.dark
        let lightAccent = light.resolve(.controlAccentColor)
        check(
            "settings colours: the light tile ring and switch use the system accent",
            light.resolve(DesignTokens.Settings.pickerRing(dark: false)) == lightAccent
                && light.resolve(DesignTokens.Settings.switchTint(dark: false)) == lightAccent
        )
        check(
            "settings colours: the dark tile ring and switch stay graphite",
            dark.resolve(DesignTokens.Settings.pickerRing(dark: true))
                == dark.resolve(.secondaryLabelColor)
                && dark.resolve(DesignTokens.Settings.switchTint(dark: true))
                    == dark.resolve(DesignTokens.Settings.controlTint)
        )
        let lightRing = renderPickerRing(dark: false)
        let darkRing = renderPickerRing(dark: true)
        check(
            "settings colours: the rendered light tile ring draws the accent token",
            lightRing.map { $0.ring.distance(to: $0.reference) <= 2 } == true
        )
        check(
            "settings colours: the rendered dark tile ring draws the graphite token",
            darkRing.map { $0.ring.distance(to: $0.reference) <= 2 } == true
        )
    }

    /// Samples the selected tile's ring on the left edge, at the tile's
    /// vertical centre, beside a bottom-left swatch filled from the same
    /// `pickerRing` token. The offscreen window is inactive, so comparing the
    /// ring to the swatch proves the view uses the token without assuming the
    /// active-window accent value. The ring sits 6 pt outside the 100 × 70
    /// tile (3 pt gap plus 3 pt stroke) inside the 12 pt render padding.
    private static func renderPickerRing(dark: Bool) -> (ring: RGB, reference: RGB)? {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let previous = NSApp.appearance
        NSApp.appearance = appearance
        defer { NSApp.appearance = previous }
        let pad = DesignTokens.Space.l
        let width: CGFloat = 260
        let height: CGFloat = 136
        let view = NSHostingView(
            rootView: SettingsTilePicker<Int>(
                selection: .constant(1),
                options: [
                    .init(value: 1, title: "One", preview: AnyView(Color.white)),
                    .init(value: 2, title: "Two", preview: AnyView(Color.black)),
                ]
            )
            .padding(pad)
            .environment(\.settingsSurface, SettingsSurface(dark: dark))
            .frame(width: width, height: height, alignment: .topLeading)
            .overlay(alignment: .bottomLeading) {
                Rectangle()
                    .fill(Color(nsColor: DesignTokens.Settings.pickerRing(dark: dark)))
                    .frame(width: 8, height: 8)
            }
        )
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        view.appearance = appearance
        let window = NSWindow(
            contentRect: view.bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        defer {
            window.contentView = nil
            window.close()
        }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let ringStart = Int(((pad - DesignTokens.Settings.pickerRingGap
            - DesignTokens.Settings.pickerRingWidth) * scale).rounded())
        let ringEnd = Int(((pad - DesignTokens.Settings.pickerRingGap) * scale).rounded())
        let row = Int(((pad + DesignTokens.Settings.pickerTileHeight / 2) * scale).rounded())
        func rgb(_ colour: NSColor) -> RGB {
            RGB(
                Int((colour.redComponent * 255).rounded()),
                Int((colour.greenComponent * 255).rounded()),
                Int((colour.blueComponent * 255).rounded())
            )
        }
        var ring: RGB?
        for x in ringStart..<ringEnd {
            guard let colour = rep.colorAt(x: x, y: row)?.usingColorSpace(.sRGB) else {
                continue
            }
            ring = rgb(colour)
            break
        }
        let referenceRow = Int(((height - 4) * scale).rounded())
        let referenceColumn = Int((4 * scale).rounded())
        guard let ring,
              let reference = rep.colorAt(
                  x: referenceColumn,
                  y: referenceRow
              )?.usingColorSpace(.sRGB)
        else { return nil }
        return (ring, rgb(reference))
    }

    /// Renders the sidebar offscreen with and without a selected row. Every
    /// pixel that changes belongs to the selection fill; the accent would give
    /// it a hue, so the saturation must stay near zero.
    private static func sidebarNavigationChecks(_ check: (String, Bool) -> Void) {
        let panes: [SettingsPane] = [.server, .general, .machines, .shortcuts]
        check(
            "settings sidebar: the arrow keys move through the visible rows",
            SettingsSidebarNavigation.next(after: nil, in: panes, direction: .down) == .server
                && SettingsSidebarNavigation.next(after: .server, in: panes, direction: .down) == .general
                && SettingsSidebarNavigation.next(after: .general, in: panes, direction: .up) == .server
                && SettingsSidebarNavigation.next(after: .shortcuts, in: panes, direction: .up) == .machines
        )
        check(
            "settings sidebar: the arrow keys stop at both ends",
            SettingsSidebarNavigation.next(after: .server, in: panes, direction: .up) == nil
                && SettingsSidebarNavigation.next(after: .shortcuts, in: panes, direction: .down) == nil
                && SettingsSidebarNavigation.next(after: .general, in: panes, direction: .left) == nil
                && SettingsSidebarNavigation.next(after: .general, in: [], direction: .down) == nil
        )
    }

    private static func selectionColorChecks(_ check: (String, Bool) -> Void) {
        withTemporaryConfig { config in
            let daemon = DaemonStatusModel(
                socketPath: config.deletingLastPathComponent()
                    .appendingPathComponent("run/davincid.sock").path
            )
            guard let selected = renderSidebar(selection: .general, daemon: daemon),
                  let unselected = renderSidebar(selection: nil, daemon: daemon),
                  selected.pixelsWide == unselected.pixelsWide,
                  selected.pixelsHigh == unselected.pixelsHigh
            else {
                check("settings selection: the sidebar renders for the colour check", false)
                return
            }
            // Read the fill at the trailing side of the row, away from the
            // tinted tile and the title, where only the selection fill changes.
            let firstColumn = selected.pixelsWide * 7 / 10
            let lastColumn = selected.pixelsWide * 92 / 100
            var fillPixels = 0
            var maxSaturation: CGFloat = 0
            var fillTop: Int?
            var fillBottom: Int?
            for y in 0..<selected.pixelsHigh {
                for x in firstColumn..<lastColumn {
                    guard let first = selected.colorAt(x: x, y: y)?
                            .usingColorSpace(.deviceRGB),
                          let second = unselected.colorAt(x: x, y: y)?
                            .usingColorSpace(.deviceRGB)
                    else { continue }
                    let changed =
                        abs(first.redComponent - second.redComponent) > 0.02
                        || abs(first.greenComponent - second.greenComponent) > 0.02
                        || abs(first.blueComponent - second.blueComponent) > 0.02
                    guard changed else { continue }
                    fillPixels += 1
                    fillTop = min(fillTop ?? y, y)
                    fillBottom = max(fillBottom ?? y, y)
                    maxSaturation = max(maxSaturation, first.saturationComponent)
                }
            }
            check(
                "settings selection: the selected row draws one fill",
                fillPixels > 1000
            )
            let scale = CGFloat(selected.pixelsWide) / DesignTokens.Size.settingsSidebar
            let fillHeight = CGFloat((fillBottom ?? 0) - (fillTop ?? 0) + 1)
            check(
                "settings selection: the fill is one row tall",
                abs(fillHeight - DesignTokens.Height.settingsRow * scale) <= 2 * scale
            )
            check(
                "settings selection: the selected row has no accent hue",
                maxSaturation < 0.1
            )
        }
    }

    /// Every sidebar glyph is an SF Symbol, centred by its ink at a whole
    /// pixel in both icon styles and both appearances. The check renders the
    /// real offscreen sidebar at 2× and measures each tile with the same rule
    /// as the batch's inkbox tool: the colour style draws a white glyph, the
    /// dark style a bright family glyph on a near-black tile.
    private static func sidebarTileChecks(_ check: (String, Bool) -> Void) {
        let panes = SettingsPane.allCases
        check(
            "settings sidebar: every pane has a resolving glyph, Terminal excepted",
            panes.filter { $0.symbol == nil } == [.terminal]
                && panes.compactMap(\.symbol).allSatisfy {
                    NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil
                }
        )
        let restrictions = URL(
            fileURLWithPath:
                "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/symbol_restrictions.strings"
        )
        if let data = try? Data(contentsOf: restrictions),
           let plist = try? PropertyListSerialization.propertyList(
               from: data,
               options: [],
               format: nil
           ),
           let list = plist as? [String: Any]
        {
            check(
                "settings sidebar: no pane symbol is restricted",
                panes.compactMap(\.symbol).allSatisfy { list[$0] == nil }
            )
        }
        check(
            "settings sidebar: Shortcuts is the Command key and Terminal has no symbol",
            SettingsPane.terminal.symbol == nil
                && SettingsPane.shortcuts.symbol == "command"
                && SettingsPane.developer.symbol == "hammer.fill"
                && SettingsPane.general.symbol == "gear"
                && SettingsPane.notifications.symbol == "bell.badge.fill"
        )
        check(
            "settings sidebar: the Developer family is blue",
            SettingsPane.developer.tileStyle
                == .system(DesignTokens.Color.settingsTileBlue)
        )

        withTemporaryConfig { config in
            let daemon = DaemonStatusModel(
                socketPath: config.deletingLastPathComponent()
                    .appendingPathComponent("run/davincid.sock").path
            )
            let appearances: [(String, NSAppearance.Name)] = [
                ("dark", .darkAqua),
                ("light", .aqua),
            ]
            for (appearanceName, appearance) in appearances {
                for style in [SettingsIconStyle.colour, .dark] {
                    let label = "\(style.rawValue) \(appearanceName)"
                    guard let rep = renderSidebar(
                        selection: nil,
                        daemon: daemon,
                        appearanceName: appearance,
                        iconStyle: style
                    ) else {
                        check("settings sidebar: the \(label) tiles render", false)
                        continue
                    }
                    let tiles = measureSidebarTiles(rep, style: style)
                    for tile in tiles {
                        print(
                            String(
                                format:
                                    "tile %@ %@ ink %.0fx%.0f ratio %.2f dx %+.1f dy %+.1f insets %.1f/%.1f",
                                label,
                                tile.pane.rawValue,
                                tile.width,
                                tile.height,
                                tile.ratio,
                                tile.dx,
                                tile.dy,
                                tile.leftInset,
                                tile.topInset
                            )
                        )
                    }
                    let symbolTiles = tiles.filter { $0.pane != .terminal }
                    check(
                        "settings sidebar: colour tiles are ramps and dark tiles are near-black (\(label))",
                        symbolTiles.count == SettingsPane.groups.flatMap { $0 }.count - 1
                            && symbolTiles.allSatisfy {
                                style == .colour
                                    ? $0.background.maxChannel > 70
                                    : $0.background.maxChannel < 70
                            }
                    )
                    check(
                        "settings sidebar: every symbol tile is ink-centred (\(label))",
                        symbolTiles.count == SettingsPane.groups.flatMap { $0 }.count - 1
                            && symbolTiles.allSatisfy {
                                abs($0.dx) <= 1 && abs($0.dy) <= 1
                            }
                    )
                    check(
                        "settings sidebar: every symbol tile keeps Apple's proportion (\(label))",
                        symbolTiles.count == SettingsPane.groups.flatMap { $0 }.count - 1
                            && symbolTiles.allSatisfy {
                                $0.ratio >= 0.55 && $0.ratio <= 0.78
                            }
                    )
                    if let interface = tiles.first(where: { $0.pane == .interface }) {
                        check(
                            "settings sidebar: Interface's ink is about 0.60 of the tile (\(label))",
                            interface.ratio >= 0.55 && interface.ratio <= 0.65
                        )
                    } else {
                        check(
                            "settings sidebar: Interface's ink is about 0.60 of the tile (\(label))",
                            false
                        )
                    }
                    if let shortcuts = tiles.first(where: { $0.pane == .shortcuts }) {
                        check(
                            "settings sidebar: Shortcuts' ink is about 0.65 of the tile (\(label))",
                            shortcuts.ratio >= 0.60 && shortcuts.ratio <= 0.66
                        )
                    } else {
                        check(
                            "settings sidebar: Shortcuts' ink is about 0.65 of the tile (\(label))",
                            false
                        )
                    }
                    if let terminal = tiles.first(where: { $0.pane == .terminal }) {
                        check(
                            "settings sidebar: Terminal's prompt sits at the upper left (\(label))",
                            abs(terminal.leftInset - terminal.topInset) <= 1
                                && terminal.leftInset > 0
                                && terminal.topInset > 0
                                && terminal.dx < 0
                                && terminal.dy < 0
                                && terminal.ratio >= 0.48
                                && terminal.ratio <= 0.58
                        )
                    } else {
                        check(
                            "settings sidebar: Terminal's prompt sits at the upper left (\(label))",
                            false
                        )
                    }
                }
            }
        }

        let tokens = (try? String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("DaVinciKit/Design/DesignTokens.swift"),
            encoding: .utf8
        )) ?? ""
        check(
            "settings info: every info button uses the one standard size",
            !tokens.contains("infoSymbolInline")
                && !sourceFile("SettingsServerPane.swift").contains("symbolSize:")
        )
    }

    private struct TileInk {
        let pane: SettingsPane
        let width: CGFloat
        let height: CGFloat
        let tile: CGFloat
        let dx: CGFloat
        let dy: CGFloat
        let background: RGB
        var ratio: CGFloat {
            max(width, height) / tile
        }
        /// The ink's visible inset from the tile's leading and top edges.
        var leftInset: CGFloat { (tile - 1) / 2 + dx - (width - 1) / 2 }
        var topInset: CGFloat { (tile - 1) / 2 + dy - (height - 1) / 2 }
    }

    /// Finds each group row's tile from the tokens the sidebar lays out with,
    /// then measures the ink inside it exactly as the inkbox tool does.
    private static func measureSidebarTiles(
        _ rep: NSBitmapImageRep,
        style: SettingsIconStyle
    ) -> [TileInk] {
        guard let png = rep.representation(using: .png, properties: [:]),
              let image = NSBitmapImageRep(data: png)
        else {
            return []
        }
        let scale = CGFloat(image.pixelsWide) / DesignTokens.Size.settingsSidebar
        let tile = DesignTokens.Size.settingsTile
        let tileX = DesignTokens.Settings.rowTextLeading
            - DesignTokens.Settings.rowTileGap - tile
        var top = DesignTokens.Settings.searchToStatus
            + DesignTokens.Settings.statusRowHeight
        var tiles: [TileInk] = []
        for (index, group) in SettingsPane.groups.enumerated() {
            top += index == 0
                ? DesignTokens.Settings.statusToGroup
                : DesignTokens.Settings.groupGap
            for pane in group {
                let tileTop = top + (DesignTokens.Height.settingsRow - tile) / 2
                let tx = Int((tileX * scale).rounded())
                let ty = Int((tileTop * scale).rounded())
                let side = Int((tile * scale).rounded())
                if let ink = measureTile(
                    image,
                    x: tx,
                    y: ty,
                    side: side,
                    whiteGlyph: style == .colour
                ) {
                    let sample = image.colorAt(
                        x: tx + Int((2.5 * scale).rounded()),
                        y: ty + side - Int((2.5 * scale).rounded())
                    )?.usingColorSpace(.sRGB)
                    let background = RGB(
                        Int(((sample?.redComponent ?? 0) * 255).rounded()),
                        Int(((sample?.greenComponent ?? 0) * 255).rounded()),
                        Int(((sample?.blueComponent ?? 0) * 255).rounded())
                    )
                    tiles.append(
                        TileInk(
                            pane: pane,
                            width: ink.width,
                            height: ink.height,
                            tile: CGFloat(side),
                            dx: ink.dx,
                            dy: ink.dy,
                            background: background
                        )
                    )
                }
                top += DesignTokens.Height.settingsRow
            }
        }
        return tiles
    }

    private static func measureTile(
        _ rep: NSBitmapImageRep,
        x tx: Int,
        y ty: Int,
        side: Int,
        whiteGlyph: Bool
    ) -> (width: CGFloat, height: CGFloat, dx: CGFloat, dy: CGFloat)? {
        let inset = max(1, Int(Double(side) * 0.10))
        var x0 = Int.max
        var x1 = -1
        var y0 = Int.max
        var y1 = -1
        for y in (ty + inset)..<(ty + side - inset) {
            for x in (tx + inset)..<(tx + side - inset) {
                guard let colour = rep.colorAt(x: x, y: y)?
                    .usingColorSpace(.deviceRGB)
                else { continue }
                let red = colour.redComponent
                let green = colour.greenComponent
                let blue = colour.blueComponent
                let brightest = max(red, green, blue)
                let darkest = min(red, green, blue)
                let ink = whiteGlyph
                    ? darkest > 0.85
                    : (brightest > 0.42 || (brightest - darkest) > 0.25)
                guard ink else { continue }
                x0 = min(x0, x)
                x1 = max(x1, x)
                y0 = min(y0, y)
                y1 = max(y1, y)
            }
        }
        guard x1 >= 0 else { return nil }
        return (
            width: CGFloat(x1 - x0 + 1),
            height: CGFloat(y1 - y0 + 1),
            dx: CGFloat(x0 + x1) / 2 - (CGFloat(tx) + CGFloat(side - 1) / 2),
            dy: CGFloat(y0 + y1) / 2 - (CGFloat(ty) + CGFloat(side - 1) / 2)
        )
    }

    private static func renderSidebar(
        selection: SettingsPane?,
        daemon: DaemonStatusModel,
        appearanceName: NSAppearance.Name = .darkAqua,
        iconStyle: SettingsIconStyle = .colour
    ) -> NSBitmapImageRep? {
        let appearance = NSAppearance(named: appearanceName)
        let previous = NSApp.appearance
        NSApp.appearance = appearance
        defer { NSApp.appearance = previous }
        let view = NSHostingView(
            rootView: SettingsSidebar(
                selection: .constant(selection),
                groups: SettingsPane.groups,
                showsStatus: true,
                daemon: daemon
            )
            .environment(\.settingsIconStyle, iconStyle)
        )
        view.frame = NSRect(
            x: 0,
            y: 0,
            width: DesignTokens.Size.settingsSidebar,
            height: 480
        )
        view.appearance = appearance
        let window = NSWindow(
            contentRect: view.bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            window.contentView = nil
            window.close()
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        window.contentView = nil
        window.close()
        return rep
    }

    private static func sourceChecks(_ check: (String, Bool) -> Void) {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("DaVinciKit/Settings")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: sources.path)) ?? []
        let split = [
            "SettingsShell.swift", "SettingsComponents.swift",
            "SettingsGeneralPane.swift", "SettingsInterfacePane.swift",
            "SettingsTerminalPane.swift",
            "SettingsShortcutsPane.swift", "SettingsNotificationsPane.swift",
            "SettingsRemoteHostsPane.swift", "SettingsDeveloperPane.swift",
            "SettingsServerPane.swift",
        ]
        check(
            "settings source: the monolith is split into pane files",
            !names.contains("SettingsPanes.swift")
                && split.allSatisfy { names.contains($0) }
        )

        func source(_ name: String) -> String {
            (try? String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let text = names
            .filter { $0.hasSuffix(".swift") }
            .compactMap { try? String(contentsOf: sources.appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n")
        let shell = source("SettingsShell.swift")
        let view = source("SettingsView.swift")
        check(
            "settings source: the tiles use the two icon-style ramps and no composed art",
            text.contains("LinearGradient(")
                && shell.contains("tileTop(")
                && shell.contains("tileDarkTop")
                && !shell.contains("interfaceWindow")
                && !shell.contains("terminalPrompt")
                && !text.contains("Always Light")
                && !text.contains("Always Dark")
                && !text.contains("Use System")
                && !text.contains("Translucent panes")
        )
        let kit = source("SettingsKit.swift")
        check(
            "settings source: only the chevron is a navigation control",
            kit.contains("SettingsChevronButton(")
                && kit.contains("accessibilityLabel(\"Open \\(title)\")")
                && !kit.contains("SettingsRowButtonStyle")
                && !kit.contains("contentShape(Rectangle())")
        )
        let shortcuts = source("SettingsShortcutsPane.swift")
        check(
            "settings source: the Shortcuts recorder, message and conflict are native",
            shortcuts.contains("recorderRadius")
                && shortcuts.contains("invalidChordMessage")
                && shortcuts.contains("NSAlert()")
                && shortcuts.contains("beginSheetModal(for: window")
                && shortcuts.contains("ShortcutConflictResolution.apply")
        )
        check(
            "settings source: the shell removes the sidebar toggle",
            view.contains("toolbar(removing: .sidebarToggle)")
                && shell.contains("surface.selection")
                && shell.contains(".focusEffectDisabled()")
                && shell.contains("SidebarMaterial()")
        )
        check(
            "settings source: the search is one native search field",
            text.contains("SettingsSearchField")
                && shell.contains("placeholderString = placeholder")
                && !shell.contains("Capsule().fill(surface.searchField)")
                && shell.contains("keyboardShortcut(\"f\", modifiers: .command)")
        )
        check(
            "settings source: the sidebar has no hover fill",
            !shell.contains(".onHover")
                && !shell.contains("showsHover")
                && !shell.contains("surface.hover")
        )
        check(
            "settings source: every tile reads at one optical size",
            SettingsPane.allCases.allSatisfy { $0.tileSymbolScale > 0 }
                && shell.contains("pane.tileSymbolScale")
                && shell.contains("tileStrokeAlpha")
        )
        check(
            "settings source: Back and Forward sit in the navigation toolbar",
            !text.contains("SettingsDetailHeader")
                && view.contains("ToolbarItem(placement: .navigation)")
                && view.contains(".controlGroupStyle(.navigation)")
                && view.contains("keyboardShortcut(\"[\"")
                && view.contains("keyboardShortcut(\"]\"")
        )
        check(
            "settings source: the pane title is shown once",
            view.components(separatedBy: ".navigationTitle(").count == 2
                && !view.contains("SettingsDetailHeader")
                && !text.contains("detail header")
        )
        check(
            "settings source: the appearance control lives in Interface alone",
            source("SettingsInterfacePane.swift").contains("commitAppearance")
                && source("SettingsInterfacePane.swift").contains("InterfaceTileArt")
                && !source("SettingsInterfacePane.swift").contains("ThemeImporter")
                && !source("SettingsInterfacePane.swift").contains("Import Theme")
        )
        check(
            "settings appearance: the labels are Light, Dark and System",
            AppearanceMode.allCases.map(\.settingsTitle) == ["System", "Light", "Dark"]
                && AppearanceMode.system.rawValue == "system"
                && source("SettingsInterfacePane.swift").contains("AppearanceMode.system.settingsTitle")
                && !source("SettingsPane.swift").contains("\"Auto\"")
        )
        check(
            "settings source: no section heading repeats its pane title",
            !source("SettingsRemoteHostsPane.swift").contains("Text(\"Remote Hosts\")")
                && source("SettingsRemoteHostsPane.swift").contains("SettingsSection(")
                && source("SettingsRemoteHostsPane.swift").contains("\"SSH\"")
                && !source("SettingsDeveloperPane.swift").contains("Text(\"Developer\")")
                && source("SettingsDeveloperPane.swift").contains("SettingsSection(\"Developer Mode\")")
        )
        check(
            "settings source: the native list selection is not drawn twice",
            !shell.contains(".listRowBackground(")
        )
    }

    private static func shellKitChecks(_ check: (String, Bool) -> Void) {
        let dark = DesignTokens.Settings.Surface.resolve(.content, dark: true)
            .usingColorSpace(.sRGB)
        let card = DesignTokens.Settings.Surface.resolve(.card, dark: true)
            .usingColorSpace(.sRGB)
        let sidebar = DesignTokens.Settings.Surface.resolve(.sidebar, dark: true)
            .usingColorSpace(.sRGB)
        check(
            "settings surface: the dark content, sidebar and card are ordered",
            dark != nil && card != nil && sidebar != nil
                && card!.redComponent > sidebar!.redComponent
                && sidebar!.redComponent > dark!.redComponent
        )
        func near(_ color: NSColor?, _ value: CGFloat) -> Bool {
            guard let color = color?.usingColorSpace(.sRGB) else { return false }
            return abs(color.redComponent - value) <= 0.012
                && abs(color.greenComponent - value) <= 0.012
                && abs(color.blueComponent - value) <= 0.012
        }
        check(
            "settings surface: dark resolves the sampled content, sidebar and card",
            near(dark, 14.0 / 255)
                && near(sidebar, 18.0 / 255)
                && near(card, 21.0 / 255)
        )
        check(
            "settings surface: the search field resolves the sampled fill",
            near(DesignTokens.Settings.Surface.resolve(.searchField, dark: true), 31.0 / 255)
        )
        check(
            "settings surface: the selection is a quiet overlay, never the accent",
            DesignTokens.Settings.Surface.resolve(.selection, dark: true)
                .alphaComponent < 0.2
                && DesignTokens.Settings.Surface.resolve(.hover, dark: true)
                    .alphaComponent < DesignTokens.Settings.Surface.resolve(.selection, dark: true)
                        .alphaComponent
        )
        let interfaceTile = SettingsPane(rawValue: "interface")
        let terminalTile = SettingsPane(rawValue: "terminal")
        check(
            "settings tiles: Interface is indigo and Terminal is graphite",
            interfaceTile?.tileStyle == .system(DesignTokens.Color.settingsTileIndigo)
                && terminalTile?.tileStyle == .graphite
        )
        let neutral = DesignTokens.Settings.Surface.resolve(.content, dark: true, tinted: false)
            .usingColorSpace(.sRGB)
        check(
            "settings surface: tinting off leaves the palette for the system base",
            neutral != nil && dark != nil
                && abs(neutral!.redComponent - dark!.redComponent) > 0.02
        )
        let names = (try? FileManager.default.contentsOfDirectory(
            atPath: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("DaVinciKit/Settings").path
        )) ?? []
        check(
            "settings kit: the component file and the surface file exist",
            names.contains("SettingsKit.swift") && names.contains("SettingsSurface.swift")
        )
        var history = SettingsNavigationHistory(current: .general)
        history.visit(
            SettingsLocation(
                pane: .general,
                subpageID: "Configuration File",
                subpageTitle: "Configuration File"
            )
        )
        let location = history.goBackLocation()
        check(
            "settings history: a sub-page joins Back and Forward",
            location?.pane == .general
                && location?.subpageID == nil
                && history.canGoForward
                && history.goForwardLocation()?.subpageID == "Configuration File"
        )
    }

    private static func historyChecks(_ check: (String, Bool) -> Void) {
        var history = SettingsNavigationHistory(current: .general)
        history.visit(.terminal)
        history.visit(.interface)
        let afterVisit = history.current == .interface
            && history.canGoBack
            && !history.canGoForward
        let back = history.goBack()
        let afterBack = back == .terminal
            && history.current == .terminal
            && history.canGoForward
        let forward = history.goForward()
        let afterForward = forward == .interface
            && history.current == .interface
            && history.canGoBack
        check(
            "settings history: visits fill Back and Forward moves between them",
            afterVisit && afterBack && afterForward
        )
        history.visit(.shortcuts)
        check(
            "settings history: a new visit clears Forward",
            history.current == .shortcuts
                && !history.canGoForward
                && history.canGoBack
        )
        var empty = SettingsNavigationHistory(current: .general)
        check(
            "settings history: a fresh window has nowhere to go",
            !empty.canGoBack
                && !empty.canGoForward
                && empty.goBack() == nil
                && empty.goForward() == nil
        )
    }

    private static func sidebarStatusChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings server row: the four live states have labels",
            DaemonSidebarState.running.label == "Running"
                && DaemonSidebarState.starting.label == "Starting\u{2026}"
                && DaemonSidebarState.notRunning.label == "Not running"
                && DaemonSidebarState.versionMismatch.label == "Version mismatch"
        )
        let json = """
        {"daemon_id":"0123456789abcdeffedcba9876543210","pid":4242,
         "started_wall_ms":1700000000000,"started_mono_ms":1000,
         "crash_recovered":true,"phase":"running","clients":2,"panes":3,
         "log_failures":0}
        """
        withTemporaryConfig { config in
            let runtime = config.deletingLastPathComponent()
                .appendingPathComponent("run", isDirectory: true)
            try? FileManager.default.createDirectory(
                at: runtime,
                withIntermediateDirectories: true
            )
            let socket = runtime.appendingPathComponent("davincid.sock")
            let status = runtime.appendingPathComponent("davincid.status.json")
            let model = DaemonStatusModel(socketPath: socket.path)

            model.refresh()
            _ = waitUntil(2) { model.checkedAt != nil }
            let notRunning = model.sidebarState

            FileManager.default.createFile(atPath: socket.path, contents: Data())
            model.refresh()
            _ = waitUntil(2) { model.socketExists }
            let starting = model.sidebarState

            write(json, to: status)
            model.refresh()
            _ = waitUntil(2) { model.status != nil }
            let running = model.sidebarState

            write("not json", to: status)
            model.refresh()
            _ = waitUntil(2) { model.statusExists && model.status == nil }
            let mismatch = model.sidebarState

            check(
                "settings server row: the state follows the socket and status file",
                notRunning == .notRunning
                    && starting == .starting
                    && running == .running
                    && mismatch == .versionMismatch
            )
        }
    }

    private static func searchFilterChecks(_ check: (String, Bool) -> Void) {
        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)
            let font = SettingsView.visibleSections(matching: "monospaced", model: model)
                .flatMap { $0 }
            let identity = SettingsView.visibleSections(matching: "identity", model: model)
                .flatMap { $0 }
            let none = SettingsView.visibleSections(matching: "no such setting", model: model)
            check(
                "settings search: the visible rows follow the query",
                font == [.terminal]
                    && identity == [.machines]
                    && none.isEmpty
                    && SettingsView.visibleSections(matching: "", model: model)
                        == SettingsPane.groups
            )
        }
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("DaVinciKit/Settings")
        func source(_ name: String) -> String {
            (try? String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        check(
            "settings search: both fields take the one large search height",
            source("SettingsShell.swift").contains(".controlSize(.large)")
                && source("SettingsShell.swift").contains("searchFieldHeight")
                && source("SettingsComponents.swift").contains("showsFilterChrome: true")
                && source("SettingsComponents.swift").contains("GeometryReader")
                && source("SettingsKit.swift").contains("} footer: {")
        )
        check(
            "settings search: the filter ring is graphite and follows editing",
            source("SettingsShell.swift").contains("controlTextDidBeginEditing")
                && source("SettingsShell.swift").contains("controlTextDidEndEditing")
                && source("SettingsShell.swift").contains("filterFocusRingAlpha")
                && source("SettingsShell.swift").contains("DesignTokens.Settings.controlTint")
                && !source("SettingsShell.swift").contains(".accentColor")
        )
    }

    private static func terminalCatalogChecks(_ check: (String, Bool) -> Void) {
        let none = TerminalFontCatalog.choices(installed: [], current: "")
        check(
            "settings terminal: with nothing installed only the system face is offered",
            none == [TerminalFontCatalog.system] && TerminalFontCatalog.system.family.isEmpty
        )
        let listed = TerminalFontCatalog.choices(
            installed: ["Zed Mono", "Fira Code", "Menlo", "Fira Code"],
            current: ""
        )
        check(
            "settings terminal: every installed fixed-pitch family is offered once, sorted",
            listed.map(\.family) == ["Fira Code", "Menlo", "", "Zed Mono"]
        )
        let missing = TerminalFontCatalog.choices(installed: ["Menlo"], current: "Iosevka")
        check(
            "settings terminal: a missing current family stays selectable last",
            missing.last?.family == "Iosevka"
                && missing.last?.isExtra == true
                && missing.dropLast().allSatisfy { !$0.isExtra }
        )
        let fonts = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("third_party/fonts/jetbrains-mono")
        let fontURLs = (try? FileManager.default.contentsOfDirectory(
            at: fonts,
            includingPropertiesForKeys: nil
        ))?.filter { $0.pathExtension == "ttf" } ?? []
        let registered = fontURLs.allSatisfy {
            CTFontManagerRegisterFontsForURL($0 as CFURL, .process, nil)
        }
        let jetBrains = TerminalFont(family: "JetBrains Mono", size: 12)
        for choice in TerminalFontCatalog.installedChoices() where !choice.family.isEmpty {
            let font = TerminalFont(family: choice.family, size: 12)
            check(
                "settings terminal: listed family \(choice.name) resolves to itself and is fixed pitch",
                (CTFontCopyFamilyName(font.regular) as String) == choice.family
                    && (font.regular as NSFont).isFixedPitch
            )
        }

        check(
            "settings terminal: the bundled JetBrains Mono faces resolve and are fixed pitch",
            fontURLs.count == 4
                && FileManager.default.fileExists(
                    atPath: fonts.appendingPathComponent("OFL.txt").path
                )
                && registered
                && (CTFontCopyFamilyName(jetBrains.regular) as String) == "JetBrains Mono"
                && (jetBrains.regular as NSFont).isFixedPitch
        )

        let pane = (try? String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("DaVinciKit/Settings/SettingsTerminalPane.swift"),
            encoding: .utf8
        )) ?? ""
        let contrastEdges = pane.components(separatedBy: "if contrast == .increased").count - 1
        let boxes = pane.components(separatedBy: ".modifier(PopUpBox())").count - 1
        check(
            "settings terminal: the four pop-ups share one box whose edge shows only under Increase Contrast",
            contrastEdges == 1 && boxes == 4
        )
        check(
            "settings terminal: Weight is a pop-up of the family's weights, not a read-only field",
            pane.contains("selection: weightBinding")
                && pane.contains("TerminalFontFaces.weights(in:")
                && !pane.contains("TerminalValueField")
        )
        check(
            "settings terminal: Font style lists the family's faces by PostScript name",
            pane.contains("values: terminalFont.faces.map(\\.postScriptName)")
                && !pane.contains("addItems(withTitles:")
        )
        check(
            "settings terminal: the preview draws the faces a pane draws",
            pane.contains("Font(faces.regular)")
                && pane.contains("Font(faces.bold)")
                && pane.contains("Font(faces.italic)")
                && !pane.contains(".custom(")
        )
        check(
            "settings terminal: the font panel and Choose button are gone",
            !pane.contains("Choose…")
                && !pane.contains("FixedPitchFontPanel")
                && !pane.contains("NSFontPanel")
        )
    }

    /// The Terminal pane's new settings: every key parses, the old blink
    /// boolean still loads, and each control writes the key it shows.
    private static func terminalSettingsChecks(_ check: (String, Bool) -> Void) {
        let text = """
        terminal.font.style = "Menlo-Regular"
        terminal.font.lineHeight = 25
        terminal.cursor.style = "bar"
        terminal.cursor.blink = "slow"
        terminal.cursor.forceStyle = true
        terminal.colors.minimumContrast = true
        terminal.colors.displayP3 = true

        """
        let parsed = try? ConfigLoader.parse(Data(text.utf8))
        check(
            "settings terminal: every new key parses",
            parsed?.terminalFontStyle == "Menlo-Regular"
                && parsed?.terminalFontLineHeight == 25
                && parsed?.cursorStyle == .bar
                && parsed?.cursorBlinkSpeed == .slow
                && parsed?.cursorForceStyle == true
                && parsed?.minimumTextContrast == true
                && parsed?.displayP3 == true
        )

        let oldBlink = try? ConfigLoader.parse(Data("terminal.cursor.blink = false\n".utf8))
        let oldTrue = try? ConfigLoader.parse(Data("terminal.cursor.blink = true\n".utf8))
        check(
            "settings terminal: the old blink boolean still loads",
            oldBlink?.cursorBlinkSpeed == .off
                && oldTrue?.cursorBlinkSpeed == .normal
                && AppConfig.default.cursorBlinkSpeed == .normal
                && AppConfig.default.cursorStyle == .block
                && AppConfig.default.terminalFontLineHeight == 0
                && AppConfig.default.terminalFontStyle.isEmpty
        )

        check(
            "settings terminal: invalid values are rejected",
            (try? ConfigLoader.parse(Data("terminal.cursor.style = \"wave\"\n".utf8))) == nil
                && (try? ConfigLoader.parse(Data("terminal.cursor.blink = \"medium\"\n".utf8))) == nil
                && (try? ConfigLoader.parse(Data("terminal.font.lineHeight = 101\n".utf8))) == nil
        )

        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)
            model.fontStyle = "Menlo-Regular"
            model.commitFontStyle()
            _ = waitUntil(2) { !model.isSaving }
            model.fontLineHeight = 20
            model.commitFontLineHeight()
            _ = waitUntil(2) { !model.isSaving }
            model.cursorStyle = .underline
            model.commitCursorStyle()
            _ = waitUntil(2) { !model.isSaving }
            model.cursorBlinkSpeed = .fast
            model.commitCursorBlinkSpeed()
            _ = waitUntil(2) { !model.isSaving }
            model.cursorForceStyle = true
            model.commit(.forceCursorStyle)
            _ = waitUntil(2) { !model.isSaving }
            model.minimumContrast = true
            model.commit(.minimumContrast)
            _ = waitUntil(2) { !model.isSaving }
            model.displayP3 = true
            model.commit(.displayP3)
            _ = waitUntil(2) { !model.isSaving }

            if let data = try? Data(contentsOf: url),
               let final = try? ConfigLoader.parse(data) {
                check(
                    "settings terminal: the controls write their keys",
                    final.terminalFontStyle == "Menlo-Regular"
                        && final.terminalFontLineHeight == 20
                        && final.cursorStyle == .underline
                        && final.cursorBlinkSpeed == .fast
                        && final.cursorForceStyle
                        && final.minimumTextContrast
                        && final.displayP3
                )
            } else {
                check("settings terminal: the controls write their keys", false)
            }

            model.fontLineHeight = 400
            model.commitFontLineHeight()
            check(
                "settings terminal: an out-of-range line height is reverted",
                model.saveError != nil && model.fontLineHeight == 20
            )
        }
        cursorPreviewChecks(check)
    }

    /// The Cursor preview draws the pane's own cursor: one shared geometry
    /// rule, the configured theme's palette and the Cursor colour mode.
    private static func cursorPreviewChecks(_ check: (String, Bool) -> Void) {
        let font = TerminalFont(
            family: "Menlo",
            size: 13,
            weight: .automatic,
            face: "",
            lineHeightPercent: 0
        )
        let metrics = TerminalMetrics(font: font, displayScale: 2)
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 40)
        let cell = metrics.cellRect(column: 1, row: 0, in: bounds)
        let renderer = CoreTextTerminalRenderer(
            font: font,
            palette: .reference,
            displayScale: 2
        )
        let shapes: [CursorShape] = [.block, .bar, .underline, .hollowBlock]
        var geometryMatches = true
        var flagsMatch = true
        for shape in shapes {
            let frame = TerminalFrame(
                columns: 4,
                rows: 1,
                screenRows: [TerminalRow(text: "a")],
                cursor: TerminalCursor(column: 1, row: 0, shape: shape)
            )
            guard let plan = renderer.plan(frame, in: bounds).cursor else {
                geometryMatches = false
                flagsMatch = false
                continue
            }
            let rect = TerminalCursorGeometry.rect(for: shape, cell: cell, metrics: metrics)
            geometryMatches = geometryMatches
                && plan.rect == rect
                && plan.widthCells == rect.width / metrics.cellWidth
                && plan.heightCells == rect.height / metrics.cellHeight
            flagsMatch = flagsMatch
                && plan.stroked == TerminalCursorGeometry.isStroked(shape)
                && plan.placement == TerminalCursorGeometry.placement(for: shape)
        }
        check(
            "settings terminal: the preview and the renderer share one cursor rect",
            geometryMatches
        )
        check(
            "settings terminal: the shared cursor rule owns the stroke and placement",
            flagsMatch
        )
        check(
            "settings terminal: a block is the whole square cell",
            TerminalCursorGeometry.rect(for: .block, cell: cell, metrics: metrics) == cell
        )
        let rendererSource = (try? String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("TerminalView/CoreTextTerminalRenderer.swift"),
            encoding: .utf8
        )) ?? ""
        check(
            "settings terminal: the renderer calls the shared cursor geometry",
            rendererSource.contains("TerminalCursorGeometry.rect(for: cursor.shape")
        )

        let dark = TerminalThemeSelection.palette(for: .dark)
        let light = TerminalThemeSelection.palette(for: .light)
        check(
            "settings terminal: the preview cursor is the theme foreground on Text",
            CursorPreview.resolvedCursorColor(.text, in: dark) == dark.foreground
                && CursorPreview.resolvedCursorColor(.text, in: light) == light.foreground
        )
        check(
            "settings terminal: the preview cursor is the theme cursor on Accent",
            CursorPreview.resolvedCursorColor(.accent, in: dark) == dark.cursor
                && CursorPreview.resolvedCursorColor(.accent, in: light) == light.cursor
        )

        let previousLight = TerminalThemeSelection.lightName
        let previousDark = TerminalThemeSelection.darkName
        let previousCustom = TerminalThemeSelection.customThemes
        defer {
            _ = TerminalThemeSelection.configure(
                lightName: previousLight,
                darkName: previousDark,
                customThemes: previousCustom
            )
        }
        _ = TerminalThemeSelection.configure(
            lightName: previousLight,
            darkName: "Rain Barrel",
            customThemes: previousCustom
        )
        check(
            "settings terminal: the cursor preview follows the configured theme",
            TerminalThemeSelection.definition(for: .dark).name == "Rain Barrel"
                && CursorPreview.palette(for: .dark).background
                    == TerminalThemeSelection.palette(for: .dark).background
                && CursorPreview.palette(for: .dark).foreground
                    == TerminalThemeSelection.palette(for: .dark).foreground
                && CursorPreview.palette(for: .light).background == light.background
        )

        guard let (shot, preview) = renderCursorPreview(cursorColor: .text, style: .block) else {
            check("settings terminal: the cursor preview renders for the pixel check", false)
            return
        }
        let previewMetrics = TerminalMetrics(font: preview.font, displayScale: 2)
        let expected = CursorPreview.resolvedCursorColor(.text, in: TerminalThemeSelection.palette(for: .dark))
        let target = RGB(
            Int((expected.red * 255).rounded()),
            Int((expected.green * 255).rounded()),
            Int((expected.blue * 255).rounded())
        )
        let pixelScale: CGFloat = 2
        let cursorX = (DesignTokens.SettingsTerminal.cursorPreviewPadding
            + CGFloat(CursorPreview.promptCells) * previewMetrics.cellWidth) * pixelScale
        var minX = Int.max
        var maxX = Int.min
        var minY = Int.max
        var maxY = Int.min
        var promptPixels = 0
        var cursorPixels = 0
        for y in 0..<shot.height {
            for x in 0..<shot.width {
                guard shot[x, y].distance(to: target) <= 4 else { continue }
                if CGFloat(x) < cursorX - 3 {
                    promptPixels += 1
                    continue
                }
                cursorPixels += 1
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        check(
            "settings terminal: the preview draws a prompt and a cursor",
            promptPixels > 0 && cursorPixels > 0
        )
        guard cursorPixels > 0 else { return }
        let cursorWidth = CGFloat(maxX - minX + 1)
        let cursorHeight = CGFloat(maxY - minY + 1)
        check(
            "settings terminal: the preview block fills one cell",
            abs(cursorWidth - previewMetrics.cellWidth * pixelScale) <= 1
                && abs(cursorHeight - previewMetrics.cellHeight * pixelScale) <= 1
        )
        check(
            "settings terminal: the preview cursor sits in cell sixteen",
            abs(CGFloat(minX) - cursorX) <= 1
        )
        let corners = [(minX, minY), (maxX, minY), (minX, maxY), (maxX, maxY)]
        check(
            "settings terminal: the preview block keeps square corners",
            corners.allSatisfy { shot[$0.0, $0.1].distance(to: target) <= 4 }
        )
        check(
            "settings terminal: the preview cursor is the theme foreground",
            shot[(minX + maxX) / 2, (minY + maxY) / 2].distance(to: target) <= 3
        )
    }

    private static func renderCursorPreview(
        cursorColor: CursorColorMode,
        style: TerminalCursorStyle
    ) -> (shot: Shot, preview: CursorPreview)? {
        let preview = CursorPreview(
            family: AppConfig.default.terminalFontFamily,
            fontStyle: "",
            size: AppConfig.default.terminalFontSize,
            weight: AppConfig.default.terminalFontWeight,
            lineHeight: 0,
            cursorColor: cursorColor,
            style: style,
            speed: .off
        )
        let metrics = TerminalMetrics(font: preview.font, displayScale: 2)
        let view = NSHostingView(
            rootView: preview
                .environment(\.settingsSurface, SettingsSurface(dark: true))
                .environment(\.displayScale, 2)
        )
        view.frame = NSRect(
            x: 0,
            y: 0,
            width: 320,
            height: DesignTokens.SettingsTerminal.cursorPreviewPadding * 2 + metrics.cellHeight
        )
        let previousScale = DesignRenderChecks.scale
        DesignRenderChecks.scale = 2
        defer { DesignRenderChecks.scale = previousScale }
        return (DesignRenderChecks.snapshot(view, appearance: .dark), preview)
    }

    private static func paneMaterialChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings interface: Reduce Transparency forces Paper",
            PaneMaterialAvailability.effective(.glass, reduceTransparency: true) == .paper
                && PaneMaterialAvailability.effective(.glass, reduceTransparency: false) == .glass
                && PaneMaterialAvailability.effective(.paper, reduceTransparency: false) == .paper
                && !PaneMaterialAvailability.isEnabled(reduceTransparency: true)
                && PaneMaterialAvailability.isEnabled(reduceTransparency: false)
        )
        check(
            "settings interface: Glass, focus and header controls are the defaults",
            AppConfig.default.paneMaterial == .glass
                && AppConfig.default.paneTranslucent
                && AppConfig.default.paneHeaderControls == .focused
                && AppConfig.default.tintWithTheme
                && AppConfig.default.paneSpacing == .comfortable
                && AppConfig.default.paneDimAmount == Double(DesignTokens.Focus.inactiveDim)
        )
        check(
            "settings interface: the glass and paper values are the file vocabulary",
            PaneMaterial.allCases.map(\.rawValue) == ["glass", "paper"]
                && PaneHeaderControls.allCases.map(\.rawValue) == ["focused", "always"]
        )
        check(
            "settings interface: compact spacing is flush with one compact divider",
            PaneSpacing.allCases.map(\.rawValue) == ["comfortable", "compact"]
                && PaneSpacing.comfortable.gap == DesignTokens.Space.paneGap
                && PaneSpacing.compact.gap == DesignTokens.Space.paneGapCompact
                && DesignTokens.Space.paneGapCompact == 0
                && DesignTokens.Line.compactDivider == 1
        )
        check(
            "settings interface: an invalid material is rejected on its line",
            parseError("pane.material = \"clear\"\n")?.line == 1
        )
        check(
            "settings interface: an invalid header mode is rejected on its line",
            parseError("appearance = \"system\"\npane.headerControls = \"hover\"\n")?.line == 2
        )
        check(
            "settings interface: an invalid spacing is rejected on its line",
            parseError("pane.spacing = \"wide\"\n")?.line == 1
        )
        check(
            "settings interface: the dim amount stays inside its range",
            (try? ConfigLoader.parse(Data("pane.dimAmount = 0.4\n".utf8)))?.paneDimAmount == 0.4
                && parseError("pane.dimAmount = 0.9\n")?.line == 1
                && parseError("pane.dimAmount = -0.1\n")?.line == 1
        )
    }

    private static func segmentedControlChecks(_ check: (String, Bool) -> Void) {
        let titles = ["Comfortable", "Compact"]
        let symbols = ["square.grid.2x2", "rectangle.split.2x2"]
        var selectedIndex = 0
        let coordinator = SettingsSegmentedControl.Coordinator(
            selectedIndex: Binding(
                get: { selectedIndex },
                set: { selectedIndex = $0 }
            )
        )
        let control = SettingsSegmentedControl.makeControl(
            titles: titles,
            symbols: symbols,
            selectedIndex: 0,
            target: coordinator,
            action: #selector(SettingsSegmentedControl.Coordinator.changed(_:))
        )
        check(
            "settings segmented: the control is the large automatic single-choice picker",
            control.controlSize == .large
                && control.segmentStyle == .automatic
                && control.trackingMode == .selectOne
        )
        let tint = DesignTokens.Settings.controlTint.usingColorSpace(.sRGB)
        let bezel = control.selectedSegmentBezelColor?.usingColorSpace(.sRGB)
        let sameTint: Bool
        if let tint, let bezel {
            sameTint = abs(tint.redComponent - bezel.redComponent) < 0.001
                && abs(tint.greenComponent - bezel.greenComponent) < 0.001
                && abs(tint.blueComponent - bezel.blueComponent) < 0.001
                && abs(tint.alphaComponent - bezel.alphaComponent) < 0.001
        } else {
            sameTint = false
        }
        check(
            "settings segmented: the selection is the graphite control tint",
            sameTint
        )
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            check(
                "settings segmented: the control asks for the capsule border shape",
                control.borderShape == .capsule
            )
        }
        #endif
        check(
            "settings segmented: every segment carries a fixed-size symbol",
            titles.indices.allSatisfy { index in
                control.image(forSegment: index) != nil
                    && control.imageScaling(forSegment: index) == .scaleNone
            }
        )
        control.selectedSegment = 1
        coordinator.changed(control)
        let wroteSecond = selectedIndex == 1
        control.selectedSegment = 0
        coordinator.changed(control)
        check(
            "settings segmented: a selection writes the binding",
            wroteSecond && selectedIndex == 0
        )
        if let render = renderSpacingControl() {
            let bounds = render.bounds
            var minX = bounds.width
            var maxX = -1
            var minY = bounds.height
            var maxY = -1
            for y in 0..<render.bounds.height {
                for x in 0..<bounds.width {
                    guard let colour = render.bitmapImageRep.colorAt(x: x, y: y),
                          colour.alphaComponent > 0.5 else { continue }
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
            let height = CGFloat(maxY - minY + 1) / bounds.scale
            check(
                "settings segmented: the track is 28 pt tall",
                abs(height - 28) <= 1
            )
            let inset = Int((bounds.scale * 1).rounded())
            let column = minX + inset
            var columnMin = render.bounds.height
            var columnMax = -1
            if column <= maxX {
                for y in minY...maxY {
                    guard let colour = render.bitmapImageRep.colorAt(x: column, y: y),
                          colour.alphaComponent > 0.5 else { continue }
                    columnMin = min(columnMin, y)
                    columnMax = max(columnMax, y)
                }
            }
            let columnHeight = CGFloat(max(0, columnMax - columnMin + 1))
            let fullHeight = CGFloat(maxY - minY + 1)
            // AppKit resolves the large automatic segmented control to the
            // grouped form's rounded track on this macOS, so the ends carry
            // the system's rounded corners rather than a full capsule. The
            // check still rejects square ends: a straight edge keeps the full
            // height one point in, while a rounded end loses at least a fifth.
            check(
                "settings segmented: both ends of the track are rounded",
                columnMax >= columnMin && columnHeight <= fullHeight * 0.85
            )
        } else {
            check("settings segmented: the track is 28 pt tall", false)
            check("settings segmented: both ends of the track are rounded", false)
        }
    }

    /// Draws the Pane spacing picker the way the Interface pane composes it,
    /// so the render checks exercise the SwiftUI control size too.
    private static func renderSpacingControl() -> (bitmapImageRep: NSBitmapImageRep, bounds: (width: Int, height: Int, scale: CGFloat))? {
        let appearance = NSAppearance(named: .darkAqua)
        let previous = NSApp.appearance
        NSApp.appearance = appearance
        defer { NSApp.appearance = previous }
        let view = NSHostingView(
            rootView: SettingsIconSegmented<PaneSpacing>(
                selection: .constant(.comfortable),
                options: [
                    .init(value: .comfortable, title: "Comfortable", symbol: "square.grid.2x2"),
                    .init(value: .compact, title: "Compact", symbol: "rectangle.split.2x2"),
                ]
            )
            .fixedSize()
            .padding(DesignTokens.Space.m)
        )
        view.frame = NSRect(x: 0, y: 0, width: 320, height: 80)
        view.appearance = appearance
        let window = NSWindow(
            contentRect: view.bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        defer {
            window.contentView = nil
            window.close()
        }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        return (rep, (rep.pixelsWide, rep.pixelsHigh, max(scale, 1)))
    }

    private static func shortcutDisplayChecks(_ check: (String, Bool) -> Void) {
        func shortcutSource() -> String {
            let directory = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("DaVinciKit/Settings")
            return (try? String(
                contentsOf: directory.appendingPathComponent("SettingsShortcutsPane.swift"),
                encoding: .utf8
            )) ?? ""
        }
        check(
            "settings shortcuts: an unbound action asks to record",
            ShortcutRecorderDisplay.title(for: nil, isRecording: false) == "Record Shortcut"
        )
        check(
            "settings shortcuts: a recording field shows the held modifiers instead",
            ShortcutRecorderDisplay.title(for: nil, isRecording: true) == ""
                && ShortcutRecorderDisplay.heldModifiers(for: [.shift, .command])
                    == "\u{21E7}\u{2318}"
        )
        let chord = ShortcutBinding([.command, .shift], .d)
        check(
            "settings shortcuts: a bound action shows its glyphs",
            ShortcutRecorderDisplay.title(for: chord, isRecording: false)
                == "\u{21E7} \u{2318} D"
        )

        check(
            "settings shortcuts: the search matches a title",
            ShortcutFilter.matches("Split Right", action: .splitRight, binding: nil)
                && !ShortcutFilter.matches("no such action", action: .splitRight, binding: nil)
        )
        check(
            "settings shortcuts: the search matches a key chord",
            ShortcutFilter.matches("shift", action: .splitRight, binding: chord)
        )

        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)
            check(
                "settings shortcuts: the window search keeps the pane visible",
                ShortcutFilter.matches("Command Palette", model: model)
                    && !ShortcutFilter.matches("no such action", model: model)
            )
            check(
                "settings shortcuts: the empty state appears only when nothing matches",
                !ShortcutsPane.showsNoResults(filter: "   ", model: model)
                    && ShortcutsPane.showsNoResults(filter: "no such action", model: model)
                    && !ShortcutsPane.showsNoResults(filter: "Split Right", model: model)
            )
        }
        let shortcuts = shortcutSource()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        check(
            "settings shortcuts: the empty state is the system search view, no card",
            shortcuts.contains("ContentUnavailableView.search(text: trimmedFilter)")
                && shortcuts.contains("Section( content: { EmptyView() }, header: {")
        )
    }

    private static func roundTripChecks(_ check: (String, Bool) -> Void) {
        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)

            model.paneDimInactive = false
            model.commit(.paneDimInactive)
            _ = waitUntil(2) { !model.isSaving }
            model.paneMaterial = .paper
            model.commitPaneMaterial()
            _ = waitUntil(2) { !model.isSaving }
            model.paneHeaderControls = .always
            model.commitPaneHeaderControls()
            _ = waitUntil(2) { !model.isSaving }
            model.paneSpacing = .compact
            model.commitPaneSpacing()
            _ = waitUntil(2) { !model.isSaving }
            model.paneDimAmount = 0.35
            model.commitPaneDimAmount()
            _ = waitUntil(2) { !model.isSaving }
            model.tintWithTheme = false
            model.commit(.tintWithTheme)
            _ = waitUntil(2) { !model.isSaving }
            model.cursorBlink = false
            model.commit(.cursorBlink)
            _ = waitUntil(2) { !model.isSaving }
            model.hideMouseWhileTyping = false
            model.commit(.hideMouseWhileTyping)
            _ = waitUntil(2) { !model.isSaving }
            model.cursorColor = .accent
            model.commitCursorColor()
            _ = waitUntil(2) { !model.isSaving }
            model.fontFamily = "Menlo"
            model.commitFontFamily()
            _ = waitUntil(2) { !model.isSaving }
            model.fontSize = 15
            model.commitFontSize()
            _ = waitUntil(2) { !model.isSaving }
            model.appearance = .dark
            model.commitAppearance()
            _ = waitUntil(2) { !model.isSaving }

            guard let data = try? Data(contentsOf: url),
                  let final = try? ConfigLoader.parse(data)
            else {
                check("settings round trip: the new controls write their keys", false)
                return
            }
            check(
                "settings round trip: the interface toggles write their keys",
                final.paneDimInactive == false
                    && final.paneMaterial == .paper
                    && final.paneHeaderControls == .always
                    && final.paneSpacing == .compact
                    && final.paneDimAmount == 0.35
                    && final.tintWithTheme == false
            )
            check(
                "settings round trip: the cursor controls write their keys",
                final.cursorBlink == false
                    && final.hideMouseWhileTyping == false
                    && final.cursorColor == .accent
            )
            check(
                "settings round trip: the font and appearance write their keys",
                final.terminalFontFamily == "Menlo"
                    && final.terminalFontSize == 15
                    && final.appearance == .dark
            )

            model.fontFamily = ""
            model.commitFontFamily()
            _ = waitUntil(2) { !model.isSaving }
            guard let empty = try? Data(contentsOf: url),
                  let emptyText = String(data: empty, encoding: .utf8),
                  let emptied = try? ConfigLoader.parse(empty)
            else {
                check("settings round trip: SF Mono writes an empty family", false)
                return
            }
            check(
                "settings round trip: SF Mono writes an empty family",
                emptied.terminalFontFamily.isEmpty
                    && emptyText.contains("terminal.font.family = \"\"")
            )
        }
    }

    private static func migrationChecks(_ check: (String, Bool) -> Void) {
        let oldOn = try? ConfigLoader.parse(Data("pane.translucent = true\n".utf8))
        let oldOff = try? ConfigLoader.parse(Data("pane.translucent = false\n".utf8))
        check(
            "settings migration: pane.translucent maps to glass and paper",
            oldOn?.paneMaterial == .glass
                && oldOff?.paneMaterial == .paper
                && oldOn?.paneTranslucent == true
                && oldOff?.paneTranslucent == false
        )
        let explicit = try? ConfigLoader.parse(
            Data("pane.translucent = true\npane.material = \"paper\"\n".utf8)
        )
        let later = try? ConfigLoader.parse(
            Data("pane.material = \"paper\"\npane.translucent = true\n".utf8)
        )
        check(
            "settings migration: an explicit pane.material wins in either order",
            explicit?.paneMaterial == .paper && later?.paneMaterial == .paper
        )

        let absent = try? ConfigLoader.parse(Data())
        check(
            "settings migration: a file without the key keeps Glass",
            absent?.paneMaterial == .glass
        )
    }

    private static func patchChecks(_ check: (String, Bool) -> Void) {
        let text = """
        # keep this comment
        appearance = "light"
        terminal.font.size = 13
        # and this one

        """
        let patched = ConfigTextPatch.applying(
            [.string("appearance", "dark")],
            to: text
        )
        check(
            "settings patch: an edit keeps comments and other settings",
            patched.contains("# keep this comment")
                && patched.contains("# and this one")
                && patched.contains("terminal.font.size = 13")
                && patched.contains("appearance = \"dark\"")
        )
        check(
            "settings patch: an edit does not duplicate the line",
            patched.components(separatedBy: "appearance =").count == 2
        )

        let added = ConfigTextPatch.applying(
            [.boolean("history.save", false)],
            to: "appearance = \"system\"\n"
        )
        check(
            "settings patch: a missing key is appended",
            added.contains("history.save = false")
        )

        let removed = ConfigTextPatch.applying(
            [ConfigEdit(key: "history.save", value: nil)],
            to: "appearance = \"dark\"\nhistory.save = false\n"
        )
        check(
            "settings patch: a nil edit removes the line",
            !removed.contains("history.save")
                && removed.contains("appearance = \"dark\"")
        )

        let untouched = ConfigTextPatch.applying([], to: text)
        check("settings patch: no edits leave the text alone", untouched == text)
    }

    private static func mergeChecks(_ check: (String, Bool) -> Void) {
        withTemporaryConfig { url in
            write(
                "# a hand comment\nterminal.font.size = 18\n",
                to: url
            )
            let result = ConfigWriter.write([.string("appearance", "dark")], to: url)
            guard case .success = result,
                  let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8),
                  let config = try? ConfigLoader.parse(data),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue
            else {
                check("settings merge: a UI edit keeps a hand edit", false)
                return
            }
            check(
                "settings merge: a UI edit keeps a hand edit",
                config.terminalFontSize == 18
                    && config.appearance == .dark
                    && text.contains("# a hand comment")
            )
            check("settings merge: a UI save is private", mode == 0o600)
        }

        withTemporaryConfig { url in
            _ = ConfigWriter.write([.string("appearance", "dark")], to: url)
            // A whole-file save from another editor keeps the setting it did
            // not touch.
            write("appearance = \"dark\"\nterminal.font.size = 15\n", to: url)
            guard let data = try? Data(contentsOf: url),
                  let config = try? ConfigLoader.parse(data)
            else {
                check("settings merge: a hand edit keeps a UI edit", false)
                return
            }
            check(
                "settings merge: a hand edit keeps a UI edit",
                config.appearance == .dark && config.terminalFontSize == 15
            )
        }

        withTemporaryConfig { url in
            let original = Data("appearance = \"purple\"\n".utf8)
            try? original.write(to: url)
            let result = ConfigWriter.write([.number("terminal.font.size", 16)], to: url)
            let after = try? Data(contentsOf: url)
            if case .failure(let error) = result {
                check(
                    "settings merge: a broken hand edit is left alone",
                    after == original
                        && error == .invalid(
                            ConfigError(
                                line: 1,
                                reason: "appearance must be \"system\", \"light\" or \"dark\""
                            )
                        )
                )
            } else {
                check("settings merge: a broken hand edit is left alone", false)
            }
        }

        withTemporaryConfig { url in
            try? FileManager.default.removeItem(at: url)
            let result = ConfigWriter.write([.string("appearance", "dark")], to: url)
            guard case .success = result,
                  let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8),
                  let config = try? ConfigLoader.parse(data)
            else {
                check("settings merge: a save recreates a deleted file", false)
                return
            }
            check(
                "settings merge: a save recreates a deleted file",
                config.appearance == .dark
                    && config.historySave
                    && text.contains("daVinci configuration")
            )
        }

        withTemporaryConfig { url in
            write(
                "shortcut.new-tab = \"cmd+t\"\nshortcut.find = \"cmd+f\"\n",
                to: url
            )
            let result = ConfigWriter.write(
                [.shortcut(.find, ShortcutBinding(.command, .r))],
                to: url
            )
            guard case .success = result,
                  let data = try? Data(contentsOf: url),
                  let config = try? ConfigLoader.parse(data)
            else {
                check("settings merge: one shortcut keeps the rest", false)
                return
            }
            check(
                "settings merge: one shortcut keeps the rest",
                config.shortcuts.binding(for: .newTab) == ShortcutBinding(.command, .t)
                    && config.shortcuts.binding(for: .find) == ShortcutBinding(.command, .r)
            )
        }
    }

    private static func modelChecks(_ check: (String, Bool) -> Void) {
        withTemporaryConfig { url in
            write("appearance = \"light\"\nterminal.font.size = 18\n", to: url)
            guard let config = try? ConfigLoader.parse(Data(contentsOf: url)) else {
                check("settings model: external edits reach untouched fields", false)
                return
            }
            let model = SettingsModel(url: url, config: config)

            // A field the user has typed but not committed is a pending edit;
            // an external change must not replace it.
            model.fontFamily = "Dirty Mono"
            model.paneMaterial = .paper
            write("appearance = \"light\"\nterminal.font.size = 20\n", to: url)
            // Feed the parsed result the way the config watcher would after a
            // hand edit.
            if let next = try? ConfigLoader.parse(Data(contentsOf: url)) {
                model.applyExternal(next)
            }
            check(
                "settings model: external edits reach untouched fields",
                model.fontSize == 20
            )
            check(
                "settings model: an external edit keeps a pending field",
                model.fontFamily == "Dirty Mono" && model.paneMaterial == .paper
            )

            model.appearance = .dark
            model.commitAppearance()
            _ = waitUntil(2) { !model.isSaving }

            guard let data = try? Data(contentsOf: url),
                  let after = try? ConfigLoader.parse(data)
            else {
                check("settings model: a UI edit keeps an external edit", false)
                return
            }
            check(
                "settings model: a UI edit keeps an external edit",
                after.appearance == .dark && after.terminalFontSize == 20
            )

            append("history.save = false\npane.headerControls = \"always\"\n", to: url)
            if let next = try? ConfigLoader.parse(Data(contentsOf: url)) {
                model.applyExternal(next)
            }
            check(
                "settings model: an external edit keeps the UI value",
                model.historySave == false
                    && model.appearance == .dark
                    && model.paneHeaderControls == .always
            )

            model.fontSize = 14
            model.commitFontSize()
            _ = waitUntil(2) { !model.isSaving }
            model.commitFontFamily()
            _ = waitUntil(2) { !model.isSaving }
            model.restoreWindowFrames = false
            model.commitRestoreWindowFrames()
            _ = waitUntil(2) { !model.isSaving }
            if let data = try? Data(contentsOf: url),
               let final = try? ConfigLoader.parse(data) {
                check(
                    "settings model: both edits survive the next save",
                    final.appearance == .dark
                        && final.terminalFontSize == 14
                        && final.terminalFontFamily == "Dirty Mono"
                        && final.historySave == false
                        && final.restoreWindowFrames == false
                        && final.paneHeaderControls == .always
                )
            } else {
                check("settings model: both edits survive the next save", false)
            }
        }

        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)
            model.shortcutText[.newTab] = "cmd+d"
            model.commitShortcut(.newTab)
            _ = waitUntil(1) { !model.isSaving }
            check(
                "settings model: a conflicting shortcut is explained and reverted",
                model.saveError?.contains("conflicts") == true
                    && model.shortcutText[.newTab] == "cmd+n"
            )

            model.fontSize = 100
            model.commitFontSize()
            check(
                "settings model: an out-of-range size is reverted",
                model.saveError != nil && model.fontSize == AppConfig.default.terminalFontSize
            )

            model.historySave = false
            model.commitHistorySave()
            _ = waitUntil(2) { !model.isSaving }
            if let data = try? Data(contentsOf: url),
               let config = try? ConfigLoader.parse(data) {
                check(
                    "settings model: the history switch is written",
                    config.historySave == false
                )
            } else {
                check("settings model: the history switch is written", false)
            }
        }

        let suiteName = "davinci.settings.checks.\(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: suiteName) {
            defaults.removePersistentDomain(forName: suiteName)
            check(
                "settings model: a fresh window opens on General",
                SettingsSelection.restoredPaneName(from: defaults) == "general"
            )
            defaults.set("interface", forKey: SettingsSelection.lastPaneKey)
            check(
                "settings model: the last pane is restored",
                SettingsSelection.restoredPaneName(from: defaults) == "interface"
            )
            defaults.set("themes", forKey: SettingsSelection.lastPaneKey)
            check(
                "settings model: a removed Themes pane restores to Interface",
                SettingsSelection.restoredPaneName(from: defaults) == "interface"
            )
            defaults.set("missing", forKey: SettingsSelection.lastPaneKey)
            check(
                "settings model: a stale pane falls back to General",
                SettingsSelection.restoredPaneName(from: defaults) == "general"
            )
            defaults.removePersistentDomain(forName: suiteName)
        } else {
            check("settings model: a fresh window opens on General", false)
        }
    }

    private static func recorderChecks(_ check: (String, Bool) -> Void) {
        func shortcutSource() -> String {
            let directory = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("DaVinciKit/Settings")
            return (try? String(
                contentsOf: directory.appendingPathComponent("SettingsShortcutsPane.swift"),
                encoding: .utf8
            )) ?? ""
        }
        let field = shortcutSource()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        check(
            "shortcut recorder: the fixed frame wraps the whole field",
            field.contains("ZStack(alignment: .trailing) {")
                && field.contains(
                    "height: DesignTokens.SettingsShortcuts.recorderHeight ) "
                        + ".background(shape.fill(fieldFill))"
                )
                && !field.contains("stopRequests: stopRequests ) .frame(")
                && field.contains(
                    ".padding(.trailing, DesignTokens.SettingsShortcuts.recorderClearHit)"
                )
        )
        let cmdShiftD = ShortcutBinding([.command, .shift], .d)
        check(
            "shortcut recorder: Escape cancels",
            ShortcutRecording.outcome(for: ShortcutBinding([], .escape)) == .cancel
        )
        check(
            "shortcut recorder: Delete clears",
            ShortcutRecording.outcome(for: ShortcutBinding([], .delete)) == .clear
                && ShortcutRecording.outcome(for: ShortcutBinding([], .forwardDelete)) == .clear
        )
        check(
            "shortcut recorder: a chord records",
            ShortcutRecording.outcome(for: cmdShiftD) == .record(cmdShiftD)
        )
        check(
            "shortcut recorder: a bare key or Shift alone is refused",
            ShortcutRecording.outcome(for: ShortcutBinding([], .d)) == .reject
                && ShortcutRecording.outcome(for: ShortcutBinding([.shift], .d)) == .reject
                && ShortcutRecording.outcome(for: nil) == .reject
        )
        check("shortcut recorder: glyph display", cmdShiftD.display == "\u{21E7}\u{2318}D")
        check(
            "shortcut recorder: held modifiers read in menu order",
            ShortcutRecorderDisplay.heldModifiers(for: [.command, .shift]) == "\u{21E7}\u{2318}"
                && ShortcutRecorderDisplay.heldModifiers(for: []) == ""
                && ShortcutRecorderDisplay.heldModifiers(for: [.control]) == "\u{2303}"
        )
        check(
            "shortcut recorder: an invalid chord has our own message",
            !ShortcutRecorderDisplay.invalidChordMessage.isEmpty
                && ShortcutRecording.outcome(for: ShortcutBinding([.shift], .d)) == .reject
        )

        // The conflict sheet's decision, without a window: cancel keeps both
        // actions, accept moves the chord and unbinds the other action.
        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)
            guard let binding = model.defaultShortcut(for: .find) else {
                check("shortcut conflict: a default Find chord exists", false)
                return
            }
            let original = model.currentShortcut(for: .splitDown)
            check(
                "shortcut conflict: the chord starts on Find",
                model.conflict(for: binding) == .action(.find)
            )
            ShortcutConflictResolution.apply(
                accept: false,
                target: .action(.splitDown),
                binding: binding,
                owner: .action(.find),
                model: model,
                store: nil
            )
            check(
                "shortcut conflict: cancel keeps both actions",
                model.currentShortcut(for: .splitDown) == original
                    && model.currentShortcut(for: .find) == binding
            )
            ShortcutConflictResolution.apply(
                accept: true,
                target: .action(.splitDown),
                binding: binding,
                owner: .action(.find),
                model: model,
                store: nil
            )
            _ = waitUntil(2) { !model.isSaving }
            check(
                "shortcut conflict: accept moves the chord",
                model.currentShortcut(for: .splitDown) == binding
                    && model.currentShortcut(for: .find) == nil
            )
        }

        // A recorded chord is written in file form and survives a relaunch:
        // a fresh model built from the reparsed file shows the same binding.
        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)
            model.setShortcut(.splitDown, to: ShortcutBinding([.command, .option], .j))
            _ = waitUntil(2) { !model.isSaving }
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            check("shortcut recorder: file keeps the cmd+key form", text.contains("cmd+opt+j") || text.contains("opt+cmd+j"))
            guard let data = try? Data(contentsOf: url), let reloaded = try? ConfigLoader.parse(data) else {
                check("shortcut recorder: a recorded chord survives relaunch", false)
                return
            }
            let relaunched = SettingsModel(url: url, config: reloaded)
            check(
                "shortcut recorder: a recorded chord survives relaunch",
                relaunched.currentShortcut(for: .splitDown) == ShortcutBinding([.command, .option], .j)
            )

            relaunched.setShortcut(.splitDown, to: nil)
            _ = waitUntil(2) { !relaunched.isSaving }
            let cleared = (try? Data(contentsOf: url)).flatMap { try? ConfigLoader.parse($0) }
            check(
                "shortcut recorder: a cleared chord is saved as none",
                cleared.map { $0.shortcuts.binding(for: .splitDown) == nil } == true
            )

            relaunched.restoreDefaultShortcut(.splitDown)
            _ = waitUntil(2) { !relaunched.isSaving }
            let restored = (try? Data(contentsOf: url)).flatMap { try? ConfigLoader.parse($0) }
            check(
                "shortcut recorder: reset restores the default",
                restored?.shortcuts.binding(for: .splitDown) == ShortcutRegistry.defaults.binding(for: .splitDown)
            )
        }
    }

    private static func machineChecks(_ check: (String, Bool) -> Void) {
        withTemporaryConfig { config in
            let url = config.deletingLastPathComponent().appendingPathComponent("machines.toml")
            guard let first = MachineHost(rawValue: "dev@build.example.com:2222"),
                  let second = MachineHost(rawValue: "ci.example.com"),
                  let idle = MachineHost(rawValue: "idle.example.com")
            else {
                check("settings machines: test hosts parse", false)
                return
            }

            let empty = MachineListModel(url: url)
            empty.reload()
            _ = waitUntil(2) { empty.machines.isEmpty && empty.error == nil }
            check(
                "settings machines: a missing file is the empty state",
                empty.machines.isEmpty
            )

            SavedMachineStore.save(SavedMachine(host: first, identityFile: "/tmp/id_test"), to: url)
            SavedMachineStore.save(SavedMachine(host: second), to: url)
            let populated = MachineListModel(url: url)
            populated.reload()
            _ = waitUntil(2) { populated.machines.count == 2 }
            check(
                "settings machines: saved hosts load in file order",
                populated.machines == [
                    SavedMachine(host: first, identityFile: "/tmp/id_test"),
                    SavedMachine(host: second),
                ]
            )

            let workspace = RecordingRemoteHostWorkspace()
            workspace.remoteMachines = [
                Machine(host: first, state: .connected),
                Machine(host: second, state: .reconnecting(attempt: 2, delayMilliseconds: 500)),
            ]
            populated.workspace = workspace
            populated.refreshStatus()
            check(
                "settings machines: status dots map the live machine states",
                populated.status(for: first) == .connected
                    && populated.status(for: second) == .connecting
                    && populated.status(for: idle) == .idle
            )

            populated.connect(populated.machines[0])
            populated.addRemoteHost(from: nil)
            check(
                "settings machines: connect and add go through the machine controller",
                workspace.connected == [first] && workspace.added == 1
            )

            let removed = MachineListModel.remove(first, from: url)
            let left = SavedMachineStore.load(from: url)
            check(
                "settings machines: remove drops only that host",
                removed && left == [SavedMachine(host: second)]
            )
            check(
                "settings machines: removing a missing host keeps the rest",
                MachineListModel.remove(first, from: url)
                    && SavedMachineStore.load(from: url) == [SavedMachine(host: second)]
            )

            SavedMachineStore.save(SavedMachine(host: first), to: url)
            SavedMachineStore.save(SavedMachine(host: second), to: url)
            let ordered = MachineListModel(url: url)
            ordered.reload()
            _ = waitUntil(2) { ordered.machines.count == 2 }
            ordered.move(second, relativeTo: first, after: false)
            _ = waitUntil(2) {
                SavedMachineStore.load(from: url) == [
                    SavedMachine(host: second), SavedMachine(host: first),
                ]
            }
            check(
                "settings machines: moving a row keeps the new order in machines.toml",
                SavedMachineStore.load(from: url) == [
                    SavedMachine(host: second), SavedMachine(host: first),
                ]
            )

            ordered.update(
                SavedMachine(host: first),
                to: SavedMachine(host: first, identityFile: "/tmp/id_new")
            )
            _ = waitUntil(2) {
                SavedMachineStore.load(from: url) == [
                    SavedMachine(host: second),
                    SavedMachine(host: first, identityFile: "/tmp/id_new"),
                ]
            }
            check(
                "settings machines: an edit keeps its row and writes the new key",
                SavedMachineStore.load(from: url) == [
                    SavedMachine(host: second),
                    SavedMachine(host: first, identityFile: "/tmp/id_new"),
                ]
            )
        }

        check(
            "settings machines: the status labels are the live causes",
            RemoteHostStatus.connected.label == "Connected"
                && RemoteHostStatus.connecting.label == "Connecting\u{2026}"
                && RemoteHostStatus.failed(.network).label == "Couldn't reach the host."
                && RemoteHostStatus.idle.label == "Not connected"
        )
        check(
            "settings machines: a disconnected machine keeps its reason",
            RemoteHostStatus(state: .disconnected(reason: .authentication))
                == .failed(.authentication)
                && RemoteHostStatus(state: .suspended) == .connecting
                && RemoteHostStatus(state: nil) == .idle
        )
        check(
            "settings machines: the agent environment follows the choice",
            SSHAgentEnvironment.environment(
                ["SSH_AUTH_SOCK": "/tmp/system.sock", "PATH": "/usr/bin"],
                choice: .system,
                socket: "/tmp/custom.sock",
                systemValue: "/tmp/system.sock"
            ) == ["SSH_AUTH_SOCK": "/tmp/system.sock", "PATH": "/usr/bin"]
                && SSHAgentEnvironment.environment(
                    ["SSH_AUTH_SOCK": "/tmp/system.sock"],
                    choice: .none,
                    socket: "/tmp/custom.sock",
                    systemValue: "/tmp/system.sock"
                ) == [:]
                && SSHAgentEnvironment.environment(
                    ["SSH_AUTH_SOCK": "/tmp/system.sock"],
                    choice: .custom,
                    socket: "/tmp/custom.sock",
                    systemValue: "/tmp/system.sock"
                ) == ["SSH_AUTH_SOCK": "/tmp/custom.sock"]
        )
        check(
            "settings machines: a custom socket must be one absolute path",
            SSHAgentEnvironment.isValidSocketPath("/tmp/agent.sock")
                && !SSHAgentEnvironment.isValidSocketPath("agent.sock")
                && !SSHAgentEnvironment.isValidSocketPath("/tmp/agent\n.sock")
                && !SSHAgentEnvironment.isValidSocketPath("")
        )
        withTemporaryConfig { config in
            _ = ConfigWriter.write([], to: config)
            let model = SettingsModel(url: config, config: .default)
            model.sshAgent = .custom
            model.sshAgentSocket = "/tmp/agent.sock"
            model.commitSSHAgent()
            _ = waitUntil(2) { !model.isSaving }
            let saved = (try? Data(contentsOf: config))
                .flatMap { try? ConfigLoader.parse($0) }
            check(
                "settings machines: the agent choice writes both keys",
                saved?.sshAgent == .custom
                    && saved?.sshAgentSocket == "/tmp/agent.sock"
                    && model.saveError == nil
            )
            model.sshAgentSocket = "relative.sock"
            model.commitSSHAgent()
            check(
                "settings machines: an invalid socket is refused",
                model.saveError != nil
                    && model.sshAgentSocket == "/tmp/agent.sock"
            )
            SSHAgentEnvironment.apply(.system, socket: "")
        }

        let sshConfig = try? ConfigLoader.parse(Data("""
        ssh.agent = "custom"
        ssh.agentSocket = "/tmp/agent.sock"
        """.utf8))
        let badSocket = try? ConfigLoader.parse(Data("""
        ssh.agent = "custom"
        ssh.agentSocket = "agent.sock"
        """.utf8))
        check(
            "settings machines: the ssh agent keys parse and validate",
            sshConfig?.sshAgent == .custom
                && sshConfig?.sshAgentSocket == "/tmp/agent.sock"
                && badSocket == nil
                && AppConfig.default.sshAgent == .system
                && AppConfig.default.sshAgentSocket == ""
        )
    }

    private static func serverChecks(_ check: (String, Bool) -> Void) {
        let json = """
        {"daemon_id":"0123456789abcdeffedcba9876543210","pid":4242,
         "started_wall_ms":1700000000000,"started_mono_ms":1000,
         "crash_recovered":true,"phase":"running","clients":2,"panes":3,
         "log_failures":0}
        """
        let parsed = DaemonStatusFile.parse(Data(json.utf8))
        check(
            "settings server: the daemon status file parses its fields",
            parsed?.pid == 4242
                && parsed?.panes == 3
                && parsed?.clients == 2
                && parsed?.phaseLabel == "Running"
                && parsed?.shortID == "01234567"
                && parsed?.crashRecovered == true
                && parsed?.startedAt == Date(timeIntervalSince1970: 1_700_000_000)
        )
        check(
            "settings server: an unreadable status file is not an error",
            DaemonStatusFile.parse(Data("not json".utf8)) == nil
                && DaemonStatusFile.parse(Data()) == nil
        )
        check(
            "settings server: every lifecycle phase has a label",
            DaemonStatusFile.parse(Data(
                """
                {"daemon_id":"a","pid":1,"started_wall_ms":0,"phase":"saving_layout"}
                """.utf8
            ))?.phaseLabel == "Saving layout"
                && DaemonStatusFile.parse(Data(
                    """
                    {"daemon_id":"a","pid":1,"started_wall_ms":0,"phase":"done"}
                    """.utf8
                ))?.phaseLabel == "Stopped"
        )

        withTemporaryConfig { config in
            let directory = config.deletingLastPathComponent()
            let runtime = directory.appendingPathComponent("run", isDirectory: true)
            try? FileManager.default.createDirectory(
                at: runtime,
                withIntermediateDirectories: true
            )
            let socket = runtime.appendingPathComponent("davincid.sock")
            let status = runtime.appendingPathComponent("davincid.status.json")
            write(json, to: status)
            let model = DaemonStatusModel(socketPath: socket.path)
            model.refresh()
            _ = waitUntil(2) { model.status != nil }
            check(
                "settings server: a snapshot without a socket is not running",
                model.status?.pid == 4242 && !model.isRunning && model.statusExists
            )
            FileManager.default.createFile(atPath: socket.path, contents: Data())
            model.refresh()
            _ = waitUntil(2) { model.isRunning }
            check(
                "settings server: the socket marks the daemon running",
                model.isRunning && model.status?.phaseLabel == "Running"
            )
            check(
                "settings server: status and log sit in the socket's runtime directory",
                model.statusURL == status
                    && model.logURL == runtime.appendingPathComponent("davincid.log")
                    && model.stateDirectory == runtime
            )
        }
    }

    private static func notificationPermissionChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings notifications: the permission state has one label",
            NotificationPermission.allowed.settingsLabel == "On"
                && NotificationPermission.denied.settingsLabel == "Off"
                && NotificationPermission.notDetermined.settingsLabel == "Needs permission"
        )
        check(
            "settings notifications: the finished alert waits ten seconds",
            FinishedNoticePolicy.defaultThreshold == 10
        )
        check(
            "settings notifications: the real channels are in the pane",
            SettingsView.controls(in: "notifications").isSuperset(of: [
                "notificationPosition", "notificationSystem",
                "notificationBadge", "notificationSounds", "notificationVolume",
            ])
        )
    }

    private static func developerChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings developer: developer mode is the developer config control",
            SettingsView.controls(in: "developer") == ["developerMode"]
                && SettingsView.controls(in: "server").isEmpty
                && SettingsView.controls(in: "machines") == ["sshAgent"]
        )
        withTemporaryConfig { config in
            let directory = config.deletingLastPathComponent()
            let socket = directory.appendingPathComponent("run/davincid.sock")
            let model = DaemonStatusModel(socketPath: socket.path)
            check(
                "settings developer: the links follow the socket's runtime directory",
                model.stateDirectory == socket.deletingLastPathComponent()
                    && model.statusURL
                        == socket.deletingLastPathComponent()
                            .appendingPathComponent("davincid.status.json")
                    && model.logURL
                        == socket.deletingLastPathComponent()
                            .appendingPathComponent("davincid.log")
            )
        }

        let main = NSMenu(title: "Main")
        for title in ["daVinci", "File", "Edit", "View", "Window", "Help"] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = NSMenu(title: title)
            main.addItem(item)
        }
        let controller = DeveloperMenuController()
        controller.mainMenu = main
        var handled: [DeveloperMenuAction] = []
        controller.handler = { handled.append($0) }

        func developerItem() -> NSMenuItem? {
            main.items.first { $0.submenu?.title == DeveloperMenuController.title }
        }

        controller.apply(enabled: true)
        let inserted = developerItem()
        let windowIndex = main.items.firstIndex { $0.submenu?.title == "Window" } ?? -1
        let developerIndex = main.items.firstIndex { $0 === inserted } ?? -1
        check(
            "settings developer: the menu appears before Window with every real action",
            inserted != nil
                && developerIndex >= 0
                && developerIndex < windowIndex
                && inserted?.submenu?.items.map(\.title)
                    == DeveloperMenuAction.allCases.map(\.title)
        )
        if let item = inserted?.submenu?.items.first {
            _ = NSApp.sendAction(item.action!, to: item.target, from: item)
        }
        check(
            "settings developer: a menu item runs its action",
            handled == [.reloadConfiguration]
        )

        controller.apply(enabled: false)
        check(
            "settings developer: turning the flag off removes the menu",
            developerItem() == nil
                && main.items.compactMap { $0.submenu?.title }
                    == ["daVinci", "File", "Edit", "View", "Window", "Help"]
        )

        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)
            controller.observe(model)
            model.developerMode = true
            check(
                "settings developer: toggling the model installs the menu live",
                developerItem() != nil
            )
            model.developerMode = false
            check(
                "settings developer: toggling the model removes the menu live",
                developerItem() == nil
            )
            model.developerMode = true
            model.commit(.developerMode)
            _ = waitUntil(2) { !model.isSaving }
            if let data = try? Data(contentsOf: url),
               let config = try? ConfigLoader.parse(data) {
                check(
                    "settings developer: developer.mode round-trips through the writer",
                    config.developerMode
                )
            } else {
                check(
                    "settings developer: developer.mode round-trips through the writer",
                    false
                )
            }
            _ = model
        }
        check(
            "settings developer: the socket and config actions follow developer mode",
            sourceFile("SettingsDeveloperPane.swift").contains("if model.developerMode")
        )
    }

    private static func sourceFile(_ name: String) -> String {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("DaVinciKit/Settings")
        return (try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8))
            ?? ""
    }

    private static func parseError(_ text: String) -> ConfigError? {
        do {
            _ = try ConfigLoader.parse(Data(text.utf8))
            return nil
        } catch let error as ConfigError {
            return error
        } catch {
            return nil
        }
    }

    private static func withTemporaryConfig(_ body: (URL) -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-settings-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        body(directory.appendingPathComponent(ConfigFile.fileName))
    }

    private static func write(_ text: String, to url: URL) {
        try? Data(text.utf8).write(to: url, options: [.atomic])
    }

    private static func append(_ text: String, to url: URL) {
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
    }

    private static func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }
    /// The consistency pass: every pane reaches the one form, one section
    /// header and one row chrome, so the same element measures the same on
    /// every page. The measured row is the target's 38 pt one-line and 45 pt
    /// two-line row; the system grouped row starts ten points taller.
    /// The batch19 parity tokens: the Interface tile rhythm, the native
    /// segmented control, the Terminal value fields, the toast mini window and
    /// the activity squircles. Values are the ones measured for D60.
    private static func parityChecks(_ check: (String, Bool) -> Void) {
        func source(_ name: String) -> String {
            let directory = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("DaVinciKit/Settings")
            return (try? String(
                contentsOf: directory.appendingPathComponent(name),
                encoding: .utf8
            )) ?? ""
        }

        check(
            "settings parity: the appearance tiles keep the measured rhythm",
            DesignTokens.Settings.pickerTileWidth == 100
                && DesignTokens.Settings.pickerTileHeight == 70
                && DesignTokens.Settings.pickerTileGap == 16
                && DesignTokens.Settings.pickerGroupGap == 18
                && DesignTokens.Settings.pickerLabelClearance == 8
                && DesignTokens.Settings.pickerCaptionClearance == 8
                && DesignTokens.Settings.pickerLabelGap == 11
                && DesignTokens.Settings.pickerCaptionGap == 10.5
                && DesignTokens.Settings.pickerRingWidth == 3
                && DesignTokens.Settings.pickerRingGap == 3
        )
        check(
            "settings parity: every scheme tile keeps its caption",
            source("SettingsInterfacePane.swift").contains("AppearanceMode.dark.settingsTitle")
                && source("SettingsKit.swift").contains(".frame(width: tileWidth)")
        )
        check(
            "settings parity: the segmented control is the native AppKit one",
            source("SettingsKit.swift").contains("NSSegmentedControl(")
                && source("SettingsKit.swift").contains("control.segmentStyle = .automatic")
        )
        check(
            "settings parity: menu pop-ups have no fixed width",
            !source("SettingsTerminalPane.swift").contains("cursorPickerWidth")
                && !source("Notifications/SettingsActivityStatePage.swift")
                    .contains("soundPickerWidth")
                && source("SettingsTerminalPane.swift").contains(".fixedSize()")
        )
        check(
            "settings parity: every typography column is a native pop-up",
            source("SettingsTerminalPane.swift").contains("TerminalStylePopUp(")
                && source("SettingsTerminalPane.swift").contains("NSPopUpButton(")
                && !source("SettingsTerminalPane.swift").contains("NSStepper")
        )
        check(
            "settings parity: the preview edge is quiet and monochrome",
            DesignTokens.SettingsTerminal.previewBorderAlpha < 0.6
                && source("SettingsTerminalPane.swift")
                    .contains("DesignTokens.SettingsTerminal.previewBorderAlpha")
                && source("SettingsTerminalPane.swift")
                    .contains(".foregroundStyle(palette.foreground.swiftUIColor)")
        )
        check(
            "settings parity: the toast picker reads as a mini window",
            DesignTokens.SettingsNotifications.positionRadius == 8.5
                && DesignTokens.SettingsNotifications.positionWidth == 96
                && DesignTokens.SettingsNotifications.positionHeight == 52
                && DesignTokens.SettingsNotifications.positionSlotWidth == 24
                && DesignTokens.SettingsNotifications.positionSlotHeight == 10
                && source("Notifications/SettingsToastPositionPicker.swift")
                    .contains("positionDot")
                && source("Notifications/SettingsToastPositionPicker.swift")
                    .contains("checkmark")
                && source("Notifications/SettingsToastPositionPicker.swift")
                    .contains("accessibilityReduceMotion")
        )
        let toastSource = source("Notifications/SettingsToastPositionPicker.swift")
        check(
            "settings parity: the toast picker's focus is graphite, never the accent",
            toastSource.contains(".focusEffectDisabled()")
                && toastSource.contains(".focusable(interactions: [])")
                && !toastSource.contains("isFocused = true")
                && toastSource.contains("DesignTokens.Settings.controlTint")
        )
        check(
            "settings parity: activity glyphs are gradient squircles",
            DesignTokens.SettingsNotifications.stateGlyphRadius == 6
                && source("Notifications/SettingsActivityGlyph.swift")
                    .contains("LinearGradient(")
                && source("Notifications/SettingsActivityGlyph.swift")
                    .contains("stateGlyphLift")
        )
        check(
            "settings parity: the dim slider has no drawn ticks",
            source("SettingsInterfacePane.swift").contains("dimValueWidth")
                && !source("SettingsInterfacePane.swift").contains("step: 0.01")
        )
    }

    /// Every row in Settings › Ask puts its trailing control on the one
    /// trailing edge the other Settings pages use. The check renders the real
    /// window in light and dark, walks the AppKit controls SwiftUI hosts in
    /// the detail column, groups them by row and compares the alignment
    /// trailing edge of each row's rightmost control with the Terminal page's.
    static func askLayoutChecks(_ check: (String, Bool) -> Void) {
        var codex = AppConfig.default
        codex.ask.brain = "codex"
        codex.ask.model = "gpt-5"
        codex.ask.thinking = "fast"
        codex.ask.wholeMac = .background
        codex.ask.showSteps = true
        codex.ask.answerTextSize = "regular"
        codex.ask.companionColor = "red"
        codex.ask.companionSpeed = "normal"
        codex.ask.bubbleDwell = 2.5
        codex.ask.voiceEngine = "cloud"
        codex.ask.liveProvider = "openai"
        codex.ask.liveModel = "gpt-realtime"

        var apiKey = AppConfig.default
        apiKey.ask.brain = "openai"
        apiKey.ask.model = "gpt-4o"
        apiKey.ask.thinking = "balanced"
        apiKey.ask.baseURL = "https://api.example.com"
        apiKey.ask.voiceEngine = "local"
        apiKey.ask.voiceLanguage = "en-US"
        apiKey.ask.voiceServerURL = "http://127.0.0.1:8080"

        let configs = [("codex", codex), ("API key", apiKey)]
        let previousPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        defer { NSApp.setActivationPolicy(previousPolicy) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let name = appearance == .aqua ? "light" : "dark"
            guard let terminal = renderedLayoutControls(
                section: "terminal",
                config: .default,
                appearance: appearance
            ) else {
                check("settings ask layout: the Terminal reference renders (\(name))", false)
                continue
            }
            let reference = terminal.controls.map(\.maxX).max() ?? 0
            let expected = terminal.windowWidth
                - DesignTokens.Settings.cardTrailing
                - DesignTokens.Settings.cardRowInset
            let onEdge = terminal.controls.filter { abs($0.maxX - reference) <= 1 }.count
            check(
                "settings ask layout: the Terminal trailing edge is the row edge (\(name))",
                abs(reference - expected) <= 1 && onEdge >= 6
            )

            for (label, config) in configs {
                guard let ask = renderedLayoutControls(
                    section: "ask",
                    config: config,
                    appearance: appearance
                ) else {
                    check("settings ask layout: Ask renders (\(label), \(name))", false)
                    continue
                }
                let rows = trailingLayoutControls(ask.controls)
                let offEdge = rows.filter { abs($0.maxX - reference) > 1 }
                let covered = ["pop-up", "segmented", "slider", "switch", "text", "button"]
                    .allSatisfy { kind in rows.contains { $0.kind == kind } }
                let detail = offEdge.isEmpty
                    ? ""
                    : ": " + offEdge.map {
                        "\($0.kind) at \(String(format: "%.1f", $0.maxX))"
                    }.joined(separator: ", ")
                check(
                    "settings ask layout: every trailing control ends on the Terminal edge (\(label), \(name))",
                    rows.count >= 18 && covered && offEdge.isEmpty
                )
                if !offEdge.isEmpty { print("  ask layout \(label) \(name)\(detail)") }
            }
        }
    }

    private struct LayoutControl {
        let kind: String
        let maxX: CGFloat
        let midY: CGFloat
    }

    /// Renders one Settings pane at its default width and returns the AppKit
    /// controls SwiftUI hosts in the detail column, measured in the window's
    /// content space. Controls nested inside another control (a pop-up's
    /// label, a segmented item's title) are skipped so each control is one
    /// measurable frame.
    private static func renderedLayoutControls(
        section: String,
        config: AppConfig,
        appearance: NSAppearance.Name
    ) -> (windowWidth: CGFloat, controls: [LayoutControl])? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-settings-layout-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let previous = NSApp.appearance
        NSApp.appearance = NSAppearance(named: appearance)
        defer { NSApp.appearance = previous }

        let model = SettingsModel(
            url: directory.appendingPathComponent(ConfigFile.fileName),
            config: config
        )
        let controller = SettingsWindowController(model: model, section: section)
        guard let window = controller.window else { return nil }
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(DesignTokens.Size.settingsWindow)
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        window.contentView?.layoutSubtreeIfNeeded()
        defer {
            window.orderOut(nil)
            controller.close()
        }
        guard let content = window.contentView, let document = detailDocumentView(in: content)
        else { return nil }
        var controls: [LayoutControl] = []
        collectLayoutControls(in: document, root: document, content: content, into: &controls)
        return (content.bounds.width, controls)
    }

    /// The detail column's form scroll view is the wide one; the sidebar's is
    /// fixed at `Size.settingsSidebar`.
    private static func detailDocumentView(in content: NSView) -> NSView? {
        var best: (view: NSView, width: CGFloat)?
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView,
               let document = scroll.documentView,
               scroll.bounds.width > DesignTokens.Size.settingsSidebar + 100,
               best == nil || scroll.bounds.width > (best?.width ?? 0)
            {
                best = (document, scroll.bounds.width)
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(content)
        return best?.view
    }

    private static func collectLayoutControls(
        in view: NSView,
        root: NSView,
        content: NSView,
        into controls: inout [LayoutControl]
    ) {
        if let control = view as? NSControl, !hasControlAncestor(view, above: root) {
            let frame = view.convert(view.bounds, to: content)
            let alignment = view.alignmentRect(forFrame: view.frame)
            let aligned = view.superview?.convert(alignment, to: content) ?? alignment
            controls.append(
                LayoutControl(
                    kind: layoutControlKind(control),
                    maxX: aligned.maxX,
                    midY: frame.midY
                )
            )
        }
        for sub in view.subviews {
            collectLayoutControls(in: sub, root: root, content: content, into: &controls)
        }
    }

    private static func hasControlAncestor(_ view: NSView, above root: NSView) -> Bool {
        var parent = view.superview
        while let current = parent, current !== root {
            if current is NSControl { return true }
            parent = current.superview
        }
        return false
    }

    private static func layoutControlKind(_ control: NSControl) -> String {
        if control is NSPopUpButton { return "pop-up" }
        if control is NSSegmentedControl { return "segmented" }
        if control is NSSlider { return "slider" }
        if control is NSTextField { return "text" }
        if control is NSButton { return "button" }
        return "switch"
    }

    /// One row's rightmost control: the trailing control. Rows share a centre
    /// line, and adjacent rows are at least a row height apart.
    private static func trailingLayoutControls(_ controls: [LayoutControl]) -> [LayoutControl] {
        let sorted = controls.sorted { $0.midY < $1.midY }
        var rows: [[LayoutControl]] = []
        for control in sorted {
            if let last = rows.last, let anchor = last.first,
               abs(control.midY - anchor.midY) <= DesignTokens.Space.m
            {
                rows[rows.count - 1].append(control)
            } else {
                rows.append([control])
            }
        }
        return rows.compactMap { row in
            row.max { $0.maxX < $1.maxX }
        }
    }

    private static func consistencyChecks(_ check: (String, Bool) -> Void) {
        let settingsDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("DaVinciKit/Settings")
        func source(_ name: String) -> String {
            (try? String(contentsOf: settingsDirectory.appendingPathComponent(name), encoding: .utf8))
                ?? ""
        }
        let modelPanes = [
            "SettingsGeneralPane.swift",
            "SettingsInterfacePane.swift",
            "SettingsTerminalPane.swift",
            "SettingsShortcutsPane.swift",
            "SettingsNotificationsPane.swift",
            "SettingsDeveloperPane.swift",
            "SettingsRemoteHostsPane.swift",
        ]
        check(
            "settings consistency: every pane builds on the shared form",
            modelPanes.allSatisfy { source($0).contains("SettingsForm(model: model)") }
                && source("SettingsServerPane.swift").contains("SettingsStaticForm {")
        )
        check(
            "settings consistency: every pane heading uses the kit section",
            modelPanes.allSatisfy {
                let text = source($0)
                return text.contains("SettingsSection(") && !text.contains("} header: {")
            } && !source("SettingsServerPane.swift").contains("} header: {")
        )
        check(
            "settings consistency: one row inset and one card inset",
            DesignTokens.Settings.rowInsetVertical == 7
                && DesignTokens.Settings.systemRowInsetVertical == 10
                && DesignTokens.Settings.cardRowInset == 10
                && DesignTokens.Settings.searchFieldHeight == 29
        )
        let components = source("SettingsComponents.swift")
        check(
            "settings consistency: the kit row removes the system inset once",
            components.contains("systemRowInsetVertical")
                && components.contains("func settingsRowChrome(twoLine: Bool = false)")
                && components.contains(".listRowBackground(surface.card)")
        )
        check(
            "settings consistency: selection rings use the accent in light and graphite in dark",
            source("SettingsKit.swift").contains(
                "DesignTokens.Settings.pickerRing(dark: surface.dark)"
            )
        )
        check(
            "settings consistency: switches use the accent in light and graphite in dark",
            components.components(
                separatedBy: "DesignTokens.Settings.switchTint(dark: surface.dark)"
            ).count == 3
        )
        check(
            "settings consistency: the Shortcuts filter is the kit field",
            source("SettingsShortcutsPane.swift").contains("SettingsFilterField(title:")
        )
        check(
            "settings consistency: the Server and Developer paths share one row",
            source("SettingsServerPane.swift").contains("SettingsPathRow(")
                && source("SettingsDeveloperPane.swift").contains("SettingsPathRow(")
        )
    }
}

/// A machine controller stand-in for the pane wiring checks. It records the
/// add and connect calls without opening a window.
@MainActor
private final class RecordingRemoteHostWorkspace: RemoteHostWorkspace {
    var remoteMachines: [Machine] = []
    var added = 0
    var connected: [MachineHost] = []
    var disconnected: [MachineHost] = []

    func addRemoteHost(from parent: NSWindow?) {
        added += 1
    }

    @discardableResult
    func connect(to host: MachineHost) -> NSWindow {
        connected.append(host)
        return NSWindow()
    }

    func disconnect(_ host: MachineHost) {
        disconnected.append(host)
    }

}
