#if os(Windows)
import Crypto
import Foundation
import Testing
@testable import BeepbarCore

/// NTFS keeps names as written: composed "é" and "e" + U+0301 are two files, while `RelativePath`
/// stores the composed form. Reopening an enumerated entry must still reach the file on disk.
struct WindowsNTFSSpellingTests {
    private static let decomposed = "Cafe\u{0301}.txt"
    private static let composed = "Caf\u{00E9}.txt"

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Course"), withIntermediateDirectories: true)
        return root
    }

    @Test func reopensAnEnumeratedDecomposedNameOnDisk() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("decomposed".utf8)
        try bytes.write(to: root.appendingPathComponent("Course").appendingPathComponent(Self.decomposed))

        let store = try FileStore(root: root)
        let found = try await store.regularFiles(under: RelativePath("Course"))
        #expect(found.count == 1)
        let entry = try #require(found.first)
        #expect(entry.size == Int64(bytes.count))
        #expect(try await store.regularFileIdentity(entry.path) == entry.identity)
        guard case .present(let snapshot) = try await store.snapshotRegularFile(entry.path) else {
            Issue.record("the enumerated entry cannot be reopened"); return
        }
        #expect(snapshot.inode == entry.identity.inode)
    }
    /// KELVIN SIGN normalizes to ASCII `K`, so its stored path could not reopen it on the ASCII
    /// fast path: enumeration skips it and leaves the file alone.
    @Test func skipsANameWhoseComposedFormIsASCII() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let kelvin = root.appendingPathComponent("Course").appendingPathComponent("\u{212A}.txt")
        try Data("kelvin".utf8).write(to: kelvin)

        let store = try FileStore(root: root)
        #expect(try await store.regularFiles(under: RelativePath("Course")).isEmpty)
        #expect(try Data(contentsOf: kelvin) == Data("kelvin".utf8))
    }
    /// Two names with one NFC form are one path to Core: the exact NFC file represents it and
    /// the decomposed twin stays on disk, untouched and invisible to sync.
    @Test func exposesOnlyTheComposedFileWhenBothSpellingsExist() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Course")
        try Data("a".utf8).write(to: folder.appendingPathComponent(Self.decomposed))
        try Data("bb".utf8).write(to: folder.appendingPathComponent(Self.composed))

        let store = try FileStore(root: root)
        let found = try await store.regularFiles(under: RelativePath("Course"))
        #expect(found.count == 1)
        #expect(found.first?.size == 2)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.count == 2)
        #expect(try Data(contentsOf: folder.appendingPathComponent(Self.decomposed)) == Data("a".utf8))
    }

    /// Without an exact NFC file the path is ambiguous, so none of the twins is returned.
    @Test func skipsAmbiguousSpellingsWithoutAnExactName() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Course")
        try Data("a".utf8).write(to: folder.appendingPathComponent(Self.decomposed))
        // A third spelling: composed base letter plus a combining mark that has no precomposed form.
        try Data("b".utf8).write(to: folder.appendingPathComponent("Cafe\u{0301}\u{0323}.txt"))
        try Data("c".utf8).write(to: folder.appendingPathComponent("Cafe\u{0323}\u{0301}.txt"))

        let store = try FileStore(root: root)
        let found = try await store.regularFiles(under: RelativePath("Course"))
        #expect(found.map(\.size) == [1])
    }

    /// A stored NFC path reaches a file that exists only in decomposed spelling.
    @Test func storedComposedPathReachesADecomposedFile() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("De\u{0301}")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent(Self.decomposed))

        let store = try FileStore(root: root)
        let stored = try RelativePath("D\u{00E9}/" + Self.composed)
        guard case .present(let snapshot) = try await store.snapshotRegularFile(stored) else {
            Issue.record("the stored path cannot reach the file"); return
        }
        #expect(try await store.regularFileIdentity(stored)?.inode == snapshot.inode)
        #expect(try await store.existingRegularFiles([stored]) == [stored])
        // The same stored path, enumerated, agrees with the direct lookup.
        let found = try await store.regularFiles(under: RelativePath("D\u{00E9}"))
        #expect(found.first?.identity.inode == snapshot.inode)
    }

    /// An NFC destination whose decomposed spelling exists is occupied: no second file is made.
    @Test func decomposedFileOccupiesTheComposedDestination() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("x".utf8).write(to: root.appendingPathComponent("Course").appendingPathComponent(Self.decomposed))

        let store = try FileStore(root: root)
        #expect(try await store.destinationIsOccupied(RelativePath("Course/" + Self.composed)))
    }

    /// Installing an NFC path next to an NFD-only file is a collision, not a second file.
    @Test func installRefusesAComposedDestinationOccupiedByADecomposedFile() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Course")
        let local = Data("local".utf8)
        try local.write(to: folder.appendingPathComponent(Self.decomposed))

        let store = try FileStore(root: root)
        let stage = try await store.createStage()
        try await store.write(Data("incoming".utf8), to: stage)
        let artifact = try await store.finalize(stage)
        let destination = try RelativePath("Course/" + Self.composed)
        #expect(try await store.install(artifact, at: destination, expectedLocal: .missing) == .localChanged)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [Self.decomposed])
        #expect(try Data(contentsOf: folder.appendingPathComponent(Self.decomposed)) == local)
    }

    /// Ensuring an NFC folder whose disk spelling is NFD reuses it instead of creating a twin.
    @Test func ensureReusesADecomposedFolder() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let existing = root.appendingPathComponent("De\u{0301}")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: false)
        try Data("x".utf8).write(to: existing.appendingPathComponent("f.txt"))

        let store = try FileStore(root: root)
        let ensured = try await store.ensureTopLevelDirectory("D\u{00E9}")
        #expect(ensured.created == false)
        #expect(try await store.topLevelDirectoryIdentity("D\u{00E9}") == ensured.identity)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0 != "Course" }
        #expect(names == ["De\u{0301}"])
        #expect(try await store.regularFiles(under: RelativePath("D\u{00E9}")).count == 1)
    }

    /// A hidden NFD twin must not strand the user's synced file: replacing it renames within the
    /// same name, so no twin check applies and staging ends up empty.
    @Test func replacesAnExactFileNextToADecomposedTwin() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Course")
        try Data("synced".utf8).write(to: folder.appendingPathComponent(Self.composed))
        try Data("twin".utf8).write(to: folder.appendingPathComponent(Self.decomposed))

        let store = try FileStore(root: root)
        let stage = try await store.createStage()
        try await store.write(Data("update".utf8), to: stage)
        let artifact = try await store.finalize(stage)
        let path = try RelativePath("Course/" + Self.composed)
        let digest = SHA256.hash(data: Data("synced".utf8)).map { String(format: "%02x", $0) }.joined()
        guard case .installedReplacing(let rollback) = try await store.install(artifact, at: path, expectedLocal: .present(sha256: digest)) else {
            Issue.record("the update was not installed"); return
        }
        try await store.discard(rollback)

        #expect(try Data(contentsOf: folder.appendingPathComponent(Self.composed)) == Data("update".utf8))
        #expect(try Data(contentsOf: folder.appendingPathComponent(Self.decomposed)) == Data("twin".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
        let staging = root.appendingPathComponent(".beepbar").appendingPathComponent("staging")
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
    }

    /// The twin check compares `PathKey`, so a differently cased decomposed name occupies the destination.
    @Test func installRefusesADestinationOccupiedByACaseAndMarkVariant() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Course")
        try Data("local".utf8).write(to: folder.appendingPathComponent("cafe\u{0301}.txt"))

        let store = try FileStore(root: root)
        let stage = try await store.createStage()
        try await store.write(Data("incoming".utf8), to: stage)
        let artifact = try await store.finalize(stage)
        let destination = try RelativePath("Course/" + Self.composed)
        #expect(try await store.install(artifact, at: destination, expectedLocal: .missing) == .localChanged)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
    }

    /// Names that differ in case and in normalization are still one path.
    @Test func enumeratesCaseAndMarkVariantsAsOneEntry() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Course")
        try Data("a".utf8).write(to: folder.appendingPathComponent(Self.composed))
        try Data("bb".utf8).write(to: folder.appendingPathComponent("CAFE\u{0301}.TXT"))

        let store = try FileStore(root: root)
        let found = try await store.regularFiles(under: RelativePath("Course"))
        #expect(found.count == 1)
        #expect(found.first?.size == 1)
    }

    /// Moving a file onto the NFC spelling of its own name is not blocked by itself.
    @Test func caseOnlyMoveOfADecomposedFileDoesNotSeeItselfAsATwin() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Course")
        try Data("x".utf8).write(to: folder.appendingPathComponent("cafe\u{0301}.txt"))

        let store = try FileStore(root: root)
        let source = try RelativePath("Course/caf\u{00E9}.txt")
        guard case .present(let snapshot) = try await store.snapshotRegularFile(source) else {
            Issue.record("the source is not reachable"); return
        }
        try await store.moveRegularFile(from: source, to: RelativePath("Course/Caf\u{00E9}.txt"), expected: snapshot)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
    }
}
#endif
