import BeepbarCore
import Foundation

/// The sync database's side of the courses slice: root registration, per-course scopes (folder name
/// and selection) and the folder rename. `SyncDatabaseCourseScopes` is the production one.
public protocol CourseScopeStore: Sendable {
    /// Registers `root` (reusing the id already registered for its path) and recovers anything
    /// left pending in it; throws when it cannot be used. Returns the root's id.
    func adoptRoot(_ root: AccessibleRoot) async throws -> UUID
    func scopes(rootID: UUID) async throws -> [SyncScope]
    func upsertScope(_ scope: SyncScope) async throws
    /// Renames the course's folder on disk and in the database (`CourseFolderRenamer`). Throws
    /// `PendingCourseFolderRenameError` when an earlier rename of this root is still unfinished.
    func renameFolder(rootPath: String, rootID: UUID, courseID: Int64, from: String, to: String) async throws
    /// An unfinished folder rename exists for `rootID`.
    func hasPendingFolderRename(rootID: UUID) async -> Bool
    /// Disables every scope of the root and forgets its exclusions (a site change).
    func disableAllScopes(rootID: UUID) async throws

    // MARK: Ownership (#581). The defaults throw: a store that does not implement them opens no folder.

    /// `root` under the path it is registered with, when it is the same folder spelled another way
    /// (case, trailing separator, an alias above it). Read only, and called before any other
    /// question about a picked folder. Throws when it cannot be a sync root, e.g. a symlink.
    func canonicalRoot(for root: AccessibleRoot) async throws -> AccessibleRoot
    /// What the database records about `root` as seen by `owner`. Read only.
    func classifyRoot(_ root: AccessibleRoot, owner: SyncRootOwner?) async throws -> SyncRootAccess
    /// The recorded owner, `nil` when none or when `rootID` is not registered.
    func rootOwner(rootID: UUID) async throws -> SyncRootOwner?
    /// Registers `root` with `owner`. `nil`, writing nothing, when it is already registered, when
    /// `stillValid` says no right before the write, or when `requireEmpty` and the folder is not
    /// verifiably empty under the root-operation gate (system clutter aside).
    func createOwnedRoot(
        _ root: AccessibleRoot, owner: SyncRootOwner, requireEmpty: Bool, stillValid: @Sendable () async -> Bool
    ) async throws -> UUID?
    /// Records the owner of a registered root that has none. `nil`, writing nothing, when
    /// `stillValid` says no right before the write.
    func bindRoot(id: UUID, owner: SyncRootOwner, stillValid: @Sendable () async -> Bool) async throws -> SyncRootAccess?
}

/// An ownership operation the store does not implement.
public struct RootOwnershipUnsupportedError: Error, Equatable {
    public init() {}
}

extension CourseScopeStore {
    public func classifyRoot(_ root: AccessibleRoot, owner: SyncRootOwner?) async throws -> SyncRootAccess {
        throw RootOwnershipUnsupportedError()
    }
    public func rootOwner(rootID: UUID) async throws -> SyncRootOwner? { throw RootOwnershipUnsupportedError() }
    public func createOwnedRoot(
        _ root: AccessibleRoot, owner: SyncRootOwner, requireEmpty: Bool, stillValid: @Sendable () async -> Bool
    ) async throws -> UUID? {
        throw RootOwnershipUnsupportedError()
    }
    public func bindRoot(id: UUID, owner: SyncRootOwner, stillValid: @Sendable () async -> Bool) async throws -> SyncRootAccess? {
        throw RootOwnershipUnsupportedError()
    }
}
