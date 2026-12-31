import BeepbarEngine
import Foundation
import Testing

import BeepbarHeadlessSwift

/// The study timer through the C functions (#951), signed out.
@Suite(.timeLimit(.minutes(1)))
struct EngineShimStudyTimerTests {
    @Test func theTimerRunsThroughTheCFunctions() async throws {
        let harness = ShimHarness()
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        let ok = EngineStatus.ok.rawValue, invalid = EngineStatus.invalidArgument.rawValue
        #expect(beepbarTimerStart(engine, 3, 0) == invalid && beepbarTimerStart(engine, 1, 5) == invalid)
        #expect(beepbarTimerStart(engine, 0, 25) == ok)
        try await harness.until(engine, events, .studyTimer) { $0["state"] as? String == "running" }
        #expect(beepbarTimerStart(engine, 1, 0) == EngineStatus.busy.rawValue)
        #expect(beepbarTimerReplace(engine, 2, 0) == ok)
        try await harness.until(engine, events, .studyTimer) { $0["phase"] as? String == "study" }
        #expect(beepbarTimerPause(engine) == ok)
        try await harness.until(engine, events, .studyTimer) { $0["state"] as? String == "paused" }
        #expect(beepbarTimerResume(engine) == ok)
        try await harness.until(engine, events, .studyTimer) { $0["state"] as? String == "running" }
        #expect(beepbarTimerSkip(engine) == ok)
        try await harness.until(engine, events, .studyTimer) { $0["phase"] as? String == "shortBreak" }
        #expect(beepbarTimerSetPomodoro(engine, 30, 5, 15, 4) == ok && beepbarTimerRefresh(engine) == ok)
        try await harness.until(engine, events, .studyTimer) { ($0["pomodoro"] as? [String: Any])?["studyMinutes"] as? Int == 30 }
        #expect(beepbarTimerStop(engine) == ok)
        try await harness.until(engine, events, .studyTimer) { $0["state"] as? String == "idle" }
        await harness.destroyAndWaitForRelease(engine)
    }
}
