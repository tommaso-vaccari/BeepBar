import BeepbarCore
import BeepbarEngine
import Foundation

struct BackgroundActivityRegistration {
    let invalidate: () -> Void
    /// The system's `NSBackgroundActivityScheduler.shouldDefer`: true when it wants background
    /// work to yield. Registrations that never defer (tests) keep the default.
    var shouldDefer: () -> Bool = { false }
}

/// What one registration asks of the system.
struct BackgroundActivityRequest: Equatable {
    var interval: TimeInterval
    var tolerance: TimeInterval
    var repeats: Bool
}

typealias ScheduleBackgroundActivity = (BackgroundActivityRequest, @escaping @Sendable (@escaping NSBackgroundActivityScheduler.CompletionHandler) -> Void) -> BackgroundActivityRegistration

/// The one system registration of automatic sync: registers, replaces and drops it, and runs each
/// callback in a task that dropping the schedule cancels. What a callback does is `run`.
///
/// The registration repeats every interval, except while the engine holds runs back for a server that
/// refused one (#866, `ScheduleSnapshot.heldUntil`): then it is a single wake-up at that date. A
/// repeating tick a little before it would start nothing and cost a whole interval.
@MainActor final class BackgroundSyncScheduler {
    private let run: @MainActor () async -> AutomaticSyncOutcome
    private var registration: BackgroundActivityRegistration?
    private var interval: Int?
    private var generation = 0
    /// The date the engine holds runs until, as last told.
    private var notBefore: Date?
    /// The date the current registration is a single wake-up for; nil while it repeats.
    private var armed: Date?
    private let now: () -> Date
    /// How far from `notBefore` the system may move the single wake-up, on either side of its centre,
    /// which is this much after the date: so never before it.
    private static let holdTolerance: TimeInterval = 60
    /// The automatic run of the scheduler callback in progress (#188). Kept so that dropping the
    /// schedule it belongs to (automatic sync turned off, Frequenza changed, signed out…) cancels
    /// it: a follow-up still inside the activity then stops, and a materials run still going (the
    /// engine's, not cancelled) starts none. Without a handle nothing could ever cancel it, and the
    /// follow-up's cancellation path was dead code.
    private var callbackTask: Task<AutomaticSyncOutcome, Never>?
    /// Owns the real registration; tests replace it with a clock-backed registration, never macOS activity.
    private var schedule: ScheduleBackgroundActivity = { request, callback in
        let scheduler = NSBackgroundActivityScheduler(identifier: "io.github.tvaccari.beepbar.auto-sync")
        scheduler.repeats = request.repeats
        scheduler.interval = request.interval
        scheduler.tolerance = request.tolerance
        scheduler.qualityOfService = .utility
        scheduler.schedule(callback)
        return BackgroundActivityRegistration(invalidate: { scheduler.invalidate() }, shouldDefer: { scheduler.shouldDefer })
    }
    private var registers = true

    init(now: @escaping () -> Date = Date.init, run: @escaping @MainActor () async -> AutomaticSyncOutcome) {
        self.now = now
        self.run = run
    }

    var shouldDefer: Bool { registration?.shouldDefer() ?? false }

    /// `nil` drops the schedule. The same interval and date as the current ones change nothing.
    func configure(intervalSeconds newInterval: Int?, notBefore newNotBefore: Date? = nil) {
        let dateChanged = newNotBefore != notBefore
        notBefore = newNotBefore
        guard newInterval != interval else {
            // Only the date moved. A callback in progress keeps its registration until it ends.
            if dateChanged, interval != nil, callbackTask == nil { replaceRegistration() }
            return
        }
        // Invalidating the scheduler does not stop a callback already running (#188). Its
        // follow-up stops too, unless "Sincronizza ora" relies on it (RB-001).
        callbackTask?.cancel()
        callbackTask = nil
        interval = newInterval
        replaceRegistration()
        if newInterval == nil { BeepbarLog.scheduler.notice("Scheduler disabled") }
    }

    private func replaceRegistration() {
        registration?.invalidate()
        registration = nil
        armed = nil
        generation += 1
        guard let interval, registers else { return }
        let wait = notBefore.map { $0.timeIntervalSince(now()) } ?? 0
        let request: BackgroundActivityRequest
        if wait > 0 {
            armed = notBefore
            request = BackgroundActivityRequest(interval: wait + Self.holdTolerance, tolerance: Self.holdTolerance, repeats: false)
        } else {
            request = BackgroundActivityRequest(interval: TimeInterval(interval), tolerance: TimeInterval(interval) * 0.5, repeats: true)
        }
        BeepbarLog.scheduler.notice("Scheduler configured intervalSeconds=\(Int(request.interval), privacy: .public) repeats=\(request.repeats, privacy: .public)")
        let registrationGeneration = generation
        registration = schedule(request) { [weak self] completion in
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
                self.callbackEnded(registrationGeneration, outcome: outcome)
            }
        }
    }

    /// A repeating registration is replaced only if the date moved meanwhile. A single wake-up is spent
    /// (the system reschedules only a deferred one): armed again if it came early and the engine still
    /// holds, back to repeating otherwise.
    private func callbackEnded(_ registrationGeneration: Int, outcome: AutomaticSyncOutcome) {
        guard generation == registrationGeneration, registration != nil else { return }
        if armed == nil {
            if let notBefore, notBefore > now() { replaceRegistration() }
        } else if !outcome.isDeferred || (notBefore.map { $0 > now() } ?? false) {
            replaceRegistration()
        }
    }

    /// Quit: drops the registration and nothing else. Cheap and synchronous.
    func invalidate() {
        registration?.invalidate()
        registration = nil
        interval = nil
        notBefore = nil
        armed = nil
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
