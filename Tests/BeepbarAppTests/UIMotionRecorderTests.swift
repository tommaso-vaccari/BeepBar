import Testing
@testable import BeepbarApp

/// The motion fixture's accounting, on synthetic display-link times (no window, no clock).
struct UIMotionRecorderTests {
    private let frame = 1.0 / 60

    private func tick(_ recorder: inout UIMotionRecorder, at time: Double, delivered: Double? = nil) {
        recorder.tick(timestamp: time, target: time + frame, now: delivered ?? time)
    }

    /// The first interval starts at the baseline callback, so the action's own stall is measured.
    @Test func stallRightAfterTheActionIsAnInterval() {
        var recorder = UIMotionRecorder()
        tick(&recorder, at: 10)
        recorder.action(at: 10.001)
        tick(&recorder, at: 10.501)
        tick(&recorder, at: 10.501 + frame)
        let result = recorder.repetition
        #expect(result.intervalsMilliseconds.count == 2)
        #expect(abs(result.intervalsMilliseconds[0] - 501) < 0.001)
        #expect(abs(result.actionToCallbackProxyMilliseconds - 500) < 0.001)
        #expect(abs(result.meteredMilliseconds - (501 + frame * 1000)) < 0.001)
        #expect(recorder.budgets.count == 2)
    }

    /// A queued callback carries a timestamp from before the stall; the next one shows the gap.
    @Test func aStaleCallbackStillLeavesTheStallInTheNextInterval() {
        var recorder = UIMotionRecorder()
        tick(&recorder, at: 10)
        recorder.action(at: 10)
        tick(&recorder, at: 10 + frame, delivered: 10.3)
        tick(&recorder, at: 10.3 + frame)
        #expect(recorder.repetition.intervalsMilliseconds.max()! > 250)
    }

    /// Two callbacks with one timestamp are one frame: skipped and counted, never a zero interval.
    @Test func aRepeatedTimestampIsSkippedAndCounted() {
        var recorder = UIMotionRecorder()
        tick(&recorder, at: 10)
        recorder.action(at: 10)
        tick(&recorder, at: 10, delivered: 10.002)
        tick(&recorder, at: 10 + frame)
        tick(&recorder, at: 10 + frame, delivered: 10 + frame + 0.001)
        let result = recorder.repetition
        #expect(result.duplicateTimestamps == 2)
        #expect(result.intervalsMilliseconds.count == 1 && recorder.budgets.count == 1)
        #expect(abs(result.intervalsMilliseconds[0] - frame * 1000) < 0.001)
        #expect(abs(result.actionToCallbackProxyMilliseconds - 2) < 0.001)
    }

    @Test func callbacksBeforeTheActionAreOnlyTheBaseline() {
        var recorder = UIMotionRecorder()
        tick(&recorder, at: 1)
        tick(&recorder, at: 2)
        #expect(recorder.repetition.intervalsMilliseconds.isEmpty)
        recorder.action(at: 2)
        tick(&recorder, at: 2 + frame)
        #expect(recorder.repetition.intervalsMilliseconds.count == 1)
        #expect(abs(recorder.repetition.intervalsMilliseconds[0] - frame * 1000) < 0.001)
        recorder.turns([3, 120, 4])
        #expect(recorder.repetition.longestRunLoopTurnMilliseconds == 120)
    }

    /// One skipped frame is counted apart whatever side of two budgets rounding puts it on; only
    /// beyond the tolerance is it a frame over twice the budget.
    @Test func singleSkipsAreSeparateFromLongerStalls() throws {
        let budget = 1000.0 / 60
        var repetition = UIMotionRecorder.Repetition()
        repetition.intervalsMilliseconds = [budget, 2 * budget - 0.01, 2 * budget + 0.01, 2 * budget + 1.1, 3 * budget]
        repetition.meteredMilliseconds = repetition.intervalsMilliseconds.reduce(0, +)
        let value = UIMotionMeter.Accumulator(activeMilliseconds: 100, repetitions: [repetition], budgets: Array(repeating: budget, count: 5), turns: [budget + 1, 2])
        let report = try #require(UIMotionMeter.report("sample", value))
        #expect(report.singleSkips == 2)
        #expect(report.framesOver2 == 2)
        #expect(report.skippedFrames == 1 + 1 + 1 + 2)
        #expect(report.frames == 5 && report.runs == 1 && report.turnsOverBudget == 1)
        #expect(report.intervalMaxMilliseconds == 3 * budget)
        #expect(report.intervalP50Milliseconds == 2 * budget + 0.01)
        #expect(report.repetitions == [repetition])
    }

    @Test func anEmptyPhaseHasNoReport() {
        #expect(UIMotionMeter.report("empty", .init()) == nil)
    }
}
