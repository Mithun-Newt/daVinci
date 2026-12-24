import Foundation

/// One recorded browsing visit inside a non-private profile.
public struct BrowserHistoryEntry: Codable, Equatable, Identifiable, Sendable {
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

/// Per-profile local browsing history stored atomically as `history.json`.
///
/// A `.privatePane` store never keeps entries in memory and never creates a
/// directory or file on disk.
@MainActor
public final class BrowserHistoryStore {
    public static let fileName = "history.json"
    public static let schemaVersion = 1
    public static let defaultCapacity = 1_000
    public static let maxFileBytes = 2 * 1024 * 1024

    private struct Stored: Codable {
        var version: Int
        var entries: [BrowserHistoryEntry]
    }

    public let profile: BrowserRecordProfile
    public let capacity: Int
    public let fileURL: URL?
    private var entries: [BrowserHistoryEntry] = []

    public init(
        profile: BrowserRecordProfile,
        capacity: Int = BrowserHistoryStore.defaultCapacity,
        baseStateDir: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.profile = profile
        self.capacity = max(0, capacity)
        self.fileURL = profile
            .storageDirectory(baseStateDir: baseStateDir, environment: environment)?
            .appendingPathComponent(Self.fileName)
        load()
    }

    public var count: Int { entries.count }

    /// Records a visit. Returns `nil` when private, capacity is 0, or URL is disallowed.
    @discardableResult
    public func record(url: URL, title: String = "", at date: Date = Date()) -> BrowserHistoryEntry? {
        guard !profile.isPrivate, capacity > 0 else { return nil }
        guard let cleanURL = BrowserRecordURL.sanitizeURL(url) else { return nil }
        let cleanTitle = BrowserRecordURL.sanitizeText(title, maxLength: BrowserRecordURL.maxTitleLength)
        let key = cleanURL.absoluteString

        let updated: BrowserHistoryEntry
        if let existingIndex = entries.firstIndex(where: { $0.url.absoluteString == key }) {
            let existing = entries.remove(at: existingIndex)
            let resolvedTitle = cleanTitle.isEmpty ? existing.title : cleanTitle
            updated = BrowserHistoryEntry(
                id: existing.id,
                url: cleanURL,
                title: resolvedTitle,
                visitedAt: date,
                visitCount: existing.visitCount + 1
            )
        } else {
            updated = BrowserHistoryEntry(
                id: UUID(),
                url: cleanURL,
                title: cleanTitle,
                visitedAt: date,
                visitCount: 1
            )
        }
        entries.insert(updated, at: 0)
        if entries.count > capacity {
            entries.removeLast(entries.count - capacity)
        }
        save()
        return updated
    }

    public func list(limit: Int? = nil) -> [BrowserHistoryEntry] {
        guard let limit else { return entries }
        if limit <= 0 { return [] }
        return Array(entries.prefix(limit))
    }

    /// Searches history ranking title matches above host/URL matches, then
    /// recency and visit count.
    public func search(_ query: String, limit: Int = 50) -> [BrowserHistoryEntry] {
        guard limit > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return list(limit: limit) }
        let needle = trimmed.lowercased()

        var ranked: [(entry: BrowserHistoryEntry, rank: Int)] = []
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
    public func remove(url: URL) -> Bool {
        guard !profile.isPrivate, let cleanURL = BrowserRecordURL.sanitizeURL(url) else {
            return false
        }
        let key = cleanURL.absoluteString
        let before = entries.count
        entries.removeAll { $0.url.absoluteString == key }
        guard entries.count != before else { return false }
        save()
        return true
    }

    public func clear() {
        guard !profile.isPrivate else { return }
        entries.removeAll()
        save()
    }

    private func load() {
        guard !profile.isPrivate,
              let fileURL,
              let data = BrowserRecordFileIO.read(at: fileURL, maxBytes: Self.maxFileBytes),
              let stored = try? BrowserRecordFileIO.makeDecoder().decode(Stored.self, from: data),
              stored.version == Self.schemaVersion
        else {
            return
        }
        var sanitized: [BrowserHistoryEntry] = []
        var seen: Set<String> = []
        for entry in stored.entries {
            guard let cleanURL = BrowserRecordURL.sanitizeURL(entry.url) else { continue }
            let key = cleanURL.absoluteString
            guard seen.insert(key).inserted else { continue }
            let cleanTitle = BrowserRecordURL.sanitizeText(entry.title, maxLength: BrowserRecordURL.maxTitleLength)
            sanitized.append(
                BrowserHistoryEntry(
                    id: entry.id,
                    url: cleanURL,
                    title: cleanTitle,
                    visitedAt: entry.visitedAt,
                    visitCount: entry.visitCount
                )
            )
            if sanitized.count >= capacity { break }
        }
        entries = sanitized
    }

    private func save() {
        guard !profile.isPrivate, let fileURL else { return }
        let payload = Stored(version: Self.schemaVersion, entries: entries)
        guard let data = try? BrowserRecordFileIO.makeEncoder().encode(payload) else { return }
        _ = BrowserRecordFileIO.write(data, to: fileURL, maxBytes: Self.maxFileBytes)
    }
}
