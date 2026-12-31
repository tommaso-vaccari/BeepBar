import BeepbarCore
import SwiftUI
import Combine
import QuickLook

/// What Home reads and does, as closures, so the same page runs on the live controllers and on
/// the harness's sample (`HomeSample`, DEBUG) without a second view.
@MainActor struct HomeSource {
    var courses: () -> [HomeCourseInput]
    var toResolve: () -> Int
    var setDone: (HomeLesson, Bool, @escaping @MainActor (Bool) -> Void) -> Bool
    /// The lesson's stored entry, read before «In aula» ticks it.
    var entry: (HomeLesson) -> RecordingWatchEntry?
    /// «Annulla»: puts that entry back after any save in flight; true only once it is restored.
    var restore: (HomeLesson, RecordingWatchEntry?) async -> Bool
    /// The Polimi sign-in, as the Recordings page starts it.
    var signInPolimi: () -> Void
    /// Whether «Da link Webex» can add a lesson now.
    var canAddLesson: () -> Bool
    var scope: () -> HomeMarkCoordinator.Scope?
    var play: (HomeLesson) -> Void
    /// The pointer rests on (true) or leaves (false) the lesson's Play surface: an intent to play,
    /// so the lecture can be prepared ahead (`RecordingsController.lectureHovered`).
    var hint: (HomeLesson, Bool) -> Void = { _, _ in }
    var toggleWatchlist: (HomeLesson) -> Void
}

/// Home (issue #338, slice 3a): «I tuoi corsi» at 40 % and, at 60 %, «Da guardare» over «Nuovi
/// materiali» (`.home`, `.hright` in app.css). Everything shown is already in memory (the synced
/// course list, the last sync summary, the loaded lesson lists and watch progress): drawing Home
/// starts no network request and no disk read, and an empty list says why instead of leaving the
/// pane blank.
///
/// Where today's Home features went (nothing was removed):
/// - the course table with the sync switches, the folders, the automatic-sync menu, sign-in and
///   «Abbandona spostamento»: retained through quiet rows and in-window confirmations;
/// - a state that needs the user (signed out, a data-saver pause, an interrupted folder move)
///   shows as a quiet row above the cards with its existing action.
struct HomeScreen: View {
    /// «Da guardare» exists only with recordings (`RecordingsController.isEnabled`, which is also
    /// false for a university without them); without it the files pane takes the column (#403).
    nonisolated static func showsLessonsPane(recordingsEnabled: Bool) -> Bool { recordingsEnabled }

    /// Not observed here: `HomeContent` follows only what Home draws (`HomeObserver`), so a
    /// publication of any of the controller's properties does not redraw the page.
    let authentication: WeBeepAuthenticationController
    let open: (ShellRoute) -> Void
    /// Opens the «Da link Webex» sheet (⌘N); `nil` where the shell offers none.
    var addLesson: (() -> Void)?
    var source: HomeSource?
    /// Gets the selected file for the menus and hands back their commands; `nil` in snapshots.
    var router: ShellRouter? = nil
    @Environment(\.openLecture) private var openLecture

    /// The live controllers, or in a debug build the harness's sample (`HomeSample.active`, set
    /// only by `--shell-preview`, so the real app never has one).
    private var resolvedSource: HomeSource {
        if let source { return source }
#if DEBUG
        if let sample = HomeSample.active { return sample.source }
#endif
        return HomeLive.source(authentication, openLecture: openLecture)
    }

    var body: some View {
        HomeContent(authentication: authentication, recordings: authentication.recordings, watchProgress: authentication.recordings.watchProgress,
                    open: open, addLesson: addLesson, source: resolvedSource, usesLiveSource: usesLiveSource, router: router)
            .environment(\.courseArtworkCache, authentication.courseArtwork)
    }

    private var usesLiveSource: Bool {
        guard source == nil else { return false }
#if DEBUG
        return HomeSample.active == nil
#else
        return true
#endif
    }
}

/// The controllers mapped onto `HomeCourseInput`s. Reads only memory.
@MainActor enum HomeLive {
    static func source(_ authentication: WeBeepAuthenticationController,
                       openLecture: (@MainActor (RecmanRecording, Int64?) -> Void)? = nil) -> HomeSource {
        let recordings = authentication.recordings
        return HomeSource(
            courses: { courses(authentication) },
            toResolve: { ShellLiveState.pendingChoices(authentication) },
            setDone: { lesson, done, onSave in
                guard let recording = lesson.recording else { return false }
                return recordings.setDone(recording, done, onSave: onSave)
            },
            entry: { lesson in lesson.recording.flatMap { recordings.committedEntry(of: $0) } },
            restore: { lesson, prior in
                guard let recording = lesson.recording else { return false }
                return await recordings.restoreDone(recording, to: prior)
            },
            signInPolimi: { recordings.signIn() },
            canAddLesson: { recordings.canAddManualLesson },
            scope: {
                guard recordings.isEnabled, recordings.canEditProgress, let owner = recordings.manualLessonOwner else { return nil }
                return HomeMarkCoordinator.Scope(account: owner, site: authentication.selectedSite.id, progressIdentity: recordings.progressIdentity)
            },
            play: { lesson in
                if case .needsSignIn = recordings.access { recordings.signIn(); return }
                guard recordings.access == .ready, let recording = lesson.recording else { return }
                if let openLecture { openLecture(recording, lesson.courseID) }
                else { recordings.play(recording, courseID: lesson.courseID) }
            },
            hint: { lesson, hovering in
                guard recordings.access == .ready else { return }
                recordings.lectureHovered(hovering ? lesson.recording : nil, hovering: hovering)
            },
            toggleWatchlist: { lesson in
                guard let recording = lesson.recording else { return }
                let name = authentication.courses.first { $0.id == lesson.courseID }.map(RecordingsPresentation.courseName) ?? ""
                recordings.toggleWatchlist(recording, courseName: name)
            })
    }

    /// One course's lessons for Home, from its archive and linked recordings together. Pure over
    /// its inputs so the mapping (numbering, the checkbox's `known` and `canEdit`) is tested.
    static func lessons(courseID: Int64, recordings list: [RecmanRecording], values: RecordingsPresentation.WatchValues,
                        isNew: (RecmanRecording) -> Bool, study: RecordingsStudyState, manual: ManualWebexLessons) -> [HomeLesson] {
        let numbers = RecmanPresentation.numbers(list)
        return list.map { recording in
            let row = values.row(for: recording)
            return HomeLesson(
                id: RecordingsStudyState.identity(recording), courseID: courseID, number: numbers[recording.id],
                title: RecmanPresentation.title(recording), date: recording.recordedAt,
                minutes: RecmanPresentation.minutes(recording.duration), fraction: row.fraction, isDone: row.completed,
                isNew: isNew(recording), canEdit: row.checkboxEnabled,
                inWatchlist: LectureWatchlistPolicy.contains(recording, study: study, manual: manual), recording: recording, known: row.known)
        }
    }

    /// Why a course's archive list is not here: still on its way, or it failed. Earlier results stay
    /// in a listing after a failure (`RecordingsListing`), so a missing list with a problem, or a
    /// session that needs sign-in (nothing will arrive), is a failure; anything else is loading.
    static func pendingState(listing: RecordingsListing?, access: RecordingsAccess) -> HomeLessonsState {
        if let listing, listing.isLoading { return .loading }
        if listing?.problem != nil { return .failed }
        if case .needsSignIn = access { return .failed }
        return .loading
    }

    /// The files of a course Home may list among the recent ones: nothing excluded, hidden or waiting
    /// for a choice. A course not listed yet has none. Kept beside the engine's `recentFiles`, and the
    /// two are held to one example (#918).
    static func recentFiles(courseID: Int64, listing: [CourseMaterialsFile]?, pendingIDs: Set<String>, scope: UUID) -> [HomeFile] {
        (listing ?? []).filter { !$0.isExcluded && !$0.isHiddenLocal && !pendingIDs.contains($0.id) }.map {
            HomeFile(id: "\(courseID)/\($0.id)", name: $0.name, courseID: courseID, when: $0.modified,
                     isNew: false, folder: ($0.path as NSString).deletingLastPathComponent, material: $0, materialScope: scope)
        }
    }

    /// What the last sync added to a course. The sync summary names the file and the course, not a
    /// folder or a time of its own: every new file carries the sync's completion time. Once the
    /// course is listed, a file excluded or gone since is left out.
    static func newFiles(courseID: Int64, items: [SyncedItem], at: Date, listing: [CourseMaterialsFile]?, scope: UUID) -> [HomeFile] {
        let byID = Dictionary((listing ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return items.filter { $0.kind == .added }.compactMap { item in
            let material = byID[item.id]
            if listing != nil && (material == nil || material?.isExcluded == true) { return nil }
            return HomeFile(id: "\(courseID)/\(item.id)", name: material?.name ?? item.name, courseID: courseID, when: at, isNew: true,
                            folder: material.map { ($0.path as NSString).deletingLastPathComponent }, material: material, materialScope: scope)
        }
    }

    static func courses(_ authentication: WeBeepAuthenticationController) -> [HomeCourseInput] {
        let recordings = authentication.recordings
        let links = ShellLiveState.groups(authentication).synced
        let values = RecordingsPresentation.WatchValues(recordings.watchProgress, canEdit: recordings.canEditProgress)
        let needsSignIn: Bool = { if case .needsSignIn = recordings.access { true } else { false } }()
        let added = authentication.lastSyncSummary.map { summary in
            (at: summary.completedAt, perCourse: Dictionary(summary.perCourse.map { ($0.courseID, $0.items) }, uniquingKeysWith: +))
        }
        let pendingIDs = Set(authentication.conflicts.filter { $0.status == .open }.map(\.remoteID)
                             + authentication.remoteChanges.map(\.remoteID))
        let byID = Dictionary(authentication.courses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return links.map { link in
            var input = HomeCourseInput(link: link)
            input.needsPlaySignIn = recordings.isEnabled && needsSignIn
            let cached = authentication.courseMaterialsFiles[link.id]
            input.recentFiles = recentFiles(courseID: link.id, listing: cached, pendingIDs: pendingIDs, scope: authentication.courseMaterialsIdentity)
            if let added {
                input.newFiles = newFiles(courseID: link.id, items: added.perCourse[link.id] ?? [], at: added.at,
                                          listing: cached, scope: authentication.courseMaterialsIdentity)
            }
            guard recordings.isEnabled, let course = byID[link.id] else { return input }
            let key = RecmanCourseKey(course: course)
            // The archive's lessons and the ones added by Webex link to this course (#289) are
            // one list, as in the course page: counts, the next lesson and «Da guardare» include both.
            let listing = key.flatMap { recordings.listing(for: $0) }
            let archive = listing?.recordings
            let linked = recordings.manualLessons.recordings(courseID: link.id)
            // A course with no Recman key has no archive to wait for: it stays `.loaded` (empty).
            if key != nil, archive == nil {
                input.lessonsState = pendingState(listing: listing, access: recordings.access)
                input.summary = key.flatMap { authentication.watchSummaries[$0] }
            }
            guard archive != nil || !linked.isEmpty else { return input }
            input.lessons = lessons(courseID: link.id, recordings: (archive ?? []) + linked, values: values,
                                    isNew: recordings.isNew, study: recordings.study, manual: recordings.manualLessons)
            return input
        }
    }
}

enum HomePlayPolicy: Equatable {
    case play, signIn, disabled

    static func make(_ access: RecordingsAccess) -> Self {
        switch access {
        case .ready: .play
        case .needsSignIn: .signIn
        case .off, .signingIn: .disabled
        }
    }

    var label: String { self == .signIn ? tr("Accedi con Polimi per riprodurre", "Sign in with Polimi to play") : tr("Riproduci", "Play") }
}

/// Everything Home reads from the controllers while it draws, as values. `HomeObserver` publishes a
/// new one only when it differs, so a publication that changes none of these (most of the
/// controller's 57 properties, a playback tick, an unrelated listing) never redraws Home.
/// Anything the page body or its modifiers read from a controller must be here: the page redraws
/// only when this changes (or its own state does).
struct HomeObservedState: Equatable {
    let groups: ShellLiveState.GroupInputs
    /// Bumped by the observer when a listing, the study state, the manual lessons, the recordings
    /// switch, the access or the materials listings change: values too large to compare each time.
    let revision: Int
    let pending: Int
    let pendingIDs: Set<String>
    let summaries: [RecmanCourseKey: CourseWatchSummary]
    let recordingsEnabled: Bool
    let canEditProgress: Bool
    let access: RecordingsAccess
    let scope: HomeMarkCoordinator.Scope?
    // The quiet rows above the cards and the refresh button.
    let accountState: AccountState
    let isLoadingCourses: Bool
    let isSyncActive: Bool
    let courseLoadError: BilingualText?
    let authenticationFeedback: BilingualText?
    let freshness: CourseListFreshness
    let hasStoredCredential: Bool
    let dataSaverPause: DataSaverPause?
    let interruptedMove: Bool
    // Files and their undo banner.
    let materialsIdentity: UUID
    let undoDepth: Int
    let latestUndo: CourseMaterialsUndo?
    let materialsReady: Bool
    let materialsBusy: Bool
    let syncedAt: Date?
    let enabledCourses: Set<Int64>
    var folderMessage: BilingualText?
}

/// Publishes `HomeObservedState` only when it changes. It subscribes to the controllers' own
/// change notifications, but reads after the change (never inside the `willSet`-time callback) and
/// coalesces a burst of publications into one comparison, so Home redraws at most once per
/// distinct state instead of once per published property.
@MainActor final class HomeObserver: ObservableObject {
    @Published private(set) var state: HomeObservedState
    private let read: (Int) -> HomeObservedState
    private let schedule: (@escaping @MainActor () -> Void) -> Void
    private var revision = 0
    private var refreshScheduled = false
    private var subscriptions: [AnyCancellable] = []
    /// How many times a refresh compared the state, for tests.
    private(set) var comparisons = 0

    /// `changes` fire on any publication that might alter the state; `bumps` additionally mean data
    /// that is not part of the compared state changed, so `revision` moves. `schedule` defers the
    /// read to after the change (a test runs it by hand).
    init(changes: [AnyPublisher<Void, Never>], bumps: [AnyPublisher<Void, Never>],
         read: @escaping (Int) -> HomeObservedState,
         schedule: @escaping (@escaping @MainActor () -> Void) -> Void = { work in Task { @MainActor in work() } }) {
        self.read = read
        self.schedule = schedule
        state = read(0)
        for publisher in changes { subscriptions.append(publisher.sink { [weak self] in self?.request() }) }
        for publisher in bumps {
            subscriptions.append(publisher.sink { [weak self] in
                guard let self else { return }
                revision &+= 1
                request()
            })
        }
    }

    private func request() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        schedule { [weak self] in self?.refresh() }
    }

    func refresh() {
        refreshScheduled = false
        comparisons += 1
        let next = read(revision)
        if next != state { state = next }
    }

    static func live(authentication: WeBeepAuthenticationController, recordings: RecordingsController, source: HomeSource) -> HomeObserver {
        func void<P: Publisher>(_ publisher: P, dropFirst: Bool = false) -> AnyPublisher<Void, Never> where P.Failure == Never {
            // `@Published` projections emit their current value on subscription: not a change.
            (dropFirst ? publisher.dropFirst().map { _ in () }.eraseToAnyPublisher() : publisher.map { _ in () }.eraseToAnyPublisher())
        }
        return HomeObserver(
            changes: [void(authentication.objectWillChange), void(recordings.objectWillChange)],
            bumps: [void(authentication.$courseMaterialsFiles, dropFirst: true), void(recordings.$listings, dropFirst: true),
                    void(recordings.$study, dropFirst: true), void(recordings.$storedManualLessons, dropFirst: true),
                    void(recordings.$isEnabled, dropFirst: true), void(recordings.$access, dropFirst: true)],
            read: { revision in
                HomeObservedState(
                    groups: ShellLiveState.groupInputs(authentication), revision: revision,
                    pending: source.toResolve(),
                    pendingIDs: Set(authentication.conflicts.filter { $0.status == .open }.map(\.remoteID) + authentication.remoteChanges.map(\.remoteID)),
                    summaries: authentication.watchSummaries, recordingsEnabled: recordings.isEnabled,
                    canEditProgress: recordings.canEditProgress, access: recordings.access, scope: source.scope(),
                    accountState: authentication.accountState, isLoadingCourses: authentication.isLoadingCourses,
                    isSyncActive: authentication.isSyncActive, courseLoadError: authentication.courseLoadError,
                    authenticationFeedback: authentication.authenticationFeedback, freshness: authentication.courseListFreshness,
                    hasStoredCredential: authentication.hasStoredCredential, dataSaverPause: authentication.visibleDataSaverPause,
                    interruptedMove: authentication.recoveryBlocked && authentication.hasPendingModuleMoves,
                    materialsIdentity: authentication.courseMaterialsIdentity, undoDepth: authentication.materialsUndoDepth,
                    latestUndo: authentication.latestMaterialsUndo, materialsReady: authentication.canLoadCourseMaterials, materialsBusy: authentication.courseMaterialsBusy,
                    syncedAt: authentication.lastSyncSummary?.completedAt, enabledCourses: authentication.enabledCourseIDs,
                    folderMessage: authentication.rootMessage)
            })
    }
}

/// The folders a file of a course can move to, derived from the course's whole listing, kept for
/// one (identity, course, listing revision). Scoped to a single identity: a different one (account
/// or root change) drops everything, so a destination never crosses accounts, and a newer listing
/// revision replaces the course's entry. The derivation runs only when a menu opens.
@MainActor final class HomeMoveDestinationCache {
    private var identity: UUID?
    private var entries: [Int64: (revision: Int, folders: [String])] = [:]
    /// How many times the derivation ran, for tests.
    private(set) var derivations = 0

    /// Every folder holding a visible file, sorted; the file's own folder is removed by the caller.
    func folders(identity: UUID, courseID: Int64, revision: Int, files: () -> [CourseMaterialsFile]) -> [String] {
        if self.identity != identity { self.identity = identity; entries = [:] }
        if let entry = entries[courseID], entry.revision == revision { return entry.folders }
        derivations += 1
        let folders = Set(files().filter { !$0.isExcluded }.map { ($0.path as NSString).deletingLastPathComponent }).sorted()
        entries[courseID] = (revision, folders)
        return folders
    }
}

private struct HomeContent: View {
    // Deliberately not `@ObservedObject`: the controllers publish dozens of properties and Home
    // reads a handful. `observer` redraws the page only when what it draws changes.
    let authentication: WeBeepAuthenticationController
    let recordings: RecordingsController
    @StateObject private var observer: HomeObserver
    private var observed: HomeObservedState { observer.state }
    private var playPolicy: HomePlayPolicy {
        if !usesLiveSource { return layoutContext.recordingsOff ? .disabled : .play }
        return HomePlayPolicy.make(observed.access)
    }
    /// Folders a file can move to, kept per (identity, course, listing revision) so opening a menu
    /// does not walk the course's files again (`HomeMoveDestinationCache`).
    @State private var destinations = HomeMoveDestinationCache()
    /// Observed on its own: a tick or a saved mark redraws Home through it, not through the
    /// controller (which would redraw on every playback publication).
    @ObservedObject var watchProgress: RecordingsWatchProgressModel
    let open: (ShellRoute) -> Void
    let addLesson: (() -> Void)?
    let source: HomeSource
    let usesLiveSource: Bool
    let router: ShellRouter?
    @StateObject private var marks: HomeMarkCoordinator
    /// The chosen disposition of the course pane (Vista › «Disposizione dei corsi»). Empty until
    /// the user chooses: everyone keeps today's Home (`HomeLayout.standard`).
    @AppStorage(HomeLayout.storageKey) private var storedLayout = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ShellSearchQuery private var query
    @State private var lessonPresentation = LessonCompletionPresentation<HomeLessonRow>()
    @StateObject private var fileActions = CourseMaterialsActions()
    @State private var selectedFileID: String?
    /// Names this list to the router, which lets only the last publisher clear.
    @State private var filesOwner = UUID()
    @State private var showsFileUndo = false
    @State private var fileUndoID = UUID()
    @State private var renamingFile: HomeFile?
    @State private var newFileName = ""
    @FocusState private var renameFocused: Bool
    @State private var renameProblem: CourseMaterialsFailure?
    /// The last file action's failure; the next action or another account or folder replaces it (#918 A11-F01).
    @State private var fileProblem: CourseMaterialsFailure?
    @State private var confirmsFileExtension = false
    @State private var showAbandonConfirmation = false
    @State private var dismissedMarkID: UUID?
    private struct MaterialsReadKey: Hashable {
        let identity: UUID
        let syncedAt: Date?
        let courses: Set<Int64>
        let ready: Bool
    }
    private struct Inputs: Equatable {
        let materialsIdentity: UUID
        let scope: HomeMarkCoordinator.Scope?
        let groups: ShellLiveState.GroupInputs
        let revision: Int
        /// Which files wait on a choice: the lists hide them, and a count alone would miss a swap.
        let pendingIDs: Set<String>
        let progress: Int
        let live: [String: Double]
        let canEdit: Bool
        let pending: Int
        let language: String
        let query: String
        // Only Week changes the right-hand lesson list. The other layouts share the same model.
        let showsWeek: Bool
        /// The saved counts shown while a list is not loaded; a change redraws the cards.
        let summaries: [RecmanCourseKey: CourseWatchSummary]
    }
    private struct Presentation {
        let model: HomeModel
        // Keep only the lesson inputs needed by the alternative layouts, not the file listings.
        let lessonsByCourse: [Int64: [HomeLesson]]
    }
    @State private var presentation = DerivedValueCache<Inputs, Presentation>()
    private var layout: HomeLayout {
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--home-layout=") }) { return HomeLayout.current }
#endif
        return HomeLayout.resolve(storedLayout)
    }

    private var layoutContext: HomeLayoutContext {
#if DEBUG
        if HomeSample.active != nil { return HomeLayoutContext(now: PreviewClock.now, calendar: PreviewClock.calendar, recordingsOff: HomeSample.active?.recordingsOff == true) }
#endif
        return HomeLayoutContext(now: PreviewClock.now, calendar: PreviewClock.calendar, recordingsOff: !observed.recordingsEnabled)
    }

    /// The courses as the new layouts read them: the cards of `model` with their lessons.
    private func layoutCourses(_ model: HomeModel, _ lessonsByCourse: [Int64: [HomeLesson]], calendar: Calendar) -> [HomeLayoutCourse] {
        model.cards.map { HomeLayoutCourse(card: $0, lessons: lessonsByCourse[$0.id] ?? [], calendar: calendar) }
    }

    private func makeModel() -> Presentation {
        let signpost = PerformanceTrace.shared.begin("home.makeModel", category: .ui)
        defer { PerformanceTrace.shared.end("home.makeModel", category: .ui, state: signpost) }
        let inputs = source.courses()
        let lessonsByCourse = Dictionary(inputs.map { ($0.link.id, $0.lessons) }, uniquingKeysWith: { first, _ in first })
        let base = HomeModel.make(courses: inputs, toResolve: source.toResolve(), query: query)
        // Settimana shows some lessons in its grid: «Da recuperare» leaves them out.
        guard layout == .settimana else { return Presentation(model: base, lessonsByCourse: lessonsByCourse) }
        let context = layoutContext
        let featured = HomeWeekPlan.make(courses: layoutCourses(base, lessonsByCourse, calendar: context.calendar), context: context).featured
        let model = featured.isEmpty ? base : HomeModel.make(courses: inputs, toResolve: source.toResolve(), query: query, excluding: featured)
        return Presentation(model: model, lessonsByCourse: lessonsByCourse)
    }

    private var pagePresentation: Presentation {
#if DEBUG
        if HomeSample.active != nil { return makeModel() }
#endif
        let state = observed
        return presentation.value(for: .init(materialsIdentity: state.materialsIdentity, scope: state.scope,
            groups: state.groups, revision: state.revision, pendingIDs: state.pendingIDs,
            progress: watchProgress.stateRevision, live: watchProgress.live, canEdit: state.canEditProgress,
            pending: state.pending, language: BeepbarStyle.locale.identifier, query: query, showsWeek: layout == .settimana,
            summaries: state.summaries)) { _ in makeModel() }
    }

    init(authentication: WeBeepAuthenticationController, recordings: RecordingsController, watchProgress: RecordingsWatchProgressModel,
         open: @escaping (ShellRoute) -> Void, addLesson: (() -> Void)?, source: HomeSource, usesLiveSource: Bool, router: ShellRouter?) {
        self.authentication = authentication
        self.recordings = recordings
        self.watchProgress = watchProgress
        self.open = open
        self.addLesson = addLesson
        self.source = source
        self.usesLiveSource = usesLiveSource
        _observer = StateObject(wrappedValue: HomeObserver.live(authentication: authentication, recordings: recordings, source: source))
        _marks = StateObject(wrappedValue: HomeMarkCoordinator(setDone: source.setDone, entry: source.entry, restore: source.restore, scope: source.scope))
        self.router = router
    }

    var body: some View {
        let presentation = pagePresentation
        let model = presentation.model
        let courses = coursesPane(presentation)
        let files = filesPane(model)
        let lessons = HomeScreen.showsLessonsPane(recordingsEnabled: observed.recordingsEnabled) ? lessonsPane(model) : nil
        return GeometryReader { proxy in
            let gap = ComponentMetrics.homeGap
            let columns = layout.columns
            let left = (proxy.size.width - gap) * columns.left / (columns.left + columns.right)
            HStack(alignment: .top, spacing: gap) {
                courses.frame(width: left)
                    .motionAnimation(BeepbarStyle.Motion.ease(0.28), value: layout == .colonna)
                    .modifier(EntranceModifier(delay: 0))
                // `.hright`: two rows, 1.2fr over 1fr.
                let rows = ComponentMetrics.homeRows
                let top = (proxy.size.height - gap) * rows.top / (rows.top + rows.bottom)
                VStack(spacing: gap) {
                    // Recordings off (switch off, or a university without them): no «Da guardare»
                    // pane and no message about it; the files pane takes the whole column (#403).
                    if let lessons { lessons.frame(height: top).modifier(EntranceModifier(delay: 0.07)) }
                    files.frame(maxHeight: .infinity).modifier(EntranceModifier(delay: 0.14))
                }
            }
        }
        .overlayAlert(isPresented: $showAbandonConfirmation,
                      title: tr("Abbandonare lo spostamento del modulo?", "Abandon the module move?"),
                      message: tr("Nessun file viene spostato né eliminato: BeepBar registra dove si trova ogni file e il modulo mantiene la cartella precedente.", "No files are moved or deleted: BeepBar records where each file is and the module keeps its previous folder."),
                      confirmTitle: tr("Abbandona spostamento", "Abandon move"), destructive: true) {
            authentication.abandonPendingModuleMoves()
        }
        .onChange(of: model, initial: true) { _, value in
            lessonPresentation.update(value.lessonRows, completed: value.completedLessonIDs, reduceMotion: reduceMotion, limit: HomeModel.lessonLimit)
        }
        .onDisappear {
            lessonPresentation.cancel(); fileActions.disappear(); fileProblem = nil
            router?.clearPageFiles(owner: filesOwner)
        }
        // The menus and ⌘ keys on the selected file (#918 A12-F01/F02).
        .onChange(of: ShellPageFiles(selection: menuSelection(selectedFile(model)), isRenaming: renamingFile != nil), initial: true) { _, value in
            router?.showPageFiles(value, owner: filesOwner)
        }
        .onReceive(router?.fileCommands.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { event in
            guard let file = selectedFile(pagePresentation.model), event.applies(toSelected: file.id),
                  let action = CourseMaterialsAction.of(event.command) else { return }
            performFile(action, file)
        }
        .onChange(of: observed.materialsIdentity) { fileActions.invalidate(); renamingFile = nil; showsFileUndo = false; selectedFileID = nil; fileProblem = nil }
        .onChange(of: observed.undoDepth) { old, new in
            showsFileUndo = new > old
            fileUndoID = UUID()
        }
        .quickLookPreview($fileActions.previewURL)
        .overlayAlert(isPresented: $confirmsFileExtension,
                      title: tr("Vuoi cambiare l’estensione del file?", "Change the file extension?"),
                      message: tr("Il file potrebbe aprirsi con un’app diversa o non aprirsi più.", "The file may open in a different app or stop opening."),
                      confirmTitle: tr("Cambia estensione", "Change extension")) { renameFile(confirmed: true) }
        .task(id: MaterialsReadKey(identity: observed.materialsIdentity, syncedAt: observed.syncedAt, courses: observed.enabledCourses, ready: observed.materialsReady)) {
#if DEBUG
            guard HomeSample.active == nil else { return }
#endif
            // On-demand, cancellable local reads, published once and skipped when nothing changed
            // since the last complete read; known content is already visible. No timer.
            await authentication.refreshHomeCourseMaterials()
        }
        .onAppear {
            guard usesLiveSource else { return }
            // Saved counts for the cards while the lists load: one settings read, no network.
            authentication.seedWatchSummariesIfNeeded()
            recordings.pageAppeared()
            refreshLessons()
        }
        .onDisappear { if usesLiveSource { recordings.pageDisappeared() } }
        .onChange(of: lessonKeys) { refreshLessons() }
        .onChange(of: observed.recordingsEnabled) { refreshLessons() }
        .onChange(of: observed.access) { refreshLessons() }
        .onChange(of: observed.scope) { marks.scopeChanged(); refreshLessons() }
        .padding(.leading, ComponentMetrics.contentPadding.leading).padding(.trailing, ComponentMetrics.contentPadding.trailing).padding(.bottom, ComponentMetrics.contentPadding.bottom)  // `.content { padding: 8px 16px 16px 8px }`
        .overlay(alignment: .bottom) {
            // Each mark gets a fresh presentation lifetime, even for the same lesson.
            if showsFileUndo, let record = authentication.latestMaterialsUndo {
                UndoBanner(text: record.message.text, wraps: true) { undoFile(record) }
                    .id(fileUndoID).padding(.bottom, ComponentMetrics.homeGap * 2)
                    .disabled(authentication.courseMaterialsBusy)
            } else if let mark = marks.bannerMark, mark.id != dismissedMarkID {
                UndoBanner(text: marks.undoFailed ? HomeMarkCoordinator.failureText(mark) : HomeMarkCoordinator.bannerText(mark)) { undo() }
                    .id(mark.id)
                    .padding(.bottom, ComponentMetrics.homeGap * 2)
            }
        }
#if DEBUG
        .task {
            // The AppMarked board: NAML's lesson in progress marked as done, banner showing.
            guard let sample = HomeSample.active, sample.marksOnAppear, marks.last == nil,
                  let lesson = source.courses().first(where: { $0.link.id == sample.autoMarkCourse })?.lessons.first(where: { $0.fraction > 0 && !$0.isDone })
            else { return }
            marks.mark(lesson)
        }
#endif
        // ⌘Z takes back the last «In aula». A hidden button, present only while there is
        // something to undo, so ⌘Z is left to the text fields and the rest of the window otherwise.
        .background {
            if showsFileUndo, let record = authentication.latestMaterialsUndo {
                Button("") { undoFile(record) }.keyboardShortcut("z", modifiers: .command).opacity(0).accessibilityHidden(true)
            } else if marks.canUndo {
                Button("") { undo() }.keyboardShortcut("z", modifiers: .command).opacity(0).accessibilityHidden(true)
            }
        }
    }

    /// Hide the toast immediately for both Undo entry points; the coordinator still owns
    /// the asynchronous restore and its account checks. Hiding never changes study data.
    private func undo() {
        dismissedMarkID = marks.last?.id
        Task { await marks.undo() }
    }

    private var lessonKeys: [RecmanCourseKey] {
        RecmanSidebarMemo.shared.sidebar(.init(courses: authentication.courses, enabledIDs: authentication.enabledCourseIDs)).keys
    }

    private func refreshLessons() {
        guard usesLiveSource else { return }
        recordings.refresh(lessonKeys, selected: nil)
    }


    // MARK: I tuoi corsi

    private func coursesPane(_ presentation: Presentation) -> some View {
        let model = presentation.model
        let context = layoutContext
        let courses = layout == .colonna ? [] : layoutCourses(model, presentation.lessonsByCourse, calendar: context.calendar)
        let note = layout == .settimana
            ? HomeLayoutMath.weekRange(monday: HomeLayoutMath.monday(of: context.now, context.calendar), calendar: context.calendar)
            : layout == .semestre ? HomeSemesterPlan.make(courses: courses, context: context).subtitle : layout.paneNote(model)
        return pane {
            ComponentPaneHeader(title: layout.paneTitle, note: note) {
                HStack(spacing: 0) {
                    StudyTimerHomeButton(model: authentication.studyTimer)
                    IconButton(systemImage: "arrow.clockwise", label: tr("Aggiorna corsi", "Refresh courses")) { authentication.loadCourses() }
                        .disabled(authentication.accountState != .connected || authentication.isLoadingCourses || authentication.isSyncActive)
                    layoutPicker
                }
            }
            if let failure = marks.saveFailure { RecordingsBanner(text: failure.text) }
            if let fileProblem { RecordingsBanner(text: fileProblem.message) }
            // Keep the header and pane alive. Only the chosen course content gets a new identity.
            ZStack(alignment: .top) {
                Group {
                    if layout == .colonna {
                        courseCards(model)
                    } else {
                        HomeLayoutBody(layout: layout, courses: courses, context: context,
                                       actions: HomeLayoutActions(marks: marks, play: source.play, hint: source.hint, signIn: source.signInPolimi, policy: playPolicy, open: { open($0.route) }))
                    }
                }
                .id(layout)
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .opacity))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .motionAnimation(BeepbarStyle.Motion.ease(0.28), value: layout)
        }
    }

    private var layoutPicker: some View {
        HomeLayoutPicker(selection: Binding(get: { layout }, set: { choice in
            guard layout != choice else { return }
            storedLayout = choice.rawValue
        }))
    }

    private func courseCards(_ model: HomeModel) -> some View {
        let attention = attention
        return GeometryReader { proxy in
            let reserved = CGFloat(attention.count) * (ComponentMetrics.calm.height + ComponentMetrics.homeCardGap)
            let cardHeight = HomeCardLayout.height(available: proxy.size.height, reserved: reserved, count: model.cards.count)
            ScrollView {
                LazyVStack(spacing: ComponentMetrics.homeCardGap) {
                    ForEach(attention, id: \.title) { row in
                        ComponentCalmRow(title: row.title, detail: row.detail, actionTitle: row.action, action: row.perform)
                            .padding(.horizontal, -4)  // `.scroll > .calm` sits in the 8 pt padding, the cards in 12
                    }
                    if model.cards.isEmpty {
                        emptyNote(authentication.accountState == .connected
                                  ? tr("Nessun corso sincronizzato. Scegli quali sincronizzare dai corsi «Non sincronizzati» nella barra laterale.", "No synced courses. Choose which to sync from «Not synced» in the sidebar.")
                                  : authentication.selectedSite.platformName == "WeBeep" ? tr("Accedi a WeBeep per vedere i tuoi corsi.", "Sign in to WeBeep to see your courses.")
                                    : tr("Accedi a \(authentication.selectedSite.platformName) per vedere i tuoi corsi.", "Sign in to \(authentication.selectedSite.platformName) to see your courses."))
                    }
                    // `.pcards > .pcard { animation: bb-in .34s }`, 35 ms apart after `--k0: 30ms`;
                    // the histogram wipe and pie fill follow 120 ms after their card.
                    ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in
                        let delay = 0.11 + Double(min(index, 5)) * 0.035
                        HomeCardView(card: card, marks: marks, height: cardHeight, entranceDelay: delay + 0.12,
                                     play: source.play, signIn: source.signInPolimi, policy: playPolicy, open: { open($0.route) })
                            .modifier(EntranceModifier(delay: delay, duration: 0.34))
                    }
                }.padding(.horizontal, 12).padding(.bottom, 12)  // `.scroll` 8 + `.hcards` 4
            }
        }
    }

    /// Retained account, freshness and interrupted-move actions live directly in the new Home.
    private var attention: [(title: String, detail: String, action: String, perform: () -> Void)] {
        var rows: [(String, String, String, () -> Void)] = []
        if let error = authentication.courseLoadError {
            rows.append((tr("Elenco corsi non aggiornato", "Course list not refreshed"), error.text, tr("Riprova", "Retry"), { authentication.loadCourses() }))
        }
        if let message = authentication.rootMessage {
            let title = authentication.rootPrompt?.title.text ?? tr("Cartella dei materiali", "Materials folder")
            rows.append((title, message.text, tr("Mostra", "Show"), { authentication.openFolderPrompt() }))
        }
        if let feedback = authentication.authenticationFeedback {
            rows.append((tr("Accesso", "Sign-in"), feedback.text, tr("Account", "Account"), { open(.settings(.account)) }))
        }
        if case .saved(let at) = authentication.courseListFreshness, !authentication.courses.isEmpty {
            rows.append((tr("Elenco salvato", "Saved course list"), at.formatted(date: .abbreviated, time: .shortened), tr("Aggiorna", "Refresh"), { authentication.loadCourses() }))
        }
        if authentication.accountState != .connected, !authentication.courses.isEmpty || authentication.hasStoredCredential == false {
            rows.append((tr("Non hai effettuato l'accesso", "You are signed out"), tr("accedi per sincronizzare", "sign in to sync"), tr("Accedi", "Sign in"), { authentication.startLogin() }))
        }
        if let pause = authentication.visibleDataSaverPause {
            rows.append((pause.title, pause.detail, "", { open(.settings(.sync)) }))
        }
        if authentication.recoveryBlocked && authentication.hasPendingModuleMoves {
            rows.append((tr("Spostamento interrotto", "Move interrupted"), tr("lo spostamento è in sospeso", "the move is pending"), tr("Gestisci", "Manage"), { showAbandonConfirmation = true }))
        }
        return rows
    }

    // MARK: Da guardare

    private func lessonsPane(_ model: HomeModel) -> some View {
        pane {
            ComponentPaneHeader(title: layout == .settimana ? tr("Da recuperare", "To catch up") : tr("Da guardare", "To watch"),
                                note: layout == .settimana ? tr("prima della settimana scorsa", "before last week") : tr("dalla più recente", "newest first")) {
                if let addLesson, source.canAddLesson() {
                    ComponentButton(title: tr("Da link Webex", "From Webex link"), systemImage: "plus", action: addLesson)
                }
            }
            if usesLiveSource && (observed.access == .signingIn || playPolicy == .signIn) {
                RecordingsBanner(text: tr("Accedi con Polimi per riprodurre e aggiornare le lezioni.", "Sign in with Polimi to play and refresh lessons."),
                                 systemImage: "person.badge.key", tint: .secondary) {
                    if observed.access == .signingIn { ComponentSpinner() }
                    else { Button(tr("Accedi con Polimi", "Sign in with Polimi")) { source.signInPolimi() } }
                }
            }
            ScrollView {
                HomeLessonEntries(presentation: lessonPresentation) { entries in
                    VStack(spacing: 0) {
                        if model.lessonRows.isEmpty {
                            emptyNote(model.lessonsEmptyNote(isWeek: layout == .settimana))
                        }
                        // `.home .scroll > :nth-child(n) { animation: bb-in .3s; delay 25 ms per child }`
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            let row = entry.row
                            let visual = row.rowModel.completionVisual(entry.completing)
                            LessonRow(model: visual, isInWatchlist: row.lesson.inWatchlist,
                                      isCompleting: entry.completing, completionOrder: entry.order,
                                      playEnabled: playPolicy != .disabled, playLabel: playPolicy == .signIn ? "\(playPolicy.label) · \(row.lesson.title)" : playPolicy.label,
                                      play: { source.play(row.lesson) },
                                      toggleDone: { showsFileUndo = false; marks.mark(row.lesson) },
                                      toggleWatchlist: { source.toggleWatchlist(row.lesson) })
                                .onTapGesture(count: 2) { if playPolicy != .disabled { source.play(row.lesson) } }
                                .onHover { if playPolicy == .play { source.hint(row.lesson, $0) } }
                                .modifier(LessonCompletionFrame(completing: entry.completing, closed: entry.closed))
                                .pageEntrance(index: index, base: 0.18)
                                .transition(.opacity)
                        }
                        if model.moreLessons > 0 {
                            ComponentGroupHeader(title: model.moreLessonsNote, note: "", compact: true)
                                .overlay(alignment: .trailing) {
                                    ComponentLink(title: tr("Watchlist ›", "Watchlist ›")) { open(HomeTarget.watchlist.route) }.padding(.trailing, 8)
                                }
                        }
                    }.padding(.horizontal, 8).padding(.bottom, 8)
                    // A restored lesson re-enters with the handoff’s .45 s row-back.
                    .motionAnimation(reduceMotion ? nil : BeepbarStyle.Motion.ease(0.45), value: entries.map(\.id))
                }
            }
        }
    }

    // MARK: Nuovi materiali

    private func filesPane(_ model: HomeModel) -> some View {
        pane {
            ComponentPaneHeader(title: model.newFilesTotal == 0 ? tr("Materiali recenti", "Recent materials") : tr("Nuovi materiali", "New materials"), note: filesNote(model)) {
                if let target = model.filesLinkTarget {
                    ComponentLink(title: tr("Tutte le novità ›", "All updates ›")) { open(target.route) }
                }
            }
            ScrollView {
                VStack(spacing: 0) {
                    if model.toResolve > 0 {
                        ComponentCalmRow(title: tr("\(model.toResolve) file da risolvere", englishCount(model.toResolve, "file to resolve", "files to resolve")),
                                         detail: tr("· scegli cosa tenere", "· choose what to keep"), dot: BeepbarStyle.Tokens.warn.color) { open(HomeTarget.toResolve.route) }
                            .padding(.bottom, 6)
                            .pageEntrance()
                    }
                    if model.fileRows.isEmpty && model.toResolve == 0 {
                        emptyNote(model.isSearching ? tr("Nessun risultato.", "No results.")
                                  : model.newFilesTotal == 0 ? tr("Nessun materiale disponibile.", "No materials available.")
                                  : tr("Nessun file nuovo dall'ultima sincronizzazione.", "No new files since the last sync."))
                    }
                    ForEach(Array(model.fileRows.enumerated()), id: \.element.file.id) { index, entry in
                        fileRow(entry.file, link: entry.link)
                            .pageEntrance(index: index + (model.toResolve > 0 ? 1 : 0), base: 0.25)
                    }
                    if !model.otherFileRows.isEmpty {
                        ComponentGroupHeader(title: tr("Altri file recenti", "Other recent files"), note: "", compact: true)
                        ForEach(model.otherFileRows, id: \.file.id) { entry in
                            fileRow(entry.file, link: entry.link)
                        }
                    }
                }.padding(.horizontal, 8).padding(.bottom, 8)
            }
        }
    }

    @ViewBuilder private func fileRow(_ file: HomeFile, link: ShellCourseLink) -> some View {
        if renamingFile?.id == file.id {
            HStack(spacing: 10) {
                ComponentFileIcon(fileExtension: file.fileExtension)
                TextField(file.name, text: $newFileName).textFieldStyle(.plain)
                    .focused($renameFocused).onAppear { renameFocused = true }
                    .onSubmit { renameFile(confirmed: false) }
                    .onExitCommand { renamingFile = nil }
                ComponentButton(title: tr("Annulla", "Cancel")) { renamingFile = nil }
            }.padding(.horizontal, ComponentMetrics.row.horizontal).frame(height: ComponentMetrics.row.height)
            if let renameProblem { Text(renameProblem.message).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption)).foregroundStyle(BeepbarStyle.Tokens.bad.color) }
        } else {
            HomeFileRow(file: file, link: link, selected: selectedFileID == file.id,
                        select: { selectedFileID = file.id; fileActions.select(file.id) }, perform: { performFile($0, file) },
                        canChange: authentication.canChangeCourseFiles)
                .dropdownContextMenu { fileMenu(file) }
        }
        if selectedFileID == file.id, let problem = fileActions.problem {
            Text(problem.message).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
        }
    }

    /// Destination enumeration is lazy (opening a menu pays for it, never a row redraw) and cached
    /// per listing revision, so repeated opens of a course's menus do not re-derive it.
    private func fileMenu(_ file: HomeFile) -> [ComponentMenu.Item] {
        let source = authentication.courseMaterialsSource(courseID: file.courseID)
        let live = file.materialScope == authentication.courseMaterialsIdentity && file.material != nil
        var items: [ComponentMenu.Item] = []
        for action in [CourseMaterialsAction.preview, .open, .reveal, .rename, .move, .copyPath, .trash] {
            items.append(.init(id: action.rawValue, title: action.title, shortcut: action.shortcut,
                               destructive: action == .trash,
                               disabled: !live || authentication.courseMaterialsBusy || (action.changesSync && !authentication.canChangeCourseFiles),
                               separatorBefore: action == .rename || action == .trash,
                               action: { if action != .move { performFile(action, file) } }))
            if action == .move, let source, let material = file.material {
                let current = (material.path as NSString).deletingLastPathComponent
                let folders = destinations.folders(identity: authentication.courseMaterialsIdentity, courseID: file.courseID,
                                                   revision: authentication.courseMaterialsRevision) { source.files }.filter { $0 != current }
                items += folders.map { folder in
                    .init(id: "move:" + folder, title: folder.isEmpty ? tr("Cartella del corso", "Course folder") : folder,
                          disabled: !live || source.busy || source.mutate == nil, action: { moveFile(file, folder: folder) })
                }
            }
        }
        return items
    }

    private func selectedFile(_ model: HomeModel) -> HomeFile? {
        (model.fileRows + model.otherFileRows).first { $0.file.id == selectedFileID }?.file
    }

    private func menuSelection(_ file: HomeFile?) -> ShellMaterialsSelection? {
        guard let file, file.materialScope == authentication.courseMaterialsIdentity, let material = file.material else { return nil }
        return CourseMaterialsAction.menuSelection(material, live: true,
                                                   busy: authentication.courseMaterialsBusy || !authentication.canChangeCourseFiles)
    }

    /// Home's changes to files, with the failure shown here (#918 A11-F01).
    private func mutateFile(_ command: CourseMaterialsCommand, courseID: Int64) {
        let identity = authentication.courseMaterialsIdentity
        fileActions.mutate(command) { command in
            fileProblem = await authentication.performCourseMaterialsReportingFailure(command, identity: identity, courseID: courseID)
        }
    }

    private func moveFile(_ file: HomeFile, folder: String) {
        guard file.materialScope == authentication.courseMaterialsIdentity,
              let material = file.material, let rootPath = material.rootPath,
              let source = authentication.courseMaterialsSource(courseID: file.courseID), !source.busy,
              source.mutate != nil else { return }
        // Same destination recipe as CourseMaterialsContent: derive the course from the
        // validated listing identity, then let the owner re-check the action under its lease.
        let course = rootPath.components.dropLast(material.path.split(separator: "/").count)
        guard let destination = try? RelativePath((Array(course) + folder.split(separator: "/").map(String.init)).joined(separator: "/")) else { return }
        dismissedMarkID = marks.last?.id; showsFileUndo = false
        mutateFile(.move(material, destination), courseID: file.courseID)
    }

    /// The same point-of-action resolver and mutation owner as the course Finder; presentation
    /// never constructs a path or bypasses containment, extension confirmation, or saved Undo.
    private func performFile(_ action: CourseMaterialsAction, _ file: HomeFile) {
        guard file.materialScope == authentication.courseMaterialsIdentity,
              let material = file.material, let source = authentication.courseMaterialsSource(courseID: file.courseID) else { return }
        selectedFileID = file.id
        fileActions.select(file.id)
        if action == .rename {
            guard source.mutate != nil else { return }
            renamingFile = file; newFileName = material.name; renameProblem = nil
        } else if action == .trash {
            if !source.busy, source.mutate != nil {
                dismissedMarkID = marks.last?.id; showsFileUndo = false
                mutateFile(.trash(material), courseID: file.courseID)
            }
        } else {
            Task { @MainActor in await fileActions.perform(action, file: material, resolve: source.resolve) }
        }
    }

    private func undoFile(_ record: CourseMaterialsUndo) {
        guard !authentication.courseMaterialsBusy else { return }
        let identity = authentication.courseMaterialsIdentity
        fileActions.mutate(.undo(record)) { command in
            fileProblem = await authentication.performCourseMaterialsReportingFailure(command, identity: identity)
        }
        showsFileUndo = false
    }

    private func renameFile(confirmed: Bool) {
        guard let file = renamingFile, file.materialScope == authentication.courseMaterialsIdentity,
              let material = file.material else { return }
        switch CourseMaterialsRenameDecision.resolve(from: material.name, to: newFileName, confirmed: confirmed) {
        case .invalid(let problem): renameProblem = .local(.invalidName(problem))
        case .confirmExtension: confirmsFileExtension = true
        case .ready:
            guard let source = authentication.courseMaterialsSource(courseID: file.courseID), !source.busy, source.mutate != nil else { return }
            dismissedMarkID = marks.last?.id; showsFileUndo = false
            mutateFile(.rename(material, newFileName, extensionConfirmed: confirmed), courseID: file.courseID)
            renamingFile = nil; renameProblem = nil
        }
    }

    private func filesNote(_ model: HomeModel) -> String {
        guard model.newFilesTotal == 0 else { return model.filesNote }
        if model.isSearching && model.fileRows.isEmpty { return tr("nessun risultato", "no results") }
#if DEBUG
        if HomeSample.active != nil { return tr("niente di nuovo dalle 10:42", "nothing new since 10:42") }
#endif
        guard let date = authentication.lastSyncAt else { return tr("niente di nuovo", "nothing new") }
        let time = date.formatted(Date.FormatStyle(locale: BeepbarStyle.locale).hour().minute())
        return tr("niente di nuovo dalle \(time)", "nothing new since \(time)")
    }

    // MARK: Pieces

    private func pane<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ComponentSurface {
            VStack(spacing: 0) { content() }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .clipShape(RoundedRectangle(cornerRadius: ComponentMetrics.pane.radius))
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text).font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 12)
    }
}

/// Dates and times as Home writes them.
nonisolated enum HomeFormat {
    /// The name on a card: the full name while it fits, else the abbreviation. The mockup has a
    /// per-course short name (`short`: «NAML», «Parallel Computing») that Moodle does not give.
    static func courseTitle(_ link: ShellCourseLink) -> String {
        link.name.count <= 24 || link.abbreviation.isEmpty ? link.name : link.abbreviation
    }

    /// «ven 27 nov», in the app's language.
    static func day(_ date: Date, calendar: Calendar = PreviewClock.calendar) -> String {
        date.formatted(Date.FormatStyle(locale: BeepbarStyle.locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.abbreviated).day().month(.abbreviated))
    }

    /// «1 h 36», «45 min» (the mockup's `hm`).
    static func hm(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        return h > 0 ? "\(h) h \(m < 10 ? "0" : "")\(m)" : "\(m) min"
    }

    /// A lesson's right-hand text: its length, or what is left of one in progress.
    static func lessonMeta(_ lesson: HomeLesson) -> String {
        guard let minutes = lesson.minutes else { return "" }
        guard lesson.fraction > 0, !lesson.isDone else { return hm(minutes) }
        return tr("\(hm(Int((Double(minutes) * (1 - lesson.fraction)).rounded()))) rimasti", "\(hm(Int((Double(minutes) * (1 - lesson.fraction)).rounded()))) left")
    }

    /// «oggi 10:41», «ieri 18:20», else the day.
    static func when(_ date: Date, now: Date = PreviewClock.now, calendar: Calendar = PreviewClock.calendar) -> String {
        let time = ClockText.time(date, calendar: calendar)
        if calendar.isDate(date, inSameDayAs: now) { return tr("oggi \(time)", "today \(time)") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return tr("ieri \(time)", "yesterday \(time)") }
        return day(date)
    }
}

private struct HomeLessonEntries<Content: View>: View {
    @ObservedObject var presentation: LessonCompletionPresentation<HomeLessonRow>
    let content: ([LessonCompletionPresentation<HomeLessonRow>.Entry]) -> Content

    var body: some View { content(presentation.entries) }
}

/// One course card (`.pcard`): tile and name, the new-lessons chip, the histogram with its status
/// word and the file chip, then the next lesson with «In aula».
private struct HomeCardView: View {
    let card: HomeCard
    @ObservedObject var marks: HomeMarkCoordinator
    /// The height the pane gives the card (`HomeCardLayout`); its rows are spread over it.
    let height: CGFloat
    /// When the card's histogram wipe starts, after the card's own entrance (`bb-wipe`).
    var entranceDelay: Double = 0.15
    let play: (HomeLesson) -> Void
    let signIn: () -> Void
    let policy: HomePlayPolicy
    let open: (HomeTarget) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    /// The title row is hovered (`.pca:hover .chev`) or pressed (`.pcard:has(> .pca:active)`).
    @State private var headerHovering = false
    @State private var headerPressed = false

    var body: some View {
        let hue = CoursePalette.hues[card.link.hueIndex]
        let wash = hue.tileWash(for: scheme)
        let shape = RoundedRectangle(cornerRadius: ComponentMetrics.card.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button { open(.course(card.link.id)) } label: { header }
                .buttonStyle(HomeCardHeaderStyle(pressed: $headerPressed))
                .onHover { headerHovering = $0 }
                .help(tr("Apri il corso in BeepBar", "Open the course in BeepBar"))
                .accessibilityLabel(tr("Apri \(card.link.name) in BeepBar", "Open \(card.link.name) in BeepBar"))
            // The rows are spread over the card (`justify-content:space-between`), the gap being the least between them.
            Spacer(minLength: ComponentMetrics.card.gap)
            if card.isPending {
                // Counts (if saved) are in the header; this quiet line says they are not final.
                if card.hasLessons, let note = card.pendingNote {
                    Text(note).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: ComponentMetrics.histogram.height, alignment: .leading)
                }
            } else if card.hasLessons {
                HStack(spacing: 10) {
                    ProgressHistogram(lessons: card.histogram, hueIndex: card.link.hueIndex, entranceDelay: entranceDelay,
                                      maxBarWidth: ComponentMetrics.homeHistogramMaxBar)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(tr("\(card.doneCount) di \(card.total) lezioni fatte", "\(card.doneCount) of \(card.total) lessons done"))
                    StatusIndicator(status: card.status)
                    if card.newFiles > 0 { ComponentMaterialChips(newLessons: 0, files: card.newFiles) { open(.news) } }
                }.frame(minHeight: ComponentMetrics.histogram.height)
            } else if let name = card.lastFileName {
                HStack(spacing: 10) {
                    Text(tr("Ultimo: \(name)", "Latest: \(name)")).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption))
                        .foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                    Spacer(minLength: 0)
                    ComponentMaterialChips(newLessons: 0, files: card.newFiles) { open(.news) }
                }
            }
            Spacer(minLength: ComponentMetrics.card.gap)
            actions
        }
        .padding(ComponentMetrics.card.padding)
        .frame(height: height)
        .background {
            shape.fill((hovering ? BeepbarStyle.Tokens.fill2 : BeepbarStyle.Tokens.fill).color)
            shape.fill(LinearGradient(colors: [wash.0.color, wash.1.color], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .hairlineRing(cornerRadius: ComponentMetrics.card.radius)
        // `.pcard { transition: background-color .2s, scale .3s var(--ease) }`, `.pcard:has(> .pca:active) { scale: .985 }`
        .scaleEffect(headerPressed && !reduceMotion ? 0.97 : 1)
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
        .motionAnimation(headerPressed ? BeepbarStyle.Motion.press : BeepbarStyle.Motion.release, value: headerPressed)
    }

    private var header: some View {
        HStack(spacing: 10) {
            CourseTileIcon(abbreviation: card.link.abbreviation, hueIndex: card.link.hueIndex, courseID: card.link.id, size: ComponentMetrics.cardTile.width,
                           cornerRadius: ComponentMetrics.cardTile.radius)
            VStack(alignment: .leading, spacing: 1) {
                // `.pca .nm b/small` inherit `.mac`'s line-height 1.35: 17.55 pt and 14.85 pt lines.
                Text(HomeFormat.courseTitle(card.link)).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color).lineLimit(1)
                    .frame(height: BeepbarStyle.TypeSize.body * CSSLineHeight.body, alignment: .leading)
                Text(card.meta).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                    .frame(height: BeepbarStyle.TypeSize.caption * CSSLineHeight.body, alignment: .leading)
            }
            Spacer(minLength: 0)
            if card.newLessons > 0 { ComponentMaterialChips(newLessons: card.newLessons, files: 0) }
            HomeChevron().stroke(BeepbarStyle.Tokens.tertiary.color, style: StrokeStyle(lineWidth: 2.2 / 24 * 12, lineCap: .round, lineJoin: .round))
                .frame(width: ComponentMetrics.homeChevron, height: ComponentMetrics.homeChevron)
                // `.pca:hover .chev { translate: 2px 0 }`, `.25s var(--ease)`
                .offset(x: headerHovering && !reduceMotion ? 2 : 0)
                .motionAnimation(BeepbarStyle.Motion.hover(headerHovering), value: headerHovering)
        }
        .frame(height: ComponentMetrics.cardTile.height)
        .contentShape(Rectangle())
    }

    /// The card's last row: play and «In aula», «Tutte fatte», or the quiet «Niente di nuovo».
    @ViewBuilder private var actions: some View {
        HStack(spacing: 6) {
            if card.isPending && !(card.hasLessons && card.toWatch == 0) {
                // No «Niente di nuovo» and no play button until the real list is here.
                Spacer(minLength: 0)
            } else if !card.hasLessons {
                ComponentDoneSummary(title: card.newFiles == 0 ? tr("Niente di nuovo", "Nothing new") : card.meta, muted: true)
                Spacer(minLength: 0)
            } else if card.toWatch == 0 {
                ComponentDoneSummary(title: card.doneText)
                Spacer(minLength: 0)
            } else if let next = card.next {
                ComponentPlayButton(title: card.needsPlaySignIn ? tr("Accedi con Polimi per riprodurre", "Sign in with Polimi to play") : (card.nextTitle ?? ""),
                                    detail: card.needsPlaySignIn ? "" : (next.fraction > 0 ? "\(Int((next.fraction * 100).rounded()))%" : next.minutes.map(HomeFormat.hm) ?? ""),
                                    hueIndex: card.link.hueIndex, loginRequired: card.needsPlaySignIn) {
                    switch card.playAction {
                    case .signIn: signIn()
                    case .play(let lesson): play(lesson)
                    case nil: break
                    }
                }
                    .disabled(policy == .disabled)
                    .accessibilityLabel(policy == .signIn ? "\(policy.label) · \(next.title)" : (next.fraction > 0 ? tr("Riprendi \(next.title)", "Resume \(next.title)") : tr("Inizia \(next.title)", "Start \(next.title)")))
            }
            // The card keeps «In aula» after a mark (the prototype's `showUndo` is true only for a
            // mark made from the course panel): «Annulla» lives in the banner and on ⌘Z.
            if let target = card.markTarget, target.canEdit, card.toWatch > 0 {
                // The label is the mockup's plain «In aula» (`.mkl`); which lesson it marks is in the tooltip and the VoiceOver label.
                ComponentMarkButton { marks.mark(target) }
                    .help(tr("Seguita in aula: segna «\(target.title)» come fatta", "Attended in class: mark «\(target.title)» as done"))
                    .accessibilityLabel(tr("Seguita in aula: segna «\(target.title)» come fatta", "Attended in class: mark «\(target.title)» as done"))
            }
        }
    }
}

/// `.chev`: the mockup's `m9.5 6 6 6-6 6` in a 24 unit box (a 3 × 6 pt arrow at 12 pt).
private struct HomeChevron: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        let ox = rect.midX - 12 * s, oy = rect.midY - 12 * s
        var path = Path()
        path.move(to: CGPoint(x: ox + 9.5 * s, y: oy + 6 * s))
        path.addLine(to: CGPoint(x: ox + 15.5 * s, y: oy + 12 * s))
        path.addLine(to: CGPoint(x: ox + 9.5 * s, y: oy + 18 * s))
        return path
    }
}

/// The card's title button: plain, and it reports its pressed state so the whole card can shrink to
/// .985 (`.pcard:has(> .pca:active)`).
private struct HomeCardHeaderStyle: ButtonStyle {
    @Binding var pressed: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { _, now in pressed = now }
    }
}

/// A file of «Nuovi materiali» (`.frow` on Home): glyph, name with the course dot and
/// abbreviation under it, the «Nuovo» pill and the time.
private struct HomeFileRow: View {
    let file: HomeFile
    let link: ShellCourseLink
    var selected = false
    var select: () -> Void = {}
    var perform: (CourseMaterialsAction) -> Void = { _ in }
    var canChange = true
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        HStack(spacing: ComponentMetrics.row.gap) {
            ComponentFileIcon(fileExtension: file.fileExtension)
            VStack(alignment: .leading, spacing: 0) {
                Text(file.name).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, file.isNew ? .bold : .medium)).lineLimit(1)
                HStack(spacing: 6) {
                    Circle().fill(CoursePalette.hues[link.hueIndex].solid(for: scheme).color)
                        .frame(width: ComponentMetrics.courseDot.width, height: ComponentMetrics.courseDot.height)
                    Text(file.folder.map { "\(link.abbreviation) · \($0)" } ?? link.abbreviation).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if file.isNew { Pill(text: tr("Nuovo", "New"), style: .new) }
                Text(HomeFormat.when(file.when)).font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).monospacedDigit()
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            }
            // The actions replace the pill and time instead of painting over them (#335 bug 20).
            .opacity(hovering || selected || focused ? 0 : 1)
            .motionAnimation(BeepbarStyle.Motion.hover(hovering || selected || focused), value: hovering || selected || focused)
        }
        .foregroundStyle(BeepbarStyle.Tokens.label.color)
        .padding(.horizontal, ComponentMetrics.row.horizontal).frame(height: ComponentMetrics.row.height)
        .background((selected ? BeepbarStyle.Tokens.rowSelected : hovering ? BeepbarStyle.Tokens.rowHover : ComponentTokens.clear).color, in: RoundedRectangle(cornerRadius: ComponentMetrics.row.radius))
        .overlay(alignment: .trailing) {
            HStack(spacing: 2) {
                IconButton(systemImage: "eye", label: tr("Anteprima (Spazio)", "Quick Look (Space)")) { perform(.preview) }
                IconButton(systemImage: "pencil", label: tr("Rinomina", "Rename")) { perform(.rename) }
                    .disabled(!canChange)
                IconButton(systemImage: "trash", label: tr("Sposta nel Cestino", "Move to Trash")) { perform(.trash) }
                    .disabled(!canChange)
            }.padding(.leading, 20).padding(.trailing, 6)
                .background(LinearGradient(colors: [.clear, (selected ? BeepbarStyle.Tokens.rowSelected : BeepbarStyle.Tokens.rowHover).color], startPoint: .leading, endPoint: .trailing)
                    .allowsHitTesting(false)) // paint only: a click on the fade must reach the row
                .opacity(hovering || selected || focused ? 1 : 0)
                .offset(x: hovering || selected || focused ? 0 : 6)
                .motionAnimation(BeepbarStyle.Motion.hover(hovering || selected || focused), value: hovering || selected || focused)
                .allowsHitTesting(hovering || selected || focused)
                .disabled(file.material == nil)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { select(); perform(.preview) }
        .onTapGesture { select(); focused = true }
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(.space) { perform(.preview); return .handled }
        .onKeyPress(.return) { perform(.rename); return .handled }
        // Tab must not walk the focus out of a selected file to the sidebar's gear, where Return/Space opens Settings.
        .onKeyPress(.tab) { selected || focused ? .handled : .ignored }
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
        .motionAnimation(BeepbarStyle.Motion.selection, value: selected)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text(tr("Anteprima", "Quick Look"))) { perform(.preview) }
    }
}
