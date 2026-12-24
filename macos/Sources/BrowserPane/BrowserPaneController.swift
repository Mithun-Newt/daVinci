import AppKit

/// The part of a browser pane the workspace saves and restores.
///
/// A browser pane's live page belongs to WebKit, but its URL and zoom are
/// enough to reopen it after a move, a window restore or an undo-close.
public struct BrowserPaneState: Equatable, Sendable {
    public var url: URL?
    public var zoom: Double
    public var profileSelection: BrowserProfileSelection

    public init(url: URL?, zoom: Double = 1.0, profileSelection: BrowserProfileSelection = .shared) {
        self.url = url
        self.zoom = BrowserZoom.clamped(zoom)
        self.profileSelection = profileSelection
    }
}

/// Owns one browser pane: its page, address, find bar, zoom and crash state.
///
/// The controller is deliberately independent of the workspace split model.
/// A `BrowserPaneView` can be placed in a split like a terminal view, moved to
/// another container without rebuilding the page, and restored from
/// `BrowserPaneState`. Undo and split commands belong to P10; the pane offers
/// the state and the stable view they need.
@MainActor
public final class BrowserPaneController {
    public let page: BrowserPage
    public let view: BrowserPaneView
    public private(set) var profileSelection: BrowserProfileSelection

    public private(set) var failure: BrowserPaneFailure = .none
    public private(set) var zoom: Double = 1.0
    public private(set) var isFindVisible = false
    public private(set) var lastRejectedAddress: String?
    public private(set) var isLimitsNoticeVisible = true
    public private(set) var lastAuthenticationChallenge: BrowserHTTPAuthChallenge?

    public let downloads: BrowserDownloadsModel
    public let downloadHandler: BrowserDownloadHandler
    public let profile: BrowserRecordProfile
    public let historyStore: BrowserHistoryStore?

    /// Whether the workspace is showing this pane. Retries run only while it is
    /// visible; hiding cancels the timer and showing resumes immediately.
    public var isVisible: Bool = true {
        didSet {
            guard isVisible != oldValue else { return }
            if isVisible {
                resumeRetryIfNeeded()
            } else {
                cancelRetryTimer()
            }
        }
    }

    /// True while a loopback load is waiting for the server to return.
    public var isRetrying: Bool {
        retryURL != nil
    }

    public var openExternal: (URL) -> Bool
    public var revealInFinder: ([URL]) -> Bool
    public var onURLChange: ((URL?) -> Void)?
    public var onOpenInNewTab: ((URL) -> Bool)?
    public var authenticationPresenter:
        ((BrowserHTTPAuthChallenge, @escaping @MainActor @Sendable (BrowserHTTPAuthDecision) -> Void) -> Void)?

    private let reloadPolicy: BrowserReloadPolicy
    private let reloadScheduler: BrowserReloadScheduling
    private var lastURL: URL?
    private var retryURL: URL?
    private var retryAttempt = 0
    private var retryTimer: BrowserReloadTimer?

    public init(
        page: BrowserPage = WebKitBrowserPage(),
        profileSelection: BrowserProfileSelection = .shared,
        view: BrowserPaneView = BrowserPaneView(),
        openExternal: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
        reloadPolicy: BrowserReloadPolicy = .standard,
        reloadScheduler: BrowserReloadScheduling = RunLoopReloadScheduler(),
        revealInFinder: @escaping ([URL]) -> Bool = { urls in
            guard !urls.isEmpty else { return false }
            NSWorkspace.shared.activateFileViewerSelecting(urls)
            return true
        },
        downloads: BrowserDownloadsModel = BrowserDownloadsModel(),
        profile: BrowserRecordProfile = .privatePane,
        historyStore: BrowserHistoryStore? = nil
    ) {
        self.page = page
        self.profileSelection = profileSelection
        page.setProfileSelection(profileSelection)
        self.view = view
        self.openExternal = openExternal
        self.reloadPolicy = reloadPolicy
        self.reloadScheduler = reloadScheduler
        self.revealInFinder = revealInFinder
        self.downloads = downloads
        self.downloadHandler = BrowserDownloadHandler(model: downloads)
        self.profile = profile
        self.historyStore = (profile.isPrivate || profileSelection.isPrivate || historyStore?.profile.isPrivate == true) ? nil : historyStore

        page.view.frame = view.contentContainer.bounds
        page.view.autoresizingMask = [.width, .height]
        view.contentContainer.addSubview(page.view, positioned: .below, relativeTo: view.failureOverlay)
        view.failureOverlay.onReload = { [weak self] in
            self?.reloadAfterFailure()
        }
        page.onStateChange = { [weak self] in
            self?.refresh()
        }
        page.onProcessTerminated = { [weak self] in
            self?.handleProcessTermination()
        }
        page.onNavigationFailure = { [weak self] failure in
            self?.handleNavigationFailure(failure)
        }
        page.onNavigationSuccess = { [weak self] in
            self?.handleNavigationSuccess()
        }
        page.onPopupRequest = { [weak self] request in
            self?.handlePopup(request)
        }
        page.onAuthenticationRequest = { [weak self] prompt, completion in
            guard let self else {
                completion(.cancel)
                return
            }
            self.handleAuthentication(prompt, completion)
        }
        page.downloadHandler = downloadHandler
        downloads.onChange = { [weak self] in
            self?.refresh()
        }
        view.onAction = { [weak self] action in
            self?.perform(action)
        }
        refresh()
    }

    public var currentURL: URL? {
        page.currentURL ?? lastURL
    }

    public var isInspectable: Bool {
        page.isInspectable
    }

    /// Navigate to text typed in the address field.
    @discardableResult
    public func navigate(to text: String) -> Bool {
        guard let url = BrowserAddress.url(from: text) else {
            lastRejectedAddress = text
            NSSound.beep()
            refresh()
            return false
        }
        lastRejectedAddress = nil
        clearRetry()
        lastURL = url
        page.load(url)
        refresh()
        return true
    }

    /// Navigate to a URL supplied by the workspace or a link.
    @discardableResult
    public func load(_ url: URL) -> Bool {
        guard isWebURL(url) else {
            lastRejectedAddress = url.absoluteString
            refresh()
            return false
        }
        lastRejectedAddress = nil
        clearRetry()
        lastURL = url
        page.load(url)
        refresh()
        return true
    }

    public func goBack() {
        clearRetry()
        page.goBack()
        refresh()
    }

    public func goForward() {
        clearRetry()
        page.goForward()
        refresh()
    }

    public func reload() {
        clearRetry()
        if failure.isVisible {
            reloadAfterFailure()
        } else {
            page.reload()
            refresh()
        }
    }

    public func stopLoading() {
        clearRetry()
        page.stopLoading()
        refresh()
    }

    public func showFind() {
        isFindVisible = true
        refresh()
        view.focusFindField()
    }

    public func closeFind() {
        isFindVisible = false
        view.setFindStatus("")
        refresh()
    }

    public func find(_ query: String, forward: Bool) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            view.setFindStatus("")
            return
        }
        isFindVisible = true
        refresh()
        page.find(trimmed, forward: forward) { [weak self] found in
            self?.view.setFindStatus(found ? "Found" : "Not found")
            self?.refresh()
        }
    }

    public func setZoom(_ value: Double) {
        zoom = BrowserZoom.clamped(value)
        page.pageZoom = zoom
        refresh()
    }

    public func zoomIn() {
        setZoom(BrowserZoom.increased(zoom))
    }

    public func zoomOut() {
        setZoom(BrowserZoom.decreased(zoom))
    }

    public func resetZoom() {
        setZoom(1.0)
    }

    public func toggleInspector() {
        page.isInspectable.toggle()
        refresh()
    }

    public func setInspectable(_ enabled: Bool) {
        page.isInspectable = enabled
        refresh()
    }

    /// Send the current page to the user's default browser. Returns whether
    /// the system accepted the URL; a pane with no page does nothing.
    @discardableResult
    public func openInDefaultBrowser() -> Bool {
        guard let url = currentURL else { return false }
        return openExternal(url)
    }

    /// Hide the pane's explanation of embedded-view limits after it has been
    /// read. The controls stay in the toolbar.
    public func dismissLimitsNotice() {
        isLimitsNoticeVisible = false
        refresh()
    }

    /// Reveal the newest downloaded file, if there is one.
    @discardableResult
    public func revealDownloads() -> Bool {
        guard let latest = downloads.latest else { return false }
        if latest.state == .finished {
            return revealInFinder([latest.destination])
        }
        return revealInFinder([downloads.destination.directory])
    }

    public func reloadAfterFailure() {
        clearRetry()
        failure = .none
        view.showFailure(.none)
        page.reload()
        refresh()
    }

    public func snapshotState() -> BrowserPaneState {
        BrowserPaneState(url: currentURL, zoom: zoom, profileSelection: profileSelection)
    }

    public func restore(_ state: BrowserPaneState) {
        setProfileSelection(state.profileSelection)
        zoom = state.zoom
        page.pageZoom = zoom
        if let url = state.url {
            _ = load(url)
        } else {
            refresh()
        }
    }

    /// Select persistent website data for this pane, or make it private.
    public func setProfileSelection(_ selection: BrowserProfileSelection) {
        guard selection != profileSelection else { return }
        profileSelection = selection
        page.setProfileSelection(selection)
        refresh()
    }

    /// Deterministic entry point for the app test runner. It arrives through
    /// the same callback WebKit uses for a terminated web content process.
    public func handleProcessTerminationForTesting() {
        handleProcessTermination()
    }

    private func handleProcessTermination() {
        clearRetry()
        failure = .crashed
        view.showFailure(.crashed)
        refresh()
    }

    /// A loopback dev server that refuses connections is retried quietly. Any
    /// other failure clears the retry: remote hosts and real page errors are
    /// not worth polling.
    private func handleNavigationFailure(_ failure: BrowserNavigationFailure) {
        guard failure.kind == .connectionRefused,
              let url = failure.url ?? lastURL,
              BrowserAddress.isLoopback(url)
        else {
            clearRetry()
            refresh()
            return
        }

        if retryURL != url {
            retryAttempt = 0
        }
        retryURL = url
        scheduleNextRetry()
    }

    private func handleNavigationSuccess() {
        if !profile.isPrivate && !profileSelection.isPrivate, let url = page.currentURL ?? lastURL {
            historyStore?.record(url: url, title: page.title ?? "")
        }
        guard retryURL != nil else { return }
        clearRetry()
        refresh()
    }

    private func scheduleNextRetry() {
        guard retryURL != nil, isVisible, retryTimer == nil else { return }
        let delay = reloadPolicy.delay(forAttempt: retryAttempt)
        retryAttempt += 1
        retryTimer = reloadScheduler.schedule(after: delay) { [weak self] in
            self?.fireRetry()
        }
    }

    private func resumeRetryIfNeeded() {
        guard retryURL != nil, isVisible, retryTimer == nil else { return }
        retryTimer = reloadScheduler.schedule(after: 0) { [weak self] in
            self?.fireRetry()
        }
    }

    private func fireRetry() {
        retryTimer = nil
        guard let url = retryURL, isVisible else { return }
        lastURL = url
        page.load(url)
        refresh()
    }

    private func cancelRetryTimer() {
        retryTimer?.cancel()
        retryTimer = nil
    }

    private func clearRetry() {
        cancelRetryTimer()
        retryURL = nil
        retryAttempt = 0
    }

    /// A popup is only a tab when a click caused it. Without a tab host the
    /// request falls back to the default browser so the link still works.
    private func handlePopup(_ request: BrowserPopupRequest) {
        guard request.isUserInitiated else { return }
        if let onOpenInNewTab, onOpenInNewTab(request.url) {
            return
        }
        _ = openExternal(request.url)
    }

    private func handleAuthentication(
        _ prompt: BrowserHTTPAuthChallenge,
        _ completion: @escaping @MainActor @Sendable (BrowserHTTPAuthDecision) -> Void
    ) {
        lastAuthenticationChallenge = prompt
        let respond: @MainActor @Sendable (BrowserHTTPAuthDecision) -> Void = { [weak self] decision in
            self?.lastAuthenticationChallenge = nil
            completion(decision)
        }
        if let authenticationPresenter {
            authenticationPresenter(prompt, respond)
        } else if let window = view.window {
            BrowserHTTPAuthSheet.present(in: window, prompt: prompt, completion: respond)
        } else {
            respond(.cancel)
        }
    }

    private func perform(_ action: BrowserPaneAction) {
        switch action {
        case .back:
            goBack()
        case .forward:
            goForward()
        case .reload:
            reload()
        case .submitAddress(let text):
            _ = navigate(to: text)
        case .find:
            showFind()
        case .findNext(let query):
            find(query, forward: true)
        case .findPrevious(let query):
            find(query, forward: false)
        case .closeFind:
            closeFind()
        case .zoomIn:
            zoomIn()
        case .zoomOut:
            zoomOut()
        case .zoomReset:
            resetZoom()
        case .inspector:
            toggleInspector()
        case .openExternal:
            _ = openInDefaultBrowser()
        case .dismissLimits:
            dismissLimitsNotice()
        case .revealDownloads:
            _ = revealDownloads()
        }
    }

    private func refresh() {
        if let url = page.currentURL {
            lastURL = url
            onURLChange?(url)
        }

        let addressURL = page.currentURL ?? lastURL
        view.apply(
            BrowserPaneUIState(
                addressText: BrowserAddress.displayText(for: addressURL),
                canGoBack: page.canGoBack,
                canGoForward: page.canGoForward,
                isLoading: page.isLoading,
                zoomPercent: BrowserZoom.percent(zoom),
                findVisible: isFindVisible,
                isInspectable: page.isInspectable,
                hasAddress: addressURL != nil,
                limitsVisible: isLimitsNoticeVisible,
                limitsText: BrowserLimitations.detail,
                downloadsVisible: downloads.isVisible,
                downloadsDestination: downloads.destination.displayPath,
                downloadsSummary: downloads.summary
            )
        )
    }

    private func isWebURL(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https", "about":
            return true
        default:
            return false
        }
    }
}
