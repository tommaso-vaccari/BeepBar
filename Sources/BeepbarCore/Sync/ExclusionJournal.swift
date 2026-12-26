import Foundation

/// A Moodle file the user moved to the Trash from BeepBar (sync-behavior §2.2): it is excluded and
/// not downloaded again until «Scarica di nuovo». The row keeps the baseline it had, so Undo or
/// putting it back from the Trash tracks it again exactly as before, edits included.
public struct ExcludedItem: Sendable, Equatable {
    public enum Phase: String, Sendable, Equatable {
        /// The journal of a move to the Trash in progress.
        case trashing
        case excluded
    }

    public let remoteID: String
    public let courseID: Int64?
    public let moduleID: Int64?
    /// Where the file was when it went to the Trash: its place, for Undo and put-back.
    public let relativePath: RelativePath
    public let baseSHA256: String
    public let remoteRevision: String
    public let placement: RemotePlacement?
    public let userPlacement: UserPlacement?
    /// What went to the Trash, and whether it differed from the baseline ("Modifiche tue").
    public let localSHA256: String
    public let isLocallyModified: Bool
    /// The file's identity: the Trash keeps it, so a put-back is recognized by it.
    public let identity: DirectoryIdentity
    /// Where the Trash put the file, `nil` when unknown (then Undo is not available).
    public let trashLocation: URL?
    /// The newest revision seen on Moodle, for «Aggiornato su WeBeep il …».
    public let latestRemoteRevision: String
    public let remoteUpdatedAt: Date?
    /// The revision already notified, so each update is notified once.
    public let notifiedRevision: String?
    public let excludedAt: Date
    public let phase: Phase

    public init(remoteID: String, courseID: Int64?, moduleID: Int64?, relativePath: RelativePath, baseSHA256: String, remoteRevision: String, placement: RemotePlacement?, userPlacement: UserPlacement?, localSHA256: String, isLocallyModified: Bool, identity: DirectoryIdentity, trashLocation: URL?, latestRemoteRevision: String, remoteUpdatedAt: Date?, notifiedRevision: String?, excludedAt: Date, phase: Phase) {
        self.remoteID = remoteID
        self.courseID = courseID
        self.moduleID = moduleID
        self.relativePath = relativePath
        self.baseSHA256 = baseSHA256
        self.remoteRevision = remoteRevision
        self.placement = placement
        self.userPlacement = userPlacement
        self.localSHA256 = localSHA256
        self.isLocallyModified = isLocallyModified
        self.identity = identity
        self.trashLocation = trashLocation
        self.latestRemoteRevision = latestRemoteRevision
        self.remoteUpdatedAt = remoteUpdatedAt
        self.notifiedRevision = notifiedRevision
        self.excludedAt = excludedAt
        self.phase = phase
    }

    /// Moodle has a revision newer than the one the file had when it went to the Trash.
    public var isUpdatedOnMoodle: Bool { latestRemoteRevision != remoteRevision }

    /// The same exclusion, handed to Moodle's re-upload of the file (sync-behavior §2.2).
    func transferred(to newRemoteID: String) -> ExcludedItem {
        ExcludedItem(remoteID: newRemoteID, courseID: courseID, moduleID: moduleID, relativePath: relativePath, baseSHA256: baseSHA256, remoteRevision: remoteRevision, placement: placement, userPlacement: userPlacement, localSHA256: localSHA256, isLocallyModified: isLocallyModified, identity: identity, trashLocation: trashLocation, latestRemoteRevision: latestRemoteRevision, remoteUpdatedAt: remoteUpdatedAt, notifiedRevision: notifiedRevision, excludedAt: excludedAt, phase: phase)
    }

    /// The baseline the file had, at `path`.
    func baseline(at path: RelativePath) -> Baseline {
        Baseline(remoteID: remoteID, relativePath: path, sha256: baseSHA256, remoteRevision: remoteRevision, courseID: courseID, moduleID: moduleID, userPlacement: userPlacement)
    }
}

/// An excluded file with a revision on Moodle not yet reported to the user: one notification
/// per new revision (decision D6), which opens the course's Esclusi list.
public struct ExcludedUpdate: Sendable, Equatable {
    public let remoteID: String
    public let courseID: Int64?
    public let fileName: String
    public let revision: String

    public init(remoteID: String, courseID: Int64?, fileName: String, revision: String) {
        self.remoteID = remoteID
        self.courseID = courseID
        self.fileName = fileName
        self.revision = revision
    }
}

/// Settles moves to the Trash that a crash interrupted (sync-behavior §2.2), writing no file:
/// - a regular file is still at its place: the Trash did not happen, the row goes and the
///   baseline stays. Any file there counts, not only the journaled identity: a crash before the
///   Trash call followed by an app's safe save (which writes a new inode) leaves the user's file
///   at its place, and completing the exclusion would drop the baseline of a file that never
///   left (spec §2.2, review of #362). A `trashing` row never knows where the Trash put the
///   file, so nothing tells a file that came back from one that never left;
/// - it is not: the exclusion is completed, with no known Trash location (Undo is then not
///   available; putting it back by hand is still recognized by identity).
/// A baseline found at another place (the file was moved meanwhile) wins and the row goes.
/// A path that cannot be read keeps its row and fails recovery, after every row is settled.
enum ExclusionJournal {
    static func recover(rootID: UUID, database: SyncDatabase, fileStore: FileStore) async throws {
        let items = try await database.excludedItems(rootID: rootID)
        let trashing = items.filter { $0.phase == .trashing }
        guard !trashing.isEmpty else { return }
        var unreadable: Error?
        for item in trashing {
            let there: DirectoryIdentity?
            do { there = try await LocalMoveJournal.identity(at: item.relativePath, fileStore: fileStore) }
            catch { unreadable = unreadable ?? error; continue }
            let baseline = try await database.baseline(rootID: rootID, remoteID: item.remoteID)
            if (there != nil && item.trashLocation == nil) || there == item.identity || (baseline != nil && baseline?.relativePath != item.relativePath) {
                try await database.deleteExclusion(rootID: rootID, remoteID: item.remoteID)
            } else if baseline == nil {
                try await database.completeExclusion(rootID: rootID, remoteID: item.remoteID, at: nil, trashLocation: nil)
            } else {
                try await database.completeExclusion(rootID: rootID, remoteID: item.remoteID, at: item.relativePath, trashLocation: nil)
            }
        }
        if let unreadable { throw unreadable }
    }
}
