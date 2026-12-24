import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

extension BeepbarEngine {
    fileprivate var browserClose: Task<Void, Never>? { recordingsRuntime.warm.close }
    fileprivate var heldCandidate: Bool { recordingsRuntime.candidate != nil }
}

/// The pages' life, the WeBeep sign-in's cookies, the saved next lecture and the undo of a tick (#488).
extension EngineRecordingsTests {
    private func send(_ command: RecordingsCommand, _ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        let waits = engine.snapshot().waitsCompleted
        #expect(engine.submit(.recordings(command)) == .ok)
        #expect(engine.submit(.wait(until: .distantPast)) == .ok)
        while !Task.isCancelled {
            let snapshot = engine.snapshot()
            if snapshot.waitsCompleted > waits { break }
            await recorder.waitForGeneration(snapshot.generation + 1)
        }
        await engine.settleRecordings()
    }

    private var owner: Int { 1 }

    // MARK: Pages

    @Test func theFirstVisitWithoutASessionAsksForItAndOpensNothing() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch()
            await send(.setPagePresence(.visible), engine, recorder)
            await until(engine, recorder) { $0.access == .needsSignIn }
            #expect(setup.archive.seen == [])
        }
    }

    @Test func aPageOnScreenHoldsTheBrowserAndLeavingItKeepsItForAMinute() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            await send(.setPagePresence(.visible), engine, recorder)
            setup.archive.clear()
            await send(.refresh(courseIDs: [1], force: true), engine, recorder)
            await send(.refresh(courseIDs: [1], force: true), engine, recorder)
            #expect(!setup.archive.seen.contains("close") && setup.archive.seen.filter { $0.hasPrefix("open") }.count <= 1)
            #expect(await engine.browserClose == nil, "no timer while it is shown")
            await send(.setPagePresence(.left), engine, recorder)
            setup.archive.clear()
            let close = try #require(await engine.browserClose)
            setup.install.fakes.clock.advance(by: BrowserWarmPolicy.defaultIdleWindow)
            await close.value
            await setup.archive.wait(for: "close") // the host is told on its own thread
            #expect(setup.archive.seen == ["close"])
        }
    }

    @Test func leavingDropsTheListsOnlyThePageWanted() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            await send(.setPagePresence(.visible), engine, recorder)
            setup.archive.clear()
            let gate = PlainGate()
            setup.archive.holdLists(gate)
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await setup.archive.wait(for: "list \(Self.key.courseCode)")
            #expect(engine.submit(.recordings(.setPagePresence(.closed))) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.isLoading == false }
            gate.open()
            await engine.settleRecordings()
            #expect(setup.archive.seen.contains("close"))
            #expect(engine.snapshot().recordings.access == .ready)
        }
    }

    @Test func leavingLeavesAPlayToFinish() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            await send(.setPagePresence(.visible), engine, recorder)
            let gate = PlainGate()
            setup.archive.holdStreams(gate)
            setup.archive.answerStream(.success(Self.stream()))
            setup.archive.clear()
            #expect(engine.submit(.recordings(.play(lessonID: Self.identity("a"), courseID: 1))) == .ok)
            await until(engine, recorder) { $0.playback?.phase == .opening }
            #expect(engine.submit(.recordings(.setPagePresence(.closed))) == .ok)
            gate.open()
            await until(engine, recorder) { $0.playback?.phase == .ready }
        }
    }

    // MARK: The WeBeep sign-in's cookies

    @Test func theSignInsCookiesAnswerAPageThatAskedForOne() async throws {
        try await with { setup in
            setup.archive.answer(Self.key, .success([Self.lecture("a")]))
            let (engine, recorder) = await setup.launch()
            await send(.setPagePresence(.visible), engine, recorder)
            await until(engine, recorder) { $0.access == .needsSignIn }
            await send(.offerSession(cookies: [Self.cookie("WEBEEP")], owner: owner + 1), engine, recorder)
            #expect(engine.snapshot().recordings.access == .needsSignIn && setup.archive.seen == [], "another account's")
            await send(.offerSession(cookies: [Self.cookie("WEBEEP")], owner: owner), engine, recorder)
            await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil }
            #expect(setup.archive.seen.first == "open WEBEEP")
            #expect(engine.snapshot().recordings.access == .ready)
        }
    }

    @Test func refusedCookiesLeaveTheSavedSessionItsTry() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            await send(.offerSession(cookies: [Self.cookie("WEBEEP")], owner: owner), engine, recorder)
            setup.archive.clear()
            setup.archive.answerStream(.failure(RecmanBrowserError.needsSignIn))
            _ = try await playing("a", setup, engine, recorder)
            let opened = setup.archive.seen.filter { $0.hasPrefix("open") }
            #expect(opened == ["open WEBEEP", "open SSO"], "\(setup.archive.seen)")
        }
    }

    enum UnusableFile: CaseIterable { case otherAccount, undecodable, deletionOwed }

    @Test(arguments: UnusableFile.allCases) func aStaleFileDoesNotCostTheNewSignInItsCookies(_ file: UnusableFile) async throws {
        try await with { setup in
            _ = await signedIn(setup)
            switch file {
            case .otherAccount: setup.session.value = try RecmanSessionCodec.encode([Self.cookie("OTHER")], ownerUserID: owner + 1)
            case .undecodable: setup.session.value = Data("junk".utf8)
            case .deletionOwed: setup.install.fakes.settings.set(.bool(true), for: RecordingsKey.sessionDiscarded)
            }
            let (engine, recorder) = await setup.launch()
            setup.archive.clear()
            await send(.offerSession(cookies: [Self.cookie("WEBEEP")], owner: owner), engine, recorder)
            await send(.refresh(courseIDs: [1], force: true), engine, recorder)
            #expect(setup.archive.seen.first { $0.hasPrefix("open") } == "open WEBEEP", "\(setup.archive.seen)")
        }
    }

    /// The host may send them as soon as the account is connected, before Moodle has vouched for it.
    @Test func cookiesOfferedBeforeTheAccountIsVouchedForAreHeld() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch(refreshes: false)
            #expect(!engine.snapshot().recordings.canForgetStudyData, "nobody vouched for yet")
            await send(.offerSession(cookies: [Self.cookie("WEBEEP")], owner: owner), engine, recorder)
            await EngineCoursesTests().refreshed(engine, recorder)
            await send(.refresh(courseIDs: [1], force: true), engine, recorder)
            #expect(setup.archive.seen.first { $0.hasPrefix("open") } == "open WEBEEP", "\(setup.archive.seen)")
        }
    }

    @Test func switchingTheRecordingsOffDropsTheCookies() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            await send(.offerSession(cookies: [Self.cookie("WEBEEP")], owner: owner), engine, recorder)
            #expect(await engine.heldCandidate)
            await send(.setEnabled(false), engine, recorder)
            #expect(await !engine.heldCandidate)
        }
    }

    // MARK: Saved next lecture

    @Test func theSavedNextLecturePlaysBeforeItsListIsRead() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let next = try #require(engine.snapshot().recordings.summaries[Self.key]?.next)
            let id = RecordingsStudyState.identity(next)
            let (second, secondRecorder) = await setup.launch()
            #expect(second.snapshot().recordings.listings[Self.key]?.recordings == nil)
            setup.archive.answerStream(.success(Self.stream()))
            #expect(await run(.play(lessonID: id, courseID: 1), second, secondRecorder) == nil)
            await until(second, secondRecorder) { $0.playback?.phase == .ready && $0.playback?.lessonID == id }
            await second.settleRecordings()
            #expect(second.snapshot().recordings.listings[Self.key]?.recordings != nil)
            _ = (engine, recorder)
        }
    }

    @Test func aSavedNextLectureThatIsNotWhatItSaysIsNotPlayed() {
        let good = Self.lecture("a")
        let forged = RecmanRecording(id: "a", courseCode: good.courseCode, academicYear: good.academicYear, title: good.title,
                                     recordedAt: good.recordedAt, kind: good.kind, duration: good.duration, size: nil, previewURL: URL(string: "https://example.invalid/?transfer_id=a")!)
        for (recording, found) in [(good, true), (forged, false)] {
            var snapshot = RecordingsSnapshot()
            snapshot.summaries[Self.key] = CourseWatchSummary(done: 0, total: 1, remainingMinutes: 90, unknownDurationCount: 0, next: recording)
            #expect((snapshot.recording(RecordingsStudyState.identity(recording)) != nil) == found)
        }
    }

    // MARK: Undo of a tick

    @Test func undoGivesBackTheLecturesPlaceAndItsState() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let id = Self.identity("a")
            #expect(await run(.setWatchlisted(lessonID: id, courseID: 1, true), engine, recorder) == nil)
            // At once, with the tick's write still in the queue.
            #expect(engine.submit(.recordings(.setDone(lessonID: id, true, leavesWatchlist: true))) == .ok)
            await send(.undoDone(lessonID: id), engine, recorder)
            let after = engine.snapshot().recordings
            #expect(after.progress[id]?.isCompleted != true && after.study.bookmarks.map(\.id) == [id])
            #expect(await run(.undoDone(lessonID: id), engine, recorder) == .notFound)
        }
    }

    @Test func undoOfATickThatKeptTheWatchlistAddsNothing() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let id = Self.identity("b")
            await send(.setDone(lessonID: id, true, leavesWatchlist: false), engine, recorder)
            #expect(engine.snapshot().recordings.progress[id]?.isCompleted == true)
            await send(.undoDone(lessonID: id), engine, recorder)
            let after = engine.snapshot().recordings
            #expect(after.progress[id]?.isCompleted != true && after.study.bookmarks.isEmpty)
        }
    }

    // MARK: What could not be deleted

    @Test func aSessionThatCannotBeDeletedIsSaidAndRetriedWithTheRecordingsOff() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.session.isLocked = true
            await send(.setEnabled(false), engine, recorder)
            #expect(engine.snapshot().recordings.sessionDeletionFailed && setup.session.value != nil)
            setup.session.isLocked = false
            await send(.retrySessionDeletion, engine, recorder)
            #expect(!engine.snapshot().recordings.sessionDeletionFailed && setup.session.value == nil)
            await send(.setEnabled(true), engine, recorder)
            #expect(engine.submit(.recordings(.retrySessionDeletion)) == .state)
        }
    }

    @Test func aHistoryThatCannotBeDeletedIsSaidAndItsIdentityChanges() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let first = engine.snapshot().recordings.historyID
            #expect(first == RecordingsSnapshot().historyID, "nothing replaced yet: no change to publish (#772)")
            setup.disk.isLocked = true
            await send(.forgetStudyData, engine, recorder)
            #expect(engine.snapshot().recordings.studyDeletionFailed)
            #expect(engine.snapshot().recordings.historyID != first)
            setup.disk.isLocked = false
            await send(.retryStudyDeletion, engine, recorder)
            #expect(!engine.snapshot().recordings.studyDeletionFailed)
        }
    }
}
