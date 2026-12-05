#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// `fileInUse`: another program holds the file open without sharing what BeepBar needs (on
/// Windows: Office, an antivirus scan, a sync client). Nothing was changed; the next sync retries.
public enum FileStoreError: Error, Sendable, Equatable { case invalidRoot, symbolicLink, invalidStage, localChanged, destinationExists, sizeMismatch, tooLarge, ioFailure, mutationNotDurable, unsupported, fileInUse }

struct FileIdentity: Sendable, Equatable {
    let device: Int64
    let inode: UInt64
}

/// A file's state as `fstat` reports it, in nanoseconds: see `FileStore.contentStamp(of:)`.
private struct ContentStamp: Hashable {
    let device: Int64
    let inode: UInt64
    let size: Int64
    let modified: Int64
    let changed: Int64
}

/// A file read for «Sposta nel Cestino» (`snapshotRegularFileForTrash`): its snapshot, and the
/// state `fstat` reported just before its contents were hashed. `trashRegularFile(_:verified:)`
/// proves the file unchanged since that read by the same state instead of hashing it a second
/// time under the root's lease (review of #362: one read, not two). `stamp` is `nil` where the
/// platform has none (Windows), and the Trash then hashes again as before.
public struct VerifiedFileSnapshot: Sendable, Equatable {
    public let snapshot: FileSnapshot
    fileprivate let stamp: ContentStamp?

    init(snapshot: FileSnapshot) {
        self.snapshot = snapshot
        self.stamp = nil
    }

    fileprivate init(snapshot: FileSnapshot, stamp: ContentStamp) {
        self.snapshot = snapshot
        self.stamp = stamp
    }
}

public struct StageHandle: Sendable, Equatable {
    let name: String
    let identity: FileIdentity
    public let relativePath: RelativePath
}

public struct StagedArtifact: Sendable, Equatable {
    let name: String
    let identity: FileIdentity
    public let stagePath: RelativePath
    public let sha256: String
    public let size: Int64
}

public struct RecoveryArtifact: Sendable, Equatable {
    let name: String
    let identity: FileIdentity
    public let relativePath: RelativePath
    public let sha256: String
}

public enum InstallResult: Sendable, Equatable {
    case installedNew
    case installedReplacing(rollback: RecoveryArtifact)
    case localChanged
}

public enum TopLevelDirectoryState: Sendable, Equatable { case missing, directory, other }

enum MigrationDirectoryEntryMatch: Equatable { case missing, exact, differentSpelling, ambiguous }

/// A reading of `FileStore.counters()`; subtract two with `since` to measure one operation.
package struct FileStoreCounters: Sendable, Equatable, Codable {
    package var filesHashed: Int
    package var bytesHashed: Int64
    package var pathLookups: Int

    package init(filesHashed: Int = 0, bytesHashed: Int64 = 0, pathLookups: Int = 0) {
        self.filesHashed = filesHashed
        self.bytesHashed = bytesHashed
        self.pathLookups = pathLookups
    }

    package func since(_ earlier: FileStoreCounters) -> FileStoreCounters {
        FileStoreCounters(filesHashed: filesHashed - earlier.filesHashed, bytesHashed: bytesHashed - earlier.bytesHashed, pathLookups: pathLookups - earlier.pathLookups)
    }
}

#if !os(Windows)
public actor FileStore {
    private let rootFD: Int32
    private let rootURL: URL
    /// Moves a file to the Trash and answers where it went, `nil` when that is unknown.
    private let trash: @Sendable (URL) throws -> URL?
    private let beforeMove: (@Sendable (RelativePath, RelativePath) throws -> Void)?
    /// Tests change the destination after `install`'s pre-swap check and before the swap, the
    /// window only the post-swap check of the displaced copy guards.
    private let beforeSwap: (@Sendable (RelativePath) throws -> Void)?
    private let syncDirectory: @Sendable (Int32) throws -> Void
    /// `linkat(fromDir, fromName, toDir, toName, 0)`, returning 0 or the `errno` of the failure.
    /// Tests replace it to act like a volume without hard links (exFAT/FAT, some network or
    /// FileProvider folders) and to change the file at that exact point of `trashRegularFile`,
    /// between its first verification and the fallback's last one (#182).
    private let hardLink: @Sendable (Int32, String, Int32, String) -> Int32
    private let beforeReadChunk: (@Sendable (Bool, Int64) -> Void)?
    /// Number of times a file's full contents were read to compute a SHA-256 digest.
    /// Test instrumentation: lets tests prove that unchanged files are not re-read on every sync.
    private(set) var hashCount = 0
    /// Bytes read to compute those digests: tells one large file read twice from two small ones.
    private var bytesHashed: Int64 = 0
    /// Directory resolutions from the root, one `openat` per component, before a call touches the
    /// files in that directory. Per-file calls (`inspect`, `containsRegularFile`, occupancy checks,
    /// moves) resolve once per path; `existingRegularFiles` resolves once per distinct parent
    /// directory per call (R03, #111), so for a run with nothing new this counts module folders,
    /// not tracked files.
    private var pathLookups = 0
    /// Hashes `inspect` computed during this store's life, keyed by the exact state of the file
    /// they were read from. Only `install`'s check before replacing a file consults them, through
    /// `currentSHA256(of:)`; see there for why that one check, and no other, may.
    private var inspectedHashes: [ContentStamp: String] = [:]
    /// Insertion order of `inspectedHashes`, to forget the oldest past `inspectedHashLimit`.
    private var inspectedOrder: [ContentStamp] = []
    /// Only files present on the Mac whose Moodle revision changed get an entry (an update, a
    /// revision-only change, a conflict path, the re-inspect after `.localChanged`): unchanged
    /// files never reach `inspect` (the `unchanged` benchmark hashes nothing), and new ones are
    /// missing. An entry is used shortly after, when that update installs, so the bound is reached
    /// only when 64 other files are inspected while one download is still running, which then costs
    /// the one extra read this memo saves. The bound keeps such a batch from holding them all.
    private static let inspectedHashLimit = 64

    /// The filesystem work this store has done since it was created, for the benchmark harness and
    /// for tests that prove a run left unchanged files alone. Instance-scoped, so parallel tests
    /// with their own stores never see each other's work.
    package func counters() -> FileStoreCounters {
        FileStoreCounters(filesHashed: hashCount, bytesHashed: bytesHashed, pathLookups: pathLookups)
    }

    /// `trash` moves a file to the Trash; tests replace it so they never touch the user's Trash.
    /// Without it, the system Trash is used and the place it put the file is known (Undo of
    /// «Sposta nel Cestino», sync rules §2.3); a replaced one leaves that place unknown.
    public init(root: URL, trash: (@Sendable (URL) throws -> Void)? = nil) throws {
        try self.init(root: root, beforeMove: nil, trash: trash)
    }

    /// Tests inject a filesystem change after destination selection, before move validation.
    /// `beforeSwap` comes last so that existing trailing closures keep binding to `trash`.
    /// `locatingTrash`, a Trash that answers where it put the file, wins over `trash`.
    init(root: URL, beforeMove: (@Sendable (RelativePath, RelativePath) throws -> Void)?, trash: (@Sendable (URL) throws -> Void)? = nil, locatingTrash: (@Sendable (URL) throws -> URL?)? = nil, beforeSwap: (@Sendable (RelativePath) throws -> Void)? = nil, beforeReadChunk: (@Sendable (Bool, Int64) -> Void)? = nil, syncDirectory: @escaping @Sendable (Int32) throws -> Void = { guard fsync($0) == 0 else { throw FileStoreError.ioFailure } }, hardLink: @escaping @Sendable (Int32, String, Int32, String) -> Int32 = { linkat($0, $1, $2, $3, 0) == 0 ? 0 : errno }) throws {
        let fd = open(root.standardizedFileURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw FileStoreError.invalidRoot }
        guard (try? Self.identity(of: fd)) != nil else { close(fd); throw FileStoreError.invalidRoot }
        rootFD = fd
        rootURL = root.standardizedFileURL
        if let locatingTrash { self.trash = locatingTrash }
        else if let trash { self.trash = { try trash($0); return nil } }
        else { self.trash = FileStore.defaultLocatingTrash }
        self.beforeMove = beforeMove
        self.beforeSwap = beforeSwap
        self.beforeReadChunk = beforeReadChunk
        self.syncDirectory = syncDirectory
        self.hardLink = hardLink
    }

    deinit { close(rootFD) }

    /// Ordinary reads can stop; recovery and a journaled change explicitly finish their read.
    public func inspect(_ path: RelativePath, checksCancellation: Bool = true) throws -> LocalState {
        let parentAndName: (Int32, String)
        do {
            parentAndName = try parentDirectory(for: path, create: false)
        } catch where errno == ENOENT {
            return .missing
        }
        let (parent, name) = parentAndName
        defer { close(parent) }
        let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 { if errno == ENOENT { return .missing }; throw fileStoreError() }
        defer { close(fd) }
        try requireRegularFile(fd)
        return .present(sha256: try rememberingSHA256(of: fd, checksCancellation: checksCancellation))
    }

    public func containsRegularFile(_ path: RelativePath) throws -> Bool {
        let parentAndName: (Int32, String)
        do {
            parentAndName = try parentDirectory(for: path, create: false)
        } catch where errno == ENOENT {
            return false
        }
        let (parent, name) = parentAndName
        defer { close(parent) }
        let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 { if errno == ENOENT { return false }; throw fileStoreError() }
        defer { close(fd) }
        try requireRegularFile(fd)
        return true
    }

    /// What sits at a tracked path, for opening it from Attività: nothing, something that isn't a
    /// plain file reached directly (a folder, a FIFO, or a symbolic link at the file or in any
    /// folder on the way: every folder is opened with `O_NOFOLLOW` and the file itself is only
    /// `fstatat`ed with `AT_SYMLINK_NOFOLLOW`), a path BeepBar has no permission to look into, or
    /// a readable regular file that isn't a Finder alias, and whether it carries an execute permission. Never opens the file, so it
    /// can't block on a FIFO or download an iCloud-evicted file just to look at it.
    public func openableFileState(_ path: RelativePath) throws -> OpenableFileState {
        let parentAndName: (Int32, String)
        do {
            parentAndName = try parentDirectory(for: path, create: false)
        } catch where errno == ENOENT {
            return .missing
        } catch where errno == ELOOP || errno == ENOTDIR {
            return .notARegularFile
        } catch where errno == EACCES || errno == EPERM {
            return .unreadable
        }
        let (parent, name) = parentAndName
        defer { close(parent) }
        var metadata = stat()
        guard fstatat(parent, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
            switch errno {
            case ENOENT: return .missing
            case EACCES, EPERM: return .unreadable
            default: throw fileStoreError()
            }
        }
        guard (metadata.st_mode & S_IFMT) == S_IFREG else { return .notARegularFile }
#if canImport(Darwin)
        // Finder aliases are regular files, but Launch Services follows them even when their
        // name says PDF. Read FinderInfo relative to the checked parent without following links.
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_FNDRINFO)
        var finderInfo = [UInt8](repeating: 0, count: 36) // Four-byte length, then 32-byte FinderInfo.
        let result = finderInfo.withUnsafeMutableBytes {
            getattrlistat(parent, name, &attributes, $0.baseAddress, $0.count, UInt(FSOPT_NOFOLLOW))
        }
        guard result == 0 else {
            if errno == ENOENT { return .missing }
            if errno == EACCES || errno == EPERM { return .unreadable }
            throw fileStoreError()
        }
        // Finder flags are big-endian at byte eight; 0x8000 marks an alias.
        guard finderInfo[12] & 0x80 == 0 else { return .notARegularFile }
#endif
        // stat does not check permission to read the leaf. Effective access also honors ACLs,
        // without opening or hydrating an evicted document just to check permission.
        guard faccessat(parent, name, R_OK, AT_EACCESS) == 0 else {
            if errno == ENOENT { return .missing }
            if errno == EACCES || errno == EPERM { return .unreadable }
            throw fileStoreError()
        }
        return .regular(executable: metadata.st_mode & 0o111 != 0)
    }

    public func snapshotRegularFile(_ path: RelativePath, checksCancellation: Bool = true) throws -> FileSnapshotState {
        guard let read = try stampedSnapshot(path, checksCancellation: checksCancellation) else { return .missing }
        return .present(read.snapshot)
    }

    /// `snapshotRegularFile` for «Sposta nel Cestino»: also keeps the file's state from before
    /// the hash, so `trashRegularFile(_:verified:)` does not read the file again. `nil` when
    /// there is no file.
    public func snapshotRegularFileForTrash(_ path: RelativePath) throws -> VerifiedFileSnapshot? {
        try stampedSnapshot(path, checksCancellation: true)
    }

    private func stampedSnapshot(_ path: RelativePath, checksCancellation: Bool) throws -> VerifiedFileSnapshot? {
        try requireMovablePath(path)
        let (parent, name): (Int32, String)
        do { (parent, name) = try parentDirectory(for: path, create: false) }
        catch where errno == ENOENT { return nil }
        defer { close(parent) }
        let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 { if errno == ENOENT { return nil }; throw fileStoreError() }
        defer { close(fd) }
        try requireRegularFile(fd)
        let identity = try Self.identity(of: fd)
        // Taken before the hash, so any write since the read began changes it.
        let stamp = try Self.contentStamp(of: fd)
        let snapshot = FileSnapshot(device: identity.device, inode: identity.inode, sha256: try sha256(of: fd, checksCancellation: checksCancellation))
        return VerifiedFileSnapshot(snapshot: snapshot, stamp: stamp)
    }

    public func regularFileIdentity(_ path: RelativePath) throws -> DirectoryIdentity? {
        try requireMovablePath(path)
        let (parent, name): (Int32, String)
        do { (parent, name) = try parentDirectory(for: path, create: false) }
        catch where errno == ENOENT { return nil }
        defer { close(parent) }
        let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 { if errno == ENOENT { return nil }; throw fileStoreError() }
        defer { close(fd) }
        try requireRegularFile(fd)
        let identity = try Self.identity(of: fd)
        return DirectoryIdentity(device: identity.device, inode: identity.inode)
    }

    public func destinationIsOccupied(_ path: RelativePath) throws -> Bool {
        try requireMovablePath(path)
        let (parent, name): (Int32, String)
        do { (parent, name) = try parentDirectory(for: path, create: false) }
        catch where errno == ENOENT { return false }
        defer { close(parent) }
        var metadata = stat()
        if fstatat(parent, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        if errno == ENOENT { return false }
        throw fileStoreError()
    }

    func downloadDestinationIsOccupied(_ path: RelativePath) throws -> Bool {
        try requireMovablePath(path)
        var parent = dup(rootFD)
        guard parent >= 0 else { throw fileStoreError() }
        defer { close(parent) }
        for (index, component) in path.components.enumerated() {
            let matches = try directoryEntryNames(at: parent).filter { PathKey.of($0) == PathKey.of(component) }
            guard !matches.isEmpty else { return false }
            if index == path.components.count - 1 { return true }
            guard matches.count == 1 else { return false }
            let next = openat(parent, matches[0], O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard next >= 0 else {
                if errno == ENOENT || errno == ENOTDIR || errno == ELOOP { return false }
                throw fileStoreError()
            }
            close(parent)
            parent = next
        }
        return false
    }

    public func migrationDestinationIsOccupied(_ path: RelativePath) throws -> Bool {
        try requireMovablePath(path)
        var parent = dup(rootFD)
        guard parent >= 0 else { throw fileStoreError() }
        defer { close(parent) }
        for (index, component) in path.components.enumerated() {
            let match = Self.migrationDirectoryEntryMatch(component, entries: try directoryEntryNames(at: parent))
            switch match {
            case .missing:
                return false
            case .differentSpelling, .ambiguous:
                return true
            case .exact:
                if index == path.components.count - 1 { return true }
                let next = openat(parent, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                guard next >= 0 else {
                    if errno == ENOENT || errno == ENOTDIR || errno == ELOOP { return true }
                    throw fileStoreError()
                }
                close(parent)
                parent = next
            }
        }
        return false
    }

    static func migrationDirectoryEntryMatch(_ component: String, entries: [String]) -> MigrationDirectoryEntryMatch {
        let key = PathKey.of(component)
        let matches = entries.filter { PathKey.of($0) == key }
        guard matches.count == 1 else { return matches.isEmpty ? .missing : .ambiguous }
        return matches[0].utf8.elementsEqual(component.utf8) ? .exact : .differentSpelling
    }

    public func moveRegularFile(from source: RelativePath, to destination: RelativePath, expected: FileSnapshot) throws {
        try moveRegularFile(from: source, to: destination, expected: expected, preservingCurrentContents: false)
    }

    public func moveRegularFilePreservingCurrentContents(from source: RelativePath, to destination: RelativePath, expected: FileSnapshot) throws {
        try moveRegularFile(from: source, to: destination, expected: expected, preservingCurrentContents: true)
    }

    private func moveRegularFile(from source: RelativePath, to destination: RelativePath, expected: FileSnapshot, preservingCurrentContents: Bool) throws {
        try requireMovablePath(source)
        try requireMovablePath(destination)
        guard source != destination else { return }
        try beforeMove?(source, destination)
        let (sourceParent, sourceName) = try parentDirectory(for: source, create: false)
        defer { close(sourceParent) }
        let sourceFD = openat(sourceParent, sourceName, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard sourceFD >= 0 else { throw fileStoreError() }
        defer { close(sourceFD) }
        try requireRegularFile(sourceFD)
        guard try Self.identity(of: sourceFD) == FileIdentity(device: expected.device, inode: expected.inode) else { throw FileStoreError.localChanged }
        if !preservingCurrentContents {
            guard try sha256(of: sourceFD, checksCancellation: false) == expected.sha256 else { throw FileStoreError.localChanged }
        }
        let (destinationParent, destinationName) = try parentDirectory(for: destination, create: true)
        defer { close(destinationParent) }
        var current = stat()
        guard fstatat(sourceParent, sourceName, &current, AT_SYMLINK_NOFOLLOW) == 0,
              Int64(current.st_dev) == expected.device, UInt64(current.st_ino) == expected.inode else { throw FileStoreError.localChanged }
        if renameatx_np(sourceParent, sourceName, destinationParent, destinationName, UInt32(RENAME_EXCL)) != 0 {
            guard errno == EEXIST else { throw fileStoreError() }
            // Only the letter case changes (`slide.pdf` → `Slide.pdf`, sync rules §1.1): on a
            // case-insensitive volume the destination name already resolves to this very file,
            // so the exclusive rename refuses it. Renaming over it then replaces nothing: it is
            // the file being renamed, checked by identity right here. Any other file at the
            // destination still refuses the rename.
            var there = stat()
            guard source.comparisonKey == destination.comparisonKey,
                  fstatat(destinationParent, destinationName, &there, AT_SYMLINK_NOFOLLOW) == 0,
                  Int64(there.st_dev) == expected.device, UInt64(there.st_ino) == expected.inode else { throw FileStoreError.destinationExists }
            guard renameat(sourceParent, sourceName, destinationParent, destinationName) == 0 else { throw fileStoreError() }
        }
        do { try syncDirectory(sourceParent); try syncDirectory(destinationParent) }
        catch { throw FileStoreError.mutationNotDurable }
    }

    /// Exchanges two regular files in one atomic rename (`RENAME_SWAP`), each checked to still be
    /// the file that was hashed. Used when Moodle swaps two files' places, so neither ever needs a
    /// temporary name that a crash could strand. Throws `unsupported` on a volume that cannot swap.
    public func swapRegularFiles(_ first: RelativePath, expected firstSnapshot: FileSnapshot, with second: RelativePath, expected secondSnapshot: FileSnapshot) throws {
        try requireMovablePath(first)
        try requireMovablePath(second)
        let (firstParent, firstName) = try parentDirectory(for: first, create: false)
        defer { close(firstParent) }
        let (secondParent, secondName) = try parentDirectory(for: second, create: false)
        defer { close(secondParent) }
        for (parent, name, snapshot) in [(firstParent, firstName, firstSnapshot), (secondParent, secondName, secondSnapshot)] {
            let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { throw FileStoreError.localChanged }
            defer { close(fd) }
            try requireRegularFile(fd)
            guard try Self.identity(of: fd) == FileIdentity(device: snapshot.device, inode: snapshot.inode),
                  try sha256(of: fd, checksCancellation: false) == snapshot.sha256 else { throw FileStoreError.localChanged }
            var current = stat()
            guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  Int64(current.st_dev) == snapshot.device, UInt64(current.st_ino) == snapshot.inode else { throw FileStoreError.localChanged }
        }
        guard renameatx_np(firstParent, firstName, secondParent, secondName, UInt32(RENAME_SWAP)) == 0 else {
            if errno == ENOTSUP || errno == EINVAL { throw FileStoreError.unsupported }
            throw fileStoreError()
        }
        do { try syncDirectory(firstParent); try syncDirectory(secondParent) }
        catch { throw FileStoreError.mutationNotDurable }
    }

    /// Moves a regular file to the Trash, where the user can still recover it, provided it is
    /// still the file that was hashed (`expected`).
    ///
    /// Where the volume allows it, the verified file is pinned by a hard link in a private staging
    /// folder and that link is what goes to the Trash: the user's path is only unlinked after the
    /// trash, once the file there is proven to still be the same, unchanged one, so a change at any
    /// moment leaves it in place. Volumes without hard links (exFAT/FAT, some network or
    /// FileProvider folders) refuse the link, and a staging folder on another device cannot hold
    /// one; there the file is trashed by its path after a last check (`trashWithoutHardLink`), so
    /// the choice keeps working there as it did in released versions (#182).
    ///
    /// The pinning link shares the verified source's inode, so hashing it again adds a full
    /// read without protecting the final unlink (#185). Check its identity and cancellation
    /// before Trash, then hash the still-open source before unlinking the user's path: an edit
    /// meanwhile leaves that path in place. This final read cannot be cancelled once Trash acts.
    /// Answers where the Trash put the file, `nil` when that is unknown. With `restorable`, the
    /// user's own path goes to the Trash (after the same checks, as `trashWithoutHardLink`), so
    /// Finder's «Put Back» returns the file to its place (sync rules §2.2): pinning it with a
    /// hard link would trash the link from a temporary folder instead.
    @discardableResult
    public func trashRegularFile(_ path: RelativePath, expected: FileSnapshot, restorable: Bool = false) throws -> URL? {
        try trashRegularFile(path, expected: expected, restorable: restorable, snapshotStamp: nil)
    }

    /// «Sposta nel Cestino» (sync rules §2.2): a restorable move to the Trash of the file read by
    /// `snapshotRegularFileForTrash`, without hashing it again. The file must still have the
    /// identity and the `fstat` state it had before that read, so a write since then (in place
    /// or a replacement) leaves it where it is and throws `localChanged`. This is the same check
    /// the restorable path already trusted between its own hash and the Trash call
    /// (`trashWithoutHardLink`), now spanning from the snapshot's read: on APFS any write moves
    /// the ctime to the nanosecond; on HFS+, FAT and exFAT a same-size write within the
    /// timestamps' granularity can go unnoticed, and then the file still goes to the Trash,
    /// recoverable, with the exclusion recording the contents read earlier. Nothing is lost.
    @discardableResult
    public func trashRegularFile(_ path: RelativePath, verified: VerifiedFileSnapshot) throws -> URL? {
        try trashRegularFile(path, expected: verified.snapshot, restorable: true, snapshotStamp: verified.stamp)
    }

    private func trashRegularFile(_ path: RelativePath, expected: FileSnapshot, restorable: Bool, snapshotStamp: ContentStamp?) throws -> URL? {
        try requireMovablePath(path)
        let namedRoot = open(rootURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard namedRoot >= 0 else { throw FileStoreError.localChanged }
        defer { close(namedRoot) }
        guard try Self.identity(of: namedRoot) == Self.identity(of: rootFD) else { throw FileStoreError.localChanged }
        let (parent, name) = try parentDirectory(for: path, create: false)
        defer { close(parent) }
        let source = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard source >= 0 else { throw fileStoreError() }
        defer { close(source) }
        try requireRegularFile(source)
        let identity = FileIdentity(device: expected.device, inode: expected.inode)
        let verifiedStamp: ContentStamp
        if let snapshotStamp {
            // Already hashed by the snapshot, after `snapshotStamp` was taken: the same state now
            // means no write since that read began (see `trashRegularFile(_:verified:)`).
            guard try Self.identity(of: source) == identity, try Self.contentStamp(of: source) == snapshotStamp else { throw FileStoreError.localChanged }
            verifiedStamp = snapshotStamp
        } else {
            // Taken before the hash, so the fallback's last check sees any write since the read began.
            verifiedStamp = try Self.contentStamp(of: source)
            guard try Self.identity(of: source) == identity,
                  try sha256(of: source, checksCancellation: true) == expected.sha256 else { throw FileStoreError.localChanged }
        }
        if restorable {
            return try trashWithoutHardLink(path, parent: parent, name: name, source: source, identity: identity, verifiedStamp: verifiedStamp)
        }
        #if canImport(Darwin)
        let stagingURL = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: rootURL, create: true)
        #else
        var template = Array(FileManager.default.temporaryDirectory.appending(path: "beepbar-trash-XXXXXX").path.utf8CString)
        guard mkdtemp(&template) != nil else { throw fileStoreError() }
        let stagingURL = URL(fileURLWithPath: String(cString: template))
        #endif
        let staging = open(stagingURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard staging >= 0 else { throw fileStoreError() }
        defer {
            _ = unlinkat(staging, name, 0)
            close(staging)
            _ = rmdir(stagingURL.path)
        }
        guard fchmod(staging, S_IRWXU) == 0 else { throw FileStoreError.ioFailure }
        // A staging folder on another device cannot hold a hard link to the file (#182).
        guard try Self.identity(of: staging).device == identity.device else {
            return try trashWithoutHardLink(path, parent: parent, name: name, source: source, identity: identity, verifiedStamp: verifiedStamp)
        }
        let linkFailure = hardLink(parent, name, staging, name)
        if linkFailure != 0 {
            guard Self.meansNoHardLinks(linkFailure) else { throw linkFailure == ELOOP ? FileStoreError.symbolicLink : FileStoreError.ioFailure }
            return try trashWithoutHardLink(path, parent: parent, name: name, source: source, identity: identity, verifiedStamp: verifiedStamp)
        }
        let staged = openat(staging, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard staged >= 0 else { throw FileStoreError.localChanged }
        defer { close(staged) }
        try requireRegularFile(staged)
        guard try Self.identity(of: staged) == identity else { throw FileStoreError.localChanged }
        try Task.checkCancellation()
        let namedStaging = open(stagingURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard namedStaging >= 0 else { throw FileStoreError.localChanged }
        defer { close(namedStaging) }
        guard try Self.identity(of: namedStaging) == Self.identity(of: staging) else { throw FileStoreError.localChanged }
        let location: URL?
        do { location = try trash(stagingURL.appending(path: name, directoryHint: .notDirectory)) }
        catch FileStoreError.unsupported { throw FileStoreError.unsupported }
        catch { throw FileStoreError.ioFailure }
        var current = stat()
        guard try sha256(of: source, checksCancellation: false) == expected.sha256,
              fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              (current.st_mode & S_IFMT) == S_IFREG,
              Int64(current.st_dev) == identity.device, UInt64(current.st_ino) == identity.inode else { throw FileStoreError.localChanged }
        guard unlinkat(parent, name, 0) == 0 else { throw fileStoreError() }
        return location
    }

    /// Puts a file this store moved to the Trash back at `destination` (Undo of «Sposta nel
    /// Cestino», sync rules §2.3), creating missing parent folders. Only the item still at
    /// `location` with `identity` moves, with an exclusive rename: something else there, or
    /// nothing, throws `localChanged`; a file at `destination` throws `destinationExists`; a
    /// Trash on another volume (a rename cannot cross it) throws `unsupported`. Nothing changes
    /// in those cases.
    public func restoreFromTrash(_ location: URL, identity: DirectoryIdentity, to destination: RelativePath) throws {
        try requireMovablePath(destination)
        // By path, without opening the Trash folder: macOS protects `~/.Trash` from listing, not
        // from a rename of an item whose path the app was given.
        var current = stat()
        guard lstat(location.path, &current) == 0,
              (current.st_mode & S_IFMT) == S_IFREG,
              Int64(current.st_dev) == identity.device, UInt64(current.st_ino) == identity.inode else { throw FileStoreError.localChanged }
        guard try Self.identity(of: rootFD).device == identity.device else { throw FileStoreError.unsupported }
        let (destinationParent, destinationName) = try parentDirectory(for: destination, create: true)
        defer { close(destinationParent) }
        guard renameatx_np(AT_FDCWD, location.path, destinationParent, destinationName, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EXDEV { throw FileStoreError.unsupported }
            if errno == ENOENT { throw FileStoreError.localChanged }
            throw fileStoreError()
        }
        do { try syncDirectory(destinationParent) }
        catch { throw FileStoreError.mutationNotDurable }
    }

    /// `linkat` errors that mean "this volume (or this pair of folders) cannot hard-link", as
    /// opposed to a failure the fallback would not fix: exFAT/FAT answer `ENOTSUP`, some network
    /// and FileProvider folders `EPERM`, and two devices `EXDEV` (#182).
    static func meansNoHardLinks(_ error: Int32) -> Bool {
        error == ENOTSUP || error == EOPNOTSUPP || error == EPERM || error == EXDEV
    }

    /// Trashes the file by its path, for volumes that cannot pin it with a hard link (#182).
    /// `trashRegularFile` has already proven that `source` is the expected file with the expected
    /// contents, and recorded its `fstat` state before that read (`verifiedStamp`).
    ///
    /// What is guaranteed, checked immediately before the Trash call, after the last point where
    /// cancelling stops the action (nothing has changed on disk until then):
    /// - the open file still has the state it had before its verified read, so a write since then
    ///   (in place, or a replacement that unlinked it) leaves the file where it is and throws
    ///   `localChanged`;
    /// - the path, as the Trash will resolve it from `rootURL`, still names the verified file: the
    ///   named parent folder is the folder reached through `O_NOFOLLOW` from the pinned root, so a
    ///   moved root or a folder swapped for a symbolic link is refused, and the entry at the name
    ///   is still the verified regular file;
    /// - after the Trash call, if the verified file is still at its path, the Trash took something
    ///   else: the user's file is untouched and `localChanged` is thrown, never success.
    ///
    /// What is not: the Trash API takes a path, not a descriptor, so a change landing between the
    /// last check and the moment the Trash moves the item cannot be refused. A write to the file
    /// in that window goes to the Trash with it, and a file put at the path (or a folder swapped)
    /// in that window goes to the Trash instead, with the verified file left in place and the
    /// action reported as changed. In every case the item is in the Trash, recoverable, never
    /// deleted. The window lasts only as long as the Trash call takes to move the item, never the
    /// verified read, and is narrower than in released versions, which trashed by path with no
    /// check between the hash and the Trash call. On
    /// FAT and exFAT the timestamps are coarse (2 s / 10 ms) and there is no real ctime, so a
    /// same-size in-place write during the verified read can also go unnoticed there. No hash is
    /// repeated after the Trash call: unlike the hard-link path there is nothing left to guard,
    /// since the file is already in the Trash whatever the result.
    private func trashWithoutHardLink(_ path: RelativePath, parent: Int32, name: String, source: Int32, identity: FileIdentity, verifiedStamp: ContentStamp) throws -> URL? {
        try Task.checkCancellation()
        guard try Self.contentStamp(of: source) == verifiedStamp else { throw FileStoreError.localChanged }
        let url = rootURL.appending(path: path.value, directoryHint: .notDirectory)
        let namedParent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard namedParent >= 0 else { throw FileStoreError.localChanged }
        defer { close(namedParent) }
        var current = stat()
        guard try Self.identity(of: namedParent) == Self.identity(of: parent),
              fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              (current.st_mode & S_IFMT) == S_IFREG,
              Int64(current.st_dev) == identity.device, UInt64(current.st_ino) == identity.inode else { throw FileStoreError.localChanged }
        let location: URL?
        do { location = try trash(url) }
        catch FileStoreError.unsupported { throw FileStoreError.unsupported }
        catch { throw FileStoreError.ioFailure }
        var after = stat()
        if fstatat(parent, name, &after, AT_SYMLINK_NOFOLLOW) == 0,
           Int64(after.st_dev) == identity.device, UInt64(after.st_ino) == identity.inode { throw FileStoreError.localChanged }
        return location
    }

    /// Removes the directories that held `path` while they are empty, deepest first, stopping at the
    /// first one that still has an entry. The top-level course folder is never removed: its sync
    /// scope records its identity. `rmdir` only succeeds on an empty directory, so nothing a user
    /// put there (even a `.DS_Store`) can be lost.
    public func removeEmptyParentDirectories(of path: RelativePath) throws {
        try requireMovablePath(path)
        let components = path.components
        guard components.count > 2 else { return }
        for length in stride(from: components.count - 1, through: 2, by: -1) {
            let parent: Int32
            do { parent = try directoryFD(for: Array(components.prefix(length - 1)), create: false) }
            catch { return }
            defer { close(parent) }
            guard unlinkat(parent, components[length - 1], AT_REMOVEDIR) == 0 else { return }
            _ = fsync(parent)
        }
    }

    /// Returns the subset of `paths` that currently exist as regular files, using one `fstatat` per
    /// path and never reading file contents. Directories, symbolic links and other non-regular
    /// entries, as well as paths whose parent is missing or is no longer a directory, are reported
    /// as absent rather than thrown.
    ///
    /// Each distinct parent directory is resolved once per call and its descriptor reused for the
    /// files it holds (R03, #111, PR #142). A run with nothing new checks every tracked file this
    /// way, and resolving `Corso/Modulo` again for each of its files cost one `dup`, one `openat`
    /// per component and as many `close` calls per file, several times the one `fstatat` that
    /// answers the question (measurements in the R03 section of `docs/performance-plan.md`).
    ///
    /// The checks are the ones the per-file version made: every directory is reached from the
    /// root descriptor pinned at `init` through `O_NOFOLLOW` opens, and each name is looked at
    /// with `AT_SYMLINK_NOFOLLOW`, so no symbolic link is followed and no path is resolved outside
    /// the root. A missing directory, a file where a directory should be, or a symbolic link in the
    /// path makes only that directory's files absent; any other error (a folder that cannot be
    /// opened or searched) still fails the whole call rather than being read as a deletion.
    /// `ExistingRegularFilesSafetyTests` pins each of these.
    ///
    /// The one difference is timing. A directory replaced or moved while this call is checking
    /// its files is noticed by the next call instead of at the next file, and a folder moved out
    /// of the root during the call still has its files checked through the descriptor already
    /// held. The per-file version had the same window for one file at a time. The answer was
    /// already a snapshot that can go stale right after the `fstatat`; what a stale answer does
    /// depends on the caller in `SyncCoordinator`:
    /// - reconciliation (`itemsRequiringReconciliation`): a stale "present" skips the item until
    ///   the next run; a stale "absent" sends it to `inspect`/`install`, whose expected-state
    ///   checks refuse to overwrite anything;
    /// - files removed from Moodle (`vanishedFiles`): a stale "absent" drops the open entry for
    ///   that file (the next run that sees the file creates it again, with a new id and detection
    ///   date) or skips adopting it for a re-upload, which is then downloaded as usual; a stale
    ///   "present" reads the file again before opening an entry, or keeps an open one whose action
    ///   re-checks the file;
    /// - ghost name reservation: a stale "absent" frees a name a newcomer may pick, and installing
    ///   there still goes through `RENAME_EXCL`, so an existing file is never replaced; a stale
    ///   "present" only reserves a name for one run;
    /// - an open "moved" entry: a stale "present" keeps the entry, whose action re-checks the file;
    ///   a stale "absent" reads the source again.
    /// Local data safety is therefore unchanged: no answer of this call can make sync overwrite or
    /// delete a file. Descriptors live only for this call, never in a cache, so a later call never
    /// trusts a directory it did not open itself.
    /// The file identity of each of `paths` that is a regular file, read with one `fstatat` per
    /// path and never the contents, with the same traversal rules as `existingRegularFiles`
    /// (one resolution per parent directory, no symbolic link followed). Absent paths are left out.
    ///
    /// A sync reads this instead of `existingRegularFiles` for tracked files, so recognizing a
    /// file the user renames later (sync rules §1.2) costs no extra system call.
    public func regularFileIdentities(_ paths: [RelativePath]) throws -> [RelativePath: DirectoryIdentity] {
        var identities: [RelativePath: DirectoryIdentity] = [:]
        var namesByParent: [[String]: [(path: RelativePath, name: String)]] = [:]
        var parents: [[String]] = []
        for path in paths {
            let components = path.components
            let parent = Array(components.dropLast())
            if namesByParent[parent] == nil { parents.append(parent) }
            namesByParent[parent, default: []].append((path, components.last!))
        }
        for parent in parents {
            try Task.checkCancellation()
            let directory: Int32
            do {
                directory = try directoryFD(for: parent, create: false)
            } catch FileStoreError.symbolicLink {
                continue
            } catch where errno == ENOENT || errno == ENOTDIR {
                continue
            }
            defer { close(directory) }
            for (path, name) in namesByParent[parent]! {
                try Task.checkCancellation()
                var metadata = stat()
                guard fstatat(directory, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                    if errno == ENOENT || errno == ENOTDIR { continue }
                    throw fileStoreError()
                }
                if (metadata.st_mode & S_IFMT) == S_IFREG {
                    identities[path] = DirectoryIdentity(device: Int64(metadata.st_dev), inode: UInt64(metadata.st_ino))
                }
            }
        }
        return identities
    }

    /// Every regular file under `folder`, with its identity and size, for recognizing tracked
    /// files the user renamed or moved in Finder (sync rules §1.2). Reads no contents.
    ///
    /// Directories are opened from the pinned root with `O_NOFOLLOW` and entries are looked at
    /// with `AT_SYMLINK_NOFOLLOW`, so a symbolic link is never followed out of the folder. The
    /// private `.beepbar` folder is skipped. A subfolder that cannot be opened is skipped rather
    /// than failing the whole walk: a file in it is simply not recognized, and recognition only
    /// ever avoids a download. At most `limit` files are returned; past it the walk stops, so a
    /// course folder holding someone's whole photo library cannot make a sync unbounded.
    public func regularFiles(under folder: RelativePath, limit: Int = 50_000) throws -> [LocalFileEntry] {
        try requireMovablePath(folder)
        var found: [LocalFileEntry] = []
        var pending: [[String]] = [folder.components]
        while let components = pending.popLast() {
            try Task.checkCancellation()
            let directory: Int32
            do { directory = try directoryFD(for: components, create: false) }
            catch { if components == folder.components { if errno == ENOENT || errno == ENOTDIR { return [] }; throw error }; continue }
            defer { close(directory) }
            for name in try directoryEntryNames(at: directory) where name != "." && name != ".." {
                guard !ReservedNamespace.isReservedComponent(name) else { continue }
                var metadata = stat()
                guard fstatat(directory, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                switch metadata.st_mode & S_IFMT {
                case S_IFDIR:
                    if components.count < 64 { pending.append(components + [name]) }
                case S_IFREG:
                    guard let path = try? RelativePath((components + [name]).joined(separator: "/")) else { continue }
                    found.append(LocalFileEntry(
                        path: path, identity: DirectoryIdentity(device: Int64(metadata.st_dev), inode: UInt64(metadata.st_ino)), size: Int64(metadata.st_size),
                        modified: Int64(metadata.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(metadata.st_mtimespec.tv_nsec),
                        changed: Int64(metadata.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(metadata.st_ctimespec.tv_nsec)))
                    if found.count >= limit { return found }
                default:
                    continue
                }
            }
        }
        return found
    }

    public func existingRegularFiles(_ paths: [RelativePath]) throws -> Set<RelativePath> {
        var existing: Set<RelativePath> = []
        var namesByParent: [[String]: [(path: RelativePath, name: String)]] = [:]
        var parents: [[String]] = []
        for path in paths {
            let components = path.components
            let parent = Array(components.dropLast())
            if namesByParent[parent] == nil { parents.append(parent) }
            namesByParent[parent, default: []].append((path, components.last!))
        }
        for parent in parents {
            try Task.checkCancellation()
            let directory: Int32
            do {
                directory = try directoryFD(for: parent, create: false)
            } catch FileStoreError.symbolicLink {
                continue
            } catch where errno == ENOENT || errno == ENOTDIR {
                continue
            }
            defer { close(directory) }
            for (path, name) in namesByParent[parent]! {
                try Task.checkCancellation()
                var metadata = stat()
                guard fstatat(directory, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                    if errno == ENOENT || errno == ENOTDIR { continue }
                    throw fileStoreError()
                }
                if (metadata.st_mode & S_IFMT) == S_IFREG { existing.insert(path) }
            }
        }
        return existing
    }

    public func renameTopLevelDirectory(from old: String, to new: String, expectedIdentity: DirectoryIdentity? = nil) throws {
        guard isSafeTopLevelName(old), isSafeTopLevelName(new) else { throw FileStoreError.invalidStage }
        let oldFD = openat(rootFD, old, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard oldFD >= 0 else { throw fileStoreError() }
        defer { close(oldFD) }
        if let expectedIdentity {
            let identity = try Self.identity(of: oldFD)
            guard DirectoryIdentity(device: identity.device, inode: identity.inode) == expectedIdentity else { throw FileStoreError.invalidStage }
            var current = stat()
            guard fstatat(rootFD, old, &current, AT_SYMLINK_NOFOLLOW) == 0 else { throw fileStoreError() }
            guard (current.st_mode & S_IFMT) == S_IFDIR,
                  Int64(current.st_dev) == expectedIdentity.device, UInt64(current.st_ino) == expectedIdentity.inode else { throw FileStoreError.invalidStage }
        }
        guard renameatx_np(rootFD, old, rootFD, new, UInt32(RENAME_EXCL)) == 0 else { throw fileStoreError() }
        do { try syncDirectory(rootFD) }
        catch { throw FileStoreError.mutationNotDurable }
    }

    public func topLevelDirectoryIdentity(_ name: String) throws -> DirectoryIdentity? {
        guard isSafeTopLevelName(name) else { throw FileStoreError.invalidStage }
        let fd = openat(rootFD, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 { if errno == ENOENT { return nil }; throw fileStoreError() }
        defer { close(fd) }
        let identity = try Self.identity(of: fd)
        return DirectoryIdentity(device: identity.device, inode: identity.inode)
    }

    public func ensureTopLevelDirectory(_ name: String) throws -> (identity: DirectoryIdentity, created: Bool) {
        guard isSafeTopLevelName(name) else { throw FileStoreError.invalidStage }
        if mkdirat(rootFD, name, S_IRWXU) == 0 {
            guard let identity = try topLevelDirectoryIdentity(name) else { throw fileStoreError() }
            return (identity, true)
        }
        guard errno == EEXIST, let identity = try topLevelDirectoryIdentity(name) else { throw fileStoreError() }
        return (identity, false)
    }

    public func topLevelDirectoryState(_ name: String) throws -> TopLevelDirectoryState {
        guard isSafeTopLevelName(name) else { throw FileStoreError.invalidStage }
        let fd = openat(rootFD, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 { if errno == ENOENT { return .missing }; throw fileStoreError() }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0 else { throw fileStoreError() }
        return (metadata.st_mode & S_IFMT) == S_IFDIR ? .directory : .other
    }

    public func createStage() throws -> StageHandle {
        let fd = try directoryFD(for: [".beepbar", "staging"], create: true)
        defer { close(fd) }
        let name = UUID().uuidString + ".partial"
        let stage = openat(fd, name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard stage >= 0 else { throw fileStoreError() }
        defer { close(stage) }
        return StageHandle(name: name, identity: try Self.identity(of: stage), relativePath: try RelativePath(internal: ".beepbar/staging/\(name)"))
    }

    /// Creates a stage exactly as `createStage()` does (same name, flags and 0600 mode, so the
    /// installed file gets the same permissions as before) but returns the open read-write
    /// descriptor too, so `RemoteDownloader` can write the response body straight into it (#250).
    /// The caller owns the descriptor and must close it. On any error here the descriptor is
    /// closed and the stage is removed.
    func openDownloadStage() throws -> (StageHandle, Int32) {
        let staging = try directoryFD(for: [".beepbar", "staging"], create: true)
        defer { close(staging) }
        let name = UUID().uuidString + ".partial"
        let fd = openat(staging, name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw fileStoreError() }
        do {
            let handle = StageHandle(name: name, identity: try Self.identity(of: fd), relativePath: try RelativePath(internal: ".beepbar/staging/\(name)"))
            return (handle, fd)
        } catch {
            close(fd)
            unlinkat(staging, name, 0)
            throw error
        }
    }

    /// Hands a completed download over as a `StagedArtifact` (#250).
    ///
    /// `sha256` was computed by the downloader from the received bytes in the same pass that wrote
    /// them, as the previous import computed it from the temporary file it copied; this function
    /// does not read the contents again. A same-user process writing into the live stage is outside
    /// the model, exactly as it was on the copy-based path. Before the hand-off it rechecks that the
    /// path still names the same file (identity) and that its size is the one reported.
    func downloadedArtifact(_ stage: StageHandle, sha256: String, size: Int64) throws -> StagedArtifact {
        let staging = try directoryFD(for: [".beepbar", "staging"], create: false)
        defer { close(staging) }
        let fd = try openStage(stage, in: staging, flags: O_RDONLY)
        defer { close(fd) }
        guard try fileSize(of: fd) == size else { throw FileStoreError.sizeMismatch }
        return StagedArtifact(name: stage.name, identity: stage.identity, stagePath: stage.relativePath, sha256: sha256, size: size)
    }

    public func write(_ data: Data, to stage: StageHandle) throws {
        let staging = try directoryFD(for: [".beepbar", "staging"], create: false)
        defer { close(staging) }
        let fd = try openStage(stage, in: staging, flags: O_WRONLY | O_APPEND)
        defer { close(fd) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = posixWrite(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw fileStoreError() }
                offset += count
            }
        }
    }

    public func finalize(_ stage: StageHandle) throws -> StagedArtifact {
        let staging = try directoryFD(for: [".beepbar", "staging"], create: false)
        defer { close(staging) }
        let fd = try openStage(stage, in: staging, flags: O_RDONLY)
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw fileStoreError() }
        return StagedArtifact(name: stage.name, identity: stage.identity, stagePath: stage.relativePath, sha256: try sha256(of: fd, checksCancellation: true), size: try fileSize(of: fd))
    }

    // Once journaled, installation, displaced-copy validation and rollback finish even if the
    // caller cancels. Interruptible inspection happens before the journal is written.
    public func install(_ artifact: StagedArtifact, at path: RelativePath, expectedLocal: LocalState) throws -> InstallResult {
        let trace = PerformanceTrace.shared.begin("filesystem.install", category: .filesystem)
        defer { PerformanceTrace.shared.end("filesystem.install", category: .filesystem, state: trace) }
        let staging = try directoryFD(for: [".beepbar", "staging"], create: false)
        defer { close(staging) }
        let verified = StageHandle(name: artifact.name, identity: artifact.identity, relativePath: try RelativePath(internal: ".beepbar/staging/\(artifact.name)"))
        let stageFD = try openStage(verified, in: staging, flags: O_RDONLY)
        guard fsync(stageFD) == 0 else { close(stageFD); throw fileStoreError() }
        close(stageFD)

        let (destinationParent, destinationName) = try parentDirectory(for: path, create: true)
        defer { close(destinationParent) }
        let result: InstallResult
        switch expectedLocal {
        case .missing:
            guard renameatx_np(staging, artifact.name, destinationParent, destinationName, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { return .localChanged }
                throw fileStoreError()
            }
            result = .installedNew
        case .present(let expectedHash):
            let existing = openat(destinationParent, destinationName, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            if existing < 0 { if errno == ENOENT { return .localChanged }; throw fileStoreError() }
            defer { close(existing) }
            try requireRegularFile(existing)
            guard try currentSHA256(of: existing) == expectedHash else { return .localChanged }
            try beforeSwap?(path)
            guard renameatx_np(staging, artifact.name, destinationParent, destinationName, UInt32(RENAME_SWAP)) == 0 else {
                if errno == ENOENT { return .localChanged }
                throw fileStoreError()
            }
            let rollbackIfRemoteIsStillInstalled: () throws -> Bool = {
                let current = openat(destinationParent, destinationName, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                guard current >= 0 else { return false }
                defer { close(current) }
                try self.requireRegularFile(current)
                guard try self.sha256(of: current, checksCancellation: false) == artifact.sha256 else { return false }
                guard renameatx_np(staging, artifact.name, destinationParent, destinationName, UInt32(RENAME_SWAP)) == 0 else { throw self.fileStoreError() }
                guard fsync(staging) == 0, fsync(destinationParent) == 0 else { throw self.fileStoreError() }
                return true
            }
            do {
                let displacedFD = openat(staging, artifact.name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                guard displacedFD >= 0 else { throw fileStoreError() }
                defer { close(displacedFD) }
                try requireRegularFile(displacedFD)
                let displacedHash = try sha256(of: displacedFD, checksCancellation: false)
                guard displacedHash == expectedHash else {
                    guard try rollbackIfRemoteIsStillInstalled() else { throw FileStoreError.localChanged }
                    return .localChanged
                }
                result = .installedReplacing(rollback: RecoveryArtifact(name: artifact.name, identity: try Self.identity(of: displacedFD), relativePath: try RelativePath(internal: ".beepbar/staging/\(artifact.name)"), sha256: expectedHash))
            } catch {
                if (try? rollbackIfRemoteIsStillInstalled()) == true { return .localChanged }
                throw error
            }
        }
        guard fsync(staging) == 0, fsync(destinationParent) == 0 else { throw fileStoreError() }
        return result
    }

    /// `RENAME_SWAP` leaves no intermediate state to undo: see the Windows `FileStore`, whose
    /// replacement takes two renames, for what this hook is for.
    public func restoreInterruptedReplacement(stagePath: RelativePath, destination: RelativePath) throws {}

    public func discard(_ recovery: RecoveryArtifact) throws {
        let staging = try directoryFD(for: [".beepbar", "staging"], create: false)
        defer { close(staging) }
        let stage = StageHandle(name: recovery.name, identity: recovery.identity, relativePath: recovery.relativePath)
        let fd = try openStage(stage, in: staging, flags: O_RDONLY)
        let hash = try sha256(of: fd, checksCancellation: false)
        close(fd)
        guard hash == recovery.sha256 else { throw FileStoreError.localChanged }
        guard unlinkat(staging, recovery.name, 0) == 0 else { throw fileStoreError() }
        guard fsync(staging) == 0 else { throw fileStoreError() }
    }

    public func preserveAsConflict(_ artifact: StagedArtifact, conflictID: UUID, at path: RelativePath) throws -> RelativePath {
        let staging = try directoryFD(for: [".beepbar", "staging"], create: false)
        defer { close(staging) }
        let stage = StageHandle(name: artifact.name, identity: artifact.identity, relativePath: try RelativePath(internal: ".beepbar/staging/\(artifact.name)"))
        let fd = try openStage(stage, in: staging, flags: O_RDONLY)
        close(fd)
        let incoming = try RelativePath(internal: ".beepbar/conflicts/\(conflictID.uuidString)/\(path.value)")
        let (parent, name) = try parentDirectory(for: incoming, create: true)
        defer { close(parent) }
        guard renameatx_np(staging, artifact.name, parent, name, UInt32(RENAME_EXCL)) == 0 else { throw fileStoreError() }
        guard fsync(staging) == 0, fsync(parent) == 0 else { throw fileStoreError() }
        return incoming
    }

    public func conflictArtifact(at path: RelativePath, checksCancellation: Bool = true) throws -> StagedArtifact? {
        let components = path.components
        guard components.count >= 4, components[0] == ".beepbar", components[1] == "conflicts" else { throw FileStoreError.invalidStage }
        let (parent, name): (Int32, String)
        do {
            (parent, name) = try parentDirectory(for: path, create: false)
        } catch where errno == ENOENT {
            return nil
        }
        defer { close(parent) }
        let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 { if errno == ENOENT { return nil }; throw fileStoreError() }
        defer { close(fd) }
        try requireRegularFile(fd)
        return StagedArtifact(name: name, identity: try Self.identity(of: fd), stagePath: path, sha256: try sha256(of: fd, checksCancellation: checksCancellation), size: try fileSize(of: fd))
    }

    public func copyConflictArtifactToStage(at path: RelativePath, expectedSHA256: String) throws -> StagedArtifact {
        guard let artifact = try conflictArtifact(at: path), artifact.sha256 == expectedSHA256 else { throw FileStoreError.invalidStage }
        let sourceParent = try parentDirectory(for: path, create: false)
        defer { close(sourceParent.0) }
        let source = openat(sourceParent.0, sourceParent.1, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard source >= 0 else { throw fileStoreError() }
        defer { close(source) }
        try requireRegularFile(source)
        let stage = try createStage()
        do {
            let staging = try directoryFD(for: [".beepbar", "staging"], create: false)
            defer { close(staging) }
            let destination = try openStage(stage, in: staging, flags: O_WRONLY | O_APPEND)
            defer { close(destination) }
            var copiedBytes: Int64 = 0
            try Self.forEachChunk(of: source) { chunk in
                beforeReadChunk?(true, copiedBytes)
                try Task.checkCancellation()
                try Self.write(chunk, to: destination)
                copiedBytes += Int64(chunk.count)
            }
            let copied = try finalize(stage)
            guard copied.sha256 == expectedSHA256 && copied.size == artifact.size else { throw FileStoreError.invalidStage }
            return copied
        } catch {
            try? discard(stage)
            throw error
        }
    }

    public func discardConflictArtifact(at path: RelativePath, expectedSHA256: String) throws {
        guard let artifact = try conflictArtifact(at: path, checksCancellation: false), artifact.sha256 == expectedSHA256 else { throw FileStoreError.localChanged }
        let (parent, name) = try parentDirectory(for: path, create: false)
        defer { close(parent) }
        guard unlinkat(parent, name, 0) == 0 else { throw fileStoreError() }
        guard fsync(parent) == 0 else { throw fileStoreError() }
        let components = path.components
        guard components.count > 3 else { return }
        for index in stride(from: components.count - 2, through: 2, by: -1) {
            guard let ancestorParent = try? directoryFD(for: Array(components.prefix(index)), create: false) else { break }
            defer { close(ancestorParent) }
            guard unlinkat(ancestorParent, components[index], AT_REMOVEDIR) == 0 else { break }
            _ = fsync(ancestorParent)
        }
    }

    public func sweepUnreferencedStages(referencedPaths: Set<RelativePath>) throws {
        let referencedNames = Set(referencedPaths.compactMap { path -> String? in
            let components = path.components
            guard components.count == 3, components[0] == ".beepbar", components[1] == "staging", components[2].hasSuffix(".partial") else { return nil }
            return components[2]
        })
        let staging: Int32
        do { staging = try directoryFD(for: [".beepbar", "staging"], create: false) }
        catch where errno == ENOENT { return }
        defer { close(staging) }
        guard let directory = fdopendir(dup(staging)) else { throw fileStoreError() }
        defer { closedir(directory) }
        var removed = false
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) { String(cString: $0) }
            }
            guard name.hasSuffix(".partial"), !referencedNames.contains(name) else { continue }
            var metadata = stat()
            guard fstatat(staging, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0,
                  (metadata.st_mode & S_IFMT) == S_IFREG else { continue }
            guard unlinkat(staging, name, 0) == 0 else { throw fileStoreError() }
            removed = true
        }
        if removed, fsync(staging) != 0 { throw fileStoreError() }
    }

    public func discard(_ artifact: StagedArtifact) throws {
        let staging = try directoryFD(for: [".beepbar", "staging"], create: false)
        defer { close(staging) }
        let stage = StageHandle(name: artifact.name, identity: artifact.identity, relativePath: try RelativePath(internal: ".beepbar/staging/\(artifact.name)"))
        let fd = try openStage(stage, in: staging, flags: O_RDONLY)
        close(fd)
        guard unlinkat(staging, artifact.name, 0) == 0 else { throw fileStoreError() }
    }

    public func discard(_ stage: StageHandle) throws {
        let staging = try directoryFD(for: [".beepbar", "staging"], create: false)
        defer { close(staging) }
        let fd = try openStage(stage, in: staging, flags: O_RDONLY)
        close(fd)
        guard unlinkat(staging, stage.name, 0) == 0 else { throw fileStoreError() }
        guard fsync(staging) == 0 else { throw fileStoreError() }
    }

    public func stagedArtifact(at path: RelativePath) throws -> StagedArtifact? {
        let components = path.components
        guard components.count == 3, components[0] == ".beepbar", components[1] == "staging", components[2].hasSuffix(".partial") else { throw FileStoreError.invalidStage }
        let staging = try directoryFD(for: [".beepbar", "staging"], create: false)
        defer { close(staging) }
        let fd = openat(staging, components[2], O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 { if errno == ENOENT { return nil }; throw fileStoreError() }
        defer { close(fd) }
        try requireRegularFile(fd)
        return StagedArtifact(name: components[2], identity: try Self.identity(of: fd), stagePath: path, sha256: try sha256(of: fd, checksCancellation: false), size: try fileSize(of: fd))
    }

    private func parentDirectory(for path: RelativePath, create: Bool) throws -> (Int32, String) {
        let components = path.components
        return (try directoryFD(for: Array(components.dropLast()), create: create), components.last!)
    }

    private func directoryEntryNames(at fd: Int32) throws -> [String] {
        let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard copy >= 0 else { throw fileStoreError() }
        guard let directory = fdopendir(copy) else { close(copy); throw fileStoreError() }
        defer { closedir(directory) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                if errno != 0 { throw fileStoreError() }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) { String(cString: $0) }
            }
            names.append(name)
        }
        return names
    }

    private func isSafeTopLevelName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0) && !ReservedNamespace.isReservedTopLevelName(name)
    }

    private func requireMovablePath(_ path: RelativePath) throws {
        guard path.components.allSatisfy({ !ReservedNamespace.isReservedComponent($0) }) else { throw FileStoreError.invalidStage }
    }

    private func directoryFD(for components: [String], create: Bool) throws -> Int32 {
        pathLookups += 1
        var fd = dup(rootFD)
        guard fd >= 0 else { throw fileStoreError() }
        do {
            for component in components {
                var next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                if next < 0, errno == ENOENT, create {
                    guard mkdirat(fd, component, S_IRWXU) == 0 || errno == EEXIST else { throw fileStoreError() }
                    next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                }
                guard next >= 0 else { throw fileStoreError() }
                if component == ".beepbar" { fchflags(next, UInt32(UF_HIDDEN)) }
                close(fd)
                fd = next
            }
            return fd
        } catch { close(fd); throw error }
    }

    private func openStage(_ stage: StageHandle, in staging: Int32, flags: Int32) throws -> Int32 {
        guard stage.name.hasSuffix(".partial") else { throw FileStoreError.invalidStage }
        let fd = openat(staging, stage.name, flags | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw fileStoreError() }
        guard try Self.identity(of: fd) == stage.identity else { close(fd); throw FileStoreError.invalidStage }
        try requireRegularFile(fd)
        return fd
    }

    private func requireRegularFile(_ fd: Int32) throws {
        var metadata = stat()
        guard fstat(fd, &metadata) == 0 else { throw fileStoreError() }
        guard (metadata.st_mode & S_IFMT) == S_IFREG else { throw FileStoreError.ioFailure }
    }

    private func fileSize(of fd: Int32) throws -> Int64 {
        var metadata = stat()
        guard fstat(fd, &metadata) == 0 else { throw fileStoreError() }
        return Int64(metadata.st_size)
    }

    private func fileStoreError() -> FileStoreError { errno == ELOOP ? .symbolicLink : .ioFailure }

    private static func identity(of fd: Int32) throws -> FileIdentity {
        var metadata = stat()
        guard fstat(fd, &metadata) == 0 else { throw FileStoreError.ioFailure }
        return FileIdentity(device: Int64(metadata.st_dev), inode: UInt64(metadata.st_ino))
    }

    private func sha256(of fd: Int32, checksCancellation: Bool) throws -> String {
        try hashContents(of: fd, checksCancellation: checksCancellation).sha256
    }

    /// Hashes the file like `sha256(of:)` and remembers the result for `currentSHA256(of:)`, but
    /// only when the file's state was the same before and after the read, so a hash of half-old,
    /// half-new bytes is never stored. Belt and braces: the entry is keyed by the stamp taken
    /// before the read, which a write during the read has already left behind.
    private func rememberingSHA256(of fd: Int32, checksCancellation: Bool) throws -> String {
        let before = try Self.contentStamp(of: fd)
        let hash = try sha256(of: fd, checksCancellation: checksCancellation)
        if try Self.contentStamp(of: fd) == before, inspectedHashes.updateValue(hash, forKey: before) == nil {
            inspectedOrder.append(before)
            if inspectedOrder.count > Self.inspectedHashLimit { inspectedHashes[inspectedOrder.removeFirst()] = nil }
        }
        return hash
    }

    /// The file's current SHA-256, reusing the one `inspect` computed when the file is provably in
    /// the same state, and reading it in full otherwise, exactly as before. Used only by
    /// `install`'s check before it swaps a downloaded update in: an update used to read the user's
    /// old copy in `inspect` and again here, a whole extra read of a possibly large file.
    ///
    /// Why reuse is safe here and only here: this check is not the last line of defence. It only
    /// ever saw the open file while the swap acts on the path, so even before this memo a change
    /// in between was caught by what follows: after the atomic swap, `install` hashes the
    /// displaced copy in full and swaps back if it isn't the expected one
    /// (`InstallHashReuseTests.editBetweenCheckAndSwapIsSwappedBack`). So a change the stamp can
    /// miss (see `contentStamp(of:)`) still ends as `.localChanged` with the user's file in place;
    /// after a crash between swap and that check, recovery finds the user's bytes in staging and
    /// leaves the operation unresolved rather than deleting anything. The displaced-copy hash,
    /// `discard`, rollbacks and conflict paths have nothing behind them and must keep reading in
    /// full; never route them through here.
    ///
    /// Any difference in the stamp falls back to a full hash rather than to `.localChanged`, so the
    /// outcome never changes: a file edited and then restored to identical bytes still installs.
    private func currentSHA256(of fd: Int32) throws -> String {
        if let known = inspectedHashes[try Self.contentStamp(of: fd)] { return known }
        return try sha256(of: fd, checksCancellation: false)
    }

    /// What `fstat` says about a file's identity and content state. On APFS, the sync folder's
    /// usual home, any write changes the ctime to the nanosecond, and only the kernel sets it
    /// (`utimes` can restore the mtime, not the ctime); a save that replaces the file changes the
    /// inode. Elsewhere it is weaker: HFS+ keeps whole seconds, FAT and exFAT have no real ctime,
    /// SMB clients cache attributes, and writes through `mmap` are timestamped late everywhere.
    /// That is why only a check backed by the post-swap hash may trust it.
    private static func contentStamp(of fd: Int32) throws -> ContentStamp {
        var metadata = stat()
        guard fstat(fd, &metadata) == 0 else { throw FileStoreError.ioFailure }
        return ContentStamp(
            device: Int64(metadata.st_dev), inode: UInt64(metadata.st_ino), size: Int64(metadata.st_size),
            modified: Int64(metadata.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(metadata.st_mtimespec.tv_nsec),
            changed: Int64(metadata.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(metadata.st_ctimespec.tv_nsec)
        )
    }

    private func hashContents(of fd: Int32, checksCancellation: Bool) throws -> (sha256: String, size: Int64) {
        if checksCancellation { try Task.checkCancellation() }
        hashCount += 1
        guard lseek(fd, 0, SEEK_SET) >= 0 else { throw FileStoreError.ioFailure }
        var total: Int64 = 0
        var hash = SHA256()
        try Self.forEachChunk(of: fd) { chunk in
            beforeReadChunk?(checksCancellation, total)
            if checksCancellation { try Task.checkCancellation() }
            total += Int64(chunk.count)
            bytesHashed += Int64(chunk.count)
            hash.update(bufferPointer: chunk)
        }
        if checksCancellation { try Task.checkCancellation() }
        return (hexSHA256(hash.finalize()), total)
    }

    /// Reads `fd` from its current offset to the end into one reused 1 MiB buffer and hands each
    /// chunk to `body` as a raw pointer, valid only during the call (#251). The previous version
    /// kept memory bounded with a per-chunk autorelease pool, which worked; this removes the
    /// per-chunk `Data` allocation, the `dup`/`FileHandle` and the pool altogether, so peak memory
    /// stays a few MiB whatever the file size (the "peak memory independent of file size" budget).
    private static func forEachChunk(of fd: Int32, _ body: (UnsafeRawBufferPointer) throws -> Void) throws {
        let capacity = 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 1)
        defer { buffer.deallocate() }
        while true {
            let count = read(fd, buffer, capacity)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw FileStoreError.ioFailure }
            guard count > 0 else { return }
            try body(UnsafeRawBufferPointer(start: buffer, count: count))
        }
    }

    private static func write(_ bytes: UnsafeRawBufferPointer, to fd: Int32) throws {
        var offset = 0
        while offset < bytes.count {
            let count = posixWrite(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw FileStoreError.ioFailure }
            offset += count
        }
    }
}
#endif

/// Formats the SHA-256 bytes without allocating a formatted string for each byte (#251).
func hexSHA256(_ digest: SHA256.Digest) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var result = [UInt8]()
    result.reserveCapacity(64)
    for byte in digest {
        result.append(digits[Int(byte >> 4)])
        result.append(digits[Int(byte & 0x0f)])
    }
    return String(decoding: result, as: UTF8.self)
}

#if !os(Windows)
extension FileStore {
    /// Where a file goes when the user chooses to trash it and no caller supplied its own policy:
    /// the Finder trash. On Linux, where only the Core tests run and there is no trash, it is
    /// moved under a per-process folder in the temporary directory, so a test can still prove
    /// that nothing was deleted outright.
    public static let defaultTrash: @Sendable (URL) throws -> Void = { _ = try defaultLocatingTrash($0) }

    /// The system Trash, answering where it put the item.
    public static let defaultLocatingTrash: @Sendable (URL) throws -> URL? = {
#if canImport(Darwin)
        var resulting: NSURL?
        do { try FileManager.default.trashItem(at: $0, resultingItemURL: &resulting) }
        // A volume without Trash: the item is left where it is (sync rules §2.1).
        catch CocoaError.featureUnsupported { throw FileStoreError.unsupported }
        return resulting as URL?
#else
        let trash = FileManager.default.temporaryDirectory.appending(path: "beepbar-trash-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let destination = trash.appending(path: "\(UUID().uuidString)-\($0.lastPathComponent)", directoryHint: .notDirectory)
        try FileManager.default.moveItem(at: $0, to: destination)
        return destination
#endif
    }
}

/// `write(2)`, named so it is not shadowed by `FileStore`'s own `write` methods. Shared with
/// `RemoteDownloader`, which writes the response body to its stage with the same call.
#if canImport(Darwin)
let posixWrite = Darwin.write
#else
let posixWrite = Glibc.write
#endif
#endif
