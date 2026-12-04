#if os(Windows)
import Foundation
import Testing
@testable import BeepbarCore

struct WindowsFileStoreTests {
    /// Reads file identities through a held NTFS directory and distinguishes missing entries.
    @Test func readsNestedNTFSIdentityWithoutReopeningAnAbsolutePath() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let course = root.appendingPathComponent("Course")
        try fm.createDirectory(at: course, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data([1]).write(to: course.appendingPathComponent("notes.txt"))
        try Data([2]).write(to: course.appendingPathComponent("other.txt"))

        let directory = try WindowsNTFSRoot(root)
        let folder = try #require(try directory.entry(at: RelativePath("Course")))
        let first = try #require(try directory.entry(at: RelativePath("Course/notes.txt")))
        let same = try #require(try directory.entry(at: RelativePath("course/NOTES.txt")))
        let second = try #require(try directory.entry(at: RelativePath("Course/other.txt")))

        #expect(folder.isDirectory)
        #expect(!first.isDirectory)
        #expect(first.identity == same.identity)
        #expect(first.identity != second.identity)
        #expect(try directory.entry(at: RelativePath("Course/missing/file.txt")) == nil)
        #expect(throws: FileStoreError.ioFailure) {
            try directory.entry(at: RelativePath("Course/notes.txt/child"))
        }
    }

    /// A metadata-only handle would let the root be renamed while lookups were in flight.
    @Test func retainedRootPreventsRename() throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("root")
        let moved = parent.appendingPathComponent("moved")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: parent) }

        do {
            let directory = try WindowsNTFSRoot(root)
            withExtendedLifetime(directory) {
                #expect(throws: (any Error).self) { try fm.moveItem(at: root, to: moved) }
            }
        }
        try fm.moveItem(at: root, to: moved)
    }

    /// Identity queries reach the real adapter, while staging cannot touch existing contents.
    @Test func readOnlyRootPreservesExistingContents() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let document = root.appendingPathComponent("edited.txt")
        let localEdit = Data("unpublished local work".utf8)
        try localEdit.write(to: document)

        let store = try FileStore(root: root)
        let path = try RelativePath("edited.txt")
        #expect(try await store.containsRegularFile(path))
        #expect(try await store.regularFileIdentity(path) != nil)
        #expect(try await store.topLevelDirectoryState("edited.txt") == .other)
        await #expect(throws: FileStoreError.unsupported) { _ = try await store.createStage() }
        #expect(throws: FileStoreError.unsupported) { try FileStore.defaultTrash(document) }
        #expect(try fm.contentsOfDirectory(atPath: root.path) == ["edited.txt"])
        #expect(try Data(contentsOf: document) == localEdit)
    }
}
#endif
