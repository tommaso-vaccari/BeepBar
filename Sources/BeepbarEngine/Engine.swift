import BeepbarCore
import Foundation

// The engine's concurrency model is ARCHITECTURE §5.4: writes go through one actor fed by one
// stream, reads copy a published snapshot under a lock, events follow publication. Nothing in
// this file is process-global, so two engines in one process (parallel tests) never interfere.
// No UI framework may be imported here (scripts/checks/check-engine-imports.sh).

/// Mirrors the C ABI 0.2 status codes (ARCHITECTURE §5.3). Append-only; an unknown negative code is
/// treated as `.internalError` by readers.
public enum EngineStatus: Int32, Sendable {
    case ok = 0
    case invalidArgument = -1
    case busy = -2
    case notSignedIn = -3
    case notFound = -4
    case state = -5
    case io = -6
    case unsupported = -7
    case internalError = -99
}

/// First slice of commands; later slices add cases.
public enum EngineCommand: Sendable, Equatable {
    /// `AppLanguage` raw value ("it", "en"); anything else is `.invalidArgument` at `submit`.
    case setLanguage(String)
    /// One batch of setting changes: validated by `EngineSettings.apply`, persisted through the
    /// platform settings store, one `.settings` event when at least one value changed.
    case updateSettings([SettingsChange])
    /// Holds the command queue until the engine clock reaches the deadline. Commands behind it
    /// wait, reads do not. It exists so the clock seam has an observable effect (the scheduler,
    /// #458, builds on it) and so tests can keep the actor suspended without real time.
    case wait(until: Date)
    /// Validates the token in `callbackURL` through the platform validator, off the command queue; a
    /// newer login supersedes an older one still validating. `cookies` are stored opaque.
    case completeLogin(callbackURL: URL, cookies: [EngineCookie])
    /// Deletes the stored token and forgets the account. Refused while signing in or not connected.
    case signOut
    /// A sync found the token no longer accepted (`expireCredential`). Dropped when `epoch` is not the
    /// account's current `accountEpoch`, so a late report cannot hit a newer account.
    case expireCredential(epoch: UInt64)
    /// A sync could not read the stored token (`handleCredentialStorageError`); same `epoch` rule.
    case credentialStorageFailed(CredentialStoreError, epoch: UInt64)
    /// Asks Moodle for the enrolled courses; the confirmed list replaces a saved one (#98).
    case refreshCourses
    /// The host is about to show the courses (4.0.x restores when the window opens): the list saved at
    /// an earlier launch is read and shown while nothing newer is on screen. Never read otherwise, so a
    /// menu bar that stays closed costs no read. `.unsupported` without a course list cache.
    case loadSavedCourses
    /// Whether the host is showing the course list; not visible until told. While visible the engine
    /// refreshes a list older than five minutes or in error (after the running sync, if any) and watches
    /// for the network after a connection failure. A folder change may ask for the list while hidden
    /// (`CourseListVisibility`).
    case setCourseListVisible(Bool)
    /// Loads the Moodle picture of a course for `takeCourseImage`; `.courseImages` says that it is there.
    /// `.notFound` for a course without one.
    case loadCourseImage(id: Int64)
    /// Whether Home is on screen; not until told. While it is, the files of the enabled courses are read in the
    /// background when a listing is missing (`HomeMaterials.swift`).
    case showHome(Bool)
    /// Ticks or unticks a course. Refused over a list Moodle has not confirmed in this session.
    case setCourseEnabled(id: Int64, enabled: Bool)
    /// Renames a course folder; `name` is one relative component (`CourseFolders.validatedName`).
    case renameCourseFolder(id: Int64, name: String)
    /// Gives a course one of the ten hues (0-9), stored for this account and site (#460). `.state` until Moodle
    /// has said whose account this is.
    case setCourseColor(id: Int64, hue: Int)
    /// The selected courses go back to their automatic colour (4.0.x «Ripristina i colori della palette»).
    case resetCourseColors
    /// The page of a course is on screen: its files are read, and read again after every sync until another page
    /// or `nil` (left). `.state` without a folder or while recovery is blocked (#460).
    case showMaterials(courseID: Int64?)
    /// Reads the listings of several courses into `MaterialsSnapshot.files`, without changing the page on screen.
    case listMaterials(courseIDs: [Int64])
    /// The file action still waiting for the folder gives up.
    case cancelMaterialChange
    /// Acts on one listed file (`MaterialsSnapshot.files`). Waits for a sync to end; `.busy` while another
    /// file action is going. The outcome is in `MaterialsSnapshot`.
    case changeMaterial(courseID: Int64, id: String, MaterialChange)
    /// Takes back the last file action of this session. `.state` when there is none.
    case undoMaterialChange
    /// Opens «Organizza le cartelle» for a course (`EngineSnapshot.organize`); `restore` goes straight to the plan
    /// back to Moodle's layout. `.busy` while files are moving (#460).
    case openOrganize(courseID: Int64, restore: Bool)
    /// Plans a layout other than the current one; a newer request replaces the older. Also the «Annulla» of a
    /// finished move, with `OrganizeSnapshot.previous`.
    case previewOrganize(CourseLayout, moveEditedFiles: Bool)
    /// From the plan back to the choice.
    case backOrganize
    /// Moves the files as the plan with this id says, after the student confirmed it. `.state` when it is not the
    /// plan on screen. Once started it is not cancelled.
    case applyOrganize(planID: UInt64)
    /// `.busy` while files are moving: the host hides the sheet instead.
    case closeOrganize
    /// Opens «Cartelle dei moduli» for a course (`EngineSnapshot.moduleFolders`, #460).
    case openModuleFolders(courseID: Int64)
    /// Plans a folder for a module, relative to the course; `nil` is Moodle's layout.
    case previewModuleFolder(moduleID: Int64, folder: String?)
    /// Carries out the plan with this id, after the student confirmed it.
    case applyModuleFolder(planID: UUID)
    /// Removes the rule of a module that is no longer on Moodle.
    case deleteModuleRule(moduleID: Int64)
    case closeModuleFolders
    /// Makes the picked absolute path the sync folder, through `RootAccess`.
    case setRoot(String)
    /// The student's answer to `snapshot().root.confirmation`, passed back unchanged (#581).
    case confirmRootOwnership(RootConfirmation)
    /// Starts a manual run over every enabled course, or over one. Refused while a run, a course list
    /// load or a rename is in flight (`.busy`), without a folder (`.state`) or an account (`.notSignedIn`).
    case startSync(SyncRunScope)
    /// Cancels the running run; the run ends itself as cancelled when it unwinds. A no-op when none runs.
    case cancelSync
    /// Withdraws a `.hostTick` still waiting for the network: it starts and pauses nothing. For a host
    /// whose system scheduler gives up on the callback; never touches a run. A no-op otherwise.
    case cancelHostTick
    /// The host showed these excluded-material updates (`SyncStatusSnapshot.excludedUpdates`): their
    /// revisions are recorded as notified for the account and folder they were reported for (#410).
    case acknowledgeExcludedUpdates([ExcludedUpdate])
    /// The host's timer fired (#458). The engine decides whether an automatic run starts now
    /// (`AutomaticSyncPolicy`: low power, busy, unconfigured, Data Saver pause) and, if so, starts it
    /// with `trigger: .automatic`. A deferral or a pause is in `SyncStatusSnapshot.schedule`. Refused
    /// (`.state`) when no schedule is wanted; `.busy` when an automatic run is already going.
    case hostTick
    /// The host accepted every notification with `id <= upToID` (`NOTIFICATIONS`, model 11).
    /// Ids start at 1; 0 is a no-op, a negative id or one above the highest id ever published is
    /// `.invalidArgument` (docs/windows-c-api.md, "Notifications").
    case acknowledgeNotifications(upToID: Int64)
    /// The host could not show this queued item: it leaves the queue, nothing it reports is recorded
    /// as notified and its condition may be announced again.
    case discardNotification(id: Int64)
    /// Carries out option number `option` (an index into the choice's `options`) of a pending choice (#459). An unknown or
    /// stale id is `.notFound`, an index out of range `.invalidArgument`. Refused while a run, another resolution or a
    /// recovery is going (`.busy`, as 4.0.x ignores it) and while recovery is blocked (`.state`). Overwriting the local file
    /// (`useRemote`) happens only when the host passes that option's index.
    case resolveChoice(choiceID: String, option: Int)
    /// Runs the recovery of the sync folder again while it is blocked (4.0.x `retryRecovery`). `.state` when not blocked.
    case retryRecovery
    /// Gives up the module moves recovery cannot finish, then recovers again (4.0.x `abandonPendingModuleMoves`).
    /// `.state` unless the folder is blocked with such moves pending.
    case abandonPendingMoves
    /// Asks Moodle about the stored token again, without a new sign-in (4.0.x `validateConnection`). The
    /// outcome is `account.credentialCheck`: accepted, the account is connected again; rejected, expired;
    /// another user's token is taken over as a new sign-in would. An answer that arrives after a sign-out
    /// or a sign-in is dropped. `.notSignedIn` without an account, `.busy` during a sign-in, a check or a move.
    case verifyCredential
    /// The lecture recordings (#488). `.unsupported` without a host browser.
    case recordings(RecordingsCommand)
    /// Dismisses the error of the course's last folder rename or selection save.
    case clearRenameError(id: Int64)
    /// The student opened a course, or with nil What's New: the last sync's file news there are read (#384, #933).
    /// Nothing without a summary.
    case markFileNewsSeen(courseID: Int64?)
    /// The study timer (#951): local to this installation, signed in or not.
    case studyTimer(StudyTimerCommand)
    /// Same as `requestShutdown()`, through the command path.
    case shutdown
}

/// What changed, never the payload: the reader takes `snapshot()` again (§5.5).
public enum EngineEvent: Sendable, Equatable {
    case settings
    case account
    case courses
    case status
    /// The sync status changed (`SYNC_STATUS`). Coalesced: at most one is waiting for delivery.
    case syncStatus
    /// A run recorded its end (`RUN_ENDED`), once per run and never coalesced; the record is in
    /// `SyncStatusSnapshot.recentRuns`, under the generation this event carries.
    case runEnded
    /// New items were queued in `NOTIFICATIONS` (event 6). Coalesced like `.syncStatus`.
    case notification
    /// The pending choices changed (`PENDING_CHOICES`, event 7): added, resolved or retired.
    case choices
    /// The recordings changed: access, lists, progress, Watchlist (event 10). HOME, COURSE and TRAY show them too.
    case recordings
    /// A picture asked for with `.loadCourseImage` can be taken (event 12). In no snapshot.
    case courseImages
    /// The study timer changed (`STUDY_TIMER`, event 13).
    case studyTimer
    /// A deadline of the study timer passed: play `studyTimer.alert` once (event 14).
    case studyTimerAlert
    case shutdownReady
}

public struct EngineConfig: Sendable {
    public var language: AppLanguage

    /// Where agent downloads go while Settings names no folder, as SETTINGS shows it.
    public var agentDownloadsDefault: String

    public init(language: AppLanguage = .italian, agentDownloadsDefault: String = "") {
        self.language = language
        self.agentDownloadsDefault = agentDownloadsDefault
    }
}

/// Every platform dependency enters the engine here (ARCHITECTURE §4).
public struct EnginePlatform: Sendable {
    public var clock: any EngineClock
    public var settings: any SettingsStore
    public var credentials: any CredentialStore
    public var network: any NetworkStatus
    public var power: any PowerStatus
    public var log: any EngineLog
    /// `nil`: `.completeLogin` is `.unsupported`.
    public var accountValidator: (@Sendable (MoodleSite) -> any AccountValidator)?
    /// `nil`: `.refreshCourses` is `.unsupported`.
    public var courseAPI: (@Sendable (MoodleSite) -> any CourseListAPI)?
    /// The saved course list (`course-list.json`); `nil`: nothing is saved or restored.
    public var courseListCache: CourseListSnapshotStore?
    /// The sync database seam; `nil`: no records, no renames, `.setRoot` is `.unsupported`.
    public var courseScopes: (any CourseScopeStore)?
    /// `nil`: `.setRoot` is `.unsupported`.
    public var rootAccess: (any RootAccess)?
    /// The runs' seam for one site (`CoreSyncRunner`); `nil`: `.startSync` is `.unsupported`.
    public var syncRunner: (@Sendable (MoodleSite) -> any SyncRunner)?
    /// The files of the courses (`EngineRootServices.materials`); `nil`: their commands are `.unsupported`.
    public var materials: (any MaterialsStore)?
    /// The layouts and module folders for one site (`EngineRootServices.folders`); `nil`: their commands are `.unsupported`.
    public var courseFolders: (@Sendable (MoodleSite) -> any CourseFolderStore)?
    /// `nil`: the recordings are `.unsupported`.
    public var recordings: RecordingsPlatform?
    /// The account 4.0.x recorded as the last accepted one (`PriorAccount.read`), asked once, at the
    /// first launch that records folder owners; `nil`: no evidence.
    public var priorAccount: (@Sendable () -> PriorAccount?)?
    /// Whether a deferred automatic run also waits for a network change. `false` on macOS, where the
    /// system scheduler's retry is the only one (#464, D6); the course list's watch is not affected.
    public var watchesNetworkForSchedule: Bool
    /// Whether the end of a run drops the listings of the courses that are not open, for `.showHome` to read
    /// them again (#485, #744). `false` on macOS: its Home reads by itself (`CourseFiles.refreshHome`), and
    /// `CourseFiles.apply` asks again at once for every dropped listing, so each sync, automatic ones too, would
    /// read from disk every course listed since the launch instead of only the page on screen.
    public var dropsListingsAfterRun: Bool
    /// Whether a folder answers (`RootProbe`), asked before the engine touches one it has not opened. The
    /// hosts keep the default; tests answer for drives that are dead.
    public var rootAnswers: @Sendable (String) async -> Bool

    public init(
        clock: any EngineClock, settings: any SettingsStore, credentials: any CredentialStore,
        network: any NetworkStatus, power: any PowerStatus,
        log: any EngineLog, accountValidator: (@Sendable (MoodleSite) -> any AccountValidator)? = nil,
        courseAPI: (@Sendable (MoodleSite) -> any CourseListAPI)? = nil, courseListCache: CourseListSnapshotStore? = nil,
        courseScopes: (any CourseScopeStore)? = nil, rootAccess: (any RootAccess)? = nil,
        syncRunner: (@Sendable (MoodleSite) -> any SyncRunner)? = nil, materials: (any MaterialsStore)? = nil,
        courseFolders: (@Sendable (MoodleSite) -> any CourseFolderStore)? = nil, recordings: RecordingsPlatform? = nil,
        priorAccount: (@Sendable () -> PriorAccount?)? = nil, watchesNetworkForSchedule: Bool = true,
        dropsListingsAfterRun: Bool = true,
        rootAnswers: @escaping @Sendable (String) async -> Bool = { await RootProbe.answers($0) }
    ) {
        self.clock = clock
        self.settings = settings
        self.credentials = credentials
        self.network = network
        self.power = power
        self.log = log
        self.accountValidator = accountValidator
        self.courseAPI = courseAPI
        self.courseListCache = courseListCache
        self.courseScopes = courseScopes
        self.rootAccess = rootAccess
        self.syncRunner = syncRunner
        self.materials = materials
        self.courseFolders = courseFolders
        self.recordings = recordings
        self.priorAccount = priorAccount
        self.watchesNetworkForSchedule = watchesNetworkForSchedule
        self.dropsListingsAfterRun = dropsListingsAfterRun
        self.rootAnswers = rootAnswers
    }
}

/// Immutable read model. Every executed command publishes exactly one, so `generation` counts the
/// commands the actor has run.
public struct EngineSnapshot: Sendable, Equatable {
    public internal(set) var generation: UInt64
    public internal(set) var language: AppLanguage
    public internal(set) var settings: EngineSettings
    public internal(set) var account: AccountSnapshot
    /// The sign-in attempts of this process, for the host that sends them.
    public internal(set) var signIn = SignInSnapshot()
    public internal(set) var courses: CoursesSnapshot
    /// Whether the configured folder may be used, and by whom it must be confirmed (#581).
    public internal(set) var root = RootSnapshot()
    public internal(set) var sync: SyncStatusSnapshot
    /// What of `sync.summary` the student has looked at (#384, #933).
    public internal(set) var fileNewsSeen = FileNewsSeen()
    /// Notifications waiting for the host's acknowledgement (`NOTIFICATIONS`, model 11, #458).
    public internal(set) var notifications: NotificationsSnapshot
    /// Conflicts and remote changes waiting for a choice, and the recovery state (`PENDING_CHOICES`, model 9, #459).
    public internal(set) var choices = ChoicesSnapshot()
    /// The files of the courses read in this session, and the student's last action on them (#460).
    public internal(set) var materials = MaterialsSnapshot()
    /// The open «Organizza le cartelle» sheet, and the move it started (#460).
    public internal(set) var organize: OrganizeSnapshot?
    /// The open «Cartelle dei moduli» sheet (#460).
    public internal(set) var moduleFolders: ModuleFoldersSnapshot?
    /// The lecture recordings: lists, Watchlist, progress (#488).
    public internal(set) var recordings = RecordingsSnapshot()
    /// The study timer (#951).
    public internal(set) var studyTimer = StudyTimerSnapshot()
    /// `EngineConfig.agentDownloadsDefault`.
    public internal(set) var agentDownloadsDefault = ""
    public internal(set) var waitsCompleted: Int
    /// Why the actor refused the command that produced this snapshot (`submit` only validates
    /// against the previous snapshot, so it can say `.ok` and the actor still refuse); `nil` when
    /// it ran. Rejections are state, never silent.
    public internal(set) var lastRejection: EngineStatus?
    public internal(set) var isShutDown: Bool
}

/// Latest snapshot behind a lock held only for the copy, never while calling out. `NSLock`, not
/// `Synchronization.Mutex`: the macOS deployment target is 14 and `Mutex` needs 15.
final class SnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: EngineSnapshot

    init(_ initial: EngineSnapshot) { current = initial }

    func read() -> EngineSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func publish(_ snapshot: EngineSnapshot) {
        lock.lock()
        current = snapshot
        lock.unlock()
    }
}

/// One entry of the command stream.
struct QueuedCommand: Sendable {
    var command: EngineCommand
    var retryOf: UInt64?
    var tickAnswer: TickAnswer?
}

/// The single entry to the command stream. `yield` happens under the lock so that "closed" and the
/// stream's contents never disagree: every command accepted before `close()` is ahead of the
/// shutdown command, and `submit` after it reports `.state`.
final class CommandIntake: @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncStream<QueuedCommand>.Continuation
    private var isClosed = false
    private var inFlight: (@Sendable () -> Void)?
    /// Accepted and not yet run; what an engine released too early drops (see `BeepbarEngine`).
    private var pending = 0
    /// Tasks still going that the actor started apart from a command (`beginWork`).
    private var working = 0
    /// Whether anything was accepted or going when `close()` closed the intake.
    private var pendingAtClose = false

    init(_ continuation: AsyncStream<QueuedCommand>.Continuation) { self.continuation = continuation }

    /// A shutdown was requested; its command may still be queued.
    var isShuttingDown: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isClosed
    }

    /// `retryOf`: the network watch that sent this command by itself.
    func enqueue(_ command: EngineCommand, retryOf: UInt64? = nil, answer: TickAnswer? = nil) -> EngineStatus {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return .state }
        if case .terminated = continuation.yield(QueuedCommand(command: command, retryOf: retryOf, tickAnswer: answer)) { return .state }
        pending += 1
        return .ok
    }

    /// A shutdown was requested: no recovery starts from here on.
    var isClosing: Bool { lock.withLock { isClosed } }

    func ran() {
        lock.lock()
        pending -= 1
        lock.unlock()
    }

    /// Every unstructured task the actor starts that may write, or lead to a write, is counted from
    /// before it exists until its body returns. A task started by a counted one begins before that
    /// one ends, so the count never reaches zero between them.
    func beginWork() { lock.withLock { working += 1 } }

    func endWork() { lock.withLock { working -= 1 } }

    /// Stops new work, cancels the running wait and queues the shutdown command behind everything
    /// already accepted. A second call changes nothing and repeats the first one's answers.
    @discardableResult
    func close() -> (closed: Bool, wasPending: Bool) {
        lock.lock()
        guard !isClosed else {
            let wasPending = pendingAtClose
            lock.unlock()
            return (false, wasPending)
        }
        isClosed = true
        let wasPending = pending > 0 || working > 0
        pendingAtClose = wasPending
        continuation.yield(QueuedCommand(command: .shutdown))
        pending += 1
        continuation.finish()
        let running = inFlight
        lock.unlock()
        // Outside the lock: a clock's or a network's cancellation handler may call back into the engine.
        running?()
        return (true, wasPending)
    }

    /// How to cancel what the command being run is waiting for.
    func track(_ cancel: (@Sendable () -> Void)?) {
        lock.lock()
        inFlight = cancel
        // `close()` may have run between the actor deciding to wait and the task being tracked.
        let late = isClosed ? cancel : nil
        lock.unlock()
        late?()
    }

    /// Ends the stream; returns how many accepted commands never ran.
    func finish() -> Int {
        lock.lock()
        defer { lock.unlock() }
        continuation.finish()
        return pending
    }
}

final class ObserverBox: @unchecked Sendable {
    typealias Callback = @Sendable (EngineEvent, UInt64) -> Void
    private let lock = NSLock()
    private var callback: Callback?

    func set(_ callback: Callback?) {
        lock.lock()
        self.callback = callback
        lock.unlock()
    }

    func get() -> Callback? {
        lock.lock()
        defer { lock.unlock() }
        return callback
    }
}

/// Releasing the last reference drops the commands that have not run yet (no new events and no
/// new observer call; a call already in flight may still finish): a host that needs them to finish calls `requestShutdown()` and waits for
/// `.shutdownReady` first. The dropped count is logged as a warning on the platform log.
public actor BeepbarEngine {
    let platform: EnginePlatform
    private let box: SnapshotBox
    let intake: CommandIntake
    /// The network-return watch (#458), cancelled by shutdown and by `deinit` without the actor.
    let watchBox = RunTaskBox()
    /// The course-list network-return watch (#168), same rules.
    let courseWatchBox = RunTaskBox()
    /// The study timer's one deadline (#951), cancelled like the watches.
    let studyTimerBox = RunTaskBox()
    var studyTimerRuntime = StudyTimerRuntime()
    private let observer = ObserverBox()
    private let events: AsyncStream<DeliveredEvent>.Continuation
    /// Test seam (`@testable`): called synchronously at the point an event is queued, with the
    /// snapshot a reader would get right then. Always nil in production.
    private let eventTap: (@Sendable (EngineEvent, UInt64, EngineSnapshot) -> Void)?
    var state: EngineSnapshot
    /// Bumped by every accepted `.completeLogin`; a validation that finishes under an older value is discarded.
    private var loginSerial: UInt64 = 0
    /// Bumped by every started `.verifyCredential` and by what overtakes it: a sign-in or an account reset.
    var verifySerial: UInt64 = 0
    /// Whether the last successful sign-in kept the saved sync results, for a host that holds its own
    /// copy of them: only the engine knows who they belong to after a relaunch.
    public private(set) var lastSignInKeptSavedResults = false
    /// The latest validation answer; what of it is published is decided at `publish`.
    var accountInfo: WeBeepSiteInfo? { didSet { accountDisplayName = accountInfo?.displayName } }
    /// `accountInfo.displayName`, normalised once when the answer is recorded rather than at every publish.
    private(set) var accountDisplayName: String?
    var courseRuntime = CourseRuntime()
    /// The launch found a credential it could not read; cleared once the stored state is known.
    var credentialUnreadable: Bool {
        get { state.account.credentialUnreadable }
        set { state.account.credentialUnreadable = newValue }
    }
    /// The launch found no usable credential and what that account left is still on disk.
    private var launchCredentialGone = false
    var listVisibility = CourseListVisibility()
    var ownership = OwnershipRuntime()
    var runtime = RunRuntime()
    /// Excluded-file revisions whose notification left the queue unshown this session (`discardNotification`,
    /// the cap): not queued again until the next launch, so refused notifications do not fill the queue.
    var unshownExcluded: Set<String> = []
    /// Items withdrawn this session that the host may have been showing: acknowledging exactly one of them
    /// records it after all.
    var withdrawnNotifications: [Int64: EngineNotificationKind] = [:]
    var queuedConflictFingerprint: String?
    var choiceRuntime = ChoiceRuntime()
    var agentResolutions = AgentResolutionRuntime()
    /// Syncs an agent started (#386), so that a loop cannot keep the site busy. The user's own and
    /// the scheduled ones are neither counted nor limited.
    var agentSyncStarts = RollingHourLimit(12)
    /// `sync --wait` of the agent CLI, by waiter.
    var runWaiters: [UUID: (run: UUID, continuation: CheckedContinuation<Void, Never>)] = [:]
    /// Agent commands waiting for the folder to be verified (`AgentCLIFolder.swift`).
    var folderWaiters: [UUID: (check: AgentFolderCheck, continuation: CheckedContinuation<Void, Never>)] = [:]
    var materialsRuntime = MaterialsRuntime()
    var homeMaterials = HomeMaterialsRuntime()
    var courseImages = CourseImageRuntime()
    let courseImageBox = CourseImageBox()
    var organizeRuntime = OrganizeRuntime()
    var moduleFoldersRuntime = ModuleFoldersRuntime()
    var recordingsRuntime = RecordingsRuntime()
    var scheduleRuntime = ScheduleRuntime()
    let runBox = RunTaskBox()
    /// The pending tick's network read, cancelled by shutdown and by `deinit` without the actor.
    let tickBox = RunTaskBox()
    let rootChange = RootChangeBox()
    private let statusCoalescer = StatusCoalescer()
    private let notificationCoalescer = StatusCoalescer()
    let launchBox = LaunchBox()

    private struct DeliveredEvent: Sendable {
        var event: EngineEvent
        var generation: UInt64
    }

    /// Opens nothing on the network; starts the one consumer task and the one delivery task.
    public init(config: EngineConfig, platform: EnginePlatform) {
        self.init(config: config, platform: platform, eventTap: nil)
    }

    init(
        config: EngineConfig, platform: EnginePlatform,
        eventTap: (@Sendable (EngineEvent, UInt64, EngineSnapshot) -> Void)?
    ) {
        let settings = EngineSettings(reading: platform.settings)
        var (account, token, unreadable) = Self.initialAccount(settings: settings, credentials: platform.credentials)
        account.recordedUserID = Self.recordedUserID(platform: platform, settings: settings, token: token)
        // Recorded before any command can run, and only over a credential that is known.
        let legacy = unreadable ? nil : Self.loadLegacyRecord(platform: platform, settings: settings, token: token)
        let launch = Self.launchSchedulePermission(platform: platform, settings: settings, token: token, legacy: legacy)
        var sync = SyncStatusSnapshot(
            phase: unreadable ? .failed(.credentialUnavailable) : Self.initialPhase(account: account, settings: settings))
        // The schedule as it stands at launch (4.0.x `configureBackgroundScheduler` at bootstrap): no I/O, no task.
        let launchSchedule = Self.scheduleConfiguration(
            settings: settings, account: account.state, recoveryBlocked: false, rootAllowed: launch != nil)
        Self.apply(launchSchedule, to: &sync, now: platform.clock.now())
        // Pending items belong to an account: with none stored at launch they are dropped (the id counter stays).
        var notifications = Self.loadNotifications(from: platform.settings)
        if account.state == .notConnected, !unreadable { notifications.items = [] }
        var initial = EngineSnapshot(
            generation: 0, language: settings.language ?? config.language, settings: settings, account: account, courses: CoursesSnapshot(),
            sync: sync, notifications: notifications, waitsCompleted: 0,
            lastRejection: nil, isShutDown: false)
        initial.agentDownloadsDefault = config.agentDownloadsDefault
        // Read now so that the first snapshot has it; a deadline passed meanwhile is settled by the launch task.
        let studyTimer = StudyTimerMachine.load(from: platform.settings)
        initial.studyTimer = studyTimer.timer
        if let path = settings.rootPath {
            initial.root = RootSnapshot(state: .unverified, path: path, message: RootOwnershipMessages.message(.unverified))
        }
        let (commands, commandContinuation) = AsyncStream.makeStream(of: QueuedCommand.self)
        let (delivered, deliveredContinuation) = AsyncStream.makeStream(of: DeliveredEvent.self)
        self.platform = platform
        box = SnapshotBox(initial)
        intake = CommandIntake(commandContinuation)
        events = deliveredContinuation
        self.eventTap = eventTap
        state = initial
        ownership.legacy = legacy
        studyTimerRuntime.machine = studyTimer
        launchCredentialGone = account.state == .notConnected && !unreadable
        ownership.scheduledAtLaunch = launch
        scheduleRuntime = ScheduleRuntime(configuration: launchSchedule, selection: settings.enabledCourses, accountEpoch: account.accountEpoch)

        // Delivery is its own task, never the actor and never under a lock: a slow observer delays
        // later events, not the engine. One consumer keeps events in generation order.
        let observer = observer
        let coalescer = statusCoalescer
        let notificationCoalescer = notificationCoalescer
        Task.detached {
            for await item in delivered {
                // Before the observer reads: a status change published after this queues a new event.
                if item.event == .syncStatus, !coalescer.deliver(item.generation) { continue }
                if item.event == .notification, !notificationCoalescer.deliver(item.generation) { continue }
                observer.get()?(item.event, item.generation)
            }
        }
        // Weak: an engine nobody references any more ends both streams (`deinit`) instead of being
        // kept alive by its own consumer. The strong reference lasts one command.
        Task { [weak self] in
            for await queued in commands {
                guard let engine = self else { return }
                await engine.execute(queued.command, retryOf: queued.retryOf, tickAnswer: queued.tickAnswer)
            }
        }
        // Local only (no network): ages out, deletes or restores the saved course list.
        intake.beginWork()
        launchBox.set(Task { [weak self, intake] in
            defer { intake.endWork() }
            await self?.launchStudyTimer()
            await self?.retireAfterGoneCredential()
            await self?.retryRecordingsDeletions()
            await self?.sweepLeftoverAudio()
            await self?.launchCourses()
            await self?.restoreSyncResult()
        })
    }

    deinit {
        watchBox.cancelForShutdown()
        courseWatchBox.cancelForShutdown()
        tickBox.cancelForShutdown()
        studyTimerBox.cancelForShutdown()
        // Clear first: events still buffered must not reach a callback that may outlive its owner.
        observer.set(nil)
        let dropped = intake.finish()
        events.finish()
        if dropped > 0 { platform.log.log(.warning, "engine released with \(dropped) commands not run") }
    }

    /// Validates synchronously (against arguments, and the last published state only) and appends to
    /// the single command stream; never touches the actor. `.ok` means accepted, not done: the
    /// actor re-checks and reports a refusal in `snapshot().lastRejection`.
    public nonisolated func submit(_ command: EngineCommand) -> EngineStatus {
        switch command {
        case .setLanguage(let code):
            guard AppLanguage(rawValue: code) != nil else { return .invalidArgument }
        case .updateSettings(let changes):
            // The selection and the root belong to the course and root commands.
            guard !changes.contains(where: Self.isCourseOwned) else { return .invalidArgument }
            guard !(Self.changesAutomaticSync(changes) && box.read().sync.isActive) else { return .busy }
            // As on the Mac, the university is not changed under a run or a folder change.
            if changes.contains(where: { if case .moodleSite = $0 { true } else { false } }) {
                let current = box.read()
                guard !current.sync.isActive, !rootChange.isPending else { return .busy }
                // Refused here too, so a host sees it at once and leaves its university as it was.
                if current.account.credentialUnreadable, Self.changesSite(changes, from: current.settings.moodleSite) { return .state }
            }
        case .resolveChoice(let id, let option):
            guard platform.syncRunner != nil else { return .unsupported }
            guard option >= 0 else { return .invalidArgument }
            let current = box.read()
            guard current.account.state != .notConnected else { return .notSignedIn }
            guard let choice = current.choices.items.first(where: { $0.id == id }) else { return .notFound }
            guard option < choice.options.count else { return .invalidArgument }
            // The same refusals as `beginResolveChoice`: a refusal there sends no event the host could wait for.
            guard !current.courses.recoveryBlocked, current.root.state == .authorized else { return .state }
            // A course list load refuses nothing (4.0.x).
            guard !current.sync.isActive, current.courses.renamingCourseID == nil, !current.choices.isBusy, !rootChange.isPending else { return .busy }
        case .retryRecovery, .abandonPendingMoves:
            guard platform.syncRunner != nil else { return .unsupported }
            let current = box.read()
            var unopened = false
            if case .retryRecovery = command { unopened = current.root.state.isUnavailable }
            // Blocked but signed out, or in the hands of another account: the way out is `RootPrompt`, or signing in.
            guard current.courses.recoveryBlocked && current.root.state == .authorized || unopened else { return .state }
            if case .abandonPendingMoves = command, !current.choices.hasPendingModuleMoves { return .state }
            guard !current.sync.isActive, !current.courses.isLoading, current.courses.renamingCourseID == nil, !current.choices.isBusy, !rootChange.isPending else { return .busy }
        case .completeLogin:
            guard platform.accountValidator != nil else { return .unsupported }
            guard !box.read().isMovingFolders else { return .busy }
        case .signOut:
            // 4.0.x refuses a sign-out while a sync is active; a credential failure reported by the host still supersedes.
            let current = box.read()
            guard !current.sync.isActive, !current.isMovingFolders else { return .busy }
        case .expireCredential, .credentialStorageFailed:
            break
        case .verifyCredential:
            guard platform.accountValidator != nil else { return .unsupported }
            let current = box.read()
            guard current.account.state != .notConnected || current.account.credentialUnreadable else { return .notSignedIn }
            guard !current.account.isAuthenticating, current.account.credentialCheck != .running, !current.isMovingFolders else { return .busy }
        case .recordings(let command):
            if let refusal = refusal(of: command) { return refusal }
        case .clearRenameError(let id):
            guard id > 0 else { return .invalidArgument }
        case .markFileNewsSeen(let id):
            guard id ?? 1 > 0 else { return .invalidArgument }
        case .loadSavedCourses:
            guard platform.courseListCache != nil else { return .unsupported }
        case .refreshCourses:
            guard platform.courseAPI != nil else { return .unsupported }
            guard box.read().account.state == .connected else { return .notSignedIn }
            guard box.read().courses.renamingCourseID == nil else { return .busy }
        case .setCourseEnabled(let id, _):
            guard id > 0 else { return .invalidArgument }
            let current = box.read()
            guard current.account.state != .notConnected else { return .notSignedIn }
            guard current.courses.courses.contains(where: { $0.id == id }) else { return .notFound }
        case .renameCourseFolder(let id, let name):
            guard id > 0, CourseFolders.validatedName(name) != nil else { return .invalidArgument }
            let current = box.read()
            guard current.account.state != .notConnected else { return .notSignedIn }
            guard current.courses.courses.contains(where: { $0.id == id }) else { return .notFound }
            guard current.courses.renamingCourseID == nil, !current.courses.isLoading, !current.sync.isActive else { return .busy }
        case .setCourseColor(let id, let hue):
            guard id > 0, CourseHues.ids.indices.contains(hue) else { return .invalidArgument }
            let current = box.read()
            guard current.account.state != .notConnected else { return .notSignedIn }
            guard current.courses.courses.contains(where: { $0.id == id }) else { return .notFound }
        case .resetCourseColors:
            guard box.read().account.state != .notConnected else { return .notSignedIn }
        case .loadCourseImage(let id):
            guard platform.courseAPI != nil else { return .unsupported }
            guard id > 0 else { return .invalidArgument }
            let current = box.read()
            guard current.account.state == .connected else { return .notSignedIn }
            guard current.courses.courses.contains(where: { $0.id == id && $0.imageURL != nil }) else { return .notFound }
        case .showHome:
            guard platform.materials != nil else { return .unsupported }
        case .showMaterials(let id):
            guard platform.materials != nil else { return .unsupported }
            guard let id else { break }
            guard id > 0 else { return .invalidArgument }
            let current = box.read()
            if let refusal = current.courseListingRefusal { return refusal }
            guard current.courses.courses.contains(where: { $0.id == id }) else { return .notFound }
        case .changeMaterial(let courseID, let id, let change):
            guard platform.materials != nil else { return .unsupported }
            let current = box.read()
            if let refusal = current.courseFilesRefusal { return refusal }
            guard let file = current.materials.files[courseID]?.first(where: { $0.id == id }) else { return .notFound }
            if case .move(let folder) = change, Self.destination(folder, of: file) == nil { return .invalidArgument }
            if change == .downloadAgain, file.state != .excluded { return .state }
            guard !current.materials.isBusy else { return .busy }
        case .listMaterials(let ids):
            guard platform.materials != nil else { return .unsupported }
            guard ids.allSatisfy({ $0 > 0 }) else { return .invalidArgument }
            if let refusal = box.read().courseListingRefusal { return refusal }
        case .cancelMaterialChange:
            guard platform.materials != nil else { return .unsupported }
        case .undoMaterialChange:
            guard platform.materials != nil else { return .unsupported }
            let current = box.read()
            if let refusal = current.courseFilesRefusal { return refusal }
            guard current.materials.undoDepth > 0 else { return .state }
            guard !current.materials.isBusy else { return .busy }
        case .openOrganize(let id, _), .openModuleFolders(let id):
            guard platform.courseFolders != nil else { return .unsupported }
            guard id > 0 else { return .invalidArgument }
            let current = box.read()
            if let refusal = current.courseFilesRefusal { return refusal }
            guard current.courses.courses.contains(where: { $0.id == id }) else { return .notFound }
            if case .openOrganize = command, current.organize?.step == .moving { return .busy }
        case .previewOrganize, .backOrganize, .closeOrganize:
            guard platform.courseFolders != nil else { return .unsupported }
            guard let sheet = box.read().organize else { return .state }
            guard sheet.step != .moving else { return .busy }
            // Refused here and not only by the engine: a refusal there publishes nothing a host could wait for.
            if case .previewOrganize(let layout, _) = command {
                guard sheet.canPlan, layout != sheet.current, layout != .module || !sheet.moduleNames.isEmpty else { return .state }
            }
            if case .backOrganize = command, sheet.step != .preview { return .state }
        case .applyOrganize(let planID):
            guard platform.courseFolders != nil else { return .unsupported }
            guard let sheet = box.read().organize else { return .state }
            guard sheet.step != .moving else { return .busy }
            guard sheet.plan != nil, sheet.planID == planID else { return .state }
        case .previewModuleFolder(let id, let folder):
            guard platform.courseFolders != nil else { return .unsupported }
            if let folder, folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .invalidArgument }
            if let refusal = box.read().moduleChangeRefusal(where: { $0.isAvailable && $0.moduleID == id }) { return refusal }
        case .applyModuleFolder(let planID):
            guard platform.courseFolders != nil else { return .unsupported }
            let current = box.read()
            guard current.moduleFolders?.plan?.id == planID else { return .state }
            if let refusal = current.moduleChangeRefusal(where: { _ in true }) { return refusal }
        case .deleteModuleRule(let id):
            guard platform.courseFolders != nil else { return .unsupported }
            if let refusal = box.read().moduleChangeRefusal(where: { !$0.isAvailable && $0.moduleID == id }) { return refusal }
        case .closeModuleFolders:
            guard platform.courseFolders != nil else { return .unsupported }
            guard box.read().moduleFolders != nil else { return .state }
        case .setRoot(let path):
            guard platform.rootAccess != nil, platform.courseScopes != nil else { return .unsupported }
            guard Self.isAbsolutePath(path) else { return .invalidArgument }
            let current = box.read()
            guard current.courses.renamingCourseID == nil, !current.sync.isActive, !current.choices.isBusy, !current.isMovingFolders else { return .busy }
        case .confirmRootOwnership(let confirmation):
            guard platform.rootAccess != nil, platform.courseScopes != nil else { return .unsupported }
            let current = box.read()
            guard current.root.confirmation == confirmation else { return .state }
            guard current.courses.renamingCourseID == nil, !current.sync.isActive, !current.choices.isBusy, !current.isMovingFolders else { return .busy }
        case .startSync(let scope):
            guard platform.syncRunner != nil else { return .unsupported }
            if case .course(let id) = scope { guard id > 0 else { return .invalidArgument } }
            let current = box.read()
            guard current.account.state != .notConnected else { return .notSignedIn }
            if case .course(let id) = scope, !current.courses.courses.contains(where: { $0.id == id }), !current.settings.enabledCourses.contains(id) {
                return .notFound
            }
            guard current.settings.rootPath != nil, current.root.state.mayBeUsable else { return .state }
            guard !current.sync.isActive, !current.courses.isLoading, !current.choices.isBusy, !rootChange.isPending else { return .busy }
        case .acknowledgeExcludedUpdates:
            guard !box.read().sync.isActive else { return .busy }
        case .hostTick:
            guard box.read().sync.schedule.isWanted else { return .state }
        case .acknowledgeNotifications(let id):
            guard id >= 0, id <= box.read().notifications.lastID else { return .invalidArgument }
        case .discardNotification(let id):
            guard id > 0, id <= box.read().notifications.lastID else { return .invalidArgument }
        case .studyTimer(let command):
            if let refusal = studyTimerRefusal(of: command, in: box.read().studyTimer) { return refusal }
        case .cancelSync, .cancelHostTick, .setCourseListVisible:
            break
        case .wait(let deadline):
            guard !deadline.timeIntervalSinceReferenceDate.isNaN else { return .invalidArgument }
        case .shutdown:
            runBox.cancelForShutdown()
            tickBox.cancelForShutdown()
            studyTimerBox.cancelForShutdown()
            return intake.close().closed ? .ok : .state
        }
        switch command {
        case .setRoot, .confirmRootOwnership:
            // Counted before it is queued, so nothing submitted after it can start on the old folder.
            rootChange.begin()
            let status = intake.enqueue(command)
            if status != .ok { rootChange.end() }
            return status
        default:
            return intake.enqueue(command)
        }
    }

    /// Lock, copy, return. Never awaits and never waits for running work.
    public nonisolated func snapshot() -> EngineSnapshot { box.read() }

    /// One observer per engine; `nil` clears it. Called on the engine's delivery task, after the
    /// snapshot for that generation is published, in generation order, one call at a time. A call
    /// already in flight may still finish after this returns.
    public nonisolated func setObserver(_ o: (@Sendable (EngineEvent, UInt64) -> Void)?) {
        observer.set(o)
    }

    /// Stops new work, cancels a running wait and ends with a `.shutdownReady` event. Idempotent.
    ///
    /// Returns whether anything was pending when the intake closed: an accepted command not finished,
    /// or a task it left going (a run, a sign-in, a course list load, a rename, a write of the folder's
    /// records or of the saved list). `false` means nothing of the engine's is writing or about to, so
    /// a host that is quitting need not wait for `.shutdownReady`. A store that buffers its writes
    /// (`JSONSettingsStore`) is still the host's to flush. Takes one short lock; never waits.
    @discardableResult
    public nonisolated func requestShutdown() -> Bool {
        watchBox.cancelForShutdown()
        courseWatchBox.cancelForShutdown()
        // A running run is cancelled now, not when the shutdown command reaches it (4.0.x
        // `prepareForTermination` cancels `syncTask` synchronously); the command then waits for it to unwind.
        runBox.cancelForShutdown()
        tickBox.cancelForShutdown()
        studyTimerBox.cancelForShutdown()
        return intake.close().wasPending
    }

    private func execute(_ command: EngineCommand, retryOf: UInt64?, tickAnswer: TickAnswer?) async {
        // A command may run before the launch task: a sign-in must not find the old results.
        retireAfterGoneCredential()
        // A retry whose watch ended while it waited in the queue asks for nothing.
        if let retryOf, !startQueuedRetry(of: retryOf, command) {
            intake.ran()
            return
        }
        var event = EngineEvent.status
        var extra: [EngineEvent] = []
        var rejection: EngineStatus?
        let accountBefore = state.account
        let signInBefore = state.signIn
        let coursesBefore = state.courses
        let syncBefore = state.sync
        switch command {
        case .setLanguage(let code):
            if let language = AppLanguage(rawValue: code) {
                if updateSettings([.language(language)]) { event = .settings }
            } else {
                rejection = .invalidArgument
            }
        case .updateSettings(let changes) where changes.contains(where: Self.isCourseOwned):
            rejection = .invalidArgument
        case .updateSettings(let changes) where Self.changesAutomaticSync(changes) && state.sync.isActive:
            // 4.0.x ignores both automatic-sync setters while a sync is active; the batch is refused whole.
            rejection = .busy
        case .updateSettings(let changes):
            // A site change would send the stored token to another host: refused whole (atomic)
            // while an account is stored or signing in. Sites are compared resolved, as 4.0.x does:
            // nil, an unknown id and "polimi" are the same site.
            // A credential that cannot be read is still stored: a later read must not send it to another site.
            let previousSite = MoodleSite.site(id: state.settings.moodleSite).id
            let changesSite = Self.changesSite(changes, from: previousSite)
            if changesSite, state.account.state != .notConnected || state.account.isAuthenticating || credentialUnreadable {
                rejection = .state
            } else if updateSettings(changes) {
                event = .settings
                if changesSite { extra = siteChanged(from: previousSite) }
            }
        // A barrier behind a pending tick completes when the tick is decided (the end of this method).
        case .wait(let deadline) where deadline == .distantPast && scheduleRuntime.pendingTick != nil:
            scheduleRuntime.heldBarriers += 1
            return
        case .wait(let deadline):
            let clock = platform.clock
            let work = Task { try await clock.sleep(until: deadline) }
            intake.track { work.cancel() }
            let result = await work.result
            intake.track(nil)
            switch result {
            case .success:
                state.waitsCompleted += 1
            case .failure(let error):
                // Cancelled by shutdown is the only expected way out.
                rejection = error is CancellationError ? .state : .internalError
            }
        case .completeLogin(let url, let cookies):
            state.signIn.attempts += 1
            event = .account
            if state.isMovingFolders {
                rejection = .busy
            } else if let factory = platform.accountValidator {
                if let token = LoginCallback.parse(url) {
                    beginLogin(token: token, cookies: cookies, validator: factory(MoodleSite.site(id: state.settings.moodleSite)))
                } else {
                    // A cancelled or invalid callback leaves the account as it is and only says so.
                    let name = MoodleSite.site(id: state.settings.moodleSite).platformName
                    state.account.feedback = BilingualText(
                        "Accesso a \(name) annullato o callback non valido.",
                        "Sign-in to \(name) cancelled or invalid callback.")
                }
            } else {
                rejection = .unsupported
            }
        case .signOut:
            // Nothing stored: a no-op, not even a snapshot (#521). An unreadable credential is stored, and
            // signing out is the way out of it.
            if state.account.state == .notConnected, !credentialUnreadable {
                intake.ran()
                return
            }
            if state.sync.isActive || state.isMovingFolders {
                rejection = .busy
            } else if state.account.isAuthenticating {
                rejection = .state
            } else {
                do {
                    try platform.credentials.delete()
                    // A later sign-in never binds the folder by itself. A launch that could not read the
                    // token has not loaded the record yet.
                    if credentialUnreadable { ownership.legacy = Self.loadLegacyRecord(platform: platform, settings: state.settings, token: nil) }
                    retireLegacyRecord(keepEvidence: true)
                    if updateSettings([.credentialExpired(false)]) { extra = [.settings] }
                    resetAccount()
                } catch {
                    state.account.feedback = AccountFeedback.signOutFailed
                    rejection = .io
                }
                event = .account
            }
        case .expireCredential(let epoch):
            guard epoch == state.account.accountEpoch else { return dropStale(command) }
            if state.account.state == .connected {
                if updateSettings([.credentialExpired(true)]) { extra = [.settings] }
                state.account.state = .expired
                event = .account
            } else {
                rejection = .state
            }
        case .credentialStorageFailed(let error, let epoch):
            guard epoch == state.account.accountEpoch else { return dropStale(command) }
            if error != .write {
                loseAccount()
                event = .account
            }
        case .verifyCredential:
            let outcome = beginVerification()
            rejection = outcome.rejection
            extra = outcome.extra
            event = .account
        case .recordings(let command):
            if case .report(let kind, let stream, let position, let duration) = command {
                // The place of a playing lecture: nothing to announce.
                guard report(kind, streamID: stream, position: position, duration: duration) else {
                    intake.ran()
                    return
                }
            } else {
                rejection = perform(command).rejection
                // Signals say nothing by themselves: what they lead to is published when it is there.
                switch command {
                case .warmUp, .intent:
                    intake.ran()
                    return
                default: break
                }
            }
            event = .recordings
        case .clearRenameError(let id):
            state.courses.renameErrors[id] = nil
            event = .courses
        case .markFileNewsSeen(let id):
            var seen = state.fileNewsSeen
            let summary = state.sync.summary.map(SyncSummaryIdentity.init)
            if let id { seen.openCourse(id, summary: summary) } else { seen.openNews(summary: summary) }
            // A host says this every time a page shows: nothing new, nothing to announce.
            guard seen != state.fileNewsSeen else {
                intake.ran()
                return
            }
            state.fileNewsSeen = seen
            event = .syncStatus
        case .loadSavedCourses:
            readSavedCourseList()
        case .refreshCourses:
            // The watch's own request waits for the folders (`startDueCourseRefresh`).
            if retryOf != nil, isChangingCourseFolders {
                listVisibility.wantsRefresh = true
                event = .courses
                break
            }
            // Queued behind a rename: its records still name the old folder, and the list would write it back.
            if state.courses.renamingCourseID != nil {
                rejection = .busy
                event = .courses
                break
            }
            let outcome = beginRefresh()
            // Asked by the user: a new attempt, and if it fails for the connection a new episode.
            if retryOf == nil, outcome.rejection == nil {
                listVisibility.askedByHost = true
                stopCourseWatch()
            }
            rejection = outcome.rejection
            extra = outcome.extra
            event = .courses
        case .setCourseEnabled(let id, let enabled):
            let outcome = setCourseEnabled(id, enabled: enabled)
            rejection = outcome.rejection
            extra = outcome.extra
            event = .courses
        case .renameCourseFolder(let id, let name):
            let outcome = beginRename(id, name: name)
            rejection = outcome.rejection
            extra = outcome.extra
            event = .courses
        case .setCourseListVisible(let visible):
            setCourseListVisible(visible)
            event = .courses
        case .setCourseColor(let id, let hue):
            rejection = setCourseColor(id, hue: hue).rejection
            event = .courses
        case .resetCourseColors:
            rejection = resetCourseColors().rejection
            event = .courses
        case .loadCourseImage(let id):
            rejection = loadCourseImage(id).rejection
        case .showHome(let visible):
            showHome(visible)
        case .showMaterials(let id):
            rejection = showMaterials(id).rejection
        case .changeMaterial(let courseID, let id, let change):
            rejection = beginMaterialChange(courseID: courseID, id: id, change).rejection
        case .listMaterials(let ids):
            rejection = listMaterials(ids).rejection
        case .cancelMaterialChange:
            rejection = cancelMaterialChange().rejection
        case .undoMaterialChange:
            rejection = beginMaterialsUndo().rejection
        case .openOrganize(let id, let restore):
            rejection = openOrganize(id, restore: restore).rejection
        case .previewOrganize(let layout, let moveEditedFiles):
            rejection = previewOrganize(layout, moveEditedFiles: moveEditedFiles).rejection
        case .backOrganize:
            rejection = backOrganize().rejection
        case .applyOrganize(let planID):
            rejection = applyOrganize(planID: planID).rejection
        case .closeOrganize:
            rejection = closeOrganize().rejection
        case .openModuleFolders(let id):
            rejection = openModuleFolders(id).rejection
        case .previewModuleFolder(let id, let folder):
            rejection = previewModuleFolder(id, folder: folder).rejection
        case .applyModuleFolder(let planID):
            rejection = applyModuleFolder(planID).rejection
        case .deleteModuleRule(let id):
            rejection = deleteModuleRule(id).rejection
        case .closeModuleFolders:
            closeModuleFolders()
        case .setRoot(let path):
            let outcome = beginSetRoot(path)
            rejection = outcome.rejection
            extra = outcome.extra
            event = .courses
        case .confirmRootOwnership(let confirmation):
            let outcome = beginConfirmRootOwnership(confirmation)
            rejection = outcome.rejection
            extra = outcome.extra
            event = .courses
        case .startSync(let scope):
            let outcome = beginStartSync(scope)
            if outcome.rejection == nil { stopNetworkWatch() }
            rejection = outcome.rejection
            extra = outcome.extra
            event = .syncStatus
        case .cancelSync:
            stopNetworkWatch()
            withdrawPendingTick()
            let outcome = cancelRun()
            rejection = outcome.rejection
            event = .syncStatus
        case .acknowledgeExcludedUpdates(let updates):
            if state.sync.isActive {
                // Delivered updates are acknowledged between runs: a run replaces what is pending.
                rejection = .busy
            } else {
                let outcome = await acknowledgeExcluded(updates)
                rejection = outcome.rejection
            }
            event = .syncStatus
        case .cancelHostTick:
            withdrawPendingTick()
            event = .syncStatus
        case .hostTick:
            let decided = if let tickAnswer { resumeHostTick(tickAnswer) } else { beginHostTick() }
            // Pending, or the answer of a tick already withdrawn: nothing changed.
            guard let outcome = decided else {
                intake.ran()
                return
            }
            rejection = outcome.rejection
            extra = outcome.extra
            event = .syncStatus
        case .acknowledgeNotifications(let id):
            let outcome = await acknowledgeNotifications(upTo: id)
            rejection = outcome.rejection
            extra = outcome.extra
        case .discardNotification(let id):
            rejection = discardNotification(id: id).rejection
        case .resolveChoice(let id, let option):
            let outcome = beginResolveChoice(id, option: option)
            rejection = outcome.rejection
            extra = outcome.extra
        case .retryRecovery, .abandonPendingMoves:
            var abandoning = false
            if case .abandonPendingMoves = command { abandoning = true }
            let outcome = beginRecovery(abandoning: abandoning)
            rejection = outcome.rejection
            extra = outcome.extra
        case .studyTimer(let command):
            (rejection, extra) = studyTimer(command)
        case .shutdown:
            withdrawPendingTick()
            watchBox.cancelForShutdown()
            courseWatchBox.cancelForShutdown()
            studyTimerBox.cancelForShutdown()
            // A run in flight is cancelled and awaited first: it ends as cancelled (or superseded) and
            // publishes while the engine still accepts it. `requestShutdown()` already cancelled it.
            runBox.cancelForShutdown()
            runtime.task?.cancel()
            forgetCourseImages()
            courseRuntime.onShutdownWait?()
            await runtime.task?.value
            // A run superseded earlier may still be unwinding with the folder's lease.
            await awaitRetiredRun()
            // Everything already accepted lands first: a root adoption and a rename in flight, the scope
            // writes (a toggle just before quit) and the saved-list I/O. Each ends by itself (no network),
            // and the actor stays free while it waits, so their results are applied before the last snapshot.
            // A refresh in flight is not awaited: it needs the network, and is dropped once `isShutDown` is set.
            // A refresh in the middle of `restoreScopes` is not awaited; at most one write can still land,
            // because `isCurrent` checks `isShutDown` before each write.
            await courseRuntime.rootTask?.value
            await courseRuntime.savedListTask?.value
            await stopOrganize()
            await stopModuleFolders()
            await stopMaterials()
            await stopHomeMaterials()
            await stopRecordings()
            await choiceRuntime.task?.value
            await choiceRuntime.reload?.value
            let gathered = takeAgentNotice()
            await courseRuntime.renameTask?.value
            await courseRuntime.scopeWriteTask?.value
            await settleCourseListIO()
            platform.settings.flush()
            state.isShutDown = true
            extra = gathered
            event = .shutdownReady
        }
        // `.account` only when the account snapshot really changed, or a sign-in attempt was counted.
        if event == .account, state.account == accountBefore, state.signIn == signInBefore { event = .status }
        if event == .courses, state.courses == coursesBefore { event = .status }
        if event == .syncStatus, state.sync == syncBefore { event = .status }
        if let rejection { platform.log.log(.warning, "command \(command) rejected: \(rejection)") }
        let released = scheduleRuntime.pendingTick == nil ? scheduleRuntime.heldBarriers : 0
        if released > 0 {
            scheduleRuntime.heldBarriers = 0
            state.waitsCompleted += released
        }
        publish(extra + [event], rejection: rejection)
        for _ in 0..<released { intake.ran() }
        intake.ran()
        if case .shutdown = command { events.finish() }
    }

    /// An expiry or storage failure about an account that has since been replaced or signed out.
    private func dropStale(_ command: EngineCommand) {
        platform.log.log(.debug, "stale command \(command) dropped")
        intake.ran()
    }

    /// Applies, persists the differences and mirrors the language into the snapshot. `true` when
    /// anything changed.
    func updateSettings(_ changes: [SettingsChange]) -> Bool {
        let old = state.settings
        var new = old
        for change in changes { new.apply(change) }
        let autoSyncKey = EngineSettings.Key.autoSync
        // "Manual only" picked while the setting is already off changes no value, so it is stored here:
        // a stored key is how the rule below knows that the user has chosen.
        if new.autoSync == old.autoSync, changes.contains(where: { if case .autoSync = $0 { true } else { false } }),
           platform.settings.value(autoSyncKey) == nil {
            platform.settings.set(.bool(new.autoSync), for: autoSyncKey)
        }
        // A new installation starts with automatic sync on: finishing onboarding turns it on once, if
        // nothing was ever stored. Not a default of the setting itself: an absent key still reads as off,
        // because an installation that predates this rule (onboarding already completed) must not start
        // downloading after an update. Nothing sets the flag back to false on sign-out or account change.
        // No run starts here: the schedule's first one is a whole interval away.
        if !old.onboardingCompleted, new.onboardingCompleted, platform.settings.value(autoSyncKey) == nil {
            new.apply(.autoSync(true))
        }
        guard new != old else { return false }
        new.write(to: platform.settings, since: old)
        state.settings = new
        // Turning the switch off drops what was waiting for delivery (#458).
        if old.notificationsEnabled, !new.notificationsEnabled { purgeNotifications() }
        // Another folder or site: what was waiting describes the one left behind.
        // (A folder only getting its identity is the same folder.)
        if (old.rootID != nil && old.rootID != new.rootID) || old.rootPath != new.rootPath 
            || MoodleSite.site(id: old.moodleSite).id != MoodleSite.site(id: new.moodleSite).id {
            withdrawNotifications(includingFileFacts: true)
        }
        if let language = new.language { state.language = language }
        return true
    }

    /// mutate (done by the caller) -> build snapshot -> publish with generation + 1 -> queue the
    /// events. A reader woken by an event therefore sees at least that generation. One publish per
    /// command, so no snapshot is ever half-updated.
    func publish(_ events: [EngineEvent], rejection: EngineStatus?) {
        var events = events
        // The folder's permission as it stands now, before anything derives from it.
        state.root = rootSnapshot
        reconcileAccountInfo()
        // A sign-out, a new account, a site or a folder change retires the run in flight.
        if supersedeRunIfStale() { events.append(.syncStatus) }
        for event in startDueCourseRefresh() where !events.contains(event) { events.append(event) }
        // Starting it can lose the account.
        state.root = rootSnapshot
        reconcileRecordings()
        reconcileIdlePhase()
        // Only for the folder it was saved for, and never for nobody.
        func ofThisFolder(_ saved: (rootID: UUID, at: Date)?) -> Date? {
            saved.flatMap { $0.rootID == state.settings.rootID && state.account.state != .notConnected ? $0.at : nil }
        }
        state.sync.lastCompleteSyncAt = ofThisFolder(runtime.lastComplete)
        state.sync.lastIncompleteSyncAt = ofThisFolder(runtime.lastIncomplete)
        reconcileWatches()
        reconcileHomeMaterials()
        // Every input of the schedule changes through a publish, so this is the one place it is rebuilt.
        if reconfigureSchedule() { events.append(.syncStatus) }
        // Whatever changed the choices (a command, a run's end, a retired account) announces it once.
        let published = box.read()
        if state.choices != published.choices, !events.contains(.choices) { events.append(.choices) }
        // A validating refresh, a revoked identity or an expiry can change them on a path with no `.account`.
        if state.account.displayName != published.account.displayName || state.account.availableFunctions != published.account.availableFunctions
            || state.account.validatedUserID != published.account.validatedUserID,
           !events.contains(.account) { events.append(.account) }
        // Every attempt is announced, also one that leaves the account as it was (a repeated cancel, a busy refusal).
        if state.signIn != published.signIn, !events.contains(.account) { events.append(.account) }
        // The files and the folder sheets are part of the course pages, and so of `.courses`, as is the folder.
        if !events.contains(.courses), state.root != published.root || state.materials != published.materials || state.organize != published.organize
            || state.moduleFolders != published.moduleFolders { events.append(.courses) }
        if !events.contains(.recordings), state.recordings != published.recordings { events.append(.recordings) }
        if state.studyTimer != published.studyTimer { events.append(.studyTimer) }
        armStudyTimer()
        state.generation += 1
        state.lastRejection = rejection
        box.publish(state)
        for event in events { queue(event) }
        if !runWaiters.isEmpty { resumeRunWaiters() }
        if !folderWaiters.isEmpty { resumeFolderWaiters() }
    }

    private func publish(_ event: EngineEvent, rejection: EngineStatus?) { publish([event], rejection: rejection) }

    /// The only place an event enters the delivery stream, right after `box.publish`.
    private func queue(_ event: EngineEvent) {
        if event == .syncStatus { statusCoalescer.queue(state.generation) }
        if event == .notification { notificationCoalescer.queue(state.generation) }
        eventTap?(event, state.generation, box.read())
        events.yield(DeliveredEvent(event: event, generation: state.generation))
    }
}

// MARK: Account (#455)

extension BeepbarEngine {
    /// The only I/O of the account slice at start: one read of the stored token. As 4.0.x
    /// `handleCredentialStorageError`, a corrupt one counts as none; one that cannot be read is
    /// neither used nor forgotten: not connected, with nothing recorded or deleted over it. An
    /// expired flag wins.
    fileprivate static func initialAccount(
        settings: EngineSettings, credentials: any CredentialStore
    ) -> (AccountSnapshot, token: String?, unreadable: Bool) {
        var token: String?
        var unreadable = false
        do { token = try credentials.load() } catch {
            let known = error as? CredentialStoreError
            unreadable = known != .corrupt && known != .absent
        }
        let state: AccountState = token != nil ? (settings.credentialExpired ? .expired : .connected) : .notConnected
        let account = AccountSnapshot(
            state: state, feedback: nil, isAuthenticating: false, userID: nil, accountEpoch: 0, credentialUnreadable: unreadable)
        return (account, token, unreadable)
    }

    /// The stored folder and token are the pair last validated (or the one found at the upgrade):
    /// automatic sync stays scheduled; its first run validates before touching the folder.
    static func launchSchedulePermission(
        platform: EnginePlatform, settings: EngineSettings, token: String?, legacy: LegacyRootRecord?
    ) -> (path: String, siteID: String)? {
        guard let token, let path = settings.rootPath, let rootID = settings.rootID else { return nil }
        let site = MoodleSite.site(id: settings.moodleSite).id
        let fingerprint = CourseListSnapshot.credentialFingerprint(token: token, siteID: site)
        let known = verifiedRecord(platform: platform)?.fingerprint == fingerprint || (legacy?.rootID == rootID.uuidString && legacy?.fingerprint == fingerprint)
        return known ? (path, site) : nil
    }

    private static func verifiedRecord(platform: EnginePlatform) -> VerifiedIdentityRecord? {
        guard case .data(let data)? = platform.settings.value(EngineSettings.Key.verifiedIdentity) else { return nil }
        return try? JSONDecoder().decode(VerifiedIdentityRecord.self, from: data)
    }

    /// Whom Moodle named for the stored token, on this site, when it was last validated.
    static func recordedUserID(platform: EnginePlatform, settings: EngineSettings, token: String?) -> Int? {
        let site = MoodleSite.site(id: settings.moodleSite).id
        guard let token, let record = verifiedRecord(platform: platform), record.version == 1, record.siteID == site,
              record.fingerprint == CourseListSnapshot.credentialFingerprint(token: token, siteID: site) else { return nil }
        return Int(record.userID)
    }

    private func beginLogin(token: String, cookies: [EngineCookie], validator: any AccountValidator) {
        loginSerial += 1
        let serial = loginSerial
        verifySerial += 1
        state.account.credentialCheck = nil
        let attempt = state.signIn.attempts
        state.account.isAuthenticating = true
        state.account.feedback = nil
        // The validation suspends this task, not the actor: later commands, including a newer
        // login, run meanwhile. `finishLogin` re-enters the actor and checks `serial`.
        intake.beginWork()
        Task { [weak self, intake] in
            defer { intake.endWork() }
            let result: Result<WeBeepSiteInfo, any Error>
            do { result = .success(try await validator.validateToken(token)) } catch { result = .failure(error) }
            await self?.finishLogin(serial: serial, attempt: attempt, token: token, cookies: cookies, result: result)
        }
    }

    private func finishLogin(serial: UInt64, attempt: UInt64, token: String, cookies: [EngineCookie], result: Result<WeBeepSiteInfo, any Error>) async {
        guard serial == loginSerial, !state.isShutDown else {
            platform.log.log(.info, "stale login validation discarded")
            return
        }
        state.account.isAuthenticating = false
        var events: [EngineEvent] = []
        var signedIn = false
        switch result {
        case .success(let info):
            do {
                // Asked before the stored token and the identity below are replaced.
                let sameAccount = isSignedInAccount(info.userID)
                try platform.credentials.save(token)
                // The launch could not record what was stored; this sign-in must not pass for it.
                if credentialUnreadable {
                    credentialUnreadable = false
                    state.sync.phase = .readyUnchecked
                    ownership.legacy = Self.loadLegacyRecord(platform: platform, settings: state.settings, token: nil)
                }
                lastSignInKeptSavedResults = sameAccount
                // A new sign-in to the same account keeps its files on screen and its Undo (as 4.0.x).
                if (state.account.userID ?? ownership.identity.map { Int($0.owner.userID) }) != info.userID { purgeMaterials() }
                state.account = AccountSnapshot(
                    state: .connected, feedback: nil, isAuthenticating: false, userID: info.userID,
                    accountEpoch: state.account.accountEpoch + 1)
                recordIdentity(userID: info.userID, token: token)
                accountInfo = info
                state.signIn.succeeded = attempt
                forgetCourses(keepingSavedSyncResults: sameAccount)
                // 4.0.x `completeLogin` loads the list: due now if it is on screen (`startDueCourseRefresh`).
                listVisibility.wantsRefresh = listVisibility.visible
                clearFailureRecords()
                purgeNotifications()
                if updateSettings([.credentialExpired(false)]) { events.append(.settings) }
                signedIn = true
            } catch {
                state.account.feedback = AccountFeedback.notSaved
            }
        case .failure(let error):
            state.account.feedback = (error as? WeBeepAPIError) == .invalidToken ? AccountFeedback.invalidToken : AccountFeedback.notSaved
        }
        events.append(.account)
        publish(events, rejection: nil)
        if signedIn {
            // After the publish, which forgets the account before and its cookies (#234). None offered: those held stay, as
            // on the Mac, whose host passes none here and offers them itself. Never kept anywhere else (#849).
            if !cookies.isEmpty, let owner = state.account.userID { offerSession(cookies.compactMap(\.httpCookie), owner: owner) }
            if await resolveOwnership() {
                publish([.courses], rejection: nil)
                refreshOpenMaterials()
            }
            // Not `rootWasAuthorized`: it reads the choices at once, while the old account's resolution
            // or run may still change them.
            await restoreChoicesAfterLogin()
        }
    }

    /// Whether `userID` on the current site is the account this session already knows, expired or not:
    /// then a sign-in keeps the saved sync results (4.0.x `completeLogin`). Every id held must agree. With
    /// none held, as after a relaunch, the one on disk decides, and nothing there counts as another
    /// account. Not proof of who saved them: a token replaced behind the
    /// engine leaves the ids apart only if a sign-in set `account.userID` before; with none, all of them
    /// name the new user. So nothing is shown on this answer alone (`forgetCourses`, `restoreSyncResult`).
    private func isSignedInAccount(_ userID: Int) -> Bool {
        if let owner = ownership.identity?.owner, owner.siteID != courseSite.id { return false }
        let known = [state.account.userID, ownership.identity.map { Int($0.owner.userID) }, accountInfo?.userID].compactMap { $0 }
        if known.isEmpty { return storedAccountUserID() == userID }
        return known.allSatisfy { $0 == userID }
    }

    /// The account of this site the data on disk belongs to: the last validation of this version, if the
    /// stored token is still the validated one, else what 4.0.x last accepted. 4.0.x stores another
    /// token after a rollback; a missing one says nothing about which of the two records is newer.
    private func storedAccountUserID() -> Int? {
        let site = courseSite.id
        if let record = storedRecord(VerifiedIdentityRecord.self, EngineSettings.Key.verifiedIdentity) {
            guard record.version == 1, let token = try? platform.credentials.load() else { return nil }
            if record.fingerprint == CourseListSnapshot.credentialFingerprint(token: token, siteID: site) {
                return record.siteID == site ? Int(record.userID) : nil
            }
        }
        guard let prior = platform.priorAccount?(), prior.siteID == site else { return nil }
        return Int(prior.accountID)
    }

    /// Once, for a launch that found the credential absent or corrupt (4.0.x `credentialIsGone`): the
    /// account's saved results and queued notifications go. Exclusions stay (#581). Writes only what
    /// is there to remove.
    fileprivate func retireAfterGoneCredential() {
        guard launchCredentialGone else { return }
        launchCredentialGone = false
        clearSavedSyncResults()
        purgeStoredNotifications()
    }

    /// Forgets the account (not a running sign-in) and starts a new epoch.
    func resetAccount() {
        let wasUnreadable = credentialUnreadable
        forgetRecordings()
        verifySerial += 1
        state.account = AccountSnapshot(
            state: .notConnected, feedback: nil, isAuthenticating: state.account.isAuthenticating, userID: nil,
            accountEpoch: state.account.accountEpoch + 1)
        clearFailureRecords()
        purgeNotifications()
        forgetIdentity()
        accountInfo = nil
        state.signIn.succeeded = nil
        purgeMaterials()
        forgetCourses()
        // The credential turned out to be gone: recorded as a launch that finds none records it.
        if wasUnreadable { ownership.legacy = Self.loadLegacyRecord(platform: platform, settings: state.settings, token: nil) }
    }
}

extension EngineCommand: CustomStringConvertible, CustomDebugStringConvertible {
    public var debugDescription: String { description }

    /// The case name only: a command can carry a token-bearing URL and cookie values, and logs and
    /// test failure output must never show them.
    public var description: String {
        switch self {
        case .setLanguage: "setLanguage"
        case .updateSettings: "updateSettings"
        case .wait: "wait"
        case .completeLogin: "completeLogin"
        case .refreshCourses: "refreshCourses"
        case .loadSavedCourses: "loadSavedCourses"
        case .setCourseListVisible: "setCourseListVisible"
        case .studyTimer: "studyTimer"
        case .setCourseEnabled: "setCourseEnabled"
        case .renameCourseFolder: "renameCourseFolder"
        case .setCourseColor: "setCourseColor"
        case .resetCourseColors: "resetCourseColors"
        case .loadCourseImage: "loadCourseImage"
        case .showHome: "showHome"
        case .showMaterials: "showMaterials"
        case .listMaterials: "listMaterials"
        case .cancelMaterialChange: "cancelMaterialChange"
        case .changeMaterial: "changeMaterial"
        case .undoMaterialChange: "undoMaterialChange"
        case .openOrganize: "openOrganize"
        case .previewOrganize: "previewOrganize"
        case .backOrganize: "backOrganize"
        case .applyOrganize: "applyOrganize"
        case .closeOrganize: "closeOrganize"
        case .openModuleFolders: "openModuleFolders"
        case .previewModuleFolder: "previewModuleFolder"
        case .applyModuleFolder: "applyModuleFolder"
        case .deleteModuleRule: "deleteModuleRule"
        case .closeModuleFolders: "closeModuleFolders"
        case .setRoot: "setRoot"
        case .confirmRootOwnership: "confirmRootOwnership"
        case .startSync: "startSync"
        case .cancelSync: "cancelSync"
        case .cancelHostTick: "cancelHostTick"
        case .acknowledgeExcludedUpdates: "acknowledgeExcludedUpdates"
        case .hostTick: "hostTick"
        case .acknowledgeNotifications: "acknowledgeNotifications"
        case .discardNotification: "discardNotification"
        case .resolveChoice: "resolveChoice"
        case .retryRecovery: "retryRecovery"
        case .abandonPendingMoves: "abandonPendingMoves"
        case .signOut: "signOut"
        case .expireCredential: "expireCredential"
        case .credentialStorageFailed: "credentialStorageFailed"
        case .verifyCredential: "verifyCredential"
        case .recordings: "recordings"
        case .clearRenameError: "clearRenameError"
        case .markFileNewsSeen: "markFileNewsSeen"
        case .shutdown: "shutdown"
        }
    }
}

extension BeepbarEngine {
    /// On Windows a drive-absolute path (`X:\` or `X:/`) or a full UNC path (`\\server\share`); `/x` and
    /// `\\server` alone are not. Elsewhere a path starting with `/`. No NUL.
    static func isAbsolutePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.utf8.contains(0) else { return false }
#if os(Windows)
        let scalars = Array(path.unicodeScalars)
        let isSeparator: (Unicode.Scalar) -> Bool = { $0 == "\\" || $0 == "/" }
        if scalars.count >= 3, scalars[0].isASCII, scalars[0].properties.isAlphabetic, scalars[1] == ":", isSeparator(scalars[2]) { return true }
        if scalars.count >= 2, scalars[0] == "\\", scalars[1] == "\\" {
            let parts = path.dropFirst(2).split(whereSeparator: { $0 == "\\" || $0 == "/" })
            return parts.count >= 2
        }
        return false
#else
        return path.hasPrefix("/")
#endif
    }
}
