import Foundation
import Testing
@testable import BeepbarApp

private final class ClockProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    private var wakeDates: [Date]
    private var sleeps: [Duration] = []

    init(now: Date, wakeDates: [Date] = []) {
        date = now
        self.wakeDates = wakeDates
    }

    func now() -> Date { lock.withLock { date } }
    func requests() -> [Duration] { lock.withLock { sleeps } }

    func sleep(_ duration: Duration) throws {
        try lock.withLock {
            sleeps.append(duration)
            guard !wakeDates.isEmpty else { throw ProbeError.unexpectedSleep }
            date = wakeDates.removeFirst()
        }
    }

    enum ProbeError: Error { case unexpectedSleep }
}

struct SystemEngineClockTests {
    @Test func expiredDeadlineDoesNotSleep() async throws {
        let current = Date(timeIntervalSince1970: 100)
        let probe = ClockProbe(now: current)
        let clock = SystemEngineClock(currentDate: probe.now, sleepFor: probe.sleep)

        #expect(clock.now() == current)
        try await clock.sleep(until: current.addingTimeInterval(-1))
        #expect(probe.requests().isEmpty)
    }

    @Test func waitsAgainIfWallClockIsStillBeforeDeadline() async throws {
        let current = Date(timeIntervalSince1970: 100)
        let deadline = current.addingTimeInterval(10)
        let probe = ClockProbe(now: current, wakeDates: [current.addingTimeInterval(4), deadline])
        let clock = SystemEngineClock(currentDate: probe.now, sleepFor: probe.sleep)

        try await clock.sleep(until: deadline)
        #expect(probe.requests() == [.seconds(10), .seconds(6)])
    }

    @Test func propagatesSleeperCancellation() async {
        let current = Date(timeIntervalSince1970: 100)
        let clock = SystemEngineClock(currentDate: { current }, sleepFor: { _ in throw CancellationError() })

        await #expect(throws: CancellationError.self) {
            try await clock.sleep(until: current.addingTimeInterval(10))
        }
    }
}
