@testable import BeepbarCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// What a 429 or a 503 with `Retry-After` is read as (#866).
@Suite struct ServerThrottleTests {
    /// Sun, 06 Nov 1994 08:49:37 GMT, the date RFC 9110 writes in its three forms.
    private static let now = Date(timeIntervalSince1970: 784_111_777)

    @Test(arguments: [
        ("120", 120), (" 0 ", 0), ("999999999999999999999999", 86_400),
        ("Sun, 06 Nov 1994 08:51:37 GMT", 120), ("Sunday, 06-Nov-94 08:51:37 GMT", 120), ("Sun Nov  6 08:51:37 1994", 120),
        ("Sun, 06 Nov 1994 08:00:00 GMT", 0), ("Fri, 06 Nov 2015 08:49:37 GMT", 86_400),
    ] as [(String, TimeInterval)])
    func readsSecondsAndDatesWithinItsLimit(_ header: String, _ expected: TimeInterval) {
        #expect(ServerThrottle.delay(header, now: Self.now) == expected)
    }

    @Test(arguments: [nil, "", "  ", "-5", "+5", "1e3", "1.5", "nan", "soon", "٣"] as [String?])
    func anythingElseSaysNothing(_ header: String?) {
        #expect(ServerThrottle.delay(header, now: Self.now) == nil)
    }

    @Test func onlyA429OrA503ThatSaysWhenIsAThrottle() {
        func throttle(_ status: Int, _ headers: [String: String] = [:]) -> ServerThrottle? {
            ServerThrottle(HTTPURLResponse(url: URL(string: "https://fixture.beepbar.test/")!, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
        #expect(throttle(429) == ServerThrottle(status: 429, retryAfter: nil))
        #expect(throttle(429, ["Retry-After": "30"]) == ServerThrottle(status: 429, retryAfter: 30))
        #expect(throttle(503, ["Retry-After": "30"]) == ServerThrottle(status: 503, retryAfter: 30))
        #expect(throttle(503) == nil)
        for status in [200, 401, 403, 404, 500, 502, 504] { #expect(throttle(status, ["Retry-After": "30"]) == nil, "\(status)") }
    }

    @Test func aDateIsMeasuredOnTheServersClock() {
        let response = HTTPURLResponse(url: URL(string: "https://fixture.beepbar.test/")!, statusCode: 429, httpVersion: nil, headerFields: [
            "Date": "Sun, 06 Nov 1994 08:49:37 GMT", "Retry-After": "Sun, 06 Nov 1994 08:54:37 GMT",
        ])!
        #expect(ServerThrottle(response)?.retryAfter == 300)
    }

    @Test func aThrottleReadsAsTheServiceBeingUnavailable() {
        #expect(SyncServiceFailure(.throttled(ServerThrottle(status: 429, retryAfter: nil))) == .serviceUnavailable)
    }
}
