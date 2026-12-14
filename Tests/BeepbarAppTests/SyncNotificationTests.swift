@testable import BeepbarCore
import Foundation
import Testing
import os
import UserNotifications
@testable import BeepbarApp

/// Stands in for macOS's notification center and records everything that reaches it, so tests
/// can prove what a user would see, and that nothing reaches it when notifications are off.
private final class FakeNotificationCenter: NotificationCenterClient, @unchecked Sendable {
    struct Sent: Equatable { let identifier: String; let title: String; let destination: NotificationDestination }
    private struct State {
        var authorization: NotificationAuthorization
        var authorizationAfterRequest: NotificationAuthorization
        var sent: [Sent] = []
        /// The body of each entry in `sent`, kept apart so `Sent` stays as the older tests build it.
        var bodies: [String] = []
        var requests = 0
        var authorizationReads = 0
    }
    private let state: OSAllocatedUnfairLock<State>
    /// Runs inside every permission read, before it answers: lets a test change the switch while
    /// the read is pending.
    private let onAuthorizationRead: (@MainActor @Sendable () -> Void)?
    /// Runs after every send: lets a test change the switch between two sends of the same run.
    private let onSend: (@MainActor @Sendable () -> Void)?

    init(authorization: NotificationAuthorization = .allowed, afterRequest: NotificationAuthorization = .allowed, onAuthorizationRead: (@MainActor @Sendable () -> Void)? = nil, onSend: (@MainActor @Sendable () -> Void)? = nil) {
        state = OSAllocatedUnfairLock(initialState: State(authorization: authorization, authorizationAfterRequest: afterRequest))
        self.onAuthorizationRead = onAuthorizationRead
        self.onSend = onSend
    }

    var sent: [Sent] { state.withLock { $0.sent } }
    var bodies: [String] { state.withLock { $0.bodies } }
    var requests: Int { state.withLock { $0.requests } }
    /// Every contact with macOS: permission reads, requests and sends.
    var contacts: Int { state.withLock { $0.authorizationReads + $0.requests + $0.sent.count } }
    func setAuthorization(_ value: NotificationAuthorization) { state.withLock { $0.authorization = value } }

    func authorization() async -> NotificationAuthorization {
        await onAuthorizationRead?()
        return state.withLock { $0.authorizationReads += 1; return $0.authorization }
    }
    func requestAuthorization() async { state.withLock { $0.requests += 1; $0.authorization = $0.authorizationAfterRequest } }
    func send(identifier: String, title: String, body: String, destination: NotificationDestination) async {
        state.withLock { $0.sent.append(Sent(identifier: identifier, title: title, destination: destination)); $0.bodies.append(body) }
        await onSend?()
    }
}

/// The coordinator against the fake center and isolated in-memory preferences (#64).
@MainActor final class SyncNotificationCoordinatorTests {
    private let defaults = MemoryCountingDefaults.isolated()

    private func conflict(_ remoteID: String) throws -> ConflictRecord {
        ConflictRecord(id: UUID(), rootID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, remoteID: remoteID,
            relativePath: try RelativePath("Course/\(remoteID).pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/\(remoteID).pdf"),
            baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open)
    }

    private func turnOff() { defaults.set(false, forKey: NotificationPolicy.enabledKey) }
    private func turnOn() { defaults.set(true, forKey: NotificationPolicy.enabledKey) }

    /// With the switch never touched (every existing user), notifications keep working, and each
    /// kind carries the page a click should open.
    @Test func onByDefaultEachNotificationCarriesItsPage() async throws {
        let center = FakeNotificationCenter()
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        await coordinator.notifyAutomaticRun(installed: 2, conflicts: [try conflict("a")], failures: 0)
        await coordinator.notifyManualRun(added: 1)
        await coordinator.notify(issue: .authenticationExpired)
        #expect(center.sent.map(\.destination) == [.conflicts, .activity, .activity, .home])
        #expect(center.sent.first?.identifier == "beepbar-conflicts")
        #expect(center.sent.last?.identifier == "beepbar-authenticationExpired")
    }

    /// A refresh that newly published lectures sends ONE notification with the count, the Recordings
    /// destination and the fixed identifier (a second post replaces, not stacks). Guards against one
    /// notification per course, a wrong page, or stacking.
    @Test func newRecordingsSendOneNotificationWithAStableIdentifier() async {
        let center = FakeNotificationCenter()
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        await coordinator.announceRecordingsRefresh(.refreshed(newlyPublished: 3, failedKeys: 0))
        await coordinator.announceRecordingsRefresh(.refreshed(newlyPublished: 1, failedKeys: 0))
        #expect(center.sent.map(\.identifier) == ["beepbar-new-recordings", "beepbar-new-recordings"])
        #expect(center.sent.map(\.destination) == [.recordings, .recordings])
        #expect(center.sent.map(\.title) == ["3 nuove registrazioni", "1 nuova registrazione"])
    }

    /// Nothing is sent for zero, a baseline, a skip, an expired session, an outage or a cancel, nor
    /// with the switch off or macOS denying. Guards against any failure or silent ending notifying.
    @Test func everyOtherEndingSendsNothing() async {
        let center = FakeNotificationCenter()
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        for outcome: RecordingsSyncOutcome in [.refreshed(newlyPublished: 0, failedKeys: 0), .skipped(.switchedOff), .needsSignIn(newlyPublished: 0), .unavailable(newlyPublished: 0), .cancelled] {
            await coordinator.announceRecordingsRefresh(outcome)
        }
        await coordinator.postRecordingsSummary(newCount: 0)
        await coordinator.postRecordingsSummary(newCount: -1)
        #expect(center.sent.isEmpty)
        turnOff()
        await coordinator.announceRecordingsRefresh(.refreshed(newlyPublished: 2, failedKeys: 0))
        #expect(center.contacts == 0)
        turnOn()
        let denied = FakeNotificationCenter(authorization: .denied)
        await SyncNotificationCoordinator(defaults: defaults, center: denied).announceRecordingsRefresh(.refreshed(newlyPublished: 2, failedKeys: 0))
        #expect(denied.sent.isEmpty)
    }

    /// A result no longer current (sign-out, account change) is not posted, whether it turned stale
    /// before or during the permission read. Guards against the old account's lectures being announced.
    @Test func aStaleResultIsNotPosted() async {
        let center = FakeNotificationCenter()
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        await coordinator.announceRecordingsRefresh(.refreshed(newlyPublished: 2, failedKeys: 0), isCurrent: { false })
        let flag = OSAllocatedUnfairLock(initialState: true)
        let late = FakeNotificationCenter(onAuthorizationRead: { flag.withLock { $0 = false } })
        await SyncNotificationCoordinator(defaults: defaults, center: late).postRecordingsSummary(newCount: 2, isCurrent: { flag.withLock { $0 } })
        #expect(center.contacts == 0)
        #expect(late.sent.isEmpty)
    }

    /// Singular and plural in both languages, through BilingualText, and no course or lecture name:
    /// the text depends on the count alone. Guards against a wrong plural or leaking names (privacy).
    @Test func theTextIsCountOnlyInBothLanguages() throws {
        let one = try #require(NotificationPolicy.recordingsNotification(newCount: 1))
        let many = try #require(NotificationPolicy.recordingsNotification(newCount: 5))
        #expect(one.title == BilingualText("1 nuova registrazione", "1 new recording"))
        #expect(many.title == BilingualText("5 nuove registrazioni", "5 new recordings"))
        #expect(many.body.english == "They're available in the Watchlist.")
    }

    /// The core promise of the switch: with it off, no path reaches macOS at all, not even a
    /// permission read or prompt.
    @Test func withTheSwitchOffNothingReachesMacOS() async throws {
        turnOff()
        let center = FakeNotificationCenter(authorization: .notDetermined)
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        await coordinator.requestAuthorizationIfNeeded()
        await coordinator.notifyAutomaticRun(installed: 3, conflicts: [try conflict("a")], failures: 0)
        await coordinator.notifyAutomaticRun(installed: 0, conflicts: [], failures: 2)
        await coordinator.notifyManualRun(added: 4)
        for issue in [AutomaticNotificationIssue.authenticationExpired, .serviceUnavailable, .incompatibleResponse, .partialSync] {
            await coordinator.notify(issue: issue)
        }
        #expect(center.contacts == 0)
    }

    /// A conflict that arose while notifications were off is not recorded as already notified:
    /// once they are back on, the next run still announces it.
    @Test func aConflictFromWhileOffIsAnnouncedOnceBackOn() async throws {
        let center = FakeNotificationCenter()
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        let open = [try conflict("a")]
        turnOff()
        await coordinator.notifyAutomaticRun(installed: 0, conflicts: open, failures: 0)
        #expect(center.sent.isEmpty)

        turnOn()
        await coordinator.notifyAutomaticRun(installed: 0, conflicts: open, failures: 0)
        #expect(center.sent.map(\.identifier) == ["beepbar-conflicts"])

        await coordinator.notifyAutomaticRun(installed: 0, conflicts: open, failures: 0)
        #expect(center.sent.count == 1, "deduplication still applies once notified")
    }

    /// Same for an account or sync problem that started while notifications were off.
    @Test func anIssueFromWhileOffIsAnnouncedOnceBackOn() async {
        let center = FakeNotificationCenter()
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        turnOff()
        await coordinator.notify(issue: .serviceUnavailable)
        turnOn()
        await coordinator.notify(issue: .serviceUnavailable)
        #expect(center.sent.map(\.identifier) == ["beepbar-serviceUnavailable"])
    }

    /// If the user turns the switch off while the permission read is pending, macOS's prompt must
    /// not appear afterwards: the switch is checked again once the read answers.
    @Test func turningOffDuringThePermissionReadPreventsThePrompt() async {
        let defaults = defaults
        let center = FakeNotificationCenter(authorization: .notDetermined, onAuthorizationRead: {
            defaults.set(false, forKey: NotificationPolicy.enabledKey)
        })
        await SyncNotificationCoordinator(defaults: defaults, center: center).requestAuthorizationIfNeeded()
        #expect(center.requests == 0)
    }

    /// Same for a send: if the user turns the switch off while the permission read before a send
    /// is pending, nothing is sent and nothing is recorded, so once it is back on the conflict is
    /// still announced. Covers both the manual and the automatic path.
    @Test func turningOffDuringTheReadBeforeASendPreventsIt() async throws {
        let defaults = defaults
        let turnOffOnRead = OSAllocatedUnfairLock(initialState: true)
        let center = FakeNotificationCenter(onAuthorizationRead: {
            guard turnOffOnRead.withLock({ $0 }) else { return }
            defaults.set(false, forKey: NotificationPolicy.enabledKey)
        })
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        let open = [try conflict("a")]
        await coordinator.notifyManualRun(added: 2)
        #expect(center.sent.isEmpty)

        turnOn()
        await coordinator.notifyAutomaticRun(installed: 0, conflicts: open, failures: 0)
        #expect(center.sent.isEmpty)
        #expect(!NotificationPolicy.isEnabled(storedValue: defaults.object(forKey: NotificationPolicy.enabledKey)), "the switch went off during the read")

        turnOffOnRead.withLock { $0 = false }
        turnOn()
        await coordinator.notifyAutomaticRun(installed: 0, conflicts: open, failures: 0)
        #expect(center.sent.map(\.identifier) == ["beepbar-conflicts"], "not recorded while off, so announced now")
    }

    /// A run that sends twice (conflicts, then new materials) checks the switch before each send:
    /// turned off after the first, the second doesn't go out.
    @Test func turningOffBetweenTwoSendsOfARunStopsTheSecond() async throws {
        let defaults = defaults
        let center = FakeNotificationCenter(onSend: {
            defaults.set(false, forKey: NotificationPolicy.enabledKey)
        })
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        await coordinator.notifyAutomaticRun(installed: 3, conflicts: [try conflict("a")], failures: 0)
        #expect(center.sent.map(\.destination) == [.conflicts])
    }

    /// A run with no conflicts clears the conflicts record even while off, so conflicts that come
    /// back after being resolved are announced as new, not suppressed as already notified.
    @Test func conflictsResolvedWhileOffAreAnnouncedAgainWhenTheyReturn() async throws {
        let center = FakeNotificationCenter()
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        let open = [try conflict("a")]
        await coordinator.notifyAutomaticRun(installed: 0, conflicts: open, failures: 0)
        turnOff()
        await coordinator.notifyAutomaticRun(installed: 0, conflicts: [], failures: 0)
        turnOn()
        await coordinator.notifyAutomaticRun(installed: 0, conflicts: open, failures: 0)
        #expect(center.sent.map(\.identifier) == ["beepbar-conflicts", "beepbar-conflicts"])
    }

    /// An automatic run with failures reports the incomplete sync (to Courses) instead of the new
    /// materials, which may be incomplete.
    @Test func anAutomaticRunWithFailuresReportsTheIncompleteSync() async {
        let center = FakeNotificationCenter()
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        await coordinator.notifyAutomaticRun(installed: 2, conflicts: [], failures: 1)
        #expect(center.sent == [.init(identifier: "beepbar-partialSync", title: "Sincronizzazione incompleta", destination: .home)])
    }

    /// Permission is asked only while on and never asked before.
    @Test func permissionIsRequestedOnlyWhenOnAndNeverAsked() async {
        let never = FakeNotificationCenter(authorization: .notDetermined)
        await SyncNotificationCoordinator(defaults: defaults, center: never).requestAuthorizationIfNeeded()
        #expect(never.requests == 1)

        let denied = FakeNotificationCenter(authorization: .denied)
        await SyncNotificationCoordinator(defaults: defaults, center: denied).requestAuthorizationIfNeeded()
        #expect(denied.requests == 0)
    }

    /// An automatic result invalidated during authorization must neither send its conflicts nor
    /// record them; the same conflicts remain eligible when a current run later announces them.
    @Test func obsoleteAutomaticRunDoesNotRecordConflicts() async throws {
        let current = OSAllocatedUnfairLock(initialState: true)
        let invalidateOnRead = OSAllocatedUnfairLock(initialState: true)
        let center = FakeNotificationCenter(onAuthorizationRead: {
            if invalidateOnRead.withLock({ $0 }) { current.withLock { $0 = false } }
        })
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        let open = [try conflict("a")]
        await coordinator.notifyAutomaticRun(installed: 2, conflicts: open, failures: 0, isCurrent: { current.withLock { $0 } })
        #expect(center.sent.isEmpty)
        invalidateOnRead.withLock { $0 = false }
        current.withLock { $0 = true }
        await coordinator.notifyAutomaticRun(installed: 0, conflicts: open, failures: 0, isCurrent: { current.withLock { $0 } })
        #expect(center.sent.map(\.destination) == [.conflicts])
    }

    /// A result can be superseded while its first notification reaches macOS; the second notice
    /// must not announce the older run's materials or failure after that suspension.
    @Test(arguments: [0, 1]) func obsoleteRunStopsBetweenNotifications(failures: Int) async throws {
        let current = OSAllocatedUnfairLock(initialState: true)
        let center = FakeNotificationCenter(onSend: { current.withLock { $0 = false } })
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        await coordinator.notifyAutomaticRun(installed: 2, conflicts: [try conflict("a")], failures: failures, isCurrent: { current.withLock { $0 } })
        #expect(center.sent.map(\.destination) == [.conflicts])
    }

    /// Without macOS's permission nothing is sent, and nothing is recorded as notified, so the
    /// conflict is announced once the user allows notifications in System Settings.
    @Test func withoutMacOSPermissionNothingIsSentOrRecorded() async throws {
        let center = FakeNotificationCenter(authorization: .denied)
        let coordinator = SyncNotificationCoordinator(defaults: defaults, center: center)
        let open = [try conflict("a")]
        await coordinator.notifyAutomaticRun(installed: 1, conflicts: open, failures: 0)
        #expect(center.sent.isEmpty)
        center.setAuthorization(.allowed)
        await coordinator.notifyAutomaticRun(installed: 0, conflicts: open, failures: 0)
        #expect(center.sent.map(\.destination) == [.conflicts])
    }
}

/// Removes a suite made by `throwawayDefaultsSuite()`: its temporary folder, property list included.
/// It deletes a folder, so it only ever deletes one shaped like those: a direct child of the
/// temporary directory named `BeepbarTestDefaults-…`. Anything else is left alone. (An unchecked
/// version once deleted the whole checkout when handed a relative path, whose parent is the
/// current directory.)
func removeTestDefaults(_ suitePath: String) {
    let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath()
    guard suitePath.hasPrefix("/") else { return }
    let folder = URL(fileURLWithPath: suitePath).deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
    guard folder.deletingLastPathComponent().path == temporary.path,
          folder.lastPathComponent.hasPrefix("BeepbarTestDefaults-") else { return }
    try? FileManager.default.removeItem(at: folder)
}

/// Test defaults must not pile up in the user's ~/Library/Preferences, where a named suite leaves
/// a file the preferences daemon rewrites even after it is deleted (over a thousand accumulated).
struct ThrowawayDefaultsTests {
    @Test func testDefaultsLiveInATemporaryFolderNotInPreferences() throws {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: NotificationPolicy.enabledKey)
        CFPreferencesAppSynchronize(suite as CFString)
        #expect(suite.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect(FileManager.default.fileExists(atPath: suite + ".plist"))
        #expect(UserDefaults(suiteName: suite)?.object(forKey: NotificationPolicy.enabledKey) as? Bool == false)
        let preferences = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Preferences")
        let leaked = try FileManager.default.contentsOfDirectory(atPath: preferences.path).filter { $0.contains("BeepbarTestDefaults") }
        #expect(leaked.isEmpty)
    }

    /// Cleanup deletes a throwaway suite's folder and nothing else: a folder that isn't one
    /// (wrong name, or not directly in the temporary directory) survives. Only decoys inside the
    /// temporary directory are used, so even a broken guard can't reach anything real.
    @Test func cleanupOnlyDeletesThrowawaySuiteFolders() throws {
        let fm = FileManager.default
        let ours = WeBeepAuthenticationController.throwawayDefaultsSuite()
        let ourFolder = URL(fileURLWithPath: ours).deletingLastPathComponent()
        let decoy = fm.temporaryDirectory.appending(path: "NotBeepbarTestDefaults-\(UUID().uuidString)", directoryHint: .isDirectory)
        let nested = fm.temporaryDirectory.appending(path: "Decoy-\(UUID().uuidString)/BeepbarTestDefaults-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: decoy, withIntermediateDirectories: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: decoy)
            try? fm.removeItem(at: nested.deletingLastPathComponent())
        }

        removeTestDefaults(decoy.appending(path: "defaults").path)
        removeTestDefaults(nested.appending(path: "defaults").path)
        removeTestDefaults(ours)
        #expect(fm.fileExists(atPath: decoy.path), "wrong name: must survive")
        #expect(fm.fileExists(atPath: nested.path), "not directly in the temporary directory: must survive")
        #expect(!fm.fileExists(atPath: ourFolder.path), "a throwaway suite's own folder is removed")
    }
}

/// Pure mappings behind the notification center and the click routing.
struct NotificationMappingTests {
    /// Every macOS permission status maps to what BeepBar does with it; provisional delivers.
    @Test func macOSPermissionStatusesMapToBeepBarsView() {
        #expect(SystemNotificationCenter.authorization(from: .notDetermined) == .notDetermined)
        #expect(SystemNotificationCenter.authorization(from: .authorized) == .allowed)
        #expect(SystemNotificationCenter.authorization(from: .provisional) == .allowed)
        #expect(SystemNotificationCenter.authorization(from: .denied) == .denied)
    }

    /// Each destination opens its page: swapping two would send the user to the wrong place. The
    /// raw strings stay those of BeepBar 2.x (already delivered notifications carry them), and each
    /// lands on a page of the new shell (issue #337): Attività is now Novità.
    @Test func eachDestinationOpensItsPage() {
        #expect(ShellRoute(NotificationDestination.conflicts) == .resolve)
        #expect(ShellRouter.resolve(ShellRoute(.conflicts), storedDestination: nil, showsRecordings: true) == .page(.news, scrollToResolve: true))
        #expect(ShellRoute(NotificationDestination.activity) == .page(.news))
        #expect(ShellRoute(NotificationDestination.home) == .page(.home))
        #expect(ShellRoute(NotificationDestination.recordings) == .recordings)
    }

    /// An already-delivered notification still decodes its legacy string and opens the resolver.
    @MainActor @Test func oldConflictNotificationScrollsToPendingChoices() async {
        let router = ShellRouter()
        let responder = NotificationResponder { router.open(ShellRouter.resolve(ShellRoute($0), storedDestination: nil, showsRecordings: true)) }
        responder.route(isDefaultAction: true, userInfo: [NotificationPolicy.destinationKey: "conflicts"])
        for _ in 0..<20 where router.page != .news { await Task.yield() }
        #expect(router.page == .news)
        #expect(router.activityScrollRequest?.target == .toResolve)
    }

    /// A click on a notification whose userInfo says "recordings" opens Recordings; an unknown value
    /// opens Courses; a dismissal opens nothing. Guards against the wrong page or a crash on a
    /// destination written by another build.
    @Test @MainActor func clickRoutingOpensRecordingsAndFallsBackSafely() async {
        let opened = OSAllocatedUnfairLock(initialState: [NotificationDestination]())
        let responder = NotificationResponder(open: { destination in opened.withLock { $0.append(destination) } })
        responder.route(isDefaultAction: true, userInfo: SystemNotificationCenter.userInfo(for: .recordings))
        responder.route(isDefaultAction: true, userInfo: [NotificationPolicy.destinationKey: "from-a-newer-build"])
        responder.route(isDefaultAction: false, userInfo: SystemNotificationCenter.userInfo(for: .recordings))
        for _ in 0..<20 { await Task.yield() }
        #expect(opened.withLock { $0 } == [.recordings, .home])
    }

    /// The switch shows the stored choice at launch; never set means on.
    @Test func theSwitchShowsTheStoredChoiceAtLaunch() {
        let suiteName = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suiteName) }
        let defaults = UserDefaults(suiteName: suiteName)!
        #expect(WeBeepAuthenticationController.storedNotificationsEnabled(in: defaults))
        defaults.set(false, forKey: NotificationPolicy.enabledKey)
        #expect(!WeBeepAuthenticationController.storedNotificationsEnabled(in: defaults))
        defaults.set(true, forKey: NotificationPolicy.enabledKey)
        #expect(WeBeepAuthenticationController.storedNotificationsEnabled(in: defaults))
    }
}

/// The switch as the Settings page drives it, through the controller (#64).
@MainActor struct NotificationSwitchTests {
    private func controller(_ center: FakeNotificationCenter) -> WeBeepAuthenticationController {
        WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory, notificationCenter: center)
    }

    /// On for an install that never touched it; turning it off is stored and stops notifications.
    @Test func turningItOffStopsNotificationsAndIsRemembered() async {
        let center = FakeNotificationCenter()
        let controller = controller(center)
        #expect(controller.notificationsEnabled)
        await controller.setNotifications(enabled: false)
        #expect(!controller.notificationsEnabled)
        await controller.notifyManualRunForTesting(added: 2)
        #expect(center.sent.isEmpty)
        await controller.setNotifications(enabled: true)
        await controller.notifyManualRunForTesting(added: 2)
        #expect(center.sent.map(\.destination) == [.activity])
    }

    /// Turning it back on asks macOS for permission if it never asked, and shows macOS's answer.
    @Test func turningItOnAsksMacOSOnceAndShowsItsAnswer() async {
        let center = FakeNotificationCenter(authorization: .notDetermined, afterRequest: .denied)
        let controller = controller(center)
        await controller.setNotifications(enabled: false)
        #expect(center.requests == 0)
        await controller.setNotifications(enabled: true)
        #expect(center.requests == 1)
        #expect(controller.notificationAuthorization == .denied)
        await controller.setNotifications(enabled: true)
        #expect(center.requests == 1, "macOS already answered; it is not asked again")
    }

    /// With the switch off, Settings doesn't contact macOS either: turning it off and later
    /// refreshes (Settings shown, app activated) make no permission read.
    @Test func withTheSwitchOffSettingsDoesNotContactMacOS() async {
        let center = FakeNotificationCenter()
        let controller = controller(center)
        await controller.setNotifications(enabled: false)
        await controller.refreshNotificationAuthorization()
        #expect(center.contacts == 0)
        #expect(controller.notificationAuthorization == nil)
    }

    /// Turning it off forgets macOS's last answer, so turning it back on after allowing BeepBar in
    /// System Settings doesn't flash a stale "blocked" warning.
    @Test func turningItOffForgetsThePermissionItLastSaw() async {
        let center = FakeNotificationCenter(authorization: .denied)
        let controller = controller(center)
        await controller.refreshNotificationAuthorization()
        #expect(controller.notificationAuthorization == .denied)
        await controller.setNotifications(enabled: false)
        #expect(controller.notificationAuthorization == nil)
    }

    /// The permission helper updates the footer with macOS's answer. `synchronizeNow`,
    /// `setAutomaticSync` and `setNotifications` all go through it (see their comments), which is
    /// what keeps the footer current after a prompt they start.
    @Test func aPromptFromASyncUpdatesTheFooter() async {
        let center = FakeNotificationCenter(authorization: .notDetermined, afterRequest: .denied)
        let controller = controller(center)
        await controller.refreshNotificationAuthorization()
        #expect(controller.notificationAuthorization == .notDetermined)
        await controller.requestNotificationPermissionIfNeeded()
        #expect(center.requests == 1)
        #expect(controller.notificationAuthorization == .denied)
    }

    /// The Settings footer follows a permission changed in System Settings once it re-reads.
    @Test func refreshPicksUpPermissionChangedInSystemSettings() async {
        let center = FakeNotificationCenter(authorization: .denied)
        let controller = controller(center)
        await controller.refreshNotificationAuthorization()
        #expect(controller.notificationAuthorization == .denied)
        center.setAuthorization(.allowed)
        await controller.refreshNotificationAuthorization()
        #expect(controller.notificationAuthorization == .allowed)
    }
}
