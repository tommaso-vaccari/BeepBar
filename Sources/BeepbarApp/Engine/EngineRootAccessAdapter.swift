import BeepbarEngine
import Foundation

/// The folder picked in the open panel, resolved as 4.0.x `chooseRoot` and `useRoot` do it: registered by
/// its symlink-resolved path, with the picked path kept so a root recorded under it is found and moved.
///
/// The app is not sandboxed and 4.0.x stores no security-scoped bookmark, so `bookmark` stays `nil`:
/// `SyncDatabase.registerRoot` overwrites the stored one with whatever it is given.
struct MacRootAccess: RootAccess {
    func resolve(pickedPath: String) async throws -> AccessibleRoot {
        let picked = URL(fileURLWithPath: pickedPath).standardizedFileURL
        let resolved = picked.resolvingSymlinksInPath()
        return AccessibleRoot(path: resolved.path, legacyPath: picked.path == resolved.path ? nil : picked.path)
    }
}
