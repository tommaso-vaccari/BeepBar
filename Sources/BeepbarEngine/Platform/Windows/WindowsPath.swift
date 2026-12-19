#if os(Windows)
import Foundation
import WinSDK

enum WindowsPath {
    /// `GetFullPathNameW`, then the trailing separator trimmed unless the path is a drive root
    /// (`C:\`) or a UNC share root. Case is not changed. `nil` when the call fails.
    static func full(_ path: String) -> String? {
        let wide = Array(path.utf16) + [0]
        let needed = GetFullPathNameW(wide, 0, nil, nil)
        guard needed > 0 else { return nil }
        var buffer = [UInt16](repeating: 0, count: Int(needed))
        let written = GetFullPathNameW(wide, DWORD(buffer.count), &buffer, nil)
        guard written > 0, Int(written) < buffer.count else { return nil }
        var result = String(decoding: buffer.prefix(Int(written)), as: UTF16.self)
        while result.count > 3, result.hasSuffix("\\") || result.hasSuffix("/"), !isRoot(result) { result.removeLast() }
        return result
    }

    private static func isRoot(_ path: String) -> Bool {
        let parts = path.split(whereSeparator: { $0 == "\\" || $0 == "/" })
        if path.hasPrefix("\\\\") { return parts.count <= 2 }
        return parts.count <= 1
    }
}
#endif
