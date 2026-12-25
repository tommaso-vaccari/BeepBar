import Foundation
import Testing
@testable import BeepbarApp

private final class ClockProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    private var wakeDates: [Date]
    private var deadlines: [Date] = []
    private var cancellationCount = 0
    let scheduled: AsyncStream<Void>
    private let scheduledContinuation: AsyncStream<Void>.Continuation

    init(now: Date, wakeDates: [Date] = []) {
        date = now
        self.wakeDates = wakeDates
        (scheduled, scheduledContinuation) = AsyncStream.makeStream()
    }

    func now() -> Date { lock.withLock { date } }
    func requests() -> [Date] { lock.withLock { deadlines } }
    func cancellations() -> Int { lock.withLock { cancellationCount } }

    func schedule(_ deadline: Date, fire: @escaping @Sendable () -> Void) -> SystemEngineClock.CancelTimer {
        let firesNow = lock.withLock {
            deadlines.append(deadline)
            guard !wakeDates.isEmpty else { return false }
            date = wakeDates.removeFirst()
            return true
        }
        scheduledContinuation.yield()
        if firesNow { fire() }
        return { [self] in lock.withLock { cancellationCount += 1 } }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct SystemEngineClockTests {
    @Test func expiredDeadlineDoesNotScheduleTimer() async throws {
        let current = Date(timeIntervalSince1970: 100)
        let probe = ClockProbe(now: current)
        let clock = SystemEngineClock(currentDate: probe.now, schedule: probe.schedule)

        #expect(clock.now() == current)
        try await clock.sleep(until: current.addingTimeInterval(-1))
        #expect(probe.requests().isEmpty)
    }

    @Test func rearmsAbsoluteDeadlineAfterAnEarlyWake() async throws {
        let current = Date(timeIntervalSince1970: 100)
        let deadline = current.addingTimeInterval(10)
        let probe = ClockProbe(now: current, wakeDates: [current.addingTimeInterval(4), deadline])
        let clock = SystemEngineClock(currentDate: probe.now, schedule: probe.schedule)

        try await clock.sleep(until: deadline)
        #expect(probe.requests() == [deadline, deadline])
        #expect(probe.cancellations() == 2)
    }

    @Test func cancellingSuspendedTaskCancelsTimer() async {
        let current = Date(timeIntervalSince1970: 100)
        let probe = ClockProbe(now: current)
        let clock = SystemEngineClock(currentDate: probe.now, schedule: probe.schedule)
        let task = Task { try await clock.sleep(until: current.addingTimeInterval(10)) }
        var requests = probe.scheduled.makeAsyncIterator()
        _ = await requests.next()
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(probe.cancellations() == 1)
    }

    @Test func alreadyCancelledTaskThrowsEvenForExpiredDeadline() async {
        let current = Date(timeIntervalSince1970: 100)
        let probe = ClockProbe(now: current)
        let clock = SystemEngineClock(currentDate: probe.now, schedule: probe.schedule)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await clock.sleep(until: current.addingTimeInterval(-1))
        }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(probe.requests().isEmpty)
    }
}
