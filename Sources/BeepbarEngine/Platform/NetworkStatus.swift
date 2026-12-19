import Foundation

public protocol NetworkStatus: Sendable {
    var isReachable: Bool { get }
    /// Metered connection or data saver: the engine skips optional transfers.
    var isMetered: Bool { get }
    /// Yields whenever reachability or the metered flag may have changed; the engine re-reads both.
    func changes() -> AsyncStream<Void>
}
