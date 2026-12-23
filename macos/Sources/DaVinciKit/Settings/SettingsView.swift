import AppKit
import Combine
import SwiftUI

/// The settings window content: a fixed sidebar with the native search field
/// and the live Server status row, and a detail area whose title and
/// Back/Forward group share the window's unified toolbar.
/// `SettingsWindowController` owns the window, so the sidebar takes the system
/// material. All validation and merging lives in `SettingsModel` and
/// `ConfigWriter`.
public struct SettingsView: View {
    @ObservedObject private var model: SettingsModel
    @AppStorage(SettingsSelection.lastPaneKey) private var lastPane = SettingsPane.general.rawValue
    @State private var selection: SettingsPane?
    @State private var query: String
    @State private var history: SettingsNavigationHistory
    @State private var subpage: SettingsSubpage?
    @State private var subpages: [String: SettingsSubpage] = [:]
    @State private var navigatingTo: SettingsLocation?
    @State private var accessibilityRevision = 0
    @State private var iconStyle = SettingsIconStyle.colour
    @StateObject private var daemon = DaemonStatusModel()
    @Environment(\.colorScheme) private var colorScheme

    private let refresh = Timer.publish(
        every: DaemonStatusModel.refreshInterval,
        on: .main,
        in: .common
    ).autoconnect()

    private init(model: SettingsModel, section: SettingsPane, search: String) {
        self.model = model
        _selection = State(initialValue: section)
        _query = State(initialValue: search)
        _history = State(initialValue: SettingsNavigationHistory(current: section))
    }

    public init(model: SettingsModel) {
        self.init(model: model, section: SettingsSelection.restoredPane(), search: "")
    }

    /// Opens on the section with this raw name, for visual checks.
    public init(model: SettingsModel, section: String) {
        self.init(
            model: model,
            section: SettingsPane(rawValue: section) ?? .general,
            search: ""
        )
    }

    /// Opens on the section with a search already typed, for visual checks.
    public init(model: SettingsModel, section: String, search: String) {
        self.init(
            model: model,
            section: SettingsPane(rawValue: section) ?? .general,
            search: search
        )
    }

    /// Every section's raw name, in sidebar order. The status row is first.
    public static var sectionNames: [String] {
        [SettingsPane.statusPane.rawValue] + SettingsPane.groups.flatMap { $0.map(\.rawValue) }
    }

    /// The sidebar groups below the status row, for checks.
    public static var sectionGroups: [[String]] {
        SettingsPane.groups.map { $0.map(\.rawValue) }
    }

    /// The status row's raw section name, for checks.
    public static var statusSection: String { SettingsPane.statusPane.rawValue }

    /// The symbol a section's sidebar row uses, for checks that it resolves.
    public static func symbol(for section: String) -> String? {
        SettingsPane(rawValue: section)?.symbol
    }

    /// The category tint of a section's sidebar tile, for checks.
    public static func tileColor(for section: String) -> NSColor? {
        SettingsPane(rawValue: section)?.tileColor
    }

    /// The window title a section shows, for captures and checks.
    public static func title(for section: String) -> String? {
        SettingsPane(rawValue: section)?.title
    }

    /// The settings a section presents, for checks that each control lives
    /// in one place.
    public static func controls(in section: String) -> Set<String> {
        guard let pane = SettingsPane(rawValue: section) else { return [] }
        return Set(pane.controls.map(\.rawValue))
    }

    /// Whether the sidebar search keeps a section while this query is typed.
    public static func matches(_ query: String, section: String) -> Bool {
        guard let pane = SettingsPane(rawValue: section) else { return false }
        return pane.matches(query)
    }

    /// The groups the sidebar keeps for a query, for checks.
    static func visibleSections(
        matching query: String,
        model: SettingsModel
    ) -> [[SettingsPane]] {
        SettingsPane.groups
            .map { $0.filter { matches($0, query, model: model) } }
            .filter { !$0.isEmpty }
    }

    private static func matches(
        _ pane: SettingsPane,
        _ query: String,
        model: SettingsModel
    ) -> Bool {
        if pane == .shortcuts, ShortcutFilter.matches(query, model: model) { return true }
        return pane.matches(query)
    }

    private var pane: SettingsPane { selection ?? .general }

    private var visibleGroups: [[SettingsPane]] {
        Self.visibleSections(matching: query, model: model)
    }

    private var showsStatus: Bool {
        SettingsPane.statusPane.matches(query)
    }

    private var surface: SettingsSurface {
        SettingsSurface(
            dark: colorScheme == .dark,
            tinted: model.tintWithTheme,
            revision: accessibilityRevision
        )
    }

    private var title: String {
        subpage?.title ?? pane.title
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            SettingsSidebar(
                selection: $selection,
                groups: visibleGroups,
                showsStatus: showsStatus,
                daemon: daemon,
                search: $query,
                onSubmit: submitSearch
            )
            .frame(width: DesignTokens.Size.settingsSidebar)
            .navigationSplitViewColumnWidth(
                min: DesignTokens.Size.settingsSidebar,
                ideal: DesignTokens.Size.settingsSidebar,
                max: DesignTokens.Size.settingsSidebar
            )
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .environment(\.settingsPush, pushAction)
                .navigationTitle(title)
        }
        .environment(\.settingsSurface, surface)
        .environment(\.settingsIconStyle, iconStyle)
        .background(surface.content)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .tint(Color(nsColor: DesignTokens.Settings.controlTint))
        .buttonBorderShape(.capsule)
        .toolbar {
            ToolbarItem(placement: .navigation) { navigationGroup }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(
            minWidth: DesignTokens.Size.settingsWindowMinimum.width,
            minHeight: DesignTokens.Size.settingsWindowMinimum.height
        )
        .onChange(of: selection) { _, new in
            guard let new else { return }
            lastPane = new.rawValue
            // Back and Forward move the history before they change the
            // selection, so a navigation restores its own location.
            if let target = navigatingTo {
                navigatingTo = nil
                if history.currentLocation.pane != target.pane {
                    history.visit(SettingsLocation(pane: target.pane))
                }
                subpage = target.subpageID.flatMap { subpages[$0] }
                return
            }
            if history.currentLocation.pane != new {
                history.visit(SettingsLocation(pane: new))
            }
            subpage = nil
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        )) { _ in
            accessibilityRevision += 1
        }
        .task { daemon.refresh() }
        .onReceive(refresh) { _ in
            daemon.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            daemon.refresh()
            refreshIconStyle()
        }
        .onChange(of: colorScheme) { _, _ in
            refreshIconStyle()
        }
        .onReceive(DistributedNotificationCenter.default.publisher(
            for: Notification.Name("AppleInterfaceThemeChangedNotification")
        )) { _ in
            refreshIconStyle()
        }
        .onAppear { refreshIconStyle() }
    }

    /// The icon style is a global system default, so it is re-read when the
    /// window becomes active, its effective appearance changes or the system
    /// posts a theme change. It never writes the user's defaults.
    private func refreshIconStyle() {
        iconStyle = SettingsIconStyle.current(windowIsDark: colorScheme == .dark)
    }

    /// Back and Forward in one navigation ControlGroup. The system draws the
    /// pair in a single glass capsule on macOS 26 and later.
    private var navigationGroup: some View {
        ControlGroup {
            Button(action: goBack) {
                Label("Back", systemImage: "chevron.backward")
            }
            .disabled(!history.canGoBack)
            .keyboardShortcut("[", modifiers: .command)
            .help("Back")
            Button(action: goForward) {
                Label("Forward", systemImage: "chevron.forward")
            }
            .disabled(!history.canGoForward)
            .keyboardShortcut("]", modifiers: .command)
            .help("Forward")
        }
        .controlGroupStyle(.navigation)
        .fixedSize()
    }

    private var detail: some View {
        Group {
            if let subpage {
                subpage.content
            } else {
                paneContent
            }
        }
        .id(subpage?.id ?? pane.rawValue)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(surface.content)
        .modifier(SettingsScrollEdgeEffect())
    }

    private var paneContent: some View {
        Group {
            switch pane {
            case .server: ServerPane(daemon: daemon)
            case .general: GeneralPane(model: model, query: query)
            case .machines: MachinesPane(model: model, query: query)
            case .interface: InterfacePane(model: model, query: query)
            case .terminal: TerminalPane(model: model, query: query)
            case .shortcuts: ShortcutsPane(model: model, query: query)
            case .notifications: NotificationsPane(model: model, query: query)
            case .agents: AgentsPane(model: model)
            case .developer: DeveloperPane(model: model)
            }
        }
    }

    private var pushAction: SettingsPushAction {
        SettingsPushAction { subpage in
            subpages[subpage.id] = subpage
            history.visit(
                SettingsLocation(
                    pane: history.currentLocation.pane,
                    subpageID: subpage.id,
                    subpageTitle: subpage.title
                )
            )
            self.subpage = subpage
        }
    }

    private func goBack() {
        guard let target = history.goBackLocation() else { return }
        navigate(to: target)
    }

    private func goForward() {
        guard let target = history.goForwardLocation() else { return }
        navigate(to: target)
    }

    private func navigate(to location: SettingsLocation) {
        if selection == location.pane {
            subpage = location.subpageID.flatMap { subpages[$0] }
        } else {
            navigatingTo = location
            selection = location.pane
        }
    }

    private func submitSearch() {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if showsStatus {
            selection = SettingsPane.statusPane
        } else if let first = visibleGroups.first?.first {
            selection = first
        }
    }
}

/// macOS 26 draws the system's soft scroll edge effect where content passes
/// under the unified toolbar. macOS 14 and 15 keep the measured toolbar-free
/// frame, where the toolbar owns its own background once content scrolls.
private struct SettingsScrollEdgeEffect: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// One place in the Settings window: a pane, or a sub-page pushed from it./// The id identifies the sub-page in the history; the title restores the
/// toolbar title when Back returns to it.
struct SettingsLocation: Equatable {
    var pane: SettingsPane
    var subpageID: String?
    var subpageTitle: String?
}

/// The Back and Forward stack for the Settings panes and their sub-pages. A
/// visit appends the current location; Back and Forward move between the
/// stacks without appending, because the current location is already the
/// destination.
struct SettingsNavigationHistory: Equatable {
    private(set) var currentLocation: SettingsLocation
    private(set) var back: [SettingsLocation] = []
    private(set) var forward: [SettingsLocation] = []

    var current: SettingsPane { currentLocation.pane }
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    init(current: SettingsPane) {
        currentLocation = SettingsLocation(pane: current)
    }

    init(current location: SettingsLocation) {
        currentLocation = location
    }

    mutating func visit(_ pane: SettingsPane) {
        visit(SettingsLocation(pane: pane))
    }

    mutating func visit(_ location: SettingsLocation) {
        guard location != currentLocation else { return }
        back.append(currentLocation)
        forward.removeAll()
        currentLocation = location
    }

    @discardableResult mutating func goBack() -> SettingsPane? {
        goBackLocation()?.pane
    }

    @discardableResult mutating func goForward() -> SettingsPane? {
        goForwardLocation()?.pane
    }

    @discardableResult mutating func goBackLocation() -> SettingsLocation? {
        guard let target = back.popLast() else { return nil }
        forward.append(currentLocation)
        currentLocation = target
        return target
    }

    @discardableResult mutating func goForwardLocation() -> SettingsLocation? {
        guard let target = forward.popLast() else { return nil }
        back.append(currentLocation)
        currentLocation = target
        return target
    }
}

/// The last pane the Settings window showed, restored on the next open.
public enum SettingsSelection {
    /// The `UserDefaults` key shared with `@AppStorage` in `SettingsView`.
    public static let lastPaneKey = "settings.lastPane"

    /// The pane to show when Settings opens, or General when nothing valid is
    /// stored.
    static func restoredPane(from defaults: UserDefaults = .standard) -> SettingsPane {
        guard let raw = defaults.string(forKey: lastPaneKey) else { return .general }
        // Themes was removed; a stored Themes pane opens Interface, which now
        // owns appearance and theme import.
        if raw == "themes" { return .interface }
        guard let pane = SettingsPane(rawValue: raw) else { return .general }
        return pane
    }

    /// The raw name of the pane to show, for checks.
    public static func restoredPaneName(from defaults: UserDefaults = .standard) -> String {
        restoredPane(from: defaults).rawValue
    }
}
