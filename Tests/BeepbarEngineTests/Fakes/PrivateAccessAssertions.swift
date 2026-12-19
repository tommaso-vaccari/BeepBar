import Foundation
import Testing
#if os(Windows)
import CWinFilesystem
#endif

/// Records an issue unless only the current user can open `url`: POSIX mode exactly 0600 for a
/// file and 0700 for a folder; on Windows a DACL whose single entry grants the current user,
/// set at creation or inherited from a private folder.
func expectOnlyUserCanAccess(_ url: URL, sourceLocation: SourceLocation = #_sourceLocation) throws {
#if os(Windows)
    let native = try #require(url.withUnsafeFileSystemRepresentation { $0.flatMap { String(validatingCString: $0) } })
    let wide = Array(native.utf16) + [0]
    #expect(wide.withUnsafeBufferPointer { beepbar_private_is_user_only($0.baseAddress) } == 1,
            "\(url.lastPathComponent) is not user-only", sourceLocation: sourceLocation)
#else
    let mode = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    let expected = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? 0o700 : 0o600
    #expect(mode & 0o777 == expected, "\(url.lastPathComponent) has mode \(String(mode, radix: 8))", sourceLocation: sourceLocation)
#endif
}

extension URL {
    /// The path as the platform's C libraries take it (SQLite on Windows needs `C:\...`).
    var nativePath: String {
        withUnsafeFileSystemRepresentation { String(cString: $0!) }
    }
}
