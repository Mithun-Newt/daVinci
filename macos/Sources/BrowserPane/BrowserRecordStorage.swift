import Darwin
import Foundation

/// Profile namespace for local browser history and bookmarks.
///
/// Mirrors `BrowserDataStoreKind` in `DaVinciKit` without introducing a target
/// dependency between `BrowserPane` and `DaVinciKit`. `.privatePane` never
/// stores entries in memory or writes anything to disk.
public enum BrowserRecordProfile: Equatable, Hashable, Sendable, Codable {
    case privatePane
    case `default`
    case profile(UUID)

    public var isPrivate: Bool {
        if case .privatePane = self { return true }
        return false
    }

    /// Validated single directory segment, or `nil` for private panes.
    public var directoryKey: String? {
        switch self {
        case .privatePane:
            return nil
        case .default:
            return "default"
        case .profile(let id):
            return id.uuidString.lowercased()
        }
    }

    /// Parses a profile identifier supplied by settings, CLI or MCP.
    /// Rejects traversal characters and unknown slugs.
    public static func parse(_ raw: String?) -> BrowserRecordProfile? {
        guard let raw else { return .default }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "default" {
            return .default
        }
        if trimmed == "private" {
            return .privatePane
        }
        guard let id = UUID(uuidString: trimmed) else {
            return nil
        }
        return .profile(id)
    }

    public static func isValidDirectoryKey(_ key: String) -> Bool {
        if key == "default" { return true }
        return UUID(uuidString: key)?.uuidString.lowercased() == key
    }

    /// Returns `$STATE_DIR/browser/<profile-key>`, or `nil` for private panes.
    public func storageDirectory(
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard let key = directoryKey, Self.isValidDirectoryKey(key) else {
            return nil
        }
        let root: URL
        if let baseStateDir {
            root = baseStateDir
        } else if let custom = environment["DAVINCI_STATE_DIR"], !custom.isEmpty {
            root = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            let support =
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
                    .appendingPathComponent("Library/Application Support", isDirectory: true)
            root = support.appendingPathComponent("daVinci", isDirectory: true)
        }
        return root
            .appendingPathComponent("browser", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
    }
}

/// URL and text validation shared by browser history and bookmark stores.
public enum BrowserRecordURL {
    public static let maxLength = 2_048
    public static let maxTitleLength = 512
    public static let maxFolderLength = 128
    public static let maxTagLength = 64
    public static let maxTagsPerBookmark = 16

    /// Allows only HTTP(S) URLs with a non-empty host, strips embedded
    /// credentials, normalizes scheme/host casing, and rejects control bytes.
    public static func sanitizeURL(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty
        else {
            return nil
        }
        components.scheme = scheme
        components.host = host
        components.user = nil
        components.password = nil
        guard let cleaned = components.url else { return nil }
        let serialized = cleaned.absoluteString
        guard !serialized.isEmpty, serialized.count <= maxLength else { return nil }
        for byte in serialized.utf8 where byte < 0x20 || byte == 0x7f {
            return nil
        }
        return cleaned
    }

    public static func sanitizeURLString(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = URL(string: trimmed) else { return nil }
        return sanitizeURL(parsed)
    }

    /// Strips ASCII control characters, collapses whitespace runs, and bounds length.
    public static func sanitizeText(_ raw: String, maxLength: Int) -> String {
        guard maxLength > 0 else { return "" }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(min(raw.utf8.count, maxLength))
        var pendingSpace = false
        for byte in raw.utf8 {
            if byte == 0x09 || byte == 0x0a || byte == 0x0d || byte == 0x20 {
                if !bytes.isEmpty { pendingSpace = true }
                continue
            }
            if byte < 0x20 || byte == 0x7f {
                continue
            }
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

    public static func sanitizeTags(_ tags: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for raw in tags {
            let cleaned = sanitizeText(raw, maxLength: maxTagLength)
            guard !cleaned.isEmpty else { continue }
            let folded = cleaned.lowercased()
            guard seen.insert(folded).inserted else { continue }
            result.append(cleaned)
            if result.count >= maxTagsPerBookmark { break }
        }
        return result
    }
}

/// Hardened atomic file I/O for per-profile browser records.
///
/// Mirrors `ConfigFile` conventions: directory mode `0o700`, temp file mode
/// `0o600` created with `O_EXCL`, `fsync` + atomic `rename` + directory
/// `fsync`, and `O_NOFOLLOW` + `S_IFREG` + byte caps on read.
public enum BrowserRecordFileIO {
    public static func read(at url: URL, maxBytes: Int) -> Data? {
        guard maxBytes >= 0 else { return nil }
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }

        var info = stat()
        guard fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG
        else {
            return nil
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let limit = maxBytes + 1
        while data.count < limit {
            let want = min(buffer.count, limit - data.count)
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(descriptor, raw.baseAddress, want)
            }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
        }
        guard data.count <= maxBytes else { return nil }
        return data
    }

    @discardableResult
    public static func write(_ data: Data, to url: URL, maxBytes: Int) -> Bool {
        guard data.count <= maxBytes else { return false }

        var targetInfo = stat()
        if lstat(url.path, &targetInfo) == 0, (targetInfo.st_mode & S_IFMT) == S_IFLNK {
            return false
        }

        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
        } catch {
            return false
        }

        let temp = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }

        var renamed = false
        var closed = false
        defer {
            if !closed { close(descriptor) }
            if !renamed { unlink(temp.path) }
        }

        let written = data.withUnsafeBytes { bytes -> Int in
            guard let base = bytes.baseAddress else { return 0 }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, base.advanced(by: offset), bytes.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    return -1
                }
                offset += count
            }
            return offset
        }
        guard written == data.count, fsync(descriptor) == 0 else {
            return false
        }
        close(descriptor)
        closed = true

        guard rename(temp.path, url.path) == 0 else {
            return false
        }
        renamed = true

        let dirFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if dirFD >= 0 {
            _ = fsync(dirFD)
            close(dirFD)
        }
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: url.path
        )
        return true
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
