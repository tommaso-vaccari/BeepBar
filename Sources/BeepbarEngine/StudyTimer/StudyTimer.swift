import BeepbarCore
import Foundation

// The study timer (#951): a countdown, a stopwatch or a Pomodoro, one session at most. This file holds the
// types and the state machine, pure values with no clock of their own: `now` is always passed in.
//
// A running phase keeps its absolute end (the stopwatch, the instant its count started from), so sleep,
// a restart and a clock change need no bookkeeping and nothing ticks: a host computes what it shows with
// `remaining(at:)` and `elapsed(at:)`, only while it shows it. All instants are whole seconds, so that the
// dates in the read model are exactly the ones the engine compares.

public enum StudyTimerMode: String, Sendable, Codable, CaseIterable {
    case countdown, stopwatch, pomodoro
}

public enum StudyTimerStatus: String, Sendable, Codable {
    case idle, running, paused
    /// A countdown that reached its end. Not an active session: a new start replaces it without asking.
    case finished
    /// A Pomodoro whose break is over: the next study phase waits for the student.
    case awaitingStart
}

public enum PomodoroPhase: String, Sendable, Codable {
    case study, shortBreak, longBreak
}

/// What a start asks for. The Pomodoro takes its lengths from `PomodoroSettings`.
public enum StudyTimerStart: Sendable, Equatable {
    case countdown(minutes: Int)
    case stopwatch
    case pomodoro
}

public struct PomodoroSettings: Sendable, Equatable, Codable {
    public var studyMinutes: Int
    public var shortBreakMinutes: Int
    public var longBreakMinutes: Int
    /// The break after this many study phases is the long one.
    public var longBreakEvery: Int

    public init(studyMinutes: Int = 25, shortBreakMinutes: Int = 5, longBreakMinutes: Int = 15, longBreakEvery: Int = 4) {
        self.studyMinutes = studyMinutes
        self.shortBreakMinutes = shortBreakMinutes
        self.longBreakMinutes = longBreakMinutes
        self.longBreakEvery = longBreakEvery
    }

    public var isValid: Bool {
        StudyTimerLimits.study.contains(studyMinutes) && StudyTimerLimits.shortBreak.contains(shortBreakMinutes)
            && StudyTimerLimits.longBreak.contains(longBreakMinutes) && StudyTimerLimits.longBreakEvery.contains(longBreakEvery)
    }

    func seconds(_ phase: PomodoroPhase) -> Int {
        60 * (phase == .study ? studyMinutes : phase == .shortBreak ? shortBreakMinutes : longBreakMinutes)
    }
}

public enum StudyTimerLimits {
    public static let countdown = 1...600
    public static let study = 1...180
    public static let shortBreak = 1...60
    public static let longBreak = 1...90
    public static let longBreakEvery = 2...12
    public static let countdownPresets = [25, 50, 90]
    public static let defaultCountdownMinutes = 25
    /// A deadline found later than this (the app was closed, the computer asleep) is settled without an alert:
    /// a sound long after the fact interrupts and no longer tells the student anything new.
    public static let alertGrace: TimeInterval = 600
}

public struct StudyTimerSession: Sendable, Equatable, Codable {
    public internal(set) var mode: StudyTimerMode
    public internal(set) var status: StudyTimerStatus
    /// Pomodoro only. When `awaitingStart`, the phase that waits.
    public internal(set) var phase: PomodoroPhase?
    /// The length of the phase, seconds; `nil` for the stopwatch.
    public internal(set) var duration: Int?
    /// Running countdown or Pomodoro phase: its end.
    public internal(set) var endsAt: Date?
    /// Running stopwatch: elapsed = now - countsFrom (the start, moved forward by the time spent paused).
    public internal(set) var countsFrom: Date?
    /// Paused, finished or waiting countdown or Pomodoro: seconds left.
    public internal(set) var remaining: Int?
    /// Paused stopwatch: seconds counted.
    public internal(set) var elapsed: Int?
    /// Study phases ended (or skipped) since the last long break.
    public internal(set) var completedStudies: Int = 0

    /// Seconds left at `now`, between 0 and the phase length whatever the system clock did.
    public func remaining(at now: Date) -> Int? {
        guard let duration else { return nil }
        guard let endsAt else { return remaining }
        return min(duration, max(0, Int(endsAt.timeIntervalSince(now).rounded(.up))))
    }

    /// Seconds counted by the stopwatch at `now`, never negative.
    public func elapsed(at now: Date) -> Int? {
        guard mode == .stopwatch else { return nil }
        guard let countsFrom else { return elapsed }
        return max(0, Int(now.timeIntervalSince(countsFrom).rounded(.down)))
    }
}

public enum StudyTimerAlertKind: String, Sendable, Equatable {
    case countdownFinished, studyFinished, breakFinished
}

/// One expired deadline that the host announces with a sound and a notification. Held in memory only: the
/// state it left behind is saved before it is published, so no relaunch, wake or late timer can raise it again.
public struct StudyTimerAlert: Sendable, Equatable {
    /// Strictly increasing, saved with the session: a host plays each id once.
    public let id: Int64
    public let kind: StudyTimerAlertKind
    /// What comes next: the break that started, or `study` waiting for the student; `nil` for a countdown.
    public let nextPhase: PomodoroPhase?
    public let at: Date

    public var title: BilingualText {
        switch kind {
        case .countdownFinished: BilingualText("Tempo scaduto", "Time is up")
        case .studyFinished: BilingualText("Studio terminato", "Study time is over")
        case .breakFinished: BilingualText("Pausa terminata", "Break is over")
        }
    }

    public var body: BilingualText {
        switch (kind, nextPhase) {
        case (.countdownFinished, _): BilingualText("Il timer è terminato.", "Your timer has ended.")
        case (.studyFinished, .longBreak?): BilingualText("Inizia la pausa lunga.", "The long break starts now.")
        case (.studyFinished, _): BilingualText("Inizia la pausa breve.", "The short break starts now.")
        case (.breakFinished, _): BilingualText("Avvia lo studio quando vuoi.", "Start studying when you are ready.")
        }
    }
}

/// The timer as the engine publishes it (`EngineSnapshot.studyTimer`).
public struct StudyTimerSnapshot: Sendable, Equatable {
    /// `nil` when idle.
    public internal(set) var session: StudyTimerSession?
    /// The last countdown started.
    public internal(set) var countdownMinutes = StudyTimerLimits.defaultCountdownMinutes
    public internal(set) var pomodoro = PomodoroSettings()
    /// The latest alert of this launch.
    public internal(set) var alert: StudyTimerAlert?

    public init() {}

    public var status: StudyTimerStatus { session?.status ?? .idle }
    /// A start would be refused: only `replace` begins another session.
    public var isActive: Bool { status == .running || status == .paused || status == .awaitingStart }
}
