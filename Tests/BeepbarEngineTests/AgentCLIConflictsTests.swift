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
        #expect(try AgentCLICommand(["conflicts", "list"]) == .listConflicts(AgentCLIPaging(offset: 0, limit: 50)))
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
            (.localChanged(), "local_changed"), (.copyChanged(), "copy_changed"), (.notOpen, "not_found"),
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

    @Test func theListIsPaged() async throws {
        let world = World()
        world.context.root = AgentCLIRoot(id: UUID(), path: "/synced")
        world.openConflicts = (0..<3).map {
            AgentCLIConflict(id: UUID(), courseID: nil, path: "\($0).pdf", detectedAt: Date(timeIntervalSince1970: Double($0)))
        }
        let cli = world.makeCLI()
        func page(_ arguments: [String]) async throws -> (paths: [String], total: Int?, next: Int?) {
            let object = try cliObject(await cli.execute(["conflicts", "list"] + arguments))
            let items = try #require(object["items"] as? [[String: Any]])
            return (items.compactMap { $0["path"] as? String }, object["total"] as? Int, object["nextOffset"] as? Int)
        }
        let first = try await page(["--limit", "2"])
        #expect(first.paths == ["0.pdf", "1.pdf"] && first.total == 3 && first.next == 2)
        let last = try await page(["--offset", "2", "--limit", "2"])
        #expect(last.paths == ["2.pdf"] && last.total == 3 && last.next == nil)
        #expect(try await page(["--offset", "9"]).paths.isEmpty)
        for arguments in [["--limit", "0"], ["--limit", "201"], ["--offset", "-1"], ["--limit", "1", "--limit", "1"], ["--offset"]] {
            #expect(throws: AgentCLIError.invalidArguments, "\(arguments)") { try AgentCLICommand(["conflicts", "list"] + arguments) }
        }
    }

    @Test(arguments: ["local_changed", "copy_changed"])
    func aConflictLeftOpenNamesTheCopiesThatStay(_ code: String) async throws {
        let world = World()
        let copy = try RelativePath("Course/notes (1).txt")
        let outcome: KeepBothOutcome = code == "local_changed" ? .localChanged(copies: [copy]) : .copyChanged(copies: [copy])
        world.keepBothAnswer = .success(KeepBothResult(outcome: outcome, path: "Course/notes.txt"))
        let error = try #require(try cliObject(await world.makeCLI().execute(["conflicts", "resolve", name, "--keep-both"]))["error"] as? [String: Any])
        #expect(error["code"] as? String == code)
        #expect(error["copies"] as? [String] == [copy.value])
    }

    @Test(arguments: [false, true])
    func anAccountChangeDuringKeepBothDoesNotDenyWhatWasWritten(_ dryRun: Bool) async throws {
        let world = World()
        world.keepBothAnswer = .success(KeepBothResult(outcome: .kept(copies: []), path: "a.pdf", alsoClosed: ["conflict-other"]))
        world.duringKeepBoth = { world.context.accountEpoch = 2 }
        let response = await world.makeCLI().execute(["conflicts", "resolve", name, "--keep-both"] + (dryRun ? ["--dry-run"] : []))
        if dryRun {
            #expect(try cliCode(response) == "state_changed")
        } else {
            #expect(response.exitCode == 0)
            #expect(try cliObject(response)["alsoClosed"] as? [String] == ["conflict-other"])
        }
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

    @Test(arguments: [false, true])
    func aKeepBothAfterAQuitWasRequestedWritesNothing(_ dryRun: Bool) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let epoch = h.snapshot.account.accountEpoch

        await #expect(throws: AgentCLIError.stateChanged) {
            _ = try await h.engine.keepBothRightAfterAQuitRequest(id, accountEpoch: epoch, dryRun: dryRun)
        }

        #expect(h.runner.resolutions.isEmpty)
        await h.until { $0.isShutDown }
    }

    @Test(arguments: [false, true])
    func aKeepBothAfterAFolderChangeWasAcceptedIsBusy(_ dryRun: Bool) async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let other = h.install.root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let epoch = h.snapshot.account.accountEpoch

        await #expect(throws: AgentCLIError.busy) {
            _ = try await h.engine.keepBothRightAfterChoosing(other.path, id, accountEpoch: epoch, dryRun: dryRun)
        }

        #expect(h.runner.resolutions.isEmpty)
        await h.until { $0.settings.rootPath == other.path && !$0.courses.isLoading }
    }

    /// The command has the folder checked (#823), and another account's stays refused.
    @Test func anUnconfirmedFolderTakesNoKeepBoth() async throws {
        let h = try await RunHarness.make(confirm: false) {
            $0.api.answer(RunHarness.token, userID: 2, .success([remoteCourse(1, "Analisi")]))
        }
        defer { h.remove() }
        let code = try cliCode(await allow(h).execute(["conflicts", "resolve", name, "--keep-both"]))
        #expect(code == "not_ready")
        #expect(h.runner.resolutions.isEmpty)
    }

    // MARK: Limit and notice

    private func open(_ h: RunHarness, _ choices: [PendingChoice]) {
        h.runner.setChoices(choices)
    }

    private func run(_ cli: AgentCLI, _ conflict: UUID, dryRun: Bool = false) async -> AgentCLIResponse {
        await cli.execute(["conflicts", "resolve", PendingChoice.conflictID(conflict), "--keep-both"] + (dryRun ? ["--dry-run"] : []))
    }

    @Test func twentyConflictsAnHourAreClosedAndTheWindowSlides() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let cli = allow(h)
        let clock = h.install.fakes.clock
        open(h, [EngineChoicesTests.conflict(id)])

        for _ in 0..<10 { #expect(await run(cli, id).exitCode == 0) }
        clock.advance(by: 600)
        for _ in 0..<10 { #expect(await run(cli, id).exitCode == 0) }
        for dryRun in [false, true] {
            let refused = await run(cli, id, dryRun: dryRun)
            #expect(try cliCode(refused) == "rate_limited")
            #expect((try cliObject(refused)["error"] as? [String: Any])?["retryAfter"] as? Int == 3_000)
        }
        #expect(h.runner.resolutions.count == 20)

        clock.advance(by: 2_999)
        #expect(try cliCode(await run(cli, id)) == "rate_limited")
        clock.advance(by: 1)
        for _ in 0..<10 { #expect(await run(cli, id).exitCode == 0) }
        #expect(try cliCode(await run(cli, id)) == "rate_limited")
    }

    @Test func everyConflictOfAFileCounts() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let cli = allow(h)
        let others = [UUID(), UUID()]
        open(h, ([id] + others).map { EngineChoicesTests.conflict($0) })

        let closed = try cliObject(await run(cli, id))["alsoClosed"] as? [String]
        #expect(closed.map(Set.init) == Set(others.map { PendingChoice.conflictID($0) }))
        for _ in 0..<5 { #expect(await run(cli, id).exitCode == 0) }

        #expect(try cliCode(await run(cli, id)) == "rate_limited", "18 closed, and 3 more would pass 20")
        #expect(h.runner.resolutions.count == 6)
    }

    @Test func dryRunsAndRefusedAttemptsDoNotCount() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let cli = allow(h)
        open(h, [EngineChoicesTests.conflict(id)])

        h.runner.setKeepBothOutcome(.localChanged())
        for _ in 0..<25 { #expect(try cliCode(await run(cli, id)) == "local_changed") }
        h.runner.setKeepBothOutcome(.kept(copies: []))
        for _ in 0..<25 { #expect(await run(cli, id, dryRun: true).exitCode == 0) }

        #expect(await run(cli, id).exitCode == 0)
    }

    @Test func resolutionsCloseTogetherRaiseOneNotice() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let cli = allow(h)
        let clock = h.install.fakes.clock
        let second = UUID()
        open(h, [EngineChoicesTests.conflict(id), EngineChoicesTests.conflict(second, "NAML/b.pdf")])

        #expect(await run(cli, id).exitCode == 0)
        await clock.waitForSleepers(1)
        #expect(h.items.isEmpty)
        #expect(await run(cli, second).exitCode == 0)
        clock.advance(by: AgentResolutionRuntime.noticeDelay)
        await h.until { !$0.notifications.items.isEmpty }

        #expect(h.items.map(\.kind) == [.agentKeptBoth])
        #expect(h.items.first?.body == BilingualText("Un agente ha tenuto entrambe le versioni di 2 file.", "An agent kept both versions of 2 files."))

        // A later one is a notice of its own, naming the file and the course.
        #expect(await run(cli, id).exitCode == 0)
        await clock.waitForSleepers(1)
        clock.advance(by: AgentResolutionRuntime.noticeDelay)
        await h.until { $0.notifications.items.count == 2 }
        let course = try #require(h.snapshot.courses.courses.first { $0.id == 1 }?.displayName)
        #expect(h.items.last?.body == NotificationCopy.agentKeptBoth(file: "lezione-2.pdf", course: course))
    }

    @Test func aQuitQueuesTheNoticeStillBeingGathered() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let cli = allow(h)
        open(h, [EngineChoicesTests.conflict(id)])
        #expect(await run(cli, id).exitCode == 0)

        #expect(h.engine.requestShutdown(), "a quitting host waits for it")
        await h.until { $0.isShutDown }

        #expect(h.items.map(\.kind) == [.agentKeptBoth])
    }

    @Test func aSignOutDiscardsTheNoticeStillBeingGathered() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let cli = allow(h)
        open(h, [EngineChoicesTests.conflict(id)])
        #expect(await run(cli, id).exitCode == 0)

        #expect(h.engine.submit(.signOut) == .ok)
        await h.until { $0.account.state == .notConnected }
        // A quit queues whatever is still being gathered, so this needs no wait for the 30 seconds.
        h.engine.requestShutdown()
        await h.until { $0.isShutDown }

        #expect(h.items.isEmpty, "one account's files are not told to the next")
    }

    @Test func withNotificationsOffNoNoticeIsRaised() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let cli = allow(h)
        open(h, [EngineChoicesTests.conflict(id)])
        await h.run(.updateSettings([.notificationsEnabled(false)]))

        #expect(await run(cli, id).exitCode == 0)

        #expect(!h.engine.requestShutdown(), "nothing is waiting to be said")
        await h.until { $0.isShutDown }
        #expect(h.items.isEmpty)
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

/// On the actor with no suspension in between, so the engine cannot have run the command it
/// has just accepted when the keep-both is asked.
extension BeepbarEngine {
    fileprivate func keepBothRightAfterAQuitRequest(_ id: UUID, accountEpoch: UInt64, dryRun: Bool) async throws -> KeepBothResult {
        requestShutdown()
        return try await agentKeepBoth(id, accountEpoch: accountEpoch, dryRun: dryRun)
    }

    fileprivate func keepBothRightAfterChoosing(_ path: String, _ id: UUID, accountEpoch: UInt64, dryRun: Bool) async throws -> KeepBothResult {
        _ = submit(.setRoot(path))
        return try await agentKeepBoth(id, accountEpoch: accountEpoch, dryRun: dryRun)
    }
}
