import BeepbarCore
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

/// Why a folder the user picked cannot hold the materials, thrown by an adapter's `resolve`. Any other
/// error only says that the folder could not be used.
public enum RootRefusal: Error, Sendable, CaseIterable {
    /// Files are followed by identity and replaced atomically, which FAT and exFAT drives cannot do.
    case notNTFS
    /// OneDrive or a similar service: it changes, moves and empties the files on its own.
    case cloud

    var message: BilingualText {
        switch self {
        case .notNTFS:
            BilingualText(
                "Il disco di questa cartella non è in formato NTFS. Scegli una cartella su un disco NTFS, come C:.",
                "This folder's drive isn't formatted as NTFS. Choose a folder on an NTFS drive, such as C:.")
        case .cloud:
            BilingualText(
                "Questa cartella è sincronizzata da OneDrive o da un altro servizio cloud. Scegli una cartella che non sia sincronizzata.",
                "This folder is synced by OneDrive or another cloud service. Choose a folder that isn't synced.")
        }
    }

#if os(Windows)
    /// `nil` also when the folder cannot be examined: what opens it next says so.
    public static func of(path: String) -> RootRefusal? {
        switch FileStore.rootSupport(atPath: path) {
        case .notNTFS: .notNTFS
        case .cloud: .cloud
        case .supported, .unknown: nil
        }
    }
#endif
}

/// Turns what the user picked into a folder the process can use. The Mac adapter (bookmarks, symlink
/// resolution, security scope) is not part of the engine; Windows uses `IdentityRootAccess`.
public protocol RootAccess: Sendable {
    func resolve(pickedPath: String) async throws -> AccessibleRoot
}

/// The picked path is the accessible one. Windows refuses a folder the sync cannot work in.
public struct IdentityRootAccess: RootAccess {
#if os(Windows)
    private let refusal: @Sendable (String) -> RootRefusal?
    public init(refusal: @escaping @Sendable (String) -> RootRefusal? = RootRefusal.of(path:)) { self.refusal = refusal }
#else
    public init() {}
#endif
    public func resolve(pickedPath: String) async throws -> AccessibleRoot {
#if os(Windows)
        // Absolute and without `.`/`..`; case is kept. A drive root keeps its separator.
        let path = WindowsPath.full(pickedPath) ?? pickedPath
        if let refusal = refusal(path) { throw refusal }
        return AccessibleRoot(path: path)
#else
        return AccessibleRoot(path: pickedPath)
#endif
    }
}
