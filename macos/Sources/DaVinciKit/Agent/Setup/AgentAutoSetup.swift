import AppKit
import Foundation

/// Sets up every installed agent harness that does not yet point at this
/// app's CLI and skill. It runs once when the app starts and again on each
/// activation, so a harness installed while daVinci runs is picked up. The
/// check and each `davinci setup <harness> --apply` process run off the main
/// actor.
@MainActor
public final class AgentAutoSetup: NSObject {
    public struct Plan: Equatable, Sendable {
        public let cliPath: String
        public let harnesses: [String]

        public init(cliPath: String, harnesses: [String]) {
            self.cliPath = cliPath
            self.harnesses = harnesses
        }
    }

    public typealias Runner = @Sendable (
        _ cliPath: String,
        _ harness: String,
        _ home: URL,
        _ environment: [String: String]
    ) -> Void

    public static let shared = AgentAutoSetup()

    private var observing = false
    private var running = false
    private var commands: [String: String] = [:]
    private let cliPath: String?
    private let skillURL: URL?
    private let home: URL
    private let environment: [String: String]
    private let runner: Runner

    public init(
        cliPath: String? = nil,
        skillURL: URL? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        commands: [String: String] = [:],
        runner: @escaping Runner = AgentAutoSetup.runCLI
    ) {
        self.cliPath = cliPath
        self.skillURL = skillURL
        self.home = home
        self.environment = environment
        self.runner = runner
        self.commands = commands
        super.init()
    }

    /// Starts observing activation and runs one check. Called from
    /// `AppDelegate` whenever the config loads or changes.
    public func start(commands: [String: String]) {
        self.commands = commands
        if !observing {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(didBecomeActive),
                name: NSApplication.didBecomeActiveNotification,
                object: nil
            )
            observing = true
        }
        begin()
    }

    public func stop() {
        if observing {
            NotificationCenter.default.removeObserver(
                self,
                name: NSApplication.didBecomeActiveNotification,
                object: nil
            )
            observing = false
        }
    }

    @objc private func didBecomeActive(_ notification: Notification) {
        _ = notification
        begin()
    }

    private func begin() {
        guard !running else { return }
        running = true
        Task { [weak self] in
            await self?.performCheck()
            self?.running = false
        }
    }

    /// One check, off the main actor. Public so tests can await it directly.
    public func performCheck() async {
        let cliPath = self.cliPath
        let skillURL = self.skillURL
        let home = self.home
        let environment = self.environment
        let commands = self.commands
        let runner = self.runner
        await Task.detached(priority: .utility) {
            guard let plan = Self.makePlan(
                cliPath: cliPath,
                skillURL: skillURL,
                home: home,
                environment: environment,
                commands: commands
            ) else { return }
            for harness in plan.harnesses {
                runner(plan.cliPath, harness, home, environment)
            }
        }.value
    }

    /// Automatic setup edits the person's agent configs, so a custom
    /// `DAVINCI_STATE_DIR` (tests, batch and other isolated profiles) never
    /// reaches the real home. The release and standard dev profiles do.
    public nonisolated static func allowsAutomaticSetup(
        home: URL,
        environment: [String: String]
    ) -> Bool {
        guard let state = environment["DAVINCI_STATE_DIR"], !state.isEmpty else { return true }
        let statePath = URL(fileURLWithPath: state).standardizedFileURL.path
        let support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        let release = support.appendingPathComponent("daVinci").standardizedFileURL.path
        let dev = support.appendingPathComponent("daVinci Dev").standardizedFileURL.path
        return statePath == release || statePath == dev
    }

    /// Pure planning step: resolves the bundled CLI and skill and returns the
    /// installed harnesses that need setup. Nil when the app has no bundled
    /// CLI or skill to install, or when this is an isolated profile.
    public nonisolated static func makePlan(
        cliPath: String? = nil,
        skillURL: URL? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        commands: [String: String]
    ) -> Plan? {
        guard allowsAutomaticSetup(home: home, environment: environment) else { return nil }
        guard let resolvedCLI = cliPath ?? SetupStatusReader.bundledCLIPath() else { return nil }
        let skillData: Data?
        if let skillURL {
            skillData = try? Data(contentsOf: skillURL, options: .mappedIfSafe)
        } else {
            skillData = SetupStatusReader.bundledSkillData()
        }
        guard let skillData else { return nil }
        let status = SetupStatusReader.snapshot(
            commands: commands,
            home: home,
            environment: environment,
            cliPath: resolvedCLI,
            skillData: skillData
        )
        return Plan(
            cliPath: resolvedCLI,
            harnesses: SetupStatusReader.harnessesNeedingSetup(in: status)
        )
    }

    /// Runs the bundled CLI for one harness with the person's environment.
    public nonisolated static func runCLI(
        cliPath: String,
        harness: String,
        home: URL,
        environment: [String: String]
    ) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cliPath)
        process.arguments = ["setup", harness, "--apply"]
        var env = environment
        env["HOME"] = home.path
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            // A missing CLI or a failed setup leaves the harness as it was;
            // the next activation checks again.
        }
    }
}
