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
        static func make(
            systemTrash: Bool = false, opaqueBin: Bool = false, withAccess: Bool = false, wrap: @escaping (CoreMaterialsStore) -> any MaterialsStore = { $0 }
        ) async throws -> Fixture {
            let gate = RootOperationGate()
            let trash = FileManager.default.temporaryDirectory.appendingPathComponent("materials-trash-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let h = try await RunHarness.make(withAccess: withAccess, prepare: { install in
                let file = install.root.appendingPathComponent(EngineMaterialsTests.path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("original".utf8).write(to: file)
                let path = try RelativePath(EngineMaterialsTests.path)
                guard case .present(let snapshot) = try await FileStore(root: install.root).snapshotRegularFile(path) else { throw LocalFileActionError.changed }
                try await install.database.upsertBaseline(rootID: install.rootID, baseline: Baseline(
                    remoteID: "remote", relativePath: path, sha256: snapshot.sha256, remoteRevision: "v1", courseID: 1, moduleID: 10))
            }, materials: { install in
                var core = CoreMaterialsStore(database: install.database, gate: gate, fileStore: systemTrash ? nil : try! Self.store(install.root, trash: trash))
                if opaqueBin { core.binCannotRestore = true }
                return wrap(core)
            })
            let fixture = Fixture(h: h, gate: gate, trash: trash)
            await fixture.show(1)
            return fixture
        }

        /// A synthetic Trash. Only macOS can put an item back from it.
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
            // Not `run`: it returns at any publish, the late one of the action before included. A wait sent
            // after the command completes once the engine has taken the command.
            let waits = h.snapshot.waitsCompleted
            #expect(h.engine.submit(command) == .ok)
            #expect(h.engine.submit(.wait(until: .distantPast)) == .ok)
            await h.until { $0.waitsCompleted > waits }
            await settled()
        }
        /// The sidebar no longer syncs course 1.
        func stopSyncing() async {
            #expect(await h.run(.setCourseEnabled(id: 1, enabled: false)) == .ok)
        }
        func settled() async { await h.until { !$0.materials.isBusy && $0.materials.loadingCourseID == nil } }
        func change(_ change: MaterialChange, id: String = "remote") async { await act(.changeMaterial(courseID: 1, id: id, change)) }
        func write(_ text: String, to path: String = EngineMaterialsTests.path) throws { try Data(text.utf8).write(to: h.install.root.appendingPathComponent(path)) }
        func contents(_ path: String) -> String? { try? String(contentsOf: h.install.root.appendingPathComponent(path), encoding: .utf8) }
        func remove() { h.remove(); try? FileManager.default.removeItem(at: trash) }
    }

    // MARK: Over the real Core

    /// News opens a file of a course that is not synced, or was never open, through this listing (#932); it gives
    /// its own listing up (`nil`) right before the course page asks for another.
    @Test func aCourseThatIsNotSyncedIsListedWithItsSubfoldersAlsoRightAfterALeave() async throws {
        let f = try await Fixture.make()
        await f.stopSyncing()
        #expect(f.h.snapshot.settings.enabledCourses.contains(1) == false)
        try FileManager.default.createDirectory(at: f.h.install.root.appendingPathComponent("Analisi I/Slides/Week 2"), withIntermediateDirectories: true)
        try f.write("new", to: "Analisi I/Slides/Week 2/More.pdf")
        #expect(f.h.engine.submit(.showMaterials(courseID: nil)) == .ok)
        await f.show(1)
        await f.h.until { $0.materials.files[1]?.count == 2 }
        #expect(f.files.map(\.path) == ["Slides/Notes.pdf", "Slides/Week 2/More.pdf"])
        #expect(f.files.first?.id == "remote")
    }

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

    // MARK: Undo where the file cannot be taken out of the bin, as on Windows (#920)

    static func addSynced(_ name: String, _ remote: String, to f: Fixture) async throws {
        try f.write(name, to: "Analisi I/Slides/\(name)")
        let path = try RelativePath("Analisi I/Slides/\(name)")
        guard case .present(let snapshot) = try await FileStore(root: f.h.install.root).snapshotRegularFile(path) else { throw LocalFileActionError.changed }
        try await f.database.upsertBaseline(rootID: f.rootID, baseline: Baseline(
            remoteID: remote, relativePath: path, sha256: snapshot.sha256, remoteRevision: "v1", courseID: 1, moduleID: 10))
        await f.show(1)
    }

    /// From another course's page, or after the window was closed and opened again: the history is the engine's.
    @Test(arguments: [2, nil] as [Int64?])
    func undoOfABinnedFileWorksFromAnywhere(page: Int64?) async throws {
        let f = try await Fixture.make(opaqueBin: true)
        defer { f.remove() }
        try await Self.addSynced("Other.pdf", "other", to: f)
        await f.change(.trash)
        await f.change(.trash, id: "other")
        if let page { await f.show(page) } else { #expect(await f.h.run(.showMaterials(courseID: nil)) == .ok) }

        await f.act(.undoMaterialChange)
        #expect(f.materials.problem == nil && f.materials.undoDepth == 1, "\(String(describing: f.materials.problem))")
        #expect(try await f.database.excludedItems(rootID: f.rootID).map(\.remoteID) == ["remote"], "the later one first")
        await f.act(.undoMaterialChange)
        #expect(f.materials.problem == nil && f.materials.undoDepth == 0, "\(String(describing: f.materials.problem))")
        #expect(try await f.database.excludedItems(rootID: f.rootID).isEmpty)
        #expect(f.contents(Self.path) == nil, "it arrives with the next sync")
    }

    @Test func undoOfABinnedFileTracksTheOnePutBackByHand() async throws {
        let f = try await Fixture.make(opaqueBin: true)
        defer { f.remove() }
        await f.change(.trash)
        let binned = try FileManager.default.contentsOfDirectory(at: f.trash, includingPropertiesForKeys: nil)
        try FileManager.default.moveItem(at: binned[0], to: f.h.install.root.appendingPathComponent(Self.path))

        await f.act(.undoMaterialChange)
        #expect(f.materials.problem == nil && f.materials.undoDepth == 0, "\(String(describing: f.materials.problem))")
        #expect(f.contents(Self.path) == "original")
        #expect(try await f.database.excludedItems(rootID: f.rootID).isEmpty)
        #expect(try await f.database.baseline(rootID: f.rootID, remoteID: "remote") != nil)
    }

    @Test func undoOfABinnedFileThatIsTrackedAgainHasNothingToDo() async throws {
        let f = try await Fixture.make(opaqueBin: true)
        defer { f.remove() }
        await f.change(.trash)
        // As a sync that found it again would.
        let item = try #require(try await f.database.excludedItems(rootID: f.rootID).first)
        try f.write("original")
        try await f.database.restoreExcluded(rootID: f.rootID, item, at: item.relativePath, identity: item.identity)

        await f.act(.undoMaterialChange)
        #expect(f.materials.problem == nil && f.materials.undoDepth == 0, "\(String(describing: f.materials.problem))")
    }

    @Test func undoOfABinnedFileNeverTouchesAnotherOneInItsPlace() async throws {
        let f = try await Fixture.make(opaqueBin: true)
        defer { f.remove() }
        await f.change(.trash)
        try f.write("new work")

        await f.act(.undoMaterialChange)
        #expect(f.materials.problem == .local(.originTaken) && f.materials.undoDepth == 1, "\(String(describing: f.materials.problem))")
        #expect(f.contents(Self.path) == "new work")
        #expect(try await f.database.excludedItems(rootID: f.rootID).count == 1)
        // Once the place is free the same Undo works.
        try FileManager.default.removeItem(at: f.h.install.root.appendingPathComponent(Self.path))
        await f.act(.undoMaterialChange)
        #expect(f.materials.problem == nil && f.materials.undoDepth == 0, "\(String(describing: f.materials.problem))")
    }

    /// What cannot be undone says so, and takes only its own entry with it.
    @Test(arguments: [false, true])
    func anUndoThatTheBinCannotDoKeepsTheOlderOnes(ownFile: Bool) async throws {
        let f = try await Fixture.make(opaqueBin: true)
        defer { f.remove() }
        try await Self.addSynced("Other.pdf", "other", to: f)
        await f.change(.trash, id: "other")
        if ownFile {
            try f.write("mine", to: "Analisi I/zz.txt")
            await f.show(1)
            await f.change(.trash, id: "local:Analisi I/zz.txt")
        } else {
            try f.write("my annotations") // only the bin has them: downloading is no Undo
            await f.show(1)
            await f.change(.trash)
        }

        await f.act(.undoMaterialChange)
        #expect(f.materials.problem == .local(.undoUnavailable) && f.materials.undoDepth == 1, "\(String(describing: f.materials.problem))")
        await f.act(.undoMaterialChange)
        #expect(f.materials.problem == nil && f.materials.undoDepth == 0, "\(String(describing: f.materials.problem))")
        #expect(try await f.database.excludedItems(rootID: f.rootID).map(\.remoteID) == (ownFile ? [] : ["remote"]))
    }

    @Test func signingOutForgetsWhatCouldBeUndone() async throws {
        let f = try await Fixture.make(opaqueBin: true)
        defer { f.remove() }
        await f.change(.trash)
        #expect(await f.h.run(.signOut) == .ok)
        #expect(f.materials.undoDepth == 0 && f.materials.undo == nil)
        #expect(f.h.engine.submit(.undoMaterialChange) != .ok)
        #expect(try await f.database.excludedItems(rootID: f.rootID).count == 1)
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

    // MARK: Results that arrive late, over the real Core

    /// The disk has the new name and the engine does not know it yet: the folder or the account changes.
    @Test(arguments: [false, true]) func aCompletedRenameReachesNoOtherFolderOrAccount(changesAccount: Bool) async throws {
        nonisolated(unsafe) var held: HeldMaterialsStore!
        let f = try await Fixture.make(withAccess: true, wrap: { held = HeldMaterialsStore($0); return held })
        defer { f.remove() }
        let gate = PlainGate()
        held.holdNextAction(gate)
        #expect(await f.h.run(.changeMaterial(courseID: 1, id: "remote", .rename("New.pdf"))) == .ok)
        for await _ in held.held { break }
        #expect(f.contents("Analisi I/Slides/New.pdf") == "original")

        let other = FileManager.default.temporaryDirectory.appendingPathComponent("materials-root-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        if changesAccount {
            let owner = Int(try #require(await f.h.engine.validatedIdentity?.owner.userID))
            try await signIn(f.h, "OTHER", userID: owner + 1)
        } else {
            let epoch = f.h.snapshot.courses.rootEpoch
            #expect(f.h.engine.submit(.setRoot(other.path)) == .ok)
            await f.h.until { $0.courses.rootEpoch > epoch && $0.materials.loadingCourseID == nil && $0.materials.files[1] != nil }
        }
        gate.open()
        await f.h.engine.materialsRuntime.worker?.value
        #expect(f.materials.undoDepth == 0 && f.materials.undo == nil && f.materials.lastUndo == nil)
        #expect(f.materials.problem == nil && !f.materials.isBusy)
        #expect(!f.files.contains { $0.path == "Slides/New.pdf" }, "a listing of the old folder or account")
    }

    /// The page leaves, or its task is cancelled, after Core has renamed and before the engine has the answer.
    @Test(arguments: [false, true]) func aChangeCancelledAfterItWasCommittedKeepsItsUndo(byCommand: Bool) async throws {
        nonisolated(unsafe) var held: HeldMaterialsStore!
        let f = try await Fixture.make(wrap: { held = HeldMaterialsStore($0); return held })
        defer { f.remove() }
        let gate = PlainGate()
        held.holdNextAction(gate)
        #expect(await f.h.run(.changeMaterial(courseID: 1, id: "remote", .rename("New.pdf"))) == .ok)
        for await _ in held.held { break }
        #expect(f.h.engine.submit(byCommand ? .cancelMaterialChange : .showMaterials(courseID: nil)) == .ok)
        gate.open()
        await f.settled()
        #expect(f.materials.undoDepth == 1 && f.materials.problem == nil)
        await f.show(1)
        #expect(f.files.map(\.path) == ["Slides/New.pdf"])
        await f.act(.undoMaterialChange)
        #expect(f.contents(Self.path) == "original" && f.materials.undoDepth == 0)
    }

    @Test func cancellingAChangeThatWaitsForTheFolderChangesNothing() async throws {
        let f = try await Fixture.make()
        defer { f.remove() }
        #expect(f.h.engine.submit(.cancelMaterialChange) == .ok, "with nothing running it does nothing")
        let lease = try await f.gate.acquire(.syncing(UUID()))
        #expect(await f.h.run(.changeMaterial(courseID: 1, id: "remote", .rename("Never.pdf"))) == .ok)
        // `run` returns at any publish, the first cancel's included: wait for this command itself.
        let waits = f.h.snapshot.waitsCompleted
        #expect(f.h.engine.submit(.wait(until: .distantPast)) == .ok)
        await f.h.until { $0.waitsCompleted > waits }
        #expect(f.materials.isBusy)
        #expect(f.h.engine.submit(.cancelMaterialChange) == .ok)
        await f.h.until { !$0.materials.isBusy }
        await lease.release()
        #expect(f.materials.problem == nil && f.materials.undoDepth == 0)
        #expect(f.contents(Self.path) == "original" && f.contents("Analisi I/Slides/Never.pdf") == nil)
    }

    // MARK: Several courses at once

    @Test func aBatchPublishesEveryCourseAskedForAtOnce() async throws {
        let f = try await Fixture.make()
        defer { f.remove() }
        #expect(await f.h.run(.showMaterials(courseID: nil)) == .ok)
        try f.write("edited", to: Self.path)
        let revision = f.materials.batchRevision
        #expect(f.h.engine.submit(.listMaterials(courseIDs: [1, 2, 99])) == .ok)
        await f.h.until { $0.materials.batchRevision > revision }
        #expect(f.materials.batchRevision == revision + 1 && f.materials.listingCourseIDs == [])
        #expect(f.files.map(\.path) == ["Slides/Notes.pdf"] && f.files[0].bytes == 6)
        #expect(f.materials.files[2] == [])
        // A course the folder knows nothing about has no files; the caller chooses the courses.
        #expect(f.materials.files[99] == [])
    }

    /// Home's read started before the page's: what the page read since stays, and the batch does not count.
    @Test func aBatchNeverReplacesANewerListing() async throws {
        nonisolated(unsafe) var held: HeldMaterialsStore!
        let f = try await Fixture.make(wrap: { held = HeldMaterialsStore($0); return held })
        defer { f.remove() }
        let gate = PlainGate()
        held.holdNextListing(gate)
        let revision = f.materials.batchRevision
        #expect(f.h.engine.submit(.listMaterials(courseIDs: [1])) == .ok)
        for await _ in held.held { break }
        try f.write("a much longer edit made while Home was reading")
        await f.show(1)
        await f.h.until { $0.materials.files[1]?.first?.bytes != 8 }
        let newer = f.files
        gate.open()
        await f.h.engine.materialsRuntime.batch?.value
        await f.h.until { $0.materials.listingCourseIDs.isEmpty }
        #expect(f.files == newer && f.materials.batchRevision == revision)
    }

    /// A batch, or the page's own read, that ends after the folder or the account changed.
    @Test(arguments: [false, true], [false, true]) func aReadOfAnotherFolderOrAccountIsDropped(changesAccount: Bool, isBatch: Bool) async throws {
        nonisolated(unsafe) var held: HeldMaterialsStore!
        let f = try await Fixture.make(withAccess: true, wrap: { held = HeldMaterialsStore($0); return held })
        defer { f.remove() }
        #expect(await f.h.run(.showMaterials(courseID: nil)) == .ok)
        try f.write("edited since the page read it")
        let gate = PlainGate()
        held.holdNextListing(gate)
        let revision = f.materials.batchRevision
        #expect(f.h.engine.submit(isBatch ? .listMaterials(courseIDs: [1]) : .showMaterials(courseID: 1)) == .ok)
        for await _ in held.held { break }
        let reading = isBatch ? await f.h.engine.materialsRuntime.batch : await f.h.engine.materialsRuntime.read

        let other = FileManager.default.temporaryDirectory.appendingPathComponent("materials-root-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        if changesAccount {
            let owner = Int(try #require(await f.h.engine.validatedIdentity?.owner.userID))
            try await signIn(f.h, "OTHER", userID: owner + 1)
        } else {
            let epoch = f.h.snapshot.courses.rootEpoch
            #expect(f.h.engine.submit(.setRoot(other.path)) == .ok)
            await f.h.until { $0.courses.rootEpoch > epoch }
        }
        gate.open()
        await reading?.value
        await f.h.until { $0.materials.loadingCourseID == nil && $0.materials.listingCourseIDs.isEmpty }
        #expect(!f.files.contains { $0.bytes != 0 }, "a listing of the old folder or account")
        #expect(f.materials.batchRevision == revision)
    }

    private func signIn(_ h: RunHarness, _ token: String, userID: Int) async throws {
        h.install.fakes.validator.answer(token, .success(FakeAccountValidator.info(userID: userID)))
        h.install.api.answer(token, userID: userID, .success([remoteCourse(1, "Analisi")]))
        let epoch = h.snapshot.account.accountEpoch
        #expect(h.engine.submit(.completeLogin(callbackURL: callback(token), cookies: [])) == .ok)
        await h.until { $0.account.accountEpoch > epoch }
    }

    // MARK: Against the sync, over the real coordinator

    /// The run does not fail as busy while a page reads its files: it waits, then completes.
    @Test(arguments: [false, true]) func aSyncStartedDuringAListingWaitsAndCompletes(automatic: Bool) async throws {
        let gate = PlainGate()
        let (held, continuation) = AsyncStream.makeStream(of: Void.self)
        let real = try await RealRun.make(files: 2, materials: { core in
            var store = core
            store.whileListing = { continuation.yield(); await gate.wait() }
            return store
        })
        defer { real.remove() }
        let h = real.harness
        if automatic { await h.enableAutomaticSync() }
        #expect(await h.run(.showMaterials(courseID: 1)) == .ok)
        for await _ in held { break }
        if automatic { #expect(await h.tick() == .ok) } else { #expect(h.engine.submit(.startSync(.all)) == .ok) }
        await h.until { $0.sync.isActive }
        // The page's own read holds the folder under the one name a run waits for.
        let holding = await real.services.gate.currentOperation()
        if case .listingMaterials? = holding {} else { Issue.record("the listing holds \(String(describing: holding))") }
        #expect(real.upstream.downloadCount == 0 && h.snapshot.sync.recentRuns.isEmpty)
        gate.open()
        await h.untilRuns(1)
        let end = try #require(h.snapshot.sync.recentRuns.first)
        #expect(end.trigger == (automatic ? .automatic : .manual) && end.outcome == .completed(conflicts: 0, failures: 0))
        #expect(real.upstream.downloadCount == 2)
    }

    /// Moodle changes a file the student had moved to the Trash: the sync says so, and the page on screen shows it.
    @Test func aSyncBringsTheExcludedNoticeAndReadsThePageAgain() async throws {
        let real = try await RealRun.make(files: 1)
        defer { real.remove() }
        let h = real.harness
        await h.runToEnd(ends: 1)
        #expect(await h.run(.showMaterials(courseID: 1)) == .ok)
        await h.until { $0.materials.files[1]?.count == 1 }
        let id = try #require(h.snapshot.materials.files[1]?.first?.id)
        #expect(await h.run(.changeMaterial(courseID: 1, id: id, .trash)) == .ok)
        await h.until { !$0.materials.isBusy && $0.materials.loadingCourseID == nil }
        #expect(h.snapshot.materials.files[1]?.first?.updatedOnMoodle == false)

        real.upstream.set(0, RunUpstream.text(0, size: 8, version: 2))
        await h.runToEnd(ends: 2)
        await h.until { $0.materials.loadingCourseID == nil && $0.materials.files[1]?.first?.updatedOnMoodle == true }
        #expect(h.snapshot.sync.excludedUpdates.map(\.remoteID) == [id])
        #expect(h.snapshot.materials.files[1]?.first?.remoteUpdatedAt != nil)
        #expect(real.contents(0) == nil, "an excluded file is never downloaded again")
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
                expected.layouts = [1: .webeep]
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

    func listing(courseID: Int64, rootID: UUID, rootPath: String) async throws -> MaterialsListing {
        try lock.withLock {
            reads += 1
            if listingFails { throw Injected() }
            return MaterialsListing(files: files, layout: .webeep)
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

/// The real Core, held once after its work is done and before the engine has the answer.
final class HeldMaterialsStore: MaterialsStore, @unchecked Sendable {
    private let core: any MaterialsStore
    private let lock = NSLock()
    private var listingGate: PlainGate?
    private var actionGate: PlainGate?
    private let heldStream = AsyncStream.makeStream(of: Void.self)

    init(_ core: any MaterialsStore) { self.core = core }

    /// Yields once per call held.
    var held: AsyncStream<Void> { heldStream.stream }
    func holdNextListing(_ gate: PlainGate) { lock.withLock { listingGate = gate } }
    func holdNextAction(_ gate: PlainGate) { lock.withLock { actionGate = gate } }

    func listing(courseID: Int64, rootID: UUID, rootPath: String) async throws -> MaterialsListing {
        let listing = try await core.listing(courseID: courseID, rootID: rootID, rootPath: rootPath)
        await hold(lock.withLock { defer { listingGate = nil }; return listingGate })
        return listing
    }

    func perform(_ action: MaterialsAction, rootID: UUID, rootPath: String) async throws -> MaterialsUndo? {
        let undo = try await core.perform(action, rootID: rootID, rootPath: rootPath)
        await hold(lock.withLock { defer { actionGate = nil }; return actionGate })
        return undo
    }

    private func hold(_ gate: PlainGate?) async {
        guard let gate else { return }
        heldStream.continuation.yield()
        await gate.wait()
    }
}
