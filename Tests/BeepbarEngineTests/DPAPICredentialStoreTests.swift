#if os(Windows)
import BeepbarEngine
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
struct DPAPICredentialStoreTests {
    private func with(_ body: (URL, DPAPICredentialStore) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BeepbarDPAPI-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory, DPAPICredentialStore(directory: directory))
    }

    @Test func roundTripsAndNeverStoresPlaintext() throws {
        try with { directory, store in
            try store.save("synthetic-token-123")
            #expect(try store.load() == "synthetic-token-123")
            let blob = try Data(contentsOf: directory.appendingPathComponent(DPAPICredentialStore.fileName))
            #expect(blob.range(of: Data("synthetic-token-123".utf8)) == nil)
            try store.save("second")
            #expect(try store.load() == "second")
        }
    }

    @Test func absentReadsAsNilAndDeleteIsIdempotent() throws {
        try with { _, store in
            #expect(try store.load() == nil)
            try store.delete()
            try store.save("a")
            try store.delete()
            #expect(try store.load() == nil)
        }
    }

    /// The first launch: the path is missing, not only the file (ERROR_PATH_NOT_FOUND).
    @Test func aMissingParentFolderIsSignedOut() throws {
        try with { directory, _ in
            let store = DPAPICredentialStore(directory: directory.appendingPathComponent("Beepbar", isDirectory: true))
            #expect(try store.load() == nil)
            try store.delete()
        }
    }

    @Test func deleteSweepsOrphanedTemporaries() throws {
        try with { directory, store in
            try store.save("a")
            let orphan = directory.appendingPathComponent(".credential-crash.tmp")
            try Data("x".utf8).write(to: orphan)
            try store.delete()
            #expect(!FileManager.default.fileExists(atPath: orphan.path))
            #expect(try store.load() == nil)
        }
    }

    @Test func aTamperedBlobIsCorrupt() throws {
        try with { directory, store in
            try store.save("synthetic-token-123")
            let url = directory.appendingPathComponent(DPAPICredentialStore.fileName)
            var blob = try Data(contentsOf: url)
            blob[blob.count / 2] ^= 0xFF
            try blob.write(to: url)
            #expect(throws: CredentialStoreError.corrupt) { try store.load() }
        }
    }

    @Test func garbageAndEmptyBlobsAreCorrupt() throws {
        try with { directory, store in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(DPAPICredentialStore.fileName)
            try Data("not a blob".utf8).write(to: url)
            #expect(throws: CredentialStoreError.corrupt) { try store.load() }
            try Data().write(to: url)
            #expect(throws: CredentialStoreError.corrupt) { try store.load() }
        }
    }
}
#endif
