@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// `sync`, `sync cancel`, `status` and `runs` (#386): the grammar and the gates, then a real engine.
@Suite(.timeLimit(.minutes(2)))
struct AgentCLISyncTests {
    private func allow(_ h: RunHarness) -> AgentCLI {
        h.install.fakes.settings.set(.bool(true), for: AgentCLI.allowedSettingsKey)
        return AgentCLI(
            engine: h.engine, database: h.install.database, downloadsFolder: FileManager.default.temporaryDirectory, logFile: nil,
            moodle: { _ in FakeMoodle() })
    }

    private func text(_ response: AgentCLIResponse, _ key: String) throws -> String? {
        try cliObject(response)[key] as? String
    }

    @Test func grammar() throws {
        let id = UUID()
        #expect(try AgentCLICommand(["sync"]) == .sync(courseID: nil, wait: false))
        #expect(try AgentCLICommand(["sync", "--wait", "--course", "7"]) == .sync(courseID: 7, wait: true))
        #expect(try AgentCLICommand(["sync", "cancel", id.uuidString]) == .cancelSync(runID: id))
        #expect(try AgentCLICommand(["status"]) == .status)
        #expect(try AgentCLICommand(["runs"]) == .runs(id: nil))
        #expect(try AgentCLICommand(["runs", id.uuidString]) == .runs(id: id))
        for arguments in [
            ["sync", "x"], ["sync", "--course"], ["sync", "--course", "0"], ["sync", "--course", "1", "--course", "2"],
            ["sync", "--wait", "--wait"], ["sync", "cancel"], ["sync", "cancel", "x"], ["sync", "cancel", id.uuidString, "--wait"],
            ["status", "x"], ["runs", "x"], ["runs", id.uuidString, "x"],
        ] {
            #expect(throws: AgentCLIError.invalidArguments, "\(arguments)") { try AgentCLICommand(arguments) }
        }
    }

    @Test func nothingIsStartedOrStoppedWithAgentsOffOrWithoutAFolder() async throws {
        let world = World()
        let commands = [["sync"], ["sync", "cancel", World.runID.uuidString]]
        for arguments in commands { #expect(try cliCode(await world.makeCLI().execute(arguments)) == "not_ready") }
        world.context.isAllowed = false
        world.context.root = AgentCLIRoot(id: UUID(), path: "/synced")
        for arguments in commands + [["status"], ["runs"]] {
            #expect(try cliCode(await world.makeCLI().execute(arguments)) == "agent_access_disabled")
        }
        #expect(world.syncCalls.isEmpty)
    }

    @Test func aSyncIsStartedReportedAndFinished() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let cli = allow(h)
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }

        let started = await cli.execute(["sync"])
        #expect(try text(started, "outcome") == "started")
        let runID = try #require(try text(started, "runId"))
        let again = await cli.execute(["sync", "--wait"])
        #expect(try text(again, "outcome") == "already_running" && text(again, "runId") == runID)
        #expect(again.exitCode == 1)
        #expect(try text(await cli.execute(["status"]), "runId") == runID)

        gate.open()
        await h.until { $0.sync.recentRuns.count == 1 && !$0.sync.isActive }
        let run = await cli.execute(["runs", runID])
        let items = try #require(try cliObject(run)["items"] as? [[String: Any]])
        #expect(items.first?["outcome"] as? String == "completed" && items.first?["finishedAt"] != nil)
    }

    @Test func waitAnswersWhenTheNamedRunIsCancelled() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let cli = allow(h)
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }

        let waiting = Task { await cli.execute(["sync", "--wait"]) }
        await h.until { $0.sync.isActive }
        let runID = try #require(h.snapshot.sync.activeOperationID)
        #expect(try cliCode(await cli.execute(["sync", "cancel", UUID().uuidString])) == "not_found")
        #expect(try text(await cli.execute(["sync", "cancel", runID.uuidString]), "outcome") == "cancelling")
        let response = await waiting.value
        #expect(try text(response, "outcome") == "cancelled" && text(response, "runId") == runID.uuidString)
        #expect(response.exitCode == 4)
        #expect(try cliCode(await cli.execute(["sync", "cancel", runID.uuidString])) == "not_found")
    }

    @Test func cancellingTheCommandLeavesTheSyncRunning() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let cli = allow(h)
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }

        let waiting = Task { await cli.execute(["sync", "--wait"]) }
        await h.until { $0.sync.isActive }
        waiting.cancel()
        #expect(try cliCode(await waiting.value) == "cancelled")
        #expect(h.snapshot.sync.isActive)
        gate.open()
        await h.until { $0.sync.recentRuns.count == 1 && !$0.sync.isActive }
    }

    @Test func oneCourseMustBeSelected() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let cli = allow(h)
        #expect(try cliCode(await cli.execute(["sync", "--course", "2"])) == "not_selected")
        #expect(try cliCode(await cli.execute(["sync", "--course", "99"])) == "not_enrolled")
        #expect(h.runner.requests.isEmpty)
        #expect(await cli.execute(["sync", "--course", "1", "--wait"]).exitCode == 0)
        #expect(h.runner.requests.map { $0.targets.map(\.courseID) } == [[1]])
    }

    @Test func twelveStartsAnHourAndOnlyStartedRunsCount() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let cli = allow(h)
        let clock = h.install.fakes.clock
        let start = ["sync", "--wait"]

        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }
        #expect(try text(await cli.execute(["sync"]), "outcome") == "started")
        #expect(try text(await cli.execute(["sync"]), "outcome") == "already_running")
        gate.open()
        await h.until { !$0.sync.isActive }
        #expect(try cliCode(await cli.execute(["sync", "--course", "2"])) == "not_selected")

        h.runner.script { _, _ in FakeSyncRunner.progress() }
        for _ in 0..<5 { #expect(await cli.execute(start).exitCode == 0) }
        clock.advance(by: 600)
        for _ in 0..<6 { #expect(await cli.execute(start).exitCode == 0) }
        let refused = await cli.execute(start)
        #expect(try cliCode(refused) == "rate_limited")
        #expect((try cliObject(refused)["error"] as? [String: Any])?["retryAfter"] as? Int == 3_000)

        // The user's own "Sync now" is not held to it.
        let before = h.snapshot.sync.recentRuns.last?.operationID
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.until { $0.sync.recentRuns.last?.operationID != before && !$0.sync.isActive }

        clock.advance(by: 2_999)
        #expect(try cliCode(await cli.execute(start)) == "rate_limited")
        clock.advance(by: 1)
        for _ in 0..<6 { #expect(await cli.execute(start).exitCode == 0) }
        #expect(try cliCode(await cli.execute(start)) == "rate_limited")
    }

    @Test func shutdownResumesAWaitingSync() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let cli = allow(h)
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }

        let waiting = Task { await cli.execute(["sync", "--wait"]) }
        await h.until { $0.sync.isActive }
        #expect(h.engine.submit(.shutdown) == .ok)

        // The run's own end, or `state_changed` if the engine is already gone when it is written.
        #expect(await waiting.value.exitCode == 4)
    }
}
