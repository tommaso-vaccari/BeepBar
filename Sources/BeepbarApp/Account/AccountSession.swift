import BeepbarCore
import BeepbarEngine
import Foundation

/// What AccountSession reads and changes of the app.
@MainActor protocol AccountSessionHost: AnyObject {
    var authenticationFeedback: BilingualText? { get set }
    var isAuthenticating: Bool { get set }
    var isVerifying: Bool { get set }
    var selectedSite: MoodleSite { get set }
    var apiClient: WeBeepAPIClient { get set }
    var siteInfo: WeBeepSiteInfo? { get set }
    var enabledCourseIDs: Set<Int64> { get set }
    var isPreparingCourseList: Bool { get set }
    var accountState: AccountState { get set }
    var isLoadingCourses: Bool { get }
    var courseListFreshness: CourseListFreshness { get set }
    var courseLoadError: BilingualText? { get set }
    var scopeWriteTask: Task<Void, Never>? { get set }
    var courseListStore: CourseListSnapshotStore { get }
    var courses: [RemoteCourseSummary] { get set }
    var lastRunCourses: [RemoteCourseSummary] { get set }
    var courseListVisibilityDeferred: Bool { get set }
    var courseListEpoch: Int { get set }
    var hasStoredCredential: Bool { get set }
    var credentialUnreadable: Bool { get set }
    var recoveryBlocked: Bool { get }
    var rootURL: URL? { get }
    var database: SyncDatabase? { get }
    var status: String { get set }
    var engineHost: EngineHost { get }
    var notificationCoordinator: SyncNotificationCoordinator { get }
    var isSigningOut: Bool { get set }
    var bootstrapTask: Task<Void, Never>? { get }
    var syncState: AppSyncState { get }
    func publishSyncState(_ newState: AppSyncState)
    func followEngine(_ phase: AppSyncState?)
    var verificationMessage: BilingualText? { get set }
    func configureBackgroundScheduler()
    func setLoadingCourses(_ loading: Bool)
    func applyCourseState()
    func applyAccountInfo()
    func seedWatchSummariesIfNeeded()
    func waitForOrganizeMove() async
    func loseAccountOnScreen()
    func showStoredCredential()
    var engineAccountEpoch: UInt64 { get }
    var isSyncActive: Bool { get }
    var organizeMoveInProgress: Bool { get }
    var recordings: RecordingsController { get }
    var recordingsIfCreated: RecordingsController? { get }
    var menu: MenuBarPresenter { get }
    var courseFiles: CourseFiles { get }
    var choices: ConflictChoices { get }
    var terminal: TerminalService { get }
#if DEBUG
    var isTestController: Bool { get }
#endif
#if DEBUG
    var courseLoadTaskForTesting: Task<Void, Never>? { get set }
#endif
#if DEBUG
    var courseListPruneForTesting: Task<Void, Never>? { get set }
#endif
}

/// Signing in and out, the university, the check of the connection, the course list asked of
/// Moodle and what is forgotten with an account. The engine holds the account and the token; this
/// keeps what the views show of them in step.
@MainActor final class AccountSession {
    private unowned let host: any AccountSessionHost


    private var loginWindow: LoginWindowController?

    init(host: any AccountSessionHost) {
        self.host = host
    }

    private var authenticationFeedback: BilingualText? {
        get { host.authenticationFeedback }
        set { host.authenticationFeedback = newValue }
    }
    private var isAuthenticating: Bool {
        get { host.isAuthenticating }
        set { host.isAuthenticating = newValue }
    }
    private var isVerifying: Bool {
        get { host.isVerifying }
        set { host.isVerifying = newValue }
    }
    private var selectedSite: MoodleSite {
        get { host.selectedSite }
        set { host.selectedSite = newValue }
    }
    private var apiClient: WeBeepAPIClient {
        get { host.apiClient }
        set { host.apiClient = newValue }
    }
    private var siteInfo: WeBeepSiteInfo? {
        get { host.siteInfo }
        set { host.siteInfo = newValue }
    }
    private var enabledCourseIDs: Set<Int64> {
        get { host.enabledCourseIDs }
        set { host.enabledCourseIDs = newValue }
    }
    private var isPreparingCourseList: Bool {
        get { host.isPreparingCourseList }
        set { host.isPreparingCourseList = newValue }
    }
    private var accountState: AccountState {
        get { host.accountState }
        set { host.accountState = newValue }
    }
    private var isLoadingCourses: Bool { host.isLoadingCourses }
    private var courseListFreshness: CourseListFreshness {
        get { host.courseListFreshness }
        set { host.courseListFreshness = newValue }
    }
    private var courseLoadError: BilingualText? {
        get { host.courseLoadError }
        set { host.courseLoadError = newValue }
    }
    private var scopeWriteTask: Task<Void, Never>? {
        get { host.scopeWriteTask }
        set { host.scopeWriteTask = newValue }
    }
    private var courseListStore: CourseListSnapshotStore { host.courseListStore }
    private var courses: [RemoteCourseSummary] {
        get { host.courses }
        set { host.courses = newValue }
    }
    private var lastRunCourses: [RemoteCourseSummary] {
        get { host.lastRunCourses }
        set { host.lastRunCourses = newValue }
    }
    private var courseListVisibilityDeferred: Bool {
        get { host.courseListVisibilityDeferred }
        set { host.courseListVisibilityDeferred = newValue }
    }
    private var courseListEpoch: Int {
        get { host.courseListEpoch }
        set { host.courseListEpoch = newValue }
    }
    private var hasStoredCredential: Bool {
        get { host.hasStoredCredential }
        set { host.hasStoredCredential = newValue }
    }
    private var recoveryBlocked: Bool { host.recoveryBlocked }
    private var rootURL: URL? { host.rootURL }
    private var database: SyncDatabase? { host.database }
    private var status: String {
        get { host.status }
        set { host.status = newValue }
    }
    private var credentialVault: CredentialVault { engineHost.credentialVault }
    private var engineHost: EngineHost { host.engineHost }
    private var notificationCoordinator: SyncNotificationCoordinator { host.notificationCoordinator }
    private var isSigningOut: Bool {
        get { host.isSigningOut }
        set { host.isSigningOut = newValue }
    }
    private var bootstrapTask: Task<Void, Never>? { host.bootstrapTask }
    private var syncState: AppSyncState { host.syncState }
    private func publishSyncState(_ newState: AppSyncState) { host.publishSyncState(newState) }
    private func configureBackgroundScheduler() { host.configureBackgroundScheduler() }
    private func setLoadingCourses(_ loading: Bool) { host.setLoadingCourses(loading) }
    private func applyCourseState() { host.applyCourseState() }
    private func applyAccountInfo() { host.applyAccountInfo() }
    private func seedWatchSummariesIfNeeded() { host.seedWatchSummariesIfNeeded() }
    private func waitForOrganizeMove() async { await host.waitForOrganizeMove() }
    private func loseAccountOnScreen() { host.loseAccountOnScreen() }
    private var engineAccountEpoch: UInt64 { host.engineAccountEpoch }
    private var isSyncActive: Bool { host.isSyncActive }
    private var organizeMoveInProgress: Bool { host.organizeMoveInProgress }
    private var operationDefaults: UserDefaults { engineHost.defaults }
    private var recordings: RecordingsController { host.recordings }
    private var recordingsIfCreated: RecordingsController? { host.recordingsIfCreated }
    private var menu: MenuBarPresenter { host.menu }
    private var courseFiles: CourseFiles { host.courseFiles }
    private var terminal: TerminalService { host.terminal }
#if DEBUG
    private var isTestController: Bool { host.isTestController }
#endif
#if DEBUG
    private var courseLoadTaskForTesting: Task<Void, Never>? {
        get { host.courseLoadTaskForTesting }
        set { host.courseLoadTaskForTesting = newValue }
    }
#endif
#if DEBUG
    private var courseListPruneForTesting: Task<Void, Never>? {
        get { host.courseListPruneForTesting }
        set { host.courseListPruneForTesting = newValue }
    }
#endif

    /// Forgets the stored token so another account, or another university, can be connected.
    /// The sync folder, its files and the course selection stay as they are; the Recordings
    /// feature is turned off and its Polimi session deleted, and so is the saved course list.
    /// A token that cannot be read is deleted too, unread (#857).
    func signOut() async {
        guard AccountPresentation.showsSignOut(hasStoredCredential: hasStoredCredential, credentialUnreadable: host.credentialUnreadable),
              !isSyncActive, !organizeMoveInProgress, !isAuthenticating, !isVerifying, !isLoadingCourses, !isSigningOut else { return }
        // Until the engine answers, nothing that uses the token may start.
        isSigningOut = true
        defer { isSigningOut = false }
        guard engineHost.submit(.signOut) == .ok else { return }
        await engineHost.settle()
        // An unreadable token reads "not connected" before the deletion too.
        guard engineHost.viewState.accountState == .notConnected, !engineHost.viewState.credentialUnreadable else {
            publishSyncState(.failed(.local(BilingualText("Impossibile eliminare il token salvato. Riprova a disconnetterti.", "Couldn't remove the stored token. Try disconnecting again."))))
            return
        }
        courseFiles.reset()
        queueStatementCacheClear()
        await credentialVault.invalidate()
        notificationCoordinator.clearFailure()
        siteInfo = nil
        menu.clearIdentity()
        retireAccount()
        courseLoadError = nil
        hasStoredCredential = false
        accountState = .notConnected
        host.followEngine(nil)
        configureBackgroundScheduler()
        // Whether or not it was on in this launch: a session saved in an earlier one goes too.
        recordings.turnOff()
    }

    func startLogin() {
        guard !isAuthenticating, !isVerifying, !organizeMoveInProgress, !isSigningOut else { return }
        authenticationFeedback = nil
        isAuthenticating = true; status = tr("Autenticazione \(selectedSite.displayName) in corso…", "Signing in to \(selectedSite.displayName)…")
#if DEBUG
        if isTestController { return }
#endif
        loginWindow = LoginWindowController(site: selectedSite) { [weak self] result, polimiCookies in _ = self?.completeLogin(result, polimiCookies: polimiCookies) }
        loginWindow?.showWindow(nil)
    }

    func selectUniversity(_ university: MoodleUniversity) {
        guard !hasStoredCredential, !isAuthenticating, !isVerifying, !organizeMoveInProgress else { return }
        selectSite(OnboardingModel.site(for: university, current: selectedSite))
    }

    func selectSite(_ site: MoodleSite) {
        // The engine refuses a change while it holds an account, which the controller can miss (a launch
        // with blocked recovery): refused here, before anything shown or saved is touched.
        guard !hasStoredCredential, !isAuthenticating, !isVerifying, !organizeMoveInProgress, !isSigningOut, site != selectedSite else { return }
        guard engineHost.engine.snapshot().account.state == .notConnected,
              engineHost.submit(.updateSettings([.moodleSite(site.id)])) == .ok else {
            // The picker goes back to the old university: say why.
            authenticationFeedback = engineHost.engine.snapshot().account.credentialUnreadable
                ? AppFailure.credentialUnavailable.bilingualDetail : WeBeepAuthenticationController.busyFolderMessage
            return
        }
        authenticationFeedback = nil
        courseFiles.reset()
        menu.clearIdentity()
        selectedSite = site
        apiClient = WeBeepAPIClient(policy: site.serverPolicy)
        siteInfo = nil
        retireAccount()
        // Recordings exist only for Polimi, and a Polimi session must not wait for the next
        // Polimi account.
        recordings.turnOff()
        // Course ids belong to one site: the engine clears the selection and turns the previous
        // site's records of this folder off, exclusions kept, before its next list is confirmed.
        enabledCourseIDs = []
        queueStatementCacheClear()
        configureBackgroundScheduler()
    }

    /// Orders cache invalidation after pending scope writes and before subsequent syncs.
    func queueStatementCacheClear() {
        guard let database else { return }
        let previousWrite = scopeWriteTask
        scopeWriteTask = Task { await previousWrite?.value; await database.clearStatementCache() }
    }

    @discardableResult func validateConnection() -> Task<Void, Never>? {
        guard !AppPreferences.isUIPreview, !isVerifying, !isAuthenticating, !organizeMoveInProgress, !isSigningOut else { return nil }
        host.verificationMessage = nil
        isVerifying = true; status = tr("Verifica connessione \(selectedSite.platformName) in corso…", "Checking the \(selectedSite.platformName) connection…")
        let account = engineAccountEpoch
        let checking = status
        return Task { [weak self] in
            defer {
                // A refused or dropped check publishes nothing: what was on screen before comes back.
                if let self, self.status == checking { self.publishSyncState(self.syncState) }
                self?.isVerifying = false
            }
            do {
                guard let self else { return }
                let owner = self.host
                defer { withExtendedLifetime(owner) {} }
                // A token that cannot be read or written back is reported here.
                _ = try await self.credentialVault.load()
                let check = await self.engineHost.verifyCredential()
                // The launch could not read the token, so nothing of the account is on screen yet.
                if !self.hasStoredCredential {
                    let engineAccount = self.engineHost.engine.snapshot().account
                    if engineAccount.credentialUnreadable { return self.host.followEngine(nil) }
                    if engineAccount.state == .notConnected { return self.loseAccountOnScreen() }
                    self.host.showStoredCredential()
                    self.loadCourses()
                }
                switch check {
                case .verified:
                    self.applyAccountInfo()
                    self.accountState = .connected
                    self.notificationCoordinator.clearFailure()
                    self.host.followEngine(nil)
                    self.configureBackgroundScheduler()
                case .failed(let error?): throw error
                case .failed, .running: throw SyncDatabaseError.execution
                case nil: break
                }
            } catch let error as WeBeepAPIError {
                await self?.handleServiceFailure(error, account: account)
            } catch let error as CredentialStorageError {
                await self?.handleCredentialStorageError(error, account: account)
            } catch {
                self?.verificationFailed(BilingualText("Non è stato possibile verificare la piattaforma. Riprova più tardi.", "The platform couldn't be verified. Try again later."))
            }
        }
    }

    func loadCourses() {
        guard !AppPreferences.isUIPreview else { return }
        guard !recoveryBlocked else { isPreparingCourseList = false; return }
        guard accountState == .connected, hasStoredCredential, !isSigningOut else { isPreparingCourseList = false; return }
        // A load already running answers this request too.
        guard !isLoadingCourses else { isPreparingCourseList = false; return }
        guard !isSyncActive else {
            // Started when the sync ends (`runFinished`), so a window opened during a sync does
            // not stay on an empty or unconfirmed list (#98).
            if courseListFreshness != .current { isPreparingCourseList = true }
            return
        }
        isPreparingCourseList = false
        // Hidden while the new attempt runs (the page shows it loading).
        courseLoadError = nil
        setLoadingCourses(true)
        let task = Task { [weak self] in
            guard let self else { return }
            let owner = self.host
            defer { withExtendedLifetime(owner) {} }
            await self.bootstrapTask?.value
            let account = self.engineAccountEpoch
            do {
                // The engine says nothing of a token it cannot write back; the controller reports it.
                _ = try await self.credentialVault.load()
            } catch let error as CredentialStorageError {
                self.setLoadingCourses(false)
                await self.handleCredentialStorageError(error, account: account)
                return
            } catch {}
            _ = await self.engineHost.refreshCourses()
            self.applyCourseState()
        }
#if DEBUG
        courseLoadTaskForTesting = task
#else
        _ = task
#endif
    }

    /// Deletes the saved course list once it is older than 30 days, without retiring the account
    /// (#98, PR #138). The engine does it at launch; this is for a sync that runs much later, so the
    /// age limit holds for a user who never opens the window.
    func pruneExpiredCourseList() {
        guard !AppPreferences.isUIPreview else { return }
        let task = Task.detached(priority: .utility) { [courseListStore] in
            if await courseListStore.removeIfExpired() {
                BeepbarLog.lifecycle.notice("Saved course list removed reason=expired")
            }
        }
#if DEBUG
        courseListPruneForTesting = task
#else
        _ = task
#endif
    }

    /// Drops what this controller keeps for an account that is going away (sign-out, another
    /// university, a new sign-in, the stored credential gone). The engine forgets the list and its
    /// saved copy; `keepingList` leaves on screen what it kept.
    func retireAccount(keepingList: Bool = false) {
        courseListEpoch += 1
        terminal.forgetRuns()
        host.choices.forget()
        // The account goes: its last fetched enrollments go with it (memory only).
        lastRunCourses = []
        isPreparingCourseList = false
        courseListVisibilityDeferred = false
        if keepingList {
            applyCourseState()
        } else {
            courses = []
            courseListFreshness = .unknown
        }
    }

    /// `polimiCookies` are the Polimi cookies the sign-in window's store held when the token
    /// arrived (empty for Unipd and when the window had none); they only become Recordings'
    /// session candidate once the token is validated and stored (#234), never before.
    @discardableResult func completeLogin(_ result: Result<URL, LoginWindowError>, polimiCookies: [HTTPCookie] = []) -> Task<Void, Never>? {
        guard !organizeMoveInProgress, !isSigningOut else { return nil }
        loginWindow = nil
        authenticationFeedback = nil
        // A cancelled or failed login leaves the current account and its course list untouched.
        guard case let .success(callback) = result, let token = LoginCallback.parse(callback) else {
            isAuthenticating = false
            authenticationFeedback = BilingualText("Accesso a \(selectedSite.platformName) annullato o callback non valido.", "Sign-in to \(selectedSite.platformName) cancelled or invalid callback.")
            return nil
        }
        isAuthenticating = true
        // Who the saved sync result belongs to, asked before the engine changes account.
        let previousUserID = siteInfo?.userID ?? engineHost.viewState.userID
        return Task { [weak self] in
            defer { self?.isAuthenticating = false }
            guard let self else { return }
            let owner = self.host
            defer { withExtendedLifetime(owner) {} }
            // The engine validates the token and stores it.
            let signedIn = await self.engineHost.signIn(callbackURL: callback)
            let account = self.engineHost.viewState
            guard signedIn, let userID = account.userID else {
                // A refused sign-in (a folder move in the engine) leaves no feedback of its own.
                self.authenticationFeedback = account.authenticationFeedback ?? WeBeepAuthenticationController.busyFolderMessage
                return
            }
            // This attempt's token is the one the engine stored.
            await self.credentialVault.adopt(token)
            let siteInfo = WeBeepSiteInfo(userID: userID, siteURL: self.selectedSite.baseURL,
                                          availableFunctions: account.availableFunctions, fullName: account.accountFullName)
            self.queueStatementCacheClear()
            // Only a sign-in that succeeded replaces the previous account's state. A saved result
            // stays for the same account; the course list saved for the previous sign-in does not,
            // as the new token has its own fingerprint (#98). With no account known here, as after a
            // relaunch with an expired sign-in, the engine compares with what is on disk (#464).
            var kept = previousUserID == userID
            if previousUserID == nil { kept = await self.engineHost.engine.lastSignInKeptSavedResults }
            if !kept { self.menu.clearIdentity() }
            self.retireAccount(keepingList: true)
            self.siteInfo = siteInfo
            // After `siteInfo`, whose change runs the account-change cleanup in Recordings:
            // that cleanup drops a previous account's candidate, so the new one must come
            // after it or it would be discarded with the old (#234). Polimi only, with the
            // feature on; the controller is not created for anyone else.
            // The engine is back on by itself after a logout; the saved summaries are read again here, as
            // `siteInfo`'s seed may have run while the feature was off.
            if self.selectedSite.university == .polimi, RecordingsController.isSwitchedOn(in: self.operationDefaults) {
                self.seedWatchSummariesIfNeeded()
            }
            if self.selectedSite.university == .polimi, !polimiCookies.isEmpty,
               RecordingsController.isSwitchedOn(in: self.operationDefaults) {
                self.recordings.offerSessionCandidate(polimiCookies, owner: siteInfo.userID)
            }
            self.hasStoredCredential = true
            self.accountState = .connected
            self.notificationCoordinator.clearFailure()
            self.host.followEngine(nil)
            self.configureBackgroundScheduler()
            self.loadCourses()
            // Retiring the previous sign-in took the rows off screen, after the engine had already
            // published this one's folder: the same account reads them again here (#918 R01).
            self.host.choices.reload()
        }
    }

    func handleServiceFailure(_ error: WeBeepAPIError, account: UInt64) async {
        switch SyncServiceFailure(error) {
        case .authenticationExpired: await expireCredential(account: account)
        case .connectivity: verificationFailed(AppFailure.connectivity.bilingualDetail)
        case .serviceUnavailable: verificationFailed(AppFailure.serviceUnavailable.bilingualDetail)
        case .incompatibleResponse: verificationFailed(AppFailure.incompatibleResponse.bilingualDetail)
        }
    }

    /// A «Verifica» that could not tell says so beside the button. The icon and the last result
    /// stay as the engine has them.
    private func verificationFailed(_ message: BilingualText) {
        host.followEngine(nil)
        host.verificationMessage = message
    }

    /// `account`: the engine's account epoch when the rejected request started.
    func expireCredential(account accountEpoch: UInt64) async {
        let epoch = courseListEpoch
        await credentialVault.invalidate()
        // The engine can hold a new sign-in before this controller has finished taking it over.
        guard courseListEpoch == epoch, engineAccountEpoch == accountEpoch else { return }
        engineHost.submit(.expireCredential(epoch: accountEpoch))
        await engineHost.settle()
        guard courseListEpoch == epoch, engineAccountEpoch == accountEpoch else { return }
        accountState = .expired
        host.followEngine(nil)
        configureBackgroundScheduler()
    }

    func handleCredentialStorageError(_ error: CredentialStorageError, account accountEpoch: UInt64) async {
        let epoch = courseListEpoch
        await credentialVault.invalidate()
        await waitForOrganizeMove()
        guard courseListEpoch == epoch, engineAccountEpoch == accountEpoch else { return }
        let reported: CredentialStoreError = switch error {
        case .absent: .absent
        case .corrupt: .corrupt
        case .write: .write
        }
        engineHost.submit(.credentialStorageFailed(reported, epoch: accountEpoch))
        await engineHost.settle()
        // A sign-in that finished before the engine ran the report makes it drop it, and stays.
        guard courseListEpoch == epoch,
              error == .write || engineHost.engine.snapshot().account.state == .notConnected else { return }
        switch error {
        case .absent, .corrupt:
            loseAccountOnScreen()
        case .write:
            if engineHost.viewState.credentialUnreadable { host.credentialUnreadable = true }
            publishSyncState(.failed(.credentialUnavailable))
            configureBackgroundScheduler()
        }
    }
}
