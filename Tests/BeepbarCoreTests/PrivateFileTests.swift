import Foundation
import Testing
#if os(Windows)
import CWinFilesystem
#endif
@testable import BeepbarCore

/// `PrivateFile` (#255): private from creation, exclusive, atomic, on every platform. Each test
/// names the failure it guards against: a token readable by other users, a planted link followed,
/// a half-written file left at the real name.
struct PrivateFileTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("private-file-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The new contents replace the old in one rename, and no temporary file stays behind.
    @Test func replacesTheWholeFileAndLeavesNoTemporary() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("credential.token")
        try Data("old".utf8).write(to: destination)

        try PrivateFile.replace(destination, with: Data("new token".utf8), temporaryName: ".credential-1.tmp")
        #expect(try String(contentsOf: destination, encoding: .utf8) == "new token")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["credential.token"])
        try expectPrivate(destination)
    }

    /// A name that already exists is never opened: the existing file keeps its bytes.
    @Test func neverOpensAnExistingName() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let existing = folder.appendingPathComponent(".credential-1.tmp")
        try Data("someone else's".utf8).write(to: existing)

        #expect(throws: (any Error).self) { try PrivateFile.createEmpty(at: existing) }
        #expect(throws: (any Error).self) {
            try PrivateFile.replace(folder.appendingPathComponent("credential.token"), with: Data("t".utf8), temporaryName: ".credential-1.tmp")
        }
        #expect(try String(contentsOf: existing, encoding: .utf8) == "someone else's")
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("credential.token").path))
    }

    /// A rename that fails (a folder sits at the destination) leaves no temporary file behind
    /// and does not touch what is there.
    @Test func failedReplacementRemovesItsTemporary() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("credential.token")
        try FileManager.default.createDirectory(at: destination.appendingPathComponent("inner"), withIntermediateDirectories: true)

        #expect(throws: (any Error).self) {
            try PrivateFile.replace(destination, with: Data("t".utf8), temporaryName: ".credential-1.tmp")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["credential.token"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["inner"])
    }

    /// A new folder and an empty file are private from the moment they exist.
    @Test func createsPrivateFoldersAndFiles() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let nested = folder.appendingPathComponent("Beepbar").appendingPathComponent("Recordings")
        try PrivateFile.ensureDirectory(nested)
        try PrivateFile.ensureDirectory(nested)
        let file = nested.appendingPathComponent("session.tmp")
        try PrivateFile.createEmpty(at: file)

        #expect(try Data(contentsOf: file).isEmpty)
        try expectPrivate(nested)
        try expectPrivate(file)
    }

#if !os(Windows)
    /// A symbolic link planted at the temporary name is refused, not followed (`O_EXCL` alone
    /// already refuses it; `O_NOFOLLOW` is defence in depth).
    @Test func refusesASymbolicLinkAtTheName() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("target")
        let link = folder.appendingPathComponent("link.tmp")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        #expect(throws: (any Error).self) { try PrivateFile.createEmpty(at: link) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }
#endif

#if os(Windows)
    /// Windows has no app sandbox around these files: the saved course list must be written
    /// (it used to throw there) and read back, privately.
    @Test func savesTheCourseListOnWindows() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let support = folder.appendingPathComponent("Beepbar")
        let store = CourseListSnapshotStore(directory: { support })
        let identity = CourseListSnapshot.Identity(siteID: "polimi", rootID: Foundation.UUID(), token: "token")
        let courses = [RemoteCourseSummary(id: 1, shortName: "C1", displayName: "Course 1", isVisible: true, startDate: nil, endDate: nil)]

        #expect(try await store.save(courses, identity: identity))
        guard case .restored(let snapshot) = await store.load(expecting: identity) else {
            Issue.record("The saved list was not restored")
            return
        }
        #expect(snapshot.courses.map(\.id) == [1])
        try expectPrivate(support)
        try expectPrivate(support.appendingPathComponent(CourseListSnapshotStore.fileName))
    }
#endif

    private func expectPrivate(_ url: URL) throws {
#if os(Windows)
        let native = try #require(url.withUnsafeFileSystemRepresentation { $0.flatMap { String(validatingCString: $0) } })
        let wide = Array(native.utf16) + [0]
        #expect(wide.withUnsafeBufferPointer { beepbar_private_is_user_only($0.baseAddress) } == 1, "\(url.lastPathComponent) is not user-only")
#else
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        let expected = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? 0o700 : 0o600
        #expect(mode & 0o777 == expected, "\(url.lastPathComponent) has mode \(String(mode, radix: 8))")
#endif
    }
}
