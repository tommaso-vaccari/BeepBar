import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Added lessons and the Watchlist say whether they were saved (#918).
extension EngineRecordingsTests {
    private var ownLink: String { Self.playerLink.absoluteString }

    private func stored<Value: Decodable>(_ type: Value.Type, _ value: SettingValue?) throws -> Value? {
        guard case .data(let data)? = value else { return nil }
        return try PropertyListDecoder().decode(type, from: data)
    }

    /// Refused, and nothing changed either on screen or in the store. Saved again, the notice goes.
    @Test func aWatchlistChangeThatIsNotSavedIsPutBack() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            let id = Self.identity("a")
            settings.blockErasureWrites(true)
            #expect(await run(.setWatchlisted(lessonID: id, courseID: 1, true), engine, recorder) == .io)
            var shown = engine.snapshot().recordings
            #expect(shown.study.bookmarks.isEmpty && shown.studyProblem != nil)
            let kept = try stored(RecordingsStudyState.self, settings.value(RecordingsKey.study(1)))
            #expect(kept?.bookmarks.isEmpty != false)
            settings.blockErasureWrites(false)
            #expect(await run(.setWatchlisted(lessonID: id, courseID: 1, true), engine, recorder) == nil)
            shown = engine.snapshot().recordings
            #expect(shown.study.bookmarks.map(\.id) == [id] && shown.studyProblem == nil)
            let written = try stored(RecordingsStudyState.self, settings.committed(RecordingsKey.study(1)))
            #expect(written?.bookmarks.map(\.id) == [id])
        }
    }

    @Test func addingDeletingAndTickingAnOwnLessonSayWhenTheyAreNotSaved() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            settings.blockErasureWrites(true)
            #expect(await run(.addLesson(link: ownLink, title: "Ospite", courseID: 1), engine, recorder) == .io)
            #expect(engine.snapshot().recordings.added.lessons.isEmpty)
            settings.blockErasureWrites(false)
            #expect(await run(.addLesson(link: ownLink, title: "Ospite", courseID: 1), engine, recorder) == nil)
            let added = engine.snapshot().recordings.added
            let id = RecordingsStudyState.identity(try #require(added.lessons.first).recording)
            let written = try stored(ManualWebexLessons.self, settings.committed(RecordingsKey.added(1)))
            #expect(written?.lessons.count == 1)

            settings.blockErasureWrites(true)
            let commands: [RecordingsCommand] = [.setDone(lessonID: id, true, leavesWatchlist: false),
                                                 .setWatchlisted(lessonID: id, courseID: 1, false), .deleteLesson(lessonID: id)]
            for command in commands {
                #expect(await run(command, engine, recorder) == .io, "\(command)")
                #expect(engine.snapshot().recordings.added == added, "\(command)")
                let kept = try stored(ManualWebexLessons.self, settings.value(RecordingsKey.added(1)))
                #expect(kept == added, "\(command)")
            }
        }
    }

    /// The tick is in the history by then: it stays, and so does the lesson on the Watchlist.
    @Test func aTickWhoseWatchlistRemovalIsNotSavedKeepsTheLessonThere() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let id = Self.identity("a")
            #expect(await run(.setWatchlisted(lessonID: id, courseID: 1, true), engine, recorder) == nil)
            setup.install.fakes.settings.blockErasureWrites(true)
            #expect(await run(.setDone(lessonID: id, true, leavesWatchlist: true), engine, recorder) == nil)
            await engine.settleRecordings()
            let shown = engine.snapshot().recordings
            #expect(shown.progress[id]?.isCompleted == true && shown.study.bookmarks.map(\.id) == [id] && shown.studyProblem != nil)
        }
    }

    @Test func aSavedChangeDoesNotHideAnotherProblem() async throws {
        try await with { setup in
            setup.install.fakes.settings.set(.data(Data("junk".utf8)), for: RecordingsKey.added(1))
            let (engine, recorder) = await signedIn(setup)
            let problem = try #require(engine.snapshot().recordings.studyProblem)
            #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.studyProblem == problem)
        }
    }

    /// "Not saved" took the place of the unreadable notice: the next success puts that one back.
    @Test func theUnreadableNoticeComesBackAfterAFailedSaveAndAGoodOne() async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            settings.set(.data(Data("junk".utf8)), for: RecordingsKey.added(1))
            let (engine, recorder) = await signedIn(setup)
            let problem = try #require(engine.snapshot().recordings.studyProblem)
            let add = RecordingsCommand.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true)
            settings.blockErasureWrites(true)
            #expect(await run(add, engine, recorder) == .io)
            #expect(engine.snapshot().recordings.studyProblem != problem)
            settings.blockErasureWrites(false)
            #expect(await run(add, engine, recorder) == nil)
            #expect(engine.snapshot().recordings.studyProblem == problem)
        }
    }

    /// Where a lecture is left is written with the others: no write of the whole file for each.
    @Test func thePlaceInAnOwnLessonIsNotConfirmed() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answerStream(.success(Self.stream()))
            #expect(await run(.addLesson(link: ownLink, title: "Ospite", courseID: 1), engine, recorder) == nil)
            let id = RecordingsStudyState.identity(try #require(engine.snapshot().recordings.added.lessons.first).recording)
            await engine.settleRecordings()
            #expect(await run(.play(lessonID: id, courseID: 1), engine, recorder) == nil)
            await until(engine, recorder) { $0.playback?.phase == .ready }
            await engine.settleRecordings()
            let before = setup.install.fakes.settings.commits
            let streamID = try #require(engine.snapshot().recordings.playback?.streamID)
            #expect(await run(.report(.closed, streamID: streamID, position: 600, duration: 5_400), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(setup.install.fakes.settings.commits == before)
            #expect(engine.snapshot().recordings.added.lessons.first?.progress != nil)
        }
    }
}
