import BeepbarCore
import Foundation

/// `credential.token` in `directory`, plain UTF-8, user-only from creation and replaced atomically
/// (`PrivateFile`). Engine-owned port of the app's `FileTokenStore`: same file name, same
/// `.credential-*.tmp` sweep, same bytes. The host passes the folder (`Application Support/Beepbar`
/// on macOS).
public struct FileCredentialStore: CredentialStore {
    public static let fileName = "credential.token"
    static let tempFilePrefix = ".credential-"
    static let tempFileSuffix = ".tmp"
    /// The folder name every existing install uses; see `FileTokenStore.applicationSupportDirectoryName`.
    public static let applicationSupportDirectoryName = "Beepbar"

    private let directory: URL
    private let removeFile: @Sendable (URL) throws -> Void

    public init(directory: URL, removeFile: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) {
        self.directory = directory
        self.removeFile = removeFile
    }

    private var url: URL { directory.appendingPathComponent(Self.fileName) }

    public func load() throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else { throw CredentialStoreError.write }
        guard let token = String(data: data, encoding: .utf8), !token.isEmpty else { throw CredentialStoreError.corrupt }
        return token
    }

    public func save(_ token: String) throws {
        do {
            try PrivateFile.ensureDirectory(directory)
#if !os(Windows)
            // Re-assert 0700: the sync database may have created the folder first with default permissions.
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
#endif
            try sweepTemporaries { try FileManager.default.removeItem(at: $0) }
            try PrivateFile.replace(url, with: Data(token.utf8), temporaryName: "\(Self.tempFilePrefix)\(UUID().uuidString)\(Self.tempFileSuffix)")
#if canImport(Darwin)
            var file = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try file.setResourceValues(values)
#endif
        } catch {
            throw CredentialStoreError.write
        }
    }

    /// Tries the token file and every leftover temporary file even when one fails; throws the first failure.
    public func delete() throws {
        var failure: (any Error)?
        if FileManager.default.fileExists(atPath: url.path) {
            do { try removeFile(url) } catch { failure = error }
        }
        do { try sweepTemporaries(removeFile) } catch { failure = failure ?? error }
        if let failure { throw failure }
    }

    private func sweepTemporaries(_ remove: (URL) throws -> Void) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        var failure: (any Error)?
        for item in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where item.lastPathComponent.hasPrefix(Self.tempFilePrefix) && item.lastPathComponent.hasSuffix(Self.tempFileSuffix) {
            do { try remove(item) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }
}
