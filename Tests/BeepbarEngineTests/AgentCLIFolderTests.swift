@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// An agent command on a Mac that has not opened its window (#823): the folder is `unverified`, so
/// the command makes the engine check it, through the course refresh, and waits.
@Suite(.timeLimit(.minutes(1)))
struct AgentCLIFolderTests {
    private let token = RunHarness.token

    private func allow(_ h: RunHarness) -> AgentCLI {
        h.install.fakes.settings.set(.bool(true), for: AgentCLI.allowedSettingsKey)
        return AgentCLI(
            engine: h.engine, database: h.install.database, downloadsFolder: FileManager.default.temporaryDirectory, logFile: nil,
            moodle: { _ in FakeMoodle() })
    }

    private func code(_ response: AgentCLIResponse) throws -> String? { try cliCode(response) }

    /// A launch that no window asked anything of, with the course request held.
    private func held(withAccess: Bool = false) async throws -> (RunHarness, AgentCLI, Task<AgentCLIResponse, Never>) {
        let h = try await RunHarness.make(confirm: false, withAccess: withAccess) {
            $0.api.answer(RunHarness.token, .success([remoteCourse(1, "Analisi")]), hold: true)
        }
        let cli = allow(h)
        #expect(h.snapshot.root.state == .unverified)
        let command = Task { await cli.execute(["sync", "--course", "1"]) }
        for await _ in h.install.api.started { break }
        // The command waits: its time limit is the only sleeper.
        await h.install.fakes.clock.waitForSleepers(1)
        return (h, cli, command)
    }

    /// The answer, and no waiter left behind.
    private func expect(_ code: String, from command: Task<AgentCLIResponse, Never>, in h: RunHarness) async throws {
        #expect(try self.code(await command.value) == code)
        let waiting = await h.engine.folderWaiters.count
        #expect(waiting == 0)
    }

    @Test(arguments: [["sync", "--course", "1"], ["settings", "set", "data-saver", "on"], ["courses", "disable", "1"]])
    func aCommandThatNeedsTheFolderHasItVerifiedFirst(_ arguments: [String]) async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        let response = await allow(h).execute(arguments)
        #expect(response.exitCode == 0, "\(String(decoding: response.json, as: UTF8.self))")
        #expect(h.snapshot.root.state == .authorized)
        #expect(h.install.api.fetchCount == 1)
    }

    @Test func conflictsResolveReachesTheConflictAfterTheCheck() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        h.runner.setKeepBothOutcome(.notOpen)
        let response = await allow(h).execute(["conflicts", "resolve", PendingChoice.conflictID(UUID()), "--keep-both"])
        #expect(try code(response) == "not_found")
        #expect(h.snapshot.root.state == .authorized)
    }

    @Test func twoCommandsShareOneCheck() async throws {
        let (h, cli, first) = try await held()
        defer { h.remove() }
        let second = Task { await cli.execute(["settings", "set", "notifications", "on", "--dry-run"]) }
        await h.install.fakes.clock.waitForSleepers(2)
        h.install.api.release(token)
        #expect(await first.value.exitCode == 0)
        #expect(await second.value.exitCode == 0)
        #expect(h.install.api.fetchCount == 1)
    }

    @Test func theWaitEndsAtTheTimeLimit() async throws {
        let (h, _, command) = try await held()
        defer { h.remove() }
        let clock = h.install.fakes.clock
        #expect(clock.requestedDeadlines.last == clock.now().addingTimeInterval(BeepbarEngine.agentFolderCheckLimit))
        clock.advance(by: BeepbarEngine.agentFolderCheckLimit)
        try await expect("not_ready", from: command, in: h)
        h.install.api.release(token)
    }

    @Test func offlineIsAnsweredAsSuchAndLeavesNoNetworkWatch() async throws {
        let h = try await RunHarness.make(confirm: false) {
            $0.api.answer(RunHarness.token, .failure(WeBeepAPIError.network(.offline)))
        }
        defer { h.remove() }
        #expect(try code(await allow(h).execute(["sync", "--course", "1"])) == "offline")
        #expect(h.snapshot.root.state == .unverified)
        let watching = await h.engine.courseRuntime.watch != nil
        #expect(!watching)
    }

    @Test func anExpiredSignInIsAnsweredAsSuch() async throws {
        let h = try await RunHarness.make(confirm: false) { $0.api.answer(RunHarness.token, .failure(WeBeepAPIError.invalidToken)) }
        defer { h.remove() }
        #expect(try code(await allow(h).execute(["sync", "--course", "1"])) == "sign_in_expired")
    }

    @Test func signingOutDuringTheWaitEndsIt() async throws {
        let (h, _, command) = try await held()
        defer { h.remove() }
        #expect(h.engine.submit(.signOut) == .ok)
        try await expect("state_changed", from: command, in: h)
    }

    @Test func anotherFolderDuringTheWaitEndsIt() async throws {
        let (h, _, command) = try await held(withAccess: true)
        defer { h.remove() }
        let other = h.install.root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(h.engine.submit(.setRoot(other.path)) == .ok)
        try await expect("state_changed", from: command, in: h)
        h.install.api.release(token)
    }

    @Test func turningAgentsOffDuringTheWaitEndsIt() async throws {
        let (h, _, command) = try await held()
        defer { h.remove() }
        // Through the engine both times, as the switch in Settings writes it.
        #expect(h.engine.submit(.updateSettings([.agentAccess(true)])) == .ok)
        #expect(h.engine.submit(.updateSettings([.agentAccess(false)])) == .ok)
        try await expect("agent_access_disabled", from: command, in: h)
        h.install.api.release(token)
    }

    @Test func quittingDuringTheWaitEndsIt() async throws {
        let (h, _, command) = try await held()
        defer { h.remove() }
        _ = h.engine.requestShutdown()
        // As any command still on the engine when it goes: the context it started under is gone.
        try await expect("state_changed", from: command, in: h)
    }

    @Test func cancellingTheCommandEndsTheWait() async throws {
        let (h, _, command) = try await held()
        defer { h.remove() }
        command.cancel()
        try await expect("cancelled", from: command, in: h)
        h.install.api.release(token)
    }

    /// Ownership is never loosened (#581): the check says whose the folder is, once, and the refusal stays.
    @Test func anotherAccountsFolderStaysRefused() async throws {
        let h = try await RunHarness.make(confirm: false) {
            $0.api.answer(RunHarness.token, userID: 2, .success([remoteCourse(1, "Analisi")]))
        }
        defer { h.remove() }
        let cli = allow(h)
        #expect(try code(await cli.execute(["sync", "--course", "1"])) == "not_ready")
        #expect(h.snapshot.root.state == .differentOwner)
        #expect(try code(await cli.execute(["sync", "--course", "1"])) == "not_ready")
        #expect(h.install.api.fetchCount == 1)
        #expect(h.runner.requests.isEmpty)
    }

    @Test func cancellingARunNeedsNoCheck() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        #expect(try code(await allow(h).execute(["sync", "cancel", UUID().uuidString])) == "not_found")
        #expect(h.install.api.fetchCount == 0)
    }

    /// The saved read-only grant already answers a command that only reads: no request.
    @Test func theReadOnlyGrantAnswersReadsWithoutTheNetwork() async throws {
        let h = try await RunHarness.make(token: "A", confirm: false)
        defer { h.remove() }
        let response = await allow(h).execute(["conflicts", "list"])
        #expect(response.exitCode == 0)
        #expect(h.snapshot.root.readOnlyUserID == 1)
        #expect(h.install.api.fetchCount == 0)
    }

    /// Without a grant (another sign-in than the one last validated) a read is checked like a write.
    @Test func aReadWithoutAGrantIsVerified() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        #expect(await allow(h).execute(["conflicts", "list"]).exitCode == 0)
        #expect(h.snapshot.root.state == .authorized)
        #expect(h.install.api.fetchCount == 1)
    }
}
