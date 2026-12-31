// The study timer (#951). The engine owns it; these only forward what the student did.

import BeepbarEngine
import Foundation

/// BEEPBAR_TIMER_*. Minutes are the countdown's length; the other modes take 0.
private func start(_ mode: Int32, _ minutes: Int32) -> StudyTimerStart? {
    switch (mode, minutes) {
    case (0, _): .countdown(minutes: Int(minutes))
    case (1, 0): .stopwatch
    case (2, 0): .pomodoro
    default: nil
    }
}

private func timer(_ command: StudyTimerCommand, to engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.studyTimer(command), to: engine)
}

@_cdecl("beepbar_timer_start")
public func beepbarTimerStart(_ engine: UnsafeMutableRawPointer?, _ mode: Int32, _ minutes: Int32) -> Int32 {
    submit(to: engine) { start(mode, minutes).map { .studyTimer(.start($0)) } }
}

@_cdecl("beepbar_timer_replace")
public func beepbarTimerReplace(_ engine: UnsafeMutableRawPointer?, _ mode: Int32, _ minutes: Int32) -> Int32 {
    submit(to: engine) { start(mode, minutes).map { .studyTimer(.replace($0)) } }
}

@_cdecl("beepbar_timer_pause")
public func beepbarTimerPause(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    timer(.pause, to: engine)
}

@_cdecl("beepbar_timer_resume")
public func beepbarTimerResume(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    timer(.resume, to: engine)
}

@_cdecl("beepbar_timer_skip")
public func beepbarTimerSkip(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    timer(.skip, to: engine)
}

@_cdecl("beepbar_timer_stop")
public func beepbarTimerStop(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    timer(.stop, to: engine)
}

@_cdecl("beepbar_timer_refresh")
public func beepbarTimerRefresh(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    timer(.refresh, to: engine)
}

@_cdecl("beepbar_timer_set_pomodoro")
public func beepbarTimerSetPomodoro(
    _ engine: UnsafeMutableRawPointer?, _ studyMinutes: Int32, _ shortBreakMinutes: Int32, _ longBreakMinutes: Int32, _ longBreakEvery: Int32
) -> Int32 {
    timer(.setPomodoro(PomodoroSettings(
        studyMinutes: Int(studyMinutes), shortBreakMinutes: Int(shortBreakMinutes), longBreakMinutes: Int(longBreakMinutes),
        longBreakEvery: Int(longBreakEvery))), to: engine)
}
