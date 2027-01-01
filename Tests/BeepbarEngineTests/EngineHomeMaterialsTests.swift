import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Home on screen reads the files of the enabled courses (the Mac's `refreshHomeCourseMaterials`), so its new and
/// recent files have full paths and no old listing hides one.
@Suite(.timeLimit(.minutes(1)))
struct EngineHomeMaterialsTests {
    // MARK: What Home shows

    /// #918: system flags and dot names suppress only the student's own files, not synced materials.
    @Test func recentFilesOmitHiddenPersonalFiles() {
        var hidden = Fx.material("system", "desktop.ini", .personal)
        hidden.isHiddenLocal = true
        let snapshot = Fx.snapshot {
            $0.materials.files[101] = [
                hidden, Fx.material("dot", ".notes", .personal), Fx.material("nested", "Slides/.cache/item", .personal),
                Fx.material("local", "notes.txt", .personal), Fx.material("synced", ".handout.pdf", .synced),
            ]
        }
        let recent = PresentationInputs.recentFiles(snapshot)[101] ?? []
        #expect(Set(recent.map(\.id)) == ["local", "synced"])
    }

    @Test func aFileAddedAfterThePageWasLeftIsNew() async throws {
        let (h, store) = try await make()
        defer { h.remove() }
        store.files[1] = [Self.file("old")]
        await h.run(.showMaterials(courseID: 1))
        await h.until { $0.materials.files[1] != nil }
        await h.run(.showMaterials(courseID: nil))
        Self.syncAdds("x", to: h)
        store.files[1] = [Self.file("old"), Self.file("x")]
        await h.runToEnd(ends: 1)
        #expect(h.snapshot.materials.files.isEmpty, "a listing of before the run says nothing of what it brought")
        #expect(try Self.home(h)["newFilesTotal"] as? Int == 1)

        await h.run(.showHome(true))
        await h.until { $0.materials.files[1] != nil }
        #expect(try Self.home(h)["newFilesTotal"] as? Int == 1)
        #expect(try Self.paths(h, "fileRows") == ["Slide/x.pdf"])
    }

    @Test func coursesNobodyOpenedHaveFullPathsAndRecentFiles() async throws {
        let (h, store) = try await make(bothEnabled: true)
        defer { h.remove() }
        store.files = [1: [Self.file("x"), Self.file("old")], 2: [Self.file("other")]]
        Self.syncAdds("x", to: h)
        await h.runToEnd(ends: 1)
        #expect(store.log.isEmpty, "read with Home not on screen")
        await h.run(.showHome(true))
        await h.until { $0.materials.files.count == 2 }
        #expect(store.log == [1, 2])
        #expect(try Self.paths(h, "fileRows") == ["Slide/x.pdf"])
        #expect(Set(try Self.paths(h, "otherFileRows")) == ["Slide/old.pdf", "Slide/other.pdf"])
    }

    @Test func aFileExcludedBeforeTheRestartIsNotNew() async throws {
        let saved = Self.summary(adding: "x")
        let (h, store) = try await make { install in
            EngineSettings.setLastSuccessfulSummary(try JSONEncoder().encode(saved), in: install.fakes.settings, root: install.rootID)
            EngineSettings.setLastSuccessfulReconciliation(saved.completedAt, in: install.fakes.settings, root: install.rootID)
        }
        defer { h.remove() }
        store.files[1] = [Self.file("x", .excluded)]
        // The saved result is decoded off the engine: the launch does not wait for it.
        await h.until { $0.sync.summary != nil }
        #expect(try Self.home(h)["newFilesTotal"] as? Int == 1)
        await h.run(.showHome(true))
        await h.until { $0.materials.files[1] != nil }
        #expect(try Self.home(h)["newFilesTotal"] as? Int == 0)
    }

    /// The one example the engine and the Mac are both held to (#918; the Mac's half is
    /// `homeFilesFollowTheEnginesExample` in `HomeModelTests`): two courses, seven files, one waiting
    /// for a choice and one hidden file of the student's. Same files, order and limits. Meant
    /// difference: for a course not listed yet the engine shows the files the last sync updated, the
    /// Mac none until the listing arrives.
    @Test func homeFilesFollowTheMacsExample() throws {
        func file(_ id: String, _ hours: Double, _ state: MaterialState = .synced, hidden: Bool = false) throws -> MaterialInput {
            var file = Fx.material(id, "Slide/\(id).pdf", state, ageHours: hours)
            file.rootPath = try RelativePath("Course/Slide/\(id).pdf")
            file.isHiddenLocal = hidden
            return file
        }
        func added(_ course: Int64, _ id: String) -> CourseSyncCount {
            CourseSyncCount(courseID: course, courseFolder: "Course", added: 1, updated: 0, items: [SyncedItem(id: id, name: "\(id).pdf", kind: .added)])
        }
        let summary = SyncCompletionSummary(completedAt: Fx.ago(2), added: 2, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 1, failures: 0,
                                            perCourse: [added(101, "a"), added(102, "e")])
        let first = [try file("a", 40), try file("b", 10), try file("c", 1), try file("d", 0.5, .personal, hidden: true)]
        let second = [try file("e", 50), try file("f", 20), try file("g", 30)]
        let snapshot = Fx.snapshot(phase: .conflicts(1, summary)) {
            $0.materials.files = [101: first, 102: second]
            $0.choices.items = [PendingChoice(id: "c1", kind: .conflict, courseID: 101, path: "Course/Slide/c.pdf", detectedAt: Fx.ago(1), options: [])]
        }
        let json = try #require(ReadModelCache().read(.home, snapshot: snapshot))
        let home = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        func paths(_ key: String) throws -> [String] {
            try #require(home[key] as? [[String: Any]]).compactMap { ($0["file"] as? [String: Any])?["path"] as? String }
        }
        #expect(try paths("fileRows") == ["Slide/a.pdf", "Slide/e.pdf"])
        #expect(try paths("otherFileRows") == ["Slide/b.pdf", "Slide/f.pdf", "Slide/g.pdf"])
        #expect(home["newFilesTotal"] as? Int == 2)
        let news = try #require(ReadModelCache().read(.news, snapshot: snapshot))
        let items = try #require((try JSONSerialization.jsonObject(with: Data(news.utf8)) as? [String: Any])?["items"] as? [[String: Any]])
        #expect(items.compactMap { $0["title"] as? String } == ["a.pdf", "e.pdf"])
    }

    // MARK: When it reads

    @Test func onePublishAtTheEndAndASecondAppearanceReadsNothing() async throws {
        let (h, store) = try await make(bothEnabled: true)
        defer { h.remove() }
        let gate = store.hold(2)
        await h.run(.showHome(true))
        await store.waitForHeld()
        #expect(h.snapshot.materials.files.isEmpty, "half a read was published")
        gate.open()
        await h.until { !$0.materials.files.isEmpty }
        #expect(h.snapshot.materials.files.count == 2)
        for visible in [true, false, true] { await h.run(.showHome(visible)) }
        #expect(store.log == [1, 2])
        #expect(await h.engine.homeMaterials.task == nil, "something runs at rest")
    }

    @Test func leavingHomeCancelsTheReadAndTheNextAppearanceReadsAgain() async throws {
        let (h, store) = try await make(bothEnabled: true)
        defer { h.remove() }
        let gate = store.hold(1)
        await h.run(.showHome(true))
        await store.waitForHeld()
        let task = await h.engine.homeMaterials.task
        await h.run(.showHome(false))
        #expect(task?.isCancelled == true)
        gate.open()
        await task?.value
        #expect(store.log == [1] && h.snapshot.materials.files.isEmpty)
        await h.run(.showHome(true))
        await h.until { $0.materials.files.count == 2 }
        #expect(store.log == [1, 1, 2])
    }

    @Test func aFailedReadPublishesNothingAndWaitsForTheNextAppearance() async throws {
        let (h, store) = try await make(bothEnabled: true)
        defer { h.remove() }
        store.failing = [2]
        await h.run(.showHome(true))
        await h.engine.homeMaterials.task?.value
        #expect(store.log == [1, 2] && h.snapshot.materials.files.isEmpty && h.snapshot.materials.problem == nil)
        await h.run(.setLanguage("en"))
        #expect(await h.engine.homeMaterials.task == nil, "a failed read was tried again by itself")
        store.failing = []
        await h.run(.showHome(true))
        await h.until { $0.materials.files.count == 2 }
        #expect(store.log == [1, 2, 1, 2])
    }

    @Test func aRunAndANewCourseAreReadOnlyWhileHomeIsVisible() async throws {
        let (h, store) = try await make()
        defer { h.remove() }
        await h.run(.showHome(true))
        await h.until { $0.materials.files[1] != nil }
        await h.runToEnd(ends: 1)
        await h.until { $0.materials.files[1] != nil }
        #expect(store.log == [1, 1])
        await h.run(.setCourseEnabled(id: 2, enabled: true))
        await h.until { $0.materials.files[2] != nil }
        #expect(store.log == [1, 1, 2], "the listing of 1 is still good")

        await h.run(.showHome(false))
        await h.runToEnd(ends: 2)
        #expect(await h.engine.homeMaterials.task == nil)
        #expect(store.log == [1, 1, 2] && h.snapshot.materials.files.isEmpty)
    }

    /// The Mac: it reads Home by itself and asks again for any listing that disappears, so a run and a choice of
    /// an unknown course leave them (#744). The other hosts drop them: `aFileAddedAfterThePageWasLeftIsNew`.
    @Test func aHostThatReadsHomeItselfKeepsItsListings() async throws {
        let store = HomeStore()
        let h = try await RunHarness.make(bothEnabled: true, materials: { _ in store }, dropsListingsAfterRun: false)
        defer { h.remove() }
        await h.run(.listMaterials(courseIDs: [1, 2]))
        await h.until { $0.materials.files.count == 2 }
        await h.runToEnd(ends: 1)
        #expect(h.snapshot.materials.files.keys.sorted() == [1, 2])
        #expect(store.log == [1, 2])
    }

    // MARK: What overtakes it

    @Test func aSignOutDuringTheReadDropsIt() async throws {
        let (h, store) = try await make()
        defer { h.remove() }
        let gate = store.hold(1)
        await h.run(.showHome(true))
        await store.waitForHeld()
        let task = await h.engine.homeMaterials.task
        await h.run(.signOut)
        gate.open()
        await task?.value
        #expect(h.snapshot.account.state == .notConnected && h.snapshot.materials == MaterialsSnapshot())
        #expect(await h.engine.homeMaterials.reading == nil)
        #expect(task?.isCancelled == true && store.log == [1])
    }

    /// The listing was taken before the action, so it must not be shown after it.
    @Test func anActionDuringTheReadIsReadAfterIt() async throws {
        let (h, store) = try await make(bothEnabled: true)
        defer { h.remove() }
        store.files[1] = [Self.file("a")]
        await h.run(.showMaterials(courseID: 1))
        await h.until { $0.materials.files[1] != nil }
        await h.run(.showMaterials(courseID: nil))
        let gate = store.hold(2)
        await h.run(.showHome(true))
        await store.waitForHeld()
        let acting = PlainGate()
        store.holdAction(acting)
        await h.run(.changeMaterial(courseID: 1, id: "a", .rename("b.pdf")))
        store.files[1] = [Self.file("b")]
        gate.open()
        acting.open()
        await h.until { $0.materials.files.count == 2 && !$0.materials.isBusy }
        #expect(h.snapshot.materials.files[1]?.map(\.id) == ["b"])
        #expect(store.log == [1, 2, 1, 2])
    }

    /// The choice may have added, moved or replaced a file. The other course's listing stays.
    @Test(arguments: [true, false]) func aResolvedChoiceIsReadAgain(visible: Bool) async throws {
        let (h, store) = try await make(bothEnabled: true)
        defer { h.remove() }
        h.runner.setChoices([EngineChoicesTests.conflict(EngineChoicesTests.conflictA)])
        await h.runToEnd(ends: 1)
        await h.run(.showHome(true))
        await h.until { $0.materials.files.count == 2 }
        if !visible { await h.run(.showHome(false)) }
        store.files[1] = [Self.file("resolved")]
        await h.run(.resolveChoice(choiceID: PendingChoice.conflictID(EngineChoicesTests.conflictA), option: 0))
        await h.until { $0.choices.items.isEmpty && $0.choices.resolvingID == nil }
        if !visible {
            #expect(h.snapshot.materials.files.keys.sorted() == [2] && store.log == [1, 2])
            await h.run(.showHome(true))
        }
        await h.until { $0.materials.files[1]?.map(\.id) == ["resolved"] }
        #expect(store.log == [1, 2, 1])
    }

    @Test func aMovedModuleIsReadAgain() async throws {
        let store = HomeStore()
        let h = try await RunHarness.make(bothEnabled: true, materials: { _ in store }, folders: { _ in FakeCourseFolders() })
        defer { h.remove() }
        await h.run(.showHome(true))
        await h.until { $0.materials.files.count == 2 }
        await h.run(.openModuleFolders(courseID: 1))
        await h.until { $0.moduleFolders?.isLoading == false }
        store.files[1] = [Self.file("moved")]
        #expect(await h.run(.deleteModuleRule(moduleID: 90)) == .ok)
        await h.until { $0.materials.files[1]?.map(\.id) == ["moved"] }
        #expect(store.log == [1, 2, 1])
    }

    @Test func aPageOpenedDuringTheReadIsReadFirstAndKeepsItsListing() async throws {
        let (h, store) = try await make(bothEnabled: true)
        defer { h.remove() }
        store.files[1] = [Self.file("before")]
        let gate = store.hold(2)
        await h.run(.showHome(true))
        await store.waitForHeld()
        store.files[1] = [Self.file("after")]
        await h.run(.showMaterials(courseID: 1))
        await h.until { $0.materials.files[1] != nil }
        #expect(h.snapshot.materials.files[2] == nil, "the page waited for Home")
        gate.open()
        await h.until { $0.materials.files.count == 2 }
        #expect(h.snapshot.materials.files[1]?.map(\.id) == ["after"])
    }

    @Test func aSyncCancelsTheReadAndHomeIsReadAtItsEnd() async throws {
        let (h, store) = try await make()
        defer { h.remove() }
        let gate = store.hold(1)
        await h.run(.showHome(true))
        await store.waitForHeld()
        let task = await h.engine.homeMaterials.task
        let run = RunGate()
        h.runner.script { _, _ in try await run.wait(); return FakeSyncRunner.progress() }
        await h.run(.startSync(.all))
        await h.waitForRunnerToStart()
        #expect(task?.isCancelled == true)
        gate.open()
        await task?.value
        #expect(h.snapshot.sync.isActive && h.snapshot.materials.files.isEmpty && store.log == [1])
        run.open()
        await h.until { $0.materials.files[1] != nil }
        #expect(store.log == [1, 1])
    }

    @Test func shutdownWaitsForTheCancelledRead() async throws {
        let (h, store) = try await make(bothEnabled: true)
        defer { h.remove() }
        let gate = store.hold(1)
        await h.run(.showHome(true))
        await store.waitForHeld()
        let task = await h.engine.homeMaterials.task
        #expect(h.engine.submit(.shutdown) == .ok)
        await store.waitForCancel()
        // The engine answers only once the shutdown command suspends. Nothing after the read suspends it here, so
        // without the wait it would have ended already.
        _ = await h.engine.state.generation
        #expect(!h.snapshot.isShutDown, "shutdown did not wait for the read")
        gate.open()
        await h.until(\.isShutDown)
        #expect(task?.isCancelled == true && store.log == [1] && h.snapshot.materials.files.isEmpty)
    }

    /// Moodle changed the name of a course: its folder follows during the refresh of the list.
    @Test func aCourseRenamedByMoodleIsReadAgain() async throws {
        let (h, store) = try await make(bothEnabled: true)
        defer { h.remove() }
        await h.run(.showHome(true))
        await h.until { $0.materials.files.count == 2 }
        store.files[2] = [Self.file("moved")]
        Self.renameSecondCourse(h)
        await h.run(.refreshCourses)
        await h.until { $0.materials.files[2]?.map(\.id) == ["moved"] }
        #expect(store.log == [1, 2, 2])
    }

    /// The rename needs the folder that Home reads course after course.
    @Test func aCourseBeingRenamedStopsTheRead() async throws {
        let (h, store) = try await make(bothEnabled: true)
        defer { h.remove() }
        let gate = store.hold(1)
        await h.run(.showHome(true))
        await store.waitForHeld()
        let task = await h.engine.homeMaterials.task
        let rename = PlainGate()
        h.install.scopes.holdNextRename(rename)
        Self.renameSecondCourse(h)
        await h.run(.refreshCourses)
        for await event in h.install.scopes.started where event == "rename" { break }
        #expect(task?.isCancelled == true)
        gate.open()
        await task?.value
        await h.run(.showHome(true))
        #expect(store.log == [1], "Home went on reading during the rename")
        rename.open()
        await h.until { $0.materials.files.count == 2 }
        #expect(store.log == [1, 1, 2])
    }

    // MARK: Fixtures

    private static func renameSecondCourse(_ h: RunHarness) {
        h.install.api.answer(RunHarness.token, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica Due")]))
    }

    private func make(bothEnabled: Bool = false, prepare: ((EngineCoursesTests.Install) async throws -> Void)? = nil) async throws -> (RunHarness, HomeStore) {
        let store = HomeStore()
        return (try await RunHarness.make(bothEnabled: bothEnabled, prepare: prepare, materials: { _ in store }), store)
    }

    private static func file(_ id: String, _ state: MaterialState = .synced) -> MaterialInput {
        MaterialInput(id: id, path: "Slide/\(id).pdf", modified: Date(timeIntervalSince1970: 1_000), bytes: 3, state: state,
                      rootPath: try? RelativePath("Analisi I/Slide/\(id).pdf"))
    }

    private static func count(adding id: String) -> CourseSyncCount {
        CourseSyncCount(courseID: 1, courseFolder: "Analisi I", added: 1, updated: 0, items: [SyncedItem(id: id, name: "\(id).pdf", kind: .added)])
    }

    private static func summary(adding id: String) -> SyncCompletionSummary {
        SyncCompletionSummary(completedAt: Fx.ago(2), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [count(adding: id)])
    }

    private static func syncAdds(_ id: String, to h: RunHarness) {
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 1, perCourse: [count(adding: id)]) }
    }

    private static func home(_ h: RunHarness) throws -> [String: Any] {
        let json = try #require(ReadModelCache().read(.home, snapshot: h.snapshot))
        return try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private static func paths(_ h: RunHarness, _ key: String) throws -> [String] {
        try #require(home(h)[key] as? [[String: Any]]).compactMap { ($0["file"] as? [String: Any])?["path"] as? String }
    }
}

/// Files per course, a log of the listings, and one listing or action held shut.
private final class HomeStore: MaterialsStore, @unchecked Sendable {
    struct Injected: Error {}
    private let lock = NSLock()
    private var _files: [Int64: [MaterialInput]] = [:]
    private var _failing: Set<Int64> = []
    private var _log: [Int64] = []
    private var held: [Int64: PlainGate] = [:]
    private var action: PlainGate?
    private let heldStream = AsyncStream.makeStream(of: Void.self)
    private let cancelStream = AsyncStream.makeStream(of: Void.self)

    var files: [Int64: [MaterialInput]] { get { lock.withLock { _files } } set { lock.withLock { _files = newValue } } }
    var failing: Set<Int64> { get { lock.withLock { _failing } } set { lock.withLock { _failing = newValue } } }
    var log: [Int64] { lock.withLock { _log } }

    /// The next listing of `id` waits, cancelled or not.
    func hold(_ id: Int64) -> PlainGate {
        let gate = PlainGate()
        lock.withLock { held[id] = gate }
        return gate
    }
    func holdAction(_ gate: PlainGate) { lock.withLock { action = gate } }
    func waitForHeld() async { for await _ in heldStream.stream { return } }
    /// Returns once a held listing was cancelled.
    func waitForCancel() async { for await _ in cancelStream.stream { return } }

    func listing(courseID: Int64, rootID: UUID, rootPath: String) async throws -> MaterialsListing {
        let (files, fails, gate) = lock.withLock { () -> ([MaterialInput], Bool, PlainGate?) in
            _log.append(courseID)
            return (_files[courseID] ?? [], _failing.contains(courseID), held.removeValue(forKey: courseID))
        }
        if let gate {
            heldStream.continuation.yield()
            await withTaskCancellationHandler { await gate.wait() } onCancel: { cancelStream.continuation.yield() }
        }
        if fails { throw Injected() }
        return MaterialsListing(files: files, layout: .webeep)
    }

    func perform(_ action: MaterialsAction, rootID: UUID, rootPath: String) async throws -> MaterialsUndo? {
        await lock.withLock { self.action }?.wait()
        return nil
    }
}
