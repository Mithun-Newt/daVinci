import Darwin
import Foundation

/// One harness row in Settings › Agents and `setup.status`. The names come
/// from the config's `agents.<name>.command` keys, so a configured agent adds
/// a row without another list in code.
public struct HarnessStatus: Equatable, Sendable, Identifiable {
    public let name: String
    public let installed: Bool
    public let configured: Bool
    public let skillInstalled: Bool

    public init(name: String, installed: Bool, configured: Bool, skillInstalled: Bool) {
        self.name = name
        self.installed = installed
        self.configured = configured
        self.skillInstalled = skillInstalled
    }

    public var id: String { name }

    /// The harness's product name when the CLI knows it; otherwise its key.
    public var title: String {
        switch name {
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "opencode": "opencode"
        default: name
        }
    }

    public var detail: String {
        guard installed else { return "Not installed" }
        if configured && skillInstalled { return "Installed and configured" }
        if configured { return "Installed; skill not copied" }
        return "Installed; not set up"
    }
}

/// What Settings › Agents and `setup.status` report: whether the app endpoint
/// answers, and which configured harnesses are installed and already point at
/// daVinci's MCP server and skill.
public struct SetupStatus: Equatable, Sendable {
    public let endpointUp: Bool
    public let socketPath: String
    public let harnesses: [HarnessStatus]

    public static let empty = SetupStatus(endpointUp: false, socketPath: "", harnesses: [])

    public init(endpointUp: Bool, socketPath: String, harnesses: [HarnessStatus]) {
        self.endpointUp = endpointUp
        self.socketPath = socketPath
        self.harnesses = harnesses
    }

    public var endpointDetail: String {
        endpointUp
            ? "Running. Agents can drive daVinci now."
            : "Not running. Open daVinci with agent.endpoint on."
    }

    public var jsonValue: JSONValue {
        .object([
            "endpoint_up": .bool(endpointUp),
            "socket": .string(socketPath),
            "harnesses": .array(harnesses.map { harness in
                .object([
                    "name": .string(harness.name),
                    "title": .string(harness.title),
                    "installed": .bool(harness.installed),
                    "configured": .bool(harness.configured),
                    "skill": .bool(harness.skillInstalled),
                ])
            }),
        ])
    }
}

/// Reads the endpoint socket, PATH and each harness's config files off the
/// main thread. Every result is derived from disk or the socket at call time.
public enum SetupStatusReader {
    public static let endpointFileName = "app.sock"

    /// The harnesses `davinci setup` knows how to configure (the setup table).
    public static let setupHarnesses: Set<String> = ["claude", "codex", "opencode"]

    /// The Codex MCP entry forwards these pane variables; Codex otherwise
    /// passes only a small environment to MCP servers.
    public static let codexEnvVars = ["DAVINCI_PANE", "DAVINCI_SOCKET", "TERM_PROGRAM"]

    public static func appSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        if let explicit = nonEmpty(environment["DAVINCI_APP_SOCKET"]) { return explicit }
        let daemon: String
        if let custom = nonEmpty(environment["DAVINCI_SOCKET"]) {
            daemon = custom
        } else if let state = nonEmpty(environment["DAVINCI_STATE_DIR"]) {
            daemon = URL(fileURLWithPath: state).appendingPathComponent("run/davincid.sock").path
        } else {
            daemon = home.appendingPathComponent("Library/Application Support/daVinci/run/davincid.sock").path
        }
        let directory = (daemon as NSString).deletingLastPathComponent
        return (directory as NSString).appendingPathComponent(endpointFileName)
    }

    /// The CLI inside the running app bundle (`Contents/Resources/bin/davinci`).
    /// Nil for an unbundled test process or a build without the CLI.
    public static func bundledCLIPath(bundle: Bundle = .main) -> String? {
        for candidate in bundleResourceCandidates(bundle, relative: "bin/davinci") {
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return canonicalPath(candidate.path)
            }
        }
        return nil
    }

    /// The skill the app ships with, inside the bundle.
    public static func bundledSkillURL(bundle: Bundle = .main) -> URL? {
        for candidate in bundleResourceCandidates(bundle, relative: "skills/davinci/SKILL.md") {
            if FileManager.default.isReadableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    public static func bundledSkillData(bundle: Bundle = .main) -> Data? {
        guard let url = bundledSkillURL(bundle: bundle) else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    private static func bundleResourceCandidates(_ bundle: Bundle, relative: String) -> [URL] {
        var candidates: [URL] = []
        if let resources = bundle.resourceURL {
            candidates.append(resources.appendingPathComponent(relative))
        }
        candidates.append(
            bundle.bundleURL
                .appendingPathComponent("Contents/Resources", isDirectory: true)
                .appendingPathComponent(relative)
        )
        return candidates
    }

    public static func snapshot(
        commands: [String: String],
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        cliPath: String? = nil,
        skillData: Data? = nil
    ) -> SetupStatus {
        let socketPath = appSocketPath(environment: environment, home: home)
        let endpointUp = canConnect(toSocketAt: socketPath)
        let folders = installFolders(home: home, environment: environment)
        let harnesses = commands.keys.sorted().map { name in
            let program = programName(in: commands[name] ?? "")
            let installed = isInstalled(program: program, folders: folders)
            let configured: Bool
            if let cliPath {
                configured = entryMatches(name: name, home: home, cliPath: cliPath)
            } else {
                configured = hasMCPEntry(name: name, home: home)
            }
            let skillInstalled: Bool
            if let skillData {
                skillInstalled = skillMatches(name: name, home: home, skillData: skillData)
            } else {
                skillInstalled = hasSkill(name: name, home: home)
            }
            return HarnessStatus(
                name: name,
                installed: installed,
                configured: configured,
                skillInstalled: skillInstalled
            )
        }
        return SetupStatus(endpointUp: endpointUp, socketPath: socketPath, harnesses: harnesses)
    }

    /// True when `name` is in the setup table and its harness is configured
    /// for this CLI and skill. Installed harnesses that return false need
    /// setup.
    public static func harnessesNeedingSetup(in status: SetupStatus) -> [String] {
        status.harnesses
            .filter { harness in
                harness.installed
                    && setupHarnesses.contains(harness.name)
                    && !(harness.configured && harness.skillInstalled)
            }
            .map(\.name)
    }

    /// True when a Unix socket at `path` accepts a connection. A missing or
    /// stale file answers false, the same check the CLI uses to find the app.
    public static func canConnect(toSocketAt path: String) -> Bool {
        guard !path.isEmpty else { return false }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity, !bytes.contains(0) else { return false }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: capacity) { destination in
                for (index, byte) in bytes.enumerated() { destination[index] = byte }
                destination[bytes.count] = 0
            }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                connect(descriptor, socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return result == 0
    }

    static func programName(in command: String) -> String {
        let first = command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        return first.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }

    /// The folders a harness program may live in: the user's common install
    /// folders plus every absolute PATH entry the app inherited. A Finder
    /// launch has launchd's short PATH, so a harness in `~/.local/bin` would
    /// otherwise look missing.
    static func installFolders(home: URL, environment: [String: String]) -> [String] {
        var folders = [
            home.appendingPathComponent(".local/bin").path,
            home.appendingPathComponent(".opencode/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ]
        if let path = environment["PATH"] {
            for entry in path.split(separator: ":") where entry.hasPrefix("/") {
                folders.append(String(entry))
            }
        }
        return folders
    }

    static func isInstalled(program: String, folders: [String]) -> Bool {
        guard !program.isEmpty else { return false }
        if program.contains("/") {
            return FileManager.default.isExecutableFile(atPath: program)
        }
        for entry in folders where !entry.isEmpty {
            let candidate = (entry as NSString).appendingPathComponent(program)
            if FileManager.default.isExecutableFile(atPath: candidate) { return true }
        }
        return false
    }

    public static func hasMCPEntry(name: String, home: URL) -> Bool {
        switch name {
        case "claude":
            guard let root = jsonObject(at: home.appendingPathComponent(".claude.json")),
                  let servers = root["mcpServers"] as? [String: Any]
            else { return false }
            return servers["davinci"] != nil
        case "codex":
            guard let text = fileText(at: home.appendingPathComponent(".codex/config.toml")) else { return false }
            return codexSection(in: text) != nil
        case "opencode":
            guard let root = jsonObject(at: home.appendingPathComponent(".config/opencode/opencode.json")),
                  let servers = root["mcp"] as? [String: Any]
            else { return false }
            return servers["davinci"] != nil
        default:
            return false
        }
    }

    /// Whether the harness's daVinci entry points at `cliPath` (and, for
    /// Codex, forwards the pane variables).
    public static func entryMatches(name: String, home: URL, cliPath: String) -> Bool {
        let expected = canonicalPath(cliPath)
        switch name {
        case "claude":
            guard let root = jsonObject(at: home.appendingPathComponent(".claude.json")),
                  let servers = root["mcpServers"] as? [String: Any],
                  let entry = servers["davinci"] as? [String: Any],
                  let command = entry["command"] as? String,
                  canonicalPath(command) == expected,
                  let args = entry["args"] as? [String],
                  args == ["mcp"]
            else { return false }
            return true
        case "codex":
            guard let text = fileText(at: home.appendingPathComponent(".codex/config.toml")),
                  let section = codexSection(in: text),
                  let command = tomlStringValue(key: "command", in: section),
                  canonicalPath(command) == expected,
                  let envVars = tomlArrayValue(key: "env_vars", in: section),
                  codexEnvVars.allSatisfy({ envVars.contains($0) })
            else { return false }
            return true
        case "opencode":
            guard let root = jsonObject(at: home.appendingPathComponent(".config/opencode/opencode.json")),
                  let servers = root["mcp"] as? [String: Any],
                  let entry = servers["davinci"] as? [String: Any],
                  let command = entry["command"] as? [String],
                  command.count >= 2,
                  canonicalPath(command[0]) == expected,
                  command[1] == "mcp"
            else { return false }
            return true
        default:
            return false
        }
    }

    public static func hasSkill(name: String, home: URL) -> Bool {
        guard let relative = skillRelativePath(for: name) else { return false }
        return FileManager.default.fileExists(atPath: home.appendingPathComponent(relative).path)
    }

    static func skillMatches(name: String, home: URL, skillData: Data) -> Bool {
        guard let relative = skillRelativePath(for: name) else { return false }
        let url = home.appendingPathComponent(relative)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        return data == skillData
    }

    private static func skillRelativePath(for name: String) -> String? {
        switch name {
        case "claude": ".claude/skills/davinci/SKILL.md"
        case "codex": ".agents/skills/davinci/SKILL.md"
        case "opencode": ".config/opencode/skills/davinci/SKILL.md"
        default: nil
        }
    }

    /// The body of `[mcp_servers.davinci]` up to the next table header.
    static func codexSection(in text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        var collecting = false
        var body: [String] = []
        for line in lines {
            let beforeComment = line.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
            let trimmed = beforeComment.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                if collecting { break }
                if trimmed == "[mcp_servers.davinci]" {
                    collecting = true
                    continue
                }
                continue
            }
            if collecting { body.append(line) }
        }
        return collecting ? body.joined(separator: "\n") : nil
    }

    private static func tomlStringValue(key: String, in section: String) -> String? {
        for line in section.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            let prefix = "\(key)"
            guard text.hasPrefix(prefix) else { continue }
            let rest = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            guard rest.hasPrefix("=") else { continue }
            let value = rest.dropFirst().trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 else { return nil }
            let inner = value.dropFirst().dropLast()
            var out = ""
            var escaped = false
            for character in inner {
                if escaped {
                    switch character {
                    case "n": out.append("\n")
                    case "r": out.append("\r")
                    case "t": out.append("\t")
                    default: out.append(character)
                    }
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else {
                    out.append(character)
                }
            }
            return out
        }
        return nil
    }

    private static func tomlArrayValue(key: String, in section: String) -> [String]? {
        for line in section.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            let prefix = "\(key)"
            guard text.hasPrefix(prefix) else { continue }
            let rest = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            guard rest.hasPrefix("=") else { continue }
            let value = rest.dropFirst().trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("["), value.hasSuffix("]") else { return nil }
            let inner = value.dropFirst().dropLast()
            return inner.split(separator: ",").compactMap { item in
                let token = item.trimmingCharacters(in: .whitespaces)
                guard token.hasPrefix("\""), token.hasSuffix("\""), token.count >= 2 else { return nil }
                return String(token.dropFirst().dropLast())
            }
        }
        return nil
    }

    static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func jsonObject(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func fileText(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
