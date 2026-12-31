import AppKit
import BeepbarCore
@testable import BeepbarEngine
import Foundation
import os
import SwiftUI
import Testing
@testable import BeepbarApp

// The Mac side of the study timer (#951): what it shows, when it ticks, one sound per end, and the
// confirmation before a session is replaced. The rules of the sessions are tested in the engine.

private let start = Date(timeIntervalSince1970: 1_800_000_000)

/// The timer as the engine publishes it after `commands`, each at its offset from `start`.
private func snapshot(_ commands: [(StudyTimerCommand, TimeInterval)]) -> StudyTimerSnapshot {
    var machine = StudyTimerMachine()
    for (command, offset) in commands { _ = machine.apply(command, at: start.addingTimeInterval(offset)) }
    return machine.timer
}

/// The clock and the sleeper of the 1 Hz source: a sleep ends only when the test releases it.
private final class Time: Sendable {
    private struct State {
        var now = start
        var deadlines: [Date] = []
        var sleepers: [UUID: CheckedContinuation<Void, any Error>] = [:]
        var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var now: Date { state.withLock(\.now) }
    var deadlines: [Date] { state.withLock(\.deadlines) }
    var sleeping: Int { state.withLock { $0.sleepers.count } }

    func sleep(_ deadline: Date) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()); return [] }
                    state.sleepers[id] = continuation
                    state.deadlines.append(deadline)
                    let ready = state.waiters.filter { $0.count <= state.deadlines.count }.map(\.continuation)
                    state.waiters.removeAll { $0.count <= state.deadlines.count }
                    return ready
                }
                ready.forEach { $0.resume() }
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }

    /// Returns once `count` sleeps have been asked for.
    func requests(_ count: Int) async {
        await withCheckedContinuation { continuation in
            let done = state.withLock { state in
                if state.deadlines.count >= count { return true }
                state.waiters.append((count, continuation))
                return false
            }
            if done { continuation.resume() }
        }
    }

    /// Moves the clock and ends the sleep under way.
    func advance(_ seconds: TimeInterval) {
        let sleepers = state.withLock { state in
            state.now += seconds
            defer { state.sleepers = [:] }
            return Array(state.sleepers.values)
        }
        sleepers.forEach { $0.resume() }
    }
}

@MainActor private final class Fixture {
    let time = Time()
    var sent: [StudyTimerCommand] = []
    var status = EngineStatus.ok
    var notified: [Int64] = []
    var shows = true
    var beeps = 0
    var titles: [String?] = []
    private(set) lazy var model: StudyTimerModel = {
        let time = time
        return StudyTimerModel(
            send: { [unowned self] in sent.append($0); return status },
            requestPermission: {},
            notify: { [unowned self] in notified.append($0.id); return shows },
            beep: { [unowned self] in beeps += 1 },
            clock: { time.now }, sleep: { try await time.sleep($0) })
    }()
}

struct StudyTimerFormatTests {
    @Test func theClockKeepsItsWidthUnderAnHour() {
        #expect(StudyTimerFormat.clock(0) == "00:00")
        #expect(StudyTimerFormat.clock(599) == "09:59")
        #expect(StudyTimerFormat.clock(3600) == "1:00:00")
        #expect(StudyTimerFormat.clock(36_000) == "10:00:00")
    }

    @Test func theStatusItemShowsTheTimeOnlyWhileASessionIsActive() {
        #expect(StudyTimerFormat.statusItem(StudyTimerSnapshot(), at: start) == nil)
        let running = snapshot([(.start(.countdown(minutes: 25)), 0)])
        #expect(StudyTimerFormat.statusItem(running, at: start.addingTimeInterval(1))?.title == "24:59")
        let paused = snapshot([(.start(.stopwatch), 0), (.pause, 65)])
        #expect(StudyTimerFormat.statusItem(paused, at: start.addingTimeInterval(500))?.title == "⏸\u{FE0E} 01:05")
        let finished = snapshot([(.start(.countdown(minutes: 1)), 0), (.refresh, 60)])
        #expect(StudyTimerFormat.statusItem(finished, at: start.addingTimeInterval(61)) == nil)
        let waiting = snapshot([(.start(.pomodoro), 0), (.refresh, 25 * 60), (.refresh, 30 * 60)])
        #expect(StudyTimerFormat.statusItem(waiting, at: start.addingTimeInterval(1800))?.title == "▶\u{FE0E}")
    }

    /// VoiceOver's sentence changes once a minute, not with every second.
    @Test func theSpokenSentenceCountsWholeMinutes() {
        let running = snapshot([(.start(.countdown(minutes: 25)), 0)])
        let spoken = { (offset: TimeInterval) in StudyTimerFormat.statusItem(running, at: start.addingTimeInterval(offset))?.spoken }
        #expect(spoken(1) == spoken(59))
        #expect(spoken(59) != spoken(60))
    }

    @Test func thePomodoroSaysWhatFollows() {
        var timer = snapshot([(.start(.pomodoro), 0)])
        #expect(StudyTimerFormat.next(timer.session!, settings: timer.pomodoro) == StudyTimerText.thenShortBreak(minutes: 5))
        timer = snapshot([(.start(.pomodoro), 0), (.skip, 1)])
        #expect(StudyTimerFormat.next(timer.session!, settings: timer.pomodoro) == StudyTimerText.thenStudy)
        // The fourth study phase ends in the long break.
        timer = snapshot([(.start(.pomodoro), 0)] + (0..<3).flatMap { _ in [(StudyTimerCommand.skip, 1.0), (.skip, 1), (.resume, 1)] })
        #expect(StudyTimerFormat.next(timer.session!, settings: timer.pomodoro) == StudyTimerText.thenLongBreak(minutes: 15))
    }
}

@MainActor struct StudyTimerModelTests {
    @Test func itTicksOnTheSecondOnlyWhileASessionCounts() async {
        let fixture = Fixture()
        let model = fixture.model
        model.onStatusChange = { fixture.titles.append($0?.title) }
        model.receive(StudyTimerSnapshot())
        #expect(model.ticker.task == nil)

        model.receive(snapshot([(.start(.countdown(minutes: 25)), 0)]))
        await fixture.time.requests(1)
        #expect(fixture.time.deadlines == [start.addingTimeInterval(1)])
        fixture.time.advance(1)
        await fixture.time.requests(2)
        #expect(fixture.titles == [nil, "25:00", "24:59"])

        model.receive(snapshot([(.start(.countdown(minutes: 25)), 0), (.pause, 1)]))
        #expect(model.ticker.task == nil)
        model.receive(snapshot([(.start(.pomodoro), 0), (.refresh, 25 * 60), (.refresh, 30 * 60)]))
        #expect(model.ticker.task == nil)
    }

    @Test func nothingTicksWithTheScreenAsleepOrSwitchedAway() async {
        let fixture = Fixture()
        let model = fixture.model
        model.receive(snapshot([(.start(.stopwatch), 0)]))
        for (off, on) in [(StudyTimerSystemEvent.screensSlept, StudyTimerSystemEvent.screensWoke),
                          (.sessionResigned, .sessionBecameActive)] {
            model.handle(off)
            #expect(model.ticker.task == nil)
            model.handle(on)
            #expect(model.ticker.task != nil)
        }
        #expect(fixture.sent.isEmpty)
    }

    @Test func aWakeAndAClockChangeAskTheEngineToSettle() {
        let fixture = Fixture()
        fixture.model.handle(.woke)
        fixture.model.handle(.clockChanged)
        #expect(fixture.sent == [.refresh, .refresh])
    }

    @Test func eachEndSoundsOnceAsANotificationOrElseAsTheSystemSound() async {
        let fixture = Fixture()
        let model = fixture.model
        let ended = snapshot([(.start(.countdown(minutes: 1)), 0), (.refresh, 60)])
        model.receive(ended)
        await model.announcement?.value
        model.receive(ended)
        await model.announcement?.value
        #expect(fixture.notified == [1])
        #expect(fixture.beeps == 0)

        fixture.shows = false
        model.receive(snapshot([(.start(.countdown(minutes: 1)), 0), (.refresh, 60), (.start(.countdown(minutes: 1)), 61), (.refresh, 121)]))
        await model.announcement?.value
        #expect(fixture.notified == [1, 2])
        #expect(fixture.beeps == 1)
    }

    @Test func startingOverASessionAsksFirst() {
        let fixture = Fixture()
        let model = fixture.model
        model.perform(.start(.stopwatch))
        #expect(fixture.sent == [.start(.stopwatch)])
        model.receive(snapshot([(.start(.stopwatch), 0)]))
        model.perform(.start(.pomodoro))
        #expect(model.pendingReplacement == .pomodoro)
        #expect(fixture.sent.count == 1)
        model.perform(.cancelReplacement)
        #expect(model.pendingReplacement == nil)
        model.perform(.start(.pomodoro))
        model.perform(.confirmReplacement)
        #expect(fixture.sent == [.start(.stopwatch), .replace(.pomodoro)])
    }

    /// The engine can hold a session the model has not been told of yet.
    @Test func aRefusedStartAsksToReplace() {
        let fixture = Fixture()
        fixture.status = .busy
        fixture.model.perform(.start(.stopwatch))
        #expect(fixture.model.pendingReplacement == .stopwatch)
    }

    @Test func clicksAndSystemNotificationsReachTheModelThroughAHop() async {
        let fixture = Fixture()
        StudyTimerModel.makeDispatcher(fixture.model)(.pause)
        StudyTimerSystemEvents.makeObserver(fixture.model, .woke)(Notification(name: .init("test")))
        #expect(fixture.sent.isEmpty)
        await drainMainQueue()
        #expect(fixture.sent.contains(.pause) && fixture.sent.contains(.refresh))
    }

    /// The app's own wiring: a click reaches the engine and its session comes back to the model.
    @Test func theControllerCarriesCommandsToTheEngineAndTheSessionBack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("study-timer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = WeBeepAuthenticationController(testRootURL: root)
        controller.studyTimer.perform(.start(.stopwatch))
        await controller.settleEngineForTesting()
        #expect(controller.studyTimer.timer.session?.mode == .stopwatch)
        // The controller runs on the real clock: only that there is a time, not which.
        #expect(controller.studyTimer.statusItem != nil)
        controller.studyTimer.perform(.stop)
        await controller.settleEngineForTesting()
        #expect(controller.studyTimer.timer.session == nil)
        #expect(controller.studyTimer.ticker.task == nil)
    }
}

extension ProbeHostedUI {
    /// The tallest the panel gets: a session, the chooser with the Pomodoro lengths, the banner and the
    /// lesson to resume, with the courses at their minimum. It fits a screen 800 points high (#951).
    @Test func theTallestStudyTimerPanelFitsAShortScreen() {
        let fixture = Fixture()
        fixture.model.receive(snapshot([(.start(.pomodoro), 0)]))
        var panel = MenuPanelSnapshot.empty
        panel.banner = MenuPanelBanner(title: "3 file da risolvere", subtitle: "Scegli cosa tenere", button: "Apri", action: .openApp)
        panel.hero = .resume(.init(courseID: 1, abbreviation: "NAML", hueIndex: 0, eyebrow: "Riprendi", title: "L15 · Gradient descent and momentum",
                                   subtitle: "62% · 36 min rimasti", fraction: 0.62, needsSignIn: false, playLabel: "Riproduci",
                                   playAction: .openApp, mark: nil, openLabel: "Apri"))
        let view = StudyTimerView(model: fixture.model, dispatch: { _ in }, collapsible: true, initialMode: .pomodoro,
                                  initiallyEditsLengths: true, initiallyChoosesAnother: true)
        let host = NSHostingView(rootView: MenuPanelView(snapshot: panel, dispatch: { _ in }, maxCardsHeight: 44, studyTimer: view))
        // 800 less the menu bar and the gap under the icon.
        #expect(host.fittingSize.height <= 770)
    }

    /// Closed, the panel builds no view that draws the time: a tick is read by the status item alone (#951).
    @Test func aClosedPanelTakesNoTick() async {
        let fixture = Fixture()
        let model = fixture.model
        model.receive(snapshot([(.start(.stopwatch), 0)]))
        await fixture.time.requests(1)
        let presentation = MenuPanelPresentation()
        let view = StudyTimerView(model: model, dispatch: { _ in }, collapsible: true)
        let host = NSHostingView(rootView: MenuPanelView(snapshot: .empty, dispatch: { _ in }, presentation: presentation, studyTimer: view))
        let before = model.ticker.reads
        host.layoutSubtreeIfNeeded()
        #expect(model.ticker.reads > before)

        presentation.finishClose()
        await drainMainQueue()
        host.layoutSubtreeIfNeeded()
        let closed = model.ticker.reads
        fixture.time.advance(1)
        await fixture.time.requests(2)
        await drainMainQueue()
        host.layoutSubtreeIfNeeded()
        #expect(model.ticker.reads == closed + 1)
    }
}
