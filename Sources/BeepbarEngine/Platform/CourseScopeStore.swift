import BeepbarCore
import Foundation

/// `adoptRoot` registered the folder, but recovery left work it cannot finish yet.
public struct RootRecoveryUnresolved: Error, Sendable {
    public let rootID: UUID
    public init(rootID: UUID) { self.rootID = rootID }
}

/// The sync database's side of the courses slice: root registration, per-course scopes (folder name
/// and selection) and the folder rename. `SyncDatabaseCourseScopes` is the production one.
public protocol CourseScopeStore: Sendable {
    /// Registers `root` (reusing the id already registered for its path) and recovers anything
    /// left pending in it; throws when it cannot be used, `RootRecoveryUnresolved` when something stays
    /// pending. Returns the root's id.
    func adoptRoot(_ root: AccessibleRoot) async throws -> UUID
    /// The launch recovery of the folder already registered as `rootID` (4.0.x `BootstrapService`):
    /// registers nothing. `false` when something stays unresolved; throws when it could not run.
    func recoverRoot(rootID: UUID, rootPath: String) async throws -> Bool
    func scopes(rootID: UUID) async throws -> [SyncScope]
    func upsertScope(_ scope: SyncScope) async throws
    /// Turns every course of `rootID` off, keeping folder names, directory identities and exclusions.
    /// Does nothing when the root is not registered.
    func disableScopes(rootID: UUID) async throws
    /// Renames the course's folder on disk and in the database (`CourseFolderRenamer`). Throws
    /// `PendingCourseFolderRenameError` when an earlier rename of this root is still unfinished.
    func renameFolder(rootPath: String, rootID: UUID, courseID: Int64, from: String, to: String) async throws
    /// An unfinished folder rename exists for `rootID`.
    func hasPendingFolderRename(rootID: UUID) async -> Bool
    /// Some interrupted operation of `rootID` still waits for recovery. Database only, reads only.
    func hasPendingRecovery(rootID: UUID) async throws -> Bool

    // MARK: Ownership (#581). No defaults: a wrapper that does not forward these must not compile.

    /// `root` under the path it is registered with, when it is the same folder spelled another way
    /// (case, trailing separator, an alias above it). Read only, and called before any other
    /// question about a picked folder. Throws when it cannot be a sync root, e.g. a symlink.
    func canonicalRoot(for root: AccessibleRoot) async throws -> AccessibleRoot
    /// What the database records about `root` as seen by `owner`. Read only.
    func classifyRoot(_ root: AccessibleRoot, owner: SyncRootOwner?) async throws -> SyncRootAccess
    /// The id registered for exactly `rootPath`, `nil` when none. Database only.
    func rootID(rootPath: String) async throws -> UUID?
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
