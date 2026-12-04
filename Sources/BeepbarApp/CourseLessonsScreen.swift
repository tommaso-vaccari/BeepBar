import AppKit
import BeepbarCore
import SwiftUI

/// A course's page (issue #339, slice 3b; mockup `course`): the cover with the course's name,
/// counts, the play button and «In aula», then two equal panes, «Lezioni» on the left and the
/// materials (slice 3c, hosted unchanged) on the right.
///
/// Where today's Recordings table features went (nothing was removed):
/// - Play: the row's hover button, a double click or Return on the selected lesson, and the
///   cover's button for the lesson in progress or the next one;
/// - the checkbox: ticks and un-ticks one lesson (hidden while its stored state is unknown,
///   disabled while a save is in flight), «Segna come fatte» ticks the selection, «In aula» the
///   most recent lesson not done;
/// - the Watchlist: the row's bookmark, «Watchlist» on the selection;
/// - the right-click menu (open in browser, copy link, watchlist, «Elimina lezione…» for a lesson
///   added by link, still behind its confirmation);
/// - add a lesson from a Webex link: the «+» in the pane header (⌘N from the menu);
/// - refresh and «segna tutte come fatte / da fare» (today's bulk menu): the «…» menu beside it,
///   where refresh keeps the spinner and the «aggiornato» tooltip;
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
    /// The course's colour and the abbreviation the shell uses; nil outside the shell's list.
    let link: ShellCourseLink?
    let courseID: Int64
    /// The right-hand pane (slice 3c): the course's materials.
    @ViewBuilder let materials: Materials
    /// The harness's sample (DEBUG), else the live controllers.
    var sampleSource: CourseLessonsSource?

    @State private var sidebarCache = DerivedValueCache<RecmanCourseSidebar.Inputs, RecmanCourseSidebar>()
    @State private var bulkCache = RecordingsPresentation.BulkActionCache()
    @State private var filter: CourseLessonFilter = .todo
    @State private var selection: Set<String> = []
    /// Lessons whose state changed during this visit: «Da fare» keeps them so a row does not
    /// vanish under the pointer the moment it is ticked.
    @State private var pinned: Set<String> = []
    @State private var addingLesson = false
    @State private var addingOwner: Int?
    @State private var deleting: RecmanRecording?
    @ShellSearchQuery private var query

    private var sidebar: RecmanCourseSidebar {
        sidebarCache.value(for: .init(courses: authentication.courses, enabledIDs: authentication.enabledCourseIDs, folders: authentication.courseFolders), compute: RecmanCourseSidebar.init)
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
        return CourseLessonsLive.source(authentication: authentication, recordings: recordings, courseID: courseID, name: name, key: entry?.key, bulkCache: bulkCache)
    }

    var body: some View {
        let source = source
        let snapshot = source.snapshot(query)
        let calendar = RecmanPresentation.calendar(timeZone: .current)
        let model = CourseLessonsModel.make(lessons: snapshot.lessons, filter: filter, query: query, pinned: pinned, hueIndex: hue,
                                            calendar: calendar, locale: BeepbarStyle.locale)
        GeometryReader { proxy in
            let gap = ComponentMetrics.courseGap
            let width = (proxy.size.width - gap * 3) / 2
            VStack(spacing: gap) {
                cover(model, snapshot, source)
                HStack(spacing: gap) {
                    pane { lessonsPane(model, snapshot, source) }.frame(width: width)
                    pane { materials }.frame(width: width)
                }
            }
            .padding(.horizontal, gap).padding(.bottom, gap)
        }
        .navigationSubtitle(fullName)
        .onAppear {
            authentication.seedWatchSummariesIfNeeded()
            recordings.pageAppeared()
            refresh()
            #if DEBUG
            if let sample = CourseLessonsSample.active { selection = sample.preselectedIDs(courseID: courseID) }
            #endif
        }
        .onDisappear { recordings.pageDisappeared() }
        .onChange(of: sidebar.keys) { refresh() }
        .onChange(of: showsBrowser) { refresh() }
        // A filter or a search that hides a selected lesson takes it off the selection.
        .onChange(of: model.shownIDs) { selection = CourseSelection.prune(selection, visible: model.shownIDs) }
        .modifier(ToolbarSearch(text: $query, prompt: tr("Cerca lezioni", "Search lessons"), isShown: !_query.isShared))
        .sheet(isPresented: $addingLesson) {
            AddWebexLessonSheet(courses: [], fixedCourse: (courseID, name), add: submitManualLesson)
        }
        .deleteLessonConfirmation($deleting) { recordings.deleteManualLesson($0) }
        // Esc clears the selection and Return plays the only selected lesson (the old table's
        // Return opened the player), without a visible control.
        .onKeyPress(.escape) {
            guard !selection.isEmpty else { return .ignored }
            selection = []
            return .handled
        }
        .onKeyPress(.return) {
            guard selection.count == 1, let id = selection.first else { return .ignored }
            source.play(id)
            return .handled
        }
    }

    private func refresh(force: Bool = false) {
        recordings.refresh(sidebar.keys, selected: entry?.key, force: force, showing: showsBrowser)
    }

    // MARK: Cover

    @ViewBuilder private func cover(_ model: CourseLessonsModel, _ snapshot: CourseLessonsSnapshot, _ source: CourseLessonsSource) -> some View {
        ComponentCourseCover(
            title: fullName, detail: "", hueIndex: hue,
            status: model.countsKnown ? (model.status.word, model.status.dot) : nil,
            meta: model.coverCounts + (snapshot.folderText.map { [$0] } ?? [])
        ) {
            if let title = model.ctaTitle, let target = model.target {
                if snapshot.access == .ready {
                    ComponentPlayButton(title: title, hueIndex: hue, variant: .cover) { source.play(target.id) }
                        .help(target.title)
                } else if snapshot.access != .signingIn {
                    // Playing needs the Polimi session: the button says so and starts the sign-in.
                    ComponentPlayButton(title: tr("Accedi con Polimi per riprodurre", "Sign in with Polimi to play"), hueIndex: hue, variant: .cover, loginRequired: true) { recordings.signIn() }
                }
                if let latest = model.markTarget {
                    ComponentPlayButton(title: tr("In aula", "In class"), hueIndex: hue, variant: .coverGlass) { mark([latest.id], source) }
                        .disabled(!latest.canEdit)
                        .help(tr("Seguita in aula: segna «\(latest.title)» come fatta", "Attended in class: mark “\(latest.title)” as done"))
                }
            }
        }
    }

    // MARK: Lessons

    private func lessonsPane(_ model: CourseLessonsModel, _ snapshot: CourseLessonsSnapshot, _ source: CourseLessonsSource) -> some View {
        VStack(spacing: 0) {
            ComponentPaneHeader(title: tr("Lezioni", "Lessons"), note: model.lessonCountText) {
                ComponentSegment(items: [.init(id: CourseLessonFilter.todo.rawValue, title: tr("Da fare", "To do")),
                                         .init(id: CourseLessonFilter.all.rawValue, title: tr("Tutte", "All"))],
                                 selection: Binding(get: { filter.rawValue }, set: { filter = CourseLessonFilter(rawValue: $0) ?? .todo; selection = [] }))
                IconButton(systemImage: "plus", label: tr("Aggiungi una lezione con un link Webex", "Add a lesson with a Webex link"), action: beginManualLesson)
                    .help(tr("Aggiungi una lezione con un link Webex (⌘N)", "Add a lesson with a Webex link (⌘N)"))
                    .disabled(!snapshot.canAddLesson)
                moreMenu(snapshot)
            }
            banners(snapshot)
            ZStack(alignment: .bottom) {
                content(model, snapshot, source)
                if !selection.isEmpty { selectionBar(model, source).padding(ComponentMetrics.courseGap) }
            }
            .frame(maxHeight: .infinity)
        }
    }

    /// Refresh and the course's bulk action, the two controls of today's page that the board's
    /// header has no place for. The tooltip keeps «Aggiornato …» and the spinner shows a load.
    private func moreMenu(_ snapshot: CourseLessonsSnapshot) -> some View {
        let help = tr("Aggiorna le registrazioni", "Refresh the recordings")
        let updated = snapshot.updatedAt.map { tr("Aggiornato \($0.relativeText)", "Updated \($0.relativeText)") }
        return Menu {
            Button(tr("Aggiorna le registrazioni", "Refresh the recordings")) { refresh(force: true) }
                .disabled(!snapshot.hasKey || snapshot.isLoading || snapshot.access != .ready)
            if let key = entry?.key {
                Button(snapshot.bulk.label.text) { recordings.toggleAllDone(key, courseID: courseID) }
                    .disabled(!snapshot.bulk.enabled)
            }
        } label: {
            ZStack {
                ProgressView().controlSize(.small).opacity(snapshot.isLoading ? 1 : 0)
                Image(systemName: "ellipsis").opacity(snapshot.isLoading ? 0 : 1)
            }
            .frame(width: ComponentMetrics.icon.width, height: ComponentMetrics.icon.height)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .fixedSize()
        .help(updated.map { help + "\n" + $0 } ?? help)
        .accessibilityLabel(tr("Altre azioni", "More actions"))
    }

    @ViewBuilder private func banners(_ snapshot: CourseLessonsSnapshot) -> some View {
        if let problem = recordings.studyProblem { RecordingsBanner(text: problem.text) }
        if case .needsSignIn(let problem?) = snapshot.access { RecordingsBanner(text: problem.message, systemImage: "wifi.exclamationmark") }
        if let problem = snapshot.listingProblem { RecordingsBanner(text: problem, systemImage: "wifi.exclamationmark") }
        if let problem = snapshot.openingProblem { RecordingsBanner(text: problem, systemImage: "play.slash") }
    }

    @ViewBuilder private func content(_ model: CourseLessonsModel, _ snapshot: CourseLessonsSnapshot, _ source: CourseLessonsSource) -> some View {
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
            Text(model.total == 0 ? tr("Ancora nessuna lezione.", "No lessons yet.")
                 : tr("Nessuna lezione da fare. Scegli «Tutte» per rivederle.", "Nothing left to do. Choose “All” to see every lesson."))
                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 12)
        }
    }

    private func list(_ model: CourseLessonsModel, _ source: CourseLessonsSource) -> some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: []) {
                ForEach(model.weeks) { week in
                    ComponentGroupHeader(title: week.title, note: week.note)
                    ForEach(week.rows) { row in
                        CourseLessonRow(model: row, isSelected: selection.contains(row.id),
                                        play: { source.play(row.id) },
                                        toggleDone: { toggle(row, source) },
                                        toggleWatchlist: { source.toggleWatchlist(row.id) })
                            // A double click opens the player; the click that starts it must not
                            // also toggle the selection a second time.
                            .onTapGesture(count: 2) { source.play(row.id) }
                            .onTapGesture { tap(row.id) }
                            .contextMenu {
                                RecordingMenuItems(entries: source.menu(row.id), perform: { item in
                                    if item == .deleteLesson { deleting = source.recording(row.id) } else { source.perform(item, row.id) }
                                })
                            }
                    }
                }
                // Room under the last row for the floating selection bar.
                Color.clear.frame(height: selection.isEmpty ? ComponentMetrics.courseGap : ComponentMetrics.selection.height + ComponentMetrics.courseGap * 2)
            }
            .padding(.horizontal, ComponentMetrics.row.horizontal)
        }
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
    }

    private func toggle(_ row: CourseLessonRowModel, _ source: CourseLessonsSource) {
        pinned.insert(row.id)
        source.setDone(row.id, !row.isDone)
    }

    private func mark(_ ids: [String], _ source: CourseLessonsSource) {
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
