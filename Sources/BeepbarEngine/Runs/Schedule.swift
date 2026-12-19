import BeepbarCore
import Foundation

// The automatic schedule (#458), ported from `WeBeepAuthenticationController`
// (`configureBackgroundScheduler`, `runAutomaticSync`, `deferredAutomaticSync`, `pausedMidRun`,
// `dataSaverPause`). Split decided on #458: the engine owns the policy (is a schedule wanted, the
// interval, eligibility, deferral, Data Saver, low power and metered pauses, what to run); the HOST
// OWNS THE TIMER and sends `.hostTick` when it fires.
//
// B2 (#440): the engine never polls. There is no timer and no task waiting on a clock: `nextAutomaticRun`
// is a date computed from `EngineClock.now()`, and the only task this file ever starts is the
// network-return watch, which exists only while an automatic run is deferred for a network reason, waits
// on `NetworkStatus.changes()` (an event stream) and is gone when the retry starts, the schedule is
// rebuilt or the engine shuts down.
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
    public var pauseCompactDetail: BilingualText? { pause.map { _ in SchedulePauseCopy.compactDetail } }
    public var pauseDetail: BilingualText? { pause.map { _ in SchedulePauseCopy.detail } }
}

/// Why Data Saver holds automatic sync back. The `NetworkStatus` seam says only "metered", so the
/// engine has one cause; Core's `DataSaverPause` (hotspot, Low Data Mode) stays the macOS reader's
/// and is mapped here to `.metered`.
public enum SchedulePause: Sendable, Equatable {
    case metered
}

/// The words of a Data Saver pause. The title is the 4.0.x one; the two details are new, neutral text
/// for a metered connection (4.0.x names a hotspot and a Mac).
public enum SchedulePauseCopy {
    public static let title = BilingualText("In pausa per Risparmio dati", "Paused by Data Saver")

    // TODO(#458): owner approval pending on #441
    public static let compactDetail = BilingualText("In attesa di una rete non a consumo", "Waiting for an unmetered network")

    // TODO(#458): owner approval pending on #441
    public static let detail = BilingualText(
        "La connessione è a consumo: la sincronizzazione automatica riprende su una rete non a consumo.",
        "The connection is metered: automatic sync resumes on an unmetered network.")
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

/// Engine-private schedule bookkeeping; none of it is published.
struct ScheduleRuntime {
    var configuration: ScheduleConfiguration?
    /// Bumped whenever the schedule is rebuilt (4.0.x `schedulerGeneration`): a run that started under
    /// an older one does not touch the new schedule's dates when it ends.
    var generation: UInt64 = 0
    var watch: Task<Void, Never>?
    /// The folder a pause was recorded for; a pause outlives neither a folder change nor Data Saver being turned off.
    var pauseRootID: UUID?
}

extension BeepbarEngine {
    // MARK: Configuration

    static func scheduleConfiguration(settings: EngineSettings, account: AccountState, recoveryBlocked: Bool) -> ScheduleConfiguration {
        ScheduleConfiguration(
            enabled: settings.autoSync, interval: settings.autoSyncInterval, connected: account == .connected,
            rootConfigured: settings.rootPath != nil, hasEnabledCourses: !settings.enabledCourses.isEmpty, recoveryBlocked: recoveryBlocked)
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
        let configuration = Self.scheduleConfiguration(settings: settings, account: state.account.state, recoveryBlocked: state.courses.recoveryBlocked)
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

    var networkConditions: NetworkPathConditions {
        NetworkPathConditions(isSatisfied: platform.network.isReachable, isExpensive: platform.network.isMetered, isConstrained: false)
    }

    /// `.hostTick`: 4.0.x `runAutomaticSync`. The inputs are read synchronously on the actor (the seams
    /// are synchronous), so nothing can change between the decision and the start of the run.
    func beginHostTick() -> CourseOutcome {
        guard state.sync.schedule.isWanted, !state.isShutDown else { return .rejected(.state) }
        // A second tick (the host's timer and a network return can both fire) while an automatic run goes.
        if state.sync.activeOperationID != nil, runtime.trigger == .automatic { return .rejected(.busy) }
        stopNetworkWatch()
        let generation = scheduleRuntime.generation
        // 4.0.x: the callback started, so the estimate is gone until it ends.
        state.sync.nextAutomaticRun = nil
        state.sync.schedule.retryPending = false
        let settings = state.settings
        let busy = state.sync.activeOperationID != nil || state.courses.isLoading || courseRuntime.adoptingRoot || state.courses.renamingCourseID != nil
        let configured = settings.rootID != nil && settings.rootPath != nil && platform.syncRunner != nil
            && state.account.state == .connected && !state.courses.recoveryBlocked
        let decision = AutomaticSyncPolicy.decision(
            lowPowerMode: platform.power.isLowPower, busy: busy, configured: configured, dataSaverEnabled: settings.dataSaver,
            network: settings.dataSaver ? networkConditions : nil)
        switch decision {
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
        case .pause:
            // Nothing is started and the state on screen is left alone: the pause is shown on top of it.
            platform.log.log(.info, "automatic sync deferred reason=data-saver")
            state.sync.schedule.pause = .metered
            scheduleRuntime.pauseRootID = settings.rootID
            finishSchedule(generation: generation, deferred: true, watchNetwork: true)
        case .run:
            let outcome = beginRun(.all, trigger: .automatic)
            if outcome.rejection != nil { finishSchedule(generation: generation, deferred: true, watchNetwork: false) }
            return CourseOutcome(extra: outcome.extra)
        }
        return CourseOutcome()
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
        } else {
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
    /// retry does not wait for the host's timer. An event stream, never a poll; one watch per deferral.
    /// The watch ends itself at the first change that leaves the network reachable, after sending the
    /// tick, so two quick changes cannot send two ticks.
    func startNetworkWatch() {
        guard scheduleRuntime.watch == nil, !state.isShutDown else { return }
        let task = watchTask { $0.submit(.hostTick) }
        scheduleRuntime.watch = task
        watchBox.set(task)
    }

    func stopNetworkWatch() {
        scheduleRuntime.watch?.cancel()
        scheduleRuntime.watch = nil
        watchBox.set(nil)
    }

    /// 4.0.x `watchForNetworkReturn` (#168): a course list that failed for the connection is asked for
    /// again once when the network comes back. The 4.0.x "window is open" condition has no engine
    /// counterpart: the engine asks, the host decides whether to show it.
    func startCourseWatch() {
        guard courseRuntime.watch == nil, !state.isShutDown, state.account.state == .connected else { return }
        let task = watchTask { $0.submit(.refreshCourses) }
        courseRuntime.watch = task
        courseWatchBox.set(task)
    }

    func stopCourseWatch() {
        courseRuntime.watch?.cancel()
        courseRuntime.watch = nil
        courseWatchBox.set(nil)
    }

    /// Waits on `changes()`; at the first change that leaves the network reachable it sends `command`
    /// through the command stream (so the decision is the engine's, serialised like any other) and
    /// ends. Holds the engine weakly: an engine nobody references ends the watch.
    private func watchTask(_ command: @escaping @Sendable (BeepbarEngine) -> EngineStatus) -> Task<Void, Never> {
        let changes = platform.network.changes()
        return Task { [weak self] in
            for await _ in changes {
                guard let self, !Task.isCancelled else { return }
                guard self.platform.network.isReachable else { continue }
                _ = command(self)
                return
            }
        }
    }
}
