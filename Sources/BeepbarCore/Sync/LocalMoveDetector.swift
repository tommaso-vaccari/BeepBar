import Foundation

/// An untracked file hashed for a baseline from an older version and found to hold other
/// contents (`RejectedContentCandidates`): the root, the baseline (its id and contents) and the
/// file as listed (place, identity, size, timestamps). Any change to either makes a new key, so
/// the file is compared again.
struct RejectedContentCandidate: Hashable, Sendable {
    let rootID: UUID
    let remoteID: String
    let baselineSHA256: String
    let path: RelativePath
    let identity: DirectoryIdentity
    let size: Int64
    let modified: Int64
    let changed: Int64

    /// `nil` when the listing has no timestamps (the volume does not keep them): without them an edit that keeps the
    /// size could not be told apart, so nothing is remembered.
    init?(rootID: UUID, baseline: Baseline, entry: LocalFileEntry) {
        guard let modified = entry.modified, let changed = entry.changed else { return nil }
        self.rootID = rootID
        remoteID = baseline.remoteID
        baselineSHA256 = baseline.sha256
        path = entry.path
        identity = entry.identity
        size = entry.size
        self.modified = modified
        self.changed = changed
    }
}

/// Untracked files already hashed while looking for a tracked file from an older version (no
/// recorded identity) and found to hold other contents, each with the state it had when listed.
/// While a file keeps that state it is not hashed again for that baseline: a tracked file that
/// stays missing (its download keeps failing) would otherwise re-read every same-size file of
/// its course folder at every sync (principle 3, review of #362). A file whose state changes,
/// or a baseline whose contents change, is compared again, so a file renamed later is still
/// recognized. Only files whose listing carries timestamps are remembered.
///
/// In memory for the process, keyed by root (the app creates a `SyncCoordinator` per run), and
/// bounded: past `limit` entries it starts over, which costs one more comparison per file. A
/// restart compares once more. It records only that some contents differ from a baseline's
/// contents, a fact that holds for any account.
final class RejectedContentCandidates: @unchecked Sendable {
    static let shared = RejectedContentCandidates()

    private let lock = NSLock()
    private var entries: Set<RejectedContentCandidate> = []
    private let limit: Int

    init(limit: Int = 10_000) { self.limit = limit }

    func contains(_ candidate: RejectedContentCandidate) -> Bool { lock.withLock { entries.contains(candidate) } }

    func insert(_ candidate: RejectedContentCandidate) {
        lock.withLock {
            if entries.count >= limit { entries.removeAll() }
            entries.insert(candidate)
        }
    }
}

/// Recognizes tracked files the user renamed or moved in Finder or Explorer (sync-behavior §2.1),
/// so they keep being synced instead of being downloaded again.
///
/// What it promises:
/// - A course folder is read only when a tracked file of that course is missing from its place
///   (a sync with nothing missing reads nothing more than before), and only that course folder
///   is searched (decision D1): a file moved to another course or out of the BeepBar folder is
///   not recognized and is downloaded again, as before.
/// - A file is recognized by its file identity (device and inode; volume serial and file ID on
///   NTFS), which a rename or move within the disk keeps and a copy or a save that writes a new
///   file does not. Only a file BeepBar does not already track can be a match, only one file can
///   carry a given identity, and a file BeepBar cannot read is never taken.
///   Accepted limit: the identity includes the device number, which macOS may change when a
///   volume is mounted again (external, network or disk-image volumes). A file renamed before
///   such a remount is then not recognized and is downloaded again at its place; the renamed
///   copy stays, untracked. Nothing is lost, and matching on the inode alone could take a
///   file of another volume for it (sync-behavior §2.1).
/// - A file tracked by an older version, whose identity was never recorded, is recognized only
///   by contents: exactly one untracked file of the course folder with the expected size and
///   exactly the contents downloaded last time.
/// - Nothing on disk changes: only baselines move, so the file's contents and the user's edits
///   are compared as always afterwards (three-way rule unchanged).
///
/// A recognized move never overwrites or deletes anything: the worst a wrong match can do is
/// keep a file the user owns tracked in place of a download, and the three-way rule then keeps
/// every edit, opening a conflict if Moodle changes the file.
enum LocalMoveDetector {
    /// A tracked file missing from its place, and what can identify it.
    struct Missing: Sendable, Equatable {
        let baseline: Baseline
        /// The identity recorded for it, if any.
        let identity: DirectoryIdentity?
        /// Moodle's current description of the file, when Moodle still lists it.
        let remote: RemoteFileCandidate?
    }

    /// Matches each missing file with an untracked file by identity. Returns the matches by
    /// remote id; a missing file without a recorded identity is left to `contentCandidates`.
    static func matchByIdentity(_ missing: [Missing], untracked: [LocalFileEntry]) -> [String: LocalFileEntry] {
        let byIdentity = Dictionary(grouping: untracked, by: \.identity)
        var matches: [String: LocalFileEntry] = [:]
        var used: Set<DirectoryIdentity> = []
        for file in missing.sorted(by: { $0.baseline.remoteID < $1.baseline.remoteID }) {
            guard let identity = file.identity, let candidates = byIdentity[identity], candidates.count == 1,
                  used.insert(identity).inserted else { continue }
            matches[file.baseline.remoteID] = candidates[0]
        }
        return matches
    }

    /// Untracked files that could hold the downloaded contents of a file tracked by an older
    /// version: same size as Moodle reports for the revision that was downloaded. Empty when the
    /// size is not known (Moodle no longer lists the file, or it changed since the download):
    /// hashing every file of a course folder to find one is not proportional to the work.
    static func contentCandidates(for file: Missing, untracked: [LocalFileEntry]) -> [LocalFileEntry] {
        guard file.identity == nil, let remote = file.remote, remote.observedRevision == file.baseline.remoteRevision, remote.size > 0 else { return [] }
        return untracked.filter { $0.size == remote.size }
    }

    /// Decides what each recognized move means for the baseline:
    /// - when every tracked file of a Moodle module was found in the same new folder, exactly where
    ///   the course's rules would put it with that folder as the module's folder, and the folder
    ///   they came from no longer exists, the user renamed a module or section folder: the folder
    ///   becomes the module's folder (decision D3) and the files keep following the rules;
    /// - otherwise each file is *your name* or *your place* (`UserPlacement.after`).
    ///
    /// `goneFolders` holds the old folders (comparison keys) that no longer exist on disk. A
    /// single file moved out of a folder that still exists is a choice about that file, not a
    /// renamed folder, so it becomes *your place* rather than a module folder.
    ///
    /// `usedFolders[course]` holds, per comparison key of a folder relative to the course
    /// folder, the modules with a tracked file in it or below it, or whose folder it is
    /// (`moduleFolderUse`). A folder another module already uses is not new: a module's only file
    /// moved into another module's folder is *your place*, never a reason to send that module's
    /// future files there too (review of #362).
    static func classify(_ found: [(missing: Missing, entry: LocalFileEntry)], moduleBaselines: [Int64: [Int64: Set<String>]], goneFolders: Set<String>, usedFolders: [Int64: [String: Set<Int64>]] = [:]) -> (moves: [DetectedLocalMove], moduleFolders: [ModuleFolderChange]) {
        var moves: [DetectedLocalMove] = []
        var moduleFolders: [ModuleFolderChange] = []
        var byModule: [Int64: [Int64: [(missing: Missing, entry: LocalFileEntry)]]] = [:]
        for item in found {
            if let course = item.missing.baseline.courseID, let module = item.missing.baseline.moduleID, item.missing.remote != nil {
                byModule[course, default: [:]][module, default: []].append(item)
            }
        }
        var asModule: Set<String> = []
        for (courseID, modules) in byModule {
            for (moduleID, items) in modules {
                guard Set(items.map(\.missing.baseline.remoteID)) == moduleBaselines[courseID]?[moduleID],
                      let folder = impliedModuleFolder(items, goneFolders: goneFolders),
                      (usedFolders[courseID]?[PathKey.of(folder)] ?? []).subtracting([moduleID]).isEmpty else { continue }
                moduleFolders.append(ModuleFolderChange(courseID: courseID, moduleID: moduleID, folder: folder, moduleName: items[0].missing.remote!.moduleName))
                for item in items {
                    asModule.insert(item.missing.baseline.remoteID)
                    // The file is where the rules put it, so it keeps what it had (nil, or a name).
                    moves.append(DetectedLocalMove(remoteID: item.missing.baseline.remoteID, from: item.missing.baseline.relativePath, to: item.entry.path, identity: item.entry.identity, userPlacement: item.missing.baseline.userPlacement == .placed ? nil : item.missing.baseline.userPlacement))
                }
            }
        }
        for item in found where !asModule.contains(item.missing.baseline.remoteID) {
            let baseline = item.missing.baseline
            moves.append(DetectedLocalMove(remoteID: baseline.remoteID, from: baseline.relativePath, to: item.entry.path, identity: item.entry.identity, userPlacement: UserPlacement.after(moving: baseline.relativePath, to: item.entry.path, current: baseline.userPlacement)))
        }
        return (moves.sorted { $0.remoteID < $1.remoteID }, moduleFolders.sorted { ($0.courseID, $0.moduleID) < ($1.courseID, $1.moduleID) })
    }

    /// Week folders of a course organized «Per settimana» that the user renamed in Finder or
    /// Explorer (sync-behavior §5.1): every tracked file under the old name was found at the same
    /// place under one new name directly in the course folder. The
    /// week is found by its week, so it keeps its files and gets the new name.
    static func weekFolderRenames(_ found: [(missing: Missing, entry: LocalFileEntry)], courseID: Int64, weekFolders: [String: String], baselines: [String: Baseline], goneFolders: Set<String>) -> [(weekStart: String, name: String, remoteIDs: Set<String>)] {
        let weekByName = Dictionary(weekFolders.map { (PathKey.of($0.value), $0.key) }, uniquingKeysWith: { first, _ in first })
        var byFolder: [String: [(missing: Missing, entry: LocalFileEntry)]] = [:]
        for item in found where item.missing.baseline.courseID == courseID && item.missing.baseline.userPlacement != .placed {
            let old = item.missing.baseline.relativePath.components
            guard old.count >= 3, weekByName[PathKey.of(old[1])] != nil else { continue }
            byFolder[PathKey.of(old[1]), default: []].append(item)
        }
        var renames: [(weekStart: String, name: String, remoteIDs: Set<String>)] = []
        for (oldKey, items) in byFolder.sorted(by: { $0.key < $1.key }) {
            // All tracked files moving is insufficient: the old directory must have gone.
            // Otherwise this is the user's place, including a week with just one resource.
            guard let week = weekByName[oldKey], let first = items.first,
                  goneFolders.contains(PathKey.of(first.missing.baseline.relativePath.components.prefix(2).joined(separator: "/"))) else { continue }
            let inFolder = Set(baselines.values.filter { $0.courseID == courseID && $0.relativePath.components.count >= 3 && PathKey.of($0.relativePath.components[1]) == oldKey }.map(\.remoteID))
            guard Set(items.map(\.missing.baseline.remoteID)) == inFolder else { continue }
            var newName: String?
            var consistent = true
            for item in items {
                let old = item.missing.baseline.relativePath.components
                let new = item.entry.path.components
                guard new.count == old.count, PathKey.of(new[0]) == PathKey.of(old[0]),
                      zip(new.dropFirst(2), old.dropFirst(2)).allSatisfy({ PathKey.of($0) == PathKey.of($1) }),
                      newName == nil || newName == new[1] else { consistent = false; break }
                newName = new[1]
            }
            guard consistent, let newName, PathKey.of(newName) != oldKey, weekByName[PathKey.of(newName)] == nil else { continue }
            renames.append((week, newName, inFolder))
        }
        return renames
    }

    /// The folders (comparison keys, relative to the course folder) each module of each course
    /// uses, for `classify`: every folder holding a tracked file of the module, or one of its
    /// ancestors, at the place the file is now (`currentPaths`, after the moves found this run),
    /// and the module's own folder when it has one (`overrides`).
    static func moduleFolderUse(baselines: [String: Baseline], currentPaths: [String: RelativePath], overrides: [Int64: [Int64: ModulePathOverride]]) -> [Int64: [String: Set<Int64>]] {
        var used: [Int64: [String: Set<Int64>]] = [:]
        for baseline in baselines.values {
            guard let course = baseline.courseID, let module = baseline.moduleID else { continue }
            let folders = (currentPaths[baseline.remoteID] ?? baseline.relativePath).components.dropFirst().dropLast()
            var prefix: [String] = []
            for component in folders {
                prefix.append(component)
                used[course, default: [:]][PathKey.of(prefix.joined(separator: "/")), default: []].insert(module)
            }
        }
        for (course, modules) in overrides {
            for (module, override) in modules { used[course, default: [:]][PathKey.of(override.localFolder), default: []].insert(module) }
        }
        return used
    }

    /// The module folder (relative to the course folder) under which the rules put every file at
    /// the place it was found, if there is one, it is new, and the old folders are all gone.
    private static func impliedModuleFolder(_ items: [(missing: Missing, entry: LocalFileEntry)], goneFolders: Set<String>) -> String? {
        var folder: String?
        for item in items {
            guard let remote = item.missing.remote, item.missing.baseline.userPlacement == nil else { return nil }
            let course = item.entry.path.components[0]
            // The part of the path the rules derive from the file itself, below the module folder.
            guard let probes = try? LocalPathPolicy.destinations(courseFolder: course, file: remote, moduleFolderOverride: "_"),
                  probes[0].components.count >= 3 else { return nil }
            let found = item.entry.path.components
            guard let tail = probes.map({ Array($0.components.dropFirst(2)) }).first(where: { found.count > $0.count + 1 && Array(found.suffix($0.count)) == $0 }) else { return nil }
            let candidate = found.dropFirst().dropLast(tail.count).joined(separator: "/")
            guard let valid = try? LocalPathPolicy.moduleFolder(candidate).value, valid == candidate,
                  (try? LocalPathPolicy.destinations(courseFolder: course, file: remote, moduleFolderOverride: candidate))?.contains(item.entry.path) == true else { return nil }
            if let folder, folder != candidate { return nil }
            folder = candidate
            let oldFolder = item.missing.baseline.relativePath.components.dropLast().joined(separator: "/")
            guard goneFolders.contains(PathKey.of(oldFolder)) else { return nil }
            guard item.missing.baseline.relativePath.components.dropLast().map(PathKey.of) != found.dropLast().map(PathKey.of) else { return nil }
        }
        return folder
    }
}
