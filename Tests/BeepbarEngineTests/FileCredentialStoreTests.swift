import BeepbarEngine
import Foundation
import Testing

/// Ports of the `FileTokenStoreTests` that exercise the store itself (assertions unchanged, the
/// store is `FileCredentialStore` over a throwaway folder). The controller test
/// `testSignOutFailureKeepsAccountConnected` is `EngineAccountTests.signOutFailureKeepsTheAccountConnected`.
@Suite(.timeLimit(.minutes(1)))
struct FileCredentialStoreTests {
    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BeepbarTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func with(_ body: (URL, FileCredentialStore) throws -> Void) throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory, FileCredentialStore(directory: directory))
    }

    @Test func defaultDirectoryIsTheFrozenApplicationSupportFolder() {
        #expect(FileCredentialStore.applicationSupportDirectoryName == "Beepbar")
        #expect(FileCredentialStore.fileName == "credential.token")
    }

    @Test func nothingStoredBeforeAnySave() throws {
        try with { _, store in
            let stored = try store.load()
            #expect(stored == nil)
        }
    }

    /// The first launch: not even the data folder's parent is there (on Windows ERROR_PATH_NOT_FOUND,
    /// not ERROR_FILE_NOT_FOUND). That is absent, never "unreadable".
    @Test func aMissingParentFolderIsSignedOut() throws {
        let store = FileCredentialStore(directory: makeDirectory().appendingPathComponent("Beepbar", isDirectory: true))
        #expect(try store.load() == nil)
        try store.delete()
    }

    @Test func saveThenLoadRoundTrips() throws {
        try with { _, store in
            try store.save("a-token")
            #expect(try store.load() == "a-token")
        }
    }

    @Test func saveOverwritesPreviousToken() throws {
        try with { _, store in
            try store.save("first")
            try store.save("second")
            #expect(try store.load() == "second")
        }
    }

    @Test func deleteRemovesStoredCredential() throws {
        try with { _, store in
            try store.save("a-token")
            try store.delete()
            #expect(try store.load() == nil)
        }
    }

    @Test func deleteWithNothingStoredSucceeds() throws {
        try with { _, store in try store.delete() }
    }

    @Test func deleteRemovesOrphanedCredentialTempFile() throws {
        try with { directory, store in
            try store.save("a-token")
            let tempURL = directory.appendingPathComponent(".credential-\(UUID().uuidString).tmp")
            try Data("a-token".utf8).write(to: tempURL)
            try store.delete()
            #expect(!FileManager.default.fileExists(atPath: tempURL.path))
            #expect(try store.load() == nil)
        }
    }

    @Test func deletionAttemptsEverySecretAfterAFailure() throws {
        for primaryFails in [false, true] {
            try with { directory, _ in
                let attempted = Attempts()
                let store = FileCredentialStore(directory: directory) { url in
                    attempted.insert(url.lastPathComponent)
                    if (url.lastPathComponent == "credential.token") == primaryFails { throw CocoaError(.fileWriteNoPermission) }
                    try FileManager.default.removeItem(at: url)
                }
                try store.save("synthetic-token")
                let orphan = directory.appendingPathComponent(".credential-crash.tmp")
                try Data("synthetic-leftover".utf8).write(to: orphan)
                #expect(throws: (any Error).self) { try store.delete() }
                #expect(attempted.names == ["credential.token", orphan.lastPathComponent])
                #expect((try store.load() != nil) == primaryFails)
                #expect(FileManager.default.fileExists(atPath: orphan.path) == !primaryFails)
            }
        }
    }

    @Test func deleteReportsFailureAndKeepsStoredCredential() throws {
        try with { directory, _ in
            let store = FileCredentialStore(directory: directory) { _ in throw CocoaError(.fileWriteNoPermission) }
            try store.save("a-token")
            #expect(throws: (any Error).self) { try store.delete() }
            #expect(try store.load() == "a-token")
        }
    }

    /// A path that cannot be examined is not a missing token: signed out would clear the saved results.
    /// A name longer than any file system takes is one such path, without permissions or links.
    @Test func aPathThatCannotBeExaminedIsNotSignedOut() throws {
        try with { directory, _ in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let store = FileCredentialStore(directory: directory.appendingPathComponent(String(repeating: "a", count: 300)))
            #expect(throws: CredentialStoreError.write) { try store.load() }
            #expect(throws: (any Error).self) { try store.delete() }
        }
    }

    @Test func emptyFileContentsAreCorrupt() throws {
        try with { directory, store in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            _ = FileManager.default.createFile(atPath: directory.appendingPathComponent("credential.token").path, contents: Data())
            #expect(throws: CredentialStoreError.corrupt) { try store.load() }
        }
    }

    @Test func invalidUTF8IsCorrupt() throws {
        try with { directory, store in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            _ = FileManager.default.createFile(atPath: directory.appendingPathComponent("credential.token").path, contents: Data([0xFF, 0xFE, 0x00]))
            #expect(throws: CredentialStoreError.corrupt) { try store.load() }
        }
    }

    #if !os(Windows)
    private func permissions(_ url: URL) throws -> Int? {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    @Test func savedAndOverwrittenFileHaveOwnerOnlyPermissions() throws {
        try with { directory, store in
            try store.save("first")
            #expect(try permissions(directory.appendingPathComponent("credential.token")) == 0o600)
            try store.save("second")
            #expect(try permissions(directory.appendingPathComponent("credential.token")) == 0o600)
        }
    }

    @Test func directoryIsCreatedWithOwnerOnlyPermissions() throws {
        try with { directory, store in
            try store.save("a-token")
            #expect(try permissions(directory) == 0o700)
        }
    }

    @Test func directoryPermissionsAreReassertedEvenIfCreatedByAnotherComponentFirst() throws {
        try with { directory, store in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try store.save("a-token")
            #expect(try permissions(directory) == 0o700)
        }
    }
    #endif

    #if canImport(Darwin)
    @Test func tokenAndExistingTokenAreExcludedFromBackups() throws {
        try with { directory, store in
            try store.save("synthetic-token")
            let url = directory.appendingPathComponent("credential.token")
            // The attribute on disk, cleared with the system call: resource values can be stale, and a removal
            // made through them can reach the disk late and undo what the store sets (macOS 27, under load).
            let attribute = "com.apple.metadata:com_apple_backup_excludeItem"
            #expect(getxattr(url.path, attribute, nil, 0, 0, 0) >= 0)
            #expect(removexattr(url.path, attribute, 0) == 0)
            #expect(try store.load() == "synthetic-token")
            #expect(getxattr(url.path, attribute, nil, 0, 0, 0) >= 0)
        }
    }
    #endif
}

private final class Attempts: @unchecked Sendable {
    private let lock = NSLock()
    private var set: Set<String> = []
    func insert(_ name: String) { lock.withLock { _ = set.insert(name) } }
    var names: Set<String> { lock.withLock { set } }
}
