import Foundation
import Testing
import WebKit
import BeepbarCore
@testable import BeepbarApp

/// The Polimi session's way through WebKit: saved by `RecmanSessionCodec`, put back into a fresh
/// browser by `RecmanWebSession.open(cookies:)`, read again by `cookies()`. If any attribute is
/// lost on the way, the next launch sends a session Polimi no longer accepts (the user is asked
/// to sign in every time) or sends it where it doesn't belong.
@MainActor
struct RecmanWebSessionTests {
    private let now = Date()

    private func cookie(_ name: String, domain: String, path: String = "/", expires: Date? = nil, httpOnly: Bool = false) -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: "v-\(name)", .domain: domain, .path: path, .secure: "TRUE"]
        if let expires { properties[.expires] = expires }
        if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        return HTTPCookie(properties: properties)!
    }

    /// Saved, restored into WebKit, read back and saved again: every attribute that decides
    /// where a cookie goes and how long it lives survives both trips.
    @Test func aSavedSessionComesBackFromWebKitUnchanged() async throws {
        let original = [
            cookie("SSO_LOGIN", domain: "aunicalogin.polimi.it", httpOnly: true),
            cookie("RESTA_CONNESSO", domain: ".polimi.it", expires: now.addingTimeInterval(86_400)),
            cookie("__Host-shib_idp_session", domain: "shibidp.polimi.it", httpOnly: true),
            cookie("JSESSIONID", domain: "onlineservices.polimi.it", path: "/recman_frontend"),
        ]
        let snapshot = try RecmanSessionCodec.decode(RecmanSessionCodec.encode(original, ownerUserID: 7, now: now), now: now)
        let session = RecmanWebSession()
        await session.open(cookies: snapshot.cookies)
        defer { session.close() }
        let restored = try RecmanSessionCodec.decode(RecmanSessionCodec.encode(await session.cookies(), ownerUserID: 7, now: now), now: now)

        func attributes(_ cookies: [HTTPCookie]) -> [String: String] {
            Dictionary(uniqueKeysWithValues: cookies.map { cookie in
                let expiry = cookie.expiresDate.map { String(Int($0.timeIntervalSince1970)) } ?? "session"
                return (cookie.name, "\(cookie.value) \(cookie.domain) \(cookie.path) secure:\(cookie.isSecure) httpOnly:\(cookie.isHTTPOnly) \(expiry)")
            })
        }
        #expect(attributes(restored.cookies) == attributes(snapshot.cookies))
        #expect(restored.cookies.count == 4)
        // Host-only cookies must stay host-only: a leading dot would make WebKit refuse the
        // `__Host-` cookie, and would send the others to every polimi.it site.
        #expect(restored.cookies.first { $0.name == "__Host-shib_idp_session" }?.domain == "shibidp.polimi.it")
    }

    /// A lesson added by its Webex link is its own player link: answered without a web view or an
    /// archive session (the browser is never even opened), and one whose stored link fails the
    /// policy is refused instead of followed. Without the manual branch, the transfer-id check
    /// refuses every manual lesson and Play can never reach Webex.
    @Test func aManualLessonIsItsOwnPlayerLink() async throws {
        let session = RecmanWebSession()
        let link = URL(string: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/0123456789abcdef0123456789abcdef")!
        let lesson = ManualWebexLesson(title: "", courseName: "", link: link, addedAt: now)
        #expect(try await session.playbackURL(for: lesson.recording) == link)
        #expect(session.isOpen == false)
        let tampered = ManualWebexLesson(title: "", courseName: "", link: URL(string: "https://evil.example/ldr.php?RCID=a")!, addedAt: now)
        await #expect(throws: RecmanBrowserError.playbackUnavailable) { try await session.playbackURL(for: tampered.recording) }
    }

    /// A failed preview can return HTML with HTTP 500. Only a server error on the main frame
    /// makes the lookup retryable, since a failed frame cannot tell us whether the preview worked.
    @Test(arguments: [200, 404, 500, 503, 599])
    func previewServerErrorsAreRecognizedOnlyInTheMainFrame(status: Int) throws {
        let url = try #require(URL(string: "https://onlineservices.polimi.it/"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        let expected = status >= 500 ? status : nil
        #expect(RecmanWebSession.mainFrameServerErrorStatus(response, isMainFrame: true) == expected)
        #expect(RecmanWebSession.mainFrameServerErrorStatus(response, isMainFrame: false) == nil)
    }

    /// WebKit finishes an HTTP error page as a document load. A 500 must reach the caller as
    /// unavailable so recovery can retry, while an ordinary page without a link stays unsupported.
    @Test(.timeLimit(.minutes(2)), arguments: [200, 500])
    func aPreviewHTTP500ReachesStreamLookupAsUnavailable(status: Int) async throws {
        let server = try LoopbackHTTPServer { _ in
            .init(status: status, contentType: "text/html", body: Data("<p>No player link</p>".utf8))
        }
        defer { server.stop() }
        let session = RecmanWebSession()
        await session.open(cookies: [])
        defer { session.close() }
        let webView = try #require(session.webView)
        let archive = try #require(URL(string: "https://\(RecmanURLPolicy.archiveHost)\(RecmanURLPolicy.archivePath)"))
        let preview = try #require(URL(string: archive.absoluteString + "?evn_preview_link&transfer_id=fixture"))
        let local = try #require(URL(string: "http://127.0.0.1:\(server.port)/preview"))
        let loaded = PageLoad()
        webView.navigationDelegate = loaded
        webView.loadHTMLString("""
            <select name="aa"></select><input name="contesto"><button name="EVN_SEARCH"></button>
            """, baseURL: archive)
        await loaded.wait()
        try #require(try await session.probeArchive())

        let navigation = LocalPreviewNavigation(session: session)
        webView.navigationDelegate = navigation
        session.startPlaybackPreview = { webView, _ in webView.load(URLRequest(url: local)) }
        // A 500 on a page that looks live now makes the session enter the archive once more
        // (see `aServerErrorOnAnApparentlyLiveSessionEntersTheArchiveAgainAndRetriesOnce`): answer
        // that entry locally, so this test never reaches Polimi.
        session.startArchiveEntry = { webView, _ in
            webView.loadHTMLString("""
                <select name="aa"></select><input name="contesto"><button name="EVN_SEARCH"></button>
                """, baseURL: archive)
        }
        var trace: [String] = []
        session.traceHandler = { trace.append($0) }
        let recording = RecmanRecording(id: "fixture", courseCode: "123456", academicYear: 2026,
                                        title: "Fixture", recordedAt: now, kind: "", duration: "", size: nil, previewURL: preview)
        let expected: RecmanBrowserError = status == 500 ? .unavailable : .playbackUnavailable
        await #expect(throws: expected) { try await session.stream(for: recording, email: nil) }
        #expect(navigation.status == status)
        #expect(trace.contains("stream: step=archive-player-link status=\(status)") == (status == 500))
    }

    /// Allows the local fixture's navigation and forwards its actual WebKit events to the session.
    private final class LocalPreviewNavigation: NSObject, WKNavigationDelegate {
        let page: RecmanWebPage
        private(set) var status: Int?

        /// `session` is open: its page is the delegate these events go on to.
        init(session: RecmanWebSession) { self.page = session.page! }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            page.webView(webView, didStartProvisionalNavigation: navigation)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            page.webView(webView, didFinish: navigation)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            page.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
            status = (response.response as? HTTPURLResponse)?.statusCode
            page.webView(webView, decidePolicyFor: response, decisionHandler: decisionHandler)
        }
    }

    // MARK: A Recman session that died while the page in the web view still looks alive

    private enum PreviewReply { case serverError, player, unreachable }
    private enum EntryReply { case archive, needsCredentials, neverFinishes, serverError, otherPage }

    /// A session whose web view shows (or not) the archive, with the preview and the single
    /// sign-on entry replaced by local scripted replies: one reply per preview load, one per entry.
    /// Counts both, in order, so a test can say exactly what the session did between the two.
    @MainActor private final class StaleSessionScenario {
        let session = RecmanWebSession()
        let recording: RecmanRecording
        private let servers: [LoopbackHTTPServer]
        private var navigation: LocalPreviewNavigation?
        private(set) var events: [String] = []
        var previews: Int { events.filter { $0 == "preview" }.count }
        var entries: Int { events.filter { $0 == "entry" }.count }
        static let playerLink = URL(string: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/0123456789abcdef0123456789abcdef")!

        init(startOnArchive: Bool, previews: [PreviewReply], entry: EntryReply) async throws {
            let failing = try LoopbackHTTPServer { _ in .init(status: 500, contentType: "text/html", body: Data("<p>Error</p>".utf8)) }
            servers = [failing]
            // The port of a server that has just stopped refuses connections at once: a load that
            // fails without any HTTP status.
            let closed = try LoopbackHTTPServer { _ in .init(status: 200, contentType: "text/html", body: Data()) }
            let refusedPort = closed.port
            closed.stop()
            let archive = try #require(URL(string: "https://\(RecmanURLPolicy.archiveHost)\(RecmanURLPolicy.archivePath)"))
            let preview = try #require(URL(string: archive.absoluteString + "?evn_preview_link&transfer_id=fixture"))
            recording = RecmanRecording(id: "fixture", courseCode: "123456", academicYear: 2026, title: "Fixture",
                                        recordedAt: Date(), kind: "", duration: "", size: nil, previewURL: preview)
            await session.open(cookies: [])
            let webView = try #require(session.webView)
            let archiveForm = """
                <select name="aa"></select><input name="contesto"><button name="EVN_SEARCH"></button>
                """
            if startOnArchive {
                let loaded = PageLoad()
                webView.navigationDelegate = loaded
                webView.loadHTMLString(archiveForm, baseURL: archive)
                await loaded.wait()
                try #require(try await session.probeArchive())
            }
            let navigation = LocalPreviewNavigation(session: session)
            self.navigation = navigation
            webView.navigationDelegate = navigation
            var replies = previews
            let failingURL = try #require(URL(string: "http://127.0.0.1:\(failing.port)/preview"))
            let closedURL = try #require(URL(string: "http://127.0.0.1:\(refusedPort)/preview"))
            session.startPlaybackPreview = { [unowned self] webView, _ in
                events.append("preview")
                switch replies.isEmpty ? .serverError : replies.removeFirst() {
                case .serverError: webView.load(URLRequest(url: failingURL))
                case .unreachable: webView.load(URLRequest(url: closedURL))
                case .player: webView.loadHTMLString("<a href=\"\(Self.playerLink.absoluteString)\">Play</a>", baseURL: archive)
                }
            }
            session.startArchiveEntry = { [unowned self] webView, _ in
                events.append("entry")
                switch entry {
                case .archive: webView.loadHTMLString(archiveForm, baseURL: archive)
                case .needsCredentials:
                    let login = URL(string: "https://aunicalogin.polimi.it/aunicalogin/login")
                    webView.loadHTMLString("<input type=\"password\" name=\"password\">", baseURL: login)
                case .neverFinishes: break
                case .serverError: webView.load(URLRequest(url: failingURL))
                case .otherPage: webView.loadHTMLString("<p>Something else</p>", baseURL: URL(string: "https://example.com/"))
                }
            }
        }

        func stop() {
            session.close()
            servers.forEach { $0.stop() }
        }
    }

    /// The stale-session scenarios run one at a time: each spins up its own web view and web
    /// content process, and ten of them at once on top of the whole parallel suite starved the
    /// time-sensitive WebKit tests of other suites on a small machine (a full-suite stall, flaky
    /// Webex sign-in tests). Serialised, they cost a few seconds more and never overlap each other.
    @MainActor @Suite(.serialized) struct StaleSession {
        /// The bug: a lecture is playing, the Mac sleeps for an hour, and on wake the player asks for a
        /// fresh stream. The hidden web view still shows the pre-sleep archive page, so the session
        /// looks alive and goes straight to the preview, while the server side has expired and answers
        /// HTTP 500. Without the re-entry every retry reuses the dead session and the user ends with
        /// "Polimi isn't responding". This proves the 5xx triggers exactly one entry through single
        /// sign-on and exactly one more preview, which then yields the player link.
        @Test(.timeLimit(.minutes(2)))
        func aServerErrorOnAnApparentlyLiveSessionEntersTheArchiveAgainAndRetriesOnce() async throws {
            let scenario = try await StaleSessionScenario(startOnArchive: true, previews: [.serverError, .player], entry: .archive)
            defer { scenario.stop() }
            let link = try await scenario.session.playbackURL(for: scenario.recording)
            #expect(link == StaleSessionScenario.playerLink)
            #expect(scenario.events == ["preview", "entry", "preview"])
        }

        /// If the single sign-on can no longer renew the session without the user, the caller must
        /// hear "sign in", not "Polimi isn't responding": retrying would never help.
        @Test(.timeLimit(.minutes(2)))
        func aStaleSessionThatNeedsTheUserAsksForSignIn() async throws {
            let scenario = try await StaleSessionScenario(startOnArchive: true, previews: [.serverError, .player], entry: .needsCredentials)
            defer { scenario.stop() }
            await #expect(throws: RecmanBrowserError.needsSignIn) { try await scenario.session.playbackURL(for: scenario.recording) }
            #expect(scenario.events == ["preview", "entry"])
        }

        /// A real server problem stays a real outage: when the renewed session also gets a 500 the
        /// lookup ends as unavailable (the controller's retries go on), with one entry and two previews
        /// and no loop of entries.
        @Test(.timeLimit(.minutes(2)))
        func aServerErrorAfterTheReentryIsUnavailableWithoutAnotherEntry() async throws {
            let scenario = try await StaleSessionScenario(startOnArchive: true, previews: [.serverError, .serverError, .serverError], entry: .archive)
            defer { scenario.stop() }
            await #expect(throws: RecmanBrowserError.unavailable) { try await scenario.session.playbackURL(for: scenario.recording) }
            #expect(scenario.events == ["preview", "entry", "preview"])
        }

        /// A session this very call just entered is fresh: a 500 on it is the server's, so no second
        /// entry is made. Guards against re-entering on every 5xx.
        @Test(.timeLimit(.minutes(2)))
        func aServerErrorRightAfterThisCallEnteredTheArchiveDoesNotEnterAgain() async throws {
            let scenario = try await StaleSessionScenario(startOnArchive: false, previews: [.serverError], entry: .archive)
            defer { scenario.stop() }
            await #expect(throws: RecmanBrowserError.unavailable) { try await scenario.session.playbackURL(for: scenario.recording) }
            #expect(scenario.events == ["entry", "preview"])
        }

        /// Only an HTTP 5xx points at a dead archive session. A load that fails outright (offline,
        /// refused connection) is the network's problem: entering again would just repeat it.
        @Test(.timeLimit(.minutes(2)))
        func aFailedPreviewLoadWithoutAServerErrorDoesNotEnterAgain() async throws {
            let scenario = try await StaleSessionScenario(startOnArchive: true, previews: [.unreachable], entry: .archive)
            defer { scenario.stop() }
            await #expect(throws: RecmanBrowserError.unavailable) { try await scenario.session.playbackURL(for: scenario.recording) }
            #expect(scenario.events == ["preview"])
        }

        /// An outage that also hits the re-entry: the single sign-on lands on a main-frame 5xx page.
        /// The request must end as unavailable, so the controller's retries go on, and without a
        /// second preview. This passes through either guard (the delegate's 5xx branch or the
        /// re-entry's error mapping): the fixture's 5xx page is on loopback, which the classifier
        /// calls unrecognized at once, so the archive-host "transit, then unrecognized" wait cannot be
        /// reproduced here. The delegate branch alone is proved by
        /// `aServerErrorOnAFirstBackgroundEntryIsUnavailable`, the mapping alone by
        /// `anUnrecognizedReentryIsReportedAsUnavailable`.
        @Test(.timeLimit(.minutes(2)))
        func aServerErrorDuringTheReentryEndsItAsUnavailableAtOnce() async throws {
            let scenario = try await StaleSessionScenario(startOnArchive: true, previews: [.serverError, .player], entry: .serverError)
            defer { scenario.stop() }
            await #expect(throws: RecmanBrowserError.unavailable) { try await scenario.session.playbackURL(for: scenario.recording) }
            // No bound on the time taken: under the full parallel suite a WebKit load alone can take
            // tens of seconds, and a clock assertion here failed the gate without any defect.
            #expect(scenario.events == ["preview", "entry"])
        }

        /// The same for a first entry (the web view is not on the archive): a 5xx on the way in is
        /// Polimi not responding, not an unfamiliar page.
        @Test(.timeLimit(.minutes(2)))
        func aServerErrorOnAFirstBackgroundEntryIsUnavailable() async throws {
            let scenario = try await StaleSessionScenario(startOnArchive: false, previews: [.player], entry: .serverError)
            defer { scenario.stop() }
            await #expect(throws: RecmanBrowserError.unavailable) { try await scenario.session.playbackURL(for: scenario.recording) }
            #expect(scenario.events == ["entry"])
        }

        /// A re-entry that ends on a page that is neither the archive nor a login (unrecognized) is
        /// reported as unavailable by `playbackURL`: the 5xx that caused the re-entry is the truthful
        /// cause, and only unavailable keeps the controller's retries going.
        @Test(.timeLimit(.minutes(2)))
        func anUnrecognizedReentryIsReportedAsUnavailable() async throws {
            let scenario = try await StaleSessionScenario(startOnArchive: true, previews: [.serverError, .player], entry: .otherPage)
            defer { scenario.stop() }
            await #expect(throws: RecmanBrowserError.unavailable) { try await scenario.session.playbackURL(for: scenario.recording) }
            #expect(scenario.events == ["preview", "entry"])
        }

        /// An interactive entry (the user asked to sign in) that meets a 5xx page is untouched: the
        /// window is shown and the entry keeps waiting for the user, as before.
        @Test(.timeLimit(.minutes(2)))
        func anInteractiveEntryMeetingAServerErrorStillShowsTheWindow() async throws {
            let scenario = try await StaleSessionScenario(startOnArchive: false, previews: [], entry: .serverError)
            defer { scenario.stop() }
            var shown = false
            scenario.session.presentSignInWindow = { _ in shown = true }
            let task = Task { try await scenario.session.signIn() }
            while !shown { try await Task.sleep(for: .milliseconds(10)) }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(scenario.events == ["entry"])
        }

        /// Cancelling the Play while the re-entry is under way ends it with a plain cancellation, not
        /// a wrapped or "unavailable" error, and no second preview starts.
        @Test(.timeLimit(.minutes(2)))
        func cancellingDuringTheReentryThrowsCancellation() async throws {
            let scenario = try await StaleSessionScenario(startOnArchive: true, previews: [.serverError, .player], entry: .neverFinishes)
            defer { scenario.stop() }
            let task = Task { try await scenario.session.playbackURL(for: scenario.recording) }
            while scenario.entries == 0 { try await Task.sleep(for: .milliseconds(10)) }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(scenario.events == ["preview", "entry"])
        }
    }

    /// Opening starts from an empty browser and closing drops it: turning the feature off, or
    /// another account signing in, leaves no Polimi session behind in memory.
    @Test func openStartsEmptyAndCloseForgetsEverything() async throws {
        let session = RecmanWebSession()
        #expect(session.isOpen == false)
        #expect(await session.cookies().isEmpty)

        await session.open(cookies: [cookie("FIRST", domain: "aunicalogin.polimi.it")])
        #expect(session.isOpen)
        #expect(await session.cookies().map(\.name) == ["FIRST"])

        await session.open(cookies: [cookie("SECOND", domain: "aunicalogin.polimi.it")])
        #expect(await session.cookies().map(\.name) == ["SECOND"])

        session.close()
        #expect(session.isOpen == false)
        #expect(await session.cookies().isEmpty)
        await session.open(cookies: [])
        #expect(await session.cookies().isEmpty)
        session.close()
    }

    /// A web view that has no page yet (right after `open(cookies:)`) or is still loading skips
    /// the archive probe; any page with an address is probed. Guards #174: probing the URL-less
    /// web view ran a script whose answer could not matter, and a cold web process missing the
    /// script deadline (as CI saw for that same fresh session) could end the first Recordings
    /// operation as `unavailable` before it tried to enter. The session's own check is covered
    /// by `aFreshSessionSkipsTheArchiveProbe` and `aLoadedPageIsStillProbedForTheArchive`.
    @Test func theArchiveProbeRunsOnlyOnALoadedPage() throws {
        let archive = try #require(URL(string: "https://\(RecmanURLPolicy.archiveHost)\(RecmanURLPolicy.archivePath)"))
        #expect(!RecmanWebSession.archiveProbeCanAnswer(url: nil, isLoading: false))
        #expect(!RecmanWebSession.archiveProbeCanAnswer(url: nil, isLoading: true))
        #expect(!RecmanWebSession.archiveProbeCanAnswer(url: archive, isLoading: true))
        #expect(RecmanWebSession.archiveProbeCanAnswer(url: archive, isLoading: false))
        // Pages that are not the archive are still probed, so a stalled one keeps ending as
        // `unavailable` inside a search.
        #expect(RecmanWebSession.archiveProbeCanAnswer(url: RecmanWebSession.blankPage, isLoading: false))
        // The skip changes no outcome: a missing address is never the archive.
        #expect(PolimiPage.classify(archive, facts: PolimiPageFacts(hasArchiveForm: true)) == .archive)
        #expect(PolimiPage.classify(nil, facts: PolimiPageFacts(hasArchiveForm: true)) != .archive)
    }

    /// The session's real archive check, right after `open(cookies:)`, answers "not the archive"
    /// without running a script. Fails if `isOnArchive` stops using `archiveProbeCanAnswer`
    /// (#174): the first Recordings operation would again start with a bounded script on an
    /// empty web view. Nothing loads, so nothing reaches polimi.it.
    @Test func aFreshSessionSkipsTheArchiveProbe() async throws {
        let session = RecmanWebSession()
        await session.open(cookies: [])
        defer { session.close() }
        let webView = try #require(session.webView)
        #expect(webView.url == nil)
        #expect(try await session.probeArchive() == false)
        #expect(session.lastScriptCall == nil)
    }

    @Test func tracesNeverCarryTheQuery() {
        for address in [
            "https://user:password@onlineservices.polimi.it/recman_frontend/?ticket=ST-secret#frag",
            "https://onlineservices.polimi.it/aunicalogin.jsp;jsessionid=SECRET",
            "https://onlineservices.polimi.it/mario.rossi@polimi.it/12345678-1234-1234-1234-123456789abc",
            "https://onlineservices.polimi.it/arbitrary-private-course-title/0123456789abcdef0123456789abcdef",
        ] {
            #expect(RecmanWebSession.redacted(URL(string: address)) == "https://onlineservices.polimi.it")
        }
        #expect(RecmanWebSession.redacted(nil) == "(none)")
    }

    /// ⌘A, ⌘C, ⌘V, ⌘X and undo/redo work in the sign-in page with no Edit menu around: the web
    /// view handles them itself. Guards the first live sign-in, where a copied password couldn't
    /// be pasted because the process had no main menu to carry ⌘V.
    @Test func theSignInPageTakesEditingShortcutsWithoutAMenu() async throws {
        func key(_ character: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0)!
        }
        #expect(RecmanSignInWebView.editingAction(for: key("v")) == #selector(NSText.paste(_:)))
        #expect(RecmanSignInWebView.editingAction(for: key("c")) == #selector(NSText.copy(_:)))
        #expect(RecmanSignInWebView.editingAction(for: key("x")) == #selector(NSText.cut(_:)))
        #expect(RecmanSignInWebView.editingAction(for: key("Z", [.command, .shift])) == Selector(("redo:")))
        // Only the plain shortcuts: ⌥⌘V, ⌘Q or a bare "v" keep their usual meaning.
        #expect(RecmanSignInWebView.editingAction(for: key("v", [.command, .option])) == nil)
        #expect(RecmanSignInWebView.editingAction(for: key("q")) == nil)
        #expect(RecmanSignInWebView.editingAction(for: key("v", [])) == nil)

        // On a real page: ⌘A selects what is typed in the focused field.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = RecmanSignInWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        let window = NSWindow(contentRect: webView.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        defer { window.close() }
        let loaded = PageLoad()
        webView.navigationDelegate = loaded
        webView.loadHTMLString("<input id='password' value='typed-secret'>", baseURL: URL(string: "https://aunicalogin.polimi.it/")!)
        await loaded.wait()
        _ = try await webView.evaluateJavaScript("(() => { const f = document.getElementById('password'); f.focus(); f.setSelectionRange(3, 3); return 'ok' })()")
        #expect(webView.performKeyEquivalent(with: key("a")))
        var selection = ""
        for _ in 0..<300 {
            selection = try await webView.evaluateJavaScript("(() => { const f = document.getElementById('password'); return f.selectionStart + '-' + f.selectionEnd })()") as? String ?? ""
            if selection == "0-12" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(selection == "0-12")
    }

    @MainActor private final class PageLoad: NSObject, WKNavigationDelegate {
        private var finished = false
        private var waiter: CheckedContinuation<Void, Never>?

        func wait() async {
            if finished { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished = true
            waiter?.resume()
            waiter = nil
        }
    }
}


/// A page script that never answers no longer holds an operation hostage (#112). Before, the
/// session waited for WebKit's callback alone: a Promise that never settled kept a search or a
/// playback request suspended, and `close()`, a newer operation or the controller cancelling its
/// worker could not end it.
///
/// Each test loads a local document in an isolated session (a non-persistent store, no network, no
/// Polimi session) and runs scripts through `runScript`, which starts an operation exactly as the
/// archive operations do. `callAsyncJavaScript` (the form with arguments) waits for a returned
/// Promise, which is how a script is made to never answer.
@MainActor
struct RecmanWebSessionScriptTests {
    /// A Promise that never settles, kept reachable from the page's global object. Without that
    /// reference WebKit answers nil by itself as soon as its garbage collector finds the Promise
    /// unreachable: about 6 s on an idle machine, at any moment under load, which made
    /// `aNewOperationEndsThePreviousScript` read `.answered(nil)` in a loaded gate run (#243).
    /// Referenced, it was seen still waiting after 20 s, so only the session can end the call.
    /// The interruption tests still check how the call ended (`.interrupted`): a call that
    /// WebKit ended reads `.answered(nil)`, whatever the timing.
    private static let stalled = "globalThis.beepbarStalled = new Promise(() => {}); return globalThis.beepbarStalled"

    /// A generous finite script timeout bounds a broken interruption:
    /// the distinct `.interrupted` outcome identifies the interruption, so no elapsed-time bound is needed (the old 15 s bound was flaky under a
    /// loaded suite: #243). `call.outcome == .interrupted` says how the call ended.
    private static let fallbackTimeout: Duration = .seconds(90)

    private func openSession(scriptTimeout: Duration) async throws -> RecmanWebSession {
        let session = RecmanWebSession()
        session.scriptTimeout = scriptTimeout
        await session.open(cookies: [])
        do {
            let webView = try #require(session.webView)
            let loaded = ScriptPageLoad()
            let delegate = webView.navigationDelegate
            webView.navigationDelegate = loaded
            defer { webView.navigationDelegate = delegate }
            // Process/document startup is fixture setup, not part of the script's deadline.
            webView.loadHTMLString("<html><body id='script-fixture'></body></html>", baseURL: nil)
            try await loaded.wait()
            return session
        } catch {
            session.close()
            throw error
        }
    }

    /// Temporary navigation delegate used only while `openSession` loads the fixture document.
    /// It reports the first finished or failed load, so a missing or broken document fails setup
    /// within 30 s instead of letting a script start on a web view that has none.
    @MainActor private final class ScriptPageLoad: NSObject, WKNavigationDelegate {
        private var result: Result<Void, Error>?

        func wait() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while result == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(result, "local script fixture did not finish loading").get()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            result = .success(())
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            result = .failure(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            result = .failure(error)
        }
    }

    /// Cold WebContent startup belongs to setup, not to a script's deadline: a CI run once had
    /// `scriptsThatAnswerStillAnswer` end as `unavailable` because the first script also paid for
    /// starting WebKit. Fails if the fixture stops loading its document, runs a session script
    /// during setup, or leaves its own navigation delegate in place of the session's.
    @Test func theLocalDocumentIsReadyBeforeTheScriptDeadlineStarts() async throws {
        let session = try await openSession(scriptTimeout: .seconds(10))
        defer { session.close() }
        #expect(session.lastScriptCall == nil)
        #expect(session.webView?.navigationDelegate === session.page)
        #expect(try await session.runScript("document.readyState + ':' + document.body.id") == "complete:script-fixture")
    }

    /// A page with an address (the local fixture, `about:blank`) is still probed: the check runs
    /// the page-facts script and answers "not the archive". Fails if the #174 skip widens to pages
    /// that have loaded, which would change how a stalled page inside a search ends.
    @Test func aLoadedPageIsStillProbedForTheArchive() async throws {
        let session = try await openSession(scriptTimeout: .seconds(10))
        defer { session.close() }
        #expect(session.webView?.url != nil)
        #expect(try await session.probeArchive() == false)
        #expect(session.lastScriptCall != nil)
    }

    private func start(_ script: String, in session: RecmanWebSession) -> Task<String, Error> {
        Task { try await session.runScript(script, arguments: [:]) }
    }

    /// Returns once `session` is waiting for a script's answer, so an interruption hits a call in
    /// flight rather than one that has not started.
    private func untilPending(_ session: RecmanWebSession) async throws {
        for _ in 0..<1_500 where !session.hasPendingScript {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(session.hasPendingScript, "the script never started")
    }

    /// The call `session` is waiting on, once it is waiting.
    private func pendingCall(_ session: RecmanWebSession) async throws -> BoundedScriptCall<String?> {
        try await untilPending(session)
        return try #require(session.lastScriptCall)
    }

    private func outcome(_ task: Task<String, Error>) async -> String {
        switch await task.result {
        case .success(let answer): "answered \(answer)"
        case .failure(is CancellationError): "cancelled"
        case .failure(let error): "\(error)"
        }
    }

    /// The bounded wait changes nothing for scripts that answer: a string comes back from both
    /// WebKit forms, and anything else is still `unrecognized`.
    @Test func scriptsThatAnswerStillAnswer() async throws {
        let session = try await openSession(scriptTimeout: .seconds(10))
        defer { session.close() }
        #expect(try await session.runScript("return 'ok'", arguments: [:]) == "ok")
        #expect(try await session.runScript("'plain'") == "plain")
        #expect(try await session.runScript("return Promise.resolve('later')", arguments: [:]) == "later")
        await #expect(throws: RecmanBrowserError.unrecognized) { try await session.runScript("return 42", arguments: [:]) }
        #expect(!session.hasPendingScript)
    }

    /// A script that never answers ends at `scriptTimeout` as `unavailable`, the error a page load
    /// that never finishes gives, so the controller stops instead of waiting forever. The lower
    /// bound (it did not end early) is deterministic; the "not forever" half is the time limit.
    @Test(.timeLimit(.minutes(2))) func aScriptThatNeverAnswersEndsAtTheTimeout() async throws {
        let session = try await openSession(scriptTimeout: .milliseconds(300))
        defer { session.close() }
        let clock = ContinuousClock()
        let started = clock.now
        let task = Task { try await session.runScript(Self.stalled, arguments: [:]) }
        let watchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(45)) } catch { return false }
            task.cancel()
            return true
        }
        await #expect(throws: RecmanBrowserError.unavailable) { try await task.value }
        let elapsed = clock.now - started
        watchdog.cancel()
        #expect(await watchdog.value == false, "script timeout did not fire")
        #expect(session.lastScriptCall?.outcome == .timedOut)
        #expect(elapsed >= .milliseconds(300))
        // No upper bound: the failure guarded against is a wait that never ends, which the
        // watchdog bounds (a 15 s bound failed on loaded runners: #243). The outcome
        // and the lower bound together say the timeout ended it.
        #expect(!session.hasPendingScript)
    }

    /// `close()` (Recordings turned off, sign-out, another account) ends a script in flight. The
    /// script timeout is finite; `close()` must end it (`.interrupted`, not
    /// `.timedOut`); a close that left it waiting eventually reports `.timedOut`.
    @Test(.timeLimit(.minutes(2))) func closingEndsAScriptInFlight() async throws {
        let session = try await openSession(scriptTimeout: Self.fallbackTimeout)
        let task = start(Self.stalled, in: session)
        let call = try await pendingCall(session)
        session.close()
        #expect(await outcome(task) == "cancelled")
        #expect(call.outcome == .interrupted)
        #expect(!session.hasPendingScript)
    }

    /// A newer operation (another course, a playback request) ends the previous operation's script
    /// and gets its own answer, not the old one. The interruption outcome identifies the newer operation as the cause.
    @Test(.timeLimit(.minutes(2))) func aNewOperationEndsThePreviousScript() async throws {
        let session = try await openSession(scriptTimeout: Self.fallbackTimeout)
        defer { session.close() }
        let first = start(Self.stalled, in: session)
        let call = try await pendingCall(session)
        let second = start("return 'second'", in: session)
        #expect(await outcome(first) == "cancelled")
        #expect(call.outcome == .interrupted)
        #expect(await outcome(second) == "answered second")
        #expect(!session.hasPendingScript)
    }

    /// Cancelling the task that awaits the script (the controller's `worker?.cancel()`) ends it
    /// and the session keeps working for the next operation. The interruption outcome identifies cancellation as the cause.
    @Test(.timeLimit(.minutes(2))) func cancellingTheAwaitingTaskEndsTheScript() async throws {
        let session = try await openSession(scriptTimeout: Self.fallbackTimeout)
        defer { session.close() }
        let task = start(Self.stalled, in: session)
        let call = try await pendingCall(session)
        task.cancel()
        #expect(await outcome(task) == "cancelled")
        #expect(call.outcome == .interrupted)
        #expect(!session.hasPendingScript)
        #expect(try await session.runScript("return 'next'", arguments: [:]) == "next")
    }

    /// An answer WebKit delivers after the call ended (here, after the timeout) is dropped: the
    /// ended call keeps its timeout and records the answer as late, and the next operation gets
    /// its own answer.
    @Test(.timeLimit(.minutes(2))) func anAnswerAfterTheCallEndedIsDropped() async throws {
        let session = try await openSession(scriptTimeout: .milliseconds(100))
        defer { session.close() }
        let late = "return new Promise(resolve => { if (globalThis.releaseLate) resolve('late'); else globalThis.resolveLate = resolve; })"
        let task = Task { try await session.runScript(late, arguments: [:]) }
        let watchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(45)) } catch { return false }
            task.cancel()
            return true
        }
        await #expect(throws: RecmanBrowserError.unavailable) { try await task.value }
        watchdog.cancel()
        #expect(await watchdog.value == false, "script timeout did not fire")
        let ended = try #require(session.lastScriptCall)
        try #require(ended.outcome == .timedOut)
        let webView = try #require(session.webView)
        webView.evaluateJavaScript("globalThis.releaseLate = true; if (globalThis.resolveLate) globalThis.resolveLate('late')", in: nil, in: .defaultClient, completionHandler: nil)
        let deadline = ContinuousClock.now + .seconds(45)
        while ended.lateSignals.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(ended.outcome == .timedOut)
        #expect(ended.lateSignals == [.answered("late")])
        session.scriptTimeout = .seconds(10)
        let next = start("return 'next'", in: session)
        #expect(await outcome(next) == "answered next")
    }

    /// `close()` lets the web view go even while WebKit still holds the callback of a Promise that
    /// never settles: the callback captures the pending call, not the session or its web view.
    /// The interruption outcome identifies `close()` as the cause.
    @Test(.timeLimit(.minutes(2))) func closingReleasesTheWebViewDespiteAStalledScript() async throws {
        let session = try await openSession(scriptTimeout: Self.fallbackTimeout)
        weak let webView = session.webView
        #expect(webView != nil)
        let task = start(Self.stalled, in: session)
        let call = try await pendingCall(session)
        session.close()
        #expect(await outcome(task) == "cancelled")
        #expect(call.outcome == .interrupted)
        for _ in 0..<1_500 where webView != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(webView == nil)
    }

    /// A page probe that answered is a page with those facts, an unreadable answer a page with
    /// none; one that timed out or was interrupted is fed to the entry as nothing at all.
    @Test func aProbeThatGaveNoAnswerSaysNothingAboutThePage() {
        let url = URL(string: "https://aunicalogin.polimi.it/aunicalogin/aunicalogin.jsp")
        var facts = PolimiPageFacts()
        facts.asksForCredentials = true
        #expect(RecmanWebSession.entryEvent(afterProbe: .success(facts), load: 3, url: url) == .loadFinished(id: 3, url: url, facts: facts))
        #expect(RecmanWebSession.entryEvent(afterProbe: .failure(RecmanBrowserError.unrecognized), load: 3, url: url) == .loadFinished(id: 3, url: url, facts: PolimiPageFacts()))
        #expect(RecmanWebSession.entryEvent(afterProbe: .failure(RecmanBrowserError.unavailable), load: 3, url: url) == nil)
        #expect(RecmanWebSession.entryEvent(afterProbe: .failure(CancellationError()), load: 3, url: url) == nil)
    }

    /// A background entry whose probe of the login page stalls ends as "Polimi isn't responding"
    /// at the deadline, as before scripts were bounded, not as "sign in again": treating the
    /// timeout as a page with no facts would make the login page look like a dead end (#112 review).
    @Test func aStalledProbeOnTheLoginPageEndsAtTheDeadline() {
        let url = URL(string: "https://aunicalogin.polimi.it/aunicalogin/aunicalogin.jsp")
        var navigator = RecmanEntryNavigator(mode: .background)
        #expect(navigator.handle(.loadStarted(id: 1)) == [.scheduleStall(generation: 1, delay: RecmanEntryNavigator.stallPatience)])
        if let event = RecmanWebSession.entryEvent(afterProbe: .failure(RecmanBrowserError.unavailable), load: 1, url: url) {
            for command in navigator.handle(event) {
                if case .schedulePatience(let id, _) = command { _ = navigator.handle(.patienceElapsed(id: id)) }
            }
        }
        #expect(!navigator.isFinished)
        #expect(navigator.handle(.deadlineElapsed) == [.finish(.timedOut)])
    }
}
