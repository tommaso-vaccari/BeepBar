@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// `conflicts list` and `conflicts resolve ID --keep-both` (#603): the grammar, the documents, the
/// engine's gates over a fake runner, and one pass over the real coordinator, database and folder.
@Suite(.timeLimit(.minutes(2)))
struct AgentCLIConflictsTests {
    private let id = UUID()
    private var name: String { PendingChoice.conflictID(id) }

    private func allow(_ h: RunHarness) -> AgentCLI {
        h.install.fakes.settings.set(.bool(true), for: AgentCLI.allowedSettingsKey)
        return AgentCLI(
            engine: h.engine, database: h.install.database, downloadsFolder: FileManager.default.temporaryDirectory, logFile: nil,
            moodle: { _ in FakeMoodle() })
    }

    @Test func keepBothIsTheOnlyChoiceAndIsAlwaysSpelledOut() throws {
        #expect(try AgentCLICommand(["conflicts", "list"]) == .listConflicts)
        #expect(try AgentCLICommand(["conflicts", "resolve", name, "--keep-both"]) == .keepBoth(conflict: id, dryRun: false))
        #expect(try AgentCLICommand(["conflicts", "resolve", "--dry-run", "--keep-both", name]) == .keepBoth(conflict: id, dryRun: true))
        for arguments in [
            ["conflicts"], ["conflicts", "list", "x"], ["conflicts", "resolve", name], ["conflicts", "resolve", "--keep-both"],
            ["conflicts", "resolve", name, "--use-remote"], ["conflicts", "resolve", name, "--keep-local"],
            ["conflicts", "resolve", name, "--keep-both", "--use-remote"], ["conflicts", "resolve", name, "--keep-both", "--keep-both"],
            ["conflicts", "resolve", name, name, "--keep-both"], ["conflicts", "resolve", "change-\(id.uuidString)", "--keep-both"],
            ["conflicts", "resolve", "1", "--keep-both"],
        ] {
            #expect(throws: AgentCLIError.invalidArguments, "\(arguments)") { try AgentCLICommand(arguments) }
        }
    }

    @Test func everyCoreResultHasItsCode() async throws {
        let answers: [(KeepBothOutcome, String)] = [
            (.localChanged, "local_changed"), (.copyChanged, "copy_changed"), (.notOpen, "not_found"),
            (.unfinished, "download_unfinished"), (.notOwned, "not_ready"),
        ]
        for (outcome, code) in answers {
            let world = World()
            world.keepBothAnswer = .success(KeepBothResult(outcome: outcome, path: "a.pdf"))
            let response = await world.makeCLI().execute(["conflicts", "resolve", name, "--keep-both"])
            #expect(try cliCode(response) == code)
            #expect(response.exitCode == 1)
        }
    }

    @Test func nothingIsAskedOfTheEngineWithAgentsOff() async throws {
        let world = World()
        world.context.isAllowed = false
        for arguments in [["conflicts", "list"], ["conflicts", "resolve", name, "--keep-both"]] {
            #expect(try cliCode(await world.makeCLI().execute(arguments)) == "agent_access_disabled")
        }
        #expect(world.keepBothCalls.isEmpty)
    }

    @Test func theListIsOldestFirstAndNeedsAConfirmedFolder() async throws {
        let world = World()
        let older = UUID()
        world.openConflicts = [
            AgentCLIConflict(id: id, courseID: nil, path: "B/b.pdf", detectedAt: Date(timeIntervalSince1970: 60)),
            AgentCLIConflict(id: older, courseID: 1, path: "A/a.pdf", detectedAt: Date(timeIntervalSince1970: 0)),
        ]
        #expect(try cliCode(await world.makeCLI().execute(["conflicts", "list"])) == "not_ready")
        world.context.root = AgentCLIRoot(id: UUID(), path: "/synced")
        let items = try #require(try cliObject(await world.makeCLI().execute(["conflicts", "list"]))["items"] as? [[String: Any]])
        #expect(items.compactMap { $0["id"] as? String } == [PendingChoice.conflictID(older), name])
        #expect(items[0]["courseId"] as? String == "1" && items[1]["courseId"] is NSNull)
    }

    // MARK: Engine gates

    @Test func keepBothIsBusyDuringASyncAndASyncIsBusyDuringKeepBoth() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let cli = allow(h)
        let resolve = ["conflicts", "resolve", name, "--keep-both"]

        let run = RunGate()
        h.runner.script { _, _ in try await run.wait(); return FakeSyncRunner.progress() }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.until { $0.sync.isActive }
        #expect(try cliCode(await cli.execute(resolve)) == "busy")
        #expect(h.runner.resolutions.isEmpty)
        run.open()
        await h.until { $0.sync.recentRuns.count == 1 && !$0.sync.isActive }

        let gate = PlainGate()
        h.runner.holdResolve(gate)
        let first = Task { await cli.execute(resolve) }
        for await _ in h.runner.resolveHeld { break }
        #expect(h.snapshot.choices.resolvingID == name)
        #expect(h.engine.submit(.startSync(.all)) == .busy)
        #expect(try cliCode(await cli.execute(resolve)) == "busy")
        h.runner.holdResolve(nil)
        gate.open()
        #expect(await first.value.exitCode == 0)
        #expect(h.snapshot.choices.resolvingID == nil)
        #expect(h.runner.resolutions == [.keepBoth(id, dryRun: false)])
    }

    @Test func aDryRunTakesNothingOfTheEngine() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let generation = h.snapshot.generation
        let response = await allow(h).execute(["conflicts", "resolve", name, "--keep-both", "--dry-run"])
        #expect(response.exitCode == 0)
        #expect(h.runner.resolutions == [.keepBoth(id, dryRun: true)])
        #expect(h.snapshot.generation == generation)
    }

    @Test func anUnconfirmedFolderTakesNoKeepBoth() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        let code = try cliCode(await allow(h).execute(["conflicts", "resolve", name, "--keep-both"]))
        #expect(code == "not_ready" || code == "sign_in_expired")
        #expect(h.runner.resolutions.isEmpty)
    }

    // MARK: Over the real coordinator

    @Test func anAgentKeepsBothAndTheNextSyncHasNothingToDo() async throws {
        let real = try await RealRun.make(files: 1)
        defer { real.remove() }
        let h = real.harness
        await h.runToEnd(ends: 1)
        let folder = h.install.root.appendingPathComponent("Analisi I/Lezioni/Dispense")
        try Data("mine".utf8).write(to: folder.appendingPathComponent("file0.txt"))
        let theirs = RunUpstream.text(0, size: 8, version: 2)
        real.upstream.set(0, theirs)
        await h.runToEnd(ends: 2)
        let cli = allow(h)
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

        let items = try #require(try cliObject(await cli.execute(["conflicts", "list"]))["items"] as? [[String: Any]])
        #expect(items.count == 1)
        let conflict = try #require(items.first?["id"] as? String)
        #expect(items.first?["path"] as? String == "Analisi I/Lezioni/Dispense/file0.txt")
        #expect(items.first?["courseId"] as? String == "1")

        let planned = try cliObject(await cli.execute(["conflicts", "resolve", conflict, "--keep-both", "--dry-run"]))
        #expect(planned["copies"] as? [String] == ["Analisi I/Lezioni/Dispense/file0 (1).txt"])
        #expect(planned["dryRun"] as? Bool == true)
        #expect(try names() == ["file0.txt"])

        let done = try cliObject(await cli.execute(["conflicts", "resolve", conflict, "--keep-both"]))
        #expect(done["copies"] as? [String] == planned["copies"] as? [String])
        #expect(done["path"] as? String == "Analisi I/Lezioni/Dispense/file0.txt")
        #expect(real.contents(0) == "mine")
        #expect(try String(contentsOf: folder.appendingPathComponent("file0 (1).txt"), encoding: .utf8) == theirs)
        #expect(h.snapshot.choices.items.isEmpty)
        #expect(try cliCode(await cli.execute(["conflicts", "resolve", conflict, "--keep-both"])) == "not_found")

        let downloads = real.upstream.downloadCount
        await h.runToEnd(ends: 3)
        #expect(real.upstream.downloadCount == downloads)
        #expect(try names() == ["file0 (1).txt", "file0.txt"])
    }
}
