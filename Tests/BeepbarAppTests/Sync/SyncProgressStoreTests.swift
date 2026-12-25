import Combine
import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp
@testable import BeepbarEngine

/// D08 (#96): progress events are throttled before they reach the views, not after.
///
/// Core reports progress from its own tasks, once per file or more. The engine throttles each event
/// off its actor (`ProgressRelay`) on the engine clock, and only what survives is published to the
/// controller. These tests drive the engine's own progress sink through a scripted run, move the
/// clock by hand and count what reaches the progress store.
@MainActor
struct SyncProgressStoreTests {
    nonisolated private static func progress(_ completed: Int, total: Int) -> SyncProgress {
        SyncProgress(completed: completed, total: total, installed: 0, preservedLocal: 0, unchanged: completed, conflicts: 0, failures: 0)
    }

    /// Every non-empty value the store is given from now on.
    private final class Shown {
        private(set) var values: [SyncProgress] = []
        private var subscription: AnyCancellable?
        @MainActor init(_ store: SyncProgressStore) {
            subscription = store.$progress.dropFirst().sink { [weak self] value in
                if value.total > 0 { self?.values.append(value) }
            }
        }
    }

    /// What `report` handed to the engine, applied by the controller.
    private func report(_ progress: SyncProgress, to run: ScriptedRun, _ controller: WeBeepAuthenticationController) async {
        await run.report(progress)
        await controller.engineHostForTesting.settle()
    }

    private func startedRun(automatic: Bool = false) async throws -> (ScriptedRunFixture, ScriptedRun, ManualEngineClock) {
        let clock = ManualEngineClock()
        let fixture = try await ScriptedRunFixture.make(clock: clock)
        let run: ScriptedRun?
        if automatic {
            fixture.controller.setAutomaticSync(enabled: true)
            await fixture.controller.settleEngineForTesting()
            run = await fixture.controller.startAutomaticRunForTesting(fixture.runner)
        } else {
            run = await fixture.controller.startRunForTesting(fixture.runner)
        }
        return (fixture, try #require(run), clock)
    }

    /// Proves the throttle holds: with the clock still, 10 000 events show the first and the final one.
    @Test func burstOfEventsEntersTheMainActorOncePerInterval() async throws {
        let (fixture, run, _) = try await startedRun()
        defer { fixture.remove() }
        let shown = Shown(fixture.controller.progressStore)
        let total = 10_000
        for completed in 1...total { await run.report(Self.progress(completed, total: total)) }
        await fixture.controller.engineHostForTesting.settle()
        #expect(shown.values.count >= 1, "the first event and the final totals must be shown")
        #expect(shown.values.count <= 2, "\(shown.values.count) values shown for \(total) events within one interval")
        #expect(fixture.controller.progressStore.progress.completed == total, "the final totals are never throttled")
        #expect(fixture.controller.progressStore.progress.total == total)
        await fixture.controller.finishRunForTesting(run)
    }

    /// Byte-only changes are throttled too, and the store and menu show received bytes while the
    /// file count is still zero.
    @Test func activeDownloadBytesReachTheStoreAndMenuThroughTheThrottle() async throws {
        let (fixture, run, _) = try await startedRun()
        defer { fixture.remove() }
        let controller = fixture.controller
        let shown = Shown(controller.progressStore)
        for bytes in 500_000..<510_000 {
            await run.report(SyncProgress(completed: 0, total: 1, added: 0, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0, transfer: SyncTransferProgress(received: Int64(bytes), total: 1_000_000)))
        }
        await controller.engineHostForTesting.settle()
        let progress = controller.progressStore.progress
        #expect(shown.values.count > 0)
        #expect(shown.values.count <= 1)
        #expect(progress.completed == 0 && progress.installed == 0)
        guard let transfer = progress.transfer else {
            Issue.record("The transfer did not reach the store")
            return
        }
        #expect(transfer.received >= 500_000 && transfer.total == 1_000_000)
        let received = transfer.received.formatted(.byteCount(style: .file).locale(BeepbarStyle.locale))
        #expect(controller.menuBarSnapshot.detail == "0 di 1 file · download \(received) di 1 MB")
        await controller.finishRunForTesting(run)
    }

    /// Guards the ordering rule: an older event delivered late never moves the shown counter backwards.
    @Test func lateOlderEventIsIgnored() async throws {
        let (fixture, run, clock) = try await startedRun()
        defer { fixture.remove() }
        await report(Self.progress(10, total: 100), to: run, fixture.controller)
        clock.advance(by: 1)
        await report(Self.progress(3, total: 100), to: run, fixture.controller)
        #expect(fixture.controller.progressStore.progress.completed == 10)
        await fixture.controller.finishRunForTesting(run)
    }

    /// Events of a run that is over never touch the store, so a stale task cannot repaint the UI.
    @Test func supersededRunNeverReachesTheStore() async throws {
        let (fixture, stale, clock) = try await startedRun()
        defer { fixture.remove() }
        let controller = fixture.controller
        await report(Self.progress(5, total: 100), to: stale, controller)
        await controller.cancelRunForTesting()
        let next = try #require(await controller.startRunForTesting(fixture.runner))
        let shown = Shown(controller.progressStore)
        clock.advance(by: 1)
        await report(Self.progress(90, total: 100), to: stale, controller)
        await report(Self.progress(100, total: 100), to: stale, controller)
        #expect(controller.progressStore.progress.completed == 0)
        #expect(shown.values.isEmpty, "a finished run reached the store")
        await controller.finishRunForTesting(next)
    }

    /// Automatic runs use the 1 s cadence (#96: manual 200 ms, automatic 1 s): an event 400 ms after
    /// the first falls between the two windows, so a 200 ms cadence for automatic runs fails here.
    @Test func automaticRunUsesTheOneSecondCadence() async throws {
        let (fixture, run, clock) = try await startedRun(automatic: true)
        defer { fixture.remove() }
        let controller = fixture.controller
        let total = 2_000
        await report(Self.progress(1, total: total), to: run, controller)
        clock.advance(by: 0.4)
        await report(Self.progress(2, total: total), to: run, controller)
        #expect(controller.progressStore.progress.completed == 1, "an automatic run must hold an event 400 ms after the first until the 1 s window ends")
        let shown = Shown(controller.progressStore)
        for completed in 3...total { await run.report(Self.progress(completed, total: total)) }
        await controller.engineHostForTesting.settle()
        #expect(shown.values.count <= 1, "\(shown.values.count) values shown within one 1 s window")
        #expect(controller.progressStore.progress.completed == total)
        await controller.finishRunForTesting(run)
    }

    /// The mirror of the automatic case: a manual run shows an event sent 400 ms after the first,
    /// because its window is 200 ms.
    @Test func manualRunUsesTheTwoHundredMillisecondCadence() async throws {
        let (fixture, run, clock) = try await startedRun()
        defer { fixture.remove() }
        await report(Self.progress(1, total: 10), to: run, fixture.controller)
        clock.advance(by: 0.4)
        await report(Self.progress(2, total: 10), to: run, fixture.controller)
        #expect(fixture.controller.progressStore.progress.completed == 2)
        await fixture.controller.finishRunForTesting(run)
    }

    /// Once the run ends, late progress from its still-unwinding tasks is dropped: the completed state
    /// stays what the run's end left.
    @Test func eventsAfterTheRunClosedAreDropped() async throws {
        let (fixture, run, clock) = try await startedRun()
        defer { fixture.remove() }
        let controller = fixture.controller
        await report(Self.progress(1, total: 3), to: run, controller)
        await controller.finishRunForTesting(run, with: Self.progress(3, total: 3))
        let shown = Shown(controller.progressStore)
        clock.advance(by: 1)
        await report(Self.progress(2, total: 3), to: run, controller)
        await report(Self.progress(3, total: 3), to: run, controller)
        #expect(shown.values.isEmpty)
        #expect(controller.progressStore.progress.completed == 1, "the run's own stream is closed; the summary is shown through lastSyncSummary, not progress")
    }

    /// A new run starts from zero and is not polluted by the previous run.
    @Test func resetRetiresThePreviousRun() async throws {
        let (fixture, first, clock) = try await startedRun()
        defer { fixture.remove() }
        let controller = fixture.controller
        await report(Self.progress(7, total: 10), to: first, controller)
        await controller.finishRunForTesting(first, with: Self.progress(10, total: 10))
        let second = try #require(await controller.startRunForTesting(fixture.runner))
        #expect(controller.progressStore.progress.completed == 0)
        clock.advance(by: 1)
        await report(Self.progress(9, total: 10), to: first, controller)
        #expect(controller.progressStore.progress.completed == 0)
        await report(Self.progress(2, total: 10), to: second, controller)
        #expect(controller.progressStore.progress.completed == 2)
        await controller.finishRunForTesting(second)
    }
}
