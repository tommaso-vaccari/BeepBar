import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BeepbarCore

/// Differential oracle between platforms (#256). Each scenario in `Tests/SyncOracle/scenarios`
/// describes Moodle listings, local edits and user choices; the Core runs it end to end against a
/// real sync folder and database, and the observable result (sync counts, final tree, baselines,
/// conflicts, pending choices, journals) must equal the reference in `Tests/SyncOracle/references`.
/// macOS is the reference platform; Linux and Windows must reproduce it. A platform may differ only
/// through an entry in `Tests/SyncOracle/platform-differences.json`, which names the alternative
/// reference and the reason. An entry whose alternative equals the shared reference fails, so the
/// list shrinks as soon as a platform catches up.
///
/// `BEEPBAR_SYNC_ORACLE_RECORD=1 swift test --filter SyncOracleTests` rewrites the file this
/// platform compares against. Record shared references on macOS, review the diff, then commit.
@Suite(.serialized) struct SyncOracleTests {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("SyncOracle", isDirectory: true)

    static let scenarioNames: [String] = {
        let folder = directory.appendingPathComponent("scenarios", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }()

    static var platform: String {
        #if os(macOS)
        "macos"
        #elseif os(Windows)
        "windows"
        #else
        "linux"
        #endif
    }

    @Test func scenariosAreFound() throws {
        #expect(Self.scenarioNames.count >= 20, "missing scenarios in \(Self.directory.path)")
        let differences = try OracleDifferences.load(from: Self.directory)
        for entry in differences.entries {
            #expect(Self.scenarioNames.contains(entry.scenario), "difference for an unknown scenario: \(entry.scenario)")
            #expect(entry.platforms.allSatisfy { ["linux", "windows"].contains($0) }, "macOS is the reference platform: \(entry.scenario)")
            #expect(!entry.reason.isEmpty, "a difference needs a reason: \(entry.scenario)")
            let alternative = try? Data(contentsOf: Self.directory.appendingPathComponent("references/\(entry.reference)"))
            let shared = try? Data(contentsOf: Self.directory.appendingPathComponent("references/\(entry.scenario).json"))
            #expect(alternative != nil && alternative != shared, "\(entry.reference) must exist and differ from the shared reference")
        }
        // Every reference belongs to a scenario or to a difference entry.
        let references = try FileManager.default.contentsOfDirectory(atPath: Self.directory.appendingPathComponent("references").path)
        let expected = Set(Self.scenarioNames.map { "\($0).json" } + differences.entries.map(\.reference))
        #expect(Set(references) == expected, "orphan or missing references")
    }

    @Test(arguments: SyncOracleTests.scenarioNames)
    func platformReproducesReference(_ name: String) async throws {
        let scenarioData = try Data(contentsOf: Self.directory.appendingPathComponent("scenarios/\(name).json"))
        let scenario = try JSONDecoder().decode(OracleScenario.self, from: scenarioData)
        let actual = try await OracleRun.execute(scenario)
        let actualText = actual.text

        let shared = Self.directory.appendingPathComponent("references/\(name).json")
        let difference = try OracleDifferences.load(from: Self.directory).entry(for: name, platform: Self.platform)
        let expectedURL = difference.map { Self.directory.appendingPathComponent("references/\($0.reference)") } ?? shared

        if ProcessInfo.processInfo.environment["BEEPBAR_SYNC_ORACLE_RECORD"] == "1" {
            try Data(actualText.utf8).write(to: expectedURL)
            return
        }
        // A Windows checkout may convert line endings.
        let expected = try String(contentsOf: expectedURL, encoding: .utf8).replacingOccurrences(of: "\r\n", with: "\n")
        #expect(actualText == expected, """
            \(name) on \(Self.platform) differs from \(expectedURL.lastPathComponent).
            If the change is intended on every platform, record it on macOS. If it is intended only here,
            add an entry to platform-differences.json. Actual result:
            \(actualText)
            """)
        if let difference {
            let sharedText = try String(contentsOf: shared, encoding: .utf8).replacingOccurrences(of: "\r\n", with: "\n")
            #expect(sharedText != expected, "\(name): \(difference.reference) equals the shared reference; remove its entry from platform-differences.json")
        }
    }
}

// MARK: - Scenario format

struct OracleScenario: Decodable {
    /// The section of docs/sync-behavior.en.md the scenario exercises.
    let behavior: String
    /// Course id → initial course folder.
    let courses: [String: String]
    let steps: [Step]

    struct RemoteFile: Decodable {
        let course: Int64
        /// Unique per course; names the download URL.
        let file: Int
        let section: String
        let module: Int64
        let moduleName: String
        let filename: String
        let contents: String
        /// When false, Moodle omits the content hash and the revision is `timemodified:size`.
        let hashed: Bool?
        let timemodified: Int?
        /// `resource` for a single-file resource module; `folder` otherwise.
        let modname: String?
        /// Moodle's `timecreated`, as a day (`2025-10-08`), published at 12:00 UTC.
        let created: String?
    }

    struct Local: Decodable {
        let write: [String: String]?
        let delete: [String]?
        let mkdir: [String]?
        let move: [String: String]?
    }

    struct Choice: Decodable {
        let path: String
        let action: String
    }

    struct Rename: Decodable {
        let course: Int64
        let to: String
    }

    /// «Organizza» a course's layout (sync-behavior §5.1).
    struct OrganizeLayout: Decodable {
        let course: Int64
        let layout: String
        let moveEdited: Bool?
    }

    struct Organize: Decodable {
        let course: Int64
        let module: Int64
        /// Absent restores Moodle's layout.
        let folder: String?
    }

    /// Rinomina (`to` is a name) or Sposta in (`folder`), from BeepBar.
    struct FileAction: Decodable {
        let path: String
        let to: String?
        let folder: String?
    }

    struct Step: Decodable {
        /// Replaces what Moodle lists, for every course.
        let remote: [RemoteFile]?
        /// Courses whose listing Moodle refuses until the next `remote` step.
        let refuse: [Int64]?
        let sync: Bool?
        let local: Local?
        let resolveConflict: Choice?
        let resolveRemoteChange: Choice?
        let renameCourse: Rename?
        let organizeModule: Organize?
        let fileAction: FileAction?
        /// ⌘Z of the last `fileAction`.
        let undo: Bool?
        /// «Sposta nel Cestino» of this path (sync-behavior §2.2).
        let trash: String?
        /// ⌘Z of the last `trash`.
        let undoTrash: Bool?
        /// «Scarica di nuovo» of the file excluded from this path (sync-behavior §2.2).
        let downloadAgain: String?
        let organizeLayout: OrganizeLayout?
    }
}

struct OracleDifferences: Decodable {
    struct Entry: Decodable {
        let scenario: String
        let platforms: [String]
        /// File name under references/ holding this platform's expected result.
        let reference: String
        let reason: String
    }

    let entries: [Entry]

    static func load(from directory: URL) throws -> OracleDifferences {
        let data = try Data(contentsOf: directory.appendingPathComponent("platform-differences.json"))
        return OracleDifferences(entries: try JSONDecoder().decode([Entry].self, from: data))
    }

    func entry(for scenario: String, platform: String) -> Entry? {
        entries.first { $0.scenario == scenario && $0.platforms.contains(platform) }
    }
}

// MARK: - Observed result

/// The observed result, written with a fixed layout (sorted keys, two-space indent) so that the
/// text does not depend on the platform's JSON encoder.
indirect enum OracleValue: Equatable {
    case string(String)
    case int(Int)
    case bool(Bool)
    case null
    case array([OracleValue])
    case object([String: OracleValue])

    var text: String { render(indent: "") + "\n" }

    private func render(indent: String) -> String {
        let inner = indent + "  "
        switch self {
        case .string(let value): return Self.quote(value)
        case .int(let value): return String(value)
        case .bool(let value): return value ? "true" : "false"
        case .null: return "null"
        case .array(let values):
            guard !values.isEmpty else { return "[]" }
            return "[\n" + values.map { inner + $0.render(indent: inner) }.joined(separator: ",\n") + "\n\(indent)]"
        case .object(let values):
            guard !values.isEmpty else { return "{}" }
            let keys = values.keys.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
            return "{\n" + keys.map { inner + Self.quote($0) + ": " + values[$0]!.render(indent: inner) }.joined(separator: ",\n") + "\n\(indent)}"
        }
    }

    private static func quote(_ value: String) -> String {
        var result = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\t": result += "\\t"
            case "\r": result += "\\r"
            default:
                if scalar.value < 0x20 { result += String(format: "\\u%04x", scalar.value) }
                else { result.unicodeScalars.append(scalar) }
            }
        }
        return result + "\""
    }
}

// MARK: - Runner

private final class OracleRun: @unchecked Sendable {
    let container: URL
    let root: URL
    let trashDirectory: URL
    let rootID = UUID()
    let database: SyncDatabase
    let upstream = OracleUpstream()
    let policy = WeBeepServerPolicy(endpoint: URL(string: "https://oracle.beepbar.test/webservice/rest/server.php")!, siteURL: URL(string: "https://oracle.beepbar.test")!, scheme: "https", host: "oracle.beepbar.test", port: 443)
    let gate = RootOperationGate()
    let fileStore: FileStore
    let client: WeBeepAPIClient
    let coordinator: SyncCoordinator
    /// SHA-256 → text, for every contents the scenario mentions.
    var labels: [String: String] = [:]
    /// Moodle content hash → "hash(text)", for every contents Moodle lists in the scenario.
    var revisions: [String: String] = [:]
    /// Renames and moves from BeepBar, most recent last, for `undo` steps.
    var undoStack: [LocalMoveRecord] = []
    var trashStack: [LocalTrashRecord] = []

    private init(courses: [String: String]) async throws {
        container = FileManager.default.temporaryDirectory.appendingPathComponent("oracle-" + UUID().uuidString, isDirectory: true)
        root = container.appendingPathComponent("Sync", isDirectory: true)
        trashDirectory = container.appendingPathComponent("Trash", isDirectory: true)
        let support = container.appendingPathComponent("Support", isDirectory: true)
        for folder in [root, trashDirectory, support] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        database = try SyncDatabase(url: support.appendingPathComponent("state.sqlite"))
        OracleProtocol.upstream = upstream
        let transport = FixtureHTTPTransport(OracleProtocol.self)
        client = WeBeepAPIClient(policy: policy, transport: transport)
        let downloader = RemoteDownloader(transport: transport, policy: policy)
        let trash = trashDirectory
        #if os(Windows)
        fileStore = try FileStore(root: root, trash: { url in
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString))
        })
        #else
        fileStore = try FileStore(root: root, beforeMove: nil, locatingTrash: { url in
            let destination = trash.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        })
        #endif
        coordinator = try SyncCoordinator(rootID: rootID, rootURL: root, database: database, gate: gate, apiClient: client, downloader: downloader, fileStore: fileStore)
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        for (course, folder) in courses {
            let id = try #require(Int64(course))
            try await database.upsertScope(SyncScope(rootID: rootID, courseID: id, displayName: folder, localFolder: folder, enabled: true))
        }
    }

    static func execute(_ scenario: OracleScenario) async throws -> OracleValue {
        let run = try await OracleRun(courses: scenario.courses)
        defer { try? FileManager.default.removeItem(at: run.container) }
        try await run.learnLabels(scenario)
        var results: [OracleValue] = []
        for (index, step) in scenario.steps.enumerated() {
            if let remote = step.remote { run.upstream.set(remote) }
            if let refuse = step.refuse { run.upstream.refuse(Set(refuse)) }
            if let local = step.local { try run.apply(local) }
            var action: String?
            var outcome: [String: OracleValue] = [:]
            do {
                if step.sync == true {
                    action = "sync"
                    outcome = try await run.synchronize()
                } else if let choice = step.resolveConflict {
                    action = "resolveConflict \(choice.action) \(choice.path)"
                    outcome = try await run.resolveConflict(choice)
                } else if let choice = step.resolveRemoteChange {
                    action = "resolveRemoteChange \(choice.action) \(choice.path)"
                    outcome = try await run.resolveRemoteChange(choice)
                } else if let rename = step.renameCourse {
                    action = "renameCourse \(rename.course) \(rename.to)"
                    try await CourseFolderRenamer(database: run.database, fileStore: run.fileStore, gate: run.gate).rename(rootID: run.rootID, courseID: rename.course, from: try #require(try await run.database.scopeFolder(rootID: run.rootID, courseID: rename.course)), to: rename.to)
                    outcome = ["result": .string("renamed")]
                } else if let organize = step.organizeModule {
                    action = "organizeModule \(organize.course) \(organize.module) \(organize.folder ?? "-")"
                    outcome = try await run.organize(organize)
                } else if let fileAction = step.fileAction {
                    action = fileAction.to.map { "rename \(fileAction.path) \($0)" } ?? "moveTo \(fileAction.path) \(fileAction.folder ?? "-")"
                    outcome = try await run.perform(fileAction)
                } else if step.undo == true {
                    action = "undo"
                    outcome = try await run.undoLast()
                } else if let path = step.trash {
                    action = "trash \(path)"
                    outcome = try await run.trash(path)
                } else if step.undoTrash == true {
                    action = "undoTrash"
                    outcome = try await run.undoTrash()
                } else if let layout = step.organizeLayout {
                    action = "organizeLayout \(layout.course) \(layout.layout)"
                    outcome = try await run.organizeLayout(layout)
                } else if let path = step.downloadAgain {
                    action = "downloadAgain \(path)"
                    outcome = try await run.downloadAgain(path)
                }
            } catch {
                outcome = ["error": .string(Self.describe(error))]
            }
            if let action {
                results.append(.object(["step": .int(index), "action": .string(action), "outcome": .object(outcome), "state": try await run.state()]))
            }
        }
        return .object(["behavior": .string(scenario.behavior), "steps": .array(results)])
    }

    /// Errors are compared by type and case, never by platform message text.
    static func describe(_ error: Error) -> String {
        if error is CocoaError || type(of: error) == NSError.self { return "NSError" }
        return "\(type(of: error)).\(error)"
    }

    private func learnLabels(_ scenario: OracleScenario) async throws {
        var texts: Set<String> = []
        for step in scenario.steps {
            for file in step.remote ?? [] {
                texts.insert(file.contents)
                revisions[OracleUpstream.contentHash(file.contents)] = "hash(\(file.contents))"
            }
            for text in step.local?.write?.values.map({ $0 }) ?? [] { texts.insert(text) }
        }
        let scratch = container.appendingPathComponent("Labels", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let store = try FileStore(root: scratch)
        for (index, text) in texts.sorted().enumerated() {
            try Data(text.utf8).write(to: scratch.appendingPathComponent("\(index)"))
            if case .present(let sha) = try await store.inspect(try RelativePath("\(index)")) { labels[sha] = text }
        }
    }

    private func label(_ sha: String?) -> String {
        guard let sha else { return "<none>" }
        return labels[sha] ?? "<unknown \(sha.prefix(12))>"
    }

    private func revisionLabel(_ revision: String) -> String {
        revisions[revision] ?? revision
    }

    private func url(_ path: String) -> URL {
        path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
    }

    private func apply(_ local: OracleScenario.Local) throws {
        let fm = FileManager.default
        for path in local.delete ?? [] { try fm.removeItem(at: url(path)) }
        for (source, destination) in (local.move ?? [:]).sorted(by: { $0.key < $1.key }) {
            try fm.createDirectory(at: url(destination).deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: url(source), to: url(destination))
        }
        for path in local.mkdir ?? [] { try fm.createDirectory(at: url(path), withIntermediateDirectories: true) }
        for (path, text) in (local.write ?? [:]).sorted(by: { $0.key < $1.key }) {
            try fm.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url(path))
        }
    }

    private func targets() async throws -> [SyncTarget] {
        try await database.scopes(rootID: rootID, enabledOnly: true)
            .sorted { $0.courseID < $1.courseID }
            .map { SyncTarget(courseID: $0.courseID, localFolder: $0.localFolder) }
    }

    private func synchronize() async throws -> [String: OracleValue] {
        let progress = try await coordinator.synchronize(targets: try await targets(), token: "oracle-token", mode: .manual, networkAccess: .unrestricted) { _ in }
        return [
            "added": .int(progress.added), "updated": .int(progress.updated), "moved": .int(progress.moved),
            "preservedLocal": .int(progress.preservedLocal), "unchanged": .int(progress.unchanged),
            "conflicts": .int(progress.conflicts), "failures": .int(progress.failures),
            "failedCourses": .int(progress.failedCourses),
        ].merging(progress.excludedUpdates.isEmpty ? [:] : ["excludedUpdates": .array(progress.excludedUpdates.map { .string($0.fileName) })]) { first, _ in first }
    }

    private func resolveConflict(_ choice: OracleScenario.Choice) async throws -> [String: OracleValue] {
        let conflicts = try await database.conflicts(rootID: rootID)
        let conflict = try #require(conflicts.first { $0.relativePath.value == choice.path && $0.status == .open })
        let resolver = ConflictResolver(database: database, fileStore: fileStore, gate: gate)
        switch choice.action {
        case "keepLocal":
            try await resolver.keepLocal(id: conflict.id)
            return ["result": .string("keptLocal")]
        case "useRemote":
            switch try await resolver.useRemote(id: conflict.id) {
            case .installedNew: return ["result": .string("installedNew")]
            case .installedReplacing: return ["result": .string("installedReplacing")]
            case .conflict(let record): return ["result": .string("conflict"), "path": .string(record.relativePath.value)]
            }
        default:
            throw OracleError.unknownAction(choice.action)
        }
    }

    private func resolveRemoteChange(_ choice: OracleScenario.Choice) async throws -> [String: OracleValue] {
        let changes = try await database.remoteChanges(rootID: rootID)
        let change = try #require(changes.first { $0.relativePath.value == choice.path })
        guard let action = RemoteChangeAction(rawValue: choice.action) else { throw OracleError.unknownAction(choice.action) }
        let outcome = try await RemoteChangeResolver(database: database, fileStore: fileStore, gate: gate).perform(action, on: change.id, rootID: rootID)
        switch outcome {
        case .done(let path): return ["result": .string("done"), "path": path.map { .string($0.value) } ?? .null]
        default: return ["result": .string("\(outcome)")]
        }
    }

    private var fileActions: LocalFileActions {
        LocalFileActions(rootID: rootID, rootURL: root, database: database, fileStore: fileStore, gate: gate)
    }

    private func perform(_ action: OracleScenario.FileAction) async throws -> [String: OracleValue] {
        let path = try RelativePath(action.path)
        let record = if let name = action.to {
            try await fileActions.rename(path, to: name, expectedIdentity: nil)
        } else {
            try await fileActions.move(path, toFolder: try RelativePath(try #require(action.folder)), expectedIdentity: nil)
        }
        undoStack.append(record)
        return ["result": .string("done"), "path": .string(record.to.value), "tracked": .bool(record.remoteID != nil)]
    }

    private func undoLast() async throws -> [String: OracleValue] {
        let last = undoStack.popLast()
        let record = try #require(last)
        let undone = try await fileActions.undo(record)
        return ["result": .string("done"), "path": .string(undone.to.value)]
    }

    private func trash(_ path: String) async throws -> [String: OracleValue] {
        let record = try await fileActions.moveToTrash(try RelativePath(path), expectedIdentity: nil)
        trashStack.append(record)
        return ["result": .string("done"), "excluded": .bool(record.remoteID != nil), "locallyModified": .bool(record.wasLocallyModified)]
    }

    private func undoTrash() async throws -> [String: OracleValue] {
        let last = trashStack.popLast()
        try await fileActions.undo(try #require(last))
        return ["result": .string("done")]
    }

    private func downloadAgain(_ path: String) async throws -> [String: OracleValue] {
        let item = try #require(try await database.excludedItems(rootID: rootID).first { $0.relativePath.value == path })
        try await fileActions.downloadAgain(remoteID: item.remoteID)
        return ["result": .string("done")]
    }

    private func organizeLayout(_ step: OracleScenario.OrganizeLayout) async throws -> [String: OracleValue] {
        let layout = try #require(CourseLayout(rawValue: step.layout))
        let folder = try #require(try await database.scopeFolder(rootID: rootID, courseID: step.course))
        let contents = try await client.fetchContents(courseID: step.course, token: "oracle-token")
        let organizer = CourseLayoutOrganizer(rootID: rootID, database: database, fileStore: fileStore, gate: gate, apiClient: client)
        let preview = try await organizer.preview(courseID: step.course, courseFolder: folder, to: layout, contents: contents, moveEditedFiles: step.moveEdited ?? true)
        try await organizer.apply(preview, courseFolder: folder, token: "oracle-token")
        return ["result": .string("applied"), "files": .int(preview.files.count), "tracked": .int(preview.trackedCount),
                "waiting": .int(preview.waitingForAChoice.count), "keptEdited": .int(preview.keptEdited.count), "datesDoNotSeparateWeeks": .bool(preview.datesDoNotSeparateWeeks)]
    }

    /// A week folder's name ends in the app's language (sync-behavior §5.1), which differs between machines:
    /// the oracle keeps only its date.
    private static func neutral(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).map { component -> String in
            let text = String(component)
            guard text.count > 13, text.prefix(10).allSatisfy({ $0.isNumber || $0 == "-" }), text.dropFirst(10).hasPrefix(" · ") else { return text }
            return String(text.prefix(10)) + " · week"
        }.joined(separator: "/")
    }

    private func organize(_ organize: OracleScenario.Organize) async throws -> [String: OracleValue] {
        let migrator = ModulePathMigrator(rootID: rootID, database: database, fileStore: fileStore, gate: gate, apiClient: client)
        let folder = try #require(try await database.scopeFolder(rootID: rootID, courseID: organize.course))
        let contents = try await client.fetchContents(courseID: organize.course, token: "oracle-token")
        let preview = try await migrator.preview(courseID: organize.course, moduleID: organize.module, courseFolder: folder, action: organize.folder == nil ? .remove : .set, folder: organize.folder, contents: contents)
        try await migrator.apply(preview, courseFolder: folder, token: "oracle-token")
        return ["result": .string("applied"), "files": .int(preview.files.count)]
    }

    private func state() async throws -> OracleValue {
        var tree: [String: OracleValue] = [:]
        let fm = FileManager.default
        func walk(_ directory: URL, _ prefix: String) throws {
            for name in try fm.contentsOfDirectory(atPath: directory.path) {
                let path = prefix.isEmpty ? name : "\(prefix)/\(name)"
                if path == ".beepbar" { continue }
                let item = directory.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                _ = fm.fileExists(atPath: item.path, isDirectory: &isDirectory)
                if isDirectory.boolValue {
                    tree[Self.neutral(path) + "/"] = .string("")
                    try walk(item, path)
                } else {
                    tree[Self.neutral(path)] = .string(String(decoding: try Data(contentsOf: item), as: UTF8.self))
                }
            }
        }
        try walk(root, "")

        let baselines: [OracleValue] = try await database.baselines(rootID: rootID).values
            .sorted { $0.remoteID < $1.remoteID }
            .map { baseline in
                var fields: [String: OracleValue] = ["remoteID": .string(baseline.remoteID), "path": .string(Self.neutral(baseline.relativePath.value)), "contents": .string(label(baseline.sha256)), "revision": .string(revisionLabel(baseline.remoteRevision))]
                // Only when set, so references from before the wave 5 rules stay valid.
                if let placement = baseline.userPlacement { fields["userPlacement"] = .string(placement.rawValue) }
                return .object(fields)
            }
        var conflicts: [(key: String, value: OracleValue)] = []
        for conflict in try await database.conflicts(rootID: rootID) {
            let stored = try await fileStore.conflictArtifact(at: conflict.incomingPath, checksCancellation: false) != nil
            let local = label(conflict.localSHA256), remote = label(conflict.remoteSHA256)
            conflicts.append(("\(conflict.relativePath.value)|\(conflict.status.rawValue)|\(remote)", .object([
                "path": .string(conflict.relativePath.value), "local": .string(local), "remote": .string(remote),
                "status": .string(conflict.status.rawValue), "incomingStored": .bool(stored),
            ])))
        }
        let changes: [OracleValue] = try await database.remoteChanges(rootID: rootID)
            .sorted { ($0.relativePath.value, $0.kind.rawValue) < ($1.relativePath.value, $1.kind.rawValue) }
            .map { .object(["kind": .string($0.kind.rawValue), "path": .string($0.relativePath.value), "target": $0.targetPath.map { .string($0.value) } ?? .null, "locallyModified": .bool($0.isLocallyModified)]) }
        let scopes = try await database.scopes(rootID: rootID)
        let overrides = try await database.modulePathOverrides(rootID: rootID)
        let trash = try fm.contentsOfDirectory(at: trashDirectory, includingPropertiesForKeys: nil)
            .map { String(decoding: (try? Data(contentsOf: $0)) ?? Data(), as: UTF8.self) }
            .sorted()
        return .object([
            "tree": .object(tree),
            "baselines": .array(baselines),
            "conflicts": .array(conflicts.sorted { $0.key < $1.key }.map(\.value)),
            "remoteChanges": .array(changes),
            "courseFolders": .object(Dictionary(uniqueKeysWithValues: scopes.map { ("\($0.courseID)", .string($0.localFolder)) })),
            "moduleFolders": .array(overrides.map { "\($0.courseID)/\($0.moduleID) -> \($0.localFolder)" }.sorted().map { .string($0) }),
            // Rows a crash would leave for recovery; all zero after a completed step.
            "journals": .object([
                "pendingOperations": .int(try await database.pendingOperations(rootID: rootID).count),
                "pendingRemoteMoves": .int(try await database.pendingRemoteMoves(rootID: rootID).count),
                "pendingModuleMoves": .int(try await database.pendingModuleMoves(rootID: rootID).count),
                "pendingScopeMoves": .int(try await database.pendingScopeMoves(rootID: rootID).count),
            ].merging(try await database.pendingLocalMoves(rootID: rootID).isEmpty ? [:] : ["pendingLocalMoves": .int(try await database.pendingLocalMoves(rootID: rootID).count)]) { first, _ in first }),
            "trash": .array(trash.map { .string($0) }),
        ].merging(try await excludedState()) { first, _ in first })
    }

    /// Files moved to the Trash from BeepBar, only when there are any, so references from
    /// before the wave 5 rules stay valid.
    private func excludedState() async throws -> [String: OracleValue] {
        var extra: [String: OracleValue] = [:]
        let layouts = try await database.scopes(rootID: rootID).filter { $0.layout != .webeep }
        if !layouts.isEmpty { extra["layouts"] = .object(Dictionary(uniqueKeysWithValues: layouts.map { ("\($0.courseID)", .string($0.layout.rawValue)) })) }
        let weeks = try await database.weekStarts(rootID: rootID)
        if !weeks.isEmpty { extra["weeks"] = .object(weeks.mapValues { .string($0) }) }
        // Include pending layout plans without UUIDs or inode numbers, which differ by run.
        let layoutJournals = try await database.pendingLayoutMoves(rootID: rootID)
        if !layoutJournals.isEmpty {
            extra["layoutJournals"] = .array(layoutJournals.map { move in
                .object(["course": .int(Int(move.courseID)), "layout": .string(move.layout.rawValue),
                         "files": .array(move.files.map { file in
                             .object(["remoteID": .string(file.remoteID), "from": .string(Self.neutral(file.oldPath.value)),
                                      "to": .string(Self.neutral(file.newPath.value)), "week": .string(file.weekStart ?? ""),
                                      "requiresUnchangedContents": .bool(file.requiresUnchangedContents)])
                         })])
            })
        }
        let items = try await database.excludedItems(rootID: rootID)
        guard !items.isEmpty else { return extra }
        return extra.merging(["excluded": .array(items.sorted { $0.relativePath.value < $1.relativePath.value }.map { item in
            .object(["path": .string(Self.neutral(item.relativePath.value)), "phase": .string(item.phase.rawValue), "locallyModified": .bool(item.isLocallyModified),
                     "updatedOnMoodle": .bool(item.isUpdatedOnMoodle), "notified": .bool(item.notifiedRevision != nil)])
        })]) { first, _ in first }
    }
}

private enum OracleError: Error { case unknownAction(String) }

// MARK: - Synthetic Moodle

private final class OracleUpstream: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [OracleScenario.RemoteFile] = []
    private var refused: Set<Int64> = []

    func set(_ files: [OracleScenario.RemoteFile]) { lock.withLock { self.files = files; refused = [] } }
    func refuse(_ courses: Set<Int64>) { lock.withLock { refused = courses } }

    /// A deterministic 40-hex stand-in for Moodle's SHA-1 content hash.
    static func contentHash(_ text: String) -> String {
        var parts: [String] = []
        for seed in [UInt64(0xcbf29ce484222325), 0x84222325cbf29ce4, 0x1f2e3d4c5b6a7988] {
            var hash = seed
            for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
            parts.append(String(hash, radix: 16).leftPadded(to: 16))
        }
        return String(parts.joined().prefix(40))
    }

    private static func revision(_ file: OracleScenario.RemoteFile) -> String? {
        file.hashed == false ? nil : contentHash(file.contents)
    }

    func response(for request: URLRequest) -> (HTTPURLResponse, Data) {
        lock.withLock {
            let url = request.url!
            let json = ["Content-Type": "application/json"]
            if request.httpMethod == "POST" {
                let body = String(decoding: request.httpBody ?? Self.read(request.httpBodyStream), as: UTF8.self)
                let function = Self.formValue("wsfunction", body: body)
                if function == "core_webservice_get_site_info" {
                    let info = #"{"userid":7,"siteurl":"https://oracle.beepbar.test","functions":[{"name":"core_enrol_get_users_courses"},{"name":"core_course_get_contents"}]}"#
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: json)!, Data(info.utf8))
                }
                let course = Int64(Self.formValue("courseid", body: body) ?? "") ?? 0
                if refused.contains(course) {
                    let refusal = #"{"exception":"moodle_exception","errorcode":"requireloginerror","message":"Refused."}"#
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: json)!, Data(refusal.utf8))
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: json)!, contents(course: course))
            }
            let parts = url.path.split(separator: "/")
            guard parts.count >= 4, let course = Int64(parts[2]), let index = Int(parts[3].split(separator: ".")[0]),
                  let file = files.first(where: { $0.course == course && $0.file == index }) else {
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: ["Content-Length": "0"])!, Data())
            }
            let data = Data(file.contents.utf8)
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "\(data.count)"])!, data)
        }
    }

    private func contents(course: Int64) -> Data {
        let listed = files.filter { $0.course == course }
        var sectionOrder: [String] = []
        var modules: [String: [Int64]] = [:]
        for file in listed {
            if !sectionOrder.contains(file.section) { sectionOrder.append(file.section) }
            if modules[file.section, default: []].contains(file.module) == false { modules[file.section, default: []].append(file.module) }
        }
        let sections: [[String: Any]] = sectionOrder.enumerated().map { index, name in
            let entries: [[String: Any]] = (modules[name] ?? []).map { module in
                let moduleFiles = listed.filter { $0.section == name && $0.module == module }
                return [
                    "id": module, "name": moduleFiles[0].moduleName, "modname": moduleFiles[0].modname ?? "folder",
                    "contents": moduleFiles.map { file -> [String: Any] in
                        var entry: [String: Any] = [
                            "type": "file", "filename": file.filename, "filepath": "/", "filesize": file.contents.utf8.count,
                            "timemodified": file.timemodified ?? 1,
                            "fileurl": "https://oracle.beepbar.test/webservice/pluginfile.php/\(course)/\(file.file).bin",
                        ]
                        if let created = file.created, let day = ISO8601DateFormatter().date(from: created + "T12:00:00Z") { entry["timecreated"] = day.timeIntervalSince1970 }
                        if let revision = Self.revision(file) { entry["contenthash"] = revision }
                        return entry
                    },
                ]
            }
            return ["id": course * 1_000 + Int64(index + 1), "name": name, "modules": entries]
        }
        return try! JSONSerialization.data(withJSONObject: sections)
    }

    private static func formValue(_ name: String, body: String) -> String? {
        body.split(separator: "&").first { $0.hasPrefix("\(name)=") }.flatMap { String($0.dropFirst(name.count + 1)).removingPercentEncoding }
    }

    private static func read(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result
    }
}

private final class OracleProtocol: FixtureHTTPProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var upstream: OracleUpstream!

    override func startLoading() {
        let (response, data) = Self.upstream.response(for: request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

private extension String {
    func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}
