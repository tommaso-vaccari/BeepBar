import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

import BeepbarHeadlessSwift

/// The files of a course and the list's visibility through the C functions (#658).
@Suite(.timeLimit(.minutes(1)))
struct EngineShimFilesTests {
    private let ok = EngineStatus.ok.rawValue
    private let invalid = EngineStatus.invalidArgument.rawValue
    private let state = EngineStatus.state.rawValue
    private let notFound = EngineStatus.notFound.rawValue

    private static let row = MaterialInput(id: "remote", path: "Slides/Notes.pdf", modified: Date(timeIntervalSince1970: 0), bytes: 3,
                                           rootPath: try! RelativePath("Analisi/Slides/Notes.pdf"))
    private static let excluded = MaterialInput(id: "gone", path: "Old.pdf", modified: Date(timeIntervalSince1970: 0), bytes: 0, state: .excluded)

    /// Signed in, with a folder and course 1's page open over a scripted store.
    private func open(files: [MaterialInput] = [row, excluded]) async throws -> (ShimHarness, UnsafeMutableRawPointer, EventRecorder, FakeMaterialsStore) {
        let harness = ShimHarness(token: "fake")
        let store = FakeMaterialsStore(files: files, undo: EngineMaterialsTests.renamed)
        harness.materials = store
        harness.api.answer("fake", .success([remoteCourse(1, "Analisi")]))
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        try #require(beepbarRootSet(engine, shimRoot) == ok)
        try await harness.until(engine, events, .settings) { $0["rootPath"] as? String == shimRoot }
        try #require(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { $0["freshness"] as? String == "current" }
        try #require(beepbarCourseShowFiles(engine, 1) == ok)
        try await harness.until(engine, events, .course, arg: 1) { status($0)?["isLoaded"] as? Bool == true }
        return (harness, engine, events, store)
    }

    private func status(_ document: [String: Any]) -> [String: Any]? { document["materials"] as? [String: Any] }

    /// Returns once the action numbered `actions` has ended and the open page was read again. The count is
    /// sampled before the document: a document read earlier than the count could still be from before the action.
    private func settled(_ harness: ShimHarness, _ engine: UnsafeMutableRawPointer, _ events: EventRecorder, actions: Int, in store: FakeMaterialsStore) async throws {
        while true {
            let listings = store.listings
            let document = try #require(harness.read(engine, .course, arg: 1))
            if listings == actions + 1, status(document)?["isBusy"] as? Bool == false, status(document)?["isLoading"] as? Bool == false { return }
            if store.listings == listings { await events.waitForGeneration(UInt64(try #require(document["generation"] as? Int)) + 1) }
            try Task.checkCancellation()
        }
    }

    @Test func thePageListsItsFiles() async throws {
        let (harness, engine, events, store) = try await open()
        let files = try #require(harness.read(engine, .course, arg: 1)?["files"] as? [[String: Any]])
        #expect(files.map { $0["id"] as? String } == ["remote", "gone"])
        #expect(store.listings == 1)

        // The page is left: an action's end reads nothing again.
        try #require(beepbarCourseShowFiles(engine, 0) == ok)
        try #require(beepbarFileTrash(engine, 1, "remote") == ok)
        try await harness.until(engine, events, .course, arg: 1) { status($0)?["undo"] is [String: Any] && status($0)?["isBusy"] as? Bool == false }
        #expect(store.listings == 1)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func homeOnScreenReadsTheSyncedCourses() async throws {
        let (harness, engine, events, store) = try await open()
        try #require(beepbarCourseShowFiles(engine, 0) == ok)
        harness.api.answer("fake", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        try #require(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { ($0["courses"] as? [Any])?.count == 2 }
        try #require(beepbarCourseSetEnabled(engine, 2, 1) == ok)
        try await harness.until(engine, events, .courses) { ($0["courses"] as? [[String: Any]])?.contains { $0["isEnabled"] as? Bool == true } == true }
        #expect(store.listings == 1)
        #expect(beepbarHomeShow(engine, 1) == ok)
        try await harness.until(engine, events, .course, arg: 2) { status($0)?["isLoaded"] as? Bool == true }
        #expect(store.listings == 2 && beepbarHomeShow(engine, 0) == ok)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func aCourseTakesTheChosenColourAndGivesItBack() async throws {
        let (harness, engine, events, _) = try await open()
        func hue(_ document: [String: Any]?) -> Int? { (document?["courses"] as? [[String: Any]])?.first?["hueIndex"] as? Int }
        let automatic = try #require(hue(harness.read(engine, .courses)))
        let chosen: Int32 = automatic == 9 ? 0 : 9
        try #require(beepbarCourseSetEnabled(engine, 1, 1) == ok)
        try await harness.until(engine, events, .courses) { ($0["courses"] as? [[String: Any]])?.first?["isEnabled"] as? Bool == true }

        #expect(beepbarCourseSetColor(engine, 1, -1) == invalid)
        #expect(beepbarCourseSetColor(engine, 1, 10) == invalid)
        #expect(beepbarCourseSetColor(engine, 2, chosen) == notFound)
        #expect(beepbarCourseSetColor(nil, 1, chosen) == invalid)
        #expect(beepbarCourseResetColors(nil) == invalid)

        #expect(beepbarCourseSetColor(engine, 1, chosen) == ok)
        try await harness.until(engine, events, .courses) { hue($0) == Int(chosen) }
        #expect(beepbarCourseResetColors(engine) == ok)
        try await harness.until(engine, events, .courses) { hue($0) == automatic }
        await harness.destroyAndWaitForRelease(engine)
    }

    /// The list includes the student's own files, so a course can have thousands: its page must stay readable.
    @Test func aCourseWithThousandsOfFilesIsReadable() async throws {
        let files = (0..<6_000).map { MaterialInput(id: "local:Analisi/Esercizi/\($0).pdf", path: "Esercizi/\($0).pdf", modified: Date(timeIntervalSince1970: 0), bytes: 1, state: .personal) }
        let (harness, engine, _, _) = try await open(files: files)
        #expect((harness.read(engine, .course, arg: 1)?["files"] as? [Any])?.count == files.count)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func eachCommandReachesTheStoreAndUndoTakesItBack() async throws {
        let (harness, engine, events, store) = try await open()

        try #require(beepbarFileRename(engine, 1, "remote", "Appunti è.txt", 1) == ok)
        try await settled(harness, engine, events, actions: 1, in: store)
        try #require(beepbarFileMove(engine, 1, "remote", "") == ok)
        try await settled(harness, engine, events, actions: 2, in: store)
        try #require(beepbarFileMove(engine, 1, "remote", "Esami/2026") == ok)
        try await settled(harness, engine, events, actions: 3, in: store)
        try #require(beepbarFileTrash(engine, 1, "remote") == ok)
        try await settled(harness, engine, events, actions: 4, in: store)
        try #require(beepbarFileDownloadAgain(engine, 1, "gone") == ok)
        try await settled(harness, engine, events, actions: 5, in: store)
        let page = try #require(harness.read(engine, .course, arg: 1))
        let undo = try #require(status(page)?["undo"] as? [String: Any])
        #expect(undo["depth"] as? Int == 4)
        try #require(beepbarFileUndo(engine) == ok)
        try await settled(harness, engine, events, actions: 6, in: store)

        #expect(store.performed == [
            .rename(Self.row, "Appunti è.txt", extensionConfirmed: true), .move(Self.row, try RelativePath("Analisi")),
            .move(Self.row, try RelativePath("Analisi/Esami/2026")), .trash(Self.row), .downloadAgain("gone"),
            .undo(EngineMaterialsTests.renamed),
        ])
        await harness.destroyAndWaitForRelease(engine)
    }

    /// The host asks the student, then sends the same name confirmed.
    @Test func anUnconfirmedExtensionIsReportedInTheModel() async throws {
        let (harness, engine, events, store) = try await open()
        store.failActions(with: MaterialsFailure.extensionConfirmation)
        try #require(beepbarFileRename(engine, 1, "remote", "Notes.txt", 0) == ok)
        try await harness.until(engine, events, .course, arg: 1) { (status($0)?["problem"] as? [String: Any])?["kind"] as? String == "confirmExtension" }
        #expect(store.performed == [.rename(Self.row, "Notes.txt", extensionConfirmed: false)])
        await harness.destroyAndWaitForRelease(engine)
    }

    /// #978: the line stays on the page until the next sync of the course ends, also once it was acknowledged.
    @Test func anUpdateOfAnExcludedFileIsAcknowledgedOnceAndStaysOnThePage() async throws {
        let (harness, engine, events, _) = try await open()
        let update = ExcludedUpdate(remoteID: "gone", courseID: 1, fileName: "Old.pdf", revision: "v2")
        harness.runner.script { _, _ in FakeSyncRunner.progress(excluded: [update]) }
        try #require(beepbarCourseSetEnabled(engine, 1, 1) == ok)
        try await harness.until(engine, events, .settings) { ($0["enabledCourseIds"] as? [Int]) == [1] }
        var ended = harness.runsEnded.stream.makeAsyncIterator()
        try #require(beepbarEngineSyncStart(engine, 0, 0) == ok)
        _ = await ended.next()
        func isPending(_ document: [String: Any]?) -> [Bool]? {
            (document.flatMap(status)?["excludedUpdates"] as? [[String: Any]])?.compactMap { $0["isPending"] as? Bool }
        }
        try await harness.until(engine, events, .course, arg: 1) { isPending($0) == [true] }

        #expect(beepbarFileExcludedUpdateShown(engine, "gone", "v1") == ok, "an older revision has no effect")
        #expect(beepbarFileExcludedUpdateShown(engine, "gone", "v2") == ok)
        try await harness.until(engine, events, .course, arg: 1) { isPending($0) == [false] }
        #expect(harness.runner.acknowledged == [[update]])
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func invalidInput() async throws {
        let (harness, engine, _, store) = try await open()

        #expect(beepbarCourseShowFiles(nil, 1) == invalid)
        #expect(beepbarFileRename(nil, 1, "remote", "a.pdf", 0) == invalid)
        #expect(beepbarFileMove(nil, 1, "remote", "") == invalid)
        #expect(beepbarFileTrash(nil, 1, "remote") == invalid)
        #expect(beepbarFileDownloadAgain(nil, 1, "gone") == invalid)
        #expect(beepbarFileUndo(nil) == invalid)
        #expect(beepbarFileExcludedUpdateShown(nil, "gone", "v1") == invalid)
        #expect(beepbarCourseSetListVisible(nil, 1) == invalid)
        #expect(beepbarHomeShow(nil, 1) == invalid)

        #expect(beepbarCourseShowFiles(engine, -1) == invalid)
        #expect(beepbarFileRename(engine, 1, nil, "a.pdf", 0) == invalid)
        #expect(beepbarFileRename(engine, 1, "remote", nil, 0) == invalid)
        #expect(beepbarFileRename(engine, 1, "remote", "a.pdf", 2) == invalid)
        #expect(beepbarFileMove(engine, 1, nil, "") == invalid)
        #expect(beepbarFileMove(engine, 1, "remote", nil) == invalid)
        #expect(beepbarFileMove(engine, 1, "remote", "../Fisica") == invalid)
        #expect(beepbarFileTrash(engine, 1, nil) == invalid)
        #expect(beepbarFileDownloadAgain(engine, 1, nil) == invalid)
        #expect(beepbarFileExcludedUpdateShown(engine, nil, "v1") == invalid)
        #expect(beepbarFileExcludedUpdateShown(engine, "gone", nil) == invalid)
        for value: Int32 in [-1, 2] { #expect(beepbarCourseSetListVisible(engine, value) == invalid && beepbarHomeShow(engine, value) == invalid) }

        #expect(beepbarCourseShowFiles(engine, 99) == notFound)
        #expect(beepbarFileTrash(engine, 1, "nope") == notFound)
        #expect(beepbarFileTrash(engine, 2, "remote") == notFound)
        #expect(beepbarFileDownloadAgain(engine, 1, "remote") == state, "only an excluded file can be asked for again")
        #expect(beepbarFileUndo(engine) == state, "nothing to undo")
        #expect(store.performed.isEmpty)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// A visible list is read by itself: the host asks for nothing.
    @Test func aVisibleListIsRefreshed() async throws {
        let harness = ShimHarness(token: "fake")
        harness.api.answer("fake", .success([remoteCourse(1, "Analisi")]))
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        try #require(beepbarCourseSetListVisible(engine, 1) == ok)
        try await harness.until(engine, events, .courses) { $0["freshness"] as? String == "current" }
        #expect(beepbarCourseSetListVisible(engine, 0) == ok)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func afterShutdownEveryCommandIsRefused() async throws {
        let (harness, engine, _, store) = try await open()
        try #require(beepbarEngineRequestShutdown(engine) == ok)

        #expect(beepbarCourseShowFiles(engine, 1) == state)
        #expect(beepbarFileRename(engine, 1, "remote", "a.pdf", 0) == state)
        #expect(beepbarFileMove(engine, 1, "remote", "") == state)
        #expect(beepbarFileTrash(engine, 1, "remote") == state)
        #expect(beepbarFileDownloadAgain(engine, 1, "gone") == state)
        #expect(beepbarFileUndo(engine) == state)
        #expect(beepbarFileExcludedUpdateShown(engine, "gone", "v1") == state)
        #expect(beepbarCourseSetListVisible(engine, 1) == state)
        #expect(beepbarHomeShow(engine, 1) == state)
        #expect(store.performed.isEmpty)
        await harness.destroyAndWaitForRelease(engine)
    }
}
