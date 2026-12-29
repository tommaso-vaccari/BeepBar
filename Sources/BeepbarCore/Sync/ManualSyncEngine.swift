import Foundation

public enum ManualSyncOutcome: Sendable, Equatable {
    case installedNew
    case installedReplacing
    case preservedLocal
    case adoptedRemoteBaseline
    case conflict(ConflictRecord)
    case unchanged
    case skipped(String)
}

public actor ManualSyncEngine {
    private let rootID: UUID
    private let database: SyncDatabase
    private let fileStore: FileStore
    private let downloader: RemoteDownloader
    private let networkAccess: NetworkAccess
    private let transactions: SyncTransactionCoordinator

    public init(rootID: UUID, database: SyncDatabase, fileStore: FileStore, downloader: RemoteDownloader, networkAccess: NetworkAccess) {
        self.rootID = rootID
        self.database = database
        self.fileStore = fileStore
        self.downloader = downloader
        self.networkAccess = networkAccess
        transactions = SyncTransactionCoordinator(database: database, fileStore: fileStore)
    }

    public func sync(file: RemoteFileCandidate, destination: RelativePath, token: String) async throws -> ManualSyncOutcome {
        try await sync(file: file, destination: destination, token: token, transferProgress: nil)
    }

    func sync(file: RemoteFileCandidate, destination: RelativePath, token: String, transferProgress: TransferProgressCounters?, weekStart: String? = nil, refusal: ServerRefusal? = nil) async throws -> ManualSyncOutcome {
        try Task.checkCancellation()
        guard file.isSupported else { return .skipped(file.ineligibilityReason ?? tr("materiale non supportato", "unsupported material")) }
        guard !(try await database.hasOpenConflict(rootID: rootID, remoteID: file.id, revision: file.observedRevision)) else { return .skipped(tr("conflitto già aperto", "conflict already open")) }
        let baseline = try await database.baseline(rootID: rootID, remoteID: file.id)
        if let oldPath = baseline?.relativePath, oldPath != destination,
           try await fileStore.containsRegularFile(oldPath) {
            throw SyncDatabaseError.execution
        }
        let local = try await fileStore.inspect(destination)
        if let baseline, baseline.remoteRevision == file.observedRevision, case .present = local {
            return try await apply(SyncPlanner.decide(baseline: baseline, local: local, remote: RemoteState(sha256: baseline.sha256, revision: file.observedRevision)), remoteID: file.id, courseID: file.courseID, moduleID: file.moduleID, baseline: baseline, destination: destination, local: local, remote: RemoteState(sha256: baseline.sha256, revision: file.observedRevision), artifact: nil, weekStart: weekStart)
        }
        try Task.checkCancellation()
        // The stage is created inside `download`, while this run holds the root's `.syncing`
        // state in the in-process `RootOperationGate`; recovery needs `.recovering`, so it cannot
        // sweep a live stage. The gate is per process: another process is not excluded here.
        let artifact: StagedArtifact
        // Another worker may have been refused while this one read the database (#866): no stage is opened
        // then. The downloader looks again once the stage is open, right before the request (#907).
        try refusal?.check()
        do {
            if file.size > 0, file.size <= downloader.maximumSize { transferProgress?.begin(file.id, total: file.size) }
            defer { transferProgress?.end(file.id) }
            artifact = try await downloader.download(file, token: token, access: networkAccess, into: fileStore, refusal: refusal, onBytes: { transferProgress?.add($0, id: file.id) })
        }
        let remote = RemoteState(sha256: artifact.sha256, revision: file.observedRevision)
        do {
            try Task.checkCancellation()
            return try await apply(SyncPlanner.decide(baseline: baseline, local: local, remote: remote), remoteID: file.id, courseID: file.courseID, moduleID: file.moduleID, baseline: baseline, destination: destination, local: local, remote: remote, artifact: artifact, weekStart: weekStart)
        } catch {
            try? await fileStore.discard(artifact)
            throw error
        }
    }

    /// Records the identity of a file just installed, so renaming it in Finder before the next
    /// sync is still recognized (sync-behavior §2.1): a replacement gets a new identity, and the next
    /// sync would otherwise look for the old one. Best effort: if this fails, the next sync that
    /// finds the file in its place records it.
    private func recordIdentity(remoteID: String, at path: RelativePath) async {
        guard let identity = try? await fileStore.regularFileIdentity(path) else { return }
        try? await database.recordLocalIdentities(rootID: rootID, [remoteID: (path, identity)])
    }

    private func apply(_ decision: SyncDecision, remoteID: String, courseID: Int64, moduleID: Int64, baseline: Baseline?, destination: RelativePath, local: LocalState, remote: RemoteState, artifact: StagedArtifact?, weekStart: String?) async throws -> ManualSyncOutcome {
        switch decision {
        case .noOp:
            if let artifact { try await fileStore.discard(artifact) }
            return .unchanged
        case .preserveLocal:
            if let artifact { try await fileStore.discard(artifact) }
            // The remote bytes still match the baseline, so only the revision moved. Catch the
            // baseline up or the unchanged remote gets re-downloaded on every following run.
            if let baseline, baseline.remoteRevision != remote.revision {
                try await database.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: remoteID, relativePath: destination, sha256: baseline.sha256, remoteRevision: remote.revision, courseID: courseID, moduleID: moduleID), weekStart: weekStart)
            }
            return .preservedLocal
        case .adoptRemoteBaseline:
            if let artifact { try await fileStore.discard(artifact) }
            try await database.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: remoteID, relativePath: destination, sha256: remote.sha256, remoteRevision: remote.revision, courseID: courseID, moduleID: moduleID), weekStart: weekStart)
            return .adoptedRemoteBaseline
        case .installRemote:
            guard let artifact else { throw FileStoreError.invalidStage }
            switch try await transactions.install(rootID: rootID, remoteID: remoteID, courseID: courseID, moduleID: moduleID, destination: destination, expectedLocal: local, remote: remote, artifact: artifact, weekStart: weekStart) {
            case .installedNew: await recordIdentity(remoteID: remoteID, at: destination); return .installedNew
            case .installedReplacing: await recordIdentity(remoteID: remoteID, at: destination); return .installedReplacing
            case .conflict(let conflict): return .conflict(conflict)
            }
        case .conflict:
            guard let artifact else { throw FileStoreError.invalidStage }
            return .conflict(try await transactions.recordConflict(rootID: rootID, remoteID: remoteID, courseID: courseID, moduleID: moduleID, destination: destination, local: local, remote: remote, artifact: artifact))
        }
    }
}
