import BeepbarCore
import BeepbarEngine
import Foundation
import Testing

import BeepbarHeadlessSwift

/// `beepbar_engine_notifications_ack` and NOTIFICATIONS through the C functions (#463).
@Suite(.timeLimit(.minutes(1)))
struct EngineShimNotificationsTests {
    private let ok = EngineStatus.ok.rawValue
    private let invalid = EngineStatus.invalidArgument.rawValue

    /// Signed in, with a folder and a confirmed list whose course 1 is ticked; every run adds two files.
    private func ready() async throws -> (ShimHarness, UnsafeMutableRawPointer, EventRecorder) {
        let harness = ShimHarness(token: "fake")
        harness.api.answer("fake", .success([remoteCourse(1, "Analisi")]))
        harness.runner.script { _, _ in FakeSyncRunner.progress(added: 2) }
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        try #require(beepbarRootSet(engine, shimRoot) == ok)
        try await harness.until(engine, events, .settings) { $0["rootPath"] as? String == shimRoot }
        try #require(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { $0["freshness"] as? String == "current" }
        try #require(beepbarCourseSetEnabled(engine, 1, 1) == ok)
        try await harness.until(engine, events, .settings) { ($0["enabledCourseIds"] as? [Int]) == [1] }
        return (harness, engine, events)
    }

    private func run(_ harness: ShimHarness, _ engine: UnsafeMutableRawPointer, _ events: EventRecorder, lastID: Int) async throws {
        var ended = harness.runsEnded.stream.makeAsyncIterator()
        try #require(beepbarEngineSyncStart(engine, 0, 0) == ok)
        _ = await ended.next()
        try Task.checkCancellation()
        try await harness.until(engine, events, .notifications) { $0["lastId"] as? Int == lastID }
    }

    private func ids(_ harness: ShimHarness, _ engine: UnsafeMutableRawPointer) throws -> [Int] {
        let document = try #require(harness.read(engine, .notifications))
        return try #require(document["items"] as? [[String: Any]]).compactMap { $0["id"] as? Int }
    }

    /// An acknowledgement raises no event. Commands run in order, so the event of the next one says it ran.
    private func acknowledge(_ id: Int64, _ harness: ShimHarness, _ engine: UnsafeMutableRawPointer, _ events: EventRecorder) async throws {
        #expect(beepbarEngineNotificationsAck(engine, id) == ok)
        try #require(beepbarCourseSetEnabled(engine, 1, 0) == ok)
        try await harness.until(engine, events, .settings) { ($0["enabledCourseIds"] as? [Int]) == [] }
        try #require(beepbarCourseSetEnabled(engine, 1, 1) == ok)
        try await harness.until(engine, events, .settings) { ($0["enabledCourseIds"] as? [Int]) == [1] }
    }

    @Test func pendingItemsStayUntilAcknowledged() async throws {
        let (harness, engine, events) = try await ready()
        try await run(harness, engine, events, lastID: 1)
        #expect(events.recorded.contains { $0.event == .notification })
        // Reading consumes nothing.
        #expect(try ids(harness, engine) == [1])
        #expect(try ids(harness, engine) == [1])
        // A newer run withdraws what it made stale (windows-c-api.md, «Removal without an ack»).
        try await run(harness, engine, events, lastID: 2)
        #expect(try ids(harness, engine) == [2])

        // An ack up to an id already gone takes nothing above it.
        try await acknowledge(1, harness, engine, events)
        #expect(try ids(harness, engine) == [2])
        try await acknowledge(2, harness, engine, events)
        #expect(try ids(harness, engine) == [])
        // Again, and an id already gone: still OK.
        #expect(beepbarEngineNotificationsAck(engine, 1) == ok)
        #expect(harness.read(engine, .notifications)?["lastId"] as? Int == 2)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func invalidInputAndWrongState() async throws {
        let (harness, engine, events) = try await ready()
        #expect(beepbarEngineNotificationsAck(nil, 0) == invalid)
        #expect(beepbarEngineNotificationsAck(engine, -1) == invalid)
        #expect(beepbarEngineNotificationsAck(engine, 1) == invalid)
        #expect(beepbarEngineNotificationsAck(engine, 0) == ok)
        try await run(harness, engine, events, lastID: 1)
        #expect(beepbarEngineNotificationsAck(engine, 2) == invalid)
        #expect(beepbarEngineRequestShutdown(engine) == ok)
        #expect(beepbarEngineNotificationsAck(engine, 1) == EngineStatus.state.rawValue)
        await harness.destroyAndWaitForRelease(engine)
    }
}
