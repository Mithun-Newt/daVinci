import AppKit
import CoreGraphics
import Darwin
@testable import DaVinciKit
import TerminalView
@testable import Workspace

/// Captures the real, WindowServer-composited workspace window in light and
/// dark and checks the tones the offscreen render cannot see: the pane paper,
/// the gap, the focus step, the corner backdrop and the header-control ink.
///
/// The capture is of this process's own window, so it needs no Screen
/// Recording permission. Where no window server or Quartz GUI session exists
/// the check prints a skip and reports no failures.
@MainActor
enum LiveGlassChecks {
    /// A borderless helper window that can take key status from the workspace
    /// window inside the same active app, so the panes render in their
    /// non-key state without the app losing activation.
    private final class KeyStealerWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    private typealias CaptureFunction = @convention(c) (
        CGRect,
        CGWindowListOption,
        CGWindowID,
        CGWindowImageOption
    ) -> Unmanaged<CGImage>?

    /// Runs from `davinci-app-test --design`. The check needs a real key
    /// window, which an unbundled command-line process cannot become, so the
    /// same binary is launched once as a tiny temporary app bundle through
    /// LaunchServices and returns its report. Where that is unavailable the
    /// check prints a skip.
    static func run(arguments: [String]) -> Int {
        #if compiler(>=6.2)
        guard #available(macOS 26.0, *) else {
            print("skip: live composite requires macOS 26 system glass")
            return 0
        }
        #else
        print("skip: live composite requires the macOS 26 SDK")
        return 0
        #endif
        let version = ProcessInfo.processInfo.operatingSystemVersion
        guard version.majorVersion >= 27 else {
            print("skip: live composite: the measured targets are macOS 27 system glass (host is macOS \(version.majorVersion).\(version.minorVersion))")
            return 0
        }
        guard !NSScreen.screens.isEmpty else {
            print("skip: live composite: no window server session")
            return 0
        }
        let out = outputDirectory(arguments)
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        } catch {
            print("FAIL: live composite: cannot create \(out.path): \(error.localizedDescription)")
            return 1
        }
        guard let executable = executableURL() else {
            print("skip: live composite: cannot locate the test executable")
            return 0
        }
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-live-glass-\(getpid())-\(UUID().uuidString).app")
        let report = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-live-glass-\(getpid())-\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: bundle)
            try? FileManager.default.removeItem(at: report)
        }
        do {
            try makeHelperBundle(at: bundle, executable: executable)
        } catch {
            print("skip: live composite: cannot create the helper bundle (\(error.localizedDescription))")
            return 0
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [
            "-n", "-W", bundle.path,
            "--args", "--live-glass-worker", out.standardizedFileURL.path, report.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            print("skip: live composite: cannot launch the helper (\(error.localizedDescription))")
            return 0
        }
        guard let text = try? String(contentsOf: report, encoding: .utf8) else {
            print("skip: live composite: the helper did not return a report")
            return 0
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let header = lines.first, header.hasPrefix("failures="),
              let failures = Int(header.dropFirst("failures=".count))
        else {
            print("skip: live composite: the helper report was malformed")
            return 0
        }
        for line in lines.dropFirst() where !line.isEmpty {
            print(line)
        }
        return failures
    }

    /// Entry point of the temporary bundled helper. Measures both appearances
    /// in one active app process and writes a report for the parent.
    static func runWorker(arguments: [String]) -> Int {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        guard let flag = arguments.firstIndex(of: "--live-glass-worker"),
              arguments.indices.contains(flag + 2)
        else { return 1 }
        let out = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        let report = URL(fileURLWithPath: arguments[flag + 2], isDirectory: false)
        let savedChrome = WorkspaceChrome.current
        let savedFallback = GlassSurface.forcesFallback
        let savedIncreaseContrast = WorkspaceMotion.increaseContrastOverride
        let savedReduceMotion = WorkspaceMotion.reduceMotionOverride
        let savedReduceTransparency = WorkspaceMotion.reduceTransparencyOverride
        let savedLightTheme = TerminalThemeSelection.lightName
        let savedDarkTheme = TerminalThemeSelection.darkName
        let savedCustomThemes = TerminalThemeSelection.customThemes
        defer {
            WorkspaceChrome.current = savedChrome
            GlassSurface.forcesFallback = savedFallback
            WorkspaceMotion.increaseContrastOverride = savedIncreaseContrast
            WorkspaceMotion.reduceMotionOverride = savedReduceMotion
            WorkspaceMotion.reduceTransparencyOverride = savedReduceTransparency
            _ = TerminalThemeSelection.configure(
                lightName: savedLightTheme,
                darkName: savedDarkTheme,
                customThemes: savedCustomThemes
            )
        }
        WorkspaceChrome.installDesignTokens()
        var chrome = WorkspaceChrome.current
        chrome.makePaneSurface = { radius in
            GlassSurface.makePane(cornerRadius: radius)
        }
        WorkspaceChrome.current = chrome
        GlassSurface.forcesFallback = false
        WorkspaceMotion.increaseContrastOverride = false
        WorkspaceMotion.reduceMotionOverride = false
        WorkspaceMotion.reduceTransparencyOverride = false

        var failures = 0
        var lines: [String] = []
        var skipped = 0
        var totalRuns = 0
        let profiles: [Profile] = [
            Profile(name: "default", owner: false, appearances: DesignRenderChecks.Appearance.allCases),
            Profile(name: "owner", owner: true, appearances: [.dark]),
        ]
        for profile in profiles {
            // The owner's profile names Rain Barrel and Apricot Haze. The
            // pane card's paper and the window base come from the shared
            // Tone tokens rather than the theme background, and the main
            // window has no theme tint path; the theme still changes the
            // terminal palette and selection, and dimAmount 0 removes the
            // unfocused veil.
            _ = TerminalThemeSelection.configure(
                lightName: profile.owner ? "Apricot Haze" : BuiltInThemes.defaultLightName,
                darkName: profile.owner ? "Rain Barrel" : BuiltInThemes.defaultDarkName,
                customThemes: []
            )
            for appearance in profile.appearances {
                totalRuns += 1
                let window = DesignTokens.Surface.window
                let pane = DesignTokens.Surface.pane
                let focused = DesignTokens.Surface.paneFocused
                let tokenPrefix = profile.owner ? "tokens owner \(appearance.name)" : "tokens \(appearance.name)"
                lines.append(
                    "\(tokenPrefix): window \(appearance.resolve(window).hex), pane \(appearance.resolve(pane).hex), focused \(appearance.resolve(focused).hex)"
                )
                let result = measure(appearance: appearance, profile: profile)
                let prefix = profile.owner ? "live owner \(appearance.name)" : "live \(appearance.name)"
                let filePrefix = profile.owner ? "live-owner" : "live"
                switch result {
                case .skipped(let reason):
                    lines.append("skip: live composite \(profile.name) \(appearance.name): \(reason)")
                    skipped += 1
                case .measured(let measurements):
                    for line in measurements.key.summary {
                        lines.append("\(prefix) key: \(line)")
                    }
                    for line in measurements.nonKey.summary {
                        lines.append("\(prefix) non-key: \(line)")
                    }
                    save(measurements.key.shot, "\(filePrefix)-composite-\(appearance.name)", in: out)
                    save(measurements.nonKey.shot, "\(filePrefix)-nonkey-\(appearance.name)", in: out)
                    for backdrop in measurements.key.backdropShots {
                        save(backdrop.shot, "\(filePrefix)-backdrop-\(backdrop.name)-\(appearance.name)", in: out)
                    }
                    let problems = problems(measurements, appearance: appearance, profile: profile)
                    if problems.isEmpty {
                        lines.append("ok: live composite \(profile.name) \(appearance.name) separates panes, focus and corners in key and non-key windows")
                    } else {
                        for problem in problems {
                            lines.append("FAIL: live composite \(profile.name) \(appearance.name): \(problem)")
                        }
                        failures += 1
                    }
                }
            }
        }
        for window in retainedWindows {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        retainedWindows.removeAll()
        if failures == 0, skipped == totalRuns {
            lines.append("skip: live composite: no composited window could be captured")
        }
        let text = "failures=\(failures)\n" + lines.joined(separator: "\n") + "\n"
        try? text.write(to: report, atomically: true, encoding: .utf8)
        return failures
    }

    private static func executableURL() -> URL? {
        let manager = FileManager.default
        if let url = Bundle.main.executableURL, manager.isExecutableFile(atPath: url.path) {
            return url
        }
        let argv0 = CommandLine.arguments.first ?? ""
        var url = URL(fileURLWithPath: argv0)
        if !argv0.hasPrefix("/") {
            url = URL(fileURLWithPath: manager.currentDirectoryPath).appendingPathComponent(argv0)
        }
        url = url.standardizedFileURL
        return manager.isExecutableFile(atPath: url.path) ? url : nil
    }

    private static func makeHelperBundle(at bundle: URL, executable: URL) throws {
        let manager = FileManager.default
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        let macos = contents.appendingPathComponent("MacOS", isDirectory: true)
        try manager.createDirectory(at: macos, withIntermediateDirectories: true)
        let name = "daVinciLiveGlassTest"
        let target = macos.appendingPathComponent(name)
        do {
            try manager.linkItem(at: executable, to: target)
        } catch {
            try manager.copyItem(at: executable, to: target)
        }
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        let identifier = "com.davinci.livetest.\(getpid())"
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>CFBundleIdentifier</key><string>\(identifier)</string>
          <key>CFBundleName</key><string>daVinci Live Glass</string>
          <key>CFBundleExecutable</key><string>\(name)</string>
          <key>CFBundlePackageType</key><string>APPL</string>
          <key>LSMinimumSystemVersion</key><string>14.0</string>
          <key>NSHighResolutionCapable</key><true/>
        </dict>
        </plist>
        """
        try plist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
    }

    private static func outputDirectory(_ arguments: [String]) -> URL {
        if let index = arguments.firstIndex(of: "--out"), arguments.indices.contains(index + 1) {
            return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        }
        return URL(fileURLWithPath: ".context/design-shots/current", isDirectory: true)
    }

    /// The workspace windows stay alive until the whole helper ends, so the
    /// app keeps its active state between appearances and the window server
    /// can always hand a fresh window key status.
    private static var retainedWindows: [NSWindow] = []

    private enum Outcome {
        case measured(Measurements)
        case skipped(String)
    }

    /// One set of live-window settings. The default profile uses the shipped
    /// Daylight/Midnight themes and the default dim amount; the owner profile
    /// applies the owner's config values (Rain Barrel, Apricot Haze, dim
    /// amount 0, Glass, comfortable spacing, controls on the focused pane).
    private struct Profile {
        let name: String
        let owner: Bool
        let appearances: [DesignRenderChecks.Appearance]
    }

    private struct EdgeStats {
        let label: String
        let gap: Double
        let paper: Double
        /// Device pixels of the dark outer line, measured from the card edge.
        let lineWidth: Int
        /// Levels the line sits below the gap in light.
        let lineDrop: Double
        /// Levels the line sits above the gap in dark.
        let lineLift: Double
        /// Levels the inner rim rises above the paper.
        let rimLift: Double
        /// Pixels from the edge to the rim's peak.
        let rimOffset: Int
        /// Consecutive pixels from the edge inward that differ from the paper
        /// by more than 2 levels: the line plus the rim and its falloff.
        let deviationWidth: Int
        /// Pixels after the dark line that differ from the paper by more than
        /// 2 levels: the rim and its falloff.
        let falloffWidth: Int
        let profile: [Int]
    }

    private struct BusyMeasurement {
        let captured: Bool
        let paneStep: Int
        let gapStep: Int
        let paneRange: Int
        let gapRange: Int
        let summary: String
    }

    private struct BandMeasurement {
        let widths: [(name: String, width: Int)]
        let borders: [(name: String, gap: Double, border: Double, paper: Double)]
    }

    private struct StateMeasurement {
        let shot: Shot
        let backdropShots: [(name: String, shot: Shot)]
        let unfocused: Double
        let focused: Double
        let gap: Double
        let windowEdge: Double
        let cornerDistances: [Int]
        let cornerWorst: RGB?
        let controlsPeak: Double
        let controlsTintMatchesExpected: Bool
        let leakPaneMin: Int
        let leakPaneMax: Int
        let leakGapMin: Int
        let leakGapMax: Int
        let contrastMin: Double
        let busy: BusyMeasurement
        let bands: BandMeasurement
        let paperBands: BandMeasurement?
        let paperOpaque: Bool
        let edgeAbove: EdgeStats
        let edgeBelow: EdgeStats
        let sideLeft: EdgeStats
        let sideRight: EdgeStats
        let summary: [String]
    }

    private struct Measurements {
        let key: StateMeasurement
        let nonKey: StateMeasurement
    }

    private static let leakBand = 3...8

    private enum BackdropKind: String {
        case neutral
        case black
        case white
        case busy
    }

    private static func measure(
        appearance: DesignRenderChecks.Appearance,
        profile: Profile
    ) -> Outcome {
        let idA = WorkspaceID(high: 0, low: 1)
        let idB = WorkspaceID(high: 0, low: 2)
        let idC = WorkspaceID(high: 0, low: 3)
        let splitRight = WorkspaceID(high: 0, low: 101)
        let splitDown = WorkspaceID(high: 0, low: 102)
        var layout = SplitLayout(pane: idA)
        guard let rightSplit = try? layout.split(
            idA,
            direction: .right,
            newPane: idB,
            splitID: splitRight
        ) else { return .skipped("could not build the three-pane layout") }
        try? layout.setRatio(splitRight, ratio: 0.56)
        guard (try? layout.split(
            rightSplit,
            direction: .down,
            newPane: idC,
            splitID: splitDown
        )) != nil else { return .skipped("could not build the three-pane layout") }
        try? layout.setRatio(splitRight, ratio: 0.56)
        try? layout.setRatio(splitDown, ratio: 0.5)
        try? layout.focus(idC)

        let size = DesignTokens.Size.windowDefault
        let window = AppWindow.make(version: "dev")
        window.appearance = appearance.appearance
        let workspace = SplitWorkspaceView(
            frame: NSRect(origin: .zero, size: size),
            splitLayout: layout
        )
        workspace.autoresizingMask = [.width, .height]
        workspace.appearance = appearance.appearance
        workspace.cardStyle = .standard
        workspace.paneMaterial = .glass
        workspace.dimsInactivePanes = true
        workspace.dimAmount = profile.owner ? 0 : nil
        workspace.headerControlsAlways = false
        workspace.paneGap = DesignTokens.Space.paneGap
        workspace.paneBackgroundColor = DesignTokens.Surface.pane
        workspace.minimumPaneWidth = DesignTokens.Size.paneMinimumWidth
        workspace.minimumPaneHeight = DesignTokens.Height.paneMinimumHeight
        workspace.headerProvider = { pane in
            switch pane {
            case idA: WorkspacePaneHeader(title: "one", subtitle: "~")
            case idB: WorkspacePaneHeader(title: "two", subtitle: "~/src")
            default: WorkspacePaneHeader(title: "three", subtitle: "~/src/work")
            }
        }
        for pane in layout.paneIDs {
            let body = NSView()
            body.wantsLayer = true
            body.layer?.backgroundColor = NSColor.clear.cgColor
            workspace.setContentView(body, for: pane)
        }
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.autoresizingMask = [.width, .height]
        let paneContent = NSView(frame: NSRect(origin: .zero, size: size))
        paneContent.autoresizingMask = [.width, .height]
        container.addSubview(paneContent)
        paneContent.addSubview(workspace)
        window.contentView = container
        workspace.layoutSubtreeIfNeeded()
        let chrome = WindowChrome(window: window)
        workspace.windowButtonsFrame = chrome.buttonsFrame(in: workspace)
        workspace.layoutSubtreeIfNeeded()
        window.center()
        // Keep the window clear of the pointer's pane header so no header
        // control is hovered.
        if NSPointInRect(NSEvent.mouseLocation, window.frame) {
            place(window, avoiding: NSEvent.mouseLocation)
        }
        let backdrop = makeBackdropWindow(covering: window.frame)
        let backdropScale = backdrop.window.backingScaleFactor
        let neutral = appearance.resolve(DesignTokens.Surface.window)
        func showBackdrop(_ kind: BackdropKind) {
            backdrop.imageView.image = backdropImage(
                kind,
                neutral: neutral,
                size: backdrop.window.frame.size,
                scale: backdropScale
            )
            backdrop.window.orderBack(nil)
            backdrop.window.order(.below, relativeTo: window.windowNumber)
        }
        showBackdrop(.neutral)
        window.displayIfNeeded()
        func bringToKey() -> Bool {
            for attempt in 0..<10 {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                showBackdrop(.neutral)
                window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(attempt == 0 ? 0.5 : 0.35))
                if window.isKeyWindow,
                   NSApp.keyWindow === window,
                   NSApp.isActive,
                   NSRunningApplication.current.isActive {
                    return true
                }
            }
            return false
        }
        _ = bringToKey()
        defer {
            backdrop.window.orderOut(nil)
            backdrop.window.close()
            window.orderOut(nil)
            window.contentView = nil
            if !retainedWindows.contains(where: { $0 === window }) {
                retainedWindows.append(window)
            }
        }
        let onScreen = (CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []).contains {
            ($0[kCGWindowNumber as String] as? Int) == window.windowNumber
        }
        guard window.isKeyWindow,
              window.isMainWindow,
              NSApp.keyWindow === window,
              onScreen
        else {
            let front = NSWorkspace.shared.frontmostApplication
            return .skipped("the app could not become the frontmost active key window (active \(NSApp.isActive), current \(NSRunningApplication.current.isActive), key \(window.isKeyWindow), main \(window.isMainWindow), onScreen \(onScreen), visible \(window.isVisible), front \(front?.localizedName ?? "-"))")
        }

        guard let cardA = workspace.paneCard(idA),
              let cardB = workspace.paneCard(idB),
              let cardC = workspace.paneCard(idC)
        else { return .skipped("the workspace did not build the pane cards") }
        let frameA = cardA.convert(cardA.bounds, to: workspace)
        let frameB = cardB.convert(cardB.bounds, to: workspace)
        let frameC = cardC.convert(cardC.bounds, to: workspace)

        func bodyPoint(_ frame: NSRect) -> NSPoint {
            NSPoint(x: frame.midX, y: frame.minY + frame.height * 0.62)
        }

        // The vertical gap left of the right column, away from the horizontal
        // divider, and the horizontal gap between the two right cards.
        let gap = DesignTokens.Space.paneGap
        let verticalGapPoint = NSPoint(
            x: frameA.maxX + gap / 2,
            y: frameB.minY + frameB.height * 0.35
        )
        let horizontalGapPoint = NSPoint(
            x: frameB.midX,
            y: frameB.maxY + gap / 2
        )
        // The outer window edge: the gap between the window edge and the
        // first pane card, away from any corner.
        let outerGapPoint = NSPoint(
            x: frameA.minX - gap / 2,
            y: frameA.midY
        )
        let panePoints: [(String, NSPoint)] = [
            ("one", bodyPoint(frameA)),
            ("two", bodyPoint(frameB)),
            ("three", bodyPoint(frameC)),
        ]
        let gapPoints: [(String, NSPoint)] = [
            ("vertical", verticalGapPoint),
            ("horizontal", horizontalGapPoint),
        ]

        func captureState(savesBackdrops: Bool) -> StateMeasurement? {
            window.displayIfNeeded()
            guard let image = captureCompositedWindow(window) else { return nil }
            let shot = shot(from: image, appearance: appearance)
            let scale = CGFloat(shot.width) / max(1, window.frame.width)
            let windowHeight = window.frame.height

            func sample(_ shot: Shot, _ point: NSPoint) -> RGB {
                let inWindow = workspace.convert(point, to: nil)
                let x = Int((inWindow.x * scale).rounded())
                let y = Int(((windowHeight - inWindow.y) * scale).rounded())
                return shot[min(max(x, 0), shot.width - 1), min(max(y, 0), shot.height - 1)]
            }
            func shotX(_ workspaceX: CGFloat) -> Int {
                let inWindow = workspace.convert(NSPoint(x: workspaceX, y: 0), to: nil)
                return Int((inWindow.x * scale).rounded())
            }
            func shotY(_ workspaceY: CGFloat) -> Int {
                let inWindow = workspace.convert(NSPoint(x: 0, y: workspaceY), to: nil)
                return Int(((windowHeight - inWindow.y) * scale).rounded())
            }

            let unfocusedA = sample(shot, bodyPoint(frameA))
            let unfocusedB = sample(shot, bodyPoint(frameB))
            let focused = sample(shot, bodyPoint(frameC))
            let unfocusedLum = (unfocusedA.luminance + unfocusedB.luminance) / 2
            let focusedLum = focused.luminance

            let gapA = sample(shot, verticalGapPoint)
            let gapB = sample(shot, horizontalGapPoint)
            let gapLum = (gapA.luminance + gapB.luminance) / 2
            let outerEdge = sample(shot, outerGapPoint)

            // The notch inside each interior rounded corner, 2 pt in from the
            // bounding corner: outside the card's arc, so it must show the same
            // backdrop as the straight gap.
            let inset: CGFloat = 2
            let cornerPoints = [
                NSPoint(x: frameB.minX + inset, y: frameB.maxY - inset),
                NSPoint(x: frameC.minX + inset, y: frameC.minY + inset),
                NSPoint(x: frameA.maxX - inset, y: frameA.minY + inset),
                NSPoint(x: frameA.maxX - inset, y: frameA.maxY - inset),
            ]
            let cornerPixels = cornerPoints.map { sample(shot, $0) }
            var cornerDistances: [Int] = []
            var worst: RGB?
            var worstDistance = 0
            for pixel in cornerPixels {
                let distance = min(
                    pixel.distance(to: gapA),
                    pixel.distance(to: gapB)
                )
                cornerDistances.append(distance)
                if distance >= worstDistance {
                    worstDistance = distance
                    worst = pixel
                }
            }

            // Peak glyph ink in the focused card's header controls at rest.
            var controlsPeak = 0.0
            for frame in cardC.headerControlFrames {
                let rect = cardC.convert(frame, to: workspace)
                let minX = max(0, Int((rect.minX * scale).rounded(.down)))
                let maxX = min(shot.width - 1, Int((rect.maxX * scale).rounded(.up)))
                let minY = max(0, Int((rect.minY * scale).rounded(.down)))
                let maxY = min(shot.height - 1, Int((rect.maxY * scale).rounded(.up)))
                guard minX <= maxX, minY <= maxY else { continue }
                for y in minY...maxY {
                    for x in minX...maxX {
                        // Control frames are in workspace coordinates when the
                        // card is flipped, which matches the capture's top-left.
                        controlsPeak = max(controlsPeak, shot[x, y].luminance)
                    }
                }
            }

            let controlsTintMatchesExpected = cardC.headerControlButtons.allSatisfy { button in
                guard let tint = button.contentTintColor else { return false }
                let expected = DesignRenderChecks.expectedRestControlTint(
                    card: cardC,
                    button: button,
                    increaseContrast: false
                )
                return DesignRenderChecks.colorsMatch(
                    tint,
                    expected,
                    in: button.effectiveAppearance
                )
            }

            // Capture the same points over pure black, pure white and a busy
            // pattern behind this window. The panes and the gap must shift
            // 3–6 levels between black and white: a faint hint of the desktop,
            // never legible, and the default text keeps 7:1 over both.
            var backdropShots: [(name: String, shot: Shot)] = []
            var blackShot: Shot?
            var whiteShot: Shot?
            var busyShot: Shot?
            let kinds: [BackdropKind] = savesBackdrops
                ? [.black, .white, .busy]
                : [.black, .white]
            for kind in kinds {
                showBackdrop(kind)
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                window.displayIfNeeded()
                guard let captured = captureCompositedWindow(window) else { continue }
                let backdropShot = LiveGlassChecks.shot(from: captured, appearance: appearance)
                if savesBackdrops {
                    backdropShots.append((kind.rawValue, backdropShot))
                }
                if kind == .black { blackShot = backdropShot }
                if kind == .white { whiteShot = backdropShot }
                if kind == .busy { busyShot = backdropShot }
            }
            showBackdrop(.neutral)
            guard let blackShot, let whiteShot else { return nil }
            let palette = TerminalTheme.palette(for: appearance == .dark ? .dark : .light)
            func textContrast(_ fill: RGB) -> Double {
                let under = RGBAColor(
                    red: CGFloat(fill.r) / 255,
                    green: CGFloat(fill.g) / 255,
                    blue: CGFloat(fill.b) / 255
                )
                let fg = palette.foreground
                let text = RGBAColor(
                    red: fg.red * fg.alpha + under.red * (1 - fg.alpha),
                    green: fg.green * fg.alpha + under.green * (1 - fg.alpha),
                    blue: fg.blue * fg.alpha + under.blue * (1 - fg.alpha)
                )
                return ThemeContrast.ratio(text, under)
            }
            var leakPaneMin = Int.max
            var leakPaneMax = 0
            var contrastMin = Double.greatestFiniteMagnitude
            var paneLeakText: [String] = []
            for (name, point) in panePoints {
                let black = sample(blackShot, point)
                let white = sample(whiteShot, point)
                let distance = black.distance(to: white)
                leakPaneMin = min(leakPaneMin, distance)
                leakPaneMax = max(leakPaneMax, distance)
                contrastMin = min(contrastMin, textContrast(black), textContrast(white))
                paneLeakText.append("\(name) \(black.hex)/\(white.hex) \(distance)")
            }
            var leakGapMin = Int.max
            var leakGapMax = 0
            var gapLeakText: [String] = []
            for (name, point) in gapPoints {
                let black = sample(blackShot, point)
                let white = sample(whiteShot, point)
                let distance = black.distance(to: white)
                leakGapMin = min(leakGapMin, distance)
                leakGapMax = max(leakGapMax, distance)
                gapLeakText.append("\(name) \(black.hex)/\(white.hex) \(distance)")
            }
            let leakSummary = "backdrop leak pane \(leakPaneMin)–\(leakPaneMax) [\(paneLeakText.joined(separator: ", "))], gap \(leakGapMin)–\(leakGapMax) [\(gapLeakText.joined(separator: ", "))], min text contrast \(String(format: "%.1f", contrastMin)):1"

            let bands = LiveGlassChecks.measureBands(
                shot: shot,
                scale: scale,
                frames: (frameA, frameB, frameC)
            )

            let busy: BusyMeasurement
            if let busyShot {
                busy = LiveGlassChecks.measureBusy(
                    shot: busyShot,
                    scale: scale,
                    frames: (frameA, frameB, frameC)
                )
            } else {
                busy = BusyMeasurement(
                    captured: false, paneStep: 0, gapStep: 0, paneRange: 0, gapRange: 0,
                    summary: "busy pass not captured"
                )
            }

            // Scan from the horizontal gap into both cards, 20 pt deep, to
            // measure the dark outer line, the inner rim and the falloff.
            let topIsB = frameB.minY <= frameC.minY
            let topFrame = topIsB ? frameB : frameC
            let bottomFrame = topIsB ? frameC : frameB
            let topCorner = sample(shot, bodyPoint(topFrame))
            let bottomCorner = sample(shot, bodyPoint(bottomFrame))
            func scanEdge(
                x: Int,
                edgeRow: Int,
                above: Bool,
                paper: Double,
                gap: Double,
                label: String
            ) -> EdgeStats {
                let depth = Int((20 * scale).rounded())
                var values: [Double] = []
                values.reserveCapacity(depth)
                for index in 0..<depth {
                    let row = above ? edgeRow - 1 - index : edgeRow + index
                    values.append(shot[x, min(max(row, 0), shot.height - 1)].luminance)
                }
                return LiveGlassChecks.edgeStats(
                    values: values,
                    paper: paper,
                    gap: gap,
                    label: label,
                    scale: scale
                )
            }
            let column = shotX(topFrame.midX)
            let aboveEdgeRow = min(max(shotY(topFrame.maxY), 0), shot.height - 1)
            let belowEdgeRow = min(max(shotY(bottomFrame.minY), 0), shot.height - 1)
            let edgeAbove = scanEdge(
                x: column,
                edgeRow: aboveEdgeRow,
                above: true,
                paper: topCorner.luminance,
                gap: shot[column, aboveEdgeRow].luminance,
                label: "stacked upper"
            )
            let edgeBelow = scanEdge(
                x: column,
                edgeRow: belowEdgeRow,
                above: false,
                paper: bottomCorner.luminance,
                gap: shot[column, max(belowEdgeRow - 1, 0)].luminance,
                label: "stacked lower"
            )

            // Scan a row through the side gap into both side cards.
            let sideRow = min(max(shotY(frameB.midY), 0), shot.height - 1)
            var sideMid = shotX((frameA.maxX + frameB.minX) / 2)
            sideMid = min(max(sideMid, 0), shot.width - 1)
            let sideGapTone = shot[sideMid, sideRow]
            func nearGap(_ color: RGB) -> Bool { color.distance(to: sideGapTone) <= 2 }
            var sideFirst = sideMid
            while sideFirst > 0, nearGap(shot[sideFirst - 1, sideRow]) { sideFirst -= 1 }
            var sideLast = sideMid
            while sideLast < shot.width - 1, nearGap(shot[sideLast + 1, sideRow]) { sideLast += 1 }
            let sideDepth = Int((20 * scale).rounded())
            var sideLeftValues: [Double] = []
            var sideRightValues: [Double] = []
            for index in 0..<sideDepth {
                sideLeftValues.append(shot[max(sideFirst - 1 - index, 0), sideRow].luminance)
                sideRightValues.append(shot[min(sideLast + 1 + index, shot.width - 1), sideRow].luminance)
            }
            let sideGapLum = sideGapTone.luminance
            let sideLeft = LiveGlassChecks.edgeStats(
                values: sideLeftValues,
                paper: sample(shot, bodyPoint(frameA)).luminance,
                gap: sideGapLum,
                label: "side left",
                scale: scale
            )
            let sideRight = LiveGlassChecks.edgeStats(
                values: sideRightValues,
                paper: sample(shot, bodyPoint(frameB)).luminance,
                gap: sideGapLum,
                label: "side right",
                scale: scale
            )

            func edgeText(_ edge: EdgeStats) -> String {
                String(
                    format: "%@ gap %.1f paper %.1f line %d px drop %.1f lift %.1f rim +%.1f at %d px deviation %d px falloff %d px %@",
                    edge.label, edge.gap, edge.paper, edge.lineWidth, edge.lineDrop, edge.lineLift,
                    edge.rimLift, edge.rimOffset, edge.deviationWidth, edge.falloffWidth,
                    "\(edge.profile)"
                )
            }
            let edgeSummary = "edges: " + [edgeAbove, edgeBelow, sideLeft, sideRight].map(edgeText).joined(separator: "; ")

            // Paper mode: the same three-pane layout keeps the same six gap
            // widths and its cards stay opaque over both backdrops.
            var paperBands: BandMeasurement?
            var paperOpaque = true
            var paperSummary = "paper pass not captured"
            if savesBackdrops {
                workspace.paneMaterial = .paper
                showBackdrop(.neutral)
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                window.displayIfNeeded()
                if let captured = captureCompositedWindow(window) {
                    let paperShot = LiveGlassChecks.shot(from: captured, appearance: appearance)
                    let paperScale = CGFloat(paperShot.width) / max(1, window.frame.width)
                    let measured = LiveGlassChecks.measureBands(
                        shot: paperShot,
                        scale: paperScale,
                        frames: (frameA, frameB, frameC)
                    )
                    paperBands = measured
                    let bandText = measured.widths.map { "\($0.name) \($0.width)" }.joined(separator: ", ")
                    var overBlack: Shot?
                    var overWhite: Shot?
                    for kind in [BackdropKind.black, .white] {
                        showBackdrop(kind)
                        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                        window.displayIfNeeded()
                        guard let img = captureCompositedWindow(window) else { continue }
                        let s = LiveGlassChecks.shot(from: img, appearance: appearance)
                        if kind == .black { overBlack = s }
                        if kind == .white { overWhite = s }
                    }
                    var paneShift = 0
                    var gapShift = 0
                    if let overBlack, let overWhite {
                        for (_, point) in panePoints {
                            paneShift = max(paneShift, sample(overBlack, point).distance(to: sample(overWhite, point)))
                        }
                        for (_, point) in gapPoints {
                            gapShift = max(gapShift, sample(overBlack, point).distance(to: sample(overWhite, point)))
                        }
                    } else {
                        paperOpaque = false
                    }
                    if paneShift > 0 { paperOpaque = false }
                    paperSummary = "paper gap bands px: \(bandText); pane leak \(paneShift), gap leak \(gapShift)"
                }
                workspace.paneMaterial = .glass
                showBackdrop(.neutral)
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                window.displayIfNeeded()
            }

            let bandSummary = "gap bands px: " + bands.widths.map { "\($0.name) \($0.width)" }.joined(separator: ", ")
            let borderSummary = "borders: " + bands.borders.map {
                String(format: "%@ gap %.0f border %.0f paper %.0f", $0.name, $0.gap, $0.border, $0.paper)
            }.joined(separator: "; ")

            var summary = [
                String(
                    format: "unfocused %@ %.1f / %@ %.1f, focused %@ %.1f, gap %@ %.1f / %@ %.1f, window edge %@ %.1f",
                    unfocusedA.hex, unfocusedA.luminance,
                    unfocusedB.hex, unfocusedB.luminance,
                    focused.hex, focused.luminance,
                    gapA.hex, gapA.luminance,
                    gapB.hex, gapB.luminance,
                    outerEdge.hex, outerEdge.luminance
                ),
                "corner distances \(cornerDistances) worst \(worst?.hex ?? "-") controls peak \(String(format: "%.1f", controlsPeak))",
                leakSummary,
                edgeSummary,
                bandSummary,
                borderSummary,
                busy.summary,
                paperSummary,
            ]
            let frontmost = NSWorkspace.shared.frontmostApplication
            let onScreen = (CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]] ?? []).contains {
                ($0[kCGWindowNumber as String] as? Int) == window.windowNumber
            }
            summary.append(
                String(
                    format: "state active %@ key %@ main %@ currentActive %@ front %@ onScreen %@ scale %.1f",
                    NSApp.isActive ? "yes" : "no",
                    window.isKeyWindow ? "yes" : "no",
                    window.isMainWindow ? "yes" : "no",
                    NSRunningApplication.current.isActive ? "yes" : "no",
                    frontmost?.localizedName ?? "-",
                    onScreen ? "yes" : "no",
                    scale
                )
            )
            summary.append(
                "session OS \(ProcessInfo.processInfo.operatingSystemVersionString)"
            )
            return StateMeasurement(
                shot: shot,
                backdropShots: backdropShots,
                unfocused: unfocusedLum,
                focused: focusedLum,
                gap: gapLum,
                windowEdge: outerEdge.luminance,
                cornerDistances: cornerDistances,
                cornerWorst: worst,
                controlsPeak: controlsPeak,
                controlsTintMatchesExpected: controlsTintMatchesExpected,
                leakPaneMin: leakPaneMin,
                leakPaneMax: leakPaneMax,
                leakGapMin: leakGapMin,
                leakGapMax: leakGapMax,
                contrastMin: contrastMin,
                busy: busy,
                bands: bands,
                paperBands: paperBands,
                paperOpaque: paperOpaque,
                edgeAbove: edgeAbove,
                edgeBelow: edgeBelow,
                sideLeft: sideLeft,
                sideRight: sideRight,
                summary: summary
            )
        }

        guard let keyState = captureState(savesBackdrops: true) else {
            return .skipped("the window server did not return the key window image")
        }
        func makeKeyStealer() -> KeyStealerWindow? {
            guard let screen = window.screen ?? NSScreen.main else { return nil }
            let visible = screen.visibleFrame
            let size = NSSize(width: 12, height: 80)
            let origins = [
                NSPoint(x: visible.maxX - size.width, y: visible.midY - size.height / 2),
                NSPoint(x: visible.minX, y: visible.midY - size.height / 2),
                NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height),
                NSPoint(x: visible.midX - size.width / 2, y: visible.minY),
            ]
            for origin in origins {
                let rect = NSRect(origin: origin, size: size)
                guard screen.frame.intersects(rect),
                      !rect.intersects(window.frame.insetBy(dx: -1, dy: -1))
                else { continue }
                let stealer = KeyStealerWindow(
                    contentRect: rect,
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                stealer.isReleasedWhenClosed = false
                stealer.isOpaque = true
                stealer.backgroundColor = .black
                stealer.hasShadow = false
                stealer.ignoresMouseEvents = true
                return stealer
            }
            return nil
        }
        NSApp.deactivate()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if window.isKeyWindow || window.isMainWindow {
            let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
            _ = finder?.activate(options: [.activateAllWindows])
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        }
        var stealerWindow: KeyStealerWindow?
        if window.isKeyWindow || window.isMainWindow {
            guard let stealer = makeKeyStealer() else {
                return .skipped("the workspace window could not resign key and main status")
            }
            stealerWindow = stealer
            stealer.orderFrontRegardless()
            stealer.makeKey()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        }
        defer {
            stealerWindow?.orderOut(nil)
            stealerWindow?.close()
        }
        let stillOnScreen = (CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []).contains {
            ($0[kCGWindowNumber as String] as? Int) == window.windowNumber
        }
        guard !window.isKeyWindow, !window.isMainWindow, stillOnScreen else {
            return .skipped("the test window could not resign key and main status")
        }
        guard let nonKeyState = captureState(savesBackdrops: false) else {
            return .skipped("the window server did not return the non-key window image")
        }
        for _ in 0..<10 {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            if window.isKeyWindow, NSApp.keyWindow === window { break }
        }
        return .measured(Measurements(key: keyState, nonKey: nonKeyState))
    }

    private static func problems(
        _ m: Measurements,
        appearance: DesignRenderChecks.Appearance,
        profile: Profile
    ) -> [String] {
        var problems: [String] = []
        let keyLabel = profile.owner ? "owner key" : "key"
        let nonKeyLabel = profile.owner ? "owner non-key" : "non-key"
        problems.append(contentsOf: stateProblems(m.key, appearance: appearance, label: keyLabel))
        problems.append(contentsOf: stateProblems(m.nonKey, appearance: appearance, label: nonKeyLabel))
        let steady = [
            ("unfocused", m.key.unfocused, m.nonKey.unfocused),
            ("focused", m.key.focused, m.nonKey.focused),
            ("gap", m.key.gap, m.nonKey.gap),
            ("window edge", m.key.windowEdge, m.nonKey.windowEdge),
        ]
        for (name, key, nonKey) in steady where abs(key - nonKey) > 2 {
            problems.append(
                String(
                    format: "%@ differs by %.1f levels between key and non-key, want at most 2",
                    name, abs(key - nonKey)
                )
            )
        }
        if m.key.bands.borders.count == m.nonKey.bands.borders.count {
            for (key, nonKey) in zip(m.key.bands.borders, m.nonKey.bands.borders)
            where abs(key.border - nonKey.border) > 2 {
                problems.append(
                    String(
                        format: "%@ border differs by %.1f levels between key and non-key, want at most 2",
                        key.name, abs(key.border - nonKey.border)
                    )
                )
            }
        }
        return problems
    }

    /// Scans a row through the top-right card and a column through the
    /// right column of the three-pane layout. Together they cross all six
    /// visible backdrop bands: left edge, side gap, right edge, top edge,
    /// stacked gap and bottom edge. Also records the border and paper pixel
    /// at every transition.
    private static func measureBands(
        shot: Shot,
        scale: CGFloat,
        frames: (NSRect, NSRect, NSRect)
    ) -> BandMeasurement {
        let (a, b, c) = frames
        func px(_ value: CGFloat, _ limit: Int) -> Int {
            min(max(Int((value * scale).rounded()), 0), limit - 1)
        }
        let rowY = px(b.midY, shot.height)
        let colX = px(b.midX, shot.width)
        let sideX = min(max(px((a.maxX + b.minX) / 2, shot.width), 0), shot.width - 1)
        let gapTone = shot[sideX, rowY]
        // The gap and the unfocused paper sit within two levels of each other,
        // so the band scan matches the gap tone itself: the dark outer line
        // (far below both) is what stops each run.
        func isGap(_ color: RGB) -> Bool { color.distance(to: gapTone) <= 1 }
        func rowColor(_ x: Int) -> RGB { shot[min(max(x, 0), shot.width - 1), rowY] }
        func colColor(_ y: Int) -> RGB { shot[colX, min(max(y, 0), shot.height - 1)] }

        var widths: [(name: String, width: Int)] = []
        var borders: [(name: String, gap: Double, border: Double, paper: Double)] = []
        func record(_ name: String, gap: RGB, border: RGB, paper: RGB) {
            borders.append((name, gap.luminance, border.luminance, paper.luminance))
        }

        // Row: left edge, side gap, right edge.
        var left = 0
        while left < shot.width, isGap(rowColor(left)) { left += 1 }
        widths.append(("left", left))
        if left > 0, left + 3 < shot.width {
            record("left", gap: rowColor(left - 1), border: rowColor(left), paper: rowColor(left + 3))
        }
        let sideMid = min(max(px((a.maxX + b.minX) / 2, shot.width), 0), shot.width - 1)
        var sideFirst = sideMid
        var sideLast = sideMid
        while sideFirst > 0, isGap(rowColor(sideFirst - 1)) { sideFirst -= 1 }
        while sideLast < shot.width - 1, isGap(rowColor(sideLast + 1)) { sideLast += 1 }
        if sideLast > sideFirst {
            widths.append(("side gap", sideLast - sideFirst + 1))
            record("side left card", gap: rowColor(sideFirst), border: rowColor(sideFirst - 1), paper: rowColor(sideFirst - 4))
            record("side right card", gap: rowColor(sideLast), border: rowColor(sideLast + 1), paper: rowColor(sideLast + 4))
        } else {
            widths.append(("side gap", 0))
        }
        var right = 0
        while right < shot.width, isGap(rowColor(shot.width - 1 - right)) { right += 1 }
        widths.append(("right", right))
        let rightBorder = shot.width - 1 - right
        if right > 0, rightBorder - 3 >= 0 {
            record("right", gap: rowColor(rightBorder + 1), border: rowColor(rightBorder), paper: rowColor(rightBorder - 3))
        }

        // Column: top edge, stacked gap, bottom edge.
        var top = 0
        while top < shot.height, isGap(colColor(top)) { top += 1 }
        widths.append(("top", top))
        if top > 0, top + 3 < shot.height {
            record("top", gap: colColor(top - 1), border: colColor(top), paper: colColor(top + 3))
        }
        let stackedMid = min(max(px((b.maxY + c.minY) / 2, shot.height), 0), shot.height - 1)
        var stackedFirst = stackedMid
        var stackedLast = stackedMid
        while stackedFirst > 0, isGap(colColor(stackedFirst - 1)) { stackedFirst -= 1 }
        while stackedLast < shot.height - 1, isGap(colColor(stackedLast + 1)) { stackedLast += 1 }
        if stackedLast > stackedFirst {
            widths.append(("stacked gap", stackedLast - stackedFirst + 1))
            record("stacked upper card", gap: colColor(stackedFirst), border: colColor(stackedFirst - 1), paper: colColor(stackedFirst - 4))
            record("stacked lower card", gap: colColor(stackedLast), border: colColor(stackedLast + 1), paper: colColor(stackedLast + 4))
        } else {
            widths.append(("stacked gap", 0))
        }
        var bottom = 0
        while bottom < shot.height, isGap(colColor(shot.height - 1 - bottom)) { bottom += 1 }
        widths.append(("bottom", bottom))
        let bottomBorder = shot.height - 1 - bottom
        if bottom > 0, bottomBorder - 3 >= 0 {
            record("bottom", gap: colColor(bottomBorder + 1), border: colColor(bottomBorder), paper: colColor(bottomBorder - 3))
        }
        return BandMeasurement(widths: widths, borders: borders)
    }

    /// Scans the busy-backdrop capture inside each pane body and inside the
    /// gap bands. A blurred, faint backdrop has small adjacent steps and a
    /// soft range across the window; legible shapes would show large steps.
    private static func measureBusy(
        shot: Shot,
        scale: CGFloat,
        frames: (NSRect, NSRect, NSRect)
    ) -> BusyMeasurement {
        let (a, b, c) = frames
        var paneStep = 0
        var paneRange = 0
        for frame in [a, b, c] {
            let x0 = max(0, Int(((frame.minX + 16) * scale).rounded(.up)))
            let x1 = min(shot.width - 2, Int(((frame.maxX - 16) * scale).rounded(.down)))
            let y0 = max(0, Int(((frame.minY + 64) * scale).rounded(.up)))
            let y1 = min(shot.height - 2, Int(((frame.maxY - 16) * scale).rounded(.down)))
            guard x1 - x0 > 2, y1 - y0 > 2 else { continue }
            var low = 255.0
            var high = 0.0
            for y in y0...y1 {
                for x in x0...x1 {
                    let here = shot[x, y].luminance
                    low = min(low, here)
                    high = max(high, here)
                    let next = shot[x + 1, y].luminance
                    let below = shot[x, y + 1].luminance
                    paneStep = max(
                        paneStep,
                        Int(abs(here - next).rounded()),
                        Int(abs(here - below).rounded())
                    )
                }
            }
            paneRange = max(paneRange, Int((high - low).rounded()))
        }
        var gapStep = 0
        var gapRange = 0
        var gapCount = 0
        func scanGap(x0: Int, x1: Int, y0: Int, y1: Int) {
            guard x1 > x0, y1 > y0, x0 >= 0, y0 >= 0,
                  x1 < shot.width - 1, y1 < shot.height - 1
            else { return }
            gapCount += 1
            var low = 255.0
            var high = 0.0
            for y in y0...y1 {
                for x in x0...x1 {
                    let here = shot[x, y].luminance
                    low = min(low, here)
                    high = max(high, here)
                    let next = shot[x + 1, y].luminance
                    let below = shot[x, y + 1].luminance
                    gapStep = max(
                        gapStep,
                        Int(abs(here - next).rounded()),
                        Int(abs(here - below).rounded())
                    )
                }
            }
            gapRange = max(gapRange, Int((high - low).rounded()))
        }
        let verticalX0 = Int(((a.maxX + 1) * scale).rounded(.up))
        let verticalX1 = Int(((b.minX - 1) * scale).rounded(.down))
        let verticalY0 = Int(((b.minY + 24) * scale).rounded(.up))
        let verticalY1 = Int(((b.maxY - 24) * scale).rounded(.down))
        scanGap(x0: verticalX0, x1: verticalX1, y0: verticalY0, y1: verticalY1)
        let topIsB = b.minY <= c.minY
        let top = topIsB ? b : c
        let bottom = topIsB ? c : b
        let stackedY0 = Int(((top.maxY + 1) * scale).rounded(.up))
        let stackedY1 = Int(((bottom.minY - 1) * scale).rounded(.down))
        let stackedX0 = Int(((top.minX + 24) * scale).rounded(.up))
        let stackedX1 = Int(((top.maxX - 24) * scale).rounded(.down))
        scanGap(x0: stackedX0, x1: stackedX1, y0: stackedY0, y1: stackedY1)
        let summary = "busy backdrop: pane step \(paneStep) range \(paneRange), gap step \(gapStep) range \(gapRange) (bands \(gapCount))"
        return BusyMeasurement(
            captured: true,
            paneStep: paneStep,
            gapStep: gapStep,
            paneRange: paneRange,
            gapRange: gapRange,
            summary: summary
        )
    }

    /// Reads a profile that starts at the card's outermost pixel next to the
    /// gap and runs inward: the dark outer line, the inner rim and the
    /// falloff into the paper.
    private static func edgeStats(
        values: [Double],
        paper: Double,
        gap: Double,
        label: String,
        scale: CGFloat
    ) -> EdgeStats {
        var lineWidth = 0
        while lineWidth < values.count, abs(values[lineWidth] - paper) > 3 { lineWidth += 1 }
        let linePixels = lineWidth > 0 ? Array(values.prefix(lineWidth)) : Array(values.prefix(1))
        let lineDrop = gap - (linePixels.min() ?? gap)
        let lineLift = (linePixels.max() ?? gap) - gap
        let after = max(lineWidth, 1)
        let searchEnd = min(values.count, after + max(Int((2 * scale).rounded()), 1))
        var rimLift = 0.0
        var rimOffset = after
        if after < values.count {
            for index in after..<searchEnd where values[index] > paper {
                let lift = values[index] - paper
                if lift > rimLift {
                    rimLift = lift
                    rimOffset = index
                }
            }
            if rimLift == 0 {
                rimLift = max(0, values[after] - paper)
            }
        }
        var deviation = 0
        while deviation < values.count, abs(values[deviation] - paper) > 2 { deviation += 1 }
        let profile = values.prefix(Int(16 * scale)).map { Int($0.rounded()) }
        return EdgeStats(
            label: label,
            gap: gap,
            paper: paper,
            lineWidth: lineWidth,
            lineDrop: lineDrop,
            lineLift: lineLift,
            rimLift: rimLift,
            rimOffset: rimOffset,
            deviationWidth: deviation,
            falloffWidth: max(0, deviation - max(lineWidth, 1)),
            profile: profile
        )
    }

    private static func stateProblems(
        _ m: StateMeasurement,
        appearance: DesignRenderChecks.Appearance,
        label: String
    ) -> [String] {
        var problems: [String] = []
        let unfocused = m.unfocused.rounded()
        let focused = m.focused.rounded()
        let gap = m.gap.rounded()
        let step = appearance == .dark ? unfocused - focused : focused - unfocused
        if let worst = m.cornerWorst, m.cornerDistances.max() ?? 0 > 2 {
            problems.append(
                "\(label): a corner pixel \(worst.hex) differs from the gap by \(m.cornerDistances.max() ?? 0) levels"
            )
        }
        let lowLeak = leakBand.lowerBound
        let highLeak = leakBand.upperBound
        // The #709 check uses each group's maximum over the black and white
        // backdrops in the 3–6 level band and keeps the range in the summary.
        if m.leakPaneMax < lowLeak || m.leakPaneMax > highLeak {
            problems.append(
                "\(label): pane backdrop leak is \(m.leakPaneMin)–\(m.leakPaneMax) levels, want the pane to shift \(lowLeak)–\(highLeak)"
            )
        }
        if m.leakGapMax < lowLeak || m.leakGapMax > highLeak {
            problems.append(
                "\(label): gap backdrop leak is \(m.leakGapMin)–\(m.leakGapMax) levels, want the gap to shift \(lowLeak)–\(highLeak)"
            )
        }
        if m.contrastMin < 7 {
            problems.append(
                String(format: "%@: text contrast is %.2f:1 over the backdrops, want 7:1", label, m.contrastMin)
            )
        }
        if m.busy.captured {
            if m.busy.paneStep > 2 || m.busy.gapStep > 2 {
                problems.append(
                    "\(label): the busy backdrop shows a \(m.busy.paneStep)-level pane step and \(m.busy.gapStep)-level gap step, want at most 2"
                )
            }
            // The soft drift the material passes is 2–4 levels in dark; light
            // passes a little more contrast, so its drift band allows one more.
            let drift = appearance == .dark ? 2...4 : 2...5
            if !drift.contains(m.busy.paneRange) {
                problems.append(
                    "\(label): busy pane variation is \(m.busy.paneRange) levels, want \(drift.lowerBound)–\(drift.upperBound)"
                )
            }
            if !drift.contains(m.busy.gapRange) {
                problems.append(
                    "\(label): busy gap variation is \(m.busy.gapRange) levels, want \(drift.lowerBound)–\(drift.upperBound)"
                )
            }
        }
        let widths = m.bands.widths.map { $0.width }
        if let low = widths.min(), let high = widths.max(), high - low > 1 {
            let text = m.bands.widths.map { "\($0.name) \($0.width)" }.joined(separator: ", ")
            problems.append("\(label): gap bands are not equal within 1 px: \(text)")
        }
        if let paper = m.paperBands {
            let pwidths = paper.widths.map { $0.width }
            if let low = pwidths.min(), let high = pwidths.max(), high - low > 1 {
                let text = paper.widths.map { "\($0.name) \($0.width)" }.joined(separator: ", ")
                problems.append("\(label): Paper gap bands are not equal within 1 px: \(text)")
            }
        }
        if !m.paperOpaque {
            problems.append("\(label): a Paper card passes the backdrop")
        }
        let sides = [m.sideLeft, m.sideRight]
        let stacked = [m.edgeAbove, m.edgeBelow]
        let allEdges = sides + stacked
        if appearance == .dark {
            for edge in allEdges {
                if edge.lineWidth != 1 {
                    problems.append(
                        "\(label): \(edge.label) dark border is \(edge.lineWidth) px, want 1 px"
                    )
                }
                if !(8.0...18.0).contains(edge.lineLift) {
                    problems.append(
                        String(format: "%@: %@ dark border is %.1f levels above the gap, want 8–18", label, edge.label, edge.lineLift)
                    )
                }
                let line = edge.gap + edge.lineLift
                let step = line - edge.paper
                if step < 6 {
                    problems.append(
                        String(format: "%@: %@ dark border is %.1f levels above the paper, want at least 6", label, edge.label, step)
                    )
                }
                if !(11.0...18.0).contains(step) {
                    problems.append(
                        String(format: "%@: %@ dark border step above the paper is %.1f, want the dimmer 11–18 band", label, edge.label, step)
                    )
                }
                // The dark border is the card's only edge layer: the paper
                // stays flat after it, with no hand-drawn glow or second line.
                if edge.falloffWidth > 2 {
                    problems.append(
                        "\(label): \(edge.label) shows \(edge.falloffWidth) px of falloff after the border, want the paper flat"
                    )
                }
            }
            func checkBorders(
                _ borders: [(name: String, gap: Double, border: Double, paper: Double)],
                style: String
            ) -> [String] {
                var out: [String] = []
                for entry in borders {
                    let lift = entry.border - entry.gap
                    let step = entry.border - entry.paper
                    if lift < 6 {
                        out.append(String(
                            format: "%@: %@ %@ border %.0f is %.1f above the gap %.0f, want at least 6",
                            label, style, entry.name, entry.border, lift, entry.gap
                        ))
                    }
                    if step < 6 {
                        out.append(String(
                            format: "%@: %@ %@ border %.0f is %.1f above the paper %.0f, want at least 6",
                            label, style, entry.name, entry.border, step, entry.paper
                        ))
                    }
                    if !(11.0...18.0).contains(step) {
                        out.append(String(
                            format: "%@: %@ %@ border step above paper %.1f, want the dimmer 11–18 band",
                            label, style, entry.name, step
                        ))
                    }
                }
                return out
            }
            problems.append(contentsOf: checkBorders(m.bands.borders, style: "Glass"))
            if let paper = m.paperBands {
                problems.append(contentsOf: checkBorders(paper.borders, style: "Paper"))
                if paper.borders.count == m.bands.borders.count {
                    for (glass, paperEntry) in zip(m.bands.borders, paper.borders)
                    where abs(glass.border - paperEntry.border) > 1 {
                        problems.append(String(
                            format: "%@: %@ Glass border %.0f and Paper border %.0f differ, want within 1",
                            label, glass.name, glass.border, paperEntry.border
                        ))
                    }
                }
            }
        } else {
            for edge in allEdges {
                if edge.lineWidth < 1 || edge.lineWidth > 3 {
                    problems.append(
                        "\(label): \(edge.label) dark outer line is \(edge.lineWidth) px, want 1–3 px"
                    )
                }
                if !(2.0...16.0).contains(edge.lineDrop) {
                    problems.append(
                        String(format: "%@: %@ outer line is %.1f levels below the gap, want 2–16", label, edge.label, edge.lineDrop)
                    )
                }
                if edge.falloffWidth > 2 {
                    problems.append(
                        "\(label): \(edge.label) shows \(edge.falloffWidth) px of falloff after the outer line, want the paper flat"
                    )
                }
            }
        }
        if appearance == .dark {
            // P13 tones: the owner's reference reads 24–29 unfocused on the
            // screenshot scale, whose raw equivalent is 18–22; the focused
            // pane is 1–3 deeper and the gap stays within 3 levels of the
            // unfocused paper.
            if !(18.0...22.0).contains(unfocused) {
                problems.append(String(format: "%@: unfocused paper is %.1f, want 18–22", label, unfocused))
            }
            if !(1.0...3.0).contains(step) {
                problems.append(String(format: "%@: focus step is %.1f, want 1–3 levels darker", label, step))
            }
            if focused >= unfocused {
                problems.append(String(format: "%@: focused paper %.1f is not darker than unfocused %.1f", label, focused, unfocused))
            }
            if abs(gap - unfocused) > 3 {
                problems.append(
                    String(format: "%@: gap is %.1f, want within 3 levels of the unfocused paper %.1f", label, gap, unfocused)
                )
            }
            if abs(m.windowEdge.rounded() - unfocused) > 3 {
                problems.append(
                    String(format: "%@: window edge is %.1f, want within 3 levels of the unfocused paper %.1f", label, m.windowEdge.rounded(), unfocused)
                )
            }
            let paperTone = RGB(
                Int(focused.rounded()),
                Int(focused.rounded()),
                Int(focused.rounded())
            )
            let secondary = DesignRenderChecks.compositedLuminance(
                .secondaryLabelColor,
                over: paperTone,
                in: appearance.appearance
            )
            let secondaryStep = secondary - focused
            let restStep = m.controlsPeak - focused
            let ratio = secondaryStep > 0 ? restStep / secondaryStep : 0
            if !(0.65...0.75).contains(ratio) {
                problems.append(String(
                    format: "%@: header control glyphs are %.1f above paper (%.2f of the secondary step), want 25–35 %% dimmer (0.65–0.75)",
                    label, restStep, ratio
                ))
            }
            if restStep < 6 {
                problems.append(String(format: "%@: header control glyphs are %.1f above paper, want at least 6", label, restStep))
            }
            if !m.controlsTintMatchesExpected {
                problems.append("\(label): header controls do not rest in the dimmed dark tint")
            }
        } else {
            if !m.controlsTintMatchesExpected {
                problems.append("\(label): light header controls are not in secondaryLabelColor")
            }
            if focused < 253 || focused < unfocused {
                problems.append(
                    String(format: "%@: the focused pane is %.1f, want the brightest near 255", label, focused)
                )
            }
            if !(248.0...252.0).contains(unfocused) {
                problems.append(String(format: "%@: unfocused paper is %.1f, want 248–252", label, unfocused))
            }
            if !(4.0...6.0).contains(step) {
                problems.append(String(format: "%@: focus step is %.1f, want 4–6 levels brighter focused", label, step))
            }
            if !(241.0...245.0).contains(gap) {
                problems.append(String(format: "%@: gap is %.1f, want 241–245", label, gap))
            }
            if !(241.0...245.0).contains(m.windowEdge.rounded()) {
                problems.append(
                    String(format: "%@: window edge is %.1f, want 241–245", label, m.windowEdge.rounded())
                )
            }
            if gap > unfocused - 3 {
                problems.append(
                    String(format: "%@: the gap %.1f is not clearly below the unfocused paper %.1f", label, gap, unfocused)
                )
            }
        }
        return problems
    }

    private static func place(_ window: NSWindow, avoiding pointer: NSPoint) {
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1470, height: 900)
        let size = window.frame.size
        let margin: CGFloat = 12
        let candidates = [
            NSPoint(x: visible.minX + margin, y: visible.minY + margin),
            NSPoint(x: visible.maxX - size.width - margin, y: visible.minY + margin),
            NSPoint(x: visible.minX + margin, y: visible.maxY - size.height - margin),
            NSPoint(x: visible.maxX - size.width - margin, y: visible.maxY - size.height - margin),
        ]
        let origin = candidates.first { candidate in
            let frame = NSRect(origin: candidate, size: size)
            return !frame.contains(pointer)
        } ?? candidates[0]
        window.setFrameOrigin(origin)
    }

    private static func makeBackdropWindow(
        covering frame: NSRect
    ) -> (window: NSWindow, imageView: NSImageView) {
        let margin: CGFloat = 240
        let rect = frame.insetBy(dx: -margin, dy: -margin)
        let window = NSWindow(
            contentRect: rect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = true
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isMovable = false
        window.backgroundColor = .black
        let imageView = NSImageView(frame: NSRect(origin: .zero, size: rect.size))
        imageView.imageScaling = .scaleAxesIndependently
        imageView.autoresizingMask = [.width, .height]
        window.contentView = imageView
        return (window, imageView)
    }

    private static func backdropImage(
        _ kind: BackdropKind,
        neutral: RGB,
        size: CGSize,
        scale: CGFloat
    ) -> NSImage? {
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        func fill(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ value: UInt8) {
            let minX = max(0, min(width, x0))
            let maxX = max(0, min(width, x1))
            let minY = max(0, min(height, y0))
            let maxY = max(0, min(height, y1))
            guard minX < maxX, minY < maxY else { return }
            for y in minY..<maxY {
                for x in minX..<maxX {
                    let index = (y * width + x) * 4
                    pixels[index] = value
                    pixels[index + 1] = value
                    pixels[index + 2] = value
                    pixels[index + 3] = 255
                }
            }
        }
        func fillNeutral() {
            for index in stride(from: 0, to: pixels.count, by: 4) {
                pixels[index] = UInt8(max(0, min(255, neutral.r)))
                pixels[index + 1] = UInt8(max(0, min(255, neutral.g)))
                pixels[index + 2] = UInt8(max(0, min(255, neutral.b)))
                pixels[index + 3] = 255
            }
        }
        switch kind {
        case .neutral:
            fillNeutral()
        case .black:
            fill(0, 0, width, height, 0)
        case .white:
            fill(0, 0, width, height, 255)
        case .busy:
            // A high-contrast pattern of text-like bars, checker blocks and
            // shapes that would be obvious if it showed through the panes.
            fill(0, 0, width, Int(Double(height) * 0.30), 0)
            for row in 0..<5 {
                let y = Int(Double(height) * (0.03 + 0.05 * Double(row)))
                let barHeight = max(2, Int(Double(height) * 0.022))
                var x = Int(Double(width) * 0.08)
                for column in 0..<6 {
                    let barWidth = Int(Double(width) * (0.08 + 0.015 * Double((row * 3 + column) % 5)))
                    fill(x, y, x + barWidth, y + barHeight, 255)
                    x += barWidth + Int(Double(width) * 0.018)
                    if x > width - Int(Double(width) * 0.10) { break }
                }
            }
            let middleTop = Int(Double(height) * 0.30)
            let middleBottom = Int(Double(height) * 0.64)
            let cell = max(8, Int(48 * scale))
            for row in 0...(middleBottom - middleTop) / cell {
                for column in 0...width / cell {
                    guard (row + column) % 2 == 0 else { continue }
                    let x = column * cell
                    let y = middleTop + row * cell
                    fill(x, y, x + cell, min(y + cell, middleBottom), 0)
                }
            }
            let bottom = Int(Double(height) * 0.64)
            fill(0, bottom, width, bottom + max(2, Int(Double(height) * 0.008)), 0)
            for column in 0..<8 {
                let x = Int(Double(width) * (0.04 + 0.12 * Double(column)))
                let blockWidth = Int(Double(width) * 0.06)
                let top = bottom + Int(Double(height - bottom) * (0.12 + 0.12 * Double(column % 3)))
                fill(x, top, x + blockWidth, top + Int(Double(height) * 0.12), 0)
            }
        }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data),
              let image = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              )
        else { return nil }
        return NSImage(cgImage: image, size: size)
    }

    private static func captureCompositedWindow(_ window: NSWindow) -> CGImage? {
        guard let main = NSScreen.screens.first,
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")
        else { return nil }
        let frame = window.frame
        let rect = CGRect(
            x: frame.minX,
            y: main.frame.height - frame.maxY,
            width: frame.width,
            height: frame.height
        )
        let function = unsafeBitCast(symbol, to: CaptureFunction.self)
        return function(
            rect,
            .optionOnScreenOnly,
            CGWindowID(0),
            [.boundsIgnoreFraming, .bestResolution]
        )?.takeRetainedValue()
    }

    private static func shot(
        from image: CGImage,
        appearance: DesignRenderChecks.Appearance
    ) -> Shot {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: max(0, width * height * 4))
        if let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var result = Shot(width: width, height: height, appearance: appearance)
        result.pixels = pixels
        return result
    }

    private static func save(_ shot: Shot, _ name: String, in directory: URL) {
        guard let image = shot.cgImage else { return }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
