import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// «Annulla» is still there after a command that had no effect (#918, A14-F03).
extension EngineRecordingsTests {
    private func settled(_ command: RecordingsCommand, _ engine: BeepbarEngine, _ recorder: EventRecorder) async -> EngineStatus? {
        let status = await run(command, engine, recorder)
        await engine.settleRecordings()
        return status
    }

    private func isDone(_ engine: BeepbarEngine, _ id: String) -> Bool { engine.snapshot().recordings.progress[id]?.isCompleted == true }

    /// The disk refuses the undo, then an untick, then a second tick: each time the tick's «Annulla» still works.
    @Test(arguments: [0, 1, 2]) func theUndoOfATickSurvivesACommandThatIsNotSaved(_ failing: Int) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let id = Self.identity("a")
            #expect(await settled(.setDone(lessonID: id, true, leavesWatchlist: false), engine, recorder) == nil)
            setup.disk.isLocked = true
            let command: RecordingsCommand = [.undoDone(lessonID: id), .setDone(lessonID: id, false, leavesWatchlist: false),
                                              .setDone(lessonID: id, true, leavesWatchlist: false)][failing]
            #expect(await settled(command, engine, recorder) == nil)
            #expect(isDone(engine, id) && engine.snapshot().recordings.listings[Self.key]?.problem == .historyUnavailable)
            setup.disk.isLocked = false
            #expect(await settled(.undoDone(lessonID: id), engine, recorder) == nil)
            #expect(!isDone(engine, id))
        }
    }

    @Test(arguments: [0, 1, 2]) func theUndoOfAnOwnLessonSurvivesACommandThatIsNotSaved(_ failing: Int) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            #expect(await settled(.addLesson(link: Self.playerLink.absoluteString, title: "Ospite", courseID: 1), engine, recorder) == nil)
            let id = RecordingsStudyState.identity(try #require(engine.snapshot().recordings.added.lessons.first).recording)
            #expect(await settled(.setDone(lessonID: id, true, leavesWatchlist: false), engine, recorder) == nil)
            settings.blockErasureWrites(true)
            // A second tick of a lesson already done changes nothing to save: it is the one after an untick that fails.
            if failing == 2 {
                settings.blockErasureWrites(false)
                #expect(await settled(.setDone(lessonID: id, false, leavesWatchlist: false), engine, recorder) == nil)
                settings.blockErasureWrites(true)
            }
            let command: RecordingsCommand = [.undoDone(lessonID: id), .setDone(lessonID: id, false, leavesWatchlist: false),
                                              .setDone(lessonID: id, true, leavesWatchlist: false)][failing]
            #expect(await settled(command, engine, recorder) == .io)
            settings.blockErasureWrites(false)
            if failing == 2 {
                #expect(await settled(.undoDone(lessonID: id), engine, recorder) == .notFound, "the untick left none")
            } else {
                #expect(await settled(.undoDone(lessonID: id), engine, recorder) == nil)
                #expect(engine.snapshot().recordings.added.lessons.first?.progress?.isCompleted != true)
            }
        }
    }

    /// The progress is put back and the bookmark cannot be: pressing again finishes it.
    @Test func anUndoWhoseBookmarkIsNotSavedCanBePressedAgain() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let id = Self.identity("a")
            #expect(await settled(.setWatchlisted(lessonID: id, courseID: 1, true), engine, recorder) == nil)
            #expect(await settled(.setDone(lessonID: id, true, leavesWatchlist: true), engine, recorder) == nil)
            setup.install.fakes.settings.blockErasureWrites(true)
            #expect(await settled(.undoDone(lessonID: id), engine, recorder) == nil)
            #expect(!isDone(engine, id) && engine.snapshot().recordings.study.bookmarks.isEmpty)
            setup.install.fakes.settings.blockErasureWrites(false)
            #expect(await settled(.undoDone(lessonID: id), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.study.bookmarks.map(\.id) == [id])
        }
    }

    /// Every lesson ticked keeps its own: there is no limit that drops them all.
    @Test func theTwentyFirstTickDoesNotDropTheOthers() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answer(Self.key, .success((1...21).map { Self.lecture("l\($0)", day: $0) }))
            #expect(await settled(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            for index in 1...21 {
                #expect(await settled(.setDone(lessonID: Self.identity("l\(index)"), true, leavesWatchlist: false), engine, recorder) == nil)
            }
            #expect(await settled(.undoDone(lessonID: Self.identity("l1")), engine, recorder) == nil)
            #expect(!isDone(engine, Self.identity("l1")))
        }
    }

    /// The same account, another history: an «Annulla» brought back would write erased progress again.
    @Test func forgettingDoesNotBringAnUndoBack() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let id = Self.identity("a")
            #expect(await settled(.setDone(lessonID: id, true, leavesWatchlist: false), engine, recorder) == nil)
            setup.disk.isLocked = true
            #expect(engine.submit(.recordings(.setDone(lessonID: id, false, leavesWatchlist: false))) == .ok)
            #expect(await settled(.forgetStudyData, engine, recorder) == nil)
            setup.disk.isLocked = false
            #expect(await settled(.undoDone(lessonID: id), engine, recorder) == .notFound)
        }
    }
}
