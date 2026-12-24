import Foundation

public struct WorkspacePane: Equatable, Sendable {
    public let id: WorkspaceID
    public var kind: WorkspacePaneKind

    public init(id: WorkspaceID, kind: WorkspacePaneKind = .terminal) {
        self.id = id
        self.kind = kind
    }
}

public struct WorkspaceSplit: Equatable, Sendable {
    public let id: WorkspaceID
    public var axis: WorkspaceAxis
    /// Share of the split's size given to `first`, clamped to 0.05...0.95.
    public var ratio: Double
    public var first: WorkspaceNode
    public var second: WorkspaceNode

    public init(
        id: WorkspaceID,
        axis: WorkspaceAxis,
        ratio: Double,
        first: WorkspaceNode,
        second: WorkspaceNode
    ) {
        self.id = id
        self.axis = axis
        self.ratio = ratio
        self.first = first
        self.second = second
    }
}

/// A split or a pane. A pane's ID is its leaf's ID; a split has its own ID.
public indirect enum WorkspaceNode: Equatable, Sendable {
    case pane(WorkspacePane)
    case split(WorkspaceSplit)

    public var id: WorkspaceID {
        switch self {
        case .pane(let pane): pane.id
        case .split(let split): split.id
        }
    }

    public var paneCount: Int {
        switch self {
        case .pane: 1
        case .split(let split): split.first.paneCount + split.second.paneCount
        }
    }
}

/// The app-side mirror of one tab's split tree. It mirrors P4.2's actions and
/// geometry but does not own a process or a PTY; the daemon remains the source
/// of truth and replaces this value with the tree it reports.
public struct SplitLayout: Equatable, Sendable {
    public private(set) var root: WorkspaceNode
    public private(set) var focus: WorkspaceID
    public private(set) var zoomed: Bool

    public init(pane: WorkspaceID, kind: WorkspacePaneKind = .terminal) {
        self.root = .pane(WorkspacePane(id: pane, kind: kind))
        self.focus = pane
        self.zoomed = false
    }

    public init(root: WorkspaceNode, focus: WorkspaceID, zoomed: Bool = false) throws {
        guard Self.findPane(root, id: focus) != nil else { throw WorkspaceError.invalidFocus }
        self.root = root
        self.focus = focus
        self.zoomed = zoomed
    }

    public var paneCount: Int {
        root.paneCount
    }

    public var isSinglePane: Bool {
        paneCount <= 1
    }

    /// First-child-first traversal order, matching `window.list`.
    public var paneIDs: [WorkspaceID] {
        var result: [WorkspaceID] = []
        result.reserveCapacity(paneCount)
        Self.collectPanes(root, into: &result)
        return result
    }

    public var visiblePaneIDs: [WorkspaceID] {
        zoomed ? [focus] : paneIDs
    }

    public var visiblePaneCount: Int {
        zoomed ? 1 : paneCount
    }

    public func contains(_ pane: WorkspaceID) -> Bool {
        Self.contains(root, pane: pane)
    }

    public func pane(_ id: WorkspaceID) -> WorkspacePane? {
        Self.findPane(root, id: id)
    }

    public func node(_ id: WorkspaceID) -> WorkspaceNode? {
        Self.findNode(root, id: id)
    }

    public func splitNode(_ id: WorkspaceID) -> WorkspaceSplit? {
        guard let node = Self.findNode(root, id: id), case .split(let split) = node else { return nil }
        return split
    }

    /// The split whose child is `id`, or nil for a root pane.
    public func parentSplit(of id: WorkspaceID) -> WorkspaceSplit? {
        Self.parentSplit(root, of: id)
    }

    /// Number of splits between the root and `id`.
    public func depth(of id: WorkspaceID) -> Int? {
        Self.depth(root, target: id, level: 0)
    }

    // MARK: - Actions

    /// Replaces `pane` with a split holding it and `newPane`, then focuses the
    /// new pane. Returns the new pane's ID, as `pane.split` does.
    @discardableResult
    public mutating func split(
        _ paneID: WorkspaceID,
        direction: WorkspaceDirection,
        newPane: WorkspaceID,
        splitID: WorkspaceID = .random(),
        kind: WorkspacePaneKind = .terminal
    ) throws -> WorkspaceID {
        guard let level = depth(of: paneID), pane(paneID) != nil else {
            throw WorkspaceError.unknownPane
        }
        guard newPane != paneID, !contains(newPane), !contains(splitID), splitID != newPane else {
            throw WorkspaceError.duplicatePane
        }
        guard level + 1 <= WorkspaceLimits.maxSplitDepth else {
            throw WorkspaceError.splitTooDeep
        }
        guard paneCount < WorkspaceLimits.maxPanes else {
            throw WorkspaceError.tooManyPanes
        }

        let added = WorkspacePane(id: newPane, kind: kind)
        let (replaced, found) = Self.splitting(
            root,
            target: paneID,
            added: added,
            splitID: splitID,
            axis: direction.axis,
            newFirst: direction.newIsFirst
        )
        guard found else { throw WorkspaceError.unknownPane }
        root = replaced
        focus = newPane
        zoomed = false
        return newPane
    }

    /// Removes a pane and promotes its sibling. Closing the tab's last pane is
    /// P10.2's job, so this reports `lastPane` and changes nothing.
    public mutating func close(_ paneID: WorkspaceID) throws {
        guard contains(paneID) else { throw WorkspaceError.unknownPane }
        guard case .split = root else { throw WorkspaceError.lastPane }

        var nextFocus: WorkspaceID?
        guard let promoted = Self.removing(root, target: paneID, nextFocus: &nextFocus) else {
            throw WorkspaceError.unknownPane
        }
        root = promoted
        if focus == paneID {
            zoomed = false
            focus = nextFocus ?? Self.firstPane(promoted).id
        }
        if case .pane = root {
            zoomed = false
        }
    }

    /// Sets a split ratio. Non-finite values are rejected; finite values are
    /// clamped, matching the daemon's reducer.
    public mutating func setRatio(_ splitID: WorkspaceID, ratio: Double) throws {
        guard ratio.isFinite else { throw WorkspaceError.invalidRatio }
        let clamped = min(max(ratio, WorkspaceLimits.minRatio), WorkspaceLimits.maxRatio)
        let (node, found) = Self.settingRatio(root, split: splitID, ratio: clamped)
        guard found else { throw WorkspaceError.unknownSplit }
        root = node
    }

    /// Focuses a pane and leaves zoom when focus moves to another pane.
    public mutating func focus(_ paneID: WorkspaceID) throws {
        guard contains(paneID) else { throw WorkspaceError.unknownPane }
        if zoomed && focus != paneID {
            zoomed = false
        }
        focus = paneID
    }

    /// Focuses the edge-sharing neighbor if one exists. Returns whether focus
    /// moved. A zoomed tab exits zoom only when it actually moves.
    @discardableResult
    public mutating func focus(direction: WorkspaceDirection) -> Bool {
        guard let next = neighbor(of: focus, direction: direction) else { return false }
        if zoomed {
            zoomed = false
        }
        focus = next
        return true
    }

    /// Fill the tab with its focused pane. A single pane is already full size.
    public mutating func setZoom(_ value: Bool) {
        guard !isSinglePane else {
            zoomed = false
            return
        }
        zoomed = value
    }

    /// Balance tracks on each axis within the existing topology.
    public mutating func equalize() {
        guard !isSinglePane else { return }
        root = Self.equalizing(root).node
    }

    /// Exchange the positions of two panes. Focus stays on the same pane ID.
    public mutating func swapPanes(_ first: WorkspaceID, _ second: WorkspaceID) throws {
        guard contains(first), contains(second) else { throw WorkspaceError.unknownPane }
        guard first != second, let a = pane(first), let b = pane(second) else { return }
        root = Self.replaced(root, ids: [first: b, second: a])
    }

    /// Move a pane beside another at `direction`, keeping focus on it.
    public mutating func movePane(
        _ paneID: WorkspaceID,
        beside targetID: WorkspaceID,
        direction: WorkspaceDirection
    ) throws {
        guard contains(paneID), contains(targetID) else { throw WorkspaceError.unknownPane }
        guard paneID != targetID, case .split = root else { return }
        guard let moved = pane(paneID) else { throw WorkspaceError.unknownPane }
        var next: WorkspaceID?
        guard let rest = Self.removing(root, target: paneID, nextFocus: &next),
              let depth = Self.depth(rest, target: targetID, level: 0),
              depth + 1 <= WorkspaceLimits.maxSplitDepth
        else { throw WorkspaceError.unknownPane }
        let (replaced, found) = Self.splitting(
            rest, target: targetID, added: moved, splitID: .random(),
            axis: direction.axis, newFirst: direction.newIsFirst
        )
        guard found else { throw WorkspaceError.unknownPane }
        root = replaced; focus = paneID; zoomed = false
    }

    private static func replaced(
        _ node: WorkspaceNode,
        ids: [WorkspaceID: WorkspacePane]
    ) -> WorkspaceNode {
        switch node {
        case .pane(let pane): return .pane(ids[pane.id] ?? pane)
        case .split(var split):
            split.first = replaced(split.first, ids: ids)
            split.second = replaced(split.second, ids: ids)
            return .split(split)
        }
    }

    /// Finds an edge-sharing neighbor in the unzoomed layout. The largest
    /// shared edge wins, then the closest center; ties follow tree order.
    public func neighbor(of pane: WorkspaceID, direction: WorkspaceDirection) -> WorkspaceID? {
        WorkspaceGeometry.neighbor(root: root, from: pane, direction: direction)
    }

    // MARK: - Tree helpers

    private static func collectPanes(_ node: WorkspaceNode, into result: inout [WorkspaceID]) {
        switch node {
        case .pane(let pane):
            result.append(pane.id)
        case .split(let split):
            collectPanes(split.first, into: &result)
            collectPanes(split.second, into: &result)
        }
    }

    private static func contains(_ node: WorkspaceNode, pane id: WorkspaceID) -> Bool {
        switch node {
        case .pane(let pane):
            pane.id == id
        case .split(let split):
            split.id == id || contains(split.first, pane: id) || contains(split.second, pane: id)
        }
    }

    private static func findNode(_ node: WorkspaceNode, id: WorkspaceID) -> WorkspaceNode? {
        if node.id == id { return node }
        guard case .split(let split) = node else { return nil }
        return findNode(split.first, id: id) ?? findNode(split.second, id: id)
    }

    private static func findPane(_ node: WorkspaceNode, id: WorkspaceID) -> WorkspacePane? {
        switch node {
        case .pane(let pane):
            pane.id == id ? pane : nil
        case .split(let split):
            findPane(split.first, id: id) ?? findPane(split.second, id: id)
        }
    }

    private static func parentSplit(_ node: WorkspaceNode, of id: WorkspaceID) -> WorkspaceSplit? {
        guard case .split(let split) = node else { return nil }
        if split.first.id == id || split.second.id == id { return split }
        return parentSplit(split.first, of: id) ?? parentSplit(split.second, of: id)
    }

    private static func depth(_ node: WorkspaceNode, target: WorkspaceID, level: Int) -> Int? {
        if node.id == target { return level }
        guard case .split(let split) = node else { return nil }
        return depth(split.first, target: target, level: level + 1)
            ?? depth(split.second, target: target, level: level + 1)
    }

    private static func firstPane(_ node: WorkspaceNode) -> WorkspaceNode {
        guard case .split(let split) = node else { return node }
        return firstPane(split.first)
    }

    private static func lastPane(_ node: WorkspaceNode) -> WorkspaceNode {
        guard case .split(let split) = node else { return node }
        return lastPane(split.second)
    }

    private static func splitting(
        _ node: WorkspaceNode,
        target: WorkspaceID,
        added: WorkspacePane,
        splitID: WorkspaceID,
        axis: WorkspaceAxis,
        newFirst: Bool
    ) -> (WorkspaceNode, Bool) {
        switch node {
        case .pane(let pane) where pane.id == target:
            let old = WorkspaceNode.pane(pane)
            let new = WorkspaceNode.pane(added)
            let split = WorkspaceSplit(
                id: splitID,
                axis: axis,
                ratio: 0.5,
                first: newFirst ? new : old,
                second: newFirst ? old : new
            )
            return (.split(split), true)
        case .pane:
            return (node, false)
        case .split(var split):
            let (first, foundFirst) = splitting(
                split.first,
                target: target,
                added: added,
                splitID: splitID,
                axis: axis,
                newFirst: newFirst
            )
            if foundFirst {
                split.first = first
                return (.split(split), true)
            }
            let (second, foundSecond) = splitting(
                split.second,
                target: target,
                added: added,
                splitID: splitID,
                axis: axis,
                newFirst: newFirst
            )
            if foundSecond {
                split.second = second
                return (.split(split), true)
            }
            return (node, false)
        }
    }

    private static func removing(
        _ node: WorkspaceNode,
        target: WorkspaceID,
        nextFocus: inout WorkspaceID?
    ) -> WorkspaceNode? {
        guard case .split(var split) = node else { return nil }

        if split.first.id == target {
            nextFocus = firstPane(split.second).id
            return split.second
        }
        if split.second.id == target {
            nextFocus = lastPane(split.first).id
            return split.first
        }
        if let first = removing(split.first, target: target, nextFocus: &nextFocus) {
            split.first = first
            return .split(split)
        }
        if let second = removing(split.second, target: target, nextFocus: &nextFocus) {
            split.second = second
            return .split(split)
        }
        return nil
    }

    private static func settingRatio(
        _ node: WorkspaceNode,
        split id: WorkspaceID,
        ratio: Double
    ) -> (WorkspaceNode, Bool) {
        guard case .split(var split) = node else { return (node, false) }
        if split.id == id {
            split.ratio = ratio
            return (.split(split), true)
        }
        let (first, foundFirst) = settingRatio(split.first, split: id, ratio: ratio)
        if foundFirst {
            split.first = first
            return (.split(split), true)
        }
        let (second, foundSecond) = settingRatio(split.second, split: id, ratio: ratio)
        if foundSecond {
            split.second = second
            return (.split(split), true)
        }
        return (node, false)
    }

    private struct Tracks {
        var columns: Int
        var rows: Int
    }

    private static func equalizing(_ node: WorkspaceNode) -> (node: WorkspaceNode, tracks: Tracks) {
        guard case .split(var split) = node else {
            return (node, Tracks(columns: 1, rows: 1))
        }

        let first = equalizing(split.first)
        let second = equalizing(split.second)
        split.first = first.node
        split.second = second.node

        let tracks: Tracks
        switch split.axis {
        case .horizontal:
            tracks = Tracks(
                columns: first.tracks.columns + second.tracks.columns,
                rows: max(first.tracks.rows, second.tracks.rows)
            )
        case .vertical:
            tracks = Tracks(
                columns: max(first.tracks.columns, second.tracks.columns),
                rows: first.tracks.rows + second.tracks.rows
            )
        }

        let share = split.axis == .horizontal ? first.tracks.columns : first.tracks.rows
        let total = split.axis == .horizontal ? tracks.columns : tracks.rows
        let ratio = Double(share) / Double(total)
        split.ratio = min(max(ratio, WorkspaceLimits.minRatio), WorkspaceLimits.maxRatio)
        return (.split(split), tracks)
    }
}
