#if DEBUG
import AppKit
import BeepbarCore
import BeepbarEngine
import Foundation

/// What only tests, `--shell-preview` and the Xcode previews call.
extension WeBeepAuthenticationController {
    /// Defaults for a test controller, stored in a temporary folder instead of ~/Library/Preferences:
    /// a named suite leaves a file there that the preferences daemon rewrites even after it is
    /// deleted, so every test run used to add files to the user's Preferences folder.
    nonisolated static func throwawayDefaults() -> UserDefaults {
        UserDefaults(suiteName: throwawayDefaultsSuite())!
    }

    /// The suite name behind `throwawayDefaults()`: an absolute path, which keeps the property list
    /// in that folder. Tests that need a second handle on the same suite open it by this name.
    nonisolated static func throwawayDefaultsSuite() -> String {
        let folder = FileManager.default.temporaryDirectory.appending(path: "BeepbarTestDefaults-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "defaults").path
    }

    /// Waits until the settings already chosen are stored.
    func settleEngineForTesting() async { await engineHost.settle() }

    var engineHostForTesting: EngineHost { engineHost }

    var apiHostForTesting: String { apiClient.policy.host }

    func completeLoginForTesting(_ callback: URL, polimiCookies: [HTTPCookie] = []) async {
        await completeLogin(.success(callback), polimiCookies: polimiCookies)?.value
        await courseLoadTaskForTesting?.value
        // The engine may have asked for the list first: `loadCourses` then starts no task of its own.
        await engineHost.finishCourseRefresh()
    }

    /// The prototype's sample (NAML, AMSC, PC, NMPDE, QP synced; two not; last sync at 10:42), for
    /// the `--shell-preview` harness and the Xcode `#Preview`s of the boards (#337). Call it only on
    /// an isolated controller (`--ui-preview` or `init(testRootURL:)`): it sets state, saves nothing.
    func loadShellPreviewSample() {
        // The boards' sidebar: four synced courses and two not synced (no Quantum Physics). The
        // menu panel harness sets its own five on top of this.
        if ShellPreview.homeCourseCount > 4 {
            // The prototype's seven-course state: QP, ACA and ML synced as well, Fisica Tecnica and Economia not.
            courses = ShellPreview.courses.filter { $0.id != 105 } + ShellPreview.extraCourses
            courses.insert(ShellPreview.courses[4], at: 4)
            enabledCourseIDs = Set(ShellPreview.sampleCourses(count: ShellPreview.homeCourseCount).map(\.id))
        } else {
            courses = ShellPreview.courses.filter { $0.id != 105 }
            enabledCourseIDs = Set(courses.prefix(4).map(\.id))
        }
        // `--many-courses=N` (harness only): N extra synced courses, so the sidebar's list
        // overflows and its scrolling can be captured.
        if let extra = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--many-courses=") }).flatMap({ Int($0.dropFirst(15)) }) {
            let more = (0..<extra).map { RemoteCourseSummary(id: Int64(300 + $0), shortName: "X\($0)", displayName: "Sample Course \($0 + 1)", isVisible: true, startDate: nil, endDate: nil) }
            courses.insert(contentsOf: more, at: 4)
            enabledCourseIDs.formUnion(more.map(\.id))
        }
        // The board's folders, «~/Documents/Polimi/NAML»: a path under the home folder that is only
        // written on screen, never created or read, so no machine path (a temporary folder) ends
        // up in a committed screenshot.
        rootURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Documents/Polimi", directoryHint: .isDirectory)
        courseFolders = Dictionary(uniqueKeysWithValues: ShellPreview.courses.map { ($0.id, CourseAbbreviation.make($0.displayName)) })
        hasStoredCredential = true
        accountState = .connected
        setPreviewAccountName("Fabio Zorloni")
        publishSyncState(.synced(ShellPreview.lastSync))
        remoteChanges = ShellPreview.pendingChanges
    }

    /// The Recordings switch and Polimi session as the controller's publishers would send them.
    func setMenuPanelRecordingsForTesting(enabled: Bool, needsSignIn: Bool = false, expiration: Date? = nil) {
        menu.polimiExpiration = expiration
        menu.recordingsEnabled = enabled
        menu.recordingsNeedsSignIn = needsSignIn
    }

    /// The panel's layout and progress style without touching the saved preference.
    func setMenuPanelStyleForTesting(layout: MenuPanelLayout, progress: MenuPanelProgressStyle) {
        menuPanelLayout = layout
        menuPanelProgressStyle = progress
        refreshMenuBarSnapshot()
    }

    func setSyncStateForTesting(_ state: AppSyncState) {
        publishSyncState(state)
    }

    /// Stands for a list Moodle confirmed in this session, as every caller assumed before #98.
    func setCoursesForTesting(_ courses: [RemoteCourseSummary]) {
        self.courses = courses
        courseListFreshness = courses.isEmpty ? .unknown : .current
    }

    /// Which courses are synced, for tests that need a long sidebar (#337).
    func setEnabledCourseIDsForTesting(_ ids: Set<Int64>) { enabledCourseIDs = ids }

    /// Stands for the lists Activity would load from the database, so a hosted page
    /// can be shown (and its buttons pressed) without staging real conflicting files.
    func setConflictsForTesting(_ conflicts: [ConflictRecord], remoteChanges: [RemoteChange] = []) {
        self.conflicts = conflicts
        self.remoteChanges = remoteChanges
    }

    /// Puts the controller in the first-run state, so the window shows onboarding.
    func setNeedsOnboardingForTesting(_ value: Bool) { needsOnboarding = value }

    /// Makes everything that waits for the launch bootstrap wait for `task` instead.
    func holdBootstrapForTesting(_ task: Task<Void, Never>) { bootstrapTask = task }
    func holdLaunchBootstrapForTesting(_ task: Task<Void, Never>) { hasBootstrapped = false; bootstrapTask = task }

    /// The folder handling after the open panel, with `url` as if picked there.
    /// The account going away as `retireAccount()` sees it, at a moment a test chooses.
    func forgetCourseListForTesting() { retireAccount() }

    /// The folder's dialog over an inert screen.
    func installRootPromptDialogForTesting(_ screen: RootPromptDialog.Screen) { rootFolder.makeDialog(screen: screen) }

    func waitForRootChangeForTesting() async { await rootChangeTask?.value }

    func setFollowUpActivityHoldForTesting(_ hold: Duration) { runs.followUpActivityHold = hold }

    func setBackgroundSchedulerForTesting(_ register: @escaping (TimeInterval, @escaping @Sendable (@escaping NSBackgroundActivityScheduler.CompletionHandler) -> Void) -> BackgroundActivityRegistration) {
        runs.backgroundScheduler.setRegistrationForTesting(register)
    }

    func setRecoveryBlockedForTesting(_ blocked: Bool) { recoveryBlocked = blocked }

    func setLoadingCoursesForTesting(_ loading: Bool) {
        isLoadingCourses = loading
    }

    /// Stands in for a folder rename in flight (the real one needs a database and a folder move).
    func setRenamingCourseIDForTesting(_ id: Int64?) { renamingCourseID = id }

    func setScopeWriteTaskForTesting(_ task: Task<Void, Never>) {
        scopeWriteTask = task
    }

    func waitForScopeWritesForTesting() async { await scopeWriteTask?.value }

    @discardableResult func runAutomaticSyncForTesting() async -> AutomaticSyncOutcome { await runs.runAutomatic() }

    /// Waits for the sync `synchronizeNow()` started, which it does not return.
    func waitForSyncForTesting() async {
        // The engine takes the start before the app shows the run.
        await engineHost.settle()
        // A run already over is waited for too: `finishRun` delivers what the engine says now.
        await engineHost.finishRun(engineHost.engine.snapshot().sync.activeOperationID ?? UUID())
    }

    /// The running recordings follow-up, nil when none runs.
    var recordingsFollowUpForTesting: Task<Void, Never>? { followUp.task }
    var recordingsExpiryAnnouncementForTesting: Task<Void, Never>? { followUp.expiryAnnouncement }

    var isMenuQuitInProgressForTesting: Bool { termination.inProgress }


    /// Waits for the course refresh `loadCourses()` started, which it does not return.
    func waitForCourseLoadForTesting() async { await courseLoadTaskForTesting?.value }
    func setOperationForTesting(_ operationID: UUID?) { activeOperationID = operationID }
    func showProgressForTesting(_ progress: SyncProgress) { runs.showProgress(progress) }
    func waitForNotificationDeliveryForTesting() async { await notifications.task?.value }
    func waitForRecoveryForTesting() async { await recoveryTask?.value }

    func setRootIDForTesting(_ id: UUID) { rootID = id }

    /// Takes the folder lease as `operation`, as a running sync holds it.
    func acquireOperationGateForTesting(_ operation: RootOperation) async throws -> Lease {
        try await operationGate.acquire(operation)
    }

    /// The engine signs out in its own time: a test that then changes the university or signs in awaits
    /// `settleEngineForTesting()` first.
    func setDisconnectedForTesting() {
        // The engine too, which a test controller starts signed in.
        let account = engineHost.engine.snapshot().account
        if account.state != .notConnected { engineHost.submit(.credentialStorageFailed(.absent, epoch: account.accountEpoch)) }
        hasStoredCredential = false
        accountState = .notConnected
        publishSyncState(.loginRequired)
    }

    func reloadPendingChoicesForTesting() async { await choices.reload()?.value }
    /// A read of the pending choices held before it reaches the database until `gate` returns.
    func holdPendingChoicesReadForTesting(_ gate: @escaping @MainActor () async -> Void) -> Task<Void, Never>? {
        choices.beforeReadForTesting = gate
        return choices.reload()
    }
    func lastSuccessfulTimestampForTesting() -> Double {
        guard let rootID else { return 0 }
        return operationDefaults.double(forKey: AppPreferences.lastSuccessfulReconciliationKey + rootID.uuidString)
    }

    /// Test seams for the sidebar tests: set what the page reads, as a commit or a rename would.
    func setWatchSummariesForTesting(_ summaries: [RecmanCourseKey: CourseWatchSummary]) { watchSummaries = summaries }

    /// First launch has no stored credential. The shared shell sample sets one, which makes the
    /// onboarding's site choice read as busy (dimmed, disabled), so the onboarding harness clears it.
    func clearStoredCredentialForPreview() { hasStoredCredential = false; accountState = .notConnected }

    /// The board's «Collegato come Fabio Zorloni» (AppOnboarding3): a made-up name, memory only.
    func setPreviewAccountName(_ name: String) {
        siteInfo = WeBeepSiteInfo(userID: 1, siteURL: selectedSite.baseURL, availableFunctions: [], fullName: name)
    }

    func setCourseFoldersForTesting(_ folders: [Int64: String]) { courseFolders = folders }

    func setPanelManualLessonsForTesting(_ lessons: ManualWebexLessons) { menu.updateManualLessons(lessons) }

    /// Tests only: the gate every root operation of this controller takes, to prove that
    /// Organize waits for the sync's lease on the very same instance (issue #344).
    var operationGateForTesting: RootOperationGate { operationGate }

    /// The engine's half of a sign-in only: what this controller sees between the engine taking a new
    /// account and its own takeover.
    @discardableResult func signInEngineOnlyForTesting(_ url: URL) async -> Bool { await engineHost.signIn(callbackURL: url) }

    var isEngineConnectedForTesting: Bool { engineHost.engine.snapshot().account.state == .connected }

    var engineAccountEpochForTesting: UInt64 { engineAccountEpoch }

    /// `account`: the engine's account epoch when the failing request started; the current one without it.
    func handleCredentialStorageErrorForTesting(_ error: CredentialStorageError, account: UInt64? = nil) async {
        await handleCredentialStorageError(error, account: account ?? engineAccountEpoch)
    }

    /// Read by a test: a leftover would let «Interrompi» through at rest.
    var pendingManualStartsForTesting: Int { runs.pendingManualStarts }

    var homeMaterialsCourseReadsForTesting: Int { courseFiles.homeMaterialsCourseReadsForTesting }

    var choiceRecordReadsForTesting: Int { choices.readsForTesting }

    /// The profile lookup Recordings uses, called directly so tests can check its own guards
    /// (the listed function, the account after the answer) apart from Recordings' epochs.
    func profileEmailForTesting() async -> String? { await recordingsHost.profileEmail() }

    /// The course-picture fetch the player is given, called directly to test its identity guard.
    func courseImageForTesting(_ url: URL) async throws -> Data { try await courseImage(url) }
}
#endif
