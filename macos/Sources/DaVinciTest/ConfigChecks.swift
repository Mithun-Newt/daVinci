import DaVinciKit
import Foundation
import Input
import TerminalView
import Workspace

@MainActor
enum ConfigChecks {
    static func run(_ check: (String, Bool) -> Void) {
        betaChecks(check)
        paletteGreyChecks(check)
        parserChecks(check)
        interfaceSettingChecks(check)
        stubChecks(check)
        fileChecks(check)
        retentionChecks(check)
        liveReloadChecks(check)
    }

    private static func betaChecks(_ check: (String, Bool) -> Void) {
        check(
            "config: schema version is pinned for the beta",
            ConfigLoader.schemaVersion == 1
        )

        let activeKeys = ConfigLoader.defaultFile.split(separator: "\n").compactMap {
            line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
                let equals = trimmed.firstIndex(of: "=")
            else { return nil }
            return String(trimmed[..<equals]).trimmingCharacters(in: .whitespaces)
        }
        check(
            "config: active keys match schema version 1",
            activeKeys == [
                "appearance",
                "window.restoreFrames",
                "terminal.font.family",
                "terminal.font.size",
                "history.save",
                "window.showOnLaunch",
                "terminal.copyOnSelect",
                "developer.mode",
            ]
        )
    }

    private static func paletteGreyChecks(_ check: (String, Bool) -> Void) {
        check(
            "config: adaptive greys default on and are documented",
            AppConfig.default.adaptiveGreys
                && ConfigLoader.defaultFile.contains("# terminal.palette.adaptiveGreys = true")
        )
        check(
            "config: terminal.palette.adaptiveGreys = false parses",
            (try? ConfigLoader.parse(Data("terminal.palette.adaptiveGreys = false\n".utf8)))?
                .adaptiveGreys == false
        )
        check(
            "config: terminal.palette.adaptiveGreys rejects a non-boolean",
            parseError("terminal.palette.adaptiveGreys = \"no\"\n") != nil
        )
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

    private static func parserChecks(_ check: (String, Bool) -> Void) {
        let empty = try? ConfigLoader.parse(Data())
        check("config: an empty file is the default", empty == AppConfig.default)
        check(
            "config: the default terminal weight is regular",
            AppConfig.default.terminalFontWeight == .automatic
                && ConfigLoader.defaultFile.contains("terminal.font.size = 12")
        )

        let comments = """
        # a commented file
        # with no settings

        """
        check(
            "config: comments and blank lines are the default",
            (try? ConfigLoader.parse(Data(comments.utf8))) == AppConfig.default
        )

        let full = """
        # appearance
        appearance = "dark" # inline comment
        window.restoreFrames = false
        terminal.font.family = "SF Mono" # spaces are preserved
        terminal.font.size = 15.5
        history.save = false

        """
        do {
            let config = try ConfigLoader.parse(Data(full.utf8))
            check(
                "config: every setting parses",
                config.appearance == .dark
                    && config.restoreWindowFrames == false
                    && config.terminalFontFamily == "SF Mono"
                    && config.terminalFontSize == 15.5
                    && config.historySave == false
            )
        } catch {
            check("config: every setting parses", false)
        }

        let crlf = "appearance = \"light\"\r\nwindow.restoreFrames = true\r\n"
        check(
            "config: CRLF line endings parse",
            (try? ConfigLoader.parse(Data(crlf.utf8)))?.appearance == .light
        )

        let bom = "\u{FEFF}appearance = \"dark\"\n"
        check(
            "config: a UTF-8 byte-order mark is accepted",
            (try? ConfigLoader.parse(Data(bom.utf8)))?.appearance == .dark
        )

        let hashInString = "terminal.font.family = \"A#B\" # comment\n"
        check(
            "config: a hash inside a string is not a comment",
            (try? ConfigLoader.parse(Data(hashInString.utf8)))?.terminalFontFamily == "A#B"
        )

        let escaped = "terminal.font.family = \"A\\\"B\\\\C\"\n"
        check(
            "config: escaped quotes and backslashes parse",
            (try? ConfigLoader.parse(Data(escaped.utf8)))?.terminalFontFamily == "A\"B\\C"
        )

        func parsedWeight(_ line: String) -> TerminalFontWeight? {
            (try? ConfigLoader.parse(Data("terminal.font.weight = \(line)\n".utf8)))?.terminalFontWeight
        }
        check(
            "config: terminal.font.weight takes any weight from 1 to 1000",
            parsedWeight("450") == TerminalFontWeight(450)
                && parsedWeight("1") == TerminalFontWeight(1)
                && parsedWeight("1000") == TerminalFontWeight(1000)
        )
        check(
            "config: an empty terminal weight keeps the face's own",
            parsedWeight("\"\"") == .automatic && TerminalFontWeight.automatic.value == nil
        )
        check(
            "config: the earlier weight names still read as CSS weights",
            parsedWeight("\"light\"") == TerminalFontWeight(300)
                && parsedWeight("\"regular\"") == TerminalFontWeight(400)
                && parsedWeight("\"medium\"") == TerminalFontWeight(500)
        )

        for bad in ["\"heavy\"", "0", "1001", "4.5"] {
            let badWeightError = parseError("# line 1\nterminal.font.weight = \(bad)\n")
            check(
                "config: terminal weight \(bad) is refused and names its line",
                badWeightError?.line == 2
                    && badWeightError?.description.contains("terminal.font.weight") == true
            )
        }

        let unknown = "# line 1\nappearance = \"system\"\n\nnope = true\n"
        let unknownError = parseError(unknown)
        check(
            "config: an unknown setting names its line",
            unknownError?.line == 4
                && unknownError?.description.hasPrefix("line 4:") == true
                && unknownError?.description.contains("nope") == true
        )

        let duplicate = "appearance = \"dark\"\nappearance = \"light\"\n"
        check(
            "config: a duplicate setting is rejected on its line",
            parseError(duplicate)?.line == 2
        )

        check(
            "config: a line without an equals sign is rejected",
            parseError("appearance \"dark\"\n")?.line == 1
        )

        check(
            "config: an invalid boolean is rejected",
            parseError("window.restoreFrames = yes\n")?.line == 1
        )
        check(
            "config: an invalid history switch is rejected",
            parseError("history.save = sometimes\n")?.line == 1
        )

        check(
            "config: an invalid appearance is rejected",
            parseError("appearance = \"purple\"\n")?.line == 1
        )

        check(
            "config: a size below the bound is rejected",
            parseError("terminal.font.size = 7\n")?.line == 1
        )
        check(
            "config: a size above the bound is rejected",
            parseError("terminal.font.size = 73\n")?.line == 1
        )
        check(
            "config: a non-finite size is rejected",
            parseError("terminal.font.size = nan\n")?.line == 1
        )
        check(
            "config: a non-number size is rejected",
            parseError("terminal.font.size = large\n")?.line == 1
        )

        check(
            "config: an unterminated string is rejected",
            parseError("terminal.font.family = \"Menlo\n")?.line == 1
        )
        check(
            "config: an unsupported escape is rejected",
            parseError("terminal.font.family = \"Men\\nlo\"\n")?.line == 1
        )
        check(
            "config: an unescaped inner quote is rejected",
            parseError("terminal.font.family = \"Men\"lo\"\n")?.line == 1
        )
        check(
            "config: a malformed setting name is rejected",
            parseError("terminal font = \"Menlo\"\n")?.line == 1
        )
        check(
            "config: an over-long font family is rejected",
            parseError(
                "terminal.font.family = \"\(String(repeating: "a", count: 129))\"\n"
            )?.line == 1
        )

        let overLimit = Data(repeating: 0x61, count: ConfigLoader.maxBytes + 1)
        do {
            _ = try ConfigLoader.parse(overLimit)
            check("config: an oversized file is rejected before parsing", false)
        } catch let error as ConfigError {
            check("config: an oversized file is rejected before parsing", error.line == 1)
        } catch {
            check("config: an oversized file is rejected before parsing", false)
        }

        do {
            _ = try ConfigLoader.parse(Data([0xFF]))
            check("config: invalid UTF-8 is rejected", false)
        } catch let error as ConfigError {
            check("config: invalid UTF-8 is rejected", error.line == 1)
        } catch {
            check("config: invalid UTF-8 is rejected", false)
        }

        check(
            "config: the documented default file parses to the defaults",
            (try? ConfigLoader.parse(Data(ConfigLoader.defaultFile.utf8))) == AppConfig.default
        )
        check(
            "config: the default file explains every setting",
            ConfigLoader.defaultFile.contains("appearance =")
                && ConfigLoader.defaultFile.contains("window.restoreFrames =")
                && ConfigLoader.defaultFile.contains("terminal.font.family =")
                && ConfigLoader.defaultFile.contains("terminal.font.size =")
                && ConfigLoader.defaultFile.contains("history.save =")
                && ConfigLoader.defaultFile.contains("# pane.dimInactive =")
                && ConfigLoader.defaultFile.contains("# pane.material =")
                && ConfigLoader.defaultFile.contains("# pane.headerControls =")
                && ConfigLoader.defaultFile.contains("# pane.spacing =")
                && ConfigLoader.defaultFile.contains("# pane.dimAmount =")
                && ConfigLoader.defaultFile.contains("# window.tintWithTheme =")
                && ConfigLoader.defaultFile.contains("# terminal.cursor.color =")
                && ConfigLoader.defaultFile.contains("# terminal.cursor.blink =")
                && ConfigLoader.defaultFile.contains("# terminal.mouse.hideWhileTyping =")
                && ConfigLoader.defaultFile.contains("#")
        )
    }

    private static func interfaceSettingChecks(_ check: (String, Bool) -> Void) {
        let defaults = AppConfig.default
        check(
            "config: native chrome settings default on or off as documented",
            defaults.paneDimInactive
                && defaults.paneMaterial == .glass
                && defaults.paneTranslucent
                && defaults.paneHeaderControls == .focused
                && defaults.paneSpacing == .comfortable
                && defaults.paneDimAmount == Double(DesignTokens.Focus.inactiveDim)
                && defaults.tintWithTheme
                && defaults.cursorColor == .text
                && defaults.cursorBlink
                && defaults.hideMouseWhileTyping
        )

        let parsed = """
        pane.dimInactive = false
        pane.material = "paper"
        pane.headerControls = "always"
        pane.spacing = "compact"
        pane.dimAmount = 0.4
        window.tintWithTheme = false
        terminal.cursor.color = "accent"
        terminal.cursor.blink = false
        terminal.mouse.hideWhileTyping = false

        """
        do {
            let config = try ConfigLoader.parse(Data(parsed.utf8))
            check(
                "config: the native chrome settings parse",
                !config.paneDimInactive
                    && config.paneMaterial == .paper
                    && !config.paneTranslucent
                    && config.paneHeaderControls == .always
                    && config.paneSpacing == .compact
                    && config.paneDimAmount == 0.4
                    && !config.tintWithTheme
                    && config.cursorColor == .accent
                    && !config.cursorBlink
                    && !config.hideMouseWhileTyping
            )
        } catch {
            check("config: the native chrome settings parse", false)
        }

        check(
            "config: an invalid pane switch is rejected on its line",
            parseError("appearance = \"system\"\npane.dimInactive = maybe\n")?.line == 2
        )
        check(
            "config: an invalid cursor colour is rejected on its line",
            parseError("terminal.cursor.color = \"green\"\n")?.line == 1
        )
        check(
            "config: an invalid cursor blink is rejected on its line",
            parseError("terminal.cursor.blink = 1\n")?.line == 1
        )
        check(
            "config: an invalid pointer switch is rejected on its line",
            parseError("terminal.mouse.hideWhileTyping = perhaps\n")?.line == 1
        )

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-config-interface-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(ConfigFile.fileName)

        let roundTrips: [(ConfigEdit, @Sendable (AppConfig) -> Bool)] = [
            (.boolean("pane.dimInactive", false), { !$0.paneDimInactive }),
            (.string("pane.material", "paper"), { $0.paneMaterial == .paper }),
            (.string("pane.headerControls", "always"), { $0.paneHeaderControls == .always }),
            (.string("pane.spacing", "compact"), { $0.paneSpacing == .compact }),
            (.number("pane.dimAmount", 0.4), { $0.paneDimAmount == 0.4 }),
            (.boolean("window.tintWithTheme", false), { !$0.tintWithTheme }),
            (.string("terminal.cursor.color", "accent"), { $0.cursorColor == .accent }),
            (.boolean("terminal.cursor.blink", false), { !$0.cursorBlink }),
            (.boolean("terminal.mouse.hideWhileTyping", false), { !$0.hideMouseWhileTyping }),
        ]
        for (edit, matches) in roundTrips {
            switch ConfigWriter.write([edit], to: url) {
            case .success:
                switch ConfigFile.load(at: url, createIfMissing: false) {
                case .success(let config):
                    check("config: \(edit.key) writes and reads back", matches(config))
                case .failure:
                    check("config: \(edit.key) writes and reads back", false)
                }
            case .failure:
                check("config: \(edit.key) writes and reads back", false)
            }
        }
    }

    private static func stubChecks(_ check: (String, Bool) -> Void) {
        let terminal = TerminalView()
        let input = TerminalInputView()
        let workspace = SplitWorkspaceView(splitLayout: SplitLayout(pane: .random()))
        let defaults = AppConfig.default
        check(
            "config: view stubs keep inert documented defaults",
            terminal.cursorBlinkEnabled == defaults.cursorBlink
                && terminal.cursorUsesAccentColor == (defaults.cursorColor == .accent)
                && terminal.backgroundAlpha == 1
                && input.hidesPointerWhileTyping == defaults.hideMouseWhileTyping
                && workspace.dimsInactivePanes == defaults.paneDimInactive
                && workspace.paneMaterial == .glass
                && !workspace.headerControlsAlways
        )

        terminal.cursorBlinkEnabled = false
        terminal.cursorUsesAccentColor = true
        terminal.backgroundAlpha = 0.5
        input.hidesPointerWhileTyping = false
        workspace.dimsInactivePanes = false
        workspace.paneMaterial = .paper
        workspace.headerControlsAlways = true
        check(
            "config: setting each view stub is inert and safe",
            !terminal.cursorBlinkEnabled
                && terminal.cursorUsesAccentColor
                && terminal.backgroundAlpha == 0.5
                && !input.hidesPointerWhileTyping
                && !workspace.dimsInactivePanes
                && workspace.paneMaterial == .paper
                && workspace.headerControlsAlways
        )
        workspace.translucentPanes = true
        check(
            "config: the legacy translucent flag still maps to Glass",
            workspace.paneMaterial == .glass
        )
    }

    private static func fileChecks(_ check: (String, Bool) -> Void) {
        check(
            "config: DAVINCI_STATE_DIR selects the file",
            ConfigFile.defaultURL(environment: ["DAVINCI_STATE_DIR": "/tmp/davinci-test"])
                .path == "/tmp/davinci-test/config.toml"
        )
        check(
            "config: the release file sits in Application Support",
            ConfigFile.defaultURL(environment: [:]).path.hasSuffix(
                "/Library/Application Support/daVinci/config.toml"
            )
        )

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-config-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(ConfigFile.fileName)

        if case .success(let missing) = ConfigFile.read(at: url, createIfMissing: false) {
            check("config: a missing file reads as the default", missing == nil)
        } else {
            check("config: a missing file reads as the default", false)
        }

        if case .success = ConfigFile.read(at: url, createIfMissing: true) {
            check("config: launch creates the commented default file", FileManager.default.fileExists(atPath: url.path))
        } else {
            check("config: launch creates the commented default file", false)
        }

        do {
            let data = try Data(contentsOf: url)
            check(
                "config: the created file is the documented default",
                String(data: data, encoding: .utf8) == ConfigLoader.defaultFile
            )
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
            check("config: the created file is private", mode == 0o600)
        } catch {
            check("config: the created file is the documented default", false)
            check("config: the created file is private", false)
        }

        let saved = Data("appearance = \"dark\"\n".utf8)
        do {
            try saved.write(to: url, options: [.atomic])
            switch ConfigFile.load(at: url, createIfMissing: false) {
            case .success(let config):
                check("config: an existing file loads", config.appearance == .dark)
            case .failure:
                check("config: an existing file loads", false)
            }
        } catch {
            check("config: an existing file loads", false)
        }

        do {
            try Data("appearance = \"purple\"\n".utf8).write(to: url, options: [.atomic])
            switch ConfigFile.load(at: url, createIfMissing: false) {
            case .success:
                check("config: a bad file reports its line from disk", false)
            case .failure(let error):
                check("config: a bad file reports its line from disk", error.line == 1)
            }
        } catch {
            check("config: a bad file reports its line from disk", false)
        }

        do {
            try Data(repeating: 0x61, count: ConfigLoader.maxBytes + 1).write(
                to: url,
                options: [.atomic]
            )
            switch ConfigFile.read(at: url, createIfMissing: false) {
            case .success:
                check("config: the file read bound is enforced on disk", false)
            case .failure(let error):
                check("config: the file read bound is enforced on disk", error.line == 1)
            }
        } catch {
            check("config: the file read bound is enforced on disk", false)
        }

        let directoryURL = directory.appendingPathComponent("not-a-file-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true
            )
            switch ConfigFile.read(at: directoryURL, createIfMissing: false) {
            case .success:
                check("config: a directory at the file path is rejected", false)
            case .failure(let error):
                check(
                    "config: a directory at the file path is rejected",
                    error.reason == "not a regular file"
                )
            }
        } catch {
            check("config: a directory at the file path is rejected", false)
        }

        let blocked = directory.appendingPathComponent("blocked-\(UUID().uuidString)")
        do {
            try Data().write(to: blocked)
            let nested = blocked.appendingPathComponent(ConfigFile.fileName)
            switch ConfigFile.read(at: nested, createIfMissing: true) {
            case .success:
                check("config: a failed default-file create is reported", false)
            case .failure(let error):
                check("config: a failed default-file create is reported", error.line == 1)
            }
        } catch {
            check("config: a failed default-file create is reported", false)
        }
    }

    private static func retentionChecks(_ check: (String, Bool) -> Void) {
        var state = ConfigState()
        check("config state: starts at the default", state.config == AppConfig.default && state.lastError == nil)

        let changed = state.apply(Data("appearance = \"dark\"\n".utf8))
        check(
            "config state: a valid edit is applied",
            changed && state.config.appearance == .dark && state.lastError == nil
        )

        let failed = state.apply(Data("appearance = \"purple\"\n".utf8))
        check(
            "config state: a broken edit keeps the last good values",
            !failed && state.config.appearance == .dark && state.lastError?.line == 1
        )

        state.apply(Data("appearance = \"light\"\n".utf8))
        check(
            "config state: the next valid edit clears the old error",
            state.config.appearance == .light && state.lastError == nil
        )

        state.apply(nil)
        check(
            "config state: missing data restores every default",
            state.config == AppConfig.default && state.lastError == nil
        )
    }

    private static func liveReloadChecks(_ check: (String, Bool) -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-config-live-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(ConfigFile.fileName)
        let store = ConfigStore(url: url)
        defer {
            store.stop()
            try? FileManager.default.removeItem(at: directory)
        }

        var changes: [AppConfig] = []
        store.onChange = { changes.append($0) }
        store.start()

        check(
            "config live: launch creates the file",
            waitUntil(2) { FileManager.default.fileExists(atPath: url.path) }
        )
        check(
            "config live: the default file leaves the defaults in effect",
            waitUntil(2) { store.config == AppConfig.default }
        )

        write("appearance = \"dark\"\n", to: url)
        check(
            "config live: a valid edit applies without a relaunch",
            waitUntil(3) { store.config.appearance == .dark && store.lastError == nil }
        )

        write("appearance = \"system\"\nwindow.restoreFrames = false\n", to: url)
        check(
            "config live: a second edit applies",
            waitUntil(3) { store.config.restoreWindowFrames == false }
        )

        write("appearance = \"purple\"\n", to: url)
        check(
            "config live: a bad edit names its line",
            waitUntil(3) { store.lastError?.line == 1 }
        )
        check(
            "config live: a bad edit keeps the last good values",
            store.config.appearance == .system && store.config.restoreWindowFrames == false
        )

        write("appearance = \"light\"\n", to: url)
        check(
            "config live: fixing the file applies and clears the error",
            waitUntil(3) { store.config.appearance == .light && store.lastError == nil }
        )

        try? FileManager.default.removeItem(at: url)
        check(
            "config live: deleting the file restores the perfect default",
            waitUntil(3) { store.config == AppConfig.default && store.lastError == nil }
        )
    }

    private static func write(_ text: String, to url: URL) {
        try? Data(text.utf8).write(to: url, options: [.atomic])
    }

    private static func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }
}
