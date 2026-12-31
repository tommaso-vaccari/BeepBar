import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(os)
import os
#endif
import Testing
import XCTest
@testable import BeepbarCore

/// Where the fixtures' temporary folders go. Foundation ignores `TMPDIR` on macOS, so
/// `BEEPBAR_TEST_TMPDIR` lets a local run use another volume, for example a mounted
/// case-sensitive APFS disk image for the tests that need one (they are skipped otherwise).
private let fixtureTemporaryDirectory: URL = {
    if let path = ProcessInfo.processInfo.environment["BEEPBAR_TEST_TMPDIR"], !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
    return FileManager.default.temporaryDirectory
}()

/// Whether the volume holding the fixtures' temporary folders ignores case, the only place where
/// renaming "Course 1" to "course 1" leaves "Course 1" reachable. The case-rename tests need it and
/// are reported as skipped elsewhere instead of passing with no assertion (#220).
private let temporaryVolumeIgnoresCase: Bool = {
    let values = try? fixtureTemporaryDirectory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
    return onWindows || values?.volumeSupportsCaseSensitiveNames == false // Foundation does not say it there
}()

private let noUndoFromTheRecycleBin: Comment = "Windows offers no Undo from the Recycle Bin yet (sync-behavior §2.2)"

/// Files per course. Every file is staged, flushed, renamed and journaled, which costs
/// tens of milliseconds on the Windows runners, so a fixture has the smallest number no behaviour is below: more
/// than the three concurrent downloads, and the five dated files from which a layout preview can say that the
/// dates do not separate weeks (`WeekLayout.datesDoNotSeparateWeeks`). The test of scale passes its own number.
private let courseFiles = 5

// Serialized on purpose. Parallel was tried in #768: on the 4-core Windows x64 runner the fixtures starved each
// other (three tests over the 10 s limit of `waitForDownloads`) and the Core pass did not get faster (143 s
// against 140-170 s). It is the end of that pass on Windows (188 and 204 s of it in two runs of 2026-12-29,
// the other suites ended at about 90 s): still the reason to try again only with more cores or cheaper flushes.
@Suite(.serialized) struct SyncCoordinatorEndToEndTests {
    @Test(arguments: [false, true])
    func directorySyncFailureRetainsRemoteMoveJournalAndStopsPlanning(_ swap: Bool) async throws {
        let failure = DirectorySyncFailure()
        let fixture = try await Fixture(syncDirectory: { try failure.sync($0) })
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 1", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 600, filename: "testo.txt", value: "one", revision: "1", module: 150)
        if swap {
            fixture.upstream.addModule(course: 1, id: 160, section: "Lab 2", name: "Esercizi")
            fixture.upstream.addFile(course: 1, file: 601, filename: "testo.txt", value: "two", revision: "1", module: 160)
        }
        _ = try await fixture.synchronize(targets: [target])
        let one = fixture.remoteID(course: 1, file: 600, module: 150, filename: "testo.txt")
        let old = try RelativePath("Course 1/Lab 1/Esercizi/testo.txt")
        let new = try RelativePath("Course 1/Lab 2/Esercizi/testo.txt")
        fixture.upstream.setModuleSection(course: 1, id: 150, section: "Lab 2")
        if swap { fixture.upstream.setModuleSection(course: 1, id: 160, section: "Lab 1") }
        failure.enable()
        await #expect(throws: FileStoreError.self) { _ = try await fixture.synchronize(targets: [target]) }
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID).count == (swap && !onWindows ? 2 : 1))
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: one)?.relativePath == old)
        if onWindows { // the failed move went back, and the next sync does it again
            #expect(fixture.contents(old.value) == "one")
            #expect(fixture.contents(new.value) == (swap ? "two" : nil))
        } else {
            #expect(fixture.contents(new.value) == "one")
            if swap { #expect(fixture.contents(old.value) == "two") }
        }
        try await RemoteMoveJournal.recover(rootID: fixture.rootID, database: fixture.database, fileStore: FileStore(root: fixture.root))
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID).isEmpty)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: one)?.relativePath == (onWindows ? old : new))
    }

    /// #365: a run whose targets are one course reads, downloads and reports that course only. The
    /// other courses keep their files and baselines, and a later run still finds their changes.
    @Test func aRunOfOneCourseLeavesTheOtherCoursesAlone() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let first = fixture.targets[0], second = fixture.targets[1]
        _ = try await fixture.synchronize(targets: [first, second])
        let secondBefore = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 2, file: 0)))
        fixture.upstream.setFile(course: 1, file: 0, value: "new one", revision: "2")
        fixture.upstream.setFile(course: 2, file: 0, value: "new two", revision: "2")
        fixture.upstream.resetDownloadCount()

        let partial = try await fixture.synchronize(targets: [first])
        #expect(partial.perCourse.map(\.courseID) == [first.courseID])
        #expect(partial.updated == 1)
        #expect(fixture.upstream.downloadCount == 1)
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == "new one")
        #expect(fixture.contents("Course 2/Lezioni/0.txt") == "x")
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 2, file: 0)) == secondBefore)

        let rest = try await fixture.synchronize(targets: [second])
        #expect(rest.perCourse.map(\.courseID) == [second.courseID])
        #expect(fixture.contents("Course 2/Lezioni/0.txt") == "new two")
    }

    /// A path recovery cannot read (here a symlinked destination folder) keeps the move's row and
    /// stops the sync before it plans or downloads: a transient read error must not lose a move
    /// that completed (R-004). The user can clear it by fixing the path.
    @Test func unreadableRemoteMoveRecoveryRetainsTheJournalAndBlocksPlanning() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let id = fixture.remoteID(course: 1, file: 0)
        let baseline = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id))
        let destination = try RelativePath("Course 1/Moved/0.txt")
        let move = PendingRemoteMove(batchID: UUID(), remoteID: id, from: baseline.relativePath, to: destination, sha256: baseline.sha256, placement: nil)
        try await fixture.database.beginRemoteMoves(rootID: fixture.rootID, [move])
        try FileManager.default.createSymbolicLink(at: fixture.root.appending(path: "Course 1/Moved"), withDestinationURL: fixture.root)
        fixture.upstream.resetDownloadCount()
        // The error names the path to fix, so the app can show it (release review I-A4).
        await #expect(throws: RemoteMoveRecoveryError(path: destination)) { _ = try await fixture.synchronize(targets: [target]) }
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID) == [move])
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id) == baseline)
        #expect(fixture.upstream.downloadCount == 0)
    }

    /// The readable states a crash and a later user action can leave behind never block the
    /// folder. Before this, each kept the row forever, so every sync, conflict choice and folder
    /// tidy-up of that folder failed with nothing the user could do (release review I-A1).
    /// - `movedThenEdited`: the file moved, then the user edited it. The baseline follows it and
    ///   the edit stays as a local change: no download over it.
    /// - `bothMissing`: the file moved, then the user deleted it. Nothing is left to protect; the
    ///   row is dropped and the tracked file is downloaded again, as for any deleted file.
    /// - `sourceEdited`: the move never happened and the user edited the file where it was. The row
    ///   is dropped and the edit is kept.
    @Test(arguments: ["movedThenEdited", "bothMissing", "sourceEdited"])
    func readableRemoteMoveRecoveryNeverBlocksTheFolder(_ state: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let id = fixture.remoteID(course: 1, file: 0)
        let baseline = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id))
        let destination = try RelativePath("Course 1/Moved/0.txt")
        let move = PendingRemoteMove(batchID: UUID(), remoteID: id, from: baseline.relativePath, to: destination, sha256: baseline.sha256, placement: nil)
        try await fixture.database.beginRemoteMoves(rootID: fixture.rootID, [move])
        let source = fixture.root.appending(path: baseline.relativePath.value)
        switch state {
        case "movedThenEdited":
            try FileManager.default.removeItem(at: source)
            try fixture.write("changed after move", to: destination.value)
        case "bothMissing":
            try FileManager.default.removeItem(at: source)
        default:
            try fixture.write("edited before the move", to: baseline.relativePath.value)
        }
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID).isEmpty)
        switch state {
        case "movedThenEdited":
            #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id)?.relativePath == destination)
            #expect(fixture.contents(destination.value) == "changed after move")
        case "bothMissing":
            #expect(fixture.upstream.downloadCount == 1)
            #expect(fixture.contents(baseline.relativePath.value) != nil)
        default:
            #expect(fixture.upstream.downloadCount == 0)
            #expect(fixture.contents(baseline.relativePath.value) == "edited before the move")
        }
    }

    /// One unreadable batch neither stops the others from being settled nor loses its own row.
    /// Recovery visits batches by batch id, so the unreadable batch is put first, in the middle and
    /// last: throwing at the first unreadable batch leaves the batches behind it pending and fails
    /// the first two orders on every run. With a dictionary's order the same mutant passed about a
    /// quarter of the runs (#224).
    @Test(arguments: ["00000000-0000-0000-0000-000000000000", "6FFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF", "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF"])
    func anUnreadableBatchDoesNotHoldBackTheOthers(_ unreadableBatch: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let readableBatches = ["40000000-0000-0000-0000-000000000000", "80000000-0000-0000-0000-000000000000", "C0000000-0000-0000-0000-000000000000"]
        var moves: [PendingRemoteMove] = []
        for file in 0..<4 {
            let id = fixture.remoteID(course: 1, file: file)
            let baseline = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id))
            let folder = file == 0 ? "Moved" : "Elsewhere"
            let batch = try #require(UUID(uuidString: file == 0 ? unreadableBatch : readableBatches[file - 1]))
            let move = PendingRemoteMove(batchID: batch, remoteID: id, from: baseline.relativePath, to: try RelativePath("Course 1/\(folder)/\(file).txt"), sha256: baseline.sha256, placement: nil)
            try await fixture.database.beginRemoteMoves(rootID: fixture.rootID, [move])
            moves.append(move)
        }
        try FileManager.default.createSymbolicLink(at: fixture.root.appending(path: "Course 1/Moved"), withDestinationURL: fixture.root)
        await #expect(throws: RemoteMoveRecoveryError(path: moves[0].to)) {
            try await RemoteMoveJournal.recover(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore)
        }
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID) == [moves[0]])
    }

    @Test func pendingScopeRenameBlocksSyncBeforeCreatingFoldersOrDownloading() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let move = PendingScopeMove(id: UUID(), rootID: fixture.rootID, courseID: target.courseID, oldFolder: target.localFolder, newFolder: "Renamed")
        try await fixture.database.beginScopeMove(move)
        fixture.upstream.resetDownloadCount()
        await #expect(throws: PendingCourseFolderRenameError()) { _ = try await fixture.synchronize(targets: [target]) }
        #expect(try await fixture.database.pendingScopeMoves() == [move])
        #expect(fixture.upstream.downloadCount == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: target.localFolder).path))
    }

    /// After a course-folder rename whose sync-folder flush failed (#183), every sync refuses with
    /// `PendingCourseFolderRenameError` and touches nothing, whether its target names the old
    /// folder (what the app still shows after the failed rename) or the new one: no folder is
    /// created, nothing is downloaded or moved, the row and the scope stay as they were. Writing
    /// the old name back between runs, as the app's course switch does, changes nothing either.
    /// Only launch recovery settles the rename, and the next sync then runs in the renamed folder.
    /// Guards the decision that replaced the in-session settle (RA-001/RA-003 of PR #225): with
    /// the guard removed, the old-name sync recreates "Course 1" and splits the course.
    @Test func anUnfinishedCourseRenameBlocksEverySyncUntilLaunchRecovery() async throws {
        let flush = FlushFailures()
        let fixture = try await Fixture(syncDirectory: { try flush.sync($0) })
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let original = try #require(fixture.contents("Course 1/Lezioni/0.txt"))
        let renamer = CourseFolderRenamer(database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate)
        flush.failNext(1)
        await #expect(throws: FileStoreError.mutationNotDurable) { try await renamer.rename(rootID: fixture.rootID, courseID: 1, from: "Course 1", to: "Renamed") }
        let before = try #require(try await fixture.database.scope(rootID: fixture.rootID, courseID: 1))
        fixture.upstream.setFile(course: 1, file: 0, value: "updated", revision: "2")
        fixture.upstream.addFile(course: 1, file: 500, filename: "new.txt", value: "new", revision: "1")
        fixture.upstream.resetDownloadCount()

        for folder in ["Course 1", "Renamed", "Course 1"] {
            await #expect(throws: PendingCourseFolderRenameError()) { _ = try await fixture.synchronize(targets: [SyncTarget(courseID: 1, localFolder: folder)]) }
            for enabled in [false, true] {
                try await fixture.database.upsertScope(SyncScope(rootID: fixture.rootID, courseID: 1, displayName: before.displayName, localFolder: "Course 1", enabled: enabled))
            }
        }
        #expect(fixture.upstream.downloadCount == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1").path), "a refused sync recreated the old folder")
        #expect(fixture.contents("Renamed/Lezioni/0.txt") == original)
        #expect(fixture.contents("Renamed/Lezioni/new.txt") == nil)
        #expect(try await fixture.database.pendingScopeMoves().count == 1)
        let blocked = try await fixture.database.scope(rootID: fixture.rootID, courseID: 1)
        #expect(blocked?.localFolder == "Course 1")
        #expect(blocked?.managedDirectory == before.managedDirectory)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0))?.relativePath == RelativePath("Course 1/Lezioni/0.txt"))

        // The next launch: recovery settles the rename before any sync is built.
        _ = try await RecoveryCoordinator(rootID: fixture.rootID, database: fixture.database, fileStore: FileStore(root: fixture.root)).recover()
        #expect(try await fixture.database.pendingScopeMoves().isEmpty)
        let result = try await fixture.synchronize(targets: [SyncTarget(courseID: 1, localFolder: "Renamed")])
        #expect(result.failures == 0 && result.conflicts == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1").path))
        #expect(fixture.contents("Renamed/Lezioni/0.txt") == "updated")
        #expect(fixture.contents("Renamed/Lezioni/new.txt") == "new")
        let settled = try await fixture.database.scope(rootID: fixture.rootID, courseID: 1)
        #expect(settled?.localFolder == "Renamed")
        #expect(settled?.managedDirectory == before.managedDirectory)
    }

    @Test(arguments: ["manual", "reupload"])
    func directorySyncFailureRetainsManualAndReuploadJournals(_ mode: String) async throws {
        let failure = DirectorySyncFailure()
        let fixture = try await Fixture(syncDirectory: { try failure.sync($0) })
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "f", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        let oldID = fixture.remoteID(course: 1, file: 500, filename: "es.txt")
        let baseline = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: oldID))
        let destination: RelativePath
        if mode == "manual" {
            try fixture.write("my notes", to: baseline.relativePath.value)
            fixture.upstream.setSection(course: 1, name: "Lab 1")
            _ = try await fixture.synchronize(targets: [target])
            let change = try #require(try await fixture.change(for: oldID))
            destination = try #require(change.targetPath)
            failure.enable()
            await #expect(throws: FileStoreError.mutationNotDurable) { _ = try await fixture.resolve(change, .moveMine) }
        } else {
            destination = try RelativePath("Course 1/Lab 0/Esercizi/es.txt")
            fixture.upstream.removeFile(course: 1, file: 500)
            fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
            failure.enable()
            await #expect(throws: FileStoreError.mutationNotDurable) { _ = try await fixture.synchronize(targets: [target]) }
        }
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID).count == 1)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: oldID)?.relativePath == baseline.relativePath)
        let (here, gone) = onWindows ? (baseline.relativePath, destination) : (destination, baseline.relativePath) // there it went back
        #expect(fixture.contents(here.value) == (mode == "manual" ? "my notes" : "exercise"))
        #expect(fixture.contents(gone.value) == nil)
        try await RemoteMoveJournal.recover(rootID: fixture.rootID, database: fixture.database, fileStore: FileStore(root: fixture.root))
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID).isEmpty)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: oldID)?.relativePath == here)
    }

    /// An override keeps its destination, and unchanged metadata must issue no name UPDATE.
    @Test func unchangedModuleOverrideDoesNotWrite() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try await fixture.database.commitModuleMove(PendingModuleMove(rootID: fixture.rootID, courseID: 1, moduleID: 100, action: .set, oldFolder: nil, newFolder: "Custom", lastKnownName: "Lezioni", files: []))
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let before = await fixture.database.moduleOverrideUpdateAttempts
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(await fixture.database.moduleOverrideUpdateAttempts == before)
        #expect(fixture.contents("Course 1/Custom/0.txt") == "x")
    }

    /// One renamed module with a hundred files updates its display name once, preserving edits.
    @Test func renamedModuleOverrideWritesOnce() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try await fixture.database.commitModuleMove(PendingModuleMove(rootID: fixture.rootID, courseID: 1, moduleID: 100, action: .set, oldFolder: nil, newFolder: "Custom", lastKnownName: "Lezioni", files: []))
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        try fixture.write("local edit", to: "Course 1/Custom/0.txt")
        fixture.upstream.setModuleName(course: 1, name: "Nuovo nome")
        let before = await fixture.database.moduleOverrideUpdateAttempts
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(await fixture.database.moduleOverrideUpdateAttempts - before == 1)
        let saved = try await fixture.database.modulePathOverride(rootID: fixture.rootID, courseID: 1, moduleID: 100)
        #expect(saved?.lastKnownName == "Nuovo nome")
        #expect(saved?.localFolder == "Custom")
        #expect(fixture.contents("Course 1/Custom/0.txt") == "local edit")
    }

    /// Planning needs the post-backfill snapshot only, even when a prior sync tracked files.
    @Test func readsBaselinesOncePerRun() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let before = await fixture.database.baselineReadAttempts
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(await fixture.database.baselineReadAttempts - before == 1)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(await fixture.database.baselineReadAttempts - before == 2)
    }

    /// A corrupt baseline must fail planning after metadata without downloading or touching files.
    @Test func invalidBaselineFailsBeforeDownloads() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let raw = try RawSQLite(url: fixture.supportDirectory.appending(path: "state.sqlite"))
        try raw.execute("UPDATE items SET relative_path = '../unsafe.txt' WHERE remote_id = '\(fixture.remoteID(course: 1, file: 0))'")
        fixture.upstream.resetDownloadCount()
        do {
            _ = try await fixture.synchronize(targets: [fixture.targets[0]])
            Issue.record("An invalid baseline must not produce a successful sync")
        } catch is RelativePathError { }
        #expect(fixture.upstream.downloadCount == 0)
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == "x")
        #expect(try await fixture.database.pendingOperations().isEmpty)
    }

    @Test func installsThousandFilesAndSecondRunDoesNotDownloadAgain() async throws {
        let fixture = try await Fixture(courses: 10, filesPerCourse: 100)
        defer { fixture.remove() }

        let first = try await fixture.synchronize()
        #expect(first.total == 1_000)
        #expect(first.installed == 1_000)
        #expect(first.added == 1_000)
        #expect(first.updated == 0)
        #expect(fixture.upstream.downloadCount == 1_000)
        #expect(fixture.upstream.maximumActiveDownloads <= 3)

        fixture.upstream.resetDownloadCount()
        let second = try await fixture.synchronize()
        #expect(second.added == 0)
        #expect(second.updated == 0)
        #expect(second.total == 0)
        #expect(fixture.upstream.downloadCount == 0)
    }

    @Test func distinguishesNewDownloadsFromRemoteUpdates() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]

        let first = try await fixture.synchronize(targets: [target])
        #expect(first.added == courseFiles)
        #expect(first.updated == 0)

        fixture.upstream.setFile(course: 1, file: 0, value: "remote update", revision: "2")
        let second = try await fixture.synchronize(targets: [target])
        #expect(second.added == 0)
        #expect(second.updated == 1)
    }

    @Test func migratesLegacyPluginURLBaselineAndUpdatesInPlace() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let remoteID = fixture.remoteID(course: 1, file: 0)
        let legacyID = fixture.legacyRemoteID(course: 1, file: 0)
        let destination = try RelativePath("Course 1/Lezioni/0.txt")
        let localURL = fixture.root.appending(path: destination.value)
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: localURL)
        let store = try FileStore(root: fixture.root)
        guard case .present(let sha256) = try await store.inspect(destination) else { Issue.record("missing local file"); return }
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(remoteID: legacyID, relativePath: destination, sha256: sha256, remoteRevision: String(repeating: "a", count: 40)))

        fixture.upstream.resetDownloadCount()
        let unchanged = try await fixture.synchronize(targets: [target])
        #expect(unchanged.added == courseFiles - 1)
        #expect(fixture.upstream.downloadCount == courseFiles - 1)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: legacyID) == nil)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID)?.relativePath == destination)

        fixture.upstream.setFile(course: 1, file: 0, value: "remote update", revision: "2")
        let updated = try await fixture.synchronize(targets: [target])
        #expect(updated.updated == 1)
        #expect(try Data(contentsOf: localURL) == Data("remote update".utf8))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lezioni/0 (1).txt").path))
    }

    @Test func legacyPluginURLMigrationPreservesLocalEditsAsAConflict() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let destination = try RelativePath("Course 1/Lezioni/0.txt")
        let localURL = fixture.root.appending(path: destination.value)
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("base".utf8).write(to: localURL)
        let store = try FileStore(root: fixture.root)
        guard case .present(let sha256) = try await store.inspect(destination) else { Issue.record("missing local file"); return }
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(remoteID: fixture.legacyRemoteID(course: 1, file: 0), relativePath: destination, sha256: sha256, remoteRevision: "1"))
        try Data("local edit".utf8).write(to: localURL)
        fixture.upstream.setFile(course: 1, file: 0, value: "remote update", revision: "2")

        let result = try await fixture.synchronize(targets: [target])

        #expect(result.conflicts == 1)
        #expect(try Data(contentsOf: localURL) == Data("local edit".utf8))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lezioni/0 (1).txt").path))
    }

    @Test func defersLegacyMigrationWithOpenConflictWithoutCreatingASuffix() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let destination = try RelativePath("Course 1/Lezioni/0.txt")
        let localURL = fixture.root.appending(path: destination.value)
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("base".utf8).write(to: localURL)
        let store = try FileStore(root: fixture.root)
        guard case .present(let sha256) = try await store.inspect(destination) else { Issue.record("missing local file"); return }
        let legacyID = fixture.legacyRemoteID(course: 1, file: 0)
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(remoteID: legacyID, relativePath: destination, sha256: sha256, remoteRevision: "1"))
        try await fixture.database.insertConflict(ConflictRecord(id: UUID(), rootID: fixture.rootID, remoteID: legacyID, relativePath: destination, incomingPath: try RelativePath(internal: ".beepbar/incoming/0.txt"), baseSHA256: sha256, localSHA256: sha256, remoteSHA256: String(repeating: "b", count: 64), remoteRevision: "2", detectedAt: Date(), status: .open))

        let result = try await fixture.synchronize(targets: [fixture.targets[0]])

        #expect(result.added == courseFiles - 1)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0)) == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lezioni/0 (1).txt").path))
    }

    @Test func aggregatesAddedAndUpdatedCountsPerCourse() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let courseA = fixture.targets[0]
        let courseB = fixture.targets[1]

        let first = try await fixture.synchronize(targets: [courseA, courseB])
        #expect(first.perCourse.count == 2)
        let firstA = try #require(first.perCourse.first { $0.courseID == courseA.courseID })
        let firstB = try #require(first.perCourse.first { $0.courseID == courseB.courseID })
        #expect(firstA.added == courseFiles && firstA.updated == 0)
        #expect(firstB.added == courseFiles && firstB.updated == 0)
        #expect(firstA.courseFolder == courseA.localFolder)

        fixture.upstream.setFile(course: courseA.courseID, file: 0, value: "remote update", revision: "2")
        let second = try await fixture.synchronize(targets: [courseA, courseB])
        #expect(second.perCourse.count == 1)
        let secondA = try #require(second.perCourse.first)
        #expect(secondA.courseID == courseA.courseID)
        #expect(secondA.added == 0 && secondA.updated == 1)
    }

    @Test func resolvesBothConflictChoicesWithoutReopeningTheConflict() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])

        let firstID = fixture.remoteID(course: 1, file: 0)
        let firstBaseline = try #require(await fixture.database.baseline(rootID: fixture.rootID, remoteID: firstID))
        try Data("local".utf8).write(to: fixture.root.appending(path: firstBaseline.relativePath.value))
        fixture.upstream.setFile(course: 1, file: 0, value: "remote", revision: "2")

        let conflictProgress = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(conflictProgress.conflicts == 1)
        let firstConflict = try #require(await fixture.database.conflicts(rootID: fixture.rootID).first)
        try await ConflictResolver(database: fixture.database, fileStore: try FileStore(root: fixture.root), gate: fixture.gate).keepLocal(id: firstConflict.id)
        #expect(try await fixture.synchronize(targets: [fixture.targets[0]]).conflicts == 0)
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).isEmpty)
        #expect(try Data(contentsOf: fixture.root.appending(path: firstBaseline.relativePath.value)) == Data("local".utf8))

        let secondID = fixture.remoteID(course: 1, file: 1)
        let secondBaseline = try #require(await fixture.database.baseline(rootID: fixture.rootID, remoteID: secondID))
        try Data("local-second".utf8).write(to: fixture.root.appending(path: secondBaseline.relativePath.value))
        fixture.upstream.setFile(course: 1, file: 1, value: "remote-second", revision: "2")
        #expect(try await fixture.synchronize(targets: [fixture.targets[0]]).conflicts == 1)
        let secondConflict = try #require(await fixture.database.conflicts(rootID: fixture.rootID).first)
        _ = try await ConflictResolver(database: fixture.database, fileStore: try FileStore(root: fixture.root), gate: fixture.gate).useRemote(id: secondConflict.id)
        #expect(try Data(contentsOf: fixture.root.appending(path: secondBaseline.relativePath.value)) == Data("remote-second".utf8))
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).isEmpty)
    }

    /// Keep-both leaves the next sync nothing to do: no new conflict, no second download, and the
    /// copy stays a file of the user's (#603).
    @Test func syncAfterKeepBothChangesNothing() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let remoteID = fixture.remoteID(course: 1, file: 0)
        let baseline = try #require(await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID))
        try fixture.write("local", to: baseline.relativePath.value)
        fixture.upstream.setFile(course: 1, file: 0, value: "remote", revision: "2")
        #expect(try await fixture.synchronize(targets: [target]).conflicts == 1)
        let conflict = try #require(await fixture.database.conflicts(rootID: fixture.rootID).first)
        let owner = try #require(SyncRootOwner(siteID: MoodleSite.all[0].id, userID: 1))
        _ = try await fixture.database.bindRoot(id: fixture.rootID, owner: owner)

        let outcome = try await ConflictResolver(database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate)
            .keepBoth(id: conflict.id, rootID: fixture.rootID, owner: owner, expectedLocalSHA256: try #require(conflict.localSHA256))
        guard case .kept(let copies) = outcome, let copy = copies.first else {
            Issue.record("expected a copy, got \(outcome)")
            return
        }
        let result = try await fixture.synchronize(targets: [target])

        #expect(result.added == 0 && result.updated == 0 && result.conflicts == 0)
        #expect(fixture.contents(baseline.relativePath.value) == "local")
        #expect(fixture.contents(copy.value) == "remote")
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).isEmpty)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID)?.relativePath == baseline.relativePath)
    }

    @Test func keepsFileAndBaselineOn404AndReinstallsDeletedFile() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let remoteID = fixture.remoteID(course: 1, file: 0)
        let baseline = try #require(await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID))
        let destination = fixture.root.appending(path: baseline.relativePath.value)
        let original = try Data(contentsOf: destination)

        fixture.upstream.setFile(course: 1, file: 0, value: "changed", revision: "2")
        fixture.upstream.setStatus(course: 1, file: 0, status: 404)
        let failed = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(failed.failures == 0 && failed.perCourse.first?.failedItems.map(\.refused) == [true]) // listed, not counted (#441)
        #expect(try Data(contentsOf: destination) == original)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID) == baseline)

        fixture.upstream.setStatus(course: 1, file: 0, status: 200)
        try FileManager.default.removeItem(at: destination)
        let restored = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(restored.installed == 1)
        #expect(restored.added == 1)
        #expect(try Data(contentsOf: destination) == Data("changed".utf8))
    }

    /// R03 (#111, PR #142): with nothing new on Moodle, files the user deleted from a module folder
    /// whose other files are still there are downloaded again, and only those. The run checks the
    /// existence of every tracked file grouped by folder (`FileStore.existingRegularFiles`); this
    /// pins the end-to-end result for the shared-folder case. Guards against an existing folder
    /// being taken as proof that all its files exist, which would leave the deletions unrepaired
    /// (sync-behavior §2, "You delete a tracked file").
    @Test func filesDeletedFromASharedFolderAreDownloadedAgainWhenNothingChanged() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target], mode: .automatic)
        try FileManager.default.removeItem(at: fixture.root.appending(path: "Course 1/Lezioni/0.txt"))
        try FileManager.default.removeItem(at: fixture.root.appending(path: "Course 1/Lezioni/2.txt"))
        try fixture.write("annotated", to: "Course 1/Lezioni/1.txt")
        fixture.upstream.resetDownloadCount()

        let restored = try await fixture.synchronize(targets: [target], mode: .automatic)

        #expect(restored.installed == 2)
        #expect(restored.added == 2)
        #expect(fixture.upstream.downloadCount == 2)
        #expect(fixture.contents("Course 1/Lezioni/0.txt") != nil)
        #expect(fixture.contents("Course 1/Lezioni/2.txt") != nil)
        #expect(fixture.contents("Course 1/Lezioni/1.txt") == "annotated")
    }

    @Test func oneServerFailureProducesAPartialResultWithTheFileName() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.setStatus(course: 1, file: 0, status: 503)

        let result = try await fixture.synchronize(targets: [fixture.targets[0]])

        #expect(result.added == courseFiles - 1)
        #expect(result.failures == 1)
        let course = try #require(result.perCourse.first)
        #expect(course.failedItems.map(\.name) == ["0.txt"])
        #expect(course.failedItems.first?.reason == "Errore del server (503).")
    }

    /// A web server that hides `README.txt` answers 404 for a teacher's file with that name, at every sync (#441).
    @Test(arguments: [404, 410]) func aFileTheSiteRefusesIsListedAndTriedAgainButIsNoFailure(_ status: Int) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.setStatus(course: 1, file: 0, status: status)

        let result = try await fixture.synchronize(targets: [fixture.targets[0]])

        #expect(result.added == courseFiles - 1 && result.failures == 0)
        let item = try #require(result.perCourse.first?.failedItems.first)
        #expect(item.name == "0.txt" && item.refused == true && item.reason.contains("\(status)"))
        #expect(result.perCourse.first?.failures == 0)

        fixture.upstream.setStatus(course: 1, file: 0, status: 200)
        let next = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(next.added == 1 && next.perCourse.first?.failedItems.isEmpty == true)
    }

    @Test func allServerFailuresStillReportServiceUnavailable() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        for file in 0..<courseFiles { fixture.upstream.setStatus(course: 1, file: file, status: 503) }

        await #expect(throws: WeBeepAPIError.transport(503)) {
            try await fixture.synchronize(targets: [fixture.targets[0]])
        }
    }

    /// #866: the server is asked for nothing more, what was installed stays, and the rest comes later.
    @Test(arguments: [(429, nil, nil), (429, "120", 120), (503, "120", 120)] as [(Int, String?, TimeInterval?)])
    func aThrottledDownloadStopsTheRunAndLeavesNothingHalfDone(_ status: Int, _ header: String?, _ wait: TimeInterval?) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let files = 40
        fixture.upstream.populate(courses: 1, filesPerCourse: files)
        fixture.upstream.setStatus(course: 1, file: 12, status: status)
        fixture.upstream.setRetryAfter(header)

        await #expect(throws: WeBeepAPIError.throttled(ServerThrottle(status: status, retryAfter: wait))) {
            try await fixture.synchronize(targets: [fixture.targets[0]])
        }
        #expect(fixture.upstream.downloadCount < files, "the files after the refusal are not asked for")
        #expect(fixture.contents("Course 1/Lezioni/12.txt") == nil)
        let installed = (0..<files).filter { fixture.contents("Course 1/Lezioni/\($0).txt") == "x" }
        #expect(!installed.isEmpty, "what was installed before the refusal stays")

        fixture.upstream.setStatus(course: 1, file: 12, status: 200)
        fixture.upstream.resetDownloadCount()
        let rest = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(rest.added == files - installed.count && fixture.upstream.downloadCount == rest.added, "only the rest is asked for")
        for file in 0..<files { #expect(fixture.contents("Course 1/Lezioni/\(file).txt") == "x", "\(file)") }
    }

    @Test func aThrottledCourseStopsTheRunBeforeAnyDownload() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.failContents(course: 1, status: 429)
        fixture.upstream.setRetryAfter("60")

        await #expect(throws: WeBeepAPIError.throttled(ServerThrottle(status: 429, retryAfter: 60))) {
            _ = try await fixture.synchronize(targets: fixture.targets)
        }
        #expect(fixture.upstream.downloadCount == 0)
    }

    /// #866: A succeeds, B is refused while the run is still busy with A. C must not be asked for, although
    /// the task group has not handed B's error to its parent yet.
    @Test(arguments: [false, true])
    func noRequestStartsAfterARefusalTheParentHasNotSeenYet(_ downloading: Bool) async throws {
        let fixture = try await Fixture(courses: downloading ? 1 : 3, filesPerCourse: downloading ? 3 : 1)
        defer { fixture.remove() }
        let refused = downloading ? "file 1/1" : "contents 2"
        let third = downloading ? "file 1/2" : "contents 3"
        if downloading { fixture.upstream.setStatus(course: 1, file: 1, status: 429) } else { fixture.upstream.failContents(course: 2, status: 429) }
        fixture.upstream.setRetryAfter("120")
        // B answers only once the parent is about to queue C.
        fixture.upstream.holdAnswer(refused)
        let (recorded, record) = AsyncStream<Void>.makeStream()
        // C either reached the server or was stopped before it.
        let (settled, settle) = AsyncStream<Void>.makeStream()
        fixture.upstream.observeRequests { if $0 == third { settle.yield() } }
        let atC = OSAllocatedUnfairLock(initialState: false)
        let upstream = fixture.upstream
        await fixture.coordinator.probeServerRefusal({ stopped in
            if stopped { settle.yield() } else { record.yield() }
        }, aroundNextRequest: { queued in
            // While downloading, the metadata phase passes here first: only the download phase waits.
            guard !downloading || upstream.requestLog.contains(where: { $0.hasPrefix("file") }) else { return }
            if !queued {
                guard atC.withLock({ let first = !$0; $0 = true; return first }) else { return }
                upstream.releaseAnswer()
                for await _ in recorded { return }
            } else {
                for await _ in settled { return }
            }
        })

        await #expect(throws: WeBeepAPIError.throttled(ServerThrottle(status: 429, retryAfter: 120))) {
            _ = try await fixture.synchronize(mode: .automatic)
        }
        let asked = fixture.upstream.requestLog
        let expected = downloading ? ["contents 1", "file 1/0", "file 1/1"] : ["contents 1", "contents 2"]
        #expect(asked.sorted() == expected, "\(asked)")
        if downloading { #expect(fixture.contents("Course 1/Lezioni/0.txt") == "x", "what was installed stays") }
    }

    /// The files of course 1, as the download phase gets them.
    private func preparedItems(_ fixture: Fixture) async throws -> [PreparedSyncItem] {
        let contents = try await fixture.client.fetchContents(courseID: 1, token: "test-token")
        return try contents.sections.flatMap(\.modules).flatMap(\.files).map {
            PreparedSyncItem(remote: $0, destination: try RelativePath("Course 1/\($0.filename)"))
        }
    }

    /// #906: a refusal belongs to the run that received it, not to the actor that ran it.
    @Test func aReusedRunAsksTheServerAgainAfterAThrottle() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.populate(courses: 1, filesPerCourse: 1)
        let items = try await preparedItems(fixture)
        let run = ManualSyncRun(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate, downloader: fixture.downloader, networkAccess: .unrestricted)
        fixture.upstream.setStatus(course: 1, file: 0, status: 429)
        await #expect(throws: WeBeepAPIError.throttled(ServerThrottle(status: 429, retryAfter: nil))) {
            _ = try await run.start(items: items, token: "test-token") { _ in }
        }

        fixture.upstream.setStatus(course: 1, file: 0, status: 200)
        let again = try await run.start(items: items, token: "test-token") { _ in }

        #expect(again.added == 1)
        #expect(fixture.upstream.downloadCount == 2, "one request for each start")
    }

    /// #907: another worker is refused while this one is opening its stage.
    @Test func noRequestStartsAfterARefusalReceivedWhileTheStageWasBeingOpened() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.populate(courses: 1, filesPerCourse: 1)
        let item = try #require(try await preparedItems(fixture).first)
        let refusal = ServerRefusal()
        let throttle = WeBeepAPIError.throttled(ServerThrottle(status: 429, retryAfter: 120))
        let downloader = RemoteDownloader(transport: FixtureHTTPTransport(SyncFixtureProtocol.self), policy: fixture.policy, afterStageOpened: { refusal.record(throttle) })
        let engine = ManualSyncEngine(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore, downloader: downloader, networkAccess: .unrestricted)

        await #expect(throws: throttle) {
            _ = try await engine.sync(file: item.remote, destination: item.destination, token: "test-token", transferProgress: nil, refusal: refusal)
        }

        #expect(fixture.upstream.downloadCount == 0)
        #expect(fixture.stagingFiles().isEmpty)
    }

    /// #907: the other workers must know before the refused one has finished discarding its stage.
    @Test func aRefusalIsRecordedBeforeTheRefusedStageIsDiscarded() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.populate(courses: 1, filesPerCourse: 1)
        let items = try await preparedItems(fixture)
        fixture.upstream.setStatus(course: 1, file: 0, status: 429)
        let stagedAtRecord = OSAllocatedUnfairLock(initialState: [Int]())
        let refusal = ServerRefusal(probe: { stopped in
            guard !stopped else { return }
            let count = fixture.stagingFiles().count
            stagedAtRecord.withLock { $0.append(count) }
        })
        let run = ManualSyncRun(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate, downloader: fixture.downloader, networkAccess: .unrestricted, maximumConcurrentDownloads: 1, refusal: refusal)

        await #expect(throws: WeBeepAPIError.throttled(ServerThrottle(status: 429, retryAfter: nil))) {
            _ = try await run.start(items: items, token: "test-token") { _ in }
        }

        #expect(stagedAtRecord.withLock { $0 } == [1])
        #expect(fixture.stagingFiles().isEmpty)
    }

    /// #907: a file that was not asked for because of the refusal is not a file that "could not be saved".
    @Test func aRequestStoppedByARefusalEndsTheRunInsteadOfCountingAsAFailedFile() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.populate(courses: 1, filesPerCourse: 2)
        let items = try await preparedItems(fixture)
        let refusal = ServerRefusal()
        let throttle = WeBeepAPIError.throttled(ServerThrottle(status: 429, retryAfter: 60))
        refusal.record(throttle)
        let run = ManualSyncRun(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate, downloader: fixture.downloader, networkAccess: .unrestricted, maximumConcurrentDownloads: 1, refusal: refusal)
        let reported = ProgressRecorder()

        await #expect(throws: throttle) {
            _ = try await run.start(items: items, token: "test-token") { reported.append($0) }
        }

        #expect(reported.values.allSatisfy { $0.failures == 0 })
        #expect(fixture.upstream.downloadCount == 0)
    }

    @Test func oneForbiddenDownloadDoesNotStarveTheOtherCourse() async throws {
        let fixture = try await Fixture(courses: 2, filesPerCourse: 20)
        defer { fixture.remove() }
        fixture.upstream.setStatus(course: 1, file: 0, status: 403)
        let result = try await fixture.synchronize()
        #expect(result.added == 39 && result.failures == 0)
        #expect(result.perCourse.flatMap { $0.failedItems }.filter { $0.refused == true }.count == 1)
        #expect(fixture.upstream.validationCount == 1)

        let retry = try await fixture.synchronize()
        #expect(retry.added == 0 && retry.failures == 0)
        #expect(retry.perCourse.flatMap { $0.failedItems }.count == 1)
        fixture.upstream.setStatus(course: 1, file: 0, status: 200)
        let recovered = try await fixture.synchronize()
        #expect(recovered.added == 1)
    }

    @Test func twoPersistentRefusalsRemainVisibleOnRetry() async throws {
        let fixture = try await Fixture(courses: 1, filesPerCourse: 3)
        defer { fixture.remove() }
        for index in 0..<2 { fixture.upstream.setStatus(course: 1, file: index, status: 403) }
        for expected in [1, 0, 0] {
            let result = try await fixture.synchronize()
            #expect(result.added == expected && result.failures == 0)
            #expect(result.perCourse.flatMap { $0.failedItems }.filter { $0.refused == true }.count == 2)
        }
    }

    @Test(arguments: [false, true])
    func anUnauthorizedDownloadAlwaysStopsTheRunEvenAlongsideAForbiddenFile(expire: Bool) async throws {
        let fixture = try await Fixture(courses: 1, filesPerCourse: 2)
        defer { fixture.remove() }
        let upstream = fixture.upstream
        upstream.setStatus(course: 1, file: 0, status: 403)
        upstream.setStatus(course: 1, file: 1, status: 401)
        upstream.holdAnswer("file 1/1")
        defer { upstream.releaseAnswer() }
        await #expect(throws: expire ? WeBeepAPIError.invalidToken : WeBeepAPIError.transport(401)) {
            try await fixture.coordinator.synchronize(targets: fixture.targets, token: "test-token", mode: .manual, networkAccess: .unrestricted) { progress in
                if progress.completed == 1 {
                    upstream.tokenIsValid = !expire
                    upstream.releaseAnswer()
                }
            }
        }
        #expect(upstream.validationCount == 2)
    }

    @Test func repeatedForbiddenDownloadsStopTheRun() async throws {
        let fixture = try await Fixture(courses: 1, filesPerCourse: 8)
        defer { fixture.remove() }
        for index in 0..<8 { fixture.upstream.setStatus(course: 1, file: index, status: 403) }
        await #expect(throws: WeBeepAPIError.transport(403)) { try await fixture.synchronize() }
        #expect(fixture.upstream.validationCount == 1)
    }

    @Test(arguments: [401, 403])
    func validatesTokenOnceBeforeClassifyingDownloadAuthorizationFailure(_ status: Int) async throws {
        let fixture = try await Fixture(courses: 1, filesPerCourse: 1)
        defer { fixture.remove() }
        fixture.upstream.setStatus(course: 1, file: 0, status: status)

        await #expect(throws: WeBeepAPIError.transport(status)) {
            try await fixture.synchronize(targets: [fixture.targets[0]])
        }
        #expect(fixture.upstream.validationCount == 1)
    }

    @Test(arguments: [401, 403]) func reportsExpiredTokenAfterDownloadAuthorizationFailure(_ status: Int) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.setStatus(course: 1, file: 0, status: status)
        fixture.upstream.tokenIsValid = false

        await #expect(throws: WeBeepAPIError.invalidToken) {
            try await fixture.synchronize(targets: [fixture.targets[0]])
        }
        #expect(fixture.upstream.validationCount == 1)
    }

    @Test func recreatesDeletedCourseDirectoryAndReinstallsFiles() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try #require(await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0)))

        try FileManager.default.removeItem(at: fixture.root.appending(path: target.localFolder))
        let restored = try await fixture.synchronize(targets: [target])

        #expect(restored.installed == courseFiles)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: baseline.relativePath.value).path))
    }

    @Test func missingBaselineFileKeepsItsTrackedDestination() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let remoteID = fixture.remoteID(course: 1, file: 0)
        let destination = try RelativePath("Course 1/original.txt")
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(
            remoteID: remoteID,
            relativePath: destination,
            sha256: String(repeating: "0", count: 64),
            remoteRevision: "0"
        ))

        let result = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try #require(await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID))

        #expect(result.installed == courseFiles)
        #expect(baseline.relativePath == destination)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: destination.value).path))
    }

    /// Up to 4.1.0 a name over 100 bytes was saved without its extension (#883): the file already on disk is neither moved nor downloaded again.
    @Test func aLongNameSavedWithoutItsExtensionStaysWhereItIs() async throws {
        let fixture = try await Fixture(filesPerCourse: 0)
        defer { fixture.remove() }
        let filename = String(repeating: "a", count: 120) + ".pdf"
        fixture.upstream.addFile(course: 1, file: 0, filename: filename, value: "slides", revision: "1")
        let remoteID = fixture.remoteID(course: 1, file: 0, filename: filename)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let old = try await fixture.saveUnderOldName(filename, remoteID: remoteID)
        let downloads = fixture.upstream.downloadCount

        _ = try await fixture.synchronize(targets: [fixture.targets[0]])

        #expect(fixture.upstream.downloadCount == downloads)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID)?.relativePath == old)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.appending(path: "Course 1/Lezioni").path) == [old.components[2]])
    }

    /// The same file under its old name (#883), in the ways a sync recognizes a file by its place.
    @Test(arguments: [false, true])
    func aLongNameSavedWithoutItsExtensionIsKnownWhenUploadedAgain(edited: Bool) async throws {
        let fixture = try await Fixture(filesPerCourse: 0)
        defer { fixture.remove() }
        let filename = String(repeating: "a", count: 120) + ".pdf", hash = String(repeating: "c", count: 40)
        fixture.upstream.addFile(course: 1, file: 0, filename: filename, value: "slides", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let old = try await fixture.saveUnderOldName(filename, remoteID: fixture.remoteID(course: 1, file: 0, filename: filename))
        if edited { try fixture.write("my notes", to: old.value) }
        fixture.upstream.removeFile(course: 1, file: 0)
        fixture.upstream.addModule(course: 1, id: 150, section: "Materiali", name: "Lezioni")
        fixture.upstream.addFile(course: 1, file: 1, filename: filename, value: "slides", revision: "1", module: 150, contentHash: hash)
        fixture.upstream.resetDownloadCount()

        let result = try await fixture.synchronize(targets: [fixture.targets[0]])

        #expect(fixture.upstream.downloadCount == 0)
        #expect(result.conflicts == 0 && result.moved == 0)
        #expect(fixture.contents(old.value) == (edited ? "my notes" : "slides"))
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 1, module: 150, filename: filename))?.relativePath == old)
        #expect(try await fixture.changes().isEmpty)
    }

    @Test func aLongNameSavedWithoutItsExtensionIsKnownInARenamedModuleFolder() async throws {
        let fixture = try await Fixture(filesPerCourse: 0)
        defer { fixture.remove() }
        let filename = String(repeating: "a", count: 120) + ".pdf"
        fixture.upstream.addFile(course: 1, file: 0, filename: filename, value: "slides", revision: "1")
        fixture.upstream.addFile(course: 1, file: 1, filename: "b.pdf", value: "more", revision: "1")
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        _ = try await fixture.saveUnderOldName(filename, remoteID: fixture.remoteID(course: 1, file: 0, filename: filename))
        try FileManager.default.moveItem(at: fixture.root.appending(path: "Course 1/Lezioni"), to: fixture.root.appending(path: "Course 1/Mie slide"))
        fixture.upstream.resetDownloadCount()

        _ = try await fixture.synchronize(targets: [fixture.targets[0]])

        #expect(fixture.upstream.downloadCount == 0)
        #expect(try await fixture.database.modulePathOverrides(rootID: fixture.rootID).map(\.localFolder) == ["Mie slide"])
    }

    @Test func aLongNameSavedWithoutItsExtensionIsKnownUnderALegacyID() async throws {
        let fixture = try await Fixture(filesPerCourse: 0)
        defer { fixture.remove() }
        let filename = String(repeating: "a", count: 120) + ".pdf"
        fixture.upstream.addFile(course: 1, file: 0, filename: filename, value: "slides", revision: "1")
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let remoteID = fixture.remoteID(course: 1, file: 0, filename: filename), legacyID = fixture.legacyRemoteID(course: 1, file: 0)
        let old = try await fixture.saveUnderOldName(filename, remoteID: remoteID, as: legacyID)
        fixture.upstream.resetDownloadCount()

        _ = try await fixture.synchronize(targets: [fixture.targets[0]])

        #expect(fixture.upstream.downloadCount == 0)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: legacyID) == nil)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID)?.relativePath == old)
    }

    @Test func ghostBaselineWithNoLocalFileDoesNotStealAFreshFilesName() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let ghostDestination = try RelativePath("Course 1/Lezioni/0.txt")
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(
            remoteID: "1:100:/webservice/pluginfile.php/1/ghost.txt",
            relativePath: ghostDestination,
            sha256: String(repeating: "0", count: 64),
            remoteRevision: "0"
        ))

        let result = try await fixture.synchronize(targets: [fixture.targets[0]])

        #expect(result.installed == courseFiles)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: ghostDestination.value).path))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lezioni/0 (1).txt").path))
    }

    @Test func secondRunWithNothingChangedDoesNotHashAnyFile() async throws {
        // Two files in each of two courses exercise both levels of the unchanged pass (#960).
        let fixture = try await Fixture(filesPerCourse: 2)
        defer { fixture.remove() }
        let first = try await fixture.synchronize()
        #expect(first.installed == 4)
        // Downloads are hashed by the downloader while it receives them (#250), so the first run
        // no longer moves `hashCount`. Prove the counter is live instead: inspecting one installed
        // file must hash it. Then the second run must add nothing on top of that.
        let baseline = try #require(await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0)))
        let hashesBeforeProbe = await fixture.coordinator.fileStore.hashCount
        _ = try await fixture.coordinator.fileStore.inspect(baseline.relativePath)
        let hashesAfterFirstRun = await fixture.coordinator.fileStore.hashCount
        #expect(hashesAfterFirstRun > hashesBeforeProbe)

        let second = try await fixture.synchronize()

        #expect(second.total == 0)
        #expect(await fixture.coordinator.fileStore.hashCount == hashesAfterFirstRun)
    }

    @Test func syncedPathReplacedByDirectoryDoesNotAbortTheRun() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let remoteID = fixture.remoteID(course: 1, file: 0)
        let baseline = try #require(await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID))
        let destination = fixture.root.appending(path: baseline.relativePath.value)
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        fixture.upstream.setFile(course: 1, file: 1, value: "remote update", revision: "2")

        let result = try await fixture.synchronize(targets: [target])

        #expect(result.total == 2)
        #expect(result.updated == 1)
        #expect(result.failures == 1)
        #expect(try destination.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID) == baseline)
    }

    @Test func duplicateLogicalRemoteIDsAreNotInstalled() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try #require(await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0)))
        let destination = fixture.root.appending(path: baseline.relativePath.value)
        try FileManager.default.removeItem(at: destination)
        fixture.upstream.addFile(course: 1, file: 100, filename: "0.txt", value: "newcomer", revision: "1")

        let result = try await fixture.synchronize(targets: [target])
        #expect(result.total == 0)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0))?.relativePath == baseline.relativePath)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lezioni/0 (1).txt").path))
    }

    @Test func changedLocalAndRemoteFileConflictsAtTrackedLegacyDestination() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let remoteID = fixture.remoteID(course: 1, file: 0)
        let baseline = try #require(await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID))
        let legacyPath = try RelativePath("Course 1/legacy/0.txt")
        let legacyURL = fixture.root.appending(path: legacyPath.value)
        try FileManager.default.createDirectory(at: legacyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("local edit".utf8).write(to: legacyURL)
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(
            remoteID: remoteID,
            relativePath: legacyPath,
            sha256: baseline.sha256,
            remoteRevision: baseline.remoteRevision
        ))
        fixture.upstream.setFile(course: 1, file: 0, value: "remote edit", revision: "2")

        let result = try await fixture.synchronize(targets: [fixture.targets[0]])
        let conflict = try #require(await fixture.database.conflicts(rootID: fixture.rootID).first)

        #expect(result.conflicts == 1)
        #expect(conflict.relativePath == legacyPath)
        #expect(try Data(contentsOf: legacyURL) == Data("local edit".utf8))
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID)?.relativePath == legacyPath)
    }

    @Test func duplicateTrackedDestinationsFailBeforeDownloading() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let sharedPath = try RelativePath("Course 1/shared.txt")
        for file in 0...1 {
            try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(
                remoteID: fixture.remoteID(course: 1, file: file),
                relativePath: sharedPath,
                sha256: String(repeating: "0", count: 64),
                remoteRevision: "0"
            ))
        }

        await #expect(throws: SyncDatabaseError.execution) {
            try await fixture.synchronize(targets: [fixture.targets[0]])
        }
        #expect(fixture.upstream.downloadCount == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: sharedPath.value).path))
    }

    /// Publish one batch for the courses read. An empty batch or cancellation before the
    /// contents are read produces no callback.
    @Test func linkedContentIsReportedOncePerRunForTheCoursesRead() async throws {
        let fixture = try await Fixture(courses: 3)
        defer { fixture.remove() }
        let calls = OSAllocatedUnfairLock(initialState: [[Int64: RemoteCourseLinks]]())
        func coordinator() throws -> SyncCoordinator {
            try SyncCoordinator(rootID: fixture.rootID, rootURL: fixture.root, database: fixture.database, gate: fixture.gate, apiClient: fixture.client, downloader: fixture.downloader, fileStore: fixture.fileStore,
                                linkedContent: { batch in calls.withLock { $0.append(batch) } })
        }
        let first = fixture.targets[0], second = fixture.targets[1], third = fixture.targets[2]
        // A server error for one course is that course's problem (a 401/403 would abort the whole run).
        fixture.upstream.failContents(course: third.courseID, status: 503)
        _ = try await coordinator().synchronize(targets: [first, second, third], token: "test-token", mode: .manual, networkAccess: .unrestricted) { _ in }
        let seen = calls.withLock { $0 }
        #expect(seen.count == 1)
        #expect(seen.first.map { Set($0.keys) } == [first.courseID, second.courseID], "the course that failed is absent")
        #expect(seen.first?[first.courseID]?.isComplete == true)

        // Every course refused with a site-level error: the run throws and reports nothing.
        calls.withLock { $0 = [] }
        fixture.upstream.failContents(course: first.courseID, status: 503)
        fixture.upstream.failContents(course: second.courseID, status: 502)
        await #expect(throws: (any Error).self) {
            try await coordinator().synchronize(targets: [first, second], token: "test-token", mode: .manual, networkAccess: .unrestricted) { _ in }
        }
        #expect(calls.withLock { $0 }.isEmpty)

        // Cancelled before the contents are read: nothing is reported either.
        fixture.upstream.restoreContents(course: first.courseID)
        fixture.upstream.restoreContents(course: second.courseID)
        fixture.upstream.restoreContents(course: third.courseID)
        let run = try coordinator()
        let task = Task { () throws -> SyncProgress in
            while !Task.isCancelled { await Task.yield() }
            return try await run.synchronize(targets: [first, second], token: "test-token", mode: .manual, networkAccess: .unrestricted) { _ in }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(calls.withLock { $0 }.isEmpty)
    }

    /// Course links come from the contents response, independent of file downloads (#918).
    /// Moving publication to the success path would lose this batch.
    @Test func linkedContentIsReportedEvenWhenADownloadFailsAuthorization() async throws {
        let fixture = try await Fixture(courses: 1, filesPerCourse: 1)
        defer { fixture.remove() }
        fixture.upstream.setStatus(course: 1, file: 0, status: 401)
        let calls = OSAllocatedUnfairLock(initialState: [[Int64: RemoteCourseLinks]]())
        let coordinator = try SyncCoordinator(
            rootID: fixture.rootID, rootURL: fixture.root, database: fixture.database, gate: fixture.gate,
            apiClient: fixture.client, downloader: fixture.downloader, fileStore: fixture.fileStore,
            linkedContent: { batch in calls.withLock { $0.append(batch) } }
        )
        await #expect(throws: WeBeepAPIError.transport(401)) {
            try await coordinator.synchronize(targets: fixture.targets, token: "test-token", mode: .manual, networkAccess: .unrestricted) { _ in }
        }
        let seen = calls.withLock { $0 }
        #expect(seen.count == 1)
        #expect(seen.first?[1]?.isComplete == true)
    }

    @Test func cancellationInterruptsAStalledForbiddenTokenCheck() async throws {
        let fixture = try await Fixture(courses: 1, filesPerCourse: 1)
        defer { fixture.upstream.releaseAnswer(); fixture.remove() }
        fixture.upstream.setStatus(course: 1, file: 0, status: 403)
        let (held, signal) = AsyncStream<Void>.makeStream()
        fixture.upstream.holdAnswer("validation", onHold: { signal.yield() })
        let task = Task {
            defer { signal.finish() }
            return try await fixture.synchronize()
        }
        for await _ in held { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(fixture.upstream.validationCount == 1)
        #expect(try await fixture.database.baselines(rootID: fixture.rootID).isEmpty)
        #expect(fixture.stagingFiles().isEmpty)
    }

    @Test func aThrottleAfterForbiddenFilesStillStopsTheRun() async throws {
        let fixture = try await Fixture(courses: 1, filesPerCourse: 3)
        defer { fixture.remove() }
        fixture.upstream.setStatus(course: 1, file: 0, status: 403)
        fixture.upstream.setStatus(course: 1, file: 1, status: 403)
        fixture.upstream.setStatus(course: 1, file: 2, status: 429)
        fixture.upstream.setRetryAfter("120")
        await #expect(throws: WeBeepAPIError.throttled(ServerThrottle(status: 429, retryAfter: 120))) {
            try await fixture.synchronize(mode: .automatic)
        }
        #expect(fixture.upstream.validationCount == 1)
        #expect(fixture.stagingFiles().isEmpty)
    }

    @Test func expiredTokenDoesNotStartReplacementDownloads() async throws {
        let fixture = try await Fixture(courses: 1, filesPerCourse: 12)
        defer { fixture.remove() }
        for index in 0..<12 { fixture.upstream.setStatus(course: 1, file: index, status: 403) }
        fixture.upstream.tokenIsValid = false
        await #expect(throws: WeBeepAPIError.invalidToken) { try await fixture.synchronize() }
        #expect(fixture.upstream.validationCount == 1)
        #expect(fixture.upstream.downloadCount <= SyncCoordinatorMode.manual.downloadConcurrency)
        #expect(fixture.stagingFiles().isEmpty)
    }

    @Test func cancellationLeavesNoBaselineOrStagingArtifacts() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.setFile(course: 1, file: 0, value: String(repeating: "x", count: 65_536), revision: "2")
        fixture.upstream.holdDownloads = true
        let task = Task { try await fixture.synchronize(targets: [fixture.targets[0]]) }
        try await fixture.upstream.waitForDownloads(1)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await fixture.database.baselines(rootID: fixture.rootID).isEmpty)
        #expect(fixture.stagingFiles().isEmpty)
    }

    @Test func downloadConcurrencyIsBoundedAndProgressIsMonotonic() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.holdDownloads = true
        let recorder = ProgressRecorder()
        let task = Task {
            try await fixture.coordinator.synchronize(targets: [fixture.targets[0]], token: "test-token", mode: .manual, networkAccess: .unrestricted) { update in recorder.append(update) }
        }
        try await fixture.upstream.waitForDownloads(3)
        fixture.upstream.releaseDownloads()
        let summary = try await task.value
        let progress = recorder.values
        #expect(fixture.upstream.maximumActiveDownloads == 3)
        // Byte samples can repeat the current file count. Every file still advances it in order.
        var completedCounts: [Int] = []
        for update in progress where completedCounts.last != update.completed {
            completedCounts.append(update.completed)
        }
        #expect(completedCounts.drop(while: { $0 == 0 }).elementsEqual(1...courseFiles))
        #expect(progress.allSatisfy { $0.perCourse.isEmpty })
        #expect(progress.last?.completed == progress.last?.total)
        #expect(summary.perCourse.count == 1)
    }

    @Test func cancellationDuringStagingPreservesExistingFileAndBaseline() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let remoteID = fixture.remoteID(course: 1, file: 0)
        let baseline = try #require(await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID))
        let destination = fixture.root.appending(path: baseline.relativePath.value)
        let original = try Data(contentsOf: destination)
        fixture.upstream.setFile(course: 1, file: 0, value: String(repeating: "x", count: 65_536), revision: "2")
        fixture.upstream.holdDownloads = true

        let task = Task { try await fixture.synchronize(targets: [fixture.targets[0]]) }
        try await fixture.upstream.waitForDownloads(1)
        #expect(!fixture.stagingFiles().isEmpty)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try Data(contentsOf: destination) == original)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: remoteID) == baseline)
        #expect(fixture.stagingFiles().isEmpty)
    }

    @Test func missingRootAndConcurrentRunsDoNotMutateState() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.holdDownloads = true
        let first = Task { try await fixture.synchronize(targets: [fixture.targets[0]]) }
        try await fixture.upstream.waitForDownloads(1)
        await #expect(throws: RootOperationGateError.self) { try await fixture.synchronize(targets: [fixture.targets[0]], mode: .automatic) }
        first.cancel()
        _ = try? await first.value

        if onWindows { // the store holds its root: nobody can take it away
            #expect(throws: (any Error).self) { try FileManager.default.removeItem(at: fixture.root) }
            #expect(FileManager.default.fileExists(atPath: fixture.root.path))
            return
        }
        try FileManager.default.removeItem(at: fixture.root)
        await #expect(throws: FileStoreError.self) { try await fixture.synchronize(targets: [fixture.targets[0]]) }
        #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
    }

    /// Proves that an automatic run with "Risparmio dati" on asks macOS to keep its downloads off a
    /// phone hotspot and Low Data Mode networks: if the Mac moves to one midway, the next download
    /// is refused instead of spending the user's data. Guards against `.dataSaver` losing its
    /// limits, or the coordinator ignoring the access it is given.
    @Test func automaticSyncWithDataSaverDownloadsOnlyOverUnlimitedNetworks() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]], mode: .automatic, networkAccess: .dataSaver)
        #expect(fixture.upstream.downloadCount > 0)
        #expect(fixture.upstream.downloadNetworkAccess == [RecordedNetworkAccess(expensive: false, constrained: false)])
    }

    /// Proves that the course listing of a Data Saver run is not limited, only its downloads: the
    /// listing is small, and limiting it would turn a hotspot into a false "Connessione assente"
    /// before the app could tell it apart. Guards against the limits spreading to Moodle calls.
    @Test func automaticSyncWithDataSaverReadsCourseContentsOverAnyNetwork() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]], mode: .automatic, networkAccess: .dataSaver)
        #expect(fixture.upstream.contentsNetworkAccess == [RecordedNetworkAccess(expensive: true, constrained: true)])
    }

    /// Proves that with "Risparmio dati" off (the default) an automatic run downloads over any
    /// network, hotspot included, like a manual one. Guards against the automatic mode quietly
    /// restricting downloads on its own again, which is what showed users a false
    /// "Connessione assente" on a hotspot.
    @Test func automaticSyncWithoutDataSaverDownloadsOverAnyNetwork() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]], mode: .automatic, networkAccess: .unrestricted)
        #expect(fixture.upstream.downloadCount > 0)
        #expect(fixture.upstream.downloadNetworkAccess == [RecordedNetworkAccess(expensive: true, constrained: true)])
    }

    // A course whose contents Moodle refuses (unenrolled, hidden or restricted course) must not
    // stop every other selected course from syncing.
    @Test(arguments: [SyncCoordinatorMode.manual, .automatic])
    func oneRejectedCourseDoesNotAbortTheOtherCourses(_ mode: SyncCoordinatorMode) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.rejectContents(course: 2)

        let result = try await fixture.synchronize(targets: [fixture.targets[0], fixture.targets[1]], mode: mode)

        #expect(result.added == courseFiles)
        #expect(result.failures == 1)
        #expect(result.failedCourses == 1)
        let failed = try #require(result.perCourse.first { $0.courseID == 2 })
        #expect(failed.courseFailure == "Corso non accessibile su Moodle.")
        #expect(failed.courseFolder == "Course 2")
        #expect(fixture.upstream.downloadCount == courseFiles)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lezioni/0.txt").path))
    }

    @Test func adoptsACourseFolderThatAlreadyExistedSoItCanBeRenamedLater() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.root.appending(path: "Course 1"), withIntermediateDirectories: true)

        _ = try await fixture.synchronize(targets: [fixture.targets[0]])

        let scope = try #require(await fixture.database.scope(rootID: fixture.rootID, courseID: 1))
        let identity = try await FileStore(root: fixture.root).topLevelDirectoryIdentity("Course 1")
        #expect(scope.managedDirectory != nil)
        #expect(scope.managedDirectory == identity)
        let renamer = CourseFolderRenamer(database: fixture.database, fileStore: try FileStore(root: fixture.root), gate: fixture.gate)
        try await renamer.rename(rootID: fixture.rootID, courseID: 1, from: "Course 1", to: "Renamed")
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "Renamed/Lezioni/0.txt").path))
    }

    @Test func repairsALegacyScopeSavedWithoutAFolder() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try await fixture.database.upsertScope(SyncScope(rootID: fixture.rootID, courseID: 1, displayName: "Course 1", localFolder: "", enabled: true))

        _ = try await fixture.synchronize(targets: [fixture.targets[0]])

        let scope = try #require(await fixture.database.scope(rootID: fixture.rootID, courseID: 1))
        #expect(scope.localFolder == "Course 1")
        #expect(scope.managedDirectory == (try await FileStore(root: fixture.root).topLevelDirectoryIdentity("Course 1")))
    }

    @Test func doesNotReplaceTheIdentityOfAnAlreadyManagedFolder() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let recorded = DirectoryIdentity(device: 1, inode: 2)
        try await fixture.database.upsertScope(SyncScope(rootID: fixture.rootID, courseID: 1, displayName: "Course 1", localFolder: "Course 1", enabled: true, managedDirectory: recorded))
        try FileManager.default.createDirectory(at: fixture.root.appending(path: "Course 1"), withIntermediateDirectories: true)

        _ = try await fixture.synchronize(targets: [fixture.targets[0]])

        #expect(try await fixture.database.scope(rootID: fixture.rootID, courseID: 1)?.managedDirectory == recorded)
    }

    @Test func rejectedCourseIsReportedEvenWhenEverythingElseIsUnchanged() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        fixture.upstream.rejectContents(course: 2)

        let result = try await fixture.synchronize(targets: [fixture.targets[0], fixture.targets[1]])

        #expect(result.total == 0)
        #expect(result.failures == 1)
        #expect(result.perCourse.map(\.courseID) == [2])
    }

    @Test func everyCourseFailingWithAServerErrorStillReportsServiceUnavailable() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.failContents(course: 1, status: 503)
        fixture.upstream.failContents(course: 2, status: 502)

        await #expect(throws: WeBeepAPIError.transport(503)) {
            _ = try await fixture.synchronize(targets: [fixture.targets[0], fixture.targets[1]])
        }
    }

    @Test func everyCourseAnsweredByACaptivePortalIsAPlatformProblem() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.failContents(course: 1, status: 200)
        fixture.upstream.failContents(course: 2, status: 200)

        await #expect(throws: WeBeepAPIError.invalidResponse) {
            _ = try await fixture.synchronize(targets: [fixture.targets[0], fixture.targets[1]])
        }
    }

    @Test func everyCourseRefusedByMoodleIsReportedPerCourse() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.rejectContents(course: 1)
        fixture.upstream.rejectContents(course: 2)

        let result = try await fixture.synchronize(targets: [fixture.targets[0], fixture.targets[1]])

        #expect(result.failedCourses == 2)
        #expect(result.added == 0)
    }

    @Test func oneCourseWithAServerErrorDoesNotAbortTheOthers() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.failContents(course: 2, status: 503)

        let result = try await fixture.synchronize(targets: [fixture.targets[0], fixture.targets[1]])

        #expect(result.added == courseFiles)
        #expect(result.failedCourses == 1)
    }

    @Test func expiredTokenWhileReadingContentsStillStopsTheRun() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.rejectContents(course: 2, errorCode: "invalidtoken")

        await #expect(throws: WeBeepAPIError.invalidToken) {
            _ = try await fixture.synchronize(targets: [fixture.targets[0], fixture.targets[1]])
        }
    }

    @Test func manualSyncDownloadsOverAnyNetwork() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]], mode: .manual)
        #expect(fixture.upstream.downloadCount > 0)
        #expect(fixture.upstream.downloadNetworkAccess == [RecordedNetworkAccess(expensive: true, constrained: true)])
    }

    /// Proves that "Sincronizza ora" reads course contents over any network, metered hotspot and
    /// Low Data Mode included: the user asked for the run. Guards against a change that restricts
    /// the Moodle requests a manual run sends, the way downloads can be restricted.
    @Test func manualSyncReadsCourseContentsOverAnyNetwork() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]], mode: .manual)
        #expect(fixture.upstream.contentsRequestCount == 1)
        #expect(fixture.upstream.contentsNetworkAccess == [RecordedNetworkAccess(expensive: true, constrained: true)])
    }

    /// Proves that after a refused download in "Sincronizza ora", the token check that follows may
    /// use any network too. It is the one other Moodle request the coordinator sends, and the app
    /// tests cannot reach it: their controller downloads through a real session.
    @Test func manualSyncChecksTheTokenOverAnyNetwork() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.setStatus(course: 1, file: 0, status: 401)

        await #expect(throws: WeBeepAPIError.transport(401)) {
            try await fixture.synchronize(targets: [fixture.targets[0]], mode: .manual)
        }
        #expect(fixture.upstream.validationCount == 1)
        #expect(fixture.upstream.validationNetworkAccess == [RecordedNetworkAccess(expensive: true, constrained: true)])
    }

    // MARK: Following moves made on Moodle

    @Test func followsAModuleMovedToAnotherSectionWithoutDownloadingAgain() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])

        fixture.upstream.setSection(course: 1, name: "Lab 1")
        fixture.upstream.resetDownloadCount()
        let moved = try await fixture.synchronize(targets: [target])

        #expect(moved.moved == courseFiles)
        #expect(moved.added == 0 && moved.updated == 0 && moved.conflicts == 0)
        #expect(fixture.upstream.downloadCount == 0)
        let course = try #require(moved.perCourse.first { $0.courseID == 1 })
        #expect(course.courseFolder == "Course 1")
        #expect(course.movedItems.allSatisfy { $0.outcome == .moved && $0.folder == "Lab 1/Lezioni" })
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lab 1/Lezioni/0.txt").path))
        // The old module folder is removed once empty.
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lezioni").path))
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0))?.relativePath.value == "Course 1/Lab 1/Lezioni/0.txt")

        let again = try await fixture.synchronize(targets: [target])
        #expect(again.moved == 0 && again.total == 0 && again.perCourse.isEmpty)
    }

    @Test func followsARenamedModule() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])

        fixture.upstream.setModuleName(course: 1, name: "Lezioni 2026")
        let result = try await fixture.synchronize(targets: [target])

        #expect(result.moved == courseFiles)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lezioni 2026/2.txt").path))
    }

    @Test func aFileEditedLocallyStaysWhereTheUserLeftIt() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let edited = fixture.root.appending(path: "Course 1/Lezioni/0.txt")
        try Data("my notes".utf8).write(to: edited)

        fixture.upstream.setSection(course: 1, name: "Lab 1")
        let result = try await fixture.synchronize(targets: [target])

        #expect(result.moved == courseFiles - 1)
        #expect(try Data(contentsOf: edited) == Data("my notes".utf8))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lab 1/Lezioni/0.txt").path))
        let kept = try #require(result.perCourse.first?.movedItems.first { $0.id == fixture.remoteID(course: 1, file: 0) })
        #expect(kept.outcome == .keptEdited)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0))?.relativePath.value == "Course 1/Lezioni/0.txt")

        // Reported once, not on every later sync.
        let again = try await fixture.synchronize(targets: [target])
        #expect(again.perCourse.isEmpty)
        #expect(try Data(contentsOf: edited) == Data("my notes".utf8))
    }

    @Test func aFileWhoseNewPlaceIsTakenArrivesWithANumber() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("someone else's file", to: "Course 1/Lab 1/Lezioni/0.txt")

        fixture.upstream.setSection(course: 1, name: "Lab 1")
        fixture.upstream.resetDownloadCount()
        let result = try await fixture.synchronize(targets: [target])

        #expect(result.moved == courseFiles)
        #expect(fixture.upstream.downloadCount == 0)
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0.txt") == "someone else's file")
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0 (1).txt") == "x")
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0))?.relativePath.value == "Course 1/Lab 1/Lezioni/0 (1).txt")
        #expect(result.perCourse.first?.movedItems.first { $0.id == fixture.remoteID(course: 1, file: 0) }?.name == "0 (1).txt")
    }

    @Test func aDeletedFileMovedOntoAnotherTrackedFileGetsANumberInsteadOfSharingItsPath() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        // Another tracked file, with the same contents, already sits where Moodle will move 0.txt.
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 1", name: "Lezioni")
        fixture.upstream.addFile(course: 1, file: 700, filename: "0.txt", value: "x", revision: "1", module: 150)
        _ = try await fixture.synchronize(targets: [target])
        try FileManager.default.removeItem(at: fixture.root.appending(path: "Course 1/Lezioni/0.txt"))

        fixture.upstream.setSection(course: 1, name: "Lab 1")
        _ = try await fixture.synchronize(targets: [target])
        let again = try await fixture.synchronize(targets: [target])

        #expect(again.failures == 0)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0))?.relativePath.value == "Course 1/Lab 1/Lezioni/0 (1).txt")
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 700, module: 150, filename: "0.txt"))?.relativePath.value == "Course 1/Lab 1/Lezioni/0.txt")
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0 (1).txt") == "x")
    }

    @Test func aDeletedFileWhoseNewPlaceIsTakenIsDownloadedThereWithANumber() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        try FileManager.default.removeItem(at: fixture.root.appending(path: "Course 1/Lezioni/0.txt"))
        try fixture.write("someone else's file", to: "Course 1/Lab 1/Lezioni/0.txt")

        fixture.upstream.setSection(course: 1, name: "Lab 1")
        _ = try await fixture.synchronize(targets: [target])

        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0.txt") == "someone else's file")
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0 (1).txt") == "x")
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == nil)
    }

    @Test func filesTrackedByAnOlderVersionAreNotMovedRetroactively() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        // An older version tracked this file without recording where Moodle placed it, and Moodle
        // has since put the module in another section.
        let legacyPath = try RelativePath("Course 1/Lezioni/0.txt")
        let localURL = fixture.root.appending(path: legacyPath.value)
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: localURL)
        let store = try FileStore(root: fixture.root)
        guard case .present(let sha256) = try await store.inspect(legacyPath) else { Issue.record("missing local file"); return }
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(remoteID: fixture.remoteID(course: 1, file: 0), relativePath: legacyPath, sha256: sha256, remoteRevision: String(repeating: "a", count: 40), courseID: 1, moduleID: 100))
        fixture.upstream.setSection(course: 1, name: "Lab 1")

        let first = try await fixture.synchronize(targets: [target])
        let second = try await fixture.synchronize(targets: [target])

        #expect(first.moved == 0 && second.moved == 0)
        #expect(FileManager.default.fileExists(atPath: localURL.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lab 1/Lezioni/0.txt").path))
        #expect(try await fixture.database.remotePlacements(rootID: fixture.rootID)[fixture.remoteID(course: 1, file: 0)] == RemotePlacement(sectionName: "Lab 1", moduleName: "Lezioni", isSingleFileResource: false))

        // From then on, moves are followed.
        fixture.upstream.setSection(course: 1, name: "Lab 2")
        let third = try await fixture.synchronize(targets: [target])
        #expect(third.moved == courseFiles)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lab 2/Lezioni/0.txt").path))
    }

    @Test func aMoveInterruptedAfterTheRenameIsCompletedWithoutDownloading() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        // The file already reached its new place, but the crash came before the baseline followed.
        let newURL = fixture.root.appending(path: "Course 1/Lab 1/Lezioni/0.txt")
        try FileManager.default.createDirectory(at: newURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: fixture.root.appending(path: "Course 1/Lezioni/0.txt"), to: newURL)

        fixture.upstream.setSection(course: 1, name: "Lab 1")
        fixture.upstream.resetDownloadCount()
        let result = try await fixture.synchronize(targets: [target])

        #expect(fixture.upstream.downloadCount == 0)
        #expect(result.conflicts == 0)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0))?.relativePath.value == "Course 1/Lab 1/Lezioni/0.txt")
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1/Lezioni/0.txt").path))
    }

    @Test func aFileWithAnOpenConflictWaitsUntilTheConflictIsResolved() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let path = fixture.root.appending(path: "Course 1/Lezioni/0.txt")
        try Data("local edit".utf8).write(to: path)
        fixture.upstream.setFile(course: 1, file: 0, value: "remote update", revision: "2")
        let conflicted = try await fixture.synchronize(targets: [target])
        #expect(conflicted.conflicts == 1)

        fixture.upstream.setSection(course: 1, name: "Lab 1")
        let result = try await fixture.synchronize(targets: [target])

        #expect(result.moved == courseFiles - 1)
        #expect(result.perCourse.first?.movedItems.contains { $0.id == fixture.remoteID(course: 1, file: 0) } == false)
        #expect(try Data(contentsOf: path) == Data("local edit".utf8))
    }

    // MARK: Choices in Conflicts for files Moodle moved or removed

    @Test func anEditedFileMovedOnMoodleWaitsInConflictsAndMovesOnlyWhenChosen() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let id = fixture.remoteID(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my notes", to: "Course 1/Lezioni/0.txt")
        fixture.upstream.setSection(course: 1, name: "Lab 1")
        _ = try await fixture.synchronize(targets: [target])

        let change = try #require(try await fixture.change(for: id))
        #expect(change.kind == .moved)
        #expect(change.isLocallyModified)
        #expect(change.relativePath.value == "Course 1/Lezioni/0.txt")
        #expect(change.targetPath?.value == "Course 1/Lab 1/Lezioni/0.txt")

        #expect(try await fixture.resolve(change, .moveMine) == .done(try RelativePath("Course 1/Lab 1/Lezioni/0.txt")))
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0.txt") == "my notes")
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == nil)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id)?.relativePath.value == "Course 1/Lab 1/Lezioni/0.txt")
        #expect(try await fixture.changes().isEmpty)

        fixture.upstream.resetDownloadCount()
        let after = try await fixture.synchronize(targets: [target])
        #expect(after.perCourse.isEmpty && fixture.upstream.downloadCount == 0)
        #expect(try await fixture.changes().isEmpty)
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0.txt") == "my notes")
    }

    @Test func leaveHereKeepsFollowingTheFileWhereItIs() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let id = fixture.remoteID(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my notes", to: "Course 1/Lezioni/0.txt")
        fixture.upstream.setSection(course: 1, name: "Lab 1")
        _ = try await fixture.synchronize(targets: [target])

        let change = try #require(try await fixture.change(for: id))
        #expect(try await fixture.resolve(change, .leaveHere) == .done(nil))
        let after = try await fixture.synchronize(targets: [target])

        #expect(after.perCourse.isEmpty)
        #expect(try await fixture.changes().isEmpty)
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == "my notes")
        // The teacher's next update reaches the file where the user left it, as a conflict.
        fixture.upstream.setFile(course: 1, file: 0, value: "teacher update", revision: "2")
        let updated = try await fixture.synchronize(targets: [target])
        #expect(updated.conflicts == 1)
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == "my notes")
    }

    @Test func anEntryClosesByItselfWhenMoodleMovesTheFileBack() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my notes", to: "Course 1/Lezioni/0.txt")
        fixture.upstream.setSection(course: 1, name: "Lab 1")
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await fixture.changes().count == 1)

        fixture.upstream.setSection(course: 1, name: "Materiali")
        let back = try await fixture.synchronize(targets: [target])

        #expect(try await fixture.changes().isEmpty)
        #expect(back.moved == courseFiles - 1)
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == "my notes")
    }

    @Test func aSyncWithAnEntryAlreadyOpenReadsNoFile() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my notes", to: "Course 1/Lezioni/0.txt")
        fixture.upstream.removeFile(course: 1, file: 1)
        fixture.upstream.setSection(course: 1, name: "Lab 1")
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await fixture.changes().count == 2)

        let before = await fixture.fileStore.hashCount
        _ = try await fixture.synchronize(targets: [target])
        #expect(await fixture.fileStore.hashCount == before)
        #expect(try await fixture.changes().count == 2)
    }

    @Test func movingMyVersionOntoATakenPlaceGivesItANumber() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my notes", to: "Course 1/Lezioni/0.txt")
        fixture.upstream.setSection(course: 1, name: "Lab 1")
        _ = try await fixture.synchronize(targets: [target])
        let change = try #require(try await fixture.change(for: fixture.remoteID(course: 1, file: 0)))
        try fixture.write("someone else's file", to: "Course 1/Lab 1/Lezioni/0.txt")

        #expect(try await fixture.resolve(change, .moveMine) == .done(try RelativePath("Course 1/Lab 1/Lezioni/0 (1).txt")))
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0.txt") == "someone else's file")
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0 (1).txt") == "my notes")
    }

    @Test func anActionOnAFileChangedSinceItWasShownDoesNothing() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let id = fixture.remoteID(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my notes", to: "Course 1/Lezioni/0.txt")
        fixture.upstream.setSection(course: 1, name: "Lab 1")
        _ = try await fixture.synchronize(targets: [target])
        let shown = try #require(try await fixture.change(for: id))
        try fixture.write("more notes", to: "Course 1/Lezioni/0.txt")

        #expect(try await fixture.resolve(shown, .moveMine) == .fileChanged)
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == "more notes")
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0.txt") == nil)

        // The entry now shows the current contents, and the choice works on them.
        let refreshed = try #require(try await fixture.change(for: id))
        #expect(refreshed.localSHA256 != shown.localSHA256)
        #expect(try await fixture.resolve(refreshed, .moveMine) == .done(try RelativePath("Course 1/Lab 1/Lezioni/0.txt")))
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0.txt") == "more notes")
    }

    @Test func aFileRemovedFromMoodleIsNeverDeletedAndCanGoToTheTrash() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let id = fixture.remoteID(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        fixture.upstream.removeFile(course: 1, file: 0)

        _ = try await fixture.synchronize(targets: [target])
        let change = try #require(try await fixture.change(for: id))
        #expect(change.kind == .removed && !change.isLocallyModified)
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == "x")
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await fixture.change(for: id)?.id == change.id)

        #expect(try await fixture.resolve(change, .trash) == .done(nil))
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == nil)
        #expect(fixture.trashedFiles() == ["0.txt"])
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id) == nil)
        #expect(try await fixture.changes().isEmpty)
    }

    /// A file that Moodle no longer lists, or lists again elsewhere, cannot be read now: on Windows it is open in Word.
    /// The other files still sync, nothing is downloaded beside it, and the next sync asks or moves. The run used to
    /// fail for every course.
    @Test(.enabled(if: onWindows || geteuid() != 0, "root reads every file"), arguments: [false, true])
    func anUnreadableFileThatLeftMoodleDoesNotStopTheSync(uploadedAgain: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "c", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        fixture.upstream.removeFile(course: 1, file: 500)
        if uploadedAgain {
            fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        }
        fixture.upstream.addFile(course: 1, file: 502, filename: "new.txt", value: "new", revision: "1")

        let result = try await whileUnreadable(fixture.root.appending(path: "Course 1/Lezioni/es.txt")) {
            try await fixture.synchronize(targets: [target])
        }
        #expect(result.added == 1 && result.failures == 0)
        #expect(fixture.contents("Course 1/Lezioni/new.txt") == "new")
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == nil)
        #expect(try await fixture.changes().isEmpty)

        let next = try await fixture.synchronize(targets: [target])
        if uploadedAgain {
            #expect(next.moved == 1)
            #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "exercise")
        } else {
            #expect(try await fixture.change(for: fixture.remoteID(course: 1, file: 500, filename: "es.txt"))?.kind == .removed)
        }
    }

    /// The student saves in Word while the new copy waits: the edit stays, and the next sync asks.
    @Test(.enabled(if: onWindows || geteuid() != 0, "root reads every file"))
    func anEditMadeWhileTheNewCopyWaitsIsKept() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "c", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        _ = try await whileUnreadable(fixture.root.appending(path: "Course 1/Lezioni/es.txt")) {
            try await fixture.synchronize(targets: [target])
        }
        try fixture.write("my solution", to: "Course 1/Lezioni/es.txt")

        #expect(try await fixture.synchronize(targets: [target]).added == 1)
        #expect(fixture.contents("Course 1/Lezioni/es.txt") == "my solution")
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "exercise")
        #expect(try await fixture.change(for: fixture.remoteID(course: 1, file: 500, filename: "es.txt"))?.kind == .reuploaded)
    }

    /// #182: on a volume without hard links (exFAT/FAT, some network or FileProvider folders)
    /// "Sposta nel Cestino" failed on every attempt. Proves the choice now completes there, with
    /// the file in the Trash and the entry closed. Fails if the fallback is removed (the resolver
    /// throws) or if it trashes something other than the user's file.
    @Test func aRemovedFileCanGoToTheTrashOnAVolumeWithoutHardLinks() async throws {
        let fixture = try await Fixture(hardLink: { _, _, _, _ in ENOTSUP })
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let id = fixture.remoteID(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        fixture.upstream.removeFile(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        let change = try #require(try await fixture.change(for: id))

        #expect(try await fixture.resolve(change, .trash) == .done(nil))
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == nil)
        #expect(fixture.trashedFiles() == ["0.txt"])
        #expect(try await fixture.changes().isEmpty)
    }

    @Test func aKeptFileIsTrackedAgainIfItReturnsUnchangedAndConflictsOtherwise() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        fixture.upstream.removeFile(course: 1, file: 0)
        fixture.upstream.removeFile(course: 1, file: 1)
        // Two removed files with the same contents are not taken for one re-uploaded file.
        _ = try await fixture.synchronize(targets: [target])
        for change in try await fixture.changes() {
            #expect(change.kind == .removed)
            #expect(try await fixture.resolve(change, .keep) == .done(nil))
        }
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0)) == nil)
        try fixture.write("mine now", to: "Course 1/Lezioni/1.txt")

        fixture.upstream.addFile(course: 1, file: 0, filename: "0.txt", value: "x", revision: "1")
        fixture.upstream.addFile(course: 1, file: 1, filename: "1.txt", value: "x", revision: "1")
        let back = try await fixture.synchronize(targets: [target])

        #expect(back.conflicts == 1)
        #expect(fixture.contents("Course 1/Lezioni/1.txt") == "mine now")
        #expect(fixture.contents("Course 1/Lezioni/0 (1).txt") == nil && fixture.contents("Course 1/Lezioni/1 (1).txt") == nil)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0))?.relativePath.value == "Course 1/Lezioni/0.txt")
        #expect(try await fixture.changes().isEmpty)
    }

    @Test func aRemovedEntryClosesWhenTheFileReturnsOrTheUserDeletesIt() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        fixture.upstream.removeFile(course: 1, file: 0)
        fixture.upstream.removeFile(course: 1, file: 1)
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await fixture.changes().count == 2)

        // A module hidden for a while comes back; the other file the user deleted.
        fixture.upstream.addFile(course: 1, file: 0, filename: "0.txt", value: "x", revision: "1")
        try FileManager.default.removeItem(at: fixture.root.appending(path: "Course 1/Lezioni/1.txt"))
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])

        #expect(try await fixture.changes().isEmpty)
        #expect(fixture.upstream.downloadCount == 0)
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == "x")
    }

    @Test func nothingIsReportedRemovedFromAModuleWithAnUnreadableEntry() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        fixture.upstream.removeFile(course: 1, file: 0)
        fixture.upstream.addMalformedEntry(course: 1)

        _ = try await fixture.synchronize(targets: [target])

        #expect(try await fixture.changes().isEmpty)
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == "x")
    }

    @Test func filesRemovedBeforeUpdatingAreListedButUnattributedOnesAreNot() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        // Left behind by an older version: one knows its course, one does not.
        try fixture.write("old", to: "Course 1/Lezioni/old.txt")
        try fixture.write("older", to: "Course 1/older.txt")
        guard case .present(let oldSHA) = try await fixture.fileStore.inspect(try RelativePath("Course 1/Lezioni/old.txt")),
              case .present(let olderSHA) = try await fixture.fileStore.inspect(try RelativePath("Course 1/older.txt")) else { Issue.record("missing file"); return }
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(remoteID: "1:100:/:old.txt", relativePath: try RelativePath("Course 1/Lezioni/old.txt"), sha256: oldSHA, remoteRevision: "1:3", courseID: 1, moduleID: 100))
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(remoteID: "1:100:/webservice/pluginfile.php/older.txt", relativePath: try RelativePath("Course 1/older.txt"), sha256: olderSHA, remoteRevision: "1:5"))

        _ = try await fixture.synchronize(targets: [target])

        let changes = try await fixture.changes()
        #expect(changes.map(\.remoteID) == ["1:100:/:old.txt"])
        #expect(changes.first?.kind == .removed)
    }

    @Test func anUneditedFileUploadedAgainElsewhereIsMovedNotDownloaded() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "c", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.contents("Course 1/Lezioni/es.txt") == "exercise")

        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        fixture.upstream.resetDownloadCount()
        let result = try await fixture.synchronize(targets: [target])

        let newID = fixture.remoteID(course: 1, file: 501, module: 150, filename: "es.txt")
        #expect(fixture.upstream.downloadCount == 0)
        #expect(result.moved == 1)
        #expect(result.perCourse.first?.movedItems.first?.id == newID)
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "exercise")
        #expect(fixture.contents("Course 1/Lezioni/es.txt") == nil)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: newID)?.relativePath.value == "Course 1/Lab 0/Esercizi/es.txt")
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 500, filename: "es.txt")) == nil)
        #expect(try await fixture.changes().isEmpty)
    }

    @Test(arguments: [false, true])
    func aNewMaterialUsesANumberBesideAnUntrackedLocalFile(sameContents: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let path = "Course 1/Lezioni/0.txt"
        try fixture.write(sameContents ? "x" : "my file", to: path)
        let result = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(result.conflicts == 0)
        #expect(result.added == courseFiles)
        #expect(fixture.contents(path) == (sameContents ? "x" : "my file"))
        #expect(fixture.contents("Course 1/Lezioni/0 (1).txt") == "x")
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 0))?.relativePath.value == "Course 1/Lezioni/0 (1).txt")
    }

    @Test func aModifiedReuploadUsesANumberBesideAnUntrackedLocalFile() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "c", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my solution", to: "Course 1/Lezioni/es.txt")
        try fixture.write("unrelated", to: "Course 1/Lab 0/Esercizi/es.txt")
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        let result = try await fixture.synchronize(targets: [target])
        #expect(result.conflicts == 0)
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "unrelated")
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es (1).txt") == "exercise")
        #expect(try await fixture.change(for: fixture.remoteID(course: 1, file: 500, filename: "es.txt"))?.targetPath?.value == "Course 1/Lab 0/Esercizi/es (1).txt")
    }

    @Test(arguments: ["missing", "directory", "symlink", "samePath", "edited"])
    func trashingAReuploadRequiresASeparateRegularTwin(_ state: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let hash = String(repeating: "f", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        try fixture.write("my solution", to: "Course 1/Lezioni/es.txt")
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let change = try #require(try await fixture.change(for: fixture.remoteID(course: 1, file: 500, filename: "es.txt")))
        let twinID = try #require(change.newRemoteID)
        let twin = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: twinID))
        let twinURL = fixture.root.appending(path: twin.relativePath.value)
        if state == "samePath" {
            try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(remoteID: twinID, relativePath: change.relativePath, sha256: twin.sha256, remoteRevision: twin.remoteRevision, courseID: twin.courseID, moduleID: twin.moduleID))
        } else if state == "edited" {
            try fixture.write("edited new copy", to: twin.relativePath.value)
        } else {
            try FileManager.default.removeItem(at: twinURL)
            if state == "directory" { try FileManager.default.createDirectory(at: twinURL, withIntermediateDirectories: false) }
            if state == "symlink" { try FileManager.default.createSymbolicLink(at: twinURL, withDestinationURL: fixture.root.appending(path: change.relativePath.value)) }
        }
        let outcome = try await fixture.resolve(change, .trash)
        #expect(outcome == (state == "edited" ? .done(nil) : .newCopyUnavailable))
        if state == "edited" {
            #expect(fixture.contents(twin.relativePath.value) == "edited new copy")
            #expect(fixture.trashedFiles() == ["es.txt"])
        } else {
            #expect(fixture.contents(change.relativePath.value) == "my solution")
            #expect(fixture.trashedFiles().isEmpty)
            #expect(try await fixture.change(for: change.remoteID) != nil)
        }
    }

    @Test func aLateArrivalDuringReuploadGetsANumberWithoutAdoptingTheArrival() async throws {
        let fixture = try await Fixture { root, _, destination in
            guard destination.value == "Course 1/Lab 0/Esercizi/es.txt" else { return }
            try FileManager.default.createDirectory(at: root.appending(path: destination.value).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("late arrival".utf8).write(to: root.appending(path: destination.value))
        }
        defer { fixture.remove() }
        let hash = String(repeating: "f", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        fixture.upstream.resetDownloadCount()
        let result = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(result.moved == 1 && result.conflicts == 0 && result.failures == 0)
        #expect(fixture.upstream.downloadCount == 0)
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "late arrival")
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es (1).txt") == "exercise")
        #expect(fixture.contents("Course 1/Lezioni/es.txt") == nil)
        #expect(try await fixture.database.detachedPaths(rootID: fixture.rootID).isEmpty)
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID).isEmpty)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "late arrival")
    }

    @Test(arguments: [false, true])
    func anAutomaticReuploadRecoversBeforeAndAfterItsRename(_ renamed: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let hash = String(repeating: "f", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let oldID = fixture.remoteID(course: 1, file: 500, filename: "es.txt")
        let baseline = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: oldID))
        let destination = try RelativePath("Course 1/Lab 0/Esercizi/es.txt")
        try FileManager.default.createDirectory(at: fixture.root.appending(path: destination.value).deletingLastPathComponent(), withIntermediateDirectories: true)
        try await fixture.database.beginRemoteMoves(rootID: fixture.rootID, [PendingRemoteMove(batchID: UUID(), remoteID: oldID, from: baseline.relativePath, to: destination, sha256: baseline.sha256, placement: RemotePlacement(sectionName: "Lab 0", moduleName: "Esercizi", isSingleFileResource: false))])
        if renamed {
            try FileManager.default.moveItem(at: fixture.root.appending(path: baseline.relativePath.value), to: fixture.root.appending(path: destination.value))
        } else {
            try fixture.write("unrelated late arrival", to: destination.value)
        }
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let newID = fixture.remoteID(course: 1, file: 501, module: 150, filename: "es.txt")
        let adopted = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: newID))
        #expect(adopted.relativePath.value == (renamed ? destination.value : "Course 1/Lab 0/Esercizi/es (1).txt"))
        #expect(fixture.contents(adopted.relativePath.value) == "exercise")
        #expect(fixture.upstream.downloadCount == 0)
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID).isEmpty)
        #expect(try await fixture.database.detachedPaths(rootID: fixture.rootID).isEmpty)
        if !renamed { #expect(fixture.contents(destination.value) == "unrelated late arrival") }
    }

    @Test(arguments: [false, true])
    func anUnusableDownloadParentFailsOnlyItsFiles(_ symlink: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let parent = fixture.root.appending(path: "Course 1/Lezioni")
        try FileManager.default.createDirectory(at: parent.deletingLastPathComponent(), withIntermediateDirectories: true)
        if symlink {
            try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: fixture.trashDirectory)
        } else {
            try Data("user file".utf8).write(to: parent)
        }
        let result = try await fixture.synchronize(targets: [fixture.targets[0], fixture.targets[1]])
        #expect(result.added == courseFiles && result.failures == courseFiles)
        #expect(fixture.contents("Course 2/Lezioni/0.txt") == "x")
        #expect(fixture.trashedFiles().isEmpty)
        if !symlink { #expect(fixture.contents("Course 1/Lezioni") == "user file") }
    }

    @Test(.enabled(if: temporaryVolumeIgnoresCase), arguments: ["automatic", "manual", "reupload", "missing"])
    func aCaseRenamedParentStillAllowsRemoteFileMoves(_ mode: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "f", count: 40)
        fixture.upstream.addFile(course: 1, file: 500, filename: "unique.txt", value: "unique", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        if mode == "manual" { try fixture.write("my notes", to: "Course 1/Lezioni/0.txt") }
        if mode == "missing" { try FileManager.default.removeItem(at: fixture.root.appending(path: "Course 1/Lezioni/0.txt")) }
        try #require(rename(fixture.root.appending(path: "Course 1").path, fixture.root.appending(path: "course 1").path) == 0) // Foundation refuses it on Windows
        try #require(FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1").path))
        fixture.upstream.resetDownloadCount()
        if mode == "reupload" {
            fixture.upstream.removeFile(course: 1, file: 500)
            fixture.upstream.addFile(course: 1, file: 501, filename: "renamed.txt", value: "unique", revision: "1", contentHash: hash)
        } else { fixture.upstream.setSection(course: 1, name: "Lab 1") }
        let result = try await fixture.synchronize(targets: [target])
        #expect(result.failures == 0 && result.conflicts == 0)
        #expect(fixture.upstream.downloadCount == (mode == "missing" ? 1 : 0))
        if mode == "manual" {
            let change = try #require(try await fixture.change(for: fixture.remoteID(course: 1, file: 0)))
            #expect(try await fixture.resolve(change, .moveMine) == .done(try RelativePath("Course 1/Lab 1/Lezioni/0.txt")))
            #expect(fixture.contents("course 1/Lab 1/Lezioni/0.txt") == "my notes")
        } else if mode == "reupload" {
            #expect(result.moved == 1)
            #expect(fixture.contents("course 1/Lezioni/renamed.txt") == "unique")
            #expect(fixture.contents("course 1/Lezioni/unique.txt") == nil)
        } else {
            #expect(result.moved == (mode == "missing" ? courseFiles : courseFiles + 1))
            #expect(fixture.contents("course 1/Lab 1/Lezioni/0.txt") == "x")
        }
        #expect(try await fixture.changes().isEmpty)
    }

    @Test(.enabled(if: temporaryVolumeIgnoresCase)) func aCaseRenamedParentStillAcceptsNewDownloads() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        try #require(rename(fixture.root.appending(path: "Course 1").path, fixture.root.appending(path: "course 1").path) == 0) // Foundation refuses it on Windows
        try #require(FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course 1").path))
        fixture.upstream.addFile(course: 1, file: 501, filename: "new.txt", value: "new", revision: "1")
        let result = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(result.added == 1 && result.failures == 0)
        #expect(fixture.contents("course 1/Lezioni/new.txt") == "new")
    }

    @Test func aFailedReuploadDownloadCannotAuthorizeTrashingTheOnlyLocalCopy() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "c", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my solution", to: "Course 1/Lezioni/es.txt")
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        fixture.upstream.setStatus(course: 1, file: 501, status: 500)
        fixture.upstream.addFile(course: 1, file: 502, filename: "other.txt", value: "new", revision: "1")
        let result = try await fixture.synchronize(targets: [target])
        #expect(result.failures == 1 && result.added == 1)
        let change = try #require(try await fixture.change(for: fixture.remoteID(course: 1, file: 500, filename: "es.txt")))
        #expect(change.kind == .reuploaded)
        #expect(try await fixture.resolve(change, .trash) == .newCopyUnavailable)
        #expect(fixture.contents("Course 1/Lezioni/es.txt") == "my solution")
        #expect(fixture.trashedFiles().isEmpty)
        fixture.upstream.setStatus(course: 1, file: 501, status: 200)
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await fixture.resolve(change, .trash) == .done(nil))
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "exercise")
    }

    @Test func anEditedFileUploadedAgainElsewhereCanReplaceTheNewCopy() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "c", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my solution", to: "Course 1/Lezioni/es.txt")
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)

        let result = try await fixture.synchronize(targets: [target])
        #expect(result.added == 1)
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "exercise")
        let change = try #require(try await fixture.change(for: fixture.remoteID(course: 1, file: 500, filename: "es.txt")))
        #expect(change.kind == .reuploaded)
        #expect(change.targetPath?.value == "Course 1/Lab 0/Esercizi/es.txt")
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await fixture.changes().map(\.id) == [change.id])

        #expect(try await fixture.resolve(change, .replaceNewCopy) == .done(try RelativePath("Course 1/Lab 0/Esercizi/es.txt")))
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "my solution")
        #expect(fixture.contents("Course 1/Lezioni/es.txt") == nil)
        #expect(fixture.trashedFiles() == ["es.txt"])
        #expect(try await fixture.changes().isEmpty)

        // From now on the user's version is their edit of the new file.
        fixture.upstream.setFile(course: 1, file: 501, value: "exercise v2", revision: "2")
        let updated = try await fixture.synchronize(targets: [target])
        #expect(updated.conflicts == 1)
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "my solution")
    }

    /// #182: "Sostituisci la copia nuova con la mia versione" trashes the new copy first, so on a
    /// volume without hard links (here `EPERM`, as some network and FileProvider folders answer)
    /// it failed on every attempt. Proves it completes there: the new copy is in the Trash and the
    /// user's version takes its place.
    @Test func anEditedFileCanReplaceTheNewCopyOnAVolumeWithoutHardLinks() async throws {
        let fixture = try await Fixture(hardLink: { _, _, _, _ in EPERM })
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "c", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my solution", to: "Course 1/Lezioni/es.txt")
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        let change = try #require(try await fixture.change(for: fixture.remoteID(course: 1, file: 500, filename: "es.txt")))

        #expect(try await fixture.resolve(change, .replaceNewCopy) == .done(try RelativePath("Course 1/Lab 0/Esercizi/es.txt")))
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "my solution")
        #expect(fixture.contents("Course 1/Lezioni/es.txt") == nil)
        #expect(fixture.trashedFiles() == ["es.txt"])
        #expect(try await fixture.changes().isEmpty)
    }

    @Test func anEditedNewCopyCannotBeReplacedOrTrashed() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "c", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my solution", to: "Course 1/Lezioni/es.txt")
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        let change = try #require(try await fixture.change(for: fixture.remoteID(course: 1, file: 500, filename: "es.txt")))
        try fixture.write("new copy edited too", to: "Course 1/Lab 0/Esercizi/es.txt")

        #expect(try await fixture.resolve(change, .replaceNewCopy) == .newCopyNotReplaceable)
        #expect(fixture.contents("Course 1/Lezioni/es.txt") == "my solution")
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "new copy edited too")
        #expect(fixture.trashedFiles().isEmpty)
        #expect(try await fixture.change(for: change.remoteID)?.id == change.id)
    }

    @Test func anEditAfterReuploadSelectionStaysInPlace() async throws {
        let fixture = try await Fixture { root, source, destination in
            guard source.value == "Course 1/Lezioni/es.txt", destination.value == "Course 1/Lab 0/Esercizi/es.txt" else { return }
            let handle = try FileHandle(forWritingTo: root.appending(path: source.value))
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data("late solution".utf8))
            try handle.close()
        }
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "c", count: 40)
        let id = fixture.remoteID(course: 1, file: 500, filename: "es.txt")
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.contents("Course 1/Lezioni/es.txt") == "late solution")
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "exercise")
        #expect(try await fixture.change(for: id)?.kind == .removed)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id)?.relativePath.value == "Course 1/Lezioni/es.txt")
    }

    @Test(arguments: [false, true])
    func aDestinationTakenAfterSelectionGetsANumber(manual: Bool) async throws {
        let fixture = try await Fixture { root, _, destination in
            guard destination.value == "Course 1/Lab 1/Lezioni/0.txt" else { return }
            let url = root.appending(path: destination.value)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("late arrival".utf8).write(to: url)
        }
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let id = fixture.remoteID(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        if manual { try fixture.write("my notes", to: "Course 1/Lezioni/0.txt") }
        fixture.upstream.setSection(course: 1, name: "Lab 1")
        let result = try await fixture.synchronize(targets: [target])
        let numbered = try RelativePath("Course 1/Lab 1/Lezioni/0 (1).txt")
        if manual {
            let change = try #require(try await fixture.change(for: id))
            #expect(try await fixture.resolve(change, .moveMine) == .done(numbered))
        } else {
            #expect(result.moved == courseFiles)
        }
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0.txt") == "late arrival")
        #expect(fixture.contents(numbered.value) == (manual ? "my notes" : "x"))
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == nil)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id)?.relativePath == numbered)
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID).isEmpty)
    }

    @Test func anEditAfterAutomaticMoveSelectionStaysInPlace() async throws {
        let fixture = try await Fixture { root, source, destination in
            guard destination.value == "Course 1/Lab 1/Lezioni/0.txt" else { return }
            let handle = try FileHandle(forWritingTo: root.appending(path: source.value))
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data("late notes".utf8))
            try handle.close()
        }
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let id = fixture.remoteID(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        fixture.upstream.setSection(course: 1, name: "Lab 1")
        let result = try await fixture.synchronize(targets: [target])
        #expect(result.moved == courseFiles - 1)
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == "late notes")
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0.txt") == nil)
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID).isEmpty)
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await fixture.change(for: id)?.kind == .moved)
    }

    @Test(arguments: ["section", "module", "type", "nullSection", "nullModule", "nullType", "unknownType"])
    func incompleteListingsPreserveRemovalDecisionsAndTrackedFiles(missing: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let id = fixture.remoteID(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        fixture.upstream.removeFile(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        let change = try #require(try await fixture.change(for: id))
        fixture.upstream.omitListingField(course: 1, field: missing)
        fixture.upstream.removeFile(course: 1, file: 1)

        _ = try await fixture.synchronize(targets: [target])

        #expect(try await fixture.changes().map(\.id) == [change.id])
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == "x")
        #expect(fixture.contents("Course 1/Lezioni/1.txt") == "x")
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 1)) != nil)
        fixture.upstream.omitListingField(course: 1, field: nil)
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await fixture.changes().count == 2)
    }

    @Test(arguments: [false, true])
    func replacingNewCopyPreservesFilesChangedWhileTrashing(destinationTaken: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "c", count: 40)
        let oldPath = "Course 1/Lezioni/es.txt"
        let newPath = "Course 1/Lab 0/Esercizi/es.txt"
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my solution", to: oldPath)
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        let change = try #require(try await fixture.change(for: fixture.remoteID(course: 1, file: 500, filename: "es.txt")))
        let root = fixture.root
        let trash = fixture.trashDirectory
        let store = try FileStore(root: root) { url in
            guard url.lastPathComponent == "es.txt",
                  try String(contentsOf: url, encoding: .utf8) == "exercise" else { throw FileStoreError.ioFailure }
            if !destinationTaken {
            let handle = try FileHandle(forWritingTo: root.appending(path: oldPath))
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data("newer solution".utf8))
            try handle.close()
            }
            try FileManager.default.moveItem(at: url, to: trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent))
            if destinationTaken {
                if !onWindows { try FileManager.default.removeItem(at: root.appending(path: newPath)) } // there it is what just moved
                try Data("late arrival".utf8).write(to: root.appending(path: newPath))
            }
        }
        let resolver = RemoteChangeResolver(database: fixture.database, fileStore: store, gate: fixture.gate)

        #expect(try await resolver.perform(.replaceNewCopy, on: change.id, rootID: fixture.rootID) == (destinationTaken ? .newCopyNotReplaceable : .fileChanged))
        #expect(fixture.contents(oldPath) == (destinationTaken ? "my solution" : "newer solution"))
        #expect(fixture.contents(newPath) == (destinationTaken ? "late arrival" : nil))
        #expect(fixture.trashedFiles() == ["es.txt"])
        #expect(try await fixture.change(for: change.remoteID)?.id == change.id)
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.contents(oldPath) == (destinationTaken ? "my solution" : "newer solution"))
        #expect(fixture.contents(newPath) == (destinationTaken ? "late arrival" : "exercise"))
    }

    @Test(arguments: [false, true])
    func aFileUploadedAgainInTheSamePlaceKeepsItsCopy(edited: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "c", count: 40)
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        if edited { try fixture.write("my solution", to: "Course 1/Lezioni/es.txt") }
        // The teacher deleted the module and made a new one with the same name, in the same section.
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addModule(course: 1, id: 150, section: "Materiali", name: "Lezioni")
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)

        fixture.upstream.resetDownloadCount()
        let result = try await fixture.synchronize(targets: [target])

        #expect(fixture.upstream.downloadCount == 0)
        #expect(result.conflicts == 0 && result.moved == 0)
        #expect(fixture.contents("Course 1/Lezioni/es.txt") == (edited ? "my solution" : "exercise"))
        #expect(fixture.contents("Course 1/Lezioni/es (1).txt") == nil)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 501, module: 150, filename: "es.txt"))?.relativePath.value == "Course 1/Lezioni/es.txt")
        #expect(try await fixture.changes().isEmpty)
    }

    @Test func keepBothLeavesBothCopies() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let hash = String(repeating: "c", count: 40)
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 0", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 500, filename: "es.txt", value: "exercise", revision: "1", contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my solution", to: "Course 1/Lezioni/es.txt")
        fixture.upstream.removeFile(course: 1, file: 500)
        fixture.upstream.addFile(course: 1, file: 501, filename: "es.txt", value: "exercise", revision: "1", module: 150, contentHash: hash)
        _ = try await fixture.synchronize(targets: [target])
        let change = try #require(try await fixture.changes().first)

        #expect(try await fixture.resolve(change, .keepBoth) == .done(nil))
        _ = try await fixture.synchronize(targets: [target])

        #expect(fixture.contents("Course 1/Lezioni/es.txt") == "my solution")
        #expect(fixture.contents("Course 1/Lab 0/Esercizi/es.txt") == "exercise")
        #expect(try await fixture.changes().isEmpty)
    }

    @Test func filesWhoseSectionsSwappedNamesTradePlacesWithoutNumbers() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 1", name: "Esercizi")
        fixture.upstream.addModule(course: 1, id: 160, section: "Lab 2", name: "Esercizi")
        fixture.upstream.addModule(course: 1, id: 170, section: "Lab 3", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 600, filename: "testo.txt", value: "one", revision: "1", module: 150, contentHash: String(repeating: "d", count: 40))
        fixture.upstream.addFile(course: 1, file: 601, filename: "testo.txt", value: "two", revision: "1", module: 160, contentHash: String(repeating: "e", count: 40))
        fixture.upstream.addFile(course: 1, file: 602, filename: "testo.txt", value: "three", revision: "1", module: 170, contentHash: String(repeating: "f", count: 40))
        _ = try await fixture.synchronize(targets: [target])

        // Two sections swapped, and three rotated.
        fixture.upstream.setModuleSection(course: 1, id: 150, section: "Lab 2")
        fixture.upstream.setModuleSection(course: 1, id: 160, section: "Lab 3")
        fixture.upstream.setModuleSection(course: 1, id: 170, section: "Lab 1")
        fixture.upstream.resetDownloadCount()
        let result = try await fixture.synchronize(targets: [target])

        #expect(fixture.upstream.downloadCount == 0)
        #expect(result.moved == 3)
        // Windows cannot swap two names in one step: one file of the ring gets a number.
        let one = onWindows ? "testo (1).txt" : "testo.txt"
        #expect(fixture.contents("Course 1/Lab 2/Esercizi/\(one)") == "one")
        #expect(fixture.contents("Course 1/Lab 3/Esercizi/testo.txt") == "two")
        #expect(fixture.contents("Course 1/Lab 1/Esercizi/testo.txt") == "three")
        for lab in 1...3 where !(onWindows && lab == 2) { #expect(fixture.contents("Course 1/Lab \(lab)/Esercizi/testo (1).txt") == nil) }
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 600, module: 150, filename: "testo.txt"))?.relativePath.value == "Course 1/Lab 2/Esercizi/\(one)")
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID).isEmpty)

        let again = try await fixture.synchronize(targets: [target])
        #expect(again.perCourse.isEmpty)
    }

    @Test func aDeletedFileInASwapIsDownloadedAtItsOwnName() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 1", name: "Esercizi")
        fixture.upstream.addModule(course: 1, id: 160, section: "Lab 2", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 600, filename: "testo.txt", value: "one", revision: "1", module: 150, contentHash: String(repeating: "d", count: 40))
        fixture.upstream.addFile(course: 1, file: 601, filename: "testo.txt", value: "two", revision: "1", module: 160, contentHash: String(repeating: "e", count: 40))
        _ = try await fixture.synchronize(targets: [target])
        try FileManager.default.removeItem(at: fixture.root.appending(path: "Course 1/Lab 1/Esercizi/testo.txt"))

        fixture.upstream.setModuleSection(course: 1, id: 150, section: "Lab 2")
        fixture.upstream.setModuleSection(course: 1, id: 160, section: "Lab 1")
        _ = try await fixture.synchronize(targets: [target])

        #expect(fixture.contents("Course 1/Lab 1/Esercizi/testo.txt") == "two")
        #expect(fixture.contents("Course 1/Lab 2/Esercizi/testo.txt") == "one")
        #expect(fixture.contents("Course 1/Lab 2/Esercizi/testo (1).txt") == nil)
    }

    @Test func aSwapInterruptedBeforeItsBaselinesFollowIsCompleted() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 1", name: "Esercizi")
        fixture.upstream.addModule(course: 1, id: 160, section: "Lab 2", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 600, filename: "testo.txt", value: "one", revision: "1", module: 150, contentHash: String(repeating: "d", count: 40))
        fixture.upstream.addFile(course: 1, file: 601, filename: "testo.txt", value: "two", revision: "1", module: 160, contentHash: String(repeating: "e", count: 40))
        _ = try await fixture.synchronize(targets: [target])
        let one = fixture.remoteID(course: 1, file: 600, module: 150, filename: "testo.txt")
        let two = fixture.remoteID(course: 1, file: 601, module: 160, filename: "testo.txt")
        let lab1 = try RelativePath("Course 1/Lab 1/Esercizi/testo.txt")
        let lab2 = try RelativePath("Course 1/Lab 2/Esercizi/testo.txt")
        let oneSHA = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: one)).sha256
        let twoSHA = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: two)).sha256
        // The swap was journaled and done, then the app stopped before the baselines followed.
        let batch = UUID()
        try await fixture.database.beginRemoteMoves(rootID: fixture.rootID, [
            PendingRemoteMove(batchID: batch, remoteID: one, from: lab1, to: lab2, sha256: oneSHA, placement: RemotePlacement(sectionName: "Lab 2", moduleName: "Esercizi", isSingleFileResource: false)),
            PendingRemoteMove(batchID: batch, remoteID: two, from: lab2, to: lab1, sha256: twoSHA, placement: RemotePlacement(sectionName: "Lab 1", moduleName: "Esercizi", isSingleFileResource: false)),
        ])
        try fixture.write("two", to: lab1.value)
        try fixture.write("one", to: lab2.value)
        fixture.upstream.setModuleSection(course: 1, id: 150, section: "Lab 2")
        fixture.upstream.setModuleSection(course: 1, id: 160, section: "Lab 1")

        fixture.upstream.resetDownloadCount()
        let result = try await fixture.synchronize(targets: [target])

        #expect(fixture.upstream.downloadCount == 0 && result.conflicts == 0)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: one)?.relativePath == lab2)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: two)?.relativePath == lab1)
        #expect(try await fixture.changes().isEmpty)
    }

    /// A swap is one atomic exchange, so either file shows which side of it the disk is on, even
    /// when the user then edited or deleted the other one. Before release review I-A3 any such
    /// edit dropped the row: both baselines kept the old paths and Conflicts described each file
    /// with the other's contents.
    /// - `oneEdited`, `twoEdited`, `oneDeleted`: the swap happened. The baselines follow it, the
    ///   edit stays a local change and nothing is downloaded over it; a deleted file comes back.
    /// - `beforeSwapOneEdited`: the journal was written but the swap never ran (or a power loss
    ///   reverted it). The other file still holds its own contents, so the row is dropped and the
    ///   baselines stay; a rule that commits whenever both files exist fails here.
    @Test(arguments: ["oneEdited", "twoEdited", "oneDeleted", "beforeSwapOneEdited"])
    func anInterruptedSwapFollowsTheContentsLeftOnDisk(_ state: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 1", name: "Esercizi")
        fixture.upstream.addModule(course: 1, id: 160, section: "Lab 2", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 600, filename: "testo.txt", value: "one", revision: "1", module: 150, contentHash: String(repeating: "d", count: 40))
        fixture.upstream.addFile(course: 1, file: 601, filename: "testo.txt", value: "two", revision: "1", module: 160, contentHash: String(repeating: "e", count: 40))
        _ = try await fixture.synchronize(targets: [target])
        let one = fixture.remoteID(course: 1, file: 600, module: 150, filename: "testo.txt")
        let two = fixture.remoteID(course: 1, file: 601, module: 160, filename: "testo.txt")
        let lab1 = try RelativePath("Course 1/Lab 1/Esercizi/testo.txt")
        let lab2 = try RelativePath("Course 1/Lab 2/Esercizi/testo.txt")
        let oneSHA = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: one)).sha256
        let twoSHA = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: two)).sha256
        let batch = UUID()
        try await fixture.database.beginRemoteMoves(rootID: fixture.rootID, [
            PendingRemoteMove(batchID: batch, remoteID: one, from: lab1, to: lab2, sha256: oneSHA, placement: RemotePlacement(sectionName: "Lab 2", moduleName: "Esercizi", isSingleFileResource: false)),
            PendingRemoteMove(batchID: batch, remoteID: two, from: lab2, to: lab1, sha256: twoSHA, placement: RemotePlacement(sectionName: "Lab 1", moduleName: "Esercizi", isSingleFileResource: false)),
        ])
        switch state {
        case "oneEdited":
            try fixture.write("two", to: lab1.value)
            try fixture.write("one, edited", to: lab2.value)
        case "twoEdited":
            try fixture.write("two, edited", to: lab1.value)
            try fixture.write("one", to: lab2.value)
        case "oneDeleted":
            try fixture.write("two", to: lab1.value)
            try FileManager.default.removeItem(at: fixture.root.appending(path: lab2.value))
        default:
            try fixture.write("one, edited", to: lab1.value)
        }

        try await RemoteMoveJournal.recover(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore)
        #expect(try await fixture.database.pendingRemoteMoves(rootID: fixture.rootID).isEmpty)
        let swapped = state != "beforeSwapOneEdited"
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: one)?.relativePath == (swapped ? lab2 : lab1))
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: two)?.relativePath == (swapped ? lab1 : lab2))
        guard swapped else {
            #expect(fixture.contents(lab1.value) == "one, edited")
            return
        }

        fixture.upstream.setModuleSection(course: 1, id: 150, section: "Lab 2")
        fixture.upstream.setModuleSection(course: 1, id: 160, section: "Lab 1")
        fixture.upstream.resetDownloadCount()
        let result = try await fixture.synchronize(targets: [target])
        #expect(result.conflicts == 0)
        #expect(try await fixture.changes().isEmpty)
        #expect(fixture.upstream.downloadCount == (state == "oneDeleted" ? 1 : 0))
        #expect(fixture.contents(lab1.value) == (state == "twoEdited" ? "two, edited" : "two"))
        #expect(fixture.contents(lab2.value) == (state == "oneEdited" ? "one, edited" : "one"))
    }

    @Test func aNumberedMoveInterruptedAfterTheRenameIsCompleted() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let id = fixture.remoteID(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("someone else's file", to: "Course 1/Lab 1/Lezioni/0.txt")
        let old = try RelativePath("Course 1/Lezioni/0.txt")
        let numbered = try RelativePath("Course 1/Lab 1/Lezioni/0 (1).txt")
        let sha = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id)).sha256
        try await fixture.database.beginRemoteMoves(rootID: fixture.rootID, [PendingRemoteMove(batchID: UUID(), remoteID: id, from: old, to: numbered, sha256: sha, placement: RemotePlacement(sectionName: "Lab 1", moduleName: "Lezioni", isSingleFileResource: false))])
        try FileManager.default.moveItem(at: fixture.root.appending(path: old.value), to: fixture.root.appending(path: numbered.value))
        fixture.upstream.setSection(course: 1, name: "Lab 1")

        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])

        #expect(fixture.upstream.downloadCount == 0)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id)?.relativePath == numbered)
        #expect(fixture.contents("Course 1/Lab 1/Lezioni/0.txt") == "someone else's file")
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == nil)
    }

    @Test func movingMyVersionInterruptedAfterTheRenameIsCompleted() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        let id = fixture.remoteID(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        try fixture.write("my notes", to: "Course 1/Lezioni/0.txt")
        fixture.upstream.setSection(course: 1, name: "Lab 1")
        _ = try await fixture.synchronize(targets: [target])
        let change = try #require(try await fixture.change(for: id))
        let destination = try #require(change.targetPath)
        try await fixture.database.beginRemoteMoves(rootID: fixture.rootID, [PendingRemoteMove(batchID: UUID(), remoteID: id, from: change.relativePath, to: destination, sha256: change.localSHA256, placement: change.placement)])
        try FileManager.default.moveItem(at: fixture.root.appending(path: change.relativePath.value), to: fixture.root.appending(path: destination.value))

        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])

        #expect(fixture.upstream.downloadCount == 0)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id)?.relativePath == destination)
        #expect(fixture.contents(destination.value) == "my notes")
        #expect(fixture.contents("Course 1/Lezioni/0.txt") == nil)
        #expect(try await fixture.changes().isEmpty)
    }

private final class Fixture: @unchecked Sendable {
        /// Makes the stand-in Trash refuse items, as a volume without Trash does.
        let trashRefuses: OSAllocatedUnfairLock<Bool>
        let root: URL
        // The real app keeps the database in Application Support, outside the sync folder, so a
        // deleted sync folder must leave it intact. Keep the fixture's layout the same.
        let supportDirectory: URL
        /// Stands in for the macOS Trash, so tests never touch the user's.
        let trashDirectory: URL
        let rootID = UUID()
        let database: SyncDatabase
        let upstream = MutableFixtureUpstream()
        let policy = WeBeepServerPolicy(endpoint: URL(string: "https://fixture.beepbar.test/webservice/rest/server.php")!, siteURL: URL(string: "https://fixture.beepbar.test")!, scheme: "https", host: "fixture.beepbar.test", port: 443)
        let gate = RootOperationGate()
        let targets: [SyncTarget]
        let coordinator: SyncCoordinator
        let fileStore: FileStore
        let client: WeBeepAPIClient
        let downloader: RemoteDownloader

        init(beforeMove: (@Sendable (URL, RelativePath, RelativePath) throws -> Void)? = nil, beforeTrash: (@Sendable (URL) throws -> Void)? = nil, syncDirectory: (@Sendable (Int32) throws -> Void)? = nil, hardLink: (@Sendable (Int32, String, Int32, String) -> Int32)? = nil, courses: Int = 2, filesPerCourse: Int = courseFiles) async throws {
            // Two courses are enough to check course isolation. Only the scenarios that use
            // more should pay for their scope inserts and file preparation (#960).
            targets = (1...courses).map { SyncTarget(courseID: Int64($0), localFolder: "Course \($0)") }
            let container = fixtureTemporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            root = container.appending(path: "Sync", directoryHint: .isDirectory)
            supportDirectory = container.appending(path: "Support", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            let trash = container.appending(path: "Trash", directoryHint: .isDirectory)
            trashDirectory = trash
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            database = try SyncDatabase(url: supportDirectory.appending(path: "state.sqlite"), durability: .unflushed)
            SyncFixtureProtocol.upstream = upstream
            let session = FixtureHTTPTransport(SyncFixtureProtocol.self)
            client = WeBeepAPIClient(policy: policy, transport: session)
            downloader = RemoteDownloader(transport: session, policy: policy)
            let syncRoot = root
            let refuses = OSAllocatedUnfairLock(initialState: false)
            trashRefuses = refuses
            let locatingTrash: @Sendable (URL) throws -> URL? = { url in
                if refuses.withLock({ $0 }) { throw FileStoreError.unsupported }
                try beforeTrash?(url)
                let destination = trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }
            #if os(Windows)
            // The Windows FileStore never makes hard links.
            fileStore = try FileStore(root: root, beforeMove: { source, destination in
                try beforeMove?(syncRoot, source, destination)
            }, locatingTrash: locatingTrash, syncDirectory: syncDirectory)
            #else
            fileStore = try FileStore(root: root, beforeMove: { source, destination in
                try beforeMove?(syncRoot, source, destination)
            }, locatingTrash: locatingTrash, syncDirectory: { descriptor in
                if let syncDirectory { try syncDirectory(descriptor) }
                else if fsync(descriptor) != 0 { throw FileStoreError.ioFailure }
            }, hardLink: { from, name, to, linkName in
                if let hardLink { return hardLink(from, name, to, linkName) }
                return linkat(from, name, to, linkName, 0) == 0 ? 0 : errno
            })
            #endif
            coordinator = try SyncCoordinator(rootID: rootID, rootURL: root, database: database, gate: gate, apiClient: client, downloader: downloader, fileStore: fileStore)
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            for target in targets {
                try await database.upsertScope(SyncScope(rootID: rootID, courseID: target.courseID, displayName: target.localFolder, localFolder: target.localFolder, enabled: true))
            }
            upstream.populate(courses: courses, filesPerCourse: filesPerCourse)
        }

        func synchronize(targets: [SyncTarget]? = nil, mode: SyncCoordinatorMode = .manual, networkAccess: NetworkAccess = .unrestricted) async throws -> SyncProgress {
            try await coordinator.synchronize(targets: targets ?? self.targets, token: "test-token", mode: mode, networkAccess: networkAccess) { _ in }
        }

        /// A run through a coordinator created for it, as the app does for every sync: proves
        /// that what a run remembers for the next one does not live in the coordinator.
        func synchronizeWithNewCoordinator(targets: [SyncTarget]) async throws -> SyncProgress {
            let coordinator = try SyncCoordinator(rootID: rootID, rootURL: root, database: database, gate: gate, apiClient: client, downloader: downloader, fileStore: fileStore)
            return try await coordinator.synchronize(targets: targets, token: "test-token", mode: .manual, networkAccess: .unrestricted) { _ in }
        }

        func remoteID(course: Int64, file: Int, module: Int64? = nil, filename: String? = nil) -> String { "\(course):\(module ?? course * 100):/:\(filename ?? "\(file).txt")" }

        func changes() async throws -> [RemoteChange] { try await database.remoteChanges(rootID: rootID) }

        func change(for remoteID: String) async throws -> RemoteChange? { try await changes().first { $0.remoteID == remoteID } }

        func resolve(_ change: RemoteChange, _ action: RemoteChangeAction) async throws -> RemoteChangeOutcome {
            try await RemoteChangeResolver(database: database, fileStore: fileStore, gate: gate).perform(action, on: change.id, rootID: rootID)
        }

        func trashedFiles() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: trashDirectory.path)) ?? []).map { String($0.split(separator: "-").last ?? "") }
        }

        func contents(_ path: String) -> String? {
            (try? Data(contentsOf: root.appending(path: path))).flatMap { String(data: $0, encoding: .utf8) }
        }

        func write(_ value: String, to path: String) throws {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: url)
        }
        /// Puts a file that was just synced where 4.1.0 saved it: a name over 100 bytes had no extension.
        func saveUnderOldName(_ filename: String, remoteID: String, as savedID: String? = nil) async throws -> RelativePath {
            let new = try #require(await database.baseline(rootID: rootID, remoteID: remoteID))
            #expect(new.relativePath.value.hasSuffix(".pdf"))
            let old = try RelativePath((new.relativePath.components.dropLast() + [LocalPathPolicy.component(filename)]).joined(separator: "/"))
            #expect(!old.value.hasSuffix(".pdf"))
            try FileManager.default.moveItem(at: root.appending(path: new.relativePath.value), to: root.appending(path: old.value))
            if savedID != nil { try await database.forgetBaseline(rootID: rootID, remoteID: remoteID, at: new.relativePath) }
            try await database.upsertBaseline(rootID: rootID, baseline: Baseline(
                remoteID: savedID ?? remoteID, relativePath: old, sha256: new.sha256, remoteRevision: new.remoteRevision, courseID: savedID == nil ? new.courseID : nil, moduleID: savedID == nil ? new.moduleID : nil))
            return old
        }

        func legacyRemoteID(course: Int64, file: Int) -> String { "\(course):\(course * 100):/webservice/pluginfile.php/\(course)/\(file).txt" }

        func stagingFiles() -> [URL] {
            let staging = root.appending(path: ".beepbar/staging", directoryHint: .isDirectory)
            return (try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? []
        }

        func remove() {
            try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
        }
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [SyncProgress] = []

    func append(_ update: SyncProgress) { lock.withLock { storage.append(update) } }
    var values: [SyncProgress] { lock.withLock { storage } }
}

private struct RecordedNetworkAccess: Hashable {
    let expensive: Bool
    let constrained: Bool
}

private final class MutableFixtureUpstream: @unchecked Sendable {
    private struct File { var value: Data; var revision: String; var status = 200; var filename: String? = nil; var module: Int64? = nil; var contentHash: String? = nil; var created: TimeInterval? = nil }
    private let lock = NSLock()
    private var files: [Int64: [Int: File]] = [:]
    private var downloads = 0
    private var activeDownloads = 0
    private var peakDownloads = 0
    private var validations = 0
    private var rejectedContents: [Int64: String] = [:]
    private var failedContents: [Int64: Int] = [:]
    private var retryAfter: String?
    private var networkAccess: Set<RecordedNetworkAccess> = []
    private var contentsRequests = 0
    private var contentsAccess: Set<RecordedNetworkAccess> = []
    private var validationAccess: Set<RecordedNetworkAccess> = []
    private var sectionNames: [Int64: String] = [:]
    private var moduleNames: [Int64: String] = [:]
    private var extraModules: [Int64: [Int64: (section: String, name: String, modname: String)]] = [:]
    private var malformedEntries: Set<Int64> = []
    private var omittedListingFields: [Int64: String] = [:]
    /// Every contents and download request, in the order it reached the server.
    private var log: [String] = []
    var requestLog: [String] { lock.withLock { log } }
    private var observer: (@Sendable (String) -> Void)?
    func observeRequests(_ observe: @escaping @Sendable (String) -> Void) { lock.withLock { observer = observe } }
    /// Called with the lock held.
    private func note(_ request: String) { log.append(request); observer?(request) }
    /// The one answer kept back until `releaseAnswer`; a release with nothing waiting opens it for good.
    private var heldRequest: String?
    private var heldAnswer: (() -> Void)?
    private var onHold: (@Sendable () -> Void)?
    func holdAnswer(_ request: String, onHold: (@Sendable () -> Void)? = nil) {
        lock.withLock { heldRequest = request; self.onHold = onHold }
    }
    func deferAnswer(to request: URLRequest, _ answer: @escaping () -> Void) {
        let deferred = lock.withLock { () -> Bool in
            guard let heldRequest, name(of: request) == heldRequest else { return false }
            heldAnswer = answer
            onHold?()
            return true
        }
        if !deferred { answer() }
    }
    func releaseAnswer() {
        let answer = lock.withLock { () -> (() -> Void)? in
            defer { heldRequest = nil; heldAnswer = nil; onHold = nil }
            return heldAnswer
        }
        answer?()
    }
    /// "validation", "contents 2" or "file 1/0"; nil for any other request.
    private func name(of request: URLRequest) -> String? {
        if request.httpMethod == "POST" {
            let body = String(data: request.httpBody ?? bodyData(from: request.httpBodyStream), encoding: .utf8) ?? ""
            if formValue("wsfunction", body: body) == "core_webservice_get_site_info" { return "validation" }
            guard formValue("wsfunction", body: body) == "core_course_get_contents" else { return nil }
            return "contents \(formValue("courseid", body: body) ?? "")"
        }
        let parts = request.url!.path.split(separator: "/")
        guard parts.count >= 4 else { return nil }
        return "file \(parts[2])/\(parts[3].split(separator: ".")[0])"
    }
    var shouldHold: Bool { lock.withLock { holdDownloads } }
    var holdDownloads = false
    private var held: [() -> Void] = []
    private var downloadWaiter: (count: Int, expectation: XCTestExpectation)?

    func hold(_ finish: @escaping () -> Void) {
        let queued = lock.withLock {
            guard holdDownloads else { return false }
            held.append(finish)
            if let waiter = downloadWaiter, held.count >= waiter.count {
                downloadWaiter = nil
                waiter.expectation.fulfill()
            }
            return true
        }
        if !queued { finish() }
    }

    func waitForDownloads(_ count: Int) async throws {
        let expectation = XCTestExpectation(description: "Downloads reached first chunk")
        lock.withLock {
            if held.count >= count { expectation.fulfill() }
            else { downloadWaiter = (count, expectation) }
        }
        guard await XCTWaiter.fulfillment(of: [expectation], timeout: 10) == .completed else {
            lock.withLock { downloadWaiter = nil }
            releaseDownloads()
            throw CocoaError(.userCancelled)
        }
    }

    func releaseDownloads() {
        let callbacks = lock.withLock {
            holdDownloads = false
            defer { held.removeAll() }
            return held
        }
        callbacks.forEach { $0() }
    }
    var tokenIsValid = true

    var downloadCount: Int { lock.withLock { downloads } }
    var maximumActiveDownloads: Int { lock.withLock { peakDownloads } }
    var validationCount: Int { lock.withLock { validations } }
    var downloadNetworkAccess: Set<RecordedNetworkAccess> { lock.withLock { networkAccess } }
    /// `core_course_get_contents` requests and the network restrictions they carried.
    var contentsRequestCount: Int { lock.withLock { contentsRequests } }
    var contentsNetworkAccess: Set<RecordedNetworkAccess> { lock.withLock { contentsAccess } }
    /// The network restrictions the token checks (`core_webservice_get_site_info`) carried.
    var validationNetworkAccess: Set<RecordedNetworkAccess> { lock.withLock { validationAccess } }
    func resetDownloadCount() { lock.withLock { downloads = 0 } }

    func populate(courses: Int, filesPerCourse: Int) {
        lock.withLock {
            files = Dictionary(uniqueKeysWithValues: (1...courses).map { course in
                (Int64(course), Dictionary(uniqueKeysWithValues: (0..<filesPerCourse).map { index in (index, File(value: Data("x".utf8), revision: "1")) }))
            })
        }
    }

    func setFile(course: Int64, file: Int, value: String, revision: String) {
        lock.withLock {
            let existing = files[course]?[file]
            files[course]?[file] = File(value: Data(value.utf8), revision: revision, status: existing?.status ?? 200, filename: existing?.filename, module: existing?.module)
        }
    }
    /// Moves the course's only module to a section with this name, as a teacher dragging it on Moodle does.
    func setSection(course: Int64, name: String) { lock.withLock { sectionNames[course] = name } }
    func setModuleName(course: Int64, name: String) { lock.withLock { moduleNames[course] = name } }
    func rejectContents(course: Int64, errorCode: String = "requireloginerror") { lock.withLock { rejectedContents[course] = errorCode } }
    func failContents(course: Int64, status: Int) { lock.withLock { failedContents[course] = status } }
    /// Sent with every status that is not 200.
    func setRetryAfter(_ value: String?) { lock.withLock { retryAfter = value } }
    func restoreContents(course: Int64) { lock.withLock { failedContents[course] = nil } }
    func setStatus(course: Int64, file: Int, status: Int) { lock.withLock { guard var value = files[course]?[file] else { return }; value.status = status; files[course]?[file] = value } }
    func addFile(course: Int64, file: Int, filename: String, value: String, revision: String, module: Int64? = nil, contentHash: String? = nil) {
        lock.withLock { files[course, default: [:]][file] = File(value: Data(value.utf8), revision: revision, filename: filename, module: module, contentHash: contentHash) }
    }
    /// Takes the file off Moodle, as a teacher deleting it does.
    func removeFile(course: Int64, file: Int) { lock.withLock { _ = files[course]?.removeValue(forKey: file) } }
    /// Adds a module of its own section; files join it with `addFile(module:)` or `setModule`.
    func addModule(course: Int64, id: Int64, section: String, name: String, modname: String = "folder") { lock.withLock { extraModules[course, default: [:]][id] = (section, name, modname) } }
    func setModuleSection(course: Int64, id: Int64, section: String) { lock.withLock { extraModules[course]?[id]?.section = section } }
    func setModule(course: Int64, file: Int, module: Int64) { lock.withLock { files[course]?[file]?.module = module } }
    /// Moodle's `timecreated`: when the teacher published the file.
    func setCreated(course: Int64, file: Int, at date: Date) { lock.withLock { files[course]?[file]?.created = date.timeIntervalSince1970 } }
    func setContentHash(course: Int64, file: Int, hash: String) { lock.withLock { files[course]?[file]?.contentHash = hash } }
    /// Adds an entry Moodle sends but the client cannot read to the course's default module.
    func addMalformedEntry(course: Int64) { lock.withLock { _ = malformedEntries.insert(course) } }

    func omitListingField(course: Int64, field: String?) { lock.withLock { omittedListingFields[course] = field } }

    func response(for request: URLRequest) -> (HTTPURLResponse, Data, Bool) {
        lock.withLock {
            let url = request.url!
            if request.httpMethod == "POST" {
                let body = String(data: request.httpBody ?? bodyData(from: request.httpBodyStream), encoding: .utf8) ?? ""
                if formValue("wsfunction", body: body) == "core_webservice_get_site_info" {
                    validations += 1
                    validationAccess.insert(RecordedNetworkAccess(expensive: request.allowsExpensiveNetworkAccess, constrained: request.allowsConstrainedNetworkAccess))
                    let response: Data
                    if tokenIsValid {
                        response = Data(#"{"userid":7,"siteurl":"https://fixture.beepbar.test","functions":[{"name":"core_enrol_get_users_courses"},{"name":"core_course_get_contents"}]}"#.utf8)
                    } else {
                        response = Data(#"{"exception":"invalidtoken","errorcode":"invalidtoken"}"#.utf8)
                    }
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, response, false)
                }
                let course = Int64(formValue("courseid", body: body) ?? "") ?? 0
                if formValue("wsfunction", body: body) == "core_course_get_contents" {
                    contentsRequests += 1
                    note("contents \(course)")
                    contentsAccess.insert(RecordedNetworkAccess(expensive: request.allowsExpensiveNetworkAccess, constrained: request.allowsConstrainedNetworkAccess))
                }
                if let status = failedContents[course] {
                    return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: refusal(["Content-Type": "text/html"]))!, Data(), false)
                }
                let response = rejectedContents[course].map { Data(#"{"exception":"moodle_exception","errorcode":"\#($0)","message":"Refused."}"#.utf8) }
                    ?? contents(course: course)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, response, false)
            }
            let parts = url.path.split(separator: "/")
            guard parts.count >= 4, let course = Int64(parts[2]), let index = Int(parts[3].split(separator: ".")[0]), let file = files[course]?[index] else {
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: ["Content-Length": "0"])!, Data(), true)
            }
            downloads += 1
            note("file \(course)/\(index)")
            networkAccess.insert(RecordedNetworkAccess(expensive: request.allowsExpensiveNetworkAccess, constrained: request.allowsConstrainedNetworkAccess))
            activeDownloads += 1
            peakDownloads = max(peakDownloads, activeDownloads)
            return (HTTPURLResponse(url: url, statusCode: file.status, httpVersion: nil, headerFields: file.status == 200 ? ["Content-Length": "\(file.value.count)"] : refusal(["Content-Length": "\(file.value.count)"]))!, file.value, true)
        }
    }

    /// Called with the lock held.
    private func refusal(_ headers: [String: String]) -> [String: String] {
        var headers = headers
        headers["Retry-After"] = retryAfter
        return headers
    }

    func finishDownload() { lock.withLock { activeDownloads = max(0, activeDownloads - 1) } }

    private func contents(course: Int64) -> Data {
        let values = files[course] ?? [:]
        func entries(module: Int64) -> [[String: Any]] {
            var result: [[String: Any]] = values.keys.sorted().compactMap { index in
                guard let file = values[index], (file.module ?? course * 100) == module else { return nil }
                let contentHash = file.contentHash ?? String(repeating: file.revision == "1" ? "a" : "b", count: 40)
                var entry: [String: Any] = ["type": "file", "filename": file.filename ?? "\(index).txt", "filepath": "/", "filesize": file.value.count, "timemodified": 1, "contenthash": contentHash, "fileurl": "https://fixture.beepbar.test/webservice/pluginfile.php/\(course)/\(index).txt"]
                if let created = file.created { entry["timecreated"] = created }
                return entry
            }
            if module == course * 100, malformedEntries.contains(course) {
                result.append(["type": "file", "filename": "unreadable.txt", "filepath": "/"])
            }
            return result
        }
        var sections: [[String: Any]] = [["id": course, "name": sectionNames[course] ?? "Materiali", "modules": [["id": course * 100, "name": moduleNames[course] ?? "Lezioni", "modname": "folder", "contents": entries(module: course * 100)]]]]
        for (id, module) in (extraModules[course] ?? [:]).sorted(by: { $0.key < $1.key }) {
            sections.append(["id": id, "name": module.section, "modules": [["id": id, "name": module.name, "modname": module.modname, "contents": entries(module: id)]]])
        }
        switch omittedListingFields[course] {
        case "section": sections[0].removeValue(forKey: "modules")
        case "nullSection": sections[0]["modules"] = NSNull()
        case "nullModule":
            var modules = sections[0]["modules"] as! [[String: Any]]
            modules[0]["contents"] = NSNull()
            sections[0]["modules"] = modules
        case "module":
            var modules = sections[0]["modules"] as! [[String: Any]]
            modules[0].removeValue(forKey: "contents")
            sections[0]["modules"] = modules
        case "type", "nullType", "unknownType":
            var modules = sections[0]["modules"] as! [[String: Any]]
            var entry: [String: Any] = ["filename": "unreadable.txt"]
            if omittedListingFields[course] == "nullType" { entry["type"] = NSNull() }
            if omittedListingFields[course] == "unknownType" { entry["type"] = "unknown-future-type" }
            modules[0]["contents"] = [entry]
            sections[0]["modules"] = modules
        default: break
        }
        return try! JSONSerialization.data(withJSONObject: sections)
    }

    private func formValue(_ name: String, body: String) -> String? {
        body.split(separator: "&").first { $0.hasPrefix("\(name)=") }.flatMap { String($0.dropFirst(name.count + 1)).removingPercentEncoding }
    }

    private func bodyData(from stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result
    }
}

private final class SyncFixtureProtocol: FixtureHTTPProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var upstream: MutableFixtureUpstream!
    private var workItem: DispatchWorkItem?
    private let completionLock = NSLock()
    private var isDownload = false
    private var downloadFinished = false


    override func startLoading() {
        let (response, data, isDownload) = Self.upstream.response(for: request)
        self.isDownload = isDownload
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if isDownload, Self.upstream.shouldHold, !data.isEmpty {
                let split = max(1, data.count / 2)
                self.client?.urlProtocol(self, didLoad: data.prefix(split))
                // `URLProtocol` is not `Sendable` on Linux's Foundation, so the class's own
                // `@unchecked Sendable` does not reach this closure there. (`weak let` needs Swift 6.3.)
                struct Pending: @unchecked Sendable { weak var loader: SyncFixtureProtocol? }
                let pending = Pending(loader: self)
                Self.upstream.hold {
                    guard let self = pending.loader else { return }
                    guard self.workItem?.isCancelled != true else { self.finishDownloadIfNeeded(); return }
                    self.client?.urlProtocol(self, didLoad: data.dropFirst(split))
                    self.client?.urlProtocolDidFinishLoading(self)
                    self.finishDownloadIfNeeded()
                }
                return
            }
            if !data.isEmpty { self.client?.urlProtocol(self, didLoad: data) }
            self.client?.urlProtocolDidFinishLoading(self)
            self.finishDownloadIfNeeded()
        }
        workItem = item
        Self.upstream.deferAnswer(to: request) { item.perform() }
    }

    override func stopLoading() {
        workItem?.cancel()
        finishDownloadIfNeeded()
    }

    private func finishDownloadIfNeeded() {
        completionLock.withLock {
            guard isDownload, !downloadFinished else { return }
            downloadFinished = true
            Self.upstream.finishDownload()
        }
    }
}

private final class DirectorySyncFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    func enable() { lock.withLock { enabled = true } }
    func sync(_ descriptor: Int32) throws {
        if lock.withLock({ enabled }) { throw FileStoreError.ioFailure }
        guard fsync(descriptor) == 0 else { throw FileStoreError.ioFailure }
    }
}

/// sync-behavior §2.1: tracked files the user renames or moves stay the same tracked file.
/// The oracle scenarios 08 and 30–39 cover what the user sees; these prove the costs and the
/// edge cases the oracle cannot express (download counts, writes, older baselines, journal states).
extension SyncCoordinatorEndToEndTests {
    private func trackedFirst(_ fixture: Fixture, course: Int64 = 1) async throws -> Baseline {
        try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: course, file: 0)))
    }

    private func finderMove(_ fixture: Fixture, _ from: RelativePath, to: String) throws {
        let destination = fixture.root.appending(path: to)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: fixture.root.appending(path: from.value), to: destination)
    }

    /// A file renamed in Finder is found by identity at the next sync: nothing is downloaded and
    /// the baseline points at the new name. Guards against recognition silently failing, which
    /// would bring back a second copy of every renamed file.
    @Test func finderRenameIsFollowedWithoutDownloading() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        let renamed = baseline.relativePath.components.dropLast().joined(separator: "/") + "/mine.txt"
        try finderMove(fixture, baseline.relativePath, to: renamed)
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 0)
        let after = try await trackedFirst(fixture)
        #expect(after.relativePath.value == renamed)
        #expect(after.userPlacement == .renamed)
        #expect(fixture.contents(baseline.relativePath.value) == nil)
    }

    /// The first sync after updating records identities once; a later run with nothing new writes
    /// nothing and lists no folder (principle 3: quiet at rest).
    @Test func identitiesAreWrittenOnceThenNeverAgain() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let raw = try RawSQLite(url: fixture.supportDirectory.appending(path: "state.sqlite"))
        #expect(try raw.query("SELECT count(*) FROM items WHERE local_inode IS NOT NULL") == ["\(courseFiles)"])
        let before = await fixture.database.writeCounters()
        _ = try await fixture.synchronize(targets: [target])
        #expect(await fixture.database.writeCounters().since(before).rowChanges == 0)
    }

    /// A baseline from an older version has no identity: it is recognized only by contents, and
    /// only when exactly one untracked file has them. Here every file of the course shares the same contents, so
    /// a moved one is ambiguous and is downloaded again instead of being guessed.
    @Test func olderBaselineIsRecognizedByContentsOnlyWhenUnambiguous() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let raw = try RawSQLite(url: fixture.supportDirectory.appending(path: "state.sqlite"))
        try raw.execute("UPDATE items SET local_device = NULL, local_inode = NULL")
        let first = try await trackedFirst(fixture)
        // Two files moved out of their place: both have the same contents ("x"), so neither can be told apart.
        let second = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 1)))
        try finderMove(fixture, first.relativePath, to: "Course 1/Mine/a.txt")
        try finderMove(fixture, second.relativePath, to: "Course 1/Mine/b.txt")
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 2)
        #expect(try await trackedFirst(fixture).relativePath == first.relativePath)

        // Now one file with unique contents: recognized by contents, nothing downloaded.
        let other = try RelativePath("Course 2/Mine/unique.txt")
        _ = try await fixture.synchronize(targets: [fixture.targets[1]])
        try raw.execute("UPDATE items SET local_device = NULL, local_inode = NULL")
        let course2 = try await trackedFirst(fixture, course: 2)
        try fixture.write("edited elsewhere", to: try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 2, file: 1))).relativePath.value)
        // Every other file of course 2 has "x" too; make this one's contents unique on Moodle and on disk.
        fixture.upstream.setFile(course: 2, file: 0, value: "only me", revision: "2")
        _ = try await fixture.synchronize(targets: [fixture.targets[1]])
        try raw.execute("UPDATE items SET local_device = NULL, local_inode = NULL")
        try finderMove(fixture, course2.relativePath, to: other.value)
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [fixture.targets[1]])
        #expect(fixture.upstream.downloadCount == 0)
        #expect(try await trackedFirst(fixture, course: 2).relativePath == other)
    }

    /// One file moved out of a folder that still exists is the user's choice about that file
    /// (*your place*), never a new folder for its whole module (D3 applies to renamed folders).
    @Test func singleFileMovedOutOfAFolderIsPlacedNotAModuleFolder() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 1", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 600, filename: "a.txt", value: "aaa", revision: "1", module: 150)
        _ = try await fixture.synchronize(targets: [target])
        let id = fixture.remoteID(course: 1, file: 600, module: 150, filename: "a.txt")
        let baseline = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id))
        try FileManager.default.createDirectory(at: fixture.root.appending(path: baseline.relativePath.value + ".keep"), withIntermediateDirectories: true)
        try finderMove(fixture, baseline.relativePath, to: "Course 1/Mie/a.txt")
        _ = try await fixture.synchronize(targets: [target])
        let after = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id))
        #expect(after.relativePath.value == "Course 1/Mie/a.txt")
        #expect(after.userPlacement == .placed)
        #expect(try await fixture.database.modulePathOverrides(rootID: fixture.rootID).isEmpty)
    }

    /// Interrupted renames from BeepBar are settled from the disk (sync-behavior §2.1): at the old place the
    /// rename did not happen, at the new place the baseline follows, nowhere the baseline stays.
    @Test(arguments: ["atSource", "atDestination", "nowhere"])
    func interruptedRenameIsSettledFromTheDisk(_ state: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        let destination = try RelativePath("Course 1/Renamed.txt")
        let identity = try #require(try await fixture.fileStore.regularFileIdentity(baseline.relativePath))
        try await fixture.database.beginLocalMove(rootID: fixture.rootID, PendingLocalMove(remoteID: baseline.remoteID, from: baseline.relativePath, to: destination, identity: identity, userPlacement: .placed, origin: .app))
        switch state {
        case "atDestination": try finderMove(fixture, baseline.relativePath, to: destination.value)
        case "nowhere": try FileManager.default.removeItem(at: fixture.root.appending(path: baseline.relativePath.value))
        default: break
        }
        try await LocalMoveJournal.recover(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore)
        #expect(try await fixture.database.pendingLocalMoves(rootID: fixture.rootID).isEmpty)
        let after = try await trackedFirst(fixture)
        #expect(after.relativePath == (state == "atDestination" ? destination : baseline.relativePath))
        #expect(after.userPlacement == (state == "atDestination" ? .placed : nil))
    }

    /// A rename asked while a sync holds the root waits for it, then runs: it never renames a
    /// file the sync is working on.
    @Test func renameWaitsForTheRunningSync() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        let lease = try await fixture.gate.acquire(.syncing(UUID()))
        let actions = LocalFileActions(rootID: fixture.rootID, rootURL: fixture.root, database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate)
        let rename = Task { try await actions.rename(baseline.relativePath, to: "Later.txt", expectedIdentity: nil) }
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(try await trackedFirst(fixture).relativePath == baseline.relativePath)
        await lease.release()
        let record = try await rename.value
        #expect(record.to.components.last == "Later.txt")
        #expect(try await trackedFirst(fixture).relativePath == record.to)
    }

    /// A tracked file deleted next to an untracked file of the user is downloaded again: only
    /// the same identity adopts a file, never a lone stranger in the course folder.
    @Test func deletedFileIsNotConfusedWithAnUntrackedOne() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        try FileManager.default.removeItem(at: fixture.root.appending(path: baseline.relativePath.value))
        try fixture.write("x", to: "Course 1/Mine/stranger.txt")
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 1)
        #expect(try await trackedFirst(fixture).relativePath == baseline.relativePath)
        #expect(fixture.contents("Course 1/Mine/stranger.txt") == "x")
    }

    /// A place held by a tracked file that is missing from disk is taken: a rename there and
    /// Undo of a move to the Trash there both refuse, so two tracked files never share a place.
    @Test func placeOfAMissingTrackedFileIsTaken() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let actions = actions(fixture)
        let first = try await trackedFirst(fixture)
        let second = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 1)))
        let third = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 2)))
        let trashed = try await actions.moveToTrash(first.relativePath, expectedIdentity: nil)
        _ = try await actions.rename(second.relativePath, to: first.relativePath.components.last!, expectedIdentity: nil)
        try FileManager.default.removeItem(at: fixture.root.appending(path: first.relativePath.value))
        await #expect(throws: LocalFileActionError.originTaken) { try await actions.undo(trashed) }
        await #expect(throws: LocalFileActionError.nameTaken) { try await actions.rename(third.relativePath, to: first.relativePath.components.last!, expectedIdentity: nil) }
        #expect(try await excluded(fixture).count == 1)
    }

    /// The names the rename field refuses, on each platform's rules.
    @Test func nameRules() {
        #expect(LocalFileActions.nameProblem("", windows: false) == .empty)
        #expect(LocalFileActions.nameProblem("  ", windows: false) == .empty)
        #expect(LocalFileActions.nameProblem("a/b.pdf", windows: false) == .forbiddenCharacter("/"))
        #expect(LocalFileActions.nameProblem("a:b.pdf", windows: false) == .forbiddenCharacter(":"))
        #expect(LocalFileActions.nameProblem("a?b.pdf", windows: false) == nil)
        #expect(LocalFileActions.nameProblem("a?b.pdf", windows: true) == .forbiddenCharacter("?"))
        #expect(LocalFileActions.nameProblem("CON.txt", windows: true) == .reservedName)
        #expect(LocalFileActions.nameProblem("com1", windows: true) == .reservedName)
        #expect(LocalFileActions.nameProblem("note.", windows: true) == .trailingDotOrSpace)
        #expect(LocalFileActions.nameProblem(".beepbar", windows: false) == .reservedName)
        #expect(LocalFileActions.nameProblem(String(repeating: "è", count: 200), windows: false) == .tooLong)
        #expect(LocalFileActions.nameProblem("Slide 1.pdf", windows: true) == nil)
        #expect(LocalFileActions.changesExtension(from: "a.pdf", to: "a.PDF") == false)
        #expect(LocalFileActions.changesExtension(from: "a.pdf", to: "a.txt"))
    }
}

// MARK: sync-behavior §2.2: Trash = excluded

extension SyncCoordinatorEndToEndTests {
    private func actions(_ fixture: Fixture) -> LocalFileActions {
        LocalFileActions(rootID: fixture.rootID, rootURL: fixture.root, database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate)
    }

    private func excluded(_ fixture: Fixture) async throws -> [ExcludedItem] {
        try await fixture.database.excludedItems(rootID: fixture.rootID)
    }

    /// A tracked file moved to the Trash from BeepBar is excluded: the next syncs download
    /// nothing for it and put nothing at its place (sync-behavior §2.2).
    @Test func trashedFileIsNotDownloadedAgain() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        let record = try await actions(fixture).moveToTrash(baseline.relativePath, expectedIdentity: nil)
        #expect(record.remoteID == baseline.remoteID)
        #expect(record.location != nil)
        #expect(fixture.contents(baseline.relativePath.value) == nil)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: baseline.remoteID) == nil)
        fixture.upstream.resetDownloadCount()
        let progress = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 0)
        #expect(progress.added == 0)
        #expect(fixture.contents(baseline.relativePath.value) == nil)
        #expect(try await excluded(fixture).map(\.phase) == [.excluded])
        #expect(try await fixture.changes().isEmpty)
    }

    /// An editor saving by rename between the check and the Trash call hands the Trash its new
    /// file instead of the verified one. The save goes back to its place, the original Moodle
    /// material is not excluded, and the call does not report success.
    @Test func trashThatTookAnEditorsRenamedSaveExcludesNothing() async throws {
        let swapped = OSAllocatedUnfairLock(initialState: false)
        let fixture = try await Fixture(beforeTrash: { url in
            guard swapped.withLock({ let was = $0; $0 = true; return !was }) else { return }
            try FileManager.default.moveItem(at: url, to: url.appendingPathExtension("bak"))
            try Data("editor save".utf8).write(to: url)
        })
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        let original = try #require(fixture.contents(baseline.relativePath.value))
        await #expect(throws: LocalFileActionError.changed) {
            try await actions(fixture).moveToTrash(baseline.relativePath, expectedIdentity: nil)
        }
        #expect(try await excluded(fixture).isEmpty)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: baseline.remoteID) != nil)
        // On Windows the save stays in the Recycle Bin, where the user can restore it.
        #expect(fixture.contents(baseline.relativePath.value) == (onWindows ? nil : "editor save"))
        #expect(fixture.trashedFiles().count == (onWindows ? 1 : 0))
        #expect(fixture.contents(baseline.relativePath.value + ".bak") == original)
    }

    /// D6: an excluded file updated on Moodle is not downloaded; each new revision is reported
    /// once, and the Esclusi row knows it was updated.
    @Test func excludedUpdateIsReportedOncePerRevision() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        _ = try await actions(fixture).moveToTrash(baseline.relativePath, expectedIdentity: nil)
        #expect(try await fixture.synchronize(targets: [target]).excludedUpdates.isEmpty)
        fixture.upstream.setFile(course: 1, file: 0, value: "new", revision: "2")
        fixture.upstream.resetDownloadCount()
        let first = try await fixture.synchronize(targets: [target])
        #expect(first.excludedUpdates.map(\.remoteID) == [baseline.remoteID])
        #expect(first.excludedUpdates.first?.fileName == baseline.relativePath.components.last)
        #expect(fixture.upstream.downloadCount == 0)
        #expect(try await excluded(fixture).first?.isUpdatedOnMoodle == true)
        #expect(try await fixture.synchronize(targets: [target]).excludedUpdates.isEmpty)
        fixture.upstream.setFile(course: 1, file: 0, value: "newer", revision: "3")
        fixture.upstream.setContentHash(course: 1, file: 0, hash: String(repeating: "c", count: 40))
        let second = try await fixture.synchronize(targets: [target]).excludedUpdates
        #expect(second.count == 1)
        #expect(second.first?.revision != first.excludedUpdates.first?.revision)
    }

    @Test(.disabled(if: onWindows, noUndoFromTheRecycleBin)) func undoTrashWaitsForInterruptedCourseRenameRecovery() async throws {
        let flush = FlushFailures()
        let fixture = try await Fixture(syncDirectory: { try flush.sync($0) })
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        let actions = actions(fixture)
        let record = try await actions.moveToTrash(baseline.relativePath, expectedIdentity: nil)
        let renamer = CourseFolderRenamer(database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate)
        flush.failNext(1)
        await #expect(throws: FileStoreError.mutationNotDurable) { try await renamer.rename(rootID: fixture.rootID, courseID: 1, from: "Course 1", to: "Renamed") }
        await #expect(throws: PendingCourseFolderRenameError()) { try await actions.undo(record) }
        _ = try await RecoveryCoordinator(rootID: fixture.rootID, database: fixture.database, fileStore: FileStore(root: fixture.root)).recover()
        let path = try RelativePath("Renamed/" + baseline.relativePath.components.dropFirst().joined(separator: "/"))
        #expect(try await excluded(fixture).first?.relativePath == path)
        try await actions.undo(record)
        #expect(fixture.contents(path.value) == "x")
    }

    @Test(.disabled(if: onWindows, noUndoFromTheRecycleBin)) func undoTrashAfterCourseRenameUsesNewFolder() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        let actions = actions(fixture)
        let record = try await actions.moveToTrash(baseline.relativePath, expectedIdentity: nil)
        let renamer = CourseFolderRenamer(database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate)
        try await renamer.rename(rootID: fixture.rootID, courseID: 1, from: "Course 1", to: "Renamed")
        let path = try RelativePath("Renamed/" + baseline.relativePath.components.dropFirst().joined(separator: "/"))
        #expect(try await excluded(fixture).first?.relativePath == path)
        try await actions.undo(record)
        #expect(fixture.contents(path.value) == "x")
        #expect(fixture.contents(baseline.relativePath.value) == nil)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: baseline.remoteID)?.relativePath == path)
    }

    @Test func undoTrashAfterCourseRenameRefusesOccupiedDestination() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        let actions = actions(fixture)
        let record = try await actions.moveToTrash(baseline.relativePath, expectedIdentity: nil)
        let renamer = CourseFolderRenamer(database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate)
        try await renamer.rename(rootID: fixture.rootID, courseID: 1, from: "Course 1", to: "Renamed")
        let path = "Renamed/" + baseline.relativePath.components.dropFirst().joined(separator: "/")
        try fixture.write("occupied", to: path)
        await #expect(throws: LocalFileActionError.originTaken) { try await actions.undo(record) }
        #expect(fixture.contents(path) == "occupied")
        #expect(try await excluded(fixture).count == 1)
    }

    /// Undo brings the user's version back and tracks it with the baseline it had (sync-behavior §2.2): an
    /// edited file stays edited, so the next sync keeps it and downloads nothing.
    @Test(.disabled(if: onWindows, noUndoFromTheRecycleBin)) func undoOfTrashKeepsTheEdits() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        try fixture.write("my notes", to: baseline.relativePath.value)
        let actions = actions(fixture)
        let record = try await actions.moveToTrash(baseline.relativePath, expectedIdentity: nil)
        #expect(record.wasLocallyModified)
        #expect(try await excluded(fixture).first?.isLocallyModified == true)
        try await actions.undo(record)
        #expect(fixture.contents(baseline.relativePath.value) == "my notes")
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: baseline.remoteID) == baseline)
        #expect(try await excluded(fixture).isEmpty)
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 0)
        #expect(fixture.contents(baseline.relativePath.value) == "my notes")
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).isEmpty)
    }

    /// Undo after a sync that saw a Moodle update: the old baseline comes back, so the next sync
    /// applies the update with the usual rules (an unedited file is replaced).
    @Test(.disabled(if: onWindows, noUndoFromTheRecycleBin)) func undoAfterAMoodleUpdateLetsTheNextSyncApplyIt() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        let actions = actions(fixture)
        let record = try await actions.moveToTrash(baseline.relativePath, expectedIdentity: nil)
        fixture.upstream.setFile(course: 1, file: 0, value: "new", revision: "2")
        _ = try await fixture.synchronize(targets: [target])
        try await actions.undo(record)
        #expect(fixture.contents(baseline.relativePath.value) == "x")
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.contents(baseline.relativePath.value) == "new")
    }

    /// Undo changes nothing when the place is taken or the item left the Trash.
    @Test(.disabled(if: onWindows, noUndoFromTheRecycleBin)) func undoOfTrashRefusesWhenItCannotPutItBack() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        let actions = actions(fixture)
        let record = try await actions.moveToTrash(baseline.relativePath, expectedIdentity: nil)
        try fixture.write("someone else", to: baseline.relativePath.value)
        await #expect(throws: LocalFileActionError.originTaken) { try await actions.undo(record) }
        try FileManager.default.removeItem(at: fixture.root.appending(path: baseline.relativePath.value))
        try FileManager.default.removeItem(at: try #require(record.location))
        await #expect(throws: LocalFileActionError.notInTrash) { try await actions.undo(record) }
        #expect(try await excluded(fixture).count == 1)
    }

    /// A file put back from the Trash by hand, at its place with the same identity, is tracked
    /// again at the next sync with its baseline, and nothing is downloaded (sync-behavior §2.2).
    @Test func putBackFromTheTrashIsRecognized() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        let record = try await actions(fixture).moveToTrash(baseline.relativePath, expectedIdentity: nil)
        try FileManager.default.moveItem(at: try #require(record.location), to: fixture.root.appending(path: baseline.relativePath.value))
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 0)
        #expect(try await trackedFirst(fixture) == baseline)
        #expect(try await excluded(fixture).isEmpty)
    }

    /// Another file at the excluded file's place is the user's, untracked; the exclusion stays.
    @Test func anotherFileAtTheExcludedPlaceIsLeftAlone() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        _ = try await actions(fixture).moveToTrash(baseline.relativePath, expectedIdentity: nil)
        try fixture.write("x", to: baseline.relativePath.value)
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await excluded(fixture).count == 1)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: baseline.remoteID) == nil)
    }

    /// «Scarica di nuovo» removes the exclusion and the file comes back at the next sync; when
    /// the user's copy is already back at its place, it is tracked and nothing is downloaded.
    @Test func downloadAgainBringsTheFileBack() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let actions = actions(fixture)
        let first = try await trackedFirst(fixture)
        _ = try await actions.moveToTrash(first.relativePath, expectedIdentity: nil)
        try await actions.downloadAgain(remoteID: first.remoteID)
        #expect(try await excluded(fixture).isEmpty)
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 1)
        #expect(fixture.contents(first.relativePath.value) == "x")

        // A copy with exactly the contents downloaded last time, back at its place.
        let again = try await trackedFirst(fixture)
        _ = try await actions.moveToTrash(again.relativePath, expectedIdentity: nil)
        try fixture.write("x", to: again.relativePath.value)
        try await actions.downloadAgain(remoteID: again.remoteID)
        #expect(try await trackedFirst(fixture).relativePath == again.relativePath)
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 0)
    }

    /// Removed from a course read in full: the exclusion is forgotten (sync-behavior §2.2).
    @Test func exclusionIsForgottenWhenMoodleRemovesTheFile() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        _ = try await actions(fixture).moveToTrash(baseline.relativePath, expectedIdentity: nil)
        fixture.upstream.failContents(course: 1, status: 500)
        _ = try? await fixture.synchronize(targets: [target])
        #expect(try await excluded(fixture).count == 1)
        fixture.upstream.restoreContents(course: 1)
        fixture.upstream.removeFile(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await excluded(fixture).isEmpty)
    }

    /// Uploaded again with the same contents: the exclusion moves to the new copy, which is not
    /// downloaded (sync-behavior §2.2, recognized as in §4.2).
    @Test func exclusionFollowsAReuploadWithTheSameContents() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.addFile(course: 1, file: 700, filename: "Slides.pdf", value: "slides", revision: "1", contentHash: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        _ = try await fixture.synchronize(targets: [target])
        let id = fixture.remoteID(course: 1, file: 700, filename: "Slides.pdf")
        let baseline = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id))
        _ = try await actions(fixture).moveToTrash(baseline.relativePath, expectedIdentity: nil)
        fixture.upstream.removeFile(course: 1, file: 700)
        fixture.upstream.addFile(course: 1, file: 701, filename: "Slides v2.pdf", value: "slides", revision: "1", contentHash: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 0)
        #expect(try await excluded(fixture).map(\.remoteID) == [fixture.remoteID(course: 1, file: 701, filename: "Slides v2.pdf")])
    }

    /// A file the Trash cannot take stays where it is, tracked, and nothing is excluded.
    @Test func fileTheTrashRefusesStaysTracked() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        fixture.trashRefuses.withLock { $0 = true }
        await #expect(throws: LocalFileActionError.trashUnavailable) { try await actions(fixture).moveToTrash(baseline.relativePath, expectedIdentity: nil) }
        #expect(fixture.contents(baseline.relativePath.value) == "x")
        #expect(try await trackedFirst(fixture) == baseline)
        #expect(try await excluded(fixture).isEmpty)
    }

    /// A file BeepBar does not track goes to the Trash with no exclusion, and Undo puts it back.
    @Test func untrackedFileGoesToTheTrashWithoutExclusion() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let path = try RelativePath("Course 1/Mine/notes.txt")
        try fixture.write("mine", to: path.value)
        let actions = actions(fixture)
        let record = try await actions.moveToTrash(path, expectedIdentity: nil)
        #expect(record.remoteID == nil)
        #expect(try await excluded(fixture).isEmpty)
        try FileManager.default.removeItem(at: fixture.root.appending(path: "Course 1/Mine"))
        guard !onWindows else { return } // no Undo from the Recycle Bin there (sync-behavior §2.2)
        try await actions.undo(record)
        #expect(fixture.contents(path.value) == "mine")
    }

    /// An interrupted move to the Trash is settled from the disk (sync-behavior §2.2): the file still at its
    /// place means it did not happen; gone means the exclusion is completed, without Undo.
    @Test(arguments: [true, false])
    func interruptedTrashIsSettledFromTheDisk(_ stillThere: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        let identity = try #require(try await fixture.fileStore.regularFileIdentity(baseline.relativePath))
        try await fixture.database.beginExclusion(rootID: fixture.rootID, ExcludedItem(remoteID: baseline.remoteID, courseID: baseline.courseID, moduleID: baseline.moduleID, relativePath: baseline.relativePath, baseSHA256: baseline.sha256, remoteRevision: baseline.remoteRevision, placement: nil, userPlacement: nil, localSHA256: baseline.sha256, isLocallyModified: false, identity: identity, trashLocation: nil, latestRemoteRevision: baseline.remoteRevision, remoteUpdatedAt: nil, notifiedRevision: nil, excludedAt: Date(), phase: .trashing))
        if !stillThere { try FileManager.default.moveItem(at: fixture.root.appending(path: baseline.relativePath.value), to: fixture.trashDirectory.appending(path: "gone.txt")) }
        try await ExclusionJournal.recover(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore)
        let rows = try await excluded(fixture)
        if stillThere {
            #expect(rows.isEmpty)
            #expect(try await trackedFirst(fixture) == baseline)
        } else {
            #expect(rows.map(\.phase) == [.excluded])
            #expect(rows.first?.trashLocation == nil)
            #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: baseline.remoteID) == nil)
        }
    }

    /// An older version downloaded the excluded file again: the baseline wins and the exclusion
    /// is dropped. Changing university forgets exclusions with that site's data.
    @Test func baselineWinsOverAnExclusionAndSiteChangeForgetsThem() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        _ = try await actions(fixture).moveToTrash(baseline.relativePath, expectedIdentity: nil)
        // What an older version does: it ignores the table and downloads the file again.
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: baseline)
        try fixture.write("x", to: baseline.relativePath.value)
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await excluded(fixture).isEmpty)
        #expect(try await trackedFirst(fixture).relativePath == baseline.relativePath)

        _ = try await actions(fixture).moveToTrash(baseline.relativePath, expectedIdentity: nil)
        #expect(try await excluded(fixture).count == 1)
        try await fixture.database.disableAllScopes(rootID: fixture.rootID)
        #expect(try await excluded(fixture).isEmpty)
    }
}

// MARK: sync-behavior §5.1: «Per settimana»

extension SyncCoordinatorEndToEndTests {
    private func organizer(_ fixture: Fixture) -> CourseLayoutOrganizer {
        CourseLayoutOrganizer(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate, apiClient: WeBeepAPIClient(policy: fixture.policy, transport: FixtureHTTPTransport(SyncFixtureProtocol.self)))
    }

    private func organize(_ fixture: Fixture, to layout: CourseLayout, moveEditedFiles: Bool = true) async throws -> CourseLayoutPreview {
        let client = WeBeepAPIClient(policy: fixture.policy, transport: FixtureHTTPTransport(SyncFixtureProtocol.self))
        let contents = try await client.fetchContents(courseID: 1, token: "test-token")
        let organizer = organizer(fixture)
        let preview = try await organizer.preview(courseID: 1, courseFolder: "Course 1", to: layout, contents: contents, moveEditedFiles: moveEditedFiles)
        try await organizer.apply(preview, courseFolder: "Course 1", token: "test-token")
        return preview
    }

    /// A Monday and a date in the following week, both well in the past.
    private static let monday = Date(timeIntervalSince1970: 1_759_752_000) // 2025-10-06 12:00 UTC
    private static let nextWeek = Date(timeIntervalSince1970: 1_760_443_200) // 2025-10-14 12:00 UTC

    private func weekFolder(_ date: Date) -> String { WeekLayout.folderName(weekStart: WeekLayout.weekStart(of: date)) }

    /// sync-behavior §5.1: the week comes from Moodle's publication date, Monday to Sunday, the folder name
    /// starts with the Monday's date.
    @Test func weekRules() {
        let utc = TimeZone(identifier: "UTC")!
        #expect(WeekLayout.weekStart(of: Self.monday, timeZone: utc) == "2025-10-06")
        #expect(WeekLayout.weekStart(of: Date(timeIntervalSince1970: 1_760_270_400), timeZone: utc) == "2025-10-06") // Sunday 12th
        #expect(WeekLayout.weekStart(of: Self.nextWeek, timeZone: utc) == "2025-10-13")
        #expect(WeekLayout.folderName(weekStart: "2025-10-06").hasPrefix("2025-10-06 · "))
        #expect(RemoteFileCandidate.publicationDate(0) == nil)
        #expect(RemoteFileCandidate.publicationDate(Date().addingTimeInterval(30 * 86_400).timeIntervalSince1970) == nil)
        #expect(RemoteFileCandidate.publicationDate(Self.monday.timeIntervalSince1970) == Self.monday)
        #expect(WeekLayout.datesDoNotSeparateWeeks(Array(repeating: "2025-10-06", count: 5)))
        #expect(!WeekLayout.datesDoNotSeparateWeeks(["2025-10-06", "2025-10-13", "2025-10-20", "2025-10-27", "2025-11-03"]))
    }

    /// Organizing per week moves each tracked file into its week's folder and fixes its week;
    /// the next sync downloads nothing and moves nothing, and a new file goes to its week.
    @Test func organizePerWeekThenSync() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.setCreated(course: 1, file: 0, at: Self.monday)
        fixture.upstream.setCreated(course: 1, file: 1, at: Self.nextWeek)
        _ = try await fixture.synchronize(targets: [target])
        let first = try await trackedFirst(fixture)
        let preview = try await organize(fixture, to: .week)
        #expect(preview.trackedCount == courseFiles)
        #expect(preview.files.count == courseFiles)
        let moved = try await trackedFirst(fixture)
        #expect(moved.relativePath.components[1] == weekFolder(Self.monday))
        #expect(moved.relativePath.components.last == first.relativePath.components.last)
        #expect(fixture.contents(moved.relativePath.value) == "x")
        #expect(fixture.contents(first.relativePath.value) == nil)
        let second = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 1)))
        #expect(second.relativePath.components[1] == weekFolder(Self.nextWeek))
        #expect(try await fixture.database.scope(rootID: fixture.rootID, courseID: 1)?.layout == .week)
        #expect(try await fixture.database.weekStarts(rootID: fixture.rootID)[moved.remoteID] == WeekLayout.weekStart(of: Self.monday))

        fixture.upstream.resetDownloadCount()
        let before = await fixture.database.writeCounters()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 0)
        #expect(await fixture.database.writeCounters().since(before).rowChanges == 0)
        #expect(try await trackedFirst(fixture) == moved)

        fixture.upstream.addFile(course: 1, file: 500, filename: "new.pdf", value: "new", revision: "1")
        fixture.upstream.setCreated(course: 1, file: 500, at: Self.nextWeek)
        _ = try await fixture.synchronize(targets: [target])
        let newFile = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 500, filename: "new.pdf")))
        #expect(newFile.relativePath.components[1] == weekFolder(Self.nextWeek))
        #expect(try await fixture.database.weekStarts(rootID: fixture.rootID)[newFile.remoteID] == WeekLayout.weekStart(of: Self.nextWeek))
    }

    /// The week is fixed once given: a later change of the date on Moodle moves nothing, and
    /// neither does a section moved on Moodle (sync-behavior §5.1).
    @Test func weekIsFixedAndMoodleMovesDoNotMoveFiles() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.setCreated(course: 1, file: 0, at: Self.monday)
        _ = try await fixture.synchronize(targets: [target])
        _ = try await organize(fixture, to: .week)
        let placed = try await trackedFirst(fixture)
        fixture.upstream.setCreated(course: 1, file: 0, at: Self.nextWeek)
        fixture.upstream.setSection(course: 1, name: "Altra sezione")
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await trackedFirst(fixture).relativePath == placed.relativePath)
        // Organizing again changes nothing either.
        let again = try await organize(fixture, to: .week)
        #expect(again.files.isEmpty)
    }

    /// sync-behavior §5.1: your place stays, your name is kept, edited files stay with the toggle off, files the
    /// user does not track never move; going back to «Come su WeBeep» restores Moodle's folders.
    @Test func organizeKeepsTheUsersChoicesAndGoesBack() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let actions = actions(fixture)
        let first = try await trackedFirst(fixture)
        let second = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 1)))
        let third = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 2)))
        let placed = try await actions.move(first.relativePath, toFolder: try RelativePath("Course 1/Mie"), expectedIdentity: nil)
        let renamed = try await actions.rename(second.relativePath, to: "Mio nome.txt", expectedIdentity: nil)
        try fixture.write("my notes", to: third.relativePath.value)
        try fixture.write("mine", to: "Course 1/untracked.txt")
        let preview = try await organize(fixture, to: .week, moveEditedFiles: false)
        #expect(preview.keptEdited == [third.relativePath])
        #expect(try await trackedFirst(fixture).relativePath == placed.to)
        let nowRenamed = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: second.remoteID))
        #expect(nowRenamed.relativePath.components.last == "Mio nome.txt")
        #expect(nowRenamed.relativePath != renamed.to)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: third.remoteID)?.relativePath == third.relativePath)
        #expect(fixture.contents("Course 1/untracked.txt") == "mine")

        _ = try await organize(fixture, to: .webeep)
        #expect(try await fixture.database.scope(rootID: fixture.rootID, courseID: 1)?.layout == .webeep)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: second.remoteID)?.relativePath == renamed.to)
        let fourth = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 3)))
        #expect(fourth.relativePath.components.count == first.relativePath.components.count)
        #expect(try await trackedFirst(fixture).relativePath == placed.to)
    }

    /// sync-behavior §5.1, «Sposta anche i file con le tue note» on (the default): an edited file moves with the
    /// layout as it is, never overwritten, and is still "Modifiche tue" afterwards (its baseline
    /// keeps the downloaded contents). Guards against a toggle that keeps edited files whatever
    /// its value, which `organizeKeepsTheUsersChoicesAndGoesBack` (toggle off) cannot see.
    @Test func organizeMovesEditedFilesWhenTheToggleIsOn() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.setCreated(course: 1, file: 0, at: Self.monday)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let first = try await trackedFirst(fixture)
        try fixture.write("my notes", to: first.relativePath.value)
        let preview = try await organize(fixture, to: .week)
        #expect(preview.keptEdited.isEmpty)
        let file = try #require(preview.files.first { $0.remoteID == first.remoteID })
        #expect(file.isEdited)
        let moved = try await trackedFirst(fixture)
        #expect(moved.relativePath == file.newPath)
        #expect(moved.relativePath.components[1] == weekFolder(Self.monday))
        #expect(fixture.contents(moved.relativePath.value) == "my notes")
        #expect(fixture.contents(first.relativePath.value) == nil)
        #expect(moved.sha256 == first.sha256)
    }

    #if os(Windows)
    /// The last file is open in a reader, so it can be read and not moved. Organizing stops with the others moved. With the
    /// file closed the next sync finishes the move; with it still open the sync gives the move up,
    /// every file stays tracked where it is, and the courses sync. They all used to fail until it was closed.
    @Test(arguments: [false, true])
    func organizeWithAFileOpenElsewhereDoesNotBlockTheSync(stillOpen: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        for file in 0..<courseFiles { fixture.upstream.setCreated(course: 1, file: file, at: Self.monday) }
        let targets = Array(fixture.targets.prefix(2))
        _ = try await fixture.synchronize(targets: targets)
        let lastID = fixture.remoteID(course: 1, file: courseFiles - 1)
        let last = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: lastID)).relativePath

        try await whileOpenElsewhere(fixture.root.appending(path: last.value), forWriting: false) {
            await #expect(throws: ModulePathMigrationError.unresolvedMove) { _ = try await organize(fixture, to: .week) }
            #expect(try await fixture.database.pendingLayoutMoves(rootID: fixture.rootID).count == 1)
            guard stillOpen else { return }
            let result = try await fixture.synchronize(targets: targets)
            #expect(result.failures == 0)
        }
        if !stillOpen {
            let result = try await fixture.synchronize(targets: targets)
            #expect(result.failures == 0)
        }

        #expect(try await fixture.database.pendingLayoutMoves(rootID: fixture.rootID).isEmpty)
        let isWeek = try await fixture.database.scope(rootID: fixture.rootID, courseID: 1)?.layout == .week
        #expect(isWeek == !stillOpen)
        #expect(try await trackedFirst(fixture).relativePath.components[1] == weekFolder(Self.monday))
        let lastNow = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: lastID)).relativePath
        #expect(stillOpen ? lastNow == last : lastNow.components[1] == weekFolder(Self.monday))
        for file in 0..<courseFiles {
            let baseline = try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: file))
            let path = try #require(baseline).relativePath.value
            #expect(fixture.contents(path) == "x")
        }
    }
    #endif

    /// A place held by a file BeepBar does not track blocks the operation, naming the path, and
    /// nothing moves.
    @Test func organizeIsBlockedByAnUntrackedFileAtADestination() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.setCreated(course: 1, file: 0, at: Self.monday)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let first = try await trackedFirst(fixture)
        let blocking = "Course 1/\(weekFolder(Self.monday))/" + first.relativePath.components.dropFirst().dropLast().last! + "/" + first.relativePath.components.last!
        try fixture.write("not BeepBar's", to: blocking)
        await #expect(throws: ModulePathMigrationError.destinationOccupied(blocking)) { _ = try await organize(fixture, to: .week) }
        #expect(try await trackedFirst(fixture) == first)
        #expect(try await fixture.database.scope(rootID: fixture.rootID, courseID: 1)?.layout == .webeep)
    }

    /// A change of layout interrupted by a crash is completed at the next start (sync-behavior §5.1).
    @Test func interruptedOrganizeIsCompleted() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.setCreated(course: 1, file: 0, at: Self.monday)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let first = try await trackedFirst(fixture)
        guard case .present(let snapshot) = try await fixture.fileStore.snapshotRegularFile(first.relativePath) else { Issue.record("missing"); return }
        let destination = try RelativePath("Course 1/\(weekFolder(Self.monday))/0.txt")
        try await fixture.database.beginLayoutMove(PendingLayoutMove(rootID: fixture.rootID, courseID: 1, layout: .week, files: [PendingLayoutMoveFile(remoteID: first.remoteID, oldPath: first.relativePath, newPath: destination, source: .present(snapshot), weekStart: "2025-10-06")]))
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(try await trackedFirst(fixture).relativePath == destination)
        #expect(fixture.contents(destination.value) == "x")
        #expect(try await fixture.database.pendingLayoutMoves(rootID: fixture.rootID).isEmpty)
        #expect(try await fixture.database.scope(rootID: fixture.rootID, courseID: 1)?.layout == .week)
    }

    /// A week folder renamed in Finder keeps its week: its files stay tracked there and a new
    /// file of that week goes to the new name (sync-behavior §5.1).
    @Test func renamedWeekFolderKeepsItsWeek() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        for file in 0..<courseFiles { fixture.upstream.setCreated(course: 1, file: file, at: Self.monday) }
        _ = try await fixture.synchronize(targets: [target])
        _ = try await organize(fixture, to: .week)
        try FileManager.default.moveItem(at: fixture.root.appending(path: "Course 1/\(weekFolder(Self.monday))"), to: fixture.root.appending(path: "Course 1/Prima settimana"))
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 0)
        let first = try await trackedFirst(fixture)
        #expect(first.relativePath.components[1] == "Prima settimana")
        #expect(first.userPlacement == nil)
        fixture.upstream.addFile(course: 1, file: 500, filename: "new.pdf", value: "new", revision: "1")
        fixture.upstream.setCreated(course: 1, file: 500, at: Self.monday)
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 500, filename: "new.pdf"))?.relativePath.components[1] == "Prima settimana")
    }
    /// Slice 3g (#344): the preview carries the whole tree the sheet draws (moving files plus
    /// `unmoved`, together every tracked file once), and `apply` reports each file it settles, up
    /// to the number of files that move, so step 3's bar is the move's real progress. Guards
    /// against a bar that lies (no calls, or a total that is not the plan's) and against a «Dopo»
    /// tree that drops the files that stay.
    @Test func organizePreviewListsEveryTrackedFileAndApplyReportsProgress() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.setCreated(course: 1, file: 0, at: Self.monday)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let first = try await trackedFirst(fixture)
        let placed = try await actions(fixture).move(first.relativePath, toFolder: try RelativePath("Course 1/Mie"), expectedIdentity: nil)
        let client = WeBeepAPIClient(policy: fixture.policy, transport: FixtureHTTPTransport(SyncFixtureProtocol.self))
        let contents = try await client.fetchContents(courseID: 1, token: "test-token")
        let organizer = organizer(fixture)
        let preview = try await organizer.preview(courseID: 1, courseFolder: "Course 1", to: .week, contents: contents)
        #expect(preview.unmoved.contains(placed.to))
        #expect(preview.files.count + preview.unmoved.count == preview.trackedCount)
        #expect(Set(preview.files.map(\.oldPath.value)).isDisjoint(with: preview.unmoved.map(\.value)))
        let calls = OSAllocatedUnfairLock(initialState: [(Int, Int)]())
        try await organizer.apply(preview, courseFolder: "Course 1", token: "test-token", progress: { done, total in calls.withLock { $0.append((done, total)) } })
        let reported = calls.withLock { $0 }
        #expect(reported.count == preview.files.count)
        #expect(reported.map(\.0) == Array(1...preview.files.count))
        #expect(reported.allSatisfy { $0.1 == preview.files.count })
    }
}

extension SyncCoordinatorEndToEndTests {
    private enum LayoutInterruption: Error { case stopped }

    /// #364: the real apply must journal its toggle before the first move. An in-place edit
    /// after interruption keeps its identity; recovery honors the saved policy after reopening.
    @Test(arguments: [false, true])
    func layoutRecoveryHonorsEditedFileToggle(_ moveEdited: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let first = try await trackedFirst(fixture)
        let dbURL = fixture.supportDirectory.appending(path: "state.sqlite")
        let store = try FileStore(root: fixture.root, beforeMove: { _, _ in
            let journals = try RawSQLite(url: dbURL).query("SELECT count(*) FROM pending_layout_move_files")
            #expect(journals == ["\(courseFiles)"])
            throw LayoutInterruption.stopped
        })
        let client = WeBeepAPIClient(policy: fixture.policy, transport: FixtureHTTPTransport(SyncFixtureProtocol.self))
        let organizer = CourseLayoutOrganizer(rootID: fixture.rootID, database: fixture.database, fileStore: store, gate: fixture.gate, apiClient: client)
        let contents = try await client.fetchContents(courseID: 1, token: "test-token")
        let preview = try await organizer.preview(courseID: 1, courseFolder: "Course 1", to: .week, contents: contents, moveEditedFiles: moveEdited)
        await #expect(throws: LayoutInterruption.self) { try await organizer.apply(preview, courseFolder: "Course 1", token: "test-token") }
        let reopened = try SyncDatabase(url: dbURL, durability: .unflushed)
        let journal = try #require(try await reopened.pendingLayoutMoves(rootID: fixture.rootID).first)
        let planned = try #require(journal.files.first { $0.remoteID == first.remoteID })
        #expect(planned.requiresUnchangedContents == !moveEdited)
        let identity = try await fixture.fileStore.regularFileIdentity(first.relativePath)
        let handle = try FileHandle(forWritingTo: fixture.root.appending(path: first.relativePath.value))
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("notes after interruption".utf8))
        try handle.close()
        #expect(try await fixture.fileStore.regularFileIdentity(first.relativePath) == identity)
        _ = try await LayoutMoveRecovery.recoverAll(rootID: fixture.rootID, database: reopened, fileStore: fixture.fileStore)
        let actual = try #require(try await reopened.baseline(rootID: fixture.rootID, remoteID: first.remoteID))
        #expect(actual.relativePath == (moveEdited ? planned.newPath : first.relativePath))
        #expect(fixture.contents(actual.relativePath.value) == "notes after interruption")
        #expect(actual.sha256 == first.sha256)
        #expect(try await reopened.pendingLayoutMoves(rootID: fixture.rootID).isEmpty)
    }

    /// #364: moving the only resource out of a week that still exists is *your place*, even
    /// when all the week's tracked files are now under a single new directory.
    @Test func movingSoleWeekResourceDoesNotRenameItsFolder() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        for file in 0..<courseFiles { fixture.upstream.setCreated(course: 1, file: file, at: Self.nextWeek) }
        // A single-file resource makes the sole file sit directly inside its week.
        fixture.upstream.addModule(course: 1, id: 150, section: "Lessons", name: "One", modname: "resource")
        fixture.upstream.addFile(course: 1, file: 500, filename: "one.pdf", value: "one", revision: "1", module: 150)
        fixture.upstream.setCreated(course: 1, file: 500, at: Self.monday)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        _ = try await organize(fixture, to: .week)
        let id = fixture.remoteID(course: 1, file: 500, module: 150, filename: "one.pdf")
        let before = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id))
        let folders = try await fixture.database.weekFolders(rootID: fixture.rootID, courseID: 1)
        try fixture.write("neighbour", to: "Course 1/\(weekFolder(Self.monday))/mine.txt")
        let destination = try RelativePath("Course 1/My notes/one.pdf")
        try FileManager.default.createDirectory(at: fixture.root.appending(path: "Course 1/My notes"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: fixture.root.appending(path: before.relativePath.value), to: fixture.root.appending(path: destination.value))
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id)?.userPlacement == .placed)
        #expect(try await fixture.database.weekFolders(rootID: fixture.rootID, courseID: 1) == folders)
        _ = try await organize(fixture, to: .webeep)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id)?.relativePath == destination)
        #expect(fixture.contents(destination.value) == "one")
        #expect(fixture.contents("Course 1/\(weekFolder(Self.monday))/mine.txt") == "neighbour")
    }

    /// #364: Organize must recognize a Finder rename before computing its move plan; an app
    /// rename would update the baseline itself and cannot expose this regression.
    @Test func organizeRecognizesFinderRenameWithoutSync() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.setCreated(course: 1, file: 0, at: Self.monday)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let first = try await trackedFirst(fixture)
        let renamed = try RelativePath((first.relativePath.components.dropLast() + ["My name.txt"]).joined(separator: "/"))
        try FileManager.default.moveItem(at: fixture.root.appending(path: first.relativePath.value), to: fixture.root.appending(path: renamed.value))
        _ = try await organize(fixture, to: .week)
        let after = try await trackedFirst(fixture)
        #expect(after.userPlacement == .renamed)
        #expect(after.relativePath.components.last == "My name.txt")
        #expect(after.relativePath.components[1] == weekFolder(Self.monday))
        #expect(fixture.contents(after.relativePath.value) == "x")
        #expect(fixture.contents(renamed.value) == nil)
    }

    /// #364: a failure after writing detected paths but before writing their week mapping must
    /// roll back the entire recognition. A restart can then recognize the rename again.
    @Test func weekFolderRecognitionRollsBackPathsAndMappingTogether() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        for file in 0..<courseFiles { fixture.upstream.setCreated(course: 1, file: file, at: Self.monday) }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        _ = try await organize(fixture, to: .week)
        let first = try await trackedFirst(fixture)
        try FileManager.default.moveItem(at: fixture.root.appending(path: "Course 1/\(weekFolder(Self.monday))"), to: fixture.root.appending(path: "Course 1/Renamed week"))
        let dbURL = fixture.supportDirectory.appending(path: "state.sqlite")
        let raw = try RawSQLite(url: dbURL)
        try raw.execute("CREATE TRIGGER fail_week_mapping BEFORE UPDATE ON week_folders BEGIN SELECT RAISE(ABORT, 'interrupted'); END")
        await #expect(throws: SyncDatabaseError.self) { _ = try await fixture.synchronize(targets: [fixture.targets[0]]) }
        let reopened = try SyncDatabase(url: dbURL, durability: .unflushed)
        #expect(try await reopened.baseline(rootID: fixture.rootID, remoteID: first.remoteID) == first)
        #expect(try await reopened.weekFolders(rootID: fixture.rootID, courseID: 1)[WeekLayout.weekStart(of: Self.monday)] == weekFolder(Self.monday))
        try raw.execute("DROP TRIGGER fail_week_mapping")
        fixture.upstream.addFile(course: 1, file: 500, filename: "new.pdf", value: "new", revision: "1")
        fixture.upstream.setCreated(course: 1, file: 500, at: Self.monday)
        let transport = FixtureHTTPTransport(SyncFixtureProtocol.self)
        let client = WeBeepAPIClient(policy: fixture.policy, transport: transport)
        let coordinator = try SyncCoordinator(rootID: fixture.rootID, rootURL: fixture.root, database: reopened, gate: fixture.gate, apiClient: client, downloader: RemoteDownloader(transport: transport, policy: fixture.policy), fileStore: fixture.fileStore)
        _ = try await coordinator.synchronize(targets: [fixture.targets[0]], token: "test-token", mode: .manual, networkAccess: .unrestricted) { _ in }
        let organizer = CourseLayoutOrganizer(rootID: fixture.rootID, database: reopened, fileStore: fixture.fileStore, gate: fixture.gate, apiClient: client)
        let contents = try await client.fetchContents(courseID: 1, token: "test-token")
        let preview = try await organizer.preview(courseID: 1, courseFolder: "Course 1", to: .week, contents: contents)
        try await organizer.apply(preview, courseFolder: "Course 1", token: "test-token")
        let tracked = try await reopened.baselines(rootID: fixture.rootID)
        #expect(tracked.count == courseFiles + 1)
        #expect(tracked.values.allSatisfy { $0.relativePath.components[1] == "Renamed week" && $0.userPlacement == nil })
    }

    /// #364: legacy/rollback baselines missing their week are repaired on the no-work branch,
    /// then normal unchanged syncs make no writes (including empty transactions).
    @Test func unchangedSyncRepairsOnlyMissingWeeks() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        fixture.upstream.setCreated(course: 1, file: 0, at: Self.monday)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        _ = try await organize(fixture, to: .week)
        let first = try await trackedFirst(fixture)
        let raw = try RawSQLite(url: fixture.supportDirectory.appending(path: "state.sqlite"))
        try raw.execute("UPDATE items SET week_start = NULL WHERE remote_id = '\(first.remoteID)'")
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(fixture.upstream.downloadCount == 0)
        #expect(try await fixture.database.weekStarts(rootID: fixture.rootID)[first.remoteID] == WeekLayout.weekStart(of: Self.monday))
        let before = await fixture.database.writeCounters()
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(await fixture.database.writeCounters().since(before) == SyncDatabaseWriteCounters())
    }

    /// #364 P2: interruption at a real filesystem move sees the committed journal through an
    /// independent SQLite connection. Cover no moves, a partial batch, and all moves before commit;
    /// an occupied remaining destination causes safe abandonment without replacing either copy.
    @Test(arguments: [0, 1, courseFiles], [false, true])
    func realOrganizeJournalsBeforeMovingAndRecovers(_ completedMoves: Int, _ occupy: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let count = OSAllocatedUnfairLock(initialState: 0)
        let dbURL = fixture.supportDirectory.appending(path: "state.sqlite")
        let store = try FileStore(root: fixture.root, beforeMove: { _, _ in
            let rows = try RawSQLite(url: dbURL).query("SELECT count(*) FROM pending_layout_move_files")
            #expect(rows == ["\(courseFiles)"])
            try count.withLock { value in
                if value == completedMoves { throw LayoutInterruption.stopped }
                value += 1
            }
        })
        let client = WeBeepAPIClient(policy: fixture.policy, transport: FixtureHTTPTransport(SyncFixtureProtocol.self))
        let organizer = CourseLayoutOrganizer(rootID: fixture.rootID, database: fixture.database, fileStore: store, gate: fixture.gate, apiClient: client, interruption: { step in
            if completedMoves == courseFiles && step == .filesystemChanged { throw LayoutInterruption.stopped }
        })
        let contents = try await client.fetchContents(courseID: 1, token: "test-token")
        let preview = try await organizer.preview(courseID: 1, courseFolder: "Course 1", to: .week, contents: contents)
        await #expect(throws: LayoutInterruption.self) { try await organizer.apply(preview, courseFolder: "Course 1", token: "test-token") }
        let reopened = try SyncDatabase(url: dbURL, durability: .unflushed)
        let journal = try #require(try await reopened.pendingLayoutMoves(rootID: fixture.rootID).first)
        var moved = 0
        var remaining: PendingLayoutMoveFile?
        for file in journal.files {
            if fixture.contents(file.newPath.value) != nil { moved += 1 }
            else { remaining = file }
        }
        #expect(moved == completedMoves)
        let blocked = occupy ? remaining : nil
        if let blocked { try fixture.write("untracked occupant", to: blocked.newPath.value) }
        let abandoned = try await LayoutMoveRecovery.recoverAll(rootID: fixture.rootID, database: reopened, fileStore: fixture.fileStore)
        #expect(abandoned.isEmpty == (blocked == nil))
        #expect(try await reopened.pendingLayoutMoves(rootID: fixture.rootID).isEmpty)
        #expect(try await reopened.scope(rootID: fixture.rootID, courseID: 1)?.layout == (blocked == nil ? .week : .webeep))
        for file in journal.files {
            let baseline = try #require(try await reopened.baseline(rootID: fixture.rootID, remoteID: file.remoteID))
            #expect(fixture.contents(baseline.relativePath.value) == "x")
            if blocked == nil { #expect(baseline.relativePath == file.newPath) }
        }
        if let blocked {
            #expect(fixture.contents(blocked.newPath.value) == "untracked occupant")
            #expect(fixture.contents(blocked.oldPath.value) == "x")
        }
    }
}

extension SyncCoordinatorEndToEndTests {
    /// P1: a directory sitting at a remaining destination of an interrupted Organize is a blocker,
    /// not a probe failure. The sync abandons the move, reconciles the files already moved, never
    /// touches the directory, and goes on instead of failing with `ioFailure` on every run.
    @Test func interruptedOrganizeWithDirectoryAtDestinationDoesNotBlockSync() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let count = OSAllocatedUnfairLock(initialState: 0)
        let dbURL = fixture.supportDirectory.appending(path: "state.sqlite")
        let store = try FileStore(root: fixture.root, beforeMove: { _, _ in
            try count.withLock { value in
                if value == 1 { throw LayoutInterruption.stopped }
                value += 1
            }
        })
        let client = WeBeepAPIClient(policy: fixture.policy, transport: FixtureHTTPTransport(SyncFixtureProtocol.self))
        let organizer = CourseLayoutOrganizer(rootID: fixture.rootID, database: fixture.database, fileStore: store, gate: fixture.gate, apiClient: client)
        let contents = try await client.fetchContents(courseID: 1, token: "test-token")
        let preview = try await organizer.preview(courseID: 1, courseFolder: "Course 1", to: .week, contents: contents)
        await #expect(throws: LayoutInterruption.self) { try await organizer.apply(preview, courseFolder: "Course 1", token: "test-token") }
        let reopened = try SyncDatabase(url: dbURL, durability: .unflushed)
        let journal = try #require(try await reopened.pendingLayoutMoves(rootID: fixture.rootID).first)
        let movedFile = try #require(journal.files.first { fixture.contents($0.newPath.value) != nil })
        let remaining = try #require(journal.files.first { fixture.contents($0.newPath.value) == nil })
        let blocker = fixture.root.appending(path: remaining.newPath.value)
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: blocker.appending(path: "mine.txt"))

        let abandoned = try await LayoutMoveRecovery.recoverAll(rootID: fixture.rootID, database: reopened, fileStore: fixture.fileStore)
        #expect(abandoned == [journal.id])
        #expect(try await reopened.pendingLayoutMoves(rootID: fixture.rootID).isEmpty)
        #expect(try await reopened.baseline(rootID: fixture.rootID, remoteID: movedFile.remoteID)?.relativePath == movedFile.newPath)
        #expect(try await reopened.baseline(rootID: fixture.rootID, remoteID: remaining.remoteID)?.relativePath == remaining.oldPath)
        #expect(fixture.contents(remaining.oldPath.value) == "x")
        #expect(try String(contentsOf: blocker.appending(path: "mine.txt"), encoding: .utf8) == "keep")
    }

    /// Same state, through the sync entry point: the run must not fail on the journal.
    @Test func syncProceedsPastOrganizeJournalBlockedByDirectory() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let count = OSAllocatedUnfairLock(initialState: 0)
        let store = try FileStore(root: fixture.root, beforeMove: { _, _ in
            try count.withLock { value in
                if value == 1 { throw LayoutInterruption.stopped }
                value += 1
            }
        })
        let client = WeBeepAPIClient(policy: fixture.policy, transport: FixtureHTTPTransport(SyncFixtureProtocol.self))
        let organizer = CourseLayoutOrganizer(rootID: fixture.rootID, database: fixture.database, fileStore: store, gate: fixture.gate, apiClient: client)
        let contents = try await client.fetchContents(courseID: 1, token: "test-token")
        let preview = try await organizer.preview(courseID: 1, courseFolder: "Course 1", to: .week, contents: contents)
        await #expect(throws: LayoutInterruption.self) { try await organizer.apply(preview, courseFolder: "Course 1", token: "test-token") }
        let journal = try #require(try await fixture.database.pendingLayoutMoves(rootID: fixture.rootID).first)
        let remaining = try #require(journal.files.first { fixture.contents($0.newPath.value) == nil })
        let blocker = fixture.root.appending(path: remaining.newPath.value)
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        for _ in 0..<2 {
            _ = try await fixture.synchronize(targets: [fixture.targets[0]])
            #expect(try await fixture.database.pendingLayoutMoves(rootID: fixture.rootID).isEmpty)
        }
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: blocker.path, isDirectory: &isDirectory) && isDirectory.boolValue)
    }
}

extension SyncCoordinatorEndToEndTests {
    /// #364: stop exactly after the download baseline commits, before the old best-effort
    /// recording point. Compute the chosen week in a different zone across Monday, without
    /// mutating the process-global time zone. Restart and Organize use the current zone instead.
    @Test(arguments: [JournalStep.journaled, .filesystemChanged, .committed])
    func downloadWeekSurvivesInterruptionAndDifferentTimeZone(_ step: JournalStep) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let published = Date(timeIntervalSince1970: 1_759_708_800) // 2025-10-06 00:00 UTC
        let currentWeek = WeekLayout.weekStart(of: published)
        let choices = [TimeZone(secondsFromGMT: -12 * 3600)!, TimeZone(secondsFromGMT: 14 * 3600)!]
        let originalWeek = try #require(choices.map { WeekLayout.weekStart(of: published, timeZone: $0) }.first { $0 != currentWeek })
        fixture.upstream.addFile(course: 1, file: 500, filename: "new.pdf", value: "new", revision: "1")
        fixture.upstream.setCreated(course: 1, file: 500, at: published)
        let id = fixture.remoteID(course: 1, file: 500, filename: "new.pdf")
        let destination = try RelativePath("Course 1/\(WeekLayout.folderName(weekStart: originalWeek))/Lezioni/new.pdf")
        let stage = try await fixture.fileStore.createStage()
        try await fixture.fileStore.write(Data("new".utf8), to: stage)
        let artifact = try await fixture.fileStore.finalize(stage)
        let transaction = SyncTransactionCoordinator(database: fixture.database, fileStore: fixture.fileStore, interruption: { actual in
            if actual == step { throw LayoutInterruption.stopped }
        })
        await #expect(throws: LayoutInterruption.self) {
            _ = try await transaction.install(rootID: fixture.rootID, remoteID: id, courseID: 1, moduleID: 100, destination: destination, expectedLocal: .missing, remote: RemoteState(sha256: artifact.sha256, revision: String(repeating: "a", count: 40)), artifact: artifact, weekStart: originalWeek)
        }
        let reopened = try SyncDatabase(url: fixture.supportDirectory.appending(path: "state.sqlite"), durability: .unflushed)
        let pending = try #require(try await reopened.pendingOperations(rootID: fixture.rootID).first)
        #expect(pending.weekStart == originalWeek)
        if step == .committed {
            #expect(try await reopened.weekStarts(rootID: fixture.rootID)[id] == originalWeek)
        }
        let recovery = try await RecoveryCoordinator(rootID: fixture.rootID, database: reopened, fileStore: fixture.fileStore).recover()
        #expect(recovery.unresolved.isEmpty)
        #expect(try await reopened.weekStarts(rootID: fixture.rootID)[id] == originalWeek)
        let client = WeBeepAPIClient(policy: fixture.policy, transport: FixtureHTTPTransport(SyncFixtureProtocol.self))
        let contents = try await client.fetchContents(courseID: 1, token: "test-token")
        let organizer = CourseLayoutOrganizer(rootID: fixture.rootID, database: reopened, fileStore: fixture.fileStore, gate: fixture.gate, apiClient: client)
        let preview = try await organizer.preview(courseID: 1, courseFolder: "Course 1", to: .week, contents: contents)
        try await organizer.apply(preview, courseFolder: "Course 1", token: "test-token")
        #expect(try await reopened.baseline(rootID: fixture.rootID, remoteID: id)?.relativePath == destination)
        #expect(fixture.contents(destination.value) == "new")
    }
}

extension SyncCoordinatorEndToEndTests {
    @Test(.disabled(if: onWindows, noUndoFromTheRecycleBin)) func trashUndoPreservesAssignedWeek() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        _ = try await organize(fixture, to: .week)
        let baseline = try await trackedFirst(fixture)
        let week = try #require(try await fixture.database.weekStarts(rootID: fixture.rootID)[baseline.remoteID])
        let actions = actions(fixture)
        let record = try await actions.moveToTrash(baseline.relativePath, expectedIdentity: nil)
        try await actions.undo(record)
        #expect(try await fixture.database.weekStarts(rootID: fixture.rootID)[baseline.remoteID] == week)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: baseline.remoteID)?.relativePath == baseline.relativePath)
    }

    /// #364: observe the baseline's INSERT itself, before any post-run recording can hide a
    /// missing week. Covers coordinator → batch → engine → install, and batch → adoption.
    @Test(arguments: [false, true])
    func weeklyDownloadAndAdoptionHaveWeekAtBaselineWrite(_ adoption: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        _ = try await organize(fixture, to: .week)
        fixture.upstream.addFile(course: 1, file: 500, filename: "new.pdf", value: "new", revision: "1")
        fixture.upstream.setCreated(course: 1, file: 500, at: Self.nextWeek)
        let client = WeBeepAPIClient(policy: fixture.policy, transport: FixtureHTTPTransport(SyncFixtureProtocol.self))
        let contents = try await client.fetchContents(courseID: 1, token: "test-token")
        let id = fixture.remoteID(course: 1, file: 500, filename: "new.pdf")
        let file = try #require(contents.sections.flatMap(\.modules).flatMap(\.files).first { $0.id == id })
        let week = WeekLayout.weekStart(of: Self.nextWeek)
        let destination = try LocalPathPolicy.destination(courseFolder: "Course 1", file: file, weekFolder: WeekLayout.folderName(weekStart: week))
        let raw = try RawSQLite(url: fixture.supportDirectory.appending(path: "state.sqlite"))
        try raw.execute("CREATE TRIGGER require_atomic_week BEFORE INSERT ON items WHEN NEW.remote_id = '\(id)' AND NEW.week_start IS NULL BEGIN SELECT RAISE(ABORT, 'week missing at baseline commit'); END")
        let result: SyncProgress
        if adoption {
            try fixture.write("new", to: destination.value)
            let runner = ManualSyncRun(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate, downloader: RemoteDownloader(transport: FixtureHTTPTransport(SyncFixtureProtocol.self), policy: fixture.policy), networkAccess: .unrestricted)
            result = try await runner.start(items: [PreparedSyncItem(remote: file, destination: destination, weekStart: week)], token: "test-token") { _ in }
        } else {
            result = try await fixture.synchronize(targets: [fixture.targets[0]])
        }
        #expect(result.failures == 0)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id)?.relativePath == destination)
        #expect(try await fixture.database.weekStarts(rootID: fixture.rootID)[id] == week)
        #expect(fixture.contents(destination.value) == "new")
    }
}

// MARK: Review of #362 (sync-behavior §2.1, §2.2)

extension SyncCoordinatorEndToEndTests {
    /// P1: a baseline spelled with other letter case is the file acted on only when the file at
    /// the baseline's own spelling has the same identity, which is true on a disk that ignores
    /// case and false on a case-sensitive one. Guards against renaming or trashing an untracked
    /// `C/Slide.pdf` moving or excluding the tracked `C/slide.pdf`.
    @Test func anotherSpellingIsTheTrackedFileOnlyWhenItIsTheSameFile() async throws {
        let tracked = Baseline(remoteID: "f", relativePath: try RelativePath("C/slide.pdf"), sha256: "s", remoteRevision: "1")
        let baselines = ["f": tracked]
        let acted = DirectoryIdentity(device: 1, inode: 2)
        let other = DirectoryIdentity(device: 1, inode: 3)
        let twin = try RelativePath("C/Slide.pdf")
        // Case-insensitive disk: both spellings reach the same file.
        let sameFile = try await LocalFileActions.trackedFile(at: twin, identity: acted, in: baselines) { _ in acted }
        #expect(sameFile == tracked)
        // Case-sensitive disk: the tracked spelling is another file, or no file at all.
        let otherFile = try await LocalFileActions.trackedFile(at: twin, identity: acted, in: baselines) { _ in other }
        let missingFile = try await LocalFileActions.trackedFile(at: twin, identity: acted, in: baselines) { _ in nil }
        #expect(otherFile == nil)
        #expect(missingFile == nil)
        // The exact spelling needs no lookup.
        let exactFile = try await LocalFileActions.trackedFile(at: tracked.relativePath, identity: acted, in: baselines) { _ in throw FileStoreError.ioFailure }
        #expect(exactFile == tracked)
    }

    /// P1 end to end, on a case-sensitive volume (Linux; on macOS set `BEEPBAR_TEST_TMPDIR` to a
    /// folder on a case-sensitive APFS volume). Skipped where the temporary volume ignores case: there the
    /// two spellings cannot coexist. Renaming and trashing the untracked twin leave the tracked
    /// file's baseline, place and contents alone and exclude nothing.
    @Test(.enabled(if: !temporaryVolumeIgnoresCase, "needs a case-sensitive temporary volume"))
    func actingOnAnUntrackedCaseTwinLeavesTheTrackedFileAlone() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.addFile(course: 1, file: 500, filename: "slide.txt", value: "moodle", revision: "1")
        _ = try await fixture.synchronize(targets: [target])
        let id = fixture.remoteID(course: 1, file: 500, filename: "slide.txt")
        let tracked = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id))
        let twin = try RelativePath(tracked.relativePath.components.dropLast().joined(separator: "/") + "/Slide.txt")
        try fixture.write("mine", to: twin.value)
        let actions = actions(fixture)
        let renamed = try await actions.rename(twin, to: "Mine.txt", expectedIdentity: nil)
        #expect(renamed.remoteID == nil)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id) == tracked)
        try fixture.write("mine again", to: twin.value)
        let trashed = try await actions.moveToTrash(twin, expectedIdentity: nil)
        #expect(trashed.remoteID == nil)
        #expect(try await excluded(fixture).isEmpty)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id) == tracked)
        #expect(fixture.contents(tracked.relativePath.value) == "moodle")
    }

    @Test(.disabled(if: onWindows, noUndoFromTheRecycleBin)) func undoTrashAfterReuploadAndCourseRename() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.addFile(course: 1, file: 700, filename: "Slides.pdf", value: "slides", revision: "1", contentHash: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        _ = try await fixture.synchronize(targets: [target])
        let id = fixture.remoteID(course: 1, file: 700, filename: "Slides.pdf")
        let baseline = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id))
        let actions = actions(fixture)
        let record = try await actions.moveToTrash(baseline.relativePath, expectedIdentity: nil)
        fixture.upstream.removeFile(course: 1, file: 700)
        fixture.upstream.addFile(course: 1, file: 701, filename: "Slides v2.pdf", value: "slides", revision: "1", contentHash: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        _ = try await fixture.synchronize(targets: [target])
        let newID = fixture.remoteID(course: 1, file: 701, filename: "Slides v2.pdf")
        let renamer = CourseFolderRenamer(database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate)
        try await renamer.rename(rootID: fixture.rootID, courseID: 1, from: "Course 1", to: "Renamed")
        let path = try RelativePath("Renamed/" + baseline.relativePath.components.dropFirst().joined(separator: "/"))
        try await actions.undo(record)
        #expect(fixture.contents(path.value) == "slides")
        #expect(try await excluded(fixture).isEmpty)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: newID)?.relativePath == path)
    }

    /// P2: Undo of «Sposta nel Cestino» after a sync handed the exclusion to Moodle's re-upload
    /// (which rewrites its remote id) still finds it, by identity, and puts the file back
    /// tracked under the new id. Guards against Undo saying «Non è più nel Cestino» for a file
    /// that is in the Trash.
    @Test(.disabled(if: onWindows, noUndoFromTheRecycleBin)) func undoOfTrashFindsTheExclusionAReuploadTookOver() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.addFile(course: 1, file: 700, filename: "Slides.pdf", value: "slides", revision: "1", contentHash: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        _ = try await fixture.synchronize(targets: [target])
        let id = fixture.remoteID(course: 1, file: 700, filename: "Slides.pdf")
        let baseline = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id))
        let actions = actions(fixture)
        let record = try await actions.moveToTrash(baseline.relativePath, expectedIdentity: nil)
        fixture.upstream.removeFile(course: 1, file: 700)
        fixture.upstream.addFile(course: 1, file: 701, filename: "Slides v2.pdf", value: "slides", revision: "1", contentHash: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        _ = try await fixture.synchronize(targets: [target])
        let newID = fixture.remoteID(course: 1, file: 701, filename: "Slides v2.pdf")
        #expect(try await excluded(fixture).map(\.remoteID) == [newID])
        try await actions.undo(record)
        #expect(fixture.contents(baseline.relativePath.value) == "slides")
        #expect(try await excluded(fixture).isEmpty)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: newID)?.relativePath == baseline.relativePath)
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 0)
    }

    /// P2: Undo after a sync in which Moodle removed the file (and the exclusion was forgotten)
    /// puts the file back from the Trash, untracked, instead of refusing; the next sync leaves it.
    @Test(.disabled(if: onWindows, noUndoFromTheRecycleBin)) func undoOfTrashAfterMoodleRemovedTheFileRestoresItUntracked() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        try fixture.write("my notes", to: baseline.relativePath.value)
        let actions = actions(fixture)
        let record = try await actions.moveToTrash(baseline.relativePath, expectedIdentity: nil)
        fixture.upstream.removeFile(course: 1, file: 0)
        _ = try await fixture.synchronize(targets: [target])
        #expect(try await excluded(fixture).isEmpty)
        try await actions.undo(record)
        #expect(fixture.contents(baseline.relativePath.value) == "my notes")
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: baseline.remoteID) == nil)
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 0)
        #expect(fixture.contents(baseline.relativePath.value) == "my notes")
    }

    /// P2: a rename that reached the disk, whose commit the database refuses (a full disk, a
    /// lock), keeps its journal row and fails recovery; once the database works the next recovery
    /// commits it. Guards against the row being dropped, after which the renamed file would be
    /// downloaded again at its old place.
    @Test func aCommitTheDatabaseRefusesKeepsTheRenameJournal() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        let destination = try RelativePath("Course 1/Renamed.txt")
        let identity = try #require(try await fixture.fileStore.regularFileIdentity(baseline.relativePath))
        try await fixture.database.beginLocalMove(rootID: fixture.rootID, PendingLocalMove(remoteID: baseline.remoteID, from: baseline.relativePath, to: destination, identity: identity, userPlacement: .placed, origin: .app))
        try finderMove(fixture, baseline.relativePath, to: destination.value)
        let raw = try RawSQLite(url: fixture.supportDirectory.appending(path: "state.sqlite"))
        try raw.execute("CREATE TRIGGER refuse_move BEFORE UPDATE OF relative_path ON items BEGIN SELECT RAISE(ABORT, 'injected failure'); END")
        await #expect(throws: (any Error).self) { try await LocalMoveJournal.recover(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore) }
        #expect(try await fixture.database.pendingLocalMoves(rootID: fixture.rootID).map(\.to) == [destination])
        #expect(try await trackedFirst(fixture).relativePath == baseline.relativePath)
        try raw.execute("DROP TRIGGER refuse_move")
        try await LocalMoveJournal.recover(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore)
        #expect(try await fixture.database.pendingLocalMoves(rootID: fixture.rootID).isEmpty)
        #expect(try await trackedFirst(fixture).relativePath == destination)
    }

    /// Only a baseline already at the journal's destination proves a failed commit happened.
    /// A missing baseline or a third path must retain the row and surface the error (#362).
    @Test(arguments: ["missing", "elsewhere", "destination"])
    func aFailedRenameCommitIsDiscardedOnlyAtItsDestination(_ state: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        let destination = try RelativePath("Course 1/Renamed.txt")
        let identity = try #require(try await fixture.fileStore.regularFileIdentity(baseline.relativePath))
        let move = PendingLocalMove(remoteID: baseline.remoteID, from: baseline.relativePath, to: destination, identity: identity, userPlacement: .placed, origin: .app)
        try await fixture.database.beginLocalMove(rootID: fixture.rootID, move)
        try finderMove(fixture, baseline.relativePath, to: destination.value)
        let raw = try RawSQLite(url: fixture.supportDirectory.appending(path: "state.sqlite"))
        // These paths are fixed fixture values, never user input.
        if state == "missing" {
            try raw.execute("DELETE FROM items WHERE relative_path = '\(baseline.relativePath.value)'")
        } else {
            let elsewhere = try RelativePath("Course 1/Elsewhere.txt")
            let path = state == "destination" ? destination : elsewhere
            try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: baseline.moved(to: path, userPlacement: .placed))
        }
        if state == "destination" {
            try await LocalMoveJournal.recover(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore)
            let pending = try await fixture.database.pendingLocalMoves(rootID: fixture.rootID)
            #expect(pending.isEmpty)
        } else {
            await #expect(throws: (any Error).self) {
                try await LocalMoveJournal.recover(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore)
            }
            let pending = try await fixture.database.pendingLocalMoves(rootID: fixture.rootID)
            #expect(pending == [move])
        }
        #expect(fixture.contents(destination.value) == "x")
    }

    /// P2: a crash before the Trash call, then an app's safe save at the place (a new inode):
    /// the file never left, so recovery drops the row and keeps the baseline (sync-behavior §2.2, "the file
    /// still at its place means nothing happened"). Guards against completing an exclusion,
    /// which would untrack the user's file and stop its updates.
    @Test func interruptedTrashWithASafeSaveAtThePlaceIsDropped() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        let identity = try #require(try await fixture.fileStore.regularFileIdentity(baseline.relativePath))
        try await fixture.database.beginExclusion(rootID: fixture.rootID, ExcludedItem(remoteID: baseline.remoteID, courseID: baseline.courseID, moduleID: baseline.moduleID, relativePath: baseline.relativePath, baseSHA256: baseline.sha256, remoteRevision: baseline.remoteRevision, placement: nil, userPlacement: nil, localSHA256: baseline.sha256, isLocallyModified: false, identity: identity, trashLocation: nil, latestRemoteRevision: baseline.remoteRevision, remoteUpdatedAt: nil, notifiedRevision: nil, excludedAt: Date(), phase: .trashing))
        // A safe save: a new file written beside it, then renamed over it.
        let place = fixture.root.appending(path: baseline.relativePath.value)
        let saved = place.deletingLastPathComponent().appending(path: ".saving")
        try Data("saved by an app".utf8).write(to: saved)
        #expect(rename(saved.path, place.path) == 0)
        #expect(try await fixture.fileStore.regularFileIdentity(baseline.relativePath) != identity)
        try await ExclusionJournal.recover(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.fileStore)
        #expect(try await excluded(fixture).isEmpty)
        #expect(try await trackedFirst(fixture) == baseline)
    }

    /// P2 (quiet at rest): a folder now at a tracked file's place makes no sync list the course
    /// folder or hash anything, even for a baseline from an older version with a same-size
    /// untracked file beside it. Guards against every sync re-reading that file.
    @Test func aFolderAtATrackedPlaceIsNotLookedForElsewhere() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let raw = try RawSQLite(url: fixture.supportDirectory.appending(path: "state.sqlite"))
        try raw.execute("UPDATE items SET local_device = NULL, local_inode = NULL")
        let baseline = try await trackedFirst(fixture)
        try FileManager.default.removeItem(at: fixture.root.appending(path: baseline.relativePath.value))
        try FileManager.default.createDirectory(at: fixture.root.appending(path: baseline.relativePath.value), withIntermediateDirectories: true)
        try fixture.write("y", to: "Course 1/Mine/same size.txt")
        for _ in 0..<2 {
            let before = await fixture.fileStore.counters()
            _ = try await fixture.synchronize(targets: [target])
            #expect(await fixture.fileStore.counters().since(before).filesHashed == 0)
        }
        #expect(try await trackedFirst(fixture).relativePath == baseline.relativePath)
    }

    /// P2 (quiet at rest): a tracked file from an older version that stays missing (its download
    /// keeps failing) hashes a same-size untracked file once; later syncs skip it while it is
    /// unchanged, each through a new coordinator as in the app. Once it changes it is compared
    /// again, so a genuine move is still recognized.
    @Test func aRejectedOlderCandidateIsHashedOnceUntilItChanges() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let raw = try RawSQLite(url: fixture.supportDirectory.appending(path: "state.sqlite"))
        try raw.execute("UPDATE items SET local_device = NULL, local_inode = NULL")
        let baseline = try await trackedFirst(fixture)
        try FileManager.default.removeItem(at: fixture.root.appending(path: baseline.relativePath.value))
        fixture.upstream.setStatus(course: 1, file: 0, status: 404)
        let candidate = "Course 1/Mine/same size.txt"
        try fixture.write("y", to: candidate)
        var hashed: [Int] = []
        for _ in 0..<3 {
            let before = await fixture.fileStore.counters()
            _ = try await fixture.synchronizeWithNewCoordinator(targets: [target])
            hashed.append(await fixture.fileStore.counters().since(before).filesHashed)
        }
        #expect(hashed == [1, 0, 0])
        // Now it holds exactly what was downloaded: recognized, nothing downloaded.
        try fixture.write("x", to: candidate)
        fixture.upstream.setStatus(course: 1, file: 0, status: 200)
        fixture.upstream.resetDownloadCount()
        _ = try await fixture.synchronize(targets: [target])
        #expect(fixture.upstream.downloadCount == 0)
        #expect(try await trackedFirst(fixture).relativePath.value == candidate)
    }

    /// Preserve the snapshot check: a file written after it was read (here, between the
    /// snapshot and the Trash call) stays where it is, and nothing is excluded.
    @Test func aFileWrittenAfterItsReadIsNotTrashed() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        guard case .present(let snapshot) = try await fixture.fileStore.snapshotRegularFile(baseline.relativePath) else {
            Issue.record("Expected the tracked file before testing the Trash check")
            return
        }
        let handle = try FileHandle(forWritingTo: fixture.root.appending(path: baseline.relativePath.value))
        try handle.write(contentsOf: Data("y".utf8))
        try handle.close()
        await #expect(throws: FileStoreError.localChanged) { try await fixture.fileStore.trashRegularFile(baseline.relativePath, expected: snapshot, restorable: true) }
        #expect(fixture.contents(baseline.relativePath.value) == "y")
        #expect(fixture.trashedFiles().isEmpty)
    }

    /// P2: Undo of a tracked file's rename refuses when another file now sits at the new name
    /// (the user replaced it in Finder): that file is not renamed back nor adopted.
    @Test(arguments: ["someone else", "x"])
    func undoOfARenameRefusesAnotherFileAtTheNewName(_ contents: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        let actions = actions(fixture)
        let record = try await actions.rename(baseline.relativePath, to: "b.txt", expectedIdentity: nil)
        // Keep the original inode alive: removing it could let the fixture reuse that inode.
        try finderMove(fixture, record.to, to: "Course 1/Kept/original.txt")
        try fixture.write(contents, to: record.to.value)
        let replacementIdentity = try await fixture.fileStore.regularFileIdentity(record.to)
        #expect(replacementIdentity != record.identity)
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        await #expect(throws: LocalFileActionError.changed) { _ = try await actions.undo(record) }
        #expect(fixture.contents(record.to.value) == contents)
        #expect(fixture.contents(baseline.relativePath.value) == nil)
        #expect(try await trackedFirst(fixture).relativePath == record.to)
    }

    /// Identity checks must still allow Undo after a sync installs a new Moodle revision,
    /// including when the student edited that installed file afterwards (sync-behavior §2.1).
    @Test(arguments: [false, true])
    func undoOfARenameAcceptsTheIdentityInstalledBySync(_ edited: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        let actions = actions(fixture)
        let record = try await actions.rename(baseline.relativePath, to: "b.txt", expectedIdentity: nil)
        fixture.upstream.setFile(course: 1, file: 0, value: "updated", revision: "2")
        _ = try await fixture.synchronize(targets: [target])
        let installed = try #require(try await fixture.fileStore.regularFileIdentity(record.to))
        #expect(installed != record.identity)
        if edited { try fixture.write("my notes after updating", to: record.to.value) }
        _ = try await actions.undo(record)
        #expect(fixture.contents(baseline.relativePath.value) == (edited ? "my notes after updating" : "updated"))
        #expect(fixture.contents(record.to.value) == nil)
        let after = try await trackedFirst(fixture)
        #expect(after.relativePath == baseline.relativePath)
    }

    @Test func stackedUndoDoesNotAdoptAReplacement() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let baseline = try await trackedFirst(fixture)
        let actions = actions(fixture)
        let first = try await actions.rename(baseline.relativePath, to: "b.txt", expectedIdentity: nil)
        try finderMove(fixture, first.to, to: "Course 1/Kept/original.txt")
        try fixture.write("replacement", to: first.to.value)
        let second = try await actions.rename(first.to, to: "c.txt", expectedIdentity: nil)
        _ = try await actions.undo(second)
        await #expect(throws: LocalFileActionError.changed) { _ = try await actions.undo(first) }
        #expect(fixture.contents(first.to.value) == "replacement")
    }

    @Test func undoOfARenameAcceptsConflictResolutionInstall() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        _ = try await fixture.synchronize(targets: [target])
        let baseline = try await trackedFirst(fixture)
        let actions = actions(fixture)
        let record = try await actions.rename(baseline.relativePath, to: "b.txt", expectedIdentity: nil)
        try fixture.write("local edit", to: record.to.value)
        fixture.upstream.setFile(course: 1, file: 0, value: "remote", revision: "2")
        #expect(try await fixture.synchronize(targets: [target]).conflicts == 1)
        let conflict = try #require(await fixture.database.conflicts(rootID: fixture.rootID).first)
        _ = try await ConflictResolver(database: fixture.database, fileStore: fixture.fileStore, gate: fixture.gate).useRemote(id: conflict.id)
        _ = try await actions.undo(record)
        #expect(fixture.contents(baseline.relativePath.value) == "remote")
    }

    /// P2: turning every course off (a change of university, run without the root's lease)
    /// forgets effective exclusions but leaves a move to the Trash in flight alone, so its last
    /// step still lands. Guards against that step failing with the file already in the Trash.
    @Test(arguments: [false, true])
    func disablingScopesLeavesAMoveToTheTrashInFlight(_ disableScopes: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        _ = try await fixture.synchronize(targets: [fixture.targets[0]])
        let first = try await trackedFirst(fixture)
        _ = try await actions(fixture).moveToTrash(first.relativePath, expectedIdentity: nil)
        let second = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.remoteID(course: 1, file: 1)))
        let identity = try #require(try await fixture.fileStore.regularFileIdentity(second.relativePath))
        try await fixture.database.beginExclusion(rootID: fixture.rootID, ExcludedItem(remoteID: second.remoteID, courseID: second.courseID, moduleID: second.moduleID, relativePath: second.relativePath, baseSHA256: second.sha256, remoteRevision: second.remoteRevision, placement: nil, userPlacement: nil, localSHA256: second.sha256, isLocallyModified: false, identity: identity, trashLocation: nil, latestRemoteRevision: second.remoteRevision, remoteUpdatedAt: nil, notifiedRevision: nil, excludedAt: Date(), phase: .trashing))
        if disableScopes {
            try await fixture.database.disableAllScopes(rootID: fixture.rootID)
        } else {
            try await fixture.database.forgetExclusions(rootID: fixture.rootID)
        }
        #expect(try await excluded(fixture).map(\.remoteID) == [second.remoteID])
        try await fixture.database.completeExclusion(rootID: fixture.rootID, remoteID: second.remoteID, at: second.relativePath, trashLocation: nil)
        #expect(try await excluded(fixture).map(\.phase) == [.excluded])
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: second.remoteID) == nil)
    }

    /// P2: a module's only file moved in Finder into another module's existing folder is
    /// *your place*; that folder does not become the module's folder, so its future files keep
    /// going to their own place. Into a new folder (the control) D3 still applies.
    @Test(arguments: ["existing", "new"])
    func aModulesOnlyFileMovedIntoAnotherModulesFolderIsPlaced(_ destination: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let target = fixture.targets[0]
        fixture.upstream.addModule(course: 1, id: 150, section: "Lab 1", name: "Esercizi")
        fixture.upstream.addFile(course: 1, file: 600, filename: "a.txt", value: "aaa", revision: "1", module: 150)
        _ = try await fixture.synchronize(targets: [target])
        let id = fixture.remoteID(course: 1, file: 600, module: 150, filename: "a.txt")
        let baseline = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id))
        let otherFolder = try await trackedFirst(fixture).relativePath.components.dropLast().joined(separator: "/")
        let folder = destination == "existing" ? otherFolder : "Course 1/Lab 1/Esercizi nuovi"
        try finderMove(fixture, baseline.relativePath, to: folder + "/a.txt")
        try FileManager.default.removeItem(at: fixture.root.appending(path: baseline.relativePath.components.dropLast().joined(separator: "/")))
        _ = try await fixture.synchronize(targets: [target])
        let after = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: id))
        #expect(after.relativePath.value == folder + "/a.txt")
        let overrides = try await fixture.database.modulePathOverrides(rootID: fixture.rootID)
        if destination == "existing" {
            #expect(after.userPlacement == .placed)
            #expect(overrides.isEmpty)
        } else {
            #expect(after.userPlacement == nil)
            #expect(overrides.map(\.localFolder) == ["Lab 1/Esercizi nuovi"])
        }
    }
}
