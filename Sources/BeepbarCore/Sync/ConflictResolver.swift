import Foundation

public enum KeepBothOutcome: Sendable, Equatable {
    /// Both versions are on disk and the conflict is resolved. `copies` are Moodle's versions saved
    /// next to the user's file, oldest first; empty when the file already had those contents.
    case kept(copies: [RelativePath])
    /// The user's file is missing or no longer has the contents the caller read.
    case localChanged
    /// No open conflict with this id in this folder: already resolved, or never there.
    case notOpen
    /// A download of this file is unfinished: recovery has to settle it first.
    case unfinished
    /// The folder is not recorded as belonging to this account.
    case notOwned
}

/// A point between two steps of keep-both, where a crash or another program can come in.
enum KeepBothStep: Sendable, Equatable, CaseIterable {
    /// Moodle's version is copied to staging; nothing visible has changed.
    case staged
    /// The copy is next to the user's file; the conflict is still open.
    case copied
    /// The conflict is resolved; its hidden artifact is still there.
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
    /// Older open conflicts of the same file are settled first, each keeping its own copy:
    /// accepting an older revision after a newer one would make the next sync download the newer
    /// one again.
    ///
    /// There is no journal row. The order is copy, then database: a crash between the two leaves
    /// the conflict open with the copy already there, and the next call finds that copy by its
    /// contents and finishes without making another.
    public func keepBoth(id: UUID, rootID: UUID, owner: SyncRootOwner, expectedLocalSHA256: String) async throws -> KeepBothOutcome {
        try await gate.withLease(.resolving(id)) {
            try await self.performKeepBoth(id: id, rootID: rootID, owner: owner, expectedLocalSHA256: expectedLocalSHA256)
        }
    }

    private func performKeepBoth(id: UUID, rootID: UUID, owner: SyncRootOwner, expectedLocalSHA256: String) async throws -> KeepBothOutcome {
        guard try await database.rootOwner(id: rootID) == owner else { return .notOwned }
        try await LocalMoveJournal.recover(rootID: rootID, database: database, fileStore: fileStore)
        guard let requested = try await database.conflict(id: id), requested.rootID == rootID else { return .notOpen }
        guard try await !database.pendingOperations(rootID: rootID).contains(where: { $0.remoteID == requested.remoteID }) else { return .unfinished }
        let path = requested.relativePath
        guard try await fileStore.inspect(path) == .present(sha256: expectedLocalSHA256) else { return .localChanged }

        let conflicts = try await database.conflicts(rootID: rootID)
            .filter { $0.remoteID == requested.remoteID && $0.relativePath == path }
            .sorted { ($0.detectedAt, $0.id.uuidString) < ($1.detectedAt, $1.id.uuidString) }
        var copies: [RelativePath] = []
        for conflict in conflicts {
            if conflict.remoteSHA256 != expectedLocalSHA256 {
                guard let copy = try await saveCopy(of: conflict, expectedLocalSHA256: expectedLocalSHA256) else { return .localChanged }
                if !copies.contains(copy) { copies.append(copy) }
                try interruption?(.copied)
            }
            _ = try await database.acceptRemoteAndResolve(id: conflict.id)
            try interruption?(.resolved)
            try? await fileStore.discardConflictArtifact(at: conflict.incomingPath, expectedSHA256: conflict.remoteSHA256)
        }
        return .kept(copies: copies)
    }

    /// Where Moodle's version of `conflict` now is next to the user's file; `nil` when that file
    /// changed before the copy was put there.
    private func saveCopy(of conflict: ConflictRecord, expectedLocalSHA256: String) async throws -> RelativePath? {
        let claimed = try await claimedPaths(rootID: conflict.rootID)
        var artifact: StagedArtifact?
        var suffix = 0
        while suffix < 999 {
            try Task.checkCancellation()
            suffix += 1
            let candidate = try Self.copyPath(for: conflict.relativePath, suffix: suffix)
            guard !claimed.contains(candidate.comparisonKey) else { continue }
            if try await fileStore.downloadDestinationIsOccupied(candidate) {
                // An earlier call that stopped before resolving left its copy here. The state is
                // checked first: opening a FIFO to hash it would never return.
                if case .regular = try await fileStore.openableFileState(candidate),
                   try await fileStore.inspect(candidate) == .present(sha256: conflict.remoteSHA256) {
                    if let artifact { try? await fileStore.discard(artifact) }
                    return candidate
                }
                continue
            }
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
        try await gate.withLease(.resolving(id)) { [database, fileStore] in
            guard let pending = try await database.conflict(id: id) else { throw SyncDatabaseError.execution }
            // A rename may have reached disk without committing its metadata (#367). Settle it
            // under the same lease before resolving; acceptRemoteAndResolve reads the new path.
            try await LocalMoveJournal.recover(rootID: pending.rootID, database: database, fileStore: fileStore)
            let conflict = try await database.acceptRemoteAndResolve(id: id)
            try? await fileStore.discardConflictArtifact(at: conflict.incomingPath, expectedSHA256: conflict.remoteSHA256)
        }
    }

    public func useRemote(id: UUID) async throws -> TransactionOutcome {
        try await gate.withLease(.resolving(id)) { [database, fileStore] in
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
            let outcome = try await coordinator.install(rootID: conflict.rootID, remoteID: conflict.remoteID, courseID: baseline?.courseID, moduleID: baseline?.moduleID, destination: conflict.relativePath, expectedLocal: expectedLocal, remote: remote, artifact: artifact)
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
