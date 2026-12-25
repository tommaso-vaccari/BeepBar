import Foundation
import Testing
@testable import BeepbarCore

/// The pure decisions about a stream that stopped or may have expired (#241): one table per question, so the thresholds and
/// classes can be edited and read in one place.
struct RecordingStreamPolicyTests {
    private typealias P = RecordingStreamPolicy
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Stale = paused 10 minutes or more, or woken after the pause began; never while playing.
    @Test func staleness() {
        #expect(!P.isStale(pausedSince: nil, lastWake: t0, now: t0.addingTimeInterval(9_999)))
        #expect(!P.isStale(pausedSince: t0, lastWake: nil, now: t0.addingTimeInterval(P.staleAfterPause - 1)))
        #expect(P.isStale(pausedSince: t0, lastWake: nil, now: t0.addingTimeInterval(P.staleAfterPause)))
        #expect(P.isStale(pausedSince: t0, lastWake: t0.addingTimeInterval(5), now: t0.addingTimeInterval(6)))
        #expect(!P.isStale(pausedSince: t0, lastWake: t0.addingTimeInterval(-5), now: t0.addingTimeInterval(6)), "a wake before the pause says nothing about this pause")
    }

    /// Every status and error class, including a wrapper around the real cause (AVFoundation's on the Mac).
    @Test func recoverableCauses() {
        for status in [401, 403, 404, 410, 500, 501, 502, 503, 504, 599] { #expect(P.classify(RecordingStreamError.http(status)) == .recoverable, "\(status)") }
        for status in [400, 402, 405, 429, 451, 499] { #expect(P.classify(RecordingStreamError.http(status)) == .unclassified, "\(status)") }
        #expect(P.classify(RecordingStreamError.stale) == .recoverable)
        #expect(P.classify(RecordingStreamError.stalled) == .recoverable)
        func url(_ code: Int) -> NSError { NSError(domain: NSURLErrorDomain, code: code) }
        for code in [NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed] {
            #expect(P.classify(url(code)) == .recoverable, "\(code)")
        }
        // Permanent: only the addresses the player cannot open.
        for code in [NSURLErrorBadURL, NSURLErrorUnsupportedURL] { #expect(P.classify(url(code)) == .permanent, "\(code)") }
        #expect(P.classify(url(NSURLErrorCancelled)) == .unclassified)
        #expect(P.classify(nil) == .unclassified)
        #expect(P.classify(NSError(domain: "Other", code: 1)) == .unclassified)
        #expect(P.Cause.recoverable.attemptLimit == 4 && P.Cause.unclassified.attemptLimit == 1 && P.Cause.permanent.attemptLimit == 0)
        func wrapped(_ error: NSError) -> NSError { NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [NSUnderlyingErrorKey: error]) }
        let media = NSError(domain: "CoreMediaErrorDomain", code: -12660)
        #expect(P.classify(wrapped(url(NSURLErrorNetworkConnectionLost))) == .recoverable)
        #expect(P.classify(wrapped(NSError(domain: media.domain, code: media.code, userInfo: [NSUnderlyingErrorKey: url(NSURLErrorTimedOut)]))) == .recoverable)
        // Real Webex expiry can look like this, with no status and no URL error: one fresh stream.
        #expect(P.classify(wrapped(media)) == .unclassified)
        #expect(P.classify(wrapped(url(NSURLErrorBadURL))) == .permanent)
    }

    /// The error log's HTTP status wins over the player's opaque error; no status keeps it.
    @Test func theLoggedStatusIsTheCause() {
        let opaque = NSError(domain: "AVFoundationErrorDomain", code: -11800)
        #expect(P.cause(error: opaque, httpStatus: 403) as? RecordingStreamError == .http(403))
        #expect((P.cause(error: opaque, httpStatus: 0) as NSError?) == opaque)
        #expect((P.cause(error: opaque, httpStatus: nil) as NSError?) == opaque)
    }

    /// No wait before attempt 1, then 1, 3, 8 s before attempts 2 to 4, none after; the budget needs attempts and age.
    @Test func delaysAndBudget() {
        #expect((0...5).map { P.delay(beforeAttempt: $0) } == [nil, 0, 1, 3, 8, nil])
        #expect(P.mayRetry(attemptsUsed: 3, episodeAge: 0))
        #expect(!P.mayRetry(attemptsUsed: 4, episodeAge: 0))
        #expect(!P.mayRetry(attemptsUsed: 0, episodeAge: P.episodeTimeout))
        #expect(P.stallThreshold == 15)
    }
}
