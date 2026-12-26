#if DEBUG
import AppKit
import BeepbarCore
import BeepbarEngine
import Foundation
import os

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

    /// `defaults` lets a test reopen the same settings in a second controller, as a relaunch would;
    /// without it every controller gets its own throwaway suite. `automaticSyncEnvironment`
    /// defaults to mains power and an ordinary network, so no test depends on the Mac running it.
    ///
    /// The Recordings session goes to `recordingsStore`, or to a throwaway folder: never to the
    /// real one, which a sign-out in any test would otherwise delete. The saved course list goes
    /// to `courseListStore`, or nowhere; a test that relaunches gives each controller a store of
    /// its own over the same folder, as two launches would have. `site` is Polimi unless a test
    /// needs another university from the first moment (Recordings exist only for Polimi).
    /// `launchDatabase` runs the app's launch (`AppLaunch`) over what the install holds, opening the
    /// database with it: the credential is the one `credentials` reports (present, absent or
    /// unreadable) and `waitForBootstrap()` waits for the end. Without it nothing is launched and
    /// the controller starts connected.
    /// `language` sets the controller's own `language` only (see the init body). Browser and
    /// copy actions default to inert closures so test controllers cannot touch system apps (#284).
    convenience init(testRootURL: URL, database: SyncDatabase? = nil, rootID: UUID? = nil, notificationCenter: NotificationCenterClient = InertNotificationCenter(), fileOpener: ActivityFileOpening = InertFileOpener(), apiClient: WeBeepAPIClient? = nil, downloader: RemoteDownloader? = nil, credentialVault: CredentialVault? = nil, deleteCredential: (() throws -> Void)? = nil, defaults: UserDefaults? = nil, automaticSyncEnvironment: AutomaticSyncEnvironment = .fixed(), network: (any NetworkStatus)? = nil, clock: any EngineClock = SystemEngineClock(), recordingsStore: RecordingsSessionStore? = nil, recordingsBrowser: (@MainActor () -> any RecordingsBrowser)? = nil, recordingsOpenURL: @escaping @MainActor (URL) -> Void = { _ in }, recordingsCopy: @escaping @MainActor (URL) -> Void = { _ in }, courseListStore: CourseListSnapshotStore? = nil, site: MoodleSite = .site(id: nil), language: AppLanguage = .italian, credentials: (any CredentialStore)? = nil, materialsFileStore: FileStore? = nil, syncRunner: (any SyncRunner)? = nil, power: (any PowerStatus)? = nil, launchDatabase: (@Sendable () async throws -> SyncDatabase)? = nil) {
        self.init(TestSetup(testRootURL: testRootURL, database: database, rootID: rootID, notificationCenter: notificationCenter, fileOpener: fileOpener, apiClient: apiClient, downloader: downloader, credentialVault: credentialVault, deleteCredential: deleteCredential, defaults: defaults, automaticSyncEnvironment: automaticSyncEnvironment, network: network, clock: clock, recordingsStore: recordingsStore, recordingsBrowser: recordingsBrowser, recordingsOpenURL: recordingsOpenURL, recordingsCopy: recordingsCopy, courseListStore: courseListStore, site: site, language: language, credentials: credentials, materialsFileStore: materialsFileStore, syncRunner: syncRunner, power: power, launchDatabase: launchDatabase))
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
        return engineHost.defaults.double(forKey: AppPreferences.lastSuccessfulReconciliationKey + rootID.uuidString)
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

    /// The course-picture fetch the player is given, called directly to test its identity guard.
    func courseImageForTesting(_ url: URL) async throws -> Data { try await courseImage(url) }
}

/// What `init(testRootURL:)` was given, with the engine's dependencies built from it: nothing in here
/// reaches the installed app's files, preferences or token.
@MainActor struct TestSetup {
    let rootURL: URL
    let rootID: UUID?
    let database: SyncDatabase?
    let site: MoodleSite
    let language: AppLanguage
    let apiClient: WeBeepAPIClient
    let courseListStore: CourseListSnapshotStore
    let notificationCenter: NotificationCenterClient
    let fileOpener: ActivityFileOpening
    let automaticSyncEnvironment: AutomaticSyncEnvironment
    let recordingsOpenURL: @MainActor (URL) -> Void
    let recordingsCopy: @MainActor (URL) -> Void
    let launchDatabase: (@Sendable () async throws -> SyncDatabase)?
    let dependencies: EngineHost.Dependencies

    init(testRootURL: URL, database: SyncDatabase?, rootID: UUID?, notificationCenter: NotificationCenterClient, fileOpener: ActivityFileOpening, apiClient: WeBeepAPIClient?, downloader: RemoteDownloader?, credentialVault: CredentialVault?, deleteCredential: (() throws -> Void)?, defaults: UserDefaults?, automaticSyncEnvironment: AutomaticSyncEnvironment, network: (any NetworkStatus)?, clock: any EngineClock, recordingsStore: RecordingsSessionStore?, recordingsBrowser: (@MainActor () -> any RecordingsBrowser)?, recordingsOpenURL: @escaping @MainActor (URL) -> Void, recordingsCopy: @escaping @MainActor (URL) -> Void, courseListStore: CourseListSnapshotStore?, site: MoodleSite, language: AppLanguage, credentials: (any CredentialStore)?, materialsFileStore: FileStore?, syncRunner: (any SyncRunner)?, power: (any PowerStatus)?, launchDatabase: (@Sendable () async throws -> SyncDatabase)?) {
        // The token file only for a test that redirected the store; otherwise it stays in memory,
        // as the engine reads the store at construction.
        let redirected = FileTokenStore.directoryName != FileTokenStore.applicationSupportDirectoryName
        let memory = OSAllocatedUnfairLock<String?>(initialState: nil)
        let vault = credentialVault ?? (redirected
            ? CredentialVault(read: FileTokenStore.load, write: FileTokenStore.save)
            : CredentialVault(
                read: { _ in try memory.withLock { guard let token = $0 else { throw CredentialStorageError.absent }; return token } },
                write: { token in memory.withLock { $0 = token } }))
        let remove: () throws -> Void = deleteCredential ?? (redirected ? { try FileTokenStore.delete() } : { memory.withLock { $0 = nil } })
        // Over the default vault the engine starts signed in, as the controller says it is.
        let store = credentials ?? VaultCredentialStore(vault: vault, remove: remove, signedInAtLaunch: credentialVault == nil && !redirected)
        let throwawayRecordingsFolder = FileManager.default.temporaryDirectory.appendingPathComponent("beepbar-recordings-test-\(UUID().uuidString)", isDirectory: true)
        // Without a store of its own a test controller saves nothing anywhere: no folder is left
        // behind, and nothing reaches the installed app's file.
        let courseListStore = courseListStore ?? CourseListSnapshotStore { throw CocoaError(.fileNoSuchFile) }
        let isolatedDefaults = defaults ?? WeBeepAuthenticationController.throwawayDefaults()
        if site.id != MoodleSite.site(id: nil).id, isolatedDefaults.object(forKey: AppPreferences.selectedSiteKey) == nil {
            isolatedDefaults.set(site.id, forKey: AppPreferences.selectedSiteKey)
        }
        // The engine reads the folder and the selection once, at construction: what this controller is
        // told below is stored as a signed-in 4.0.x stores it. A value already there is a relaunch's.
        func seed(_ value: Any, _ key: String) {
            if isolatedDefaults.object(forKey: key) == nil { isolatedDefaults.set(value, forKey: key) }
        }
        if let rootID {
            seed(testRootURL.path, EngineSettings.Key.rootPath)
            seed(rootID.uuidString, EngineSettings.Key.rootID)
        }
        seed(["1"], EngineSettings.Key.enabledCourses)
        var dependencies = EngineHost.Dependencies(
            defaults: isolatedDefaults,
            applicationSupport: FileManager.default.temporaryDirectory.appendingPathComponent("BeepbarTestEngine-\(UUID().uuidString)", isDirectory: true),
            credentialVault: vault)
        dependencies.database = database.map(LazySyncDatabase.init)
        dependencies.credentials = store
        dependencies.network = MacNetworkStatus(source: NetworkPathSource(monitor: { _ in {} }, current: { nil }))
        dependencies.power = MacPowerStatus(lowPowerMode: { false })
        dependencies.log = MacEngineLog { _, _ in }
        dependencies.apiClient = { apiClient ?? WeBeepAPIClient(policy: $0.serverPolicy) }
        dependencies.downloader = { downloader ?? RemoteDownloader(policy: $0.policy) }
        dependencies.courseListCache = courseListStore
        dependencies.clock = clock
        dependencies.materialsFileStore = materialsFileStore
        // The Recordings session goes to `recordingsStore` or the throwaway folder, never to the installed app's.
        let recordingsSessions = recordingsStore ?? RecordingsSessionStore { throwawayRecordingsFolder }
        let testBrowser = recordingsBrowser
        dependencies.recordings = .mac(store: recordingsSessions, makeBrowser: { testBrowser?() ?? RecmanWebSession() }) { _, _ in nil }
        if let syncRunner { dependencies.syncRunner = { _ in syncRunner } }
        if let power { dependencies.power = power }
        if let network { dependencies.network = network }

        rootURL = testRootURL
        self.rootID = rootID
        self.database = database
        self.site = site
        self.language = language
        self.apiClient = apiClient ?? WeBeepAPIClient(policy: site.serverPolicy)
        self.courseListStore = courseListStore
        self.notificationCenter = notificationCenter
        self.fileOpener = fileOpener
        self.automaticSyncEnvironment = automaticSyncEnvironment
        self.recordingsOpenURL = recordingsOpenURL
        self.recordingsCopy = recordingsCopy
        self.launchDatabase = launchDatabase
        self.dependencies = dependencies
    }
}
#endif
