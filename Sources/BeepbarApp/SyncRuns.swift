import BeepbarCore
import BeepbarEngine
import Foundation
import os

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
    var followUp: RecordingsFollowUp { get }
    var terminal: TerminalService { get }
    var notifications: NotificationDelivery { get }
    func publishSyncState(_ newState: AppSyncState)
    func refreshMenuBarSnapshot()
    func pruneExpiredCourseList()
    func requestNotificationPermissionIfNeeded() async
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
    /// A scheduler callback is waiting for its run and starts the recordings follow-up itself.
    private var schedulerAwaitsRun = false
    /// How long an automatic run's system activity waits for its recordings follow-up (90 s budget)
    /// before calling `completion` anyway (#187). The follow-up's listings queue behind a Play in
    /// the Recordings worker, and a Play can wait for an interactive Webex sign-in with no
    /// deadline: awaiting it unbounded kept `completion` from ever being called, so no further
    /// automatic sync was scheduled. Past the hold the follow-up goes on by itself and still
    /// publishes its result; a later automatic run merges into it rather than starting another.
    var followUpActivityHold: Duration = .seconds(120)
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
    private var followUp: RecordingsFollowUp { host.followUp }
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
        backgroundScheduler.configure(intervalSeconds: schedule.isWanted && !isTerminating ? schedule.intervalSeconds : nil)
    }

    /// One scheduler callback: the tick, the run it may start and the recordings follow-up that the
    /// system activity covers too.
    func runAutomatic() async -> AutomaticSyncOutcome {
        let app = host
        defer { withExtendedLifetime(app) {} }
        let lowPowerMode = automaticSyncEnvironment.isLowPowerModeEnabled()
        let floor = lastRunEndGeneration
        let before = engineHost.engine.snapshot().sync.activeOperationID
        schedulerAwaitsRun = true
        defer { schedulerAwaitsRun = false }
        guard engineHost.submit(.hostTick) == .ok else { return .finished }
        // A cancelled callback withdraws a tick still reading the network. The wait itself outlives the
        // cancellation, so what follows reads the engine after it has decided.
        let engine = engineHost.engine
        await withTaskCancellationHandler {
            await Task { await engineHost.settle() }.value
        } onCancel: {
            _ = engine.submit(.cancelHostTick)
        }
        let started = engine.snapshot().sync.activeOperationID.flatMap { $0 == before ? nil : $0 }
        if let started { await engineHost.finishRun(started) }
        // A short run can be over in the engine before this app has heard of it: what follows needs
        // the courses that run applied (`recordRunEnds`), and leaves the follow-up to this method.
        await Task { await engineHost.settle() }.value
        let sync = engineHost.engine.snapshot().sync
        let ended = sync.recentRuns.last { $0.generation > floor && $0.trigger == .automatic }
        let ran = started != nil || ended != nil
        let end = ended.map { Self.materialsEnd($0.outcome) }
            ?? (Task.isCancelled && !ran ? .scheduleChanged : Self.skippedRunEnd(schedule: sync.schedule, lowPowerMode: lowPowerMode))
        // As 4.0.x: a callback cancelled before any run started is finished, not cancelled.
        let outcome: AutomaticSyncOutcome = (Task.isCancelled && ran) || end == .cancelled ? .cancelled
            : sync.schedule.retryPending ? .deferred : .finished
        // After the run and before the scheduler's `completion`: the system activity that ran the
        // materials covers the recordings listings too. Held at most `followUpActivityHold`, so
        // `completion` is always called and the next automatic run always scheduled (#187).
        // The system asks background work to yield (heavy use, thermal or battery pressure): the
        // materials are done, and the recordings refresh waits for the next run instead of
        // starting now (#188). Read once, here, where nothing is under way: polling it during the
        // follow-up would need a timer of our own.
        // No suspension point (`await`) may come between this `shouldDefer()` call and entering the
        // hold below: `RecordingsSyncFollowUpTests.droppingTheScheduleKeepsAManualRefreshTheAutomaticRunJoined`
        // takes the call as the signal that the automatic run has already merged into the manual
        // refresh. With an `await` in between, that test would pass even without the merge (#243).
        let systemAsksToDefer = ended != nil && (backgroundScheduler.shouldDefer)
        if systemAsksToDefer { BeepbarLog.sync.notice("Recordings follow-up skipped reason=scheduler-defer") }
        if let refresh = followUp.start(after: ended != nil && (Task.isCancelled || systemAsksToDefer) ? .cancelled : end, trigger: .automatic) {
            let hold = followUpActivityHold
            // Read in the same turn that returned `followUp`, so it is that follow-up's.
            let reliance = self.followUp.reliance
            // The schedule dropped (#188) ends the hold at once, and stops the refresh only when
            // no "Sincronizza ora" relies on it: this run may have merged into a manual refresh,
            // or a manual sync into this one, and the user's refresh must not stop with the
            // schedule (RB-001). The handler is synchronous and off the main actor, hence the lock.
            await withTaskCancellationHandler {
                await AppTermination.waitReleasingTimer(for: refresh, atMost: hold)
            } onCancel: { if !reliance.servesManualSync { refresh.cancel() } }
        }
        return outcome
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

    /// One entry per run that ended, each with its own summary (#412), and its recordings follow-up.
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
            // Kept for the menu's recordings lines and the follow-up's keys in a launch where the
            // window never loaded `courses`: no extra WeBeep request.
            if run.trigger == .automatic, engineHost.viewState.courseListFreshness == .current,
               lastRunCourses != engineHost.viewState.courses {
                lastRunCourses = engineHost.viewState.courses
            }
            if run.trigger == .manual {
                followUp.start(after: end, trigger: .manual)
            } else if !schedulerAwaitsRun {
                followUp.start(after: end, trigger: .automatic)
            }
            // A run refuses the acknowledgement of an excluded update: asked again now.
            notifications.deliver()
        }
    }
}
