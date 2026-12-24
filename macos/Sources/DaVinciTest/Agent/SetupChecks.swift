import DaVinciKit
import Darwin
import Foundation

@MainActor
enum SetupChecks {
    static func run(_ check: (String, Bool) -> Void) {
        snapshotChecks(check)
        configReaderChecks(check)
        endpointChecks(check)
        autoSetupChecks(check)
        handlerChecks(check)
    }

    private static func snapshotChecks(_ check: (String, Bool) -> Void) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-setup-checks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let home = base.appendingPathComponent("home", isDirectory: true)
        let bin = base.appendingPathComponent("bin", isDirectory: true)
        let codexDirectory = home.appendingPathComponent(".codex", isDirectory: true)
        let skillDirectory = home.appendingPathComponent(".agents/skills/davinci", isDirectory: true)
        try? FileManager.default.createDirectory(at: codexDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: skillDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try? "[mcp_servers.davinci]\ncommand = \"/opt/davinci\"\nargs = [\"mcp\"]\n".write(
            to: codexDirectory.appendingPathComponent("config.toml"),
            atomically: true,
            encoding: .utf8
        )
        try? "---\nname: davinci\n---\n".write(
            to: skillDirectory.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        let executable = bin.appendingPathComponent("codex")
        FileManager.default.createFile(atPath: executable.path, contents: Data("#!/bin/sh\n".utf8))
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let status = SetupStatusReader.snapshot(
            commands: ["codex": "codex {task}", "claude": "claude {task}"],
            home: home,
            environment: [
                "PATH": bin.path,
                "DAVINCI_APP_SOCKET": base.appendingPathComponent("missing.sock").path,
            ]
        )
        let codex = status.harnesses.first { $0.name == "codex" }
        let claude = status.harnesses.first { $0.name == "claude" }
        check(
            "setup: codex is installed, configured and has the skill",
            codex == HarnessStatus(
                name: "codex",
                installed: true,
                configured: true,
                skillInstalled: true
            )
        )
        check(
            "setup: an uninstalled harness has no install and no config",
            claude == HarnessStatus(
                name: "claude",
                installed: false,
                configured: false,
                skillInstalled: false
            )
        )
        check("setup: a missing endpoint socket reports down", !status.endpointUp)
        check(
            "setup: harness rows follow the configured agent names",
            status.harnesses.map(\.name) == ["claude", "codex"]
        )
    }

    private static func configReaderChecks(_ check: (String, Bool) -> Void) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-setup-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let opencode = base.appendingPathComponent(".config/opencode", isDirectory: true)
        try? FileManager.default.createDirectory(at: opencode, withIntermediateDirectories: true)
        try? """
        {"mcpServers":{"davinci":{"type":"stdio","command":"/opt/davinci","args":["mcp"]}}}
        """.write(
            to: base.appendingPathComponent(".claude.json"),
            atomically: true,
            encoding: .utf8
        )
        try? """
        {"mcp":{"davinci":{"type":"local","command":["/opt/davinci","mcp"]}}}
        """.write(
            to: opencode.appendingPathComponent("opencode.json"),
            atomically: true,
            encoding: .utf8
        )
        check(
            "setup: claude config reader finds the davinci entry",
            SetupStatusReader.hasMCPEntry(name: "claude", home: base)
        )
        check(
            "setup: opencode config reader finds the davinci entry",
            SetupStatusReader.hasMCPEntry(name: "opencode", home: base)
        )
        check(
            "setup: an absent codex config is not configured",
            !SetupStatusReader.hasMCPEntry(name: "codex", home: base)
        )
        check(
            "setup: an unknown harness has no config reader",
            !SetupStatusReader.hasMCPEntry(name: "other", home: base)
        )
    }

    private static func endpointChecks(_ check: (String, Bool) -> Void) {
        let path = "/tmp/davinci-setup-\(getpid()).sock"
        unlink(path)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: capacity) { destination in
                for (index, byte) in bytes.enumerated() { destination[index] = byte }
                destination[bytes.count] = 0
            }
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                bind(descriptor, socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        let listening = bound == 0 && listen(descriptor, 1) == 0
        let connected = listening && SetupStatusReader.canConnect(toSocketAt: path)
        if descriptor >= 0 { close(descriptor) }
        unlink(path)
        check("setup: endpoint probe connects to a live socket", connected)
        check(
            "setup: endpoint probe rejects a missing socket",
            !SetupStatusReader.canConnect(
                toSocketAt: "/tmp/davinci-setup-missing-\(getpid()).sock"
            )
        )
    }

    private static func autoSetupChecks(_ check: (String, Bool) -> Void) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-auto-setup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let home = base.appendingPathComponent("home", isDirectory: true)
        let bin = base.appendingPathComponent("bin", isDirectory: true)
        let skill = base.appendingPathComponent("SKILL.md")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let skillText = "---\nname: davinci\ndescription: test\n---\n"
        try? skillText.write(to: skill, atomically: true, encoding: .utf8)
        for program in ["claude", "codex"] {
            let url = bin.appendingPathComponent(program)
            FileManager.default.createFile(atPath: url.path, contents: Data("#!/bin/sh\n".utf8))
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let environment = [
            "PATH": bin.path,
            "DAVINCI_APP_SOCKET": base.appendingPathComponent("missing.sock").path,
        ]
        let commands = [
            "claude": "claude {task}",
            "codex": "codex {task}",
            "opencode": "opencode --prompt {task}",
        ]
        let cli = "/Applications/daVinci.app/Contents/Resources/bin/davinci"

        let first = AgentAutoSetup.makePlan(
            cliPath: cli,
            skillURL: skill,
            home: home,
            environment: environment,
            commands: commands
        )
        check(
            "setup: a first install plans every installed harness in the setup table",
            first?.harnesses == ["claude", "codex"] && first?.cliPath == cli
        )

        // Write a matching Claude entry, Codex entry and skill; a re-run needs nothing.
        let claudeDir = home.appendingPathComponent(".claude/skills/davinci", isDirectory: true)
        let agentsDir = home.appendingPathComponent(".agents/skills/davinci", isDirectory: true)
        try? FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: agentsDir, withIntermediateDirectories: true)
        try? skillText.write(to: claudeDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try? skillText.write(to: agentsDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try? """
        {"theme":"dark","mcpServers":{"other":{"command":"/usr/bin/other"},"davinci":{"type":"stdio","command":"\(cli)","args":["mcp"]}}}
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        try? FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let codexConfig = codexDir.appendingPathComponent("config.toml")
        try? """
        # keep
        model = "x"

        [mcp_servers.davinci]
        command = "\(cli)"
        args = ["mcp"]
        env_vars = ["DAVINCI_PANE", "DAVINCI_SOCKET", "TERM_PROGRAM"]

        [mcp_servers.other]
        command = "other"
        """.write(to: codexConfig, atomically: true, encoding: .utf8)
        let configured = AgentAutoSetup.makePlan(
            cliPath: cli,
            skillURL: skill,
            home: home,
            environment: environment,
            commands: commands
        )
        check(
            "setup: a configured install needs no setup (re-run makes no change)",
            configured?.harnesses == []
        )

        // Codex without env_vars and a moved CLI both need setup again.
        try? """
        [mcp_servers.davinci]
        command = "\(cli)"
        args = ["mcp"]
        """.write(to: codexConfig, atomically: true, encoding: .utf8)
        let missingEnv = AgentAutoSetup.makePlan(
            cliPath: cli,
            skillURL: skill,
            home: home,
            environment: environment,
            commands: commands
        )
        check(
            "setup: a Codex entry without env_vars needs setup",
            missingEnv?.harnesses == ["codex"]
        )
        try? """
        {"mcpServers":{"davinci":{"type":"stdio","command":"/old/app/Contents/Resources/bin/davinci","args":["mcp"]}}}
        """.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        let moved = AgentAutoSetup.makePlan(
            cliPath: cli,
            skillURL: skill,
            home: home,
            environment: environment,
            commands: commands
        )
        check(
            "setup: a moved CLI needs setup again",
            moved?.harnesses == ["claude", "codex"]
        )

        // Isolated profiles never touch the person's agent configs.
        var isolatedEnvironment = environment
        isolatedEnvironment["DAVINCI_STATE_DIR"] = base.appendingPathComponent("batch/state").path
        check(
            "setup: a custom state profile never runs automatic setup",
            AgentAutoSetup.makePlan(
                cliPath: cli,
                skillURL: skill,
                home: home,
                environment: isolatedEnvironment,
                commands: commands
            ) == nil
        )
        isolatedEnvironment["DAVINCI_STATE_DIR"] = home
            .appendingPathComponent("Library/Application Support/daVinci Dev").path
        check(
            "setup: the standard dev profile allows automatic setup",
            AgentAutoSetup.makePlan(
                cliPath: cli,
                skillURL: skill,
                home: home,
                environment: isolatedEnvironment,
                commands: commands
            ) != nil
        )

        // The runner is called once per harness that needs setup, with the new CLI path.
        let calls = AutoSetupCalls()
        let auto = AgentAutoSetup(
            cliPath: cli,
            skillURL: skill,
            home: home,
            environment: environment,
            commands: commands,
            runner: { cli, harness, _, _ in calls.record(cli: cli, harness: harness) }
        )
        var finished = false
        Task { @MainActor in
            await auto.performCheck()
            finished = true
        }
        let deadline = Date().addingTimeInterval(3)
        while !finished, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        check(
            "setup: automatic setup runs the bundled CLI for each harness that needs it",
            finished && calls.values.map(\.harness) == ["claude", "codex"]
                && calls.values.allSatisfy { $0.cli == cli }
        )
    }

    private static func handlerChecks(_ check: (String, Bool) -> Void) {
        var result: JSONValue?
        var failure: String?
        Task { @MainActor in
            switch await AgentRouter.shared.handle(
                method: "setup.status",
                params: .object([:]),
                context: AgentCallContext(clientKind: "test")
            ) {
            case .success(let value): result = value
            case .failure(let error): failure = error.code
            }
        }
        let deadline = Date().addingTimeInterval(3)
        while result == nil, failure == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        let object = result?.objectValue
        let harnesses = object?["harnesses"]?.arrayValue ?? []
        check(
            "setup: setup.status answers with endpoint state and harnesses",
            failure == nil
                && object?["endpoint_up"]?.boolValue != nil
                && object?["socket"]?.stringValue != nil
                && !harnesses.isEmpty
                && harnesses.allSatisfy { $0["name"]?.stringValue != nil }
        )
    }
}


private final class AutoSetupCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(cli: String, harness: String)] = []

    func record(cli: String, harness: String) {
        lock.lock()
        items.append((cli, harness))
        lock.unlock()
    }

    var values: [(cli: String, harness: String)] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}
