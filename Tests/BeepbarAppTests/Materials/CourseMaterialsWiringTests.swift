import AppKit
import SwiftUI
import Foundation
import Testing
@testable import BeepbarEngine
@testable import BeepbarCore
@testable import BeepbarApp

/// Every byte, SQLite file and Trash location belongs to this temporary fixture. Construction
/// and cleanup are detached so the UI tests exercise only memory on the main actor.
private struct MaterialsWiringFixture: Sendable {
    let directory: URL
    let root: URL
    let rootID: UUID
    let database: SyncDatabase
    let store: FileStore
    let path: RelativePath

    static func make() async throws -> Self {
        try await Task.detached {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("materials-wiring-\(UUID())")
            let root = directory.appendingPathComponent("root")
            let trash = directory.appendingPathComponent("trash")
            try FileManager.default.createDirectory(at: root.appendingPathComponent("Course/Slides"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let database = try SyncDatabase(url: directory.appendingPathComponent("sync.sqlite"))
            let rootID = UUID()
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Synthetic", localFolder: "Course", enabled: true))
            let path = try RelativePath("Course/Slides/Notes.pdf")
            try Data("original".utf8).write(to: root.appendingPathComponent(path.value))
            let store = try FileStore(root: root, beforeMove: nil, locatingTrash: { source in
                let destination = trash.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: source, to: destination)
                return destination
            })
            guard case .present(let snapshot) = try await store.snapshotRegularFile(path) else {
                throw LocalFileActionError.changed
            }
            try await database.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: "remote", relativePath: path,
                sha256: snapshot.sha256, remoteRevision: "v1", courseID: 1, moduleID: 10))
            return Self(directory: directory, root: root, rootID: rootID, database: database, store: store, path: path)
        }.value
    }

    func remove() async {
        await Task.detached { try? FileManager.default.removeItem(at: directory) }.value
    }
    func write(_ value: String) async throws {
        try await Task.detached { try Data(value.utf8).write(to: root.appendingPathComponent(path.value)) }.value
    }
    func contents(_ relative: String) async -> String? {
        await Task.detached { try? String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8) }.value
    }
}

@MainActor @Suite struct CourseMaterialsWiringTests {
    /// A controller whose engine knows the courses, signed in over the local Moodle.
    private func controller(_ fixture: MaterialsWiringFixture, vault: CredentialVault? = nil) async -> WeBeepAuthenticationController {
        let account = FakeAccount(courses: [(1, "Synthetic"), (2, "Second")])
        let controller = WeBeepAuthenticationController(testRootURL: fixture.root,
            database: fixture.database, rootID: fixture.rootID, apiClient: account.client, downloader: account.downloader,
            credentialVault: vault ?? account.vault, deleteCredential: {}, materialsFileStore: fixture.store)
        await controller.loadEngineCoursesForTesting()
        return controller
    }

    @Test func listingMarksHiddenPersonalFilesButKeepsTrackedFiles() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        try await Task.detached {
            let manager = FileManager.default
            for folder in ["Course/.git/objects", "Course/Flagged"] {
                try manager.createDirectory(at: fixture.root.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            for path in ["Course/.git/objects/item", "Course/.notes", "Course/Flagged/item", "Course/visible", "Course/.tracked"] {
                try Data("fixture".utf8).write(to: fixture.root.appendingPathComponent(path))
            }
            var flagged = fixture.root.appendingPathComponent("Course/Flagged")
            var values = URLResourceValues()
            values.isHidden = true
            try flagged.setResourceValues(values)
            let path = try RelativePath("Course/.tracked")
            guard case .present(let snapshot) = try await fixture.store.snapshotRegularFile(path) else {
                throw LocalFileActionError.changed
            }
            try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(remoteID: "hidden-remote", relativePath: path,
                sha256: snapshot.sha256, remoteRevision: "v1", courseID: 1, moduleID: 10))
        }.value
        let controller = await controller(fixture)
        controller.setCoursesForTesting([RemoteCourseSummary(id: 1, shortName: "C", displayName: "Course", isVisible: true, startDate: nil, endDate: nil)])
        controller.setEnabledCourseIDsForTesting([1])
        await controller.refreshCourseMaterials()
        let files = try #require(controller.courseMaterialsFiles[1])
        for path in [".git/objects/item", ".notes", "Flagged/item"] {
            #expect(files.first { $0.path == path }?.isHiddenLocal == true)
        }
        #expect(files.first { $0.path == "visible" }?.isHiddenLocal == false)
        #expect(files.first { $0.path == ".tracked" }?.isHiddenLocal == false)
        let recent = try #require(HomeLive.courses(controller).first?.recentFiles)
        #expect(Set(recent.map(\.name)) == ["Notes.pdf", "visible", ".tracked"])
        await fixture.remove()
    }

    /// The engine reads the page on screen at a run's end; the app must not ask for it again.
    @Test func aRunReadsTheCoursePageOnScreenOnce() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let account = FakeAccount(courses: [(1, "Synthetic")])
        let runner = ScriptedSyncRunner()
        let controller = WeBeepAuthenticationController(testRootURL: fixture.root,
            database: fixture.database, rootID: fixture.rootID, apiClient: account.client, downloader: account.downloader,
            credentialVault: account.vault, deleteCredential: {}, materialsFileStore: fixture.store, syncRunner: runner)
        await controller.loadEngineCoursesForTesting()
        await controller.refreshCourseMaterials(courseID: 1)
        let host = controller.engineHostForTesting
        let before = await host.engine.materialsRuntime.readsStarted

        #expect(await controller.syncForTesting(runner))
        await host.finishMaterialsReads()

        #expect(runner.requests.count == 1)
        #expect(await host.engine.materialsRuntime.readsStarted == before + 1)
        await fixture.remove()
    }

    /// After a sync only the page on screen is read again (docs/sync-behavior.en.md): the engine keeps the Mac's
    /// other listings, so `CourseFiles.apply` asks for none (#744).
    @Test func aRunAsksForNoListingOfACourseNotOnScreen() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let account = FakeAccount(courses: [(1, "Synthetic"), (2, "Second")])
        let runner = ScriptedSyncRunner()
        let controller = WeBeepAuthenticationController(testRootURL: fixture.root,
            database: fixture.database, rootID: fixture.rootID, apiClient: account.client, downloader: account.downloader,
            credentialVault: account.vault, deleteCredential: {}, materialsFileStore: fixture.store, syncRunner: runner)
        await controller.loadEngineCoursesForTesting()
        controller.setEnabledCourseIDsForTesting([1, 2])
        await controller.refreshHomeCourseMaterials()
        let host = controller.engineHostForTesting
        let before = await host.engine.materialsRuntime.batchSerial

        #expect(await controller.syncForTesting(runner))
        await host.finishMaterialsReads()

        #expect(runner.requests.count == 1)
        #expect(await host.engine.materialsRuntime.batchSerial == before)
        #expect(await host.engine.state.materials.files.keys.sorted() == [1, 2])
        await fixture.remove()
    }

    /// Empty/path names are rejected before extension prompts; a changed extension requires
    /// explicit confirmation, while case-only changes and an unchanged suffix do not.
    @Test func renameDecision() {
        #expect(CourseMaterialsRenameDecision.resolve(from: "A.pdf", to: "", confirmed: true) == .invalid(.empty))
        #expect(CourseMaterialsRenameDecision.resolve(from: "A.pdf", to: "A/B.txt", confirmed: false) == .invalid(.forbiddenCharacter("/")))
        #expect(CourseMaterialsRenameDecision.resolve(from: "A.pdf", to: "B.txt", confirmed: false) == .confirmExtension)
        #expect(CourseMaterialsRenameDecision.resolve(from: "A.pdf", to: "B", confirmed: false) == .confirmExtension)
        #expect(CourseMaterialsRenameDecision.resolve(from: "A.pdf", to: "B.txt", confirmed: true) == .ready)
        #expect(CourseMaterialsRenameDecision.resolve(from: "A.pdf", to: "B.PDF", confirmed: false) == .ready)
    }

    /// Dispatch uses the real Core actor: Trash excludes and refreshes the page, Undo restores
    /// the user's edited bytes and tracked baseline, then refreshes the excluded list again.
    @Test func trashUndoAndRefresh() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        try await fixture.write("my annotations")
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        let source = try #require(controller.courseMaterialsSource(courseID: 1))
        await controller.refreshCourseMaterials(courseID: 2)
        await source.mutate?(.trash(file))
        #expect(controller.courseMaterialsProblem == nil)
        #expect(controller.courseMaterialsSource(courseID: 1)?.undoDepth == 1)
        #expect(controller.courseMaterialsFiles[1]?.first?.state == .excluded)
        #expect(controller.courseMaterialsFiles[1]?.first?.isLocallyModified == true)
        #expect(controller.courseMaterialsFiles[1]?.first?.excludedEdits == tr("Modifiche tue nel Cestino", "Your edits are in the Trash"))
        #expect(await fixture.contents(fixture.path.value) == nil)
        let undo = try #require(controller.courseMaterialsUndo.last)
        if case .trash(let record) = undo { #expect(record.wasLocallyModified) }
        else { Issue.record("Trash must retain its actual Core undo record") }
        await controller.refreshCourseMaterials(courseID: 2)
        await controller.performCourseMaterials(.undo(undo), identity: identity)
        #expect(controller.courseMaterialsUndo.isEmpty)
        #expect(controller.courseMaterialsFiles[1]?.first?.state == .synced)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).isEmpty)
        #expect(await fixture.contents(fixture.path.value) == "my annotations")
        await fixture.remove()
    }

    /// Download again removes the exclusion and stale Undo in the page immediately, without
    /// downloading now or silently restoring the file from the synthetic Trash.
    @Test func downloadAgainRefreshesExcludedList() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        await controller.performCourseMaterials(.trash(file), identity: identity)
        #expect(controller.courseMaterialsFiles[1]?.first?.isExcluded == true)
        await controller.performCourseMaterials(.downloadAgain(file.id), identity: identity)
        #expect(controller.courseMaterialsFiles[1]?.isEmpty == true)
        #expect(controller.courseMaterialsUndo.isEmpty)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).isEmpty)
        #expect(await fixture.contents(fixture.path.value) == nil)
        await fixture.remove()
    }

    /// Both identity transitions drop the previous account's memory (Undo, listings, the page's
    /// actions) and leave the exclusion in the database: it stays with the folder. Neither path
    /// touches Trash.
    @Test(arguments: [false, true]) func accountAndSignOutKeepExclusionsAndDropUndo(signOut: Bool) async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        controller.setMaterialsAccountForTesting(1)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let oldIdentity = controller.courseMaterialsIdentity
        await controller.performCourseMaterials(.trash(file), identity: oldIdentity)
        #expect(!controller.courseMaterialsUndo.isEmpty)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        if signOut { await controller.signOut() } else { controller.setMaterialsAccountForTesting(2) }
        #expect(controller.courseMaterialsIdentity != oldIdentity)
        #expect(controller.courseMaterialsUndo.isEmpty)
        #expect(controller.courseMaterialsFiles.isEmpty)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        // A closure held by the old page cannot acquire the new account's actions owner.
        await controller.performCourseMaterials(.downloadAgain(file.id), identity: oldIdentity)
        #expect(controller.courseMaterialsFiles.isEmpty)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        await fixture.remove()
    }

    /// Home's batched read publishes every enabled course once and a second appearance with the
    /// same identity, last sync and courses reads nothing; a changed course set reads again.
    /// Red if the read goes back to one publication per course or re-reads on every appearance.
    @Test func homeBatchReadPublishesOnceAndSkipsWhenUnchanged() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        controller.setEnabledCourseIDsForTesting([1, 2])
        var publications = 0
        let subscription = controller.$courseMaterialsFiles.dropFirst().sink { _ in publications += 1 }
        defer { subscription.cancel() }
        await controller.refreshHomeCourseMaterials()
        #expect(publications == 1)
        #expect(controller.homeMaterialsCourseReadsForTesting == 2)
        #expect(controller.courseMaterialsFiles[1]?.count == 1 && controller.courseMaterialsFiles[2]?.isEmpty == true)
        await controller.refreshHomeCourseMaterials()
        #expect(controller.homeMaterialsCourseReadsForTesting == 2 && publications == 1)
        controller.setEnabledCourseIDsForTesting([1])
        await controller.refreshHomeCourseMaterials()
        #expect(controller.homeMaterialsCourseReadsForTesting == 3)
        await fixture.remove()
    }

    /// The lease comes from the same controller path sync uses. If actions create a private
    /// gate, the rename finishes during the hold and these disk/busy assertions fail.
    @Test func actionWaitsForSyncGate() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        let lease = try await controller.acquireOperationGateForTesting(.syncing(UUID()))
        let task = Task { await controller.performCourseMaterials(.rename(file, "New.pdf"), identity: identity) }
        for _ in 0..<750 where !controller.courseMaterialsBusy { try await Task.sleep(for: .milliseconds(20)) }
        #expect(controller.courseMaterialsBusy)
        #expect(await fixture.contents(fixture.path.value) == "original")
        #expect(await fixture.contents("Course/Slides/New.pdf") == nil)
        await lease.release(); await task.value
        #expect(controller.courseMaterialsProblem == nil)
        #expect(controller.courseMaterialsFiles[1]?.first?.name == "New.pdf")
        #expect(await fixture.contents("Course/Slides/New.pdf") == "original")
        await fixture.remove()
    }

    /// Invalid names never mutate disk; the page stores a typed failure, not the current
    /// language's resolved string. Rendering asks Core's tr()-backed description every time.
    @Test func failuresRemainLocalizableAndDoNotMutate() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        await controller.performCourseMaterials(.rename(file, ""), identity: controller.courseMaterialsIdentity)
        #expect(controller.courseMaterialsProblem == .local(.invalidName(.empty)))
        let stored = try #require(controller.courseMaterialsProblem).bilingualMessage
        #expect(stored.text(for: .italian) == "Il nome non può essere vuoto.")
        #expect(stored.text(for: .english) == "The name can’t be empty.")
        #expect(controller.courseMaterialsProblem?.message == stored.text)
        #expect(controller.courseMaterialsUndo.isEmpty)
        #expect(await fixture.contents(fixture.path.value) == "original")
        let fallback = CourseMaterialsFailure(CocoaError(.fileReadNoPermission))
        #expect(fallback == .unavailable)
        #expect(fallback.message == CourseMaterialsFailure.fallback.text)
        #expect(fallback.bilingualMessage.text(for: .italian) == "Impossibile completare l’operazione. Aggiorna la pagina e riprova.")
        #expect(fallback.bilingualMessage.text(for: .english) == "Couldn’t complete the operation. Refresh the page and try again.")
        await fixture.remove()
    }

    /// The controller's boundary also enforces confirmation: bypassing the field cannot change
    /// an extension. Explicit confirmation is then passed all the way to the real Core rename.
    @Test func extensionChangeNeedsConfirmationAtDispatch() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        await controller.performCourseMaterials(.rename(file, "Notes.txt"), identity: identity)
        #expect(controller.courseMaterialsProblem == .extensionConfirmation)
        #expect(await fixture.contents(fixture.path.value) == "original")
        await controller.performCourseMaterials(.rename(file, "Notes.txt", extensionConfirmed: true), identity: identity)
        #expect(controller.courseMaterialsProblem == nil)
        #expect(controller.courseMaterialsFiles[1]?.first?.name == "Notes.txt")
        #expect(await fixture.contents("Course/Slides/Notes.txt") == "original")
        await fixture.remove()
    }

    /// Moves use the captured full path and identity; Undo returns the original placement.
    @Test func moveAndUndo() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        await controller.performCourseMaterials(.move(file, try RelativePath("Course")), identity: identity)
        #expect(controller.courseMaterialsProblem == nil)
        #expect(controller.courseMaterialsFiles[1]?.first?.path == "Notes.pdf")
        let undo = try #require(controller.courseMaterialsUndo.last)
        await controller.performCourseMaterials(.undo(undo), identity: identity)
        #expect(controller.courseMaterialsProblem == nil)
        #expect(controller.courseMaterialsFiles[1]?.first?.path == "Slides/Notes.pdf")
        #expect(await fixture.contents(fixture.path.value) == "original")
        await fixture.remove()
    }

    /// Sync completion publishes the Core notice and reloads the row's update date/revision.
    /// A snapshot-only implementation would keep updatedOnMoodle false after this sync.
    /// (The run itself is `EngineMaterialsTests.aSyncBringsTheExcludedNoticeAndReadsThePageAgain`.)
    @Test func syncRefreshesExcludedNoticeAndListing() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        await controller.performCourseMaterials(.trash(file), identity: controller.courseMaterialsIdentity)
        #expect(controller.courseMaterialsFiles[1]?.first?.updatedOnMoodle == false)
        let date = Date(timeIntervalSince1970: 12345)
        try await fixture.database.recordExcludedChanges(rootID: fixture.rootID, updated: [file.id: "v2"],
            notified: [file.id: "v2"], transferred: [:], forgotten: [], at: date)
        let update = ExcludedUpdate(remoteID: file.id, courseID: 1, fileName: file.name, revision: "v2")
        await controller.endRunForTesting(excludedUpdates: [update])
        // A real run ends with the engine reading the page on screen again; the made-up end above
        // does not reach the engine.
        await controller.refreshCourseMaterials(courseID: 1)
        #expect(controller.courseMaterialsUpdates == [update])
        #expect(controller.courseMaterialsSource(courseID: 1)?.excludedUpdates == [update])
        #expect(controller.courseMaterialsFiles[1]?.first?.updatedOnMoodle == true)
        #expect(controller.courseMaterialsFiles[1]?.first?.remoteUpdatedAt == date)
        await fixture.remove()
    }

    /// The displayed identity is forwarded to Core: replacing the file after listing must
    /// refuse rename rather than acting on the new occupant of the same path.
    @Test func replacedRowIsNotRenamed() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        try await Task.detached {
            try Data("replacement".utf8).write(to: fixture.root.appendingPathComponent(fixture.path.value), options: .atomic)
        }.value
        await controller.performCourseMaterials(.rename(file, "New.pdf"), identity: controller.courseMaterialsIdentity)
        #expect(controller.courseMaterialsProblem == .local(.changed))
        #expect(controller.courseMaterialsUndo.isEmpty)
        #expect(await fixture.contents(fixture.path.value) == "replacement")
        #expect(await fixture.contents("Course/Slides/New.pdf") == nil)
        await fixture.remove()
    }

    /// #918 A11-F01: a failure of Home's rename comes back to Home, and is not left for whichever
    /// course page is opened next.
    @Test func homesFailureComesBackToHome() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        try await Task.detached {
            try Data("personal".utf8).write(to: fixture.root.appendingPathComponent("Course/Slides/Other.pdf"))
        }.value
        let failure = await controller.performCourseMaterialsReportingFailure(
            .rename(file, "Other.pdf"), identity: controller.courseMaterialsIdentity, courseID: 1)
        #expect(failure == .local(.nameTaken))
        #expect(controller.courseMaterialsProblem == nil)
        await fixture.remove()
    }

    /// #918 A11-F01 review: a Home command that never ran leaves another action's failure alone.
    @Test func aCancelledHomeCommandKeepsTheEarlierFailure() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        controller.courseMaterialsProblem = .unavailable
        // Cancelled before it starts: the test holds the main actor until the await below.
        let command = Task { @MainActor in
            await controller.performCourseMaterialsReportingFailure(.trash(file), identity: controller.courseMaterialsIdentity, courseID: 1)
        }
        command.cancel()
        #expect(await command.value == nil)
        #expect(controller.courseMaterialsProblem == .unavailable)
        #expect(await fixture.contents(fixture.path.value) == "original")
        await fixture.remove()
    }

    /// A failed rename surfaces Core's display-ready nameTaken failure while preserving both
    /// files. The app must never implement rename through an overwriting filesystem shortcut.
    @Test func occupiedNamePreservesBothFiles() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        try await Task.detached {
            try Data("personal".utf8).write(to: fixture.root.appendingPathComponent("Course/Slides/Other.pdf"))
        }.value
        await controller.performCourseMaterials(.rename(file, "Other.pdf"), identity: controller.courseMaterialsIdentity)
        #expect(controller.courseMaterialsProblem == .local(.nameTaken))
        #expect(controller.courseMaterialsProblem?.message == LocalFileActionError.nameTaken.errorDescription)
        #expect(await fixture.contents(fixture.path.value) == "original")
        #expect(await fixture.contents("Course/Slides/Other.pdf") == "personal")
        await fixture.remove()
    }

    /// Cancelling a page while waiting on sync propagates to Core's wait and leaves disk alone,
    /// instead of merely suppressing the eventual UI result of a late rename.
    @Test func cancelledGateWaitDoesNotRename() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        let lease = try await controller.acquireOperationGateForTesting(.syncing(UUID()))
        let task = Task { await controller.performCourseMaterials(.rename(file, "New.pdf"), identity: identity) }
        for _ in 0..<750 where !controller.courseMaterialsBusy { try await Task.sleep(for: .milliseconds(20)) }
        #expect(controller.courseMaterialsBusy)
        task.cancel(); await task.value
        await lease.release()
        #expect(!controller.courseMaterialsBusy)
        #expect(controller.courseMaterialsUndo.isEmpty)
        #expect(await fixture.contents(fixture.path.value) == "original")
        #expect(await fixture.contents("Course/Slides/New.pdf") == nil)
        await fixture.remove()
    }

    /// P1 regression: signing the same validated account in again retires the course-list
    /// cache, not the user's exclusion choices or in-memory Undo history.
    @Test func sameAccountReauthenticationKeepsExclusionsAndUndo() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        controller.setMaterialsAccountForTesting(7)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        await controller.performCourseMaterials(.trash(file), identity: identity)
        let undo = controller.courseMaterialsUndo
        controller.forgetCourseListForTesting()
        controller.setMaterialsAccountForTesting(7)
        #expect(controller.courseMaterialsIdentity == identity)
        #expect(controller.courseMaterialsUndo == undo && !undo.isEmpty)
        #expect(controller.courseMaterialsFiles[1]?.first?.isExcluded == true)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        await fixture.remove()
    }

    /// P2 regression: recovering a previously unavailable root clears a read failure. Action
    /// failures have a separate lifetime and are not erased by their own follow-up refresh.
    @Test func successfulRefreshClearsReadFailure() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controllerReadingTheRealFolder(fixture)
        let away = fixture.directory.appendingPathComponent("away")
        // The disk goes while BeepBar runs: the read says so, never an empty list.
        try FileManager.default.moveItem(at: fixture.root, to: away)
        await controller.refreshCourseMaterials(courseID: 1)
        #expect(controller.courseMaterialsProblem == .unavailable)
        #expect(controller.courseMaterialsFiles[1] == nil)
        try FileManager.default.moveItem(at: away, to: fixture.root)
        await controller.refreshCourseMaterials(courseID: 1)
        #expect(controller.courseMaterialsProblem == nil)
        #expect(controller.courseMaterialsFiles[1]?.map(\.path) == ["Slides/Notes.pdf"])
        await fixture.remove()
    }

    /// A folder that is missing at launch is named, with the folder's question as the way out; it is
    /// never listed as an empty course.
    @Test func aFolderMissingAtLaunchIsSaidNotListedAsEmpty() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        // An earlier launch records the folder for this account.
        _ = await controllerReadingTheRealFolder(fixture)
        try FileManager.default.moveItem(at: fixture.root, to: fixture.directory.appendingPathComponent("away"))
        let controller = await controllerReadingTheRealFolder(fixture)
        #expect(controller.rootMessage?.italian.hasPrefix("La cartella non è raggiungibile.") == true)
        #expect(controller.rootPrompt != nil && controller.rootURL == nil)
        await controller.refreshCourseMaterials(courseID: 1)
        #expect(controller.courseMaterialsFiles[1] == nil && controller.courseMaterialsProblem == nil)
        await fixture.remove()
    }

    private func controllerReadingTheRealFolder(_ fixture: MaterialsWiringFixture) async -> WeBeepAuthenticationController {
        let account = FakeAccount(courses: [(1, "Synthetic")])
        let controller = WeBeepAuthenticationController(testRootURL: fixture.root, database: fixture.database,
            rootID: fixture.rootID, apiClient: account.client, downloader: account.downloader,
            credentialVault: account.vault, deleteCredential: {})
        await controller.loadEngineCoursesForTesting()
        return controller
    }

    /// P1 restart regression: an expired stored token can be renewed without first restoring
    /// siteInfo. Exclusions are in the database; Undo remains memory-only.
    @Test func reconstructedSameAccountRenewalKeepsExclusions() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let original = await controller(fixture)
        original.setMaterialsAccountForTesting(7)
        await original.refreshCourseMaterials()
        let file = try #require(original.courseMaterialsFiles[1]?.first)
        await original.performCourseMaterials(.trash(file), identity: original.courseMaterialsIdentity)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        // New controller, no siteInfo and no shared task or Undo array: only the database
        // survives, as after restarting with an expired token.
        let restarted = await controller(fixture)
        restarted.forgetCourseListForTesting()
        restarted.setMaterialsAccountForTesting(7)
        await restarted.refreshCourseMaterials()
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        #expect(restarted.courseMaterialsFiles[1]?.first?.isExcluded == true)
        #expect(restarted.courseMaterialsUndo.isEmpty)
        await fixture.remove()
    }

    /// The same numeric user id at another university is another account. Signing it in
    /// deletes no exclusion of the folder and hands it none of the first account's Undo.
    @Test func signingInAtAnotherUniversityKeepsExclusions() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let original = await controller(fixture)
        original.setMaterialsAccountForTesting(7)
        await original.refreshCourseMaterials()
        let file = try #require(original.courseMaterialsFiles[1]?.first)
        await original.performCourseMaterials(.trash(file), identity: original.courseMaterialsIdentity)
        let restarted = WeBeepAuthenticationController(testRootURL: fixture.root,
            database: fixture.database, rootID: fixture.rootID,
            credentialVault: CredentialVault(read: { _ in "previous" }, write: { _ in }),
            deleteCredential: {}, site: MoodleSite.unipd[0])
        restarted.setMaterialsAccountForTesting(7)
        #expect(restarted.courseMaterialsUndo.isEmpty)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        await fixture.remove()
    }

    /// X's exclusions on A stay with A after selecting B, leaving X there, signing in as Y and
    /// re-picking A's existing database id; X's Undo does not. Real root adoption exercises that
    /// lookup. A belongs to X: Y is refused it and sees none of its exclusions (#464,
    /// docs/sync-behavior), and X finds them again.
    @Test(arguments: [false, true]) func exclusionsStayWithAPreviouslySelectedRoot(signOut: Bool) async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let original = await controller(fixture)
        original.setMaterialsAccountForTesting(1)
        await original.refreshCourseMaterials(courseID: 1)
        let file = try #require(original.courseMaterialsFiles[1]?.first)
        await original.performCourseMaterials(.trash(file), identity: original.courseMaterialsIdentity)
        let otherRoot = fixture.directory.appendingPathComponent("root-B")
        try await Task.detached {
            try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        }.value
        await original.useRootForTesting(otherRoot)
        #expect(original.rootURL == otherRoot.standardizedFileURL.resolvingSymlinksInPath())
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        if signOut { await original.signOut() } else { original.setMaterialsAccountForTesting(2) }
        #expect(original.courseMaterialsUndo.isEmpty)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        let otherID = try #require(try await fixture.database.rootID(canonicalPath: otherRoot.standardizedFileURL.resolvingSymlinksInPath().path))
        func relaunch(userID: Int) async -> WeBeepAuthenticationController {
            let account = FakeAccount(courses: [(1, "Synthetic")], userID: userID)
            let controller = WeBeepAuthenticationController(testRootURL: otherRoot,
                database: fixture.database, rootID: otherID, apiClient: account.client, downloader: account.downloader,
                credentialVault: account.vault, deleteCredential: {})
            await controller.loadEngineCoursesForTesting()
            controller.setMaterialsAccountForTesting(userID)
            await controller.useRootForTesting(fixture.root)
            await controller.refreshCourseMaterials(courseID: 1)
            return controller
        }
        let other = await relaunch(userID: 2)
        #expect(other.courseMaterialsFiles[1]?.contains(where: \.isExcluded) != true)
        #expect(other.courseMaterialsUndo.isEmpty)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        // X again, the account that set A up (FakeAccount's default).
        let replacement = await relaunch(userID: 7)
        #expect(try await fixture.database.rootID(canonicalPath: fixture.root.standardizedFileURL.resolvingSymlinksInPath().path) == fixture.rootID)
        #expect(replacement.courseMaterialsFiles[1]?.contains(where: \.isExcluded) == true)
        #expect(replacement.courseMaterialsUndo.isEmpty)
        #expect(await fixture.contents(fixture.path.value) == nil)
        await fixture.remove()
    }

    /// A layout can change and leave every file where it was: the Lecture page still has to hear of it (#1052).
    @Test func theLayoutComesWithTheListingAlsoWhenNoFileMoved() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        #expect(controller.courseMaterialsLayouts[1] == nil)
        await controller.refreshCourseMaterials(courseID: 1)
        let files = controller.courseMaterialsFiles[1]
        #expect(files?.count == 1 && controller.courseMaterialsLayouts[1] == .webeep)
        let move = PendingLayoutMove(rootID: fixture.rootID, courseID: 1, layout: .week, files: [])
        try await fixture.database.beginLayoutMove(move)
        try await fixture.database.commitLayoutMove(move)
        await controller.refreshCourseMaterials(courseID: 1)
        #expect(controller.courseMaterialsFiles[1] == files && controller.courseMaterialsLayouts[1] == .week)
        await fixture.remove()
    }

    /// Once the page or its window closes, finishing sync must not scan its folder. A new
    /// explicit page entry still refreshes.
    @Test(arguments: [false, true]) func disappearedPageDoesNotRefreshAfterSync(windowClosed: Bool) async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = await controller(fixture)
        await controller.refreshCourseMaterials(courseID: 1)
        if windowClosed { controller.windowClosed() }
        else { controller.courseMaterialsPageDisappeared(courseID: 1) }
        // A scan after the sync would find this.
        try Data("later".utf8).write(to: fixture.root.appendingPathComponent("Course/later.txt"))
        await controller.endRunForTesting()
        #expect(controller.courseMaterialsFiles[1]?.map(\.path) == ["Slides/Notes.pdf"])
        await controller.refreshCourseMaterials(courseID: 1)
        #expect(controller.courseMaterialsFiles[1]?.map(\.path) == ["later.txt", "Slides/Notes.pdf"].sorted {
            $0.localizedStandardCompare($1) == .orderedAscending })
        await fixture.remove()
    }
}

extension ProbeHostedUI {
    @MainActor @Suite struct MaterialsPageTaskTests {
        /// Real source.files onChange must not cancel Trash queued behind sync. Inject only
        /// the actions owner; SwiftUI still runs the actual screen invalidation handler.
        @Test func rowRefreshDoesNotCancelWaitingTrash() async throws {
            let fixture = try await MaterialsWiringFixture.make()
            let account = FakeAccount(courses: [(1, "Synthetic")])
            let controller = WeBeepAuthenticationController(testRootURL: fixture.root,
                database: fixture.database, rootID: fixture.rootID, apiClient: account.client, downloader: account.downloader,
                credentialVault: account.vault, deleteCredential: {}, materialsFileStore: fixture.store)
            await controller.loadEngineCoursesForTesting()
            await controller.refreshCourseMaterials(courseID: 1)
            let file = try #require(controller.courseMaterialsFiles[1]?.first)
            let source = try #require(controller.courseMaterialsSource(courseID: 1))
            let actions = CourseMaterialsActions(copyPath: { _ in })
            _ = NSApplication.shared
            let host = NSHostingView(rootView: CourseMaterialsContent(source: source, actionsOwner: actions))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let lease = try await controller.acquireOperationGateForTesting(.syncing(UUID()))
            let perform = try #require(source.mutate)
            let mutation = try #require(actions.mutate(.trash(file), perform: perform))
            for _ in 0..<750 where !controller.courseMaterialsBusy { try await Task.sleep(for: .milliseconds(20)) }
            #expect(controller.courseMaterialsBusy)
            let refreshed = CourseMaterialsSource(files: [], identity: source.identity,
                resolve: source.resolve, mutate: source.mutate, busy: true)
            host.rootView = CourseMaterialsContent(source: refreshed, actionsOwner: actions)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            await lease.release()
            await mutation.value
            #expect(controller.courseMaterialsUndo.count == 1)
            #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
            #expect(await fixture.contents(fixture.path.value) == nil)
            window.close()
            await fixture.remove()
        }

        /// Host the actual screen: .task must request the explicit course on entry, and its
        /// onDisappear must stop follow-up reads. No preview fixture or manual refresh is used.
        @Test func taskRefreshesRequestedCourseOnEntry() async throws {
            let fixture = try await MaterialsWiringFixture.make()
            try await Task.detached {
                let other = fixture.root.appendingPathComponent("Other")
                try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
                try Data("requested course".utf8).write(to: other.appendingPathComponent("Requested.pdf"))
            }.value
            try await fixture.database.upsertScope(SyncScope(rootID: fixture.rootID, courseID: 2,
                displayName: "Second", localFolder: "Other", enabled: true))
            let account = FakeAccount(courses: [(1, "Synthetic"), (2, "Second")])
            let controller = WeBeepAuthenticationController(testRootURL: fixture.root,
                database: fixture.database, rootID: fixture.rootID, apiClient: account.client, downloader: account.downloader,
                credentialVault: account.vault, deleteCredential: {}, materialsFileStore: fixture.store)
            await controller.loadEngineCoursesForTesting()
            _ = NSApplication.shared
            let host = NSHostingView(rootView: AnyView(CourseMaterialsScreen(authentication: controller,
                router: ShellRouter(), courseID: 2)))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            for await files in controller.$courseMaterialsFiles.values where files[2] != nil { break }
            #expect(controller.courseMaterialsFiles[2]?.first?.name == "Requested.pdf")
            #expect(controller.courseMaterialsFiles[1] == nil)
            host.rootView = AnyView(EmptyView())
            host.layoutSubtreeIfNeeded()
            // onDisappear has no observable effect to await.
            try await Task.sleep(for: .milliseconds(100))
            try Data("later".utf8).write(to: fixture.root.appendingPathComponent("Other/later.txt"))
            await controller.endRunForTesting()
            #expect(controller.courseMaterialsFiles[2]?.count == 1)
            // The engine, which reads at a run's end, no longer has a page on screen.
            let engine = controller.engineHostForTesting.engine
            let reads = await engine.materialsRuntime.readsStarted
            await engine.refreshOpenMaterials()
            #expect(await engine.materialsRuntime.readsStarted == reads)
            await fixture.remove()
        }
    }
}

extension WeBeepAuthenticationController {
    /// The engine shows its latest Undo and how many there are.
    var courseMaterialsUndo: [CourseMaterialsUndo] {
        latestMaterialsUndo.map { Array(repeating: $0, count: materialsUndoDepth) } ?? []
    }
}
