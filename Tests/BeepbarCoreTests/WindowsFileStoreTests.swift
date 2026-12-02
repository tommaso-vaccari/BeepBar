#if os(Windows)
import Foundation
import Testing
import WinSDK
@testable import BeepbarCore

struct WindowsFileStoreTests {
    /// The public FileStore API hashes multiple chunks from the same file used for identity.
    @Test func snapshotsWindowsFilesAndHonorsCancellation() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let path = try RelativePath("notes.bin")
        try Data(count: 1_048_577).write(to: root.appendingPathComponent(path.value))
        let store = try FileStore(root: root)
        let digest = "2cb74edba754a81d121c9db6833704a8e7d417e5b13d1a19f4a52f007d644264"
        let identity = try #require(try await store.regularFileIdentity(path))
        let expected = FileSnapshotState.present(
            FileSnapshot(device: identity.device, inode: identity.inode, sha256: digest)
        )

        #expect(try await store.inspect(path) == .present(sha256: digest))
        #expect(try await store.snapshotRegularFile(path) == expected)
        #expect(try await store.snapshotRegularFile(RelativePath("missing.bin")) == .missing)

        let interrupted = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.snapshotRegularFile(path)
        }
        await #expect(throws: CancellationError.self) { _ = try await interrupted.value }

        let recovery = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.snapshotRegularFile(path, checksCancellation: false)
        }
        #expect(try await recovery.value == expected)
    }

    /// Even a writer that permits other readers must be excluded from a consistent snapshot.
    @Test func snapshotRefusesAnExistingWritableHandle() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let name = "edited.txt"
        let file = root.appendingPathComponent(name)
        try Data([1]).write(to: file)
        let path = try RelativePath(name)
        let store = try FileStore(root: root)

        do {
            let nativePath = try #require(file.withUnsafeFileSystemRepresentation {
                $0.flatMap { String(validatingCString: $0) }
            })
            let wide = Array(nativePath.utf16) + [0]
            let writer = try #require(wide.withUnsafeBufferPointer {
                CreateFileW($0.baseAddress, DWORD(GENERIC_WRITE),
                            DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                            nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            })
            try #require(Int(bitPattern: writer) != -1)
            defer { _ = CloseHandle(writer) }

            await #expect(throws: FileStoreError.ioFailure) {
                _ = try await store.snapshotRegularFile(path)
            }
        }

        let result = try await store.snapshotRegularFile(path)
        #expect(result != .missing)
    }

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
