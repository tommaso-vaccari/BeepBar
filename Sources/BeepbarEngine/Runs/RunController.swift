import BeepbarCore
import Foundation

// The runs slice (#457): `.startSync`, `.cancelSync`, progress, the summary and the failures, ported
// from `WeBeepAuthenticationController` (`startManualSync`, `beginTransfer`, `completeSync`,
// `finishReconciliation`, `failedSync`, `busySync`, `endOperation`, `cancelSynchronization`).
// Everything here runs on the engine actor; the Core coordinator, the credential store and the
// disk are awaited by one task per run, which re-checks `isLive` after every suspension. A run whose
// account, folder or site changed meanwhile is superseded: it ends without recording anything, as
// the 4.0.x `currentOperation` guard does.

/// Engine-private bookkeeping of the running run; none of it is published.
struct RunRuntime {
    var stamp: CourseStamp?
    var task: Task<Void, Never>?
    /// A superseded run's task, kept until it unwound: shutdown and the next run wait for it, so the
    /// folder's lease is free (a run that ignores cancellation for a while must not make the next one "busy").
    var retiredTask: Task<Void, Never>?
    var relay: ProgressRelay?
    /// The state before the run: what a cancelled run puts back and what a one-course run folds into.
    var stateBeforeSync: EngineSyncState?
    /// This run dropped or refused a restore: ending without a result has to restore it (4.0.x #270).
    var interruptedRestore = false
    /// `restoreSyncResult` calls reading right now.
    var restoresInFlight = 0
    /// The summary this session last saved or read for a folder (4.0.x `lastSavedSummary`); only
    /// ever compared for the outcome, never the time.
    var lastSaved: (rootID: UUID, summary: SyncCompletionSummary)?
    /// The same for the last incomplete result (#896).
    var lastSavedIncomplete: (rootID: UUID, summary: SyncCompletionSummary)?
    /// When the folder's last complete sync ended; published as `SyncStatusSnapshot.lastCompleteSyncAt`.
    var lastComplete: (rootID: UUID, at: Date)?
    /// The same for the incomplete sync saved after it: what "last sync" says while none was ever complete.
    var lastIncomplete: (rootID: UUID, at: Date)?
    /// What started the running run, and the network access it captured when it started (4.0.x captures
    /// "Risparmio dati" once: switching it mid-run changes the next run, not this one).
    var trigger: RunTrigger = .manual
    var networkAccess: NetworkAccess = .unrestricted
    /// `ScheduleRuntime.generation` when an automatic run started.
    var scheduleGeneration: UInt64 = 0
    /// The account, folder and site the pending excluded updates were reported for.
    var excludedStamp: CourseStamp?
    /// Test seam: awaited by `completeSync` after the summary is encoded and before it is published.
    var beforeRunState: (@Sendable () async -> Void)?
    /// Test seam: `.waiting` just before a run or the shutdown waits for a superseded run to unwind,
    /// `.joined` right after it did. With no suspension between them the wait did not happen.
    var onAwaitRetired: (@Sendable (RetiredWait) -> Void)?
}

enum RetiredWait: Sendable { case waiting, joined }

/// Why a run could not even start looking for courses.
private struct RunRefreshFailed: Error {}

extension BeepbarEngine {
    // MARK: Start and cancel

    /// Test seam: `hook` is awaited by the next completions after the summary is encoded and before it
    /// is published, the window in which a sign-out or a cancel must still stop the result.
    func setBeforeRunState(_ hook: (@Sendable () async -> Void)?) { runtime.beforeRunState = hook }
    func setOnAwaitRetired(_ hook: (@Sendable (RetiredWait) -> Void)?) { runtime.onAwaitRetired = hook }

    /// `.startSync`. Refusals follow 4.0.x: recovery blocked shows its state, a run or a course list
    /// load in flight refuses (`.busy`).
    func beginStartSync(_ scope: SyncRunScope) -> CourseOutcome { beginRun(scope, trigger: .manual) }

    /// A manual run (`.startSync`) or an automatic one (`.hostTick`, once `AutomaticSyncPolicy` said go):
    /// the same path, the trigger deciding the network access, the coordinator mode, how the end is
    /// reported and which notifications it may queue.
    func beginRun(_ scope: SyncRunScope, trigger: RunTrigger) -> CourseOutcome {
        guard platform.syncRunner != nil else { return .rejected(.unsupported) }
        guard state.account.state != .notConnected else { return .rejected(.notSignedIn) }
        if state.courses.recoveryBlocked {
            state.sync.phase = .recoveryBlocked
            return .rejected(.state)
        }
        guard state.sync.activeOperationID == nil, !state.courses.isLoading, !courseRuntime.adoptingRoot,
              state.courses.renamingCourseID == nil, choiceRuntime.task == nil else { return .rejected(.busy) }
        guard state.settings.rootPath != nil, rootMayBeUsable else { return .rejected(.state) }
        if case .course(let id) = scope, !state.courses.courses.contains(where: { $0.id == id }), !state.settings.enabledCourses.contains(id) {
            return .rejected(.notFound)
        }
        // A newer run supersedes what was not shown yet.
        withdrawNotifications(includingFileFacts: false)
        let operationID = UUID()
        let stamp = courseStamp
        choiceRuntime.serial += 1
        runtime.trigger = trigger
        runtime.networkAccess = trigger == .automatic && state.settings.dataSaver ? .dataSaver : .unrestricted
        runtime.scheduleGeneration = scheduleRuntime.generation
        // A pause promised a retry; a sync that starts ends it (4.0.x clears it when a sync starts).
        state.sync.schedule.pause = nil
        runtime.stamp = stamp
        runtime.stateBeforeSync = state.sync.phase
        runtime.interruptedRestore = runtime.restoresInFlight > 0
        runtime.relay = nil
        state.sync.activeOperationID = operationID
        state.sync.progress = nil
        state.sync.phase = .checking
        // Taken now: retired before it starts, this run would find itself there and wait for itself forever.
        let retired = runtime.retiredTask
        intake.beginWork()
        let task = Task { [weak self, intake] in
            defer { intake.endWork() }
            guard let self else { return }
            await self.runManual(operationID, scope: scope, stamp: stamp, after: retired)
        }
        runtime.task = task
        runBox.set(task)
        return CourseOutcome()
    }

    /// `.cancelSync`: cancels the task; the run ends itself as `.cancelled` when it unwinds.
    func cancelRun() -> CourseOutcome {
        guard state.sync.activeOperationID != nil else { return CourseOutcome() }
        runtime.task?.cancel()
        if state.sync.phase == .checking || state.sync.phase == .syncing { state.sync.phase = .cancelling }
        return CourseOutcome()
    }

    // MARK: The run

    private func runManual(_ operationID: UUID, scope: SyncRunScope, stamp: CourseStamp, after retired: Task<Void, Never>?) async {
        // The previous run, if it was superseded, must have released the folder.
        await awaitRetired(retired)
        do {
            // A course ticked a moment ago has its scope written by a task of its own: the run must
            // see it, or the course's folder identity is never recorded (#456).
            await awaitScopeWrites()
            try Task.checkCancellation()
            guard isLive(operationID) else { return }
            // Only a list Moodle confirmed in this session selects anything (#98): ask first.
            // The same request validates the identity the folder is checked against (#581). An automatic
            // run always asks for the enrolments, as 4.0.x: nobody is looking at the list.
            if runtime.trigger == .automatic || state.courses.freshness != .current || validatedIdentity == nil,
               state.account.state == .connected {
                _ = try loadRunToken()
                do {
                    try await refreshCoursesForRun()
                } catch where !(error is CancellationError) && !(error is WeBeepAPIError) && !(error is CredentialStoreError) {
                    // The list could not be confirmed because the folder's names cannot be read: say that.
                    guard courseRuntime.namesError != nil, case .unavailable(let reason) = rootAuthorization else { throw error }
                    failedSync(operationID, error: nil, local: .failed(.local(RootOwnershipMessages.unavailable(reason))))
                    return
                }
                try Task.checkCancellation()
                guard isLive(operationID) else { return }
            }
            // The folder first: opening it can change the folder names and the selection.
            if await resolveOwnership() {
                refreshOpenMaterials()
                publish([.courses], rejection: nil)
            }
            try Task.checkCancellation()
            guard isLive(operationID) else { return }
            if case .unavailable(let reason) = rootAuthorization {
                failedSync(operationID, error: nil, local: .failed(.local(RootOwnershipMessages.unavailable(reason))))
                return
            }
            let confirmed = state.courses.selectedForSync
            var only: Int64?
            if case .course(let id) = scope { only = id }
            let selected = state.courses.courses.filter { confirmed.contains($0.id) && (only == nil || $0.id == only) }
            guard !selected.isEmpty else {
                conclude(operationID, outcome: .unconfigured, phase: nil)
                return
            }
            guard state.settings.rootPath != nil, let runner = platform.syncRunner?(courseSite) else {
                conclude(operationID, outcome: .unconfigured, phase: .needsFolder)
                return
            }
            // The launch recovery made just above may have left the folder blocked.
            guard authorizedRoot != nil, !state.courses.recoveryBlocked else {
                conclude(operationID, outcome: .unconfigured, phase: nil)
                return
            }
            let targets = selected.map { SyncTarget(courseID: $0.id, localFolder: $0.folder) }
            let token = try loadRunToken()
            guard isLive(operationID) else { return }
            try await runner.prepare()
            guard isLive(operationID) else { return }
            guard let (rootID, rootPath) = authorizedRoot else {
                conclude(operationID, outcome: .unconfigured, phase: nil)
                return
            }
            let relay = beginTransfer(operationID, targets: targets)
            let request = SyncRunRequest(
                rootID: rootID, rootPath: rootPath, token: token, targets: targets, platformName: courseSite.platformName,
                mode: runtime.trigger == .automatic ? .automatic : .manual, networkAccess: runtime.networkAccess)
            let result = try await runner.synchronize(
                request, links: linkSink(operationID), progress: progressSink(relay, operationID: operationID))
            await completeSync(operationID, runner: runner, rootID: rootID, progress: result, only: only)
        } catch is CancellationError {
            cancelledSync(operationID)
        } catch let error as WeBeepAPIError {
            await failedRequest(operationID, error: error)
        } catch let error as CredentialStoreError {
            credentialFailed(operationID, error)
        } catch is CourseMaterialsCleanupError {
            failedSync(operationID, error: nil, local: .failed(.local(CourseMaterialsCleanupError.message)))
        } catch is RootOperationGateError {
            busySync(operationID)
        } catch let error as RemoteMoveRecoveryError {
            failedSync(operationID, error: nil, local: .failed(.local(SyncCopy.unreadableMoveMessage(error.path))))
        } catch is PendingCourseFolderRenameError {
            // Local recovery (#459) must settle the rename; course changes stay refused meanwhile.
            failedSync(operationID, error: nil, local: .recoveryBlocked, blocksRecovery: true)
        } catch {
            failedSync(operationID, error: nil, local: .failed(.partialSync))
        }
    }

    /// Waits for a superseded run to unwind (it holds the folder's lease until it does). Called by shutdown.
    func awaitRetiredRun() async { await awaitRetired(runtime.retiredTask) }

    private func awaitRetired(_ retired: Task<Void, Never>?) async {
        guard let retired else { return }
        runtime.onAwaitRetired?(.waiting)
        await retired.value
        runtime.onAwaitRetired?(.joined)
        // Cleared only if still the same task: a run superseded meanwhile has stored its own.
        if runtime.retiredTask == retired { runtime.retiredTask = nil }
    }

    /// A run is live while it is the active one and the account, folder and site it started under
    /// still hold. A superseded run is ended on the spot, recording nothing. Every stamp change
    /// publishes in the same actor turn, and `publish` supersedes and cancels the run, so a run
    /// cannot observe a changed stamp without having been cancelled already.
    private func isLive(_ operationID: UUID) -> Bool {
        guard state.sync.activeOperationID == operationID, !state.isShutDown else { return false }
        guard let stamp = runtime.stamp, isCurrent(stamp) else {
            supersedeRun()
            publish([.syncStatus], rejection: nil)
            return false
        }
        return true
    }

    /// Ends the active run without a record: sign-out, a new account, a site or a folder change
    /// mid-run. The task is cancelled so it stops holding the folder's lease.
    func supersedeRun() {
        guard state.sync.activeOperationID != nil else { return }
        runtime.task?.cancel()
        runtime.retiredTask = runtime.task
        let before = runtime.stateBeforeSync
        let automatic = runtime.trigger == .automatic
        let generation = runtime.scheduleGeneration
        endRun()
        state.sync.phase = .afterRun(restoring: before)
        // A superseded automatic run records nothing, but the schedule still needs its next estimate.
        if automatic { finishSchedule(generation: generation, deferred: false, watchNetwork: false) }
    }

    func supersedeRunIfStale() -> Bool {
        guard state.sync.activeOperationID != nil, let stamp = runtime.stamp, !state.isShutDown, !isCurrent(stamp) else { return false }
        supersedeRun()
        return true
    }

    private func endRun() {
        runtime.relay?.close()
        runtime.relay = nil
        runtime.task = nil
        runBox.set(nil)
        runtime.stamp = nil
        runtime.stateBeforeSync = nil
        runtime.interruptedRestore = false
        runtime.trigger = .manual
        state.sync.activeOperationID = nil
        state.sync.transferringCourseIDs = []
        state.sync.progress = nil
        dropListingsAfterRun()
        // The run may have changed the files on screen.
        refreshOpenMaterials()
    }

    func loadRunToken() throws -> String {
        do {
            guard let token = try platform.credentials.load() else { throw CredentialStoreError.absent }
            // A token other than the validated one opens nothing until it is validated.
            checkReadGrant(token: token)
            revokeIdentity(unlessOf: token)
            return token
        } catch let error as CredentialStoreError {
            throw error
        } catch {
            throw CredentialStoreError.corrupt
        }
    }

    /// The refresh the 4.0.x run makes before it selects courses: waits for it to end and throws what
    /// it failed with, so the run maps it like any other failure.
    private func refreshCoursesForRun() async throws {
        let outcome = beginRefresh(forRun: true)
        if let rejection = outcome.rejection {
            // The credential went between the check and the load: the account is forgotten already.
            publish(outcome.extra + [.courses], rejection: nil)
            throw rejection == .notSignedIn ? CredentialStoreError.absent : RunRefreshFailed()
        }
        // Cancelling the run cancels the refresh it waits for, so a cancel or a shutdown never waits for the network.
        if let refresh = courseRuntime.refreshTask {
            await withTaskCancellationHandler { await refresh.value } onCancel: { refresh.cancel() }
        }
        try Task.checkCancellation()
        // A list confirmed earlier in the session does not stand in for the one this run asked for: it
        // fails with what the request failed with, as 4.0.x. A blocked folder ends the run further on.
        guard state.courses.freshness == .current, courseRuntime.lastRefreshError == nil || state.courses.recoveryBlocked else {
            throw courseRuntime.lastRefreshError ?? RunRefreshFailed()
        }
    }

    /// Opens the progress stream of `operationID` and shows the sync as running. A run that was
    /// cancelled or replaced gets a closed relay, so nothing it reports is ever shown.
    private func beginTransfer(_ operationID: UUID, targets: [SyncTarget]) -> ProgressRelay {
        let relay = ProgressRelay(
            clock: platform.clock,
            interval: runtime.trigger == .automatic ? ProgressRelay.automaticInterval : ProgressRelay.manualInterval)
        guard state.sync.activeOperationID == operationID, !Task.isCancelled else {
            relay.close()
            return relay
        }
        runtime.relay = relay
        // Use the runner's exact post-refresh scope, including a one-course run (#365, #1064).
        state.sync.transferringCourseIDs = Set(targets.map(\.courseID))
        state.sync.progress = SyncProgress(completed: 0, total: 0, installed: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0)
        state.sync.phase = .syncing
        publish([.syncStatus], rejection: nil)
        return relay
    }

    /// The progress callback handed to the coordinator. It runs on the sync's own tasks: the throttle
    /// decides there, and the actor is entered only for the updates it keeps.
    private nonisolated func progressSink(_ relay: ProgressRelay, operationID: UUID) -> @Sendable (SyncProgress) async -> Void {
        return { [weak self] progress in
            guard let update = relay.accept(progress) else { return }
            await self?.progressAccepted(update, relay: relay, operationID: operationID)
        }
    }

    /// The recordings a course publishes as links on its page: the run's own requests returned them (#488).
    /// Worked out on the run's task. Dropped once the run was superseded, so never kept for another account.
    private nonisolated func linkSink(_ operationID: UUID) -> SyncRunner.LinkSink {
        return { [weak self] links in
            let lessons = WeBeepLinkedRecordings.lessons(byCourse: links)
            let complete = Set(links.filter(\.value.isComplete).keys)
            await self?.linksFound(lessons, complete: complete, operationID: operationID)
        }
    }

    private func linksFound(_ lessons: [ManualWebexLesson], complete: Set<Int64>, operationID: UUID) {
        guard state.sync.activeOperationID == operationID, !state.isShutDown, let stamp = runtime.stamp, isCurrent(stamp) else { return }
        adoptLinkedLessons(lessons, coursesRead: complete)
    }

    private func progressAccepted(_ update: SyncProgress, relay: ProgressRelay, operationID: UUID) {
        guard relay.isCurrent, state.sync.activeOperationID == operationID, let stamp = runtime.stamp, isCurrent(stamp) else { return }
        guard state.sync.progress != update else { return }
        state.sync.progress = update
        publish([.syncStatus], rejection: nil)
    }

    // MARK: Ending

    /// Ends `operationID`: records how it ended (unless `outcome` is nil), puts `phase` on screen, or
    /// the state from before the run when `phase` is nil, and publishes once. `then` runs after the
    /// run is gone and before the publish, for changes that must not supersede it (a forgotten account).
    private func conclude(
        _ operationID: UUID, outcome: RunOutcome?, phase: EngineSyncState?, summary: SyncCompletionSummary? = nil,
        pendingChoiceCount: Int? = nil, then: () -> [EngineEvent] = { [] }
    ) {
        guard state.sync.activeOperationID == operationID else { return }
        var events: [EngineEvent] = [.syncStatus]
        let before = runtime.stateBeforeSync
        let trigger = runtime.trigger
        let generation = runtime.scheduleGeneration
        let interruptedRestore = runtime.interruptedRestore
        endRun()
        if case .completed? = outcome { endServerBackoff() }
        if let outcome {
            state.sync.recentRuns.append(RunEnd(
                operationID: operationID, trigger: trigger, outcome: outcome, generation: state.generation + 1, summary: summary,
                pendingChoiceCount: pendingChoiceCount, finishedAt: platform.clock.now(),
                accountEpoch: state.account.accountEpoch, rootID: state.settings.rootID))
            if state.sync.recentRuns.count > SyncStatusSnapshot.recentRunLimit { state.sync.recentRuns.removeFirst() }
            events.append(.runEnded)
        }
        state.sync.phase = phase ?? .afterRun(restoring: before)
        events.insert(contentsOf: then(), at: 0)
        if trigger == .automatic {
            let end = outcome.map(Self.deferral(of:)) ?? (deferred: false, network: false)
            finishSchedule(generation: generation, deferred: end.deferred, watchNetwork: end.network)
        }
        if let outcome { events += refreshRecordings(after: outcome, trigger: trigger) }
        publish(events, rejection: nil)
        let lacksResult = switch state.sync.phase {
        case .readyUnchecked, .conflicts(_, nil): true
        default: false
        }
        // An older all-clear must not cover this run's failures (#412).
        if interruptedRestore, lacksResult, (summary?.failures ?? 0) == 0 {
            restoreInBackground { await $0.restoreSyncResult() }
        } else if pendingChoiceCount == nil, outcome != .pendingChoicesUnreadable {
            // A completed run read the choices itself; one that could not read them has just tried.
            reloadChoicesAfterRun()
        }
    }

    private func cancelledSync(_ operationID: UUID) {
        guard isLive(operationID) else { return }
        platform.log.log(.info, "sync cancelled")
        conclude(operationID, outcome: .cancelled, phase: nil)
    }

    /// A manual sync found the folder busy with a rename, a module move or a conflict being resolved.
    private func busySync(_ operationID: UUID) {
        guard isLive(operationID) else { return }
        if runtime.trigger == .automatic {
            // 4.0.x `deferredAutomaticSync`: nothing is shown, the state from before the run comes back, the schedule retries.
            conclude(operationID, outcome: .deferredWhileBusy, phase: nil)
            return
        }
        conclude(operationID, outcome: .localFailure, phase: .failed(.local(SyncCopy.folderBusy)))
    }

    /// A request failed. A cancelled run ends as cancelled whatever the request answered: it records
    /// no failure or pause and starts no watch. An automatic Data Saver run that lost its connection
    /// asks what the network is now: the path that changed under it may be why. The read suspends the
    /// actor, so a cancel is looked for again after it, and `failedSync` checks the run is still live.
    private func failedRequest(_ operationID: UUID, error: WeBeepAPIError) async {
        guard !Task.isCancelled else { return cancelledSync(operationID) }
        var network: NetworkSnapshot?
        if state.sync.activeOperationID == operationID, runtime.trigger == .automatic, runtime.networkAccess == .dataSaver,
           SyncServiceFailure(error) == .connectivity {
            network = await platform.network.current()
            guard !Task.isCancelled else { return cancelledSync(operationID) }
        }
        failedSync(operationID, error: error, network: network)
    }

    /// `local`: what a failure that is not the service's puts on screen. `blocksRecovery`: the run
    /// refused because a course-folder rename is unfinished (`PendingCourseFolderRenameError`, #183).
    private func failedSync(
        _ operationID: UUID, error: WeBeepAPIError?, local: EngineSyncState = .failed(.partialSync), blocksRecovery: Bool = false,
        network: NetworkSnapshot? = nil
    ) {
        guard isLive(operationID) else { return }
        let automatic = runtime.trigger == .automatic
        // Error types only: a message could carry a path or a token.
        platform.log.log(.error, "sync failed errorType=\(error.map { String(reflecting: type(of: $0)) } ?? "local")")
        guard let error else {
            conclude(operationID, outcome: .localFailure, phase: local) {
                var events: [EngineEvent] = []
                if blocksRecovery {
                    state.courses.recoveryBlocked = true
                    events.append(.courses)
                    refreshModuleMoves()
                }
                // 4.0.x: an automatic run that fails locally says "Sincronizzazione incompleta".
                if automatic { events += notifyIssue(.partialSync) }
                return events
            }
            return
        }
        noteServerRefusal(error)
        let failure = SyncServiceFailure(error)
        // 4.0.x `pausedMidRun`: with Data Saver on, a refusal because the network changed under the run is a
        // pause, not an outage. An ordinary network now means it was a real outage. Only the two causes the
        // system refuses requests for count: a metered connection (Windows) never refuses one, so a connection
        // error there is a real outage and `.metered` stays a pre-run decision.
        if automatic, failure == .connectivity, runtime.networkAccess == .dataSaver,
           let pause = network.flatMap(Self.pause(on:)), pause != .metered {
            platform.log.log(.info, "automatic sync deferred midway reason=data-saver")
            let showPause = state.settings.dataSaver
            conclude(operationID, outcome: .pausedMidRun(pause), phase: nil) {
                // Turned off while the run went: nothing to show, and the retry runs without limits.
                state.sync.schedule.pause = showPause ? pause : nil
                scheduleRuntime.pauseRootID = state.settings.rootID
                return []
            }
            return
        }
        let phase: EngineSyncState
        switch failure {
        case .authenticationExpired: phase = .failed(.authenticationExpired)
        case .connectivity: phase = .failed(.connectivity)
        case .serviceUnavailable: phase = .failed(.serviceUnavailable)
        case .incompatibleResponse: phase = .failed(.incompatibleResponse)
        }
        conclude(operationID, outcome: .serviceFailure(failure), phase: phase) {
            var events = failure == .authenticationExpired ? expireCredentialForRun() : []
            if automatic {
                switch failure {
                case .authenticationExpired: events += notifyIssue(.authenticationExpired)
                case .serviceUnavailable:
                    // A server that asks to slow down is not down, and BeepBar comes back by itself (#866).
                    if case .throttled = error { break }
                    events += notifyIssue(.serviceUnavailable)
                case .incompatibleResponse: events += notifyIssue(.incompatibleResponse)
                case .connectivity: break
                }
            }
            return events
        }
    }

    /// Moodle no longer accepts the token (4.0.x `expireCredential`), as `.expireCredential` does.
    private func expireCredentialForRun() -> [EngineEvent] {
        guard state.account.state == .connected else { return [] }
        var events: [EngineEvent] = []
        if updateSettings([.credentialExpired(true)]) { events.append(.settings) }
        state.account.state = .expired
        events.append(.account)
        return events
    }

    /// The stored token could not be read (4.0.x `handleCredentialStorageError`): anything but a
    /// failed write forgets the account.
    private func credentialFailed(_ operationID: UUID, _ error: CredentialStoreError) {
        guard isLive(operationID) else { return }
        platform.log.log(.error, "sync stopped: credential unavailable")
        conclude(operationID, outcome: .credentialUnavailable, phase: error == .write ? .failed(.credentialUnavailable) : .loginRequired) {
            guard error != .write else { return [] }
            loseAccount()
            return [.account]
        }
    }

    // MARK: Completion

    /// Publishes the end of `operationID`, which synced the folder `rootID`. The identity is checked
    /// again after every suspension: if the folder was replaced meanwhile the run ends superseded
    /// instead of reporting over the new folder (#167).
    private func completeSync(_ operationID: UUID, runner: any SyncRunner, rootID: UUID, progress: SyncProgress, only: Int64?) async {
        guard isLive(operationID) else { return }
        let pending: PendingChoiceCounts
        do {
            pending = try await runner.pendingChoices(rootID: rootID)
        } catch {
            guard isLive(operationID) else { return }
            if Task.isCancelled { cancelledSync(operationID); return }
            conclude(operationID, outcome: .pendingChoicesUnreadable, phase: .failed(.local(SyncCopy.pendingChoicesUnreadable)))
            return
        }
        guard isLive(operationID), state.settings.rootID == rootID, !Task.isCancelled else {
            finishWithoutResult(operationID)
            return
        }
        let now = platform.clock.now()
        // This run's own result is what its record carries (#412); the status shows the aggregate.
        let own = SyncCompletionSummary(progress: progress, completedAt: now)
        // A one-course run (#365) is folded into the last complete result; with none to fold into
        // it publishes no result at all, so it can never stand for a sync of every course.
        let aggregate: SyncCompletionSummary?
        if let only {
            aggregate = runtime.stateBeforeSync?.summary?.replacingCourse(only, with: progress)
        } else {
            aggregate = own
        }
        // Only a successful aggregate is saved as the last complete sync, and it is the aggregate's failures
        // that decide, not this run's: a course A run must not publish an all-clear while course B still has
        // failures (#412). An incomplete one is saved apart, to be shown again after a restart (#896).
        // The encode runs off the actor while this run is still the active one, and before the guard
        // below, which then also drops a result superseded or cancelled during it (R01, #109).
        let encoded: EncodedSyncSummary? = if let aggregate { await EncodedSyncSummary.encode(aggregate) } else { nil }
        await runtime.beforeRunState?()
        // Cancellation keeps the operation until its task unwinds: checking the id alone would
        // publish a completed result over the user's pending cancellation.
        guard isLive(operationID), state.settings.rootID == rootID, !Task.isCancelled else {
            finishWithoutResult(operationID)
            return
        }
        let open = pending.conflicts
        let phase: EngineSyncState
        if let encoded, encoded.summary.failures == 0 {
            phase = open == 0 ? .synced(encoded.summary) : .conflicts(open, encoded.summary)
            saveSuccessfulResult(encoded.summary, data: encoded.data, rootID: rootID)
        } else if let encoded {
            phase = .partial(encoded.summary)
            saveIncompleteResult(encoded.summary, data: encoded.data, rootID: rootID)
        } else {
            // One-course run with no earlier complete result: pending choices are shown, the state
            // goes back to what it was.
            phase = open == 0 ? .afterRun(restoring: runtime.stateBeforeSync) : .conflicts(open, nil)
        }
        // Delivered with this run's result; acknowledged only when the host confirms (#410).
        // A one-course run reports only its course: the other courses' pending updates stay.
        func replaced(_ updates: [ExcludedUpdate]) -> [ExcludedUpdate] {
            (only.map { course in updates.filter { $0.courseID != course } } ?? []) + progress.excludedUpdates
        }
        state.sync.excludedUpdates = replaced(state.sync.excludedUpdates)
        state.sync.reportedExcludedUpdates = replaced(state.sync.reportedExcludedUpdates)
        runtime.excludedStamp = courseStamp
        let trigger = runtime.trigger
        conclude(
            operationID, outcome: .completed(conflicts: progress.conflicts, failures: progress.failures), phase: phase, summary: own,
            pendingChoiceCount: pending.conflicts + pending.remoteChanges) {
            // The run's own read of both lists is the choices' reload after a run (4.0.x does it once the sync ends).
            state.choices.items = pending.choices
            // After the run is gone, in the same publish: the queue and the status change together.
            return notificationsAfterRun(trigger: trigger, progress: progress, pending: pending)
        }
    }

    /// A run whose result may not be published: cancelled, or its folder was replaced (superseded,
    /// which records nothing).
    private func finishWithoutResult(_ operationID: UUID) {
        guard state.sync.activeOperationID == operationID else { return }
        if Task.isCancelled && state.settings.rootID != nil, let stamp = runtime.stamp, isCurrent(stamp) {
            cancelledSync(operationID)
        } else {
            supersedeRun()
            publish([.syncStatus], rejection: nil)
        }
    }

    /// The last-successful-sync time is written on every successful run on purpose (performance
    /// plan, summary saving, R01 and #277): it is what the user reads as "last synced". The summary
    /// key is skipped when the stored summary already says the same thing but for the time.
    private func saveSuccessfulResult(_ summary: SyncCompletionSummary, data: Data?, rootID: UUID) {
        if EngineSettings.lastSuccessfulReconciliation(in: platform.settings, root: rootID) != summary.completedAt {
            EngineSettings.setLastSuccessfulReconciliation(summary.completedAt, in: platform.settings, root: rootID)
        }
        recordSavedResultRoot(rootID)
        runtime.lastComplete = (rootID, summary.completedAt)
        EngineSettings.clearLastIncomplete(in: platform.settings, root: rootID)
        runtime.lastSavedIncomplete = nil
        runtime.lastIncomplete = nil
        if let data {
            if let saved = runtime.lastSaved, saved.rootID == rootID, saved.summary.hasSameOutcome(as: summary) { return }
            EngineSettings.setLastSuccessfulSummary(data, in: platform.settings, root: rootID)
            runtime.lastSaved = (rootID, summary)
        }
    }

    /// Like `saveSuccessfulResult`, with keys of its own: the last complete sync keeps its time and summary
    /// (#896). A file that always fails makes every run incomplete, so an unchanged outcome writes only the
    /// time here too (#277).
    private func saveIncompleteResult(_ summary: SyncCompletionSummary, data: Data?, rootID: UUID) {
        if EngineSettings.lastIncompleteReconciliation(in: platform.settings, root: rootID) != summary.completedAt {
            EngineSettings.setLastIncompleteReconciliation(summary.completedAt, in: platform.settings, root: rootID)
        }
        recordSavedResultRoot(rootID)
        runtime.lastIncomplete = (rootID, summary.completedAt)
        if let data {
            if let saved = runtime.lastSavedIncomplete, saved.rootID == rootID, saved.summary.hasSameOutcome(as: summary) { return }
            EngineSettings.setLastIncompleteSummary(data, in: platform.settings, root: rootID)
            runtime.lastSavedIncomplete = (rootID, summary)
        }
    }

    /// Results are keyed by reusable folder id, so retiring an account removes every folder's, as
    /// 4.0.x does. A store that cannot list its keys reaches only the indexed and the current folder.
    func clearSavedSyncResults() {
        runtime.lastSaved = nil
        runtime.lastSavedIncomplete = nil
        runtime.lastComplete = nil
        runtime.lastIncomplete = nil
        var roots = Set(savedResultRoots())
        if let rootID = state.settings.rootID { roots.insert(rootID.uuidString) }
        let prefixes = [EngineSettings.Key.lastSuccessfulSummaryPrefix, EngineSettings.Key.lastSuccessfulReconciliationPrefix,
                        EngineSettings.Key.lastIncompleteSummaryPrefix, EngineSettings.Key.lastIncompleteReconciliationPrefix]
        var names = Set(prefixes.flatMap { prefix in roots.map { prefix + $0 } })
        // Also the results 4.0.x saved for other folders, which no index names.
        for prefix in prefixes { names.formUnion(platform.settings.keys(withPrefix: prefix) ?? []) }
        for name in names where platform.settings.value(name) != nil { platform.settings.set(nil, for: name) }
        if platform.settings.value(EngineSettings.Key.savedResultRoots) != nil { platform.settings.set(nil, for: EngineSettings.Key.savedResultRoots) }
    }

    private func savedResultRoots() -> [String] {
        if case .strings(let roots)? = platform.settings.value(EngineSettings.Key.savedResultRoots) { return roots }
        return []
    }

    private func recordSavedResultRoot(_ rootID: UUID) {
        var roots = savedResultRoots()
        guard !roots.contains(rootID.uuidString) else { return }
        roots.append(rootID.uuidString)
        platform.settings.set(.strings(roots), for: EngineSettings.Key.savedResultRoots)
    }

    // MARK: Idle state

    /// While nothing runs the status follows the account, the folder and the recovery state, in the
    /// order 4.0.x `restorePersistedSyncState` checks them. Only states that came from them are
    /// replaced: a failure or a result stays until the next run or restore.
    func reconcileIdlePhase() {
        guard state.sync.activeOperationID == nil else { return }
        let phase = state.sync.phase
        let derived: EngineSyncState?
        // A folder whose recovery could not run is not granted and not `recoveryBlocked`, and asks for
        // the same action (4.0.x showed it for a launch recovery that threw). The failure of a run
        // that tried it again stays.
        var recoveryFailed = rootAuthorization == .unavailable(.recoveryFailed)
        if recoveryFailed, case .failed(.local) = phase { recoveryFailed = false }
        if state.courses.recoveryBlocked || recoveryFailed {
            // A retry shows "starting" while it runs (4.0.x `retryRecovery` sets it).
            derived = state.choices.isRecovering ? .starting : .recoveryBlocked
        } else if state.account.state == .expired {
            derived = .failed(.authenticationExpired)
        } else if state.account.state == .notConnected {
            derived = credentialUnreadable ? .failed(.credentialUnavailable) : .loginRequired
        } else if state.settings.rootPath == nil || (state.settings.rootID == nil && rootAuthorization != .unverified) {
            // A folder chosen before Moodle confirmed the account has no id until it is checked: it
            // is not missing.
            derived = .needsFolder
        } else {
            derived = nil
        }
        if let derived {
            if phase != derived { state.sync.phase = derived }
            return
        }
        switch phase {
        case .starting, .loginRequired, .needsFolder, .recoveryBlocked, .failed(.authenticationExpired): state.sync.phase = .readyUnchecked
        default: break
        }
    }

    static func initialPhase(account: AccountSnapshot, settings: EngineSettings) -> EngineSyncState {
        switch account.state {
        case .notConnected: .loginRequired
        case .expired: .failed(.authenticationExpired)
        case .connected: settings.rootPath == nil ? .needsFolder : .readyUnchecked
        }
    }

    /// A result on screen belongs to the account and the folder that produced it, and so does the one a
    /// run would put back.
    func dropSyncResult() {
        switch state.sync.phase {
        case .synced, .conflicts, .partial: state.sync.phase = .readyUnchecked
        default: break
        }
        runtime.stateBeforeSync = nil
    }

    /// Shows the last saved result of the current folder, as 4.0.x `restorePersistedSyncState` does:
    /// at launch, after a login and after a folder is adopted. Nothing happens when nothing is saved and nothing waits
    /// for a choice. A newer identity, or a run, makes the result stale and it is dropped. An expired
    /// account gets its choices only, which can be resolved offline: the status keeps asking for the login.
    func restoreSyncResult() async {
        guard state.sync.activeOperationID == nil else {
            runtime.interruptedRestore = true
            return
        }
        guard state.account.state != .notConnected,
              !state.courses.recoveryBlocked, !state.choices.isBusy,
              let rootID = authorizedRoot?.id else { return }
        runtime.restoresInFlight += 1
        defer { runtime.restoresInFlight -= 1 }
        let stamp = courseStamp
        let serial = choiceRuntime.serial
        let timestamp = EngineSettings.lastSuccessfulReconciliation(in: platform.settings, root: rootID)
        let savedSummary = EngineSettings.lastSuccessfulSummary(in: platform.settings, root: rootID)
        let incompleteTime = EngineSettings.lastIncompleteReconciliation(in: platform.settings, root: rootID)
        let savedIncomplete = EngineSettings.lastIncompleteSummary(in: platform.settings, root: rootID)
        // A result saved before the index existed (4.0.x) joins it where the store cannot list keys,
        // so retiring the account clears it; a store that lists finds it by its key.
        if timestamp != nil || savedSummary != nil, platform.settings.keys(withPrefix: EngineSettings.Key.savedResultRoots) == nil {
            recordSavedResultRoot(rootID)
        }
        // A large Activity summary can take more than a frame to decode: off the actor.
        let (summary, savedIncompleteSummary) = await Task.detached(priority: .userInitiated) {
            func decode(_ data: Data?) -> SyncCompletionSummary? { data.flatMap { try? JSONDecoder().decode(SyncCompletionSummary.self, from: $0) } }
            return (decode(savedSummary), decode(savedIncomplete))
        }.value
        var conflicts = 0
        var unreadable = false
        var loaded: [PendingChoice]?
        if let runner = platform.syncRunner?(courseSite) {
            do {
                let counts = try await runner.pendingChoices(rootID: rootID)
                conflicts = counts.conflicts
                loaded = counts.choices
            } catch { unreadable = true }
        }
        guard choiceIsLive(serial, stamp), state.account.state != .notConnected,
              state.sync.activeOperationID == nil, authorizedRoot?.id == rootID,
              !state.courses.recoveryBlocked, !state.choices.isBusy else { return }
        // The folder's choices come with its result: at launch and after a folder is adopted.
        let choicesBefore = state.choices
        if let loaded { state.choices.items = loaded }
        guard state.account.state == .connected else {
            if state.choices != choicesBefore { publish([.status], rejection: nil) }
            return
        }
        var restored: SyncCompletionSummary?
        if let summary {
            runtime.lastSaved = (rootID, summary)
            // A run with nothing new saves only the time key: the later of the two is the last sync.
            restored = timestamp.map { summary.withCompletionTime(atLeast: $0) } ?? summary
        } else if let timestamp {
            let legacy = SyncCompletionSummary(completedAt: timestamp, added: 0, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)
            restored = legacy
            // A timestamp-only install (4.0.x) is converted once, as 4.0.2 did; later restores read it.
            if !unreadable, conflicts == 0, let data = try? JSONEncoder().encode(legacy) {
                EngineSettings.setLastSuccessfulSummary(data, in: platform.settings, root: rootID)
                runtime.lastSaved = (rootID, legacy)
            }
        }
        var incomplete = savedIncompleteSummary
        if let saved = incomplete {
            runtime.lastSavedIncomplete = (rootID, saved)
            // One older than the last complete sync was left behind by a version that does not clear it
            // (4.1.0 and earlier, after a downgrade): that sync has since succeeded.
            let current = incompleteTime.map { saved.withCompletionTime(atLeast: $0) } ?? saved
            incomplete = restored.map { current.completedAt < $0.completedAt } == true ? nil : current
        }
        let completeAt = restored?.completedAt
        let shownAt = completeAt ?? incomplete?.completedAt
        let timeChanged = shownAt != nil && state.sync.lastSyncAt != shownAt
        if let completeAt { runtime.lastComplete = (rootID, completeAt) }
        if let incomplete { runtime.lastIncomplete = (rootID, incomplete.completedAt) }
        let phase: EngineSyncState
        if unreadable {
            phase = .failed(.local(SyncCopy.pendingChoicesUnreadable))
        } else if let incomplete {
            // As the run itself showed it, open choices or not.
            phase = .partial(incomplete)
        } else if conflicts > 0 {
            phase = .conflicts(conflicts, restored)
        } else if let restored {
            phase = .synced(restored)
        } else if case .conflicts = state.sync.phase {
            phase = .readyUnchecked
        } else {
            // Nothing to show, but the choices may have changed (publish announces that).
            if state.choices != choicesBefore { publish([.status], rejection: nil) }
            return
        }
        guard state.sync.phase != phase else {
            if timeChanged { publish([.syncStatus], rejection: nil) }
            else if state.choices != choicesBefore { publish([.status], rejection: nil) }
            return
        }
        state.sync.phase = phase
        publish([.syncStatus], rejection: nil)
    }

    // MARK: Delivery of excluded-material updates (#410)

    /// `.acknowledgeExcludedUpdates`: the host showed these updates, so their revisions are recorded
    /// as notified for the account and folder they were reported for. What this account and folder
    /// do not have pending is ignored. A failed write keeps them pending, so the next run reports
    /// them again.
    func acknowledgeExcluded(_ updates: [ExcludedUpdate]) async -> CourseOutcome {
        let stamp = courseStamp
        let pending = state.sync.excludedUpdates
        let matching = updates.filter { pending.contains($0) }
        guard !matching.isEmpty, runtime.excludedStamp == stamp else { return CourseOutcome() }
        guard let rootID = authorizedRoot?.id, let runner = platform.syncRunner?(courseSite) else { return .rejected(.state) }
        do {
            try await runner.acknowledgeExcludedUpdates(matching, rootID: rootID)
        } catch {
            return .rejected(.io)
        }
        // The write was scoped to the folder it was reported for; what is shown goes only if it still is theirs.
        guard isCurrent(stamp) else { return CourseOutcome() }
        state.sync.excludedUpdates.removeAll { matching.contains($0) }
        return CourseOutcome()
    }
}
