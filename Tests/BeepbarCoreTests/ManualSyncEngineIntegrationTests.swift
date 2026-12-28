import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BeepbarCore

@Suite(.serialized) struct ManualSyncEngineIntegrationTests {
    @Test func preservesLocalEditWhenRemoteDidNotChange() async throws {
        let fixture = try await Fixture(remoteData: Data("base".utf8))
        defer { fixture.remove() }
        let engine = fixture.engine()
        #expect(try await engine.sync(file: fixture.file(revision: "1"), destination: fixture.path, token: "token") == .installedNew)

        try Data("local edit".utf8).write(to: fixture.destination)
        #expect(try await engine.sync(file: fixture.file(revision: "1"), destination: fixture.path, token: "token") == .preservedLocal)
        #expect(try Data(contentsOf: fixture.destination) == Data("local edit".utf8))
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: "file")?.remoteRevision == "1")
    }

    @Test func catchesUpBaselineRevisionWhenOnlyLocalCopyChanged() async throws {
        let fixture = try await Fixture(remoteData: Data("base".utf8))
        defer { fixture.remove() }
        let engine = fixture.engine()
        #expect(try await engine.sync(file: fixture.file(revision: "1"), destination: fixture.path, token: "token") == .installedNew)
        let installed = try await fixture.database.baseline(rootID: fixture.rootID, remoteID: "file")
        try Data("local edit".utf8).write(to: fixture.destination)

        // WeBeep bumped the revision but republished identical bytes: one download settles it.
        #expect(try await engine.sync(file: fixture.file(revision: "2"), destination: fixture.path, token: "token") == .preservedLocal)
        #expect(try Data(contentsOf: fixture.destination) == Data("local edit".utf8))
        let caughtUp = try await fixture.database.baseline(rootID: fixture.rootID, remoteID: "file")
        #expect(caughtUp?.remoteRevision == "2")
        #expect(caughtUp?.sha256 == installed?.sha256)
        #expect(caughtUp?.relativePath == fixture.path)
        let downloadsSoFar = fixture.downloadCount
        #expect(downloadsSoFar == 2)

        // The next run must recognise the caught-up baseline and download nothing.
        #expect(try await engine.sync(file: fixture.file(revision: "2"), destination: fixture.path, token: "token") == .preservedLocal)
        #expect(fixture.downloadCount == downloadsSoFar)
        #expect(try Data(contentsOf: fixture.destination) == Data("local edit".utf8))
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: "file")?.remoteRevision == "2")
    }

    @Test func recordsOneConflictAndKeepsLocalWhenBothVersionsChange() async throws {
        let fixture = try await Fixture(remoteData: Data("base".utf8))
        defer { fixture.remove() }
        let engine = fixture.engine()
        #expect(try await engine.sync(file: fixture.file(revision: "1"), destination: fixture.path, token: "token") == .installedNew)
        try Data("local edit".utf8).write(to: fixture.destination)
        IntegrationDownloadProtocol.data = Data("remote edit".utf8)

        let result = try await engine.sync(file: fixture.file(revision: "2"), destination: fixture.path, token: "token")
        guard case .conflict = result else { Issue.record("expected conflict"); return }
        #expect(try Data(contentsOf: fixture.destination) == Data("local edit".utf8))
        let firstConflicts = try await fixture.database.conflicts(rootID: fixture.rootID)
        #expect(firstConflicts.count == 1)
        #expect(try await engine.sync(file: fixture.file(revision: "2"), destination: fixture.path, token: "token") == .skipped("conflitto già aperto"))
        let secondConflicts = try await fixture.database.conflicts(rootID: fixture.rootID)
        #expect(secondConflicts.count == 1)

        let suite = "ManualSyncEngineIntegrationTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let notifications = NotificationDeduplicationStore(defaults: defaults, prefix: "test")
        #expect(notifications.shouldNotify(condition: "conflicts", fingerprint: NotificationFingerprint.conflicts(firstConflicts), now: .now))
        #expect(!notifications.shouldNotify(condition: "conflicts", fingerprint: NotificationFingerprint.conflicts(secondConflicts), now: .now.addingTimeInterval(1)))
    }

    @Test func leavesLocalAndBaselineUntouchedAfter404() async throws {
        let fixture = try await Fixture(remoteData: Data("base".utf8))
        defer { fixture.remove() }
        let engine = fixture.engine()
        #expect(try await engine.sync(file: fixture.file(revision: "1"), destination: fixture.path, token: "token") == .installedNew)
        IntegrationDownloadProtocol.status = 404
        IntegrationDownloadProtocol.data = Data()

        await #expect(throws: RemoteDownloadError.transport(404)) {
            try await engine.sync(file: fixture.file(revision: "2"), destination: fixture.path, token: "token")
        }
        #expect(try Data(contentsOf: fixture.destination) == Data("base".utf8))
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: "file")?.remoteRevision == "1")
    }

    @Test func reinstallsRemoteWhenTrackedLocalFileWasDeleted() async throws {
        let fixture = try await Fixture(remoteData: Data("base".utf8))
        defer { fixture.remove() }
        let engine = fixture.engine()
        #expect(try await engine.sync(file: fixture.file(revision: "1"), destination: fixture.path, token: "token") == .installedNew)
        try FileManager.default.removeItem(at: fixture.destination)
        IntegrationDownloadProtocol.data = Data("remote v2".utf8)

        #expect(try await engine.sync(file: fixture.file(revision: "2"), destination: fixture.path, token: "token") == .installedNew)
        #expect(try Data(contentsOf: fixture.destination) == Data("remote v2".utf8))
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: "file")?.remoteRevision == "2")
    }

    /// An install that fails after it was journaled, here because the course folder refuses new
    /// entries, leaves a pending row and no download: the engine discards the staged copy on the
    /// error. No crash is needed. That row used to stay unresolved at the next launch and block
    /// every sync behind "Intervento richiesto"; recovery now drops it and the next sync installs
    /// the file as usual.
    @Test func installFailingAfterItWasJournaledDoesNotBlockLaterSyncs() async throws {
        let fixture = try await Fixture(remoteData: Data("base".utf8))
        defer { fixture.remove() }
        let course = fixture.destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: course, withIntermediateDirectories: true)
        try setWritable(course, false)
        defer { try? setWritable(course, true) }
        let engine = fixture.engine()
        await #expect(throws: (any Error).self) {
            _ = try await engine.sync(file: fixture.file(revision: "1"), destination: fixture.path, token: "token")
        }
        #expect(try await fixture.database.pendingOperations().count == 1, "precondition: the install failed after journaling")
        try setWritable(course, true)

        let report = try await RecoveryCoordinator(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.store).recover()

        #expect(report.unresolved.isEmpty)
        #expect(try await fixture.database.pendingOperations().isEmpty)
        #expect(try await engine.sync(file: fixture.file(revision: "1"), destination: fixture.path, token: "token") == .installedNew)
        #expect(try Data(contentsOf: fixture.destination) == Data("base".utf8))
    }

    #if os(Windows)
    /// The teacher updates a PDF that the student is reading. Nothing changes and the reason is
    /// "in use"; once the file is closed the next sync, in the same session, installs the update.
    /// The journal row of the first attempt used to stay until the next launch, and every sync
    /// before it failed on it with "Could not save the file".
    @Test func anUpdateToAFileOpenElsewhereInstallsOnceItIsClosed() async throws {
        let fixture = try await Fixture(remoteData: Data("base".utf8))
        defer { fixture.remove() }
        let engine = fixture.engine()
        #expect(try await engine.sync(file: fixture.file(revision: "1"), destination: fixture.path, token: "token") == .installedNew)
        IntegrationDownloadProtocol.data = Data("update".utf8)

        try await whileOpenElsewhere(fixture.destination, forWriting: false) {
            for _ in 0..<2 {
                await #expect(throws: FileStoreError.fileInUse) {
                    _ = try await engine.sync(file: fixture.file(revision: "2"), destination: fixture.path, token: "token")
                }
            }
        }
        #expect(try Data(contentsOf: fixture.destination) == Data("base".utf8))
        #expect(try await fixture.database.pendingOperations().isEmpty)
        #expect(fixture.stagedPartials().isEmpty)

        #expect(try await engine.sync(file: fixture.file(revision: "2"), destination: fixture.path, token: "token") == .installedReplacing)
        #expect(try Data(contentsOf: fixture.destination) == Data("update".utf8))
    }
    #endif

    @Test func loadsBaselinesForOneRootInOneSnapshot() async throws {
        let fixture = try await Fixture(remoteData: Data("base".utf8))
        defer { fixture.remove() }
        let engine = fixture.engine()
        #expect(try await engine.sync(file: fixture.file(revision: "1"), destination: fixture.path, token: "token") == .installedNew)

        let values = try await fixture.database.baselines(rootID: fixture.rootID)
        #expect(values.count == 1)
        #expect(values["file"]?.remoteRevision == "1")
        #expect(values["file"]?.relativePath == fixture.path)
    }

    /// After a successful install the download left no `.partial` in `.beepbar/staging` (the stage
    /// was renamed into place, not copied). Guards against a stage leaking on the success path (#250).
    @Test func successfulSyncLeavesNoPartialInStaging() async throws {
        let body = Data("import-leak-\(UUID().uuidString)".utf8)
        let fixture = try await Fixture(remoteData: body)
        defer { fixture.remove() }
        #expect(try await fixture.engine().sync(file: fixture.file(revision: "1"), destination: fixture.path, token: "token") == .installedNew)
        #expect(fixture.stagedPartials().isEmpty)
    }

    /// A body shorter than the reported size, with no Content-Length to catch it early, fails the
    /// transfer and its stage is removed from `.beepbar/staging` (#250).
    @Test func shortBodyFailsTheDownloadAndLeavesNoPartialInStaging() async throws {
        let body = Data("mismatch-leak-\(UUID().uuidString)".utf8)
        let fixture = try await Fixture(remoteData: body)
        defer { fixture.remove() }
        IntegrationDownloadProtocol.sendsContentLength = false
        await #expect(throws: RemoteDownloadError.invalidResponse) {
            try await fixture.engine().sync(file: fixture.file(revision: "1", size: 4096), destination: fixture.path, token: "token")
        }
        #expect(fixture.stagedPartials().isEmpty)
    }

    private final class Fixture {
        let root: URL
        let rootID = UUID()
        let database: SyncDatabase
        let store: FileStore
        let path = try! RelativePath("Course/material.txt")
        let destination: URL

        init(remoteData: Data) async throws {
            root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
            store = try FileStore(root: root)
            destination = root.appending(path: path.value)
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            IntegrationDownloadProtocol.status = 200
            IntegrationDownloadProtocol.data = remoteData
            IntegrationDownloadProtocol.requestCount = 0
            IntegrationDownloadProtocol.sendsContentLength = true
        }

        /// Stage files left in the store's staging directory (the root is private to this fixture).
        func stagedPartials() -> [String] {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: ".beepbar/staging").path)) ?? []
            return entries.filter { $0.hasSuffix(".partial") }
        }

        var downloadCount: Int { IntegrationDownloadProtocol.requestCount }

        func engine() -> ManualSyncEngine {
            return ManualSyncEngine(rootID: rootID, database: database, fileStore: store, downloader: RemoteDownloader(transport: FixtureHTTPTransport(IntegrationDownloadProtocol.self)), networkAccess: .unrestricted)
        }

        func file(revision: String, size: Int64? = nil) -> RemoteFileCandidate {
            RemoteFileCandidate(id: "file", courseID: 1, sectionID: 1, moduleID: 1, sectionName: "", moduleName: "", filename: "material.txt", remoteFilePath: "/", canonicalPluginPath: "/pluginfile.php/test", downloadURL: URL(string: "https://webeep.polimi.it/pluginfile.php/test")!, size: size ?? Int64(IntegrationDownloadProtocol.data.count), modifiedAt: nil, observedRevision: revision, isSupported: true)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}

private final class IntegrationDownloadProtocol: FixtureHTTPProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var data = Data()
    nonisolated(unsafe) static var requestCount = 0
    nonisolated(unsafe) static var sendsContentLength = true
    override func startLoading() {
        Self.requestCount += 1
        let headers = Self.sendsContentLength ? ["Content-Length": "\(Self.data.count)"] : [:]
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
