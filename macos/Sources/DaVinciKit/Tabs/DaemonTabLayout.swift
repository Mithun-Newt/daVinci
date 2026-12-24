import Foundation

/// The daemon identifies windows, tabs and panes with 32-character hex
/// strings. The app model uses `UUID`, so this is the one conversion point.
public enum DaemonIdentifier {
    public static func uuid(fromHex text: String) -> UUID? {
        guard text.count == 32 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(16)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else {
                return nil
            }
            bytes.append(byte)
            index = next
        }
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    public static func hex(from uuid: UUID) -> String {
        uuid.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }
}

/// One daemon tab and the terminal pane this app attaches to it.
///
/// The tab carries the app's `Tab` model for title and activity state, while
/// the daemon IDs stay alongside it. A tab is never keyed by its position.
public struct TerminalTab: Equatable, Sendable, Identifiable {
    public var tab: Tab
    public let daemonTabID: String
    /// The terminal panes in first-child-first order, as `window.list` reports
    /// them. Splits keep their exact topology in the app; a fresh listing only
    /// gives an approximation of the tree.
    public var paneIDs: [String]
    /// The first pane. Existing single-pane callers keep using this.
    public let paneID: String

    public var id: TabID { tab.id }

    public init?(
        daemonTabID: String,
        paneID: String,
        title: TabTitle = TabTitle()
    ) {
        self.init(daemonTabID: daemonTabID, paneIDs: [paneID], title: title)
    }

    public init?(
        daemonTabID: String,
        paneIDs: [String],
        title: TabTitle = TabTitle()
    ) {
        guard let firstPane = paneIDs.first,
              let tabUUID = DaemonIdentifier.uuid(fromHex: daemonTabID),
              let paneUUID = DaemonIdentifier.uuid(fromHex: firstPane)
        else { return nil }
        self.tab = Tab(
            id: TabID(rawValue: tabUUID),
            content: paneUUID,
            title: title
        )
        self.daemonTabID = daemonTabID
        self.paneIDs = paneIDs
        self.paneID = firstPane
    }

}

/// The app's view of one daemon window: its revision and terminal tabs.
public struct DaemonTabLayout: Equatable, Sendable {
    public let windowID: String
    public let revision: UInt64
    public let tabs: [TerminalTab]

    public init?(windowID: String, revision: UInt64, tabs: [TerminalTab]) {
        guard !tabs.isEmpty else { return nil }
        self.windowID = windowID
        self.revision = revision
        self.tabs = tabs
    }

    /// Read one `window.list` page. `preferredPaneID` keeps the app on the
    /// window named by `DAVINCI_PANE`; otherwise the first window with a
    /// terminal tab wins. Tabs whose only panes are browsers are left to the
    /// browser task.
    public static func parse(
        windowList: [String: Any],
        preferredPaneID: String? = nil
    ) -> DaemonTabLayout? {
        let revision = (windowList["revision"] as? NSNumber)?.uint64Value ?? 0
        let windows = windowList["windows"] as? [[String: Any]] ?? []

        var chosen: [String: Any]?
        if let preferredPaneID {
            chosen = windows.first { window in
                let tabs = window["tabs"] as? [[String: Any]] ?? []
                return tabs.contains { tab in
                    let panes = tab["panes"] as? [[String: Any]] ?? []
                    return panes.contains { $0["pane_id"] as? String == preferredPaneID }
                }
            }
        }
        if chosen == nil {
            chosen = windows.first { window in
                let tabs = window["tabs"] as? [[String: Any]] ?? []
                return tabs.contains { tab in
                    let panes = tab["panes"] as? [[String: Any]] ?? []
                    return panes.contains { $0["kind"] as? String == "terminal" }
                }
            }
        }
        guard let window = chosen,
              let windowID = window["window_id"] as? String
        else { return nil }

        var tabs: [TerminalTab] = []
        for tab in window["tabs"] as? [[String: Any]] ?? [] {
            guard let tabID = tab["tab_id"] as? String else { continue }
            let panes = tab["panes"] as? [[String: Any]] ?? []
            let paneIDs = panes.compactMap { pane -> String? in
                guard pane["kind"] as? String == "terminal" else { return nil }
                return pane["pane_id"] as? String
            }
            if let terminalTab = TerminalTab(daemonTabID: tabID, paneIDs: paneIDs) {
                tabs.append(terminalTab)
            }
        }
        return DaemonTabLayout(windowID: windowID, revision: revision, tabs: tabs)
    }

    /// The window created by `window.create`, which already has one tab.
    public static func parseCreation(_ result: [String: Any]) -> DaemonTabLayout? {
        guard let windowID = result["window_id"] as? String,
              let tabID = result["tab_id"] as? String,
              let paneID = result["pane_id"] as? String
        else { return nil }
        let revision = (result["revision"] as? NSNumber)?.uint64Value ?? 0
        guard let tab = TerminalTab(daemonTabID: tabID, paneID: paneID) else {
            return nil
        }
        return DaemonTabLayout(windowID: windowID, revision: revision, tabs: [tab])
    }
}

/// How a fresh `window.list` differs from the tabs and panes one window shows.
/// The daemon sends no layout events, so a change by another client (the CLI,
/// an agent, a script) is found by comparing a listing. Removals are listed
/// so dropping a pane keeps the split tree of the rest; additions only say
/// that the listing has terminal panes or tabs the window does not draw.
public struct DaemonLayoutChanges: Equatable, Sendable {
    public private(set) var windowGone = false
    public private(set) var tabIDs: [String] = []
    public private(set) var paneIDs: [String] = []
    public private(set) var hasAdditions = false

    public var isEmpty: Bool { !windowGone && tabIDs.isEmpty && paneIDs.isEmpty && !hasAdditions }

    /// `shown` is each tab's daemon ID and the pane IDs the window draws for it.
    public init(windowList: [String: Any], windowID: String, shown: [(tabID: String, paneIDs: [String])]) {
        let windows = windowList["windows"] as? [[String: Any]] ?? []
        guard let window = windows.first(where: { $0["window_id"] as? String == windowID }) else {
            // A later page may still hold the window; only a final page proves it gone.
            windowGone = windowList["next_offset"] == nil
            return
        }
        var listed: [String: Set<String>] = [:]
        var listedTerminals: [String: Set<String>] = [:]
        for tab in window["tabs"] as? [[String: Any]] ?? [] {
            guard let tabID = tab["tab_id"] as? String else { continue }
            let panes = tab["panes"] as? [[String: Any]] ?? []
            listed[tabID] = Set(panes.compactMap { $0["pane_id"] as? String })
            listedTerminals[tabID] = Set(panes.compactMap { pane in
                pane["kind"] as? String == "terminal" ? pane["pane_id"] as? String : nil
            })
        }
        let shownByTab = Dictionary(shown.map { ($0.tabID, Set($0.paneIDs)) }, uniquingKeysWith: { first, _ in first })
        for tab in shown {
            guard let panes = listed[tab.tabID] else {
                tabIDs.append(tab.tabID)
                continue
            }
            paneIDs += tab.paneIDs.filter { !panes.contains($0) }
        }
        for (tabID, terminals) in listedTerminals where !terminals.isEmpty {
            if !terminals.isSubset(of: shownByTab[tabID] ?? []) {
                hasAdditions = true
            }
        }
    }
}
