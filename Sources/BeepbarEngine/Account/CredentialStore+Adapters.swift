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
    private let examine: @Sendable (URL) throws -> Void

    public init(
        directory: URL, removeFile: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
        examine: @escaping @Sendable (URL) throws -> Void = { _ = try FileManager.default.attributesOfItem(atPath: $0.path) }
    ) {
        self.directory = directory
        self.removeFile = removeFile
        self.examine = examine
    }

    private var url: URL { directory.appendingPathComponent(Self.fileName) }

    /// Only "no such file" is absent. `fileExists` is also false when the path cannot be examined, and
    /// reading that as signed out would clear the account's saved results: it throws instead.
    /// `examine` is injected by tests: no path is unexaminable in the same way on every system.
    static func isAbsent(
        _ url: URL, examine: (URL) throws -> Void = { _ = try FileManager.default.attributesOfItem(atPath: $0.path) }
    ) throws -> Bool {
        do {
            try examine(url)
            return false
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return true
        }
    }

    public func load() throws -> String? {
        do { if try Self.isAbsent(url, examine: examine) { return nil } } catch { throw CredentialStoreError.write }
        excludeFromBackup()  // best effort: an older file may predate the flag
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
            try? Self.sweepTemporaries(in: directory) { try FileManager.default.removeItem(at: $0) }
            try PrivateFile.replace(url, with: Data(token.utf8), temporaryName: "\(Self.tempFilePrefix)\(UUID().uuidString)\(Self.tempFileSuffix)")
            excludeFromBackup()
        } catch {
            throw CredentialStoreError.write
        }
    }

    private func excludeFromBackup() {
#if canImport(Darwin)
        var file = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
#endif
    }

    /// Tries the token file and every leftover temporary file even when one fails; throws the first failure.
    public func delete() throws { try Self.delete(file: url, in: directory, remove: removeFile, examine: examine) }

    static func delete(
        file: URL, in directory: URL, remove: (URL) throws -> Void,
        examine: (URL) throws -> Void = { _ = try FileManager.default.attributesOfItem(atPath: $0.path) }
    ) throws {
        var failure: (any Error)?
        do { if try !isAbsent(file, examine: examine) { try remove(file) } } catch { failure = error }
        do { try sweepTemporaries(in: directory, remove) } catch { failure = failure ?? error }
        if let failure { throw failure }
    }

    /// Removes every `.credential-*.tmp` in `directory`, attempting all; throws the first failure.
    static func sweepTemporaries(in directory: URL, _ remove: (URL) throws -> Void) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        var failure: (any Error)?
        for item in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where item.lastPathComponent.hasPrefix(tempFilePrefix) && item.lastPathComponent.hasSuffix(tempFileSuffix) {
            do { try remove(item) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }
}
