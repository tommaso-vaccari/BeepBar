import Foundation
import OSLog
#if canImport(BeepbarCore)
// `scripts/recman-probe.sh` compiles this file together with Core's Recordings folder into one
// module, where there is no BeepbarCore to import.
import BeepbarCore
#endif

/// A recording's stream, ready for the native player (#148). The URL is a Webex HLS playlist that
/// plays without cookies; title and duration are what Webex says about the recording, for the
/// window before the stream loads. None of them may be logged.
struct RecordingStream: Equatable, Sendable {
    let url: URL
    let title: String?
    /// The length in seconds (`WebexStreamAPI.duration`).
    let duration: TimeInterval?
    /// When it was recorded, if Webex said (`WebexStreamAPI.recordedAt`).
    var recordedAt: Date? = nil
    var player: URL? = nil
}

/// One HTTP answer, as far as native playback reads it.
struct WebexHTTPResponse: Sendable, Equatable {
    let status: Int
    /// The `Location` header, for the player link's redirect.
    let location: String?
    let body: Data
}

/// Sends one request to Webex and returns its answer without following redirects. Tests replace
/// the network with a stub `URLProtocol` through `WebexURLSessionTransport(protocolClasses:)`.
protocol WebexHTTPTransport: Sendable {
    /// Throws `WebexTransportError.tooLarge` past `limit` bytes of body, `URLError` for network
    /// failures and `CancellationError` (or `URLError.cancelled`) when the awaiting task is
    /// cancelled.
    func send(_ request: URLRequest, limit: Int) async throws -> WebexHTTPResponse
    /// Releases whatever the transport keeps between requests (idle connections). Called when the
    /// Recman browser closes. A request that reaches `send` after it throws `CancellationError`
    /// (a late request must not build a session that then lives on) until `start()`.
    func finish()
    /// The Recman browser opened: requests are allowed again.
    func start()
}

extension WebexHTTPTransport {
    func finish() {}
    func start() {}
}

enum WebexTransportError: Error, Equatable {
    case tooLarge
    case notHTTP
}

/// The real transport: a fresh ephemeral `URLSession` per request that never stores or adds a
/// cookie, never caches, never follows a redirect, and stops reading at the caller's limit.
///
/// - Cookies: `httpShouldSetCookies` off and no cookie storage, so the only cookies sent are the
///   ones the request's own Cookie header carries (`WebexStreamAPI.request`), and whatever Webex
///   sets in its answers is dropped. The Recman web view's store stays the only place that holds
///   the Webex session.
/// - Redirects: `ldr.php`'s 302 is the answer BeepBar reads (its `Location` names the playback
///   page). Following it would load the player page; following an API redirect would send the
///   ticket to wherever it points.
/// - One session while the Recman browser is open: the loader, the stream API and a repeat Play
///   reuse one connection (TLS and HTTP/2 setup is the larger part of a 80-200 ms request).
///   `finish()` (the browser closing, so the page left and the grace period ended) invalidates it,
///   so nothing, no task, delegate or socket, outlives the browser. The session is ephemeral
///   with no cookie storage and no cache, so sharing it shares no state other than sockets;
///   each request still carries its own Cookie header and its own redirect refusal.
final class WebexURLSessionTransport: WebexHTTPTransport, @unchecked Sendable {
    /// Only set in `init`; `URLSessionConfiguration` is copied by every session made from it.
    /// Readable so tests can check the no-cookie, no-cache and time-cap settings.
    let configuration: URLSessionConfiguration

    init(protocolClasses: [AnyClass]? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        // A total cap per request too: the request timeout restarts with every byte, so a server
        // trickling an answer could otherwise hold a Play (and its spinner) far longer.
        configuration.timeoutIntervalForResource = 30
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        self.configuration = configuration
    }

    private let lock = NSLock()
    private var shared: URLSession?
    /// Set by `finish()`, cleared by `start()`: after the browser closed, no new session is made.
    private var closed = false

    private func session() throws -> URLSession {
        lock.lock()
        defer { lock.unlock() }
        if closed { throw CancellationError() }
        if let shared { return shared }
        let made = URLSession(configuration: configuration)
        shared = made
        return made
    }

    func finish() {
        lock.lock()
        closed = true
        let old = shared
        shared = nil
        lock.unlock()
        old?.invalidateAndCancel()
    }

    func start() {
        lock.lock()
        closed = false
        lock.unlock()
    }

    func send(_ request: URLRequest, limit: Int) async throws -> WebexHTTPResponse {
        let refuse = RefuseRedirects()
        let (bytes, response) = try await session().bytes(for: request, delegate: refuse)
        guard let http = response as? HTTPURLResponse else { throw WebexTransportError.notHTTP }
        if http.expectedContentLength > Int64(limit) { throw WebexTransportError.tooLarge }
        // Counted as received, after decompression: a missing or false Content-Length never lets
        // more than `limit` bytes into memory.
        var body = Data()
        for try await byte in bytes {
            guard body.count < limit else { throw WebexTransportError.tooLarge }
            body.append(byte)
        }
        return WebexHTTPResponse(status: http.statusCode, location: http.value(forHTTPHeaderField: "Location"), body: body)
    }

    /// Answers every redirect with "don't follow": the task then completes with the redirect
    /// response itself.
    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }
}

/// What the resolver needs from the Recman web view, bound to one operation of
/// `RecmanWebSession` (tests pass their own).
@MainActor struct WebexSignInDriver {
    /// Every cookie of the Recman store; the resolver picks the Webex ones.
    var cookies: @MainActor () async -> [HTTPCookie]
    /// Deletes the store's Webex `ticket`, which the API just refused, so the sign-in can't count
    /// the stale one as done.
    var forgetTicket: @MainActor () async -> Void
    /// Signs in through the login URL; returns once a ticket is in the store.
    var signIn: @MainActor (URL) async throws -> Void
    /// Throws `CancellationError` once a newer operation, `close()` or a cancelled task took over.
    var ensureCurrent: @MainActor () throws -> Void
}

/// From a recording's Webex player link to its stream, per docs/recordings-native-playback.md:
///
/// 1. The player link's playback page: taken from the link itself, or from the `Location` of a
///    cookie-less, no-follow GET of `ldr.php` (`WebexPlayerLink`).
/// 2. The stream API with the Webex cookies of the Recman store (`WebexStreamAPI`).
/// 3. Signed out: a Webex sign-in in the Recman web view, hinted with the user's Polimi email,
///    then step 2 once more. Never more than one sign-in per call, so a Webex that keeps
///    refusing ends in the browser instead of a loop.
///
/// Errors, as the Recordings page reads them:
/// - `playbackUnavailable`: anything Webex answered that BeepBar doesn't recognize, or that a
///   sign-in can't fix (prevented playback, a password). The page opens the player in the
///   browser, as before #148.
/// - `needsEmail`: signed out of Webex and no confirmed Polimi email to sign in with.
/// - `unavailable`: the network failed.
/// - `CancellationError`: interrupted. Whatever the sign-in throws passes through
///   (`needsSignIn`, cancellation when the user closes the window).
///
/// The uuid, the stream address, cookies and the email never reach the trace.
///
/// Diagnostics (#148, package F fix): every step also reports one line through `diagnose`, which
/// `RecmanWebSession` writes to the unified log at notice level (category `playback`), so a Play
/// that ended in the browser says which step sent it there. A line holds only a step name, an
/// HTTP status, a decision and privacy-safe names (`PlaybackDiagnostics`,
/// `WebexStreamAPI.diagnosticFlags`, `WebexPlayerLink.diagnosticLocation`): never an address, a
/// uuid, a cookie, a title or the email. Lines are written only while a lookup runs: a Play, or the
/// quiet lookup made when a lesson is added by link (`RecmanWebSession.quietStream`, #289).
@MainActor struct WebexStreamResolver {
    let transport: WebexHTTPTransport
    /// Where the loader's answer (the playback page) is remembered, so the next Play of the same
    /// player link skips the `ldr.php` round trip. Nil: always ask the loader.
    var pageMemory: WebexPlaybackPageMemory? = nil
    var trace: @MainActor (String) -> Void = { _ in }
    var diagnose: @MainActor (String) -> Void = { _ in }

    func stream(player: URL, email: PolimiEmail?, driver: WebexSignInDriver) async throws -> RecordingStream {
        var page: WebexPlaybackPage
        var remembered = false
        if let known = pageMemory?.page(for: player) {
            page = known
            remembered = true
            diagnose("stream: step=player-link form=remembered-page")
        } else {
            page = try await playbackPage(for: player, driver: driver)
            pageMemory?.store(page, for: player)
        }
        var first = try await ask(page, attempt: "first", driver: driver)
        if remembered, case .unavailable = first {
            // A remembered page the API no longer answers for (the loader may point elsewhere
            // now): forget it and ask the loader once. Not for a stream, or for signed out, which
            // the page itself does not cause. Never a second time: the fresh page's answer stands.
            pageMemory?.discard(player)
            page = try await playbackPage(for: player, driver: driver)
            pageMemory?.store(page, for: player)
            first = try await ask(page, attempt: "first-refreshed", driver: driver)
        }
        switch first {
        case .stream(let stream): return stream
        case .unavailable: throw RecmanBrowserError.playbackUnavailable
        case .signedOut: break
        }
        // INVARIANT: with no email this never signs in. The add-by-link lookup (#289) passes nil
        // on purpose and relies on exactly this to stay quiet (no sign-in, no window); do not
        // reach `driver.signIn` on a path that has no email.
        guard let email else {
            trace("signed out of Webex, and no Polimi email to sign in with")
            diagnose("stream: step=sign-in skipped reason=no-email")
            throw RecmanBrowserError.needsEmail
        }
        trace("signed out of Webex: signing in")
        diagnose("stream: step=sign-in start")
        await driver.forgetTicket()
        try driver.ensureCurrent()
        do {
            try await driver.signIn(WebexSignIn.loginURL(playbackPage: page, email: email))
        } catch {
            diagnose("stream: step=sign-in failed error=\(PlaybackDiagnostics.errorName(error))")
            throw error
        }
        try driver.ensureCurrent()
        diagnose("stream: step=sign-in done")
        switch try await ask(page, attempt: "after-sign-in", driver: driver) {
        case .stream(let stream): return stream
        case .signedOut:
            // Signed in, yet refused again: retrying would loop, and the browser may still work.
            trace("still signed out after signing in")
            throw RecmanBrowserError.playbackUnavailable
        case .unavailable:
            // A remembered page the API refuses even after signing in is stale: forget it now, not
            // only on the first ask, so the next Play asks the loader again.
            if remembered { pageMemory?.discard(player) }
            throw RecmanBrowserError.playbackUnavailable
        }
    }

    private enum Answer { case stream(RecordingStream), signedOut, unavailable }

    private func playbackPage(for player: URL, driver: WebexSignInDriver) async throws -> WebexPlaybackPage {
        if let page = WebexPlayerLink.playbackPage(fromPlayerURL: player) {
            diagnose("stream: step=player-link form=playback-page")
            return page
        }
        guard WebexPlayerLink.isLoader(player) else {
            diagnose("stream: step=player-link form=unknown host=\(WebexSignInNavigation.diagnosticHost(player)) path=\(WebexSignInNavigation.diagnosticPathShape(player))")
            throw RecmanBrowserError.playbackUnavailable
        }
        let response = try await send(WebexPlayerLink.loaderRequest(player), step: "player-link", driver: driver)
        PlaybackTimeline.shared.detail("loader")
        diagnose("stream: step=player-link form=loader status=\(response.status) location=\(WebexPlayerLink.diagnosticLocation(response.location, relativeTo: player))")
        guard WebexPlayerLink.isRedirect(response.status), let location = response.location,
              let page = WebexPlayerLink.playbackPage(fromRedirectLocation: location, relativeTo: player) else {
            // A 200 here is Webex's HTML player page: an unknown layout, not a way to the stream.
            trace("player link answered \(response.status) without a playback page")
            throw RecmanBrowserError.playbackUnavailable
        }
        return page
    }

    /// `attempt` names the ask in the diagnostics: "first", or "after-sign-in".
    private func ask(_ page: WebexPlaybackPage, attempt: String, driver: WebexSignInDriver) async throws -> Answer {
        let cookies = await driver.cookies()
        try driver.ensureCurrent()
        // Whether a ticket went with the ask, never its value: "signed out" with no ticket is the
        // expected first Play, with one it means Webex refused the ticket it gave.
        let ticket = WebexSignIn.isSignedIn(cookies: cookies) ? "present" : "absent"
        let response = try await send(WebexStreamAPI.request(for: page, cookies: cookies), step: "api", driver: driver)
        PlaybackTimeline.shared.detail(attempt == "first" ? "api" : "api-\(attempt)")
        let answer = WebexStreamAPI.decode(status: response.status, data: response.body)
        diagnose(Self.apiDiagnosis(attempt: attempt, ticket: ticket, status: response.status, answer: answer, body: response.body))
        switch answer {
        case .stream(let hls, let title, let duration, let recordedAt):
            trace("stream API answered \(response.status) with a stream")
            return .stream(RecordingStream(url: hls, title: title, duration: duration, recordedAt: recordedAt))
        case .signedOut:
            trace("stream API answered \(response.status): signed out")
            return .signedOut
        case .unavailable(let reason):
            trace("stream API answered \(response.status): \(reason)")
            return .unavailable
        }
    }

    /// The diagnostics line of one ask of the stream API: status, decision and the deciding
    /// flags. Pure, so tests check exactly what reaches the log; built only from the status, the
    /// decision's name and `WebexStreamAPI.diagnosticFlags`, never from the stream itself.
    nonisolated static func apiDiagnosis(attempt: String, ticket: String, status: Int, answer: WebexStreamAnswer, body: Data) -> String {
        let result = switch answer {
        case .stream: "stream"
        case .signedOut: "signed-out"
        case .unavailable(let reason): "unavailable(\(reason.diagnosticName))"
        }
        return "stream: step=api attempt=\(attempt) ticket=\(ticket) status=\(status) result=\(result) \(WebexStreamAPI.diagnosticFlags(body))"
    }

    private func send(_ request: URLRequest, step: String, driver: WebexSignInDriver) async throws -> WebexHTTPResponse {
        let response: WebexHTTPResponse
        do {
            response = try await transport.send(request, limit: WebexStreamAPI.responseLimit)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            diagnose("stream: step=\(step) transport-error=\(PlaybackDiagnostics.errorName(error))")
            try driver.ensureCurrent()
            throw RecmanBrowserError.unavailable
        } catch {
            diagnose("stream: step=\(step) transport-error=\(PlaybackDiagnostics.errorName(error))")
            try driver.ensureCurrent()
            throw RecmanBrowserError.playbackUnavailable
        }
        try driver.ensureCurrent()
        return response
    }
}

/// The playback pages the loader (`ldr.php`) answered with, by player link, for the life of one
/// Recman browser (`RecmanWebSession.close()` empties it, so nothing outlives the page, and a
/// different account's browser starts empty). Memory only, bounded, expiring; a playback page is
/// an identifier the stream API needs a ticket for, not a credential, and is never logged. The
/// resolver forgets a page the API refuses and asks the loader once more (`stream(player:...)`).
@MainActor final class WebexPlaybackPageMemory {
    static let capacity = 16
    static let defaultTimeToLive: TimeInterval = 30 * 60
    private var entries: [URL: (page: WebexPlaybackPage, at: Date)] = [:]
    private let timeToLive: TimeInterval
    private let now: @MainActor () -> Date

    init(timeToLive: TimeInterval = WebexPlaybackPageMemory.defaultTimeToLive, now: @escaping @MainActor () -> Date = { Date() }) {
        self.timeToLive = timeToLive
        self.now = now
    }

    var count: Int { entries.count }

    func page(for player: URL) -> WebexPlaybackPage? {
        guard let entry = entries[player] else { return nil }
        let age = now().timeIntervalSince(entry.at)
        // A clock that went backwards (age < 0) counts as expired.
        guard age >= 0, age < timeToLive else { entries[player] = nil; return nil }
        return entry.page
    }

    func store(_ page: WebexPlaybackPage, for player: URL) {
        // Only what the loader said: a link that already is a playback page needs no memory.
        guard WebexPlayerLink.isLoader(player) else { return }
        if entries[player] == nil, entries.count >= Self.capacity {
            if let oldest = entries.min(by: { $0.value.at < $1.value.at })?.key { entries[oldest] = nil }
        }
        entries[player] = (page, now())
    }

    func discard(_ player: URL) { entries[player] = nil }
    func removeAll() { entries.removeAll() }
}

/// Privacy-safe names for the Play diagnostics (#148, package F fix), shared by the resolver,
/// `RecmanWebSession` and `RecordingsController`.
enum PlaybackDiagnostics {
    /// Where the Play diagnostics go: notice level, so they are kept without debug logging, in
    /// their own category. To read them on the Mac:
    /// `log stream --style compact --predicate 'subsystem == "io.github.tvaccari.beepbar" AND category IN {"playback", "player"}'`
    /// (or `log show --last 15m` with the same predicate after the fact).
    static let log = Logger(subsystem: "io.github.tvaccari.beepbar", category: "playback")

    /// A stable name for `error` that can go to the log: the case name of BeepBar's own errors,
    /// a `URLError`'s code, otherwise the error's domain and code (and those of its underlying
    /// error, which is where AVFoundation puts the real cause). Never `localizedDescription` or
    /// any other `userInfo` value: a `URLError`'s or an AVFoundation error's carries the
    /// failing address, and with it the stream token or the recording's id.
    nonisolated static func errorName(_ error: Error?) -> String {
        guard let error else { return "none" }
        if error is CancellationError { return "cancelled" }
        if let error = error as? RecmanBrowserError { return "\(error)" }
        if let error = error as? WebexTransportError { return "\(error)" }
        if let error = error as? URLError { return "URLError(\(error.code.rawValue))" }
        let nsError = error as NSError
        var name = "\(nsError.domain)(\(nsError.code))"
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            name += " underlying=\(underlying.domain)(\(underlying.code))"
        }
        return name
    }
}
