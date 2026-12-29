import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import BeepbarApp

/// A synthetic installation as BeepBar 4.0.2 (commit 78b9289a) leaves it on disk, built in a
/// temporary directory with fake values only (#464).
///
/// Every format is spelled out here (schema, JSON, key names) instead of being produced by the
/// current stores, so a later change to a store is compared with what installed users really have.
/// When `sync.sqlite`, the saved course list or a preference changes on purpose, keep these values
/// and make the tests list the difference.
struct Upgrade402Fixture {
    enum Scenario: CaseIterable, Sendable {
        /// Signed in, with a sync folder, one course renamed by the user.
        case signedIn
        /// After «Disconnetti»: no token, saved list, saved results or exclusions.
        case signedOut
        /// Moodle refused the token: it is still on disk, and the expiry is recorded.
        case expiredCredential
        /// The sync folder is gone (unmounted, moved or deleted); everything else is intact.
        case folderMissing
    }

    static let prefix = "io.github.tvaccari.beepbar."
    static let siteID = "polimi"
    static let accountID = 7
    static let rootID = UUID(uuidString: "00000000-4020-4000-8000-000000000001")!
    static let courses: [(id: Int64, name: String)] = [(1, "Analisi Matematica"), (2, "Fisica Tecnica"), (3, "Chimica")]
    /// Course 2 was renamed by the user; 1 and 3 keep the folder 4.0.2 generates.
    static let folders: [Int64: String] = [1: "analisi-matematica", 2: "Appunti di Fisica", 3: "chimica"]
    static let enabledCourseIDs: Set<Int64> = [1, 2]
    static let lastSync = 1_790_000_000.0

    let scenario: Scenario
    let token: String
    let base: URL
    /// The absolute path of a property list inside `base`, so no preference reaches the Mac's.
    let defaultsSuite: String

    /// `Application Support/Beepbar` of this install.
    var support: URL { base.appending(path: "Application Support/Beepbar", directoryHint: .isDirectory) }
    var syncFolder: URL { base.appending(path: "Materiali", directoryHint: .isDirectory) }
    var tokenFile: URL { support.appending(path: "credential.token") }
    var databaseFile: URL { support.appending(path: "sync.sqlite") }
    var courseListFile: URL { support.appending(path: "course-list.json") }
    var accountFile: URL { support.appending(path: "materials-accepted-account-v1.json") }
    var defaults: UserDefaults { UserDefaults(suiteName: defaultsSuite)! }

    func key(_ name: String) -> String { Self.prefix + name }

    func remove() {
        defaults.removePersistentDomain(forName: defaultsSuite)
        try? FileManager.default.removeItem(at: base)
    }

    static func make(_ scenario: Scenario, token: String = "fake-token-4020") throws -> Upgrade402Fixture {
        let base = FileManager.default.temporaryDirectory.appending(path: "BeepbarUpgrade402-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fixture = Upgrade402Fixture(scenario: scenario, token: token, base: base,
                                        defaultsSuite: base.appending(path: "defaults").path)
        try FileManager.default.createDirectory(at: fixture.support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fixture.writeSyncFolder()
        try fixture.writeDatabase()
        try fixture.writeSupportFiles()
        fixture.writePreferences()
        if scenario == .folderMissing { try FileManager.default.removeItem(at: fixture.syncFolder) }
        return fixture
    }

    // MARK: Sync folder

    /// Relative path → contents. The last file is the user's own, unknown to BeepBar.
    static let files: [String: String] = [
        "analisi-matematica/Materiali/Lezioni/lezione-1.txt": "fake lecture 1",
        "Appunti di Fisica/Materiali/Lezioni/esercizi.txt": "fake exercises",
        ".beepbar/conflicts/fake-incoming.txt": "fake incoming version",
        "Appunti di Fisica/i miei appunti.txt": "fake user notes",
    ]

    private func writeSyncFolder() throws {
        for (path, contents) in Self.files {
            let url = syncFolder.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
        }
        try FileManager.default.createDirectory(at: syncFolder.appending(path: Self.folders[3]!), withIntermediateDirectories: true)
    }

    // MARK: sync.sqlite

    /// `sqlite_master` of a database created by 4.0.2 (`SyncDatabase.migrate`, migrations 1–10).
    static let schema: [String] = [
        "CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY)",
        "CREATE TABLE roots (id TEXT PRIMARY KEY, canonical_path TEXT NOT NULL UNIQUE, security_bookmark BLOB, settings_json TEXT NOT NULL DEFAULT '{}')",
        "CREATE TABLE sync_scopes (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, display_name TEXT NOT NULL, local_folder TEXT NOT NULL DEFAULT '', enabled INTEGER NOT NULL CHECK(enabled IN (0, 1)), auto_sync INTEGER NOT NULL DEFAULT 0 CHECK(auto_sync IN (0, 1)), managed_directory INTEGER NOT NULL DEFAULT 0 CHECK(managed_directory IN (0, 1)), directory_device INTEGER, directory_inode INTEGER, layout TEXT NOT NULL DEFAULT 'webeep' CHECK(layout IN ('webeep', 'module', 'week')), PRIMARY KEY(root_id, course_id), UNIQUE(root_id, local_folder))",
        "CREATE TABLE remote_observations (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, remote_id TEXT NOT NULL, observed_revision TEXT NOT NULL, observed_sha256 TEXT, relative_path TEXT NOT NULL, size INTEGER NOT NULL, first_seen_at REAL NOT NULL, last_seen_at REAL NOT NULL, last_notified_revision TEXT, PRIMARY KEY(root_id, remote_id))",
        "CREATE TABLE items (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, relative_path TEXT NOT NULL, base_sha256 TEXT NOT NULL, remote_revision TEXT NOT NULL, last_seen_at REAL, course_id INTEGER, module_id INTEGER, placement_section TEXT, placement_module TEXT, placement_single INTEGER, local_device INTEGER, local_inode INTEGER, user_placement TEXT CHECK(user_placement IS NULL OR user_placement IN ('renamed', 'placed')), week_start TEXT, trusted_device INTEGER, trusted_inode INTEGER, PRIMARY KEY(root_id, remote_id), CHECK((course_id IS NULL AND module_id IS NULL) OR (course_id IS NOT NULL AND module_id IS NOT NULL)))",
        "CREATE TABLE pending_local_moves (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, from_path TEXT NOT NULL, to_path TEXT NOT NULL, local_device INTEGER NOT NULL, local_inode INTEGER NOT NULL, user_placement TEXT CHECK(user_placement IS NULL OR user_placement IN ('renamed', 'placed')), origin TEXT NOT NULL CHECK(origin IN ('app', 'undo')), PRIMARY KEY(root_id, remote_id))",
        "CREATE TABLE week_folders (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, week_start TEXT NOT NULL, folder_name TEXT NOT NULL, PRIMARY KEY(root_id, course_id, week_start))",
        "CREATE TABLE pending_layout_moves (id TEXT PRIMARY KEY, root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, layout TEXT NOT NULL CHECK(layout IN ('webeep', 'module', 'week')), UNIQUE(root_id, course_id))",
        "CREATE TABLE pending_layout_move_files (move_id TEXT NOT NULL REFERENCES pending_layout_moves(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, old_path TEXT NOT NULL, new_path TEXT NOT NULL, source_kind TEXT NOT NULL CHECK(source_kind IN ('MISSING', 'PRESENT')), source_device INTEGER, source_inode INTEGER, source_sha256 TEXT, week_start TEXT, requires_unchanged_contents INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(move_id, remote_id))",
        "CREATE TABLE excluded_items (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, course_id INTEGER, module_id INTEGER, relative_path TEXT NOT NULL, base_sha256 TEXT NOT NULL, remote_revision TEXT NOT NULL, placement_section TEXT, placement_module TEXT, placement_single INTEGER, user_placement TEXT, local_sha256 TEXT NOT NULL, locally_modified INTEGER NOT NULL CHECK(locally_modified IN (0, 1)), local_device INTEGER NOT NULL, local_inode INTEGER NOT NULL, trash_location TEXT, latest_remote_revision TEXT NOT NULL, remote_updated_at REAL, notified_revision TEXT, excluded_at REAL NOT NULL, phase TEXT NOT NULL CHECK(phase IN ('trashing', 'excluded')), week_start TEXT, PRIMARY KEY(root_id, remote_id))",
        "CREATE TABLE detached_items (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, relative_path TEXT NOT NULL, PRIMARY KEY(root_id, remote_id))",
        "CREATE TABLE remote_changes (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, id TEXT PRIMARY KEY, course_id INTEGER NOT NULL, remote_id TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('moved', 'removed', 'reuploaded')), relative_path TEXT NOT NULL, target_path TEXT, new_remote_id TEXT, placement_section TEXT, placement_module TEXT, placement_single INTEGER, local_sha256 TEXT NOT NULL, locally_modified INTEGER NOT NULL CHECK(locally_modified IN (0, 1)), detected_at REAL NOT NULL, UNIQUE(root_id, remote_id))",
        "CREATE TABLE pending_remote_moves (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, batch_id TEXT NOT NULL, from_path TEXT NOT NULL, to_path TEXT NOT NULL, sha256 TEXT NOT NULL, placement_section TEXT, placement_module TEXT, placement_single INTEGER, PRIMARY KEY(root_id, remote_id))",
        "CREATE TABLE conflicts (id TEXT PRIMARY KEY, root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, relative_path TEXT NOT NULL, incoming_path TEXT NOT NULL, base_sha256 TEXT, local_sha256 TEXT, remote_sha256 TEXT NOT NULL, remote_revision TEXT NOT NULL, detected_at REAL NOT NULL, status TEXT NOT NULL CHECK(status IN ('open', 'resolved')))",
        "CREATE TABLE pending_operations (id TEXT PRIMARY KEY, root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, destination_path TEXT NOT NULL, stage_path TEXT NOT NULL, expected_local_kind TEXT NOT NULL DEFAULT 'unknown' CHECK(expected_local_kind IN ('missing', 'present', 'unknown')), expected_local_sha256 TEXT, remote_sha256 TEXT NOT NULL DEFAULT '', remote_revision TEXT NOT NULL DEFAULT '', phase TEXT NOT NULL DEFAULT 'prepared' CHECK(phase IN ('prepared', 'committed')), course_id INTEGER, module_id INTEGER, staged_device INTEGER, staged_inode INTEGER, week_start TEXT, UNIQUE(root_id, remote_id), UNIQUE(root_id, destination_path))",
        "CREATE TABLE pending_scope_moves (id TEXT PRIMARY KEY, root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, old_folder TEXT NOT NULL, new_folder TEXT NOT NULL, phase TEXT NOT NULL CHECK(phase IN ('prepared')), UNIQUE(root_id, course_id), UNIQUE(root_id, new_folder))",
        "CREATE TABLE module_path_overrides (root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, module_id INTEGER NOT NULL, local_folder TEXT NOT NULL, last_known_name TEXT NOT NULL, PRIMARY KEY(root_id, course_id, module_id))",
        "CREATE TABLE pending_module_moves (id TEXT PRIMARY KEY, root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE, course_id INTEGER NOT NULL, module_id INTEGER NOT NULL, action TEXT NOT NULL CHECK(action IN ('set', 'remove')), old_folder TEXT, new_folder TEXT, last_known_name TEXT NOT NULL, phase TEXT NOT NULL CHECK(phase = 'prepared'), UNIQUE(root_id, course_id, module_id))",
        "CREATE TABLE pending_module_move_files (move_id TEXT NOT NULL REFERENCES pending_module_moves(id) ON DELETE CASCADE, remote_id TEXT NOT NULL, old_path TEXT NOT NULL, new_path TEXT NOT NULL, source_kind TEXT NOT NULL CHECK(source_kind IN ('MISSING', 'PRESENT')), source_device INTEGER, source_inode INTEGER, source_sha256 TEXT, PRIMARY KEY(move_id, remote_id), CHECK((source_kind = 'MISSING' AND source_device IS NULL AND source_inode IS NULL AND source_sha256 IS NULL) OR (source_kind = 'PRESENT' AND source_device IS NOT NULL AND source_inode IS NOT NULL AND source_sha256 IS NOT NULL)))",
        "CREATE UNIQUE INDEX pending_operations_root_remote ON pending_operations(root_id, remote_id)",
        "CREATE UNIQUE INDEX pending_operations_root_destination ON pending_operations(root_id, destination_path)",
        "CREATE INDEX conflicts_root_remote_status ON conflicts(root_id, remote_id, status)",
        "CREATE INDEX items_root_course_module ON items(root_id, course_id, module_id)",
    ]

    private func writeDatabase() throws {
        var statements = Self.schema
        statements += (1...10).map { "INSERT INTO schema_migrations(version) VALUES (\($0))" }
        let root = Self.rootID.uuidString
        statements.append("INSERT INTO roots(id, canonical_path) VALUES ('\(root)', '\(syncFolder.standardizedFileURL.resolvingSymlinksInPath().path)')")
        for course in Self.courses {
            let folder = Self.folders[course.id]!
            var info = stat()
            guard stat(syncFolder.appending(path: folder).path, &info) == 0 else { throw CocoaError(.fileNoSuchFile) }
            statements.append("INSERT INTO sync_scopes(root_id, course_id, display_name, local_folder, enabled, managed_directory, directory_device, directory_inode) VALUES ('\(root)', \(course.id), '\(course.name)', '\(folder)', \(Self.enabledCourseIDs.contains(course.id) ? 1 : 0), 1, \(info.st_dev), \(info.st_ino))")
        }
        for (remoteID, course, path) in [("fake-file-1", 1, "analisi-matematica/Materiali/Lezioni/lezione-1.txt"), ("fake-file-2", 2, "Appunti di Fisica/Materiali/Lezioni/esercizi.txt")] {
            statements.append("INSERT INTO items(root_id, remote_id, relative_path, base_sha256, remote_revision, last_seen_at, course_id, module_id) VALUES ('\(root)', '\(remoteID)', '\(path)', '\(Self.sha256(Self.files[path]!))', 'fake-revision-1', \(Self.lastSync), \(course), \(course * 100))")
        }
        statements.append("INSERT INTO module_path_overrides(root_id, course_id, module_id, local_folder, last_known_name) VALUES ('\(root)', 2, 200, 'Laboratorio', 'Lab')")
        statements.append("INSERT INTO conflicts(id, root_id, remote_id, relative_path, incoming_path, base_sha256, local_sha256, remote_sha256, remote_revision, detected_at, status) VALUES ('00000000-4020-4000-8000-000000000002', '\(root)', 'fake-file-1', 'analisi-matematica/Materiali/Lezioni/lezione-1.txt', '.beepbar/conflicts/fake-incoming.txt', 'fake-base', '\(Self.sha256("fake lecture 1"))', '\(Self.sha256("fake incoming version"))', 'fake-revision-2', \(Self.lastSync), 'open')")
        // «Disconnetti» forgets the exclusions.
        if scenario != .signedOut {
            statements.append("INSERT INTO excluded_items(root_id, remote_id, course_id, module_id, relative_path, base_sha256, remote_revision, local_sha256, locally_modified, local_device, local_inode, latest_remote_revision, excluded_at, phase) VALUES ('\(root)', 'fake-file-3', 1, 100, 'analisi-matematica/Materiali/Lezioni/vecchia.txt', 'fake-sha', 'fake-revision-1', 'fake-sha', 0, 1, 1, 'fake-revision-1', \(Self.lastSync), 'excluded')")
        }
        try Self.withDatabase(databaseFile, flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE) { database in
            for sql in ["PRAGMA journal_mode = WAL"] + statements {
                try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK, "\(String(cString: sqlite3_errmsg(database))): \(sql)")
            }
        }
    }

    // MARK: Application Support files

    private func writeSupportFiles() throws {
        try write(#"{"accountID":\#(Self.accountID),"siteID":"\#(Self.siteID)","version":1}"#, to: accountFile)
        guard scenario != .signedOut else { return }
        try write(token, to: tokenFile)
        // The saved list is tied to the token by this fingerprint, never to the token itself.
        let fingerprint = Self.sha256("beepbar.course-list.credential.v1\u{0}\(Self.siteID)\u{0}\(token)")
        let courses = Self.courses.map { #"{"displayName":"\#($0.name)","id":\#($0.id),"isVisible":true,"shortName":"\#($0.name)"}"# }.joined(separator: ",")
        try write(#"{"courses":[\#(courses)],"identity":{"credential":"\#(fingerprint)","rootID":"\#(Self.rootID.uuidString)","siteID":"\#(Self.siteID)"},"savedAt":\#(Int(Date().timeIntervalSince1970) - 60),"version":1}"#, to: courseListFile)
    }

    private func write(_ contents: String, to url: URL) throws {
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: Preferences

    var summaryKey: String { key("last-successful-summary.v1.\(Self.rootID.uuidString)") }
    var reconciliationKey: String { key("last-successful-reconciliation.v1.\(Self.rootID.uuidString)") }
    var colorsKey: String { key("course-colors.v1.\(Self.siteID).\(Self.accountID)") }

    private func writePreferences() {
        let defaults = defaults
        defaults.set("it", forKey: key("language.v1"))
        defaults.set(true, forKey: key("onboarding-completed.v1"))
        defaults.set(syncFolder.standardizedFileURL.resolvingSymlinksInPath().path, forKey: key("root-path.v1"))
        defaults.set(Self.rootID.uuidString, forKey: key("root-id.v1"))
        defaults.set(Self.siteID, forKey: key("moodle-site.v1"))
        defaults.set(Self.enabledCourseIDs.map(String.init).sorted(), forKey: key("enabled-courses.v1"))
        defaults.set(true, forKey: key("auto-sync.v1"))
        defaults.set(3_600, forKey: key("auto-sync-interval.v1"))
        defaults.set(true, forKey: key("data-saver.v1"))
        defaults.set(false, forKey: key("notifications-enabled.v1"))
        defaults.set("grid", forKey: key("menu-panel-layout.v1"))
        defaults.set("pie", forKey: key("menu-panel-progress.v1"))
        defaults.set(true, forKey: "launchAtLoginDefaultApplied")
        // A binary property list, as `CourseColorStore` writes it.
        let colors: [String: [String: String]] = ["automaticHueIDs": ["1": "blue", "2": "violet", "3": "raspberry"], "hueIDs": ["2": "raspberry"]]
        defaults.set(try! PropertyListSerialization.data(fromPropertyList: colors, format: .binary, options: 0), forKey: colorsKey)
        if scenario == .expiredCredential { defaults.set(true, forKey: key("credential-expired.v1")) }
        guard scenario != .signedOut else { return }
        defaults.set(Self.lastSync, forKey: reconciliationKey)
        // `completedAt` counts from 2001, as `JSONEncoder` writes a `Date` by default.
        defaults.set(Data(#"{"added":2,"completedAt":\#(Int(Self.lastSync - Date.timeIntervalBetween1970AndReferenceDate)),"conflicts":0,"failures":0,"perCourse":[{"added":2,"courseFolder":"analisi-matematica","courseID":1,"failedItems":[],"items":[{"id":"fake-file-1","kind":{"added":{}},"name":"lezione-1.txt"}],"movedItems":[],"updated":1}],"preservedLocal":0,"unchanged":5,"updated":1}"#.utf8), forKey: summaryKey)
    }

    // MARK: Everything the install holds, for before/after comparisons

    struct Contents: Equatable {
        /// Every preference of the install.
        var preferences: [String: NSObject]
        /// Relative path → bytes and permissions of every file, the database aside.
        var files: [String: String]
        /// `sqlite_master` of the database.
        var schema: Set<String>
        /// Table → its rows, sorted.
        var rows: [String: [String]]

        /// This 4.0.2 install once the current version has opened its database: one new table for
        /// folder owners (#581), empty until an account is validated. Nothing else may differ.
        var afterOpening: Contents {
            var opened = self
            opened.schema.insert("CREATE TABLE root_owners (root_id TEXT PRIMARY KEY REFERENCES roots(id) ON DELETE CASCADE, site_id TEXT NOT NULL CHECK(length(site_id) > 0), user_id INTEGER NOT NULL CHECK(user_id > 0))")
            opened.rows["root_owners"] = []
            return opened
        }
    }

    func contents() throws -> Contents {
        let preferences = (defaults.persistentDomain(forName: defaultsSuite) ?? [:]).mapValues { $0 as! NSObject }
        var files: [String: String] = [:]
        let enumerator = try #require(FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]))
        let basePath = base.standardizedFileURL.resolvingSymlinksInPath().path
        for case let url as URL in enumerator where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            let path = String(url.standardizedFileURL.resolvingSymlinksInPath().path.dropFirst(basePath.count + 1))
            guard !url.lastPathComponent.hasPrefix("sync.sqlite"), url.lastPathComponent != "defaults.plist" else { continue }
            let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            files[path] = "\(String(permissions ?? 0, radix: 8)) \(try Data(contentsOf: url).base64EncodedString())"
        }
        var schema: Set<String> = []
        var rows: [String: [String]] = [:]
        try Self.withDatabase(databaseFile, flags: SQLITE_OPEN_READWRITE) { database in
            schema = Set(try Self.query(database, "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL"))
            for table in try Self.query(database, "SELECT name FROM sqlite_master WHERE type = 'table'") {
                rows[table] = try Self.query(database, "SELECT * FROM \(table)").sorted()
            }
        }
        return Contents(preferences: preferences, files: files, schema: schema, rows: rows)
    }

    static func sha256(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func withDatabase(_ url: URL, flags: Int32, _ body: (OpaquePointer) throws -> Void) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open_v2(url.path, &database, flags, nil) == SQLITE_OK)
        try body(try #require(database))
    }

    private static func query(_ database: OpaquePointer, _ sql: String) throws -> [String] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try #require(sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK)
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "NULL"
            }.joined(separator: "|"))
        }
        return rows
    }
}
