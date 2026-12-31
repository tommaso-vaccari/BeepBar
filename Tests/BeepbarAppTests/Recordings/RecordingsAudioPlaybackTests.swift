import BeepbarCore
import Foundation
import Testing
@testable import BeepbarApp
@testable import BeepbarEngine
import enum BeepbarApp.LiveAudioFailure

/// The Mac's enhanced audio pipeline (player code, #488) against a scripted engine: it answers Play and failure
/// reports with the playback snapshots the real engine would publish, so no archive, Webex or clock is involved.
@MainActor
struct RecordingsAudioPlaybackTests {
    /// What the pipeline's tests set up and read back.
    @MainActor final class World {
        var ffmpeg: URL?
        var liveSessions: [FakeLiveAudio] = []
        var liveSessionFails = false
        var holdLivePrepare = false
        var enhancersMade = 0
        var opened: [URL] = []
        var owner = 42
        let player = FakeRecordingPlayer()
    }

    private let world = World()
    private let defaults = MemoryCountingDefaults.isolated()
    private let link = ScriptedRecordingsLink()
    private let course = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!

    private let fakeFFmpegPath = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")

    private func playerLink(_ id: String) -> URL {
        URL(string: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=\(id)")!
    }

    private func recording(_ id: String) -> RecmanRecording {
        RecmanRecording(id: id, courseCode: course.courseCode, academicYear: course.academicYear, title: "Lezione \(id)",
                        recordedAt: Date(timeIntervalSince1970: 1_790_000_000), kind: "Lezione", duration: "90 min", size: nil,
                        previewURL: URL(string: "https://onlineservices.polimi.it/x?transfer_id=\(id)")!)
    }

    private func stream(_ id: String) -> RecordingStream {
        RecordingStream(url: URL(string: "https://nfg1wss.webex.com/nbr/\(id)/hls.m3u8")!, title: "Webex \(id)", duration: 6_000)
    }

    private func readyController() async -> RecordingsController {
        let world = world
        let controller = RecordingsController(
            engine: link, defaults: defaults, isAvailable: { true }, openURL: { world.opened.append($0) }, copy: { _ in },
            makePlayer: { world.player },
            makeAudioEnhancer: {
                world.enhancersMade += 1
                return AudioEnhancer(locateFFmpeg: { world.ffmpeg }, makeSession: { stream, ffmpeg, kind, onFailure in
                    struct NoPort: Error {}
                    if world.liveSessionFails { throw NoPort() }
                    let session = FakeLiveAudio(stream: stream, ffmpeg: ffmpeg, kind: kind, onFailure: onFailure)
                    session.holdPrepare = world.holdLivePrepare
                    world.liveSessions.append(session)
                    return session
                }, legacyCopies: nil)
            })
        link.start(owner: world.owner, lessons: ["audio", "other", "a", "b", "first", "second", "third"].map(recording), key: course)
        await link.settleRecordings()
        return controller
    }

    private func settle(_ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
        for _ in 0..<15_000 {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("never happened: \(comment)", sourceLocation: sourceLocation)
    }

    /// Lets every pending main-actor task run, before checking that something did *not* happen.
    private func drainTasks() async {
        for _ in 0..<100 { await Task.yield() }
    }

    private func cleanUp() {}

    // MARK: Enhanced audio

    private func playing(_ controller: RecordingsController, _ id: String) async -> RecmanRecording {
        let lecture = recording(id)
        link.streamResults[lecture.id] = [.success(stream(lecture.id))]
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        return lecture
    }

    /// The main path: "Audio migliorato" starts a live filter on the lecture's own stream with
    /// the ffmpeg found, and the player switches to the filter's local address at the same
    /// position, still playing, the same lecture (resume point and watch session continue);
    /// turned off, the filter stops and the player is back on Webex's stream where the student
    /// was, paused if they had paused. Guards against a filter fed the wrong address, a switch
    /// that restarts the lecture or resumes a paused one, a filter left running after "off",
    /// and a new stream asked of Webex for a mere switch.
    @Test func theSwitchFiltersLiveAtTheSamePosition() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        #expect(world.player.audioState == .off(preferred: .isolated))
        #expect(world.liveSessions.isEmpty, "a filter started before the student asked")

        world.player.move(to: 1_234)
        world.player.chooseAudio(.use(.isolated))
        let session = try #require(world.liveSessions.last)
        #expect(world.liveSessions.count == 1)
        #expect(session.stream == stream(lecture.id).url)
        #expect(session.ffmpeg == fakeFFmpegPath)
        let filtered = try world.player.play(world.player.plays.count - 1)
        #expect(filtered.url == FakeLiveAudio.address)
        #expect(filtered.startAt == 1_234)
        #expect(filtered.recordingID == lecture.id)
        #expect(world.player.audioState == .on(.isolated))
        #expect(world.player.isPlaying)
        #expect(defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))

        world.player.pause(at: 2_000)
        world.player.chooseAudio(.use(nil))
        #expect(session.isStopped, "the filter kept running after it was turned off")
        let back = try world.player.play(world.player.plays.count - 1)
        #expect(back.url == stream(lecture.id).url)
        #expect(back.startAt == 2_000)
        #expect(world.player.audioState == .off(preferred: .isolated))
        #expect(!world.player.isPlaying, "a paused lecture started playing when the audio changed")
        #expect(!defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        #expect(link.streamCalls == ["stream \(lecture.id)"], "switching asked Webex for a new stream")

        // The same choice twice does nothing: no second filter, no replay.
        let plays = world.player.plays.count
        world.player.chooseAudio(.use(nil))
        #expect(world.player.plays.count == plays)
        controller.turnOff()
    }

    /// Waits for a Play started with enhanced audio on to have switched to the filter (the fake
    /// filter is ready at once), the state most filter tests start from.
    private func settleOnTheFilter() async {
        await settle("switched to the filter") { world.player.plays.last?.url == FakeLiveAudio.address }
    }

    /// Plays `id` with "Audio migliorato" left on and the filter held before its first segment:
    /// the lecture is on Webex's own stream, the filter session exists and waits.
    private func playingWithFilterHeld(_ controller: RecordingsController, _ id: String) async throws -> (RecmanRecording, FakeLiveAudio) {
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        let lecture = recording(id)
        link.streamResults[lecture.id] = [.success(stream(lecture.id))]
        world.holdLivePrepare = true
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        let session = try #require(world.liveSessions.last)
        await settle("the filter asked to prepare") { !session.prepareCalls.isEmpty }
        return (lecture, session)
    }

    /// A Play with enhanced audio on starts on Webex's own stream at once (not on the filter's
    /// address, which waits for its first segment) and switches to the filter, at the position
    /// the lecture has reached, once the filter has made it. Guards against a Play that waits
    /// for the filter again, and a switch that restarts the lecture or never happens.
    @Test func aPlayStartsOnTheOriginalAndSwitchesWhenTheFilterIsReady() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let (lecture, session) = try await playingWithFilterHeld(controller, "audio")
        #expect(world.player.plays.last?.url == stream(lecture.id).url, "the Play waited for the filter")
        #expect(world.player.audioState == .on(.isolated), "the selector doesn't show what was asked for")
        #expect(session.stream == stream(lecture.id).url)
        let plays = world.player.plays.count

        world.player.move(to: 42)
        session.releasePrepare()
        await settle("switched to the filter") { world.player.plays.last?.url == FakeLiveAudio.address }
        #expect(world.player.plays.count == plays + 1)
        #expect(world.player.plays.last?.startAt == 42)
        #expect(world.player.plays.last?.recordingID == lecture.id)
        #expect(world.player.isPlaying)
        #expect(world.player.audioState == .on(.isolated))
        #expect(!session.isStopped)
        #expect(link.streamCalls == ["stream \(lecture.id)"], "the switch asked Webex for a new stream")
        controller.turnOff()
    }

    /// A lecture paused when the filter is ready switches silently and stays paused.
    @Test func aPausedLectureSwitchesAndStaysPaused() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let (_, session) = try await playingWithFilterHeld(controller, "audio")
        world.player.pause(at: 77)
        session.releasePrepare()
        await settle("switched to the filter") { world.player.plays.last?.url == FakeLiveAudio.address }
        #expect(world.player.plays.last?.startAt == 77)
        #expect(!world.player.isPlaying, "a paused lecture started playing at the switch")
        controller.turnOff()
    }

    /// The student seeks while the filter works on the old position: the filter is asked again
    /// for the new one, and the switch lands there, not at the old position.
    @Test func aSeekBeforeTheSwitchRetargetsTheFilter() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let (_, session) = try await playingWithFilterHeld(controller, "audio")
        world.player.move(to: 600)
        session.prepareSpans = [0...30]
        session.prepareSpan = 570...630
        session.releasePrepare()
        await settle("asked again for the new position") { session.prepareCalls.count == 2 }
        #expect(session.prepareCalls.last?.position == 600)
        await settle("switched to the filter") { world.player.plays.last?.url == FakeLiveAudio.address }
        #expect(world.player.plays.last?.startAt == 600)
        controller.turnOff()
    }

    /// Enhanced audio turned off before the switch: the filter stops, nothing switches, the
    /// lecture is not reloaded.
    @Test func turningOffBeforeTheSwitchCancelsIt() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let (lecture, session) = try await playingWithFilterHeld(controller, "audio")
        let plays = world.player.plays.count
        world.player.chooseAudio(.use(nil))
        #expect(session.isStopped)
        #expect(world.player.audioState == .off(preferred: .isolated))
        #expect(!defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        session.releasePrepare()
        await drainTasks()
        #expect(world.player.plays.count == plays, "the lecture was reloaded or switched late")
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        controller.turnOff()
    }

    /// Another lecture played before the switch: the first filter is stopped and its late
    /// answer never switches the new lecture.
    @Test func aNewLectureBeforeTheSwitchNeverSwitchesLate() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let (_, first) = try await playingWithFilterHeld(controller, "audio")
        let (other, second) = try await playingWithFilterHeld(controller, "other")
        #expect(first.isStopped)
        let plays = world.player.plays.count
        first.releasePrepare()
        await drainTasks()
        #expect(world.player.plays.count == plays, "the first lecture's filter switched late")
        #expect(world.player.plays.last?.url == stream(other.id).url)
        second.releasePrepare()
        await settle("the new lecture switched") { world.player.plays.last?.url == FakeLiveAudio.address }
        #expect(world.player.plays.last?.recordingID == other.id)
        controller.turnOff()
    }

    /// The filter failing before the switch leaves the lecture on Webex's audio, with no
    /// reload and no recovery; its own failure is marked for the lecture, a passing network
    /// one is not.
    @Test(arguments: [LiveAudioFailure.unavailable, .network])
    func aFilterFailingBeforeTheSwitchLeavesTheOriginal(failure: LiveAudioFailure) async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let (lecture, session) = try await playingWithFilterHeld(controller, "audio")
        let plays = world.player.plays.count
        session.onFailure(failure)
        session.prepareError = URLError(failure == .network ? .timedOut : .badServerResponse)
        session.releasePrepare()
        await settle("the filter stopped") { session.isStopped }
        await drainTasks()
        #expect(world.player.plays.count == plays)
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        if case .failed = world.player.audioState { #expect(failure == .unavailable) } else { #expect(failure == .network) }
        #expect(world.opened.isEmpty, "the browser opened")
        controller.turnOff()
    }

    /// The kind the student left on decides what a Play starts: the bool alone (what the switch
    /// stored before there was a choice) starts `.isolated`; with the kind key set to
    /// `levelled`, `.levelled`; an unrecognised value falls back to `.isolated`. Guards against
    /// a Play that ignores the stored kind, and a student who had the switch on hearing a
    /// different filter after updating.
    @Test(arguments: [(String?.none, AudioEnhancementKind.isolated), ("levelled", .levelled), ("isolated", .isolated), ("garbage", .isolated)])
    func aPlayStartsTheStoredKind(stored: String?, expected: AudioEnhancementKind) async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        if let stored { defaults.set(stored, forKey: RecordingsController.enhancedAudioKindKey) }
        let controller = await readyController()
        _ = await playing(controller, "audio")
        #expect(world.liveSessions.last?.kind == expected)
        #expect(world.player.audioState == .on(expected))
        controller.turnOff()
    }

    /// Choosing a kind from Off stores both keys and starts that kind; "Spento" stores the
    /// bool false and keeps the kind key, so the selector's kinds and a later Play bring back
    /// the last kind used. Guards against "Spento" forgetting the kind (the switch would turn
    /// on the wrong filter) and a kind choice that does not turn the preference on.
    @Test func theKindChosenIsKeptAcrossOff() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        _ = await playing(controller, "audio")
        world.player.chooseAudio(.use(.levelled))
        #expect(world.liveSessions.last?.kind == .levelled)
        #expect(defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == "levelled")

        world.player.chooseAudio(.use(nil))
        #expect(!defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == "levelled", "Spento forgot the last kind")
        #expect(world.player.audioState == .off(preferred: .levelled))

        // The title-bar selector's Levelled voice segment: what its action in this state is.
        let asked = try #require(RecordingPlayerPolicy.audioSelector(world.player.audioState)?.segments[1].action)
        world.player.chooseAudio(asked)
        #expect(world.liveSessions.last?.kind == .levelled)
        #expect(world.liveSessions.count == 2)
        #expect(world.player.audioState == .on(.levelled))
        controller.turnOff()
    }

    /// Switching kinds mid-lecture starts a new session of the new kind from the same position
    /// (the old one stopped), keeps a paused lecture paused and the same lecture, and choosing
    /// the kind already playing starts nothing. Guards against a switch that restarts the
    /// lecture, resumes a paused one, leaves two filters running, or replays for no change.
    @Test func switchingKindsKeepsThePositionAndThePause() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let isolated = try #require(world.liveSessions.last)

        world.player.pause(at: 777)
        world.player.chooseAudio(.use(.levelled))
        let levelled = try #require(world.liveSessions.last)
        #expect(levelled !== isolated)
        #expect(levelled.kind == .levelled)
        #expect(isolated.isStopped, "the old kind kept running")
        #expect(levelled.stream == stream(lecture.id).url, "the new filter reads the lecture's own stream")
        let switched = try world.player.play(world.player.plays.count - 1)
        #expect(switched.url == FakeLiveAudio.address)
        #expect(switched.startAt == 777)
        #expect(switched.recordingID == lecture.id)
        #expect(!world.player.isPlaying, "a paused lecture started playing")
        #expect(world.player.audioState == .on(.levelled))
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == "levelled")
        #expect(link.streamCalls == ["stream \(lecture.id)"], "switching asked Webex for a new stream")

        let plays = world.player.plays.count, sessions = world.liveSessions.count
        world.player.chooseAudio(.use(.levelled))
        #expect(world.player.plays.count == plays)
        #expect(world.liveSessions.count == sessions, "the kind already playing started a session")
        controller.turnOff()
    }

    /// A kind that cannot start while another was playing: the old session is already stopped,
    /// so the lecture goes back to Webex's stream at the same position (paused stays paused),
    /// the state says it failed, and the preferences stay as they were. Guards against the
    /// player left on the dead local address of the stopped session.
    @Test func aKindThatCannotStartFallsBackToTheStreamAtTheSamePosition() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let isolated = try #require(world.liveSessions.last)
        world.player.pause(at: 640)
        world.liveSessionFails = true
        world.player.chooseAudio(.use(.levelled))
        #expect(isolated.isStopped)
        let back = try world.player.play(world.player.plays.count - 1)
        #expect(back.url == stream(lecture.id).url, "the player stayed on the dead local address")
        #expect(back.startAt == 640)
        #expect(!world.player.isPlaying)
        #expect({ if case .failed = world.player.audioState { true } else { false } }(), "\(String(describing: world.player.audioState))")
        #expect(defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey), "the preference changed for a start that failed")
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == "isolated")

        // From the stream, choosing "Spento" again or the kind that works recovers normally.
        world.liveSessionFails = false
        world.player.chooseAudio(.use(.levelled))
        #expect(world.liveSessions.last?.kind == .levelled)
        #expect(world.player.audioState == .on(.levelled))
        controller.turnOff()
    }

    /// The player failing mid-lecture with the filter of a kind the student chose, and a
    /// recovery that rebuilds the filter from a fresh stream, restarts with the stored kind.
    /// Guards against a recovery that falls back to `.isolated` whatever was chosen.
    @Test func aRecoveryRestartsTheStoredKind() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.levelled))
        let session = try #require(world.liveSessions.last)
        let fresh = RecordingStream(url: URL(string: "https://media.example.test/fresh/\(lecture.id).m3u8")!, title: nil, duration: nil)
        link.streamResults[lecture.id] = [.success(fresh)]
        session.onFailure(.streamRefused)
        world.player.failDuringPlayback(at: 900)
        await settle("recovered") { world.liveSessions.count == 2 }
        #expect(world.liveSessions.last?.kind == .levelled)
        #expect(world.liveSessions.last?.stream == fresh.url)
        #expect(world.player.audioState == .on(.levelled))
        controller.turnOff()
    }

    /// Two recoveries in a row: the kind chosen is still the one that filters the fresh stream.
    @Test func enhancedAudioStaysOnAcrossSeveralRecoveries() async throws {
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.levelled))
        let fresh = RecordingStream(url: URL(string: "https://media.example.test/fresh/\(lecture.id).m3u8")!, title: nil, duration: nil)
        link.streamResults[lecture.id] = [.success(fresh), .success(fresh)]
        try #require(world.liveSessions.last).onFailure(.streamRefused)
        world.player.failDuringPlayback(at: 900, error: nil)
        await settle("first recovery") { world.liveSessions.count == 2 }
        // The fresh stream starts on Webex's own audio: fail it only once it is on the filter again.
        await settleOnTheFilter()
        try #require(world.liveSessions.last).onFailure(.network)
        world.player.failDuringPlayback(at: 950, error: nil)
        await settle("second recovery") { world.liveSessions.count == 3 }
        #expect(world.liveSessions.last?.kind == .levelled)
        #expect(world.liveSessions.last?.stream == fresh.url)
        #expect(world.player.audioState == .on(.levelled))
        #expect(world.opened.isEmpty)
        controller.turnOff()
    }

    /// Settings and the player's selector read and write the same two keys, with no copy in between.
    @Test func settingsAudioChoiceSharesTheKeysOfThePlayerSelector() async {
        let controller = await readyController()
        #expect(controller.audioPreference == nil)
        controller.setAudioPreference(.levelled)
        #expect(controller.audioPreference == .levelled)
        controller.setAudioPreference(nil)
        #expect(controller.audioPreference == nil)
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == AudioEnhancementKind.levelled.rawValue, "Spento forgot the last kind")
        defaults.set(AudioEnhancementKind.isolated.rawValue, forKey: RecordingsController.enhancedAudioKindKey)
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        #expect(LessonsSettingsModel.AudioChoice(preference: controller.audioPreference) == .isolated)
    }

    /// Left on, enhanced audio is what every later Play starts on, each lecture with its own
    /// new filter (the previous one stopped); turned off, the next Play is Webex's stream with no
    /// filter at all. Guards against a preference that isn't kept, a filter of the previous
    /// lecture left running, and a filter started while the student has it off.
    @Test func aLaterPlayStartsFilteredWhenLeftOn() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        _ = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let first = try #require(world.liveSessions.last)

        let other = await playing(controller, "other")
        // The new lecture starts on Webex's own audio and switches once its filter is ready.
        await settleOnTheFilter()
        #expect(first.isStopped, "the previous lecture's filter outlived it")
        let second = try #require(world.liveSessions.last)
        #expect(world.liveSessions.count == 2)
        #expect(second.stream == stream(other.id).url)
        #expect(world.player.plays.last?.url == FakeLiveAudio.address)
        #expect(world.player.audioState == .on(.isolated))

        world.player.chooseAudio(.use(nil))
        #expect(second.isStopped)
        let again = await playing(controller, "audio")
        #expect(world.liveSessions.count == 2, "a filter started with enhanced audio off")
        #expect(world.player.plays.last?.url == stream(again.id).url)
        #expect(world.player.audioState == .off(preferred: .isolated))
        controller.turnOff()
    }

    /// The filter failing on its own (not Webex's layout, ffmpeg failing) mid-lecture: the
    /// lecture goes on from Webex's stream at the same place, with no recovery (no new stream
    /// asked of the archive), and the menu says it didn't work; a later Play of that lecture
    /// doesn't try the filter again, though the preference stays on; choosing it again does.
    /// Guards against a failing filter replayed in a loop and a recovery spent on it.
    @Test func aFailingFilterFallsBackToTheStreamWithoutALoop() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let session = try #require(world.liveSessions.last)
        let plays = world.player.plays.count

        session.onFailure(.unavailable)
        world.player.failDuringPlayback(at: 600)
        #expect(session.isStopped)
        #expect(world.player.plays.count == plays + 1)
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        #expect(world.player.plays.last?.startAt == 600)
        guard case .failed(let message, _) = world.player.audioState else {
            Issue.record("the menu doesn't say the filter failed: \(String(describing: world.player.audioState))")
            return
        }
        #expect(message.text.contains("audio originale"))
        await drainTasks()
        #expect(link.streamCalls == ["stream \(lecture.id)"], "the filter's failure used a recovery")
        #expect(world.player.problems.isEmpty)

        _ = await playing(controller, "other")
        _ = await playing(controller, lecture.id)
        #expect(world.player.plays.last?.url == stream(lecture.id).url, "the failed filter was tried again on its own")
        #expect(defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        let sessions = world.liveSessions.count
        world.player.chooseAudio(.use(.isolated))
        #expect(world.liveSessions.count == sessions + 1)
        #expect(world.player.audioState == .on(.isolated))
        controller.turnOff()
    }

    /// A mode that started and then failed on its lecture: from `.isolated` to `.levelled`, the
    /// new session reports `.unavailable` and the player fails. The mode is saved the moment its
    /// session started (as the old switch was), so the key says `levelled`; the menu checks
    /// "Spento" and gives the reason; the next lecture starts a `.levelled` session again. This
    /// is the case that `docs/sync-behavior` separates from a mode that cannot even start (the
    /// choice then does not change). Guards against a failure after the start that quietly
    /// restores the previous mode in the preferences, and a next lecture that forgets the choice.
    @Test func aModeThatStartsThenFailsStaysSavedAndIsTriedOnTheNextLecture() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        world.player.chooseAudio(.use(.levelled))
        let session = try #require(world.liveSessions.last)
        #expect(session.kind == .levelled)

        session.onFailure(.unavailable)
        world.player.failDuringPlayback(at: 300)
        #expect(session.isStopped)
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == "levelled")
        #expect(defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        guard case .failed(let message, let preferred) = world.player.audioState else {
            Issue.record("the selector doesn't say it failed: \(String(describing: world.player.audioState))")
            return
        }
        #expect(preferred == .levelled)
        let selector = try #require(RecordingPlayerPolicy.audioSelector(world.player.audioState))
        #expect(selector.selected == 0, "Spento is not the one selected")
        #expect(selector.segments[1...].allSatisfy { $0.toolTip.contains(message.text) })
        await drainTasks()

        let sessions = world.liveSessions.count
        _ = await playing(controller, "other")
        #expect(world.liveSessions.count == sessions + 1, "the next lecture did not try the saved mode")
        #expect(world.liveSessions.last?.kind == .levelled)
        controller.turnOff()
        await drainTasks()
    }

    /// The filter failing before the lecture ever played (the window closes itself): the lecture
    /// opens again on Webex's stream from where it was going to start, not from the beginning.
    @Test func aFilterFailingBeforeReadyPlaysTheStreamFromTheSameStart() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        let controller = await readyController()
        let lecture = recording("audio")
        link.streamResults[lecture.id] = [.success(stream(lecture.id))]
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        await settleOnTheFilter()
        let start = world.player.plays.last?.startAt
        world.liveSessions.last?.onFailure(.unavailable)
        world.player.failBeforeReady()
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        #expect(world.player.plays.last?.startAt == start)
        #expect(world.player.isOpen)
        controller.turnOff()
    }

    /// Webex's own stream failing before it was ever ready, also with the filter still being made: one report
    /// with no place, the browser once, and nothing of the lecture or its filter left on the Mac (#918 A10-F01).
    @Test(arguments: [false, true]) func aStreamFailingBeforeReadyOpensTheBrowser(enhanced: Bool) async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        world.holdLivePrepare = true
        defaults.set(enhanced, forKey: RecordingsController.prefersEnhancedAudioKey)
        let controller = await readyController()
        let lecture = recording("audio")
        link.streamResults[lecture.id] = [.success(stream(lecture.id))]
        link.browserLinks[lecture.id] = playerLink(lecture.id)
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        world.player.failBeforeReady()
        await settle("the browser opened") { !world.opened.isEmpty }
        await drainTasks()
        #expect(world.opened == [playerLink(lecture.id)])
        #expect(link.failurePositions == [nil])
        #expect(world.player.plays.count == 1)
        #expect(controller.deck.recording == nil && controller.deck.pending == nil)
        #expect(world.liveSessions.count == (enhanced ? 1 : 0))
        for session in world.liveSessions { #expect(session.isStopped, "the filter outlived the lecture") }
        controller.turnOff()
    }

    /// Webex refusing the filter's address mid-lecture (it expired), or Webex or the connection
    /// failing for now, is the usual recovery: a fresh stream from the archive, filtered anew
    /// since the student left it on; the menu shows no failure. A refusal stays the reason
    /// whatever the filter reports after it (the address is dead either way). Guards against a
    /// Wi-Fi drop or an expiry taken for a broken filter, which turned enhanced audio off for
    /// the lecture with a wrong message (found in review).
    @Test(arguments: [[LiveAudioFailure.streamRefused], [.network], [.streamRefused, .unavailable], [.unavailable, .network]])
    func aPassingOrExpiredStreamIsRecoveredAndFilteredAgain(reports: [LiveAudioFailure]) async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let session = try #require(world.liveSessions.last)
        let fresh = RecordingStream(url: URL(string: "https://media.example.test/fresh/\(lecture.id).m3u8")!, title: nil, duration: nil)
        link.streamResults[lecture.id] = [.success(fresh)]

        for report in reports { session.onFailure(report) }
        world.player.failDuringPlayback(at: 900)
        // The fresh stream starts on the original audio and switches to the filter once its
        // segment is ready: wait for that switch, not just for the new session.
        await settle("recovered") { world.liveSessions.count == 2 && world.player.plays.last?.url == FakeLiveAudio.address }
        #expect(session.isStopped)
        #expect(world.liveSessions.last?.stream == fresh.url)
        #expect(world.player.plays.last?.url == FakeLiveAudio.address)
        #expect(world.player.plays.last?.startAt == 900)
        #expect(world.player.audioState == .on(.isolated))
        #expect(link.streamCalls.count == 2)
        controller.turnOff()
    }

    /// Webex or the connection failing before the lecture was ever ready, or AVPlayer giving
    /// up with nothing reported (or after a success cleared an earlier report): it opens on
    /// Webex's stream from the same start, enhanced audio isn't marked as failed, no browser
    /// opens, and the next Play filters again. Guards against a passing network error, or a
    /// slow fetch the filter isn't to blame for, turning the filter off for the lecture or
    /// sending the student to the browser (found in review).
    @Test(arguments: [[LiveAudioFailure?.some(.network)], [], [.unavailable, nil]])
    func aPassingFailureBeforeReadyKeepsEnhancedAudio(reports: [LiveAudioFailure?]) async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        let controller = await readyController()
        let lecture = recording("audio")
        link.streamResults[lecture.id] = [.success(stream(lecture.id)), .success(stream(lecture.id))]
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        await settleOnTheFilter()
        let start = world.player.plays.last?.startAt
        for report in reports { world.liveSessions.last?.onFailure(report) }
        world.player.failBeforeReady()
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        #expect(world.player.plays.last?.startAt == start)
        #expect(world.player.audioState == .off(preferred: .isolated), "marked as failed: \(String(describing: world.player.audioState))")
        await drainTasks()
        #expect(world.opened.isEmpty, "the browser opened")
        let sessions = world.liveSessions.count
        _ = await playing(controller, "other")
        _ = await playing(controller, lecture.id)
        #expect(world.liveSessions.count == sessions + 2, "the next Play didn't filter")
        controller.turnOff()
    }

    /// Webex refusing the filter's address before the lecture was ever ready (it expired) takes
    /// the usual path for a lecture that never opened, the browser, rather than Webex's stream,
    /// which is the same dead address; enhanced audio isn't marked as failed. Guards against a
    /// replay of the refused address failing again in front of the student (found in review).
    @Test func aRefusalBeforeReadyTakesTheUsualPath() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        let controller = await readyController()
        let lecture = recording("audio")
        link.streamResults[lecture.id] = [.success(stream(lecture.id))]
        link.browserLinks[lecture.id] = playerLink(lecture.id)
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        await settleOnTheFilter()
        let plays = world.player.plays.count
        let session = try #require(world.liveSessions.last)
        session.onFailure(.streamRefused)
        world.player.failBeforeReady()
        #expect(session.isStopped)
        await settle("the browser opened") { world.opened == [playerLink(lecture.id)] }
        #expect(world.player.plays.count == plays, "the refused address was played again")
        #expect({ if case .failed = world.player.audioState { false } else { true } }(), "marked as failed")
        controller.turnOff()
    }

    /// AVPlayer giving up mid-lecture with nothing reported, or after a success cleared an
    /// earlier report: the lecture goes on from Webex's stream at the same place, with no
    /// recovery and no failure shown, and the next Play filters again. Guards against a stale
    /// network error sending a later, unrelated failure into a recovery, and a failure the
    /// filter isn't known to cause turning it off for the lecture (found in review).
    @Test(arguments: [[LiveAudioFailure?](), [.network, nil], [.unavailable, nil], [.streamRefused, nil]])
    func anUnexplainedFailureMidLectureKeepsEnhancedAudio(reports: [LiveAudioFailure?]) async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let session = try #require(world.liveSessions.last)
        for report in reports { session.onFailure(report) }
        world.player.failDuringPlayback(at: 900)
        #expect(session.isStopped)
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        #expect(world.player.plays.last?.startAt == 900)
        #expect({ if case .failed = world.player.audioState { false } else { true } }(), "marked as failed")
        await drainTasks()
        #expect(link.streamCalls == ["stream \(lecture.id)"], "a recovery was used")
        #expect(world.opened.isEmpty)
        let sessions = world.liveSessions.count
        link.streamResults[lecture.id] = [.success(stream(lecture.id))]
        _ = await playing(controller, "other")
        _ = await playing(controller, lecture.id)
        #expect(world.liveSessions.count == sessions + 2, "the next Play didn't filter")
        controller.turnOff()
    }

    /// Closing the window while the lecture is still loading stops the filter: the real player
    /// sends no `.closed` checkpoint then, only `onClose`. Guards against the local server,
    /// ffmpeg runs and files outliving a window closed during the first second (found in
    /// review).
    @Test func closingBeforeReadyStopsTheFilter() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        let controller = await readyController()
        world.player.isReady = false
        let lecture = recording("audio")
        link.streamResults[lecture.id] = [.success(stream(lecture.id))]
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        let session = try #require(world.liveSessions.last)
        world.player.close()
        #expect(session.isStopped, "the filter outlived a window closed before ready")
        controller.turnOff()
    }

    /// Where the filter failed is forgotten with the account: after another account and back,
    /// the same lecture filters again. An enhancer is never created just to forget: "forget
    /// study data" and turning off without a lecture played create none. Guards against
    /// failures outliving an account change (the spec promises they go), and the legacy
    /// cleanup started by a turn-off that never needed enhanced audio (found in review).
    @Test func failuresGoWithTheAccountAndNoEnhancerIsMadeToForget() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        link.streamResults["audio"] = [.success(stream("audio")), .success(stream("audio"))]
        let controller = await readyController()
        controller.forgetStudyData()
        #expect(world.enhancersMade == 0)
        controller.play(recording("audio"))
        await settle("filtered") { world.liveSessions.count == 1 }
        await settleOnTheFilter()
        world.liveSessions.last?.onFailure(.unavailable)
        world.player.failDuringPlayback(at: 60)
        #expect({ if case .failed = world.player.audioState { true } else { false } }())

        world.owner = 9
        link.changeAccount(to: 9)
        world.owner = 42
        link.changeAccount(to: 42)
        await link.settleRecordings()
        controller.play(recording("audio"))
        await settle("playing again") { world.player.plays.last?.recordingID == "audio" && world.player.isOpen }
        #expect(world.liveSessions.count == 2, "the failure outlived the account change")
        controller.turnOff()
    }

    /// A filter that can't start (no local port): the lecture stays on its stream, nothing
    /// replays, and the menu says enhanced audio didn't work.
    @Test func aFilterThatCantStartLeavesTheStreamPlaying() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        world.liveSessionFails = true
        let controller = await readyController()
        _ = await playing(controller, "audio")
        let plays = world.player.plays.count
        world.player.chooseAudio(.use(.isolated))
        #expect(world.player.plays.count == plays)
        #expect({ if case .failed = world.player.audioState { true } else { false } }())
        #expect(!defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == nil, "a kind that never started was remembered")
        controller.turnOff()
    }

    /// Without ffmpeg the menu says how to get it, choosing it starts nothing, and a preference
    /// left on plays the stream.
    @Test func withoutFFmpegTheMenuSaysHowToGetIt() async {
        defer { cleanUp() }
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        #expect(world.player.audioState == .needsFFmpeg)
        world.player.chooseAudio(.use(.isolated))
        await drainTasks()
        #expect(world.player.audioState == .needsFFmpeg)
        #expect(world.liveSessions.isEmpty)
        controller.turnOff()
    }

    /// Closing the window, "forget study data" and turning Recordings off stop the filter:
    /// nothing keeps fetching or running for a lecture no one is listening to, or for an account
    /// whose data is gone.
    @Test func theFilterEndsWithTheLectureAndTheAccount() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        _ = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let closed = try #require(world.liveSessions.last)
        world.player.close()
        #expect(closed.isStopped, "the filter outlived the window")

        _ = await playing(controller, "second")
        let forgotten = try #require(world.liveSessions.last)
        #expect(forgotten !== closed)
        controller.forgetStudyData()
        #expect(forgotten.isStopped, "the filter outlived forget study data")

        _ = await playing(controller, "third")
        let switched = try #require(world.liveSessions.last)
        #expect(switched !== forgotten)
        controller.turnOff()
        #expect(switched.isStopped, "the filter outlived the feature being turned off")
    }

    /// A choice made in the menu of a lecture no longer on screen does nothing: the menu of the
    /// new lecture is not the old one's.
    @Test func aStaleAudioChoiceIsIgnored() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let first = await playing(controller, "first")
        _ = await playing(controller, "second")
        let plays = world.player.plays.count
        world.player.onAudioAction?(first.id, .use(.isolated))
        await drainTasks()
        #expect(world.liveSessions.isEmpty)
        #expect(world.player.plays.count == plays)
        controller.turnOff()
    }

    /// A failure reported by a filter already replaced (a late report from the previous
    /// lecture's) isn't taken for the current one's: an expiry of the new stream still recovers.
    @Test func aStaleFilterReportIsIgnored() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        _ = await playing(controller, "first")
        world.player.chooseAudio(.use(.isolated))
        let old = try #require(world.liveSessions.last)
        let second = await playing(controller, "second")
        // The second lecture starts on Webex's own audio; its filter session exists only once it
        // switches. Taking `liveSessions.last` earlier would pick the first lecture's session.
        await settleOnTheFilter()
        let current = try #require(world.liveSessions.last)
        #expect(current !== old)
        old.onFailure(.unavailable)
        current.onFailure(.streamRefused)
        link.streamResults[second.id] = [.success(stream(second.id))]
        world.player.failDuringPlayback(at: 300)
        await settle("recovered") { world.liveSessions.count == 3 && world.player.plays.last?.url == FakeLiveAudio.address }
        #expect(world.player.audioState == .on(.isolated))
        controller.turnOff()
    }

    /// Reading novelties, copying and playing never add or remove personal bookmarks.
}

@MainActor
struct AudioSelectorPresentationTests {
    /// Every state shows the three segments in order (Off, Levelled voice, Isolated voice) with
    /// exactly the right one selected and the right actions: a kind playing is selected; Off and
    /// a failure select Off (a failure leaves both kinds enabled, since choosing one tries
    /// again, and the kinds' tooltips carry the reason and that); without ffmpeg every segment
    /// is disabled and the tooltips say how to get it. Guards against a wrong segment selected
    /// (the lecture would look filtered when it is not), a kind that cannot be retried after a
    /// failure, a segment enabled without ffmpeg, and a reason nobody can read.
    @Test func eachStateShowsItsSelection() throws {
        #expect(RecordingPlayerPolicy.audioSelector(nil) == nil)
        let off = AudioEnhancementKind?.none, levelled = AudioEnhancementKind?.some(.levelled), isolated = AudioEnhancementKind?.some(.isolated)
        let feature = tr("Audio migliorato", "Enhanced audio")
        let base = try #require(RecordingPlayerPolicy.audioSelector(.off(preferred: .isolated)))
        #expect(base.label == feature)
        #expect(base.segments.map(\.symbol) == ["waveform.slash", "waveform", "person.wave.2"])
        #expect(base.segments.map(\.label) == [tr("Spento", "Off"), tr("Voce livellata", "Levelled voice"), tr("Voce isolata", "Isolated voice")])
        #expect(base.segments.map(\.toolTip) == base.segments.map { "\(feature): \($0.label)" })

        let offState = try #require(RecordingPlayerPolicy.audioSelector(.off(preferred: .levelled)))
        #expect(offState.selected == 0)
        #expect(offState.segments.map(\.action) == [.use(off), .use(levelled), .use(isolated)])
        for kind in AudioEnhancementKind.allCases {
            let on = try #require(RecordingPlayerPolicy.audioSelector(.on(kind)))
            #expect(on.selected == (kind == .levelled ? 1 : 2))
            #expect(on.segments.map(\.action) == [.use(off), .use(levelled), .use(isolated)])
        }
        let failed = try #require(RecordingPlayerPolicy.audioSelector(.failed(BilingualText("motivo", "reason"), preferred: .levelled)))
        #expect(failed.selected == 0)
        #expect(failed.segments.map(\.action) == [.use(off), .use(levelled), .use(isolated)])
        #expect(failed.segments[0].toolTip == "\(feature): \(tr("Spento", "Off"))\nmotivo")
        for index in 1...2 {
            #expect(failed.segments[index].toolTip == "\(feature): \(failed.segments[index].label)\nmotivo " + tr("Fai clic per riprovare.", "Click to try again."))
        }
        let missing = try #require(RecordingPlayerPolicy.audioSelector(.needsFFmpeg))
        #expect(missing.selected == 0)
        #expect(missing.segments.map(\.action) == [nil, nil, nil])
        #expect(missing.segments.allSatisfy { $0.toolTip.hasSuffix(tr("Per l'audio migliorato installa ffmpeg (brew install ffmpeg)", "Enhanced audio needs ffmpeg (brew install ffmpeg)")) })
    }

    /// A stored kind is read back; an absent or unrecognised one is `.isolated`, what the
    /// switch did before there was a choice. Guards against a student who had it on hearing
    /// something else after updating, and against a raw value that does not round-trip.
    @Test func theStoredKindResolvesWithIsolatedAsTheDefault() {
        #expect(RecordingsController.resolveEnhancedAudioKind(nil) == .isolated)
        #expect(RecordingsController.resolveEnhancedAudioKind("garbage") == .isolated)
        #expect(RecordingsController.resolveEnhancedAudioKind("") == .isolated)
        for kind in AudioEnhancementKind.allCases {
            #expect(RecordingsController.resolveEnhancedAudioKind(kind.rawValue) == kind)
        }
    }
}


/// The pure decisions about a stream that stopped or may have expired (#241): one table per
/// question, so the thresholds and classes can be edited and read in one place.

/// Answers the view model as the engine would for playback: the lookup, then the stream or the browser, and on a
/// failure report a fresh stream. Published on a later main-actor turn, as the engine's mirror does.
@MainActor final class ScriptedRecordingsLink: RecordingsEngineLink {
    var recordingsSnapshot = RecordingsSnapshot()
    var onRecordings: (@MainActor (RecordingsSnapshot) -> Void)? {
        didSet { onRecordings?(recordingsSnapshot) }
    }
    /// One answer per lookup of a lecture, in order; with none left the lecture goes to the browser.
    var streamResults: [String: [Result<RecordingStream, Error>]] = [:]
    var browserLinks: [String: URL] = [:]
    private(set) var streamCalls: [String] = []
    /// The position of each `.playbackFailed`, in order (nil: it never started).
    private(set) var failurePositions: [TimeInterval?] = []
    private var streams: UInt64 = 0
    private var last: Task<Void, Never>?

    func start(owner: Int, lessons: [RecmanRecording], key: RecmanCourseKey) {
        var next = RecordingsSnapshot()
        next.ownerUserID = owner
        next.isEnabled = true
        next.access = .ready
        next.keys = [1: key]
        var listing = CourseRecordings()
        listing.recordings = lessons
        listing.seenIDs = Set(lessons.map(\.id))
        next.listings = [key: listing]
        deliver(next)
    }

    /// Another account, or the first one again: nothing of the lecture in the player stays.
    func changeAccount(to owner: Int) {
        var next = recordingsSnapshot
        next.ownerUserID = owner
        next.playback = nil
        deliver(next)
    }

    func submit(_ command: EngineCommand) -> EngineStatus {
        guard case .recordings(let command) = command else { return .ok }
        switch command {
        case .play(let id, let courseID):
            streams += 1
            var playback = PlaybackSnapshot(lessonID: id, courseID: courseID, title: id, streamID: streams)
            publish(playback)
            find(&playback)
            publish(playback)
        case .playbackFailed(_, let streamID, let position):
            failurePositions.append(position)
            guard var playback = recordingsSnapshot.playback, playback.streamID == streamID else { break }
            streams += 1
            playback.streamID = streams
            if let position {
                find(&playback)
                playback.startAt = position
            } else {
                browser(&playback)
            }
            publish(playback)
        case .report(.closed, _, _, _), .setEnabled(false), .forgetStudyData:
            publish(nil)
        default: break
        }
        return .ok
    }

    func settleRecordings() async { await last?.value }

    private func find(_ playback: inout PlaybackSnapshot) {
        let lessonID = playback.lessonID
        guard let recording = recordingsSnapshot.listings.values.lazy.compactMap({ $0.recordings?.first { RecordingsStudyState.identity($0) == lessonID } }).first else { return }
        streamCalls.append("stream \(recording.id)")
        guard var results = streamResults[recording.id], !results.isEmpty, case .success(let stream) = results.removeFirst() else {
            browser(&playback)
            return
        }
        streamResults[recording.id] = results
        playback.phase = .ready
        playback.stream = stream.url
        playback.title = stream.title ?? playback.title
        playback.duration = stream.duration
    }

    private func browser(_ playback: inout PlaybackSnapshot) {
        playback.phase = .browser
        playback.stream = nil
        playback.browserLink = browserLinks.first { playback.lessonID.hasSuffix($0.key) }?.value
    }

    private func publish(_ playback: PlaybackSnapshot?) {
        var next = recordingsSnapshot
        next.playback = playback
        deliver(next)
    }

    private func deliver(_ next: RecordingsSnapshot) {
        recordingsSnapshot = next
        // The first one, before anything is asked, is there at once.
        guard onRecordings != nil else { return }
        let previous = last
        last = Task { @MainActor [weak self] in
            await previous?.value
            self?.onRecordings?(next)
        }
    }
}
