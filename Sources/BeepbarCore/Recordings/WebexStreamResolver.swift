import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The Webex lookup of a recording's stream, shared by every platform. Foundation only: the HTTP
// transport and the sign-in belong to the host.

/// A recording's stream, ready for the native player (#148). The URL is a Webex HLS playlist that
/// plays without cookies; title and duration are what Webex says about the recording, for the
/// window before the stream loads. None of them may be logged.
public struct RecordingStream: Equatable, Sendable {
    public let url: URL
    public let title: String?
    /// The length in seconds (`WebexStreamAPI.duration`).
    public let duration: TimeInterval?
    /// When it was recorded, if Webex said (`WebexStreamAPI.recordedAt`).
    public var recordedAt: Date?
    public var player: URL?

    public init(url: URL, title: String?, duration: TimeInterval?, recordedAt: Date? = nil, player: URL? = nil) {
        self.url = url
        self.title = title
        self.duration = duration
        self.recordedAt = recordedAt
        self.player = player
    }
}

/// One HTTP answer, as far as native playback reads it.
public struct WebexHTTPResponse: Sendable, Equatable {
    public let status: Int
    /// The `Location` header, for the player link's redirect.
    public let location: String?
    public let body: Data

    public init(status: Int, location: String?, body: Data) {
        self.status = status
        self.location = location
        self.body = body
    }
}

/// Sends one request to Webex and returns its answer without following redirects. Tests replace
/// the network with a stub `URLProtocol` through `WebexURLSessionTransport(protocolClasses:)`.
public protocol WebexHTTPTransport: Sendable {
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
    public func finish() {}
    public func start() {}
}

public enum WebexTransportError: Error, Equatable {
    case tooLarge
    case notHTTP
}

/// What the resolver needs from the Recman web view, bound to one operation of
/// `RecmanWebSession` (tests pass their own).
@PageActor public struct WebexSignInDriver {
    /// Every cookie of the Recman store; the resolver picks the Webex ones.
    public var cookies: @PageActor () async -> [HTTPCookie]
    /// Deletes the store's Webex `ticket`, which the API just refused, so the sign-in can't count
    /// the stale one as done.
    public var forgetTicket: @PageActor () async -> Void
    /// Signs in through the login URL; returns once a ticket is in the store.
    public var signIn: @PageActor (URL) async throws -> Void
    /// Throws `CancellationError` once a newer operation, `close()` or a cancelled task took over.
    public var ensureCurrent: @PageActor () throws -> Void

    public init(cookies: @escaping @PageActor () async -> [HTTPCookie], forgetTicket: @escaping @PageActor () async -> Void,
                signIn: @escaping @PageActor (URL) async throws -> Void, ensureCurrent: @escaping @PageActor () throws -> Void) {
        self.cookies = cookies
        self.forgetTicket = forgetTicket
        self.signIn = signIn
        self.ensureCurrent = ensureCurrent
    }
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
@PageActor public struct WebexStreamResolver {
    public let transport: WebexHTTPTransport
    /// Where the loader's answer (the playback page) is remembered, so the next Play of the same
    /// player link skips the `ldr.php` round trip. Nil: always ask the loader.
    public var pageMemory: WebexPlaybackPageMemory?
    public var trace: @PageActor (String) -> Void
    public var diagnose: @PageActor (String) -> Void

    public init(transport: WebexHTTPTransport, pageMemory: WebexPlaybackPageMemory? = nil,
                trace: @escaping @PageActor (String) -> Void = { _ in }, diagnose: @escaping @PageActor (String) -> Void = { _ in }) {
        self.transport = transport
        self.pageMemory = pageMemory
        self.trace = trace
        self.diagnose = diagnose
    }

    public func stream(player: URL, email: PolimiEmail?, driver: WebexSignInDriver) async throws -> RecordingStream {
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
    public nonisolated static func apiDiagnosis(attempt: String, ticket: String, status: Int, answer: WebexStreamAnswer, body: Data) -> String {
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
@PageActor public final class WebexPlaybackPageMemory {
    public static let capacity = 16
    /// `nonisolated`: an immutable constant used as `init`'s default, which the Recordings probes'
    /// type-check evaluates outside the actor and warns about (#431).
    public nonisolated static let defaultTimeToLive: TimeInterval = 30 * 60
    private var entries: [URL: (page: WebexPlaybackPage, at: Date)] = [:]
    private let timeToLive: TimeInterval
    private let now: @PageActor () -> Date

    public init(timeToLive: TimeInterval = WebexPlaybackPageMemory.defaultTimeToLive, now: @escaping @PageActor () -> Date = { Date() }) {
        self.timeToLive = timeToLive
        self.now = now
    }

    public var count: Int { entries.count }

    public func page(for player: URL) -> WebexPlaybackPage? {
        guard let entry = entries[player] else { return nil }
        let age = now().timeIntervalSince(entry.at)
        // A clock that went backwards (age < 0) counts as expired.
        guard age >= 0, age < timeToLive else { entries[player] = nil; return nil }
        return entry.page
    }

    public func store(_ page: WebexPlaybackPage, for player: URL) {
        // Only what the loader said: a link that already is a playback page needs no memory.
        guard WebexPlayerLink.isLoader(player) else { return }
        if entries[player] == nil, entries.count >= Self.capacity {
            if let oldest = entries.min(by: { $0.value.at < $1.value.at })?.key { entries[oldest] = nil }
        }
        entries[player] = (page, now())
    }

    public func discard(_ player: URL) { entries[player] = nil }
    public func removeAll() { entries.removeAll() }
}

/// Privacy-safe names for the Play diagnostics (#148, package F fix), shared by the resolver,
/// `RecmanWebSession` and `RecordingsController`.
public enum PlaybackDiagnostics {
    /// A stable name for `error` that can go to the log: the case name of BeepBar's own errors,
    /// a `URLError`'s code, otherwise the error's domain and code (and those of its underlying
    /// error, which is where AVFoundation puts the real cause). Never `localizedDescription` or
    /// any other `userInfo` value: a `URLError`'s or an AVFoundation error's carries the
    /// failing address, and with it the stream token or the recording's id.
    public nonisolated static func errorName(_ error: Error?) -> String {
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
