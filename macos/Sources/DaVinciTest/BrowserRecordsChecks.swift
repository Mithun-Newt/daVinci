import AppKit
import BrowserPane
import Darwin
@testable import DaVinciKit
import Foundation

@MainActor
enum BrowserRecordsChecks {
    static func run(_ check: (String, Bool) -> Void) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-browser-records-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        profileAndIsolationChecks(base: base, check)
        privatePaneChecks(base: base, check)
        historyChecks(base: base, check)
        bookmarkChecks(base: base, check)
        hardeningChecks(base: base, check)
        controllerHookChecks(base: base, check)
        finderIntegrationChecks(base: base, check)
        agentHandlerChecks(base: base, check)
    }

    private static func profileAndIsolationChecks(base: URL, _ check: (String, Bool) -> Void) {
        let idA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let idB = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

        check(
            "browser records: rejects traversal and unknown profile strings",
            BrowserRecordProfile.parse("../escape") == nil
                && BrowserRecordProfile.parse("/abs/path") == nil
                && BrowserRecordProfile.parse("a/b") == nil
                && BrowserRecordProfile.parse("default") == .default
                && BrowserRecordProfile.parse("private") == .privatePane
                && BrowserRecordProfile.parse(idA.uuidString) == .profile(idA)
                && BrowserRecordProfile.privatePane.storageDirectory(baseStateDir: base) == nil
        )

        let historyA = BrowserHistoryStore(profile: .profile(idA), baseStateDir: base)
        let historyB = BrowserHistoryStore(profile: .profile(idB), baseStateDir: base)
        let historyDefault = BrowserHistoryStore(profile: .default, baseStateDir: base)
        historyA.record(url: URL(string: "https://alpha.example/docs")!, title: "Alpha Docs")
        historyB.record(url: URL(string: "https://beta.example/api")!, title: "Beta API")

        let bookmarksA = BrowserBookmarkStore(profile: .profile(idA), baseStateDir: base)
        let bookmarksB = BrowserBookmarkStore(profile: .profile(idB), baseStateDir: base)
        bookmarksA.add(url: URL(string: "https://alpha.example")!, title: "Alpha")

        check(
            "browser records: isolates history and bookmarks per profile",
            historyA.count == 1
                && historyB.count == 1
                && historyDefault.count == 0
                && historyA.list().first?.url.host == "alpha.example"
                && historyB.list().first?.url.host == "beta.example"
                && bookmarksA.count == 1
                && bookmarksB.count == 0
        )
    }

    private static func privatePaneChecks(base: URL, _ check: (String, Bool) -> Void) {
        let privateBase = base.appendingPathComponent("private-state", isDirectory: true)
        let history = BrowserHistoryStore(profile: .privatePane, baseStateDir: privateBase)
        let bookmarks = BrowserBookmarkStore(profile: .privatePane, baseStateDir: privateBase)
        let recorded = history.record(url: URL(string: "https://secret.example")!, title: "Secret")
        let added = bookmarks.add(url: URL(string: "https://secret.example")!, title: "Secret")

        check(
            "browser records: private profile stores nothing in memory or on disk",
            recorded == nil
                && added == nil
                && history.count == 0
                && bookmarks.count == 0
                && history.fileURL == nil
                && bookmarks.fileURL == nil
                && !FileManager.default.fileExists(atPath: privateBase.path)
        )
    }

    private static func historyChecks(base: URL, _ check: (String, Bool) -> Void) {
        let id = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let store = BrowserHistoryStore(profile: .profile(id), capacity: 3, baseStateDir: base)
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = t1.addingTimeInterval(10)
        let t3 = t1.addingTimeInterval(20)
        let t4 = t1.addingTimeInterval(30)

        store.record(url: URL(string: "https://one.example")!, title: "One", at: t1)
        store.record(url: URL(string: "https://two.example/guide")!, title: "Guide", at: t2)
        store.record(url: URL(string: "https://one.example")!, title: "", at: t3)
        let first = store.list().first
        check(
            "browser history: deduplicates URL, moves to front, preserves title and increments count",
            store.count == 2
                && first?.url.absoluteString == "https://one.example"
                && first?.title == "One"
                && first?.visitCount == 2
        )

        store.record(url: URL(string: "https://three.example")!, title: "Three", at: t4)
        store.record(url: URL(string: "https://four.example")!, title: "Four", at: t4.addingTimeInterval(10))
        check(
            "browser history: evicts oldest entry beyond capacity",
            store.count == 3
                && !store.list().contains { $0.url.host == "two.example" }
        )

        store.record(url: URL(string: "https://rank-url.example/swift")!, title: "Unrelated", at: t4.addingTimeInterval(20))
        store.record(url: URL(string: "https://other.example")!, title: "Swift Reference", at: t4.addingTimeInterval(15))
        let matches = store.search("swift")
        check(
            "browser history: search ranks title matches above URL matches",
            matches.count == 2 && matches.first?.title == "Swift Reference"
        )

        let removed = store.remove(url: URL(string: "https://other.example")!)
        check("browser history: remove deletes matching URL", removed && store.search("Swift Reference").isEmpty)

        store.clear()
        let reloaded = BrowserHistoryStore(profile: .profile(id), capacity: 3, baseStateDir: base)
        check("browser history: clear persists empty list", store.count == 0 && reloaded.count == 0)
    }

    private static func bookmarkChecks(base: URL, _ check: (String, Bool) -> Void) {
        let id = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
        let store = BrowserBookmarkStore(profile: .profile(id), capacity: 2, baseStateDir: base)
        let first = store.add(
            url: URL(string: "https://docs.example/zig")!,
            title: "Zig Docs",
            folder: "Dev",
            tags: ["zig", "Reference", "ZIG"]
        )
        let duplicate = store.add(
            url: URL(string: "HTTPS://DOCS.EXAMPLE/zig")!,
            title: "Zig Manual",
            folder: "Langs",
            tags: ["manual"]
        )
        check(
            "browser bookmarks: dedups canonical URL and updates metadata in place",
            store.count == 1
                && first != nil
                && duplicate?.id == first?.id
                && duplicate?.title == "Zig Manual"
                && duplicate?.folder == "Langs"
                && duplicate?.tags == ["manual"]
                && store.isBookmarked(URL(string: "https://docs.example/zig")!)
        )

        let second = store.add(
            url: URL(string: "https://news.example")!,
            title: "News",
            folder: "Reading",
            tags: ["zig"]
        )
        let overflow = store.add(url: URL(string: "https://third.example")!, title: "Third")
        check("browser bookmarks: enforces capacity cap", second != nil && overflow == nil && store.count == 2)

        let updated = store.update(id: second!.id, title: "Daily News", folder: .some(nil), tags: ["daily", "zig"])
        check(
            "browser bookmarks: updates title, clears folder and filters by tag",
            updated?.title == "Daily News"
                && updated?.folder == nil
                && store.list(tag: "zig").count == 1
                && store.search("zig").first?.title == "Zig Manual"
        )

        let removedByID = store.remove(id: second!.id)
        let removedByURL = store.remove(url: URL(string: "https://docs.example/zig")!)
        check("browser bookmarks: removes by id and URL", removedByID && removedByURL && store.count == 0)
    }

    private static func hardeningChecks(base: URL, _ check: (String, Bool) -> Void) {
        let disallowed = [
            "file:///etc/passwd",
            "javascript:alert(1)",
            "data:text/html,<script>",
            "about:blank",
        ]
        let allRejected = disallowed.allSatisfy { raw in
            URL(string: raw).flatMap(BrowserRecordURL.sanitizeURL) == nil
        }
        let stripped = BrowserRecordURL.sanitizeURL(URL(string: "HTTPS://user:pass@Example.COM/path")!)
        let cleanText = BrowserRecordURL.sanitizeText("  hi\u{07}\nthere\t\rworld  ", maxLength: 32)
        check(
            "browser records: sanitizes schemes, credentials and control characters",
            allRejected
                && stripped?.absoluteString == "https://example.com/path"
                && cleanText == "hi there world"
        )

        // Permissions, atomic reload, and corrupt/version-mismatch recovery.
        let id = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!
        let history = BrowserHistoryStore(profile: .profile(id), baseStateDir: base)
        history.record(url: URL(string: "https://safe.example")!, title: "Safe")
        guard let fileURL = history.fileURL else {
            check("browser records: sets 0o700 dir and 0o600 file permissions", false)
            return
        }
        let dirAttrs = try? FileManager.default.attributesOfItem(atPath: fileURL.deletingLastPathComponent().path)
        let fileAttrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let dirMode = (dirAttrs?[.posixPermissions] as? NSNumber)?.intValue
        let fileMode = (fileAttrs?[.posixPermissions] as? NSNumber)?.intValue
        check(
            "browser records: sets 0o700 dir and 0o600 file permissions",
            dirMode == 0o700 && fileMode == 0o600
        )

        let reloaded = BrowserHistoryStore(profile: .profile(id), baseStateDir: base)
        check("browser records: round-trips atomically from disk", reloaded.count == 1)

        // Symlink refusal.
        let symID = UUID(uuidString: "66666666-6666-6666-6666-666666666666")!
        let symDir = BrowserRecordProfile.profile(symID).storageDirectory(baseStateDir: base)!
        try? FileManager.default.createDirectory(at: symDir, withIntermediateDirectories: true)
        let target = base.appendingPathComponent("secret.txt")
        try? Data("untouched".utf8).write(to: target)
        let symFile = symDir.appendingPathComponent(BrowserHistoryStore.fileName)
        try? FileManager.default.createSymbolicLink(at: symFile, withDestinationURL: target)
        let symStore = BrowserHistoryStore(profile: .profile(symID), baseStateDir: base)
        symStore.record(url: URL(string: "https://attacker.example")!, title: "Bad")
        let targetText = (try? String(contentsOf: target, encoding: .utf8)) ?? ""
        check("browser records: refuses symlink read and write", targetText == "untouched")

        // Corrupt & wrong-version recovery + oversized refusal.
        let badID = UUID(uuidString: "77777777-7777-7777-7777-777777777777")!
        let badDir = BrowserRecordProfile.profile(badID).storageDirectory(baseStateDir: base)!
        try? FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        let badFile = badDir.appendingPathComponent(BrowserHistoryStore.fileName)
        try? Data("{not json".utf8).write(to: badFile)
        let corrupt = BrowserHistoryStore(profile: .profile(badID), baseStateDir: base)
        try? Data("{\"version\":99,\"entries\":[]}".utf8).write(to: badFile)
        let wrongVersion = BrowserHistoryStore(profile: .profile(badID), baseStateDir: base)
        try? Data(repeating: 0x20, count: BrowserHistoryStore.maxFileBytes + 10).write(to: badFile)
        let oversized = BrowserHistoryStore(profile: .profile(badID), baseStateDir: base)
        check(
            "browser records: recovers safely from corrupt, wrong-version and oversized files",
            corrupt.count == 0 && wrongVersion.count == 0 && oversized.count == 0
        )
    }

    private static func controllerHookChecks(base: URL, _ check: (String, Bool) -> Void) {
        let id = UUID(uuidString: "88888888-8888-8888-8888-888888888888")!
        let store = BrowserHistoryStore(profile: .profile(id), baseStateDir: base)
        let page = RecordTestPage()
        let controller = BrowserPaneController(
            page: page,
            openExternal: { _ in true },
            profile: .profile(id),
            historyStore: store
        )
        _ = controller.load(URL(string: "https://fail.example")!)
        page.fail()
        let afterFail = store.count
        _ = controller.load(URL(string: "https://ok.example/docs")!)
        page.title = "OK Docs"
        page.finish()
        check(
            "browser controller: records only successful non-private navigations",
            afterFail == 0 && store.count == 1 && store.list().first?.title == "OK Docs"
        )

        let privatePage = RecordTestPage()
        let privateController = BrowserPaneController(
            page: privatePage,
            openExternal: { _ in true },
            profile: .privatePane,
            historyStore: store
        )
        _ = privateController.load(URL(string: "https://incognito.example")!)
        privatePage.title = "Incognito"
        privatePage.finish()
        controller.setProfileSelection(.privatePane)
        _ = controller.load(URL(string: "https://switched-private.example")!)
        page.title = "Switched Private"
        page.finish()
        check(
            "browser controller: private pane records nothing even when passed a store or switched at runtime",
            store.count == 1 && privateController.historyStore == nil
        )
    }

    private static func finderIntegrationChecks(base: URL, _ check: (String, Bool) -> Void) {
        let id = UUID(uuidString: "99999999-9999-9999-9999-999999999999")!
        let historyStore = BrowserHistoryStore(profile: .profile(id), baseStateDir: base)
        let bookmarkStore = BrowserBookmarkStore(profile: .profile(id), baseStateDir: base)
        historyStore.record(url: URL(string: "https://history.example/guide")!, title: "Guide Page")
        bookmarkStore.add(
            url: URL(string: "https://bookmark.example/ref")!,
            title: "Reference Book",
            folder: "Docs",
            tags: ["swift"]
        )

        let loaded = BrowserFinderSource.finderItems(profile: .profile(id), baseStateDir: base)
        let privateLoaded = BrowserFinderSource.finderItems(profile: .privatePane, baseStateDir: base)
        let snapshot = FinderWorkspaceSnapshot(
            bookmarks: loaded.bookmarks,
            browserHistory: loaded.history
        )
        let index = FinderIndex(items: snapshot.items)
        let bookmarkHit = index.search("swift").first?.item
        let historyHit = index.search("Guide").first?.item
        let model = FinderModel(items: snapshot.items)
        check(
            "browser finder: loads BrowserPane files into searchable FinderItems with openURL actions",
            loaded.bookmarks.count == 1
                && loaded.history.count == 1
                && privateLoaded.bookmarks.isEmpty
                && privateLoaded.history.isEmpty
                && bookmarkHit?.kind == .bookmark
                && bookmarkHit?.action == .openURL(URL(string: "https://bookmark.example/ref")!)
                && historyHit?.kind == .browserHistory
                && historyHit?.action == .openURL(URL(string: "https://history.example/guide")!)
                && !model.results.isEmpty
        )
    }

    private static func agentHandlerChecks(base: URL, _ check: (String, Bool) -> Void) {
        let previousStateDir = getenv("DAVINCI_STATE_DIR").map { String(cString: $0) }
        setenv("DAVINCI_STATE_DIR", base.appendingPathComponent("agent-state").path, 1)
        defer {
            if let previousStateDir {
                setenv("DAVINCI_STATE_DIR", previousStateDir, 1)
            } else {
                unsetenv("DAVINCI_STATE_DIR")
            }
        }

        let context = AgentCallContext(clientKind: "test")
        func call(_ method: String, _ params: JSONValue) -> Result<JSONValue, AgentError>? {
            runMainTask {
                await AgentRouter.shared.handle(method: method, params: params, context: context)
            }
        }

        let privateRecord = call(
            "browser.history.record",
            .object(["profile": .string("private"), "url": .string("https://secret.example")])
        )
        let privateRefused: Bool
        if case .failure(let error)? = privateRecord { privateRefused = error.code == "invalid_params" } else { privateRefused = false }

        let recorded = call(
            "browser.history.record",
            .object(["url": .string("https://agent.example/page"), "title": .string("Agent Page")])
        )
        let searched = call(
            "browser.history.search",
            .object(["query": .string("Agent")])
        )
        let added = call(
            "browser.bookmarks.add",
            .object([
                "url": .string("https://agent.example/docs"),
                "title": .string("Agent Docs"),
                "folder": .string("Work"),
                "tags": .array([.string("mcp")]),
            ])
        )
        var bookmarkID: String?
        if case .success(let value)? = added {
            bookmarkID = value["bookmark"]?["id"]?.stringValue
        }
        let updated = bookmarkID.flatMap {
            call("browser.bookmarks.update", .object(["id": .string($0), "title": .string("MCP Docs")]))
        }
        let listedBookmarks = call("browser.bookmarks.list", .object(["tag": .string("mcp")]))
        let removedBookmark = bookmarkID.flatMap {
            call("browser.bookmarks.remove", .object(["id": .string($0)]))
        }
        let removedHistory = call(
            "browser.history.remove",
            .object(["url": .string("https://agent.example/page")])
        )
        let cleared = call("browser.history.clear", .object([:]))

        let ok: Bool
        if case .success? = recorded,
           case .success(let searchVal)? = searched, searchVal["count"]?.numberValue == 1,
           case .success(let updateVal)? = updated, updateVal["bookmark"]?["title"]?.stringValue == "MCP Docs",
           case .success(let listVal)? = listedBookmarks, listVal["count"]?.numberValue == 1,
           case .success(let rmBookVal)? = removedBookmark, rmBookVal["removed"]?.boolValue == true,
           case .success(let rmHistVal)? = removedHistory, rmHistVal["removed"]?.boolValue == true,
           case .success(let clearVal)? = cleared, clearVal["cleared"]?.boolValue == true
        {
            ok = true
        } else {
            ok = false
        }
        check("browser agent: router handlers support CRUD, search and private refusal", privateRefused && ok)
    }
}

@MainActor
private final class RecordTestPage: BrowserPage {
    let view = NSView(frame: .zero)
    var currentURL: URL?
    var title: String?
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var pageZoom: Double = 1.0
    var isInspectable = false
    var onStateChange: (() -> Void)?
    var onProcessTerminated: (() -> Void)?
    var onNavigationFailure: ((BrowserNavigationFailure) -> Void)?
    var onNavigationSuccess: (() -> Void)?
    var onPopupRequest: ((BrowserPopupRequest) -> Void)?
    var onAuthenticationRequest:
        ((BrowserHTTPAuthChallenge, @escaping @MainActor @Sendable (BrowserHTTPAuthDecision) -> Void) -> Void)?
    var downloadHandler: BrowserDownloadHandler?

    func setProfileSelection(_ selection: BrowserProfileSelection) {}
    func load(_ url: URL) {
        currentURL = url
        isLoading = true
        onStateChange?()
    }

    func finish() {
        isLoading = false
        onNavigationSuccess?()
        onStateChange?()
    }

    func fail() {
        isLoading = false
        onNavigationFailure?(BrowserNavigationFailure(url: currentURL, kind: .other))
        onStateChange?()
    }

    func goBack() {}
    func goForward() {}
    func reload() {}
    func stopLoading() {}
    func find(_ query: String, forward: Bool, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        completion(false)
    }
}
