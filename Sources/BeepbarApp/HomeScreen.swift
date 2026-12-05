import BeepbarCore
import SwiftUI
import Combine

/// What Home reads and does, as closures, so the same page runs on the live controllers and on
/// the harness's sample (`HomeSample`, DEBUG) without a second view.
@MainActor struct HomeSource {
    var courses: () -> [HomeCourseInput]
    var toResolve: () -> Int
    var setDone: (HomeLesson, Bool) -> Void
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
    @ObservedObject var authentication: WeBeepAuthenticationController
    let open: (ShellRoute) -> Void
    /// Opens the «Da link Webex» sheet (⌘N); `nil` where the shell offers none.
    var addLesson: (() -> Void)?
    var source: HomeSource?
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
                    open: open, addLesson: addLesson, source: resolvedSource, usesLiveSource: usesLiveSource)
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
            setDone: { lesson, done in if let recording = lesson.recording { recordings.setDone(recording, done) } },
            entry: { lesson in lesson.recording.flatMap { recordings.committedEntry(of: $0) } },
            restore: { lesson, prior in
                guard let recording = lesson.recording else { return false }
                return await recordings.restoreDone(recording, to: prior)
            },
            signInPolimi: { recordings.signIn() },
            canAddLesson: { recordings.canAddManualLesson },
            scope: {
                guard recordings.isEnabled, recordings.canEditProgress, let owner = recordings.manualLessonOwner else { return nil }
                return HomeMarkCoordinator.Scope(account: owner, site: authentication.selectedSite.id)
            },
            play: { lesson in
                guard recordings.access == .ready, let recording = lesson.recording else { return }
                if let openLecture { openLecture(recording, lesson.courseID) }
                else { recordings.play(recording) }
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
                        isNew: (RecmanRecording) -> Bool, inWatchlist: (RecmanRecording) -> Bool) -> [HomeLesson] {
        let numbers = RecmanPresentation.numbers(list)
        return list.map { recording in
            let row = values.row(for: recording)
            return HomeLesson(
                id: RecordingsStudyState.identity(recording), courseID: courseID, number: numbers[recording.id] ?? 0,
                title: RecmanPresentation.title(recording), date: recording.recordedAt,
                minutes: RecmanPresentation.minutes(recording.duration), fraction: row.fraction, isDone: row.completed,
                isNew: isNew(recording), canEdit: row.checkboxEnabled,
                inWatchlist: inWatchlist(recording), recording: recording, known: row.known)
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

    static func courses(_ authentication: WeBeepAuthenticationController) -> [HomeCourseInput] {
        let recordings = authentication.recordings
        let links = ShellLiveState.groups(authentication).synced
        let values = RecordingsPresentation.WatchValues(recordings.watchProgress, canEdit: recordings.canEditProgress)
        let needsSignIn: Bool = { if case .needsSignIn = recordings.access { true } else { false } }()
        let added = authentication.lastSyncSummary.map { summary in
            (at: summary.completedAt, perCourse: Dictionary(summary.perCourse.map { ($0.courseID, $0.items) }, uniquingKeysWith: +))
        }
        let byID = Dictionary(authentication.courses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return links.map { link in
            var input = HomeCourseInput(link: link)
            input.needsPlaySignIn = recordings.isEnabled && needsSignIn
            if let added {
                // The sync summary names the file and the course, not a folder or a time of its
                // own: every new file carries the sync's completion time.
                input.newFiles = (added.perCourse[link.id] ?? []).filter { $0.kind == .added }.map {
                    HomeFile(id: "\(link.id)/\($0.id)", name: $0.name, courseID: link.id, when: added.at, isNew: true)
                }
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
                                    isNew: recordings.isNew, inWatchlist: recordings.study.contains)
            return input
        }
    }
}

private struct HomeContent: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    /// Observed on its own: a tick or a saved mark redraws Home through it, not through the
    /// controller (which would redraw on every playback publication).
    @ObservedObject var watchProgress: RecordingsWatchProgressModel
    let open: (ShellRoute) -> Void
    let addLesson: (() -> Void)?
    let source: HomeSource
    let usesLiveSource: Bool
    @StateObject private var marks: HomeMarkCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revision = 0
    @State private var showAbandonConfirmation = false
    private struct Inputs: Equatable {
        let groups: ShellLiveState.GroupInputs
        let revision: Int
        let progress: Int
        let live: [String: Double]
        let canEdit: Bool
        let pending: Int
        let language: String
        /// The saved counts shown while a list is not loaded; a change redraws the cards.
        let summaries: [RecmanCourseKey: CourseWatchSummary]
    }
    @State private var presentation = DerivedValueCache<Inputs, HomeModel>()
    @State private var sidebarCache = DerivedValueCache<RecmanCourseSidebar.Inputs, RecmanCourseSidebar>()
    private var model: HomeModel {
#if DEBUG
        if HomeSample.active != nil { return HomeModel.make(courses: source.courses(), toResolve: source.toResolve()) }
#endif
        return presentation.value(for: .init(groups: ShellLiveState.groupInputs(authentication), revision: revision,
            progress: watchProgress.stateRevision, live: watchProgress.live, canEdit: recordings.canEditProgress,
            pending: source.toResolve(), language: BeepbarStyle.locale.identifier,
            summaries: authentication.watchSummaries)) { _ in
            HomeModel.make(courses: source.courses(), toResolve: source.toResolve())
        }
    }

    init(authentication: WeBeepAuthenticationController, recordings: RecordingsController, watchProgress: RecordingsWatchProgressModel,
         open: @escaping (ShellRoute) -> Void, addLesson: (() -> Void)?, source: HomeSource, usesLiveSource: Bool) {
        self.authentication = authentication
        self.recordings = recordings
        self.watchProgress = watchProgress
        self.open = open
        self.addLesson = addLesson
        self.source = source
        self.usesLiveSource = usesLiveSource
        _marks = StateObject(wrappedValue: HomeMarkCoordinator(setDone: source.setDone, entry: source.entry, restore: source.restore, scope: source.scope))
    }

    var body: some View {
        let model = model
        GeometryReader { proxy in
            let gap = ComponentMetrics.homeGap
            let columns = ComponentMetrics.homeColumns
            let left = (proxy.size.width - gap) * columns.left / (columns.left + columns.right)
            HStack(alignment: .top, spacing: gap) {
                coursesPane(model).frame(width: left)
                // `.hright`: two rows, 1.2fr over 1fr.
                let rows = ComponentMetrics.homeRows
                let top = (proxy.size.height - gap) * rows.top / (rows.top + rows.bottom)
                VStack(spacing: gap) {
                    lessonsPane(model).frame(height: top)
                    filesPane(model).frame(maxHeight: .infinity)
                }
            }
        }
        .overlayAlert(isPresented: $showAbandonConfirmation,
                      title: tr("Abbandonare lo spostamento del modulo?", "Abandon the module move?"),
                      message: tr("Nessun file viene spostato né eliminato: BeepBar registra dove si trova ogni file e il modulo mantiene la cartella precedente.", "No files are moved or deleted: BeepBar records where each file is and the module keeps its previous folder."),
                      confirmTitle: tr("Abbandona spostamento", "Abandon move"), destructive: true) {
            authentication.abandonPendingModuleMoves()
        }
        .onReceive(recordings.$listings) { _ in revision &+= 1 }
        .onReceive(recordings.$study) { _ in revision &+= 1 }
        .onReceive(recordings.$manualLessons) { _ in revision &+= 1 }
        .onReceive(recordings.$isEnabled) { _ in revision &+= 1 }
        .onReceive(recordings.$access) { _ in revision &+= 1 }
        .onAppear {
            guard usesLiveSource else { return }
            // Saved counts for the cards while the lists load: one settings read, no network.
            authentication.seedWatchSummariesIfNeeded()
            recordings.pageAppeared()
            refreshLessons()
        }
        .onDisappear { if usesLiveSource { recordings.pageDisappeared() } }
        .onChange(of: lessonKeys) { refreshLessons() }
        .onChange(of: recordings.isEnabled) { refreshLessons() }
        .onChange(of: recordings.access) { refreshLessons() }
        .onChange(of: source.scope()) { refreshLessons() }
        .padding(.horizontal, ComponentMetrics.homeGap).padding(.bottom, ComponentMetrics.homeGap)
        .overlay(alignment: .bottom) {
            // `.toast`: rises with `toast-a`/`toast-b` and leaves with `toast-out` (`HeldPresence` keeps
            // it mounted for the exit).
            HeldPresence(isPresented: marks.last != nil, exitDuration: OverlayToast.exitDuration, token: marks.last?.lesson.id ?? "") {
                if let mark = marks.last {
                    UndoBanner(text: marks.undoFailed ? HomeMarkCoordinator.failureText(mark) : HomeMarkCoordinator.bannerText(mark)) { undo() }
                        .padding(.bottom, ComponentMetrics.homeGap * 2)
                }
            } held: { view, shown in view.toastMotion(isShown: shown) }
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
            if marks.canUndo {
                Button("") { undo() }.keyboardShortcut("z", modifiers: .command).opacity(0).accessibilityHidden(true)
            }
        }
    }

    private var lessonKeys: [RecmanCourseKey] {
        sidebarCache.value(for: .init(courses: authentication.courses, enabledIDs: authentication.enabledCourseIDs), compute: RecmanCourseSidebar.init).keys
    }

    private func refreshLessons() {
        guard usesLiveSource else { return }
        recordings.refresh(lessonKeys, selected: nil)
    }

    /// «Annulla» and ⌘Z. The restore is asynchronous (it waits for the tick's own save), so the
    /// banner stays until the store confirms it.
    private func undo() { Task { await marks.undo() } }

    // MARK: I tuoi corsi

    private func coursesPane(_ model: HomeModel) -> some View {
        pane {
            ComponentPaneHeader(title: tr("I tuoi corsi", "Your courses"), note: model.summary) {
                IconButton(systemImage: "arrow.clockwise", label: tr("Aggiorna corsi", "Refresh courses")) { authentication.loadCourses() }
                    .disabled(authentication.accountState != .connected || authentication.isLoadingCourses || authentication.isSyncActive)
            }
            GeometryReader { proxy in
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
                                  : tr("Accedi a WeBeep per vedere i tuoi corsi.", "Sign in to WeBeep to see your courses."))
                    }
                    // `.pcards > .pcard { animation: bb-in .34s }`, 35 ms apart after `--k0: 30ms`;
                    // the histogram wipe and pie fill follow 120 ms after their card.
                    ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in
                        let delay = 0.03 + Double(min(index, 4)) * 0.035
                        HomeCardView(card: card, marks: marks, height: cardHeight, entranceDelay: delay + 0.12,
                                     play: source.play, signIn: source.signInPolimi, open: { open($0.route) })
                            .modifier(EntranceModifier(delay: delay, duration: 0.34))
                    }
                }.padding(.horizontal, 12).padding(.bottom, 12)  // `.scroll` 8 + `.hcards` 4
            }
            }
        }
    }

    /// Retained account, freshness and interrupted-move actions live directly in the new Home.
    private var attention: [(title: String, detail: String, action: String, perform: () -> Void)] {
        var rows: [(String, String, String, () -> Void)] = []
        if let error = authentication.courseLoadError {
            rows.append((tr("Elenco corsi non aggiornato", "Course list not refreshed"), error.text, tr("Riprova", "Retry"), { authentication.loadCourses() }))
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
            ComponentPaneHeader(title: tr("Da guardare", "To watch"), note: tr("dalla più recente", "newest first")) {
                if let addLesson, source.canAddLesson() {
                    ComponentButton(title: tr("Da link Webex", "From Webex link"), systemImage: "plus", action: addLesson)
                }
            }
            ScrollView {
                VStack(spacing: 0) {
                    if model.lessonRows.isEmpty {
                        emptyNote(recordings.isEnabled
                                  ? tr("Nessuna lezione da guardare.", "Nothing left to watch.")
                                  : tr("Le registrazioni sono disattivate nelle Impostazioni.", "Recordings are off in Settings."))
                    }
                    // `.home .scroll > :nth-child(n) { animation: bb-in .3s; delay 25 ms per child }`
                    ForEach(Array(model.lessonRows.enumerated()), id: \.element.id) { index, row in
                        LessonRow(model: row.rowModel, isInWatchlist: row.lesson.inWatchlist,
                                  play: { source.play(row.lesson) },
                                  toggleDone: { source.setDone(row.lesson, !row.lesson.isDone) },
                                  toggleWatchlist: { source.toggleWatchlist(row.lesson) })
                            .pageEntrance(index: index)
                            .transition(.rowOut)
                    }
                    if model.moreLessons > 0 {
                        ComponentGroupHeader(title: model.moreLessonsNote, note: "", compact: true)
                            .overlay(alignment: .trailing) {
                                ComponentLink(title: tr("Watchlist ›", "Watchlist ›")) { open(HomeTarget.watchlist.route) }.padding(.trailing, 8)
                            }
                    }
                }.padding(.horizontal, 8).padding(.bottom, 8)
                // `.home .scroll > .row.out { animation: row-out .3s .3s }`: a lesson marked done leaves the list.
                .motionAnimation(reduceMotion ? nil : .rowOut, value: model.lessonRows.count)
            }
        }
    }

    // MARK: Nuovi materiali

    private func filesPane(_ model: HomeModel) -> some View {
        pane {
            ComponentPaneHeader(title: tr("Nuovi materiali", "New materials"), note: model.filesNote) {
                ComponentLink(title: tr("Tutte le novità ›", "All news ›")) { open(HomeTarget.news.route) }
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
                        emptyNote(tr("Nessun file nuovo dall'ultima sincronizzazione.", "No new files since the last sync."))
                    }
                    ForEach(Array(model.fileRows.enumerated()), id: \.element.file.id) { index, entry in
                        HomeFileRow(file: entry.file, link: entry.link)
                            .pageEntrance(index: index + (model.toResolve > 0 ? 1 : 0))
                    }
                }.padding(.horizontal, 8).padding(.bottom, 8)
            }
        }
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
    static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: BeepbarStyle.locale).weekday(.abbreviated).day().month(.abbreviated))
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
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = ClockText.time(date, calendar: calendar)
        if calendar.isDate(date, inSameDayAs: now) { return tr("oggi \(time)", "today \(time)") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return tr("ieri \(time)", "yesterday \(time)") }
        return day(date)
    }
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
                .accessibilityLabel(tr("Apri \(card.link.abbreviation) in BeepBar", "Open \(card.link.abbreviation) in BeepBar"))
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
                    ProgressHistogram(lessons: card.histogram, hueIndex: card.link.hueIndex, entranceDelay: entranceDelay)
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
        .scaleEffect(headerPressed && !reduceMotion ? 0.985 : 1)
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.control, value: hovering)
        .motionAnimation(BeepbarStyle.Motion.ease(0.3), value: headerPressed)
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
                .frame(width: 12, height: 12)
                // `.pca:hover .chev { translate: 2px 0 }`, `.25s var(--ease)`
                .offset(x: headerHovering && !reduceMotion ? 2 : 0)
                .motionAnimation(BeepbarStyle.Motion.ease(0.25), value: headerHovering)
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
                    .accessibilityLabel(next.fraction > 0 ? tr("Riprendi \(next.title)", "Resume \(next.title)") : tr("Inizia \(next.title)", "Start \(next.title)"))
            }
            // The card keeps «In aula» after a mark (the prototype's `showUndo` is true only for a
            // mark made from the course panel): «Annulla» lives in the banner and on ⌘Z.
            if let target = card.markTarget, target.canEdit, card.toWatch > 0 {
                ComponentMarkButton(lesson: target.id == card.next?.id ? nil : "L\(target.number)") { marks.mark(target) }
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
            if file.isNew { Pill(text: tr("Nuovo", "New"), style: .new) }
            Text(HomeFormat.when(file.when)).font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).monospacedDigit()
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
        }
        .foregroundStyle(BeepbarStyle.Tokens.label.color)
        .padding(.horizontal, ComponentMetrics.row.horizontal).frame(height: ComponentMetrics.row.height)
        .background((hovering ? BeepbarStyle.Tokens.rowHover : ComponentTokens.clear).color, in: RoundedRectangle(cornerRadius: ComponentMetrics.row.radius))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }
}
