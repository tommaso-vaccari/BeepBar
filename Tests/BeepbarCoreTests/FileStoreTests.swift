#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
@testable import BeepbarCore

struct FileStoreTests {
    /// Staging, hashing (`finalize`) and the conflict-restore copy preserve bytes and SHA-256 around
    /// the 1 MiB read buffer boundary (#251). Guards against a chunk being mis-sized or re-written.
    @Test(arguments: [0, 73, 1 << 20, 2 << 20, (1 << 20) + 37])
    func stagedAndConflictCopiedFilesKeepBytesAndDigest(_ size: Int) async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 * 31 + $0 / 257) })
        let store = try FileStore(root: root)
        let expected = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let handle = try await store.createStage()
        try await store.write(bytes, to: handle)
        let imported = try await store.finalize(handle)
        #expect(imported.sha256 == expected)
        #expect(imported.size == Int64(size))
        #expect(try Data(contentsOf: root.appending(path: imported.stagePath.value)) == bytes)
        let conflict = try await store.preserveAsConflict(imported, conflictID: UUID(), at: RelativePath("course/file"))
        let copy = try await store.copyConflictArtifactToStage(at: conflict, expectedSHA256: expected)
        #expect(copy.sha256 == expected)
        #expect(copy.size == Int64(size))
        #expect(try Data(contentsOf: root.appending(path: copy.stagePath.value)) == bytes)
        #expect(try Data(contentsOf: root.appending(path: conflict.value)) == bytes)
    }

    @Test(.disabled(if: onWindows, "the store holds its root there: nobody can replace it"))
    func trashRefusesAReplacedRootWithoutTouchingEitherFile() async throws {
        let container = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: container) }
        let root = container.appending(path: "Sync")
        let moved = container.appending(path: "Moved")
        let destination = container.appending(path: "SyntheticTrash.txt")
        try FileManager.default.createDirectory(at: root.appending(path: "Course"), withIntermediateDirectories: true)
        try Data("original".utf8).write(to: root.appending(path: "Course/file.txt"))
        let store = try FileStore(root: root) { try FileManager.default.moveItem(at: $0, to: destination) }
        let path = try RelativePath("Course/file.txt")
        guard case .present(let snapshot) = try await store.snapshotRegularFile(path) else { Issue.record("missing fixture"); return }
        try FileManager.default.moveItem(at: root, to: moved)
        try FileManager.default.createDirectory(at: root.appending(path: "Course"), withIntermediateDirectories: true)
        try Data("unrelated".utf8).write(to: root.appending(path: path.value))
        await #expect(throws: FileStoreError.self) { try await store.trashRegularFile(path, expected: snapshot) }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try Data(contentsOf: moved.appending(path: path.value)) == Data("original".utf8))
        #expect(try Data(contentsOf: root.appending(path: path.value)) == Data("unrelated".utf8))
    }

    @Test(.disabled(if: onWindows, "there the file goes to the bin from its own place: see WindowsReplacementTrashTests"),
          arguments: ["success", "failure", "edit", "replace-parent", "replace-root"])
    func trashStagesOnlyThePinnedFileAndPreservesConcurrentChanges(_ mode: String) async throws {
        let container = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: container) }
        let root = container.appending(path: "Sync")
        let source = root.appending(path: "Course/file.txt")
        let destination = container.appending(path: "SyntheticTrash.txt")
        let stageRecord = container.appending(path: "stage-path")
        let replacement = container.appending(path: "Replacement")
        let moved = container.appending(path: "Moved")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: source)
        try Data("unrelated".utf8).write(to: replacement.appending(path: "file.txt"))
        let store = try FileStore(root: root) { staged in
            try Data(staged.deletingLastPathComponent().path.utf8).write(to: stageRecord)
            if mode == "failure" { throw FileStoreError.ioFailure }
            if mode == "edit" { try Data("local edit".utf8).write(to: source) }
            if mode == "replace-parent" {
                try FileManager.default.moveItem(at: source.deletingLastPathComponent(), to: moved)
                try FileManager.default.createSymbolicLink(at: source.deletingLastPathComponent(), withDestinationURL: replacement)
            }
            if mode == "replace-root" {
                try FileManager.default.moveItem(at: root, to: moved)
                try FileManager.default.createDirectory(at: root.appending(path: "Course"), withIntermediateDirectories: true)
                try Data("unrelated".utf8).write(to: source)
            }
            try FileManager.default.moveItem(at: staged, to: destination)
        }
        let path = try RelativePath("Course/file.txt")
        guard case .present(let snapshot) = try await store.snapshotRegularFile(path) else { Issue.record("missing fixture"); return }
        if mode == "failure" || mode == "edit" {
            await #expect(throws: FileStoreError.self) { try await store.trashRegularFile(path, expected: snapshot) }
            #expect(try Data(contentsOf: source) == Data((mode == "edit" ? "local edit" : "original").utf8))
        } else {
            try await store.trashRegularFile(path, expected: snapshot)
            #expect(try Data(contentsOf: destination) == Data("original".utf8))
            if mode == "replace-parent" {
                #expect(!FileManager.default.fileExists(atPath: moved.appending(path: "file.txt").path))
            } else if mode == "replace-root" {
                #expect(!FileManager.default.fileExists(atPath: moved.appending(path: path.value).path))
                #expect(try Data(contentsOf: source) == Data("unrelated".utf8))
            } else {
                #expect(!FileManager.default.fileExists(atPath: source.path))
            }
        }
        #expect(try Data(contentsOf: replacement.appending(path: "file.txt")) == Data("unrelated".utf8))
        let stagedDirectory = try String(contentsOf: stageRecord, encoding: .utf8)
        #expect(!FileManager.default.fileExists(atPath: stagedDirectory))
    }

    /// macOS only: the hidden flag is Finder metadata; the Linux shim sets nothing (see LinuxCompat.swift).
    #if canImport(Darwin)
    @Test func hidesInternalBookkeepingDirectoryFromFinder() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FileStore(root: root)
        _ = try await store.createStage()

        var info = stat()
        let path = root.appending(path: ".beepbar").path
        #expect(stat(path, &info) == 0)
        #expect(info.st_flags & UInt32(UF_HIDDEN) != 0)
    }
    #endif

    @Test func installsOnlyWhenDestinationIsStillMissing() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FileStore(root: root)
        let path = try RelativePath("Course/notes.txt")
        let stage = try await store.createStage()
        try await store.write(Data("remote".utf8), to: stage)
        let artifact = try await store.finalize(stage)

        #expect(try await store.install(artifact, at: path, expectedLocal: .missing) == .installedNew)
        #expect(try String(contentsOf: root.appending(path: path.value), encoding: .utf8) == "remote")
    }

    @Test func preservesConcurrentLocalReplacement() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appending(path: "Course/notes.txt")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("base".utf8).write(to: destination)
        let store = try FileStore(root: root)
        let path = try RelativePath("Course/notes.txt")
        let stage = try await store.createStage()
        try await store.write(Data("remote".utf8), to: stage)
        let artifact = try await store.finalize(stage)
        try Data("local".utf8).write(to: destination)

        #expect(try await store.install(artifact, at: path, expectedLocal: .present(sha256: SHA256Digest.hash("base"))) == .localChanged)
        #expect(try String(contentsOf: destination, encoding: .utf8) == "local")
    }

    @Test func rejectsAnExistingFileWhenTheExpectedLocalStateIsMissing() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appending(path: "Course/notes.txt")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("local".utf8).write(to: destination)
        let store = try FileStore(root: root)
        let stage = try await store.createStage()
        try await store.write(Data("remote".utf8), to: stage)
        let artifact = try await store.finalize(stage)

        #expect(try await store.install(artifact, at: RelativePath("Course/notes.txt"), expectedLocal: .missing) == .localChanged)
        #expect(try String(contentsOf: destination, encoding: .utf8) == "local")
    }

    @Test func detectsRegularFilesWithoutReadingTheirContents() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FileStore(root: root)
        let path = try RelativePath("Course/material.txt")
        #expect(try await store.containsRegularFile(path) == false)

        let destination = root.appending(path: path.value)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("local".utf8).write(to: destination)
        #expect(try await store.containsRegularFile(path))
    }

    @Test func bulkExistenceCheckTreatsNonRegularEntriesAsAbsentWithoutHashing() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FileStore(root: root)
        let regular = try RelativePath("Course/material.txt")
        let directory = try RelativePath("Course/folder.txt")
        let symlink = try RelativePath("Course/link.txt")
        let missing = try RelativePath("Course/missing.txt")
        let underFile = try RelativePath("Course/material.txt/nested.txt")
        let underSymlink = try RelativePath("Course/link.txt/nested.txt")
        try FileManager.default.createDirectory(at: root.appending(path: "Course"), withIntermediateDirectories: true)
        try Data("local".utf8).write(to: root.appending(path: regular.value))
        try FileManager.default.createDirectory(at: root.appending(path: directory.value), withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: root.appending(path: symlink.value), withDestinationURL: root.appending(path: regular.value))

        let existing = try await store.existingRegularFiles([regular, directory, symlink, missing, underFile, underSymlink])

        #expect(existing == [regular])
        #expect(await store.hashCount == 0)
    }

    @Test func refusesTopLevelNamesInTheReservedNamespaceRegardlessOfCase() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try FileStore(root: root)
        for name in [".BEEPBAR", ".Beepbar", ".BEEPBAR-backup"] {
            await #expect(throws: FileStoreError.invalidStage) { _ = try await store.ensureTopLevelDirectory(name) }
            await #expect(throws: FileStoreError.invalidStage) { _ = try await store.topLevelDirectoryIdentity(name) }
            await #expect(throws: FileStoreError.invalidStage) { _ = try await store.topLevelDirectoryState(name) }
        }
        _ = try await store.ensureTopLevelDirectory("Corso")
        await #expect(throws: FileStoreError.invalidStage) { try await store.renameTopLevelDirectory(from: "Corso", to: ".BEEPBAR") }
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: ".BEEPBAR").path))
    }

    #if !os(Windows) // there the match reads the folder itself: see WindowsFileStoreTests
    @Test func migrationPathEntryMatchingBlocksCaseAndUnicodeAliases() {
        #expect(FileStore.migrationDirectoryEntryMatch("Lectures", entries: ["LECTURES"]) == .differentSpelling)
        #expect(FileStore.migrationDirectoryEntryMatch("é", entries: ["e\u{301}"]) == .differentSpelling)
        #expect(FileStore.migrationDirectoryEntryMatch("Lectures", entries: ["Lectures", "LECTURES"]) == .ambiguous)
        #expect(FileStore.migrationDirectoryEntryMatch("Lectures", entries: ["Other"]) == .missing)
    }
    #endif

    @Test func migrationDestinationTreatsSymlinkParentAsOccupied() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let actualParent = root.appending(path: "Actual")
        try FileManager.default.createDirectory(at: actualParent, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "Course"), withDestinationURL: actualParent)
        let store = try FileStore(root: root)

        #expect(try await store.migrationDestinationIsOccupied(RelativePath("Course/Custom/file.pdf")))
    }

    @Test func repeatedMigrationDestinationChecksStillSeeOccupiedEntries() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let occupied = root.appending(path: "Course/Custom/file.pdf")
        try FileManager.default.createDirectory(at: occupied.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("local".utf8).write(to: occupied)
        let store = try FileStore(root: root)

        #expect(!(try await store.migrationDestinationIsOccupied(RelativePath("Missing/file.pdf"))))
        #expect(try await store.migrationDestinationIsOccupied(RelativePath("Course/Custom/file.pdf")))
        #expect(try await store.migrationDestinationIsOccupied(RelativePath("Course/Custom/file.pdf")))
    }

    @Test func moveLeavesAnInPlaceEditAtItsOriginalLocation() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "Course/Old/file.txt")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("original".utf8).write(to: source)
        let store = try FileStore(root: root)
        let old = try RelativePath("Course/Old/file.txt")
        let new = try RelativePath("Course/New/file.txt")
        guard case .present(let snapshot) = try await store.snapshotRegularFile(old) else { Issue.record("Missing source"); return }

        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("edited".utf8))
        try handle.close()

        await #expect(throws: FileStoreError.localChanged) {
            try await store.moveRegularFile(from: old, to: new, expected: snapshot)
        }
        #expect(try String(contentsOf: source, encoding: .utf8) == "edited")
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: new.value).path))
    }

    @Test func swapLeavesBothInPlaceEditsAtTheirOriginalLocations() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let firstURL = root.appending(path: "Course/First.txt")
        let secondURL = root.appending(path: "Course/Second.txt")
        try FileManager.default.createDirectory(at: firstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("first".utf8).write(to: firstURL)
        try Data("second".utf8).write(to: secondURL)
        let store = try FileStore(root: root)
        let first = try RelativePath("Course/First.txt")
        let second = try RelativePath("Course/Second.txt")
        guard case .present(let firstSnapshot) = try await store.snapshotRegularFile(first),
              case .present(let secondSnapshot) = try await store.snapshotRegularFile(second) else { Issue.record("Missing source"); return }

        let handle = try FileHandle(forWritingTo: secondURL)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("edited".utf8))
        try handle.close()

        await #expect(throws: onWindows ? FileStoreError.unsupported : .localChanged) {
            try await store.swapRegularFiles(first, expected: firstSnapshot, with: second, expected: secondSnapshot)
        }
        #expect(try String(contentsOf: firstURL, encoding: .utf8) == "first")
        #expect(try String(contentsOf: secondURL, encoding: .utf8) == "edited")
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}

private enum SHA256Digest {
    static func hash(_ value: String) -> String {
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
