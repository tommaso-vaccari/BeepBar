import BeepbarCore
import BeepbarEngine
import Combine
import Foundation

// The Mac side of the study timer (#951, docs/study-timer.md). The session and every rule are the engine's:
// this only sends commands, shows `remaining(at:)` / `elapsed(at:)`, and announces an alert once.

/// What a click in the timer view asks for. A plain `Sendable` value, so the view's closure only hops
/// to the main actor (`StudyTimerModel.makeDispatcher`), like the menu panel's clicks (#30, #241).
enum StudyTimerAction: Sendable, Equatable {
    case start(StudyTimerStart)
    case confirmReplacement, cancelReplacement
    case pause, resume, skip, stop
    case setPomodoro(PomodoroSettings)
}

/// What the status item adds to its icon: the running time, and the sentence its tooltip and VoiceOver add.
struct StudyTimerStatusItem: Equatable, Sendable {
    var title: String
    var spoken: String
}

/// Pure texts of a session at an instant.
enum StudyTimerFormat {
    /// «09:59», «1:00:00». Padded, so that the width in the menu bar stays put while it counts.
    static func clock(_ seconds: Int) -> String {
        let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        let tail = String(format: "%02d:%02d", minutes, rest)
        return hours > 0 ? "\(hours):\(tail)" : tail
    }

    static func modeName(_ mode: StudyTimerMode) -> String {
        switch mode {
        case .countdown: StudyTimerText.countdownMode
        case .stopwatch: StudyTimerText.stopwatchMode
        case .pomodoro: StudyTimerText.pomodoroMode
        }
    }

    static func phaseName(_ phase: PomodoroPhase) -> String {
        switch phase {
        case .study: StudyTimerText.studyPhase
        case .shortBreak: StudyTimerText.shortBreakPhase
        case .longBreak: StudyTimerText.longBreakPhase
        }
    }

    /// The phase for a Pomodoro, the mode otherwise.
    static func sessionName(_ session: StudyTimerSession) -> String {
        session.phase.map(phaseName) ?? modeName(session.mode)
    }

    /// The seconds the session shows at `now`: left, or counted by the stopwatch.
    static func seconds(_ session: StudyTimerSession, at now: Date) -> Int {
        (session.mode == .stopwatch ? session.elapsed(at: now) : session.remaining(at: now)) ?? 0
    }

    /// What follows the phase under way; `nil` outside a running or paused Pomodoro. The break after the
    /// configured number of study phases is the long one, as in the engine.
    static func next(_ session: StudyTimerSession, settings: PomodoroSettings) -> String? {
        guard session.mode == .pomodoro, session.status != .awaitingStart else { return nil }
        guard session.phase == .study else { return StudyTimerText.thenStudy }
        return session.completedStudies + 1 >= settings.longBreakEvery
            ? StudyTimerText.thenLongBreak(minutes: settings.longBreakMinutes)
            : StudyTimerText.thenShortBreak(minutes: settings.shortBreakMinutes)
    }

    /// Study phases of the cycle: how many are done, and how long the cycle is.
    static func cycle(_ session: StudyTimerSession, settings: PomodoroSettings) -> (done: Int, total: Int) {
        (min(session.completedStudies, settings.longBreakEvery), settings.longBreakEvery)
    }

    /// `nil` when idle or finished: the status item is then exactly as without a timer.
    static func statusItem(_ timer: StudyTimerSnapshot, at now: Date) -> StudyTimerStatusItem? {
        guard let session = timer.session, timer.isActive else { return nil }
        if session.status == .awaitingStart {
            return StudyTimerStatusItem(title: "▶\u{FE0E}", spoken: StudyTimerText.spoken(what: StudyTimerText.breakIsOver, time: StudyTimerText.startStudying))
        }
        let seconds = seconds(session, at: now)
        // Whole minutes, so VoiceOver's label changes once a minute and not every second.
        let time = session.mode == .stopwatch
            ? StudyTimerText.timeElapsed(time: StudyTimerText.preset(minutes: seconds / 60))
            : StudyTimerText.timeLeft(time: StudyTimerText.preset(minutes: (seconds + 59) / 60))
        var what = sessionName(session)
        let paused = session.status == .paused
        if paused { what += " · " + StudyTimerText.paused }
        return StudyTimerStatusItem(title: (paused ? "⏸\u{FE0E} " : "") + clock(seconds), spoken: StudyTimerText.spoken(what: what, time: time))
    }
}

/// The one 1 Hz source of the app, on the second boundary (where a running session's value changes). It
/// exists only while a session counts and someone can see it: nothing ticks when idle, paused, waiting,
/// finished, with the display asleep or the user switched away. A tick publishes only here, so only the time
/// texts and the status item's title are drawn again.
@MainActor final class StudyTimerTicker: ObservableObject {
    typealias Sleep = @Sendable (Date) async throws -> Void

    @Published private var published: Date
    /// Reads of `now`, for the test that a closed panel draws no time (#951 review).
    private(set) var reads = 0
    var now: Date {
        reads += 1
        return published
    }
    var onTick: (@MainActor () -> Void)?
    private let clock: @Sendable () -> Date
    private let sleep: Sleep
    private(set) var task: Task<Void, Never>?

    init(clock: @escaping @Sendable () -> Date, sleep: @escaping Sleep) {
        self.clock = clock
        self.sleep = sleep
        published = clock()
    }

    func setRunning(_ running: Bool) {
        published = clock()
        guard running != (task != nil) else { return }
        task?.cancel()
        task = nil
        guard running else { return }
        let clock = clock, sleep = sleep
        task = Task { [weak self] in
            while !Task.isCancelled {
                let next = Date(timeIntervalSince1970: clock().timeIntervalSince1970.rounded(.down) + 1)
                do { try await sleep(next) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.published = clock()
                self.onTick?()
            }
        }
    }

    static let systemSleep: Sleep = { deadline in
        // A hair past the boundary, so the value read there is already the new one.
        try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow) + 0.01), tolerance: .milliseconds(100), clock: .continuous)
    }
}

/// What the system reports that the timer follows.
enum StudyTimerSystemEvent: Sendable {
    case woke, clockChanged
    case screensSlept, screensWoke, sessionResigned, sessionBecameActive
}

@MainActor final class StudyTimerModel: ObservableObject {
    /// Published on a transition only: a sync's progress and a tick do not touch it.
    @Published private(set) var timer = StudyTimerSnapshot()
    /// A start asked while a session is active: the view asks before it is replaced.
    @Published private(set) var pendingReplacement: StudyTimerStart?
    let ticker: StudyTimerTicker
    /// The status item's text; `nil` without a timer to show. Delivers the current one on assignment.
    var onStatusChange: (@MainActor (StudyTimerStatusItem?) -> Void)? {
        didSet { onStatusChange?(statusItem) }
    }
    private(set) var statusItem: StudyTimerStatusItem?

    private let send: @MainActor (StudyTimerCommand) -> EngineStatus
    private let requestPermission: @MainActor () async -> Void
    /// `false` when no notification was shown: then the system sound plays instead, never both.
    private let notify: @MainActor (StudyTimerAlert) async -> Bool
    private let beep: @MainActor () -> Void
    private var lastAlertID: Int64 = 0
    private var displayAsleep = false
    private var sessionAway = false
    /// The alert being announced, for tests.
    private(set) var announcement: Task<Void, Never>?

    init(send: @escaping @MainActor (StudyTimerCommand) -> EngineStatus,
         requestPermission: @escaping @MainActor () async -> Void,
         notify: @escaping @MainActor (StudyTimerAlert) async -> Bool,
         beep: @escaping @MainActor () -> Void,
         clock: @escaping @Sendable () -> Date = { Date() },
         sleep: @escaping StudyTimerTicker.Sleep = StudyTimerTicker.systemSleep) {
        self.send = send
        self.requestPermission = requestPermission
        self.notify = notify
        self.beep = beep
        ticker = StudyTimerTicker(clock: clock, sleep: sleep)
        ticker.onTick = { [weak self] in self?.updateStatusItem() }
    }

    nonisolated static func makeDispatcher(_ model: StudyTimerModel) -> @Sendable (StudyTimerAction) -> Void {
        { [weak model] action in Task { @MainActor in model?.perform(action) } }
    }

    func perform(_ action: StudyTimerAction) {
        switch action {
        case .start(let start):
            if timer.isActive { pendingReplacement = start; return }
            begin(.start(start), start)
        case .confirmReplacement:
            guard let start = pendingReplacement else { return }
            pendingReplacement = nil
            begin(.replace(start), start)
        case .cancelReplacement: pendingReplacement = nil
        case .pause: _ = send(.pause)
        case .resume: _ = send(.resume)
        case .skip: _ = send(.skip)
        case .stop:
            pendingReplacement = nil
            _ = send(.stop)
        case .setPomodoro(let settings): _ = send(.setPomodoro(settings))
        }
    }

    private func begin(_ command: StudyTimerCommand, _ start: StudyTimerStart) {
        // The engine can hold a session this model has not been told of yet.
        if send(command) == .busy { pendingReplacement = start; return }
        Task { [requestPermission] in await requestPermission() }
    }

    func receive(_ snapshot: StudyTimerSnapshot) {
        if snapshot != timer { timer = snapshot }
        if !timer.isActive { pendingReplacement = nil }
        updateTicker()
        // Ids grow and are saved with the session, so each is announced once; the engine raises none for
        // an end found late.
        if let alert = snapshot.alert, alert.id > lastAlertID {
            lastAlertID = alert.id
            announcement = Task { [notify, beep] in
                if await !notify(alert) { beep() }
            }
        }
    }

    func handle(_ event: StudyTimerSystemEvent) {
        switch event {
        // The engine's sleeping timer may not count the time asleep, and a clock change moves the end.
        case .woke, .clockChanged: _ = send(.refresh)
        case .screensSlept: displayAsleep = true
        case .screensWoke: displayAsleep = false
        case .sessionResigned: sessionAway = true
        case .sessionBecameActive: sessionAway = false
        }
        updateTicker()
    }

    private func updateTicker() {
        ticker.setRunning(timer.status == .running && !displayAsleep && !sessionAway)
        updateStatusItem()
    }

    private func updateStatusItem() {
        let next = StudyTimerFormat.statusItem(timer, at: ticker.now)
        guard next != statusItem else { return }
        statusItem = next
        onStatusChange?(next)
    }
}
