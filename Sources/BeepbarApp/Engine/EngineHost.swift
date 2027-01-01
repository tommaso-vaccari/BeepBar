import AppKit
import BeepbarCore
import BeepbarEngine
import Foundation

/// Builds `BeepbarEngine` over the Mac adapters and turns its snapshots into the changes the
/// controller publishes (#464).
///
/// Constructing it is the engine's launch: the first one on an installation records, from the stored
/// token and the 4.0.x account file, what may be bound to the folder without asking (#581). Construct
/// it before anything can change the site, the folder or the token, and never over real data from a
/// test or a preview.
@MainActor final class EngineHost {
    /// Everything that reaches outside. What holds user data has no default.
    struct Dependencies {
        var defaults: UserDefaults
        /// The folder that contains `Beepbar/`, that is `~/Library/Application Support`.
        var applicationSupport: URL
        /// The app side's cached reading of the token. Nothing is read before its first `load`.
        var credentialVault: CredentialVault
        var clock: any EngineClock = SystemEngineClock()
        var network: any NetworkStatus = MacNetworkStatus()
        var power: any PowerStatus = MacPowerStatus()
        var log: any EngineLog = MacEngineLog()
        var rootAccess: any RootAccess = MacRootAccess()
        /// Whatever else works on the folder must take the same gate.
        var gate = RootOperationGate()
        /// Asked once per site.
        var apiClient: @Sendable (MoodleSite) -> WeBeepAPIClient = { WeBeepAPIClient(policy: $0.serverPolicy) }
        var downloader: @Sendable (WeBeepAPIClient) -> RemoteDownloader = { RemoteDownloader(policy: $0.policy) }
        /// Replaces the default file store of the course file actions, e.g. with a fake Trash.
        var materialsFileStore: FileStore?
        /// Replaces the sync over the folder, e.g. with a scripted one.
        var syncRunner: (@Sendable (MoodleSite) -> any SyncRunner)?
        /// `nil`: the token file in `applicationSupport`.
        var credentials: (any CredentialStore)?
        /// `nil`: `sync.sqlite` in `applicationSupport`. The controller passes its own, so both
        /// sides work on one connection.
        var database: LazySyncDatabase?
        /// `nil`: the saved course list beside the database.
        var courseListCache: CourseListSnapshotStore?
        /// The adapters of the lecture recordings; `nil`: the engine answers `.unsupported`, and reads and writes nothing of them.
        var recordings: RecordingsPlatform?
    }

    /// What the mapping reads of a snapshot. Unchanged (a sync's progress, a notification), there is
    /// nothing to map.
    private struct Inputs: Equatable {
        let language: AppLanguage
        let settings: EngineSettings
        let account: AccountSnapshot
        let courses: CoursesSnapshot
        let root: RootSnapshot
        /// All of the sync state the mapping reads.
        let credentialUnavailable: Bool
        let signIn: SignInSnapshot
        /// Unchanged listings share their storage, so comparing them costs nothing.
        let materials: MaterialsSnapshot
        let organize: OrganizeSnapshot?
        let moduleFolders: ModuleFoldersSnapshot?

        init(_ snapshot: EngineSnapshot) {
            language = snapshot.language
            settings = snapshot.settings
            account = snapshot.account
            courses = snapshot.courses
            root = snapshot.root
            credentialUnavailable = snapshot.sync.phase == .failed(.credentialUnavailable)
            signIn = snapshot.signIn
            materials = snapshot.materials
            organize = snapshot.organize
            moduleFolders = snapshot.moduleFolders
        }
    }

    let engine: BeepbarEngine
    /// The store the engine reads its settings from.
    let defaults: UserDefaults
    /// What the app side reads the token through, for the player and the checks the engine does not report.
    let credentialVault: CredentialVault
    /// The agent command line of this engine (#601), made by the first agent command and kept for
    /// its cache, limits and operations. Until then the app holds nothing for it.
    private let agent = AgentCLIReference()
    /// Set by the controller, before any agent command: without a dialog nothing can enrol (#602).
    let confirmations = AgentConfirmations()
    private let makeAgent: @MainActor (AgentCLIPlayer?) async -> AgentCLI?
    /// What `recordings play` opens a lecture with. Set before the first agent command: the CLI
    /// keeps the one it was made with.
    var agentPlayer: AgentCLIPlayer?
    /// Current from the start: a host takes its initial values from here, then sets `onChange` in the
    /// same main-actor turn.
    private(set) var viewState: EngineViewState
    var onChange: (@MainActor (EngineViewChange) -> Void)?
    /// The recordings screens' input, delivered when it changes. Commands go back through `submit(.recordings(_:))`.
    var onRecordings: (@MainActor (RecordingsSnapshot) -> Void)? {
        didSet { onRecordings?(recordingsSnapshot) }
    }
    private(set) var recordingsSnapshot: RecordingsSnapshot
    /// The engine's account changed, in any way: also one that `viewState` does not show, such as the same person
    /// back after a sign-out. Called on assignment too, for what the launch found.
    var onAccount: (@MainActor () -> Void)? {
        didSet { onAccount?() }
    }
    /// The study timer (#951), delivered when it changes and on assignment (a session restored at launch).
    var onStudyTimer: (@MainActor (StudyTimerSnapshot) -> Void)? {
        didSet { onStudyTimer?(studyTimer) }
    }
    private(set) var studyTimer: StudyTimerSnapshot
    /// The snapshots nobody listens to: the engine reads the lists after a sync and at launch by itself, and the
    /// menu takes them from here while no view model exists.
    var onUnheardRecordings: (@MainActor (RecordingsSnapshot) -> Void)?
    /// The last values delivered of the models that are not part of `viewState`.
    private var sync: SyncStatusSnapshot
    /// Changes come with a `.sync` change, so what reads it is redrawn with the state.
    var lastSyncAt: Date? { sync.lastSyncAt }
    private var choices: ChoicesSnapshot
    private var fileNewsSeen: FileNewsSeen
    private var notifications: NotificationsSnapshot
    private let needsOnboardingAtLaunch: Bool
    private var inputs: Inputs
    private var mirror: EngineSnapshotMirror?
    private let shutdownReady: AsyncStream<Void>
    private var waiters: [Int: (isDone: (EngineSnapshot) -> Bool, continuation: CheckedContinuation<Void, Never>)] = [:]
    private var waiterCount = 0
    /// `.wait` commands accepted, and `.completeLogin` commands accepted: the engine numbers them
    /// in this order.
    private var waitsRequested = 0
    private var signInAttempts: UInt64 = 0
    /// Values the app changed itself that the engine has not run yet, each with the barrier that
    /// says it has: until then an older value must not replace the newer local one.
    private var held: [MirroredValue: Int] = [:]
    /// Ends when the engine has shut down; set by the first `stop()`, whatever it returned.
    private(set) var shutdown: Task<Void, Never>?
    private var stoppedWithWorkPending = false

    /// Reads a few preferences, the token and the account file; opens no database, reads no saved
    /// list and asks the network nothing.
    init(_ dependencies: Dependencies, enqueue: @escaping EngineSnapshotMirror.Enqueue = { action in Task { @MainActor in action() } }) {
        let launch = Self.resolveLaunchPreferences(in: dependencies.defaults)
        let link = EngineLink()
        let applicationSupport = dependencies.applicationSupport
        let directory = AppPreferences.installedDatabaseDirectory(applicationSupport: applicationSupport)
        // The database is opened by the first use, off the main actor.
        let database = dependencies.database ?? LazySyncDatabase(url: directory.appendingPathComponent("sync.sqlite"))
        let clients = SiteClients(dependencies.apiClient)
        let engine = BeepbarEngine(config: EngineConfig(language: launch.language),
                                   platform: Self.platform(dependencies, database: database, clients: clients, link: link))
        link.engine = engine
        self.engine = engine
        defaults = dependencies.defaults
        credentialVault = dependencies.credentialVault
        let downloader = dependencies.downloader
        makeAgent = { [weak engine, confirmations] player in
            // Without the database a download could not tell the sync folders it must stay out of.
            guard let opened = try? await database.database(), let engine else { return nil }
            var changed: (@Sendable () -> Void)?
            var openPage: (@Sendable (URL) async -> Bool)?
            if confirmations.dialog != nil {
                changed = { Task { @MainActor in await confirmations.dialog?.refresh() } }
                openPage = { url in await MainActor.run { confirmations.openPage(url) } }
            }
            return AgentCLI(engine: engine, database: opened, downloadsFolder: Self.defaultAgentDownloadFolder,
                            logFile: directory.appendingPathComponent("agent-cli.log"),
                            moodle: { clients.api($0) }, downloader: { downloader(clients.api($0)) },
                            confirmationsChanged: changed, openPage: openPage, enrolment: { clients.api($0) }, player: player)
        }
        needsOnboardingAtLaunch = launch.needsOnboarding
        let snapshot = engine.snapshot()
        inputs = Inputs(snapshot)
        sync = snapshot.sync
        choices = snapshot.choices
        fileNewsSeen = snapshot.fileNewsSeen
        notifications = snapshot.notifications
        recordingsSnapshot = snapshot.recordings
        studyTimer = snapshot.studyTimer
        viewState = EngineViewState(snapshot, needsOnboardingAtLaunch: launch.needsOnboarding)
        let (ready, continuation) = AsyncStream.makeStream(of: Void.self)
        shutdownReady = ready
        let agent = agent
        let mirror = EngineSnapshotMirror(source: engine, enqueue: enqueue, onEvent: { _, event, _, _ in
            if event == .shutdownReady { continuation.finish() }
            // A sign-out or another account stops an agent download in transfer at once.
            if event == .account, let cli = agent.cli { Task { await cli.accountChanged() } }
        }) { [weak self] in
            self?.apply($0)
        }
        self.mirror = mirror
        mirror.start()
    }

    /// The one already made, if any: asking for a pending confirmation must not make one.
    var madeAgentCLI: AgentCLI? { agent.cli }

    nonisolated static var defaultAgentDownloadFolder: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("BeepBar", isDirectory: true)
    }

    /// Where agent downloads go. Chosen in Settings only; no command names a folder.
    var agentDownloadFolder: URL {
        get {
            guard let path = defaults.string(forKey: AgentCLI.exportFolderSettingsKey), !path.isEmpty else { return Self.defaultAgentDownloadFolder }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        set { defaults.set(newValue.path, forKey: AgentCLI.exportFolderSettingsKey) }
    }

    /// `nil` when the sync database cannot be opened; asked again by the next command.
    func agentCLI() async -> AgentCLI? {
        if let cli = agent.cli { return cli }
        guard let made = await makeAgent(agentPlayer) else { return nil }
        // Another command may have made one meanwhile: there is only one.
        if let cli = agent.cli { return cli }
        agent.cli = made
        return made
    }

    /// The only way to send a command: it numbers the sign-ins and the barriers.
    @discardableResult
    func submit(_ command: EngineCommand) -> EngineStatus {
        let status = engine.submit(command)
        guard status == .ok else { return status }
        switch command {
        case .wait: waitsRequested += 1
        case .completeLogin: signInAttempts += 1
        default: break
        }
        hold(MirroredValue.changed(by: command))
        return status
    }

    /// A barrier behind the command just accepted: once it has run, so has the command, whether the
    /// engine applied or refused it.
    private func hold(_ values: [MirroredValue]) {
        guard !values.isEmpty, engine.submit(.wait(until: .distantPast)) == .ok else { return }
        waitsRequested += 1
        for value in values { held[value] = waitsRequested }
    }

    /// The values whose last local change the engine has now run.
    private func release(waitsCompleted: Int) -> [MirroredValue] {
        guard !held.isEmpty else { return [] }
        let released = MirroredValue.allCases.filter { held[$0].map { $0 <= waitsCompleted } ?? false }
        for value in released { held[value] = nil }
        return released
    }

    /// Returns when every command already submitted has run and `viewState` shows its outcome.
    /// Work a command only starts (a sign-in's validation) is not waited for.
    func settle() async {
        guard submit(.wait(until: .distantPast)) == .ok else { return }
        let target = waitsRequested
        await wait { $0.waitsCompleted >= target }
    }

    /// Returns once the course files asked for have been read.
    func finishMaterialsReads() async {
        await settle()
        await wait { $0.materials.loadingCourseID == nil && $0.materials.listingCourseIDs.isEmpty }
    }

    /// Returns once the file action is over; the listing it asked for again can still be under way.
    func finishMaterialsAction() async {
        await settle()
        await wait { !$0.materials.isBusy }
    }

    /// Returns once no journaled folder move is going.
    func finishFolderMove() async {
        await wait { !$0.isMovingFolders }
    }

    /// Asks for the course list and returns once no request is in flight, with `viewState` showing
    /// how it ended. One already in flight is joined. Anything but `.ok` means nothing was asked;
    /// `.ok` can still be a refusal of the engine's actor, which `viewState` shows as a list that is
    /// not current.
    @discardableResult
    func refreshCourses() async -> EngineStatus {
        let status = submit(.refreshCourses)
        guard status == .ok else { return status }
        await settle()
        await finishCourseRefresh()
        return .ok
    }

    /// Returns once no course list request is in flight.
    func finishCourseRefresh() async {
        await wait { !$0.courses.isLoading }
    }

    /// Returns once `operationID` is no longer the active run, with its changes delivered.
    func finishRun(_ operationID: UUID) async {
        await wait { $0.sync.activeOperationID != operationID }
    }

    /// Returns once the recordings lists a run asked for have been read, or dropped.
    func finishRecordingsRefresh() async {
        await wait { !$0.recordings.isRefreshingAfterSync }
    }

    /// Returns once no recovery or choice is being carried out.
    func finishChoiceWork() async {
        await wait { !$0.choices.isRecovering && $0.choices.resolvingID == nil }
    }

    /// Asks Moodle about the stored token and returns its answer; `nil` when nothing was asked.
    func verifyCredential() async -> CredentialCheck? {
        guard submit(.verifyCredential) == .ok else { return nil }
        await settle()
        await wait { $0.account.credentialCheck != .running }
        return engine.snapshot().account.credentialCheck
    }

    /// Submits a sign-in and returns once it is over: `true` if this very attempt signed in.
    func signIn(callbackURL: URL) async -> Bool {
        guard submit(.completeLogin(callbackURL: callbackURL, cookies: [])) == .ok else { return false }
        let attempt = signInAttempts
        await wait { $0.signIn.succeeded == attempt || ($0.signIn.attempts >= attempt && !$0.account.isAuthenticating) }
        return viewState.signIn.succeeded == attempt
    }

    /// Cancelling the waiting task ends the wait; the engine's own work goes on.
    private func wait(until isDone: @escaping (EngineSnapshot) -> Bool) async {
        guard shutdown == nil else { return }
        let current = engine.snapshot()
        if isDone(current) { return apply(current) }
        waiterCount += 1
        let id = waiterCount
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() } else { waiters[id] = (isDone, continuation) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.waiters.removeValue(forKey: id)?.continuation.resume() }
        }
    }

    /// Shows what the engine holds now, without waiting for the mirror.
    func applyCurrent() { apply(engine.snapshot()) }

    func apply(_ snapshot: EngineSnapshot) {
        guard shutdown == nil else { return }
        let released = release(waitsCompleted: snapshot.waitsCompleted)
        var changes: [EngineViewChange] = []
        let next = Inputs(snapshot)
        if next != inputs {
            // "Allow agents", the account or the site may have gone: an open question is read again.
            if agent.cli != nil, next.settings != inputs.settings || next.account != inputs.account {
                Task { await confirmations.dialog?.refresh() }
            }
            let accountChanged = next.account != inputs.account
            inputs = next
            let state = EngineViewState(snapshot, needsOnboardingAtLaunch: needsOnboardingAtLaunch)
            changes = state.changes(from: viewState)
            viewState = state
            if accountChanged { onAccount?() }
        }
        if !held.isEmpty || !released.isEmpty {
            changes.removeAll { change in MirroredValue(change).map { held[$0] != nil || released.contains($0) } ?? false }
        }
        // A released value is delivered even if the engine's did not change: after a refusal it is
        // what corrects the local one.
        for change in released.map({ $0.change(in: viewState) }) + changes { onChange?(change) }
        // After the state above: a result is applied over the account and folder it belongs to. Equal
        // values (the arrays share their storage) cost nothing, so progress stays cheap.
        if snapshot.sync != sync {
            sync = snapshot.sync
            onChange?(.sync(sync))
        }
        // After the result it speaks of, so that a mark is never compared with the summary before.
        if snapshot.fileNewsSeen != fileNewsSeen {
            fileNewsSeen = snapshot.fileNewsSeen
            onChange?(.fileNewsSeen(fileNewsSeen))
        }
        if snapshot.choices != choices {
            choices = snapshot.choices
            onChange?(.choices(choices))
        }
        if snapshot.notifications != notifications {
            notifications = snapshot.notifications
            onChange?(.notifications(notifications))
        }
        if snapshot.recordings != recordingsSnapshot {
            recordingsSnapshot = snapshot.recordings
            if let onRecordings { onRecordings(recordingsSnapshot) }
            else { onUnheardRecordings?(recordingsSnapshot) }
        }
        if snapshot.studyTimer != studyTimer {
            studyTimer = snapshot.studyTimer
            onStudyTimer?(studyTimer)
        }
        guard !waiters.isEmpty else { return }
        for (id, waiter) in waiters where waiter.isDone(snapshot) {
            waiters[id] = nil
            waiter.continuation.resume()
        }
    }

    /// For `prepareForTermination`: asks the engine to stop and returns at once, with no I/O, lock or
    /// wait. `nil` when the engine had nothing pending (`requestShutdown`), so the quit can go on at
    /// once. Otherwise accepted commands still run, and the task ends when they have landed and the
    /// settings are flushed; it needs no main actor, and the quit keeps its own time bound on it.
    @discardableResult
    func stop() -> Task<Void, Never>? {
        if let shutdown { return stoppedWithWorkPending ? shutdown : nil }
        stoppedWithWorkPending = engine.requestShutdown()
        // Agent downloads stop too. Not waited for: they stage their files, so a quit leaves no half file.
        if let cli = agent.cli { Task.detached { await cli.shutdown() } }
        for waiter in waiters.values { waiter.continuation.resume() }
        waiters = [:]
        let ready = shutdownReady
        // Keeps the host, and so the observer that hears `.shutdownReady`, alive until then.
        let task = Task.detached { [self] in
            for await _ in ready {}
            withExtendedLifetime(self) {}
        }
        shutdown = task
        return stoppedWithWorkPending ? task : nil
    }

    // MARK: Construction

    /// What 4.0.x decides and writes back at every launch before anything reads the settings.
    private static func resolveLaunchPreferences(in defaults: UserDefaults) -> (needsOnboarding: Bool, language: AppLanguage) {
        let completed = defaults.bool(forKey: EngineSettings.Key.onboardingCompleted)
        var existingRoot: URL?
        // The folder is examined only for an install not yet marked complete.
        if !completed, let path = defaults.string(forKey: EngineSettings.Key.rootPath), !path.isEmpty {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue { existingRoot = url }
        }
        let needsOnboarding = AppPreferences.resolveNeedsOnboarding(
            existingRootURL: existingRoot, onboardingAlreadyCompleted: completed)
        if existingRoot != nil { AppPreferences.markOnboardingCompletedAtLaunch(in: defaults) }
        let language = AppPreferences.resolveLanguage(
            stored: defaults.string(forKey: EngineSettings.Key.language), needsOnboarding: needsOnboarding)
        let interval = EngineSettings.validatedAutomaticInterval(defaults.object(forKey: EngineSettings.Key.autoSyncInterval) as? Int)
        AppPreferences.persistLaunchPreferences(language: language, automaticInterval: interval, in: defaults)
        return (needsOnboarding, language)
    }

    private static func platform(_ dependencies: Dependencies, database: LazySyncDatabase, clients: SiteClients, link: EngineLink) -> EnginePlatform {
        let applicationSupport = dependencies.applicationSupport
        let directory = AppPreferences.installedDatabaseDirectory(applicationSupport: applicationSupport)
        let services = EngineRootServices(database: database, gate: dependencies.gate)
        let downloader = dependencies.downloader
        let runner: @Sendable (MoodleSite) -> any SyncRunner = { site in
            let api = clients.api(site)
            return services.runner(apiClient: api, downloader: downloader(api))
        }
        return EnginePlatform(
            clock: dependencies.clock, settings: UserDefaultsSettingsStore(dependencies.defaults),
            credentials: dependencies.credentials ?? FileCredentialStore(directory: directory), network: dependencies.network, power: dependencies.power,
            log: dependencies.log, accountValidator: { clients.api($0) }, courseAPI: { clients.api($0) },
            courseListCache: dependencies.courseListCache ?? CourseListSnapshotStore { directory }, courseScopes: services.scopes, rootAccess: dependencies.rootAccess,
            syncRunner: dependencies.syncRunner ?? runner,
            materials: services.materials(fileStore: dependencies.materialsFileStore), courseFolders: { services.folders(apiClient: clients.api($0)) },
            recordings: dependencies.recordings,
            priorAccount: MacPriorAccount.provider(applicationSupport: { applicationSupport }),
            // The system scheduler retries on the Mac: no resident network monitor.
            watchesNetworkForSchedule: false,
            // The Mac never sends `.showHome`, and asks again for any listing the engine drops (#744).
            dropsListingsAfterRun: false)
    }
}

/// A value the app assigns as soon as it asks the engine to change it. To mirror another one add
/// its case here, with the commands that change it: `EngineHost`
/// then withholds the engine's older value until it has run them.
private enum MirroredValue: CaseIterable {
    case language, selectedSite, needsOnboarding, automaticSyncEnabled, automaticSyncInterval, dataSaverEnabled, notificationsEnabled
    case enabledCourseIDs, renamingCourseID, courseRenameErrors

    static func changed(by command: EngineCommand) -> [MirroredValue] {
        switch command {
        case .setLanguage: [.language]
        case .setCourseEnabled: [.enabledCourseIDs]
        case .renameCourseFolder: [.renamingCourseID, .courseRenameErrors]
        case .clearRenameError: [.courseRenameErrors]
        case .updateSettings(let changes): changes.flatMap { change -> [MirroredValue] in
            switch change {
            case .language: [.language]
            // Course ids are one university's: the selection goes with it.
            case .moodleSite: [.selectedSite, .enabledCourseIDs]
            case .onboardingCompleted: [.needsOnboarding]
            case .autoSync: [.automaticSyncEnabled]
            case .autoSyncInterval: [.automaticSyncInterval]
            case .dataSaver: [.dataSaverEnabled]
            case .notificationsEnabled: [.notificationsEnabled]
            case .enabledCourses: [.enabledCourseIDs]
            case .rootPath, .rootID, .credentialExpired, .agentAccess, .agentDownloadsDir: []
            }
        }
        default: []
        }
    }

    init?(_ change: EngineViewChange) {
        switch change {
        case .language: self = .language
        case .selectedSite: self = .selectedSite
        case .needsOnboarding: self = .needsOnboarding
        case .automaticSyncEnabled: self = .automaticSyncEnabled
        case .automaticSyncInterval: self = .automaticSyncInterval
        case .dataSaverEnabled: self = .dataSaverEnabled
        case .notificationsEnabled: self = .notificationsEnabled
        case .enabledCourseIDs: self = .enabledCourseIDs
        case .renamingCourseID: self = .renamingCourseID
        case .courseRenameErrors: self = .courseRenameErrors
        default: return nil
        }
    }

    func change(in state: EngineViewState) -> EngineViewChange {
        switch self {
        case .language: .language(state.language)
        case .selectedSite: .selectedSite(state.selectedSite)
        case .needsOnboarding: .needsOnboarding(state.needsOnboarding)
        case .automaticSyncEnabled: .automaticSyncEnabled(state.automaticSyncEnabled)
        case .automaticSyncInterval: .automaticSyncInterval(state.automaticSyncInterval)
        case .dataSaverEnabled: .dataSaverEnabled(state.dataSaverEnabled)
        case .notificationsEnabled: .notificationsEnabled(state.notificationsEnabled)
        case .enabledCourseIDs: .enabledCourseIDs(state.enabledCourseIDs)
        case .renamingCourseID: .renamingCourseID(state.renamingCourseID)
        case .courseRenameErrors: .courseRenameErrors(state.courseRenameErrors)
        }
    }
}

/// What the app gives the agent command line to reach the user: the confirmation dialog and the
/// browser.
@MainActor final class AgentConfirmations {
    var dialog: AgentEnrolmentDialog?
    var openPage: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
}

/// The one `AgentCLI`, set on the main actor and read by the engine's event delivery.
private final class AgentCLIReference: @unchecked Sendable {
    private let lock = NSLock()
    private var value: AgentCLI?

    var cli: AgentCLI? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// The engine, for a closure of its own platform; weak, so the platform keeps nothing alive.
private final class EngineLink: @unchecked Sendable {
    weak var engine: BeepbarEngine?
}

/// The stored conflicts and remote changes, for the views that show their rows (the engine's
/// `PendingChoice` carries less). Both lists or neither: a failed second read hides no list.
enum PendingChoiceRecords {
    static func read(_ database: SyncDatabase, rootID: UUID) async throws -> (conflicts: [ConflictRecord], changes: [RemoteChange]) {
        let conflicts = try await database.conflicts(rootID: rootID)
        let changes = try await database.remoteChanges(rootID: rootID)
        return (conflicts, changes)
    }
}

/// One API client per site, made on first use: the engine asks for it at every command.
private final class SiteClients: @unchecked Sendable {
    private let lock = NSLock()
    private var clients: [String: WeBeepAPIClient] = [:]
    private let make: @Sendable (MoodleSite) -> WeBeepAPIClient

    init(_ make: @escaping @Sendable (MoodleSite) -> WeBeepAPIClient) { self.make = make }

    func api(_ site: MoodleSite) -> WeBeepAPIClient {
        lock.withLock {
            if let client = clients[site.id] { return client }
            let client = make(site)
            clients[site.id] = client
            return client
        }
    }
}
