import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Every event the engine queued, with the snapshot a reader would have seen right then.
final class TapLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(event: EngineEvent, generation: UInt64, phase: EngineSyncState)] = []

    func add(_ event: EngineEvent, _ generation: UInt64, _ snapshot: EngineSnapshot) {
        lock.withLock {
            items.append((event, generation, snapshot.sync.phase))
            if let rejection = snapshot.lastRejection { rejected.append(rejection) }
        }
    }

    private var rejected: [EngineStatus] = []

    /// Every rejection a published snapshot carried, also those a later publish replaced.
    var rejections: [EngineStatus] { lock.withLock { rejected } }
    var all: [(event: EngineEvent, generation: UInt64, phase: EngineSyncState)] { lock.withLock { items } }
}

func courseCount(_ id: Int64, folder: String, added: Int = 0, failed: [FailedSyncItem] = []) -> CourseSyncCount {
    CourseSyncCount(courseID: id, courseFolder: folder, added: added, updated: 0, failedItems: failed)
}

/// One engine over the course fixtures of `EngineCoursesTests` (a real database over a throwaway
/// folder, fake API, clock and credential store), with `FakeSyncRunner` as the runs' seam and the
/// course list already confirmed by Moodle. Nothing sleeps: every wait is on an event or a gate.
struct RunHarness {
    let install: EngineCoursesTests.Install
    let runner: FakeSyncRunner
    let engine: BeepbarEngine
    let recorder = EventRecorder()
    let tap: TapLog

    static let token = "secret-token-xyz"

    static func make(
        token: String? = RunHarness.token, bothEnabled: Bool = false, confirm: Bool = true, withAccess: Bool = false, seed: Bool = true,
        prepare: ((EngineCoursesTests.Install) async throws -> Void)? = nil,
        realRunner: ((EngineCoursesTests.Install) -> any SyncRunner)? = nil,
        materials: ((EngineCoursesTests.Install) -> any MaterialsStore)? = nil,
        folders: ((EngineCoursesTests.Install) -> any CourseFolderStore)? = nil,
        watchesNetwork: Bool = true, dropsListingsAfterRun: Bool = true
    ) async throws -> RunHarness {
        let install = try await EngineCoursesTests.Install.make(token: token, seed: seed)
        if bothEnabled {
            try await install.database.upsertScope(SyncScope(rootID: install.rootID, courseID: 2, displayName: "Fisica", localFolder: "Fisica", enabled: true))
            install.fakes.settings.set(.strings(["1", "2"]), for: EngineSettings.Key.enabledCourses)
        }
        install.api.answer(token ?? Self.token, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        try await prepare?(install)
        let runner = FakeSyncRunner()
        var platform = install.platform(withAccess: withAccess)
        platform.watchesNetworkForSchedule = watchesNetwork
        platform.dropsListingsAfterRun = dropsListingsAfterRun
        let used: any SyncRunner = realRunner?(install) ?? runner
        platform.syncRunner = { _ in used }
        platform.materials = materials?(install)
        if let store = folders?(install) { platform.courseFolders = { _ in store } }
        let tap = TapLog()
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform, eventTap: { tap.add($0, $1, $2) })
        let harness = RunHarness(install: install, runner: runner, engine: engine, tap: tap)
        engine.setObserver { [recorder = harness.recorder] in recorder.record($0, $1) }
        await engine.settleLaunch()
        if confirm {
            _ = engine.submit(.refreshCourses)
            await harness.until { $0.courses.freshness == .current }
            await engine.settleCourseListIO()
        }
        // The refresh goes on after the list is current: it opens the folder and restores the last result, which reads
        // the pending choices too. Left running, that can be the call a test's gate holds, and the test then acts
        // before its own run reaches it (#940).
        await engine.courseRuntime.refreshTask?.value
        await engine.choiceRuntime.reload?.value
        return harness
    }

    private init(install: EngineCoursesTests.Install, runner: FakeSyncRunner, engine: BeepbarEngine, tap: TapLog) {
        self.install = install
        self.runner = runner
        self.engine = engine
        self.tap = tap
    }

    /// Returns once `condition` holds for a published snapshot, waiting on delivered events only.
    func until(_ condition: (EngineSnapshot) -> Bool) async {
        while true {
            let current = engine.snapshot()
            if condition(current) { return }
            await recorder.waitForGeneration(current.generation + 1)
            if Task.isCancelled { return }
        }
    }

    /// Returns once the actor has refused a command with `status`, also when a later publish (a run's progress)
    /// already replaced the refusal: `until { $0.lastRejection == … }` would then wait for ever.
    func untilRefused(_ status: EngineStatus) async {
        await until { $0.lastRejection == status || tap.rejections.contains(status) }
    }

    var snapshot: EngineSnapshot { engine.snapshot() }
    var phase: EngineSyncState { snapshot.sync.phase }

    /// What was announced so far. A snapshot is visible an instant before its events are recorded:
    /// the hop to the engine's actor waits for the publish that `until` may have just seen.
    func events() async -> [(event: EngineEvent, generation: UInt64, phase: EngineSyncState)] {
        _ = await engine.state.generation
        return tap.all
    }

    func eventCount(_ event: EngineEvent) async -> Int { await events().filter { $0.event == event }.count }

    /// Submits a command and returns once the actor has published for it.
    @discardableResult
    func run(_ command: EngineCommand) async -> EngineStatus {
        let before = snapshot.generation
        let status = engine.submit(command)
        if status == .ok { await until { $0.generation > before } }
        return status
    }

    /// Starts a run and returns once `count` runs have recorded their end.
    func runToEnd(_ scope: SyncRunScope = .all, ends count: Int) async {
        #expect(engine.submit(.startSync(scope)) == .ok)
        await until { $0.sync.recentRuns.count >= count && !$0.sync.isActive }
    }

    func waitForRunnerToStart() async {
        for await _ in runner.started { return }
    }

    var summaryKey: String { EngineSettings.Key.lastSuccessfulSummaryPrefix + install.rootID.uuidString }
    var timeKey: String { EngineSettings.Key.lastSuccessfulReconciliationPrefix + install.rootID.uuidString }
    var savedSummary: SyncCompletionSummary? {
        EngineSettings.lastSuccessfulSummary(in: install.fakes.settings, root: install.rootID).flatMap { try? JSONDecoder().decode(SyncCompletionSummary.self, from: $0) }
    }

    func remove() { install.remove() }
}

@Suite(.timeLimit(.minutes(1)))
struct EngineRunsTests {
    // MARK: Start, summary and the run's end

    @Test func anAllCoursesRunPublishesItsSummaryAndOneRunEnd() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 2, unchanged: 5, perCourse: [CourseSyncCount(courseID: 1, courseFolder: "Analisi I", added: 2, updated: 0)]) }
        #expect(h.snapshot.sync.phase == .readyUnchecked)
        await h.runToEnd(ends: 1)

        let sync = h.snapshot.sync
        guard case .synced(let summary) = sync.phase else {
            Issue.record("the run did not end synced: \(sync.phase)")
            return
        }
        #expect(summary.added == 2 && summary.unchanged == 5 && summary.completedAt == h.install.fakes.clock.now())
        #expect(!sync.isActive && sync.progress == nil)
        #expect(sync.summary == summary && sync.failure == nil)
        let request = try #require(h.runner.requests.first)
        #expect(h.runner.requests.count == 1)
        #expect(request.targets == [SyncTarget(courseID: 1, localFolder: "Analisi I")])
        #expect(request.rootID == h.install.rootID && request.rootPath == h.install.root.path)
        #expect(request.token == RunHarness.token)
        #expect("\(request)".contains(RunHarness.token) == false, "the token reached a description")
        let end = try #require(sync.recentRuns.first)
        #expect(sync.recentRuns.count == 1 && end.trigger == .manual && end.outcome == .completed(conflicts: 0, failures: 0))
        #expect(end.summary == summary)
        #expect(h.savedSummary == summary, "a successful result is saved with its time")
        #expect(EngineSettings.lastSuccessfulReconciliation(in: h.install.fakes.settings, root: h.install.rootID) == summary.completedAt)
    }

    @Test func theStatusAndTheRunEndShareTheGenerationOfTheRunsLastPublish() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.runToEnd(ends: 1)
        let queued = await h.events()
        let ended = try #require(queued.last(where: { $0.event == .runEnded }))
        #expect(h.snapshot.sync.recentRuns.last?.generation == ended.generation)
        #expect(h.snapshot.generation == ended.generation, "the run's end is the last publish")
        #expect(await h.eventCount(.runEnded) == 1)
        #expect(queued.first(where: { $0.event == .syncStatus })?.phase == .checking, "the start was not announced first")
    }

    /// The Mac's `RUN_ENDED` carries one record per run: two runs, two records, newest last.
    @Test func eachRunRecordsItsOwnEndInOrder() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.runToEnd(ends: 1)
        await h.runToEnd(ends: 2)
        let runs = h.snapshot.sync.recentRuns
        #expect(runs.count == 2 && runs[0].operationID != runs[1].operationID && runs[0].generation < runs[1].generation)
        #expect(await h.eventCount(.runEnded) == 2)
    }

    @Test func aRunWithNothingNewWritesOnlyTheLastSyncTime() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let settings = h.install.fakes.settings
        let clock = h.install.fakes.clock
        h.runner.script { _, _ in FakeSyncRunner.progress(unchanged: 40) }
        let before = settings.writes.count
        await h.runToEnd(ends: 1)
        #expect(Set(settings.writes.dropFirst(before)) == [h.timeKey, h.summaryKey, EngineSettings.Key.savedResultRoots], "the first result saves both keys and the index of folders")
        let afterFirst = settings.writes.count
        clock.advance(by: 100)
        await h.runToEnd(ends: 2)
        #expect(Array(settings.writes.dropFirst(afterFirst)) == [h.timeKey], "a run with nothing new rewrote more than the last-sync time")
        #expect(EngineSettings.lastSuccessfulReconciliation(in: settings, root: h.install.rootID) == clock.now())
        let afterSecond = settings.writes.count
        clock.advance(by: 100)
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 2, unchanged: 40) }
        await h.runToEnd(ends: 3)
        #expect(Set(settings.writes.dropFirst(afterSecond)) == [h.timeKey, h.summaryKey, EngineSettings.Key.notificationQueue], "a run that changed something must save its summary (and queue its new-materials notification, #458)")
        #expect(h.savedSummary?.added == 2)
    }

    // MARK: What a run waits for and refuses

    /// The run reads scopes only once the scope write of a course ticked just before has landed (#456).
    @Test func aRunWaitsForTheScopeWriteOfACourseTickedJustBefore() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let scopes = h.install.scopes
        let logAtStart = LockedValue<[String]>([])
        h.runner.script { _, _ in
            logAtStart.set(scopes.log)
            return FakeSyncRunner.progress()
        }
        scopes.holdNextUpserts(1)
        #expect(h.engine.submit(.setCourseEnabled(id: 2, enabled: true)) == .ok)
        for await started in scopes.started where started == "upsert:2" { break }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.until { $0.sync.phase == .checking }
        #expect(h.runner.requests.isEmpty, "the run read the scopes before the scope write landed")
        scopes.releaseUpsert()
        await h.until { $0.sync.recentRuns.count == 1 }
        #expect(logAtStart.get.contains("upsert-done:2"))
        #expect(h.runner.requests.first?.targets.map(\.courseID).sorted() == [1, 2])
    }

    @Test func aRunIsRefusedWhileCourseChangesAreBlockedByUnfinishedRecovery() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.runner.script { _, _ in throw PendingCourseFolderRenameError() }
        await h.runToEnd(ends: 1)
        #expect(h.snapshot.courses.recoveryBlocked && h.phase == .recoveryBlocked)
        let started = h.runner.requests.count
        let before = h.snapshot.generation
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.until { $0.generation > before }
        #expect(h.snapshot.lastRejection == .state)
        #expect(h.runner.requests.count == started, "a run started over an unfinished rename")
        #expect(h.phase == .recoveryBlocked)
    }

    /// A list restored from disk selects nothing (#98): the run asks Moodle first, and ends with
    /// Moodle's failure without ever calling the runner.
    @Test func aSavedListSelectsNothingUntilMoodleConfirmsIt() async throws {
        let h = try await RunHarness.make(confirm: false) { install in
            try await install.save([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")], token: RunHarness.token)
            install.api.answer(RunHarness.token, .failure(WeBeepAPIError.network(.offline)))
        }
        defer { h.remove() }
        await EngineCoursesTests().askForSavedCourses(h.engine, h.recorder)
        guard case .saved = h.snapshot.courses.freshness else {
            Issue.record("the saved list was not shown: \(h.snapshot.courses.freshness)")
            return
        }
        #expect(h.snapshot.courses.selectedForSync.isEmpty)
        await h.runToEnd(ends: 1)
        #expect(h.install.api.fetchCount == 1, "the run did not ask Moodle")
        #expect(h.runner.requests.isEmpty)
        #expect(h.phase == .failed(.connectivity))
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .serviceFailure(.connectivity))
    }

    @Test func anUnconfirmedListIsRefreshedFirstAndTheRunUsesIt() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        #expect(h.snapshot.courses.freshness == .unknown)
        await h.runToEnd(ends: 1)
        #expect(h.install.api.fetchCount == 1)
        #expect(h.snapshot.courses.freshness == .current)
        #expect(h.runner.requests.first?.targets == [SyncTarget(courseID: 1, localFolder: "Analisi I")])
    }

    /// Only the courses that are both ticked and still in Moodle's list are targets (was
    /// `automaticSyncOnlyTargetsCoursesStillEnrolled` in the app tests).
    @Test func aTickedCourseMoodleNoLongerListsIsNotSynced() async throws {
        let h = try await RunHarness.make(bothEnabled: true, confirm: false, prepare: {
            $0.api.answer(RunHarness.token, .success([remoteCourse(1, "Analisi"), remoteCourse(3, "Chimica")]))
        })
        defer { h.remove() }
        await h.runToEnd(ends: 1)
        #expect(h.runner.requests.first?.targets == [SyncTarget(courseID: 1, localFolder: "Analisi I")])
    }

    @Test func issue1064TransferShowsOnlyTheRequestedCourseUntilTheRunEnds() async throws {
        let h = try await RunHarness.make(bothEnabled: true)
        defer { h.remove() }
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }
        #expect(h.engine.submit(.startSync(.course(2))) == .ok)
        await h.waitForRunnerToStart()
        #expect(h.snapshot.sync.transferringCourseIDs == [2])
        gate.open()
        await h.until { $0.sync.recentRuns.count == 1 }
        #expect(h.snapshot.sync.transferringCourseIDs.isEmpty)
    }

    @Test func aCourseThatIsNotSyncedCannotBeSyncedAlone() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        #expect(h.engine.submit(.startSync(.course(99))) == .notFound)
        #expect(h.engine.submit(.startSync(.course(0))) == .invalidArgument)
        // Known but not ticked: the run ends with nothing to do, and the runner is never called.
        await h.runToEnd(.course(2), ends: 1)
        #expect(h.runner.requests.isEmpty)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .unconfigured)
    }

    @Test func startIsRefusedWithoutAnAccountOrAFolder() async throws {
        let noAccount = try await RunHarness.make(token: nil, confirm: false)
        defer { noAccount.remove() }
        #expect(noAccount.engine.submit(.startSync(.all)) == .notSignedIn)
        #expect(noAccount.phase == .loginRequired)

        let noRoot = try await RunHarness.make(confirm: false) { install in
            install.fakes.settings.set(nil, for: EngineSettings.Key.rootPath)
            install.fakes.settings.set(nil, for: EngineSettings.Key.rootID)
        }
        defer { noRoot.remove() }
        #expect(noRoot.engine.submit(.startSync(.all)) == .state)
        #expect(noRoot.phase == .needsFolder)
    }

    @Test func theIdleStatusFollowsTheAccountTheFolderAndTheRecoveryState() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        #expect(h.phase == .readyUnchecked)
        await h.run(.signOut)
        #expect(h.phase == .loginRequired)
    }

    @Test func aBusyEngineRefusesWhatABusyMacRefuses() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()

        #expect(h.engine.submit(.startSync(.all)) == .busy)
        #expect(h.engine.submit(.signOut) == .busy)
        #expect(h.engine.submit(.setRoot(h.install.root.path)) == .busy)
        #expect(h.engine.submit(.renameCourseFolder(id: 1, name: "Nuova")) == .busy)
        // The actor refuses the rest and says so in the snapshot.
        await h.run(.setCourseEnabled(id: 2, enabled: true))
        #expect(h.snapshot.lastRejection == .busy)
        #expect(h.snapshot.courses.courses.first(where: { $0.id == 2 })?.isEnabled == false)
        #expect(!h.snapshot.settings.enabledCourses.contains(2))
        await h.run(.refreshCourses)
        #expect(h.snapshot.lastRejection == .busy)

        // 4.0.x ignores the automatic-sync setters during a sync: refused whole, even in a mixed batch.
        #expect(h.engine.submit(.updateSettings([.autoSync(true)])) == .busy)
        #expect(h.engine.submit(.updateSettings([.autoSyncInterval(900)])) == .busy)
        #expect(h.engine.submit(.updateSettings([.dataSaver(true), .autoSync(true)])) == .busy)
        #expect(h.engine.submit(.updateSettings([.dataSaver(true)])) == .ok)
        await h.until { $0.settings.dataSaver }
        #expect(!h.snapshot.settings.autoSync)

        gate.open()
        await h.until { $0.sync.recentRuns.count == 1 }
        #expect(h.engine.submit(.updateSettings([.autoSync(true)])) == .ok)
        // Wait for that publish: `run` below returns on the next generation, which would otherwise
        // be this queued setting's, before the course command was even handled (flaky under load).
        await h.until { $0.settings.autoSync }
        // The same commands are accepted once the run is over.
        await h.run(.setCourseEnabled(id: 2, enabled: true))
        #expect(h.snapshot.lastRejection == nil && h.snapshot.settings.enabledCourses.contains(2))
    }

    // MARK: Cancellation and fault injection

    @Test func cancellingMidTransferRestoresTheStateAndRecordsACancelledRun() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let gate = RunGate()
        h.runner.script { _, progress in
            await progress(SyncProgress(completed: 1, total: 4, installed: 1, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0))
            try await gate.wait()
            return FakeSyncRunner.progress(added: 4)
        }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        await h.until { $0.sync.progress?.completed == 1 }
        #expect(h.phase == .syncing)
        #expect(h.snapshot.sync.transferringCourseIDs == [1])

        #expect(h.engine.submit(.cancelSync) == .ok)
        await h.until { $0.sync.recentRuns.count == 1 }
        #expect(await h.events().contains { $0.phase == .cancelling }, "the cancellation was never shown")
        #expect(h.phase == .readyUnchecked && !h.snapshot.sync.isActive && h.snapshot.sync.progress == nil)
        #expect(h.snapshot.sync.transferringCourseIDs.isEmpty)
        #expect(h.snapshot.sync.recentRuns[0].outcome == .cancelled && h.snapshot.sync.recentRuns[0].summary == nil)
        #expect(h.install.fakes.settings.value(h.summaryKey) == nil && h.install.fakes.settings.value(h.timeKey) == nil, "a cancelled run saved a result")

        // The next run starts clean.
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 1) }
        await h.runToEnd(ends: 2)
        #expect(h.snapshot.sync.summary?.added == 1)
    }

    /// A cancel with nothing running changes nothing: no snapshot of its own beyond the command's.
    @Test func cancellingWhenNothingRunsIsANoOp() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let phase = h.phase
        await h.run(.cancelSync)
        #expect(h.phase == phase && h.snapshot.sync.recentRuns.isEmpty)
        await h.recorder.waitForGeneration(h.snapshot.generation)
        #expect(h.recorder.recorded.last?.event == .status)
    }

    /// A sign-out while a run is in flight supersedes it: the run is cancelled, shows nothing and
    /// records nothing (no `RUN_ENDED`), so no follow-up starts for an account that is gone.
    @Test func aRunSupersededBySignOutRecordsNothing() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let gate = RunGate()
        let exited = AsyncStream.makeStream(of: Void.self)
        h.runner.script { _, _ in
            defer { exited.continuation.yield() }
            try await gate.wait()
            return FakeSyncRunner.progress(added: 9)
        }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        // A credential failure the host reports supersedes the run (a user's sign-out is refused while one runs).
        await h.run(.credentialStorageFailed(.absent, epoch: h.snapshot.account.accountEpoch))
        await h.until { !$0.sync.isActive }
        for await _ in exited.stream { break }
        // A command behind it proves the actor has nothing more to say about the run.
        await h.run(.cancelSync)
        let snapshot = h.snapshot
        #expect(snapshot.sync.phase == .loginRequired && snapshot.sync.recentRuns.isEmpty && snapshot.sync.progress == nil)
        #expect(await h.eventCount(.runEnded) == 0, "a superseded run announced its end")
        #expect(h.install.fakes.settings.value(h.summaryKey) == nil)
    }

    /// A result that arrives after the run was superseded is dropped even when the runner finishes anyway.
    @Test func aSupersededRunsLateResultIsDropped() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let gate = RunGate()
        let released = AsyncStream.makeStream(of: Void.self)
        h.runner.script { _, _ in
            // Ignores cancellation, as a transfer that cannot be interrupted for a while.
            try? await gate.wait()
            released.continuation.yield()
            return FakeSyncRunner.progress(added: 9)
        }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        await h.run(.credentialStorageFailed(.absent, epoch: h.snapshot.account.accountEpoch))
        gate.open()
        for await _ in released.stream { break }
        await h.run(.cancelSync)
        #expect(h.snapshot.sync.summary == nil && h.snapshot.sync.recentRuns.isEmpty)
        #expect(h.install.fakes.settings.value(h.summaryKey) == nil)
    }

    // MARK: Shutdown

    @Test(arguments: [false, true]) func shutdownCancelsARunningRunAndWaitsForItToUnwind(throughTheCommand: Bool) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress(added: 1) }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        if throughTheCommand { #expect(h.engine.submit(.shutdown) == .ok) } else { h.engine.requestShutdown() }
        await h.until { $0.isShutDown }
        await h.recorder.waitForGeneration(h.snapshot.generation)
        let events = h.recorder.recorded.map(\.event)
        #expect(events.last == .shutdownReady)
        #expect(events.contains(.runEnded), "the run did not end before the engine did")
        let sync = h.snapshot.sync
        #expect(!sync.isActive && sync.recentRuns.first?.outcome == .cancelled)
        #expect(sync.phase == .readyUnchecked)
    }

    // MARK: Restore

    @Test func aSavedResultIsShownAtLaunchWithItsLaterTime() async throws {
        let saved = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 100), added: 3, updated: 0, unchanged: 7, preservedLocal: 0, conflicts: 0, failures: 0)
        let h = try await RunHarness.make { install in
            EngineSettings.setLastSuccessfulSummary(try JSONEncoder().encode(saved), in: install.fakes.settings, root: install.rootID)
            EngineSettings.setLastSuccessfulReconciliation(Date(timeIntervalSince1970: 200), in: install.fakes.settings, root: install.rootID)
        }
        defer { h.remove() }
        await h.until { $0.sync.summary != nil }
        #expect(h.phase == .synced(saved.withCompletionTime(atLeast: Date(timeIntervalSince1970: 200))))
        #expect(h.snapshot.sync.summary?.completedAt == Date(timeIntervalSince1970: 200))
    }

    @Test func pendingConflictsAtLaunchShowTheConflictsState() async throws {
        let saved = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 100), added: 3, updated: 0, unchanged: 7, preservedLocal: 0, conflicts: 0, failures: 0)
        let install = try await EngineCoursesTests.Install.make()
        defer { install.remove() }
        EngineSettings.setLastSuccessfulSummary(try JSONEncoder().encode(saved), in: install.fakes.settings, root: install.rootID)
        let runner = FakeSyncRunner()
        runner.setPending(.success(PendingChoiceCounts(conflicts: 2, remoteChanges: 1)))
        var platform = install.platform()
        platform.syncRunner = { _ in runner }
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await engine.settleLaunch()
        // Nothing is read from the folder before its owner is validated (#581).
        #expect(engine.snapshot().sync.phase != .conflicts(2, saved))
        _ = engine.submit(.refreshCourses)
        while true {
            let current = engine.snapshot()
            if current.sync.phase == .conflicts(2, saved) || Task.isCancelled { break }
            await recorder.waitForGeneration(current.generation + 1)
        }
        #expect(engine.snapshot().sync.phase == .conflicts(2, saved))
    }
}

/// A value a closure sets and the test reads.
final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func set(_ new: Value) { lock.withLock { value = new } }
    var get: Value { lock.withLock { value } }
}
