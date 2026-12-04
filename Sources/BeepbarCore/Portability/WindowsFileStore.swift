#if os(Windows)
import Foundation

/// Windows roots stay inaccessible until #255 implements containment and durable operations on NTFS.
/// Reject opening the root before any filesystem access, even when the caller supplies a trash handler.
public actor FileStore {
    public static let defaultTrash: @Sendable (URL) throws -> Void = { _ in throw FileStoreError.unsupported }

    public init(root: URL, trash: @escaping @Sendable (URL) throws -> Void = FileStore.defaultTrash) throws {
        throw FileStoreError.unsupported
    }

    public func inspect(_ path: RelativePath, checksCancellation: Bool = true) throws -> LocalState {
        throw FileStoreError.unsupported
    }

    public func containsRegularFile(_ path: RelativePath) throws -> Bool {
        throw FileStoreError.unsupported
    }

    public func openableFileState(_ path: RelativePath) throws -> OpenableFileState {
        throw FileStoreError.unsupported
    }

    public func snapshotRegularFile(_ path: RelativePath, checksCancellation: Bool = true) throws -> FileSnapshotState {
        throw FileStoreError.unsupported
    }

    public func regularFileIdentity(_ path: RelativePath) throws -> DirectoryIdentity? {
        throw FileStoreError.unsupported
    }

    public func destinationIsOccupied(_ path: RelativePath) throws -> Bool {
        throw FileStoreError.unsupported
    }

    func downloadDestinationIsOccupied(_ path: RelativePath) throws -> Bool {
        throw FileStoreError.unsupported
    }

    public func migrationDestinationIsOccupied(_ path: RelativePath) throws -> Bool {
        throw FileStoreError.unsupported
    }

    public func moveRegularFile(from source: RelativePath, to destination: RelativePath, expected: FileSnapshot) throws {
        throw FileStoreError.unsupported
    }

    public func moveRegularFilePreservingCurrentContents(from source: RelativePath, to destination: RelativePath, expected: FileSnapshot) throws {
        throw FileStoreError.unsupported
    }

    public func swapRegularFiles(_ first: RelativePath, expected firstSnapshot: FileSnapshot, with second: RelativePath, expected secondSnapshot: FileSnapshot) throws {
        throw FileStoreError.unsupported
    }

    public func trashRegularFile(_ path: RelativePath, expected: FileSnapshot) throws {
        throw FileStoreError.unsupported
    }

    public func removeEmptyParentDirectories(of path: RelativePath) throws {
        throw FileStoreError.unsupported
    }

    public func existingRegularFiles(_ paths: [RelativePath]) throws -> Set<RelativePath> {
        throw FileStoreError.unsupported
    }

    public func renameTopLevelDirectory(from old: String, to new: String, expectedIdentity: DirectoryIdentity? = nil) throws {
        throw FileStoreError.unsupported
    }

    public func topLevelDirectoryIdentity(_ name: String) throws -> DirectoryIdentity? {
        throw FileStoreError.unsupported
    }

    public func ensureTopLevelDirectory(_ name: String) throws -> (identity: DirectoryIdentity, created: Bool) {
        throw FileStoreError.unsupported
    }

    public func topLevelDirectoryState(_ name: String) throws -> TopLevelDirectoryState {
        throw FileStoreError.unsupported
    }

    public func createStage() throws -> StageHandle {
        throw FileStoreError.unsupported
    }

    func openDownloadStage() throws -> (StageHandle, Int32) {
        throw FileStoreError.unsupported
    }

    func downloadedArtifact(_ stage: StageHandle, sha256: String, size: Int64) throws -> StagedArtifact {
        throw FileStoreError.unsupported
    }

    public func write(_ data: Data, to stage: StageHandle) throws {
        throw FileStoreError.unsupported
    }

    public func finalize(_ stage: StageHandle) throws -> StagedArtifact {
        throw FileStoreError.unsupported
    }

    public func install(_ artifact: StagedArtifact, at path: RelativePath, expectedLocal: LocalState) throws -> InstallResult {
        throw FileStoreError.unsupported
    }

    public func discard(_ recovery: RecoveryArtifact) throws {
        throw FileStoreError.unsupported
    }

    public func preserveAsConflict(_ artifact: StagedArtifact, conflictID: UUID, at path: RelativePath) throws -> RelativePath {
        throw FileStoreError.unsupported
    }

    public func conflictArtifact(at path: RelativePath, checksCancellation: Bool = true) throws -> StagedArtifact? {
        throw FileStoreError.unsupported
    }

    public func copyConflictArtifactToStage(at path: RelativePath, expectedSHA256: String) throws -> StagedArtifact {
        throw FileStoreError.unsupported
    }

    public func discardConflictArtifact(at path: RelativePath, expectedSHA256: String) throws {
        throw FileStoreError.unsupported
    }

    public func sweepUnreferencedStages(referencedPaths: Set<RelativePath>) throws {
        throw FileStoreError.unsupported
    }

    public func discard(_ artifact: StagedArtifact) throws {
        throw FileStoreError.unsupported
    }

    public func discard(_ stage: StageHandle) throws {
        throw FileStoreError.unsupported
    }

    public func stagedArtifact(at path: RelativePath) throws -> StagedArtifact? {
        throw FileStoreError.unsupported
    }
}

/// A Windows root cannot issue a download descriptor until #255 implements staging.
func posixWrite(_ fd: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int { -1 }
#endif
