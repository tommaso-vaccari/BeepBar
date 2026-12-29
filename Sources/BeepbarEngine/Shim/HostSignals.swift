import Foundation

/// The network as the host last reported it (`beepbar_host_set_network`). Before the first report it is
/// reachable and unconstrained: an unknown network never pauses anything.
package final class HostNetworkStatus: NetworkStatus, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot = NetworkSnapshot()
    private var watchers: [UUID: AsyncStream<NetworkSnapshot>.Continuation] = [:]

    package init() {}

    package func report(_ network: NetworkSnapshot) {
        lock.withLock {
            snapshot = network
            // Every report is an element: the host already drops a state equal to the last one.
            for watcher in watchers.values { watcher.yield(network) }
        }
    }

    package func current() async -> NetworkSnapshot { lock.withLock { snapshot } }

    package func changes() -> AsyncStream<NetworkSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: NetworkSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            lock.withLock { watchers[id] = nil }
        }
        // Registered and seeded in one step, so a report cannot fall between the two.
        lock.withLock {
            watchers[id] = continuation
            continuation.yield(snapshot)
        }
        return stream
    }
}

/// Low-power mode as the host last reported it (`beepbar_host_set_power`); off before the first report.
/// Read when the engine decides about an automatic run, so a change needs no event.
package final class HostPowerStatus: PowerStatus, @unchecked Sendable {
    private let lock = NSLock()
    private var lowPower = false

    package init() {}

    package var isLowPower: Bool { lock.withLock { lowPower } }

    package func report(lowPower: Bool) { lock.withLock { self.lowPower = lowPower } }
}
