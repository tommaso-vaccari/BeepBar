import BeepbarCore
import BeepbarEngine
import Foundation
import Testing

@_spi(Testing) import BeepbarHeadlessSwift

/// The sync run commands, SYNC_STATUS and RUN_ENDED through the C functions (#463).
@Suite(.timeLimit(.minutes(1)))
struct EngineShimRunsTests {
    private let ok = EngineStatus.ok.rawValue
    private let invalid = EngineStatus.invalidArgument.rawValue

    /// Signed in, with a folder and a confirmed list whose course 1 is ticked.
    private func ready() async throws -> (ShimHarness, UnsafeMutableRawPointer, EventRecorder) {
        let harness = ShimHarness(token: "fake")
        harness.api.answer("fake", .success([remoteCourse(1, "Analisi")]))
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        #expect(beepbarRootSet(engine, "/picked") == ok)
        try await harness.until(engine, events, .settings) { $0["rootPath"] as? String == "/picked" }
        #expect(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { $0["freshness"] as? String == "current" }
        #expect(beepbarCourseSetEnabled(engine, 1, 1) == ok)
        try await harness.until(engine, events, .settings) { ($0["enabledCourseIds"] as? [Int]) == [1] }
        return (harness, engine, events)
    }

    private func ended(_ events: EventRecorder) -> Int { events.recorded.filter { $0.event == .runEnded }.count }

    private func waitForRunEnded(_ harness: ShimHarness) async throws {
        var iterator = harness.runsEnded.stream.makeAsyncIterator()
        _ = await iterator.next()
        try Task.checkCancellation()
    }

    @Test(arguments: [(Int32(0), Int64(0)), (Int32(1), Int64(1))])
    func aRunEndsWithOneRunEndedAndASummary(scope: Int32, course: Int64) async throws {
        let (harness, engine, events) = try await ready()
        #expect(beepbarEngineSyncStart(engine, scope, course) == ok)
        try await waitForRunEnded(harness)
        // A one-course run with no earlier complete result publishes no summary.
        try await harness.until(engine, events, .syncStatus) { $0["phase"] as? String == (scope == 0 ? "synced" : "ready") }
        #expect(harness.runner.requests.count == 1)
        #expect(ended(events) == 1)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func busyWhileRunningAndCancelEndsTheRun() async throws {
        let (harness, engine, events) = try await ready()
        let gate = RunGate()
        harness.runner.script { _, _ in
            try await gate.wait()
            return FakeSyncRunner.progress()
        }
        var started = harness.runner.started.makeAsyncIterator()
        #expect(beepbarEngineSyncStart(engine, 0, 0) == ok)
        _ = await started.next()

        #expect(beepbarEngineSyncStart(engine, 0, 0) == EngineStatus.busy.rawValue)
        #expect(beepbarAccountSignOut(engine) == EngineStatus.busy.rawValue)
        #expect(beepbarEngineSyncCancel(engine) == ok)
        try await waitForRunEnded(harness)
        try await harness.until(engine, events, .syncStatus) { $0["phase"] as? String == "ready" }
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func invalidInputAndWrongState() async throws {
        let (harness, engine, _) = try await ready()
        #expect(beepbarEngineSyncStart(nil, 0, 0) == invalid)
        #expect(beepbarEngineSyncCancel(nil) == invalid)
        for (scope, course): (Int32, Int64) in [(0, 1), (1, 0), (1, -1), (2, 0), (-1, 0)] {
            #expect(beepbarEngineSyncStart(engine, scope, course) == invalid)
        }
        #expect(beepbarEngineSyncStart(engine, 1, 99) == EngineStatus.notFound.rawValue)
        // Cancelling with nothing running is OK (#521).
        #expect(beepbarEngineSyncCancel(engine) == ok)
        await harness.destroyAndWaitForRelease(engine)

        let signedOut = ShimHarness()
        let first = try signedOut.create()
        #expect(beepbarEngineSyncStart(first, 0, 0) == EngineStatus.notSignedIn.rawValue)
        await signedOut.destroyAndWaitForRelease(first)

        let noFolder = ShimHarness(token: "fake")
        let second = try noFolder.create()
        #expect(beepbarEngineSyncStart(second, 0, 0) == EngineStatus.state.rawValue)
        await noFolder.destroyAndWaitForRelease(second)
    }

    @Test func afterShutdownEveryCommandIsRefused() async throws {
        let (harness, engine, _) = try await ready()
        #expect(beepbarEngineRequestShutdown(engine) == ok)
        #expect(beepbarEngineSyncStart(engine, 0, 0) == EngineStatus.state.rawValue)
        #expect(beepbarEngineSyncCancel(engine) == EngineStatus.state.rawValue)
        #expect(harness.runner.requests.isEmpty)
        await harness.destroyAndWaitForRelease(engine)
    }
}
