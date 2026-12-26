import Foundation

/// Runs what is already queued on the main queue and on the main actor: the `Task { @MainActor }`
/// hops after a KVO change or a notification, and the notifications delivered on the main queue.
/// No clock: each round goes to the back of the main queue, and a few rounds cover a hop that
/// queues another one. It can't cover work still on a background thread; wait for that with a
/// condition first.
@MainActor func drainMainQueue(rounds: Int = 5) async {
    for _ in 0..<rounds {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        for _ in 0..<10 { await Task.yield() }
    }
}
