import Foundation
#if canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#else
import Glibc
#endif

public enum ExportDestinationError: Error, Sendable, Equatable {
    case insideSyncRoot
    case containsSyncRoot
    /// It could not be proven that the folder and the sync root are disjoint: a relative path or
    /// one with `.`/`..`, a dangling link, a folder that cannot be examined, a sync root that is
    /// not there (unplugged drive), or on Windows a network path.
    case unverifiable
}

/// Where files downloaded outside the sync may go: never inside the sync root, around it, or on it.
/// Untracked copies there could be adopted by move detection or force numbered names on tracked files.
public enum ExportDestinationPolicy {
    /// Answers the folder with every link in its existing part resolved, which is the one to write
    /// into. The folder itself need not exist yet; every sync root must.
    ///
    /// Folders are compared by file identity (volume and file number), never by name, so symbolic
    /// links, junctions, letter case, Unicode normalisation, 8.3 names and `subst` drives all
    /// compare as the folder they reach.
    @discardableResult
    public static func validate(_ destination: URL, syncRoots: [URL]) throws -> URL {
        let (existing, missing) = try deepestExisting(destination)
        let destinationChain = try identities(upFrom: existing.path)
        for root in syncRoots {
            let (resolved, rootMissing) = try deepestExisting(root)
            guard rootMissing.isEmpty, resolved.isDirectory else { throw ExportDestinationError.unverifiable }
            if destinationChain.contains(resolved.identity) { throw ExportDestinationError.insideSyncRoot }
            // A folder that does not exist yet cannot contain the root, which does.
            if missing.isEmpty, try identities(upFrom: resolved.path).contains(existing.identity) {
                throw ExportDestinationError.containsSyncRoot
            }
        }
        guard existing.isDirectory else { throw ExportDestinationError.unverifiable }
        return missing.reduce(fileURL(existing.path)) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    private struct Identity: Hashable {
        let volume: UInt64
        let file: UInt64
    }

    private struct Folder {
        /// Canonical: no link anywhere on it.
        let path: String
        let identity: Identity
        let isDirectory: Bool
    }

    /// The deepest part of `url` that exists, resolved, and the names below it that do not.
    private static func deepestExisting(_ url: URL) throws -> (Folder, [String]) {
        guard url.isFileURL, !url.pathComponents.contains(where: { $0 == "." || $0 == ".." }) else {
            throw ExportDestinationError.unverifiable
        }
        var current = url
        var missing: [String] = []
        while true {
            if let folder = try resolve(current.path) { return (folder, missing) }
            let parent = current.deletingLastPathComponent()
            guard parent.path != current.path else { throw ExportDestinationError.unverifiable }
            missing.insert(current.lastPathComponent, at: 0)
            current = parent
        }
    }

    private static func identities(upFrom path: String) throws -> Set<Identity> {
        var result: Set<Identity> = []
        for ancestor in ancestors(of: path) {
            guard let folder = try resolve(ancestor) else { throw ExportDestinationError.unverifiable }
            result.insert(folder.identity)
        }
        return result
    }

#if os(Windows)
    /// `nil` when nothing has this name. A link whose target is gone is not "nothing".
    private static func resolve(_ path: String) throws -> Folder? {
        var native = path.replacingOccurrences(of: "/", with: "\\")
        // `URL.path` can spell a drive path `/C:/...`.
        if native.hasPrefix("\\"), native.dropFirst().dropFirst().hasPrefix(":") { native.removeFirst() }
        if native.hasSuffix(":") { native += "\\" }
        if native.utf16.count >= 248, !native.hasPrefix("\\\\") { native = "\\\\?\\" + native }
        let wide = Array(native.utf16) + [0]
        // Without FILE_FLAG_OPEN_REPARSE_POINT the open follows junctions and symbolic links.
        let handle = wide.withUnsafeBufferPointer {
            CreateFileW($0.baseAddress, DWORD(FILE_READ_ATTRIBUTES),
                        DWORD(FILE_SHARE_READ) | DWORD(FILE_SHARE_WRITE) | DWORD(FILE_SHARE_DELETE),
                        nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            let error = GetLastError()
            let attributes = wide.withUnsafeBufferPointer { GetFileAttributesW($0.baseAddress) }
            guard attributes == DWORD.max,
                  error == DWORD(ERROR_FILE_NOT_FOUND) || error == DWORD(ERROR_PATH_NOT_FOUND) else {
                throw ExportDestinationError.unverifiable
            }
            return nil
        }
        defer { CloseHandle(handle) }
        var information = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(handle, &information) else { throw ExportDestinationError.unverifiable }
        var buffer = [UInt16](repeating: 0, count: 32_768)
        let length = buffer.withUnsafeMutableBufferPointer {
            GetFinalPathNameByHandleW(handle, $0.baseAddress, DWORD($0.count), 0)
        }
        guard length > 0, Int(length) < buffer.count else { throw ExportDestinationError.unverifiable }
        let final = String(decoding: buffer.prefix(Int(length)), as: UTF16.self)
        // Only `\\?\X:\...`. A network share can reach a local folder through a path whose
        // parents never show that folder, so disjointness cannot be proven there.
        let characters = Array(final.utf16.prefix(7))
        guard final.hasPrefix("\\\\?\\"), characters.count == 7, characters[5] == 58, characters[6] == 92 else {
            throw ExportDestinationError.unverifiable
        }
        return Folder(
            path: final,
            identity: Identity(
                volume: UInt64(information.dwVolumeSerialNumber),
                file: UInt64(information.nFileIndexHigh) << 32 | UInt64(information.nFileIndexLow)),
            isDirectory: information.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0)
    }

    /// `\\?\C:\a\b` → itself, `\\?\C:\a`, `\\?\C:\`.
    private static func ancestors(of path: String) -> [String] {
        let components = path.dropFirst(4).split(separator: "\\").map(String.init)
        return (1...max(components.count, 1)).reversed().map { count in
            "\\\\?\\" + components.prefix(count).joined(separator: "\\") + (count == 1 ? "\\" : "")
        }
    }

    private static func fileURL(_ canonical: String) -> URL {
        URL(fileURLWithPath: String(canonical.dropFirst(4)), isDirectory: true)
    }
#else
    /// `nil` when nothing has this name. A link whose target is gone is not "nothing".
    private static func resolve(_ path: String) throws -> Folder? {
        var link = stat()
        guard lstat(path, &link) == 0 else {
            guard errno == ENOENT else { throw ExportDestinationError.unverifiable }
            return nil
        }
        guard let resolved = realpath(path, nil) else { throw ExportDestinationError.unverifiable }
        defer { free(resolved) }
        let canonical = String(cString: resolved)
        var metadata = stat()
        guard stat(canonical, &metadata) == 0 else { throw ExportDestinationError.unverifiable }
        return Folder(
            path: canonical,
            identity: Identity(volume: UInt64(truncatingIfNeeded: metadata.st_dev), file: UInt64(metadata.st_ino)),
            isDirectory: (metadata.st_mode & S_IFMT) == S_IFDIR)
    }

    private static func ancestors(of path: String) -> [String] {
        var result = [path]
        var current = path as NSString
        while current.length > 1 {
            current = current.deletingLastPathComponent as NSString
            result.append(current as String)
        }
        return result
    }

    private static func fileURL(_ canonical: String) -> URL {
        URL(fileURLWithPath: canonical, isDirectory: true)
    }
#endif
}
