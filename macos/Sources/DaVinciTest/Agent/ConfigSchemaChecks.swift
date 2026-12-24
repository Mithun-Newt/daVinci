import AppKit
@testable import DaVinciKit
import Foundation

@MainActor
enum ConfigSchemaChecks {
    static func run(_ check: (String, Bool) -> Void) {
        schemaTableChecks(check)
        settingsMappingChecks(check)
        exportSchema(check)
        endpointChecks(check)
    }

    // MARK: - The table

    private static func schemaTableChecks(_ check: (String, Bool) -> Void) {
        let entries = ConfigSchema.entries
        let keys = entries.map(\.key)
        check(
            "config schema: every key appears once",
            entries.count > 40 && Set(keys).count == keys.count
        )
        let defaults = AppConfig.default
        let defaultsOK = entries.allSatisfy { entry in
            guard let read = ConfigSchema.read(entry.key, from: defaults) else { return false }
            return read == entry.defaultValue && !entry.description.isEmpty && entry.description.count <= 160
        }
        check("config schema: every default is the value the app runs with", defaultsOK)

        // Every default renders back through the loader and reads the same.
        var roundTrips = true
        var boolMessages = true
        var rangeMessages = true
        var enumMessages = true
        for entry in entries {
            guard let rendered = ConfigSchema.render(entry.defaultValue),
                  let parsed = try? ConfigLoader.parse(Data("\(entry.key) = \(rendered)\n".utf8)),
                  let value = ConfigSchema.read(entry.key, from: parsed),
                  value == entry.defaultValue
            else {
                roundTrips = false
                continue
            }
            switch entry.type {
            case .bool:
                do {
                    _ = try ConfigLoader.parse(Data("\(entry.key) = maybe\n".utf8))
                    boolMessages = false
                } catch let error as ConfigError {
                    if error.reason != "\(entry.key) must be true or false" { boolMessages = false }
                } catch {
                    boolMessages = false
                }
            case .int, .double:
                // terminal.font.thickness clamps by design instead of rejecting.
                if let maximum = entry.maximum, entry.key != "terminal.font.thickness" {
                    let over =
                        entry.type == .int
                        ? String(Int(maximum) + 1)
                        : String(maximum + 0.5)
                    do {
                        _ = try ConfigLoader.parse(Data("\(entry.key) = \(over)\n".utf8))
                        rangeMessages = false
                    } catch let error as ConfigError {
                        if error.reason.isEmpty { rangeMessages = false }
                    } catch {
                        rangeMessages = false
                    }
                }
            case .enumeration:
                do {
                    _ = try ConfigLoader.parse(Data("\(entry.key) = \"not-a-value\"\n".utf8))
                    enumMessages = false
                } catch let error as ConfigError {
                    if error.reason.isEmpty { enumMessages = false }
                } catch {
                    enumMessages = false
                }
            case .string:
                break
            }
        }
        check("config schema: every default round-trips through the loader", roundTrips)
        check(
            "config schema: the loader rejects wrong booleans, out-of-range numbers and unknown enums with its own messages",
            boolMessages && rangeMessages && enumMessages
        )

        let personOnly = Set(entries.filter(\.personOnly).map(\.key))
        check(
            "config schema: person-only keys are exactly the owner's list",
            personOnly == ["agent.endpoint"]
        )
        let removedPrefix = "ask"
        check(
            "config schema: no removed Ask keys remain",
            !keys.contains { $0.split(separator: ".").first == Substring(removedPrefix) }
        )
        let legacy = """
        \(removedPrefix).enabled = true
        \(removedPrefix).brain = "codex"
        \(removedPrefix).showSteps = false
        \(removedPrefix).voice.engine = "apple"
        shortcut.ask = "none"
        shortcut.settings-ask = "none"
        appearance = "dark"
        """
        let legacyConfig = try? ConfigLoader.parse(Data(legacy.utf8))
        check(
            "config schema: a file with old Ask keys loads and ignores them",
            legacyConfig?.appearance == .dark
        )
        let notLive = Set(entries.filter { !$0.live }.map(\.key))
        check(
            "config schema: every Settings control and schema key applies live",
            notLive.isEmpty
        )
    }

    // MARK: - Settings controls

    private static func settingsMappingChecks(_ check: (String, Bool) -> Void) {
        let map = ConfigSchema.settingsControlKeys
        let controls = SettingsControl.allCases
        check(
            "config schema: every Settings control maps to exactly one key",
            controls.allSatisfy { map[$0.rawValue] != nil }
                && Set(map.values).count == controls.count
                && map.count == controls.count
        )
        check(
            "config schema: every mapped key exists in the table",
            map.values.allSatisfy { ConfigSchema.entry(for: $0) != nil }
        )
        // The same controls the Settings UI reports, through its public list.
        var reported = Set<String>()
        for section in SettingsView.sectionNames {
            reported.formUnion(SettingsView.controls(in: section))
        }
        check(
            "config schema: the Settings UI's own control list is all mapped",
            reported.allSatisfy { map[$0] != nil }
        )
        let perSection = SettingsPane.allCases.flatMap { $0.controls.map(\.rawValue) }
        check(
            "config schema: a Settings control never appears in two panes",
            Set(perSection).count == perSection.count
        )
    }

    // MARK: - Generated schema for the CLI

    private static func exportSchema(_ check: (String, Bool) -> Void) {
        let payload: [String: Any] = [
            "version": ConfigLoader.schemaVersion,
            "keys": ConfigSchema.entries.map { jsonObject($0.json) },
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys]
        ) else {
            check("config schema: exports config-schema.json", false)
            return
        }
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resources = root.appendingPathComponent("Resources", isDirectory: true)
        let output = resources.appendingPathComponent("config-schema.json")
        var text = data
        text.append(UInt8(ascii: "\n"))
        let wrote = (try? FileManager.default.createDirectory(
            at: resources,
            withIntermediateDirectories: true
        )) != nil && (try? text.write(to: output, options: .atomic)) != nil
        let parsed = (try? Data(contentsOf: output))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let keys = parsed?["keys"] as? [[String: Any]] ?? []
        let names = Set(keys.compactMap { $0["key"] as? String })
        check(
            "config schema: exports config-schema.json for the CLI",
            wrote && names.contains("agent.endpoint") && names.contains("agents.claude.command")
                && names.contains("appearance")
        )
    }

    private static func jsonObject(_ value: JSONValue) -> Any {
        switch value {
        case .null: return NSNull()
        case .bool(let flag): return flag
        case .number(let number):
            if number == number.rounded(), abs(number) < 9_007_199_254_740_992 {
                return Int(number)
            }
            return number
        case .string(let text): return text
        case .array(let items): return items.map(jsonObject)
        case .object(let members): return members.mapValues(jsonObject)
        }
    }

    // MARK: - Endpoint

    private static func handle(
        _ method: String,
        _ params: JSONValue,
        _ context: AgentCallContext = AgentCallContext(clientKind: "test")
    ) -> Result<JSONValue, AgentError>? {
        runMainTask {
            await AgentRouter.shared.handle(method: method, params: params, context: context)
        }
    }

    private static func endpointChecks(_ check: (String, Bool) -> Void) {
        let previousStateDir = getenv("DAVINCI_STATE_DIR").map { String(cString: $0) }
        let stateDir = NSTemporaryDirectory() + "davinci-agent-config-\(getpid())"
        try? FileManager.default.removeItem(atPath: stateDir)
        try? FileManager.default.createDirectory(atPath: stateDir, withIntermediateDirectories: true)
        setenv("DAVINCI_STATE_DIR", stateDir, 1)

        let url = ConfigFile.defaultURL()
        let store = ConfigStore(url: url)
        let registry = AgentWindowRegistry.shared
        let previousConfiguration = registry.configuration
        let previousReload = registry.reloadConfiguration
        let model = SettingsModel(url: url, config: store.config)
        registry.configuration = { store.config }
        registry.reloadConfiguration = { store.reload() }
        store.onChange = { config in model.applyExternal(config) }
        store.start()
        _ = pumpUntil { store.config == .default && FileManager.default.fileExists(atPath: url.path) }
        AgentConsentGate.shared.reset()
        AgentConsentGate.shared.answerPrompt = { _ in true }

        let socket = AgentTestSocket.fresh("config")
        guard AppEndpoint.start(socketPath: socket.path),
              let client = AgentTestClient(path: socket.path),
              client.handshake(clientKind: "test") != nil
        else {
            check("config schema: the endpoint starts for config checks", false)
            AppEndpoint.stop()
            return
        }
        defer {
            client.close()
            AppEndpoint.stop()
            AgentConsentGate.shared.reset()
            AgentConsentGate.shared.answerPrompt = nil
            registry.configuration = previousConfiguration
            registry.reloadConfiguration = previousReload
            if let previousStateDir {
                setenv("DAVINCI_STATE_DIR", previousStateDir, 1)
            } else {
                unsetenv("DAVINCI_STATE_DIR")
            }
            try? FileManager.default.removeItem(atPath: stateDir)
        }

        // config.schema
        if let schema = pumpRequest(client, "config.schema"), let keys = schema.result?["keys"]?.arrayValue {
            let byKey = Dictionary(
                uniqueKeysWithValues: keys.compactMap { entry -> (String, JSONValue)? in
                    guard let key = entry["key"]?.stringValue else { return nil }
                    return (key, entry)
                }
            )
            let appearance = byKey["appearance"]
            check(
                "config schema: config.schema names types, ranges, defaults, live and personOnly",
                keys.count == ConfigSchema.entries.count
                    && appearance?["type"]?.stringValue == "enum"
                    && appearance?["values"]?.arrayValue?.count == 3
                    && appearance?["default"]?.stringValue == "system"
                    && appearance?["live"]?.boolValue == true
                    && appearance?["personOnly"]?.boolValue == false
                    && (appearance?["description"]?.stringValue?.isEmpty == false)
                    && byKey["agent.endpoint"]?["personOnly"]?.boolValue == true
                    && byKey["terminal.font.size"]?["min"]?.numberValue == 8
                    && byKey["terminal.font.size"]?["max"]?.numberValue == 72
                    && byKey["notifications.volume"]?["type"]?.stringValue == "int"
            )
        } else {
            check("config schema: config.schema names types, ranges, defaults, live and personOnly", false)
        }

        // config.get
        let subset = pumpRequest(client, 
            "config.get",
            .object(["keys": .array([.string("terminal.font.size"), .string("pane.material")])])
        )
        check(
            "config schema: config.get returns the requested keys",
            subset?.result?["values"]?["terminal.font.size"]?.numberValue == 12
                && subset?.result?["values"]?["pane.material"]?.stringValue == "glass"
                && subset?.result?["values"]?.objectValue?.count == 2
        )
        let all = pumpRequest(client, "config.get")
        check(
            "config schema: config.get with no keys returns the whole file",
            all?.result?["values"]?.objectValue?.count == ConfigSchema.values(for: .default).count
        )
        let badGet = pumpRequest(client, "config.get", .object(["keys": .array([.string("no.such.key")])]))
        check(
            "config schema: config.get rejects an unknown key",
            badGet?.errorCode == "invalid_params"
        )

        // config.set applies through the writer and the live store.
        let spacing = pumpRequest(client, 
            "config.set",
            .object(["key": .string("pane.spacing"), "value": .string("compact")])
        )
        check(
            "config schema: config.set returns key, value, previous and applied",
            spacing?.result?["key"]?.stringValue == "pane.spacing"
                && spacing?.result?["value"]?.stringValue == "compact"
                && spacing?.result?["previous"]?.stringValue == "comfortable"
                && spacing?.result?["applied"]?.boolValue == true
        )
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let fileText = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        check(
            "config schema: a set shows in Settings and keeps the file's comments",
            store.config.paneSpacing == .compact && model.paneSpacing == .compact
                && fileText.contains("pane.spacing = \"compact\"")
                && fileText.contains("# daVinci configuration")
        )

        // config.undo restores the previous value.
        let undo = pumpRequest(client, "config.undo")
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        check(
            "config schema: config.undo restores the previous value",
            undo?.result?["key"]?.stringValue == "pane.spacing"
                && undo?.result?["value"]?.stringValue == "comfortable"
                && store.config.paneSpacing == .comfortable && model.paneSpacing == .comfortable
        )
        let nothing = pumpRequest(client, "config.undo")
        check("config schema: config.undo with nothing recorded answers not_found", nothing?.errorCode == "not_found")

        // Hostile values are rejected with the loader's message.
        let hostile = pumpRequest(client, 
            "config.set",
            .object(["key": .string("terminal.font.size"), "value": .number(100)])
        )
        check(
            "config schema: a hostile value is rejected with the loader's message",
            hostile?.errorCode == "invalid_params"
                && (hostile?.errorMessage?.contains("terminal.font.size must be a number from 8 through 72") ?? false)
                && store.config.terminalFontSize == 12
        )
        let wrongType = pumpRequest(client, 
            "config.set",
            .object(["key": .string("appearance"), "value": .number(5)])
        )
        check(
            "config schema: a wrongly typed value is rejected by the loader",
            wrongType?.errorCode == "invalid_params"
                && wrongType?.errorMessage == "appearance must be a quoted string"
        )
        let unknown = pumpRequest(client, 
            "config.set",
            .object(["key": .string("no.such.key"), "value": .bool(true)])
        )
        check(
            "config schema: an unknown key is rejected",
            unknown?.errorCode == "invalid_params"
                && (unknown?.errorMessage?.contains("unknown setting") ?? false)
        )

        // Person-only keys never change from an agent.
        let personOnlyDenied = pumpRequest(client, 
            "config.set",
            .object(["key": .string("agent.endpoint"), "value": .bool(false)])
        )
        let personOnlyFile = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        check(
            "config schema: config.set refuses person-only keys with denied and person_only",
            personOnlyDenied?.errorCode == "denied"
                && personOnlyDenied?.errorReason == "person_only"
                && store.config.agentEndpoint == true
                && !personOnlyFile.contains("agent.endpoint = false")
        )
        for key in ConfigSchema.entries.filter(\.personOnly).map(\.key) {
            let refused = pumpRequest(client, 
                "config.set",
                .object(["key": .string(key), "value": .string("x")])
            )
            if refused?.errorCode != "denied" || refused?.errorReason != "person_only" {
                check("config schema: \(key) is person-only from an agent", false)
                return
            }
        }
        check("config schema: every person-only key refuses agent changes", true)

        // A custom agent command is a real key too.
        let agent = pumpRequest(client, 
            "config.set",
            .object(["key": .string("agents.claude.command"), "value": .string("claude {task} --x")])
        )
        check(
            "config schema: agent commands set and read through the schema",
            agent?.result?["applied"]?.boolValue == true
                && store.config.agentCommands["claude"] == "claude {task} --x"
        )
        let readBack = pumpRequest(client, 
            "config.get",
            .object(["keys": .array([.string("agents.claude.command")])])
        )
        check(
            "config schema: config.get reads an agent command",
            readBack?.result?["values"]?["agents.claude.command"]?.stringValue == "claude {task} --x"
        )
    }
}
