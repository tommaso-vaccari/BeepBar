import Foundation

/// The first throttle of one run (#866), shared by all its workers. The worker that receives it records it
/// here, and every request looks here right before it starts. The task group alone is not enough: its
/// parent may be suspended (database, progress) or have other results queued ahead of the error, and would
/// start more requests meanwhile. Requests already in flight may end.
final class ServerRefusal: @unchecked Sendable {
    private let lock = NSLock()
    private var first: WeBeepAPIError?
    /// Tests only: `false` after a refusal is recorded, `true` when it stops a request.
    private let probe: (@Sendable (_ stopped: Bool) -> Void)?

    init(probe: (@Sendable (_ stopped: Bool) -> Void)? = nil) { self.probe = probe }

    var error: WeBeepAPIError? { lock.withLock { first } }

    func record(_ error: WeBeepAPIError) {
        lock.withLock { first = first ?? error }
        probe?(false)
    }

    /// Throws the recorded refusal itself, so the run fails for it and keeps its `Retry-After`.
    func check() throws {
        guard let error else { return }
        probe?(true)
        throw error
    }
}
