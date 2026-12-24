import Foundation
#if os(Windows)
import CWinFilesystem
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Files only the signed-in user may read: the Moodle token, Polimi session cookies, the cached
/// course list (#255). One primitive for every platform, so each store gets the same guarantees:
///
/// - **Private from the first byte.** The file is created already restricted, never written and
///   then restricted: POSIX mode 0600 (folders 0700) through `open`'s create mode; on Windows a
///   protected DACL granting only the current user, set by the creating call itself, so neither
///   inherited ACEs from `%APPDATA%` nor an administrators' group owner ever apply to it.
/// - **Exclusive creation, no links followed.** A name that already exists, including a
///   symbolic link or reparse point planted there, fails the call instead of being opened.
/// - **Atomic replacement.** `replace` writes a private temporary file in the destination's
///   folder, flushes it, then renames it over the destination in one step: a crash leaves the old
///   file or the new one, never half of one. A leftover temporary file is the caller's to sweep
///   (each store already sweeps its own prefix).
public enum PrivateFile {
    /// Creates `url` as a private folder (missing parents are created too, private on POSIX; on
    /// Windows they inherit from their own parent, normally the user's profile). An existing
    /// folder is left as it is: stores that must tighten an older folder do so themselves.
    public static func ensureDirectory(_ url: URL) throws {
#if os(Windows)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { throw CocoaError(.fileWriteFileExists) }
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let status = try withWidePath(url) { beepbar_private_create_directory($0) }
        guard status == Int32(BEEPBAR_NTFS_OK) || status == Int32(BEEPBAR_NTFS_OCCUPIED) else {
            throw CocoaError(.fileWriteUnknown)
        }
#else
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
#endif
    }

    /// Creates an empty private file at `url`; throws if anything already has that name.
    public static func createEmpty(at url: URL) throws {
        let file = try create(url)
        close(file)
    }

    /// Replaces the file at `destination` with `data`, through a private temporary file named
    /// `temporaryName` in the same folder (see the type's comment).
    public static func replace(_ destination: URL, with data: Data, temporaryName: String) throws {
        try replace(destination, with: data, temporaryName: temporaryName, durability: .durable)
    }

    package static func replace(_ destination: URL, with data: Data, temporaryName: String, durability: StoreDurability) throws {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(temporaryName)
        let file = try create(temporary)
        do {
            try data.withUnsafeBytes { try write($0, to: file) }
            if durability == .durable { try flush(file) }
            close(file)
        } catch {
            close(file)
            remove(temporary)
            throw error
        }
        do {
            try rename(temporary, over: destination)
        } catch {
            remove(temporary)
            throw error
        }
    }

#if os(Windows)
    /// Creates `url` as an empty private file unless something has that name, and returns its
    /// native path for a library that opens files by path (SQLite). What exists must be a regular
    /// file, never a reparse point: SQLite's no-follow flag only acts on POSIX.
    package static func ensureFile(at url: URL) throws -> String {
        do {
            try createEmpty(at: url)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {}
        let attributes = try withWidePath(url) { GetFileAttributesW($0) }
        guard attributes != DWORD.max,
              attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY) == 0 else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return try nativePath(url)
    }

    /// Deletes the file at `url`; a missing one is not an error. Never removes a directory.
    package static func removeFile(at url: URL) throws {
        guard try withWidePath(url, { DeleteFileW($0) }) else {
            let error = GetLastError()
            guard error == DWORD(ERROR_FILE_NOT_FOUND) || error == DWORD(ERROR_PATH_NOT_FOUND) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return
        }
    }

    private typealias Handle = UnsafeMutableRawPointer

    private static func nativePath(_ url: URL) throws -> String {
        guard let path = url.withUnsafeFileSystemRepresentation({ $0.flatMap { String(validatingCString: $0) } }) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return path.replacingOccurrences(of: "/", with: "\\")
    }

    private static func withWidePath<Result>(_ url: URL, _ body: (UnsafePointer<UInt16>) throws -> Result) throws -> Result {
        let wide = try Array(nativePath(url).utf16) + [0]
        return try wide.withUnsafeBufferPointer { try body($0.baseAddress!) }
    }

    private static func create(_ url: URL) throws -> Handle {
        var handle: UnsafeMutableRawPointer?
        let status = try withWidePath(url) { beepbar_private_create_file($0, &handle) }
        switch status {
        case Int32(BEEPBAR_NTFS_OK):
            guard let handle else { throw CocoaError(.fileWriteUnknown) }
            return handle
        case Int32(BEEPBAR_NTFS_OCCUPIED): throw CocoaError(.fileWriteFileExists)
        default: throw CocoaError(.fileWriteUnknown)
        }
    }

    private static func write(_ bytes: UnsafeRawBufferPointer, to file: Handle) throws {
        var offset = 0
        while offset < bytes.count {
            let count = UInt32(min(bytes.count - offset, 1 << 20))
            let written = beepbar_ntfs_append(file, bytes.baseAddress!.advanced(by: offset), count)
            guard written > 0 else { throw CocoaError(.fileWriteUnknown) }
            offset += Int(written)
        }
    }

    private static func flush(_ file: Handle) throws {
        guard beepbar_ntfs_flush(file) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func close(_ file: Handle) { beepbar_ntfs_close(file) }

    private static func rename(_ source: URL, over destination: URL) throws {
        let status = try withWidePath(source) { from in
            try withWidePath(destination) { to in beepbar_private_replace(from, to) }
        }
        guard status == Int32(BEEPBAR_NTFS_OK) else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func remove(_ url: URL) {
        _ = try? withWidePath(url) { DeleteFileW($0) }
    }
#else
    private typealias Handle = Int32

    private static func create(_ url: URL) throws -> Handle {
        let file = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // The create mode is masked by the umask; a umask that removes owner bits would leave a
        // file the caller cannot write. Exactly 0600, as `FileManager` attributes used to set.
        guard fchmod(file, 0o600) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(file)
            remove(url)
            throw error
        }
        return file
    }

    private static func write(_ bytes: UnsafeRawBufferPointer, to file: Handle) throws {
        var offset = 0
        while offset < bytes.count {
            let count = posixWrite(file, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            offset += count
        }
    }

    private static func flush(_ file: Handle) throws {
        guard fsync(file) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func close(_ file: Handle) {
#if canImport(Darwin)
        _ = Darwin.close(file)
#else
        _ = Glibc.close(file)
#endif
    }

    private static func rename(_ source: URL, over destination: URL) throws {
#if canImport(Darwin)
        let result = Darwin.rename(source.path, destination.path)
#else
        let result = Glibc.rename(source.path, destination.path)
#endif
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func remove(_ url: URL) { _ = unlink(url.path) }
#endif
}
