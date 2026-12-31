import BeepbarCore
import BeepbarEngine
import Foundation

/// What the menu bar item, its menu and its panel read of the app, and where their snapshot goes.
@MainActor protocol MenuBarSource: AnyObject {
    var syncState: AppSyncState { get }
    var activeOperationID: UUID? { get }
    var stateBeforeSync: AppSyncState? { get }
    var visibleDataSaverPause: DataSaverPause? { get }
    var conflicts: [ConflictRecord] { get }
    var remoteChanges: [RemoteChange] { get }
    var progressStore: SyncProgressStore { get }
    var recordingsIfCreated: RecordingsController? { get }
    var engineHost: EngineHost { get }
    var language: AppLanguage { get }
    var recordingMenuLines: [RecordingMenuEntry] { get }
    var selectedSite: MoodleSite { get }
    var courses: [RemoteCourseSummary] { get }
    var lastRunCourses: [RemoteCourseSummary] { get }
    var enabledCourseIDs: Set<Int64> { get }
    var watchSummaries: [RecmanCourseKey: CourseWatchSummary] { get }
    var recordingsOwnerUserID: Int? { get }
    var courseColorRevision: Int { get }
    var lastSyncSummary: SyncCompletionSummary? { get }
    var isSyncActive: Bool { get }
    var isMenuPanelShown: Bool { get }
    var menuPanelLayout: MenuPanelLayout { get }
    var menuPanelProgressStyle: MenuPanelProgressStyle { get }
    var rootURL: URL? { get }
    var rootPrompt: RootPrompt? { get }
    var accountState: AccountState { get }
    var hasStoredCredential: Bool { get }
    var credentialUnreadable: Bool { get }
    var needsRecovery: Bool { get }
    var canSynchronize: Bool { get }
#if DEBUG
    var watchedPercentForTesting: [Int64: Int] { get }
    var menuPanelStateOverride: ShellSyncState? { get }
#endif
    var menuBarSnapshot: MenuBarSnapshot { get set }
    var onMenuPanelChange: (@MainActor (MenuPanelSnapshot) -> Void)? { get }
    var onMenuBarIconChange: (@MainActor (MenuBarIconState) -> Void)? { get }
    func resolvedCourseHues(for courseIDs: [Int64]) -> [Int64: Int]
}

/// Builds the menu bar snapshot (title, menu, icon, panel) from the app's state. It keeps what only
/// the panel has: its caches, its account- and folder-scoped timing and the «Annulla» of a tick.
@MainActor final class MenuBarPresenter {
    private unowned let host: any MenuBarSource

    init(host: any MenuBarSource) {
        self.host = host
    }

    private var syncState: AppSyncState { host.syncState }
    private var activeOperationID: UUID? { host.activeOperationID }
    private var stateBeforeSync: AppSyncState? { host.stateBeforeSync }
    private var visibleDataSaverPause: DataSaverPause? { host.visibleDataSaverPause }
    private var conflicts: [ConflictRecord] { host.conflicts }
    private var remoteChanges: [RemoteChange] { host.remoteChanges }
    private var progressStore: SyncProgressStore { host.progressStore }
    private var recordingsIfCreated: RecordingsController? { host.recordingsIfCreated }
    private var operationDefaults: UserDefaults { host.engineHost.defaults }
    private var language: AppLanguage { host.language }
    private var recordingMenuLines: [RecordingMenuEntry] { host.recordingMenuLines }
    private var selectedSite: MoodleSite { host.selectedSite }
    private var courses: [RemoteCourseSummary] { host.courses }
    private var lastRunCourses: [RemoteCourseSummary] { host.lastRunCourses }
    private var enabledCourseIDs: Set<Int64> { host.enabledCourseIDs }
    private var watchSummaries: [RecmanCourseKey: CourseWatchSummary] { host.watchSummaries }
    private var recordingsOwnerUserID: Int? { host.recordingsOwnerUserID }
    private var courseColorRevision: Int { host.courseColorRevision }
    private var lastSyncSummary: SyncCompletionSummary? { host.lastSyncSummary }
    private var isSyncActive: Bool { host.isSyncActive }
    private var isMenuPanelShown: Bool { host.isMenuPanelShown }
    private var menuPanelLayout: MenuPanelLayout { host.menuPanelLayout }
    private var menuPanelProgressStyle: MenuPanelProgressStyle { host.menuPanelProgressStyle }
    private var rootURL: URL? { host.rootURL }
    private var rootPrompt: RootPrompt? { host.rootPrompt }
    private var accountState: AccountState { host.accountState }
    private var hasStoredCredential: Bool { host.hasStoredCredential }
    private var needsRecovery: Bool { host.needsRecovery }
    private var canSynchronize: Bool { host.canSynchronize }
#if DEBUG
    private var watchedPercentForTesting: [Int64: Int] { host.watchedPercentForTesting }
    private var menuPanelStateOverride: ShellSyncState? { host.menuPanelStateOverride }
#endif

    private var lastMenuBarIcon: MenuBarIconState?

    private var lastMenuBarIconLabel: String?

    /// Account- and root-scoped timing survives `.failed`, whose `lastSyncSummary` is nil (#347).
    var lastSuccess: Date?

    var nextAttempt: Date? {
        didSet { if nextAttempt != oldValue { refresh() } }
    }

    /// Session expiry pushed by the existing Recordings lifecycle (#347).
    var polimiExpiration: Date? {
        didSet { if polimiExpiration != oldValue { refresh() } }
    }

    /// The lecture «In aula» ticked, until panel close or an accepted reversal (#347).
    var menuPanelUndo: MenuPanelUndo? {
        didSet { if menuPanelUndo != oldValue { refresh() } }
    }

    /// The Recordings controller's switch and Polimi session as its publishers last sent them
    /// (`makeRecordings`); `nil` until the controller exists, when the saved switch stands in.
    var recordingsEnabled: Bool? {
        didSet { if recordingsEnabled != oldValue { refresh() } }
    }

    var recordingsNeedsSignIn = false {
        didSet { if recordingsNeedsSignIn != oldValue { refresh() } }
    }

    private var panelManualLessons = ManualWebexLessons()

    /// The last panel built (`host.menuBarSnapshot.panel` keeps it across refreshes made while the
    /// panel is closed) and the last one pushed to the open panel, so an identical publication is
    /// never pushed twice (AGENTS.md principle 4).
    private var coursesRevision = 0

    private struct PanelCoursesInputs: Equatable {
        let revision: Int
        let summary: SyncSummaryIdentity?
        let recordings: Bool
        let colors: Int
        let language: String
        let includeManual: Bool
    }

    private struct PanelCourses {
        let courses: [MenuPanelCourseInput]
        let lessonsToWatch: Int?
        let failedCourse: String?
    }

    private struct PanelCardsInputs: Equatable {
        let courses: PanelCoursesInputs
        let state: ShellSyncState
        let layout: MenuPanelLayout
        let progress: MenuPanelProgressStyle
        let undo: Int64?
        let includesCourses: Bool
    }

    private let panelCourseCache = DerivedValueCache<PanelCoursesInputs, PanelCourses>()

    private let panelCardCache = DerivedValueCache<PanelCardsInputs, (cards: [MenuPanelCard], detail: String)>()

    private var lastMenuPanel: MenuPanelSnapshot?

    private var lastPushedMenuPanel: MenuPanelSnapshot?

    /// A panel input the presenter reads from elsewhere changed: rebuild the course list next time.
    func coursesChanged() { coursesRevision &+= 1 }

    func refresh() {
        // `language` mirrors `AppLanguage.current` (both set in `init` and `setLanguage`); reading
        // the property lets a test check an English menu without switching the process-global
        // language.
        let recordings = WeBeepAuthenticationController.recordingMenuSection(recordingMenuLines, language: language)
        host.menuBarSnapshot = MenuBarSnapshot(
            title: menuBarTitle,
            detail: menuBarDetail,
            actionTitle: menuBarActionTitle,
            openTitle: tr("Apri BeepBar", "Open BeepBar"),
            quitTitle: tr("Esci da BeepBar", "Quit BeepBar"),
            recordingsTitle: recordings.title,
            recordingLines: recordings.lines
        )
        // The panel and the icon (wave 4, issue #347). The cards are built only while the panel
        // is open (and at its opening, `refreshMenuPanel`): a closed panel costs one state
        // resolution per refresh, nothing proportional to the courses (quiet at rest).
        let inputs = menuPanelInputs(includeCourses: isMenuPanelShown)
        host.menuBarSnapshot.iconState = MenuBarIconState.from(syncState, pause: visibleDataSaverPause,
            progress: progressStore.progress,
            pendingChoices: PendingChoicesSection.count(conflicts: conflicts.count, remoteChanges: remoteChanges.count) > 0,
            recordingsSignInExpired: (recordingsEnabled ?? recordingsIfCreated?.isEnabled ?? RecordingsController.isSwitchedOn(in: operationDefaults)) && recordingsNeedsSignIn)
        // A restored earlier success (cancel, deferred run, folder replacement) must not pop.
        // stateBeforeSync is captured before publishing the running state; activeOperationID's
        // existing didSet refreshes again when the operation ends.
        if case .synced = syncState, activeOperationID != nil, syncState != stateBeforeSync {
            host.menuBarSnapshot.iconSyncSucceeded = true
        }
        else { host.menuBarSnapshot.iconSyncSucceeded = false }
        if isMenuPanelShown || lastMenuPanel == nil {
            let panel = makeMenuPanelSnapshot(inputs)
            lastMenuPanel = panel
            if isMenuPanelShown, panel != lastPushedMenuPanel {
                lastPushedMenuPanel = panel
                host.onMenuPanelChange?(panel)
            }
        }
        host.menuBarSnapshot.panel = lastMenuPanel ?? .empty
        let icon = host.menuBarSnapshot.iconState
        let label = icon.accessibilityText
        if lastMenuBarIcon != icon || lastMenuBarIconLabel != label {
            lastMenuBarIcon = icon
            lastMenuBarIconLabel = label
            host.onMenuBarIconChange?(icon)
        }
    }

    private func panelCoursesKey(includeManual: Bool = true) -> PanelCoursesInputs {
        .init(revision: coursesRevision, summary: lastSyncSummary.map(SyncSummaryIdentity.init),
            recordings: menuPanelRecordingsOn, colors: courseColorRevision, language: BeepbarStyle.locale.identifier, includeManual: includeManual)
    }

    /// Progress changes only the panel header; course cards retain their arrays and formatted text.
    private func makeMenuPanelSnapshot(_ inputs: MenuPanelInputs) -> MenuPanelSnapshot {
        let projection = panelCardCache.value(for: .init(courses: panelCoursesKey(), state: inputs.state, layout: inputs.layout,
            progress: inputs.progressStyle, undo: inputs.undoCourseID, includesCourses: !inputs.courses.isEmpty)) { _ in
            (inputs.courses.map { MenuPanelModel.card($0, inputs: inputs) },
             MenuPanelModel.sectionDetail(state: inputs.state, courses: inputs.courses))
        }
        return MenuPanelModel.make(inputs, cachedCards: projection.cards, cachedDetail: projection.detail)
    }

    func updateManualLessons(_ lessons: ManualWebexLessons) {
        guard panelManualLessons != lessons else { return }
        panelManualLessons = lessons
        coursesRevision &+= 1
        if isMenuPanelShown { refresh() }
    }

    /// Whether Recordings is on for the panel: Polimi only, then the controller's switch as its
    /// publisher last sent it, else the saved switch (which never creates the controller).
    var menuPanelRecordingsOn: Bool {
        selectedSite.university == .polimi
            && (recordingsEnabled ?? recordingsIfCreated?.isEnabled ?? RecordingsController.isSwitchedOn(in: operationDefaults))
    }

    /// Reads the controller into the panel's plain inputs. Memory only: no network, disk or
    /// database access (the summaries are the Recordings controller's last push). The course
    /// list is the sidebar's (`ShellSidebarModel.groups`), so names, order and hues match.
    func menuPanelInputs(includeCourses: Bool = true, now: Date = PreviewClock.now) -> MenuPanelInputs {
        let summary = lastSyncSummary
        let recordingsOn = menuPanelRecordingsOn
        let source = courses.isEmpty ? lastRunCourses : courses
        let data = panelCourseCache.value(for: panelCoursesKey(includeManual: includeCourses)) { _ in
            makePanelCourses(source: source, summary: summary, recordingsOn: recordingsOn, includeManual: includeCourses)
        }
        let lessonsToWatch = data.lessonsToWatch
        let pending = PendingChoicesSection.count(conflicts: conflicts.count, remoteChanges: remoteChanges.count)
        var state = ShellSyncState.resolve(.init(
            syncState: syncState,
            isSyncActive: isSyncActive,
            dataSaverPaused: visibleDataSaverPause != nil,
            pendingChoices: pending,
            recordingsEnabled: recordingsOn,
            polimiSignInNeeded: recordingsOn && recordingsNeedsSignIn,
            lessonsToWatch: lessonsToWatch
        ))
#if DEBUG
        if let menuPanelStateOverride { state = menuPanelStateOverride }
#endif
        let progress = progressStore.progress
        let fraction: Double? = state == .syncing && progress.total > 0 ? Double(progress.completed) / Double(progress.total) : nil
        let time = { (date: Date) in AccountPresentation.syncTimeText(date, now: now, calendar: .current, locale: BeepbarStyle.locale) }
        let retry = nextAttempt.map { max($0, now) }
        var lastSync = lastSuccess.map(time)
#if DEBUG
        if menuPanelStateOverride != nil, lastSync == nil { lastSync = "10:42" }
#endif
        var presentation = ShellSyncPresentation.make(state, .init(
            lastSync: lastSync,
            newFiles: summary?.added ?? 0,
            pendingChoices: pending,
            progress: state == .syncing ? WeBeepAuthenticationController.progressDetail(progress) : nil,
            retryAt: retry.map(time),
            failedCourse: data.failedCourse,
            folder: rootURL.map(CoursesTableModel.displayPath(of:)),
            platform: selectedSite.platformName
        ))
        // The panel draws the subtitle, not `line`, which carries this text in the shared
        // presentation. A new root must visibly say it has never been synced (#347).
        if case .readyUnchecked = syncState, lastSync == nil, state == .ok || state == .norec {
            presentation.subtitle = tr("Non ancora sincronizzato", "Not synced yet")
        }
        // A failure has no summary, but must not erase this root's last success or scheduled retry.
        // Keep this panel copy local: the shared toolbar presentation keeps its own layout (#347).
        if case .failed = syncState {
            var detail = presentation.subtitle
            if state != .webeep, let lastSync {
                detail += tr(" · ultimo aggiornamento: \(lastSync)", " · last updated: \(lastSync)")
            }
            if state != .incomplete, state != .offline, let retry {
                detail += tr(" · riprovo alle \(time(retry))", " · retrying at \(time(retry))")
            }
            presentation.subtitle = detail
        }
        var inputs = MenuPanelInputs(
            state: state, presentation: presentation, syncFraction: fraction,
            menuAction: menuBarAction, menuActionTitle: menuBarActionTitle,
            canSynchronize: canSynchronize, hasRoot: rootURL != nil,
            layout: menuPanelLayout, progressStyle: menuPanelProgressStyle,
            undoCourseID: menuPanelUndo?.courseID,
            polimiExpiration: recordingsOn && !recordingsNeedsSignIn ? polimiExpiration : nil, now: now)
        // #621: a student who only uses the menu bar is told that sync is waiting on the folder.
        if let rootPrompt, let line = rootPrompt.menuLine {
            inputs.folderBanner = MenuPanelBanner(title: line.text(for: language), subtitle: rootPrompt.title.text(for: language),
                                                  button: tr("Apri BeepBar", "Open BeepBar"), action: .folderPrompt)
        }
        guard includeCourses else { return inputs }
        inputs.courses = data.courses
        return inputs
    }

    /// Enrollment parsing, summaries and latest-file lookups run once when those inputs change.
    private func makePanelCourses(source: [RemoteCourseSummary], summary: SyncCompletionSummary?, recordingsOn: Bool, includeManual: Bool) -> PanelCourses {
        // Lessons linked on a course page (`WeBeepLinkedRecordings`) count only for a course
        // whose archive summary (the saved one at launch, with no page opened) has no recordings.
        let manual = recordingsOn && includeManual ? panelManualLessons.applyingVisibility { courseID in
            let key = source.first { $0.id == courseID }.flatMap(RecmanCourseKey.init(course:))
            return .init(hasKey: key != nil, recordings: nil, isLoading: false, hasProblem: false, storedTotal: key.flatMap { watchSummaries[$0]?.total })
        }.summaries() : [:]
        let enabled = source.filter { enabledCourseIDs.contains($0.id) }
        // Lessons left to watch, only when every synced course's summary is known: a partial
        // count would let the state claim «tutto visto» too early (`caughtup`).
        var lessonsToWatch: Int?
        if recordingsOn {
            let eligible = enabled.filter { RecmanCourseKey(course: $0) != nil || manual[$0.id] != nil }
            let known = eligible.compactMap { course -> CourseWatchSummary? in
                let key = RecmanCourseKey(course: course)
                let archive = key.flatMap { watchSummaries[$0] }
                if key != nil && archive == nil { return nil }
                if let linked = manual[course.id] { return archive?.including(linked) ?? linked }
                return archive
            }
            if !eligible.isEmpty, known.count == eligible.count {
                lessonsToWatch = known.reduce(0) { $0 + max(0, $1.total - $1.done) }
            }
        }
        let perCourse = Dictionary((summary?.perCourse ?? []).map { ($0.courseID, $0) }, uniquingKeysWith: { first, _ in first })
        let links = ShellSidebarModel.groups(courses: source.map { (id: $0.id, name: $0.displayName) }, enabledIDs: enabledCourseIDs, chosen: host.resolvedCourseHues(for: source.map(\.id))).synced
        let byID = Dictionary(source.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let owner = recordingsOwnerUserID
        let courseInputs = links.map { link -> MenuPanelCourseInput in
            let key = recordingsOn ? byID[link.id].flatMap(RecmanCourseKey.init(course:)) : nil
            let archive = key.flatMap { watchSummaries[$0] }
            let watch = manual[link.id].map { archive?.including($0) ?? $0 } ?? archive
            var target: RecordingMenuTarget?
            if let key, let owner, let next = watch?.next, RecordingsController.validatedNext(next, for: key) {
                target = RecordingMenuTarget(owner: owner, courseID: link.id, key: key)
            }
            let counts = perCourse[link.id]
            return MenuPanelCourseInput(
                id: link.id, abbreviation: link.abbreviation, name: link.name, hueIndex: link.hueIndex,
                key: key, summary: watch, playTarget: target,
                canMarkAttended: archive.map { $0.done < $0.total } ?? false,
                archiveUnknown: key != nil && archive == nil,
                nextTitle: watch?.next.map(RecordingsPresentation.title),
                nextRecordingID: watch?.next?.id,
                nextMinutes: watch?.next.flatMap { RecmanRecording.minutes(inDuration: $0.duration) },
                nextWatchedPercent: watchedPercent(of: watch?.next, courseID: link.id),
                newFiles: counts?.added ?? 0,
                latestFileName: counts?.items.last(where: { $0.kind == .added })?.name)
        }
        return PanelCourses(courses: courseInputs, lessonsToWatch: lessonsToWatch,
            failedCourse: MenuPanelModel.failedCourse(summary, abbreviations: Dictionary(links.map { ($0.id, $0.abbreviation) }, uniquingKeysWith: { first, _ in first }), enabledIDs: enabledCourseIDs))
    }

    /// The watched share of a course's next lecture from the entries the recordings model already
    /// committed in memory (no read, no write), as a whole percent in 1...99. Nil when the model has
    /// not loaded that listing yet: the card then shows the length, as before.
    private func watchedPercent(of next: RecmanRecording?, courseID: Int64) -> Int? {
        #if DEBUG
        if let demo = watchedPercentForTesting[courseID] { return demo }
        #endif
        guard let next, let entry = recordingsIfCreated?.watchProgress.entries[RecordingsStudyState.identity(next)], !entry.isCompleted else { return nil }
        let percent = Int((entry.furthest * 100).rounded())
        return (1...99).contains(percent) ? percent : nil
    }

    /// None of the previous identity's timing, session or Undo may reach the next panel (#347).
    func clearIdentity() {
        updateManualLessons(ManualWebexLessons())
        lastSuccess = nil
        nextAttempt = nil
        polimiExpiration = nil
        menuPanelUndo = nil
    }

    /// The panel is opening: rebuild it from memory so «alle 10:42» and «riprovo alle» are
    /// current. `MenuPanelController.show` sets `isMenuPanelShown` right after; the build here
    /// includes the cards whatever that flag says.
    func refreshMenuPanel() {
        let panel = makeMenuPanelSnapshot(menuPanelInputs())
        lastMenuPanel = panel
        lastPushedMenuPanel = panel
        host.menuBarSnapshot.panel = panel
    }

    /// The panel closed: «Annulla» is offered only while the panel that showed the tick is open.
    func clearMenuPanelUndo() {
        menuPanelUndo = nil
    }

    /// «In aula»: ticks the course's latest lecture not done yet, through the same `setDone`
    /// path as the window's checkbox, and keeps it for «Annulla». Returns `false` when it can't
    /// (listing not loaded, nothing editable): the caller opens the course page instead.
    func markAttendedFromMenuPanel(courseID: Int64, key: RecmanCourseKey) -> Bool {
        guard menuPanelRecordingsOn, let controller = recordingsIfCreated, controller.canEditProgress,
              let recordings = controller.listing(for: key)?.recordings else { return false }
        let values = RecordingsPresentation.WatchValues(controller.watchProgress, canEdit: controller.canEditProgress)
        guard let lecture = MenuPanelModel.attendedLecture(recordings, row: values.row(for:)) else { return false }
        guard controller.setDone(lecture, true) else { return false }
        menuPanelUndo = MenuPanelUndo(courseID: courseID, recording: lecture)
        return true
    }

    /// The hero's «Fatta»: ticks that specific lecture through the same `setDone` path and keeps it
    /// for «Annulla». `false` when it can't (listing not loaded, already done, not editable).
    func markRecordingDoneFromMenuPanel(courseID: Int64, key: RecmanCourseKey, recordingID: String) -> Bool {
        guard menuPanelRecordingsOn, let controller = recordingsIfCreated, controller.canEditProgress,
              let recordings = controller.listing(for: key)?.recordings else { return false }
        let values = RecordingsPresentation.WatchValues(controller.watchProgress, canEdit: controller.canEditProgress)
        guard let lecture = MenuPanelModel.recording(withID: recordingID, in: recordings, row: values.row(for:)) else { return false }
        guard controller.setDone(lecture, true) else { return false }
        menuPanelUndo = MenuPanelUndo(courseID: courseID, recording: lecture)
        return true
    }

    /// «Annulla»: un-ticks the lecture «In aula» ticked, when it is still that course's.
    func undoAttendedFromMenuPanel(courseID: Int64) {
        guard let undo = menuPanelUndo, undo.courseID == courseID else { return }
        guard let controller = recordingsIfCreated else { return }
        let reversal = controller.undoDoneAfterPendingSave(undo.recording)
        Task { @MainActor [weak self] in
            let accepted = await reversal.value
            // A refused reversal remains retryable; never clear a newer mark (#347).
            if accepted, self?.menuPanelUndo == undo { self?.menuPanelUndo = nil }
        }
    }

    /// One short line for the status menu; the full sentences live in the window.
    private var menuBarDetail: String {
        if let pause = visibleDataSaverPause { return pause.compactDetail }
        return switch syncState {
        case .starting: tr("Preparazione…", "Preparing…")
        case .loginRequired: tr("Collega il tuo account", "Connect your account")
        case .needsFolder: tr("Scegli la cartella dei materiali", "Choose the materials folder")
        case .readyUnchecked: tr("Nessun controllo eseguito", "Not checked yet")
        case .checking: tr("Verifica delle novità…", "Checking for new materials…")
        case .syncing: WeBeepAuthenticationController.progressDetail(progressStore.progress) ?? tr("In corso…", "In progress…")
        case .cancelling: tr("Attendi…", "Please wait…")
        case .synced(let summary): summary.compactDetail
        case .conflicts: tr("Scegli quale versione tenere", "Choose which version to keep")
        case .partial: tr("Alcuni materiali non aggiornati", "Some materials not updated")
        case .failed(let failure): failure.compactDetail
        case .recoveryBlocked: tr("Recupero locale non completato", "Local recovery not completed")
        }
    }

    var menuBarAction: MenuBarAction {
        let account: MenuBarAccountCondition
        // A sign-out that could not delete the unreadable credential replaces the sync state: still a retry.
        if syncState == .failed(.credentialUnavailable) || host.credentialUnreadable {
            account = .credentialUnavailable
        } else if accountState != .connected || !hasStoredCredential {
            account = .loginRequired
        } else {
            account = .connected
        }
        return MenuBarActionPolicy.action(
            syncActive: isSyncActive,
            recoveryBlocked: needsRecovery,
            hasConflicts: !conflicts.isEmpty,
            account: account,
            hasRoot: rootURL != nil
        )
    }

    var menuBarActionTitle: String {
        switch menuBarAction {
        case .cancelSync: tr("Annulla sincronizzazione", "Cancel sync")
        case .openConflicts: tr("Apri conflitti", "Open conflicts")
        case .signIn: accountState == .expired ? tr("Accedi di nuovo", "Sign in again") : tr("Accedi", "Sign in")
        case .retryCredentialStorage: tr("Riprova", "Retry")
        case .retryRecovery: tr("Riprova recupero", "Retry recovery")
        case .openSettings: tr("Apri Impostazioni", "Open Settings")
        case .synchronize: tr("Sincronizza ora", "Sync now")
        }
    }

    var menuBarTitle: String {
        visibleDataSaverPause?.title ?? syncState.title
    }
}
