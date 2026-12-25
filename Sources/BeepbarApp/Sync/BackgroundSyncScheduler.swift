import BeepbarCore
import BeepbarEngine
import Foundation

struct BackgroundActivityRegistration {
    let invalidate: () -> Void
    /// The system's `NSBackgroundActivityScheduler.shouldDefer`: true when it wants background
    /// work to yield. Registrations that never defer (tests) keep the default.
    var shouldDefer: () -> Bool = { false }
}

typealias ScheduleBackgroundActivity = (TimeInterval, @escaping @Sendable (@escaping NSBackgroundActivityScheduler.CompletionHandler) -> Void) -> BackgroundActivityRegistration

/// The one system registration of automatic sync: registers, replaces and drops it, and runs each
/// callback in a task that dropping the schedule cancels. What a callback does is `run`.
@MainActor final class BackgroundSyncScheduler {
    private let run: @MainActor () async -> AutomaticSyncOutcome
    private var registration: BackgroundActivityRegistration?
    private var interval: Int?
    private var generation = 0
    /// The automatic run of the scheduler callback in progress (#188). Kept so that dropping the
    /// schedule it belongs to (automatic sync turned off, Frequenza changed, signed out…) cancels
    /// it: a follow-up still inside the activity then stops, and a materials run still going (the
    /// engine's, not cancelled) starts none. Without a handle nothing could ever cancel it, and the
    /// follow-up's cancellation path was dead code.
    private var callbackTask: Task<AutomaticSyncOutcome, Never>?
    /// Owns the real registration; tests replace it with a clock-backed registration, never macOS activity.
    private var schedule: ScheduleBackgroundActivity = { interval, callback in
        let scheduler = NSBackgroundActivityScheduler(identifier: "io.github.tvaccari.beepbar.auto-sync")
        scheduler.repeats = true
        scheduler.interval = interval
        scheduler.tolerance = interval * 0.5
        scheduler.qualityOfService = .utility
        scheduler.schedule(callback)
        return BackgroundActivityRegistration(invalidate: { scheduler.invalidate() }, shouldDefer: { scheduler.shouldDefer })
    }
    private var registers = true

    init(run: @escaping @MainActor () async -> AutomaticSyncOutcome) {
        self.run = run
    }

    var shouldDefer: Bool { registration?.shouldDefer() ?? false }

    /// `nil` drops the schedule. The same interval as the current one changes nothing.
    func configure(intervalSeconds newInterval: Int?) {
        guard newInterval != interval else { return }
        registration?.invalidate()
        registration = nil
        // Invalidating the scheduler does not stop a callback already running (#188). Its
        // follow-up stops too, unless "Sincronizza ora" relies on it (RB-001).
        callbackTask?.cancel()
        callbackTask = nil
        interval = newInterval
        generation += 1
        guard let newInterval else {
            BeepbarLog.scheduler.notice("Scheduler disabled")
            return
        }
        guard registers else { return }
        BeepbarLog.scheduler.notice("Scheduler configured intervalSeconds=\(newInterval, privacy: .public)")
        let registrationGeneration = generation
        registration = schedule(TimeInterval(newInterval)) { [weak self] completion in
            Task { @MainActor [weak self] in
                guard let self, self.generation == registrationGeneration, self.registration != nil else {
                    completion(.finished)
                    return
                }
                BeepbarLog.scheduler.notice("Scheduler callback started")
                let trace = PerformanceTrace.shared.begin("scheduler.callback", category: .scheduler)
                defer { PerformanceTrace.shared.end("scheduler.callback", category: .scheduler, state: trace) }
                // A task of its own, so `configure` can cancel it (#188).
                let run = Task { @MainActor [action = self.run] in await action() }
                self.callbackTask = run
                let outcome = await run.value
                if self.callbackTask == run { self.callbackTask = nil }
                BeepbarLog.scheduler.notice("Scheduler callback completed outcome=\(outcome.diagnosticName, privacy: .public)")
                completion(outcome.schedulerResult)
            }
        }
    }

    /// Quit: drops the registration and nothing else. Cheap and synchronous.
    func invalidate() {
        registration?.invalidate()
        registration = nil
        interval = nil
    }

#if DEBUG
    /// Tests only: no macOS activity is registered until a test gives its own registration.
    func disableForTesting() { registers = false }
    func setRegistrationForTesting(_ register: @escaping ScheduleBackgroundActivity) {
        schedule = register
        registers = true
    }
#endif
}

enum AutomaticSyncOutcome: Equatable {
    case finished, deferred, cancelled

    var diagnosticName: String {
        switch self {
        case .finished: "finished"
        case .deferred: "deferred"
        case .cancelled: "cancelled"
        }
    }

    var isDeferred: Bool {
        if case .deferred = self { true } else { false }
    }

    var schedulerResult: NSBackgroundActivityScheduler.Result {
        switch self {
        case .finished: .finished
        case .deferred: .deferred
        case .cancelled: .finished
        }
    }
}

/// What an automatic run reads about the Mac before it starts. Injected so tests can stand in for
/// Low Power Mode, a phone hotspot or a network change midway without depending on the Mac that
/// runs them; no test may reach the real `NWPathMonitor`.
struct AutomaticSyncEnvironment: Sendable {
    var isLowPowerModeEnabled: @Sendable () -> Bool
    /// Read only while "Risparmio dati" is on; `nil` when macOS gives no answer.
    var currentNetwork: @Sendable () async -> NetworkPathConditions?

    static let system = AutomaticSyncEnvironment(
        isLowPowerModeEnabled: { ProcessInfo.processInfo.isLowPowerModeEnabled },
        currentNetwork: { await NetworkPathReader.current() }
    )

    /// A Mac on mains power and an ordinary network, whatever the real one is doing.
    static func fixed(lowPowerMode: Bool = false, network: NetworkPathConditions? = .unrestricted) -> AutomaticSyncEnvironment {
        AutomaticSyncEnvironment(isLowPowerModeEnabled: { lowPowerMode }, currentNetwork: { network })
    }
}
