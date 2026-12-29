@testable import BeepbarApp
import BeepbarCore
import BeepbarEngine
import Foundation
import os
import Testing

struct EngineAdapterTests {
    @Test func powerIsReadAtEachUse() {
        let low = OSAllocatedUnfairLock(initialState: false)
        let power = MacPowerStatus(lowPowerMode: { low.withLock { $0 } })
        #expect(!power.isLowPower)
        low.withLock { $0 = true }
        #expect(power.isLowPower)
    }

    @Test func logLevelsMapToUnifiedLogTypes() {
        let written = OSAllocatedUnfairLock(initialState: [(OSLogType, String)]())
        let log = MacEngineLog(write: { type, message in written.withLock { $0.append((type, message)) } })
        for level in [LogLevel.debug, .info, .warning, .error] { log.log(level, "m\(level.rawValue)") }
        let entries = written.withLock { $0 }
        #expect(entries.map(\.0) == [.debug, .default, .error, .error])
        #expect(entries.map(\.1) == ["m0", "m1", "m2", "m3"])
    }

    @Test func aPlainFolderKeepsItsPathAndHasNoBookmark() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let resolved = folder.resolvingSymlinksInPath().path

        let root = try await MacRootAccess().resolve(pickedPath: resolved + "/")

        #expect(root == AccessibleRoot(path: resolved))
    }

    @Test func aSymlinkResolvesAndKeepsThePickedPathToFindAnOlderRoot() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)

        let root = try await MacRootAccess().resolve(pickedPath: link.path)

        #expect(root == AccessibleRoot(path: folder.resolvingSymlinksInPath().path, legacyPath: link.standardizedFileURL.path))

        // A root registered under the picked path, before paths were resolved, keeps its id.
        let database = try SyncDatabase(url: base.appendingPathComponent("sync.sqlite"))
        let id = UUID()
        try await database.registerRoot(id: id, canonicalPath: link.standardizedFileURL.path)
        let services = EngineRootServices(database: database, gate: RootOperationGate())
        #expect(try await services.scopes.adoptRoot(root) == id)
    }

    @Test func priorAccountReadsWhat4xRecordedNextToTheDatabase() async throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let directory = WeBeepAuthenticationController.installedDatabaseDirectory(applicationSupport: support)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data(#"{"version":1,"siteID":"polimi","accountID":7}"#.utf8)
            .write(to: directory.appendingPathComponent("materials-accepted-account-v1.json"))
        let before = try contents(of: support)

        let prior = MacPriorAccount.provider(applicationSupport: { support })()

        #expect(prior == PriorAccount(siteID: "polimi", accountID: 7))
        #expect(try contents(of: support) == before)
    }

    @Test func priorAccountIsUnknownAndNothingIsCreatedWhenItCannotBeRead() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let provider = MacPriorAccount.provider(applicationSupport: { support })

        #expect(provider() == nil)
        #expect(try contents(of: support).isEmpty)

        let directory = WeBeepAuthenticationController.installedDatabaseDirectory(applicationSupport: support)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let file = directory.appendingPathComponent("materials-accepted-account-v1.json")
        try Data("not json".utf8).write(to: file)
        #expect(provider() == nil)

        try Data(#"{"version":1,"siteID":"polimi","accountID":7}"#.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(provider() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [file.lastPathComponent])

        #expect(MacPriorAccount.provider(applicationSupport: { throw CocoaError(.fileNoSuchFile) })() == nil)
    }

    /// Every entry below `url` with its modification date: a write or a new file changes it.
    private func contents(of url: URL) throws -> [String: Date] {
        var entries: [String: Date] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: url.path) {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(path).path)
            entries[path] = attributes[.modificationDate] as? Date
        }
        return entries
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("beepbar-adapter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
