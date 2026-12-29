import Foundation

/// Shared recognition before sync planning and Organize: Finder choices must already be in
/// the baselines before either operation computes a destination (#364). Caller holds the root gate.
enum LocalMoveRecognition {
    /// Keeps the recorded identity of every tracked file of this run's courses current and
    /// recognizes the ones the user renamed or moved in Finder or Explorer (sync-behavior §2.1, see
    /// `LocalMoveDetector`). Returns the baselines and module folders to plan with, and which
    /// tracked paths hold a regular file.
    ///
    /// Cost: one `fstatat` per tracked file, the same lookup reconciliation needed anyway (it
    /// reuses the answer); identities are written only when one changed (after a download or an
    /// app's safe save), so a run with nothing new writes nothing. A course folder is listed only
    /// when one of its tracked files that Moodle still lists is missing, and a file is hashed
    /// only for a baseline from an older version without identity, and only when it has the
    /// expected size.
    static func follow(rootID: UUID, database: SyncDatabase, fileStore: FileStore, fetched: [(Int, [RemoteFileCandidate])], targets: [SyncTarget], baselines: [String: Baseline], overrides: [Int64: [Int64: ModulePathOverride]], unsettled: Set<String>, reservedPaths: Set<String>, rejectedContentCandidates: RejectedContentCandidates = .shared) async throws -> (baselines: [String: Baseline], overrides: [Int64: [Int64: ModulePathOverride]], checkedPaths: [RelativePath: Bool]) {
        let folders = Set(targets.map { PathKey.of($0.localFolder) })
        let remoteByID = Dictionary(fetched.flatMap { $0.1 }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let inScope = baselines.values.filter { folders.contains(PathKey.of($0.relativePath.components[0])) }
        guard !inScope.isEmpty else { return (baselines, overrides, [:]) }
        let present = try await fileStore.regularFileIdentities(inScope.map(\.relativePath))
        var checked: [RelativePath: Bool] = [:]
        for baseline in inScope { checked[baseline.relativePath] = present[baseline.relativePath] != nil }
        let recorded = try await database.localIdentities(rootID: rootID)
        var refreshed: [String: (path: RelativePath, identity: DirectoryIdentity)] = [:]
        for baseline in inScope {
            guard let identity = present[baseline.relativePath] else { continue }
            if let known = recorded[baseline.remoteID], known.path == baseline.relativePath, known.identity == identity { continue }
            refreshed[baseline.remoteID] = (baseline.relativePath, identity)
        }
        try await database.recordLocalIdentities(rootID: rootID, refreshed)

        var missing: [Baseline] = []
        for baseline in inScope where present[baseline.relativePath] == nil && remoteByID[baseline.remoteID] != nil && !unsettled.contains(baseline.remoteID) {
            // A folder (or anything but a regular file) now at a tracked file's place: the file
            // is skipped there (sync-behavior §2.2), and is not looked for elsewhere. Otherwise it
            // stays missing at every sync and every sync would list its course folder
            // (principle 3, review of #362). One `fstatat`, only for a file already missing.
            if (try? await fileStore.destinationIsOccupied(baseline.relativePath)) == true { continue }
            missing.append(baseline)
        }
        guard !missing.isEmpty else { return (baselines, overrides, checked) }
        // Paths BeepBar already accounts for: a tracked file there, an open conflict, an
        // unfinished download. None of them can be a file the user moved.
        var claimed = reservedPaths
        for baseline in baselines.values where present[baseline.relativePath] != nil || !folders.contains(PathKey.of(baseline.relativePath.components[0])) {
            claimed.insert(baseline.relativePath.comparisonKey)
        }
        var found: [(missing: LocalMoveDetector.Missing, entry: LocalFileEntry)] = []
        var goneFolders: Set<String> = []
        for (_, group) in Dictionary(grouping: missing, by: { PathKey.of($0.relativePath.components[0]) }).sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            guard let folder = try? RelativePath(group[0].relativePath.components[0]) else { continue }
            let untracked = try await fileStore.regularFiles(under: folder).filter { !claimed.contains($0.path.comparisonKey) }
            guard !untracked.isEmpty else { continue }
            let described = group.map { LocalMoveDetector.Missing(baseline: $0, identity: recorded[$0.remoteID]?.identity, remote: remoteByID[$0.remoteID]) }
            var matches = LocalMoveDetector.matchByIdentity(described, untracked: untracked)
            var used = Set(matches.values.map(\.path))
            for file in described where matches[file.baseline.remoteID] == nil {
                // An older baseline: exactly one untracked file with exactly the downloaded contents.
                var equal: [LocalFileEntry] = []
                for candidate in LocalMoveDetector.contentCandidates(for: file, untracked: untracked) where !used.contains(candidate.path) {
                    let rejection = RejectedContentCandidate(rootID: rootID, baseline: file.baseline, entry: candidate)
                    if let rejection, rejectedContentCandidates.contains(rejection) { continue }
                    guard case .present(let snapshot)? = try? await fileStore.snapshotRegularFile(candidate.path),
                          snapshot.device == candidate.identity.device, snapshot.inode == candidate.identity.inode else { continue }
                    guard snapshot.sha256 == file.baseline.sha256 else {
                        if let rejection { rejectedContentCandidates.insert(rejection) }
                        continue
                    }
                    equal.append(candidate)
                }
                if equal.count == 1 { matches[file.baseline.remoteID] = equal[0]; used.insert(equal[0].path) }
            }
            for file in described {
                guard let entry = matches[file.baseline.remoteID] else { continue }
                // A file BeepBar cannot read is never taken as a match (permissions, an evicted
                // cloud file): the next sync tries again.
                guard case .regular? = try? await fileStore.openableFileState(entry.path) else { continue }
                found.append((file, entry))
                // Check the week directory itself, including nested Moodle-folder files.
                let components = file.baseline.relativePath.components
                if components.count >= 3, let weekPath = try? RelativePath(components.prefix(2).joined(separator: "/")),
                   (try? await fileStore.destinationIsOccupied(weekPath)) == false {
                    goneFolders.insert(weekPath.comparisonKey)
                }
                let oldFolder = components.dropLast()
                if let path = try? RelativePath(oldFolder.joined(separator: "/")), (try? await fileStore.destinationIsOccupied(path)) == false {
                    goneFolders.insert(PathKey.of(path.value))
                }
            }
        }
        guard !found.isEmpty else { return (baselines, overrides, checked) }
        // In «Per settimana» module folders do not apply; a renamed week folder does (sync-behavior §5.1).
        let weekCourses = Set(try await database.scopes(rootID: rootID).filter { $0.layout == .week }.map(\.courseID))
        var moduleBaselines: [Int64: [Int64: Set<String>]] = [:]
        for baseline in baselines.values {
            guard let course = baseline.courseID, let module = baseline.moduleID, !weekCourses.contains(course) else { continue }
            moduleBaselines[course, default: [:]][module, default: []].insert(baseline.remoteID)
        }
        let currentPaths = Dictionary(found.map { ($0.missing.baseline.remoteID, $0.entry.path) }, uniquingKeysWith: { first, _ in first })
        let usedFolders = LocalMoveDetector.moduleFolderUse(baselines: baselines, currentPaths: currentPaths, overrides: overrides)
        var decided = LocalMoveDetector.classify(found, moduleBaselines: moduleBaselines, goneFolders: goneFolders, usedFolders: usedFolders)
        var weekRenames: [(courseID: Int64, weekStart: String, name: String)] = []
        for courseID in weekCourses.sorted() {
            let folders = try await database.weekFolders(rootID: rootID, courseID: courseID)
            for rename in LocalMoveDetector.weekFolderRenames(found, courseID: courseID, weekFolders: folders, baselines: baselines, goneFolders: goneFolders) {
                weekRenames.append((courseID, rename.weekStart, rename.name))
                // The files are where the rules put them under the week's new name.
                decided.moves = decided.moves.map { move in
                    guard rename.remoteIDs.contains(move.remoteID), let baseline = baselines[move.remoteID] else { return move }
                    return DetectedLocalMove(remoteID: move.remoteID, from: move.from, to: move.to, identity: move.identity, userPlacement: baseline.userPlacement)
                }
            }
        }
        try await database.commitDetectedMoves(rootID: rootID, decided.moves, moduleFolders: decided.moduleFolders, weekFolders: weekRenames)
        var updated = baselines
        for move in decided.moves {
            guard let baseline = updated[move.remoteID], baseline.relativePath == move.from else { continue }
            updated[move.remoteID] = baseline.moved(to: move.to, userPlacement: move.userPlacement)
            checked[move.to] = true
        }
        var updatedOverrides = overrides
        for change in decided.moduleFolders {
            let lastKnown = overrides[change.courseID]?[change.moduleID]?.lastKnownName ?? change.moduleName
            updatedOverrides[change.courseID, default: [:]][change.moduleID] = ModulePathOverride(rootID: rootID, courseID: change.courseID, moduleID: change.moduleID, localFolder: change.folder, lastKnownName: lastKnown)
        }
        return (updated, updatedOverrides, checked)
    }

}
