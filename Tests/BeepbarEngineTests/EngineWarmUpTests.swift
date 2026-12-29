import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

extension BeepbarEngine {
    fileprivate var warmClose: Task<Void, Never>? { recordingsRuntime.warm.close }
    fileprivate var dwell: Task<Void, Never>? { recordingsRuntime.warm.dwell }
    fileprivate var expiry: Task<Void, Never>? { recordingsRuntime.warm.expiry }
    fileprivate func forgetRecordingsBrowser() { closeRecordingsBrowser() }
}

/// The quiet work ahead of a Play: the warm browser, the Webex ticket, the prepared lecture and the lookup of an added
/// lesson. Ported from `BrowserWarmUpTests`, `PlaybackPrepareTests` and the #289 tests of the Mac's controller.
extension EngineRecordingsTests {
    private static let warmSignal = RecordingsCommand.warmUp(.menuOpened, appIsActive: true, pageIsVisible: false)

    /// A signal publishes nothing of its own: the wait says when it has been handled, the settle when its job ended.
    private func signal(_ command: RecordingsCommand, _ engine: BeepbarEngine, _ recorder: EventRecorder) async {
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

    private func quietly(_ body: (Setup, BeepbarEngine, EventRecorder) async throws -> Void) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.clear()
            try await body(setup, engine, recorder)
            await engine.stopRecordings()
        }
    }

    // MARK: Warm-up

    @Test func aSignalOpensTheArchiveAndKeepsTheBrowserForTheIdleWindow() async throws {
        try await quietly { setup, engine, recorder in
            await signal(Self.warmSignal, engine, recorder)
            #expect(setup.archive.seen == ["open SSO", "warm", "profile", "renew", "warm"], "the ticket is renewed, then back on the archive")
            // A second signal only moves the close out.
            setup.install.fakes.clock.advance(by: 300)
            setup.archive.clear()
            await signal(Self.warmSignal, engine, recorder)
            #expect(setup.archive.seen == [])
            let close = try #require(await engine.warmClose)
            setup.install.fakes.clock.advance(by: BrowserWarmPolicy.defaultIdleWindow)
            await close.value
            await engine.settleRecordings()
            #expect(setup.archive.seen == ["close"])
            #expect(engine.snapshot().recordings.access == .ready)
        }
    }

    @Test func anIdleWarmBrowserRenewsATicketThatHasAged() async throws {
        try await quietly { setup, engine, recorder in
            await signal(Self.warmSignal, engine, recorder)
            setup.archive.clear()
            setup.install.fakes.clock.advance(by: WebexTicketWarmPolicy.freshWindow)
            await signal(Self.warmSignal, engine, recorder)
            #expect(setup.archive.seen == ["warm", "renew", "warm"])
        }
    }

    @Test func aPlayUsesTheWarmBrowser() async throws {
        try await quietly { setup, engine, recorder in
            await signal(Self.warmSignal, engine, recorder)
            setup.archive.clear()
            _ = try await playing("a", setup, engine, recorder)
            #expect(setup.archive.seen == ["stream a with email"], "no other browser, the email already known, and it stays")
        }
    }

    @Test func aPlayDuringAWarmUpWaitsAndNeitherIsCancelled() async throws {
        try await quietly { setup, engine, recorder in
            let gate = PlainGate()
            setup.archive.holdWarm(gate)
            #expect(engine.submit(.recordings(Self.warmSignal)) == .ok)
            await setup.archive.wait(for: "warm")
            setup.archive.answerStream(.success(Self.stream()))
            #expect(engine.submit(.recordings(.play(lessonID: Self.identity("a"), courseID: 1))) == .ok)
            await until(engine, recorder) { $0.playback?.phase == .opening }
            gate.open()
            await until(engine, recorder) { $0.playback?.phase == .ready }
            await engine.settleRecordings()
            #expect(setup.archive.seen.filter { $0.hasPrefix("stream a") || $0 == "renew" } == ["renew", "stream a with email"])
        }
    }

    @Test func lowPowerModeAndMeteredNetworksDoNotWarm() async throws {
        try await quietly { setup, engine, recorder in
            setup.install.fakes.power.set(lowPower: true)
            await signal(Self.warmSignal, engine, recorder)
            setup.install.fakes.power.set(lowPower: false)
            for (reachable, constraint): (Bool, NetworkConstraint) in [(true, .hotspot), (true, .lowDataMode), (true, .metered), (false, .none)] {
                setup.install.fakes.network.update(reachable: reachable, constraint: constraint)
                await signal(Self.warmSignal, engine, recorder)
            }
            #expect(setup.archive.seen == [])
        }
    }

    @Test func aWakeCountsOnlyWhileTheAppIsBeingUsed() async throws {
        try await quietly { setup, engine, recorder in
            await signal(.warmUp(.wake, appIsActive: false, pageIsVisible: false), engine, recorder)
            #expect(setup.archive.seen == [])
            await signal(.warmUp(.wake, appIsActive: false, pageIsVisible: true), engine, recorder)
            #expect(setup.archive.seen.first == "open SSO")
        }
    }

    @Test func aSessionThatNeedsTheUserStopsWarmingSilently() async throws {
        try await quietly { setup, engine, recorder in
            setup.archive.answerWarm(.failure(RecmanBrowserError.needsSignIn))
            await signal(Self.warmSignal, engine, recorder)
            #expect(setup.archive.seen == ["open SSO", "warm", "close"])
            #expect(engine.snapshot().recordings.access == .ready, "the sign-in is the student's next Play")
            setup.archive.clear()
            setup.install.fakes.clock.advance(by: 10 * BrowserWarmPolicy.failureCooldown)
            await signal(Self.warmSignal, engine, recorder)
            #expect(setup.archive.seen == [])
        }
    }

    @Test func anUnavailablePolimiOnlyPausesWarming() async throws {
        try await quietly { setup, engine, recorder in
            setup.archive.answerWarm(.failure(RecmanBrowserError.unavailable))
            await signal(Self.warmSignal, engine, recorder)
            setup.archive.clear()
            await signal(Self.warmSignal, engine, recorder)
            #expect(setup.archive.seen == [])
            setup.install.fakes.clock.advance(by: BrowserWarmPolicy.failureCooldown)
            setup.archive.answerWarm(.success(()))
            await signal(Self.warmSignal, engine, recorder)
            #expect(setup.archive.seen.first == "open SSO")
        }
    }

    @Test func withoutASavedSessionNothingOpens() async throws {
        try await quietly { setup, engine, recorder in
            setup.session.value = nil
            await signal(Self.warmSignal, engine, recorder)
            #expect(setup.archive.seen == [])
        }
    }

    @Test func turningRecordingsOffClosesTheWarmBrowser() async throws {
        try await quietly { setup, engine, recorder in
            await signal(Self.warmSignal, engine, recorder)
            setup.archive.clear()
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(setup.archive.seen == ["close"])
            #expect(await engine.warmClose == nil)
            await signal(Self.warmSignal, engine, recorder)
            #expect(setup.archive.seen == ["close"])
        }
    }

    // MARK: Prepared lecture

    /// The pointer rests until the dwell is over.
    private func rest(on id: String, _ setup: Setup, _ engine: BeepbarEngine, _ recorder: EventRecorder) async throws {
        await signal(.intent(.hover, lessonID: Self.identity(id)), engine, recorder)
        let dwell = try #require(await engine.dwell)
        setup.install.fakes.clock.advance(by: PlaybackPreparePolicy.defaultDwell)
        await dwell.value
        await engine.settleRecordings()
    }

    @Test func aPointerThatLeavesBeforeTheDwellPreparesNothing() async throws {
        try await quietly { setup, engine, recorder in
            await signal(.intent(.hover, lessonID: Self.identity("a")), engine, recorder)
            let dwell = try #require(await engine.dwell)
            await signal(.intent(.hover, lessonID: nil), engine, recorder)
            await dwell.value
            setup.install.fakes.clock.advance(by: 1)
            await engine.settleRecordings()
            #expect(setup.archive.seen == [])
        }
    }

    @Test func aRestingPointerPreparesTheLectureWithoutPlayingOrMarkingIt() async throws {
        try await quietly { setup, engine, recorder in
            let before = engine.snapshot().recordings
            try await rest(on: "a", setup, engine, recorder)
            let after = engine.snapshot().recordings
            #expect(setup.archive.seen == ["open SSO", "prepare a"])
            #expect(after.prepared == PreparedStream(lessonID: Self.identity("a"), stream: Self.stream("prepared").url, startAt: nil))
            #expect(after.playback == nil && after.progress == before.progress && after.listings == before.listings)
        }
    }

    @Test func aPlayOfThePreparedLectureUsesItWithoutAnotherLookup() async throws {
        try await quietly { setup, engine, recorder in
            await signal(.intent(.lecturePage, lessonID: Self.identity("a")), engine, recorder)
            setup.archive.clear()
            #expect(await run(.play(lessonID: Self.identity("a"), courseID: 1), engine, recorder) == nil)
            await until(engine, recorder) { $0.playback?.phase == .ready }
            await engine.settleRecordings()
            let state = engine.snapshot().recordings
            #expect(state.playback?.stream == Self.stream("prepared").url && state.prepared == nil)
            #expect(setup.archive.seen == [])
        }
    }

    /// `recordings play --at`: the prepared stream still serves, from the asked place.
    @Test func aPlayFromAGivenPlaceUsesThePreparedStream() async throws {
        try await quietly { setup, engine, recorder in
            await signal(.intent(.lecturePage, lessonID: Self.identity("a")), engine, recorder)
            setup.archive.clear()
            _ = await engine.play(Self.identity("a"), courseID: 1, startAt: 120)
            await engine.settleRecordings()
            let playback = try #require(engine.snapshot().recordings.playback)
            #expect(playback.stream == Self.stream("prepared").url && playback.startAt == 120)
            #expect(setup.archive.seen == [])
        }
    }

    @Test func aPlayJoinsThePrepareInFlightInsteadOfRestartingIt() async throws {
        try await quietly { setup, engine, recorder in
            let gate = PlainGate()
            setup.archive.holdPrepare(gate)
            #expect(engine.submit(.recordings(.intent(.lecturePage, lessonID: Self.identity("a")))) == .ok)
            await setup.archive.wait(for: "prepare a")
            #expect(engine.submit(.recordings(.play(lessonID: Self.identity("a"), courseID: 1))) == .ok)
            await until(engine, recorder) { $0.playback?.phase == .opening }
            gate.open()
            await until(engine, recorder) { $0.playback?.phase == .ready }
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.playback?.stream == Self.stream("prepared").url)
            #expect(!setup.archive.seen.contains { $0.hasPrefix("stream a") })
        }
    }

    @Test func aPlayOfAnotherLectureStopsThePrepareAndLooksUpItsOwn() async throws {
        try await quietly { setup, engine, recorder in
            let gate = PlainGate()
            setup.archive.holdPrepare(gate)
            #expect(engine.submit(.recordings(.intent(.lecturePage, lessonID: Self.identity("a")))) == .ok)
            await setup.archive.wait(for: "prepare a")
            setup.archive.answerStream(.success(Self.stream()))
            #expect(engine.submit(.recordings(.play(lessonID: Self.identity("b"), courseID: 1))) == .ok)
            await until(engine, recorder) { $0.playback?.phase == .opening }
            gate.open()
            await until(engine, recorder) { $0.playback?.phase == .ready }
            await engine.settleRecordings()
            let state = engine.snapshot().recordings
            #expect(state.playback?.stream == Self.stream().url && state.prepared == nil)
        }
    }

    @Test func hoversAreRateLimitedAndTheSameLectureIsNotPreparedTwice() async throws {
        try await quietly { setup, engine, recorder in
            try await rest(on: "a", setup, engine, recorder)
            setup.archive.clear()
            try await rest(on: "b", setup, engine, recorder)
            try await rest(on: "a", setup, engine, recorder)
            #expect(setup.archive.seen == [])
            setup.install.fakes.clock.advance(by: PlaybackPreparePolicy.defaultMinimumInterval)
            try await rest(on: "b", setup, engine, recorder)
            #expect(setup.archive.seen == ["prepare b"])
            #expect(engine.snapshot().recordings.prepared?.lessonID == Self.identity("b"), "one at a time")
        }
    }

    @Test func aPreparationExpiresAfterItsTimeToLive() async throws {
        try await quietly { setup, engine, recorder in
            try await rest(on: "a", setup, engine, recorder)
            let expiry = try #require(await engine.expiry)
            setup.install.fakes.clock.advance(by: PlaybackPreparePolicy.defaultTimeToLive)
            await expiry.value
            #expect(engine.snapshot().recordings.prepared == nil)
        }
    }

    @Test func theGateOfTheWarmUpAppliesToAPreparation() async throws {
        try await quietly { setup, engine, recorder in
            setup.install.fakes.network.update(reachable: true, constraint: .hotspot)
            await signal(.intent(.lecturePage, lessonID: Self.identity("a")), engine, recorder)
            #expect(setup.archive.seen == [])
        }
    }

    @Test func aFailedPrepareIsSilent() async throws {
        try await quietly { setup, engine, recorder in
            setup.archive.answerPrepare(.failure(RecmanBrowserError.needsEmail))
            let before = engine.snapshot().recordings
            await signal(.intent(.lecturePage, lessonID: Self.identity("a")), engine, recorder)
            #expect(engine.snapshot().recordings == before)
        }
    }

    @Test func turningRecordingsOffDropsThePreparation() async throws {
        try await quietly { setup, engine, recorder in
            try await rest(on: "a", setup, engine, recorder)
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.prepared == nil)
            #expect(await engine.expiry == nil)
        }
    }

    // MARK: A lesson added by link

    private static let webexLink = "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=fedcba9876543210fedcba9876543210"

    @Test func anAddedLessonGetsItsDateAndLengthQuietly() async throws {
        try await quietly { setup, engine, recorder in
            let recorded = Date(timeIntervalSince1970: 1_793_717_389)
            setup.archive.answerQuiet(.success(RecordingStream(url: Self.stream().url, title: "Webex name", duration: 8_402, recordedAt: recorded)))
            #expect(await run(.addLesson(link: Self.webexLink, title: "", courseID: 1), engine, recorder) == nil)
            await engine.settleRecordings()
            let lesson = try #require(engine.snapshot().recordings.added.lessons.first)
            #expect(lesson.recording.recordedAt == recorded && lesson.title == "")
            #expect(setup.archive.seen == ["open SSO", "quiet", "close"])
        }
    }

    @Test func aPlayNeverWaitsForTheLookupOfAnAddedLesson() async throws {
        try await quietly { setup, engine, recorder in
            let gate = PlainGate()
            setup.archive.holdQuiet(gate)
            #expect(engine.submit(.recordings(.addLesson(link: Self.webexLink, title: "", courseID: 1))) == .ok)
            await setup.archive.wait(for: "quiet")
            setup.archive.answerStream(.success(Self.stream()))
            #expect(engine.submit(.recordings(.play(lessonID: Self.identity("a"), courseID: 1))) == .ok)
            await until(engine, recorder) { $0.playback?.phase == .opening }
            gate.open()
            await until(engine, recorder) { $0.playback?.phase == .ready }
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.playback?.stream == Self.stream().url)
        }
    }
}
