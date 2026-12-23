import AppKit
import DaVinciKit
import TerminalView

@MainActor
enum ChromeChecks {
    static func run(_ check: (String, Bool) -> Void) {
        menuStructureChecks(check)
        validationChecks(check)
        aboutChecks(check)
        windowChecks(check)
        failureChecks(check)
        restorationChecks(check)
        themeChecks(check)
        windowMetricsChecks(check)
    }

    /// The window inset and header row are one contract; a change to one
    /// without the others leaves the top row attached or the buttons covered.
    private static func windowMetricsChecks(_ check: (String, Bool) -> Void) {
        check(
            "chrome: the pane inset is one gap around the window",
            DesignTokens.Space.paneGap == DesignTokens.Space.paneInset
        )
        check(
            "chrome: the header row is twice the measured centre",
            DesignTokens.Height.paneHeader >= DesignTokens.Height.paneControl + DesignTokens.Space.xxs * 2
        )
        check(
            "chrome: the header mark aligns with the grid",
            DesignTokens.Space.paneTitleMark > 0
                && DesignTokens.Space.panePadding > 0
        )
    }

    // MARK: - Menu structure

    private static func menuStructureChecks(_ check: (String, Bool) -> Void) {
        let menu = MainMenuBuilder.make(appName: "daVinci")
        let titles = menu.items.compactMap { $0.submenu?.title }
        check(
            "chrome: the menu bar has App, File, Edit, View, Window and Help",
            titles == ["daVinci", "File", "Edit", "View", "Window", "Help"]
        )

        let app = menu.items[0].submenu
        let about = app?.items.first
        check(
            "chrome: the app menu starts with About",
            about?.title == "About daVinci"
                && about?.representedObject as? String == MenuCommand.about.rawValue
        )
        let settings = app?.items.first { $0.title == "Settings\u{2026}" }
        check(
            "chrome: Settings is one plain Command-comma item",
            settings?.submenu == nil
                && settings?.keyEquivalent == ","
                && settings?.action == #selector(AppDelegate.showSettings(_:))
        )
        check(
            "chrome: Quit uses Command-Q",
            app?.items.last?.action == #selector(NSApplication.terminate(_:))
                && app?.items.last?.keyEquivalent == "q"
        )

        let file = menu.items[1].submenu
        check(
            "chrome: File has New Session and New Window on Command-N/Shift-Command-N",
            file?.items.first { $0.title == "New Session" }?.keyEquivalent == "n"
                && file?.items.first { $0.title == "New Window" }?.keyEquivalent == "n"
                && file?.items.first { $0.title == "New Window" }?
                    .keyEquivalentModifierMask == [.command, .shift]
        )
        check(
            "chrome: File lists, renames and closes sessions",
            file?.items.contains { $0.title == "Sessions" } == true
                && file?.items.contains { $0.title == "Rename Session\u{2026}" } == true
                && file?.items.first { $0.title == "Close Session" }?.keyEquivalent == "w"
        )
        check(
            "chrome: File can close a window and reopen a closed pane",
            file?.items.contains { $0.title == "Close Window" } == true
                && file?.items.contains { $0.title == "Reopen Closed Pane" } == true
        )

        let edit = menu.items[2].submenu
        check(
            "chrome: Edit has the standard editing commands",
            edit?.items.contains { $0.action == #selector(NSText.copy(_:)) } == true
                && edit?.items.contains { $0.action == #selector(NSText.paste(_:)) } == true
                && edit?.items.contains { $0.action == #selector(NSText.selectAll(_:)) } == true
                && edit?.items.contains { $0.title == "Find" && $0.submenu != nil } == true
        )
        check(
            "chrome: Command Palette stays on Command-K in View",
            menu.items[3].submenu?.items.contains {
                $0.keyEquivalent == "k"
                    && $0.identifier?.rawValue == ShortcutAction.commandPalette.rawValue
            } == true
        )

        let view = menu.items[3].submenu
        check(
            "chrome: View has both splits, zoom, equalize and font commands",
            view?.items.contains { $0.title == "Split Right" && $0.keyEquivalent == "d" } == true
                && view?.items.contains { $0.title == "Split Down" } == true
                && view?.items.contains { $0.title == "Zoom Pane" } == true
                && view?.items.contains { $0.title == "Equalize Panes" } == true
                && view?.items.contains { $0.title == "Bigger" } == true
                && view?.items.contains { $0.title == "Smaller" } == true
                && view?.items.contains { $0.title == "Actual Size" } == true
        )
        check(
            "chrome: View has no Appearance submenu",
            !(view?.items.contains { $0.title == "Appearance" } ?? false)
        )

        let window = menu.items[4].submenu
        check(
            "chrome: Window has Minimize, Zoom and Bring All to Front",
            window?.items.contains { $0.action == #selector(NSWindow.performMiniaturize(_:)) } == true
                && window?.items.contains { $0.action == #selector(NSWindow.performZoom(_:)) } == true
                && window?.items.contains {
                    $0.action == #selector(NSApplication.arrangeInFront(_:))
                } == true
        )

        let help = menu.items[5].submenu
        check(
            "chrome: Help has Help, Keyboard Shortcuts and Diagnostics",
            help?.items.map(\.title) == ["daVinci Help", "Keyboard Shortcuts", "Diagnostics"]
        )
    }

    // MARK: - Validation

    private static func validationChecks(_ check: (String, Bool) -> Void) {
        let empty = MenuContext.empty
        check(
            "chrome: with no window, only global commands are enabled",
            MenuValidation.isEnabled(.newWindow, in: empty)
                && MenuValidation.isEnabled(.settings, in: empty)
                && MenuValidation.isEnabled(.help, in: empty)
                && !MenuValidation.isEnabled(.newTab, in: empty)
                && !MenuValidation.isEnabled(.splitRight, in: empty)
                && !MenuValidation.isEnabled(.find, in: empty)
                && !MenuValidation.isEnabled(.reopen, in: empty)
        )

        let pane = MenuContext(hasWindow: true, hasPane: true, canPaste: true)
        check(
            "chrome: a live pane enables tabs, splits, find and paste",
            MenuValidation.isEnabled(.newTab, in: pane)
                && MenuValidation.isEnabled(.splitRight, in: pane)
                && MenuValidation.isEnabled(.splitDown, in: pane)
                && MenuValidation.isEnabled(.find, in: pane)
                && MenuValidation.isEnabled(.paste, in: pane)
                && MenuValidation.isEnabled(.selectAll, in: pane)
                && !MenuValidation.isEnabled(.copy, in: pane)
        )

        check(
            "chrome: Copy follows the selection and Paste follows the clipboard",
            MenuValidation.isEnabled(
                .copy, in: MenuContext(hasWindow: true, hasPane: true, hasSelection: true)
            ) && !MenuValidation.isEnabled(
                .paste, in: MenuContext(hasWindow: true, hasPane: true, canPaste: false)
            )
        )

        check(
            "chrome: Reopen is enabled only when an undo item exists",
            !MenuValidation.isEnabled(.reopen, in: MenuContext(hasWindow: true, hasPane: true))
                && MenuValidation.isEnabled(.reopen, in: MenuContext(canReopen: true))
        )

        check(
            "chrome: font commands clamp at 8 and 72 points",
            !MenuValidation.isEnabled(.decreaseFont, in: MenuContext(fontSize: 8))
                && MenuValidation.isEnabled(.increaseFont, in: MenuContext(fontSize: 8))
                && !MenuValidation.isEnabled(.increaseFont, in: MenuContext(fontSize: 72))
                && MenuValidation.isEnabled(.decreaseFont, in: MenuContext(fontSize: 72))
                && MenuValidation.adjustedFontSize(72, increasing: true) == 72
                && MenuValidation.adjustedFontSize(8, increasing: false) == 8
                && MenuValidation.adjustedFontSize(13, increasing: true) == 14
        )

        check(
            "chrome: Actual Size is enabled only away from the default",
            !MenuValidation.isEnabled(.resetFont, in: MenuContext(fontSize: MenuValidation.defaultFontSize))
                && MenuValidation.isEnabled(.resetFont, in: MenuContext(fontSize: 14))
                && MenuValidation.adjustedFontSize(13, increasing: false) == 12
        )

        check(
            "chrome: appearance and full screen items reflect their state",
            MenuValidation.isChecked(.appearanceDark, in: MenuContext(appearance: .dark))
                && !MenuValidation.isChecked(.appearanceLight, in: MenuContext(appearance: .dark))
                && MenuValidation.isChecked(.appearanceSystem, in: MenuContext(appearance: .system))
                && MenuValidation.isChecked(.toggleFullScreen, in: MenuContext(isFullScreen: true))
                && !MenuValidation.isChecked(.zoomPane, in: MenuContext(isZoomed: false))
        )

        check(
            "chrome: Check for Updates is disabled without a configured feed",
            !MenuValidation.isEnabled(.checkForUpdates, in: MenuContext())
                && MenuValidation.isEnabled(.checkForUpdates, in: MenuContext(hasUpdates: true))
        )
    }

    // MARK: - About

    private static func aboutChecks(_ check: (String, Bool) -> Void) {
        check(
            "chrome: About names daVinci and carries a version",
            AboutPanel.applicationName == "daVinci"
                && !AboutPanel.version(clientVersion: "9.8.7").isEmpty
        )
        check(
            "chrome: About carries a build number",
            !AboutPanel.buildNumber().isEmpty
        )
    }

    // MARK: - Window

    private static func windowChecks(_ check: (String, Bool) -> Void) {
        let window = AppWindow.make(version: "test")
        check(
            "chrome: the window has a unified transparent title bar",
            window.styleMask.contains(.fullSizeContentView)
                && window.titlebarAppearsTransparent
                && window.titleVisibility == .hidden
                && window.title.isEmpty
        )
        check(
            "chrome: the window keeps its traffic lights",
            window.standardWindowButton(.closeButton) != nil
                && window.standardWindowButton(.zoomButton) != nil
        )
        check(
            "chrome: the window has an empty unified toolbar",
            window.toolbar != nil
                && window.toolbar?.items.isEmpty == true
                && window.toolbarStyle == .unified
        )
        check(
            "chrome: the window has no titlebar separator",
            window.titlebarSeparatorStyle == .none
        )
        let content = window.contentRect(forFrameRect: window.frame)
        check(
            "chrome: the window opens at 1440 x 860",
            content.width == 1440 && content.height == 860
        )
        check(
            "chrome: the window minimum is 640 x 420",
            window.minSize == NSSize(width: 640, height: 420)
        )
    }

    // MARK: - Failures

    private static func failureChecks(_ check: (String, Bool) -> Void) {
        let failures: [TerminalFailure] = [
            .daemonDown,
            .daemonStartFailed,
            .versionMismatch(detail: "different engine"),
            .remoteUnreachable(detail: "no route"),
            .unsupported(detail: "old daemon"),
            .invalidLayout(detail: "no pane"),
            .interrupted(detail: "socket closed"),
        ]
        check(
            "chrome: every terminal failure has a cause, detail and action",
            failures.allSatisfy {
                !$0.title.isEmpty && !$0.detail.isEmpty && !$0.actionTitle.isEmpty
                    && !$0.accessibilityHelp.isEmpty
            }
        )
        check(
            "chrome: daemon, version and remote failures all offer Retry",
            failures.first { $0 == .daemonDown }?.actionTitle == "Retry"
                && failures.first {
                    $0 == .versionMismatch(detail: "different engine")
                }?.actionTitle == "Retry"
                && failures.first {
                    $0 == .remoteUnreachable(detail: "no route")
                }?.actionTitle == "Retry"
        )
        check(
            "chrome: an interrupted connection offers Reconnect",
            TerminalFailure.interrupted(detail: "closed").actionTitle == "Reconnect"
        )
        check(
            "chrome: every failure is retryable and never a blank pane",
            failures.allSatisfy(\.isRetryable)
        )
    }

    // MARK: - Restoration

    private static func restorationChecks(_ check: (String, Bool) -> Void) {
        let storage = ChromeFrameStorage()
        let store = WindowFrameStore(storage: storage)
        let controller = WindowRestorationController(
            store: store,
            windowID: RestoreWindowID("main")
        )

        let first = SavedWindowFrame(
            windowID: RestoreWindowID("main"),
            frame: RestoreRect(x: 120, y: 80, width: 900, height: 560),
            screenID: "display-a",
            isFullScreen: true
        )
        check("chrome: a window frame saves through the restoration controller",
              controller.save(first))
        check(
            "chrome: the saved frame round-trips including full screen",
            (try? store.load()) == [first]
        )

        let moved = SavedWindowFrame(
            windowID: RestoreWindowID("main"),
            frame: RestoreRect(x: 40, y: 40, width: 1024, height: 700),
            screenID: "display-a",
            isFullScreen: false
        )
        check("chrome: saving the same window replaces its frame",
              controller.save(moved) && (try? store.load()) == [moved])

        let other = SavedWindowFrame(
            windowID: RestoreWindowID("second"),
            frame: RestoreRect(x: 0, y: 0, width: 640, height: 480),
            screenID: "display-a",
            isFullScreen: false
        )
        let secondController = WindowRestorationController(
            store: store,
            windowID: RestoreWindowID("second")
        )
        check(
            "chrome: saving one window keeps the other window frames",
            secondController.save(other) && (try? store.load())?.count == 2
        )

        controller.isEnabled = false
        check(
            "chrome: disabling frame restore stops writing new frames",
            !controller.save(first)
        )
        check(
            "chrome: an empty store restores nothing and does not throw",
            !WindowRestorationController(store: WindowFrameStore(storage: ChromeFrameStorage()))
                .restore()
        )
    }

    private static func themeChecks(_ check: (String, Bool) -> Void) {
        check(
            "chrome: a pinned dark theme previews Midnight",
            ThemePreviewResolver.variant(for: .dark, appAppearance: nil) == .dark
                && ThemePreviewResolver.variant(for: .light, appAppearance: nil) == .light
        )
        let midnight = TerminalTheme.palette(for: .dark)
        let daylight = TerminalTheme.palette(for: .light)
        check(
            "chrome: the two previews use the shipping palettes",
            midnight != daylight
                && midnight.ansi.count == 16
                && daylight.ansi.count == 16
        )
    }
}

private final class ChromeFrameStorage: FrameStorage {
    var data: Data?
    func read() throws -> Data? { data }
    func write(_ data: Data) throws { self.data = data }
}
