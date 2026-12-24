import BeepbarCore
@testable import BeepbarEngine
import Foundation
import os
import Testing
@testable import BeepbarApp

/// What the app adds on top of the engine's runs (#465): the mapping of a run's end, the CLI
/// history, the system scheduler's callback and the quit.
struct EngineRunAppTests {
    @Test func everyRunOutcomeMapsToItsMaterialsEnd() {
        let cases: [(RunOutcome, MaterialsRunEnd)] = [
            (.completed(conflicts: 2, failures: 3), .completed(conflicts: 2, failures: 3)),
            (.pendingChoicesUnreadable, .pendingChoicesUnreadable),
            (.cancelled, .cancelled),
            (.serviceFailure(.connectivity), .serviceFailure(.connectivity)),
            (.localFailure, .localFailure),
            (.unconfigured, .unconfigured),
            (.credentialUnavailable, .credentialUnavailable),
            (.pausedMidRun(.dataSaver(.lowDataMode)), .pausedMidRun(.lowDataMode)),
            (.pausedMidRun(.metered), .pausedMidRun(.hotspot)),
            (.deferredWhileBusy, .deferredWhileBusy),
        ]
        for (outcome, end) in cases { #expect(WeBeepAuthenticationController.materialsEnd(outcome) == end, "\(outcome)") }
    }

    @Test func aMeteredPauseReadsAsAHotspot() {
        #expect(WeBeepAuthenticationController.dataSaverPause(.dataSaver(.hotspot)) == .hotspot)
        #expect(WeBeepAuthenticationController.dataSaverPause(.dataSaver(.lowDataMode)) == .lowDataMode)
        #expect(WeBeepAuthenticationController.dataSaverPause(.metered) == .hotspot)
    }

    /// Why a tick that recorded no run ran none, from the schedule the engine published.
    @Test func aSkippedTickSaysWhy() {
        func end(wanted: Bool = true, pause: SchedulePause? = nil, retry: Bool = false, lowPower: Bool = false) -> MaterialsRunEnd {
            var schedule = ScheduleSnapshot()
            schedule.isWanted = wanted
            schedule.pause = pause
            schedule.retryPending = retry
            return WeBeepAuthenticationController.skippedRunEnd(schedule: schedule, lowPowerMode: lowPower)
        }
        #expect(end(wanted: false, pause: .metered, retry: true) == .scheduleChanged)
        #expect(end(pause: .dataSaver(.lowDataMode), retry: true) == .notRun(.pause(.lowDataMode)))
        #expect(end(retry: true, lowPower: true) == .notRun(.deferForLowPowerMode))
        #expect(end(retry: true) == .notRun(.deferWhileBusy))
        #expect(end(lowPower: true) == .notRun(.skipUnconfigured))
    }

    /// One history entry per run, each with its own counts, not the status's aggregate (#412).
    @Test @MainActor func everyRunIsAHistoryEntryWithItsOwnSummary() async throws {
        let fixture = try await ScriptedRunFixture.make()
        defer { fixture.remove() }
        let controller = fixture.controller
        #expect(await controller.syncForTesting(fixture.runner, result: ScriptedSyncRunner.progress(added: 2, failures: 1)))
        #expect(await controller.syncForTesting(fixture.runner, result: ScriptedSyncRunner.progress(added: 5)))

        let response = await controller.terminalResponse(["runs"])
        let fields = try #require(try JSONSerialization.jsonObject(with: response.json) as? [String: Any])
        let items = try #require(fields["items"] as? [[String: Any]])
        #expect(items.compactMap { ($0["counts"] as? [String: Int])?["added"] } == [5, 2])
        #expect(items.compactMap { ($0["counts"] as? [String: Int])?["failures"] } == [0, 1])
        #expect(items.compactMap { $0["outcome"] as? String } == ["completed", "completed_with_issues"])
        #expect(Set(items.compactMap { $0["runId"] as? String }).count == 2)
    }

    /// Quitting cancels the run in flight and hands the quit a task that ends with it; nothing of the
    /// cancelled run is saved.
    @Test @MainActor func quittingDuringARunCancelsItAndSavesNothing() async throws {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let fixture = try await ScriptedRunFixture.make(defaults: defaults)
        defer { fixture.remove() }
        let controller = fixture.controller
        _ = try #require(await controller.startRunForTesting(fixture.runner))
        defaults.resetWrites()

        let quit = try #require(controller.prepareForTermination())
        #expect(controller.syncState == .cancelling)
        await quit.value

        #expect(await controller.engineHostForTesting.engine.runTaskForTesting == nil)
        #expect(defaults.writes.filter { $0.contains("last-successful-") }.isEmpty, "\(defaults.writes)")
        #expect(controller.lastSyncSummary == nil)
    }

    /// The system scheduler's callback is answered only when the run it started has ended: the system
    /// activity covers the run.
    @Test @MainActor func theSchedulerCallbackIsHeldUntilItsRunEnds() async throws {
        let fixture = try await ScriptedRunFixture.make()
        defer { fixture.remove() }
        let controller = fixture.controller
        controller.setAutomaticSync(enabled: true)
        await controller.settleEngineForTesting()
        let ended = OSAllocatedUnfairLock(initialState: false)
        let tick = Task { @MainActor in
            let outcome = await controller.runAutomaticSyncForTesting()
            ended.withLock { $0 = true }
            return outcome
        }
        let run = try #require(await fixture.runner.nextRun())
        await drainMainQueue()
        #expect(!ended.withLock { $0 }, "answered while the run was still held")
        run.finish(ScriptedSyncRunner.progress())
        #expect(await tick.value == .finished)
    }

    /// In Low Power Mode the tick runs nothing and asks the scheduler to try again later.
    @Test @MainActor func aLowPowerTickIsDeferred() async throws {
        let power = ScriptedPower()
        power.isLowPower = true
        let fixture = try await ScriptedRunFixture.make(power: power)
        defer { fixture.remove() }
        let controller = fixture.controller
        controller.setAutomaticSync(enabled: true)
        await controller.settleEngineForTesting()
        #expect(await controller.runAutomaticSyncForTesting() == .deferred)
        #expect(!controller.isSyncActive)
        #expect(await controller.engineHostForTesting.engine.snapshot().sync.recentRuns.isEmpty)
    }
}
