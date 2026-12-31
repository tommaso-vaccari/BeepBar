import BeepbarCore
import Foundation

/// `CourseScopeStore` over the Core sync database. The gate is the one every root operation shares
/// (the runs of #457 take it too), so the host passes the same instance to both.
public struct SyncDatabaseCourseScopes: CourseScopeStore {
    private let lazyDatabase: LazySyncDatabase
    private let gate: RootOperationGate
    private let rootAnswers: @Sendable (String) async -> Bool
    private let identity: @Sendable (String) -> DirectoryIdentity?

    /// Internal: a host gets it from `EngineRootServices`, which shares the one gate with the runner.
    init(
        database: LazySyncDatabase, gate: RootOperationGate,
        rootAnswers: @escaping @Sendable (String) async -> Bool = { await RootProbe.answers($0) },
        identity: @escaping @Sendable (String) -> DirectoryIdentity? = { FileStore.directoryIdentity(atPath: $0) }
    ) {
        lazyDatabase = database
        self.gate = gate
        self.rootAnswers = rootAnswers
        self.identity = identity
    }

    init(
        database: SyncDatabase, gate: RootOperationGate,
        rootAnswers: @escaping @Sendable (String) async -> Bool = { await RootProbe.answers($0) },
        identity: @escaping @Sendable (String) -> DirectoryIdentity? = { FileStore.directoryIdentity(atPath: $0) }
    ) {
        self.init(database: LazySyncDatabase(database), gate: gate, rootAnswers: rootAnswers, identity: identity)
    }

    public func adoptRoot(_ root: AccessibleRoot) async throws -> UUID {
        let database = try await lazyDatabase.database()
        let url = URL(fileURLWithPath: root.path)
        _ = try FileStore(root: url)
        // A root registered before paths were resolved is still found by the path it was picked with.
        let existing = try await database.rootID(canonicalPath: root.path)
        var legacy: UUID?
        if existing == nil, let picked = root.legacyPath, picked != root.path { legacy = try await database.rootID(canonicalPath: picked) }
        let id = existing ?? legacy ?? UUID()
        try await database.registerRoot(id: id, canonicalPath: root.path, securityBookmark: root.bookmark)
        guard try await recoverRoot(rootID: id, rootPath: root.path) else { throw RootRecoveryUnresolved(rootID: id) }
        return id
    }

    public func recoverRoot(rootID: UUID, rootPath: String) async throws -> Bool {
        let database = try await lazyDatabase.database()
        // The listing of the page on screen may still be reading the folder when recovery starts.
        return try await gate.withLease(.recovering, waitingForMaterialsListing: true) {
            let fileStore = try FileStore(root: URL(fileURLWithPath: rootPath))
            return try await RecoveryCoordinator(rootID: rootID, database: database, fileStore: fileStore).recover().unresolved.isEmpty
        }
    }

    public func scopes(rootID: UUID) async throws -> [SyncScope] { try await lazyDatabase.database().scopes(rootID: rootID) }
    public func disableScopes(rootID: UUID) async throws { try await lazyDatabase.database().disableScopes(rootID: rootID) }

    public func upsertScope(_ scope: SyncScope) async throws { try await lazyDatabase.database().upsertScope(scope) }

    public func renameFolder(rootPath: String, rootID: UUID, courseID: Int64, from: String, to: String) async throws {
        let database = try await lazyDatabase.database()
        let renamer = CourseFolderRenamer(database: database, fileStore: try FileStore(root: URL(fileURLWithPath: rootPath)), gate: gate)
        try await renamer.rename(rootID: rootID, courseID: courseID, from: from, to: to)
    }

    public func hasPendingFolderRename(rootID: UUID) async -> Bool {
        (try? await lazyDatabase.database().pendingScopeMoves(rootID: rootID).isEmpty) == false
    }

    public func hasPendingRecovery(rootID: UUID) async throws -> Bool {
        try await lazyDatabase.database().hasPendingRecovery(rootID: rootID)
    }

    public func canonicalRoot(for root: AccessibleRoot) async throws -> AccessibleRoot {
        let database = try await lazyDatabase.database()
        var result = root
#if !os(Windows)
        // `IdentityRootAccess` gives Windows paths without these already.
        let components = root.path.split(separator: "/").filter { $0 != "." }
        if root.path.hasPrefix("/") { result.path = "/" + components.joined(separator: "/") }
#endif
        // Rejects a missing folder and a symlink before anything is recorded about it.
        _ = try FileStore(root: URL(fileURLWithPath: result.path))
        if try await database.rootID(canonicalPath: result.path) != nil { return result }
        if let legacy = result.legacyPath, try await database.rootID(canonicalPath: legacy) != nil { return result }
        // Only the registered folders are examined. One that cannot be is not this one.
        guard let picked = identity(result.path) else { return result }
        let registered = try await database.registeredRootPaths()
        // Each of them is examined, so each is asked first, all at once: one on a dead drive would hold this
        // for ever (#918 C3). The picked folder answered, so a silent one is not it.
        let answering = await withTaskGroup(of: String?.self) { group in
            for path in registered { group.addTask { [rootAnswers] in await rootAnswers(path) ? path : nil } }
            return await group.reduce(into: Set<String>()) { paths, path in if let path { paths.insert(path) } }
        }
        for path in registered where answering.contains(path) && identity(path) == picked {
            // A record made through a link moves to the real folder that was picked (`adoptRoot`);
            // any other spelling gives way to the recorded one.
            if Self.links(in: path) > Self.links(in: result.path) {
                result.legacyPath = path
            } else {
                result.path = path
                result.legacyPath = nil
            }
            break
        }
        return result
    }

    /// How many components of `path` are symbolic links. Always 0 on Windows, where the recorded spelling
    /// wins: a folder that is itself a link is never opened there, and no 4.0.x record needs moving.
    private static func links(in path: String) -> Int {
#if os(Windows)
        return 0
#else
        var prefix = "", count = 0
        for component in path.split(separator: "/") where component != "." {
            prefix += "/" + component
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: prefix)) != nil { count += 1 }
        }
        return count
#endif
    }

    public func classifyRoot(_ root: AccessibleRoot, owner: SyncRootOwner?) async throws -> SyncRootAccess {
        let database = try await lazyDatabase.database()
        // A folder that is not there is unusable, not merely "not empty".
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SyncDatabaseError.invalidPath
        }
        return try await database.classifyRoot(canonicalPath: root.path, legacyPath: root.legacyPath, owner: owner)
    }

    public func rootID(rootPath: String) async throws -> UUID? { try await lazyDatabase.database().rootID(canonicalPath: rootPath) }

    public func rootOwner(rootID: UUID) async throws -> SyncRootOwner? { try await lazyDatabase.database().rootOwner(id: rootID) }

    public func createOwnedRoot(
        _ root: AccessibleRoot, owner: SyncRootOwner, requireEmpty: Bool, stillValid: @Sendable () async -> Bool
    ) async throws -> UUID? {
        let database = try await lazyDatabase.database()
        return try await gate.withLease(.recovering, waitingForMaterialsListing: true) {
            if requireEmpty, !Self.isEmptyFolder(root.path) { return nil }
            guard await stillValid() else { return nil }
            return try await database.createOwnedRoot(
                canonicalPath: root.path, legacyPath: root.legacyPath, securityBookmark: root.bookmark, owner: owner)
        }
    }

    public func bindRoot(id: UUID, owner: SyncRootOwner, stillValid: @Sendable () async -> Bool) async throws -> SyncRootAccess? {
        let database = try await lazyDatabase.database()
        guard await stillValid() else { return nil }
        return try await database.bindRoot(id: id, owner: owner)
    }

    /// Verified empty: what the system itself drops into a folder does not count, anything that
    /// cannot be listed or examined does.
    static func isEmptyFolder(_ path: String) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return false }
        let clutter: Set<String> = [".ds_store", ".localized", "desktop.ini", "thumbs.db"]
        return names.allSatisfy { name in
            guard clutter.contains(name.lowercased()) else { return false }
            let attributes = try? FileManager.default.attributesOfItem(atPath: URL(fileURLWithPath: path).appendingPathComponent(name).path)
            return attributes?[.type] as? FileAttributeType == .typeRegular
        }
    }
}

/// Root changes accepted by `submit` and not yet settled. While there is one, nothing that works on the
/// sync folder starts: it would run on the old folder, and the change would be discarded under it.
/// Each accepted `.setRoot` or `.confirmRootOwnership` releases exactly once, before the publish that
/// shows its outcome. A folder that does not answer is given up on (`RootProbe`, #918 C3); one that stops
/// answering after that, during the recovery or a run, still keeps the change pending until the restart.
final class RootChangeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var isPending: Bool {
        lock.lock()
        defer { lock.unlock() }
        return count > 0
    }

    func begin() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    func end() {
        lock.lock()
        count -= 1
        lock.unlock()
    }
}

// MARK: `.setRoot`

extension BeepbarEngine {
    /// `.setRoot(path)`: resolves the picked path through `RootAccess` (off the actor), then classifies
    /// and adopts it for the validated identity (`adopt`). A newer `.setRoot` supersedes an older one
    /// still running (`rootSerial`). Refused (`.busy`) while a run is active, as 4.0.x `chooseRoot` does.
    func beginSetRoot(_ path: String) -> CourseOutcome {
        guard platform.rootAccess != nil, platform.courseScopes != nil else { return rejectRootChange(.unsupported) }
        guard !isFolderBusy else { return rejectRootChange(.busy) }
        ownership.pending = nil
        state.courses.rootError = nil
        enqueueAdoption(path: path, confirmation: nil)
        return CourseOutcome()
    }

    /// `.confirmRootOwnership`: the student said the folder is theirs. Only the confirmation currently
    /// published is accepted, so one for an older identity or folder does nothing.
    func beginConfirmRootOwnership(_ confirmation: RootConfirmation) -> CourseOutcome {
        guard platform.rootAccess != nil, platform.courseScopes != nil else { return rejectRootChange(.unsupported) }
        guard currentConfirmation == confirmation else { return rejectRootChange(.state) }
        guard !isFolderBusy else { return rejectRootChange(.busy) }
        // The question stays until the folder is adopted or refused for good, so a confirmation that failed can be repeated.
        state.courses.rootError = nil
        enqueueAdoption(path: confirmation.path, confirmation: confirmation)
        return CourseOutcome(extra: [.courses])
    }

    /// An accepted root change the actor refuses. A busy one says why: `submit` already answered `.ok`.
    private func rejectRootChange(_ status: EngineStatus) -> CourseOutcome {
        rootChange.end()
        if status == .busy { state.courses.rootError = SyncCopy.folderBusy }
        return .rejected(status)
    }

    /// The adoption in progress stops counting as pending. Called before each publish of its outcome, and
    /// once more when its task ends, for the ways out that publish nothing. A no-op for an adoption that
    /// no command asked for (`resolveOwnership`): adoptions run one at a time.
    func settleRootChange() {
        guard courseRuntime.holdsRootChange else { return }
        courseRuntime.holdsRootChange = false
        rootChange.end()
    }

    private func holdRootChange() { courseRuntime.holdsRootChange = true }

    private var isFolderBusy: Bool {
        state.courses.renamingCourseID != nil || state.sync.isActive || choiceRuntime.task != nil || state.isMovingFolders
    }

    private func enqueueAdoption(path: String, confirmation: RootConfirmation?) {
        guard let access = platform.rootAccess else { return }
        courseRuntime.rootSerial += 1
        let serial = courseRuntime.rootSerial
        // One adoption at a time: two recoveries of the root gate would collide as busy.
        let previous = courseRuntime.rootTask
        let answers = platform.rootAnswers
        intake.beginWork()
        courseRuntime.rootTask = Task { [weak self, intake] in
            defer { intake.endWork() }
            await previous?.value
            await self?.holdRootChange()
            guard await answers(path) else {
                await self?.pickedFolderDidNotAnswer(path: path, serial: serial)
                await self?.settleRootChange()
                return
            }
            let result: Result<AccessibleRoot, any Error>
            do { result = .success(try await access.resolve(pickedPath: path)) } catch { result = .failure(error) }
            await self?.finishResolveRoot(serial: serial, result: result, confirmation: confirmation)
            await self?.settleRootChange()
        }
    }

    /// The folder just chosen or confirmed is on a drive that does not answer (#918 C3). The configured one,
    /// closed, says so as it does when it cannot be opened; any other leaves the open folder as it is.
    /// `unavailableReason` is not asked: it reads the folder.
    private func pickedFolderDidNotAnswer(path: String, serial: UInt64) {
        guard isNewestRoot(serial) else { return }
        if authorizedRoot == nil, path == state.settings.rootPath, validatedIdentity != nil {
            rootUnavailable(.folderNotReachable)
        } else {
            state.courses.rootError = RootOwnershipMessages.unavailable(.folderNotReachable)
            settleRootChange()
            publish([.courses], rejection: nil)
        }
    }

    private func finishResolveRoot(serial: UInt64, result: Result<AccessibleRoot, any Error>, confirmation: RootConfirmation?) async {
        switch result {
        case .success(let root):
            var root = root
            if let confirmation {
                guard let confirmed = confirmedRoot(root, for: confirmation, serial: serial) else { return }
                root = confirmed
            }
            await adopt(root, serial: serial, confirmation: confirmation)
        case .failure(let error):
            rootFailed(serial: serial, error: error)
        }
    }

    /// A confirmation is about the folder that was shown, wherever it is now. `nil` when `root` is not
    /// it, after saying so.
    private func confirmedRoot(_ root: AccessibleRoot, for confirmation: RootConfirmation, serial: UInt64) -> AccessibleRoot? {
        // The question must still be open, and asked of the account signed in now.
        guard isNewestRoot(serial), let pending = ownership.pending, pending.confirmation == confirmation,
              pending.identity == validatedIdentity else { return nil }
        let same = pending.folder.map { FileStore.directoryIdentity(atPath: root.path) == $0 } ?? (root.path == confirmation.path)
        guard same else {
            // Another folder under the path on screen is a new question about that one.
            if root.path == confirmation.path {
                state.courses.rootError = CourseMessages.rootUnusable
                askConfirmation(
                    confirmation.reason, path: confirmation.path, identity: pending.identity,
                    folder: FileStore.directoryIdentity(atPath: root.path))
            } else {
                rootFailed(serial: serial, error: nil)
            }
            return nil
        }
        var result = root
        // The configured folder moved: its records are found by the stored path and move with it.
        if root.path != confirmation.path, root.legacyPath == nil, confirmation.path == state.settings.rootPath {
            result.legacyPath = confirmation.path
        }
        return result
    }

    /// The root belongs to the installation, not to an account: only a newer `.setRoot` or a
    /// shutdown makes a result stale.
    private func isNewestRoot(_ serial: UInt64) -> Bool {
        guard serial == courseRuntime.rootSerial, !state.isShutDown else {
            platform.log.log(.info, "stale root change discarded")
            return false
        }
        return true
    }

    /// A folder other than the current one is not adopted over a run, choice or move: the current
    /// one is kept until the operation finishes, as 4.0.x `useRoot` does for a run (#167).
    private func path(_ path: String, wouldInterrupt current: String?) -> Bool {
        guard path != current, state.sync.isActive || choiceRuntime.task != nil || state.isMovingFolders else { return false }
        platform.log.log(.info, "root change discarded: a folder operation is active")
        state.courses.rootError = SyncCopy.folderBusy
        settleRootChange()
        publish([.courses], rejection: nil)
        return true
    }

    private func rootFailed(serial: UInt64, error: (any Error)?) {
        guard isNewestRoot(serial) else { return }
        if !(error is CancellationError) {
            state.courses.rootError = switch error {
            case let refusal as RootRefusal: refusal.message
            case is RootOperationGateError: SyncCopy.folderBusy
            default: CourseMessages.rootUnusable
            }
        }
        settleRootChange()
        publish([.courses], rejection: nil)
    }

    /// Classifies `root` and only then registers, recovers and adopts it (#581). Without a validated
    /// identity nothing is read or written: the path is kept and adopted once an identity is validated.
    /// An identity that changes meanwhile starts over, except for a confirmation, which was the old one's.
    func adopt(_ picked: AccessibleRoot, serial: UInt64, confirmation: RootConfirmation?) async {
        guard isNewestRoot(serial), let store = platform.courseScopes else { return }
        // A run or choice may have started while the folder was being resolved.
        if path(picked.path, wouldInterrupt: state.settings.rootPath) { return }
        guard let identity = validatedIdentity else {
            guard confirmation == nil else { return }
            await useUnverifiedRoot(picked)
            return
        }
        func unchanged() -> Bool { validatedIdentity == identity && serial == courseRuntime.rootSerial && !state.isShutDown }
        func again() async {
            if confirmation == nil { await adopt(picked, serial: serial, confirmation: nil) }
        }
        let stillValid: @Sendable () async -> Bool = { [weak self] in await self?.validatedIdentity == identity }
        var root = picked
        // A refusal shows on the configured folder also when it was picked under another spelling.
        func shown(_ resolved: String) -> String { picked.path == state.settings.rootPath ? picked.path : resolved }
        do {
            root = try await store.canonicalRoot(for: picked)
            guard unchanged() else { return await again() }
            let access = try await store.classifyRoot(root, owner: identity.owner)
            guard unchanged() else { return await again() }
            switch access {
            case .owned:
                break
            case .unregistered:
                let created = try await store.createOwnedRoot(
                    root, owner: identity.owner, requireEmpty: confirmation == nil, stillValid: stillValid)
                guard unchanged() else { return await again() }
                if created == nil {
                    guard confirmation == nil else { return rootFailed(serial: serial, error: nil) }
                    return askConfirmation(
                        .folderNotEmpty, path: shown(root.path), identity: identity, folder: FileStore.directoryIdentity(atPath: root.path))
                }
            case .unowned(let id):
                if contradicts(rootID: id, identity) { return refuseRoot(.conflictingEvidence, path: shown(root.path)) }
                guard confirmation != nil || (id == state.settings.rootID && matchesLegacyCandidate(rootID: id, identity)) else {
                    return askConfirmation(
                        .unownedRecords, path: shown(root.path), identity: identity, folder: FileStore.directoryIdentity(atPath: root.path))
                }
                let bound = try await store.bindRoot(id: id, owner: identity.owner, stillValid: stillValid)
                guard unchanged() else { return await again() }
                guard bound == .owned(id) else { return refuseRoot(.differentOwner, path: shown(root.path)) }
            case .differentOwner:
                return refuseRoot(.differentOwner, path: shown(root.path))
            case .ambiguous:
                return refuseRoot(.unusable, path: shown(root.path))
            }
            // Ownership is established: register (path and bookmark) and recover.
            guard !intake.isClosing else { return }
            let id: UUID
            var blocked = false
            do {
                id = try await store.adoptRoot(root)
            } catch let unresolved as RootRecoveryUnresolved {
                guard unchanged() else { return await again() }
                // The configured folder is opened blocked, so it can be retried; another one is not taken.
                let configured = unresolved.rootID == state.settings.rootID
                    || (state.settings.rootID == nil && shown(root.path) == state.settings.rootPath)
                guard configured else {
                    state.courses.rootError = RootOwnershipMessages.unfinishedFolder
                    settleRootChange()
                    return publish([.courses], rejection: nil)
                }
                (id, blocked) = (unresolved.rootID, true)
            }
            ownership.recoveredRoots.insert(id)
            let recorded = try await store.rootOwner(rootID: id)
            guard unchanged() else { return await again() }
            guard recorded == identity.owner else { return refuseRoot(.unusable, path: shown(root.path)) }
            await useOwnedRoot(path: root.path, id: id, identity: identity, blocked: blocked)
        } catch {
            guard unchanged() else { return await again() }
            // A folder already open stays open. The configured one, closed, says why it could not be
            // opened and is tried again at the next refresh, run or retry.
            if authorizedRoot == nil, shown(root.path) == state.settings.rootPath, !(error is CancellationError), !(error is RootOperationGateError) {
                let fallback: RootUnavailableReason = error is SyncDatabaseError ? .databaseUnavailable : .recoveryFailed
                rootUnavailable(Self.unavailableReason(error, path: root.path, otherwise: fallback))
            } else {
                rootFailed(serial: serial, error: error)
            }
        }
    }

    private func useUnverifiedRoot(_ root: AccessibleRoot) async {
        // Choosing the folder already configured, also under an earlier spelling, changes nothing.
        guard root.path != state.settings.rootPath,
              root.legacyPath == nil || root.legacyPath != state.settings.rootPath else {
            settleRootChange()
            publish([.status], rejection: nil)
            return
        }
        await switchRoot(path: root.path, to: nil)
    }

    private func useOwnedRoot(path: String, id: UUID, identity: ValidatedIdentity, blocked: Bool) async {
        if self.path(path, wouldInterrupt: state.settings.rootPath) { return }
        if path == state.settings.rootPath {
            // Chosen before an identity was validated: the folder only gets its id. Nothing ran on
            // it, so nothing is dropped, and whoever is validating goes on with it.
            let unnamed = state.settings.rootID == nil
            if unnamed || state.settings.rootID == id {
                var events: [EngineEvent] = [.courses]
                if unnamed, updateSettings([.rootID(id)]) { events.append(.settings) }
                if blocked { state.courses.recoveryBlocked = true }
                if authorizedRoot != nil {
                    refreshModuleMoves()
                    settleRootChange()
                    return publish(events, rejection: nil)
                }
                let opened = await openRoot(id: id, path: path, identity: identity)
                settleRootChange()
                publish(events, rejection: nil)
                if opened, !unnamed { await rootWasAuthorized() }
                return
            }
        }
        await switchRoot(path: path, to: (id, identity), blocked: blocked)
    }

    /// Makes `path` the configured folder. `owned` is `nil` for a folder no identity has been checked
    /// against yet. The previous folder's database records and files are left as they are.
    private func switchRoot(path: String, to owned: (id: UUID, identity: ValidatedIdentity)?, blocked: Bool = false) async {
        var events: [EngineEvent] = [.courses]
        ownership.grant = nil
        ownership.readGrant = nil
        // The new root starts a new epoch first: anything still running for the old one is dropped.
        state.courses.rootEpoch += 1
        replaceDroppedCourseRefresh()
        courseRuntime.refreshSerial += 1
        state.courses.isLoading = false
        courseRuntime.folders = [:]
        state.courses.renameErrors = [:]
        state.courses.recoveryBlocked = blocked
        // The old folder's choices are not the new folder's (the new one's are read by restoreSyncResult).
        purgeChoices()
        // The page on screen stays open: its files are read from the new folder once that is adopted.
        let openCourseID = materialsRuntime.openCourseID
        purgeMaterials()
        materialsRuntime.openCourseID = openCourseID
        retireOrganize()
        closeModuleFolders()
        // The old folder's result and announcements are not the new folder's (#457, #410).
        state.sync.excludedUpdates = []
        runtime.excludedStamp = nil
        runtime.lastSaved = nil
        dropSyncResult()
        if updateSettings([.rootPath(path), .rootID(owned?.id)]) { events.append(.settings) }
        let adopted = courseStamp
        var refreshAfter = false
        if case .saved = state.courses.freshness {
            // Only a list Moodle confirmed may create the new folder's records (#98): the saved one is
            // set aside and Moodle's list is loaded instead.
            setAsideList()
            refreshAfter = true
        }
        if let owned {
            let confirmed = state.courses.freshness == .current ? courseRuntime.list : []
            // Course changes wait while the records are restored: the awaits below let other commands in.
            courseRuntime.adoptingRoot = true
            let opened = await openRoot(id: owned.id, path: path, identity: owned.identity)
            courseRuntime.adoptingRoot = false
            guard isCurrent(adopted) else {
                settleRootChange()
                publish(events, rejection: nil)
                return
            }
            if !confirmed.isEmpty {
                if opened {
                    // The saved list names its folder: saved again for this one.
                    if let token = (try? platform.credentials.load()) ?? nil { saveConfirmedCourseList(confirmed, token: token) }
                } else {
                    // Its records could not be read: Moodle's list is loaded again.
                    setAsideList()
                    refreshAfter = true
                }
            }
        }
        rebuildCourseSnapshot()
        refreshOpenMaterials()
        if refreshAfter { events.append(contentsOf: beginRefresh().extra) }
        settleRootChange()
        publish(events, rejection: nil)
        // The new folder's own saved result, if it has one.
        await restoreSyncResult()
    }

    private func setAsideList() {
        courseRuntime.list = []
        state.courses.freshness = .unknown
        state.courses.courses = []
    }
}
