import Foundation

/// A sync folder the process may use. `path` is the canonical path the root is registered under;
/// `bookmark` is the Mac security-scoped bookmark and is `nil` everywhere else.
public struct AccessibleRoot: Sendable, Equatable {
    public var path: String
    public var bookmark: Data?
    /// The path the user picked when it differs from `path` (a symlink resolved by the Mac adapter): a
    /// root registered under it before paths were resolved is found and moved to `path`, as 4.0.x does.
    public var legacyPath: String?

    public init(path: String, bookmark: Data? = nil, legacyPath: String? = nil) {
        self.path = path
        self.bookmark = bookmark
        self.legacyPath = legacyPath
    }
}

/// Turns what the user picked into a folder the process can use. The Mac adapter (bookmarks, symlink
/// resolution, security scope) is not part of the engine; Windows uses `IdentityRootAccess`.
public protocol RootAccess: Sendable {
    func resolve(pickedPath: String) async throws -> AccessibleRoot
}

/// The picked path is the accessible one.
public struct IdentityRootAccess: RootAccess {
    public init() {}
    public func resolve(pickedPath: String) async throws -> AccessibleRoot {
#if os(Windows)
        // Absolute and without `.`/`..`; case is kept. A drive root keeps its separator.
        return AccessibleRoot(path: WindowsPath.full(pickedPath) ?? pickedPath)
#else
        return AccessibleRoot(path: pickedPath)
#endif
    }
}
