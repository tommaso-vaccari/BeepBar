import Foundation
import Testing
@testable import BeepbarApp

/// The Mac's single wake-up while a server holds automatic sync back (#866): a clock moved by hand
/// and registrations that are only recorded; no macOS activity is registered.
@MainActor struct BackgroundSyncSchedulerTests {
    @Test func aHoldTurnsTheRepeatingRegistrationIntoOneWakeUpAtItsDate() async {
        let system = FakeActivities()
        let scheduler = system.scheduler { .finished }
        scheduler.configure(intervalSeconds: 3_600)
        #expect(system.requests == [FakeActivities.repeating])
        let due = system.now.addingTimeInterval(4_000)
        scheduler.configure(intervalSeconds: 3_600, notBefore: due)
        scheduler.configure(intervalSeconds: 3_600, notBefore: due)
        #expect(system.requests == [FakeActivities.repeating, .init(interval: 4_060, tolerance: 60, repeats: false)])
        #expect(system.invalidated == [0])

        // Early, and the engine still holds: armed again for what is left.
        system.now += 3_000
        _ = await system.fire(1)
        #expect(system.requests.last == .init(interval: 1_060, tolerance: 60, repeats: false))
        // At the date the run starts: back to repeating.
        system.now += 1_000
        _ = await system.fire(2)
        #expect(system.requests.last == FakeActivities.repeating && system.requests.count == 4)
    }

    @Test func aHoldThatEndsOrAScheduleTurnedOffDropsTheWakeUp() {
        let system = FakeActivities()
        let scheduler = system.scheduler { .finished }
        scheduler.configure(intervalSeconds: 3_600, notBefore: system.now.addingTimeInterval(100))
        scheduler.configure(intervalSeconds: 3_600)
        #expect(system.requests.last == FakeActivities.repeating && system.invalidated == [0])
        scheduler.configure(intervalSeconds: nil)
        #expect(system.invalidated == [0, 1] && system.requests.count == 2)
    }

    /// A refusal met by the callback's own run: its registration stays until the callback ends.
    @Test func aDateMovedDuringACallbackWaitsForItsEndAndCancelsNothing() async {
        let system = FakeActivities()
        let box = Box()
        let due = system.now.addingTimeInterval(4_000)
        let scheduler = system.scheduler {
            box.scheduler?.configure(intervalSeconds: 3_600, notBefore: due)
            box.cancelled = Task.isCancelled
            box.registrationsDuringRun = system.requests.count
            return .finished
        }
        box.scheduler = scheduler
        scheduler.configure(intervalSeconds: 3_600)
        _ = await system.fire(0)
        #expect(box.registrationsDuringRun == 1 && !box.cancelled)
        #expect(system.requests.last == .init(interval: 4_060, tolerance: 60, repeats: false))
    }
}

@MainActor private final class Box {
    var scheduler: BackgroundSyncScheduler?
    var cancelled = true
    var registrationsDuringRun = 0
}

@MainActor private final class FakeActivities {
    static let repeating = BackgroundActivityRequest(interval: 3_600, tolerance: 1_800, repeats: true)
    var now = Date(timeIntervalSince1970: 1_000_000)
    private(set) var requests: [BackgroundActivityRequest] = []
    private(set) var invalidated: [Int] = []
    private var callbacks: [@Sendable (@escaping NSBackgroundActivityScheduler.CompletionHandler) -> Void] = []

    func scheduler(_ run: @escaping @MainActor () async -> AutomaticSyncOutcome) -> BackgroundSyncScheduler {
        let scheduler = BackgroundSyncScheduler(now: { self.now }, run: run)
        scheduler.setRegistrationForTesting { request, callback in
            let index = self.requests.count
            self.requests.append(request)
            self.callbacks.append(callback)
            return BackgroundActivityRegistration(invalidate: { self.invalidated.append(index) })
        }
        return scheduler
    }

    func fire(_ index: Int) async -> NSBackgroundActivityScheduler.Result {
        let callback = callbacks[index]
        return await withCheckedContinuation { continuation in callback { continuation.resume(returning: $0) } }
    }
}
