import BeepbarCore
import BeepbarEngine
import Foundation
import os

/// How one materials run ended, named after the app's own code paths, so each path records what
/// happened and what follows stays one pure, table-tested function. A run that never ended for its own
/// operation (superseded, never started) records nothing at all: there is deliberately no case
/// that a forgotten path could fall into by default.
enum MaterialsRunEnd: Equatable, Sendable {
    /// `completeSync` finished and published its result.
    case completed(conflicts: Int, failures: Int)
    /// `completeSync`: `finishReconciliation` threw (the pending choices couldn't be read).
    case pendingChoicesUnreadable
    /// `cancelledSync`, from any path ("Annulla", a cancelled task, quit).
    case cancelled
    /// `failedSync` with a WeBeep error.
    case serviceFailure(SyncServiceFailure)
    /// A local failure: `failedSync(error: nil)`, `busySync`, the enabled scopes unreadable.
    case localFailure
    /// `pausedMidRun`: Data Saver stopped an automatic run midway.
    case pausedMidRun(DataSaverPause)
    /// `runAutomaticSync`: `AutomaticSyncPolicy.decision` held the run back.
    case notRun(AutomaticSyncDecision)
    /// `runAutomaticSync`: the schedule was rebuilt while the network was read.
    case scheduleChanged
    /// Nothing to sync with: no root or database, no enabled course, nothing selected, no folder.
    case unconfigured
    /// `deferredAutomaticSync`: the folder was busy (`RootOperationGateError`) for an automatic run.
    case deferredWhileBusy
    /// `handleCredentialStorageError`, from a manual or an automatic run.
    case credentialUnavailable
    /// Superseded (sign-out, site or folder change mid-run) or never started (another operation
    /// was active): nothing ended for this operation.
    case superseded
}

/// What SyncRuns reads and changes of the app.
@MainActor protocol SyncRunsHost: AnyObject {
    var engineHost: EngineHost { get }
    var syncState: AppSyncState { get }
    var stateBeforeSync: AppSyncState? { get set }
    var activeOperationID: UUID? { get set }
    var dataSaverPause: DataSaverPause? { get set }
    var courseMaterialsUpdates: [ExcludedUpdate] { get set }
    var recoveryBlocked: Bool { get }
    var isLoadingCourses: Bool { get }
    var isSigningOut: Bool { get }
    var renamingCourseID: Int64? { get }
    var resolvingConflictID: UUID? { get }
    var resolvingRemoteChangeID: UUID? { get }
    var courses: [RemoteCourseSummary] { get set }
    var enabledCourseIDs: Set<Int64> { get }
    var lastSyncSummary: SyncCompletionSummary? { get }
    var automaticSyncEnvironment: AutomaticSyncEnvironment { get }
    var isTerminating: Bool { get }
    var accountState: AccountState { get }
    var rootID: UUID? { get }
    var lastRunCourses: [RemoteCourseSummary] { get set }
    var progressStore: SyncProgressStore { get }
    var menu: MenuBarPresenter { get }
    var terminal: TerminalService { get }
    var notifications: NotificationDelivery { get }
    func publishSyncState(_ newState: AppSyncState)
    func refreshMenuBarSnapshot()
    func pruneExpiredCourseList()
    func requestNotificationPermissionIfNeeded() async
    func drainCourseRequests()
    func runFinished()
}

/// The sync runs as the app sees them: asking the engine to start and stop, the engine's sync model
/// applied to what is on screen, what follows a run's end and the automatic schedule.
@MainActor final class SyncRuns {
    private unowned var attached: (any SyncRunsHost)?
    private var host: any SyncRunsHost { attached! }
    /// The engine's sync model, as last delivered.
    private(set) var engineSync: SyncStatusSnapshot
    /// Runs already recorded: `RunEnd.generation` only grows.
    private(set) var lastRunEndGeneration: UInt64 = 0
    /// «Sincronizza ora» sent to the engine and not yet taken.
    private(set) var pendingManualStarts = 0
    // A tick can spend time reading Data Saver's network before publishing an operation.
    // Count each host callback until the engine's barrier has decided it (#1064).
    private(set) var pendingAutomaticStarts = 0
    private(set) lazy var backgroundScheduler = BackgroundSyncScheduler { [weak self] in await self?.runAutomatic() ?? .finished }
#if DEBUG
    private var previewSyncTask: Task<Void, Never>?
#endif

    init(sync: SyncStatusSnapshot) {
        engineSync = sync
    }

    func attach(_ host: any SyncRunsHost) {
        attached = host
    }

    func invalidateSchedule() {
        backgroundScheduler.invalidate()
    }

    private var engineHost: EngineHost { host.engineHost }
    private var syncState: AppSyncState { host.syncState }
    private var stateBeforeSync: AppSyncState? {
        get { host.stateBeforeSync }
        set { host.stateBeforeSync = newValue }
    }
    private var activeOperationID: UUID? {
        get { host.activeOperationID }
        set { host.activeOperationID = newValue }
    }
    private var dataSaverPause: DataSaverPause? {
        get { host.dataSaverPause }
        set { host.dataSaverPause = newValue }
    }
    private var courseMaterialsUpdates: [ExcludedUpdate] {
        get { host.courseMaterialsUpdates }
        set { host.courseMaterialsUpdates = newValue }
    }
    private var recoveryBlocked: Bool { host.recoveryBlocked }
    private var isLoadingCourses: Bool { host.isLoadingCourses }
    private var isSigningOut: Bool { host.isSigningOut }
    private var renamingCourseID: Int64? { host.renamingCourseID }
    private var courses: [RemoteCourseSummary] {
        get { host.courses }
        set { host.courses = newValue }
    }
    private var enabledCourseIDs: Set<Int64> { host.enabledCourseIDs }
    private var lastSyncSummary: SyncCompletionSummary? { host.lastSyncSummary }
    private var automaticSyncEnvironment: AutomaticSyncEnvironment { host.automaticSyncEnvironment }
    private var isTerminating: Bool { host.isTerminating }
    private var accountState: AccountState { host.accountState }
    private var rootID: UUID? { host.rootID }
    private var lastRunCourses: [RemoteCourseSummary] {
        get { host.lastRunCourses }
        set { host.lastRunCourses = newValue }
    }
    private var progressStore: SyncProgressStore { host.progressStore }
    private var menu: MenuBarPresenter { host.menu }
    private var terminal: TerminalService { host.terminal }
    private var notifications: NotificationDelivery { host.notifications }
    private func publishSyncState(_ newState: AppSyncState) { host.publishSyncState(newState) }
    private func refreshMenuBarSnapshot() { host.refreshMenuBarSnapshot() }
    private func pruneExpiredCourseList() { host.pruneExpiredCourseList() }
    private func requestNotificationPermissionIfNeeded() async { await host.requestNotificationPermissionIfNeeded() }
    private func runFinished() { host.runFinished() }

    func startManual(requestNotificationPermission: Bool, onlyCourseID: Int64? = nil) {
#if DEBUG
        if AppPreferences.isUIPreview {
            courses = CourseFolders.orderedForDisplay(courses, enabledCourseIDs: enabledCourseIDs)
            simulatePreviewSync()
            return
        }
#endif
        guard !recoveryBlocked else { publishSyncState(.recoveryBlocked); return }
        guard activeOperationID == nil, !isLoadingCourses, !isSigningOut else { return }
        // A rename or a folder change runs in the engine, which the run must not overlap.
        guard renamingCourseID == nil else { publishSyncState(.failed(.local(WeBeepAuthenticationController.busyFolderMessage))); return }
        // Nor a conflict choice or a recovery. A run the engine has and the app does not show yet keeps its state.
        let engine = engineHost.engine.snapshot()
        guard engine.sync.isActive || (host.resolvingConflictID == nil && host.resolvingRemoteChangeID == nil
            && engine.choices.resolvingID == nil && !engine.choices.isRecovering) else {
            publishSyncState(.failed(.local(WeBeepAuthenticationController.busyFolderMessage)))
            return
        }
        // «Sincronizza ora» always downloads, on any network: nothing is paused any more.
        guard engineHost.submit(.startSync(onlyCourseID.map(SyncRunScope.course) ?? .all)) == .ok else { return }
        // Until the engine has taken the start, «Interrompi» must reach it although no run is shown yet.
        pendingManualStarts += 1
        // The controller owns this object: the tasks keep it alive.
        let app = host
        Task {
            await app.engineHost.settle()
            pendingManualStarts -= 1
            app.drainCourseRequests()
        }
        dataSaverPause = nil
        pruneExpiredCourseList()
        // Through the helper, not the coordinator directly: it also refreshes the Settings footer.
        if requestNotificationPermission { Task { await app.requestNotificationPermissionIfNeeded() } }
    }

#if DEBUG
    /// `--ui-preview` only: a few seconds of fake progress so the sync UI (progress line,
    /// Annulla, menu bar detail, last-sync time) can be exercised without network or files.
    private func simulatePreviewSync() {
        guard activeOperationID == nil else { return }
        let previous = lastSyncSummary
        activeOperationID = UUID()
        publishSyncState(.syncing)
        previewSyncTask = Task { [weak self] in
            guard let self else { return }
            let app = self.host
            defer { withExtendedLifetime(app) {} }
            let total = 40
            for completed in 1...total {
                try? await Task.sleep(for: .milliseconds(90))
                if Task.isCancelled { break }
                self.showProgress(SyncProgress(completed: completed, total: total, added: completed / 8, updated: completed / 20, preservedLocal: 0, unchanged: completed, conflicts: 0, failures: 0))
            }
            let cancelled = Task.isCancelled
            self.previewSyncTask = nil
            if cancelled, let previous {
                self.publishSyncState(.synced(previous))
            } else {
                self.publishSyncState(.synced(SyncCompletionSummary(completedAt: Date(), added: 5, updated: 2, unchanged: 93, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: previous?.perCourse ?? [])))
            }
            await Task.yield()
            self.activeOperationID = nil
            app.drainCourseRequests()
        }
    }
#endif

    func cancel() {
#if DEBUG
        if AppPreferences.isUIPreview { previewSyncTask?.cancel(); return }
#endif
        // Commands run in order: a cancel sent behind a start cancels that run.
        guard activeOperationID != nil || pendingManualStarts > 0 else { return }
        engineHost.submit(.cancelSync)
    }

    func configureBackgroundScheduler() {
        let schedule = engineHost.engine.snapshot().sync.schedule
        backgroundScheduler.configure(
            intervalSeconds: schedule.isWanted && !isTerminating ? schedule.intervalSeconds : nil, notBefore: schedule.heldUntil)
    }

    /// How long a scheduler callback's system activity also covers the recordings lists (#187).
    var followUpActivityHold: Duration = .seconds(120)

    /// One scheduler callback: the tick and the run it may start. The engine follows a run with the recordings
    /// lists by itself (#488); the callback's end waits for them (`holdForRecordings`).
    func runAutomatic() async -> AutomaticSyncOutcome {
        let app = host
        defer { withExtendedLifetime(app) {} }
        let lowPowerMode = automaticSyncEnvironment.isLowPowerModeEnabled()
        let floor = lastRunEndGeneration
        let before = engineHost.engine.snapshot().sync.activeOperationID
        guard engineHost.submit(.hostTick) == .ok else { return .finished }
        pendingAutomaticStarts += 1
        // A cancelled callback withdraws a tick still reading the network. The wait itself outlives the
        // cancellation, so what follows reads the engine after it has decided.
        let engine = engineHost.engine
        await withTaskCancellationHandler {
            await Task { await engineHost.settle() }.value
        } onCancel: {
            _ = engine.submit(.cancelHostTick)
        }
        let started = engine.snapshot().sync.activeOperationID.flatMap { $0 == before ? nil : $0 }
        // Capture the automatic operation first: a skipped tick can release a manual request.
        pendingAutomaticStarts -= 1
        app.drainCourseRequests()
        if let started { await engineHost.finishRun(started) }
        // A short run can be over in the engine before the app has heard of it: what follows needs its
        // end and the courses it applied (`recordRunEnds`), and leaves the follow-up to this method.
        engineHost.applyCurrent()
        let sync = engineHost.engine.snapshot().sync
        let ended = sync.recentRuns.last { $0.generation > floor && $0.trigger == .automatic }
        let ran = started != nil || ended != nil
        let end = ended.map { Self.materialsEnd($0.outcome) }
            ?? (Task.isCancelled && !ran ? .scheduleChanged : Self.skippedRunEnd(schedule: sync.schedule, lowPowerMode: lowPowerMode))
        // As 4.0.x: a callback cancelled before any run started is finished, not cancelled.
        let outcome: AutomaticSyncOutcome = (Task.isCancelled && ran) || end == .cancelled ? .cancelled
            : sync.schedule.retryPending ? .deferred : .finished
        if ended != nil {
            // Read once, here: polling it during the wait would need a timer of our own.
            let systemAsksToDefer = backgroundScheduler.shouldDefer
            if systemAsksToDefer { BeepbarLog.sync.notice("Recordings follow-up skipped reason=scheduler-defer") }
            let host = engineHost
            await Self.holdForRecordings(
                drop: Task.isCancelled || systemAsksToDefer,
                isRefreshing: engine.snapshot().recordings.isRefreshingAfterSync, atMost: followUpActivityHold,
                cancel: { _ = engine.submit(.recordings(.cancelSyncRefresh)) },
                finished: { await host.finishRecordingsRefresh() })
        }
        return outcome
    }

    /// After the run and before the scheduler's `completion`: the engine reads the recordings lists by itself once
    /// a run ends, and the system activity that ran the materials has to cover that too, or App Nap can stall it.
    /// Held at most `hold`, so `completion` is always called and the next automatic run always scheduled (#187).
    /// `drop`: the system asks background work to yield (heavy use, thermal or battery pressure), or the schedule
    /// is gone: the refresh waits for the next run (#188). `cancel` (`cancelSyncRefresh`) never stops a refresh a
    /// "Sincronizza ora" relies on: the user's refresh must not stop with the schedule (RB-001).
    static func holdForRecordings(
        drop: Bool, isRefreshing: Bool, atMost hold: Duration,
        cancel: @escaping @Sendable () -> Void, finished: @escaping @MainActor @Sendable () async -> Void
    ) async {
        if drop { return cancel() }
        guard isRefreshing else { return }
        let refreshed = Task { await finished() }
        await withTaskCancellationHandler {
            await AppTermination.waitReleasingTimer(for: refreshed, atMost: hold)
        } onCancel: { cancel() }
    }

    /// Why a tick started no run, from the schedule it left behind.
    nonisolated static func skippedRunEnd(schedule: ScheduleSnapshot, lowPowerMode: Bool) -> MaterialsRunEnd {
        guard schedule.isWanted else { return .scheduleChanged }
        if let pause = schedule.pause { return .notRun(.pause(dataSaverPause(pause))) }
        if schedule.retryPending { return .notRun(lowPowerMode ? .deferForLowPowerMode : .deferWhileBusy) }
        return .notRun(.skipUnconfigured)
    }

    /// A metered network does not happen on a Mac; it reads as a hotspot.
    nonisolated static func dataSaverPause(_ pause: SchedulePause) -> DataSaverPause {
        switch pause {
        case .dataSaver(let pause): pause
        case .metered: .hotspot
        }
    }

    nonisolated static func materialsEnd(_ outcome: RunOutcome) -> MaterialsRunEnd {
        switch outcome {
        case .completed(let conflicts, let failures): .completed(conflicts: conflicts, failures: failures)
        case .pendingChoicesUnreadable: .pendingChoicesUnreadable
        case .cancelled: .cancelled
        case .serviceFailure(let failure): .serviceFailure(failure)
        case .localFailure: .localFailure
        case .unconfigured: .unconfigured
        case .credentialUnavailable: .credentialUnavailable
        case .pausedMidRun(let pause): .pausedMidRun(dataSaverPause(pause))
        case .deferredWhileBusy: .deferredWhileBusy
        }
    }

    func apply(_ sync: SyncStatusSnapshot) {
        let old = engineSync
        engineSync = sync
        if let started = sync.activeOperationID, started != activeOperationID {
            stateBeforeSync = syncState
            progressStore.clear()
            activeOperationID = started
        }
        if let progress = sync.progress, progress != progressStore.progress { showProgress(progress) }
        // The phase before the run is cleared: the icon reads a new result under the running one.
        if sync.phase != old.phase { publishSyncState(sync.phase) }
        if sync.activeOperationID == nil, activeOperationID != nil {
            activeOperationID = nil
            runFinished()
        }
        let pause = sync.schedule.pause.map(Self.dataSaverPause)
        if pause != dataSaverPause { dataSaverPause = pause }
        if menu.nextAttempt != sync.nextAutomaticRun {
            menu.nextAttempt = sync.nextAutomaticRun
            refreshMenuBarSnapshot()
        }
        if sync.schedule != old.schedule { configureBackgroundScheduler() }
        // Kept after the acknowledgement, so a banner on screen stays until the next run ends.
        if !sync.excludedUpdates.allSatisfy(courseMaterialsUpdates.contains) { courseMaterialsUpdates = sync.excludedUpdates }
        recordRunEnds(sync.recentRuns)
    }

    func showProgress(_ progress: SyncProgress) {
        progressStore.show(progress)
        refreshMenuBarSnapshot()
    }

    /// One entry per run that ended, each with its own summary (#412).
    private func recordRunEnds(_ runs: [RunEnd]) {
        for run in runs where run.generation > lastRunEndGeneration {
            lastRunEndGeneration = run.generation
            let end = Self.materialsEnd(run.outcome)
            // A run that found the sign-in expired is still this account's: `sync --wait` reports it (4.0.x).
            if accountState == .connected || end == .serviceFailure(.authenticationExpired), rootID != nil {
                terminal.record(TerminalRun(id: run.operationID, end: end, summary: run.summary, pendingChoiceCount: run.pendingChoiceCount))
            }
            if case .completed = run.outcome {
                courseMaterialsUpdates = engineSync.excludedUpdates
                let ordered = CourseFolders.orderedForDisplay(courses, enabledCourseIDs: enabledCourseIDs)
                if courses != ordered { courses = ordered }
            }
            BeepbarLog.sync.notice("Synchronization ended automatic=\(run.trigger == .automatic, privacy: .public)")
            // Kept for the menu's recordings lines in a launch where the
            // window never loaded `courses`: no extra WeBeep request.
            if run.trigger == .automatic, engineHost.viewState.courseListFreshness == .current,
               lastRunCourses != engineHost.viewState.courses {
                lastRunCourses = engineHost.viewState.courses
            }
            // A run refuses the acknowledgement of an excluded update: asked again now.
            notifications.deliver()
        }
    }
}
