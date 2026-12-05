import Foundation

/// Completes a change of layout from its journal (sync rules §3.2), the same way a module move
/// is completed: each file still at its old place, with the identity it had, moves; a file
/// already at its new place is done; anything else stops the move without touching a file.
enum LayoutMoveRecovery {
    /// Returns `false`, having committed nothing, when a file is neither where it was nor where
    /// it goes; `abandon` then settles the baselines from the disk.
    /// `progress` gets (files settled, files to settle) after each one (the Organize sheet's bar).
    static func recover(_ move: PendingLayoutMove, database: SyncDatabase, fileStore: FileStore, progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> Bool {
        let total = move.files.filter { $0.oldPath != $0.newPath }.count
        var settled = 0
        for file in move.files where file.oldPath != file.newPath {
            let source = try await fileStore.regularFileIdentity(file.oldPath)
            let destination = try await fileStore.regularFileIdentity(file.newPath)
            switch file.source {
            case .missing:
                // A tracked file missing from disk: only its baseline moves, if nothing took
                // either place meanwhile.
                guard source == nil, destination == nil else { return false }
            case .present(let expected):
                let identity = DirectoryIdentity(device: expected.device, inode: expected.inode)
                switch (source, destination) {
                case (identity, nil):
                    // Contents are not compared: the file may be edited, and is moved as it is.
                    try await fileStore.moveRegularFilePreservingCurrentContents(from: file.oldPath, to: file.newPath, expected: expected)
                    guard try await fileStore.regularFileIdentity(file.newPath) == identity else { return false }
                case (nil, identity):
                    break
                default:
                    return false
                }
            }
            settled += 1
            progress?(settled, total)
        }
        try await database.commitLayoutMove(move)
        // Old folders left empty go; never the course folder, never a folder with something in it.
        for file in move.files where file.oldPath != file.newPath {
            try? await fileStore.removeEmptyParentDirectories(of: file.oldPath)
        }
        return true
    }

    /// Gives up on a move `recover` cannot finish, touching no file: each baseline follows its
    /// file by identity, a file found at neither end loses its baseline (it is downloaded again,
    /// never written over something else), and the course keeps its previous layout.
    static func abandon(_ move: PendingLayoutMove, database: SyncDatabase, fileStore: FileStore) async throws {
        var actual: [String: RelativePath?] = [:]
        for file in move.files where file.oldPath != file.newPath {
            guard case .present(let expected) = file.source else { continue }
            let identity = DirectoryIdentity(device: expected.device, inode: expected.inode)
            if try await fileStore.regularFileIdentity(file.oldPath) == identity { actual[file.remoteID] = .some(file.oldPath) }
            else if try await fileStore.regularFileIdentity(file.newPath) == identity { actual[file.remoteID] = .some(file.newPath) }
            else { actual[file.remoteID] = .some(nil) }
        }
        try await database.commitLayoutMove(move, actualPaths: actual)
    }

    /// Settles every journaled change of layout of the root: at launch, and before a sync.
    /// Returns the ids of moves given up.
    @discardableResult
    static func recoverAll(rootID: UUID, database: SyncDatabase, fileStore: FileStore) async throws -> [UUID] {
        var abandoned: [UUID] = []
        for move in try await database.pendingLayoutMoves(rootID: rootID) {
            if try await recover(move, database: database, fileStore: fileStore) { continue }
            try await abandon(move, database: database, fileStore: fileStore)
            abandoned.append(move.id)
        }
        return abandoned
    }
}
