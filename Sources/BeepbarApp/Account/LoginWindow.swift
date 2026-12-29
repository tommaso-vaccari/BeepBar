import AppKit
import BeepbarCore
import BeepbarEngine
import SwiftUI
import WebKit

enum LoginWindowError: Error { case cancelled }

/// What the sign-in window does with a navigation, apart from the window (#823).
enum LoginNavigation: Equatable {
    /// `collecting`: the token arrived and the cookies are being read; the result is not final yet.
    enum Phase: CaseIterable { case signingIn, launchingMobile, collecting, finished }
    /// `launch`: the student is in, ask Moodle for the token instead of loading the page. `token`: it arrived.
    case allow, cancel, launch, token

    /// `isMainFrame` nil: a request for a new window, which `createWebViewWith` loads in the main frame.
    static func decide(_ url: URL, isMainFrame: Bool?, phase: Phase, site: MoodleSite) -> LoginNavigation {
        switch isMainFrame {
        case true:
            // `launch.php` sends the token by a redirect, or by a link it clicks itself: the main frame both times.
            if url.scheme == "moodlemobile" { return phase == .launchingMobile ? .token : .cancel }
            guard url.scheme == "https" else { return .cancel }
            return phase == .signingIn && site.isAuthenticatedLandingURL(url) ? .launch : .allow
        case false:
            // Captcha and consent widgets start from an empty frame. No subframe signs anyone in.
            let page = url.absoluteString.prefix { $0 != "#" && $0 != "?" }
            return url.scheme == "https" || page == "about:blank" || page == "about:srcdoc" ? .allow : .cancel
        default:
            return url.scheme == "https" ? .allow : .cancel
        }
    }
}

@MainActor final class LoginWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private typealias Phase = LoginNavigation.Phase
    private static let maximumAutomaticRetries = 2
    private let site: MoodleSite
    private var phase: Phase = .signingIn
    /// The token's address while `collecting`, for a window closed meanwhile (`windowClosed`).
    private var pendingTokenURL: URL?
    /// The result and, for Polimi, the live `polimi.it` cookies of this window's store (#234).
    private var completion: ((Result<URL, LoginWindowError>, [HTTPCookie]) -> Void)?
    private let webView: WKWebView
    private let retryButton: NSButton
    private let waitingOverlay: NSView
    private var automaticRetriesRemaining = LoginWindowController.maximumAutomaticRetries

    init(site: MoodleSite, completion: @escaping (Result<URL, LoginWindowError>, [HTTPCookie]) -> Void) {
        self.site = site
        self.completion = completion
        let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = .nonPersistent()
        // Handles ⌘V, ⌘C and ⌘A itself: the app has no Edit menu, and without it a password can't
        // be pasted into this window. Despite its name `RecmanSignInWebView` is a general
        // web view with the editing shortcuts, shared with Polimi's sign-in.
        webView = RecmanSignInWebView(frame: .zero, configuration: configuration)
        webView.translatesAutoresizingMaskIntoConstraints = false
        retryButton = NSButton(title: tr("Ricarica", "Reload"), target: nil, action: nil)
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.bezelStyle = .rounded

        let spinner = NSProgressIndicator(); spinner.style = .spinning; spinner.controlSize = .regular
        spinner.startAnimation(nil); spinner.translatesAutoresizingMaskIntoConstraints = false
        let waitingLabel = NSTextField(wrappingLabelWithString: tr("In attesa di risposta da \(site.displayName), può richiedere qualche secondo.\nSe il caricamento non va a buon fine, chiudi e riprova, oppure premi Ricarica.", "Waiting for \(site.displayName) to respond, this can take a few seconds.\nIf loading fails, close and try again, or press Reload."))
        waitingLabel.alignment = .center; waitingLabel.textColor = .secondaryLabelColor
        waitingLabel.translatesAutoresizingMaskIntoConstraints = false
        let waitingStack = NSStackView(views: [spinner, waitingLabel])
        waitingStack.orientation = .vertical; waitingStack.alignment = .centerX; waitingStack.spacing = 10
        waitingStack.translatesAutoresizingMaskIntoConstraints = false
        waitingOverlay = NSView()
        waitingOverlay.addSubview(waitingStack)
        NSLayoutConstraint.activate([
            waitingStack.centerXAnchor.constraint(equalTo: waitingOverlay.centerXAnchor),
            waitingStack.centerYAnchor.constraint(equalTo: waitingOverlay.centerYAnchor),
            waitingLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
        ])

        let container = NSView()
        container.addSubview(webView); container.addSubview(waitingOverlay); container.addSubview(retryButton)
        waitingOverlay.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            waitingOverlay.topAnchor.constraint(equalTo: container.topAnchor),
            waitingOverlay.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            waitingOverlay.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            waitingOverlay.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            retryButton.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            retryButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
        ])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 680), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = tr("Accesso \(site.displayName)", "Sign in to \(site.displayName)"); window.contentView = container
        super.init(window: window); window.delegate = self; webView.navigationDelegate = self; webView.uiDelegate = self
        retryButton.target = self; retryButton.action = #selector(retryTapped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

#if DEBUG
    /// For tests: the window's web view is the one that handles ⌘V, ⌘C and ⌘A itself.
    var webViewHandlesEditingShortcutsForTesting: Bool { webView is RecmanSignInWebView }
    /// The state right after the token arrived, with the cookies still being read.
    func beginCollectingForTesting(_ url: URL) { phase = .collecting; pendingTokenURL = url }
    var isCollectingForTesting: Bool { phase == .collecting }
    func closeWindowForTesting() { windowClosed() }
    func reloadForTesting() { retry() }
#endif

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        // Without this, an accessory (menu-bar-only) app can leave the window visible but not
        // key: it draws on screen but doesn't actually own keyboard focus, so the WebView's
        // fields silently reject typing and pasting.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        webView.load(URLRequest(url: site.loginURL))
    }

    /// Target-action: `nonisolated` + hop (#241, #30), never a `@MainActor` method as the action.
    @objc private nonisolated func retryTapped() {
        Task { @MainActor [weak self] in self?.retry() }
    }

    private func retry() {
        // The token is already in: a reload now would throw a finished login away (#234).
        guard phase != .collecting else { return }
        automaticRetriesRemaining = Self.maximumAutomaticRetries
        phase = .signingIn
        waitingOverlay.isHidden = false
        startAgain()
    }

    /// Loads the sign-in page again, for Reload and for the automatic retry alike.
    private func startAgain() {
        // The rule is the shared one, which Windows reads too: no second copy here (#825, #921).
        guard site.needsNewSessionToStartAgain else {
            webView.load(URLRequest(url: site.loginURL)); return
        }
        // Those sites give the token only right after a sign-in (`isAuthenticatedLandingURL`).
        // If that moment was missed, reloading with the session still open only shows Moodle's "you are
        // already logged in" page: forget the session, so the new sign-in can succeed.
        let store = webView.configuration.websiteDataStore
        Task { @MainActor [weak self] in
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
            guard let self, self.phase == .signingIn else { return }
            self.webView.load(URLRequest(url: self.site.loginURL))
        }
    }

    /// `nonisolated` + hop (#241, #30): this class is `@MainActor`, and an isolated witness of an
    /// Objective-C delegate method gets a thunk that verifies the main executor before the body
    /// runs, the check that crashed with SIGBUS on the first AppKit callback after a wake from
    /// sleep (`StatusItemController`).
    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.windowClosed() }
    }

    /// The window was closed. While the cookies are read (`collecting`) a valid token has already
    /// arrived: the login succeeds, with no cookies to hand over, instead of ending as cancelled
    /// and sending the user through the sign-in again (#234).
    private func windowClosed() {
        if phase == .collecting, let url = pendingTokenURL { finish(.success(url)) } else { finish(.failure(.cancelled)) }
    }

    // The navigation events below (start, fail, finish) are left isolated on purpose, although
    // `windowWillClose` hops (#241): `decidePolicyFor` answers WebKit synchronously and reads
    // `phase`, which these events' handlers mutate (the retry). Hopping them would apply the
    // mutations one turn late, and a policy decision for the next navigation could read stale
    // state, a sign-in behavior change that cannot be tested against a live login.
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        waitingOverlay.isHidden = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        retryAutomaticallyOrGiveUp(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        retryAutomaticallyOrGiveUp(error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        automaticRetriesRemaining = Self.maximumAutomaticRetries
        waitingOverlay.isHidden = true
    }

    // A first navigation attempt can occasionally fail outright (no network yet, DNS hiccup,
    // etc), leaving a blank window with no feedback. Retrying automatically (plus always offering
    // a one-click "Ricarica") means the user never has to close and reopen the whole window for
    // that.
    //
    // Only ever retry on a genuine network failure (NSURLErrorDomain). decidePolicyFor below
    // intentionally cancels navigations mid-flow — once to intercept the moodlemobile:// scheme,
    // once to redirect into launch.php — and WKWebView reports each of those as a navigation
    // "failure" too (WKErrorDomain, WKErrorFrameLoadInterruptedByPolicyChange). Retrying on those
    // as well would restart the login from scratch every time it was about to succeed, which is
    // exactly the infinite-reset loop this shipped with until caught.
    private func retryAutomaticallyOrGiveUp(_ error: Error) {
        guard phase != .finished, phase != .collecting else { return }
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain, nsError.code != NSURLErrorCancelled else { return }
        guard automaticRetriesRemaining > 0 else { return }
        automaticRetriesRemaining -= 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.phase != .finished, self.phase != .collecting else { return }
            self.phase = .signingIn
            self.startAgain()
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        switch LoginNavigation.decide(url, isMainFrame: action.targetFrame?.isMainFrame, phase: phase, site: site) {
        case .allow: decisionHandler(.allow)
        case .cancel: decisionHandler(.cancel)
        case .launch:
            phase = .launchingMobile; decisionHandler(.cancel)
            webView.load(URLRequest(url: site.mobileLaunchURL))
        case .token:
            decisionHandler(.cancel); webView.stopLoading(); finishWithToken(url)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard action.targetFrame == nil, let url = action.request.url, url.scheme == "https" else { return nil }
        webView.load(action.request); return nil
    }

    /// The token arrived. For Polimi the window's cookies are read first (#234): the store is
    /// non-persistent and goes with this window, so this is the only moment they exist. Only
    /// those `RecmanSessionCodec.keeps` accepts are passed on (`RecordingsController.sessionCookies`);
    /// their values are never logged. A window closed while they are read still ends as cancelled.
    private func finishWithToken(_ url: URL) {
        guard phase == .launchingMobile else { return }
        guard site.university == .polimi else { finish(.success(url)); return }
        phase = .collecting
        pendingTokenURL = url
        let store = webView.configuration.websiteDataStore.httpCookieStore
        Task { @MainActor [weak self] in
            let cookies = await store.allCookies()
            guard let self, self.phase == .collecting else { return }
            self.finish(.success(url), polimiCookies: RecordingsController.sessionCookies(from: cookies, now: Date()))
        }
    }

    private func finish(_ result: Result<URL, LoginWindowError>, polimiCookies: [HTTPCookie] = []) {
        guard phase != .finished else { return }; phase = .finished; webView.stopLoading(); webView.navigationDelegate = nil; webView.uiDelegate = nil
        let completion = completion; self.completion = nil; completion?(result, polimiCookies); window?.close()
    }
}
