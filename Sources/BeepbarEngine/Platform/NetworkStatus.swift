import Foundation

/// The network as the host sees it. A path the host knows nothing about is reachable and unconstrained:
/// an unknown network never pauses anything.
public struct NetworkSnapshot: Sendable, Equatable {
    public var isReachable: Bool
    public var constraint: NetworkConstraint

    public init(isReachable: Bool = true, constraint: NetworkConstraint = .none) {
        self.isReachable = isReachable
        self.constraint = constraint
    }
}

public protocol NetworkStatus: Sendable {
    /// The network as it is now, never an older reading. Bounded (it answers within seconds, and at once
    /// when its task is cancelled) and leaves nothing running.
    func current() async -> NetworkSnapshot
    /// The network at subscription, then one element per system change, also one that leaves the values
    /// as they were. A host may keep only the newest change while the consumer is behind. Ending the stream
    /// stops the monitor; no monitor runs without a stream.
    func changes() -> AsyncStream<NetworkSnapshot>
}

/// What limits the connection, as 4.0.x tells it apart (`NetworkPathConditions`): the Mac adapter (#464)
/// maps `NWPath.isExpensive` to `.hotspot` and `isConstrained` to `.lowDataMode` (hotspot first when
/// both); the Windows adapter reports `.metered`.
public enum NetworkConstraint: Sendable, Equatable {
    case none
    /// A phone hotspot or another network the system treats as paid by the amount used.
    case hotspot
    /// Low Data Mode.
    case lowDataMode
    /// A metered connection (Windows).
    case metered
}
