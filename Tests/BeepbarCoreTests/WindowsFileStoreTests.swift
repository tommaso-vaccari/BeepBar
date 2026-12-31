#if os(Windows)
import Foundation
import FoundationNetworking
import Testing
import WinSDK
@testable import BeepbarCore

struct WindowsFileStoreTests {
    /// A listed file carries its dates: the course page shows them, and a sync that rejected a
    /// look-alike skips it while they stay the same (#482, #509).
    @Test func listedFilesHaveTheirDates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Course/notes.txt")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let entry = try #require(try await FileStore(root: root).regularFiles(under: RelativePath("Course")).first)
        #expect(entry.modified == 1_700_000_000_000_000_000)
        #expect(try #require(entry.changed) > 1_700_000_000_000_000_000)
    }

    /// #918: return hidden entries for sync, with the flag Home needs even below a hidden folder.
    @Test func listedFilesInheritHiddenAttributes() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let course = root.appendingPathComponent("Course")
        let folder = course.appendingPathComponent("Private")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let hidden = course.appendingPathComponent("desktop.ini")
        try Data([1]).write(to: hidden)
        try Data([2]).write(to: folder.appendingPathComponent("notes.txt"))
        try Data([3]).write(to: course.appendingPathComponent("visible.txt"))
        for url in [hidden, folder] {
            let path = try #require(url.withUnsafeFileSystemRepresentation {
                $0.flatMap { String(validatingCString: $0) }
            })
            let wide = Array(path.utf16) + [0]
            try #require(wide.withUnsafeBufferPointer { SetFileAttributesW($0.baseAddress, DWORD(FILE_ATTRIBUTE_HIDDEN)) })
        }
        let files = try await FileStore(root: root).regularFiles(under: RelativePath("Course"))
        let flags = Dictionary(uniqueKeysWithValues: files.map { ($0.path.value, $0.isHidden) })
        #expect(flags == ["Course/desktop.ini": true, "Course/Private/notes.txt": true, "Course/visible.txt": false])
    }

    /// Folder migration checks identity and keeps both directories when a target already exists.
    @Test func renamesOnlyTheRecordedWindowsCourseDirectory() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let store = try FileStore(root: root)
        let course = try await store.ensureTopLevelDirectory("Old")
        let occupied = try await store.ensureTopLevelDirectory("Occupied")
        let notes = Data("local notes".utf8)
        try notes.write(to: root.appendingPathComponent("Old").appendingPathComponent("notes.txt"))

        await #expect(throws: FileStoreError.invalidStage) {
            try await store.renameTopLevelDirectory(from: "Old", to: "New", expectedIdentity: occupied.identity)
        }
        await #expect(throws: FileStoreError.destinationExists) {
            try await store.renameTopLevelDirectory(from: "Old", to: "Occupied", expectedIdentity: course.identity)
        }
        #expect(try await store.topLevelDirectoryIdentity("Occupied") == occupied.identity)
        try await store.renameTopLevelDirectory(from: "Old", to: "New", expectedIdentity: course.identity)
        #expect(try await store.topLevelDirectoryState("Old") == .missing)
        #expect(try await store.topLevelDirectoryIdentity("New") == course.identity)
        #expect(try Data(contentsOf: root.appendingPathComponent("New").appendingPathComponent("notes.txt")) == notes)
    }

    /// NTFS distinguishes composed and decomposed names, while the shared migration key does not.
    @Test func detectsWindowsMigrationNormalizationCollisions() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let native = try #require(root.withUnsafeFileSystemRepresentation {
            $0.flatMap { String(validatingCString: $0) }
        })
        let decomposed = Array((native + "\\Cafe\u{0301}").utf16) + [0]
        try #require(decomposed.withUnsafeBufferPointer { CreateDirectoryW($0.baseAddress, nil) })
        defer { _ = decomposed.withUnsafeBufferPointer { RemoveDirectoryW($0.baseAddress) } }
        let composed = try RelativePath("Café/new.txt")
        let store = try FileStore(root: root)
        #expect(try await store.migrationDestinationIsOccupied(composed))
        // The root handle is pinned and listed again: a scan that resumed where the previous
        // one ended would see no names and miss the decomposed folder.
        #expect(try await store.migrationDestinationIsOccupied(composed))

        try fm.createDirectory(at: root.appendingPathComponent("Café"), withIntermediateDirectories: false)
        #expect(try await store.migrationDestinationIsOccupied(composed))
    }

    /// Migration treats a differently spelled parent as occupied even if the leaf is missing.
    @Test func detectsWindowsMigrationCaseCollisionsBeforeMoving() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let course = root.appendingPathComponent("Course")
        try fm.createDirectory(at: course, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data([1]).write(to: course.appendingPathComponent("file.txt"))

        let store = try FileStore(root: root)
        #expect(try await store.migrationDestinationIsOccupied(RelativePath("course/new.txt")))
        #expect(try await store.migrationDestinationIsOccupied(RelativePath("Course/FILE.txt")))
        #expect(try await store.migrationDestinationIsOccupied(RelativePath("Course/file.txt/child")))
        #expect(try await store.migrationDestinationIsOccupied(RelativePath("Course/new.txt")) == false)
        #expect(try await store.downloadDestinationIsOccupied(RelativePath("course/new.txt")) == false)
    }

    /// The chosen root itself may exceed Win32 MAX_PATH, not just its descendants.
    @Test func opensAnNTFSRootBeyondWin32MaxPath() async throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: parent) }
        let start = try #require(parent.withUnsafeFileSystemRepresentation {
            $0.flatMap { String(validatingCString: $0) }
        })
        var extended = #"\\?\"# + start.replacingOccurrences(of: "/", with: "\\")
        var root = parent
        var created: [[UInt16]] = []
        defer {
            for path in created.reversed() {
                _ = path.withUnsafeBufferPointer { RemoveDirectoryW($0.baseAddress) }
            }
        }
        for index in 0..<8 {
            let name = "folder-\(index)-" + String(repeating: "x", count: 36)
            extended += "\\" + name
            root.appendPathComponent(name)
            let path = Array(extended.utf16) + [0]
            try #require(path.withUnsafeBufferPointer { CreateDirectoryW($0.baseAddress, nil) })
            created.append(path)
        }

        try #require(root.path.utf16.count > 260)
        do {
            let store = try FileStore(root: root)
            #expect(try await store.topLevelDirectoryState("missing") == .missing)
        }
    }

    /// Recovery removes only unreferenced stage files and honours NTFS name casing.
    @Test func sweepsOnlyUnreferencedWindowsStages() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let store = try FileStore(root: root)
        try await store.sweepUnreferencedStages(referencedPaths: [])
        let kept = try await store.createStage()
        let stale = try await store.createStage()
        let staging = root.appendingPathComponent(".beepbar").appendingPathComponent("staging")
        let folder = staging.appendingPathComponent("folder.partial")
        let other = staging.appendingPathComponent("notes.partial")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data([1]).write(to: other)

        let reference = try RelativePath(internal: ".beepbar/staging/\(kept.name.lowercased())")
        try await store.sweepUnreferencedStages(referencedPaths: [reference])
        #expect(try await store.stagedArtifact(at: kept.relativePath) != nil)
        #expect(try await store.stagedArtifact(at: stale.relativePath) == nil)
        #expect(fm.fileExists(atPath: folder.path))
        #expect(try Data(contentsOf: other) == Data([1]))
    }

    /// A stage another program holds open is skipped instead of failing the whole sweep, which
    /// runs at the start of launch recovery. A directory with a stage-shaped name is never removed.
    @Test func sweepSkipsAStageHeldOpenAndStageShapedDirectories() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let store = try FileStore(root: root)
        let held = try await store.createStage()
        let stale = try await store.createStage()
        let staging = root.appendingPathComponent(".beepbar").appendingPathComponent("staging")
        // Directories are filtered out of the listing before the delete open; this guards that
        // filter, not the IS_DIRECTORY mapping, which only a concurrent replacement can reach.
        let folder = staging.appendingPathComponent("\(UUID().uuidString).partial")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)

        let heldPath = try #require(staging.appendingPathComponent(held.name).withUnsafeFileSystemRepresentation {
            $0.flatMap { String(validatingCString: $0) }
        })
        let wide = Array(heldPath.utf16) + [0]
        // No sharing at all: the sweep's delete open gets STATUS_SHARING_VIOLATION.
        let lock = wide.withUnsafeBufferPointer {
            CreateFileW($0.baseAddress, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        try #require(lock != INVALID_HANDLE_VALUE)
        var closed = false
        defer { if !closed { CloseHandle(lock) } }

        // Foundation's fileExists opens the file, which the exclusive lock refuses, so presence
        // is read from the directory entry's attributes instead.
        let heldExists = {
            wide.withUnsafeBufferPointer { GetFileAttributesW($0.baseAddress) } != DWORD.max
        }
        try await store.sweepUnreferencedStages(referencedPaths: [])
        #expect(try await store.stagedArtifact(at: stale.relativePath) == nil)
        #expect(heldExists())
        #expect(fm.fileExists(atPath: folder.path))

        CloseHandle(lock)
        closed = true
        try await store.sweepUnreferencedStages(referencedPaths: [])
        #expect(!heldExists())
        #expect(fm.fileExists(atPath: folder.path))
    }

    /// Explorer shows dot-folders, so the private folder is kept hidden, like UF_HIDDEN on macOS:
    /// when BeepBar creates it, and when it finds a visible one left by an earlier build.
    @Test(arguments: [false, true])
    func keepsTheBeepbarFolderHidden(existedVisible: Bool) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent(".beepbar")
        let path = try #require(folder.withUnsafeFileSystemRepresentation {
            $0.flatMap { String(validatingCString: $0) }
        })
        let wide = Array(path.utf16) + [0]
        let attributes = { wide.withUnsafeBufferPointer { GetFileAttributesW($0.baseAddress) } }
        if existedVisible {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try #require(attributes() & DWORD(FILE_ATTRIBUTE_HIDDEN) == 0)
        }

        let store = try FileStore(root: root)
        _ = try await store.createStage()
        try #require(attributes() != DWORD.max)
        #expect(attributes() & DWORD(FILE_ATTRIBUTE_HIDDEN) != 0)
    }

    /// A course folder rename moves the exact directory, flushes it, and never replaces an entry.
    @Test func renamesACourseFolderDurablyWithoutReplacement() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let old = root.appendingPathComponent("Old")
        try fm.createDirectory(at: old, withIntermediateDirectories: false)
        try Data([7]).write(to: old.appendingPathComponent("notes.txt"))
        let taken = root.appendingPathComponent("Taken")
        try fm.createDirectory(at: taken, withIntermediateDirectories: false)

        let store = try FileStore(root: root)
        let identity = try await store.topLevelDirectoryIdentity("Old")
        await #expect(throws: FileStoreError.destinationExists) {
            try await store.renameTopLevelDirectory(from: "Old", to: "Taken", expectedIdentity: identity)
        }
        try await store.renameTopLevelDirectory(from: "Old", to: "New", expectedIdentity: identity)
        #expect(try await store.topLevelDirectoryIdentity("New") == identity)
        #expect(try Data(contentsOf: root.appendingPathComponent("New/notes.txt")) == Data([7]))
        #expect(!fm.fileExists(atPath: old.path))
        #expect(fm.fileExists(atPath: taken.path))
    }

    /// The strict move refuses post-snapshot edits. The explicit preserving move keeps them.
    @Test func movesOnlyTheVerifiedWindowsFileWithoutReplacingItsDestination() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let source = try RelativePath("notes.txt")
        let occupied = try RelativePath("occupied.txt")
        let free = try RelativePath("Moved/notes.txt")
        let sourceURL = root.appendingPathComponent(source.value)
        let occupiedURL = root.appendingPathComponent(occupied.value)
        try Data("original".utf8).write(to: sourceURL)
        let other = Data("other local file".utf8)
        try other.write(to: occupiedURL)
        let store = try FileStore(root: root)
        guard case .present(let snapshot) = try await store.snapshotRegularFile(source) else {
            Issue.record("Expected a snapshot before editing the source")
            return
        }

        let edit = Data("local edit".utf8)
        try edit.write(to: sourceURL)
        await #expect(throws: FileStoreError.localChanged) {
            try await store.moveRegularFile(from: source, to: free, expected: snapshot)
        }
        await #expect(throws: FileStoreError.destinationExists) {
            try await store.moveRegularFilePreservingCurrentContents(from: source, to: occupied, expected: snapshot)
        }
        #expect(try Data(contentsOf: sourceURL) == edit)
        #expect(try Data(contentsOf: occupiedURL) == other)

        try await store.moveRegularFilePreservingCurrentContents(from: source, to: free, expected: snapshot)
        #expect(try await store.inspect(source) == .missing)
        let moved = root.appendingPathComponent("Moved").appendingPathComponent("notes.txt")
        #expect(try Data(contentsOf: moved) == edit)
    }

    /// If this volume generates DOS aliases, a short alias cannot adopt a different directory.
    @Test func rejectsAnAlternateShortDirectoryName() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let name = "Long Course Folder"
        let course = root.appendingPathComponent(name)
        try fm.createDirectory(at: course, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let nativePath = try #require(course.withUnsafeFileSystemRepresentation {
            $0.flatMap { String(validatingCString: $0) }
        })
        let wide = Array(nativePath.utf16) + [0]
        var buffer = [UInt16](repeating: 0, count: 32_768)
        let capacity = DWORD(buffer.count)
        let length = wide.withUnsafeBufferPointer { path in
            buffer.withUnsafeMutableBufferPointer {
                GetShortPathNameW(path.baseAddress, $0.baseAddress, capacity)
            }
        }
        let store = try FileStore(root: root)
        #expect(try await store.topLevelDirectoryState(name) == .directory)
        guard length > 0, length < capacity,
              let alias = String(decoding: buffer.prefix(Int(length)), as: UTF16.self).split(separator: "\\").last,
              alias.caseInsensitiveCompare(name) != .orderedSame else { return }
        #expect(try await store.migrationDestinationIsOccupied(RelativePath("\(alias)/new.txt")))
        // An alias occupies its name for downloads, and does not fail a batch presence query.
        #expect(try await store.destinationIsOccupied(RelativePath("\(alias)/new.txt")))
        #expect(try await store.existingRegularFiles([RelativePath("\(alias)/new.txt")]).isEmpty)
        await #expect(throws: FileStoreError.ioFailure) {
            _ = try await store.ensureTopLevelDirectory(String(alias))
        }
    }

    /// The created indicator and identity come from the same directory operation.
    @Test func ensuresCourseDirectoryWithoutReplacingAnExistingEntry() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let store = try FileStore(root: root)
        let first = try await store.ensureTopLevelDirectory("Course")
        let second = try await store.ensureTopLevelDirectory("COURSE")
        #expect(first.created)
        #expect(!second.created)
        #expect(first.identity == second.identity)

        let occupied = root.appendingPathComponent("file")
        try Data([1]).write(to: occupied)
        await #expect(throws: FileStoreError.ioFailure) {
            _ = try await store.ensureTopLevelDirectory("file")
        }
        #expect(try Data(contentsOf: occupied) == Data([1]))
    }

    /// Incoming conflict bytes can be recovered and copied without touching the user's file.
    @Test func preservesAndResolvesWindowsConflictArtifacts() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let local = root.appendingPathComponent("notes.txt")
        let edit = Data("local edit".utf8)
        try edit.write(to: local)
        let store = try FileStore(root: root)
        let stage = try await store.createStage()
        try await store.write(Data("remote update".utf8), to: stage)
        let artifact = try await store.finalize(stage)
        let incoming = try await store.preserveAsConflict(artifact, conflictID: UUID(), at: RelativePath("notes.txt"))
        let recovered = try #require(try await store.conflictArtifact(at: incoming))
        #expect(recovered.sha256 == artifact.sha256)
        #expect(recovered.size == artifact.size)
        await #expect(throws: FileStoreError.invalidStage) { try await store.discard(recovered) }
        await #expect(throws: FileStoreError.invalidStage) {
            _ = try await store.install(recovered, at: RelativePath("different.txt"), expectedLocal: .missing)
        }
        #expect(try await store.stagedArtifact(at: artifact.stagePath) == nil)

        await #expect(throws: FileStoreError.invalidStage) {
            _ = try await store.copyConflictArtifactToStage(at: incoming, expectedSHA256: "wrong")
        }
        let copy = try await store.copyConflictArtifactToStage(at: incoming, expectedSHA256: artifact.sha256)
        #expect(try await store.stagedArtifact(at: copy.stagePath) == copy)
        await #expect(throws: FileStoreError.localChanged) {
            try await store.discardConflictArtifact(at: incoming, expectedSHA256: "wrong")
        }
        #expect(try await store.conflictArtifact(at: incoming) == recovered)
        try await store.discardConflictArtifact(at: incoming, expectedSHA256: artifact.sha256)
        #expect(try await store.conflictArtifact(at: incoming) == nil)
        #expect(try Data(contentsOf: local) == edit)
    }

    /// A late local file remains intact and the pending stage remains available to the journal.
    @Test func exclusiveWindowsInstallPreservesAFileThatAppearsAtDestination() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let course = root.appendingPathComponent("Course")
        try fm.createDirectory(at: course, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let store = try FileStore(root: root)
        let stage = try await store.createStage()
        let incoming = Data("incoming".utf8)
        try await store.write(incoming, to: stage)
        let artifact = try await store.finalize(stage)

        let occupied = try RelativePath("Course/notes.txt")
        let occupiedURL = course.appendingPathComponent("notes.txt")
        let local = Data("local edit".utf8)
        try local.write(to: occupiedURL)
        #expect(try await store.install(artifact, at: occupied, expectedLocal: .missing) == .localChanged)
        #expect(try Data(contentsOf: occupiedURL) == local)
        #expect(try await store.stagedArtifact(at: artifact.stagePath) == artifact)

        let free = try RelativePath("Course/New/n")
        #expect(try await store.install(artifact, at: free, expectedLocal: .missing) == .installedNew)
        #expect(try await store.stagedArtifact(at: artifact.stagePath) == nil)
        let installed = course.appendingPathComponent("New").appendingPathComponent("n")
        #expect(try Data(contentsOf: installed) == incoming)
    }

    /// A bulk check keeps the tracked file and ignores a directory or an impossible descendant.
    @Test func findsExistingRegularFilesOnWindows() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let course = root.appendingPathComponent("Course")
        try fm.createDirectory(at: course, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data([1]).write(to: course.appendingPathComponent("notes.txt"))

        let store = try FileStore(root: root)
        let file = try RelativePath("Course/notes.txt")
        let queries = try [file, RelativePath("Course"), RelativePath("Course/notes.txt/child"),
                           RelativePath("Course/missing.txt"), RelativePath("Other/missing.txt")]
        #expect(try await store.existingRegularFiles(queries) == Set([file]))
    }

    /// Only missing names can be selected as destinations. A directory is occupied too.
    @Test func detectsOccupiedWindowsDestinations() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let course = root.appendingPathComponent("Course")
        try fm.createDirectory(at: course, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data([1]).write(to: course.appendingPathComponent("notes.txt"))

        let store = try FileStore(root: root)
        #expect(try await store.destinationIsOccupied(RelativePath("Course")))
        #expect(try await store.downloadDestinationIsOccupied(RelativePath("course/NOTES.txt")))
        #expect(try await !store.destinationIsOccupied(RelativePath("Course/missing.txt")))
        #expect(try await !store.destinationIsOccupied(RelativePath("Other/missing.txt")))
        await #expect(throws: FileStoreError.ioFailure) {
            _ = try await store.destinationIsOccupied(RelativePath("Course/notes.txt/child"))
        }
        let internalPath = try RelativePath(internal: ".beepbar/staging")
        await #expect(throws: FileStoreError.invalidStage) {
            _ = try await store.destinationIsOccupied(internalPath)
        }
    }

    /// The common downloader writes binary bytes and cleans a rejected transfer up on NTFS.
    @Test func streamedDownloadUsesAndCleansWindowsStage() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let store = try FileStore(root: root)
        let body = Data([13, 10, 26, 0])
        let file = RemoteFileCandidate(
            id: "file", courseID: 1, sectionID: 1, moduleID: 1, sectionName: "", moduleName: "",
            filename: "file.bin", remoteFilePath: "/", canonicalPluginPath: "/pluginfile.php/file",
            downloadURL: URL(string: "https://webeep.polimi.it/pluginfile.php/file"),
            size: 4, modifiedAt: nil, observedRevision: "1", isSupported: true
        )
        let downloader = RemoteDownloader(transport: FixtureHTTPTransport { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                             headerFields: ["Content-Length": "4"])!, body)
        })
        let artifact = try await downloader.download(file, token: "synthetic", access: .unrestricted, into: store)
        #expect(artifact.size == 4)
        #expect(artifact.sha256 == "dc4f42ea3ec96e3158465adae80a22413cd2c8160df7bcceaf2050c5dcb270b6")
        #expect(try await store.stagedArtifact(at: artifact.stagePath) == artifact)
        try await store.discard(artifact)

        let rejected = RemoteDownloader(transport: FixtureHTTPTransport { request in
            (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        })
        await #expect(throws: RemoteDownloadError.transport(404)) {
            _ = try await rejected.download(file, token: "synthetic", access: .unrestricted, into: store)
        }
        let staging = root.appendingPathComponent(".beepbar").appendingPathComponent("staging")
        #expect(try fm.contentsOfDirectory(atPath: staging.path).isEmpty)
    }

    /// Staged bytes are appended, flushed, reopened for recovery and discarded by identity.
    @Test func stagesAndRecoversWindowsDownloadBytes() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let store = try FileStore(root: root)
        let stage = try await store.createStage()
        try await store.write(Data("a".utf8), to: stage)
        try await store.write(Data("bc".utf8), to: stage)
        let finalized = try await store.finalize(stage)
        #expect(finalized.size == 3)
        #expect(finalized.sha256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(try await store.stagedArtifact(at: stage.relativePath) == finalized)
        try await store.discard(finalized)
        #expect(try await store.stagedArtifact(at: stage.relativePath) == nil)
    }

    /// Replacing a stage name cannot authorize writing or deleting a different file.
    @Test func rejectsStageNameReplacedAfterCreation() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let store = try FileStore(root: root)
        let stage = try await store.createStage()
        let original = stage.relativePath.components.reduce(root) { $0.appendingPathComponent($1) }
        let moved = root.appendingPathComponent("moved.partial")
        try fm.moveItem(at: original, to: moved)
        let replacement = Data("replacement".utf8)
        try replacement.write(to: original)

        await #expect(throws: FileStoreError.invalidStage) {
            try await store.write(Data([1]), to: stage)
        }
        await #expect(throws: FileStoreError.invalidStage) { try await store.discard(stage) }
        #expect(try Data(contentsOf: original) == replacement)
    }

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

            // Reported as a file in use (#255): recoverable, retried by the next sync.
            await #expect(throws: FileStoreError.fileInUse) {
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
            _ = withExtendedLifetime(directory) {
                #expect(throws: (any Error).self) { try fm.moveItem(at: root, to: moved) }
            }
        }
        try fm.moveItem(at: root, to: moved)
    }

    /// Identity queries reach the real adapter without touching existing contents.
    @Test func identityQueriesPreserveExistingContents() async throws {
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
        #expect(try fm.contentsOfDirectory(atPath: root.path) == ["edited.txt"])
        #expect(try Data(contentsOf: document) == localEdit)
    }
}

extension WindowsFileStoreTests {
    /// #364: the final absolute destination (including a collision number) must fit the
    /// Explorer/Recycle Bin limit. A 260-unit path refuses the entire plan, preserving layout.
    @Test(arguments: [259, 260], [false, true])
    func organizeValidatesFinalWindowsPathLength(_ length: Int, _ collision: Bool) async throws {
        let fm = FileManager.default
        let container = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: container, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: container) }
        let padding = 175 - container.path.utf16.count - 1
        try #require(padding > 0)
        let root = container.appendingPathComponent(String(repeating: "r", count: padding))
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try FileStore(root: root)
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: container.appendingPathComponent("state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
        let date = Date(timeIntervalSince1970: 1_759_752_000)
        let week = WeekLayout.weekStart(of: date)
        let prefix = "Course/" + WeekLayout.folderName(weekStart: week) + "/M/"
        let stemLength = length - root.standardizedFileURL.path.utf16.count - 1 - prefix.utf16.count - 4 - (collision ? 4 : 0)
        try #require(stemLength > 0)
        let filename = String(repeating: "a", count: stemLength) + ".pdf"
        let payload = try JSONSerialization.data(withJSONObject: [["id": 1, "name": "", "modules": [["id": 100, "name": "M", "modname": "folder", "contents": [["type": "file", "filename": filename, "filepath": "/", "filesize": 1, "timecreated": date.timeIntervalSince1970, "timemodified": 1, "fileurl": "https://webeep.polimi.it/webservice/pluginfile.php/1/file.pdf"]]]]]])
        let client = WeBeepAPIClient(policy: .production, transport: FixtureHTTPTransport { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, payload)
        })
        let contents = try await client.fetchContents(courseID: 1, token: "synthetic")
        let file = try #require(contents.sections.first?.modules.first?.files.first)
        let old = try LocalPathPolicy.destination(courseFolder: "Course", file: file)
        try fm.createDirectory(at: root.appendingPathComponent(old.value).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent(old.value))
        guard case .present(let snapshot) = try await store.snapshotRegularFile(old) else { Issue.record("missing source"); return }
        try await database.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: file.id, relativePath: old, sha256: snapshot.sha256, remoteRevision: file.observedRevision, courseID: 1, moduleID: 100))
        let organizer = CourseLayoutOrganizer(rootID: rootID, database: database, fileStore: store, gate: RootOperationGate(), apiClient: client)
        // A collision introduced after a valid preview must also be refused by apply, before
        // journaling, when its final numbered path is now 260 units.
        let earlierPreview: CourseLayoutPreview?
        if collision && length == 260 {
            earlierPreview = try await organizer.preview(courseID: 1, courseFolder: "Course", to: .week, contents: contents)
        } else { earlierPreview = nil }
        let preferred = try RelativePath(prefix + filename)
        if collision {
            // A tracked file not listed on Moodle keeps this name; the moving file gets (2).
            try await database.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: "occupant", relativePath: preferred, sha256: "other", remoteRevision: "1", courseID: 1, moduleID: 100))
        }
        let final: RelativePath
        if collision { final = try LocalPathPolicy.destinationByAddingSuffix(2, to: preferred) }
        else { final = preferred }
        #expect(root.standardizedFileURL.path.utf16.count + 1 + final.value.utf16.count == length)
        if length == 260 {
            await #expect(throws: LocalFileActionError.invalidName(.tooLong)) {
                _ = try await organizer.preview(courseID: 1, courseFolder: "Course", to: .week, contents: contents)
            }
            if let earlierPreview {
                await #expect(throws: LocalFileActionError.invalidName(.tooLong)) {
                    try await organizer.apply(earlierPreview, courseFolder: "Course", token: "synthetic")
                }
            }
            #expect(try await store.containsRegularFile(old))
            #expect(try await database.baseline(rootID: rootID, remoteID: file.id)?.relativePath == old)
            #expect(try await database.scope(rootID: rootID, courseID: 1)?.layout == .webeep)
            #expect(try await database.pendingLayoutMoves(rootID: rootID).isEmpty)
        } else {
            let preview = try await organizer.preview(courseID: 1, courseFolder: "Course", to: .week, contents: contents)
            #expect(preview.files.first?.newPath == final)
            try await organizer.apply(preview, courseFolder: "Course", token: "synthetic")
            #expect(try await store.containsRegularFile(final))
            #expect(try await database.scope(rootID: rootID, courseID: 1)?.layout == .week)
        }
    }
}

#endif
