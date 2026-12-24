import AppKit
import OSLog
import WebKit
// `scripts/recman-probe.sh` and `scripts/playback-synthetic.sh` compile this file together with the
// sources it needs into one module, where there is nothing to import.
#if canImport(BeepbarCore)
import BeepbarCore
#endif
#if canImport(BeepbarEngine)
@_spi(Testing) import BeepbarEngine
#endif

/// The Recman browser as the Recordings controller sees it. `RecmanWebSession` is the real one;
/// controller tests use a fake.
@MainActor protocol RecmanBrowsing: AnyObject {
    /// Whether `open(cookies:)` ran and `close()` hasn't since.
    var isOpen: Bool { get }
    /// Starts a fresh, empty browser holding `cookies` (the saved Polimi session, if any).
    func open(cookies: [HTTPCookie]) async
    /// The browser's cookies, for saving the Polimi session after a success.
    func cookies() async -> [HTTPCookie]
    /// Gets to the archive with the user's help: a sign-in window appears only if Polimi asks
    /// for the user. Throws `CancellationError` if the user closes it.
    func signIn() async throws
    /// Every recording of one course and year. Never asks the user: a lapsed Polimi session
    /// throws `needsSignIn`.
    func recordings(for key: RecmanCourseKey) async throws -> [RecmanRecording]
    /// The Webex player of a recording, to open in the default browser.
    func playbackURL(for recording: RecmanRecording) async throws -> URL
    /// The recording's stream for the native player (#148): the player link as `playbackURL`
    /// finds it, then Webex's stream API, signing in to Webex once with `email` if needed. Only
    /// for a Play the user asked for: the sign-in window may appear if Webex or Polimi needs the
    /// user. Throws `playbackUnavailable` when the browser should open the player instead. A
    /// failure after the player link was found may come wrapped in `RecmanStreamFailure`, which
    /// hands the link back for that fallback.
    func stream(for recording: RecmanRecording, email: PolimiEmail?) async throws -> RecordingStream
    func recoverStream(for recording: RecmanRecording, player: URL, email: PolimiEmail?) async throws -> RecordingStream
    /// What Webex says about a lesson added by link (its date and length), asked when the lesson
    /// is added (#289) and never for a Play: with the Webex cookies already in the browser, it
    /// never signs in and never shows a window, so a missing or lapsed Webex session simply
    /// throws and the lesson keeps its added-date until its first Play. Default: unavailable.
    func quietStream(for recording: RecmanRecording) async throws -> RecordingStream
    /// The stream of `recording` for a lecture the student has only shown an intent to play
    /// (`RecordingsController.lectureIntent`): as `recoverStream` / `stream`, but never signs in
    /// to Webex and never shows a window. A lookup that would need the user (a lapsed Webex
    /// ticket, a Polimi session that needs the user) throws and the caller drops it silently.
    /// `player` is the remembered player link, tried before the archive. Default: unavailable.
    func prepareStream(for recording: RecmanRecording, player: URL?) async throws -> RecordingStream
    /// Gets the browser onto the archive ahead of a Play (`RecordingsController.warmUp`). Never
    /// opens a window: a session that needs the user throws, and the caller drops it quietly.
    /// Default: nothing to warm.
    func warmArchive() async throws
    /// Renews the Webex ticket ahead of a Play (`RecordingsController.warmUp`): the same hidden
    /// Webex sign-in a Play runs when Webex refuses its ticket, without naming a recording and
    /// never with a window (a sign-in that needs the user throws `needsSignIn`). Default: nothing.
    func renewWebexTicket(email: PolimiEmail) async throws
    /// Stops whatever is running and discards the browser and its cookies.
    func close()
}

extension RecmanBrowsing {
    func recoverStream(for recording: RecmanRecording, player: URL, email: PolimiEmail?) async throws -> RecordingStream {
        try await stream(for: recording, email: email)
    }
    func quietStream(for recording: RecmanRecording) async throws -> RecordingStream { throw RecmanBrowserError.playbackUnavailable }
    func prepareStream(for recording: RecmanRecording, player: URL?) async throws -> RecordingStream { throw RecmanBrowserError.playbackUnavailable }
    func warmArchive() async throws {}
    func renewWebexTicket(email: PolimiEmail) async throws {}
}

/// The Mac's Recman browser: the engine's `RecmanSession` (#488), which decides every page, script
/// and wait, over a `RecmanWebPage` (WKWebView). Here there is only what belongs to the Mac.
///
/// - Everything exists only between `open(cookies:)` and `close()`, which the Recordings page calls
///   when it appears and disappears. Nothing runs or stays in memory otherwise.
/// - The cookie store is non-persistent: WebKit writes nothing to disk. The Polimi session survives
///   between uses only as the file the controller saves from `cookies()` after a success.
/// - Nothing here takes part in quitting. Saving the session at quit is what made "Esci" hang in an
///   earlier attempt at this feature: the session is saved after each success instead.
// Also the shared engine's browser (#488): declared here because `RecordingsBrowser` is `Sendable`.
@MainActor final class RecmanWebSession: RecmanBrowsing, RecordingsBrowser {
    /// Receives one line per step, with addresses reduced to host and path. The probe prints these;
    /// the app leaves it nil and they go to the unified log.
    var traceHandler: ((String) -> Void)? {
        get { trace.handler }
        set { trace.handler = newValue }
    }
    private let trace = RecmanWebTrace()
    /// Starts the Webex sign-in's first load. Tests load a local fixture at the login address
    /// instead, so nothing reaches Webex.
    var startWebexLogin: @MainActor (WKWebView, URL) -> Void = { webView, url in webView.load(URLRequest(url: url)) }
    /// Starts the archive preview. Tests supply a local response in place of the Polimi request.
    var startPlaybackPreview: @MainActor (WKWebView, URL) -> Void = { webView, url in webView.load(URLRequest(url: url)) }
    /// Starts the single-sign-on load that enters the archive (`PolimiPage.entryURL`). Tests supply
    /// a local page in place of the Polimi request, and count the entries.
    var startArchiveEntry: @MainActor (WKWebView, URL) -> Void = { webView, url in webView.load(URLRequest(url: url)) }
    /// Puts the sign-in window on screen. Tests replace it so a run never takes the focus.
    var presentSignInWindow: @MainActor (NSWindow) -> Void = { window in
        window.center()
        // As in `LoginWindowController.showWindow`: a menu-bar app has to activate itself, or
        // the window shows without keyboard focus and the sign-in fields reject typing.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// The live page, if any.
    private(set) var page: RecmanWebPage?
    private lazy var session = RecmanSession(
        makePage: { [weak self] in
            let page = RecmanWebPage(owner: self)
            self?.page = page
            return page
        },
        transport: WebexURLSessionTransport(),
        clock: SystemEngineClock(),
        log: RecmanWebLog(trace: trace))

    var isOpen: Bool { session.isOpen }
    /// Readable so `scripts/recman-probe` can inspect the live page; only the session drives it.
    var webView: WKWebView? { page?.webView }

    func open(cookies: [HTTPCookie]) async { await session.open(cookies: cookies) }
    func cookies() async -> [HTTPCookie] { await session.cookies() }
    func signIn() async throws { try await session.signIn() }
    func reachArchive() async throws { try await session.reachArchive() }
    func warmArchive() async throws { try await session.warmArchive() }
    func renewWebexTicket(email: PolimiEmail) async throws { try await session.renewWebexTicket(email: email) }
    func recordings(for key: RecmanCourseKey) async throws -> [RecmanRecording] { try await session.recordings(for: key) }
    func playbackURL(for recording: RecmanRecording) async throws -> URL { try await session.playbackURL(for: recording) }
    func stream(for recording: RecmanRecording, email: PolimiEmail?) async throws -> RecordingStream {
        try await session.stream(for: recording, email: email)
    }
    func recoverStream(for recording: RecmanRecording, player: URL, email: PolimiEmail?) async throws -> RecordingStream {
        try await session.recoverStream(for: recording, player: player, email: email)
    }
    func prepareStream(for recording: RecmanRecording, player: URL?) async throws -> RecordingStream {
        try await session.prepareStream(for: recording, player: player)
    }
    func quietStream(for recording: RecmanRecording) async throws -> RecordingStream { try await session.quietStream(for: recording) }

    func close() {
        session.close()
        page = nil
    }

    // MARK: For the probe and `RecmanWebSessionTests`

    func windowWillClose(_ notification: Notification) { page?.windowWillClose(notification) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { page?.webViewWebContentProcessDidTerminate(webView) }

    var listingAttempts: Int {
        get { session.listingAttempts }
        set { session.listingAttempts = newValue }
    }
    var listingPageLimit: Int {
        get { session.listingPageLimit }
        set { session.listingPageLimit = newValue }
    }
    var scriptTimeout: Duration {
        get { session.timing.script }
        set { session.timing.script = newValue }
    }
    var webexStallTimeout: Duration {
        get { session.timing.webexStall }
        set { session.timing.webexStall = newValue }
    }
    var webexHiddenDeadline: Duration {
        get { session.timing.webexHidden }
        set { session.timing.webexHidden = newValue }
    }
    var webexPlaybackGrace: Duration {
        get { session.timing.webexPlaybackGrace }
        set { session.timing.webexPlaybackGrace = newValue }
    }
    var webexTransport: any WebexHTTPTransport {
        get { session.transport }
        set { session.transport = newValue }
    }
    var webexPages: WebexPlaybackPageMemory { session.webexPages }
    var cancelledPlaybackPages: Int { session.cancelledPlaybackPages }
    var lastScriptCall: BoundedScriptCall<String?>? { session.lastScriptCall }
    var hasPendingScript: Bool { session.hasPendingScript }
    func probeArchive() async throws -> Bool { try await session.probeArchive() }
    func forgetWebexTicket() async { await session.forgetWebexTicket() }
    func runWebexSignIn(loginURL: URL, interactive: Bool) async throws {
        try await session.runWebexSignIn(loginURL: loginURL, interactive: interactive)
    }
    func stream(player: URL, email: PolimiEmail?, interactive: Bool = true) async throws -> RecordingStream {
        try await session.stream(player: player, email: email, interactive: interactive)
    }
    /// With `arguments`, even empty ones, `script` is a function body.
    func runScript(_ script: String, arguments: [String: String]? = nil) async throws -> String {
        // `PageScript` tells a function body by its arguments, so an empty set gets an unused one.
        let values = arguments.map { $0.isEmpty ? ["unused": ""] : $0 }
        return try await session.runScript(PageScript(script, arguments: values ?? [:]))
    }

    /// The load of each page the session asks for, through the seam that stands for it in tests.
    fileprivate func load(_ url: URL, in webView: WKWebView) {
        if url == PolimiPage.entryURL {
            startArchiveEntry(webView, url)
        } else if url.host == WebexSignIn.loginPage.host, url.path == WebexSignIn.loginPage.path {
            startWebexLogin(webView, url)
        } else if RecmanURLPolicy.previewTransferID(url) != nil {
            startPlaybackPreview(webView, url)
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    fileprivate func present(_ window: NSWindow) { presentSignInWindow(window) }

    static func redacted(_ url: URL?) -> String { RecmanSessionRules.redacted(url) }
    nonisolated static func archiveProbeCanAnswer(url: URL?, isLoading: Bool) -> Bool {
        RecmanSessionRules.archiveProbeCanAnswer(url: url, isLoading: isLoading)
    }
    nonisolated static func entryEvent(afterProbe probe: Result<PolimiPageFacts, Error>, load id: Int, url: URL?) -> RecmanEntryNavigator.Event? {
        RecmanSessionRules.entryEvent(afterProbe: probe, load: id, url: url)
    }
    nonisolated static func mainFrameServerErrorStatus(_ response: URLResponse, isMainFrame: Bool) -> Int? {
        RecmanSessionRules.mainFrameServerErrorStatus(response, isMainFrame: isMainFrame)
    }
    static let blankPage = URL(string: "about:blank")!
    static func run(_ script: String, arguments: [String: Any]? = nil, in webView: WKWebView) async -> String? {
        await RecmanWebPage.run(script, arguments: arguments, in: webView)
    }
}

/// The probe's and the tests' `traceHandler`, where the engine's nonisolated log can reach it
/// without asking the runtime which executor it is on: that check, under an AppKit or WebKit
/// callback, is the wake-from-sleep crash (#30, #241). Set and called on the main thread only, which
/// is what `@unchecked` stands for; nil in the app.
final class RecmanWebTrace: @unchecked Sendable {
    var handler: ((String) -> Void)?

    func send(_ line: String) {
        guard let handler else { return }
        assert(Thread.isMainThread)
        handler(line)
    }
}

/// The session's lines on the unified log: the `recordings` category, and `playback` at notice level
/// (#148, package F diagnostics), so a Play that ended in the browser says which step sent it there
/// without debug logging turned on. The engine only logs from the main actor, and the trace gets the
/// lines synchronously, in that order.
struct RecmanWebLog: EngineLog {
    private static let recordings = Logger(subsystem: "io.github.tvaccari.beepbar", category: "recordings")
    let trace: RecmanWebTrace

    func log(_ level: LogLevel, _ message: String) {
        let line = message.split(separator: " ", maxSplits: 1).last.map(String.init) ?? message
        if message.hasPrefix("playback: ") {
            PlaybackDiagnostics.log.notice("\(line, privacy: .public)")
        } else if level == .debug {
            Self.recordings.debug("\(line, privacy: .public)")
        } else {
            // Kept in the log, not part of the probe's trace.
            Self.recordings.notice("\(line, privacy: .public)")
            return
        }
        trace.send(line)
    }
}

/// The WKWebView behind `ScriptedPage`: a hidden web view with its own non-persistent store, and the
/// window that shows it when Polimi needs the user. It only carries commands and events.
@MainActor final class RecmanWebPage: NSObject, ScriptedPage, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate, WKHTTPCookieStoreObserver {
    weak var delegate: (any ScriptedPageDelegate)?
    private weak var owner: RecmanWebSession?
    private let store: WKWebsiteDataStore
    let webView: WKWebView
    private let window: NSWindow
    /// Main-frame loads: every event of a load repeats its number.
    private var navigationNumber: UInt64 = 0
    private var currentNavigation: WKNavigation?

    init(owner: RecmanWebSession?) {
        self.owner = owner
        store = .nonPersistent()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        // The web view is hidden for most of its life. Without this WebKit throttles hidden
        // pages, and Polimi's self-submitting single sign-on pages would crawl or stall.
        configuration.preferences.inactiveSchedulingPolicy = .none
        let frame = NSRect(x: 0, y: 0, width: 920, height: 680)
        webView = RecmanSignInWebView(frame: frame, configuration: configuration)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        window.isReleasedWhenClosed = false
        window.title = tr("Accesso Polimi per le registrazioni", "Polimi sign-in for recordings")
        window.contentView = webView
        window.delegate = self
        store.httpCookieStore.add(self)
    }

    // MARK: ScriptedPage

    var url: URL? { webView.url }
    var isLoading: Bool { webView.isLoading }

    func load(_ url: URL) {
        if let owner { owner.load(url, in: webView) } else { webView.load(URLRequest(url: url)) }
    }

    func stopLoading() { webView.stopLoading() }

    /// In the isolated content world. The completion-handler forms are used because the async
    /// `evaluateJavaScript` traps when a script returns nothing.
    func run(_ script: PageScript, completion: @escaping @MainActor (String?) -> Void) {
        Self.start(script.source, arguments: script.arguments.isEmpty ? nil : script.arguments as [String: Any], in: webView, completion: completion)
    }

    func cookies() async -> [HTTPCookie] { await store.httpCookieStore.allCookies() }

    /// All handed to WebKit at once and awaited together (one await each cost a main-actor round
    /// trip apiece). The web view already exists: cookies set on a non-persistent store that no web
    /// view uses yet have been known not to reach its first requests.
    func setCookies(_ cookies: [HTTPCookie]) async {
        let cookieStore = store.httpCookieStore
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var pending = cookies.count
            if pending == 0 { done.resume(); return }
            for cookie in cookies {
                cookieStore.setCookie(cookie) {
                    pending -= 1
                    if pending == 0 { done.resume() }
                }
            }
        }
    }

    func deleteCookie(_ cookie: HTTPCookie) async { await store.httpCookieStore.deleteCookie(cookie) }

    func showToUser() { owner?.present(window) }

    func hide() { window.orderOut(nil) }

    func close() {
        store.httpCookieStore.remove(self)
        window.delegate = nil
        window.close()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    private func report(_ event: PageEvent) { delegate?.page(self, didReport: event) }

    /// The script's string answer, waiting for WebKit's callback without a limit: for fixtures, which
    /// always get one. The session bounds its own calls.
    static func run(_ script: String, arguments: [String: Any]?, in webView: WKWebView) async -> String? {
        await withCheckedContinuation { continuation in
            start(script, arguments: arguments, in: webView) { continuation.resume(returning: $0) }
        }
    }

    private static func start(_ script: String, arguments: [String: Any]?, in webView: WKWebView, completion: @escaping @MainActor (String?) -> Void) {
        let finish: @MainActor (Result<Any, Error>) -> Void = { result in
            completion((try? result.get()) as? String)
        }
        if let arguments {
            webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient, completionHandler: finish)
        } else {
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: finish)
        }
    }

    // MARK: WebKit and AppKit

    /// `nonisolated` + hop (#241, #30): an isolated witness of an Objective-C delegate method gets a
    /// thunk that verifies the main executor before the body runs, the check that crashed with SIGBUS
    /// on the first AppKit callback after a wake from sleep (`StatusItemController`). The same goes
    /// for every delegate method below that only reports an event; the navigation events and the ones
    /// that must answer WebKit synchronously are left isolated.
    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor [weak self] in self?.report(.cookiesChanged) }
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        let closing = (notification.object as? NSWindow).map(ObjectIdentifier.init)
        Task { @MainActor [weak self] in
            guard let self else { return }
            // A notification of another window must not end this one's sign-in; one without a
            // window object counts as this window's.
            if let closing, ObjectIdentifier(self.window) != closing { return }
            self.report(.windowClosed)
        }
    }

    // The navigation events below are left isolated on purpose, although the callbacks above hop
    // (#241): `decidePolicyFor` is answered synchronously from state these events change, so hopping
    // them would apply the changes one turn late.
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationNumber += 1
        currentNavigation = navigation
        report(.loadStarted(navigation: navigationNumber))
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        guard navigation === currentNavigation else { return }
        report(.loadRedirected(navigation: navigationNumber))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === currentNavigation else { return }
        report(.loadFinished(navigation: navigationNumber))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadFailed(navigation, error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadFailed(navigation, error)
    }

    /// Only network failures count. A load cancelled because a newer one took over, or because
    /// the policy refused it, also arrives here, as a cancellation or as a WebKit error; treating
    /// those as failures would end entries that are about to succeed (the bug
    /// `LoginWindowController.retryAutomaticallyOrGiveUp` documents).
    private func loadFailed(_ navigation: WKNavigation?, _ error: Error) {
        guard navigation === currentNavigation else { return }
        let error = error as NSError
        guard error.domain == NSURLErrorDomain, error.code != NSURLErrorCancelled else { return }
        report(.loadFailed(navigation: navigationNumber))
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor [weak self] in self?.report(.processEnded) }
    }

    /// A server error page can finish loading normally in WebKit, so the session is asked about a
    /// 5xx of the main frame before the page is shown.
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        guard let status = RecmanSessionRules.mainFrameServerErrorStatus(navigationResponse.response, isMainFrame: navigationResponse.isForMainFrame) else {
            decisionHandler(.allow)
            return
        }
        decisionHandler(delegate?.page(self, decideServerError: status) == .cancel ? .cancel : .allow)
    }

    // Left isolated on purpose (#241): WebKit needs the decision before this method returns.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, let delegate else { decisionHandler(.cancel); return }
        let navigation = PageNavigation(url: url, isMainFrame: action.targetFrame?.isMainFrame ?? true)
        decisionHandler(delegate.page(self, decide: navigation) == .allow ? .allow : .cancel)
    }

    /// Links meant for a new window open in this one, where the policy still applies.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, delegate?.page(self, shouldLoadNewWindow: url, hasTargetFrame: action.targetFrame != nil) == true {
            webView.load(action.request)
        }
        return nil
    }
}

/// The Recman browser's web view, which handles the editing shortcuts itself.
///
/// In a Mac app ⌘V, ⌘C and the rest reach a text field through the main menu's Edit items, and
/// whether a menu-bar process has that menu depends on how it was set up. Without it the
/// shortcuts do nothing and a copied password can't be pasted into Polimi's sign-in (first seen
/// in the live check of 2026-10-06). Handling them here works whatever the main menu holds, and
/// never touches it or the status item.
final class RecmanSignInWebView: WKWebView {
    /// The editing action a key equivalent stands for, or nil for every other key.
    static func editingAction(for event: NSEvent) -> Selector? {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (modifiers, event.charactersIgnoringModifiers?.lowercased()) {
        case ([.command], "x"): return #selector(NSText.cut(_:))
        case ([.command], "c"): return #selector(NSText.copy(_:))
        case ([.command], "v"): return #selector(NSText.paste(_:))
        case ([.command], "a"): return #selector(NSText.selectAll(_:))
        case ([.command], "z"): return Selector(("undo:"))
        case ([.command, .shift], "z"): return Selector(("redo:"))
        default: return nil
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let action = Self.editingAction(for: event) {
            // The web view takes cut, copy, paste and select-all itself; undo and redo belong to
            // its window, so they go up the responder chain.
            if NSApplication.shared.sendAction(action, to: responds(to: action) ? self : nil, from: self) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}
