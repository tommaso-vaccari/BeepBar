import BeepbarCore
import Foundation

/// `CourseScopeStore` over the Core sync database. The gate is the one every root operation shares
/// (the runs of #457 take it too), so the host passes the same instance to both.
public struct SyncDatabaseCourseScopes: CourseScopeStore {
    private let database: SyncDatabase
    private let gate: RootOperationGate

    /// Internal: a host gets it from `EngineRootServices`, which shares the one gate with the runner.
    init(database: SyncDatabase, gate: RootOperationGate) {
        self.database = database
        self.gate = gate
    }

    public func adoptRoot(_ root: AccessibleRoot) async throws -> UUID {
        let url = URL(fileURLWithPath: root.path)
        _ = try FileStore(root: url)
        // A root registered before paths were resolved is still found by the path it was picked with.
        let existing = try await database.rootID(canonicalPath: root.path)
        var legacy: UUID?
        if existing == nil, let picked = root.legacyPath, picked != root.path { legacy = try await database.rootID(canonicalPath: picked) }
        let id = existing ?? legacy ?? UUID()
        try await database.registerRoot(id: id, canonicalPath: root.path, securityBookmark: root.bookmark)
        let report = try await gate.withLease(.recovering, waitingForMaterialsListing: true) {
            try await RecoveryCoordinator(rootID: id, database: database, fileStore: try FileStore(root: url)).recover()
        }
        guard report.unresolved.isEmpty else { throw SyncDatabaseError.execution }
        return id
    }

    public func scopes(rootID: UUID) async throws -> [SyncScope] { try await database.scopes(rootID: rootID) }

    public func upsertScope(_ scope: SyncScope) async throws { try await database.upsertScope(scope) }

    public func renameFolder(rootPath: String, rootID: UUID, courseID: Int64, from: String, to: String) async throws {
        let renamer = CourseFolderRenamer(database: database, fileStore: try FileStore(root: URL(fileURLWithPath: rootPath)), gate: gate)
        try await renamer.rename(rootID: rootID, courseID: courseID, from: from, to: to)
    }

    public func hasPendingFolderRename(rootID: UUID) async -> Bool {
        (try? await database.pendingScopeMoves(rootID: rootID).isEmpty) == false
    }

    public func disableAllScopes(rootID: UUID) async throws { try await database.disableAllScopes(rootID: rootID) }
}

// MARK: `.setRoot`

extension BeepbarEngine {
    /// `.setRoot(path)`: resolves the picked path through `RootAccess`, registers and recovers the
    /// folder in the database (off the actor), then adopts it. A newer `.setRoot` supersedes an older
    /// one still running (`rootSerial`). Refused (`.busy`) while a run is active, as 4.0.x `chooseRoot` does.
    func beginSetRoot(_ path: String) -> CourseOutcome {
        guard let access = platform.rootAccess, let store = platform.courseScopes else { return .rejected(.unsupported) }
        guard state.courses.renamingCourseID == nil, !state.sync.isActive, choiceRuntime.task == nil, !state.isMovingFolders else { return .rejected(.busy) }
        courseRuntime.rootSerial += 1
        let serial = courseRuntime.rootSerial
        state.courses.rootError = nil
        // One adoption at a time: two recoveries of the root gate would collide as busy.
        let previous = courseRuntime.rootTask
        courseRuntime.rootTask = Task { [weak self] in
            await previous?.value
            let result: Result<(AccessibleRoot, UUID), any Error>
            do {
                let root = try await access.resolve(pickedPath: path)
                result = .success((root, try await store.adoptRoot(root)))
            } catch {
                result = .failure(error)
            }
            await self?.finishSetRoot(serial: serial, result: result)
        }
        return CourseOutcome()
    }

    private func finishSetRoot(serial: UInt64, result: Result<(AccessibleRoot, UUID), any Error>) async {
        // The root belongs to the installation, not to an account: only a newer `.setRoot` or a
        // shutdown makes this result stale.
        guard serial == courseRuntime.rootSerial, !state.isShutDown else {
            platform.log.log(.info, "stale root change discarded")
            return
        }
        // A run or choice may have started while registration was awaiting Core. Keep the
        // current folder until the operation finishes, as 4.0.x `useRoot` does for a run (#167).
        guard !state.sync.isActive, choiceRuntime.task == nil, !state.isMovingFolders else {
            platform.log.log(.info, "root change discarded: a folder operation is active")
            state.courses.rootError = SyncCopy.folderBusy
            publish([.courses], rejection: nil)
            return
        }
        guard case .success(let (root, id)) = result else {
            if !(result.error is CancellationError) {
                state.courses.rootError = result.error is RootOperationGateError ? SyncCopy.folderBusy : CourseMessages.rootUnusable
            }
            publish([.courses], rejection: nil)
            return
        }
        guard root.path != state.settings.rootPath || id != state.settings.rootID else {
            publish([.status], rejection: nil)
            return
        }
        var events: [EngineEvent] = [.courses]
        // The new root starts a new epoch first: anything still running for the old one is dropped.
        state.courses.rootEpoch += 1
        courseRuntime.refreshSerial += 1
        courseRuntime.folders = [:]
        state.courses.isLoading = false
        state.courses.renameErrors = [:]
        state.courses.recoveryBlocked = false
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
        if updateSettings([.rootPath(root.path), .rootID(id)]) { events.append(.settings) }
        let adopted = courseStamp
        var refreshAfter = false
        if case .saved = state.courses.freshness {
            // Only a list Moodle confirmed may create the new folder's records (#98): the saved one is
            // set aside and Moodle's list is loaded instead.
            setAsideList()
            refreshAfter = true
        } else if state.courses.freshness == .current, !courseRuntime.list.isEmpty {
            let confirmed = courseRuntime.list
            // Course changes wait while the records are restored: the awaits below let other commands in.
            courseRuntime.adoptingRoot = true
            do {
                if try await restoreScopes(for: confirmed, stamp: adopted) { events.append(.settings) }
                courseRuntime.adoptingRoot = false
            } catch {
                courseRuntime.adoptingRoot = false
                guard isCurrent(adopted) else {
                    publish(events, rejection: nil)
                    return
                }
                // The root was adopted; only its records could not be read. An unfinished rename blocks
                // course changes (#459); otherwise the list is set aside and Moodle's is loaded again.
                if error is PendingCourseFolderRenameError {
                    state.courses.recoveryBlocked = true
                    refreshModuleMoves()
                } else {
                    setAsideList()
                    refreshAfter = true
                }
            }
            guard isCurrent(adopted) else {
                publish(events, rejection: nil)
                return
            }
            // The saved list names its folder: saved again for this one.
            if !refreshAfter, let token = (try? platform.credentials.load()) ?? nil { saveConfirmedCourseList(confirmed, token: token) }
        }
        rebuildCourseSnapshot()
        refreshOpenMaterials()
        if refreshAfter { events.append(contentsOf: beginRefresh().extra) }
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

private extension Result {
    var error: Failure? { if case .failure(let e) = self { e } else { nil } }
}
