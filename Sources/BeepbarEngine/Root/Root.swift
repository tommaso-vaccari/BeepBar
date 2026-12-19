import BeepbarCore
import Foundation

/// `CourseScopeStore` over the Core sync database. The gate is the one every root operation shares
/// (the runs of #457 take it too), so the host passes the same instance to both.
public struct SyncDatabaseCourseScopes: CourseScopeStore {
    private let database: SyncDatabase
    private let gate: RootOperationGate

    public init(database: SyncDatabase, gate: RootOperationGate) {
        self.database = database
        self.gate = gate
    }

    public func adoptRoot(_ root: AccessibleRoot) async throws -> UUID {
        let url = URL(fileURLWithPath: root.path)
        _ = try FileStore(root: url)
        let id = try await database.rootID(canonicalPath: root.path) ?? UUID()
        try await database.registerRoot(id: id, canonicalPath: root.path, securityBookmark: root.bookmark)
        let report = try await gate.withLease(.recovering) {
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
}

// MARK: `.setRoot`

extension BeepbarEngine {
    /// `.setRoot(path)`: resolves the picked path through `RootAccess`, registers and recovers the
    /// folder in the database (off the actor), then adopts it. A newer `.setRoot` supersedes an older
    /// one still running. #457 adds the "sync active" refusal (`.busy`).
    func beginSetRoot(_ path: String) -> CourseOutcome {
        guard let access = platform.rootAccess, let store = platform.courseScopes else { return .rejected(.unsupported) }
        guard state.courses.renamingCourseID == nil else { return .rejected(.busy) }
        courseRuntime.rootSerial += 1
        let serial = courseRuntime.rootSerial
        let stamp = courseStamp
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
            await self?.finishSetRoot(serial: serial, stamp: stamp, result: result)
        }
        return CourseOutcome()
    }

    private func finishSetRoot(serial: UInt64, stamp: CourseStamp, result: Result<(AccessibleRoot, UUID), any Error>) async {
        guard serial == courseRuntime.rootSerial, !state.isShutDown, stamp.account == state.account.accountEpoch else {
            platform.log.log(.info, "stale root change discarded")
            return
        }
        guard case .success(let (root, id)) = result else {
            if !(result.error is CancellationError) { state.courses.rootError = CourseMessages.rootUnusable }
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
        if updateSettings([.rootPath(root.path), .rootID(id)]) { events.append(.settings) }
        let adopted = courseStamp
        let wasSaved: Bool
        if case .saved = state.courses.freshness { wasSaved = true } else { wasSaved = false }
        if wasSaved {
            // Only a list Moodle confirmed may create the new folder's records (#98): the saved one is
            // set aside and Moodle's list is loaded instead.
            courseRuntime.list = []
            state.courses.freshness = .unknown
            state.courses.courses = []
            let outcome = beginRefresh()
            events.append(contentsOf: outcome.extra)
        } else if state.courses.freshness == .current, !courseRuntime.list.isEmpty {
            let confirmed = courseRuntime.list
            do {
                if try await restoreScopes(for: confirmed, stamp: adopted) { events.append(.settings) }
            } catch {
                state.courses.rootError = CourseMessages.rootUnusable
            }
            guard isCurrent(adopted) else { return }
            // The saved list names its folder: saved again for this one.
            if let token = (try? platform.credentials.load()) ?? nil { saveConfirmedCourseList(confirmed, token: token) }
        }
        rebuildCourseSnapshot()
        publish(events, rejection: nil)
    }
}

private extension Result {
    var error: Failure? { if case .failure(let e) = self { e } else { nil } }
}
