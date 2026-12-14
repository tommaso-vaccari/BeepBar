import BeepbarCore
import SwiftUI

/// The Watchlist (issue #342, slice 3e): one pane, «Watchlist», with the lessons grouped «Da
/// continuare», «In coda» and «Aggiunte da link» (`.ph`, `.grp`, `.row` in app.css), and «Da link
/// Webex» in its header. It replaces today's Recordings page on its Watchlist destination.
///
/// Where today's features went (nothing was removed; one grouping changed, see the slice notes):
/// - the saved lessons and the lessons added by link, one list: the three groups; search is the
///   shell's toolbar field (title, course, lesson kind);
/// - tick «fatta»: the row's checkbox (hidden while the stored state is unknown, disabled while
///   ticks are not allowed, exactly as the Recordings table); Play: the row's button, a
///   double click, or Return on the selected row (the arrow keys move the selection, as in the
///   table: `WatchlistKeyboard`); the bookmark button: remove from the
///   Watchlist (a linked lesson, which is not a bookmark, asks to be deleted instead);
/// - open in the browser, copy the link, remove and delete a linked lesson (with its confirmation):
///   the row's context menu, the same `RecordingsPresentation.menuEntries` as before;
/// - collapse a group: a click on its header, kept in `RecordingsController.collapsedWatchlistSections`
///   like today's collapsed course sections; the date order (newest first by default, as the Date
///   column): the header's context menu. Neither adds chrome the board does not show;
/// - add by Webex link: «Da link Webex», ⌘N and Home's button, one sheet (`AddWebexSheet`);
/// - refresh the lessons' listings: the arrow in the pane header (disabled while signed out or loading);
/// - the sign-in strip over a saved Watchlist, the saved-data and listing problems, the full-page
///   sign-in when nothing is saved: banners above the pane, `RecordingsSignInPage`;
/// - the page's own lifecycle (`pageAppeared`/`pageDisappeared`, a refresh when it opens, when the
///   courses or the saved lessons change): kept in `WatchlistLiveScreen`.
struct WatchlistScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    /// Opens the shell's «Aggiungi» sheet (⌘N); nil where the shell offers none.
    var addLesson: (() -> Void)?

    var body: some View {
#if DEBUG
        // Set only by `--shell-preview`, so the real app never takes this branch.
        if let sample = WatchlistSample.active { WatchlistSampleScreen(sample: sample) } else { live }
#else
        live
#endif
    }

    private var live: some View { WatchlistLiveScreen(authentication: authentication, recordings: recordings, addLesson: addLesson) }
}

/// «Aggiungi lezione da link Webex…» (⌘N) from the app menu, which can come from any page: the
/// shell presents the sheet itself with today's rule (`canSubmitManualLesson`): the lesson is
/// added only for the account that was signed in when the sheet opened.
struct ShellAddWebexLessonSheet: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    /// Captured when the sheet opens.
    @State private var owner: Int?

    private var courses: [RemoteCourseSummary] {
        RecmanCourseSidebar(.init(courses: authentication.courses, enabledIDs: authentication.enabledCourseIDs, folders: authentication.courseFolders)).courses
    }

    var body: some View {
        AddWebexSheet(courses: WatchlistMapping.pickerCourses(courses)) { link, title, courseID in
            let current = courses
            return WatchlistMapping.submit(owner: owner, currentOwner: recordings.manualLessonOwner, courseID: courseID, courses: current) { name in
                recordings.addManualLesson(link: link, title: title, courseName: name, courseID: courseID).map { _ in () }
            }
        }
        .onAppear { owner = recordings.manualLessonOwner }
    }
}

// MARK: - The page

/// What the pane reports back. Plain closures over a lesson's id, so the same pane runs on the live
/// controllers and on the harness's sample.
struct WatchlistActions {
    var play: (String) -> Void = { _ in }
    /// Ticks (`true`) or un-ticks a lesson; true when the change was accepted (a box whose save is
    /// in flight, or a signed-out account, refuses it).
    var toggleDone: (String, Bool) -> Bool = { _, _ in true }
    /// Whether a tick may take the lesson off the Watchlist (`WatchlistTick`).
    var canTakeOff: (String) -> Bool = { _ in true }
    /// Takes the lesson off the Watchlist for a tick (its bookmark removed, no confirmation); true
    /// when it is off, so the pane keeps the row for its strike-and-close.
    var takeOff: (String) -> Bool = { _ in false }
    /// Capture the exact prior progress before the tick; the live owner rejects another account.
    var captureDoneUndo: (String) -> (@MainActor () async -> Bool)? = { _ in nil }
    /// The bookmark button: take the lesson off the Watchlist (or, for a linked lesson, ask to delete it).
    var remove: (String) -> Void = { _ in }
    /// The right-click menu's content for a lesson.
    var menu: (String) -> [ComponentMenu.Item] = { _ in [] }
}

/// The pane: header, groups, rows, or an empty state saying why. Draws values only.
struct WatchlistPane: View {
    let model: WatchlistModel
    var canAdd = true
    var canPlay = true
    /// «Da link Webex»; nil hides the button.
    var addLesson: (() -> Void)?
    /// The header's refresh; nil hides it. `isLoading` shows a spinner in its place.
    var refresh: (() -> Void)?
    var canRefresh = true
    var isLoading = false
    let actions: WatchlistActions
    /// The date order and its change (header context menu); a click on a group header (collapse).
    var sort: WatchlistSort = .default
    var setSort: (WatchlistSort) -> Void = { _ in }
    var toggleGroup: (WatchlistGroup) -> Void = { _ in }
    @StateObject private var lessonPresentation = LessonCompletionPresentation<WatchlistLesson>()
    /// Lessons a tick on this page just took off the Watchlist: no longer in `model`, kept drawn
    /// until their strike-and-close ends (`WatchlistLeaving`).
    @State private var leaving: Set<String> = []
    @State private var undoDone: (@MainActor () async -> Bool)?
    @State private var undoID = UUID()
    @State private var undoTitle: String?
    @State private var undoLessonID: String?
    @State private var showsUndo = false
    @State private var undoFailed = false
    @State private var undoing = false
    @State private var selection: String?
    @FocusState private var listFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ComponentSurface {
            VStack(spacing: 0) {
                ComponentPaneHeader(title: tr("Watchlist", "Watchlist"), note: tr("Le lezioni che vuoi vedere, da tutti i corsi", "The lessons you want to watch, from all your courses")) {
                    if let refresh {
                        if isLoading {
                            ComponentSpinner().frame(width: ComponentMetrics.icon.width, height: ComponentMetrics.icon.height)
                        } else {
                            IconButton(systemImage: "arrow.clockwise", label: tr("Aggiorna la watchlist", "Refresh watchlist"), action: refresh)
                                .disabled(!canRefresh)
                        }
                    }
                    if let addLesson {
                        ComponentButton(title: tr("Da link Webex", "From Webex link"), systemImage: "plus", action: addLesson)
                            .disabled(!canAdd)
                            .help(tr("Aggiungi una lezione con un link Webex (⌘N)", "Add a lesson with a Webex link (⌘N)"))
                    }
                }
                content
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .clipShape(RoundedRectangle(cornerRadius: ComponentMetrics.pane.radius))
        .onChange(of: model, initial: true) { _, value in present(value) }
        // `cancel()` empties the rows drawn; a pane that comes back with the same model (the window
        // reopened on the Watchlist) gets no `onChange`, so it would draw neither rows nor the empty
        // state. Present again on every appearance.
        .onAppear { present(model) }
        .onDisappear { lessonPresentation.cancel() }
#if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: WatchlistHarness.tickNotification)) { note in
            guard let id = note.object as? String, let lesson = lessonPresentation.activeRows.first(where: { $0.id == id }) else {
                WatchlistHarness.log("tick-refused id=\(note.object as? String ?? "?") (not drawn)")
                return
            }
            markDone(lesson)
        }
        .onReceive(NotificationCenter.default.publisher(for: WatchlistHarness.undoNotification)) { _ in undoCompletion() }
        .onReceive(lessonPresentation.$entries) { entries in
            guard WatchlistHarness.traces else { return }
            let ids = entries.map(\.id)
            WatchlistHarness.log("drawn=\(ids) leaving=\(leaving.sorted()) empty=\(ids.isEmpty ? String(describing: model.empty) : "nil") total=\(model.total)")
        }
#endif
        .overlay(alignment: .bottom) {
            if showsUndo, let fallbackTitle = undoTitle {
                let title = model.rowModels[undoLessonID ?? ""]?.title ?? fallbackTitle
                UndoBanner(text: undoFailed
                    ? tr("Impossibile annullare: la lezione resta segnata come fatta", "Couldn't undo: the lesson stays marked as done")
                    : tr("\(title) segnata come fatta", "\(title) marked as done")) { undoCompletion() }
                    .id(undoID).padding(ComponentMetrics.contentGap)
            }
        }
        .background {
            if undoDone != nil {
                Button("") { undoCompletion() }.keyboardShortcut("z", modifiers: .command).opacity(0).accessibilityHidden(true)
            }
        }
        // A row that left the list (removed, filtered out by the search, or done and closed) must not
        // stay selected: Return could otherwise act on a row nobody sees. Judged on the rows drawn
        // (`entries`), not on the model: a lesson just ticked keeps its selection wash through its
        // strike-and-close instead of losing it the moment it is saved.
        .onChange(of: lessonPresentation.entries) { _, entries in
            if let selection, !entries.contains(where: { $0.id == selection }) { self.selection = nil }
        }
    }

    @ViewBuilder private var content: some View {
        // `model.empty` speaks of lessons still on the list; rows drawn but closing (a lesson just
        // ticked) keep the list up until they are gone. `model.empty == nil` also covers the first
        // frame, before `onChange(initial:)` has filled the presentation: no empty-state flash.
        switch lessonPresentation.entries.isEmpty ? model.empty : nil {
        case .nothingSaved?:
            PagePlaceholder {
                Label(tr("La watchlist è vuota", "Your watchlist is empty"), systemImage: "bookmark")
            } description: {
                Text(tr("Scegli un corso e usa il segnalibro accanto a una lezione per aggiungerla qui, oppure aggiungi una lezione da un link Webex.",
                        "Choose a course and bookmark a lesson to add it here, or add a lesson from a Webex link."))
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .noMatches(let query)?:
            RecordingsNoMatches(query: query).frame(maxWidth: .infinity, maxHeight: .infinity)
        case nil:
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(WatchlistGroup.allCases, id: \.self) { group in
                            if let entries = lessonPresentation.groups[group.key], !entries.isEmpty {
                                groupHeader(WatchlistSection(group: group, rows: [], count: entries.count, isCollapsed: false))
                                    .transition(.opacity)
                                ForEach(Array(entries.enumerated()), id: \.element.id) { rowIndex, entry in
                                    let lesson = entry.row
                                    let visual = lesson.rowModel.completionVisual(entry.completing)
                                    LessonRow(model: visual, isSelected: selection == lesson.id, isInWatchlist: true,
                                              isCompleting: entry.completing, completionOrder: entry.order,
                                              playEnabled: canPlay && !lesson.unavailable,
                                              play: { actions.play(lesson.id) },
                                              toggleDone: { markDone(lesson) },
                                              toggleWatchlist: { actions.remove(lesson.id) })
                                        .pageEntrance(index: rowIndex)
                                        .id(lesson.id)
                                        .contentShape(Rectangle())
                                        .onTapGesture(count: 2) { actions.play(lesson.id) }
                                        .onTapGesture { selection = lesson.id; listFocused = true }
                                        .dropdownContextMenu { actions.menu(lesson.id) }
                                        .modifier(LessonCompletionFrame(completing: entry.completing, closed: entry.closed))
                                        .transition(.asymmetric(insertion: .modifier(active: WatchlistRowBack(active: true), identity: WatchlistRowBack(active: false)).animation(.linear(duration: 0.45)),
                                                                removal: WatchlistTransition.rowOutRemoval))
                                }
                            } else if let section = model.sections.first(where: { $0.group == group }), section.isCollapsed, section.count > 0 {
                                groupHeader(section)
                            }
                        }
                    }
                    // A lesson taken off the watchlist leaves as `row-out`, the rows below closing the gap; one
                    // brought back by Undo after its close re-enters as `row-back`. Keyed on the rows drawn,
                    // not on the model (which still holds done lessons).
                    .motionAnimation(reduceMotion ? nil : .rowOut, value: lessonPresentation.entries.count)
                    .padding(.horizontal, ComponentMetrics.scrollPadding).padding(.bottom, ComponentMetrics.scrollPadding)
                }
                // The table's keys: arrows move the selection over the rows drawn, Return plays it.
                .focusable().focused($listFocused).focusEffectDisabled()
                .onKeyPress(.downArrow) { moveSelection(.down, proxy) }
                .onKeyPress(.upArrow) { moveSelection(.up, proxy) }
                .onKeyPress(.return) {
                    guard let id = WatchlistKeyboard.playTarget(selection, in: lessonPresentation.activeRows) else { return .ignored }
                    actions.play(id)
                    return .handled
                }
            }
        }
    }

    /// Hands the model's rows to the presentation. Only lessons a tick just took off the list are
    /// `completed` (they strike and close); a done lesson still on the Watchlist is an ordinary row.
    private func present(_ value: WatchlistModel) {
        let rows = value.rows
#if DEBUG
        if WatchlistHarness.traces { WatchlistHarness.log("model total=\(value.total) empty=\(String(describing: value.empty)) rows=\(rows.map { "\($0.id)\($0.isDone ? "[done]" : "")\($0.known ? "" : "[unknown]")\($0.unavailable ? "[unavailable]" : "")" })") }
#endif
        leaving = WatchlistLeaving.pending(leaving, rows: rows)
        lessonPresentation.update(rows, completed: leaving, reduceMotion: reduceMotion, group: { WatchlistGroup.of($0).key })
    }

    private func markDone(_ lesson: WatchlistLesson) {
        let tick = WatchlistTick.of(lesson, removable: actions.canTakeOff(lesson.id))
        // A done row (bookmarked after it was watched) un-ticks like any other list's: no banner.
        guard tick != .undo else { _ = actions.toggleDone(lesson.id, false); return }
        let captured = actions.captureDoneUndo(lesson.id)
        guard actions.toggleDone(lesson.id, true) else { return }
        undoDone = captured ?? { _ = actions.toggleDone(lesson.id, false); return true }
        undoTitle = lesson.title
        undoLessonID = lesson.id
        undoFailed = false
        showsUndo = true
        undoID = UUID()
        // The bookmark is removed synchronously, so the next model no longer lists the row: mark it
        // leaving before that model arrives.
        if tick == .doneAndRemove, actions.takeOff(lesson.id) { leaving.insert(lesson.id) }
    }

    private func undoCompletion() {
        guard let action = undoDone, !undoing else { return }
        let id = undoID
        undoing = true
        Task { @MainActor in
            let restored = await action()
            guard id == undoID else { undoing = false; return }
            undoing = false
            if restored { showsUndo = false; undoDone = nil }
            else { undoFailed = true; showsUndo = true }
        }
    }

    private func moveSelection(_ step: WatchlistKeyboard.Step, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard let next = WatchlistKeyboard.move(selection, step, in: lessonPresentation.activeIDs) else { return .ignored }
        selection = next
        proxy.scrollTo(next)
        return .handled
    }

    /// The board's group header, made a button (collapse or expand) with the sort in its context menu.
    /// A header looks exactly as the board draws it; the disclosure is announced to VoiceOver instead.
    private func groupHeader(_ section: WatchlistSection) -> some View {
        Button { withAnimation(reduceMotion ? nil : BeepbarStyle.Motion.ease(0.24)) { toggleGroup(section.group) } } label: {
            ComponentGroupHeader(title: section.group.title, note: section.note).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(section.isCollapsed ? tr("Compresso", "Collapsed") : tr("Espanso", "Expanded"))
        .dropdownContextMenu(heading: tr("Ordina per data", "Sort by date")) {
            [ComponentMenu.Item(id: "newest", title: tr("Più recenti prima", "Newest first"), checked: sort == .newestFirst, action: { setSort(.newestFirst) }),
             ComponentMenu.Item(id: "oldest", title: tr("Meno recenti prima", "Oldest first"), checked: sort == .oldestFirst, action: { setSort(.oldestFirst) })]
        }
    }
}

/// `row-back` (app.css): a lesson that Undo brings back after it left grows 0 -> 40 pt, fading in,
/// with the selection wash fading out over it (0.45 s `ease`).
private struct WatchlistRowBack: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content.modifier(RowBackPose(progress: active ? 0 : 1))
    }
}

private enum WatchlistTransition {
    static var rowOutRemoval: AnyTransition { .modifier(active: RowExitPose(progress: 1), identity: RowExitPose(progress: 0)).animation(.linear(duration: 0.24)) }
}

// MARK: - Live

/// The controllers mapped onto `WatchlistLesson`s. Reads only what the controllers already hold:
/// no network request, no disk read.
@MainActor enum WatchlistMapping {
    /// The sheet's course choices, from the courses the sheet may name (`manualPickerCourses`, `manualCourseLabels`).
    static func pickerCourses(_ courses: [RemoteCourseSummary]) -> [AddWebexCourse] {
        let options = RecordingsPresentation.manualPickerCourses(courses)
        let labels = RecordingsPresentation.manualCourseLabels(options)
        return options.map { AddWebexCourse(id: $0.id, label: labels[$0.id] ?? $0.displayName, abbreviation: CourseAbbreviation.make($0.displayName)) }
    }

    /// The sheet's submission rule (today's): the lesson is added only for the account that was signed
    /// in when the sheet opened, and for a course the sheet offered; otherwise the store is not called
    /// and the answer is «not editable». `store` receives the course's name ("" for none).
    static func submit(owner: Int?, currentOwner: Int?, courseID: Int64?, courses: [RemoteCourseSummary],
                       store: (String) -> Result<Void, RecordingsController.ManualLessonFailure>) -> Result<Void, RecordingsController.ManualLessonFailure> {
        guard RecordingsPresentation.canSubmitManualLesson(owner: owner, currentOwner: currentOwner, courseID: courseID,
                                                           availableIDs: Set(courses.map(\.id))) else { return .failure(.notEditable) }
        return store(courses.first { $0.id == courseID }.map(RecordingsPresentation.courseName) ?? "")
    }

    /// The Watchlist's lessons from plain inputs, so the mapping is tested without a controller.
    /// - `bookmarks`: the saved archive lectures and the visible linked lessons together
    ///   (`RecordingsStudyState.watchlistEntries`).
    /// - `allCourses`: every course of the account; an archive lecture is placed in the course whose
    ///   code and year match, only when exactly one course owns them (as `watchlistSections`).
    /// - `syncedOrder`: the sidebar's order, which the groups follow.
    /// - `numbers`: each loaded lecture's place in its course, by recording identity.
    static func lessons(bookmarks: [RecordingsStudyState.Bookmark], manual: ManualWebexLessons,
                                    allCourses: [RemoteCourseSummary], links: [Int64: ShellCourseLink], syncedOrder: [Int64],
                                    numbers: [String: Int], values: RecordingsPresentation.WatchValues, isNew: (RecmanRecording) -> Bool) -> [WatchlistLesson] {
        var owners: [RecmanCourseKey: Set<Int64>] = [:]
        for course in allCourses { if let key = RecmanCourseKey(course: course) { owners[key, default: []].insert(course.id) } }
        func courseID(of bookmark: RecordingsStudyState.Bookmark) -> Int64? {
            if ManualWebexLesson.isManual(bookmark.recording) { return manual.lesson(id: bookmark.recording.id)?.courseID }
            guard let key = RecmanCourseKey(courseCode: bookmark.recording.courseCode, academicYear: bookmark.recording.academicYear),
                  let ids = owners[key], ids.count == 1 else { return nil }
            return ids.first
        }
        return bookmarks.map { bookmark in
            let recording = bookmark.recording
            let linked = ManualWebexLesson.isManual(recording)
            let link = courseID(of: bookmark).flatMap { links[$0] }
            let rank = link.flatMap { syncedOrder.firstIndex(of: $0.id) } ?? (syncedOrder.count + (link == nil ? 1 : 0))
            let row = values.row(for: recording)
            let number = numbers[bookmark.id]
            let name = RecmanPresentation.title(recording)
            let kinds = RecmanPresentation.kindNames(recording.kind)
            return WatchlistLesson(
                id: bookmark.id,
                title: number.map { name.isEmpty ? tr("Lezione \($0)", "Lesson \($0)") : tr("Lezione \($0) · \(name)", "Lesson \($0) · \(name)") } ?? name,
                courseAbbreviation: link?.abbreviation ?? CourseAbbreviation.make(bookmark.courseName),
                courseName: bookmark.courseName, hueIndex: link?.hueIndex ?? 0, courseRank: rank,
                date: recording.recordedAt, addedAt: linked ? manual.lesson(id: recording.id)?.addedAt : nil,
                minutes: RecordingsPresentation.minutes(recording.duration),
                fraction: row.fraction, isDone: row.completed, isNew: isNew(recording), isLinked: linked,
                known: row.known, canEdit: row.checkboxEnabled, unavailable: bookmark.unavailable,
                extraSearchTerms: [kinds.italian, kinds.english])
        }
    }
}

/// The live page: the lifecycle of today's Recordings page on its Watchlist destination, then the pane.
private struct WatchlistLiveScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    let addLesson: (() -> Void)?
    @ShellSearchQuery private var query
    @Environment(\.openLecture) private var openLecture
    /// Same cache as `RecordingsPage`: each archive key costs regular expressions per course, so the
    /// derivation is redone only when the course list, the synced set or the folders change (#100).
    @State private var sidebarCache = DerivedValueCache<RecmanCourseSidebar.Inputs, RecmanCourseSidebar>()
    /// The linked lesson whose deletion waits for the student's confirmation (#286).
    @State private var deleting: RecmanRecording?
    /// The date order: newest first until chosen otherwise, per page, as today's Date column.
    @State private var sort = WatchlistSort.default

    @State private var contentRevision = 0
    private struct ContentInputs: Equatable {
        let groups: ShellLiveState.GroupInputs
        let folders: [Int64: String]
        let revision: Int
        let language: String
    }
    private struct ContentProjection {
        let courses: [RemoteCourseSummary]
        let bookmarks: [RecordingsStudyState.Bookmark]
        let toggleable: Set<String>
        let listings: [RecmanCourseKey: RecordingsListing]
        let numbers: [String: Int]
        let links: [Int64: ShellCourseLink]
        let byID: [String: RecordingsStudyState.Bookmark]
        let isLoading: Bool
    }
    private struct ModelInputs: Equatable {
        let content: ContentInputs
        let progress: Int
        let live: [String: Double]
        let canEdit: Bool
        let query: String
        let sort: WatchlistSort
        let collapsed: Set<String>
    }
    @State private var contentCache = DerivedValueCache<ContentInputs, ContentProjection>()
    @State private var modelCache = DerivedValueCache<ModelInputs, WatchlistModel>()

    private var sidebar: RecmanCourseSidebar {
        sidebarCache.value(for: .init(courses: authentication.courses, enabledIDs: authentication.enabledCourseIDs, folders: authentication.courseFolders), compute: RecmanCourseSidebar.init)
    }

    private var showsBrowser: Bool {
        RecordingsPresentation.showsBrowser(access: recordings.access, hasBookmarks: !recordings.study.bookmarks.isEmpty || !recordings.manualLessons.lessons.isEmpty)
    }

    /// The Watchlist asks for every course of its keys and of its saved lessons.
    private func refresh(force: Bool = false) {
        let savedKeys = recordings.study.bookmarks.compactMap { RecmanCourseKey(courseCode: $0.recording.courseCode, academicYear: $0.recording.academicYear) }
        let requested = Array(Set(sidebar.keys + savedKeys)).sorted { ($0.academicYear, $0.courseCode) < ($1.academicYear, $1.courseCode) }
        recordings.refresh(requested, selected: nil, force: force, showing: showsBrowser)
    }

    var body: some View {
#if DEBUG
        let _ = UIBodyProbe.hit?("WatchlistScreen")
#endif
        Group {
            if showsBrowser { browser } else { RecordingsSignInPage(recordings: recordings) }
        }
        .onReceive(recordings.objectWillChange) { _ in contentRevision &+= 1 }
        .onAppear {
            authentication.seedWatchSummariesIfNeeded()
            recordings.pageAppeared()
            refresh()
        }
        .onDisappear { recordings.pageDisappeared() }
        .onChange(of: sidebar.keys) { refresh() }
        .onChange(of: showsBrowser) { refresh() }
        .onChange(of: recordings.study.bookmarks.map(\.id)) { refresh() }
        .modifier(ToolbarSearch(text: $query, prompt: tr("Cerca lezioni o corsi", "Search lessons or courses"), isShown: !_query.isShared))
    }

    private var browser: some View {
        let input = ContentInputs(groups: ShellLiveState.groupInputs(authentication), folders: authentication.courseFolders,
            revision: contentRevision, language: BeepbarStyle.locale.identifier)
        let projection = contentCache.value(for: input) { _ in makeContent() }
        let courses = projection.courses
        let bookmarks = projection.bookmarks
        let listings = projection.listings
        let toggleableLinkedIDs = projection.toggleable
        return VStack(spacing: 0) {
            banners(listings: Array(listings.values))
            // Only the reader observes the progress model: a playing lecture's ~30 s tick redraws
            // the rows through it, never the page (`WatchProgressReader`).
            WatchProgressReader(recordings: recordings) { values in
                let model = modelCache.value(for: ModelInputs(content: input, progress: values.stateRevision,
                    live: values.live, canEdit: values.canEdit, query: query, sort: sort,
                    collapsed: recordings.collapsedWatchlistSections)) { _ in
                    let lessons = WatchlistMapping.lessons(
                        bookmarks: bookmarks, manual: recordings.manualLessons, allCourses: authentication.courses,
                        links: projection.links, syncedOrder: courses.map(\.id), numbers: projection.numbers,
                        values: values, isNew: recordings.isNew)
                    return WatchlistModel.make(lessons: lessons, query: query, sort: sort, collapsed: recordings.collapsedWatchlistSections)
                }
                WatchlistPane(
                    model: model, canAdd: recordings.canAddManualLesson, canPlay: recordings.access == .ready, addLesson: addLesson,
                    refresh: { refresh(force: true) }, canRefresh: recordings.access == .ready && !projection.isLoading,
                    isLoading: projection.isLoading,
                    actions: actions(byID: projection.byID, toggleableLinkedIDs: toggleableLinkedIDs),
                    sort: sort, setSort: { sort = $0 },
                    toggleGroup: { WatchlistCollapse.toggle($0, in: &recordings.collapsedWatchlistSections, query: query) })
                    .padding(.leading, ComponentMetrics.contentPadding.leading).padding(.trailing, ComponentMetrics.contentPadding.trailing).padding(.bottom, ComponentMetrics.contentPadding.bottom)  // `.content { padding: 8px 16px 16px 8px }`
                    .navigationSubtitle(model.subtitle)
            }
        }
        .deleteLessonConfirmation($deleting) { recordings.deleteManualLesson($0) }
    }

    /// Enrollment parsing, bookmark mapping and archive numbering happen only on input changes.
    private func makeContent() -> ContentProjection {
        let courses = sidebar.courses
        let courseIDs = Set(courses.map(\.id))
        let groups = ShellLiveState.groups(authentication)
        let allLinks = groups.synced + groups.unsynced
        let bookmarks = recordings.study.watchlistEntries(manual: recordings.manualLessons, visibleCourseIDs: courseIDs,
                                                          fallbackCourseName: tr("Link Webex", "Webex link"), query: "")
        let toggleableLinkedIDs = Set(recordings.manualLessons.lessons.compactMap { lesson in
            lesson.courseID.flatMap { courseIDs.contains($0) ? lesson.id : nil }
        })
        let listings = Dictionary(Set(bookmarks.compactMap { RecmanCourseKey(courseCode: $0.recording.courseCode, academicYear: $0.recording.academicYear) })
            .compactMap { key in recordings.listing(for: key).map { (key, $0) } }, uniquingKeysWith: { first, _ in first })
        let numbers = listings.values.reduce(into: [String: Int]()) { result, listing in
            let loaded = listing.recordings ?? []
            let places = RecmanPresentation.numbers(loaded)
            for recording in loaded {
                if let place = places[recording.id] { result[RecordingsStudyState.identity(recording)] = place }
            }
        }
        return ContentProjection(courses: courses, bookmarks: bookmarks, toggleable: toggleableLinkedIDs,
            listings: listings, numbers: numbers, links: Dictionary(allLinks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            byID: Dictionary(bookmarks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            isLoading: listings.values.contains { $0.isLoading })
    }

    /// The slim banners above the pane, as today's: the sign-in strip over a saved Watchlist, the
    /// saved-data problem, a listing's own problem, a lesson that would not open.
    @ViewBuilder private func banners(listings: [RecordingsListing]) -> some View {
        if recordings.access != .ready {
            RecordingsBanner(text: tr("La watchlist è salvata. Accedi con Polimi per riprodurre e aggiornare le lezioni.", "Your watchlist is saved. Sign in with Polimi to play and refresh lessons."),
                             systemImage: "person.badge.key", tint: .secondary) {
                if recordings.access == .signingIn { ComponentSpinner() }
                else { Button(tr("Accedi con Polimi", "Sign in with Polimi")) { recordings.signIn() } }
            }
            if case .needsSignIn(let problem?) = recordings.access {
                RecordingsBanner(text: problem.message, systemImage: "wifi.exclamationmark")
            }
        }
        if let problem = recordings.studyProblem { RecordingsBanner(text: problem.text) }
        if let problem = listings.compactMap(\.problem).first { RecordingsBanner(text: problem.message, systemImage: "wifi.exclamationmark") }
        if let problem = recordings.openingProblem { RecordingsBanner(text: problem.message, systemImage: "play.slash") }
    }

    private func actions(byID: [String: RecordingsStudyState.Bookmark], toggleableLinkedIDs: Set<String>) -> WatchlistActions {
        return WatchlistActions(
            play: { id in
                guard let bookmark = byID[id], recordings.access == .ready, !bookmark.unavailable else { return }
                if let openLecture { openLecture(bookmark.recording, nil) }
                else { recordings.play(bookmark.recording) }
            },
            toggleDone: { id, done in byID[id].map { recordings.setDone($0.recording, done) } ?? false },
            canTakeOff: { id in byID[id].map { Self.removable($0, toggleableLinkedIDs: toggleableLinkedIDs) } ?? false },
            // A tick on this page takes the lesson off the Watchlist by removing its bookmark
            // (`WatchlistTick`): it stays gone after a relaunch, and a lesson bookmarked again later,
            // done or not, is listed again.
            takeOff: { id in byID[id].map { recordings.setWatchlisted($0, false) } ?? false },
            captureDoneUndo: { id in
                guard let bookmark = byID[id], let owner = recordings.manualLessonOwner else { return nil }
                let recording = bookmark.recording
                let prior = recordings.committedEntry(of: recording)
                let site = authentication.selectedSite.id
                return {
                    guard recordings.manualLessonOwner == owner, authentication.selectedSite.id == site else { return false }
                    // The bookmark first, exactly as it was (synchronous, so the row is back at
                    // once), then the progress, which waits for the tick's own save.
                    _ = recordings.setWatchlisted(bookmark, true)
                    return await recordings.restoreDone(recording, to: prior)
                }
            },
            remove: { id in if let bookmark = byID[id] { perform(.removeFromWatchlist, on: bookmark, toggleableLinkedIDs: toggleableLinkedIDs, fromButton: true) } },
            menu: { id in
                guard let bookmark = byID[id] else { return [] }
                let canPlay = recordings.access == .ready && !bookmark.unavailable
                var items = RecordingMenuItems.dropdownItems(
                    RecordingsPresentation.menuEntries(for: bookmark.recording, isWatchlisted: true, canEdit: recordings.canEditStudy,
                                                                canUseLinks: canPlay,
                                                                canToggleLinkedBookmark: toggleableLinkedIDs.contains(bookmark.recording.id)),
                    perform: { perform($0, on: bookmark, toggleableLinkedIDs: toggleableLinkedIDs, fromButton: false) })
                if openLecture != nil {
                    items.insert(RecordingMenuItems.playInWindow(enabled: canPlay) { recordings.playInSeparateWindow(bookmark.recording) }, at: 0)
                }
                return items
            })
    }

    /// Whether a tick may take the lesson off the list: an archive bookmark always; a lesson added by
    /// link only when its course is in the sidebar (otherwise the Watchlist is its only copy).
    private static func removable(_ bookmark: RecordingsStudyState.Bookmark, toggleableLinkedIDs: Set<String>) -> Bool {
        !ManualWebexLesson.isManual(bookmark.recording) || toggleableLinkedIDs.contains(bookmark.recording.id)
    }

    /// The handler behind the right-click menu and the bookmark button. Deleting only asks:
    /// `deleteLessonConfirmation` runs it.
    private func perform(_ item: RecordingsPresentation.RecordingMenuItem, on bookmark: RecordingsStudyState.Bookmark,
                         toggleableLinkedIDs: Set<String>, fromButton: Bool) {
        let recording = bookmark.recording
        switch item {
        case .openInBrowser: recordings.openInBrowser(recording)
        case .copyLink: recordings.copyLink(recording)
        case .addToWatchlist, .removeFromWatchlist:
            if ManualWebexLesson.isManual(recording) {
                // A linked lesson with a course in the sidebar is a bookmark and can be taken off the
                // list; one without is the Watchlist's only copy, so the button asks to delete it.
                guard toggleableLinkedIDs.contains(recording.id) else {
                    if fromButton { deleting = recording }
                    return
                }
            }
            recordings.toggleWatchlist(recording, courseName: bookmark.courseName)
        case .deleteLesson: deleting = recording
        }
    }
}

/// Collapsing a group, apart from the view.
nonisolated enum WatchlistCollapse {
    /// Flips the group in the stored set (`RecordingsController.collapsedWatchlistSections`). While a
    /// search is active nothing changes, as today's table (`RecordingsTableView`): the matches are
    /// shown expanded whatever is stored, so a click must not leave the wrong groups collapsed once
    /// the search is cleared.
    static func toggle(_ group: WatchlistGroup, in set: inout Set<String>, query: String) {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if set.contains(group.key) { set.remove(group.key) } else { set.insert(group.key) }
    }
}
