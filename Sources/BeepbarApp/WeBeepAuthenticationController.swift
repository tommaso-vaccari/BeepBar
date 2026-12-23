import AppKit
import Combine
import Foundation
import SwiftUI
import os
import WebKit
import BeepbarCore
import BeepbarEngine

// The sync state, result and copy are the engine's (#465).
typealias AppSyncState = EngineSyncState

/// What "Risparmio dati" (Data Saver) shows while it holds automatic sync back. Written for
/// people who don't know what a metered network is: what is happening, that it resumes by itself,
/// and that «Sincronizza ora» still downloads.
extension DataSaverPause {
    /// Window headline and menu title. Names the setting, so the user knows where it comes from.
    var title: String { tr("In pausa per Risparmio dati", "Paused by Data Saver") }

    /// One short line for the status menu.
    var compactDetail: String {
        switch self {
        case .hotspot: tr("In attesa del Wi-Fi", "Waiting for Wi-Fi")
        // Not "waiting for Wi-Fi": Low Data Mode is often turned on for a Wi-Fi network.
        case .lowDataMode: tr("Modalità dati ridotti attiva", "Low Data Mode is on")
        }
    }

    /// The window's explanation.
    var detail: String {
        switch self {
        case .hotspot: tr("Il Mac usa l'hotspot del telefono: BeepBar riprende da sola quando torni sul Wi-Fi, così non consuma i tuoi dati. «Sincronizza ora» scarica subito.", "Your Mac is using your phone's hotspot: BeepBar picks up again by itself once you're back on Wi-Fi, so it doesn't use up your data. “Sync now” downloads right away.")
        case .lowDataMode: tr("Su questa rete è attiva la Modalità dati ridotti: BeepBar riprende da sola quando passi a un'altra rete o la disattivi. «Sincronizza ora» scarica subito.", "Low Data Mode is on for this network: BeepBar picks up again by itself when you switch to another network or turn Low Data Mode off. “Sync now” downloads right away.")
        }
    }
}

/// What an automatic run reads about the Mac before it starts. Injected so tests can stand in for
/// Low Power Mode, a phone hotspot or a network change midway without depending on the Mac that
/// runs them; no test may reach the real `NWPathMonitor`.
struct AutomaticSyncEnvironment: Sendable {
    var isLowPowerModeEnabled: @Sendable () -> Bool
    /// Read only while "Risparmio dati" is on; `nil` when macOS gives no answer.
    var currentNetwork: @Sendable () async -> NetworkPathConditions?

    static let system = AutomaticSyncEnvironment(
        isLowPowerModeEnabled: { ProcessInfo.processInfo.isLowPowerModeEnabled },
        currentNetwork: { await NetworkPathReader.current() }
    )

    /// A Mac on mains power and an ordinary network, whatever the real one is doing.
    static func fixed(lowPowerMode: Bool = false, network: NetworkPathConditions? = .unrestricted) -> AutomaticSyncEnvironment {
        AutomaticSyncEnvironment(isLowPowerModeEnabled: { lowPowerMode }, currentNetwork: { network })
    }
}

enum AccountState: Equatable {
    case notConnected
    case connected
    case expired

    var title: String {
        switch self {
        case .notConnected: tr("Nessun account collegato", "No account connected")
        case .connected: tr("Account collegato", "Account connected")
        case .expired: tr("Accesso scaduto", "Sign-in expired")
        }
    }
}

/// Everything `StatusItemController.menuNeedsUpdate(_:)` needs to draw the menu, precomputed
/// on the main actor and read back without touching any `@MainActor`-isolated member. See
/// `menuBarSnapshot` for why this exists.
struct MenuBarSnapshot: Sendable {
    let title: String
    let detail: String
    let actionTitle: String
    let openTitle: String
    let quitTitle: String
    /// Header of the recordings section ("Registrazioni"); unused while `recordingLines` is empty.
    let recordingsTitle: String
    /// One line per synced course with a known watch summary ("Analisi 2 — 12/30 · ~14 h"), at
    /// most `WeBeepAuthenticationController.maxRecordingMenuLines`, already in the current
    /// language. Empty means the menu has no recordings section at all.
    let recordingLines: [RecordingMenuLine]
    /// The «Tocco» icon's look and its label (wave 4, issue #347), pushed to the status item with
    /// `onMenuBarIconChange` in the same main-actor turn as the state.
    var iconState: MenuBarIconState = .idle
    /// Only `.synced` authorizes a completion pop; refreshed with syncState.
    var iconSyncSucceeded = false
    /// Everything the menu bar panel draws (`MenuPanelView`), in the current language.
    var panel: MenuPanelSnapshot = .empty
}

/// The lecture the panel's «In aula» just ticked, so its «Annulla» can untick it.
struct MenuPanelUndo: Equatable {
    /// A late accepted reversal must not clear a newer mark of the same lecture (#347).
    let id = UUID()
    let courseID: Int64
    let recording: RecmanRecording
}

/// What a click on a course's recordings line in the menu bar carries to the main actor: who,
/// which course, which archive key, and nothing else. The lecture itself is deliberately not in
/// it: the main actor re-resolves the course's *current* next lecture when the click arrives
/// (`WeBeepAuthenticationController.playNextRecording`), so a click on a menu drawn before a
/// checkpoint plays what the student is missing now. A plain `Sendable` value, because it is the
/// item's `representedObject` and is read by the `nonisolated` menu action, which must touch no
/// main-actor state (issue #30).
struct RecordingMenuTarget: Sendable, Equatable {
    /// The WeBeep account (`recordingsOwnerUserID`) the line was drawn for: a click on a menu
    /// drawn for another account is ignored.
    let owner: Int
    /// The WeBeep course the line stands for, which must still be synced when the click arrives.
    let courseID: Int64
    /// The archive key whose summary's `next` is played.
    let key: RecmanCourseKey
}

/// One recordings line as the menu draws it, in one language (`recordingMenuSection`).
/// `target` is nil for a line with nothing to play (every lecture done, or no known next
/// lecture): such a line stays grey and has no action.
struct RecordingMenuLine: Sendable, Equatable {
    let title: String
    /// "Riproduci: «Lezione 3»", only on a line with a target.
    let toolTip: String?
    let target: RecordingMenuTarget?
}

/// One recordings line in both languages, as `WeBeepAuthenticationController` keeps it between
/// rebuilds (a language switch needs no rebuild). `hint` and `target` are both set or both nil.
struct RecordingMenuEntry: Equatable {
    let text: BilingualText
    let hint: BilingualText?
    let target: RecordingMenuTarget?
}

/// How one materials run ended, named after the app's own code paths, so each path records what
/// happened and the mapping to `RecordingsMaterialsOutcome` stays one pure, table-tested function
/// (`WeBeepAuthenticationController.recordingsOutcome(for:)`). A run that never ended for its own
/// operation (superseded, never started) records nothing at all: there is deliberately no case
/// that a forgotten path could fall into by default.
enum MaterialsRunEnd: Equatable, Sendable {
    /// `completeSync` finished and published its result.
    case completed(conflicts: Int, failures: Int)
    /// `completeSync`: `finishReconciliation` threw (the pending choices couldn't be read).
    case pendingChoicesUnreadable
    /// `cancelledSync`, from any path ("Annulla", a cancelled task, quit).
    case cancelled
    /// `failedSync` with a WeBeep error.
    case serviceFailure(SyncServiceFailure)
    /// A local failure: `failedSync(error: nil)`, `busySync`, the enabled scopes unreadable.
    case localFailure
    /// `pausedMidRun`: Data Saver stopped an automatic run midway.
    case pausedMidRun(DataSaverPause)
    /// `runAutomaticSync`: `AutomaticSyncPolicy.decision` held the run back.
    case notRun(AutomaticSyncDecision)
    /// `runAutomaticSync`: the schedule was rebuilt while the network was read.
    case scheduleChanged
    /// Nothing to sync with: no root or database, no enabled course, nothing selected, no folder.
    case unconfigured
    /// `deferredAutomaticSync`: the folder was busy (`RootOperationGateError`) for an automatic run.
    case deferredWhileBusy
    /// `handleCredentialStorageError`, from a manual or an automatic run.
    case credentialUnavailable
    /// Superseded (sign-out, site or folder change mid-run) or never started (another operation
    /// was active): nothing ended for this operation.
    case superseded
}

@MainActor final class WeBeepAuthenticationController: NSObject, ObservableObject {
    // Plain, non-isolated, single-writer/single-reader-on-main-thread cache of the menu bar's
    // derived text. StatusItemController's NSMenuDelegate/target-action methods are invoked by
    // AppKit via Objective-C dispatch, which forces the Swift runtime to dynamically re-verify
    // "is this the main executor?" before touching any `@MainActor`-isolated member — a check
    // that crashed with SIGBUS at a fixed address in libswiftCore.dylib on every morning wake,
    // both pre- and post- the MenuBarExtra→NSStatusItem rewrite (issue #30, PR #31). Reading a
    // `nonisolated(unsafe)` plain struct instead of calling an isolated computed property skips
    // that dynamic check entirely rather than relocating it. Safe because every write happens
    // synchronously on the main actor (already the only thread that ever mutates this object),
    // and the only other reader is AppKit's menu-tracking callback, which also only ever runs
    // on the main thread.
    //
    // `refreshMenuBarSnapshot()` is called from `didSet` on every stored property that feeds
    // `menuBarAction`/`menuBarTitle`/`menuBarActionTitle`/`menuBarDetail`/iconState/iconSyncSucceeded (currently: syncState,
    // accountState, hasStoredCredential, recoveryBlocked, conflicts, rootURL, activeOperationID,
    // dataSaverPause). iconSyncSucceeded additionally compares stateBeforeSync, captured before
    // publishing checking/syncing and cleared after activeOperationID's end-of-run refresh, and
    // `setLanguage(_:)` calls it since every label depends on `AppLanguage.current`. The
    // recordings lines (`recordingMenuLines`) are fed by courses, lastRunCourses (stands in for
    // `courses` while it is empty), enabledCourseIDs,
    // courseFolders, watchSummaries and siteInfo (the account is the `owner` of each line's click
    // target, so a menu drawn for one account never plays for another), whose `didSet` calls
    // `recordingMenuInputsChanged()`, which rebuilds the lines (text, tooltip and click target)
    // and then calls `refreshMenuBarSnapshot()` (always, since the panel's cards read the same
    // inputs even when the lines don't change).
    // The panel and the «Tocco» icon (`menuPanelInputs`, wave 4, issue #347) also read
    // remoteChanges, automaticSyncEnabled, automaticSyncInterval, menuPanelLayout, menuPanelProgressStyle, menuPanelUndo,
    // panelLastSuccess (updated by syncState, cleared with rootURL),
    // panelNextAttempt (scheduler lifecycle, cleared with rootURL), panelPolimiExpiration,
    // the sync progress (`progressAccepted` refreshes) and the Recordings switch and Polimi
    // session (`panelRecordingsEnabled`, `panelRecordingsNeedsSignIn`, fed from the Recordings
    // controller's publishers in `makeRecordings`); each of those has the same `didSet`. If you make
    // those computed properties depend on anything else, add a matching
    // `didSet { refreshMenuBarSnapshot() }` to that property too, or the menu bar will silently
    // go stale instead of crashing loudly.
    private(set) nonisolated(unsafe) var menuBarSnapshot = MenuBarSnapshot(title: "", detail: "", actionTitle: "", openTitle: "", quitTitle: "", recordingsTitle: "", recordingLines: [])
    /// Main-actor push; AppKit callbacks read only the snapshot and hop for actions.
    var onMenuBarIconChange: (@MainActor (MenuBarIconState) -> Void)?
    private var lastMenuBarIcon: MenuBarIconState?
    private var lastMenuBarIconLabel: String?
    /// Pushes a new panel snapshot while the panel is open (`isMenuPanelShown`), so it redraws in
    /// place; nothing is pushed while it is closed (quiet at rest). Set by `MenuPanelController`'s
    /// owner on the main actor.
    var onMenuPanelChange: (@MainActor (MenuPanelSnapshot) -> Void)?
    /// Set by `MenuPanelController` as it shows and hides the panel.
    var isMenuPanelShown = false
    /// The panel's course layout, the student's choice from the layout switch, saved on change.
    @Published private(set) var menuPanelLayout: MenuPanelLayout = .list {
        didSet { if menuPanelLayout != oldValue { refreshMenuBarSnapshot() } }
    }
    /// How the cards show lessons. Chosen in Settings from slice 3h; read once at launch here.
    @Published private(set) var menuPanelProgressStyle: MenuPanelProgressStyle = .histogram {
        didSet { if menuPanelProgressStyle != oldValue { refreshMenuBarSnapshot() } }
    }
    /// Account- and root-scoped timing survives `.failed`, whose `lastSyncSummary` is nil (#347).
    private var panelLastSuccess: Date?
    private var panelNextAttempt: Date? {
        didSet { if panelNextAttempt != oldValue { refreshMenuBarSnapshot() } }
    }
    /// Session expiry pushed by the existing Recordings lifecycle (#347).
    private var panelPolimiExpiration: Date? {
        didSet { if panelPolimiExpiration != oldValue { refreshMenuBarSnapshot() } }
    }
    /// The lecture «In aula» ticked, until panel close or an accepted reversal (#347).
    private var menuPanelUndo: MenuPanelUndo? {
        didSet { if menuPanelUndo != oldValue { refreshMenuBarSnapshot() } }
    }
    /// The Recordings controller's switch and Polimi session as its publishers last sent them
    /// (`makeRecordings`); `nil` until the controller exists, when the saved switch stands in.
    private var panelRecordingsEnabled: Bool? {
        didSet { if panelRecordingsEnabled != oldValue { refreshMenuBarSnapshot() } }
    }
    private var panelRecordingsNeedsSignIn = false {
        didSet { if panelRecordingsNeedsSignIn != oldValue { refreshMenuBarSnapshot() } }
    }
    private var recordingsPanelSubscriptions: [AnyCancellable] = []
    private var panelManualLessons = ManualWebexLessons()
    nonisolated static let menuPanelLayoutKey = "io.github.tvaccari.beepbar.menu-panel-layout.v1"
    nonisolated static let menuPanelProgressKey = "io.github.tvaccari.beepbar.menu-panel-progress.v1"
#if DEBUG
    /// The `--ui-preview --panel=<state>` harness's state, shown instead of the resolved one.
    var menuPanelStateOverride: ShellSyncState? { didSet { refreshMenuBarSnapshot() } }
#endif

    // Invariant for the window: every stored property a view reads, directly or through a
    // computed property (`isSyncActive`, `canSynchronize`, `lastSyncSummary`…), must be
    // `@Published` or derived synchronously from one (like `defaultCourseFolders` from `courses`).
    // A plain `var` redraws nothing on its own and only looks right while some other published
    // change happens to follow it; see `activeOperationID` for the stuck "Annulla" this caused.
    // A property feeding both the menu bar and the window needs `@Published` and the
    // `refreshMenuBarSnapshot()` `didSet` described above.
    @Published private(set) var isAuthenticating = false
    @Published private(set) var isVerifying = false
    @Published private(set) var isLoadingCourses = false
    @Published private(set) var courseLoadError: BilingualText?
    @Published private(set) var courses: [RemoteCourseSummary] = [] {
        didSet {
            defaultCourseFolders = Self.defaultFolders(for: courses, saved: courseFolders)
            recordingMenuInputsChanged()
        }
    }
    /// Where `courses` comes from (#98): `.saved` while the window shows the list saved at an
    /// earlier launch and Moodle has not confirmed it in this one, `.current` once it has. Every
    /// assignment of `courses` that changes its origin sets this in the same main-actor turn, so
    /// the label under "Corsi" never describes another list. A sync asks Moodle for the list
    /// first unless this is `.current`: saved enrollments never decide what is synced.
    @Published private(set) var courseListFreshness: CourseListFreshness = .unknown
    /// The saved course list (`course-list.json` next to `sync.sqlite`), shared with the engine,
    /// which reads, writes and deletes it. The controller only peeks at it for Terminal and applies
    /// its age limit when a run starts. Tests and previews point it at a throwaway folder.
    private let courseListStore: CourseListSnapshotStore
    /// Bumped whenever the account may change: sign-out, another university, a new sign-in, the
    /// stored credential gone. Work of this controller that began under an earlier value is dropped.
    private var courseListEpoch = 0
    /// A course list the window wants that is not being loaded yet (#98): from the moment the window
    /// opens until the engine starts (`isLoadingCourses` takes over), and while a run holds it back.
    /// The window shows the loading state meanwhile instead of "no courses".
    @Published private(set) var isPreparingCourseList = false
    /// Bumped when the configuration window closes, so a window-open refresh still waiting for
    /// the bootstrap knows its window is gone and asks nothing (#98).
    private var windowGeneration = 0
    /// Whether the configuration window is open: from `refreshOnWindowOpen()` to `windowClosed()`,
    /// minimized included.
    private var isWindowOpen = false
    /// The window opened during a run: the engine cannot see the controller's runs, so it is told
    /// the list is visible when the run ends.
    private var courseListVisibilityDeferred = false
    private var coursesLoadTrace: OSSignpostIntervalState?
    /// Set when the app starts quitting: a sync wound down by the quit must not start a course
    /// refresh on its way out (`endOperation`).
    private var isTerminating = false
    /// True once the launch bootstrap has finished (always, in a test controller): until then the
    /// account isn't known, so an opening window shows the loading state, not a sign-in prompt.
    private var hasBootstrapped = false
    /// Only `.authorized` lets a run or a file action use the folder (#581). The engine decides.
    @Published private(set) var rootAuthorization: RootAuthorization = .noRoot
    /// Why the folder in use is not usable.
    @Published private(set) var rootMessage: BilingualText?
    /// A folder just picked that could not be used, or why the folder in use cannot be opened.
    @Published private(set) var rootError: BilingualText?
    /// The folder's question or notice (#621).
    private(set) var rootPrompt: RootPrompt?
    private var rootDialog: RootPromptDialog?
    /// The configured folder that was not there at launch: shown as no folder, as 4.0.x does,
    /// until the engine opens it.
    private var missingRootAtLaunch: URL?
    private var rootChangeTask: Task<Void, Never>?
    /// Whether the window shows the list saved at an earlier launch: its switches and renames are
    /// off until Moodle confirms it, so a saved list never records anything (#98).
    var isShowingSavedCourseList: Bool {
        if case .saved = courseListFreshness { return true }
        return false
    }
    @Published private(set) var hasStoredCredential: Bool {
        didSet {
            if !hasStoredCredential {
                conflictChoiceFeedback = nil
                authenticationFeedback = nil
            }
            refreshMenuBarSnapshot()
        }
    }
    /// Refused or failed choices stay visible in Activity’s To resolve section until the next choice.
    @Published private(set) var conflictChoiceFeedback: BilingualText?
    /// Login failures belong beside the sign-in button, including during onboarding.
    @Published private(set) var authenticationFeedback: BilingualText?
    @Published private(set) var status = tr("Avvio BeepBar…", "Starting BeepBar…")
    @Published private(set) var syncState: AppSyncState = .starting {
        didSet {
            // Update on state transitions, never on a panel open (#347).
            if let summary = lastSyncSummary, summary.failures == 0 {
                panelLastSuccess = summary.completedAt
            }
            refreshMenuBarSnapshot()
        }
    }
    @Published private(set) var accountState: AccountState = .notConnected {
        didSet { refreshMenuBarSnapshot() }
    }
    @Published private(set) var selectedSite: MoodleSite
    @Published private(set) var rootURL: URL? {
        didSet {
            if rootURL != oldValue {
                clearTerminalRuns()
                resetCourseMaterials()
                // A never-synced folder must not inherit the previous folder's success or retry
                // while its persisted state is restored, or in later failed states (#347).
                panelLastSuccess = nil
                panelNextAttempt = nil
            }
            refreshMenuBarSnapshot()
        }
    }
    @Published private(set) var needsOnboarding: Bool
    /// Mirrors `AppLanguage.current`; published so the window rebuilds in the new language.
    @Published private(set) var language: AppLanguage
    @Published private(set) var enabledCourseIDs: Set<Int64> {
        didSet {
            guard enabledCourseIDs != oldValue else { return }
            dataSaverPause = nil
            configureBackgroundScheduler()
            // A deselected course leaves the menu; its summary stays in `watchSummaries`, so
            // selecting it again brings the line back without a request.
            recordingMenuInputsChanged()
        }
    }
    /// Feeds the panel's «riprovo alle» (`MenuPanelModel.nextAttempt`), hence the refresh.
    @Published private(set) var automaticSyncEnabled: Bool {
        didSet { refreshMenuBarSnapshot() }
    }
    /// The "Notifiche" switch (#64). On unless the user turned it off; see `NotificationPolicy`.
    @Published private(set) var notificationsEnabled: Bool
    /// macOS's permission for BeepBar's notifications, `nil` until first read. Shown under the
    /// switch when macOS blocks them, since only System Settings can change that.
    @Published private(set) var notificationAuthorization: NotificationAuthorization?
    @Published private(set) var automaticSyncInterval: Int {
        didSet { refreshMenuBarSnapshot() }
    }
    /// The "Risparmio dati" switch: off unless the user turns it on. When on, automatic sync
    /// pauses on a phone hotspot or a Low Data Mode network; «Sincronizza ora» always downloads.
    @Published private(set) var dataSaverEnabled: Bool
    /// Why the last automatic run was held back by "Risparmio dati", or `nil`. Never persisted:
    /// it describes the network at that moment, and the next run that goes ahead clears it. Read
    /// through `visibleDataSaverPause`, which decides whether it is what the user sees.
    /// Invariant: it is only shown while the deferred retry that will replace it is still pending.
    /// So it is cleared when a sync starts, when the switch is turned off, when the folder changes,
    /// when an automatic run is skipped because nothing can be synced, and whenever
    /// `configureBackgroundScheduler()` rebuilds the scheduler (automatic sync turned off,
    /// Frequenza changed, signed out, sign-in expired or renewed…), since each drops the retry.
    /// Selection changes also clear it and invalidate pending network checks without moving
    /// an eligible scheduler's deadline.
    @Published private(set) var dataSaverPause: DataSaverPause? {
        didSet { refreshMenuBarSnapshot() }
    }
    @Published private(set) var recoveryBlocked = false {
        didSet {
            refreshMenuBarSnapshot()
            if recoveryBlocked != oldValue { configureBackgroundScheduler() }
        }
    }
    @Published private(set) var courseFolders: [Int64: String] = [:] {
        didSet { if courseFolders != oldValue { recordingMenuInputsChanged() } }
    }
    @Published private(set) var courseRenameErrors: [Int64: String] = [:]
    @Published private(set) var renamingCourseID: Int64?
    let progressStore = SyncProgressStore()
    @Published private(set) var conflicts: [ConflictRecord] = [] {
        didSet { refreshMenuBarSnapshot() }
    }
    @Published private(set) var resolvingConflictID: UUID?
    /// Files Moodle moved or removed that wait for the user's choice in Activity. No text of their
    /// own in the menu bar or in notifications (sync behavior document, section 7), but they count
    /// in the panel's «N file da risolvere» banner and the icon's dot, like the toolbar's
    /// (wave 4, issue #347), hence the menu bar refresh.
    @Published private(set) var remoteChanges: [RemoteChange] = [] {
        didSet { if remoteChanges.count != oldValue.count { refreshMenuBarSnapshot() } }
    }
    @Published private(set) var resolvingRemoteChangeID: UUID?
    /// A module move left half done that recovery cannot finish; the user can abandon it.
    @Published private(set) var hasPendingModuleMoves = false
    // Default folder name per course id, derived from `courses` and rebuilt only when that list
    // changes: `folder(for:)` runs for every row on every render of the course list, so it has
    // to be a lookup, not a rescan of every course name.
    private var defaultCourseFolders: [Int64: String] = [:]
    private var loginWindow: LoginWindowController?
    /// Account data derived solely from validated site info, cleared on sign-out, site or account
    /// change. It is not persisted because the next validation supplies the current account's name.
    var accountFullName: String? { siteInfo?.displayName }

    let shellGroupsCache = DerivedValueCache<ShellLiveState.GroupInputs, ShellLiveState.Groups>()
    let shellFilteredGroupsCache = DerivedValueCache<ShellLiveState.FilterInputs, ShellLiveState.Groups>()
    let courseArtwork = CourseArtworkCache()

    @Published private var siteInfo: WeBeepSiteInfo? {
        didSet {
            // Only a controller that already exists can hold another account's session; one
            // created later checks the saved session's owner when it reads it.
            guard siteInfo?.userID != oldValue?.userID else { return }
            courseArtwork.reset()
            resetCourseMaterials()
            if oldValue != nil {
                clearTerminalRuns()
                clearPanelIdentity()
            }
            // A recordings follow-up belongs to the account it started for (its owner namespace
            // and keys): another account, or none, stops it and publishes nothing.
            cancelRecordingsFollowUp()
            // The previous account's enrolled courses must not name the new account's menu lines.
            if oldValue != nil { lastRunCourses = [] }
            // The account is each recordings line's click owner (`RecordingMenuTarget.owner`):
            // rebuild the lines on every path below, even when `watchSummaries` ends up equal and
            // its own `didSet` stays silent, or the menu would keep the previous account as owner
            // and every click would be ignored (or, worse, the lines would outlive the account).
            defer { recordingMenuInputsChanged() }
            guard let userID = siteInfo?.userID else {
                // Signed out or another university: no account, so no account's numbers.
                watchSummaries = [:]
                return
            }
            // The previous account's places in lectures, watch summaries and email opt-out go with the account
            // (#148). Always, not only without a controller: one that exists but has no Polimi
            // session yet (`sessionOwner` nil) forgets nothing in `webBeepAccountChanged`, and
            // an earlier launch's copy for another account must not stay on disk. All the forgets
            // are cheap and idempotent (one settings read, a removal only for another owner).
            RecordingsController.forgetResumePoints(in: operationDefaults, notOwnedBy: userID)
            RecordingsController.forgetWatchSummary(in: operationDefaults, notOwnedBy: userID)
            RecordingsController.forgetEmailOptOut(in: operationDefaults, notOwnedBy: userID)
            RecordingsController.forgetExpiryNotice(in: operationDefaults, notOwnedBy: userID)
            recordingsStorage?.webBeepAccountChanged(to: userID)
            // After the forgets above, so a previous account's numbers can't be read back. Read
            // here, once per account, and never by creating the controller: the menu shows the
            // last known numbers without a request (lazy guarantee of `recordingsStorage`).
            let recordingsOn = (recordingsStorage?.isEnabled ?? RecordingsController.isSwitchedOn(in: operationDefaults))
                && selectedSite.university == .polimi
            if recordingsOn, recordingsStorage == nil,
               let data = operationDefaults.data(forKey: RecordingsController.manualLessonsKey(owner: userID)),
               let linked = try? PropertyListDecoder().decode(ManualWebexLessons.self, from: data) {
                updatePanelManualLessons(linked)
            }
            watchSummaries = recordingsOn ? RecordingsController.storedWatchSummaries(in: operationDefaults, owner: userID) ?? [:] : [:]
        }
    }
    /// The last known watch summary of each Recordings course, for the menu bar. Seeded from the
    /// saved copy when the account becomes known (`siteInfo`), then replaced by each push of the
    /// controller (`onWatchSummaryChange`, wired in `makeRecordings`), whose pushes are always the
    /// whole picture: before its first push the controller holds `[:]` without that meaning
    /// "none", so this is never overwritten from the controller's state, only from its pushes.
    /// Cleared when the account goes; a push of `[:]` is a reset (turn-off, account change).
    /// A deselected course keeps its entry here and is only hidden by `recordingMenuLines`.
    ///
    /// `@Published` so the Recordings sidebar's orange marker (which reads it, not the Recordings
    /// controller's copy, empty until a listing loads) redraws on a commit and only then: it never
    /// changes on a playback tick. Assigned only when the value changes, except by the account
    /// handlers above. Everything observing `authentication` (every page, not only this sidebar)
    /// redraws when a saved summary changes: at a checkpoint, a completion or a listing change,
    /// never on ticks.
    @Published private(set) var watchSummaries: [RecmanCourseKey: CourseWatchSummary] = [:] {
        didSet { if watchSummaries != oldValue { recordingMenuInputsChanged() } }
    }

    /// Reads the saved summaries when the Recordings page opens with none in memory: the seed
    /// in `siteInfo.didSet` is empty when Recordings was switched on after the account became
    /// known. Cheap (one settings read, once per appearance), never creates the Recordings
    /// controller, and does nothing without an account or with Recordings off.
    func seedWatchSummariesIfNeeded() {
        guard watchSummaries.isEmpty, let userID = siteInfo?.userID, selectedSite.university == .polimi,
              recordingsStorage?.isEnabled ?? RecordingsController.isSwitchedOn(in: operationDefaults),
              let stored = RecordingsController.storedWatchSummaries(in: operationDefaults, owner: userID) else { return }
        watchSummaries = stored
    }

#if DEBUG
    /// Test seams for the sidebar tests: set what the page reads, as a commit or a rename would.
    func setWatchSummariesForTesting(_ summaries: [RecmanCourseKey: CourseWatchSummary]) { watchSummaries = summaries }
    /// The panel harness's watched shares per course (the board's NAML «38%»).
    var watchedPercentForTesting: [Int64: Int] = [:] { didSet { panelCoursesRevision += 1 } }
    /// First launch has no stored credential. The shared shell sample sets one, which makes the
    /// onboarding's site choice read as busy (dimmed, disabled), so the onboarding harness clears it.
    func clearStoredCredentialForPreview() { hasStoredCredential = false; accountState = .notConnected }
    /// The board's «Collegato come Fabio Zorloni» (AppOnboarding3): a made-up name, memory only.
    func setPreviewAccountName(_ name: String) {
        siteInfo = WeBeepSiteInfo(userID: 1, siteURL: selectedSite.baseURL, availableFunctions: [], fullName: name)
    }
    func setCourseFoldersForTesting(_ folders: [Int64: String]) { courseFolders = folders }
#endif
    /// The enrolled courses the last automatic run fetched from WeBeep ,
    /// memory only. An automatic run never sets `courses` (only the window and "Sincronizza ora"
    /// do), so in a launch where the window was never opened the menu's recordings lines and the
    /// recordings follow-up's keys come from here instead; while `courses` is loaded it wins and
    /// this changes nothing. Cleared with the account (`retireAccount`). Feeds the menu: its
    /// `didSet` calls `recordingMenuInputsChanged()` (invariant on `menuBarSnapshot`).
    private(set) var lastRunCourses: [RemoteCourseSummary] = [] {
        didSet { if lastRunCourses != oldValue { recordingMenuInputsChanged() } }
    }
    /// The menu's recordings lines in both languages, with their click targets, rebuilt only when
    /// `courses` (or `lastRunCourses`), `enabledCourseIDs`, `courseFolders`, `watchSummaries` or the
    /// account (`siteInfo`) change, so the frequent snapshot refreshes during a sync don't rerun the course-name
    /// regexes. Resolved to one language in `refreshMenuBarSnapshot()`, which is why a language
    /// switch needs no rebuild here.
    private(set) var recordingMenuLines: [RecordingMenuEntry] = []
#if DEBUG
    /// How many times the lines were actually recomputed (not held back): lets a test prove the
    /// rebuild is coalesced meanwhile.
    private(set) var menuRebuildCountForTesting = 0
#endif
    private var database: SyncDatabase? {
        didSet { resetCourseMaterials() }
    }
    /// A snapshot only; views never query the filesystem or database while drawing (#348).
    @Published private(set) var courseMaterialsFiles: [Int64: [CourseMaterialsFile]] = [:] {
        didSet { courseMaterialsRevision &+= 1 }
    }
    /// Counts every publication of `courseMaterialsFiles` (and, when a mutation starts, the moment
    /// listings may be about to change). It is the "listing revision" for caches derived from the
    /// listings (Home's move destinations) and lets Home's batched read detect that a newer
    /// publication landed while it was reading. Not published: it moves with the listings.
    private(set) var courseMaterialsRevision = 0
    /// The active read, distinct from a missing cache entry or a completed empty listing.
    @Published private(set) var courseMaterialsLoadingCourseID: Int64?
    @Published private(set) var courseMaterialsIdentity = UUID()
    @Published private(set) var courseMaterialsProblem: CourseMaterialsFailure?
    @Published private(set) var courseMaterialsBusy = false
    @Published private var materialsHistory: [(record: CourseMaterialsUndo, course: Int64?)] = []
    var latestMaterialsUndo: CourseMaterialsUndo? { materialsHistory.last?.record }
    var materialsUndoDepth: Int { materialsHistory.count }
    #if DEBUG
    var courseMaterialsUndo: [CourseMaterialsUndo] { materialsHistory.map(\.record) }
    #endif
    @Published private(set) var courseMaterialsUpdates: [ExcludedUpdate] = []
    private var courseMaterialsRepository: CourseMaterialsRepository?
    private var courseMaterialsWorker: Task<CourseMaterialsUndo?, Error>?
    private var courseMaterialsRead: Task<[Int64: [CourseMaterialsFile]], Error>?
    private var courseMaterialsReadID = UUID()
    private var courseMaterialsCourseID: Int64?
    private var courseMaterialsReadFailed = false

    /// Created on first use (the window, a sign-out), so a launch with the window closed doesn't
    /// read anything for a feature that may be off.
    private var recordingsStorage: RecordingsController?
    /// Opens or reveals a file clicked in Attività; a fake in tests, so no test opens real apps.
    private let fileOpener: ActivityFileOpening
    /// Attività items whose click found a problem, shown on their row. Cleared whenever the
    /// displayed summary or the sync folder changes: remote ids repeat across syncs, and a file
    /// downloaded again must not inherit the previous run's warning.
    @Published private(set) var activityItemProblems: [String: ActivityItemProblem] = [:]
    private var isSigningOut = false
    private let operationGate: RootOperationGate
    /// Owns settings, the account and the stored token (#464). Never ask it for a snapshot from an
    /// AppKit menu callback.
    private let engineHost: EngineHost
    private var apiClient: WeBeepAPIClient
    // One downloader for the whole app lifetime: a per-run one would leave its URLSession and
    // delegate alive forever, since nothing invalidates them when a run ends.
    private var downloader: RemoteDownloader
    private let credentialVault: CredentialVault
    private let notificationCoordinator: SyncNotificationCoordinator
    private var backgroundScheduler: BackgroundActivityRegistration?
    /// How long a scheduler callback keeps the system activity open for the recordings follow-up
    /// before calling `completion` anyway (#187). The follow-up's listings queue behind a Play in
    /// the Recordings worker, and a Play can wait for an interactive Webex sign-in with no
    /// deadline: awaiting it unbounded kept `completion` from ever being called, so no further
    /// automatic sync was scheduled. Past the hold the follow-up goes on by itself and still
    /// publishes its result; a later automatic run merges into it rather than starting another.
    private var followUpActivityHold: Duration = .seconds(120)
    /// The automatic run of the scheduler callback in progress (#188). Kept so that dropping the
    /// schedule it belongs to (`configureBackgroundScheduler`: automatic sync turned off, Frequenza
    /// changed, signed out…) cancels it: a follow-up still inside the activity then stops, and a
    /// materials run still going (its own `syncTask`, not cancelled) starts none. Without a
    /// handle nothing could ever cancel it, and the follow-up's cancellation path was dead code.
    private var schedulerCallbackTask: Task<AutomaticSyncOutcome, Never>?
    /// Owns the real registration; tests replace it with a clock-backed registration, never macOS activity.
    private var scheduleBackgroundActivity: (TimeInterval, @escaping @Sendable (@escaping NSBackgroundActivityScheduler.CompletionHandler) -> Void) -> BackgroundActivityRegistration = { interval, callback in
        let scheduler = NSBackgroundActivityScheduler(identifier: "io.github.tvaccari.beepbar.auto-sync")
        scheduler.repeats = true
        scheduler.interval = interval
        scheduler.tolerance = interval * 0.5
        scheduler.qualityOfService = .utility
        scheduler.schedule(callback)
        return BackgroundActivityRegistration(invalidate: { scheduler.invalidate() }, shouldDefer: { scheduler.shouldDefer })
    }
    private var bootstrapTask: Task<Void, Never>?
    /// The engine's sync model, as last delivered.
    private var engineSync: SyncStatusSnapshot
    /// Runs already recorded: `RunEnd.generation` only grows.
    private var lastRunEndGeneration: UInt64 = 0
    /// A scheduler callback is waiting for its run and starts the recordings follow-up itself.
    private var schedulerAwaitsRun = false
    private var recoveryTask: Task<Void, Never>?
    private var choiceRecordsTask: Task<Void, Never>?
    private var notificationDelivery: Task<Void, Never>?
    private var attemptedNotificationID: Int64 = 0
    /// An excluded-update notification macOS did not show: it and what follows stay unacknowledged.
    private var unshownExcludedID: Int64?
#if DEBUG
    private var previewSyncTask: Task<Void, Never>?
#endif
    private var terminalRuns: [TerminalRun] = []
    private var terminalIdentityGeneration = 0
    /// The Recordings listings refresh that follows a sync run (owner decision 2026-10-12, see
    /// `RecordingsSyncPolicy`). Deliberately OUTSIDE `syncTask`: "Esci" and a quit from outside
    /// wait for `syncTask` (`prepareForTermination`), and a WebKit listing must never hold a quit
    /// (AGENTS.md, quit path). For the same reason `prepareForTermination` neither returns nor
    /// touches it: the process simply exits under it. It never calls `setSyncState`, never touches
    /// `activeOperationID` and never notifies a failure, so the menu and Home keep showing the
    /// materials result only. At most one runs: a sync ending while it runs merges into it.
    /// Cancelled with the identity it was started for (`cancelRecordingsFollowUp`).
    private var recordingsFollowUp: Task<Void, Never>?
    /// Identifies `recordingsFollowUp`, so a finishing task clears only itself.
    private var recordingsFollowUpID: UUID?
    /// Whether a "Sincronizza ora" relies on `recordingsFollowUp` (started it or merged into it),
    /// so dropping the schedule never stops it (RB-001 of #188). Replaced with each new follow-up.
    private var recordingsFollowUpReliance = FollowUpReliance()
    /// Bumped by `cancelRecordingsFollowUp`: a follow-up that resumes under an older value belongs
    /// to an account, site or folder that is gone and publishes nothing.
    private var recordingsFollowUpGeneration = 0
    /// The "sign-in expired" notification of a skipped follow-up (`announceRecordingsSessionExpiry`).
    private var recordingsExpiryAnnouncement: Task<Void, Never>?
    /// How each operation's materials run ended, recorded by its ending path while it is still
    /// the active operation and taken once by the tail that starts the follow-up. An operation
    /// with no entry was superseded: no follow-up (`MaterialsRunEnd.superseded`).
    /// Notification delivery can suspend after the active operation ends, allowing another run.
    private var materialsRunEnds: [UUID: (generation: Int, end: MaterialsRunEnd)] = [:]
    /// How the last recordings follow-up ended, memory only (for the "N nuove registrazioni"
    /// notification and the menu, package D). Nil until one ends, and again with the account.
    private(set) var lastRecordingsOutcome: RecordingsSyncOutcome?
    /// Refreshes the Recordings listings of `keys` for a sync follow-up; the Bool is `force`
    /// (ignore the 300 s freshness window: manual sync only). A seam so the integration is tested
    /// with a fake, without WebKit.
    /// Nil in production: the follow-up then calls `recordings.refreshForSync(keys, force:)`.
    /// Tests set it to a fake so no WebKit or Polimi request is involved.
    var recordingsRefresh: (@MainActor (Set<RecmanCourseKey>, Bool) async -> RecordingsSyncOutcome)?
    private var scopeWriteTask: Task<Void, Never>?
    // Published because views read it through `isSyncActive` / `canSynchronize` (Annulla vs
    // Sincronizza ora). An operation often ends after a suspension (the new-materials notification,
    // a failure notice) with no other published change following it: when this was a plain `var`,
    // clearing it redrew nothing and the window stayed on "Annulla" after a sync that downloaded
    // new files, with a button that no longer did anything.
    @Published private var activeOperationID: UUID? {
        didSet {
            refreshMenuBarSnapshot()
        }
    }
    private var engineAccountEpoch: UInt64 { engineHost.engine.snapshot().account.accountEpoch }
    /// The state before the run on screen: the icon shows success only for a new result.
    private var stateBeforeSync: AppSyncState?
    private let automaticSyncEnvironment: AutomaticSyncEnvironment
    private var rootID: UUID? {
        didSet {
            if rootID != oldValue {
                resetCourseMaterials()
                clearTerminalRuns()
                conflictChoiceFeedback = nil
            }
        }
    }
    private var scheduledInterval: Int?
    private var schedulerRegistrationGeneration = 0
#if DEBUG
    private var materialsFileStoreForTesting: FileStore?
    /// Suspension seams after real work, before the epoch/cancellation publication guard.
    var beforeMaterialsPublicationForTesting: (@MainActor () async -> Void)?
    var beforeMaterialsReadPublicationForTesting: (@MainActor () async -> Void)?
    /// Injects a synthetic Trash so action tests never access the user's Trash.
    func setMaterialsFileStoreForTesting(_ store: FileStore) {
        resetCourseMaterials()
        materialsFileStoreForTesting = store
    }
    func makeMaterialsRepositoryForTesting() -> CourseMaterialsRepository? { materialsRepository() }

    func setMaterialsAccountForTesting(_ userID: Int) {
        siteInfo = WeBeepSiteInfo(userID: userID, siteURL: selectedSite.baseURL, availableFunctions: [])
    }
    private var recordingsStoreForTesting: RecordingsSessionStore?
    private var recordingsBrowserForTesting: (@MainActor () -> RecmanBrowsing)?
    private var recordingsOpenURLForTesting: (@MainActor (URL) -> Void)?
    private var recordingsCopyForTesting: (@MainActor (URL) -> Void)?
    /// Set by a test before the first use of `recordings`; the real player is never built in tests.
    var recordingsPlayerForTesting: (@MainActor () -> RecordingPlaying)?
    /// Replaces opening the window on the Recordings page (`showRecordingsCourse`), so a test can
    /// see that it was asked for, and for which course (nil: the page as it was), without a
    /// window.
    var showRecordingsPageForTesting: (@MainActor (Int64?) -> Void)?
    private var courseLoadTaskForTesting: Task<Void, Never>?
    private(set) var courseListPruneForTesting: Task<Void, Never>?
    private var testDefaults: UserDefaults?
    /// Off in every test controller, so a test can turn automatic sync on, as users have it,
    /// without registering a real background activity on the Mac running the tests.
    private var registersBackgroundActivity = true
#endif
    /// What the engine holds. A setter that assigns at once is corrected here when the engine refused
    /// or decided otherwise (`EngineHost` withholds the older value until the command has run). The
    /// account of a sign-in or sign-out is applied by whoever asked for it, after `settle()`.
    private func engineChanged(_ change: EngineViewChange) {
        switch change {
        case .language(let value): if language != value { language = value; refreshMenuBarSnapshot() }
        case .needsOnboarding(let value): if needsOnboarding != value { needsOnboarding = value }
        case .automaticSyncEnabled(let value):
            if automaticSyncEnabled != value { automaticSyncEnabled = value; configureBackgroundScheduler() }
        case .automaticSyncInterval(let value):
            if automaticSyncInterval != value { automaticSyncInterval = value; configureBackgroundScheduler() }
        case .dataSaverEnabled(let value): if dataSaverEnabled != value { dataSaverEnabled = value }
        case .notificationsEnabled(let value): if notificationsEnabled != value { notificationsEnabled = value }
        case .accountState(let value): applyAccountState(value); rootDialog?.refresh()
        case .userID, .accountFullName, .availableFunctions: applyAccountInfo()
        case .root:
            rootChanged()
            rootDialog?.refresh()
            reloadChoiceRecords()
        case .rootMessage(let value): rootMessage = value
        case .rootError(let value): applyRootError(value)
        case .rootPrompt(let value):
            rootPrompt = value
            rootDialog?.refresh()
            refreshMenuBarSnapshot()
        // Only the block: who lifts it is whoever recovered (`rootChanged`, `recoverAndReload`).
        case .recoveryBlocked(true):
            if !recoveryBlocked { recoveryBlocked = true; setSyncState(.recoveryBlocked) }
        case .recoveryBlocked(false): recoveryLifted()
        case .sync(let value): applySync(value)
        case .choices(let value): applyChoices(value)
        case .notifications: deliverNotifications()
        case .enabledCourseIDs(let value): if enabledCourseIDs != value { enabledCourseIDs = value }
        case .courseFolders: applyCourseFolders()
        case .courses(let value): applyCourses(value)
        case .courseListFreshness(let value): applyCourseListFreshness(value)
        case .isLoadingCourses(let value):
            setLoadingCourses(value)
            // As after every 4.0.x refresh, ticked courses come first again.
            if !value { applyCourses(engineHost.viewState.courses) }
        case .courseLoadError(let value): applyCourseLoadError(value)
        case .courseRenameErrors(let value):
            let errors = value.mapValues(\.text)
            if courseRenameErrors != errors { courseRenameErrors = errors }
        case .renamingCourseID(let value): if renamingCourseID != value { renamingCourseID = value }
        case .courseHues:
            courseColorCache = nil
            courseColorRevision += 1
        case .selectedSite, .hasStoredCredential, .credentialUnavailable, .isAuthenticating,
             .authenticationFeedback, .signIn: break
        }
    }

    /// The course list as the engine has it now, for a caller that just waited for it.
    private func applyCourseState() {
        let state = engineHost.viewState
        applyCourseFolders()
        applyCourses(state.courses)
        applyCourseListFreshness(state.courseListFreshness)
        setLoadingCourses(state.isLoadingCourses)
        applyCourseLoadError(state.courseLoadError)
        if enabledCourseIDs != state.enabledCourseIDs { enabledCourseIDs = state.enabledCourseIDs }
    }

    private func applyCourses(_ value: [RemoteCourseSummary]) {
        let ordered = Self.orderedForDisplay(value, enabledCourseIDs: enabledCourseIDs)
        // #94: equal @Published assignments still invalidate every course subscriber.
        if courses != ordered { courses = ordered }
    }

    /// The engine names only listed courses; the folders of the others, read at launch, stay. A
    /// saved list never renames a folder already known (#98).
    private func applyCourseFolders() {
        let state = engineHost.viewState
        let confirmed = state.courseListFreshness == .current
        var folders = courseFolders
        for (id, folder) in state.courseFolders where confirmed || folders[id] == nil { folders[id] = folder }
        guard folders != courseFolders else { return }
        courseFolders = folders
        defaultCourseFolders = Self.defaultFolders(for: courses, saved: folders)
    }

    private func applyCourseListFreshness(_ value: CourseListFreshness) {
        guard courseListFreshness != value else { return }
        courseListFreshness = value
        switch value {
        case .current:
            applyCourseFolders()
            if isPreparingCourseList { isPreparingCourseList = false }
            PerformanceTrace.shared.event("courses.confirmed", category: .ui)
        case .saved: PerformanceTrace.shared.event("courses.restored", category: .ui)
        case .unknown: break
        }
    }

    private func setLoadingCourses(_ loading: Bool) {
        guard isLoadingCourses != loading else { return }
        isLoadingCourses = loading
        // Read by scripts/perf-baseline.sh: from asking Moodle to the confirmed list on screen.
        if loading {
            if isPreparingCourseList { isPreparingCourseList = false }
            coursesLoadTrace = PerformanceTrace.shared.begin("courses.refresh", category: .ui)
        } else if let trace = coursesLoadTrace {
            coursesLoadTrace = nil
            PerformanceTrace.shared.end("courses.refresh", category: .ui, state: trace)
        }
    }

    private func applyCourseLoadError(_ value: BilingualText?) {
        if courseLoadError != value { courseLoadError = value }
        if value != nil, isPreparingCourseList { isPreparingCourseList = false }
    }

    /// An account change the engine made on its own: a refresh that found the sign-in expired or the
    /// stored token gone. A sign-in or sign-out in progress applies its own outcome.
    private func applyAccountState(_ state: AccountState) {
        guard hasBootstrapped, hasStoredCredential, !isAuthenticating, !isSigningOut else { return }
        switch state {
        case .expired:
            guard accountState == .connected else { return }
            accountState = .expired
            setSyncState(.failed(.authenticationExpired))
            configureBackgroundScheduler()
            Task { [credentialVault] in await credentialVault.invalidate() }
        case .connected:
            guard accountState == .expired else { return }
            accountState = .connected
            configureBackgroundScheduler()
        case .notConnected:
            Task { [credentialVault] in await credentialVault.invalidate() }
            loseAccountOnScreen()
        }
    }

    /// Signed out in all but name: the list of an account with no credential goes too (#98).
    private func loseAccountOnScreen() {
        resetCourseMaterials()
        siteInfo = nil
        hasStoredCredential = false
        accountState = .notConnected
        clearSavedSyncResults()
        retireAccount()
        setSyncState(.loginRequired)
        configureBackgroundScheduler()
    }

    private func applyAccountInfo() {
        let state = engineHost.viewState
        guard !isAuthenticating, !isSigningOut, hasStoredCredential, let userID = state.userID else { return }
        let info = WeBeepSiteInfo(userID: userID, siteURL: selectedSite.baseURL,
                                  availableFunctions: state.availableFunctions, fullName: state.accountFullName)
        guard siteInfo != info else { return }
        guard organizeMoveInProgress else { siteInfo = info; return }
        let epoch = courseListEpoch
        Task { [weak self] in
            await self?.waitForOrganizeMove()
            guard let self, self.courseListEpoch == epoch, self.engineHost.viewState.userID == userID else { return }
            self.siteInfo = info
        }
    }

    /// The folder, its id and whether it may be used, applied together. A new path drops everything
    /// that was the previous folder's.
    private func rootChanged() {
        let state = engineHost.viewState
        var url = state.rootURL
        if url != nil, url == missingRootAtLaunch, state.rootAuthorization != .authorized { url = nil }
        if rootAuthorization != state.rootAuthorization { rootAuthorization = state.rootAuthorization }
        guard url != rootURL || state.rootID != rootID else { return }
        let moved = url != rootURL
        rootURL = url
        rootID = state.rootID
        if moved {
            recoveryBlocked = state.recoveryBlocked
            hasPendingModuleMoves = false
            // Started for the previous folder's run: the new folder's next sync decides again.
            cancelRecordingsFollowUp()
            activityItemProblems = [:]
            dataSaverPause = nil
            courseFolders = [:]
            defaultCourseFolders = Self.defaultFolders(for: courses)
            applyCourseFolders()
            conflicts = []
            remoteChanges = []
        }
        // The engine shows the new folder's saved result when it has read it.
        publishSyncState(engineSync.phase)
        configureBackgroundScheduler()
    }

    private func applyRootError(_ value: BilingualText?) {
        let previous = rootError
        rootError = value
        guard !isSyncActive else { return }
        if let value {
            setSyncState(.failed(.local(value)))
        } else if let previous, syncState == .failed(.local(previous)) {
            publishSyncState(engineSync.phase)
        }
    }

    /// The student's answer to the folder's question (#621), passed to the engine unchanged.
    func confirmRootOwnership(_ confirmation: RootConfirmation) {
        guard !isSyncActive, !organizeMoveInProgress,
              engineHost.submit(.confirmRootOwnership(confirmation)) == .ok else {
            setSyncState(.failed(.local(Self.unusableFolderMessage)))
            return
        }
    }

    private nonisolated static let unusableFolderMessage = BilingualText(
        "Non è stato possibile usare questa cartella. Scegline un'altra.", "This folder couldn't be used. Choose another one.")

    /// Production only: a test controller installs its own, with a screen that shows nothing.
    private func makeRootPromptDialog(screen: RootPromptDialog.Screen = .system) {
        rootDialog = RootPromptDialog(
            latest: { [weak self] in self?.rootPrompt },
            mainWindow: { ConfigurationWindowController.shared.promptWindow },
            actions: .init(
                confirm: { [weak self] in self?.confirmRootOwnership($0) },
                chooseFolder: { [weak self] in self?.chooseRoot() },
                signInWithOriginalAccount: { [weak self] in self?.startLogin() },
                other: { [weak self] action in
                    if case .retry = action { self?.retryRecovery() }
                }),
            screen: screen)
    }

    /// A chosen folder the engine will not work in (D13): course choices are off, and
    /// `rootMessage` says why.
    var folderRefusesCourseChanges: Bool { rootID != nil && rootAuthorization != .authorized }

    /// The folder's question, asked from the menu or the folder page.
    func openFolderPrompt() { rootDialog?.open() }

    /// The main window came on screen: a question that waited for it is asked now.
    func mainWindowShown() { rootDialog?.windowShown() }

    // Pure and independently testable: whether onboarding should show depends only on these two
    // inputs. An existing root always wins, regardless of the persisted flag — this is what makes
    // an update to an already-set-up install never retrigger onboarding, even before this feature
    // existed to ever set the flag in the first place.
    nonisolated static func resolveNeedsOnboarding(existingRootURL: URL?, onboardingAlreadyCompleted: Bool) -> Bool {
        existingRootURL == nil && !onboardingAlreadyCompleted
    }

    /// A stored choice always wins. Without one, installs set up before the setting existed stay
    /// Italian (the only language they ever had) instead of flipping to the system language on
    /// update; a fresh install starts in English, changeable in onboarding (#346).
    nonisolated static func resolveLanguage(stored: String?, needsOnboarding: Bool) -> AppLanguage {
        if let stored, let language = AppLanguage(rawValue: stored) { return language }
        return needsOnboarding ? OnboardingModel.initialLanguage(stored: stored) : .italian
    }

    override init() {
        credentialVault = CredentialVault(read: FileTokenStore.load, write: FileTokenStore.save)
        fileOpener = WorkspaceFileOpener()
        // A preview shares the installed app's identity: its engine works on throwaway folders and
        // never on the installed app's files or token.
        let previewing = Self.isUIPreview || Self.isUIPreviewOnboarding
        let applicationSupport = previewing
            ? FileManager.default.temporaryDirectory.appendingPathComponent("Beepbar-preview-\(UUID().uuidString)", isDirectory: true)
            // Refused only in a test process, which never builds this controller.
            : try! InstalledData.applicationSupport()
        let database = LazySyncDatabase(url: Self.installedDatabaseDirectory(applicationSupport: applicationSupport).appendingPathComponent("sync.sqlite"))
        let gate = RootOperationGate()
        var dependencies = EngineHost.Dependencies(defaults: Self.defaults, applicationSupport: applicationSupport)
        dependencies.gate = gate
        dependencies.database = database
        // Resolved once here (a path lookup, no file is touched): the store calls it off the main
        // actor, where the preview flags can't be read.
        let courseListFolder = Self.courseListDirectory()
        let courseListStore = CourseListSnapshotStore {
            guard let courseListFolder else { throw CocoaError(.fileNoSuchFile) }
            return courseListFolder
        }
        dependencies.courseListCache = courseListStore
        self.courseListStore = courseListStore
        let linked = LinkedRecordingsRelay()
        dependencies.linkedContent = { await linked.deliver($0, accountEpoch: $1) }
        if previewing {
            dependencies.credentials = FileCredentialStore(
                directory: Self.installedDatabaseDirectory(applicationSupport: FileManager.default.temporaryDirectory.appendingPathComponent("Beepbar-credential-preview", isDirectory: true)))
        }
        // Before anything can change the site, the folder or the token.
        let engineHost = EngineHost(dependencies)
        self.engineHost = engineHost
        operationGate = gate
        engineSync = engineHost.engine.snapshot().sync
        let settings = engineHost.viewState
        selectedSite = settings.selectedSite
        hasStoredCredential = false
        // A preview build shares the installed app's bundle identifier, and macOS keeps the
        // notification permission per bundle: a preview must never prompt or post for real.
        notificationCoordinator = SyncNotificationCoordinator(defaults: Self.defaults, center: previewing ? InertNotificationCenter(authorization: .allowed) : SystemNotificationCenter())
        notificationsEnabled = settings.notificationsEnabled
        rootURL = Self.storedRootURL()
        needsOnboarding = settings.needsOnboarding
        language = settings.language
        AppLanguage.current = settings.language
        status = tr("Avvio BeepBar…", "Starting BeepBar…")
        enabledCourseIDs = settings.enabledCourseIDs
        automaticSyncEnabled = settings.automaticSyncEnabled
        automaticSyncInterval = settings.automaticSyncInterval
        dataSaverEnabled = settings.dataSaverEnabled
        automaticSyncEnvironment = .system
        rootID = Self.storedRootID()
        rootAuthorization = settings.rootAuthorization
        rootMessage = settings.rootMessage
        rootError = settings.rootError
        rootPrompt = settings.rootPrompt
        apiClient = WeBeepAPIClient(policy: settings.selectedSite.serverPolicy)
        downloader = RemoteDownloader(policy: apiClient.policy)
        self.database = nil
        super.init()
        linked.controller = self
        missingRootAtLaunch = rootURL == nil ? settings.rootURL : nil
        engineHost.onChange = { [weak self] in self?.engineChanged($0) }
        if !previewing { makeRootPromptDialog() }
        loadMenuPanelPreferences()
        refreshMenuBarSnapshot()
        BeepbarLog.lifecycle.notice("Controller initialized automaticSync=\(self.automaticSyncEnabled, privacy: .public) intervalSeconds=\(self.automaticSyncInterval, privacy: .public) dataSaver=\(self.dataSaverEnabled, privacy: .public)")
#if DEBUG
        if Self.isUIPreviewOnboarding {
            // Fall through to the real bootstrap flow below (with the isolated preview
            // database/defaults) instead of returning early, so "Scegli cartella…" in the
            // onboarding UI exercises the actual chooseRoot() codepath, not a mock.
            needsOnboarding = true
            rootURL = nil
            hasStoredCredential = false
            accountState = .notConnected
        }
        if Self.isUIPreview {
            needsOnboarding = false
            // The new shell's harness (issue #337): the prototype's five courses plus two not synced.
            if ProcessInfo.processInfo.arguments.contains("--shell-preview") {
                rootURL = FileManager.default.temporaryDirectory
                loadShellPreviewSample()
                return
            }
            // Real Polimi course names ("058167 - NAME [2026-27]", one per line) can be passed in
            // BEEPBAR_PREVIEW_COURSES to try Recordings against the real archive: the mock names
            // carry no code or year, so they have no recordings.
            let previewNames = ProcessInfo.processInfo.arguments.contains("--watchlist-preview") ? WatchlistPreviewBrowser.courseNames.joined(separator: "\n") : (ProcessInfo.processInfo.environment["BEEPBAR_PREVIEW_COURSES"] ?? "")
            let recordingsCourses = previewNames
                .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.enumerated()
                .map { RemoteCourseSummary(id: Int64(1_000 + $0.offset), shortName: $0.element, displayName: $0.element, isVisible: true, startDate: nil, endDate: nil) }
            let mockCourses = recordingsCourses + (1...100).map { index in
                RemoteCourseSummary(id: Int64(index), shortName: String(format: "%06d", 58000 + index), displayName: "CORSO DI PROVA \(index) — MATERIALI E ATTIVITÀ", isVisible: true, startDate: nil, endDate: nil)
            }
            // With real courses, only they are synced, as in the user's own app: Recordings lists
            // synced courses only, and the mock ones would bury them.
            enabledCourseIDs = Set((recordingsCourses.isEmpty ? Array(mockCourses.prefix(64)) : recordingsCourses).map(\.id))
            courses = Self.orderedForDisplay(mockCourses, enabledCourseIDs: enabledCourseIDs)
            // Real courses keep the folder name the app would give them, so they're recognizable
            // on the Recordings page, which lists courses by folder.
            courseFolders = Dictionary(uniqueKeysWithValues: mockCourses.dropFirst(recordingsCourses.count).map { ($0.id, "Corso di prova \($0.id)") })
            hasStoredCredential = true
            accountState = .connected
            rootURL = FileManager.default.temporaryDirectory
            func mockItems(added: Int, updated: Int) -> [SyncedItem] {
                (0..<added).map { SyncedItem(id: "a\($0)", name: "Slide \($0 + 1).pdf", kind: .added) }
                    + (0..<updated).map { SyncedItem(id: "u\($0)", name: "Esercizi \($0 + 1).pdf", kind: .updated) }
            }
            let mockPerCourse = [
                CourseSyncCount(courseID: 1, courseFolder: "Corso di prova 1", added: 5, updated: 1, items: mockItems(added: 5, updated: 1)),
                CourseSyncCount(courseID: 7, courseFolder: "Corso di prova 7", added: 4, updated: 0, items: mockItems(added: 4, updated: 0)),
                CourseSyncCount(courseID: 23, courseFolder: "Corso di prova 23", added: 2, updated: 2, items: mockItems(added: 2, updated: 2)),
                CourseSyncCount(courseID: 41, courseFolder: "Corso di prova 41", added: 1, updated: 1, items: mockItems(added: 1, updated: 1)),
            ]
            setSyncState(.synced(SyncCompletionSummary(completedAt: Date(), added: 12, updated: 4, unchanged: 83, preservedLocal: 1, conflicts: 0, failures: 0, perCourse: mockPerCourse)))
            return
        }
#endif
        _ = recordings
        accountState = hasStoredCredential ? .connected : .notConnected
        setSyncState(.starting)
        let rootURL = self.rootURL
        let credential: LaunchCredential = settings.hasStoredCredential ? .present
            : (settings.credentialUnavailable ? .unavailable(.write) : .absent)
        bootstrapTask = Task { [weak self] in
            let trace = PerformanceTrace.shared.begin("bootstrap.total", category: .bootstrap)
            defer { PerformanceTrace.shared.end("bootstrap.total", category: .bootstrap, state: trace) }
            defer { self?.hasBootstrapped = true }
            do {
                // Opened off the main actor, on the handle the engine shares.
                let opened = try await database.database()
                guard let self else { return }
                self.database = opened
                await self.applyLaunch(credential)
                BeepbarLog.lifecycle.notice("Bootstrap completed")
            } catch {
                BeepbarLog.lifecycle.error("Bootstrap failed errorType=\(String(reflecting: type(of: error)), privacy: .public)")
                self?.setSyncState(.failed(.local(BilingualText("Impossibile preparare lo stato locale. Riapri BeepBar.", "Couldn't prepare the local state. Reopen BeepBar."))))
            }
        }
    }

#if DEBUG
    /// `defaults` lets a test reopen the same settings in a second controller, as a relaunch would;
    /// without it every controller gets its own throwaway suite. `automaticSyncEnvironment`
    /// defaults to mains power and an ordinary network, so no test depends on the Mac running it.
    ///
    /// The Recordings session goes to `recordingsStore`, or to a throwaway folder: never to the
    /// real one, which a sign-out in any test would otherwise delete. The saved course list goes
    /// to `courseListStore`, or nowhere; a test that relaunches gives each controller a store of
    /// its own over the same folder, as two launches would have. `site` is Polimi unless a test
    /// needs another university from the first moment (Recordings exist only for Polimi).
    /// `language` sets the controller's own `language` only (see the init body). Browser and
    /// copy actions default to inert closures so test controllers cannot touch system apps (#284).
    init(testRootURL: URL, database: SyncDatabase? = nil, rootID: UUID? = nil, notificationCenter: NotificationCenterClient = InertNotificationCenter(), fileOpener: ActivityFileOpening = InertFileOpener(), apiClient: WeBeepAPIClient? = nil, downloader: RemoteDownloader? = nil, credentialVault: CredentialVault? = nil, deleteCredential: (() throws -> Void)? = nil, defaults: UserDefaults? = nil, automaticSyncEnvironment: AutomaticSyncEnvironment = .fixed(), network: (any NetworkStatus)? = nil, clock: any EngineClock = SystemEngineClock(), recordingsStore: RecordingsSessionStore? = nil, recordingsBrowser: (@MainActor () -> RecmanBrowsing)? = nil, recordingsOpenURL: @escaping @MainActor (URL) -> Void = { _ in }, recordingsCopy: @escaping @MainActor (URL) -> Void = { _ in }, courseListStore: CourseListSnapshotStore? = nil, site: MoodleSite = .site(id: nil), language: AppLanguage = .italian, credentials: (any CredentialStore)? = nil) {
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
        recordingsStoreForTesting = recordingsStore ?? RecordingsSessionStore { throwawayRecordingsFolder }
        // Without a store of its own a test controller saves nothing anywhere: no folder is left
        // behind, and nothing reaches the installed app's file.
        self.courseListStore = courseListStore ?? CourseListSnapshotStore { throw CocoaError(.fileNoSuchFile) }
        recordingsBrowserForTesting = recordingsBrowser
        recordingsOpenURLForTesting = recordingsOpenURL
        recordingsCopyForTesting = recordingsCopy
        self.credentialVault = vault
        self.fileOpener = fileOpener
        selectedSite = site
        hasStoredCredential = true
        let isolatedDefaults = defaults ?? Self.throwawayDefaults()
        testDefaults = isolatedDefaults
        if site.id != MoodleSite.site(id: nil).id, isolatedDefaults.object(forKey: Self.selectedSiteKey) == nil {
            isolatedDefaults.set(site.id, forKey: Self.selectedSiteKey)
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
        let gate = RootOperationGate()
        let linked = LinkedRecordingsRelay()
        var dependencies = EngineHost.Dependencies(
            defaults: isolatedDefaults,
            applicationSupport: FileManager.default.temporaryDirectory.appendingPathComponent("BeepbarTestEngine-\(UUID().uuidString)", isDirectory: true))
        dependencies.gate = gate
        dependencies.database = database.map(LazySyncDatabase.init)
        dependencies.credentials = store
        dependencies.network = MacNetworkStatus(source: NetworkPathSource(monitor: { _ in {} }, current: { nil }))
        dependencies.power = MacPowerStatus(lowPowerMode: { false })
        dependencies.log = MacEngineLog { _, _ in }
        dependencies.apiClient = { apiClient ?? WeBeepAPIClient(policy: $0.serverPolicy) }
        dependencies.downloader = { downloader ?? RemoteDownloader(policy: $0.policy) }
        dependencies.courseListCache = self.courseListStore
        dependencies.clock = clock
        dependencies.linkedContent = { await linked.deliver($0, accountEpoch: $1) }
        if let network { dependencies.network = network }
        let engineHost = EngineHost(dependencies)
        self.engineHost = engineHost
        engineSync = engineHost.engine.snapshot().sync
        operationGate = gate
        notificationCoordinator = SyncNotificationCoordinator(defaults: isolatedDefaults, center: notificationCenter)
        notificationsEnabled = Self.storedNotificationsEnabled(in: isolatedDefaults)
        rootURL = testRootURL
        needsOnboarding = false
        // Only this controller's `language`, never `AppLanguage.current` (process-global, shared
        // by tests running in parallel); the menu bar's recordings section reads this one.
        self.language = language
        enabledCourseIDs = [1]
        automaticSyncEnabled = false
        automaticSyncInterval = 28_800
        registersBackgroundActivity = false
        dataSaverEnabled = Self.storedDataSaverEnabled(in: isolatedDefaults)
        self.automaticSyncEnvironment = automaticSyncEnvironment
        self.apiClient = apiClient ?? WeBeepAPIClient(policy: site.serverPolicy)
        self.downloader = downloader ?? RemoteDownloader(policy: self.apiClient.policy)
        self.database = database
        self.rootID = rootID
        hasBootstrapped = true
        super.init()
        linked.controller = self
        rootAuthorization = engineHost.viewState.rootAuthorization
        rootPrompt = engineHost.viewState.rootPrompt
        engineHost.onChange = { [weak self] in self?.engineChanged($0) }
        accountState = .connected
        loadMenuPanelPreferences()
        refreshMenuBarSnapshot()
    }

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
#if DEBUG
        setPreviewAccountName("Fabio Zorloni")
#endif
        setSyncState(.synced(ShellPreview.lastSync))
        remoteChanges = ShellPreview.pendingChanges
    }

    /// The Recordings switch and Polimi session as the controller's publishers would send them.
    func setMenuPanelRecordingsForTesting(enabled: Bool, needsSignIn: Bool = false, expiration: Date? = nil) {
        panelPolimiExpiration = expiration
        panelRecordingsEnabled = enabled
        panelRecordingsNeedsSignIn = needsSignIn
    }

    /// The panel's layout and progress style without touching the saved preference.
    func setMenuPanelStyleForTesting(layout: MenuPanelLayout, progress: MenuPanelProgressStyle) {
        menuPanelLayout = layout
        menuPanelProgressStyle = progress
        refreshMenuBarSnapshot()
    }

    func setSyncStateForTesting(_ state: AppSyncState) {
        setSyncState(state)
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
    func installRootPromptDialogForTesting(_ screen: RootPromptDialog.Screen) { makeRootPromptDialog(screen: screen) }

    func waitForRootChangeForTesting() async { await rootChangeTask?.value }

    func setFollowUpActivityHoldForTesting(_ hold: Duration) { followUpActivityHold = hold }

    func setBackgroundSchedulerForTesting(_ register: @escaping (TimeInterval, @escaping @Sendable (@escaping NSBackgroundActivityScheduler.CompletionHandler) -> Void) -> BackgroundActivityRegistration) {
        scheduleBackgroundActivity = register
        registersBackgroundActivity = true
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

    @discardableResult func runAutomaticSyncForTesting() async -> AutomaticSyncOutcome { await runAutomaticSync() }

    /// Waits for the sync `synchronizeNow()` started, which it does not return.
    func waitForSyncForTesting() async {
        if let activeOperationID { await engineHost.finishRun(activeOperationID) }
    }

    /// The running recordings follow-up, nil when none runs.
    var recordingsFollowUpForTesting: Task<Void, Never>? { recordingsFollowUp }
    var recordingsExpiryAnnouncementForTesting: Task<Void, Never>? { recordingsExpiryAnnouncement }

    var isMenuQuitInProgressForTesting: Bool { menuQuitInProgress }


    /// Waits for the course refresh `loadCourses()` started, which it does not return.
    func waitForCourseLoadForTesting() async { await courseLoadTaskForTesting?.value }
    func setOperationForTesting(_ operationID: UUID?) { activeOperationID = operationID }
    func showProgressForTesting(_ progress: SyncProgress) { showProgress(progress) }
    func waitForRecoveryForTesting() async { await recoveryTask?.value }

    func setRootIDForTesting(_ id: UUID) { rootID = id }

    /// Observes the actual preview/apply descriptor factory without opening the installed root.
    func setOrganizeStoreFactoryForTesting(_ factory: @escaping @Sendable (URL) throws -> FileStore) {
        organizeStoreFactory = factory
    }

    /// Takes the folder lease as `operation`, as a running sync holds it.
    func acquireOperationGateForTesting(_ operation: RootOperation) async throws -> Lease {
        try await operationGate.acquire(operation)
    }

    /// Runs inside `openActivityItem` after it captured the folder and before it looks the file
    /// up: lets a test change the folder mid-lookup.
    var beforeActivityLookupForTesting: (@MainActor () async -> Void)?

    /// The engine signs out in its own time: a test that then changes the university or signs in awaits
    /// `settleEngineForTesting()` first.
    func setDisconnectedForTesting() {
        // The engine too, which a test controller starts signed in.
        let account = engineHost.engine.snapshot().account
        if account.state != .notConnected { engineHost.submit(.credentialStorageFailed(.absent, epoch: account.accountEpoch)) }
        hasStoredCredential = false
        accountState = .notConnected
        setSyncState(.loginRequired)
    }

    func reloadPendingChoicesForTesting() async { await reloadChoiceRecords()?.value }
    func lastSuccessfulTimestampForTesting() -> Double {
        guard let rootID else { return 0 }
        return operationDefaults.double(forKey: Self.lastSuccessfulReconciliationKey + rootID.uuidString)
    }

#endif

    /// What the launch does with the stored credential. The folder's recovery, its saved result and
    /// the pending choices are the engine's.
    private func applyLaunch(_ credential: LaunchCredential) async {
        let account = engineAccountEpoch
        await waitForOrganizeMove()
        // A launch without a credential deletes the saved course list whether or not a pending
        // operation blocks recovery, as documented (#98). An expired list is pruned at every launch
        // with a credential: no sync may run to enforce the age limit.
        if Self.credentialIsGone(credential) {
            resetCourseMaterials()
            clearSavedSyncResults(); retireAccount()
        } else { pruneExpiredCourseList() }
        switch credential {
        case .present:
            hasStoredCredential = true
            // Written by the engine.
            accountState = operationDefaults.bool(forKey: Self.credentialExpiredKey) ? .expired : .connected
            publishSyncState(engineHost.engine.snapshot().sync.phase)
            configureBackgroundScheduler()
        case .absent:
            siteInfo = nil
            hasStoredCredential = false
            accountState = .notConnected
            publishSyncState(engineHost.engine.snapshot().sync.phase)
            configureBackgroundScheduler()
        case .unavailable(let error):
            await handleCredentialStorageError(error, account: account)
        }
    }

    /// Whether the launch found no usable credential: absent, or unreadable as absent or corrupt
    /// (what `handleCredentialStorageError` treats as signed out). A write error is not one.
    private nonisolated static func credentialIsGone(_ status: LaunchCredential) -> Bool {
        switch status {
        case .present, .unavailable(.write): false
        case .absent, .unavailable(.absent), .unavailable(.corrupt): true
        }
    }

    /// Re-runs the recovery of the current folder without picking it again.
    func retryRecovery() {
        recover(.retryRecovery, when: recoveryBlocked)
    }

    /// Gives up on every module move recovery cannot finish (issue #49). Files are never touched.
    func abandonPendingModuleMoves() {
        recover(.abandonPendingMoves, when: recoveryBlocked && hasPendingModuleMoves)
    }

    private func recover(_ command: EngineCommand, when possible: Bool) {
        guard possible, !isSyncActive, !isLoadingCourses, renamingCourseID == nil, recoveryTask == nil else { return }
        recoveryTask = Task { [weak self] in
            guard let self else { return }
            defer { self.recoveryTask = nil }
            guard await self.authorizeForRecovery() else { return }
            guard self.engineHost.submit(command) == .ok else { return }
            await self.engineHost.settle()
            await self.engineHost.finishChoiceWork()
        }
    }

    /// The engine lifted the block: the folder names are the recovered ones (#183).
    private func recoveryLifted() {
        guard recoveryBlocked else { return }
        courseFolders.merge(engineHost.viewState.courseFolders) { _, recovered in recovered }
        defaultCourseFolders = Self.defaultFolders(for: courses, saved: courseFolders)
        courseRenameErrors = [:]
        activityItemProblems = [:]
        recoveryBlocked = false
        configureBackgroundScheduler()
    }

    /// Recovery the student starts writes in the folder, so it waits for the engine's answer on whose
    /// folder it is. A folder the engine could not recover itself is let through: this is the retry.
    private func authorizeForRecovery() async -> Bool {
        if rootAuthorization != .authorized, rootAuthorization != .unavailable(.recoveryFailed) {
            _ = await engineHost.refreshCourses()
            applyCourseState()
        }
        return rootAuthorization == .authorized || rootAuthorization == .unavailable(.recoveryFailed)
    }

    /// The Recordings feature; startup creates it to enforce saved-session expiry.
    var recordings: RecordingsController {
        if let recordingsStorage { return recordingsStorage }
        let controller = makeRecordings()
        recordingsStorage = controller
        return controller
    }

    /// The Recordings controller only if something already created it, for paths that must not
    /// create it just to tell it nothing is happening (the window closing).
    var recordingsIfCreated: RecordingsController? { recordingsStorage }

    var recordingsForPrivacy: RecordingsController? {
        if let recordingsStorage { return recordingsStorage }
        return (operationDefaults.bool(forKey: RecordingsController.sessionDeletionPendingKey) || operationDefaults.bool(forKey: RecordingsController.studyDeletionPendingKey)) ? recordings : nil
    }

    /// The WeBeep account the saved Polimi session is bound to; nil until the account is
    /// validated in this launch (`siteInfo`).
    var recordingsOwnerUserID: Int? {
#if DEBUG
        // A preview validates no account: a fixed id lets the switch and the session work.
        if Self.isUIPreview { return 1 }
#endif
        return siteInfo?.userID
    }

    private func makeRecordings() -> RecordingsController {
        var store = RecordingsSessionStore.standard
        var makeBrowser: @MainActor () -> RecmanBrowsing = { RecmanWebSession() }
        var openURL: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
        var copy: @MainActor (URL) -> Void = { url in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
        // The player fetches the course picture for Now Playing through `courseImage`, which
        // holds the token; the player never sees it.
        var makePlayer: @MainActor () -> RecordingPlaying = { [weak self] in
            RecordingPlayerController(artworkLoader: { [weak self] url in
                guard let self else { throw CancellationError() }
                return try await self.courseImage(url)
            })
        }
#if DEBUG
        if let recordingsPlayerForTesting { makePlayer = recordingsPlayerForTesting }
        if let recordingsStoreForTesting { store = recordingsStoreForTesting }
        if let recordingsBrowserForTesting { makeBrowser = recordingsBrowserForTesting }
        if let recordingsOpenURLForTesting { openURL = recordingsOpenURLForTesting }
        if let recordingsCopyForTesting { copy = recordingsCopyForTesting }
#endif
#if DEBUG
        if Self.isUIPreview && ProcessInfo.processInfo.arguments.contains("--watchlist-preview") {
            makeBrowser = { WatchlistPreviewBrowser() }
            store = RecordingsSessionStore { FileManager.default.temporaryDirectory.appendingPathComponent("Beepbar-watchlist-preview-session", isDirectory: true) }
        }
#endif
        let controller = RecordingsController(
            makeBrowser: makeBrowser,
            store: store,
            defaults: operationDefaults,
            ownerUserID: { [weak self] in self?.recordingsOwnerUserID },
            isAvailable: { [weak self] in self?.selectedSite.university == .polimi },
            openURL: openURL,
            copy: copy,
            makePlayer: makePlayer,
            courses: { [weak self] in self?.courses ?? [] },
            fetchProfileEmail: { [weak self] in await self?.profileEmail() },
            // Scopes the on-disk listing cache (`RecordingsListingCache`) to the site as well as the account.
            siteID: { [weak self] in self?.selectedSite.id },
            warmEnvironment: .system
        )
        // Pushed from the main actor (never read from the menu's AppKit callback). Each push is
        // the controller's whole picture, `[:]` included: that one is a reset.
        controller.onWatchSummaryChange = { [weak self] summaries in self?.watchSummaries = summaries }
        // The panel's Recordings switch and Polimi session (wave 4, issue #347). `@Published`
        // emits before the property changes, so the emitted value is stored, never re-read.
        // Combine delivers on the setter's thread: the controller is `@MainActor`.
        recordingsPanelSubscriptions = [
            controller.$storedManualLessons.dropFirst().sink { [weak self] value in
                self?.updatePanelManualLessons(value)
            },
            controller.$isEnabled.sink { [weak self] value in self?.panelRecordingsEnabled = value },
            controller.$sessionExpiration.sink { [weak self] value in self?.panelPolimiExpiration = value },
            controller.$access.sink { [weak self] value in
                self?.panelRecordingsNeedsSignIn = if case .needsSignIn = value { true } else { false }
            },
        ]
        // A menu Play that failed with no Recordings page on screen (session lapsed, lecture
        // can't be opened): show that course's page, where the message or "Accedi con Polimi"
        // explains it. Called on the main actor, never for a window Play.
        controller.onMenuPlayNeedsPage = { [weak self] key in self?.showRecordingsCourse(for: key) }
#if DEBUG
        if Self.isUIPreview && ProcessInfo.processInfo.arguments.contains("--watchlist-preview") {
            if let key = RecmanCourseKey(courseCode: WatchlistPreviewBrowser.showcaseCourseCode, academicYear: 2026) {
                RecordingsController.previewUnseenIDs = WatchlistPreviewBrowser.unseen(for: key)
                RecordingsController.previewProgress = WatchlistPreviewBrowser.progress(for: key)
            }
            if controllerDefaultsHaveNoWatchlist {
                for course in courses {
                    guard let key = RecmanCourseKey(course: course) else { continue }
                    let lessons = WatchlistPreviewBrowser.lessons(for: key)
                    let picked = key.courseCode == WatchlistPreviewBrowser.showcaseCourseCode ? WatchlistPreviewBrowser.showcaseBookmarkedIndices : (course.id == 1_000 || course.id == 1_001 ? [0] : [])
                    for index in picked where lessons.indices.contains(index) {
                        controller.toggleWatchlist(lessons[index], courseName: RecordingsPresentation.courseName(course))
                    }
                }
                controller.selectDestination(.watchlist)
            }
            _ = controller.confirmEmail(WatchlistPreviewBrowser.studentEmail)
            controller.signIn()
            WatchlistE2EScript.start(controller, courses: courses, visible: enabledCourseIDs.intersection(courses.map(\.id)))
        }
#endif
        return controller
    }

    /// The address on the WeBeep profile, used for the Webex sign-in without a confirmation step
    /// (#148, product decision 2026-10-11; `RecordingsController.learnEmail`, from the Settings
    /// row or the first Play). Asked only when the site lists the function for this token. Every
    /// failure (no function, no token, offline, an odd answer) is nil: the student then types the address, and
    /// nothing reaches the sync status or the log. The address is personal data and is never
    /// logged here.
    /// The bytes of a WeBeep course picture (`RemoteCourseSummary.imageURL`) for the artwork of
    /// the lecture playing in Now Playing (issue #148 follow-up). Runs on the main actor only to
    /// read the client, the account and the token; the request itself is `fetchCourseImage`'s
    /// (bounded, no redirects, image only, token never logged). A picture that arrives after the
    /// account or the site changed is refused: it belongs to the previous identity.
    func courseImage(_ url: URL) async throws -> Data {
        let client = apiClient
        let userID = siteInfo?.userID
        try Task.checkCancellation()
        let token = try await credentialVault.load(.nonInteractive)
        try Task.checkCancellation()
        guard apiClient === client, siteInfo?.userID == userID else { throw CancellationError() }
        let data = try await client.fetchCourseImage(url, token: token)
        // The account clause is what `aCoursePictureArrivingAfterAnAccountChangeIsDropped` pins.
        // `apiClient === client` is a defensive duplicate for a site change: `selectSite` swaps
        // the client but also clears `siteInfo`, so `userID` already differs; it is kept for the
        // case where a future site switch keeps `siteInfo` (same user id on two sites).
        guard apiClient === client, siteInfo?.userID == userID else { throw CancellationError() }
        return data
    }

    private func profileEmail() async -> String? {
        guard let info = siteInfo, info.availableFunctions.contains(WeBeepAPIClient.ownEmailFunction) else { return nil }
        do {
            let token = try await credentialVault.load(.nonInteractive)
            let address = try await apiClient.fetchOwnEmail(userID: info.userID, token: token)
            // Another account may have signed in while WeBeep answered: its address is not ours to offer.
            return siteInfo?.userID == info.userID ? address : nil
        } catch {
            return nil
        }
    }

#if DEBUG
    /// The profile lookup Recordings uses, called directly so tests can check its own guards
    /// (the listed function, the account after the answer) apart from Recordings' epochs.
    func profileEmailForTesting() async -> String? { await profileEmail() }
    /// The course-picture fetch the player is given, called directly to test its identity guard.
    func courseImageForTesting(_ url: URL) async throws -> Data { try await courseImage(url) }

    private var controllerDefaultsHaveNoWatchlist: Bool {
        operationDefaults.data(forKey: RecordingsController.studyKey(owner: 1)) == nil
    }
#endif

    /// Forgets the stored token so another account, or another university, can be connected.
    /// The sync folder, its files and the course selection stay as they are; the Recordings
    /// feature is turned off and its Polimi session deleted, and so is the saved course list.
    func signOut() async {
        guard hasStoredCredential, !isSyncActive, !organizeMoveInProgress, !isAuthenticating, !isVerifying, !isLoadingCourses, !isSigningOut else { return }
        // Until the engine answers, nothing that uses the token may start.
        isSigningOut = true
        defer { isSigningOut = false }
        guard engineHost.submit(.signOut) == .ok else { return }
        await engineHost.settle()
        guard engineHost.viewState.accountState == .notConnected else {
            setSyncState(.failed(.local(BilingualText("Impossibile eliminare il token salvato. Riprova a disconnetterti.", "Couldn't remove the stored token. Try disconnecting again."))))
            return
        }
        resetCourseMaterials()
        queueStatementCacheClear()
        await credentialVault.invalidate()
        notificationCoordinator.clearFailure()
        siteInfo = nil
        clearSavedSyncResults()
        retireAccount()
        courseLoadError = nil
        hasStoredCredential = false
        accountState = .notConnected
        setSyncState(recoveryBlocked ? .recoveryBlocked : .loginRequired)
        configureBackgroundScheduler()
        // Whether or not it was on in this launch: a session saved in an earlier one goes too.
        recordings.turnOff()
    }

    /// Italian text for an error raised while organizing module folders. Errors that already carry
    /// a description keep it; the rest would otherwise surface as a generic English system string.
    nonisolated static func moduleFolderErrorMessage(_ error: Error) -> String {
        switch error {
        case let error as ModulePathMigrationError: return error.errorDescription ?? tr("Operazione non riuscita. Riprova.", "Operation failed. Try again.")
        case is RootOperationGateError: return tr("Un'altra operazione è in corso sulla cartella. Riprova tra poco.", "Another operation is running on the folder. Try again shortly.")
        case let error as WeBeepAPIError:
            switch SyncServiceFailure(error) {
            case .authenticationExpired: return AppFailure.authenticationExpired.detail
            case .connectivity: return tr("Connessione assente. Riprova quando sei online.", "No connection. Try again when you're online.")
            case .serviceUnavailable: return AppFailure.serviceUnavailable.detail
            case .incompatibleResponse: return AppFailure.incompatibleResponse.detail
            }
        case is CredentialStorageError: return AppFailure.credentialUnavailable.detail
        // Preview and apply settle interrupted Moodle moves first; an unreadable one blocks
        // "Organizza cartelle" until fixed, so the sheet names the path as a sync does (#184).
        case let error as RemoteMoveRecoveryError: return unreadableMoveMessage(error.path).text
        // An unfinished course-folder rename blocks "Organizza cartelle" until a relaunch (#183).
        case is PendingCourseFolderRenameError: return pendingFolderRenameMessage.text
        case is FileStoreError: return tr("Impossibile accedere ai file del corso. Controlla la cartella e riprova.", "Couldn't access the course files. Check the folder and try again.")
        default: return tr("Operazione non riuscita. Riprova.", "Operation failed. Try again.")
        }
    }

    var menuBarTitle: String {
        visibleDataSaverPause?.title ?? syncState.title
    }

    /// The "Risparmio dati" pause when it is what the window and the menu should show.
    var visibleDataSaverPause: DataSaverPause? {
        Self.visibleDataSaverPause(dataSaverPause, syncState: syncState, syncActive: isSyncActive)
    }

    /// The pause only stands in for states that describe an earlier run and that the next
    /// automatic run would replace anyway: the last result, "Pronto", and an earlier
    /// "Connessione assente" (the Mac has a network again, a limited one, so the pause is the
    /// current news). Anything that asks the user to act (conflicts, sign in,
    /// choose a folder, blocked recovery), an incomplete sync, every other failure and a running
    /// sync stay in front: hiding them behind "In pausa" would hide the real problem.
    nonisolated static func visibleDataSaverPause(_ pause: DataSaverPause?, syncState: AppSyncState, syncActive: Bool) -> DataSaverPause? {
        guard let pause, !syncActive else { return nil }
        switch syncState {
        case .readyUnchecked, .synced, .failed(.connectivity): return pause
        default: return nil
        }
    }

    var menuBarActionTitle: String {
        switch menuBarAction {
        case .cancelSync: tr("Annulla sincronizzazione", "Cancel sync")
        case .openConflicts: tr("Apri conflitti", "Open conflicts")
        case .signIn: accountState == .expired ? tr("Accedi di nuovo", "Sign in again") : tr("Accedi", "Sign in")
        case .retryCredentialStorage: tr("Riprova", "Retry")
        case .retryRecovery: tr("Riprova recupero", "Retry recovery")
        case .openSettings: tr("Apri Impostazioni", "Open Settings")
        case .synchronize: tr("Sincronizza ora", "Sync now")
        }
    }

    private func refreshMenuBarSnapshot() {
        // `language` mirrors `AppLanguage.current` (both set in `init` and `setLanguage`); reading
        // the property lets a test check an English menu without switching the process-global
        // language.
        let recordings = Self.recordingMenuSection(recordingMenuLines, language: language)
        menuBarSnapshot = MenuBarSnapshot(
            title: menuBarTitle,
            detail: menuBarDetail,
            actionTitle: menuBarActionTitle,
            openTitle: tr("Apri BeepBar", "Open BeepBar"),
            quitTitle: tr("Esci da BeepBar", "Quit BeepBar"),
            recordingsTitle: recordings.title,
            recordingLines: recordings.lines
        )
        // The panel and the icon (wave 4, issue #347). The cards are built only while the panel
        // is open (and at its opening, `refreshMenuPanel`): a closed panel costs one state
        // resolution per refresh, nothing proportional to the courses (quiet at rest).
        let inputs = menuPanelInputs(includeCourses: isMenuPanelShown)
        menuBarSnapshot.iconState = MenuBarIconState.from(syncState, pause: visibleDataSaverPause,
            progress: progressStore.progress,
            pendingChoices: PendingChoicesSection.count(conflicts: conflicts.count, remoteChanges: remoteChanges.count) > 0,
            recordingsSignInExpired: (panelRecordingsEnabled ?? recordingsStorage?.isEnabled ?? RecordingsController.isSwitchedOn(in: operationDefaults)) && panelRecordingsNeedsSignIn)
        // A restored earlier success (cancel, deferred run, folder replacement) must not pop.
        // stateBeforeSync is captured before publishing the running state; activeOperationID's
        // existing didSet refreshes again when the operation ends.
        if case .synced = syncState, activeOperationID != nil, syncState != stateBeforeSync {
            menuBarSnapshot.iconSyncSucceeded = true
        }
        else { menuBarSnapshot.iconSyncSucceeded = false }
        if isMenuPanelShown || lastMenuPanel == nil {
            let panel = makeMenuPanelSnapshot(inputs)
            lastMenuPanel = panel
            if isMenuPanelShown, panel != lastPushedMenuPanel {
                lastPushedMenuPanel = panel
                onMenuPanelChange?(panel)
            }
        }
        menuBarSnapshot.panel = lastMenuPanel ?? .empty
        let icon = menuBarSnapshot.iconState
        let label = icon.accessibilityText
        if lastMenuBarIcon != icon || lastMenuBarIconLabel != label {
            lastMenuBarIcon = icon
            lastMenuBarIconLabel = label
            onMenuBarIconChange?(icon)
        }
    }

    // MARK: Menu bar panel (wave 4, issue #347)

    /// The last panel built (`menuBarSnapshot.panel` keeps it across refreshes made while the
    /// panel is closed) and the last one pushed to the open panel, so an identical publication is
    /// never pushed twice (AGENTS.md principle 4).
    private var panelCoursesRevision = 0
    private struct PanelCoursesInputs: Equatable {
        let revision: Int
        let summary: SyncSummaryIdentity?
        let recordings: Bool
        let colors: Int
        let language: String
        let includeManual: Bool
    }
    private struct PanelCourses {
        let courses: [MenuPanelCourseInput]
        let lessonsToWatch: Int?
        let failedCourse: String?
    }
    private struct PanelCardsInputs: Equatable {
        let courses: PanelCoursesInputs
        let state: ShellSyncState
        let layout: MenuPanelLayout
        let progress: MenuPanelProgressStyle
        let undo: Int64?
        let includesCourses: Bool
    }
    private let panelCourseCache = DerivedValueCache<PanelCoursesInputs, PanelCourses>()
    private let panelCardCache = DerivedValueCache<PanelCardsInputs, (cards: [MenuPanelCard], detail: String)>()
    private func panelCoursesKey(includeManual: Bool = true) -> PanelCoursesInputs {
        .init(revision: panelCoursesRevision, summary: lastSyncSummary.map(SyncSummaryIdentity.init),
            recordings: menuPanelRecordingsOn, colors: courseColorRevision, language: BeepbarStyle.locale.identifier, includeManual: includeManual)
    }

    /// Progress changes only the panel header; course cards retain their arrays and formatted text.
    private func makeMenuPanelSnapshot(_ inputs: MenuPanelInputs) -> MenuPanelSnapshot {
        let projection = panelCardCache.value(for: .init(courses: panelCoursesKey(), state: inputs.state, layout: inputs.layout,
            progress: inputs.progressStyle, undo: inputs.undoCourseID, includesCourses: !inputs.courses.isEmpty)) { _ in
            (inputs.courses.map { MenuPanelModel.card($0, inputs: inputs) },
             MenuPanelModel.sectionDetail(state: inputs.state, courses: inputs.courses))
        }
        return MenuPanelModel.make(inputs, cachedCards: projection.cards, cachedDetail: projection.detail)
    }

    private func updatePanelManualLessons(_ lessons: ManualWebexLessons) {
        guard panelManualLessons != lessons else { return }
        panelManualLessons = lessons
        panelCoursesRevision &+= 1
        if isMenuPanelShown { refreshMenuBarSnapshot() }
    }
#if DEBUG
    func setPanelManualLessonsForTesting(_ lessons: ManualWebexLessons) { updatePanelManualLessons(lessons) }
#endif

    private var lastMenuPanel: MenuPanelSnapshot?
    private var lastPushedMenuPanel: MenuPanelSnapshot?

    /// Whether Recordings is on for the panel: Polimi only, then the controller's switch as its
    /// publisher last sent it, else the saved switch (which never creates the controller).
    private var menuPanelRecordingsOn: Bool {
        selectedSite.university == .polimi
            && (panelRecordingsEnabled ?? recordingsStorage?.isEnabled ?? RecordingsController.isSwitchedOn(in: operationDefaults))
    }

    /// Reads the controller into the panel's plain inputs. Memory only: no network, disk or
    /// database access (the summaries are the Recordings controller's last push). The course
    /// list is the sidebar's (`ShellSidebarModel.groups`), so names, order and hues match.
    func menuPanelInputs(includeCourses: Bool = true, now: Date = PreviewClock.now) -> MenuPanelInputs {
        let summary = lastSyncSummary
        let recordingsOn = menuPanelRecordingsOn
        let source = courses.isEmpty ? lastRunCourses : courses
        let data = panelCourseCache.value(for: panelCoursesKey(includeManual: includeCourses)) { _ in
            makePanelCourses(source: source, summary: summary, recordingsOn: recordingsOn, includeManual: includeCourses)
        }
        let lessonsToWatch = data.lessonsToWatch
        let pending = PendingChoicesSection.count(conflicts: conflicts.count, remoteChanges: remoteChanges.count)
        var state = ShellSyncState.resolve(.init(
            syncState: syncState,
            isSyncActive: isSyncActive,
            dataSaverPaused: visibleDataSaverPause != nil,
            pendingChoices: pending,
            recordingsEnabled: recordingsOn,
            polimiSignInNeeded: recordingsOn && panelRecordingsNeedsSignIn,
            lessonsToWatch: lessonsToWatch
        ))
#if DEBUG
        if let menuPanelStateOverride { state = menuPanelStateOverride }
#endif
        let progress = progressStore.progress
        let fraction: Double? = state == .syncing && progress.total > 0 ? Double(progress.completed) / Double(progress.total) : nil
        let time = { (date: Date) in AccountPresentation.syncTimeText(date, now: now, calendar: .current, locale: BeepbarStyle.locale) }
        let retry = panelNextAttempt.map { max($0, now) }
        var lastSync = panelLastSuccess.map(time)
#if DEBUG
        if menuPanelStateOverride != nil, lastSync == nil { lastSync = "10:42" }
#endif
        var presentation = ShellSyncPresentation.make(state, .init(
            lastSync: lastSync,
            newFiles: summary?.added ?? 0,
            pendingChoices: pending,
            progress: state == .syncing ? Self.progressDetail(progress) : nil,
            retryAt: retry.map(time),
            failedCourse: data.failedCourse,
            folder: rootURL.map(CoursesTableModel.displayPath(of:))
        ))
        // The panel draws the subtitle, not `line`, which carries this text in the shared
        // presentation. A new root must visibly say it has never been synced (#347).
        if case .readyUnchecked = syncState, lastSync == nil, state == .ok || state == .norec {
            presentation.subtitle = tr("Non ancora sincronizzato", "Not synced yet")
        }
        // A failure has no summary, but must not erase this root's last success or scheduled retry.
        // Keep this panel copy local: the shared toolbar presentation keeps its own layout (#347).
        if case .failed = syncState {
            var detail = presentation.subtitle
            if state != .webeep, let lastSync {
                detail += tr(" · ultimo aggiornamento: \(lastSync)", " · last updated: \(lastSync)")
            }
            if state != .incomplete, state != .offline, let retry {
                detail += tr(" · riprovo alle \(time(retry))", " · retrying at \(time(retry))")
            }
            presentation.subtitle = detail
        }
        var inputs = MenuPanelInputs(
            state: state, presentation: presentation, syncFraction: fraction,
            menuAction: menuBarAction, menuActionTitle: menuBarActionTitle,
            canSynchronize: canSynchronize, hasRoot: rootURL != nil,
            layout: menuPanelLayout, progressStyle: menuPanelProgressStyle,
            undoCourseID: menuPanelUndo?.courseID,
            polimiExpiration: recordingsOn && !panelRecordingsNeedsSignIn ? panelPolimiExpiration : nil, now: now)
        // #621: a student who only uses the menu bar is told that sync is waiting on the folder.
        if let rootPrompt, let line = rootPrompt.menuLine {
            inputs.folderBanner = MenuPanelBanner(title: line.text(for: language), subtitle: rootPrompt.title.text(for: language),
                                                  button: tr("Apri BeepBar", "Open BeepBar"), action: .folderPrompt)
        }
        guard includeCourses else { return inputs }
        inputs.courses = data.courses
        return inputs
    }

    /// Enrollment parsing, summaries and latest-file lookups run once when those inputs change.
    private func makePanelCourses(source: [RemoteCourseSummary], summary: SyncCompletionSummary?, recordingsOn: Bool, includeManual: Bool) -> PanelCourses {
        // Lessons linked on a course page (`WeBeepLinkedRecordings`) count only for a course
        // whose archive summary (the saved one at launch, with no page opened) has no recordings.
        let manual = recordingsOn && includeManual ? panelManualLessons.applyingVisibility { courseID in
            let key = source.first { $0.id == courseID }.flatMap(RecmanCourseKey.init(course:))
            return .init(hasKey: key != nil, recordings: nil, isLoading: false, hasProblem: false, storedTotal: key.flatMap { watchSummaries[$0]?.total })
        }.summaries() : [:]
        let enabled = source.filter { enabledCourseIDs.contains($0.id) }
        // Lessons left to watch, only when every synced course's summary is known: a partial
        // count would let the state claim «tutto visto» too early (`caughtup`).
        var lessonsToWatch: Int?
        if recordingsOn {
            let eligible = enabled.filter { RecmanCourseKey(course: $0) != nil || manual[$0.id] != nil }
            let known = eligible.compactMap { course -> CourseWatchSummary? in
                let key = RecmanCourseKey(course: course)
                let archive = key.flatMap { watchSummaries[$0] }
                if key != nil && archive == nil { return nil }
                if let linked = manual[course.id] { return archive?.including(linked) ?? linked }
                return archive
            }
            if !eligible.isEmpty, known.count == eligible.count {
                lessonsToWatch = known.reduce(0) { $0 + max(0, $1.total - $1.done) }
            }
        }
        let perCourse = Dictionary((summary?.perCourse ?? []).map { ($0.courseID, $0) }, uniquingKeysWith: { first, _ in first })
        let links = ShellSidebarModel.groups(courses: source.map { (id: $0.id, name: $0.displayName) }, enabledIDs: enabledCourseIDs, chosen: chosenCourseHues(for: source.map(\.id))).synced
        let byID = Dictionary(source.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let owner = recordingsOwnerUserID
        let courseInputs = links.map { link -> MenuPanelCourseInput in
            let key = recordingsOn ? byID[link.id].flatMap(RecmanCourseKey.init(course:)) : nil
            let archive = key.flatMap { watchSummaries[$0] }
            let watch = manual[link.id].map { archive?.including($0) ?? $0 } ?? archive
            var target: RecordingMenuTarget?
            if let key, let owner, let next = watch?.next, RecordingsController.validatedNext(next, for: key) {
                target = RecordingMenuTarget(owner: owner, courseID: link.id, key: key)
            }
            let counts = perCourse[link.id]
            return MenuPanelCourseInput(
                id: link.id, abbreviation: link.abbreviation, name: link.name, hueIndex: link.hueIndex,
                key: key, summary: watch, playTarget: target,
                canMarkAttended: archive.map { $0.done < $0.total } ?? false,
                archiveUnknown: key != nil && archive == nil,
                nextTitle: watch?.next.map(RecordingsPresentation.title),
                nextRecordingID: watch?.next?.id,
                nextMinutes: watch?.next.flatMap { RecmanRecording.minutes(inDuration: $0.duration) },
                nextWatchedPercent: watchedPercent(of: watch?.next, courseID: link.id),
                newFiles: counts?.added ?? 0,
                latestFileName: counts?.items.last(where: { $0.kind == .added })?.name)
        }
        return PanelCourses(courses: courseInputs, lessonsToWatch: lessonsToWatch,
            failedCourse: MenuPanelModel.failedCourse(summary, abbreviations: Dictionary(links.map { ($0.id, $0.abbreviation) }, uniquingKeysWith: { first, _ in first }), enabledIDs: enabledCourseIDs))
    }

    /// The watched share of a course's next lecture from the entries the recordings model already
    /// committed in memory (no read, no write), as a whole percent in 1...99. Nil when the model has
    /// not loaded that listing yet: the card then shows the length, as before.
    private func watchedPercent(of next: RecmanRecording?, courseID: Int64) -> Int? {
        #if DEBUG
        if let demo = watchedPercentForTesting[courseID] { return demo }
        #endif
        guard let next, let entry = recordingsStorage?.watchProgress.entries[RecordingsStudyState.identity(next)], !entry.isCompleted else { return nil }
        let percent = Int((entry.furthest * 100).rounded())
        return (1...99).contains(percent) ? percent : nil
    }

    /// None of the previous identity's timing, session or Undo may reach the next panel (#347).
    private func clearPanelIdentity() {
        updatePanelManualLessons(ManualWebexLessons())
        panelLastSuccess = nil
        panelNextAttempt = nil
        panelPolimiExpiration = nil
        menuPanelUndo = nil
    }

    /// The panel is opening: rebuild it from memory so «alle 10:42» and «riprovo alle» are
    /// current. `MenuPanelController.show` sets `isMenuPanelShown` right after; the build here
    /// includes the cards whatever that flag says.
    func refreshMenuPanel() {
        let panel = makeMenuPanelSnapshot(menuPanelInputs())
        lastMenuPanel = panel
        lastPushedMenuPanel = panel
        menuBarSnapshot.panel = panel
    }

    /// The layout switch: saved at once (a small preference write on the student's own click).
    func setMenuPanelLayout(_ layout: MenuPanelLayout) {
        guard layout != menuPanelLayout else { return }
        operationDefaults.set(layout.rawValue, forKey: Self.menuPanelLayoutKey)
        menuPanelLayout = layout
    }

    /// Settings changes the same style the panel reads, and republishes an open panel immediately.
    func setMenuPanelProgressStyle(_ style: MenuPanelProgressStyle) {
        guard style != menuPanelProgressStyle else { return }
        operationDefaults.set(style.rawValue, forKey: Self.menuPanelProgressKey)
        menuPanelProgressStyle = style
    }

    /// Reads the saved layout and progress style; called once from `init`.
    private func loadMenuPanelPreferences() {
        menuPanelLayout = operationDefaults.string(forKey: Self.menuPanelLayoutKey).flatMap(MenuPanelLayout.init(rawValue:)) ?? .list
        menuPanelProgressStyle = operationDefaults.string(forKey: Self.menuPanelProgressKey).flatMap(MenuPanelProgressStyle.init(rawValue:)) ?? .histogram
#if DEBUG
        if Self.isUIPreview {
            let arguments = ProcessInfo.processInfo.arguments
            if let value = arguments.first(where: { $0.hasPrefix("--panel-layout=") })?.split(separator: "=").last.flatMap({ MenuPanelLayout(rawValue: String($0)) }) { menuPanelLayout = value }
            if let value = arguments.first(where: { $0.hasPrefix("--panel-progress=") })?.split(separator: "=").last.flatMap({ MenuPanelProgressStyle(rawValue: String($0)) }) { menuPanelProgressStyle = value }
        }
#endif
    }

    /// The panel closed: «Annulla» is offered only while the panel that showed the tick is open.
    func clearMenuPanelUndo() {
        menuPanelUndo = nil
    }

    /// The panel's banner button, each to the place that settles it: the choices to make, a
    /// WeBeep or Polimi sign-in, the folder in Settings.
    func performMenuPanelBanner(_ action: ShellSyncPresentation.Action) {
        switch action {
        case .resolve:
            ConfigurationWindowController.shared.show(self, route: .resolve)
        case .signInWeBeep:
            // Today's menu action when it is the sign-in (or the Keychain retry), so the panel
            // does exactly what «Accedi» did; otherwise a plain login.
            if menuBarAction == .signIn || menuBarAction == .retryCredentialStorage { performMenuBarAction() } else { startLogin() }
        case .signInPolimi:
            recordings.signIn()
        case .chooseFolder:
            ConfigurationWindowController.shared.show(self, route: .settings(.general))
        }
    }

    /// «In aula»: ticks the course's latest lecture not done yet, through the same `setDone`
    /// path as the window's checkbox, and keeps it for «Annulla». Returns `false` when it can't
    /// (listing not loaded, nothing editable): the caller opens the course page instead.
    func markAttendedFromMenuPanel(courseID: Int64, key: RecmanCourseKey) -> Bool {
        guard menuPanelRecordingsOn, let controller = recordingsStorage, controller.canEditProgress,
              let recordings = controller.listing(for: key)?.recordings else { return false }
        let values = RecordingsPresentation.WatchValues(controller.watchProgress, canEdit: controller.canEditProgress)
        guard let lecture = MenuPanelModel.attendedLecture(recordings, row: values.row(for:)) else { return false }
        guard controller.setDone(lecture, true) else { return false }
        menuPanelUndo = MenuPanelUndo(courseID: courseID, recording: lecture)
        return true
    }

    /// The hero's «Fatta»: ticks that specific lecture through the same `setDone` path and keeps it
    /// for «Annulla». `false` when it can't (listing not loaded, already done, not editable).
    func markRecordingDoneFromMenuPanel(courseID: Int64, key: RecmanCourseKey, recordingID: String) -> Bool {
        guard menuPanelRecordingsOn, let controller = recordingsStorage, controller.canEditProgress,
              let recordings = controller.listing(for: key)?.recordings else { return false }
        let values = RecordingsPresentation.WatchValues(controller.watchProgress, canEdit: controller.canEditProgress)
        guard let lecture = MenuPanelModel.recording(withID: recordingID, in: recordings, row: values.row(for:)) else { return false }
        guard controller.setDone(lecture, true) else { return false }
        menuPanelUndo = MenuPanelUndo(courseID: courseID, recording: lecture)
        return true
    }

    /// «Annulla»: un-ticks the lecture «In aula» ticked, when it is still that course's.
    func undoAttendedFromMenuPanel(courseID: Int64) {
        guard let undo = menuPanelUndo, undo.courseID == courseID else { return }
        guard let controller = recordingsStorage else { return }
        let reversal = controller.undoDoneAfterPendingSave(undo.recording)
        Task { @MainActor [weak self] in
            let accepted = await reversal.value
            // A refused reversal remains retryable; never clear a newer mark (#347).
            if accepted, self?.menuPanelUndo == undo { self?.menuPanelUndo = nil }
        }
    }

    /// The most recordings lines the menu shows: past ten courses the menu would outgrow its
    /// purpose (a glance), and the window has them all.
    nonisolated static let maxRecordingMenuLines = 10

    /// Rebuilds `recordingMenuLines` from its inputs and refreshes the snapshot when they
    /// changed. Called from the `didSet` of `courses`, `lastRunCourses`, `enabledCourseIDs`, `courseFolders`,
    /// `watchSummaries` and `siteInfo` (see the invariant comment on `menuBarSnapshot`). Costs
    /// nothing when no summary is known (every launch without Recordings), since the pure builder
    /// returns before any course.
    private func recordingMenuInputsChanged() {
        panelCoursesRevision &+= 1
        courseArtwork.configure(scope: .init(site: selectedSite.id, account: siteInfo?.userID),
            courses: courses.isEmpty ? lastRunCourses : courses, enabled: enabledCourseIDs,
            loader: { [weak self] url in
                guard let self else { throw CancellationError() }
                return try await self.courseImage(url)
            })
#if DEBUG
        menuRebuildCountForTesting += 1
#endif
        // `lastRunCourses` only while `courses` is empty: a window-less launch still gets its
        // lines from what the last automatic run fetched, and a loaded list changes nothing.
        let lines = Self.recordingMenuLines(courses: courses.isEmpty ? lastRunCourses : courses, enabledIDs: enabledCourseIDs, summaries: watchSummaries, owner: recordingsOwnerUserID, folders: courseFolders)
        if lines != recordingMenuLines { recordingMenuLines = lines }
        // Always: the panel's cards and the icon read these inputs even when no line changes
        // (a course synced without a summary, a summary of a course left out of the lines).
        refreshMenuBarSnapshot()
    }

    /// The menu's recordings lines: the synced courses (`enabledIDs`) in sidebar order (`courses`,
    /// as the Recordings page lists them) that have an archive key and a known summary, named as
    /// the Recordings page names them, at most `maxRecordingMenuLines`.
    /// - A course with no known summary is left out, never shown as "0/0" (nothing before a page
    ///   has loaded it once); so is one with `total == 0` (see `RecordingWatchProgress.menuLine`).
    /// - Two WeBeep courses with the same archive key (two sections of one course) show the same
    ///   recordings and the same summary: one line, the first course's. The Recordings page
    ///   (`RecordingsPresentation.syncedCourses`) still lists both rows, so either can be opened;
    ///   the menu is a glance, where the same numbers twice would read as two courses. The
    ///   difference between page and menu is intentional.
    /// - A line is clickable (has a `target` and a "Riproduci: «…»" hint) only when its summary
    ///   has a `next` lecture that `RecordingsController.validatedNext` accepts and the account
    ///   (`owner`) is known; otherwise it stays grey (every lecture done, nothing known to play,
    ///   or a stored `next` that couldn't be played anyway). The click re-checks all of it
    ///   (`menuPlayRecording`): the line only tells the student what a click would do.
    /// - The line's name is the course's renamed local folder (`folders`), else its name without
    ///   the part in parentheses at the end (`RecmanCourseSidebar.menuName`).
    nonisolated static func recordingMenuLines(courses: [RemoteCourseSummary], enabledIDs: Set<Int64>, summaries: [RecmanCourseKey: CourseWatchSummary], owner: Int?, folders: [Int64: String] = [:]) -> [RecordingMenuEntry] {
        guard !summaries.isEmpty, !enabledIDs.isEmpty else { return [] }
        var lines: [RecordingMenuEntry] = []
        var shown: Set<RecmanCourseKey> = []
        for course in courses where enabledIDs.contains(course.id) {
            guard let key = RecmanCourseKey(course: course), let summary = summaries[key], summary.total > 0,
                  shown.insert(key).inserted else { continue }
            let name = RecmanCourseSidebar.menuName(courseName: RecordingsPresentation.courseName(course), courseDisplayName: course.displayName, courseID: course.id, localFolderName: folders[course.id])
            let text = RecordingWatchProgress.menuLine(courseName: name, summary)
            if let owner, let next = summary.next, RecordingsController.validatedNext(next, for: key) {
                lines.append(RecordingMenuEntry(
                    text: text,
                    hint: recordingMenuHint(title: RecordingsPresentation.title(next)),
                    target: RecordingMenuTarget(owner: owner, courseID: course.id, key: key)
                ))
            } else {
                lines.append(RecordingMenuEntry(text: text, hint: nil, target: nil))
            }
            if lines.count == maxRecordingMenuLines { break }
        }
        return lines
    }

    /// The tooltip of a clickable recordings line: "Riproduci: «title»" / "Play: “title”". The
    /// archive's title can carry line breaks and runs of spaces, which a one-line tooltip would
    /// show as gaps or extra lines, so every run of whitespace becomes one space; an empty title
    /// (nothing left after that) gives just "Riproduci" / "Play" rather than empty quotes.
    nonisolated static func recordingMenuHint(title: String) -> BilingualText {
        let clean = title.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !clean.isEmpty else { return BilingualText("Riproduci", "Play") }
        return BilingualText("Riproduci: «\(clean)»", "Play: “\(clean)”")
    }

    /// The recordings section's header and lines in `language`. Takes the language explicitly
    /// (the app passes `AppLanguage.current`) so tests can check both without switching the
    /// process-global language; resolved at every snapshot refresh, never cached, so
    /// `setLanguage(_:)` rebuilds it (title and tooltip alike; the target has no text).
    nonisolated static func recordingMenuSection(_ lines: [RecordingMenuEntry], language: AppLanguage) -> (title: String, lines: [RecordingMenuLine]) {
        let pick = { (text: BilingualText) in language == .italian ? text.italian : text.english }
        return (pick(BilingualText("Registrazioni", "Recordings")), lines.map {
            RecordingMenuLine(title: pick($0.text), toolTip: $0.hint.map(pick), target: $0.target)
        })
    }

    // MARK: Menu bar Play

    /// A click on a course's recordings line, delivered on the main actor by
    /// `StatusItemController.dispatchRecordingClick` (after its `Task { @MainActor in … }` hop).
    /// Plays the course's current next lecture through the Play button's path, without opening
    /// the window. The click is a stale snapshot (the menu may have been drawn before a sign-out,
    /// an account change, a turn-off, a deselection or a checkpoint), so everything is re-checked
    /// here (`menuPlayRecording`); a click that no longer applies does nothing and, in particular,
    /// never creates the Recordings controller. Only an accepted click uses `recordings` (lazy:
    /// an explicit user action). When the controller can't play without the window (Recordings
    /// off for it, the Polimi session needs a sign-in), the course's Recordings page opens,
    /// where the usual message or "Accedi con Polimi" shows.
    func playNextRecording(_ target: RecordingMenuTarget) {
        let switchOn = recordingsStorage?.isEnabled ?? RecordingsController.isSwitchedOn(in: operationDefaults)
        guard let recording = Self.menuPlayRecording(target: target, owner: recordingsOwnerUserID, isPolimi: selectedSite.university == .polimi,
                                                     switchOn: switchOn, enabledIDs: enabledCourseIDs, summaries: watchSummaries) else {
            BeepbarLog.lifecycle.notice("Menu recording click ignored: no longer applies")
            return
        }
        BeepbarLog.lifecycle.notice("Menu recording click: playing the course's next lecture")
        if !startMenuPlay(recording, owner: target.owner, courseID: target.courseID) {
            showRecordingsCourse(target.courseID)
        }
    }

    /// The lecture a menu click on `target` may play, or nil when the click no longer applies:
    /// - another account than the one the line was drawn for (`owner`), or none;
    /// - not Polimi, or Recordings switched off;
    /// - the course no longer synced;
    /// - no known next lecture for the key (all done since, or a reset);
    /// - a stored next that fails `RecordingsController.validatedNext`: it was read back from
    ///   UserDefaults and is untrusted (another course or year, a foreign link).
    /// Pure, so each rejection is tested without a controller or a window.
    nonisolated static func menuPlayRecording(target: RecordingMenuTarget, owner: Int?, isPolimi: Bool, switchOn: Bool,
                                              enabledIDs: Set<Int64>, summaries: [RecmanCourseKey: CourseWatchSummary]) -> RecmanRecording? {
        guard let owner, owner == target.owner, isPolimi, switchOn, enabledIDs.contains(target.courseID),
              let next = summaries[target.key]?.next, RecordingsController.validatedNext(next, for: target.key) else { return nil }
        return next
    }

    /// The single call into the Recordings controller's menu Play, so the controller's signature
    /// can change in one place. `owner` is the account the click was made for; the controller
    /// ignores (true, nothing happens) a click whose owner isn't its own resume owner, and
    /// answers false when it can't play without the window (off, sign-in needed or running, an
    /// invalid stored next): the caller then shows the course's page.
    private func startMenuPlay(_ recording: RecmanRecording, owner: Int, courseID: Int64) -> Bool {
        recordings.playFromMenu(recording, owner: owner, courseID: courseID)
    }

    /// Opens BeepBar on the Recordings page of WeBeep course `courseID`: the page a menu Play
    /// needs when it can't go on without the window (sign-in, a lecture that can't be opened).
    private func showRecordingsCourse(_ courseID: Int64) {
        recordings.selectDestination(.course(courseID))
#if DEBUG
        if let showRecordingsPageForTesting { showRecordingsPageForTesting(courseID); return }
#endif
        ConfigurationWindowController.shared.show(self, route: .recordings)
    }

    /// `onMenuPlayNeedsPage` hands over an archive key: the synced course with that key that the
    /// menu showed (the first in sidebar order, as `recordingMenuLines` picks it), else any course
    /// with it; with none (the course left the list meanwhile) the Recordings page opens as it was.
    private func showRecordingsCourse(for key: RecmanCourseKey) {
        let matching = courses.filter { RecmanCourseKey(course: $0) == key }
        if let course = matching.first(where: { enabledCourseIDs.contains($0.id) }) ?? matching.first {
            showRecordingsCourse(course.id)
            return
        }
#if DEBUG
        if let showRecordingsPageForTesting { showRecordingsPageForTesting(nil); return }
#endif
        ConfigurationWindowController.shared.show(self, route: .recordings)
    }

    /// One short line for the status menu; the full sentences live in the window.
    private var menuBarDetail: String {
        if let pause = visibleDataSaverPause { return pause.compactDetail }
        return switch syncState {
        case .starting: tr("Preparazione…", "Preparing…")
        case .loginRequired: tr("Collega il tuo account", "Connect your account")
        case .needsFolder: tr("Scegli la cartella dei materiali", "Choose the materials folder")
        case .readyUnchecked: tr("Nessun controllo eseguito", "Not checked yet")
        case .checking: tr("Verifica delle novità…", "Checking for new materials…")
        case .syncing: Self.progressDetail(progressStore.progress) ?? tr("In corso…", "In progress…")
        case .cancelling: tr("Attendi…", "Please wait…")
        case .synced(let summary): summary.compactDetail
        case .conflicts: tr("Scegli quale versione tenere", "Choose which version to keep")
        case .partial: tr("Alcuni materiali non aggiornati", "Some materials not updated")
        case .failed(let failure): failure.compactDetail
        case .recoveryBlocked: tr("Recupero locale non completato", "Local recovery not completed")
        }
    }

    nonisolated static func progressDetail(_ progress: SyncProgress) -> String? {
        guard progress.total > 0 else { return nil }
        let files = tr("\(progress.completed) di \(progress.total) file", "\(progress.completed) of \(englishCount(progress.total, "file", "files"))")
        guard let transfer = progress.transfer, transfer.received > 0 else { return files }
        let received = transfer.received.formatted(.byteCount(style: .file).locale(BeepbarStyle.locale))
        let total = transfer.total.formatted(.byteCount(style: .file).locale(BeepbarStyle.locale))
        return tr("\(files) · download \(received) di \(total)", "\(files) · downloading \(received) of \(total)")
    }

    private var menuBarAction: MenuBarAction {
        let account: MenuBarAccountCondition
        if case .failed(.credentialUnavailable) = syncState {
            account = .credentialUnavailable
        } else if accountState != .connected || !hasStoredCredential {
            account = .loginRequired
        } else {
            account = .connected
        }
        return MenuBarActionPolicy.action(
            syncActive: isSyncActive,
            recoveryBlocked: recoveryBlocked,
            hasConflicts: !conflicts.isEmpty,
            account: account,
            hasRoot: rootURL != nil
        )
    }

    /// Whether a sync is running; picks "Annulla" over "Sincronizza ora" in the window.
    var isSyncActive: Bool {
        activeOperationID != nil
    }

    /// Publishing restored state must not encode and persist a result that is already saved.
    private func publishSyncState(_ newState: AppSyncState) {
        let previousSummary = lastSyncSummary
        syncState = newState
        if lastSyncSummary != previousSummary { activityItemProblems = [:] }
        status = newState.detail
    }

    /// A state the app sets itself. Results are saved and restored by the engine.
    private func setSyncState(_ newState: AppSyncState) {
        publishSyncState(newState)
    }

    /// The panel's saved identity goes with a retired account; the engine clears the results.
    private func clearSavedSyncResults() {
        clearPanelIdentity()
    }

    /// What the student has opened of the last sync's file news (#384); see `FileNewsSeen`.
    @Published private(set) var fileNewsSeen = FileNewsSeen()
    var lastSyncSummaryIdentity: SyncSummaryIdentity? { lastSyncSummary.map(SyncSummaryIdentity.init) }
    /// Opening a course or Novità reads its file news. Other pages change nothing.
    func markFileNewsSeen(opening page: ShellPage) {
        var next = fileNewsSeen
        switch page {
        case .course(let id): next.openCourse(id, summary: lastSyncSummaryIdentity)
        case .news: next.openNews(summary: lastSyncSummaryIdentity)
        default: return
        }
        if next != fileNewsSeen { fileNewsSeen = next }
    }

    var lastSyncSummary: SyncCompletionSummary? {
        switch syncState {
        case .synced(let summary), .partial(let summary): return summary
        case .conflicts(_, let summary): return summary
        default: return nil
        }
    }

    /// Shared admission for Sync now and the course menu's one-course sync (#365).
    nonisolated static func canStartManualSync(connected: Bool, hasCredential: Bool, hasRoot: Bool,
        hasCourses: Bool, syncing: Bool, loadingCourses: Bool, recoveryBlocked: Bool) -> Bool {
        connected && hasCredential && hasRoot && hasCourses && !syncing && !loadingCourses && !recoveryBlocked
    }

    var canSynchronize: Bool {
        Self.canStartManualSync(connected: accountState == .connected, hasCredential: hasStoredCredential,
            hasRoot: rootURL != nil, hasCourses: !enabledCourseIDs.isEmpty, syncing: isSyncActive,
            loadingCourses: isLoadingCourses, recoveryBlocked: recoveryBlocked)
    }

    func performMenuBarAction() {
        switch menuBarAction {
        case .cancelSync: cancelSynchronization()
        case .openConflicts: ConfigurationWindowController.shared.show(self, route: .resolve)
        case .signIn: startLogin()
        case .retryCredentialStorage: validateConnection()
        case .retryRecovery: retryRecovery()
        case .openSettings: ConfigurationWindowController.shared.show(self, route: .settings(.general))
        case .synchronize: synchronizeNow()
        }
    }

    /// Fills the Corsi page when the window opens: the engine shows the course list saved at an
    /// earlier launch first, without waiting for the network, then Moodle's list (#98).
    @discardableResult func refreshOnWindowOpen(refreshPendingChoices: Bool = true) -> Task<Void, Never> {
        // A list on its way (signed in, or the launch bootstrap still deciding) and none confirmed
        // on screen: the loading state shows from the first frame. Signed out or expired, nothing
        // loads, so nothing flashes.
        if !Self.isUIPreview, courseListFreshness != .current, hasBootstrapped ? (hasStoredCredential && accountState == .connected) : true {
            isPreparingCourseList = true
        }
        isWindowOpen = true
        let generation = windowGeneration
        let refresh = Task { [weak self] in
            guard let self else { return }
            await self.bootstrapTask?.value
            // Closed while the bootstrap ran: no request for a window nobody sees (quiet at rest).
            guard self.windowGeneration == generation, !Self.isUIPreview else { return }
            await self.showCourseList(generation: generation)
        }
        if refreshPendingChoices { refreshConflicts() }
        return refresh
    }

    /// Tells the engine the list is on screen: it reads the saved one and fetches when the list is
    /// not recent. Blocked recovery, or a run the engine cannot see, gets the saved list only.
    private func showCourseList(generation: Int) async {
        guard !recoveryBlocked, activeOperationID == nil else {
            engineHost.submit(.loadSavedCourses)
            courseListVisibilityDeferred = !recoveryBlocked
            isPreparingCourseList = !recoveryBlocked && accountState == .connected && courseListFreshness != .current
            return
        }
        courseListVisibilityDeferred = false
        // The engine says nothing of a token it cannot write back; the controller reports it.
        if accountState == .connected, hasStoredCredential {
            let account = engineAccountEpoch
            do { _ = try await credentialVault.load() } catch let error as CredentialStorageError {
                await handleCredentialStorageError(error, account: account)
            } catch {}
            guard windowGeneration == generation else { return }
        }
        engineHost.submit(.setCourseListVisible(true))
        await engineHost.settle()
        await engineHost.finishCourseRefresh()
        guard windowGeneration == generation else { return }
        applyCourseState()
        if activeOperationID == nil { isPreparingCourseList = false }
    }

    /// What `chooseRoot` does with the activation policy once its folder panel is closed.
    enum PanelPolicyOutcome: Equatable {
        /// Put `previous` back: the panel raised BeepBar and nothing else has since.
        case restore
        /// A lecture window is open: leave BeepBar regular and let the player restore `previous`
        /// when it closes.
        case handToPlayer
        /// Not ours to change: the panel didn't raise BeepBar, or someone else changed the policy
        /// since.
        case leave
    }

    /// Pure, so it is tested without a panel. Restores only if BeepBar is still `.regular` (the
    /// state `chooseRoot` itself set), never over a policy someone else chose meanwhile, and never
    /// under an open lecture window (#148).
    nonisolated static func panelPolicyOutcome(previous: NSApplication.ActivationPolicy, current: NSApplication.ActivationPolicy, playerOpen: Bool) -> PanelPolicyOutcome {
        guard previous != .regular, current == .regular else { return .leave }
        return playerOpen ? .handToPlayer : .restore
    }

    func chooseRoot() {
        guard !organizeMoveInProgress else { return }
        let panel = NSOpenPanel()
        panel.title = tr("Scegli la cartella dei materiali BeepBar", "Choose the BeepBar materials folder")
        panel.message = tr("BeepBar creerà una sottocartella per ogni corso abilitato.", "BeepBar will create a subfolder for each enabled course.")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        // An accessory (menu-bar-only) app can show the panel without it owning keyboard focus, so
        // typing the name of a "New Folder" (or anywhere else in the panel) is silently swallowed.
        // Activating alone is not enough on recent macOS: while the panel is open Beepbar runs as a
        // regular app, then goes back to living in the menu bar.
        let previousPolicy = NSApp.activationPolicy()
        if previousPolicy != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
        let response = panel.runModal()
        // `runModal` keeps servicing main-actor jobs, so a Lecture Play can open the native
        // player meanwhile. Putting `.accessory` back unconditionally would then drop the Dock
        // icon from under the lecture window (#148).
        let lectureOpen = recordingsIfCreated?.isPlayerOpen ?? false
        switch Self.panelPolicyOutcome(previous: previousPolicy, current: NSApp.activationPolicy(), playerOpen: lectureOpen) {
        case .restore:
            NSApp.setActivationPolicy(previousPolicy)
            NSApp.activate(ignoringOtherApps: true)
        case .handToPlayer:
            // The player restores it when the lecture closes.
            recordingsIfCreated?.keepPolicyAfterLecture(previousPolicy)
        case .leave:
            break
        }
        guard response == .OK, let url = panel.url else { return }
        let picked = url.standardizedFileURL
        Task { [weak self] in await self?.useRoot(picked) }
    }

    /// Hands the folder chosen in the open panel to the engine, which resolves, registers, recovers
    /// and decides whose it is. Its outcome arrives as changes of the snapshot.
    func useRoot(_ url: URL) async {
        await bootstrapTask?.value
        // The engine cannot see the controller's runs: the folder never changes under one (#167).
        guard !isSyncActive, !organizeMoveInProgress else { return }
        rootDialog?.folderPicked()
        missingRootAtLaunch = nil
        guard engineHost.submit(.setRoot(url.path)) == .ok else {
            setSyncState(.failed(.local(Self.unusableFolderMessage)))
            return
        }
    }

    /// The configuration window closed: a course list load still waiting for a sync to end is no
    /// longer wanted, so the end of that sync sends no request (quiet at rest, #98).
    func windowClosed() {
        windowGeneration += 1
        isWindowOpen = false
        isPreparingCourseList = false
        courseListVisibilityDeferred = false
        engineHost.submit(.setCourseListVisible(false))
        courseMaterialsPageDisappeared()
    }

    func setLanguage(_ newLanguage: AppLanguage) {
        guard newLanguage != language, engineHost.submit(.setLanguage(newLanguage.rawValue)) == .ok else { return }
        AppLanguage.current = newLanguage
        language = newLanguage
        // The menu is drawn from a snapshot, so it has to be rebuilt in the new language too.
        refreshMenuBarSnapshot()
        // Inline rename errors are shown already resolved; they're transient, so drop them rather
        // than leave them in the old language.
        for id in courseRenameErrors.keys { engineHost.submit(.clearRenameError(id: id)) }
        courseRenameErrors = [:]
    }

    func completeOnboarding() {
        guard engineHost.submit(.updateSettings([.onboardingCompleted(true)])) == .ok else { return }
        needsOnboarding = false
    }

    func isCourseEnabled(_ course: RemoteCourseSummary) -> Bool {
        enabledCourseIDs.contains(course.id)
    }

    func setCourse(_ course: RemoteCourseSummary, enabled: Bool) {
        // A saved list is not Moodle's: its courses get no records until it is confirmed (#98).
        // A course whose folder is being renamed keeps its scope until the rename ends.
        guard !recoveryBlocked, !isSyncActive, !isLoadingCourses, !isShowingSavedCourseList, renamingCourseID != course.id,
              !folderRefusesCourseChanges,
              engineHost.submit(.setCourseEnabled(id: course.id, enabled: enabled)) == .ok else { return }
        if enabled { enabledCourseIDs.insert(course.id) }
        else { enabledCourseIDs.remove(course.id) }
        configureBackgroundScheduler()
    }

    func setAutomaticSync(enabled: Bool, interval: Int? = nil) {
        guard !isSyncActive else { return }
        let changes: [SettingsChange] = [.autoSync(enabled)] + (interval.map { [.autoSyncInterval($0)] } ?? [])
        guard engineHost.submit(.updateSettings(changes)) == .ok else { return }
        let wasEnabled = automaticSyncEnabled
        automaticSyncEnabled = enabled
        if let interval { automaticSyncInterval = Self.validatedAutomaticInterval(interval) }
        // Through the helper, not the coordinator directly: it also refreshes the Settings footer.
        if enabled && !wasEnabled { Task { await requestNotificationPermissionIfNeeded() } }
        configureBackgroundScheduler()
    }
    /// Root/account changes invalidate publications before cancelling work. Atomic Core changes
    /// already in progress finish under the lease (#348). Only memory is cleared: Undo, listings
    /// and pending actions must not reach the next account, while the exclusions in the database
    /// stay with the folder.
    private func resetCourseMaterials() {
        courseMaterialsIdentity = UUID()
        courseMaterialsWorker?.cancel(); courseMaterialsWorker = nil
        courseMaterialsRead?.cancel(); courseMaterialsRead = nil
        courseMaterialsReadID = UUID()
        courseMaterialsRepository = nil
        courseMaterialsCourseID = nil
        courseMaterialsLoadingCourseID = nil
        courseMaterialsFiles = [:]; materialsHistory = []; courseMaterialsUpdates = []
        homeMaterialsReadMarker = nil
        courseMaterialsProblem = nil; courseMaterialsBusy = false; courseMaterialsReadFailed = false
    }

    /// What Home's batched read last completed for, so the next appearance can skip when nothing
    /// it depends on changed. Cleared with the identity (a different identity never matches).
    struct HomeMaterialsReadMarker: Equatable {
        let identity: UUID
        let syncedAt: Date?
        let courses: Set<Int64>
    }
    private(set) var homeMaterialsReadMarker: HomeMaterialsReadMarker?
    #if DEBUG
    /// Course listings Home's batched read actually performed (a skipped read adds none).
    private(set) var homeMaterialsCourseReadsForTesting = 0
    var beforeHomeMaterialsPublicationForTesting: (@MainActor () async -> Void)?
    #endif

    /// Home's read of every enabled course's materials: sequential, cancellable local reads whose
    /// result is published once (one `courseMaterialsFiles` change, not one per course), and
    /// skipped when the identity, the last sync, the enabled courses and the loaded listings are
    /// all what the previous complete read saw.
    ///
    /// Guarantees, as for `refreshCourseMaterials`: a result from another identity is dropped; a
    /// cancelled read publishes nothing; and the batch never overwrites a newer listing. If any
    /// other path published (a course page read, a mutation's refresh) or began a mutation while
    /// the batch was reading, it only fills courses that have no listing yet and does not record
    /// itself as complete, so the next appearance reads again. It does not touch
    /// `courseMaterialsCourseID`, the loading placeholder or the course page's single read slot.
    func refreshHomeCourseMaterials() async {
        guard let repository = materialsRepository(), !Task.isCancelled else { return }
        let identity = courseMaterialsIdentity
        let courses = enabledCourseIDs
        let marker = HomeMaterialsReadMarker(identity: identity, syncedAt: lastSyncSummary?.completedAt, courses: courses)
        if marker == homeMaterialsReadMarker, courses.allSatisfy({ courseMaterialsFiles[$0] != nil }) { return }
        let startRevision = courseMaterialsRevision
        var read: [Int64: [CourseMaterialsFile]] = [:]
        for id in courses.sorted() {
            guard !Task.isCancelled, courseMaterialsIdentity == identity else { return }
            do {
                #if DEBUG
                homeMaterialsCourseReadsForTesting += 1
                #endif
                let listing = try await repository.listing(courseID: id)
                // A course without a stored scope is a successful, genuinely empty read.
                read[id] = listing[id] ?? []
            } catch { return }  // cancelled or failed: publish nothing, the next appearance retries
        }
        #if DEBUG
        await beforeHomeMaterialsPublicationForTesting?()
        #endif
        guard courseMaterialsIdentity == identity, !Task.isCancelled else { return }
        let current = courseMaterialsRevision == startRevision && !courseMaterialsBusy
        var merged = courseMaterialsFiles
        for (id, files) in read where current || merged[id] == nil { merged[id] = files }
        if merged != courseMaterialsFiles { courseMaterialsFiles = merged }
        if current { homeMaterialsReadMarker = marker }
    }

    /// Memory-only eligibility also lets the page show placeholders before its entry task starts.
    var canLoadCourseMaterials: Bool {
        hasStoredCredential && accountState != .notConnected && !recoveryBlocked
            && rootID != nil && rootURL != nil && database != nil
    }

    /// Creates exactly one actions owner for this identity, sharing SyncCoordinator's gate.
    private func materialsRepository() -> CourseMaterialsRepository? {
        guard hasStoredCredential, accountState != .notConnected, !recoveryBlocked,
              let rootID, let rootURL, let database else { return nil }
        if let courseMaterialsRepository { return courseMaterialsRepository }
        #if DEBUG
        let store = materialsFileStoreForTesting
        #else
        let store: FileStore? = nil
        #endif
        let repository = CourseMaterialsRepository(rootID: rootID, rootURL: rootURL,
            database: database, gate: operationGate, fileStore: store)
        courseMaterialsRepository = repository
        return repository
    }

    /// The page receives closures bound to this root/account epoch, never a mutable root path.
    func courseMaterialsSource(courseID: Int64) -> CourseMaterialsSource? {
        guard let repository = materialsRepository() else { return nil }
        let identity = courseMaterialsIdentity
        // The course's own colour (the sidebar's resolved hue, the one every screen reads), so the
        // file and folder glyphs are tinted like the course instead of always the first hue.
        let hue = ShellLiveState.groups(self).synced.first { $0.id == courseID }?.hueIndex ?? 0
        return CourseMaterialsSource(files: courseMaterialsFiles[courseID] ?? [], hueIndex: hue, identity: identity,
            resolve: { [weak self] file in
                guard self?.courseMaterialsIdentity == identity else { return .missing }
                let result = await repository.resolve(file)
                guard self?.courseMaterialsIdentity == identity else { return .missing }
                return result
            }, mutate: { [weak self] command in
                await self?.performCourseMaterials(command, identity: identity, courseID: courseID)
            }, busy: courseMaterialsBusy, failure: courseMaterialsProblem,
            undo: materialsHistory.last?.record, undoDepth: materialsHistory.count,
            excludedUpdates: courseMaterialsUpdates.filter { $0.courseID == courseID })
    }

    /// Refresh on entry, after every action and after sync. A late older read cannot overwrite a
    /// newer one; cancellation from a disappearing page also cancels a gate wait.
    func refreshCourseMaterials(courseID: Int64? = nil) async {
        guard let requestedCourse = courseID ?? courseMaterialsCourseID ?? enabledCourseIDs.sorted().first,
              let repository = materialsRepository(), !Task.isCancelled else { return }
        courseMaterialsCourseID = requestedCourse
        let identity = courseMaterialsIdentity
        let readID = UUID()
        courseMaterialsRead?.cancel()
        courseMaterialsReadID = readID
        courseMaterialsLoadingCourseID = requestedCourse
        let read = Task { try await repository.listing(courseID: requestedCourse) }
        courseMaterialsRead = read
        defer {
            if courseMaterialsReadID == readID {
                courseMaterialsRead = nil
                courseMaterialsLoadingCourseID = nil
            }
        }
        do {
            let files = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() }
            #if DEBUG
            await beforeMaterialsReadPublicationForTesting?()
            #endif
            guard courseMaterialsIdentity == identity, courseMaterialsReadID == readID, !Task.isCancelled else { return }
            // A course without a stored scope is still a successful, genuinely empty read.
            // Preserve that distinction so the page cannot remain in its initial loading state.
            var completed = files
            completed[requestedCourse] = files[requestedCourse] ?? []
            // Home presents recent materials across courses. Preserve the other account-scoped
            // listings while refreshing one; resetCourseMaterials clears them on identity change.
            courseMaterialsFiles.merge(completed, uniquingKeysWith: { _, refreshed in refreshed })
            if courseMaterialsReadFailed { courseMaterialsProblem = nil; courseMaterialsReadFailed = false }
        } catch is CancellationError { }
        catch {
            guard courseMaterialsIdentity == identity, courseMaterialsReadID == readID, !Task.isCancelled else { return }
            courseMaterialsProblem = CourseMaterialsFailure(error)
            courseMaterialsReadFailed = true
        }
    }

    /// Only the page on screen subscribes to post-sync folder reads. Invalidate an in-flight
    /// read too, so its completion cannot restore the subscription after disappearance.
    func courseMaterialsPageDisappeared(courseID: Int64? = nil) {
        guard courseID == nil || courseMaterialsCourseID == courseID else { return }
        courseMaterialsCourseID = nil
        courseMaterialsLoadingCourseID = nil
        courseMaterialsRead?.cancel(); courseMaterialsRead = nil
        courseMaterialsReadID = UUID()
    }

    private func requestCourseMaterialsRefresh() {
        // Refresh a known listing only; background sync never scans a page nobody opened.
        guard !isTerminating, courseMaterialsRepository != nil, let courseID = courseMaterialsCourseID else { return }
        let identity = courseMaterialsIdentity
        Task { [weak self] in
            guard let self, !self.isTerminating, self.courseMaterialsIdentity == identity,
                  self.courseMaterialsCourseID == courseID else { return }
            await self.refreshCourseMaterials(courseID: courseID)
        }
    }

    /// One visible action at a time; the Core owns the wait and every point-of-action check.
    /// Cancellation is forwarded to the worker rather than merely hiding its eventual result.
    func performCourseMaterials(_ command: CourseMaterialsCommand, identity: UUID, courseID: Int64? = nil) async {
        guard courseMaterialsIdentity == identity, !courseMaterialsBusy, !Task.isCancelled,
              let repository = materialsRepository() else { return }
        var affectedCourse = courseID ?? courseMaterialsCourseID
        if case .undo(let record) = command {
            guard let last = materialsHistory.last, last.record == record else { return }
            affectedCourse = last.course ?? affectedCourse
        }
        courseMaterialsBusy = true; courseMaterialsProblem = nil; courseMaterialsReadFailed = false
        // Listings are about to change: a Home batch read that started before this must not
        // overwrite what the mutation's refresh publishes (see `refreshHomeCourseMaterials`).
        courseMaterialsRevision &+= 1
        if courseMaterialsLoadingCourseID == affectedCourse {
            courseMaterialsRead?.cancel()
            courseMaterialsReadID = UUID()
            courseMaterialsRead = nil
            courseMaterialsLoadingCourseID = nil
        }
        let worker = Task { try await repository.perform(command) }
        courseMaterialsWorker = worker
        defer {
            if courseMaterialsIdentity == identity {
                courseMaterialsWorker = nil; courseMaterialsBusy = false
                // A move, Undo or recovery may have moved an open conflict (#367), even if
                // leaving the page cancelled publication. Refresh Activity for this identity.
                refreshConflicts()
            }
        }
        do {
            let undo = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            #if DEBUG
            await beforeMaterialsPublicationForTesting?()
            #endif
            // Core has committed. Page cancellation must not discard the only Undo record;
            // account/root retirement still rejects results belonging to another identity.
            guard courseMaterialsIdentity == identity else { return }
            if case .undo = command { _ = materialsHistory.popLast() }
            if let undo { materialsHistory.append((undo, affectedCourse)) }
            if case .downloadAgain(let id) = command {
                materialsHistory.removeAll { entry in
                    if case .trash(let trash) = entry.record { return trash.remoteID == id }
                    return false
                }
            }
        } catch is CancellationError { return }
        catch {
            guard courseMaterialsIdentity == identity, !Task.isCancelled else { return }
            courseMaterialsProblem = CourseMaterialsFailure(error)
        }
        guard courseMaterialsIdentity == identity, !Task.isCancelled else { return }
        // Even a refused action may have settled a recovery journal before failing.
        guard let affectedCourse else { return }
        if affectedCourse == courseMaterialsCourseID {
            await refreshCourseMaterials(courseID: affectedCourse)
        } else {
            do {
                let listing = try await repository.listing(courseID: affectedCourse)
                guard courseMaterialsIdentity == identity, !Task.isCancelled else { return }
                courseMaterialsFiles[affectedCourse] = listing[affectedCourse] ?? []
                if courseMaterialsReadFailed { courseMaterialsProblem = nil; courseMaterialsReadFailed = false }
            } catch {
                guard courseMaterialsIdentity == identity, !Task.isCancelled else { return }
                courseMaterialsProblem = CourseMaterialsFailure(error)
                courseMaterialsReadFailed = true
            }
        }
    }

    /// A click on a file in Attività (`showInFinder` for the context menu's "Mostra nel Finder").
    /// The file is looked up by its remote id in the sync database now, not when the sync ran, so
    /// a file a later sync moved still opens. What is at that path is checked by `FileStore`,
    /// off the main actor and without following symbolic links; see `ActivityFilePolicy` for what
    /// opens and what is only shown in Finder.
    func openActivityItem(id: String, name: String, showInFinder: Bool) async {
        // Captured together before any await, so a folder change during the lookup can't apply
        // one folder's path to another.
        guard let database, let rootID, let rootURL else { report(.unavailable, for: id); return }
#if DEBUG
        await beforeActivityLookupForTesting?()
#endif
        let action: ActivityFileAction
        do {
            let trackedPath = try await database.baseline(rootID: rootID, remoteID: id)?.relativePath
            let fileState: OpenableFileState
            if let trackedPath {
                let store: FileStore
                do { store = try FileStore(root: rootURL) } catch {
                    guard self.rootID == rootID else { return }
                    report(.folderUnavailable, for: id)
                    return
                }
                fileState = try await store.openableFileState(trackedPath)
            } else {
                fileState = .missing
            }
            action = ActivityFilePolicy.action(trackedPath: trackedPath, root: rootURL, fileState: fileState)
        } catch {
            guard self.rootID == rootID else { return }
            report(.unavailable, for: id)
            return
        }
        guard self.rootID == rootID else { return }
        switch action {
        case .open(let url):
            activityItemProblems[id] = nil
            if showInFinder { fileOpener.reveal(url) } else { fileOpener.open(url) }
        case .reveal(let url):
            activityItemProblems[id] = nil
            fileOpener.reveal(url)
        case .missing:
            report(.missing, for: id)
        case .unreadable:
            report(.unreadable, for: id)
        }
    }

    /// Shows the problem on the row and announces it to VoiceOver on every click, including a
    /// repeated one on a row that already shows it (the row itself doesn't change then).
    private func report(_ problem: ActivityItemProblem, for id: String) {
        activityItemProblems[id] = problem
        guard let app = NSApp else { return }
        NSAccessibility.post(element: app, notification: .announcementRequested, userInfo: [.announcement: problem.message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// "Risparmio dati" at launch: the stored choice, off when never set, so every existing user
    /// keeps automatic sync downloading on any network until they turn it on.
    nonisolated static func storedDataSaverEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: dataSaverKey)
    }

    /// The "Risparmio dati" switch. Takes effect from the next automatic run: a run already going
    /// keeps the limits it started with. Turning it off drops a pause on screen at once, since
    /// nothing holds automatic sync back any more; the scheduler retries the deferred run.
    func setDataSaver(enabled: Bool) {
        guard engineHost.submit(.updateSettings([.dataSaver(enabled)])) == .ok else { return }
        dataSaverEnabled = enabled
        if !enabled { dataSaverPause = nil }
    }

    /// What the switch shows at launch: the stored choice, on when never set.
    nonisolated static func storedNotificationsEnabled(in defaults: UserDefaults) -> Bool {
        NotificationPolicy.isEnabled(storedValue: defaults.object(forKey: NotificationPolicy.enabledKey))
    }

    /// The "Notifiche" switch. Turning it on asks macOS for permission if it never asked; turning it
    /// off stops every notification before it reaches macOS, and never prompts (#64).
    func setNotifications(enabled: Bool) async {
        guard engineHost.submit(.updateSettings([.notificationsEnabled(enabled)])) == .ok else { return }
        notificationsEnabled = enabled
        // The coordinator reads the stored preference.
        await engineHost.settle()
        guard enabled else {
            // Forgotten, not kept: permission may change while off (no reads then), and a stale
            // "blocked" would flash under the switch when it is turned back on.
            notificationAuthorization = nil
            return
        }
        await requestNotificationPermissionIfNeeded()
    }

    /// Asks macOS once if notifications are on and it never asked (turning on the switch, a sync,
    /// or automatic sync), then shows its answer under the switch.
    func requestNotificationPermissionIfNeeded() async {
        await notificationCoordinator.requestAuthorizationIfNeeded()
        await refreshNotificationAuthorization()
    }

    /// Re-reads macOS's permission, e.g. after the user changed it in System Settings. Only while
    /// the switch is on: with it off BeepBar doesn't contact the notification center at all, and
    /// the footer that shows the permission is only shown when on. Published only on change, so
    /// each app activation doesn't redraw the window.
    func refreshNotificationAuthorization() async {
        guard notificationsEnabled else { return }
        let authorization = await notificationCoordinator.authorization()
        guard notificationsEnabled, authorization != notificationAuthorization else { return }
        notificationAuthorization = authorization
    }

    func setAutomaticSyncInterval(_ seconds: Int) {
        guard !isSyncActive, engineHost.submit(.updateSettings([.autoSyncInterval(seconds)])) == .ok else { return }
        automaticSyncInterval = Self.validatedAutomaticInterval(seconds)
        configureBackgroundScheduler()
    }

    func renameFolder(for course: RemoteCourseSummary, to newFolder: String) {
        guard rootURL != nil, rootAuthorization == .authorized, !recoveryBlocked, !isSyncActive, !isLoadingCourses,
              renamingCourseID == nil, !isShowingSavedCourseList else { return }
        switch engineHost.submit(.renameCourseFolder(id: course.id, name: newFolder)) {
        case .ok:
            courseRenameErrors[course.id] = nil
            renamingCourseID = course.id
        case .invalidArgument:
            courseRenameErrors[course.id] = tr("Nome cartella non valido.", "Invalid folder name.")
        default: break
        }
    }

    func clearRenameError(for course: RemoteCourseSummary) {
        guard courseRenameErrors[course.id] != nil else { return }
        engineHost.submit(.clearRenameError(id: course.id))
        courseRenameErrors[course.id] = nil
    }

    func synchronizeNow() {
        startManualSync(requestNotificationPermission: true)
    }

    /// «Sincronizza solo questo corso» (#365): the same manual run, with the one course as its only
    /// target. Nothing else is read, downloaded or reported; the other courses keep their state.
    func synchronizeCourse(_ courseID: Int64) {
        startManualSync(requestNotificationPermission: true, onlyCourseID: courseID)
    }

    /// Whether the course menu may offer a one-course sync: a manual run is possible and the
    /// course is one of the synced ones.
    func canSynchronizeCourse(_ courseID: Int64) -> Bool { canSynchronize && enabledCourseIDs.contains(courseID) }

    private func startManualSync(requestNotificationPermission: Bool, onlyCourseID: Int64? = nil) {
#if DEBUG
        if Self.isUIPreview {
            courses = Self.orderedForDisplay(courses, enabledCourseIDs: enabledCourseIDs)
            simulatePreviewSync()
            return
        }
#endif
        guard !recoveryBlocked else { setSyncState(.recoveryBlocked); return }
        guard activeOperationID == nil, !isLoadingCourses, !isSigningOut else { return }
        // A rename or a folder change runs in the engine, which the run must not overlap.
        guard renamingCourseID == nil else { setSyncState(.failed(.local(Self.busyFolderMessage))); return }
        // «Sincronizza ora» always downloads, on any network: nothing is paused any more.
        guard engineHost.submit(.startSync(onlyCourseID.map(SyncRunScope.course) ?? .all)) == .ok else { return }
        dataSaverPause = nil
        pruneExpiredCourseList()
        // Through the helper, not the coordinator directly: it also refreshes the Settings footer.
        if requestNotificationPermission { Task { await requestNotificationPermissionIfNeeded() } }
    }

    private nonisolated static let busyFolderMessage = BilingualText(
        "Un'altra operazione è in corso sulla cartella. Riprova tra poco.", "Another operation is running on the folder. Try again shortly.")

#if DEBUG
    /// `--ui-preview` only: a few seconds of fake progress so the sync UI (progress line,
    /// Annulla, menu bar detail, last-sync time) can be exercised without network or files.
    private func simulatePreviewSync() {
        guard activeOperationID == nil else { return }
        let previous = lastSyncSummary
        activeOperationID = UUID()
        setSyncState(.syncing)
        previewSyncTask = Task { [weak self] in
            guard let self else { return }
            let total = 40
            for completed in 1...total {
                try? await Task.sleep(for: .milliseconds(90))
                if Task.isCancelled { break }
                self.showProgress(SyncProgress(completed: completed, total: total, added: completed / 8, updated: completed / 20, preservedLocal: 0, unchanged: completed, conflicts: 0, failures: 0))
            }
            let cancelled = Task.isCancelled
            self.previewSyncTask = nil
            if cancelled, let previous {
                self.setSyncState(.synced(previous))
            } else {
                self.setSyncState(.synced(SyncCompletionSummary(completedAt: Date(), added: 5, updated: 2, unchanged: 93, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: previous?.perCourse ?? [])))
            }
            await Task.yield()
            self.activeOperationID = nil
        }
    }
#endif

    func cancelSynchronization() {
#if DEBUG
        if Self.isUIPreview { previewSyncTask?.cancel(); return }
#endif
        guard activeOperationID != nil else { return }
        engineHost.submit(.cancelSync)
    }

    /// Stops what must not outlive the app: the background scheduler and the engine, which cancels a
    /// running sync. The returned task is what the caller can wait for; `nil` when nothing is pending.
    ///
    /// Keep this cheap and synchronous. Both quit paths call it: `applicationShouldTerminate` for a
    /// quit from outside (Sparkle's installer, logout, the Dock), and `prepareForMenuQuit()` for
    /// "Esci". Anything returned here is something a quit waits for, so no file, WebKit, Keychain
    /// or network work, and never a task that is always present: a Recordings branch once saved
    /// its cookies here and made every quit wait (see `prepareForMenuQuit()` for why waiting is
    /// dangerous on the menu path).
    func prepareForTermination() -> Task<Void, Never>? {
        isTerminating = true
        backgroundScheduler?.invalidate()
        backgroundScheduler = nil
        scheduledInterval = nil
        if isSyncActive { setSyncState(.cancelling) }
        return engineHost.stop()
    }

    /// True once "Esci" has finished its shutdown work and is about to call `NSApp.terminate`.
    /// `applicationShouldTerminate` then answers `.terminateNow` without waiting again (see
    /// `terminationReply`). Lives here rather than on `AppDelegate` because `NSApp.delegate` is
    /// SwiftUI's adaptor proxy, not our delegate object.
    private(set) var menuQuitDrained = false
    private var menuQuitInProgress = false

    /// The shutdown work of "Esci", done *before* `NSApp.terminate` is called.
    ///
    /// Why not just call `NSApp.terminate(nil)` and let `applicationShouldTerminate` wait with
    /// `.terminateLater`, as a quit from outside does: the menu's quit runs inside a main-queue job
    /// (the `Task { @MainActor in … }` hop that `StatusItemController` must use, issue #30). When
    /// `terminate` is called from inside a main-queue job and the delegate answers
    /// `.terminateLater`, AppKit spins a nested run loop that never runs main-actor work, so the
    /// task it waits for, the 5-second fallback and every later menu action all stall, and BeepBar
    /// never quits. `DispatchQueue.main.async` hangs the same way; only `perform(_:afterDelay:)`
    /// escapes, and it is banned on that path (issue #30). Verified with `scripts/quit-probe`.
    ///
    /// So "Esci" winds the sync down first, here, while the main actor is free, waiting at most
    /// `timeout` as the outside path does, then sets `menuQuitDrained` so that `terminate` is
    /// answered `.terminateNow` with nothing left pending. Returns `false` when a quit is already
    /// on its way, so a second click on "Esci" does nothing.
    func prepareForMenuQuit(timeout: Duration = .seconds(5)) async -> Bool {
        guard !menuQuitInProgress else { return false }
        menuQuitInProgress = true
        if let syncTask = prepareForTermination() {
            BeepbarLog.lifecycle.notice("Menu quit waiting for active synchronization")
            await Self.wait(for: syncTask, atMost: timeout)
        }
        menuQuitDrained = true
        return true
    }

    /// The whole of "Esci", shared by the menu bar item and the window's account menu: wind the
    /// sync down first, then `terminate` only when nothing is left pending (`prepareForMenuQuit`).
    /// Both callers run it inside a `Task { @MainActor in … }` (the menu's is the issue #30 hop);
    /// a plain `NSApp.terminate` from either place can hang BeepBar for good, which is why the
    /// account menu must not call it directly. `terminate` is a seam for tests.
    func performMenuQuit(terminate: @MainActor () -> Void = { NSApp.terminate(nil) }) async {
        guard await prepareForMenuQuit() else { return }
        terminate()
    }

    /// What `applicationShouldTerminate` answers. After "Esci" has drained (`menuQuitDrained`) it
    /// is always `.terminateNow`, even if the sync outlived the timeout: answering `.terminateLater`
    /// on that path is exactly what hangs (`prepareForMenuQuit()`). A quit from outside waits for a
    /// sync still winding down; AppKit runs main-actor work while it waits on that path.
    nonisolated static func terminationReply(menuQuitDrained: Bool, hasPendingSync: Bool) -> NSApplication.TerminateReply {
        if menuQuitDrained { return .terminateNow }
        return hasPendingSync ? .terminateLater : .terminateNow
    }

    /// Waits until `task` finishes or `timeout` passes, whichever comes first. `task.value` ignores
    /// cancellation, so a task group would wait for the whole task; two unstructured tasks racing
    /// to resume one continuation stop at the first.
    nonisolated static func wait(for task: Task<Void, Never>, atMost timeout: Duration) async {
        let gate = FirstResume()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            gate.arm(continuation)
            Task { await task.value; gate.resume() }
            Task { try? await Task.sleep(for: timeout); gate.resume() }
        }
    }

    /// `wait(for:atMost:)` that also cancels its timer when `task` finishes first, so a follow-up
    /// that ends in seconds leaves no sleeping task behind for the rest of the hold (#187). Kept
    /// apart from `wait(for:atMost:)`, which the quit path uses and `scripts/quit-probe.sh` covers.
    /// It also ends when the waiting task is cancelled, without cancelling `task`: a dropped
    /// schedule gets its `completion` at once even when the follow-up keeps running (RB-001).
    nonisolated static func waitReleasingTimer(for task: Task<Void, Never>, atMost timeout: Duration) async {
        let gate = FirstResume()
        var timer: Task<Void, Never>?
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                gate.arm(continuation)
                // A cancellation before `arm` found nothing to resume: checked again once armed.
                if Task.isCancelled { gate.resume(); return }
                Task { await task.value; gate.resume() }
                timer = Task { try? await Task.sleep(for: timeout); gate.resume() }
            }
        } onCancel: { gate.resume() }
        timer?.cancel()
    }

    func refreshConflicts() {
        guard !isSyncActive else { return }
        reloadChoiceRecords()
    }

    /// The rows the views show, matched to the engine's choices by id. Read only over a folder the
    /// engine confirmed; a newer read or identity drops an older one.
    @discardableResult private func reloadChoiceRecords() -> Task<Void, Never>? {
        choiceRecordsTask?.cancel()
        guard rootAuthorization == .authorized, let database, let rootID else { return nil }
        let epoch = courseListEpoch
        let task = Task { [weak self] in
            guard let read = try? await PendingChoiceRecords.read(database, rootID: rootID) else { return }
            guard !Task.isCancelled, let self, self.courseListEpoch == epoch, self.rootID == rootID,
                  self.hasStoredCredential, self.rootAuthorization == .authorized else { return }
            if self.conflicts != read.conflicts { self.conflicts = read.conflicts }
            if self.remoteChanges != read.changes { self.remoteChanges = read.changes }
        }
        choiceRecordsTask = task
        return task
    }

    private func applyChoices(_ choices: ChoicesSnapshot) {
        if hasPendingModuleMoves != choices.hasPendingModuleMoves { hasPendingModuleMoves = choices.hasPendingModuleMoves }
        if conflictChoiceFeedback != choices.feedback { conflictChoiceFeedback = choices.feedback }
        reloadChoiceRecords()
    }

    func resolve(_ conflict: ConflictRecord, with resolution: ConflictResolution) {
        guard beginChoice(PendingChoice.conflictID(conflict.id), option: resolution.rawValue) else { return }
        resolvingConflictID = conflict.id
        finishChoice(resolution == .keepLocal
            ? BilingualText("Conflitto risolto: la modifica locale è stata mantenuta.", "Conflict resolved: the local change was kept.")
            : BilingualText("Conflitto risolto: la versione remota è stata installata.", "Conflict resolved: the remote version was installed."))
    }

    /// Carries out a choice about a file Moodle moved or removed; the engine checks the file again first.
    func resolve(_ change: RemoteChange, with action: RemoteChangeAction) {
        guard beginChoice(PendingChoice.changeID(change.id), option: action.rawValue) else { return }
        resolvingRemoteChangeID = change.id
        finishChoice(nil)
    }

    /// Only the option the user picked reaches the engine, as its index in the choice.
    private func beginChoice(_ id: String, option: String) -> Bool {
        guard resolvingConflictID == nil, resolvingRemoteChangeID == nil, !recoveryBlocked, !isSyncActive,
              let choice = engineHost.engine.snapshot().choices.items.first(where: { $0.id == id }),
              let index = choice.options.firstIndex(of: option),
              engineHost.submit(.resolveChoice(choiceID: id, option: index)) == .ok else { return false }
        conflictChoiceFeedback = nil
        return true
    }

    private func finishChoice(_ success: BilingualText?) {
        Task { [weak self] in
            guard let self else { return }
            await self.engineHost.settle()
            await self.engineHost.finishChoiceWork()
            self.resolvingConflictID = nil
            self.resolvingRemoteChangeID = nil
            if let success, self.engineHost.engine.snapshot().choices.feedback == nil { self.status = success.text }
            await self.reloadChoiceRecords()?.value
        }
    }

    func startLogin() {
        guard !isAuthenticating, !isVerifying, !organizeMoveInProgress, !isSigningOut else { return }
        authenticationFeedback = nil
        isAuthenticating = true; status = tr("Autenticazione \(selectedSite.displayName) in corso…", "Signing in to \(selectedSite.displayName)…")
#if DEBUG
        if testDefaults != nil { return }
#endif
        loginWindow = LoginWindowController(site: selectedSite) { [weak self] result, polimiCookies in _ = self?.completeLogin(result, polimiCookies: polimiCookies) }
        loginWindow?.showWindow(nil)
    }

    func selectUniversity(_ university: MoodleUniversity) {
        guard !hasStoredCredential, !isAuthenticating, !isVerifying, !organizeMoveInProgress else { return }
        selectSite(university == .polimi ? .polimi : MoodleSite.unipd[0])
    }

    func selectSite(_ site: MoodleSite) {
        // The engine refuses a change while it holds an account, which the controller can miss (a launch
        // with blocked recovery): refused here, before anything shown or saved is touched.
        guard !hasStoredCredential, !isAuthenticating, !isVerifying, !organizeMoveInProgress, !isSigningOut, site != selectedSite else { return }
        guard engineHost.engine.snapshot().account.state == .notConnected,
              engineHost.submit(.updateSettings([.moodleSite(site.id)])) == .ok else {
            // The picker goes back to the old university: say why.
            authenticationFeedback = Self.busyFolderMessage
            return
        }
        authenticationFeedback = nil
        resetCourseMaterials()
        clearSavedSyncResults()
        selectedSite = site
        apiClient = WeBeepAPIClient(policy: site.serverPolicy)
        downloader = RemoteDownloader(policy: site.serverPolicy)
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
    private func queueStatementCacheClear() {
        guard let database else { return }
        let previousWrite = scopeWriteTask
        scopeWriteTask = Task { await previousWrite?.value; await database.clearStatementCache() }
    }

    @discardableResult func validateConnection() -> Task<Void, Never>? {
        guard !Self.isUIPreview, !isVerifying, !isAuthenticating, !organizeMoveInProgress, !isSigningOut else { return nil }
        isVerifying = true; status = tr("Verifica connessione \(selectedSite.platformName) in corso…", "Checking the \(selectedSite.platformName) connection…")
        let account = engineAccountEpoch
        return Task { [weak self] in
            defer { self?.isVerifying = false }
            do {
                guard let self else { return }
                // A token that cannot be read or written back is reported here.
                _ = try await self.credentialVault.load()
                let check = await self.engineHost.verifyCredential()
                switch check {
                case .verified:
                    self.applyAccountInfo()
                    self.accountState = .connected
                    self.notificationCoordinator.clearFailure()
                    self.setSyncState(self.recoveryBlocked ? .recoveryBlocked : (self.rootURL == nil ? .needsFolder : .readyUnchecked))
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
                self?.setSyncState(.failed(.local(BilingualText("Non è stato possibile verificare la piattaforma. Riprova più tardi.", "The platform couldn't be verified. Try again later."))))
            }
        }
    }

    func loadCourses() {
        guard !Self.isUIPreview else { return }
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
    private func pruneExpiredCourseList() {
        guard !Self.isUIPreview else { return }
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
    private func retireAccount(keepingList: Bool = false) {
        courseListEpoch += 1
        clearTerminalRuns()
        // The account goes: its recordings follow-up, its last fetched enrollments and the last
        // follow-up's result go with it (memory only).
        cancelRecordingsFollowUp()
        lastRunCourses = []
        lastRecordingsOutcome = nil
        isPreparingCourseList = false
        courseListVisibilityDeferred = false
        if keepingList {
            applyCourseState()
        } else {
            courses = []
            courseListFreshness = .unknown
        }
    }

    private nonisolated static let onboardingCompletedKey = "io.github.tvaccari.beepbar.onboarding-completed.v1"
    private static let rootKey = "io.github.tvaccari.beepbar.root-path.v1"
    private static let rootIDKey = "io.github.tvaccari.beepbar.root-id.v1"
    private static let autoSyncKey = "io.github.tvaccari.beepbar.auto-sync.v1"
    private nonisolated static let autoSyncIntervalKey = "io.github.tvaccari.beepbar.auto-sync-interval.v1"
    private nonisolated static let dataSaverKey = "io.github.tvaccari.beepbar.data-saver.v1"
    private static let lastSuccessfulReconciliationKey = "io.github.tvaccari.beepbar.last-successful-reconciliation.v1."
    private static let lastSuccessfulSummaryKey = "io.github.tvaccari.beepbar.last-successful-summary.v1."
    private static let credentialExpiredKey = "io.github.tvaccari.beepbar.credential-expired.v1"
    private static let selectedSiteKey = "io.github.tvaccari.beepbar.moodle-site.v1"
    private nonisolated static let languageKey = "io.github.tvaccari.beepbar.language.v1"
    private static var isUIPreview: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-preview")
#else
        false
#endif
    }

    private static var isUIPreviewOnboarding: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-preview-onboarding")
#else
        false
#endif
    }

    /// Every persisted setting goes through this instead of `Self.defaults` directly:
    /// the raw `--ui-preview`/`--ui-preview-onboarding` binaries share the real app's bundle
    /// identifier (they're unsigned executables built from the same target), so writing straight
    /// to `.standard` during manual preview testing would silently overwrite the real installed
    /// app's settings (sync root, credentials-expired flag, etc). Preview runs get their own
    /// separate suite, wiped at launch except for the watchlist demo, which keeps choices
    /// so manual testing can verify restoration after relaunch.
    private static let defaults: UserDefaults = {
        guard isUIPreview || isUIPreviewOnboarding else {
            precondition(!InstalledData.isTestProcess, "A test must inject its own preferences")
            return .standard
        }
        let watchlistPreview = isUIPreview && ProcessInfo.processInfo.arguments.contains("--watchlist-preview")
        let suiteName = watchlistPreview ? "io.github.tvaccari.beepbar.preview.watchlist" : "io.github.tvaccari.beepbar.preview"
        let store = UserDefaults(suiteName: suiteName) ?? .standard
        if !watchlistPreview, let domain = store.persistentDomain(forName: suiteName) {
            for key in domain.keys { store.removeObject(forKey: key) }
        }
        return store
    }()

    private var operationDefaults: UserDefaults {
#if DEBUG
        if let testDefaults { return testDefaults }
#endif
        return Self.defaults
    }

    /// The launch write of the onboarding flag when a sync folder exists: only if it is not
    /// already true (#277). Takes `defaults` so a test counts the writes.
    nonisolated static func markOnboardingCompletedAtLaunch(in defaults: UserDefaults) {
        if !defaults.bool(forKey: onboardingCompletedKey) { defaults.set(true, forKey: onboardingCompletedKey) }
    }

    /// The two preferences every launch resolves (language, automatic-sync interval), written back
    /// only when the stored value differs: a launch that changes nothing writes nothing (#277,
    /// principle 4). They are still written when absent or invalid, so the first launch, a stored
    /// interval that fell outside `automaticIntervals` and a language resolved from the system all
    /// persist exactly as before. Takes `defaults` so a test counts the writes.
    nonisolated static func persistLaunchPreferences(language: AppLanguage, automaticInterval: Int, in defaults: UserDefaults) {
        if defaults.string(forKey: languageKey) != language.rawValue {
            defaults.set(language.rawValue, forKey: languageKey)
        }
        if defaults.object(forKey: autoSyncIntervalKey) as? Int != automaticInterval {
            defaults.set(automaticInterval, forKey: autoSyncIntervalKey)
        }
    }

    private static let automaticIntervals: Set<Int> = [1_800, 3_600, 7_200, 14_400, 28_800]

    private static func validatedAutomaticInterval(_ value: Int?) -> Int {
        guard let value, automaticIntervals.contains(value) else { return 28_800 }
        return value
    }

    private static func storedRootURL() -> URL? {
        guard let path = Self.defaults.string(forKey: rootKey), !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue ? url : nil
    }

    /// `polimiCookies` are the Polimi cookies the sign-in window's store held when the token
    /// arrived (empty for Unipd and when the window had none); they only become Recordings'
    /// session candidate once the token is validated and stored (#234), never before.
    @discardableResult private func completeLogin(_ result: Result<URL, LoginWindowError>, polimiCookies: [HTTPCookie] = []) -> Task<Void, Never>? {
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
            // The engine validates the token and stores it.
            let signedIn = await self.engineHost.signIn(callbackURL: callback)
            let account = self.engineHost.viewState
            guard signedIn, let userID = account.userID else {
                self.authenticationFeedback = account.authenticationFeedback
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
            if !kept { self.clearSavedSyncResults() }
            self.retireAccount(keepingList: true)
            self.siteInfo = siteInfo
            // After `siteInfo`, whose change runs the account-change cleanup in Recordings:
            // that cleanup drops a previous account's candidate, so the new one must come
            // after it or it would be discarded with the old (#234). Polimi only, with the
            // feature on; the controller is not created for anyone else.
            // A logout in this launch left Recordings off although the stored choice is still
            // on (the default): back on as at a normal start, with no window, before the offer.
            if self.selectedSite.university == .polimi, RecordingsController.isSwitchedOn(in: self.operationDefaults) {
                // Only an existing controller can be off from a logout; a new one reads the stored choice itself.
                self.recordingsIfCreated?.resumeIfSwitchedOn()
                // `siteInfo`'s seed ran while the feature was off.
                self.seedWatchSummariesIfNeeded()
            }
            if self.selectedSite.university == .polimi, !polimiCookies.isEmpty,
               RecordingsController.isSwitchedOn(in: self.operationDefaults) {
                self.recordings.offerSessionCandidate(polimiCookies, owner: siteInfo.userID)
            }
            self.hasStoredCredential = true
            self.accountState = .connected
            self.notificationCoordinator.clearFailure()
            self.setSyncState(self.recoveryBlocked ? .recoveryBlocked : (self.rootURL == nil ? .needsFolder : .readyUnchecked))
            self.configureBackgroundScheduler()
            self.loadCourses()
        }
    }

    private static func storedRootID() -> UUID? {
        Self.defaults.string(forKey: rootIDKey).flatMap(UUID.init(uuidString:))
    }

    /// Where the saved course list lives (#98): next to `sync.sqlite` for the installed app, and in
    /// a throwaway folder for the `--ui-preview` builds, which share the installed app's identity
    /// and must never read or replace its file. `nil` when Application Support can't be found:
    /// then nothing is saved or restored and the window simply waits for the network, as before.
    private static func courseListDirectory() -> URL? {
        guard !isUIPreview, !isUIPreviewOnboarding else {
            return FileManager.default.temporaryDirectory.appendingPathComponent("Beepbar-preview-course-list", isDirectory: true)
        }
        // Through `installedDatabaseDirectory(applicationSupport:)`, which `ProductNameTests` pins (#56).
        return try? installedDatabaseDirectory(applicationSupport: InstalledData.applicationSupport())
    }

    /// Where an installed BeepBar keeps `sync.sqlite`: the same Application Support folder as the
    /// token, under a name that must never change with the product's spelling (see
    /// `FileTokenStore.applicationSupportDirectoryName`).
    nonisolated static func installedDatabaseDirectory(applicationSupport: URL) -> URL {
        applicationSupport.appendingPathComponent(FileTokenStore.applicationSupportDirectoryName, isDirectory: true)
    }

    func folder(for course: RemoteCourseSummary) -> String {
        courseFolders[course.id] ?? defaultFolder(for: course)
    }

    func modulePathRules(for course: RemoteCourseSummary) async throws -> [ModulePathRuleRow] {
        await bootstrapTask?.value
        guard !recoveryBlocked, let rootURL, let rootID, let database else { throw ModulePathMigrationError.pendingRecovery }
        let token = try await credentialVault.load()
        let contents = try await apiClient.fetchContents(courseID: course.id, token: token)
        let migrator = ModulePathMigrator(rootID: rootID, database: database, fileStore: try FileStore(root: rootURL), gate: operationGate, apiClient: apiClient)
        return try await migrator.ruleRows(courseID: course.id, contents: contents)
    }

    func previewModulePath(for course: RemoteCourseSummary, moduleID: Int64, action: ModuleMoveAction, proposedFolder: String?) async throws -> ModuleMovePreview {
        await bootstrapTask?.value
        guard !recoveryBlocked, let rootURL, let rootID, let database else { throw ModulePathMigrationError.pendingRecovery }
        let token = try await credentialVault.load()
        let contents = try await apiClient.fetchContents(courseID: course.id, token: token)
        let migrator = ModulePathMigrator(rootID: rootID, database: database, fileStore: try FileStore(root: rootURL), gate: operationGate, apiClient: apiClient)
        return try await migrator.preview(courseID: course.id, moduleID: moduleID, courseFolder: folder(for: course), action: action, folder: proposedFolder, contents: contents)
    }

    func applyModulePath(_ preview: ModuleMovePreview, for course: RemoteCourseSummary) async throws {
        await bootstrapTask?.value
        guard !recoveryBlocked, let rootURL, let rootID, let database else { throw ModulePathMigrationError.pendingRecovery }
        let token = try await credentialVault.load()
        let migrator = ModulePathMigrator(rootID: rootID, database: database, fileStore: try FileStore(root: rootURL), gate: operationGate, apiClient: apiClient)
        do {
            try await migrator.apply(preview, courseFolder: folder(for: course), token: token)
        } catch {
            if (try? await database.hasPendingModuleMoves(rootID: rootID)) == true {
                hasPendingModuleMoves = true
                recoveryBlocked = true
                setSyncState(.recoveryBlocked)
            }
            throw error
        }
    }

    // MARK: Organize folders (slice 3g, issue #344)

    /// Identity-changing user actions refuse admission just as during sync. This flag is
    /// reserved on the main actor in the same turn as the last identity check, and held until
    /// Core finishes journal recovery, including its failure path. Never clear it on sign-out.
    /// Read by Settings so the account and folder controls are disabled rather than enabled
    /// and silently ignored while a move holds the reservation.
    var organizeMoveInProgress: Bool { organizeAdmissionID != nil }
    /// Identifies the admitted apply so a rejected concurrent caller cannot release its reservation.
    /// Published so the controls that read `organizeMoveInProgress` follow its transitions.
    @Published private(set) var organizeAdmissionID: UUID?
    private var organizeMoveWaiters: [CheckedContinuation<Void, Never>] = []

    /// Background identity cleanup waits asynchronously; it must not interrupt a journaled move.
    private func waitForOrganizeMove() async {
        while organizeMoveInProgress {
            await withCheckedContinuation { organizeMoveWaiters.append($0) }
        }
    }

    /// Releases the identity reservation only after Core has finished or left a recoverable journal.
    private func finishOrganizeMove() {
        organizeAdmissionID = nil
        let waiters = organizeMoveWaiters
        organizeMoveWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

#if DEBUG
    /// Deterministic suspension boundaries around journal admission, with no disk or actor blocking.
    var organizeBeforeJournalAdmissionForTesting: (@MainActor () async throws -> Void)?
    var organizeAfterJournalAdmissionForTesting: (@MainActor () async throws -> Void)?
    var organizeMoveWaiterCountForTesting: Int { organizeMoveWaiters.count }
    var organizeAfterJournalForTesting: (@MainActor () async throws -> Void)?
#endif

    /// Captured before detached construction; never opens a descriptor on the caller's actor.
    private var organizeStoreFactory: @Sendable (URL) throws -> FileStore = { try FileStore(root: $0) }

    /// Who an «Organizza le cartelle» result belongs to: the sync folder, the site and account
    /// signed in, the course and its folder. The flow captures it when it starts and compares it
    /// with the current one before showing results and admitting mutations. The generation also
    /// rejects leaving and returning to the same account, site or root while a preview is open.
    func organizeIdentity(courseID: Int64) -> OrganizeIdentity? {
        guard let course = courses.first(where: { $0.id == courseID }) else { return nil }
        return OrganizeIdentity(rootID: rootID, siteID: selectedSite.id, accountID: siteInfo?.userID, courseID: courseID, courseFolder: folder(for: course), generation: terminalIdentityGeneration)
    }

    /// The layout the course has on disk now, as `CourseLayoutOrganizer` last committed it
    /// (`sync_scopes.layout`, scoped to this sync folder). A course without a scope yet follows
    /// WeBeep, as the Core's default.
    func courseLayout(courseID: Int64) async -> CourseLayout {
        await bootstrapTask?.value
        guard let database, let rootID else { return .webeep }
        return ((try? await database.scope(rootID: rootID, courseID: courseID))?.layout) ?? .webeep
    }

    /// Rechecks the preview's admission identity after suspension and under the mutation gate.
    func validateOrganizeIdentity(_ identity: OrganizeIdentity) throws {
        try Task.checkCancellation()
        guard !recoveryBlocked else { throw ModulePathMigrationError.pendingRecovery }
        guard !isAuthenticating, !isVerifying else { throw ModulePathMigrationError.planChanged }
        guard organizeIdentity(courseID: identity.courseID) == identity else {
            throw ModulePathMigrationError.planChanged
        }
    }

    /// Reads fresh Moodle contents for opening the sheet and rebuilding a changed preview.
    func organizeContents(courseID: Int64) async throws -> RemoteCourseContents {
        guard let identity = organizeIdentity(courseID: courseID) else { throw ModulePathMigrationError.planChanged }
        await bootstrapTask?.value
        try validateOrganizeIdentity(identity)
        let token = try await credentialVault.load()
        try validateOrganizeIdentity(identity)
        let contents = try await apiClient.fetchContents(courseID: courseID, token: token)
        try validateOrganizeIdentity(identity)
        return contents
    }

    /// Descriptor opening belongs off the main actor as well as the organizer's later work.
    /// Captured inputs prevent detached construction from consulting a newer account or root.
    nonisolated static func makeCourseOrganizer(rootID: UUID, rootURL: URL, database: SyncDatabase,
        gate: RootOperationGate, apiClient: WeBeepAPIClient,
        makeStore: @escaping @Sendable (URL) throws -> FileStore = { try FileStore(root: $0) }
    ) async throws -> CourseLayoutOrganizer {
        try await Task.detached {
            CourseLayoutOrganizer(rootID: rootID, database: database, fileStore: try makeStore(rootURL), gate: gate, apiClient: apiClient)
        }.value
    }

    /// Computes a preview using the sync's gate; no descriptor is opened on the main actor.
    func previewCourseLayout(courseID: Int64, to layout: CourseLayout, contents: RemoteCourseContents, moveEditedFiles: Bool) async throws -> CourseLayoutPreview {
        guard let identity = organizeIdentity(courseID: courseID) else { throw ModulePathMigrationError.planChanged }
        await bootstrapTask?.value
        try validateOrganizeIdentity(identity)
        guard let rootURL, let rootID, let database else { throw ModulePathMigrationError.pendingRecovery }
        let organizer = try await Self.makeCourseOrganizer(rootID: rootID, rootURL: rootURL, database: database, gate: operationGate, apiClient: apiClient, makeStore: organizeStoreFactory)
        try validateOrganizeIdentity(identity)
        let preview = try await organizer.preview(courseID: courseID, courseFolder: identity.courseFolder, to: layout, contents: contents, moveEditedFiles: moveEditedFiles,
            validate: { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.validateOrganizeIdentity(identity)
            })
        try validateOrganizeIdentity(identity)
        return preview
    }

    /// Applies only the identity confirmed by the sheet. Checks repeat after credential loading,
    /// construction, gate admission and remote revalidation, before the Core writes its journal.
    func applyCourseLayout(_ preview: CourseLayoutPreview, identity: OrganizeIdentity, progress: (@Sendable (Int, Int) -> Void)? = nil) async throws {
        guard identity.courseID == preview.courseID, identity.rootID == preview.rootID else { throw ModulePathMigrationError.planChanged }
        await bootstrapTask?.value
        try validateOrganizeIdentity(identity)
        guard let rootURL, let rootID, let database else { throw ModulePathMigrationError.pendingRecovery }
        let token = try await credentialVault.load()
        try validateOrganizeIdentity(identity)
        let organizer = try await Self.makeCourseOrganizer(rootID: rootID, rootURL: rootURL, database: database, gate: operationGate, apiClient: apiClient, makeStore: organizeStoreFactory)
        try validateOrganizeIdentity(identity)
        // Only this apply can acquire admission: other applies are still behind the root gate.
        // Its defer must not release another operation's reservation if it fails validation.
        let admissionID = UUID()
        defer {
            if organizeAdmissionID == admissionID {
                finishOrganizeMove()
            }
        }
        try await organizer.apply(preview, courseFolder: identity.courseFolder, token: token,
            validate: { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.validateOrganizeIdentity(identity)
            }, journal: { [self] move in
                try await self.journalOrganizeMove(move, identity: identity, admissionID: admissionID, database: database)
            }, progress: progress)
    }

    /// Last validation and reservation share a main-actor turn with sign-out/site/root/login
    /// admission (#344). SQLite and recovery remain off the main actor; identity writers are
    /// refused or suspended until the caller releases the reservation after Core returns.
    private func journalOrganizeMove(_ move: PendingLayoutMove, identity: OrganizeIdentity, admissionID: UUID, database: SyncDatabase) async throws {
#if DEBUG
        try await organizeBeforeJournalAdmissionForTesting?()
#endif
        try validateOrganizeIdentity(identity)
        guard !organizeMoveInProgress else { throw ModulePathMigrationError.planChanged }
        organizeAdmissionID = admissionID
#if DEBUG
        try await organizeAfterJournalAdmissionForTesting?()
#endif
        try await database.beginLayoutMove(move)
#if DEBUG
        try await organizeAfterJournalForTesting?()
#endif
    }

    // MARK: Course colours (slice 3g, the course menu's «Colore»)

    /// Bumped after the student picks a colour, so the sidebar and the tiles redraw.
    @Published private(set) var courseColorRevision = 0
    /// The stored choices of `courseColorScope`, read once per scope instead of on every body.
    private var courseColorCache: (scope: CourseColorScope, preferences: CourseColorPreferences)?

    /// Colours belong to one account on one site (`CourseColorStore`): nil while nobody is
    /// signed in, so no choice can be read for, or written to, the wrong account.
    var courseColorScope: CourseColorScope? {
        siteInfo.map { CourseColorScope(siteID: selectedSite.id, accountID: $0.userID) }
    }

    /// The palette index the student chose for each of `courseIDs` (courses without a choice
    /// are absent and keep their automatic colour).
    func chosenCourseHues(for courseIDs: [Int64]) -> [Int64: Int] {
        guard let scope = courseColorScope else { return [:] }
        if courseColorCache?.scope != scope {
            courseColorCache = (scope, CourseColorStore(defaults: operationDefaults).load(scope))
        }
        return courseColorCache?.preferences.chosen(for: courseIDs) ?? [:]
    }

    /// «Colore» in the course menu. Writes only when the choice changes (`CourseColorStore`).
    func chooseCourseColor(_ paletteIndex: Int, for courseID: Int64) {
        guard courseColorScope != nil,
              engineHost.submit(.setCourseColor(id: courseID, hue: paletteIndex)) == .ok else { return }
        redrawCourseColors()
    }

    /// The engine writes the choice; what is shown is read again once it has.
    private func redrawCourseColors() {
        Task { [weak self] in
            await self?.engineHost.settle()
            self?.courseColorCache = nil
            self?.courseColorRevision += 1
        }
    }

    /// The colour every course of `courseIDs` shows (chosen, else its automatic one), for Settings ›
    /// Aspetto's per-course list. Reading may record the automatic colour of a course seen for the first time.
    func resolvedCourseHues(for courseIDs: [Int64]) -> [Int64: Int] {
        guard let scope = courseColorScope else { return [:] }
        return CourseColorStore(defaults: operationDefaults).resolve(courseIDs: courseIDs, in: scope)
    }

    /// «Ripristina i colori della palette»: every selected course goes back to its automatic colour.
    func resetCourseColors(for courseIDs: [Int64]) {
        guard courseColorScope != nil, !courseIDs.isEmpty, engineHost.submit(.resetCourseColors) == .ok else { return }
        redrawCourseColors()
    }

#if DEBUG
    /// Tests only: the gate every root operation of this controller takes, to prove that
    /// Organize waits for the sync's lease on the very same instance (issue #344).
    var operationGateForTesting: RootOperationGate { operationGate }
#endif

    func deleteUnavailableModuleRule(for course: RemoteCourseSummary, moduleID: Int64) async throws {
        await bootstrapTask?.value
        guard !recoveryBlocked, let rootURL, let rootID, let database else { throw ModulePathMigrationError.pendingRecovery }
        let token = try await credentialVault.load()
        let migrator = ModulePathMigrator(rootID: rootID, database: database, fileStore: try FileStore(root: rootURL), gate: operationGate, apiClient: apiClient)
        do {
            try await migrator.deleteUnavailableRule(courseID: course.id, moduleID: moduleID, token: token)
        } catch {
            if (try? await database.hasPendingModuleMoves(rootID: rootID)) == true {
                hasPendingModuleMoves = true
                recoveryBlocked = true
                setSyncState(.recoveryBlocked)
            }
            throw error
        }
    }

    private func defaultFolder(for course: RemoteCourseSummary) -> String {
        defaultCourseFolders[course.id] ?? LocalPathPolicy.defaultCourseFolder(course.displayName)
    }

    nonisolated static func orderedForDisplay(_ courses: [RemoteCourseSummary], enabledCourseIDs: Set<Int64>) -> [RemoteCourseSummary] {
        courses.sorted { lhs, rhs in
            let lhsEnabled = enabledCourseIDs.contains(lhs.id)
            let rhsEnabled = enabledCourseIDs.contains(rhs.id)
            if lhsEnabled != rhsEnabled { return lhsEnabled }
            let comparison = lhs.displayName.localizedStandardCompare(rhs.displayName)
            return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
        }
    }

    /// Pure and independently testable: a distinct default folder for each course. Courses whose
    /// short folder collides fall back to their full name; courses that still collide (identical
    /// names, e.g. two "Tesi di laurea") also get their Moodle ID, then a counter if even that
    /// name is taken by a folder saved for another course. A collision is with another
    /// course's default or with a folder already `saved` for another course (a user may have
    /// renamed one onto a name another course would get). Every result must differ on disk: a
    /// scope's folder is unique per root, so two courses sharing one left the second impossible
    /// to enable, forever (ultrareview finding).
    nonisolated static func defaultFolders(for courses: [RemoteCourseSummary], saved: [Int64: String] = [:]) -> [Int64: String] {
        let uniqueCourses = Dictionary(courses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let savedOwners = Dictionary(grouping: saved.keys, by: { PathKey.of(saved[$0]!) }).mapValues(Set.init)
        // Each course climbs these levels only while its folder collides with another course's.
        func candidate(_ course: RemoteCourseSummary, level: Int) -> String {
            switch level {
            case 0: LocalPathPolicy.defaultCourseFolder(course.displayName)
            case 1: LocalPathPolicy.courseFolderSlug(course.displayName)
            case 2: LocalPathPolicy.courseFolder(LocalPathPolicy.courseFolderSlug(course.displayName), disambiguatedBy: course.id)
            default: LocalPathPolicy.courseFolder(LocalPathPolicy.courseFolder(LocalPathPolicy.courseFolderSlug(course.displayName), disambiguatedBy: course.id), disambiguatedBy: Int64(level - 1))
            }
        }
        // From level 2 on, a course's candidates all differ from one another, and it climbs only
        // when a folder saved for another course takes its name or when it loses the tie-break
        // between two ID-carrying names below. The bound leaves room for both: one level per
        // saved folder and one per course, past which one of its candidates must be free.
        let maximumLevel = 3 + saved.count + uniqueCourses.count
        var levels = uniqueCourses.mapValues { _ in 0 }
        while true {
            let folders = Dictionary(uniqueKeysWithValues: levels.map { id, level in (id, candidate(uniqueCourses[id]!, level: level)) })
            let groups = Dictionary(grouping: folders.keys, by: { PathKey.of(folders[$0]!) })
            let colliding = folders.keys.filter { id in
                let key = PathKey.of(folders[id]!)
                if !(savedOwners[key] ?? []).subtracting([id]).isEmpty { return true }
                let group = groups[key]!
                guard group.count > 1 else { return false }
                // A course already carrying its ID keeps its name against a name-derived one,
                // which moves aside. Between two ID-carrying names (only possible through the
                // counter, e.g. "a-5" + counter 2 against a course called "A 5" with ID 2) the
                // lowest ID keeps it, so every pass still makes progress.
                if levels[id]! < 2 { return true }
                let named = group.filter { levels[$0]! < 2 }
                return named.isEmpty && id != group.min()!
            }.filter { levels[$0]! < maximumLevel }
            // Terminates: every pass raises at least one level, and levels stop at `maximumLevel`.
            guard !colliding.isEmpty else { return folders }
            for id in colliding { levels[id]! += 1 }
        }
    }

    /// Registers what the engine's schedule wants. The system scheduler only says when to tick:
    /// low power, a busy folder and Data Saver are the engine's rules.
    private func configureBackgroundScheduler() {
        let schedule = engineHost.engine.snapshot().sync.schedule
        let interval = schedule.isWanted && !isTerminating ? schedule.intervalSeconds : nil
        guard interval != scheduledInterval else { return }
        backgroundScheduler?.invalidate()
        backgroundScheduler = nil
        // Invalidating the scheduler does not stop a callback already running (#188). Its
        // follow-up stops too, unless "Sincronizza ora" relies on it (RB-001).
        schedulerCallbackTask?.cancel()
        schedulerCallbackTask = nil
        scheduledInterval = interval
        schedulerRegistrationGeneration += 1
        guard let interval else {
            BeepbarLog.scheduler.notice("Scheduler disabled")
            return
        }
#if DEBUG
        guard registersBackgroundActivity else { return }
#endif
        BeepbarLog.scheduler.notice("Scheduler configured intervalSeconds=\(interval, privacy: .public)")
        let registrationGeneration = schedulerRegistrationGeneration
        let scheduler = scheduleBackgroundActivity(TimeInterval(interval)) { [weak self] completion in
            Task { @MainActor [weak self] in
                guard let self, self.schedulerRegistrationGeneration == registrationGeneration,
                      self.backgroundScheduler != nil else {
                    completion(.finished)
                    return
                }
                BeepbarLog.scheduler.notice("Scheduler callback started")
                let trace = PerformanceTrace.shared.begin("scheduler.callback", category: .scheduler)
                defer { PerformanceTrace.shared.end("scheduler.callback", category: .scheduler, state: trace) }
                // A task of its own, so `configureBackgroundScheduler` can cancel it (#188).
                let run = Task { @MainActor [weak self] in await self?.runAutomaticSync() ?? .finished }
                self.schedulerCallbackTask = run
                let outcome = await run.value
                if self.schedulerCallbackTask == run { self.schedulerCallbackTask = nil }
                BeepbarLog.scheduler.notice("Scheduler callback completed outcome=\(outcome.diagnosticName, privacy: .public)")
                completion(outcome.schedulerResult)
            }
        }
        backgroundScheduler = scheduler
    }

    /// One scheduler callback: the tick, the run it may start and the recordings follow-up that the
    /// system activity covers too.
    private func runAutomaticSync() async -> AutomaticSyncOutcome {
        let lowPowerMode = automaticSyncEnvironment.isLowPowerModeEnabled()
        let floor = lastRunEndGeneration
        let before = engineHost.engine.snapshot().sync.activeOperationID
        schedulerAwaitsRun = true
        defer { schedulerAwaitsRun = false }
        guard engineHost.submit(.hostTick) == .ok else { return .finished }
        await engineHost.settle()
        if let started = engineHost.engine.snapshot().sync.activeOperationID, started != before {
            await engineHost.finishRun(started)
        }
        let sync = engineHost.engine.snapshot().sync
        let ended = sync.recentRuns.last { $0.generation > floor && $0.trigger == .automatic }
        let end = ended.map { Self.materialsEnd($0.outcome) }
            ?? Self.skippedRunEnd(schedule: sync.schedule, lowPowerMode: lowPowerMode)
        let outcome: AutomaticSyncOutcome = Task.isCancelled || end == .cancelled ? .cancelled
            : sync.schedule.retryPending ? .deferred : .finished
        // After the run and before the scheduler's `completion`: the system activity that ran the
        // materials covers the recordings listings too. Held at most `followUpActivityHold`, so
        // `completion` is always called and the next automatic run always scheduled (#187).
        // The system asks background work to yield (heavy use, thermal or battery pressure): the
        // materials are done, and the recordings refresh waits for the next run instead of
        // starting now (#188). Read once, here, where nothing is under way: polling it during the
        // follow-up would need a timer of our own.
        // No suspension point (`await`) may come between this `shouldDefer()` call and entering the
        // hold below: `RecordingsSyncFollowUpTests.droppingTheScheduleKeepsAManualRefreshTheAutomaticRunJoined`
        // takes the call as the signal that the automatic run has already merged into the manual
        // refresh. With an `await` in between, that test would pass even without the merge (#243).
        let systemAsksToDefer = ended != nil && (backgroundScheduler?.shouldDefer() ?? false)
        if systemAsksToDefer { BeepbarLog.sync.notice("Recordings follow-up skipped reason=scheduler-defer") }
        if let followUp = startRecordingsFollowUp(after: ended != nil && (Task.isCancelled || systemAsksToDefer) ? .cancelled : end, trigger: .automatic) {
            let hold = followUpActivityHold
            // Read in the same turn that returned `followUp`, so it is that follow-up's.
            let reliance = recordingsFollowUpReliance
            // The schedule dropped (#188) ends the hold at once, and stops the refresh only when
            // no "Sincronizza ora" relies on it: this run may have merged into a manual refresh,
            // or a manual sync into this one, and the user's refresh must not stop with the
            // schedule (RB-001). The handler is synchronous and off the main actor, hence the lock.
            await withTaskCancellationHandler {
                await Self.waitReleasingTimer(for: followUp, atMost: hold)
            } onCancel: { if !reliance.servesManualSync { followUp.cancel() } }
        }
        return outcome
    }

    /// Why a tick started no run, from the schedule it left behind.
    nonisolated static func skippedRunEnd(schedule: ScheduleSnapshot, lowPowerMode: Bool) -> MaterialsRunEnd {
        guard schedule.isWanted else { return .scheduleChanged }
        if let pause = schedule.pause { return .notRun(.pause(dataSaverPause(pause))) }
        if schedule.retryPending { return .notRun(lowPowerMode ? .deferForLowPowerMode : .deferWhileBusy) }
        return .notRun(.skipUnconfigured)
    }

    /// A metered network does not happen on a Mac; it reads as a hotspot.
    nonisolated static func dataSaverPause(_ pause: SchedulePause) -> DataSaverPause {
        switch pause {
        case .dataSaver(let pause): pause
        case .metered: .hotspot
        }
    }

    nonisolated static func materialsEnd(_ outcome: RunOutcome) -> MaterialsRunEnd {
        switch outcome {
        case .completed(let conflicts, let failures): .completed(conflicts: conflicts, failures: failures)
        case .pendingChoicesUnreadable: .pendingChoicesUnreadable
        case .cancelled: .cancelled
        case .serviceFailure(let failure): .serviceFailure(failure)
        case .localFailure: .localFailure
        case .unconfigured: .unconfigured
        case .credentialUnavailable: .credentialUnavailable
        case .pausedMidRun(let pause): .pausedMidRun(dataSaverPause(pause))
        case .deferredWhileBusy: .deferredWhileBusy
        }
    }

    // MARK: The engine's sync model

    private func applySync(_ sync: SyncStatusSnapshot) {
        let old = engineSync
        engineSync = sync
        if let started = sync.activeOperationID, started != activeOperationID {
            stateBeforeSync = syncState
            progressStore.clear()
            activeOperationID = started
        }
        if let progress = sync.progress, progress != progressStore.progress { showProgress(progress) }
        // The phase before the run is cleared: the icon reads a new result under the running one.
        if sync.phase != old.phase { publishSyncState(sync.phase) }
        if sync.activeOperationID == nil, activeOperationID != nil {
            activeOperationID = nil
            runFinished()
        }
        let pause = sync.schedule.pause.map(Self.dataSaverPause)
        if pause != dataSaverPause { dataSaverPause = pause }
        if panelNextAttempt != sync.nextAutomaticRun {
            panelNextAttempt = sync.nextAutomaticRun
            refreshMenuBarSnapshot()
        }
        if sync.schedule != old.schedule { configureBackgroundScheduler() }
        recordRunEnds(sync.recentRuns)
    }

    /// What waited for the run: the course pages' rows and a course list asked for meanwhile.
    private func runFinished() {
        stateBeforeSync = nil
        // Quitting: nothing new starts on the way out (no Keychain or network work, #168).
        guard !isTerminating else { return }
        requestCourseMaterialsRefresh()
        // A window that opened during the run (#98): the engine hears of it now.
        if courseListVisibilityDeferred, isWindowOpen {
            let generation = windowGeneration
            let task = Task { [weak self] () -> Void in await self?.showCourseList(generation: generation) }
#if DEBUG
            courseLoadTaskForTesting = task
#else
            _ = task
#endif
        } else if isPreparingCourseList {
            loadCourses()
        }
    }

    private func showProgress(_ progress: SyncProgress) {
        progressStore.show(progress)
        refreshMenuBarSnapshot()
    }

    /// One entry per run that ended, each with its own summary (#412), and its recordings follow-up.
    private func recordRunEnds(_ runs: [RunEnd]) {
        for run in runs where run.generation > lastRunEndGeneration {
            lastRunEndGeneration = run.generation
            let end = Self.materialsEnd(run.outcome)
            if accountState == .connected, rootID != nil {
                terminalRuns.append(TerminalRun(id: run.operationID, end: end, summary: run.summary, pendingChoiceCount: run.pendingChoiceCount))
                if terminalRuns.count > 32 { terminalRuns.removeFirst() }
            }
            if case .completed = run.outcome {
                courseMaterialsUpdates = engineSync.excludedUpdates
                let ordered = Self.orderedForDisplay(courses, enabledCourseIDs: enabledCourseIDs)
                if courses != ordered { courses = ordered }
            }
            BeepbarLog.sync.notice("Synchronization ended automatic=\(run.trigger == .automatic, privacy: .public)")
            // Kept for the menu's recordings lines and the follow-up's keys in a launch where the
            // window never loaded `courses`: no extra WeBeep request.
            if run.trigger == .automatic, engineHost.viewState.courseListFreshness == .current,
               lastRunCourses != engineHost.viewState.courses {
                lastRunCourses = engineHost.viewState.courses
            }
            if run.trigger == .manual {
                startRecordingsFollowUp(after: end, trigger: .manual)
            } else if !schedulerAwaitsRun {
                startRecordingsFollowUp(after: end, trigger: .automatic)
            }
            // A run refuses the acknowledgement of an excluded update: asked again now.
            deliverNotifications()
        }
    }

    // MARK: Notifications

    /// Shows what the engine queued, in order, then acknowledges what was handled. An excluded-update
    /// item macOS did not show stays queued, as does what follows it (#410).
    private func deliverNotifications() {
        guard notificationDelivery == nil else { return }
        notificationDelivery = Task { [weak self] in
            defer { self?.notificationDelivery = nil }
            while let self, !self.isTerminating,
                  let item = self.engineHost.engine.snapshot().notifications.items.first(where: { $0.id > self.attemptedNotificationID }) {
                self.attemptedNotificationID = item.id
                let shown = await self.notificationCoordinator.deliver(item)
                if !shown, item.kind == .excludedUpdates {
                    self.unshownExcludedID = min(self.unshownExcludedID ?? item.id, item.id)
                }
            }
            guard let self else { return }
            let through = self.unshownExcludedID.map { $0 - 1 } ?? self.attemptedNotificationID
            if self.engineHost.engine.snapshot().notifications.items.contains(where: { $0.id <= through }) {
                self.engineHost.submit(.acknowledgeNotifications(upToID: through))
            }
        }
    }

    /// The course's banner of excluded updates is on screen (#410).
    func acknowledgeShownExcludedUpdates(courseID: Int64) {
        let shown = courseMaterialsUpdates.filter { $0.courseID == courseID }
        guard !shown.isEmpty else { return }
        engineHost.submit(.acknowledgeExcludedUpdates(shown))
    }

    /// The mapping table of `RecordingsMaterialsOutcome`, as one pure function. nil means nothing
    /// ended for the operation: no follow-up, not even a skipping one.
    nonisolated static func recordingsOutcome(for end: MaterialsRunEnd) -> RecordingsMaterialsOutcome? {
        switch end {
        case .completed(let conflicts, let failures):
            if conflicts > 0 { return .conflicts }
            return failures > 0 ? .partial : .synced
        case .pendingChoicesUnreadable, .localFailure: return .localFailure
        case .cancelled, .scheduleChanged: return .cancelled
        case .serviceFailure(let failure): return .failed(failure)
        case .pausedMidRun(let pause): return .pausedByDataSaver(pause)
        case .notRun(let decision): return .notRun(decision)
        case .unconfigured: return .notRun(.skipUnconfigured)
        case .deferredWhileBusy: return .notRun(.deferWhileBusy)
        case .credentialUnavailable: return .accountUnavailable
        case .superseded: return nil
        }
    }

    /// The Recman keys the follow-up refreshes: the selected courses, deduplicated. A manual sync
    /// has loaded `courses` by now; an automatic one uses what its refresh returned
    /// (`lastRunCourses`), so no extra WeBeep request is made.
    private func recordingsSyncKeys(trigger: RecordingsSyncTrigger) -> Set<RecmanCourseKey> {
        let source = trigger == .manual ? courses : lastRunCourses
        return Set(RecordingsPresentation.syncedCourses(source, enabledIDs: enabledCourseIDs).compactMap { RecmanCourseKey(course: $0) })
    }

    /// The gate's inputs, read without creating `RecordingsController`: with no controller the
    /// switch is read from defaults and access can only be `.ready` (a missing session is found
    /// by the refresh itself, never here).
    private func recordingsSyncDecision(after outcome: RecordingsMaterialsOutcome, trigger: RecordingsSyncTrigger, network: NetworkPathConditions?) -> (RecordingsSyncDecision, Set<RecmanCourseKey>) {
        let switchedOn = recordingsStorage?.isEnabled ?? RecordingsController.isSwitchedOn(in: operationDefaults)
        let access: RecordingsSyncAccess
        switch recordingsStorage?.access {
        case nil, .ready?: access = switchedOn ? .ready : .off
        case .off?: access = .off
        case .signingIn?: access = .signingIn
        case .needsSignIn?: access = .needsSignIn
        }
        // The keys are only computed when the cheap standing reasons don't already skip.
        let keys = switchedOn && selectedSite.university == .polimi ? recordingsSyncKeys(trigger: trigger) : []
        let decision = RecordingsSyncPolicy.decision(switchedOn: switchedOn, university: selectedSite.university, ownerKnown: recordingsOwnerUserID != nil, courseKeys: keys, outcome: outcome, trigger: trigger, dataSaverEnabled: dataSaverEnabled, currentNetwork: network, access: access)
        return (decision, keys)
    }

    /// Starts the Recordings listings refresh that follows a materials run, or nothing when the
    /// gate skips it (silently: a skip is never a failure). Returns the running task (new, or the
    /// one it merges into), nil when skipped.
    ///
    /// Never calls `setSyncState`, never touches `activeOperationID`, never notifies a failure and
    /// is not returned by `prepareForTermination`: the materials result stays what the menu and
    /// Home show, and a quit never waits for WebKit (AGENTS.md, quit path). The decision is taken
    /// twice: now without the network (cheap skips, and the merge), and again inside the task right
    /// before the refresh, for an automatic run with Data Saver on with the network read then,
    /// since the Mac may have moved to a hotspot during the run. Merge: a refresh already running
    /// serves this request too (a manual request does not upgrade a running automatic one to
    /// `force`; the next manual sync will).
    @discardableResult
    private func startRecordingsFollowUp(after end: MaterialsRunEnd, trigger: RecordingsSyncTrigger) -> Task<Void, Never>? {
        // A run that ends while the app quits (a quit from outside waits for `syncTask`, which can
        // still finish successfully) must not start WebKit listings on the way out.
        guard !isTerminating else { return nil }
        guard let materials = Self.recordingsOutcome(for: end) else { return nil }
        let early = recordingsSyncDecision(after: materials, trigger: trigger, network: nil).0
        guard case .refresh = early else {
            // The skip because the Polimi session is already expired is the common ending of #295:
            // announce it (once per expiry), with no refresh task and nothing to merge into.
            if case .skip(.needsSignIn) = early, RecordingsSessionExpiryNotice.allowsSkipAnnouncement(after: materials),
               RecordingsSessionExpiryNotice.shouldNotify(for: .skipped(.needsSignIn), record: RecordingsController.expiryNotice(in: operationDefaults), owner: recordingsOwnerUserID, notificationsEnabled: true) {
                // Only when the record says it could notify: no task otherwise (principle 3).
                announceRecordingsSessionExpiry(.skipped(.needsSignIn))
            }
            return nil
        }
        // A follow-up the dropped schedule already cancelled can still be unwinding (a refresh
        // that ignores cancellation for a while): merging into it would leave this request with no
        // refresh at all, so it counts as absent. The old task's `defer` compares ids, so it
        // clears only itself (RB-104 of #225).
        if let recordingsFollowUp, !recordingsFollowUp.isCancelled {
            if trigger == .manual { recordingsFollowUpReliance.markManual() }
            return recordingsFollowUp
        }
        let generation = recordingsFollowUpGeneration
        let id = UUID()
        recordingsFollowUpID = id
        recordingsFollowUpReliance = FollowUpReliance()
        if trigger == .manual { recordingsFollowUpReliance.markManual() }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.recordingsFollowUpID == id { self.recordingsFollowUp = nil; self.recordingsFollowUpID = nil } }
            // Only an automatic run with Data Saver on cares about the network now; a nil network
            // (unknown) never pauses.
            let network: NetworkPathConditions? = trigger == .automatic && self.dataSaverEnabled ? await self.automaticSyncEnvironment.currentNetwork() : nil
            guard !Task.isCancelled, self.recordingsFollowUpGeneration == generation else { return }
            let (decision, keys) = self.recordingsSyncDecision(after: materials, trigger: trigger, network: network)
            guard case .refresh(let force) = decision else {
                // The session lapsed while this task waited (the network read): same as the early skip.
                if case .skip(.needsSignIn) = decision, RecordingsSessionExpiryNotice.allowsSkipAnnouncement(after: materials) { await self.sendRecordingsSessionExpiry(.skipped(.needsSignIn), generation: generation) }
                return
            }
            let result: RecordingsSyncOutcome
            if let refresh = self.recordingsRefresh {
                result = await refresh(keys, force)
            } else {
                result = await self.recordings.refreshForSync(keys, force: force)
            }
            // An account, site or folder change meanwhile: the result belongs to a world that is gone.
            guard self.recordingsFollowUpGeneration == generation else { return }
            self.lastRecordingsOutcome = result
            // One aggregated notification for the lectures first seen by this refresh, including those
            // published before an outage or an expired session cut it short (#190); nothing for a
            // baseline or a cancellation. The coordinator applies the Notifiche switch.
            await self.notificationCoordinator.announceRecordingsRefresh(result, isCurrent: { [weak self] in self?.recordingsFollowUpGeneration == generation })
            // And, separately, the one "Polimi sign-in expired" notice when the refresh met an
            // expired session (#295); the pure rules decide, so it is at most once per expiry.
            await self.sendRecordingsSessionExpiry(result, generation: generation)
        }
        recordingsFollowUp = task
        return task
    }

    /// Runs `sendRecordingsSessionExpiry` for a skipped follow-up, which has no task of its own.
    /// Kept in `recordingsExpiryAnnouncement` (not merged into `recordingsFollowUp`): the follow-up
    /// the caller waits on is unchanged. A stale generation (account change) stops it at send time.
    private func announceRecordingsSessionExpiry(_ outcome: RecordingsSyncOutcome) {
        let generation = recordingsFollowUpGeneration
        recordingsExpiryAnnouncement = Task { @MainActor [weak self] in
            await self?.sendRecordingsSessionExpiry(outcome, generation: generation)
        }
    }

    /// The "Polimi sign-in expired" notification of #295 for a follow-up that ended with `outcome`.
    /// The record lives in UserDefaults (`RecordingsController.expiryNoticeKey`), read here without
    /// creating `RecordingsController`; a follow-up from another account (`generation`) sends nothing.
    private func sendRecordingsSessionExpiry(_ outcome: RecordingsSyncOutcome, generation: Int) async {
        guard RecordingsSessionExpiryNotice.isExpiry(outcome), let owner = recordingsOwnerUserID else { return }
        let defaults = operationDefaults
        await notificationCoordinator.announceRecordingsSessionExpiry(
            outcome, owner: owner,
            record: { RecordingsController.expiryNotice(in: defaults) },
            markNotified: { RecordingsController.setExpiryNotice(RecordingsSessionExpiryNotice.afterNotified(RecordingsController.expiryNotice(in: defaults), owner: owner), in: defaults) },
            isCurrent: { [weak self] in
                guard let self, self.recordingsFollowUpGeneration == generation, self.recordingsOwnerUserID == owner else { return false }
                // A quick sign-in (or the switch turned off) while macOS's permission was read
                // makes "expired" stale. No controller (a test seam) means nothing to contradict.
                switch self.recordingsStorage?.access {
                case .ready?, .signingIn?, .off?: return false
                case .needsSignIn?, nil: return true
                }
            })
    }

    /// Stops the follow-up of a context that no longer exists (sign-out, site, account, folder
    /// change): it publishes nothing and the seam is told through task cancellation.
    private func cancelRecordingsFollowUp() {
        recordingsFollowUpGeneration += 1
        recordingsFollowUp?.cancel()
        recordingsFollowUp = nil
        recordingsFollowUpID = nil
        recordingsExpiryAnnouncement?.cancel()
        recordingsExpiryAnnouncement = nil
    }

    /// Recordings a course publishes as links on its WeBeep page (`WeBeepLinkedRecordings`): the
    /// run's contents requests already returned them, so this costs no request. Dropped when the
    /// account changed since the run started, so it never writes into another account's lessons.
    /// `completeCourses` are those whose link list is whole: only for them are deleted lessons
    /// that the page no longer links forgotten (`ManualWebexLessons.adopt`).
    func adoptLinkedRecordings(_ lessons: [ManualWebexLesson], completeCourses: Set<Int64>, accountEpoch: UInt64) {
        let owner = recordingsOwnerUserID
        guard Self.mayAdoptLinkedRecordings(operationIsCurrent: accountEpoch == engineAccountEpoch, university: selectedSite.university,
                                            startOwner: owner, currentOwner: owner),
              let recordings = recordingsIfCreated else { return }
        // A switched-off Recordings feature drops the batch itself (`adoptLinkedLessons`).
        recordings.adoptLinkedLessons(lessons, coursesRead: completeCourses)
    }

    /// Whether a sync run's linked-recordings batch may be written: the run's account is still the
    /// current one, the site is Polimi's, and the owner is known.
    nonisolated static func mayAdoptLinkedRecordings(operationIsCurrent: Bool, university: MoodleUniversity, startOwner: Int?, currentOwner: Int?) -> Bool {
        operationIsCurrent && university == .polimi && startOwner != nil && startOwner == currentOwner
    }

    /// What the window says when an interrupted Moodle move cannot be read at `path` (relative to
    /// the sync folder). It says which path and what usually causes it (an alias or a folder where
    /// the file should be, or missing permissions), since the folder stays blocked until it is fixed.
    nonisolated static func unreadableMoveMessage(_ path: RelativePath) -> BilingualText {
        BilingualText(
            "BeepBar non riesce a leggere «\(path.value)», che fa parte di uno spostamento rimasto a metà, fatto per seguire Moodle. Controlla che al suo posto non ci sia un alias o una cartella e che il file sia accessibile, poi premi «Sincronizza ora».",
            "BeepBar can't read “\(path.value)”, part of an unfinished move to follow Moodle. Check that there's no alias or folder in its place and that the file is accessible, then choose “Sync now”.")
    }

    /// What the window says while a course-folder rename is unfinished
    /// (`PendingCourseFolderRenameError`, #183): sync, course renames and "Organizza cartelle"
    /// stay blocked until recovery finishes and refreshes the displayed folders. It tells the
    /// student the one thing that unblocks it and that their files were not touched.
    nonisolated static var pendingFolderRenameMessage: BilingualText {
        BilingualText(
            "La rinomina di una cartella del corso è rimasta a metà. Premi «Riprova recupero» dal menu per completarla: fino ad allora sincronizzazione e rinomine sono sospese. I tuoi file restano conservati.",
            "A course folder rename was left unfinished. Choose “Retry recovery” from the menu to complete it: until then, syncing and renaming are paused. Your files are preserved.")
    }

    private func handleServiceFailure(_ error: WeBeepAPIError, account: UInt64) async {
        switch SyncServiceFailure(error) {
        case .authenticationExpired: await expireCredential(account: account)
        case .connectivity: setSyncState(.failed(.connectivity))
        case .serviceUnavailable: setSyncState(.failed(.serviceUnavailable))
        case .incompatibleResponse: setSyncState(.failed(.incompatibleResponse))
        }
    }

    /// `account`: the engine's account epoch when the rejected request started.
    private func expireCredential(account accountEpoch: UInt64) async {
        let epoch = courseListEpoch
        await credentialVault.invalidate()
        // The engine can hold a new sign-in before this controller has finished taking it over.
        guard courseListEpoch == epoch, engineAccountEpoch == accountEpoch else { return }
        engineHost.submit(.expireCredential(epoch: accountEpoch))
        await engineHost.settle()
        guard courseListEpoch == epoch, engineAccountEpoch == accountEpoch else { return }
        accountState = .expired
        setSyncState(.failed(.authenticationExpired))
        configureBackgroundScheduler()
    }

    #if DEBUG
    /// The engine's half of a sign-in only: what this controller sees between the engine taking a new
    /// account and its own takeover.
    @discardableResult func signInEngineOnlyForTesting(_ url: URL) async -> Bool { await engineHost.signIn(callbackURL: url) }
    var isEngineConnectedForTesting: Bool { engineHost.engine.snapshot().account.state == .connected }

    var engineAccountEpochForTesting: UInt64 { engineAccountEpoch }
    /// `account`: the engine's account epoch when the failing request started; the current one without it.
    func handleCredentialStorageErrorForTesting(_ error: CredentialStorageError, account: UInt64? = nil) async {
        await handleCredentialStorageError(error, account: account ?? engineAccountEpoch)
    }
    #endif

    private func handleCredentialStorageError(_ error: CredentialStorageError, account accountEpoch: UInt64) async {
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
            setSyncState(.failed(.credentialUnavailable))
            configureBackgroundScheduler()
        }
    }


}

/// A registration can be invalidated without coupling schedule identity to an enabled-course count.
struct BackgroundActivityRegistration {
    let invalidate: () -> Void
    /// The system's `NSBackgroundActivityScheduler.shouldDefer`: true when it wants background
    /// work to yield. Registrations that never defer (tests) keep the default.
    var shouldDefer: () -> Bool = { false }
}


/// The running sync's progress, apart from the controller so that only the views that show it redraw.
/// The engine throttles the updates.
@MainActor final class SyncProgressStore: ObservableObject {
    private static let empty = SyncProgress(completed: 0, total: 0, installed: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0)
    @Published private(set) var progress = empty

    func clear() { progress = Self.empty }
    func show(_ value: SyncProgress) { progress = value }
}

/// What the launch found of the stored credential.
private enum LaunchCredential: Sendable {
    case present
    case absent
    case unavailable(CredentialStorageError)
}

/// Hands a run's linked recordings to the controller, which does not exist yet when the engine's
/// platform is built.
@MainActor private final class LinkedRecordingsRelay {
    weak var controller: WeBeepAuthenticationController?

    nonisolated init() {}

    nonisolated func deliver(_ links: [Int64: RemoteCourseLinks], accountEpoch: UInt64) async {
        // Worked out off the main actor.
        let lessons = WeBeepLinkedRecordings.lessons(byCourse: links)
        let complete = Set(links.filter { $0.value.isComplete }.keys)
        await adopt(lessons, completeCourses: complete, accountEpoch: accountEpoch)
    }

    private func adopt(_ lessons: [ManualWebexLesson], completeCourses: Set<Int64>, accountEpoch: UInt64) {
        controller?.adoptLinkedRecordings(lessons, completeCourses: completeCourses, accountEpoch: accountEpoch)
    }
}

/// Whether a "Sincronizza ora" relies on a recordings follow-up: marked when a manual run starts
/// it or merges into it, never cleared. Read by the automatic run's cancellation handler, which
/// runs synchronously off the main actor, hence the lock (RB-001 of #188).
private final class FollowUpReliance: Sendable {
    private let manual = OSAllocatedUnfairLock(initialState: false)
    func markManual() { manual.withLock { $0 = true } }
    var servesManualSync: Bool { manual.withLock { $0 } }
}

/// Resumes one continuation once, whichever caller comes first (`WeBeepAuthenticationController.wait`).
private final class FirstResume: Sendable {
    private let continuation = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)

    func arm(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation.withLock { $0 = continuation }
    }

    func resume() {
        let pending = continuation.withLock { value -> CheckedContinuation<Void, Never>? in
            defer { value = nil }
            return value
        }
        pending?.resume()
    }
}

enum LoginWindowError: Error { case cancelled }

enum AutomaticSyncOutcome: Equatable {
    case finished, deferred, cancelled

    var diagnosticName: String {
        switch self {
        case .finished: "finished"
        case .deferred: "deferred"
        case .cancelled: "cancelled"
        }
    }

    var isDeferred: Bool {
        if case .deferred = self { true } else { false }
    }

    var schedulerResult: NSBackgroundActivityScheduler.Result {
        switch self {
        case .finished: .finished
        case .deferred: .deferred
        case .cancelled: .finished
        }
    }
}

@MainActor final class LoginWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    /// `collecting`: the token arrived and the cookies are being read; the result is not final yet.
    private enum Phase { case signingIn, launchingMobile, collecting, finished }
    private static let maximumAutomaticRetries = 2
    private let site: MoodleSite
    private var phase: Phase = .signingIn
    /// The token's address while `collecting`, for a window closed meanwhile (`windowClosed`).
    private var pendingTokenURL: URL?
    /// The result and, for Polimi, the live `polimi.it` cookies of this window's store (#234).
    private var completion: ((Result<URL, LoginWindowError>, [HTTPCookie]) -> Void)?
    private let webView: WKWebView
    private let retryButton: NSButton
    private let waitingOverlay: NSView
    private var automaticRetriesRemaining = LoginWindowController.maximumAutomaticRetries

    init(site: MoodleSite, completion: @escaping (Result<URL, LoginWindowError>, [HTTPCookie]) -> Void) {
        self.site = site
        self.completion = completion
        let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = .nonPersistent()
        // Handles ⌘V, ⌘C and ⌘A itself: the app has no Edit menu, and without it a password can't
        // be pasted into this window. Despite its name `RecmanSignInWebView` is a general
        // web view with the editing shortcuts, shared with Polimi's sign-in.
        webView = RecmanSignInWebView(frame: .zero, configuration: configuration)
        webView.translatesAutoresizingMaskIntoConstraints = false
        retryButton = NSButton(title: tr("Ricarica", "Reload"), target: nil, action: nil)
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.bezelStyle = .rounded

        let spinner = NSProgressIndicator(); spinner.style = .spinning; spinner.controlSize = .regular
        spinner.startAnimation(nil); spinner.translatesAutoresizingMaskIntoConstraints = false
        let waitingLabel = NSTextField(wrappingLabelWithString: tr("In attesa di risposta da \(site.displayName), può richiedere qualche secondo.\nSe il caricamento non va a buon fine, chiudi e riprova, oppure premi Ricarica.", "Waiting for \(site.displayName) to respond, this can take a few seconds.\nIf loading fails, close and try again, or press Reload."))
        waitingLabel.alignment = .center; waitingLabel.textColor = .secondaryLabelColor
        waitingLabel.translatesAutoresizingMaskIntoConstraints = false
        let waitingStack = NSStackView(views: [spinner, waitingLabel])
        waitingStack.orientation = .vertical; waitingStack.alignment = .centerX; waitingStack.spacing = 10
        waitingStack.translatesAutoresizingMaskIntoConstraints = false
        waitingOverlay = NSView()
        waitingOverlay.addSubview(waitingStack)
        NSLayoutConstraint.activate([
            waitingStack.centerXAnchor.constraint(equalTo: waitingOverlay.centerXAnchor),
            waitingStack.centerYAnchor.constraint(equalTo: waitingOverlay.centerYAnchor),
            waitingLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
        ])

        let container = NSView()
        container.addSubview(webView); container.addSubview(waitingOverlay); container.addSubview(retryButton)
        waitingOverlay.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            waitingOverlay.topAnchor.constraint(equalTo: container.topAnchor),
            waitingOverlay.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            waitingOverlay.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            waitingOverlay.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            retryButton.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            retryButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
        ])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 680), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = tr("Accesso \(site.displayName)", "Sign in to \(site.displayName)"); window.contentView = container
        super.init(window: window); window.delegate = self; webView.navigationDelegate = self; webView.uiDelegate = self
        retryButton.target = self; retryButton.action = #selector(retryTapped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

#if DEBUG
    /// For tests: the window's web view is the one that handles ⌘V, ⌘C and ⌘A itself.
    var webViewHandlesEditingShortcutsForTesting: Bool { webView is RecmanSignInWebView }
    /// The state right after the token arrived, with the cookies still being read.
    func beginCollectingForTesting(_ url: URL) { phase = .collecting; pendingTokenURL = url }
    var isCollectingForTesting: Bool { phase == .collecting }
    func closeWindowForTesting() { windowClosed() }
    func reloadForTesting() { retry() }
#endif

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        // Without this, an accessory (menu-bar-only) app can leave the window visible but not
        // key: it draws on screen but doesn't actually own keyboard focus, so the WebView's
        // fields silently reject typing and pasting.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        webView.load(URLRequest(url: site.loginURL))
    }

    /// Target-action: `nonisolated` + hop (#241, #30), never a `@MainActor` method as the action.
    @objc private nonisolated func retryTapped() {
        Task { @MainActor [weak self] in self?.retry() }
    }

    private func retry() {
        // The token is already in: a reload now would throw a finished login away (#234).
        guard phase != .collecting else { return }
        automaticRetriesRemaining = Self.maximumAutomaticRetries
        phase = .signingIn
        waitingOverlay.isHidden = false
        webView.load(URLRequest(url: site.loginURL))
    }

    /// `nonisolated` + hop (#241, #30): this class is `@MainActor`, and an isolated witness of an
    /// Objective-C delegate method gets a thunk that verifies the main executor before the body
    /// runs, the check that crashed with SIGBUS on the first AppKit callback after a wake from
    /// sleep (`StatusItemController`).
    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.windowClosed() }
    }

    /// The window was closed. While the cookies are read (`collecting`) a valid token has already
    /// arrived: the login succeeds, with no cookies to hand over, instead of ending as cancelled
    /// and sending the user through the sign-in again (#234).
    private func windowClosed() {
        if phase == .collecting, let url = pendingTokenURL { finish(.success(url)) } else { finish(.failure(.cancelled)) }
    }

    // The navigation events below (start, fail, finish) are left isolated on purpose, although
    // `windowWillClose` hops (#241): `decidePolicyFor` answers WebKit synchronously and reads
    // `phase`, which these events' handlers mutate (the retry). Hopping them would apply the
    // mutations one turn late, and a policy decision for the next navigation could read stale
    // state, a sign-in behavior change that cannot be tested against a live login.
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        waitingOverlay.isHidden = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        retryAutomaticallyOrGiveUp(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        retryAutomaticallyOrGiveUp(error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        automaticRetriesRemaining = Self.maximumAutomaticRetries
        waitingOverlay.isHidden = true
    }

    // A first navigation attempt can occasionally fail outright (no network yet, DNS hiccup,
    // etc), leaving a blank window with no feedback. Retrying automatically (plus always offering
    // a one-click "Ricarica") means the user never has to close and reopen the whole window for
    // that.
    //
    // Only ever retry on a genuine network failure (NSURLErrorDomain). decidePolicyFor below
    // intentionally cancels navigations mid-flow — once to intercept the moodlemobile:// scheme,
    // once to redirect into launch.php — and WKWebView reports each of those as a navigation
    // "failure" too (WKErrorDomain, WKErrorFrameLoadInterruptedByPolicyChange). Retrying on those
    // as well would restart the login from scratch every time it was about to succeed, which is
    // exactly the infinite-reset loop this shipped with until caught.
    private func retryAutomaticallyOrGiveUp(_ error: Error) {
        guard phase != .finished, phase != .collecting else { return }
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain, nsError.code != NSURLErrorCancelled else { return }
        guard automaticRetriesRemaining > 0 else { return }
        automaticRetriesRemaining -= 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.phase != .finished, self.phase != .collecting else { return }
            self.phase = .signingIn
            self.webView.load(URLRequest(url: self.site.loginURL))
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if url.scheme == "moodlemobile" {
            decisionHandler(.cancel); guard phase == .launchingMobile else { return }; webView.stopLoading(); finishWithToken(url); return
        }
        guard url.scheme == "https" else { decisionHandler(.cancel); return }
        if phase == .signingIn, site.isAuthenticatedLandingURL(url) {
            phase = .launchingMobile; decisionHandler(.cancel)
            webView.load(URLRequest(url: site.mobileLaunchURL)); return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard action.targetFrame == nil, let url = action.request.url, url.scheme == "https" else { return nil }
        webView.load(action.request); return nil
    }

    /// The token arrived. For Polimi the window's cookies are read first (#234): the store is
    /// non-persistent and goes with this window, so this is the only moment they exist. Only
    /// those `RecmanSessionCodec.keeps` accepts are passed on (`RecordingsController.sessionCookies`);
    /// their values are never logged. A window closed while they are read still ends as cancelled.
    private func finishWithToken(_ url: URL) {
        guard phase == .launchingMobile else { return }
        guard site.university == .polimi else { finish(.success(url)); return }
        phase = .collecting
        pendingTokenURL = url
        let store = webView.configuration.websiteDataStore.httpCookieStore
        Task { @MainActor [weak self] in
            let cookies = await store.allCookies()
            guard let self, self.phase == .collecting else { return }
            self.finish(.success(url), polimiCookies: RecordingsController.sessionCookies(from: cookies, now: Date()))
        }
    }

    private func finish(_ result: Result<URL, LoginWindowError>, polimiCookies: [HTTPCookie] = []) {
        guard phase != .finished else { return }; phase = .finished; webView.stopLoading(); webView.navigationDelegate = nil; webView.uiDelegate = nil
        let completion = completion; self.completion = nil; completion?(result, polimiCookies); window?.close()
    }
}

enum CredentialStorageError: Error, Sendable, Equatable {
    case write
    case absent
    case corrupt
}

extension WeBeepAuthenticationController {
    private func clearTerminalRuns() {
        terminalIdentityGeneration += 1
        terminalRuns.removeAll()
    }

    /// The app is the only process allowed to observe or start an operation. Bootstrap and all
    /// admission checks run before the manual entry point claims the operation on the main actor.
    func terminalResponse(_ arguments: [String]) async -> TerminalResponse {
        guard let command = TerminalCommand(arguments) else {
            return TerminalOutput.success(["error": ["code": "invalid_arguments", "message": tr("Usa uno dei comandi documentati.", "Use one of the documented commands.")],
                                           "commands": TerminalCommand.syntax], exitCode: 2)
        }
        if command.name == "capabilities" {
            return TerminalOutput.success([
                "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
                "commands": TerminalCommand.syntax, "defaultLimit": 50, "maximumLimit": 200
            ])
        }
        await bootstrapTask?.value
        if command.name == "status" { return TerminalOutput.success(terminalStatus()) }
        if command.name == "doctor" {
            var fields = terminalStatus()
            if let blocker = terminalSyncBlocker() {
                fields["ready"] = false
                fields["blocker"] = blocker.code
                fields["nextAction"] = blocker.message
            } else {
                fields["ready"] = true
            }
            return TerminalOutput.success(fields)
        }
        if command.name == "sync" { return await terminalSync(wait: command.wait) }
        guard accountState == .connected, hasStoredCredential else {
            return TerminalOutput.error("sign_in_required", tr("Collega il tuo account in BeepBar per leggere i dati.", "Connect your account in BeepBar to read its data."))
        }
        if command.name == "runs" {
            let runs = terminalRuns.reversed().filter { command.id == nil || $0.id.uuidString == command.id }
            if command.id != nil, runs.isEmpty {
                return TerminalOutput.error("run_not_found", tr("Questa sincronizzazione non è nella cronologia disponibile per questo account e questa cartella.", "This run is outside the retained history for this account and folder."))
            }
            return TerminalOutput.page(runs.map(\.fields), command: command, fields: ["retention": "app_session"])
        }
        if command.name == "changes" {
            guard let anchor = terminalRuns.firstIndex(where: { $0.id.uuidString == command.id }) else {
                return TerminalOutput.error("run_not_found", tr("Questa sincronizzazione non è nella cronologia disponibile per questo account e questa cartella.", "This run is outside the retained history for this account and folder."))
            }
            let range = command.includeRun ? anchor..<(anchor + 1) : (anchor + 1)..<terminalRuns.count
            return TerminalRun.changes(Array(terminalRuns[range]), command: command)
        }
        let generation = terminalIdentityGeneration
        let response = await terminalCatalog(command)
        guard generation == terminalIdentityGeneration, accountState == .connected, hasStoredCredential else {
            return TerminalOutput.error("identity_changed", tr("L’account o la cartella dei materiali è cambiata. Riprova.", "The account or materials folder changed. Retry the query."))
        }
        return response
    }

    private func terminalSync(wait: Bool) async -> TerminalResponse {
        if let blocker = terminalSyncBlocker() {
            if blocker.code == "already_running", let activeOperationID {
                return TerminalOutput.success(["outcome": "already_running", "runId": activeOperationID.uuidString], exitCode: 1)
            }
            return TerminalOutput.error(blocker.code, blocker.message)
        }
        let floor = lastRunEndGeneration
        startManualSync(requestNotificationPermission: false)
        await engineHost.settle()
        let sync = engineHost.engine.snapshot().sync
        guard let operationID = sync.activeOperationID
                ?? sync.recentRuns.last(where: { $0.generation > floor && $0.trigger == .manual })?.operationID else {
            return TerminalOutput.error("unavailable", tr("BeepBar non ha potuto avviare la sincronizzazione.", "BeepBar could not start a sync."))
        }
        if !wait { return TerminalOutput.success(["outcome": "started", "runId": operationID.uuidString]) }
        let generation = terminalIdentityGeneration
        await engineHost.finishRun(operationID)
        let run = (generation == terminalIdentityGeneration ? terminalRuns.first { $0.id == operationID } : nil)
            ?? TerminalRun(id: operationID, end: .superseded, summary: nil)
        return TerminalOutput.success(run.fields, exitCode: run.exitCode)
    }

    private func terminalSyncBlocker() -> (code: String, message: String)? {
        guard !menuQuitDrained else { return ("shutting_down", tr("Attendi la chiusura di BeepBar e riprova.", "Wait for BeepBar to quit and retry.")) }
        guard accountState != .expired else { return ("sign_in_expired", tr("Accedi di nuovo in BeepBar.", "Sign in again in BeepBar.")) }
        guard accountState == .connected, hasStoredCredential else { return ("sign_in_required", tr("Collega il tuo account in BeepBar.", "Connect your account in BeepBar.")) }
        guard !recoveryBlocked else { return ("recovery_required", tr("Apri BeepBar per riprovare il recupero locale.", "Open BeepBar to retry local recovery.")) }
        guard rootURL != nil, rootID != nil else { return ("folder_required", tr("Scegli una cartella dei materiali in BeepBar.", "Choose a materials folder in BeepBar.")) }
        guard database != nil else { return ("database_unavailable", tr("Riapri BeepBar per riprovare a preparare lo stato locale.", "Reopen BeepBar to retry preparing local storage.")) }
        guard activeOperationID == nil else { return ("already_running", tr("Attendi il termine della sincronizzazione in corso.", "Wait for the active sync.")) }
        guard !isLoadingCourses else { return ("courses_loading", tr("Attendi che BeepBar finisca di caricare i corsi.", "Wait for BeepBar to finish loading courses.")) }
        guard !enabledCourseIDs.isEmpty,
              courseListFreshness != .current || courses.contains(where: { enabledCourseIDs.contains($0.id) }) else {
            return ("no_selected_courses", tr("Attiva un corso in BeepBar.", "Enable a course in BeepBar."))
        }
        return nil
    }

    private func terminalStatus() -> [String: Any] {
        let state: String
        switch syncState {
        case .starting: state = "starting"
        case .loginRequired: state = "signed_out"
        case .needsFolder: state = "folder_required"
        case .readyUnchecked: state = "idle"
        case .checking: state = "checking"
        case .syncing: state = "syncing"
        case .cancelling: state = "cancelling"
        case .synced: state = "idle"
        case .conflicts: state = "conflicts"
        case .partial: state = "partial"
        case .failed: state = "failed"
        case .recoveryBlocked: state = "recovery_required"
        }
        var fields: [String: Any] = ["state": dataSaverPause == nil ? state : "paused", "message": syncState.detail,
                                      "account": accountState == .connected ? "connected" : accountState == .expired ? "expired" : "signed_out",
                                      "folderConfigured": rootURL != nil, "automaticSyncEnabled": automaticSyncEnabled]
        if let pause = dataSaverPause { fields["pauseReason"] = TerminalRun.pauseReason(pause) }
        if let activeOperationID {
            fields["activeRunId"] = activeOperationID.uuidString
            if state != "syncing", state != "cancelling" { fields["state"] = "checking" }
        }
        if syncState == .syncing || syncState == .cancelling {
            let progress = progressStore.progress
            fields["progress"] = ["completed": progress.completed, "total": progress.total,
                                  "installed": progress.installed, "conflicts": progress.conflicts, "failures": progress.failures]
        }
        if case .failed(let failure) = syncState {
            fields["failureReason"] = switch failure {
            case .authenticationExpired: "sign_in_expired"
            case .connectivity: "offline"
            case .serviceUnavailable: "service_unavailable"
            case .incompatibleResponse: "incompatible_response"
            case .credentialUnavailable: "credential_unavailable"
            case .partialSync: "partial_sync"
            case .local: "local_failure"
            }
        }
        if accountState == .connected {
            if let run = terminalRuns.last { fields["lastRun"] = run.fields }
            else if let summary = lastSyncSummary {
                fields["lastRun"] = ["finishedAt": TerminalOutput.date(summary.completedAt),
                                     "outcome": summary.failures > 0 || summary.conflicts > 0 ? "completed_with_issues" : "completed",
                                     "counts": TerminalRun.counts(summary)] as [String: Any]
            }
            fields["pendingChoiceCount"] = conflicts.count + remoteChanges.count
        }
        return fields
    }

    func terminalPendingChoices() async throws -> (conflicts: [ConflictRecord], changes: [RemoteChange]) {
        guard accountState == .connected, hasStoredCredential, !recoveryBlocked else { throw SyncDatabaseError.open }
        let generation = terminalIdentityGeneration
        guard let database, let rootID else { throw SyncDatabaseError.open }
        let result = try await PendingChoiceRecords.read(database, rootID: rootID)
        guard generation == terminalIdentityGeneration, accountState == .connected,
              hasStoredCredential, !recoveryBlocked else { throw SyncDatabaseError.open }
        return result
    }

    func terminalCourseSnapshot() async -> (courses: [RemoteCourseSummary], freshness: CourseListFreshness, folders: [Int64: String]) {
        let unavailable: ([RemoteCourseSummary], CourseListFreshness, [Int64: String]) = ([], .unknown, [:])
        guard accountState == .connected, hasStoredCredential else { return unavailable }
        if courseListFreshness != .unknown { return (courses, courseListFreshness, courseFolders) }
        if !lastRunCourses.isEmpty { return (lastRunCourses, .current, courseFolders) }
        guard let rootID, let database else { return unavailable }
        let generation = terminalIdentityGeneration
        let site = selectedSite
        guard let token = try? await credentialVault.load() else { return unavailable }
        let identity = CourseListSnapshot.Identity(siteID: site.id, rootID: rootID, token: token)
        let snapshot = await courseListStore.readOnlySnapshot(expecting: identity)
        let scopes = try? await database.scopes(rootID: rootID)
        guard terminalIdentityGeneration == generation, selectedSite == site, self.rootID == rootID,
              accountState == .connected, hasStoredCredential else { return unavailable }
        if courseListFreshness != .unknown { return (courses, courseListFreshness, courseFolders) }
        if !lastRunCourses.isEmpty { return (lastRunCourses, .current, courseFolders) }
        guard let snapshot, let scopes else { return unavailable }
        let savedFolders = Dictionary(scopes.filter { !$0.localFolder.isEmpty }.map { ($0.courseID, $0.localFolder) },
                                      uniquingKeysWith: { first, _ in first })
        let folders = Self.defaultFolders(for: snapshot.summaries, saved: savedFolders).merging(savedFolders) { _, saved in saved }
        return (snapshot.summaries, .saved(snapshot.savedAt), folders)
    }
}
