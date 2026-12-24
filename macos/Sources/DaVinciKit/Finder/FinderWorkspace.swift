import Foundation

extension TabWorkspace {
    /// Finder rows for every tab, in window order. A row selects its tab and
    /// carries the last known directory as detail, so a path search works
    /// without reading anything from the tab's content handle.
    public func finderTabItems() -> [FinderItem] {
        windows.flatMap { window in
            window.tabs.map { tab in
                FinderItem.tab(
                    id: tab.id.rawValue,
                    title: tab.title.display,
                    detail: tab.title.directory ?? ""
                )
            }
        }
    }
}

/// Builds the snapshot a host returns from `FinderSource.finderItems()`.
///
/// Panes and hidden windows come from their owners until those models exist;
/// tabs come from `TabWorkspace`, directories from the bounded recent list,
/// and commands from the catalog. The order is the order the finder shows on
/// an empty query.
public struct FinderWorkspaceSnapshot: Sendable {
    public let items: [FinderItem]

    public init(
        panes: [FinderItem] = [],
        workspace: TabWorkspace = TabWorkspace(),
        hiddenWindows: [FinderItem] = [],
        recentDirectories: RecentDirectories = RecentDirectories(),
        bookmarks: [FinderItem] = [],
        browserHistory: [FinderItem] = [],
        machines: [FinderItem] = [],
        query: String = "",
        commands: [FinderItem] = FinderCommandCatalog.items
    ) {
        var machineRows: [FinderItem] = [.connectMachinePrompt()]
        machineRows.append(contentsOf: machines)
        if let host = MachineHost.candidate(from: query) {
            machineRows.append(.connectMachine(host: host))
        }
        self.items = panes
            + workspace.finderTabItems()
            + hiddenWindows
            + recentDirectories.finderItems()
            + bookmarks
            + browserHistory
            + machineRows
            + commands
    }
}
