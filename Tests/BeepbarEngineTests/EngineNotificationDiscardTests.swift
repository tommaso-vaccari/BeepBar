import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// `.discardNotification`: an item the host could not show leaves the queue without recording anything.
@Suite(.timeLimit(.minutes(1)))
struct EngineNotificationDiscardTests {
    private static let update = ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "a.pdf", revision: "2")

    @Test func aDiscardedItemLeavesTheQueueForGoodAndKeepsItsIdTaken() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.manualRun(added: 1, ends: 1)
        await h.manualRun(added: 1, ends: 2)
        await h.run(.discardNotification(id: 1))
        #expect(h.items.map(\.id) == [2] && h.lastNotificationID == 2)
        await h.run(.discardNotification(id: 1))
        #expect(h.items.map(\.id) == [2] && h.snapshot.lastRejection == nil, "idempotent")
        #expect(h.engine.submit(.discardNotification(id: 0)) == .invalidArgument)
        #expect(h.engine.submit(.discardNotification(id: 3)) == .invalidArgument)
        let again = BeepbarEngine(config: EngineConfig(), platform: h.install.platform())
        #expect(again.snapshot().notifications.items.map(\.id) == [2] && again.snapshot().notifications.lastID == 2)
        again.requestShutdown()
    }

    @Test func aDiscardedExcludedUpdateIsNotRecordedAndIsNotQueuedAgainThisSession() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let update = Self.update
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [update]) }
        await h.runToEnd(ends: 1)
        await h.run(.discardNotification(id: try #require(h.items.first).id))
        #expect(h.items.isEmpty && h.runner.acknowledged.isEmpty)
        #expect(h.snapshot.sync.excludedUpdates == [update], "it stays for the course page")

        await h.runToEnd(ends: 2)
        #expect(h.items.isEmpty && h.lastNotificationID == 1, "the same revision is not queued again")
        #expect(h.snapshot.sync.excludedUpdates == [update])

        let newer = ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "a.pdf", revision: "3")
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [newer]) }
        await h.runToEnd(ends: 3)
        #expect(h.items.count == 1 && h.lastNotificationID == 2, "another revision is new")
    }

    @Test func aPendingExcludedUpdateIsNotQueuedTwice() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let update = Self.update
        let other = ExcludedUpdate(remoteID: "r2", courseID: 1, fileName: "b.pdf", revision: "1")
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [update]) }
        await h.runToEnd(ends: 1)
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [update, other]) }
        await h.runToEnd(ends: 2)
        #expect(h.items.map(\.excluded) == [[update], [other]])
    }

    @Test func aDiscardedFailureIsAnnouncedAgainByTheNextRun() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in throw WeBeepAPIError.transport(503) }
        await h.automaticRun(ends: 1)
        await h.run(.discardNotification(id: try #require(h.items.first).id))
        #expect(h.items.isEmpty)
        await h.automaticRun(ends: 2)
        #expect(h.items.map(\.kind) == [.serviceUnavailable])
    }

    @Test func discardedConflictsAreAnnouncedAgain() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in FakeSyncRunner.progress(conflicts: 1) }
        h.runner.setPending(.success(PendingChoiceCounts(conflicts: 1, remoteChanges: 0, conflictFingerprint: "a")))
        await h.automaticRun(ends: 1)
        await h.run(.discardNotification(id: try #require(h.items.first).id))
        await h.automaticRun(ends: 2)
        #expect(h.items.map(\.kind) == [.conflicts])
    }

    @Test func conflictsPurgedUnshownByTheSwitchAreAnnouncedAgain() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in FakeSyncRunner.progress(conflicts: 1) }
        h.runner.setPending(.success(PendingChoiceCounts(conflicts: 1, remoteChanges: 0, conflictFingerprint: "a")))
        await h.automaticRun(ends: 1)
        await h.run(.updateSettings([.notificationsEnabled(false)]))
        #expect(h.items.isEmpty)
        await h.run(.updateSettings([.notificationsEnabled(true)]))
        await h.automaticRun(ends: 2)
        #expect(h.items.map(\.kind) == [.conflicts])
    }
}
