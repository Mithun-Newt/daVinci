import Darwin
import Foundation

/// On-disk browser history record mirrored for `DaVinciKit` (Finder & MCP)
/// without adding a target dependency on `BrowserPane`.
public struct BrowserFinderHistoryRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let url: URL
    public var title: String
    public var visitedAt: Date
    public var visitCount: Int

    public init(
        id: UUID = UUID(),
        url: URL,
        title: String = "",
        visitedAt: Date = Date(),
        visitCount: Int = 1
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.visitedAt = visitedAt
        self.visitCount = max(1, visitCount)
    }
}

/// On-disk browser bookmark record mirrored for `DaVinciKit` (Finder & MCP).
public struct BrowserFinderBookmarkRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let url: URL
    public var title: String
    public var folder: String?
    public var tags: [String]
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        url: URL,
        title: String = "",
        folder: String? = nil,
        tags: [String] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.folder = folder
        self.tags = tags
        self.createdAt = createdAt
    }
}

/// Validated profile key matching `BrowserRecordProfile` in `BrowserPane`.
public enum BrowserFinderProfile: Equatable, Hashable, Sendable {
    case privatePane
    case `default`
    case profile(UUID)

    public var isPrivate: Bool {
        if case .privatePane = self { return true }
        return false
    }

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

    public static func parse(_ raw: String?) -> BrowserFinderProfile? {
        guard let raw else { return .default }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "default" { return .default }
        if trimmed == "private" { return .privatePane }
        guard let id = UUID(uuidString: trimmed) else { return nil }
        return .profile(id)
    }

    public func storageDirectory(
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard let key = directoryKey else { return nil }
        if key != "default", UUID(uuidString: key)?.uuidString.lowercased() != key {
            return nil
        }
        let root: URL
        if let baseStateDir {
            root = baseStateDir
        } else if let custom = environment["DAVINCI_STATE_DIR"], !custom.isEmpty {
            root = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            root = ConfigFile.defaultURL(environment: environment).deletingLastPathComponent()
        }
        return root
            .appendingPathComponent("browser", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
    }
}

/// Reads and writes the per-profile `history.json` / `bookmarks.json` files for
/// the `⌘K` finder and `davinci mcp` handlers using the same schema and safety
/// bounds as `BrowserPane`.
public enum BrowserFinderSource {
    public static let schemaVersion = 1
    public static let historyFileName = "history.json"
    public static let bookmarksFileName = "bookmarks.json"
    public static let historyCapacity = 1_000
    public static let bookmarksCapacity = 2_000
    public static let maxHistoryBytes = 2 * 1024 * 1024
    public static let maxBookmarksBytes = 1 * 1024 * 1024
    public static let maxURLLength = 2_048
    public static let maxTitleLength = 512
    public static let maxFolderLength = 128
    public static let maxTagLength = 64
    public static let maxTagsPerBookmark = 16

    private struct StoredHistory: Codable {
        var version: Int
        var entries: [BrowserFinderHistoryRecord]
    }

    private struct StoredBookmarks: Codable {
        var version: Int
        var bookmarks: [BrowserFinderBookmarkRecord]
    }

    /// Loads searchable `⌘K` rows for one profile. Private panes always return empty arrays.
    public static func finderItems(
        profile: BrowserFinderProfile = .default,
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        limit: Int = 50
    ) -> (bookmarks: [FinderItem], history: [FinderItem]) {
        guard !profile.isPrivate, limit > 0 else { return ([], []) }
        let bookmarkRows = listBookmarks(
            profile: profile,
            baseStateDir: baseStateDir,
            environment: environment,
            limit: limit
        ).map {
            FinderItem.bookmark(
                id: $0.id,
                url: $0.url,
                title: $0.title,
                folder: $0.folder,
                tags: $0.tags
            )
        }
        let historyRows = listHistory(
            profile: profile,
            baseStateDir: baseStateDir,
            environment: environment,
            limit: limit
        ).map {
            FinderItem.browserHistory(
                id: $0.id,
                url: $0.url,
                title: $0.title
            )
        }
        return (bookmarkRows, historyRows)
    }

    // MARK: History

    public static func listHistory(
        profile: BrowserFinderProfile = .default,
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        limit: Int? = nil
    ) -> [BrowserFinderHistoryRecord] {
        guard !profile.isPrivate else { return [] }
        let entries = loadHistory(profile: profile, baseStateDir: baseStateDir, environment: environment)
        guard let limit else { return entries }
        if limit <= 0 { return [] }
        return Array(entries.prefix(limit))
    }

    public static func searchHistory(
        _ query: String,
        profile: BrowserFinderProfile = .default,
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        limit: Int = 50
    ) -> [BrowserFinderHistoryRecord] {
        guard !profile.isPrivate, limit > 0 else { return [] }
        let entries = loadHistory(profile: profile, baseStateDir: baseStateDir, environment: environment)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(entries.prefix(limit)) }
        let needle = trimmed.lowercased()

        var ranked: [(entry: BrowserFinderHistoryRecord, rank: Int)] = []
        for entry in entries {
            let title = entry.title.lowercased()
            let host = entry.url.host?.lowercased() ?? ""
            let urlText = entry.url.absoluteString.lowercased()
            if title == needle {
                ranked.append((entry, 4))
            } else if title.contains(needle) {
                ranked.append((entry, 3))
            } else if host.contains(needle) {
                ranked.append((entry, 2))
            } else if urlText.contains(needle) {
                ranked.append((entry, 1))
            }
        }
        ranked.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank > rhs.rank }
            if lhs.entry.visitedAt != rhs.entry.visitedAt {
                return lhs.entry.visitedAt > rhs.entry.visitedAt
            }
            return lhs.entry.visitCount > rhs.entry.visitCount
        }
        return Array(ranked.prefix(limit).map(\.entry))
    }

    @discardableResult
    public static func recordHistory(
        url: URL,
        title: String = "",
        profile: BrowserFinderProfile = .default,
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        at date: Date = Date()
    ) -> BrowserFinderHistoryRecord? {
        guard !profile.isPrivate,
              let fileURL = profile
                .storageDirectory(baseStateDir: baseStateDir, environment: environment)?
                .appendingPathComponent(historyFileName),
              let cleanURL = sanitizeURL(url)
        else {
            return nil
        }
        var entries = loadHistory(profile: profile, baseStateDir: baseStateDir, environment: environment)
        let cleanTitle = sanitizeText(title, maxLength: maxTitleLength)
        let key = cleanURL.absoluteString
        let updated: BrowserFinderHistoryRecord
        if let index = entries.firstIndex(where: { $0.url.absoluteString == key }) {
            let existing = entries.remove(at: index)
            updated = BrowserFinderHistoryRecord(
                id: existing.id,
                url: cleanURL,
                title: cleanTitle.isEmpty ? existing.title : cleanTitle,
                visitedAt: date,
                visitCount: existing.visitCount + 1
            )
        } else {
            updated = BrowserFinderHistoryRecord(
                id: UUID(),
                url: cleanURL,
                title: cleanTitle,
                visitedAt: date,
                visitCount: 1
            )
        }
        entries.insert(updated, at: 0)
        if entries.count > historyCapacity {
            entries.removeLast(entries.count - historyCapacity)
        }
        guard saveHistory(entries, to: fileURL) else { return nil }
        return updated
    }

    @discardableResult
    public static func removeHistory(
        url: URL,
        profile: BrowserFinderProfile = .default,
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard !profile.isPrivate,
              let fileURL = profile
                .storageDirectory(baseStateDir: baseStateDir, environment: environment)?
                .appendingPathComponent(historyFileName),
              let cleanURL = sanitizeURL(url)
        else {
            return false
        }
        var entries = loadHistory(profile: profile, baseStateDir: baseStateDir, environment: environment)
        let key = cleanURL.absoluteString
        let before = entries.count
        entries.removeAll { $0.url.absoluteString == key }
        guard entries.count != before else { return false }
        return saveHistory(entries, to: fileURL)
    }

    @discardableResult
    public static func clearHistory(
        profile: BrowserFinderProfile = .default,
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard !profile.isPrivate,
              let fileURL = profile
                .storageDirectory(baseStateDir: baseStateDir, environment: environment)?
                .appendingPathComponent(historyFileName)
        else {
            return false
        }
        return saveHistory([], to: fileURL)
    }

    // MARK: Bookmarks

    public static func listBookmarks(
        profile: BrowserFinderProfile = .default,
        folder: String? = nil,
        tag: String? = nil,
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        limit: Int? = nil
    ) -> [BrowserFinderBookmarkRecord] {
        guard !profile.isPrivate else { return [] }
        var items = loadBookmarks(profile: profile, baseStateDir: baseStateDir, environment: environment)
        if let folder {
            let needle = folder.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            items = items.filter { $0.folder?.lowercased() == needle }
        }
        if let tag {
            let needle = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            items = items.filter { bookmark in
                bookmark.tags.contains { $0.lowercased() == needle }
            }
        }
        guard let limit else { return items }
        if limit <= 0 { return [] }
        return Array(items.prefix(limit))
    }

    public static func searchBookmarks(
        _ query: String,
        profile: BrowserFinderProfile = .default,
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        limit: Int = 50
    ) -> [BrowserFinderBookmarkRecord] {
        guard !profile.isPrivate, limit > 0 else { return [] }
        let items = loadBookmarks(profile: profile, baseStateDir: baseStateDir, environment: environment)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(items.prefix(limit)) }
        let needle = trimmed.lowercased()

        var ranked: [(bookmark: BrowserFinderBookmarkRecord, rank: Int)] = []
        for bookmark in items {
            let title = bookmark.title.lowercased()
            let host = bookmark.url.host?.lowercased() ?? ""
            let urlText = bookmark.url.absoluteString.lowercased()
            let folderText = bookmark.folder?.lowercased() ?? ""
            let tagMatch = bookmark.tags.contains { $0.lowercased().contains(needle) }

            if title == needle {
                ranked.append((bookmark, 5))
            } else if title.contains(needle) {
                ranked.append((bookmark, 4))
            } else if host.contains(needle) {
                ranked.append((bookmark, 3))
            } else if urlText.contains(needle) {
                ranked.append((bookmark, 2))
            } else if folderText.contains(needle) || tagMatch {
                ranked.append((bookmark, 1))
            }
        }
        ranked.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank > rhs.rank }
            return lhs.bookmark.createdAt > rhs.bookmark.createdAt
        }
        return Array(ranked.prefix(limit).map(\.bookmark))
    }

    @discardableResult
    public static func addBookmark(
        url: URL,
        title: String = "",
        folder: String? = nil,
        tags: [String] = [],
        profile: BrowserFinderProfile = .default,
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        at date: Date = Date()
    ) -> BrowserFinderBookmarkRecord? {
        guard !profile.isPrivate,
              let fileURL = profile
                .storageDirectory(baseStateDir: baseStateDir, environment: environment)?
                .appendingPathComponent(bookmarksFileName),
              let cleanURL = sanitizeURL(url)
        else {
            return nil
        }
        var items = loadBookmarks(profile: profile, baseStateDir: baseStateDir, environment: environment)
        let rawTitle = sanitizeText(title, maxLength: maxTitleLength)
        let cleanTitle = rawTitle.isEmpty ? (cleanURL.host ?? cleanURL.absoluteString) : rawTitle
        let cleanFolder = folder.flatMap { raw -> String? in
            let text = sanitizeText(raw, maxLength: maxFolderLength)
            return text.isEmpty ? nil : text
        }
        let cleanTags = sanitizeTags(tags)
        let key = cleanURL.absoluteString
        if let index = items.firstIndex(where: { $0.url.absoluteString == key }) {
            items[index].title = cleanTitle
            items[index].folder = cleanFolder
            items[index].tags = cleanTags
            guard saveBookmarks(items, to: fileURL) else { return nil }
            return items[index]
        }
        guard items.count < bookmarksCapacity else { return nil }
        let created = BrowserFinderBookmarkRecord(
            id: UUID(),
            url: cleanURL,
            title: cleanTitle,
            folder: cleanFolder,
            tags: cleanTags,
            createdAt: date
        )
        items.insert(created, at: 0)
        guard saveBookmarks(items, to: fileURL) else { return nil }
        return created
    }

    @discardableResult
    public static func updateBookmark(
        id: UUID,
        title: String? = nil,
        folder: String?? = nil,
        tags: [String]? = nil,
        profile: BrowserFinderProfile = .default,
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> BrowserFinderBookmarkRecord? {
        guard !profile.isPrivate,
              let fileURL = profile
                .storageDirectory(baseStateDir: baseStateDir, environment: environment)?
                .appendingPathComponent(bookmarksFileName)
        else {
            return nil
        }
        var items = loadBookmarks(profile: profile, baseStateDir: baseStateDir, environment: environment)
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        if let title {
            let cleaned = sanitizeText(title, maxLength: maxTitleLength)
            items[index].title = cleaned.isEmpty
                ? (items[index].url.host ?? items[index].url.absoluteString)
                : cleaned
        }
        if let folder {
            items[index].folder = folder.flatMap { raw -> String? in
                let cleaned = sanitizeText(raw, maxLength: maxFolderLength)
                return cleaned.isEmpty ? nil : cleaned
            }
        }
        if let tags {
            items[index].tags = sanitizeTags(tags)
        }
        guard saveBookmarks(items, to: fileURL) else { return nil }
        return items[index]
    }

    @discardableResult
    public static func removeBookmark(
        id: UUID? = nil,
        url: URL? = nil,
        profile: BrowserFinderProfile = .default,
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard !profile.isPrivate,
              let fileURL = profile
                .storageDirectory(baseStateDir: baseStateDir, environment: environment)?
                .appendingPathComponent(bookmarksFileName)
        else {
            return false
        }
        var items = loadBookmarks(profile: profile, baseStateDir: baseStateDir, environment: environment)
        let before = items.count
        if let id {
            items.removeAll { $0.id == id }
        } else if let url, let cleanURL = sanitizeURL(url) {
            let key = cleanURL.absoluteString
            items.removeAll { $0.url.absoluteString == key }
        } else {
            return false
        }
        guard items.count != before else { return false }
        return saveBookmarks(items, to: fileURL)
    }

    // MARK: Sanitization & hardened I/O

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
        guard !serialized.isEmpty, serialized.count <= maxURLLength else { return nil }
        for byte in serialized.utf8 where byte < 0x20 || byte == 0x7f {
            return nil
        }
        return cleaned
    }

    public static func sanitizeURLString(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return nil }
        return sanitizeURL(url)
    }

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

    public static func sanitizeTags(_ tags: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for raw in tags {
            let cleaned = sanitizeText(raw, maxLength: maxTagLength)
            guard !cleaned.isEmpty else { continue }
            guard seen.insert(cleaned.lowercased()).inserted else { continue }
            result.append(cleaned)
            if result.count >= maxTagsPerBookmark { break }
        }
        return result
    }

    private static func loadHistory(
        profile: BrowserFinderProfile,
        baseStateDir: URL?,
        environment: [String: String]
    ) -> [BrowserFinderHistoryRecord] {
        guard let fileURL = profile
            .storageDirectory(baseStateDir: baseStateDir, environment: environment)?
            .appendingPathComponent(historyFileName),
              let data = readFile(at: fileURL, maxBytes: maxHistoryBytes),
              let stored = try? makeDecoder().decode(StoredHistory.self, from: data),
              stored.version == schemaVersion
        else {
            return []
        }
        var out: [BrowserFinderHistoryRecord] = []
        var seen: Set<String> = []
        for entry in stored.entries {
            guard let cleanURL = sanitizeURL(entry.url) else { continue }
            let key = cleanURL.absoluteString
            guard seen.insert(key).inserted else { continue }
            out.append(
                BrowserFinderHistoryRecord(
                    id: entry.id,
                    url: cleanURL,
                    title: sanitizeText(entry.title, maxLength: maxTitleLength),
                    visitedAt: entry.visitedAt,
                    visitCount: entry.visitCount
                )
            )
            if out.count >= historyCapacity { break }
        }
        return out
    }

    private static func loadBookmarks(
        profile: BrowserFinderProfile,
        baseStateDir: URL?,
        environment: [String: String]
    ) -> [BrowserFinderBookmarkRecord] {
        guard let fileURL = profile
            .storageDirectory(baseStateDir: baseStateDir, environment: environment)?
            .appendingPathComponent(bookmarksFileName),
              let data = readFile(at: fileURL, maxBytes: maxBookmarksBytes),
              let stored = try? makeDecoder().decode(StoredBookmarks.self, from: data),
              stored.version == schemaVersion
        else {
            return []
        }
        var out: [BrowserFinderBookmarkRecord] = []
        var seen: Set<String> = []
        for bookmark in stored.bookmarks {
            guard let cleanURL = sanitizeURL(bookmark.url) else { continue }
            let key = cleanURL.absoluteString
            guard seen.insert(key).inserted else { continue }
            let rawTitle = sanitizeText(bookmark.title, maxLength: maxTitleLength)
            let cleanTitle = rawTitle.isEmpty ? (cleanURL.host ?? cleanURL.absoluteString) : rawTitle
            let cleanFolder = bookmark.folder.flatMap { raw -> String? in
                let text = sanitizeText(raw, maxLength: maxFolderLength)
                return text.isEmpty ? nil : text
            }
            out.append(
                BrowserFinderBookmarkRecord(
                    id: bookmark.id,
                    url: cleanURL,
                    title: cleanTitle,
                    folder: cleanFolder,
                    tags: sanitizeTags(bookmark.tags),
                    createdAt: bookmark.createdAt
                )
            )
            if out.count >= bookmarksCapacity { break }
        }
        return out
    }

    private static func saveHistory(_ entries: [BrowserFinderHistoryRecord], to url: URL) -> Bool {
        let payload = StoredHistory(version: schemaVersion, entries: entries)
        guard let data = try? makeEncoder().encode(payload) else { return false }
        return writeFile(data, to: url, maxBytes: maxHistoryBytes)
    }

    private static func saveBookmarks(_ bookmarks: [BrowserFinderBookmarkRecord], to url: URL) -> Bool {
        let payload = StoredBookmarks(version: schemaVersion, bookmarks: bookmarks)
        guard let data = try? makeEncoder().encode(payload) else { return false }
        return writeFile(data, to: url, maxBytes: maxBookmarksBytes)
    }

    private static func readFile(at url: URL, maxBytes: Int) -> Data? {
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

    private static func writeFile(_ data: Data, to url: URL, maxBytes: Int) -> Bool {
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
        guard written == data.count, fsync(descriptor) == 0 else { return false }
        close(descriptor)
        closed = true

        guard rename(temp.path, url.path) == 0 else { return false }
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

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
