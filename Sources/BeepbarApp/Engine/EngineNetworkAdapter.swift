import BeepbarCore
import BeepbarEngine

/// Where `MacNetworkStatus` gets the path from; tests pass a fake, the app `system`.
struct NetworkPathSource: Sendable {
    typealias Stop = @Sendable () -> Void

    /// Starts a monitor that reports the current path, then every update, until the returned closure runs.
    var monitor: @Sendable (@escaping @Sendable (NetworkPathConditions) -> Void) -> Stop
    /// One bounded read that leaves nothing running; `nil` when macOS gives no answer or on cancellation.
    var current: @Sendable () async -> NetworkPathConditions?

    static let system = NetworkPathSource(
        monitor: { NetworkPathReader.monitor($0) },
        current: { await NetworkPathReader.current() }
    )
}

/// The network for the engine, read through `NetworkPathReader` as 4.0.x does. It keeps no value of its
/// own, and a monitor runs only while a `changes()` stream is alive.
struct MacNetworkStatus: NetworkStatus {
    private let source: NetworkPathSource

    init(source: NetworkPathSource = .system) {
        self.source = source
    }

    func current() async -> NetworkSnapshot {
        Self.snapshot(await source.current())
    }

    func changes() -> AsyncStream<NetworkSnapshot> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            // Equal values are not filtered: the engine counts every system update.
            let stop = source.monitor { continuation.yield(Self.snapshot($0)) }
            continuation.onTermination = { _ in stop() }
        }
    }

    /// No answer counts as unrestricted, as in 4.0.x, where an unknown network never pauses.
    private static func snapshot(_ path: NetworkPathConditions?) -> NetworkSnapshot {
        guard let path else { return NetworkSnapshot() }
        let constraint: NetworkConstraint = path.isExpensive ? .hotspot : path.isConstrained ? .lowDataMode : .none
        return NetworkSnapshot(isReachable: path.isSatisfied, constraint: constraint)
    }
}
