import BeepbarCore
import Foundation

// Every user-facing string of the study timer (#951), in one file: the Windows strings are generated from the
// Mac `tr` pairs (`scripts/windows/string-parity.py`), which only reads literals with simple interpolations.
// Hence the parameters are plain identifiers and no text is built with calls inside a literal.
// An alert's title and body are the engine's (`StudyTimerAlert`), the same on both apps.

enum StudyTimerText {
    static var title: String { tr("Timer di studio", "Study timer") }
    static var modePicker: String { tr("Modalità", "Mode") }
    static var countdownMode: String { tr("Timer", "Timer") }
    static var stopwatchMode: String { tr("Cronometro", "Stopwatch") }
    static var pomodoroMode: String { tr("Pomodoro", "Pomodoro") }

    static var studyPhase: String { tr("Studio", "Study") }
    static var shortBreakPhase: String { tr("Pausa breve", "Short break") }
    static var longBreakPhase: String { tr("Pausa lunga", "Long break") }

    static var start: String { tr("Avvia", "Start") }
    static var startStudying: String { tr("Avvia lo studio", "Start studying") }
    static var pause: String { tr("Metti in pausa", "Pause") }
    static var resume: String { tr("Riprendi", "Resume") }
    static var skip: String { tr("Salta fase", "Skip phase") }
    static var stop: String { tr("Termina", "Stop") }
    static var reset: String { tr("Azzera", "Reset") }
    static var close: String { tr("Chiudi", "Close") }
    static var cancel: String { tr("Annulla", "Cancel") }

    static var paused: String { tr("In pausa", "Paused") }
    static var timeIsUp: String { tr("Tempo scaduto", "Time is up") }
    static var breakIsOver: String { tr("Pausa terminata", "Break is over") }
    static var progress: String { tr("Avanzamento", "Progress") }

    static var customMinutes: String { tr("Personalizzato", "Custom") }
    static var minutes: String { tr("Minuti", "Minutes") }
    static func preset(minutes: Int) -> String { tr("\(minutes) min", "\(minutes) min") }

    static var editLengths: String { tr("Modifica durate", "Edit lengths") }
    static var longBreakEvery: String { tr("Pausa lunga ogni", "Long break every") }
    static func studyPhases(count: Int) -> String { tr("\(count) studi", "\(count) study phases") }
    static func rhythm(study: Int, short: Int, long: Int, every: Int) -> String {
        tr("Studio \(study) min · pausa \(short) min · pausa lunga di \(long) min ogni \(every)",
           "Study \(study) min · break \(short) min · \(long) min long break every \(every)")
    }

    static func thenShortBreak(minutes: Int) -> String {
        tr("Poi: pausa breve di \(minutes) min, parte da sola", "Then: \(minutes) min short break, starts by itself")
    }
    static func thenLongBreak(minutes: Int) -> String {
        tr("Poi: pausa lunga di \(minutes) min, parte da sola", "Then: \(minutes) min long break, starts by itself")
    }
    static var thenStudy: String { tr("Poi: studio, lo avvii tu", "Then: study, when you start it") }
    static func cycle(current: Int, total: Int) -> String { tr("Studio \(current) di \(total)", "Study \(current) of \(total)") }

    static var replaceTitle: String { tr("Sostituire la sessione in corso?", "Replace the current session?") }
    static func replaceMessage(current: String) -> String {
        tr("Verrà terminata: \(current).", "This will stop: \(current).")
    }
    static var replace: String { tr("Sostituisci", "Replace") }
    static var newSession: String { tr("Nuova sessione", "New session") }
    static var startAgain: String { tr("Ricomincia", "Start again") }

    static func timeLeft(time: String) -> String { tr("\(time) rimanenti", "\(time) left") }
    static func timeElapsed(time: String) -> String { tr("\(time) trascorsi", "\(time) elapsed") }
    static func spoken(what: String, time: String) -> String { tr("Timer di studio: \(what), \(time)", "Study timer: \(what), \(time)") }
}
