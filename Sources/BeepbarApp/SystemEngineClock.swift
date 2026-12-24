#if canImport(BeepbarEngine)
import BeepbarEngine
#endif
import Dispatch
import Foundation

/// Adapts the engine's wall-clock deadlines without creating work between requests.
struct SystemEngineClock: EngineClock {
    typealias CancelTimer = @Sendable () -> Void
    typealias Schedule = @Sendable (Date, @escaping @Sendable () -> Void) -> CancelTimer

    private let currentDate: @Sendable () -> Date
    private let schedule: Schedule

    init(
        currentDate: @escaping @Sendable () -> Date = { Date() },
        schedule: @escaping Schedule = SystemEngineClock.scheduleWallTimer
    ) {
        self.currentDate = currentDate
        self.schedule = schedule
    }

    func now() -> Date { currentDate() }

    func sleep(until deadline: Date) async throws {
        while true {
            try Task.checkCancellation()
            guard deadline > currentDate() else { return }
            let wait = DeadlineWait()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    guard wait.install(continuation) else { return }
                    let cancel = schedule(deadline) { wait.complete(.success(())) }
                    wait.attach(cancel)
                }
            } onCancel: {
                wait.complete(.failure(CancellationError()))
            }
            // A clock adjustment between the timer firing and this read may move the deadline back
            // into the future. Re-arm for that same absolute deadline instead of returning early.
        }
    }

    private static func scheduleWallTimer(deadline: Date, fire: @escaping @Sendable () -> Void) -> CancelTimer {
        let seconds = deadline.timeIntervalSince1970
        let wallDeadline: DispatchWallTime
        if seconds.isFinite, seconds >= Double(Int.min), seconds < Double(Int.max) {
            let wholeSeconds = floor(seconds)
            let instant = timespec(tv_sec: Int(wholeSeconds), tv_nsec: Int((seconds - wholeSeconds) * 1_000_000_000))
            wallDeadline = DispatchWallTime(timespec: instant)
        } else {
            wallDeadline = seconds < 0 ? .now() : .distantFuture
        }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(wallDeadline: wallDeadline, leeway: .nanoseconds(0))
        timer.setEventHandler(handler: fire)
        timer.activate()
        return { timer.cancel() }
    }
}

/// Timer delivery and task cancellation may race, including before timer registration returns.
/// Exactly one path resumes the continuation; a late timer is cancelled as soon as it is attached.
private final class DeadlineWait: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var continuation: CheckedContinuation<Void, any Error>?
    private var cancelTimer: SystemEngineClock.CancelTimer?

    func install(_ continuation: CheckedContinuation<Void, any Error>) -> Bool {
        lock.lock()
        guard !finished else {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    func attach(_ cancel: @escaping SystemEngineClock.CancelTimer) {
        lock.lock()
        if finished {
            lock.unlock()
            cancel()
        } else {
            cancelTimer = cancel
            lock.unlock()
        }
    }

    func complete(_ result: Result<Void, any Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = self.continuation
        let cancelTimer = self.cancelTimer
        self.continuation = nil
        self.cancelTimer = nil
        lock.unlock()
        cancelTimer?()
        continuation?.resume(with: result)
    }
}
