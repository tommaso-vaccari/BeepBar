import Foundation

/// A tracked file found at another place in its course folder, after the user renamed or moved
/// it in Finder or Explorer (sync rules §1.2). Committing it writes nothing on disk.
public struct DetectedLocalMove: Sendable, Equatable {
    public let remoteID: String
    public let from: RelativePath
    public let to: RelativePath
    public let identity: DirectoryIdentity
    public let userPlacement: UserPlacement?

    public init(remoteID: String, from: RelativePath, to: RelativePath, identity: DirectoryIdentity, userPlacement: UserPlacement?) {
        self.remoteID = remoteID
        self.from = from
        self.to = to
        self.identity = identity
        self.userPlacement = userPlacement
    }
}

/// A module folder implied by a folder the user renamed (decision D3): every tracked file of the
/// module is now in `folder`, relative to the course folder.
public struct ModuleFolderChange: Sendable, Equatable {
    public let courseID: Int64
    public let moduleID: Int64
    public let folder: String
    public let moduleName: String

    public init(courseID: Int64, moduleID: Int64, folder: String, moduleName: String) {
        self.courseID = courseID
        self.moduleID = moduleID
        self.folder = folder
        self.moduleName = moduleName
    }
}

/// A rename or move made from BeepBar, journaled before the file is renamed (§1.4).
///
/// The journal records the file's identity rather than its contents: a rename never changes
/// contents, and the file may well be edited ("Modifiche tue"), so only identity tells it apart.
public struct PendingLocalMove: Sendable, Equatable {
    public enum Origin: String, Sendable, Equatable {
        /// Rinomina, Sposta in.
        case app
        /// ⌘Z of one of those.
        case undo
    }

    public let remoteID: String
    public let from: RelativePath
    public let to: RelativePath
    public let identity: DirectoryIdentity
    /// The placement the baseline gets once the file is at `to`.
    public let userPlacement: UserPlacement?
    public let origin: Origin

    public init(remoteID: String, from: RelativePath, to: RelativePath, identity: DirectoryIdentity, userPlacement: UserPlacement?, origin: Origin) {
        self.remoteID = remoteID
        self.from = from
        self.to = to
        self.identity = identity
        self.userPlacement = userPlacement
        self.origin = origin
    }
}

/// Settles renames and moves made from BeepBar that a crash interrupted (§1.5), from what is on
/// disk, writing no file:
/// - the file (same identity) is still at `from`: the rename did not happen, the row goes;
/// - it is at `to`: the baseline goes there, edited or not;
/// - it is in neither place: the baseline stays as it is and the row goes; the next sync's usual
///   rules apply (recognition by identity, then download again).
///
/// A path that cannot be read, or a commit the database refuses while the baseline is still at
/// `from`, keeps its row and fails recovery, so a transient error never drops a rename that
/// happened (the same rule as `RemoteMoveJournal`, R-004). Every row is settled before that
/// error is reported.
enum LocalMoveJournal {
    static func recover(rootID: UUID, database: SyncDatabase, fileStore: FileStore) async throws {
        let pending = try await database.pendingLocalMoves(rootID: rootID)
        guard !pending.isEmpty else { return }
        var unreadable: Error?
        for move in pending {
            let atDestination: DirectoryIdentity?
            let atSource: DirectoryIdentity?
            do {
                atDestination = try await identity(at: move.to, fileStore: fileStore)
                atSource = try await identity(at: move.from, fileStore: fileStore)
            } catch {
                unreadable = unreadable ?? error
                continue
            }
            // Only the letter case changed: on a disk that ignores case both names reach the
            // same file, so the disk cannot tell whether the rename happened; the new spelling is
            // committed, which changes nothing but the name shown.
            let caseOnly = move.from.comparisonKey == move.to.comparisonKey
            if (caseOnly || atSource != move.identity), atDestination == move.identity {
                do { try await database.commitLocalMove(rootID: rootID, move) }
                catch {
                    // Only a commit that cannot apply drops the row: the baseline is already at
                    // `to` (only the row's removal was lost) or no longer at `from` (it went
                    // with the file or elsewhere; committing could never succeed and would block
                    // every sync). With the baseline still at `from` the failure was the
                    // database's own (a full disk, a lock): the row stays, so the rename that
                    // did happen is committed by the next recovery instead of the file being
                    // downloaded again (review of #362).
                    let baseline = try await database.baseline(rootID: rootID, remoteID: move.remoteID)
                    if baseline?.relativePath == move.from {
                        unreadable = unreadable ?? error
                    } else {
                        try await database.discardLocalMove(rootID: rootID, remoteID: move.remoteID)
                    }
                }
            } else {
                try await database.discardLocalMove(rootID: rootID, remoteID: move.remoteID)
            }
        }
        if let unreadable { throw unreadable }
    }

    /// The identity of the regular file at `path`, `nil` when there is none. Something else
    /// there (a folder) is not the journaled file either, and must not block recovery forever.
    static func identity(at path: RelativePath, fileStore: FileStore) async throws -> DirectoryIdentity? {
        do { return try await fileStore.regularFileIdentity(path) }
        catch FileStoreError.ioFailure {
            if try await fileStore.existingRegularFiles([path]).isEmpty, try await fileStore.destinationIsOccupied(path) { return nil }
            throw FileStoreError.ioFailure
        }
    }
}
