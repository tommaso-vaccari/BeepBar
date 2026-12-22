import BeepbarCore
import BeepbarEngine
import Foundation
import Network
import os

/// Where `MacNetworkStatus` gets the path from; tests pass a fake, the app `system`.
struct NetworkPathSource: Sendable {
    typealias Stop = @Sendable () -> Void

    /// Starts a monitor that reports the current path, then every change, until the returned closure runs.
    var monitor: @Sendable (@escaping @Sendable (NetworkPathConditions) -> Void) -> Stop
    /// One read that leaves nothing running; `nil` when macOS gives no answer.
    var current: @Sendable () async -> NetworkPathConditions?

    /// One serial queue for every monitor, so their updates cannot overtake one another in the cache.
    private static let queue = DispatchQueue(label: "io.github.tvaccari.beepbar.engine-network")

    static let system = NetworkPathSource(
        monitor: { receive in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                receive(NetworkPathConditions(isSatisfied: path.status == .satisfied, isExpensive: path.isExpensive, isConstrained: path.isConstrained))
            }
            monitor.start(queue: queue)
            return { monitor.cancel() }
        },
        current: { await NetworkPathReader.current() }
    )
}

/// The engine's synchronous view of the network. A monitor runs only while a `changes()` stream is alive.
///
/// DO NOT WIRE THIS INTO A RUNNING ENGINE YET (#464). `changes()` yields the current path on subscription,
/// as the protocol asks, and the engine's connectivity and course watches retry on any reachable event:
/// with a reachable path and a failing server they retry, fail, subscribe again and retry without bound.
/// The engine has to be fixed first; this adapter deliberately hides no event.
///
/// Freshness: while a stream is alive the reads follow the monitor. With none, they are the last path seen
/// (unrestricted before the first), which can be out of date: the synchronous protocol has no way to read
/// afresh. `refresh()` takes a new reading, but only for a host that calls it before a command; a read the
/// engine makes on its own (the network at the end of a failed automatic run) is not covered. Also open.
final class MacNetworkStatus: NetworkStatus {
    private struct State {
        var path = NetworkPathConditions.unrestricted
        var monitorUpdates: UInt64 = 0
    }

    private let source: NetworkPathSource
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(source: NetworkPathSource = .system) {
        self.source = source
    }

    var isReachable: Bool { path.isSatisfied }
    var isMetered: Bool { path.isExpensive || path.isConstrained }
    var constraint: NetworkConstraint {
        let path = path
        if path.isExpensive { return .hotspot }
        return path.isConstrained ? .lowDataMode : .none
    }

    func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let stop = source.monitor { [state] path in
                state.withLock {
                    $0.path = path
                    $0.monitorUpdates &+= 1
                }
                continuation.yield()
            }
            continuation.onTermination = { _ in stop() }
        }
    }

    /// Reads the path now. No answer counts as unrestricted, as in 4.0.x, where an unknown network never
    /// pauses. A monitor update that arrives during the read is newer, so it is kept.
    func refresh() async {
        let before = state.withLock { $0.monitorUpdates }
        let read = await source.current()
        guard !Task.isCancelled else { return }
        state.withLock {
            guard $0.monitorUpdates == before else { return }
            $0.path = read ?? .unrestricted
        }
    }

    private var path: NetworkPathConditions { state.withLock { $0.path } }
}
