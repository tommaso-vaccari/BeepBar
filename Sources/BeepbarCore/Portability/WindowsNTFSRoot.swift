#if os(Windows)
import CWinFilesystem
import Crypto
import Foundation

/// A directory handle anchors read-only NTFS lookups. Each ancestor stays open until the
/// lookup completes, so a concurrent rename cannot move the descendant outside that chain.
final class WindowsNTFSRoot {
    struct Entry {
        let identity: DirectoryIdentity
        let isDirectory: Bool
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
        let widePath = Array(path.utf16) + [0]
        guard let handle = widePath.withUnsafeBufferPointer({ beepbar_ntfs_open_root($0.baseAddress) }) else {
            throw FileStoreError.invalidRoot
        }
        self.handle = handle
    }

    deinit { beepbar_ntfs_close(handle) }

    /// Returns metadata from the opened entry, without reopening an absolute path.
    func entry(at path: RelativePath) throws -> Entry? {
        try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_METADATA)) { _, entry in entry }
    }

    /// The leaf is opened for reading without write or delete sharing. The identity and hash
    /// therefore describe the same file, and the ancestor chain remains pinned through EOF.
    func snapshot(at path: RelativePath, checksCancellation: Bool) throws -> FileSnapshot? {
        if checksCancellation { try Task.checkCancellation() }
        return try withEntry(at: path, leafMode: Int32(BEEPBAR_NTFS_READ_CONTENTS)) { handle, entry in
            var buffer = [UInt8](repeating: 0, count: 1_048_576)
            var hash = SHA256()
            while true {
                if checksCancellation { try Task.checkCancellation() }
                let count = buffer.withUnsafeMutableBytes { bytes in
                    beepbar_ntfs_read(handle, bytes.baseAddress, UInt32(bytes.count))
                }
                guard count >= 0 else { throw FileStoreError.ioFailure }
                if count == 0 { break }
                buffer.withUnsafeBytes { bytes in
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: bytes.baseAddress, count: Int(count)))
                }
            }
            if checksCancellation { try Task.checkCancellation() }
            return FileSnapshot(device: entry.identity.device, inode: entry.identity.inode,
                                sha256: hexSHA256(hash.finalize()))
        }
    }

    private func withEntry<Result>(at path: RelativePath, leafMode: Int32,
                                   _ body: (UnsafeMutableRawPointer, Entry) throws -> Result) throws -> Result? {
        var opened: [UnsafeMutableRawPointer] = []
        defer { for child in opened.reversed() { beepbar_ntfs_close(child) } }

        let components = path.components
        var info = beepbar_ntfs_identity()
        for (index, component) in components.enumerated() {
            let name = Array(component.utf16)
            guard RelativePath.isWindowsFilename(component[...]),
                  let length = UInt16(exactly: name.count) else { throw FileStoreError.invalidStage }
            var child: UnsafeMutableRawPointer?
            let parent = opened.last ?? handle
            let mode = index < components.count - 1 ? Int32(BEEPBAR_NTFS_DIRECTORY) : leafMode
            let status = name.withUnsafeBufferPointer {
                beepbar_ntfs_open_child(parent, $0.baseAddress, length, mode, &child, &info)
            }
            switch status {
            case Int32(BEEPBAR_NTFS_MISSING): return nil
            case Int32(BEEPBAR_NTFS_REPARSE): throw FileStoreError.symbolicLink
            case Int32(BEEPBAR_NTFS_OK):
                guard let child else { throw FileStoreError.ioFailure }
                opened.append(child)
            default: throw FileStoreError.ioFailure
            }
            if index < components.count - 1 && info.directory == 0 {
                throw FileStoreError.ioFailure
            }
        }

        guard let leaf = opened.last else { throw FileStoreError.invalidStage }
        let entry = Entry(identity: DirectoryIdentity(device: Int64(info.volume), inode: info.index),
                          isDirectory: info.directory != 0)
        return try body(leaf, entry)
    }
}
#endif
