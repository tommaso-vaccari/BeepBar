import Foundation
import Testing
@testable import BeepbarApp

/// The file that carries the Polimi session between launches. It holds sign-on cookies, so it
/// must be private from the first byte, never half written, and gone without a trace on delete.
struct RecordingsSessionStoreTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recordings-store-\(UUID().uuidString)", isDirectory: true)
    private var store: RecordingsSessionStore {
        let folder = folder
        return RecordingsSessionStore { folder }
    }
    private var file: URL { folder.appendingPathComponent(RecordingsSessionStore.fileName) }

    private func permissions(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    private func leftovers() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0 != RecordingsSessionStore.fileName }
    }

    /// No file is "no session", not an error: the first launch with the feature on starts here.
    @Test func noFileMeansNoSession() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try store.load() == nil)
        try store.delete()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    /// Saved and read back byte for byte, owner-only (0600) in an owner-only folder (0700), with
    /// no temporary file left next to it. Guards against cookies sitting on disk readable by
    /// other users of the Mac.
    @Test func savesPrivatelyAndReadsBack() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(Data("first".utf8))
        try store.save(Data("second".utf8))
        #expect(try store.load() == Data("second".utf8))
        #expect(try permissions(file) == 0o600)
        #expect(try permissions(folder) == 0o700)
        #expect(try leftovers().isEmpty)
    }

    @Test func savingRestrictsAnExistingSharedFolder() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try store.save(Data("synthetic-session".utf8))
        #expect(try permissions(folder) == 0o700)
    }

    @Test(arguments: [false, true])
    func deletionAttemptsEverySecretAfterAFailure(primaryFails: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(Data("synthetic-session".utf8))
        let orphan = folder.appendingPathComponent(".recordings-session-crash.tmp")
        try Data("synthetic-leftover".utf8).write(to: orphan)
        var attempted: Set<String> = []
        #expect(throws: (any Error).self) {
            try store.delete { url in
                attempted.insert(url.lastPathComponent)
                if (url == file) == primaryFails { throw CocoaError(.fileWriteNoPermission) }
                try FileManager.default.removeItem(at: url)
            }
        }
        #expect(attempted == [file.lastPathComponent, orphan.lastPathComponent])
        #expect(FileManager.default.fileExists(atPath: file.path) == primaryFails)
        #expect(FileManager.default.fileExists(atPath: orphan.path) != primaryFails)
    }

    @Test func sessionLifetimeIsNotExtendedByReplacement() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date().addingTimeInterval(-9 * 86_400)
        try store.save(Data("first".utf8), now: start)
        try store.save(Data("replacement".utf8))
        #expect(try store.load(now: start.addingTimeInterval(10 * 86_400 - 1)) == Data("replacement".utf8))
        #expect(try store.load(now: start.addingTimeInterval(10 * 86_400)) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// #918 A10-F02: a date that cannot be read is not a first save.
    @Test func aSaveThatCannotReadTheDateKeepsTheSavedSession() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSinceNow: -8 * 86_400)
        try store.save(Data("first".utf8), now: start)
        #expect(throws: CocoaError.self) {
            try store.save(Data("renewed".utf8), previousDate: { _ in throw CocoaError(.fileReadUnknown) })
        }
        #expect(try store.load() == Data("first".utf8))
        let end = try #require(try store.expirationDate())
        #expect(abs(end.timeIntervalSince(start) - 10 * 86_400) < 1)
        #expect(try leftovers().isEmpty)
    }

    /// #918 A10-F02: the replaced file's creation date is not the new sign-in's.
    @Test func aNewSignInStartsTheSessionsDaysAgain() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date()
        try store.save(Data("first".utf8), now: now.addingTimeInterval(-8 * 86_400))
        try store.save(Data("signed in again".utf8), newSignIn: true, now: now)
        #expect(try store.load(now: now.addingTimeInterval(10 * 86_400 - 1)) == Data("signed in again".utf8))
    }

    @Test func sessionAndMigratedFileAreExcludedFromBackups() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(Data("session".utf8))
        #expect(isExcludedOnDisk(file))
        // Cleared with the system call: a removal made through `URLResourceValues` can reach the disk after
        // the call returns, and then undoes what `load` sets (measured on macOS 27 under load).
        #expect(removexattr(file.path, Self.exclusionAttribute, 0) == 0)
        _ = try store.load()
        #expect(isExcludedOnDisk(file))
    }

    private static let exclusionAttribute = "com.apple.metadata:com_apple_backup_excludeItem"

    /// What Time Machine reads. The resource value can be stale just after a change.
    private func isExcludedOnDisk(_ url: URL) -> Bool {
        getxattr(url.path, Self.exclusionAttribute, nil, 0, 0, 0) >= 0
    }

    /// Delete removes the session and the temporary files a crash mid-save can leave, but
    /// nothing else in BeepBar's folder (the token and the sync database live there too).
    @Test func deleteRemovesTheSessionAndCrashLeftoversOnly() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(Data("session".utf8))
        let orphan = folder.appendingPathComponent(".recordings-session-\(UUID().uuidString).tmp")
        let neighbour = folder.appendingPathComponent("credential.token")
        FileManager.default.createFile(atPath: orphan.path, contents: Data("half".utf8))
        FileManager.default.createFile(atPath: neighbour.path, contents: Data("token".utf8))
        try store.delete()
        #expect(try store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(FileManager.default.fileExists(atPath: neighbour.path))
    }

    /// A folder BeepBar can't write to makes the save fail loudly and leaves the previous
    /// session as it was, with no temporary file behind.
    @Test func aFailedSaveKeepsThePreviousSession() throws {
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        try store.save(Data("previous".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        #expect(throws: (any Error).self) { try store.save(Data("next".utf8)) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #expect(try store.load() == Data("previous".utf8))
        #expect(try leftovers().isEmpty)
    }
}
