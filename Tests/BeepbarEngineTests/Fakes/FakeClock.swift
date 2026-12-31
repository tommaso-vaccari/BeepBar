import BeepbarEngine
import Foundation

/// Deterministic `EngineClock`: time moves only through `advance`, and a sleeper wakes only when the
/// test moves time past its deadline. Nothing here touches the real clock.
final class FakeClock: EngineClock, @unchecked Sendable {
    private struct Sleeper {
        var deadline: Date
        var continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var current: Date
    private var sleepers: [Int: Sleeper] = [:]
    private var cancelledEarly: Set<Int> = []
    private var nextID = 0
    private var requested: [Date] = []
    private var watchers: [Int: (count: Int, continuation: CheckedContinuation<Void, Never>)] = [:]
    private var watchersCancelledEarly: Set<Int> = []

    init(now: Date) { current = now }

    func now() -> Date { lock.withLock { current } }

    /// Every deadline passed to `sleep(until:)`, in call order, including those already due.
    var requestedDeadlines: [Date] { lock.withLock { requested } }

    /// How many sleeps are waiting now; a cancelled one leaves at once.
    var sleeperCount: Int { lock.withLock { sleepers.count } }

    func sleep(until deadline: Date) async throws {
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                    requested.append(deadline)
                    if cancelledEarly.remove(id) != nil {
                        continuation.resume(throwing: CancellationError())
                        return []
                    }
                    if deadline <= current {
                        continuation.resume()
                        return []
                    }
                    sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
                    return takeSatisfiedWatchers()
                }
                ready.forEach { $0.resume() }
            }
        } onCancel: {
            let sleeper = lock.withLock { () -> Sleeper? in
                if let sleeper = sleepers.removeValue(forKey: id) { return sleeper }
                cancelledEarly.insert(id)  // cancelled before the sleeper registered
                return nil
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves time and wakes nobody: the moment between a deadline and its sleeping task.
    func jump(by interval: TimeInterval) { lock.withLock { current = current.addingTimeInterval(interval) } }

    /// Moves time forward and wakes every sleeper whose deadline is reached.
    func advance(by interval: TimeInterval) {
        let due = lock.withLock { () -> [Sleeper] in
            current = current.addingTimeInterval(interval)
            let ids = sleepers.filter { $0.value.deadline <= current }.map(\.key)
            return ids.compactMap { sleepers.removeValue(forKey: $0) }
        }
        due.forEach { $0.continuation.resume() }
    }

    /// Suspends until `count` sleepers are waiting (for a deadline still ahead of the clock), or the
    /// task is cancelled (the suite's time limit), so a regression fails instead of hanging.
    func waitForSleepers(_ count: Int) async {
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let satisfied = lock.withLock { () -> Bool in
                    if sleepers.count >= count { return true }
                    if watchersCancelledEarly.remove(id) != nil { return true }
                    watchers[id] = (count, continuation)
                    return false
                }
                if satisfied { continuation.resume() }
            }
        } onCancel: {
            let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                if let watcher = watchers.removeValue(forKey: id) { return watcher.continuation }
                watchersCancelledEarly.insert(id)
                return nil
            }
            waiting?.resume()
        }
    }

    // Caller holds the lock.
    private func takeSatisfiedWatchers() -> [CheckedContinuation<Void, Never>] {
        let ids = watchers.filter { $0.value.count <= sleepers.count }.map(\.key)
        return ids.compactMap { watchers.removeValue(forKey: $0)?.continuation }
    }
}
