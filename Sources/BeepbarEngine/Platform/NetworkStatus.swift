import Foundation

public protocol NetworkStatus: Sendable {
    var isReachable: Bool { get }
    /// Metered connection or data saver: the engine skips optional transfers.
    var isMetered: Bool { get }
    /// Yields whenever reachability, the metered flag or the constraint may have changed; the engine
    /// re-reads them. Yielding the current path on subscription also shows it a change made just before.
    func changes() -> AsyncStream<Void>
    /// What limits the connection, as 4.0.x tells it apart (`NetworkPathConditions`): the Mac adapter (#464)
    /// maps `NWPath.isExpensive` to `.hotspot` and `isConstrained` to `.lowDataMode` (hotspot first when
    /// both); the Windows adapter reports `.metered`. The default is derived from `isMetered`.
    var constraint: NetworkConstraint { get }
}

public enum NetworkConstraint: Sendable, Equatable {
    case none
    /// A phone hotspot or another network the system treats as paid by the amount used.
    case hotspot
    /// Low Data Mode.
    case lowDataMode
    /// A metered connection (Windows).
    case metered
}

extension NetworkStatus {
    public var constraint: NetworkConstraint { isMetered ? .metered : .none }
}
