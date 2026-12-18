#if os(Windows)
import CWinFilesystem
import Crypto
import Foundation

/// A directory handle anchors NTFS operations. Each ancestor stays open until the
/// lookup completes, so a concurrent rename cannot move the descendant outside that chain.
final class WindowsNTFSRoot {
    struct Entry {
        let identity: DirectoryIdentity
        let isDirectory: Bool
        let created: Bool
    }

    /// Owned by FileStore until the downloader hands off or discards the stage.
    final class DownloadPins {
        private let parents: [UnsafeMutableRawPointer]

        init(_ parents: [UnsafeMutableRawPointer]) { self.parents = parents }
        deinit { for parent in parents.reversed() { beepbar_ntfs_close(parent) } }
    }

    private let handle: UnsafeMutableRawPointer

    init(_ url: URL) throws {
        // As with the POSIX root initializer, the selected root itself must be a real
        // directory. The caller's already-selected absolute path can have parent aliases.
        guard url.isFileURL, let path = url.standardizedFileURL.withUnsafeFileSystemRepresentation({
            $0.flatMap { String(validatingCString: $0) }
        }) else {
            throw FileStoreError.invalidRoot
        }
        let widePath = Array(try Self.rootPath(path).utf16) + [0]
        guard let handle = widePath.withUnsafeBufferPointer({ beepbar_ntfs_open_root($0.baseAddress) }) else {
            throw FileStoreError.invalidRoot
        }
        self.handle = handle
    }

    /// Extended paths bypass the Win32 MAX_PATH limit before handle-relative traversal starts.
    private static func rootPath(_ path: String) throws -> String {
        guard path.utf16.count >= 260 else { return path }
        let native = path.replacingOccurrences(of: "/", with: "\\")
        if native.hasPrefix(#"\\?\"#) { return native }
        guard !native.hasPrefix(#"\\.\"#) else { throw FileStoreError.invalidRoot }
        if native.hasPrefix(#"\\"#) { return #"\\?\UNC\"# + native.dropFirst(2) }

        let prefix = Array(native.utf16.prefix(3))
        guard prefix.count == 3, prefix[1] == 58, prefix[2] == 92,
              (65...90).contains(prefix[0]) || (97...122).contains(prefix[0]) else {
            throw FileStoreError.invalidRoot
        }
        return #"\\?\"# + native
    }

    deinit { beepbar_ntfs_close(handle) }

    /// Returns metadata from the opened entry, without reopening an absolute path.
    func entry(at path: RelativePath) throws -> Entry? {
        try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_METADATA)) { _, entry in entry }
    }

    /// One native open-or-create obtains identity and the created flag without a separate lookup.
    func ensureDirectory(_ path: RelativePath) throws -> Entry {
        guard let entry = try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_ENSURE_DIRECTORY),
                                        { _, entry in entry }), entry.isDirectory else {
            throw FileStoreError.ioFailure
        }
        return entry
    }

    /// The identity of the regular file at `path`, `nil` for anything else or nothing, with the
    /// same skipping rules as `isExistingRegularFile`.
    func existingRegularFileIdentity(_ path: RelativePath) throws -> DirectoryIdentity? {
        try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_METADATA), skipNonRegularPath: true) {
            _, entry -> DirectoryIdentity? in entry.isDirectory ? nil : entry.identity
        } ?? nil
    }

    /// Every regular file under `folder` with identity and size (sync rules §1.2). Each entry is
    /// reached through the anchored chain, so a reparse point is never followed; the private
    /// `.beepbar` folder is skipped, and so is a subfolder that cannot be listed.
    func regularFiles(under folder: RelativePath, limit: Int) throws -> [LocalFileEntry] {
        var found: [LocalFileEntry] = []
        var pending: [RelativePath] = [folder]
        while let directory = pending.popLast() {
            try Task.checkCancellation()
            let names: [String]?
            do { names = try entryNames(in: directory) }
            catch { if directory == folder { throw error }; continue }
            guard let names else { if directory == folder { return [] }; continue }
            for name in names where !ReservedNamespace.isReservedComponent(name) {
                guard let path = try? RelativePath(internal: directory.value + "/" + name) else { continue }
                let described = try? withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_METADATA), skipNonRegularPath: true) {
                    handle, entry -> (Entry, Int64) in (entry, entry.isDirectory ? 0 : beepbar_ntfs_size(handle))
                }
                guard let (entry, size) = described ?? nil else { continue }
                if entry.isDirectory {
                    if path.components.count < 64 { pending.append(path) }
                } else if size >= 0 {
                    found.append(LocalFileEntry(path: path, identity: entry.identity, size: size))
                    if found.count >= limit { return found }
                }
            }
        }
        return found
    }

    /// The names in `directory`, `nil` when it does not exist.
    private func entryNames(in directory: RelativePath) throws -> [String]? {
        try withEntry(at: directory, leafMode: Int32(BEEPBAR_NTFS_LIST_DIRECTORY)) { handle, _ in
            guard let cursor = beepbar_ntfs_cursor_create() else { throw FileStoreError.ioFailure }
            defer { beepbar_ntfs_cursor_destroy(cursor) }
            var names: [String] = []
            while true {
                var spelling: UnsafePointer<UInt16>?
                var length: UInt16 = 0
                var id: UInt64 = 0
                let status = beepbar_ntfs_next_entry(cursor, handle, 0, &spelling, &length, &id)
                if status == Int32(BEEPBAR_NTFS_MISSING) { return names }
                guard status == Int32(BEEPBAR_NTFS_OK), let spelling else { throw FileStoreError.ioFailure }
                let name = String(decoding: UnsafeBufferPointer(start: spelling, count: Int(length)), as: UTF16.self)
                if name != "." && name != ".." { names.append(name) }
            }
        }
    }

    /// The batch presence query ignores names that cannot designate a directly reached file.
    /// Permission and other I/O failures still propagate to its caller.
    func isExistingRegularFile(_ path: RelativePath) throws -> Bool {
        // A component that only matches another entry's DOS short alias does not name a file
        // here (skipNonRegularPath returns nil for it), so one alias never fails the whole batch.
        try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_METADATA), skipNonRegularPath: true) {
            _, entry in !entry.isDirectory
        } ?? false
    }

    /// A reparse point at the destination occupies its name. An intermediate reparse point
    /// makes traversal unsafe, so the caller must stop rather than consider the destination free.
    /// A component that resolves only through another entry's DOS short alias occupies the name:
    /// NTFS would refuse to create it, so the answer is "occupied" rather than an I/O failure.
    func destinationIsOccupied(_ path: RelativePath) throws -> Bool {
        try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_METADATA), leafReparse: true,
                      alias: true) { _, _ in true } ?? false
    }

    /// Migration must not assume a differently named parent is the chosen directory.
    func migrationDestinationIsOccupied(_ path: RelativePath) throws -> Bool {
        try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_METADATA), ambiguousMigration: true) { _, _ in true } ?? false
    }

    /// The leaf is opened for reading without write or delete sharing. The identity and hash
    /// therefore describe the same file, and the ancestor chain remains pinned through EOF.
    func snapshot(at path: RelativePath, checksCancellation: Bool) throws -> FileSnapshot? {
        if checksCancellation { try Task.checkCancellation() }
        return try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_READ_CONTENTS)) { handle, entry in
            let contents = try Self.hashContents(handle, checksCancellation: checksCancellation)
            return FileSnapshot(device: entry.identity.device, inode: entry.identity.inode, sha256: contents.hash)
        }
    }

    /// The leaf is created exclusively under pinned staging directories.
    func createStage(at path: RelativePath) throws -> FileIdentity {
        guard let identity = try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_CREATE_STAGE),
                                           createParents: true, { _, entry in entry.identity }) else {
            throw FileStoreError.ioFailure
        }
        return FileIdentity(device: identity.device, inode: identity.inode)
    }

    func openDownload(at path: RelativePath, name: String) throws -> (StageHandle, Int32, DownloadPins) {
        var pins = DownloadPins([])
        guard let (stage, descriptor) = try withEntry(
            at: path, leafMode: Int32(BEEPBAR_NTFS_CREATE_STAGE), createParents: true,
            keepParents: { pins = DownloadPins($0) },
            { handle, entry in
                let descriptor = beepbar_ntfs_download_descriptor(handle)
                guard descriptor >= 0 else {
                    _ = beepbar_ntfs_delete(handle)
                    throw FileStoreError.ioFailure
                }
                let identity = FileIdentity(device: entry.identity.device, inode: entry.identity.inode)
                return (StageHandle(name: name, identity: identity, relativePath: path), descriptor)
            }
        ) else { throw FileStoreError.ioFailure }
        return (stage, descriptor, pins)
    }

    func downloadedArtifact(_ stage: StageHandle, sha256: String, size: Int64) throws -> StagedArtifact {
        try withStage(stage, mode: Int32(BEEPBAR_NTFS_READ_CONTENTS)) { handle in
            let actualSize = beepbar_ntfs_size(handle)
            guard actualSize >= 0 else { throw FileStoreError.ioFailure }
            guard actualSize == size else { throw FileStoreError.sizeMismatch }
            return StagedArtifact(name: stage.name, identity: stage.identity, stagePath: stage.relativePath,
                                  sha256: sha256, size: size)
        }
    }

    func append(_ data: Data, to stage: StageHandle) throws {
        try withStage(stage, mode: Int32(BEEPBAR_NTFS_UPDATE_STAGE)) { handle in
            try data.withUnsafeBytes { try Self.append($0, to: handle) }
        }
    }

    func finalize(_ stage: StageHandle) throws -> StagedArtifact {
        try withStage(stage, mode: Int32(BEEPBAR_NTFS_UPDATE_STAGE)) { handle in
            guard beepbar_ntfs_flush(handle) == 0 else { throw FileStoreError.ioFailure }
            let contents = try Self.hashContents(handle, checksCancellation: true)
            return StagedArtifact(name: stage.name, identity: stage.identity, stagePath: stage.relativePath,
                                  sha256: contents.hash, size: contents.size)
        }
    }

    /// Publish a stage without replacement. Both parent chains stay pinned through the rename.
    func installNew(_ artifact: StagedArtifact, at destination: RelativePath) throws -> InstallResult {
        let stage = StageHandle(name: artifact.name, identity: artifact.identity, relativePath: artifact.stagePath)
        return try withStage(stage, mode: Int32(BEEPBAR_NTFS_MOVE_FILE)) { source in
            let size = beepbar_ntfs_size(source)
            guard size >= 0 else { throw FileStoreError.ioFailure }
            guard size == artifact.size else { throw FileStoreError.sizeMismatch }
            guard beepbar_ntfs_flush(source) == 0 else { throw FileStoreError.ioFailure }
            return try renameNew(source, to: destination) ? .installedNew : .localChanged
        }
    }

    /// Revalidate the tracked source on its own handle and move that exact object, exclusively.
    func moveFile(from source: RelativePath, to destination: RelativePath, expected: FileSnapshot,
                  preservingCurrentContents: Bool) throws {
        guard source != destination else { return }
        // A name that differs only in letter case is the same NTFS entry (sync rules §1.1,
        // «Slide.pdf» for «slide.pdf»): renaming the open handle to it changes the spelling, and
        // NTFS refuses it as occupied only if another file holds that name.
        let caseOnly = source.comparisonKey == destination.comparisonKey
        guard !caseOnly || source.components.dropLast() == destination.components.dropLast() else { throw FileStoreError.destinationExists }
        let moved = try withEntry(at: source, leafMode: Int32(BEEPBAR_NTFS_MOVE_FILE)) { handle, entry in
            guard entry.identity.device == expected.device, entry.identity.inode == expected.inode else {
                throw FileStoreError.localChanged
            }
            if !preservingCurrentContents {
                let contents = try Self.hashContents(handle, checksCancellation: false)
                guard contents.hash == expected.sha256 else { throw FileStoreError.localChanged }
            }
            do {
                return try renameNew(handle, to: destination)
            } catch {
                // A rename that happened but could not be flushed goes back at once, so the
                // journal and the disk agree; if it never happened, this changes nothing.
                _ = try? renameNew(handle, to: source)
                throw error
            }
        }
        guard let moved else { throw FileStoreError.localChanged }
        guard moved else { throw FileStoreError.destinationExists }
    }

    /// Rename the exact directory the journal recorded, refusing an occupied destination.
    func renameDirectory(from source: RelativePath, to destination: RelativePath,
                         expectedIdentity: DirectoryIdentity?) throws {
        guard source != destination else { return }
        guard source.comparisonKey != destination.comparisonKey else { throw FileStoreError.destinationExists }
        let moved = try withEntry(at: source, leafMode: Int32(BEEPBAR_NTFS_MOVE_DIRECTORY)) { handle, entry in
            if let expectedIdentity, entry.identity != expectedIdentity { throw FileStoreError.invalidStage }
            // Flush the moved directory as POSIX fsyncs the parent: the coordinator commits its
            // journal right after, so the rename must be durable first (#334 review).
            return try renameNew(handle, to: destination)
        }
        guard let moved else { throw FileStoreError.ioFailure }
        guard moved else { throw FileStoreError.destinationExists }
    }

    private func renameNew(_ source: UnsafeMutableRawPointer, to destination: RelativePath) throws -> Bool {
        let components = destination.components
        guard let leaf = components.last else { throw FileStoreError.invalidStage }
        let name = Array(leaf.utf16)
        guard RelativePath.isWindowsFilename(leaf[...]), let length = UInt16(exactly: name.count) else {
            throw FileStoreError.invalidStage
        }

        let rename: (UnsafeMutableRawPointer) throws -> Bool = { parent in
            let status = name.withUnsafeBufferPointer {
                beepbar_ntfs_rename_new(source, parent, $0.baseAddress, length)
            }
            switch status {
            case Int32(BEEPBAR_NTFS_OCCUPIED): return false
            case Int32(BEEPBAR_NTFS_OK):
                // The handle was opened write-through; flushing it as well commits the rename
                // (and, for a file, its data) before the coordinator commits its journal entry.
                // A read-only file's handle has no write access to flush (#330); flushing the
                // destination folder commits the rename instead. Its bytes were never changed.
                if beepbar_ntfs_flush(source) != 0, beepbar_ntfs_flush_directory(parent) != 0 {
                    throw FileStoreError.mutationNotDurable
                }
                return true
            default: throw FileStoreError.ioFailure
            }
        }

        if components.count == 1 { return try rename(handle) }
        let parentPath = try RelativePath(internal: components.dropLast().joined(separator: "/"))
        guard let result = try withEntry(at: parentPath, leafMode: Int32(BEEPBAR_NTFS_ENSURE_DIRECTORY),
                                         createParents: true, { parent, _ in try rename(parent) }) else {
            throw FileStoreError.ioFailure
        }
        return result
    }

    static let stageSuffix = ".partial"
    static let displacedSuffix = ".displaced"

    /// Where `installReplacing` keeps the file it displaced: next to the stage, same UUID.
    static func displacedPath(for stagePath: RelativePath) throws -> RelativePath {
        let components = stagePath.components
        guard components.count == 3, components[0] == ".beepbar", components[1] == "staging",
              components[2].hasSuffix(stageSuffix) else { throw FileStoreError.invalidStage }
        let name = components[2].dropLast(stageSuffix.count) + displacedSuffix
        return try RelativePath(internal: ".beepbar/staging/\(name)")
    }

    /// Replaces the user's copy at `destination`, which must still hash to `expectedSHA256`,
    /// with the staged download, keeping the replaced copy recoverable until the caller commits.
    ///
    /// NTFS has no exchange rename (macOS uses `RENAME_SWAP`), so this is two exclusive renames
    /// of verified handles, and no step deletes or overwrites anything:
    /// 1. the destination is opened without write or delete sharing (an editor holding it is
    ///    reported as `fileInUse` before anything changes), hashed, and renamed by that handle to
    ///    `<stage UUID>.displaced` in staging: no other program can write it in between;
    /// 2. the stage is renamed, exclusively, to the now free destination name.
    /// If step 2 finds the name taken, restore the displaced copy only if the name is free again.
    /// Otherwise retain the journal row and both local copies for recovery. The displaced copy
    /// may contain edits when a conflict is being resolved.
    ///
    /// Crash states and what `restoreInterruptedReplacement` plus the shared recovery make of them:
    /// - after step 1: stage present, destination missing, displaced copy present. Recovery
    ///   renames the copy back first, then sees "stage = download, destination = expected" and
    ///   installs again, as it does after a crash before the macOS swap;
    /// - after step 2: stage missing, destination = download. Recovery commits; the displaced
    ///   copy, the replaced synced version, is swept once its operation is finished.
    /// The stage path never holds the user's bytes, unlike after `RENAME_SWAP`, so the recovery
    /// branch that discards a stage equal to the expected copy never runs on Windows.
    func installReplacing(_ artifact: StagedArtifact, at destination: RelativePath,
                          expectedSHA256: String, afterDisplacing: (() throws -> Void)? = nil) throws -> InstallResult {
        let stage = StageHandle(name: artifact.name, identity: artifact.identity, relativePath: artifact.stagePath)
        let displacedPath = try Self.displacedPath(for: artifact.stagePath)
        return try withStage(stage, mode: Int32(BEEPBAR_NTFS_MOVE_FILE)) { source in
            let size = beepbar_ntfs_size(source)
            guard size >= 0 else { throw FileStoreError.ioFailure }
            guard size == artifact.size else { throw FileStoreError.sizeMismatch }
            guard beepbar_ntfs_flush(source) == 0 else { throw FileStoreError.ioFailure }
            let result = try withEntry(at: destination, leafMode: Int32(BEEPBAR_NTFS_MOVE_FILE)) { existing, entry -> InstallResult in
                guard !entry.isDirectory else { throw FileStoreError.ioFailure }
                let contents = try Self.hashContents(existing, checksCancellation: false)
                guard contents.hash == expectedSHA256 else { return .localChanged }
                do {
                    guard try renameNew(existing, to: displacedPath) else { throw FileStoreError.ioFailure }
                } catch {
                    // A rename that happened but could not be flushed is put back at once; if it
                    // never happened, renaming to the name the file already has changes nothing.
                    _ = try? renameNew(existing, to: destination)
                    throw error
                }
                let installed: Bool
                do {
                    // Tests can put another file at the now-free destination before the rename.
                    try afterDisplacing?()
                    installed = try renameNew(source, to: destination)
                } catch {
                    _ = try? renameNew(existing, to: destination)
                    throw error
                }
                guard installed else {
                    guard try renameNew(existing, to: destination) else { throw FileStoreError.mutationNotDurable }
                    return .localChanged
                }
                let identity = FileIdentity(device: entry.identity.device, inode: entry.identity.inode)
                return .installedReplacing(rollback: RecoveryArtifact(
                    name: displacedPath.components[2], identity: identity,
                    relativePath: displacedPath, sha256: expectedSHA256))
            }
            return result ?? .localChanged
        }
    }

    /// Deletes a displaced copy once the replacement is committed, only if it is still the
    /// file `installReplacing` moved there with the bytes it verified.
    func discardRecovery(_ recovery: RecoveryArtifact) throws {
        guard recovery.name.hasSuffix(Self.displacedSuffix),
              recovery.relativePath.components == [".beepbar", "staging", recovery.name] else {
            throw FileStoreError.invalidStage
        }
        let deleted = try withEntry(at: recovery.relativePath, leafMode: Int32(BEEPBAR_NTFS_DELETE_STAGE)) { handle, entry in
            guard entry.identity.device == recovery.identity.device, entry.identity.inode == recovery.identity.inode else {
                throw FileStoreError.invalidStage
            }
            let contents = try Self.hashContents(handle, checksCancellation: false)
            guard contents.hash == recovery.sha256 else { throw FileStoreError.localChanged }
            guard beepbar_ntfs_delete(handle) == 0 else { throw FileStoreError.ioFailure }
            return true
        }
        guard deleted == true else { throw FileStoreError.invalidStage }
    }

    /// Undoes step 1 of an `installReplacing` that a crash or a failed rollback interrupted:
    /// while the destination name is free, the displaced copy goes back by an exclusive rename.
    /// After a completed step 2 the download holds that name, so nothing moves; a destination
    /// someone filled again is never replaced. Restore a free path before inspecting the stage,
    /// which may be inaccessible or may have been discarded by the engine after a failed install.
    /// Only prepared journal entries call this method.
    func restoreInterruptedReplacement(stagePath: RelativePath, destination: RelativePath,
                                       expectedSHA256: String, completedSHA256: String?) throws {
        guard let displacedPath = try? Self.displacedPath(for: stagePath) else { return }
        _ = try withEntry(at: displacedPath, leafMode: Int32(BEEPBAR_NTFS_MOVE_FILE)) { handle, _ in
            let contents = try Self.hashContents(handle, checksCancellation: false)
            guard contents.hash == expectedSHA256 else { throw FileStoreError.localChanged }
            if try renameNew(handle, to: destination) { return }
            // Only a missing stage and the downloaded bytes at the destination prove that the
            // second rename completed. Otherwise keep the journal and its displaced copy.
            guard let completedSHA256,
                  try entry(at: stagePath) == nil,
                  try snapshot(at: destination, checksCancellation: false)?.sha256 == completedSHA256 else {
                throw FileStoreError.localChanged
            }
        }
    }

    /// Removes the directories above `path` while they are empty, deepest first, never the
    /// top-level course folder. Each one is opened by handle from the pinned root, so a reparse
    /// point on the way stops the walk instead of being followed, and the NTFS delete refuses a
    /// directory with any entry: nothing a user put there can be removed.
    func removeEmptyParentDirectories(of path: RelativePath) {
        let components = path.components
        guard components.count > 2 else { return }
        for length in stride(from: components.count - 1, through: 2, by: -1) {
            guard let parent = try? RelativePath(internal: components.prefix(length).joined(separator: "/")),
                  let removed = try? withEntry(at: parent, leafMode: Int32(BEEPBAR_NTFS_DELETE_DIRECTORY), { handle, entry in
                      entry.isDirectory && beepbar_ntfs_delete_now(handle) == 0
                  }), removed else { return }
        }
    }

    /// What sits at a tracked path for opening it from Attività. A reparse point anywhere on the
    /// way, a directory, or a file where a directory should be is not the file BeepBar wrote.
    /// Readability is checked by opening for read the way the user's app will (honoring the
    /// DACL) without reading a byte or recalling an evicted cloud file. Windows has no execute
    /// bit: `ActivityFilePolicy`'s document allowlist is what keeps programs from opening.
    func openableState(at path: RelativePath) throws -> OpenableFileState {
        do {
            return try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_PROBE_READ), leafReparse: OpenableFileState.notARegularFile,
                                 nonRegular: .notARegularFile, denied: .unreadable) { _, entry in
                entry.isDirectory ? .notARegularFile : .regular(executable: false)
            } ?? .missing
        } catch FileStoreError.fileInUse {
            // Another program holds it without read sharing: it exists, and its app can open it.
            return .regular(executable: false)
        }
    }

    /// Sends the file at `path` to the Recycle Bin if it is still the snapshotted one.
    ///
    /// The file is opened without write sharing and verified (identity, then full hash) on that
    /// handle, which stays open until the end, so its bytes cannot change before they reach the
    /// bin. Delete sharing lets the shell move it. The shell takes a path, not a handle, so the
    /// path given to `trash` is the handle's own current path, under parent folders this lookup
    /// keeps pinned. A program could still rename the file and put another one at that name in
    /// between (an editor saving by rename does exactly that): then the other file goes to the
    /// Recycle Bin (recoverable, never deleted) and this reports `localChanged`. Success means
    /// the verified file itself left its folder and still exists: moved, not deleted. A verified
    /// file that was only renamed within its folder (an editor's backup name) is not success.
    func trash(_ path: RelativePath, expected: FileSnapshot, using trash: (URL) throws -> Void) throws -> URL? {
        let trashed = try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_TRASH_SOURCE)) { handle, entry -> URL? in
            guard !entry.isDirectory, entry.identity.device == expected.device, entry.identity.inode == expected.inode else {
                throw FileStoreError.localChanged
            }
            guard try Self.hashContents(handle, checksCancellation: true).hash == expected.sha256 else {
                throw FileStoreError.localChanged
            }
            let original = try Self.finalPath(of: handle)
            // The shell cannot recycle beyond MAX_PATH; refusing keeps the file where it is.
            guard !original.hasPrefix(#"\\?\"#) else { throw FileStoreError.unsupported }
            try Task.checkCancellation()
            do { try trash(URL(fileURLWithPath: original, isDirectory: false)) }
            catch let error as FileStoreError { throw error }
            catch { throw FileStoreError.ioFailure }
            // The verified file is unlinked, so the Trash did not take it. `localChanged` (not `ioFailure`)
            // drops the pending exclusion instead of letting recovery commit it with no Trash location (#418).
            guard beepbar_ntfs_is_linked(handle) == 1 else { throw FileStoreError.localChanged }
            let folder: (String) -> Substring = { $0[..<($0.lastIndex(of: "\\") ?? $0.startIndex)] }
            let final = try Self.finalPath(of: handle)
            guard folder(final).compare(folder(original), options: .caseInsensitive) != .orderedSame else { return nil }
            var plain = final
            if plain.hasPrefix(#"\\?\"#) { plain.removeFirst(4) }
            return URL(fileURLWithPath: plain, isDirectory: false)
        }
        guard let trashed, let location = trashed else { throw FileStoreError.localChanged }
        return location
    }

    private static func finalPath(of handle: UnsafeMutableRawPointer) throws -> String {
        var buffer = [UInt16](repeating: 0, count: 512)
        while true {
            let capacity = UInt32(buffer.count)
            let count = buffer.withUnsafeMutableBufferPointer {
                beepbar_ntfs_final_path(handle, $0.baseAddress, capacity)
            }
            guard count > 0 else { throw FileStoreError.ioFailure }
            if count < capacity { return String(decoding: buffer.prefix(Int(count)), as: UTF16.self) }
            guard count <= 32_768 else { throw FileStoreError.ioFailure }
            buffer = [UInt16](repeating: 0, count: Int(count) + 1)
        }
    }

    /// Enumerate a bounded batch at a time. Revalidate each file ID before deleting, and hold
    /// the staging directory during the sweep so a replacement directory is never used.
    func sweepStages(referencedPaths: Set<RelativePath>) throws {
        let protectedNames = Set(referencedPaths.map(\.comparisonKey))
        let directory = try RelativePath(internal: ".beepbar/staging")
        _ = try withEntry(at: directory, leafMode: Int32(BEEPBAR_NTFS_LIST_DIRECTORY)) { handle, _ in
            guard let cursor = beepbar_ntfs_cursor_create() else { throw FileStoreError.ioFailure }
            defer { beepbar_ntfs_cursor_destroy(cursor) }
            while true {
                var spelling: UnsafePointer<UInt16>?
                var length: UInt16 = 0
                var id: UInt64 = 0
                let status = beepbar_ntfs_next_entry(cursor, handle, 1, &spelling, &length, &id)
                if status == Int32(BEEPBAR_NTFS_MISSING) { return }
                guard status == Int32(BEEPBAR_NTFS_OK), let spelling else { throw FileStoreError.ioFailure }
                let name = String(decoding: UnsafeBufferPointer(start: spelling, count: Int(length)), as: UTF16.self)
                // A displaced copy belongs to the stage with the same UUID: kept while that
                // stage's operation is pending, so recovery can put it back (see `installReplacing`).
                guard let suffix = [Self.stageSuffix, Self.displacedSuffix].first(where: { name.hasSuffix($0) }),
                      UUID(uuidString: String(name.dropLast(suffix.count))) != nil,
                      let path = try? RelativePath(internal: ".beepbar/staging/\(name)"),
                      let owner = try? RelativePath(internal: ".beepbar/staging/\(name.dropLast(suffix.count))\(Self.stageSuffix)"),
                      path.components.last?.utf16.elementsEqual(name.utf16) == true,
                      !protectedNames.contains(owner.comparisonKey) else { continue }
                do {
                    // A stage another program holds open (backup, antivirus, sync client) or one
                    // replaced by a directory is skipped, not fatal: launch recovery must still run,
                    // and the next sweep retries it, as POSIX unlink never blocks on it.
                    _ = try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_DELETE_STAGE),
                                      skipBusyLeaf: true) { file, entry in
                        guard entry.identity.inode == id else { return }
                        guard beepbar_ntfs_delete(file) == 0 else { throw FileStoreError.ioFailure }
                    }
                } catch FileStoreError.symbolicLink {
                    continue
                }
            }
        }
    }

    func discard(_ stage: StageHandle) throws {
        try withStage(stage, mode: Int32(BEEPBAR_NTFS_DELETE_STAGE)) { handle in
            // Delete the verified handle. Re-resolving a name here could delete a replacement.
            guard beepbar_ntfs_delete(handle) == 0 else { throw FileStoreError.ioFailure }
        }
    }

    func artifact(at path: RelativePath, name: String, checksCancellation: Bool) throws -> StagedArtifact? {
        try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_READ_CONTENTS)) { handle, entry in
            let contents = try Self.hashContents(handle, checksCancellation: checksCancellation)
            return StagedArtifact(name: name, identity: FileIdentity(device: entry.identity.device, inode: entry.identity.inode),
                                  stagePath: path, sha256: contents.hash, size: contents.size)
        }
    }

    func copyArtifact(at path: RelativePath, expectedSHA256: String, to stage: StageHandle) throws -> StagedArtifact {
        guard let artifact = try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_READ_CONTENTS), { source, _ in
            try withStage(stage, mode: Int32(BEEPBAR_NTFS_UPDATE_STAGE)) { destination in
                let contents = try Self.hashContents(source, checksCancellation: true) {
                    try Self.append($0, to: destination)
                }
                guard contents.hash == expectedSHA256 else { throw FileStoreError.invalidStage }
                guard beepbar_ntfs_flush(destination) == 0 else { throw FileStoreError.ioFailure }
                return StagedArtifact(name: stage.name, identity: stage.identity, stagePath: stage.relativePath,
                                      sha256: contents.hash, size: contents.size)
            }
        }) else { throw FileStoreError.invalidStage }
        return artifact
    }

    /// Check the hash and delete on the same handle, with concurrent writes excluded.
    func discardArtifact(at path: RelativePath, expectedSHA256: String) throws {
        let deleted = try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_DELETE_STAGE)) { handle, _ in
            let contents = try Self.hashContents(handle, checksCancellation: false)
            guard contents.hash == expectedSHA256 else { throw FileStoreError.localChanged }
            guard beepbar_ntfs_delete(handle) == 0 else { throw FileStoreError.ioFailure }
            return true
        }
        guard deleted == true else { throw FileStoreError.localChanged }
    }

    private static func append(_ bytes: UnsafeRawBufferPointer, to handle: UnsafeMutableRawPointer) throws {
        var offset = 0
        while offset < bytes.count {
            let count = min(bytes.count - offset, 1_048_576)
            let written = beepbar_ntfs_append(handle, bytes.baseAddress?.advanced(by: offset), UInt32(count))
            guard written > 0 else { throw FileStoreError.ioFailure }
            offset += Int(written)
        }
    }

    private func withStage<Result>(_ stage: StageHandle, mode: Int32,
                                    _ body: (UnsafeMutableRawPointer) throws -> Result) throws -> Result {
        guard stage.name.hasSuffix(".partial"),
              stage.relativePath.components == [".beepbar", "staging", stage.name] else {
            throw FileStoreError.invalidStage
        }
        guard let result = try withEntry(at: stage.relativePath, leafMode: mode, { handle, entry in
            guard entry.identity.device == stage.identity.device, entry.identity.inode == stage.identity.inode else {
                throw FileStoreError.invalidStage
            }
            return try body(handle)
        }) else { throw FileStoreError.invalidStage }
        return result
    }

    private static func hashContents(_ handle: UnsafeMutableRawPointer,
                                     checksCancellation: Bool,
                                     consume: ((UnsafeRawBufferPointer) throws -> Void)? = nil) throws -> (hash: String, size: Int64) {
        var buffer = [UInt8](repeating: 0, count: 1_048_576)
        var hash = SHA256()
        var size: Int64 = 0
        while true {
            if checksCancellation { try Task.checkCancellation() }
            let count = buffer.withUnsafeMutableBytes { bytes in
                beepbar_ntfs_read(handle, bytes.baseAddress, UInt32(bytes.count))
            }
            guard count >= 0 else { throw FileStoreError.ioFailure }
            if count == 0 { break }
            size += Int64(count)
            try buffer.withUnsafeBytes { bytes in
                let chunk = UnsafeRawBufferPointer(start: bytes.baseAddress, count: Int(count))
                hash.update(bufferPointer: chunk)
                try consume?(chunk)
            }
        }
        if checksCancellation { try Task.checkCancellation() }
        return (hexSHA256(hash.finalize()), size)
    }

    /// NTFS can store distinct UTF-16 names that share BeepBar's PathKey. Inspect the
    /// actual sibling names under the same pinned parent instead of relying on the kernel's
    /// name matching alone. Stop as soon as the path is known to be ambiguous.
    private func migrationNameMatch(_ name: String, in parent: UnsafeMutableRawPointer) throws -> MigrationDirectoryEntryMatch {
        // `parent` is the root or a directory opened with BEEPBAR_NTFS_LIST_DIRECTORY.
        let directory = parent
        guard let cursor = beepbar_ntfs_cursor_create() else { throw FileStoreError.ioFailure }
        defer { beepbar_ntfs_cursor_destroy(cursor) }
        let key = PathKey.of(name)
        var found: MigrationDirectoryEntryMatch = .missing
        while true {
            var spelling: UnsafePointer<UInt16>?
            var length: UInt16 = 0
            var id: UInt64 = 0
            let status = beepbar_ntfs_next_entry(cursor, directory, 0, &spelling, &length, &id)
            if status == Int32(BEEPBAR_NTFS_MISSING) { return found }
            guard status == Int32(BEEPBAR_NTFS_OK), let spelling else { throw FileStoreError.ioFailure }
            let entry = String(decoding: UnsafeBufferPointer(start: spelling, count: Int(length)), as: UTF16.self)
            guard PathKey.of(entry) == key else { continue }
            if found != .missing { return .ambiguous }
            found = entry.utf16.elementsEqual(name.utf16) ? .exact : .differentSpelling
        }
    }

    private func withEntry<Result>(at path: RelativePath, leafMode: Int32, createParents: Bool = false,
                                   keepParents: (([UnsafeMutableRawPointer]) -> Void)? = nil,
                                   leafReparse: Result? = nil, skipNonRegularPath: Bool = false,
                                   ambiguousMigration: Result? = nil, alias: Result? = nil,
                                   skipBusyLeaf: Bool = false,
                                   nonRegular: Result? = nil, denied: Result? = nil,
                                   _ body: (UnsafeMutableRawPointer, Entry) throws -> Result) throws -> Result? {
        var opened: [UnsafeMutableRawPointer] = []
        defer { for child in opened.reversed() { beepbar_ntfs_close(child) } }

        let components = path.components
        var info = beepbar_ntfs_identity()
        // A migration lookup lists every parent it walks through, so those parents need list access.
        let directoryMode = Int32(createParents ? BEEPBAR_NTFS_ENSURE_DIRECTORY
                                  : ambiguousMigration != nil ? BEEPBAR_NTFS_LIST_DIRECTORY : BEEPBAR_NTFS_DIRECTORY)
        for (index, component) in components.enumerated() {
            let name = Array(component.utf16)
            guard RelativePath.isWindowsFilename(component[...]),
                  let length = UInt16(exactly: name.count) else { throw FileStoreError.invalidStage }
            var child: UnsafeMutableRawPointer?
            let parent = opened.last ?? handle
            if let ambiguousMigration {
                switch try migrationNameMatch(component, in: parent) {
                case .differentSpelling, .ambiguous: return ambiguousMigration
                // The listing only contains long names. An anchored open still has
                // to rule out short aliases before declaring that a name is missing.
                case .missing, .exact: break
                }
            }
            let mode = index < components.count - 1 ? directoryMode : leafMode
            let status = name.withUnsafeBufferPointer {
                beepbar_ntfs_open_child(parent, $0.baseAddress, length, mode, &child, &info)
            }
            switch status {
            case Int32(BEEPBAR_NTFS_MISSING): return nil
            case Int32(BEEPBAR_NTFS_NOT_DIRECTORY) where skipNonRegularPath: return nil
            case Int32(BEEPBAR_NTFS_NOT_DIRECTORY) where nonRegular != nil: return nonRegular
            case Int32(BEEPBAR_NTFS_ALIAS):
                if let ambiguousMigration { return ambiguousMigration }
                if let alias { return alias }
                if skipNonRegularPath { return nil }
                throw FileStoreError.ioFailure
            case Int32(BEEPBAR_NTFS_NOT_DIRECTORY):
                if let ambiguousMigration { return ambiguousMigration }
                throw FileStoreError.ioFailure
            case Int32(BEEPBAR_NTFS_BUSY):
                if skipBusyLeaf && index == components.count - 1 { return nil }
                // Locked by another program: the caller reports it and the next sync retries.
                throw FileStoreError.fileInUse
            case Int32(BEEPBAR_NTFS_IS_DIRECTORY):
                if skipBusyLeaf && index == components.count - 1 { return nil }
                if let nonRegular { return nonRegular }
                throw FileStoreError.ioFailure
            case Int32(BEEPBAR_NTFS_REPARSE):
                if let ambiguousMigration { return ambiguousMigration }
                if skipNonRegularPath { return nil }
                if index == components.count - 1, let leafReparse { return leafReparse }
                if let nonRegular { return nonRegular }
                throw FileStoreError.symbolicLink
            case Int32(BEEPBAR_NTFS_DENIED) where denied != nil: return denied
            case Int32(BEEPBAR_NTFS_OK):
                guard let child else { throw FileStoreError.ioFailure }
                opened.append(child)
                if info.exact_spelling == 0, let ambiguousMigration { return ambiguousMigration }
            default: throw FileStoreError.ioFailure
            }
            if index < components.count - 1 && info.directory == 0 {
                if let nonRegular { return nonRegular }
                throw FileStoreError.ioFailure
            }
        }

        guard let leaf = opened.last else { throw FileStoreError.invalidStage }
        let entry = Entry(identity: DirectoryIdentity(device: Int64(info.volume), inode: info.index),
                          isDirectory: info.directory != 0, created: info.created != 0)
        let result = try body(leaf, entry)
        if let keepParents {
            beepbar_ntfs_close(opened.removeLast())
            keepParents(opened)
            opened.removeAll()
        }
        return result
    }
}
#endif
