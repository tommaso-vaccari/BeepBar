import BeepbarCore
import Foundation

/// Decides, off the actor and behind a lock, which progress events of one run reach the status. The
/// engine actor is entered only for the updates that survive (D08, #96: a hop per file would cost
/// one actor turn per file). Time comes from the engine clock, never the system one, so a test moves
/// it by hand; `SyncProgressThrottle` wants `ContinuousClock` instants, so the clock's seconds since
/// the run began are added to one anchor instant (only differences matter to the throttle).
final class ProgressRelay: @unchecked Sendable {
    /// 4.0.x manual cadence: at most 5 updates a second, plus the final one, against the budget of
    /// 10 (B5).
    static let manualInterval = Duration.milliseconds(200)
    /// Nobody watches an automatic run: 4.0.x showed it once a second (#96).
    static let automaticInterval = Duration.seconds(1)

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

    /// Cancels the current task only; a later one runs.
    func cancel() {
        lock.lock()
        let running = task
        task = nil
        lock.unlock()
        running?.cancel()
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

/// `.syncStatus` events coalesce as docs/windows-c-api.md ("Coalescing") says: a new one replaces the
/// pending one, carries the newer generation and moves to the back of the queue, so delivered
/// generations never decrease. A replaced event is dropped when the delivery task reaches it; the
/// delivery task takes the pending one just before it calls the observer.
final class StatusCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: UInt64?

    /// A new event replaces the pending one: only the newest generation is delivered.
    func queue(_ generation: UInt64) {
        lock.lock()
        pending = generation
        lock.unlock()
    }

    /// `true` when `generation` is the pending event and so is delivered; a replaced one is dropped.
    func deliver(_ generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard pending == generation else { return false }
        pending = nil
        return true
    }
}
