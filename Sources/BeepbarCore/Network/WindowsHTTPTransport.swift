#if os(Windows)
import CWinHTTP
import Foundation
import FoundationNetworking

/// WinHTTP exposes the status and headers before reading a response body, including redirects.
/// Each active request owns one cancellation event and one worker. The worker sleeps in WinHTTP
/// between events and hands the borrowed receive buffer straight to the synchronous receiver.
struct WindowsHTTPTransport: HTTPTransport {
    let defaultTimeout: TimeInterval

    func makeTask(request: URLRequest, delegate: any HTTPReceiver) -> any HTTPTransportTask {
        WindowsHTTPTask(request: request, receiver: delegate, defaultTimeout: defaultTimeout)
    }
}

private final class WindowsHTTPTask: HTTPTransportTask, @unchecked Sendable {
    private let request: URLRequest
    private let receiver: any HTTPReceiver
    private let defaultTimeout: TimeInterval
    private let cancellation = beepbar_http_cancel_create()

    init(request: URLRequest, receiver: any HTTPReceiver, defaultTimeout: TimeInterval) {
        self.request = request
        self.receiver = receiver
        self.defaultTimeout = defaultTimeout
    }

    deinit { if let cancellation { beepbar_http_cancel_destroy(cancellation) } }

    func cancel() {
        if let cancellation { beepbar_http_cancel_signal(cancellation) }
    }

    func resume() {
        DispatchQueue.global(qos: .utility).async { [self] in receiver.complete(with: perform()) }
    }

    private func perform() -> Error? {
        guard let url = request.url, let cancellation else { return URLError(.cannotLoadFromNetwork) }
        // Until Windows can enforce network cost restrictions, refuse a restricted request
        // before opening a connection. The private flags are never sent as HTTP headers.
        guard request.allowsExpensiveNetworkAccess, request.allowsConstrainedNetworkAccess else {
            return URLError(.notConnectedToInternet)
        }
        let headers = (request.allHTTPHeaderFields ?? [:]).filter {
            !$0.key.lowercased().hasPrefix("x-beepbar-linux-")
        }.map { "\($0.key): \($0.value)\r\n" }.joined()
        let body = request.httpBody ?? Data()
        guard let length = UInt32(exactly: body.count) else { return URLError(.dataLengthExceedsMaximum) }
        let timeout = UInt32(max(1, min(defaultTimeout, request.timeoutInterval) * 1000))
        let result = body.withUnsafeBytes { bytes in
            beepbar_http_perform(url.absoluteString, request.httpMethod ?? "GET", headers,
                                 bytes.bindMemory(to: UInt8.self).baseAddress, length, timeout,
                                 cancellation, Unmanaged.passUnretained(self).toOpaque(),
                                 { context, status, contentType, location, contentRange, retryAfter, date, length in
                let task = Unmanaged<WindowsHTTPTask>.fromOpaque(context!).takeUnretainedValue()
                var headers: [String: String] = [:]
                if let contentType { headers["Content-Type"] = String(cString: contentType) }
                if let location { headers["Location"] = String(cString: location) }
                if let contentRange { headers["Content-Range"] = String(cString: contentRange) }
                if let retryAfter { headers["Retry-After"] = String(cString: retryAfter) }
                if let date { headers["Date"] = String(cString: date) }
                if length >= 0 { headers["Content-Length"] = String(length) }
                guard let url = task.request.url,
                      let response = HTTPURLResponse(url: url, statusCode: Int(status), httpVersion: nil, headerFields: headers)
                else { return 1 }
                return task.receiver.accepts(response) ? 0 : 1
            }, { context, bytes, length in
                guard let bytes, length > 0 else { return 0 }
                let task = Unmanaged<WindowsHTTPTask>.fromOpaque(context!).takeUnretainedValue()
                let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: Int(length), deallocator: .none)
                return task.receiver.shouldStop(after: data) ? 1 : 0
            })
        }
        return WindowsHTTPResult.error(for: result)
    }
}

/// The Webex requests on Windows (the Mac's `WebexURLSessionTransport`): no cookie but the ones the request carries, no
/// cache, no redirect followed, and nothing read past the limit. Each request has its own connection.
public final class WindowsWebexTransport: WebexHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var isClosed = false

    public init() {}

    public func send(_ request: URLRequest, limit: Int) async throws -> WebexHTTPResponse {
        if lock.withLock({ isClosed }) { throw CancellationError() }
        let receiver = BoundedMetadataResponse(limit: limit, acceptsAnyStatus: true, acceptsContentType: { _ in true })
        do {
            // WinHTTP's own limit starts again with every byte: a server that trickles would hold a Play.
            let body = try await Self.withinLimit { try await receiver.run(request, using: WindowsHTTPTransport(defaultTimeout: 30)) }
            guard let response = receiver.response else { throw WebexTransportError.notHTTP }
            return WebexHTTPResponse(status: response.statusCode, location: response.value(forHTTPHeaderField: "Location"), body: body)
        } catch WeBeepAPIError.responseTooLarge { throw WebexTransportError.tooLarge }
    }

    static func withinLimit<T: Sendable>(_ limit: Duration = .seconds(30), sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                                         _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            defer { group.cancelAll() }
            group.addTask(operation: work)
            group.addTask {
                try await sleep(limit)
                throw URLError(.timedOut)
            }
            return try await group.next()!
        }
    }

    public func finish() { lock.withLock { isClosed = true } }
    public func start() { lock.withLock { isClosed = false } }
}

/// The pieces of a lecture for enhanced audio: https only, also after a redirect, and never more than was asked for.
public enum WindowsLectureTransport {
    /// An answer that is not the bytes asked for.
    public struct Refused: Error { public let status: Int }

    /// The whole of a playlist, or exactly the bytes of `range`; and the address that answered.
    public static func fetch(_ address: URL, range: AudioEnhancement.ByteRangeLecture.Span?) async throws -> (Data, URL) {
        try await fetch(address, range: range, using: WindowsHTTPTransport(defaultTimeout: 30))
    }

    static func fetch(_ address: URL, range: AudioEnhancement.ByteRangeLecture.Span?, using transport: any HTTPTransport) async throws -> (Data, URL) {
        var url = address
        for _ in 0..<5 {
            guard url.scheme == "https" else { throw URLError(.unsupportedURL) }
            var request = URLRequest(url: url)
            if let range { request.setValue(range.rangeHeader, forHTTPHeaderField: "Range") }
            // A 200 to a range would be the whole recording: refused by its length, before it is read.
            let receiver = BoundedMetadataResponse(limit: range.map { Int($0.length) } ?? 4 << 20, acceptsAnyStatus: true, acceptsContentType: { _ in true })
            let asked = request
            var body: Data?
            do {
                body = try await WindowsWebexTransport.withinLimit(.seconds(120)) { try await receiver.run(asked, using: transport) }
            } catch WeBeepAPIError.responseTooLarge {
                // The page of an error or of a redirect is larger than a small piece: what counts is its status.
            }
            guard let response = receiver.response else { throw URLError(.badServerResponse) }
            if (301...308).contains(response.statusCode), let location = response.value(forHTTPHeaderField: "Location"),
               let next = URL(string: location, relativeTo: url)?.absoluteURL {
                url = next
                continue
            }
            guard response.statusCode == (range == nil ? 200 : 206), let body,
                  // As on the Mac: the bytes asked for, not as many from another place.
                  range.map({ Int64(body.count) == $0.length && response.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \($0.offset)-\($0.offset + $0.length - 1)/") == true }) ?? true
            else { throw Refused(status: response.statusCode) }
            return (body, url)
        }
        throw URLError(.httpTooManyRedirects)
    }
}

/// Result codes of `beepbar_http_perform`, kept outside the task so tests can pin the mapping.
enum WindowsHTTPResult {
    /// Maps a Win32/WinHTTP result to the URLError the shared Core already understands.
    /// `.badServerResponse` is never produced: `RemoteDownloader` reads it as a rejected
    /// redirect, and WinHTTP reports redirects as a 3xx status the receiver rejects itself.
    static func error(for result: UInt32) -> URLError? {
        switch result {
        case 0: return nil
        case 995, 1223, 12017: return URLError(.cancelled)
        case 1460, 12002: return URLError(.timedOut)
        case 12007: return URLError(.cannotFindHost)
        case 12029: return URLError(.cannotConnectToHost)
        case 12030, 12031: return URLError(.networkConnectionLost)
        case 12037, 12038, 12044, 12045, 12057, 12157, 12169, 12175: return URLError(.secureConnectionFailed)
        // 87: the request was refused before sending (unparsable URL, credentials, fragment).
        case 87, 12005, 12006: return URLError(.badURL)
        // Malformed or unsupported responses: invalid data, unsupported encoding, oversized or
        // missing headers, WinHTTP's own invalid-response error.
        case 13, 50, 122, 12150, 12152: return URLError(.cannotParseResponse)
        default: return URLError(.unknown)
        }
    }
}
#endif
