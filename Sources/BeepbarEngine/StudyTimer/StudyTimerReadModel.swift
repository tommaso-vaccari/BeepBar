import BeepbarCore
import Foundation

extension ReadModels {
    /// `STUDY_TIMER` (18). No remaining or elapsed time of a running phase: the host works it out from
    /// `endsAt` or `countsFrom`, so the document changes only on a transition.
    static func studyTimer(_ s: EngineSnapshot) -> ReadModelJSON {
        let timer = s.studyTimer
        let session = timer.session
        func int(_ value: Int?) -> ReadModelJSON { value.map { .int($0) } ?? .null }
        func range(_ value: ClosedRange<Int>) -> ReadModelJSON { .object([("min", .int(value.lowerBound)), ("max", .int(value.upperBound))]) }
        let alert: ReadModelJSON = timer.alert.map {
            .object([
                ("id", .int($0.id)), ("kind", .string($0.kind.rawValue)), ("nextPhase", .string($0.nextPhase?.rawValue)),
                ("title", .string($0.title.text(for: s.language))), ("body", .string($0.body.text(for: s.language))), ("at", .date($0.at)),
            ])
        } ?? .null
        return .document(generation: s.generation, [
            ("state", .string(timer.status.rawValue)),
            ("mode", .string(session?.mode.rawValue)),
            ("phase", .string(session?.phase?.rawValue)),
            ("durationSeconds", int(session?.duration)),
            ("endsAt", .date(session?.endsAt)),
            ("remainingSeconds", int(session?.remaining)),
            ("countsFrom", .date(session?.countsFrom)),
            ("elapsedSeconds", int(session?.elapsed)),
            ("completedStudies", .int(session?.completedStudies ?? 0)),
            ("alert", alert),
            ("countdownMinutes", .int(timer.countdownMinutes)),
            ("presetMinutes", .array(StudyTimerLimits.countdownPresets.map { .int($0) })),
            ("pomodoro", .object([
                ("studyMinutes", .int(timer.pomodoro.studyMinutes)), ("shortBreakMinutes", .int(timer.pomodoro.shortBreakMinutes)),
                ("longBreakMinutes", .int(timer.pomodoro.longBreakMinutes)), ("longBreakEvery", .int(timer.pomodoro.longBreakEvery)),
            ])),
            ("limits", .object([
                ("countdownMinutes", range(StudyTimerLimits.countdown)), ("studyMinutes", range(StudyTimerLimits.study)),
                ("shortBreakMinutes", range(StudyTimerLimits.shortBreak)), ("longBreakMinutes", range(StudyTimerLimits.longBreak)),
                ("longBreakEvery", range(StudyTimerLimits.longBreakEvery)),
            ])),
        ])
    }
}
