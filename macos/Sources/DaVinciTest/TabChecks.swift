import AppKit
import DaVinciKit
import Foundation

@MainActor
enum TabChecks {
    static func run(_ check: (String, Bool) -> Void) {
        titleChecks(check)
        activityChecks(check)
        workspaceChecks(check)
        hundredTabChecks(check)
        daemonLayoutChecks(check)
        sessionNameChecks(check)
    }

    private static func sessionNameChecks(_ check: (String, Bool) -> Void) {
        check(
            "sessions: candidate names are one lowercase word",
            SessionNames.candidates.allSatisfy {
                !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isLowercase && $0.isLetter }
            }
        )
        check(
            "sessions: candidate names are unique",
            Set(SessionNames.candidates).count == SessionNames.candidates.count
        )

        let tabA = "test-\(UUID().uuidString)"
        let tabB = "test-\(UUID().uuidString)"
        defer {
            UserDefaults.standard.removeObject(forKey: SessionNames.key(for: tabA))
            UserDefaults.standard.removeObject(forKey: SessionNames.key(for: tabB))
        }
        let first = SessionNames.name(for: tabA, taken: [])
        check("sessions: the first name comes from the list", SessionNames.candidates.contains(first))
        check("sessions: the name is stable", SessionNames.name(for: tabA, taken: []) == first)
        check(
            "sessions: a taken name is skipped",
            SessionNames.name(for: tabB, taken: [first]) != first
        )

        check(
            "sessions: one lowercase word validates",
            SessionNames.validate("orion", taken: []).isSuccess
        )
        check(
            "sessions: uppercase is rejected",
            SessionNames.validate("Orion", taken: []).isFailure
        )
        check(
            "sessions: two words are rejected",
            SessionNames.validate("big dipper", taken: []).isFailure
        )
        check(
            "sessions: digits are rejected",
            SessionNames.validate("orion2", taken: []).isFailure
        )
        check(
            "sessions: a duplicate is rejected",
            SessionNames.validate("orion", taken: ["orion"]).isFailure
        )
    }

    private static func titleChecks(_ check: (String, Bool) -> Void) {
        check("tabs: default title", TabTitle().display == "Session")
        check("tabs: the session fallback is not a program name", TabTitle.fallback != "Terminal")
        check(
            "tabs: program title beats directory",
            TabTitle(programTitle: "vim notes.txt", directory: "/Users/me/code").display
                == "vim notes.txt"
        )
        check(
            "tabs: directory basename",
            TabTitle(directory: "/Users/me/code/daVinci").display == "daVinci"
        )
        check(
            "tabs: directory root keeps slash",
            TabTitle(directory: "/").display == "/"
        )
        check(
            "tabs: trailing slash is ignored",
            TabTitle(directory: "/Users/me/code/daVinci/").display == "daVinci"
        )
        check(
            "tabs: explicit name wins",
            TabTitle(
                explicitName: "build",
                programTitle: "zsh",
                directory: "/tmp"
            ).display == "build"
        )

        var title = TabTitle(programTitle: "zsh", directory: "/tmp/project")
        title.rename("deploy")
        check("tabs: rename overrides", title.display == "deploy")
        check("tabs: rename is marked", title.isRenamed)
        title.rename("   ")
        check("tabs: blank rename clears", !title.isRenamed)
        check("tabs: cleared rename falls back to program", title.display == "zsh")
        title.setProgramTitle(nil)
        check("tabs: cleared program falls back to directory", title.display == "project")
        title.setDirectory("")
        check("tabs: cleared directory falls back", title.display == "Session")

        check(
            "tabs: control characters become one space",
            TabTitle(programTitle: "a\nb\tc").display == "a b c"
        )
        check(
            "tabs: surrounding whitespace is trimmed",
            TabTitle(programTitle: "  hello  ").display == "hello"
        )
        check("tabs: empty title is nil", TabTitle.clean("") == nil)
        check("tabs: whitespace title is nil", TabTitle.clean(" \t\n ") == nil)
        check(
            "tabs: non-ascii survives",
            TabTitle(programTitle: "café 世界").display == "café 世界"
        )

        let long = String(repeating: "a", count: TabTitle.maximumLength + 80)
        let cleaned = TabTitle(programTitle: long).display
        check("tabs: overlong title is capped", cleaned.count == TabTitle.maximumLength)
        check(
            "tabs: title at the cap is unchanged",
            TabTitle(programTitle: String(repeating: "b", count: TabTitle.maximumLength))
                .display.count == TabTitle.maximumLength
        )
    }

    private static func activityChecks(_ check: (String, Bool) -> Void) {
        var workspace = TabWorkspace()
        let window = workspace.addWindow()
        workspace.newTab(in: window, content: UUID(), title: TabTitle(programTitle: "one"), select: true)
        workspace.newTab(in: window, content: UUID(), title: TabTitle(programTitle: "two"), select: false)
        let ids = workspace.window(window)!.tabs.map(\.id)
        let selected = ids[0]
        let background = ids[1]

        check("tabs: output in a background tab marks it", workspace.noteOutput(background))
        check(
            "tabs: background tab shows unseen output",
            workspace.tab(background)?.hasUnseenOutput == true
        )
        check("tabs: output in the selected tab is seen", !workspace.noteOutput(selected))
        check(
            "tabs: selected tab has no unseen mark",
            workspace.tab(selected)?.hasUnseenOutput == false
        )

        check("tabs: bell marks even the selected tab", workspace.noteBell(selected))
        check("tabs: selected tab has a bell", workspace.tab(selected)?.hasBell == true)
        check("tabs: unknown output is ignored", !workspace.noteOutput(TabID()))
        check("tabs: unknown bell is ignored", !workspace.noteBell(TabID()))
        check("tabs: unknown acknowledge is ignored", !workspace.acknowledgeBell(TabID()))

        check("tabs: selecting clears both marks", workspace.selectTab(background))
        check(
            "tabs: selected tab is clean",
            workspace.tab(background)?.hasUnseenOutput == false
                && workspace.tab(background)?.hasBell == false
        )
        check("tabs: other tab keeps its bell", workspace.tab(selected)?.hasBell == true)
        check("tabs: explicit acknowledge clears the bell", workspace.acknowledgeBell(selected))
        check("tabs: bell is gone", workspace.tab(selected)?.hasBell == false)
    }

    private static func workspaceChecks(_ check: (String, Bool) -> Void) {
        var workspace = TabWorkspace()
        let window = workspace.addWindow()
        let duplicate = workspace.addWindow(window)
        check("tabs: duplicate window id is not added", duplicate == window && workspace.windows.count == 1)
        let other = workspace.addWindow()
        check("tabs: two windows", workspace.windows.count == 2)
        check(
            "tabs: new tab in unknown window fails",
            workspace.newTab(in: UUID(), content: UUID()) == nil
        )

        let first = workspace.newTab(
            in: window,
            content: UUID(),
            title: TabTitle(programTitle: "first")
        )
        let second = workspace.newTab(
            in: window,
            content: UUID(),
            title: TabTitle(programTitle: "second"),
            select: false
        )
        check("tabs: first tab selected", workspace.window(window)?.selectedTabID == first)
        check("tabs: unselected new tab keeps selection", workspace.window(window)?.selectedTabID == first)
        let third = workspace.newTab(
            in: window,
            content: UUID(),
            title: TabTitle(programTitle: "third"),
            select: false,
            at: -10
        )
        check("tabs: negative insertion clamps to front", workspace.window(window)?.tabs.first?.id == third)
        let fourth = workspace.newTab(
            in: window,
            content: UUID(),
            title: TabTitle(programTitle: "fourth"),
            select: false,
            at: 999
        )
        check("tabs: huge insertion clamps to end", workspace.window(window)?.tabs.last?.id == fourth)

        check("tabs: select by id", workspace.selectTab(second!))
        check("tabs: selected id changes", workspace.window(window)?.selectedTabID == second)
        check("tabs: select unknown id fails", !workspace.selectTab(TabID()))
        check("tabs: select out of range fails", !workspace.selectTab(in: window, at: 99))
        check("tabs: select negative fails", !workspace.selectTab(in: window, at: -1))

        check("tabs: next wraps", workspace.selectNextTab(in: window))
        check("tabs: next moves forward", workspace.window(window)?.selectedTabID == fourth)
        check("tabs: previous wraps", workspace.selectPreviousTab(in: window))
        check("tabs: previous moves back", workspace.window(window)?.selectedTabID == second)
        check("tabs: last tab", workspace.selectLastTab(in: window))
        check("tabs: last is last", workspace.window(window)?.selectedTabID == fourth)
        check("tabs: next without wrap at end fails", !workspace.selectNextTab(in: window, wrapping: false))
        check("tabs: first tab", workspace.selectFirstTab(in: window))
        check("tabs: previous without wrap at front fails", !workspace.selectPreviousTab(in: window, wrapping: false))
        check("tabs: empty window has no next", workspace.selectNextTab(in: other) == false)
        check("tabs: empty window has no previous", workspace.selectPreviousTab(in: other) == false)
        check("tabs: empty window has no first", workspace.selectFirstTab(in: other) == false)
        check("tabs: empty window has no last", workspace.selectLastTab(in: other) == false)

        check("tabs: reorder within window", workspace.moveTab(third!, toIndex: 3, in: window))
        check(
            "tabs: reorder moves to the end",
            workspace.window(window)?.tabs.last?.id == third
        )
        check("tabs: reorder preserves selection", workspace.window(window)?.selectedTabID == third)
        check(
            "tabs: reorder to the same window through the window API",
            workspace.moveTab(third!, to: window, at: 0)
        )
        check("tabs: reorder clamps to the front", workspace.window(window)?.tabs.first?.id == third)
        check("tabs: move from another window fails", !workspace.moveTab(second!, toIndex: 0, in: other))

        let movedContent = workspace.tab(third!)!.content
        check("tabs: move between windows", workspace.moveTab(third!, to: other, at: 0))
        check("tabs: moved tab is in the destination", workspace.window(other)?.tabs.first?.id == third)
        check("tabs: moved tab is selected there", workspace.window(other)?.selectedTabID == third)
        check("tabs: moved tab keeps its content", workspace.tab(third!)?.content == movedContent)
        check("tabs: source window keeps its selection", workspace.window(window)?.selectedTabID == first)
        check("tabs: move to an unknown window fails", !workspace.moveTab(second!, to: UUID(), at: 0))
        check("tabs: failed move leaves the tab", workspace.tab(second!) != nil)

        check("tabs: rename target", workspace.renameTab(first!, to: "shell"))
        check("tabs: rename is visible", workspace.tab(first!)?.title.display == "shell")
        check("tabs: rename unknown fails", !workspace.renameTab(TabID(), to: "x"))
        check("tabs: program title update", workspace.setProgramTitle(first!, "zsh"))
        workspace.renameTab(first!, to: nil)
        check("tabs: cleared rename reveals program", workspace.tab(first!)?.title.display == "zsh")
        check("tabs: directory update", workspace.setDirectory(first!, "/tmp/daVinci"))
        check("tabs: directory is behind program", workspace.tab(first!)?.title.display == "zsh")
        workspace.setProgramTitle(first!, nil)
        check("tabs: directory shows after program clears", workspace.tab(first!)?.title.display == "daVinci")
        check("tabs: unknown title update fails", !workspace.setProgramTitle(TabID(), "x"))

        let closed = workspace.closeTab(first!)
        check("tabs: close reports the removed tab", closed?.tab.id == first)
        check("tabs: close reports the source window", closed?.windowID == window)
        check("tabs: close reports selection", closed?.wasSelected == true)
        check("tabs: close selects the next tab", workspace.window(window)?.selectedTabID == second)
        check("tabs: close unknown returns nil", workspace.closeTab(TabID()) == nil)

        let remaining = workspace.window(window)?.tabs.map(\.id) ?? []
        for id in remaining {
            _ = workspace.closeTab(id)
        }
        check("tabs: closing every tab removes the window", workspace.window(window) == nil)
        check("tabs: other window is untouched", workspace.window(other)?.tabs.count == 1)
        check("tabs: last close on the last window empties the tree", workspace.closeTab(third!) != nil)
        check("tabs: tree is empty", workspace.windows.isEmpty)

        var removal = TabWorkspace()
        let removeWindow = removal.addWindow()
        _ = removal.newTab(in: removeWindow, content: UUID())
        check("tabs: remove window returns its tabs", removal.removeWindow(removeWindow)?.count == 1)
        check("tabs: remove unknown window returns nil", removal.removeWindow(UUID()) == nil)

        var single = TabWorkspace()
        let source = single.addWindow()
        let destination = single.addWindow()
        let only = single.newTab(in: source, content: UUID())!
        check("tabs: moving the only tab", single.moveTab(only, to: destination, at: 0))
        check("tabs: empty source window is removed", single.window(source) == nil)
        check("tabs: destination now owns the tab", single.window(destination)?.selectedTabID == only)
    }

    private static func hundredTabChecks(_ check: (String, Bool) -> Void) {
        var workspace = TabWorkspace()
        let first = workspace.addWindow()
        var ids: [TabID] = []
        for index in 0..<100 {
            let id = workspace.newTab(
                in: first,
                content: UUID(),
                title: TabTitle(programTitle: "tab \(index)"),
                select: false
            )
            if let id {
                ids.append(id)
            }
        }
        check("tabs: 100 tabs created", workspace.window(first)?.tabs.count == 100)
        check("tabs: 100 unique ids", Set(ids.map(\.rawValue)).count == 100)
        check("tabs: creation order is preserved", workspace.window(first)?.tabs.map(\.id) == ids)

        var everyIndexSelected = true
        for index in 0..<100 {
            if !workspace.selectTab(in: first, at: index)
                || workspace.window(first)?.selectedTabID != ids[index]
            {
                everyIndexSelected = false
                break
            }
        }
        check("tabs: every one of 100 tabs is keyboard selectable by index", everyIndexSelected)

        _ = workspace.selectTab(in: first, at: 99)
        check("tabs: next wraps from 100 to 0", workspace.selectNextTab(in: first))
        check("tabs: wrapped to the first tab", workspace.window(first)?.selectedTabID == ids[0])
        check("tabs: previous wraps from 0 to 99", workspace.selectPreviousTab(in: first))
        check("tabs: wrapped to the last tab", workspace.window(first)?.selectedTabID == ids[99])

        check("tabs: reorder first to last", workspace.moveTab(ids[0], toIndex: 99, in: first))
        check("tabs: reordered tab is last", workspace.window(first)?.tabs.last?.id == ids[0])
        check("tabs: reorder keeps all 100", workspace.window(first)?.tabs.count == 100)
        check("tabs: reorder last to first", workspace.moveTab(ids[0], toIndex: 0, in: first))
        check("tabs: reordered tab is first", workspace.window(first)?.tabs.first?.id == ids[0])

        let second = workspace.addWindow()
        for id in ids.prefix(50) {
            _ = workspace.moveTab(id, to: second, at: workspace.window(second)?.tabs.count ?? 0)
        }
        check("tabs: 50 tabs moved out", workspace.window(first)?.tabs.count == 50)
        check("tabs: 50 tabs moved in", workspace.window(second)?.tabs.count == 50)
        check(
            "tabs: no tab was duplicated or lost",
            Set(workspace.windows.flatMap { $0.tabs.map(\.id.rawValue) }).count == 100
        )
        check(
            "tabs: moved tabs become selected in the destination",
            workspace.window(second)?.selectedTabID == ids[49]
        )
        check(
            "tabs: source still has a selection",
            workspace.window(first)?.selectedTabID != nil
        )

        for id in ids {
            _ = workspace.closeTab(id)
        }
        check("tabs: closing all 100 removes both windows", workspace.windows.isEmpty)
    }

    private static func daemonLayoutChecks(_ check: (String, Bool) -> Void) {
        let windowID = String(repeating: "1", count: 32)
        let tabID = String(repeating: "2", count: 32)
        let paneID = String(repeating: "3", count: 32)

        let parsed = DaemonTabLayout.parse(windowList: [
            "revision": NSNumber(value: 7),
            "windows": [[
                "window_id": windowID,
                "title": "daVinci",
                "tabs": [[
                    "tab_id": tabID,
                    "panes": [["pane_id": paneID, "kind": "terminal"]],
                ]],
            ]],
        ])
        check("tabs-daemon: window.list becomes a layout", parsed?.revision == 7)
        check("tabs-daemon: layout keeps the daemon tab", parsed?.tabs.first?.daemonTabID == tabID)
        check("tabs-daemon: layout keeps the pane", parsed?.tabs.first?.paneID == paneID)
        check(
            "tabs-daemon: layout maps the id to the tab model",
            parsed?.tabs.first?.id.rawValue == DaemonIdentifier.uuid(fromHex: tabID)
        )
        check("tabs-daemon: a hex id round trips", {
            guard let uuid = DaemonIdentifier.uuid(fromHex: tabID) else { return false }
            return DaemonIdentifier.hex(from: uuid) == tabID
        }())
        check("tabs-daemon: a short id is rejected", DaemonIdentifier.uuid(fromHex: "abc") == nil)
        check(
            "tabs-daemon: a non-hex id is rejected",
            DaemonIdentifier.uuid(fromHex: String(repeating: "z", count: 32)) == nil
        )
        check(
            "tabs-daemon: an invalid tab id is rejected",
            TerminalTab(daemonTabID: "nope", paneID: paneID) == nil
        )

        let browserOnly = DaemonTabLayout.parse(windowList: [
            "revision": NSNumber(value: 1),
            "windows": [[
                "window_id": windowID,
                "title": "daVinci",
                "tabs": [[
                    "tab_id": tabID,
                    "panes": [["pane_id": paneID, "kind": "browser"]],
                ]],
            ]],
        ])
        check("tabs-daemon: a browser-only window has no terminal layout", browserOnly == nil)
        check(
            "tabs-daemon: an empty window list has no layout",
            DaemonTabLayout.parse(windowList: ["revision": 0, "windows": []]) == nil
        )

        let otherPane = String(repeating: "4", count: 32)
        let otherTab = String(repeating: "5", count: 32)
        let shown: [(tabID: String, paneIDs: [String])] = [
            (tabID, [paneID, otherPane]),
            (otherTab, [String(repeating: "6", count: 32)]),
        ]
        let oneTabLeft: [String: Any] = [
            "revision": NSNumber(value: 9),
            "windows": [[
                "window_id": windowID,
                "tabs": [["tab_id": tabID, "panes": [["pane_id": paneID, "kind": "terminal"]]]],
            ]],
        ]
        let removed = DaemonLayoutChanges(windowList: oneTabLeft, windowID: windowID, shown: shown)
        check("tabs-daemon: an outside close drops the missing pane", removed.paneIDs == [otherPane])
        check("tabs-daemon: an outside close drops the missing tab", removed.tabIDs == [otherTab])
        check("tabs-daemon: the window is still there", !removed.windowGone)
        let unchanged = DaemonLayoutChanges(
            windowList: oneTabLeft,
            windowID: windowID,
            shown: [(tabID, [paneID])]
        )
        check("tabs-daemon: a matching listing removes nothing", unchanged.isEmpty)
        let gone = DaemonLayoutChanges(
            windowList: ["revision": NSNumber(value: 10), "windows": []],
            windowID: windowID,
            shown: shown
        )
        check("tabs-daemon: a final page without the window means it is gone", gone.windowGone)
        let paged = DaemonLayoutChanges(
            windowList: ["revision": NSNumber(value: 10), "windows": [], "next_offset": NSNumber(value: 64)],
            windowID: windowID,
            shown: shown
        )
        check("tabs-daemon: a window on a later page is not gone", paged.isEmpty)
        check("tabs-daemon: removals alone are not additions", !removed.hasAdditions)
        let added = DaemonLayoutChanges(
            windowList: [
                "revision": NSNumber(value: 11),
                "windows": [[
                    "window_id": windowID,
                    "tabs": [["tab_id": tabID, "panes": [
                        ["pane_id": paneID, "kind": "terminal"],
                        ["pane_id": otherPane, "kind": "terminal"],
                    ]]],
                ]],
            ],
            windowID: windowID,
            shown: [(tabID, [paneID])]
        )
        check("tabs-daemon: an outside split is an addition", added.hasAdditions && added.paneIDs.isEmpty)
        let browserAdded = DaemonLayoutChanges(
            windowList: [
                "revision": NSNumber(value: 12),
                "windows": [[
                    "window_id": windowID,
                    "tabs": [["tab_id": tabID, "panes": [
                        ["pane_id": paneID, "kind": "terminal"],
                        ["pane_id": otherPane, "kind": "browser"],
                    ]]],
                ]],
            ],
            windowID: windowID,
            shown: [(tabID, [paneID])]
        )
        check("tabs-daemon: a browser pane is not a terminal addition", browserAdded.isEmpty)

        let creation = DaemonTabLayout.parseCreation([
            "window_id": windowID,
            "tab_id": tabID,
            "pane_id": paneID,
            "revision": NSNumber(value: 3),
        ])
        check("tabs-daemon: window.create becomes a layout", creation?.tabs.count == 1)
        check("tabs-daemon: creation keeps its revision", creation?.revision == 3)
        check(
            "tabs-daemon: a creation missing a pane is rejected",
            DaemonTabLayout.parseCreation(["window_id": windowID, "tab_id": tabID]) == nil
        )

        let preferred = DaemonTabLayout.parse(
            windowList: [
                "revision": NSNumber(value: 1),
                "windows": [[
                    "window_id": windowID,
                    "title": "first",
                    "tabs": [[
                        "tab_id": tabID,
                        "panes": [["pane_id": paneID, "kind": "terminal"]],
                    ]],
                ]],
            ],
            preferredPaneID: String(repeating: "4", count: 32)
        )
        check("tabs-daemon: an unknown preferred pane falls back", preferred?.windowID == windowID)
    }

}

private extension Result {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }

    var isFailure: Bool { !isSuccess }
}
