#if os(Windows)
import Crypto
import Foundation
import Testing
import WinSDK
@testable import BeepbarCore

/// Proves the Windows replacement, Recycle Bin, locked-file and empty-folder primitives (#255)
/// on real NTFS. Each test names the guarantee it guards; none touches the user's Recycle Bin
/// except `recyclesIntoTheWindowsRecycleBin`, which removes its own item afterwards.
struct WindowsReplacementTrashTests {
    // MARK: Replacing a tracked file

    /// The update lands at the path, the replaced copy waits in staging until the caller
    /// commits, and discarding it removes exactly that copy.
    @Test func replacesAnUnchangedFileAndKeepsItsCopyUntilDiscarded() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/notes.txt")
        try fixture.write("synced", at: path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)

        let result = try await store.install(artifact, at: path, expectedLocal: .present(sha256: digest("synced")))
        guard case .installedReplacing(let rollback) = result else {
            Issue.record("Expected a replacement, got \(result)")
            return
        }
        #expect(try fixture.read(path) == "update")
        #expect(try await store.stagedArtifact(at: artifact.stagePath) == nil)
        #expect(rollback.relativePath == (try WindowsNTFSRoot.displacedPath(for: artifact.stagePath)))
        #expect(try fixture.read(rollback.relativePath) == "synced")

        try await store.discard(rollback)
        #expect(!fixture.exists(rollback.relativePath))
        #expect(try fixture.read(path) == "update")
    }

    /// An edit made after the planner's inspection is never replaced: the result is a
    /// conflict and the download is still in staging for `preserveAsConflict`.
    @Test func refusesToReplaceAnEditedFile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/notes.txt")
        try fixture.write("edited by the user", at: path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)

        #expect(try await store.install(artifact, at: path, expectedLocal: .present(sha256: digest("synced"))) == .localChanged)
        #expect(try fixture.read(path) == "edited by the user")
        #expect(try await store.stagedArtifact(at: artifact.stagePath) == artifact)
        #expect(!fixture.exists(try WindowsNTFSRoot.displacedPath(for: artifact.stagePath)))
    }

    /// A file deleted since inspection is not recreated by a replacement either.
    @Test func replacementOfAMissingFileIsALocalChange() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let path = try RelativePath("Course/gone.txt")

        #expect(try await store.install(artifact, at: path, expectedLocal: .present(sha256: digest("synced"))) == .localChanged)
        #expect(!fixture.exists(path))
        #expect(try await store.stagedArtifact(at: artifact.stagePath) == artifact)
    }

    /// A file open for writing in another program (Office keeps documents this way) is
    /// reported as in use before anything moves: both copies stay exactly where they were.
    @Test func lockedFileIsReportedInUseAndNothingMoves() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/report.docx")
        try fixture.write("synced", at: path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)

        do {
            let writer = try fixture.openForWriting(path)
            defer { _ = CloseHandle(writer) }
            await #expect(throws: FileStoreError.fileInUse) {
                _ = try await store.install(artifact, at: path, expectedLocal: .present(sha256: digest("synced")))
            }
            await #expect(throws: FileStoreError.fileInUse) { _ = try await store.inspect(path) }
        }
        #expect(try fixture.read(path) == "synced")
        #expect(try await store.stagedArtifact(at: artifact.stagePath) == artifact)
        #expect(!fixture.exists(try WindowsNTFSRoot.displacedPath(for: artifact.stagePath)))
        #expect(try await store.inspect(path) == .present(sha256: digest("synced")))
    }

    /// The displaced copy is deleted only while it still has the verified bytes.
    @Test func discardKeepsADisplacedCopyThatChanged() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("notes.txt")
        try fixture.write("synced", at: path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        guard case .installedReplacing(let rollback) = try await store.install(artifact, at: path, expectedLocal: .present(sha256: digest("synced"))) else {
            Issue.record("Expected a replacement")
            return
        }
        try Data("changed".utf8).write(to: fixture.url(rollback.relativePath))
        await #expect(throws: FileStoreError.localChanged) { try await store.discard(rollback) }
        #expect(try fixture.read(rollback.relativePath) == "changed")
    }

    // MARK: Crash recovery

    /// A crash between the two renames leaves the user's copy in staging and its path empty.
    /// Recovery puts it back, then completes the journaled update as after any crash before
    /// installing; a stage that is still referenced keeps its displaced copy through the sweep.
    @Test func recoveryCompletesAReplacementInterruptedBetweenItsRenames() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/notes.txt")
        try fixture.write("synced", at: path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)
        try await database.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: "file", relativePath: path, sha256: digest("synced"), remoteRevision: "1"))
        let operation = PendingOperation(rootID: rootID, remoteID: "file", destination: path, stagePath: artifact.stagePath, expectedLocal: .present(sha256: digest("synced")), remoteSHA256: artifact.sha256, remoteRevision: "2")
        try await database.beginOperation(operation)
        // The state step 1 leaves: destination renamed to the displaced name, stage untouched.
        try FileManager.default.moveItem(at: fixture.url(path), to: fixture.url(try WindowsNTFSRoot.displacedPath(for: artifact.stagePath)))

        let report = try await RecoveryCoordinator(rootID: rootID, database: database, fileStore: store).recover()
        #expect(report.recovered == [operation.id])
        #expect(try fixture.read(path) == "update")
        #expect(try await database.pendingOperations(rootID: rootID).isEmpty)
        #expect(!fixture.exists(try WindowsNTFSRoot.displacedPath(for: artifact.stagePath)))
    }

    /// A crash after the second rename: the update is installed. Recovery commits it and never
    /// puts the old copy back over it; the sweep after the operations loop removes the copy (#514).
    @Test func recoveryCommitsAReplacementThatFinishedAndSweepsItsCopy() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/notes.txt")
        try fixture.write("synced", at: path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)
        let operation = PendingOperation(rootID: rootID, remoteID: "file", destination: path, stagePath: artifact.stagePath, expectedLocal: .present(sha256: digest("synced")), remoteSHA256: artifact.sha256, remoteRevision: "2")
        try await database.beginOperation(operation)
        guard case .installedReplacing(let rollback) = try await store.install(artifact, at: path, expectedLocal: operation.expectedLocal) else {
            Issue.record("Expected a replacement")
            return
        }

        let report = try await RecoveryCoordinator(rootID: rootID, database: database, fileStore: store).recover()
        #expect(report.recovered == [operation.id])
        #expect(try fixture.read(path) == "update")
        #expect(try await database.baseline(rootID: rootID, remoteID: "file")?.sha256 == digest("update"))
        #expect(!fixture.exists(rollback.relativePath))
    }

    @Test(arguments: [false, true]) func recoveryLeavesTheDestinationAloneAfterCommit(replacedWithDirectory: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/notes.txt")
        try fixture.write("synced", at: path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)
        let operation = PendingOperation(rootID: rootID, remoteID: "file", destination: path, stagePath: artifact.stagePath, expectedLocal: .present(sha256: digest("synced")), remoteSHA256: artifact.sha256, remoteRevision: "2")
        try await database.beginOperation(operation)
        guard case .installedReplacing = try await store.install(artifact, at: path, expectedLocal: operation.expectedLocal) else {
            Issue.record("Expected a replacement")
            return
        }
        try await database.markCommitted(id: operation.id, baseline: Baseline(remoteID: "file", relativePath: path, sha256: artifact.sha256, remoteRevision: "2"))
        try FileManager.default.removeItem(at: fixture.url(path))
        if replacedWithDirectory {
            try FileManager.default.createDirectory(at: fixture.url(path), withIntermediateDirectories: false)
        }

        let report = try await RecoveryCoordinator(rootID: rootID, database: database, fileStore: store).recover()

        #expect(report.recovered == [operation.id])
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: fixture.url(path).path, isDirectory: &isDirectory) == replacedWithDirectory)
        #expect(isDirectory.boolValue == replacedWithDirectory)
        #expect(try await database.baseline(rootID: rootID, remoteID: "file")?.sha256 == artifact.sha256)
    }

    @Test func recoveryRestoresTheLocalCopyBeforeReadingALockedStage() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/notes.txt")
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let displaced = try WindowsNTFSRoot.displacedPath(for: artifact.stagePath)
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)
        let operation = PendingOperation(rootID: rootID, remoteID: "file", destination: path, stagePath: artifact.stagePath, expectedLocal: .present(sha256: digest("annotated")), remoteSHA256: artifact.sha256, remoteRevision: "2")
        try await database.beginOperation(operation)
        try fixture.write("annotated", at: displaced)
        let writer = try fixture.openForWriting(artifact.stagePath)
        defer { _ = CloseHandle(writer) }

        let report = try await RecoveryCoordinator(rootID: rootID, database: database, fileStore: store).recover()

        #expect(report.unresolved == [operation.id])
        #expect(try fixture.read(path) == "annotated")
        #expect(!fixture.exists(displaced))
    }

    @Test func recoveryRetainsTheDisplacedCopyWhileTheDestinationIsOccupied() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/notes.txt")
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let displaced = try WindowsNTFSRoot.displacedPath(for: artifact.stagePath)
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)
        let operation = PendingOperation(rootID: rootID, remoteID: "file", destination: path, stagePath: artifact.stagePath, expectedLocal: .present(sha256: digest("annotated")), remoteSHA256: artifact.sha256, remoteRevision: "2")
        try await database.beginOperation(operation)
        try fixture.write("annotated", at: displaced)
        try fixture.write("another file", at: path)

        let recovery = RecoveryCoordinator(rootID: rootID, database: database, fileStore: store)
        for _ in 0..<2 {
            let report = try await recovery.recover()
            #expect(report.unresolved == [operation.id])
            #expect(try fixture.read(path) == "another file")
            #expect(try fixture.read(displaced) == "annotated")
        }
    }

    @Test func destinationTakenDuringReplacementKeepsBothLocalCopies() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/notes.txt")
        try fixture.write("annotated", at: path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let ntfs = try WindowsNTFSRoot(fixture.root)

        #expect(throws: FileStoreError.mutationNotDurable) {
            try ntfs.installReplacing(artifact, at: path, expectedSHA256: digest("annotated")) {
                try fixture.write("another file", at: path)
            }
        }

        #expect(try fixture.read(path) == "another file")
        #expect(try fixture.read(WindowsNTFSRoot.displacedPath(for: artifact.stagePath)) == "annotated")
        #expect(try await store.stagedArtifact(at: artifact.stagePath) == artifact)
    }

    /// "In use" tells the caller that nothing changed, and the journal row goes. When the old copy
    /// could not be put back it must be another error: without the row the sweep deletes that copy.
    @Test func inUseIsNotReportedWhileTheOldCopyIsAside() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/notes.txt")
        try fixture.write("synced", at: path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let ntfs = try WindowsNTFSRoot(fixture.root)

        #expect(throws: FileStoreError.mutationNotDurable) {
            try ntfs.installReplacing(artifact, at: path, expectedSHA256: digest("synced")) {
                try fixture.write("another file", at: path)
                throw FileStoreError.fileInUse
            }
        }
        #expect(try fixture.read(WindowsNTFSRoot.displacedPath(for: artifact.stagePath)) == "synced")

        try FileManager.default.removeItem(at: fixture.url(path))
        try FileManager.default.moveItem(at: fixture.url(WindowsNTFSRoot.displacedPath(for: artifact.stagePath)), to: fixture.url(path))
        #expect(throws: FileStoreError.fileInUse) {
            try ntfs.installReplacing(artifact, at: path, expectedSHA256: digest("synced")) { throw FileStoreError.fileInUse }
        }
        #expect(try fixture.read(path) == "synced")
    }

    /// The second rename fails and the stage is discarded (a failed rollback, then the engine
    /// drops the download), and a foreign file holds the name. Recovery finishes the row without
    /// a new baseline, the foreign file is untouched and no row stays unresolved (#512).
    @Test func foreignFileAfterAFailedRollbackIsKeptAndTheRowFinishes() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/notes.txt")
        try fixture.write("synced", at: path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)
        try await database.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: "file", relativePath: path, sha256: digest("synced"), remoteRevision: "1"))
        let operation = PendingOperation(rootID: rootID, remoteID: "file", destination: path, stagePath: artifact.stagePath, expectedLocal: .present(sha256: digest("synced")), remoteSHA256: artifact.sha256, remoteRevision: "2")
        try await database.beginOperation(operation)
        let ntfs = try WindowsNTFSRoot(fixture.root)
        #expect(throws: FileStoreError.mutationNotDurable) {
            try ntfs.installReplacing(artifact, at: path, expectedSHA256: digest("synced")) {
                try fixture.write("foreign file", at: path)
            }
        }
        try await store.discard(artifact)

        let report = try await RecoveryCoordinator(rootID: rootID, database: database, fileStore: store).recover()

        #expect(report.unresolved.isEmpty && report.recovered == [operation.id])
        #expect(try fixture.read(path) == "foreign file")
        #expect(try await database.baseline(rootID: rootID, remoteID: "file")?.sha256 == digest("synced"))
        #expect(try await database.pendingOperations(rootID: rootID).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.url(try RelativePath(internal: ".beepbar/staging")).path).isEmpty)
    }

    /// A folder takes the name after the swap: nothing can be adopted or restored, so the row
    /// stays pending with the verified displaced copy, and the folder is not touched.
    @Test func directoryAtTheDestinationKeepsTheRowPendingAndTheDisplacedCopy() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/notes.txt")
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let displaced = try WindowsNTFSRoot.displacedPath(for: artifact.stagePath)
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)
        let operation = PendingOperation(rootID: rootID, remoteID: "file", destination: path, stagePath: artifact.stagePath, expectedLocal: .present(sha256: digest("synced")), remoteSHA256: artifact.sha256, remoteRevision: "2")
        try await database.beginOperation(operation)
        try await store.discard(artifact)
        try fixture.write("synced", at: displaced)
        try fixture.write("inside", at: try RelativePath("Course/notes.txt/inner.txt"))

        let report = try await RecoveryCoordinator(rootID: rootID, database: database, fileStore: store).recover()

        #expect(report.unresolved == [operation.id])
        #expect(try fixture.read(displaced) == "synced")
        #expect(try fixture.read(try RelativePath("Course/notes.txt/inner.txt")) == "inside")
        #expect(try await database.pendingOperations(rootID: rootID).map(\.id) == [operation.id])
    }

    /// Restoring never replaces a file that appeared at the destination meanwhile.
    @Test func restoreLeavesAnOccupiedDestinationAlone() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("notes.txt")
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let displaced = try WindowsNTFSRoot.displacedPath(for: artifact.stagePath)
        try fixture.write("synced", at: displaced)
        try fixture.write("new file by the user", at: path)

        await #expect(throws: FileStoreError.localChanged) {
            try await store.restoreInterruptedReplacement(stagePath: artifact.stagePath, destination: path,
                                                           expectedSHA256: digest("synced"), completedSHA256: nil)
        }
        #expect(try fixture.read(path) == "new file by the user")
        #expect(try fixture.read(displaced) == "synced")
    }

    /// The whole update, as a sync runs it: journal, replace, commit, discard the old copy.
    @Test func transactionReplacesAndCleansUpOnWindows() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/notes.txt")
        try fixture.write("synced", at: path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)

        let outcome = try await SyncTransactionCoordinator(database: database, fileStore: store).install(
            rootID: rootID, remoteID: "file", destination: path, expectedLocal: .present(sha256: digest("synced")),
            remote: RemoteState(sha256: artifact.sha256, revision: "2"), artifact: artifact)
        #expect(outcome == .installedReplacing)
        #expect(try fixture.read(path) == "update")
        #expect(try await database.pendingOperations(rootID: rootID).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.url(try RelativePath(internal: ".beepbar/staging")).path).isEmpty)
    }

    // MARK: Read-only files (#330)

    /// A read-only file Moodle updates is replaced as POSIX renames over a 0444 file: its handle
    /// cannot be opened for writing, so the rename is flushed through the folder. The download is
    /// not read-only, and the displaced copy, still read-only, is discarded anyway.
    @Test func replacesAReadOnlyFileAndDiscardsItsCopy() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/slides.pdf")
        try fixture.write("synced", at: path)
        try fixture.setReadOnly(path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)

        let result = try await store.install(artifact, at: path, expectedLocal: .present(sha256: digest("synced")))
        guard case .installedReplacing(let rollback) = result else {
            Issue.record("Expected a replacement, got \(result)")
            return
        }
        #expect(try fixture.read(path) == "update")
        #expect(try !fixture.isReadOnly(path))
        #expect(try fixture.isReadOnly(rollback.relativePath))
        try await store.discard(rollback)
        #expect(!fixture.exists(rollback.relativePath))
    }

    /// An edit check still applies to a read-only file: the bytes are hashed on the same handle.
    @Test func readOnlyFileWithOtherBytesIsALocalChange() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/slides.pdf")
        try fixture.write("edited", at: path)
        try fixture.setReadOnly(path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)

        #expect(try await store.install(artifact, at: path, expectedLocal: .present(sha256: digest("synced"))) == .localChanged)
        #expect(try fixture.read(path) == "edited")
        #expect(try fixture.isReadOnly(path))
    }

    /// Both moves take a read-only file to its new folder and keep the attribute, as a rename
    /// keeps a 0444 mode.
    @Test func movesReadOnlyFilesKeepingTheAttribute() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try FileStore(root: fixture.root)
        for (index, preserving) in [false, true].enumerated() {
            let source = try RelativePath("Course/Old/file\(index).pdf")
            let destination = try RelativePath("Course/New/file\(index).pdf")
            try fixture.write("synced", at: source)
            try fixture.setReadOnly(source)
            let snapshot = try await fixture.snapshot(source, in: store)
            if preserving {
                try await store.moveRegularFilePreservingCurrentContents(from: source, to: destination, expected: snapshot)
            } else {
                try await store.moveRegularFile(from: source, to: destination, expected: snapshot)
            }
            #expect(!fixture.exists(source))
            #expect(try fixture.read(destination) == "synced")
            #expect(try fixture.isReadOnly(destination))
        }
    }

    /// A read-only copy left by a crash goes back to its path, and one left after a completed
    /// update is swept: neither stays in staging for good.
    @Test func restoresAndSweepsReadOnlyDisplacedCopies() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try FileStore(root: fixture.root)
        let path = try RelativePath("Course/slides.pdf")
        let interrupted = try await fixture.stage("update", in: store)
        let restored = try WindowsNTFSRoot.displacedPath(for: interrupted.stagePath)
        try fixture.write("synced", at: restored)
        try fixture.setReadOnly(restored)

        try await store.restoreInterruptedReplacement(stagePath: interrupted.stagePath, destination: path,
                                                       expectedSHA256: digest("synced"), completedSHA256: nil)
        #expect(!fixture.exists(restored))
        #expect(try fixture.read(path) == "synced")
        #expect(try fixture.isReadOnly(path))

        let finished = try await fixture.stage("update", in: store)
        let leftover = try WindowsNTFSRoot.displacedPath(for: finished.stagePath)
        try fixture.write("old", at: leftover)
        try fixture.setReadOnly(leftover)
        try await store.sweepUnreferencedStages(referencedPaths: [])
        #expect(!fixture.exists(leftover))
    }

    // MARK: Recycle Bin

    /// The verified file leaves its path through the trash function, by its own current path.
    @Test func trashMovesTheVerifiedFile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/old.pdf")
        try fixture.write("old", at: path)
        let bin = fixture.parent.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        let store = try FileStore(root: fixture.root, trash: { url in
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
        })
        let snapshot = try await fixture.snapshot(path, in: store)

        try await store.trashRegularFile(path, expected: snapshot)
        #expect(!fixture.exists(path))
        #expect(try String(contentsOf: bin.appendingPathComponent("old.pdf"), encoding: .utf8) == "old")
    }

    /// An edit after the snapshot, or a file another program writes, never reaches the bin.
    @Test func trashRefusesAnEditedOrLockedFile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("old.pdf")
        try fixture.write("old", at: path)
        let calls = Counter()
        let store = try FileStore(root: fixture.root, trash: { _ in calls.increment() })
        let snapshot = try await fixture.snapshot(path, in: store)

        do {
            let writer = try fixture.openForWriting(path)
            defer { _ = CloseHandle(writer) }
            await #expect(throws: FileStoreError.fileInUse) { try await store.trashRegularFile(path, expected: snapshot) }
        }
        try fixture.write("edited", at: path)
        await #expect(throws: FileStoreError.localChanged) { try await store.trashRegularFile(path, expected: snapshot) }
        #expect(calls.value == 0)
        #expect(try fixture.read(path) == "edited")
    }

    /// If the trash took something else (the name was swapped in between), the verified file is
    /// still at its path and the action reports a change rather than success.
    @Test func trashThatMissesTheVerifiedFileIsALocalChange() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("old.pdf")
        try fixture.write("old", at: path)
        let store = try FileStore(root: fixture.root, trash: { _ in })
        let snapshot = try await fixture.snapshot(path, in: store)

        await #expect(throws: FileStoreError.localChanged) { try await store.trashRegularFile(path, expected: snapshot) }
        #expect(try fixture.read(path) == "old")
    }

    /// An editor saving by rename: the verified file gets a backup name in its folder and a new
    /// file takes its place, which the trash then takes. That is not the verified file leaving.
    @Test func trashThatTookARenamedFilesReplacementIsALocalChange() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("old.pdf")
        try fixture.write("old", at: path)
        let bin = fixture.parent.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        let backup = fixture.url(try RelativePath("old.pdf.bak"))
        let store = try FileStore(root: fixture.root, trash: { url in
            try FileManager.default.moveItem(at: url, to: backup)
            try Data("new save".utf8).write(to: url)
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent("old.pdf"))
        })
        let snapshot = try await fixture.snapshot(path, in: store)

        await #expect(throws: FileStoreError.localChanged) { try await store.trashRegularFile(path, expected: snapshot) }
        #expect(try String(contentsOf: backup, encoding: .utf8) == "old")
    }

    /// A trash that deleted the file instead of moving it is a failure, never success.
    @Test func trashThatDeletedTheFileIsAFailure() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("old.pdf")
        try fixture.write("old", at: path)
        let store = try FileStore(root: fixture.root, trash: { try FileManager.default.removeItem(at: $0) })
        let snapshot = try await fixture.snapshot(path, in: store)

        await #expect(throws: FileStoreError.localChanged) { try await store.trashRegularFile(path, expected: snapshot) }
    }

    /// #418: the verified file ended up unlinked (here the trash deleted it, as a deletion of the
    /// original plus a recycle of a swapped-in file would leave it). The disk then shows an empty path and a baseline,
    /// which crash recovery reads as "the Trash took it": the exclusion would be committed with
    /// no Trash location. Only a confirmed Trash location may commit it, so the pending exclusion
    /// is dropped, the baseline stays and the failure is reported.
    @Test func unlinkedVerifiedFileCommitsNoExclusion() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/old.pdf")
        try fixture.write("old", at: path)
        let store = try FileStore(root: fixture.root, trash: { try FileManager.default.removeItem(at: $0) })
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)
        let baseline = Baseline(remoteID: "file", relativePath: path, sha256: digest("old"), remoteRevision: "1")
        try await database.upsertBaseline(rootID: rootID, baseline: baseline)
        let actions = LocalFileActions(rootID: rootID, rootURL: fixture.root, database: database, fileStore: store, gate: RootOperationGate())

        await #expect(throws: LocalFileActionError.changed) { try await actions.moveToTrash(path, expectedIdentity: nil) }
        #expect(try await database.excludedItems(rootID: rootID).isEmpty)
        #expect(try await database.baseline(rootID: rootID, remoteID: "file") == baseline)
    }

    /// #506: the shell reports a failure but the verified file is gone from the path. Same outcome as #418.
    @Test func failedRecycleThatUnlinkedTheFileCommitsNoExclusion() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/old.pdf")
        try fixture.write("old", at: path)
        let store = try FileStore(root: fixture.root, trash: { try FileManager.default.removeItem(at: $0); throw FileStoreError.ioFailure })
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)
        let baseline = Baseline(remoteID: "file", relativePath: path, sha256: digest("old"), remoteRevision: "1")
        try await database.upsertBaseline(rootID: rootID, baseline: baseline)
        let actions = LocalFileActions(rootID: rootID, rootURL: fixture.root, database: database, fileStore: store, gate: RootOperationGate())

        await #expect(throws: LocalFileActionError.changed) { try await actions.moveToTrash(path, expectedIdentity: nil) }
        #expect(try await database.excludedItems(rootID: rootID).isEmpty)
        #expect(try await database.baseline(rootID: rootID, remoteID: "file") == baseline)
    }

    /// #506: the shell reports a failure but the file moved to another folder (partial recycle or a
    /// concurrent rename). No Trash location is proved, so nothing is excluded and the file stays where it went.
    @Test func failedRecycleThatMovedTheFileCommitsNoExclusion() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/old.pdf")
        let moved = try RelativePath("Other/old.pdf")
        try fixture.write("old", at: path)
        try FileManager.default.createDirectory(at: fixture.url(try RelativePath("Other")), withIntermediateDirectories: true)
        let target = fixture.url(moved)
        let store = try FileStore(root: fixture.root, trash: { try FileManager.default.moveItem(at: $0, to: target); throw FileStoreError.ioFailure })
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)
        let baseline = Baseline(remoteID: "file", relativePath: path, sha256: digest("old"), remoteRevision: "1")
        try await database.upsertBaseline(rootID: rootID, baseline: baseline)
        let actions = LocalFileActions(rootID: rootID, rootURL: fixture.root, database: database, fileStore: store, gate: RootOperationGate())

        await #expect(throws: LocalFileActionError.changed) { try await actions.moveToTrash(path, expectedIdentity: nil) }
        #expect(try await database.excludedItems(rootID: rootID).isEmpty)
        #expect(try await database.baseline(rootID: rootID, remoteID: "file") == baseline)
        #expect(try fixture.read(moved) == "old")
    }

    /// #506: a failed recycle after a rename within the same folder. The path is empty, so recovery would
    /// commit a nil-location exclusion; only the full-path comparison catches it.
    @Test func failedRecycleThatRenamedTheFileInPlaceCommitsNoExclusion() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/old.pdf")
        let renamed = try RelativePath("Course/renamed.pdf")
        try fixture.write("old", at: path)
        let target = fixture.url(renamed)
        let store = try FileStore(root: fixture.root, trash: { try FileManager.default.moveItem(at: $0, to: target); throw FileStoreError.ioFailure })
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)
        let baseline = Baseline(remoteID: "file", relativePath: path, sha256: digest("old"), remoteRevision: "1")
        try await database.upsertBaseline(rootID: rootID, baseline: baseline)
        let actions = LocalFileActions(rootID: rootID, rootURL: fixture.root, database: database, fileStore: store, gate: RootOperationGate())

        await #expect(throws: LocalFileActionError.changed) { try await actions.moveToTrash(path, expectedIdentity: nil) }
        #expect(try await database.excludedItems(rootID: rootID).isEmpty)
        #expect(try await database.baseline(rootID: rootID, remoteID: "file") == baseline)
        #expect(try fixture.read(renamed) == "old")
    }

    /// #506: a failed recycle that left the file in place still surfaces as `ioFailure`; recovery finds the
    /// file and drops the pending exclusion.
    @Test func failedRecycleThatLeftTheFileRollsBack() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("Course/old.pdf")
        try fixture.write("old", at: path)
        let store = try FileStore(root: fixture.root, trash: { _ in throw FileStoreError.ioFailure })
        let rootID = Foundation.UUID()
        let database = try SyncDatabase(url: fixture.database)
        try await database.registerRoot(id: rootID, canonicalPath: fixture.root.path)
        let baseline = Baseline(remoteID: "file", relativePath: path, sha256: digest("old"), remoteRevision: "1")
        try await database.upsertBaseline(rootID: rootID, baseline: baseline)
        let actions = LocalFileActions(rootID: rootID, rootURL: fixture.root, database: database, fileStore: store, gate: RootOperationGate())

        await #expect(throws: FileStoreError.ioFailure) { try await actions.moveToTrash(path, expectedIdentity: nil) }
        #expect(try fixture.read(path) == "old")
        #expect(try await database.excludedItems(rootID: rootID).isEmpty)
        #expect(try await database.baseline(rootID: rootID, remoteID: "file") == baseline)
    }

    /// The engine discards the stage when `install` throws; the user's copy still goes back.
    @Test func restoreWorksAfterTheStageWasDiscarded() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let path = try RelativePath("notes.txt")
        try fixture.write("synced", at: path)
        let store = try FileStore(root: fixture.root)
        let artifact = try await fixture.stage("update", in: store)
        let displaced = try WindowsNTFSRoot.displacedPath(for: artifact.stagePath)
        try FileManager.default.moveItem(at: fixture.url(path), to: fixture.url(displaced))
        try await store.discard(artifact)

        try await store.restoreInterruptedReplacement(stagePath: artifact.stagePath, destination: path,
                                                       expectedSHA256: digest("synced"), completedSHA256: nil)
        #expect(try fixture.read(path) == "synced")
        #expect(!fixture.exists(displaced))
    }

    /// The real shell path: the file ends up in the Recycle Bin, never deleted for good.
    @Test func recyclesIntoTheWindowsRecycleBin() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let marker = "beepbar-recycle-\(UUID().uuidString)"
        let path = try RelativePath("\(marker).txt")
        try fixture.write(marker, at: path)
        let store = try FileStore(root: fixture.root)
        let snapshot = try await fixture.snapshot(path, in: store)

        try await store.trashRegularFile(path, expected: snapshot)
        #expect(!fixture.exists(path))
        let recycled = try #require(fixture.recycledItems(containing: marker).first)
        try? FileManager.default.removeItem(at: recycled)
    }

    // MARK: Folders and Attività

    /// Only empty folders go, deepest first, and never the course folder itself.
    @Test func removesOnlyEmptyParentFolders() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("keep", at: try RelativePath("Course/A/keep.txt"))
        try FileManager.default.createDirectory(at: fixture.url(try RelativePath("Course/A/B/C")), withIntermediateDirectories: true)
        let store = try FileStore(root: fixture.root)

        try await store.removeEmptyParentDirectories(of: try RelativePath("Course/A/B/C/gone.pdf"))
        #expect(!fixture.exists(try RelativePath("Course/A/B")))
        #expect(try fixture.read(try RelativePath("Course/A/keep.txt")) == "keep")

        try FileManager.default.createDirectory(at: fixture.url(try RelativePath("Solo/Empty")), withIntermediateDirectories: true)
        try await store.removeEmptyParentDirectories(of: try RelativePath("Solo/Empty/gone.pdf"))
        #expect(!fixture.exists(try RelativePath("Solo/Empty")))
        #expect(fixture.exists(try RelativePath("Solo")))
    }

    /// What Attività may open: missing, a folder in the file's place, a file it cannot read,
    /// and a readable file.
    @Test func reportsOpenableFileStates() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = try RelativePath("Course/notes.pdf")
        try fixture.write("pdf", at: file)
        try FileManager.default.createDirectory(at: fixture.url(try RelativePath("Course/folder.pdf")), withIntermediateDirectories: true)
        let store = try FileStore(root: fixture.root)

        #expect(try await store.openableFileState(file) == .regular(executable: false))
        #expect(try await store.openableFileState(try RelativePath("Course/missing.pdf")) == .missing)
        #expect(try await store.openableFileState(try RelativePath("Course/folder.pdf")) == .notARegularFile)
        #expect(try await store.openableFileState(try RelativePath("Course/notes.pdf/inner.pdf")) == .notARegularFile)

        let target = fixture.url(file).path
        try fixture.run("icacls", [target, "/deny", "*S-1-1-0:(R)"])
        defer { try? fixture.run("icacls", [target, "/reset"]) }
        #expect(try await store.openableFileState(file) == .unreadable)
    }

    /// Files in a folder that cannot be opened are not deleted files: the check fails as a whole,
    /// and the run downloads nothing over them.
    @Test func filesInAFolderThatCannotBeOpenedAreNotMissing() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let open = try RelativePath("Open/x.pdf"), locked = try RelativePath("Locked/x.pdf")
        for path in [open, locked] { try fixture.write("pdf", at: path) }
        let store = try FileStore(root: fixture.root)
        let folder = fixture.url(locked).deletingLastPathComponent().path
        try fixture.run("icacls", [folder, "/deny", "*S-1-1-0:(OI)(CI)(F)"])
        defer { try? fixture.run("icacls", [folder, "/reset"]) }
        await #expect(throws: FileStoreError.ioFailure) { _ = try await store.existingRegularFiles([open, locked]) }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

private func digest(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// A root under its own temporary parent, so the database and fake bins sit outside it.
private struct Fixture {
    let parent: URL
    let root: URL
    var database: URL { parent.appendingPathComponent("state.sqlite") }

    init() throws {
        parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = parent.appendingPathComponent("root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func remove() {
        // Read-only fixtures would otherwise outlive the test run.
        if let files = FileManager.default.enumerator(at: parent, includingPropertiesForKeys: nil) {
            for case let file as URL in files {
                file.withUnsafeFileSystemRepresentation { path in
                    guard let path, let native = String(validatingCString: path) else { return }
                    _ = Array(native.utf16 + [0]).withUnsafeBufferPointer { SetFileAttributesW($0.baseAddress, DWORD(FILE_ATTRIBUTE_NORMAL)) }
                }
            }
        }
        try? FileManager.default.removeItem(at: parent)
    }

    func url(_ path: RelativePath) -> URL {
        path.components.reduce(root) { $0.appendingPathComponent($1) }
    }

    func exists(_ path: RelativePath) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }

    func write(_ text: String, at path: RelativePath) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url(path))
    }

    func read(_ path: RelativePath) throws -> String { try String(contentsOf: url(path), encoding: .utf8) }

    private func attributes(_ path: RelativePath) throws -> DWORD {
        let native = try #require(url(path).withUnsafeFileSystemRepresentation { $0.flatMap { String(validatingCString: $0) } })
        let value = Array(native.utf16 + [0]).withUnsafeBufferPointer { GetFileAttributesW($0.baseAddress) }
        try #require(value != DWORD.max)
        return value
    }

    /// Explorer's "Read-only" checkbox.
    func setReadOnly(_ path: RelativePath) throws {
        let native = try #require(url(path).withUnsafeFileSystemRepresentation { $0.flatMap { String(validatingCString: $0) } })
        let value = try attributes(path) | DWORD(FILE_ATTRIBUTE_READONLY)
        try #require(Array(native.utf16 + [0]).withUnsafeBufferPointer { SetFileAttributesW($0.baseAddress, value) })
    }

    func isReadOnly(_ path: RelativePath) throws -> Bool {
        try attributes(path) & DWORD(FILE_ATTRIBUTE_READONLY) != 0
    }

    func stage(_ text: String, in store: FileStore) async throws -> StagedArtifact {
        let stage = try await store.createStage()
        try await store.write(Data(text.utf8), to: stage)
        return try await store.finalize(stage)
    }

    func snapshot(_ path: RelativePath, in store: FileStore) async throws -> FileSnapshot {
        guard case .present(let snapshot) = try await store.snapshotRegularFile(path) else {
            throw FileStoreError.localChanged
        }
        return snapshot
    }

    /// The way Office holds an open document: writing, sharing reads with others.
    func openForWriting(_ path: RelativePath) throws -> HANDLE {
        let native = try #require(url(path).withUnsafeFileSystemRepresentation { $0.flatMap { String(validatingCString: $0) } })
        let wide = Array(native.utf16) + [0]
        let handle = try #require(wide.withUnsafeBufferPointer {
            CreateFileW($0.baseAddress, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ), nil,
                        DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        })
        try #require(Int(bitPattern: handle) != -1)
        return handle
    }

    func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: #"C:\Windows\System32\\#(tool).exe"#)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    /// `$R` files in the current user's Recycle Bin on the fixture's drive whose contents are `marker`.
    /// Foundation's URL listing of `$Recycle.Bin` fails for a standard user because SYSTEM's `S-1-5-18`
    /// folder inside it is unreadable, so list only the user's own SID folder. List by path: the URL
    /// overload returns `[]` instead of throwing on an access-denied folder, which would read as "not recycled".
    func recycledItems(containing marker: String) throws -> [URL] {
        let native = try #require(root.withUnsafeFileSystemRepresentation { $0.flatMap { String(validatingCString: $0) } })
        let bin = String(native.prefix(3)) + "$Recycle.Bin\\" + (try currentUserSID())
        return try FileManager.default.contentsOfDirectory(atPath: bin).map { URL(fileURLWithPath: bin + "\\" + $0) }
            .filter { $0.lastPathComponent.hasPrefix("$R") && (try? String(contentsOf: $0, encoding: .utf8)) == marker }
    }

    /// The SID string of this process's token, the name of the user's folder in the Recycle Bin.
    private func currentUserSID() throws -> String {
        var token: HANDLE?
        try #require(OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token))
        defer { CloseHandle(token) }
        var size: DWORD = 0
        _ = GetTokenInformation(token, TokenUser, nil, 0, &size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<TOKEN_USER>.alignment)
        defer { buffer.deallocate() }
        try #require(GetTokenInformation(token, TokenUser, buffer, size, &size))
        var string: LPWSTR?
        try #require(ConvertSidToStringSidW(buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid, &string))
        defer { LocalFree(string) }
        return String(decodingCString: string!, as: UTF16.self)
    }
}
#endif
