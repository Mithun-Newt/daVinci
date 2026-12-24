import Foundation

/// One saved bookmark inside a non-private profile.
public struct BrowserBookmark: Codable, Equatable, Identifiable, Sendable {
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

/// Per-profile local bookmarks stored atomically as `bookmarks.json`.
///
/// A `.privatePane` store never stores bookmarks or writes to disk.
@MainActor
public final class BrowserBookmarkStore {
    public static let fileName = "bookmarks.json"
    public static let schemaVersion = 1
    public static let defaultCapacity = 2_000
    public static let maxFileBytes = 1 * 1024 * 1024

    private struct Stored: Codable {
        var version: Int
        var bookmarks: [BrowserBookmark]
    }

    public let profile: BrowserRecordProfile
    public let capacity: Int
    public let fileURL: URL?
    private var bookmarks: [BrowserBookmark] = []

    public init(
        profile: BrowserRecordProfile,
        capacity: Int = BrowserBookmarkStore.defaultCapacity,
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

    public var count: Int { bookmarks.count }

    /// Adds a bookmark or updates the existing entry with the same canonical URL.
    @discardableResult
    public func add(
        url: URL,
        title: String = "",
        folder: String? = nil,
        tags: [String] = [],
        at date: Date = Date()
    ) -> BrowserBookmark? {
        guard !profile.isPrivate, capacity > 0 else { return nil }
        guard let cleanURL = BrowserRecordURL.sanitizeURL(url) else { return nil }
        let rawTitle = BrowserRecordURL.sanitizeText(title, maxLength: BrowserRecordURL.maxTitleLength)
        let cleanTitle = rawTitle.isEmpty ? (cleanURL.host ?? cleanURL.absoluteString) : rawTitle
        let cleanFolder = folder.flatMap { raw -> String? in
            let text = BrowserRecordURL.sanitizeText(raw, maxLength: BrowserRecordURL.maxFolderLength)
            return text.isEmpty ? nil : text
        }
        let cleanTags = BrowserRecordURL.sanitizeTags(tags)
        let key = cleanURL.absoluteString

        if let index = bookmarks.firstIndex(where: { $0.url.absoluteString == key }) {
            bookmarks[index].title = cleanTitle
            bookmarks[index].folder = cleanFolder
            bookmarks[index].tags = cleanTags
            save()
            return bookmarks[index]
        }

        guard bookmarks.count < capacity else { return nil }
        let created = BrowserBookmark(
            id: UUID(),
            url: cleanURL,
            title: cleanTitle,
            folder: cleanFolder,
            tags: cleanTags,
            createdAt: date
        )
        bookmarks.insert(created, at: 0)
        save()
        return created
    }

    @discardableResult
    public func update(
        id: UUID,
        title: String? = nil,
        folder: String?? = nil,
        tags: [String]? = nil
    ) -> BrowserBookmark? {
        guard !profile.isPrivate,
              let index = bookmarks.firstIndex(where: { $0.id == id })
        else {
            return nil
        }
        if let title {
            let cleaned = BrowserRecordURL.sanitizeText(title, maxLength: BrowserRecordURL.maxTitleLength)
            bookmarks[index].title = cleaned.isEmpty
                ? (bookmarks[index].url.host ?? bookmarks[index].url.absoluteString)
                : cleaned
        }
        if let folder {
            bookmarks[index].folder = folder.flatMap { raw -> String? in
                let cleaned = BrowserRecordURL.sanitizeText(raw, maxLength: BrowserRecordURL.maxFolderLength)
                return cleaned.isEmpty ? nil : cleaned
            }
        }
        if let tags {
            bookmarks[index].tags = BrowserRecordURL.sanitizeTags(tags)
        }
        save()
        return bookmarks[index]
    }

    @discardableResult
    public func remove(id: UUID) -> Bool {
        guard !profile.isPrivate else { return false }
        let before = bookmarks.count
        bookmarks.removeAll { $0.id == id }
        guard bookmarks.count != before else { return false }
        save()
        return true
    }

    @discardableResult
    public func remove(url: URL) -> Bool {
        guard !profile.isPrivate, let cleanURL = BrowserRecordURL.sanitizeURL(url) else {
            return false
        }
        let key = cleanURL.absoluteString
        let before = bookmarks.count
        bookmarks.removeAll { $0.url.absoluteString == key }
        guard bookmarks.count != before else { return false }
        save()
        return true
    }

    public func isBookmarked(_ url: URL) -> Bool {
        guard let cleanURL = BrowserRecordURL.sanitizeURL(url) else { return false }
        let key = cleanURL.absoluteString
        return bookmarks.contains { $0.url.absoluteString == key }
    }

    public func list(folder: String? = nil, tag: String? = nil, limit: Int? = nil) -> [BrowserBookmark] {
        var filtered = bookmarks
        if let folder {
            let target = folder.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            filtered = filtered.filter { $0.folder?.lowercased() == target }
        }
        if let tag {
            let target = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            filtered = filtered.filter { bookmark in
                bookmark.tags.contains { $0.lowercased() == target }
            }
        }
        guard let limit else { return filtered }
        if limit <= 0 { return [] }
        return Array(filtered.prefix(limit))
    }

    /// Searches bookmarks ranking title above host/URL above folder/tags.
    public func search(_ query: String, limit: Int = 50) -> [BrowserBookmark] {
        guard limit > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return list(limit: limit) }
        let needle = trimmed.lowercased()

        var ranked: [(bookmark: BrowserBookmark, rank: Int)] = []
        for bookmark in bookmarks {
            let title = bookmark.title.lowercased()
            let host = bookmark.url.host?.lowercased() ?? ""
            let urlText = bookmark.url.absoluteString.lowercased()
            let folderText = bookmark.folder?.lowercased() ?? ""
            let matchesTag = bookmark.tags.contains { $0.lowercased().contains(needle) }

            if title == needle {
                ranked.append((bookmark, 5))
            } else if title.contains(needle) {
                ranked.append((bookmark, 4))
            } else if host.contains(needle) {
                ranked.append((bookmark, 3))
            } else if urlText.contains(needle) {
                ranked.append((bookmark, 2))
            } else if folderText.contains(needle) || matchesTag {
                ranked.append((bookmark, 1))
            }
        }
        ranked.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank > rhs.rank }
            return lhs.bookmark.createdAt > rhs.bookmark.createdAt
        }
        return Array(ranked.prefix(limit).map(\.bookmark))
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
        var sanitized: [BrowserBookmark] = []
        var seen: Set<String> = []
        for bookmark in stored.bookmarks {
            guard let cleanURL = BrowserRecordURL.sanitizeURL(bookmark.url) else { continue }
            let key = cleanURL.absoluteString
            guard seen.insert(key).inserted else { continue }
            let rawTitle = BrowserRecordURL.sanitizeText(bookmark.title, maxLength: BrowserRecordURL.maxTitleLength)
            let cleanTitle = rawTitle.isEmpty ? (cleanURL.host ?? cleanURL.absoluteString) : rawTitle
            let cleanFolder = bookmark.folder.flatMap { raw -> String? in
                let text = BrowserRecordURL.sanitizeText(raw, maxLength: BrowserRecordURL.maxFolderLength)
                return text.isEmpty ? nil : text
            }
            let cleanTags = BrowserRecordURL.sanitizeTags(bookmark.tags)
            sanitized.append(
                BrowserBookmark(
                    id: bookmark.id,
                    url: cleanURL,
                    title: cleanTitle,
                    folder: cleanFolder,
                    tags: cleanTags,
                    createdAt: bookmark.createdAt
                )
            )
            if sanitized.count >= capacity { break }
        }
        bookmarks = sanitized
    }

    private func save() {
        guard !profile.isPrivate, let fileURL else { return }
        let payload = Stored(version: Self.schemaVersion, bookmarks: bookmarks)
        guard let data = try? BrowserRecordFileIO.makeEncoder().encode(payload) else { return }
        _ = BrowserRecordFileIO.write(data, to: fileURL, maxBytes: Self.maxFileBytes)
    }
}
