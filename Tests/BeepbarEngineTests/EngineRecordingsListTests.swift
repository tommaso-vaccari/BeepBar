import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// The lists of the archive and the lessons added by their link. Ported from the Mac's controller tests (#488).
extension EngineRecordingsTests {
    private static let third = RecmanCourseKey(courseCode: "052499", academicYear: 2026)!
    private static let link = "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=abc123"

    private func lists(_ setup: Setup) -> [String] { setup.archive.seen.filter { $0.hasPrefix("list") }.map { String($0.dropFirst(5)) } }

    private func ask(_ courseIDs: [Int64], force: Bool = true, _ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        #expect(await run(.refresh(courseIDs: courseIDs, force: force), engine, recorder) == nil)
        await engine.settleRecordings()
    }

    private func listing(_ engine: BeepbarEngine, _ key: RecmanCourseKey = key) -> CourseRecordings? { engine.snapshot().recordings.listings[key] }

    // MARK: Lists

    /// The first one asked for goes first, then those with nothing to show; a list read a moment ago is not asked again.
    @Test func listsWithNothingToShowGoFirstAndRecentOnesAreSkipped() async throws {
        try await with { setup in
            setup.install.api.answer("A", .success(Self.courses + [remoteCourse(3, "052499 - CALCOLO [2026-27]")]))
            let (engine, recorder) = await signedIn(setup)
            setup.archive.clear()
            await ask([2, 1, 3], engine, recorder)
            #expect(lists(setup) == ["089183", "052499", "058167"])

            setup.archive.clear()
            await ask([1, 2, 3], force: false, engine, recorder)
            #expect(lists(setup).isEmpty)
            setup.install.fakes.clock.advance(by: BeepbarEngine.recordingsFreshness + 1)
            await ask([1], force: false, engine, recorder)
            #expect(lists(setup) == ["058167"])
        }
    }

    /// Any other failure than Polimi not answering stays with its course: the rest still load and the earlier list stays.
    /// Asking again clears the failure while the new attempt runs.
    @Test func aFailureStaysWithItsCourseUntilTheNextAttempt() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answer(Self.key, .failure(.unrecognized))
            await ask([1, 2], engine, recorder)
            #expect(listing(engine)?.problem == .unrecognized && listing(engine)?.recordings?.count == 3)
            #expect(listing(engine, Self.other)?.recordings == [] && listing(engine, Self.other)?.problem == nil)

            let gate = PlainGate()
            setup.archive.holdLists(gate)
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.isLoading == true }
            #expect(listing(engine)?.problem == nil)
            gate.open()
            await engine.settleRecordings()
        }
    }

    @Test func anUnavailableListIsAskedAgainEvenWhenItIsRecent() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answer(Self.key, .failure(.unavailable))
            await ask([1], engine, recorder)
            setup.archive.clear()
            await ask([1], force: false, engine, recorder)
            #expect(lists(setup) == ["058167"])
        }
    }

    @Test func switchingOffWhileAListIsReadBringsNothingBack() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let gate = PlainGate()
            setup.archive.holdLists(gate)
            setup.archive.clear()
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await setup.archive.wait(for: "list 058167")
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            gate.open()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.listings.isEmpty && setup.listings.value == nil && setup.session.value == nil)
        }
    }

    /// The lists of the last launch stay when the archive does not answer, and a tick on one of them changes no count:
    /// it has nothing to say about what is new (4.0.x, #189).
    @Test func aCachedListSurvivesAFailureAndDoesNotRecount() async throws {
        try await with { setup in
            _ = await signedIn(setup)
            setup.archive.answer(Self.key, .failure(.unavailable))
            let (engine, recorder) = await setup.launch()
            let saved = engine.snapshot().recordings.summaries[Self.key]
            await ask([1], engine, recorder)
            #expect(listing(engine)?.isCached == true && listing(engine)?.recordings?.count == 3 && listing(engine)?.problem == .unavailable)
            #expect(await run(.setDone(lessonID: Self.identity("a"), true, leavesWatchlist: false), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.progress[Self.identity("a")]?.isCompleted == true)
            #expect(engine.snapshot().recordings.summaries[Self.key]?.done == saved?.done)
        }
    }

    /// The history cannot be read: the list and what was seen of it stay together, and the next refresh tries again even
    /// within the freshness window.
    @Test func aHistoryThatCannotBeReadKeepsTheEarlierListAndIsTriedAgain() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("d", day: 4)]))
            setup.disk.isLocked = true
            await ask([1], engine, recorder)
            #expect(listing(engine)?.problem == .historyUnavailable)
            #expect(listing(engine)?.recordings?.map(\.id) == ["a", "b", "c"] && listing(engine)?.seenIDs == ["a", "b", "c"])
            setup.disk.isLocked = false
            await ask([1], force: false, engine, recorder)
            #expect(listing(engine)?.problem == nil && listing(engine)?.seenIDs == ["a"])
        }
    }

    /// Inside a warm window the browser stays on minimize, with its close armed (the engine page tests); past it, a
    /// minimized window drops the idle browser at once.
    /// Asked for, the mark is saved: closing the window right after does not bring the dot back.
    @Test func aMarkAsSeenSurvivesTheWindowClosing() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("d", day: 4)]))
            await ask([1], engine, recorder)
            #expect(listing(engine)?.seenIDs?.contains("d") == false)
            #expect(engine.submit(.recordings(.markSeen(courseID: 1))) == .ok)
            #expect(engine.submit(.recordings(.setPagePresence(.closed))) == .ok)
            await engine.settleRecordings()
            let (second, secondRecorder) = await setup.launch()
            await ask([1], second, secondRecorder)
            #expect(listing(second)?.seenIDs?.contains("d") == true)
        }
    }

    /// Saving what was seen is not an answer of the archive: the failed refresh stays on screen.
    @Test func markingAsSeenKeepsTheFailureOfTheList() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("d", day: 4)]))
            await ask([1], engine, recorder)
            setup.archive.answer(Self.key, .failure(.unrecognized))
            await ask([1], engine, recorder)
            #expect(await run(.markSeen(courseID: 1), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(listing(engine)?.seenIDs?.contains("d") == true && listing(engine)?.problem == .unrecognized)
        }
    }

    /// Only a list the archive answered says a bookmarked lecture is gone, and it is marked, never removed.
    @Test func aBookmarkIsMarkedMissingOnlyByAListThatWasRead() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
            func missing() -> [Bool] { engine.snapshot().recordings.study.bookmarks.map(\.unavailable) }
            setup.archive.answer(Self.key, .failure(.unavailable))
            await ask([1], engine, recorder)
            #expect(missing() == [false])
            setup.archive.answer(Self.key, .success([]))
            await ask([1], engine, recorder)
            #expect(missing() == [true])
            setup.archive.answer(Self.key, .success([Self.lecture("a")]))
            await ask([1], engine, recorder)
            #expect(missing() == [false])
        }
    }

    @Test func minimizingReleasesTheIdleBrowserAndKeepsTheLists() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setPagePresence(.visible), engine, recorder) == nil)
            await ask([1], engine, recorder)
            setup.install.fakes.clock.advance(by: BrowserWarmPolicy.defaultIdleWindow)
            setup.archive.clear()
            #expect(await run(.setPagePresence(.minimized), engine, recorder) == nil)
            await setup.archive.wait(for: "close")
            #expect(setup.archive.seen == ["close"] && listing(engine)?.recordings?.count == 3)
        }
    }

    /// The student may be typing in Polimi's window: closing BeepBar's does not end the sign-in.
    @Test func aSignInSurvivesTheWindowClosing() async throws {
        try await with { setup in
            let gate = PlainGate()
            setup.archive.holdSignIn(gate)
            let (engine, recorder) = await setup.launch()
            #expect(await run(.setPagePresence(.visible), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await setup.archive.wait(for: "signIn")
            #expect(await run(.setPagePresence(.closed), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.access == .signingIn && !setup.archive.seen.contains("close"))
            gate.open()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.access == .ready && setup.session.value != nil && setup.archive.seen.contains("close"))
        }
    }

    // MARK: Added lessons

    private func added(_ engine: BeepbarEngine, _ recorder: EventRecorder, title: String = "Ripasso", courseID: Int64? = 1) async throws -> (lesson: ManualWebexLesson, id: String) {
        #expect(await run(.addLesson(link: Self.link, title: title, courseID: courseID), engine, recorder) == nil)
        let lesson = try #require(engine.snapshot().recordings.added.lessons.first)
        return (lesson, RecordingsStudyState.identity(lesson.recording))
    }

    /// The bookmark never deletes a lesson added by its link (#286), and one without a course has no bookmark at all.
    @Test(arguments: [Int64(1), nil]) func takingAnAddedLessonOffTheWatchlistKeepsIt(courseID: Int64?) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let (_, id) = try await added(engine, recorder, courseID: courseID)
            #expect(await run(.setWatchlisted(lessonID: id, courseID: courseID, false), engine, recorder) == (courseID == nil ? .state : nil))
            let state = engine.snapshot().recordings
            #expect(state.added.lessons.count == 1 && state.study.bookmarks.isEmpty)
        }
    }

    @Test func unreadableAddedLessonsAreKeptAndNothingIsAdded() async throws {
        try await with { setup in
            let garbage = SettingValue.data(Data("not a plist".utf8))
            setup.install.fakes.settings.set(garbage, for: RecordingsKey.added(1))
            let (engine, recorder) = await signedIn(setup)
            #expect(engine.snapshot().recordings.studyProblem != nil && !engine.snapshot().recordings.canAddLessons)
            #expect(await run(.addLesson(link: Self.link, title: "", courseID: nil), engine, recorder) == .state)
            #expect(setup.install.fakes.settings.value(RecordingsKey.added(1)) == garbage)
        }
    }

    /// Without a known account nothing personal is written: it could not be told later whose it is.
    @Test func nothingIsAddedWhileNoAccountIsKnown() async throws {
        try await with { setup in
            let (engine, _) = await setup.launch(refreshes: false)
            #expect(engine.submit(.recordings(.addLesson(link: Self.link, title: "", courseID: nil))) == .state)
            #expect(setup.install.fakes.settings.value(RecordingsKey.added(1)) == nil)
        }
    }

    /// Webex not answering never fails the add, shows nothing and asks for no sign-in.
    @Test func aFailedLookupAtAddKeepsTheLessonAsItWas() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.clear()
            let (lesson, _) = try await added(engine, recorder)
            await engine.settleRecordings()
            let state = engine.snapshot().recordings
            #expect(setup.archive.seen.contains("quiet") && !setup.archive.seen.contains("signIn"))
            #expect(state.added.lessons == [lesson] && state.access == .ready && state.studyProblem == nil)
        }
    }

    enum LateChange: CaseIterable { case deleted, forgotten, signedOut }

    @Test(arguments: LateChange.allCases) func aLateAnswerForAnAddedLessonIsDropped(_ change: LateChange) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let gate = PlainGate()
            setup.archive.holdQuiet(gate)
            setup.archive.answerQuiet(.success(Self.stream()))
            setup.archive.clear()
            let (_, id) = try await added(engine, recorder)
            await setup.archive.wait(for: "quiet")
            let saved = setup.install.fakes.settings.value(RecordingsKey.added(1))
            switch change {
            case .deleted: #expect(await run(.deleteLesson(lessonID: id), engine, recorder) == nil)
            case .forgotten: #expect(await run(.forgetStudyData, engine, recorder) == nil)
            case .signedOut:
                #expect(engine.submit(.signOut) == .ok)
                await until(engine, recorder) { $0.access == .off }
            }
            gate.open()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.added.lessons.isEmpty)
            // Signing out keeps the lesson under its account, as it was.
            if change == .signedOut { #expect(setup.install.fakes.settings.value(RecordingsKey.added(1)) == saved) }
        }
    }

    /// The first Play names an untitled lesson after Webex's recording and saves its date and length; a title the student
    /// typed stays.
    @Test(arguments: ["", "Ripasso"]) func aPlaySavesWhatWebexSaysOfAnAddedLesson(title: String) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let (lesson, id) = try await added(engine, recorder, title: title)
            await engine.settleRecordings()
            let recorded = Date(timeIntervalSince1970: 1_793_717_389)
            setup.archive.answerStream(.success(RecordingStream(url: Self.stream().url, title: "Webex name", duration: 8_402, recordedAt: recorded, player: Self.playerLink)))
            #expect(await run(.play(lessonID: id, courseID: 1), engine, recorder) == nil)
            await until(engine, recorder) { $0.playback?.phase == .ready }
            await engine.settleRecordings()
            let (second, _) = await setup.launch()
            let saved = try #require(second.snapshot().recordings.added.lessons.first)
            #expect(saved.title == (title.isEmpty ? "Webex name" : title) && saved.title != (title.isEmpty ? lesson.title : ""))
            #expect(saved.recordedAt == recorded && saved.recording.minutes == 140)
        }
    }

    /// Copy link answers from the lesson itself: the archive has no row for it.
    @Test func theLinkOfAnAddedLessonIsItsOwn() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let (lesson, id) = try await added(engine, recorder)
            await engine.settleRecordings()
            setup.archive.clear()
            #expect(await run(.findLink(lessonID: id), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.link?.url == ManualWebexLesson.playerLink(for: lesson.recording))
            #expect(setup.archive.seen.isEmpty)
        }
    }

    @Test func aLessonWithoutALengthTakesItFromThePlayer() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let (_, id) = try await added(engine, recorder)
            await engine.settleRecordings()
            setup.archive.answerStream(.success(RecordingStream(url: Self.stream().url, title: nil, duration: nil, player: Self.playerLink)))
            #expect(await run(.play(lessonID: id, courseID: 1), engine, recorder) == nil)
            await until(engine, recorder) { $0.playback?.phase == .ready }
            let stream = try #require(engine.snapshot().recordings.playback?.streamID)
            #expect(await run(.report(.closed, streamID: stream, position: 60, duration: 8_400), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.added.lessons.first?.recording.minutes == 140)
        }
    }

    /// The links of a course page are not written under an account whose recordings are off.
    @Test func linkedRecordingsAreNotKeptWhileTheRecordingsAreOff() async throws {
        try await with { setup in
            let url = try #require(URL(string: "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/1123456789abcdef0123456789abcdef/playback"))
            setup.runner.setLinks([1: RemoteCourseLinks(links: [RemoteContentLink(moduleID: 1, moduleName: "Lecture 01", sectionName: "Recordings", url: url)], isComplete: true)])
            let (engine, recorder) = await setup.launch()
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            #expect(engine.submit(.startSync(.all)) == .ok)
            while engine.snapshot().sync.recentRuns.isEmpty || engine.snapshot().sync.isActive, !Task.isCancelled {
                await recorder.waitForGeneration(engine.snapshot().generation + 1)
            }
            await engine.settleRecordings()
            #expect(setup.install.fakes.settings.value(RecordingsKey.added(1)) == nil)
        }
    }
}
