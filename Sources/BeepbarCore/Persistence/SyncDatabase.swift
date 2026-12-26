import CSQLite
import Foundation

public enum SyncDatabaseError: Error, Sendable, Equatable {
    case open
    case statement
    case execution
    case invalidPath
    case legacyPendingOperation
}

/// A validated, stable account identity. Site IDs are the host's canonical Moodle site IDs.
public struct SyncRootOwner: Sendable, Equatable {
    public let siteID: String
    public let userID: Int64

    public init?(siteID: String, userID: Int64) {
        guard MoodleSite.all.contains(where: { $0.id == siteID }), userID > 0 else { return nil }
        self.siteID = siteID
        self.userID = userID
    }
}

/// What the database records about a folder, as seen by one caller. A record only: nothing here
/// restricts any other operation on the root.
public enum SyncRootAccess: Sendable, Equatable {
    /// No record under either path. Not evidence that the folder is new or empty.
    case unregistered
    /// The caller is the recorded owner.
    case owned(UUID)
    /// Registered without an owner: existing data whose account is unknown.
    case unowned(UUID)
    /// An owner is recorded and the caller is not it, including a caller with no identity.
    case differentOwner(UUID)
    /// The two paths resolve to distinct records; neither can be silently selected.
    case ambiguous
}

private final class SQLiteHandle: @unchecked Sendable {
    let pointer: OpaquePointer?
    var statements: [String: OpaquePointer] = [:]
    var prepareCount = 0
#if DEBUG
    var closeObserver: (@Sendable (Int32) -> Void)?
#endif
    /// Write transactions this connection committed, counted by SQLite's commit hook. Owned here so
    /// it lives exactly as long as the connection the hook belongs to: `sqlite3_close` runs in
    /// `deinit`, before the stored properties are released.
    let commits = CommitCounter()

    init(_ pointer: OpaquePointer?) {
        self.pointer = pointer
        // A commit hook only observes: returning 0 lets every commit through. It fires for each
        // committed write transaction, including an explicit one that changed no row and a write
        // statement that matched none, and never for reads. Unlike `sqlite3_wal_hook`, it doesn't
        // replace the WAL auto-checkpoint, so counting changes nothing about how the database runs.
        sqlite3_commit_hook(pointer, { context in
            Unmanaged<CommitCounter>.fromOpaque(context!).takeUnretainedValue().value += 1
            return 0
        }, Unmanaged.passUnretained(commits).toOpaque())
    }
    func clearStatements() {
        for statement in statements.values { sqlite3_finalize(statement) }
        statements.removeAll()
    }

    deinit {
        clearStatements()
#if DEBUG
        let result = sqlite3_close(pointer)
        closeObserver?(result)
#else
        sqlite3_close(pointer)
#endif
    }
}

/// Only touched from inside `sqlite3_step`, on the `SyncDatabase` actor that owns the connection.
private final class CommitCounter: @unchecked Sendable {
    var value = 0
}

/// How much one `SyncDatabase` connection has written since it opened, for the benchmark harness and
/// for tests that prove a run wrote nothing. Three separate measures, because they answer different
/// questions:
/// - `rowChanges` (`sqlite3_total_changes64`): rows inserted, updated or deleted, including an update
///   that rewrote a row with the same values and rows of a transaction later rolled back.
/// - `commits`: write transactions committed. An empty `BEGIN IMMEDIATE … COMMIT` or an `UPDATE`
///   matching no row still counts. Only a commit that wrote pages appends to the WAL and, with
///   `synchronous = FULL`, waits for an `fsync`; an empty one costs a lock round trip.
/// - `pagesWritten` (`SQLITE_DBSTATUS_CACHE_WRITE`): database pages written to the WAL, i.e. WAL
///   frames. SQLite doesn't dirty a page an `UPDATE` leaves byte-identical, so an identical update
///   counts a row change and a commit without a page (an identical upsert still writes one).
/// `PRAGMA data_version` would not do: it ignores the connection's own commits.
package struct SyncDatabaseWriteCounters: Sendable, Equatable, Codable {
    package var rowChanges: Int64
    package var commits: Int
    package var pagesWritten: Int

    package init(rowChanges: Int64 = 0, commits: Int = 0, pagesWritten: Int = 0) {
        self.rowChanges = rowChanges
        self.commits = commits
        self.pagesWritten = pagesWritten
    }

    /// What was written between `earlier` and `self`, both read from the same connection.
    package func since(_ earlier: SyncDatabaseWriteCounters) -> SyncDatabaseWriteCounters {
        SyncDatabaseWriteCounters(rowChanges: rowChanges - earlier.rowChanges, commits: commits - earlier.commits, pagesWritten: pagesWritten - earlier.pagesWritten)
    }
}

/// Backfill SQL attempts on one connection, distinct from rows changed or pages written.
package struct OwnershipBackfillCounters: Sendable, Equatable, Codable {
    package var transactions = 0
    package var updates = 0
    package init(transactions: Int = 0, updates: Int = 0) {
        self.transactions = transactions
        self.updates = updates
    }
    package func since(_ earlier: Self) -> Self {
        Self(transactions: transactions - earlier.transactions, updates: updates - earlier.updates)
    }
}

/// Advances `statement` by one row: `true` on `SQLITE_ROW`, `false` on `SQLITE_DONE`. Any other result
/// (`SQLITE_BUSY`, `SQLITE_IOERR`, `SQLITE_CORRUPT`, `SQLITE_FULL`, ...) is an error and must never be
/// mistaken for the end of the result set, or callers would act on a truncated view of the database.
private func stepRow(_ statement: OpaquePointer) throws -> Bool {
    switch sqlite3_step(statement) {
    case SQLITE_ROW: return true
    case SQLITE_DONE: return false
    default: throw SyncDatabaseError.execution
    }
}

public actor SyncDatabase {
    private let handle: SQLiteHandle
    /// Full baseline reads attempted by this connection, including reads that fail.
    package private(set) var baselineReadAttempts = 0
    /// Override-name SQL attempts, including failed statements, on this connection only.
    package private(set) var moduleOverrideUpdateAttempts = 0
    package private(set) var ownershipBackfillCounters = OwnershipBackfillCounters()
    private var database: OpaquePointer? { handle.pointer }

    public init(url: URL) throws {
        try self.init(url: url, durability: .durable)
    }

    package init(url: URL, durability: StoreDurability) throws {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(database)
            throw SyncDatabaseError.open
        }
        self.handle = SQLiteHandle(database)
        guard sqlite3_busy_timeout(database, 5000) == SQLITE_OK else { throw SyncDatabaseError.open }
        try Self.execute(database, "PRAGMA foreign_keys = ON")
        try Self.execute(database, "PRAGMA journal_mode = WAL")
        // Every change to a synced file is journaled first: a pending row, then the filesystem
        // change (each `FileStore` rename is followed by `fsync`), then the commit that finishes
        // it. Recovery relies on the row reaching the disk before the change it describes. In WAL
        // mode the system SQLite defaults to NORMAL, which syncs the log only at checkpoints: a
        // kernel panic or power cut can then drop rows that were already committed while the
        // rename they describe survives, leaving an installed file or a moved course folder that
        // no pending row explains. FULL syncs the log on every commit. Process crashes were
        // already safe under NORMAL (a committed row is in the log file); this is for the machine
        // going down. Commits don't ask for `F_FULLFSYNC` (`PRAGMA fullfsync` stays off; only
        // checkpoints use it, `checkpoint_fullfsync` being on in the system build), and
        // `FileStore` uses plain `fsync`, so on macOS the drive's own cache can still reorder
        // writes on sudden power loss. A run with nothing new writes no WAL frame, and a commit
        // that wrote nothing doesn't sync, so FULL costs it nothing. An explicit `synchronous`
        // holds after switching to WAL, so the order of these two pragmas doesn't matter.
        try Self.execute(database, durability == .durable ? "PRAGMA synchronous = FULL" : "PRAGMA synchronous = OFF")
        try Self.migrate(database)
    }

    /// The durability settings this connection actually runs with, read back from SQLite so tests
    /// check the effective values rather than the statements that set them.
    func durabilitySettings() throws -> (journalMode: String, synchronous: Int32, fullFsync: Int32, checkpointFullFsync: Int32) {
        func value(_ pragma: String) throws -> (text: String?, number: Int32) {
            try withStatement("PRAGMA \(pragma)") { statement in
                guard try stepRow(statement) else { throw SyncDatabaseError.execution }
                return (text(statement, 0), sqlite3_column_int(statement, 0))
            }
        }
        guard let journalMode = try value("journal_mode").text else { throw SyncDatabaseError.execution }
        return (journalMode, try value("synchronous").number, try value("fullfsync").number, try value("checkpoint_fullfsync").number)
    }

    public func migrate() throws {
        handle.clearStatements()
        defer { handle.clearStatements() }
        try Self.migrate(database)
    }

    /// Drops prepared SQL at an account boundary; bindings are cleared after every use.
    public func clearStatementCache() { handle.clearStatements() }

    /// Connection-local counts for verifying reuse and lifecycle.
    package func statementCacheCounters() -> (cached: Int, prepares: Int, busy: Int) {
        var count = 0
        var busy = 0
        var statement = sqlite3_next_stmt(database, nil)
        while let current = statement {
            count += 1
            if sqlite3_stmt_busy(current) != 0 { busy += 1 }
            statement = sqlite3_next_stmt(database, current)
        }
        return (count, handle.prepareCount, busy)
    }

#if DEBUG
    /// Reports the real close result when this test connection is released.
    package func observeCloseForTesting(_ observer: @escaping @Sendable (Int32) -> Void) {
        handle.closeObserver = observer
    }

    package func statementVMSteps(reset: Bool) -> Int {
        var total = 0
        var statement = sqlite3_next_stmt(database, nil)
        while let current = statement {
            total += Int(sqlite3_stmt_status(current, SQLITE_STMTSTATUS_VM_STEP, reset ? 1 : 0))
            statement = sqlite3_next_stmt(database, current)
        }
        return total
    }

    /// Inspects SQLite's actual bindings using synthetic values in tests.
    package func statementCacheContains(_ value: String) -> Bool {
        var statement = sqlite3_next_stmt(database, nil)
        while let current = statement {
            if let expanded = sqlite3_expanded_sql(current) {
                let found = String(cString: expanded).contains(value)
                sqlite3_free(expanded)
                if found { return true }
            }
            statement = sqlite3_next_stmt(database, current)
        }
        return false
    }
#endif

    /// Everything this connection has written since it opened, opening migrations included; take
    /// the difference of two readings (`since`) to measure one operation.
    package func writeCounters() -> SyncDatabaseWriteCounters {
        var pages: Int32 = 0
        var highwater: Int32 = 0
        sqlite3_db_status(database, SQLITE_DBSTATUS_CACHE_WRITE, &pages, &highwater, 0)
        return SyncDatabaseWriteCounters(rowChanges: sqlite3_total_changes64(database), commits: handle.commits.value, pagesWritten: Int(pages))
    }

    /// Records the sync folder, or brings its row up to date. Called on every launch (before
    /// recovery), on every recovery retry and when a folder is chosen, almost always with the
    /// values already stored. The `WHERE` makes that case write no page: SQLite rewrites a row an
    /// upsert matches even when nothing changes, so without it each launch appended a WAL frame
    /// and, under `synchronous = FULL`, waited for an `fsync`. It still commits an empty write
    /// transaction, which costs a lock round trip but no frame and no `fsync`. `IS NOT`, not `!=`:
    /// with `!=`, a bookmark added or removed would compare as NULL and the change would be lost.
    ///
    /// This can move a record that has an owner to another path: a caller classifies the folder first
    /// and passes the id `classifyRoot` returned for that same folder.
    public func registerRoot(id: UUID, canonicalPath: String, securityBookmark: Data? = nil) throws {
        try withStatement("INSERT INTO roots(id, canonical_path, security_bookmark) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET canonical_path = excluded.canonical_path, security_bookmark = excluded.security_bookmark WHERE canonical_path IS NOT excluded.canonical_path OR security_bookmark IS NOT excluded.security_bookmark") { statement in
            try bind(id.uuidString, to: statement, index: 1)
            try bind(canonicalPath, to: statement, index: 2)
            if let securityBookmark {
                guard sqlite3_bind_blob(statement, 3, [UInt8](securityBookmark), Int32(securityBookmark.count), transientDestructor) == SQLITE_OK else { throw SyncDatabaseError.execution }
            } else { sqlite3_bind_null(statement, 3) }
            try stepDone(statement)
        }
    }

    public func rootID(canonicalPath: String) throws -> UUID? {
        try withStatement("SELECT id FROM roots WHERE canonical_path = ?") { statement in
            try bind(canonicalPath, to: statement, index: 1)
            guard try stepRow(statement) else { return nil }
            guard let id = uuid(statement, 0) else { throw SyncDatabaseError.execution }
            return id
        }
    }

    /// Every registered path, those with an owner first: what a picked folder is compared against
    /// to find its record under another spelling (`FileStore.directoryIdentity`).
    public func registeredRootPaths() throws -> [String] {
        try withStatement("SELECT canonical_path FROM roots LEFT JOIN root_owners ON root_owners.root_id = roots.id ORDER BY root_owners.root_id IS NULL") { statement in
            var paths: [String] = []
            while try stepRow(statement) {
                if let path = text(statement, 0) { paths.append(path) }
            }
            return paths
        }
    }

    /// Looks a folder up by its canonical and formerly picked paths. Never writes. One statement,
    /// so both paths and the owner come from the same snapshot. Paths are matched byte for byte, so
    /// `canonicalPath` must be the canonical on-disk path, or a registered folder reads as unregistered.
    public func classifyRoot(canonicalPath: String, legacyPath: String? = nil, owner: SyncRootOwner?) throws -> SyncRootAccess {
        guard Self.absoluteRootPath(canonicalPath), legacyPath.map(Self.absoluteRootPath) ?? true else { throw SyncDatabaseError.invalidPath }
        return try withStatement("SELECT roots.id, site_id, user_id FROM roots LEFT JOIN root_owners ON root_owners.root_id = roots.id WHERE canonical_path IN (?, ?)") { statement in
            try bind(canonicalPath, to: statement, index: 1)
            try bind(legacyPath ?? canonicalPath, to: statement, index: 2)
            guard try stepRow(statement) else { return .unregistered }
            guard let id = uuid(statement, 0) else { throw SyncDatabaseError.execution }
            let site = text(statement, 1)
            let userID = sqlite3_column_int64(statement, 2)
            guard try !stepRow(statement) else { return .ambiguous }
            guard let site else { return .unowned(id) }
            return owner?.siteID == site && owner?.userID == userID ? .owned(id) : .differentOwner(id)
        }
    }

    /// Creates a root and its owner in one transaction. Returns nil, writing nothing, if either
    /// path is already registered.
    ///
    /// The caller must have established that the folder belongs to `owner`: verified empty under
    /// the root-operation gate, or explicitly confirmed by the user. A missing record is not proof.
    public func createOwnedRoot(canonicalPath: String, legacyPath: String? = nil, securityBookmark: Data? = nil, owner: SyncRootOwner) throws -> UUID? {
        try execute("BEGIN IMMEDIATE")
        var committed = false
        defer { if !committed { try? execute("ROLLBACK") } }
        guard try classifyRoot(canonicalPath: canonicalPath, legacyPath: legacyPath, owner: owner) == .unregistered else { return nil }
        let id = UUID()
        try registerRoot(id: id, canonicalPath: canonicalPath, securityBookmark: securityBookmark)
        try insertRootOwner(id: id, owner: owner)
        try execute("COMMIT")
        committed = true
        return id
    }

    /// Records the owner of a registered root that has none. An owner is never replaced or removed.
    /// Returns `.owned` when `owner` is now or was already recorded; `.differentOwner` or
    /// `.unregistered` write nothing. The same evidence duty as `createOwnedRoot` applies.
    public func bindRoot(id: UUID, owner: SyncRootOwner) throws -> SyncRootAccess {
        try execute("BEGIN IMMEDIATE")
        var committed = false
        defer { if !committed { try? execute("ROLLBACK") } }
        let registered = try withStatement("SELECT 1 FROM roots WHERE id = ?") { statement in
            try bind(id.uuidString, to: statement, index: 1)
            return try stepRow(statement)
        }
        guard registered else { return .unregistered }
        if let recorded = try rootOwner(id: id) { return recorded == owner ? .owned(id) : .differentOwner(id) }
        try insertRootOwner(id: id, owner: owner)
        try execute("COMMIT")
        committed = true
        return .owned(id)
    }

    private func insertRootOwner(id: UUID, owner: SyncRootOwner) throws {
        try withStatement("INSERT INTO root_owners(root_id, site_id, user_id) VALUES (?, ?, ?)") { statement in
            try bind(id.uuidString, to: statement, index: 1)
            try bind(owner.siteID, to: statement, index: 2)
            try bind(owner.userID, to: statement, index: 3)
            try stepDone(statement)
        }
    }

    private static func absoluteRootPath(_ path: String) -> Bool {
        // A NUL would truncate the text SQLite compares.
        guard !path.utf8.contains(0) else { return false }
#if os(Windows)
        let bytes = Array(path.utf8)
        if bytes.count >= 3, (65...90).contains(bytes[0]) || (97...122).contains(bytes[0]) {
            return bytes[1] == 58 && (bytes[2] == 92 || bytes[2] == 47)
        }
        // UNC needs both a server and a share.
        return path.hasPrefix("\\\\") && path.dropFirst(2).split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\\" || $0 == "/" })
            .prefix(2).filter({ !$0.isEmpty }).count == 2
#else
        return path.hasPrefix("/")
#endif
    }

    /// The recorded owner, `nil` when none. A stored site this build does not know throws, so the
    /// root fails closed instead of reading as unowned.
    public func rootOwner(id: UUID) throws -> SyncRootOwner? {
        try withStatement("SELECT site_id, user_id FROM root_owners WHERE root_id = ?") { statement in
            try bind(id.uuidString, to: statement, index: 1)
            guard try stepRow(statement) else { return nil }
            guard let site = text(statement, 0), let owner = SyncRootOwner(siteID: site, userID: sqlite3_column_int64(statement, 1)) else { throw SyncDatabaseError.execution }
            return owner
        }
    }

    public func baseline(rootID: UUID, remoteID: String) throws -> Baseline? {
        try withStatement("SELECT relative_path, base_sha256, remote_revision, course_id, module_id, user_placement FROM items WHERE root_id = ? AND remote_id = ?") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            try bind(remoteID, to: statement, index: 2)
            guard try stepRow(statement) else { return nil }
            guard let pathText = sqlite3_column_text(statement, 0), let hashText = sqlite3_column_text(statement, 1), let revisionText = sqlite3_column_text(statement, 2) else { throw SyncDatabaseError.execution }
            let path = try RelativePath(String(cString: pathText))
            return Baseline(remoteID: remoteID, relativePath: path, sha256: String(cString: hashText), remoteRevision: String(cString: revisionText), courseID: optionalInt64(statement, 3), moduleID: optionalInt64(statement, 4), userPlacement: text(statement, 5).flatMap(UserPlacement.init(rawValue:)))
        }
    }

    public func migrateLegacyBaseline(rootID: UUID, legacyRemoteID: String, remoteID: String, courseID: Int64, moduleID: Int64) throws -> Baseline? {
        try execute("BEGIN IMMEDIATE")
        do {
            guard try baseline(rootID: rootID, remoteID: remoteID) == nil,
                  let legacy = try baseline(rootID: rootID, remoteID: legacyRemoteID),
                  !(try hasOpenConflictForMigration(rootID: rootID, remoteID: legacyRemoteID)),
                  !(try hasOpenConflictForMigration(rootID: rootID, remoteID: remoteID)),
                  !(try hasPendingOperationForMigration(rootID: rootID, remoteID: legacyRemoteID)),
                  !(try hasPendingOperationForMigration(rootID: rootID, remoteID: remoteID)) else {
                try execute("COMMIT")
                return nil
            }
            try withStatement("UPDATE items SET remote_id = ?, last_seen_at = ?, course_id = ?, module_id = ? WHERE root_id = ? AND remote_id = ?") { statement in
                try bind(remoteID, to: statement, index: 1)
                sqlite3_bind_double(statement, 2, Date().timeIntervalSince1970)
                guard sqlite3_bind_int64(statement, 3, courseID) == SQLITE_OK, sqlite3_bind_int64(statement, 4, moduleID) == SQLITE_OK else { throw SyncDatabaseError.execution }
                try bind(rootID.uuidString, to: statement, index: 5)
                try bind(legacyRemoteID, to: statement, index: 6)
                try stepDone(statement)
            }
            try execute("COMMIT")
            return Baseline(remoteID: remoteID, relativePath: legacy.relativePath, sha256: legacy.sha256, remoteRevision: legacy.remoteRevision, courseID: courseID, moduleID: moduleID)
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    public func baselines(rootID: UUID) throws -> [String: Baseline] {
        baselineReadAttempts += 1
        return try withStatement("SELECT remote_id, relative_path, base_sha256, remote_revision, course_id, module_id, user_placement FROM items WHERE root_id = ?") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var values: [String: Baseline] = [:]
            while try stepRow(statement) {
                guard let remoteID = text(statement, 0), let pathText = text(statement, 1), let hashText = text(statement, 2), let revisionText = text(statement, 3) else { throw SyncDatabaseError.execution }
                values[remoteID] = Baseline(remoteID: remoteID, relativePath: try RelativePath(pathText), sha256: hashText, remoteRevision: revisionText, courseID: optionalInt64(statement, 4), moduleID: optionalInt64(statement, 5), userPlacement: text(statement, 6).flatMap(UserPlacement.init(rawValue:)))
            }
            return values
        }
    }

    /// Commits the chosen week with adoption; later updates preserve an existing week (#364).
    public func upsertBaseline(rootID: UUID, baseline: Baseline, weekStart: String? = nil) throws {
        try withStatement("INSERT INTO items(root_id, remote_id, relative_path, base_sha256, remote_revision, last_seen_at, course_id, module_id, week_start) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(root_id, remote_id) DO UPDATE SET relative_path = excluded.relative_path, base_sha256 = excluded.base_sha256, remote_revision = excluded.remote_revision, last_seen_at = excluded.last_seen_at, course_id = COALESCE(excluded.course_id, items.course_id), module_id = COALESCE(excluded.module_id, items.module_id), week_start = COALESCE(items.week_start, excluded.week_start)") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            try bind(baseline.remoteID, to: statement, index: 2)
            try bind(baseline.relativePath.value, to: statement, index: 3)
            try bind(baseline.sha256, to: statement, index: 4)
            try bind(baseline.remoteRevision, to: statement, index: 5)
            sqlite3_bind_double(statement, 6, Date().timeIntervalSince1970)
            try bind(baseline.courseID, to: statement, index: 7)
            try bind(baseline.moduleID, to: statement, index: 8)
            try bind(weekStart, to: statement, index: 9)
            try stepDone(statement)
        }
        try deleteRows("detached_items", rootID: rootID, remoteID: baseline.remoteID)
    }

    public func backfillModuleOwnership(rootID: UUID, files: [RemoteFileCandidate]) throws {
        // Query each run so newly imported legacy rows remain eligible without taking a write lock.
        let legacyIDs: Set<String> = try withStatement("SELECT remote_id FROM items WHERE root_id = ? AND course_id IS NULL AND module_id IS NULL") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var ids: Set<String> = []
            while try stepRow(statement) {
                guard let remoteID = text(statement, 0) else { throw SyncDatabaseError.execution }
                ids.insert(remoteID)
            }
            return ids
        }
        guard !legacyIDs.isEmpty else { return }
        let owners = Dictionary(grouping: files.filter { legacyIDs.contains($0.id) }, by: \.id).compactMapValues { candidates -> (Int64, Int64)? in
            let values = Set(candidates.map { "\($0.courseID):\($0.moduleID)" })
            guard values.count == 1, let file = candidates.first else { return nil }
            return (file.courseID, file.moduleID)
        }
        guard !owners.isEmpty else { return }
        ownershipBackfillCounters.transactions += 1
        try execute("BEGIN IMMEDIATE")
        do {
            try withStatement("UPDATE items SET course_id = ?, module_id = ? WHERE root_id = ? AND remote_id = ? AND course_id IS NULL AND module_id IS NULL") { statement in
                for (remoteID, owner) in owners {
                    ownershipBackfillCounters.updates += 1
                    try withResetRow(statement) {
                        guard sqlite3_bind_int64(statement, 1, owner.0) == SQLITE_OK,
                              sqlite3_bind_int64(statement, 2, owner.1) == SQLITE_OK else { throw SyncDatabaseError.execution }
                        try bind(rootID.uuidString, to: statement, index: 3)
                        try bind(remoteID, to: statement, index: 4)
                        try stepDone(statement)
                    }
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    public func modulePathOverrides(rootID: UUID, courseID: Int64) throws -> [Int64: ModulePathOverride] {
        try withStatement("SELECT module_id, local_folder, last_known_name FROM module_path_overrides WHERE root_id = ? AND course_id = ? ORDER BY module_id") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            guard sqlite3_bind_int64(statement, 2, courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
            var values: [Int64: ModulePathOverride] = [:]
            while try stepRow(statement) {
                guard let folder = text(statement, 1), let name = text(statement, 2) else { throw SyncDatabaseError.execution }
                let moduleID = sqlite3_column_int64(statement, 0)
                values[moduleID] = ModulePathOverride(rootID: rootID, courseID: courseID, moduleID: moduleID, localFolder: folder, lastKnownName: name)
            }
            return values
        }
    }

    public func modulePathOverrides(rootID: UUID) throws -> [ModulePathOverride] {
        try withStatement("SELECT course_id, module_id, local_folder, last_known_name FROM module_path_overrides WHERE root_id = ? ORDER BY course_id, module_id") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var values: [ModulePathOverride] = []
            while try stepRow(statement) {
                guard let folder = text(statement, 2), let name = text(statement, 3) else { throw SyncDatabaseError.execution }
                values.append(ModulePathOverride(rootID: rootID, courseID: sqlite3_column_int64(statement, 0), moduleID: sqlite3_column_int64(statement, 1), localFolder: folder, lastKnownName: name))
            }
            return values
        }
    }

    public func modulePathOverride(rootID: UUID, courseID: Int64, moduleID: Int64) throws -> ModulePathOverride? {
        try modulePathOverrides(rootID: rootID, courseID: courseID)[moduleID]
    }

    public func updateModulePathOverrideName(rootID: UUID, courseID: Int64, moduleID: Int64, name: String) throws {
        moduleOverrideUpdateAttempts += 1
        try withStatement("UPDATE module_path_overrides SET last_known_name = ? WHERE root_id = ? AND course_id = ? AND module_id = ?") { statement in
            try bind(name, to: statement, index: 1); try bind(rootID.uuidString, to: statement, index: 2)
            guard sqlite3_bind_int64(statement, 3, courseID) == SQLITE_OK, sqlite3_bind_int64(statement, 4, moduleID) == SQLITE_OK else { throw SyncDatabaseError.execution }
            try stepDone(statement)
        }
    }

    /// Where Moodle placed each tracked file when it was last seen, keyed by remote id. Rows
    /// written before this was recorded (every baseline from an older version) have no entry.
    public func remotePlacements(rootID: UUID) throws -> [String: RemotePlacement] {
        try withStatement("SELECT remote_id, placement_section, placement_module, placement_single FROM items WHERE root_id = ? AND placement_section IS NOT NULL AND placement_module IS NOT NULL AND placement_single IS NOT NULL") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var values: [String: RemotePlacement] = [:]
            while try stepRow(statement) {
                guard let remoteID = text(statement, 0), let section = text(statement, 1), let module = text(statement, 2) else { throw SyncDatabaseError.execution }
                values[remoteID] = RemotePlacement(sectionName: section, moduleName: module, isSingleFileResource: sqlite3_column_int64(statement, 3) != 0)
            }
            return values
        }
    }

    /// The Moodle placement recorded for one tracked file.
    public func remotePlacement(rootID: UUID, remoteID: String) throws -> RemotePlacement? {
        try withStatement("SELECT placement_section, placement_module, placement_single FROM items WHERE root_id = ? AND remote_id = ?") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(remoteID, to: statement, index: 2)
            return try stepRow(statement) ? placement(statement, from: 0) : nil
        }
    }

    /// Stores the Moodle placement of tracked files in one transaction. With `onlyIfMissing`, a
    /// placement already recorded is kept: that is how files downloaded by this run, and every
    /// baseline from an older version, get their first placement without hiding a move.
    public func recordRemotePlacements(rootID: UUID, _ placements: [String: RemotePlacement], onlyIfMissing: Bool) throws {
        guard !placements.isEmpty else { return }
        let sql = "UPDATE items SET placement_section = ?, placement_module = ?, placement_single = ? WHERE root_id = ? AND remote_id = ?" + (onlyIfMissing ? " AND placement_section IS NULL" : "")
        try execute("BEGIN IMMEDIATE")
        do {
            try withStatement(sql) { statement in
                for (remoteID, placement) in placements {
                    try withResetRow(statement) {
                        try bindPlacement(placement, to: statement, from: 1)
                        try bind(rootID.uuidString, to: statement, index: 4)
                        try bind(remoteID, to: statement, index: 5)
                        try stepDone(statement)
                    }
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    private func bindPlacement(_ placement: RemotePlacement?, to statement: OpaquePointer, from index: Int32) throws {
        guard let placement else {
            sqlite3_bind_null(statement, index); sqlite3_bind_null(statement, index + 1); sqlite3_bind_null(statement, index + 2)
            return
        }
        try bind(placement.sectionName, to: statement, index: index)
        try bind(placement.moduleName, to: statement, index: index + 1)
        guard sqlite3_bind_int64(statement, index + 2, placement.isSingleFileResource ? 1 : 0) == SQLITE_OK else { throw SyncDatabaseError.execution }
    }

    private func placement(_ statement: OpaquePointer, from column: Int32) -> RemotePlacement? {
        guard let section = text(statement, column), let module = text(statement, column + 1), sqlite3_column_type(statement, column + 2) != SQLITE_NULL else { return nil }
        return RemotePlacement(sectionName: section, moduleName: module, isSingleFileResource: sqlite3_column_int64(statement, column + 2) != 0)
    }

    // MARK: Moves made to follow Moodle

    /// Journals moves before their files are renamed (see `PendingRemoteMove`).
    public func beginRemoteMoves(rootID: UUID, _ moves: [PendingRemoteMove]) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try withStatement("INSERT OR REPLACE INTO pending_remote_moves(root_id, remote_id, batch_id, from_path, to_path, sha256, placement_section, placement_module, placement_single) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)") { statement in
                for move in moves {
                    try withResetRow(statement) {
                        try bind(rootID.uuidString, to: statement, index: 1); try bind(move.remoteID, to: statement, index: 2)
                        try bind(move.batchID.uuidString, to: statement, index: 3)
                        try bind(move.from.value, to: statement, index: 4); try bind(move.to.value, to: statement, index: 5)
                        try bind(move.sha256, to: statement, index: 6)
                        try bindPlacement(move.placement, to: statement, from: 7)
                        try stepDone(statement)
                    }
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    public func pendingRemoteMoves(rootID: UUID) throws -> [PendingRemoteMove] {
        try withStatement("SELECT remote_id, batch_id, from_path, to_path, sha256, placement_section, placement_module, placement_single FROM pending_remote_moves WHERE root_id = ? ORDER BY batch_id, remote_id") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var moves: [PendingRemoteMove] = []
            while try stepRow(statement) {
                guard let remoteID = text(statement, 0), let batch = uuid(statement, 1), let from = text(statement, 2), let to = text(statement, 3), let sha = text(statement, 4) else { throw SyncDatabaseError.execution }
                moves.append(PendingRemoteMove(batchID: batch, remoteID: remoteID, from: try RelativePath(from), to: try RelativePath(to), sha256: sha, placement: placement(statement, from: 5)))
            }
            return moves
        }
    }

    /// Points each baseline at the place its file was moved to, records the placement that caused
    /// the move, and closes the journal rows and any entry about those files, all in one
    /// transaction. Throws, changing nothing, when a baseline is no longer at the path it was
    /// moved from.
    public func commitRemoteMoves(rootID: UUID, _ moves: [PendingRemoteMove]) throws {
        guard !moves.isEmpty else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            for move in moves {
                let sql = move.placement == nil
                    ? "UPDATE items SET relative_path = ? WHERE root_id = ? AND remote_id = ? AND relative_path = ?"
                    : "UPDATE items SET relative_path = ?, placement_section = ?, placement_module = ?, placement_single = ? WHERE root_id = ? AND remote_id = ? AND relative_path = ?"
                try withStatement(sql) { statement in
                    try bind(move.to.value, to: statement, index: 1)
                    var index: Int32 = 2
                    if move.placement != nil { try bindPlacement(move.placement, to: statement, from: 2); index = 5 }
                    try bind(rootID.uuidString, to: statement, index: index); try bind(move.remoteID, to: statement, index: index + 1)
                    try bind(move.from.value, to: statement, index: index + 2)
                    try stepDone(statement)
                    guard sqlite3_changes(database) == 1 else { throw SyncDatabaseError.execution }
                }
                try deleteRows("pending_remote_moves", rootID: rootID, remoteID: move.remoteID)
                if move.placement != nil { try deleteRows("remote_changes", rootID: rootID, remoteID: move.remoteID) }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Drops journal rows for moves that did not happen.
    public func discardRemoteMoves(rootID: UUID, remoteIDs: [String]) throws {
        for remoteID in remoteIDs { try deleteRows("pending_remote_moves", rootID: rootID, remoteID: remoteID) }
    }

    /// Hands a tracked file's baseline over to the new remote item Moodle uploaded with the same
    /// contents, at `baseline.relativePath`. Returns false, changing nothing, when the old baseline
    /// is no longer at `oldPath` or the new item already has a baseline.
    public func transferBaseline(rootID: UUID, from oldRemoteID: String, at oldPath: RelativePath, to baseline: Baseline, placement: RemotePlacement, weekStart: String? = nil) throws -> Bool {
        try execute("BEGIN IMMEDIATE")
        do {
            guard try self.baseline(rootID: rootID, remoteID: baseline.remoteID) == nil,
                  try self.baseline(rootID: rootID, remoteID: oldRemoteID)?.relativePath == oldPath else {
                try execute("COMMIT")
                return false
            }
            // The user's choice of name or place, and the file's identity, belong to the file on
            // disk, which does not change: they go to the new item with the baseline.
            let carried = try withStatement("SELECT local_device, local_inode, user_placement, week_start FROM items WHERE root_id = ? AND remote_id = ?") { statement -> (Int64?, Int64?, String?, String?) in
                try bind(rootID.uuidString, to: statement, index: 1); try bind(oldRemoteID, to: statement, index: 2)
                guard try stepRow(statement) else { return (nil, nil, nil, nil) }
                return (optionalInt64(statement, 0), optionalInt64(statement, 1), text(statement, 2), text(statement, 3))
            }
            try deleteRows("items", rootID: rootID, remoteID: oldRemoteID)
            try deleteRows("remote_changes", rootID: rootID, remoteID: oldRemoteID)
            try upsertBaseline(rootID: rootID, baseline: baseline)
            // The week too: a re-upload stays in its copy's week (sync-behavior §5.1).
            try withStatement("UPDATE items SET placement_section = ?, placement_module = ?, placement_single = ?, local_device = ?, local_inode = ?, user_placement = ?, week_start = ? WHERE root_id = ? AND remote_id = ?") { statement in
                try bindPlacement(placement, to: statement, from: 1)
                try bind(carried.0, to: statement, index: 4); try bind(carried.1, to: statement, index: 5); try bind(carried.2, to: statement, index: 6)
                try bind(carried.3 ?? weekStart, to: statement, index: 7)
                try bind(rootID.uuidString, to: statement, index: 8); try bind(baseline.remoteID, to: statement, index: 9)
                try stepDone(statement)
            }
            try execute("COMMIT")
            return true
        } catch { try? execute("ROLLBACK"); throw error }
    }

    // MARK: Changes waiting for the user's choice

    private static let remoteChangeColumns = "id, course_id, remote_id, kind, relative_path, target_path, new_remote_id, placement_section, placement_module, placement_single, local_sha256, locally_modified, detected_at"

    public func remoteChanges(rootID: UUID) throws -> [RemoteChange] {
        try withStatement("SELECT \(Self.remoteChangeColumns) FROM remote_changes WHERE root_id = ? ORDER BY detected_at DESC, relative_path") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var changes: [RemoteChange] = []
            while try stepRow(statement) { changes.append(try remoteChange(statement, rootID: rootID)) }
            return changes
        }
    }

    public func remoteChange(rootID: UUID, id: UUID) throws -> RemoteChange? {
        try withStatement("SELECT \(Self.remoteChangeColumns) FROM remote_changes WHERE root_id = ? AND id = ?") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(id.uuidString, to: statement, index: 2)
            guard try stepRow(statement) else { return nil }
            return try remoteChange(statement, rootID: rootID)
        }
    }

    private func remoteChange(_ statement: OpaquePointer, rootID: UUID) throws -> RemoteChange {
        guard let id = uuid(statement, 0), let remoteID = text(statement, 2), let kindText = text(statement, 3), let kind = RemoteChange.Kind(rawValue: kindText),
              let path = text(statement, 4), let sha = text(statement, 10) else { throw SyncDatabaseError.execution }
        return RemoteChange(id: id, rootID: rootID, courseID: sqlite3_column_int64(statement, 1), remoteID: remoteID, kind: kind, relativePath: try RelativePath(path), targetPath: try text(statement, 5).map { try RelativePath($0) }, newRemoteID: text(statement, 6), placement: placement(statement, from: 7), localSHA256: sha, isLocallyModified: sqlite3_column_int(statement, 11) != 0, detectedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 12)))
    }

    /// Replaces the entries of `courseIDs` with `desired`, in one transaction: an entry that asks
    /// the same question as before is kept as it is, one no longer needed is closed. Entries of
    /// other courses (not read by this sync) are left alone. Returns the entries that are new.
    @discardableResult
    public func reconcileRemoteChanges(rootID: UUID, courseIDs: Set<Int64>, desired: [RemoteChange]) throws -> [RemoteChange] {
        let existing = try remoteChanges(rootID: rootID).filter { courseIDs.contains($0.courseID) }
        let existingByRemoteID = Dictionary(existing.map { ($0.remoteID, $0) }, uniquingKeysWith: { first, _ in first })
        let desiredIDs = Set(desired.map(\.remoteID))
        var created: [RemoteChange] = []
        // A sync with nothing new must not write: skip the transaction when every entry stands.
        let unchanged = existing.allSatisfy { desiredIDs.contains($0.remoteID) }
            && desired.allSatisfy { change in existingByRemoteID[change.remoteID].map { $0.describesSameChange(as: change) } ?? false }
        guard !unchanged else { return [] }
        try execute("BEGIN IMMEDIATE")
        do {
            for change in existing where !desiredIDs.contains(change.remoteID) {
                try deleteRows("remote_changes", rootID: rootID, remoteID: change.remoteID)
            }
            try withStatement("INSERT OR REPLACE INTO remote_changes(root_id, \(Self.remoteChangeColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)") { statement in
                for change in desired {
                    if let current = existingByRemoteID[change.remoteID], current.describesSameChange(as: change) { continue }
                    try withResetRow(statement) {
                        try bind(rootID.uuidString, to: statement, index: 1); try bind(change.id.uuidString, to: statement, index: 2)
                        guard sqlite3_bind_int64(statement, 3, change.courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
                        try bind(change.remoteID, to: statement, index: 4); try bind(change.kind.rawValue, to: statement, index: 5)
                        try bind(change.relativePath.value, to: statement, index: 6); try bind(change.targetPath?.value, to: statement, index: 7)
                        try bind(change.newRemoteID, to: statement, index: 8)
                        try bindPlacement(change.placement, to: statement, from: 9)
                        try bind(change.localSHA256, to: statement, index: 12)
                        guard sqlite3_bind_int(statement, 13, change.isLocallyModified ? 1 : 0) == SQLITE_OK else { throw SyncDatabaseError.execution }
                        sqlite3_bind_double(statement, 14, change.detectedAt.timeIntervalSince1970)
                        try stepDone(statement)
                    }
                    created.append(change)
                }
            }
            try execute("COMMIT")
            return created
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Records what the user's file contains now, after an action refused to run because it changed.
    public func updateRemoteChangeContents(rootID: UUID, id: UUID, sha256: String, isLocallyModified: Bool) throws {
        try withStatement("UPDATE remote_changes SET local_sha256 = ?, locally_modified = ? WHERE root_id = ? AND id = ?") { statement in
            try bind(sha256, to: statement, index: 1)
            guard sqlite3_bind_int(statement, 2, isLocallyModified ? 1 : 0) == SQLITE_OK else { throw SyncDatabaseError.execution }
            try bind(rootID.uuidString, to: statement, index: 3); try bind(id.uuidString, to: statement, index: 4)
            try stepDone(statement)
        }
    }

    public func deleteRemoteChange(rootID: UUID, id: UUID) throws {
        try withStatement("DELETE FROM remote_changes WHERE root_id = ? AND id = ?") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(id.uuidString, to: statement, index: 2)
            try stepDone(statement)
        }
    }

    /// "Lascia qui": the file stays where it is and Moodle's new placement is recorded, so the
    /// move is not proposed again.
    public func keepInPlace(_ change: RemoteChange) throws {
        guard let placement = change.placement else { throw SyncDatabaseError.execution }
        try execute("BEGIN IMMEDIATE")
        do {
            try withStatement("UPDATE items SET placement_section = ?, placement_module = ?, placement_single = ? WHERE root_id = ? AND remote_id = ? AND relative_path = ?") { statement in
                try bindPlacement(placement, to: statement, from: 1)
                try bind(change.rootID.uuidString, to: statement, index: 4); try bind(change.remoteID, to: statement, index: 5)
                try bind(change.relativePath.value, to: statement, index: 6)
                try stepDone(statement)
                guard sqlite3_changes(database) == 1 else { throw SyncDatabaseError.execution }
            }
            try deleteRemoteChange(rootID: change.rootID, id: change.id)
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Retains identity and location for a file kept outside sync, so only that returning material
    /// can reuse its local copy; an unrelated new download must choose a free name.
    func detachedPaths(rootID: UUID) throws -> [String: RelativePath] {
        try withStatement("SELECT remote_id, relative_path FROM detached_items WHERE root_id = ?") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var values: [String: RelativePath] = [:]
            while try stepRow(statement) {
                guard let id = text(statement, 0), let path = text(statement, 1) else { throw SyncDatabaseError.execution }
                values[id] = try RelativePath(path)
            }
            return values
        }
    }

    func rememberDetachedPath(rootID: UUID, remoteID: String, path: RelativePath) throws {
        try withStatement("INSERT INTO detached_items(root_id, remote_id, relative_path) VALUES (?, ?, ?) ON CONFLICT(root_id, remote_id) DO UPDATE SET relative_path = excluded.relative_path") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            try bind(remoteID, to: statement, index: 2)
            try bind(path.value, to: statement, index: 3)
            try stepDone(statement)
        }
    }

    /// Stops tracking the file and closes its entry, retaining its path when the user keeps it.
    public func stopTracking(_ change: RemoteChange) throws {
        try stopTracking(change, rememberingPath: false)
    }

    func stopTracking(_ change: RemoteChange, rememberingPath: Bool) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            if rememberingPath {
                try rememberDetachedPath(rootID: change.rootID, remoteID: change.remoteID, path: change.relativePath)
            }
            try withStatement("DELETE FROM items WHERE root_id = ? AND remote_id = ? AND relative_path = ?") { statement in
                try bind(change.rootID.uuidString, to: statement, index: 1); try bind(change.remoteID, to: statement, index: 2)
                try bind(change.relativePath.value, to: statement, index: 3)
                try stepDone(statement)
                guard sqlite3_changes(database) == 1 else { throw SyncDatabaseError.execution }
            }
            try deleteRemoteChange(rootID: change.rootID, id: change.id)
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Drops the baseline of a file the user deleted, if it is still at `path`, together with any
    /// entry about it: the file is then downloaded again as a new one.
    public func forgetBaseline(rootID: UUID, remoteID: String, at path: RelativePath) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try withStatement("DELETE FROM items WHERE root_id = ? AND remote_id = ? AND relative_path = ?") { statement in
                try bind(rootID.uuidString, to: statement, index: 1); try bind(remoteID, to: statement, index: 2)
                try bind(path.value, to: statement, index: 3)
                try stepDone(statement)
            }
            try deleteRows("remote_changes", rootID: rootID, remoteID: remoteID)
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    private func deleteRows(_ table: String, rootID: UUID, remoteID: String) throws {
        try withStatement("DELETE FROM \(table) WHERE root_id = ? AND remote_id = ?") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(remoteID, to: statement, index: 2)
            try stepDone(statement)
        }
    }

    // MARK: Files the user renamed or moved (sync-behavior §2.1)

    /// The file identity recorded for each tracked file, with the path it was recorded at. A
    /// baseline whose identity was never recorded (tracked by an older version) is absent.
    public func localIdentities(rootID: UUID) throws -> [String: (path: RelativePath, identity: DirectoryIdentity)] {
        try withStatement("SELECT remote_id, relative_path, local_device, local_inode FROM items WHERE root_id = ? AND local_device IS NOT NULL AND local_inode IS NOT NULL") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var values: [String: (path: RelativePath, identity: DirectoryIdentity)] = [:]
            while try stepRow(statement) {
                guard let remoteID = text(statement, 0), let path = text(statement, 1) else { throw SyncDatabaseError.execution }
                values[remoteID] = (try RelativePath(path), DirectoryIdentity(device: sqlite3_column_int64(statement, 2), inode: UInt64(bitPattern: sqlite3_column_int64(statement, 3))))
            }
            return values
        }
    }

    public func trustedInstallIdentity(rootID: UUID, remoteID: String, path: RelativePath) throws -> DirectoryIdentity? {
        try withStatement("SELECT trusted_device, trusted_inode FROM items WHERE root_id = ? AND remote_id = ? AND relative_path = ? AND trusted_device IS NOT NULL AND trusted_inode IS NOT NULL") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(remoteID, to: statement, index: 2); try bind(path.value, to: statement, index: 3)
            guard try stepRow(statement) else { return nil }
            return DirectoryIdentity(device: sqlite3_column_int64(statement, 0), inode: UInt64(bitPattern: sqlite3_column_int64(statement, 1)))
        }
    }

    /// Records the identity of tracked files, in one transaction, each only while its baseline is
    /// still at the path the identity was read from. Writes nothing when `identities` is empty,
    /// so a sync that found every identity unchanged commits nothing.
    public func recordLocalIdentities(rootID: UUID, _ identities: [String: (path: RelativePath, identity: DirectoryIdentity)]) throws {
        guard !identities.isEmpty else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            try withStatement("UPDATE items SET local_device = ?, local_inode = ? WHERE root_id = ? AND remote_id = ? AND relative_path = ?") { statement in
                for (remoteID, value) in identities.sorted(by: { $0.key < $1.key }) {
                    try withResetRow(statement) {
                        try bind(value.identity.device, to: statement, index: 1)
                        try bind(Int64(bitPattern: value.identity.inode), to: statement, index: 2)
                        try bind(rootID.uuidString, to: statement, index: 3); try bind(remoteID, to: statement, index: 4)
                        try bind(value.path.value, to: statement, index: 5)
                        try stepDone(statement)
                    }
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// The tracked file whose baseline is at `path`, compared as the disk compares names.
    public func baseline(rootID: UUID, at path: RelativePath) throws -> Baseline? {
        let key = path.comparisonKey
        return try baselines(rootID: rootID).values.first { $0.relativePath.comparisonKey == key }
    }

    /// Whether the file waits for a choice or unfinished operation. Only in-app renames and
    /// moves may ignore open conflicts: their journal carries the conflict with the baseline
    /// (#367). Trash and automatic organization must still refuse them.
    public func hasPendingChoice(rootID: UUID, remoteID: String, includingOpenConflicts: Bool = true) throws -> Bool {
        for table in ["remote_changes", "pending_operations", "pending_remote_moves", "pending_local_moves"] {
            let found = try withStatement("SELECT 1 FROM \(table) WHERE root_id = ? AND remote_id = ? LIMIT 1") { statement in
                try bind(rootID.uuidString, to: statement, index: 1); try bind(remoteID, to: statement, index: 2)
                return try stepRow(statement)
            }
            if found { return true }
        }
        guard includingOpenConflicts else { return false }
        return try withStatement("SELECT 1 FROM conflicts WHERE root_id = ? AND remote_id = ? AND status = 'open' LIMIT 1") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(remoteID, to: statement, index: 2)
            return try stepRow(statement)
        }
    }

    /// Points baselines at the places where the user moved their files in Finder or Explorer
    /// (sync-behavior §2.1), and sets the module and week folders those moves imply, in one transaction.
    /// Nothing on disk changes. A baseline no longer at the path it was found missing from is
    /// left alone (another step moved it meanwhile); entries under Da risolvere follow the file.
    public func commitDetectedMoves(rootID: UUID, _ moves: [DetectedLocalMove], moduleFolders: [ModuleFolderChange], weekFolders: [(courseID: Int64, weekStart: String, name: String)] = []) throws {
        guard !moves.isEmpty || !moduleFolders.isEmpty || !weekFolders.isEmpty else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            for move in moves { try applyLocalMove(rootID: rootID, remoteID: move.remoteID, from: move.from, to: move.to, identity: move.identity, userPlacement: move.userPlacement, required: false) }
            for change in moduleFolders {
                try withStatement("INSERT INTO module_path_overrides(root_id, course_id, module_id, local_folder, last_known_name) VALUES (?, ?, ?, ?, ?) ON CONFLICT(root_id, course_id, module_id) DO UPDATE SET local_folder = excluded.local_folder") { statement in
                    try bind(rootID.uuidString, to: statement, index: 1)
                    try bind(change.courseID, to: statement, index: 2); try bind(change.moduleID, to: statement, index: 3)
                    try bind(change.folder, to: statement, index: 4); try bind(change.moduleName, to: statement, index: 5)
                    try stepDone(statement)
                }
            }
            // Paths, placement and folder mapping must survive or roll back together (#364).
            for change in weekFolders {
                try renameWeekFolder(rootID: rootID, courseID: change.courseID, weekStart: change.weekStart, to: change.name)
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// One baseline follows its file from `from` to `to`, with the open entries about it.
    /// `required`: throw when the baseline is not at `from` (an app move journaled for it).
    private func applyLocalMove(rootID: UUID, remoteID: String, from: RelativePath, to: RelativePath, identity: DirectoryIdentity, userPlacement: UserPlacement?, required: Bool) throws {
        try withStatement("UPDATE items SET relative_path = ?, local_device = ?, local_inode = ?, user_placement = ? WHERE root_id = ? AND remote_id = ? AND relative_path = ?") { statement in
            try bind(to.value, to: statement, index: 1)
            try bind(identity.device, to: statement, index: 2); try bind(Int64(bitPattern: identity.inode), to: statement, index: 3)
            try bind(userPlacement?.rawValue, to: statement, index: 4)
            try bind(rootID.uuidString, to: statement, index: 5); try bind(remoteID, to: statement, index: 6)
            try bind(from.value, to: statement, index: 7)
            try stepDone(statement)
        }
        let changed = sqlite3_changes(database)
        if required && changed != 1 { throw SyncDatabaseError.execution }
        guard changed == 1 else { return }
        // Both normal completion and crash recovery call this inside the baseline/journal
        // transaction (#367). Keep the incoming artifact at its actual, private disk path:
        // renaming the user's file never moves that separate copy or changes either hash.
        for table in ["remote_changes", "conflicts"] {
            let status = table == "conflicts" ? " AND status = 'open'" : ""
            try withStatement("UPDATE \(table) SET relative_path = ? WHERE root_id = ? AND remote_id = ? AND relative_path = ?\(status)") { statement in
                try bind(to.value, to: statement, index: 1)
                try bind(rootID.uuidString, to: statement, index: 2); try bind(remoteID, to: statement, index: 3)
                try bind(from.value, to: statement, index: 4)
                try stepDone(statement)
            }
        }
    }

    /// Journals a rename or move made from BeepBar before the file is renamed.
    public func beginLocalMove(rootID: UUID, _ move: PendingLocalMove) throws {
        try withStatement("INSERT INTO pending_local_moves(root_id, remote_id, from_path, to_path, local_device, local_inode, user_placement, origin) VALUES (?, ?, ?, ?, ?, ?, ?, ?)") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(move.remoteID, to: statement, index: 2)
            try bind(move.from.value, to: statement, index: 3); try bind(move.to.value, to: statement, index: 4)
            try bind(move.identity.device, to: statement, index: 5); try bind(Int64(bitPattern: move.identity.inode), to: statement, index: 6)
            try bind(move.userPlacement?.rawValue, to: statement, index: 7); try bind(move.origin.rawValue, to: statement, index: 8)
            try stepDone(statement)
        }
    }

    public func pendingLocalMoves(rootID: UUID) throws -> [PendingLocalMove] {
        try withStatement("SELECT remote_id, from_path, to_path, local_device, local_inode, user_placement, origin FROM pending_local_moves WHERE root_id = ? ORDER BY remote_id") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var moves: [PendingLocalMove] = []
            while try stepRow(statement) {
                guard let remoteID = text(statement, 0), let from = text(statement, 1), let to = text(statement, 2),
                      let origin = text(statement, 6).flatMap(PendingLocalMove.Origin.init(rawValue:)) else { throw SyncDatabaseError.execution }
                moves.append(PendingLocalMove(remoteID: remoteID, from: try RelativePath(from), to: try RelativePath(to), identity: DirectoryIdentity(device: sqlite3_column_int64(statement, 3), inode: UInt64(bitPattern: sqlite3_column_int64(statement, 4))), userPlacement: text(statement, 5).flatMap(UserPlacement.init(rawValue:)), origin: origin))
            }
            return moves
        }
    }

    /// The file was renamed: its baseline, the entries about it and the journal row change in
    /// one transaction. Throws, changing nothing, when the baseline is not at `move.from`.
    public func commitLocalMove(rootID: UUID, _ move: PendingLocalMove) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try applyLocalMove(rootID: rootID, remoteID: move.remoteID, from: move.from, to: move.to, identity: move.identity, userPlacement: move.userPlacement, required: true)
            try deleteRows("pending_local_moves", rootID: rootID, remoteID: move.remoteID)
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// The rename did not happen: only the journal row goes.
    public func discardLocalMove(rootID: UUID, remoteID: String) throws {
        try deleteRows("pending_local_moves", rootID: rootID, remoteID: remoteID)
    }

    // MARK: Files moved to the Trash from BeepBar (sync-behavior §2.2)

    private static let excludedColumns = "remote_id, course_id, module_id, relative_path, base_sha256, remote_revision, placement_section, placement_module, placement_single, user_placement, local_sha256, locally_modified, local_device, local_inode, trash_location, latest_remote_revision, remote_updated_at, notified_revision, excluded_at, phase"

    private func excludedItem(_ statement: OpaquePointer) throws -> ExcludedItem {
        guard let remoteID = text(statement, 0), let path = text(statement, 3), let base = text(statement, 4), let revision = text(statement, 5),
              let local = text(statement, 10), let latest = text(statement, 15), let phase = text(statement, 19).flatMap(ExcludedItem.Phase.init(rawValue:)) else { throw SyncDatabaseError.execution }
        return ExcludedItem(
            remoteID: remoteID, courseID: optionalInt64(statement, 1), moduleID: optionalInt64(statement, 2),
            relativePath: try RelativePath(path), baseSHA256: base, remoteRevision: revision,
            placement: placement(statement, from: 6), userPlacement: text(statement, 9).flatMap(UserPlacement.init(rawValue:)),
            localSHA256: local, isLocallyModified: sqlite3_column_int64(statement, 11) != 0,
            identity: DirectoryIdentity(device: sqlite3_column_int64(statement, 12), inode: UInt64(bitPattern: sqlite3_column_int64(statement, 13))),
            trashLocation: text(statement, 14).map { URL(fileURLWithPath: $0, isDirectory: false) },
            latestRemoteRevision: latest, remoteUpdatedAt: sqlite3_column_type(statement, 16) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(statement, 16)),
            notifiedRevision: text(statement, 17), excludedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 18)), phase: phase)
    }

    /// Every exclusion of the root, the ones being moved to the Trash included.
    public func excludedItems(rootID: UUID) throws -> [ExcludedItem] {
        try withStatement("SELECT \(Self.excludedColumns) FROM excluded_items WHERE root_id = ? ORDER BY excluded_at DESC, remote_id") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var items: [ExcludedItem] = []
            while try stepRow(statement) { items.append(try excludedItem(statement)) }
            return items
        }
    }

    /// Step 1 of «Sposta nel Cestino»: journals the exclusion before the file moves.
    /// A stale exclusion of the same file (an older version downloaded it again, and the baseline
    /// wins) is replaced.
    public func beginExclusion(rootID: UUID, _ item: ExcludedItem) throws {
        try withStatement("INSERT OR REPLACE INTO excluded_items(root_id, \(Self.excludedColumns), week_start) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'trashing', (SELECT week_start FROM items WHERE root_id = ? AND remote_id = ?))") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(item.remoteID, to: statement, index: 2)
            try bind(item.courseID, to: statement, index: 3); try bind(item.moduleID, to: statement, index: 4)
            try bind(item.relativePath.value, to: statement, index: 5); try bind(item.baseSHA256, to: statement, index: 6)
            try bind(item.remoteRevision, to: statement, index: 7); try bindPlacement(item.placement, to: statement, from: 8)
            try bind(item.userPlacement?.rawValue, to: statement, index: 11); try bind(item.localSHA256, to: statement, index: 12)
            try bind(item.isLocallyModified ? 1 : 0, to: statement, index: 13)
            try bind(item.identity.device, to: statement, index: 14); try bind(Int64(bitPattern: item.identity.inode), to: statement, index: 15)
            try bind(item.trashLocation?.path, to: statement, index: 16); try bind(item.latestRemoteRevision, to: statement, index: 17)
            if let date = item.remoteUpdatedAt { sqlite3_bind_double(statement, 18, date.timeIntervalSince1970) } else { sqlite3_bind_null(statement, 18) }
            try bind(item.notifiedRevision, to: statement, index: 19)
            sqlite3_bind_double(statement, 20, item.excludedAt.timeIntervalSince1970)
            try bind(rootID.uuidString, to: statement, index: 21); try bind(item.remoteID, to: statement, index: 22)
            try stepDone(statement)
        }
    }

    /// Step 3: the file is in the Trash. In one transaction the baseline goes and the exclusion
    /// takes effect. Throws, changing nothing, when the baseline is no longer at the trashed path.
    /// `path` is `nil` only in recovery, for a file that no longer has a baseline.
    public func completeExclusion(rootID: UUID, remoteID: String, at path: RelativePath?, trashLocation: URL?) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            if let path {
                try withStatement("DELETE FROM items WHERE root_id = ? AND remote_id = ? AND relative_path = ?") { statement in
                    try bind(rootID.uuidString, to: statement, index: 1); try bind(remoteID, to: statement, index: 2); try bind(path.value, to: statement, index: 3)
                    try stepDone(statement)
                }
                guard sqlite3_changes(database) == 1 else { throw SyncDatabaseError.execution }
            }
            try withStatement("UPDATE excluded_items SET phase = 'excluded', trash_location = ? WHERE root_id = ? AND remote_id = ? AND phase = 'trashing'") { statement in
                try bind(trashLocation?.path, to: statement, index: 1)
                try bind(rootID.uuidString, to: statement, index: 2); try bind(remoteID, to: statement, index: 3)
                try stepDone(statement)
            }
            guard sqlite3_changes(database) == 1 else { throw SyncDatabaseError.execution }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Removes an exclusion: the move to the Trash did not happen, «Scarica di nuovo», Moodle
    /// removed the file, or a baseline for it exists again.
    public func deleteExclusion(rootID: UUID, remoteID: String) throws {
        try deleteRows("excluded_items", rootID: rootID, remoteID: remoteID)
    }

    /// The file is back at `path` (Undo, put back by hand, or the user's copy found by
    /// «Scarica di nuovo»): it is tracked again with the baseline it had, and the exclusion goes,
    /// in one transaction. A Moodle update made meanwhile is then applied by the next sync with
    /// the usual rules, since the baseline is the one from before.
    public func restoreExcluded(rootID: UUID, _ item: ExcludedItem, at path: RelativePath, identity: DirectoryIdentity) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            guard try baseline(rootID: rootID, remoteID: item.remoteID) == nil else { throw SyncDatabaseError.execution }
            let weekStart = try withStatement("SELECT week_start FROM excluded_items WHERE root_id = ? AND remote_id = ?") { statement -> String? in
                try bind(rootID.uuidString, to: statement, index: 1); try bind(item.remoteID, to: statement, index: 2)
                guard try stepRow(statement) else { throw SyncDatabaseError.execution }
                return text(statement, 0)
            }
            try upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: item.remoteID, relativePath: path, sha256: item.baseSHA256, remoteRevision: item.remoteRevision, courseID: item.courseID, moduleID: item.moduleID), weekStart: weekStart)
            try withStatement("UPDATE items SET placement_section = ?, placement_module = ?, placement_single = ?, local_device = ?, local_inode = ?, user_placement = ? WHERE root_id = ? AND remote_id = ?") { statement in
                try bindPlacement(item.placement, to: statement, from: 1)
                try bind(identity.device, to: statement, index: 4); try bind(Int64(bitPattern: identity.inode), to: statement, index: 5)
                try bind(item.userPlacement?.rawValue, to: statement, index: 6)
                try bind(rootID.uuidString, to: statement, index: 7); try bind(item.remoteID, to: statement, index: 8)
                try stepDone(statement)
            }
            try deleteRows("excluded_items", rootID: rootID, remoteID: item.remoteID)
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// What a sync learned about excluded files, in one transaction: newer revisions on Moodle
    /// (`updated`, with when they were seen), revisions reported to the user (`notified`),
    /// exclusions handed to a re-upload with the same contents (`transferred`, old → new id),
    /// and exclusions to forget (`forgotten`). Writes nothing when there is nothing.
    public func recordExcludedChanges(rootID: UUID, updated: [String: String], notified: [String: String], transferred: [String: String], forgotten: Set<String>, at date: Date = Date()) throws {
        guard !updated.isEmpty || !notified.isEmpty || !transferred.isEmpty || !forgotten.isEmpty else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            for (old, new) in transferred.sorted(by: { $0.key < $1.key }) {
                try withStatement("UPDATE excluded_items SET remote_id = ? WHERE root_id = ? AND remote_id = ?") { statement in
                    try bind(new, to: statement, index: 1)
                    try bind(rootID.uuidString, to: statement, index: 2); try bind(old, to: statement, index: 3)
                    try stepDone(statement)
                }
            }
            for remoteID in forgotten.sorted() { try deleteRows("excluded_items", rootID: rootID, remoteID: remoteID) }
            for (remoteID, revision) in updated.sorted(by: { $0.key < $1.key }) {
                try withStatement("UPDATE excluded_items SET latest_remote_revision = ?, remote_updated_at = ? WHERE root_id = ? AND remote_id = ?") { statement in
                    try bind(revision, to: statement, index: 1); sqlite3_bind_double(statement, 2, date.timeIntervalSince1970)
                    try bind(rootID.uuidString, to: statement, index: 3); try bind(remoteID, to: statement, index: 4)
                    try stepDone(statement)
                }
            }
            for (remoteID, revision) in notified.sorted(by: { $0.key < $1.key }) {
                try withStatement("UPDATE excluded_items SET notified_revision = ? WHERE root_id = ? AND remote_id = ?") { statement in
                    try bind(revision, to: statement, index: 1)
                    try bind(rootID.uuidString, to: statement, index: 2); try bind(remoteID, to: statement, index: 3)
                    try stepDone(statement)
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Forgets the root's exclusions (sync-behavior §2.2). The app keeps them with their folder and no longer calls
    /// this; `disableAllScopes` does.
    ///
    /// Only effective exclusions (`excluded`) go. A `trashing` row is the journal of a move to
    /// the Trash: this takes no lease on the root, so that move may be in flight, and deleting its
    /// row would make its final step fail with the file already in the Trash and its baseline kept.
    /// The row is settled by its own action or by `ExclusionJournal` recovery (review of #362).
    public func forgetExclusions(rootID: UUID) throws {
        try withStatement("DELETE FROM excluded_items WHERE root_id = ? AND phase = 'excluded'") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            try stepDone(statement)
        }
    }

    // MARK: «Per settimana» (sync-behavior §5.1)

    /// First sightings in this root, independent of when a file is downloaded or organized (#370).
    public func firstSeenDates(rootID: UUID) throws -> [String: Date] {
        try withStatement("SELECT remote_id, first_seen_at FROM remote_observations WHERE root_id = ?") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var dates: [String: Date] = [:]
            while try stepRow(statement) {
                if let id = text(statement, 0) {
                    dates[id] = Date(timeIntervalSince1970: sqlite3_column_double(statement, 1))
                }
            }
            return dates
        }
    }

    /// Records a listing's first sightings in every layout, so a later Organize uses the original
    /// day (#370). Existing observations are immutable here; unchanged listings write nothing.
    /// The observation's path and revision describe Moodle at that first sighting, not a baseline.
    public func recordFirstObservations(rootID: UUID, files: [RemoteFileCandidate], at date: Date = Date()) throws {
        guard !files.isEmpty else { return }
        let rootKey = rootID.uuidString
        var unseen = try withStatement("SELECT 1 FROM remote_observations WHERE root_id = ? AND remote_id = ?") { statement in
            var result: [RemoteFileCandidate] = []
            for file in files {
                try withResetRow(statement) {
                    try bind(rootKey, to: statement, index: 1)
                    try bind(file.id, to: statement, index: 2)
                    if try !stepRow(statement) { result.append(file) }
                }
            }
            return result
        }
        // The lookup above compares bytes, but remote IDs embed filenames and Swift compares them by
        // canonical equivalence (NFC "é" == NFD "e\u{301}"), as `firstSeenDates` keys do. An ID that
        // misses only by normalization is the same file: re-check non-ASCII misses the Swift way, so a
        // second row cannot overwrite the original first sighting. ASCII misses skip this full read.
        if unseen.contains(where: { !$0.id.utf8.allSatisfy { $0 < 0x80 } }) {
            let known = try firstSeenDates(rootID: rootID)
            unseen.removeAll { known[$0.id] != nil }
        }
        guard !unseen.isEmpty else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            try withStatement("INSERT OR IGNORE INTO remote_observations(root_id, course_id, remote_id, observed_revision, relative_path, size, first_seen_at, last_seen_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)") { statement in
                for file in unseen {
                    try withResetRow(statement) {
                        try bind(rootKey, to: statement, index: 1)
                        guard sqlite3_bind_int64(statement, 2, file.courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
                        try bind(file.id, to: statement, index: 3)
                        try bind(file.observedRevision, to: statement, index: 4)
                        try bind(file.remoteFilePath, to: statement, index: 5)
                        guard sqlite3_bind_int64(statement, 6, file.size) == SQLITE_OK else { throw SyncDatabaseError.execution }
                        sqlite3_bind_double(statement, 7, date.timeIntervalSince1970)
                        sqlite3_bind_double(statement, 8, date.timeIntervalSince1970)
                        try stepDone(statement)
                    }
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// The week of every tracked file that has one, keyed by remote id.
    public func weekStarts(rootID: UUID) throws -> [String: String] {
        try withStatement("SELECT remote_id, week_start FROM items WHERE root_id = ? AND week_start IS NOT NULL") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var values: [String: String] = [:]
            while try stepRow(statement) { if let id = text(statement, 0), let week = text(statement, 1) { values[id] = week } }
            return values
        }
    }

    /// Fixes the week of tracked files that have none yet, in one transaction; a week already
    /// stored never changes (sync-behavior §5.1).
    public func recordWeekStarts(rootID: UUID, _ weeks: [String: String]) throws {
        guard !weeks.isEmpty else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            try withStatement("UPDATE items SET week_start = ? WHERE root_id = ? AND remote_id = ? AND week_start IS NULL") { statement in
                for (remoteID, week) in weeks.sorted(by: { $0.key < $1.key }) {
                    try withResetRow(statement) {
                        try bind(week, to: statement, index: 1); try bind(rootID.uuidString, to: statement, index: 2); try bind(remoteID, to: statement, index: 3)
                        try stepDone(statement)
                    }
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// The folder name of each week of a course, keyed by the week's Monday.
    public func weekFolders(rootID: UUID, courseID: Int64) throws -> [String: String] {
        try withStatement("SELECT week_start, folder_name FROM week_folders WHERE root_id = ? AND course_id = ?") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            guard sqlite3_bind_int64(statement, 2, courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
            var values: [String: String] = [:]
            while try stepRow(statement) { if let week = text(statement, 0), let name = text(statement, 1) { values[week] = name } }
            return values
        }
    }

    /// Stores the names of weeks that have none yet; a stored name is never replaced, except by
    /// `renameWeekFolder`. Returns every week's name for the course.
    public func decideWeekFolders(rootID: UUID, courseID: Int64, _ names: [String: String]) throws -> [String: String] {
        if !names.isEmpty {
            try execute("BEGIN IMMEDIATE")
            do {
                try withStatement("INSERT OR IGNORE INTO week_folders(root_id, course_id, week_start, folder_name) VALUES (?, ?, ?, ?)") { statement in
                    for (week, name) in names.sorted(by: { $0.key < $1.key }) {
                        try withResetRow(statement) {
                            try bind(rootID.uuidString, to: statement, index: 1)
                            guard sqlite3_bind_int64(statement, 2, courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
                            try bind(week, to: statement, index: 3); try bind(name, to: statement, index: 4)
                            try stepDone(statement)
                        }
                    }
                }
                try execute("COMMIT")
            } catch { try? execute("ROLLBACK"); throw error }
        }
        return try weekFolders(rootID: rootID, courseID: courseID)
    }

    /// A week folder the user renamed in Finder or Explorer: the week is found by its week, so
    /// its new files go to the new name (sync-behavior §5.1, §2.1).
    public func renameWeekFolder(rootID: UUID, courseID: Int64, weekStart: String, to name: String) throws {
        try withStatement("UPDATE week_folders SET folder_name = ? WHERE root_id = ? AND course_id = ? AND week_start = ?") { statement in
            try bind(name, to: statement, index: 1); try bind(rootID.uuidString, to: statement, index: 2)
            guard sqlite3_bind_int64(statement, 3, courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
            try bind(weekStart, to: statement, index: 4)
            try stepDone(statement)
        }
    }

    /// Journals a change of layout before any file moves (sync-behavior §5.1).
    public func beginLayoutMove(_ move: PendingLayoutMove) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try withStatement("INSERT INTO pending_layout_moves(id, root_id, course_id, layout) VALUES (?, ?, ?, ?)") { statement in
                try bind(move.id.uuidString, to: statement, index: 1); try bind(move.rootID.uuidString, to: statement, index: 2)
                guard sqlite3_bind_int64(statement, 3, move.courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
                try bind(move.layout.rawValue, to: statement, index: 4); try stepDone(statement)
            }
            try withStatement("INSERT INTO pending_layout_move_files(move_id, remote_id, old_path, new_path, source_kind, source_device, source_inode, source_sha256, week_start, requires_unchanged_contents) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)") { statement in
                for file in move.files {
                    try withResetRow(statement) {
                        try bind(move.id.uuidString, to: statement, index: 1); try bind(file.remoteID, to: statement, index: 2)
                        try bind(file.oldPath.value, to: statement, index: 3); try bind(file.newPath.value, to: statement, index: 4)
                        switch file.source {
                        case .missing:
                            try bind("MISSING", to: statement, index: 5); sqlite3_bind_null(statement, 6); sqlite3_bind_null(statement, 7); sqlite3_bind_null(statement, 8)
                        case .present(let snapshot):
                            try bind("PRESENT", to: statement, index: 5)
                            guard sqlite3_bind_int64(statement, 6, snapshot.device) == SQLITE_OK,
                                  sqlite3_bind_int64(statement, 7, Int64(bitPattern: snapshot.inode)) == SQLITE_OK else { throw SyncDatabaseError.execution }
                            try bind(snapshot.sha256, to: statement, index: 8)
                        }
                        try bind(file.weekStart, to: statement, index: 9)
                        try bind(Int64(file.requiresUnchangedContents ? 1 : 0), to: statement, index: 10)
                        try stepDone(statement)
                    }
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    public func pendingLayoutMoves(rootID: UUID) throws -> [PendingLayoutMove] {
        let heads = try withStatement("SELECT id, course_id, layout FROM pending_layout_moves WHERE root_id = ? ORDER BY course_id") { statement -> [(UUID, Int64, CourseLayout)] in
            try bind(rootID.uuidString, to: statement, index: 1)
            var rows: [(UUID, Int64, CourseLayout)] = []
            while try stepRow(statement) {
                guard let id = uuid(statement, 0), let layout = text(statement, 2).flatMap(CourseLayout.init(rawValue:)) else { throw SyncDatabaseError.execution }
                rows.append((id, sqlite3_column_int64(statement, 1), layout))
            }
            return rows
        }
        return try heads.map { id, courseID, layout in
            let files = try withStatement("SELECT remote_id, old_path, new_path, source_kind, source_device, source_inode, source_sha256, week_start, requires_unchanged_contents FROM pending_layout_move_files WHERE move_id = ? ORDER BY remote_id") { statement in
                try bind(id.uuidString, to: statement, index: 1)
                var files: [PendingLayoutMoveFile] = []
                while try stepRow(statement) {
                    guard let remoteID = text(statement, 0), let old = text(statement, 1), let new = text(statement, 2), let kind = text(statement, 3) else { throw SyncDatabaseError.execution }
                    let source: FileSnapshotState
                    if kind == "PRESENT", let sha = text(statement, 6) {
                        source = .present(FileSnapshot(device: sqlite3_column_int64(statement, 4), inode: UInt64(bitPattern: sqlite3_column_int64(statement, 5)), sha256: sha))
                    } else { source = .missing }
                    files.append(PendingLayoutMoveFile(remoteID: remoteID, oldPath: try RelativePath(old), newPath: try RelativePath(new), source: source, weekStart: text(statement, 7), requiresUnchangedContents: sqlite3_column_int64(statement, 8) != 0))
                }
                return files
            }
            return PendingLayoutMove(id: id, rootID: rootID, courseID: courseID, layout: layout, files: files)
        }
    }

    public func hasPendingLayoutMoves(rootID: UUID) throws -> Bool {
        try withStatement("SELECT 1 FROM pending_layout_moves WHERE root_id = ? LIMIT 1") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            return try stepRow(statement)
        }
    }

    /// Every file is at its new place: in one transaction the baselines point there, each keeps
    /// the week it was given, the course gets its new layout and the journal goes. `actualPaths`,
    /// for a move given up (`abandon`), names where each file really is (`nil`: at neither end,
    /// the baseline goes) and leaves the layout as it was.
    public func commitLayoutMove(_ move: PendingLayoutMove, actualPaths: [String: RelativePath?]? = nil) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            for file in move.files {
                let target: RelativePath?
                if let actualPaths { guard let actual = actualPaths[file.remoteID] else { continue }; target = actual } else { target = file.newPath }
                if let target {
                    try withStatement("UPDATE items SET relative_path = ?, week_start = coalesce(week_start, ?) WHERE root_id = ? AND remote_id = ? AND relative_path = ?") { statement in
                        try bind(target.value, to: statement, index: 1); try bind(file.weekStart, to: statement, index: 2)
                        try bind(move.rootID.uuidString, to: statement, index: 3); try bind(file.remoteID, to: statement, index: 4); try bind(file.oldPath.value, to: statement, index: 5)
                        try stepDone(statement)
                    }
                    if actualPaths == nil, file.oldPath != file.newPath, sqlite3_changes(database) != 1 { throw SyncDatabaseError.execution }
                } else {
                    try withStatement("DELETE FROM items WHERE root_id = ? AND remote_id = ? AND relative_path = ?") { statement in
                        try bind(move.rootID.uuidString, to: statement, index: 1); try bind(file.remoteID, to: statement, index: 2); try bind(file.oldPath.value, to: statement, index: 3)
                        try stepDone(statement)
                    }
                }
                if file.oldPath != (target ?? file.oldPath) { try deleteRows("remote_changes", rootID: move.rootID, remoteID: file.remoteID) }
            }
            if actualPaths == nil {
                try withStatement("UPDATE sync_scopes SET layout = ? WHERE root_id = ? AND course_id = ?") { statement in
                    try bind(move.layout.rawValue, to: statement, index: 1); try bind(move.rootID.uuidString, to: statement, index: 2)
                    guard sqlite3_bind_int64(statement, 3, move.courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
                    try stepDone(statement)
                }
            }
            try withStatement("DELETE FROM pending_layout_moves WHERE id = ?") { statement in try bind(move.id.uuidString, to: statement, index: 1); try stepDone(statement) }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Retire an account across every registered root, including folders no longer selected.
    /// A single statement is atomic; baselines, user files and other recovery journals are untouched.
    ///
    /// The app keeps exclusions with their folder and no longer calls this.
    ///
    /// Unlike `forgetExclusions`, `trashing` rows go too. The caller must hold the root's lease
    /// (`RootOperationGate.withLeaseWhenFree`), so no move to the Trash is in flight and such a row
    /// is a crash's leftover. Dropping it keeps its baseline: the file
    /// is downloaded again if it went to the Trash, and nothing is lost; keeping it would let
    /// recovery complete the retired account's exclusion for whoever signs in next.
    public func forgetAllExclusions() throws {
        try execute("DELETE FROM excluded_items")
    }

    public func beginModuleMove(_ move: PendingModuleMove) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try withStatement("INSERT INTO pending_module_moves(id, root_id, course_id, module_id, action, old_folder, new_folder, last_known_name, phase) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'prepared')") { statement in
                try bind(move.id.uuidString, to: statement, index: 1); try bind(move.rootID.uuidString, to: statement, index: 2)
                guard sqlite3_bind_int64(statement, 3, move.courseID) == SQLITE_OK, sqlite3_bind_int64(statement, 4, move.moduleID) == SQLITE_OK else { throw SyncDatabaseError.execution }
                try bind(move.action.rawValue, to: statement, index: 5); try bind(move.oldFolder, to: statement, index: 6); try bind(move.newFolder, to: statement, index: 7)
                try bind(move.lastKnownName, to: statement, index: 8); try stepDone(statement)
            }
            try withStatement("INSERT INTO pending_module_move_files(move_id, remote_id, old_path, new_path, source_kind, source_device, source_inode, source_sha256) VALUES (?, ?, ?, ?, ?, ?, ?, ?)") { statement in
                for file in move.files {
                    try withResetRow(statement) {
                        try bind(move.id.uuidString, to: statement, index: 1); try bind(file.remoteID, to: statement, index: 2)
                        try bind(file.oldPath.value, to: statement, index: 3); try bind(file.newPath.value, to: statement, index: 4)
                        switch file.source {
                        case .missing:
                            try bind("MISSING", to: statement, index: 5); sqlite3_bind_null(statement, 6); sqlite3_bind_null(statement, 7); sqlite3_bind_null(statement, 8)
                        case .present(let snapshot):
                            try bind("PRESENT", to: statement, index: 5)
                            guard sqlite3_bind_int64(statement, 6, snapshot.device) == SQLITE_OK,
                                  sqlite3_bind_int64(statement, 7, Int64(bitPattern: snapshot.inode)) == SQLITE_OK else { throw SyncDatabaseError.execution }
                            try bind(snapshot.sha256, to: statement, index: 8)
                        }
                        try stepDone(statement)
                    }
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Whether any journal of `rootID` still holds a row: the launch recovery would have something to do.
    /// Reads only.
    public func hasPendingRecovery(rootID: UUID) throws -> Bool {
        let journals = [
            "pending_operations WHERE", "pending_scope_moves WHERE", "pending_local_moves WHERE",
            "pending_layout_moves WHERE", "pending_module_moves WHERE", "pending_remote_moves WHERE",
            "excluded_items WHERE phase = 'trashing' AND",
        ]
        let checks = journals.map { "EXISTS(SELECT 1 FROM \($0) root_id = ?1)" }.joined(separator: " OR ")
        return try withStatement("SELECT \(checks)") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            guard try stepRow(statement) else { throw SyncDatabaseError.execution }
            return sqlite3_column_int(statement, 0) != 0
        }
    }

    public func pendingModuleMoves(rootID: UUID? = nil) throws -> [PendingModuleMove] {
        let sql = rootID == nil
            ? "SELECT id, root_id, course_id, module_id, action, old_folder, new_folder, last_known_name FROM pending_module_moves"
            : "SELECT id, root_id, course_id, module_id, action, old_folder, new_folder, last_known_name FROM pending_module_moves WHERE root_id = ?"
        return try withStatement(sql) { statement in
            if let rootID { try bind(rootID.uuidString, to: statement, index: 1) }
            var moves: [PendingModuleMove] = []
            while try stepRow(statement) {
                guard let id = uuid(statement, 0), let root = uuid(statement, 1),
                      let actionText = text(statement, 4), let action = ModuleMoveAction(rawValue: actionText),
                      let name = text(statement, 7) else { throw SyncDatabaseError.execution }
                moves.append(PendingModuleMove(id: id, rootID: root, courseID: sqlite3_column_int64(statement, 2), moduleID: sqlite3_column_int64(statement, 3), action: action, oldFolder: text(statement, 5), newFolder: text(statement, 6), lastKnownName: name, files: try pendingModuleMoveFiles(id: id)))
            }
            return moves
        }
    }

    public func commitModuleMove(_ move: PendingModuleMove) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            for file in move.files {
                try withStatement("UPDATE items SET relative_path = ?, course_id = ?, module_id = ? WHERE root_id = ? AND remote_id = ? AND relative_path = ? AND ((course_id = ? AND module_id = ?) OR (course_id IS NULL AND module_id IS NULL))") { statement in
                    try bind(file.newPath.value, to: statement, index: 1)
                    guard sqlite3_bind_int64(statement, 2, move.courseID) == SQLITE_OK,
                          sqlite3_bind_int64(statement, 3, move.moduleID) == SQLITE_OK else { throw SyncDatabaseError.execution }
                    try bind(move.rootID.uuidString, to: statement, index: 4)
                    try bind(file.remoteID, to: statement, index: 5)
                    try bind(file.oldPath.value, to: statement, index: 6)
                    guard sqlite3_bind_int64(statement, 7, move.courseID) == SQLITE_OK,
                          sqlite3_bind_int64(statement, 8, move.moduleID) == SQLITE_OK else { throw SyncDatabaseError.execution }
                    try stepDone(statement)
                    guard sqlite3_changes(database) == 1 else { throw SyncDatabaseError.execution }
                }
                // An entry about the file names its old path; the next sync asks again if needed.
                try deleteRows("remote_changes", rootID: move.rootID, remoteID: file.remoteID)
            }
            switch move.action {
            case .set:
                guard let folder = move.newFolder else { throw SyncDatabaseError.execution }
                try withStatement("INSERT INTO module_path_overrides(root_id, course_id, module_id, local_folder, last_known_name) VALUES (?, ?, ?, ?, ?) ON CONFLICT(root_id, course_id, module_id) DO UPDATE SET local_folder = excluded.local_folder, last_known_name = excluded.last_known_name") { statement in
                    try bind(move.rootID.uuidString, to: statement, index: 1); guard sqlite3_bind_int64(statement, 2, move.courseID) == SQLITE_OK, sqlite3_bind_int64(statement, 3, move.moduleID) == SQLITE_OK else { throw SyncDatabaseError.execution }
                    try bind(folder, to: statement, index: 4); try bind(move.lastKnownName, to: statement, index: 5); try stepDone(statement)
                }
            case .remove:
                try withStatement("DELETE FROM module_path_overrides WHERE root_id = ? AND course_id = ? AND module_id = ?") { statement in
                    try bind(move.rootID.uuidString, to: statement, index: 1); guard sqlite3_bind_int64(statement, 2, move.courseID) == SQLITE_OK, sqlite3_bind_int64(statement, 3, move.moduleID) == SQLITE_OK else { throw SyncDatabaseError.execution }; try stepDone(statement)
                }
            }
            try withStatement("DELETE FROM pending_module_moves WHERE id = ?") { statement in try bind(move.id.uuidString, to: statement, index: 1); try stepDone(statement) }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Drops a module move that cannot be completed, recording where each tracked file really is.
    ///
    /// `actualPaths` maps a remote id to the path its file was found at, or to `nil` when the file
    /// is at neither end of the move: that baseline is dropped so the next sync treats the file as
    /// new and never overwrites whatever now sits at either path. The module's folder rule is left
    /// as it was before the move, because only a committed move changes it.
    public func abandonModuleMove(_ move: PendingModuleMove, actualPaths: [String: RelativePath?]) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            for file in move.files {
                guard let actual = actualPaths[file.remoteID] else { continue }
                try deleteRows("remote_changes", rootID: move.rootID, remoteID: file.remoteID)
                if let actual {
                    guard actual != file.oldPath else { continue }
                    try withStatement("UPDATE items SET relative_path = ? WHERE root_id = ? AND remote_id = ? AND relative_path = ?") { statement in
                        try bind(actual.value, to: statement, index: 1); try bind(move.rootID.uuidString, to: statement, index: 2)
                        try bind(file.remoteID, to: statement, index: 3); try bind(file.oldPath.value, to: statement, index: 4)
                        try stepDone(statement)
                    }
                } else {
                    try withStatement("DELETE FROM items WHERE root_id = ? AND remote_id = ? AND relative_path = ?") { statement in
                        try bind(move.rootID.uuidString, to: statement, index: 1); try bind(file.remoteID, to: statement, index: 2)
                        try bind(file.oldPath.value, to: statement, index: 3)
                        try stepDone(statement)
                    }
                }
            }
            try withStatement("DELETE FROM pending_module_moves WHERE id = ?") { statement in try bind(move.id.uuidString, to: statement, index: 1); try stepDone(statement) }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    private func pendingModuleMoveFiles(id: UUID) throws -> [PendingModuleMoveFile] {
        try withStatement("SELECT remote_id, old_path, new_path, source_kind, source_device, source_inode, source_sha256 FROM pending_module_move_files WHERE move_id = ? ORDER BY remote_id") { statement in
            try bind(id.uuidString, to: statement, index: 1)
            var files: [PendingModuleMoveFile] = []
            while try stepRow(statement) {
                guard let remoteID = text(statement, 0), let old = text(statement, 1), let new = text(statement, 2), let kind = text(statement, 3) else { throw SyncDatabaseError.execution }
                let source: FileSnapshotState
                switch kind {
                case "MISSING": source = .missing
                case "PRESENT":
                    guard let sha = text(statement, 6), sqlite3_column_type(statement, 4) != SQLITE_NULL, sqlite3_column_type(statement, 5) != SQLITE_NULL else { throw SyncDatabaseError.execution }
                    source = .present(FileSnapshot(device: sqlite3_column_int64(statement, 4), inode: UInt64(bitPattern: sqlite3_column_int64(statement, 5)), sha256: sha))
                default: throw SyncDatabaseError.execution
                }
                files.append(PendingModuleMoveFile(remoteID: remoteID, oldPath: try RelativePath(old), newPath: try RelativePath(new), source: source))
            }
            return files
        }
    }

    public func upsertScope(_ scope: SyncScope) throws {
        try withStatement("INSERT INTO sync_scopes(root_id, course_id, display_name, local_folder, enabled, managed_directory, directory_device, directory_inode) VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(root_id, course_id) DO UPDATE SET display_name = excluded.display_name, local_folder = excluded.local_folder, enabled = excluded.enabled, managed_directory = CASE WHEN excluded.managed_directory = 1 THEN 1 ELSE sync_scopes.managed_directory END, directory_device = CASE WHEN excluded.managed_directory = 1 THEN excluded.directory_device ELSE sync_scopes.directory_device END, directory_inode = CASE WHEN excluded.managed_directory = 1 THEN excluded.directory_inode ELSE sync_scopes.directory_inode END") { statement in
            try bind(scope.rootID.uuidString, to: statement, index: 1)
            guard sqlite3_bind_int64(statement, 2, scope.courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
            try bind(scope.displayName, to: statement, index: 3)
            try bind(scope.localFolder, to: statement, index: 4)
            guard sqlite3_bind_int(statement, 5, scope.enabled ? 1 : 0) == SQLITE_OK else { throw SyncDatabaseError.execution }
            guard sqlite3_bind_int(statement, 6, scope.managedDirectory == nil ? 0 : 1) == SQLITE_OK else { throw SyncDatabaseError.execution }
            if let identity = scope.managedDirectory {
                guard sqlite3_bind_int64(statement, 7, identity.device) == SQLITE_OK,
                      sqlite3_bind_int64(statement, 8, Int64(bitPattern: identity.inode)) == SQLITE_OK else { throw SyncDatabaseError.execution }
            } else { sqlite3_bind_null(statement, 7); sqlite3_bind_null(statement, 8) }
            try stepDone(statement)
        }
    }

    /// Turns every course of the root off, keeping folders, directory identities and exclusions. Used
    /// when the account moves to another Moodle site: course ids are only unique within one site, so
    /// the old site's selection must never be read as a selection of the new site's courses.
    public func disableScopes(rootID: UUID) throws {
        try withStatement("UPDATE sync_scopes SET enabled = 0 WHERE root_id = ?") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            try stepDone(statement)
        }
    }

    /// `disableScopes` that forgets the root's exclusions too. The app keeps them and no longer calls this.
    public func disableAllScopes(rootID: UUID) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try disableScopes(rootID: rootID)
            try forgetExclusions(rootID: rootID)
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    private static let scopeColumns = "course_id, display_name, local_folder, enabled, managed_directory, directory_device, directory_inode, layout"

    public func scopes(rootID: UUID, enabledOnly: Bool = false) throws -> [SyncScope] {
        let sql = enabledOnly
            ? "SELECT \(Self.scopeColumns) FROM sync_scopes WHERE root_id = ? AND enabled = 1 ORDER BY display_name, course_id"
            : "SELECT \(Self.scopeColumns) FROM sync_scopes WHERE root_id = ? ORDER BY display_name, course_id"
        return try withStatement(sql) { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var scopes: [SyncScope] = []
            while try stepRow(statement) {
                scopes.append(try scope(statement, rootID: rootID))
            }
            return scopes
        }
    }

    private func scope(_ statement: OpaquePointer, rootID: UUID) throws -> SyncScope {
        guard let displayName = text(statement, 1), let localFolder = text(statement, 2) else { throw SyncDatabaseError.execution }
        let identity: DirectoryIdentity? = sqlite3_column_int(statement, 4) != 0 && sqlite3_column_type(statement, 5) != SQLITE_NULL && sqlite3_column_type(statement, 6) != SQLITE_NULL ? DirectoryIdentity(device: sqlite3_column_int64(statement, 5), inode: UInt64(bitPattern: sqlite3_column_int64(statement, 6))) : nil
        return SyncScope(rootID: rootID, courseID: sqlite3_column_int64(statement, 0), displayName: displayName, localFolder: localFolder, enabled: sqlite3_column_int(statement, 3) != 0, managedDirectory: identity, layout: text(statement, 7).flatMap(CourseLayout.init(rawValue:)) ?? .webeep)
    }

    public func beginScopeMove(_ move: PendingScopeMove) throws {
        try withStatement("INSERT INTO pending_scope_moves(id, root_id, course_id, old_folder, new_folder, phase) VALUES (?, ?, ?, ?, ?, 'prepared')") { statement in
            try bind(move.id.uuidString, to: statement, index: 1); try bind(move.rootID.uuidString, to: statement, index: 2)
            guard sqlite3_bind_int64(statement, 3, move.courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
            try bind(move.oldFolder, to: statement, index: 4); try bind(move.newFolder, to: statement, index: 5); try stepDone(statement)
        }
    }

    /// Drops a prepared scope move without touching the scope or the tracked paths.
    ///
    /// Used to roll back a rename that failed after the row was written: the table is unique per
    /// (root, course) and per (root, new folder), so a leftover row would block every later rename
    /// of the same course and would be replayed as an unresolvable move at the next launch.
    public func abortScopeMove(id: UUID) throws {
        try withStatement("DELETE FROM pending_scope_moves WHERE id = ?") { statement in
            try bind(id.uuidString, to: statement, index: 1); try stepDone(statement)
        }
    }

    public func commitScopeMove(_ move: PendingScopeMove) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try withStatement("UPDATE sync_scopes SET local_folder = ? WHERE root_id = ? AND course_id = ? AND local_folder = ?") { statement in
                try bind(move.newFolder, to: statement, index: 1); try bind(move.rootID.uuidString, to: statement, index: 2)
                guard sqlite3_bind_int64(statement, 3, move.courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
                try bind(move.oldFolder, to: statement, index: 4); try stepDone(statement)
                guard sqlite3_changes(database) == 1 else { throw SyncDatabaseError.execution }
            }
            try withStatement("UPDATE items SET relative_path = ? || substr(relative_path, length(?) + 1) WHERE root_id = ? AND (relative_path = ? OR substr(relative_path, 1, length(?) + 1) = ? || '/')") { statement in
                try bind(move.newFolder, to: statement, index: 1); try bind(move.oldFolder, to: statement, index: 2); try bind(move.rootID.uuidString, to: statement, index: 3)
                try bind(move.oldFolder, to: statement, index: 4); try bind(move.oldFolder, to: statement, index: 5); try bind(move.oldFolder, to: statement, index: 6); try stepDone(statement)
            }
            // Entries and journaled moves about the course's files follow the folder too: an entry's
            // action would find the file gone, and a journaled move could no longer be recovered.
            for (table, column) in [("excluded_items", "relative_path"), ("detached_items", "relative_path"), ("remote_changes", "relative_path"), ("remote_changes", "target_path"), ("pending_remote_moves", "from_path"), ("pending_remote_moves", "to_path")] {
                try withStatement("UPDATE \(table) SET \(column) = ? || substr(\(column), length(?) + 1) WHERE root_id = ? AND (\(column) = ? OR substr(\(column), 1, length(?) + 1) = ? || '/')") { statement in
                    try bind(move.newFolder, to: statement, index: 1); try bind(move.oldFolder, to: statement, index: 2); try bind(move.rootID.uuidString, to: statement, index: 3)
                    try bind(move.oldFolder, to: statement, index: 4); try bind(move.oldFolder, to: statement, index: 5); try bind(move.oldFolder, to: statement, index: 6); try stepDone(statement)
                }
            }
            try withStatement("DELETE FROM pending_scope_moves WHERE id = ?") { statement in try bind(move.id.uuidString, to: statement, index: 1); try stepDone(statement) }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    public func insertConflict(_ conflict: ConflictRecord) throws {
        try withStatement("INSERT INTO conflicts(id, root_id, remote_id, relative_path, incoming_path, base_sha256, local_sha256, remote_sha256, remote_revision, detected_at, status) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)") { statement in
            try bind(conflict.id.uuidString, to: statement, index: 1)
            try bind(conflict.rootID.uuidString, to: statement, index: 2)
            try bind(conflict.remoteID, to: statement, index: 3)
            try bind(conflict.relativePath.value, to: statement, index: 4)
            try bind(conflict.incomingPath.value, to: statement, index: 5)
            try bind(conflict.baseSHA256, to: statement, index: 6)
            try bind(conflict.localSHA256, to: statement, index: 7)
            try bind(conflict.remoteSHA256, to: statement, index: 8)
            try bind(conflict.remoteRevision, to: statement, index: 9)
            sqlite3_bind_double(statement, 10, conflict.detectedAt.timeIntervalSince1970)
            try bind(conflict.status.rawValue, to: statement, index: 11)
            try stepDone(statement)
        }
    }

    public func conflicts(rootID: UUID) throws -> [ConflictRecord] {
        try withStatement("SELECT id, remote_id, relative_path, incoming_path, base_sha256, local_sha256, remote_sha256, remote_revision, detected_at, status FROM conflicts WHERE root_id = ? AND status = 'open' ORDER BY detected_at DESC") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            var records: [ConflictRecord] = []
            while try stepRow(statement) {
                guard let id = uuid(statement, 0), let remoteID = text(statement, 1), let relativePath = text(statement, 2), let incomingPath = text(statement, 3), let remoteSHA256 = text(statement, 6), let revision = text(statement, 7), let statusText = text(statement, 9), let status = ConflictStatus(rawValue: statusText) else { throw SyncDatabaseError.execution }
                records.append(ConflictRecord(id: id, rootID: rootID, remoteID: remoteID, relativePath: try RelativePath(relativePath), incomingPath: try RelativePath(internal: incomingPath), baseSHA256: text(statement, 4), localSHA256: text(statement, 5), remoteSHA256: remoteSHA256, remoteRevision: revision, detectedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 8)), status: status))
            }
            return records
        }
    }

    public func conflict(id: UUID) throws -> ConflictRecord? {
        try withStatement("SELECT root_id, remote_id, relative_path, incoming_path, base_sha256, local_sha256, remote_sha256, remote_revision, detected_at, status FROM conflicts WHERE id = ? AND status = 'open'") { statement in
            try bind(id.uuidString, to: statement, index: 1)
            guard try stepRow(statement) else { return nil }
            guard let rootID = uuid(statement, 0), let remoteID = text(statement, 1), let relativePath = text(statement, 2), let incomingPath = text(statement, 3), let remoteSHA256 = text(statement, 6), let revision = text(statement, 7), let statusText = text(statement, 9), let status = ConflictStatus(rawValue: statusText) else { throw SyncDatabaseError.execution }
            return ConflictRecord(id: id, rootID: rootID, remoteID: remoteID, relativePath: try RelativePath(relativePath), incomingPath: try RelativePath(internal: incomingPath), baseSHA256: text(statement, 4), localSHA256: text(statement, 5), remoteSHA256: remoteSHA256, remoteRevision: revision, detectedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 8)), status: status)
        }
    }

    public func acceptRemoteAndResolve(id: UUID) throws -> ConflictRecord {
        guard let conflict = try conflict(id: id) else { throw SyncDatabaseError.execution }
        let baseline = Baseline(remoteID: conflict.remoteID, relativePath: conflict.relativePath, sha256: conflict.remoteSHA256, remoteRevision: conflict.remoteRevision)
        try resolveConflict(id: id, resolution: .keepLocal, baseline: baseline)
        return conflict
    }

    /// Accepts Moodle's revision for several open conflicts and closes them all, or none. The
    /// baseline keeps the last one's revision. Throws if any of them is no longer open.
    public func acceptRemoteAndResolve(ids: [UUID]) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            for id in ids {
                guard let conflict = try conflict(id: id) else { throw SyncDatabaseError.execution }
                try upsertBaseline(rootID: conflict.rootID, baseline: Baseline(remoteID: conflict.remoteID, relativePath: conflict.relativePath, sha256: conflict.remoteSHA256, remoteRevision: conflict.remoteRevision))
                try markResolved(id: id)
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    public func markResolved(id: UUID) throws {
        try withStatement("UPDATE conflicts SET status = 'resolved' WHERE id = ? AND status = 'open'") { statement in
            try bind(id.uuidString, to: statement, index: 1)
            try stepDone(statement)
        }
    }

    public func resolveConflict(id: UUID, resolution _: ConflictResolution, baseline: Baseline) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            let rootID = try withStatement("SELECT root_id FROM conflicts WHERE id = ?") { statement in
                try bind(id.uuidString, to: statement, index: 1)
                guard try stepRow(statement), let rootID = uuid(statement, 0) else { throw SyncDatabaseError.execution }
                return rootID
            }
            try upsertBaseline(rootID: rootID, baseline: baseline)
            try withStatement("UPDATE conflicts SET status = 'resolved' WHERE id = ?") { statement in
                try bind(id.uuidString, to: statement, index: 1)
                try stepDone(statement)
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    public func beginOperation(_ operation: PendingOperation, stagedIdentity: DirectoryIdentity? = nil) throws {
        try withStatement("INSERT INTO pending_operations(id, root_id, remote_id, destination_path, stage_path, expected_local_kind, expected_local_sha256, remote_sha256, remote_revision, phase, course_id, module_id, week_start, staged_device, staged_inode) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)") { statement in
            try bind(operation.id.uuidString, to: statement, index: 1)
            try bind(operation.rootID.uuidString, to: statement, index: 2)
            try bind(operation.remoteID, to: statement, index: 3)
            try bind(operation.destination.value, to: statement, index: 4)
            try bind(operation.stagePath.value, to: statement, index: 5)
            switch operation.expectedLocal {
            case .missing:
                try bind("missing", to: statement, index: 6)
                try bind(nil as String?, to: statement, index: 7)
            case .present(let sha256):
                try bind("present", to: statement, index: 6)
                try bind(sha256, to: statement, index: 7)
            }
            try bind(operation.remoteSHA256, to: statement, index: 8)
            try bind(operation.remoteRevision, to: statement, index: 9)
            try bind(operation.phase.rawValue, to: statement, index: 10)
            try bind(operation.courseID, to: statement, index: 11); try bind(operation.moduleID, to: statement, index: 12)
            try bind(operation.weekStart, to: statement, index: 13)
            try bind(stagedIdentity?.device, to: statement, index: 14)
            try bind(stagedIdentity.map { Int64(bitPattern: $0.inode) }, to: statement, index: 15)
            try stepDone(statement)
        }
    }

    func stagedIdentity(id: UUID) throws -> DirectoryIdentity? {
        try withStatement("SELECT staged_device, staged_inode FROM pending_operations WHERE id = ? AND staged_device IS NOT NULL AND staged_inode IS NOT NULL") { statement in
            try bind(id.uuidString, to: statement, index: 1)
            guard try stepRow(statement) else { return nil }
            return DirectoryIdentity(device: sqlite3_column_int64(statement, 0), inode: UInt64(bitPattern: sqlite3_column_int64(statement, 1)))
        }
    }

    public func markCommitted(id: UUID, baseline: Baseline, installedIdentity: DirectoryIdentity? = nil) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            let rootID = try rootID(forOperation: id)
            let week = try withStatement("SELECT week_start FROM pending_operations WHERE id = ?") { statement -> String? in
                try bind(id.uuidString, to: statement, index: 1)
                guard try stepRow(statement) else { throw SyncDatabaseError.execution }
                return text(statement, 0)
            }
            try upsertBaseline(rootID: rootID, baseline: baseline, weekStart: week)
            // Only the journaled staged inode can authorize Undo; observation and hashes cannot.
            try withStatement("UPDATE items SET trusted_device = (SELECT staged_device FROM pending_operations WHERE id = ? AND staged_device = ? AND staged_inode = ?), trusted_inode = (SELECT staged_inode FROM pending_operations WHERE id = ? AND staged_device = ? AND staged_inode = ?) WHERE root_id = ? AND remote_id = ? AND relative_path = ?") { statement in
                for offset in [0, 3] {
                    try bind(id.uuidString, to: statement, index: Int32(1 + offset))
                    try bind(installedIdentity?.device, to: statement, index: Int32(2 + offset))
                    try bind(installedIdentity.map { Int64(bitPattern: $0.inode) }, to: statement, index: Int32(3 + offset))
                }
                try bind(rootID.uuidString, to: statement, index: 7); try bind(baseline.remoteID, to: statement, index: 8)
                try bind(baseline.relativePath.value, to: statement, index: 9); try stepDone(statement)
            }
            try withStatement("UPDATE pending_operations SET phase = 'committed' WHERE id = ?") { statement in
                try bind(id.uuidString, to: statement, index: 1)
                try stepDone(statement)
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    public func finishOperation(id: UUID) throws {
        try withStatement("DELETE FROM pending_operations WHERE id = ?") { statement in
            try bind(id.uuidString, to: statement, index: 1)
            try stepDone(statement)
        }
    }

    public func finishAsConflict(id: UUID, conflict: ConflictRecord) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try insertConflict(conflict)
            try finishOperation(id: id)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    public func pendingOperations(rootID: UUID? = nil) throws -> [PendingOperation] {
        let sql = rootID == nil ? "SELECT id, root_id, remote_id, destination_path, stage_path, expected_local_kind, expected_local_sha256, remote_sha256, remote_revision, phase, course_id, module_id, week_start FROM pending_operations" : "SELECT id, root_id, remote_id, destination_path, stage_path, expected_local_kind, expected_local_sha256, remote_sha256, remote_revision, phase, course_id, module_id, week_start FROM pending_operations WHERE root_id = ?"
        return try withStatement(sql) { statement in
            if let rootID { try bind(rootID.uuidString, to: statement, index: 1) }
            var operations: [PendingOperation] = []
            while try stepRow(statement) {
                guard let id = uuid(statement, 0), let rootID = uuid(statement, 1), let remoteID = text(statement, 2), let destination = text(statement, 3), let stage = text(statement, 4), let expectedKind = text(statement, 5), let remoteSHA256 = text(statement, 7), let remoteRevision = text(statement, 8), let phaseText = text(statement, 9), let phase = PendingOperationPhase(rawValue: phaseText) else { throw SyncDatabaseError.execution }
                let expectedLocal: LocalState
                switch expectedKind {
                case "missing": expectedLocal = .missing
                case "present":
                    guard let hash = text(statement, 6) else { throw SyncDatabaseError.execution }
                    expectedLocal = .present(sha256: hash)
                default: throw SyncDatabaseError.legacyPendingOperation
                }
                operations.append(PendingOperation(id: id, rootID: rootID, remoteID: remoteID, destination: try RelativePath(destination), stagePath: try RelativePath(internal: stage), expectedLocal: expectedLocal, remoteSHA256: remoteSHA256, remoteRevision: remoteRevision, phase: phase, courseID: optionalInt64(statement, 10), moduleID: optionalInt64(statement, 11), weekStart: text(statement, 12)))
            }
            return operations
        }
    }

    public func pendingScopeMoves(rootID: UUID? = nil) throws -> [PendingScopeMove] {
        let sql = rootID == nil ? "SELECT id, root_id, course_id, old_folder, new_folder FROM pending_scope_moves" : "SELECT id, root_id, course_id, old_folder, new_folder FROM pending_scope_moves WHERE root_id = ?"
        return try withStatement(sql) { statement in
            if let rootID { try bind(rootID.uuidString, to: statement, index: 1) }
            var moves: [PendingScopeMove] = []
            while try stepRow(statement) {
                guard let id = uuid(statement, 0), let root = uuid(statement, 1), let old = text(statement, 3), let new = text(statement, 4) else { throw SyncDatabaseError.execution }
                moves.append(PendingScopeMove(id: id, rootID: root, courseID: sqlite3_column_int64(statement, 2), oldFolder: old, newFolder: new))
            }
            return moves
        }
    }

    public func scopeFolder(rootID: UUID, courseID: Int64) throws -> String? {
        try withStatement("SELECT local_folder FROM sync_scopes WHERE root_id = ? AND course_id = ?") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            guard sqlite3_bind_int64(statement, 2, courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
            guard try stepRow(statement) else { return nil }
            guard let folder = text(statement, 0) else { throw SyncDatabaseError.execution }
            return folder
        }
    }

    public func scope(rootID: UUID, courseID: Int64) throws -> SyncScope? {
        try withStatement("SELECT \(Self.scopeColumns) FROM sync_scopes WHERE root_id = ? AND course_id = ?") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            guard sqlite3_bind_int64(statement, 2, courseID) == SQLITE_OK else { throw SyncDatabaseError.execution }
            guard try stepRow(statement) else { return nil }
            return try scope(statement, rootID: rootID)
        }
    }

    public func renameScopeMetadata(rootID: UUID, courseID: Int64, from oldFolder: String, to newFolder: String) throws {
        let move = PendingScopeMove(id: UUID(), rootID: rootID, courseID: courseID, oldFolder: oldFolder, newFolder: newFolder)
        try commitScopeMove(move)
    }

    public func hasOpenConflicts(rootID: UUID, prefix: String) throws -> Bool { try hasPath("conflicts", column: "relative_path", rootID: rootID, prefix: prefix, extra: "AND status = 'open'") }
    public func hasOpenConflict(rootID: UUID, remoteID: String, revision: String) throws -> Bool {
        try withStatement("SELECT 1 FROM conflicts WHERE root_id = ? AND remote_id = ? AND remote_revision = ? AND status = 'open' LIMIT 1") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(remoteID, to: statement, index: 2); try bind(revision, to: statement, index: 3)
            return try stepRow(statement)
        }
    }
    public func hasPendingOperations(rootID: UUID, prefix: String) throws -> Bool { try hasPath("pending_operations", column: "destination_path", rootID: rootID, prefix: prefix, extra: "") }
    public func hasPendingModuleMoves(rootID: UUID) throws -> Bool {
        try withStatement("SELECT 1 FROM pending_module_moves WHERE root_id = ? LIMIT 1") { statement in
            try bind(rootID.uuidString, to: statement, index: 1)
            return try stepRow(statement)
        }
    }
    public func trackedItemCount(rootID: UUID, prefix: String) throws -> Int {
        try withStatement("SELECT COUNT(*) FROM items WHERE root_id = ? AND (relative_path = ? OR substr(relative_path, 1, length(?) + 1) = ? || '/')") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(prefix, to: statement, index: 2); try bind(prefix, to: statement, index: 3); try bind(prefix, to: statement, index: 4)
            guard try stepRow(statement) else { throw SyncDatabaseError.execution }; return Int(sqlite3_column_int(statement, 0))
        }
    }

    private func hasPath(_ table: String, column: String, rootID: UUID, prefix: String, extra: String) throws -> Bool {
        try withStatement("SELECT 1 FROM \(table) WHERE root_id = ? AND (\(column) = ? OR substr(\(column), 1, length(?) + 1) = ? || '/') \(extra) LIMIT 1") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(prefix, to: statement, index: 2); try bind(prefix, to: statement, index: 3); try bind(prefix, to: statement, index: 4)
            return try stepRow(statement)
        }
    }

    private func hasOpenConflictForMigration(rootID: UUID, remoteID: String) throws -> Bool {
        try withStatement("SELECT 1 FROM conflicts WHERE root_id = ? AND remote_id = ? AND status = 'open' LIMIT 1") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(remoteID, to: statement, index: 2)
            return try stepRow(statement)
        }
    }

    private func hasPendingOperationForMigration(rootID: UUID, remoteID: String) throws -> Bool {
        try withStatement("SELECT 1 FROM pending_operations WHERE root_id = ? AND remote_id = ? LIMIT 1") { statement in
            try bind(rootID.uuidString, to: statement, index: 1); try bind(remoteID, to: statement, index: 2)
            return try stepRow(statement)
        }
    }

    private var transientDestructor: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

    private func execute(_ sql: String) throws {
        try Self.execute(database, sql)
    }

    private static func migrate(_ database: OpaquePointer?) throws {
        try execute(database, "BEGIN IMMEDIATE")
        var committed = false
        defer { if !committed { try? execute(database, "ROLLBACK") } }
        try execute(database, "CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY)")
        try execute(database, "CREATE TABLE IF NOT EXISTS roots (id TEXT PRIMARY KEY, canonical_path TEXT NOT NULL UNIQUE, security_bookmark BLOB, settings_json TEXT NOT NULL DEFAULT '{}')")
        try execute(database, "CREATE TABLE IF NOT EXISTS root_owners (root_id TEXT PRIMARY KEY REFERENCES roots(id) ON DELETE CASCADE, site_id TEXT NOT NULL CHECK(length(site_id) > 0), user_id INTEGER NOT NULL CHECK(user_id > 0))")
        try execute(database, "CREATE TABLE IF NOT EXISTS sync_scopes (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, display_name TEXT NOT NULL, local_folder TEXT NOT NULL DEFAULT '', enabled INTEGER NOT NULL CHECK(enabled IN (0, 1)), auto_sync INTEGER NOT NULL DEFAULT 0 CHECK(auto_sync IN (0, 1)), managed_directory INTEGER NOT NULL DEFAULT 0 CHECK(managed_directory IN (0, 1)), directory_device INTEGER, directory_inode INTEGER, PRIMARY KEY(root_id, course_id), UNIQUE(root_id, local_folder))")
        // `auto_sync` is unused: automatic sync is one app-wide setting, not per course. The
        // column stays because installed databases already have it and dropping a column means
        // rebuilding the table; nothing reads it, and new rows get the default.
        if try !columnExists(database, table: "sync_scopes", column: "auto_sync") { try execute(database, "ALTER TABLE sync_scopes ADD COLUMN auto_sync INTEGER NOT NULL DEFAULT 0") }
        try execute(database, "CREATE TABLE IF NOT EXISTS remote_observations (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, remote_id TEXT NOT NULL, observed_revision TEXT NOT NULL, observed_sha256 TEXT, relative_path TEXT NOT NULL, size INTEGER NOT NULL, first_seen_at REAL NOT NULL, last_seen_at REAL NOT NULL, last_notified_revision TEXT, PRIMARY KEY(root_id, remote_id))")
        try execute(database, "CREATE TABLE IF NOT EXISTS items (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, relative_path TEXT NOT NULL, base_sha256 TEXT NOT NULL, remote_revision TEXT NOT NULL, last_seen_at REAL, course_id INTEGER, module_id INTEGER, PRIMARY KEY(root_id, remote_id), CHECK((course_id IS NULL AND module_id IS NULL) OR (course_id IS NOT NULL AND module_id IS NOT NULL)))")
        if try !columnExists(database, table: "items", column: "course_id") { try execute(database, "ALTER TABLE items ADD COLUMN course_id INTEGER") }
        if try !columnExists(database, table: "items", column: "module_id") { try execute(database, "ALTER TABLE items ADD COLUMN module_id INTEGER") }
        try execute(database, "UPDATE items SET course_id = NULL, module_id = NULL WHERE (course_id IS NULL) != (module_id IS NULL)")
        // Where Moodle placed each file when it was last seen, so a later sync can tell a move made
        // on Moodle from a change in Beepbar's own path rules. Existing rows start empty and are
        // filled on their next sync without moving anything (see `RemoteMovePolicy`).
        if try !columnExists(database, table: "items", column: "placement_section") { try execute(database, "ALTER TABLE items ADD COLUMN placement_section TEXT") }
        if try !columnExists(database, table: "items", column: "placement_module") { try execute(database, "ALTER TABLE items ADD COLUMN placement_module TEXT") }
        if try !columnExists(database, table: "items", column: "placement_single") { try execute(database, "ALTER TABLE items ADD COLUMN placement_single INTEGER") }
        // Wave 5: where the tracked file is on disk (its file identity, so a rename
        // or move made in Finder or Explorer is recognized), and whether the user renamed or moved
        // it (`UserPlacement`). Older rows start empty: identity is filled at the next sync that
        // sees the file, placement stays `NULL` (today's behaviour). An older version ignores them.
        if try !columnExists(database, table: "items", column: "local_device") { try execute(database, "ALTER TABLE items ADD COLUMN local_device INTEGER") }
        if try !columnExists(database, table: "items", column: "local_inode") { try execute(database, "ALTER TABLE items ADD COLUMN local_inode INTEGER") }
        if try !columnExists(database, table: "items", column: "user_placement") { try execute(database, "ALTER TABLE items ADD COLUMN user_placement TEXT CHECK(user_placement IS NULL OR user_placement IN ('renamed', 'placed'))") }
        // Renames and moves made from BeepBar, journaled before the file is renamed (see
        // `LocalMoveJournal`).
        try execute(database, "CREATE TABLE IF NOT EXISTS pending_local_moves (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, from_path TEXT NOT NULL, to_path TEXT NOT NULL, local_device INTEGER NOT NULL, local_inode INTEGER NOT NULL, user_placement TEXT CHECK(user_placement IS NULL OR user_placement IN ('renamed', 'placed')), origin TEXT NOT NULL CHECK(origin IN ('app', 'undo')), PRIMARY KEY(root_id, remote_id))")
        // Wave 5: Moodle files the user moved to the Trash from BeepBar. A row
        // with `phase = 'trashing'` is the journal of a move to the Trash in progress
        // (`ExclusionJournal`). An older version ignores the table and downloads those files again.
        // sync-behavior §5.1: the «Per settimana» layout. A course's layout, each file's week
        // (fixed once), each week's folder name (decided once), and the journal of a change of
        // layout, recovered like a module move. An older version ignores all of it and keeps
        // tracking the files at their places (guarantee 4).
        if try !columnExists(database, table: "sync_scopes", column: "layout") { try execute(database, "ALTER TABLE sync_scopes ADD COLUMN layout TEXT NOT NULL DEFAULT 'webeep' CHECK(layout IN ('webeep', 'module', 'week'))") }
        if try !columnExists(database, table: "items", column: "week_start") { try execute(database, "ALTER TABLE items ADD COLUMN week_start TEXT") }
        try execute(database, "CREATE TABLE IF NOT EXISTS week_folders (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, week_start TEXT NOT NULL, folder_name TEXT NOT NULL, PRIMARY KEY(root_id, course_id, week_start))")
        try execute(database, "CREATE TABLE IF NOT EXISTS pending_layout_moves (id TEXT PRIMARY KEY, root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, layout TEXT NOT NULL CHECK(layout IN ('webeep', 'module', 'week')), UNIQUE(root_id, course_id))")
        try execute(database, "CREATE TABLE IF NOT EXISTS pending_layout_move_files (move_id TEXT NOT NULL REFERENCES pending_layout_moves(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, old_path TEXT NOT NULL, new_path TEXT NOT NULL, source_kind TEXT NOT NULL CHECK(source_kind IN ('MISSING', 'PRESENT')), source_device INTEGER, source_inode INTEGER, source_sha256 TEXT, week_start TEXT, PRIMARY KEY(move_id, remote_id))")
        // Additive and idempotent even for schema-10 databases or skipped releases. Old
        // journals have no toggle evidence: recover conservatively, never move a later edit.
        if try !columnExists(database, table: "pending_layout_move_files", column: "requires_unchanged_contents") { try execute(database, "ALTER TABLE pending_layout_move_files ADD COLUMN requires_unchanged_contents INTEGER NOT NULL DEFAULT 1") }
        try execute(database, "CREATE TABLE IF NOT EXISTS excluded_items (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, course_id INTEGER, module_id INTEGER, relative_path TEXT NOT NULL, base_sha256 TEXT NOT NULL, remote_revision TEXT NOT NULL, placement_section TEXT, placement_module TEXT, placement_single INTEGER, user_placement TEXT, local_sha256 TEXT NOT NULL, locally_modified INTEGER NOT NULL CHECK(locally_modified IN (0, 1)), local_device INTEGER NOT NULL, local_inode INTEGER NOT NULL, trash_location TEXT, latest_remote_revision TEXT NOT NULL, remote_updated_at REAL, notified_revision TEXT, excluded_at REAL NOT NULL, phase TEXT NOT NULL CHECK(phase IN ('trashing', 'excluded')), PRIMARY KEY(root_id, remote_id))")
        if try !columnExists(database, table: "excluded_items", column: "week_start") { try execute(database, "ALTER TABLE excluded_items ADD COLUMN week_start TEXT") }
        // Entries waiting for the user's choice about files Moodle moved or removed (see
        // `RemoteChange`), and moves journaled before their rename (see `PendingRemoteMove`). An
        // older version ignores both tables.
        try execute(database, "CREATE TABLE IF NOT EXISTS detached_items (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, relative_path TEXT NOT NULL, PRIMARY KEY(root_id, remote_id))")
        try execute(database, "CREATE TABLE IF NOT EXISTS remote_changes (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, id TEXT PRIMARY KEY, course_id INTEGER NOT NULL, remote_id TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('moved', 'removed', 'reuploaded')), relative_path TEXT NOT NULL, target_path TEXT, new_remote_id TEXT, placement_section TEXT, placement_module TEXT, placement_single INTEGER, local_sha256 TEXT NOT NULL, locally_modified INTEGER NOT NULL CHECK(locally_modified IN (0, 1)), detected_at REAL NOT NULL, UNIQUE(root_id, remote_id))")
        try execute(database, "CREATE TABLE IF NOT EXISTS pending_remote_moves (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, batch_id TEXT NOT NULL, from_path TEXT NOT NULL, to_path TEXT NOT NULL, sha256 TEXT NOT NULL, placement_section TEXT, placement_module TEXT, placement_single INTEGER, PRIMARY KEY(root_id, remote_id))")
        try execute(database, "CREATE TABLE IF NOT EXISTS conflicts (id TEXT PRIMARY KEY, root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, relative_path TEXT NOT NULL, incoming_path TEXT NOT NULL, base_sha256 TEXT, local_sha256 TEXT, remote_sha256 TEXT NOT NULL, remote_revision TEXT NOT NULL, detected_at REAL NOT NULL, status TEXT NOT NULL CHECK(status IN ('open', 'resolved')))")
        try execute(database, "CREATE TABLE IF NOT EXISTS pending_operations (id TEXT PRIMARY KEY, root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, destination_path TEXT NOT NULL, stage_path TEXT NOT NULL, expected_local_kind TEXT NOT NULL DEFAULT 'unknown' CHECK(expected_local_kind IN ('missing', 'present', 'unknown')), expected_local_sha256 TEXT, remote_sha256 TEXT NOT NULL DEFAULT '', remote_revision TEXT NOT NULL DEFAULT '', phase TEXT NOT NULL DEFAULT 'prepared' CHECK(phase IN ('prepared', 'committed')), course_id INTEGER, module_id INTEGER, UNIQUE(root_id, remote_id), UNIQUE(root_id, destination_path))")
        if try !columnExists(database, table: "items", column: "trusted_device") { try execute(database, "ALTER TABLE items ADD COLUMN trusted_device INTEGER") }
        if try !columnExists(database, table: "items", column: "trusted_inode") { try execute(database, "ALTER TABLE items ADD COLUMN trusted_inode INTEGER") }
        if try !columnExists(database, table: "pending_operations", column: "staged_device") { try execute(database, "ALTER TABLE pending_operations ADD COLUMN staged_device INTEGER") }
        if try !columnExists(database, table: "pending_operations", column: "staged_inode") { try execute(database, "ALTER TABLE pending_operations ADD COLUMN staged_inode INTEGER") }
        if try !columnExists(database, table: "pending_operations", column: "week_start") { try execute(database, "ALTER TABLE pending_operations ADD COLUMN week_start TEXT") }
        if try !columnExists(database, table: "pending_operations", column: "course_id") { try execute(database, "ALTER TABLE pending_operations ADD COLUMN course_id INTEGER") }
        if try !columnExists(database, table: "pending_operations", column: "module_id") { try execute(database, "ALTER TABLE pending_operations ADD COLUMN module_id INTEGER") }
        try execute(database, "CREATE TABLE IF NOT EXISTS pending_scope_moves (id TEXT PRIMARY KEY, root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, old_folder TEXT NOT NULL, new_folder TEXT NOT NULL, phase TEXT NOT NULL CHECK(phase IN ('prepared')), UNIQUE(root_id, course_id), UNIQUE(root_id, new_folder))")
        try execute(database, "CREATE TABLE IF NOT EXISTS module_path_overrides (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, module_id INTEGER NOT NULL, local_folder TEXT NOT NULL, last_known_name TEXT NOT NULL, PRIMARY KEY(root_id, course_id, module_id))")
        try execute(database, "CREATE TABLE IF NOT EXISTS pending_module_moves (id TEXT PRIMARY KEY, root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, module_id INTEGER NOT NULL, action TEXT NOT NULL CHECK(action IN ('set', 'remove')), old_folder TEXT, new_folder TEXT, last_known_name TEXT NOT NULL, phase TEXT NOT NULL CHECK(phase = 'prepared'), UNIQUE(root_id, course_id, module_id))")
        try execute(database, "CREATE TABLE IF NOT EXISTS pending_module_move_files (move_id TEXT NOT NULL REFERENCES pending_module_moves(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, old_path TEXT NOT NULL, new_path TEXT NOT NULL, source_kind TEXT NOT NULL CHECK(source_kind IN ('MISSING', 'PRESENT')), source_device INTEGER, source_inode INTEGER, source_sha256 TEXT, PRIMARY KEY(move_id, remote_id), CHECK((source_kind = 'MISSING' AND source_device IS NULL AND source_inode IS NULL AND source_sha256 IS NULL) OR (source_kind = 'PRESENT' AND source_device IS NOT NULL AND source_inode IS NOT NULL AND source_sha256 IS NOT NULL)))")
        if try !columnExists(database, table: "pending_operations", column: "expected_local_kind") { try execute(database, "ALTER TABLE pending_operations ADD COLUMN expected_local_kind TEXT NOT NULL DEFAULT 'unknown'") }
        if try !columnExists(database, table: "pending_operations", column: "expected_local_sha256") { try execute(database, "ALTER TABLE pending_operations ADD COLUMN expected_local_sha256 TEXT") }
        if try !columnExists(database, table: "pending_operations", column: "remote_sha256") { try execute(database, "ALTER TABLE pending_operations ADD COLUMN remote_sha256 TEXT NOT NULL DEFAULT ''") }
        if try !columnExists(database, table: "pending_operations", column: "remote_revision") { try execute(database, "ALTER TABLE pending_operations ADD COLUMN remote_revision TEXT NOT NULL DEFAULT ''") }
        if try !columnExists(database, table: "pending_operations", column: "phase") { try execute(database, "ALTER TABLE pending_operations ADD COLUMN phase TEXT NOT NULL DEFAULT 'prepared'") }
        if try !columnExists(database, table: "sync_scopes", column: "local_folder") {
            try execute(database, "ALTER TABLE sync_scopes ADD COLUMN local_folder TEXT NOT NULL DEFAULT ''")
        }
        if try !columnExists(database, table: "sync_scopes", column: "managed_directory") { try execute(database, "ALTER TABLE sync_scopes ADD COLUMN managed_directory INTEGER NOT NULL DEFAULT 0") }
        if try !columnExists(database, table: "sync_scopes", column: "directory_device") { try execute(database, "ALTER TABLE sync_scopes ADD COLUMN directory_device INTEGER") }
        if try !columnExists(database, table: "sync_scopes", column: "directory_inode") { try execute(database, "ALTER TABLE sync_scopes ADD COLUMN directory_inode INTEGER") }
        try execute(database, "CREATE UNIQUE INDEX IF NOT EXISTS pending_operations_root_remote ON pending_operations(root_id, remote_id)")
        try execute(database, "CREATE UNIQUE INDEX IF NOT EXISTS pending_operations_root_destination ON pending_operations(root_id, destination_path)")
        try execute(database, "CREATE INDEX IF NOT EXISTS conflicts_root_remote_status ON conflicts(root_id, remote_id, status)")
        try execute(database, "CREATE INDEX IF NOT EXISTS items_root_course_module ON items(root_id, course_id, module_id)")
        try execute(database, "INSERT OR IGNORE INTO schema_migrations(version) VALUES (1)")
        try execute(database, "INSERT OR IGNORE INTO schema_migrations(version) VALUES (2)")
        try execute(database, "INSERT OR IGNORE INTO schema_migrations(version) VALUES (3)")
        try execute(database, "INSERT OR IGNORE INTO schema_migrations(version) VALUES (4)")
        try execute(database, "INSERT OR IGNORE INTO schema_migrations(version) VALUES (5)")
        try execute(database, "INSERT OR IGNORE INTO schema_migrations(version) VALUES (6)")
        try execute(database, "INSERT OR IGNORE INTO schema_migrations(version) VALUES (7)")
        try execute(database, "INSERT OR IGNORE INTO schema_migrations(version) VALUES (8)")
        try execute(database, "INSERT OR IGNORE INTO schema_migrations(version) VALUES (9)")
        try execute(database, "INSERT OR IGNORE INTO schema_migrations(version) VALUES (10)")
        try execute(database, "COMMIT")
        committed = true
    }

    private static func execute(_ database: OpaquePointer?, _ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw SyncDatabaseError.execution }
    }

    private static func columnExists(_ database: OpaquePointer?, table: String, column: String) throws -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK, let statement else { throw SyncDatabaseError.statement }
        defer { sqlite3_finalize(statement) }
        while try stepRow(statement) {
            if let name = sqlite3_column_text(statement, 1), String(cString: name) == column { return true }
        }
        return false
    }

    private func withStatement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        // Removing the checked-out statement also handles a nested use of the same SQL: it gets
        // its own cursor rather than resetting the outer reader mid-row. Only fixed internal SQL
        // and identifiers selected from finite internal lists reach this method.
        let statement: OpaquePointer
        if let cached = handle.statements.removeValue(forKey: sql) {
            statement = cached
        } else {
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v3(database, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &prepared, nil) == SQLITE_OK, let prepared else { throw SyncDatabaseError.statement }
            statement = prepared
            handle.prepareCount += 1
        }
        defer {
            // reset's return value is the prior step error, not a failure to reset. Always clear
            // bindings as well, including on throws, so no transaction or account data is held.
            sqlite3_reset(statement)
            let cleared = sqlite3_clear_bindings(statement) == SQLITE_OK
            if cleared && handle.statements[sql] == nil { handle.statements[sql] = statement }
            else { sqlite3_finalize(statement) }
        }
        return try body(statement)
    }

    /// Completes one use of a bulk statement before binding the next row, even on failure.
    private func withResetRow(_ statement: OpaquePointer, _ body: () throws -> Void) throws {
        defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
        try body()
    }

    private func bind(_ value: String?, to statement: OpaquePointer, index: Int32) throws {
        guard let value else {
            sqlite3_bind_null(statement, index)
            return
        }
        guard sqlite3_bind_text(statement, index, value, -1, transientDestructor) == SQLITE_OK else { throw SyncDatabaseError.execution }
    }

    private func bind(_ value: Int64?, to statement: OpaquePointer, index: Int32) throws {
        guard let value else { sqlite3_bind_null(statement, index); return }
        guard sqlite3_bind_int64(statement, index, value) == SQLITE_OK else { throw SyncDatabaseError.execution }
    }

    private func stepDone(_ statement: OpaquePointer) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else { throw SyncDatabaseError.execution }
    }

    private func rootID(forOperation id: UUID) throws -> UUID {
        try withStatement("SELECT root_id FROM pending_operations WHERE id = ?") { statement in
            try bind(id.uuidString, to: statement, index: 1)
            guard try stepRow(statement), let rootID = uuid(statement, 0) else { throw SyncDatabaseError.execution }
            return rootID
        }
    }

    private func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }

    private func optionalInt64(_ statement: OpaquePointer, _ column: Int32) -> Int64? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, column)
    }

    private func uuid(_ statement: OpaquePointer, _ column: Int32) -> UUID? {
        text(statement, column).flatMap(UUID.init(uuidString:))
    }
}
