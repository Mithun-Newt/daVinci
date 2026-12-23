import AppKit
import Foundation

/// One app-chrome command. Menu items carry the raw value in
/// `representedObject`, so one action can route every custom item and the
/// validator can decide its enabled and checked state without a responder.
public enum MenuCommand: String, CaseIterable, Sendable {
    case about
    case settings
    case ask
    case agentsSettings
    case checkForUpdates
    case showMainWindow
    case hide
    case hideOthers
    case showAll
    case quit
    case newSession
    case newWindow
    case newTab
    case closeTab
    case closeWindow
    case minimizeWindow
    case zoomWindow
    case toggleFullScreen
    case bringAllToFront
    case minimizeAll
    case nextWindow
    case previousWindow
    case closeSession
    case renameSession
    case nextTab
    case previousTab
    case firstSession
    case lastSession
    case goToDirectory
    case addRemoteHost
    case closePane
    case reopen
    case zoomPane
    case equalizePanes
    case splitRight
    case splitDown
    case splitLeft
    case splitUp
    case focusLeft
    case focusRight
    case focusUp
    case focusDown
    case focusNextPane
    case focusPreviousPane
    case resizeLeft
    case resizeRight
    case resizeUp
    case resizeDown
    case toggleDimInactivePanes
    case toggleGlassPanes
    case togglePaneHeaderControls
    case undo
    case redo
    case copy
    case paste
    case selectAll
    case find
    case increaseFont
    case decreaseFont
    case resetFont
    case scrollToTop
    case scrollToBottom
    case scrollPageUp
    case scrollPageDown
    case settingsGeneral
    case settingsInterface
    case settingsTerminal
    case settingsShortcuts
    case settingsNotifications
    case settingsAsk
    case settingsRemoteHosts
    case settingsDeveloper
    case help
    case keyboardShortcuts
    case diagnostics
    case finder
    case appearanceSystem
    case appearanceLight
    case appearanceDark
}

/// Everything menu validation needs. It is a value, so a menu update cannot
/// observe a half-changed window.
public struct MenuContext: Equatable, Sendable {
    public var hasWindow: Bool
    public var hasPane: Bool
    public var canPaste: Bool
    public var hasSelection: Bool
    public var canReopen: Bool
    public var isZoomed: Bool
    public var isFullScreen: Bool
    public var appearance: AppearanceMode
    public var paneDimInactive: Bool
    public var paneMaterial: PaneMaterial
    public var paneHeaderControls: PaneHeaderControls
    public var fontSize: Double
    public var hasUpdates: Bool

    public init(
        hasWindow: Bool = false,
        hasPane: Bool = false,
        canPaste: Bool = false,
        hasSelection: Bool = false,
        canReopen: Bool = false,
        isZoomed: Bool = false,
        isFullScreen: Bool = false,
        appearance: AppearanceMode = .system,
        paneDimInactive: Bool = true,
        paneMaterial: PaneMaterial = .glass,
        paneHeaderControls: PaneHeaderControls = .focused,
        fontSize: Double = 13,
        hasUpdates: Bool = false
    ) {
        self.hasWindow = hasWindow
        self.hasPane = hasPane
        self.canPaste = canPaste
        self.hasSelection = hasSelection
        self.canReopen = canReopen
        self.isZoomed = isZoomed
        self.isFullScreen = isFullScreen
        self.appearance = appearance
        self.paneDimInactive = paneDimInactive
        self.paneMaterial = paneMaterial
        self.paneHeaderControls = paneHeaderControls
        self.fontSize = fontSize
        self.hasUpdates = hasUpdates
    }

    public static let empty = MenuContext()
}

/// The single source of truth for menu enabled and checked states. Tests drive
/// this directly, so a disabled menu item can never be a side effect of a
/// missing window during a unit run.
public enum MenuValidation {
    public static let minimumFontSize: Double = 8
    public static let maximumFontSize: Double = 72
    public static let defaultFontSize: Double = 12

    public static func isEnabled(_ command: MenuCommand, in context: MenuContext) -> Bool {
        switch command {
        case .about, .settings, .ask, .agentsSettings,
             .help, .keyboardShortcuts, .diagnostics, .finder,
             .showMainWindow, .hide, .hideOthers, .showAll, .quit, .newWindow,
             .goToDirectory, .addRemoteHost,
             .toggleDimInactivePanes, .toggleGlassPanes, .togglePaneHeaderControls,
             .settingsGeneral, .settingsInterface, .settingsTerminal,
             .settingsShortcuts, .settingsNotifications, .settingsAsk,
             .settingsRemoteHosts, .settingsDeveloper, .appearanceSystem, .appearanceLight, .appearanceDark:
            return true

        case .checkForUpdates:
            return context.hasUpdates

        case .closeWindow, .minimizeWindow, .zoomWindow, .toggleFullScreen,
             .bringAllToFront, .minimizeAll, .nextWindow, .previousWindow:
            return context.hasWindow

        case .newSession, .newTab, .closeTab, .nextTab, .previousTab,
             .closeSession, .renameSession, .firstSession, .lastSession,
             .splitRight, .splitDown, .splitLeft, .splitUp, .closePane,
             .focusLeft, .focusRight, .focusUp, .focusDown,
             .focusNextPane, .focusPreviousPane,
             .resizeLeft, .resizeRight, .resizeUp, .resizeDown,
             .zoomPane, .equalizePanes, .find, .selectAll,
             .scrollToTop, .scrollToBottom, .scrollPageUp, .scrollPageDown:
            return context.hasWindow && context.hasPane

        case .reopen:
            return context.canReopen

        case .undo, .redo:
            return context.hasWindow && context.hasPane

        case .copy:
            return context.hasPane && context.hasSelection

        case .paste:
            return context.hasPane && context.canPaste

        case .increaseFont:
            return context.fontSize < maximumFontSize - 0.001

        case .decreaseFont:
            return context.fontSize > minimumFontSize + 0.001

        case .resetFont:
            return abs(context.fontSize - defaultFontSize) > 0.001
        }
    }

    public static func isChecked(_ command: MenuCommand, in context: MenuContext) -> Bool {
        switch command {
        case .appearanceSystem:
            return context.appearance == .system
        case .appearanceLight:
            return context.appearance == .light
        case .appearanceDark:
            return context.appearance == .dark
        case .zoomPane:
            return context.isZoomed
        case .toggleFullScreen:
            return context.isFullScreen
        case .toggleDimInactivePanes:
            return context.paneDimInactive
        case .toggleGlassPanes:
            return context.paneMaterial == .glass
        case .togglePaneHeaderControls:
            return context.paneHeaderControls == .always
        default:
            return false
        }
    }

    /// The next font size for the increase and decrease commands, already
    /// clamped. A toolbar and a menu share this, so they cannot disagree.
    public static func adjustedFontSize(_ current: Double, increasing: Bool) -> Double {
        let step = 1.0
        let next = increasing ? current + step : current - step
        return min(maximumFontSize, max(minimumFontSize, next))
    }
}

/// Routes pane commands that have no `MenuCommand` case. They post the same
/// notification the shortcut dispatcher uses, so a menu click and a key chord
/// cannot diverge.
@MainActor
public final class WorkspaceCommandTarget: NSObject {
    public static let shared = WorkspaceCommandTarget()

    public override init() {
        super.init()
    }

    @objc public func performWorkspaceCommand(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? String,
              let action = ShortcutAction(rawValue: raw)
        else { return }
        NotificationCenter.default.post(name: .davinciShortcutAction, object: action)
    }
}

public extension Notification.Name {
    /// Chrome commands that need workspace code post this instead of reaching
    /// into a pane. The workspace owner performs the command.
    static let davinciMenuCommand = Notification.Name("davinci.menu.command")

    /// A menu command asks the focused pane to open its find bar.
    static let davinciShowFind = Notification.Name("davinci.show.find")

    /// A menu command asks the workspace to restore the last closed item.
    static let davinciReopenClosed = Notification.Name("davinci.reopen.closed")
}
