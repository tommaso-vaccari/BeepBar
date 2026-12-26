import Foundation
import OSLog
#if canImport(BeepbarCore)
// `scripts/probes/recman-probe.sh` compiles this file together with Core's Recordings folder into one
// module, where there is no BeepbarCore to import.
import BeepbarCore
#endif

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

extension PlaybackDiagnostics {
    /// Where the Play diagnostics go: notice level, so they are kept without debug logging, in
    /// their own category. To read them on the Mac:
    /// `log stream --style compact --predicate 'subsystem == "io.github.tvaccari.beepbar" AND category IN {"playback", "player"}'`
    /// (or `log show --last 15m` with the same predicate after the fact).
    static let log = Logger(subsystem: "io.github.tvaccari.beepbar", category: "playback")
}
