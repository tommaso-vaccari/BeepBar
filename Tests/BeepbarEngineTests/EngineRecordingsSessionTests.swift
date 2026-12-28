import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

extension BeepbarEngine {
    fileprivate var holdsSignInCookies: Bool { recordingsRuntime.candidate != nil }
    fileprivate var signInCookies: [HTTPCookie] { recordingsRuntime.candidate?.cookies ?? [] }
}

/// The Polimi session: the cookies of the WeBeep sign-in (4.0.x, #234), the saved file, the address for Webex and what
/// goes with the account. Ported from the Mac's controller tests (#488).
extension EngineRecordingsTests {
    private static let typed = PolimiEmail("mario.rossi@polimi.it")!

    private func offer(_ engine: BeepbarEngine, _ recorder: EventRecorder, _ name: String = "WEBEEP") async {
        #expect(await run(.offerSession(cookies: [Self.cookie(name)], owner: 1), engine, recorder) == nil)
        await engine.settleRecordings()
    }

    private func refresh(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
        await engine.settleRecordings()
    }

    private func synced(_ engine: BeepbarEngine) async {
        let events = await engine.refreshRecordings(after: .completed(conflicts: 0, failures: 0), trigger: .manual)
        await engine.publish(events, rejection: nil)
        await engine.settleRecordings()
    }

    private func signIn(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        #expect(await run(.signIn, engine, recorder) == nil)
        await engine.settleRecordings()
    }

    private func connect(_ token: String, userID: Int, _ setup: Setup, _ engine: BeepbarEngine, cookies: [EngineCookie] = []) {
        setup.install.api.answer(token, userID: userID, .success(Self.courses))
        setup.install.fakes.validator.answer(token, .success(FakeAccountValidator.info(userID: userID)))
        #expect(engine.submit(.completeLogin(callbackURL: EngineCoursesTests().loginCallback(token), cookies: cookies)) == .ok)
    }

    /// Until the engine holds that account, then its course list, as the host asks for it.
    private func switched(to userID: Int, _ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        await connected(userID, engine, recorder)
        await EngineCoursesTests().refreshAgain(engine, recorder)
        await engine.settleRecordings()
    }

    private func connected(_ userID: Int, _ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        await untilSnapshot(engine, recorder) { $0.account.userID == userID }
    }

    private func opened(_ setup: Setup) -> [String] { setup.archive.seen.filter { $0.hasPrefix("open") } }

    private func session(owner: Int = 1, email: String? = nil, _ setup: Setup) throws -> Data {
        try RecmanSessionCodec.encode([Self.cookie("SSO")], ownerUserID: owner, email: email, now: setup.install.fakes.clock.now())
    }

    private func saved(_ setup: Setup) throws -> RecmanSessionCodec.Snapshot? {
        try setup.session.value.map { try RecmanSessionCodec.decode($0, now: setup.install.fakes.clock.now()) }
    }

    // MARK: The WeBeep sign-in's cookies

    /// Nothing is written when they are offered: the file is made only after the archive was entered with them.
    @Test func theSignInsCookiesAreSavedOnlyOnceTheArchiveOpens() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch()
            await offer(engine, recorder)
            #expect(setup.session.value == nil && setup.archive.seen.isEmpty)
            await refresh(engine, recorder)
            #expect(opened(setup) == ["open WEBEEP"] && !setup.archive.seen.contains("signIn"), "no sign-in was needed")
            let file = try #require(try saved(setup))
            #expect(file.ownerUserID == 1)
        }
    }

    /// Cookies that do not open the archive are not tried again and nothing is written; who never had a session is not
    /// told it expired.
    @Test(arguments: [false, true]) func refusedCookiesWithoutAUsableFileAskForTheSignIn(anotherAccountsFile: Bool) async throws {
        try await with { setup in
            if anotherAccountsFile { setup.session.value = try session(owner: 2, setup) }
            setup.archive.answer(Self.key, .failure(.needsSignIn))
            let (engine, recorder) = await setup.launch()
            await offer(engine, recorder)
            await synced(engine)
            #expect(engine.snapshot().recordings.access == .needsSignIn && opened(setup) == ["open WEBEEP"])
            #expect(setup.session.value == nil && engine.snapshot().notifications.items.isEmpty)
            setup.archive.answer(Self.key, .success([]))
            await signIn(engine, recorder)
            #expect(opened(setup) == ["open WEBEEP", "open "], "the sign-in the student asks for starts with no cookies")
        }
    }

    /// One use, whatever comes of the opening: cookies that keep failing the same way are not offered to every sync.
    @Test func theCookiesAreUsedOnceWhateverTheArchiveAnswers() async throws {
        try await with { setup in
            setup.archive.answer(Self.key, .failure(.unrecognized))
            let (engine, recorder) = await setup.launch()
            await offer(engine, recorder)
            await refresh(engine, recorder)
            #expect(await !engine.holdsSignInCookies)
            await refresh(engine, recorder)
            #expect(opened(setup) == ["open WEBEEP"] && engine.snapshot().recordings.access == .needsSignIn)
        }
    }

    @Test func theSignInTakesTheCookiesOnce() async throws {
        try await with { setup in
            setup.archive.answerSignIn(.failure(CancellationError()))
            let (engine, recorder) = await setup.launch()
            await offer(engine, recorder)
            await signIn(engine, recorder)
            await signIn(engine, recorder)
            #expect(opened(setup) == ["open WEBEEP", "open "])
        }
    }

    @Test func aSyncEntersWithCookiesThatCameAfterAnEmptyFirstCheck() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch()
            await synced(engine)
            #expect(engine.snapshot().recordings.access == .needsSignIn)
            await offer(engine, recorder)
            await synced(engine)
            #expect(engine.snapshot().recordings.access == .ready && opened(setup) == ["open WEBEEP"])
        }
    }

    /// The file then holds a session at least as new, so cookies that came while it was in use are dropped.
    @Test func aSavedSessionRetiresCookiesThatCameWhileItWasInUse() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let gate = PlainGate()
            setup.archive.holdLists(gate)
            setup.archive.clear()
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await setup.archive.wait(for: "list 058167")
            #expect(await run(.offerSession(cookies: [Self.cookie("LATE")], owner: 1), engine, recorder) == nil)
            gate.open()
            await engine.settleRecordings()
            await refresh(engine, recorder)
            #expect(opened(setup) == ["open SSO", "open SSO"], "\(setup.archive.seen)")
        }
    }

    @Test func anotherAccountNeverGetsTheCookiesOfTheOneBefore() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            await offer(engine, recorder, "OLD")
            setup.archive.clear()
            connect("B", userID: 22, setup, engine)
            await switched(to: 22, engine, recorder)
            await refresh(engine, recorder)
            #expect(opened(setup).isEmpty && engine.snapshot().recordings.access == .needsSignIn)
        }
    }

    /// The host hands them over as soon as the new account is connected: they survive the change of account.
    @Test func theNewAccountsCookiesSurviveTheAccountChange() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            connect("B", userID: 22, setup, engine)
            await connected(22, engine, recorder)
            #expect(engine.submit(.recordings(.offerSession(cookies: [Self.cookie("NEW")], owner: 22))) == .ok)
            await switched(to: 22, engine, recorder)
            await engine.settleRecordings()
            setup.archive.clear()
            await refresh(engine, recorder)
            #expect(opened(setup) == ["open NEW"], "\(setup.archive.seen)")
        }
    }

    // MARK: Only the archive vouches for the sign-in's cookies

    private static let lessonLink = "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/0123456789abcdef0123456789abcdef"

    private func savedNames(_ setup: Setup) throws -> [String]? { try saved(setup)?.cookies.map(\.name) }

    /// A valid saved session, then the cookies of a new WeBeep sign-in, not yet tried.
    private func offeredOverASavedSession(_ setup: Setup) async throws -> (BeepbarEngine, EventRecorder) {
        setup.session.value = try session(setup)
        let (engine, recorder) = await setup.launch()
        await offer(engine, recorder)
        setup.archive.answerStream(.success(Self.stream()))
        return (engine, recorder)
    }

    private func addedLesson(_ engine: BeepbarEngine, _ recorder: EventRecorder) async throws -> String {
        #expect(await run(.addLesson(link: Self.lessonLink, title: "Ospite", courseID: nil), engine, recorder) == nil)
        await engine.settleRecordings()
        return RecordingsStudyState.identity(try #require(engine.snapshot().recordings.added.lessons.first).recording)
    }

    /// Webex alone plays a lesson added by its link: that is no proof that the archive takes the cookies.
    @Test(arguments: [RecmanBrowserError.needsSignIn, .unavailable])
    func aLessonAddedByLinkDoesNotSaveCookiesTheArchiveHasNotAccepted(_ refusal: RecmanBrowserError) async throws {
        try await with { setup in
            let (engine, recorder) = try await offeredOverASavedSession(setup)
            let lesson = try await addedLesson(engine, recorder)
            setup.archive.answerWarm(.failure(refusal))
            #expect(await run(.play(lessonID: lesson, courseID: nil), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.playback?.phase == .ready && engine.snapshot().recordings.access == .ready)
            #expect(setup.session.writes == 0)
            let names = try savedNames(setup)
            #expect(names == ["SSO"])
        }
    }

    /// #905: with no other session, the refusal is also the answer for the pages: the video goes on, the sign-in is asked.
    @Test(arguments: [false, true]) func refusedOnlyCookiesAskForTheSignInWhileTheLessonPlays(anotherAccountsFile: Bool) async throws {
        try await with { setup in
            if anotherAccountsFile { setup.session.value = try session(owner: 2, setup) }
            let (engine, recorder) = await setup.launch()
            await offer(engine, recorder)
            let lesson = try await addedLesson(engine, recorder)
            setup.archive.answerStream(.success(Self.stream()))
            setup.archive.answerWarm(.failure(RecmanBrowserError.needsSignIn))
            #expect(await run(.play(lessonID: lesson, courseID: nil), engine, recorder) == nil)
            await engine.settleRecordings()
            let recordings = engine.snapshot().recordings
            #expect(recordings.playback?.phase == .ready && recordings.playback?.stream != nil, "the video goes on")
            #expect(recordings.access == .needsSignIn && setup.session.writes == 0)
        }
    }

    /// Cookies of a sign-in made while the refused ones were being tried are still to be tried.
    @Test func cookiesThatCameDuringARefusedWarmUpKeepTheAccess() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch()
            await offer(engine, recorder)
            let lesson = try await addedLesson(engine, recorder)
            let gate = PlainGate()
            setup.archive.holdWarm(gate)
            setup.archive.answerStream(.success(Self.stream()))
            setup.archive.answerWarm(.failure(RecmanBrowserError.needsSignIn))
            #expect(await run(.play(lessonID: lesson, courseID: nil), engine, recorder) == nil)
            await setup.archive.wait(for: "warm")
            #expect(await run(.offerSession(cookies: [Self.cookie("NEWER")], owner: 1), engine, recorder) == nil)
            gate.open()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.access == .ready && setup.session.writes == 0)
            #expect(await engine.signInCookies.map(\.name) == ["NEWER"])
        }
    }

    @Test func aLessonAddedByLinkSavesTheCookiesOnlyAfterTheArchiveAcceptedThem() async throws {
        try await with { setup in
            let (engine, recorder) = try await offeredOverASavedSession(setup)
            let lesson = try await addedLesson(engine, recorder)
            let gate = PlainGate()
            setup.archive.holdWarm(gate)
            #expect(await run(.play(lessonID: lesson, courseID: nil), engine, recorder) == nil)
            await setup.archive.wait(for: "warm")
            #expect(engine.snapshot().recordings.playback?.phase == .ready, "the video does not wait for the archive")
            #expect(setup.session.writes == 0)
            gate.open()
            await engine.settleRecordings()
            let names = try savedNames(setup)
            #expect(names == ["WEBEEP"])
        }
    }

    /// The same for a lecture whose player is already known.
    @Test(arguments: [false, true]) func aKnownPlayerDoesNotVouchForTheCookies(archiveAccepts: Bool) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.findLink(lessonID: Self.identity("a")), engine, recorder) == nil)
            await engine.settleRecordings()
            await offer(engine, recorder)
            setup.archive.clear()
            setup.archive.answerStream(.success(Self.stream()))
            if !archiveAccepts { setup.archive.answerWarm(.failure(RecmanBrowserError.needsSignIn)) }
            let writes = setup.session.writes
            #expect(await run(.play(lessonID: Self.identity("a"), courseID: 1), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(setup.archive.seen.contains("recover a"), "\(setup.archive.seen)")
            let names = try savedNames(setup)
            #expect(names == [archiveAccepts ? "WEBEEP" : "SSO"])
            #expect(setup.session.writes == writes + (archiveAccepts ? 1 : 0))
        }
    }

    @Test func cookiesStillBeingCheckedAreDroppedWithTheirAccount() async throws {
        try await with { setup in
            let (engine, recorder) = try await offeredOverASavedSession(setup)
            let lesson = try await addedLesson(engine, recorder)
            let gate = PlainGate()
            setup.archive.holdWarm(gate)
            #expect(await run(.play(lessonID: lesson, courseID: nil), engine, recorder) == nil)
            await setup.archive.wait(for: "warm")
            connect("B", userID: 22, setup, engine)
            await connected(22, engine, recorder)
            gate.open()
            await engine.settleRecordings()
            #expect(setup.session.writes == 0)
        }
    }

    // MARK: A link with refused sign-in cookies

    private func signedInWithNewCookies(_ setup: Setup) async -> (BeepbarEngine, EventRecorder) {
        let (engine, recorder) = await signedIn(setup)
        await offer(engine, recorder)
        setup.archive.clear()
        return (engine, recorder)
    }

    @Test func aLinkTriesTheSavedSessionWhenTheSignInsCookiesAreRefused() async throws {
        try await with { setup in
            let (engine, recorder) = await signedInWithNewCookies(setup)
            setup.archive.answerLinkOnce(.failure(RecmanBrowserError.needsSignIn))
            #expect(await run(.findLink(lessonID: Self.identity("a")), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(opened(setup) == ["open WEBEEP", "open SSO"], "\(setup.archive.seen)")
            #expect(engine.snapshot().recordings.link?.url == Self.playerLink && engine.snapshot().recordings.access == .ready)
            let names = try savedNames(setup)
            #expect(names == ["SSO"])
        }
    }

    @Test func aLinkRefusedWithBothSessionsAsksForTheSignIn() async throws {
        try await with { setup in
            let (engine, recorder) = await signedInWithNewCookies(setup)
            setup.archive.answerLink(.failure(RecmanBrowserError.needsSignIn))
            let writes = setup.session.writes
            #expect(await run(.findLink(lessonID: Self.identity("a")), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(opened(setup) == ["open WEBEEP", "open SSO"], "\(setup.archive.seen)")
            let recordings = engine.snapshot().recordings
            #expect(recordings.access == .needsSignIn && recordings.link?.url == nil && recordings.link?.problem != nil)
            #expect(setup.session.writes == writes)
        }
    }

    @Test func aRefusedLinkIsNotRetriedForAnotherAccount() async throws {
        try await with { setup in
            let (engine, recorder) = await signedInWithNewCookies(setup)
            let gate = PlainGate()
            setup.archive.holdLinks(gate)
            setup.archive.answerLinkOnce(.failure(RecmanBrowserError.needsSignIn))
            #expect(engine.submit(.recordings(.findLink(lessonID: Self.identity("a")))) == .ok)
            await setup.archive.wait(for: "link a")
            connect("B", userID: 22, setup, engine)
            await connected(22, engine, recorder)
            gate.open()
            await engine.settleRecordings()
            #expect(opened(setup) == ["open WEBEEP"], "\(setup.archive.seen)")
        }
    }

    // MARK: Cookies that come with the sign-in itself (#849)

    private static func windowCookie(_ name: String, domain: String = ".polimi.it", expiresAt: Date? = nil) -> EngineCookie {
        EngineCookie(name: name, value: "synthetic", domain: domain, expiresAt: expiresAt, isHTTPOnly: true)
    }

    /// As when the host offers them after it: also in place of the account before, whose own cookies go.
    @Test func theCookiesOfASignInOpenTheArchiveOfItsAccount() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            await offer(engine, recorder, "OLD")
            let cookies = [Self.windowCookie("NEW"), Self.windowCookie("TRACKER", domain: "evilpolimi.it"), Self.windowCookie("DEAD", expiresAt: .distantPast)]
            connect("B", userID: 22, setup, engine, cookies: cookies)
            await connected(22, engine, recorder)
            let held = await engine.signInCookies
            #expect(held.map(\.name) == ["NEW"] && held.allSatisfy { $0.isSecure && $0.isHTTPOnly })
            await switched(to: 22, engine, recorder)
            setup.archive.clear()
            await refresh(engine, recorder)
            #expect(opened(setup) == ["open NEW"], "\(setup.archive.seen)")
        }
    }

    /// The same account again, after its session was over: the page that asked for the sign-in goes on by itself.
    @Test func theCookiesOfASignInAnswerAPageThatAskedForOne() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch()
            #expect(await run(.setPagePresence(.visible), engine, recorder) == nil)
            await until(engine, recorder) { $0.access == .needsSignIn }
            connect("A2", userID: 1, setup, engine, cookies: [Self.windowCookie("NEW")])
            await until(engine, recorder) { $0.access == .ready }
        }
    }

    enum NothingToOffer: CaseIterable { case anotherUniversity, noCookies, refused, notSaved }

    @Test(arguments: NothingToOffer.allCases) func aSignInWithoutPolimiCookiesOffersNothing(_ why: NothingToOffer) async throws {
        try await with { setup in
            if why == .anotherUniversity { setup.install.fakes.settings.set(.string("unipd-stem"), for: EngineSettings.Key.moodleSite) }
            let (engine, recorder) = await setup.launch(refreshes: false)
            if why == .notSaved { setup.install.fakes.credentials.failNextSaves(true) }
            let answer: Result<WeBeepSiteInfo, any Error> = why == .refused ? .failure(WeBeepAPIError.invalidToken) : .success(FakeAccountValidator.info(userID: 1))
            setup.install.fakes.validator.answer("B", answer)
            let cookies = why == .noCookies ? [] : [Self.windowCookie("NEW")]
            #expect(engine.submit(.completeLogin(callbackURL: EngineCoursesTests().loginCallback("B"), cookies: cookies)) == .ok)
            await untilSnapshot(engine, recorder) { $0.signIn.attempts == 1 && !$0.account.isAuthenticating }
            #expect((engine.snapshot().signIn.succeeded == 1) == (why == .anotherUniversity || why == .noCookies))
            #expect(await !engine.holdsSignInCookies)
        }
    }

    @Test func aSupersededSignInOffersNothing() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch(refreshes: false)
            let validator = setup.install.fakes.validator
            validator.answer("A2", .success(FakeAccountValidator.info(userID: 1)), hold: true)
            #expect(engine.submit(.completeLogin(callbackURL: EngineCoursesTests().loginCallback("A2"), cookies: [Self.windowCookie("FIRST")])) == .ok)
            for await token in validator.started where token == "A2" { break }
            connect("B", userID: 22, setup, engine, cookies: [Self.windowCookie("SECOND")])
            await connected(22, engine, recorder)
            validator.release("A2")
            for await message in setup.install.fakes.log.messages where message.contains("stale login validation discarded") { break }
            #expect(await engine.signInCookies.map(\.name) == ["SECOND"])
            // Nor do they outlive the account they came with.
            #expect(engine.submit(.signOut) == .ok)
            await until(engine, recorder) { !$0.canForgetStudyData }
            #expect(await !engine.holdsSignInCookies)
        }
    }

    @Test func onlyLivePolimiCookiesOfASwitchedOnAccountAreKept() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch()
            let other = try #require(HTTPCookie(properties: [.name: "TRACKER", .value: "x", .domain: "evilpolimi.it", .path: "/"]))
            #expect(await run(.offerSession(cookies: [other], owner: 1), engine, recorder) == nil)
            #expect(await !engine.holdsSignInCookies)
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await offer(engine, recorder)
            #expect(await !engine.holdsSignInCookies)
        }
    }

    /// The default is on and is not a stored choice; a switch the student turned off stays off through a sign-out and
    /// the next sign-in, and the record of the announced expiry goes with the identity.
    @Test func aSwitchTurnedOffStaysOffAfterANewLogin() async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            let (engine, recorder) = await signedIn(setup)
            #expect(settings.value(RecordingsKey.enabled) == nil && settings.value(RecordingsKey.expiryNotice) != nil)
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            #expect(settings.value(RecordingsKey.expiryNotice) == nil)
            #expect(engine.submit(.signOut) == .ok)
            await until(engine, recorder) { !$0.canForgetStudyData }
            connect("A", userID: 1, setup, engine)
            await until(engine, recorder) { $0.canForgetStudyData }
            await offer(engine, recorder)
            #expect(engine.snapshot().recordings.access == .off && !engine.snapshot().recordings.isEnabled)
            #expect(await !engine.holdsSignInCookies)
        }
    }

    // MARK: The saved session

    /// A file that cannot be decoded (damage, a future version) goes; one that cannot be read right now is kept.
    @Test(arguments: [false, true]) func anUndecodableSessionIsDeletedButAnUnreadableOneIsKept(unreadable: Bool) async throws {
        try await with { setup in
            let junk = Data("junk".utf8)
            setup.session.value = unreadable ? try session(setup) : junk
            setup.session.isUnreadable = unreadable
            let before = setup.session.value
            let (engine, recorder) = await setup.launch()
            await refresh(engine, recorder)
            #expect(engine.snapshot().recordings.access == .needsSignIn && setup.archive.seen.isEmpty)
            #expect(setup.session.value == (unreadable ? before : nil))
        }
    }

    /// The next save keeps the address the file holds instead of writing over it with none.
    @Test func anUnreadableSessionKeepsItsAddressThroughTheNextSave() async throws {
        try await with { setup in
            setup.session.value = try session(email: Self.typed.value, setup)
            setup.session.isUnreadable = true
            let (engine, recorder) = await setup.launch()
            await refresh(engine, recorder)
            setup.session.isUnreadable = false
            await signIn(engine, recorder)
            let file = try #require(try saved(setup))
            #expect(file.email == Self.typed.value)
        }
    }

    @Test func droppingAnotherAccountsSessionForgetsItsAddedLessonsProgress() async throws {
        try await with { setup in
            var lesson = ManualWebexLesson(title: "Added", courseName: "", link: Self.playerLink, addedAt: Date(timeIntervalSince1970: 0))
            lesson.progress = RecordingWatchEntry(furthest: 0.5, completed: .manual)
            setup.install.fakes.settings.set(.data(try PropertyListEncoder().encode(ManualWebexLessons(lessons: [lesson]))), for: RecordingsKey.added(8))
            setup.session.value = try session(owner: 8, setup)
            let (engine, recorder) = await setup.launch()
            await refresh(engine, recorder)
            guard case .data(let data)? = setup.install.fakes.settings.value(RecordingsKey.added(8)) else { Issue.record("The list is gone"); return }
            #expect(try PropertyListDecoder().decode(ManualWebexLessons.self, from: data).lessons.first?.progress != lesson.progress)
        }
    }

    /// The account changes while the first read of the file is still going: its cookies open nothing (#97).
    @Test func aSessionReadThatEndsAfterAnAccountChangeOpensNothing() async throws {
        try await with { setup in
            setup.session.value = try session(setup)
            let (engine, recorder) = await setup.launch()
            let gate = DispatchSemaphore(value: 0)
            setup.session.holdNextRead(gate)
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            connect("B", userID: 22, setup, engine)
            await connected(22, engine, recorder)
            gate.signal()
            await engine.settleRecordings()
            #expect(setup.archive.seen.isEmpty && setup.session.value == nil)
        }
    }

    // MARK: The address for Webex

    /// An address typed before any session belongs to the account signed in then (4.0.x, #152).
    @Test func anAddressGoesWithItsAccount() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch()
            #expect(await run(.setEmail(Self.typed), engine, recorder) == nil)
            connect("B", userID: 22, setup, engine)
            await switched(to: 22, engine, recorder)
            await signIn(engine, recorder)
            #expect(engine.snapshot().recordings.email == nil)
            let file = try saved(setup)
            #expect(file?.ownerUserID == 22 && file?.email == nil)
        }
    }

    @Test func anAddressIsRefusedWhileNoAccountIsKnown() async throws {
        try await with { setup in
            let (engine, _) = await setup.launch(refreshes: false)
            #expect(engine.submit(.recordings(.setEmail(Self.typed))) == .state)
        }
    }

    // MARK: Data and privacy

    /// The save of the account before ends after the change: it neither writes nor retires the new account's cookies.
    @Test func anOldAccountsLateSaveLeavesTheNewAccountsCookies() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let (asked, answer) = (PlainGate(), PlainGate())
            setup.archive.holdCookies(asked: asked, answer: answer)
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await asked.wait()
            connect("B", userID: 22, setup, engine)
            await connected(22, engine, recorder)
            #expect(engine.submit(.recordings(.offerSession(cookies: [Self.cookie("NEW")], owner: 22))) == .ok)
            answer.open()
            await switched(to: 22, engine, recorder)
            let file = try saved(setup)
            #expect(file == nil)
            setup.archive.clear()
            await refresh(engine, recorder)
            #expect(opened(setup) == ["open NEW"], "\(setup.archive.seen)")
        }
    }

    /// Without a known account a session is never written: nothing could tell later whose it is.
    @Test func noSessionIsSavedWithoutAnOwner() async throws {
        try await with { setup in
            let gate = PlainGate()
            setup.archive.holdSignIn(gate)
            let (engine, recorder) = await setup.launch()
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await setup.archive.wait(for: "signIn")
            #expect(engine.submit(.signOut) == .ok)
            await until(engine, recorder) { $0.access == .off }
            gate.open()
            await engine.settleRecordings()
            #expect(setup.session.value == nil)
        }
    }

    @Test func forgettingStudyDataGrantsNoAccess() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch()
            #expect(await run(.setPagePresence(.visible), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.access == .needsSignIn)
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.access == .needsSignIn && setup.archive.seen.isEmpty)
        }
    }
}
