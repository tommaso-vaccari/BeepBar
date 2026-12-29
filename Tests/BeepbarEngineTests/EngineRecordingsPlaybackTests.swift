import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// Opening a lecture and getting its stream back. Ported from the Mac's controller tests (#488).
extension EngineRecordingsTests {
    private func lookups(_ setup: Setup) -> [String] { setup.archive.seen.filter { $0.hasPrefix("stream") || $0.hasPrefix("recover") } }

    private func press(_ id: String, _ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        #expect(await run(.play(lessonID: Self.identity(id), courseID: 1), engine, recorder) == nil)
    }

    private func ready(after old: UInt64, _ engine: BeepbarEngine, _ recorder: EventRecorder) async throws -> PlaybackSnapshot {
        await until(engine, recorder) { $0.playback?.phase == .ready && $0.playback?.streamID != old }
        await engine.settleRecordings()
        return try #require(engine.snapshot().recordings.playback)
    }

    // MARK: Which lecture opens

    /// Only the last choice opens: the stream of an earlier click never reaches the player (#194).
    @Test func onlyTheLatestPlayOpens() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let gate = PlainGate()
            setup.archive.holdStreams(gate)
            setup.archive.clear()
            await press("a", engine, recorder)
            await setup.archive.wait(for: "stream a")
            setup.archive.answerStream(.success(Self.stream("first")))
            setup.archive.answerStream(.success(Self.stream("second")))
            await press("b", engine, recorder)
            setup.archive.holdStreams(nil)
            gate.open()
            await until(engine, recorder) { $0.playback?.phase == .ready }
            await engine.settleRecordings()
            // The lookup for b starts once the one for a has ended, so each takes the answer in its turn.
            #expect(lookups(setup) == ["stream a", "stream b"])
            let shown = engine.snapshot().recordings.playback
            #expect(shown?.lessonID == Self.identity("b") && shown?.stream == Self.stream("second").url)
        }
    }

    @Test func aStreamFoundAfterSwitchingOffStartsNothing() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let gate = PlainGate()
            setup.archive.holdStreams(gate)
            setup.archive.answerStream(.success(Self.stream()))
            setup.archive.clear()
            await press("a", engine, recorder)
            await setup.archive.wait(for: "stream a")
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            gate.open()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.playback == nil)
        }
    }

    // MARK: The remembered player

    /// A second Play goes straight to Webex with the player found before; one Webex refuses is forgotten, one that was only
    /// unreachable is kept.
    @Test(arguments: [true, false]) func theRememberedPlayerIsKeptUnlessRefused(refused: Bool) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            _ = try await playing("a", setup, engine, recorder)
            _ = try await playing("b", setup, engine, recorder)
            setup.archive.clear()
            let failure: RecmanBrowserError = refused ? .playbackUnavailable : .unavailable
            setup.archive.answerStream(.failure(failure))
            await press("a", engine, recorder)
            await until(engine, recorder) { $0.playback?.phase != .opening }
            await engine.settleRecordings()
            #expect(lookups(setup) == ["recover a"])
            setup.archive.clear()
            _ = try await playing("b", setup, engine, recorder)
            _ = try await playing("a", setup, engine, recorder)
            #expect(lookups(setup) == ["recover b", refused ? "stream a" : "recover a"])
        }
    }

    /// A place kept for another account is never used (#488).
    @Test func thePlaceOfAnotherAccountIsNotResumed() async throws {
        try await with { setup in
            var points = RecordingResumePoints(owner: 99)
            _ = points.apply(.remember(900), for: Self.identity("a"))
            setup.install.fakes.settings.set(.data(try PropertyListEncoder().encode(points)), for: RecordingsKey.resume)
            let (engine, recorder) = await signedIn(setup)
            let shown = try await playing("a", setup, engine, recorder)
            #expect(shown.startAt == nil)
        }
    }

    // MARK: Recovery (#241)

    /// Plays «a», breaks it once and returns the fresh stream.
    private func recovered(_ setup: Setup, _ engine: BeepbarEngine, _ recorder: EventRecorder) async throws -> PlaybackSnapshot {
        let first = try await playing("a", setup, engine, recorder)
        setup.archive.answerStream(.success(Self.stream("two")))
        #expect(engine.submit(.recordings(.playbackFailed(.recoverable, streamID: first.streamID, position: 100))) == .ok)
        return try await ready(after: first.streamID, engine, recorder)
    }

    enum Interruption: CaseIterable {
        case playedAWhile, studentPaused, staleStart, pausedAtTheEnd, tooShort
        var startsANewEpisode: Bool { self == .playedAWhile || self == .studentPaused || self == .staleStart }
    }

    /// A new interruption gets its immediate attempt again; the same one waits its turn, so a stream that keeps dying still
    /// reaches the browser.
    @Test(arguments: Interruption.allCases) func aNewInterruptionIsAskedAtOnce(_ interruption: Interruption) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let second = try await recovered(setup, engine, recorder)
            func report(_ what: PlaybackReport, _ position: TimeInterval) async {
                #expect(await run(.report(what, streamID: second.streamID, position: position, duration: 5_400), engine, recorder) == nil)
            }
            await report(.playing, 100)
            switch interruption {
            case .playedAWhile: await report(.playing, 100 + RecordingStreamPolicy.stablePlayback)
            case .studentPaused: await report(.paused, 110)
            case .pausedAtTheEnd: await report(.paused, 5_399)
            case .tooShort: await report(.playing, 110)
            case .staleStart: break
            }
            setup.archive.answerStream(.success(Self.stream("three")))
            let cause: PlaybackFailureCause = interruption == .staleStart ? .stale : .recoverable
            #expect(await run(.playbackFailed(cause, streamID: second.streamID, position: 120), engine, recorder) == nil)
            if interruption.startsANewEpisode {
                _ = try await ready(after: second.streamID, engine, recorder)
            } else {
                #expect(engine.snapshot().recordings.playback?.phase == .recovering)
                // A dead player that fails again while waiting queues nothing more.
                #expect(await run(.playbackFailed(.recoverable, streamID: second.streamID, position: 120), engine, recorder) == nil)
                await setup.install.fakes.clock.waitForSleepers(1)
                setup.install.fakes.clock.advance(by: RecordingStreamPolicy.delays[1])
                _ = try await ready(after: second.streamID, engine, recorder)
                #expect(lookups(setup).filter { $0 == "recover a" }.count == 2)
            }
        }
    }

    @Test func anInterruptionThatLastsTooLongGoesToTheBrowser() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let second = try await recovered(setup, engine, recorder)
            setup.install.fakes.clock.advance(by: RecordingStreamPolicy.episodeTimeout)
            #expect(await run(.playbackFailed(.recoverable, streamID: second.streamID, position: 100), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.playback?.phase == .browser)
        }
    }

    /// Webex not answering while the fresh stream is looked up (a network coming back after a wake) is tried again.
    @Test func aLookupThatIsOfflineIsTriedAgain() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let first = try await playing("a", setup, engine, recorder)
            setup.archive.answerStream(.failure(RecmanBrowserError.unavailable))
            setup.archive.answerStream(.success(Self.stream("two")))
            #expect(engine.submit(.recordings(.playbackFailed(.recoverable, streamID: first.streamID, position: 640))) == .ok)
            await setup.install.fakes.clock.waitForSleepers(1)
            setup.install.fakes.clock.advance(by: RecordingStreamPolicy.delays[1])
            let again = try await ready(after: first.streamID, engine, recorder)
            #expect(again.startAt == 640)
        }
    }

    /// The recovery outlives the window, and afterwards no browser is left behind.
    @Test func aRecoveryWithTheWindowClosedFindsTheStreamAndLeavesNoBrowser() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let first = try await playing("a", setup, engine, recorder)
            #expect(await run(.setPagePresence(.visible), engine, recorder) == nil)
            #expect(await run(.setPagePresence(.closed), engine, recorder) == nil)
            await engine.settleRecordings()
            setup.archive.clear()
            setup.archive.answerStream(.success(Self.stream("two")))
            #expect(engine.submit(.recordings(.playbackFailed(.recoverable, streamID: first.streamID, position: 700))) == .ok)
            _ = try await ready(after: first.streamID, engine, recorder)
            await setup.archive.wait(for: "close")
        }
    }
}
