import Foundation

public enum KeepBothOutcome: Sendable, Equatable {
    /// Both versions are on disk and the conflict is resolved. `copies` are Moodle's versions saved
    /// next to the user's file, oldest first; empty when the file already had those contents.
    case kept(copies: [RelativePath])
    /// The user's file is missing or no longer has the contents the caller read. No conflict was
    /// closed; the copies already next to it, `copies`, stay.
    case localChanged(copies: [RelativePath] = [])
    /// A copy stopped being Moodle's version before the choice was saved. No conflict was closed;
    /// `copies` are the ones that still hold their version.
    case copyChanged(copies: [RelativePath] = [])
    /// No open conflict with this id in this folder: already resolved, or never there.
    case notOpen
    /// A download of this file is unfinished: recovery has to settle it first.
    case unfinished
    /// The folder is not recorded as belonging to this account.
    case notOwned
}

/// A point between two steps of keep-both, where a crash or another program can come in.
enum KeepBothStep: Sendable, Equatable, CaseIterable {
    /// A version of Moodle's is copied to staging; its visible copy is not there yet.
    case staged
    /// A copy is next to the user's file; every conflict is still open.
    case copied
    /// Every conflict is resolved; their hidden artifacts are still there.
    case resolved
}

public actor ConflictResolver {
    private let database: SyncDatabase
    private let fileStore: FileStore
    private let gate: RootOperationGate
    /// Tests throw or edit files from it. Always `nil` in the app.
    private let interruption: (@Sendable (KeepBothStep) throws -> Void)?

    public init(database: SyncDatabase, fileStore: FileStore, gate: RootOperationGate) {
        self.init(database: database, fileStore: fileStore, gate: gate, interruption: nil)
    }

    init(database: SyncDatabase, fileStore: FileStore, gate: RootOperationGate, interruption: (@Sendable (KeepBothStep) throws -> Void)?) {
        self.database = database
        self.fileStore = fileStore
        self.gate = gate
        self.interruption = interruption
    }

    /// Resolves a conflict without choosing a side: the user's file is never written, Moodle's
    /// version is saved next to it under the first free number, and the revision is accepted as
    /// `keepLocal` accepts it. The copy is an ordinary file of the user's, not a tracked one.
    ///
    /// `expectedLocalSHA256` is the user's file as the caller read it when it decided to do this.
    ///
    /// Every open conflict of the same file is settled with it, each version keeping its own
    /// copy, and the newest revision is accepted: accepting an older one after a newer one would
    /// make the next sync download the newer one again.
    ///
    /// There is no journal row. All copies are made first, then the user's file and every copy
    /// are checked again, then one database transaction closes all the conflicts, so they are
    /// all open or all closed. A crash before it leaves copies with the conflicts still open,
    /// and only another call for the same file finishes: it finds them by their contents.
    public func keepBoth(id: UUID, rootID: UUID, owner: SyncRootOwner, expectedLocalSHA256: String) async throws -> KeepBothOutcome {
        try await gate.withLease(.resolving(id), waitingForMaterialsListing: true) {
            try await self.performKeepBoth(id: id, rootID: rootID, owner: owner, expectedLocalSHA256: expectedLocalSHA256)
        }
    }

    /// What `keepBoth` would answer now, with the names its copies would take. Writes nothing,
    /// not even the recovery of an interrupted rename.
    public func previewKeepBoth(id: UUID, rootID: UUID, owner: SyncRootOwner, expectedLocalSHA256: String) async throws -> KeepBothOutcome {
        // No lease: nothing is written, and a sync starting now must not find the folder busy.
        // The answer is advisory anyway, since the folder can change before the real call.
        try await planKeepBoth(id: id, rootID: rootID, owner: owner, expectedLocalSHA256: expectedLocalSHA256)
    }

    private func planKeepBoth(id: UUID, rootID: UUID, owner: SyncRootOwner, expectedLocalSHA256: String) async throws -> KeepBothOutcome {
        guard try await database.rootOwner(id: rootID) == owner else { return .notOwned }
        let conflicts: [ConflictRecord]
        switch try await conflictsToClose(id: id, rootID: rootID, expectedLocalSHA256: expectedLocalSHA256) {
        case .refused(let outcome): return outcome
        case .ready(let found): conflicts = found
        }
        var copies: [RelativePath] = []
        var versions: Set<String> = []
        for conflict in conflicts where conflict.remoteSHA256 != expectedLocalSHA256 && versions.insert(conflict.remoteSHA256).inserted {
            let claimed = try await claimedPaths(rootID: rootID)
            if let existing = try await existingCopy(of: conflict, excluding: claimed) { copies.append(existing); continue }
            var planned: RelativePath?
            for suffix in 1...999 where planned == nil {
                let candidate = try Self.copyPath(for: conflict.relativePath, suffix: suffix)
                if !claimed.contains(candidate.comparisonKey), !copies.contains(candidate),
                   try await !fileStore.downloadDestinationIsOccupied(candidate) { planned = candidate }
            }
            guard let planned else { throw FileStoreError.destinationExists }
            // What the real call would copy from has to be there and be that version.
            guard try await fileStore.conflictArtifact(at: conflict.incomingPath)?.sha256 == conflict.remoteSHA256 else {
                throw FileStoreError.invalidStage
            }
            copies.append(planned)
        }
        return .kept(copies: copies)
    }

    private enum Admission {
        case refused(KeepBothOutcome)
        /// Every open conflict of the file, oldest first.
        case ready([ConflictRecord])
    }

    private func conflictsToClose(id: UUID, rootID: UUID, expectedLocalSHA256: String) async throws -> Admission {
        guard let requested = try await database.conflict(id: id), requested.rootID == rootID else { return .refused(.notOpen) }
        guard try await !database.pendingOperations(rootID: rootID).contains(where: { $0.remoteID == requested.remoteID }) else { return .refused(.unfinished) }
        let path = requested.relativePath
        guard try await fileStore.inspect(path) == .present(sha256: expectedLocalSHA256) else { return .refused(.localChanged()) }
        return .ready(try await database.conflicts(rootID: rootID)
            .filter { $0.remoteID == requested.remoteID && $0.relativePath == path }
            .sorted { ($0.detectedAt, $0.id.uuidString) < ($1.detectedAt, $1.id.uuidString) })
    }

    private func performKeepBoth(id: UUID, rootID: UUID, owner: SyncRootOwner, expectedLocalSHA256: String) async throws -> KeepBothOutcome {
        guard try await database.rootOwner(id: rootID) == owner else { return .notOwned }
        try await LocalMoveJournal.recover(rootID: rootID, database: database, fileStore: fileStore)
        // Oldest first: the transaction leaves the last one's revision as the accepted one.
        let conflicts: [ConflictRecord]
        switch try await conflictsToClose(id: id, rootID: rootID, expectedLocalSHA256: expectedLocalSHA256) {
        case .refused(let outcome): return outcome
        case .ready(let found): conflicts = found
        }
        guard let path = conflicts.first?.relativePath else { return .notOpen }
        var copies: [(path: RelativePath, sha256: String)] = []
        for conflict in conflicts where conflict.remoteSHA256 != expectedLocalSHA256 {
            guard let copy = try await saveCopy(of: conflict, expectedLocalSHA256: expectedLocalSHA256) else { return .localChanged(copies: copies.map(\.path)) }
            if !copies.contains(where: { $0.path == copy }) { copies.append((copy, conflict.remoteSHA256)) }
            try interruption?(.copied)
        }

        guard try await fileStore.inspect(path) == .present(sha256: expectedLocalSHA256) else { return .localChanged(copies: copies.map(\.path)) }
        for copy in copies {
            guard await holds(copy.path, sha256: copy.sha256) else {
                var intact: [RelativePath] = []
                for other in copies where await holds(other.path, sha256: other.sha256) { intact.append(other.path) }
                return .copyChanged(copies: intact)
            }
        }
        try await database.acceptRemoteAndResolve(ids: conflicts.map(\.id))
        try interruption?(.resolved)
        for conflict in conflicts {
            try? await fileStore.discardConflictArtifact(at: conflict.incomingPath, expectedSHA256: conflict.remoteSHA256)
        }
        return .kept(copies: copies.map(\.path))
    }

    /// Whether `path` is a readable file with these contents.
    private func holds(_ path: RelativePath, sha256: String) async -> Bool {
        (try? await fileStore.inspect(path)) == .present(sha256: sha256)
    }

    /// Where Moodle's version of `conflict` now is next to the user's file; `nil` when that file
    /// changed before the copy was put there.
    private func saveCopy(of conflict: ConflictRecord, expectedLocalSHA256: String) async throws -> RelativePath? {
        let claimed = try await claimedPaths(rootID: conflict.rootID)
        if let existing = try await existingCopy(of: conflict, excluding: claimed) { return existing }
        var artifact: StagedArtifact?
        var suffix = 0
        while suffix < 999 {
            try Task.checkCancellation()
            suffix += 1
            let candidate = try Self.copyPath(for: conflict.relativePath, suffix: suffix)
            guard !claimed.contains(candidate.comparisonKey),
                  try await !fileStore.downloadDestinationIsOccupied(candidate) else { continue }
            let staged: StagedArtifact
            if let artifact {
                staged = artifact
            } else {
                staged = try await fileStore.copyConflictArtifactToStage(at: conflict.incomingPath, expectedSHA256: conflict.remoteSHA256)
                artifact = staged
                try interruption?(.staged)
            }
            guard try await fileStore.inspect(conflict.relativePath) == .present(sha256: expectedLocalSHA256) else {
                try? await fileStore.discard(staged)
                return nil
            }
            // `.missing` never replaces: a name taken since the check moves on to the next one.
            if try await fileStore.install(staged, at: candidate, expectedLocal: .missing) == .installedNew { return candidate }
        }
        if let artifact { try? await fileStore.discard(artifact) }
        throw FileStoreError.destinationExists
    }

    /// A numbered sibling that already holds this version, at any number: an earlier call that
    /// stopped before resolving left it, and a lower number may have been freed since. Only files
    /// of the same size are read.
    private func existingCopy(of conflict: ConflictRecord, excluding claimed: Set<String>) async throws -> RelativePath? {
        guard let folder = conflict.relativePath.components.dropLast().nilIfEmpty,
              let version = try await fileStore.conflictArtifact(at: conflict.incomingPath) else { return nil }
        var numbers: [String: Int] = [:]
        for suffix in 1...999 { numbers[try Self.copyPath(for: conflict.relativePath, suffix: suffix).comparisonKey] = suffix }
        let siblings = try await fileStore.regularFiles(under: RelativePath(folder.joined(separator: "/")), recursive: false)
            .filter { $0.size == version.size && numbers[$0.path.comparisonKey] != nil && !claimed.contains($0.path.comparisonKey) }
            .sorted { numbers[$0.path.comparisonKey, default: 0] < numbers[$1.path.comparisonKey, default: 0] }
        for sibling in siblings where await holds(sibling.path, sha256: conflict.remoteSHA256) { return sibling.path }
        return nil
    }

    /// Paths BeepBar holds for some file, on disk or not: a copy must not take one.
    private func claimedPaths(rootID: UUID) async throws -> Set<String> {
        var paths = Set(try await database.baselines(rootID: rootID).values.map(\.relativePath.comparisonKey))
        paths.formUnion(try await database.conflicts(rootID: rootID).map(\.relativePath.comparisonKey))
        paths.formUnion(try await database.pendingOperations(rootID: rootID).map(\.destination.comparisonKey))
        paths.formUnion(try await database.excludedItems(rootID: rootID).map(\.relativePath.comparisonKey))
        return paths
    }

    /// `name (n).ext`, the rule downloads follow, with the name shortened when the number would
    /// push it past what the disk accepts.
    static func copyPath(for path: RelativePath, suffix: Int) throws -> RelativePath {
        var components = path.components
        let name = components.removeLast() as NSString
        let ext = name.pathExtension
        var stem = name.deletingPathExtension
        let tail = ext.isEmpty ? " (\(suffix))" : " (\(suffix)).\(ext)"
        // 255 UTF-8 bytes is the limit on APFS, and never more than NTFS's 255 UTF-16 units.
        while !stem.isEmpty, (stem + tail).utf8.count > 255 { stem.removeLast() }
        return try RelativePath((components + [stem + tail]).joined(separator: "/"))
    }

    public func keepLocal(id: UUID) async throws {
        try await gate.withLease(.resolving(id), waitingForMaterialsListing: true) { [database, fileStore] in
            guard let pending = try await database.conflict(id: id) else { throw SyncDatabaseError.execution }
            // A rename may have reached disk without committing its metadata (#367). Settle it
            // under the same lease before resolving; acceptRemoteAndResolve reads the new path.
            try await LocalMoveJournal.recover(rootID: pending.rootID, database: database, fileStore: fileStore)
            let conflict = try await database.acceptRemoteAndResolve(id: id)
            try? await fileStore.discardConflictArtifact(at: conflict.incomingPath, expectedSHA256: conflict.remoteSHA256)
        }
    }

    public func useRemote(id: UUID) async throws -> TransactionOutcome {
        try await gate.withLease(.resolving(id), waitingForMaterialsListing: true) { [database, fileStore] in
            guard let pending = try await database.conflict(id: id) else { throw SyncDatabaseError.execution }
            // Re-read after recovery: using the displayed path could install at the old name
            // after an interrupted in-app rename (#367). The local hash check remains required.
            try await LocalMoveJournal.recover(rootID: pending.rootID, database: database, fileStore: fileStore)
            guard let conflict = try await database.conflict(id: id) else { throw SyncDatabaseError.execution }
            let remote = RemoteState(sha256: conflict.remoteSHA256, revision: conflict.remoteRevision)
            if try await fileStore.inspect(conflict.relativePath) == .present(sha256: remote.sha256),
               let baseline = try await database.baseline(rootID: conflict.rootID, remoteID: conflict.remoteID),
               baseline.sha256 == remote.sha256, baseline.remoteRevision == remote.revision {
                try await database.markResolved(id: conflict.id)
                try? await fileStore.discardConflictArtifact(at: conflict.incomingPath, expectedSHA256: remote.sha256)
                return .installedReplacing
            }
            let expectedLocal: LocalState = conflict.localSHA256.map { .present(sha256: $0) } ?? .missing
            let baseline = try await database.baseline(rootID: conflict.rootID, remoteID: conflict.remoteID)
            let artifact = try await fileStore.copyConflictArtifactToStage(at: conflict.incomingPath, expectedSHA256: conflict.remoteSHA256)
            let coordinator = SyncTransactionCoordinator(database: database, fileStore: fileStore)
            let outcome: TransactionOutcome
            do {
                outcome = try await coordinator.install(rootID: conflict.rootID, remoteID: conflict.remoteID, courseID: baseline?.courseID, moduleID: baseline?.moduleID, destination: conflict.relativePath, expectedLocal: expectedLocal, remote: remote, artifact: artifact)
            } catch FileStoreError.fileInUse {
                // Nothing changed and the choice can be made again, so this attempt's copy goes now:
                // on Windows every retry with the file still open added one more until the next
                // launch. Only this stage, and only once no journal row names it; if that cannot be
                // told, or for any other error, recovery needs it. The conflict keeps its own copy.
                if let pending = try? await database.pendingOperations(rootID: conflict.rootID),
                   !pending.contains(where: { $0.stagePath == artifact.stagePath }) {
                    try? await fileStore.discard(artifact)
                }
                throw FileStoreError.fileInUse
            }
            // Either the remote content is now installed, or the local file changed again after detection and the
            // coordinator recorded a replacement conflict that carries the current local hash and its own copy of
            // the remote content. In both cases this record and its artifact are superseded, so resolve them
            // instead of leaving a second open conflict (and a second disk copy) for the same file.
            try await database.markResolved(id: conflict.id)
            try await fileStore.discardConflictArtifact(at: conflict.incomingPath, expectedSHA256: conflict.remoteSHA256)
            return outcome
        }
    }
}

private extension ArraySlice {
    var nilIfEmpty: ArraySlice? { isEmpty ? nil : self }
}
