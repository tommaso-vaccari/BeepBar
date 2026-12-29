import Foundation

/// Completes a change of layout from its journal (sync-behavior §5.1), the same way a module move
/// is completed: each file still at its old place, with the identity it had, moves (and must
/// still have its journaled contents when the edited-file toggle was off); a file
/// already at its new place is done; anything else stops the move without touching a file.
enum LayoutMoveRecovery {
    /// Returns `false`, having committed nothing, when a file is neither where it was nor where
    /// it goes, is open in another program, or a toggle-off file was edited; `abandon` settles baselines from the disk.
    /// `progress` gets (files settled, files to settle) after each one (the Organize sheet's bar).
    static func recover(_ move: PendingLayoutMove, database: SyncDatabase, fileStore: FileStore, progress: (@Sendable (Int, Int) -> Void)? = nil, interruption: (@Sendable (JournalStep) throws -> Void)? = nil) async throws -> Bool {
        // Never allow an in-memory plan to move files without durable crash protection.
        guard try await database.pendingLayoutMoves(rootID: move.rootID).contains(where: { $0.id == move.id }) else { throw ModulePathMigrationError.pendingRecovery }
        let total = move.files.filter { $0.oldPath != $0.newPath }.count
        var settled = 0
        for file in move.files where file.oldPath != file.newPath {
            let source = try await occupantIdentity(file.oldPath, fileStore: fileStore)
            let destination = try await occupantIdentity(file.newPath, fileStore: fileStore)
            switch file.source {
            case .missing:
                // A tracked file missing from disk: only its baseline moves, if nothing took
                // either place meanwhile.
                guard source == nil, destination == nil else { return false }
            case .present(let expected):
                let identity = DirectoryIdentity(device: expected.device, inode: expected.inode)
                switch (source, destination) {
                case (identity, nil):
                    do {
                        if file.requiresUnchangedContents {
                            // One anchored contents check at the point of action (#364). A later
                            // edit stops the batch; abandonment follows every file already moved.
                            do { try await fileStore.moveRegularFile(from: file.oldPath, to: file.newPath, expected: expected) }
                            catch FileStoreError.localChanged { return false }
                        } else {
                            try await fileStore.moveRegularFilePreservingCurrentContents(from: file.oldPath, to: file.newPath, expected: expected)
                        }
                    } catch FileStoreError.fileInUse {
                        // Open in another program (Windows), and nothing moved. Thrown on, it
                        // would fail the sync of every course until the file is closed.
                        return false
                    }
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
        // The entire batch can be on disk while the journal is still pending.
        try interruption?(.filesystemChanged)
        try await database.commitLayoutMove(move)
        // Old folders left empty go; never the course folder, never a folder with something in it.
        for file in move.files where file.oldPath != file.newPath {
            try? await fileStore.removeEmptyParentDirectories(of: file.oldPath)
        }
        return true
    }

    /// Identity of the regular file at `path`; nil when nothing is there. A directory (or any
    /// other non-regular item) is somebody else's: it gets an identity no journaled file has,
    /// so it blocks the move like an occupied destination instead of making the probe throw.
    private static func occupantIdentity(_ path: RelativePath, fileStore: FileStore) async throws -> DirectoryIdentity? {
        do { return try await fileStore.regularFileIdentity(path) }
        catch FileStoreError.ioFailure {
            guard try await fileStore.destinationIsOccupied(path) else { throw FileStoreError.ioFailure }
            return DirectoryIdentity(device: -1, inode: UInt64.max)
        }
    }

    /// Gives up on a move `recover` cannot finish, touching no file: each baseline follows its
    /// file by identity, a file found at neither end loses its baseline (it is downloaded again,
    /// never written over something else), and the course keeps its previous layout.
    static func abandon(_ move: PendingLayoutMove, database: SyncDatabase, fileStore: FileStore) async throws {
        var actual: [String: RelativePath?] = [:]
        for file in move.files where file.oldPath != file.newPath {
            guard case .present(let expected) = file.source else { continue }
            let identity = DirectoryIdentity(device: expected.device, inode: expected.inode)
            if try await occupantIdentity(file.oldPath, fileStore: fileStore) == identity { actual[file.remoteID] = .some(file.oldPath) }
            else if try await occupantIdentity(file.newPath, fileStore: fileStore) == identity { actual[file.remoteID] = .some(file.newPath) }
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
