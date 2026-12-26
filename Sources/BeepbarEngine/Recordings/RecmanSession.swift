#if canImport(BeepbarCore)
// The Mac's probe scripts compile this file into one module with Core's sources.
import BeepbarCore
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The hidden browser session that reaches Polimi's lecture-recordings archive (Recman), reads it
/// and finds a recording's Webex stream, over any `ScriptedPage`.
///
/// The one copy of the flow (#488): the Mac's `RecmanWebSession` is this class over a WKWebView, the
/// Windows app over a WebView2. `@_spi(Testing)` members are for the hosts' tests and the probe.
/// How an entry is going is decided by
/// `RecmanEntryNavigator`, what result pages mean by `RecmanArchiveListing`, the stream lookup by
/// `WebexStreamResolver`, all in Core.
///
/// - Everything here exists only between `open(cookies:)` and `close()`.
/// - One operation runs at a time: starting one interrupts the previous (which throws
///   `CancellationError`), and every step checks it is still the current operation before touching
///   the page. Interrupting reaches scripts still waiting for the browser (#112).
/// - Nothing polls: every wait ends on a page event or on one deadline from the engine clock.
/// - Logged lines are step names and hosts only: never an address, a cookie, a title or the email.
@PageActor public final class RecmanSession: ScriptedPageDelegate, RecordingsBrowser {
    public struct Timing: Sendable, Equatable {
        /// How long a script-triggered page load (a search, "prossima", a preview) may take.
        public var load: Duration = .seconds(30)
        /// How long one page script may take to answer.
        public var script: Duration = .seconds(10)
        /// How long the hidden Webex sign-in may sit on one page with nothing happening.
        public var webexStall: Duration = .seconds(30)
        /// The most the hidden part of a Webex sign-in may take in total.
        public var webexHidden: Duration = .seconds(60)
        /// How long the ticket may take once Webex sends the sign-in back to the playback page.
        public var webexPlaybackGrace: Duration = .seconds(5)

        public init() {}
    }

    /// An answer longer than this is not one the engine's scripts produce (a hundred result rows
    /// are a few tens of KB).
    static let answerLimit = 1 << 20
    /// Where the page goes after a Webex sign-in, so no Webex page keeps running.
    static let blankPage = URL(string: "about:blank")!
    /// Where a warm-up's Webex sign-in is sent back to: a playback page of no recording.
    private static let renewalReturnPage = WebexPlayerLink.playbackPage(fromPlayerURL: URL(string: "https://\(WebexSite.host)/webappng/sites/\(WebexSite.name)/recording/playback/00000000000000000000000000000000")!)!

    private let makePage: @PageActor () -> any ScriptedPage
    /// Replaced only before `open`, by a host's tests.
    @_spi(Testing) public var transport: any WebexHTTPTransport
    private let clock: any EngineClock
    private let log: any EngineLog
    public var timing: Timing
    @_spi(Testing) public var listingAttempts = 2
    @_spi(Testing) public var listingPageLimit = RecmanArchiveListing.maximumPages

    private var browserPage: (any ScriptedPage)?
    /// Main-frame loads, numbered as `RecmanEntryNavigator` expects: a new number when a load
    /// starts and each time it is redirected, so the facts or a timer of an older page are stale.
    private var loadID = 0
    private var currentNavigation: UInt64?

    private var operationID = 0
    private var entry: Entry?
    private var loadWaiter: LoadWaiter?
    private var capturingPlayback = false
    private var capturedPlayback: URL?
    /// Whether the last preview lookup ended because the archive answered with a 5xx.
    private var previewRejectedByServer = false
    private var pendingScripts: [BoundedScriptCall<String?>] = []
    /// The most recent script call, kept after it ends so tests see what the browser delivered late.
    @_spi(Testing) public private(set) var lastScriptCall: BoundedScriptCall<String?>?
    @_spi(Testing) public var hasPendingScript: Bool { !pendingScripts.isEmpty }
    /// Main-frame loads of a Webex playback page cancelled during a sign-in.
    @_spi(Testing) public private(set) var cancelledPlaybackPages = 0
    @_spi(Testing) public let webexPages = WebexPlaybackPageMemory()
    private var webexLogin: WebexLogin?
    private var streamWork: Task<RecordingStream, Error>?

    /// `makePage` is called on `open`, and again only if an operation runs on a closed session.
    public init(makePage: @escaping @PageActor () -> any ScriptedPage, transport: any WebexHTTPTransport,
                clock: any EngineClock, log: any EngineLog, timing: Timing = Timing()) {
        self.makePage = makePage
        self.transport = transport
        self.clock = clock
        self.log = log
        self.timing = timing
    }

    public var isOpen: Bool { browserPage != nil }

    // MARK: Operations

    /// Starts a fresh, empty page holding `cookies` (the saved Polimi session, if any).
    public func open(cookies: [HTTPCookie]) async {
        close()
        transport.start()
        await currentPage().setCookies(cookies)
        trace("opened with \(cookies.count) cookies")
    }

    public func cookies() async -> [HTTPCookie] {
        guard let page = browserPage else { return [] }
        return await page.cookies()
    }

    /// Gets to the archive with the user's help: the window appears only if Polimi asks for the
    /// user. Throws `CancellationError` if the user closes it.
    public func signIn() async throws {
        let operation = beginOperation()
        switch await enter(.interactive, operation: operation) {
        case .archive: return
        case .cancelled: throw CancellationError()
        case .failed: throw RecmanBrowserError.unavailable
        // Interactive entries hand dead ends to the user instead of ending on them.
        case .needsUser, .unrecognized, .timedOut: throw RecmanBrowserError.unrecognized
        }
    }

    /// Gets onto the archive ahead of a Play, unless the page already shows it. Never opens a
    /// window.
    public func warmArchive() async throws {
        let operation = beginOperation()
        if try await isOnArchive(operation: operation) { return }
        try await enterInBackground(operation: operation)
    }

    /// The warm-up's Webex sign-in: forgets the ticket, then signs in hidden, never interactive.
    /// Leaves the page blank.
    public func renewWebexTicket(email: PolimiEmail) async throws {
        let operation = beginOperation()
        diagnose("warm: webex ticket renewal start")
        await forgetWebexTicket()
        try ensureCurrent(operation)
        try await signInToWebex(loginURL: WebexSignIn.loginURL(playbackPage: Self.renewalReturnPage, email: email), interactive: false, operation: operation)
    }

    /// Every recording of one course and year. Never asks the user: a lapsed Polimi session
    /// throws `needsSignIn`.
    public func recordings(for key: RecmanCourseKey) async throws -> [RecmanRecording] {
        let operation = beginOperation()
        // A second attempt starts over from a fresh entry: the Recman session can lapse between
        // two uses even when the single sign-on is still alive.
        for attempt in 1...max(1, listingAttempts) {
            if attempt == 2 {
                trace("search left the archive: starting over")
                try await enterInBackground(operation: operation)
            } else if try await !isOnArchive(operation: operation) {
                try await enterInBackground(operation: operation)
            }
            do {
                return try await search(key, operation: operation)
            } catch is LeftTheSearch where attempt < listingAttempts {
                continue
            } catch is LeftTheSearch {
                throw RecmanBrowserError.unrecognized
            }
        }
        throw RecmanBrowserError.unrecognized
    }

    /// The Webex player of a recording.
    public func playbackURL(for recording: RecmanRecording) async throws -> URL {
        // A lesson added by its Webex link is its own player link: no archive session needed, so
        // no operation interrupts the running one.
        if ManualWebexLesson.isManual(recording) {
            guard let link = ManualWebexLesson.playerLink(for: recording) else { throw RecmanBrowserError.playbackUnavailable }
            return link
        }
        let operation = beginOperation()
        guard RecmanURLPolicy.previewTransferID(recording.previewURL) == recording.id else { throw RecmanBrowserError.playbackUnavailable }
        let enteredHere: Bool
        if try await !isOnArchive(operation: operation) {
            try await enterInBackground(operation: operation)
            enteredHere = true
        } else {
            enteredHere = false
        }
        do {
            return try await previewPlayerLink(for: recording, operation: operation)
        } catch RecmanBrowserError.unavailable where !enteredHere && previewRejectedByServer {
            // The page shown can be a snapshot from before a sleep, its archive session gone and
            // answered with 500: enter once more and ask once more.
            diagnose("stream: step=archive-reentry reason=status-5xx")
            do {
                try await enterInBackground(operation: operation)
            } catch {
                diagnose("stream: step=archive-reentry result=\(RecmanSessionRules.reentryResult(error))")
                switch error {
                case is CancellationError, RecmanBrowserError.needsSignIn: throw error
                // The truthful cause is the 5xx that started it.
                default: throw RecmanBrowserError.unavailable
                }
            }
            diagnose("stream: step=archive-reentry result=archive")
            return try await previewPlayerLink(for: recording, operation: operation)
        }
    }

    /// The recording's stream: the player link, then Webex's stream API, signing in to Webex once
    /// with `email` if needed. Only for a Play the user asked for: a window may appear.
    public func stream(for recording: RecmanRecording, email: PolimiEmail?) async throws -> RecordingStream {
        let player: URL
        do {
            player = try await playbackURL(for: recording)
        } catch {
            diagnose("stream: step=archive-player-link failed error=\(PlaybackDiagnostics.errorName(error))")
            throw error
        }
        diagnose("stream: step=archive-player-link found form=\(WebexPlayerLink.isLoader(player) ? "loader" : "other")")
        PlaybackTimeline.shared.detail("link")
        do {
            var result = try await stream(player: player, email: email)
            result.player = player
            return result
        } catch is CancellationError {
            // Never wrapped: cancellation stays recognizable to every `is CancellationError`.
            throw CancellationError()
        } catch {
            throw RecmanStreamFailure(player: player, underlying: error)
        }
    }

    /// Reuses the active lecture's validated player before returning to Recman.
    public func recoverStream(for recording: RecmanRecording, player: URL, email: PolimiEmail?) async throws -> RecordingStream {
        guard RecmanURLPolicy.playbackURL(player) == player else { return try await stream(for: recording, email: email) }
        do {
            var result = try await stream(player: player, email: email)
            result.player = player
            return result
        } catch RecmanBrowserError.playbackUnavailable {
            do {
                return try await stream(for: recording, email: email)
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as RecmanStreamFailure {
                throw failure
            } catch {
                throw RecmanStreamFailure(player: player, underlying: error)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw RecmanStreamFailure(player: player, underlying: error)
        }
    }

    /// The stream of a lecture the student has only shown an intent to play: never signs in and
    /// never shows a window.
    public func prepareStream(for recording: RecmanRecording, player remembered: URL?) async throws -> RecordingStream {
        // No email on purpose: the resolver stops with `needsEmail` where it would sign in.
        if let remembered, RecmanURLPolicy.playbackURL(remembered) == remembered {
            do {
                var result = try await stream(player: remembered, email: nil, interactive: false)
                result.player = remembered
                return result
            } catch RecmanBrowserError.playbackUnavailable {
                // The remembered link is stale: ask the archive, as a Play does.
            }
        }
        let player = try await playbackURL(for: recording)
        PlaybackTimeline.shared.detail("link")
        var result = try await stream(player: player, email: nil, interactive: false)
        result.player = player
        return result
    }

    /// What Webex says about a lesson added by link: never signs in, never shows a window.
    public func quietStream(for recording: RecmanRecording) async throws -> RecordingStream {
        guard let player = ManualWebexLesson.playerLink(for: recording) else { throw RecmanBrowserError.playbackUnavailable }
        return try await stream(player: player, email: nil, interactive: false)
    }

    /// The stream of the player link `player`, as an operation of its own.
    @_spi(Testing) public func stream(player: URL, email: PolimiEmail?, interactive: Bool = true) async throws -> RecordingStream {
        let operation = beginOperation()
        let resolver = WebexStreamResolver(
            transport: transport,
            pageMemory: webexPages,
            trace: { [weak self] in self?.trace($0) },
            diagnose: { [weak self] in self?.diagnose($0) })
        let driver = WebexSignInDriver(
            cookies: { [weak self] in await self?.cookies() ?? [] },
            forgetTicket: { [weak self] in await self?.forgetWebexTicket() },
            signIn: { [weak self] url in
                guard let self else { throw CancellationError() }
                try await self.signInToWebex(loginURL: url, interactive: interactive, operation: operation)
            },
            ensureCurrent: { [weak self] in
                guard let self else { throw CancellationError() }
                try self.ensureCurrent(operation)
            })
        let work = Task { try await resolver.stream(player: player, email: email, driver: driver) }
        streamWork = work
        defer { if streamWork == work { streamWork = nil } }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// Stops whatever is running and discards the page and its cookies.
    public func close() {
        interruptPending()
        operationID += 1
        if let page = browserPage {
            page.delegate = nil
            page.stopLoading()
            page.close()
        }
        browserPage = nil
        currentNavigation = nil
        webexPages.removeAll()
        transport.finish()
    }

    // MARK: Signing in to Webex

    /// A Webex sign-in in progress: whether the user has the window, and whoever awaits the
    /// outcome. It ends exactly once.
    @PageActor private final class WebexLogin {
        let loginURL: URL
        let interactive: Bool
        var windowShown = false
        /// Webex sent the page back to the playback page (cancelled): the chain is over.
        var reachedPlayback = false
        var stall: Task<Void, Never>?
        var deadline: Task<Void, Never>?
        var playbackGrace: Task<Void, Never>?
        private(set) var result: Result<Void, Error>?
        /// Why it ended, as a stable word for the Play diagnostics.
        private(set) var endReason: String?
        /// The hosts of the main-frame hops so far, never an address.
        private(set) var trail: [String] = []
        static let maxTrail = 24
        private var continuation: CheckedContinuation<Void, Error>?

        func noteHop(_ host: String) {
            guard trail.last != host, trail.count < Self.maxTrail else { return }
            trail.append(host)
        }

        init(loginURL: URL, interactive: Bool) {
            self.loginURL = loginURL
            self.interactive = interactive
        }

        var isFinished: Bool { result != nil }

        func finish(_ result: Result<Void, Error>, reason: String) {
            guard self.result == nil else { return }
            self.result = result
            endReason = reason
            stall?.cancel()
            deadline?.cancel()
            playbackGrace?.cancel()
            continuation?.resume(with: result)
            continuation = nil
        }

        func wait() async throws {
            if let result { return try result.get() }
            try await withCheckedThrowingContinuation { continuation = $0 }
        }
    }

    /// Deletes the Webex `ticket`: the API just refused it, and leaving it there would make the
    /// next sign-in look done before it started.
    @_spi(Testing) public func forgetWebexTicket() async {
        guard let page = browserPage else { return }
        for cookie in await page.cookies() where WebexSignIn.isTicket(cookie) {
            await page.deleteCookie(cookie)
        }
    }

    /// Signs in to Webex in the hidden page through `loginURL`, and returns once a Webex `ticket`
    /// is in the store. While hidden only the sign-in chain's hosts load, and the final hop to the
    /// playback page is always cancelled. Done is decided on the cookie store, checked on loads,
    /// redirects and cookie changes, never on a polling timer. The user is needed when a page asks
    /// for credentials, when the chain sits still for `timing.webexStall`, or when it is still
    /// hidden after `timing.webexHidden`: an interactive sign-in then shows the window, otherwise
    /// it throws `needsSignIn`. Whatever the outcome, the page then goes to `about:blank`.
    private func signInToWebex(loginURL: URL, interactive: Bool, operation: Int) async throws {
        try ensureCurrent(operation)
        guard browserPage != nil else { throw CancellationError() }
        let login = WebexLogin(loginURL: loginURL, interactive: interactive)
        webexLogin = login
        defer {
            if webexLogin === login { webexLogin = nil }
            // Only while this operation is still the current one: a newer one already drives the
            // page, and a blank load would cancel its own.
            if operation == operationID {
                browserPage?.stopLoading()
                browserPage?.load(Self.blankPage)
            }
            browserPage?.hide()
        }
        trace("signing in to Webex at \(RecmanSessionRules.redacted(loginURL))")
        login.deadline = after(timing.webexHidden) { [weak self] in
            self?.trace("Webex sign-in still hidden at its deadline")
            self?.webexLoginNeedsUser(login, cause: "deadline", restartWithoutHint: true)
        }
        restartStall(login)
        let page = currentPage()
        page.stopLoading()
        page.load(loginURL)
        do {
            try await withTaskCancellationHandler {
                try await login.wait()
            } onCancel: {
                Task { @PageActor in login.finish(.failure(CancellationError()), reason: "task-cancelled") }
            }
        } catch {
            diagnose("stream: step=sign-in ended result=\(login.endReason ?? "unknown") window=\(login.windowShown ? "shown" : "hidden") error=\(PlaybackDiagnostics.errorName(error)) trail=\(login.trail.joined(separator: ">"))")
            throw error
        }
        diagnose("stream: step=sign-in ended result=\(login.endReason ?? "unknown") window=\(login.windowShown ? "shown" : "hidden") trail=\(login.trail.joined(separator: ">"))")
        try ensureCurrent(operation)
    }

    /// Runs a Webex sign-in as an operation of its own, for tests.
    @_spi(Testing) public func runWebexSignIn(loginURL: URL, interactive: Bool) async throws {
        let operation = beginOperation()
        try await signInToWebex(loginURL: loginURL, interactive: interactive, operation: operation)
    }

    private func restartStall(_ login: WebexLogin) {
        guard !login.windowShown, !login.isFinished else { return }
        login.stall?.cancel()
        login.stall = after(timing.webexStall) { [weak self] in
            self?.trace("Webex sign-in stalled")
            self?.webexLoginNeedsUser(login, cause: "stall", restartWithoutHint: true)
        }
    }

    /// The hidden sign-in can't go on alone. With `restartWithoutHint` on a Webex page, the window
    /// opens on Webex's login again without the email hint: the page it stalled on gives the user
    /// nothing to act on.
    private func webexLoginNeedsUser(_ login: WebexLogin, cause: String, restartWithoutHint: Bool = false) {
        guard webexLogin === login, !login.isFinished, !login.windowShown else { return }
        if login.reachedPlayback {
            login.finish(.failure(RecmanBrowserError.playbackUnavailable), reason: "back-at-playback-without-ticket after=\(cause)")
            return
        }
        guard login.interactive else {
            login.finish(.failure(RecmanBrowserError.needsSignIn), reason: "needs-user cause=\(cause)")
            return
        }
        diagnose("stream: step=sign-in needs-user cause=\(cause) page=\(WebexSignInNavigation.diagnosticHost(browserPage?.url))")
        trace("Webex sign-in needs the user: showing the sign-in window")
        login.windowShown = true
        login.stall?.cancel()
        login.deadline?.cancel()
        browserPage?.showToUser()
        // Only from a Webex page: a stall on Polimi's side (a 2FA push waiting for approval) is
        // the user's to finish where it is.
        if restartWithoutHint, let page = browserPage, WebexSignIn.isWebexLoginPage(page.url) {
            page.stopLoading()
            page.load(WebexSignIn.withoutEmailHint(login.loginURL))
        }
    }

    private func checkWebexTicket(_ login: WebexLogin) {
        guard let page = browserPage, !login.isFinished else { return }
        Task { [weak self] in
            let cookies = await page.cookies()
            guard let self, self.webexLogin === login, WebexSignIn.isSignedIn(cookies: cookies) else { return }
            self.trace("signed in to Webex")
            login.finish(.success(()), reason: login.reachedPlayback ? "ticket at-playback-page" : "ticket")
        }
    }

    private func webexPageFinished(_ login: WebexLogin, url: URL?) {
        checkWebexTicket(login)
        restartStall(login)
        guard !login.windowShown else { return }
        let operation = operationID
        Task { [weak self] in
            guard let self else { return }
            let facts = try? await self.pageFacts(operation: operation)
            guard self.webexLogin === login, !login.isFinished else { return }
            self.trace("loaded \(RecmanSessionRules.redacted(url)), asks credentials \(facts?.asksForCredentials ?? false)")
            if facts?.asksForCredentials == true { self.webexLoginNeedsUser(login, cause: "credentials") }
        }
    }

    // MARK: Entering the archive

    /// An entry in progress: the navigator's state, its timers and whoever awaits its outcome.
    @PageActor private final class Entry {
        var navigator: RecmanEntryNavigator
        var timers: [Task<Void, Never>] = []
        var outcome: RecmanEntryNavigator.Outcome?
        var continuation: CheckedContinuation<RecmanEntryNavigator.Outcome, Never>?

        init(mode: RecmanEntryNavigator.Mode) {
            navigator = RecmanEntryNavigator(mode: mode)
        }
    }

    private func enter(_ mode: RecmanEntryNavigator.Mode, operation: Int) async -> RecmanEntryNavigator.Outcome {
        guard operation == operationID else { return .cancelled }
        let entry = Entry(mode: mode)
        self.entry = entry
        trace("entering (\(mode == .background ? "background" : "interactive"))")
        note("Archive entry started mode=\(mode == .background ? "background" : "interactive")")
        entry.timers.append(after(RecmanEntryNavigator.deadline) { [weak self] in
            self?.feed(.deadlineElapsed, to: entry)
        })
        let page = currentPage()
        page.stopLoading()
        apply(entry.navigator.begin(), to: entry)
        page.load(PolimiPage.entryURL)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let outcome = entry.outcome {
                    continuation.resume(returning: outcome)
                } else {
                    entry.continuation = continuation
                }
            }
        } onCancel: {
            Task { @PageActor [weak self] in self?.feed(.cancelled, to: entry) }
        }
    }

    private func enterInBackground(operation: Int) async throws {
        let outcome = await enter(.background, operation: operation)
        try ensureCurrent(operation)
        switch outcome {
        case .archive: return
        case .needsUser: throw RecmanBrowserError.needsSignIn
        case .unrecognized: throw RecmanBrowserError.unrecognized
        case .timedOut, .failed: throw RecmanBrowserError.unavailable
        case .cancelled: throw CancellationError()
        }
    }

    /// Events for an entry that already ended (a late timer or probe) are dropped here.
    private func feed(_ event: RecmanEntryNavigator.Event, to entry: Entry) {
        guard self.entry === entry else { return }
        apply(entry.navigator.handle(event), to: entry)
    }

    private func apply(_ commands: [RecmanEntryNavigator.Command], to entry: Entry) {
        for command in commands {
            switch command {
            case .scheduleStall(let generation, let delay):
                entry.timers.append(after(delay) { [weak self] in
                    self?.feed(.stallElapsed(generation: generation), to: entry)
                })
            case .restartLoad(let attempt):
                trace("entry load stalled; restarting (attempt \(attempt))")
                note("Archive entry stalled, restarting attempt=\(attempt)")
                guard let page = browserPage else { break }
                page.stopLoading()
                page.load(PolimiPage.entryURL)
            case .schedulePatience(let id, let delay):
                entry.timers.append(after(delay) { [weak self] in
                    self?.feed(.patienceElapsed(id: id), to: entry)
                })
            case .showWindow:
                trace("showing the sign-in window")
                browserPage?.showToUser()
            case .finish(let outcome):
                trace("entry ended: \(outcome)")
                note("Archive entry ended outcome=\(outcome)")
                entry.timers.forEach { $0.cancel() }
                entry.timers = []
                self.entry = nil
                if outcome != .archive { browserPage?.stopLoading() }
                browserPage?.hide()
                entry.outcome = outcome
                entry.continuation?.resume(returning: outcome)
                entry.continuation = nil
            }
        }
    }

    // MARK: Reading the archive

    /// The page after a search or "prossima" is no longer this search's results: the Recman
    /// session lapsed. `recordings(for:)` starts over once.
    private struct LeftTheSearch: Error {}

    private func search(_ key: RecmanCourseKey, operation: Int) async throws -> [RecmanRecording] {
        switch try await submit(PageScript(RecmanScripts.clearColumnFilters), operation: operation) {
        case "clean": break
        case "submitted": guard try await isOnArchive(operation: operation) else { throw LeftTheSearch() }
        default: throw RecmanBrowserError.unrecognized
        }
        let query = PageScript(RecmanScripts.search, arguments: ["code": key.courseCode, "year": String(key.academicYear)])
        switch try await submit(query, operation: operation) {
        case "submitted": break
        case "missingYear": throw RecmanBrowserError.yearUnavailable
        default: throw RecmanBrowserError.unrecognized
        }
        // Before the listing starts, since changing the page size goes back to page one.
        switch try await submit(PageScript(RecmanScripts.hundredPerPage), operation: operation) {
        case "submitted", "unchanged": break
        default: throw RecmanBrowserError.unrecognized
        }
        var listing = RecmanArchiveListing(key: key)
        var pages = 0
        while true {
            guard try await isOnArchive(operation: operation) else { throw LeftTheSearch() }
            let results: RecmanResultsPage
            do {
                let answer = try await evaluate(PageScript(RecmanScripts.resultsPage), operation: operation)
                try requirePolimiOrigin()
                results = try RecmanResultsPage.decode(answer)
            } catch is RecmanRecordingParser.ParseError {
                throw RecmanBrowserError.unrecognized
            }
            trace("results page: \(results.recordings.count) rows, total \(results.declaredTotal.map(String.init) ?? "none"), next \(results.hasNext)")
            let more: Bool
            do {
                more = try listing.add(results)
            } catch RecmanArchiveListing.ListingError.notThisSearch {
                throw LeftTheSearch()
            } catch RecmanArchiveListing.ListingError.incompatiblePage {
                throw RecmanBrowserError.unrecognized
            } catch {
                throw RecmanBrowserError.incomplete
            }
            pages += 1
            guard more else { return listing.recordings }
            guard pages < listingPageLimit else { throw RecmanBrowserError.incomplete }
            guard try await submit(PageScript(RecmanScripts.nextPage), operation: operation) == "submitted" else { throw RecmanBrowserError.incomplete }
        }
    }

    private func previewPlayerLink(for recording: RecmanRecording, operation: Int) async throws -> URL {
        previewRejectedByServer = false
        capturingPlayback = true
        capturedPlayback = nil
        defer { capturingPlayback = false }
        let waiter = startWaiting()
        defer { stopWaiting(waiter) }
        currentPage().load(recording.previewURL)
        do {
            try await wait(for: waiter, operation: operation)
        } catch RecmanBrowserError.unrecognized {
            // The preview went somewhere the policy refused: not a player BeepBar can open.
            throw RecmanBrowserError.playbackUnavailable
        }
        if let capturedPlayback { return capturedPlayback }
        let answer = try await evaluate(PageScript(RecmanScripts.playbackLink), operation: operation)
        if let link = URL(string: answer), let player = RecmanURLPolicy.playbackURL(link) {
            try requirePolimiOrigin()
            return player
        }
        if PolimiPage.classify(browserPage?.url, facts: try await pageFacts(operation: operation)) == .needsUser {
            throw RecmanBrowserError.needsSignIn
        }
        throw RecmanBrowserError.playbackUnavailable
    }

    /// What is read as the archive's data must come from a Polimi page over https: a page that
    /// moved elsewhere while the script ran is not believed.
    private func requirePolimiOrigin() throws {
        guard let url = browserPage?.url, url.scheme?.lowercased() == "https",
              url.host?.lowercased().hasSuffix(".polimi.it") == true else { throw RecmanBrowserError.unrecognized }
    }

    private func isOnArchive(operation: Int) async throws -> Bool {
        guard let page = browserPage, RecmanSessionRules.archiveProbeCanAnswer(url: page.url, isLoading: page.isLoading) else { return false }
        return PolimiPage.classify(page.url, facts: try await pageFacts(operation: operation)) == .archive
    }

    private func pageFacts(operation: Int) async throws -> PolimiPageFacts {
        PolimiPageFacts.decode(try await evaluate(PageScript(RecmanScripts.pageFacts), operation: operation)) ?? PolimiPageFacts()
    }

    // MARK: Driving the page

    /// A page load something is waiting for: the first main-frame load to finish after `after`.
    /// It can finish before anyone awaits it, so the result is kept until `wait()`.
    @PageActor private final class LoadWaiter {
        let after: Int
        private var result: Result<Void, Error>?
        private var continuation: CheckedContinuation<Void, Error>?

        init(after: Int) {
            self.after = after
        }

        func resolve(_ result: Result<Void, Error>) {
            guard self.result == nil else { return }
            self.result = result
            continuation?.resume(with: result)
            continuation = nil
        }

        func wait() async throws {
            if let result { return try result.get() }
            try await withCheckedThrowingContinuation { continuation = $0 }
        }
    }

    private func startWaiting() -> LoadWaiter {
        let waiter = LoadWaiter(after: loadID)
        loadWaiter?.resolve(.failure(CancellationError()))
        loadWaiter = waiter
        return waiter
    }

    private func stopWaiting(_ waiter: LoadWaiter) {
        if loadWaiter === waiter { loadWaiter = nil }
    }

    private func wait(for waiter: LoadWaiter, operation: Int) async throws {
        let timeout = after(timing.load) { [weak self] in
            self?.trace("page load timed out")
            waiter.resolve(.failure(RecmanBrowserError.unavailable))
        }
        defer { timeout.cancel() }
        try await withTaskCancellationHandler {
            try await waiter.wait()
        } onCancel: {
            Task { @PageActor in waiter.resolve(.failure(CancellationError())) }
        }
        try ensureCurrent(operation)
    }

    /// Runs a script that may press one of the page's controls. When it answers "submitted",
    /// waits for the page that control loads.
    private func submit(_ script: PageScript, operation: Int) async throws -> String {
        let waiter = startWaiting()
        defer { stopWaiting(waiter) }
        let status = try await evaluate(script, operation: operation)
        guard status == "submitted" else { return status }
        try await wait(for: waiter, operation: operation)
        return status
    }

    /// Runs a script. The call ends exactly once, with the first of the browser's answer, an
    /// interruption (`close()`, a newer operation, the task cancelled) or `timing.script`; a
    /// later answer is dropped (#112).
    private func evaluate(_ script: PageScript, operation: Int) async throws -> String {
        try ensureCurrent(operation)
        guard let page = browserPage else { throw CancellationError() }
        let call = BoundedScriptCall<String?>()
        pendingScripts.append(call)
        lastScriptCall = call
        defer { pendingScripts.removeAll { $0 === call } }
        // The completion captures `call` and nothing else, so a callback the browser keeps forever
        // does not keep this session or its page alive.
        page.run(script) { call.answer($0) }
        let clock = self.clock
        let outcome = await call.wait(timeout: timing.script) { delay in
            try await clock.sleep(until: clock.now().addingTimeInterval(delay.timeInterval))
        }
        try ensureCurrent(operation)
        switch outcome {
        case .answered(let answer?):
            guard answer.utf8.count <= Self.answerLimit else { throw RecmanBrowserError.unrecognized }
            return answer
        case .answered(nil): throw RecmanBrowserError.unrecognized
        case .interrupted: throw CancellationError()
        case .timedOut:
            trace("script timed out")
            throw RecmanBrowserError.unavailable
        }
    }

    /// Runs the archive check as an operation of its own, without going on to enter.
    @_spi(Testing) public func probeArchive() async throws -> Bool {
        let operation = beginOperation()
        return try await isOnArchive(operation: operation)
    }

    /// Reaches the archive without the user, or throws as `recordings(for:)` would. For the probe,
    /// which times a warm entry alone.
    @_spi(Testing) public func reachArchive() async throws {
        let operation = beginOperation()
        try await enterInBackground(operation: operation)
    }

    /// Runs `script` as an operation of its own, for tests.
    @_spi(Testing) public func runScript(_ script: PageScript) async throws -> String {
        let operation = beginOperation()
        return try await evaluate(script, operation: operation)
    }

    private func beginOperation() -> Int {
        interruptPending()
        operationID += 1
        return operationID
    }

    private func ensureCurrent(_ operation: Int) throws {
        try Task.checkCancellation()
        guard operation == operationID else { throw CancellationError() }
    }

    /// Ends whatever the previous operation was waiting for.
    private func interruptPending() {
        if let entry { feed(.cancelled, to: entry) }
        webexLogin?.finish(.failure(CancellationError()), reason: "superseded")
        streamWork?.cancel()
        loadWaiter?.resolve(.failure(CancellationError()))
        loadWaiter = nil
        capturingPlayback = false
        // Emptied before interrupting: each resumed `evaluate` removes its own call from the list.
        let scripts = pendingScripts
        pendingScripts = []
        scripts.forEach { $0.interrupt() }
    }

    private func playbackFound(_ url: URL) {
        trace("player found")  // its address carries the recording id
        capturedPlayback = url
        capturingPlayback = false
        browserPage?.stopLoading()
        loadWaiter?.resolve(.success(()))
    }

    private func currentPage() -> any ScriptedPage {
        if let browserPage { return browserPage }
        let made = makePage()
        made.delegate = self
        browserPage = made
        return made
    }

    /// One deadline on the engine clock, fixed when it is armed. Cancel the task to disarm it.
    private func after(_ delay: Duration, _ action: @escaping @PageActor () -> Void) -> Task<Void, Never> {
        let clock = self.clock
        let deadline = clock.now().addingTimeInterval(delay.timeInterval)
        return Task {
            do { try await clock.sleep(until: deadline) } catch { return }
            action()
        }
    }

    // MARK: ScriptedPageDelegate

    public func page(_ page: any ScriptedPage, didReport event: PageEvent) {
        guard page === self.browserPage else { return }
        switch event {
        case .loadStarted(let navigation):
            loadID += 1
            currentNavigation = navigation
            if let entry { feed(.loadStarted(id: loadID), to: entry) }
            if let webexLogin { restartStall(webexLogin) }
        case .loadRedirected(let navigation):
            guard navigation == currentNavigation else { return }
            loadID += 1
            if let entry { feed(.loadStarted(id: loadID), to: entry) }
            if let webexLogin {
                restartStall(webexLogin)
                checkWebexTicket(webexLogin)
            }
        case .loadFinished(let navigation):
            guard navigation == currentNavigation else { return }
            loadFinished(url: page.url)
        case .loadFailed(let navigation):
            guard navigation == currentNavigation else { return }
            trace("load failed")
            loadWaiter?.resolve(.failure(RecmanBrowserError.unavailable))
            loadWaiter = nil
            if let entry { feed(.loadFailed(id: loadID), to: entry) }
            // With the window up a failed load is the user's to retry, as in a browser.
            if let webexLogin, !webexLogin.windowShown {
                webexLogin.finish(.failure(RecmanBrowserError.unavailable), reason: "load-failed")
            }
        case .processEnded:
            processEnded(page)
        case .cookiesChanged:
            if let webexLogin { checkWebexTicket(webexLogin) }
        case .windowClosed:
            if let entry { feed(.windowClosed, to: entry) }
            webexLogin?.finish(.failure(CancellationError()), reason: "window-closed")
        }
    }

    private func loadFinished(url: URL?) {
        let id = loadID
        if let waiter = loadWaiter, id > waiter.after {
            loadWaiter = nil
            waiter.resolve(.success(()))
        }
        if let webexLogin {
            webexPageFinished(webexLogin, url: url)
            return
        }
        guard let entry else {
            trace("loaded \(RecmanSessionRules.redacted(url))")
            return
        }
        // Before the probe: the page has loaded, so the stall timer must not restart it.
        feed(.loadArrived(id: id), to: entry)
        let operation = operationID
        Task { [weak self] in
            guard let self else { return }
            let probe: Result<PolimiPageFacts, Error>
            do { probe = .success(try await self.pageFacts(operation: operation)) } catch { probe = .failure(error) }
            guard let event = RecmanSessionRules.entryEvent(afterProbe: probe, load: id, url: url) else {
                self.trace("loaded \(RecmanSessionRules.redacted(url)), page probe gave no answer")
                return
            }
            if case .loadFinished(_, _, let facts) = event {
                self.trace("loaded \(RecmanSessionRules.redacted(url)), \(PolimiPage.classify(url, facts: facts)), archive form \(facts.hasArchiveForm), redirect form \(facts.hasAutomaticRedirectForm), asks credentials \(facts.asksForCredentials)")
            }
            self.feed(event, to: entry)
        }
    }

    private func processEnded(_ page: any ScriptedPage) {
        trace("web content process ended")
        loadWaiter?.resolve(.failure(RecmanBrowserError.unavailable))
        loadWaiter = nil
        if let webexLogin {
            if webexLogin.windowShown {
                page.load(WebexSignIn.withoutEmailHint(webexLogin.loginURL))
            } else {
                webexLogin.finish(.failure(RecmanBrowserError.unavailable), reason: "web-process-ended")
            }
            return
        }
        guard let entry else { return }
        if entry.navigator.isWaitingForUser {
            page.load(PolimiPage.entryURL)
        } else {
            feed(.loadFailed(id: loadID), to: entry)
        }
    }

    public func page(_ page: any ScriptedPage, decideServerError status: Int) -> PageNavigationDecision {
        guard page === self.browserPage else { return .allow }
        if capturingPlayback, let waiter = loadWaiter, loadID > waiter.after {
            diagnose("stream: step=archive-player-link status=\(status)")
            loadWaiter = nil
            capturingPlayback = false
            previewRejectedByServer = true
            waiter.resolve(.failure(RecmanBrowserError.unavailable))
            return .cancel
        }
        // A 5xx during a background entry is an outage, not a page that looks different.
        if webexLogin == nil, let entry, entry.navigator.mode == .background {
            diagnose("entry: step=archive-entry status=\(status)")
            feed(.loadFailed(id: loadID), to: entry)
            return .cancel
        }
        return .allow
    }

    public func page(_ page: any ScriptedPage, decide navigation: PageNavigation) -> PageNavigationDecision {
        guard page === self.browserPage else { return .cancel }
        let url = navigation.url
        if let login = webexLogin {
            return decideDuringWebexLogin(login, url: url, mainFrame: navigation.isMainFrame)
        }
        if capturingPlayback, let player = RecmanURLPolicy.playbackURL(url) {
            playbackFound(player)
            return .cancel
        }
        // During a sign-in the user asked for, Polimi may send them to another site (SPID, CIE, a
        // 2FA provider) before the window is up.
        if RecmanNavigationPolicy.allows(url, mainFrame: navigation.isMainFrame, userDriven: entry?.navigator.mode == .interactive) {
            return .allow
        }
        if navigation.isMainFrame {
            trace("refused \(RecmanSessionRules.redacted(url))")
            refused(url)
        }
        return .cancel
    }

    private func decideDuringWebexLogin(_ login: WebexLogin, url: URL, mainFrame: Bool) -> PageNavigationDecision {
        let decision = WebexSignInNavigation.decide(url, mainFrame: mainFrame, userDriven: login.windowShown)
        if mainFrame { login.noteHop(WebexSignInNavigation.diagnosticHost(url) + (decision == .playbackPage ? "(playback)" : decision == .refuse ? "(refused)" : "")) }
        switch decision {
        case .allow:
            return .allow
        case .playbackPage:
            cancelledPlaybackPages += 1
            trace("Webex went back to the playback page: not loaded")
            login.reachedPlayback = true
            checkWebexTicket(login)
            if login.playbackGrace == nil, !login.isFinished {
                login.playbackGrace = after(timing.webexPlaybackGrace) { [weak self] in
                    guard let self, self.webexLogin === login, !login.isFinished else { return }
                    self.trace("back at the playback page without a Webex ticket")
                    login.finish(.failure(RecmanBrowserError.playbackUnavailable), reason: "back-at-playback-without-ticket")
                }
            }
            return .cancel
        case .refuse:
            guard mainFrame else { return .cancel }
            trace("refused \(RecmanSessionRules.redacted(url))")
            if !login.windowShown {
                login.finish(.failure(RecmanBrowserError.playbackUnavailable), reason: "refused-host host=\(WebexSignInNavigation.diagnosticHost(url))")
            }
            return .cancel
        }
    }

    /// A main-frame load the policy refused. Whatever waited for the next page won't get one.
    private func refused(_ url: URL) {
        loadWaiter?.resolve(.failure(RecmanBrowserError.unrecognized))
        loadWaiter = nil
        guard let entry else { return }
        loadID += 1
        feed(.loadStarted(id: loadID), to: entry)
        feed(.loadFinished(id: loadID, url: url, facts: PolimiPageFacts()), to: entry)
    }

    public func page(_ page: any ScriptedPage, shouldLoadNewWindow url: URL, hasTargetFrame: Bool) -> Bool {
        guard page === self.browserPage else { return false }
        if capturingPlayback, let player = RecmanURLPolicy.playbackURL(url) {
            playbackFound(player)
            return false
        }
        return !hasTargetFrame
    }

    // MARK: Logging

    private func trace(_ line: String) { log.log(.debug, "recordings: \(line)") }

    /// The few lines about an archive entry that are kept without debug logging.
    private func note(_ line: String) { log.log(.info, "recordings: \(line)") }

    /// One step of a Play, at info level so it is kept without debug logging.
    private func diagnose(_ line: String) { log.log(.info, "playback: \(line)") }
}

extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
