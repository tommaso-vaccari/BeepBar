import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

import BeepbarHeadlessSwift

/// The events a C observer received.
private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [(id: Int32, generation: UInt64)] = []
    var all: [(id: Int32, generation: UInt64)] { lock.withLock { received } }
    func add(_ id: Int32, _ generation: UInt64) { lock.withLock { received.append((id, generation)) } }
    var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
}

private let onEvent: EngineObserverFunction = { context, id, generation in
    Unmanaged<Heard>.fromOpaque(context!).takeUnretainedValue().add(id, generation)
}

private final class ReplyBox {
    let continuation: CheckedContinuation<Data, Never>
    init(_ continuation: CheckedContinuation<Data, Never>) { self.continuation = continuation }
}

private func cli(_ engine: UnsafeMutableRawPointer, _ arguments: String...) async throws -> [String: Any] {
    let argv = String(decoding: try JSONEncoder().encode(arguments), as: UTF8.self)
    let json = await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
        let box = Unmanaged.passRetained(ReplyBox(continuation))
        let status = beepbarCLIExecute(engine, argv, { context, _, json in
            Unmanaged<ReplyBox>.fromOpaque(context!).takeRetainedValue().continuation.resume(returning: Data(String(cString: json!).utf8))
        }, box.toOpaque())
        if status != 0 { box.takeRetainedValue().continuation.resume(returning: Data()) }
    }
    return try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
}

/// `recordings play` through the C functions (#595): the host is told to show its player.
@Suite(.timeLimit(.minutes(1)))
struct EngineShimPlayerTests {
    private let ok = EngineStatus.ok.rawValue

    @Test func theHostIsAskedToShowTheLectureThatAnAgentOpens() async throws {
        let harness = ShimHarness(token: "fake")
        let folder = harness.directory
        let archive = EngineRecordingsTests.Archive()
        // Read back for the list: the browser of the sign-in is closed by then.
        let session = EngineRecordingsTests.Box()
        archive.answer(EngineRecordingsTests.key, .success([EngineRecordingsTests.lecture("a")]))
        archive.answerStream(.success(EngineRecordingsTests.stream()))
        harness.api.answer("fake", .success(EngineRecordingsTests.courses))
        harness.recordings = RecordingsPlatform(
            makeBrowser: { EngineRecordingsTests.Browser(archive) },
            session: .init(load: { session.value }, save: { data, _ in session.value = data }, delete: {}, expirationDate: { nil }),
            listings: .init(load: { nil }, save: { _ in }, delete: {}),
            historyDirectory: {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                return folder
            }, profileEmail: { _, _ in nil })
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        #expect(beepbarSettingsSetAgentAccess(engine, 1) == ok)
        try await harness.until(engine, events, .settings) { $0["agentAccess"] as? Bool == true }
        // Nobody would show it.
        #expect((try await cli(engine, "recordings", "play", "a")["error"] as? [String: Any])?["code"] as? String == "player_unavailable")

        let heard = Heard()
        #expect(beepbarEngineSetObserver(engine, onEvent, heard.context) == ok)
        #expect(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { $0["freshness"] as? String == "current" }
        #expect(beepbarRecordingsSignIn(engine) == ok)
        do {
            let live = try #require(engineHandle(engine)).engine
            await archive.wait(for: "signIn") // "ready" is also what it is before
            await EngineRecordingsTests().until(live, events) { $0.access == .ready }
            // No course is selected here, so the sign-in alone reads no list.
            #expect(live.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await EngineRecordingsTests().until(live, events) { $0.listings[EngineRecordingsTests.key]?.updatedAt != nil }
            await live.settleRecordings()
        }
        let row = try #require((try await cli(engine, "recordings")["items"] as? [[String: Any]])?.first)
        let lesson = try #require(row["lessonId"] as? String)
        #expect(!heard.all.contains { $0.id == 11 })
        #expect(try await cli(engine, "recordings", "play", lesson)["outcome"] as? String == "opening")
        #expect(heard.all.filter { $0.id == 11 }.count == 1)
        #expect((harness.read(engine, .playback)?["playback"] as? [String: Any])?["lessonId"] as? String == lesson)
        #expect(try await cli(engine, "recordings", "play", "nope")["error"] != nil)
        #expect(heard.all.filter { $0.id == 11 }.count == 1)
        let generations = heard.all.map(\.generation)
        #expect(generations == generations.sorted())
        #expect(beepbarEngineSetObserver(engine, nil, nil) == ok)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// `SHUTDOWN_READY` is the last event of all.
    @Test func nothingIsAskedAfterTheLastEvent() {
        let gate = EngineObserverGate()
        #expect(!gate.hasObserver)
        let heard = Heard()
        gate.set(onEvent, context: heard.context)
        gate.deliver(.recordings, 7)
        gate.askForPlayer()
        gate.deliver(.shutdownReady, 8)
        gate.askForPlayer()
        #expect(heard.all.map(\.id) == [10, 11, 9] && heard.all.map(\.generation) == [7, 7, 8])
        withExtendedLifetime(heard) {}
    }
}
