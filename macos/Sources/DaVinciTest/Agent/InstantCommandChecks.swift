import AppKit
@testable import DaVinciKit
import Foundation

@MainActor
enum InstantCommandChecks {
    private enum Expectation {
        case run(InstantRun)
        case none
    }

    private static let a: (ShortcutAction) -> Expectation = { .run(.action($0)) }
    private static let cfg: (String, JSONValue) -> Expectation = {
        .run(.config(key: $0, value: $1))
    }
    private static let surf: (InstantSurfaceAction) -> Expectation = { .run(.surface($0)) }
    private static let mac: (Step) -> Expectation = { .run(.mac($0)) }

    static func run(_ check: (String, Bool) -> Void) {
        let table = InstantCommandTable(colorNames: SurfaceColorNames.names)
        check("instant: table is generated from every action", table.entries.count > 150)
        check(
            "instant: every action title is an instant phrase",
            ShortcutAction.allCases.allSatisfy { action in
                let title = InstantNormalizer.normalize(action.title)
                guard let match = table.match(action.title) else { return false }
                if case .action(let found) = match.run { return found == action }
                return title.isEmpty
            }
        )
        check(
            "instant: normalization strips fillers and punctuation",
            InstantNormalizer.normalize("Can you, please, split right?!")
                == "split right"
                && InstantNormalizer.normalize("  Split   Right  ") == "split right"
        )
        check(
            "instant: a setting phrase comes from the schema",
            table.match("compact spacing")?.run
                == .config(key: "pane.spacing", value: .string("compact"))
                && table.match("make your pointer orange")?.run
                    == .config(key: "ask.companion.color", value: .string("orange"))
                && table.match("always show answers bigger")?.run
                    == .config(key: "ask.answer.textSize", value: .string("large"))
        )
        check(
            "instant: surface and Mac grammar lines match",
            table.match("make it orange")?.run == .surface(.color("orange"))
                && table.match("move it left")?.run == .surface(.moveLeft)
                && table.match("scroll down")?.run == .scroll(dx: 0, dy: InstantCommandTable.macScrollFraction)
                && table.match("press cmd t")?.run == .mac(.key("cmd+t"))
                && table.match("open Safari")?.run == .mac(.open("Safari"))
                && table.match("type hello")?.run == .mac(.typeText("hello"))
        )
        check(
            "instant: a brain request below the threshold is not matched",
            table.match("tell the agent in the left pane the build is fixed") == nil
                && table.match("write a haiku about terminals") == nil
                && table.match("open the pod bay doors and tell me a joke") == nil
                && table.match("make the font bigger and open Safari") == nil
        )

        corpus(check, table: table)
        timing(check, table: table)
        surfaceApplication(check)
        routerApplication(check)
    }

    // MARK: 120-phrase corpus

    private static func corpus(_ check: (String, Bool) -> Void, table: InstantCommandTable) {
        let corpus: [(String, Expectation)] = [
            // Catalog titles and variants.
            ("split right", a(.splitRight)),
            ("split this right", a(.splitRight)),
            ("please split right", a(.splitRight)),
            ("can you split down", a(.splitDown)),
            ("split left", a(.splitLeft)),
            ("split this up", a(.splitUp)),
            ("new session", a(.newTab)),
            ("new tab", a(.newTab)),
            ("close pane", a(.closePane)),
            ("close this pane", a(.closePane)),
            ("close session", a(.closeSession)),
            ("close tab", a(.closeSession)),
            ("next session", a(.nextTab)),
            ("next tab", a(.nextTab)),
            ("previous session", a(.previousTab)),
            ("previous tab", a(.previousTab)),
            ("zoom pane", a(.zoomPane)),
            ("zoom this pane", a(.zoomPane)),
            ("equalize panes", a(.equalizePanes)),
            ("focus pane left", a(.focusLeft)),
            ("focus right", a(.focusRight)),
            ("focus pane above", a(.focusUp)),
            ("focus down", a(.focusDown)),
            ("move divider left", a(.resizeLeft)),
            ("resize right", a(.resizeRight)),
            ("move divider up", a(.resizeUp)),
            ("resize down", a(.resizeDown)),
            ("dim inactive panes", a(.toggleDimInactivePanes)),
            ("turn on dim inactive panes", a(.toggleDimInactivePanes)),
            ("turn off dim inactive panes", a(.toggleDimInactivePanes)),
            ("use glass panes", a(.toggleGlassPanes)),
            ("turn on glass panes", a(.toggleGlassPanes)),
            ("glass panes off", a(.toggleGlassPanes)),
            ("toggle glass panes", a(.toggleGlassPanes)),
            ("always show pane header controls", a(.togglePaneHeaderControls)),
            ("turn off pane header controls", a(.togglePaneHeaderControls)),
            ("find", a(.find)),
            ("find next", a(.findNext)),
            ("find previous", a(.findPrevious)),
            ("use selection for find", a(.useSelectionForFind)),
            ("increase font size", a(.increaseFontSize)),
            ("increase font siz", a(.increaseFontSize)),
            ("bigger font", a(.increaseFontSize)),
            ("make the font bigger", a(.increaseFontSize)),
            ("zoom in text", a(.increaseFontSize)),
            ("decrease font size", a(.decreaseFontSize)),
            ("smaller font", a(.decreaseFontSize)),
            ("zoom out text", a(.decreaseFontSize)),
            ("actual size", a(.resetFontSize)),
            ("reset font size", a(.resetFontSize)),
            ("copy", a(.copy)),
            ("paste", a(.paste)),
            ("select all", a(.selectAll)),
            ("scroll to top", a(.scrollToTop)),
            ("go to top", a(.scrollToTop)),
            ("scroll page up", a(.scrollPageUp)),
            ("page down", a(.scrollPageDown)),
            ("command palette", a(.commandPalette)),
            ("open command palette", a(.commandPalette)),
            ("toggle full screen", a(.toggleFullScreen)),
            ("full screen", a(.toggleFullScreen)),
            ("new window", a(.newWindow)),
            ("close window", a(.closeWindow)),
            ("minimize window", a(.minimizeWindow)),
            ("zoom window", a(.zoomWindow)),
            ("next window", a(.nextWindow)),
            ("quit davinci", a(.quit)),
            ("settings", a(.settings)),
            ("open settings", a(.settings)),
            ("open settings terminal", a(.settingsTerminal)),
            ("settings shortcuts", a(.settingsShortcuts)),
            ("open settings ask davinci", a(.settingsAsk)),
            ("open agents settings", a(.agentsSettings)),
            ("session 3", a(.openSession3)),
            ("about davinci", a(.about)),
            ("keyboard shortcuts", a(.keyboardShortcuts)),
            ("diagnostics", a(.diagnostics)),
            ("reopen closed pane", a(.reopenClosedPane)),
            ("undo close", a(.reopenClosedPane)),
            ("bring all to front", a(.bringAllToFront)),
            ("hide other apps", a(.hideOthers)),

            // Config schema keys and values.
            ("dark appearance", cfg("appearance", .string("dark"))),
            ("light appearance", cfg("appearance", .string("light"))),
            ("system appearance", cfg("appearance", .string("system"))),
            ("compact spacing", cfg("pane.spacing", .string("compact"))),
            ("comfortable spacing", cfg("pane.spacing", .string("comfortable"))),
            ("glass material", cfg("pane.material", .string("glass"))),
            ("paper material", cfg("pane.material", .string("paper"))),
            ("cursor style block", cfg("terminal.cursor.style", .string("block"))),
            ("cursor style bar", cfg("terminal.cursor.style", .string("bar"))),
            ("cursor style underline", cfg("terminal.cursor.style", .string("underline"))),
            ("cursor blink off", cfg("terminal.cursor.blink", .string("off"))),
            ("cursor blink fast", cfg("terminal.cursor.blink", .string("fast"))),
            ("cursor color accent", cfg("terminal.cursor.color", .string("accent"))),
            ("pane header controls always", cfg("pane.headerControls", .string("always"))),
            ("turn off dim inactive", cfg("pane.dimInactive", .bool(false))),
            ("turn on copy on select", cfg("terminal.copyOnSelect", .bool(true))),
            ("turn on tint with theme", cfg("window.tintWithTheme", .bool(true))),
            ("turn off show on launch", cfg("window.showOnLaunch", .bool(false))),
            ("whole mac background", cfg("ask.wholeMac", .string("background"))),
            ("whole mac drive", cfg("ask.wholeMac", .string("drive"))),
            ("whole mac off", cfg("ask.wholeMac", .string("off"))),
            ("always show answers bigger", cfg("ask.answer.textSize", .string("large"))),
            ("answers smaller", cfg("ask.answer.textSize", .string("small"))),
            ("make your pointer orange", cfg("ask.companion.color", .string("orange"))),
            ("make the pointer purple", cfg("ask.companion.color", .string("purple"))),
            ("turn on show steps", cfg("ask.showSteps", .bool(true))),
            ("turn off speak replies", cfg("ask.speakReplies", .bool(false))),
            ("switch to compact spacing", cfg("pane.spacing", .string("compact"))),

            // Surface commands.
            ("bigger", surf(.bigger)),
            ("smaller", surf(.smaller)),
            ("close that", surf(.close)),
            ("close it", surf(.close)),
            ("pin that", surf(.pin)),
            ("copy that", surf(.copy)),
            ("insert it", surf(.insert)),
            ("make it orange", surf(.color("orange"))),
            ("make it red", surf(.color("red"))),
            ("move it left", surf(.moveLeft)),
            ("move it right", surf(.moveRight)),
            ("move it up", surf(.moveUp)),
            ("move it down", surf(.moveDown)),
            ("clear everything", surf(.clearEverything)),
            ("clear all", surf(.clearEverything)),

            // Mac grammar lines.
            ("scroll down", .run(.scroll(dx: 0, dy: InstantCommandTable.macScrollFraction))),
            ("scroll up", .run(.scroll(dx: 0, dy: -InstantCommandTable.macScrollFraction))),
            ("press cmd t", mac(.key("cmd+t"))),
            ("press cmd shift t", mac(.key("cmd+shift+t"))),
            ("open Safari", mac(.open("Safari"))),
            ("type hello", mac(.typeText("hello"))),

            // Requests that must reach the brain.
            ("tell the agent in the left pane the build is fixed", .none),
            ("write a haiku about terminals", .none),
            ("open the pod bay doors and tell me a joke", .none),
            ("make the font bigger and open Safari", .none),
            ("close everything except the server", .none),
            ("type into the search field", .none),
            ("read the test output", .none),
            ("what is the time", .none),
            ("summarize this page", .none),
            ("move it left and then up", .none),
            ("make it blue and close", .none),
            ("split the screen into three", .none),
            ("show me the diff", .none),
            ("quit and save the file", .none),
            ("set the font to something nicer", .none),
            ("why did the build fail", .none),
            ("change the theme to one I like", .none),
            ("find where the tests are defined", .none),
            ("open localhost 3000 next to this", .none),
        ]

        var misfires: [String] = []
        for (phrase, expected) in corpus {
            let match = table.match(phrase)
            let ok: Bool
            switch (expected, match) {
            case (.none, nil):
                ok = true
            case (.run(let run), let match?):
                ok = match.run == run
            default:
                ok = false
            }
            if !ok { misfires.append(phrase) }
        }
        let rate = Double(misfires.count) / Double(corpus.count)
        print(
            String(
                format: "instant corpus: %d phrases, %d misfires (%.1f%%)",
                corpus.count,
                misfires.count,
                rate * 100
            )
        )
        if !misfires.isEmpty {
            print("instant corpus misfires: \(misfires.joined(separator: "; "))")
        }
        check(
            "instant corpus: 120+ phrases with at most 2% misfires",
            corpus.count >= 120 && rate <= 0.02
        )
    }

    // MARK: Timing

    private static func timing(_ check: (String, Bool) -> Void, table: InstantCommandTable) {
        final class Recorder: @unchecked Sendable {
            var samples: [Double] = []
            var applied = 0
        }
        let recorder = Recorder()
        let result = runMainTask(timeout: 15) { () -> (Int, Double, Double) in
            let router = AgentRouter()
            router.register(
                StubActionHandler(method: "actions.invoke", effect: .change) { _ in
                    .object(["ran": .bool(true)])
                }
            )
            var samples: [Double] = []
            var applied = 0
            for _ in 0..<100 {
                let start = Date()
                let match = table.match("split right")
                let ran = await InstantCommands.apply(
                    match?.run ?? .surface(.close),
                    router: router
                )
                let elapsed = Date().timeIntervalSince(start) * 1000
                samples.append(elapsed)
                if match != nil && ran { applied += 1 }
            }
            let sorted = samples.sorted()
            let p50 = sorted[sorted.count / 2]
            let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
            recorder.samples = samples
            recorder.applied = applied
            return (applied, p50, p95)
        }
        guard let (applied, p50, p95) = result else {
            check("instant: match and apply timing", false)
            return
        }
        check(
            "instant: match applies in 50 ms p95",
            applied == 100 && p95 <= 50
        )
        print(
            String(
                format: "instant timing: p50 %.2f ms, p95 %.2f ms over %d applies",
                p50,
                p95,
                recorder.samples.count
            )
        )
    }

    // MARK: Applying

    private static func routerApplication(_ check: (String, Bool) -> Void) {
        let result = runMainTask(timeout: 5) { () -> (Bool, Bool, Bool) in
            final class Counter: @unchecked Sendable { var keys: [String] = [] }
            let counter = Counter()
            let router = AgentRouter()
            router.register(
                StubActionHandler(method: "actions.invoke", effect: .change) { params in
                    counter.keys.append(params["action"]?.stringValue ?? "")
                    return .object(["ran": .bool(true)])
                }
            )
            router.register(
                StubConfigHandler { params in
                    counter.keys.append(params["key"]?.stringValue ?? "")
                    return .object(["applied": .bool(true)])
                }
            )
            let action = await InstantCommands.apply(.action(.splitRight), router: router)
            let config = await InstantCommands.apply(
                .config(key: "pane.spacing", value: .string("compact")),
                router: router
            )
            let denied = await InstantCommands.apply(
                .config(key: "ask.enabled", value: .bool(false)),
                router: router
            )
            return (action, config, !denied)
        }
        check(
            "instant: actions and settings run through the router and its gate",
            result?.0 == true && result?.1 == true && result?.2 == true
        )
    }

    private static func surfaceApplication(_ check: (String, Bool) -> Void) {
        let settings = AskDisplaySettings()
        let companion = CompanionOverlay(settings: settings)
        companion.reduceMotionProvider = { true }
        let controller = AnswersAndMarksController(settings: settings, companion: companion)
        controller.windowFrameProvider = { CGRect(x: 0, y: 0, width: 1000, height: 800) }
        controller.paneFrameProvider = { _ in CGRect(x: 100, y: 100, width: 500, height: 400) }
        defer {
            controller.clear()
            companion.panel.orderOut(nil)
        }
        let id = controller.show(.answer(text: "Hello there", anchor: .pointer), anchor: .pointer)
        check("instant surface: answer card has an id", !id.isEmpty)
        let bigger = InstantCommands.applySurface(.bigger, surfaces: controller)
        let size = controller.currentSizeName(forID: id)
        let color = InstantCommands.applySurface(.color("orange"), surfaces: controller)
        let moved = InstantCommands.applySurface(.moveRight, surfaces: controller)
        let frame = controller.list().first(where: { $0.id == id })?.frame
        let savedClipboard = NSPasteboard.general.string(forType: .string)
        let copied = InstantCommands.applySurface(.copy, surfaces: controller)
        let clipboardText = NSPasteboard.general.string(forType: .string)
        if let savedClipboard {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(savedClipboard, forType: .string)
        }
        var inserted: String?
        controller.insertHandler = { text in
            inserted = text
            return true
        }
        let didInsert = InstantCommands.applySurface(.insert, surfaces: controller)
        let erased = InstantCommands.applySurface(.close, surfaces: controller)
        let cleared = InstantCommands.applySurface(.clearEverything, surfaces: controller)
        let colorNames = controller.colorNames
        check(
            "instant surface: bigger, colour, move, copy, insert and close reach the surface",
            bigger && size == "large" && color && moved
                && frame != nil && frame?.midX != 500
                && copied && clipboardText == "Hello there"
                && didInsert && inserted == "Hello there"
                && erased && cleared
                && colorNames.contains("orange")
        )
    }

    // MARK: Stub handlers

    @MainActor
    private struct StubActionHandler: AgentHandler {
        let method: String
        let effect: AgentEffect
        let body: @MainActor (JSONValue) async -> JSONValue

        init(
            method: String,
            effect: AgentEffect,
            body: @escaping @MainActor (JSONValue) async -> JSONValue
        ) {
            self.method = method
            self.effect = effect
            self.body = body
        }

        func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
            await body(params)
        }
    }

    @MainActor
    private struct StubConfigHandler: AgentHandler {
        let method = "config.set"
        let effect: AgentEffect = .change
        let body: @MainActor (JSONValue) async -> JSONValue

        init(body: @escaping @MainActor (JSONValue) async -> JSONValue) {
            self.body = body
        }

        func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
            await body(params)
        }
    }
}
