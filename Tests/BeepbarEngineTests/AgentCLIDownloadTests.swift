@testable import BeepbarCore  // the downloader's transport seam, `MaterialCatalog.shortID`
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<Result>(_ body: (inout Value) -> Result) -> Result { lock.withLock { body(&value) } }
}

private final class Unreachable: FixtureHTTPProtocol, @unchecked Sendable {
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
    }
}

/// Drops the connection after 4 of the 10 bytes.
private final class CutShort: FixtureHTTPProtocol, @unchecked Sendable {
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "10"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("0123".utf8))
        client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
    }
}

/// Sends 4 of the 10 bytes and then nothing: the transfer ends only if it is cancelled.
private final class Stalled: FixtureHTTPProtocol, @unchecked Sendable {
    static let started = AsyncStream.makeStream(of: Void.self)
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "10"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("0123".utf8))
        Self.started.continuation.yield()
    }
}

private func materialID(_ name: String) -> String {
    MaterialCatalog.shortID(courseID: 1, moduleID: 5, identity: "1:5:/:\(name)")
}

/// A world whose course 1 has these page files.
private func makeWorld(_ names: [String], size: Int64 = 10) -> World {
    let world = World()
    world.moodle.contents[1] = RemoteCourseContents(sections: [], issueCount: 0, pageFiles: names.map { pageFile($0, size: size) })
    return world
}

private func items(_ response: AgentCLIResponse) throws -> [[String: Any]] {
    try #require(try cliObject(response)["items"] as? [[String: Any]])
}

@Suite(.timeLimit(.minutes(1)))
struct AgentCLIDownloadTests {
    @Test func downloadsIntoItsOwnFolderAndLogsWithoutSecrets() async throws {
        let world = makeWorld(["a.pdf", "b.pdf"])
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let cli = world.makeCLI()
        let response = await cli.execute(["download", materialID("a.pdf"), materialID("b.pdf"), "--wait"])
        #expect(response.exitCode == 0)
        #expect(try cliObject(response)["state"] as? String == "done")
        let paths = try items(response).compactMap { $0["path"] as? String }
        #expect(paths.count == 2)
        #expect(paths.allSatisfy { $0.contains("polimi") && $0.contains("Course 1") && $0.contains("Esami") })
        #expect(paths.allSatisfy { FileManager.default.fileExists(atPath: $0) })
        let log = try String(contentsOf: world.logFile, encoding: .utf8)
        #expect(log.contains("download_finished") && log.contains(materialID("a.pdf")))
        #expect(!log.contains("secret-token") && !log.contains("pluginfile") && !log.contains("Esami"))
        let permissions = try FileManager.default.attributesOfItem(atPath: world.logFile.path)[.posixPermissions] as? Int
#if !os(Windows)
        #expect(permissions == 0o600)
#endif
        // The same file again is found where it already is.
        let again = await cli.execute(["download", materialID("a.pdf"), "--wait"])
        #expect(try items(again).first?["status"] as? String == "already_present")
        #expect(world.downloads.count == 2)
    }

    @Test func dryRunChangesNothing() async throws {
        let world = makeWorld(["a.pdf"])
        let response = await world.makeCLI().execute(["download", materialID("a.pdf"), "--dry-run"])
        #expect(try cliObject(response)["dryRun"] as? Bool == true)
        #expect(try cliObject(response)["bytes"] as? Int == 10)
        #expect(try items(response).first?["status"] as? String == "planned")
        #expect(world.downloads.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: world.exports.appendingPathComponent("files").path))
    }

    @Test func unknownIDsAndOtherCoursesStopTheRequest() async throws {
        let world = makeWorld(["a.pdf"])
        let cli = world.makeCLI()
        #expect(try cliCode(await cli.execute(["download", "m:1:5:0000000000000000", "--wait"])) == "not_found")
        #expect(try cliCode(await cli.execute(["download", "m:9:5:0000000000000000"])) == "not_enrolled")
        #expect(world.downloads.isEmpty)
    }

    @Test func aSignOutStopsTheExportBeforeTheNextFile() async throws {
        let world = makeWorld(["a.pdf", "b.pdf", "c.pdf"])
        defer { try? FileManager.default.removeItem(at: world.exports) }
        world.duringDownload = { world.context.account = .notConnected }
        let cli = world.makeCLI()
        let response = await cli.execute(["download", materialID("a.pdf"), materialID("b.pdf"), materialID("c.pdf"), "--wait"])
        #expect(try cliCode(response) == "state_changed")
        #expect(world.downloads.count == 1)
        let files = world.exports.appendingPathComponent("files")
        let left = FileManager.default.enumerator(atPath: files.path)?.compactMap { $0 as? String }.filter { $0.hasSuffix(".pdf") }
        #expect(left == [])
    }

    @Test func anAccountChangeCancelsTheTransferInProgress() async throws {
        let world = makeWorld(["a.pdf", "b.pdf"])
        defer { try? FileManager.default.removeItem(at: world.exports) }
        world.brokenDownloader = RemoteDownloader(transport: FixtureHTTPTransport(Stalled.self))
        let cli = world.makeCLI()
        let waiting = Task { await cli.execute(["download", materialID("a.pdf"), materialID("b.pdf"), "--wait"]) }
        var started = Stalled.started.stream.makeAsyncIterator()
        await started.next()
        // The same account and site: nothing is touched.
        await cli.accountChanged()
        #expect(await cli.operations.map(\.state) == ["running"])
        let task = try #require(await cli.operations.first?.task)
        let files = world.exports.appendingPathComponent("files")
        /// Every file under the export folder, hidden ones included.
        func written() -> [String] {
            (FileManager.default.enumerator(atPath: files.path)?.compactMap { $0 as? String } ?? []).filter {
                var isFolder: ObjCBool = false
                return FileManager.default.fileExists(atPath: files.appendingPathComponent($0).path, isDirectory: &isFolder)
                    && !isFolder.boolValue
            }
        }
        // The transfer's stage, so that finding nothing afterwards means something.
        #expect(written().count == 1)
        world.context.account = .notConnected
        world.context.accountEpoch = 2
        await cli.accountChanged()
        // No further command and no answer from the server: the event alone ends it.
        await task.value
        let response = await waiting.value
        #expect(try cliCode(response) == "state_changed")
        #expect(response.exitCode == 4)
        #expect(await cli.operations.isEmpty)
        #expect(written() == [])
    }

    @Test func theDownloadFolderStaysOutOfTheSyncFolder() async throws {
        let world = makeWorld(["a.pdf"])
        defer { try? FileManager.default.removeItem(at: world.exports) }
        try FileManager.default.createDirectory(at: world.exports, withIntermediateDirectories: true)
        world.context.configuredRootPath = world.exports.path
        let response = await world.makeCLI().execute(["download", materialID("a.pdf")])
        #expect(try cliCode(response) == "destination_refused")
        #expect(world.downloads.isEmpty)
    }

    @Test func theDaysBytesAreBounded() async throws {
        let world = makeWorld(["a.pdf"])
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let cli = world.makeCLI()
        _ = await cli.execute(["download", materialID("a.pdf"), "--wait"])
        let recorded = try #require(world.usageRecords)
        #expect(String(decoding: recorded, as: UTF8.self).contains("10"))
        // Fill the day, then ask for a file that is not there yet.
        world.usageRecords = Data(#"[{"at":0,"bytes":5368709120}]"#.utf8)
        try FileManager.default.removeItem(at: world.exports.appendingPathComponent("files"))
        #expect(try cliCode(await cli.execute(["download", materialID("a.pdf")])) == "limit_exceeded")
        world.advance(86_401)
        #expect(await cli.execute(["download", materialID("a.pdf"), "--wait"]).exitCode == 0)
    }

    /// The bytes of each usage entry, as the CLI saved them.
    private func used(_ world: World) throws -> [Int] {
        let data = try #require(world.usageRecords)
        let entries = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return entries.compactMap { $0["bytes"] as? Int }
    }

    @Test func bytesAreChargedBeforeTheFirstOneArrives() async throws {
        let world = makeWorld(["a.pdf", "b.pdf"])
        defer { try? FileManager.default.removeItem(at: world.exports) }
        // What a quit at this point would leave behind.
        let atFirstByte = Locked<Data?>(nil)
        world.duringDownload = { atFirstByte.withLock { $0 = $0 ?? world.usageRecords } }
        _ = await world.makeCLI().execute(["download", materialID("a.pdf"), materialID("b.pdf"), "--wait"])
        let saved = try #require(atFirstByte.withLock { $0 })
        #expect(String(decoding: saved, as: UTF8.self).contains("\"bytes\":20"))
        #expect(try used(world) == [20])
    }

    @Test func whatWasNeverTransferredIsGivenBack() async throws {
        let world = makeWorld(["a.pdf", "b.pdf", "c.pdf"])
        defer { try? FileManager.default.removeItem(at: world.exports) }
        world.duringDownload = { world.context.account = .notConnected }
        _ = await world.makeCLI().execute(["download", materialID("a.pdf"), materialID("b.pdf"), materialID("c.pdf"), "--wait"])
        // The first file crossed the network, though it was not kept; the other two never started.
        #expect(try used(world) == [10])
    }

    @Test func attemptsThatNeverConnectCostNothing() async throws {
        let world = makeWorld(["a.pdf", "b.pdf"])
        defer { try? FileManager.default.removeItem(at: world.exports) }
        world.brokenDownloader = RemoteDownloader(transport: FixtureHTTPTransport(Unreachable.self))
        let response = await world.makeCLI().execute(["download", materialID("a.pdf"), materialID("b.pdf"), "--wait"])
        #expect(try items(response).compactMap { $0["error"] as? String } == ["offline", "offline"])
        #expect(try used(world) == [])
    }

    @Test func aTransferCutShortCostsWhatArrived() async throws {
        let world = makeWorld(["a.pdf"])
        defer { try? FileManager.default.removeItem(at: world.exports) }
        world.brokenDownloader = RemoteDownloader(transport: FixtureHTTPTransport(CutShort.self))
        _ = await world.makeCLI().execute(["download", materialID("a.pdf"), "--wait"])
        #expect(try used(world) == [4])
    }

    @Test func aFileTooBigForAnOperationIsRefused() async throws {
        let world = makeWorld(["a.pdf", "b.pdf"], size: 600_000_000)
        let response = await world.makeCLI().execute(["download", materialID("a.pdf"), materialID("b.pdf")])
        #expect(try cliCode(response) == "limit_exceeded")
        #expect(world.downloads.isEmpty)
    }

    @Test func aSyncedUnchangedFileIsNotDownloadedAndTheDatabaseIsNotWritten() async throws {
        let world = makeWorld(["a.pdf"])
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let folder = world.exports.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("0123456789".utf8).write(to: folder.appendingPathComponent("a.pdf"))
        let database = try SyncDatabase(url: world.exports.appendingPathComponent("sync.sqlite"), durability: .unflushed)
        try await database.migrate()
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: folder.path)
        let remoteID = "1:5:/:a.pdf"
        let hash = "84d89877f0d4041efb6bf91a16f0248f2fd573e6af05c19f96bedb9f882f7882"
        try await database.upsertBaseline(rootID: rootID, baseline: Baseline(
            remoteID: remoteID, relativePath: try RelativePath("a.pdf"), sha256: hash, remoteRevision: "r"))
        world.context.root = AgentCLIRoot(id: rootID, path: folder.path)
        world.context.configuredRootPath = folder.path
        world.synced = try await database.baselines(rootID: rootID)
        world.registered = try await database.registeredRootPaths()
        let before = try await database.baselines(rootID: rootID)

        let response = await world.makeCLI().execute(["download", materialID("a.pdf"), "--wait"])

        #expect(try items(response).first?["status"] as? String == "already_present")
        #expect(try items(response).first?["path"] as? String == folder.appendingPathComponent("a.pdf").path)
        #expect(world.downloads.isEmpty)
        #expect(try await database.baselines(rootID: rootID) == before)
    }

    @Test func operationsAreListedAndForgottenWithTheAccount() async throws {
        let world = makeWorld(["a.pdf"])
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let cli = world.makeCLI()
        let first = try cliObject(await cli.execute(["download", materialID("a.pdf"), "--wait"]))
        let id = try #require(first["operationId"] as? String)
        #expect(try items(await cli.execute(["operations"])).compactMap { $0["operationId"] as? String } == [id])
        #expect(await cli.execute(["operations", id, "--wait"]).exitCode == 0)
        world.context.accountEpoch = 2
        _ = await cli.execute(["materials", "--course", "1"])
        #expect(try cliCode(await cli.execute(["operations", id])) == "not_found")
    }
}
