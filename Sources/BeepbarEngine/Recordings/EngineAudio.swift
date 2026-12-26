import BeepbarCore
import Foundation

/// Enhanced audio as SETTINGS shows it. It is there only with ffmpeg.
public struct EnhancedAudioChoice: Sendable, Equatable {
    /// `nil`: off.
    public internal(set) var kind: AudioEnhancementKind?
    public internal(set) var kinds: [AudioEnhancementKind]
}

/// What the lecture in the player is heard through.
public enum PlaybackAudio: String, Sendable, Equatable {
    case original
    /// Still Webex's own, while the first pieces are made.
    case preparing
    case enhanced
    /// It does not work for this lecture: Webex's own.
    case failed
}

struct EnhancedAudioRuntime {
    /// `nil`: nobody has looked for ffmpeg yet. It does not come and go while BeepBar runs.
    var isAvailable: Bool?
    var session: LiveAudioSession?
    /// What an earlier session says is ignored.
    var serial: UInt64 = 0
    var isInUse = false
    var reported: LiveAudioFailure?
    var work: Task<Void, Never>?
    var stopping: Task<Void, Never>?
    /// The lessons whose audio it could not enhance: only the student's choice tries again.
    var failed: Set<String> = []
}

/// The Mac's switch (`RecordingsController.runEnhancedSwitch`): Webex's own stream starts at once, the pieces around the
/// lecture's place are made meanwhile, and then the player goes on with them where it is.
extension BeepbarEngine {
    // ponytail: no voice isolation on Windows yet (#491), so it is not offered. The other kind needs only ffmpeg.
    static let enhancedAudioKinds: [AudioEnhancementKind] = [.levelled]
    /// How much must be ready ahead of the lecture before the switch, as on the Mac.
    private static let audioMargin: TimeInterval = 3
    /// What is made ready ahead: the margin, and what goes by at double speed between two reports of the host.
    private static let audioAhead: TimeInterval = 15
    private static let audioAttempts = 8

    /// `nil` without ffmpeg.
    var enhancedAudioChoice: EnhancedAudioChoice? {
        guard let audio = platform.recordings?.liveAudio else { return nil }
        let isAvailable = recordingsRuntime.audio.isAvailable ?? (audio.ffmpeg() != nil)
        recordingsRuntime.audio.isAvailable = isAvailable
        guard isAvailable else { return nil }
        var kind: AudioEnhancementKind?
        if platform.settings.value(RecordingsKey.enhancedAudio) == .bool(true) {
            if case .string(let stored)? = platform.settings.value(RecordingsKey.enhancedAudioKind) { kind = AudioEnhancementKind(rawValue: stored) }
            if kind.map(Self.enhancedAudioKinds.contains) != true { kind = Self.enhancedAudioKinds.first }
        }
        return EnhancedAudioChoice(kind: kind, kinds: Self.enhancedAudioKinds)
    }

    /// For this lecture and the next ones. `nil`: off, which leaves the last kind as it was.
    func setAudio(_ kind: AudioEnhancementKind?) -> CourseOutcome {
        guard let current = enhancedAudioChoice, kind.map(current.kinds.contains) ?? true else { return .rejected(.unsupported) }
        if let kind { platform.settings.set(.string(kind.rawValue), for: RecordingsKey.enhancedAudioKind) }
        platform.settings.set(.bool(kind != nil), for: RecordingsKey.enhancedAudio)
        guard let identity = recordingsRuntime.playback?.identity, let shown = state.recordings.playback else { return CourseOutcome() }
        if kind != nil, kind == current.kind, shown.audio == .preparing || shown.audio == .enhanced { return CourseOutcome() }
        let wasInUse = recordingsRuntime.audio.isInUse
        stopAudio()
        recordingsRuntime.audio.failed.remove(identity)
        if wasInUse { playOriginal(at: audioPlace) }
        startAudio()
        return CourseOutcome()
    }

    /// At launch: the pieces a BeepBar that was cut off, or could not delete them, left behind. Only what is there
    /// now goes, and only while there has been no session: a later one makes a folder with a new name.
    func sweepLeftoverAudio() {
        guard let directory = platform.recordings?.liveAudio?.directory, recordingsRuntime.audio.session == nil, recordingsRuntime.audio.stopping == nil,
              let left = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil), !left.isEmpty else { return }
        // `stopping`, so that shutdown waits for it.
        recordingsRuntime.audio.stopping = Task.detached(priority: .utility) {
            for url in left { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Once Webex's stream is in the player.
    func startAudio() {
        guard let kind = enhancedAudioChoice?.kind, Self.enhancedAudioKinds.contains(kind), let platform = platform.recordings?.liveAudio,
              let playback = recordingsRuntime.playback, let original = playback.original, state.recordings.playback?.phase == .ready else { return }
        guard !recordingsRuntime.audio.failed.contains(playback.identity) else {
            state.recordings.playback?.audio = .failed
            return
        }
        recordingsRuntime.audio.serial += 1
        let serial = recordingsRuntime.audio.serial
        do {
            guard let ffmpeg = platform.ffmpeg() else { throw ProgramFailed() }
            let session = try LiveAudioSession(stream: original, ffmpeg: ffmpeg, platform: platform) { [weak self] in await self?.audioReported($0, serial: serial) }
            recordingsRuntime.audio.session = session
            state.recordings.playback?.audio = .preparing
            recordingsRuntime.audio.work = Task { [weak self] in await self?.switchToAudio(session, serial: serial) }
        } catch { audioDoesNotWork() }
    }

    /// The player is on Webex's stream afterwards, or on none.
    func stopAudio() {
        let session = recordingsRuntime.audio.session
        recordingsRuntime.audio.serial += 1
        recordingsRuntime.audio.work?.cancel()
        (recordingsRuntime.audio.session, recordingsRuntime.audio.work, recordingsRuntime.audio.isInUse, recordingsRuntime.audio.reported) = (nil, nil, false, nil)
        state.recordings.playback?.audio = .original
        guard let session else { return }
        let earlier = recordingsRuntime.audio.stopping
        recordingsRuntime.audio.stopping = Task {
            await earlier?.value
            await session.stop()
        }
    }

    /// `true`: the enhanced audio was at fault, and the lecture goes on with Webex's own. Otherwise a fresh stream is needed.
    func audioFailed(_ cause: PlaybackFailureCause, position: TimeInterval?) -> Bool {
        guard recordingsRuntime.audio.isInUse else { return false }
        let (reported, place) = (recordingsRuntime.audio.reported, position ?? audioPlace)
        stopAudio()
        if reported == .streamRefused || reported == .network && position != nil || reported == nil && cause == .stale { return false }
        if reported == .unavailable { audioDoesNotWork() }
        playOriginal(at: place)
        return true
    }

    private func audioDoesNotWork() {
        if let identity = recordingsRuntime.playback?.identity { recordingsRuntime.audio.failed.insert(identity) }
        state.recordings.playback?.audio = .failed
    }

    /// Where the lecture was when the host last said so.
    private var audioPlace: TimeInterval { recordingsRuntime.playback?.position ?? state.recordings.playback?.startAt ?? 0 }

    private func audioReported(_ failure: LiveAudioFailure?, serial: UInt64) {
        guard serial == recordingsRuntime.audio.serial, failure == nil || recordingsRuntime.audio.reported != .streamRefused else { return }
        recordingsRuntime.audio.reported = failure
    }

    private func switchToAudio(_ session: LiveAudioSession, serial: UInt64) async {
        for _ in 0..<Self.audioAttempts {
            let ready: Result<ClosedRange<Double>, any Error>
            do { ready = .success(try await session.prepare(at: audioPlace, margin: Self.audioAhead)) } catch { ready = .failure(error) }
            guard serial == recordingsRuntime.audio.serial, state.recordings.playback?.phase == .ready else { return }
            switch ready {
            case .failure(let error):
                platform.log.log(.error, "enhanced audio not ready: \(PlaybackDiagnostics.errorName(error))")
                stopAudio()
                // Webex or the connection, for now: the next stream tries again.
                if LiveAudioFailure(error) == .unavailable { audioDoesNotWork() }
                publish([.recordings], rejection: nil)
                return
            case .success(let span):
                let place = audioPlace
                // It went on, or elsewhere, while the pieces were made. The last piece has no end.
                guard span.contains(place), span.contains(place + Self.audioMargin) else { continue }
                recordingsRuntime.audio.isInUse = true
                state.recordings.playback?.audio = .enhanced
                goOn(with: session.playlist, at: place)
                publish([.recordings], rejection: nil)
                return
            }
        }
        guard serial == recordingsRuntime.audio.serial else { return }
        stopAudio()
        publish([.recordings], rejection: nil)
    }

    private func playOriginal(at place: TimeInterval) {
        if let original = recordingsRuntime.playback?.original { goOn(with: original, at: place) }
    }

    /// The same lecture through another address. The host knows better where it is, and whether it plays.
    private func goOn(with address: URL, at place: TimeInterval) {
        recordingsRuntime.streams += 1
        recordingsRuntime.playback?.awaitedStart = nil
        state.recordings.playback?.phase = .ready
        state.recordings.playback?.problem = nil
        state.recordings.playback?.streamID = recordingsRuntime.streams
        state.recordings.playback?.stream = address
        state.recordings.playback?.startAt = place
        state.recordings.playback?.keepsPlace = true
    }
}
