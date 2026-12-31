import Foundation
import os
import Testing
@testable import BeepbarCore
@testable import BeepbarEngine
@testable import BeepbarApp

/// "Risparmio dati" (Data Saver), end to end through the controller against a local Moodle (see
/// `MoodleRecordingProtocol`): what an automatic run sends, what the user sees, and what clears
/// the pause. The pure rules are in `AutomaticSyncPolicyTests` (Core) and at the bottom of this file.
@MainActor struct DataSaverTests {
    private nonisolated static let lastResult = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 1_800_000_000), added: 3, updated: 0, unchanged: 10, preservedLocal: 0, conflicts: 0, failures: 0)

    /// A nonempty selection keeps the original deadline; empty selection and recovery stop activity.
    @Test func schedulerKeepsDeadlineAndTracksRecovery() async throws {
        let schedule = TestSchedule()
        let harness = try await Harness(networks: [.hotspot], schedule: schedule, courses: Harness.twoCourses)
        defer { harness.remove() }
        #expect(schedule.registrations == 1)
        let deadline = schedule.deadline
        schedule.now = 120
        let second = RemoteCourseSummary(id: 2, shortName: "Second", displayName: "Second", isVisible: nil, startDate: nil, endDate: nil)
        await harness.setCourse(second, enabled: true)
        #expect(schedule.registrations == 1)
        #expect(schedule.deadline == deadline)
        await harness.setCourse(harness.controller.courses[0], enabled: false)
        #expect(schedule.registrations == 1)
        await harness.setCourse(second, enabled: false)
        #expect(!schedule.active)
        await harness.setCourse(second, enabled: true)
        #expect(schedule.registrations == 2 && schedule.active)
        await harness.setRecoveryBlocked(true)
        #expect(!schedule.active)
        await harness.setRecoveryBlocked(true)
        #expect(schedule.registrations == 2)
        await harness.setRecoveryBlocked(false)
        #expect(schedule.registrations == 3 && schedule.active)
        await harness.setRecoveryBlocked(false)
        #expect(schedule.registrations == 3)
    }

    /// A queued callback from an invalidated registration must finish without reading the network.
    @Test func invalidatedSchedulerCallbackDoesNotRun() async throws {
        let schedule = TestSchedule()
        let harness = try await Harness(networks: [.hotspot], schedule: schedule)
        defer { harness.remove() }
        await harness.setDataSaver(true)
        await harness.setAutomaticSync(false)
        await harness.setAutomaticSync(true)
        #expect(await schedule.fire(0) == .finished)
        #expect(harness.networkReads == 0)
        #expect(harness.controller.dataSaverPause == nil)
        #expect(await schedule.fire(1) == .deferred)
        #expect(harness.networkReads == 1)
        #expect(harness.controller.dataSaverPause == .hotspot)
    }

    /// Selection changes clear a pause and reject pending path answers without replacing the timer.
    @Test func selectionInvalidatesPathButNotDeadline() async throws {
        let schedule = TestSchedule()
        let harness = try await Harness(networks: [.hotspot, .hotspot], schedule: schedule, courses: Harness.twoCourses)
        defer { harness.remove() }
        await harness.setDataSaver(true)
        #expect(await schedule.fire(0) == .deferred)
        let deadline = schedule.deadline
        let first = harness.controller.courses[0]
        harness.controller.setCourse(RemoteCourseSummary(id: 2, shortName: "Second", displayName: "Second", isVisible: nil, startDate: nil, endDate: nil), enabled: true)
        #expect(harness.controller.dataSaverPause == nil)
        #expect(schedule.registrations == 1 && schedule.deadline == deadline)
        await harness.controller.settleEngineForTesting()
        harness.sequence.onRead(2) { harness.controller.setCourse(first, enabled: false) }
        #expect(await schedule.fire(0) == .finished)
        #expect(harness.controller.dataSaverPause == nil)
        #expect(schedule.registrations == 1 && schedule.deadline == deadline)
    }

    /// An offline automatic run must request a system retry and recover on its next callback.
    @Test func offlineAutomaticRunRequestsRetry() async throws {
        let schedule = TestSchedule()
        let harness = try await Harness(networks: [.unrestricted], schedule: schedule)
        defer { harness.remove() }
        MoodleRecordingProtocol.setOffline(token: harness.token, true)
        #expect(await schedule.fire(0) == .deferred)
        #expect(harness.controller.syncState == .failed(.connectivity))
        MoodleRecordingProtocol.setOffline(token: harness.token, false)
        #expect(await schedule.fire(0) == .finished)
        #expect(harness.downloaded("a.txt"))
    }

    /// A cancelled run that ends with a network error must not schedule a retry or show failure.
    @Test func cancellingAfterNetworkErrorWasDeliveredDoesNotRetry() async throws {
        let schedule = TestSchedule()
        let runner = ScriptedSyncRunner()
        let harness = try await Harness(networks: [.unrestricted], schedule: schedule, runner: runner)
        defer { harness.remove() }
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        runner.script { _, _ in
            signal.yield()
            try? await RunGate().wait()  // Ends only when the run is cancelled.
            throw WeBeepAPIError.network(.offline)
        }
        let fired = Task { @MainActor in await schedule.fire(0) }
        for await _ in started { break }
        await harness.controller.settleEngineForTesting()
        harness.controller.cancelSynchronization()
        #expect(await fired.value == .finished)
        #expect(harness.controller.syncState == .readyUnchecked)
        #expect(!harness.controller.isSyncActive)
    }

    /// A malformed response is not an outage and must retain the normal schedule.
    @Test func automaticServiceFailureDoesNotRequestRetry() async throws {
        let schedule = TestSchedule()
        let harness = try await Harness(networks: [.unrestricted], schedule: schedule)
        defer { harness.remove() }
        MoodleRecordingProtocol.setMalformedCourseLists(token: harness.token, true)
        #expect(await schedule.fire(0) == .finished)
        #expect(harness.controller.syncState == .failed(.incompatibleResponse))
    }

    // MARK: Before a run

    /// Proves that with Data Saver on, an automatic run on a hotspot or a Low Data Mode network
    /// sends nothing, leaves the last result on screen and says why it is waiting, in the menu
    /// too. Guards against the pause being reported as a failure, replacing "sincronizzato X fa",
    /// or sending requests before giving up.
    @Test(arguments: [
        (NetworkPathConditions.hotspot, DataSaverPause.hotspot, "In attesa del Wi-Fi"),
        (.lowDataMode, .lowDataMode, "Modalità dati ridotti attiva")
    ])
    func pausesBeforeSendingAnything(_ network: NetworkPathConditions, _ pause: DataSaverPause, _ menuDetail: String) async throws {
        let harness = try await Harness(networks: [network])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        await harness.show(.synced(Self.lastResult))
        let requestsBefore = harness.requests.count

        let outcome = await harness.controller.runAutomaticSyncForTesting()

        #expect(outcome == .deferred)
        #expect(harness.requests.count == requestsBefore)
        #expect(harness.controller.syncState == .synced(Self.lastResult))
        #expect(harness.controller.dataSaverPause == pause)
        #expect(harness.controller.visibleDataSaverPause == pause)
        #expect(harness.controller.menuBarSnapshot.title == "In pausa per Risparmio dati")
        #expect(harness.controller.menuBarSnapshot.detail == menuDetail)
        #expect(!harness.controller.isSyncActive)
        #expect(!harness.downloaded("a.txt"))
        #expect(harness.networkReads == 1)
    }

    /// Proves that with Data Saver off, the default, an automatic run on a hotspot downloads like
    /// any other, without even reading the network. This is the false "Connessione assente" users
    /// saw on a hotspot. Guards against automatic runs restricting themselves again, and against
    /// the network being read when nothing depends on it (quiet at rest).
    @Test func withDataSaverOffAHotspotDownloadsAsUsual() async throws {
        let harness = try await Harness(networks: [.hotspot])
        defer { harness.remove() }
        MoodleRecordingProtocol.setOnHotspot(token: harness.token, true)

        let outcome = await harness.controller.runAutomaticSyncForTesting()

        #expect(outcome == .finished)
        guard case .synced = harness.controller.syncState else {
            Issue.record("Expected a completed sync, got \(harness.controller.syncState)")
            return
        }
        #expect(harness.downloaded("a.txt"))
        #expect(harness.downloads.allSatisfy { $0.allowsExpensiveNetworkAccess && $0.allowsConstrainedNetworkAccess })
        #expect(harness.controller.dataSaverPause == nil)
        #expect(harness.networkReads == 0)
    }

    /// Proves that with Data Saver on and an ordinary network, an automatic run downloads, and
    /// asks macOS to keep its downloads off a hotspot in case the Mac moves to one midway.
    /// Guards against the switch blocking every run, or the run forgetting its limits.
    @Test func withDataSaverOnAnOrdinaryNetworkDownloadsWithLimits() async throws {
        let harness = try await Harness(networks: [.unrestricted])
        defer { harness.remove() }
        await harness.setDataSaver(true)

        let outcome = await harness.controller.runAutomaticSyncForTesting()

        #expect(outcome == .finished)
        #expect(harness.downloaded("a.txt"))
        #expect(!harness.downloads.isEmpty)
        #expect(harness.downloads.allSatisfy { !$0.allowsExpensiveNetworkAccess && !$0.allowsConstrainedNetworkAccess })
        #expect(harness.controller.dataSaverPause == nil)
    }

    /// Proves that Low Power Mode and another operation still defer first, without reading the
    /// network or showing a pause. Guards against Data Saver taking over a deferral that has
    /// another cause, which would tell a user on Wi-Fi that BeepBar waits for Wi-Fi.
    @Test func lowPowerModeAndABusyAppDeferWithoutAPause() async throws {
        let harness = try await Harness(networks: [.hotspot], lowPowerMode: true)
        defer { harness.remove() }
        await harness.setDataSaver(true)
        #expect(await harness.controller.runAutomaticSyncForTesting() == .deferred)
        #expect(harness.controller.dataSaverPause == nil)
        #expect(harness.networkReads == 0)

        let runner = ScriptedSyncRunner()
        let busy = try await Harness(networks: [.hotspot], runner: runner)
        defer { busy.remove() }
        await busy.setDataSaver(true)
        let held = await busy.controller.startRunForTesting(runner)
        #expect(held != nil)
        #expect(await busy.controller.runAutomaticSyncForTesting() == .deferred)
        #expect(busy.controller.dataSaverPause == nil)
        #expect(busy.networkReads == 0)
        await busy.controller.cancelRunForTesting()
    }

    /// Proves that a signed-out app is never shown as paused: the real problem, signing in, stays
    /// in front. Guards against Data Saver hiding a state the user has to act on.
    @Test func aSignedOutAppIsNeverPaused() async throws {
        let harness = try await Harness(networks: [.hotspot])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        await harness.controller.signOut()
        await harness.controller.settleEngineForTesting()
        #expect(harness.controller.accountState == .notConnected)

        #expect(await harness.controller.runAutomaticSyncForTesting() == .finished)
        #expect(harness.controller.dataSaverPause == nil)
        #expect(harness.networkReads == 0)
    }

    /// Proves that an automatic run skipped because nothing can be synced clears an earlier pause,
    /// since finishing leaves no retry behind. Signing out here bypasses the rebuild on purpose: it
    /// stands in for a blocked local recovery, the one real way to stop being able to sync without
    /// one. Guards against "In attesa del Wi-Fi" coming back over the last result, even on Wi-Fi,
    /// for a whole interval once the recovery is resolved.
    @Test func aRunThatCannotSyncClearsThePause() async throws {
        let harness = try await Harness(networks: [.hotspot])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        #expect(await harness.controller.runAutomaticSyncForTesting() == .deferred)
        #expect(harness.controller.dataSaverPause == .hotspot)
        harness.controller.setDisconnectedForTesting()
        await harness.controller.settleEngineForTesting()

        #expect(await harness.controller.runAutomaticSyncForTesting() == .finished)
        #expect(harness.controller.dataSaverPause == nil)
        #expect(harness.networkReads == 1)
    }

    // MARK: Midway

    /// Proves that when the Mac moves to a hotspot during a Data Saver run, macOS's refusal ends
    /// the run as a pause: the last result comes back, nothing is reported as failed, and the
    /// scheduler retries soon. Guards against the false "Connessione assente" this used to show.
    @Test func aHotspotMidwayPausesInsteadOfReportingNoConnection() async throws {
        let harness = try await Harness(networks: [.unrestricted, .hotspot])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        await harness.show(.synced(Self.lastResult))
        MoodleRecordingProtocol.setOnHotspot(token: harness.token, true)

        let outcome = await harness.controller.runAutomaticSyncForTesting()

        // The run really reached the downloads, and macOS refused them.
        #expect(!harness.downloads.isEmpty)
        #expect(!harness.downloaded("a.txt"))
        #expect(outcome == .deferred)
        #expect(harness.controller.syncState == .synced(Self.lastResult))
        #expect(harness.controller.dataSaverPause == .hotspot)
        #expect(harness.controller.menuBarSnapshot.title == "In pausa per Risparmio dati")
        #expect(!harness.controller.isSyncActive)
        #expect(harness.networkReads == 2)
    }

    /// Proves that a refusal is still reported as "Connessione assente" when the network read
    /// afterwards is an ordinary one or none at all: that is a real outage. Guards against every
    /// connection failure of a Data Saver run being hidden behind the pause.
    @Test(arguments: [NetworkPathConditions.unrestricted, .offline])
    func aRealOutageMidwayStillSaysNoConnection(_ networkAfterwards: NetworkPathConditions) async throws {
        let schedule = TestSchedule()
        let harness = try await Harness(networks: [.unrestricted, networkAfterwards], schedule: schedule)
        defer { harness.remove() }
        await harness.setDataSaver(true)
        MoodleRecordingProtocol.setOnHotspot(token: harness.token, true)

        #expect(await schedule.fire(0) == .deferred)

        #expect(!harness.downloads.isEmpty)
        #expect(harness.controller.syncState == .failed(.connectivity))
        #expect(harness.controller.dataSaverPause == nil)
        #expect(!harness.controller.isSyncActive)
    }

    /// Proves that turning Data Saver off while its run is refused midway brings the last result
    /// back without showing a pause the user just switched off, and defers so the retry comes
    /// soon, without limits. Guards against the refusal, caused by the run's own limits, being
    /// reported as an outage, and against a pause that outlives its switch.
    @Test func switchingDataSaverOffMidwayShowsNeitherPauseNorFailure() async throws {
        let harness = try await Harness(networks: [.unrestricted, .hotspot])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        await harness.show(.synced(Self.lastResult))
        MoodleRecordingProtocol.setOnHotspot(token: harness.token, true)
        harness.onReadOfARunningSync(2) { $0.setDataSaver(enabled: false) }

        let outcome = await harness.controller.runAutomaticSyncForTesting()

        #expect(!harness.controller.dataSaverEnabled)
        #expect(outcome == .deferred)
        #expect(harness.controller.syncState == .synced(Self.lastResult))
        #expect(harness.controller.dataSaverPause == nil)
        #expect(!harness.controller.isSyncActive)
    }

    /// Cancellation while checking a refusal restores the prior result, with no pause or failure. Guards against the
    /// cancellation being lost and the run reported as paused, or as "Connessione assente".
    @Test func cancellingWhileTheRefusalIsCheckedCancels() async throws {
        let harness = try await Harness(networks: [.unrestricted, .hotspot])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        await harness.show(.synced(Self.lastResult))
        MoodleRecordingProtocol.setOnHotspot(token: harness.token, true)
        harness.onReadOfARunningSync(2) { $0.cancelSynchronization() }

        await harness.controller.runAutomaticSyncForTesting()

        #expect(harness.networkReads == 2)
        #expect(harness.controller.syncState == .synced(Self.lastResult))
        #expect(harness.controller.dataSaverPause == nil)
        #expect(!harness.controller.isSyncActive)
    }

    /// A manual run with no enabled course retains the previous result instead of saying Ready.
    @Test(arguments: [(AppSyncState.synced(lastResult), AppSyncState.synced(lastResult)), (.partial(lastResult), .partial(lastResult)), (.conflicts(2, lastResult), .conflicts(2, lastResult)), (.failed(.connectivity), .readyUnchecked)])
    func manualRunWithoutCoursesRestoresPreviousState(_ previous: AppSyncState, _ expected: AppSyncState) async throws {
        let harness = try await Harness(networks: [.unrestricted])
        defer { harness.remove() }
        await harness.setCourse(harness.controller.courses[0], enabled: false)
        await harness.show(previous)
        harness.controller.synchronizeNow()
        await harness.controller.settleRunsForTesting()
        #expect(harness.controller.syncState == expected)
    }

    /// Cancelling a manual run restores its exact previous result, or Ready for an old error.
    @Test(arguments: [(AppSyncState.synced(lastResult), AppSyncState.synced(lastResult)), (.partial(lastResult), .partial(lastResult)), (.conflicts(2, lastResult), .conflicts(2, lastResult)), (.failed(.connectivity), .readyUnchecked)])
    func cancellingManualRunRestoresPreviousState(_ previous: AppSyncState, _ expected: AppSyncState) async throws {
        let runner = ScriptedSyncRunner()
        let harness = try await Harness(networks: [.unrestricted], runner: runner)
        defer { harness.remove() }
        await harness.show(previous)
        // The scripted runner does not read the database: the pending choices are given to it too.
        if case .conflicts(let count, _) = previous { runner.setPending(.success(PendingChoiceCounts(conflicts: count, remoteChanges: 0))) }
        harness.controller.synchronizeNow()
        await harness.controller.settleEngineForTesting()
        #expect(await runner.nextRun() != nil)
        harness.controller.cancelSynchronization()
        await harness.controller.settleRunsForTesting()
        await harness.settleChoicesReload()
        #expect(harness.controller.syncState == expected)
        #expect(!harness.controller.isSyncActive)
    }

    /// A folder lease defers an automatic run without erasing its previous result.
    @Test func busyFolderDeferralRestoresPreviousState() async throws {
        let harness = try await Harness(networks: [.unrestricted])
        defer { harness.remove() }
        await harness.show(.synced(Self.lastResult))
        let lease = try await harness.controller.acquireOperationGateForTesting(.renaming(1))
        let outcome = await harness.controller.runAutomaticSyncForTesting()
        await lease.release()
        #expect(outcome == .deferred)
        #expect(harness.controller.syncState == .synced(Self.lastResult))
    }

    /// Proves that a run whose account is retired while it reads the network leaves the signed-out
    /// state alone: no pause, no old result. Guards against a stale run painting over it.
    @Test func aRunReplacedWhileTheRefusalIsCheckedLeavesTheNewOneAlone() async throws {
        let harness = try await Harness(networks: [.unrestricted, .hotspot])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        await harness.show(.synced(Self.lastResult))
        MoodleRecordingProtocol.setOnHotspot(token: harness.token, true)
        harness.sequence.onRead(2) { harness.controller.setDisconnectedForTesting() }

        await harness.controller.runAutomaticSyncForTesting()
        await harness.controller.settleRunsForTesting()

        #expect(harness.networkReads == 2)
        #expect(harness.controller.dataSaverPause == nil)
        #expect(harness.controller.syncState == .loginRequired)
        #expect(!harness.controller.isSyncActive)
    }

    /// Proves that a run paused midway still shows what waits in Conflicts, as a finished run
    /// would: files handled before the refusal may have opened conflicts. Guards against the
    /// Conflicts notice staying hidden until some later run or losing the last sync in Activity.
    @Test func aPauseMidwayStillShowsConflicts() async throws {
        let harness = try await Harness(networks: [.unrestricted, .hotspot])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        await harness.show(.synced(Self.lastResult))
        MoodleRecordingProtocol.setOnHotspot(token: harness.token, true)
        // Stands in for a conflict recorded before the refusal, which the controller has not read.
        try await harness.database.insertConflict(ConflictRecord(id: UUID(), rootID: harness.rootID, remoteID: "pending",
            relativePath: try RelativePath("Course/pending.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/pending.pdf"),
            baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open))
        #expect(harness.controller.conflicts.isEmpty)

        let outcome = await harness.controller.runAutomaticSyncForTesting()
        // The engine reads the pending choices after the run has ended.
        await harness.settleChoicesReload()

        #expect(outcome == .deferred)
        #expect(harness.controller.conflicts.count == 1)
        #expect(harness.controller.syncState == .conflicts(1, Self.lastResult))
        #expect(harness.controller.lastSyncSummary == Self.lastResult)
    }

    /// Proves that a run paused midway does not bring back an error from before it: it got as far
    /// as downloading, so that error is gone, and the pause shows instead. Guards against an old
    /// "Servizio non disponibile" hiding the pause and reporting a problem that no longer exists.
    @Test func aPauseMidwayDoesNotBringBackAnOldError() async throws {
        let harness = try await Harness(networks: [.unrestricted, .hotspot])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        await harness.show(.failed(.serviceUnavailable))
        MoodleRecordingProtocol.setOnHotspot(token: harness.token, true)

        let outcome = await harness.controller.runAutomaticSyncForTesting()

        #expect(!harness.downloads.isEmpty)
        #expect(outcome == .deferred)
        #expect(harness.controller.syncState == .readyUnchecked)
        #expect(harness.controller.visibleDataSaverPause == .hotspot)
    }

    /// Proves what a pause midway puts back: everything still true stays, an error gives way to
    /// "Pronto". Guards against a stale error coming back, or a result being lost.
    @Test(arguments: [
        (AppSyncState.synced(lastResult), AppSyncState.synced(lastResult)),
        (.readyUnchecked, .readyUnchecked),
        (.conflicts(2, lastResult), .conflicts(2, lastResult)),
        (.partial(lastResult), .partial(lastResult)),
        (.failed(.connectivity), .readyUnchecked),
        (.failed(.serviceUnavailable), .readyUnchecked),
        (.failed(.partialSync), .readyUnchecked)
    ])
    func aPauseMidwayPutsBackWhatIsStillTrue(_ before: AppSyncState, _ expected: AppSyncState) {
        #expect(EngineSyncState.afterRun(restoring: before) == expected)
    }

    /// Proves that turning automatic sync off while a run reads the network stops that run: no
    /// pause on a hotspot, no sync on Wi-Fi, even if it is turned back on at once (the schedule
    /// that started the run is gone either way). Guards against a pause nothing would clear (the
    /// Data Saver switch is disabled while automatic sync is off, and the new schedule runs a
    /// whole interval later), and a sync after the user said no.
    @Test(arguments: [(NetworkPathConditions.hotspot, false), (.unrestricted, false), (.hotspot, true), (.unrestricted, true)])
    func turningAutomaticSyncOffWhileTheNetworkIsReadStopsTheRun(_ network: NetworkPathConditions, _ backOnAtOnce: Bool) async throws {
        let harness = try await Harness(networks: [network])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        await harness.show(.synced(Self.lastResult))
        harness.sequence.onRead(1) {
            harness.controller.setAutomaticSync(enabled: false)
            if backOnAtOnce { harness.controller.setAutomaticSync(enabled: true) }
        }
        let requestsBefore = harness.requests.count

        let outcome = await harness.controller.runAutomaticSyncForTesting()

        #expect(outcome == .finished)
        #expect(harness.networkReads == 1)
        #expect(harness.controller.dataSaverPause == nil)
        #expect(harness.requests.count == requestsBefore)
        #expect(!harness.downloaded("a.txt"))
        #expect(harness.controller.syncState == .synced(Self.lastResult))
    }

    /// #1064. Enqueue before the automatic tick publishes a transfer. Even a skipped
    /// tick has to wake the queue, since there is no run-end notification in that case.
    @Test func courseRequestDuringAutomaticDecisionSurvivesSkippedTick() async throws {
        let runner = ScriptedSyncRunner()
        runner.setAutomaticResult(.success(ScriptedSyncRunner.progress()))
        let harness = try await Harness(networks: [.hotspot], courses: Harness.twoCourses, runner: runner)
        defer { harness.remove() }
        await harness.setDataSaver(true)
        let controller = harness.controller
        harness.sequence.onRead(1) {
            controller.requestCourseSync(controller.courses)
            #expect(controller.pendingCourseIDs == [2])
            #expect(controller.enabledCourseIDs == [1])
        }
        await controller.runAutomaticSyncForTesting()
        await controller.settleRunsForTesting()
        #expect(controller.pendingCourseIDs.isEmpty)
        #expect(controller.enabledCourseIDs == [1, 2])
        #expect(runner.requests.map { $0.targets.map(\.courseID).sorted() } == [[1, 2]])
    }

    @Test func cancelledNetworkReadDoesNotStartAutomaticSync() async throws {
        let harness = try await Harness(networks: [nil])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        await harness.show(.synced(Self.lastResult))
        let requestsBefore = harness.requests.count
        let task = Task { await harness.controller.runAutomaticSyncForTesting() }
        harness.sequence.onRead(1) { task.cancel() }
        #expect(await task.value == .finished)
        #expect(harness.requests.count == requestsBefore)
        #expect(!harness.controller.isSyncActive)
        #expect(harness.controller.dataSaverPause == nil)
        #expect(harness.controller.syncState == .synced(Self.lastResult))
    }

    // MARK: What clears the pause

    /// Proves that "Sincronizza ora" on a hotspot clears the pause and downloads at once, Data
    /// Saver or not: the user asked for it. Guards against the pause outliving a manual sync, or
    /// manual syncs inheriting the automatic limits.
    @Test func syncNowOnAHotspotClearsThePauseAndDownloads() async throws {
        let harness = try await Harness(networks: [.hotspot])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        MoodleRecordingProtocol.setOnHotspot(token: harness.token, true)
        await harness.controller.runAutomaticSyncForTesting()
        #expect(harness.controller.dataSaverPause == .hotspot)

        harness.controller.synchronizeNow()
        #expect(harness.controller.dataSaverPause == nil)
        await harness.controller.settleRunsForTesting()

        #expect(harness.downloaded("a.txt"))
        guard case .synced = harness.controller.syncState else {
            Issue.record("Expected a completed sync, got \(harness.controller.syncState)")
            return
        }
    }

    /// "Sincronizza ora" never asks, on any network, and lifts the restriction for that run alone:
    /// the next automatic run on the same hotspot pauses again and downloads nothing.
    @Test func syncNowDownloadsOnAHotspotForThatRunOnly() async throws {
        let harness = try await Harness(networks: [.hotspot, .hotspot])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        MoodleRecordingProtocol.setOnHotspot(token: harness.token, true)

        harness.controller.synchronizeNow()
        await harness.controller.settleRunsForTesting()
        #expect(harness.downloaded("a.txt"))
        #expect(harness.downloads.allSatisfy { $0.allowsExpensiveNetworkAccess })

        MoodleRecordingProtocol.setFiles(token: harness.token, files: [1: ["a.txt", "b.txt"]])
        let requestsBefore = harness.requests.count
        #expect(await harness.controller.runAutomaticSyncForTesting() == .deferred)
        #expect(harness.requests.count == requestsBefore)
        #expect(harness.controller.dataSaverPause == .hotspot)
        #expect(!harness.downloaded("b.txt"))
    }

    /// The network turns into a hotspot between two files of one run: the file already installed
    /// stays, the refused one is not there, and the app shows the pause.
    @Test func aPauseMidwayKeepsWhatWasInstalled() async throws {
        let runner = ScriptedSyncRunner()
        let harness = try await Harness(networks: [.unrestricted, .hotspot], runner: runner)
        defer { harness.remove() }
        let database = harness.database
        let token = harness.token
        runner.script { request, _ in
            // Two passes of the real runner stand for the two halves of one transfer.
            let real = EngineRootServices(database: database).runner(apiClient: MoodleRecordingProtocol.makeClient(), downloader: MoodleRecordingProtocol.makeDownloader())
            _ = try await real.synchronize(request, links: { _ in }, progress: { _ in })
            MoodleRecordingProtocol.setFiles(token: token, files: [1: ["a.txt", "b.txt"]])
            MoodleRecordingProtocol.setOnHotspot(token: token, true)
            return try await real.synchronize(request, links: { _ in }, progress: { _ in })
        }
        await harness.setDataSaver(true)
        await harness.show(.synced(Self.lastResult))

        let outcome = await harness.controller.runAutomaticSyncForTesting()

        #expect(outcome == .deferred)
        #expect(harness.downloaded("a.txt"))
        #expect(!harness.downloaded("b.txt"))
        #expect(harness.controller.dataSaverPause == .hotspot)
        #expect(!harness.controller.isSyncActive)
    }

    /// Proves that the pause ends when the next automatic run finds an ordinary network, and that
    /// run downloads. Guards against a pause that sticks after the Mac is back on Wi-Fi.
    @Test func theNextRunOnWiFiClearsThePause() async throws {
        let harness = try await Harness(networks: [.hotspot, .unrestricted])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        #expect(await harness.controller.runAutomaticSyncForTesting() == .deferred)
        #expect(harness.controller.dataSaverPause == .hotspot)

        #expect(await harness.controller.runAutomaticSyncForTesting() == .finished)
        #expect(harness.controller.dataSaverPause == nil)
        #expect(harness.downloaded("a.txt"))
    }

    /// Proves that turning Data Saver or automatic sync off, changing Frequenza or signing out
    /// clears the pause at once, and that with Data Saver off the next run on the hotspot
    /// downloads. Guards against the window still saying "In pausa per Risparmio dati" for
    /// something no longer on, or after the schedule that would retry was replaced.
    @Test func turningThingsOffClearsThePause() async throws {
        let harness = try await Harness(networks: [.hotspot])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        MoodleRecordingProtocol.setOnHotspot(token: harness.token, true)

        await harness.controller.runAutomaticSyncForTesting()
        #expect(harness.controller.dataSaverPause == .hotspot)
        await harness.setDataSaver(false)
        #expect(harness.controller.dataSaverPause == nil)
        #expect(await harness.controller.runAutomaticSyncForTesting() == .finished)
        #expect(harness.downloaded("a.txt"))

        await harness.setDataSaver(true)
        await harness.controller.runAutomaticSyncForTesting()
        #expect(harness.controller.dataSaverPause == .hotspot)
        await harness.setAutomaticSync(false)
        #expect(harness.controller.dataSaverPause == nil)

        await harness.setAutomaticSync(true)
        await harness.controller.runAutomaticSyncForTesting()
        #expect(harness.controller.dataSaverPause == .hotspot)
        harness.controller.setAutomaticSyncInterval(3_600)
        await harness.controller.settleEngineForTesting()
        #expect(harness.controller.automaticSyncInterval == 3_600)
        #expect(harness.controller.dataSaverPause == nil)

        await harness.controller.runAutomaticSyncForTesting()
        #expect(harness.controller.dataSaverPause == .hotspot)
        await harness.controller.signOut()
        await harness.controller.settleEngineForTesting()
        #expect(harness.controller.dataSaverPause == nil)
    }

    /// Proves that the pause does not come back after the sign-in expires and is renewed: both
    /// rebuild the schedule, which drops the retry the pause promised, so the next run is a whole
    /// interval away. Guards against "In attesa del Wi-Fi" staying on screen for hours after
    /// signing in again, possibly back on Wi-Fi.
    @Test func anExpiredSignInDoesNotBringThePauseBack() async throws {
        let harness = try await Harness(networks: [.hotspot])
        defer { harness.remove() }
        await harness.setDataSaver(true)
        await harness.controller.runAutomaticSyncForTesting()
        #expect(harness.controller.dataSaverPause == .hotspot)

        // Moodle stops accepting the token: the next course refresh finds the sign-in expired.
        MoodleRecordingProtocol.revoke(token: harness.token)
        harness.controller.loadCourses()
        await harness.controller.waitForCourseLoadForTesting()
        await harness.controller.settleEngineForTesting()
        #expect(harness.controller.accountState == .expired)
        #expect(harness.controller.dataSaverPause == nil)
        // Credential expiry disables the scheduler: no stale next-attempt time may survive
        // in the menu panel, even if its presentation asks for the retry line (#347).
        harness.controller.menuPanelStateOverride = .incomplete
        #expect(!harness.controller.menuPanelInputs().presentation.subtitle.contains("riprovo alle"))
        harness.controller.menuPanelStateOverride = nil

        let renewed = MoodleRecordingProtocol.register(courses: [(1, "Course")], files: [1: ["a.txt"]])
        await harness.controller.completeLoginForTesting(moodleLoginCallback(token: renewed))
        #expect(harness.controller.accountState == .connected)
        #expect(harness.controller.syncState == .readyUnchecked)
        #expect(harness.controller.visibleDataSaverPause == nil)
        #expect(harness.controller.menuBarSnapshot.title != "In pausa per Risparmio dati")
    }

    // MARK: The menu bar icon

    /// Proves that the pause changes the pushed menu bar icon: a calm `.idle` state goes `.dimmed`
    /// while a Data Saver pause is visible and back to `.idle` when the pause ends, and the menu's
    /// text, not the icon, tells the pause from being offline (both are `.dimmed`, #271). Guards
    /// against a pause the status item never shows.
    @Test func theIconShowsThePause() async throws {
        let harness = try await Harness(networks: [.hotspot])
        defer { harness.remove() }
        let pushed = IconLog()
        harness.controller.onMenuBarIconChange = { pushed.states.append($0) }
        await harness.setDataSaver(true)
        await harness.show(.synced(Self.lastResult))
        // `.idle` is the status item's starting icon, so nothing is pushed for it.
        #expect(harness.controller.menuBarSnapshot.iconState == .idle)
        #expect(harness.controller.menuBarSnapshot.title != "In pausa per Risparmio dati")

        await harness.controller.runAutomaticSyncForTesting()
        #expect(harness.controller.visibleDataSaverPause == .hotspot)
        #expect(pushed.states.last == .dimmed)
        #expect(harness.controller.menuBarSnapshot.title == "In pausa per Risparmio dati")

        await harness.setDataSaver(false)
        #expect(harness.controller.visibleDataSaverPause == nil)
        #expect(pushed.states == [.dimmed, .idle], "idle, then dimmed for the pause, then idle again")
    }

    /// Proves the icon for each case: the pause the user sees wins over the state underneath, and
    /// without one the state decides as before. (Offline and a Data Saver pause now share the
    /// `.dimmed` level; the old distinct "wifi.slash" and "pause.circle" symbols collapsed.)
    @Test(arguments: [
        (AppSyncState.failed(.connectivity), DataSaverPause?.some(.hotspot), MenuBarIconState.dimmed),
        (.synced(lastResult), .lowDataMode, .dimmed),
        (.failed(.connectivity), nil, .dimmed),
        (.synced(lastResult), nil, .idle)
    ])
    func iconForEachCase(_ state: AppSyncState, _ pause: DataSaverPause?, _ expected: MenuBarIconState) {
        #expect(MenuBarIconState.from(state, pause: pause, progress: nil, pendingChoices: false, recordingsSignInExpired: false) == expected)
    }

    // MARK: The setting

    /// Proves that Data Saver is off on a first launch and that turning it on survives a relaunch.
    /// Guards against a default that would silently hold back every existing user's downloads on
    /// a hotspot, and against a switch that forgets itself.
    @Test func theSettingIsOffByDefaultAndPersists() async {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let first = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory, defaults: UserDefaults(suiteName: suite)!)
        #expect(!first.dataSaverEnabled)

        first.setDataSaver(enabled: true)
        await first.settleEngineForTesting()  // The engine writes it; a quit waits for that.
        let relaunched = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory, defaults: UserDefaults(suiteName: suite)!)
        #expect(relaunched.dataSaverEnabled)

        relaunched.setDataSaver(enabled: false)
        await relaunched.settleEngineForTesting()
        let again = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory, defaults: UserDefaults(suiteName: suite)!)
        #expect(!again.dataSaverEnabled)
    }

    // MARK: When the pause shows

    /// Proves where the pause is shown: only over a calm state ("Pronto", the last result, or the
    /// connection failure it explains), never during a run or over something the user must act
    /// on. Guards against "In pausa" hiding conflicts, a sign-in or a blocked recovery.
    @Test(arguments: [
        (DataSaverPause?.some(.hotspot), AppSyncState.readyUnchecked, false, DataSaverPause?.some(.hotspot)),
        (.hotspot, .synced(lastResult), false, .hotspot),
        (.lowDataMode, .failed(.connectivity), false, .lowDataMode),
        (.hotspot, .synced(lastResult), true, nil),
        (.hotspot, .checking, true, nil),
        (.hotspot, .conflicts(2, lastResult), false, nil),
        (.hotspot, .partial(lastResult), false, nil),
        (.hotspot, .loginRequired, false, nil),
        (.hotspot, .needsFolder, false, nil),
        (.hotspot, .recoveryBlocked, false, nil),
        (.hotspot, .failed(.authenticationExpired), false, nil),
        (.hotspot, .failed(.serviceUnavailable), false, nil),
        (nil, .synced(lastResult), false, nil)
    ])
    func showsThePauseOnlyOverACalmState(_ pause: DataSaverPause?, _ state: AppSyncState, _ active: Bool, _ expected: DataSaverPause?) {
        #expect(WeBeepAuthenticationController.visibleDataSaverPause(pause, syncState: state, syncActive: active) == expected)
    }
}

/// The icons the controller pushed to the status item, in order.
@MainActor private final class IconLog {
    var states: [MenuBarIconState] = []
}

/// Answers the controller's network reads in order, repeating the last answer, and counts them.
/// `onRead` runs an action on the main actor just before a given read answers, to change
/// something while a run is waiting on it.
private final class NetworkSequence: Sendable {
    private struct State {
        var networks: [NetworkPathConditions?]
        var reads = 0
        var actions: [Int: @MainActor @Sendable () async -> Void] = [:]
    }

    private let state: OSAllocatedUnfairLock<State>

    init(_ networks: [NetworkPathConditions?]) {
        state = OSAllocatedUnfairLock(initialState: State(networks: networks))
    }

    var reads: Int { state.withLock { $0.reads } }

    func onRead(_ number: Int, _ action: @escaping @MainActor @Sendable () async -> Void) {
        state.withLock { $0.actions[number] = action }
    }

    func next() async -> NetworkPathConditions? {
        let (network, action) = state.withLock { state -> (NetworkPathConditions?, (@MainActor @Sendable () async -> Void)?) in
            state.reads += 1
            let network = state.networks.count > 1 ? state.networks.removeFirst() : state.networks.first ?? nil
            return (network, state.actions[state.reads])
        }
        if let action { await action() }
        return network
    }
}

/// Uses the signed-in harness below, which runs real syncs against a local Moodle.
@MainActor struct UnreadableMoveRecoveryTests {
    /// An interrupted Moodle move whose destination became a symbolic link blocks the folder until
    /// the user fixes it. Both a manual and an automatic run say which path, rather than the
    /// generic "Sincronizzazione incompleta" that gave the user nothing to act on (release review
    /// I-A4). Fails if the app stops catching `RemoteMoveRecoveryError` or drops the path.
    @Test(arguments: [false, true])
    func aBlockedMoveNamesThePathToFix(automatic: Bool) async throws {
        let harness = try await Harness(networks: [.unrestricted, .unrestricted])
        defer { harness.remove() }
        await harness.controller.runAutomaticSyncForTesting()
        #expect(harness.downloaded("a.txt"))
        let destination = try RelativePath("Course/Moved/a.txt")
        try await harness.database.beginRemoteMoves(rootID: harness.rootID, [
            PendingRemoteMove(batchID: UUID(), remoteID: "interrupted", from: try RelativePath("Course/Lezioni/a.txt"), to: destination, sha256: String(repeating: "0", count: 64), placement: nil),
        ])
        try FileManager.default.createSymbolicLink(at: harness.root.appending(path: "Course/Moved"), withDestinationURL: harness.root)

        if automatic {
            await harness.controller.runAutomaticSyncForTesting()
        } else {
            harness.controller.synchronizeNow()
            await harness.controller.settleRunsForTesting()
        }

        #expect(harness.controller.syncState == .failed(.local(WeBeepAuthenticationController.unreadableMoveMessage(destination))))
        #expect(WeBeepAuthenticationController.unreadableMoveMessage(destination).italian.contains("«Course/Moved/a.txt»"))
        #expect(WeBeepAuthenticationController.unreadableMoveMessage(destination).english.contains("“Course/Moved/a.txt”"))
    }
}

/// States a test cannot reach quickly through commands: the exact previous result a run must put
/// back, and a blocked recovery without a real interrupted move.
private extension BeepbarEngine {
    func showPhaseForDataSaverTest(_ phase: EngineSyncState) {
        state.sync.phase = phase
        // Published, as a run's own end is: the app must not compare the next phase with an older one.
        publish([.syncStatus], rejection: nil)
    }

    func settleChoicesReloadForDataSaverTest() async { await choiceRuntime.reload?.value }

    func blockRecoveryForDataSaverTest(_ blocked: Bool) {
        state.courses.recoveryBlocked = blocked
        publish([.status], rejection: nil)
    }
}

/// A controller signed in to a local Moodle where course 1 is selected and lists `a.txt`, with a
/// folder of its own, a scripted network, and automatic sync on, as users have it.
@MainActor private struct Harness {
    let controller: WeBeepAuthenticationController
    let token: String
    let root: URL
    let database: SyncDatabase
    let rootID: UUID
    let sequence: NetworkSequence

    static let twoCourses: [(id: Int64, name: String)] = [(1, "Course"), (2, "Second")]

    /// `runner` nil: the engine's real runner, against the local Moodle. A test that must hold a run
    /// passes a scripted one.
    init(networks: [NetworkPathConditions?], lowPowerMode: Bool = false, schedule: TestSchedule? = nil,
         courses: [(id: Int64, name: String)] = [(1, "Course")], runner: ScriptedSyncRunner? = nil) async throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
        self.database = database
        self.rootID = rootID
        let token = MoodleRecordingProtocol.register(courses: courses, files: [1: ["a.txt"]])
        self.token = token
        let sequence = NetworkSequence(networks)
        self.sequence = sequence
        let environment = AutomaticSyncEnvironment(isLowPowerModeEnabled: { lowPowerMode }, currentNetwork: { await sequence.next() })
        // The stored token, which a renewed sign-in replaces, as it replaces the real one.
        let stored = OSAllocatedUnfairLock(initialState: token)
        let vault = CredentialVault(read: { _ in stored.withLock { $0 } }, write: { renewed in stored.withLock { $0 = renewed } })
        // The engine reads the network and Low Power Mode from its platform, as the app's does.
        let network = MacNetworkStatus(source: NetworkPathSource(monitor: { _ in {} }, current: { await sequence.next() }))
        let power = ScriptedPower()
        power.isLowPower = lowPowerMode
        controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, apiClient: MoodleRecordingProtocol.makeClient(), downloader: MoodleRecordingProtocol.makeDownloader(), credentialVault: vault, deleteCredential: {}, automaticSyncEnvironment: environment, network: network, syncRunner: runner, power: power)
        await controller.completeLoginForTesting(moodleLoginCallback(token: token))
        // Signed in through the local Moodle, with course 1 selected: every run below can sync.
        #expect(controller.courseLoadError == nil)
        #expect(controller.enabledCourseIDs == [1])
        // A test controller registers no real background activity, so this is safe here.
        if let schedule { controller.setBackgroundSchedulerForTesting { interval, callback in schedule.register(interval, callback) } }
        controller.setAutomaticSync(enabled: true)
        #expect(controller.automaticSyncEnabled)
        await controller.settleEngineForTesting()
    }

    /// Puts a result on screen as the engine's own, which is what a later run puts back.
    func show(_ state: AppSyncState) async {
        // A state that counts conflicts has them recorded: the engine reads them again after a run without a result.
        if case .conflicts(let count, _) = state {
            for index in 0..<count {
                do {
                    try await database.insertConflict(ConflictRecord(id: UUID(), rootID: rootID, remoteID: "seeded-\(index)",
                        relativePath: try RelativePath("Course/seeded-\(index).pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/seeded-\(index).pdf"),
                        baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open))
                } catch { Issue.record(error) }
            }
        }
        await controller.settleEngineForTesting()
        await controller.engineHostForTesting.engine.showPhaseForDataSaverTest(state)
        await controller.settleEngineForTesting()
        controller.setSyncStateForTesting(state)
    }

    func settleChoicesReload() async {
        await controller.engineHostForTesting.engine.settleChoicesReloadForDataSaverTest()
        await controller.settleEngineForTesting()
    }

    func setRecoveryBlocked(_ blocked: Bool) async {
        await controller.engineHostForTesting.engine.blockRecoveryForDataSaverTest(blocked)
        await controller.settleEngineForTesting()
    }

    /// The user acts on a run that is on screen while it waits for network read `number`, and the engine
    /// has the command before the read answers. Without both, under load: the app has not heard of the
    /// run yet and «Annulla» sends nothing, or the run resumes before the command is applied. Not for
    /// read 1 of a tick: its decision holds the barrier back.
    func onReadOfARunningSync(_ number: Int, _ action: @escaping @MainActor @Sendable (WeBeepAuthenticationController) -> Void) {
        let controller = controller
        sequence.onRead(number) {
            controller.engineHostForTesting.applyCurrent()
            #expect(controller.activeOperationID != nil, "no run on screen to act on")
            action(controller)
            await controller.engineHostForTesting.settle()
        }
    }

    func setDataSaver(_ enabled: Bool) async {
        controller.setDataSaver(enabled: enabled)
        await controller.settleEngineForTesting()
    }

    func setAutomaticSync(_ enabled: Bool) async {
        controller.setAutomaticSync(enabled: enabled)
        await controller.settleEngineForTesting()
    }

    func setCourse(_ course: RemoteCourseSummary, enabled: Bool) async {
        controller.setCourse(course, enabled: enabled)
        await controller.settleEngineForTesting()
    }

    var requests: [MoodleRecordingProtocol.RecordedRequest] { MoodleRecordingProtocol.requests(token: token) }
    var downloads: [MoodleRecordingProtocol.RecordedRequest] { requests.filter { $0.function == MoodleRecordingProtocol.downloadFunction } }
    var networkReads: Int { sequence.reads }

    func downloaded(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appending(path: "Course/Lezioni/\(name)").path)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

/// Deterministic registration clock; keeps old callbacks to model macOS callbacks already queued.
@MainActor private final class TestSchedule {
    var now: TimeInterval = 0
    private(set) var deadline: TimeInterval?
    private(set) var active = false
    private var callbacks: [@Sendable (@escaping NSBackgroundActivityScheduler.CompletionHandler) -> Void] = []
    var registrations: Int { callbacks.count }
    func register(_ request: BackgroundActivityRequest, _ callback: @escaping @Sendable (@escaping NSBackgroundActivityScheduler.CompletionHandler) -> Void) -> BackgroundActivityRegistration {
        callbacks.append(callback)
        deadline = now + request.interval
        active = true
        return BackgroundActivityRegistration(invalidate: { self.active = false; self.deadline = nil }, shouldDefer: { false })
    }
    func fire(_ index: Int) async -> NSBackgroundActivityScheduler.Result {
        let callback = callbacks[index]
        return await withCheckedContinuation { continuation in callback { continuation.resume(returning: $0) } }
    }
}
