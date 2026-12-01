import SwiftUI
import BeepbarCore

/// Title and icon when the toolbar has room, the icon alone otherwise. The title stays the
/// button's accessibility label either way (`.iconOnly` keeps it), and each button keeps its help.
private struct ToolbarLabelStyle: LabelStyle {
    let showsTitle: Bool
    func makeBody(configuration: Configuration) -> some View {
        if showsTitle { Label(configuration).labelStyle(.titleAndIcon) } else { Label(configuration).labelStyle(.iconOnly) }
    }
}

/// The Courses page: a native table of the courses, split into the ones that sync and the ones
/// that do not. Title, subtitle, the automatic-sync menu, Sync Now, refresh and search live in the
/// window's toolbar (the shell sets the title and subtitle).
///
/// Observation: this page observes the controller, as the hero card did, and nothing finer. The
/// sync progress is observed only by `SyncProgressLine`, so a progress tick re-renders that line
/// and no row. Rows are plain values (`CourseTableRow`); the sections are derived through a
/// `DerivedValueCache`, so an unchanged input costs one equality check instead of a rebuild.
struct HomePage: View {
    enum NextStep { case none, signIn, enableCourse }
    /// Suppress prompts while the list is being confirmed and when sync is ready.
    nonisolated static func nextStep(loading: Bool, signedIn: Bool, courseCount: Int, enabledCount: Int) -> NextStep {
        guard !loading else { return .none }
        if !signedIn { return .signIn }
        if courseCount > 0 && enabledCount == 0 { return .enableCourse }
        return .none
    }
    @ObservedObject var authentication: WeBeepAuthenticationController
    let open: (ShellPage) -> Void
    @State private var organizingCourse: RemoteCourseSummary?
    @State private var editingCourseID: Int64?
    @State private var query = ""
    @State private var selection = Set<Int64>()
    @State private var notSyncingExpanded = false
    @State private var showAbandonConfirmation = false
    @State private var sectionsCache = DerivedValueCache<SectionInputs, CourseTableSections>()
    /// Whether the page is wide enough for the toolbar buttons to carry their titles. A Bool on
    /// purpose: only crossing the threshold re-evaluates the body, not every pixel of a resize.
    /// Starts icon-only so the first frame can never push the search field out of the toolbar.
    @State private var toolbarShowsLabels = false

    /// The toolbar's titled buttons ("Sincronizza ora" / "Ferma", the automatic-sync cadence)
    /// need room: below this page width they turn icon-only, so the search field never
    /// falls into the toolbar's overflow menu (it must stay visible at the 820 pt window minimum).
    ///
    /// The width measured is the page's (the window minus the sidebar), not the window's: the
    /// trailing toolbar items share the title bar with the title and subtitle, and a collapsed
    /// sidebar frees room for the labels while an open one takes it. Chosen empirically on the
    /// real window with the Italian captions (the longest: "Sincronizza ora", the cadence): with
    /// titles on, the search field was lost at page widths up to 740 pt (window 980 pt with the
    /// 240 pt sidebar) and present from 760 pt; 820 pt adds a margin for longer subtitles and
    /// cadences. Re-measure it if a caption or a toolbar item is added.
    nonisolated static let toolbarLabelsMinimumWidth: CGFloat = 820
    nonisolated static func showsToolbarLabels(width: CGFloat) -> Bool { width >= toolbarLabelsMinimumWidth }

    /// Everything the two sections depend on, cheap to compare: the cache is asked on every body
    /// evaluation, so an input that walked every file of the last sync would cost a pass per
    /// redraw. An input left out would be a stale-display bug: the folders come from
    /// `courseFolders` (and the defaults the controller derives from the course list and from
    /// them), the statuses from the last summary, stood for by its identity.
    struct SectionInputs: Equatable {
        let courses: [RemoteCourseSummary]
        let enabled: Set<Int64>
        let courseFolders: [Int64: String]
        let summary: SyncSummaryIdentity?
        let query: String
    }

    var body: some View {
#if DEBUG
        let _ = UIBodyProbe.hit?("HomePage")
#endif
        let sections = derivedSections()
        let notSyncingLatched = CoursesTableModel.notSyncingLatch(current: notSyncingExpanded, syncingCount: sections.syncing.count, notSyncingCount: sections.notSyncing.count, query: query)
        VStack(spacing: 0) {
            statusLines(sections: sections)
            content(sections: sections)
        }
        .onGeometryChange(for: Bool.self) { Self.showsToolbarLabels(width: $0.size.width) } action: { toolbarShowsLabels = $0 }
        // "Not syncing" opens by itself when nothing syncs and then stays open (see
        // `notSyncingLatch`): latch it as soon as that happens, and when the page appears.
        .onAppear { notSyncingExpanded = notSyncingLatched }
        .onChange(of: notSyncingLatched) { _, latched in
            if latched { notSyncingExpanded = true }
        }
        // The search field is the window's toolbar field. It stays visible while a query is
        // active, so a filter can never linger unseen.
        .modifier(ToolbarSearch(text: $query, prompt: tr("Cerca corsi", "Search courses"), isShown: CoursesTableModel.showsSearch(courseCount: authentication.courses.count, query: query)))
        .toolbar { toolbarContent }
        // A sync makes renames impossible; drop a pending edit instead of resurrecting it later.
        .onChange(of: authentication.isSyncActive) { _, active in
            if active { editingCourseID = nil }
        }
        .sheet(item: $organizingCourse) { course in
            ModuleDestinationsSheet(authentication: authentication, course: course)
        }
        .confirmationDialog(tr("Abbandonare lo spostamento del modulo?", "Abandon the module move?"), isPresented: $showAbandonConfirmation, titleVisibility: .visible) {
            Button(tr("Abbandona spostamento", "Abandon move"), role: .destructive) { authentication.abandonPendingModuleMoves() }
            Button(tr("Annulla", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("Nessun file viene spostato né eliminato: BeepBar registra dove si trova ogni file e il modulo mantiene la cartella precedente.", "No files are moved or deleted: BeepBar records where each file is and the module keeps its previous folder."))
        }
    }

    // MARK: Derivation

    private var enabledCount: Int {
        authentication.courses.reduce(0) { $0 + (authentication.isCourseEnabled($1) ? 1 : 0) }
    }

    private func derivedSections() -> CourseTableSections {
        let inputs = SectionInputs(
            courses: authentication.courses,
            enabled: authentication.enabledCourseIDs,
            courseFolders: authentication.courseFolders,
            summary: authentication.lastSyncSummary.map(SyncSummaryIdentity.init),
            query: query
        )
        // Built only when an input changed: the folders, the names and the statuses are worked out
        // here, once, and a redraw (a progress tick, a spinner) reuses the result.
        return sectionsCache.value(for: inputs) { inputs in
#if DEBUG
            UIBodyProbe.hit?("CourseSectionsDerived")
#endif
            let perCourse = authentication.lastSyncSummary?.perCourse
            var result = CourseTableSections()
            for course in inputs.courses {
                let folder = authentication.folder(for: course)
                guard CoursesTableModel.matches(course, folder: folder, query: inputs.query) else { continue }
                let enabled = inputs.enabled.contains(course.id)
                let row = CourseTableRow(
                    course: course,
                    name: CoursesTableModel.displayName(of: course),
                    codeLine: CoursesTableModel.codeLine(of: course),
                    folder: folder,
                    isEnabled: enabled,
                    status: CoursesTableModel.status(courseID: course.id, isEnabled: enabled, perCourse: perCourse)
                )
                if enabled { result.syncing.append(row) } else { result.notSyncing.append(row) }
            }
            return result
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        if authentication.accountState == .connected {
            ToolbarItem(placement: .primaryAction) { automaticMenu }
        }
        ToolbarItem(placement: .primaryAction) { primaryAction }
        ToolbarItem(placement: .primaryAction) { refreshButton }
    }

    /// Sync Now becomes Stop during a sync; labels make the action and cadence clear at a glance,
    /// while refresh stays icon-only.
    @ViewBuilder private var primaryAction: some View {
        if authentication.accountState != .connected {
            Button(tr("Accedi a \(authentication.selectedSite.platformName)", "Sign in to \(authentication.selectedSite.platformName)")) { authentication.startLogin() }
                .buttonStyle(.borderedProminent)
                .disabled(authentication.isAuthenticating || authentication.isVerifying)
        } else if authentication.isSyncActive {
            Button { authentication.cancelSynchronization() } label: {
                Label(tr("Ferma", "Stop"), systemImage: "stop.fill")
            }
            .buttonStyle(.borderedProminent)
            .labelStyle(ToolbarLabelStyle(showsTitle: toolbarShowsLabels))
            .keyboardShortcut(".", modifiers: .command)
            .help(tr("Ferma la sincronizzazione (⌘.)", "Stop syncing (⌘.)"))
        } else {
            Button { authentication.synchronizeNow() } label: {
                Label(tr("Sincronizza ora", "Sync Now"), systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.borderedProminent)
            .labelStyle(ToolbarLabelStyle(showsTitle: toolbarShowsLabels))
            .keyboardShortcut("r", modifiers: .command)
            .help(authentication.enabledCourseIDs.isEmpty ? tr("Attiva almeno un corso", "Enable at least one course") : tr("Sincronizza ora (⌘R)", "Sync now (⌘R)"))
            .disabled(!authentication.canSynchronize)
        }
    }

    /// The cadence, readable at a glance and changeable in place. Independent from the sync
    /// button, so it stays usable when a sync isn't possible (no course enabled, loading…).
    private var automaticMenu: some View {
        Menu {
            Picker(tr("Controllo automatico", "Automatic check"), selection: automaticMode) {
                Text(tr("Solo manuale", "Manual only")).tag(0)
                ForEach(AutomaticSyncOption.allCases) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(automaticCaption, systemImage: "clock")
        }
        .labelStyle(ToolbarLabelStyle(showsTitle: toolbarShowsLabels))
        .disabled(authentication.isSyncActive)
        .help(tr("Frequenza del controllo automatico in background", "How often to check automatically in the background"))
    }

    private var automaticCaption: String {
        guard authentication.automaticSyncEnabled else { return tr("Solo manuale", "Manual only") }
        return AutomaticSyncOption(rawValue: authentication.automaticSyncInterval)?.title ?? tr("Automatico", "Automatic")
    }

    private var automaticMode: Binding<Int> {
        Binding(
            get: { authentication.automaticSyncEnabled ? authentication.automaticSyncInterval : 0 },
            set: { interval in
                authentication.setAutomaticSync(enabled: interval != 0, interval: interval == 0 ? nil : interval)
            }
        )
    }

    private var refreshButton: some View {
        Button { authentication.loadCourses() } label: {
            if authentication.isLoadingCourses {
                ProgressView().controlSize(.small)
            } else {
                Label(tr("Aggiorna corsi", "Refresh courses"), systemImage: "arrow.clockwise")
            }
        }
        .help(tr("Aggiorna l’elenco dei corsi", "Refresh the course list"))
        .accessibilityLabel(tr("Aggiorna corsi", "Refresh courses"))
        .disabled(authentication.accountState != .connected || authentication.isLoadingCourses || authentication.isSyncActive)
    }

    // MARK: Lines above the table

    /// Slim inline lines: what is relevant right now, in order. None of them is a card.
    @ViewBuilder private func statusLines(sections: CourseTableSections) -> some View {
        let lines = VStack(alignment: .leading, spacing: 8) {
            if let error = authentication.courseLoadError {
                InlineBanner(text: error.text, systemImage: "wifi.exclamationmark", tint: .red)
            }
            if let feedback = authentication.authenticationFeedback {
                InlineBanner(text: feedback.text, systemImage: "exclamationmark.triangle", tint: .orange)
            }
            if authentication.isAuthenticating || authentication.isVerifying {
                ProgressView(tr("Accesso in corso…", "Signing in…"))
                    .controlSize(.small)
            }
            if let pause = authentication.visibleDataSaverPause {
                InlineBanner(text: pause.title + " · " + pause.detail, systemImage: "pause.circle", tint: .secondary)
            }
            if !authentication.conflicts.isEmpty || !authentication.remoteChanges.isEmpty {
                InlineBanner(text: conflictsBannerText, systemImage: "exclamationmark.triangle.fill", tint: .orange, actionTitle: tr("Risolvi", "Resolve")) { open(.resolveActivity) }
            }
            if authentication.recoveryBlocked && authentication.hasPendingModuleMoves {
                InlineBanner(text: authentication.syncState.detail, systemImage: "exclamationmark.circle", tint: .red, actionTitle: tr("Abbandona spostamento…", "Abandon move…")) { showAbandonConfirmation = true }
                    .disabled(authentication.isSyncActive)
            }
            if Self.nextStep(loading: authentication.isLoadingCourses || authentication.isPreparingCourseList || authentication.isShowingSavedCourseList, signedIn: authentication.accountState == .connected, courseCount: authentication.courses.count, enabledCount: enabledCount) == .enableCourse {
                Text(tr("Attiva almeno un corso con l’interruttore per iniziare a sincronizzare.", "Turn on at least one course using its switch to start syncing."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if case .saved(let savedAt) = authentication.courseListFreshness, !authentication.courses.isEmpty {
                savedListLabel(savedAt)
            }
            if authentication.accountState == .connected, !authentication.courses.isEmpty {
                syncLine
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        lines
    }

    /// While a sync runs, its progress (observed by the line itself); otherwise the last result
    /// with a way to the details, or what the state says when there is no result yet. Under a
    /// Data Saver pause only the time of the last result shows (`.pausedSince`).
    @ViewBuilder private var syncLine: some View {
        switch CoursesTableModel.syncLine(isSyncActive: authentication.isSyncActive, hasSummary: authentication.lastSyncSummary != nil, dataSaverPauseVisible: authentication.visibleDataSaverPause != nil) {
        case .progress:
            SyncProgressLine(progressStore: authentication.progressStore)
        case .summary:
            if let summary = authentication.lastSyncSummary {
                HStack(spacing: 10) {
                    SyncSummaryLabel(summary: summary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if summary.hasDetail {
                        Button { open(.activity) } label: {
                            HStack(spacing: 2) {
                                Text(tr("Dettagli", "Details"))
                                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                            }
                        }
                        .buttonStyle(.link)
                        // The summary gives way, never this button: at the narrow window the text
                        // ends in "…" and Dettagli stays whole.
                        .fixedSize()
                        .layoutPriority(1)
                        .help(tr("Vedi cosa è arrivato, corso per corso", "See what arrived, course by course"))
                    }
                }
                .font(.callout)
            }
        case .pausedSince:
            if let summary = authentication.lastSyncSummary {
                Label {
                    Text(SyncSummaryLine.headline(completedAt: summary.completedAt, now: Date(), calendar: .current, locale: BeepbarStyle.locale))
                } icon: {
                    Image(systemName: "checkmark")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            }
        case .detail:
            Text(authentication.syncState.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        case .none:
            EmptyView()
        }
    }

    // The .conflicts headline already states the count; the banner then only says what to do.
    private var conflictsBannerText: String {
        if case .conflicts = authentication.syncState { return tr("Scegli quale versione tenere per ogni file.", "Choose which version to keep for each file.") }
        let count = authentication.conflicts.count
        if count == 0 {
            let changes = authentication.remoteChanges.count
            let platform = authentication.selectedSite.platformName
            return changes == 1 ? tr("1 file spostato o rimosso su \(platform) aspetta una tua scelta.", "1 file moved or removed on \(platform) needs your choice.") : tr("\(changes) file spostati o rimossi su \(platform) aspettano una tua scelta.", "\(changes) files moved or removed on \(platform) need your choice.")
        }
        return count == 1 ? tr("1 file ha due versioni: scegli quale tenere.", "1 file has two versions: choose which to keep.") : tr("\(count) file hanno due versioni: scegli quali tenere.", "\(count) files have two versions: choose which to keep.")
    }

    /// Says the list on screen is the one saved at an earlier launch, from when, and whether
    /// Moodle is being asked for the current one (#98). Gone as soon as Moodle confirms the list.
    private func savedListLabel(_ savedAt: Date) -> some View {
        let site = authentication.selectedSite.platformName
        // A clock moved back a little leaves the date ahead of now: "now", not "in 2 hours".
        let when = min(savedAt, Date()).relativeText
        let text = authentication.isLoadingCourses || authentication.isPreparingCourseList
            ? tr("Elenco salvato \(when) · aggiornamento in corso…", "List saved \(when) · refreshing…")
            : tr("Elenco salvato \(when), non ancora confermato da \(site).", "List saved \(when), not yet confirmed by \(site).")
        return Label(text, systemImage: "clock.arrow.circlepath")
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(tr("I corsi mostrati sono quelli dell’ultimo aggiornamento riuscito. Ogni sincronizzazione chiede comunque a \(site) l’elenco attuale.", "These are the courses from the last successful refresh. Every sync still asks \(site) for the current list."))
    }

    // MARK: Table

    @ViewBuilder private func content(sections: CourseTableSections) -> some View {
        if authentication.courses.isEmpty {
            emptyCourses
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if sections.isEmpty {
            ContentUnavailableView {
                Label(tr("Nessun corso trovato", "No courses found"), systemImage: "magnifyingglass")
            } description: {
                Text(tr("Nessun corso corrisponde a “\(query)”.", "No course matches “\(query)”."))
            } actions: {
                Button(tr("Cancella ricerca", "Clear search")) { query = "" }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            courseTable(sections: sections)
        }
    }

    private func courseTable(sections: CourseTableSections) -> some View {
        let firstID = (sections.syncing.first ?? sections.notSyncing.first)?.id
        // The "Not syncing" disclosure: see `CoursesTableModel.notSyncingLatch`.
        let notSyncingBinding = Binding(
            get: { CoursesTableModel.notSyncingIsOpen(latched: notSyncingExpanded, query: query, syncingCount: sections.syncing.count) },
            set: { notSyncingExpanded = $0 }
        )
        return Table(of: CourseTableRow.self, selection: $selection) {
            TableColumn(tr("Sincronizza", "Sync")) { row in
                Toggle(tr("Sincronizza \(row.course.displayName)", "Sync \(row.course.displayName)"), isOn: Binding(
                    get: { row.isEnabled },
                    set: { authentication.setCourse(row.course, enabled: $0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .disabled(!availability(of: row).toggle)
            }
            .width(min: 56, ideal: 60, max: 80)
            TableColumn(tr("Corso", "Course")) { row in
                CourseNameCell(name: row.name, codeLine: row.codeLine, isEnabled: row.isEnabled)
                    .uiContentReady(.courses, enabled: row.id == firstID)
            }
            .width(min: 140, ideal: 180)
            TableColumn(tr("Cartella", "Folder")) { row in
                CourseFolderCell(
                    row: row,
                    renameError: authentication.courseRenameErrors[row.id],
                    isEditing: editingCourseID == row.id,
                    setEditing: { editingCourseID = $0 ? row.id : nil },
                    clearError: { authentication.clearRenameError(for: row.course) },
                    rename: { authentication.renameFolder(for: row.course, to: $0) }
                )
            }
            .width(min: 90, ideal: 110, max: 260)
            TableColumn(tr("Stato", "Status")) { row in
                CourseStatusCell(status: row.status)
            }
            .width(min: 90, ideal: 110)
            TableColumn("") { row in
                HStack(spacing: 4) {
                    if authentication.renamingCourseID == row.id { ProgressView().controlSize(.small) }
                    Menu {
                        menuItems(for: row)
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .disabled(authentication.renamingCourseID == row.id)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel(tr("Azioni per \(row.course.displayName)", "Actions for \(row.course.displayName)"))
                }
            }
            .width(32)
        } rows: {
            if !sections.syncing.isEmpty {
                Section {
                    ForEach(sections.syncing)
                } header: {
                    SectionHeader(title: tr("In sincronizzazione", "Syncing"), count: sections.syncing.count)
                }
            }
            if !sections.notSyncing.isEmpty {
                Section(isExpanded: notSyncingBinding) {
                    ForEach(sections.notSyncing)
                } header: {
                    SectionHeader(title: tr("Non sincronizzati", "Not syncing"), count: sections.notSyncing.count)
                }
            }
        }
        // The board's table is plain: no stripes, in the rows or in the empty space below them.
        .alternatingRowBackgrounds(.disabled)
        // The row actions (rename, organize, show in Finder) act on one course: with several rows
        // selected the menu is empty instead of silently picking one of them.
        .contextMenu(forSelectionType: Int64.self) { ids in
            if ids.count == 1, let id = ids.first, let row = (sections.syncing + sections.notSyncing).first(where: { $0.id == id }) {
                menuItems(for: row)
            }
        }
    }

    private func availability(of row: CourseTableRow) -> CoursesTableModel.RowAvailability {
        CoursesTableModel.availability(
            courseID: row.id,
            renamingCourseID: authentication.renamingCourseID,
            isSyncActive: authentication.isSyncActive,
            isLoadingCourses: authentication.isLoadingCourses,
            isShowingSavedCourseList: authentication.isShowingSavedCourseList,
            recoveryBlocked: authentication.recoveryBlocked,
            isConnected: authentication.accountState == .connected,
            hasRoot: authentication.rootURL != nil
        )
    }

    // Menu actions only touch view-local @State or call into the controller the same way the
    // previous buttons did; nothing here bridges AppKit callbacks into the main actor.
    @ViewBuilder private func menuItems(for row: CourseTableRow) -> some View {
        // renameFolder() is a no-op during a sync, a blocked recovery, over a saved list or while
        // another rename runs; the course being renamed is locked (see `availability(courseID:…)`).
        let availability = availability(of: row)
        let renameDisabled = !availability.rename
        let organizeDisabled = !availability.organize
        let folderURL = authentication.rootURL?.appending(path: row.folder, directoryHint: .isDirectory)
        Button(tr("Rinomina cartella…", "Rename Folder…"), systemImage: "pencil") {
            authentication.clearRenameError(for: row.course)
            editingCourseID = row.id
        }
        .disabled(renameDisabled)
        Button(tr("Organizza cartelle…", "Organize Folders…"), systemImage: "folder.badge.gearshape") { organizingCourse = row.course }
            .disabled(organizeDisabled)
        Divider()
        Button(tr("Mostra nel Finder", "Show in Finder"), systemImage: "folder") {
            if let folderURL { Finder.reveal(folderURL) }
        }
        .disabled(folderURL == nil)
    }

    private var emptyCourses: some View {
        let site = authentication.selectedSite.platformName
        // While the window is still preparing the list (first opening, launch bootstrap not done
        // yet) the account state isn't known: no "connect" prompt or sign-in button meanwhile.
        let loading = authentication.isLoadingCourses || authentication.isPreparingCourseList
        let nextStep = Self.nextStep(loading: loading, signedIn: authentication.accountState == .connected, courseCount: 0, enabledCount: 0)
        let description: String? = if loading {
            nil
        } else if authentication.courseLoadError != nil {
            tr("Riprova con il pulsante di aggiornamento.", "Try again with the refresh button.")
        } else if nextStep != .signIn {
            tr("Nessun corso disponibile su \(site).", "No courses available on \(site).")
        } else {
            tr("Collega \(site) per caricare l’elenco dei corsi.", "Connect \(site) to load your course list.")
        }
        return ContentUnavailableView {
            Label(loading ? tr("Caricamento corsi…", "Loading courses…") : tr("Nessun corso caricato", "No courses loaded"), systemImage: "books.vertical")
        } description: {
            if loading { ProgressView().controlSize(.small) }
            else if let description { Text(description) }
        } actions: {
            if nextStep == .signIn {
                Button(tr("Accedi a \(site)", "Sign in to \(site)")) { authentication.startLogin() }
                    .disabled(authentication.isAuthenticating || authentication.isVerifying)
            }
        }
    }
}

// MARK: - Inline banner

/// A slim, non-modal line with an icon, a text and optionally one action. Not a card.
private struct InlineBanner: View {
    let text: String
    let systemImage: String
    var tint: Color = .orange
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage).foregroundStyle(tint)
            Text(text)
                .font(.callout)
                .lineLimit(3)
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 2) {
                        Text(actionTitle)
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    }
                }
                .buttonStyle(.link)
                .font(.callout)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// The only view observing `SyncProgressStore`, so progress ticks re-render this line and
/// nothing else.
private struct SyncProgressLine: View {
    @ObservedObject var progressStore: SyncProgressStore

    var body: some View {
        let progress = progressStore.progress
        VStack(alignment: .leading, spacing: 6) {
            if progress.total > 0 {
                ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            HStack {
                Text(WeBeepAuthenticationController.progressDetail(progress) ?? tr("Preparazione…", "Preparing…"))
                Spacer()
                if progress.installed > 0 {
                    Text(progress.installed == 1 ? tr("1 materiale scaricato", "1 material downloaded") : tr("\(progress.installed) materiali scaricati", "\(progress.installed) materials downloaded"))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
    }
}

// MARK: - Cells

/// A section title (semibold) with its course count beside it (secondary, regular).
private struct SectionHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            // Explicit on both: a Table restyles its section headers (grey, semibold) otherwise.
            Text(title).fontWeight(.semibold).foregroundStyle(.primary)
            Text(CoursesTableModel.courseCountText(count)).fontWeight(.regular).foregroundStyle(.secondary)
        }
    }
}

/// The Course column: the course's own name and, under it, its short name. Never a professor.
private struct CourseNameCell: View {
    let name: String
    let codeLine: String?
    let isEnabled: Bool

    var body: some View {
#if DEBUG
        let _ = UIBodyProbe.hit?("HomeCourseRow")
#endif
        VStack(alignment: .leading, spacing: 1) {
            Text(name)
                .foregroundStyle(isEnabled ? .primary : .secondary)
                .lineLimit(1)
            if let codeLine {
                Text(codeLine)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct CourseStatusCell: View {
    let status: CourseStatus

    var body: some View {
        if status != .unknown {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
                Text(status.title)
                    .foregroundStyle(status.needsAttention ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
        }
    }

    private var color: Color {
        switch status {
        case .upToDate: .green
        case .changes: .accentColor
        default: .orange
        }
    }
}

/// The Folder column. Renaming happens here, in place: Return commits, Esc cancels.
private struct CourseFolderCell: View {
    let row: CourseTableRow
    let renameError: String?
    /// Owned by the page so only one row is ever in rename mode.
    let isEditing: Bool
    let setEditing: (Bool) -> Void
    let clearError: () -> Void
    let rename: (String) -> Void

    @State private var proposedFolder = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if isEditing {
                renameField
            } else {
                Label {
                    Text(row.folder)
                        .foregroundStyle(row.isEnabled ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } icon: {
                    Image(systemName: "folder.fill").foregroundStyle(.tint)
                }
            }
            if let renameError {
                Text(renameError).font(.caption).foregroundStyle(.red)
            }
        }
        .onChange(of: isEditing) { _, editing in
            if editing { proposedFolder = row.folder }
        }
    }

    private var renameField: some View {
        HStack(spacing: 6) {
            TextField(tr("Nome cartella locale", "Local folder name"), text: $proposedFolder)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onAppear {
                    if proposedFolder.isEmpty { proposedFolder = row.folder }
                    fieldFocused = true
                }
                .onSubmit { commit() }
                .onExitCommand { cancel() }
                .onChange(of: proposedFolder) { clearError() }
            Button(tr("Conferma", "Confirm"), systemImage: "checkmark.circle.fill") { commit() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.tint)
                .disabled(proposedFolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(tr("Annulla", "Cancel"), systemImage: "xmark.circle.fill") { cancel() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
    }

    private func cancel() {
        clearError()
        setEditing(false)
    }

    private func commit() {
        let newFolder = proposedFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newFolder.isEmpty else { return }
        let current = row.folder.precomposedStringWithCanonicalMapping
        guard newFolder.precomposedStringWithCanonicalMapping.localizedCaseInsensitiveCompare(current) != .orderedSame else {
            cancel()
            return
        }
        rename(newFolder)
        setEditing(false)
    }
}

extension SyncSummaryLine {
    /// The summary as one quiet secondary line: "Sync finished at 10:42 · 4 new, 1 local change
    /// kept". Figures stay in regular type; only problems are orange. Shared by the Courses page
    /// and Activity.
    static func text(_ summary: SyncCompletionSummary) -> Text {
        var text = Text(headline(completedAt: summary.completedAt, now: Date(), calendar: .current, locale: BeepbarStyle.locale)).foregroundStyle(.secondary)
        for (index, part) in parts(summary).enumerated() {
            text = text + Text(index == 0 ? "  ·  " : ", ").foregroundStyle(.secondary)
            let figure = part.count.map { "\($0)" } ?? ""
            text = text + Text(figure + part.text).foregroundStyle(part.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
        return text
    }
}

/// The checkmark plus `SyncSummaryLine.text`, as the result line of Courses and Activity.
struct SyncSummaryLabel: View {
    let summary: SyncCompletionSummary

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark").foregroundStyle(.secondary)
            SyncSummaryLine.text(summary)
        }
        .font(.callout)
    }
}
