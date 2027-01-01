@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing
import os
@testable import BeepbarApp

/// The queue the engine fills and the app empties: a shown item is acknowledged, one macOS did not
/// take is discarded (#410), and quitting halfway neither loses nor repeats more than the one in flight.
@MainActor struct NotificationDeliveryTests {
    private static let update = ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "a.pdf", revision: "2")

    @Test(.timeLimit(.minutes(1))) func aShownNotificationIsAcknowledged() async throws {
        let h = try await DeliveryHarness.make()
        defer { h.remove() }
        h.runner.set(added: 1, excluded: [Self.update])
        await h.sync()
        #expect(h.center.sent.count == 2)
        #expect(h.pending.isEmpty)
        #expect(h.runner.acknowledged == [[Self.update]])
    }

    /// The notice an agent's keep-both owes the user in place of a confirmation (#603).
    @Test(.timeLimit(.minutes(1))) func anAgentsKeepBothNoticeReachesMacOS() async throws {
        let h = try await DeliveryHarness.make()
        defer { h.remove() }
        await h.controller.engineHostForTesting.engine.raiseKeepBothNotice()
        await h.controller.engineHostForTesting.settle()
        await h.controller.waitForNotificationDeliveryForTesting()
        #expect(h.center.sent.count == 1 && h.center.sent.first?.hasPrefix("beepbar-agent-kept-both-") == true)
        #expect(h.pending.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aRefusedNotificationIsDiscardedAndRecordsNothing() async throws {
        let h = try await DeliveryHarness.make()
        defer { h.remove() }
        h.center.refuse(prefix: "beepbar-")
        h.runner.set(added: 1, excluded: [Self.update])
        await h.sync()
        #expect(h.pending.isEmpty && h.runner.acknowledged.isEmpty)
        #expect(h.controller.courseMaterialsUpdates == [Self.update], "still on the course page")
        await h.sync()
        #expect(h.center.attempted.filter { $0.hasPrefix("beepbar-excluded-updates") }.count == 1, "not queued again this session")
    }

    @Test(.timeLimit(.minutes(1))) func aRefusedItemDoesNotHoldBackTheOthers() async throws {
        let h = try await DeliveryHarness.make()
        defer { h.remove() }
        h.center.refuse(prefix: "beepbar-new-files")
        h.runner.set(added: 1, excluded: [Self.update])
        await h.sync()
        #expect(h.center.sent.count == 1 && h.center.sent.first?.hasPrefix("beepbar-excluded-updates") == true)
        #expect(h.pending.isEmpty && h.runner.acknowledged == [[Self.update]])
    }

    @Test(.timeLimit(.minutes(1))) func nothingOldAppearsWhenNotificationsAreAllowedLater() async throws {
        let h = try await DeliveryHarness.make()
        defer { h.remove() }
        h.center.refuse(prefix: "beepbar-")
        for _ in 1...3 {
            h.runner.set(added: 1)
            await h.sync()
        }
        h.center.refuse(prefix: nil)
        h.runner.set(added: 0)
        await h.sync()
        #expect(h.center.sent.isEmpty && h.pending.isEmpty)
    }

    /// The account goes while macOS is being asked for the permission: its announcement goes with it.
    @Test(.timeLimit(.minutes(1))) func aPendingAnnouncementDiesWithTheAccount() async throws {
        let h = try await DeliveryHarness.make()
        defer { h.remove() }
        let engine = h.controller.engineHostForTesting
        let asked = OSAllocatedUnfairLock(initialState: false)
        h.center.beforeAnswering { [controller = h.controller] in
            // Not the read a run makes as it starts, with nothing queued yet: only the delivery's.
            guard !engine.engine.snapshot().notifications.items.isEmpty, !asked.withLock({ $0 }) else { return }
            // The engine refuses a sign-out while the run that queued the notice is still active.
            await controller.waitForSyncForTesting()
            asked.withLock { $0 = true }
            _ = engine.submit(.signOut)
            await engine.settle()
        }
        h.runner.set(added: 1)
        await h.sync()
        #expect(h.center.attempted.isEmpty && h.pending.isEmpty)
        #expect(asked.withLock { $0 }, "the account went during the permission read")
    }

    @Test(.timeLimit(.minutes(1))) func quittingDuringASendKeepsWhatWasNotShown() async throws {
        let h = try await DeliveryHarness.make()
        defer { h.remove() }
        h.center.hold()
        h.runner.set(added: 1, excluded: [Self.update])
        h.controller.synchronizeNow()
        await h.controller.waitForSyncForTesting()
        await h.center.waitForSend()
        let quit = h.controller.prepareForTermination()
        await quit?.value
        h.center.release()
        await h.controller.waitForNotificationDeliveryForTesting()
        #expect(h.center.attempted.count == 1, "nothing else is shown while quitting")
        #expect(h.pending.count == 2, "the one in flight may repeat; the other is not lost")
        #expect(h.runner.acknowledged.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func theExcludedRowIsAcknowledgedOnceShownAndNotDuringARun() async throws {
        let h = try await DeliveryHarness.make()
        defer { h.remove() }
        h.center.refuse(prefix: "beepbar-")
        h.runner.set(added: 0, excluded: [Self.update])
        await h.sync()
        #expect(h.runner.acknowledged.isEmpty, "a refused notification records nothing")

        h.runner.hold()
        h.controller.synchronizeNow()
        await h.runner.waitForStart()
        h.controller.acknowledgeShownExcludedUpdates(courseID: 1)
        await h.controller.engineHostForTesting.settle()
        #expect(h.runner.acknowledged.isEmpty, "refused during a run")
        h.runner.release()
        await h.controller.waitForSyncForTesting()

        h.controller.acknowledgeShownExcludedUpdates(courseID: 1)
        await h.controller.engineHostForTesting.settle()
        #expect(h.runner.acknowledged == [[Self.update]])
    }
}

extension BeepbarEngine {
    fileprivate func raiseKeepBothNotice() {
        enqueueAgentNotice(count: 1, file: "a.pdf", course: "A")
        publish([.notification], rejection: nil)
    }
}

/// Alerts belong to the account they were sent for (#1046): they go with it, and a click on one that stayed
/// opens nothing.
@MainActor struct NotificationOwnershipTests {
    /// Nothing that says who or where, and another scope for the next account.
    @Test(.timeLimit(.minutes(1))) func anIdentifierCarriesOnlyARandomScope() async throws {
        let h = try await AccountHarness.make()
        await h.announce()
        let sent = try #require(h.center.sent.first)
        #expect(sent.wholeMatch(of: /beepbar-new-recordings@[0-9A-F-]{36}/) != nil)
        await h.signIn(8)
        await h.announce()
        #expect(h.center.sent.count == 2 && h.center.sent[1] != sent)
    }

    @Test(.timeLimit(.minutes(1))) func aSignOutTakesOnlyTheAccountsAlerts() async throws {
        let h = try await AccountHarness.make()
        await h.announce()
        // The second is what 4.0.x sent: whoever it was for, they are gone too.
        h.center.put("beepbar-study-timer-1", "beepbar-new-files-3", "beepbar-from-the-future", "other")
        let old = try #require(h.center.sent.first)
        await h.controller.signOut()
        await h.controller.waitForNotificationWithdrawalForTesting()
        #expect(h.center.delivered == ["beepbar-study-timer-1", "beepbar-from-the-future", "other"])
        #expect(await h.tap(old, "beepbar-study-timer-1", "beepbar-new-files-3") == ["beepbar-study-timer-1"])
    }

    /// Both accounts have course 1, and the alert about it has the same fixed name.
    @Test(.timeLimit(.minutes(1))) func anotherAccountsAlertsAreNotTheOldOnes() async throws {
        let h = try await AccountHarness.make()
        await h.announce()
        await h.signIn(8)
        await h.announce()
        #expect(h.center.delivered == [h.center.sent[1]])
        #expect(await h.tap(h.center.sent[0], h.center.sent[1]) == [h.center.sent[1]])
    }

    @Test(.timeLimit(.minutes(1))) func comingBackDoesNotReviveTheFirstStay() async throws {
        let h = try await AccountHarness.make()
        await h.announce()
        await h.signIn(8)
        await h.signIn(7)
        #expect(h.center.delivered.isEmpty)
        await h.announce()
        #expect(await h.tap(h.center.sent[0], h.center.sent[1]) == [h.center.sent[1]])
    }

    /// An expired sign-in renewed by the same person is not another account (as on Windows, #909).
    @Test(.timeLimit(.minutes(1))) func theSamePersonSigningInAgainKeepsTheirAlerts() async throws {
        let h = try await AccountHarness.make()
        await h.announce()
        await h.controller.sendForTesting(.expireCredential(epoch: h.controller.engineAccountEpochForTesting))
        await h.signIn(7)
        #expect(h.center.delivered == h.center.sent && h.center.sent.count == 1)
        #expect(await h.tap(h.center.sent[0]) == h.center.sent)
    }

    @Test(.timeLimit(.minutes(1))) func anAccountGoneBeforeThePermissionAnswerSendsNothing() async throws {
        let h = try await AccountHarness.make()
        let switched = OSAllocatedUnfairLock(initialState: false)
        h.center.beforeAnswering {
            guard !switched.withLock({ let was = $0; $0 = true; return was }) else { return }
            await h.signInOnly(8)
        }
        await h.announce()
        #expect(switched.withLock { $0 })
        #expect(h.center.attempted.isEmpty && h.center.delivered.isEmpty && h.pending.isEmpty)
        await h.announce()
        #expect(h.center.delivered == h.center.sent && h.center.sent.count == 1)
    }

    /// The withdrawal looks while macOS is still taking the alert, so it finds nothing.
    @Test(.timeLimit(.minutes(1))) func anAlertThatLandsAfterTheWithdrawalIsTakenBack() async throws {
        let h = try await AccountHarness.make()
        h.center.hold()
        await h.queue()
        await h.center.waitForSend()
        await h.signIn(8)
        // The next account's first notification waits behind the old one's.
        await h.queue()
        #expect(h.center.delivered.isEmpty && h.pending.count == 1)
        h.center.release()
        await h.controller.waitForNotificationDeliveryForTesting()
        #expect(h.center.attempted.count == 2, "each is sent once")
        #expect(h.center.delivered == [h.center.sent[1]])
        #expect(h.pending.isEmpty)
        #expect(await h.tap(h.center.sent[0], h.center.sent[1]) == [h.center.sent[1]])
    }

    /// The click is checked when it is carried out, not when macOS reports it.
    @Test(.timeLimit(.minutes(1))) func anAccountGoneBetweenTheClickAndItsPageOpensNothing() async throws {
        let h = try await AccountHarness.make()
        await h.announce()
        // Only the engine has the new account: the app has not been told yet.
        _ = await h.controller.signInEngineOnlyForTesting(h.callback(8))
        #expect(await h.tap(h.center.sent[0]).isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func withoutPermissionNothingIsSentOrKept() async throws {
        let h = try await AccountHarness.make()
        h.center.deny()
        await h.announce()
        await h.signIn(8)
        #expect(h.center.attempted.isEmpty && h.pending.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aRelaunchKeepsTheAccountsAlertsAndTheirClicks() async throws {
        let h = try await AccountHarness.make()
        await h.announce()
        let stale = "beepbar-conflicts@\(UUID().uuidString)"
        h.center.put(stale, "beepbar-study-timer-1")
        let next = await h.relaunched()
        #expect(next.center.delivered == [h.center.sent[0], "beepbar-study-timer-1"], "one that a quit left behind goes")
        #expect(await next.tap(h.center.sent[0], stale) == [h.center.sent[0]])
        #expect(h.center.attempted.count == 1, "nothing is shown again")
    }

    /// The token went while BeepBar was closed, or the quit came before the withdrawal.
    @Test(.timeLimit(.minutes(1))) func aRelaunchWithoutTheAccountTakesItsAlerts() async throws {
        let h = try await AccountHarness.make()
        await h.announce()
        h.center.put("beepbar-new-files-3")
        h.token.withLock { $0 = nil }
        let next = await h.relaunched()
        #expect(next.center.delivered.isEmpty)
        #expect(await next.tap(h.center.sent[0]).isEmpty)
    }

    /// What waits for a token that cannot be read is sent once it can, without another sync, and only to the
    /// person it was queued for: Moodle may say that the token is somebody else's.
    @Test(.timeLimit(.minutes(1)), arguments: [7, 8]) func whatWaitedForTheTokenIsSentOnceItIsRead(userID: Int) async throws {
        let h = try await AccountHarness.make()
        await h.announce()
        let stored = h.token.withLock { $0 }
        h.token.withLock { $0 = AccountHarness.unreadable }
        let next = try await h.launchedAsTheApp()
        defer { next.remove() }
        await next.announce()
        #expect(next.controller.credentialUnreadable && next.pending.count == 1)
        #expect(h.center.attempted.count == 1 && h.center.delivered == h.center.sent, "nothing is sent or withdrawn meanwhile")

        h.token.withLock { $0 = userID == 7 ? stored : AccountHarness.newToken(userID) }
        await next.controller.validateConnection()?.value
        await next.controller.settleCoursesForTesting()
        await next.controller.waitForNotificationDeliveryForTesting()
        await next.controller.waitForNotificationWithdrawalForTesting()
        #expect(next.controller.hasStoredCredential && next.pending.isEmpty)
        #expect(h.center.attempted.count == (userID == 7 ? 2 : 1))
        #expect(h.center.delivered == (userID == 7 ? [h.center.sent[0]] : []), "the same name and scope: it replaces the first")
    }

    /// The first launch after the update: the old alerts stay, as they are probably this person's, but
    /// they do not say so. The next one of the same name takes the place of the old.
    @Test(.timeLimit(.minutes(1))) func alertsOfAnOlderVersionStayButOpenNothing() async throws {
        let h = try await AccountHarness.make()
        h.defaults.removeObject(forKey: NotificationOwnership.key)
        h.center.put("beepbar-new-recordings", "beepbar-conflicts")
        let next = await h.relaunched()
        #expect(next.center.delivered == ["beepbar-new-recordings", "beepbar-conflicts"])
        #expect(await next.tap("beepbar-new-recordings", "beepbar-conflicts").isEmpty)
        await next.announce()
        #expect(next.center.delivered == ["beepbar-conflicts", next.center.sent[0]])
    }

    /// macOS gets one answer to every click, whatever it opens.
    @Test func everyClickIsAnsweredOnce() {
        let responder = NotificationResponder(accepts: { _ in false }, open: { _ in })
        for (isDefaultAction, identifier) in [(true, "beepbar-conflicts"), (false, "beepbar-conflicts"), (true, "")] {
            var answers = 0
            responder.respond(isDefaultAction: isDefaultAction, identifier: identifier, userInfo: [:]) { answers += 1 }
            #expect(answers == 1)
        }
    }

    // MARK: The scope alone

    private func account(_ userID: Int?, signedIn: Bool = true, epoch: UInt64, unreadable: Bool = false) -> AccountSnapshot {
        AccountSnapshot(state: signedIn ? .connected : .notConnected, feedback: nil, isAuthenticating: false, userID: userID, accountEpoch: epoch, credentialUnreadable: unreadable)
    }

    /// Two changes can pass between two looks: the same person at the end proves nothing.
    @Test func changesThatNobodySawStillEndTheScope() {
        let ownership = NotificationOwnership(defaults: MemoryCountingDefaults.isolated())
        let first = ownership.update(account(7, epoch: 0), siteID: "a")
        #expect(ownership.update(account(7, epoch: 1), siteID: "a") == first)
        #expect(ownership.update(account(7, epoch: 3), siteID: "a") != first)
    }

    /// The same user id at another university is another person.
    @Test func anotherUniversityIsAnotherOwner() {
        let defaults = MemoryCountingDefaults.isolated()
        let first = NotificationOwnership(defaults: defaults).update(account(7, epoch: 0), siteID: "a")
        let relaunched = NotificationOwnership(defaults: defaults)
        var changes: [NotificationOwnership.Change] = []
        relaunched.onChange = { changes.append($0) }
        #expect(relaunched.update(account(7, epoch: 0), siteID: "b") != first)
        #expect(changes == [.previousAccountGone])
    }

    /// A token that cannot be read is neither gone nor known: nothing is withdrawn or proven until it is.
    @Test func anUnreadableTokenDecidesNothing() {
        let defaults = MemoryCountingDefaults.isolated()
        let first = NotificationOwnership(defaults: defaults).update(account(7, epoch: 0), siteID: "a")
        let relaunched = NotificationOwnership(defaults: defaults)
        var changes: [NotificationOwnership.Change] = []
        relaunched.onChange = { changes.append($0) }
        #expect(relaunched.update(account(nil, signedIn: false, epoch: 0, unreadable: true), siteID: "a") == nil)
        #expect(changes.isEmpty)
        #expect(relaunched.update(account(7, epoch: 0), siteID: "a") == first)
    }

    /// Moodle names the account after its first alerts; who it is stays on disk only while it is signed in.
    @Test func anAccountNamedLaterKeepsItsScopeUntilTheSignOut() {
        let defaults = MemoryCountingDefaults.isolated()
        let ownership = NotificationOwnership(defaults: defaults)
        let first = ownership.update(account(nil, epoch: 0), siteID: "a")
        #expect(first != nil && ownership.update(account(7, epoch: 0), siteID: "a") == first)
        #expect(NotificationOwnership(defaults: defaults).update(account(7, epoch: 0), siteID: "a") == first)
        #expect(ownership.update(account(nil, signedIn: false, epoch: 1), siteID: "a") == nil)
        #expect(defaults.object(forKey: NotificationOwnership.key) == nil)
    }
}

extension BeepbarEngine {
    fileprivate func queueNewRecordings() { publish(notifyRecordings(.newRecordings), rejection: nil) }
}

/// A signed-in app whose account changes, over what survives a relaunch: the preferences, the token and
/// Notification Centre.
@MainActor private struct AccountHarness {
    let defaults: MemoryCountingDefaults
    let token: OSAllocatedUnfairLock<String?>
    let center: GatedCenter
    let controller: WeBeepAuthenticationController
    private var directory: URL?

    /// In place of a token: the read fails, and says nothing about whether there is one.
    nonisolated static let unreadable = "unreadable"

    /// Signed in as user 7.
    static func make() async throws -> AccountHarness {
        let h = AccountHarness(defaults: .isolated(), token: OSAllocatedUnfairLock(initialState: nil), center: GatedCenter())
        await h.signIn(7)
        try #require(h.controller.isEngineConnectedForTesting)
        return h
    }

    private init(defaults: MemoryCountingDefaults, token: OSAllocatedUnfairLock<String?>, center: GatedCenter,
                 launchDatabase: (@Sendable () async throws -> SyncDatabase)? = nil) {
        (self.defaults, self.token, self.center) = (defaults, token, center)
        controller = WeBeepAuthenticationController(
            testRootURL: FileManager.default.temporaryDirectory, notificationCenter: center, apiClient: MoodleRecordingProtocol.makeClient(),
            credentialVault: CredentialVault(
                read: { _ in
                    guard let value = token.withLock({ $0 }) else { throw CredentialStorageError.absent }
                    guard value != Self.unreadable else { throw CredentialStorageError.write }
                    return value
                },
                write: { value in token.withLock { $0 = value } }),
            deleteCredential: { token.withLock { $0 = nil } }, defaults: defaults, launchDatabase: launchDatabase)
    }

    /// A relaunch through the app's own launch (`AppLaunch`), which decides what is on screen from the token.
    func launchedAsTheApp() async throws -> AccountHarness {
        await controller.prepareForTermination()?.value
        let directory = FileManager.default.temporaryDirectory.appending(path: "BeepbarOwnership-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try SyncDatabase(url: directory.appending(path: "sync.sqlite"))
        var next = AccountHarness(defaults: defaults, token: token, center: center, launchDatabase: { database })
        next.directory = directory
        await next.controller.waitForBootstrap()
        return next
    }

    func remove() { if let directory { try? FileManager.default.removeItem(at: directory) } }

    nonisolated static func newToken(_ userID: Int) -> String {
        MoodleRecordingProtocol.register(courses: [(1, "A")], files: [1: []], userID: userID)
    }

    func relaunched() async -> AccountHarness {
        await controller.prepareForTermination()?.value
        let next = AccountHarness(defaults: defaults, token: token, center: center)
        await next.controller.waitForNotificationWithdrawalForTesting()
        return next
    }

    func callback(_ userID: Int) -> URL {
        moodleLoginCallback(token: Self.newToken(userID))
    }

    func signInOnly(_ userID: Int) async { await controller.completeLoginForTesting(callback(userID)) }

    func signIn(_ userID: Int) async {
        await signInOnly(userID)
        await controller.waitForNotificationWithdrawalForTesting()
    }

    func queue() async {
        await controller.engineHostForTesting.engine.queueNewRecordings()
        await controller.engineHostForTesting.settle()
    }

    func announce() async {
        await queue()
        await controller.waitForNotificationDeliveryForTesting()
        await controller.waitForNotificationWithdrawalForTesting()
    }

    var pending: [EngineNotificationItem] { controller.engineHostForTesting.engine.snapshot().notifications.items }

    /// The clicked ones that opened their page.
    func tap(_ identifiers: String...) async -> [String] {
        var opened: [String] = []
        for identifier in identifiers {
            let count = OSAllocatedUnfairLock(initialState: 0)
            let responder = NotificationResponder(
                accepts: { [controller] in controller.notifications.accepts(identifier: $0) }, open: { _ in count.withLock { $0 += 1 } })
            responder.respond(isDefaultAction: true, identifier: identifier, userInfo: SystemNotificationCenter.userInfo(for: .recordings)) {}
            await drainMainQueue()
            opened += Array(repeating: identifier, count: count.withLock { $0 })
        }
        return opened
    }
}

@MainActor private struct DeliveryHarness {
    let directory: URL
    let controller: WeBeepAuthenticationController
    let center: GatedCenter
    let runner: DeliveryRunner

    static func make() async throws -> DeliveryHarness {
        let directory = FileManager.default.temporaryDirectory.appending(path: "BeepbarDelivery-" + UUID().uuidString)
        let root = directory.appending(path: "sync")
        try FileManager.default.createDirectory(at: root.appending(path: "A"), withIntermediateDirectories: true)
        let rootID = UUID()
        let database = try SyncDatabase(url: directory.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "A", localFolder: "A", enabled: true))
        let token = MoodleRecordingProtocol.register(courses: [(1, "A")], files: [1: []])
        let center = GatedCenter()
        let runner = DeliveryRunner()
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID,
            notificationCenter: center, apiClient: MoodleRecordingProtocol.makeClient(),
            credentialVault: CredentialVault(read: { _ in token }, write: { _ in }), deleteCredential: {},
            defaults: MemoryCountingDefaults.isolated(), syncRunner: runner)
        controller.setCoursesForTesting([RemoteCourseSummary(id: 1, shortName: "1", displayName: "A", isVisible: true, startDate: nil, endDate: nil)])
        controller.setCourseFoldersForTesting([1: "A"])
        controller.setEnabledCourseIDsForTesting([1])
        await controller.settleCoursesForTesting()
        return DeliveryHarness(directory: directory, controller: controller, center: center, runner: runner)
    }

    var pending: [EngineNotificationItem] { controller.engineHostForTesting.engine.snapshot().notifications.items }

    /// A manual run to its end, and its notifications handled.
    func sync() async {
        controller.synchronizeNow()
        await controller.engineHostForTesting.settle()
        await controller.waitForSyncForTesting()
        await controller.engineHostForTesting.settle()
        await controller.waitForNotificationDeliveryForTesting()
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private final class GatedCenter: NotificationCenterClient, @unchecked Sendable {
    private struct State {
        var refused: String?
        var held = false
        var attempted: [String] = []
        var sent: [String] = []
        var authorization = NotificationAuthorization.allowed
        /// What Notification Centre shows: an alert is there once macOS has answered its send.
        var delivered: [String] = []
        var beforeAnswering: (@MainActor @Sendable () async -> Void)?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let started = AsyncStream.makeStream(of: Void.self)
    private let gate = AsyncStream.makeStream(of: Void.self)

    var attempted: [String] { state.withLock { $0.attempted } }
    var sent: [String] { state.withLock { $0.sent } }
    func refuse(prefix: String?) { state.withLock { $0.refused = prefix } }
    func hold() { state.withLock { $0.held = true } }
    /// Later sends are not held.
    func release() { state.withLock { $0.held = false }; gate.continuation.yield() }
    func waitForSend() async { for await _ in started.stream { return } }

    /// Run during every permission read.
    func beforeAnswering(_ body: @escaping @MainActor @Sendable () async -> Void) { state.withLock { $0.beforeAnswering = body } }
    func authorization() async -> NotificationAuthorization {
        let body = state.withLock { $0.beforeAnswering }
        await body?()
        return state.withLock { $0.authorization }
    }
    func deny() { state.withLock { $0.authorization = .denied } }
    var delivered: [String] { state.withLock { $0.delivered } }
    /// An alert nobody in the test sent.
    func put(_ identifiers: String...) { state.withLock { $0.delivered += identifiers } }
    func identifiers() async -> [String] { delivered }
    func withdraw(identifiers: [String]) async { state.withLock { $0.delivered.removeAll(where: identifiers.contains) } }
    func requestAuthorization() async {}
    func send(identifier: String, title: String, body: String, destination: NotificationDestination) async -> Bool {
        let (held, shown) = state.withLock { state -> (Bool, Bool) in
            state.attempted.append(identifier)
            let shown = state.refused.map { !identifier.hasPrefix($0) } ?? true
            if shown { state.sent.append(identifier) }
            return (state.held, shown)
        }
        started.continuation.yield()
        if held {
            for await _ in gate.stream { break }
        }
        if shown { state.withLock { $0.delivered.removeAll { $0 == identifier }; $0.delivered.append(identifier) } }
        return shown
    }
}

/// A run that downloads nothing and reports what the test says.
private final class DeliveryRunner: SyncRunner, @unchecked Sendable {
    private struct State {
        var added = 0
        var excluded: [ExcludedUpdate] = []
        var held = false
        var acknowledged: [[ExcludedUpdate]] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let started = AsyncStream.makeStream(of: Void.self)
    private let gate = AsyncStream.makeStream(of: Void.self)

    var acknowledged: [[ExcludedUpdate]] { state.withLock { $0.acknowledged } }
    func set(added: Int, excluded: [ExcludedUpdate] = []) { state.withLock { $0.added = added; $0.excluded = excluded } }
    /// The next run waits for `release()`.
    func hold() {
        state.withLock { $0.held = true }
    }
    func release() { gate.continuation.yield() }
    func waitForStart() async { for await _ in started.stream { return } }

    func prepare() async throws {}
    func synchronize(_ request: SyncRunRequest, links: @escaping LinkSink, progress: @escaping @Sendable (SyncProgress) async -> Void) async throws -> SyncProgress {
        let (added, excluded, held) = state.withLock { ($0.added, $0.excluded, $0.held) }
        if held {
            started.continuation.yield()
            for await _ in gate.stream { break }
            state.withLock { $0.held = false }
        }
        return SyncProgress(completed: added, total: added, added: added, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0, excludedUpdates: excluded)
    }
    func pendingChoices(rootID: UUID) async throws -> PendingChoiceCounts { PendingChoiceCounts(conflicts: 0, remoteChanges: 0) }
    func acknowledgeExcludedUpdates(_ updates: [ExcludedUpdate], rootID: UUID) async throws { state.withLock { $0.acknowledged.append(updates) } }
    func resolveConflict(id: UUID, resolution: ConflictResolution, rootPath: String) async throws -> Bool { true }
    func resolveChange(id: UUID, action: RemoteChangeAction, rootID: UUID, rootPath: String) async throws -> RemoteChangeOutcome { .done(nil) }
    func recover(rootID: UUID, rootPath: String) async throws -> [SyncScope] { [] }
    func hasPendingModuleMoves(rootID: UUID) async -> Bool { false }
    func abandonPendingModuleMoves(rootID: UUID, rootPath: String) async throws {}
}
