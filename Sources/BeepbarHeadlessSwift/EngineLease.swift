// The engine slot outlives `destroy` for as long as anything can still write the data directory (#463).
// Engine tasks capture the adapters they write through (settings, course scopes, root access, sync runner,
// saved course list), so each adapter holds the slot's lease: the slot frees when the last one is gone.

import BeepbarCore
import BeepbarEngine
import Foundation

/// Releases the slot when its last holder lets go. Holds nothing but the slot, so it cannot form a cycle.
@_spi(Testing) public final class EngineSlotLease: Sendable {
    private let slot: EngineSlot

    public init(_ slot: EngineSlot) { self.slot = slot }

    deinit { slot.release() }
}

/// A resource and the lease. The resource is let go first, so its files are closed before the slot frees
/// (Swift destroys stored properties only after `deinit` returns, in no promised order).
@_spi(Testing) public final class Leased<Value: Sendable>: @unchecked Sendable {
    /// One element until `deinit`; an array only so it can be emptied there.
    private var held: [Value]
    private let lease: EngineSlotLease

    public init(_ value: Value, _ lease: EngineSlotLease) {
        held = [value]
        self.lease = lease
    }

    var value: Value { held[0] }

    deinit { held.removeAll() }
}

/// The settings store writes through this, its last write included (its `deinit` runs before its
/// properties are released).
final class LeasedSettingsFile: SettingsFile {
    private let file: Leased<any SettingsFile>

    init(_ file: any SettingsFile, _ lease: EngineSlotLease) { self.file = Leased(file, lease) }

    func read() throws -> Data? { try file.value.read() }
    func replace(with data: Data) throws { try file.value.replace(with: data) }
    func moveAsideCorrupt() throws { try file.value.moveAsideCorrupt() }
}

struct LeasedCourseScopes: CourseScopeStore {
    let store: Leased<any CourseScopeStore>

    func adoptRoot(_ root: AccessibleRoot) async throws -> UUID { try await store.value.adoptRoot(root) }
    func scopes(rootID: UUID) async throws -> [SyncScope] { try await store.value.scopes(rootID: rootID) }
    func upsertScope(_ scope: SyncScope) async throws { try await store.value.upsertScope(scope) }
    func renameFolder(rootPath: String, rootID: UUID, courseID: Int64, from: String, to: String) async throws {
        try await store.value.renameFolder(rootPath: rootPath, rootID: rootID, courseID: courseID, from: from, to: to)
    }
    func hasPendingFolderRename(rootID: UUID) async -> Bool { await store.value.hasPendingFolderRename(rootID: rootID) }
    func disableAllScopes(rootID: UUID) async throws { try await store.value.disableAllScopes(rootID: rootID) }
}

struct LeasedRootAccess: RootAccess {
    let access: Leased<any RootAccess>

    func resolve(pickedPath: String) async throws -> AccessibleRoot { try await access.value.resolve(pickedPath: pickedPath) }
}

struct LeasedSyncRunner: SyncRunner {
    let runner: Leased<any SyncRunner>

    func prepare() async throws { try await runner.value.prepare() }
    func synchronize(_ request: SyncRunRequest, progress: @escaping @Sendable (SyncProgress) async -> Void) async throws -> SyncProgress {
        try await runner.value.synchronize(request, progress: progress)
    }
    func pendingChoices(rootID: UUID) async throws -> PendingChoiceCounts { try await runner.value.pendingChoices(rootID: rootID) }
    func acknowledgeExcludedUpdates(_ updates: [ExcludedUpdate], rootID: UUID) async throws {
        try await runner.value.acknowledgeExcludedUpdates(updates, rootID: rootID)
    }
    func resolveConflict(id: UUID, resolution: ConflictResolution, rootPath: String) async throws -> Bool {
        try await runner.value.resolveConflict(id: id, resolution: resolution, rootPath: rootPath)
    }
    func resolveChange(id: UUID, action: RemoteChangeAction, rootID: UUID, rootPath: String) async throws -> RemoteChangeOutcome {
        try await runner.value.resolveChange(id: id, action: action, rootID: rootID, rootPath: rootPath)
    }
    func recover(rootID: UUID, rootPath: String) async throws -> [SyncScope] { try await runner.value.recover(rootID: rootID, rootPath: rootPath) }
    func hasPendingModuleMoves(rootID: UUID) async -> Bool { await runner.value.hasPendingModuleMoves(rootID: rootID) }
    func abandonPendingModuleMoves(rootID: UUID, rootPath: String) async throws {
        try await runner.value.abandonPendingModuleMoves(rootID: rootID, rootPath: rootPath)
    }
}
