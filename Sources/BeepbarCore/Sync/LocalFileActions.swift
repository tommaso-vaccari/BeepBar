import Foundation

/// Why a rename or move from BeepBar changed nothing (sync rules §1.1). Every case leaves the
/// file exactly where and as it was.
public enum LocalFileActionError: Error, Sendable, Equatable, LocalizedError {
    /// A file or folder already has that name in that folder, tracked or not, including a tracked
    /// file that is now missing from disk (it still owns its place).
    case nameTaken
    case invalidName(NameProblem)
    /// The file has an open conflict, an entry under Da risolvere or an unfinished download
    /// (decision D5).
    case pendingChoice
    /// The file changed or disappeared since the page showed it (guarantee 3).
    case changed
    /// The destination folder is not in the file's course folder.
    case outsideCourse
    /// Another program holds the file open (Windows).
    case fileInUse
    /// Undo: the place the file came from is taken now.
    case originTaken

    public enum NameProblem: Sendable, Equatable {
        case empty
        case forbiddenCharacter(Character)
        case reservedName
        case trailingDotOrSpace
        case tooLong
    }

    public var errorDescription: String? {
        switch self {
        case .nameTaken: tr("Esiste già un elemento con questo nome.", "An item with this name already exists.")
        case .invalidName(.empty): tr("Il nome non può essere vuoto.", "The name can’t be empty.")
        case .invalidName(.forbiddenCharacter(let character)): tr("Il nome non può contenere «\(character)».", "The name can’t contain “\(character)”.")
        case .invalidName(.reservedName): tr("Questo nome è riservato dal sistema.", "This name is reserved by the system.")
        case .invalidName(.trailingDotOrSpace): tr("Il nome non può finire con un punto o uno spazio.", "The name can’t end with a period or a space.")
        case .invalidName(.tooLong): tr("Il nome è troppo lungo.", "The name is too long.")
        case .pendingChoice: tr("Risolvi prima la scelta in Novità.", "Resolve the choice in News first.")
        case .changed: tr("Il file è cambiato o non c’è più: aggiorna la pagina e riprova.", "The file changed or is gone: refresh the page and try again.")
        case .outsideCourse: tr("Puoi spostarlo solo in un’altra cartella dello stesso corso.", "You can only move it to another folder of the same course.")
        case .fileInUse: tr("Il file è aperto in un altro programma.", "The file is open in another program.")
        case .originTaken: tr("Al suo posto ora c’è un altro file.", "Another file is in its place now.")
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

/// Rinomina, Sposta in and their Undo, for the course page (sync rules §1.1, §1.3, §1.5).
///
/// A tracked file stays the same tracked file (guarantee 5): the rename and the baseline change
/// together, through `pending_local_moves` (journal row, rename, one transaction), so a crash
/// between them is settled by `LocalMoveJournal`. Contents are never read or changed: an edited
/// file stays edited. A file BeepBar does not track is renamed like Finder would, with no sync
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
    /// (§1.3). For a file BeepBar does not track, only its identity can tell.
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
        // Explorer and the Recycle Bin cannot handle a longer path (sync rules §4).
        guard rootURL.path.utf16.count + 1 + destination.value.utf16.count <= 259 else { throw LocalFileActionError.invalidName(.tooLong) }
        #endif
        return try await gate.withLeaseWhenFree(.movingLocalFile(UUID())) {
            try await self.moveWithinLease(from: source, to: destination, expectedIdentity: expectedIdentity, origin: origin, restoring: restoring)
        }
    }

    private func moveWithinLease(from source: RelativePath, to destination: RelativePath, expectedIdentity: DirectoryIdentity?, origin: PendingLocalMove.Origin, restoring: LocalMoveRecord?) async throws -> LocalMoveRecord {
        try Task.checkCancellation()
        // A rename interrupted earlier is settled first, so the baselines read below match the disk.
        try await LocalMoveJournal.recover(rootID: rootID, database: database, fileStore: fileStore)
        let identity: DirectoryIdentity
        do {
            guard let found = try await fileStore.regularFileIdentity(source) else { throw LocalFileActionError.changed }
            identity = found
        } catch FileStoreError.fileInUse { throw LocalFileActionError.fileInUse }
        catch let error as LocalFileActionError { throw error }
        catch { throw LocalFileActionError.changed }
        if let expectedIdentity, identity != expectedIdentity { throw LocalFileActionError.changed }

        let baselines = try await database.baselines(rootID: rootID)
        let tracked = baselines.values.first { $0.relativePath.comparisonKey == source.comparisonKey }
        // Undo of a tracked file: the file there must still be that tracked file, checked here,
        // inside the lease, so a sync that ran meanwhile cannot make it someone else's file.
        if let restoring, tracked?.remoteID != restoring.remoteID { throw LocalFileActionError.changed }
        if let tracked, try await database.hasPendingChoice(rootID: rootID, remoteID: tracked.remoteID) { throw LocalFileActionError.pendingChoice }
        let conflicts = try await database.conflicts(rootID: rootID)
        if conflicts.contains(where: { $0.relativePath.comparisonKey == source.comparisonKey }) { throw LocalFileActionError.pendingChoice }

        // Only the letter case changes: the same file, on a disk that may ignore case.
        let caseOnly = source.comparisonKey == destination.comparisonKey
        if !caseOnly {
            let key = destination.comparisonKey
            if baselines.values.contains(where: { $0.relativePath.comparisonKey == key }) { throw LocalFileActionError.nameTaken }
            if conflicts.contains(where: { $0.relativePath.comparisonKey == key || $0.incomingPath.comparisonKey == key }) { throw LocalFileActionError.nameTaken }
            if try await database.pendingOperations(rootID: rootID).contains(where: { $0.destination.comparisonKey == key }) { throw LocalFileActionError.nameTaken }
            if try await fileStore.downloadDestinationIsOccupied(destination) { throw LocalFileActionError.nameTaken }
        }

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
