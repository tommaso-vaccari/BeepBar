import Foundation
import Testing
@testable import BeepbarCore

@Suite(.serialized) struct RootOperationGateTests {
    /// Sync waits only for Materials snapshots. Cancellation stops that wait and never runs
    /// the body; other exclusive operations retain their existing immediate busy behavior.
    @Test func syncWaitsForListingAndCanCancel() async throws {
        let gate = RootOperationGate()
        let listing = try await gate.acquire(.listingMaterials(UUID()))
        let task = Task {
            try await gate.withLease(.syncing(UUID()), waitingForMaterialsListing: true) { true }
        }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await gate.currentOperation() != nil)
        await listing.release()
        let move = try await gate.acquire(.movingLocalFile(UUID()))
        await #expect(throws: RootOperationGateError.self) {
            try await gate.withLease(.syncing(UUID()), waitingForMaterialsListing: true) { true }
        }
        await move.release()
        #expect(await gate.currentOperation() == nil)
    }

    /// Lets a test control the gate's 100 ms wait: each wait reports itself and blocks until released.
    private actor WaitGate {
        private var requests = 0
        private var finished = false
        private var requestWaiters: [CheckedContinuation<Void, Never>] = []
        private var pending: [CheckedContinuation<Void, Never>] = []

        func sleep() async {
            requests += 1
            let waiters = requestWaiters
            requestWaiters = []
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { pending.append($0) }
        }

        func waitForRequest(count: Int = 1) async {
            while requests < count && !finished {
                await withCheckedContinuation { requestWaiters.append($0) }
            }
        }

        /// The operation under test ended (also when it failed instead of waiting), so a test
        /// fails on its assertions instead of hanging in `waitForRequest`.
        func finish() {
            finished = true
            let waiters = requestWaiters
            requestWaiters = []
            waiters.forEach { $0.resume() }
        }

        func releaseAll() {
            let continuations = pending
            pending = []
            continuations.forEach { $0.resume() }
        }
    }

    /// #416: a sync requested while Organize holds the lease waits, then runs once it is released.
    @Test func syncWaitsForOrganizeAndRunsAfterRelease() async throws {
        let gate = RootOperationGate()
        let waits = WaitGate()
        let organize = try await gate.acquire(.organizingCourse(7))
        let task = Task {
            try await gate.withLease(.syncing(UUID()), waitingForMaterialsListing: true, waitingForOrganize: true, sleep: { _ in await waits.sleep() }) { true }
        }
        Task { _ = try? await task.value; await waits.finish() }
        await waits.waitForRequest()
        // Still waiting: Organize holds the lease and the sync body has not run.
        #expect(await gate.currentOperation() == .organizingCourse(7))
        await organize.release()
        await waits.releaseAll()
        #expect(try await task.value)
        #expect(await gate.currentOperation() == nil)
    }

    /// Cancelling the waiting sync ends with cancellation, never runs the body, and leaves the
    /// gate to Organize until it releases.
    @Test func cancellingSyncWaitingForOrganizeLeavesTheGateConsistent() async throws {
        let gate = RootOperationGate()
        let waits = WaitGate()
        let organize = try await gate.acquire(.organizingCourse(7))
        let task = Task {
            try await gate.withLease(.syncing(UUID()), waitingForOrganize: true, sleep: { _ in await waits.sleep() }) { true }
        }
        Task { _ = try? await task.value; await waits.finish() }
        await waits.waitForRequest()
        task.cancel()
        await waits.releaseAll()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await gate.currentOperation() == .organizingCourse(7))
        await organize.release()
        #expect(await gate.currentOperation() == nil)
        let next = try await gate.acquire(.syncing(UUID()))
        await next.release()
    }

    /// Without `waitingForOrganize`, and for every other lease kind, the old fail-fast stays.
    @Test func syncStillFailsFastWhenNotWaitingForOrganize() async throws {
        let gate = RootOperationGate()
        let organize = try await gate.acquire(.organizingCourse(7))
        await #expect(throws: RootOperationGateError.busy(.organizingCourse(7))) {
            try await gate.withLease(.syncing(UUID()), waitingForMaterialsListing: true) { true }
        }
        await organize.release()
    }

    /// The student's operations on a folder, by the call that takes the lease.
    enum FolderOperation: CaseIterable, Sendable {
        case keepLocal, useRemote, keepBoth, remoteChange, renameCourse, previewModule, applyModule, deleteModuleRule
        /// These ask Moodle once they have the lease. The fixture has an interrupted move for them: with the lease
        /// they refuse because of it, before the network.
        var refusesInterruptedMove: Bool { self == .applyModule || self == .deleteModuleRule }
    }

    /// Home and a course page read listings in the background: the student must not meet «folder busy» for one.
    @Test(arguments: FolderOperation.allCases) func aFolderOperationWaitsForAListing(_ operation: FolderOperation) async throws {
        let waits = WaitGate()
        let gate = RootOperationGate(sleep: { _ in await waits.sleep() })
        let fixture = try await FolderFixture(gate: gate)
        defer { fixture.remove() }
        let plan = operation == .applyModule ? try await fixture.preview() : nil
        if operation.refusesInterruptedMove { try await fixture.interruptMove() }
        let listing = try await gate.acquire(.listingMaterials(UUID()))
        let task = Task { try await fixture.run(operation, plan: plan) }
        Task { _ = try? await task.value; await waits.finish() }
        await waits.waitForRequest()
        await listing.release()
        await waits.releaseAll()
        if operation.refusesInterruptedMove {
            await #expect(throws: ModulePathMigrationError.pendingRecovery) { try await task.value }
        } else {
            try await task.value
        }
        #expect(await gate.currentOperation() == nil)
    }

    @Test(arguments: FolderOperation.allCases) func aFolderOperationFailsAtOnceDuringASync(_ operation: FolderOperation) async throws {
        let gate = RootOperationGate(sleep: { _ in Issue.record("it waited for a sync"); throw CancellationError() })
        let fixture = try await FolderFixture(gate: gate)
        defer { fixture.remove() }
        let plan = operation == .applyModule ? try await fixture.preview() : nil
        let id = UUID()
        let sync = try await gate.acquire(.syncing(id))
        await #expect(throws: RootOperationGateError.busy(.syncing(id))) { try await fixture.run(operation, plan: plan) }
        await sync.release()
    }

    /// Course 42 in «Old» with one open conflict and one module.
    private struct FolderFixture: Sendable {
        let root: URL
        let rootID = UUID()
        let gate: RootOperationGate
        let database: SyncDatabase
        let store: FileStore
        let conflict: UUID

        init(gate: RootOperationGate) async throws {
            self.gate = gate
            root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root.appending(path: "Files"), withIntermediateDirectories: true)
            database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
            store = try FileStore(root: root)
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            try await database.upsertScope(SyncScope(rootID: rootID, courseID: 42, displayName: "Course", localFolder: "Old", enabled: true))
            try Data("local".utf8).write(to: root.appending(path: "Files/notes.txt"))
            let stage = try await store.createStage()
            try await store.write(Data("remote".utf8), to: stage)
            let artifact = try await store.finalize(stage)
            let outcome = try await SyncTransactionCoordinator(database: database, fileStore: store).install(
                rootID: rootID, remoteID: "file", destination: RelativePath("Files/notes.txt"), expectedLocal: .missing,
                remote: RemoteState(sha256: artifact.sha256, revision: "2"), artifact: artifact)
            guard case .conflict(let record) = outcome else { throw CocoaError(.featureUnsupported) }
            conflict = record.id
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        private var migrator: ModulePathMigrator {
            ModulePathMigrator(rootID: rootID, database: database, fileStore: store, gate: gate, apiClient: WeBeepAPIClient())
        }

        func interruptMove() async throws {
            try await database.beginModuleMove(PendingModuleMove(
                rootID: rootID, courseID: 42, moduleID: 7, action: .set, oldFolder: nil, newFolder: "Custom", lastKnownName: "Slides", files: []))
        }

        func preview() async throws -> ModuleMovePreview {
            let file = RemoteFileCandidate(
                id: "new", courseID: 42, sectionID: 3, moduleID: 7, sectionName: "Resources", moduleName: "Slides", filename: "new.pdf", remoteFilePath: "/",
                canonicalPluginPath: "pluginfile.php/42/new.pdf", downloadURL: nil, size: 10, modifiedAt: nil, observedRevision: "1", isSupported: true)
            let module = RemoteContentModule(id: 7, name: "Slides", files: [file])
            return try await migrator.preview(
                courseID: 42, moduleID: 7, courseFolder: "Old", action: .set, folder: "Custom",
                contents: RemoteCourseContents(sections: [RemoteContentSection(id: 3, name: "Resources", modules: [module])], issueCount: 0))
        }

        func run(_ operation: FolderOperation, plan: ModuleMovePreview?) async throws {
            switch operation {
            case .keepLocal: try await ConflictResolver(database: database, fileStore: store, gate: gate).keepLocal(id: conflict)
            case .useRemote: _ = try await ConflictResolver(database: database, fileStore: store, gate: gate).useRemote(id: conflict)
            case .keepBoth:
                let outcome = try await ConflictResolver(database: database, fileStore: store, gate: gate)
                    .keepBoth(id: UUID(), rootID: rootID, owner: #require(SyncRootOwner(siteID: MoodleSite.all[0].id, userID: 1)), expectedLocalSHA256: "")
                #expect(outcome == .notOwned)
            case .remoteChange:
                let outcome = try await RemoteChangeResolver(database: database, fileStore: store, gate: gate).perform(.leaveHere, on: UUID(), rootID: rootID)
                #expect(outcome == .gone)
            case .renameCourse: try await CourseFolderRenamer(database: database, fileStore: store, gate: gate).rename(rootID: rootID, courseID: 42, from: "Old", to: "New")
            case .previewModule: _ = try await preview()
            case .applyModule: try await migrator.apply(#require(plan), courseFolder: "Old", token: "token")
            case .deleteModuleRule: try await migrator.deleteUnavailableRule(courseID: 42, moduleID: 7, token: "token")
            }
        }
    }

    @Test func rejectsOverlappingOperationsAndReleasesTheLease() async throws {
        let gate = RootOperationGate()
        let lease = try await gate.acquire(.syncing(UUID()))

        await #expect(throws: RootOperationGateError.self) {
            try await gate.acquire(.renaming(42))
        }

        await lease.release()
        let rename = try await gate.acquire(.renaming(42))
        await rename.release()
        #expect(await gate.currentOperation() == nil)
    }

    @Test func releasesTheLeaseWhenAnOperationIsCancelled() async throws {
        let gate = RootOperationGate()
        let task = Task {
            try await gate.withLease(.syncing(UUID())) {
                try await Task.sleep(for: .seconds(30))
            }
        }

        try await Task.sleep(for: .milliseconds(10))
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(await gate.currentOperation() == nil)
    }
}
