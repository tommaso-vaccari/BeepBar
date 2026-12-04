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
                                 { context, status, contentType, length in
                let task = Unmanaged<WindowsHTTPTask>.fromOpaque(context!).takeUnretainedValue()
                var headers: [String: String] = [:]
                if let contentType { headers["Content-Type"] = String(cString: contentType) }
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
        switch result {
        case 0: return nil
        case 995, 1223, 12017: return URLError(.cancelled)
        case 1460, 12002: return URLError(.timedOut)
        case 12007: return URLError(.cannotFindHost)
        case 12029: return URLError(.cannotConnectToHost)
        case 12030: return URLError(.networkConnectionLost)
        case 12175: return URLError(.secureConnectionFailed)
        default: return URLError(.badServerResponse)
        }
    }
}
#endif
