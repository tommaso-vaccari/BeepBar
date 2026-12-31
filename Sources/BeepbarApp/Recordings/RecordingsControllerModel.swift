import AppKit
import BeepbarCore
import BeepbarEngine
import Foundation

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
    /// Read from the on-disk cache, not yet confirmed by the archive in this launch.
    var isCached = false
}

/// Why opening a lecture failed, in the words the engine chose.
struct OpeningProblem: Equatable {
    let message: BilingualText
}

/// The Recordings feature as the Mac's screens see it: a view model over the shared engine (#488).
///
/// The engine owns the Polimi session, the archive, what was seen, the progress, the Watchlist, the places in the
/// lectures and every rule about them (`BeepbarEngine` Recordings). This class turns its `RecordingsSnapshot` into
/// the published values the screens read and their clicks into `RecordingsCommand`s; it stores nothing of its own.
/// What stays here is what only the Mac has: the player and its window, enhanced audio, Now Playing, opening and
/// copying links, and the app-activation and wake signals (`RecordingsControllerPlayback`).
///
/// Invariants:
/// - **One owner.** No session, history or setting of the recordings is written from here; the only keys written are
///   the player's own (enhanced audio, Control Center).
/// - **A command's outcome arrives with a later snapshot.** What must not wait (a tick's disabled box, a row's
///   spinner) is set here at the click and cleared when the engine has run the command (`settleRecordings`).
/// - **Publish only changes**: every page redraws on a `@Published` write.
@MainActor final class RecordingsController: ObservableObject {
    /// Session-only Watchlist disclosure state, retained when the window closes.
    @Published var collapsedWatchlistSections: Set<String> = []

    enum OpenAction: Equatable { case play, browser, copyLink }

    @Published private(set) var isEnabled = false
    @Published private(set) var access = RecordingsAccess.off
    /// The end of the saved Polimi session, for the menu panel (#347).
    @Published private(set) var sessionExpiration: Date?
    @Published private(set) var studyDeletionFailed = false
    @Published private(set) var sessionDeletionFailed = false
    @Published private(set) var listings: [RecmanCourseKey: RecordingsListing] = [:]
    /// In-memory identity of this history, including resets within the same account.
    @Published private(set) var progressIdentity = UUID()
    @Published private(set) var study = RecordingsStudyState()
    @Published private(set) var studyProblem: BilingualText?
    @Published private(set) var storedManualLessons = ManualWebexLessons()
    /// The lessons as every consumer reads them: linked ones of courses with their own recordings are hidden.
    private(set) var manualLessons = ManualWebexLessons()
    @Published private(set) var confirmedEmail: PolimiEmail?

    // Set by `RecordingsControllerPlayback`; the screens only read them.
    /// The click whose outcome is awaited, for its row's spinner.
    @Published var opening: (recording: RecmanRecording, action: OpenAction)?
    @Published var openingFailure: (id: String?, action: OpenAction, problem: OpeningProblem)?
    @Published var copiedRecordingIdentity: String?
    /// Presentation access only; never creates a player or replaces its playback callbacks.
    @Published var lecturePlayer: RecordingPlayerController?
    /// Presentation notification only, including Next from fullscreen.
    @Published var presentedLecture: LectureRoute?
    var deck = PlayerDeck() {
        // Replaced, closed or left, however it happened: the live values of the lecture that went stop here.
        didSet { if let gone = oldValue.recording, gone.id != deck.recording?.id { dropLive(gone) } }
    }

    /// What the window draws of watch progress. Separate from this controller so a tick doesn't
    /// re-evaluate every view observing the controller (see the model's comment).
    let watchProgress = RecordingsWatchProgressModel()
    #if DEBUG
    /// Only the opt-in table captures set these (a fixture: a first listing has nothing new or watched).
    static var previewUnseenIDs: Set<String> = []
    static var previewProgress: [String: RecordingWatchEntry] = [:]
    #endif
    private(set) var watchSummaries: [RecmanCourseKey: CourseWatchSummary] = [:]
    /// Pushed whenever `watchSummaries` changes: the menu never asks this controller from an AppKit callback.
    var onWatchSummaryChange: (@MainActor ([RecmanCourseKey: CourseWatchSummary]) -> Void)?
    /// A menu Play that needs the window: show that course's page.
    var onMenuPlayNeedsPage: (@MainActor (RecmanCourseKey) -> Void)?
    /// Set by `BeepbarShellView` while it is on screen: opens the Lecture page and starts inline playback.
    var shellLectureOpener: (@MainActor (RecmanRecording, Int64?) -> Void)?

    let engine: any RecordingsEngineLink
    let defaults: UserDefaults
    private let isAvailable: @MainActor () -> Bool
    let courses: @MainActor () -> [RemoteCourseSummary]
    let openURL: @MainActor (URL) -> Void
    let copy: @MainActor (URL) -> Void
    let makePlayer: @MainActor () -> RecordingPlaying
    let makeAudioEnhancer: @MainActor () -> AudioEnhancer
    let copiedSleep: @Sendable () async throws -> Void

    private(set) var snapshot = RecordingsSnapshot()
    private var owner: Int?
    private var historyID: UUID?
    var lectureModelCache = LectureModelCache()
    var visiblePages = 0
    private var windowMinimized = false
    /// The course whose list is on screen: leaving it marks its new recordings as read (#238).
    private var openCourse: Int64?
    private let notificationCenter: NotificationCenter
    private let workspaceNotificationCenter: NotificationCenter
    private var systemObservers: [NSObjectProtocol] = []

    init(
        engine: any RecordingsEngineLink,
        defaults: UserDefaults,
        isAvailable: @escaping @MainActor () -> Bool,
        openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        copy: @escaping @MainActor (URL) -> Void = { url in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        },
        makePlayer: @escaping @MainActor () -> RecordingPlaying = { RecordingPlayerController() },
        courses: @escaping @MainActor () -> [RemoteCourseSummary] = { [] },
        makeAudioEnhancer: @escaping @MainActor () -> AudioEnhancer = { AudioEnhancer() },
        copiedSleep: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) },
        observesSystem: Bool = false,
        notificationCenter: NotificationCenter = .default,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.engine = engine
        self.defaults = defaults
        self.isAvailable = isAvailable
        self.openURL = openURL
        self.copy = copy
        self.makePlayer = makePlayer
        self.courses = courses
        self.makeAudioEnhancer = makeAudioEnhancer
        self.copiedSleep = copiedSleep
        self.notificationCenter = notificationCenter
        self.workspaceNotificationCenter = workspaceNotificationCenter
        engine.onRecordings = { [weak self] snapshot in self?.apply(snapshot) }
        if observesSystem { installSystemObservers() }
    }

    /// Activation and wake are user-driven moments that precede a Play, observed for as long as the app runs. The engine decides whether they are worth
    /// anything, so nothing here depends on the switch. Hopped to the main actor: the blocks run on the poster's
    /// queue, and an `assumeIsolated` there crashes after a wake (#30, #241).
    private func installSystemObservers() {
        systemObservers = [
            notificationCenter.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in self?.warmUp(.appActivated) }
            },
            workspaceNotificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in self?.warmUp(.wake) }
            },
        ]
    }

    // MARK: Snapshot

    func apply(_ next: RecordingsSnapshot) {
        let previous = snapshot
        // What the screens compute from the snapshot and no published value carries.
        if previous.ownerUserID != next.ownerUserID || previous.canEditStudy != next.canEditStudy
            || previous.canAddLessons != next.canAddLessons || previous.canForgetStudyData != next.canForgetStudyData
            || previous.keys != next.keys { objectWillChange.send() }
        snapshot = next
        let currentOwner = next.ownerUserID
        if historyID != next.historyID || owner != currentOwner {
            // Another account, or a history that was reset: nothing drawn for the old one stays.
            if historyID != nil {
                progressIdentity = UUID()
                watchProgress.reset()
                copiedRecordingIdentity = nil
                openingFailure = nil
            }
            // Course identifiers can be shared by accounts; never carry their UI choices across owners.
            if owner != currentOwner {
                collapsedWatchlistSections = []
                // Course identifiers are shared: leaving the page later must not mark the next account's (#238).
                openCourse = nil
                if owner != nil {
                    closePlayer()
                    deck.enhancer?.removeAll()
                }
            }
            (historyID, owner) = (next.historyID, currentOwner)
        }
        publish(\.isEnabled, next.isEnabled)
        publish(\.studyDeletionFailed, next.studyDeletionFailed)
        publish(\.sessionDeletionFailed, next.sessionDeletionFailed)
        var shownListings = next.listings.mapValues(RecordingsListing.init)
        #if DEBUG
        for key in shownListings.keys { shownListings[key]?.seenIDs?.subtract(Self.previewUnseenIDs) }
        #endif
        publish(\.listings, shownListings)
        publish(\.study, next.study)
        publish(\.studyProblem, next.studyProblem)
        publish(\.confirmedEmail, next.email)
        let visible = next.visibleLessons
        if visible != manualLessons, next.added == storedManualLessons { objectWillChange.send() }
        manualLessons = visible
        publish(\.storedManualLessons, next.added)
        publish(\.access, RecordingsAccess(next))
        publish(\.sessionExpiration, next.access == .ready ? next.sessionExpiresAt : nil)
        applyProgress(next)
        // Switching off resets the menu even when this view model, just made for it, never had numbers to lose:
        // the menu may still show its own.
        if previous.isEnabled, !next.isEnabled, watchSummaries == next.summaries { onWatchSummaryChange?(next.summaries) }
        if watchSummaries != next.summaries {
            watchSummaries = next.summaries
            // An account that just arrived has no numbers in the engine yet: the menu keeps those it read from
            // disk for it (`siteInfo`). Empty is a reset only within one account.
            if !next.summaries.isEmpty || previous.ownerUserID == next.ownerUserID { onWatchSummaryChange?(next.summaries) }
        }
        applyPlayback(next, previous: previous)
    }

    private func publish<Value: Equatable>(_ path: ReferenceWritableKeyPath<RecordingsController, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    /// The engine's saved entries into the progress model. A lesson added by link keeps its progress inside itself.
    private func applyProgress(_ next: RecordingsSnapshot) {
        var entries = next.progress
        for lesson in next.added.lessons {
            entries[RecordingsStudyState.identity(lesson.recording)] = lesson.progress ?? .untouched
        }
        #if DEBUG
        entries.merge(Self.previewProgress) { _, demo in demo }
        #endif
        watchProgress.setEntries(entries, for: Array(entries.keys))
        for (key, summary) in next.summaries { watchProgress.setSummary(summary, for: key) }
        guard !watchProgress.live.isEmpty else { return }
        for key in next.listings.keys { refreshLiveSummary(for: key) }
    }

    /// The course's summary including the positions of the lecture playing, which the engine has not saved yet.
    func refreshLiveSummary(for key: RecmanCourseKey) {
        guard let listing = snapshot.listings[key], !listing.isCached, let recordings = listing.recordings else { return }
        var entries: [String: RecordingWatchEntry] = [:]
        var live: [String: Double] = [:]
        for recording in recordings {
            let identity = RecordingsStudyState.identity(recording)
            entries[recording.id] = watchProgress.entries[identity]
            live[recording.id] = watchProgress.live[identity]
        }
        guard !live.isEmpty else { return }
        let newCount = listing.seenIDs.map { seen in
            recordings.count { !seen.contains($0.id) && entries[$0.id]?.isCompleted != true }
        }
        watchProgress.setSummary(RecordingWatchProgress.courseSummary(recordings: recordings, entries: entries, live: live, newCount: newCount), for: key)
    }

    // MARK: What the screens ask

    func listing(for key: RecmanCourseKey) -> RecordingsListing? { listings[key] }

    var canTurnOn: Bool { isAvailable() && snapshot.ownerUserID != nil }
    var canForgetStudyData: Bool { snapshot.canForgetStudyData }
    var canEditStudy: Bool { snapshot.canEditStudy }
    var canAddManualLesson: Bool { snapshot.canAddLessons }
    var manualLessonOwner: Int? { snapshot.ownerUserID }
    var canEditProgress: Bool { progressOwner != nil }
    var progressOwner: Int? { isEnabled ? snapshot.ownerUserID : nil }
    var canConfirmEmail: Bool { isEnabled && snapshot.ownerUserID != nil }

    /// Pure memory lookup: a list is published only with its matching membership snapshot.
    func isNew(_ recording: RecmanRecording) -> Bool {
        guard let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear),
              let seen = listings[key]?.seenIDs else { return false }
        return !seen.contains(recording.id)
    }

    func newCount(for key: RecmanCourseKey) -> Int {
        guard let listing = listings[key], let seen = listing.seenIDs else { return 0 }
        return listing.recordings?.count { !seen.contains($0.id) } ?? 0
    }

    /// The sidebar's count beside «Watchlist»: every row the page lists (`WatchlistModel.total`), the archive
    /// bookmarks plus the linked lessons it shows, done ones included: being on the Watchlist is the bookmark,
    /// not the progress. `visibleCourseIDs` must be the page's own set.
    func watchlistCount(visibleCourseIDs: Set<Int64> = []) -> Int {
        study.bookmarks.count + manualLessons.lessons.count {
            RecordingsStudyState.showsInWatchlist($0, visibleCourseIDs: visibleCourseIDs, hiddenIDs: manualLessons.hiddenIDs)
        }
    }

    // MARK: Switch and account

    /// What the switch in Settings does. Turning on starts the Polimi sign-in right away.
    func setEnabled(_ enabled: Bool) {
        if enabled {
            guard !isEnabled, canTurnOn else { return }
        } else {
            // Before the command: the lecture's last place is saved while the recordings are still on.
            closePlayer(reporting: true)
        }
        engine.submit(.recordings(.setEnabled(enabled)))
    }

    /// The WeBeep account is going (sign-out, university change). The engine forgets what was saved for it; the
    /// player and everything on screen go here, without a last report.
    func turnOff() {
        closePlayer()
        deck.enhancer?.removeAll()
        watchProgress.reset()
        collapsedWatchlistSections = []
        openingFailure = nil
        opening = nil
    }

    func signIn() { engine.submit(.recordings(.signIn)) }

    /// The Polimi cookies of a WeBeep sign-in of `owner` (#234), tried before the saved session.
    func offerSessionCandidate(_ cookies: [HTTPCookie], owner: Int) {
        engine.submit(.recordings(.offerSession(cookies: cookies, owner: owner)))
    }

    func forgetStudyData() {
        // The lecture in the player goes without a checkpoint: it would save what is being forgotten.
        closePlayer()
        deck.enhancer?.removeAll()
        engine.submit(.recordings(.forgetStudyData))
    }

    func retryStudyDeletion() { engine.submit(.recordings(.retryStudyDeletion)) }
    func retrySessionDeletion() { engine.submit(.recordings(.retrySessionDeletion)) }

    // MARK: Email

    /// Called when the Settings field appears: the address and the end of the session.
    func prepareEmailField() async {
        guard engine.submit(.recordings(.showAccount)) == .ok else { return }
        await engine.settleRecordings()
    }

    /// The student confirms, changes or removes the address. Only a Polimi address is accepted (`PolimiEmail`);
    /// an empty field removes it.
    @discardableResult
    func confirmEmail(_ text: String) -> EmailEntry {
        guard canConfirmEmail else { return .unchanged }
        let email: PolimiEmail?
        let outcome: EmailEntry
        switch Self.emailFieldState(draft: text, confirmed: confirmedEmail) {
        case .invalid: return .invalid
        case .empty, .confirmed: return .unchanged
        case .removable: (email, outcome) = (nil, .cleared)
        case .ready(let value): (email, outcome) = (value, .saved)
        }
        guard engine.submit(.recordings(.setEmail(email))) == .ok else { return .unchanged }
        confirmedEmail = email
        return outcome
    }

    // MARK: Watchlist and added lessons

    /// Adds a lesson by its Webex link. The refusals are worked out here with the engine's own rules
    /// (`ManualWebexLessons.add`), since the sheet needs them at once; what cannot be saved shows as `studyProblem`.
    @discardableResult
    func addManualLesson(link: String, title: String, courseName: String, courseID: Int64? = nil) -> Result<ManualWebexLesson, ManualLessonFailure> {
        guard canAddManualLesson else { return .failure(.notEditable) }
        var updated = storedManualLessons
        let lesson: ManualWebexLesson
        do { lesson = try updated.add(link: link, title: title, courseName: courseName, courseID: courseID) }
        catch ManualWebexLessons.AddError.duplicate { return .failure(.duplicate) }
        catch { return .failure(.invalidLink) }
        switch engine.submit(.recordings(.addLesson(link: link, title: title, courseID: courseID, id: lesson.id))) {
        case .ok: return .success(lesson)
        case .busy: return .failure(.duplicate)
        case .invalidArgument: return .failure(.invalidLink)
        default: return .failure(.saveFailed)
        }
    }

    func deleteManualLesson(_ recording: RecmanRecording) {
        engine.submit(.recordings(.deleteLesson(lessonID: RecordingsStudyState.identity(recording))))
    }

    func toggleWatchlist(_ recording: RecmanRecording, courseName: String) {
        let on: Bool
        if ManualWebexLesson.isManual(recording) {
            // One without a course is nowhere else: it stays.
            guard let lesson = manualLessons.lesson(id: recording.id), lesson.courseID != nil else { return }
            on = !lesson.isWatchlisted
        } else {
            on = !study.contains(recording)
        }
        engine.submit(.recordings(.setWatchlisted(lessonID: RecordingsStudyState.identity(recording),
                                                  courseID: courseID(of: recording, named: courseName), on)))
    }

    /// Puts a lesson on the Watchlist or takes it off, idempotently. True when it is, or is about to be, where it
    /// was asked to be.
    @discardableResult
    func setWatchlisted(_ bookmark: RecordingsStudyState.Bookmark, _ on: Bool) -> Bool {
        let recording = bookmark.recording
        if ManualWebexLesson.isManual(recording) {
            guard canAddManualLesson, let lesson = manualLessons.lesson(id: recording.id), lesson.courseID != nil else { return false }
        } else {
            guard canEditStudy else { return false }
        }
        return engine.submit(.recordings(.setWatchlisted(lessonID: bookmark.id, courseID: courseID(of: recording, named: bookmark.courseName), on))) == .ok
    }

    /// The course a bookmark names: two courses can share an archive, and the one shown with that name is meant.
    private func courseID(of recording: RecmanRecording, named name: String) -> Int64? {
        if let lesson = manualLessons.lesson(id: recording.id), ManualWebexLesson.isManual(recording) { return lesson.courseID }
        let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear)
        let matching = courses().filter { RecmanCourseKey(course: $0) == key }
        return (matching.first { RecordingsPresentation.courseName($0) == name } ?? matching.first)?.id
    }

    func selectDestination(_ destination: RecordingsDestination) {
        if canEditStudy { engine.submit(.recordings(.setDestination(destination))) }
        guard study.destination != destination else { return }
        study.destination = destination
    }

    // MARK: Done

    /// The stored entry of `recording`, nil when it has none: what Home's «In aula» captures before ticking.
    func committedEntry(of recording: RecmanRecording) -> RecordingWatchEntry? {
        watchProgress.entries[RecordingsStudyState.identity(recording)]
    }

    private func isCompleted(_ recording: RecmanRecording) -> Bool {
        if ManualWebexLesson.isManual(recording) { return snapshot.added.lesson(id: recording.id)?.progress?.isCompleted == true }
        return snapshot.progress[RecordingsStudyState.identity(recording)]?.isCompleted == true
    }

    /// The student ticks or un-ticks a lecture. The row keeps the saved value, disabled, until the write lands.
    /// An accepted click invokes `onSave` once, with false if it did not land. The return value only reports
    /// acceptance.
    @discardableResult
    func setDone(_ recording: RecmanRecording, _ done: Bool, onSave: (@MainActor (Bool) -> Void)? = nil) -> Bool {
        setDone(recording, done, leavesWatchlist: false, onSave: onSave)
    }

    private func setDone(_ recording: RecmanRecording, _ done: Bool, leavesWatchlist: Bool, onSave: (@MainActor (Bool) -> Void)?) -> Bool {
        let identity = RecordingsStudyState.identity(recording)
        guard progressOwner != nil, !watchProgress.pending.contains(identity),
              engine.submit(.recordings(.setDone(lessonID: identity, done, leavesWatchlist: leavesWatchlist))) == .ok else { return false }
        // The box stays locked until the write has landed, so a second click cannot undo it half way (#208).
        watchProgress.setPending(true, for: identity)
        let history = progressIdentity
        Task { [weak self, engine] in
            await engine.settleRecordings()
            guard let self else { onSave?(false); return }
            let isSameHistory = self.progressIdentity == history
            if isSameHistory { self.watchProgress.setPending(false, for: identity) }
            onSave?(isSameHistory && self.isCompleted(recording) == done)
        }
        return true
    }

    /// A Watchlist completion: the engine takes the bookmark off once the tick is saved.
    /// The callback reports the save and whether this operation took a bookmark off.
    @discardableResult
    func completeFromWatchlist(_ bookmark: RecordingsStudyState.Bookmark, takeOff: Bool,
                               onSave: @escaping @MainActor (Bool, Bool) -> Void) -> Bool {
        let wasOn = isOnWatchlist(bookmark)
        return setDone(bookmark.recording, true, leavesWatchlist: takeOff) { [weak self] saved in
            guard let self else { onSave(false, false); return }
            onSave(saved, saved && takeOff && wasOn && !self.isOnWatchlist(bookmark))
        }
    }

    private func isOnWatchlist(_ bookmark: RecordingsStudyState.Bookmark) -> Bool {
        if ManualWebexLesson.isManual(bookmark.recording) { return manualLessons.lesson(id: bookmark.recording.id)?.isWatchlisted == true }
        return study.contains(bookmark.recording)
    }

    /// Captured before queuing a Watchlist completion. The engine's «Annulla» puts back the earlier progress, and
    /// the bookmark only if that tick took it.
    func captureWatchlistUndo(_ bookmark: RecordingsStudyState.Bookmark) -> (@MainActor (Bool) async -> Bool)? {
        guard progressOwner != nil else { return nil }
        let history = progressIdentity
        return { [weak self] _ in
            guard let self, self.progressIdentity == history else { return false }
            return await self.undoDone(bookmark.recording)
        }
    }

    /// Takes back a tick made by `setDone` (Home's «Annulla», #338), with everything it replaced.
    func restoreDone(_ recording: RecmanRecording, to prior: RecordingWatchEntry?) async -> Bool {
        await undoDone(recording)
    }

    private func undoDone(_ recording: RecmanRecording) async -> Bool {
        let history = progressIdentity
        let identity = RecordingsStudyState.identity(recording)
        // The engine orders it behind the tick's own write, so one pressed at once waits for it.
        guard progressOwner != nil, engine.submit(.recordings(.undoDone(lessonID: identity))) == .ok else { return false }
        watchProgress.setPending(true, for: identity)
        await engine.settleRecordings()
        guard progressIdentity == history else { return false }
        watchProgress.setPending(false, for: identity)
        return !isCompleted(recording)
    }

    /// Undo from the menu panel: waits for the mark's durable save, or the row is still pending (#347). The history is
    /// captured at the click: a sign-out and sign-in while suspended must not apply the old panel's reversal to a new
    /// session. It is an «Annulla» like Home's and the Watchlist's, not an untick: unticking would stop the lesson from
    /// completing by itself again and would not give back the Watchlist place (#918, P1-5).
    func undoDoneAfterPendingSave(_ recording: RecmanRecording) -> Task<Bool, Never> {
        let history = progressIdentity
        return Task { @MainActor [weak self] in
            await self?.engine.settleRecordings()
            guard let self, self.progressIdentity == history else { return false }
            return await self.undoDone(recording)
        }
    }

    /// All of the course, the archive's lessons and the ones added by link to `courseID` (#289), or none.
    func toggleAllDone(_ key: RecmanCourseKey, courseID: Int64? = nil) {
        // Not on a cached list: it may be out of date, and a bulk write must cover the real one.
        let archive = listings[key]?.isCached == true ? nil : listings[key]?.recordings
        let linked = courseID.map { manualLessons.recordings(courseID: $0) } ?? []
        let action = RecordingsPresentation.WatchValues(watchProgress, canEdit: canEditProgress)
            .bulkAction(for: key, recordings: archive.map { $0 + linked })
        guard action.enabled, let recordings = archive,
              let course = courseID ?? snapshot.keys.first(where: { $0.value == key })?.key,
              engine.submit(.recordings(.setAllDone(courseID: course, !action.allDone))) == .ok else { return }
        let identities = Set((recordings + linked).map(RecordingsStudyState.identity))
        watchProgress.setPending(true, for: identities, course: key)
        let history = progressIdentity
        Task { [weak self, engine] in
            await engine.settleRecordings()
            guard let self, self.progressIdentity == history else { return }
            self.watchProgress.setPending(false, for: identities, course: key)
        }
    }

    // MARK: Pages

    func warmUp(_ signal: BrowserWarmSignal) {
        engine.submit(.recordings(.warmUp(signal, appIsActive: NSApp?.isActive ?? true, pageIsVisible: visiblePages > 0 && !windowMinimized)))
    }

    func pageAppeared() {
        visiblePages += 1
        engine.submit(.recordings(.setPagePresence(.visible)))
    }

    /// Deferred by one main-actor turn: a language switch rebuilds the page, which disappears and appears again at
    /// once, and that must not drop the browser and its live session.
    func pageDisappeared() {
        visiblePages = max(0, visiblePages - 1)
        Task { @MainActor [weak self] in
            guard let self, self.visiblePages == 0 else { return }
            // After the deferral: a language switch's disappear/appear is not leaving the course.
            self.leaveOpenCourse()
            self.engine.submit(.recordings(.setPagePresence(.left)))
        }
    }

    /// The configuration window closed: whatever SwiftUI reports later, no page is visible. The player stays.
    func windowClosed() {
        windowMinimized = false
        visiblePages = 0
        leaveOpenCourse()
        engine.submit(.recordings(.setPagePresence(.closed)))
    }

    func setWindowMinimized(_ minimized: Bool) {
        guard minimized != windowMinimized else { return }
        windowMinimized = minimized
        if minimized { engine.submit(.recordings(.setPagePresence(.minimized))) }
        else if visiblePages > 0 { engine.submit(.recordings(.setPagePresence(.visible))) }
    }

    /// Brings the page's courses up to date, `selected` first. `showing` is false while the page shows only the
    /// sign-in screen: its list is not on screen, so leaving the page acknowledges nothing (#238).
    func refresh(_ keys: [RecmanCourseKey], selected: RecmanCourseKey?, force: Bool = false, showing: Bool = true) {
        guard isEnabled, visiblePages > 0 else { return }
        var ids: [Int64] = []
        for key in [selected].compactMap({ $0 }) + keys {
            if let id = snapshot.keys.filter({ $0.value == key }).keys.min(), !ids.contains(id) { ids.append(id) }
        }
        let shown = showing ? selected.flatMap { key in snapshot.keys.filter { $0.value == key }.keys.min() } : nil
        if openCourse != shown {
            leaveOpenCourse()
            openCourse = shown
        }
        // No course ids would mean every selected course to the engine.
        guard access == .ready, !ids.isEmpty else { return }
        engine.submit(.recordings(.refresh(courseIDs: ids, force: force)))
    }

    /// The student stopped looking at the open course (#238): what it showed as new becomes read.
    func leaveOpenCourse() {
        guard let course = openCourse else { return }
        openCourse = nil
        engine.submit(.recordings(.markSeen(courseID: course)))
    }

    #if DEBUG
    /// `--ui-preview` only: the board's «Scade tra 7 giorni» state.
    func setPreviewSessionExpiration(_ date: Date?) { sessionExpiration = date }
    #endif
}
