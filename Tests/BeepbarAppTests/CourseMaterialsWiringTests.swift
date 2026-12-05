import Foundation
import os
import Testing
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
    private func controller(_ fixture: MaterialsWiringFixture, vault: CredentialVault? = nil) -> WeBeepAuthenticationController {
        let controller = WeBeepAuthenticationController(testRootURL: fixture.root,
            database: fixture.database, rootID: fixture.rootID, credentialVault: vault, deleteCredential: {})
        controller.setMaterialsFileStoreForTesting(fixture.store)
        return controller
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
        let controller = controller(fixture)
        try await fixture.write("my annotations")
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        await controller.performCourseMaterials(.trash(file), identity: identity)
        #expect(controller.courseMaterialsProblem == nil)
        #expect(controller.courseMaterialsFiles[1]?.first?.state == .excluded)
        #expect(controller.courseMaterialsFiles[1]?.first?.isLocallyModified == true)
        #expect(controller.courseMaterialsFiles[1]?.first?.excludedEdits == tr("Modifiche tue nel Cestino", "Your edits are in the Trash"))
        #expect(await fixture.contents(fixture.path.value) == nil)
        let undo = try #require(controller.courseMaterialsUndo.last)
        if case .trash(let record) = undo { #expect(record.wasLocallyModified) }
        else { Issue.record("Trash must retain its actual Core undo record") }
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
        let controller = controller(fixture)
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

    /// Real database evidence proves both identity transitions call forgetExclusions; clearing
    /// just the in-memory list would leave this assertion failing. Neither path touches Trash.
    @Test(arguments: [false, true]) func accountAndSignOutForgetExclusions(signOut: Bool) async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = controller(fixture)
        controller.setMaterialsAccountForTesting(1)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let oldIdentity = controller.courseMaterialsIdentity
        await controller.performCourseMaterials(.trash(file), identity: oldIdentity)
        #expect(!controller.courseMaterialsUndo.isEmpty)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        if signOut { controller.signOut() } else { controller.setMaterialsAccountForTesting(2) }
        #expect(controller.courseMaterialsIdentity != oldIdentity)
        #expect(controller.courseMaterialsUndo.isEmpty)
        #expect(controller.courseMaterialsFiles.isEmpty)
        try await controller.waitForMaterialsCleanupForTesting()
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).isEmpty)
        // A closure held by the old page cannot acquire the new account's actions owner.
        await controller.performCourseMaterials(.downloadAgain(file.id), identity: oldIdentity)
        #expect(controller.courseMaterialsFiles.isEmpty)
        await fixture.remove()
    }

    /// Hold a completed real rename before publication. Changing root/account during that
    /// suspension must reject its Undo/result even though the worker has already succeeded.
    @Test(arguments: [false, true]) func staleActionRejected(accountChange: Bool) async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = controller(fixture)
        controller.setMaterialsAccountForTesting(1)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        var resume: CheckedContinuation<Void, Never>?
        var task: Task<Void, Never>?
        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            controller.beforeMaterialsPublicationForTesting = {
                await withCheckedContinuation { resume = $0; started.resume() }
            }
            task = Task { await controller.performCourseMaterials(.rename(file, "New.pdf"), identity: identity) }
        }
        #expect(await fixture.contents("Course/Slides/New.pdf") == "original")
        if accountChange { controller.setMaterialsAccountForTesting(2) }
        else { controller.setRootIDForTesting(UUID()) }
        resume?.resume()
        await task?.value
        #expect(controller.courseMaterialsUndo.isEmpty)
        #expect(controller.courseMaterialsFiles.isEmpty)
        #expect(controller.courseMaterialsProblem == nil)
        try await controller.waitForMaterialsCleanupForTesting()
        await fixture.remove()
    }

    /// A page disappearing after Core finishes must suppress its result too; root/account
    /// checks alone cannot reject an otherwise successful action from the old page lifetime.
    @Test func cancelledPageRejectsCompletedAction() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        var resume: CheckedContinuation<Void, Never>?
        var task: Task<Void, Never>?
        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            controller.beforeMaterialsPublicationForTesting = {
                await withCheckedContinuation { resume = $0; started.resume() }
            }
            task = Task { await controller.performCourseMaterials(.rename(file, "New.pdf"), identity: identity) }
        }
        task?.cancel(); resume?.resume(); await task?.value
        #expect(controller.courseMaterialsUndo.isEmpty)
        #expect(controller.courseMaterialsFiles[1]?.first?.name == file.name)
        #expect(!controller.courseMaterialsBusy)
        await fixture.remove()
    }

    /// A slow page read from a retired root must never repopulate its cleared listing.
    @Test func staleReadRejected() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = controller(fixture)
        var resume: CheckedContinuation<Void, Never>?
        var task: Task<Void, Never>?
        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            controller.beforeMaterialsReadPublicationForTesting = {
                await withCheckedContinuation { resume = $0; started.resume() }
            }
            task = Task { await controller.refreshCourseMaterials() }
        }
        controller.setRootIDForTesting(UUID())
        resume?.resume(); await task?.value
        #expect(controller.courseMaterialsFiles.isEmpty)
        await fixture.remove()
    }

    /// The lease comes from the same controller path sync uses. If actions create a private
    /// gate, the rename finishes during the hold and these disk/busy assertions fail.
    @Test func actionWaitsForSyncGate() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        let lease = try await controller.acquireOperationGateForTesting(.syncing(UUID()))
        let task = Task { await controller.performCourseMaterials(.rename(file, "New.pdf"), identity: identity) }
        try await Task.sleep(for: .milliseconds(250))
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
        let controller = controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        await controller.performCourseMaterials(.rename(file, ""), identity: controller.courseMaterialsIdentity)
        #expect(controller.courseMaterialsProblem == .local(.invalidName(.empty)))
        #expect(controller.courseMaterialsProblem?.message == LocalFileActionError.invalidName(.empty).errorDescription)
        #expect(controller.courseMaterialsUndo.isEmpty)
        #expect(await fixture.contents(fixture.path.value) == "original")
        let fallback = CourseMaterialsFailure(CocoaError(.fileReadNoPermission))
        #expect(fallback == .unavailable)
        #expect(fallback.message == CourseMaterialsFailure.fallback.text)
        #expect(CourseMaterialsFailure.fallback.italian != CourseMaterialsFailure.fallback.english)
        await fixture.remove()
    }

    /// The controller's boundary also enforces confirmation: bypassing the field cannot change
    /// an extension. Explicit confirmation is then passed all the way to the real Core rename.
    @Test func extensionChangeNeedsConfirmationAtDispatch() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = controller(fixture)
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
        let controller = controller(fixture)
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
    @Test func syncRefreshesExcludedNoticeAndListing() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        await controller.performCourseMaterials(.trash(file), identity: controller.courseMaterialsIdentity)
        #expect(controller.courseMaterialsFiles[1]?.first?.updatedOnMoodle == false)
        let date = Date(timeIntervalSince1970: 12345)
        try await fixture.database.recordExcludedChanges(rootID: fixture.rootID, updated: [file.id: "v2"],
            notified: [file.id: "v2"], transferred: [:], forgotten: [], at: date)
        let update = ExcludedUpdate(remoteID: file.id, courseID: 1, fileName: file.name, revision: "v2")
        let operation = UUID()
        controller.setOperationForTesting(operation)
        var task: Task<Void, Never>?
        await withCheckedContinuation { (read: CheckedContinuation<Void, Never>) in
            controller.beforeMaterialsReadPublicationForTesting = { read.resume() }
            task = Task {
                await controller.completeSyncForTesting(operation,
                    summary: SyncProgress(completed: 0, total: 0, added: 0, updated: 0,
                        preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0, excludedUpdates: [update]))
            }
        }
        await task?.value
        controller.beforeMaterialsReadPublicationForTesting = nil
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
        let controller = controller(fixture)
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

    /// A failed rename surfaces Core's display-ready nameTaken failure while preserving both
    /// files. The app must never implement rename through an overwriting filesystem shortcut.
    @Test func occupiedNamePreservesBothFiles() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let controller = controller(fixture)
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
        let controller = controller(fixture)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        let lease = try await controller.acquireOperationGateForTesting(.syncing(UUID()))
        let task = Task { await controller.performCourseMaterials(.rename(file, "New.pdf"), identity: identity) }
        try await Task.sleep(for: .milliseconds(150))
        #expect(controller.courseMaterialsBusy)
        task.cancel(); await task.value
        await lease.release()
        #expect(!controller.courseMaterialsBusy)
        #expect(controller.courseMaterialsUndo.isEmpty)
        #expect(await fixture.contents(fixture.path.value) == "original")
        #expect(await fixture.contents("Course/Slides/New.pdf") == nil)
        await fixture.remove()
    }


    /// P1 regression: renewing a token for the same validated account retires the course-list
    /// cache, not the user's exclusion choices or in-memory Undo history.
    @Test func sameAccountReauthenticationKeepsExclusionsAndUndo() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let persisted = OSAllocatedUnfairLock(initialState: "previous")
        let vault = CredentialVault(read: { _ in persisted.withLock { $0 } },
            write: { value in persisted.withLock { $0 = value } })
        let controller = controller(fixture, vault: vault)
        controller.setMaterialsAccountForTesting(7)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        let identity = controller.courseMaterialsIdentity
        await controller.performCourseMaterials(.trash(file), identity: identity)
        let undo = controller.courseMaterialsUndo
        try await controller.saveMaterialsCredentialForTesting("renewed", accountID: 7)
        controller.forgetCourseListForTesting()
        controller.setMaterialsAccountForTesting(7)
        #expect(persisted.withLock { $0 } == "renewed")
        #expect(controller.courseMaterialsIdentity == identity)
        #expect(controller.courseMaterialsUndo == undo && !undo.isEmpty)
        #expect(controller.courseMaterialsFiles[1]?.first?.isExcluded == true)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        await fixture.remove()
    }

    /// P1 regression: failed cleanup must happen before credential persistence. A reconstructed
    /// controller still has the old account's credential and exclusions; a fresh retry removes
    /// those rows before saving the replacement, so restart cannot bypass an in-memory barrier.
    @Test func cleanupFailureCannotPersistReplacementAccount() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let persisted = OSAllocatedUnfairLock(initialState: "previous")
        let vault = CredentialVault(read: { _ in persisted.withLock { $0 } },
            write: { value in persisted.withLock { $0 = value } })
        let controller = controller(fixture, vault: vault)
        controller.setMaterialsAccountForTesting(1)
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        await controller.performCourseMaterials(.trash(file), identity: controller.courseMaterialsIdentity)
        controller.failMaterialsCleanupForTesting()
        await #expect(throws: SyncDatabaseError.execution) {
            try await controller.saveMaterialsCredentialForTesting("replacement", accountID: 2)
        }
        #expect(persisted.withLock { $0 } == "previous")
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        let restartedVault = CredentialVault(read: { _ in persisted.withLock { $0 } },
            write: { value in persisted.withLock { $0 = value } })
        let restarted = self.controller(fixture, vault: restartedVault)
        #expect(try await restartedVault.load() == "previous")
        restarted.setMaterialsAccountForTesting(1)
        await restarted.refreshCourseMaterials()
        #expect(restarted.courseMaterialsFiles[1]?.first?.isExcluded == true)
        try await restarted.saveMaterialsCredentialForTesting("replacement", accountID: 2)
        #expect(persisted.withLock { $0 } == "replacement")
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).isEmpty)
        await fixture.remove()
    }

    /// P1 regression: both real sync entry points must await cleanup, not race it for a gate.
    /// Without that barrier they finish as busy while the lease is held, instead of waiting
    /// until the old account's exclusions have been removed before starting reconciliation.
    @Test(arguments: [false, true]) func syncWaitsForAccountCleanup(automatic: Bool) async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let token = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 2)
        let controller = WeBeepAuthenticationController(testRootURL: fixture.root,
            database: fixture.database, rootID: fixture.rootID, apiClient: MoodleRecordingProtocol.makeClient(),
            downloader: MoodleRecordingProtocol.makeDownloader(),
            credentialVault: CredentialVault(read: { _ in token }, write: { _ in }), deleteCredential: {})
        controller.setMaterialsFileStoreForTesting(fixture.store)
        controller.setMaterialsAccountForTesting(1)
        let course = RemoteCourseSummary(id: 1, shortName: "Course", displayName: "Course",
            isVisible: true, startDate: nil, endDate: nil)
        controller.setCoursesForTesting([course])
        try await controller.restoreScopesForTesting([course])
        await controller.refreshCourseMaterials()
        let file = try #require(controller.courseMaterialsFiles[1]?.first)
        await controller.performCourseMaterials(.trash(file), identity: controller.courseMaterialsIdentity)
        let lease = try await controller.acquireOperationGateForTesting(.syncing(UUID()))
        controller.setMaterialsAccountForTesting(2)
        let task = Task {
            if automatic { _ = await controller.runAutomaticSyncForTesting() }
            else { controller.synchronizeNow(); await controller.waitForSyncForTesting() }
        }
        try await Task.sleep(for: .milliseconds(250))
        #expect(controller.isSyncActive)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        await lease.release()
        await task.value
        try await controller.waitForMaterialsCleanupForTesting()
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).isEmpty)
        #expect(!controller.isSyncActive)
        // Drain the background page refresh started after reconciliation, before removing files.
        await controller.refreshCourseMaterials()
        await fixture.remove()
    }


    /// P2 regression: recovering a previously unavailable root clears a read failure. Action
    /// failures have a separate lifetime and are not erased by their own follow-up refresh.
    @Test func successfulRefreshClearsReadFailure() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let unavailable = fixture.directory.appendingPathComponent("recovered-root")
        let controller = WeBeepAuthenticationController(testRootURL: unavailable,
            database: fixture.database, rootID: fixture.rootID, deleteCredential: {})
        await controller.refreshCourseMaterials()
        #expect(controller.courseMaterialsProblem == .unavailable)
        try await Task.detached {
            try FileManager.default.createDirectory(at: unavailable, withIntermediateDirectories: true)
        }.value
        await controller.refreshCourseMaterials()
        #expect(controller.courseMaterialsProblem == nil)
        #expect(controller.courseMaterialsFiles[1]?.isEmpty == true)
        await fixture.remove()
    }


    /// P1 restart regression: an expired stored token can be renewed without first restoring
    /// siteInfo. The durable accepted site/account preserves exclusions; Undo remains memory-only.
    @Test func reconstructedSameAccountRenewalKeepsExclusions() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let persisted = OSAllocatedUnfairLock(initialState: "previous")
        let vault = CredentialVault(read: { _ in persisted.withLock { $0 } },
            write: { value in persisted.withLock { $0 = value } })
        let original = controller(fixture, vault: vault)
        original.setMaterialsAccountForTesting(7)
        await original.refreshCourseMaterials()
        let file = try #require(original.courseMaterialsFiles[1]?.first)
        await original.performCourseMaterials(.trash(file), identity: original.courseMaterialsIdentity)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        // New controller, no siteInfo and no shared task or Undo array. Only the private owner
        // record and the synthetic credential survive, as after restarting with an expired token.
        let restartedVault = CredentialVault(read: { _ in persisted.withLock { $0 } },
            write: { value in persisted.withLock { $0 = value } })
        let restarted = controller(fixture, vault: restartedVault)
        try await restarted.saveMaterialsCredentialForTesting("renewed", accountID: 7)
        restarted.forgetCourseListForTesting()
        restarted.setMaterialsAccountForTesting(7)
        await restarted.refreshCourseMaterials()
        #expect(persisted.withLock { $0 } == "renewed")
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).count == 1)
        #expect(restarted.courseMaterialsFiles[1]?.first?.isExcluded == true)
        #expect(restarted.courseMaterialsUndo.isEmpty)
        await fixture.remove()
    }

    /// The same numeric user id at another university is a different owner. The durable record
    /// is scoped to the site, so it cannot preserve the first site's exclusions on sign-in.
    @Test func durableAcceptedOwnerIsSiteScoped() async throws {
        let fixture = try await MaterialsWiringFixture.make()
        let original = controller(fixture)
        original.setMaterialsAccountForTesting(7)
        await original.refreshCourseMaterials()
        let file = try #require(original.courseMaterialsFiles[1]?.first)
        await original.performCourseMaterials(.trash(file), identity: original.courseMaterialsIdentity)
        let restarted = WeBeepAuthenticationController(testRootURL: fixture.root,
            database: fixture.database, rootID: fixture.rootID,
            credentialVault: CredentialVault(read: { _ in "previous" }, write: { _ in }),
            deleteCredential: {}, site: MoodleSite.unipd[0])
        try await restarted.saveMaterialsCredentialForTesting("other-site", accountID: 7)
        #expect(try await fixture.database.excludedItems(rootID: fixture.rootID).isEmpty)
        await fixture.remove()
    }

}
