import Foundation
import Testing
@testable import BeepbarCore

struct SyncRootOwnershipTests {
    private struct Fixture {
        let folder: URL
        let url: URL
        let db: SyncDatabase
        let owner = SyncRootOwner(siteID: "polimi", userID: 1)!
        let otherUser = SyncRootOwner(siteID: "polimi", userID: 2)!
        let otherSite = SyncRootOwner(siteID: "unipd-stem", userID: 1)!

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("root-owner-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            url = folder.appendingPathComponent("state.sqlite")
            db = try SyncDatabase(url: url)
        }

        func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
        func remove() { try? FileManager.default.removeItem(at: folder) }

        /// Every root and owner row, to show that a refused or failed call changed nothing.
        func records() throws -> [String] {
            let raw = try RawSQLite(url: url)
            return try raw.query("SELECT id || '|' || canonical_path || '|' || quote(security_bookmark) FROM roots ORDER BY id")
                + raw.query("SELECT root_id || '|' || site_id || '|' || user_id FROM root_owners ORDER BY root_id")
        }
    }

    @Test func classificationDistinguishesEveryStateWithoutWriting() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let unowned = UUID()
        try await f.db.registerRoot(id: unowned, canonicalPath: f.path("unowned"))
        let owned = try #require(try await f.db.createOwnedRoot(canonicalPath: f.path("owned"), owner: f.owner))
        let records = try f.records()
        let before = await f.db.writeCounters()

        #expect(try await f.db.classifyRoot(canonicalPath: f.path("absent"), legacyPath: f.path("absent-too"), owner: f.owner) == .unregistered)
        #expect(try await f.db.classifyRoot(canonicalPath: f.path("unowned"), owner: f.owner) == .unowned(unowned))
        #expect(try await f.db.classifyRoot(canonicalPath: f.path("unowned"), owner: nil) == .unowned(unowned))
        #expect(try await f.db.classifyRoot(canonicalPath: f.path("owned"), owner: f.owner) == .owned(owned))
        #expect(try await f.db.classifyRoot(canonicalPath: f.path("owned"), legacyPath: f.path("owned"), owner: f.owner) == .owned(owned))
        for other in [f.otherUser, f.otherSite, nil] {
            #expect(try await f.db.classifyRoot(canonicalPath: f.path("owned"), owner: other) == .differentOwner(owned))
        }
        #expect(try await f.db.classifyRoot(canonicalPath: f.path("owned"), legacyPath: f.path("unowned"), owner: f.owner) == .ambiguous)

        #expect(await f.db.writeCounters().since(before) == SyncDatabaseWriteCounters())
        #expect(try f.records() == records)
    }

    @Test func creationStoresTheBookmarkAndRefusesEitherRegisteredPath() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let id = try #require(try await f.db.createOwnedRoot(canonicalPath: f.path("a"), securityBookmark: Data([0xB0, 0x0C]), owner: f.owner))
        #expect(try await f.db.rootOwner(id: id) == f.owner)
        #expect(try RawSQLite(url: f.url).query("SELECT quote(security_bookmark) FROM roots") == ["X'B00C'"])
        try await f.db.registerRoot(id: UUID(), canonicalPath: f.path("unowned"))
        let records = try f.records()
        let before = await f.db.writeCounters()

        #expect(try await f.db.createOwnedRoot(canonicalPath: f.path("a"), owner: f.owner) == nil)
        #expect(try await f.db.createOwnedRoot(canonicalPath: f.path("a"), owner: f.otherUser) == nil)
        #expect(try await f.db.createOwnedRoot(canonicalPath: f.path("unowned"), owner: f.owner) == nil)
        #expect(try await f.db.createOwnedRoot(canonicalPath: f.path("new"), legacyPath: f.path("unowned"), owner: f.owner) == nil)
        #expect(try await f.db.createOwnedRoot(canonicalPath: f.path("a"), legacyPath: f.path("unowned"), owner: f.owner) == nil)

        #expect(await f.db.writeCounters().since(before) == SyncDatabaseWriteCounters())
        #expect(try f.records() == records)
    }

    @Test func relativePathsAreRefused() async throws {
        let f = try Fixture()
        defer { f.remove() }
        await #expect(throws: SyncDatabaseError.invalidPath) { try await f.db.classifyRoot(canonicalPath: "root", owner: nil) }
        await #expect(throws: SyncDatabaseError.invalidPath) { try await f.db.createOwnedRoot(canonicalPath: f.path("a"), legacyPath: "root", owner: f.owner) }
        await #expect(throws: SyncDatabaseError.invalidPath) { try await f.db.classifyRoot(canonicalPath: f.path("a") + "\0b", owner: nil) }
        #expect(try f.records().isEmpty)
    }

    @Test func bindingHappensOnceAndIsNeverReassigned() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let id = UUID()
        try await f.db.registerRoot(id: id, canonicalPath: f.path("a"))
        #expect(try await f.db.bindRoot(id: id, owner: f.owner) == .owned(id))
        let records = try f.records()
        let before = await f.db.writeCounters()

        #expect(try await f.db.bindRoot(id: id, owner: f.owner) == .owned(id))
        #expect(try await f.db.bindRoot(id: id, owner: f.otherUser) == .differentOwner(id))
        #expect(try await f.db.bindRoot(id: id, owner: f.otherSite) == .differentOwner(id))
        #expect(try await f.db.bindRoot(id: UUID(), owner: f.owner) == .unregistered)

        #expect(await f.db.writeCounters().since(before) == SyncDatabaseWriteCounters())
        #expect(try f.records() == records)
        #expect(try await f.db.rootOwner(id: id) == f.owner)
    }

    @Test func competingCreationsHaveExactlyOneWinner() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let other = try SyncDatabase(url: f.url)
        async let first = f.db.createOwnedRoot(canonicalPath: f.path("a"), owner: f.owner)
        async let second = other.createOwnedRoot(canonicalPath: f.path("a"), owner: f.otherUser)
        let results = try await [first, second]
        #expect(results.compactMap { $0 }.count == 1)
        #expect(try f.records().count == 2)
    }

    @Test func competingBindingsHaveExactlyOneWinner() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let id = UUID()
        try await f.db.registerRoot(id: id, canonicalPath: f.path("a"))
        let other = try SyncDatabase(url: f.url)
        async let first = f.db.bindRoot(id: id, owner: f.owner)
        async let second = other.bindRoot(id: id, owner: f.otherUser)
        let results = try await [first, second]
        #expect(results.filter { $0 == .owned(id) }.count == 1)
        #expect(results.filter { $0 == .differentOwner(id) }.count == 1)
        #expect(try await f.db.rootOwner(id: id) == (results[0] == .owned(id) ? f.owner : f.otherUser))
    }

    @Test func failedCreationRollsBackTheRoot() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let raw = try RawSQLite(url: f.url)
        try raw.execute("CREATE TRIGGER reject_owner BEFORE INSERT ON root_owners BEGIN SELECT RAISE(ABORT, 'injected'); END")
        await #expect(throws: SyncDatabaseError.execution) { try await f.db.createOwnedRoot(canonicalPath: f.path("a"), owner: f.owner) }
        #expect(try f.records().isEmpty)
        try raw.execute("DROP TRIGGER reject_owner")
        #expect(try await f.db.createOwnedRoot(canonicalPath: f.path("a"), owner: f.owner) != nil)
    }

    @Test func failedBindingLeavesTheRootUnowned() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let id = UUID()
        try await f.db.registerRoot(id: id, canonicalPath: f.path("a"))
        let records = try f.records()
        let raw = try RawSQLite(url: f.url)
        // Fails after the row is written, so only the rollback can remove it.
        try raw.execute("CREATE TRIGGER reject_owner AFTER INSERT ON root_owners BEGIN SELECT RAISE(FAIL, 'injected'); END")
        await #expect(throws: SyncDatabaseError.execution) { try await f.db.bindRoot(id: id, owner: f.owner) }
        #expect(try f.records() == records)
        try raw.execute("DROP TRIGGER reject_owner")
        #expect(try await f.db.bindRoot(id: id, owner: f.owner) == .owned(id))
    }

    @Test func registeringAgainAndMovingFromALegacyAliasKeepTheOwner() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let real = f.folder.appendingPathComponent("real")
        let link = f.folder.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let canonical = real.resolvingSymlinksInPath().path
        let id = UUID()
        try await f.db.registerRoot(id: id, canonicalPath: link.path)

        #expect(try await f.db.classifyRoot(canonicalPath: canonical, legacyPath: link.path, owner: f.owner) == .unowned(id))
        #expect(try await f.db.createOwnedRoot(canonicalPath: canonical, legacyPath: link.path, owner: f.owner) == nil)
        #expect(try await f.db.rootID(canonicalPath: canonical) == nil)
        #expect(try await f.db.bindRoot(id: id, owner: f.owner) == .owned(id))

        try await f.db.registerRoot(id: id, canonicalPath: canonical, securityBookmark: Data([1]))
        try await f.db.registerRoot(id: id, canonicalPath: canonical, securityBookmark: Data([2]))
        #expect(try await f.db.classifyRoot(canonicalPath: canonical, legacyPath: link.path, owner: f.owner) == .owned(id))
        // Another id claiming the same path is rejected rather than replacing the owned row.
        await #expect(throws: SyncDatabaseError.execution) { try await f.db.registerRoot(id: UUID(), canonicalPath: canonical) }
        #expect(try await f.db.rootOwner(id: id) == f.owner)
    }

    @Test func rejectedIdentityIsNeverConstructed() {
        #expect(SyncRootOwner(siteID: "", userID: 1) == nil)
        #expect(SyncRootOwner(siteID: "invalid", userID: 1) == nil)
        #expect(SyncRootOwner(siteID: "polimi", userID: 0) == nil)
        #expect(SyncRootOwner(siteID: "polimi", userID: -1) == nil)
    }

    @Test func migratingAPreOwnershipDatabasePreservesItsData() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let id = UUID()
        let path = try RelativePath("Course/file.pdf")
        try await f.db.registerRoot(id: id, canonicalPath: f.path("a"))
        try await f.db.upsertScope(SyncScope(rootID: id, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
        try await f.db.upsertBaseline(rootID: id, baseline: Baseline(remoteID: "kept", relativePath: path, sha256: "hash", remoteRevision: "1"))
        try await f.db.beginOperation(PendingOperation(rootID: id, remoteID: "pending", destination: try RelativePath("Course/new.pdf"), stagePath: try RelativePath(internal: ".beepbar/stage"), expectedLocal: .missing, remoteSHA256: "new", remoteRevision: "2"))
        try await f.db.insertConflict(ConflictRecord(id: UUID(), rootID: id, remoteID: "conflict", relativePath: path, incomingPath: try RelativePath(internal: ".beepbar/incoming"), baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: Date(timeIntervalSince1970: 1), status: .open))
        try await f.db.beginExclusion(rootID: id, ExcludedItem(remoteID: "excluded", courseID: nil, moduleID: nil, relativePath: try RelativePath("Course/gone.pdf"), baseSHA256: "hash", remoteRevision: "1", placement: nil, userPlacement: nil, localSHA256: "hash", isLocallyModified: false, identity: DirectoryIdentity(device: 1, inode: 2), trashLocation: nil, latestRemoteRevision: "1", remoteUpdatedAt: nil, notifiedRevision: nil, excludedAt: Date(timeIntervalSince1970: 1), phase: .trashing))
        let scopes = try await f.db.scopes(rootID: id)
        let baselines = try await f.db.baselines(rootID: id)
        let operations = try await f.db.pendingOperations(rootID: id)
        let conflicts = try await f.db.conflicts(rootID: id)
        let exclusions = try await f.db.excludedItems(rootID: id)
        let counts: [Int] = [scopes.count, baselines.count, operations.count, conflicts.count, exclusions.count]
        #expect(counts.allSatisfy { $0 == 1 })
        try RawSQLite(url: f.url).execute("DROP TABLE root_owners")

        let migrated = try SyncDatabase(url: f.url)
        #expect(try await migrated.classifyRoot(canonicalPath: f.path("a"), owner: f.owner) == .unowned(id))
        #expect(try await migrated.scopes(rootID: id) == scopes)
        #expect(try await migrated.baselines(rootID: id) == baselines)
        #expect(try await migrated.pendingOperations(rootID: id) == operations)
        #expect(try await migrated.conflicts(rootID: id) == conflicts)
        #expect(try await migrated.excludedItems(rootID: id) == exclusions)

        // The table is created once: opening the migrated database again writes no page.
        let reopened = try SyncDatabase(url: f.url)
        let written = await reopened.writeCounters()
        #expect(written.pagesWritten == 0)
        #expect(written.rowChanges == 0)
    }

    @Test func writesByAnOlderBinaryKeepTheOwner() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let id = try #require(try await f.db.createOwnedRoot(canonicalPath: f.path("a"), owner: f.owner))
        let added = UUID()
        let old = try RawSQLite(url: f.url)
        try old.execute("PRAGMA foreign_keys = ON")
        // The statement `registerRoot` runs in released versions, for a moved and for a new root.
        for (root, path) in [(id, f.path("moved")), (added, f.path("b"))] {
            try old.execute("INSERT INTO roots(id, canonical_path, security_bookmark) VALUES ('\(root.uuidString)', '\(path)', NULL) ON CONFLICT(id) DO UPDATE SET canonical_path = excluded.canonical_path, security_bookmark = excluded.security_bookmark WHERE canonical_path IS NOT excluded.canonical_path OR security_bookmark IS NOT excluded.security_bookmark")
        }

        let reopened = try SyncDatabase(url: f.url)
        #expect(try await reopened.classifyRoot(canonicalPath: f.path("moved"), owner: f.owner) == .owned(id))
        #expect(try await reopened.classifyRoot(canonicalPath: f.path("b"), owner: f.owner) == .unowned(added))
    }
}
