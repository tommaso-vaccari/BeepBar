import Foundation

/// What a host asks of the timer (`EngineCommand.studyTimer`).
public enum StudyTimerCommand: Sendable, Equatable {
    /// Refused (`.busy`) while a session is active.
    case start(StudyTimerStart)
    /// Ends whatever there is and starts: only after the student confirmed it.
    case replace(StudyTimerStart)
    case pause
    /// Goes on with a paused session, or starts the study phase that waits (`awaitingStart`).
    case resume
    /// Pomodoro: ends the current phase now, with no alert, by the same rules as its end.
    case skip
    /// Cancel or reset: back to idle. A no-op when idle.
    case stop
    /// Applies from the next phase.
    case setPomodoro(PomodoroSettings)
    /// The system woke, or its clock changed: settle what is due and set the deadline again. The engine's own
    /// sleeping timer may not count the time a computer slept.
    case refresh
}

/// The state machine, pure. Every transition is a function of the stored values and `now`.
struct StudyTimerMachine: Sendable, Equatable {
    var timer = StudyTimerSnapshot()
    /// The id of the last alert raised, saved with the session.
    var lastAlertID: Int64 = 0

    /// Why the command cannot run now; `nil` when it can.
    static func refusal(of command: StudyTimerCommand, in timer: StudyTimerSnapshot) -> EngineStatus? {
        switch command {
        case .start(let start), .replace(let start):
            if case .countdown(let minutes) = start, !StudyTimerLimits.countdown.contains(minutes) { return .invalidArgument }
            if case .start = command, timer.isActive { return .busy }
        case .pause:
            if timer.status != .running { return .state }
        case .resume:
            if timer.status != .paused, timer.status != .awaitingStart { return .state }
        case .skip:
            if timer.session?.mode != .pomodoro || timer.status == .awaitingStart { return .state }
        case .setPomodoro(let settings):
            if !settings.isValid { return .invalidArgument }
        case .stop, .refresh:
            break
        }
        return nil
    }

    /// Settles a passed deadline, then carries out `command`. Raises `timer.alert` only for a deadline.
    mutating func apply(_ command: StudyTimerCommand, at date: Date) -> EngineStatus? {
        let now = Self.wholeSecond(date)
        let shown = timer.session
        settle(at: now)
        // A skip is meant for the phase on screen: if that has just ended by itself, there is nothing left to
        // skip, and skipping the one that followed would cost the student a break (#951 review).
        if command == .skip, timer.session?.phase != shown?.phase || timer.session?.status != shown?.status { return nil }
        if let refusal = Self.refusal(of: command, in: timer) { return refusal }
        switch command {
        case .start(let start), .replace(let start):
            begin(start, at: now)
        case .pause:
            guard var session = timer.session else { return nil }
            if session.mode == .stopwatch {
                session.elapsed = session.elapsed(at: now)
                session.countsFrom = nil
            } else {
                session.remaining = session.remaining(at: now)
                session.endsAt = nil
            }
            session.status = .paused
            timer.session = session
        case .resume:
            guard var session = timer.session else { return nil }
            if session.mode == .stopwatch {
                session.countsFrom = now.addingTimeInterval(-Double(session.elapsed ?? 0))
                session.elapsed = nil
            } else if session.status == .awaitingStart {
                // The study length as it is set now, not as it was when the break ended.
                session.duration = timer.pomodoro.seconds(.study)
                session.endsAt = now.addingTimeInterval(Double(session.duration ?? 0))
                session.remaining = nil
            } else {
                session.endsAt = now.addingTimeInterval(Double(session.remaining ?? 0))
                session.remaining = nil
            }
            session.status = .running
            timer.session = session
        case .skip:
            guard let session = timer.session else { return nil }
            endPhase(session, at: now)
        case .stop:
            timer.session = nil
        case .setPomodoro(let settings):
            timer.pomodoro = settings
            // A phase that only waits has not begun: it shows the new length.
            if timer.status == .awaitingStart {
                timer.session?.duration = settings.seconds(.study)
                timer.session?.remaining = settings.seconds(.study)
            }
        case .refresh:
            break
        }
        return nil
    }

    private mutating func begin(_ start: StudyTimerStart, at now: Date) {
        var session: StudyTimerSession
        switch start {
        case .countdown(let minutes):
            timer.countdownMinutes = minutes
            session = StudyTimerSession(mode: .countdown, status: .running, duration: minutes * 60)
        case .stopwatch:
            session = StudyTimerSession(mode: .stopwatch, status: .running, countsFrom: now)
        case .pomodoro:
            session = StudyTimerSession(mode: .pomodoro, status: .running, phase: .study, duration: timer.pomodoro.seconds(.study))
        }
        session.endsAt = session.duration.map { now.addingTimeInterval(Double($0)) }
        timer.session = session
    }

    /// The end of a Pomodoro phase that began at `end`: a break starts by itself, a study phase waits.
    private mutating func endPhase(_ old: StudyTimerSession, at end: Date) {
        var session = old
        if old.phase == .study {
            session.completedStudies += 1
            let phase: PomodoroPhase = session.completedStudies >= timer.pomodoro.longBreakEvery ? .longBreak : .shortBreak
            session.phase = phase
            session.status = .running
            session.duration = timer.pomodoro.seconds(phase)
            session.endsAt = end.addingTimeInterval(Double(session.duration ?? 0))
            session.remaining = nil
        } else {
            if old.phase == .longBreak { session.completedStudies = 0 }
            session.phase = .study
            session.status = .awaitingStart
            session.duration = timer.pomodoro.seconds(.study)
            session.remaining = session.duration
            session.endsAt = nil
        }
        timer.session = session
    }

    /// Brings the state up to `now`: at most one alert, for the latest deadline passed, and none when that one
    /// is older than the grace. Also keeps a clock that moved backwards from lengthening the phase.
    mutating func settle(at now: Date) {
        guard var session = timer.session, session.status == .running else { return }
        if session.mode == .stopwatch {
            if let from = session.countsFrom, from > now { timer.session?.countsFrom = now }
            return
        }
        guard let end = session.endsAt, let duration = session.duration else { return }
        guard end <= now else {
            if end.timeIntervalSince(now) > Double(duration) { timer.session?.endsAt = now.addingTimeInterval(Double(duration)) }
            return
        }
        if session.mode == .countdown {
            session.status = .finished
            session.remaining = 0
            session.endsAt = nil
            timer.session = session
            raise(.countdownFinished, next: nil, at: end, now: now)
            return
        }
        var deadline = end
        var kind: StudyTimerAlertKind = session.phase == .study ? .studyFinished : .breakFinished
        // Wall time counts: the break that follows began when the study phase ended, seen or not.
        endPhase(session, at: deadline)
        if let next = timer.session, next.status == .running, let nextEnd = next.endsAt, nextEnd <= now {
            deadline = nextEnd
            kind = .breakFinished
            endPhase(next, at: deadline)
        }
        raise(kind, next: timer.session?.phase, at: deadline, now: now)
    }

    private mutating func raise(_ kind: StudyTimerAlertKind, next: PomodoroPhase?, at deadline: Date, now: Date) {
        guard now.timeIntervalSince(deadline) <= StudyTimerLimits.alertGrace else { return }
        lastAlertID += 1
        timer.alert = StudyTimerAlert(id: lastAlertID, kind: kind, nextPhase: next, at: deadline)
    }

    static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}

extension StudyTimerSession {
    init(
        mode: StudyTimerMode, status: StudyTimerStatus, phase: PomodoroPhase? = nil, duration: Int? = nil, countsFrom: Date? = nil
    ) {
        self.mode = mode
        self.status = status
        self.phase = phase
        self.duration = duration
        self.countsFrom = countsFrom
    }
}
