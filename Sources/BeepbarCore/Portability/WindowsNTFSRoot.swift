#if os(Windows)
import CWinFilesystem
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
            let requireDirectory: Int32 = index < components.count - 1 ? 1 : 0
            let status = name.withUnsafeBufferPointer {
                beepbar_ntfs_open_child(parent, $0.baseAddress, length, requireDirectory, &child, &info)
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

        guard !opened.isEmpty else { throw FileStoreError.invalidStage }
        return Entry(identity: DirectoryIdentity(device: Int64(info.volume), inode: info.index),
                     isDirectory: info.directory != 0)
    }
}
#endif
