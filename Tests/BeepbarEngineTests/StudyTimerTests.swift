@testable import BeepbarEngine
import Foundation
import Testing

private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// The machine with its clock in the test's hand.
private struct TimerBench {
    var machine = StudyTimerMachine()
    var now = start

    @discardableResult mutating func run(_ command: StudyTimerCommand, after seconds: Double = 0) -> EngineStatus? {
        now += seconds
        return machine.apply(command, at: now)
    }
    var session: StudyTimerSession? { machine.timer.session }
    var status: StudyTimerStatus { machine.timer.status }
    var alert: StudyTimerAlert? { machine.timer.alert }
    var remaining: Int? { session?.remaining(at: now) }
}

private let fourMinutes = PomodoroSettings(studyMinutes: 4, shortBreakMinutes: 1, longBreakMinutes: 2, longBreakEvery: 2)

/// The state machine alone (#951): no engine, no clock.
struct StudyTimerMachineTests {
    @Test func aCountdownPausesResumesAndFinishesOnce() {
        var t = TimerBench()
        #expect(t.run(.start(.countdown(minutes: 50))) == nil)
        #expect(t.machine.timer.countdownMinutes == 50 && t.session?.endsAt == start + 3_000)
        t.run(.pause, after: 100.7)
        #expect(t.status == .paused && t.remaining == 2_900)
        t.run(.resume, after: 10_000)
        #expect(t.status == .running && t.remaining == 2_900 && t.alert == nil)
        t.run(.refresh, after: 2_900)
        #expect(t.status == .finished && t.remaining == 0 && t.alert?.kind == .countdownFinished && t.alert?.id == 1)
        t.run(.refresh)
        #expect(t.alert?.id == 1)
        // Finished is not active: a start replaces it without asking.
        #expect(t.run(.start(.stopwatch)) == nil)
    }

    @Test func aStopwatchCountsOnlyWhileItRunsAndStopResetsIt() {
        var t = TimerBench()
        t.run(.start(.stopwatch))
        t.run(.pause, after: 90)
        t.now += 1_000
        #expect(t.session?.elapsed(at: t.now) == 90)
        t.run(.resume)
        t.now += 30
        #expect(t.session?.elapsed(at: t.now) == 120 && t.session?.endsAt == nil)
        t.run(.stop)
        #expect(t.session == nil && t.alert == nil)
        #expect(t.run(.stop) == nil)
    }

    @Test func thePomodoroStartsBreaksByItselfAndWaitsForTheStudent() {
        var t = TimerBench()
        t.run(.setPomodoro(fourMinutes))
        t.run(.start(.pomodoro))
        t.run(.refresh, after: 240)
        #expect(t.session?.phase == .shortBreak && t.status == .running && t.remaining == 60)
        #expect(t.alert?.kind == .studyFinished && t.alert?.nextPhase == .shortBreak)
        t.run(.refresh, after: 60)
        #expect(t.status == .awaitingStart && t.session?.phase == .study && t.remaining == 240 && t.alert?.kind == .breakFinished)
        t.run(.refresh, after: 5_000)
        #expect(t.status == .awaitingStart && t.alert?.id == 2)
        t.run(.resume)
        t.run(.refresh, after: 240)
        #expect(t.session?.phase == .longBreak && t.remaining == 120 && t.alert?.nextPhase == .longBreak)
        t.run(.refresh, after: 120)
        // The count restarts after the long break.
        #expect(t.status == .awaitingStart && t.session?.completedStudies == 0)
    }

    @Test func skippingIsSilentAndFollowsTheSameRules() {
        var t = TimerBench()
        t.run(.setPomodoro(fourMinutes))
        t.run(.start(.pomodoro))
        t.run(.pause, after: 10)
        t.run(.skip)
        #expect(t.session?.phase == .shortBreak && t.status == .running && t.session?.completedStudies == 1)
        t.run(.skip)
        #expect(t.status == .awaitingStart && t.alert == nil)
        #expect(t.run(.skip) == .state)
    }

    @Test func changedLengthsApplyFromTheNextPhase() {
        var t = TimerBench()
        t.run(.setPomodoro(fourMinutes))
        t.run(.start(.pomodoro))
        var longer = fourMinutes
        longer.studyMinutes = 10
        longer.shortBreakMinutes = 3
        t.run(.setPomodoro(longer))
        #expect(t.remaining == 240)
        t.run(.refresh, after: 240)
        #expect(t.remaining == 180)
        t.run(.refresh, after: 180)
        #expect(t.remaining == 600)
        t.run(.setPomodoro(fourMinutes))
        #expect(t.remaining == 240, "a phase that waits has not begun")
    }

    @Test func oneActiveSessionAtATime() {
        var t = TimerBench()
        t.run(.start(.stopwatch))
        #expect(t.run(.start(.countdown(minutes: 25))) == .busy && t.session?.mode == .stopwatch)
        t.run(.pause)
        #expect(t.run(.start(.pomodoro)) == .busy)
        #expect(t.run(.replace(.pomodoro)) == nil && t.session?.mode == .pomodoro)
        t.run(.skip)
        t.run(.skip)
        #expect(t.status == .awaitingStart && t.run(.start(.stopwatch)) == .busy)
    }

    @Test(arguments: [
        StudyTimerCommand.start(.countdown(minutes: 0)), .replace(.countdown(minutes: 601)),
        .setPomodoro(PomodoroSettings(studyMinutes: 0)), .setPomodoro(PomodoroSettings(longBreakEvery: 1)),
        .setPomodoro(PomodoroSettings(shortBreakMinutes: 61)), .setPomodoro(PomodoroSettings(longBreakMinutes: 91)),
    ]) func valuesOutOfRangeAreRefused(_ command: StudyTimerCommand) {
        var t = TimerBench()
        #expect(t.run(command) == .invalidArgument && t.session == nil)
    }

    @Test func commandsThatDoNotFitTheStateAreRefused() {
        var t = TimerBench()
        for command in [StudyTimerCommand.pause, .resume, .skip] { #expect(t.run(command) == .state) }
        t.run(.start(.countdown(minutes: 1)))
        #expect(t.run(.resume) == .state && t.run(.skip) == .state)
    }

    /// A computer asleep over several phases: one step, one alert, for the latest end.
    @Test func severalPassedPhasesRaiseOneAlert() {
        var t = TimerBench()
        t.run(.setPomodoro(fourMinutes))
        t.run(.start(.pomodoro))
        t.run(.refresh, after: 240 + 60 + 100)
        #expect(t.status == .awaitingStart && t.alert?.kind == .breakFinished && t.alert?.id == 1 && t.alert?.at == start + 300)
    }

    @Test(arguments: [(600.0, true), (601.0, false)])
    func anEndFoundTooLateIsSilent(_ late: Double, _ alerts: Bool) {
        var t = TimerBench()
        t.run(.start(.countdown(minutes: 1)))
        t.run(.refresh, after: 60 + late)
        #expect(t.status == .finished && (t.alert != nil) == alerts)
    }

    @Test func aSkipThatArrivesAfterThePhaseEndedSkipsNothingMore() {
        var t = TimerBench()
        t.run(.start(.pomodoro))
        #expect(t.run(.skip, after: 1_501) == nil)
        #expect(t.status == .running && t.session?.phase == .shortBreak && t.alert?.id == 1)
        // The next skip is of the break on screen.
        t.run(.skip, after: 1)
        #expect(t.status == .awaitingStart)
    }

    @Test(arguments: [
        #""mode":"countdown","status":"running","duration":60,"completedStudies":0,"endsAt":1e300"#,
        #""mode":"stopwatch","status":"running","completedStudies":0,"countsFrom":1e300"#,
        #""mode":"stopwatch","status":"paused","completedStudies":0,"elapsed":9000000000000000000"#,
    ])
    func aSessionWithDatesOutOfAllReasonReadsAsIdle(_ fields: String) throws {
        let session = try JSONDecoder().decode(StudyTimerSession.self, from: Data("{\(fields)}".utf8))
        #expect(!session.isConsistent)
    }

    @Test func aBreakBeginsWhenItsStudyPhaseEnded() {
        var t = TimerBench()
        t.run(.start(.pomodoro))
        t.run(.refresh, after: 1_500 + 120)
        #expect(t.session?.phase == .shortBreak && t.remaining == 180)
    }

    @Test func aClockMovedNeverGivesMoreThanThePhaseOrLessThanNothing() {
        var t = TimerBench()
        t.run(.start(.countdown(minutes: 10)))
        t.now -= 3_600
        #expect(t.remaining == 600)
        t.run(.refresh)
        #expect(t.session?.endsAt == t.now + 600)
        t.now += 86_400
        #expect(t.remaining == 0)
        t.run(.refresh)
        #expect(t.status == .finished && t.alert == nil)

        t.run(.start(.stopwatch))
        t.now -= 3_600
        #expect(t.session?.elapsed(at: t.now) == 0)
        t.run(.refresh)
        t.now += 5
        #expect(t.session?.elapsed(at: t.now) == 5)
    }

    @Test func theSessionAndTheLengthsSurviveARestart() {
        let store = InMemorySettingsStore()
        var t = TimerBench()
        t.run(.setPomodoro(fourMinutes))
        t.run(.start(.pomodoro))
        t.run(.pause, after: 40)
        t.machine.save(to: store, since: StudyTimerMachine())
        #expect(StudyTimerMachine.load(from: store) == t.machine)
    }

    @Test(arguments: [
        "not json", #"{"schemaVersion":2,"lastAlertID":1}"#,
        #"{"schemaVersion":1,"lastAlertID":1,"session":{"mode":"countdown","status":"running","completedStudies":0}}"#,
        #"{"schemaVersion":1,"lastAlertID":1,"session":{"mode":"countdown","status":"running","completedStudies":0,"duration":999999999,"endsAt":0}}"#,
    ]) func aDamagedOrUnknownFileReadsAsIdle(_ text: String) {
        let store = InMemorySettingsStore([StudyTimerMachine.sessionKey: .data(Data(text.utf8))])
        #expect(StudyTimerMachine.load(from: store).timer.session == nil)
    }
}

/// The engine around it: the one sleeping task, saving, events and the launch.
private struct EngineBench {
    let fakes: FakePlatform
    let engine: BeepbarEngine
    let events = EventRecorder()

    init(settings: (any SettingsStore)? = nil, now: Date = start) async {
        fakes = FakePlatform(now: now)
        let store: any SettingsStore = settings ?? fakes.settings
        engine = BeepbarEngine(config: EngineConfig(), platform: fakes.platform(settings: store))
        engine.setObserver { [events] in events.record($0, $1) }
        await engine.settleLaunch()
    }

    var timer: StudyTimerSnapshot { engine.snapshot().studyTimer }

    /// Returns once the actor has run `command`.
    @discardableResult func run(_ command: StudyTimerCommand) async -> EngineStatus {
        let before = engine.snapshot().generation
        let status = engine.submit(.studyTimer(command))
        guard status == .ok else { return status }
        _ = engine.submit(.wait(until: .distantPast))
        await events.waitForGeneration(before + 2)
        return status
    }

    /// Moves time once the engine is asleep on its deadline.
    func pass(_ seconds: Double) async {
        await fakes.clock.waitForSleepers(1)
        fakes.clock.advance(by: seconds)
    }

    var alerts: Int { events.recorded.count { $0.event == .studyTimerAlert } }
    /// Without the barriers' own sleeps, which are due at once.
    var deadlines: [Date] { fakes.clock.requestedDeadlines.filter { $0 > start } }
    var writes: Int { fakes.settings.writes.count { $0 == StudyTimerMachine.sessionKey } }
}

@Suite(.timeLimit(.minutes(1)))
struct StudyTimerEngineTests {
    @Test func theEngineSleepsOnlyWhileAPhaseRuns() async {
        let host = await EngineBench()
        #expect(host.deadlines.isEmpty)
        await host.run(.start(.stopwatch))
        await host.run(.replace(.countdown(minutes: 25)))
        await host.fakes.clock.waitForSleepers(1)
        #expect(host.deadlines == [start + 1_500])
        await host.run(.pause)
        #expect(host.fakes.clock.sleeperCount == 0)
        await host.run(.resume)
        await host.fakes.clock.waitForSleepers(1)
        await host.run(.stop)
        #expect(host.fakes.clock.sleeperCount == 0 && host.deadlines.count == 2)
    }

    @Test func theDeadlineAlertsOnceAlsoWithAWakeAtTheSameTime() async {
        let host = await EngineBench()
        await host.run(.start(.countdown(minutes: 1)))
        let writes = host.writes
        await host.pass(60)
        await host.run(.refresh)
        await host.run(.refresh)
        await host.events.wait(for: .studyTimerAlert, generation: 0)
        #expect(host.alerts == 1 && host.timer.status == .finished && host.timer.alert?.id == 1)
        #expect(host.writes == writes + 1, "one write for the transition, none for the refreshes")
    }

    @Test func aWakeSetsTheDeadlineAgain() async {
        let host = await EngineBench()
        await host.run(.start(.countdown(minutes: 10)))
        await host.fakes.clock.waitForSleepers(1)
        await host.run(.refresh)
        await host.fakes.clock.waitForSleepers(1)
        #expect(host.deadlines == [start + 600, start + 600] && host.fakes.clock.sleeperCount == 1)
    }

    @Test func theNextPhaseIsAsleepOnItsOwnDeadlineAndAwaitingIsNot() async {
        let host = await EngineBench()
        await host.run(.setPomodoro(fourMinutes))
        await host.run(.start(.pomodoro))
        await host.pass(240)
        await host.events.wait(for: .studyTimerAlert, generation: 0)
        let generation = host.engine.snapshot().generation
        await host.pass(60)
        await host.events.wait(for: .studyTimerAlert, generation: generation + 1)
        #expect(host.alerts == 2 && host.timer.status == .awaitingStart && host.fakes.clock.sleeperCount == 0)
    }

    /// The state that alerts is on disk before the alert is heard, so a crash cannot repeat it.
    @Test func theAlertedStateIsFlushedBeforeTheAlert() async throws {
        let file = CountingSettingsFile()
        let store = JSONSettingsStore(file: file, clock: FakeClock(now: start), log: FakeEngineLog())
        let host = await EngineBench(settings: store)
        await host.run(.start(.countdown(minutes: 1)))
        await host.pass(60)
        await host.events.wait(for: .studyTimerAlert, generation: 0)
        let saved = try #require(file.contents.flatMap { String(data: $0, encoding: .utf8) })
        let relaunched = JSONSettingsStore(file: CountingSettingsFile(Data(saved.utf8)), clock: FakeClock(now: start), log: FakeEngineLog())
        #expect(StudyTimerMachine.load(from: relaunched).timer.status == .finished)
    }

    @Test(arguments: [(30.0, StudyTimerStatus.running, 0), (120.0, .finished, 1), (3_600.0, .finished, 0)])
    func aRelaunchGoesOnByTheDates(_ later: Double, _ status: StudyTimerStatus, _ alerts: Int) async {
        let first = await EngineBench()
        await first.run(.start(.countdown(minutes: 1)))
        let second = await EngineBench(settings: first.fakes.settings, now: start + later)
        #expect(second.timer.status == status && (second.timer.alert == nil ? 0 : 1) == alerts)
        if status == .running {
            await second.fakes.clock.waitForSleepers(1)
            #expect(second.deadlines == [start + 60])
        }
        // A third launch never repeats it.
        let third = await EngineBench(settings: first.fakes.settings, now: start + later)
        #expect(third.timer.alert == nil)
    }

    @Test func aPausedSessionStaysPausedOverARelaunch() async {
        let first = await EngineBench()
        await first.run(.start(.countdown(minutes: 1)))
        await first.run(.pause)
        let second = await EngineBench(settings: first.fakes.settings, now: start + 3_600)
        #expect(second.timer.status == .paused && second.timer.session?.remaining == 60 && second.deadlines.isEmpty)
    }

    @Test func aSecondStartIsRefusedAtOnce() async {
        let host = await EngineBench()
        await host.run(.start(.stopwatch))
        #expect(await host.run(.start(.pomodoro)) == .busy)
        #expect(await host.run(.skip) == .state)
    }

    /// The deadline has passed and the sleeping task has not fired: the command settles it first.
    @Test func aPauseAfterTheDeadlineAlertsOnceAndIsRefused() async {
        let host = await EngineBench()
        await host.run(.start(.countdown(minutes: 1)))
        await host.fakes.clock.waitForSleepers(1)
        host.fakes.clock.jump(by: 61)
        await host.run(.pause)
        await host.events.wait(for: .studyTimerAlert, generation: 0)
        #expect(host.timer.status == .finished && host.alerts == 1)
        #expect(host.fakes.clock.sleeperCount == 0)
    }

    @Test func aSkipRightAfterTheStudyEndedKeepsTheBreak() async {
        let host = await EngineBench()
        await host.run(.start(.pomodoro))
        await host.fakes.clock.waitForSleepers(1)
        host.fakes.clock.jump(by: 1_501)
        #expect(await host.run(.skip) == .ok)
        await host.events.wait(for: .studyTimerAlert, generation: 0)
        #expect(host.timer.status == .running && host.timer.session?.phase == .shortBreak && host.alerts == 1)
    }

    @Test func aStartAfterTheDeadlineIsNotRefusedAsRunning() async {
        let host = await EngineBench()
        await host.run(.start(.countdown(minutes: 1)))
        await host.fakes.clock.waitForSleepers(1)
        host.fakes.clock.jump(by: 61)
        #expect(await host.run(.start(.stopwatch)) == .ok)
        await host.events.wait(for: .studyTimerAlert, generation: 0)
        #expect(host.timer.session?.mode == .stopwatch && host.timer.alert?.id == 1 && host.alerts == 1)
    }

    @Test func aDiskThatRefusesTheWriteStillAlertsOnce() async {
        let file = FailingSettingsFile(wrapping: CountingSettingsFile(), failures: .max)
        let host = await EngineBench(settings: JSONSettingsStore(file: file, clock: FakeClock(now: start), log: FakeEngineLog()))
        await host.run(.start(.countdown(minutes: 1)))
        await host.pass(60)
        await host.events.wait(for: .studyTimerAlert, generation: 0)
        await host.run(.refresh)
        await host.run(.refresh)
        #expect(host.alerts == 1 && file.attemptCount > 0)
    }

    @Test func alertIdsKeepIncreasingAfterAStopAndARelaunch() async {
        let first = await EngineBench()
        await first.run(.start(.countdown(minutes: 1)))
        await first.pass(60)
        await first.events.wait(for: .studyTimerAlert, generation: 0)
        await first.run(.stop)
        let second = await EngineBench(settings: first.fakes.settings, now: start + 60)
        await second.run(.start(.countdown(minutes: 1)))
        await second.pass(60)
        await second.events.wait(for: .studyTimerAlert, generation: 0)
        #expect(second.timer.alert?.id == 2)
    }

    @Test func shutdownCancelsTheSleep() async {
        let host = await EngineBench()
        await host.run(.start(.countdown(minutes: 1)))
        await host.fakes.clock.waitForSleepers(1)
        host.engine.requestShutdown()
        #expect(host.fakes.clock.sleeperCount == 0)
        await host.events.wait(for: .shutdownReady, generation: 0)
    }
}
