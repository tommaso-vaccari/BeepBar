import AppKit
import SwiftUI
import BeepbarCore

/// Opens or shows a file clicked in Attività. Behind a protocol so tests never open real apps.
@MainActor protocol ActivityFileOpening {
    func open(_ url: URL)
    func reveal(_ url: URL)
}

/// The real one: the file's default app, or Finder with the file selected. When no app can open
/// the file (a `.pages` without Pages), it is shown in Finder instead of the click doing nothing;
/// macOS isn't asked to prompt for an app first. `launch` and `show` are seams for tests.
struct WorkspaceFileOpener: ActivityFileOpening {
    typealias Launch = (URL, @escaping @Sendable (Bool) -> Void) -> Void
    var launch: Launch = { url, completion in
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.promptsUserIfNeeded = false
        NSWorkspace.shared.open(url, configuration: configuration) { _, error in completion(error == nil) }
    }
    var show: @MainActor (URL) -> Void = { Finder.reveal($0) }

    func open(_ url: URL) {
        let show = show
        launch(url) { opened in
            guard !opened else { return }
            Task { @MainActor in show(url) }
        }
    }
    func reveal(_ url: URL) { show(url) }
}

/// Why a click on an Attività file did nothing, shown on its row.
enum ActivityItemProblem: Equatable {
    /// Not where BeepBar put it (moved, renamed, deleted, or replaced by a folder or a link).
    case missing
    /// macOS doesn't let BeepBar look at the file or a folder on the way.
    case unreadable
    /// The sync folder itself can't be reached (an unplugged disk, a moved folder).
    case folderUnavailable
    /// The sync database couldn't be read; this one can be temporary.
    case unavailable

    var message: String {
        switch self {
        case .missing: tr("Non è più dove BeepBar l’ha messo: forse l’hai spostato, rinominato o eliminato.", "It's no longer where BeepBar put it: you may have moved, renamed or deleted it.")
        case .unreadable: tr("BeepBar non ha il permesso di leggere questo file o la sua cartella.", "BeepBar isn't allowed to read this file or its folder.")
        case .folderUnavailable: tr("La cartella dei materiali non è raggiungibile: forse è su un disco scollegato o è stata spostata.", "The materials folder can't be reached: it may be on a disconnected disk or have been moved.")
        case .unavailable: tr("BeepBar non è riuscita a controllare questo file. Riprova tra poco.", "BeepBar couldn't check this file. Try again shortly.")
        }
    }
}

/// Opens nothing: the default for test controllers.
struct InertFileOpener: ActivityFileOpening {
    func open(_ url: URL) {}
    func reveal(_ url: URL) {}
}

/// Pending choices and the last synchronization's virtualized table.
///
/// Observation: the page observes the controller (it needs the summary, the course names and the
/// per-file problems) and nothing finer; rows are plain values (`ActivityTableRow`). The rows are
/// derived once per change of the summary (compared by identity, not file by file), the filter or
/// the course names through a `DerivedValueCache`, so a sync progress tick, a spinner flip or an
/// unrelated controller change re-evaluates the body but neither refilters nor rebuilds a row
/// list. The table itself builds only the rows in view, which replaces the old "Mostra altri"
/// paging.
///
/// Opening: a file opens from its row's own action (the button of the File cell, or Return and a
/// double click through the table's primary action), never from the selection. The selection
/// moves with the arrow keys, Select All and programmatically; opening on it launched a document
/// per row stepped over.
struct ActivityPage: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    let scrollRequest: ActivityScrollRequest?
    let openedToResolve: Bool
    let consumeRequest: (ActivityScrollRequest) -> Bool
    /// Told the file the selection stands for (one row with a file, else `nil`), so the app's
    /// File menu can open it or show it in Finder as the row's context menu does (issue #337).
    let selectionChanged: (ShellSelectedFile?) -> Void
    @State private var filter = ActivityFilter.all
    @State private var selection: String?
    @State private var rowsCache = DerivedValueCache<RowsInputs, [ActivityTableRow]>()

    /// `initialFilter` lets a test host the page already on a filter (the segmented control is
    /// the only other way to change it); the shell always opens on All.
    init(authentication: WeBeepAuthenticationController, initialFilter: ActivityFilter = .all,
         scrollRequest: ActivityScrollRequest? = nil, openedToResolve: Bool = false,
         consumeRequest: @escaping (ActivityScrollRequest) -> Bool = { _ in false },
         selectionChanged: @escaping (ShellSelectedFile?) -> Void = { _ in }) {
        self.authentication = authentication
        self.scrollRequest = scrollRequest
        self.openedToResolve = openedToResolve
        self.consumeRequest = consumeRequest
        self.selectionChanged = selectionChanged
        _filter = State(initialValue: initialFilter)
    }

    struct RowsInputs: Equatable {
        let summary: SyncSummaryIdentity
        let filter: ActivityFilter
        let courses: [RemoteCourseSummary]
    }

    var body: some View {
        ScrollViewReader { proxy in
            activityContent
                .onChange(of: scrollRequest, initial: true) { _, request in
                    guard let request, consumeRequest(request) else { return }
                    if request.target == .toResolve,
                       let firstChoiceID = authentication.conflicts.first?.id ?? authentication.remoteChanges.first?.id {
                        proxy.scrollTo(firstChoiceID, anchor: .top)
                    }
                    authentication.refreshConflicts()
                }
        }
        // Once in the window toolbar; in the page since the shell's toolbar became the window's
        // only one (`PageActionBar`, issue #337).
        .pageActions {
            if authentication.lastSyncSummary?.hasDetail == true {
                Picker(tr("Filtro", "Filter"), selection: $filter) {
                    ForEach(ActivityFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Button { authentication.refreshConflicts() } label: {
                Label(tr("Aggiorna file da risolvere", "Refresh files to resolve"), systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
            .help(tr("Aggiorna file da risolvere", "Refresh files to resolve"))
        }
    }

    /// Stacking the bounded list above the table keeps both in the detail's safe area when choices
    /// arrive mid-page. The last-sync table keeps its identity as the list appears and disappears.
    private var activityContent: some View {
        let showsPending = !authentication.conflicts.isEmpty || !authentication.remoteChanges.isEmpty
        let hasBothChoiceGroups = !authentication.conflicts.isEmpty && !authentication.remoteChanges.isEmpty
        return VStack(spacing: 0) {
            if showsPending {
                PendingChoicesView(authentication: authentication)
                    .frame(height: hasBothChoiceGroups ? 300 : 220)
                Divider()
            } else {
                if openedToResolve {
                    Label(tr("Nessun file da risolvere.", "Nothing to resolve."), systemImage: "checkmark.seal")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                }
                if let feedback = authentication.conflictChoiceFeedback {
                    PendingChoicesView.feedback(feedback.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                }
            }
            lastSync
                .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var lastSync: some View {
        if let summary = authentication.lastSyncSummary {
            // Ready as soon as the last-sync result is visible, including an empty filter.
            populated(summary: summary)
                .uiContentReady(.activity)
        } else {
            ContentUnavailableView(tr("Nessuna sincronizzazione recente", "No recent sync"), systemImage: "clock", description: Text(tr("Qui troverai i materiali arrivati con l’ultima sincronizzazione.", "Materials from the last sync will show up here.")))
        }
    }

    @ViewBuilder private func populated(summary: SyncCompletionSummary) -> some View {
        if summary.affectedCourses.isEmpty {
            ContentUnavailableView(tr("Nessun corso con nuovi materiali", "No courses with new materials"), systemImage: "checkmark.circle", description: Text(tr("Tutto era già aggiornato.", "Everything was already up to date.")))
        } else {
            let rows = rowsCache.value(for: RowsInputs(summary: SyncSummaryIdentity(summary), filter: filter, courses: authentication.courses)) { inputs in
#if DEBUG
                UIBodyProbe.hit?("ActivityRowsDerived")
#endif
                return ActivityTableModel.rows(summary: summary, filter: inputs.filter, courseNames: Dictionary(inputs.courses.map { ($0.id, CoursesTableModel.displayName(of: $0)) }, uniquingKeysWith: { first, _ in first }))
            }
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    SyncSummaryLabel(summary: summary)
                    Spacer(minLength: 0)
                }
                .font(.callout)
                .lineLimit(1)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label(tr("Niente in “\(filter.title)”", "Nothing under “\(filter.title)”"), systemImage: "line.3.horizontal.decrease.circle")
                    } actions: {
                        Button(tr("Mostra tutto", "Show All")) { filter = .all }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    activityTable(rows: rows, summary: summary)
                }
            }
        }
    }

    private func activityTable(rows: [ActivityTableRow], summary: SyncCompletionSummary) -> some View {
        let platform = authentication.selectedSite.platformName
        let problems = authentication.activityItemProblems
        // Formatted once for the page, not once per row: every row of a sync shares its time.
        let time = summary.completedAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(BeepbarStyle.locale))
        let firstID = rows.first?.id
        return Table(of: ActivityTableRow.self, selection: $selection) {
            TableColumn("") { row in
                ActivityIconCell(change: ActivityChange.of(row.row.content))
            }
            .width(24)
            TableColumn(tr("File", "File")) { row in
                ActivityFileCell(row: row, platform: platform, problem: Self.fileID(of: row.row.content).flatMap { problems[$0] }, open: { open(row, showInFinder: false) })
                    .uiContentReady(.expandedActivity, enabled: row.id == firstID)
            }
            .width(min: 190)
            TableColumn(tr("Corso", "Course")) { row in
                Text(row.courseName).foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 110, ideal: 220)
            TableColumn(tr("Modifica", "Change")) { row in
                Text(ActivityChange.of(row.row.content).title).lineLimit(1)
            }
            .width(min: 90, ideal: 130)
            TableColumn(tr("Ora", "Time")) { _ in
                Text(time).foregroundStyle(.secondary).monospacedDigit()
            }
            .width(min: 46, ideal: 60)
            .alignment(.trailing)
        } rows: {
            Section {
                ForEach(rows)
            } header: {
                // Quiet group label, smaller and lighter than the rows under it; a Table would
                // otherwise draw it semibold.
                Text(tr("Ultima sincronizzazione · \(summary.completedAt.shortText)", "Last sync · \(summary.completedAt.shortText)"))
                    .font(.callout)
                    .fontWeight(.regular)
                    .foregroundStyle(.secondary)
            }
        }
        .alternatingRowBackgrounds(.disabled)
        // The selection still only highlights; it is reported so the File menu can act on it.
        // On the rows too, so a filter that hides the selected row reports nothing selected.
        // Keyed by what the rows derive from (not the rows themselves), so a redraw costs one
        // comparison rather than a pass over every row.
        .onChange(of: SelectionReport(selection: selection, filter: filter, summary: SyncSummaryIdentity(summary)), initial: true) { _, report in
            selectionChanged(Self.selectedFile(report.selection, in: rows))
        }
        .onDisappear { selectionChanged(nil) }
        // The selection only highlights. Opening is the File cell's button, and the table's
        // primary action (Return, double click) for the keyboard.
        .contextMenu(forSelectionType: String.self) { ids in
            if ids.count == 1, let id = ids.first, let row = rows.first(where: { $0.id == id }), let name = Self.fileName(of: row.row.content) {
                if ActivityClickAction(filename: name) == .open {
                    Button(ActivityClickAction.open.title, systemImage: ActivityClickAction.open.systemImage) { open(row, showInFinder: false) }
                }
                Button(ActivityClickAction.showInFinder.title, systemImage: ActivityClickAction.showInFinder.systemImage) { open(row, showInFinder: true) }
            }
        } primaryAction: { ids in
            if ids.count == 1, let id = ids.first, let row = rows.first(where: { $0.id == id }) { open(row, showInFinder: false) }
        }
    }

    /// What the selection report depends on: the selected id and what decides the rows on screen.
    private struct SelectionReport: Equatable {
        let selection: String?
        let filter: ActivityFilter
        let summary: SyncSummaryIdentity
    }

    /// The file the selection stands for: the selected row, if it is on screen and has a file.
    nonisolated static func selectedFile(_ selection: String?, in rows: [ActivityTableRow]) -> ShellSelectedFile? {
        guard let selection, let row = rows.first(where: { $0.id == selection }),
              let id = fileID(of: row.row.content), let name = fileName(of: row.row.content) else { return nil }
        return ShellSelectedFile(id: id, name: name)
    }

    /// The remote id of the file a row stands for; nil for failures, which have nothing to open.
    nonisolated static func fileID(of content: ActivityRow.Content) -> String? {
        switch content {
        case .file(let item): item.id
        case .moved(let item): item.id
        case .courseFailure, .failed: nil
        }
    }

    nonisolated static func fileName(of content: ActivityRow.Content) -> String? {
        switch content {
        case .file(let item): item.name
        case .moved(let item): item.name
        case .courseFailure, .failed: nil
        }
    }

    /// Opens (or shows) the file of a row through the same controller call as before. False when
    /// the row has no file.
    @discardableResult private func open(_ row: ActivityTableRow, showInFinder: Bool) -> Bool {
        guard let id = Self.fileID(of: row.row.content), let name = Self.fileName(of: row.row.content) else { return false }
        Task { await authentication.openActivityItem(id: id, name: name, showInFinder: showInFinder) }
        return true
    }
}

private struct ActivityIconCell: View {
    let change: ActivityChange

    var body: some View {
        Image(systemName: change.systemImage)
            .foregroundStyle(tint)
            .accessibilityLabel(change.title)
    }

    private var tint: AnyShapeStyle {
        switch change {
        case .new: AnyShapeStyle(.tint)
        case .updated: AnyShapeStyle(Color.green)
        case .moved: AnyShapeStyle(.secondary)
        case .keptCopy, .failed, .courseFailure: AnyShapeStyle(Color.orange)
        }
    }
}

/// The File column: the name with its folder beside it, and under it whatever needs saying (why a
/// file stayed, why it could not be updated, why a click did nothing). A flat layout: the table
/// builds only the rows in view, and each one stays cheap.
private struct ActivityFileCell: View {
    let row: ActivityTableRow
    let platform: String
    let problem: ActivityItemProblem?
    /// What a click on the file does; the page's own open call.
    let open: () -> Void

    var body: some View {
#if DEBUG
        let _ = ActivityPageProbes.row?(row.id)
#endif
        if let name = ActivityPage.fileName(of: row.row.content) {
            // The row's action: the whole cell is the button, so a click anywhere on the name or
            // its notes opens the file as the old page's rows did. Plain style keeps the table's look.
            // `.help` before the hint: both end up as the accessibility help, and the later one wins.
            Button(action: open) { content }
                .buttonStyle(.plain)
                .help(help)
                .accessibilityHint(ActivityClickAction(filename: name).accessibilityHint)
        } else {
            content.help(help)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(title).lineLimit(1)
                Text(row.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if let problem {
                Text(problem.message).font(.caption).foregroundStyle(.orange).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var title: String {
        switch row.row.content {
        case .courseFailure: tr("Corso non raggiungibile", "Course could not be read")
        case .file(let item): item.name
        case .moved(let item): item.name
        case .failed(let item): item.name
        }
    }

    private var detail: String? {
        switch row.row.content {
        case .courseFailure(let failure): failure
        case .file: nil
        case .moved(let item): item.explanation(platform: platform)
        case .failed(let item): item.reason
        }
    }

    private var help: String {
        guard let name = ActivityPage.fileName(of: row.row.content) else { return detail ?? title }
        return ActivityClickAction(filename: name).help(for: name)
    }
}

/// What a click on an Attività file does, worded for the user: on hover, in the tooltip, for
/// VoiceOver and in the context menu. Derived from `ActivityFilePolicy.opensDirectly`, so a file
/// whose name is only shown in Finder is never labelled "Apri". It's a prediction from the name
/// alone: the click itself is decided against the disk (`ActivityFilePolicy.action`), so a
/// document the user made executable is still only shown in Finder even though it says "Apri".
/// The label can only err that way round, never promising Finder and then opening.
enum ActivityClickAction: Equatable {
    case open
    case showInFinder

    init(filename: String) {
        self = ActivityFilePolicy.opensDirectly(filename: filename) ? .open : .showInFinder
    }

    var title: String {
        switch self {
        case .open: tr("Apri", "Open")
        case .showInFinder: tr("Mostra nel Finder", "Show in Finder")
        }
    }

    var systemImage: String {
        switch self {
        case .open: "arrow.up.forward.square"
        case .showInFinder: "folder"
        }
    }

    func help(for name: String) -> String {
        switch self {
        case .open: tr("Apri “\(name)”", "Open “\(name)”")
        case .showInFinder: tr("Mostra “\(name)” nel Finder", "Show “\(name)” in Finder")
        }
    }

    var accessibilityHint: String {
        switch self {
        case .open: tr("Apre il file", "Opens the file")
        case .showInFinder: tr("Mostra il file nel Finder", "Shows the file in Finder")
        }
    }
}

private extension MovedSyncItem {
    /// Where the file went, or why it stayed. Built at display time so it follows a language switch.
    func explanation(platform: String) -> String {
        let place = folder.isEmpty ? tr("nella cartella del corso", "in the course folder") : tr("in “\(folder)”", "to “\(folder)”")
        switch outcome {
        case .moved:
            return tr("Spostato \(place), come su \(platform)", "Moved \(place), as on \(platform)")
        case .keptEdited:
            let location = folder.isEmpty ? tr("nella cartella del corso", "in the course folder") : tr("in “\(folder)”", "in “\(folder)”")
            return tr("Su \(platform) ora è \(location). L’hai modificato: scegli in Attività, sotto Da risolvere, se spostarlo", "Now \(location) on \(platform). You edited it: choose whether to move it under To resolve in Activity")
        }
    }
}

#if DEBUG
/// Counts real row construction in hosted regressions; absent from production Release builds.
@MainActor enum ActivityPageProbes {
    static var row: ((String) -> Void)?
}
#endif
