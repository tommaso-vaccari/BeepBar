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

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("beepbar-adapter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
