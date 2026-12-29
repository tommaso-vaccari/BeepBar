import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

private extension BeepbarEngine {
    func queueAgentNotices(_ count: Int) {
        for _ in 0..<count { enqueueAgentNotice(count: 2, file: "", course: nil) }
    }
}

extension RunHarness {
    var items: [EngineNotificationItem] { snapshot.notifications.items }
    var lastNotificationID: Int64 { snapshot.notifications.lastID }

    /// One manual run that installs `added` files.
    func manualRun(added: Int, ends count: Int) async {
        runner.script { _, _ in FakeSyncRunner.progress(added: added) }
        await runToEnd(ends: count)
    }

    /// A refused run holds the next tick back until it is due (#866): the tick here is later than that.
    func automaticRun(ends count: Int) async {
        if let held = schedule.heldUntil { install.fakes.clock.advance(by: max(0, held.timeIntervalSince(install.fakes.clock.now()))) }
        await tick()
        await untilRuns(count)
    }

    /// One manual run reporting a new revision of an excluded file: unlike the other items, these stay
    /// queued when a newer run starts, so several can be pending.
    func excludedRun(_ revision: Int, ends count: Int) async {
        let update = ExcludedUpdate(remoteID: "r\(revision)", courseID: 1, fileName: "a.pdf", revision: "1")
        runner.script { _, _ in FakeSyncRunner.progress(excluded: [update]) }
        await runToEnd(ends: count)
    }

    /// What the host does once it has shown everything: the announcements so far.
    func showAll() async -> [EngineNotificationKind] {
        let shown = items.map(\.kind)
        await run(.acknowledgeNotifications(upToID: lastNotificationID))
        return shown
    }
}

/// The `NOTIFICATIONS` model (#458, #462): what is queued, deduplicated and acknowledged. The queue is the
/// only way a notification leaves the engine; the host's delivery is not exercised here.
@Suite(.timeLimit(.minutes(1)))
struct EngineNotificationsTests {
    // MARK: Queueing

    @Test func aManualRunThatAddedFilesQueuesOneNotificationAndOneEvent() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.manualRun(added: 2, ends: 1)
        let item = try #require(h.items.first)
        #expect(h.items.count == 1 && item.id == 1 && h.lastNotificationID == 1)
        #expect(item.kind == .newMaterials && item.destination == .activity && item.actionIds == ["open"])
        #expect(item.title == BilingualText("Nuovi materiali disponibili", "New materials available"))
        #expect(item.body == SyncCopy.newMaterialsNotificationText(2))
        #expect(item.createdAt == h.fakes.clock.now())
        #expect(await h.eventCount(.notification) == 1, "one payload-free event for the run")
    }

    @Test func aRunWithNothingNewQueuesNothing() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.manualRun(added: 0, ends: 1)
        #expect(h.items.isEmpty && h.lastNotificationID == 0)
        #expect(await h.eventCount(.notification) == 0)
    }

    @Test func withTheSwitchOffNothingIsQueuedOrRecorded() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .notificationsEnabled(false)]))
        h.runner.script { _, _ in throw WeBeepAPIError.transport(503) }
        await h.automaticRun(ends: 1)
        #expect(h.items.isEmpty)
        #expect(h.fakes.settings.value(EngineSettings.Key.notificationDeduplicationPrefix + ".active.serviceUnavailable") == nil,
                "a condition from while off must still be announced once back on")
        await h.run(.updateSettings([.notificationsEnabled(true)]))
        await h.automaticRun(ends: 2)
        #expect(h.items.map(\.kind) == [.serviceUnavailable])
    }

    @Test func conflictsAreQueuedOncePerFingerprintAndAgainAfterTheyWereResolved() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in FakeSyncRunner.progress(conflicts: 2) }
        h.runner.setPending(.success(PendingChoiceCounts(conflicts: 2, remoteChanges: 0, conflictFingerprint: "a")))
        await h.automaticRun(ends: 1)
        #expect(h.items.map(\.kind) == [.conflicts] && h.items.first?.destination == .conflicts)
        #expect(h.items.first?.body == SyncCopy.conflictNotificationText(2))
        #expect(await h.showAll() == [.conflicts])
        await h.automaticRun(ends: 2)
        #expect(await h.showAll() == [], "the same conflicts within the cooldown are not announced again")
        h.runner.setPending(.success(PendingChoiceCounts(conflicts: 2, remoteChanges: 0, conflictFingerprint: "b")))
        await h.automaticRun(ends: 3)
        #expect(await h.showAll() == [.conflicts], "other conflicts are new")
        h.runner.setPending(.success(PendingChoiceCounts(conflicts: 0, remoteChanges: 0)))
        await h.automaticRun(ends: 4)
        h.runner.setPending(.success(PendingChoiceCounts(conflicts: 2, remoteChanges: 0, conflictFingerprint: "b")))
        await h.automaticRun(ends: 5)
        #expect(await h.showAll() == [.conflicts], "conflicts resolved and back are announced as new")
    }

    @Test func anAutomaticRunReportsFailuresAndNewMaterialsLike4_0() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 3, failures: 1) }
        await h.automaticRun(ends: 1)
        #expect(await h.showAll() == [.partialSync], "failures take the place of the new-materials notice")
        h.runner.script { _, _ in FakeSyncRunner.progress(updated: 2) }
        await h.automaticRun(ends: 2)
        #expect(h.items.map(\.kind) == [.newMaterials], "an automatic run counts installed files")
        #expect(h.items.last?.body == SyncCopy.newMaterialsNotificationText(2))
    }

    @Test func aFailureIsAnnouncedOnceUntilARunSucceeds() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in throw WeBeepAPIError.transport(503) }
        await h.automaticRun(ends: 1)
        #expect(h.items.first?.title == BilingualText("Piattaforma non disponibile", "Platform unavailable"))
        #expect(h.items.first?.destination == .home)
        #expect(await h.showAll() == [.serviceUnavailable])
        await h.automaticRun(ends: 2)
        #expect(await h.showAll() == [], "the same condition inside the cooldown is not repeated")
        h.runner.script { _, _ in FakeSyncRunner.progress() }
        await h.automaticRun(ends: 3)
        h.runner.script { _, _ in throw WeBeepAPIError.transport(503) }
        await h.automaticRun(ends: 4)
        #expect(await h.showAll() == [.serviceUnavailable], "a good run clears the record (4.0.x clearFailure)")
    }

    @Test func eachIssueHasItsOwnWords() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in throw WeBeepAPIError.invalidResponse }
        await h.automaticRun(ends: 1)
        #expect(h.items.first?.body == BilingualText("La piattaforma ha restituito una risposta inattesa. Apri BeepBar per i dettagli.", "The platform returned an unexpected response. Open BeepBar for details."))
        #expect(await h.showAll() == [.incompatibleResponse])
        h.runner.script { _, _ in throw WeBeepAPIError.invalidToken }
        await h.automaticRun(ends: 2)
        #expect(h.items.map(\.kind) == [.authenticationExpired])
        #expect(h.items.first?.body == BilingualText("Apri BeepBar e accedi di nuovo per riprendere la sincronizzazione.", "Open BeepBar and sign in again to resume syncing."))
    }

    /// The run's own course refresh is where an expiry is usually found: publishing it turns the
    /// schedule off, and that must not cancel the run before it tells the user (#823).
    @Test func anExpiryFoundByTheRunsOwnRefreshNotifies() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.install.api.answer(RunHarness.token, .failure(WeBeepAPIError.invalidToken))
        await h.automaticRun(ends: 1)
        #expect(h.snapshot.account.state == .expired)
        #expect(!h.snapshot.sync.schedule.isWanted)
        #expect(h.snapshot.sync.recentRuns.last?.outcome == .serviceFailure(.authenticationExpired))
        #expect(h.items.map(\.kind) == [.authenticationExpired])
    }

    @Test func aManualFailureAndAConnectionFailureQueueNothing() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in throw WeBeepAPIError.transport(503) }
        await h.runToEnd(ends: 1)
        h.runner.script { _, _ in throw WeBeepAPIError.network(.offline) }
        await h.automaticRun(ends: 2)
        #expect(h.items.isEmpty)
    }

    // MARK: Excluded updates (#410)

    @Test func anExcludedUpdateIsQueuedAndItsAcknowledgementRecordsIt() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let update = ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "a.pdf", revision: "2")
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [update]) }
        await h.runToEnd(ends: 1)
        let item = try #require(h.items.first)
        #expect(item.kind == .excludedUpdates && item.destination == .activity)
        #expect(item.body == BilingualText("«a.pdf» (escluso) è stato aggiornato su WeBeep", "“a.pdf” (excluded) was updated on WeBeep"))
        #expect(h.snapshot.sync.excludedUpdates == [update] && h.runner.acknowledged.isEmpty, "not recorded before the host accepted the notification")

        await h.run(.acknowledgeNotifications(upToID: item.id))
        #expect(h.runner.acknowledged == [[update]])
        #expect(h.snapshot.sync.excludedUpdates.isEmpty && h.items.isEmpty)
    }

    @Test func aFailedRecordingStopsTheAcknowledgementAtThatItem() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let update = ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "a.pdf", revision: "2")
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 1, excluded: [update]) }
        await h.runToEnd(ends: 1)  // id 1: new materials, id 2: the excluded update
        #expect(h.items.map(\.id) == [1, 2])

        h.runner.failAcknowledge(with: FakeSyncRunner.Injected())
        await h.run(.acknowledgeNotifications(upToID: 2))
        #expect(h.snapshot.lastRejection == .io)
        #expect(h.items.map(\.id) == [2], "the earlier item went; the failed one stays pending")

        await h.excludedRun(9, ends: 2)  // id 3
        await h.run(.acknowledgeNotifications(upToID: 3))
        #expect(h.items.map(\.id) == [2, 3], "the failed one and the later one stay pending")

        h.runner.failAcknowledge(with: nil)
        await h.run(.acknowledgeNotifications(upToID: 3))
        #expect(h.snapshot.lastRejection == nil && h.items.isEmpty)
        #expect(h.runner.acknowledged.first == [update], "recorded from the item's own payload")
        #expect(h.runner.acknowledged.count == 2)
    }

    @Test func aRunInProgressStopsTheAcknowledgementAtAnExcludedItem() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let update = ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "a.pdf", revision: "2")
        await h.manualRun(added: 1, ends: 1)
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [update]) }
        await h.runToEnd(ends: 2)
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.until { $0.sync.phase == .syncing }  // `runner.started` still holds the earlier runs
        #expect(h.engine.submit(.acknowledgeNotifications(upToID: 2)) == .ok)
        await h.untilRefused(.busy)
        #expect(h.items.map(\.id) == [2] && h.runner.acknowledged.isEmpty)
        gate.open()
        await h.untilRuns(3)
        await h.run(.acknowledgeNotifications(upToID: 2))
        #expect(h.items.isEmpty && h.snapshot.lastRejection == nil)
    }

    @Test func anItemReportedForAnotherFolderIsDroppedWithoutRecording() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let update = ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "a.pdf", revision: "2")
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [update]) }
        await h.runToEnd(ends: 1)
        // The folder the item was reported for is not the current one at the next launch.
        guard case .data(let data)? = h.fakes.settings.value(EngineSettings.Key.notificationQueue) else { Issue.record("no queue"); return }
        let edited = String(decoding: data, as: UTF8.self).replacingOccurrences(of: h.install.rootID.uuidString, with: UUID().uuidString)
        h.fakes.settings.set(.data(Data(edited.utf8)), for: EngineSettings.Key.notificationQueue)
        var platform = h.install.platform()
        let runner = h.runner
        platform.syncRunner = { _ in runner }
        let again = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        again.setObserver { recorder.record($0, $1) }
        await again.settleLaunch()
        #expect(again.snapshot().notifications.items.count == 1)
        #expect(again.submit(.acknowledgeNotifications(upToID: 1)) == .ok)
        while true {  // until the items are gone: one snapshot per check, so no publish is skipped
            let current = again.snapshot()
            if current.notifications.items.isEmpty { break }
            await recorder.waitForGeneration(current.generation + 1)
            if Task.isCancelled { break }
        }
        #expect(again.snapshot().notifications.items.isEmpty)
        #expect(h.runner.acknowledged.isEmpty, "recorded for a folder it was not reported for")
        again.requestShutdown()
    }

    // MARK: Lifecycle

    @Test func retiringTheAccountPurgesPendingItemsButNotTheIds() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.manualRun(added: 1, ends: 1)
        await h.manualRun(added: 1, ends: 2)
        await h.run(.signOut)
        #expect(h.items.isEmpty && h.lastNotificationID == 2)
        let relaunched = BeepbarEngine(config: EngineConfig(), platform: h.install.platform())
        #expect(relaunched.snapshot().notifications == NotificationsSnapshot(items: [], lastID: 2), "the purge is stored")
        relaunched.requestShutdown()
    }

    @Test func turningNotificationsOffPurgesPendingItems() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.manualRun(added: 1, ends: 1)
        #expect(h.items.count == 1)
        await h.run(.updateSettings([.notificationsEnabled(false)]))
        #expect(h.items.isEmpty && h.lastNotificationID == 1)
        await h.run(.updateSettings([.notificationsEnabled(true)]))
        await h.manualRun(added: 1, ends: 2)
        #expect(h.items.map(\.id) == [2], "ids stay monotonic across the purge")
    }

    // MARK: Superseded before being shown

    @Test func aNewerRunWithdrawsWhatWasNotShownAndKeepsExcludedUpdates() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        let update = ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "a.pdf", revision: "2")
        h.runner.script { _, _ in FakeSyncRunner.progress(failures: 1, excluded: [update]) }
        await h.automaticRun(ends: 1)
        #expect(h.items.map(\.kind) == [.partialSync, .excludedUpdates])
        h.runner.script { _, _ in FakeSyncRunner.progress(failures: 1) }
        await h.automaticRun(ends: 2)
        #expect(h.items.map(\.kind) == [.excludedUpdates, .partialSync], "the withdrawn failure was not recorded")
    }

    @Test func acknowledgingAWithdrawnItemRecordsItAsShown() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in FakeSyncRunner.progress(conflicts: 1) }
        h.runner.setPending(.success(PendingChoiceCounts(conflicts: 1, remoteChanges: 0, conflictFingerprint: "a")))
        await h.automaticRun(ends: 1)
        let shown = try #require(h.items.first).id
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress(conflicts: 1) }
        await h.tick()
        await h.until { $0.sync.isActive }
        #expect(h.items.isEmpty)
        await h.run(.acknowledgeNotifications(upToID: shown))
        gate.open()
        await h.untilRuns(2)
        #expect(h.items.isEmpty, "the host was already showing it")
    }

    private static func record(_ h: RunHarness, _ condition: String) -> SettingValue? {
        h.fakes.settings.value(EngineSettings.Key.notificationDeduplicationPrefix + ".active." + condition)
    }

    /// A failed automatic run that also reports an excluded update: one item of each sort, both recorded.
    private func queueFailureAndExcludedUpdate(_ h: RunHarness) async {
        await h.enableAutomaticSync()
        let update = ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "a.pdf", revision: "2")
        h.runner.script { _, _ in FakeSyncRunner.progress(failures: 1, excluded: [update]) }
        await h.automaticRun(ends: 1)
        #expect(h.items.map(\.kind) == [.partialSync, .excludedUpdates])
        #expect(Self.record(h, "partialSync") != nil && Self.record(h, "excludedUpdates") != nil)
    }

    private func expectWithdrawnAndAcknowledgeable(_ h: RunHarness) async {
        #expect(h.items.isEmpty && h.lastNotificationID == 2, "excluded updates go too")
        #expect(Self.record(h, "partialSync") == nil && Self.record(h, "excludedUpdates") == nil)
        #expect(h.engine.submit(.acknowledgeNotifications(upToID: 3)) == .invalidArgument)
        #expect(await h.run(.acknowledgeNotifications(upToID: 2)) == .ok)
        #expect(h.snapshot.lastRejection == nil && h.runner.acknowledged.isEmpty)
    }

    @Test func aFolderChangeWithdrawsEverythingAndForgetsIt() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        await queueFailureAndExcludedUpdate(h)
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("EngineNotifications-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        #expect(h.engine.submit(.setRoot(other.path)) == .ok)
        await h.until { $0.settings.rootPath == other.path && $0.notifications.items.isEmpty }
        await expectWithdrawnAndAcknowledgeable(h)
    }

    /// Through the settings write itself: `.updateSettings` refuses another site while an account is
    /// stored, and retiring the account purges the queue first.
    @Test func aSiteChangeWithdrawsEverythingAndForgetsIt() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await queueFailureAndExcludedUpdate(h)
        #expect(await h.engine.updateSettings([.moodleSite("unipd-law")]))
        await h.run(.wait(until: .distantPast))  // publishes
        await expectWithdrawnAndAcknowledgeable(h)
    }

    /// Only what tells how a sync ended goes out of date: these are announced once and would not come back.
    @Test func aNewerRunKeepsRecordingsAndAgentNoticesAndAFolderChangeKeepsRecordings() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        _ = await h.engine.notifyRecordings(.newRecordings, count: 2)
        _ = await h.engine.notifyRecordings(.recordingsSignInExpired)
        await h.engine.enqueueAgentNotice(count: 1, file: "a.pdf", course: nil)
        await h.manualRun(added: 1, ends: 1)
        await h.manualRun(added: 0, ends: 2)
        #expect(h.items.map(\.kind) == [.newRecordings, .recordingsSignInExpired, .agentKeptBoth])

        let other = FileManager.default.temporaryDirectory.appendingPathComponent("EngineNotifications-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        #expect(h.engine.submit(.setRoot(other.path)) == .ok)
        await h.until { $0.settings.rootPath == other.path && $0.notifications.items.count < 3 }
        #expect(h.items.map(\.kind) == [.newRecordings, .recordingsSignInExpired])
    }

    /// No stored site means Polimi: naming it is not another site.
    @Test func namingTheDefaultSiteKeepsThePendingItems() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await queueFailureAndExcludedUpdate(h)
        let queued = h.items
        #expect(h.snapshot.settings.moodleSite == nil)
        #expect(await h.engine.updateSettings([.moodleSite("polimi")]))
        await h.run(.wait(until: .distantPast))  // publishes
        #expect(h.items == queued)
    }

    // MARK: Acknowledgement (#462)

    @Test func twoItemsSurviveOneCoalescedEventAndAcknowledgingOneLeavesTheOther() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.excludedRun(1, ends: 1)
        await h.excludedRun(2, ends: 2)
        #expect(h.items.map(\.id) == [1, 2])
        // Repeat reads return the same items: a read never consumes.
        #expect(h.engine.snapshot().notifications == h.engine.snapshot().notifications)
        await h.run(.acknowledgeNotifications(upToID: 1))
        #expect(h.items.map(\.id) == [2])
        await h.run(.acknowledgeNotifications(upToID: 1))
        #expect(h.items.map(\.id) == [2], "the acknowledgement is idempotent")
        #expect(await h.eventCount(.notification) == 2, "an acknowledgement announces nothing")
    }

    @Test func theAcknowledgementIdRules() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        #expect(h.engine.submit(.acknowledgeNotifications(upToID: -1)) == .invalidArgument)
        #expect(h.engine.submit(.acknowledgeNotifications(upToID: 1)) == .invalidArgument, "nothing was ever published")
        #expect(await h.run(.acknowledgeNotifications(upToID: 0)) == .ok, "0 is a no-op that is accepted")
        await h.excludedRun(1, ends: 1)
        await h.excludedRun(2, ends: 2)
        let generation = h.snapshot.generation
        #expect(h.engine.submit(.acknowledgeNotifications(upToID: 3)) == .invalidArgument, "above the highest published id")
        await h.run(.acknowledgeNotifications(upToID: 0))
        #expect(h.items.map(\.id) == [1, 2] && h.snapshot.generation > generation && h.snapshot.lastRejection == nil)
        #expect(await h.run(.acknowledgeNotifications(upToID: 2)) == .ok)
        #expect(h.items.isEmpty && h.lastNotificationID == 2, "ids are never reused")
        await h.manualRun(added: 1, ends: 3)
        #expect(h.items.map(\.id) == [3])
    }

    @Test func anIdThatIsNotPendingAcknowledgesOnlyWhatIsAtOrBelowIt() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        for n in 1...3 { await h.excludedRun(n, ends: n) }
        await h.run(.acknowledgeNotifications(upToID: 1))
        await h.run(.acknowledgeNotifications(upToID: 1))
        #expect(h.items.map(\.id) == [2, 3])
        #expect(h.engine.submit(.acknowledgeNotifications(upToID: 3)) == .ok, "an already acknowledged id is accepted")
    }

    @Test func atMostAHundredStayPendingAndTheOldestIsDropped() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        // The queue is filled on the actor and one run goes past the cap. With one run per item the test took
        // 50 s of its 60 s limit on a Windows CI runner, and once over it (#770).
        await h.engine.queueAgentNotices(104)
        await h.excludedRun(105, ends: 1)
        #expect(h.items.count == BeepbarEngine.notificationCap && h.items.first?.id == 6 && h.items.last?.id == 105)
        #expect(h.lastNotificationID == 105)
        #expect(h.fakes.log.entries.contains { $0.0 == .warning && $0.1.contains("dropped at the cap") })
        await h.run(.acknowledgeNotifications(upToID: 3))
        #expect(h.items.count == 100, "an id dropped by the cap acknowledges nothing")
        #expect(h.engine.submit(.acknowledgeNotifications(upToID: 106)) == .invalidArgument)
        await h.run(.acknowledgeNotifications(upToID: 105))
        #expect(h.items.isEmpty)
    }

    @Test func pendingItemsAndTheLastIdSurviveARestart() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.excludedRun(1, ends: 1)
        await h.excludedRun(2, ends: 2)
        await h.run(.acknowledgeNotifications(upToID: 1))
        let before = h.items
        let again = BeepbarEngine(config: EngineConfig(), platform: h.install.platform())
        #expect(again.snapshot().notifications.items == before && again.snapshot().notifications.lastID == 2)
        await h.run(.acknowledgeNotifications(upToID: 2))
        let relaunched = BeepbarEngine(config: EngineConfig(), platform: h.install.platform())
        #expect(relaunched.snapshot().notifications.items.isEmpty && relaunched.snapshot().notifications.lastID == 2, "an acknowledged id is not reused")
        again.requestShutdown()
        relaunched.requestShutdown()
    }

    @Test func aCorruptQueueReadsAsEmpty() throws {
        let fakes = FakePlatform()
        fakes.settings.set(.data(Data("not json".utf8)), for: EngineSettings.Key.notificationQueue)
        #expect(BeepbarEngine.loadNotifications(from: fakes.settings) == NotificationsSnapshot())
    }

    @Test func aSignInThatCompletesDuringAnAcknowledgementLeavesTheOldItemsAlone() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let first = ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "a.pdf", revision: "2")
        let second = ExcludedUpdate(remoteID: "r2", courseID: 1, fileName: "b.pdf", revision: "3")
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [first]) }
        await h.runToEnd(ends: 1)
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [second]) }
        await h.runToEnd(ends: 2)
        #expect(h.items.map(\.id) == [1, 2])

        // A sign-in is validating (held), then the acknowledgement starts and waits in its first recording.
        let epoch = h.snapshot.account.accountEpoch
        h.fakes.validator.answer("NEW", .success(FakeAccountValidator.info(userID: 1)), hold: true)
        let callback = try #require(URL(string: "moodlemobile://token=" + Data("site:::NEW".utf8).base64EncodedString()))
        #expect(h.engine.submit(.completeLogin(callbackURL: callback, cookies: [])) == .ok)
        for await started in h.fakes.validator.started where started == "NEW" { break }
        let gate = PlainGate()
        h.runner.holdAcknowledge(gate)
        let before = h.snapshot.generation
        #expect(h.engine.submit(.acknowledgeNotifications(upToID: 2)) == .ok)
        for await _ in h.runner.acknowledgeHeld { break }
        h.fakes.validator.release("NEW")
        await h.until { $0.account.accountEpoch > epoch }
        #expect(h.items.isEmpty, "the new account starts with no pending items")
        // Commands run in order: once this wait has run, the acknowledgement has ended. Any other publish
        // (the sign-in's own reads) could come before that.
        let waits = h.snapshot.waitsCompleted
        #expect(h.engine.submit(.wait(until: .distantPast)) == .ok)
        gate.open()
        await h.until { $0.waitsCompleted > waits }
        #expect(h.snapshot.generation > before)
        #expect(h.runner.acknowledged == [[first]], "the second old item was recorded under the new account")
    }

    @Test func aRestartWithNoAccountDropsPendingItemsAndKeepsTheIds() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.manualRun(added: 1, ends: 1)
        #expect(h.items.count == 1)
        try h.fakes.credentials.delete()
        // Both engines share the settings: the first one must have stopped writing before the count.
        h.engine.requestShutdown()
        await h.until { $0.isShutDown }
        let writes = h.fakes.settings.writes.count
        let again = BeepbarEngine(config: EngineConfig(), platform: h.install.platform())
        #expect(again.snapshot().account.state == .notConnected)
        #expect(again.snapshot().notifications == NotificationsSnapshot(items: [], lastID: 1))
        // The second engine's launch task writes on its own: counted before it ends, the result depends on
        // how far it got (#923). The account is gone, so it removes its saved result and queued items, once.
        await again.settleLaunch()
        let retired = [h.summaryKey, h.timeKey, EngineSettings.Key.savedResultRoots, EngineSettings.Key.notificationQueue]
        #expect(h.fakes.settings.writes.dropFirst(writes).sorted() == retired.sorted(), "no extra I/O at launch")
        again.requestShutdown()
    }

    // MARK: Deduplication store (moved from NotificationDeduplicationStoreTests; the originals stay)

    @Test func theCooldownPersistsAcrossInstancesAndConditionsAreSeparate() {
        let settings = FakeSettingsStore()
        let prefix = "test"
        let now = Date(timeIntervalSince1970: 100_000)
        let first = SettingsDeduplicationStore(settings: settings, prefix: prefix)
        #expect(first.shouldNotify(condition: "service", fingerprint: "service", now: now))
        #expect(first.shouldNotify(condition: "auth", fingerprint: "auth", now: now))

        let relaunched = SettingsDeduplicationStore(settings: settings, prefix: prefix)
        #expect(!relaunched.shouldNotify(condition: "service", fingerprint: "service", now: now.addingTimeInterval(60)))
        #expect(!relaunched.shouldNotify(condition: "auth", fingerprint: "auth", now: now.addingTimeInterval(60)))
    }

    @Test func aChangedFingerprintAndAResolvedConditionNotifyAgain() {
        let store = SettingsDeduplicationStore(settings: FakeSettingsStore(), prefix: "test")
        let now = Date(timeIntervalSince1970: 100_000)
        #expect(store.shouldNotify(condition: "conflicts", fingerprint: "a:1", now: now))
        #expect(store.shouldNotify(condition: "conflicts", fingerprint: "a:2", now: now.addingTimeInterval(1)))
        store.resolve(condition: "conflicts")
        #expect(store.shouldNotify(condition: "conflicts", fingerprint: "a:2", now: now.addingTimeInterval(2)))
    }

    @Test func theCooldownEndsAfterADay() {
        let store = SettingsDeduplicationStore(settings: FakeSettingsStore(), prefix: "test")
        let now = Date(timeIntervalSince1970: 100_000)
        #expect(store.shouldNotify(condition: "c", fingerprint: "f", now: now))
        #expect(!store.shouldNotify(condition: "c", fingerprint: "f", now: now.addingTimeInterval(86_399)))
        #expect(store.shouldNotify(condition: "c", fingerprint: "f", now: now.addingTimeInterval(86_400)))
    }

    @Test func theStoredFormatIsTheCoreStores() {
        let suite = "EngineNotificationDedupTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = FakeSettingsStore()
        let now = Date(timeIntervalSince1970: 100_000)
        let core = NotificationDeduplicationStore(defaults: defaults, prefix: "p")
        let engine = SettingsDeduplicationStore(settings: settings, prefix: "p")
        #expect(core.shouldNotify(condition: "c", fingerprint: "f", now: now) == engine.shouldNotify(condition: "c", fingerprint: "f", now: now))
        #expect(settings.value("p.active.c") == .string(defaults.string(forKey: "p.active.c") ?? "?"))
        #expect(settings.value("p.date.c") == .double(defaults.double(forKey: "p.date.c")))
        // A record 4.0.x wrote is honoured by the engine: copy the Core store's values and the engine says no.
        let fromCore = FakeSettingsStore()
        fromCore.set(.string(defaults.string(forKey: "p.active.c") ?? ""), for: "p.active.c")
        fromCore.set(.double(defaults.double(forKey: "p.date.c")), for: "p.date.c")
        let reading = SettingsDeduplicationStore(settings: fromCore, prefix: "p")
        #expect(!reading.shouldNotify(condition: "c", fingerprint: "f", now: now.addingTimeInterval(5)), "the engine ignored a record 4.0.x wrote")
        #expect(!core.shouldNotify(condition: "c", fingerprint: "f", now: now.addingTimeInterval(5)))
        core.resolve(condition: "c")
        engine.resolve(condition: "c")
        #expect(settings.value("p.active.c") == nil && defaults.string(forKey: "p.active.c") == nil)
        #expect(EngineSettings.Key.notificationDeduplicationPrefix == "io.github.tvaccari.beepbar.notification.v2")
    }
}
