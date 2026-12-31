import BeepbarCore
import Foundation

/// What one run is asked to sync.
public struct SyncRunRequest: Sendable, Equatable {
    public var rootID: UUID
    public var rootPath: String
    public var token: String
    public var targets: [SyncTarget]
    /// How the user knows the site ("WeBeep", "Moodle").
    public var platformName: String
    /// `.automatic` for a scheduled run (4.0.x `runAutomaticSync`): fewer parallel transfers.
    public var mode: SyncCoordinatorMode
    /// `.dataSaver` for an automatic run with "Risparmio dati" on, captured when the run starts.
    public var networkAccess: NetworkAccess

    public init(
        rootID: UUID, rootPath: String, token: String, targets: [SyncTarget], platformName: String,
        mode: SyncCoordinatorMode = .manual, networkAccess: NetworkAccess = .unrestricted
    ) {
        self.mode = mode
        self.networkAccess = networkAccess
        self.rootID = rootID
        self.rootPath = rootPath
        self.token = token
        self.targets = targets
        self.platformName = platformName
    }
}

extension SyncRunRequest: CustomStringConvertible, CustomDebugStringConvertible {
    /// Counts only: the token and the folder path never reach a log or a failure message.
    public var description: String { "SyncRunRequest(targets: \(targets.count), token: <redacted>)" }
    public var debugDescription: String { description }
}

/// Conflicts and remote changes waiting for a choice (`finishReconciliation`'s pending choices).
public struct PendingChoiceCounts: Sendable, Equatable {
    public var conflicts: Int
    public var remoteChanges: Int
    /// `NotificationFingerprint.conflicts` of the open conflicts: what the conflicts notification is
    /// deduplicated on (#458). Empty when there are none.
    public var conflictFingerprint: String
    /// The same two lists as engine choices (`PENDING_CHOICES`, #459), one read for both.
    public var choices: [PendingChoice]

    public init(conflicts: Int, remoteChanges: Int, conflictFingerprint: String = "", choices: [PendingChoice] = []) {
        self.conflicts = conflicts
        self.remoteChanges = remoteChanges
        self.conflictFingerprint = conflictFingerprint
        self.choices = choices
    }
}

/// Core's keep-both on one conflict (#603). `path` is the user's file, relative to the folder;
/// nil when there is no such open conflict. `alsoClosed` are the other conflicts of the same file
/// that were closed with the requested one, as `PendingChoice.id`.
public struct KeepBothResult: Sendable, Equatable {
    public var outcome: KeepBothOutcome
    public var path: String?
    public var alsoClosed: [String] = []

    public init(outcome: KeepBothOutcome, path: String? = nil, alsoClosed: [String] = []) {
        self.outcome = outcome
        self.path = path
        self.alsoClosed = alsoClosed
    }
}

/// A runner that does not offer the call.
public struct SyncRunnerUnsupported: Error, Sendable {}

/// The sync database's side of a run: the Core `SyncCoordinator` and what a run reads and records
/// around it. `CoreSyncRunner` is the production one. Every call may throw what the 4.0.x
/// controller's `startManualSync` maps (`WeBeepAPIError`, `RootOperationGateError`,
/// `RemoteMoveRecoveryError`, `PendingCourseFolderRenameError`, `CourseMaterialsCleanupError`,
/// `CancellationError`); anything else ends the run as incomplete.
public protocol SyncRunner: Sendable {
    typealias LinkSink = @Sendable ([Int64: RemoteCourseLinks]) async -> Void
    /// Waits for the previous account's exclusions to be retired (`awaitMaterialsCleanup`); throws
    /// `CourseMaterialsCleanupError` when that failed. Nothing to wait for in a host without Materials.
    func prepare() async throws
    /// One run over `request.targets`, holding the root's operation gate for its duration. It must
    /// not record an excluded file's revision as notified: the engine acknowledges after delivery.
    /// `links` gets, at most once, the links the course pages carry (`WeBeepLinkedRecordings`).
    func synchronize(
        _ request: SyncRunRequest, links: @escaping LinkSink, progress: @escaping @Sendable (SyncProgress) async -> Void
    ) async throws -> SyncProgress
    /// Both lists form one snapshot: a failed second read must not hide the first.
    func pendingChoices(rootID: UUID) async throws -> PendingChoiceCounts
    /// Records `updates` as notified for `rootID` (#410): the host showed them.
    func acknowledgeExcludedUpdates(_ updates: [ExcludedUpdate], rootID: UUID) async throws
    /// 4.0.x ConflictResolver (#459): keepLocal, or useRemote. true when the conflict was settled; false
    /// when the local file changed meanwhile and the conflict stays open (TransactionOutcome.isInstalled).
    func resolveConflict(id: UUID, resolution: ConflictResolution, rootPath: String) async throws -> Bool
    /// RemoteChangeResolver.perform: re-checks the file first, so a stale entry never moves or trashes anything.
    func resolveChange(id: UUID, action: RemoteChangeAction, rootID: UUID, rootPath: String) async throws -> RemoteChangeOutcome
    /// The database half of 4.0.x recoverAndReload: RecoveryCoordinator under the recovering lease; throws
    /// SyncDatabaseError.execution while something stays unresolved, else returns the folder's scopes.
    func recover(rootID: UUID, rootPath: String) async throws -> [SyncScope]
    /// 4.0.x refreshPendingModuleMoves: a failed read counts as none.
    func hasPendingModuleMoves(rootID: UUID) async -> Bool
    /// 4.0.x abandonPendingModuleMoves: gives up every module move recovery cannot finish. Files are never touched.
    func abandonPendingModuleMoves(rootID: UUID, rootPath: String) async throws
    /// ConflictResolver.keepBoth on the user's file as it is now; with `dryRun` only its preview.
    func keepBoth(conflictID: UUID, rootID: UUID, owner: SyncRootOwner, rootPath: String, dryRun: Bool) async throws -> KeepBothResult
}

extension SyncRunner {
    public func keepBoth(conflictID: UUID, rootID: UUID, owner: SyncRootOwner, rootPath: String, dryRun: Bool) async throws -> KeepBothResult {
        throw SyncRunnerUnsupported()
    }
}

/// `SyncRunner` over the Core coordinator. The gate is the one every root operation shares (the
/// course folder renamer and the root adoption take it too), so the host passes the same instance:
/// `SyncDatabaseCourseScopes` and this runner are made together by `EngineRootServices`.
public struct CoreSyncRunner: SyncRunner {
    private let lazyDatabase: LazySyncDatabase
    private let gate: RootOperationGate
    private let apiClient: WeBeepAPIClient
    private let downloader: RemoteDownloader
    private let fileStore: FileStore?
    private let linkedContent: (@Sendable ([Int64: RemoteCourseLinks]) async -> Void)?

    /// Internal: a host gets its runner from `EngineRootServices.runner`, which shares the one gate with the scopes.
    init(
        database: LazySyncDatabase, gate: RootOperationGate, apiClient: WeBeepAPIClient, downloader: RemoteDownloader,
        fileStore: FileStore? = nil, linkedContent: (@Sendable ([Int64: RemoteCourseLinks]) async -> Void)? = nil
    ) {
        self.fileStore = fileStore
        self.linkedContent = linkedContent
        lazyDatabase = database
        self.gate = gate
        self.apiClient = apiClient
        self.downloader = downloader
    }

    public func prepare() async throws {}

    public func synchronize(
        _ request: SyncRunRequest, links: @escaping LinkSink, progress: @escaping @Sendable (SyncProgress) async -> Void
    ) async throws -> SyncProgress {
        let database = try await lazyDatabase.database()
        let host = linkedContent
        let coordinator = try SyncCoordinator(
            rootID: request.rootID, rootURL: URL(fileURLWithPath: request.rootPath), database: database, gate: gate, apiClient: apiClient,
            downloader: downloader, platformName: request.platformName, fileStore: fileStore,
            linkedContent: { found in
                await links(found)
                await host?(found)
            }, acknowledgesExcludedUpdates: false)
        return try await coordinator.synchronize(targets: request.targets, token: request.token, mode: request.mode, networkAccess: request.networkAccess, progress: progress)
    }

    public func pendingChoices(rootID: UUID) async throws -> PendingChoiceCounts {
        let database = try await lazyDatabase.database()
        let conflicts = try await database.conflicts(rootID: rootID)
        let changes = try await database.remoteChanges(rootID: rootID)
        var choices: [PendingChoice] = []
        // A conflict has no course of its own: the file's baseline knows it. All of them in one read, as the
        // terminal reads them (`AgentCLI+Engine`), not one per conflict (#918, step 2.1).
        let baselines = conflicts.isEmpty ? [:] : (try? await database.baselines(rootID: rootID)) ?? [:]
        for conflict in conflicts {
            choices.append(PendingChoice(
                id: PendingChoice.conflictID(conflict.id), kind: .conflict, courseID: baselines[conflict.remoteID]?.courseID, path: conflict.relativePath.value,
                detectedAt: conflict.detectedAt, isLocallyModified: true, options: [ConflictResolution.keepLocal, .useRemote].map(\.rawValue),
                remoteID: conflict.remoteID, incomingPath: conflict.incomingPath.value))
        }
        for change in changes {
            let kind: PendingChoiceKind = switch change.kind {
            case .moved: .remoteMoved
            case .removed: .remoteRemoved
            case .reuploaded: .remoteReuploaded
            }
            choices.append(PendingChoice(
                id: PendingChoice.changeID(change.id), kind: kind, courseID: change.courseID, path: change.relativePath.value,
                detectedAt: change.detectedAt, isLocallyModified: change.isLocallyModified,
                options: RemoteChangeAction.available(for: change.kind).map(\.rawValue),
                remoteID: change.remoteID, targetPath: change.targetPath?.value))
        }
        choices.sort { ($0.detectedAt, $0.id) < ($1.detectedAt, $1.id) }
        return PendingChoiceCounts(
            conflicts: conflicts.count, remoteChanges: changes.count, conflictFingerprint: NotificationFingerprint.conflicts(conflicts), choices: choices)
    }

    public func resolveConflict(id: UUID, resolution: ConflictResolution, rootPath: String) async throws -> Bool {
        let database = try await lazyDatabase.database()
        let resolver = ConflictResolver(database: database, fileStore: try FileStore(root: URL(fileURLWithPath: rootPath)), gate: gate)
        switch resolution {
        case .keepLocal:
            try await resolver.keepLocal(id: id)
            return true
        case .useRemote:
            return try await resolver.useRemote(id: id).isInstalled
        }
    }

    public func keepBoth(conflictID: UUID, rootID: UUID, owner: SyncRootOwner, rootPath: String, dryRun: Bool) async throws -> KeepBothResult {
        let database = try await lazyDatabase.database()
        guard let conflict = try await database.conflict(id: conflictID), conflict.rootID == rootID else {
            return KeepBothResult(outcome: .notOpen)
        }
        let store = try FileStore(root: URL(fileURLWithPath: rootPath))
        let path = conflict.relativePath.value
        guard case .present(let sha256) = try await store.inspect(conflict.relativePath) else {
            return KeepBothResult(outcome: .localChanged(), path: path)
        }
        let resolver = ConflictResolver(database: database, fileStore: store, gate: gate)
        let outcome = dryRun
            ? try await resolver.previewKeepBoth(id: conflictID, rootID: rootID, owner: owner, expectedLocalSHA256: sha256)
            : try await resolver.keepBoth(id: conflictID, rootID: rootID, owner: owner, expectedLocalSHA256: sha256)
        return KeepBothResult(outcome: outcome, path: path)
    }

    public func resolveChange(id: UUID, action: RemoteChangeAction, rootID: UUID, rootPath: String) async throws -> RemoteChangeOutcome {
        let database = try await lazyDatabase.database()
        let resolver = RemoteChangeResolver(database: database, fileStore: try FileStore(root: URL(fileURLWithPath: rootPath)), gate: gate)
        return try await resolver.perform(action, on: id, rootID: rootID)
    }

    public func recover(rootID: UUID, rootPath: String) async throws -> [SyncScope] {
        let database = try await lazyDatabase.database()
        // The listing of the page on screen may still be reading the folder when recovery starts.
        return try await gate.withLease(.recovering, waitingForMaterialsListing: true) {
            let report = try await RecoveryCoordinator(rootID: rootID, database: database, fileStore: FileStore(root: URL(fileURLWithPath: rootPath))).recover()
            guard report.unresolved.isEmpty else { throw SyncDatabaseError.execution }
            return try await database.scopes(rootID: rootID)
        }
    }

    public func hasPendingModuleMoves(rootID: UUID) async -> Bool {
        (try? await lazyDatabase.database().hasPendingModuleMoves(rootID: rootID)) ?? false
    }

    public func abandonPendingModuleMoves(rootID: UUID, rootPath: String) async throws {
        let database = try await lazyDatabase.database()
        // Waits for the listing on screen, as `recover` does: busy here would be reported nowhere.
        try await gate.withLease(.recovering, waitingForMaterialsListing: true) {
            let fileStore = try FileStore(root: URL(fileURLWithPath: rootPath))
            for move in try await database.pendingModuleMoves(rootID: rootID) {
                try await ModuleMoveRecovery.abandon(move, database: database, fileStore: fileStore)
            }
        }
    }

    public func acknowledgeExcludedUpdates(_ updates: [ExcludedUpdate], rootID: UUID) async throws {
        let database = try await lazyDatabase.database()
        let notified = Dictionary(updates.map { ($0.remoteID, $0.revision) }, uniquingKeysWith: { _, last in last })
        try await database.recordExcludedChanges(rootID: rootID, updated: [:], notified: notified, transferred: [:], forgotten: [])
    }
}

/// The database seams of one root, made over one `RootOperationGate`: a rename, a root adoption and a
/// run can never overlap, because they are all admitted by the same instance (#457). One per root:
/// take both seams (`scopes` and `runner`) from the same instance.
public struct EngineRootServices: Sendable {
    public let gate: RootOperationGate
    public let scopes: SyncDatabaseCourseScopes
    private let database: LazySyncDatabase

    public init(database: SyncDatabase, gate: RootOperationGate = RootOperationGate()) {
        self.init(database: LazySyncDatabase(database), gate: gate)
    }

    /// Opens nothing here: the file is opened by the first call that needs it, off the caller.
    public init(databaseURL: URL, gate: RootOperationGate = RootOperationGate()) {
        self.init(database: LazySyncDatabase(url: databaseURL), gate: gate)
    }

    public init(database: LazySyncDatabase, gate: RootOperationGate = RootOperationGate()) {
        self.database = database
        self.gate = gate
        scopes = SyncDatabaseCourseScopes(database: database, gate: gate)
    }

    /// The files of the courses (#460). `fileStore` replaces the default one, e.g. with a fake Trash.
    public func materials(fileStore: FileStore? = nil) -> CoreMaterialsStore {
        CoreMaterialsStore(lazyDatabase: database, gate: gate, fileStore: fileStore)
    }

    /// The layouts and module folders of the courses (#460), for one site's API client.
    public func folders(apiClient: WeBeepAPIClient, fileStore: FileStore? = nil) -> CoreCourseFolderStore {
        CoreCourseFolderStore(lazyDatabase: database, gate: gate, apiClient: apiClient, fileStore: fileStore)
    }

    /// The runner for one site's API client and downloader. `linkedContent`: for a host with recordings of its own,
    /// beside the engine's.
    public func runner(
        apiClient: WeBeepAPIClient, downloader: RemoteDownloader, fileStore: FileStore? = nil,
        linkedContent: (@Sendable ([Int64: RemoteCourseLinks]) async -> Void)? = nil
    ) -> CoreSyncRunner {
        CoreSyncRunner(database: database, gate: gate, apiClient: apiClient, downloader: downloader, fileStore: fileStore, linkedContent: linkedContent)
    }
}
