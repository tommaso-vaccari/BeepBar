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
}
