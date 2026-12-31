import Foundation

// The engine's side of the study timer (#951): commands, the one deadline, saving. It needs no account.
//
// At rest it costs nothing: one `clock.sleep(until:)` while a countdown or a Pomodoro phase runs, none when
// idle, paused, finished, waiting or counting up, and no periodic event.

extension BeepbarEngine {
    /// Checked against the published session as it stands now: a countdown that has ended, or a break over,
    /// is not refused as running only because the sleeping task has not fired yet. When an end is found here,
    /// it is settled at once, also if the command is then refused.
    nonisolated func studyTimerRefusal(of command: StudyTimerCommand, in published: StudyTimerSnapshot) -> EngineStatus? {
        var machine = StudyTimerMachine(timer: published)
        machine.settle(at: StudyTimerMachine.wholeSecond(platform.clock.now()))
        let refusal = StudyTimerMachine.refusal(of: command, in: machine.timer)
        // Only a refused command needs it: an accepted one settles by itself, and a refresh ahead of a skip would
        // hide from it that its phase has just ended.
        if refusal != nil, machine.timer.session != published.session { _ = intake.enqueue(.studyTimer(.refresh)) }
        return refusal
    }

    /// The actor's side of a command and of the launch. The state is saved, and flushed when it raises an
    /// alert, before the publish that announces it.
    func studyTimer(_ command: StudyTimerCommand) -> (rejection: EngineStatus?, events: [EngineEvent]) {
        let old = studyTimerRuntime.machine
        let rejection = studyTimerRuntime.machine.apply(command, at: platform.clock.now())
        let machine = studyTimerRuntime.machine
        let alerted = machine.lastAlertID != old.lastAlertID
        if machine.save(to: platform.settings, since: old), alerted { platform.settings.flush() }
        state.studyTimer = machine.timer
        // The sleep of a woken computer may be short of the time it slept: set again from the date.
        if command == .refresh { disarmStudyTimer() }
        return (rejection, alerted ? [.studyTimerAlert] : [])
    }

    /// A session saved by an earlier run goes on by its dates, and what passed meanwhile is settled.
    func launchStudyTimer() {
        guard state.studyTimer.session != nil, !intake.isClosing else { return }
        let outcome = studyTimer(.refresh)
        publish(outcome.events, rejection: nil)
    }

    private func disarmStudyTimer() {
        studyTimerRuntime.armed = nil
        studyTimerBox.cancel()
    }

    /// Called by every publish: the one sleeping task follows the deadline of the session.
    func armStudyTimer() {
        let session = state.studyTimer.session
        let deadline = state.isShutDown || intake.isClosing || session?.status != .running ? nil : session?.endsAt
        guard deadline != studyTimerRuntime.armed else { return }
        disarmStudyTimer()
        guard let deadline else { return }
        studyTimerRuntime.armed = deadline
        let clock = platform.clock, intake = intake
        studyTimerBox.set(Task {
            do { try await clock.sleep(until: deadline) } catch { return }
            // Settling an early wake changes nothing, and the refresh sets the deadline again.
            _ = intake.enqueue(.studyTimer(.refresh))
        })
    }
}

struct StudyTimerRuntime {
    var machine = StudyTimerMachine()
    /// The deadline the sleeping task waits for.
    var armed: Date?
}
