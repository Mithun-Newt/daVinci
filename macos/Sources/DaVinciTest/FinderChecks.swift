import AppKit
@testable import DaVinciKit
import Dispatch
import Foundation

@MainActor
enum FinderChecks {
    static func run(_ check: (String, Bool) -> Void) {
        matcherChecks(check)
        shortcutChecks(check)
        recentChecks(check)
        catalogChecks(check)
        indexChecks(check)
        modelChecks(check)
        workspaceChecks(check)
        performanceChecks(check)
        panelChecks(check)
        listChecks(check)
    }

    // MARK: Fuzzy matching

    private static func matcherChecks(_ check: (String, Bool) -> Void) {
        check("finder: empty query matches", FuzzyMatcher.match("", in: "anything")?.score == 0)
        check("finder: empty query has no ranges", FuzzyMatcher.match("", in: "anything")?.ranges == [])
        check("finder: exact match", FuzzyMatcher.match("abc", in: "abc") != nil)
        check("finder: non-subsequence fails", FuzzyMatcher.match("xyz", in: "abc") == nil)
        check("finder: longer query than text fails", FuzzyMatcher.match("abcdef", in: "abc") == nil)
        check("finder: case is folded", FuzzyMatcher.match("ABC", in: "abc") != nil)
        check("finder: diacritics are folded", FuzzyMatcher.match("cafe", in: "Café") != nil)
        check("finder: subsequence skips gaps", FuzzyMatcher.match("abc", in: "a big cat") != nil)
        check(
            "finder: consecutive runs merge",
            FuzzyMatcher.match("abc", in: "xxabc")?.ranges == [2..<5]
        )
        check(
            "finder: split runs stay separate",
            FuzzyMatcher.match("ac", in: "abc")?.ranges == [0..<1, 2..<3]
        )

        let prefix = FuzzyMatcher.match("find", in: "Finder Item")!.score
        let scattered = FuzzyMatcher.match("find", in: "f-i-n-d")!.score
        check("finder: prefix ranks above scattered", prefix > scattered)

        let consecutive = FuzzyMatcher.match("abc", in: "abcdef")!.score
        let gapped = FuzzyMatcher.match("abc", in: "axbxcx")!.score
        check("finder: consecutive ranks above gapped", consecutive > gapped)

        let boundary = FuzzyMatcher.match("ab", in: "x-ab")!.score
        let middle = FuzzyMatcher.match("ab", in: "xab")!.score
        check("finder: word start ranks above middle", boundary > middle)
    }

    // MARK: Shortcuts

    private static func shortcutChecks(_ check: (String, Bool) -> Void) {
        check("finder: Command shortcut display", FinderShortcut("t", .command).display == "⌘T")
        check(
            "finder: shift-command display",
            FinderShortcut("d", .shift, .command).display == "⇧⌘D"
        )
        check(
            "finder: modifier order is control option shift command",
            FinderShortcut("f", .command, .shift, .option, .control).display == "⌃⌥⇧⌘F"
        )
        check("finder: tab glyph", FinderShortcut("tab", .control).display == "⌃⇥")
        check("finder: return glyph", FinderShortcut("return", .command).display == "⌘↩")
        check("finder: space is named", FinderShortcut("space", .command).display == "⌘Space")
        check("finder: command-K", FinderShortcut("k", .command).display == "⌘K")
    }

    // MARK: Recent directories

    private static func recentChecks(_ check: (String, Bool) -> Void) {
        var recents = RecentDirectories(capacity: 3)
        recents.record("/a")
        recents.record("/b")
        recents.record("/c")
        check("finder: recents are newest first", recents.paths == ["/c", "/b", "/a"])

        recents.record("/a")
        check("finder: recording a path moves it to front", recents.paths == ["/a", "/c", "/b"])

        recents.record("/d")
        check("finder: recents are bounded", recents.paths == ["/d", "/a", "/c"])

        recents.record("   ")
        check("finder: blank recents are ignored", recents.paths == ["/d", "/a", "/c"])

        recents.record(" /d/../e ")
        check("finder: recents are normalized", recents.paths == ["/e", "/d", "/a"])

        recents.remove("/d")
        check("finder: a recent can be removed", recents.paths == ["/e", "/a"])

        var initialized = RecentDirectories(capacity: 5, paths: ["/first", "/second"])
        check(
            "finder: initializer keeps newest-first order",
            initialized.paths == ["/first", "/second"]
        )
        initialized.record("/third")
        check("finder: initializer and record agree", initialized.paths == ["/third", "/first", "/second"])

        var zero = RecentDirectories(capacity: 0)
        zero.record("/ignored")
        check("finder: zero capacity stores nothing", zero.paths.isEmpty)

        let items = RecentDirectories(capacity: 4, paths: ["/work/api", "/work/web"]).finderItems()
        check("finder: recents become rows", items.count == 2)
        check("finder: recent title is the directory name", items.first?.title == "api")
        check("finder: recent detail is the path", items.first?.detail == "/work/api")
        check("finder: recent kind", items.first?.kind == .recentDirectory)
        check("finder: recent action opens the directory", items.first?.action == .openDirectory("/work/api"))
    }

    // MARK: Commands

    private static func catalogChecks(_ check: (String, Bool) -> Void) {
        let items = FinderCommandCatalog.items
        check("finder: catalog covers every command", items.count == FinderCommand.allCases.count)
        check(
            "finder: every command with a default binding has a shortcut",
            items.allSatisfy { item in
                guard case .runCommand(let name) = item.action,
                      let action = ShortcutAction(rawValue: name)
                else { return false }
                return (item.shortcut != nil) == (action.defaultBinding != nil)
            }
        )
        check("finder: command ids are unique", Set(items.map(\.id)).count == items.count)
        check(
            "finder: finder command is Command-K",
            FinderCommand.finder.item.shortcut?.display == "⌘K"
        )
        check(
            "finder: the palette row is named Command Palette",
            FinderCommand.finder.item.title == "Command Palette"
        )
        check("finder: new tab is Command-N", FinderCommand.newTab.item.shortcut?.display == "⌘N")
        check(
            "finder: ask and agents settings are command rows",
            FinderCommand.ask.item.action == .runCommand("ask")
                && FinderCommand.settingsAsk.item.action == .runCommand("settings-ask")
                && FinderCommand.agentsSettings.item.action == .runCommand("agents-settings")
        )
        check(
            "finder: split down is Shift-Command-D",
            FinderCommand.splitDown.item.shortcut?.display == "⇧⌘D"
        )
        check(
            "finder: command rows carry the raw action",
            FinderCommand.closePane.item.action == .runCommand("close-pane")
        )
        check("finder: command rows are commands", items.allSatisfy { $0.kind == .command })
    }

    // MARK: Index

    private static func item(
        _ id: String,
        _ kind: FinderItemKind,
        title: String,
        detail: String = "",
        keywords: [String] = []
    ) -> FinderItem {
        FinderItem(
            id: FinderItemID(id),
            kind: kind,
            title: title,
            detail: detail,
            keywords: keywords,
            action: .runCommand(id)
        )
    }

    private static func indexChecks(_ check: (String, Bool) -> Void) {
        let items = [
            item("pane-a", .pane, title: "auth service", detail: "/src/auth"),
            item("pane-b", .pane, title: "web shell", detail: "/src/web"),
            item("tab-a", .tab, title: "auth logs"),
            item("cmd", .command, title: "New Tab", detail: "Open a tab", keywords: ["create"]),
        ]
        let index = FinderIndex(items: items)
        check("finder: empty query returns every row", index.search("").count == 4)
        check("finder: whitespace query returns every row", index.search("   ").count == 4)
        check("finder: query filters", index.search("auth").count == 2)
        check("finder: detail is searchable", index.search("src/web").first?.item.id == FinderItemID("pane-b"))
        check("finder: keyword is searchable", index.search("create").first?.item.id == FinderItemID("cmd"))
        check("finder: unmatched row is absent", index.search("zzzz").isEmpty)
        check("finder: limit bounds the rows", index.search("", limit: 2).count == 2)
        check("finder: limit bounds matches", index.search("a", limit: 1).count <= 1)

        let detailResult = index.search("src/web").first
        check("finder: detail match has no title ranges", detailResult?.titleRanges.isEmpty == true)

        let ranked = FinderIndex(items: [
            item("scattered", .pane, title: "a big cat"),
            item("exact", .pane, title: "abc"),
            item("boundary", .pane, title: "a-b-c"),
        ]).search("abc")
        check(
            "finder: exact ranks first",
            ranked.first?.item.id == FinderItemID("exact")
        )
        check(
            "finder: word starts rank above inner gaps",
            ranked.dropFirst().first?.item.id == FinderItemID("boundary")
        )

        let duplicates = FinderIndex(items: [
            item("same", .pane, title: "one"),
            item("same", .pane, title: "two"),
        ])
        check("finder: duplicate ids collapse", duplicates.search("").count == 1)

        let titleFirst = FinderIndex(items: [
            item("detail", .pane, title: "other", detail: "alpha"),
            item("title", .pane, title: "alpha"),
        ]).search("alpha")
        check("finder: title match outranks detail match", titleFirst.first?.item.id == FinderItemID("title"))

        let prefix = FuzzyMatcher.match("find", in: "Finder")!.score
        let inner = FuzzyMatcher.match("find", in: "Item Finder")!.score
        check("finder: earlier title match ranks higher", prefix > inner)
    }

    // MARK: Model

    private static func modelChecks(_ check: (String, Bool) -> Void) {
        let items = [
            item("one", .pane, title: "alpha"),
            item("two", .pane, title: "beta"),
            item("three", .command, title: "gamma"),
        ]
        var model = FinderModel(items: items)
        check("finder: model starts on the first row", model.selection == 0)
        check("finder: model starts with every row", model.results.count == 3)
        check("finder: model exposes its selected row", model.selectedResult?.item.id == FinderItemID("one"))

        model.setQuery("beta")
        check("finder: model filters", model.results.count == 1)
        check("finder: model resets selection on query", model.selection == 0)
        check("finder: model selects the match", model.selectedResult?.item.id == FinderItemID("two"))

        model.setQuery("")
        model.moveSelection(by: 99)
        check("finder: selection clamps at the bottom", model.selection == 2)
        model.moveSelection(by: -99)
        check("finder: selection clamps at the top", model.selection == 0)

        model.select(2)
        check("finder: selection can be set", model.selection == 2)
        model.select(-4)
        check("finder: selection clamps a negative row", model.selection == 0)

        model.setQuery("gamma")
        model.setItems(items + [item("four", .pane, title: "gamma two")])
        check("finder: new items keep the query", model.results.count == 2)
        check("finder: new items reset the selection", model.selection == 0)

        var empty = FinderModel()
        empty.setQuery("anything")
        empty.moveSelection(by: 1)
        check("finder: empty model has no selection", empty.selectedResult == nil)
        check("finder: empty model keeps selection at zero", empty.selection == 0)
    }

    // MARK: Workspace binding

    private static func workspaceChecks(_ check: (String, Bool) -> Void) {
        var workspace = TabWorkspace()
        let window = workspace.addWindow()
        let build = workspace.newTab(
            in: window,
            content: UUID(),
            title: TabTitle(explicitName: "build", directory: "/work/api"),
            select: true
        )!
        let editor = workspace.newTab(
            in: window,
            content: UUID(),
            title: TabTitle(programTitle: "vim", directory: "/work/web"),
            select: false
        )!

        let tabRows = workspace.finderTabItems()
        check("finder: every tab becomes a row", tabRows.count == 2)
        check("finder: tab row uses the resolved title", tabRows[0].title == "build")
        check("finder: tab row carries the directory", tabRows[0].detail == "/work/api")
        check("finder: tab row kind", tabRows[0].kind == .tab)
        check("finder: tab row selects its tab", tabRows[0].action == .selectTab(build.rawValue))
        check("finder: second tab row selects its tab", tabRows[1].action == .selectTab(editor.rawValue))

        let snapshot = FinderWorkspaceSnapshot(
            workspace: workspace,
            recentDirectories: RecentDirectories(capacity: 4, paths: ["/work/logs"])
        )
        let index = FinderIndex(items: snapshot.items)
        check(
            "finder: snapshot searches tab directories",
            index.search("web").contains { $0.item.action == .selectTab(editor.rawValue) }
        )
        check(
            "finder: snapshot includes recent directories",
            index.search("logs").contains { $0.item.kind == .recentDirectory }
        )
        check(
            "finder: snapshot includes commands",
            snapshot.items.contains { $0.kind == .command }
        )

        let pane = UUID()
        let hidden = UUID()
        let complete = FinderWorkspaceSnapshot(
            panes: [.pane(id: pane, title: "server", directory: "/work/api")],
            workspace: workspace,
            hiddenWindows: [.hiddenWindow(id: hidden, title: "logs")]
        )
        check("finder: snapshot keeps panes first", complete.items.first?.action == .focusPane(pane))
        check(
            "finder: snapshot includes hidden windows",
            complete.items.contains { $0.action == .showHiddenWindow(hidden) }
        )
    }

    // MARK: Frame budget

    private static func performanceChecks(_ check: (String, Bool) -> Void) {
        let items: [FinderItem] = (0..<256).map { index in
            FinderItem.pane(
                id: UUID(),
                title: "project-\(index) shell",
                directory: "/Users/me/code/project-\(index)"
            )
        }
        let index = FinderIndex(items: items)

        check(
            "finder: all 256 panes are reachable",
            index.search("project", limit: 300).count == 256
        )
        check("finder: a fuzzy query matches panes", !index.search("prjc").isEmpty)

        _ = index.search("prjc")
        let iterations = 100
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations {
            _ = index.search("prjc")
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        let perUpdate = Double(elapsed) / Double(iterations)
        check(
            "finder: 256 panes update under one frame",
            perUpdate < 16_666_667
        )
    }

    // MARK: Panel

    private static func panelChecks(_ check: (String, Bool) -> Void) {
        let commandItems = [
            item("cmd-new", .command, title: "New Tab"),
            item("cmd-close", .command, title: "Close Pane"),
            item("cmd-find", .command, title: "Find in Terminal"),
        ]
        let source = FakeFinderSource(items: commandItems)
        let panel = FinderPanelController()
        panel.source = source

        check("finder: panel loads the source snapshot", panel.model.results.count == 3)
        check("finder: panel starts with an empty query", panel.model.query.isEmpty)

        panel.updateQuery("close")
        check("finder: panel filters as you type", panel.model.results.count == 1)
        check("finder: panel selects the top result", panel.model.selectedResult?.item.title == "Close Pane")

        panel.moveSelection(by: 3)
        check("finder: panel keeps selection in range", panel.model.selection == 0)

        let activated = panel.activateSelected()
        check("finder: panel applies the selected action", activated)
        check("finder: panel sends the action to the source", source.performed == [.runCommand("cmd-close")])

        source.accepts = false
        panel.reloadItems()
        check("finder: reload clears the query", panel.model.query.isEmpty)
        check("finder: reload restores every row", panel.model.results.count == 3)
        check("finder: rejected action reports failure", !panel.activateSelected())

        // Palette chrome: borderless, no traffic lights, modal rows.
        let window = panel.window
        check(
            "palette: borderless with no titlebar",
            window.map { !$0.styleMask.contains(.titled) } == true
        )
        check(
            "palette: no close, minimise or zoom button",
            [.closeButton, .miniaturizeButton, .zoomButton].allSatisfy {
                window?.standardWindowButton($0) == nil
            }
        )
        check(
            "palette: clear, shadowed, floating panel that hides on deactivate",
            window?.isOpaque == false
                && window?.backgroundColor == .clear
                && window?.hasShadow == true
                && window?.level == .floating
                && window?.hidesOnDeactivate == true
        )
        check("palette: panel can take key focus", window?.canBecomeKey == true)
        if let content = window?.contentView {
            check(
                "palette: content uses the shared glass modal radius",
                DesignRenderChecks.glassProblems(
                    in: content,
                    content: panel.glassContent,
                    radius: GlassModal.outerCornerRadius
                ).isEmpty
            )
            check(
                "palette: content draws no hand-made rim",
                DesignRenderChecks.borderProblems(in: content).isEmpty
            )
        } else {
            check("palette: content uses the shared glass modal radius", false)
        }
        let table = window?.contentView.flatMap { firstTable(in: $0) }
        check(
            "palette: rows use the shared modal row height",
            table.map { abs($0.rowHeight - DesignTokens.Height.modalRow) <= 0.5 } == true
        )
        check("palette: one column, no category column", table?.numberOfColumns == 1)
    }

    // MARK: List viewport

    /// The issue's list requirements: no more than eight visible rows, the
    /// rest through the native scroller, and the selection kept in view.
    private static func listChecks(_ check: (String, Bool) -> Void) {
        let items = (0..<20).map {
            item("cmd-\($0)", .command, title: "Command \($0)")
        }
        let panel = FinderPanelController()
        panel.source = FakeFinderSource(items: items)
        panel.window?.contentView?.layoutSubtreeIfNeeded()

        let scroll = panel.scrollViewForChecks
        let table = panel.tableViewForChecks
        let viewport = CGFloat(DesignTokens.Palette.visibleRows)
            * DesignTokens.Height.paletteRow

        check(
            "palette: the list has a native vertical scroller",
            scroll.hasVerticalScroller && scroll.verticalScroller != nil
        )
        check(
            "palette: the search field draws no focus ring",
            panel.searchFieldForChecks.focusRingType == .none
        )
        check(
            "palette: the visible list is the eight-row viewport",
            abs(scroll.contentView.bounds.height - viewport) <= 0.5
        )
        check(
            "palette: more results scroll instead of growing the panel",
            table.numberOfRows == items.count
        )
        check(
            "palette: the selection is the shared modal fill, not the table's",
            table.style == .plain && table.selectionHighlightStyle == .none
        )
        let expectedHeight = 2 * GlassModal.contentInset + GlassModal.fieldHeight
            + DesignTokens.Space.m + viewport
        check(
            "palette: the panel sizes to the field and eight rows, with no footer",
            abs(panel.contentSize.height - expectedHeight) <= 0.5
        )
        check(
            "palette: the panel shares the quick-connect width",
            abs(panel.contentSize.width - DesignTokens.QuickConnect.width) <= 0.5
        )
        check(
            "palette: the search field draws no bezel or background",
            !panel.searchFieldForChecks.isBordered
                && !panel.searchFieldForChecks.drawsBackground
        )

        panel.moveSelection(by: 12)
        panel.window?.contentView?.layoutSubtreeIfNeeded()
        scroll.layoutSubtreeIfNeeded()
        check(
            "palette: moving down scrolls the selection into view",
            table.rows(in: table.visibleRect).contains(panel.model.selection)
        )

        panel.moveSelection(by: 20)
        scroll.layoutSubtreeIfNeeded()
        check(
            "palette: the last row scrolls into view",
            panel.model.selection == items.count - 1
                && table.rows(in: table.visibleRect).contains(panel.model.selection)
        )
    }

    private static func firstTable(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for subview in view.subviews {
            if let table = firstTable(in: subview) { return table }
        }
        return nil
    }
}

@MainActor
private final class FakeFinderSource: FinderSource {
    var items: [FinderItem]
    var accepts = true
    private(set) var performed: [FinderAction] = []

    init(items: [FinderItem]) {
        self.items = items
    }

    func finderItems() -> [FinderItem] {
        items
    }

    func performFinderAction(_ action: FinderAction) -> Bool {
        performed.append(action)
        return accepts
    }
}
