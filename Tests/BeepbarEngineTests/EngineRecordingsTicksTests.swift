import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Every tick and «Annulla» ends with an outcome in TICKS, or its history is gone (#918, A14-F03): one test for each
/// way out, because a host waits for one of the two with no clock.
extension EngineRecordingsTests {
    private func ticked(_ command: RecordingsCommand, _ engine: BeepbarEngine, _ recorder: EventRecorder) async -> EngineStatus? {
        let status = await run(command, engine, recorder)
        await engine.settleRecordings()
        return status
    }

    private func outcome(_ engine: BeepbarEngine, _ id: String) -> [Bool]? {
        engine.snapshot().recordings.ticks.lessons[id].map { [$0.saved, $0.canUndo] }
    }

    private func addedID(_ engine: BeepbarEngine, _ recorder: EventRecorder) async throws -> String {
        #expect(await ticked(.addLesson(link: Self.playerLink.absoluteString, title: "Ospite", courseID: 1), engine, recorder) == nil)
        return RecordingsStudyState.identity(try #require(engine.snapshot().recordings.added.lessons.first).recording)
    }

    @Test func aTickAndItsUndoSaveOrSayTheyDidNot() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let id = Self.identity("a")
            #expect(await ticked(.setDone(lessonID: id, true, leavesWatchlist: false), engine, recorder) == nil)
            #expect(outcome(engine, id) == [true, true])
            setup.disk.isLocked = true
            #expect(await ticked(.undoDone(lessonID: id), engine, recorder) == nil)
            #expect(outcome(engine, id) == [false, true])
            setup.disk.isLocked = false
            #expect(await ticked(.undoDone(lessonID: id), engine, recorder) == nil)
            #expect(outcome(engine, id) == [true, false])
            setup.disk.isLocked = true
            let before = engine.snapshot().recordings.ticks.last
            #expect(await ticked(.setDone(lessonID: id, true, leavesWatchlist: false), engine, recorder) == nil)
            #expect(outcome(engine, id) == [false, false] && engine.snapshot().recordings.ticks.lessons[id]?.serial ?? 0 > before)
        }
    }

    @Test func aRefusedCommandFails() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await ticked(.undoDone(lessonID: Self.identity("a")), engine, recorder) == .notFound)
            #expect(outcome(engine, Self.identity("a")) == [false, false])
            #expect(await ticked(.setDone(lessonID: "2026:000000:none", true, leavesWatchlist: false), engine, recorder) == .notFound)
            #expect(outcome(engine, "2026:000000:none") == [false, false])
        }
    }

    @Test func anOwnLessonSavesOrSaysItDidNot() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            let id = try await addedID(engine, recorder)
            #expect(await ticked(.setDone(lessonID: id, true, leavesWatchlist: false), engine, recorder) == nil)
            #expect(outcome(engine, id) == [true, true])
            settings.blockErasureWrites(true)
            #expect(await ticked(.undoDone(lessonID: id), engine, recorder) == .io)
            #expect(outcome(engine, id) == [false, true])
            settings.blockErasureWrites(false)
            #expect(await ticked(.undoDone(lessonID: id), engine, recorder) == nil)
            #expect(outcome(engine, id) == [true, false])
        }
    }

    /// The row of the undo that puts the history back and not the bookmark: without `canUndo` a host never offers the
    /// second press that finishes it.
    @Test func anUndoWhoseBookmarkIsNotSavedFailsAndCanBePressedAgain() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let id = Self.identity("a")
            #expect(await ticked(.setWatchlisted(lessonID: id, courseID: 1, true), engine, recorder) == nil)
            #expect(await ticked(.setDone(lessonID: id, true, leavesWatchlist: true), engine, recorder) == nil)
            setup.install.fakes.settings.blockErasureWrites(true)
            #expect(await ticked(.undoDone(lessonID: id), engine, recorder) == nil)
            #expect(outcome(engine, id) == [false, true])
            setup.install.fakes.settings.blockErasureWrites(false)
            #expect(await ticked(.undoDone(lessonID: id), engine, recorder) == nil)
            #expect(outcome(engine, id) == [true, false])
        }
    }

    /// A tick still waiting for the disk when the history goes gets no outcome: `since` says so.
    @Test func forgettingDropsTheOutcomesAndRaisesSince() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let id = Self.identity("a")
            #expect(await ticked(.setDone(lessonID: id, true, leavesWatchlist: false), engine, recorder) == nil)
            let asked = engine.snapshot().recordings.ticks.last
            setup.disk.isLocked = true
            #expect(engine.submit(.recordings(.setDone(lessonID: id, false, leavesWatchlist: false))) == .ok)
            #expect(await ticked(.forgetStudyData, engine, recorder) == nil)
            setup.disk.isLocked = false
            await engine.settleRecordings()
            let ticks = engine.snapshot().recordings.ticks
            #expect(ticks.since > asked && ticks.last == ticks.since && ticks.lessons.isEmpty)
        }
    }

    @Test(arguments: [false, true]) func turningOffOrSigningOutRaisesSince(signsOut: Bool) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await ticked(.setDone(lessonID: Self.identity("a"), true, leavesWatchlist: false), engine, recorder) == nil)
            let asked = engine.snapshot().recordings.ticks.last
            if signsOut {
                await signOut(engine, recorder)
            } else {
                #expect(await ticked(.setEnabled(false), engine, recorder) == nil)
            }
            let ticks = engine.snapshot().recordings.ticks
            #expect(ticks.since > asked && ticks.lessons.isEmpty)
        }
    }

    /// «All» has no outcome of its own: the course says it when the own lessons are not saved.
    @Test func allDoneWithOwnLessonsNotSavedIsSaidByTheCourse() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let id = try await addedID(engine, recorder)
            setup.install.fakes.settings.blockErasureWrites(true)
            #expect(await ticked(.setAllDone(courseID: 1, true), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.listings[Self.key]?.problem == .historyUnavailable)
            #expect(outcome(engine, id) == nil)
        }
    }

    @Test func threeLessonsHaveThreeOutcomes() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answer(Self.key, .success((1...3).map { Self.lecture("l\($0)", day: $0) }))
            #expect(await ticked(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            for index in 1...3 {
                #expect(engine.submit(.recordings(.setDone(lessonID: Self.identity("l\(index)"), true, leavesWatchlist: false))) == .ok)
            }
            // Behind the three commands, so that all of them have run.
            #expect(await ticked(.cancelSyncRefresh, engine, recorder) == nil)
            let lessons = engine.snapshot().recordings.ticks.lessons
            #expect(lessons.count == 3 && Set(lessons.values.map(\.serial)).count == 3 && lessons.values.allSatisfy(\.saved))
        }
    }
}
