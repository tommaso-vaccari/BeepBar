import Foundation
import BeepbarCore
import BeepbarEngine
import os

/// The installed app's data: its Application Support folder and its preferences. A test process
/// never gets them: a path or preference that was not injected fails at once instead of reaching the
/// user's files. In the app nothing changes.
enum InstalledData {
    /// XCTest is loaded only by a test runner (Swift Testing suites share its bundle), never by the app.
    static let isTestProcess = NSClassFromString("XCTestCase") != nil
        || ["xctest", "swiftpm-testing-helper"].contains(ProcessInfo.processInfo.processName)

    struct Refused: Error {}

    /// `~/Library/Application Support`, to use `folder` in it: the only place the app resolves it.
    /// A test process gets it only for a folder of its own, never for the installed app's.
    static func applicationSupport(
        for folder: String = FileTokenStore.applicationSupportDirectoryName,
        create: Bool = false,
        inTestProcess: Bool = isTestProcess,
        system: (Bool) throws -> URL = { try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: $0) }
    ) throws -> URL {
        if inTestProcess {
            // The volume is normally case-insensitive; a path or dot component could lead back.
            guard !folder.isEmpty, folder != ".", folder != "..", !folder.contains("/"),
                  folder.lowercased() != FileTokenStore.applicationSupportDirectoryName.lowercased() else { throw Refused() }
        }
        return try system(create)
    }
}

/// File-backed storage for the revocable Moodle mobile token.
enum FileTokenStore {
    /// BeepBar's folder in Application Support, holding the token and `sync.sqlite`.
    /// It keeps the old `Beepbar` spelling on purpose even though the product name is now
    /// `BeepBar` (#56): every existing install stores its token and sync database here, and a
    /// renamed folder would make BeepBar start signed out, with an empty database, on update.
    static let applicationSupportDirectoryName = "Beepbar"
    /// Overridable only from tests (`@testable import`) so they can point at an isolated,
    /// throwaway subdirectory instead of the developer's real Application Support folder.
    nonisolated(unsafe) static var directoryName = applicationSupportDirectoryName
    private static let fileName = "credential.token"
    private static let tempFilePrefix = ".credential-"
    private static let tempFileSuffix = ".tmp"

    static func save(_ token: String) throws {
        let url = try fileURL()
        guard let data = token.data(using: .utf8) else { throw CredentialStorageError.write }
        try? cleanUpOrphanedTempFiles(in: url.deletingLastPathComponent())
        // Written with 0600 permissions from the moment the file is created (rather than
        // written-then-chmod'd), and moved into place atomically, so there is never a window
        // where the token sits on disk under the default, more permissive umask.
        var tempURL = url.deletingLastPathComponent().appendingPathComponent("\(tempFilePrefix)\(UUID().uuidString)\(tempFileSuffix)")
        do {
            // `PrivateFile` creates it exclusively, never through a link, with 0600 (#255).
            try PrivateFile.createEmpty(at: tempURL)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try tempURL.setResourceValues(values)
            try data.write(to: tempURL)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL, options: .usingNewMetadataOnly)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw CredentialStorageError.write
        }
    }

    static func load(_ access: CredentialAccess) throws -> String {
        let url = try fileURL()
        guard FileManager.default.fileExists(atPath: url.path) else { throw CredentialStorageError.absent }
        guard let data = try? Data(contentsOf: url) else { throw CredentialStorageError.write }
        guard let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            throw CredentialStorageError.corrupt
        }
        return token
    }

    static func containsCredential() throws -> Bool {
        let url = try fileURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        guard let data = try? Data(contentsOf: url) else { throw CredentialStorageError.write }
        guard let token = String(data: data, encoding: .utf8) else { return false }
        return !token.isEmpty
    }

    /// A crash or force-quit between creating the temp file and replacing the destination in
    /// `save()` leaves a stray `.tmp` behind; sweep those up before writing a new one.
    private static func cleanUpOrphanedTempFiles(in directory: URL) throws {
        let contents = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for item in contents where item.lastPathComponent.hasPrefix(tempFilePrefix) && item.lastPathComponent.hasSuffix(tempFileSuffix) {
            try FileManager.default.removeItem(at: item)
        }
    }

    static func delete(removeFile: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) throws {
        let url = try fileURL(excludeFromBackup: false)
        var failure: (any Error)?
        if FileManager.default.fileExists(atPath: url.path) {
            do { try removeFile(url) } catch { failure = error }
        }
        do {
            let contents = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            for item in contents where item.lastPathComponent.hasPrefix(tempFilePrefix) && item.lastPathComponent.hasSuffix(tempFileSuffix) {
                do { try removeFile(item) } catch { failure = failure ?? error }
            }
        } catch { failure = failure ?? error }
        if let failure { throw failure }
    }

    private static func fileURL(excludeFromBackup: Bool = true) throws -> URL {
        do {
            let directory = try applicationSupportDirectory().appendingPathComponent(directoryName, isDirectory: true)
            if !FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            // The same "Beepbar" directory also holds the sync database, created independently
            // by `WeBeepAuthenticationController.databaseDirectory()` with default permissions
            // when it runs first — re-assert 0700 here so the credential file's directory is
            // never left group/world-readable regardless of creation order.
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            guard excludeFromBackup else { return directory.appendingPathComponent(fileName) }
            for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where name.hasPrefix(tempFilePrefix) && name.hasSuffix(tempFileSuffix) {
                var temporary = directory.appendingPathComponent(name)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try temporary.setResourceValues(values)
            }
            var url = directory.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: url.path) {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try url.setResourceValues(values)
            }
            return url
        } catch {
            throw CredentialStorageError.write
        }
    }

    /// Never the developer's real Application Support folder when running a `--ui-preview` /
    /// `--ui-preview-onboarding` debug build, so a preview run's login/save calls can't touch the
    /// developer's real stored token.
    private static func applicationSupportDirectory() throws -> URL {
        if PreviewMode.isActive {
            return FileManager.default.temporaryDirectory.appendingPathComponent("Beepbar-credential-preview", isDirectory: true)
        }
        return try InstalledData.applicationSupport(for: directoryName, create: true)
    }
}

#if DEBUG
/// The engine's store in a test controller: the same backing as the vault the test injected, so a
/// token saved by one side is read by the other.
struct VaultCredentialStore: CredentialStore, @unchecked Sendable {
    let vault: CredentialVault
    let remove: () throws -> Void
    /// The token the engine finds at launch when the vault has none; gone at the first save or delete.
    private let assumed: OSAllocatedUnfairLock<String?>

    init(vault: CredentialVault, remove: @escaping () throws -> Void, signedInAtLaunch: Bool = false) {
        self.vault = vault
        self.remove = remove
        assumed = OSAllocatedUnfairLock(initialState: signedInAtLaunch ? "synthetic-launch-token" : nil)
    }

    /// A saved token the vault's backing store did not keep (a test vault whose write does nothing),
    /// with what that store answered instead. It stands until the store answers something else, as
    /// the vault's own cache kept it when the vault was the token's only owner.
    private let unkept = OSAllocatedUnfairLock<(token: String, stored: String?)?>(initialState: nil)

    func load() throws -> String? {
        if let unkept = unkept.withLock({ $0 }) {
            if (try? vault.readStored(.nonInteractive)) == unkept.stored { return unkept.token }
            self.unkept.withLock { $0 = nil }
        }
        do { return try vault.readStored(.nonInteractive) }
        catch CredentialStorageError.absent { return assumed.withLock { $0 } }
        catch CredentialStorageError.corrupt { throw CredentialStoreError.corrupt }
        catch { throw CredentialStoreError.write }
    }

    func save(_ token: String) throws {
        try vault.writeStored(token)
        let stored = try? vault.readStored(.nonInteractive)
        unkept.withLock { $0 = stored == token ? nil : (token, stored) }
        assumed.withLock { $0 = nil }
    }

    func delete() throws {
        try remove()
        unkept.withLock { $0 = nil }
        assumed.withLock { $0 = nil }
    }
}
#endif

enum PreviewMode {
    static var isActive: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-preview") || ProcessInfo.processInfo.arguments.contains("--ui-preview-onboarding")
#else
        false
#endif
    }
}

enum CredentialStorageError: Error, Sendable, Equatable {
    case write
    case absent
    case corrupt
}

extension CredentialVault {
    /// The vault over the installed app's token file. Creating it reads nothing.
    static func installed() -> CredentialVault { CredentialVault(read: FileTokenStore.load, write: FileTokenStore.save) }
}
