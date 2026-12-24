import Foundation

/// App endpoint handlers exposing per-profile browser history and bookmarks
/// to `davinci mcp` (`davinci_browser`). Uses `BrowserFinderSource` directly so
/// `DaVinciKit` needs no dependency on `BrowserPane`.
enum BrowserRecordsHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        router.register(HistoryListHandler())
        router.register(HistorySearchHandler())
        router.register(HistoryRecordHandler())
        router.register(HistoryRemoveHandler())
        router.register(HistoryClearHandler())
        router.register(BookmarkListHandler())
        router.register(BookmarkSearchHandler())
        router.register(BookmarkAddHandler())
        router.register(BookmarkUpdateHandler())
        router.register(BookmarkRemoveHandler())
    }

    fileprivate static func parseProfile(_ params: JSONValue) throws -> BrowserFinderProfile {
        if let raw = params["profile"]?.stringValue {
            guard let parsed = BrowserFinderProfile.parse(raw) else {
                throw AgentError(code: "invalid_params", message: "invalid browser profile identifier")
            }
            return parsed
        }
        if params["private"]?.boolValue == true {
            return .privatePane
        }
        return .default
    }

    fileprivate static func parseLimit(_ params: JSONValue, defaultValue: Int = 50) -> Int {
        guard let value = params["limit"]?.numberValue, value.isFinite else {
            return defaultValue
        }
        return min(max(0, Int(value)), 1_000)
    }

    fileprivate static func parseURL(_ params: JSONValue, required: Bool = true) throws -> URL? {
        guard let raw = params["url"]?.stringValue else {
            if required {
                throw AgentError(code: "invalid_params", message: "missing url")
            }
            return nil
        }
        guard let url = BrowserFinderSource.sanitizeURLString(raw) else {
            throw AgentError(code: "invalid_params", message: "url must be a valid http or https URL")
        }
        return url
    }

    fileprivate static func parseTags(_ params: JSONValue) -> [String]? {
        guard let array = params["tags"]?.arrayValue else { return nil }
        return array.compactMap(\.stringValue)
    }

    fileprivate static func encodeDate(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    fileprivate static func encodeHistory(_ entry: BrowserFinderHistoryRecord) -> JSONValue {
        .object([
            "id": .string(entry.id.uuidString),
            "url": .string(entry.url.absoluteString),
            "title": .string(entry.title),
            "visited_at": .string(encodeDate(entry.visitedAt)),
            "visit_count": .number(Double(entry.visitCount)),
        ])
    }

    fileprivate static func encodeBookmark(_ bookmark: BrowserFinderBookmarkRecord) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(bookmark.id.uuidString),
            "url": .string(bookmark.url.absoluteString),
            "title": .string(bookmark.title),
            "tags": .array(bookmark.tags.map(JSONValue.string)),
            "created_at": .string(encodeDate(bookmark.createdAt)),
        ]
        if let folder = bookmark.folder {
            object["folder"] = .string(folder)
        }
        return .object(object)
    }
}

@MainActor
private struct HistoryListHandler: AgentHandler {
    let method = "browser.history.list"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let profile = try BrowserRecordsHandlers.parseProfile(params)
        let limit = BrowserRecordsHandlers.parseLimit(params)
        let entries = BrowserFinderSource.listHistory(profile: profile, limit: limit)
        return .object([
            "entries": .array(entries.map(BrowserRecordsHandlers.encodeHistory)),
            "count": .number(Double(entries.count)),
        ])
    }
}

@MainActor
private struct HistorySearchHandler: AgentHandler {
    let method = "browser.history.search"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let profile = try BrowserRecordsHandlers.parseProfile(params)
        let query = params["query"]?.stringValue ?? ""
        let limit = BrowserRecordsHandlers.parseLimit(params)
        let entries = BrowserFinderSource.searchHistory(query, profile: profile, limit: limit)
        return .object([
            "entries": .array(entries.map(BrowserRecordsHandlers.encodeHistory)),
            "count": .number(Double(entries.count)),
        ])
    }
}

@MainActor
private struct HistoryRecordHandler: AgentHandler {
    let method = "browser.history.record"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let profile = try BrowserRecordsHandlers.parseProfile(params)
        guard !profile.isPrivate else {
            throw AgentError(code: "invalid_params", message: "private panes do not record history")
        }
        guard let url = try BrowserRecordsHandlers.parseURL(params) else {
            throw AgentError(code: "invalid_params", message: "missing url")
        }
        let title = params["title"]?.stringValue ?? ""
        guard let entry = BrowserFinderSource.recordHistory(url: url, title: title, profile: profile) else {
            throw AgentError(code: "internal", message: "could not record history entry")
        }
        return .object([
            "recorded": .bool(true),
            "entry": BrowserRecordsHandlers.encodeHistory(entry),
        ])
    }
}

@MainActor
private struct HistoryRemoveHandler: AgentHandler {
    let method = "browser.history.remove"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let profile = try BrowserRecordsHandlers.parseProfile(params)
        guard let url = try BrowserRecordsHandlers.parseURL(params) else {
            throw AgentError(code: "invalid_params", message: "missing url")
        }
        let removed = BrowserFinderSource.removeHistory(url: url, profile: profile)
        return .object(["removed": .bool(removed)])
    }
}

@MainActor
private struct HistoryClearHandler: AgentHandler {
    let method = "browser.history.clear"
    let effect: AgentEffect = .destructive

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let profile = try BrowserRecordsHandlers.parseProfile(params)
        let cleared = BrowserFinderSource.clearHistory(profile: profile)
        return .object(["cleared": .bool(cleared)])
    }
}

@MainActor
private struct BookmarkListHandler: AgentHandler {
    let method = "browser.bookmarks.list"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let profile = try BrowserRecordsHandlers.parseProfile(params)
        let limit = BrowserRecordsHandlers.parseLimit(params)
        let bookmarks = BrowserFinderSource.listBookmarks(
            profile: profile,
            folder: params["folder"]?.stringValue,
            tag: params["tag"]?.stringValue,
            limit: limit
        )
        return .object([
            "bookmarks": .array(bookmarks.map(BrowserRecordsHandlers.encodeBookmark)),
            "count": .number(Double(bookmarks.count)),
        ])
    }
}

@MainActor
private struct BookmarkSearchHandler: AgentHandler {
    let method = "browser.bookmarks.search"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let profile = try BrowserRecordsHandlers.parseProfile(params)
        let query = params["query"]?.stringValue ?? ""
        let limit = BrowserRecordsHandlers.parseLimit(params)
        let bookmarks = BrowserFinderSource.searchBookmarks(query, profile: profile, limit: limit)
        return .object([
            "bookmarks": .array(bookmarks.map(BrowserRecordsHandlers.encodeBookmark)),
            "count": .number(Double(bookmarks.count)),
        ])
    }
}

@MainActor
private struct BookmarkAddHandler: AgentHandler {
    let method = "browser.bookmarks.add"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let profile = try BrowserRecordsHandlers.parseProfile(params)
        guard !profile.isPrivate else {
            throw AgentError(code: "invalid_params", message: "private panes do not save bookmarks")
        }
        guard let url = try BrowserRecordsHandlers.parseURL(params) else {
            throw AgentError(code: "invalid_params", message: "missing url")
        }
        let bookmark = BrowserFinderSource.addBookmark(
            url: url,
            title: params["title"]?.stringValue ?? "",
            folder: params["folder"]?.stringValue,
            tags: BrowserRecordsHandlers.parseTags(params) ?? [],
            profile: profile
        )
        guard let bookmark else {
            throw AgentError(code: "limit_exceeded", message: "could not save bookmark")
        }
        return .object(["bookmark": BrowserRecordsHandlers.encodeBookmark(bookmark)])
    }
}

@MainActor
private struct BookmarkUpdateHandler: AgentHandler {
    let method = "browser.bookmarks.update"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let profile = try BrowserRecordsHandlers.parseProfile(params)
        guard !profile.isPrivate else {
            throw AgentError(code: "invalid_params", message: "private panes do not save bookmarks")
        }
        guard let rawID = params["id"]?.stringValue,
              let id = UUID(uuidString: rawID)
        else {
            throw AgentError(code: "invalid_params", message: "invalid bookmark id")
        }
        let folderUpdate: String??
        if let value = params["folder"] {
            switch value {
            case .null:
                folderUpdate = .some(nil)
            case .string(let text):
                folderUpdate = .some(text)
            default:
                throw AgentError(code: "invalid_params", message: "folder must be a string or null")
            }
        } else {
            folderUpdate = nil
        }
        guard let updated = BrowserFinderSource.updateBookmark(
            id: id,
            title: params["title"]?.stringValue,
            folder: folderUpdate,
            tags: BrowserRecordsHandlers.parseTags(params),
            profile: profile
        ) else {
            throw AgentError(code: "not_found", message: "bookmark not found")
        }
        return .object(["bookmark": BrowserRecordsHandlers.encodeBookmark(updated)])
    }
}

@MainActor
private struct BookmarkRemoveHandler: AgentHandler {
    let method = "browser.bookmarks.remove"
    let effect: AgentEffect = .change

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let profile = try BrowserRecordsHandlers.parseProfile(params)
        let id = params["id"]?.stringValue.flatMap(UUID.init(uuidString:))
        let url = try BrowserRecordsHandlers.parseURL(params, required: false)
        guard id != nil || url != nil else {
            throw AgentError(code: "invalid_params", message: "remove needs id or url")
        }
        let removed = BrowserFinderSource.removeBookmark(id: id, url: url, profile: profile)
        return .object(["removed": .bool(removed)])
    }
}
