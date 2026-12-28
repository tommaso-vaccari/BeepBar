import AppKit
import Combine
import BeepbarCore
import BeepbarEngine
import SwiftUI

/// A course's page (issue #339, slice 3b; mockup `course`): the cover with the course's name,
/// counts, the play button and «In aula», then two equal panes, «Lezioni» on the left and the
/// materials (slice 3c, hosted unchanged) on the right.
///
/// Where today's Recordings table features went (nothing was removed):
/// - Play: the row's button, a double click or Return on the selected lesson, and the
///   cover's button for the lesson in progress or the next one;
/// - the checkbox: ticks and un-ticks one lesson (hidden while its stored state is unknown,
///   disabled while a save is in flight), «Segna come fatte» ticks the selection, «In aula» the
///   most recent lesson not done;
/// - the Watchlist: the row's bookmark, «Watchlist» on the selection;
/// - the right-click menu (open in browser, copy link, watchlist, «Elimina lezione…» for a lesson
///   added by link, still behind its confirmation);
/// - add a lesson from a Webex link: the «+» in the pane header (⌘N from the menu);
/// - refresh and «segna tutte come fatte / da fare» (today's bulk menu): the «…» menu in the
///   window toolbar (`CourseToolbarActions`, as on the board), with the spinner and the
///   «aggiornato» tooltip;
/// - the Date column's sort: «Ordina per data» in the context menu of a week header;
/// - the keys: ↑ ↓ move the selection, Return plays it, esc clears it, ⌘A selects the lessons to
///   do, ⌘D and ⇧F act on the selection (the list handles them while it has focus, and the menus
///   reach the same commands through `ShellRouter.lessonCommand`);
/// - the Type column: written after the date for lessons that are not plain lessons;
/// - the sign-in banner, the archive's own states (no code, empty, loading, unavailable) and the
///   listing's problems: as before, above or in place of the list;
/// - search: the toolbar field filters the list by title and kind.
///
/// Known data first: every value comes from memory (`CourseLessonsLive`); opening the page starts
/// the same refresh the Recordings page started, in the background, and the saved list stays on
/// screen while it runs.
struct CourseLessonsScreen<Materials: View>: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    /// The window's router, for the menus' lesson commands and selection count; nil in previews.
    var router: ShellRouter?
    /// The course's colour and the abbreviation the shell uses; nil outside the shell's list.
    let link: ShellCourseLink?
    let courseID: Int64
    var compactLayout = false
    /// The right-hand pane (slice 3c): the course's materials.
    @ViewBuilder let materials: Materials
    /// The harness's sample (DEBUG), else the live controllers.
    var sampleSource: CourseLessonsSource?

    @State private var bulkCache = RecordingsPresentation.BulkActionCache()
    @State private var lookupCache = CourseLessonsLive.LookupCache()
    @AppStorage("courseLessonsFilter") private var filter: CourseLessonFilter = .all
    /// The student's date order; nil is the filter's default (`CourseLessonSort`).
    @State private var sort: CourseLessonSort?
    @FocusState private var listFocused: Bool
    @State private var selection: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Lessons whose state changed during this visit: «Da fare» keeps them so a row does not
    /// vanish under the pointer the moment it is ticked.
    @State private var pinned: Set<String> = []
    @State private var coverConfirmation = 0
    @State private var completionOrder: [String: Int] = [:]
    @State private var addingLesson = false
    @State private var addingOwner: Int?
    @State private var deleting: RecmanRecording?
    @ShellSearchQuery private var query
    @Environment(\.openLecture) private var openLecture

    @State private var contentRevision = 0
    private struct SnapshotInputs: Equatable {
        let groups: ShellLiveState.GroupInputs
        let folders: [Int64: String]
        let root: URL?
        let courseID: Int64
        let revision: Int
        let bookmarks: [RecordingsStudyState.Bookmark]
        let manualLessons: ManualWebexLessons
        let progress: Int
        let live: [String: Double]
        let canEdit: Bool
        let query: String
        let language: String
    }
    private struct ModelInputs: Equatable {
        let snapshot: SnapshotInputs
        let filter: CourseLessonFilter
        let sort: CourseLessonSort?
        let pinned: Set<String>
        let hue: Int
        let zone: String
    }
    @State private var snapshotCache = DerivedValueCache<SnapshotInputs, CourseLessonsSnapshot>()
    @State private var modelCache = DerivedValueCache<ModelInputs, CourseLessonsModel>()

    private var sidebar: RecmanCourseSidebar {
        RecmanSidebarMemo.shared.sidebar(.init(courses: authentication.courses, enabledIDs: authentication.enabledCourseIDs, folders: authentication.courseFolders))
    }

    private var entry: RecmanCourseSidebar.Entry? { sidebar.searchable.first { $0.course.id == courseID } }
    private var course: RemoteCourseSummary? { authentication.courses.first { $0.id == courseID } }
    private var name: String { entry?.name ?? course.map(RecordingsPresentation.courseName) ?? link?.name ?? "" }
    private var fullName: String { course?.displayName ?? name }
    private var hue: Int { link?.hueIndex ?? 1 }

    private var showsBrowser: Bool {
        RecordingsPresentation.showsBrowser(access: recordings.access, hasBookmarks: !recordings.study.bookmarks.isEmpty || !recordings.manualLessons.lessons.isEmpty)
    }

    private var source: CourseLessonsSource {
        if let sampleSource { return sampleSource }
        return CourseLessonsLive.source(authentication: authentication, recordings: recordings, courseID: courseID, name: name, key: entry?.key, bulkCache: bulkCache, lookupCache: lookupCache)
    }

    var body: some View {
        // The watch progress is observed here, once, and handed down as values: a playback tick or
        // a pending save redraws the page (progress, checkboxes locked during a save) without
        // every row observing the model (`WatchProgressReader`, #209).
        WatchProgressReader(recordings: recordings) { values in page(values) }
            .onReceive(recordings.objectWillChange) { _ in contentRevision &+= 1 }
            .environment(\.courseArtworkCache, authentication.courseArtwork)
            .onAppear {
                router?.setLessonsShowAll(filter == .all)
                authentication.seedWatchSummariesIfNeeded()
                recordings.pageAppeared()
                refresh()
                #if DEBUG
                if let sample = CourseLessonsSample.active {
                    selection = sample.preselectedIDs(courseID: courseID)
                    // The prototype opens a course on «Da fare» (`lessonFilter: 'todo'`); the persisted
                    // choice of a real run would otherwise leak into the boards.
                    filter = sample.initialFilter
                    router?.setLessonsShowAll(filter == .all)
                }
                #endif
            }
            .onDisappear {
                recordings.pageDisappeared()
                router?.setLessonSelectionCount(0)
                router?.setLessonsShowAll(false)
            }
            .onChange(of: sidebar.keys) { refresh() }
            .onChange(of: showsBrowser) { refresh() }
            .onChange(of: selection.count) { router?.setLessonSelectionCount(selection.count) }
            .onChange(of: filter) { router?.setLessonsShowAll(filter == .all) }
            .modifier(ToolbarSearch(text: $query, prompt: tr("Cerca lezioni", "Search lessons"), isShown: !_query.isShared))
            .overlaySheet(isPresented: $addingLesson, glass: true) {
                AddWebexSheet(courses: [], fixedCourse: AddWebexCourse(id: courseID, label: name, abbreviation: CourseAbbreviation.make(name))) { link, title, _ in
                    submitManualLesson(link: link, title: title, courseID: courseID)
                }
            }
            .deleteLessonConfirmation($deleting) { recordings.deleteManualLesson($0) }
    }

    private func page(_ values: RecordingsPresentation.WatchValues) -> some View {
        let source = source
        let snapshotInputs = SnapshotInputs(groups: ShellLiveState.groupInputs(authentication), folders: authentication.courseFolders,
            root: authentication.rootURL, courseID: courseID, revision: contentRevision,
            bookmarks: recordings.study.bookmarks, manualLessons: recordings.manualLessons, progress: values.stateRevision,
            live: values.live, canEdit: values.canEdit, query: query, language: BeepbarStyle.locale.identifier)
        let snapshot = snapshotCache.value(for: snapshotInputs) { _ in source.snapshot(query, values) }
        let calendar = RecmanPresentation.calendar(timeZone: PreviewClock.calendar.timeZone)
        let model = modelCache.value(for: ModelInputs(snapshot: snapshotInputs, filter: filter, sort: sort,
            pinned: pinned, hue: hue, zone: calendar.timeZone.identifier)) { _ in
            CourseLessonsModel.make(lessons: snapshot.lessons, filter: filter, query: query, pinned: pinned, sort: sort, hueIndex: hue,
                calendar: calendar, locale: BeepbarStyle.locale)
        }
        return GeometryReader { proxy in
            let gap = ComponentMetrics.courseGap
            let inset = ComponentMetrics.contentPadding
            let width = (proxy.size.width - inset.leading - inset.trailing - gap) / 2
            VStack(spacing: gap) {
                // `.content.nv0 > .cover, > .split > .pane { animation: page-a .34s }`, the panes 50 and 90 ms later,
                // replayed whenever another course replaces this one.
                cover(model, snapshot, source).courseEntrance(token: courseID)
                HStack(spacing: gap) {
                    pane { lessonsPane(model, snapshot, source) }.tourTarget(.lessonsPane).frame(width: width).courseEntrance(token: courseID, delay: 0.07)
                    pane { materials }.tourTarget(.materialsPane).frame(width: width).courseEntrance(token: courseID, delay: 0.14)
                }
            }
            .padding(inset)
        }
        // A filter or a search that hides a selected lesson takes it off the selection.
        .onChange(of: model.shownIDs) { selection = CourseSelection.prune(selection, visible: model.shownIDs) }
        .onReceive(router?.$lessonCommand.compactMap { $0 }.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { command in
            router?.lessonCommand = nil
            run(command, model, source)
        }
    }

    /// A lesson command from the keys or the menus, on the lessons listed now.
    private func run(_ command: CourseLessonCommand, _ model: CourseLessonsModel, _ source: CourseLessonsSource) {
        switch command {
        case .selectAllToDo: selection = CourseSelection.allToDo(in: model)
        case .deselect: selection = []
        case .markDone: mark(CourseSelection.toMarkDone(selection, in: model), source)
        case .addToWatchlist: for id in CourseSelection.toBookmark(selection, in: model) { source.toggleWatchlist(id) }
        case .showToDo: filter = .todo; selection = []
        case .showAll: filter = .all; selection = []
        }
    }

    private func refresh(force: Bool = false) {
        recordings.refresh(sidebar.keys, selected: entry?.key, force: force, showing: showsBrowser)
    }

    /// The row's context menu (a method of its own: inline, the row's modifier chain is too much for the type checker).
    private func rowMenu(_ row: CourseLessonRowModel, _ source: CourseLessonsSource) -> [ComponentMenu.Item] {
        var items = RecordingMenuItems.dropdownItems(source.menu(row.id), perform: { item in
            if item == .deleteLesson { deleting = source.recording(row.id) } else { source.perform(item, row.id) }
        })
        if sampleSource == nil, openLecture != nil {
            items.insert(RecordingMenuItems.playInWindow(enabled: row.playEnabled) { if let recording = source.recording(row.id) { recordings.playInSeparateWindow(recording) } }, at: 0)
        }
        return items
    }

    /// The pointer rests on or leaves a row: an intent to play, so its lecture is prepared ahead
    /// (`RecordingsController.lectureHovered`, which waits for the pointer to rest).
    private func rowHovered(_ row: CourseLessonRowModel, _ source: CourseLessonsSource, _ hovering: Bool) {
        guard row.playEnabled, sampleSource == nil, recordings.access == .ready else { return }
        recordings.lectureHovered(hovering ? source.recording(row.id) : nil, hovering: hovering)
    }

    private func play(_ id: String, _ source: CourseLessonsSource) {
        guard sampleSource == nil, let openLecture else { source.play(id); return }
        guard recordings.access == .ready, let recording = source.recording(id) else { return }
        openLecture(recording, courseID)
    }

    // MARK: Cover

    @ViewBuilder private func cover(_ model: CourseLessonsModel, _ snapshot: CourseLessonsSnapshot, _ source: CourseLessonsSource) -> some View {
        ComponentCourseCover(
            title: fullName, detail: "", courseID: courseID, hueIndex: hue,
            status: model.countsKnown ? (model.status.word, model.status.dot) : nil,
            meta: model.coverCounts + (snapshot.folderText.map { [$0] } ?? []), compactLayout: compactLayout
        ) {
            if let title = model.ctaTitle, let target = model.target {
                if snapshot.access == .ready {
                    ComponentPlayButton(title: title, hueIndex: hue, variant: .cover) { play(target.id, source) }
                        .help(target.title)
                } else if snapshot.access != .signingIn {
                    // Playing needs the Polimi session: the button says so and starts the sign-in.
                    ComponentPlayButton(title: tr("Accedi con Polimi per riprodurre", "Sign in with Polimi to play"), hueIndex: hue, variant: .cover, loginRequired: true) { recordings.signIn() }
                }
                if let latest = model.markTarget {
                    ComponentPlayButton(title: tr("In aula", "In class"), hueIndex: hue, variant: .coverGlass, confirmation: coverConfirmation) { mark([latest.id], source); coverConfirmation += 1 }
                        .disabled(!latest.canEdit)
                        .help(tr("Seguita in aula: segna «\(latest.title)» come fatta", "Attended in class: mark “\(latest.title)” as done"))
                }
            }
        }
    }

    // MARK: Lessons

    private func lessonsPane(_ model: CourseLessonsModel, _ snapshot: CourseLessonsSnapshot, _ source: CourseLessonsSource) -> some View {
        VStack(spacing: 0) {
            ComponentPaneHeader(title: tr("Lezioni", "Lessons"),
                                note: CourseScreen.lessonHeaderNote(model.lessonCountText, compactLayout: compactLayout)) {
                ComponentSegment(items: [.init(id: CourseLessonFilter.todo.rawValue, title: tr("Da fare", "To do")),
                                         .init(id: CourseLessonFilter.all.rawValue, title: tr("Tutte", "All"))],
                                 selection: Binding(get: { filter.rawValue }, set: { filter = CourseLessonFilter(rawValue: $0) ?? .all; selection = [] }))
                    // Keep both labels readable; the optional count yields first (#339).
                    .fixedSize(horizontal: true, vertical: false)
                    .tourTarget(.lessonFilter)
                IconButton(systemImage: "plus", label: tr("Aggiungi una lezione con un link Webex", "Add a lesson with a Webex link"), action: beginManualLesson)
                    .help(tr("Aggiungi una lezione con un link Webex (⌘N)", "Add a lesson with a Webex link (⌘N)"))
                    .disabled(!snapshot.canAddLesson)
            }
            banners(snapshot)
            ZStack(alignment: .bottom) {
                content(model, snapshot, source)
                // `.selbar { animation: selbar-in .4s var(--spring) }`: it materialises from below, from 94 %.
                if !selection.isEmpty {
                    selectionBar(model, source).padding(ComponentMetrics.courseGap)
                        .transition(.asymmetric(insertion: .modifier(active: SelectionBarPhase(shown: false), identity: SelectionBarPhase(shown: true)),
                                                removal: .modifier(active: SelectionBarPhase(shown: false), identity: SelectionBarPhase(shown: true)).animation(BeepbarStyle.Motion.selectionBarOut)))
                }
            }
            .motionAnimation(reduceMotion ? nil : BeepbarStyle.Motion.selectionBarIn, value: selection.isEmpty)
            .frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder private func banners(_ snapshot: CourseLessonsSnapshot) -> some View {
        if CourseLessonsModel.showsSignInBanner(access: snapshot.access, fullState: snapshot.plan.fullState) {
            RecordingsBanner(text: tr("Accedi con Polimi per riprodurre e aggiornare le lezioni.", "Sign in with Polimi to play and refresh lessons."),
                             systemImage: "person.badge.key", tint: .secondary) {
                if snapshot.access == .signingIn { ComponentSpinner() }
                else { Button(tr("Accedi con Polimi", "Sign in with Polimi")) { recordings.signIn() } }
            }
        }
        if let problem = recordings.studyProblem { RecordingsBanner(text: problem.text) }
        if case .needsSignIn(let problem?) = snapshot.access { RecordingsBanner(text: problem.message.text, systemImage: "wifi.exclamationmark") }
        if let problem = snapshot.listingProblem { RecordingsBanner(text: problem, systemImage: "wifi.exclamationmark") }
        if let problem = snapshot.openingProblem { RecordingsBanner(text: problem, systemImage: "play.slash") }
    }

    /// Never replace known lessons during refresh, or mistake a filtered empty list for loading.
    private func showsLoadingSkeleton(_ snapshot: CourseLessonsSnapshot) -> Bool {
        snapshot.plan.fullState == .loading
            || (snapshot.isLoading && snapshot.lessons.isEmpty && snapshot.listingProblem == nil)
    }

    private func content(_ model: CourseLessonsModel, _ snapshot: CourseLessonsSnapshot, _ source: CourseLessonsSource) -> some View {
        ZStack {
            if showsLoadingSkeleton(snapshot) {
                CourseListSkeleton(kind: .lessons).transition(.opacity)
            } else {
                loadedContent(model, snapshot, source).transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : BeepbarStyle.Motion.ease(0.3), value: showsLoadingSkeleton(snapshot))
    }

    @ViewBuilder private func loadedContent(_ model: CourseLessonsModel, _ snapshot: CourseLessonsSnapshot, _ source: CourseLessonsSource) -> some View {
        if let full = snapshot.plan.fullState {
            CourseArchiveState(part: full, name: name, query: query, recordings: recordings)
        } else {
            VStack(spacing: 0) {
                if let note = snapshot.plan.inlineNote { CourseArchiveBanner(part: note, recordings: recordings) }
                if snapshot.plan.noMatches {
                    RecordingsNoMatches(query: query)
                } else if model.shownCount == 0 {
                    emptyNote(model)
                } else {
                    list(model, source)
                }
            }
        }
    }

    /// «Da fare» with nothing left says so; a search that matches nothing says so.
    @ViewBuilder private func emptyNote(_ model: CourseLessonsModel) -> some View {
        if !query.isEmpty {
            RecordingsNoMatches(query: query)
        } else {
            // Match the archive, News and Watchlist empty states, including their icon and layout.
            ContentUnavailableView {
                Label(model.total == 0 ? tr("Ancora nessuna lezione", "No lessons yet")
                      : tr("Nessuna lezione da fare", "Nothing to watch"),
                      systemImage: model.total == 0 ? "play.rectangle" : "checkmark.circle")
            } description: {
                Text(model.total == 0
                     ? tr("Quando viene pubblicata una lezione, la trovi qui.", "When a lesson is published, you'll find it here.")
                     : tr("Tutte le lezioni sono segnate come fatte. Le trovi in «Tutte».", "Every lesson is marked as done. Find them under “All”."))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func list(_ model: CourseLessonsModel, _ source: CourseLessonsSource) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: []) {
                    let firstWeekID = model.weeks.first?.id
                    ForEach(model.weeks) { week in
                        ComponentGroupHeader(title: week.title, note: week.note)
                            .contentShape(Rectangle())
                            .dropdownContextMenu(heading: tr("Ordina per data", "Sort by date")) {
                                let current = currentSort(model)
                                return [ComponentMenu.Item(id: "newest", title: tr("Più recenti prima", "Newest first"), checked: current == .newestFirst, action: { sort = .newestFirst }),
                                        ComponentMenu.Item(id: "oldest", title: tr("Meno recenti prima", "Oldest first"), checked: current == .oldestFirst, action: { sort = .oldestFirst })]
                            }
                        ForEach(Array(week.rows.enumerated()), id: \.element.id) { rowIndex, row in
                            CourseLessonRow(model: row, isSelected: selection.contains(row.id), completionOrder: completionOrder[row.id] ?? 0,
                                            play: { play(row.id, source) },
                                            toggleDone: { toggle(row, source) },
                                            toggleWatchlist: { source.toggleWatchlist(row.id) },
                                            tourMarks: week.id == firstWeekID && rowIndex < 2)
                                .pageEntrance(index: rowIndex, base: 0.18)
                                .id(row.id)
                                // A double click opens the player; the click that starts it must not
                                // also toggle the selection a second time.
                                .onTapGesture(count: 2) { play(row.id, source) }
                                .onTapGesture { tap(row.id) }
                                // A pointer resting on the row is an intent to play: the lecture is prepared ahead.
                                .onHover { rowHovered(row, source, $0) }
                                .dropdownContextMenu { rowMenu(row, source) }
                        }
                    }
                    // Room under the last row for the floating selection bar.
                    Color.clear.frame(height: selection.isEmpty ? ComponentMetrics.courseGap : ComponentMetrics.selection.height + ComponentMetrics.courseGap * 2)
                }
                .padding(.horizontal, ComponentMetrics.row.horizontal)
            }
            // The table's keys, while the list has focus (a click on a row gives it): arrows move
            // the selection over the lessons listed, Return plays it, esc clears it, ⌘A, ⌘D and
            // ⇧F are the Modifica and Lezione commands (`CourseLessonsKeyboard`).
            .focusable().focused($listFocused).focusEffectDisabled()
            .onKeyPress(.downArrow) { moveSelection(.down, model, proxy) }
            .onKeyPress(.upArrow) { moveSelection(.up, model, proxy) }
            .onKeyPress(.return) {
                guard let id = CourseLessonsKeyboard.playTarget(selection, in: model.shownIDs) else { return .ignored }
                play(id, source)
                return .handled
            }
            .onKeyPress(.escape) {
                guard !selection.isEmpty else { return .ignored }
                selection = []
                return .handled
            }
            .onKeyPress(phases: .down) { press in
                let flags = press.modifiers
                guard let command = CourseLessonsKeyboard.command(key: press.characters, command: flags.contains(.command), shift: flags.contains(.shift),
                                                                  option: flags.contains(.option), control: flags.contains(.control)) else { return .ignored }
                run(command, model, source)
                return .handled
            }
        }
    }

    /// The order the list is in now: the student's choice, else the filter's default.
    private func currentSort(_ model: CourseLessonsModel) -> CourseLessonSort {
        CourseLessonSort.isDescending(sort, filter: filter) ? .newestFirst : .oldestFirst
    }

    private func moveSelection(_ step: CourseLessonsKeyboard.Step, _ model: CourseLessonsModel, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard let next = CourseLessonsKeyboard.move(selection, step, in: model.shownIDs) else { return .ignored }
        selection = [next]
        proxy.scrollTo(next)
        return .handled
    }

    private func selectionBar(_ model: CourseLessonsModel, _ source: CourseLessonsSource) -> some View {
        ComponentSelectionBar(title: CourseSelection.text(selection.count)) {
            ComponentButton(title: tr("Segna come fatte", "Mark as done"), systemImage: "checkmark", kind: .primary) {
                mark(CourseSelection.toMarkDone(selection, in: model), source)
            }
            .fixedSize()
            .disabled(CourseSelection.toMarkDone(selection, in: model).isEmpty)
            .help(tr("Segna come fatte (⇧F)", "Mark as done (⇧F)"))
            ComponentButton(title: tr("Watchlist", "Watchlist"), systemImage: "bookmark") {
                for id in CourseSelection.toBookmark(selection, in: model) { source.toggleWatchlist(id) }
            }
            .fixedSize()
            .disabled(CourseSelection.toBookmark(selection, in: model).isEmpty)
            .help(tr("Aggiungi alla watchlist (⌘D)", "Add to Watchlist (⌘D)"))
            IconButton(systemImage: "xmark", label: tr("Deseleziona", "Deselect")) { selection = [] }
                .help(tr("Deseleziona (esc)", "Deselect (esc)"))
        }
    }

    // MARK: Actions

    private func tap(_ id: String) {
        let event = NSApp.currentEvent
        // The second click of a double click only opens the player.
        guard (event?.clickCount ?? 1) < 2 else { return }
        let extend = event?.modifierFlags.intersection(.deviceIndependentFlagsMask).isDisjoint(with: [.command, .shift, .control]) == false
        selection = CourseSelection.tap(id, current: selection, extend: extend)
        listFocused = true
    }

    private func toggle(_ row: CourseLessonRowModel, _ source: CourseLessonsSource) {
        pinned.insert(row.id)
        source.setDone(row.id, !row.isDone)
    }

    private func mark(_ ids: [String], _ source: CourseLessonsSource) {
        completionOrder = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, min($0.offset, 5)) })
        for id in ids {
            pinned.insert(id)
            source.setDone(id, true)
        }
    }

    private func beginManualLesson() {
        addingOwner = recordings.manualLessonOwner
        addingLesson = true
    }

    private func submitManualLesson(link: String, title: String, courseID _: Int64?) -> Result<Void, RecordingsController.ManualLessonFailure> {
        let current = authentication.courses
        guard RecordingsPresentation.canSubmitManualLesson(owner: addingOwner, currentOwner: recordings.manualLessonOwner,
                                                            courseID: courseID, availableIDs: Set(current.map(\.id))),
              let course = current.first(where: { $0.id == courseID }) else { return .failure(.notEditable) }
        let result = recordings.addManualLesson(link: link, title: title, courseName: RecordingsPresentation.courseName(course), courseID: courseID)
        if case .success = result { query = "" }
        return result.map { _ in () }
    }

    // MARK: Pieces

    private func pane<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ComponentSurface {
            VStack(spacing: 0) { content() }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .clipShape(RoundedRectangle(cornerRadius: ComponentMetrics.pane.radius))
    }
}

/// The course page's actions in the window toolbar, as the board draws them (`Organizza`, the
/// course's folder, and «…»). The menu contains recording actions and the course sync control.
struct CourseToolbarActions: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    let courseID: Int64
    let organize: () -> Void
    let openFolder: () -> Void
    let stopSyncing: () -> Void
    var compactLayout = false
    @State private var bulkCache = RecordingsPresentation.BulkActionCache()
    @State private var lookupCache = CourseLessonsLive.LookupCache()

    var body: some View {
        let identity = authentication.courseMaterialsIdentity
        let entry = CourseLessonsLive.entry(authentication, courseID: courseID)
        let key = entry?.key
        let listing = key.flatMap { recordings.listing(for: $0) }
        let values = RecordingsPresentation.WatchValues(recordings.watchProgress, canEdit: recordings.canEditProgress)
        let manual = recordings.manualLessons.recordings(courseID: courseID)
        let bulk = key.map { bulkCache.action(for: $0, recordings: listing?.recordings.map { manual.isEmpty ? $0 : $0 + manual }, values: values) }
            ?? RecordingsPresentation.BulkAction(allDone: false, enabled: false)
        // Never a spinner on this button: it stays a plain, always-clickable menu. A first load
        // with no list shows in the content area; a refresh behind a list shows nothing.
        let loading = listing?.isLoading == true
        HStack(spacing: ShellTitleBarMetrics.capGap) {
            ToolbarButton(systemImage: "rectangle.3.group", title: compactLayout ? nil : tr("Organizza", "Organize"),
                          accessibilityLabel: tr("Organizza", "Organize"), action: organize)
                .help(tr("Organizza le cartelle…", "Organize Folders…"))
            ToolbarButton(systemImage: "folder", accessibilityLabel: tr("Apri la cartella del corso", "Open the course folder"), action: openFolder)
                .disabled(authentication.rootURL == nil || authentication.courseFolders[courseID] == nil)
            ComponentMenuButton.icon(systemImage: "ellipsis", label: tr("Altre azioni", "More actions"), items: {
                var items = [ComponentMenu.Item(id: "refresh", title: tr("Aggiorna le registrazioni", "Refresh the recordings"),
                                                disabled: key == nil || loading || recordings.access != .ready, action: {
                    recordings.refresh(RecmanSidebarMemo.shared.sidebar(.init(courses: authentication.courses, enabledIDs: authentication.enabledCourseIDs,
                                                                  folders: authentication.courseFolders)).keys,
                                       selected: key, force: true, showing: true)
                })]
                if let key {
                    items.append(ComponentMenu.Item(id: "bulk", title: bulk.label.text, disabled: !bulk.enabled, action: { recordings.toggleAllDone(key, courseID: courseID) }))
                }
                items.append(ComponentMenu.Item(id: "stop-syncing", title: tr("Non sincronizzare più…", "Stop Syncing…"),
                                                destructive: true, disabled: !CourseMenuPolicy.canSetSync(authentication, courseID: courseID),
                                                separatorBefore: true, action: {
                    guard identity == authentication.courseMaterialsIdentity else { return }
                    stopSyncing()
                }))
                return items
            })
            .help(listing?.updatedAt.map { tr("Aggiornato \($0.relativeText)", "Updated \($0.relativeText)") } ?? tr("Altre azioni", "More actions"))
            .accessibilityLabel(tr("Altre azioni", "More actions"))
        }
    }
}


/// `selbar-in`: from `opacity 0, translate 0 14px, scale .94`, anchored at the bottom centre.
private struct SelectionBarPhase: ViewModifier {
    let shown: Bool
    func body(content: Content) -> some View {
        content.opacity(shown ? 1 : 0).offset(y: shown ? 0 : 72)
    }
}

/// The course sidebar derived from the account's courses (`RecmanCourseKey` per course), shared by
/// Home, the course page and the Watchlist. Each page used to keep its own cache in `@State`, which
/// a page identity change (`.id(courseID)`) threw away, so every course switch derived it again.
/// The inputs are the whole value (courses, enabled IDs, folders), so a change of account, site or
/// listing is a different key and a stale sidebar can never be returned. Keeps the few most recent.
@MainActor final class RecmanSidebarMemo {
    static let shared = RecmanSidebarMemo()
    private(set) var computations = 0
    private var entries: [(inputs: RecmanCourseSidebar.Inputs, sidebar: RecmanCourseSidebar)] = []
    private let limit = 3

    func sidebar(_ inputs: RecmanCourseSidebar.Inputs) -> RecmanCourseSidebar {
        if let index = entries.firstIndex(where: { $0.inputs == inputs }) {
            let hit = entries.remove(at: index)
            entries.insert((inputs, hit.sidebar), at: 0)  // the caller's value replaces the equal one (shared storage next time)
            return hit.sidebar
        }
        computations += 1
        let sidebar = RecmanCourseSidebar(inputs)
        entries.insert((inputs, sidebar), at: 0)
        if entries.count > limit { entries.removeLast() }
        return sidebar
    }
}
