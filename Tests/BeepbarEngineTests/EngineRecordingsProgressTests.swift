import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// What counts as done, and marking a whole course. Ported from the Mac's controller tests (#488).
extension EngineRecordingsTests {
    enum Ending: CaseIterable {
        case closed, paused, streamBroke, untickedWhilePlaying, untickedBefore
        var completes: Bool { self == .closed || self == .untickedBefore }
    }

    /// Only the end of the lecture completes it: never a pause, a stream that dies or a tick taken away meanwhile. One
    /// taken away before the lecture was played says nothing about this time.
    @Test(arguments: Ending.allCases) func onlyTheEndOfALectureCompletesIt(_ ending: Ending) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            func untick() async {
                #expect(await run(.setDone(lessonID: Self.identity("a"), true, leavesWatchlist: false), engine, recorder) == nil)
                #expect(await run(.setDone(lessonID: Self.identity("a"), false, leavesWatchlist: false), engine, recorder) == nil)
            }
            if ending == .untickedBefore { await untick() }
            let shown = try await playing("a", setup, engine, recorder)
            func report(_ what: PlaybackReport, _ position: TimeInterval) async {
                #expect(await run(.report(what, streamID: shown.streamID, position: position, duration: 5_400), engine, recorder) == nil)
            }
            await report(.playing, 600)
            await report(.playing, 5_200)
            switch ending {
            case .closed, .untickedBefore: await report(.closed, 5_200)
            case .paused: await report(.paused, 5_200)
            case .streamBroke:
                setup.archive.answerStream(.success(Self.stream("two")))
                #expect(engine.submit(.recordings(.playbackFailed(.recoverable, streamID: shown.streamID, position: 5_200))) == .ok)
                await until(engine, recorder) { $0.playback?.phase == .ready && $0.playback?.streamID != shown.streamID }
            case .untickedWhilePlaying:
                await untick()
                await report(.closed, 5_200)
            }
            await engine.settleRecordings()
            #expect((engine.snapshot().recordings.progress[Self.identity("a")]?.isCompleted == true) == ending.completes)
        }
    }

    /// The archive's lectures and the added ones of the course change together: a save that is refused changes neither.
    @Test func markingAllThatCannotBeSavedChangesNothing() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let link = "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=abc123"
            #expect(await run(.addLesson(link: link, title: "Ripasso", courseID: 1), engine, recorder) == nil)
            await ticks(true)
            func ticks(_ locked: Bool) async {
                setup.disk.isLocked = locked
                #expect(await run(.setAllDone(courseID: 1, true), engine, recorder) == nil)
                await engine.settleRecordings()
            }
            func done() -> [Bool] {
                [engine.snapshot().recordings.progress[Self.identity("a")]?.isCompleted == true,
                 engine.snapshot().recordings.added.lessons.first?.progress?.isCompleted == true]
            }
            #expect(done() == [false, false])
            #expect(engine.snapshot().recordings.listings[Self.key]?.problem == .historyUnavailable)
            await ticks(false)
            #expect(done() == [true, true])
            #expect(engine.snapshot().recordings.listings[Self.key]?.problem == nil)
        }
    }

    /// A list of the last launch can lack lectures: «all» must be all of them.
    @Test func markingAllNeedsAListThatWasRead() async throws {
        try await with { setup in
            _ = await signedIn(setup)
            let (engine, recorder) = await setup.launch()
            #expect(await run(.setAllDone(courseID: 1, true), engine, recorder) == .state)
        }
    }

    /// A save still waiting for the disk belongs to the history that is forgotten: it is never tried again.
    @Test func aForgottenHistoryGetsNoEarlierSave() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let shown = try await playing("a", setup, engine, recorder)
            setup.disk.isLocked = true
            #expect(await run(.report(.closed, streamID: shown.streamID, position: 5_200, duration: 5_400), engine, recorder) == nil)
            await engine.settleRecordings()
            setup.disk.isLocked = false
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("b", day: 2)]))
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await engine.settleRecordings()
            try await closeUnsavedCheck(setup, engine, recorder)
            #expect(engine.snapshot().recordings.progress[Self.identity("a")]?.isCompleted == false)
        }
    }

    /// Another lecture's checkpoint is when what waited would be saved again.
    private func closeUnsavedCheck(_ setup: Setup, _ engine: BeepbarEngine, _ recorder: EventRecorder) async throws {
        let shown = try await playing("b", setup, engine, recorder)
        #expect(await run(.report(.closed, streamID: shown.streamID, position: 300, duration: 5_400), engine, recorder) == nil)
        await engine.settleRecordings()
    }
}
