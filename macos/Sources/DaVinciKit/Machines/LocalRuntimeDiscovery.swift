import Foundation

/// Supported local container and VM CLIs discovered on the person's Mac.
public enum LocalRuntimeKind: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case docker
    case podman
    case lima
    case orbstack
    case tart

    public var executableName: String {
        switch self {
        case .docker: "docker"
        case .podman: "podman"
        case .lima: "limactl"
        case .orbstack: "orbctl"
        case .tart: "tart"
        }
    }

    public var label: String {
        switch self {
        case .docker: "Docker"
        case .podman: "Podman"
        case .lima: "Lima"
        case .orbstack: "OrbStack"
        case .tart: "Tart"
        }
    }

    /// Explicit argv passed to the runtime CLI to list instances.
    public var listArguments: [String] {
        switch self {
        case .docker, .podman: ["ps", "--format", "json"]
        case .lima: ["list", "--json"]
        case .orbstack: ["list", "--format", "json"]
        case .tart: ["list", "--format", "json"]
        }
    }
}

/// One discovered running container or local VM. Stores no credentials.
public struct LocalRuntimeTarget: Codable, Equatable, Hashable, Sendable {
    public static let maxIdentifierBytes = 128
    public static let maxDisplayNameLength = 128
    public static let maxImageLength = 256

    public let runtime: LocalRuntimeKind
    public let identifier: String
    public let displayName: String
    public let image: String?

    public init?(
        runtime: LocalRuntimeKind,
        identifier: String,
        displayName: String? = nil,
        image: String? = nil
    ) {
        guard Self.isValidIdentifier(identifier) else { return nil }
        self.runtime = runtime
        self.identifier = identifier
        let cleanedName = Self.sanitizeText(displayName ?? identifier, maxLength: Self.maxDisplayNameLength)
        self.displayName = cleanedName.isEmpty ? identifier : cleanedName
        if let image {
            let cleanedImage = Self.sanitizeText(image, maxLength: Self.maxImageLength)
            self.image = cleanedImage.isEmpty ? nil : cleanedImage
        } else {
            self.image = nil
        }
    }

    /// Mirrors `container.validateTarget` in `src/client/container.zig`.
    public static func isValidIdentifier(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard (1...maxIdentifierBytes).contains(bytes.count), bytes[0] != UInt8(ascii: "-") else {
            return false
        }
        return bytes.allSatisfy { byte in
            (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
                || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
                || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
                || byte == UInt8(ascii: ".")
                || byte == UInt8(ascii: "-")
                || byte == UInt8(ascii: "_")
        }
    }

    /// Explicit argv passed to `runtime.executableName` without a shell wrapper.
    public func execArguments(remoteCommand: [String] = ["davincid", "bridge"]) -> [String] {
        switch runtime {
        case .docker, .podman, .tart:
            ["exec", "-i", identifier] + remoteCommand
        case .lima:
            ["shell", identifier, "--"] + remoteCommand
        case .orbstack:
            ["run", "-m", identifier, "--"] + remoteCommand
        }
    }

    fileprivate static func sanitizeText(_ raw: String, maxLength: Int) -> String {
        guard maxLength > 0 else { return "" }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(min(raw.utf8.count, maxLength))
        var pendingSpace = false
        for byte in raw.utf8 {
            if byte == 0x09 || byte == 0x0a || byte == 0x0d || byte == 0x20 {
                if !bytes.isEmpty { pendingSpace = true }
                continue
            }
            if byte < 0x20 || byte == 0x7f { continue }
            if pendingSpace {
                bytes.append(0x20)
                pendingSpace = false
            }
            bytes.append(byte)
        }
        let cleaned = String(decoding: bytes, as: UTF8.self)
        if cleaned.count <= maxLength { return cleaned }
        return String(cleaned.prefix(maxLength)).trimmingCharacters(in: .whitespaces)
    }
}

public struct LocalCommandOutput: Equatable, Sendable {
    public let stdout: Data
    public let stderr: Data
    public let exitCode: Int32

    public init(stdout: Data = Data(), stderr: Data = Data(), exitCode: Int32 = 0) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
    }
}

public enum LocalCommandError: Error, Equatable, Sendable {
    case executableNotFound
    case timedOut
    case outputTooLarge
    case failed
}

/// Test seam for invoking installed container/VM CLIs with explicit argv.
public protocol LocalCommandRunning: Sendable {
    func run(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval,
        maxOutputBytes: Int
    ) throws -> LocalCommandOutput
}

/// Production command runner using explicit executable URLs and argv (no shell).
public struct ProcessLocalCommandRunner: LocalCommandRunning {
    public static let searchDirectories = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
    ]

    public init() {}

    public func run(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval,
        maxOutputBytes: Int
    ) throws -> LocalCommandOutput {
        guard !executable.isEmpty,
              !executable.hasPrefix("-"),
              !executable.contains("/"),
              !executable.utf8.contains(where: { $0 < 0x20 || $0 == 0x7f })
        else {
            throw LocalCommandError.executableNotFound
        }

        guard let executableURL = Self.resolveExecutable(named: executable) else {
            throw LocalCommandError.executableNotFound
        }

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            finished.signal()
        }

        do {
            try process.run()
        } catch {
            throw LocalCommandError.failed
        }

        let stdoutBox = PipeReadBox()
        let stderrBox = PipeReadBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutBox.result = Result {
                try Self.readBounded(stdoutPipe.fileHandleForReading, maxBytes: maxOutputBytes)
            }
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrBox.result = Result {
                try Self.readBounded(stderrPipe.fileHandleForReading, maxBytes: maxOutputBytes)
            }
            group.leave()
        }

        let waitResult = finished.wait(timeout: .now() + max(0.1, timeoutSeconds))
        if waitResult == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 0.5)
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
            group.wait()
            throw LocalCommandError.timedOut
        }

        group.wait()
        let stdout = try (stdoutBox.result ?? .success(Data())).get()
        let stderr = try (stderrBox.result ?? .success(Data())).get()
        return LocalCommandOutput(
            stdout: stdout,
            stderr: stderr,
            exitCode: process.terminationStatus
        )
    }

    private final class PipeReadBox: @unchecked Sendable {
        var result: Result<Data, Error>?
    }

    private static func resolveExecutable(named name: String) -> URL? {
        let manager = FileManager.default
        for directory in searchDirectories {
            let candidate = "\(directory)/\(name)"
            if manager.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    private static func readBounded(_ handle: FileHandle, maxBytes: Int) throws -> Data {
        var collected = Data()
        let limit = max(0, maxBytes)
        while true {
            let remaining = limit - collected.count + 1
            guard remaining > 0 else {
                throw LocalCommandError.outputTooLarge
            }
            let chunk = try handle.read(upToCount: min(remaining, 8_192)) ?? Data()
            if chunk.isEmpty { break }
            collected.append(chunk)
            if collected.count > limit {
                throw LocalCommandError.outputTooLarge
            }
        }
        return collected
    }
}

/// Discovers running containers and local VMs from tools installed on this Mac.
public struct LocalRuntimeDiscovery: Sendable {
    public static let maxOutputBytes = 256 * 1024
    public static let defaultTimeoutSeconds: TimeInterval = 5.0
    public static let maxTargetsPerRuntime = 128

    private let runner: any LocalCommandRunning
    public let timeoutSeconds: TimeInterval

    public init(
        runner: any LocalCommandRunning = ProcessLocalCommandRunner(),
        timeoutSeconds: TimeInterval = LocalRuntimeDiscovery.defaultTimeoutSeconds
    ) {
        self.runner = runner
        self.timeoutSeconds = timeoutSeconds
    }

    public func discoverAll(
        runtimes: [LocalRuntimeKind] = LocalRuntimeKind.allCases
    ) -> [LocalRuntimeTarget] {
        var targets: [LocalRuntimeTarget] = []
        for runtime in runtimes {
            targets.append(contentsOf: discover(runtime: runtime))
        }
        return targets
    }

    public func discover(runtime: LocalRuntimeKind) -> [LocalRuntimeTarget] {
        guard let output = try? runner.run(
            executable: runtime.executableName,
            arguments: runtime.listArguments,
            timeoutSeconds: timeoutSeconds,
            maxOutputBytes: Self.maxOutputBytes
        ),
              output.exitCode == 0,
              output.stdout.count <= Self.maxOutputBytes
        else {
            return []
        }
        return Self.parse(runtime: runtime, stdout: output.stdout)
    }

    /// Parses bounded JSON array or JSONL output from a supported runtime CLI.
    public static func parse(runtime: LocalRuntimeKind, stdout: Data) -> [LocalRuntimeTarget] {
        guard stdout.count <= maxOutputBytes, !stdout.isEmpty else { return [] }
        let objects = decodeObjects(from: stdout)
        var results: [LocalRuntimeTarget] = []
        var seen: Set<String> = []
        for object in objects {
            guard results.count < maxTargetsPerRuntime else { break }
            guard let target = parseObject(runtime: runtime, object: object),
                  seen.insert(target.identifier).inserted
            else {
                continue
            }
            results.append(target)
        }
        return results
    }

    /// Maps runtime stderr/exit code to a disconnect reason when a target stops.
    public static func disconnectReason(stderr: String, exitCode: Int32) -> MachineDisconnectReason? {
        let lower = stderr.lowercased()
        if lower.contains("no such container")
            || lower.contains("container not found")
            || lower.contains("instance not found")
            || lower.contains("machine not found")
            || lower.contains("vm not found")
            || lower.contains("does not exist")
            || lower.contains("is not running")
            || lower.contains("not running")
            || lower.contains("is stopped")
            || lower.contains("has stopped")
            || lower.contains("powered off")
            || lower.contains("is paused")
            || lower.contains("exited")
        {
            return .stopped
        }
        if exitCode == 137 || exitCode == 143 || exitCode != 0 {
            return .stopped
        }
        return nil
    }

    private static func decodeObjects(from data: Data) -> [[String: Any]] {
        if let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            return array
        }
        if let single = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return [single]
        }
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var objects: [[String: Any]] = []
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let lineData = trimmed.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
            else {
                continue
            }
            objects.append(object)
            if objects.count >= maxTargetsPerRuntime * 2 { break }
        }
        return objects
    }

    private static func parseObject(
        runtime: LocalRuntimeKind,
        object: [String: Any]
    ) -> LocalRuntimeTarget? {
        switch runtime {
        case .docker, .podman:
            let state = stringField(object, ["State", "state"])?.lowercased()
            if let state, state != "running" { return nil }
            let identifier = containerIdentifier(from: object)
            guard let identifier else { return nil }
            let name = containerName(from: object) ?? identifier
            let image = stringField(object, ["Image", "image"])
            return LocalRuntimeTarget(
                runtime: runtime,
                identifier: identifier,
                displayName: name,
                image: image
            )
        case .lima:
            let status = stringField(object, ["status", "Status"])?.lowercased()
            guard status == "running",
                  let name = stringField(object, ["name", "Name"])
            else {
                return nil
            }
            return LocalRuntimeTarget(runtime: .lima, identifier: name, displayName: name)
        case .orbstack:
            let state = stringField(object, ["state", "State"])?.lowercased()
            guard state == "running",
                  let name = stringField(object, ["name", "Name"])
            else {
                return nil
            }
            let image = stringField(object, ["distro", "image"])
            return LocalRuntimeTarget(
                runtime: .orbstack,
                identifier: name,
                displayName: name,
                image: image
            )
        case .tart:
            let state = stringField(object, ["State", "state"])?.lowercased()
            guard state == "running",
                  let name = stringField(object, ["Name", "name"])
            else {
                return nil
            }
            return LocalRuntimeTarget(runtime: .tart, identifier: name, displayName: name)
        }
    }

    private static func containerIdentifier(from object: [String: Any]) -> String? {
        if let raw = stringField(object, ["ID", "Id", "id"]), !raw.isEmpty {
            return raw
        }
        return containerName(from: object)
    }

    private static func containerName(from object: [String: Any]) -> String? {
        if let names = object["Names"] as? [String], let first = names.first {
            let trimmed = first.hasPrefix("/") ? String(first.dropFirst()) : first
            if !trimmed.isEmpty { return trimmed }
        }
        if let raw = stringField(object, ["Names", "name", "Name"]) {
            let first = raw.split(separator: ",").first.map(String.init) ?? raw
            let trimmed = first.hasPrefix("/") ? String(first.dropFirst()) : first
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    private static func stringField(_ object: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            if let value = object[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }
}
