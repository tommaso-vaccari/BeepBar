@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

private struct Reply: Sendable {
    let exitCode: Int32
    let json: Data
    var code: String? {
        let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any]
        return (object?["error"] as? [String: Any])?["code"] as? String
    }
}

private final class Replies: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Reply] = []
    var received: [Reply] { lock.withLock { all } }
    func add(_ reply: Reply) { lock.withLock { all.append(reply) } }
}

/// A CLI with one enrolment waiting for the user, so `operations ID --wait` stays in flight.
private func waitingWorld() async throws -> (World, AgentCLI, [String]) {
    let world = World()
    world.moodle.found = [DiscoveredCourse(id: 3, shortName: "C3", displayName: "Course 3", teachers: ["T"])]
    world.moodle.methods = [EnrolmentMethod(id: 11, courseID: 3, type: "self", availability: .available)]
    let clock = world.clock
    world.enrolmentHost = AgentCLIEnrolmentHost(
        api: { _ in NeverEnrols() }, sleep: { try await clock.sleep(until: $0) }, confirmationsChanged: {}, enrolled: {})
    let cli = world.makeCLI()
    let asked = try cliObject(await cli.execute(["courses", "enrol", "3"]))
    let id = try #require(asked["operationId"] as? String)
    return (world, cli, ["operations", id, "--wait"])
}

private func bridge(_ cli: AgentCLI, gate: EngineObserverGate = EngineObserverGate()) -> AgentCLIBridge {
    AgentCLIBridge(cli: cli, gate: gate, language: { .english })
}

private func json(_ arguments: [String]) throws -> Data { try JSONEncoder().encode(arguments) }

private func answer(_ bridge: AgentCLIBridge, _ argv: Data) async -> Reply {
    await withCheckedContinuation { continuation in
        _ = bridge.execute(argv) { continuation.resume(returning: Reply(exitCode: $0, json: $1)) }
    }
}

/// `close(wait: true)` blocks until the callbacks have run. On a thread of Swift's cooperative pool,
/// which has one per core, that can starve every other test, so it gets a thread of its own, as the
/// host's thread is in the app.
@discardableResult
private func closed(_ bridge: AgentCLIBridge) async -> [Task<Void, Never>] {
    await withCheckedContinuation { continuation in
        Thread.detachNewThread { continuation.resume(returning: bridge.close(wait: true)) }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct AgentCLIBridgeTests {
    @Test func answersOnceWithTheExitCodeAndTheDocument() async throws {
        let gate = EngineObserverGate()
        let target = bridge(World().makeCLI(), gate: gate)
        let inside: Bool = await withCheckedContinuation { continuation in
            _ = target.execute(Data("nonsense".utf8)) { exit, data in
                #expect(exit == 2 && Reply(exitCode: exit, json: data).code == "invalid_arguments")
                continuation.resume(returning: gate.isInsideCallback())
            }
        }
        // A `beepbar_*` call from the callback is refused like one from the observer.
        #expect(inside)
        #expect(!gate.isInsideCallback())
        await closed(target)
    }

    @Test func closingCancelsAWaitExactlyOnce() async throws {
        let (world, cli, wait) = try await waitingWorld()
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let target = bridge(cli)
        let replies = Replies()
        #expect(target.execute(try json(wait)) { replies.add(Reply(exitCode: $0, json: $1)) })
        let tasks = await closed(target)
        // Already there when `close` returns.
        #expect(replies.received.map(\.code) == ["cancelled"])
        #expect(replies.received.map(\.exitCode) == [4])
        // The command ends by itself afterwards and says nothing more.
        for task in tasks { await task.value }
        await closed(target)
        #expect(replies.received.count == 1)
        #expect(await cli.pendingEnrolment() == nil)
        #expect(!target.execute(try json(wait)) { _, _ in Issue.record("closed") })
    }

    @Test func refusesMoreCommandsThanTheBoundAsBusy() async throws {
        let (world, cli, wait) = try await waitingWorld()
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let target = bridge(cli)
        let replies = Replies()
        for _ in 0..<AgentCLIBridge.maximumInFlight {
            #expect(target.execute(try json(wait)) { replies.add(Reply(exitCode: $0, json: $1)) })
        }
        let refused = await answer(target, try json(["operations"]))
        #expect(refused.code == "busy" && refused.exitCode == 1)
        #expect(replies.received.isEmpty)
        await closed(target)
        #expect(replies.received.map(\.code) == Array(repeating: "cancelled", count: AgentCLIBridge.maximumInFlight))
    }

    /// "Allow agents" and the download folder are settings of the app: no command reaches them.
    @Test func noCommandChangesAgentAccessOrTheDownloadFolder() async throws {
        let fakes = FakePlatform(token: "t")
        let engine = BeepbarEngine(config: EngineConfig(language: .english), platform: fakes.platform)
        let cli = AgentCLI(engine: engine, database: nil, downloadsFolder: FileManager.default.temporaryDirectory, logFile: nil)
        for line in ["settings set agent-access true", "settings set agentAccess true", "agents allow", "courses enable 1 --allow-agents",
                     "settings set agent-downloads C:/x", "settings set agentDownloadsDir C:/x", "settings set agent-export-folder C:/x"] {
            let response = await cli.execute(line.split(separator: " ").map(String.init))
            #expect(try cliCode(response) == "invalid_arguments", "\(line)")
        }
        #expect(try cliCode(await cli.execute(["operations"])) == "agent_access_disabled")
        #expect(fakes.settings.value(EngineSettings.Key.agentAccess) == nil)
        #expect(fakes.settings.value(EngineSettings.Key.agentDownloadsDir) == nil)
    }
}

/// Holds a request until the test lets it go.
private struct Hold: Sendable {
    private let entered = AsyncStream.makeStream(of: Void.self)
    private let released = AsyncStream.makeStream(of: Void.self)

    func wait() async {
        entered.continuation.yield()
        var iterator = released.stream.makeAsyncIterator()
        await iterator.next()
    }
    func reached() async {
        var iterator = entered.stream.makeAsyncIterator()
        await iterator.next()
    }
    func open() { released.continuation.yield() }
}

/// A world whose course 1 has one file and whose listing is held.
private func planningWorld() -> (World, Hold, [String]) {
    let world = World()
    world.moodle.contents[1] = RemoteCourseContents(sections: [], issueCount: 0, pageFiles: [pageFile("a.pdf")])
    let hold = Hold()
    world.moodle.holdContents = { await hold.wait() }
    let id = MaterialCatalog.shortID(courseID: 1, moduleID: 5, identity: "1:5:/:a.pdf")
    return (world, hold, ["download", id])
}

extension AgentCLIBridgeTests {
    /// Nobody cancels this command's task: only the CLI having shut down keeps it from downloading.
    @Test func aCommandStillPlanningAtShutdownStartsNoDownload() async throws {
        let (world, hold, download) = planningWorld()
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let cli = world.makeCLI()
        let running = Task { await cli.execute(download) }
        await hold.reached()
        await cli.shutdown()
        hold.open()
        #expect(try cliCode(await running.value) == "cancelled")
        #expect(world.downloads.isEmpty)
        #expect(await cli.operations.isEmpty)
    }

    @Test func closingDuringADownloadsPlanningFreesTheSlot() async throws {
        let (world, hold, download) = planningWorld()
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let slot = EngineSlot()
        #expect(slot.claim())
        world.lease = EngineSlotLease(slot)
        var target: AgentCLIBridge? = bridge(world.makeCLI())
        let replies = Replies()
        #expect(try #require(target).execute(try json(download)) { replies.add(Reply(exitCode: $0, json: $1)) })
        await hold.reached()
        let tasks = await closed(try #require(target))
        #expect(replies.received.map(\.code) == ["cancelled"])
        #expect(slot.isHeld)
        target = nil
        hold.open()
        for task in tasks { await task.value }
        await withCheckedContinuation { continuation in slot.whenFree { continuation.resume() } }
        #expect(world.downloads.isEmpty)
        #expect(replies.received.count == 1)
    }

    @Test func nothingStartsAfterShutdown() async throws {
        let (world, cli, _) = try await waitingWorld()
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let pending = try #require(await cli.pendingEnrolment())
        await cli.shutdown()
        #expect(try cliCode(await cli.execute(["courses", "enrol", "3"])) == "cancelled")
        #expect(await cli.confirmEnrolment(pending.id, key: nil) == nil)
        #expect(await cli.pendingEnrolment() == nil)
    }
}
