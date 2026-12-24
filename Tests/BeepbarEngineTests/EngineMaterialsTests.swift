@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Ports of the Mac's `CourseMaterialsWiringTests` onto the engine (#460): the real Core actions over a
/// throwaway folder and database, then the engine's own rules (one action, stale results, what is read again)
/// over a scripted store. The only real wait is Core's own 100 ms look at a busy folder.
@Suite(.timeLimit(.minutes(1)))
struct EngineMaterialsTests {
    static let path = "Analisi I/Slides/Notes.pdf"

    struct Fixture {
        let h: RunHarness
        let gate: RootOperationGate
        let trash: URL
        var database: SyncDatabase { h.install.database }
        var rootID: UUID { h.install.rootID }

        /// Course 1 with one synced file, `Slides/Notes.pdf`, and its page open.
        static func make(systemTrash: Bool = false) async throws -> Fixture {
            let gate = RootOperationGate()
            let trash = FileManager.default.temporaryDirectory.appendingPathComponent("materials-trash-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let h = try await RunHarness.make(prepare: { install in
                let file = install.root.appendingPathComponent(EngineMaterialsTests.path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("original".utf8).write(to: file)
                let path = try RelativePath(EngineMaterialsTests.path)
                guard case .present(let snapshot) = try await FileStore(root: install.root).snapshotRegularFile(path) else { throw LocalFileActionError.changed }
                try await install.database.upsertBaseline(rootID: install.rootID, baseline: Baseline(
                    remoteID: "remote", relativePath: path, sha256: snapshot.sha256, remoteRevision: "v1", courseID: 1, moduleID: 10))
            }, materials: { install in
                CoreMaterialsStore(database: install.database, gate: gate, fileStore: systemTrash ? nil : try! Self.store(install.root, trash: trash))
            })
            let fixture = Fixture(h: h, gate: gate, trash: trash)
            await fixture.show(1)
            return fixture
        }

        /// A synthetic Trash. Only macOS reports where an item went.
        private static func store(_ root: URL, trash: URL) throws -> FileStore {
            #if os(Windows)
            try FileStore(root: root, trash: { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent(UUID().uuidString)) })
            #else
            try FileStore(root: root, beforeMove: nil, locatingTrash: {
                let destination = trash.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: $0, to: destination)
                return destination
            })
            #endif
        }

        var materials: MaterialsSnapshot { h.snapshot.materials }
        var files: [MaterialInput] { materials.files[1] ?? [] }
        func show(_ id: Int64) async {
            #expect(await h.run(.showMaterials(courseID: id)) == .ok)
            await h.until { $0.materials.files[id] != nil && $0.materials.loadingCourseID == nil }
        }
        /// Submits an action and returns once it has ended and the listing was read again.
        func act(_ command: EngineCommand) async {
            #expect(await h.run(command) == .ok)
            await settled()
        }
        func settled() async { await h.until { !$0.materials.isBusy && $0.materials.loadingCourseID == nil } }
        func change(_ change: MaterialChange, id: String = "remote") async { await act(.changeMaterial(courseID: 1, id: id, change)) }
        func write(_ text: String, to path: String = EngineMaterialsTests.path) throws { try Data(text.utf8).write(to: h.install.root.appendingPathComponent(path)) }
        func contents(_ path: String) -> String? { try? String(contentsOf: h.install.root.appendingPathComponent(path), encoding: .utf8) }
        func remove() { h.remove(); try? FileManager.default.removeItem(at: trash) }
    }

    // MARK: Over the real Core

    @Test func theListingTellsSyncedFilesFromTheStudentsOwn() async throws {
        let f = try await Fixture.make()
        defer { f.remove() }
        try f.write("mine", to: "Analisi I/zz.txt")
        await f.show(1)
        #expect(f.files.map(\.path) == ["Slides/Notes.pdf", "zz.txt"])
        #expect(f.files.map(\.state) == [.synced, .personal])
        #expect(f.files.map(\.id) == ["remote", "local:Analisi I/zz.txt"])
        #expect(f.files[0].bytes == 8)
        // A course with no files has been read all the same.
        await f.show(2)
        #expect(f.materials.files[2] == [] && f.files.count == 2)
    }

    @Test func renamingAsksBeforeChangingTheExtension() async throws {
        let f = try await Fixture.make()
        defer { f.remove() }
        await f.change(.rename("A/B.txt"))
        #expect(f.materials.problem == .local(.invalidName(.forbiddenCharacter("/"))))
        await f.change(.rename("Notes.txt"))
        #expect(f.materials.problem == .extensionConfirmation && f.materials.undoDepth == 0)
        #expect(f.contents(Self.path) == "original")

        await f.change(.rename("Notes.txt", extensionConfirmed: true))
        #expect(f.materials.problem == nil)
        #expect(f.files.map(\.path) == ["Slides/Notes.txt"] && f.files[0].id == "remote", "a renamed file stays the same synced file")
        #expect(f.materials.undo == BilingualText("Rinominato in «Notes.txt» · resta sincronizzato", "Renamed to “Notes.txt” · stays synced"))
        // Only the case of the extension: nothing to ask.
        await f.change(.rename("Other.TXT"))
        #expect(f.materials.problem == nil && f.materials.undoDepth == 2)
    }

    @Test func undoTakesBackTheActionsOneByOne() async throws {
        let f = try await Fixture.make()
        defer { f.remove() }
        try FileManager.default.createDirectory(at: f.h.install.root.appendingPathComponent("Analisi I/Later"), withIntermediateDirectories: true)
        await f.change(.move(toFolder: "Later"))
        #expect(f.materials.undo == BilingualText("Spostato in «Notes.pdf» · resta sincronizzato", "Moved to “Notes.pdf” · stays synced"))
        await f.change(.rename("Final.pdf"))
        await f.change(.move(toFolder: ""))
        #expect(f.files.map(\.path) == ["Final.pdf"] && f.materials.undoDepth == 3)
        #expect(try await f.database.baseline(rootID: f.rootID, remoteID: "remote")?.relativePath.value == "Analisi I/Final.pdf")

        // Undo works from another course's page too, and its listing is read again when it opens.
        await f.show(2)
        await f.act(.undoMaterialChange)
        #expect(f.materials.undoDepth == 2 && f.contents("Analisi I/Later/Final.pdf") == "original")
        await f.show(1)
        #expect(f.files.map(\.path) == ["Later/Final.pdf"])
        await f.act(.undoMaterialChange)
        await f.act(.undoMaterialChange)
        #expect(f.files.map(\.path) == ["Slides/Notes.pdf"] && f.materials.undoDepth == 0 && f.materials.undo == nil)
        #expect(f.h.engine.submit(.undoMaterialChange) == .state)
    }

    @Test func trashExcludesTheFileAndUndoBringsItBackWhereTheSystemCan() async throws {
        let f = try await Fixture.make()
        defer { f.remove() }
        await f.change(.rename("Edited.pdf"))
        try f.write("my annotations", to: "Analisi I/Slides/Edited.pdf")
        await f.change(.trash)
        #expect(f.materials.problem == nil && f.materials.undoDepth == 2)
        #expect(f.files.map(\.state) == [.excluded] && f.files[0].isLocallyModified)
        #expect(f.materials.undo == BilingualText("«Edited.pdf» nel Cestino · non verrà più scaricato", "“Edited.pdf” in Trash · will no longer be downloaded"))
        #expect(f.contents("Analisi I/Slides/Edited.pdf") == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).count == 1)
        // An excluded file takes no other action.
        await f.change(.rename("Again.pdf"))
        #expect(f.materials.problem == .local(.changed))

        await f.act(.undoMaterialChange)
        #if os(Windows)
        // The Recycle Bin does not say where the item went: the student is told how to get it back, and the
        // older actions can still be undone.
        #expect(f.materials.problem == .local(.undoUnavailable))
        #expect(f.materials.undoDepth == 1 && f.files.map(\.state) == [.excluded])
        #else
        #expect(f.materials.problem == nil && f.materials.undoDepth == 1)
        #expect(f.files.map(\.state) == [.synced] && f.contents("Analisi I/Slides/Edited.pdf") == "my annotations")
        #expect(try await f.database.excludedItems(rootID: f.rootID).isEmpty)
        #endif
    }

    @Test func downloadAgainEndsTheExclusionAndItsUndo() async throws {
        let f = try await Fixture.make()
        defer { f.remove() }
        #expect(f.h.engine.submit(.changeMaterial(courseID: 1, id: "remote", .downloadAgain)) == .state)
        await f.change(.trash)
        await f.change(.downloadAgain)
        #expect(f.files.isEmpty && f.materials.undoDepth == 0 && f.materials.undo == nil)
        #expect(try await f.database.excludedItems(rootID: f.rootID).isEmpty)
        #expect(f.contents(Self.path) == nil, "nothing is downloaded or restored now")
    }

    @Test func aFileReplacedOrInTheWayIsNeverTouched() async throws {
        let f = try await Fixture.make()
        defer { f.remove() }
        try f.write("neighbour", to: "Analisi I/Slides/Taken.pdf")
        await f.change(.rename("Taken.pdf"))
        #expect(f.materials.problem == .local(.nameTaken))
        #expect(f.contents(Self.path) == "original" && f.contents("Analisi I/Slides/Taken.pdf") == "neighbour")

        // Replaced after the page showed it: another file at the same path.
        let url = f.h.install.root.appendingPathComponent(Self.path)
        try FileManager.default.moveItem(at: url, to: f.trash.appendingPathComponent("kept-so-the-identity-is-not-reused"))
        try f.write("replacement")
        await f.change(.trash)
        #expect(f.materials.problem == .local(.changed) && f.materials.undoDepth == 0)
        #expect(f.contents(Self.path) == "replacement")
    }

    @Test func anActionWaitsForTheFolderAndLeavingThePageCancelsIt() async throws {
        let f = try await Fixture.make()
        defer { f.remove() }
        var lease = try await f.gate.acquire(.syncing(UUID()))
        #expect(await f.h.run(.changeMaterial(courseID: 1, id: "remote", .rename("Later.pdf"))) == .ok)
        #expect(f.materials.isBusy && f.contents(Self.path) == "original")
        #expect(f.h.engine.submit(.changeMaterial(courseID: 1, id: "remote", .trash)) == .busy)
        await lease.release()
        await f.settled()
        #expect(f.files.map(\.path) == ["Slides/Later.pdf"])

        lease = try await f.gate.acquire(.syncing(UUID()))
        #expect(await f.h.run(.changeMaterial(courseID: 1, id: "remote", .rename("Never.pdf"))) == .ok)
        #expect(await f.h.run(.showMaterials(courseID: nil)) == .ok)
        await f.h.until { !$0.materials.isBusy }
        await lease.release()
        #expect(f.materials.problem == nil && f.materials.undoDepth == 1)
        #expect(f.contents("Analisi I/Slides/Later.pdf") == "original")
    }

    // MARK: The engine's own rules

    private static let row = MaterialInput(
        id: "remote", path: "Notes.pdf", modified: Date(timeIntervalSince1970: 0), bytes: 1,
        rootPath: try! RelativePath("Analisi I/Notes.pdf"), identity: DirectoryIdentity(device: 1, inode: 2))
    static let renamed = MaterialsUndo.move(LocalMoveRecord(
        remoteID: "remote", from: try! RelativePath("Analisi I/Notes.pdf"), to: try! RelativePath("Analisi I/New.pdf"),
        identity: DirectoryIdentity(device: 1, inode: 2), previousPlacement: nil))

    private func callback(_ token: String) -> URL {
        URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
    }

    private func scripted(withAccess: Bool = false) async throws -> (RunHarness, FakeMaterialsStore) {
        let store = FakeMaterialsStore(files: [Self.row], undo: Self.renamed)
        let h = try await RunHarness.make(withAccess: withAccess, materials: { _ in store })
        #expect(h.engine.submit(.showMaterials(courseID: 1)) == .ok)
        await h.until { $0.materials.files[1] != nil }
        return (h, store)
    }
    private static let rename = EngineCommand.changeMaterial(courseID: 1, id: "remote", .rename("New.pdf"))

    @Test func anActionThatFinishedAfterThePageLeftKeepsItsUndo() async throws {
        let (h, store) = try await scripted()
        defer { h.remove() }
        let gate = PlainGate()
        store.holdActions(gate)
        #expect(await h.run(Self.rename) == .ok)
        for await _ in store.held { break }
        #expect(await h.run(.showMaterials(courseID: nil)) == .ok)
        gate.open()
        await h.until { !$0.materials.isBusy }
        #expect(h.snapshot.materials.undoDepth == 1)
        #expect(h.snapshot.materials.files[1] == nil && store.listings == 1, "a page that is not on screen is not read again")
    }

    @Test func signingOutOrChangingFolderDropsEverythingAndTheLateResult() async throws {
        for changesFolder in [false, true] {
            let (h, store) = try await scripted(withAccess: true)
            defer { h.remove() }
            #expect(await h.run(Self.rename) == .ok)
            await h.until { $0.materials.undoDepth == 1 && $0.materials.loadingCourseID == nil }
            let gate = PlainGate()
            store.holdActions(gate)
            #expect(await h.run(Self.rename) == .ok)
            for await _ in store.held { break }
            let other = FileManager.default.temporaryDirectory.appendingPathComponent("materials-root-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: other) }
            let epoch = h.snapshot.courses.rootEpoch
            #expect(h.engine.submit(changesFolder ? .setRoot(other.path) : .signOut) == .ok)
            await h.until { changesFolder ? $0.courses.rootEpoch > epoch : $0.account.state == .notConnected }
            // The page on screen is read again from the new folder; after a sign-out there is no page.
            var expected = MaterialsSnapshot()
            if changesFolder {
                await h.until { $0.materials.files[1] != nil && $0.materials.loadingCourseID == nil }
                expected.files = h.snapshot.materials.files
            }
            #expect(h.snapshot.materials == expected)
            let listings = store.listings
            gate.open()
            await h.engine.materialsRuntime.worker?.value
            #expect(h.snapshot.materials == expected && store.listings == listings, "a late result reached another folder or account")
        }
    }

    @Test func aNewSignInKeepsTheUndoOfTheSameAccountOnly() async throws {
        let (h, _) = try await scripted()
        defer { h.remove() }
        #expect(await h.run(Self.rename) == .ok)
        await h.until { $0.materials.undoDepth == 1 && $0.materials.loadingCourseID == nil }
        let owner = Int(try #require(await h.engine.validatedIdentity?.owner.userID))
        for (token, user, depth) in [("SAME", owner, 1), ("OTHER", owner + 1, 0)] {
            h.install.fakes.validator.answer(token, .success(FakeAccountValidator.info(userID: user)))
            h.install.api.answer(token, userID: user, .success([remoteCourse(1, "Analisi")]))
            let epoch = h.snapshot.account.accountEpoch
            #expect(h.engine.submit(.completeLogin(callbackURL: callback(token), cookies: [])) == .ok)
            await h.until { $0.account.accountEpoch > epoch }
            #expect(h.snapshot.materials.undoDepth == depth)
        }
    }

    @Test func aSyncReadsThePageOnScreenAgainAndNoOther() async throws {
        let (h, store) = try await scripted()
        defer { h.remove() }
        await h.runToEnd(ends: 1)
        await h.until { $0.materials.loadingCourseID == nil }
        #expect(store.listings == 2)
        #expect(await h.run(.showMaterials(courseID: nil)) == .ok)
        await h.runToEnd(ends: 2)
        #expect(store.listings == 2 && h.snapshot.materials.loadingCourseID == nil)
    }

    @Test func aGoodReadClearsAFailedReadAndNotAFailedAction() async throws {
        let (h, store) = try await scripted()
        defer { h.remove() }
        store.failListing(true)
        #expect(await h.run(.showMaterials(courseID: 1)) == .ok)
        await h.engine.materialsRuntime.read?.value
        #expect(h.snapshot.materials.problem == .unavailable && h.snapshot.materials.files[1] == [Self.row], "the last good listing stays")
        store.failListing(false)
        #expect(await h.run(.showMaterials(courseID: 1)) == .ok)
        await h.engine.materialsRuntime.read?.value
        #expect(h.snapshot.materials.problem == nil)

        store.failActions(with: LocalFileActionError.fileInUse)
        #expect(await h.run(Self.rename) == .ok)
        await h.until { !$0.materials.isBusy && $0.materials.loadingCourseID == nil }
        #expect(h.snapshot.materials.problem == .local(.fileInUse) && h.snapshot.materials.undoDepth == 0)
    }

    /// A rename carries an open conflict to the new path (#367), so the pending choices are read again.
    @Test func anActionReadsThePendingChoicesAgain() async throws {
        let (h, _) = try await scripted()
        defer { h.remove() }
        let moved = PendingChoice(id: PendingChoice.conflictID(UUID()), kind: .conflict, courseID: 1, path: "Analisi I/New.pdf",
                                  detectedAt: Date(timeIntervalSince1970: 0), options: ["keepLocal", "useRemote"])
        h.runner.setChoices([moved])
        #expect(await h.run(Self.rename) == .ok)
        await h.until { $0.choices.items == [moved] }
    }

    @Test func shutdownWaitsForTheActionInProgress() async throws {
        let (h, store) = try await scripted()
        defer { h.remove() }
        let gate = PlainGate()
        store.holdActions(gate)
        #expect(await h.run(Self.rename) == .ok)
        for await _ in store.held { break }
        h.engine.requestShutdown()
        #expect(!h.snapshot.isShutDown)
        gate.open()
        await h.until { $0.isShutDown }
        #expect(h.snapshot.materials.undoDepth == 1)
    }

    @Test func refusals() async throws {
        let (h, _) = try await scripted()
        defer { h.remove() }
        #expect(h.engine.submit(.showMaterials(courseID: 0)) == .invalidArgument)
        #expect(h.engine.submit(.showMaterials(courseID: 99)) == .notFound)
        #expect(h.engine.submit(.changeMaterial(courseID: 1, id: "nope", .trash)) == .notFound)
        #expect(h.engine.submit(.changeMaterial(courseID: 2, id: "remote", .trash)) == .notFound)
        #expect(h.engine.submit(.changeMaterial(courseID: 1, id: "remote", .move(toFolder: "../Fisica"))) == .invalidArgument)
        #expect(h.engine.submit(.undoMaterialChange) == .state)
        #expect(await h.run(.signOut) == .ok)
        #expect(h.engine.submit(.showMaterials(courseID: 1)) == .notSignedIn)
        #expect(h.engine.submit(Self.rename) == .notSignedIn)
        #expect(h.engine.submit(.showMaterials(courseID: nil)) == .ok)

        let bare = try await RunHarness.make()
        defer { bare.remove() }
        #expect(bare.engine.submit(.showMaterials(courseID: 1)) == .unsupported)
        #expect(bare.engine.submit(.undoMaterialChange) == .unsupported)
    }
}

/// Answers every listing with `files` and every action that can be undone with `undo`.
final class FakeMaterialsStore: MaterialsStore, @unchecked Sendable {
    struct Injected: Error {}
    private let lock = NSLock()
    private let files: [MaterialInput]
    private let undo: MaterialsUndo
    private var reads = 0
    private var actions: [MaterialsAction] = []
    private var listingFails = false
    private var actionFailure: (any Error)?
    private var gate: PlainGate?
    private let heldStream = AsyncStream.makeStream(of: Void.self)

    init(files: [MaterialInput], undo: MaterialsUndo) { self.files = files; self.undo = undo }

    var listings: Int { lock.withLock { reads } }
    /// What reached the store, in order.
    var performed: [MaterialsAction] { lock.withLock { actions } }
    /// Yields once per action that waits on the gate.
    var held: AsyncStream<Void> { heldStream.stream }
    func holdActions(_ gate: PlainGate) { lock.withLock { self.gate = gate } }
    func failListing(_ fails: Bool) { lock.withLock { listingFails = fails } }
    func failActions(with error: any Error) { lock.withLock { actionFailure = error } }

    func listing(courseID: Int64, rootID: UUID, rootPath: String) async throws -> [MaterialInput] {
        try lock.withLock {
            reads += 1
            if listingFails { throw Injected() }
            return files
        }
    }

    func perform(_ action: MaterialsAction, rootID: UUID, rootPath: String) async throws -> MaterialsUndo? {
        lock.withLock { actions.append(action) }
        if let gate = lock.withLock({ gate }) {
            heldStream.continuation.yield()
            await gate.wait()
        }
        if let error = lock.withLock({ actionFailure }) { throw error }
        switch action {
        case .undo, .downloadAgain: return nil // as `CoreMaterialsStore`
        case .rename, .move, .trash: return undo
        }
    }
}
