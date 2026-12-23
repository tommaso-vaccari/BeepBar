import BeepbarCore
import Foundation

// The automatic schedule (#458), ported from `WeBeepAuthenticationController`
// (`configureBackgroundScheduler`, `runAutomaticSync`, `deferredAutomaticSync`, `pausedMidRun`,
// `dataSaverPause`). Split decided on #458: the engine owns the policy (is a schedule wanted, the
// interval, eligibility, deferral, Data Saver, low power and metered pauses, what to run); the HOST
// OWNS THE TIMER and sends `.hostTick` when it fires.
//
// B2 (#440): the engine never polls. There is no timer and no task waiting on a clock: `nextAutomaticRun`
// is a date computed from `EngineClock.now()`, and the only tasks this file ever starts are the two
// network-return watches. Each exists only while something waits for the network, holds one
// `NetworkStatus.changes()` subscription for the whole failure episode, and is gone on success, on
// another kind of failure, on a user command, on a rebuilt schedule (the schedule's watch), on a new
// account or folder, and at shutdown.
//
// DUPLICATION (#464): `ScheduleConfiguration` is the app's `BackgroundScheduleConfiguration`; the pause
// texts are the app's `DataSaverPause` extension (same `tr` pairs). The Mac switch deletes the app's.

/// What the host needs to drive its timer.
public struct ScheduleSnapshot: Sendable, Equatable {
    /// `BackgroundSchedulePolicy.shouldSchedule` over the settings, the account, the folder, the
    /// selection and the recovery state. While false the host runs no timer.
    public internal(set) var isWanted = false
    /// The interval the host's timer uses, in seconds (`EngineSettings.automaticIntervals`).
    public internal(set) var intervalSeconds = EngineSettings.defaultAutomaticInterval
    /// The last tick did not run (low power, busy, a Data Saver pause, a connection failure): the host
    /// should call `.hostTick` again soon, at a time of its choosing (macOS chooses it itself, #347).
    /// Cleared by the next tick and by a rebuilt schedule.
    public internal(set) var retryPending = false
    /// Why Data Saver holds automatic sync back, while it does; shown over the last result.
    public internal(set) var pause: SchedulePause?

    public var pauseTitle: BilingualText? { pause.map { _ in SchedulePauseCopy.title } }
    public var pauseCompactDetail: BilingualText? { pause.map(SchedulePauseCopy.compactDetail) }
    public var pauseDetail: BilingualText? { pause.map(SchedulePauseCopy.detail) }
}

/// Why Data Saver holds automatic sync back: one of the two causes 4.0.x tells apart (Core's
/// `DataSaverPause`, texts unchanged for the Mac app), or the Windows metered connection.
public enum SchedulePause: Sendable, Equatable {
    case dataSaver(DataSaverPause)
    case metered
}

/// The words of a pause, and when it shows. The metered texts are neutral.
public enum SchedulePauseCopy {
    public static let title = BilingualText("In pausa per Risparmio dati", "Paused by Data Saver")

    /// The pause only stands in for states that describe an earlier run and that the next automatic
    /// run would replace anyway. Anything that asks the user to act, an incomplete sync, other
    /// failures and a running sync stay in front: hiding them would hide the real problem.
    public static func stands(in phase: EngineSyncState, isActive: Bool) -> Bool {
        switch phase {
        case .readyUnchecked, .synced, .failed(.connectivity): !isActive
        default: false
        }
    }

    public static func compactDetail(_ pause: SchedulePause) -> BilingualText {
        switch pause {
        case .dataSaver(.hotspot): BilingualText("In attesa del Wi-Fi", "Waiting for Wi-Fi")
        // Not "waiting for Wi-Fi": Low Data Mode is often turned on for a Wi-Fi network.
        case .dataSaver(.lowDataMode): BilingualText("Modalità dati ridotti attiva", "Low Data Mode is on")
        case .metered: BilingualText("In attesa di una rete non a consumo", "Waiting for an unmetered network")
        }
    }

    public static func detail(_ pause: SchedulePause) -> BilingualText {
        switch pause {
        case .dataSaver(.hotspot):
            BilingualText(
                "Il Mac usa l'hotspot del telefono: BeepBar riprende da sola quando torni sul Wi-Fi, così non consuma i tuoi dati. «Sincronizza ora» scarica subito.",
                "Your Mac is using your phone's hotspot: BeepBar picks up again by itself once you're back on Wi-Fi, so it doesn't use up your data. “Sync now” downloads right away.")
        case .dataSaver(.lowDataMode):
            BilingualText(
                "Su questa rete è attiva la Modalità dati ridotti: BeepBar riprende da sola quando passi a un'altra rete o la disattivi. «Sincronizza ora» scarica subito.",
                "Low Data Mode is on for this network: BeepBar picks up again by itself when you switch to another network or turn Low Data Mode off. “Sync now” downloads right away.")
        case .metered:
            BilingualText(
                "La connessione è a consumo: la sincronizzazione automatica riprende su una rete non a consumo.",
                "The connection is metered: automatic sync resumes on an unmetered network.")
        }
    }
}

/// The inputs of `BackgroundSchedulePolicy` (4.0.x `BackgroundScheduleConfiguration`).
struct ScheduleConfiguration: Equatable {
    var enabled: Bool
    var interval: Int
    var connected: Bool
    var rootConfigured: Bool
    var hasEnabledCourses: Bool
    var recoveryBlocked: Bool
}

/// One failure episode's subscription to the network (`startNetworkWatch`, `startCourseWatch`).
struct NetworkWatch {
    var id: UInt64
    var task: Task<Void, Never>
    /// The folder at the start of the episode; only the schedule's watch ends with it.
    var rootID: UUID?
    /// A retry is queued and has not started: it will see whatever the network does until then.
    var retryQueued = false
    /// The last network reported while the retried request was in flight, judged when it ends.
    var missed: NetworkSnapshot?
}

/// What a watch retries.
enum NetworkRetry: Sendable { case schedule, courses }

/// Engine-private schedule bookkeeping; none of it is published.
struct ScheduleRuntime {
    var configuration: ScheduleConfiguration?
    /// Bumped whenever the schedule is rebuilt (4.0.x `schedulerGeneration`): a run that started under
    /// an older one does not touch the new schedule's dates when it ends.
    var generation: UInt64 = 0
    var watch: NetworkWatch?
    /// The pause `watch` waits to see change; nil while it waits after a connection failure.
    var watchPause: SchedulePause?
    var lastWatchID: UInt64 = 0
    /// A tick is waiting for `NetworkStatus.current()`.
    var isReadingNetwork = false
    /// The folder a pause was recorded for; a pause outlives neither a folder change nor Data Saver being turned off.
    var pauseRootID: UUID?
}

extension BeepbarEngine {
    // MARK: Configuration

    static func scheduleConfiguration(
        settings: EngineSettings, account: AccountState, recoveryBlocked: Bool, rootAllowed: Bool
    ) -> ScheduleConfiguration {
        ScheduleConfiguration(
            enabled: settings.autoSync, interval: settings.autoSyncInterval, connected: account == .connected,
            rootConfigured: rootAllowed && settings.rootPath != nil, hasEnabledCourses: !settings.enabledCourses.isEmpty, recoveryBlocked: recoveryBlocked)
    }

    static func apply(_ configuration: ScheduleConfiguration, to sync: inout SyncStatusSnapshot, now: Date) {
        let wanted = BackgroundSchedulePolicy.shouldSchedule(BackgroundScheduleInput(
            automaticSyncEnabled: configuration.enabled, hasCredential: configuration.connected, hasRoot: configuration.rootConfigured,
            enabledCourseCount: configuration.hasEnabledCourses ? 1 : 0, recoveryBlocked: configuration.recoveryBlocked))
        sync.schedule = ScheduleSnapshot(isWanted: wanted, intervalSeconds: configuration.interval, retryPending: false, pause: nil)
        // Estimate: a whole interval from now, the same as 4.0.x `panelNextAttempt`.
        sync.nextAutomaticRun = wanted ? now.addingTimeInterval(TimeInterval(configuration.interval)) : nil
    }

    /// Rebuilds the schedule when one of its inputs changed (4.0.x `configureBackgroundScheduler`, called
    /// from every didSet there, here from every publish). Returns whether anything published changed.
    func reconfigureSchedule() -> Bool {
        let scheduleBefore = state.sync.schedule
        let nextBefore = state.sync.nextAutomaticRun
        let settings = state.settings
        // 4.0.x clears the pause when Data Saver is turned off or the folder changes.
        if state.sync.schedule.pause != nil, !settings.dataSaver || scheduleRuntime.pauseRootID != settings.rootID {
            state.sync.schedule.pause = nil
        }
        // A pause's watch goes with it, also when a manual run already took the pause off the screen.
        if scheduleRuntime.watchPause != nil, !settings.dataSaver || scheduleRuntime.pauseRootID != settings.rootID {
            stopNetworkWatch()
        }
        let configuration = Self.scheduleConfiguration(
            settings: settings, account: state.account.state, recoveryBlocked: state.courses.recoveryBlocked,
            rootAllowed: rootAllowsSchedule)
        if configuration != scheduleRuntime.configuration {
            scheduleRuntime.configuration = configuration
            scheduleRuntime.generation += 1
            stopNetworkWatch()
            // The rebuilt schedule drops a running automatic run (#188); a manual run is never its business.
            if state.sync.activeOperationID != nil, runtime.trigger == .automatic { runtime.task?.cancel() }
            Self.apply(configuration, to: &state.sync, now: platform.clock.now())
        }
        return scheduleBefore != state.sync.schedule || nextBefore != state.sync.nextAutomaticRun
    }

    // MARK: The tick

    /// Why Data Saver would hold a run back on this network (4.0.x `dataSaverPause(for:)`: hotspot
    /// before Low Data Mode, an unusable network never pauses), or the Windows metered connection.
    static func pause(on network: NetworkSnapshot) -> SchedulePause? {
        let conditions = NetworkPathConditions(
            isSatisfied: network.isReachable, isExpensive: network.constraint == .hotspot, isConstrained: network.constraint == .lowDataMode)
        if let pause = AutomaticSyncPolicy.dataSaverPause(for: conditions) { return .dataSaver(pause) }
        return network.isReachable && network.constraint == .metered ? .metered : nil
    }

    /// `.hostTick`: 4.0.x `runAutomaticSync`. Only Data Saver looks at the network, and only when a run
    /// would start: that read suspends the actor, so the schedule, the account and the folder are
    /// checked again after it, and the decision is made from the state as it is then.
    func beginHostTick() async -> CourseOutcome {
        guard state.sync.schedule.isWanted, !state.isShutDown else { return .rejected(.state) }
        // A second tick (the host's timer and a network return can both fire) while an automatic run goes.
        if isAutomaticRunActive { return .rejected(.busy) }
        var network: NetworkSnapshot?
        if state.settings.dataSaver, automaticDecision() == .run {
            let generation = scheduleRuntime.generation
            let stamp = courseStamp
            let rootID = state.settings.rootID
            scheduleRuntime.isReadingNetwork = true
            network = await readNetwork()
            scheduleRuntime.isReadingNetwork = false
            guard !intake.isShuttingDown, !state.isShutDown else { return .rejected(.state) }
            // A rebuilt schedule has its own dates and, if it wants a run, its own tick to come.
            guard generation == scheduleRuntime.generation, state.sync.schedule.isWanted else { return .rejected(.state) }
            // No run can have started meanwhile: only a command starts one, and the queue is held.
            // Another account or folder, or its permission changed: decided again by the next tick. No
            // watch for it: `retryPending` and the host's timer are what bring that tick.
            guard stamp == courseStamp, rootID == state.settings.rootID else {
                finishSchedule(generation: generation, deferred: true, watchNetwork: false)
                return .rejected(.state)
            }
        }
        let generation = scheduleRuntime.generation
        // 4.0.x: the callback started, so the estimate is gone until it ends.
        state.sync.nextAutomaticRun = nil
        state.sync.schedule.retryPending = false
        switch automaticDecision(network: network) {
        case .deferForLowPowerMode:
            platform.log.log(.info, "automatic sync deferred reason=low-power")
            finishSchedule(generation: generation, deferred: true, watchNetwork: false)
        case .deferWhileBusy:
            platform.log.log(.info, "automatic sync deferred reason=operation-active")
            finishSchedule(generation: generation, deferred: true, watchNetwork: false)
        case .skipUnconfigured:
            platform.log.log(.info, "automatic sync skipped reason=configuration-unavailable")
            // Finishing leaves no retry behind, so a pause from an earlier attempt goes too.
            state.sync.schedule.pause = nil
            finishSchedule(generation: generation, deferred: false, watchNetwork: false)
        case .pause(let pause):
            deferForDataSaver(.dataSaver(pause), generation: generation)
        case .run where state.settings.dataSaver && network.flatMap(Self.pause(on:)) == .metered:
            deferForDataSaver(.metered, generation: generation)
        case .run:
            let outcome = beginRun(.all, trigger: .automatic)
            if outcome.rejection != nil { finishSchedule(generation: generation, deferred: true, watchNetwork: false) }
            return CourseOutcome(extra: outcome.extra)
        }
        return CourseOutcome()
    }

    private var isAutomaticRunActive: Bool { state.sync.activeOperationID != nil && runtime.trigger == .automatic }

    private func automaticDecision(network: NetworkSnapshot? = nil) -> AutomaticSyncDecision {
        let settings = state.settings
        let busy = state.sync.activeOperationID != nil || state.courses.isLoading || courseRuntime.adoptingRoot
            || state.courses.renamingCourseID != nil || choiceRuntime.task != nil || rootChange.isPending
        let configured = settings.rootID != nil && rootAllowsSchedule && platform.syncRunner != nil
            && state.account.state == .connected && !state.courses.recoveryBlocked
        let conditions = network.map {
            NetworkPathConditions(isSatisfied: $0.isReachable, isExpensive: $0.constraint == .hotspot, isConstrained: $0.constraint == .lowDataMode)
        }
        return AutomaticSyncPolicy.decision(
            lowPowerMode: platform.power.isLowPower, busy: busy, configured: configured, dataSaverEnabled: settings.dataSaver,
            network: conditions)
    }

    /// `current()` with the command queue held behind it; a shutdown cancels it.
    private func readNetwork() async -> NetworkSnapshot {
        let network = platform.network
        let read = Task { await network.current() }
        intake.track { read.cancel() }
        let snapshot = await read.value
        intake.track(nil)
        return snapshot
    }

    /// Nothing is started and the state on screen is left alone: the pause is shown on top of it.
    private func deferForDataSaver(_ pause: SchedulePause, generation: UInt64) {
        platform.log.log(.info, "automatic sync deferred reason=data-saver")
        state.sync.schedule.pause = pause
        scheduleRuntime.pauseRootID = state.settings.rootID
        finishSchedule(generation: generation, deferred: true, watchNetwork: true)
    }

    /// Sets the dates after a tick that did not start a run, or after an automatic run ended
    /// (4.0.x: a deferral has no estimate, anything else is a whole interval from now). A run of an
    /// older schedule leaves the new one alone.
    func finishSchedule(generation: UInt64, deferred: Bool, watchNetwork: Bool) {
        guard generation == scheduleRuntime.generation, state.sync.schedule.isWanted, !state.isShutDown else { return }
        if deferred {
            state.sync.nextAutomaticRun = nil
            state.sync.schedule.retryPending = true
            if watchNetwork { startNetworkWatch() }
            replayMissedChange(.schedule)
        } else {
            // Success, or a failure a network change cannot end.
            stopNetworkWatch()
            state.sync.schedule.retryPending = false
            state.sync.nextAutomaticRun = platform.clock.now().addingTimeInterval(TimeInterval(state.sync.schedule.intervalSeconds))
        }
    }

    /// How an automatic run's ending moves the schedule: deferred (`.deferred` in 4.0.x), and whether a
    /// network change is what would end the deferral.
    static func deferral(of outcome: RunOutcome) -> (deferred: Bool, network: Bool) {
        switch outcome {
        case .pausedMidRun, .serviceFailure(.connectivity): (deferred: true, network: true)
        case .deferredWhileBusy: (deferred: true, network: false)
        default: (deferred: false, network: false)
        }
    }

    // MARK: Network return

    /// While a run is deferred for a network reason the engine waits for the network to change, so the
    /// retry does not wait for the host's timer. An event stream, never a poll, and one subscription per
    /// failure episode: a retry that fails again keeps it, so there is at most one immediate retry (the
    /// network at subscription) and then one per change (#168). That first element retries even when it
    /// equals the network at the failure: 4.0.x does, and a down and up again looks the same. After a
    /// connection failure that is any element with the network reachable; during a Data Saver pause, one
    /// where the pause's cause changed or is gone (#464).
    func startNetworkWatch() {
        guard platform.watchesNetworkForSchedule, !state.isShutDown, !intake.isShuttingDown else { return }
        scheduleRuntime.watchPause = state.sync.schedule.pause
        guard scheduleRuntime.watch == nil else { return }
        let watch = makeWatch(.schedule)
        scheduleRuntime.watch = watch
        watchBox.set(watch.task)
    }

    func stopNetworkWatch() {
        scheduleRuntime.watch?.task.cancel()
        scheduleRuntime.watch = nil
        scheduleRuntime.watchPause = nil
        watchBox.set(nil)
    }

    /// 4.0.x `watchForNetworkReturn` (#168): a course list that failed for the connection is asked for
    /// again when the network comes back, only while the list is visible (`.setCourseListVisible`).
    func startCourseWatch() {
        guard listVisibility.visible, courseRuntime.watch == nil, !state.isShutDown, !intake.isShuttingDown, state.account.state == .connected else { return }
        let watch = makeWatch(.courses)
        courseRuntime.watch = watch
        courseWatchBox.set(watch.task)
    }

    func stopCourseWatch() {
        courseRuntime.watch?.task.cancel()
        courseRuntime.watch = nil
        courseWatchBox.set(nil)
    }

    /// Ends the watches that no longer apply; called by `publish`. The course list belongs to the account,
    /// not the folder: a new folder keeps its watch (4.0.x). Accounts need no comparison: both places that
    /// start a new one call `forgetCourses`, which ends the course watch, and leave the folder unchecked,
    /// so `reconfigureSchedule` ends the schedule's.
    func reconcileWatches() {
        if let watch = scheduleRuntime.watch, watch.rootID != state.settings.rootID { stopNetworkWatch() }
        if state.account.state != .connected { stopCourseWatch() }
    }

    /// Holds the engine weakly: an engine nobody references ends the watch.
    private func makeWatch(_ retry: NetworkRetry) -> NetworkWatch {
        scheduleRuntime.lastWatchID += 1
        let id = scheduleRuntime.lastWatchID
        let changes = platform.network.changes()
        let task = Task { [weak self] in
            for await network in changes {
                guard !Task.isCancelled else { return }
                await self?.networkChanged(network, watch: id, retry)
            }
            // A stream that ends by itself (no monitor here) does not end the episode: the watch stays,
            // with nothing to listen to, so a later failure does not subscribe and retry all over again.
        }
        return NetworkWatch(id: id, task: task, rootID: state.settings.rootID)
    }

    private func watch(_ retry: NetworkRetry) -> NetworkWatch? {
        retry == .schedule ? scheduleRuntime.watch : courseRuntime.watch
    }

    private func update(_ watch: NetworkWatch, _ retry: NetworkRetry) {
        if retry == .schedule { scheduleRuntime.watch = watch } else { courseRuntime.watch = watch }
    }

    /// One element of a watch. The retry goes through the command stream, so the decision is the
    /// engine's, serialised like any other. Internal for the tests of that window.
    func networkChanged(_ network: NetworkSnapshot, watch id: UInt64, _ retry: NetworkRetry) {
        guard var watch = watch(retry), watch.id == id, !watch.retryQueued, !state.isShutDown else { return }
        // 4.0.x loads no list while recovery is blocked.
        if retry == .courses, state.courses.recoveryBlocked { return }
        let inFlight = retry == .schedule ? scheduleRuntime.isReadingNetwork || isAutomaticRunActive : state.courses.isLoading
        watch.missed = inFlight ? network : nil
        if !inFlight {
            guard network.isReachable else { return }
            // Also covers the network a monitor reports on subscription: an unchanged cause is not a change.
            if retry == .schedule, let pause = scheduleRuntime.watchPause, Self.pause(on: network) == pause { return }
            watch.retryQueued = intake.enqueue(retry == .schedule ? .hostTick : .refreshCourses, retryOf: id) == .ok
        }
        update(watch, retry)
    }

    /// Judges the change that arrived while a retried request was in flight, now that it failed again.
    func replayMissedChange(_ retry: NetworkRetry) {
        guard var watch = watch(retry), let network = watch.missed else { return }
        watch.missed = nil
        update(watch, retry)
        networkChanged(network, watch: watch.id, retry)
    }

    /// Whether a queued retry still belongs to its watch; it is then no longer queued.
    func startQueuedRetry(of id: UInt64, _ command: EngineCommand) -> Bool {
        let retry: NetworkRetry = command == .hostTick ? .schedule : .courses
        guard var watch = watch(retry), watch.id == id else { return false }
        watch.retryQueued = false
        watch.missed = nil
        update(watch, retry)
        return true
    }
}
