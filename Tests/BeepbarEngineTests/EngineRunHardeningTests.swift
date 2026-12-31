@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Review follow-ups of #457: what a superseded run leaves behind (M1), cancelling the refresh a run
/// waits for (M2), the completion guard (M3), and the excluded-update, coalescing and saved-result
/// rules (L1, L2, L4, L5).
@Suite(.timeLimit(.minutes(1)))
struct EngineRunHardeningTests {
    private func callback(_ token: String) -> URL {
        URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
    }

    /// Waits for `condition` without being cancelled by the run that asks (a hook runs in the run's task).
    private func settle(_ h: RunHarness, until condition: @escaping @Sendable (EngineSnapshot) -> Bool) async {
        let engine = h.engine, recorder = h.recorder
        await Task {
            // One snapshot per check: reading the generation again could skip the publish that met the
            // condition and wait for one that never comes.
            while true {
                let current = engine.snapshot()
                if condition(current) { return }
                await recorder.waitForGeneration(current.generation + 1)
            }
        }.value
    }

    private func expectNothingRecorded(_ h: RunHarness) async {
        #expect(h.install.fakes.settings.value(h.summaryKey) == nil && h.install.fakes.settings.value(h.timeKey) == nil, "a result was saved")
        #expect(h.snapshot.sync.recentRuns.isEmpty && h.snapshot.sync.summary == nil)
        #expect(await h.eventCount(.runEnded) == 0, "a run announced its end")
    }

    // MARK: M1 sign-out and superseded runs

    @Test func signOutIsRefusedWhileARunIsActive() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        #expect(h.engine.submit(.signOut) == .busy)
        #expect(h.snapshot.account.state == .connected && h.snapshot.sync.isActive)
        gate.open()
        await h.until { $0.sync.recentRuns.count == 1 }
        #expect(h.engine.submit(.signOut) == .ok)
        await h.until { $0.account.state == .notConnected }
    }

    /// A credential failure the host reports still supersedes the run (it is not a user's sign-out). The
    /// retired run keeps the folder's lease until it unwinds, and shutdown waits for it: the order log
    /// proves "old unwound" and "retired joined" came before "shutdownReady". Without the wait,
    /// "retired joined" is logged in the same synchronous step as the seam, before "old unwound".
    @Test(arguments: [false, true]) func aSupersededRunIsAwaitedByShutdown(throughTheCommand: Bool) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let gate = RunGate(), unwind = PlainGate()
        let order = LockedValue<[String]>([])
        let seam = AsyncStream.makeStream(of: Void.self)
        let recorder = h.recorder
        h.engine.setObserver { event, generation in
            // Collect before recording: the test waits on the recorder, then reads what was collected.
            if event == .shutdownReady { order.set(order.get + ["shutdownReady"]) }
            recorder.record(event, generation)
        }
        await h.engine.setOnAwaitRetired { phase in
            if phase == .waiting { seam.continuation.yield() } else { order.set(order.get + ["retired joined"]) }
        }
        h.runner.script { _, _ in
            try? await gate.wait()
            await unwind.wait()
            order.set(order.get + ["old unwound"])
            return FakeSyncRunner.progress(added: 1)
        }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        #expect(h.engine.submit(.credentialStorageFailed(.absent, epoch: h.snapshot.account.accountEpoch)) == .ok)
        await h.until { !$0.sync.isActive }
        await expectNothingRecorded(h)
        if throughTheCommand { #expect(h.engine.submit(.shutdown) == .ok) } else { h.engine.requestShutdown() }
        for await _ in seam.stream { break }  // shutdown is at its wait for the retired run
        #expect(!h.snapshot.isShutDown, "shutdown finished while the superseded run still held the folder")
        #expect(order.get.isEmpty)
        unwind.open()
        await h.until { $0.isShutDown }
        await h.recorder.waitForGeneration(h.snapshot.generation)
        #expect(order.get == ["old unwound", "retired joined", "shutdownReady"])
        #expect(await h.eventCount(.runEnded) == 0)
    }

    /// The run after a superseded one waits for it to unwind, so it never meets its lease ("folder busy"):
    /// its `synchronize` comes only after the old run unwound.
    @Test func theNextRunWaitsForASupersededOneToReleaseTheFolder() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let unwind = PlainGate()
        let order = LockedValue<[String]>([])
        let calls = LockedValue(0)
        let seam = AsyncStream.makeStream(of: Void.self)
        await h.engine.setOnAwaitRetired { phase in
            if phase == .waiting { seam.continuation.yield() } else { order.set(order.get + ["retired joined"]) }
        }
        h.runner.script { _, _ in
            let call = calls.get + 1
            calls.set(call)
            if call == 1 {
                await unwind.wait()
                order.set(order.get + ["old unwound"])
                return FakeSyncRunner.progress(added: 9)
            }
            order.set(order.get + ["new synchronize"])
            return FakeSyncRunner.progress(added: 2)
        }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        #expect(h.engine.submit(.credentialStorageFailed(.absent, epoch: h.snapshot.account.accountEpoch)) == .ok)
        await h.until { !$0.sync.isActive && $0.account.state == .notConnected }

        h.install.fakes.validator.answer("NEW", .success(FakeAccountValidator.info(userID: 1)))
        h.install.api.answer("NEW", userID: 1, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        #expect(h.engine.submit(.completeLogin(callbackURL: callback("NEW"), cookies: [])) == .ok)
        await h.until { $0.account.state == .connected }
        await h.until { !$0.courses.isLoading }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        for await _ in seam.stream { break }  // the new run is at its wait for the retired one
        #expect(h.runner.requests.count == 1 && calls.get == 1, "the new run reached the runner while the old one held the folder")
        #expect(order.get.isEmpty)
        unwind.open()
        await h.until { $0.sync.recentRuns.count == 1 && !$0.sync.isActive }
        #expect(order.get == ["old unwound", "retired joined", "new synchronize"])
        #expect(h.snapshot.sync.recentRuns[0].outcome == .completed(conflicts: 0, failures: 0))
    }

    // MARK: M2 the refresh a run waits for

    private func heldRefresh() async throws -> RunHarness {
        try await RunHarness.make(confirm: false) { install in
            install.api.answer(RunHarness.token, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]), hold: true)
        }
    }

    @Test func cancellingARunWaitingForTheCourseListEndsItWithoutTheNetwork() async throws {
        let h = try await heldRefresh()
        defer { h.remove() }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        for await _ in h.install.api.started { break }
        #expect(h.engine.submit(.cancelSync) == .ok)
        await h.until { $0.sync.recentRuns.count == 1 && !$0.sync.isActive && !$0.courses.isLoading }
        #expect(h.snapshot.sync.recentRuns[0].outcome == .cancelled)
        #expect(h.runner.requests.isEmpty)
        #expect(h.phase == .readyUnchecked)
    }

    @Test(arguments: [false, true]) func shutdownDuringTheCourseListRefreshOfARunDoesNotWaitForTheNetwork(throughTheCommand: Bool) async throws {
        let h = try await heldRefresh()
        defer { h.remove() }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        for await _ in h.install.api.started { break }
        if throughTheCommand { #expect(h.engine.submit(.shutdown) == .ok) } else { h.engine.requestShutdown() }
        await h.until { $0.isShutDown }
        #expect(!h.snapshot.sync.isActive && h.runner.requests.isEmpty)
    }

    // MARK: M3 the completion guard

    /// A sign-out-like supersede or a cancel that lands after the summary is encoded and before it
    /// is published stops the result: nothing saved, no record, no `RUN_ENDED` for a superseded run.
    @Test func aRunSupersededBeforeItsResultIsPublishedRecordsNothing() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let engine = h.engine
        let epoch = h.snapshot.account.accountEpoch
        await h.engine.setBeforeRunState {
            _ = engine.submit(.credentialStorageFailed(.absent, epoch: epoch))
            await settle(h) { !$0.sync.isActive }
        }
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 3) }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.until { !$0.sync.isActive && $0.account.state == .notConnected }
        await h.run(.cancelSync)
        await expectNothingRecorded(h)
        #expect(h.install.fakes.settings.value(EngineSettings.Key.savedResultRoots) == nil)
    }

    @Test func aRunCancelledBeforeItsResultIsPublishedEndsCancelledAndSavesNothing() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let engine = h.engine
        await h.engine.setBeforeRunState {
            _ = engine.submit(.cancelSync)
            await settle(h) { $0.sync.phase == .cancelling }
        }
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 3) }
        await h.runToEnd(ends: 1)
        #expect(h.snapshot.sync.recentRuns[0].outcome == .cancelled && h.snapshot.sync.recentRuns[0].summary == nil)
        #expect(h.phase == .readyUnchecked && h.install.fakes.settings.value(h.summaryKey) == nil && h.install.fakes.settings.value(h.timeKey) == nil)
    }

    /// The same two, while the pending choices are read and the read does not stop at the cancel.
    @Test func aRunSupersededWhileItsPendingChoicesAreReadRecordsNothing() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let held = PlainGate()
        h.runner.holdPendingChoices(held)
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        for await _ in h.runner.pendingHeld { break }
        #expect(h.engine.submit(.credentialStorageFailed(.absent, epoch: h.snapshot.account.accountEpoch)) == .ok)
        await h.until { !$0.sync.isActive }
        held.open()
        await h.run(.cancelSync)
        await expectNothingRecorded(h)
    }

    @Test func aRunCancelledWhileItsPendingChoicesAreReadEndsCancelled() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let held = PlainGate()
        h.runner.holdPendingChoices(held)
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        for await _ in h.runner.pendingHeld { break }
        #expect(h.engine.submit(.cancelSync) == .ok)
        await h.until { $0.sync.phase == .cancelling }
        held.open()
        await h.until { $0.sync.recentRuns.count == 1 && !$0.sync.isActive }
        #expect(h.snapshot.sync.recentRuns[0].outcome == .cancelled)
        #expect(h.install.fakes.settings.value(h.summaryKey) == nil && h.install.fakes.settings.value(h.timeKey) == nil)
        #expect(h.snapshot.notifications.items.isEmpty)
    }

    // MARK: L1, L2 excluded updates

    private func update(_ id: String, course: Int64, revision: String = "v2") -> ExcludedUpdate {
        ExcludedUpdate(remoteID: id, courseID: course, fileName: "\(id).pdf", revision: revision)
    }

    @Test func anAcknowledgementIsRefusedWhileARunIsActive() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let first = update("a", course: 1)
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [first]) }
        await h.runToEnd(ends: 1)
        await h.waitForRunnerToStart()  // the first run's start, still buffered
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        #expect(h.engine.submit(.acknowledgeExcludedUpdates([first])) == .busy)
        #expect(h.runner.acknowledged.isEmpty)
        gate.open()
        await h.until { $0.sync.recentRuns.count == 2 }
    }

    @Test func aOneCourseRunReplacesOnlyItsCoursesPendingUpdates() async throws {
        let h = try await RunHarness.make(bothEnabled: true)
        defer { h.remove() }
        let one = update("a", course: 1), two = update("b", course: 2), newer = update("a", course: 1, revision: "v3")
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [one, two]) }
        await h.runToEnd(ends: 1)
        #expect(h.snapshot.sync.excludedUpdates == [one, two])
        await h.run(.acknowledgeExcludedUpdates([two]))
        #expect(h.snapshot.sync.excludedUpdates == [one] && h.snapshot.sync.reportedExcludedUpdates == [one, two], "an acknowledged update left the page")
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [newer]) }
        await h.runToEnd(.course(1), ends: 2)
        #expect(h.snapshot.sync.excludedUpdates == [newer] && h.snapshot.sync.reportedExcludedUpdates == [two, newer], "a course run dropped or kept the wrong updates")
        h.runner.script { _, _ in FakeSyncRunner.progress() }
        await h.runToEnd(.course(2), ends: 3)
        #expect(h.snapshot.sync.excludedUpdates == [newer] && h.snapshot.sync.reportedExcludedUpdates == [newer])
    }

    @Test func aFolderChangeForgetsTheReportedUpdates() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let one = update("a", course: 1)
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [one]) }
        await h.runToEnd(ends: 1)
        #expect(h.snapshot.sync.reportedExcludedUpdates == [one])
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("EngineExcluded-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        #expect(h.engine.submit(.setRoot(other.path)) == .ok)
        await h.until { $0.settings.rootPath == other.path }
        #expect(h.snapshot.sync.excludedUpdates.isEmpty && h.snapshot.sync.reportedExcludedUpdates.isEmpty)
    }

    // MARK: L4 coalescing

    /// A new `.syncStatus` replaces the pending one: only the newest generation is delivered, and
    /// after the one the observer is holding. `.runEnded` stays behind its own run's status.
    @Test func aNewStatusEventReplacesThePendingOne() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let clock = h.install.fakes.clock
        let entered = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        let delivered = LockedValue<[(EngineEvent, UInt64)]>([])
        let ended = AsyncStream.makeStream(of: Void.self)
        let recorder = h.recorder
        h.engine.setObserver { event, generation in
            // Collect before recording or signalling, so a waiter below always finds the event collected.
            delivered.set(delivered.get + [(event, generation)])
            recorder.record(event, generation)
            if event == .runEnded { ended.continuation.yield() }
            if event == .syncStatus, delivered.get.filter({ $0.0 == .syncStatus }).count == 1 {
                entered.continuation.yield()
                release.wait()
            }
        }
        let engine = h.engine
        h.runner.script { _, progress in
            for await _ in entered.stream { break }
            for done in 1...5 {
                clock.advance(by: 1)
                await progress(SyncProgress(completed: done, total: 10, installed: done, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0))
            }
            release.signal()
            return FakeSyncRunner.progress(added: 5)
        }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.until { $0.sync.recentRuns.count == 1 }
        // The run's last status and runEnded share a generation: waiting for the generation alone can
        // return between them, so wait for runEnded itself, then for anything newer.
        for await _ in ended.stream { break }
        await h.recorder.waitForGeneration(engine.snapshot().generation)
        let events = delivered.get
        let statuses = events.filter { $0.0 == .syncStatus }
        // Six statuses were published while the first was held (the transfer start and five progress
        // steps); a single pending slot keeps only the newest. The run's end can land in that slot too
        // before it is delivered (seen under load), so 2 is as correct as 3; more means none was replaced.
        #expect((2...3).contains(statuses.count), "the held one, the replaced ones dropped, and the newest: \(events)")
        #expect(statuses.last?.1 == engine.snapshot().generation, "the newest status carries the newest generation")
        #expect(zip(events, events.dropFirst()).allSatisfy { $0.1 <= $1.1 }, "delivered generations decreased")
        let runEnded = try #require(events.firstIndex { $0.0 == .runEnded })
        #expect(events[runEnded - 1].0 == .syncStatus && events[runEnded - 1].1 == events[runEnded].1)
    }

    // MARK: L5 saved results of other folders

    @Test func retiringTheAccountClearsTheSavedResultOfEveryFolderThatHasOne() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 2) }
        await h.runToEnd(ends: 1)
        #expect(h.savedSummary != nil && h.install.fakes.settings.value(h.timeKey) != nil)

        // Account A moves to another folder, and signs out there.
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("EngineRunHardening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        #expect(h.engine.submit(.setRoot(other.path)) == .ok)
        await h.until { $0.settings.rootPath == other.path && $0.courses.freshness == .current && !$0.courses.isLoading }
        #expect(h.snapshot.settings.rootID != h.install.rootID)
        #expect(h.install.fakes.settings.value(h.summaryKey) != nil, "the first folder's result must outlive a folder change")
        #expect(h.engine.submit(.signOut) == .ok)
        await h.until { $0.account.state == .notConnected }

        // Account B then picks the first folder again: nothing of A's is left.
        #expect(h.install.fakes.settings.value(h.summaryKey) == nil && h.install.fakes.settings.value(h.timeKey) == nil)
        #expect(h.install.fakes.settings.value(EngineSettings.Key.savedResultRoots) == nil)
    }

    /// In a store that cannot list keys, results saved before the index existed (4.0.x) join it when
    /// the folder is restored at launch; and with no index at all, the current folder is still cleared and nothing else is.
    @Test func resultsOfEarlierVersionsJoinTheIndexAndAFolderWithoutOneIsStillCleared() async throws {
        let saved = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 100), added: 3, updated: 0, unchanged: 7, preservedLocal: 0, conflicts: 0, failures: 0)
        let h = try await RunHarness.make { install in
            install.fakes.settings.listsKeys = false
            EngineSettings.setLastSuccessfulSummary(try JSONEncoder().encode(saved), in: install.fakes.settings, root: install.rootID)
            EngineSettings.setLastSuccessfulReconciliation(Date(timeIntervalSince1970: 100), in: install.fakes.settings, root: install.rootID)
        }
        defer { h.remove() }
        await h.until { $0.sync.summary != nil }  // the restore can still be decoding off the engine
        let settings = h.install.fakes.settings
        #expect(settings.value(EngineSettings.Key.savedResultRoots) == .strings([h.install.rootID.uuidString]), "the restored folder did not join the index")

        // Another folder's result, saved by this version and indexed: retiring the account clears it too.
        let indexed = UUID()
        EngineSettings.setLastSuccessfulReconciliation(Date(timeIntervalSince1970: 5), in: settings, root: indexed)
        settings.set(.strings([h.install.rootID.uuidString, indexed.uuidString]), for: EngineSettings.Key.savedResultRoots)
        // And one nobody knows about (no index entry): it stays.
        let stranger = UUID()
        EngineSettings.setLastSuccessfulReconciliation(Date(timeIntervalSince1970: 6), in: settings, root: stranger)
        #expect(h.engine.submit(.signOut) == .ok)
        await h.until { $0.account.state == .notConnected }
        #expect(settings.value(h.timeKey) == nil && h.savedSummary == nil)
        #expect(EngineSettings.lastSuccessfulReconciliation(in: settings, root: indexed) == nil, "an indexed folder's result survived")
        #expect(EngineSettings.lastSuccessfulReconciliation(in: settings, root: stranger) != nil, "a folder nobody indexed was cleared")
        #expect(settings.value(EngineSettings.Key.savedResultRoots) == nil)
    }

    @Test func withoutAnIndexOnlyTheCurrentFolderIsCleared() async throws {
        let h = try await RunHarness.make(confirm: false) { install in
            install.fakes.settings.listsKeys = false
            EngineSettings.setLastSuccessfulReconciliation(Date(timeIntervalSince1970: 100), in: install.fakes.settings, root: install.rootID)
        }
        defer { h.remove() }
        let settings = h.install.fakes.settings
        let stranger = UUID()
        EngineSettings.setLastSuccessfulReconciliation(Date(timeIntervalSince1970: 5), in: settings, root: stranger)
        settings.set(nil, for: EngineSettings.Key.savedResultRoots)  // as 4.0.x left it: results, no index
        #expect(h.engine.submit(.signOut) == .ok)
        await h.until { $0.account.state == .notConnected }
        #expect(settings.value(h.timeKey) == nil)
        #expect(EngineSettings.lastSuccessfulReconciliation(in: settings, root: stranger) != nil)
    }

    /// A store that lists its keys reaches the results nobody indexed (4.0.x wrote no index), and
    /// removes nothing else.
    @Test func signOutRemovesEveryFoldersResultAndNothingElse() async throws {
        let saved = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 100), added: 3, updated: 0, unchanged: 7, preservedLocal: 0, conflicts: 0, failures: 0)
        let h = try await RunHarness.make { install in
            EngineSettings.setLastSuccessfulSummary(try JSONEncoder().encode(saved), in: install.fakes.settings, root: install.rootID)
        }
        defer { h.remove() }
        let settings = h.install.fakes.settings
        #expect(settings.value(EngineSettings.Key.savedResultRoots) == nil, "a restore needs no index where keys are listed")
        let stranger = UUID()
        EngineSettings.setLastSuccessfulSummary(Data([1]), in: settings, root: stranger)
        EngineSettings.setLastSuccessfulReconciliation(Date(timeIntervalSince1970: 6), in: settings, root: stranger)
        let unrelated = ["io.github.tvaccari.beepbar.last-successful-other.v1." + stranger.uuidString, "other." + h.summaryKey]
        for key in unrelated { settings.set(.bool(true), for: key) }

        #expect(h.engine.submit(.signOut) == .ok)
        await h.until { $0.account.state == .notConnected }

        for prefix in [EngineSettings.Key.lastSuccessfulSummaryPrefix, EngineSettings.Key.lastSuccessfulReconciliationPrefix] {
            #expect(settings.keys(withPrefix: prefix) == [])
        }
        for key in unrelated { #expect(settings.value(key) == .bool(true), "\(key)") }
    }

    /// A timestamp-only 4.0.x install gets its summary written by the first restore, and never again.
    @Test func aTimestampOnlyResultIsConvertedOnce() async throws {
        let h = try await RunHarness.make { install in
            EngineSettings.setLastSuccessfulReconciliation(Date(timeIntervalSince1970: 100), in: install.fakes.settings, root: install.rootID)
        }
        defer { h.remove() }
        await h.until { $0.sync.summary != nil }  // the restore can end after the course list
        let settings = h.install.fakes.settings
        #expect(h.savedSummary?.completedAt == Date(timeIntervalSince1970: 100))
        await h.engine.restoreSyncResult()
        #expect(settings.writes.filter { $0 == h.summaryKey }.count == 1)
        #expect(settings.writes.filter { $0 == h.timeKey }.count == 1, "only the seed wrote the time")
    }

    // MARK: A new sign-in and the last result (#464)

    /// One run saved for user 1, whose session then expires.
    private func expiredAfterARun() async throws -> RunHarness {
        let h = try await RunHarness.make()
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 2) }
        await h.runToEnd(ends: 1)
        await h.run(.expireCredential(epoch: h.snapshot.account.accountEpoch))
        #expect(h.snapshot.account.state == .expired)
        return h
    }

    private func signIn(_ h: RunHarness, token: String, user: Int) async {
        h.install.fakes.validator.answer(token, .success(FakeAccountValidator.info(userID: user)))
        let epoch = h.snapshot.account.accountEpoch
        #expect(h.engine.submit(.completeLogin(callbackURL: callback(token), cookies: [])) == .ok)
        await h.until { $0.account.accountEpoch > epoch && $0.account.state == .connected }
        await h.engine.courseRuntime.rootTask?.value
    }

    @Test func signingInAgainToTheSameAccountKeepsAndShowsTheLastResult() async throws {
        let h = try await expiredAfterARun()
        defer { h.remove() }
        let saved = try #require(h.savedSummary)
        await signIn(h, token: "NEW", user: 1)
        try #require(h.savedSummary == saved, "the same account's result was cleared")
        #expect(h.install.fakes.settings.value(h.timeKey) != nil)
        await h.until { $0.sync.phase == .synced(saved) }
        // And once more while connected: it is shown again once the folder is this account's again.
        await signIn(h, token: "NEWER", user: 1)
        await h.until { $0.sync.phase == .synced(saved) }
        #expect(h.savedSummary == saved)
    }

    @Test func signingInAsAnotherUserNeverKeepsOrShowsTheLastResult() async throws {
        let h = try await expiredAfterARun()
        defer { h.remove() }
        await signIn(h, token: "B", user: 2)
        #expect(h.savedSummary == nil && h.install.fakes.settings.value(h.timeKey) == nil)
        #expect(h.snapshot.sync.phase.summary == nil)
    }

    @Test func aFailedSignInLeavesTheLastResultToItsAccount() async throws {
        let h = try await expiredAfterARun()
        defer { h.remove() }
        let saved = try #require(h.savedSummary)
        h.install.fakes.validator.answer("BAD", .failure(WeBeepAPIError.invalidToken))
        await h.run(.completeLogin(callbackURL: callback("BAD"), cookies: []))
        await h.until { !$0.account.isAuthenticating && $0.account.feedback != nil }
        await signIn(h, token: "NEW", user: 1)
        #expect(h.savedSummary == saved)
    }

    /// The token was replaced behind the engine and validated as B after A had signed in: the sign-in's id
    /// still says A, so A signing in again is not taken for the same account.
    @Test func aTokenReplacedBehindTheEngineMakesTheNextSignInClearTheResult() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 2) }
        h.install.api.answer("NEW", userID: 1, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        await signIn(h, token: "NEW", user: 1)
        await h.runToEnd(ends: 1)
        #expect(h.savedSummary != nil)
        try h.install.fakes.credentials.save("B")
        h.install.api.answer("B", userID: 2, .success([remoteCourse(3, "Chimica")]))
        await h.run(.refreshCourses)
        await h.until { !$0.courses.isLoading }
        await signIn(h, token: "A-AGAIN", user: 1)
        #expect(h.savedSummary == nil && h.install.fakes.settings.value(h.timeKey) == nil)
    }

    /// With no sign-in in this launch, a token replaced behind the engine leaves every id saying B, so B's
    /// sign-in passes for the same account and keeps the saved keys. A's result must still leave the
    /// screen, and the keys are shown only to the folder's owner.
    @Test func aResultKeptPastAReplacedTokenIsShownOnlyToTheFolderOwner() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 2) }
        await h.runToEnd(ends: 1)
        let saved = try #require(h.savedSummary)
        try h.install.fakes.credentials.save("B")
        h.install.api.answer("B", userID: 2, .success([remoteCourse(3, "Chimica")]))
        await h.run(.refreshCourses)
        await h.until { !$0.courses.isLoading }
        await signIn(h, token: "B", user: 2)
        await h.until { $0.root.state == .differentOwner }
        // Commands run in order: the sign-in's folder work has nothing left to publish.
        await h.run(.wait(until: .distantPast))
        #expect(h.snapshot.sync.phase.summary == nil, "B sees A's result")
        #expect(h.savedSummary == saved)

        // The next launches over the same folder.
        let asB = try await launchAndRefresh(h)
        #expect(asB.root.state == .differentOwner && asB.sync.phase.summary == nil)
        try h.install.fakes.credentials.save(RunHarness.token)
        let asA = try await launchAndRefresh(h)
        #expect(asA.root.state == .authorized && asA.sync.phase == .synced(saved))
    }

    /// Another engine over the same installation, once it has refreshed and everything that follows ran.
    private func launchAndRefresh(_ h: RunHarness) async throws -> EngineSnapshot {
        var platform = h.install.platform()
        let runner = h.runner
        platform.syncRunner = { _ in runner }
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await engine.settleLaunch()
        _ = engine.submit(.refreshCourses)
        await EngineCoursesTests().until(engine, recorder) { $0.courses.freshness == .current }
        await engine.courseRuntime.refreshTask?.value
        await engine.settleCourseListIO()
        return engine.snapshot()
    }

    /// A run that left a conflict, on screen as `.conflicts` with its item.
    private func ranWithAConflict() async throws -> RunHarness {
        let h = try await RunHarness.make()
        h.runner.setChoices([EngineChoicesTests.conflict(EngineChoicesTests.conflictA)])
        h.runner.script { _, _ in FakeSyncRunner.progress(conflicts: 1) }
        await h.runToEnd(ends: 1)
        guard case .conflicts(1, _) = h.phase else {
            Issue.record("no conflict on screen: \(h.phase)")
            return h
        }
        return h
    }

    private func showsConflicts(_ phase: EngineSyncState) -> Bool {
        if case .conflicts = phase { true } else { false }
    }

    @Test func aSameAccountSignInShowsNoConflictCountBeforeItsItemsAreRead() async throws {
        let h = try await ranWithAConflict()
        defer { h.remove() }
        let gate = PlainGate()
        h.runner.holdPendingChoices(gate)
        await signIn(h, token: "NEW", user: 1)
        for await _ in h.runner.pendingHeld { break }  // the sign-in's read is waiting
        #expect(h.snapshot.choices.items.isEmpty)
        #expect(!showsConflicts(h.phase), "a count with no items: \(h.phase)")
        gate.open()
        await h.until { showsConflicts($0.sync.phase) && $0.choices.items.count == 1 }
    }

    @Test func aSameAccountSignInThatCannotOpenTheFolderShowsNoConflictCount() async throws {
        let h = try await ranWithAConflict()
        defer { h.remove() }
        h.install.scopes.failScopeReads()
        await signIn(h, token: "NEW", user: 1)
        await h.until { $0.root.state.isUnavailable }
        await h.run(.wait(until: .distantPast))
        #expect(h.snapshot.choices.items.isEmpty)
        #expect(!showsConflicts(h.phase), "a count with no items: \(h.phase)")
    }

    /// Nothing validated in this session before the sign-in: unknown counts as another account (4.0.x).
    @Test func aSignInWithNoKnownPreviousAccountClearsTheSavedResult() async throws {
        let h = try await RunHarness.make(confirm: false) { install in
            install.fakes.settings.set(.bool(true), for: EngineSettings.Key.credentialExpired)
            EngineSettings.setLastSuccessfulReconciliation(Date(timeIntervalSince1970: 100), in: install.fakes.settings, root: install.rootID)
        }
        defer { h.remove() }
        await signIn(h, token: "NEW", user: 1)
        #expect(h.install.fakes.settings.value(h.timeKey) == nil)
    }
}
