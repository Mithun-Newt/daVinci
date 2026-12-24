import Combine
import Foundation
import TerminalView

/// Runs a settings save off the main actor. The file is small, but a slow or
/// full disk must never stall a keystroke or a redraw.
public final class ConfigWriteService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "davinci.config.write")

    public init() {}

    public func write(
        _ edits: [ConfigEdit],
        to url: URL,
        completion: @escaping @Sendable (Result<Void, ConfigWriteError>) -> Void
    ) {
        queue.async {
            let result = ConfigWriter.write(edits, to: url)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }
}

/// The settings window's editable copy of `config.toml`. A save sends only the
/// keys the user changed; `ConfigWriter` merges them into the current file so
/// a hand edit made in another editor is not replaced by stale values.
@MainActor
public final class SettingsModel: ObservableObject {
    @Published public var fontFamily: String
    @Published public var fontSize: Double
    @Published public var fontWeight: TerminalFontWeight
    @Published public var fontStyle: String
    @Published public var fontLineHeight: Double
    @Published public var fontThickness: Double
    @Published public var themeLight: String
    @Published public var themeDark: String
    @Published public var appearance: AppearanceMode
    @Published public var restoreWindowFrames: Bool
    @Published public var historySave: Bool
    @Published public var showWindowOnLaunch: Bool
    @Published public var copyOnSelect: Bool
    @Published public var paneDimInactive: Bool
    @Published public var paneDimAmount: Double
    @Published public var paneMaterial: PaneMaterial
    @Published public var paneHeaderControls: PaneHeaderControls
    @Published public var paneSpacing: PaneSpacing
    @Published public var tintWithTheme: Bool
    @Published public var cursorColor: CursorColorMode
    @Published public var cursorStyle: TerminalCursorStyle
    @Published public var cursorBlinkSpeed: TerminalCursorBlinkSpeed
    @Published public var cursorForceStyle: Bool
    @Published public var minimumContrast: Bool
    @Published public var displayP3: Bool
    @Published public var hideMouseWhileTyping: Bool
    @Published public var sshAgent: SSHAgentChoice
    @Published public var sshAgentSocket: String
    @Published public var developerMode: Bool
    @Published public var agentsAutoSetup: Bool
    @Published public var notifications: NotificationPreferences
    @Published public var shortcutText: [ShortcutAction: String]

    @Published public private(set) var saveError: String?
    @Published public private(set) var externalError: String?
    @Published public private(set) var isSaving = false

    public private(set) var config: AppConfig

    /// The global keys and the user's custom shortcuts. The standard actions
    /// stay in `config.shortcuts`; this file holds only what `config.toml`
    /// cannot express.
    public let shortcutPreferences: ShortcutPreferencesStore?

    /// The old boolean spelling; the form edits the speed.
    public var cursorBlink: Bool {
        get { cursorBlinkSpeed != .off }
        set { cursorBlinkSpeed = newValue ? .normal : .off }
    }

    public var fileURL: URL { url }

    private let url: URL
    private let service: ConfigWriteService
    private var lastSaved: AppConfig
    private var shortcutObserver: AnyCancellable?

    public init(
        url: URL,
        config: AppConfig,
        service: ConfigWriteService = ConfigWriteService(),
        shortcutPreferences: ShortcutPreferencesStore? = nil
    ) {
        self.url = url
        self.config = config
        self.lastSaved = config
        self.service = service
        self.shortcutPreferences = shortcutPreferences
        self.fontFamily = config.terminalFontFamily
        self.fontSize = config.terminalFontSize
        self.fontWeight = config.terminalFontWeight
        self.fontStyle = config.terminalFontStyle
        self.fontLineHeight = config.terminalFontLineHeight
        self.fontThickness = config.terminalFontThickness
        self.themeLight = config.themeLight
        self.themeDark = config.themeDark
        self.appearance = config.appearance
        self.restoreWindowFrames = config.restoreWindowFrames
        self.historySave = config.historySave
        self.showWindowOnLaunch = config.showWindowOnLaunch
        self.copyOnSelect = config.copyOnSelect
        self.paneDimInactive = config.paneDimInactive
        self.paneDimAmount = config.paneDimAmount
        self.paneMaterial = config.paneMaterial
        self.paneHeaderControls = config.paneHeaderControls
        self.paneSpacing = config.paneSpacing
        self.tintWithTheme = config.tintWithTheme
        self.cursorColor = config.cursorColor
        self.cursorStyle = config.cursorStyle
        self.cursorBlinkSpeed = config.cursorBlinkSpeed
        self.cursorForceStyle = config.cursorForceStyle
        self.minimumContrast = config.minimumTextContrast
        self.displayP3 = config.displayP3
        self.hideMouseWhileTyping = config.hideMouseWhileTyping
        self.sshAgent = config.sshAgent
        self.sshAgentSocket = config.sshAgentSocket
        self.developerMode = config.developerMode
        self.agentsAutoSetup = config.agentAutoSetup
        self.notifications = config.notifications
        self.shortcutText = Self.texts(for: config.shortcuts)
        shortcutObserver = shortcutPreferences?.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    /// Fold in a configuration that came from the file watcher. A field the
    /// user has already changed stays as typed; every untouched field follows
    /// the external edit.
    public func applyExternal(_ next: AppConfig) {
        let previous = lastSaved
        if fontFamily == previous.terminalFontFamily { fontFamily = next.terminalFontFamily }
        if fontSize == previous.terminalFontSize { fontSize = next.terminalFontSize }
        if fontWeight == previous.terminalFontWeight { fontWeight = next.terminalFontWeight }
        if fontStyle == previous.terminalFontStyle { fontStyle = next.terminalFontStyle }
        if fontLineHeight == previous.terminalFontLineHeight {
            fontLineHeight = next.terminalFontLineHeight
        }
        if fontThickness == previous.terminalFontThickness {
            fontThickness = next.terminalFontThickness
        }
        if themeLight == previous.themeLight { themeLight = next.themeLight }
        if themeDark == previous.themeDark { themeDark = next.themeDark }
        if appearance == previous.appearance { appearance = next.appearance }
        if restoreWindowFrames == previous.restoreWindowFrames {
            restoreWindowFrames = next.restoreWindowFrames
        }
        if historySave == previous.historySave { historySave = next.historySave }
        if cursorColor == previous.cursorColor { cursorColor = next.cursorColor }
        if cursorStyle == previous.cursorStyle { cursorStyle = next.cursorStyle }
        if paneMaterial == previous.paneMaterial { paneMaterial = next.paneMaterial }
        if paneHeaderControls == previous.paneHeaderControls {
            paneHeaderControls = next.paneHeaderControls
        }
        if paneSpacing == previous.paneSpacing { paneSpacing = next.paneSpacing }
        if paneDimAmount == previous.paneDimAmount { paneDimAmount = next.paneDimAmount }
        for flag in BoolSetting.allCases
        where flag != .cursorBlink && self[keyPath: flag.model] == previous[keyPath: flag.config] {
            self[keyPath: flag.model] = next[keyPath: flag.config]
        }
        if cursorBlinkSpeed == previous.cursorBlinkSpeed {
            cursorBlinkSpeed = next.cursorBlinkSpeed
        }
        if sshAgent == previous.sshAgent { sshAgent = next.sshAgent }
        if sshAgentSocket == previous.sshAgentSocket { sshAgentSocket = next.sshAgentSocket }
        if notifications == previous.notifications {
            notifications = next.notifications
        }

        let oldTexts = Self.texts(for: previous.shortcuts)
        let newTexts = Self.texts(for: next.shortcuts)
        for action in ShortcutAction.allCases
        where shortcutText[action] == oldTexts[action] {
            shortcutText[action] = newTexts[action]
        }

        lastSaved = next
        config = next
    }

    public func applyExternalError(_ error: ConfigError?) {
        externalError = error?.description
    }

    /// Reads the file again for the Developer pane's Reload button. The read
    /// happens off the main actor, and a parse failure is reported in the pane
    /// without replacing the values already shown.
    public func reloadFromDisk() {
        let url = self.url
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                ConfigFile.load(at: url, createIfMissing: false)
            }.value
            guard let self else { return }
            switch result {
            case let .success(config):
                self.applyExternal(config)
                self.applyExternalError(nil)
            case let .failure(error):
                self.applyExternalError(error)
            }
        }
    }

    public func commitFontFamily() {
        let family = fontFamily
        guard family.utf8.count <= ConfigLoader.maxFontFamilyBytes,
              !family.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else {
            saveError =
                "terminal.font.family must be at most "
                + "\(ConfigLoader.maxFontFamilyBytes) bytes with no control characters"
            fontFamily = lastSaved.terminalFontFamily
            return
        }
        guard family != lastSaved.terminalFontFamily else { return }
        var updated = lastSaved
        updated.terminalFontFamily = family
        save([.string("terminal.font.family", family)], updated: updated)
    }

    public func commitFontSize() {
        let size = fontSize
        guard size.isFinite, (8.0...72.0).contains(size) else {
            saveError = "terminal.font.size must be a number from 8 through 72"
            fontSize = lastSaved.terminalFontSize
            return
        }
        guard size != lastSaved.terminalFontSize else { return }
        var updated = lastSaved
        updated.terminalFontSize = size
        save([.number("terminal.font.size", size)], updated: updated)
    }

    public func commitFontWeight() {
        let weight = fontWeight
        guard weight != lastSaved.terminalFontWeight else { return }
        var updated = lastSaved
        updated.terminalFontWeight = weight
        // A number names a weight; the empty string keeps the face's own.
        let edit = weight.value.map { ConfigEdit(key: "terminal.font.weight", value: String($0)) }
            ?? .string("terminal.font.weight", "")
        save([edit], updated: updated)
    }

    public func commitFontStyle() {
        let style = fontStyle
        guard style.utf8.count <= ConfigLoader.maxFontFamilyBytes,
              !style.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else {
            saveError =
                "terminal.font.style must be at most "
                + "\(ConfigLoader.maxFontFamilyBytes) bytes with no control characters"
            fontStyle = lastSaved.terminalFontStyle
            return
        }
        guard style != lastSaved.terminalFontStyle else { return }
        var updated = lastSaved
        updated.terminalFontStyle = style
        save([.string("terminal.font.style", style)], updated: updated)
    }

    public func commitFontLineHeight() {
        let percent = fontLineHeight
        guard percent.isFinite,
              (Double(TerminalLineHeight.minimumPercent)...Double(TerminalLineHeight.maximumPercent)).contains(percent)
        else {
            saveError = "terminal.font.lineHeight must be a number from -20 through 100"
            fontLineHeight = lastSaved.terminalFontLineHeight
            return
        }
        guard percent != lastSaved.terminalFontLineHeight else { return }
        var updated = lastSaved
        updated.terminalFontLineHeight = percent
        save([.number("terminal.font.lineHeight", percent)], updated: updated)
    }

    /// Saves `terminal.font.thickness`. Values outside 60–140 clamp to the
    /// nearest bound, matching the config loader.
    public func commitFontThickness() {
        let percent = fontThickness
        guard percent.isFinite else {
            saveError = "terminal.font.thickness must be a number from 60 through 140"
            fontThickness = lastSaved.terminalFontThickness
            return
        }
        let clamped = min(
            max(percent, Double(TerminalFontThickness.minimumPercent)),
            Double(TerminalFontThickness.maximumPercent)
        )
        if clamped != percent { fontThickness = clamped }
        guard clamped != lastSaved.terminalFontThickness else { return }
        var updated = lastSaved
        updated.terminalFontThickness = clamped
        save([.number("terminal.font.thickness", clamped)], updated: updated)
    }

    /// Restores the shipped default thickness and writes it.
    public func resetFontThickness() {
        fontThickness = Double(TerminalFontThickness.defaultPercent)
        commitFontThickness()
    }

    public func commitThemeLight() {
        let name = themeLight
        guard validateThemeName(name, key: "theme.light") else { return }
        guard name != lastSaved.themeLight else { return }
        var updated = lastSaved
        updated.themeLight = name
        save([.string("theme.light", name)], updated: updated)
    }

    public func commitThemeDark() {
        let name = themeDark
        guard validateThemeName(name, key: "theme.dark") else { return }
        guard name != lastSaved.themeDark else { return }
        var updated = lastSaved
        updated.themeDark = name
        save([.string("theme.dark", name)], updated: updated)
    }

    private func validateThemeName(_ name: String, key: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 128,
              !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else {
            saveError = "\(key) must be a theme name of at most 128 bytes"
            themeLight = lastSaved.themeLight
            themeDark = lastSaved.themeDark
            return false
        }
        return true
    }

    public func commitAppearance() {
        let mode = appearance
        guard mode != lastSaved.appearance else { return }
        var updated = lastSaved
        updated.appearance = mode
        save([.string("appearance", mode.rawValue)], updated: updated)
    }

    public func commitRestoreWindowFrames() {
        let enabled = restoreWindowFrames
        guard enabled != lastSaved.restoreWindowFrames else { return }
        var updated = lastSaved
        updated.restoreWindowFrames = enabled
        save([.boolean("window.restoreFrames", enabled)], updated: updated)
    }

    public func commitHistorySave() {
        let enabled = historySave
        guard enabled != lastSaved.historySave else { return }
        var updated = lastSaved
        updated.historySave = enabled
        save([.boolean("history.save", enabled)], updated: updated)
    }

    public func commitPaneMaterial() {
        let material = paneMaterial
        guard material != lastSaved.paneMaterial else { return }
        var updated = lastSaved
        updated.paneMaterial = material
        save([.string("pane.material", material.rawValue)], updated: updated)
    }

    public func commitPaneHeaderControls() {
        let mode = paneHeaderControls
        guard mode != lastSaved.paneHeaderControls else { return }
        var updated = lastSaved
        updated.paneHeaderControls = mode
        save([.string("pane.headerControls", mode.rawValue)], updated: updated)
    }

    public func commitPaneSpacing() {
        let spacing = paneSpacing
        guard spacing != lastSaved.paneSpacing else { return }
        var updated = lastSaved
        updated.paneSpacing = spacing
        save([.string("pane.spacing", spacing.rawValue)], updated: updated)
    }

    public func commitPaneDimAmount() {
        let amount = min(
            max(paneDimAmount, AppConfig.paneDimAmountRange.lowerBound),
            AppConfig.paneDimAmountRange.upperBound
        )
        guard amount != lastSaved.paneDimAmount else { return }
        paneDimAmount = amount
        var updated = lastSaved
        updated.paneDimAmount = amount
        save([.number("pane.dimAmount", amount)], updated: updated)
    }

    public func commitCursorColor() {
        let mode = cursorColor
        guard mode != lastSaved.cursorColor else { return }
        var updated = lastSaved
        updated.cursorColor = mode
        save([.string("terminal.cursor.color", mode.rawValue)], updated: updated)
    }

    public func commitCursorStyle() {
        let style = cursorStyle
        guard style != lastSaved.cursorStyle else { return }
        var updated = lastSaved
        updated.cursorStyle = style
        save([.string("terminal.cursor.style", style.rawValue)], updated: updated)
    }

    public func commitCursorBlinkSpeed() {
        let speed = cursorBlinkSpeed
        guard speed != lastSaved.cursorBlinkSpeed else { return }
        var updated = lastSaved
        updated.cursorBlinkSpeed = speed
        save([.string("terminal.cursor.blink", speed.rawValue)], updated: updated)
    }

    /// Saves the SSH agent choice and, when it is custom, its socket. The
    /// environment changes at once so the next ssh process uses it.
    public func commitSSHAgent() {
        let choice = sshAgent
        let socket = sshAgentSocket.trimmingCharacters(in: .whitespaces)
        if choice == .custom, !SSHAgentEnvironment.isValidSocketPath(socket) {
            saveError = "ssh.agentSocket must be an absolute socket path"
            sshAgent = lastSaved.sshAgent
            sshAgentSocket = lastSaved.sshAgentSocket
            return
        }
        guard choice != lastSaved.sshAgent || socket != lastSaved.sshAgentSocket else {
            SSHAgentEnvironment.apply(choice, socket: socket)
            return
        }
        var updated = lastSaved
        updated.sshAgent = choice
        updated.sshAgentSocket = socket
        var edits = [ConfigEdit.string("ssh.agent", choice.rawValue)]
        if !socket.isEmpty {
            edits.append(.string("ssh.agentSocket", socket))
        }
        SSHAgentEnvironment.apply(choice, socket: socket)
        save(edits, updated: updated)
    }

    /// Saves one of the plain on/off settings that need no validation.
    public func commit(_ flag: BoolSetting) {
        let value = self[keyPath: flag.model]
        guard value != lastSaved[keyPath: flag.config] else { return }
        var updated = lastSaved
        updated[keyPath: flag.config] = value
        save([.boolean(flag.key, value)], updated: updated)
    }

    /// Saves the whole Notifications value at once, writing only the keys that
    /// differ from the file's last good state.
    public func commitNotifications() {
        let next = notifications
        let previous = lastSaved.notifications
        guard next != previous else { return }
        var edits: [ConfigEdit] = []
        if next.position != previous.position {
            edits.append(.string("notifications.position", next.position.rawValue))
        }
        if next.systemNotifications != previous.systemNotifications {
            edits.append(.boolean("notifications.system", next.systemNotifications))
        }
        if next.dockBadge != previous.dockBadge {
            edits.append(.boolean("notifications.badge", next.dockBadge))
        }
        if next.sounds != previous.sounds {
            edits.append(.boolean("notifications.sound", next.sounds))
        }
        if next.volume != previous.volume {
            edits.append(.number("notifications.volume", Double(next.volume)))
        }
        for state in ActivityState.allCases {
            let new = next.channels(for: state)
            let old = previous.channels(for: state)
            let prefix = "notifications.\(state.rawValue)"
            if new.systemNotification != old.systemNotification {
                edits.append(.boolean("\(prefix).system", new.systemNotification))
            }
            if new.dockBadge != old.dockBadge {
                edits.append(.boolean("\(prefix).badge", new.dockBadge))
            }
            if new.sound != old.sound {
                edits.append(.boolean("\(prefix).sound", new.sound))
            }
            if new.soundName != old.soundName {
                edits.append(.string("\(prefix).soundName", new.soundName))
            }
        }
        guard !edits.isEmpty else { return }
        var updated = lastSaved
        updated.notifications = next
        save(edits, updated: updated)
    }

    public func commitShortcut(_ action: ShortcutAction) {
        let typed = shortcutText[action] ?? "none"
        let binding: ShortcutBinding?
        do {
            binding = try Self.parseShortcut(typed)
        } catch let error as ShortcutBindingError {
            saveError = "shortcut.\(action.rawValue) \(error.description)"
            shortcutText[action] = Self.text(for: lastSaved.shortcuts.binding(for: action))
            return
        } catch {
            saveError = "shortcut.\(action.rawValue) could not be read"
            shortcutText[action] = Self.text(for: lastSaved.shortcuts.binding(for: action))
            return
        }

        let load = lastSaved.shortcuts.applying([
            ShortcutOverride(line: 1, action: action, binding: binding)
        ])
        if let error = load.errors.first {
            saveError = error.reason
            shortcutText[action] = Self.text(for: lastSaved.shortcuts.binding(for: action))
            return
        }
        guard binding != lastSaved.shortcuts.binding(for: action) else { return }

        var updated = lastSaved
        updated.shortcuts = load.registry
        save([.shortcut(action, binding)], updated: updated)
    }

    /// Every binding back to the shipped defaults, as one save.
    public func restoreAllDefaultShortcuts() {
        var edits: [ConfigEdit] = []
        for action in ShortcutAction.allCases
        where lastSaved.shortcuts.binding(for: action) != defaultShortcut(for: action) {
            edits.append(.shortcut(action, defaultShortcut(for: action)))
        }
        guard !edits.isEmpty else { return }
        var updated = lastSaved
        updated.shortcuts = .defaults
        save(edits, updated: updated)
    }

    public var hasCustomShortcuts: Bool {
        lastSaved.shortcuts != .defaults
    }

    /// The binding a recorder records or clears. `nil` gives the chord back to
    /// the program. The file keeps the `cmd+shift+d` form.
    public func setShortcut(_ action: ShortcutAction, to binding: ShortcutBinding?) {
        shortcutText[action] = Self.text(for: binding)
        commitShortcut(action)
    }

    /// The binding the app ships with, for the reset button.
    public func defaultShortcut(for action: ShortcutAction) -> ShortcutBinding? {
        ShortcutRegistry.defaults.binding(for: action)
    }

    public func currentShortcut(for action: ShortcutAction) -> ShortcutBinding? {
        lastSaved.shortcuts.binding(for: action)
    }

    public func restoreDefaultShortcut(_ action: ShortcutAction) {
        setShortcut(action, to: defaultShortcut(for: action))
    }

    /// The owner of a chord, for the inline warning. Standard actions and the
    /// shortcuts file share one namespace, so a recording can never shadow a
    /// command silently.
    public func conflict(
        for binding: ShortcutBinding,
        excluding action: ShortcutAction? = nil,
        ignoringCustom id: UUID? = nil
    ) -> ShortcutConflict? {
        if let other = lastSaved.shortcuts.action(for: binding), other != action {
            return .action(other)
        }
        return shortcutPreferences?.owner(of: binding, ignoring: id)
    }

    /// Record a standard action and, in one save, unbind the action it takes
    /// the chord from. Two separate saves would briefly show the conflict and
    /// could reject the second edit.
    public func replaceShortcut(
        _ action: ShortcutAction,
        with binding: ShortcutBinding?,
        clearing other: ShortcutAction?
    ) {
        var overrides: [ShortcutOverride] = []
        if let other {
            overrides.append(ShortcutOverride(line: 1, action: other, binding: nil))
        }
        overrides.append(ShortcutOverride(line: 1, action: action, binding: binding))
        let load = lastSaved.shortcuts.applying(overrides)
        if let error = load.errors.first {
            saveError = error.reason
            shortcutText = Self.texts(for: lastSaved.shortcuts)
            return
        }
        var edits: [ConfigEdit] = []
        if let other {
            edits.append(.shortcut(other, nil))
        }
        edits.append(.shortcut(action, binding))
        var updated = lastSaved
        updated.shortcuts = load.registry
        shortcutText[action] = Self.text(for: binding)
        if let other {
            shortcutText[other] = "none"
        }
        save(edits, updated: updated)
    }

    /// Give a chord back wherever it lives. The caller records the new chord
    /// after this clears the owner.
    public func clear(_ conflict: ShortcutConflict) {
        switch conflict {
        case .action(let action):
            setShortcut(action, to: nil)
        case .global(let global):
            shortcutPreferences?.setGlobal(global, to: nil)
        case .custom(let id, _):
            if let custom = shortcutPreferences?.preferences.custom.first(where: { $0.id == id }) {
                shortcutPreferences?.remove(custom)
            }
        }
    }

    /// The reason a chord cannot be recorded at all, or nil when it can.
    public func rejection(for binding: ShortcutBinding) -> String? {
        ShortcutReserved.reason(for: binding)
    }

    public func resetShortcut(_ action: ShortcutAction) {
        shortcutText[action] = Self.text(for: lastSaved.shortcuts.binding(for: action))
        saveError = nil
    }

    private func save(_ edits: [ConfigEdit], updated: AppConfig) {
        let previous = lastSaved
        isSaving = true
        saveError = nil
        service.write(edits, to: url) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSaving = false
                switch result {
                case .success:
                    self.lastSaved = updated
                    self.config = updated
                    self.shortcutText = Self.texts(for: updated.shortcuts)
                case .failure(let error):
                    self.saveError = error.description
                    self.lastSaved = previous
                    self.fontFamily = previous.terminalFontFamily
                    self.fontSize = previous.terminalFontSize
                    self.fontWeight = previous.terminalFontWeight
                    self.fontStyle = previous.terminalFontStyle
                    self.fontLineHeight = previous.terminalFontLineHeight
                    self.fontThickness = previous.terminalFontThickness
                    self.themeLight = previous.themeLight
                    self.themeDark = previous.themeDark
                    self.appearance = previous.appearance
                    self.restoreWindowFrames = previous.restoreWindowFrames
                    self.historySave = previous.historySave
                    self.cursorColor = previous.cursorColor
                    self.cursorStyle = previous.cursorStyle
                    self.paneMaterial = previous.paneMaterial
                    self.paneHeaderControls = previous.paneHeaderControls
                    self.paneSpacing = previous.paneSpacing
                    self.paneDimAmount = previous.paneDimAmount
                    for flag in BoolSetting.allCases {
                        self[keyPath: flag.model] = previous[keyPath: flag.config]
                    }
                    self.cursorBlinkSpeed = previous.cursorBlinkSpeed
                    self.sshAgent = previous.sshAgent
                    self.sshAgentSocket = previous.sshAgentSocket
                    SSHAgentEnvironment.apply(
                        previous.sshAgent,
                        socket: previous.sshAgentSocket
                    )
                    self.notifications = previous.notifications
                    self.shortcutText = Self.texts(for: previous.shortcuts)
                }
            }
        }
    }

    private static func parseShortcut(_ text: String) throws -> ShortcutBinding? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased() == "none" || trimmed.isEmpty { return nil }
        if trimmed.hasPrefix("\"") || trimmed.hasSuffix("\"") {
            return try ShortcutFile.binding(from: trimmed)
        }
        return try ShortcutBinding.parse(trimmed)
    }

    private static func texts(for registry: ShortcutRegistry) -> [ShortcutAction: String] {
        Dictionary(
            uniqueKeysWithValues: ShortcutAction.allCases.map {
                ($0, text(for: registry.binding(for: $0)))
            }
        )
    }

    private static func text(for binding: ShortcutBinding?) -> String {
        binding?.description ?? "none"
    }
}

/// The on/off settings that share one save path. Each names its file key,
/// the model field the form edits and the config field it saves to.
public enum BoolSetting: CaseIterable, Sendable {
    case showWindowOnLaunch
    case copyOnSelect
    case paneDimInactive
    case tintWithTheme
    case cursorBlink
    case forceCursorStyle
    case minimumContrast
    case displayP3
    case hideMouseWhileTyping
    case developerMode
    case agentsAutoSetup

    public var key: String {
        switch self {
        case .showWindowOnLaunch: "window.showOnLaunch"
        case .copyOnSelect: "terminal.copyOnSelect"
        case .paneDimInactive: "pane.dimInactive"
        case .tintWithTheme: "window.tintWithTheme"
        case .cursorBlink: "terminal.cursor.blink"
        case .forceCursorStyle: "terminal.cursor.forceStyle"
        case .minimumContrast: "terminal.colors.minimumContrast"
        case .displayP3: "terminal.colors.displayP3"
        case .hideMouseWhileTyping: "terminal.mouse.hideWhileTyping"
        case .developerMode: "developer.mode"
        case .agentsAutoSetup: "agents.autoSetup"
        }
    }

    @MainActor
    var model: ReferenceWritableKeyPath<SettingsModel, Bool> {
        switch self {
        case .showWindowOnLaunch: \.showWindowOnLaunch
        case .copyOnSelect: \.copyOnSelect
        case .paneDimInactive: \.paneDimInactive
        case .tintWithTheme: \.tintWithTheme
        case .cursorBlink: \.cursorBlink
        case .forceCursorStyle: \.cursorForceStyle
        case .minimumContrast: \.minimumContrast
        case .displayP3: \.displayP3
        case .hideMouseWhileTyping: \.hideMouseWhileTyping
        case .developerMode: \.developerMode
        case .agentsAutoSetup: \.agentsAutoSetup
        }
    }

    var config: WritableKeyPath<AppConfig, Bool> {
        switch self {
        case .showWindowOnLaunch: \.showWindowOnLaunch
        case .copyOnSelect: \.copyOnSelect
        case .paneDimInactive: \.paneDimInactive
        case .tintWithTheme: \.tintWithTheme
        case .cursorBlink: \.cursorBlink
        case .forceCursorStyle: \.cursorForceStyle
        case .minimumContrast: \.minimumTextContrast
        case .displayP3: \.displayP3
        case .hideMouseWhileTyping: \.hideMouseWhileTyping
        case .developerMode: \.developerMode
        case .agentsAutoSetup: \.agentAutoSetup
        }
    }
}
