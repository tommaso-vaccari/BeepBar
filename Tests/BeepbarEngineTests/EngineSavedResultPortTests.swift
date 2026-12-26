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
}
