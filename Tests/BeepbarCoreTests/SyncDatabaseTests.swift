import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif
import Testing
@testable import BeepbarCore

struct SyncDatabaseTests {
    @Test func excludedWeekSurvivesTransferAndFailedRestore() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let database = try SyncDatabase(url: url)
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let path = try RelativePath("Course/file.pdf")
        let identity = DirectoryIdentity(device: 1, inode: 2)
        let baseline = Baseline(remoteID: "old", relativePath: path, sha256: "hash", remoteRevision: "1")
        try await database.upsertBaseline(rootID: rootID, baseline: baseline, weekStart: "2025-10-06")
        let item = ExcludedItem(remoteID: "old", courseID: nil, moduleID: nil, relativePath: path, baseSHA256: "hash", remoteRevision: "1", placement: nil, userPlacement: nil, localSHA256: "hash", isLocallyModified: false, identity: identity, trashLocation: nil, latestRemoteRevision: "1", remoteUpdatedAt: nil, notifiedRevision: nil, excludedAt: Date(), phase: .trashing)
        try await database.beginExclusion(rootID: rootID, item)
        try await database.completeExclusion(rootID: rootID, remoteID: "old", at: path, trashLocation: nil)
        try await database.recordExcludedChanges(rootID: rootID, updated: [:], notified: [:], transferred: ["old": "new"], forgotten: [])
        let transferred = try #require(await database.excludedItems(rootID: rootID).first)
        let raw = try RawSQLite(url: url)
        try raw.execute("CREATE TRIGGER reject_restore BEFORE INSERT ON items BEGIN SELECT RAISE(ABORT, 'injected'); END")
        await #expect(throws: SyncDatabaseError.execution) { try await database.restoreExcluded(rootID: rootID, transferred, at: path, identity: identity) }
        #expect(try await database.excludedItems(rootID: rootID).count == 1)
        try raw.execute("DROP TRIGGER reject_restore")
        try await database.restoreExcluded(rootID: rootID, transferred, at: path, identity: identity)
        #expect(try await database.weekStarts(rootID: rootID) == ["new": "2025-10-06"])
    }

    /// A change of university turns the courses off and leaves the exclusions with the folder.
    @Test func disablingScopesKeepsExclusionsAndOtherRoots() async throws {
        let folder = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try SyncDatabase(url: folder.appendingPathComponent("state.sqlite"))
        let roots = [UUID(), UUID()]
        for (index, root) in roots.enumerated() {
            try await database.registerRoot(id: root, canonicalPath: folder.path + "/root-\(index)")
            try await database.upsertScope(SyncScope(rootID: root, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
            try await database.beginExclusion(rootID: root, ExcludedItem(remoteID: "excluded", courseID: 1, moduleID: 10,
                relativePath: try RelativePath("Course/file.pdf"), baseSHA256: "base", remoteRevision: "v1", placement: nil,
                userPlacement: nil, localSHA256: "base", isLocallyModified: false, identity: DirectoryIdentity(device: 1, inode: 2),
                trashLocation: nil, latestRemoteRevision: "v1", remoteUpdatedAt: nil, notifiedRevision: nil, excludedAt: Date(), phase: .trashing))
            try await database.completeExclusion(rootID: root, remoteID: "excluded", at: nil, trashLocation: nil)
        }
        try await database.disableScopes(rootID: roots[0])
        #expect(try await database.scope(rootID: roots[0], courseID: 1)?.enabled == false)
        #expect(try await database.scope(rootID: roots[1], courseID: 1)?.enabled == true)
        #expect(try await database.excludedItems(rootID: roots[0]).map(\.remoteID) == ["excluded"])
    }

    /// Account retirement forgets exclusions for all roots (including a pending Trash), while
    /// retaining registered roots, scopes, unrelated baselines and bytes for later adoption.
    @Test func forgetAllExclusionsRetiresEveryRootOnly() async throws {
        let folder = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try SyncDatabase(url: folder.appendingPathComponent("state.sqlite"))
        let roots = [UUID(), UUID()]
        let path = try RelativePath("Course/file.pdf")
        let baseline = Baseline(remoteID: "kept", relativePath: path, sha256: "hash", remoteRevision: "v1")
        let bytes = folder.appendingPathComponent("personal.txt")
        try Data("personal edits".utf8).write(to: bytes)
        for (index, root) in roots.enumerated() {
            try await database.registerRoot(id: root, canonicalPath: folder.path + "/root-\(index)")
            try await database.upsertScope(SyncScope(rootID: root, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
            try await database.upsertBaseline(rootID: root, baseline: baseline)
            let item = ExcludedItem(remoteID: "excluded", courseID: 1, moduleID: 10, relativePath: path,
                baseSHA256: "base", remoteRevision: "v1", placement: nil, userPlacement: nil,
                localSHA256: "edited", isLocallyModified: true, identity: DirectoryIdentity(device: 1, inode: 2),
                trashLocation: nil, latestRemoteRevision: "v1", remoteUpdatedAt: nil,
                notifiedRevision: nil, excludedAt: Date(), phase: .trashing)
            try await database.beginExclusion(rootID: root, item)
            if index == 0 {
                try await database.completeExclusion(rootID: root, remoteID: "excluded", at: nil, trashLocation: nil)
            }
            #expect(try await database.excludedItems(rootID: root).count == 1)
        }
        try await database.forgetAllExclusions()
        try await database.forgetAllExclusions() // Retirement is safe to retry after an owner-write failure.
        for (index, root) in roots.enumerated() {
            #expect(try await database.excludedItems(rootID: root).isEmpty)
            #expect(try await database.baseline(rootID: root, remoteID: "kept") == baseline)
            #expect(try await database.scopes(rootID: root).count == 1)
            #expect(try await database.rootID(canonicalPath: folder.path + "/root-\(index)") == root)
        }
        #expect(try String(contentsOf: bytes, encoding: .utf8) == "personal edits")
    }

    /// Repeated queries reuse a cursor, while migration and explicit account cleanup finalize it.
    @Test func preparedStatementsAreReusedAndClearedAtLifecycleBoundaries() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let rootID = UUID()
        var database: SyncDatabase? = try SyncDatabase(url: url)
        try await database!.registerRoot(id: rootID, canonicalPath: root.path)
        await database!.clearStatementCache()
        let before = await database!.statementCacheCounters().prepares
        for _ in 0..<5 { _ = try await database!.baseline(rootID: rootID, remoteID: "missing") }
        #expect(await database!.statementCacheCounters().prepares - before == 1)
        #expect(await database!.statementCacheCounters().cached == 1)
        try await database!.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: "present", relativePath: try RelativePath("present"), sha256: "hash", remoteRevision: "1"))
        _ = try await database!.baseline(rootID: rootID, remoteID: "present")
        #expect(await database!.statementCacheCounters().busy == 0)
        #expect(await !database!.statementCacheContains("present"))
        try await database!.migrate()
        #expect(await database!.statementCacheCounters().cached == 0)
        _ = try await database!.baseline(rootID: rootID, remoteID: "missing")
        await database!.clearStatementCache()
        #expect(await database!.statementCacheCounters().cached == 0)
        _ = try await database!.baseline(rootID: rootID, remoteID: "present")
        let closeResult = SQLiteCloseProbe()
        await database!.observeCloseForTesting { closeResult.record($0) }
        database = nil
        #expect(closeResult.result == SQLITE_OK)
    }

    /// Failure on the second row rolls back the first and the cached cursor is reusable unlocked.
    @Test func failedBulkStatementResetsAndRollsBackBeforeRetry() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let rootID = UUID()
        let database = try SyncDatabase(url: url)
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let file = PendingModuleMoveFile(remoteID: "same", oldPath: try RelativePath("a"), newPath: try RelativePath("b"), source: .missing)
        let broken = PendingModuleMove(rootID: rootID, courseID: 1, moduleID: 1, action: .set, oldFolder: nil, newFolder: "b", lastKnownName: "b", files: [file, file])
        await #expect(throws: SyncDatabaseError.execution) { try await database.beginModuleMove(broken) }
        #expect(await database.statementCacheCounters().busy == 0)
        #expect(try await database.pendingModuleMoves(rootID: rootID).isEmpty)
        try RawSQLite(url: url).execute("BEGIN IMMEDIATE; ROLLBACK")
        let second = PendingModuleMoveFile(remoteID: "second", oldPath: try RelativePath("c"), newPath: try RelativePath("d"), source: .missing)
        let fixed = PendingModuleMove(rootID: rootID, courseID: 1, moduleID: 1, action: .set, oldFolder: nil, newFolder: "b", lastKnownName: "b", files: [file, second])
        try await database.beginModuleMove(fixed)
        #expect(try await database.pendingModuleMoves(rootID: rootID) == [fixed])
    }

    @Test func keptPathsSurviveReopeningAndStayWithinTheirRoot() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let rootID = UUID()
        let other = UUID()
        let database = try SyncDatabase(url: url)
        try await database.registerRoot(id: rootID, canonicalPath: root.path + "/a")
        try await database.registerRoot(id: other, canonicalPath: root.path + "/b")
        let path = try RelativePath("Course/file.txt")
        let baseline = Baseline(remoteID: "file", relativePath: path, sha256: "hash", remoteRevision: "1", courseID: 1, moduleID: 100)
        try await database.upsertBaseline(rootID: rootID, baseline: baseline)
        let change = RemoteChange(rootID: rootID, courseID: 1, remoteID: "file", kind: .removed, relativePath: path, localSHA256: "hash", isLocallyModified: false)
        try await database.stopTracking(change, rememberingPath: true)

        let reopened = try SyncDatabase(url: url)
        #expect(try await reopened.detachedPaths(rootID: rootID) == ["file": path])
        #expect(try await reopened.detachedPaths(rootID: other).isEmpty)
        #expect(try await reopened.baseline(rootID: rootID, remoteID: "file") == nil)
        try await reopened.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
        let move = PendingScopeMove(id: UUID(), rootID: rootID, courseID: 1, oldFolder: "Course", newFolder: "Renamed")
        try await reopened.beginScopeMove(move)
        try await reopened.commitScopeMove(move)
        let afterRename = try SyncDatabase(url: url)
        #expect(try await afterRename.detachedPaths(rootID: rootID) == ["file": RelativePath("Renamed/file.txt")])
        try await reopened.upsertBaseline(rootID: rootID, baseline: baseline)
        #expect(try await reopened.detachedPaths(rootID: rootID).isEmpty)
    }

    /// sync-behavior §5.1: a file's week, once stored, never changes. Both writers of `week_start`
    /// fill it only when it is empty: `recordWeekStarts` (weeks given by a sync) and
    /// `commitLayoutMove` (weeks given by Organize, here with a different week for a file that has
    /// one, and a week for a file that has none). The callers already pass only new weeks, so
    /// the end-to-end tests cannot see the database guard; this test keeps it from being dropped,
    /// which would let a later caller move a file to another week.
    @Test func aStoredWeekIsNeverOverwritten() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
        let weekly = Baseline(remoteID: "weekly", relativePath: try RelativePath("Course/2025-10-06/a.pdf"), sha256: "a", remoteRevision: "1", courseID: 1, moduleID: 100)
        let fresh = Baseline(remoteID: "fresh", relativePath: try RelativePath("Course/b.pdf"), sha256: "b", remoteRevision: "1", courseID: 1, moduleID: 100)
        try await database.upsertBaseline(rootID: rootID, baseline: weekly)
        try await database.upsertBaseline(rootID: rootID, baseline: fresh)
        try await database.recordWeekStarts(rootID: rootID, ["weekly": "2025-10-06"])

        try await database.recordWeekStarts(rootID: rootID, ["weekly": "2025-10-13"])
        #expect(try await database.weekStarts(rootID: rootID) == ["weekly": "2025-10-06"])

        try await database.commitLayoutMove(PendingLayoutMove(rootID: rootID, courseID: 1, layout: .week, files: [
            PendingLayoutMoveFile(remoteID: "weekly", oldPath: weekly.relativePath, newPath: weekly.relativePath, source: .missing, weekStart: "2025-10-20"),
            PendingLayoutMoveFile(remoteID: "fresh", oldPath: fresh.relativePath, newPath: fresh.relativePath, source: .missing, weekStart: "2025-10-13"),
        ]))
        #expect(try await database.weekStarts(rootID: rootID) == ["weekly": "2025-10-06", "fresh": "2025-10-13"])
    }

    @Test func aFailedDetachedMigrationRollsBackAndRetries() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let rootID = UUID()
        let database = try SyncDatabase(url: url)
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let baseline = Baseline(remoteID: "file", relativePath: try RelativePath("Course/file.txt"), sha256: "hash", remoteRevision: "1", courseID: 1, moduleID: 100)
        try await database.upsertBaseline(rootID: rootID, baseline: baseline)
        let raw = try RawSQLite(url: url)
        try raw.execute("DROP TABLE detached_items")
        try raw.execute("DELETE FROM schema_migrations WHERE version = 7")
        try raw.execute("CREATE TRIGGER interrupt_migration BEFORE INSERT ON schema_migrations WHEN NEW.version = 7 BEGIN SELECT RAISE(ABORT, 'injected failure'); END")
        await #expect(throws: SyncDatabaseError.execution) { try await database.migrate() }
        #expect(try raw.query("SELECT name FROM sqlite_master WHERE name = 'detached_items'").isEmpty)
        #expect(try await database.baseline(rootID: rootID, remoteID: "file") == baseline)
        try raw.execute("DROP TRIGGER interrupt_migration")
        let reopened = try SyncDatabase(url: url)
        #expect(try await reopened.detachedPaths(rootID: rootID).isEmpty)
        #expect(try await reopened.baseline(rootID: rootID, remoteID: "file") == baseline)
    }

    @Test func migrationRepairsMissingDetachedTableWithoutChangingExistingBaselines() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let rootID = UUID()
        let database = try SyncDatabase(url: url)
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let baseline = Baseline(remoteID: "file", relativePath: try RelativePath("Course/file.txt"), sha256: "hash", remoteRevision: "1", courseID: 1, moduleID: 100)
        try await database.upsertBaseline(rootID: rootID, baseline: baseline)
        try RawSQLite(url: url).execute("DROP TABLE detached_items")
        let reopened = try SyncDatabase(url: url)
        #expect(try await reopened.detachedPaths(rootID: rootID).isEmpty)
        #expect(try await reopened.baseline(rootID: rootID, remoteID: "file") == baseline)
        try await reopened.migrate()
        #expect(try await reopened.baseline(rootID: rootID, remoteID: "file") == baseline)
    }

    /// Every read must surface a failing `sqlite3_step` as an error. Dropping the table through a second
    /// connection leaves the first connection's cached schema intact, so `sqlite3_prepare_v2` still succeeds
    /// and the failure only shows up at step time, which is the path `SQLITE_BUSY`/`IOERR`/`CORRUPT` take.
    @Test(arguments: ReadCase.all) func readThrowsWhenSteppingFails(_ readCase: ReadCase) async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let rootID = UUID()
        let database = try SyncDatabase(url: url)
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await readCase.read(database, rootID)

        try RawSQLite(url: url).execute("DROP TABLE \(readCase.table)")

        await #expect(throws: SyncDatabaseError.execution) {
            try await readCase.read(database, rootID)
        }
    }

    @Test func disablingAllScopesKeepsFoldersAndIdentitiesAndOnlyTouchesThatRoot() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        let otherRootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path + "/a")
        try await database.registerRoot(id: otherRootID, canonicalPath: root.path + "/b")
        let identity = DirectoryIdentity(device: 1, inode: 2)
        try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "A", localFolder: "a", enabled: true, managedDirectory: identity))
        try await database.upsertScope(SyncScope(rootID: otherRootID, courseID: 1, displayName: "A", localFolder: "a", enabled: true))

        try await database.disableAllScopes(rootID: rootID)

        let scope = try #require(await database.scope(rootID: rootID, courseID: 1))
        #expect(!scope.enabled)
        #expect(scope.localFolder == "a")
        #expect(scope.managedDirectory == identity)
        #expect(try await database.scope(rootID: otherRootID, courseID: 1)?.enabled == true)
    }

    /// A write that meets another connection's write lock waits for it (the 5 s busy timeout)
    /// instead of failing at once with SQLITE_BUSY. Without the timeout this fails with `.execution`.
    ///
    /// The lock is taken, held and committed on a dedicated OS thread, never on the Swift
    /// cooperative pool: under a parallel suite the pool can stall for longer than the busy
    /// timeout, and a COMMIT scheduled after `Task.sleep` arrived too late (#304). SQLite counts
    /// its timeout in requested sleeps, not wall time, so a starved process alone cannot expire it.
    @Test func writeWaitsForABusyDatabaseInsteadOfFailingImmediately() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let rootID = UUID()
        let database = try SyncDatabase(url: url)
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let baseline = Baseline(remoteID: "file", relativePath: try RelativePath("Course/notes.txt"), sha256: "abc", remoteRevision: "1")

        // One element when the lock is held, then the stream ends after COMMIT and close.
        let (lockEvents, lockContinuation) = AsyncThrowingStream<Void, any Error>.makeStream()
        let writeStarted = DispatchSemaphore(value: 0)
        Thread {
            do {
                // Created here: `RawSQLite` is not Sendable, and it closes when this scope ends.
                let writer = try RawSQLite(url: url)
                try writer.execute("BEGIN IMMEDIATE")
                lockContinuation.yield()
                writeStarted.wait()
                // Lets the write reach SQLite and start waiting; a late write still passes, just
                // without proving the wait, so this hold never makes the test flaky.
                Thread.sleep(forTimeInterval: 0.3)
                try writer.execute("COMMIT")
                lockContinuation.finish()
            } catch {
                lockContinuation.finish(throwing: error)
            }
        }.start()
        var lock = lockEvents.makeAsyncIterator()
        // The lock must be held before the write starts: `RawSQLite` has no busy timeout, so a
        // write that got there first would make BEGIN IMMEDIATE fail instead of testing the wait.
        _ = try #require(try await lock.next())

        let write = Task {
            writeStarted.signal()
            try await database.upsertBaseline(rootID: rootID, baseline: baseline)
        }
        try await write.value
        // The raw connection must be committed and closed before `defer` removes the folder.
        #expect(try await lock.next() == nil)
        #expect(try await database.baselines(rootID: rootID) == ["file": baseline])
    }

    /// The unflushed mode is for test suites only; whatever is not asked for it stays durable.
    @Test func storesAreDurableUnlessBuiltOtherwise() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        #expect(try await SyncDatabase(url: url).durabilitySettings().synchronous == 2)
        #expect(try await SyncDatabase(url: url, durability: .unflushed).durabilitySettings().synchronous == 0)
        #expect(await CourseListSnapshotStore { root }.durability == .durable)
        #expect(try RecordingsSeenStore(directory: { root }).synchronousSetting() == 2)
        #expect(try RecordingsSeenStore(directory: { root }, removeFile: RecordingsSeenStore.unlinkFile, durability: .unflushed).synchronousSetting() == 0)
    }

    /// The journal row of a sync step must be on disk before the rename it describes, so every
    /// commit syncs the log (`synchronous = FULL`, 2). WAL alone would leave the system SQLite at
    /// NORMAL (1), which can drop committed rows on a kernel panic or power cut. Checked on a new
    /// database, after a write, and on a database an older release left in WAL mode without the
    /// setting: the pragma is per connection, so existing users get it as soon as they update.
    @Test func everyConnectionSyncsTheLogOnEachCommit() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let database = try SyncDatabase(url: url)
        var settings = try await database.durabilitySettings()
        #expect(settings.journalMode == "wal")
        #expect(settings.synchronous == 2)
        try await database.registerRoot(id: UUID(), canonicalPath: root.path)
        #expect(try await database.durabilitySettings().synchronous == 2)

        let older = root.appending(path: "older.sqlite")
        _ = FileManager.default.createFile(atPath: older.path, contents: nil)
        do {
            let raw = try RawSQLite(url: older)
            try raw.execute("PRAGMA journal_mode = WAL")
            try raw.execute("CREATE TABLE leftover (x)")
        }
        let upgraded = try SyncDatabase(url: older)
        settings = try await upgraded.durabilitySettings()
        #expect(settings.journalMode == "wal")
        #expect(settings.synchronous == 2)
        // Documented, not chosen by accident (see `SyncDatabase.init`): commits use plain fsync,
        // like `FileStore`; only checkpoints flush the drive cache (F_FULLFSYNC).
        #expect(settings.fullFsync == 0)
#if canImport(Darwin)
        // F_FULLFSYNC is a macOS call; SQLite ignores the pragma elsewhere.
        #expect(settings.checkpointFullFsync == 1)
#endif
    }

    @Test func reopeningMigratesIdempotentlyAndKeepsData() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let rootID = UUID()
        let baseline = Baseline(remoteID: "file", relativePath: try RelativePath("Course/notes.txt"), sha256: "abc", remoteRevision: "1")
        do {
            let database = try SyncDatabase(url: url)
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            try await database.upsertBaseline(rootID: rootID, baseline: baseline)
        }

        let reopened = try SyncDatabase(url: url)
        try await reopened.migrate()

        #expect(try await reopened.rootID(canonicalPath: root.path) == rootID)
        #expect(try await reopened.baselines(rootID: rootID) == ["file": baseline])
    }

    @Test func reopeningCompletesPartiallyAppliedColumnGroups() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        let raw = try RawSQLite(url: url)
        try raw.execute("CREATE TABLE pending_operations (id TEXT PRIMARY KEY, root_id TEXT NOT NULL, remote_id TEXT NOT NULL, destination_path TEXT NOT NULL, stage_path TEXT NOT NULL, expected_local_kind TEXT NOT NULL DEFAULT 'unknown')")
        try raw.execute("CREATE TABLE sync_scopes (root_id TEXT NOT NULL, course_id INTEGER NOT NULL, display_name TEXT NOT NULL, local_folder TEXT NOT NULL DEFAULT '', enabled INTEGER NOT NULL, auto_sync INTEGER NOT NULL DEFAULT 0, managed_directory INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(root_id, course_id))")

        let database = try SyncDatabase(url: url)
        #expect(try raw.query("SELECT name FROM pragma_table_info('pending_operations')").contains("expected_local_sha256"))
        #expect(try raw.query("SELECT name FROM pragma_table_info('pending_operations')").contains("remote_sha256"))
        #expect(try raw.query("SELECT name FROM pragma_table_info('pending_operations')").contains("remote_revision"))
        #expect(try raw.query("SELECT name FROM pragma_table_info('pending_operations')").contains("phase"))
        #expect(try raw.query("SELECT name FROM pragma_table_info('sync_scopes')").contains("directory_device"))
        #expect(try raw.query("SELECT name FROM pragma_table_info('sync_scopes')").contains("directory_inode"))
        #expect(try await database.pendingOperations(rootID: UUID()).isEmpty)
        #expect(try await database.scopes(rootID: UUID()).isEmpty)
    }

    @Test func reopeningClearsPartiallyAttributedModuleOwners() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let rootID = UUID()
        let database = try SyncDatabase(url: url)
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        for remoteID in ["course-only", "module-only"] {
            try await database.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: remoteID, relativePath: try RelativePath("Course/\(remoteID).txt"), sha256: "hash", remoteRevision: "1", courseID: 3, moduleID: 4))
        }
        try RawSQLite(url: url).execute("PRAGMA ignore_check_constraints = ON; UPDATE items SET module_id = NULL WHERE remote_id = 'course-only'; UPDATE items SET course_id = NULL WHERE remote_id = 'module-only'")

        let reopened = try SyncDatabase(url: url)
        let baselines = try await reopened.baselines(rootID: rootID)

        #expect(baselines["course-only"]?.courseID == nil && baselines["course-only"]?.moduleID == nil)
        #expect(baselines["module-only"]?.courseID == nil && baselines["module-only"]?.moduleID == nil)
        try await reopened.backfillModuleOwnership(rootID: rootID, files: [ownershipFile("course-only"), ownershipFile("module-only")])
        #expect(await reopened.ownershipBackfillCounters == OwnershipBackfillCounters(transactions: 1, updates: 2))
        for id in ["course-only", "module-only"] {
            let migrated = try await reopened.baseline(rootID: rootID, remoteID: id)
            #expect(migrated?.courseID == 1 && migrated?.moduleID == 10)
        }
    }

    /// Current ownership and missing rows must not acquire a write lock or attempt UPDATEs.
    @Test func ownershipBackfillDoesNoWorkWithoutLegacyCandidates() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: "owned", relativePath: try RelativePath("Course/a.txt"), sha256: "hash", remoteRevision: "1", courseID: 1, moduleID: 10))
        let before = await database.writeCounters()
        try await database.backfillModuleOwnership(rootID: rootID, files: [ownershipFile("owned"), ownershipFile("missing")])
        try await database.backfillModuleOwnership(rootID: rootID, files: [])
        #expect(await database.ownershipBackfillCounters == OwnershipBackfillCounters())
        #expect(await database.writeCounters().since(before) == SyncDatabaseWriteCounters())
        try await database.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: "later", relativePath: try RelativePath("Course/later.txt"), sha256: "hash", remoteRevision: "1"))
        try await database.backfillModuleOwnership(rootID: rootID, files: [ownershipFile("later")])
        #expect(try await database.baseline(rootID: rootID, remoteID: "later")?.moduleID == 10)
        #expect(await database.ownershipBackfillCounters == OwnershipBackfillCounters(transactions: 1, updates: 1))
    }

    /// Migrate only unambiguous legacy rows in this root, and discover later legacy arrivals.
    @Test func ownershipBackfillMigratesOnlyMatchingLegacyRows() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID(), other = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.registerRoot(id: other, canonicalPath: root.path + "/other")
        for (id, owner) in [("legacy", rootID), ("absent", rootID), ("ambiguous", rootID), ("legacy", other)] {
            try await database.upsertBaseline(rootID: owner, baseline: Baseline(remoteID: id, relativePath: try RelativePath("Course/\(id).txt"), sha256: "hash", remoteRevision: "1"))
        }
        let files = [ownershipFile("legacy"), ownershipFile("legacy"), ownershipFile("ambiguous"), ownershipFile("ambiguous", module: 11), ownershipFile("missing")]
        try await database.backfillModuleOwnership(rootID: rootID, files: files)
        #expect(await database.ownershipBackfillCounters == OwnershipBackfillCounters(transactions: 1, updates: 1))
        #expect(try await database.baseline(rootID: rootID, remoteID: "legacy")?.moduleID == 10)
        for (id, owner) in [("absent", rootID), ("ambiguous", rootID), ("legacy", other)] {
            #expect(try await database.baseline(rootID: owner, remoteID: id)?.courseID == nil)
        }
        try await database.backfillModuleOwnership(rootID: rootID, files: files)
        #expect(await database.ownershipBackfillCounters == OwnershipBackfillCounters(transactions: 1, updates: 1))
        try await database.backfillModuleOwnership(rootID: rootID, files: [ownershipFile("absent")])
        #expect(try await database.baseline(rootID: rootID, remoteID: "absent")?.courseID == 1)
        #expect(await database.ownershipBackfillCounters == OwnershipBackfillCounters(transactions: 2, updates: 2))
    }

    /// Candidate query failures must propagate, rather than treating an unreadable DB as current.
    @Test func ownershipBackfillRejectsAnUnreadableCandidateTable() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let database = try SyncDatabase(url: url)
        try RawSQLite(url: url).execute("DROP TABLE items")
        await #expect(throws: SyncDatabaseError.self) {
            try await database.backfillModuleOwnership(rootID: UUID(), files: [ownershipFile("missing")])
        }
    }

    @Test func firstObservationLookupScalesWithListing() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let files = (0..<2000).map { ownershipFile("file-\($0)") }
        let first = Date(timeIntervalSince1970: 100)
        try await database.recordFirstObservations(rootID: rootID, files: files, at: first)
        let listing = Array(files.prefix(10))
        try await database.recordFirstObservations(rootID: rootID, files: listing, at: first)
        _ = await database.statementVMSteps(reset: true)
        let before = await database.writeCounters()
        try await database.recordFirstObservations(rootID: rootID, files: listing, at: Date(timeIntervalSince1970: 200))
        let steps = await database.statementVMSteps(reset: true)
        #expect(steps < 500)
        #expect(await database.writeCounters().since(before) == SyncDatabaseWriteCounters())
        let other = UUID()
        try await database.registerRoot(id: other, canonicalPath: root.path + "/other")
        let later = Date(timeIntervalSince1970: 200)
        let newFile = ownershipFile("new")
        try await database.recordFirstObservations(rootID: rootID, files: [listing[0], newFile], at: later)
        try await database.recordFirstObservations(rootID: other, files: [listing[0]], at: later)
        let dates = try await database.firstSeenDates(rootID: rootID)
        #expect(dates[listing[0].id] == first)
        #expect(dates[newFile.id] == later)
        #expect(try await database.firstSeenDates(rootID: other)[listing[0].id] == later)
    }

    @Test func firstObservationMatchesCanonicallyEquivalentRemoteIDs() async throws {
        // Remote IDs embed the filename. Swift compares strings by canonical equivalence, SQLite by
        // bytes: the NFC spelling of a name first seen in NFD is the same file, not a new sighting.
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let decomposed = ownershipFile("1:10:/:Lezione e\u{301}.pdf")
        let composed = ownershipFile("1:10:/:Lezione \u{e9}.pdf")
        #expect(Array(decomposed.id.utf8) != Array(composed.id.utf8))
        let first = Date(timeIntervalSince1970: 100)
        try await database.recordFirstObservations(rootID: rootID, files: [decomposed], at: first)
        let before = await database.writeCounters()
        try await database.recordFirstObservations(rootID: rootID, files: [composed], at: Date(timeIntervalSince1970: 200))
        #expect(await database.writeCounters().since(before) == SyncDatabaseWriteCounters())
        let dates = try await database.firstSeenDates(rootID: rootID)
        #expect(dates.count == 1)
        #expect(dates[composed.id] == first)
    }

    private func ownershipFile(_ id: String, module: Int64 = 10) -> RemoteFileCandidate {
        RemoteFileCandidate(id: id, courseID: 1, sectionID: 1, moduleID: module, sectionName: "S", moduleName: "A", filename: "a.txt", remoteFilePath: "/", canonicalPluginPath: "/a", downloadURL: nil, size: 1, modifiedAt: nil, observedRevision: "1", isSupported: true)
    }

    @Test func ownershipBackfillSkipsAmbiguousRemoteIDs() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: "shared", relativePath: try RelativePath("Course/shared.txt"), sha256: "hash", remoteRevision: "1"))
        let files = [
            RemoteFileCandidate(id: "shared", courseID: 1, sectionID: 1, moduleID: 10, sectionName: "S", moduleName: "A", filename: "a.txt", remoteFilePath: "/", canonicalPluginPath: "/a", downloadURL: nil, size: 1, modifiedAt: nil, observedRevision: "1", isSupported: true),
            RemoteFileCandidate(id: "shared", courseID: 1, sectionID: 1, moduleID: 11, sectionName: "S", moduleName: "B", filename: "b.txt", remoteFilePath: "/", canonicalPluginPath: "/b", downloadURL: nil, size: 1, modifiedAt: nil, observedRevision: "1", isSupported: true),
        ]

        try await database.backfillModuleOwnership(rootID: rootID, files: files)

        #expect(try await database.baseline(rootID: rootID, remoteID: "shared")?.courseID == nil)
        #expect(try await database.baseline(rootID: rootID, remoteID: "shared")?.moduleID == nil)
    }

    @Test func syncRejectsDuplicateRemoteIDsBeforePlanning() throws {
        let files = [
            RemoteFileCandidate(id: "shared", courseID: 1, sectionID: 1, moduleID: 10, sectionName: "S", moduleName: "A", filename: "a.txt", remoteFilePath: "/", canonicalPluginPath: "/a", downloadURL: nil, size: 1, modifiedAt: nil, observedRevision: "1", isSupported: true),
            RemoteFileCandidate(id: "shared", courseID: 1, sectionID: 1, moduleID: 11, sectionName: "S", moduleName: "B", filename: "b.txt", remoteFilePath: "/", canonicalPluginPath: "/b", downloadURL: nil, size: 1, modifiedAt: nil, observedRevision: "1", isSupported: true),
        ]

        #expect(throws: SyncDatabaseError.execution) { try SyncCoordinator.validateUniqueRemoteIDs(files) }
    }

    @Test func conflictsTableIsIndexedForOpenConflictLookups() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        _ = try SyncDatabase(url: url)

        let raw = try RawSQLite(url: url)
        let indexes = try raw.query("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'conflicts'")
        #expect(indexes.contains("conflicts_root_remote_status"))
        #expect(try raw.query("SELECT name FROM pragma_index_info('conflicts_root_remote_status') ORDER BY seqno") == ["root_id", "remote_id", "status"])
        let plan = try raw.query("EXPLAIN QUERY PLAN SELECT 1 FROM conflicts WHERE root_id = 'r' AND remote_id = 'f' AND remote_revision = '1' AND status = 'open' LIMIT 1", column: 3)
        #expect(plan.contains { $0.contains("USING INDEX conflicts_root_remote_status") }, "plan: \(plan)")
    }

    @Test func scopeLookupReturnsOnlyTheMatchingRow() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let firstRoot = UUID(), secondRoot = UUID()
        try await database.registerRoot(id: firstRoot, canonicalPath: root.path)
        try await database.registerRoot(id: secondRoot, canonicalPath: root.appending(path: "other").path)
        let managed = SyncScope(rootID: firstRoot, courseID: 1, displayName: "Analisi", localFolder: "Analisi", enabled: true, managedDirectory: DirectoryIdentity(device: 7, inode: 42))
        let disabled = SyncScope(rootID: firstRoot, courseID: 2, displayName: "Fisica", localFolder: "Fisica", enabled: false)
        let otherRoot = SyncScope(rootID: secondRoot, courseID: 1, displayName: "Analisi (bis)", localFolder: "Analisi bis", enabled: true)
        for scope in [managed, disabled, otherRoot] { try await database.upsertScope(scope) }

        #expect(try await database.scope(rootID: firstRoot, courseID: 1) == managed)
        #expect(try await database.scope(rootID: firstRoot, courseID: 2) == disabled)
        #expect(try await database.scope(rootID: secondRoot, courseID: 1) == otherRoot)
        #expect(try await database.scope(rootID: firstRoot, courseID: 3) == nil)
        #expect(try await database.scope(rootID: UUID(), courseID: 1) == nil)
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}

struct ReadCase: Sendable, CustomTestStringConvertible {
    let name: String
    let table: String
    let read: @Sendable (SyncDatabase, UUID) async throws -> Void

    var testDescription: String { name }

    static let all: [ReadCase] = [
        ReadCase(name: "rootID", table: "roots") { database, _ in _ = try await database.rootID(canonicalPath: "/nowhere") },
        ReadCase(name: "baseline", table: "items") { database, rootID in _ = try await database.baseline(rootID: rootID, remoteID: "file") },
        ReadCase(name: "detachedPaths", table: "detached_items") { database, rootID in _ = try await database.detachedPaths(rootID: rootID) },
        ReadCase(name: "baselines", table: "items") { database, rootID in _ = try await database.baselines(rootID: rootID) },
        ReadCase(name: "scopes", table: "sync_scopes") { database, rootID in _ = try await database.scopes(rootID: rootID) },
        ReadCase(name: "scope", table: "sync_scopes") { database, rootID in _ = try await database.scope(rootID: rootID, courseID: 1) },
        ReadCase(name: "scopeFolder", table: "sync_scopes") { database, rootID in _ = try await database.scopeFolder(rootID: rootID, courseID: 1) },
        ReadCase(name: "conflicts", table: "conflicts") { database, rootID in _ = try await database.conflicts(rootID: rootID) },
        ReadCase(name: "conflict", table: "conflicts") { database, _ in _ = try await database.conflict(id: UUID()) },
        ReadCase(name: "hasOpenConflict", table: "conflicts") { database, rootID in _ = try await database.hasOpenConflict(rootID: rootID, remoteID: "file", revision: "1") },
        ReadCase(name: "hasOpenConflicts", table: "conflicts") { database, rootID in _ = try await database.hasOpenConflicts(rootID: rootID, prefix: "Course") },
        ReadCase(name: "pendingOperations", table: "pending_operations") { database, rootID in _ = try await database.pendingOperations(rootID: rootID) },
        ReadCase(name: "hasPendingOperations", table: "pending_operations") { database, rootID in _ = try await database.hasPendingOperations(rootID: rootID, prefix: "Course") },
        ReadCase(name: "pendingScopeMoves", table: "pending_scope_moves") { database, rootID in _ = try await database.pendingScopeMoves(rootID: rootID) },
        ReadCase(name: "trackedItemCount", table: "items") { database, rootID in _ = try await database.trackedItemCount(rootID: rootID, prefix: "Course") },
    ]
}

/// A second, independent connection to the same file, used to change or read the database behind `SyncDatabase`'s back.
final class RawSQLite {
    struct Failure: Error { let message: String }

    private var handle: OpaquePointer?

    /// `create` makes a new file, for fixtures that build an older release's database themselves.
    init(url: URL, create: Bool = false) throws {
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0), nil) == SQLITE_OK else {
            defer { sqlite3_close(handle) }
            throw Failure(message: String(cString: sqlite3_errmsg(handle)))
        }
    }

    deinit { sqlite3_close(handle) }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw Failure(message: String(cString: sqlite3_errmsg(handle))) }
    }

    func query(_ sql: String, column: Int32 = 0) throws -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw Failure(message: String(cString: sqlite3_errmsg(handle))) }
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "")
            case SQLITE_DONE: return rows
            default: throw Failure(message: String(cString: sqlite3_errmsg(handle)))
            }
        }
    }
}

/// Captures the SQLite close result across actor destruction.
private final class SQLiteCloseProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int32?
    var result: Int32? { lock.withLock { value } }
    func record(_ result: Int32) { lock.withLock { value = result } }
}

extension SyncDatabaseTests {
    /// #364: schema 10 predates the new journal columns. Reopen upgrades its existing rows,
    /// conservatively recovers old toggle-less journals, and preserves both kinds of new value.
    /// The second case skips the entire weekly-layout release, with none of its tables present.
    @Test(arguments: [false, true])
    func weekJournalColumnsMigrateSchema10AndSkippedReleases(_ skippedWeekRelease: Bool) async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let rootID = UUID()
        let database = try SyncDatabase(url: url)
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
        let path = try RelativePath("Course/a.pdf")
        let baseline = Baseline(remoteID: "a", relativePath: path, sha256: "hash", remoteRevision: "1", courseID: 1, moduleID: 100)
        try await database.upsertBaseline(rootID: rootID, baseline: baseline)
        let operation = PendingOperation(rootID: rootID, remoteID: "download", destination: try RelativePath("Course/b.pdf"), stagePath: try RelativePath(internal: ".beepbar-staging/test"), expectedLocal: .missing, remoteSHA256: "hash", remoteRevision: "1")
        try await database.beginOperation(operation)
        let move = PendingLayoutMove(rootID: rootID, courseID: 1, layout: .week, files: [PendingLayoutMoveFile(remoteID: "a", oldPath: path, newPath: try RelativePath("Course/Week/a.pdf"), source: .present(FileSnapshot(device: 1, inode: 2, sha256: "hash")), weekStart: "2025-10-06", requiresUnchangedContents: false)])
        try await database.beginLayoutMove(move)
        await database.clearStatementCache()
        let raw = try RawSQLite(url: url)
        try raw.execute("ALTER TABLE pending_operations DROP COLUMN week_start")
        try raw.execute("ALTER TABLE pending_layout_move_files DROP COLUMN requires_unchanged_contents")
        if skippedWeekRelease {
            try raw.execute("DROP TABLE pending_layout_move_files; DROP TABLE pending_layout_moves; DROP TABLE week_folders; ALTER TABLE items DROP COLUMN week_start; ALTER TABLE sync_scopes DROP COLUMN layout")
        }
        let reopened = try SyncDatabase(url: url)
        #expect(try await reopened.baseline(rootID: rootID, remoteID: "a") == baseline)
        #expect(try await reopened.pendingOperations(rootID: rootID).first?.weekStart == nil)
        if !skippedWeekRelease {
            #expect(try await reopened.pendingLayoutMoves(rootID: rootID).first?.files.first?.requiresUnchangedContents == true)
        }
        try await reopened.markCommitted(id: operation.id, baseline: Baseline(remoteID: "download", relativePath: operation.destination, sha256: "hash", remoteRevision: "1"))
        try await reopened.recordWeekStarts(rootID: rootID, ["a": "2025-10-06"])
        try await reopened.migrate() // idempotent and preserves the stored week
        #expect(try await reopened.weekStarts(rootID: rootID)["a"] == "2025-10-06")
    }

    /// #364: adoption stores its first week in the same SQL statement as its baseline. Later
    /// upserts preserve it, and re-uploads transfer the old week rather than the new Moodle date.
    @Test func adoptionAndReuploadCommitWeeksWithBaselines() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let rootID = UUID()
        let database = try SyncDatabase(url: url)
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let path = try RelativePath("Course/a.pdf")
        let baseline = Baseline(remoteID: "a", relativePath: path, sha256: "hash", remoteRevision: "1", courseID: 1, moduleID: 100)
        try await database.upsertBaseline(rootID: rootID, baseline: baseline, weekStart: "2025-10-06")
        let reopened = try SyncDatabase(url: url)
        #expect(try await reopened.weekStarts(rootID: rootID) == ["a": "2025-10-06"])
        try await reopened.upsertBaseline(rootID: rootID, baseline: baseline, weekStart: "2025-10-13")
        let replacement = Baseline(remoteID: "b", relativePath: path, sha256: "hash", remoteRevision: "2", courseID: 1, moduleID: 100)
        let placement = RemotePlacement(sectionName: "", moduleName: "", isSingleFileResource: false)
        #expect(try await reopened.transferBaseline(rootID: rootID, from: "a", at: path, to: replacement, placement: placement, weekStart: "2025-10-20"))
        #expect(try await reopened.weekStarts(rootID: rootID) == ["b": "2025-10-06"])
    }
}
