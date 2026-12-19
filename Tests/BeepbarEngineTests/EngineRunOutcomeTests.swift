@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// The error mapping of `startManualSync`, one test per error, plus the acceptance criteria #412
/// (a course run reports its own result) and #410 (an excluded-material update is acknowledged only
/// after delivery). The runner is scripted; the engine, the database folder and the settings are real.
@Suite(.timeLimit(.minutes(1)))
struct EngineRunOutcomeTests {
    /// An all-courses run whose runner throws `error`; returns once the run recorded its end or,
    /// for a run that records none, once it is no longer active.
    func failing(_ error: any Error, harness: RunHarness) async {
        harness.runner.script { _, _ in throw error }
        await harness.runToEnd(ends: 1)
    }

    func expectNothingSaved(_ h: RunHarness) {
        #expect(h.install.fakes.settings.value(h.summaryKey) == nil && h.install.fakes.settings.value(h.timeKey) == nil, "a failed run saved a result")
    }

    // MARK: Error mapping

    @Test func cancellationErrorEndsAsCancelledAndPutsTheOldStateBack() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await failing(CancellationError(), harness: h)
        #expect(h.phase == .readyUnchecked)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .cancelled)
        expectNothingSaved(h)
    }

    @Test(arguments: [
        (WeBeepAPIError.network(.offline), AppFailure.connectivity, SyncServiceFailure.connectivity),
        (.network(.timedOut), .connectivity, .connectivity),
        (.transport(503), .serviceUnavailable, .serviceUnavailable),
        (.malformedPayload, .incompatibleResponse, .incompatibleResponse),
        (.invalidResponse, .incompatibleResponse, .incompatibleResponse),
    ])
    func aWeBeepErrorShowsItsFailureAndRecordsItAsAServiceFailure(error: WeBeepAPIError, shown: AppFailure, recorded: SyncServiceFailure) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await failing(error, harness: h)
        #expect(h.phase == .failed(shown))
        #expect(h.snapshot.sync.failure == shown)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .serviceFailure(recorded))
        #expect(h.snapshot.account.state == .connected, "only a rejected token expires the account")
        expectNothingSaved(h)
    }

    @Test func aRejectedTokenExpiresTheAccount() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await failing(WeBeepAPIError.invalidToken, harness: h)
        #expect(h.phase == .failed(.authenticationExpired))
        #expect(h.snapshot.account.state == .expired)
        #expect(h.snapshot.settings.credentialExpired)
        #expect(h.install.fakes.settings.value(EngineSettings.Key.credentialExpired) == .bool(true))
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .serviceFailure(.authenticationExpired))
        await h.recorder.waitForGeneration(h.snapshot.generation)
        #expect(h.recorder.recorded.map(\.event).contains(.account))
    }

    @Test(arguments: [CredentialStoreError.absent, .corrupt])
    func anUnreadableCredentialForgetsTheAccount(error: CredentialStoreError) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.install.fakes.credentials.failLoads(with: error)
        h.runner.script { _, _ in Issue.record("the runner was called without a token"); return FakeSyncRunner.progress() }
        await h.runToEnd(ends: 1)
        #expect(h.phase == .loginRequired)
        #expect(h.snapshot.account.state == .notConnected && h.snapshot.courses.courses.isEmpty)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .credentialUnavailable)
        #expect(h.runner.requests.isEmpty)
        expectNothingSaved(h)
    }

    @Test func aCredentialThatCannotBeWrittenShowsAFailureAndKeepsTheAccount() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.install.fakes.credentials.failLoads(with: .write)
        await h.runToEnd(ends: 1)
        #expect(h.phase == .failed(.credentialUnavailable))
        #expect(h.snapshot.account.state == .connected && !h.snapshot.courses.courses.isEmpty)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .credentialUnavailable)
    }

    @Test func aFailedMaterialsCleanupStopsTheRunBeforeItStarts() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.runner.failPrepare(with: CourseMaterialsCleanupError())
        await h.runToEnd(ends: 1)
        #expect(h.phase == .failed(.local(CourseMaterialsCleanupError.message)))
        #expect(h.runner.requests.isEmpty && h.runner.prepareCount == 1)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .localFailure)
        expectNothingSaved(h)
    }

    @Test func aBusyFolderShowsTheTryAgainMessage() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await failing(RootOperationGateError.busy(.renaming(1)), harness: h)
        #expect(h.phase == .failed(.local(BilingualText("Un'altra operazione è in corso sulla cartella. Riprova tra poco.", "Another operation is running on the folder. Try again shortly."))))
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .localFailure)
        expectNothingSaved(h)
    }

    @Test func anUnreadableInterruptedMoveNamesThePath() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let path = try RelativePath("Analisi I/Lab 1/notes.pdf")
        await failing(RemoteMoveRecoveryError(path: path), harness: h)
        guard case .failed(.local(let message)) = h.phase else {
            Issue.record("the run did not fail locally: \(h.phase)")
            return
        }
        #expect(message == SyncCopy.unreadableMoveMessage(path))
        #expect(message.text.contains("Analisi I/Lab 1/notes.pdf"))
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .localFailure)
        #expect(!h.snapshot.courses.recoveryBlocked, "an unreadable path is not an unfinished rename")
    }

    @Test func anUnfinishedFolderRenameBlocksRecovery() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await failing(PendingCourseFolderRenameError(), harness: h)
        #expect(h.phase == .recoveryBlocked)
        #expect(h.snapshot.courses.recoveryBlocked, "course changes stay refused until recovery (#459) settles the rename")
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .localFailure)
        // Course changes are refused too.
        await h.run(.setCourseEnabled(id: 2, enabled: true))
        #expect(h.snapshot.lastRejection == .state)
    }

    @Test func anyOtherErrorShowsAnIncompleteSync() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await failing(SyncDatabaseError.execution, harness: h)
        #expect(h.phase == .failed(.partialSync))
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .localFailure)
        expectNothingSaved(h)
    }

    @Test func pendingChoicesThatCannotBeReadEndTheRunAsUnreadable() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.runner.setPending(.failure(FakeSyncRunner.Injected()))
        await h.runToEnd(ends: 1)
        #expect(h.phase == .failed(.local(BilingualText("Impossibile leggere le scelte in sospeso. Riprova.", "Couldn't read pending choices. Try again."))))
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .pendingChoicesUnreadable)
        expectNothingSaved(h)
    }

    @Test func openConflictsShowTheConflictsStateAndStillSaveTheResult() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.runner.setPending(.success(PendingChoiceCounts(conflicts: 2, remoteChanges: 1)))
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 1, conflicts: 2) }
        await h.runToEnd(ends: 1)
        guard case .conflicts(2, let summary?) = h.phase else {
            Issue.record("not the conflicts state: \(h.phase)")
            return
        }
        #expect(h.savedSummary == summary)
        let end = try #require(h.snapshot.sync.recentRuns.first)
        #expect(end.outcome == .completed(conflicts: 2, failures: 0) && end.pendingChoiceCount == 3)
    }

    // MARK: #412: each run is reported from its own result

    /// All courses, then one: the aggregate status and each run's record come from that run's own
    /// result. Course B's failure from the first run keeps the status incomplete after a clean run
    /// of course A, and the second run's record carries only course A.
    @Test func aCourseRunNeverPublishesAnAllClearOverAnotherCoursesFailures() async throws {
        let h = try await RunHarness.make(bothEnabled: true)
        defer { h.remove() }
        let failed = FailedSyncItem(id: "r2", name: "dispensa.pdf", reason: "r")
        h.runner.script { _, _ in
            FakeSyncRunner.progress(
                added: 1, failures: 1, perCourse: [courseCount(1, folder: "Analisi I", added: 1), courseCount(2, folder: "Fisica", failed: [failed])])
        }
        await h.runToEnd(ends: 1)
        guard case .partial(let first) = h.phase else {
            Issue.record("the first run did not end partial: \(h.phase)")
            return
        }
        #expect(first.failures == 1 && first.perCourse.map(\.courseID) == [1, 2])
        #expect(h.savedSummary == nil, "a result with failures was saved")

        h.install.fakes.clock.advance(by: 60)
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 2, perCourse: [courseCount(1, folder: "Analisi I", added: 2)]) }
        await h.runToEnd(.course(1), ends: 2)

        guard case .partial(let aggregate) = h.phase else {
            Issue.record("a clean run of course A published \(h.phase) over course B's failure")
            return
        }
        #expect(aggregate.failures == 1, "course B's failure was lost")
        #expect(aggregate.perCourse.map(\.courseID) == [1, 2])
        #expect(aggregate.perCourse.first { $0.courseID == 1 }?.added == 2)
        #expect(aggregate.completedAt == first.completedAt, "a one-course run moved the time of the last complete run")
        #expect(h.savedSummary == nil && h.install.fakes.settings.value(h.timeKey) == nil)

        let runs = h.snapshot.sync.recentRuns
        #expect(runs.count == 2)
        // Each record is that run's own result, never the aggregate.
        #expect(runs[0].summary?.failures == 1 && runs[0].summary?.perCourse.map(\.courseID) == [1, 2])
        #expect(runs[1].summary?.failures == 0 && runs[1].summary?.added == 2 && runs[1].summary?.perCourse.map(\.courseID) == [1])
        #expect(runs[1].outcome == .completed(conflicts: 0, failures: 0))
        #expect(runs[1].operationID != runs[0].operationID)
        // The request of the second run synced course 1 alone.
        #expect(h.runner.requests.last?.targets == [SyncTarget(courseID: 1, localFolder: "Analisi I")])

        // Course B fixed: now the aggregate is clean, saved, and still carries the first run's time.
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 1, perCourse: [courseCount(2, folder: "Fisica", added: 1)]) }
        await h.runToEnd(.course(2), ends: 3)
        guard case .synced(let healed) = h.phase else {
            Issue.record("the failure was fixed but the status is \(h.phase)")
            return
        }
        #expect(healed.failures == 0 && healed.completedAt == first.completedAt)
        #expect(h.savedSummary == healed)
    }

    /// With an earlier complete result, a one-course run keeps its time (the saved «last synced» is
    /// not touched) and the other courses' counts.
    @Test func aOneCourseRunKeepsTheTimeOfTheLastCompleteSync() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.runner.script { _, _ in FakeSyncRunner.progress(unchanged: 7, perCourse: []) }
        await h.runToEnd(ends: 1)
        let time = try #require(h.snapshot.sync.summary?.completedAt)
        h.install.fakes.clock.advance(by: 3_600)
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 1, perCourse: [courseCount(1, folder: "Analisi I", added: 1)]) }
        await h.runToEnd(.course(1), ends: 2)
        let summary = try #require(h.snapshot.sync.summary)
        #expect(summary.completedAt == time)
        #expect(summary.perCourse.map(\.courseID) == [1])
        #expect(summary.unchanged == 7)
        #expect(EngineSettings.lastSuccessfulReconciliation(in: h.install.fakes.settings, root: h.install.rootID) == time)
    }

    /// Without an earlier complete result a one-course run publishes none: it cannot stand for a
    /// sync of every course. Its own record still carries what it did.
    @Test func aOneCourseRunWithNoEarlierResultPublishesNoSummary() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 1, perCourse: [courseCount(1, folder: "Analisi I", added: 1)]) }
        await h.runToEnd(.course(1), ends: 1)
        #expect(h.phase == .readyUnchecked)
        #expect(h.snapshot.sync.summary == nil)
        #expect(h.savedSummary == nil)
        #expect(h.snapshot.sync.recentRuns[0].summary?.added == 1)
    }

    // MARK: #410: acknowledged only after delivery

    let update = ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "notes.pdf", revision: "v2")

    @Test func anUpdateIsAcknowledgedOnlyWhenTheHostConfirmsItsDelivery() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let update = update
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [update]) }
        await h.runToEnd(ends: 1)
        #expect(h.snapshot.sync.excludedUpdates == [update], "the accepted run did not deliver the update")
        #expect(h.runner.acknowledged.isEmpty, "the revision was recorded before the host showed it")

        await h.run(.acknowledgeExcludedUpdates([update]))
        #expect(h.runner.acknowledged == [[update]])
        #expect(h.snapshot.sync.excludedUpdates.isEmpty)
        #expect(h.snapshot.lastRejection == nil)
        // Acknowledging again changes nothing and records nothing more.
        await h.run(.acknowledgeExcludedUpdates([update]))
        #expect(h.runner.acknowledged == [[update]])
    }

    /// A run cancelled before delivery leaves the revision pending; the retry reports it again, the
    /// acknowledgement records it, and the run after that, which Core no longer reports it to, shows none.
    @Test func aCancelBeforeDeliveryLeavesTheRevisionPendingAndARetryDeliversIt() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let update = update
        let gate = RunGate()
        h.runner.script { _, _ in
            try await gate.wait()
            return FakeSyncRunner.progress(excluded: [update])
        }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        #expect(h.engine.submit(.cancelSync) == .ok)
        await h.until { $0.sync.recentRuns.count == 1 }
        #expect(h.snapshot.sync.excludedUpdates.isEmpty && h.runner.acknowledged.isEmpty, "a cancelled run delivered or recorded the update")

        // The retry: Core reports the still-pending revision again.
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [update]) }
        await h.runToEnd(ends: 2)
        #expect(h.snapshot.sync.excludedUpdates == [update])
        await h.run(.acknowledgeExcludedUpdates([update]))
        #expect(h.runner.acknowledged == [[update]])

        // After the acknowledgement Core reports nothing, and the status stays clear.
        h.runner.script { _, _ in FakeSyncRunner.progress() }
        await h.runToEnd(ends: 3)
        #expect(h.snapshot.sync.excludedUpdates.isEmpty)
        #expect(h.runner.acknowledged == [[update]])
    }

    @Test func aFailedAcknowledgementKeepsTheUpdatePendingForTheNextOne() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let update = update
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [update]) }
        await h.runToEnd(ends: 1)
        h.runner.failAcknowledge(with: FakeSyncRunner.Injected())
        await h.run(.acknowledgeExcludedUpdates([update]))
        #expect(h.snapshot.lastRejection == .io)
        #expect(h.snapshot.sync.excludedUpdates == [update] && h.runner.acknowledged.isEmpty)
        h.runner.failAcknowledge(with: nil)
        await h.run(.acknowledgeExcludedUpdates([update]))
        #expect(h.snapshot.lastRejection == nil && h.snapshot.sync.excludedUpdates.isEmpty && h.runner.acknowledged == [[update]])
    }

    /// An acknowledgement only counts for what the active account and folder have pending: another
    /// revision, or an update of an account that is gone, records nothing.
    @Test func anAcknowledgementIsScopedToTheActiveAccountAndFolder() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let update = update
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [update]) }
        await h.runToEnd(ends: 1)
        await h.run(.acknowledgeExcludedUpdates([ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "notes.pdf", revision: "v1")]))
        #expect(h.runner.acknowledged.isEmpty && h.snapshot.sync.excludedUpdates == [update], "another revision was acknowledged")
        // The account goes: its pending updates go with it, and a late confirmation records nothing.
        await h.run(.signOut)
        #expect(h.snapshot.sync.excludedUpdates.isEmpty)
        await h.run(.acknowledgeExcludedUpdates([update]))
        #expect(h.runner.acknowledged.isEmpty)
    }

    // MARK: Progress

    /// Core's `SyncProgressThrottle` through the engine clock: a thousand updates in one simulated
    /// second publish at most ten times (B5), the final one among them.
    @Test func progressPublishesAtMostTenTimesASecond() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let clock = h.install.fakes.clock
        let engine = h.engine
        let accepted = LockedValue(0)
        h.runner.script { _, progress in
            let before = engine.snapshot().generation
            for done in 1...1_000 {
                clock.advance(by: 0.001)
                await progress(SyncProgress(completed: done, total: 1_000, installed: done, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0))
            }
            accepted.set(Int(engine.snapshot().generation - before))
            return FakeSyncRunner.progress(added: 1_000)
        }
        await h.runToEnd(ends: 1)
        #expect(accepted.get >= 2, "the throttle let nothing through")
        #expect(accepted.get <= 10, "\(accepted.get) progress publishes in one simulated second")
    }

    @Test func theRelayLetsThroughAtMostTenUpdatesInAnySecond() {
        let clock = FakeClock(now: Date(timeIntervalSinceReferenceDate: 0))
        let relay = ProgressRelay(clock: clock)
        var times: [Double] = []
        for step in 1...20_000 {
            clock.advance(by: 0.001)
            let progress = SyncProgress(completed: step, total: 1_000_000, installed: step, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0)
            if relay.accept(progress) != nil { times.append(Double(step) / 1_000) }
        }
        #expect(times.count >= 2)
        for start in times {
            #expect(times.filter { $0 >= start && $0 < start + 1 }.count <= 10)
        }
        relay.close()
        clock.advance(by: 5)
        #expect(relay.accept(SyncProgress(completed: 30_000, total: 1_000_000, installed: 30_000, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0)) == nil, "a retired run was accepted")
    }

    /// While one `.syncStatus` waits for delivery, later status changes queue none: the reader
    /// takes the snapshot when it is delivered. One in flight, one pending, whatever the run publishes.
    @Test func atMostOneStatusEventWaitsForDelivery() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let clock = h.install.fakes.clock
        let tap = h.tap
        let entered = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        let recorder = h.recorder
        h.engine.setObserver { event, generation in
            recorder.record(event, generation)
            if event == .syncStatus {
                entered.continuation.yield()
                release.wait()
            }
        }
        let queuedWhileHeld = LockedValue(0)
        let engine = h.engine
        let published = LockedValue(0)
        h.runner.script { _, progress in
            for await _ in entered.stream { break }
            let before = engine.snapshot().generation
            let statusBefore = tap.count(.syncStatus)
            for done in 1...5 {
                clock.advance(by: 1)
                await progress(SyncProgress(completed: done, total: 10, installed: done, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0))
            }
            published.set(Int(engine.snapshot().generation - before))
            queuedWhileHeld.set(tap.count(.syncStatus) - statusBefore)
            // Let every delivery through from now on.
            for _ in 0..<64 { release.signal() }
            return FakeSyncRunner.progress(added: 5)
        }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.until { $0.sync.recentRuns.count == 1 }
        #expect(published.get == 5, "every accepted update publishes a snapshot")
        #expect(queuedWhileHeld.get <= 1, "\(queuedWhileHeld.get) status events were queued behind one waiting")
    }
}
