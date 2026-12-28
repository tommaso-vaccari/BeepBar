import Foundation

/// Why a rename or move from BeepBar changed nothing (sync-behavior §2.1). Every case leaves the
/// file exactly where and as it was.
public enum LocalFileActionError: Error, Sendable, Equatable, LocalizedError {
    /// A file or folder already has that name in that folder, tracked or not, including a tracked
    /// file that is now missing from disk (it still owns its place).
    case nameTaken
    case invalidName(NameProblem)
    /// An entry under Da risolvere or an unfinished operation blocks a rename or move.
    /// Trash also refuses open conflicts; renames and moves carry their local side (#367).
    case pendingChoice
    /// The file changed or disappeared since the page showed it (guarantee 3).
    case changed
    /// The destination folder is not in the file's course folder.
    case outsideCourse
    /// Another program holds the file open (Windows).
    case fileInUse
    /// Undo: the place the file came from is taken now.
    case originTaken
    /// «Sposta nel Cestino»: the Trash or Recycle Bin cannot take this file (a volume or drive
    /// without one, a file over its maximum size, a path too long). The file stays where it is.
    case trashUnavailable
    /// Undo of «Sposta nel Cestino»: the item is no longer where the Trash put it.
    case notInTrash
    /// Undo of «Sposta nel Cestino» is not available here (Windows, a Trash on another volume).
    case undoUnavailable

    public enum NameProblem: Sendable, Equatable {
        case empty
        case forbiddenCharacter(Character)
        case reservedName
        case trailingDotOrSpace
        case tooLong
    }

    public var errorDescription: String? { bilingualMessage.text }

    /// Keep both variants available for stored app failures and language-independent tests.
    public var bilingualMessage: BilingualText {
        switch self {
        case .nameTaken: BilingualText("Esiste già un elemento con questo nome.", "An item with this name already exists.")
        case .invalidName(.empty): BilingualText("Il nome non può essere vuoto.", "The name can’t be empty.")
        case .invalidName(.forbiddenCharacter(let character)): BilingualText("Il nome non può contenere «\(character)».", "The name can’t contain “\(character)”.")
        case .invalidName(.reservedName): BilingualText("Questo nome è riservato dal sistema.", "This name is reserved by the system.")
        case .invalidName(.trailingDotOrSpace): BilingualText("Il nome non può finire con un punto o uno spazio.", "The name can’t end with a period or a space.")
        case .invalidName(.tooLong): BilingualText("Il nome è troppo lungo.", "The name is too long.")
        case .pendingChoice: BilingualText("Risolvi prima la scelta in Novità.", "Resolve the choice in News first.")
        case .changed: BilingualText("Il file è cambiato o non c’è più: aggiorna la pagina e riprova.", "The file changed or is gone: refresh the page and try again.")
        case .outsideCourse: BilingualText("Puoi spostarlo solo in un’altra cartella dello stesso corso.", "You can only move it to another folder of the same course.")
        case .fileInUse: BilingualText("Il file è aperto in un altro programma.", "The file is open in another program.")
        case .originTaken: BilingualText("Al suo posto ora c’è un altro file.", "Another file is in its place now.")
        case .trashUnavailable: BilingualText("Il Cestino non può accettare questo file: è rimasto dov’era.", "The Trash can’t take this file: it stayed where it was.")
        case .notInTrash: BilingualText("Non è più nel Cestino: usa «Scarica di nuovo».", "It’s no longer in the Trash: use “Download again”.")
        case .undoUnavailable: BilingualText("Ripristinalo dal Cestino o usa «Scarica di nuovo».", "Put it back from the Trash or use “Download again”.")
        }
    }
}

/// A rename or move made from BeepBar, kept by the app for Undo (⌘Z) while it is open.
public struct LocalMoveRecord: Sendable, Equatable {
    /// The tracked file it concerns, `nil` for a file BeepBar does not track.
    public let remoteID: String?
    public let from: RelativePath
    public let to: RelativePath
    /// The file that was moved: Undo moves it back only if it is still this file.
    public let identity: DirectoryIdentity
    /// The tracked file's placement before the move, restored by Undo.
    public let previousPlacement: UserPlacement?
}

/// A file moved to the Trash from BeepBar, kept by the app for Undo (⌘Z) while it is open.
public struct LocalTrashRecord: Sendable, Equatable {
    /// The tracked file it concerns, now excluded; `nil` for a file BeepBar does not track.
    public let remoteID: String?
    /// The file's place, where Undo puts it back.
    public let path: RelativePath
    public let identity: DirectoryIdentity
    /// Where the Trash put it, `nil` when unknown (then Undo is not available).
    public let location: URL?
    /// The file had the user's edits: what is in the Trash is their version.
    public let wasLocallyModified: Bool
}

/// Rinomina, Sposta in and their Undo, for the course page (sync-behavior §2.1).
///
/// A tracked file stays the same tracked file (guarantee 5): the rename and the baseline change
/// together with any open conflict, through `pending_local_moves` (journal row, rename, one
/// transaction), so a crash between them is settled by `LocalMoveJournal`. Contents are never
/// read or changed: an edited file stays edited. A file BeepBar does not track is renamed like Finder would, with no sync
/// effect.
///
/// The action never runs at the same time as a sync or another file operation of the root: it
/// waits for the root's `RootOperationGate` to be free, then checks the file again. The spec
/// says "it waits for the file operation in progress"; the gate is held for a whole sync run, so
/// a rename asked during a long sync waits for that run to end. The sync never sees a half-done
/// rename, which is what the rule protects.
public actor LocalFileActions {
    private let rootID: UUID
    private let rootURL: URL
    private let database: SyncDatabase
    private let fileStore: FileStore
    private let gate: RootOperationGate

    public init(rootID: UUID, rootURL: URL, database: SyncDatabase, fileStore: FileStore, gate: RootOperationGate) {
        self.rootID = rootID
        self.rootURL = rootURL
        self.database = database
        self.fileStore = fileStore
        self.gate = gate
    }

    // MARK: Checks the rename field runs as the user types

    /// What is wrong with `name` as a file name on this platform, `nil` if nothing.
    public static func nameProblem(_ name: String) -> LocalFileActionError.NameProblem? {
        #if os(Windows)
        nameProblem(name, windows: true)
        #else
        nameProblem(name, windows: false)
        #endif
    }

    /// The rules of both platforms, so each is testable everywhere: on the Mac `/` and `:`
    /// (Finder shows a `/` typed in a name as `:`); on Windows also `< > " \ | ? *`, control
    /// characters, a final dot or space and the device names (`CON`, `COM1`…).
    static func nameProblem(_ name: String, windows: Bool) -> LocalFileActionError.NameProblem? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, name != ".", name != ".." else { return .empty }
        let forbidden: String = windows ? "/\\:<>\"|?*" : "/:"
        if let bad = name.first(where: { forbidden.contains($0) }) { return .forbiddenCharacter(bad) }
        if name.unicodeScalars.contains(where: { $0.value == 0 || (windows && $0.value < 32) }) { return .forbiddenCharacter("?") }
        if ReservedNamespace.isReservedComponent(name) { return .reservedName }
        if windows {
            if name.hasSuffix(".") || name.hasSuffix(" ") { return .trailingDotOrSpace }
            let stem = String(name.prefix(while: { $0 != "." })).trimmingCharacters(in: .whitespaces).uppercased()
            if ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"].contains(stem) { return .reservedName }
            if stem.count == 4, stem.hasPrefix("COM") || stem.hasPrefix("LPT"), "123456789¹²³".contains(stem.suffix(1)) { return .reservedName }
            if name.utf16.count > 255 { return .tooLong }
        } else if name.precomposedStringWithCanonicalMapping.utf8.count > 255 {
            return .tooLong
        }
        return nil
    }

    /// Whether renaming `old` to `new` changes the extension, which the field confirms first.
    public static func changesExtension(from old: String, to new: String) -> Bool {
        PathKey.of((old as NSString).pathExtension) != PathKey.of((new as NSString).pathExtension)
    }

    // MARK: Actions

    /// Renames the file at `path` to `newName` in the same folder.
    public func rename(_ path: RelativePath, to newName: String, expectedIdentity: DirectoryIdentity?) async throws -> LocalMoveRecord {
        if let problem = Self.nameProblem(newName) { throw LocalFileActionError.invalidName(problem) }
        let folder = path.components.dropLast()
        guard let destination = try? RelativePath((folder + [newName]).joined(separator: "/")) else { throw LocalFileActionError.invalidName(.forbiddenCharacter("/")) }
        return try await move(from: path, to: destination, expectedIdentity: expectedIdentity, origin: .app, restoring: nil)
    }

    /// Moves the file at `path` into `folder` (another folder of the same course), keeping its name.
    public func move(_ path: RelativePath, toFolder folder: RelativePath, expectedIdentity: DirectoryIdentity?) async throws -> LocalMoveRecord {
        guard PathKey.of(folder.components[0]) == PathKey.of(path.components[0]) else { throw LocalFileActionError.outsideCourse }
        guard let destination = try? RelativePath(folder.value + "/" + path.components.last!) else { throw LocalFileActionError.outsideCourse }
        return try await move(from: path, to: destination, expectedIdentity: expectedIdentity, origin: .app, restoring: nil)
    }

    /// Undo (⌘Z): puts the file back where `record` took it from, if it is still the same file
    /// at the place it was moved to and its old place is free; otherwise changes nothing.
    /// Contents stay what they are, updates from Moodle included.
    ///
    /// "The same file" is the same tracked file for a file BeepBar tracks: an update from Moodle
    /// installs a new copy (a new identity) at the same place, and Undo must still work after it
    /// (sync-behavior §2.1). Being tracked at that place is not enough, though: the user may have put another
    /// file there in Finder, which Undo must not rename back and adopt. So the file must still be
    /// the one moved (`record.identity`) or the one whose identity an install recorded
    /// (`isStillTrackedFile`). Equal contents alone cannot prove identity: the user may have
    /// installed an identical copy. For an untracked file, only the record's identity can tell.
    public func undo(_ record: LocalMoveRecord) async throws -> LocalMoveRecord {
        do {
            return try await move(from: record.to, to: record.from, expectedIdentity: record.remoteID == nil ? record.identity : nil, origin: .undo, restoring: record)
        } catch LocalFileActionError.nameTaken {
            throw LocalFileActionError.originTaken
        }
    }

    private func move(from source: RelativePath, to destination: RelativePath, expectedIdentity: DirectoryIdentity?, origin: PendingLocalMove.Origin, restoring: LocalMoveRecord?) async throws -> LocalMoveRecord {
        guard source != destination else { throw LocalFileActionError.nameTaken }
        guard PathKey.of(source.components[0]) == PathKey.of(destination.components[0]), destination.components.count >= 2 else { throw LocalFileActionError.outsideCourse }
        #if os(Windows)
        // Explorer and the Recycle Bin cannot handle a longer path.
        guard rootURL.path.utf16.count + 1 + destination.value.utf16.count <= 259 else { throw LocalFileActionError.invalidName(.tooLong) }
        #endif
        return try await gate.withLeaseWhenFree(.movingLocalFile(UUID())) {
            try await self.moveWithinLease(from: source, to: destination, expectedIdentity: expectedIdentity, origin: origin, restoring: restoring)
        }
    }

    private func moveWithinLease(from source: RelativePath, to destination: RelativePath, expectedIdentity: DirectoryIdentity?, origin: PendingLocalMove.Origin, restoring: LocalMoveRecord?) async throws -> LocalMoveRecord {
        try Task.checkCancellation()
        // A rename interrupted earlier is settled first, so the baselines read below match the disk.
        try await settleJournals()
        let identity: DirectoryIdentity
        do {
            guard let found = try await fileStore.regularFileIdentity(source) else { throw LocalFileActionError.changed }
            identity = found
        } catch FileStoreError.fileInUse { throw LocalFileActionError.fileInUse }
        catch let error as LocalFileActionError { throw error }
        catch { throw LocalFileActionError.changed }
        if let expectedIdentity, identity != expectedIdentity { throw LocalFileActionError.changed }

        let baselines = try await database.baselines(rootID: rootID)
        let tracked = try await trackedFile(at: source, identity: identity, in: baselines)
        // Undo of a tracked file: the file there must still be that tracked file, checked here,
        // inside the lease, so a sync that ran meanwhile cannot make it someone else's file.
        if let restoring {
            guard tracked?.remoteID == restoring.remoteID else { throw LocalFileActionError.changed }
            if let tracked, identity != restoring.identity, try await !isStillTrackedFile(tracked, identity: identity) { throw LocalFileActionError.changed }
        }
        if let tracked, try await database.hasPendingChoice(rootID: rootID, remoteID: tracked.remoteID, includingOpenConflicts: false) { throw LocalFileActionError.pendingChoice }
        let conflicts = try await database.conflicts(rootID: rootID)
        for conflict in conflicts {
            // Only a tracked conflict's local side can move (#367). Never rename the private
            // incoming copy, another file's choice, or a conflict already out of step with its
            // baseline: the transaction must be able to carry every open choice to the new path.
            if conflict.incomingPath.comparisonKey == source.comparisonKey { throw LocalFileActionError.pendingChoice }
            if conflict.remoteID == tracked?.remoteID {
                guard conflict.relativePath == tracked?.relativePath else { throw LocalFileActionError.pendingChoice }
            } else if conflict.relativePath.comparisonKey == source.comparisonKey {
                throw LocalFileActionError.pendingChoice
            }
        }

        // Only the letter case changes: the same file, on a disk that may ignore case.
        let caseOnly = source.comparisonKey == destination.comparisonKey
        if !caseOnly, try await isTaken(destination, baselines: baselines, conflicts: conflicts) { throw LocalFileActionError.nameTaken }

        let expected = FileSnapshot(device: identity.device, inode: identity.inode, sha256: "")
        guard let tracked else {
            try await rename(source, to: destination, expected: expected)
            return LocalMoveRecord(remoteID: nil, from: source, to: destination, identity: identity, previousPlacement: nil)
        }
        let placement = restoring.map(\.previousPlacement) ?? UserPlacement.after(moving: source, to: destination, current: tracked.userPlacement)
        let journal = PendingLocalMove(remoteID: tracked.remoteID, from: tracked.relativePath, to: destination, identity: identity, userPlacement: placement, origin: origin)
        try await database.beginLocalMove(rootID: rootID, journal)
        do {
            try await rename(source, to: destination, expected: expected)
        } catch FileStoreError.mutationNotDurable {
            // The rename may or may not have reached the disk: the row stays, and recovery reads
            // the disk to settle it.
            throw FileStoreError.mutationNotDurable
        } catch {
            try? await database.discardLocalMove(rootID: rootID, remoteID: tracked.remoteID)
            throw error
        }
        try await database.commitLocalMove(rootID: rootID, journal)
        return LocalMoveRecord(remoteID: tracked.remoteID, from: source, to: destination, identity: identity, previousPlacement: tracked.userPlacement)
    }

    /// The tracked file at `path`, whose file has `identity`: the exact spelling first. A
    /// baseline spelled with other letter case is the same file only on a disk that ignores case,
    /// so it counts only when the file at the baseline's own spelling has that same identity
    /// (`identityAt`). On a case-sensitive disk (Linux, a case-sensitive APFS volume) an untracked
    /// `C/Slide.pdf` next to the tracked `C/slide.pdf` is another file: renaming or trashing it
    /// must not move the tracked file's baseline or exclude it (review of #362, P1).
    static func trackedFile(at path: RelativePath, identity: DirectoryIdentity, in baselines: [String: Baseline], identityAt: @Sendable (RelativePath) async throws -> DirectoryIdentity?) async throws -> Baseline? {
        if let exact = baselines.values.first(where: { $0.relativePath == path }) { return exact }
        for candidate in baselines.values.sorted(by: { $0.remoteID < $1.remoteID }) where candidate.relativePath.comparisonKey == path.comparisonKey {
            if try await identityAt(candidate.relativePath) == identity { return candidate }
        }
        return nil
    }

    /// `trackedFile` with this root's file store; a file that cannot be read counts as changed,
    /// so a transient error never turns a tracked file into an untracked one.
    private func trackedFile(at path: RelativePath, identity: DirectoryIdentity, in baselines: [String: Baseline]) async throws -> Baseline? {
        do {
            return try await Self.trackedFile(at: path, identity: identity, in: baselines) { [fileStore] path in try await fileStore.regularFileIdentity(path) }
        } catch is CancellationError { throw CancellationError() }
        catch { throw LocalFileActionError.changed }
    }

    /// Undo may follow the identity installed by a later sync, including subsequent edits to
    /// that file. Contents alone must never authorize adopting a replacement (#362).
    private func isStillTrackedFile(_ tracked: Baseline, identity: DirectoryIdentity) async throws -> Bool {
        return try await database.trustedInstallIdentity(rootID: rootID, remoteID: tracked.remoteID, path: tracked.relativePath) == identity
    }

    /// Either half of a conflict: the user's copy or Moodle's copy kept beside it.
    static func isPartOfAConflict(_ path: RelativePath, _ conflicts: [ConflictRecord]) -> Bool {
        conflicts.contains { $0.relativePath.comparisonKey == path.comparisonKey || $0.incomingPath.comparisonKey == path.comparisonKey }
    }

    /// Whether a place is taken: a file or folder on disk, a tracked file (even missing from disk),
    /// an open conflict, or a download in progress.
    private func isTaken(_ path: RelativePath, baselines: [String: Baseline], conflicts: [ConflictRecord]) async throws -> Bool {
        let key = path.comparisonKey
        if baselines.values.contains(where: { $0.relativePath.comparisonKey == key }) { return true }
        if conflicts.contains(where: { $0.relativePath.comparisonKey == key || $0.incomingPath.comparisonKey == key }) { return true }
        if try await database.pendingOperations(rootID: rootID).contains(where: { $0.destination.comparisonKey == key }) { return true }
        return try await fileStore.downloadDestinationIsOccupied(path)
    }

    // MARK: Sposta nel Cestino (sync-behavior §2.2)

    /// Moves the file at `path` to the Trash. A tracked file becomes excluded: it is not
    /// downloaded again until «Scarica di nuovo» (sync-behavior §2.2). Its edits go to the Trash with it,
    /// recoverable; nothing is ever deleted for good: a file the Trash cannot take stays where it
    /// is (`trashUnavailable`) and nothing is excluded.
    ///
    /// Order: exclusion journaled (`trashing`), Trash, then one transaction removes the
    /// baseline and makes the exclusion effective. A crash in between is settled by
    /// `ExclusionJournal` from the disk.
    ///
    /// Accepted trade-off: on macOS the file goes to the Trash by its own path (`restorable`),
    /// not through a pinned hard link (#185), so Finder's «Put Back» returns it to its place.
    /// The Trash API takes a path, so a change landing in the instant between the last check and
    /// the move goes to the Trash with the file: recoverable, never deleted
    /// (`FileStore.trashWithoutHardLink`, sync-behavior §2.2).
    public func moveToTrash(_ path: RelativePath, expectedIdentity: DirectoryIdentity?) async throws -> LocalTrashRecord {
        try await gate.withLeaseWhenFree(.movingLocalFile(UUID())) {
            try await self.moveToTrashWithinLease(path, expectedIdentity: expectedIdentity)
        }
    }

    private func moveToTrashWithinLease(_ path: RelativePath, expectedIdentity: DirectoryIdentity?) async throws -> LocalTrashRecord {
        try Task.checkCancellation()
        try await settleJournals()
        // Keep the content check across database awaits: timestamps alone can miss mmap writes
        // and same-size edits on coarse timestamp filesystems. The Trash rechecks this snapshot.
        let snapshot: FileSnapshot
        do {
            guard case .present(let found) = try await fileStore.snapshotRegularFile(path) else { throw LocalFileActionError.changed }
            snapshot = found
        } catch FileStoreError.fileInUse { throw LocalFileActionError.fileInUse }
        catch let error as LocalFileActionError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw LocalFileActionError.changed }
        let identity = DirectoryIdentity(device: snapshot.device, inode: snapshot.inode)
        if let expectedIdentity, identity != expectedIdentity { throw LocalFileActionError.changed }

        let tracked = try await trackedFile(at: path, identity: identity, in: try await database.baselines(rootID: rootID))
        let conflicts = try await database.conflicts(rootID: rootID)
        if Self.isPartOfAConflict(path, conflicts) { throw LocalFileActionError.pendingChoice }
        guard let tracked else {
            let location = try await trash(path, expected: snapshot)
            return LocalTrashRecord(remoteID: nil, path: path, identity: identity, location: location, wasLocallyModified: false)
        }
        if try await database.hasPendingChoice(rootID: rootID, remoteID: tracked.remoteID) { throw LocalFileActionError.pendingChoice }
        let edited = snapshot.sha256 != tracked.sha256
        let item = ExcludedItem(
            remoteID: tracked.remoteID, courseID: tracked.courseID, moduleID: tracked.moduleID, relativePath: tracked.relativePath,
            baseSHA256: tracked.sha256, remoteRevision: tracked.remoteRevision,
            placement: try await database.remotePlacement(rootID: rootID, remoteID: tracked.remoteID), userPlacement: tracked.userPlacement,
            localSHA256: snapshot.sha256, isLocallyModified: edited, identity: identity, trashLocation: nil,
            latestRemoteRevision: tracked.remoteRevision, remoteUpdatedAt: nil, notifiedRevision: nil, excludedAt: Date(), phase: .trashing)
        try await database.beginExclusion(rootID: rootID, item)
        let location: URL?
        do {
            location = try await trash(path, expected: snapshot)
        } catch let error as LocalFileActionError {
            // Nothing was excluded: drop the pending row and keep the baseline.
            try? await database.deleteExclusion(rootID: rootID, remoteID: tracked.remoteID)
            throw error
        } catch {
            // The Trash may or may not have taken it: the disk tells.
            try? await ExclusionJournal.recover(rootID: rootID, database: database, fileStore: fileStore)
            throw error
        }
        try await database.completeExclusion(rootID: rootID, remoteID: tracked.remoteID, at: tracked.relativePath, trashLocation: location)
        return LocalTrashRecord(remoteID: tracked.remoteID, path: path, identity: identity, location: location, wasLocallyModified: edited)
    }

    /// Undo of «Sposta nel Cestino» (sync-behavior §2.2): brings the file back from the Trash to its place,
    /// creating missing folders, and tracks it again with the baseline it had, edits included.
    /// Only if it is still where the Trash put it, with the same identity, and its place is free;
    /// otherwise changes nothing. Works after a sync too: the next sync then applies a Moodle
    /// update made meanwhile with the usual rules; an exclusion a re-upload took over is found by
    /// identity, and a file Moodle removed meanwhile comes back untracked.
    public func undo(_ record: LocalTrashRecord) async throws {
        guard let location = record.location else { throw LocalFileActionError.notInTrash }
        try await gate.withLeaseWhenFree(.movingLocalFile(UUID())) {
            try await self.undoTrashWithinLease(record, location: location)
        }
    }

    private func undoTrashWithinLease(_ record: LocalTrashRecord, location: URL) async throws {
        try Task.checkCancellation()
        try await settleJournals()
        var excluded: ExcludedItem?
        if record.remoteID != nil {
            // The exclusion is found by the file's identity when its remote id is not the
            // record's: a sync handed it to Moodle's re-upload of the file (sync-behavior §2.2), which rewrites
            // the id. When there is none, Moodle removed the file (or «Scarica di nuovo» dropped
            // it): the file comes back untracked, as the spec promises Undo after a sync. A
            // put-back by hand is caught below: the item is no longer in the Trash.
            let items = try await database.excludedItems(rootID: rootID).filter { $0.phase == .excluded }
            excluded = items.first { $0.remoteID == record.remoteID && $0.identity == record.identity && $0.trashLocation?.path == location.path } ?? items.first { $0.identity == record.identity && $0.trashLocation?.path == location.path }
        }
        let path = excluded?.relativePath ?? record.path
        let baselines = try await database.baselines(rootID: rootID)
        let conflicts = try await database.conflicts(rootID: rootID)
        if try await isTaken(path, baselines: baselines, conflicts: conflicts) { throw LocalFileActionError.originTaken }
        do {
            try await fileStore.restoreFromTrash(location, identity: record.identity, to: path)
        } catch FileStoreError.localChanged {
            throw LocalFileActionError.notInTrash
        } catch FileStoreError.destinationExists {
            throw LocalFileActionError.originTaken
        } catch FileStoreError.unsupported {
            throw LocalFileActionError.undoUnavailable
        } catch FileStoreError.mutationNotDurable {
            // The file may be back: the next sync recognizes it by identity (sync-behavior §2.2).
            throw FileStoreError.mutationNotDurable
        }
        if let excluded { try await database.restoreExcluded(rootID: rootID, excluded, at: path, identity: record.identity) }
    }

    /// Undo of «Sposta nel Cestino» where the bin does not say where the item went (Windows, #920): a synced
    /// file's exclusion ends, so the next sync downloads it again; the copy in the bin is not touched. A file
    /// already put back by hand is tracked again. Refused, changing nothing: the student's own file, edits
    /// that only the bin holds (downloading would not bring them back), a file that is no longer excluded
    /// nor tracked, and a place that another file has taken.
    public func undoWithoutBinLocation(_ record: LocalTrashRecord) async throws {
        guard let remoteID = record.remoteID else { throw LocalFileActionError.undoUnavailable }
        try await gate.withLeaseWhenFree(.movingLocalFile(UUID())) {
            try await self.undoWithoutBinLocationWithinLease(record, remoteID: remoteID)
        }
    }

    private func undoWithoutBinLocationWithinLease(_ record: LocalTrashRecord, remoteID: String) async throws {
        try Task.checkCancellation()
        try await settleJournals()
        // By identity too: a re-upload of the file takes the exclusion over under a new remote id.
        let items = try await database.excludedItems(rootID: rootID).filter { $0.phase == .excluded }
        guard let item = items.first(where: { $0.remoteID == remoteID && $0.identity == record.identity })
            ?? items.first(where: { $0.identity == record.identity }) else {
            // Tracked again meanwhile: there is nothing left to undo.
            if try await database.baseline(rootID: rootID, remoteID: remoteID) != nil { return }
            throw LocalFileActionError.undoUnavailable
        }
        if try await trackAgainIfBack(item) { return }
        if record.wasLocallyModified { throw LocalFileActionError.undoUnavailable }
        let baselines = try await database.baselines(rootID: rootID)
        let conflicts = try await database.conflicts(rootID: rootID)
        if try await isTaken(item.relativePath, baselines: baselines, conflicts: conflicts) { throw LocalFileActionError.originTaken }
        try await database.deleteExclusion(rootID: rootID, remoteID: item.remoteID)
    }

    /// «Scarica di nuovo» (sync-behavior §2.2): removes the exclusion, so the file arrives at the next sync
    /// where it belongs now. If the user's copy is back at its place (same identity, or exactly
    /// the contents downloaded last time), it is tracked again and nothing is downloaded.
    public func downloadAgain(remoteID: String) async throws {
        try await gate.withLeaseWhenFree(.movingLocalFile(UUID())) {
            try await self.downloadAgainWithinLease(remoteID: remoteID)
        }
    }

    private func downloadAgainWithinLease(remoteID: String) async throws {
        try await settleJournals()
        guard let item = try await database.excludedItems(rootID: rootID).first(where: { $0.remoteID == remoteID }) else { return }
        if try await !trackAgainIfBack(item) { try await database.deleteExclusion(rootID: rootID, remoteID: remoteID) }
    }

    /// The user's copy is back at the excluded file's place: tracks it again. `false` changes nothing.
    private func trackAgainIfBack(_ item: ExcludedItem) async throws -> Bool {
        guard try await database.baseline(rootID: rootID, at: item.relativePath) == nil,
              case .present(let there)? = try? await fileStore.snapshotRegularFile(item.relativePath) else { return false }
        let identity = DirectoryIdentity(device: there.device, inode: there.inode)
        guard identity == item.identity || there.sha256 == item.baseSHA256 else { return false }
        try await database.restoreExcluded(rootID: rootID, item, at: item.relativePath, identity: identity)
        return true
    }

    /// The excluded files of a course, newest first, for its «Esclusi» list.
    public func excludedFiles(courseID: Int64?) async throws -> [ExcludedItem] {
        try await database.excludedItems(rootID: rootID).filter { $0.phase == .excluded && (courseID == nil || $0.courseID == courseID) }
    }

    private func settleJournals() async throws {
        guard try await database.pendingScopeMoves(rootID: rootID).isEmpty else { throw PendingCourseFolderRenameError() }
        try await LocalMoveJournal.recover(rootID: rootID, database: database, fileStore: fileStore)
        try await ExclusionJournal.recover(rootID: rootID, database: database, fileStore: fileStore)
    }

    private func trash(_ path: RelativePath, expected: FileSnapshot) async throws -> URL? {
        do {
            return try await fileStore.trashRegularFile(path, expected: expected, restorable: true)
        } catch FileStoreError.unsupported {
            throw LocalFileActionError.trashUnavailable
        } catch FileStoreError.localChanged {
            throw LocalFileActionError.changed
        } catch FileStoreError.fileInUse {
            throw LocalFileActionError.fileInUse
        }
    }

    /// Renames without reading contents, refusing an occupied destination, and translates the
    /// file store's refusals into what the user is told.
    private func rename(_ source: RelativePath, to destination: RelativePath, expected: FileSnapshot) async throws {
        do {
            try await fileStore.moveRegularFilePreservingCurrentContents(from: source, to: destination, expected: expected)
        } catch FileStoreError.destinationExists {
            throw LocalFileActionError.nameTaken
        } catch FileStoreError.localChanged {
            throw LocalFileActionError.changed
        } catch FileStoreError.fileInUse {
            throw LocalFileActionError.fileInUse
        }
    }
}
