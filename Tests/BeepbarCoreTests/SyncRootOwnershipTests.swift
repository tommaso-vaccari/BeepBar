import Foundation
import Testing
@testable import BeepbarCore

struct SyncRootOwnershipTests {
    private func fixture() throws -> (URL, SyncDatabase) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("root-owner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (folder, try SyncDatabase(url: folder.appendingPathComponent("state.sqlite")))
    }

    @Test func newRootIsBoundAndOtherIdentitiesCannotClaimIt() async throws {
        let (folder, db) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let owner = try #require(SyncRootOwner(siteID: "polimi", userID: 1))
        let otherUser = try #require(SyncRootOwner(siteID: "polimi", userID: 2))
        let otherSite = try #require(SyncRootOwner(siteID: "unipd-stem", userID: 1))
        let path = folder.appendingPathComponent("root").path
        guard case .created(let id) = try await db.accessOrCreateRoot(canonicalPath: path, owner: owner) else {
            Issue.record("Expected new root"); return
        }
        #expect(try await db.rootOwner(id: id) == owner)
        #expect(try await db.accessOrCreateRoot(canonicalPath: path, owner: owner) == .owned(id))
        #expect(try await db.accessOrCreateRoot(canonicalPath: path, owner: otherUser) == .differentOwner(id))
        #expect(try await db.accessOrCreateRoot(canonicalPath: path, owner: otherSite) == .differentOwner(id))
        #expect(try await db.rootOwner(id: id) == owner)
    }

    @Test func legacyAndConflictingAliasesRemainUnchanged() async throws {
        let (folder, db) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let owner = try #require(SyncRootOwner(siteID: "polimi", userID: 1))
        let oldPath = folder.appendingPathComponent("picked").path
        let canonicalPath = folder.appendingPathComponent("resolved").path
        let oldID = UUID()
        try await db.registerRoot(id: oldID, canonicalPath: oldPath)
        #expect(try await db.accessOrCreateRoot(canonicalPath: canonicalPath, legacyPath: oldPath, owner: owner) == .legacy(oldID))
        #expect(try await db.rootID(canonicalPath: canonicalPath) == nil)
        #expect(try await db.rootOwner(id: oldID) == nil)
        let anotherID = UUID()
        try await db.registerRoot(id: anotherID, canonicalPath: canonicalPath)
        #expect(try await db.accessOrCreateRoot(canonicalPath: canonicalPath, legacyPath: oldPath, owner: owner) == .ambiguous)
        #expect(try await db.rootID(canonicalPath: oldPath) == oldID)
        #expect(try await db.rootID(canonicalPath: canonicalPath) == anotherID)
    }

    @Test func simultaneousAccountsNeverBothAcquireRoot() async throws {
        let (folder, db) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = try #require(SyncRootOwner(siteID: "polimi", userID: 1))
        let b = try #require(SyncRootOwner(siteID: "polimi", userID: 2))
        let path = folder.appendingPathComponent("root").path
        let otherConnection = try SyncDatabase(url: folder.appendingPathComponent("state.sqlite"))
        async let first = db.accessOrCreateRoot(canonicalPath: path, owner: a)
        async let second = otherConnection.accessOrCreateRoot(canonicalPath: path, owner: b)
        let results = try await [first, second]
        #expect(results.filter { if case .created = $0 { true } else { false } }.count == 1)
        #expect(results.filter { if case .differentOwner = $0 { true } else { false } }.count == 1)
    }

    @Test func failedOwnerInsertRollsBackNewRoot() async throws {
        let (folder, db) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let raw = try RawSQLite(url: folder.appendingPathComponent("state.sqlite"))
        try raw.execute("CREATE TRIGGER reject_root_owner BEFORE INSERT ON root_owners BEGIN SELECT RAISE(ABORT, 'injected'); END")
        let owner = try #require(SyncRootOwner(siteID: "polimi", userID: 1))
        let path = folder.appendingPathComponent("root").path
        await #expect(throws: SyncDatabaseError.execution) { try await db.accessOrCreateRoot(canonicalPath: path, owner: owner) }
        #expect(try await db.rootID(canonicalPath: path) == nil)
        try raw.execute("DROP TRIGGER reject_root_owner")
        guard case .created = try await db.accessOrCreateRoot(canonicalPath: path, owner: owner) else {
            Issue.record("Expected root creation after rollback"); return
        }
    }

    @Test func rejectedIdentityIsNeverConstructed() {
        #expect(SyncRootOwner(siteID: "", userID: 1) == nil)
        #expect(SyncRootOwner(siteID: "invalid", userID: 1) == nil)
        #expect(SyncRootOwner(siteID: "polimi", userID: 0) == nil)
    }

    @Test func openingPreOwnershipSchemaPreservesLegacyRoot() async throws {
        let (folder, db) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("root").path
        let id = UUID()
        try await db.registerRoot(id: id, canonicalPath: path)
        let raw = try RawSQLite(url: folder.appendingPathComponent("state.sqlite"))
        try raw.execute("DROP TABLE root_owners")
        let reopened = try SyncDatabase(url: folder.appendingPathComponent("state.sqlite"))
        let owner = try #require(SyncRootOwner(siteID: "polimi", userID: 1))
        #expect(try await reopened.rootID(canonicalPath: path) == id)
        #expect(try await reopened.accessOrCreateRoot(canonicalPath: path, owner: owner) == .legacy(id))
        #expect(try await reopened.rootOwner(id: id) == nil)
    }
}
