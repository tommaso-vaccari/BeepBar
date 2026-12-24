import AppKit
import Foundation
import OSLog
import BeepbarCore
import enum BeepbarEngine.AgentCLIError
import struct BeepbarEngine.AgentCLIPlayedRecording

/// Why the Recordings page can't show something, in words for the user. The message is resolved
/// when shown, so a language switch changes it.
enum RecordingsProblem: Equatable {
    case unavailable
    case unrecognized
    case incomplete
    case yearUnavailable
    case playbackUnavailable
    case historyUnavailable

    init(_ error: Error) {
        switch error as? RecmanBrowserError {
        case .unavailable: self = .unavailable
        case .incomplete: self = .incomplete
        case .yearUnavailable: self = .yearUnavailable
        // `needsEmail` comes only from `stream(for:email:)` (native playback, #148): the product
        // decision is the same sentence as for any recording that can't be opened, with no
        // Webex email page shown to the user. It reaches the page only when Webex needs a
        // sign-in and no Polimi email was confirmed in Settings.
        case .playbackUnavailable, .needsEmail: self = .playbackUnavailable
        case .unrecognized, .needsSignIn, nil: self = .unrecognized
        }
    }

    var message: String {
        switch self {
        case .unavailable: tr("Il Politecnico non risponde. Controlla la connessione e riprova.", "Polimi isn't responding. Check your connection and try again.")
        case .unrecognized: tr("L'archivio delle registrazioni è diverso dal solito e BeepBar non riesce a leggerlo.", "The recordings archive looks different from usual and BeepBar can't read it.")
        case .incomplete: tr("L'elenco è arrivato incompleto. Riprova tra poco.", "The list came back incomplete. Try again shortly.")
        case .yearUnavailable: tr("L'archivio non ha ancora le registrazioni di quest'anno accademico.", "The archive doesn't have this academic year's recordings yet.")
        case .historyUnavailable: tr("Non è stato possibile salvare lo stato delle registrazioni. Riprova.", "Couldn’t save recording history. Try again.")
        case .playbackUnavailable: tr("Non è stato possibile aprire questa registrazione.", "Couldn't open this recording.")
        }
    }
}

/// Whether the Recordings page can reach Polimi's archive.
enum RecordingsAccess: Equatable {
    /// The switch in Settings is off.
    case off
    /// On, and the saved Polimi session is assumed alive until a request says otherwise.
    case ready
    /// The Polimi sign-in is running; its window is on screen if Polimi asked for the user.
    case signingIn
    /// The Polimi session is gone (it lasts about ten days) or the last sign-in didn't finish.
    case needsSignIn(RecordingsProblem?)
}

/// One course's recordings as the page shows them. Earlier results stay while a refresh runs or
/// after it fails, so the page never goes blank because Polimi is slow.
struct RecordingsListing: Equatable {
    var recordings: [RecmanRecording]?
    var isLoading = false
    var problem: RecordingsProblem?
    var updatedAt: Date?
    /// Membership snapshot paired with this exact successfully loaded list.
    var seenIDs: Set<String>?
    /// A successful acknowledgement cannot turn a failed list refresh into a fresh one.
    var historyReadFailed = false
    /// Read from the on-disk cache (`RecordingsListingCache`), not yet confirmed by the archive in
    /// this launch: shown at once, never fresh (`needsLoad` always refreshes it, whatever its
    /// `updatedAt`), and without seen state or watch progress, which only a real listing reads
    /// (`record`, the only place that clears this).
    var isCached = false
}

/// The Recordings feature: the switch in Settings, the Polimi session, and the recordings of the
/// synced courses, read from Polimi's archive by `RecmanBrowsing`.
///
/// Promises this class keeps, each guarded by `RecordingsControllerTests`:
/// - **On by default for Polimi, and gone when off.** Turning it off, disconnecting the WeBeep account or
///   switching university (`turnOff()`) closes the browser and deletes the saved session and
///   its notification settings and history (an opaque reset namespace remains). Personal study choices
///   remain account-scoped. Another WeBeep account never inherits a Polimi session:
///   the saved one names its owner and is dropped when the known account differs.
/// - **Quiet at rest.** A metadata check and timer expire saved sessions after ten days. Other work starts when the
///   Recordings page is shown, a sign-in starts, a lecture is played, or a sync run asks for its
///   listings follow-up (`refreshForSync`, see below). The browser is closed as soon as none of
///   these needs it any more, unless a sign-in is on screen, except that a page that merely
///   disappears (`pageDisappeared`: another page of the shell, a language switch) leaves it open
///   for `browserGracePeriod` (60 s) in case the student comes straight back; requests stop at
///   once, only WebKit stays, and closing the window (`windowClosed`), turn-off, sign-out and any
///   account change close it immediately. Nothing here takes part in quitting
///   or in `expireCredential()`.
/// - **Listings survive a relaunch, as a hint (`RecordingsListingCache`).** The last complete
///   listing of each course is kept on disk for one WeBeep account and site and shown at once
///   when a page opens (`isCached`), while the archive is asked again as always: a cached list is
///   never fresh, carries no seen state or progress, and is replaced by the real one or kept if
///   that fails. It is written off the main actor and only when a listing changed, and deleted by
///   turn-off, sign-out, university change, an account change and "forget study data".
/// - **Nothing new writes nothing.** The session file is rewritten only when its cookies changed,
///   and the seen-recordings lists only when a recording is first seen or opened.
/// - **The session file never touches the main actor (#97).** It is read, written and deleted by
///   `RecmanSessionVault`, off the main actor and in call order; it is read once per opening cycle,
///   and a save that began before turn-off, logout or an account change is refused at commit
///   time, so a late save can't bring the deleted session back. The delete itself finishes
///   after turn-off, logout or an account change has returned: if the process ends first, the
///   file survives until the next discard, and the owner check on the next read still refuses
///   it to another account. Quitting never waits for it (see the quit rules in AGENTS.md).
/// - **One request at a time, and never a stale one.** A single worker drains a queue (opening a
///   recording first, then the selected course, then the others for their badges). Turning off,
///   signing in and closing the page bump `generation`; a task from an older generation never
///   touches state again, so a late answer can't revive a turned-off feature or a closed page.
///
/// "New" recordings: the first listing of a course marks everything in it as seen (its
/// baseline), so only recordings published afterwards get the dot, until opened, marked done, or
/// their course is left after being shown (`leaveOpenCourse`, #238).
///
/// Native playback (#148). Play resolves the recording's stream through the same browser and
/// plays it in BeepBar's own window; anything it can't do falls back to the default browser, as
/// Play always did. What this class keeps, each guarded by `RecordingsNativePlaybackTests`:
/// - **Nothing before the first Play.** The player is created by the first Play that has a
///   stream; no timer, observer or write runs for it at rest, and it is not part of quitting.
/// - **The player belongs to the account.** Turning the feature off, disconnecting, switching
///   university and an account change close it (`closePlayerForIdentityChange`); closing the
///   Settings window does not: a lecture keeps playing with the window closed, and a Play still
///   finding its stream goes on (`suspend`).
/// - **Where you stopped is written only when the player reports it** (pause, close, a newer
///   Play, a failure), never on a clock; a lecture watched to the end starts from the beginning
///   again and counts as seen. Positions survive disabling; identity changes remove them.
/// - **The Polimi email stays in the session file** (`RecmanSessionVault`) and nowhere else, is
///   never logged, and is deleted with the file.
/// - **A failed lecture is recovered once.** A stream that dies mid-lecture is resolved again and
///   resumes where it stopped; after that, or if it never started, the browser opens.
///
/// Watch progress (how much of each lecture was watched, and whether it is done; rules in Core's
/// `RecordingWatchProgress`). What this class keeps, each guarded by `RecordingsWatchProgressTests`:
/// - **Ticks stay in memory.** While a lecture plays, the player's ~30 s ticks move the window's
///   bar (`watchProgress.live`) and write nothing, neither the database nor the settings.
/// - **Saved at checkpoints only, and only when something changed**: pause, close, replacement,
///   failure, and the student's tick. One serial write chain keeps them in order.
/// - **Done only when the lecture ends** (closed, or replaced by another lecture) at 90 % or
///   more, or ticked. Recovery and Play again on the same lecture are not an end.
/// - **Belongs to the account**, like seen state: turn-off, disconnect and account change forget
///   it, and a write that finishes afterwards is never shown.
/// - **The menu's summary changes only when the saved state does** (`watchSummaries`), never on a
///   tick, and is stored as numbers (plus the next lecture's archive row) so a language switch
///   needs nothing.
///
/// Menu bar Play (a click on a course's line plays its next lecture). What this class keeps, each
/// guarded by `RecordingsMenuPlayTests`:
/// - **The saved summary carries the next lecture** (`CourseWatchSummary.next`), recomputed from
///   committed entries only: it moves at a checkpoint or when a lecture is marked done, never on a
///   periodic tick, and a lecture finished with no listing loaded stops being offered.
/// - **Same Play as the window's, without the window** (`playFromMenu`): the window opens only
///   when it is needed, i.e. the Polimi session needs a sign-in or the lecture can't be opened
///   (`onMenuPlayNeedsPage`); a window Play's failure never opens anything.
/// - **Closing the window doesn't cancel a Play** (window or menu) that is queued or running,
///   as it never cancelled a recovery (`suspend`). Accepted consequence (owner, 2026-10-12): a
///   Webex sign-in window or the browser fallback of that Play may appear seconds after
///   Settings was closed.
///
/// Refreshing the listings at every sync (owner decision 2026-10-12; `refreshForSync`, called by
/// the sync's follow-up, which decides first with Core's `RecordingsSyncPolicy`). What this class
/// keeps, each guarded by `RecordingsSyncRefreshTests`:
/// - **Listings and seen state only.** The same `.list` jobs as the page's, through the same
///   worker and `record`: never a stream, never a download, never a window. A lapsed Polimi
///   session ends it as `.needsSignIn` (no sign-in window, no activation); no saved session
///   ends it before the browser is even created.
/// - **Free when there is nothing to do.** Off, no account, a sign-in running or needed, no
///   courses, or every course listed within `freshness` (automatic runs only; "Sincronizza ora"
///   passes `force`): no file read, no browser, no write.
/// - **Next to the page, never in its way.** Its courses go after what the page queued and
///   never replace it; the page's own `enqueue` and closing the window don't drop them
///   (`backgroundKeys`); one browser, one request at a time, as always. With no page on screen
///   the browser closes when the queue has drained.
/// - **Answered exactly once.** The caller's await ends when its courses are done, when the
///   identity changes (turn-off, sign-out, account or university change, a sign-in:
///   `invalidate`), or when its task is cancelled (well within a second: nothing is awaited
///   first). A failure of this refresh is never shown as a sync failure.
@MainActor final class RecordingsController: ObservableObject {
    /// Session-only Watchlist disclosure state, retained when the window closes.
    @Published var collapsedWatchlistSections: Set<String> = []
    nonisolated static let enabledKey = "io.github.tvaccari.beepbar.recordings-enabled.v1"
    /// Set while a listing-cache deletion has not been confirmed; `init` retries it.
    nonisolated static let listingCacheDeletionPendingKey = "io.github.tvaccari.beepbar.recordings-listing-cache-deletion-pending.v1"
    nonisolated static let sessionDeletionPendingKey = "io.github.tvaccari.beepbar.recordings-session-deletion-pending.v1"
    /// The session file is obsolete (turn-off, logout, account change, damage): never read it.
    /// Cleared when its deletion is confirmed (`trackSessionDeletion`) or a new session is saved.
    /// While set, every new controller and every session read retries the deletion (#200).
    private static let sessionDiscardedKey = "io.github.tvaccari.beepbar.recordings-session-discarded.v1"

    /// The switch as saved: on by default, and off wherever the feature isn't available. Shared by
    /// `init` and by readers that must not create the controller.
    nonisolated static func storedEnabled(in defaults: UserDefaults, isAvailable: Bool) -> Bool {
        (defaults.object(forKey: enabledKey) as? Bool ?? true) && isAvailable
    }
    static let acknowledgedKey = "io.github.tvaccari.beepbar.recordings-acknowledged.v1"
    static let baselinedKey = "io.github.tvaccari.beepbar.recordings-baselined.v1"
    /// Durable reset tombstone: a failed file removal can never reuse the old namespace.
    static let historyNamespaceKey = "io.github.tvaccari.beepbar.recordings-history-namespace.v2"
    /// Where the student stopped in each lecture (`RecordingResumePoints`), for one account.
    /// Removed on disconnect, university change and account change.
    nonisolated static let resumePointsKey = "io.github.tvaccari.beepbar.recordings-resume.v1"
    /// The last known `CourseWatchSummary` of each course, for one account
    /// (`StoredWatchSummaries`), so the menu bar can show it without a network request or a
    /// controller. Written only when a value changes; removed with the session.
    nonisolated static let watchSummaryKey = "io.github.tvaccari.beepbar.recordings-watch-summary.v1"
    /// The WeBeep account (numeric user id) whose student removed the Polimi email in Settings:
    /// the profile's address is then never taken again for that account, also after a relaunch
    /// (an empty session file can't tell "removed" from "never set"). Holds no address. Removed
    /// with the session's identity (turn-off, disconnect, account change) and when the student
    /// enters an address again.
    nonisolated static let emailDeclinedKey = "io.github.tvaccari.beepbar.recordings-email-declined.v1"
    /// The per-account record of the "Polimi sign-in expired" notification
    /// (`RecordingsSessionExpiryNotice.Record`, #295): armed once a Polimi session worked, spent
    /// once this expiry was notified or the student started the sign-in. Holds only the WeBeep
    /// user id and a phase. Removed with the session's identity (turn-off, disconnect, account
    /// change); an older build ignores the unknown key.
    nonisolated static let expiryNoticeKey = "io.github.tvaccari.beepbar.recordings-expiry-notice.v1"
    /// A course shown again within this time isn't asked for again unless the user refreshes.
    static let freshness: TimeInterval = 300

    /// `play`: BeepBar's player, the browser only as a fallback (#148). `browser`: the Webex
    /// player in the default browser, on purpose (the rows' "Apri nel browser" menu item, which
    /// before the package F fix ran a native Play despite its name). `copyLink`: the clipboard.
    enum OpenAction: Equatable { case play, browser, copyLink }

    @Published private(set) var studyDeletionFailed = false
    nonisolated static let studyDeletionPendingKey = "io.github.tvaccari.beepbar.study-deletion-pending.v1"
    @Published private(set) var sessionDeletionFailed = false
    private var sessionExpirationTask: Task<Void, Never>?
    /// Existing lifecycle read, retained until its owner is known; never read by the panel (#347).
    private var savedSessionExpiration: Date?

    @Published private(set) var isEnabled: Bool
    /// Pushed from the existing lifecycle read, never fetched by the panel (#347).
    @Published private(set) var sessionExpiration: Date?
#if DEBUG
    /// `--ui-preview` only: the board's «Scade tra 7 giorni» state.
    func setPreviewSessionExpiration(_ date: Date?) { sessionExpiration = date }
#endif
    @Published private(set) var access: RecordingsAccess {
        didSet {
            if access == .ready { publishSessionExpiration() }
            else { sessionExpiration = nil }
        }
    }
    /// How many course listings stay in memory (#100), the page's own included. The page's courses
    /// are pinned and never evicted, even past the bound, so reopening one stays immediate; the
    /// others (courses deselected since, bookmarked courses of other years) fill what is left and
    /// go least recently updated first. Well above a semester's courses plus a watchlist's, so in
    /// normal use nothing a user goes back to is reloaded; the bound is for sessions that stay
    /// open for weeks.
    nonisolated static let listingCapacity = 64
    /// Webex players remembered for an instant second opening; a few hundred bytes each.
    nonisolated static let playbackURLCapacity = 512

    @Published private(set) var listings: BoundedCache<RecmanCourseKey, RecordingsListing> { didSet { manualInputsRevision &+= 1 } }
    /// Where an agent asked the Play under way to start (`agentPlay`).
    private var agentStart: (identity: String, at: TimeInterval)?
    /// The recording whose player is being looked up, for its row's spinner.
    @Published private var opening: (recording: RecmanRecording, action: OpenAction)?
    var openingRecordingID: String? { opening?.recording.id }

    func openingAction(for recording: RecmanRecording) -> OpenAction? {
        guard let opening, RecordingsStudyState.identity(opening.recording) == RecordingsStudyState.identity(recording) else { return nil }
        return opening.action
    }

    @Published private(set) var copiedRecordingIdentity: String?
    /// Why the last attempt to open a recording failed, until the next one.
    @Published private var openingFailure: (id: String?, action: OpenAction, problem: RecordingsProblem)?
    var openingProblem: RecordingsProblem? { openingFailure?.problem }

    func lectureFailure(for recording: RecmanRecording) -> (action: OpenAction, problem: RecordingsProblem)? {
        guard let failure = openingFailure, failure.id == RecordingsStudyState.identity(recording) else { return nil }
        return (failure.action, failure.problem)
    }

    func isOpeningLecture(_ recording: RecmanRecording) -> Bool {
        access == .ready && openingAction(for: recording) == .play
    }
    /// In-memory identity of this history, including resets within the same account.
    @Published private(set) var progressIdentity = UUID()
    private var seenHistory: RecordingsSeenHistory {
        didSet { progressIdentity = UUID() }
    }
    #if DEBUG
    /// Only the `--ui-preview --watchlist-preview` demo sets these (a fixture: no real data).
    static var previewUnseenIDs: Set<String> = []
    static var previewProgress: [String: RecordingWatchEntry] = [:]
    #endif
    private let makeSeenHistory: @MainActor (UUID?) -> RecordingsSeenHistory
    private var historyResetTask: Task<Void, Never>?
    private var historyRevision: [RecmanCourseKey: Int] = [:]
    private var pendingAcknowledgements: [UUID: RecmanCourseKey] = [:]
    /// Coalesce repeated clicks while the same IDs are being committed; no duplicate task queue.
    private var pendingAcknowledgementIDs: [RecmanCourseKey: Set<String>] = [:]
    private var legacyOwner: Int?
    private var legacySeen: RecordingsSeenStore.Legacy

    // MARK: Native playback state (#148)

    private let makePlayer: @MainActor () -> RecordingPlaying
    /// The WeBeep course list, read when a lecture starts: its course's name and picture go to
    /// macOS's Now Playing (`RecordingPlaybackMetadata`, issue #148 follow-up).
    private let courses: @MainActor () -> [RemoteCourseSummary]
    /// The WeBeep course of the last menu Play (`RecordingMenuTarget.courseID`), by recording id:
    /// the course the student clicked, used for Now Playing when two courses share an archive key.
    private var menuPlayCourse: (recordingID: String, courseID: Int64)?
    /// The Now Playing metadata of the lecture last handed to the player, so a recovery
    /// (`startPlayer` again with a fresh stream) shows the same course and picture even if the
    /// page has moved to another course meanwhile. Reused only for a recovery
    /// (`recoveredLectures`), never for a new Play of the same lecture: that one may come from
    /// another course's page, or after the course list gained the picture (the first launch
    /// after an update has none yet). Cleared when the player closes, on identity change, and
    /// replaced by the next lecture.
    private var playbackMetadata: (recordingID: String, metadata: RecordingPlaybackMetadata)?
    /// The WeBeep profile's email address, or nil: any failure is "ask the user", never an error.
    private let fetchProfileEmail: @MainActor () async -> String?
    /// Created by the first Play that has a stream, never earlier.
    private var player: RecordingPlaying?
    /// Presentation access only; never creates a player or replaces its playback callbacks.
    @Published private(set) var lecturePlayer: RecordingPlayerController?
    /// Presentation notification only, including Next from fullscreen; no playback callback is replaced.
    @Published private(set) var presentedLecture: LectureRoute?
    /// Explicit opt-in from the shell; legacy openings never inherit its fullscreen chrome.
    private var lecturePlaybackRoute: LectureRoute?
    private var lectureModelCache = LectureModelCache()
    /// The lectures whose reports are still accepted, by recording id. Filled before a `play` (the
    /// lecture it replaces reports inside that call) and cut down to the new lecture right after;
    /// emptied before the player is closed for an identity change, so the close's last report is
    /// refused instead of being written under the next account.
    private var nowPlaying: [String: RecmanRecording] = [:]
    /// The lecture last handed to the player, for recoveries that outlive a newer Play.
    private var currentLectureID: String?
    private var activePlayerLink: URL?

    // MARK: Enhanced audio state ("Audio migliorato", see `AudioEnhancement`)

    private let makeAudioEnhancer: @MainActor () -> AudioEnhancer
    /// Created by the first lecture that reaches the player with a known account, never earlier.
    private var audioEnhancer: AudioEnhancer?
    /// The lecture on screen, its key (`AudioEnhancer.copyKey`) and its original stream: what
    /// the filter reads and what "Audio migliorato" off goes back to. Nil when no account owns
    /// it (`resumeOwner`), after close and on identity change.
    private var audioLecture: (recordingID: String, key: String, stream: RecordingStream)?
    /// The kind of local filter the player is playing `audioLecture` through; nil when it plays
    /// Webex's own stream.
    private var enhancedAudioInUse: AudioEnhancementKind?
    /// A Play with "Audio migliorato" on starts on Webex's own stream while the filter prepares
    /// the part of the lecture the student is at; this is that wait, nil when none. `address` is
    /// the filter's playlist, `generation` tells a switch that was replaced, cancelled or
    /// finished from the task still working for it (`isCurrentSwitch`), `began` is when the
    /// session started (for the log). Cleared by every path that ends the wait.
    private var pendingEnhancement: PendingEnhancement?
    private var enhancementTask: Task<Void, Never>?
    private var enhancementGeneration = 0
    private struct PendingEnhancement {
        let recordingID: String
        let kind: AudioEnhancementKind
        let key: String
        let address: URL
        let generation: Int
        let began: ContinuousClock.Instant
    }
    /// How far past the current position the filter's segments must reach before the switch,
    /// so the new item does not run out of prepared audio the moment it starts.
    nonisolated static let enhancedSwitchMargin: TimeInterval = 3
    /// How many times the switch re-targets a position that moved on (a seek, a slow segment)
    /// before it gives up and leaves the lecture on Webex's audio.
    nonisolated static let enhancedSwitchAttempts = 8
    /// Where the filtered play started, for a filter that fails before anything played (the
    /// player then reports no position).
    private var enhancedStartAt: TimeInterval?
    /// Whether the student last left "Audio migliorato" on: every lecture then starts filtered.
    /// One switch for all lectures, saved like the speed.
    nonisolated static let prefersEnhancedAudioKey = "io.github.tvaccari.beepbar.recordings-enhanced-audio"
    /// The kind the student chose last (`AudioEnhancementKind.rawValue`), kept when they turn
    /// enhanced audio off so the selector's kinds and the next Play bring back "the last kind
    /// used". Read only through `resolveEnhancedAudioKind`.
    nonisolated static let enhancedAudioKindKey = "io.github.tvaccari.beepbar.recordings-enhanced-audio-kind"

    /// The kind to use for a stored value: an absent or unrecognised one is `.isolated`, what
    /// the switch did before there was a choice, so a student who had it on hears the same.
    nonisolated static func resolveEnhancedAudioKind(_ stored: String?) -> AudioEnhancementKind {
        stored.flatMap(AudioEnhancementKind.init(rawValue:)) ?? .isolated
    }

    /// What Settings shows for «Audio migliorato»: the kind the next lecture starts with, or nil
    /// for Spento. Read from the same two keys the player writes (`prefersEnhancedAudioKey`,
    /// `enhancedAudioKindKey`), so the two never disagree.
    var audioPreference: AudioEnhancementKind? {
        defaults.bool(forKey: Self.prefersEnhancedAudioKey) ? preferredEnhancedAudioKind : nil
    }

    /// Settings' «Audio migliorato» choice, written exactly as the player's selector writes it
    /// (`selectAudio`): a kind sets both keys, Spento clears only the flag and leaves the last
    /// kind. Takes effect from the next lecture; a lecture already playing keeps its own state.
    func setAudioPreference(_ kind: AudioEnhancementKind?) {
        if let kind { defaults.set(kind.rawValue, forKey: Self.enhancedAudioKindKey) }
        defaults.set(kind != nil, forKey: Self.prefersEnhancedAudioKey)
    }

    nonisolated static let controlCenterKey = "io.github.tvaccari.beepbar.control-center.v1"

    /// Defaults to the existing publication behavior; an explicit off also stops the current
    /// player's publisher and media commands, without interrupting playback or checkpoints.
    var controlCenterEnabled: Bool { defaults.object(forKey: Self.controlCenterKey) as? Bool ?? true }

    func setControlCenterEnabled(_ enabled: Bool) {
        guard enabled != controlCenterEnabled else { return }
        objectWillChange.send()
        defaults.set(enabled, forKey: Self.controlCenterKey)
        (player as? RecordingPlayerController)?.setControlCenterEnabled(enabled)
    }

    private var preferredEnhancedAudioKind: AudioEnhancementKind {
        Self.resolveEnhancedAudioKind(defaults.string(forKey: Self.enhancedAudioKindKey))
    }

    private var playbackIntent = 0
    /// Lectures that got a fresh stream since the student pressed Play (their Now Playing
    /// metadata is reused, `playbackMetadata(for:stream:)`). Not the retry budget: see
    /// `recoveryEpisode`.
    private var recoveredLectures: Set<String> = []
    /// The retry budget of the lecture on screen (#241): how many fresh streams its current
    /// failure episode has asked for and since when. An episode starts with the first recovery
    /// and ends when the recovered stream has played `RecordingStreamPolicy.stablePlayback`
    /// seconds (`playerProgress`), when the lecture is played again, closed or its identity goes
    /// away. Without the end, several sleeps in one session would use the budget up; without
    /// the bound (`episodeTimeout`), a stream that plays a few seconds and fails again would
    /// retry for ever.
    ///
    /// Two student actions also close it, because each is a new interruption and neither can
    /// loop (both need a person, not the stream): a stale start (`playerFailed`, at any age of
    /// the episode) and, once the recovered stream plays again (`resumedFrom` set), the
    /// student's own pause (`studentPaused`, set by `playerCheckpoint`): the next failure then
    /// starts a new episode with the full budget. A stream that starts, stalls and fails with no
    /// student pause in between keeps using the one budget and reaches the browser.
    private var recoveryEpisode: (lectureID: String, attempts: Int, startedAt: Date, resumedFrom: TimeInterval?, studentPaused: Bool)?
    /// The wait before the next fresh-stream attempt, if one is running (`scheduleRecovery`):
    /// kept apart from the queue so a backoff of seconds never holds up another lecture's Play.
    private var scheduledRecovery: (serial: Int, lectureID: String, task: Task<Void, Never>)?
    private var scheduledRecoverySerial = 0
    private let recoverySleep: @Sendable (TimeInterval) async throws -> Void
    private var resumePoints: RecordingResumePoints?
    /// A recovery ran with no Recordings page on screen: the browser it opened closes after it.
    private var closesBrowserWhenIdle = false

    // MARK: Listing cache and browser grace

    /// The listings of the last launches, on disk (`RecordingsListingCache`). Used only when the
    /// owner knows the site (`siteID`), so a controller with none (tests that don't opt in) never
    /// touches the disk.
    private let listingCache: RecordingsListingCache
    private let siteID: @MainActor () -> String?
    /// Whether the cache was read for the current identity. Reset by every identity change
    /// (`discardListingCache`) together with `cacheCycle`, which tells a late read it is stale.
    private var cachedListingsLoaded = false
    private var cacheCycle = 0
    /// The identity the cached lists in `listings` were read for; nil when none were. The one
    /// record `dropCachedListingsOfAnotherIdentity` compares with, whatever path changed it.
    private var cacheLoadedFor: (owner: Int, site: String)?
    private var cacheDiscards = 0
    /// How long the browser stays open after the last page leaves (see `suspend`), and the wait
    /// itself, injected so tests release it by hand (AGENTS.md: no real waits in tests).
    private let browserGracePeriod: TimeInterval
    private let browserGraceSleep: @Sendable (TimeInterval) async throws -> Void
    private var browserGraceTask: Task<Void, Never>?
    private var browserGraceSerial = 0
    /// Warm-up (`warmUp`): the browser opened ahead of a Play by a signal that predicts use, kept for
    /// `warmIdleWindow` after the last one. Memory only; every reset point clears it.
    private let warmIdleWindow: TimeInterval
    /// Nil: warm-up is off (the default, so no test reaches Low Power Mode or the network monitor).
    private let warmEnvironment: AutomaticSyncEnvironment?
    private let isAppActive: @MainActor () -> Bool
    private var lastWarmSignal: Date?
    private var warmFailedAt: Date?
    private var warmObservers: [NSObjectProtocol] = []
    private var warmStopped = false
    /// When the Webex ticket was last seen to work (a Play's stream answer, or a warm-up's
    /// renewal) and when a renewal last failed: `WebexTicketWarmPolicy`. Memory only, cleared at
    /// every reset point (`forgetWarmState`) and when the browser closes (its store goes with it).
    private var webexTicketConfirmedAt: Date?
    private var webexRenewFailedAt: Date?
    // MARK: Prepared lecture state (see `lectureIntent`)
    /// The one lecture prepared ahead: its stream (resolved without a sign-in), the account that
    /// asked and when. The item itself loads in the player's preparing engine
    /// (`RecordingPlaying.prepare`). Memory only; dropped by `forgetPrepared`.
    private struct PreparedLecture {
        let owner: Int
        let identity: String
        let stream: RecordingStream
        let at: Date
    }
    private var preparedLecture: PreparedLecture?
    private var lastPrepareStartedAt: Date?
    /// The prepare the worker runs now, as its own task so a Play of another lecture can stop it.
    private var runningPrepare: (identity: String, task: Task<RecordingStream, Error>)?
    private var preparedExpiry: Task<Void, Never>?
    private var intentTask: Task<Void, Never>?
    private var intentSerial = 0
    /// How long the pointer rests before an intent counts, how long a preparation is kept, the
    /// shortest time between two hover-started preparations, and the clock the first and the
    /// second wait on (tests pass a controlled sleeper).
    let intentDwell: TimeInterval
    let prepareTimeToLive: TimeInterval
    let prepareMinimumInterval: TimeInterval
    private let prepareSleep: @Sendable (TimeInterval) async throws -> Void
    private(set) var preparesStarted = 0
    private let notificationCenter: NotificationCenter
    private let workspaceNotificationCenter: NotificationCenter
    private(set) var warmUpsStarted = 0
    /// Whether the latest Play found the browser already open (warm) or had to open it (cold).
    private(set) var lastPlayFoundWarmSession: Bool?
    /// Home and the course pages come and go in the shell: leaving one for another, or for a
    /// minute's other work, must not pay WebKit's start and the archive's entry again.
    nonisolated static let browserGraceDefault: TimeInterval = 60
    /// Cancels the running `.learn` lookup when something else is queued (see `queue`).
    private func cancelLearnIfBlocking() {
        if runningLearn != nil, queue.contains(where: { if case .learn = $0 { false } else if case .prepare = $0 { false } else { true } }) { runningLearn?.cancel() }
    }
    /// The lookup of an added lesson's details, if one is running: a Play cancels it, so a Play
    /// never waits behind it.
    private var runningLearn: Task<RecordingStream, Error>?
    /// The generation of a recovery or Play executing outside the queue. An invalidated
    /// worker must neither keep the browser alive nor clear a newer worker's running state.
    private var runningRecoveryGeneration: Int?
    /// The lecture and item (`start`, see `lectureStarts`) of the recovery the worker runs now;
    /// meaningful only while `runningRecoveryGeneration == generation`. `playerFailed` reads it,
    /// with the queue, so a second failure report of the item whose recovery is pending queues
    /// nothing (RB-002), while a failure of a newer item of the same lecture still gets its own
    /// recovery (RB-101).
    private var runningRecovery: (lectureID: String, start: Int)?
    /// Counts the items handed to the player (`startPlayer`). A recovery carries the count of
    /// the item that failed and gives up once another item replaced it: a recovery that already
    /// resumed the lecture natively must never be closed in favour of the browser (RB-002), and
    /// a recovery of an item replaced by a Play again must not restart the lecture over the new
    /// one (`aStaleRecoveryNeverReplacesTheNewerItemOfTheSameLecture`).
    private var lectureStarts = 0
    private var runningPlayGeneration: Int?
    /// The Play lookup the worker is running now (`drain`), as its own task, so a newer Play can
    /// stop it instead of queueing behind it (issue #194): the lookup may sit in the interactive
    /// Webex sign-in, which waits for the student with no deadline, and a superseded result is
    /// thrown away anyway (`request == openingRequest`). Cancelling it ends the browser operation
    /// (`RecmanWebSession.stream`, its sign-in window included) with `CancellationError`, which
    /// `drain` skips like any superseded request.
    private var runningPlay: (request: Int, task: Task<Void, Error>)?
    private var runningLink: Task<URL, Error>?

    // MARK: Menu bar Play state

    /// The Play a click on a course's menu line started (`playFromMenu`), until it reaches the
    /// player or the browser fallback, fails, or a newer click replaces it. Only this Play's
    /// failure may call `onMenuPlayNeedsPage`: a window Play's failure is shown on the page the
    /// student is looking at. Cleared by any newer `open` and by `invalidate` (its job is gone).
    private var menuPlay: (request: Int, key: RecmanCourseKey)?
    /// A menu Play failed with no Recordings page on screen (the Polimi session lapsed, or the
    /// lecture can't be opened): the owner shows that course's page, where the usual message or
    /// "Accedi con Polimi" explains it. Set by `WeBeepAuthenticationController` (package P3);
    /// called on the main actor, never for a window Play.
    var onMenuPlayNeedsPage: (@MainActor (RecmanCourseKey) -> Void)?

    // MARK: Watch progress state

    /// What the window draws of watch progress. Separate from this controller so a tick doesn't
    /// re-evaluate every view observing the controller (see the model's comment).
    let watchProgress = RecordingsWatchProgressModel()
    /// The playing session of each lecture in `nowPlaying`, by recording id. Memory only. A
    /// session is the unit of the un-tick crossing rule, so it survives a recovery and a Play
    /// again of the same lecture (neither is an end) and goes when the lecture ends.
    private var sessions: [String: LiveWatchSession] = [:]
    /// Numbers sessions, so a failed checkpoint is superseded only by a later one of its session.
    private var sessionSerial = 0
    /// The recording id handed to `player.play` while that call runs, nil otherwise. The player
    /// reports the lecture it replaces synchronously inside `play`, before anything else changes:
    /// this is the only way that report can tell a different lecture (an end) from the same one
    /// re-played (recovery, Play again), which is not an end. Main actor only.
    private var pendingPlayID: String?
    /// The tail of the serial chain of progress writes. Separate tasks calling an actor are not
    /// ordered, so each write awaits the previous one: a tick, an un-tick and a close must commit
    /// in the order they happened. Never cancelled by closing the page or the player: the store
    /// refuses an event from a cancelled task (`RecordingsSeenHistory.applyProgress`), and a final
    /// checkpoint must not be lost. A reset drops it; the invalidated actor refuses what's queued.
    private var progressChain: Task<Void, Never>?
    /// Checkpoints whose save failed (a disk error), by session serial: retried before the next
    /// checkpoint, never with a timer and never with a banner, at most `maxUnsavedCheckpoints`.
    /// A newer checkpoint of the same session supersedes the old one (its session includes
    /// everything the old one saw), so this holds at most one event per session.
    ///
    /// A retry runs *after* writes queued since the failure, so it is out of order by design.
    /// An older position must not come back: a retried checkpoint overtaken by a newer one of
    /// the same recording keeps only its completion (`latestCheckpoint`). An un-tick in between
    /// is handled by `untickCounts`: the retried session's crossing is forgotten, so an old close
    /// can't undo the student's later choice.
    private var unsavedCheckpoints: [Int: UnsavedCheckpoint] = [:]
    /// The order of player checkpoints, and the latest one per identity: a failed save retried
    /// after a newer checkpoint of the same recording must not bring back its older position.
    private var checkpointSequence = 0
    private var latestCheckpoint: [String: Int] = [:]
    /// How many un-ticks were queued per identity in this account's lifetime. A checkpoint
    /// records the count when queued; a retry that finds it changed was overtaken by an un-tick.
    private var untickCounts: [String: Int] = [:]
    private var pendingBookmarkRemoval: [String: Int] = [:]
    /// A Watchlist tick can remove only the bookmark it was started with. An explicit membership
    /// change, an un-tick or a reset supersedes that intent while the progress save is pending.
    private var pendingWatchlistTickRemoval: [String: UUID] = [:]
    /// The bulk save that holds each course's lock (`watchProgress.pendingCourses`). Only that
    /// save releases it, also when it stops at an identity change that resets nothing (the
    /// WeBeep account changing with no saved Polimi session): without this the whole course
    /// would stay disabled until the next reset. A save superseded by a reset finds another
    /// token, or none, and leaves the new account's locks alone.
    private var bulkTokens: [RecmanCourseKey: UUID] = [:]
    /// The last saved summary of each course, for the menu bar (package F reads it through
    /// `onWatchSummaryChange` and `storedWatchSummaries(in:owner:)`). Changes only when a listing
    /// is published or a progress write commits, never on a tick: the in-memory position moves
    /// only `watchProgress.summaries`. A course absent here is unknown, never "0/0".
    ///
    /// `[:]` before the first store in this launch does NOT mean "no summaries": the saved ones
    /// are read lazily, at the first change (`storeWatchSummary`). The menu must seed itself from
    /// `storedWatchSummaries(in:owner:)` and take pushes as updates; only the `[:]` pushed by a
    /// reset (`forgetSeen`) means the account's summaries are gone.
    private(set) var watchSummaries: [RecmanCourseKey: CourseWatchSummary] = [:] {
        didSet {
            guard watchSummaries != oldValue else { return }
            // The stored totals decide which linked lessons show (`manualLessons`).
            if storedManualLessons.lessons.contains(where: { WeBeepLinkedRecordings.isLinked(id: $0.id) }) {
                manualInputsRevision &+= 1
                objectWillChange.send()
            }
            onWatchSummaryChange?(watchSummaries)
        }
    }
    /// Pushed from the main actor whenever `watchSummaries` changes (the pattern of
    /// `WeBeepAuthenticationController.onMenuBarIconChange`): the menu never asks this
    /// controller from an AppKit callback. Each push is the full dictionary of courses known *in
    /// this controller*; see `watchSummaries` for why the first one is not the whole picture
    /// unless it follows a read of the saved summaries.
    var onWatchSummaryChange: (@MainActor ([RecmanCourseKey: CourseWatchSummary]) -> Void)?
    /// The account `watchSummaries` was read for; nil until the first use with a known account.
    private var watchSummaryOwner: Int?

    /// The Polimi address in use for the Webex sign-in: the one the student typed, the one the
    /// session file holds, or (product decision 2026-10-11) the WeBeep profile's, taken as
    /// confirmed without a confirmation step (`learnEmail`). Lives in the session file.
    @Published private(set) var confirmedEmail: PolimiEmail? = nil
    /// Whether `confirmedEmail` was taken from the WeBeep profile in this session (the Settings
    /// field says so, and the Play diagnostics log `email=profile`). False once the student
    /// edits it, and for an address read from the session file.
    @Published private(set) var emailFromProfile = false
    /// Whether the saved session was read, so `confirmedEmail` says what the file holds.
    private var emailLoaded = false
    /// The student changed or removed the address in this launch: it wins over what a late read
    /// finds, and the profile is not asked again.
    private var emailEditedByUser = false
    /// Bumped whenever the session (and so the email) is discarded: a late profile answer or
    /// read from before it is dropped.
    private var emailEpoch = 0
    /// The profile was asked (or is being asked) in this epoch: a failed or empty answer is not
    /// asked again at every Settings appearance or Play.
    private var suggestionAttempted = false
    /// The one profile lookup of the current epoch, shared by the Settings field and Play so a
    /// Play that starts while the Settings row is already asking waits for the same answer
    /// instead of going on without an address.
    private var emailLookup: (epoch: Int, task: Task<Void, Never>)?
    /// The WeBeep account the in-memory address (or the profile lookup) belongs to. Needed because
    /// an address can exist before any Polimi session does (the Settings field or a Play read the
    /// profile, or the student typed one, while the Polimi sign-in never completed): then
    /// `sessionOwner` is nil, and without this an account change would keep the previous
    /// account's address and send it to Webex for the new one (PR #152 review, P0).
    private var emailAccount: Int?
    /// The session-file deletion in flight (a discard or its retry), so a read while it runs
    /// doesn't enqueue another one. Its id tells a finished deletion whether it is still the
    /// tracked one.
    private var sessionDeletion: Int?
    private var sessionDeletions = 0

    private let makeBrowser: @MainActor () -> RecmanBrowsing
    private let store: RecordingsSessionStore
    /// Every run-time read, write and delete of the session file goes through here.
    private let vault: RecmanSessionVault
    private let defaults: UserDefaults
    private let ownerUserID: @MainActor () -> Int?
    private let isAvailable: @MainActor () -> Bool
    private let openURL: @MainActor (URL) -> Void
    private let copy: @MainActor (URL) -> Void
    private let now: () -> Date
    private let log = Logger(subsystem: "io.github.tvaccari.beepbar", category: "recordings")

    private var browser: RecmanBrowsing?
    /// The WeBeep account the cookies in the browser belong to: read from the saved session, or
    /// the account connected when the user signed in. The session is saved under this id only.
    private var sessionOwner: Int?

    /// A Polimi session handed over by the WeBeep sign-in (#234): the `polimi.it` cookies that
    /// window's store held when the token arrived, which Polimi's single sign-on accepts for the
    /// archive without a second login (checked live, 2026-11-15).
    ///
    /// Invariants, each guarded by `RecordingsControllerTests`:
    /// - **Memory only.** Nothing is written when it is offered. `recordings-session.plist` is
    ///   written only by `saveSession`, after the archive was actually entered with it, so the
    ///   ten days of that file start there.
    /// - **Bound to one identity.** It names the WeBeep account it was made for (`owner`, the
    ///   verified one) and the vault epoch at delivery; `usableCandidate` drops it when the
    ///   feature is off, the account is not that owner or the epoch moved.
    /// - **Used once.** Taken the moment a browser is opened with it (`consumeCandidate`) and
    ///   also dropped by a successful save (the file then holds a newer session), turn-off, an
    ///   account change and logout. A failed entry therefore never retries with it.
    /// - It only stands in for the saved file's cookies in `savedCookies`; it never touches the
    ///   file, the discard flag or the quit path.
    private struct SessionCandidate {
        let serial: Int
        let cookies: [HTTPCookie]
        let owner: Int
        var epoch: Int
    }
    private var sessionCandidate: SessionCandidate?
    private var sessionCandidates = 0
    /// The saved session as read for the current opening cycle, shared by the first visit's check,
    /// the worker and a sign-in so the file is read once, not once per caller. Forgotten when the
    /// browser closes (the next opening reads again), when the file is discarded, after a save
    /// wrote new cookies, and after a read error (kept for the next try).
    private var sessionLoad: (id: Int, task: Task<[HTTPCookie], Never>)?
    /// Identifies each read, so a failed one clears the cache only if it is still the cached one.
    private var sessionLoads = 0
    /// The first visit's check of the saved session, while it is reading the file. Until it answers
    /// nothing opens the browser: without a reusable session the page asks for a sign-in instead,
    /// as when the check was synchronous. Sign-in, turn-off and an account change supersede it.
    private var initialSessionCheck: Int?
    /// Identifies each first-visit check, so a superseded one can't apply its answer.
    private var initialSessionChecks = 0
    /// Webex players already found, so opening a recording again is instant. Bounded (#100): it
    /// used to grow with every recording opened until the feature was turned off.
    private var playbackURLs: BoundedCache<String, URL>
    /// Player links of lectures Played in this session (account-scoped, expiring): a repeat Play
    /// goes straight to the Webex stream API and skips the Recman archive (`PlayerLinkMemory`).
    /// Cleared with `playbackURLs` wherever the account or the feature resets.
    private var playerLinks = PlayerLinkMemory(capacity: RecordingsController.playbackURLCapacity)

    private enum Job: Equatable {
        case list(RecmanCourseKey)
        case open(RecmanRecording, OpenAction, Int)
        /// A lecture in the player went wrong (#148): not a click, so it changes no spinner.
        /// `start` is `lectureStarts` when the failure was reported: which item failed.
        case recover(RecmanRecording, Recovery, start: Int)
        /// What Webex says about a lesson just added by link (its date and length), for the
        /// account `owner` (#289). Quiet and best effort: see `learnAddedLesson`.
        case learn(String, owner: Int)
        /// Open the browser and enter the archive ahead of a Play (`warmUp`). Quiet: whatever goes
        /// wrong is dropped, never shown, and no window can open.
        case warm
        /// Resolve a lecture's stream and load its item paused, ahead of a Play the student has
        /// shown an intent for (`lectureIntent`). Quiet like `.warm`: marks nothing opened, shows
        /// nothing, opens no window and signs in nowhere. `owner` is the account that asked.
        case prepare(RecmanRecording, owner: Int)
    }

    /// What to do about a lecture that failed in the player.
    enum Recovery: Equatable {
        /// Resolve the stream again and resume at this position: its address expired or the
        /// connection dropped.
        case freshStream(at: TimeInterval)
        /// Open the player link in the browser.
        case browser
    }
    /// Every click, including a cached player, replaces older Play/Copy effects and errors.
    private var openingRequest = 0
    private var queue: [Job] = []
    {
        // A quiet `.learn` lookup (#289) can hold the serial worker for up to a minute on a stalled
        // Webex: anything else queued is something the student asked for, so it never waits
        // behind it. Covers every `open` action, listings and recoveries in one place.
        didSet { cancelLearnIfBlocking() }
    }
    private var runningKey: RecmanCourseKey?
    private var worker: Task<Void, Never>?
    private var signInTask: Task<Void, Never>?
    private var generation = 0
    private var visiblePages = 0
    private var windowMinimized = false
    private var browserSessionSaved = false
    private var hasCheckedInitialSession = false
    /// The courses the page last asked for, reloaded after a sign-in.
    private var pageKeys: [RecmanCourseKey] = []
    private var selectedKey: RecmanCourseKey?
    /// The course whose list is on screen, for "leaving it marks its new recordings as read"
    /// (#238). Unlike `selectedKey`, which stays as the page's last request while the page is
    /// closed (a sign-in reloads it), this is cleared as soon as the student stops looking at
    /// the course: otherwise recordings that arrive while the window is closed would be
    /// acknowledged later without ever having been shown.
    private var openCourse: RecmanCourseKey?

    // MARK: Sync refresh state

    /// One caller of `refreshForSync` still waiting for its courses.
    private struct BackgroundWaiter {
        /// Its courses not finished yet: queued (by it or by the page) or in flight.
        var pending: Set<RecmanCourseKey>
        /// The courses it appended to the queue itself, the only ones a cancellation may drop.
        var added: Set<RecmanCourseKey>
        var newlyPublished = 0
        var failedKeys = 0
        /// Nil only between registration and the moment the caller starts waiting (no
        /// suspension point in between today; `backgroundResults` covers it regardless).
        var continuation: CheckedContinuation<RecordingsSyncOutcome, Never>?
    }
    /// The callers of `refreshForSync` still waiting, by id. Every way out goes through
    /// `resolveBackground`, which removes the entry before resuming: that is what makes each
    /// continuation resume exactly once.
    private var backgroundWaiters: [Int: BackgroundWaiter] = [:]
    /// Outcomes decided before their caller attached its continuation; taken when it does.
    private var backgroundResults: [Int: RecordingsSyncOutcome] = [:]
    private var backgroundWaiterSerial = 0
    /// Sync refreshes in a row that ended with Polimi not answering. A refresh nobody asked for
    /// raises the page banner only from the third one on (`automaticFailuresBeforeBanner`): one
    /// timeout after a sync is noise, not news. Any list that loads resets it.
    private var automaticUnavailableStreak = 0
    static let automaticFailuresBeforeBanner = 3

    /// The courses some sync refresh is still waiting for. The page's `enqueue`, closing the
    /// window (`suspend`) and `dropQueuedListings` keep these queued: only `clearQueue` (which
    /// answers the waiters) and a cancellation of their own caller remove them.
    private var backgroundKeys: Set<RecmanCourseKey> {
        backgroundWaiters.values.reduce(into: Set<RecmanCourseKey>()) { $0.formUnion($1.pending) }
    }

    init(
        makeBrowser: @escaping @MainActor () -> RecmanBrowsing = { RecmanWebSession() },
        store: RecordingsSessionStore = .standard,
        defaults: UserDefaults,
        makeSeenHistory: (@MainActor (UUID?) -> RecordingsSeenHistory)? = nil,
        ownerUserID: @escaping @MainActor () -> Int?,
        isAvailable: @escaping @MainActor () -> Bool,
        openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        copy: @escaping @MainActor (URL) -> Void = { url in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        },
        now: @escaping () -> Date = Date.init,
        recoverySleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        makePlayer: @escaping @MainActor () -> RecordingPlaying = { RecordingPlayerController() },
        makeAudioEnhancer: @escaping @MainActor () -> AudioEnhancer = { AudioEnhancer() },
        courses: @escaping @MainActor () -> [RemoteCourseSummary] = { [] },
        fetchProfileEmail: @escaping @MainActor () async -> String? = { nil },
        listingCapacity: Int = RecordingsController.listingCapacity,
        playbackURLCapacity: Int = RecordingsController.playbackURLCapacity,
        siteID: @escaping @MainActor () -> String? = { nil },
        browserGracePeriod: TimeInterval = RecordingsController.browserGraceDefault,
        browserGraceSleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        warmIdleWindow: TimeInterval = BrowserWarmPolicy.defaultIdleWindow,
        warmEnvironment: AutomaticSyncEnvironment? = nil,
        isAppActive: @escaping @MainActor () -> Bool = { NSApp?.isActive ?? false },
        notificationCenter: NotificationCenter = .default,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        intentDwell: TimeInterval = PlaybackPreparePolicy.defaultDwell,
        prepareTimeToLive: TimeInterval = PlaybackPreparePolicy.defaultTimeToLive,
        prepareMinimumInterval: TimeInterval = PlaybackPreparePolicy.defaultMinimumInterval,
        prepareSleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.intentDwell = intentDwell
        self.prepareTimeToLive = prepareTimeToLive
        self.prepareMinimumInterval = prepareMinimumInterval
        self.prepareSleep = prepareSleep
        self.warmIdleWindow = warmIdleWindow
        self.warmEnvironment = warmEnvironment
        self.notificationCenter = notificationCenter
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.isAppActive = isAppActive
        self.siteID = siteID
        self.browserGracePeriod = browserGracePeriod
        self.browserGraceSleep = browserGraceSleep
        listingCache = RecordingsListingCache(storage: RecordingsListingCache.fileStorage(directory: store.directory))
        self.makePlayer = makePlayer
        self.recoverySleep = recoverySleep
        self.makeAudioEnhancer = makeAudioEnhancer
        self.courses = courses
        self.fetchProfileEmail = fetchProfileEmail
        listings = BoundedCache(capacity: listingCapacity)
        playbackURLs = BoundedCache(capacity: playbackURLCapacity)
        self.makeBrowser = makeBrowser
        self.store = store
        self.vault = RecmanSessionVault(storage: .init(load: { try store.load() }, save: { try store.save($0) }, delete: { try store.delete() }, expirationDate: { try store.expirationDate() }))
        let historyFactory = makeSeenHistory ?? { namespace in
            RecordingsSeenHistory(store: RecordingsSeenStore(directory: store.directory, namespace: namespace))
        }
        self.makeSeenHistory = historyFactory
        let savedNamespace = defaults.string(forKey: Self.historyNamespaceKey)
        let namespace = savedNamespace.flatMap(UUID.init(uuidString:))
        if savedNamespace != nil && namespace == nil {
            // An invalid tombstone must not fall back to the pre-reset canonical database.
            let replacement = UUID()
            defaults.set(replacement.uuidString, forKey: Self.historyNamespaceKey)
            self.seenHistory = historyFactory(replacement)
        } else {
            self.seenHistory = historyFactory(namespace)
        }
        self.defaults = defaults
        self.ownerUserID = ownerUserID
        self.isAvailable = isAvailable
        self.openURL = openURL
        self.copy = copy
        self.now = now
        // A switch left on for another university (only reachable through an old settings file)
        // counts as off: the feature exists only for Polimi.
        let enabled = Self.storedEnabled(in: defaults, isAvailable: isAvailable())
        isEnabled = enabled
        access = enabled ? .ready : .off
        legacySeen = .init(ids: enabled ? defaults.stringArray(forKey: Self.acknowledgedKey) ?? [] : [], baselines: enabled ? defaults.stringArray(forKey: Self.baselinedKey) ?? [] : [])
        if defaults.bool(forKey: Self.sessionDeletionPendingKey) {
            sessionDeletionFailed = true
            discardSessionFile()
        }
        if defaults.bool(forKey: Self.listingCacheDeletionPendingKey) { discardListingCache() }
        studyDeletionFailed = defaults.bool(forKey: Self.studyDeletionPendingKey)
        if studyDeletionFailed { retryStudyDeletion() }
        scheduleSessionExpiration()
        // A deletion that failed, or never ran because the app quit first, would otherwise leave
        // the old account's Polimi and Webex cookies and email on disk for good (#200). Off the
        // main actor, and only while the flag says there is something to delete.
        retryObsoleteSessionDeletion()
        if isEnabled { installWarmObservers() }
    }

    /// The saved switch, on unless turned off; Polimi still decides (`isAvailable`). Shared with
    /// the menu bar, which reads it at launch without creating this controller.
    static func isSwitchedOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    // MARK: Personal study state

    @Published private(set) var study = RecordingsStudyState()
    @Published private(set) var studyProblem: BilingualText?
    private var studyOwner: Int?
    private var studyLoaded = false
    private var studyUnreadable = false
    nonisolated static func studyKey(owner: Int) -> String { "io.github.tvaccari.beepbar.recordings-study.v1.\(owner)" }

    /// Lessons the student added to the Watchlist with a Webex link (`ManualWebexLesson`), owned
    /// by the same account as `study` and loaded, isolated and forgotten with it. A key of their
    /// own, not a field of `study`: a rollback to an older BeepBar re-encodes `study` without the
    /// fields it doesn't know, but never touches a key it doesn't know.
    @Published private(set) var storedManualLessons = ManualWebexLessons() { didSet { manualInputsRevision &+= 1 } }
    /// The saved manual lessons couldn't be decoded: they are shown as none and never
    /// overwritten, like an unreadable `study`.
    private var manualLessonsUnreadable = false
    nonisolated static let manualLessonsKeyPrefix = "io.github.tvaccari.beepbar.recordings-manual.v1."
    nonisolated static func manualLessonsKey(owner: Int) -> String { manualLessonsKeyPrefix + String(owner) }

    /// Forgets the watch progress saved inside every account's lessons added by link, keeping
    /// the lessons. That progress lives in the lesson (`ManualWebexLesson.progress`), not in the
    /// history whose namespace `forgetSeen` rotates, so without this it would survive turning
    /// Recordings off, a disconnect and an account change, where the specification removes
    /// progress. Every account, like that rotation. A list that can't be decoded is left as it
    /// is (never overwritten); a list without progress isn't written.
    nonisolated static func forgetManualProgress(in defaults: UserDefaults) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(manualLessonsKeyPrefix) {
            guard let data = defaults.data(forKey: key), let stored = try? PropertyListDecoder().decode(ManualWebexLessons.self, from: data) else { continue }
            let forgotten = stored.forgettingProgress()
            guard forgotten != stored, let encoded = try? PropertyListEncoder().encode(forgotten) else { continue }
            defaults.set(encoded, forKey: key)
        }
    }

    private struct WatchlistCountInputs: Equatable {
        let study: RecordingsStudyState
        let manual: ManualWebexLessons
        let visible: Set<Int64>
    }
    private var watchlistCountCache = DerivedValueCache<WatchlistCountInputs, Int>()

    /// The sidebar's count beside «Watchlist»: every row the page lists (`WatchlistModel.total`),
    /// the archive bookmarks plus the linked lessons `watchlistEntries` shows, done ones included.
    /// Being on the Watchlist is the bookmark, not the progress: a tick on the Watchlist page takes
    /// the bookmark away itself (`setWatchlisted`). Counting by progress here made a Watchlist of
    /// watched lessons read 0 (6 Dec 2026). `visibleCourseIDs` must be the page's own set (the
    /// synced courses WeBeep lists), or a pinned linked lesson counts on one side only.
    /// Cached on its inputs, so sidebar redraws don't rescan the lessons.
    func watchlistCount(visibleCourseIDs: Set<Int64> = []) -> Int {
        watchlistCountCache.value(for: .init(study: study, manual: manualLessons, visible: visibleCourseIDs)) { _ in
            study.bookmarks.count + manualLessons.lessons.count { RecordingsStudyState.showsInWatchlist($0, visibleCourseIDs: visibleCourseIDs, hiddenIDs: manualLessons.hiddenIDs) }
        }
    }

    /// Account isolation applies even when there is no saved Polimi session to invalidate.
    private func loadStudy() {
        let owner = isEnabled ? ownerUserID() : nil
        guard !studyLoaded || studyOwner != owner else { return }
        studyLoaded = true
        studyOwner = owner
        pendingBookmarkRemoval = [:]
        pendingWatchlistTickRemoval = [:]
        // Course identifiers can be shared by accounts; never carry their UI choices across owners.
        collapsedWatchlistSections.removeAll()
        study = RecordingsStudyState()
        studyProblem = nil
        studyUnreadable = false
        storedManualLessons = ManualWebexLessons()
        manualLessonsUnreadable = false
        if let owner, let data = defaults.data(forKey: Self.manualLessonsKey(owner: owner)) {
            do { storedManualLessons = try PropertyListDecoder().decode(ManualWebexLessons.self, from: data) }
            catch {
                manualLessonsUnreadable = true
                studyProblem = BilingualText("Le lezioni aggiunte con un link Webex non sono leggibili. I dati originali sono stati conservati.", "The lessons added with a Webex link couldn't be read. The original data has been preserved.")
            }
        }
        // Linked lessons hide once Recman is known to have recordings, and at launch the only
        // evidence is the saved summaries (`manualLessons`): read them with the lessons, for this
        // owner only, so the linked lessons don't show before the first listing. Skipped when
        // there are none (nothing depends on them) and cheap otherwise (one defaults read).
        if let owner, storedManualLessons.lessons.contains(where: { WeBeepLinkedRecordings.isLinked(id: $0.id) }) {
            loadWatchSummaries(owner: owner)
        }
        publishManualProgress()
        guard let owner, let data = defaults.data(forKey: Self.studyKey(owner: owner)) else { return }
        do { study = try PropertyListDecoder().decode(RecordingsStudyState.self, from: data) }
        catch {
            studyUnreadable = true
            studyProblem = BilingualText("La watchlist salvata non è leggibile. I dati originali sono stati conservati.", "The saved watchlist couldn't be read. The original data has been preserved.")
        }
    }

    /// Never overwrite unreadable saved choices or write personal data before the account is known.
    private func updateStudy(_ change: (inout RecordingsStudyState) -> Void) {
        loadStudy()
        guard isEnabled, let owner = studyOwner, owner == ownerUserID(), !studyUnreadable else { return }
        var updated = study
        change(&updated)
        guard updated != study else { return }
        do {
            let data = try PropertyListEncoder().encode(updated)
            defaults.set(data, forKey: Self.studyKey(owner: owner))
            study = updated
        } catch {
            studyProblem = BilingualText("Non è stato possibile salvare la watchlist. Riprova.", "Couldn't save the watchlist. Try again.")
        }
    }

    var canForgetStudyData: Bool { ownerUserID() != nil }

    func forgetStudyData() {
        guard let owner = ownerUserID() else { return }
        supersedeInitialSessionCheck()
        closePlayerForIdentityChange()
        invalidate()
        closeBrowser()
        forgetWarmState()
        forgetSeen()
        forgetResumePoints()
        defaults.removeObject(forKey: Self.studyKey(owner: owner))
        defaults.removeObject(forKey: Self.manualLessonsKey(owner: owner))
        // What enhanced audio remembers about this account's lectures. Never created just for
        // this: an enhancer that was never needed remembers nothing.
        cancelEnhancedSwitch(reason: "identity-change", stopSession: false)
        audioEnhancer?.removeAll()
        studyLoaded = false
        loadStudy()
        listings.removeAll()
        discardListingCache()
        playbackURLs.removeAll()
        playerLinks.removeAll()
        forgetWarmState()
        if !isEnabled { access = .off }
        else if access == .signingIn { access = .needsSignIn(nil) }
    }

    var canEditStudy: Bool { isEnabled && studyOwner != nil && !studyUnreadable }

    /// Whether a lesson can be added with a Webex link now: the account is known and neither
    /// the study state nor the saved manual lessons are unreadable.
    var canAddManualLesson: Bool { canEditStudy && !manualLessonsUnreadable }
    var manualLessonOwner: Int? { ownerUserID() }

    /// Why a Webex link wasn't added, for the sheet that asked.
    enum ManualLessonFailure: Error, Equatable {
        case invalidLink, duplicate, notEditable, saveFailed

        var message: BilingualText {
            switch self {
            case .invalidLink: BilingualText("Incolla il link di una registrazione Webex del Politecnico (politecnicomilano.webex.com).", "Paste the link of a Politecnico Webex recording (politecnicomilano.webex.com).")
            case .duplicate: BilingualText("Questa lezione è già nella watchlist.", "This lesson is already in your watchlist.")
            case .notEditable: BilingualText("La watchlist non si può modificare ora. Accedi con il tuo account WeBeep e riprova.", "The watchlist can't be changed right now. Sign in with your WeBeep account and try again.")
            case .saveFailed: BilingualText("Non è stato possibile salvare la lezione. Riprova.", "Couldn't save the lesson. Try again.")
            }
        }
    }

    /// Adds a lesson by its Webex link (`ManualWebexLessons.add`), saved before it is published,
    /// so what the Watchlist shows is what is on disk. Checks the account at the point of action:
    /// a lesson is never written under another account's key.
    @discardableResult
    func addManualLesson(link: String, title: String, courseName: String, courseID: Int64? = nil) -> Result<ManualWebexLesson, ManualLessonFailure> {
        loadStudy()
        guard canAddManualLesson, let owner = studyOwner, owner == ownerUserID() else { return .failure(.notEditable) }
        var updated = storedManualLessons
        let lesson: ManualWebexLesson
        do { lesson = try updated.add(link: link, title: title, courseName: courseName, courseID: courseID) }
        catch ManualWebexLessons.AddError.duplicate { return .failure(.duplicate) }
        catch { return .failure(.invalidLink) }
        guard saveManualLessons(updated, owner: owner) else { return .failure(.saveFailed) }
        requestAddedLessonDetails(lesson, owner: owner)
        return .success(lesson)
    }

    /// The lessons as every consumer reads them: the stored ones with the linked lessons of
    /// courses Recman has recordings for marked hidden (`LinkedLessonVisibility`). Derived from
    /// the listings (the archive's, or the disk cache's) and the stored watch summaries, never
    /// stored, so a late course list, a deselected course or a listing arriving can't leave it
    /// stale. Memoised on `manualInputsRevision` (bumped by every input's `didSet`) and the course
    /// list, so a read costs one comparison; `manualLessonsComputations` counts the real work.
    /// Writers must start from `storedManualLessons`, never from this value (`hiddenIDs` is
    /// transient and must not reach disk).
    var manualLessons: ManualWebexLessons {
        if let memo = manualLessonsMemo, memo.revision == manualInputsRevision {
            let current = courses()
            if memo.courses == current { return memo.value }
        }
        manualLessonsComputations += 1
        let value: ManualWebexLessons
        if storedManualLessons.lessons.contains(where: { WeBeepLinkedRecordings.isLinked(id: $0.id) }) {
            let keys = linkedCourseKeys()
            value = storedManualLessons.applyingVisibility { courseID in
                let key = keys[courseID] ?? nil
                let listing = key.flatMap { listings[$0] }
                return .init(hasKey: key != nil, recordings: listing?.recordings, isLoading: listing?.isLoading == true,
                             hasProblem: listing?.problem != nil, storedTotal: key.flatMap { watchSummaries[$0]?.total })
            }
        } else {
            value = storedManualLessons
        }
        manualLessonsMemo = (manualInputsRevision, courses(), value)
        return value
    }
    private var manualLessonsMemo: (revision: Int, courses: [RemoteCourseSummary], value: ManualWebexLessons)?
    private(set) var manualLessonsComputations = 0
    /// Bumped when the stored lessons, the listings or the stored summaries change: the inputs of
    /// `manualLessons`. A summary change also sends `objectWillChange`, so views that read `manualLessons` redraw
    /// (summaries are not otherwise published); only while linked lessons exist.
    private(set) var manualInputsRevision = 0

    /// Each course's Recman key, kept while the course list is the same: working one out takes
    /// regular expressions, and `manualLessons` is read often.
    private func linkedCourseKeys() -> [Int64: RecmanCourseKey?] {
        let current = courses()
        if let memo = courseKeyMemo, memo.courses == current { return memo.keys }
        let keys = Dictionary(current.map { ($0.id, RecmanCourseKey(course: $0)) }, uniquingKeysWith: { first, _ in first })
        courseKeyMemo = (current, keys)
        return keys
    }
    private var courseKeyMemo: (courses: [RemoteCourseSummary], keys: [Int64: RecmanCourseKey?])?

    /// Adds the recordings a sync found linked on a course's WeBeep page (`WeBeepLinkedRecordings`)
    /// to that course's lessons, as lessons added by link. Same account checks as `addManualLesson`.
    func adoptLinkedLessons(_ found: [ManualWebexLesson], coursesRead: Set<Int64> = []) {
        guard !found.isEmpty || !coursesRead.isEmpty, isEnabled else { return }
        loadStudy()
        guard canAddManualLesson, let owner = studyOwner, owner == ownerUserID() else { return }
        var updated = storedManualLessons
        guard updated.adopt(found, coursesRead: coursesRead) else { return }
        if !saveManualLessons(updated, owner: owner) { log.error("Couldn't save the recordings linked on a course page") }
    }

    /// The lesson is already saved with its added-date; this only tries to improve it, so the
    /// add never waits for Webex. Skipped unless the archive session is ready: the lookup runs on
    /// the worker with the saved cookies, and with none of Webex's the Play fills it in later.
    private func requestAddedLessonDetails(_ lesson: ManualWebexLesson, owner: Int) {
        guard isEnabled, access == .ready else { return }
        queue.append(.learn(lesson.id, owner: owner))
        if visiblePages == 0 { closesBrowserWhenIdle = true }
        startWorker()
    }

    /// Applies what Webex said about a lesson added by link, only if it is still the same lesson
    /// of the same account (deleted, account changed, feature off: dropped). Date and length
    /// only: `learn` never replaces a date or length with nothing, never a known date, and the
    /// title stays the student's (or empty until a Play, as before).
    private func applyAddedLessonDetails(id: String, owner: Int, stream: RecordingStream) {
        guard manualLessonsWriter == owner, var lesson = manualLessons.lesson(id: id),
              lesson.learn(title: nil, duration: stream.duration, recordedAt: stream.recordedAt) else { return }
        var updated = storedManualLessons
        updated.replace(lesson)
        if !saveManualLessons(updated, owner: owner) { log.error("Couldn't save what Webex said of an added lesson") }
    }

    /// Writes `updated` under `owner`'s key and publishes it; false (nothing published) when it
    /// couldn't be encoded. `updated` comes from `storedManualLessons`; the stored copy never
    /// carries `hiddenIDs` (transient, derived in `manualLessons`).
    private func saveManualLessons(_ updated: ManualWebexLessons, owner: Int) -> Bool {
        do {
            let data = try PropertyListEncoder().encode(updated)
            defaults.set(data, forKey: Self.manualLessonsKey(owner: owner))
            var stored = updated
            stored.hiddenIDs = []
            storedManualLessons = stored
            publishManualProgress()
            return true
        } catch {
            return false
        }
    }

    /// Deletes a lesson added by link, with its progress, from the course and the Watchlist.
    /// Not a bookmark toggle: the pages call it only after the student confirmed (#286).
    func deleteManualLesson(_ recording: RecmanRecording) {
        guard ManualWebexLesson.isManual(recording) else { return }
        removeManualLesson(id: recording.id)
    }

    /// Permanently removes a linked lesson. Same account checks as `addManualLesson`.
    private func removeManualLesson(id: String) {
        loadStudy()
        guard canAddManualLesson, let owner = studyOwner, owner == ownerUserID(), manualLessons.contains(id: id) else { return }
        var updated = storedManualLessons
        updated.remove(id: id)
        if !saveManualLessons(updated, owner: owner) {
            studyProblem = BilingualText("Non è stato possibile salvare la watchlist. Riprova.", "Couldn't save the watchlist. Try again.")
        }
    }

    /// The account the manual lessons on screen belong to, when it may also write them now:
    /// the lessons' owner (`studyOwner`), still the connected WeBeep account, and the one
    /// watch progress is written for (`resumeOwner`). Checked at the point of every write.
    private var manualLessonsWriter: Int? {
        guard canAddManualLesson, let owner = studyOwner, owner == ownerUserID(), owner == resumeOwner() else { return nil }
        return owner
    }

    /// Puts the manual lessons' saved progress in the window's model (`watchProgress`), so
    /// their rows show a bar and a checkbox like an archive lecture's. Their identities become
    /// known only for the account that owns them (`manualLessonsWriter`). Called whenever the
    /// lessons or the model change wholesale: loaded, saved, or the model reset.
    private func publishManualProgress() {
        guard manualLessonsWriter != nil, !manualLessons.lessons.isEmpty else { return }
        var entries: [String: RecordingWatchEntry] = [:]
        let identities = manualLessons.lessons.map { lesson -> String in
            let identity = RecordingsStudyState.identity(lesson.recording)
            entries[identity] = lesson.progress
            return identity
        }
        watchProgress.setEntries(entries, for: identities)
    }

    /// Forgets the window's progress model, then puts back the manual lessons' (which belong to
    /// the account `studyOwner` still names; another account's were dropped by `loadStudy`).
    private func resetWatchProgress() {
        watchProgress.reset()
        publishManualProgress()
    }

    /// A progress event on a manual lesson: the same rules as the store's
    /// (`RecordingWatchProgress.applyCheckpoint` / `setManual`), saved with the lessons, at once
    /// rather than on the store's write chain (they are a separate key, which nothing else
    /// writes). Like the store, nothing is written when nothing changes, and never on a tick:
    /// only checkpoints and the checkbox reach here. The lesson stays out of everything keyed by
    /// course (summaries, the menu bar, acknowledgements).
    @discardableResult
    private func applyManualProgress(_ event: RecordingProgressEvent, to recording: RecmanRecording, owner: Int, autoRemove: Bool = false) -> Bool {
        let identity = RecordingsStudyState.identity(recording)
        let isTick = event.isTick
        defer { if isTick { watchProgress.setPending(false, for: identity) } }
        guard let writer = manualLessonsWriter, writer == owner, var lesson = manualLessons.lesson(id: recording.id) else { return false }
        // An ended session's position now lives in the entry: as in `commitProgress`.
        if case .checkpoint(_, true) = event, sessions[recording.id] == nil { watchProgress.setLive(nil, for: identity) }
        let new: RecordingWatchEntry?
        switch event {
        case .checkpoint(let session, let closes): new = RecordingWatchProgress.applyCheckpoint(lesson.progress, session: session, closes: closes)
        case .manual(let done): new = RecordingWatchProgress.setManual(lesson.progress, done: done)
        case .restoreManual(let prior): new = RecordingWatchProgress.restoreManual(lesson.progress, prior: prior)
        }
        let remove = autoRemove && lesson.courseID != nil && lesson.isWatchlisted
        guard new != nil || remove else { return true }
        if let new { lesson.progress = new }
        if remove { lesson.isWatchlisted = false }
        var updated = storedManualLessons
        updated.replace(lesson)
        guard saveManualLessons(updated, owner: owner) else {
            if isTick { studyProblem = BilingualText("Non è stato possibile salvare la watchlist. Riprova.", "Couldn't save the watchlist. Try again.") }
            log.error("Couldn't save a manual lesson's progress")
            return false
        }
        return true
    }

    /// What a Play of a manual lesson learned from Webex (`ManualWebexLesson.learn`): its title
    /// when the student gave none, its length and the date it was recorded, saved so the row shows
    /// them from now on.
    /// Only from a fresh stream answer, and only for the account that owns the lesson.
    private func learnManualDetails(of recording: RecmanRecording, from stream: RecordingStream) {
        guard ManualWebexLesson.isManual(recording), let owner = manualLessonsWriter,
              var lesson = manualLessons.lesson(id: recording.id), lesson.learn(title: stream.title, duration: stream.duration, recordedAt: stream.recordedAt) else { return }
        var updated = storedManualLessons
        updated.replace(lesson)
        if !saveManualLessons(updated, owner: owner) { log.error("Couldn't save what a Play learned of a manual lesson") }
    }

    /// A manual lesson without a saved length takes the player's own (a checkpoint's `duration`),
    /// for when Webex's answer gave none usable (it once did not: the API's milliseconds were
    /// read as seconds and refused). Never replaces a length already known.
    private func learnManualLength(of recording: RecmanRecording, seconds: TimeInterval?) {
        guard let seconds, ManualWebexLesson.isManual(recording), let owner = manualLessonsWriter,
              var lesson = manualLessons.lesson(id: recording.id), lesson.durationSeconds == nil,
              lesson.learn(title: nil, duration: seconds) else { return }
        var updated = storedManualLessons
        updated.replace(lesson)
        if !saveManualLessons(updated, owner: owner) { log.error("Couldn't save a manual lesson's length") }
    }

    /// Changes membership without deleting a linked lesson or its progress.
    func toggleWatchlist(_ recording: RecmanRecording, courseName: String) {
        cancelBookmarkRemoval(RecordingsStudyState.identity(recording))
        if ManualWebexLesson.isManual(recording) {
            loadStudy()
            guard canAddManualLesson, let owner = studyOwner, owner == ownerUserID(),
                  var lesson = manualLessons.lesson(id: recording.id), lesson.courseID != nil else { return }
            lesson.isWatchlisted.toggle()
            var updated = storedManualLessons
            updated.replace(lesson)
            if !saveManualLessons(updated, owner: owner) {
                studyProblem = BilingualText("Non è stato possibile salvare la watchlist. Riprova.", "Couldn't save the watchlist. Try again.")
            }
            return
        }
        updateStudy { state in
            if state.contains(recording) { state.bookmarks.removeAll { $0.id == RecordingsStudyState.identity(recording) } }
            else { state.bookmarks.append(.init(recording: recording, courseName: courseName)) }
        }
    }

    /// Puts a lesson on the Watchlist or takes it off, idempotently (unlike `toggleWatchlist`, a
    /// repeated call changes nothing): a tick on the Watchlist page takes the lesson off, and its
    /// Undo puts back `bookmark` exactly as it was saved (course name, «unavailable»). A lesson
    /// added by link changes only its own flag, never its existence or progress (#286), and only
    /// when its course is known: one without is the Watchlist's only copy and always listed.
    /// Same account and readability checks as `toggleWatchlist`. True when the lesson now is where
    /// it was asked to be.
    @discardableResult
    func setWatchlisted(_ bookmark: RecordingsStudyState.Bookmark, _ on: Bool) -> Bool {
        cancelBookmarkRemoval(bookmark.id)
        let recording = bookmark.recording
        if ManualWebexLesson.isManual(recording) {
            loadStudy()
            guard canAddManualLesson, let owner = studyOwner, owner == ownerUserID(),
                  var lesson = manualLessons.lesson(id: recording.id), lesson.courseID != nil else { return false }
            guard lesson.isWatchlisted != on else { return true }
            lesson.isWatchlisted = on
            var updated = storedManualLessons
            updated.replace(lesson)
            if !saveManualLessons(updated, owner: owner) {
                studyProblem = BilingualText("Non è stato possibile salvare la watchlist. Riprova.", "Couldn't save the watchlist. Try again.")
                return false
            }
            return true
        }
        updateStudy { state in
            if on { if !state.contains(recording) { state.bookmarks.append(bookmark) } }
            else { state.bookmarks.removeAll { $0.id == bookmark.id } }
        }
        return study.contains(recording) == on
    }

    func selectDestination(_ destination: RecordingsDestination) {
        loadStudy()
        if !canEditStudy { study.destination = destination }
        else { updateStudy { $0.destination = destination } }
    }

    // MARK: Switch

    /// Whether the switch can be turned on: Polimi only, and once the WeBeep account is known,
    /// since the saved session is bound to it.
    var canTurnOn: Bool { isAvailable() && ownerUserID() != nil }

    /// What the switch in Settings does. Turning on starts the Polimi sign-in right away: its
    /// window appears only if Polimi asks for the user.
    func setEnabled(_ enabled: Bool) {
        if enabled {
            guard !isEnabled, canTurnOn else { return }
            isEnabled = true
            installWarmObservers()
            access = .ready
            defaults.set(true, forKey: Self.enabledKey)
            log.notice("Recordings turned on")
            signIn()
        } else {
            turnOff(preservingResumePoints: true)
            defaults.set(false, forKey: Self.enabledKey)
        }
    }

    /// Browser closed and session/history forgotten; a persisted opaque namespace prevents reuse
    /// if history cleanup fails. Account-scoped study choices and playback positions survive disabling the feature.
    /// Also called when the WeBeep account is disconnected or the university changes, whether or
    /// not the feature was on, so no session outlives the account it was made for.
    func turnOff(preservingResumePoints: Bool = false) {
        supersedeInitialSessionCheck()
        // Disabling saves the final checkpoint before clearing the playback identity.
        closePlayerForIdentityChange(preservingResumePoints: preservingResumePoints)
        invalidate()
        closeBrowser()
        isEnabled = false
        removeWarmObservers()
        access = .off
        listings.removeAll()
        listings.pin([])
        discardListingCache()
        openingFailure = nil
        playbackURLs.removeAll()
        playerLinks.removeAll()
        forgetWarmState()
        pageKeys = []
        selectedKey = nil
        forgetSeen()
        if !preservingResumePoints { forgetResumePoints() }
        forgetEmailOptOut()
        forgetExpiryNotice()
        // The filter reads this account's stream: it stops with it, and its memory goes.
        cancelEnhancedSwitch(reason: "identity-change", stopSession: false)
        audioEnhancer?.removeAll()
        studyLoaded = false
        loadStudy()
        // An explicit "off" is the user's choice and outlives a logout and a site change (#234):
        // removing it would turn the archive back on at the next login, and the first sync would
        // enter it in the background. Anything else goes back to the default (on).
        if defaults.object(forKey: Self.enabledKey) as? Bool != false {
            defaults.removeObject(forKey: Self.enabledKey)
        }
        // Logout, site change and the switch all come through here (#234).
        sessionCandidate = nil
        discardSessionFile()
    }

    // MARK: Sign-in

    /// The Polimi sign-in, from the switch or from "Accedi con Polimi". The saved session goes in
    /// first: when it is still alive, Polimi lets the browser through without a window.
    func signIn() {
        guard isEnabled, access != .signingIn else { return }
        warmStopped = false
        hasCheckedInitialSession = true
        supersedeInitialSessionCheck()
        invalidate()
        let freshSession: Bool
        if case .needsSignIn = access {
            freshSession = true
            // The student starts the sign-in themselves: they know it expired, so this expiry is
            // not notified, even if they give up (#295).
            if let owner = sessionOwner ?? ownerUserID() {
                Self.setExpiryNotice(RecordingsSessionExpiryNotice.afterUserStartedSignIn(Self.expiryNotice(in: defaults), owner: owner), in: defaults)
            }
        } else { freshSession = false }
        access = .signingIn
        let generation = self.generation
        signInTask = Task { [weak self] in await self?.runSignIn(generation, freshSession: freshSession) }
    }

    private func runSignIn(_ generation: Int, freshSession: Bool) async {
        let browser = currentBrowser()
        let saved = await savedSession()
        guard generation == self.generation else { return }
        // `freshSession` (the saved session lapsed) rules out the file only: a candidate is the
        // login the student has just made, so it is tried first and the window appears only if
        // Polimi still asks for the user (#234).
        await browser.open(cookies: saved.candidateSerial != nil || !freshSession ? saved.cookies : [])
        consumeCandidate(saved.candidateSerial)
        guard generation == self.generation else { return }
        do {
            try await browser.signIn()
        } catch {
            guard generation == self.generation else { return }
            signInTask = nil
            // Closing the window is the user's way to give up: no message for that.
            access = .needsSignIn(error is CancellationError ? nil : RecordingsProblem(error))
            log.notice("Polimi sign-in ended without the archive cancelled=\(error is CancellationError, privacy: .public)")
            if visiblePages == 0 { closeBrowser() }
            returnToReadyForCandidate()
            return
        }
        guard generation == self.generation else { return }
        signInTask = nil
        // The person who just signed in is whoever is connected to WeBeep now; a saved session's
        // owner only stands in while the account isn't known yet (offline launch).
        sessionOwner = ownerUserID() ?? sessionOwner
        access = .ready
        armExpiryNotice()
        log.notice("Polimi sign-in reached the archive")
        await saveSession(generation)
        guard generation == self.generation else { return }
        if visiblePages > 0 {
            enqueue(pageKeys, selected: selectedKey, force: true)
            releaseMinimizedBrowserIfIdle()
        } else {
            closeBrowser()
        }
    }

    /// Called when the WeBeep account becomes known or changes. A session made for another
    /// account is dropped together with what that account had seen.
    ///
    /// With no session owner (a Polimi sign-in completed while the WeBeep account was unknown,
    /// so nothing was saved), the live browser and whatever the controller holds in memory
    /// (listings, playback links, watch progress) can't be attributed to anyone: they are
    /// dropped as well, or the new account would use the previous student's Polimi login and
    /// see their lectures (#191). Only memory goes in that case: the seen history, the resume
    /// points and the session file are scoped by owner (and checked when read), and wiping
    /// them could erase the same student's progress when the account merely became known. The
    /// cost is one more "Accedi con Polimi" in that rare case. Nothing in memory, nothing done:
    /// the account becoming known at a normal launch stays free.
    func webBeepAccountChanged(to userID: Int) {
        if sessionOwner != userID { sessionExpiration = nil }
        else { publishSessionExpiration() }
        // Loading study data publishes the incoming account's manual progress into the same
        // model. Inspect the existing state first so that progress cannot invalidate the
        // session while its saved owner is still being read (#263).
        let foreignSession = sessionOwner.map { $0 != userID } ?? false
        let unattributedMemory = sessionOwner == nil && (browser != nil || !playbackURLs.isEmpty
            || !watchProgress.known.isEmpty || listings.values.contains { $0.recordings != nil && !$0.isCached })
        // A cached list is read only for a known owner, so it never makes memory unattributed;
        // read for the account that just became known when the page is already open.
        defer { if visiblePages > 0 { loadCachedListings() } }
        dropCachedListingsOfAnotherIdentity(incomingOwner: userID)
        loadStudy()
        // Before the session check: an address learned with no Polimi session yet belongs to the
        // account that was signed in then, not to this one.
        if let emailAccount, emailAccount != userID {
            log.notice("Polimi email belongs to another WeBeep account: dropped")
            resetEmail()
        }
        resumePoints = nil
        Self.forgetResumePoints(in: defaults, notOwnedBy: userID)
        // Before the guard below, which can return: a candidate made for another account must not
        // outlive the change, whether or not a session or memory is dropped (#234). The sign-in
        // delivers the new account's candidate only after this has run (`completeLogin`).
        if let owner = sessionCandidate?.owner, owner != userID { sessionCandidate = nil }
        guard foreignSession || unattributedMemory else { return }
        log.notice("Polimi session belongs to another or an unknown WeBeep account: dropped foreign=\(foreignSession, privacy: .public)")
        supersedeInitialSessionCheck()
        closePlayerForIdentityChange()
        invalidate()
        closeBrowser()
        listings.removeAll()
        // The memory held no owner (or a foreign one): what was read from disk is stale too.
        cacheCycle += 1
        cachedListingsLoaded = false
        playbackURLs.removeAll()
        playerLinks.removeAll()
        forgetWarmState()
        if foreignSession {
            discardListingCache()
            forgetSeen()
            forgetResumePoints()
            forgetEmailOptOut()
            forgetExpiryNotice()
            discardSessionFile()
        } else {
            resetWatchProgress()
        }
        if isEnabled { access = .needsSignIn(nil) }
    }

    // MARK: Listing cache

    /// Changes one listing and publishes only when it changed: `listings` is `@Published`, and a
    /// write of an identical value would redraw every page that reads it. `creating` makes the
    /// listing when there is none.
    private func updateListing(_ key: RecmanCourseKey, creating: Bool = false, _ change: (inout RecordingsListing) -> Void) {
        let existing = listings[key]
        guard var listing = existing ?? (creating ? RecordingsListing() : nil) else { return }
        change(&listing)
        if listing != existing { listings[key] = listing }
    }

    /// Who the cache belongs to: the WeBeep account and the site, or nil when either is unknown
    /// (the account is validated per launch; a saved session's owner stands in offline, as
    /// `record` does) or the feature isn't on for this site. No identity, no disk access.
    private func cacheIdentity() -> (owner: Int, site: String)? {
        guard isEnabled, isAvailable(), let site = siteID(), let owner = sessionOwner ?? ownerUserID(),
              ownerUserID() == nil || ownerUserID() == owner else { return nil }
        return (owner, site)
    }

    /// Reads the cache once per identity, off the main actor, and shows what it holds for the
    /// courses that have nothing yet. Called when a page opens and when the account becomes
    /// known. Whatever the archive or an earlier read already gave a course wins, and an answer
    /// that arrives after an identity change (`cacheCycle`) is dropped.
    private func loadCachedListings() {
        dropCachedListingsOfAnotherIdentity()
        guard !cachedListingsLoaded, access == .ready, let identity = cacheIdentity() else { return }
        cachedListingsLoaded = true
        let cycle = cacheCycle
        let cache = listingCache
        Task { [weak self] in
            let entries = await cache.load(owner: identity.owner, site: identity.site)
            guard let self, cycle == self.cacheCycle, !entries.isEmpty,
                  let current = self.cacheIdentity(), current.owner == identity.owner, current.site == identity.site else { return }
            // One publication for all courses.
            var updated = self.listings
            var changed = false
            for entry in entries {
                var listing = updated[entry.key] ?? RecordingsListing()
                guard listing.recordings == nil else { continue }
                listing.recordings = entry.recordings
                listing.updatedAt = min(entry.updatedAt, self.now())
                listing.isCached = true
                self.cacheLoadedFor = (identity.owner, identity.site)
                updated[entry.key] = listing
                changed = true
            }
            if changed { self.listings = updated }
        }
    }

    /// The single place that ties cached lists in memory to the identity they were read for: when
    /// the current identity (account or site, `cacheIdentity`, or `incomingOwner` for an account
    /// just learned) is no longer that one, or there is none, they go with the file and the read
    /// flags. Called from every entry that can show or load them (a page opening, the account
    /// becoming known), so no caller has to remember to; a list the archive gave is never touched.
    private func dropCachedListingsOfAnotherIdentity(incomingOwner: Int? = nil) {
        guard let loadedFor = cacheLoadedFor else { return }
        let current = cacheIdentity()
        let owner = incomingOwner ?? current?.owner
        guard owner != loadedFor.owner || current?.site != loadedFor.site else { return }
        let cached = listings.keys.filter { listings[$0]?.isCached == true }
        if !cached.isEmpty {
            var updated = listings
            for key in cached { updated[key] = nil }
            listings = updated
        }
        discardListingCache()
    }

    /// An identity change: what was read for the old one is stale, and the file goes (the next
    /// owner reading another's file would remove it anyway: its first line names the owner).
    ///
    /// The deletion can fail (a locked or read-only folder). The in-memory retry would be lost at
    /// quit and the file's lists would come back at the next launch, so the failure is kept as a
    /// flag, retried by `init` (`listingCacheDeletionPendingKey`). Only the newest discard clears
    /// it: an older one finishing after a newer one started must not hide the newer failure.
    private func discardListingCache() {
        cacheCycle += 1
        cachedListingsLoaded = false
        cacheLoadedFor = nil
        defaults.set(true, forKey: Self.listingCacheDeletionPendingKey)
        cacheDiscards += 1
        let id = cacheDiscards
        listingCache.discard { [weak self] deleted in
            guard deleted else { return }
            Task { @MainActor [weak self] in
                guard let self, self.cacheDiscards == id else { return }
                self.defaults.removeObject(forKey: Self.listingCacheDeletionPendingKey)
            }
        }
    }

    /// Returns once the cache's queued reads, writes and deletions have run. For tests only.
    func settleListingCache() async { await listingCache.settle() }

    // MARK: Warm-up

    /// Opens the hidden browser and enters the archive ahead of a Play, so the Play skips WebKit's
    /// start and Polimi's single sign-on and finds the session warm.
    ///
    /// Triggered only by a signal that predicts use (`BrowserWarmSignal`: the app coming to the
    /// front, the menu panel opening, a Recordings page appearing, a wake while the app is being
    /// used), never by a timer or at launch. The work is a queued `.warm` job on the same worker:
    /// it runs after a listing or a Play already in flight and never interrupts one (the browser
    /// serves one operation at a time, `RecmanWebSession.beginOperation`). It takes the listing's
    /// own background entry, which can never open a window: a Polimi session that needs the user
    /// (expired, a consent page) ends the warm-up silently, pauses warming for
    /// `BrowserWarmPolicy.failureCooldown` and leaves the sign-in to the student's next Play.
    ///
    /// The browser then stays open for `warmIdleWindow` after the last signal (`warmWindowRemaining`
    /// extends the ordinary browser grace: the same timer, `scheduleBrowserGraceClose`). A closed
    /// window, a turn-off, an account change and quit close it at once as before (`windowClosed`
    /// and the reset points, `forgetWarmState`). Skipped in Low Power Mode and on a hotspot or Low
    /// Data Mode network (`BrowserWarmPolicy`). Never logs an address or a cookie.
    func warmUp(_ signal: BrowserWarmSignal) {
        guard let environment = warmEnvironment else { return }
        let owner = ownerUserID()
        // A saved session is what there is to warm: without one the browser would open only to
        // be refused, and a student who never signed in must see no WebKit at all. A session
        // candidate waiting for its first opening is left to that opening (its file fallback).
        let context = warmGateContext(owner: owner)
        let early = BrowserWarmPolicy.earlyDecision(signal: signal, context: context)
        guard early == .warm else {
            if case .skip(let reason) = early { PlaybackDiagnostics.log.notice("warm: skipped reason=\(reason.rawValue, privacy: .public)") }
            return
        }
        // Already open or busy (a listing, a Play, a warm job): the signal only moves the close
        // out. No task and no network read on every app switch.
        // The exception: an open, idle browser whose Webex ticket is due for renewal gets a
        // `.warm` job (the archive part is then a script call), so the ticket is renewed while the
        // student is about to use Recordings, not inside the Play.
        let ticketDue = browser?.isOpen == true && worker == nil && queue.isEmpty && webexTicketDecision() == .renew
        if !ticketDue, browser?.isOpen == true || worker != nil || !queue.isEmpty {
            lastWarmSignal = now()
            if worker == nil, queue.isEmpty, !pagesHoldBrowser { scheduleBrowserGraceClose() }
            return
        }
        let generation = self.generation
        Task { @MainActor [weak self] in
            var context = context
            context.lowPowerMode = environment.isLowPowerModeEnabled()
            if !context.lowPowerMode { context.network = await environment.currentNetwork() }
            // Read again after the network was asked: the switch, the account or a Play may have moved.
            guard let self, generation == self.generation, self.isEnabled, self.access == .ready,
                  self.ownerUserID() == owner, ticketDue || self.browser?.isOpen != true, self.worker == nil, self.queue.isEmpty else { return }
            let decision = BrowserWarmPolicy.decision(signal: signal, context: context)
            if case .skip(let reason) = decision {
                PlaybackDiagnostics.log.notice("warm: skipped reason=\(reason.rawValue, privacy: .public)")
                return
            }
            self.lastWarmSignal = self.now()
            self.warmUpsStarted += 1
            self.queue.append(.warm)
            self.startWorker()
        }
    }

    /// The warm-up's gating inputs, read now (Low Power Mode and the network are read by the
    /// caller afterwards). Shared by the browser warm-up and `lectureIntent`.
    private func warmGateContext(owner: Int?) -> BrowserWarmPolicy.Context {
        BrowserWarmPolicy.Context(
            isEnabled: isEnabled && isAvailable(),
            isReady: access == .ready && owner != nil && (sessionOwner ?? owner) == owner && sessionCandidate == nil && (sessionExpiration != nil || browser?.isOpen == true),
            appIsActive: isAppActive(), pageIsVisible: visiblePages > 0, lowPowerMode: false, network: nil,
            secondsSinceFailure: warmFailedAt.map { now().timeIntervalSince($0) },
            stoppedUntilSignIn: warmStopped)
    }

    private func webexTicketDecision() -> WebexTicketWarmPolicy.Decision {
        WebexTicketWarmPolicy.decision(
            confirmedAge: webexTicketConfirmedAt.map { now().timeIntervalSince($0) },
            secondsSinceFailure: webexRenewFailedAt.map { now().timeIntervalSince($0) },
            hasEmail: confirmedEmail != nil)
    }

    /// The warm-up's second step, after the archive was entered: renews the Webex ticket when it
    /// has not been seen to work for `WebexTicketWarmPolicy.freshWindow`, so a Play finds it valid
    /// and skips the ~3.7 s hidden Webex sign-in. Names no recording and fetches no stream or link.
    /// Silent and bounded: a failure only backs off (`webexRenewFailedAt`), never stops the
    /// archive warm-up, and the renewal is capped at `WebexTicketWarmPolicy.renewalCap`, so a Play
    /// queued behind it (the worker serves one job at a time, so it joins this renewal instead of
    /// starting a second sign-in) waits no longer than the sign-in it would have run itself. Only
    /// the worker's own cancellation ends the drain.
    private func warmWebexTicket(browser: RecmanBrowsing, generation: Int) async throws {
        switch webexTicketDecision() {
        case .fresh:
            PlaybackDiagnostics.log.notice("warm: webex ticket fresh")
            return
        case .skip(let reason):
            PlaybackDiagnostics.log.notice("warm: webex ticket skipped reason=\(reason.rawValue, privacy: .public)")
            return
        case .renew: break
        }
        guard let email = confirmedEmail else { return }
        let owner = ownerUserID()
        let renewal = Task { try await browser.renewWebexTicket(email: email) }
        let cap = Task { [browserGraceSleep] in
            do { try await browserGraceSleep(WebexTicketWarmPolicy.renewalCap) } catch { return }
            renewal.cancel()
        }
        var failure: Error?
        do {
            try await withTaskCancellationHandler { try await renewal.value } onCancel: { renewal.cancel(); cap.cancel() }
            cap.cancel()
        } catch {
            cap.cancel()
            // The worker's own cancellation passes through; the cap's does not.
            if error is CancellationError, Task.isCancelled { throw error }
            failure = error
        }
        guard generation == self.generation, ownerUserID() == owner else { return }
        if let failure {
            webexRenewFailedAt = now()
            PlaybackDiagnostics.log.notice("warm: webex ticket skipped reason=renewal-failed error=\(PlaybackDiagnostics.errorName(failure), privacy: .public)")
        } else {
            webexTicketConfirmedAt = now()
            webexRenewFailedAt = nil
            PlaybackDiagnostics.log.notice("warm: webex ticket renewed")
        }
        // The sign-in leaves the web view blank: enter the archive again so a Play still finds it.
        // Best effort; a Polimi that needs the user is the next Play's to find.
        do { try await browser.warmArchive() } catch is CancellationError { throw CancellationError() } catch {}
    }

    /// Whether a visible page keeps the browser: a minimized window shows none.
    private var pagesHoldBrowser: Bool { visiblePages > 0 && !windowMinimized }

    private func installWarmObservers() {
        guard warmEnvironment != nil, warmObservers.isEmpty else { return }
        // Activation and wake are user-driven moments, observed while Recordings is on (two
        // observers, no timer). Hopped to the main actor: the blocks run on the poster's queue.
        warmObservers = [
            notificationCenter.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in self?.warmUp(.appActivated) }
            },
            workspaceNotificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in self?.warmUp(.wake) }
            },
        ]
    }

    private func removeWarmObservers() {
        for token in warmObservers { notificationCenter.removeObserver(token); workspaceNotificationCenter.removeObserver(token) }
        warmObservers = []
    }

    /// What is left of the warm window after the last signal; 0 when none was recorded.
    private func warmWindowRemaining() -> TimeInterval {
        guard let last = lastWarmSignal else { return 0 }
        return BrowserWarmPolicy.remaining(idleWindow: warmIdleWindow, elapsed: now().timeIntervalSince(last))
    }

    /// An account change, a turn-off or a reset: nothing warm outlives the identity it was for.
    private func forgetWarmState() {
        lastWarmSignal = nil
        warmFailedAt = nil
        warmStopped = false
        webexTicketConfirmedAt = nil
        webexRenewFailedAt = nil
        queue.removeAll { if case .warm = $0 { true } else { false } }
        forgetPrepared()
        lastPrepareStartedAt = nil
    }

    // MARK: Intent to play: preparing a lecture ahead

    /// The pointer rests (`hovering`) on a lecture's Play button or row, or leaves it. After
    /// `intentDwell` of rest it is a `.hover` intent; leaving, or resting on another lecture,
    /// cancels the wait, so scrolling past rows prepares nothing.
    func lectureHovered(_ recording: RecmanRecording?, hovering: Bool) {
        intentTask?.cancel()
        intentTask = nil
        intentSerial += 1
        guard hovering, let recording else { return }
        let serial = intentSerial
        let sleep = prepareSleep
        let dwell = intentDwell
        intentTask = Task { @MainActor [weak self] in
            do { try await sleep(dwell) } catch { return }
            guard let self, self.intentSerial == serial else { return }
            self.intentTask = nil
            self.lectureIntent(recording, .hover)
        }
    }

    /// The Lecture page of `recording` is on screen: the strongest signal, with no dwell.
    func lecturePageAppeared(_ recording: RecmanRecording) { lectureIntent(recording, .lecturePage) }

    /// The student is probably about to play `recording`: resolve its stream and load its item
    /// paused, so the Play finds both ready. **A prepare is not a Play.** It runs as a quiet
    /// `.prepare` job on the same worker (so it never races a listing or a Play), under the
    /// warm-up's gating (feature on, a saved session, no Low Power Mode, no hotspot or Low Data
    /// Mode network) and a rate limit, resolves the stream without any Webex sign-in
    /// (`RecmanBrowsing.prepareStream`), opens no window, and never marks the lecture opened or
    /// seen, acknowledges nothing, starts no watch session, writes no progress, touches neither
    /// Now Playing nor the clipboard. One lecture is held at a time, for `prepareTimeToLive`; a
    /// Play of it uses it (`playNatively`), a Play of another lecture drops it.
    func lectureIntent(_ recording: RecmanRecording, _ intent: PlaybackIntent) {
        guard let environment = warmEnvironment, let owner = resumeOwner() else { return }
        let identity = RecordingsStudyState.identity(recording)
        // A Play or a recovery is the real work: never queue behind or beside it.
        guard !hasPlayOrRecovery else { return }
        let early = PlaybackPreparePolicy.earlyDecision(intent: intent, context: intentContext(for: recording, owner: owner), timeToLive: prepareTimeToLive, minimumInterval: prepareMinimumInterval)
        guard early == .prepare else {
            if case .skip(let reason) = early { PlaybackDiagnostics.log.notice("prepare: skipped reason=\(reason.name, privacy: .public)") }
            return
        }
        let generation = self.generation
        Task { @MainActor [weak self] in
            guard let self else { return }
            let lowPower = environment.isLowPowerModeEnabled()
            var network: NetworkPathConditions?
            if !lowPower { network = await environment.currentNetwork() }
            // Read again after the network was asked: a Play, the account or a reset may have moved.
            guard generation == self.generation, self.resumeOwner() == owner, !self.hasPlayOrRecovery else { return }
            var current = self.intentContext(for: recording, owner: owner)
            current.gate.lowPowerMode = lowPower
            current.gate.network = network
            let decision = PlaybackPreparePolicy.decision(intent: intent, context: current, timeToLive: self.prepareTimeToLive, minimumInterval: self.prepareMinimumInterval)
            if case .skip(let reason) = decision {
                PlaybackDiagnostics.log.notice("prepare: skipped reason=\(reason.name, privacy: .public)")
                return
            }
            // One at a time: whatever another lecture had queued or running gives way to this one.
            self.queue.removeAll { if case .prepare = $0 { true } else { false } }
            if let running = self.runningPrepare, running.identity != identity { running.task.cancel() }
            self.lastPrepareStartedAt = self.now()
            self.lastWarmSignal = self.now()
            self.preparesStarted += 1
            self.queue.append(.prepare(recording, owner: owner))
            self.startWorker()
        }
    }

    private func intentContext(for recording: RecmanRecording, owner: Int) -> PlaybackPreparePolicy.Context {
        let identity = RecordingsStudyState.identity(recording)
        let held = preparedLecture.flatMap { $0.owner == owner && $0.identity == identity ? now().timeIntervalSince($0.at) : nil }
        let queued = queue.contains { job in
            if case .prepare(let other, _) = job { RecordingsStudyState.identity(other) == identity } else { false }
        }
        let inFlight: TimeInterval? = runningPrepare?.identity == identity || queued ? 0 : nil
        return PlaybackPreparePolicy.Context(
            gate: warmGateContext(owner: owner),
            secondsSinceLastPrepare: lastPrepareStartedAt.map { now().timeIntervalSince($0) },
            heldAgeOfSame: held ?? inFlight,
            isPlaying: currentLectureID == recording.id && player?.isOpen == true)
    }

    /// The worker's `.prepare` job. Silent: whatever goes wrong (a lapsed ticket, a session that
    /// needs the user, Polimi or Webex not answering, a Play taking over) drops the preparation and
    /// tells nobody; only the next Play does the work again, as it always did.
    private func runPrepare(_ recording: RecmanRecording, owner: Int, browser: RecmanBrowsing, generation: Int) async {
        let identity = RecordingsStudyState.identity(recording)
        guard resumeOwner() == owner else { return }
        let remembered = playerLinks.link(owner: owner, identity: identity, now: now())
        let lookup = Task { try await browser.prepareStream(for: recording, player: remembered) }
        runningPrepare = (identity, lookup)
        defer { if runningPrepare?.identity == identity { runningPrepare = nil } }
        let started = ContinuousClock.now
        let result: Result<RecordingStream, Error> = await withTaskCancellationHandler {
            await lookup.result
        } onCancel: {
            lookup.cancel()
        }
        guard generation == self.generation, resumeOwner() == owner, !Task.isCancelled else { return }
        switch result {
        case .failure(let error):
            let (cause, _) = Self.streamFailureCause(error)
            PlaybackDiagnostics.log.notice("prepare: dropped error=\(PlaybackDiagnostics.errorName(cause), privacy: .public)")
        case .success(let stream):
            // A newer click or intent replaced this one while it was looked up.
            guard runningPrepare?.identity == identity else { return }
            // The stream API just answered: the Webex ticket works right now, and the link is a
            // good one (the same bookkeeping a Play does after its lookup).
            webexTicketConfirmedAt = now()
            if let link = stream.player { playerLinks.store(link, owner: owner, identity: identity, now: now()) }
            let startAt = RecordingPlaybackProgress.startAt(stored: storedPosition(for: recording))
            preparedLecture = PreparedLecture(owner: owner, identity: identity, stream: stream, at: now())
            currentPlayer().prepare(stream.url, startAt: startAt, recordingID: recording.id)
            scheduleExpiry(of: identity)
            let elapsed = started.duration(to: .now)
            PlaybackDiagnostics.log.notice("prepare: ready after=\(Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000), privacy: .public)ms")
        }
    }

    /// Drops the prepared lecture when its time to live ends.
    private func scheduleExpiry(of identity: String) {
        preparedExpiry?.cancel()
        let ttl = prepareTimeToLive
        let sleep = prepareSleep
        preparedExpiry = Task { @MainActor [weak self] in
            do { try await sleep(ttl) } catch { return }
            guard let self, self.preparedLecture?.identity == identity else { return }
            PlaybackDiagnostics.log.notice("prepare: expired")
            self.forgetPrepared()
        }
    }

    /// Nothing prepared outlives its identity or its time: an account change, a turn-off, a
    /// sign-out, a reset, the browser closing or a Play of another lecture end here. Safe with
    /// nothing prepared.
    private func forgetPrepared() {
        intentTask?.cancel()
        intentTask = nil
        intentSerial += 1
        preparedExpiry?.cancel()
        preparedExpiry = nil
        runningPrepare?.task.cancel()
        runningPrepare = nil
        queue.removeAll { if case .prepare = $0 { true } else { false } }
        if preparedLecture != nil { PlaybackDiagnostics.log.notice("prepare: dropped") }
        preparedLecture = nil
        player?.discardPrepared()
    }

    /// Whether `recording` is the lecture prepared ahead and still held (for tests and views).
    func isPrepared(_ recording: RecmanRecording) -> Bool {
        guard let held = preparedLecture else { return false }
        return held.identity == RecordingsStudyState.identity(recording) && held.owner == resumeOwner()
    }

    // MARK: Page

    func pageAppeared() {
        loadStudy()
        visiblePages += 1
        loadCachedListings()
        warmUp(.pageAppeared)
        // Keep launch and disabled recordings quiet; check only the first visit, before refresh
        // can open WebKit. Later visits must preserve a session established by explicit sign-in.
        startInitialSessionCheckIfDue()
    }

    /// The first check of the saved session, when the feature is ready and none has run yet.
    private func startInitialSessionCheckIfDue() {
        guard isEnabled, access == .ready, !hasCheckedInitialSession else { return }
        let check = beginInitialSessionCheck()
        // Not tied to `generation`: closing the page while the file is read must not lose the
        // answer, or the next visit would open the browser without a session to show.
        Task { [weak self] in
            guard let self else { return }
            let cookies = await self.savedCookies()
            _ = self.answerInitialSessionCheck(check, cookies: cookies)
        }
    }

    /// Starts the one check of the saved session per launch (the page's first visit, or a sync
    /// refresh that comes first). Until it answers, `startWorker` opens nothing.
    private func beginInitialSessionCheck() -> Int {
        hasCheckedInitialSession = true
        initialSessionChecks += 1
        initialSessionCheck = initialSessionChecks
        return initialSessionChecks
    }

    private enum InitialSessionAnswer { case superseded, noSession, session }

    /// Applies the first check's answer, for the page and for a sync refresh alike.
    /// - Superseded (sign-in, turn-off, an account change) or no longer ready: nothing.
    /// - No saved session: `.needsSignIn`, and whatever was queued meanwhile is dropped (a menu
    ///   Play asks for its page; a sync refresh is answered `.needsSignIn`). No browser was or
    ///   will be created for it: the student's own "Accedi con Polimi" is the only way on.
    /// - A session: what the page asked for while the file was read is queued (no `force` to
    ///   carry over: nothing has been listed yet, so every key loads anyway), and the worker starts.
    private func answerInitialSessionCheck(_ check: Int, cookies: [HTTPCookie]) -> InitialSessionAnswer {
        guard initialSessionCheck == check else { return .superseded }
        initialSessionCheck = nil
        guard isEnabled, access == .ready else { return .superseded }
        if cookies.isEmpty {
            // A menu Play queued while the file was read can't run without a session.
            let needsPage = takeMenuPlayNeedingPage(failing: nil, queued: true)
            clearQueue(background: .needsSignIn)
            access = .needsSignIn(nil)
            if let needsPage { onMenuPlayNeedsPage?(needsPage) }
            return .noSession
        }
        if visiblePages > 0 { enqueue(pageKeys, selected: selectedKey, force: false) }
        startWorker()
        return .session
    }

    /// Deferred by one main-actor turn: a language switch rebuilds the page, which disappears and
    /// appears again at once, and that must not drop the browser and its live session.
    func pageDisappeared() {
        visiblePages = max(0, visiblePages - 1)
        Task { @MainActor [weak self] in
            guard let self, self.visiblePages == 0 else { return }
            // After the deferral: a language switch's disappear/appear is not leaving the course.
            self.leaveOpenCourse()
            self.suspend(keepingBrowserForGrace: true)
        }
    }

    /// The configuration window closed: whatever SwiftUI reports later, no page is visible.
    /// Deliberately leaves the player alone: a lecture keeps playing with this window closed
    /// (`suspend` stops only requests and the browser, and the stream needs neither; a Play or a
    /// recovery still finding its stream finishes first).
    func windowClosed() {
        windowMinimized = false
        visiblePages = 0
        leaveOpenCourse()
        // No grace: with the window closed nobody is coming straight back.
        suspend()
    }

    /// Back to quiet: requests stop and the browser goes, while the lists stay in memory so the
    /// page shows them at once next time. A sign-in on screen is left alone: the user may be
    /// typing in it with BeepBar's window closed.
    ///
    /// A lecture the student asked to watch is the exception (`hasPlayOrRecovery`):
    /// - a recovery (waiting for its backoff, queued or running): the student is watching a lecture that stopped, and
    ///   cancelling its fresh stream because a window closed would leave it paused and silent
    ///   with its retries spent;
    /// - a Play (queued or running), from the window or from the menu bar line: the student
    ///   asked for that lecture, and closing Settings does not stop a lecture (the player
    ///   already outlives the window), so it doesn't stop one that is about to start either.
    ///   Before the menu bar Play this closed-window case cancelled a window Play in flight;
    ///   now a window Play pressed just before closing the window still starts.
    /// A sync refresh still waiting (`backgroundWaiters`) is the third exception: it was never
    /// the page's, so closing the window doesn't cancel it either.
    /// Only the listings the page alone wanted and the other clicks (Open in browser, Copy link)
    /// are dropped then; the browser closes when the queue has drained (`closesBrowserWhenIdle`).
    ///
    /// `keepingBrowserForGrace` (a page left, the window still open): the requests stop as above,
    /// but a browser that is ready stays open for `browserGracePeriod`, so going to another page
    /// and back doesn't start WebKit and enter the archive again (seconds, measured). Not when
    /// access isn't `.ready` (a candidate session waits for the browser to be closed), and never
    /// for `windowClosed`, which closes it now as before.
    private func suspend(keepingBrowserForGrace grace: Bool = false) {
        guard access != .signingIn else { return }
        if hasPlayOrRecovery || hasBackgroundRequest {
            dropQueuedListings()
            dropQueuedOpenings()
            closesBrowserWhenIdle = true
            return
        }
        invalidate()
        if grace, browser != nil, access == .ready, browserGracePeriod > 0 { scheduleBrowserGraceClose() }
        else { closeBrowser() }
        returnToReadyForCandidate()
    }

    /// Closes the browser `browserGracePeriod` from now unless something took it back. Replaces an
    /// earlier timer; `closeBrowser` cancels it, so every other way of closing wins at once.
    private func scheduleBrowserGraceClose() {
        browserGraceTask?.cancel()
        browserGraceSerial += 1
        let serial = browserGraceSerial
        let sleep = browserGraceSleep
        // The longer of the ordinary grace and what is left of the warm window, so leaving a page
        // does not cut a warm browser short (`warmUp`).
        // A minimized window shows no page: the warm window alone decides (`releaseMinimizedBrowserIfIdle`).
        let period = windowMinimized && visiblePages > 0 ? warmWindowRemaining() : max(browserGracePeriod, warmWindowRemaining())
        browserGraceTask = Task { [weak self] in
            do { try await sleep(period) } catch { return }
            guard let self, self.browserGraceSerial == serial else { return }
            self.browserGraceTask = nil
            // A page that came back, a worker, a sign-in, a Play or a recovery is using the
            // browser (or has its own way to close it: `closesBrowserWhenIdle`, the next
            // `suspend`): nothing to do here.
            guard !self.pagesHoldBrowser, self.visiblePages == 0 || self.browserSessionSaved, self.worker == nil, self.queue.isEmpty, self.signInTask == nil,
                  self.access == .ready, !self.hasPlayOrRecovery else { return }
            self.closeBrowser()
        }
    }

    /// Whether a sync refresh is still waiting for its courses (`refreshForSync`).
    private var hasBackgroundRequest: Bool { !backgroundWaiters.isEmpty }

    /// Whether a recovery or a Play is queued or running: work for a lecture the student asked
    /// to watch, which closing the window must not cancel (`suspend`).
    private var hasPlayOrRecovery: Bool {
        // A recovery waiting out its backoff counts: it is the same student's lecture (#241).
        scheduledRecovery != nil || runningRecoveryGeneration == generation || runningPlayGeneration == generation || queue.contains { job in
            switch job {
            case .recover, .open(_, .play, _): true
            case .list, .open, .learn, .warm, .prepare: false
            }
        }
    }

    /// Removes the listings still waiting (not the one in flight) and their spinners, except
    /// those a sync refresh is waiting for (`backgroundKeys`): they were never the page's to drop.
    private func dropQueuedListings() {
        let kept = backgroundKeys
        let dropped: (Job) -> Bool = { job in
            if case .list(let key) = job { !kept.contains(key) } else { false }
        }
        for job in queue where dropped(job) {
            if case .list(let key) = job, key != runningKey { updateListing(key) { $0.isLoading = false } }
        }
        queue.removeAll(where: dropped)
    }

    /// Removes the clicks still waiting other than a Play (Open in browser, Copy link) and their
    /// spinner: with the window closed nobody is waiting for them, and they would otherwise open a
    /// browser or a sign-in window after the work ahead of them (PR #152 review). A queued Play is
    /// kept: closing the window doesn't cancel a lecture the student asked for (see `suspend`).
    /// The one in flight, if any, finishes, as it did before the recovery exception.
    private func dropQueuedOpenings() {
        let dropped: (Job) -> Bool = { job in
            if case .open(_, let action, _) = job { action != .play } else { false }
        }
        for job in queue where dropped(job) {
            if case .open(let recording, _, _) = job, openingRecordingID == recording.id { opening = nil }
        }
        queue.removeAll(where: dropped)
    }

    /// Brings the page's courses up to date: `selected` first, then the others, which only feed
    /// their badges. A course loaded in the last few minutes is skipped unless `force` (the
    /// refresh button), so moving around the page doesn't keep asking Polimi.
    ///
    /// `showing` is false while the page shows only the sign-in screen (no session and an empty
    /// Watchlist, `RecordingsPresentation.showsBrowser`): `selected` is then still loaded first
    /// after a sign-in, but its list is not on screen, so it is not the open course and leaving
    /// the page acknowledges nothing (#238 review).
    func refresh(_ keys: [RecmanCourseKey], selected: RecmanCourseKey?, force: Bool = false, showing: Bool = true) {
        guard isEnabled, visiblePages > 0 else { return }
        pageKeys = keys
        selectedKey = selected
        let shown = showing ? selected : nil
        if openCourse != shown {
            leaveOpenCourse()
            openCourse = shown
        }
        // What the page shows is never evicted, so going back to one of its courses is immediate.
        // Compared first: `listings` is published, and an unchanged page must not redraw.
        let onPage = Set(keys + [selected].compactMap { $0 })
        if listings.pinnedKeys != onPage { listings.pin(onPage) }
        guard access == .ready else { return }
        loadCachedListings()
        startInitialSessionCheckIfDue()
        // The initial check enqueues these keys itself once it knows a session exists.
        guard initialSessionCheck == nil else { return }
        enqueue(keys, selected: selected, force: force)
    }

    func listing(for key: RecmanCourseKey) -> RecordingsListing? {
        listings[key]
    }

    // MARK: Opening

    /// Plays the recording in BeepBar's own player; when that isn't possible, opens its Webex
    /// player in the default browser, as Play did before native playback.
    ///
    /// Inside the new shell every Play goes through `shellLectureOpener`, which navigates to
    /// the Lecture page and plays inline there, as the mockup does (owner decision, 5 Dec 2026).
    /// The separate player window is only the fallback for hosts without the shell.
    func play(_ recording: RecmanRecording, courseID: Int64? = nil) {
        if let shellLectureOpener { shellLectureOpener(recording, courseID); return }
        open(recording, .play)
    }

    /// The explicit «Play in a separate window» menu item: skips the shell's lecture page.
    func playInSeparateWindow(_ recording: RecmanRecording) { open(recording, .play) }

    /// Set by `BeepbarShellView` while it is on screen: opens the Lecture page and starts inline playback.
    var shellLectureOpener: (@MainActor (RecmanRecording, Int64?) -> Void)?

    /// Shell-only playback, preserving the selected Moodle scope through recovery/audio changes.
    func playFromLecture(_ route: LectureRoute) {
        guard route.owner == manualLessonOwner else { return }
        if currentLectureID != route.recording.id { player?.pause() }
        (player as? RecordingPlayerController)?.returnToInlineVideo()
        open(route.recording, .play, lectureRoute: route)
    }

    /// «Prossime lezioni» reads the selected course's loaded archive (`lectureModel(for:)` never
    /// loads anything). A lecture opened from Home or the Watchlist arrives without that listing,
    /// so the list was empty (#335, bug 18): ask for it, once, behind whatever is already queued.
    /// Uses the background enqueue so it never replaces a page's own listings or acknowledges anything.
    func ensureLectureScope(_ route: LectureRoute) {
        guard isEnabled, access == .ready, route.owner == manualLessonOwner,
              let course = courses().first(where: { $0.id == route.courseID }),
              let key = RecmanCourseKey(course: course),
              listings[key]?.recordings == nil, listings[key]?.isLoading != true else { return }
        enqueueBackground([key])
    }

    /// Leaving the shell lecture invalidates outstanding resolution/recovery before closing the
    /// engine, so a late sign-in or stream response cannot restart invisible playback (#335).
    func leaveInlineLecture(_ route: LectureRoute) {
        guard lecturePlaybackRoute == route else { return }
        lecturePlaybackRoute = nil
        presentedLecture = nil
        copiedRecordingIdentity = nil
        openingRequest += 1
        playbackIntent += 1
        cancelScheduledRecovery()
        runningPlay?.task.cancel()
        queue.removeAll { job in
            if case .open(_, .play, _) = job { return true }
            if case .recover = job { return true }
            return false
        }
        opening = nil
        player?.close()
    }

    /// Fullscreen Next retains the originating shell course, including archive twins.
    func playNextFromLecture(_ recording: RecmanRecording) {
        let route = LectureRoute.make(recording: recording, preferredID: lecturePlaybackRoute?.courseID,
            courses: courses(), manual: manualLessons, owner: manualLessonOwner)
        playFromLecture(route)
    }

    /// Applies a shell menu study action to the shown route, with current write/account guards.
    func performLectureStudy(_ command: ShellCommand, route: LectureRoute) {
        guard route.owner == manualLessonOwner else { return }
        let progress = RecordingsPresentation.WatchValues(watchProgress, canEdit: canEditProgress).row(for: route.recording)
        switch command {
        case .markDone:
            if progress.checkboxEnabled { setDone(route.recording, !progress.isOn) }
        case .addToWatchlist:
            if LectureControlPolicy.canEditWatchlist(canEditStudy: canEditStudy &&
                LectureWatchlistPolicy.canToggle(route.recording, manual: manualLessons, canEditManual: canAddManualLesson), progress: progress) {
                toggleWatchlist(route.recording, courseName: lectureModel(for: route).courseName)
            }
        default: break
        }
    }

    /// Opens the recording's Webex player in the default browser, without trying BeepBar's own
    /// player: the menu item that says so. Like Copy link, it is answered from the cached link
    /// when there is one.
    func openInBrowser(_ recording: RecmanRecording) { open(recording, .browser) }

    /// Copies the link of the recording's Webex player.
    func copyLink(_ recording: RecmanRecording) { open(recording, .copyLink) }

    /// Plays `recording` for a click on its course's menu bar line, without opening the
    /// Recordings window. Returns false when only the window can help: the feature is off, the
    /// Polimi session needs a sign-in (or one is running), or the stored lecture fails
    /// `validatedNext`; the caller then shows the course's page, with its message, "Accedi con
    /// Polimi" or the course's real list. True means handled here, including a stale click
    /// that is ignored.
    ///
    /// `owner` is the WeBeep account the menu line was built for (P3's `RecordingMenuTarget`
    /// payload, passed through unchanged). A click on a line built for another account (the
    /// account changed while the menu was open) is ignored: nothing plays, nothing opens, true.
    /// The caller checks the owner too; this is defence in depth, at the point of action.
    ///
    /// Same path as the Play button (`open(_, .play)`): the stored resume position, the
    /// acknowledgement as seen, the watch session and its checkpoints, the regular activation
    /// policy while the player is open, replacing whatever was playing, and the browser fallback.
    /// On top of it:
    /// - the lecture already in the player is brought forward, not played again (a re-Play would
    ///   restart it from its stored point);
    /// - the course's listing is queued after the Play when it isn't fresh in memory, so a
    ///   completion while the lecture plays updates the course's count and next lecture
    ///   (`refreshWatchSummary` needs it). Appended, never through `enqueue`, which replaces the
    ///   page's queued listings with its own keys;
    /// - with no page on screen, the browser closes once the queue has drained;
    /// - a failure with no page on screen calls `onMenuPlayNeedsPage` (`takeMenuPlayNeedingPage`).
    ///
    /// `recording` comes from the saved summary (UserDefaults), so it is untrusted: the caller
    /// checks it with `validatedNext` first, and it is checked again here; an invalid one is
    /// never opened, and the course page is asked for instead (false) so the click isn't silent.
    func playFromMenu(_ recording: RecmanRecording, owner: Int, courseID: Int64? = nil) -> Bool {
        guard isEnabled else { return false }
        switch access {
        case .off, .needsSignIn, .signingIn: return false
        case .ready: break
        }
        guard resumeOwner() == owner else { return true }
        guard let key = Self.courseKey(of: recording), Self.validatedNext(recording, for: key) else { return false }
        // An already embedded lecture belongs to its visible page; a menu re-Play must keep
        // that route's cleanup lease instead of orphaning playback when the student leaves it.
        if stillShowing(recording), let native = player as? RecordingPlayerController, native.prefersInlinePlayback {
            native.bringToFront()
            return true
        }
        lecturePlaybackRoute = nil
        (player as? RecordingPlayerController)?.configureLectureFullscreen(recordings: self, model: nil)
        if stillShowing(recording) {
            // The player's own front API, not `NSApp.activate()`: a minimized window has to be
            // restored from the Dock, or the click does nothing visible (issue #193).
            player?.bringToFront()
            return true
        }
        open(recording, .play)
        menuPlay = (openingRequest, key)
        menuPlayCourse = courseID.map { (recording.id, $0) }
        if needsLoad(key, force: false), !queue.contains(.list(key)) {
            listings[key, default: RecordingsListing()].isLoading = true
            listings[key]?.problem = nil
            queue.append(.list(key))
        }
        if visiblePages == 0 { closesBrowserWhenIdle = true }
        startWorker()
        return true
    }

    /// `recordings play` of the agent CLI (#603) until playback moves to the engine, which then
    /// takes this over (`agentPlayer(show:)`): the rules of the menu's Play, for a lecture the app
    /// holds in memory. `at` replaces the stored resume position for this one Play.
    func agentPlay(_ id: String, at: TimeInterval?) throws -> AgentCLIPlayedRecording {
        guard isEnabled else { throw AgentCLIError.recordingsOff }
        switch access {
        case .ready: break
        case .signingIn: throw AgentCLIError.busy
        case .off, .needsSignIn: throw AgentCLIError.recordingsSignInRequired
        }
        guard let owner = resumeOwner() else { throw AgentCLIError.notReady }
        // `id` as `recordings` lists it, or `year:course:id` when two courses share it.
        var found: [String: (recording: RecmanRecording, courseID: Int64?)] = [:]
        func consider(_ recording: RecmanRecording, ownID: String, courseID: Int64?) {
            let identity = RecordingsStudyState.identity(recording)
            if identity == id || ownID == id { found[identity] = (recording, courseID) }
        }
        let courseList = courses()
        for course in courseList {
            guard let key = RecmanCourseKey(course: course) else { continue }
            for recording in listings[key]?.recordings ?? [] { consider(recording, ownID: recording.id, courseID: course.id) }
        }
        let added = manualLessons
        for lesson in added.lessons where !added.hiddenIDs.contains(lesson.id) {
            consider(lesson.recording, ownID: lesson.id, courseID: lesson.courseID)
        }
        guard let (identity, lesson) = found.first else { throw AgentCLIError.notFound }
        guard found.count == 1 else { throw AgentCLIError.ambiguousID }
        let recording = lesson.recording
        // A lecture already in the player is only brought forward, unless a place was asked for.
        if ManualWebexLesson.isManual(recording) || (at != nil && stillShowing(recording)) {
            lecturePlaybackRoute = nil
            (player as? RecordingPlayerController)?.configureLectureFullscreen(recordings: self, model: nil)
            open(recording, .play)
            if visiblePages == 0 { closesBrowserWhenIdle = true }
        } else if !playFromMenu(recording, owner: owner, courseID: lesson.courseID) {
            throw AgentCLIError.notFound
        }
        agentStart = at.map { (identity, $0) }
        return AgentCLIPlayedRecording(lessonID: identity, courseID: lesson.courseID, title: RecmanPresentation.title(recording))
    }

    /// Whether a stored next lecture (`CourseWatchSummary.next`, read back from UserDefaults and
    /// so untrusted) may be played for `key`: it belongs to that course and academic year, and
    /// its preview link is an archive preview link for its own id (`RecmanURLPolicy`, the check
    /// `RecmanWebSession.playbackURL(for:)` makes before following it). Anything else, e.g. an
    /// edited settings file pointing at another host, is never opened.
    nonisolated static func validatedNext(_ recording: RecmanRecording, for key: RecmanCourseKey) -> Bool {
        recording.courseCode == key.courseCode && recording.academicYear == key.academicYear
            && RecmanURLPolicy.previewTransferID(recording.previewURL) == recording.id
    }

    /// The menu Play failed (`failing` is its job) or is being dropped with the queue (`queued`,
    /// when the whole queue is about to be cleared): forgets it, and returns its course when no
    /// page is on screen, for `onMenuPlayNeedsPage`. The caller calls that only after updating
    /// its own state (`access`, the queue), so the page it opens reads the final state. A window
    /// Play never matches: any newer `open` clears `menuPlay`, and only a job carrying the menu
    /// Play's request does.
    private func takeMenuPlayNeedingPage(failing job: Job?, queued: Bool) -> RecmanCourseKey? {
        guard let menuPlay else { return nil }
        let isMenuPlay: (Job) -> Bool = { job in
            if case .open(_, .play, let request) = job { request == menuPlay.request } else { false }
        }
        guard job.map(isMenuPlay) == true || (queued && queue.contains(where: isMenuPlay)) else { return nil }
        self.menuPlay = nil
        return visiblePages == 0 ? menuPlay.key : nil
    }

    private func open(_ recording: RecmanRecording, _ action: OpenAction, lectureRoute: LectureRoute? = nil) {
        guard isEnabled, access == .ready else { return }
        if action == .play {
            agentStart = nil
            lecturePlaybackRoute = lectureRoute
            // Clear chrome immediately, including a coalesced Play of the same lesson.
            (player as? RecordingPlayerController)?.configureLectureFullscreen(recordings: self,
                model: currentLectureID == recording.id ? lectureRoute.map { lectureModel(for: $0) } : nil)
        }
        // The same lecture's Play is already being looked up and is still the latest click (a
        // double click on the row's Play): it serves this one too. Re-queueing would restart the
        // whole lookup after the first one finished, only to throw the first result away (#194).
        if action == .play, let runningPlay, runningPlay.request == openingRequest, openingAction(for: recording) == .play,
           !queue.contains(where: { if case .recover = $0 { true } else { false } }) {
            return
        }
        // A newer click replaces a menu Play: its failure is no longer the menu's.
        menuPlay = nil
        if action == .play {
            PlaybackTimeline.shared.begin()
            // A Play preempts a preparation: a queued one is moot, a running one of another lecture
            // is stopped, and one of this lecture is left to finish: the Play is queued behind it on
            // the same worker and finds it ready, instead of restarting the lookup.
            queue.removeAll { if case .prepare = $0 { true } else { false } }
            if let running = runningPrepare, running.identity != RecordingsStudyState.identity(recording) { running.task.cancel() }
            intentTask?.cancel()
            intentTask = nil
            intentSerial += 1
        }
        openingRequest += 1
        runningLink?.cancel()
        runningPlay?.task.cancel()
        if action == .play {
            playbackIntent += 1
            // The student moved on: a recovery waiting out its backoff is over, and its notice
            // goes with it even if this Play never reaches the player (#241).
            cancelScheduledRecovery()
            // And an added lesson's quiet lookup (#289), which the Play would otherwise wait for.
            runningLearn?.cancel()
        }
        openingFailure = nil
        opening = (recording, action)
        copiedRecordingIdentity = nil
        // The cached path must replace pending openings too, or a slow lookup can later
        // overwrite the clipboard with the link chosen before the cached one.
        // A new Play replaces a waiting recovery (the student moved on); Copy link doesn't: it
        // has nothing to do with the lecture that stopped.
        queue.removeAll { job in
            if case .open = job { return true }
            if case .recover = job { return action == .play }
            return false
        }
        // Only the link can be answered from memory (Copy link, Open in browser): a native Play
        // always asks for a fresh stream, since its address is short-lived and tied to a sign-in.
        if action != .play, let url = playbackURLs[RecordingsStudyState.identity(recording)] {
            finishOpening(recording, url: url, action: action)
            return
        }
        // Only the latest click counts, and it goes before any list still waiting.
        queue.insert(.open(recording, action, openingRequest), at: 0)
        startWorker()
    }

    private func finishOpening(_ recording: RecmanRecording, url: URL, action: OpenAction) {
        markOpened(recording)
        switch action {
        case .play, .browser: openURL(url)
        case .copyLink:
            copy(url)
            copiedRecordingIdentity = RecordingsStudyState.identity(recording)
            Task { [weak self, request = openingRequest] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.openingRequest == request else { return }
                self.copiedRecordingIdentity = nil
            }
        }
    }

    /// The row stops spinning and the recording stops being new.
    private func markOpened(_ recording: RecmanRecording) {
        if openingRecordingID == recording.id {
            opening = nil
        }
        if let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear) { scheduleAcknowledge([recording.id], for: key, opening: openingRequest) }
    }

    private static func isOpening(_ job: Job) -> Bool {
        switch job {
        case .open, .recover: true
        case .list, .learn, .warm, .prepare: false
        }
    }

    // MARK: New recordings

    /// Pure memory lookup: a list is published only with its matching membership snapshot.
    /// No disk read, lazy migration or aggregate scan runs from SwiftUI row evaluation.
    func isNew(_ recording: RecmanRecording) -> Bool {
        guard let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear),
              let seen = listings[key]?.seenIDs else { return false }
        return !seen.contains(recording.id)
    }

    func newCount(for key: RecmanCourseKey) -> Int {
        guard let listing = listings[key], let seen = listing.seenIDs else { return 0 }
        return listing.recordings?.reduce(0) { $0 + (seen.contains($1.id) ? 0 : 1) } ?? 0
    }

    /// The student stopped looking at the open course (another course, the Watchlist, the page
    /// or the window closed, #238): what it showed as new becomes read, durably, as the removed
    /// "Segna novità come lette" button did. While the course is open its dots stay, so the
    /// student can still see which lectures are new. (The sidebar badge counts lectures left to
    /// watch, not new ones, so it has nothing to hide meanwhile.)
    /// - Only the list that was on screen, with its #106 seen snapshot: no snapshot (never
    ///   listed, history unreadable, reset by an identity change or by forgetting the history)
    ///   means `newCount` 0 and nothing to acknowledge. Today every reset of the seen state also
    ///   empties `listings`, so a list without a snapshot can't be left; the guard keeps a future
    ///   reset that kept the lists from acknowledging all of them (a silent baseline).
    ///   `openCourse` itself survives a reset on
    ///   purpose: the page stays on the course, and the next account's list shown there is read
    ///   when left, as any other.
    /// - The page switching to the full sign-in screen (`showing: false`) is leaving too.
    /// - Nothing new writes nothing (`newCount` 0 schedules nothing).
    /// - A late commit after logout or an account change is refused by `scheduleAcknowledge`.
    /// Quitting doesn't come through here: the quit path never waits for writes (AGENTS.md),
    /// so a course left open at quit keeps its new recordings until it is opened and left again.
    private func leaveOpenCourse() {
        guard let key = openCourse else { return }
        openCourse = nil
        guard newCount(for: key) > 0 else { return }
        markSeen(key)
    }

    /// Dots clear after the serialized worker commits their durable acknowledgement.
    func markSeen(_ key: RecmanCourseKey) {
        // A cached list has no seen snapshot: acknowledging it would mark every lecture read
        // before the archive's baseline (#106) had a say.
        guard listings[key]?.isCached != true else { return }
        scheduleAcknowledge(listings[key]?.recordings?.map(\.id) ?? [], for: key)
    }

    nonisolated static func baselineID(courseCode: String, academicYear: Int) -> String {
        "\(courseCode)-\(academicYear)"
    }

    private func scheduleAcknowledge(_ ids: [String], for key: RecmanCourseKey, opening: Int? = nil) {
        guard let owner = sessionOwner ?? ownerUserID(), !ids.isEmpty else { return }
        let pending = pendingAcknowledgementIDs[key] ?? []
        let added = ids.filter { !(listings[key]?.seenIDs?.contains($0) ?? false) && !pending.contains($0) }
        guard !added.isEmpty else { return }
        let history = seenHistory
        let generation = self.generation
        let legacy = legacy(for: owner)
        let reset = historyResetTask
        let operation = UUID()
        pendingAcknowledgements[operation] = key
        pendingAcknowledgementIDs[key, default: []].formUnion(added)
        Task { [weak self] in
            guard let self else { return }
            defer {
                // A reset removes the operation token; its old completion must not subtract
                // IDs belonging to a later account's acknowledgement of the same course.
                if self.pendingAcknowledgements.removeValue(forKey: operation) != nil {
                    self.pendingAcknowledgementIDs[key]?.subtract(added)
                    if self.pendingAcknowledgementIDs[key]?.isEmpty == true { self.pendingAcknowledgementIDs.removeValue(forKey: key) }
                }
            }
            await reset?.value
            // Explicit user acknowledgements persist when the page closes, but never after
            // an account/reset boundary. Their fixed scoped IDs remain valid across page generations.
            guard self.isCurrentIdentity(history, owner: owner) else { return }
            do {
                try await history.acknowledge(owner: owner, key: key, ids: added, legacy: legacy)
                guard self.isCurrentIdentity(history, owner: owner) else { return }
                self.discardLegacyDefaults()
                self.historyRevision[key, default: 0] += 1
                // Explicit acknowledgement IDs belong to this account/course, so they remain
                // valid across page generations (close/reopen). Never publish old browser/list
                // results here: only merge the committed IDs into a current matching snapshot.
                // Opening before the first listing still does not establish a baseline.
                if self.listings[key]?.seenIDs != nil { self.listings[key]?.seenIDs?.formUnion(added) }
                // The unseen count of the saved summary (menu line) changes with the dots.
                if self.listings[key]?.seenIDs != nil { self.refreshWatchSummary(for: key, persist: true) }
                if self.listings[key]?.historyReadFailed != true, self.listings[key]?.problem == .historyUnavailable { self.listings[key]?.problem = nil }
            } catch {
                guard self.isCurrentHistory(history, owner: owner, generation: generation) else { return }
                self.listings[key]?.problem = .historyUnavailable
                if let opening, opening == self.openingRequest { self.openingFailure = (nil, .play, .historyUnavailable) }
                self.log.error("Couldn't save recording history")
            }
        }
    }

    /// Validate both identity and lifecycle after every await, before publishing or scheduling
    /// another operation. The old actor is also invalidated at reset, so queued writes reject.
    private func isCurrentHistory(_ history: RecordingsSeenHistory, owner: Int, generation: Int) -> Bool {
        self.generation == generation && isCurrentIdentity(history, owner: owner)
    }

    private func isCurrentIdentity(_ history: RecordingsSeenHistory, owner: Int) -> Bool {
        isEnabled && seenHistory === history && (sessionOwner ?? ownerUserID()) == owner &&
            (ownerUserID() == nil || ownerUserID() == owner)
    }

    /// Import only history whose saved session verified this account. A failed session read
    /// preserves v1 for retry, but does not authorize attaching it to a later fresh sign-in.
    private func legacy(for owner: Int) -> RecordingsSeenStore.Legacy {
        legacyOwner == owner ? legacySeen : .init(ids: [], baselines: [])
    }

    /// v1 keys are removed only after the SQLite migration committed. Keeping legacySeen in
    /// memory until reset lets a failed first migration retry without losing surviving IDs.
    private func discardLegacyDefaults() {
        for key in [Self.acknowledgedKey, Self.baselinedKey] where defaults.object(forKey: key) != nil { defaults.removeObject(forKey: key) }
    }

    /// Forgets the account's history: seen state and watch progress (which share the namespace,
    /// and the progress of lessons added by link, `forgetManualProgress`),
    /// the window's progress model, the playing sessions, the progress writes still queued (their
    /// actor is invalidated below, so they are refused, and a late commit fails the identity check
    /// in `commitProgress`), and the persisted menu summary.
    private func forgetSeen() {
        for key in listings.keys { listings[key]?.seenIDs = nil }
        // Before the reset below, which publishes the lessons' (now empty) progress.
        Self.forgetManualProgress(in: defaults)
        let forgotten = storedManualLessons.forgettingProgress()
        if forgotten != storedManualLessons { storedManualLessons = forgotten }
        resetWatchProgress()
        sessions = [:]
        unsavedCheckpoints = [:]
        untickCounts = [:]
        pendingBookmarkRemoval = [:]
        pendingWatchlistTickRemoval = [:]
        bulkTokens = [:]
        progressChain = nil
        watchSummaryOwner = nil
        // The menu may hold summaries this controller never loaded (seeded from the saved copy
        // at launch), so the reset is announced even when there is nothing here to clear:
        // `watchSummaries`' own `didSet` stays silent for `[:]` → `[:]`.
        if watchSummaries.isEmpty { onWatchSummaryChange?([:]) } else { watchSummaries = [:] }
        if defaults.object(forKey: Self.watchSummaryKey) != nil { defaults.removeObject(forKey: Self.watchSummaryKey) }
        historyRevision = [:]
        pendingAcknowledgements = [:]
        pendingAcknowledgementIDs = [:]
        legacySeen = .init(ids: [], baselines: [])
        legacyOwner = nil
        defaults.removeObject(forKey: Self.acknowledgedKey)
        defaults.removeObject(forKey: Self.baselinedKey)
        // Rotate the persisted namespace before asynchronous cleanup. Removal can fail, but
        // neither re-enable nor restart ever reads that previous namespace again (#106).
        let namespace = UUID()
        defaults.set(namespace.uuidString, forKey: Self.historyNamespaceKey)
        let previous = seenHistory
        previous.invalidate()
        let reset = historyResetTask
        seenHistory = makeSeenHistory(namespace)
        defaults.set(true, forKey: Self.studyDeletionPendingKey)
        let current = seenHistory
        historyResetTask = Task { [weak self, log] in
            await reset?.value
            var failed = false
            do { try await previous.invalidateAndDelete() } catch { failed = true }
            do { try await current.removeObsoleteFiles(); failed = false } catch { failed = true }
            guard let self, self.defaults.string(forKey: Self.historyNamespaceKey) == namespace.uuidString else { return }
            self.studyDeletionFailed = failed
            if !failed { self.defaults.removeObject(forKey: Self.studyDeletionPendingKey) }
            else { log.error("Couldn't delete obsolete recording history") }
        }
    }

    func retryStudyDeletion() {
        let history = seenHistory
        let reset = historyResetTask
        let namespace = defaults.string(forKey: Self.historyNamespaceKey)
        historyResetTask = Task { [weak self] in
            await reset?.value
            do {
                try await history.removeObsoleteFiles()
                guard let self, self.defaults.string(forKey: Self.historyNamespaceKey) == namespace else { return }
                self.studyDeletionFailed = false
                self.defaults.removeObject(forKey: Self.studyDeletionPendingKey)
            } catch { self?.studyDeletionFailed = true }
        }
    }

    // MARK: Worker

    private func needsLoad(_ key: RecmanCourseKey, force: Bool) -> Bool {
        if key == runningKey { return false }
        if force || queue.contains(.list(key)) { return true }
        // From disk: whatever its age says, it is a hint until the archive answers.
        if listings[key]?.isCached == true { return true }
        if listings[key]?.problem == .historyUnavailable { return true }
        // Polimi not answering is a verdict on one moment, not on the list: with a fresh list
        // behind it the course would otherwise skip every refresh until `freshness` lapsed, and
        // the banner would stay up although Polimi answers again.
        if listings[key]?.problem == .unavailable { return true }
        guard let updatedAt = listings[key]?.updatedAt else { return true }
        return now().timeIntervalSince(updatedAt) > Self.freshness
    }

    private func enqueue(_ keys: [RecmanCourseKey], selected: RecmanCourseKey?, force: Bool) {
        var ordered: [RecmanCourseKey] = []
        for key in [selected].compactMap({ $0 }).filter({ keys.contains($0) }) + keys where !ordered.contains(key) { ordered.append(key) }
        // The selected course first, then the courses with nothing to show yet (an empty
        // «Caricamento…» is worse than a list being refreshed), then the rest, each in page order.
        let rank: (RecmanCourseKey) -> Int = { key in key == selected ? 0 : (self.listings[key]?.recordings == nil ? 1 : 2) }
        let wanted = ordered.filter { needsLoad($0, force: force) }.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        let opens = queue.filter(Self.isOpening)
        // A sync refresh's queued courses stay, after the page's, in their order: the page
        // replaces only what it asked for itself (`backgroundKeys`).
        let background = backgroundKeys
        let kept = queue.filter { job in
            if case .list(let key) = job { background.contains(key) && !wanted.contains(key) } else { false }
        }
        // The page's current keys replace queued listings. Keep explicit openings and the
        // in-flight listing, but stop showing spinners for work that will no longer run.
        for job in queue {
            if case .list(let key) = job, !wanted.contains(key), !background.contains(key), key != runningKey {
                updateListing(key) { $0.isLoading = false }
            }
        }
        queue = opens + wanted.map(Job.list) + kept
        for key in wanted {
            // A new attempt replaces the last one's failure: its banner next to the spinner read
            // as the new attempt having failed already.
            updateListing(key, creating: true) { $0.isLoading = true; $0.problem = nil }
        }
        startWorker()
    }

    // MARK: Sync refresh (listings at every sync)

    /// Refreshes the listings of `keys` in the background, for the follow-up of a sync run, and
    /// answers when they are done. Listings and seen state only (never a stream, never a window).
    ///
    /// - Zero-cost answers, before anything is read or opened: switched off, owner unknown, a
    ///   sign-in running or needed, no courses; and courses all listed within `freshness` when
    ///   `force` is false (an automatic run; "Sincronizza ora" passes `force`).
    /// - No session checked yet this launch: the session file is read once. Without cookies the
    ///   answer is `.needsSignIn` and no browser was created.
    /// - The courses are appended after what the page queued (`enqueueBackground`); the page's
    ///   own queue is never replaced, and its window closing doesn't cancel them (`suspend`).
    /// - The task's cancellation ends the wait at once: with nothing else needing the browser
    ///   (`backgroundCancelled`) it stops the worker and closes the browser, otherwise it only
    ///   drops the courses nobody else wants.
    ///
    /// The continuation resumes exactly once, through `resolveBackground`.
    func refreshForSync(_ keys: Set<RecmanCourseKey>, force: Bool) async -> RecordingsSyncOutcome {
        guard isEnabled else { return .skipped(.switchedOff) }
        guard sessionOwner ?? ownerUserID() != nil else { return .skipped(.ownerUnknown) }
        switch access {
        case .off: return .skipped(.switchedOff)
        case .signingIn: return .skipped(.signingIn)
        case .needsSignIn: return .skipped(.needsSignIn)
        case .ready: break
        }
        guard !keys.isEmpty else { return .skipped(.noCourses) }
        guard !Task.isCancelled else { return .cancelled }
        let wanted = keys.filter { $0 == runningKey || needsLoad($0, force: force) }
            .sorted { ($0.courseCode, $0.academicYear) < ($1.courseCode, $1.academicYear) }
        // Everything is fresh: nothing to ask, nothing to write.
        guard !wanted.isEmpty else { return .refreshed(newlyPublished: 0, failedKeys: 0) }

        backgroundWaiterSerial += 1
        let id = backgroundWaiterSerial
        let queued = Set(queue.compactMap { job -> RecmanCourseKey? in if case .list(let key) = job { key } else { nil } })
        backgroundWaiters[id] = BackgroundWaiter(pending: Set(wanted),
                                                 added: Set(wanted).subtracting(queued).subtracting([runningKey].compactMap { $0 }))
        // With a page on screen the browser stays for it; otherwise it closes when the queue drains.
        if visiblePages == 0 { closesBrowserWhenIdle = true }
        // The session check first: `startWorker` opens nothing while it is pending, and without
        // a saved session the browser must never be created.
        if !hasCheckedInitialSession {
            let check = beginInitialSessionCheck()
            Task { [weak self] in
                guard let self else { return }
                let cookies = await self.savedCookies()
                _ = self.answerInitialSessionCheck(check, cookies: cookies)
            }
        }
        enqueueBackground(wanted)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<RecordingsSyncOutcome, Never>) in
                if let result = backgroundResults.removeValue(forKey: id) {
                    continuation.resume(returning: result)
                } else if backgroundWaiters[id] != nil {
                    backgroundWaiters[id]?.continuation = continuation
                } else {
                    continuation.resume(returning: .cancelled)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.backgroundCancelled(id) }
        }
    }

    /// Appends the courses not queued or in flight yet, after everything already queued: the
    /// page's listings, its openings and any Play keep their place. Unlike `enqueue`, never
    /// removes anything.
    private func enqueueBackground(_ keys: [RecmanCourseKey]) {
        for key in keys where key != runningKey && !queue.contains(.list(key)) {
            queue.append(.list(key))
            updateListing(key, creating: true) { $0.isLoading = true; $0.problem = nil }
        }
        startWorker()
    }

    /// A course of some waiting refresh finished (listed and recorded, or failed). The waiters
    /// answer when the worker has saved the session and closed the browser
    /// (`resolveFinishedBackground`), not here.
    private func finishBackgroundKey(_ key: RecmanCourseKey, _ result: RecordResult) {
        for id in Array(backgroundWaiters.keys) {
            guard backgroundWaiters[id]?.pending.contains(key) == true else { continue }
            switch result {
            case .published(let newly):
                backgroundWaiters[id]?.pending.remove(key)
                backgroundWaiters[id]?.newlyPublished += newly
            case .failed:
                backgroundWaiters[id]?.pending.remove(key)
                backgroundWaiters[id]?.failedKeys += 1
            case .stale:
                // The identity moved on while the history was read: nothing was published.
                resolveBackground(id, .cancelled)
            }
        }
    }

    /// Answers the waiters whose courses are all done. A course that is neither queued nor in
    /// flight any more cannot be coming: counted as failed rather than waited for forever.
    private func resolveFinishedBackground() {
        for id in Array(backgroundWaiters.keys) {
            guard var waiter = backgroundWaiters[id] else { continue }
            waiter.pending = waiter.pending.filter { key in queue.contains(.list(key)) || key == runningKey }
            let lost = (backgroundWaiters[id]?.pending.count ?? 0) - waiter.pending.count
            if waiter.pending.isEmpty {
                resolveBackground(id, .refreshed(newlyPublished: waiter.newlyPublished, failedKeys: waiter.failedKeys + lost))
            }
        }
    }

    /// The only way a waiter ends: removes it first, so its continuation resumes exactly once. A
    /// result decided before the caller attached its continuation is kept for it.
    private func resolveBackground(_ id: Int, _ outcome: RecordingsSyncOutcome) {
        guard let waiter = backgroundWaiters.removeValue(forKey: id) else { return }
        if let continuation = waiter.continuation {
            continuation.resume(returning: outcome)
        } else {
            backgroundResults[id] = outcome
        }
    }

    /// The caller's task was cancelled. Nothing is awaited first, so the answer is immediate.
    /// - Nothing else needs the browser (no page, no sign-in, no Play or recovery, no other
    ///   waiter): the whole thing stops, like a window closing used to (`invalidate`), and the
    ///   browser goes.
    /// - Otherwise only the courses this refresh added and nobody else wants are dropped; an
    ///   in-flight listing finishes and is recorded as usual.
    private func backgroundCancelled(_ id: Int) {
        guard let waiter = backgroundWaiters[id] else { return }
        let othersWait = backgroundWaiters.contains { $0.key != id }
        if visiblePages == 0, access != .signingIn, !hasPlayOrRecovery, !othersWait {
            invalidate()
            closeBrowser()
            resolveBackground(id, .cancelled)
            return
        }
        let wantedByOthers = backgroundWaiters.filter { $0.key != id }.reduce(into: Set<RecmanCourseKey>()) { $0.formUnion($1.value.pending) }
        let wantedByPage = visiblePages > 0 ? Set(pageKeys) : []
        let drop = waiter.added.subtracting(wantedByOthers).subtracting(wantedByPage)
        for key in drop where key != runningKey { updateListing(key) { $0.isLoading = false } }
        queue.removeAll { if case .list(let key) = $0 { drop.contains(key) } else { false } }
        resolveBackground(id, .cancelled)
    }

    private func startWorker() {
        guard worker == nil, access == .ready, initialSessionCheck == nil, !queue.isEmpty else { return }
        let generation = self.generation
        worker = Task { [weak self] in await self?.drain(generation) }
    }

    private enum Outcome { case next, stop, stopWithoutSaving }

    /// Longest one course listing may hold the worker. Every step inside has its own timeout
    /// (30 s entry, 10 s per script), but a listing chains several, and a step that never answers
    /// would otherwise keep the worker, and the spinner of every queued course, forever.
    var listingDeadline: Duration = .seconds(120)

    /// `browser.recordings(for:)` that is abandoned (cancelled, `unavailable`) at
    /// `listingDeadline`, so the worker always moves on. The abandoned browser operation is
    /// interrupted by the next one the worker starts.
    private func listWithDeadline(_ key: RecmanCourseKey, browser: any RecmanBrowsing) async throws -> [RecmanRecording] {
        let work = Task { try await browser.recordings(for: key) }
        let deadline = listingDeadline
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[RecmanRecording], Error>) in
                var resumed = false
                let timer = Task { @MainActor in
                    do { try await Task.sleep(for: deadline) } catch { return }
                    guard !resumed else { return }
                    resumed = true
                    work.cancel()
                    continuation.resume(throwing: RecmanBrowserError.unavailable)
                }
                Task { @MainActor in
                    let result = await work.result
                    timer.cancel()
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            work.cancel()
        }
    }

    private func drain(_ generation: Int) async {
        // Finer marks of a Play waiting for this worker (`play: timing`): ignored when none is.
        PlaybackTimeline.shared.detail("worker")
        let browser = currentBrowser()
        // Whether a Play finds the session warm: the browser was already open when the worker
        // reached it (a warm-up, a listing or an earlier Play opened it).
        var browserWasOpen = browser.isOpen
        // The same account's saved cookies, tried once if the entry with a fresh candidate is
        // refused: a login that Polimi does not honour must not cost a file that still works.
        var fileFallback: [HTTPCookie] = []
        if !browser.isOpen {
            let saved = await savedSession()
            guard generation == self.generation else { return }
            await browser.open(cookies: saved.cookies)
            guard generation == self.generation else { return }
            PlaybackTimeline.shared.detail("browser")
            browserSessionSaved = saved.candidateSerial == nil && !saved.fileCookies.isEmpty
            // Taken by this opening, whatever the entry's outcome (#234), unless only quiet
            // lookups (`.learn`) opened it: they never save the session, so the candidate stays
            // for the next real opening.
            if !queue.allSatisfy({ if case .learn = $0 { true } else if case .warm = $0 { true } else if case .prepare = $0 { true } else { false } }) { consumeCandidate(saved.candidateSerial) }
            if saved.candidateSerial != nil { fileFallback = saved.fileCookies }
        }
        guard generation == self.generation else { return }
        var retriedLectureRequest: Int?
        var succeeded = false
        var saves = true
        while generation == self.generation, !queue.isEmpty {
            let job = queue.removeFirst()
            do {
                switch job {
                case .list(let key):
                    runningKey = key
                    // Read by scripts/perf-baseline.sh: one course's listing, entry included.
                    let trace = PerformanceTrace.shared.begin("recordings.list", category: .ui)
                    defer { PerformanceTrace.shared.end("recordings.list", category: .ui, state: trace) }
                    let recordings = try await listWithDeadline(key, browser: browser)
                    guard generation == self.generation else { return }
                    // The archive answered: this session is proven (see `armExpiryNotice`).
                    armExpiryNotice()
                    let recorded = await record(recordings, for: key, generation: generation)
                    guard generation == self.generation else { return }
                    runningKey = nil
                    PerformanceTrace.shared.event("recordings.listed", category: .ui)
                    finishBackgroundKey(key, recorded)
                case .open(let recording, .copyLink, let request):
                    let url = try await linkLookup(for: recording, browser: browser)
                    guard generation == self.generation else { return }
                    guard request == openingRequest else { continue }
                    playbackURLs[RecordingsStudyState.identity(recording)] = url
                    finishOpening(recording, url: url, action: .copyLink)
                case .open(let recording, .browser, let request):
                    let url = try await linkLookup(for: recording, browser: browser)
                    guard generation == self.generation else { return }
                    guard request == openingRequest else { continue }
                    playbackURLs[RecordingsStudyState.identity(recording)] = url
                    finishOpening(recording, url: url, action: .browser)
                case .open(let recording, .play, let request):
                    PlaybackTimeline.shared.mark(.browserOpen)
                    PlaybackDiagnostics.log.notice("play: session \(browserWasOpen ? "warm" : "cold", privacy: .public)")
                    lastPlayFoundWarmSession = browserWasOpen
                    runningPlayGeneration = generation
                    defer { if runningPlayGeneration == generation { runningPlayGeneration = nil } }
                    // Its own task, so `open` can cancel just this lookup (#194); the worker's
                    // own cancellation (`invalidate`) still reaches it through the handler.
                    let lookup = Task { [weak self] in
                        guard let self else { return }
                        // Cleared in the same main-actor turn as the player starts (or the
                        // browser opens), not when `drain` resumes: a Play again clicked in
                        // between must restart the lecture, not join a lookup that is over.
                        defer { if self.runningPlay?.request == request { self.runningPlay = nil } }
                        try await self.playNatively(recording, request: request, browser: browser, generation: generation)
                    }
                    runningPlay = (request, lookup)
                    defer { if runningPlay?.request == request { runningPlay = nil } }
                    try await withTaskCancellationHandler {
                        try await lookup.value
                    } onCancel: {
                        lookup.cancel()
                    }
                    guard generation == self.generation else { return }
                    // Reached the player or the browser fallback: no longer the menu's to report.
                    if menuPlay?.request == request { menuPlay = nil }
                case .recover(let recording, let recovery, let start):
                    runningRecoveryGeneration = generation
                    runningRecovery = (recording.id, start)
                    defer { if runningRecoveryGeneration == generation { runningRecoveryGeneration = nil; runningRecovery = nil } }
                    try await recoverPlayback(recording, recovery, start: start, browser: browser, generation: generation)
                    guard generation == self.generation else { return }
                case .warm:
                    // Silent by design: a failure is dropped, never shown, and costs only the
                    // saving. `warmArchive` takes the listing's own path, which has no window.
                    do {
                        try await browser.warmArchive()
                        guard generation == self.generation else { return }
                        warmFailedAt = nil
                        browserWasOpen = true
                        PlaybackDiagnostics.log.notice("warm: archive entered")
                        try await warmWebexTicket(browser: browser, generation: generation)
                        guard generation == self.generation else { return }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        guard generation == self.generation else { return }
                        // A session that needs the user (or a page that looks different) stays
                        // stopped until a sign-in, a new session or a reset: each retry is another
                        // single sign-on walk against Polimi. A slow or absent Polimi only pauses.
                        switch error {
                        case RecmanBrowserError.needsSignIn, RecmanBrowserError.unrecognized: warmStopped = true
                        default: warmFailedAt = now()
                        }
                        PlaybackDiagnostics.log.notice("warm: stopped reason=\(PlaybackDiagnostics.errorName(error), privacy: .public)")
                        // Nothing else wants the browser: free it. The access state stays as it
                        // was; the sign-in is the student's next Play.
                        if queue.isEmpty, !pagesHoldBrowser { lastWarmSignal = nil; closeBrowser() }
                    }
                    continue
                case .prepare(let recording, let owner):
                    await runPrepare(recording, owner: owner, browser: browser, generation: generation)
                    guard generation == self.generation else { return }
                    continue
                case .learn(let id, let owner):
                    // Best effort and silent: whatever goes wrong (no Webex session, offline, a
                    // Play cancelling it) leaves the lesson as it was and tells nobody. Only the
                    // worker's own cancellation ends the drain.
                    guard manualLessonsWriter == owner, let recording = manualLessons.lesson(id: id)?.recording else { continue }
                    let lookup = Task { try await browser.quietStream(for: recording) }
                    runningLearn = lookup
                    cancelLearnIfBlocking()
                    defer { runningLearn = nil }
                    let stream: RecordingStream?
                    do {
                        stream = try await withTaskCancellationHandler { try await lookup.value } onCancel: { lookup.cancel() }
                    } catch {
                        stream = nil
                        log.notice("Added lesson's Webex details not available")
                    }
                    guard generation == self.generation else { return }
                    if let stream { applyAddedLessonDetails(id: id, owner: owner, stream: stream) }
                    continue
                }
                succeeded = true
            } catch {
                guard generation == self.generation else { return }
                if case .open(_, _, let request) = job, request != openingRequest { continue }
                if case RecmanBrowserError.unavailable = error,
                   case .open(let recording, .play, let request) = job,
                   retriedLectureRequest != request,
                   LectureOverlayPolicy.installs(route: lecturePlaybackRoute, recording: recording, owner: manualLessonOwner) {
                    retriedLectureRequest = request
                    let cookies = await browser.cookies()
                    guard generation == self.generation else { return }
                    guard request == openingRequest else { continue }
                    await browser.open(cookies: cookies)
                    guard generation == self.generation else { return }
                    guard request == openingRequest else { continue }
                    queue.insert(job, at: 0)
                    continue
                }
                if case RecmanBrowserError.needsSignIn = error, !fileFallback.isEmpty {
                    let cookies = fileFallback
                    fileFallback = []
                    runningKey = nil
                    browser.close()
                    await browser.open(cookies: cookies)
                    guard generation == self.generation else { return }
                    if case .open(_, _, let request) = job, request != openingRequest { continue }
                    queue.insert(job, at: 0)
                    continue
                }
                runningKey = nil
                let outcome = handle(error, of: job)
                if outcome == .next { continue }
                saves = outcome == .stop
                break
            }
        }
        guard generation == self.generation else { return }
        if succeeded, saves { await saveSession(generation) }
        guard generation == self.generation else { return }
        worker = nil
        // A warm browser is kept for the rest of its window when nothing else holds it (the
        // timer is the browser grace, extended).
        if warmWindowRemaining() > 0, browser.isOpen, !pagesHoldBrowser, queue.isEmpty, access == .ready { scheduleBrowserGraceClose() }
        releaseMinimizedBrowserIfIdle()
        // A recovery, a Play (from the menu bar, or from a window closed meanwhile) or a sync
        // refresh ran while no Recordings page was on screen: the browser it needed has no
        // reason to stay open (a stream doesn't use it).
        if closesBrowserWhenIdle, queue.isEmpty, visiblePages == 0, access != .signingIn {
            closesBrowserWhenIdle = false
            closeBrowser()
        }
        // After the save and the close, so a caller that returns finds both done (and the
        // system activity of an automatic sync covers them).
        resolveFinishedBackground()
        // Courses asked for while the session was being saved.
        startWorker()
    }

    // MARK: Native playback (#148)

    private func linkLookup(for recording: RecmanRecording, browser: RecmanBrowsing) async throws -> URL {
        let task = Task { try await playerLink(for: recording, browser: browser) }
        runningLink = task
        let generation = self.generation
        defer { if generation == self.generation { runningLink = nil } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// The Webex player link of a recording, from memory when it was found before.
    private func playerLink(for recording: RecmanRecording, browser: RecmanBrowsing, found: URL? = nil) async throws -> URL {
        if let found { return found }
        // A lesson added by its Webex link has no archive row to look up: its link is the player.
        if let manual = ManualWebexLesson.playerLink(for: recording) { return manual }
        if let cached = playbackURLs[RecordingsStudyState.identity(recording)] { return cached }
        let generation = self.generation
        let url = try await browser.playbackURL(for: recording)
        // The archive answered for a lesson that lives in it (not a manual Webex link, not a cached
        // link, which never asked Polimi): the session is proven (#295).
        if generation == self.generation { armExpiryNotice() }
        return url
    }

    /// What actually failed in a stream lookup, and the player link it had found by then, if any
    /// (`RecmanStreamFailure`). Every decision and log line reads the cause, never the wrapper.
    nonisolated static func streamFailureCause(_ error: Error) -> (cause: Error, player: URL?) {
        if let failure = error as? RecmanStreamFailure { return (failure.underlying, failure.player) }
        return (error, nil)
    }

    /// What a failed stream lookup means for a Play. Pure, so it is tested without a browser.
    enum StreamFailureOutcome: Equatable {
        /// Open the player link in the browser, as Play did before native playback.
        case browser
        /// Report it like any other failure of a request: the page says why.
        case report
    }

    /// Everything Webex can't give us falls back to the browser: an unrecognized page or answer,
    /// a stream without HLS, a failed hop. What stays a report is what the browser can't fix and
    /// the page already knows how to say: the Polimi session lapsing, Polimi being unreachable, a
    /// missing confirmed email (the product decision: no Webex email page is shown to the
    /// student), and cancellation.
    nonisolated static func streamFailureOutcome(_ error: Error) -> StreamFailureOutcome {
        if error is CancellationError { return .report }
        switch error as? RecmanBrowserError {
        case .needsSignIn, .needsEmail, .unavailable: return .report
        default: return .browser
        }
    }

    /// What to do about a failed play. A stream that never started goes to the browser (the
    /// player already closed its window). One that stopped mid-lecture gets a fresh stream at
    /// the position it stopped, as many as its cause allows in one failure episode
    /// (`attemptsUsed`, see `recoveryEpisode`; `RecordingStreamPolicy.classify`): a recoverable
    /// cause (an expired or refused address, a gateway error, the network being away) up to
    /// `maximumAttempts`, an unclassified one exactly one (as before #241), a permanent one none.
    /// No attempt left goes to the browser (#241). `viaFilter`: the failure came through the enhanced-audio filter and
    /// its session already classified it (`LiveAudioFailure`), so the player's own error, which
    /// is just the local server failing, says nothing about the cause.
    nonisolated static func recovery(for failure: RecordingPlaybackFailure, attemptsUsed: Int, viaFilter: Bool = false) -> Recovery {
        switch failure {
        case .beforeReady: return .browser
        case .duringPlayback(let error, let position):
            let cause: RecordingStreamPolicy.Cause = viaFilter ? .recoverable : RecordingStreamPolicy.classify(error)
            return attemptsUsed < cause.attemptLimit ? .freshStream(at: position) : .browser
        }
    }

    /// Why a Play didn't reach BeepBar's player, for the Play diagnostics (#148, package F fix).
    /// Before them every such Play logged the same "opening the browser" line, so a user report
    /// ("Play opens the browser") couldn't say which step failed.
    enum PlayFailureReason: String, Equatable {
        /// Webex answered something native playback doesn't handle (`playbackUnavailable`): the
        /// resolver's own `stream:` lines say which step and what it saw.
        case nativeUnavailable = "native-unavailable"
        /// The Polimi session lapsed: the page asks for a sign-in.
        case needsSignIn = "needs-sign-in"
        /// Webex needs a sign-in and no Polimi email was confirmed in Settings.
        case noEmail = "no-email"
        /// Polimi or Webex didn't answer (offline, a timeout).
        case unreachable = "unreachable"
        /// Interrupted (a newer operation, the user closed the sign-in window).
        case cancelled = "cancelled"
        /// Any other error on the way to the stream (the archive looked different, an error
        /// BeepBar doesn't know).
        case streamError = "stream-error"
        /// The stream was found but the player couldn't play it.
        case playerFailure = "player-failure"
    }

    nonisolated static func playFailureReason(_ error: Error) -> PlayFailureReason {
        if error is CancellationError { return .cancelled }
        switch error as? RecmanBrowserError {
        case .playbackUnavailable: return .nativeUnavailable
        case .needsSignIn: return .needsSignIn
        case .needsEmail: return .noEmail
        case .unavailable: return .unreachable
        case .unrecognized, .incomplete, .yearUnavailable, nil: return .streamError
        }
    }

    /// The log line of a Play whose stream lookup failed: what happens next (the browser, or
    /// nothing but the page's message), why, and the error's privacy-safe name. Pure, so tests
    /// read exactly what is logged; never the email, an address or a title.
    nonisolated static func playDiagnosis(_ error: Error) -> String {
        let next = streamFailureOutcome(error) == .browser ? "browser" : "none"
        return "play: fallback=\(next) reason=\(playFailureReason(error).rawValue) error=\(PlaybackDiagnostics.errorName(error))"
    }

    /// The log line of a play the player reported as failed, with the phase and the error's
    /// domain and code (AVFoundation's, and the underlying one that names the real cause).
    nonisolated static func playerFailureDiagnosis(_ failure: RecordingPlaybackFailure, recovery: Recovery) -> String {
        let phase: String
        let cause: Error?
        switch failure {
        case .beforeReady(let error):
            phase = "before-ready"
            cause = error
        case .duringPlayback(let error, _):
            phase = "during-playback"
            cause = error
        }
        let next: String
        switch recovery {
        case .browser: next = "browser"
        case .freshStream: next = "fresh-stream"
        }
        // `recovery`: what the controller decides (`recovery(for:alreadyRecovered:)`); with no
        // Polimi session it shows the page's message instead.
        return "play: player failed phase=\(phase) recovery=\(next) reason=\(PlayFailureReason.playerFailure.rawValue) error=\(PlaybackDiagnostics.errorName(cause))"
    }

    /// `confirmed` (typed, or read from the session file), `profile` (taken from WeBeep in this
    /// session) or `none`: the Play log's word for the address, which is never logged itself.
    nonisolated static func emailDiagnosis(_ email: PolimiEmail?, fromProfile: Bool) -> String {
        guard email != nil else { return "none" }
        return fromProfile ? "profile" : "confirmed"
    }

    private func playNatively(_ recording: RecmanRecording, request: Int, browser: RecmanBrowsing, generation: Int) async throws {
        // No address yet: the WeBeep profile's is taken now (at most once per epoch), so the
        // very first Play works without the Settings row ever having appeared.
        if confirmedEmail == nil {
            await learnEmail()
            guard generation == self.generation else { return }
        }
        // Where the address came from, never the address: with none, a Play that needs a Webex
        // sign-in can only show the message.
        let emailState = Self.emailDiagnosis(confirmedEmail, fromProfile: emailFromProfile)
        // A newer Play cancelled this one while the address was looked up (#194): no browser
        // operation for a lecture the student no longer wants.
        try Task.checkCancellation()
        PlaybackDiagnostics.log.notice("play: start email=\(emailState, privacy: .public)")
        let stream: RecordingStream
        // A player link remembered from an earlier Play of this lecture skips the Recman archive
        // (`PlayerLinkMemory`); the stream itself is always asked fresh. `recoverStream` falls back
        // to the full lookup when Webex no longer knows the link, and a failure forgets it.
        let linkOwner = resumeOwner()
        let linkIdentity = RecordingsStudyState.identity(recording)
        let remembered = linkOwner.flatMap { playerLinks.link(owner: $0, identity: linkIdentity, now: now()) }
        // A lecture prepared ahead (`lectureIntent`) for this very recording and account, inside its
        // time to live, spares the whole lookup: the player already has its item loading. Another
        // lecture's preparation is a miss and goes with this Play; an expired or foreign one is stale.
        let prepared = PlaybackPreparePolicy.status(
            heldOwner: preparedLecture?.owner, heldIdentity: preparedLecture?.identity,
            age: preparedLecture.map { now().timeIntervalSince($0.at) }, owner: linkOwner, identity: linkIdentity,
            timeToLive: prepareTimeToLive)
        PlaybackTimeline.shared.notePrepared(prepared.rawValue)
        PlaybackDiagnostics.log.notice("play: prepared=\(prepared.rawValue, privacy: .public)")
        // An expired or foreign preparation is dropped, in the player too: its item must not be reused.
        if prepared == .stale { forgetPrepared() }
        let preparedStream = prepared == .hit ? preparedLecture?.stream : nil
        do {
            if let preparedStream {
                stream = preparedStream
            } else if let remembered {
                PlaybackDiagnostics.log.notice("play: remembered player link")
                stream = try await browser.recoverStream(for: recording, player: remembered, email: confirmedEmail)
            } else {
                stream = try await browser.stream(for: recording, email: confirmedEmail)
            }
        } catch {
            guard generation == self.generation else { return }
            let (cause, found) = Self.streamFailureCause(error)
            // Forget the link only when it (or the fallback after it) was refused: not for a
            // cancellation, a network blip (`unavailable`) or a sign-in / email the student must
            // still give, none of which says anything about the link (`streamFailureOutcome`).
            if let linkOwner, Self.streamFailureOutcome(cause) == .browser {
                playerLinks.discard(owner: linkOwner, identity: linkIdentity)
            }
            let diagnosis = Self.playDiagnosis(cause)
            PlaybackDiagnostics.log.notice("\(diagnosis, privacy: .public)")
            guard Self.streamFailureOutcome(cause) == .browser else { throw cause }
            log.notice("Native playback not available: opening the browser")
            let url = try await playerLink(for: recording, browser: browser, found: found)
            guard generation == self.generation, request == openingRequest else { return }
            playbackURLs[RecordingsStudyState.identity(recording)] = url
            finishOpening(recording, url: url, action: .play)
            return
        }
        guard generation == self.generation else { return }
        // A newer click replaced this one while the stream was being found: it wins.
        guard request == openingRequest else { return }
        recoveredLectures.remove(recording.id)
        recoveryEpisode = nil
        PlaybackDiagnostics.log.notice("play: stream found, handing it to the player")
        PlaybackTimeline.shared.mark(.streamLookup)
        // The stream API just answered with a stream: the Webex ticket works right now.
        webexTicketConfirmedAt = now()
        // Only a link the archive or Webex just confirmed is remembered, under the account that asked.
        if let linkOwner, let link = stream.player { playerLinks.store(link, owner: linkOwner, identity: linkIdentity, now: now()) }
        // The player takes the prepared item over (`RecordingPlayerController.play`) or drops it:
        // either way the preparation is spent.
        preparedExpiry?.cancel()
        preparedExpiry = nil
        preparedLecture = nil
        let asked = agentStart.flatMap { $0.identity == linkIdentity ? $0.at : nil }
        agentStart = nil
        startPlayer(stream, for: recording, startAt: asked ?? RecordingPlaybackProgress.startAt(stored: storedPosition(for: recording)))
        markOpened(recording)
    }

    /// What `startPlayer` plays after a switch: the filter of `kind`, or nil, Webex's stream.
    private struct AudioSwitch { let kind: AudioEnhancementKind? }

    /// Hands the stream to the player, creating it on first use. The title is the archive's own
    /// (already on the page), not Webex's; the stream address is never logged.
    ///
    /// `enhanced` is the switch to or from a local filter (`audioActionChosen`): `stream` is
    /// then the filter's address or the original, and the original stays the one remembered.
    /// Any other call is a stream from Webex (a Play, a recovery), which becomes the lecture's
    /// original; it plays through a new filter instead when the student left "Audio migliorato"
    /// on and the filter hasn't failed for this lecture (so a failing filter can't loop).
    private func startPlayer(_ stream: RecordingStream, for recording: RecmanRecording, startAt: TimeInterval?, enhanced: AudioSwitch? = nil) {
        let played = stream
        // Whatever stream this is, a recovery still waiting for its turn is moot, and so is a
        // switch to the filter that was waiting for the stream it replaces.
        cancelScheduledRecovery()
        cancelEnhancedSwitch(reason: "superseded", stopSession: false)
        var startedSession: (kind: AudioEnhancementKind, key: String, address: URL)?
        if let enhanced {
            enhancedAudioInUse = enhanced.kind
        } else {
            learnManualDetails(of: recording, from: stream)
            // A new stream: whatever filtered the previous one reads an address now replaced.
            audioEnhancer?.stop()
            enhancedAudioInUse = nil
            if let owner = resumeOwner() {
                let key = AudioEnhancer.copyKey(owner: owner, identity: RecordingsStudyState.identity(recording))
                audioLecture = (recording.id, key, stream)
                let enhancer = currentAudioEnhancer()
                let kind = preferredEnhancedAudioKind
                // The player starts on Webex's own stream, not on the filter's address: the filter
                // is ready only once its first segment is made (2-3 s), Webex's stream in a
                // fraction of that. The filter works on the position meanwhile and the player
                // switches to it (`runEnhancedSwitch`); `played` stays the original.
                if defaults.bool(forKey: Self.prefersEnhancedAudioKey), enhancer.canStart(key), let url = enhancer.start(key: key, stream: stream.url, kind: kind) {
                    startedSession = (kind, key, url)
                }
            } else {
                audioLecture = nil
            }
        }
        enhancedStartAt = startAt
        let player = currentPlayer()
        // Before the call: the lecture this one replaces reports its position inside `play`.
        nowPlaying[recording.id] = recording
        currentLectureID = recording.id
        if enhanced == nil { activePlayerLink = stream.player }
        lectureStarts += 1
        // The replaced lecture's report inside `play` reads this to tell an end from a re-play.
        pendingPlayID = recording.id
        let metadata = playbackMetadata(for: recording, stream: stream)
        playbackMetadata = (recording.id, metadata)
        (player as? RecordingPlayerController)?.prefersInlinePlayback = LectureOverlayPolicy.installs(route: lecturePlaybackRoute, recording: recording, owner: manualLessonOwner)
        // A swap of audio source mid-lecture resumes exactly where it is, even in the first seconds.
        (player as? RecordingPlayerController)?.exactResumeForNextPlay = enhanced != nil
        player.play(played.url, title: recording.title.isEmpty ? (stream.title ?? "") : recording.title, cookies: [], startAt: startAt, recordingID: recording.id, metadata: metadata)
        pendingPlayID = nil
        if let native = player as? RecordingPlayerController {
            let route = lecturePlaybackRoute
            let installs = LectureOverlayPolicy.installs(route: route, recording: recording, owner: manualLessonOwner)
            presentedLecture = installs ? route : nil
            native.configureLectureFullscreen(recordings: self, model: installs ? route.map { lectureModel(for: $0) } : nil)
        }
        if let startedSession {
            beginEnhancedSwitch(recordingID: recording.id, kind: startedSession.kind, key: startedSession.key, address: startedSession.address)
        }
        publishAudioState()
        nowPlaying = nowPlaying.filter { $0.key == recording.id }
        recoveredLectures = recoveredLectures.intersection(nowPlaying.keys)
        startWatchSession(for: recording, at: startAt ?? 0, streamDuration: stream.duration)
    }

    /// What Now Playing shows for `recording`: the same metadata as before when this is a
    /// recovery of the lecture still in the player, else its title with the course the student
    /// chose (`playbackCourse`), read afresh.
    private func playbackMetadata(for recording: RecmanRecording, stream: RecordingStream) -> RecordingPlaybackMetadata {
        if let playbackMetadata, playbackMetadata.recordingID == recording.id, recoveredLectures.contains(recording.id) {
            return playbackMetadata.metadata
        }
        var preferred: Int64?
        if let menuPlayCourse, menuPlayCourse.recordingID == recording.id { preferred = menuPlayCourse.courseID }
        else if case .course(let id) = study.destination { preferred = id }
        menuPlayCourse = nil
        let course = Self.playbackCourse(for: recording, preferredID: preferred, in: courses())
        return RecordingPlaybackMetadata(recording: recording, course: course, streamTitle: stream.title)
    }

    /// The WeBeep course `recording` is played from: the course the student chose
    /// (`preferredID`: the menu line's course, or the page's selected course) when it is the
    /// recording's own (same archive key); otherwise the one course with that key, nil when none
    /// or several. Two WeBeep courses can share a key (a course split in sections): re-matching
    /// alone would then drop the name and picture of the one the student opened.
    nonisolated static func playbackCourse(for recording: RecmanRecording, preferredID: Int64?, in courses: [RemoteCourseSummary]) -> RemoteCourseSummary? {
        if let preferredID, let course = courses.first(where: { $0.id == preferredID }),
           let key = RecmanCourseKey(course: course), key == RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear) {
            return course
        }
        return RecordingPlaybackMetadata.course(of: recording, in: courses)
    }

    private func currentPlayer() -> RecordingPlaying {
        if let player { return player }
        let player = makePlayer()
        // Both arrive on the main actor (the player hops before calling them).
        player.onPositionCheckpoint = { [weak self] checkpoint in
            self?.playerCheckpoint(checkpoint)
        }
        player.onProgress = { [weak self] id, position, duration in
            self?.playerProgress(id: id, position: position, duration: duration)
        }
        player.onFailure = { [weak self] id, failure in
            self?.playerFailed(id: id, failure: failure)
        }
        player.onAudioAction = { [weak self] id, action in
            self?.audioActionChosen(id: id, action: action)
        }
        player.onClose = { [weak self] id in
            self?.playerClosed(id: id)
        }
        self.player = player
        lecturePlayer = player as? RecordingPlayerController
        return player
    }

    var isPlayerOpen: Bool { player?.isOpen ?? false }
    /// Whether the player's window is the key window: the «Lezione» menu's commands act only then
    /// (issue #337), as the player's own keys do.
    var isPlayerWindowKey: Bool {
        guard let native = player as? RecordingPlayerController else { return false }
        return native.window?.isKeyWindow == true || (native.prefersInlinePlayback && native.inlineHost?.window?.isKeyWindow == true)
    }

    /// A «Lezione» menu command for the open player (issue #337): the same entry point as the
    /// player window's own keys (`RecordingPlayerController.performShortcut`). Nothing without an
    /// open player, or with a test double.
    func performPlayerShortcut(_ shortcut: PlayerShortcut) {
        guard isPlayerOpen, let player = player as? RecordingPlayerController else { return }
        player.performShortcut(shortcut)
    }

    /// For code that raised BeepBar to a regular app and finds a lecture open when it is done
    /// (`WeBeepAuthenticationController.chooseRoot`): the player restores `policy` when it closes.
    func keepPolicyAfterLecture(_ policy: NSApplication.ActivationPolicy) {
        player?.adoptPolicyToRestore(policy)
    }

    /// The identity the lecture belongs to is going away (disconnect, university or
    /// account change): the player closes and its last report is refused. Disabling instead
    /// preserves its final checkpoint. Safe with no player.
    private func closePlayerForIdentityChange(preservingResumePoints: Bool = false) {
        if preservingResumePoints { player?.close() }
        nowPlaying = [:]
        currentLectureID = nil
        activePlayerLink = nil
        recoveredLectures = []
        recoveryEpisode = nil
        cancelScheduledRecovery()
        // `playbackMetadata = nil` is a defensive duplicate: the metadata is only read for a
        // lecture in `recoveredLectures` (`playbackMetadata(for:stream:)`), which was just emptied,
        // so no test can tell it from the line above (`anAccountChangeDropsThePlaybackMetadata`
        // checks the observable result). It stays so the previous account's course name and
        // picture address never linger in memory if that read condition is ever loosened.
        // `menuPlayCourse = nil` is NOT redundant: it is consumed only by a Play that reaches the
        // player, so one that ended in the browser leaves it set, and it beats the selected course
        // (`aMenuCourseNeverPlayedDoesNotSurviveAnAccountChange`).
        playbackMetadata = nil
        menuPlayCourse = nil
        // The filter reads the going account's stream; its lecture is no one's now, and what
        // it remembers (lectures where it failed) goes with the account.
        cancelEnhancedSwitch(reason: "identity-change", stopSession: false)
        audioEnhancer?.removeAll()
        audioLecture = nil
        enhancedAudioInUse = nil
        // The sessions belong to the account going away; `forgetSeen` clears the rest.
        sessions = [:]
        if !preservingResumePoints { player?.close() }
    }

    // MARK: Enhanced audio

    /// The player window closed with `id` on screen. No window, no listener: the filter ends
    /// with the lecture, even one closed before it was ready, which sends no `.closed`
    /// checkpoint (its server, ffmpeg runs and files outlived the window, found in review).
    private func playerClosed(id: String) {
        guard currentLectureID == id else { return }
        activePlayerLink = nil
        // The window is gone: no recovery may fetch, show a banner or open the browser for it.
        cancelScheduledRecovery()
        recoveryEpisode = nil
        cancelEnhancedSwitch(reason: "closed", stopSession: false)
        audioEnhancer?.stop()
        enhancedAudioInUse = nil
    }

    // MARK: Switching to enhanced audio after the start

    /// Starts waiting for the filter to be ready around where the lecture is, to switch to it.
    /// The player is already playing Webex's own stream; the lecture, filter session and
    /// generation are checked again at every step (`isCurrentSwitch`), so a lecture left, a
    /// replaced stream or a turn-off ends the wait and the switch never lands late.
    private func beginEnhancedSwitch(recordingID: String, kind: AudioEnhancementKind, key: String, address: URL) {
        enhancementGeneration += 1
        let pending = PendingEnhancement(recordingID: recordingID, kind: kind, key: key, address: address,
                                         generation: enhancementGeneration, began: ContinuousClock.now)
        pendingEnhancement = pending
        enhancementTask?.cancel()
        enhancementTask = Task { @MainActor [weak self] in await self?.runEnhancedSwitch(pending) }
    }

    /// Ends the wait for the filter without switching. `stopSession`: also stop the filter (a
    /// turn-off, a kind change); callers that stop or replace it anyway pass false.
    private func cancelEnhancedSwitch(reason: String, stopSession: Bool) {
        guard pendingEnhancement != nil else { return }
        pendingEnhancement = nil
        enhancementTask?.cancel()
        enhancementTask = nil
        if stopSession { audioEnhancer?.stop() }
        PlaybackDiagnostics.log.notice("player: enhanced audio switch skipped reason=\(reason, privacy: .public)")
    }

    private func isCurrentSwitch(_ pending: PendingEnhancement) -> Bool {
        pendingEnhancement?.generation == pending.generation && !Task.isCancelled
    }

    /// Why the wait ended without a switch, when it was not cancelled from outside: the filter
    /// is stopped, the lecture stays on Webex's audio.
    private func abandonEnhancedSwitch(_ pending: PendingEnhancement, reason: String) {
        guard isCurrentSwitch(pending) else { return }
        pendingEnhancement = nil
        enhancementTask = nil
        audioEnhancer?.stop()
        PlaybackDiagnostics.log.notice("player: enhanced audio switch skipped reason=\(reason, privacy: .public)")
        publishAudioState()
    }

    /// Makes the filter ready where the lecture is and switches to it: the same replacement the
    /// audio selector makes (`startPlayer` with an `AudioSwitch`), at the position the lecture
    /// has reached, paused if it is paused. When the position moves on while a segment is made
    /// (a seek, a slow segment) the filter is asked again for the new one, a few times.
    private func runEnhancedSwitch(_ pending: PendingEnhancement) async {
        let margin = Self.enhancedSwitchMargin
        for _ in 0..<Self.enhancedSwitchAttempts {
            guard isCurrentSwitch(pending), let player, player.isOpen, currentLectureID == pending.recordingID else { return }
            let position = player.playbackPosition ?? 0
            let preparation = await currentAudioEnhancer().prepare(key: pending.key, at: position, margin: margin)
            guard isCurrentSwitch(pending), let open = self.player, open.isOpen, currentLectureID == pending.recordingID else { return }
            switch preparation {
            case .stale:
                abandonEnhancedSwitch(pending, reason: "session-replaced")
                return
            case .failed(let failure):
                // The filter's own failure marks the lecture, as a filter failing in playback
                // does; Webex or the connection failing for now is not the filter's fault.
                if failure == .unavailable { audioEnhancer?.markFailed(pending.key) }
                abandonEnhancedSwitch(pending, reason: "failed-\(failure)")
                return
            case .ready(let span):
                let now = open.playbackPosition ?? 0
                // The last segment's span is open-ended, so the end of a lecture is covered.
                guard span.contains(now), span.contains(now + margin) else { continue }
                performEnhancedSwitch(pending, player: open, position: now)
                return
            }
        }
        abandonEnhancedSwitch(pending, reason: "position-moved")
    }

    private func performEnhancedSwitch(_ pending: PendingEnhancement, player: RecordingPlaying, position: TimeInterval) {
        guard isEnabled, let lecture = audioLecture, lecture.recordingID == pending.recordingID, let recording = nowPlaying[pending.recordingID],
              resumeOwner() != nil else {
            abandonEnhancedSwitch(pending, reason: "lecture-changed")
            return
        }
        let wasPlaying = player.isPlaying
        let target = RecordingStream(url: pending.address, title: lecture.stream.title, duration: lecture.stream.duration, recordedAt: lecture.stream.recordedAt)
        let began = pending.began
        // Done waiting: cleared here, so `startPlayer` finds nothing to log as superseded.
        pendingEnhancement = nil
        enhancementTask = nil
        startPlayer(target, for: recording, startAt: position, enhanced: AudioSwitch(kind: pending.kind))
        // Paused at the switch: it lands silently and the lecture stays paused.
        if !wasPlaying { player.pause() }
        let elapsed = began.duration(to: ContinuousClock.now)
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        PlaybackDiagnostics.log.notice("player: enhanced audio switched after=\(ms)ms")
    }

    private func currentAudioEnhancer() -> AudioEnhancer {
        if let audioEnhancer { return audioEnhancer }
        let enhancer = makeAudioEnhancer()
        enhancer.onChange = { [weak self] key in
            guard let self, self.audioLecture?.key == key else { return }
            self.publishAudioState()
        }
        audioEnhancer = enhancer
        return enhancer
    }

    /// Tells the player what its audio selector (title bar) shows for the lecture on screen.
    private func publishAudioState() {
        guard let player, let id = currentLectureID else { return }
        guard let lecture = audioLecture, lecture.recordingID == id, resumeOwner() != nil else {
            player.showAudioEnhancement(nil, recordingID: id)
            return
        }
        player.showAudioEnhancement(currentAudioEnhancer().state(for: lecture.key, inUse: enhancedAudioInUse ?? pendingEnhancement?.kind, preferred: preferredEnhancedAudioKind), recordingID: id)
    }

    /// The student's choice in the player's audio selector, for the lecture `id` that was on screen.
    /// Checked again here (the point of action): the lecture may have changed meanwhile, or the
    /// account gone. Either way the lecture continues from the same position, playing or paused
    /// as it was: on, through a new local filter of the chosen kind (also when another kind was
    /// playing); off, from Webex's stream directly, with no filter left running. The kind
    /// already playing is a no-op.
    ///
    /// `enhancer.start` stops the running session before it can fail, so a kind that cannot
    /// start while another was playing leaves the player on a dead local address: the lecture
    /// goes back to its own stream at the same position, as the failure path does. From Off,
    /// nothing was running and nothing changes on screen but the state.
    private func audioActionChosen(id: String, action: PlayerAudioAction) {
        guard isEnabled, let lecture = audioLecture, lecture.recordingID == id, currentLectureID == id,
              let recording = nowPlaying[id], resumeOwner() != nil else { return }
        let enhancer = currentAudioEnhancer()
        // The lecture is still on Webex's audio, waiting for the filter: a choice changes what
        // the wait is for; nothing reloads, since the player is already on the original.
        if let pending = pendingEnhancement, pending.recordingID == id, case .use(let kind) = action, let player, player.isOpen {
            guard kind != pending.kind else { return }
            cancelEnhancedSwitch(reason: kind == nil ? "turned-off" : "kind-changed", stopSession: true)
            if let kind {
                if let url = enhancer.start(key: lecture.key, stream: lecture.stream.url, kind: kind) {
                    defaults.set(kind.rawValue, forKey: Self.enhancedAudioKindKey)
                    beginEnhancedSwitch(recordingID: id, kind: kind, key: lecture.key, address: url)
                }
            } else {
                // "Spento" leaves the kind key alone: it stays the last kind used.
                defaults.set(false, forKey: Self.prefersEnhancedAudioKey)
            }
            publishAudioState()
            return
        }
        guard case .use(let kind) = action, kind != enhancedAudioInUse, let player, player.isOpen else { return }
        let position = player.playbackPosition
        let wasPlaying = player.isPlaying
        let target: RecordingStream
        if let kind {
            guard let url = enhancer.start(key: lecture.key, stream: lecture.stream.url, kind: kind) else {
                if enhancedAudioInUse != nil {
                    enhancedAudioInUse = nil
                    startPlayer(lecture.stream, for: recording, startAt: position, enhanced: AudioSwitch(kind: nil))
                    if !wasPlaying { player.pause() }
                }
                publishAudioState()
                return
            }
            target = RecordingStream(url: url, title: lecture.stream.title, duration: lecture.stream.duration, recordedAt: lecture.stream.recordedAt)
            defaults.set(kind.rawValue, forKey: Self.enhancedAudioKindKey)
        } else {
            enhancer.stop()
            target = lecture.stream
        }
        // "Spento" leaves the kind key alone: it stays the last kind used.
        defaults.set(kind != nil, forKey: Self.prefersEnhancedAudioKey)
        // Same lecture, same id: the player keeps its zoom, the position is reported as a
        // replacement checkpoint and the watch session continues.
        startPlayer(target, for: recording, startAt: position, enhanced: AudioSwitch(kind: kind))
        if !wasPlaying { player.pause() }
    }

    // MARK: Where you stopped

    private func resumeOwner() -> Int? {
        guard isEnabled, let owner = sessionOwner ?? ownerUserID() else { return nil }
        // The account WeBeep says is connected, when it is known, must be the one the session
        // was made for: positions are never written under a different one.
        if let current = ownerUserID(), current != owner { return nil }
        return owner
    }

    /// The stored positions of `owner`: another account's are never read, and unreadable ones
    /// count as empty (a lost position costs a few seconds of scrubbing, not data).
    private func loadedResumePoints(owner: Int) -> RecordingResumePoints {
        if let resumePoints, resumePoints.owner == owner { return resumePoints }
        var loaded = RecordingResumePoints(owner: owner)
        if let data = defaults.data(forKey: Self.resumePointsKey),
           let stored = try? PropertyListDecoder().decode(RecordingResumePoints.self, from: data), stored.owner == owner {
            loaded = stored
        }
        resumePoints = loaded
        return loaded
    }

    private func storedPosition(for recording: RecmanRecording) -> TimeInterval? {
        guard let owner = resumeOwner() else { return nil }
        return loadedResumePoints(owner: owner).position(for: RecordingsStudyState.identity(recording))
    }

    /// The player's report of where the student stopped. The resume point is written only when it
    /// changes what is stored; a lecture watched to the end is forgotten and counts as seen. The
    /// same report is a watch-progress checkpoint (`recordWatchCheckpoint`).
    private func playerCheckpoint(_ checkpoint: RecordingCheckpoint) {
        let id = checkpoint.id
        if checkpoint.reason == .closed, currentLectureID == id {
            playbackIntent += 1
        }
        // The lecture left the player: its Now Playing metadata is no longer a recovery's to reuse.
        // A defensive duplicate of the `recoveredLectures` condition in `playbackMetadata(for:stream:)`
        // (a fresh Play removes the lecture from that set first); it only frees the stored value.
        // The rule itself is tested by `aReplayAfterAWindowClosedBeforeReadyReadsTheCourseAgain`,
        // which closes without a checkpoint so only the set's condition decides.
        if checkpoint.reason == .closed, playbackMetadata?.recordingID == id { playbackMetadata = nil }
        // The student's pause while a recovered stream plays: marks the episode (`recoveryEpisode`).
        // The `.paused` checkpoint is the one signal that is only the student's: every pause the
        // player makes itself reports something else or nothing (`fail` and `failStale` report
        // `.failed`, a close `.closed`, a replacement `.replaced`; a pause before the item is
        // ready reports nothing), and the end of the lecture, which also reports `.paused`, is
        // left out by position.
        if checkpoint.reason == .paused, var episode = recoveryEpisode, episode.lectureID == id,
           episode.resumedFrom != nil, !Self.isAtEnd(checkpoint) {
            episode.studentPaused = true
            recoveryEpisode = episode
        }
        guard let recording = nowPlaying[id], let owner = resumeOwner() else { return }
        recordWatchCheckpoint(checkpoint, of: recording, owner: owner)
        let update = RecordingPlaybackProgress.update(position: checkpoint.position, duration: checkpoint.duration)
        var points = loadedResumePoints(owner: owner)
        if points.apply(update, for: RecordingsStudyState.identity(recording)) {
            resumePoints = points
            if points.entries.isEmpty {
                if defaults.object(forKey: Self.resumePointsKey) != nil { defaults.removeObject(forKey: Self.resumePointsKey) }
            } else if let data = try? PropertyListEncoder().encode(points) {
                defaults.set(data, forKey: Self.resumePointsKey)
            } else {
                log.error("Couldn't save the playback position")
            }
        }
        if update == .finished, let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear) {
            scheduleAcknowledge([recording.id], for: key)
        }
    }

    /// Whether a `.paused` checkpoint is the lecture reaching its end rather than a pause: within
    /// `RecordingPlayerPolicy.resumeMargin` of a known duration.
    nonisolated private static func isAtEnd(_ checkpoint: RecordingCheckpoint) -> Bool {
        guard let duration = checkpoint.duration, duration.isFinite, duration > 0 else { return false }
        return checkpoint.position > duration - RecordingPlayerPolicy.resumeMargin
    }

    /// Removes stored positions that don't belong to `owner`, without a controller: an account
    /// change in a launch that never created Recordings must not leave the previous account's
    /// places behind. Unreadable data goes too (it can't be shown to be this account's).
    nonisolated static func forgetResumePoints(in defaults: UserDefaults, notOwnedBy owner: Int) {
        guard let data = defaults.data(forKey: resumePointsKey) else { return }
        if let stored = try? PropertyListDecoder().decode(RecordingResumePoints.self, from: data), stored.owner == owner { return }
        defaults.removeObject(forKey: resumePointsKey)
    }

    /// Removes the "email removed" marker (`emailDeclinedKey`) unless it is `owner`'s, without a
    /// controller: an account change in a launch that never created Recordings.
    nonisolated static func forgetEmailOptOut(in defaults: UserDefaults, notOwnedBy owner: Int) {
        guard defaults.object(forKey: emailDeclinedKey) != nil, defaults.integer(forKey: emailDeclinedKey) != owner else { return }
        defaults.removeObject(forKey: emailDeclinedKey)
    }

    /// The stored expiry-notification record, nil when absent or unreadable (unreadable counts as
    /// never armed: silent, and the next sign-in rewrites it).
    nonisolated static func expiryNotice(in defaults: UserDefaults) -> RecordingsSessionExpiryNotice.Record? {
        defaults.data(forKey: expiryNoticeKey).flatMap { try? JSONDecoder().decode(RecordingsSessionExpiryNotice.Record.self, from: $0) }
    }

    nonisolated static func setExpiryNotice(_ record: RecordingsSessionExpiryNotice.Record?, in defaults: UserDefaults) {
        guard let record, let data = try? JSONEncoder().encode(record) else {
            if defaults.object(forKey: expiryNoticeKey) != nil { defaults.removeObject(forKey: expiryNoticeKey) }
            return
        }
        // Compared as records, not bytes: JSON key order isn't stable, and a run that changes
        // nothing must write nothing (principle 4).
        if expiryNotice(in: defaults) != record { defaults.set(data, forKey: expiryNoticeKey) }
    }

    /// Removes the record unless it is `owner`'s, without a controller: an account change in a
    /// launch that never created Recordings.
    nonisolated static func forgetExpiryNotice(in defaults: UserDefaults, notOwnedBy owner: Int) {
        guard defaults.object(forKey: expiryNoticeKey) != nil, expiryNotice(in: defaults)?.owner != owner else { return }
        defaults.removeObject(forKey: expiryNoticeKey)
    }

    /// The record goes with the identity, like the email marker: turn-off, disconnect and account change.
    private func forgetExpiryNotice() {
        Self.setExpiryNotice(nil, in: defaults)
    }

    /// A Polimi session is PROVEN to work: a sign-in reached the archive, or the archive answered
    /// a listing or a player-link request (`browser.recordings` / `browser.playbackURL`, never a
    /// manual Webex link or a cached link, which don't ask Polimi) with a saved or candidate session. Never called for cookies that were
    /// merely found or offered, which may not work (a new user would be told about an expiry they
    /// never had). Always `.armed`, from a spent or absent record alike
    /// (`RecordingsSessionExpiryNotice.afterSignIn`).
    private func armExpiryNotice() {
        // The archive answered a real request: the session works, warming may resume.
        warmStopped = false
        guard let owner = sessionOwner ?? ownerUserID() else { return }
        Self.setExpiryNotice(RecordingsSessionExpiryNotice.afterSignIn(owner: owner), in: defaults)
    }

    /// The marker goes with the identity: turn-off, disconnect and account change.
    private func forgetEmailOptOut() {
        if defaults.object(forKey: Self.emailDeclinedKey) != nil { defaults.removeObject(forKey: Self.emailDeclinedKey) }
    }

    /// Whether the student of `owner` removed the address in Settings (in any launch).
    private func emailDeclined(by owner: Int?) -> Bool {
        guard let owner, defaults.object(forKey: Self.emailDeclinedKey) != nil else { return false }
        return defaults.integer(forKey: Self.emailDeclinedKey) == owner
    }

    /// Positions are removed on disconnect, university change and account change.
    private func forgetResumePoints() {
        resumePoints = nil
        if defaults.object(forKey: Self.resumePointsKey) != nil { defaults.removeObject(forKey: Self.resumePointsKey) }
    }

    // MARK: Watch progress

    /// One lecture's playing session, numbered so a failed save can be superseded by a later
    /// checkpoint of the same session only.
    private struct LiveWatchSession {
        let serial: Int
        /// `RecordingsStudyState.identity` of the lecture, for its live value in the model.
        let identity: String
        var progress: RecordingWatchSession
    }

    /// A checkpoint whose save failed, kept for the next checkpoint (`unsavedCheckpoints`).
    /// `owner` travels with the event and is checked again at commit (`isCurrentIdentity`), so a
    /// retry can never be written under another account, even across an account change that
    /// doesn't go through `forgetSeen` (no saved Polimi session; see `webBeepAccountChanged`).
    private struct UnsavedCheckpoint {
        let recording: RecmanRecording
        let owner: Int
        var event: RecordingProgressEvent
        /// `untickCounts[identity]` when the event was queued: see `retryUnsavedCheckpoints`.
        var untickEpoch: Int
    }

    /// At most this many failed checkpoints are kept for a retry (the most recent sessions). Under
    /// a disk that keeps failing each ended lecture would add one and every checkpoint re-queue
    /// them all (principle 6); a lecture dropped here loses only its unsaved progress, never a
    /// done mark (those are the student's ticks, which report their failure instead).
    static let maxUnsavedCheckpoints = 20

    /// Whether the student can tick lectures: on, and the account known (rows are keyed by it).
    var canEditProgress: Bool { resumeOwner() != nil }

    /// Starts (or continues) the session of the lecture just handed to the player, observing
    /// where it starts. A recovery or a Play again of the same lecture continues its session:
    /// neither ends the lecture, so a crossing seen before it still counts at the close. Sessions
    /// of lectures no longer in `nowPlaying` go (a stream that never started reports nothing).
    /// `start` is 0 from the beginning; with no known length (neither the stream's nor the
    /// archive's) the session starts unobserved (`RecordingWatchSession(start: nil)`).
    ///
    /// The start is not published as a live value: a stream that never becomes ready reports
    /// nothing (no tick, no checkpoint), and a live value set here would linger on the row and in
    /// the summary as a percentage nobody saved. The first tick or checkpoint shows it.
    private func startWatchSession(for recording: RecmanRecording, at start: TimeInterval, streamDuration: TimeInterval?) {
        // A lecture closed before it was ready leaves the player without a report: its session
        // goes when another lecture takes its place.
        for (id, gone) in sessions where nowPlaying[id] == nil {
            sessions[id] = nil
            watchProgress.setLive(nil, for: gone.identity)
        }
        guard resumeOwner() != nil else { return }
        let fraction = RecordingWatchProgress.fraction(position: start, playerDuration: streamDuration, archiveMinutes: recording.minutes)
        if var session = sessions[recording.id] {
            if let fraction { session.progress.observe(fraction) }
            sessions[recording.id] = session
        } else {
            sessions[recording.id] = newSession(for: recording, start: fraction)
        }
    }

    /// The stream of `id` never started (`RecordingPlaybackFailure.beforeReady`): the player
    /// closed its window without a report, so the session ends here, with nothing to save. Kept
    /// otherwise, a Play of the same lecture after the browser fallback would continue it.
    private func endWatchSessionBeforeReady(_ id: String) {
        guard let gone = sessions.removeValue(forKey: id) else { return }
        watchProgress.setLive(nil, for: gone.identity)
    }

    /// A periodic tick from the playing lecture: memory only. Moves the window's bar and the
    /// course's live summary; never a write, never `watchSummaries` (the menu changes at
    /// checkpoints only). Refused for a lecture no longer playing or an unknown account.
    private func playerProgress(id: String, position: TimeInterval, duration: TimeInterval?) {
        // A recovered stream that has played a while ends the failure episode, so its attempts
        // are forgotten (`recoveryEpisode`). Media time, no clock.
        if var episode = recoveryEpisode, episode.lectureID == id {
            if let from = episode.resumedFrom {
                if position - from >= RecordingStreamPolicy.stablePlayback {
                    recoveryEpisode = nil
                } else if position < from {
                    // A seek back: counted from where playback is now, not from a position the
                    // student has left behind (the difference would stay negative).
                    episode.resumedFrom = position
                    recoveryEpisode = episode
                }
            } else {
                episode.resumedFrom = position
                recoveryEpisode = episode
            }
        }
        guard let recording = nowPlaying[id], resumeOwner() != nil,
              let fraction = RecordingWatchProgress.fraction(position: position, playerDuration: duration, archiveMinutes: recording.minutes) else { return }
        var session = sessions[id] ?? newSession(for: recording, start: nil)
        session.progress.observe(fraction)
        sessions[id] = session
        publishLive(of: recording)
    }

    private func newSession(for recording: RecmanRecording, start: Double?) -> LiveWatchSession {
        sessionSerial += 1
        return LiveWatchSession(serial: sessionSerial, identity: RecordingsStudyState.identity(recording), progress: RecordingWatchSession(start: start))
    }

    /// The session's latest position into the model and the course's live summary, if it moved.
    private func publishLive(of recording: RecmanRecording) {
        let identity = RecordingsStudyState.identity(recording)
        let fraction = sessions[recording.id]?.progress.lastFraction
        guard watchProgress.live[identity] != fraction else { return }
        watchProgress.setLive(fraction, for: identity)
        if let key = Self.courseKey(of: recording) { refreshWatchSummary(for: key, persist: false) }
    }

    /// A player checkpoint as watch progress. The checkpoint's own position is observed first:
    /// ticks stop at a pause, so it is the only report of where the lecture really stopped. A
    /// close, or a replacement by another lecture (`pendingPlayID`), ends the session. Then the
    /// event goes on the write chain, after any checkpoint whose save failed earlier.
    private func recordWatchCheckpoint(_ checkpoint: RecordingCheckpoint, of recording: RecmanRecording, owner: Int) {
        var session = sessions[checkpoint.id] ?? newSession(for: recording, start: nil)
        if let fraction = RecordingWatchProgress.fraction(position: checkpoint.position, playerDuration: checkpoint.duration, archiveMinutes: recording.minutes) {
            session.progress.observe(fraction)
        }
        learnManualLength(of: recording, seconds: checkpoint.duration)
        let closes = RecordingWatchProgress.checkpointCloses(reason: checkpoint.reason, reportedID: checkpoint.id, nextID: pendingPlayID)
        checkpointSequence += 1
        session.progress.stamp(checkpointSequence)
        latestCheckpoint[session.identity] = checkpointSequence
        sessions[checkpoint.id] = session
        // Also at a close: until the save lands, the row shows where the student left.
        publishLive(of: recording)
        if closes { sessions[checkpoint.id] = nil }
        // This session's own older failed checkpoint is superseded by this one.
        unsavedCheckpoints[session.serial] = nil
        retryUnsavedCheckpoints()
        enqueueProgress(.checkpoint(session: session.progress, closes: closes), for: recording, owner: owner, serial: session.serial,
                        untickEpoch: untickCounts[session.identity, default: 0], autoRemove: RecordingWatchProgress.removesFromWatchlist(session.progress, closes: closes))
    }

    /// Re-queues every failed checkpoint, oldest session first. One overtaken by an un-tick of
    /// its lecture (the count changed since it was queued) loses its crossing first: retried as
    /// it was, a close seen at 95 % before the un-tick would complete the lecture again, undoing
    /// the student's choice (`applyCheckpoint` completes a blocked lecture on a crossing).
    private func retryUnsavedCheckpoints() {
        for serial in unsavedCheckpoints.keys.sorted() {
            guard var unsaved = unsavedCheckpoints.removeValue(forKey: serial) else { continue }
            let identity = RecordingsStudyState.identity(unsaved.recording)
            let current = untickCounts[identity, default: 0]
            if case .checkpoint(var session, let closes) = unsaved.event {
                if unsaved.untickEpoch != current { session.resetCrossing() }
                if session.sequence < latestCheckpoint[identity, default: 0] {
                    session.supersedePosition()
                    // Where the student is now decides the bookmark too.
                    if pendingBookmarkRemoval[identity] == serial { pendingBookmarkRemoval[identity] = nil }
                }
                unsaved.event = .checkpoint(session: session, closes: closes)
                unsaved.untickEpoch = current
            }
            enqueueProgress(unsaved.event, for: unsaved.recording, owner: unsaved.owner, serial: serial, untickEpoch: unsaved.untickEpoch)
        }
    }

    /// The student ticks (`done`) or un-ticks a lecture ("done / attended in person"). The row
    /// keeps showing the saved value, disabled, until the write commits, like the "new" dots;
    /// a failed save says so with the history banner and leaves the saved value. Un-ticking also
    /// forgets the crossing the playing session has seen, at once rather than at commit: a close
    /// queued behind the un-tick must already carry the reset session.
    /// An accepted click invokes `onSave` once, with false on failure or identity change. The
    /// return value only reports acceptance, not whether the asynchronous write committed.
    @discardableResult
    func setDone(_ recording: RecmanRecording, _ done: Bool, onSave: (@MainActor (Bool) -> Void)? = nil) -> Bool {
        setDone(recording, done, removingManualBookmark: false, onSave: onSave)
    }

    private func setDone(_ recording: RecmanRecording, _ done: Bool, removingManualBookmark: Bool, onSave: (@MainActor (Bool) -> Void)?) -> Bool {
        // The key first: a recording without a valid course key can't be written, and must not
        // leave its checkbox pending forever. A manual lesson has none and is saved with the
        // lessons instead (`applyManualProgress`, which clears the pending state itself).
        guard let owner = resumeOwner(), Self.courseKey(of: recording) != nil || ManualWebexLesson.isManual(recording) else { return false }
        let identity = RecordingsStudyState.identity(recording)
        guard !watchProgress.pending.contains(identity) else { return false }
        if !done {
            sessions[recording.id]?.progress.resetCrossing()
            untickCounts[identity, default: 0] += 1
            cancelBookmarkRemoval(identity)
        }
        watchProgress.setPending(true, for: identity)
        enqueueProgress(.manual(done: done), for: recording, owner: owner, serial: nil, untickEpoch: untickCounts[identity, default: 0], autoRemove: removingManualBookmark, onSave: onSave)
        return true
    }

    private func cancelBookmarkRemoval(_ identity: String) {
        pendingBookmarkRemoval[identity] = nil
        pendingWatchlistTickRemoval[identity] = nil
    }

    /// A Watchlist completion removes the bookmark only after its progress write was accepted by
    /// the store. A manual lesson's progress and membership live in the same store and commit in
    /// one save. Archive bookmarks stay until SQLite commits, and any newer membership choice wins.
    /// The callback reports the save and whether this operation actually removed a bookmark.
    @discardableResult
    func completeFromWatchlist(_ bookmark: RecordingsStudyState.Bookmark, takeOff: Bool,
                               onSave: @escaping @MainActor (Bool, Bool) -> Void) -> Bool {
        let recording = bookmark.recording
        let identity = bookmark.id
        guard !watchProgress.pending.contains(identity) else { return false }
        if ManualWebexLesson.isManual(recording) {
            let wasWatchlisted = manualLessons.lesson(id: recording.id)?.isWatchlisted == true
            return setDone(recording, true, removingManualBookmark: takeOff, onSave: { [weak self] saved in
                let removed = saved && takeOff && wasWatchlisted && self?.manualLessons.lesson(id: recording.id)?.isWatchlisted == false
                onSave(saved, removed)
            })
        }
        let token = UUID()
        if takeOff, study.contains(recording) { pendingWatchlistTickRemoval[identity] = token }
        let accepted = setDone(recording, true, onSave: { [weak self] saved in
            guard let self else { onSave(false, false); return }
            let mayRemove = self.pendingWatchlistTickRemoval[identity] == token
            if mayRemove { self.pendingWatchlistTickRemoval[identity] = nil }
            let removed = saved && mayRemove && self.study.contains(recording) && self.setWatchlisted(bookmark, false)
            onSave(saved, removed)
        })
        if !accepted, pendingWatchlistTickRemoval[identity] == token { pendingWatchlistTickRemoval[identity] = nil }
        return accepted
    }

    /// Capture the exact prior progress and identity before queuing the Watchlist completion.
    /// Undo restores membership only when that completion actually took the bookmark off.
    func captureWatchlistUndo(_ bookmark: RecordingsStudyState.Bookmark) -> (@MainActor (Bool) async -> Bool)? {
        guard let owner = resumeOwner() else { return nil }
        let history = seenHistory
        let prior = committedEntry(of: bookmark.recording)
        return { [weak self] removed in
            guard let self, self.isCurrentIdentity(history, owner: owner) else { return false }
            if removed, !self.setWatchlisted(bookmark, true) { return false }
            let restored = await self.restoreDone(bookmark.recording, to: prior)
            return restored && self.isCurrentIdentity(history, owner: owner)
        }
    }

    /// Undo waits for the mark's durable save, otherwise setDone rejects a pending row (#347).
    /// Capture the history as well as the owner: a sign-out and sign-in to the same account
    /// while suspended must not apply the old panel's reversal to a new session.
    func undoDoneAfterPendingSave(_ recording: RecmanRecording) -> Task<Bool, Never> {
        let history = seenHistory
        let owner = resumeOwner()
        let previous = progressChain
        // Capture at the click, before a Task can begin under a replacement identity (#347).
        return Task { @MainActor [weak self] in
            await previous?.value
            guard let self, let owner, self.isCurrentIdentity(history, owner: owner) else { return false }
            return self.setDone(recording, false)
        }
    }

    /// The stored entry of `recording` as the model last committed it, nil when it has none:
    /// what Home's «In aula» captures before ticking so «Annulla» can put it back exactly.
    func committedEntry(of recording: RecmanRecording) -> RecordingWatchEntry? {
        watchProgress.entries[RecordingsStudyState.identity(recording)]
    }

    /// Takes back a tick made by `setDone` (Home's «Annulla», issue #338): restores `prior`, the
    /// entry captured before the tick, including `autoCompletionBlocked`, which a plain un-tick
    /// would set. Resolves true only once the restore is committed and the lecture no longer
    /// reads as done.
    ///
    /// It is queued behind every write already in flight (`progressChain`), the tick it undoes
    /// included, so an «Annulla» pressed before the tick finished saving waits for it instead of
    /// being refused as `setDone` refuses a click on a pending box. False when nothing was
    /// restored: the save failed, the identity changed meanwhile, or the lecture is done by
    /// something else now (played to its end), which an undo must not take back.
    func restoreDone(_ recording: RecmanRecording, to prior: RecordingWatchEntry?) async -> Bool {
        guard let owner = resumeOwner(), Self.courseKey(of: recording) != nil || ManualWebexLesson.isManual(recording) else { return false }
        let identity = RecordingsStudyState.identity(recording)
        let event = RecordingProgressEvent.restoreManual(prior: prior)
        guard let key = Self.courseKey(of: recording) else {
            // A lesson added by link has no archive history: the lessons' own store saves it
            // synchronously, so no write can be in flight.
            watchProgress.setPending(true, for: identity)
            let committed = applyManualProgress(event, to: recording, owner: owner)
            return committed && manualLessons.lesson(id: recording.id)?.progress?.isCompleted != true
        }
        watchProgress.setPending(true, for: identity)
        let history = seenHistory
        let reset = historyResetTask
        let previous = progressChain
        let epoch = untickCounts[identity, default: 0]
        let commit = Task { [weak self] () -> Bool in
            await previous?.value
            await reset?.value
            return await self?.commitProgress(event, for: recording, key: key, owner: owner, history: history, serial: nil, untickEpoch: epoch) != nil
        }
        progressChain = Task { _ = await commit.value }
        let committed = await commit.value
        return committed && resumeOwner() == owner && !watchProgress.entry(for: recording).isCompleted
    }

    /// One serial operation for the full course listing: one store transaction for every lecture
    /// (`RecordingsSeenHistory.applyProgress(owner:key:ids:event:)`, issue #208), then one
    /// publication of the committed entries, one summary and one acknowledgement. Before #208 it
    /// was a connection, a durable commit and a publication per lecture, and the whole loop held
    /// the progress chain, so a pause of the lecture playing waited behind N commits.
    /// Capture the history and owner before queueing so a reset cannot redirect these writes.
    ///
    /// All or nothing: a failed save leaves every lecture as it was (the store rolls back) and
    /// shows the history banner; the label still reads what was saved, so clicking again retries
    /// the whole set. Entries publish only after the commit, through `setEntries`, which writes
    /// `entries` and `known` once each (each bumps `stateRevision`, which the toolbar's
    /// `BulkActionCache` relies on, #209).
    ///
    /// It covers every lesson of the course: the archive's (`key`) and the ones added by link and
    /// assigned to `courseID` (#289), whose progress lives in the lessons' own store
    /// (`applyManualProgress`), not the history. The two stores are one all-or-nothing change:
    /// the lessons are saved first, synchronously, and put back as they were if the archive's
    /// transaction then fails, is cancelled or is overtaken by an account change; a lessons save
    /// that fails stops before the archive is touched. Both show the history banner. The linked
    /// lessons' rows are pending with the archive's for the whole operation.
    func toggleAllDone(_ key: RecmanCourseKey, courseID: Int64? = nil) {
        // Not on a cached list: it may be out of date, and a bulk write must cover the real one.
        let archive = listings[key]?.isCached == true ? nil : listings[key]?.recordings
        let linked = courseID.map { manualLessons.recordings(courseID: $0) } ?? []
        let action = RecordingsPresentation.WatchValues(watchProgress, canEdit: canEditProgress)
            .bulkAction(for: key, recordings: archive.map { $0 + linked })
        guard action.enabled, let recordings = archive, let owner = resumeOwner(),
              recordings.allSatisfy({ Self.courseKey(of: $0) == key }),
              linked.isEmpty || manualLessonsWriter == owner else { return }
        let done = !action.allDone
        let identities = Set((recordings + linked).map(RecordingsStudyState.identity))
        if !done {
            for recording in recordings + linked {
                sessions[recording.id]?.progress.resetCrossing()
                let identity = RecordingsStudyState.identity(recording)
                untickCounts[identity, default: 0] += 1
                cancelBookmarkRemoval(identity)
            }
        }
        watchProgress.setPending(true, for: identities, course: key)
        // The linked lessons, before anything else is queued: what each one's mark was, to put
        // back if the archive's part doesn't commit.
        var previousMarks: [String: LinkedMark] = [:]
        if !linked.isEmpty {
            var updated = storedManualLessons
            for row in linked {
                guard var lesson = updated.lesson(id: row.id), let marked = RecordingWatchProgress.setManual(lesson.progress, done: done) else { continue }
                previousMarks[lesson.id] = LinkedMark(before: lesson.progress, marked: marked)
                lesson.progress = marked
                updated.replace(lesson)
            }
            if !previousMarks.isEmpty, !saveManualLessons(updated, owner: owner) {
                watchProgress.setPending(false, for: identities, course: key)
                listings[key]?.problem = .historyUnavailable
                log.error("Couldn't save the linked lessons' done marks")
                return
            }
        }
        let token = UUID()
        bulkTokens[key] = token
        let history = seenHistory
        let reset = historyResetTask
        let previous = progressChain
        progressChain = Task { [weak self] in
            await previous?.value
            await reset?.value
            guard let self else { return }
            var archiveCommitted = false
            defer {
                if !archiveCommitted { self.restoreLinkedMarks(previousMarks, owner: owner, history: history) }
                if self.bulkTokens[key] == token {
                    self.bulkTokens[key] = nil
                    self.watchProgress.setPending(false, for: identities, course: key)
                }
            }
            guard self.isCurrentIdentity(history, owner: owner) else { return }
            let results: [RecordingProgressResult]
            do {
                results = try await history.applyProgress(owner: owner, key: key, ids: recordings.map(\.id), event: .manual(done: done))
            } catch is CancellationError {
                return
            } catch {
                guard self.isCurrentIdentity(history, owner: owner) else { return }
                self.listings[key]?.problem = .historyUnavailable
                self.log.error("Couldn't save the course's done marks")
                return
            }
            // Same second check as `commitProgress`: the WeBeep account can change without a
            // reset, and then only this keeps the old account's entries off the screen.
            // The transaction has committed from here on, whatever the checks below say: the
            // archive's marks are saved, so the linked lessons' must stay too (restoring them
            // would leave the course half marked). The checks only decide what is shown.
            archiveCommitted = true
            guard self.isCurrentIdentity(history, owner: owner), results.count == recordings.count else { return }
            var committed: [String: RecordingWatchEntry] = [:]
            var completed: [String] = []
            for (recording, result) in zip(recordings, results) {
                let identity = RecordingsStudyState.identity(recording)
                if let entry = result.entry { committed[identity] = entry }
                if result.changed, result.entry?.isCompleted == true { completed.append(recording.id) }
            }
            self.watchProgress.setEntries(committed, for: recordings.map(RecordingsStudyState.identity))
            if results.contains(where: \.changed) { self.historyRevision[key, default: 0] += 1 }
            self.refreshWatchSummary(for: key, persist: true)
            // A refresh may have evicted the listing meanwhile, and then the summary above can't
            // be recomputed: drop a saved `next` that was just completed, as the per-row path does.
            let completedIDs = Set(completed)
            for recording in recordings where completedIDs.contains(recording.id) {
                self.clearSavedNextIfCompleted(recording, in: key)
            }
            self.scheduleAcknowledge(completed, for: key)
        }
    }

    /// A linked lesson's progress before a bulk change and what the change set it to.
    private struct LinkedMark { let before: RecordingWatchEntry?; let marked: RecordingWatchEntry }

    /// Puts linked lessons' done marks back after a bulk change whose archive part didn't commit
    /// (`toggleAllDone`). Best effort, logged when it can't be saved.
    /// - Skipped entirely when the history was reset meanwhile (`seenHistory !== history`): a
    ///   reset forgets all progress, including the lessons' (`forgetSeen`), so nothing is left to
    ///   put back.
    /// - Done against the lessons of `owner`, the account that clicked, even when another account
    ///   is current by now: an account change that forgets nothing must not leave that account's
    ///   linked lessons marked while its archive isn't. The current account's lessons are in
    ///   `manualLessons` (saved through `saveManualLessons`); another's are read from and written
    ///   to its own key, and an unreadable list is left alone (never overwritten).
    /// - Per lesson, a mark is put back only while the lesson still holds exactly what the change
    ///   set; a completion that appeared meanwhile (a lecture played past the threshold) is kept.
    ///   The position stays the lesson's current one.
    /// - Nothing is saved when no lesson changed.
    private func restoreLinkedMarks(_ previous: [String: LinkedMark], owner: Int, history: RecordingsSeenHistory) {
        guard !previous.isEmpty, seenHistory === history else { return }
        let isCurrent = manualLessonsWriter == owner
        var lessons: ManualWebexLessons
        if isCurrent {
            lessons = storedManualLessons
        } else {
            guard let data = defaults.data(forKey: Self.manualLessonsKey(owner: owner)),
                  let stored = try? PropertyListDecoder().decode(ManualWebexLessons.self, from: data) else { return }
            lessons = stored
        }
        var changed = false
        for (id, mark) in previous {
            guard var lesson = lessons.lesson(id: id), let current = lesson.progress,
                  current.completed == mark.marked.completed, current.autoCompletionBlocked == mark.marked.autoCompletionBlocked else { continue }
            let furthest = current.furthest
            let restored: RecordingWatchEntry? = if let before = mark.before {
                RecordingWatchEntry(furthest: furthest, completed: before.completed, autoCompletionBlocked: before.autoCompletionBlocked)
            } else {
                furthest > 0 ? RecordingWatchEntry(furthest: furthest, completed: nil, autoCompletionBlocked: false) : nil
            }
            guard restored != lesson.progress else { continue }
            lesson.progress = restored
            lessons.replace(lesson)
            changed = true
        }
        guard changed else { return }
        if isCurrent {
            if !saveManualLessons(lessons, owner: owner) { log.error("Couldn't put the linked lessons' done marks back") }
        } else if let data = try? PropertyListEncoder().encode(lessons) {
            defaults.set(data, forKey: Self.manualLessonsKey(owner: owner))
        } else {
            log.error("Couldn't put the linked lessons' done marks back")
        }
    }

    /// Appends one write to the serial chain. The task is unstructured and kept only as the next
    /// write's predecessor: nothing cancels it, so the store's cancellation check can't drop it.
    /// The history actor is captured now, not when the write runs: a write queued before a reset
    /// must reach the old (invalidated) actor and be refused, never the next namespace. The
    /// owner travels with the event too and is checked again at commit (`isCurrentIdentity`).
    private func enqueueProgress(_ event: RecordingProgressEvent, for recording: RecmanRecording, owner: Int, serial: Int?, untickEpoch: Int, autoRemove: Bool = false, onSave: (@MainActor (Bool) -> Void)? = nil) {
        guard let key = Self.courseKey(of: recording) else {
            let saved = ManualWebexLesson.isManual(recording) && applyManualProgress(event, to: recording, owner: owner, autoRemove: autoRemove)
            onSave?(saved)
            return
        }
        if autoRemove, let serial, study.contains(recording) {
            pendingBookmarkRemoval[RecordingsStudyState.identity(recording)] = serial
        }
        let history = seenHistory
        let reset = historyResetTask
        let previous = progressChain
        progressChain = Task { [weak self] in
            await previous?.value
            await reset?.value
            let committed = await self?.commitProgress(event, for: recording, key: key, owner: owner, history: history, serial: serial, untickEpoch: untickEpoch)
            onSave?(committed != nil && self?.isCurrentIdentity(history, owner: owner) == true)
        }
    }

    /// Runs one write and publishes what it committed, only while the identity it belongs to is
    /// still current (`isCurrentIdentity`, deliberately not the page `generation`: a pause saved
    /// after the window closed is still this account's progress).
    /// - `CancellationError` (before or after the commit): the identity is gone; discard silently.
    /// - Unchanged: the stored entry is still published (it may be the first time the model
    ///   learns it, e.g. a Watchlist row with no listing loaded, or a tick on a lecture already
    ///   done in the store), but nothing was written, so no revision bump and no acknowledgement.
    /// - Changed: the entry, a bumped `historyRevision` (an older listing snapshot then requeries
    ///   instead of overwriting it), the course summary, and the "new" dot when it is done.
    /// - Other errors: a checkpoint is kept for the next one, logged, no banner; a tick shows the
    ///   history banner and the row keeps its saved value.
    @discardableResult
    private func commitProgress(_ event: RecordingProgressEvent, for recording: RecmanRecording, key: RecmanCourseKey, owner: Int, history: RecordingsSeenHistory, serial: Int?, untickEpoch: Int) async -> Bool? {
        let identity = RecordingsStudyState.identity(recording)
        let isManual = event.isTick
        guard isCurrentIdentity(history, owner: owner) else { return nil }
        let result: RecordingProgressResult
        do {
            result = try await history.applyProgress(owner: owner, key: key, id: recording.id, event: event)
        } catch is CancellationError {
            if isManual, isCurrentIdentity(history, owner: owner) { watchProgress.setPending(false, for: identity) }
            return nil
        } catch {
            guard isCurrentIdentity(history, owner: owner) else { return nil }
            if isManual {
                watchProgress.setPending(false, for: identity)
                listings[key]?.problem = .historyUnavailable
                log.error("Couldn't save a lecture's done mark")
            } else if let serial {
                // Failures arrive in chain order, so this replaces an older failure of the same
                // session. Retrying it later, after writes queued since, can't end the session
                // early (a close is always a session's last event); a newer position or an
                // un-tick in between is neutralised at retry time (`retryUnsavedCheckpoints`).
                unsavedCheckpoints[serial] = UnsavedCheckpoint(recording: recording, owner: owner, event: event, untickEpoch: untickEpoch)
                // Keep the most recent sessions only (serials grow with time).
                while unsavedCheckpoints.count > Self.maxUnsavedCheckpoints, let oldest = unsavedCheckpoints.keys.min() {
                    if let evicted = unsavedCheckpoints.removeValue(forKey: oldest) {
                        let identity = RecordingsStudyState.identity(evicted.recording)
                        if pendingBookmarkRemoval[identity] == oldest { pendingBookmarkRemoval[identity] = nil }
                    }
                }
                log.error("Couldn't save watch progress; retried at the next checkpoint")
            }
            return nil
        }
        // Not only a second layer behind the store's own invalidation (which reports a commit
        // racing a reset as a cancellation): the WeBeep account can change without a reset when
        // no Polimi session was saved, and then only this check keeps the old account's entry off
        // the screen.
        guard isCurrentIdentity(history, owner: owner) else { return nil }
        if isManual { watchProgress.setPending(false, for: identity) }
        if let serial, pendingBookmarkRemoval[identity] == serial, let progress = result.entry, progress.furthest >= RecordingWatchProgress.watchlistRemovalThreshold {
            pendingBookmarkRemoval[identity] = nil
            if untickCounts[identity, default: 0] == untickEpoch, let bookmark = study.bookmarks.first(where: { $0.id == identity }) {
                _ = setWatchlisted(bookmark, false)
            }
        }
        // An ended session's position now lives in the entry (or never will, if the save failed
        // and is waiting for a retry): the live value goes unless the lecture is playing again.
        if case .checkpoint(_, true) = event, sessions[recording.id] == nil { watchProgress.setLive(nil, for: identity) }
        let published = watchProgress.setEntry(result.entry, for: identity)
        if result.changed { historyRevision[key, default: 0] += 1 }
        if result.changed || published { refreshWatchSummary(for: key, persist: true) }
        if result.changed, result.entry?.isCompleted == true {
            clearSavedNextIfCompleted(recording, in: key)
            scheduleAcknowledge([recording.id], for: key)
        }
        return result.changed && result.entry?.isCompleted == true
    }

    private static func courseKey(of recording: RecmanRecording) -> RecmanCourseKey? {
        RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear)
    }

    /// Recomputes a loaded course's summary, with its next lecture (`CourseWatchSummary.next`,
    /// what a click on the course's menu line plays). The window's (`watchProgress.summaries`)
    /// includes the playing lecture's live position; the saved one (`watchSummaries`, `persist`)
    /// uses saved entries only, so a tick never changes the menu or writes the settings. `next`
    /// is the same in both: `nextToWatch` reads committed entries only, never `live`, so it moves
    /// at a checkpoint (an untouched lecture first saved past 0 %, a completion), never on a tick.
    /// A course whose listing isn't loaded keeps its last saved summary (but see
    /// `clearSavedNextIfCompleted`).
    ///
    /// `newCount` (the menu line's " · N nuove") is computed here from the listing in memory:
    /// the lectures of the listing that are unseen (no "new" dot cleared yet: `seenIDs`) AND not
    /// completed. A lecture ticked as attended in person without being opened is therefore not
    /// "new", and `menuLine`'s "all done" guard never has to hide a contradiction. Nil (nothing
    /// claimed) while the listing's seen state is unknown (its history read failed, or it was
    /// forgotten with the account). Callers recompute it whenever one of its inputs changes: a
    /// listing (`record`), a committed acknowledgement (`scheduleAcknowledge`) and a committed
    /// progress write (`commitProgress`); the saved summary is rewritten only when the value
    /// differs (`storeWatchSummary`), so a refresh that finds nothing new writes nothing.
    private func refreshWatchSummary(for key: RecmanCourseKey, persist: Bool) {
        // A cached list has no seen IDs and no progress: a summary computed from it would save
        // wrong counts and drop "N nuove". The refresh that follows records the real one.
        guard let listing = listings[key], !listing.isCached, let recordings = listing.recordings else { return }
        let owner = resumeOwner()
        if let owner { loadWatchSummaries(owner: owner) }
        var entries: [String: RecordingWatchEntry] = [:]
        var live: [String: Double] = [:]
        for recording in recordings {
            let identity = RecordingsStudyState.identity(recording)
            entries[recording.id] = watchProgress.entries[identity]
            live[recording.id] = watchProgress.live[identity]
        }
        let newCount = listing.seenIDs.map { seen in
            recordings.reduce(0) { count, recording in
                count + (!seen.contains(recording.id) && entries[recording.id]?.isCompleted != true ? 1 : 0)
            }
        }
        watchProgress.setSummary(RecordingWatchProgress.courseSummary(recordings: recordings, entries: entries, live: live, newCount: newCount), for: key)
        guard persist, let owner else { return }
        storeWatchSummary(RecordingWatchProgress.courseSummary(recordings: recordings, entries: entries, live: [:], newCount: newCount), for: key, owner: owner)
    }

    /// A lecture just completed in a course whose listing isn't in memory (a menu Play whose
    /// listing failed, a Watchlist row's tick): `refreshWatchSummary` can't recompute the
    /// course, so the saved summary would keep offering, on the menu line, the lecture that was
    /// just finished. When that lecture is the saved `next`, it is dropped (the line goes grey
    /// until the next listing works out the new one); the counts stay as they were, since they
    /// can't be recomputed without the listing either.
    private func clearSavedNextIfCompleted(_ recording: RecmanRecording, in key: RecmanCourseKey) {
        // A cached list counts as no listing: `refreshWatchSummary` skips it too.
        guard listings[key]?.recordings == nil || listings[key]?.isCached == true, let owner = resumeOwner() else { return }
        loadWatchSummaries(owner: owner)
        guard let saved = watchSummaries[key], saved.next?.id == recording.id else { return }
        storeWatchSummary(CourseWatchSummary(done: saved.done, total: saved.total, remainingMinutes: saved.remainingMinutes,
                                             unknownDurationCount: saved.unknownDurationCount, next: nil, newCount: saved.newCount), for: key, owner: owner)
    }

    /// Reads the saved summaries of `owner` once per account, before the first change of a
    /// launch, so a change to one course keeps the others.
    private func loadWatchSummaries(owner: Int) {
        guard watchSummaryOwner != owner else { return }
        watchSummaryOwner = owner
        watchSummaries = Self.storedWatchSummaries(in: defaults, owner: owner) ?? [:]
    }

    /// Saves a course's summary under `owner`, only when it differs from the saved one: a listing
    /// or a write that changes nothing in it writes nothing. The comparison is of the whole value,
    /// `next` included, so only a change of the counts or of the next lecture writes. Both sides
    /// go through the saved projection (`StoredCourseWatchSummary.persisted`): after a relaunch
    /// the in-memory copy is the decoded one, whose `next` lacks the date, kind and size, and a
    /// raw comparison rewrote and republished every course after each launch (#189).
    private func storeWatchSummary(_ summary: CourseWatchSummary, for key: RecmanCourseKey, owner: Int) {
        loadWatchSummaries(owner: owner)
        guard watchSummaries[key].map({ StoredCourseWatchSummary($0).persisted }) != StoredCourseWatchSummary(summary).persisted else { return }
        var updated = watchSummaries
        updated[key] = summary
        let stored = StoredWatchSummaries(owner: owner, courses: Dictionary(uniqueKeysWithValues: updated.map { (Self.baselineID(courseCode: $0.key.courseCode, academicYear: $0.key.academicYear), $0.value) }))
        guard let data = try? PropertyListEncoder().encode(stored) else {
            // Only the menu's copy is lost; the progress itself is in the database.
            log.error("Couldn't save the recordings summary")
            return
        }
        defaults.set(data, forKey: Self.watchSummaryKey)
        watchSummaries = updated
    }

    /// What `watchSummaryKey` holds: one account's counts and minimal next-lecture targets,
    /// by "code-year". The menu rebuilds its text in the current language.
    struct StoredWatchSummaries: Codable, Equatable {
        let owner: Int
        let courses: [String: CourseWatchSummary]

        private enum CodingKeys: String, CodingKey { case owner, courses }

        init(owner: Int, courses: [String: CourseWatchSummary]) {
            self.owner = owner
            self.courses = courses
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            owner = try values.decode(Int.self, forKey: .owner)
            courses = try values.decode([String: StoredCourseWatchSummary].self, forKey: .courses).mapValues(\.summary)
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(owner, forKey: .owner)
            try values.encode(courses.mapValues { StoredCourseWatchSummary($0) }, forKey: .courses)
        }
    }

    /// The saved summaries of `owner`, or nil when there are none, they are unreadable, or they
    /// belong to another account. For the menu bar at launch, without a controller.
    nonisolated static func storedWatchSummaries(in defaults: UserDefaults, owner: Int) -> [RecmanCourseKey: CourseWatchSummary]? {
        guard let data = defaults.data(forKey: watchSummaryKey),
              let stored = try? PropertyListDecoder().decode(StoredWatchSummaries.self, from: data),
              stored.owner == owner else { return nil }
        var result: [RecmanCourseKey: CourseWatchSummary] = [:]
        for (id, summary) in stored.courses {
            // "code-year": the year is after the last dash, whatever the code contains.
            guard let dash = id.lastIndex(of: "-"), let year = Int(id[id.index(after: dash)...]),
                  let key = RecmanCourseKey(courseCode: String(id[..<dash]), academicYear: year) else { continue }
            result[key] = summary
        }
        return result
    }

    /// Removes saved summaries that don't belong to `owner`, without a controller (the pattern of
    /// `forgetResumePoints(in:notOwnedBy:)`): an account change in a launch that never created
    /// Recordings must not show the previous account's numbers. Unreadable data goes too.
    nonisolated static func forgetWatchSummary(in defaults: UserDefaults, notOwnedBy owner: Int) {
        guard let data = defaults.data(forKey: watchSummaryKey) else { return }
        if let stored = try? PropertyListDecoder().decode(StoredWatchSummaries.self, from: data), stored.owner == owner { return }
        defaults.removeObject(forKey: watchSummaryKey)
    }

    // MARK: Recovery

    private func playerFailed(id: String, failure: RecordingPlaybackFailure) {
        guard isEnabled, let recording = nowPlaying[id] else { return }
        // The lecture was playing through the filter; what its session reports decides
        // (`AudioEnhancer.reportedFailure`, cleared when a request succeeded since):
        // - an expired address (refused): the usual path, as without the filter (a fresh
        //   stream mid-lecture, filtered anew; before ready, replaying the dead address would
        //   only fail again, found in review);
        // - Webex or the connection failing for now: mid-lecture, the usual recovery; before
        //   the lecture was ever ready, Webex's own stream from where it was going to start,
        //   since the usual path there is the browser, which a passing error doesn't deserve;
        // - the filter's own failure: Webex's stream at the same place (from the start before
        //   ready), and enhanced audio is marked as not working for the lecture. No recovery,
        //   which would rebuild the same failing filter and use up the lecture's fresh stream;
        // - nothing reported (AVPlayer gave up while the pipeline still waited, say on a slow
        //   fetch): Webex's stream the same way, without the mark, since the filter may not be
        //   at fault (found in review), nor a recovery, since the stream may be.
        // A stream started here is no longer filtered: if it fails too, it takes the usual
        // path, so this never loops.
        var viaFilter = false
        if enhancedAudioInUse != nil, let lecture = audioLecture, lecture.recordingID == id, let enhancer = audioEnhancer {
            let reported = enhancer.reportedFailure
            enhancer.stop()
            enhancedAudioInUse = nil
            let position: Double?
            switch failure {
            case .duringPlayback(_, let at): position = at
            case .beforeReady: position = nil
            }
            // A stale address (a long pause or a sleep, `RecordingStreamError.stale`) is the
            // refused address in advance: the usual path, so the filter is rebuilt from the
            // fresh stream and enhanced audio stays on (#241).
            var isStale = false
            if case .duringPlayback(let error, _) = failure, (error as? RecordingStreamError) == .stale { isStale = true }
            let usualPath = reported == .streamRefused || (reported == .network && position != nil) || (reported == nil && isStale)
            viaFilter = usualPath
            if !usualPath {
                if reported == .unavailable { enhancer.markFailed(lecture.key) }
                startPlayer(lecture.stream, for: recording, startAt: position ?? enhancedStartAt, enhanced: AudioSwitch(kind: nil))
                return
            }
        }
        if case .beforeReady = failure { endWatchSessionBeforeReady(id) }
        // A recovery of this item is already queued or running: it resolves this failure too.
        // Resuming the paused window re-arms the player's report (#197), so the dead item can
        // fail again meanwhile; a second recovery (browser-only by then, the retry being spent)
        // would close the natively recovered player or open the browser twice (RB-002).
        // Only a recovery of the item on screen counts (`start == lectureStarts`): one of an
        // item a Play again already replaced gives up in `recoverPlayback`, so treating it as
        // pending would leave the newer item's failure with no browser and no message (RB-101).
        let pending = runningRecoveryGeneration == generation
            && runningRecovery?.lectureID == id && runningRecovery?.start == lectureStarts
            || queue.contains { if case .recover(let queued, _, let start) = $0 { queued.id == id && start == lectureStarts } else { false } }
            // Waiting out a backoff: the next attempt is already scheduled (#241).
            || scheduledRecovery?.lectureID == id
        if pending {
            PlaybackDiagnostics.log.notice("play: failure while its recovery is pending, ignored")
            return
        }
        // An attempt is spent when the recovery runs (`recoverPlayback`), not here: a failure
        // that can't be recovered now (no Polimi session) or a recovery that never starts must
        // not use it up.
        // Two failures that follow a student action are a new interruption, not one more attempt
        // of the old burst, at any age of the episode: a stale start (the student pressing Play
        // after a long pause or a sleep) and any failure after the student paused the recovered
        // stream (`studentPaused`). The old episode is closed and this one starts with a full
        // budget. Only these: each takes a person, so neither can loop, whereas any other failure
        // reopened here, such as a stream that starts and stalls over and over, would never
        // reach the browser.
        if let old = recoveryEpisode, old.lectureID == id {
            var isStaleStart = false
            if case .duringPlayback(let cause, _) = failure, (cause as? RecordingStreamError) == .stale { isStaleStart = true }
            if isStaleStart || old.studentPaused { recoveryEpisode = nil }
        }
        let episode = recoveryEpisode?.lectureID == id ? recoveryEpisode : nil
        let age = episode.map { now().timeIntervalSince($0.startedAt) } ?? 0
        let attemptsUsed = RecordingStreamPolicy.mayRetry(attemptsUsed: episode?.attempts ?? 0, episodeAge: age)
            ? (episode?.attempts ?? 0) : RecordingStreamPolicy.maximumAttempts
        let recovery = Self.recovery(for: failure, attemptsUsed: attemptsUsed, viaFilter: viaFilter)
        // A stream that was found but never played ends in the browser from here: without this
        // line it looked exactly like a stream that was never found (#148, package F diagnostics).
        let diagnosis = Self.playerFailureDiagnosis(failure, recovery: recovery)
        PlaybackDiagnostics.log.notice("\(diagnosis, privacy: .public)")
        guard access == .ready else {
            // No Polimi session to look anything up with: the student has to sign in again.
            switch failure {
            case .beforeReady: openingFailure = (RecordingsStudyState.identity(recording), .play, .playbackUnavailable)
            // The window stays open, paused where the stream stopped: it says why (#197).
            case .duringPlayback: reportStoppedLecture(recording, message: Self.signInToContinueMessage)
            }
            return
        }
        if visiblePages == 0 { closesBrowserWhenIdle = true }
        if case .freshStream = recovery {
            scheduleRecovery(recording, recovery, attemptsUsed: attemptsUsed)
            return
        }
        queue.insert(.recover(recording, recovery, start: lectureStarts), at: 0)
        startWorker()
    }

    /// Queues a fresh-stream recovery after its backoff (`RecordingStreamPolicy.delays`; the
    /// first attempt has none): the waits cover a network still coming back after a wake. The wait is a task of its own, not
    /// a sleep in the worker, so another lecture's Play never waits behind it, and it is
    /// cancelled by everything that ends the lecture (`cancelScheduledRecovery`). Until it fires
    /// the window says the lecture is being reopened. When the budget is spent the browser
    /// fallback is queued instead, as before (#241).
    private func scheduleRecovery(_ recording: RecmanRecording, _ recovery: Recovery, attemptsUsed: Int) {
        guard let delay = RecordingStreamPolicy.delay(beforeAttempt: attemptsUsed + 1) else {
            queue.insert(.recover(recording, .browser, start: lectureStarts), at: 0)
            startWorker()
            return
        }
        // The first attempt is immediate, as before #241: no task, no wait. Its fetch still says
        // "reopening" (`recoverPlayback`); only a wait announces itself here.
        if delay == 0 {
            queue.insert(.recover(recording, recovery, start: lectureStarts), at: 0)
            startWorker()
            return
        }
        cancelScheduledRecovery()
        scheduledRecoverySerial += 1
        let serial = scheduledRecoverySerial
        let generation = self.generation
        let intent = playbackIntent
        let start = lectureStarts
        let sleep = recoverySleep
        player?.showProblem(Self.reopeningMessage)
        let task = Task { @MainActor [weak self] in
            do { try await sleep(delay) } catch { return }
            // Everything that can end the lecture during the wait fails one of these checks; the
            // task is cancelled too, this is the belt for a wait that finished in the same turn.
            guard let self, !Task.isCancelled, self.scheduledRecovery?.serial == serial, generation == self.generation,
                  intent == self.playbackIntent, start == self.lectureStarts, self.stillShowing(recording) else {
                // The wait is over and nothing will follow: forget it, or `pending` stays true and
                // the notice stays on (a cancelled wait was cleared by its canceller).
                if let self, self.scheduledRecovery?.serial == serial {
                    self.scheduledRecovery = nil
                    self.endReopeningNotice(for: recording)
                }
                return
            }
            self.scheduledRecovery = nil
            self.queue.insert(.recover(recording, recovery, start: start), at: 0)
            self.startWorker()
        }
        scheduledRecovery = (serial, recording.id, task)
    }

    private func cancelScheduledRecovery() {
        guard let scheduled = scheduledRecovery else { return }
        scheduled.task.cancel()
        scheduledRecovery = nil
        releaseMinimizedBrowserIfIdle()
        // The "reopening" notice was for this wait.
        player?.clearProblem(Self.reopeningMessage)
    }

    /// Takes the "reopening" notice off the window when a recovery ends without anything else to
    /// say while the window is still this lecture's (another Play took over, the attempt was
    /// superseded): the subtitle must not keep announcing a recovery that is no longer running.
    /// A message set meanwhile by `reportStoppedLecture` is not touched.
    private func endReopeningNotice(for recording: RecmanRecording) {
        guard stillShowing(recording) else { return }
        player?.clearProblem(Self.reopeningMessage)
    }

    /// What the player's window says while a recovery waits for its turn or fetches. Resolved
    /// when shown (`tr`), never cached.
    static var reopeningMessage: String {
        tr("Riapro la lezione…", "Reopening the lecture…")
    }

    private func recoverPlayback(_ recording: RecmanRecording, _ recovery: Recovery, start: Int, browser: RecmanBrowsing, generation: Int) async throws {
        // A recovery is not a Play from the click: its stream and first frame would otherwise
        // be counted into a Play's total.
        PlaybackTimeline.shared.cancel()
        // A direct browser fallback can use the active lecture's link without Recman.
        var found: URL?
        if case .browser = recovery { found = activePlayerLink }
        let intent = playbackIntent
        let needsOpenPlayer: Bool
        if case .freshStream = recovery { needsOpenPlayer = true } else { needsOpenPlayer = false }
        let isCurrent = {
            generation == self.generation && intent == self.playbackIntent && start == self.lectureStarts
                && self.currentLectureID == recording.id && (!needsOpenPlayer || self.stillShowing(recording))
        }
        if case .freshStream(let position) = recovery {
            guard stillShowing(recording) else { return }
            recoveredLectures.insert(recording.id)
            var episode = recoveryEpisode?.lectureID == recording.id ? recoveryEpisode! : (recording.id, 0, now(), nil, false)
            episode.attempts += 1
            recoveryEpisode = episode
            let attemptsUsed = episode.attempts
            player?.showProblem(Self.reopeningMessage)
            if confirmedEmail == nil {
                await learnEmail()
                guard isCurrent() else { endReopeningNotice(for: recording); return }
            }
            do {
                let stream: RecordingStream
                if let player = activePlayerLink {
                    stream = try await browser.recoverStream(for: recording, player: player, email: confirmedEmail)
                } else {
                    stream = try await browser.stream(for: recording, email: confirmedEmail)
                }
                guard isCurrent() else { endReopeningNotice(for: recording); return }
                startPlayer(stream, for: recording, startAt: position)
                // Counted again from the first tick of this stream (`playerProgress`).
                recoveryEpisode?.resumedFrom = nil
                return
            } catch {
                guard isCurrent() else { endReopeningNotice(for: recording); return }
                let (cause, player) = Self.streamFailureCause(error)
                found = player
                // Polimi or Webex not answering (offline just after a wake, a timeout) is the
                // transient case the retries exist for: try again after the next backoff while
                // the budget lasts, and only then fall back to the browser (#241).
                let willRetry = (cause as? RecmanBrowserError) == .unavailable
                    && RecordingStreamPolicy.mayRetry(attemptsUsed: attemptsUsed, episodeAge: now().timeIntervalSince(episode.startedAt))
                let diagnosis = "play: recovery stream failed reason=\(Self.playFailureReason(cause).rawValue) error=\(PlaybackDiagnostics.errorName(cause)) attempt=\(attemptsUsed) retry=\(willRetry)"
                PlaybackDiagnostics.log.notice("\(diagnosis, privacy: .public)")
                if willRetry {
                    scheduleRecovery(recording, recovery, attemptsUsed: attemptsUsed)
                    return
                }
                if (cause as? RecmanBrowserError) == .needsSignIn {
                    reportStoppedLecture(recording, message: Self.signInToContinueMessage)
                    throw cause
                }
                if cause is CancellationError { throw cause }
                if (cause as? RecmanBrowserError) == .needsEmail {
                    // Same decision as for Play: no Webex page for the student, only the sentence.
                    // The window stays, paused at the place it stopped, and says it too (#197).
                    openingFailure = (RecordingsStudyState.identity(recording), .play, RecordingsProblem(cause))
                    reportStoppedLecture(recording, message: RecordingsProblem(cause).message)
                    log.notice("Fresh stream needs a confirmed email")
                    return
                }
                log.notice("Fresh stream not available: opening the browser")
            }
        }
        do {
            let url = try await playerLink(for: recording, browser: browser, found: found)
            guard isCurrent() else { endReopeningNotice(for: recording); return }
            playbackURLs[RecordingsStudyState.identity(recording)] = url
            // The window of a lecture that can't continue is no use next to the browser. Closing
            // it reports the position, so the student's place is kept.
            if currentLectureID == recording.id { player?.close() }
            openURL(url)
        } catch {
            guard isCurrent() else { endReopeningNotice(for: recording); return }
            if (error as? RecmanBrowserError) == .needsSignIn {
                reportStoppedLecture(recording, message: Self.signInToContinueMessage)
                throw error
            }
            if error is CancellationError { throw error }
            openingFailure = (RecordingsStudyState.identity(recording), .play, RecordingsProblem(error))
            // A second mid-lecture failure leaves its window open: it says why too (#197).
            reportStoppedLecture(recording, message: RecordingsProblem(error).message)
            log.error("Couldn't open a failed lecture in the browser")
        }
    }

    /// A mid-lecture failure whose recovery ended with neither a new stream nor the browser
    /// (issue #197): `openingProblem` reaches only a Recordings page, and a lecture started from
    /// the menu bar may have none, so the player window, still paused where the stream stopped,
    /// shows the reason too. Only while that lecture is still the one on screen.
    private func reportStoppedLecture(_ recording: RecmanRecording, message: String) {
        guard stillShowing(recording) else { return }
        player?.showProblem(message)
    }

    /// What the paused player window says when the lecture can't continue because the Polimi
    /// session lapsed: the page shows "Accedi con Polimi", the window points there. Resolved when
    /// shown (`tr`), never cached.
    static var signInToContinueMessage: String {
        tr("Accedi di nuovo con Polimi nella pagina Registrazioni per continuare.", "Sign in with Polimi again on the Recordings page to continue.")
    }

    /// Whether `recording` is still the lecture in the player's window: the student may have
    /// closed it or started another while a stream was being found.
    private func stillShowing(_ recording: RecmanRecording) -> Bool {
        currentLectureID == recording.id && (player?.isOpen ?? false)
    }

    /// What `record` did with a complete listing, for a sync refresh waiting on its course.
    private enum RecordResult: Equatable {
        /// Published with its seen state; `newlyPublished` lectures were first observed now.
        case published(newlyPublished: Int)
        /// The history couldn't be read (or no account is known): the previous list stays.
        case failed
        /// The identity changed while the history was read: nothing was published.
        case stale
    }

    /// The only publisher of a listing: the list, its seen IDs and its watch progress together.
    /// Called only with a complete listing (a partial one throws `incomplete` before), so the
    /// #106 baseline is created only here; every failure keeps the previous list and seen state.
    @discardableResult
    private func record(_ recordings: [RecmanRecording], for key: RecmanCourseKey, generation: Int) async -> RecordResult {
        // Read before the awaits below: a cache discard (turn-off, sign-out, account change) that
        // lands while the history is read makes this cycle's cache write refuse itself.
        let cacheEpoch = listingCache.epoch
        guard let owner = sessionOwner ?? ownerUserID() else {
            updateListing(key) { $0.isLoading = false; $0.problem = .historyUnavailable }
            return .failed
        }
        let history = seenHistory
        let legacy = legacy(for: owner)
        await historyResetTask?.value
        guard isCurrentHistory(history, owner: owner, generation: generation) else { return .stale }
        do {
            let ids = recordings.map(\.id)
            var snapshot: RecordingsHistorySnapshot
            while true {
                let revision = historyRevision[key, default: 0]
                snapshot = try await history.seenAndProgress(owner: owner, key: key, ids: ids, legacy: legacy)
                guard isCurrentHistory(history, owner: owner, generation: generation) else { return .stale }
                // An acknowledgement or a progress write can commit/publish while this snapshot
                // returns. Requery rather than overwrite that newer state with an older snapshot.
                if historyRevision[key, default: 0] == revision { break }
            }
            #if DEBUG
            // The `--watchlist-preview` demo marks some lessons new and some started (the
            // history of a first listing is a baseline with nothing new or watched).
            let seen = snapshot.seen.subtracting(Self.previewUnseenIDs)
            #else
            let seen = snapshot.seen
            #endif
            discardLegacyDefaults()
            // Read before anything below replaces them: the listing held in memory and the
            // saved summary's total are what "first observed in this refresh" compares with.
            // `isBaseline` is false on purpose: the store creates a baseline by marking every
            // listed ID seen in the same transaction (#106), so a baseline listing has no unseen
            // lecture and counts 0 whatever the flag says; the snapshot doesn't report whether
            // this read created it, and the controller must not guess from its own memory.
            loadWatchSummaries(owner: owner)
            let newlyPublished = RecordingsSyncPolicy.newlyPublishedCount(
                previousIDs: listings[key]?.recordings.map { Set($0.map(\.id)) },
                currentIDs: Set(ids), seenIDs: seen, isBaseline: false,
                storedTotal: watchSummaries[key]?.total)
            var listing = listings[key] ?? RecordingsListing()
            listing.recordings = recordings
            listing.seenIDs = seen
            listing.historyReadFailed = false
            listing.isLoading = queue.contains(.list(key))
            listing.problem = nil
            listing.isCached = false
            automaticUnavailableStreak = 0
            listing.updatedAt = now()
            // Publish the list and its history (seen IDs and watch progress) together, in one
            // main-actor turn. A failed refresh retains the previous triple, so a newly returned
            // list cannot use an incomplete/stale membership cache or show 0 % for a lecture
            // whose progress wasn't read. `updatedAt` is renewed every time (it is the
            // list's freshness), so this comparison suppresses only a repeated identical value, such
            // as the same listing recorded twice at one instant; a real refresh does publish.
            if listings[key] != listing { listings[key] = listing }
            // The cache keeps the list for the next launch; it writes nothing when it already
            // holds exactly these recordings. Only for the identity this list was read for.
            if let identity = cacheIdentity(), identity.owner == owner {
                listingCache.store(recordings, for: key, updatedAt: listing.updatedAt ?? now(), owner: owner, site: identity.site, epoch: cacheEpoch)
            }
            var identities: [String] = []
            var entries: [String: RecordingWatchEntry] = [:]
            identities.reserveCapacity(recordings.count)
            for recording in recordings {
                let identity = RecordingsStudyState.identity(recording)
                identities.append(identity)
                entries[identity] = snapshot.progress[recording.id]
                #if DEBUG
                if let demo = Self.previewProgress[identity] { entries[identity] = demo }
                #endif
            }
            watchProgress.setEntries(entries, for: identities)
            refreshWatchSummary(for: key, persist: true)
            updateStudy { $0.reconcile(recordings, for: key) }
            return .published(newlyPublished: newlyPublished)
        } catch {
            guard isCurrentHistory(history, owner: owner, generation: generation) else { return .stale }
            let queued = queue.contains(.list(key))
            updateListing(key, creating: true) { $0.isLoading = queued; $0.problem = .historyUnavailable; $0.historyReadFailed = true }
            log.error("Couldn't load recording history")
            return .failed
        }
    }

    private func handle(_ error: Error, of job: Job) -> Outcome {
        // A menu Play this failure ends, told last, once access and the queue say what happened.
        var needsPage: RecmanCourseKey?
        defer { if let needsPage { onMenuPlayNeedsPage?(needsPage) } }
        if case RecmanBrowserError.needsSignIn = error {
            log.notice("Polimi session lapsed")
            // Before the queue is cleared: a menu Play failing, or waiting behind a listing that
            // found the session gone, needs the page's "Accedi con Polimi".
            needsPage = takeMenuPlayNeedingPage(failing: job, queued: true)
            access = .needsSignIn(nil)
            // A sync refresh ends here too: no sign-in window, no activation (the sync's follow-up
            // sends the one "sign-in expired" notification, #295); every later sync skips
            // Recordings until the student signs in again.
            clearQueue(background: .needsSignIn)
            closeBrowser()
            return .stopWithoutSaving
        }
        // Only another operation on the browser interrupts one, and only a sign-in starts one
        // while the worker runs, after bumping the generation. Nothing to tell the user.
        if error is CancellationError {
            // The menu Play's job goes with the queue and nobody is told (a cancellation is
            // never the student's problem): forgotten, so `menuPlay` names only a live job.
            menuPlay = nil
            clearQueue(background: .cancelled)
            return .stopWithoutSaving
        }
        let problem = RecordingsProblem(error)
        log.error("Recordings request failed problem=\(String(describing: problem), privacy: .public)")
        switch job {
        case .list(let key):
            // A sync refresh's course that finds Polimi silent says nothing on the page until it
            // keeps happening; the listing's earlier list stays as it was.
            if problem == .unavailable, backgroundKeys.contains(key) {
                automaticUnavailableStreak += 1
                if automaticUnavailableStreak >= Self.automaticFailuresBeforeBanner {
                    listings[key, default: RecordingsListing()].problem = problem
                }
            } else {
                listings[key, default: RecordingsListing()].problem = problem
            }
            listings[key]?.isLoading = queue.contains(.list(key))
            // One course that couldn't be read is counted and the batch goes on; Polimi not
            // answering ends every waiter as `.unavailable` below instead.
            if problem != .unavailable { finishBackgroundKey(key, .failed) }
        case .open(let recording, let action, _):
            if openingRecordingID == recording.id { opening = nil }
            openingFailure = (RecordingsStudyState.identity(recording), action, problem)
            // `openingProblem` is shown by the page; with none on screen a menu Play asks for it.
            needsPage = takeMenuPlayNeedingPage(failing: job, queued: false)
        case .recover, .learn, .warm, .prepare:
            // Not a click: `recoverPlayback` already told the lecture's window (#197) and only
            // rethrows a cancellation or a lapsed session. `.learn` never throws out of `drain`.
            break
        }
        // Offline or Polimi down: every other request would wait for the same timeout.
        guard problem == .unavailable else { return .next }
        // A listing timeout says nothing about a lecture the user queued while it was loading.
        var pendingLecture: RecmanRecording?
        if case .list = job, let pending = opening, pending.action == .play,
           let index = queue.firstIndex(of: .open(pending.recording, .play, openingRequest)),
           LectureOverlayPolicy.installs(route: lecturePlaybackRoute, recording: pending.recording, owner: manualLessonOwner) {
            pendingLecture = pending.recording
            queue.remove(at: index)
        }
        // A menu Play dropped with the rest says why on its course's page.
        needsPage = needsPage ?? takeMenuPlayNeedingPage(failing: nil, queued: true)
        for job in queue {
            switch job {
            case .list(let key):
                // Quiet for a course only a sync refresh waits for, below the streak.
                if backgroundKeys.contains(key), automaticUnavailableStreak < Self.automaticFailuresBeforeBanner { break }
                listings[key]?.problem = problem
            // A Play or Copy still waiting is dropped with the rest: it says why instead of the
            // click doing nothing.
            case .open(let recording, let action, _): openingFailure = (RecordingsStudyState.identity(recording), action, problem)
            case .recover, .learn, .warm, .prepare: break
            }
        }
        clearQueue(background: .unavailable)
        if let pendingLecture {
            opening = (pendingLecture, .play)
            queue.append(.open(pendingLecture, .play, openingRequest))
            return .next
        }
        return .stop
    }

    /// Empties the queue, and with it every sync refresh still waiting, answered `background`
    /// (what emptied it: the session lapsed, Polimi not answering, a cancellation). Required, so
    /// no new way of clearing the queue can leave a caller of `refreshForSync` waiting forever.
    private func clearQueue(background end: BackgroundEnd) {
        queue.removeAll()
        runningKey = nil
        opening = nil
        for key in listings.keys where listings[key]?.isLoading == true {
            listings[key]?.isLoading = false
        }
        for id in Array(backgroundWaiters.keys) {
            // Each waiter keeps the lectures its finished courses already published (#190).
            let newlyPublished = backgroundWaiters[id]?.newlyPublished ?? 0
            switch end {
            case .needsSignIn: resolveBackground(id, .needsSignIn(newlyPublished: newlyPublished))
            case .unavailable: resolveBackground(id, .unavailable(newlyPublished: newlyPublished))
            case .cancelled: resolveBackground(id, .cancelled)
            }
        }
    }

    /// What emptied the queue (`clearQueue`), turned into each waiting sync refresh's outcome with
    /// its own count: the early endings carry the lectures its finished courses already published
    /// (issue #190), a cancellation carries nothing (`RecordingsSyncOutcome.cancelled`).
    private enum BackgroundEnd {
        case needsSignIn, unavailable, cancelled
    }

    /// Sign-in, turn-off and an account change decide access themselves: the first visit's check
    /// must not overrule them when its read finishes.
    private func supersedeInitialSessionCheck() {
        initialSessionCheck = nil
    }

    /// Stops the worker and any sign-in for good: they belong to an older generation from now on.
    private func invalidate() {
        copiedRecordingIdentity = nil
        // A pending explicit acknowledgement may commit after the page closes. Its old
        // generation cannot publish, so force a history reload when this list returns.
        for key in pendingAcknowledgements.values { listings[key]?.updatedAt = nil }
        generation += 1
        cancelScheduledRecovery()
        recoveryEpisode = nil
        // Its job goes with the queue below; nothing of it is left to report.
        menuPlay = nil
        worker?.cancel()
        runningLink = nil
        worker = nil
        signInTask?.cancel()
        signInTask = nil
        // Turn-off, sign-out, an account or university change, a sign-in: a sync refresh's
        // results would belong to a generation that no longer exists.
        clearQueue(background: .cancelled)
    }

    // MARK: Polimi email for the Webex sign-in (#148)

    /// What the Settings field offers for the text in it. Pure, so the rules are tested without a
    /// view.
    enum EmailFieldState: Equatable {
        /// Nothing typed and nothing confirmed.
        case empty
        /// The text is the confirmed address.
        case confirmed
        /// Nothing typed but an address is confirmed: confirming removes it.
        case removable
        /// A valid Polimi address that isn't confirmed yet.
        case ready(PolimiEmail)
        /// Not a Polimi address (`PolimiEmail` is the single gate).
        case invalid
    }

    nonisolated static func emailFieldState(draft: String, confirmed: PolimiEmail?) -> EmailFieldState {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return confirmed == nil ? .empty : .removable }
        guard let email = PolimiEmail(trimmed) else { return .invalid }
        return email == confirmed ? .confirmed : .ready(email)
    }

    enum EmailEntry: Equatable {
        case saved
        case cleared
        case unchanged
        case invalid
    }

    /// Whether the Settings field can take an address now: the feature is on and a WeBeep account
    /// is known to own it (see `confirmEmail`). The field is disabled and says why otherwise.
    var canConfirmEmail: Bool { isEnabled && (sessionOwner ?? ownerUserID()) != nil }

    /// Called when the Settings field appears: the same lookup as a Play's (`learnEmail`).
    func prepareEmailField() async {
        await learnEmail()
    }

    /// Learns the address to sign in to Webex with, when none is known: first the saved
    /// session's, then (product decision 2026-10-11) the WeBeep profile's, taken as confirmed
    /// with no confirmation step, so the first Play works without opening Settings.
    ///
    /// - Lazy and bounded: called by the Settings field and by Play when no address is known,
    ///   never at rest; WeBeep is asked at most once per epoch (`suggestionAttempted`), and
    ///   concurrent callers share one lookup (`emailLookup`).
    /// - The student wins: nothing is taken after they edited or removed the address in this
    ///   launch (`emailEditedByUser`), or removed it for this account in any launch
    ///   (`emailDeclinedKey`).
    /// - Identity: an answer that arrives after a turn-off, logout or account change (a new
    ///   `emailEpoch`) is dropped; `fetchProfileEmail` itself checks the account is unchanged.
    /// - Failure is silent: a profile that can't be read, a function the token isn't allowed to
    ///   call or an address that isn't Polimi's leave no address (Play then shows its message),
    ///   never an error. The address is never logged.
    /// - Stored like a typed one: into the session file now when there is one
    ///   (`storeEmail`), and by the next save (`saveSession`, fingerprint included) otherwise.
    func learnEmail() async {
        // Before the cache: a lookup refused while the feature is off must not stand for the
        // epoch once it is turned on.
        guard isEnabled else { return }
        if let emailLookup, emailLookup.epoch == emailEpoch {
            await emailLookup.task.value
            return
        }
        let epoch = emailEpoch
        let task: Task<Void, Never> = Task { [weak self] in
            guard let self else { return }
            await self.performEmailLookup(epoch: epoch)
        }
        emailLookup = (epoch, task)
        await task.value
    }

    private func performEmailLookup(epoch: Int) async {
        guard isEnabled, epoch == emailEpoch else { return }
        if !emailLoaded {
            _ = await savedCookies()
            // No browser means no opening cycle to share the read with: don't keep it around.
            if browser == nil { sessionLoad = nil }
            guard epoch == emailEpoch, isEnabled else { return }
        }
        guard confirmedEmail == nil, !emailEditedByUser, !suggestionAttempted,
              !emailDeclined(by: sessionOwner ?? ownerUserID()) else { return }
        suggestionAttempted = true
        emailAccount = sessionOwner ?? ownerUserID()
        let raw = await fetchProfileEmail()
        // A reset (turn-off, account change) already cleared the flag for its own cycle.
        guard epoch == emailEpoch else { return }
        guard isEnabled, confirmedEmail == nil, !emailEditedByUser, let raw, let email = PolimiEmail(raw) else { return }
        confirmedEmail = email
        emailFromProfile = true
        storeEmail(email)
    }

    /// The student confirms, changes or removes the address. Only a Polimi address is accepted
    /// (`PolimiEmail`); an empty field removes it. It is written into the saved session at once,
    /// keeping its cookies; with no saved session yet it stays in memory and the next successful
    /// sign-in writes it. It is never logged.
    ///
    /// Refused while no WeBeep account is known (an expired token at launch, before a new
    /// sign-in): an address must belong to an account (`emailAccount`), and one typed then could
    /// only be handed to whichever account signs in next (PR #152 review).
    @discardableResult
    func confirmEmail(_ text: String) -> EmailEntry {
        guard canConfirmEmail else { return .unchanged }
        switch Self.emailFieldState(draft: text, confirmed: confirmedEmail) {
        case .invalid: return .invalid
        case .empty, .confirmed: return .unchanged
        case .removable:
            setConfirmedEmail(nil)
            return .cleared
        case .ready(let email):
            setConfirmedEmail(email)
            return .saved
        }
    }

    private func setConfirmedEmail(_ email: PolimiEmail?) {
        confirmedEmail = email
        emailFromProfile = false
        emailEditedByUser = true
        let owner = sessionOwner ?? ownerUserID()
        emailAccount = owner
        // A removal is remembered for the account, so the profile's address doesn't come back
        // at the next launch (the empty file alone can't say it was removed on purpose).
        if email == nil, let owner {
            defaults.set(owner, forKey: Self.emailDeclinedKey)
        } else if email != nil {
            forgetEmailOptOut()
        }
        storeEmail(email)
    }

    /// Writes the address into the existing session file at once, keeping its cookies; with no
    /// file yet the next sign-in's save writes it.
    private func storeEmail(_ email: PolimiEmail?) {
        guard let owner = sessionOwner ?? ownerUserID() else { return }
        let update = vault.updateEmail(email?.value, ownerUserID: owner, epoch: vault.epoch, now: now())
        Task { [log] in
            if case .failed(let errorType) = await update.value {
                log.error("Couldn't save the Polimi email errorType=\(errorType, privacy: .public)")
            }
        }
    }

    /// The session (and so the email) is gone: nothing of the address stays in memory, and an
    /// answer still on its way for the old one is dropped.
    private func resetEmail() {
        emailEpoch += 1
        confirmedEmail = nil
        emailFromProfile = false
        emailLoaded = false
        emailEditedByUser = false
        suggestionAttempted = false
        emailLookup = nil
        emailAccount = nil
    }

    // MARK: Browser and session file

    private func currentBrowser() -> RecmanBrowsing {
        if let browser { return browser }
        let browser = makeBrowser()
        self.browser = browser
        return browser
    }

    func setWindowMinimized(_ minimized: Bool) {
        windowMinimized = minimized
        releaseMinimizedBrowserIfIdle()
    }

    private func releaseMinimizedBrowserIfIdle() {
        guard windowMinimized, browserSessionSaved, worker == nil, queue.isEmpty,
              signInTask == nil, access == .ready, !hasPlayOrRecovery else { return }
        // Inside a warm window the browser stays, and the close is armed for its end: nothing else
        // would run again (the minimized page still counts as visible).
        if warmWindowRemaining() > 0 {
            if browser?.isOpen == true { scheduleBrowserGraceClose() }
            return
        }
        closeBrowser()
    }

    private func closeBrowser() {
        browserGraceTask?.cancel()
        browserGraceTask = nil
        browserGraceSerial += 1
        browserSessionSaved = false
        webexTicketConfirmedAt = nil
        forgetPrepared()
        browser?.close()
        browser = nil
        sessionLoad = nil
    }

    /// The saved session's cookies, checked against the WeBeep account. A file that can't be
    /// decoded, or that belongs to another known account, is deleted; one that can't be read
    /// right now (a disk error) is kept for the next try. Read off the main actor, once per
    /// opening cycle: later callers in the same cycle share the first read.
    private func savedCookies() async -> [HTTPCookie] { await savedSession().cookies }

    /// What `savedSession` found: the cookies to open the browser with, the serial of the
    /// candidate they are (nil when they are the file's), and the file's own cookies.
    private struct SavedSession {
        var cookies: [HTTPCookie]
        var candidateSerial: Int?
        var fileCookies: [HTTPCookie]
    }

    /// The file now holds a session at least as new as a candidate of the same account (#234):
    /// it is not tried again. Only for the identity the save belongs to: a save that finishes
    /// after an account change (another epoch, another owner) must not take the new account's
    /// candidate with it.
    private func retireCandidate(afterSavingFor owner: Int, epoch: Int) {
        if vault.epoch == epoch, sessionCandidate?.owner == owner { sessionCandidate = nil }
    }

    /// Drops the candidate that a browser opening used, and only that one: a newer candidate
    /// that arrived while the file was being read stays for the next opening.
    private func consumeCandidate(_ serial: Int?) {
        if let serial, sessionCandidate?.serial == serial { sessionCandidate = nil }
    }

    private func savedSession() async -> SavedSession {
        // Checked before the read: a read that discards a file of another account (`adopt`) bumps
        // the epoch for a candidate that is not affected, as it names the current account.
        let offered = usableCandidate()
        let fromFile = await savedFileCookies()
        // After the read, an identity change (turn-off, account change, a consumption) has
        // already cleared the candidate itself, so only that is checked again.
        guard let offered, let current = sessionCandidate, current.serial == offered.serial,
              isEnabled, ownerUserID() == current.owner else { return SavedSession(cookies: fromFile, candidateSerial: nil, fileCookies: fromFile) }
        // The file was still read above, for its owner and its email (`adopt`), so a save keeps
        // what the student confirmed; only the cookies come from the sign-in.
        sessionOwner = current.owner
        return SavedSession(cookies: current.cookies, candidateSerial: current.serial, fileCookies: fromFile)
    }

    /// A Polimi session from the WeBeep sign-in, delivered once the token was validated and
    /// stored (#234). Only a Polimi account with the feature on keeps it, and only its `polimi.it`
    /// cookies that haven't expired (`sessionCookies`): the rest never leave this call. Replaces
    /// an earlier candidate. Nothing is written and nothing starts: the next opening of the
    /// browser (the page, or a sync's listings refresh) enters the archive with it, or finds
    /// that it doesn't open and asks for the sign-in as before.
    func offerSessionCandidate(_ cookies: [HTTPCookie], owner: Int) {
        sessionCandidate = nil
        guard isEnabled, isAvailable(), ownerUserID() == owner else { return }
        let kept = Self.sessionCookies(from: cookies, now: now())
        guard !kept.isEmpty else { return }
        sessionCandidates += 1
        sessionCandidate = SessionCandidate(serial: sessionCandidates, cookies: kept, owner: owner, epoch: vault.epoch)
        // A page that already asked for the sign-in (an account change, a lapsed or refused
        // session, a tab open before the WeBeep login) has the candidate to try: back to ready,
        // with the first check armed again, so the next page or sync refresh enters on its own.
        // Not while a sign-in runs or a browser is open: those have their own course.
        returnToReadyForCandidate()
    }

    /// A usable candidate while the page waits for the sign-in (`.needsSignIn`) with nothing
    /// running and no browser open: back to ready with the first check armed again, so the next
    /// page or sync refresh enters with it. Called when the candidate arrives and when a sign-in
    /// or a browser that was in the way ends (a candidate offered meanwhile found them busy).
    /// With the page on screen nobody else would restart the check, so it starts now and the
    /// page's keys are queued by its answer, as `pageAppeared` does.
    private func returnToReadyForCandidate() {
        guard usableCandidate() != nil, case .needsSignIn = access, signInTask == nil,
              !(browser?.isOpen ?? false) else { return }
        access = .ready
        hasCheckedInitialSession = false
        if visiblePages > 0 { startInitialSessionCheckIfDue() }
    }

    /// Back on after a logout, a university change or an account change turned it off in this
    /// launch, when a validated WeBeep sign-in on Polimi finds the stored choice still on (the
    /// default): the state a normal launch would have, with no window and no sign-in started
    /// (#234). A switch the user turned off stays off, and so does anything but Polimi.
    func resumeIfSwitchedOn() {
        guard !isEnabled, isAvailable(), ownerUserID() != nil,
              Self.storedEnabled(in: defaults, isAvailable: true) else { return }
        isEnabled = true
        installWarmObservers()
        access = .ready
        hasCheckedInitialSession = false
        // `siteInfo`'s account change ran with the feature off: the study state is read now.
        loadStudy()
    }

    /// What of a sign-in window's cookies may be kept as a session candidate or in the session
    /// file: exactly `RecmanSessionCodec.keeps` (live `polimi.it` and Webex families).
    nonisolated static func sessionCookies(from cookies: [HTTPCookie], now: Date) -> [HTTPCookie] {
        cookies.filter { RecmanSessionCodec.keeps($0, now: now) }
    }

    /// Whether a candidate is offered now and still describes the connected identity.
    private func usableCandidate() -> SessionCandidate? {
        guard let candidate = sessionCandidate else { return nil }
        guard isEnabled, vault.epoch == candidate.epoch, ownerUserID() == candidate.owner else {
            sessionCandidate = nil
            return nil
        }
        return candidate
    }

    private func savedFileCookies() async -> [HTTPCookie] {
        if defaults.bool(forKey: Self.sessionDiscardedKey) {
            retryObsoleteSessionDeletion()
            emailLoaded = true
            return []
        }
        if let sessionLoad { return await sessionLoad.task.value }
        sessionLoads += 1
        let id = sessionLoads
        // Read before the load is enqueued: a discard after this point makes the answer stale.
        let epoch = vault.epoch
        let read = vault.load(now: now())
        let task = Task { [weak self] () -> [HTTPCookie] in
            let outcome = await read.value
            guard let self else { return [] }
            return self.adopt(outcome, epoch: epoch, load: id)
        }
        sessionLoad = (id, task)
        return await task.value
    }

    /// Deletes a saved file that is not usable for the connected account (undecodable, or another
    /// account's) from `adopt`. The deletion bumps the vault epoch, but it is not an identity
    /// change: a candidate made for the connected account (#234) is the account's own and must
    /// outlive it, so its epoch follows. Without this a stale file left by a previous account
    /// cost the new sign-in its candidate on the next look in the same cycle.
    private func discardUnusableFile() {
        discardSessionFile()
        if sessionCandidate?.owner == ownerUserID() { sessionCandidate?.epoch = vault.epoch }
    }

    /// Applies a finished read on the main actor, unless turn-off, logout or an account change
    /// discarded the session since it started: what was read is being deleted.
    private func adopt(_ outcome: RecmanSessionVault.LoadOutcome, epoch: Int, load: Int) -> [HTTPCookie] {
        guard vault.epoch == epoch, !defaults.bool(forKey: Self.sessionDiscardedKey) else { return [] }
        let snapshot: RecmanSessionCodec.Snapshot
        switch outcome {
        case .unreadable:
            log.error("Couldn't read the saved Polimi session")
            if sessionLoad?.id == load { sessionLoad = nil }
            return []
        case .none:
            // v1 history has no owner. Without a verifiable saved session, attaching it to
            // the next sign-in could leak another student’s state; v2 is already scoped.
            legacySeen = .init(ids: [], baselines: [])
            discardLegacyDefaults()
            emailLoaded = true
            return []
        case .undecodable:
            log.notice("Saved Polimi session unreadable: dropped")
            legacySeen = .init(ids: [], baselines: [])
            discardLegacyDefaults()
            discardUnusableFile()
            return []
        case .session(let saved):
            snapshot = saved
        }
        if let current = ownerUserID(), current != snapshot.ownerUserID {
            log.notice("Saved Polimi session belongs to another WeBeep account: dropped")
            closePlayerForIdentityChange()
            listings.removeAll()
            playbackURLs.removeAll()
            playerLinks.removeAll()
            forgetWarmState()
            forgetSeen()
            forgetResumePoints()
            forgetEmailOptOut()
            forgetExpiryNotice()
            discardUnusableFile()
            return []
        }
        sessionOwner = snapshot.ownerUserID
        publishSessionExpiration()
        legacyOwner = snapshot.ownerUserID
        // What the file says, unless the student has already changed it in this launch. An
        // address that isn't a Polimi one (a damaged or foreign file) is simply not an address.
        // A profile address taken in this launch also stays when a later read finds a file
        // without one: it is not written yet (no session file then, or a write still queued),
        // and the next save writes it.
        let fileEmail = snapshot.email.flatMap(PolimiEmail.init)
        if !emailEditedByUser, !(emailFromProfile && fileEmail == nil) {
            if fileEmail != confirmedEmail { emailFromProfile = false }
            confirmedEmail = fileEmail
        }
        emailAccount = snapshot.ownerUserID
        emailLoaded = true
        return snapshot.cookies
    }

    /// Saves the browser's session after a success, under the account it belongs to, unless it
    /// is what the file already holds. The vault epoch is read before awaiting WebKit: a turn-off,
    /// logout or account change from then on makes this save stale, and the vault refuses it at
    /// commit time even after the guards below have passed. Today those paths also bump
    /// `generation`, which stops the save first, and `adopt`'s own discards can't land in this
    /// window (this cycle's read has already finished, after every earlier one). The epoch is the
    /// guarantee that doesn't depend on either, so no test can fail without it yet.
    private func saveSession(_ generation: Int) async {
        guard let browser else { return }
        browserSessionSaved = false
        let epoch = vault.epoch
        let cookies = await browser.cookies()
        // The feature may have been turned off, or the page closed, while WebKit answered.
        guard generation == self.generation, isEnabled else { return }
        guard let owner = sessionOwner else {
            log.notice("Polimi session not saved: WeBeep account unknown")
            return
        }
        if let current = ownerUserID(), current != owner {
            webBeepAccountChanged(to: current)
            return
        }
        // Read here, right before the save is enqueued: the email in the file is always the one
        // the student has confirmed at this moment, never one captured before the WebKit wait.
        // A session file that couldn't be read (a disk error) has an email nobody knows: keep
        // what the file holds rather than writing "none" over it. A student's own edit wins.
        let keepFileEmail = !emailLoaded && !emailEditedByUser
        switch await vault.save(cookies, ownerUserID: owner, email: confirmedEmail?.value, keepingFileEmail: keepFileEmail, epoch: epoch, now: now()).value {
        case .saved:
            browserSessionSaved = generation == self.generation && vault.epoch == epoch && cookies.contains { RecmanSessionCodec.keeps($0, now: now()) }
            retireCandidate(afterSavingFor: owner, epoch: epoch)
            scheduleSessionExpiration()
            // The epoch alone proves the file now holds the current identity's session, so the
            // discard flag goes whatever the generation: a newer sign-in started during the write
            // must not leave it set, or the next launch's retry deletes this session (RA-002, #200).
            if vault.epoch == epoch, defaults.bool(forKey: Self.sessionDiscardedKey) {
                defaults.removeObject(forKey: Self.sessionDiscardedKey)
                defaults.removeObject(forKey: Self.sessionDeletionPendingKey)
                sessionDeletionFailed = false
                sessionDeletion = nil
            }
            // The cycle's cached read now describes an older file.
            sessionLoad = nil
        case .unchanged:
            browserSessionSaved = generation == self.generation && vault.epoch == epoch && cookies.contains { RecmanSessionCodec.keeps($0, now: now()) }
            publishSessionExpiration()
            retireCandidate(afterSavingFor: owner, epoch: epoch)
            if vault.epoch == epoch, defaults.bool(forKey: Self.sessionDiscardedKey) {
                defaults.removeObject(forKey: Self.sessionDiscardedKey)
                defaults.removeObject(forKey: Self.sessionDeletionPendingKey)
                sessionDeletionFailed = false
                sessionDeletion = nil
            }
        case .stale:
            log.notice("Polimi session not saved: discarded while saving")
        case .failed(let errorType):
            log.error("Couldn't save the Polimi session errorType=\(errorType, privacy: .public)")
        }
    }

    /// Reuse the lifecycle read when offline bootstrap finally learns the saved owner (#347).
    /// Reading again here would add disk work to every browser opening.
    private func publishSessionExpiration() {
        guard isEnabled, access == .ready, let owner = sessionOwner, owner == ownerUserID() else {
            sessionExpiration = nil
            return
        }
        sessionExpiration = savedSessionExpiration
    }

    private func scheduleSessionExpiration() {
        sessionExpirationTask?.cancel()
        let expiryRead = vault.expirationDate()
        let epoch = vault.epoch
        sessionExpirationTask = Task { [weak self] in
            let expiry = await expiryRead.value
            guard let expiry, !Task.isCancelled else { return }
            // The init also schedules expiry before the file's owner is validated. Only a
            // lifecycle-validated session may publish its countdown to the panel (#347).
            if let self, self.vault.epoch == epoch {
                self.savedSessionExpiration = expiry
                self.publishSessionExpiration()
            }
            do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) }
            catch { return }
            guard let self, self.vault.epoch == epoch else { return }
            self.supersedeInitialSessionCheck()
            self.closePlayerForIdentityChange()
            self.invalidate()
            self.closeBrowser()
            self.discardSessionFile()
            self.access = self.isEnabled ? .needsSignIn(nil) : .off
        }
    }

    func retrySessionDeletion() {
        guard sessionDeletionFailed, !isEnabled else { return }
        discardSessionFile()
    }

    private func discardSessionFile() {
        savedSessionExpiration = nil
        sessionExpiration = nil
        sessionExpirationTask?.cancel()
        defaults.set(true, forKey: Self.sessionDeletionPendingKey)
        defaults.set(true, forKey: Self.sessionDiscardedKey)
        sessionOwner = nil
        sessionLoad = nil
        // The email lives in the file and goes with it, in memory too.
        resetEmail()
        let delete = vault.discard()
        trackSessionDeletion(delete, epoch: vault.epoch)
    }

    /// Deletes again a session file discarded earlier (`sessionDiscardedKey`) whose deletion
    /// failed or never ran (#200). `RecmanSessionVault.retryDiscard` keeps a file a new session
    /// was saved to since, and bumps no epoch, so a sign-in in progress is not disturbed.
    private func retryObsoleteSessionDeletion() {
        guard sessionDeletion == nil, defaults.bool(forKey: Self.sessionDiscardedKey) else { return }
        trackSessionDeletion(vault.retryDiscard(), epoch: vault.epoch)
    }

    /// Clears the discard flag once the deletion is confirmed, unless a newer discard happened
    /// meanwhile (`epoch`): that one's own deletion decides. A failure keeps the flag, so the
    /// next controller or session read retries; it is only logged.
    private func trackSessionDeletion(_ delete: Task<RecmanSessionVault.DeleteOutcome, Never>, epoch: Int) {
        sessionDeletions += 1
        let id = sessionDeletions
        sessionDeletion = id
        Task { [weak self, log] in
            let outcome = await delete.value
            if case .failed(let errorType) = outcome {
                log.error("Couldn't delete the saved Polimi session errorType=\(errorType, privacy: .public)")
            }
            guard let self else { return }
            guard self.sessionDeletion == id else { return }
            self.sessionDeletion = nil
            guard self.vault.epoch == epoch else { return }
            if outcome == .deleted {
                self.sessionDeletionFailed = false
                self.defaults.removeObject(forKey: Self.sessionDeletionPendingKey)
                self.defaults.removeObject(forKey: Self.sessionDiscardedKey)
            } else if case .failed = outcome {
                self.sessionDeletionFailed = true
                self.defaults.set(true, forKey: Self.sessionDeletionPendingKey)
            }
        }
    }

    /// Waits until every progress write queued so far has finished and published. For tests,
    /// which must prove that a write did *not* happen without guessing how long one takes.
    func settleWatchProgress() async {
        await progressChain?.value
    }

    /// Waits until the session file reflects every call made so far. For tests, which read the
    /// file from outside the vault.
    func settleSessionFile() async {
        await vault.settle()
    }
}

extension RecordingsController {
    /// A snapshot of already-loaded data only. Reading this never queues a listing or touches
    /// the filesystem; a course's linked Webex rows use its Moodle ID, not their archive code.
    func lectureModel(for route: LectureRoute) -> LectureModel {
        let loadedCourses = courses()
        let course = loadedCourses.first { $0.id == route.courseID }
        let archive = course.flatMap(RecmanCourseKey.init(course:)).flatMap { listings[$0]?.recordings } ?? []
        let linked = route.courseID.map { manualLessons.recordings(courseID: $0) } ?? []
        let name = course?.displayName ?? ""
        return lectureModelCache.resolve(.init(route: route, recording: route.recording, courseName: name,
            courseIDs: loadedCourses.map(\.id), archive: archive, linked: linked))
    }
}
