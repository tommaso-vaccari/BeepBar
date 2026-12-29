import Foundation

/// The throttle of one run (#866), shared by all its workers: one instance per run, never kept for the next
/// (#906). The request that is refused records it here as soon as its response is read, and every request
/// looks here right before it starts (#907). The task group alone is not enough: its
/// parent may be suspended (database, progress) or have other results queued ahead of the error, and would
/// start more requests meanwhile. Requests already in flight may end.
final class ServerRefusal: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: WeBeepAPIError?
    /// Tests only: `false` after a refusal is recorded, `true` when it stops a request.
    private let probe: (@Sendable (_ stopped: Bool) -> Void)?

    init(probe: (@Sendable (_ stopped: Bool) -> Void)? = nil) { self.probe = probe }

    var error: WeBeepAPIError? { lock.withLock { kept } }

    func record(_ error: WeBeepAPIError) {
        // Requests in flight together can all be refused: the run keeps the longest wait asked for, whatever
        // the order, or automatic sync would come back too early (#908).
        lock.withLock {
            if kept.map({ Self.wait(error) > Self.wait($0) }) ?? true { kept = error }
        }
        probe?(false)
    }

    /// Below any wait when the server did not say one.
    private static func wait(_ error: WeBeepAPIError) -> TimeInterval {
        guard case .throttled(let throttle) = error else { return -1 }
        return throttle.retryAfter ?? -1
    }

    /// Throws the recorded refusal itself, so the run fails for it and keeps its `Retry-After`.
    func check() throws {
        guard let error else { return }
        probe?(true)
        throw error
    }
}
