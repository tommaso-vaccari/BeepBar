#if os(Windows)
import CWinFilesystem
import Foundation
import ucrt

/// NTFS lookups, private stages, exclusive renames, replacements and trashing use anchored
/// handles. A file another program holds open surfaces as `FileStoreError.fileInUse` before
/// anything changes. Exchanging two files has no NTFS primitive (`swapRegularFiles`).
extension FileStore {
    /// Which directory `path` names, however it is spelled. `nil` when it cannot be examined.
    public static func directoryIdentity(atPath path: String) -> DirectoryIdentity? {
        (try? WindowsNTFSRoot(URL(fileURLWithPath: path)))?.rootIdentity()
    }

    public enum RootSupport: Sendable { case supported, notNTFS, cloud, unknown }

    /// Whether the folder at `path` can hold the materials. `unknown` when it cannot be opened.
    public static func rootSupport(atPath path: String) -> RootSupport {
        guard let wide = try? WindowsNTFSRoot.rootPath(path) else { return .unknown }
        return switch Int(beepbar_root_support(Array(wide.utf16) + [0])) {
        case Int(BEEPBAR_ROOT_SUPPORTED): .supported
        case Int(BEEPBAR_ROOT_NOT_NTFS): .notNTFS
        case Int(BEEPBAR_ROOT_CLOUD): .cloud
        default: .unknown
        }
    }
}

public actor FileStore {
    private let rootDirectory: WindowsNTFSRoot
    private let layoutRootURL: URL
    private let trash: @Sendable (URL) throws -> Void
    private let beforeMove: (@Sendable (RelativePath, RelativePath) throws -> Void)?
    private var activeDownloads: [RelativePath: WindowsNTFSRoot.DownloadPins] = [:]

    /// The Windows Recycle Bin, through the shell. An item the shell could only delete for good
    /// (no Recycle Bin on that volume, or the file exceeds its quota) is left in place and
    /// reported as `unsupported`; tests replace this so they never touch the user's bin.
    public static let defaultTrash: @Sendable (URL) throws -> Void = { url in
        guard let path = url.withUnsafeFileSystemRepresentation({ $0.flatMap { String(validatingCString: $0) } }) else {
            throw FileStoreError.ioFailure
        }
        let wide = Array(path.replacingOccurrences(of: "/", with: "\\").utf16) + [0]
        switch wide.withUnsafeBufferPointer({ beepbar_recycle($0.baseAddress) }) {
        case Int32(BEEPBAR_RECYCLE_OK): return
        case Int32(BEEPBAR_RECYCLE_REFUSED): throw FileStoreError.unsupported
        default: throw FileStoreError.ioFailure
        }
    }

    public init(root: URL, trash: @escaping @Sendable (URL) throws -> Void = FileStore.defaultTrash) throws {
        try self.init(root: root, beforeMove: nil, trash: trash)
    }

    /// The hooks of the POSIX `FileStore` that have a counterpart here. `locatingTrash` wins over
    /// `trash`; its answer is not needed, because the handle knows where its file went.
    /// `syncDirectory` gets no descriptor: it runs once a move is flushed, and can fail it.
    init(root: URL, beforeMove: (@Sendable (RelativePath, RelativePath) throws -> Void)?, trash: (@Sendable (URL) throws -> Void)? = nil,
         locatingTrash: (@Sendable (URL) throws -> URL?)? = nil, beforeReadChunk: (@Sendable (Bool, Int64) -> Void)? = nil,
         syncDirectory: (@Sendable (Int32) throws -> Void)? = nil) throws {
        layoutRootURL = root.standardizedFileURL
        rootDirectory = try WindowsNTFSRoot(root, beforeReadChunk: beforeReadChunk, syncDirectory: syncDirectory)
        if let locatingTrash { self.trash = { _ = try locatingTrash($0) } } else { self.trash = trash ?? FileStore.defaultTrash }
        self.beforeMove = beforeMove
    }

    /// See the POSIX `FileStore.counters()`.
    package func counters() -> FileStoreCounters { rootDirectory.counters }
    var hashCount: Int { rootDirectory.counters.filesHashed }

    public func inspect(_ path: RelativePath, checksCancellation: Bool = true) throws -> LocalState {
        guard let snapshot = try rootDirectory.snapshot(at: path, checksCancellation: checksCancellation) else {
            return .missing
        }
        return .present(sha256: snapshot.sha256)
    }

    public func containsRegularFile(_ path: RelativePath) throws -> Bool {
        guard let entry = try rootDirectory.entry(at: path) else { return false }
        guard !entry.isDirectory else { throw FileStoreError.ioFailure }
        return true
    }

    public func openableFileState(_ path: RelativePath) throws -> OpenableFileState {
        try rootDirectory.openableState(at: path)
    }

    public func snapshotRegularFile(_ path: RelativePath, checksCancellation: Bool = true) throws -> FileSnapshotState {
        try requireMovablePath(path)
        guard let snapshot = try rootDirectory.snapshot(at: path, checksCancellation: checksCancellation) else {
            return .missing
        }
        return .present(snapshot)
    }

    public func regularFileIdentity(_ path: RelativePath) throws -> DirectoryIdentity? {
        try requireMovablePath(path)
        guard let entry = try rootDirectory.entry(at: path) else { return nil }
        guard !entry.isDirectory else { throw FileStoreError.ioFailure }
        return entry.identity
    }

    private func requireMovablePath(_ path: RelativePath) throws {
        guard path.components.allSatisfy({ !ReservedNamespace.isReservedComponent($0) }) else {
            throw FileStoreError.invalidStage
        }
    }

    public func destinationIsOccupied(_ path: RelativePath) throws -> Bool {
        try requireMovablePath(path)
        return try rootDirectory.destinationIsOccupied(path)
    }

    func downloadDestinationIsOccupied(_ path: RelativePath) throws -> Bool {
        try requireMovablePath(path)
        return try rootDirectory.downloadDestinationIsOccupied(path)
    }

    public func migrationDestinationIsOccupied(_ path: RelativePath) throws -> Bool {
        try requireMovablePath(path)
        return try rootDirectory.migrationDestinationIsOccupied(path)
    }

    /// Keep organized files usable by Explorer and the Recycle Bin (sync rules §4).
    func validateLayoutDestination(_ destination: RelativePath) throws {
        guard layoutRootURL.path.utf16.count + 1 + destination.value.utf16.count <= 259 else {
            throw LocalFileActionError.invalidName(.tooLong)
        }
    }

    public func moveRegularFile(from source: RelativePath, to destination: RelativePath, expected: FileSnapshot) throws {
        try requireMovablePath(source)
        try requireMovablePath(destination)
        if source != destination { try beforeMove?(source, destination) }
        try rootDirectory.moveFile(from: source, to: destination, expected: expected, preservingCurrentContents: false)
    }

    public func moveRegularFilePreservingCurrentContents(from source: RelativePath, to destination: RelativePath, expected: FileSnapshot) throws {
        try requireMovablePath(source)
        try requireMovablePath(destination)
        if source != destination { try beforeMove?(source, destination) }
        try rootDirectory.moveFile(from: source, to: destination, expected: expected, preservingCurrentContents: true)
    }

    /// NTFS cannot exchange two names in one step, and two renames through a temporary name
    /// could strand one file there on a crash. `SyncCoordinator` handles `unsupported` by giving
    /// one file of the cycle a numbered name, as on any macOS volume without `RENAME_SWAP`.
    public func swapRegularFiles(_ first: RelativePath, expected firstSnapshot: FileSnapshot, with second: RelativePath, expected secondSnapshot: FileSnapshot) throws {
        throw FileStoreError.unsupported
    }

    /// Answers where the Recycle Bin put the file: the handle's own path once recycled.
    @discardableResult
    /// The Recycle Bin always records the original place, so `restorable` changes nothing here.
    public func trashRegularFile(_ path: RelativePath, expected: FileSnapshot, restorable: Bool = false) throws -> URL? {
        try requireMovablePath(path)
        return try rootDirectory.trash(path, expected: expected, using: trash)
    }

    /// Undo from the Recycle Bin is not offered on Windows yet (sync rules §2.3): restoring by
    /// rename would leave the bin's own record of the item behind. «Scarica di nuovo» and the
    /// bin's own «Ripristina» remain.
    public func restoreFromTrash(_ location: URL, identity: DirectoryIdentity, to destination: RelativePath) throws {
        throw FileStoreError.unsupported
    }

    public func removeEmptyParentDirectories(of path: RelativePath) throws {
        try requireMovablePath(path)
        rootDirectory.removeEmptyParentDirectories(of: path)
    }

    public func existingRegularFiles(_ paths: [RelativePath]) throws -> Set<RelativePath> {
        var existing: Set<RelativePath> = []
        for path in paths {
            try Task.checkCancellation()
            if try rootDirectory.isExistingRegularFile(path) { existing.insert(path) }
        }
        return existing
    }

    /// See the POSIX `FileStore.regularFileIdentities`.
    public func regularFileIdentities(_ paths: [RelativePath]) throws -> [RelativePath: DirectoryIdentity] {
        var identities: [RelativePath: DirectoryIdentity] = [:]
        for path in paths {
            try Task.checkCancellation()
            if let identity = try rootDirectory.existingRegularFileIdentity(path) { identities[path] = identity }
        }
        return identities
    }

    /// See the POSIX `FileStore.regularFiles(under:limit:)`.
    public func regularFiles(under folder: RelativePath, recursive: Bool = true, limit: Int = 50_000) throws -> [LocalFileEntry] {
        try requireMovablePath(folder)
        return try rootDirectory.regularFiles(under: folder, recursive: recursive, limit: limit)
    }

    public func renameTopLevelDirectory(from old: String, to new: String, expectedIdentity: DirectoryIdentity? = nil) throws {
        try rootDirectory.renameDirectory(from: topLevelPath(old), to: topLevelPath(new),
                                          expectedIdentity: expectedIdentity)
    }

    public func topLevelDirectoryIdentity(_ name: String) throws -> DirectoryIdentity? {
        guard let entry = try rootDirectory.entry(at: topLevelPath(name)) else { return nil }
        guard entry.isDirectory else { throw FileStoreError.ioFailure }
        return entry.identity
    }

    public func ensureTopLevelDirectory(_ name: String) throws -> (identity: DirectoryIdentity, created: Bool) {
        let directory = try rootDirectory.ensureDirectory(topLevelPath(name))
        return (directory.identity, directory.created)
    }

    public func topLevelDirectoryState(_ name: String) throws -> TopLevelDirectoryState {
        guard let entry = try rootDirectory.entry(at: topLevelPath(name)) else { return .missing }
        return entry.isDirectory ? .directory : .other
    }

    private func topLevelPath(_ name: String) throws -> RelativePath {
        guard !ReservedNamespace.isReservedTopLevelName(name), let path = try? RelativePath(name),
              path.components.count == 1, path.value.utf16.elementsEqual(name.utf16) else {
            throw FileStoreError.invalidStage
        }
        return path
    }

    public func createStage() throws -> StageHandle {
        let name = UUID().uuidString + ".partial"
        let path = try RelativePath(internal: ".beepbar/staging/\(name)")
        let identity = try rootDirectory.createStage(at: path)
        return StageHandle(name: name, identity: identity, relativePath: path)
    }

    func openDownloadStage() throws -> (StageHandle, Int32) {
        let name = UUID().uuidString + ".partial"
        let path = try RelativePath(internal: ".beepbar/staging/\(name)")
        let (stage, descriptor, pins) = try rootDirectory.openDownload(at: path, name: name)
        activeDownloads[path] = pins
        return (stage, descriptor)
    }

    func downloadedArtifact(_ stage: StageHandle, sha256: String, size: Int64) throws -> StagedArtifact {
        let artifact = try rootDirectory.downloadedArtifact(stage, sha256: sha256, size: size)
        activeDownloads.removeValue(forKey: stage.relativePath)
        return artifact
    }

    public func write(_ data: Data, to stage: StageHandle) throws {
        try rootDirectory.append(data, to: stage)
    }

    public func finalize(_ stage: StageHandle) throws -> StagedArtifact {
        try rootDirectory.finalize(stage)
    }

    public func install(_ artifact: StagedArtifact, at path: RelativePath, expectedLocal: LocalState) throws -> InstallResult {
        try requireMovablePath(path)
        switch expectedLocal {
        case .missing:
            return try rootDirectory.installNew(artifact, at: path)
        case .present(let expectedSHA256):
            return try rootDirectory.installReplacing(artifact, at: path, expectedSHA256: expectedSHA256)
        }
    }

    func restoreInterruptedReplacement(stagePath: RelativePath, destination: RelativePath,
                                       expectedSHA256: String, completedSHA256: String?) throws {
        try requireMovablePath(destination)
        try rootDirectory.restoreInterruptedReplacement(stagePath: stagePath, destination: destination,
                                                         expectedSHA256: expectedSHA256, completedSHA256: completedSHA256)
    }

    public func discard(_ recovery: RecoveryArtifact) throws {
        try rootDirectory.discardRecovery(recovery)
    }

    public func preserveAsConflict(_ artifact: StagedArtifact, conflictID: UUID, at path: RelativePath) throws -> RelativePath {
        try requireMovablePath(path)
        let incoming = try RelativePath(internal: ".beepbar/conflicts/\(conflictID.uuidString)/\(path.value)")
        guard try rootDirectory.installNew(artifact, at: incoming) == .installedNew else {
            throw FileStoreError.destinationExists
        }
        return incoming
    }

    public func conflictArtifact(at path: RelativePath, checksCancellation: Bool = true) throws -> StagedArtifact? {
        let name = try conflictArtifactName(path)
        return try rootDirectory.artifact(at: path, name: name, checksCancellation: checksCancellation)
    }

    public func copyConflictArtifactToStage(at path: RelativePath, expectedSHA256: String) throws -> StagedArtifact {
        _ = try conflictArtifactName(path)
        let stage = try createStage()
        do {
            return try rootDirectory.copyArtifact(at: path, expectedSHA256: expectedSHA256, to: stage)
        } catch {
            try? discard(stage)
            throw error
        }
    }

    public func discardConflictArtifact(at path: RelativePath, expectedSHA256: String) throws {
        _ = try conflictArtifactName(path)
        try rootDirectory.discardArtifact(at: path, expectedSHA256: expectedSHA256)
        // As on POSIX: the emptied folders of this conflict go, `.beepbar/conflicts` stays (#511).
        rootDirectory.removeEmptyParentDirectories(of: path, keeping: 2)
    }

    private func conflictArtifactName(_ path: RelativePath) throws -> String {
        let components = path.components
        guard components.count >= 4, components[0] == ".beepbar", components[1] == "conflicts",
              let name = components.last else { throw FileStoreError.invalidStage }
        return name
    }

    public func sweepUnreferencedStages(referencedPaths: Set<RelativePath>) throws {
        try rootDirectory.sweepStages(referencedPaths: referencedPaths.union(activeDownloads.keys))
    }

    public func discard(_ artifact: StagedArtifact) throws {
        try discard(StageHandle(name: artifact.name, identity: artifact.identity, relativePath: artifact.stagePath))
    }

    public func discard(_ stage: StageHandle) throws {
        defer { activeDownloads.removeValue(forKey: stage.relativePath) }
        try rootDirectory.discard(stage)
    }

    public func stagedArtifact(at path: RelativePath) throws -> StagedArtifact? {
        let components = path.components
        guard components.count == 3, components[0] == ".beepbar", components[1] == "staging",
              components[2].hasSuffix(".partial") else { throw FileStoreError.invalidStage }
        return try rootDirectory.artifact(at: path, name: components[2], checksCancellation: false)
    }
}

/// Uses the same binary CRT descriptor as the shared downloader's flush and close calls.
func posixWrite(_ fd: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
    guard let count = UInt32(exactly: count), count <= UInt32(Int32.max) else { return -1 }
    return Int(_write(fd, bytes, count))
}
#endif
