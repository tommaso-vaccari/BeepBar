import BeepbarEngine
import SwiftUI
import Combine
import BeepbarCore

/// Novità (#343): known pending choices first, followed by virtualized day groups. The only
/// refresh is today's controller refresh; neither drawing nor changing a filter reads files.
struct NewsScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var router: ShellRouter

    var body: some View {
        NewsContent(authentication: authentication, recordings: authentication.recordings, router: router)
    }
}

private struct NewsContent: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var router: ShellRouter
    @Environment(\.openLecture) private var openLecture
    @State private var tab = NewsTab.all.rawValue
    @State private var filter = ActivityFilter.all
    @State private var selection: String?
    @State private var cache = DerivedValueCache<Inputs, [NewsItem]>()
    @FocusState private var rowsFocused: Bool
    @State private var pendingCache = DerivedValueCache<PendingInputs, [NewsPending]>()
    @State private var lessonRevision = 0
    /// Cards that just left `pending`, kept `ResolveCardExit.lifetime` so they can play `rcout` before the
    /// cards after them jump up (the mockup's `leaveR`). Empty under Reduce Motion and for samples.
    @State private var departed: [Departed] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private struct Departed: Equatable { let entry: NewsPending; let index: Int }
    private struct PendingInputs: Equatable {
        let conflicts: [ConflictRecord]
        let changes: [RemoteChange]
    }
    @State private var lessonCache = DerivedValueCache<LessonInputs, [LessonValue]>()
    @State private var groupCache = DerivedValueCache<GroupInputs, Projection>()

    private typealias LessonValue = (item: NewsItem, recording: RecmanRecording)
    private struct LessonInputs: Equatable {
        let revision: Int
        let courses: [RemoteCourseSummary]
        let site: String
        let locale: String
    }
    private struct GroupInputs: Equatable {
        let materials: Inputs
        let lessons: LessonInputs
        let tab: NewsTab
        let filter: ActivityFilter
        let day: Date
        let timeZone: String
    }
    private struct Projection {
        let groups: [NewsGroup]
        let items: [NewsItem]
        let visible: [NewsItem]
        let ids: [String]
        let fileCount: Int
        let lessonCount: Int
        let links: [Int64: ShellCourseLink]
    }

    private struct Inputs: Equatable {
        let summary: SyncSummaryIdentity?
        let courses: [RemoteCourseSummary]
        let platform: String
        let locale: String
    }

    private var sample: Bool {
#if DEBUG
        NewsSample.isActive
#else
        false
#endif
    }
    private var summary: SyncCompletionSummary? {
#if DEBUG
        if sample { return NewsSample.summary }
#endif
        return authentication.lastSyncSummary
    }
    private var materialInputs: Inputs {
        Inputs(summary: summary.map(SyncSummaryIdentity.init), courses: authentication.courses,
               platform: authentication.selectedSite.platformName, locale: BeepbarStyle.locale.identifier)
    }
    private var lessonInputs: LessonInputs {
        LessonInputs(revision: lessonRevision, courses: authentication.courses,
                     site: authentication.selectedSite.id, locale: BeepbarStyle.locale.identifier)
    }
    private var materials: [NewsItem] {
#if DEBUG
        if sample { return NewsSample.items }
#endif
        return cache.value(for: materialInputs) { inputs in
            NewsModel.materials(summary: summary, courseNames: Dictionary(inputs.courses.map {
                ($0.id, CoursesTableModel.displayName(of: $0))
            }, uniquingKeysWith: { first, _ in first }), platform: inputs.platform)
        }
    }
    private var pending: [NewsPending] {
#if DEBUG
        if sample { return NewsSample.pending }
#endif
        return pendingCache.value(for: PendingInputs(conflicts: authentication.conflicts, changes: authentication.remoteChanges)) { input in
            NewsPending.list(conflicts: input.conflicts, changes: input.changes)
        }
    }
    /// `pending` with the cards that are still leaving put back where they were.
    private var displayedPending: [NewsPending] {
        var list = pending
        for gone in departed.sorted(by: { $0.index < $1.index }) where !list.contains(where: { $0.id == gone.entry.id }) {
            list.insert(gone.entry, at: min(gone.index, list.count))
        }
        return list
    }
    private func hold(removed old: [NewsPending], now new: [NewsPending]) {
        guard !reduceMotion, !sample else { return }
        let kept = Set(new.map(\.id))
        let gone = old.enumerated().filter { !kept.contains($0.element.id) }.map { Departed(entry: $0.element, index: $0.offset) }
        guard !gone.isEmpty else { return }
        departed += gone
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(ResolveCardExit.lifetime))
            departed.removeAll { held in gone.contains { $0.entry.id == held.entry.id } }
        }
    }
    private var links: [ShellCourseLink] {
#if DEBUG
        if sample { return NewsSample.links }
#endif
        return ShellSidebarModel.groups(courses: authentication.courses.map { ($0.id, $0.displayName) },
                                        enabledIDs: Set(authentication.courses.map(\.id)),
                                        chosen: authentication.resolvedCourseHues(for: authentication.courses.map(\.id))).synced
    }
    /// Existing, already loaded archive and linked recordings only. No listing is requested.
    private var lessons: [LessonValue] {
        lessonCache.value(for: lessonInputs) { _ in makeLessons() }
    }
    private func makeLessons() -> [LessonValue] {
        guard !sample, recordings.isEnabled else { return [] }
        return authentication.courses.flatMap { course in
            let archive = RecmanCourseKey(course: course).flatMap { recordings.listing(for: $0)?.recordings } ?? []
            let list = archive + recordings.manualLessons.recordings(courseID: course.id)
            let numbers = RecmanPresentation.numbers(list)
            return list.filter { recordings.isNew($0) }.map { recording in
                let identity = RecordingsStudyState.identity(recording)
                return (NewsItem(id: "lesson/\(identity)", courseID: course.id,
                    title: tr("Lezione \(numbers[recording.id] ?? 0) · \(RecmanPresentation.title(recording))",
                              "Lesson \(numbers[recording.id] ?? 0) · \(RecmanPresentation.title(recording))"),
                    subtitle: recording.recordedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(BeepbarStyle.locale)),
                    date: recording.recordedAt, activity: nil, lessonID: identity), recording)
            }
        }
    }

    var body: some View {
        let lessonValues = lessons
        let currentTab = NewsTab(rawValue: tab) ?? .all
        let calendar = PreviewClock.calendar
        let now = PreviewClock.now
        let key = GroupInputs(materials: materialInputs, lessons: lessonInputs, tab: currentTab, filter: filter,
                              day: calendar.startOfDay(for: now), timeZone: calendar.timeZone.identifier)
        // Relevant publishers invalidate lessonRevision. Progress, selection and spinner redraws
        // reuse these projections, including their flattened IDs, without walking every row.
        let projection = groupCache.value(for: key) { _ in
            let items = materials + lessonValues.map(\.item)
            let groups = NewsModel.groups(items: items, tab: currentTab, filter: filter, calendar: calendar)
            let visible = groups.flatMap(\.items)
            return Projection(groups: groups, items: items, visible: visible, ids: visible.map(\.id),
                              fileCount: NewsModel.fileCount(items), lessonCount: items.filter(\.isLesson).count,
                              links: Dictionary(links.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
        }
        let items = projection.items
        let groups = projection.groups
        let visible = projection.visible
        ScrollViewReader { proxy in
            VStack(spacing: NewsMetrics.gap) {
                HStack(spacing: ComponentMetrics.paneHeader.gap) {
                    ComponentSegment(items: NewsTab.allCases.map { value in
                        ComponentSegment.Item(id: value.rawValue, title: value.title, count: count(value, projection: projection), warning: value == .resolve)
                    }, selection: $tab)
                    Spacer(minLength: 0)
                    if let summary {
                        let at = authentication.lastSyncAt ?? summary.completedAt
                        Text(tr("Ultima sincronizzazione: \(Self.lastSyncText(at))", "Last sync: \(Self.lastSyncText(at))"))
                            .font(.system(size: NewsMetrics.metaFont)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    }
                    // Filter and refresh used to sit in a separate page-actions row that pushed the tabs
                    // 38 pt below the board; they live on the tab row now, keeping both functions.
                    ComponentMenuButton.pill(title: filter.title, systemImage: "line.3.horizontal.decrease.circle", items: {
                        ActivityFilter.allCases.map { value in ComponentMenu.Item(id: "\(value)", title: value.title, checked: filter == value, action: { filter = value }) }
                    })
                    Button {
                        if !sample { authentication.refreshConflicts() }
                    } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(BeepbarButtonStyle())
                        .help(tr("Aggiorna file da risolvere", "Refresh files to resolve"))
                        .accessibilityLabel(tr("Aggiorna file da risolvere", "Refresh files to resolve"))
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: NewsMetrics.gap) {
                        if currentTab == .all || currentTab == .resolve {
                            pendingBlock.id("news-to-resolve")
                        }
                        if currentTab != .resolve {
                            ComponentSurface {
                                LazyVStack(spacing: 0) {
                                    if let summary {
                                        // Keep totals, incomplete/failure state and the original summary wording reachable.
                                        SyncSummaryLabel(summary: summary)
                                            .font(.system(size: NewsMetrics.metaFont))
                                            .padding(NewsMetrics.scrollInset)
                                    }
                                    if groups.isEmpty {
                                        empty(NewsModel.empty(hasSync: summary != nil, items: items, visible: groups, tab: currentTab))
                                    }
                                    ForEach(groups) { group in
                                        ComponentGroupHeader(title: group.title(now: now, calendar: calendar), note: "\(group.items.count)")
                                        ForEach(Array(group.items.enumerated()), id: \.element.id) { rowIndex, item in
                                            NewsMaterialRow(item: item, link: projection.links[item.courseID],
                                                selected: selection == item.id,
                                                problem: item.file.flatMap { authentication.activityItemProblems[$0.id]?.message },
                                                time: item.timeText(now: now, calendar: calendar),
                                                open: { open(item, lessons: lessonValues) }, reveal: { open(item, finder: true, lessons: lessonValues) },
                                                course: { router.go(.course(item.courseID)) })
                                                .pageEntrance(index: rowIndex)
                                                .contentShape(Rectangle())
                                                .onTapGesture(count: 2) { open(item, lessons: lessonValues) }
                                                .onTapGesture { selection = item.id; rowsFocused = true }
                                                .id(item.id)
                                        }
                                    }
                                }.padding(.horizontal, NewsMetrics.scrollInset).padding(.bottom, NewsMetrics.scrollInset)
                                    .padding(.top, NewsMetrics.scrollTop)
                            }
                            .uiContentReady(.activity, enabled: summary != nil)
                        }
                    }
                }
                .focusable().focusEffectDisabled().focused($rowsFocused)
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    selection = NewsModel.nextSelection(selection, step: press.key == .upArrow ? -1 : 1, items: visible)
                    if let selection { proxy.scrollTo(selection) }
                    return .handled
                }
                .onKeyPress(.return) {
                    if let item = visible.first(where: { $0.id == selection }) { open(item, lessons: lessonValues) }
                    return .handled
                }
            }
            .onChange(of: router.activityScrollRequest, initial: true) { _, request in
                guard let request, router.consumeActivityRequest(request) else { return }
                if request.target == .toResolve {
                    tab = NewsTab.resolve.rawValue
                    proxy.scrollTo("news-to-resolve", anchor: .top)
                }
                if request.target == .files { tab = NewsTab.files.rawValue }
                if !sample { authentication.refreshConflicts() }
            }
        }
        // The card a choice resolved leaves through `rcout` instead of vanishing (see `departed`).
        .onChange(of: pending) { old, new in hold(removed: old, now: new) }
        .padding(NewsMetrics.contentInsets)
        // Subscribe only to sources that change the already-loaded lesson list or newness.
        // Recordings playback/opening publications must not invalidate either projection.
        .onReceive(recordings.$listings) { _ in lessonRevision += 1 }
        .onReceive(recordings.$storedManualLessons) { _ in lessonRevision += 1 }
        .onReceive(recordings.$isEnabled) { _ in lessonRevision += 1 }
        .onChange(of: key, initial: true) { _, _ in
            let ids = projection.ids
            if let selection, !ids.contains(selection) { self.selection = nil }
            reportSelection(in: visible)
        }
        .onChange(of: selection) { _, _ in reportSelection(in: visible) }
        .onDisappear { router.selectedActivityFile = nil }
    }

    /// «oggi alle 10:42» / «ieri alle 10:42» as the board writes it, the abbreviated date after that.
    private static func lastSyncText(_ date: Date) -> String {
        let calendar = PreviewClock.calendar
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(BeepbarStyle.locale))
        if calendar.isDate(date, inSameDayAs: PreviewClock.now) { return tr("oggi alle \(time)", "today at \(time)") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: PreviewClock.now), calendar.isDate(date, inSameDayAs: yesterday) { return tr("ieri alle \(time)", "yesterday at \(time)") }
        return date.shortText
    }

    private func count(_ tab: NewsTab, projection: Projection) -> Int? {
        let value: Int
        switch tab {
        case .all: return nil
        case .files: value = projection.fileCount
        case .lessons: value = projection.lessonCount
        case .resolve: value = pending.count + (sample ? 1 : 0)
        }
        return value > 0 ? value : nil
    }

    @ViewBuilder private var pendingBlock: some View {
        if !displayedPending.isEmpty || sample {
            // The board has no heading here; retain the guarantee and failed-choice feedback.
            if !sample {
                Text(tr("La versione remota è conservata separatamente: nessun file locale viene mai sovrascritto senza una tua scelta.", "The remote version is kept separately: no local file is ever overwritten without your choice."))
                    .font(.system(size: NewsMetrics.metaFont)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            }
            if let feedback = authentication.conflictChoiceFeedback { Label(feedback.text, systemImage: "exclamationmark.triangle").foregroundStyle(BeepbarStyle.Tokens.warnInk.color) }
            NewsCardGrid {
#if DEBUG
                if sample { NewsSample.conflictCard }
#endif
                ForEach(displayedPending) { entry in
                    NewsPendingCard(pending: entry, platform: authentication.selectedSite.platformName,
                        locked: authentication.resolvingConflictID != nil || authentication.resolvingRemoteChangeID != nil
                            || authentication.renamingCourseID != nil || authentication.organizeMoveInProgress,
                        resolving: authentication.resolvingConflictID == entry.id || authentication.resolvingRemoteChangeID == entry.id,
                        resolveConflict: { record, action in if !sample { authentication.resolve(record, with: action) } },
                        resolveRemote: { record, action in if !sample { authentication.resolve(record, with: action) } },
                        reveal: {
                            if !sample, let root = authentication.rootURL { Finder.reveal(root.appending(path: entry.path.value)) }
                        }, hueIndex: links.first { link in
                            if case .remote(let record) = entry { return link.id == record.courseID }
                            return link.abbreviation == entry.path.components.first || link.name == entry.path.components.first
                        }?.hueIndex ?? 0)
                    .modifier(ResolveCardExit(leaving: departed.contains { $0.entry.id == entry.id }, last: displayedPending.count == 1))
                }
            }
            if pending.contains(where: { if case .remote = $0 { return true }; return false }) {
                NewsPendingFooter()
            }
        } else {
            if router.openedToResolve || tab == NewsTab.resolve.rawValue {
                ComponentGroupHeader(title: tr("Nessun file da risolvere.", "Nothing to resolve."))
            }
            if let feedback = authentication.conflictChoiceFeedback { Label(feedback.text, systemImage: "exclamationmark.triangle").foregroundStyle(BeepbarStyle.Tokens.warnInk.color) }
        }
    }

    @ViewBuilder private func empty(_ state: NewsModel.Empty) -> some View {
        switch state {
        case .noSync:
            PagePlaceholder(tr("Nessuna sincronizzazione recente", "No recent sync"), systemImage: "clock",
                description: Text(tr("Qui troverai i materiali arrivati con l’ultima sincronizzazione.", "Materials from the last sync will show up here.")))
        case .upToDate:
            PagePlaceholder(tr("Nessun corso con nuovi materiali", "No courses with new materials"), systemImage: "checkmark.circle",
                description: Text(tr("Tutto era già aggiornato.", "Everything was already up to date.")))
        case .noLessons:
            PagePlaceholder(tr("Nessuna lezione nuova", "No new lessons"), systemImage: "play.rectangle",
                description: Text(tr("Qui troverai le nuove lezioni disponibili.", "New available lessons will show up here.")))
        case .filtered:
            PagePlaceholder {
                Label(tr("Niente in “\(filter.title)”", "Nothing under “\(filter.title)”"), systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                ComponentButton(title: tr("Mostra tutto", "Show All")) { filter = .all; tab = NewsTab.all.rawValue }
            }
        case .none: EmptyView()
        }
    }

    private func reportSelection(in items: [NewsItem]) {
        router.selectedActivityFile = items.first { $0.id == selection }?.file
    }
    /// Same guarded opening path as Activity, including script/unknown-type Finder fallback.
    private func open(_ item: NewsItem, finder: Bool = false, lessons: [(item: NewsItem, recording: RecmanRecording)]) {
        selection = item.id
        guard !sample else { return }
        if let file = item.file {
            Task { await authentication.openActivityItem(id: file.id, name: file.name, showInFinder: finder) }
        } else if let lesson = lessons.first(where: { $0.item.id == item.id }) {
            NewsScreen.playLesson(access: recordings.access, signIn: { recordings.signIn() }) {
                if let openLecture { openLecture(lesson.recording, item.courseID) }
                else { recordings.play(lesson.recording) }
            }
        }
    }
}

extension NewsScreen {
    /// Home's rule for a lesson (`HomeLive.play`): an expired Polimi session starts the sign-in.
    /// News has no sign-in banner, so doing nothing left the button dead (#918 A11-F02).
    static func playLesson(access: RecordingsAccess, signIn: () -> Void, play: () -> Void) {
        if case .needsSignIn = access { signIn() } else if access == .ready { play() }
    }
}
