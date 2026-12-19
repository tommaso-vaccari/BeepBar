import BeepbarCore
import Foundation

/// Decides, off the actor and behind a lock, which progress events of one run reach the status. The
/// engine actor is entered only for the updates that survive (D08, #96: a hop per file would cost
/// one actor turn per file). Time comes from the engine clock, never the system one, so a test moves
/// it by hand; `SyncProgressThrottle` wants `ContinuousClock` instants, so the clock's seconds since
/// the run began are added to one anchor instant (only differences matter to the throttle).
final class ProgressRelay: @unchecked Sendable {
    /// 4.0.x manual cadence (an automatic run uses one second, #458): at most 5 updates a second,
    /// plus the final one, against the budget of 10 (B5).
    static let manualInterval = Duration.milliseconds(200)

    private let lock = NSLock()
    private var throttle: SyncProgressThrottle
    private var isOpen = true
    private let clock: any EngineClock
    private let anchorDate: Date
    private let anchor = ContinuousClock.now

    init(clock: any EngineClock, interval: Duration = ProgressRelay.manualInterval) {
        self.clock = clock
        anchorDate = clock.now()
        throttle = SyncProgressThrottle(minimumInterval: interval)
    }

    /// Retires the run: nothing it reports afterwards is accepted.
    func close() {
        lock.lock()
        isOpen = false
        lock.unlock()
    }

    var isCurrent: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isOpen
    }

    /// `nil` means nothing to show.
    func accept(_ progress: SyncProgress) -> SyncProgress? {
        let elapsed = clock.now().timeIntervalSince(anchorDate)
        let now = anchor.advanced(by: .seconds(elapsed))
        lock.lock()
        defer { lock.unlock() }
        guard isOpen else { return nil }
        return throttle.accept(progress, now: now)
    }
}

/// The running run's task, reachable without the actor so `requestShutdown()` can cancel it
/// synchronously (4.0.x `prepareForTermination` cancels `syncTask` the same way).
final class RunTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var cancelled = false

    func set(_ task: Task<Void, Never>?) {
        lock.lock()
        self.task = task
        let late = cancelled ? task : nil
        lock.unlock()
        late?.cancel()
    }

    /// Cancels the current run and any run set afterwards (the engine is shutting down).
    func cancelForShutdown() {
        lock.lock()
        cancelled = true
        let running = task
        lock.unlock()
        running?.cancel()
    }
}

/// `.syncStatus` events wait in the delivery stream one at a time: while one is pending, a newer
/// status change adds none, because the reader takes `snapshot()` when it is delivered and sees the
/// newest anyway (docs/windows-c-api.md, "Coalescing"). The delivery task releases it just before it
/// calls the observer, so a change published after that queues a new event.
final class StatusCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = false

    /// `true` when the caller may queue the event.
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if pending { return false }
        pending = true
        return true
    }

    func release() {
        lock.lock()
        pending = false
        lock.unlock()
    }
}
