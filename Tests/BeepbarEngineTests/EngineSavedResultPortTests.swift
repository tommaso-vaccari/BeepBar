import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// What the app's `SyncFinalizationTests` asserted on the controller's saved result and no engine test
/// did yet (#465).
struct EngineSavedResultPortTests {
    private static let at = Date(timeIntervalSince1970: 1_800_000_000)
    private static let previous = SyncCompletionSummary(
        completedAt: at, added: 4, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)

    private func savePrevious(_ h: RunHarness) throws {
        EngineSettings.setLastSuccessfulSummary(try JSONEncoder().encode(Self.previous), in: h.install.fakes.settings, root: h.install.rootID)
        EngineSettings.setLastSuccessfulReconciliation(Self.at, in: h.install.fakes.settings, root: h.install.rootID)
    }

    /// A passive read of the choices changes only resting states (4.0.x `pendingChoicesState`).
    @Test func pendingChoicesNeverReplaceAnActiveFailedOrPartialState() {
        let summary = Self.previous
        let states: [EngineSyncState] = [.starting, .loginRequired, .needsFolder, .checking, .syncing, .cancelling, .partial(summary), .failed(.connectivity), .recoveryBlocked]
        for state in states {
            #expect(BeepbarEngine.phase(state, conflicts: 0) == nil)
            #expect(BeepbarEngine.phase(state, conflicts: 1) == nil)
        }
        #expect(BeepbarEngine.phase(.readyUnchecked, conflicts: 1) == .conflicts(1, nil))
        #expect(BeepbarEngine.phase(.synced(summary), conflicts: 1) == .conflicts(1, summary))
        #expect(BeepbarEngine.phase(.conflicts(2, summary), conflicts: 1) == .conflicts(1, summary))
    }

    /// A restore that comes back after a sign-out or a folder change shows and writes nothing.
    @Test(arguments: ["signout", "root"]) func aDelayedRestoreCannotPublishOverANewAccountOrFolder(_ action: String) async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        try savePrevious(h)
        let held = PlainGate()
        h.runner.holdPendingChoices(held)
        let restore = Task { await h.engine.restoreSyncResult() }
        for await _ in h.runner.pendingHeld { break }
        h.runner.holdPendingChoices(nil)
        if action == "signout" {
            #expect(h.engine.submit(.signOut) == .ok)
            await h.until { $0.account.state == .notConnected }
        } else {
            let other = FileManager.default.temporaryDirectory.appendingPathComponent("EnginePort-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            #expect(h.engine.submit(.setRoot(other.path)) == .ok)
            await h.until { $0.settings.rootPath == other.path && !$0.courses.isLoading }
        }
        let expected = h.phase
        let written = h.install.fakes.settings.writes.count
        held.open()
        await restore.value
        #expect(h.phase == expected)
        #expect(h.install.fakes.settings.writes.count == written)
    }

    /// A run started around the launch restore keeps the previous result when it is cancelled or has
    /// no course to sync, and rewrites neither key. `restoreFirst`: whether the read is already waiting.
    @Test(arguments: [(false, true), (true, false), (false, false)])
    func anEarlyRunKeepsTheSavedResult(_ cancel: Bool, _ restoreFirst: Bool) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        try savePrevious(h)
        if !cancel { await h.run(.setCourseEnabled(id: 1, enabled: false)) }
        let held = PlainGate(), transfer = RunGate()
        h.runner.script { _, _ in try await transfer.wait(); return FakeSyncRunner.progress() }
        h.runner.holdPendingChoices(held)
        var restore: Task<Void, Never>?
        if restoreFirst {
            restore = Task { await h.engine.restoreSyncResult() }
            for await _ in h.runner.pendingHeld { break }
            h.runner.holdPendingChoices(nil)
        }
        let written = h.install.fakes.settings.writes.count
        _ = h.engine.submit(.startSync(.all))
        if !restoreFirst {
            h.runner.holdPendingChoices(nil)
            await h.engine.restoreSyncResult()
        }
        if cancel {
            _ = h.engine.submit(.cancelSync)
            _ = h.engine.submit(.cancelSync)
        }
        held.open()
        await restore?.value
        await h.until { !$0.sync.isActive && $0.sync.phase == .synced(Self.previous) }
        #expect(h.phase == .synced(Self.previous))
        let added = h.install.fakes.settings.writes.dropFirst(written)
        #expect(!added.contains(h.summaryKey) && !added.contains(h.timeKey))
    }

    /// Signed out or blocked by unfinished recovery at launch: a run is refused and a cancel changes nothing.
    @Test(arguments: [true, false]) func anEarlyRunKeepsTheLaunchFailure(_ recoveryBlocked: Bool) async throws {
        let h = try await RunHarness.make(token: recoveryBlocked ? RunHarness.token : nil, confirm: false, withAccess: true) { install in
            if recoveryBlocked { install.scopes.leaveRecoveryUnresolved() }
        }
        defer { h.remove() }
        if recoveryBlocked {
            await h.run(.refreshCourses)
            await h.until { $0.courses.recoveryBlocked }
        }
        let expected: EngineSyncState = recoveryBlocked ? .recoveryBlocked : .loginRequired
        _ = h.engine.submit(.startSync(.all))
        _ = h.engine.submit(.cancelSync)
        await h.run(.refreshCourses)
        #expect(h.phase == expected)
        #expect(!h.snapshot.sync.isActive)
        #expect(h.runner.requests.isEmpty)
    }

    /// After a restore the stored summary is known: a run with the same outcome writes only the time.
    @Test func afterARestoreARunWithNothingNewWritesOnlyTheTime() async throws {
        let saved = SyncCompletionSummary(completedAt: Self.at, added: 0, updated: 0, unchanged: 40, preservedLocal: 0, conflicts: 0, failures: 0)
        let h = try await RunHarness.make { install in
            EngineSettings.setLastSuccessfulSummary(try JSONEncoder().encode(saved), in: install.fakes.settings, root: install.rootID)
        }
        defer { h.remove() }
        await h.until { $0.sync.phase == .synced(saved) }  // the restore comes after the course list
        h.install.fakes.clock.advance(by: 100)
        h.runner.script { _, _ in FakeSyncRunner.progress(unchanged: 40) }
        let written = h.install.fakes.settings.writes.count
        await h.runToEnd(ends: 1)
        let added = h.install.fakes.settings.writes.dropFirst(written).filter { $0 == h.summaryKey || $0 == h.timeKey }
        #expect(added == [h.timeKey])
    }

    /// Each successful run replaces the saved result before the next one starts.
    @Test func theNewestResultIsTheSavedOne() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        for (index, added) in [2000, 3].enumerated() {
            h.install.fakes.clock.advance(by: 100)
            h.runner.script { _, _ in FakeSyncRunner.progress(added: added) }
            await h.runToEnd(ends: index + 1)
            #expect(h.savedSummary?.added == added)
            #expect(h.savedSummary == h.snapshot.sync.summary)
        }
    }

    /// A run cancelled or superseded before its result is published keeps the previous result whole.
    @Test(arguments: ["cancel", "superseded"]) func aDiscardedRunKeepsThePreviousResult(_ invalidation: String) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        try savePrevious(h)
        let bytes = h.install.fakes.settings.value(h.summaryKey)
        let time = h.install.fakes.settings.value(h.timeKey)
        let held = PlainGate()
        h.runner.holdPendingChoices(held)
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 3) }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        for await _ in h.runner.pendingHeld { break }
        h.runner.holdPendingChoices(nil)
        if invalidation == "cancel" {
            #expect(h.engine.submit(.cancelSync) == .ok)
            await h.until { $0.sync.phase == .cancelling }
        } else {
            #expect(h.engine.submit(.credentialStorageFailed(.absent, epoch: h.snapshot.account.accountEpoch)) == .ok)
            await h.until { !$0.sync.isActive }
        }
        held.open()
        await h.until { !$0.sync.isActive }
        await h.run(.cancelSync)
        // Losing the credential removes the saved result, as signing out does: the dropped run must not
        // write one back.
        let kept = invalidation == "cancel"
        #expect(h.install.fakes.settings.value(h.summaryKey) == (kept ? bytes : nil))
        #expect(h.install.fakes.settings.value(h.timeKey) == (kept ? time : nil))
        #expect(h.snapshot.notifications.items.isEmpty)
    }

    /// A restore that cannot read the pending choices says so and writes no result.
    @Test func aRestoreThatCannotReadTheChoicesShowsTheFailure() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.runner.setPending(.failure(FakeSyncRunner.Injected()))
        await h.engine.restoreSyncResult()
        #expect(h.phase == .failed(.local(SyncCopy.pendingChoicesUnreadable)))
        #expect(h.install.fakes.settings.value(h.timeKey) == nil && h.install.fakes.settings.value(h.summaryKey) == nil)
    }

    // MARK: #896: the last incomplete sync, saved apart from the last complete one

    private static func run(_ h: RunHarness, ends count: Int, failing: Bool) async {
        h.install.fakes.clock.advance(by: 100)
        let failed = FailedSyncItem(id: "r", name: "README.txt", reason: "404")
        h.runner.script { _, _ in
            failing ? FakeSyncRunner.progress(failures: 1, perCourse: [courseCount(1, folder: "Analisi I", failed: [failed])]) : FakeSyncRunner.progress(unchanged: 1)
        }
        await h.runToEnd(ends: count)
    }

    private static func lastSyncAtShown(_ h: RunHarness) -> String? {
        ReadModels.build(.tray, snapshot: h.snapshot).flatMap { document -> String? in
            guard let object = try? JSONSerialization.jsonObject(with: Data(document.compact().utf8)) as? [String: Any] else { return nil }
            return object["lastSyncAt"].map { "\($0)" }
        }
    }

    /// Restarts on a second install that holds what the first one saved.
    private static func relaunched(_ h: RunHarness) async throws -> RunHarness {
        let prefixes = [EngineSettings.Key.lastSuccessfulSummaryPrefix, EngineSettings.Key.lastSuccessfulReconciliationPrefix,
                        EngineSettings.Key.lastIncompleteSummaryPrefix, EngineSettings.Key.lastIncompleteReconciliationPrefix]
        let saved = prefixes.map { h.install.fakes.settings.value($0 + h.install.rootID.uuidString) }
        let next = try await RunHarness.make { install in
            for (prefix, value) in zip(prefixes, saved) where value != nil { install.fakes.settings.set(value, for: prefix + install.rootID.uuidString) }
        }
        await next.engine.restoreSyncResult()  // not waited for on the launch: without a result it publishes nothing
        return next
    }

    @Test func anIncompleteRunLeavesTheLastCompleteSyncAsItWas() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await Self.run(h, ends: 1, failing: false)
        let complete = try #require(h.savedSummary)
        let bytes = h.install.fakes.settings.value(h.summaryKey), time = h.install.fakes.settings.value(h.timeKey)
        let shown = Self.lastSyncAtShown(h)

        await Self.run(h, ends: 2, failing: true)

        #expect(h.install.fakes.settings.value(h.summaryKey) == bytes && h.install.fakes.settings.value(h.timeKey) == time)
        #expect(h.snapshot.sync.lastCompleteSyncAt == complete.completedAt)
        #expect(Self.lastSyncAtShown(h) == shown)

        let next = try await Self.relaunched(h)
        defer { next.remove() }
        guard case .partial(let restored) = next.phase else {
            Issue.record("the incomplete sync was not restored: \(next.phase)")
            return
        }
        #expect(restored.failures == 1)
        #expect(next.snapshot.sync.lastCompleteSyncAt == complete.completedAt)
        #expect(Self.lastSyncAtShown(next) == shown)
    }

    /// The reported case (#441): one file fails in every run, so no sync was ever complete.
    @Test func aSyncThatWasNeverCompleteIsStillShownAfterARestart() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await Self.run(h, ends: 1, failing: true)
        let shown = try #require(Self.lastSyncAtShown(h))

        let next = try await Self.relaunched(h)
        defer { next.remove() }

        #expect(next.phase == h.phase)
        #expect(next.snapshot.sync.lastCompleteSyncAt == nil)
        #expect(Self.lastSyncAtShown(next) == shown)

        // A failure has no summary: the Mac menu keeps the time it had, and so must the read model.
        next.runner.script { _, _ in throw WeBeepAPIError.transport(500) }
        await next.runToEnd(ends: 1)
        #expect(next.phase == .failed(.serviceUnavailable))
        #expect(Self.lastSyncAtShown(next) == shown)
    }

    @Test func theNextIncompleteRunWithTheSameOutcomeWritesOnlyItsTime() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await Self.run(h, ends: 1, failing: true)
        let written = h.install.fakes.settings.writes.count
        await Self.run(h, ends: 2, failing: true)
        let added = h.install.fakes.settings.writes.dropFirst(written).filter { $0.contains("last-successful") }
        #expect(added == [EngineSettings.Key.lastIncompleteReconciliationPrefix + h.install.rootID.uuidString])
    }

    @Test(arguments: ["complete", "signout"]) func theIncompleteResultDoesNotOutliveWhatReplacesIt(_ end: String) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await Self.run(h, ends: 1, failing: true)
        if end == "complete" {
            await Self.run(h, ends: 2, failing: false)
        } else {
            #expect(h.engine.submit(.signOut) == .ok)
            await h.until { $0.account.state == .notConnected }
            #expect(h.snapshot.sync.lastCompleteSyncAt == nil)
        }
        #expect(EngineSettings.lastIncompleteSummary(in: h.install.fakes.settings, root: h.install.rootID) == nil)
        #expect(EngineSettings.lastIncompleteReconciliation(in: h.install.fakes.settings, root: h.install.rootID) == nil)
    }

    /// 4.1.0 saves a later complete sync without clearing the incomplete one.
    @Test func anIncompleteResultOlderThanTheLastCompleteSyncIsIgnored() async throws {
        let stale = SyncCompletionSummary(completedAt: Self.at.addingTimeInterval(-100), added: 0, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 1)
        let h = try await RunHarness.make { install in
            EngineSettings.setLastSuccessfulSummary(try JSONEncoder().encode(Self.previous), in: install.fakes.settings, root: install.rootID)
            EngineSettings.setLastSuccessfulReconciliation(Self.at, in: install.fakes.settings, root: install.rootID)
            EngineSettings.setLastIncompleteSummary(try JSONEncoder().encode(stale), in: install.fakes.settings, root: install.rootID)
        }
        defer { h.remove() }
        await h.engine.restoreSyncResult()
        #expect(h.phase == .synced(Self.previous))
    }

}
