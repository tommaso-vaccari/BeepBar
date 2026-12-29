import BeepbarEngine
import Foundation

/// Observer for tests: records what it was told and lets a test `await` a generation instead of
/// sleeping. One publish can deliver several events under one generation, one at a time: a test
/// that reads `recorded` waits for the event it needs (`wait(for:generation:)`), not only for the
/// generation. Waiting is cancellation-aware, so the suite's time limit turns a regression that
/// would hang a test into a failure (the wait returns early and the following `#expect` fails).
final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [(event: EngineEvent, generation: UInt64)] = []
    private var waiters: [Int: (event: EngineEvent?, generation: UInt64, continuation: CheckedContinuation<Void, Never>)] = [:]
    private var cancelledEarly: Set<Int> = []
    private var nextID = 0

    var recorded: [(event: EngineEvent, generation: UInt64)] { lock.withLock { events } }

    func record(_ event: EngineEvent, _ generation: UInt64) {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            events.append((event, generation))
            let ids = waiters.filter { $0.value.generation <= generation && ($0.value.event ?? event) == event }.map(\.key)
            return ids.compactMap { waiters.removeValue(forKey: $0)?.continuation }
        }
        ready.forEach { $0.resume() }
    }

    /// Returns once an event with `generation >= target` has been delivered, or the task is cancelled.
    func waitForGeneration(_ target: UInt64) async {
        await wait(matching: nil, generation: target)
    }

    /// Returns once `event` itself has been delivered with `generation >= target`, or the task is cancelled.
    func wait(for event: EngineEvent, generation target: UInt64) async {
        await wait(matching: event, generation: target)
    }

    private func wait(matching event: EngineEvent?, generation target: UInt64) async {
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let done = lock.withLock { () -> Bool in
                    if events.contains(where: { $0.generation >= target && (event ?? $0.event) == $0.event }) { return true }
                    if cancelledEarly.remove(id) != nil { return true }
                    waiters[id] = (event, target, continuation)
                    return false
                }
                if done { continuation.resume() }
            }
        } onCancel: {
            let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                if let waiter = waiters.removeValue(forKey: id) { return waiter.continuation }
                cancelledEarly.insert(id)  // cancelled before the wait registered
                return nil
            }
            waiting?.resume()
        }
    }
}
