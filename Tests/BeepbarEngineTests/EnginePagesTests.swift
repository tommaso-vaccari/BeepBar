import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

extension BeepbarEngine {
    fileprivate var browserClose: Task<Void, Never>? { recordingsRuntime.warm.close }
    fileprivate var heldCandidate: Bool { recordingsRuntime.candidate != nil }
    fileprivate var heldCookies: [String] { recordingsRuntime.candidate?.cookies.map(\.name) ?? [] }
    fileprivate var heldSerial: Int? { recordingsRuntime.candidate?.serial }
    fileprivate var sessionEnd: Task<Void, Never>? { recordingsRuntime.sessionEnd }
    fileprivate func consume(_ serial: Int) { consumeCandidate(serial) }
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

    /// #918: successful history cleanup must not hide a failed settings replacement.
    @Test func studyErasureRetriesOnlyThePendingSettingsWrite() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            let other = RecordingsKey.study(99)
            settings.set(.string("preserved"), for: other)
            settings.blockErasureWrites(true)
            await send(.forgetStudyData, engine, recorder)
            #expect(engine.snapshot().recordings.studyDeletionFailed)
            #expect(settings.value(RecordingsKey.accountErasurePending) == nil)
            await send(.retryStudyDeletion, engine, recorder)
            #expect(engine.snapshot().recordings.studyDeletionFailed)
            settings.blockErasureWrites(false)
            await send(.retryStudyDeletion, engine, recorder)
            #expect(!engine.snapshot().recordings.studyDeletionFailed)
            #expect(settings.value(other) == .string("preserved"))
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

    // MARK: Asked once, offered late, expired at launch

    /// #148: WeBeep is asked once, also when a Play needs the address while Settings is asking, or after it got none.
    @Test func theProfileIsAskedOnce() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.profileIsBlank = true
            let gate = PlainGate()
            setup.archive.profile = gate
            setup.archive.clear()
            #expect(await run(.showAccount, engine, recorder) == nil)
            await setup.archive.profileAsked.wait()
            setup.archive.answerStream(.failure(RecmanBrowserError.needsEmail))
            #expect(engine.submit(.recordings(.play(lessonID: Self.identity("a"), courseID: 1))) == .ok)
            await setup.archive.wait(for: "stream a")
            gate.open()
            await engine.settleRecordings()
            #expect(setup.archive.seen.filter { $0 == "profile" }.count == 1, "\(setup.archive.seen)")
        }
    }

    /// #234: the host makes the browser on its own thread, and cookies can be offered meanwhile: opening it uses up
    /// only the ones it was given. The hop cannot be held from here, so the rule is checked by itself.
    @Test func aBrowserUsesUpOnlyTheCookiesItWasGiven() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            await send(.offerSession(cookies: [Self.cookie("FIRST")], owner: owner), engine, recorder)
            let used = try #require(await engine.heldSerial)
            await send(.offerSession(cookies: [Self.cookie("SECOND")], owner: owner), engine, recorder)
            await engine.consume(used)
            #expect(await engine.heldCookies == ["SECOND"])
            await engine.consume(used + 1)
            #expect(await engine.heldCookies == [])
        }
    }

    /// #234: the sign-in on screen is left alone; given up, the cookies that arrived meanwhile are tried instead of it.
    @Test func cookiesOfferedDuringASignInThatIsGivenUpAreTriedNext() async throws {
        try await with { setup in
            let gate = PlainGate()
            setup.archive.holdSignIn(gate)
            setup.archive.answerSignIn(.failure(CancellationError()))
            let (engine, recorder) = await setup.launch()
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await setup.archive.wait(for: "signIn")
            let waits = engine.snapshot().waitsCompleted
            #expect(engine.submit(.recordings(.offerSession(cookies: [Self.cookie("WEBEEP")], owner: owner))) == .ok)
            #expect(engine.submit(.wait(until: .distantPast)) == .ok)
            await untilSnapshot(engine, recorder) { $0.waitsCompleted > waits }
            #expect(engine.snapshot().recordings.access == .signingIn)
            gate.open()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.access == .ready)
            await send(.refresh(courseIDs: [1], force: true), engine, recorder)
            #expect(setup.archive.seen.filter { $0.hasPrefix("open") } == ["open ", "open WEBEEP"], "\(setup.archive.seen)")
        }
    }

    /// As 4.0.x at launch, with nobody opening anything.
    @Test(arguments: [true, false]) func aSessionPastItsEndIsDeletedAfterLaunch(expired: Bool) async throws {
        try await with { setup in
            _ = await signedIn(setup)
            let saved = try #require(setup.session.value)
            setup.session.expiry = setup.install.fakes.clock.now().addingTimeInterval(expired ? -1 : 60)
            let (engine, _) = await setup.launch()
            await engine.settleRecordings()
            #expect(setup.session.value == (expired ? nil : saved))
        }
    }

    /// 4.0.x's one deadline, armed both by the save of a sign-in and by the first read of a saved session.
    @Test(arguments: ["saved", "read"]) func atTheSessionsEndTheLectureIsLeftAndTheSignInAskedFor(armedBy: String) async throws {
        try await with { setup in
            let end = setup.install.fakes.clock.now().addingTimeInterval(5 * 86_400)
            setup.session.expiry = end
            var (engine, recorder) = await signedIn(setup)
            if armedBy == "read" {
                (engine, recorder) = await setup.launch()
                await send(.refresh(courseIDs: [1], force: true), engine, recorder)
            }
            _ = try await playing("a", setup, engine, recorder)
            let deadline = try #require(await engine.sessionEnd)
            setup.install.fakes.clock.advance(by: 5 * 86_400)
            await deadline.value
            await engine.settleRecordings()
            let after = engine.snapshot().recordings
            #expect(after.access == .needsSignIn && after.playback == nil && after.sessionExpiresAt == nil)
            #expect(setup.session.value == nil && !after.sessionDeletionFailed)
        }
    }

    /// The menu says when the session ends before any page is opened, and WeBeep is not asked for anything.
    @Test func theSessionsEndIsKnownFromTheLaunch() async throws {
        try await with { setup in
            let end = setup.install.fakes.clock.now().addingTimeInterval(5 * 86_400)
            setup.session.expiry = end
            _ = await signedIn(setup)
            setup.archive.clear()
            let (engine, _) = await setup.launch()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.sessionExpiresAt == end)
            #expect(setup.archive.seen == [])
        }
    }

    /// The places belong to the account: somebody else signing in leaves them for it (#916), also with the recordings off.
    @Test func anotherAccountLeavesThePlacesAlsoWithTheRecordingsOff() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let shown = try await playing("a", setup, engine, recorder)
            #expect(await run(.report(.closed, streamID: shown.streamID, position: 900, duration: 5_400), engine, recorder) == nil)
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(setup.install.fakes.settings.value(RecordingsKey.resume) != nil)
            // Signs in over the account already there, with no sign-out.
            setup.install.fakes.validator.answer("B", .success(FakeAccountValidator.info(userID: 22)))
            setup.install.api.answer("B", .success(Self.courses))
            #expect(engine.submit(.completeLogin(callbackURL: EngineCoursesTests().loginCallback("B"), cookies: [])) == .ok)
            await untilSnapshot(engine, recorder) { $0.account.userID == 22 }
            await engine.settleRecordings()
            #expect(setup.install.fakes.settings.value(RecordingsKey.resume) != nil)
        }
    }

    // MARK: The refresh after a sync (#187, #188)

    private func endRun(_ engine: BeepbarEngine, _ trigger: RunTrigger) async {
        let events = await engine.refreshRecordings(after: .completed(conflicts: 0, failures: 0), trigger: trigger)
        await engine.publish([.recordings] + events, rejection: nil)
    }

    enum AlsoWants: CaseIterable { case nobody, manualSync, page }

    @Test(arguments: AlsoWants.allCases) func theRefreshAfterASyncCanBeDroppedUnlessSomeoneElseWantsIt(also: AlsoWants) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.install.fakes.clock.advance(by: 3_600)
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("d", day: 4)]))
            let gate = PlainGate()
            setup.archive.holdLists(gate)
            setup.archive.clear()
            await endRun(engine, .automatic)
            #expect(engine.snapshot().recordings.isRefreshingAfterSync)
            await setup.archive.wait(for: "list \(Self.key.courseCode)")
            if also == .manualSync { await endRun(engine, .manual) }
            // Asked by a page after the sync asked for it.
            if also == .page { #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil) }
            #expect(await run(.cancelSyncRefresh, engine, recorder) == nil)
            #expect(engine.snapshot().recordings.isRefreshingAfterSync == (also == .manualSync))
            setup.archive.holdLists(nil)
            gate.open()
            await engine.settleRecordings()
            let after = engine.snapshot()
            #expect(!after.recordings.isRefreshingAfterSync && after.recordings.listings[Self.key]?.isLoading == false)
            #expect((after.recordings.listings[Self.key]?.recordings?.count == 2) == (also != .nobody))
            // Only the manual sync is still owed the news.
            #expect(after.notifications.items.isEmpty == (also != .manualSync))
        }
    }

    // MARK: One lookup per lecture

    @Test func aSecondPlayOfTheSameLectureJoinsTheRunningLookup() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let gate = PlainGate()
            setup.archive.holdStreams(gate)
            setup.archive.answerStream(.success(Self.stream()))
            setup.archive.answerStream(.success(Self.stream("two")))
            setup.archive.clear()
            let play = RecordingsCommand.play(lessonID: Self.identity("a"), courseID: 1)
            #expect(await run(play, engine, recorder) == nil)
            await setup.archive.wait(for: "stream a")
            #expect(await run(play, engine, recorder) == nil)
            setup.archive.holdStreams(nil)
            gate.open()
            await until(engine, recorder) { $0.playback?.phase == .ready }
            await engine.settleRecordings()
            #expect(setup.archive.seen.filter { $0.hasPrefix("stream") || $0.hasPrefix("recover") } == ["stream a"])
        }
    }
}
