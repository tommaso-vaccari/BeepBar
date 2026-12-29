@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// Serves 10 bytes per file, each only once the test lets it.
private final class HeldFiles: @unchecked Sendable {
    let started = AsyncStream.makeStream(of: Void.self)
    private let gate = DispatchSemaphore(value: 0)

    /// Each request waits on its own delivery queue, so no test thread is blocked.
    var downloader: RemoteDownloader {
        RemoteDownloader(transport: FixtureHTTPTransport(response: { [started, gate] request in
            started.continuation.yield()
            gate.wait()
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "10"])!
            return (response, Data("0123456789".utf8))
        }))
    }

    func release(_ files: Int) { for _ in 0..<files { gate.signal() } }
}

/// An agent command on a Mac that has not opened its window (#823): the folder is `unverified`, so
/// the command makes the engine check it, through the course refresh, and waits.
@Suite(.timeLimit(.minutes(1)))
struct AgentCLIFolderTests {
    private let token = RunHarness.token

    private func allow(
        _ h: RunHarness, moodle: FakeMoodle = FakeMoodle(), downloads: URL = FileManager.default.temporaryDirectory,
        files: HeldFiles = HeldFiles()
    ) -> AgentCLI {
        h.install.fakes.settings.set(.bool(true), for: AgentCLI.allowedSettingsKey)
        return AgentCLI(
            engine: h.engine, database: h.install.database, downloadsFolder: downloads, logFile: nil,
            moodle: { _ in moodle }, downloader: { _ in files.downloader })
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

    // MARK: A check that ends during a download (#852)

    /// A download of two files under way in a folder still `unverified`: the check outlasted its time limit.
    private struct HeldDownload {
        let h: RunHarness
        let files = HeldFiles()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cli-\(UUID().uuidString)", isDirectory: true)
        var command: Task<AgentCLIResponse, Never>!

        /// Every PDF under `folder`.
        func pdfs(in folder: URL) -> [String] {
            (FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []).filter { $0.hasSuffix(".pdf") }
        }

        func remove() {
            files.release(2)
            try? FileManager.default.removeItem(at: folder)
            h.remove()
        }
    }

    private func heldDownload() async throws -> HeldDownload {
        let h = try await RunHarness.make(confirm: false, withAccess: true) {
            $0.api.answer(RunHarness.token, .success([remoteCourse(1, "Analisi")]), hold: true)
        }
        var download = HeldDownload(h: h)
        let moodle = FakeMoodle()
        let names = ["a.pdf", "b.pdf"]
        moodle.contents[1] = RemoteCourseContents(sections: [], issueCount: 0, pageFiles: names.map { pageFile($0) })
        let cli = allow(h, moodle: moodle, downloads: download.folder, files: download.files)
        let ids = names.map { MaterialCatalog.shortID(courseID: 1, moduleID: 5, identity: "1:5:/:\($0)") }
        download.command = Task { await cli.execute(["download"] + ids + ["--wait"]) }
        await h.install.fakes.clock.waitForSleepers(1)
        h.install.fakes.clock.advance(by: BeepbarEngine.agentFolderCheckLimit)
        for await _ in download.files.started.stream { break }
        #expect(h.snapshot.root.state == .unverified && h.snapshot.root.readOnlyUserID == nil)
        return download
    }

    @Test func aCheckThatEndsDuringADownloadLetsItFinish() async throws {
        let download = try await heldDownload()
        defer { download.remove() }
        download.h.install.api.release(token)
        await download.h.until { $0.root.state == .authorized }
        download.files.release(2)
        let response = await download.command.value
        #expect(response.exitCode == 0, "\(String(decoding: response.json, as: UTF8.self))")
        #expect(try cliObject(response)["state"] as? String == "done")
        #expect(download.pdfs(in: download.folder).count == 2)
    }

    /// The download started with no authorized folder, and still belongs to the one configured then.
    @Test func anotherFolderAuthorizedDuringADownloadStopsIt() async throws {
        let download = try await heldDownload()
        defer { download.remove() }
        let h = download.h
        let other = h.install.root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(h.engine.submit(.setRoot(other.path)) == .ok)
        h.install.api.release(token)
        await h.until { $0.settings.rootPath == other.path && $0.root.state == .authorized }
        download.files.release(2)
        let response = await download.command.value
        #expect(try cliObject(response)["state"] as? String == "cancelled")
        #expect(response.exitCode == 4)
        #expect(download.pdfs(in: download.folder) == [])
        #expect(download.pdfs(in: h.install.root) == [])
    }
}
