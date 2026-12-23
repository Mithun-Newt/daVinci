import AppKit
import Combine
import SwiftUI

/// The route choices the Brain picker shows. `notSet` is the untouched
/// default state; a chosen route writes `ask.brain`.
enum AskRouteChoice: String, CaseIterable, Identifiable {
    case notSet
    case codex
    case claude
    case apiKey
    case local

    var id: String { rawValue }

    var title: String {
        switch self {
        case .notSet: "Choose a brain"
        case .codex: "ChatGPT plan"
        case .claude: "Claude through Claude Code"
        case .apiKey: "API key"
        case .local: "Local server"
        }
    }
}

/// The three API-key routes P20.4 implements.
enum AskAPIProvider: String, CaseIterable, Identifiable {
    case openai
    case anthropic
    case compatible

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .compatible: "OpenAI-compatible"
        }
    }
}

/// The one live Ask settings model. Every control reads and writes the real
/// `ask.*` key through `ConfigWriter`, applies live, and reads the codex
/// binary and system shortcut state at run time.
@MainActor
final class AskSettingsModel: ObservableObject {
    enum KeyState: Equatable {
        case idle
        case testing
        case ok
        case failed(String)
    }

    @Published var brain = ""
    @Published var model = ""
    @Published var talkKey = "ctrl+option+space"
    @Published var wholeMac: AskWholeMacMode = .off
    @Published var showSteps = false
    @Published var baseURL = ""
    @Published var thinking = ""
    @Published var voiceEngine = ""
    @Published var voiceLanguage = ""
    @Published var voiceServerURL = ""
    @Published var speakReplies = false
    @Published var liveEnabled = false
    @Published var liveProvider = ""
    @Published var liveModel = ""
    @Published var answerTextSize = ""
    @Published var companionColor = ""
    @Published var companionSpeed = ""
    @Published var bubbleDwell = 0.0

    @Published var apiProvider: AskAPIProvider = .openai
    @Published var keyDraft = ""
    @Published var keyState: KeyState = .idle
    @Published var models: [BrainModel] = []
    @Published var modelsLoading = false
    @Published var modelsNote: String?
    @Published var showsModelSheet = false
    @Published var signIn: CodexSignInState = .unknown
    @Published var speechKeyDraft = ""
    @Published var speechKeyState: KeyState = .idle
    @Published var liveKeyDraft = ""
    @Published var liveKeyState: KeyState = .idle
    @Published var talkKeyNote: String?
    @Published var codexPath: String?
    @Published var error: String?
    @Published var savedNote: String?

    let permissions = MacPermissionsModel()
    private let writer = ConfigWriteService()
    private var url = ConfigFile.defaultURL()
    private var attached = false
    private var thinkingFast = false

    /// The current route derived from `ask.brain`.
    var route: AskRouteChoice {
        switch brain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "codex": .codex
        case "claude": .claude
        case "openai", "anthropic", "compatible", "openai-compatible", "router", "openrouter":
            .apiKey
        case "local", "local-server": .local
        default: .notSet
        }
    }

    /// The engine the Voice picker selects.
    var engineKind: SpeechEngineKind {
        SpeechEngineFactory.kind(for: currentAsk)
    }

    var currentAsk: AskConfig {
        AskConfig(
            enabled: true,
            brain: brain,
            model: model,
            talkKey: talkKey,
            wholeMac: wholeMac,
            showSteps: showSteps,
            onboarded: true,
            baseURL: baseURL,
            thinking: thinking,
            voiceEngine: voiceEngine,
            voiceLanguage: voiceLanguage,
            voiceServerURL: voiceServerURL,
            speakReplies: speakReplies,
            liveEnabled: liveEnabled,
            liveProvider: liveProvider,
            liveModel: liveModel,
            answerTextSize: answerTextSize,
            companionColor: companionColor,
            companionSpeed: companionSpeed,
            bubbleDwell: bubbleDwell
        )
    }

    func attach(url: URL, config: AppConfig) {
        guard !attached else { return }
        attached = true
        self.url = url
        apply(config)
    }

    func apply(_ config: AppConfig) {
        let ask = config.ask
        brain = ask.brain
        model = ask.model
        talkKey = ask.talkKey
        wholeMac = ask.wholeMac
        showSteps = ask.showSteps
        baseURL = ask.baseURL
        thinking = ask.thinking
        voiceEngine = ask.voiceEngine
        voiceLanguage = ask.voiceLanguage
        voiceServerURL = ask.voiceServerURL
        speakReplies = ask.speakReplies
        liveEnabled = ask.liveEnabled
        liveProvider = ask.liveProvider
        liveModel = ask.liveModel
        answerTextSize = ask.answerTextSize
        companionColor = ask.companionColor
        companionSpeed = ask.companionSpeed
        bubbleDwell = ask.bubbleDwell
        if let provider = AskAPIProvider.allCases.first(where: { $0.rawValue == ask.brain }) {
            apiProvider = provider
        }
        thinkingFast = ask.thinking.lowercased() == "fast"
        refreshEnvironment()
        Task { await refreshSignIn() }
        Task { await loadModels() }
    }

    /// Re-reads the file so an external edit reaches the pane.
    func reload() {
        let target = url
        Task { @MainActor [weak self] in
            let config = await Task.detached { AskConfigBridge.load(at: target) }.value
            self?.apply(config)
        }
    }

    private func refreshEnvironment() {
        codexPath = AskBinaryFinder.locate("codex")
        if let binding = try? ShortcutBinding.parse(talkKey), binding.isValid {
            if let clash = AskTalkKeyClash.match(binding: binding) {
                talkKeyNote = "\(binding.display) is already used by macOS for \"\(clash)\". Choose another key."
            } else {
                talkKeyNote = nil
            }
        } else {
            talkKeyNote = "This is not a valid key chord."
        }
        Task { @MainActor [weak self] in
            let stored = await Task.detached {
                (try? AskKeychain.read(provider: SpeechKeychainKey.account)) ?? ""
            }.value
            if stored.isEmpty { self?.speechKeyState = .idle }
        }
    }

    // MARK: - Writes

    private func write(_ edits: [ConfigEdit], note: String? = nil) {
        guard !edits.isEmpty else { return }
        let target = url
        writer.write(edits, to: target) { [weak self] result in
            Task { @MainActor in
                switch result {
                case .success:
                    AgentWindowRegistry.shared.reloadConfiguration()
                    if let note {
                        self?.savedNote = note
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .seconds(2))
                            if self?.savedNote == note { self?.savedNote = nil }
                        }
                    }
                case .failure(let error):
                    self?.error = error.description
                }
            }
        }
    }

    func commitRoute(_ choice: AskRouteChoice) {
        switch choice {
        case .notSet:
            break
        case .codex:
            brain = "codex"
            write([.string("ask.brain", "codex")])
        case .claude:
            brain = "claude"
            write([.string("ask.brain", "claude")])
        case .apiKey:
            brain = apiProvider.rawValue
            write([.string("ask.brain", apiProvider.rawValue)])
        case .local:
            brain = "local"
            write([.string("ask.brain", "local")])
        }
        Task { await loadModels() }
    }

    func commitAPIProvider(_ provider: AskAPIProvider) {
        apiProvider = provider
        keyState = .idle
        if route == .apiKey {
            brain = provider.rawValue
            write([.string("ask.brain", provider.rawValue)])
        }
        Task { await loadModels() }
    }

    func commitBaseURL() {
        let value = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        baseURL = value
        write([.string("ask.baseURL", value)])
    }

    func commitModel() {
        write([.string("ask.model", model)])
    }

    func commitThinking(_ fast: Bool) {
        thinkingFast = fast
        thinking = fast ? "fast" : "balanced"
        write([.string("ask.thinking", thinking)])
    }

    func commitTalkKey(_ binding: ShortcutBinding?) {
        talkKey = binding?.description ?? "none"
        refreshEnvironment()
        if let binding, binding.isValid {
            write([.string("ask.talkKey", binding.description)])
        }
    }

    func commitVoiceEngine(_ kind: SpeechEngineKind) {
        let value: String
        switch kind {
        case .apple: value = ""
        case .local: value = "local"
        case .cloud: value = "cloud"
        }
        voiceEngine = value
        write([.string("ask.voice.engine", value)])
    }

    func commitVoiceLanguage() {
        let value = voiceLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        voiceLanguage = value
        write([.string("ask.voice.language", value)])
    }

    func commitVoiceServerURL() {
        let value = voiceServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        voiceServerURL = value
        write([.string("ask.voice.serverURL", value)])
    }

    func commitSpeakReplies() {
        write([.boolean("ask.speakReplies", speakReplies)])
    }

    func commitWholeMac() {
        write([.string("ask.wholeMac", wholeMac.rawValue)])
        if wholeMac != .off {
            Task { await permissions.requestMissingIfEnabled(wholeMac: true) }
            AskPanelController.shared.showPermissionsCardIfNeeded()
        }
    }

    func commitShowSteps() {
        write([.boolean("ask.showSteps", showSteps)])
    }

    func commitLiveEnabled() {
        write([.boolean("ask.live.enabled", liveEnabled)])
    }

    func commitLiveProvider() {
        let value = liveProvider.trimmingCharacters(in: .whitespacesAndNewlines)
        liveProvider = value
        write([.string("ask.live.provider", value)])
    }

    func commitLiveModel() {
        let value = liveModel.trimmingCharacters(in: .whitespacesAndNewlines)
        liveModel = value
        write([.string("ask.live.model", value)])
    }

    func commitAnswerTextSize() {
        write([.string("ask.answer.textSize", answerTextSize)])
    }

    func commitCompanionColor() {
        write([.string("ask.companion.color", companionColor)])
    }

    func commitCompanionSpeed() {
        write([.string("ask.companion.speed", companionSpeed)])
    }

    func commitBubbleDwell() {
        write([.number("ask.bubble.dwell", bubbleDwell)])
    }

    // MARK: - Key tests and models

    /// Tests the API key through the provider's own model list, after saving
    /// it in the Keychain. The provider never receives the key anywhere else.
    func testKey() {
        let provider = apiProvider
        let account = BrainProviderFactory.keychainAccount(for: provider.rawValue) ?? provider.rawValue
        let typed = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty {
            do {
                try AskKeychain.save(typed, provider: account)
                keyDraft = ""
            } catch {
                keyState = .failed("The key could not be saved to the Keychain.")
                return
            }
        }
        guard let stored = try? AskKeychain.read(provider: account), !stored.isEmpty else {
            keyState = .failed("Enter a key first.")
            return
        }
        let key = stored
        let route = provider.rawValue
        keyState = .testing
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor [weak self] in
            do {
                let listed = try await BrainProviderFactory.listModels(
                    route: route,
                    baseURL: base,
                    apiKey: key
                )
                self?.models = listed
                self?.modelsNote = listed.isEmpty ? "The server listed no models." : nil
                self?.keyState = .ok
                self?.error = nil
                if let self, self.route == .apiKey {
                    self.brain = route
                    self.write([.string("ask.brain", route)])
                }
            } catch {
                self?.keyState = .failed(Self.describe(error))
            }
        }
    }

    /// Tests a local server, which needs no key. Loopback only.
    func testLocalServer() {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        keyState = .testing
        Task { @MainActor [weak self] in
            do {
                let listed = try await BrainProviderFactory.listModels(
                    route: "local",
                    baseURL: base,
                    apiKey: nil
                )
                self?.models = listed
                self?.modelsNote = listed.isEmpty ? "The server listed no models." : nil
                self?.keyState = .ok
                self?.error = nil
            } catch {
                self?.keyState = .failed(Self.describe(error))
            }
        }
    }

    /// Lists the provider's models. Codex's models come from the signed-in
    /// Codex session; until it reports, the configured model stays the only
    /// choice, never a hardcoded one.
    func loadModels() async {
        switch route {
        case .apiKey:
            guard let account = BrainProviderFactory.keychainAccount(for: apiProvider.rawValue),
                  let stored = try? AskKeychain.read(provider: account),
                  !stored.isEmpty
            else {
                models = []
                return
            }
            let key = stored
            modelsLoading = true
            defer { modelsLoading = false }
            do {
                models = try await BrainProviderFactory.listModels(
                    route: apiProvider.rawValue,
                    baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                    apiKey: key
                )
                modelsNote = models.isEmpty ? "The provider listed no models." : nil
            } catch {
                modelsNote = Self.describe(error)
            }
        case .local:
            modelsLoading = true
            defer { modelsLoading = false }
            do {
                models = try await BrainProviderFactory.listModels(
                    route: "local",
                    baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                    apiKey: nil
                )
                modelsNote = models.isEmpty ? "The server listed no models." : nil
            } catch {
                models = []
                modelsNote = Self.describe(error)
            }
        case .codex, .claude, .notSet:
            let current = model.trimmingCharacters(in: .whitespacesAndNewlines)
            models = current.isEmpty ? [] : [BrainModel(id: current, displayName: current)]
        }
    }

    /// Called by the Codex route when P20.3's `account/read` reports.
    func updateSignIn(_ state: CodexSignInState) {
        signIn = state
    }

    func refreshSignIn() async {
        guard route == .codex else { return }
        AskBrainSessionState.shared.refresh()
        signIn = AskBrainSessionState.shared.codexSignIn
    }

    func openCodexLogin(_ command: String) {
        if let delegate = NSApp.delegate as? AppDelegate {
            delegate.runInNewPane(command)
        }
    }

    func saveSpeechKey() {
        let key = speechKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            speechKeyState = .failed("Enter a key first.")
            return
        }
        if let url = try? SpeechEndpoint.url(voiceServerURL, loopbackOnly: false),
           !SpeechEndpoint.isLoopback(url.host ?? "")
        {
            speechKeyState = .testing
            Task { @MainActor [weak self] in
                do {
                    try await Task.detached {
                        try AskKeychain.save(key, provider: SpeechKeychainKey.account)
                    }.value
                    self?.speechKeyDraft = ""
                    self?.speechKeyState = .ok
                } catch {
                    self?.speechKeyState = .failed("The key could not be saved to the Keychain.")
                }
            }
            return
        }
        speechKeyState = .failed("Enter an https:// speech server URL first.")
    }

    func saveLiveKey() {
        let key = liveKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            liveKeyState = .failed("Enter a key first.")
            return
        }
        liveKeyState = .testing
        Task { @MainActor [weak self] in
            do {
                try await Task.detached {
                    try AskKeychain.save(key, provider: "live")
                }.value
                self?.liveKeyDraft = ""
                self?.liveKeyState = .ok
            } catch {
                self?.liveKeyState = .failed("The key could not be saved to the Keychain.")
            }
        }
    }

    static func describe(_ error: Error) -> String {
        if let provider = error as? BrainProviderError {
            switch provider {
            case .invalidURL: return "The URL is not valid for this provider."
            case .insecureURL: return "Use an https:// URL, or http:// on loopback only."
            case .redirectRefused: return "The server tried to redirect to another host."
            case .missingModel: return "Choose a model first."
            case .missingKey: return "Enter a key first."
            case .unauthorized: return "The key was refused (401)."
            case .http(let status, let message):
                return message.isEmpty ? "The server answered \(status)." : "The server answered \(status): \(message)"
            case .invalidResponse: return "The server's reply was not understood."
            case .incompleteStream: return "The connection ended before the reply finished."
            case .modelError(let message): return message
            case .transport(let message): return "The server could not be reached: \(message)"
            case .cancelled: return "The test was cancelled."
            }
        }
        if let speech = error as? SpeechEngineError { return speech.description }
        return error.localizedDescription
    }
}

/// The known Codex sign-in state, updated when P20.3's relay reads
/// `account/read`. The Settings Brain row reads it; tests set it directly.
@MainActor
public final class AskBrainSessionState {
    public static let shared = AskBrainSessionState()

    public private(set) var codexSignIn: CodexSignInState = .unknown

    public init() {}

    public func updateCodexSignIn(_ state: CodexSignInState) {
        codexSignIn = state
    }

    /// P20.5 attaches the live brain here; until then the state stays unknown.
    public var refreshCodexSignIn: @MainActor () -> Void = {}

    func refresh() {
        refreshCodexSignIn()
    }
}

/// The pane's section with its footer written before its content, matching
/// the kit's grouped card.
private struct AskSection<Content: View, Footer: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    init(_ title: String, footer: @escaping () -> Footer, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
        self.footer = footer()
    }

    init(title: String, footer: @escaping () -> Footer, @ViewBuilder content: () -> Content) {
        self.init(title, footer: footer, content: content)
    }

    var body: some View {
        SettingsSection(title, content: { content }, footer: { footer })
    }
}

/// Settings › Ask daVinci: Brain, Voice, Live, Other apps, On screen, what
/// leaves this Mac, and the detected paths.
struct AskPane: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var ask = AskSettingsModel()
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case baseURL
        case voiceLanguage
        case voiceServerURL
        case liveProvider
        case liveModel
    }

    var body: some View {
        SettingsForm(model: model) {
            brainSection
            voiceSection
            LiveSettingsGroup(model: model)
            otherAppsSection
            onScreenSection
            privacySection
            pathsSection
            if let error = ask.error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
        }
        .task {
            ask.attach(url: model.fileURL, config: model.config)
            ask.permissions.refresh()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
            ask.reload()
            ask.permissions.refresh()
        }
        .onChange(of: focus) { previous, _ in
            switch previous {
            case .baseURL: ask.commitBaseURL()
            case .voiceLanguage: ask.commitVoiceLanguage()
            case .voiceServerURL: ask.commitVoiceServerURL()
            case .liveProvider: ask.commitLiveProvider()
            case .liveModel: ask.commitLiveModel()
            case nil: break
            }
        }
        .sheet(isPresented: $ask.showsModelSheet) {
            AskModelPickerSheet(ask: ask)
        }
    }

    // MARK: - Brain

    private var brainSection: some View {
        AskSection(
            "Brain",
            footer: {
                SettingsFooterNote(
                    "Requests that aren't instant commands go to the route you choose. Keys live in this Mac's Keychain, never in config.toml."
                )
            }
        ) {
            SettingsControlRow(
                title: "Route",
                detail: "Where requests that need a model go."
            ) {
                Picker("Route", selection: Binding(
                    get: { ask.route },
                    set: { ask.commitRoute($0) }
                )) {
                    ForEach(AskRouteChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            switch ask.route {
            case .notSet:
                SettingsRowLabel(
                    "No route yet",
                    detail: "Instant commands still run on this Mac. Pick a route for everything else."
                )
            case .codex:
                codexRows
            case .claude:
                SettingsRowLabel(
                    "Claude Code",
                    detail: "Ask dictates its request into your own Claude Code session. Sign in there; daVinci never sees the session."
                )
                SettingsControlRow(title: "Open Claude Code") {
                    Button("Open Claude Code") {
                        ask.openCodexLogin("claude")
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                }
            case .apiKey:
                apiKeyRows
            case .local:
                localRows
            }

            if ask.route != .notSet {
                modelRows
                thinkingRow
            }
        }
    }

    @ViewBuilder
    private var codexRows: some View {
        SettingsControlRow(
            title: "Sign-in status",
            detail: codexStatusText
        ) {
            HStack(spacing: DesignTokens.Space.s) {
                Button("Sign in") { ask.openCodexLogin("codex login") }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .accessibilityLabel("Sign in to Codex in a new pane")
                Button("Sign out") { ask.openCodexLogin("codex logout") }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .accessibilityLabel("Sign out of Codex in a new pane")
            }
        }
        SettingsRowLabel(
            "Sign in opens a pane running codex login",
            detail: "Status comes from Codex's account/read; daVinci never reads or stores the token."
        )
    }

    private var codexStatusText: String {
        switch ask.signIn {
        case .signedIn(let plan):
            if let plan, !plan.isEmpty { return "Signed in with your \(plan) plan." }
            return "Signed in."
        case .signedOut:
            return "Not signed in."
        case .unknown:
            return ask.codexPath == nil
                ? "Codex was not found on this Mac."
                : "Sign in to check your plan."
        }
    }

    @ViewBuilder
    private var apiKeyRows: some View {
        SettingsControlRow(title: "Provider", detail: "The service that holds your key.") {
            Picker("Provider", selection: Binding(
                get: { ask.apiProvider },
                set: { ask.commitAPIProvider($0) }
            )) {
                ForEach(AskAPIProvider.allCases) { provider in
                    Text(provider.title).tag(provider)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
        }
        SettingsControlRow(
            title: "Base URL",
            detail: "Optional for OpenAI and Anthropic. Required for an OpenAI-compatible server; plain http only on loopback."
        ) {
            TextField("https://…", text: $ask.baseURL)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .baseURL)
                .onSubmit { ask.commitBaseURL(); Task { await ask.loadModels() } }
                .frame(minWidth: 220)
                .accessibilityLabel("Base URL")
        }
        SettingsControlRow(title: "API key", detail: "Stored for this provider in the Keychain.") {
            HStack(spacing: DesignTokens.Space.s) {
                SecureField("API key", text: $ask.keyDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 150)
                    .accessibilityLabel("API key")
                keyStatusView(ask.keyState)
                Button(ask.keyState == .testing ? "Testing…" : "Test") {
                    ask.testKey()
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .disabled(ask.keyState == .testing)
                .accessibilityLabel("Test the API key")
            }
        }
    }

    @ViewBuilder
    private var localRows: some View {
        SettingsControlRow(
            title: "Base URL",
            detail: "A local model server on 127.0.0.1 or localhost, for example an OpenAI-compatible chat server."
        ) {
            HStack(spacing: DesignTokens.Space.s) {
                TextField("http://127.0.0.1:…", text: $ask.baseURL)
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .baseURL)
                    .onSubmit { ask.commitBaseURL(); ask.testLocalServer() }
                    .frame(minWidth: 190)
                    .accessibilityLabel("Local server base URL")
                keyStatusView(ask.keyState)
                Button(ask.keyState == .testing ? "Testing…" : "Test") {
                    ask.commitBaseURL()
                    ask.testLocalServer()
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .disabled(ask.keyState == .testing)
                .accessibilityLabel("Test the local server")
            }
        }
    }

    @ViewBuilder
    private var modelRows: some View {
        SettingsControlRow(
            title: "Model",
            detail: ask.modelsNote ?? "Filled from the provider's own model list."
        ) {
            HStack(spacing: DesignTokens.Space.s) {
                if ask.modelsLoading {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Loading models")
                }
                Picker("Model", selection: Binding(
                    get: { ask.model },
                    set: { ask.model = $0; ask.commitModel() }
                )) {
                    if ask.model.isEmpty {
                        Text("Choose a model").tag("")
                    }
                    ForEach(modelChoices, id: \.id) { entry in
                        Text(entry.displayName).tag(entry.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                if ask.models.count > 8 {
                    Button("All Models…") { ask.showsModelSheet = true }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .accessibilityLabel("Search all models")
                }
            }
        }
    }

    private var modelChoices: [BrainModel] {
        if ask.models.contains(where: { $0.id == ask.model }) || ask.model.isEmpty {
            return ask.models
        }
        return [BrainModel(id: ask.model, displayName: ask.model)] + ask.models
    }

    private var thinkingRow: some View {
        SettingsControlRow(title: "Thinking", detail: "How hard the brain works before its first step.") {
            Picker("Thinking", selection: Binding(
                get: { ask.thinking.lowercased() == "fast" ? "fast" : "balanced" },
                set: { ask.commitThinking($0 == "fast") }
            )) {
                Text("Fast").tag("fast")
                Text("Balanced").tag("balanced")
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
    }

    @ViewBuilder
    private func keyStatusView(_ state: AskSettingsModel.KeyState) -> some View {
        switch state {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Testing")
        case .ok:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityLabel("Key works")
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
                .frame(maxWidth: 180, alignment: .trailing)
                .accessibilityLabel("Key test failed: \(message)")
        }
    }

    // MARK: - Voice

    private var voiceSection: some View {
        let kind = ask.engineKind
        return AskSection(
            "Voice",
            footer: {
                SettingsFooterNote(
                    kind.note + " The microphone is open only while the talk key is held."
                )
            }
        ) {
            SettingsControlRow(
                title: "Talk key",
                detail: ask.talkKeyNote ?? "Hold to talk, tap to type. Works from any app."
            ) {
                ShortcutRecorder(
                    title: "Talk key",
                    binding: try? ShortcutBinding.parse(ask.talkKey),
                    onChange: { ask.commitTalkKey($0) }
                )
                .frame(
                    width: DesignTokens.SettingsShortcuts.recorderWidth,
                    height: DesignTokens.SettingsShortcuts.recorderHeight,
                    alignment: .trailing
                )
            }
            SettingsControlRow(
                title: "Speech engine",
                detail: kind.note
            ) {
                Picker("Speech engine", selection: Binding(
                    get: { ask.engineKind },
                    set: { ask.commitVoiceEngine($0) }
                )) {
                    ForEach(SpeechEngineKind.allCases, id: \.self) { engine in
                        Text(engine == .cloud ? "\(engine.title) — your voice leaves this Mac" : engine.title)
                            .tag(engine)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            if kind != .apple {
                SettingsControlRow(
                    title: "Language",
                    detail: "BCP 47 language such as en-US. Empty uses this Mac's language."
                ) {
                    TextField("en-US", text: $ask.voiceLanguage)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .voiceLanguage)
                        .onSubmit { ask.commitVoiceLanguage() }
                        .frame(width: 140)
                        .accessibilityLabel("Speech language")
                }
                SettingsControlRow(
                    title: "Server URL",
                    detail: kind == .local
                        ? "An OpenAI-compatible /v1/audio/transcriptions server on loopback. No key."
                        : "An https:// OpenAI-compatible /v1/audio/transcriptions endpoint."
                ) {
                    TextField(
                        kind == .local ? "http://127.0.0.1:…" : "https://…",
                        text: $ask.voiceServerURL
                    )
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .voiceServerURL)
                    .onSubmit { ask.commitVoiceServerURL() }
                    .frame(minWidth: 220)
                    .accessibilityLabel("Speech server URL")
                }
            }
            if kind == .cloud {
                SettingsControlRow(
                    title: "Speech key",
                    detail: "Kept in the Keychain. Your voice leaves this Mac for the server above."
                ) {
                    HStack(spacing: DesignTokens.Space.s) {
                        SecureField("Speech key", text: $ask.speechKeyDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 150)
                            .accessibilityLabel("Cloud speech key")
                        keyStatusView(ask.speechKeyState)
                        Button("Save") { ask.saveSpeechKey() }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .accessibilityLabel("Save the speech key")
                    }
                }
            }
            SettingsToggleRow(
                isOn: Binding(
                    get: { ask.speakReplies },
                    set: { ask.speakReplies = $0; ask.commitSpeakReplies() }
                ),
                title: "Speak replies",
                detail: "Say answers aloud with the system voice."
            )
        }
    }

    // MARK: - Live

    private var liveSection: some View {
        AskSection(
            "Live",
            footer: {
                SettingsFooterNote("While Live is on, your voice and screen go to the provider you choose here.")
            }
        ) {
            SettingsToggleRow(
                isOn: Binding(
                    get: { ask.liveEnabled },
                    set: { ask.liveEnabled = $0; ask.commitLiveEnabled() }
                ),
                title: "Live mode",
                detail: "A realtime model hears you and sees the screen while it acts."
            )
            SettingsControlRow(title: "Provider", detail: "Realtime provider.") {
                TextField("Provider", text: Binding(
                    get: { ask.liveProvider },
                    set: { ask.liveProvider = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .liveProvider)
                .onSubmit { ask.commitLiveProvider() }
                .frame(width: 140)
                .accessibilityLabel("Live provider")
            }
            SettingsControlRow(title: "Model", detail: "Model the provider lists.") {
                TextField("Model", text: Binding(
                    get: { ask.liveModel },
                    set: { ask.liveModel = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .liveModel)
                .onSubmit { ask.commitLiveModel() }
                .frame(width: 180)
                .accessibilityLabel("Live model")
            }
            SettingsControlRow(
                title: "Live key",
                detail: "Stored in the Keychain for Live mode."
            ) {
                HStack(spacing: DesignTokens.Space.s) {
                    SecureField("Live key", text: $ask.liveKeyDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 150)
                        .accessibilityLabel("Live key")
                    keyStatusView(ask.liveKeyState)
                    Button("Save") { ask.saveLiveKey() }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
            }
        }
    }

    // MARK: - Other apps

    private var otherAppsSection: some View {
        AskSection(
            title: "Other apps",
            footer: {
                SettingsFooterNote(
                    "Off keeps Ask inside daVinci. Background sends keys and clicks to the target app only. Drive moves the real pointer and is off until you allow it."
                )
            }
        ) {
            SettingsControlRow(
                title: "Reach",
                detail: "How far Ask may act outside daVinci."
            ) {
                SettingsSegmentedControl(
                    titles: ["Off", "Background", "Drive"],
                    symbols: [],
                    selectedIndex: Binding(
                        get: { AskWholeMacMode.allCases.firstIndex(of: ask.wholeMac) ?? 0 },
                        set: { index in
                            guard AskWholeMacMode.allCases.indices.contains(index) else { return }
                            ask.wholeMac = AskWholeMacMode.allCases[index]
                            ask.commitWholeMac()
                        }
                    )
                )
                .accessibilityLabel("Other apps")
            }
            MacPermissionsView(model: ask.permissions)
        }
    }

    // MARK: - On screen

    private var onScreenSection: some View {
        AskSection(
            "On screen",
            footer: {
                SettingsFooterNote("These shape the companion's bubble, the answer cards and the step list.")
            }
        ) {
            SettingsControlRow(title: "Answer text size", detail: "Scales Markdown answer cards.") {
                Picker("Answer text size", selection: Binding(
                    get: { ask.answerTextSize.isEmpty ? "regular" : ask.answerTextSize },
                    set: { ask.answerTextSize = $0; ask.commitAnswerTextSize() }
                )) {
                    Text("Small").tag("small")
                    Text("Regular").tag("regular")
                    Text("Large").tag("large")
                    Text("Extra Large").tag("xlarge")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            SettingsControlRow(title: "Pointer colour", detail: "The companion pointer's system colour.") {
                Picker("Pointer colour", selection: Binding(
                    get: { ask.companionColor.isEmpty ? SurfaceColorNames.accent : ask.companionColor },
                    set: { ask.companionColor = $0 == SurfaceColorNames.accent ? "" : $0; ask.commitCompanionColor() }
                )) {
                    Text("Accent").tag(SurfaceColorNames.accent)
                    ForEach(SurfaceColorNames.names.filter { $0 != SurfaceColorNames.accent }, id: \.self) { name in
                        Text(name.capitalized).tag(name)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            SettingsControlRow(
                title: "Bubble time",
                detail: String(format: "Adds %.1f s to a bubble's hold.", ask.bubbleDwell)
            ) {
                Slider(
                    value: Binding(
                        get: { ask.bubbleDwell },
                        set: { ask.bubbleDwell = $0 }
                    ),
                    in: 0...10,
                    step: 0.5,
                    onEditingChanged: { editing in
                        if !editing { ask.commitBubbleDwell() }
                    }
                )
                .frame(width: 180)
                .accessibilityLabel("Bubble time")
            }
            SettingsControlRow(title: "Companion speed", detail: "How fast the pointer flies to its target.") {
                Picker("Companion speed", selection: Binding(
                    get: { ask.companionSpeed.isEmpty ? "normal" : ask.companionSpeed },
                    set: { ask.companionSpeed = $0; ask.commitCompanionSpeed() }
                )) {
                    Text("Fast").tag("fast")
                    Text("Normal").tag("normal")
                    Text("Off").tag("off")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            SettingsToggleRow(
                isOn: Binding(
                    get: { ask.showSteps },
                    set: { ask.showSteps = $0; ask.commitShowSteps() }
                ),
                title: "Show steps",
                detail: "Show each step beside the companion's bubble instead of only in the status item menu."
            )
        }
    }

    // MARK: - Privacy

    private var privacySection: some View {
        AskSection(
            "What leaves this Mac",
            footer: {
                SettingsFooterNote("Generated from your current choices. daVinci itself sends nothing and has no account.")
            }
        ) {
            SettingsRowLabel(privacySummary)
        }
    }

    private var privacySummary: String {
        var lines: [String] = []
        switch ask.route {
        case .notSet:
            lines.append("Requests that need a model have no route yet, so nothing is sent.")
        case .codex:
            lines.append("Requests go to your ChatGPT plan through your signed-in Codex.")
        case .claude:
            lines.append("Requests are dictated into your own Claude Code session.")
        case .apiKey:
            if ask.apiProvider == .compatible {
                let host = URL(string: ask.baseURL)?.host ?? "the server you name"
                lines.append("Requests and keys go to \(host).")
            } else if ask.apiProvider == .anthropic {
                lines.append("Requests go to Anthropic with your key.")
            } else {
                lines.append("Requests go to OpenAI with your key.")
            }
        case .local:
            let target = URL(string: ask.baseURL)?.host ?? "the local server you name"
            lines.append("Requests go only to \(target) on this Mac.")
        }
        switch ask.engineKind {
        case .apple:
            lines.append("Voice is recognized on this Mac.")
        case .local:
            let host = URL(string: ask.voiceServerURL)?.host ?? "the loopback server you name"
            lines.append("Voice goes only to \(host).")
        case .cloud:
            let host = URL(string: ask.voiceServerURL)?.host ?? "the server you name"
            lines.append("Your voice leaves this Mac for \(host).")
        }
        lines.append(ask.speakReplies
            ? "Replies are spoken by the system voice on this Mac."
            : "Replies are not spoken.")
        switch ask.wholeMac {
        case .off:
            lines.append("Other apps are not touched.")
        case .background:
            lines.append("Keys and clicks go to the target app in the background.")
        case .drive:
            lines.append("The real pointer and keyboard can be driven while you watch.")
        }
        if ask.liveEnabled {
            let provider = ask.liveProvider.isEmpty ? "the Live provider you name" : ask.liveProvider
            lines.append("Live sends your voice and screen to \(provider).")
        } else {
            lines.append("Live mode is off.")
        }
        return lines.joined(separator: " ")
    }

    // MARK: - Paths

    private var pathsSection: some View {
        AskSection(
            "Paths",
            footer: {
                SettingsFooterNote(
                    "Read from this Mac at open time. Paths are found automatically; daVinci stores no path setting."
                )
            }
        ) {
            SettingsPathRow(
                title: "Codex",
                path: ask.codexPath ?? "Not found",
                copyLabel: "Copy the Codex path",
                alignsCopyTrailing: true
            )
            SettingsPathRow(
                title: "Local speech server",
                path: localSpeechServerPath,
                copyLabel: "Copy the local speech server path",
                alignsCopyTrailing: true
            )
        }
    }

    private var localSpeechServerPath: String {
        AskBinaryFinder.locate("whisper-server")
            ?? AskBinaryFinder.locate("whisper-cli")
            ?? "Not found"
    }
}

// MARK: - Model sheet

/// The searchable model list: `NSSearchField` over an `NSTableView` in a
/// native sheet, used when the provider lists more than eight models.
private struct AskModelPickerSheet: View {
    @ObservedObject var ask: AskSettingsModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [BrainModel] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return ask.models }
        return ask.models.filter {
            $0.id.localizedCaseInsensitiveContains(needle)
                || $0.displayName.localizedCaseInsensitiveContains(needle)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.l) {
            Text("Choose a model")
                .font(.headline)
            AskSearchField(text: $query, placeholder: "Search models")
                .frame(height: DesignTokens.Settings.searchFieldHeight)
            AskModelTable(models: filtered, selection: ask.model) { id in
                ask.model = id
                ask.commitModel()
                dismiss()
            }
            .frame(minHeight: DesignTokens.Ask.modelSheetHeight)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(DesignTokens.Ask.cardPadding)
        .frame(width: DesignTokens.Ask.modelSheetWidth)
    }
}

private struct AskSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = placeholder
        field.controlSize = .large
        field.font = DesignTokens.Font.body
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.setAccessibilityLabel(placeholder)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        @objc func changed(_ sender: NSSearchField) {
            text.wrappedValue = sender.stringValue
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

private struct AskModelTable: NSViewRepresentable {
    let models: [BrainModel]
    let selection: String
    let onSelect: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let table = NSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("model"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = DesignTokens.Height.modalRow
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .regular
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.activated(_:))
        table.setAccessibilityLabel("Models")
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        context.coordinator.table = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(models: models, selection: selection, onSelect: onSelect)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var table: NSTableView?
        private var models: [BrainModel] = []
        private var selection = ""
        private var onSelect: (String) -> Void = { _ in }

        init(_ parent: AskModelTable) {
            models = parent.models
            selection = parent.selection
            onSelect = parent.onSelect
        }

        func update(models: [BrainModel], selection: String, onSelect: @escaping (String) -> Void) {
            self.models = models
            self.selection = selection
            self.onSelect = onSelect
            table?.reloadData()
            if let index = models.firstIndex(where: { $0.id == selection }) {
                table?.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                table?.scrollRowToVisible(index)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { models.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let identifier = NSUserInterfaceItemIdentifier("ask.model.row")
            let cell: NSTableCellView
            if let reused = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView {
                cell = reused
            } else {
                cell = NSTableCellView()
                cell.identifier = identifier
                let label = NSTextField(labelWithString: "")
                label.font = DesignTokens.Font.body
                label.translatesAutoresizingMaskIntoConstraints = false
                label.lineBreakMode = .byTruncatingTail
                cell.addSubview(label)
                cell.textField = label
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: DesignTokens.Space.s),
                    label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -DesignTokens.Space.s),
                    label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            }
            guard models.indices.contains(row) else { return cell }
            let model = models[row]
            cell.textField?.stringValue = model.displayName
            cell.textField?.setAccessibilityLabel(model.displayName)
            cell.toolTip = model.id
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table, table.clickedRow >= 0, models.indices.contains(table.clickedRow) else {
                return
            }
            onSelect(models[table.clickedRow].id)
        }

        @objc func activated(_ sender: Any?) {
            guard let table, models.indices.contains(table.clickedRow) else { return }
            onSelect(models[table.clickedRow].id)
        }
    }
}
