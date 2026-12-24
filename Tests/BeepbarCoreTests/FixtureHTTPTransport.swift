import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import BeepbarCore

/// Drives the streaming receiver with synthetic responses on all platforms. Each request has its
/// own serial delivery queue, so cancellation and completion cannot race a write to a closed stage.
struct FixtureHTTPTransport: HTTPTransport {
    private let makeFixture: @Sendable (URLRequest) -> FixtureHTTPProtocol

    init(_ type: FixtureHTTPProtocol.Type) { makeFixture = { type.init(request: $0) } }

    init(fixture: @escaping @Sendable (URLRequest) -> FixtureHTTPProtocol) { makeFixture = fixture }

    init(response: @escaping @Sendable (URLRequest) -> (HTTPURLResponse, Data)) {
        makeFixture = { Reply(request: $0, response: response) }
    }

    private final class Reply: FixtureHTTPProtocol, @unchecked Sendable {
        var response: (@Sendable (URLRequest) -> (HTTPURLResponse, Data))?

        convenience init(request: URLRequest, response: @escaping @Sendable (URLRequest) -> (HTTPURLResponse, Data)) {
            self.init(request: request)
            self.response = response
        }

        override func startLoading() {
            let (headers, data) = response!(request)
            client?.urlProtocol(self, didReceive: headers, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    func makeTask(request: URLRequest, delegate: any HTTPReceiver) -> any HTTPTransportTask {
        FixtureHTTPTask(request: request, fixture: makeFixture(request), delegate: delegate)
    }
}

/// A fixture generates responses and can stop its producer when the receiver rejects more bytes.
class FixtureHTTPProtocol: @unchecked Sendable {
    let request: URLRequest
    fileprivate(set) weak var client: FixtureHTTPTask?

    required init(request: URLRequest) { self.request = request }
    func startLoading() { preconditionFailure("Missing fixture implementation") }
    func stopLoading() {}
}

final class FixtureHTTPTask: HTTPTransportTask, @unchecked Sendable {
    private let fixture: FixtureHTTPProtocol
    private let delegate: any HTTPReceiver
    private let queue = DispatchQueue(label: "BeepbarTests.fixtureHTTP")
    private var finished = false
    fileprivate init(request: URLRequest, fixture: FixtureHTTPProtocol, delegate: any HTTPReceiver) {
        self.delegate = delegate
        self.fixture = fixture
        fixture.client = self
    }

    func resume() { queue.async { if !self.finished { self.fixture.startLoading() } } }
    func cancel() { queue.async { self.finish(URLError(.cancelled), stop: true) } }

    private func finish(_ error: Error?, stop: Bool = false) {
        guard !finished else { return }
        finished = true
        if stop { fixture.stopLoading() }
        delegate.complete(with: error)
    }

    func urlProtocol(_ source: FixtureHTTPProtocol, didReceive response: URLResponse, cacheStoragePolicy: URLCache.StoragePolicy) {
        queue.async {
            guard !self.finished else { return }
            if !self.delegate.accepts(response) { self.finish(URLError(.cancelled), stop: true) }
        }
    }

    func urlProtocol(_ source: FixtureHTTPProtocol, didLoad data: Data) {
        queue.async {
            guard !self.finished else { return }
            if self.delegate.shouldStop(after: data) { self.finish(URLError(.cancelled), stop: true) }
        }
    }

    func urlProtocolDidFinishLoading(_ source: FixtureHTTPProtocol) { queue.async { self.finish(nil) } }
    func urlProtocol(_ source: FixtureHTTPProtocol, didFailWithError error: Error) {
        queue.async { self.finish(error) }
    }
}
