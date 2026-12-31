import AppKit
import BeepbarCore
import BeepbarEngine
import Foundation

// The Mac's side of playback (#488, #148). The engine finds the stream, keeps the place and the progress, retries a
// broken lecture and falls back to the browser (`PlaybackSnapshot`); this draws it in BeepBar's player and says where
// the student is (`.report`, `.playbackFailed`). Enhanced audio is player code: a local filter's address takes the
// stream's place without the engine knowing.

/// What the Mac holds of the lecture in its player.
struct PlayerDeck {
    /// Created by the first stream or preparation, never earlier.
    var player: RecordingPlaying?
    /// The lecture handed to the player; its reports count only while it is this one.
    var recording: RecmanRecording?
    /// The engine's number for the stream in the player, sent back with every report.
    var streamID: UInt64 = 0
    /// The last stream and phase acted on: the same snapshot value may arrive again with other changes.
    var handled: (streamID: UInt64, phase: PlaybackSnapshot.Phase)?
    /// The lecture this Mac last asked to play: another one in the snapshot was started by the agent CLI.
    var requested: String?
    /// The course the student played it from, for Now Playing when two courses share an archive.
    var courseID: Int64?
    /// `recordings play` asked for the stream still being found: the player comes forward when it gets it.
    var raisesNextStream = false
    /// Explicit opt-in from the shell; legacy openings never inherit its fullscreen chrome.
    var route: LectureRoute?
    /// A click on a course's menu line: only its failure may open the window.
    var menu: (lessonID: String, key: RecmanCourseKey)?
    var metadata: (recordingID: String, metadata: RecordingPlaybackMetadata)?
    /// The link asked for, what to do with it, and what the snapshot held when asked.
    var link: (lessonID: String, action: RecordingsController.OpenAction, before: LessonLink?)?
    var copies = 0
    var prepared: PreparedStream?

    /// Created by the first lecture that reaches the player with a known account, never earlier.
    var enhancer: AudioEnhancer?
    /// The lecture on screen, its key (`AudioEnhancer.copyKey`) and its original stream: what the filter reads and
    /// what "Audio migliorato" off goes back to.
    var audio: (recordingID: String, key: String, stream: RecordingStream)?
    /// The kind of local filter the player is playing `audio` through; nil when it plays Webex's own stream.
    var enhancedInUse: AudioEnhancementKind?
    /// A Play with "Audio migliorato" on starts on Webex's own stream while the filter prepares the part of the
    /// lecture the student is at; this is that wait.
    var pending: PendingEnhancement?
    var enhancement: Task<Void, Never>?
    var generation = 0
    /// Where the filtered play started, for a filter that fails before anything played.
    var enhancedStartAt: TimeInterval?
}

struct PendingEnhancement {
    let recordingID: String
    let kind: AudioEnhancementKind
    let key: String
    let address: URL
    let generation: Int
    let began: ContinuousClock.Instant
}

extension RecordingsController {
    // MARK: What the rows show

    var openingRecordingID: String? { opening?.recording.id }

    func openingAction(for recording: RecmanRecording) -> OpenAction? {
        guard let opening, RecordingsStudyState.identity(opening.recording) == RecordingsStudyState.identity(recording) else { return nil }
        return opening.action
    }

    var openingProblem: OpeningProblem? { openingFailure?.problem }

    func lectureFailure(for recording: RecmanRecording) -> (action: OpenAction, problem: OpeningProblem)? {
        guard let failure = openingFailure, failure.id == RecordingsStudyState.identity(recording) else { return nil }
        return (failure.action, failure.problem)
    }

    func isOpeningLecture(_ recording: RecmanRecording) -> Bool {
        access == .ready && openingAction(for: recording) == .play
    }

    // MARK: Play

    /// Inside the shell every Play goes through `shellLectureOpener`, which navigates to the Lecture page and plays
    /// inline there (owner decision, 5 Dec 2026). The separate window is only the fallback.
    func play(_ recording: RecmanRecording, courseID: Int64? = nil) {
        if let shellLectureOpener { shellLectureOpener(recording, courseID); return }
        start(recording, courseID: courseID, route: nil)
    }

    /// The explicit «Play in a separate window» menu item: skips the shell's lecture page.
    func playInSeparateWindow(_ recording: RecmanRecording) { start(recording, courseID: nil, route: nil) }

    /// Shell-only playback, preserving the selected Moodle scope through recovery and audio changes.
    func playFromLecture(_ route: LectureRoute) {
        guard route.owner == manualLessonOwner else { return }
        if deck.recording?.id != route.recording.id { deck.player?.pause() }
        (deck.player as? RecordingPlayerController)?.returnToInlineVideo()
        start(route.recording, courseID: route.courseID, route: route)
    }

    /// Fullscreen Next retains the originating shell course, including archive twins.
    func playNextFromLecture(_ recording: RecmanRecording) {
        let route = LectureRoute.make(recording: recording, preferredID: deck.route?.courseID,
            courses: courses(), manual: manualLessons, owner: manualLessonOwner)
        playFromLecture(route)
    }

    @discardableResult
    private func start(_ recording: RecmanRecording, courseID: Int64?, route: LectureRoute?) -> Bool {
        guard isEnabled, access == .ready else { return false }
        let identity = RecordingsStudyState.identity(recording)
        deck.route = route
        deck.raisesNextStream = false
        // Clears the chrome immediately, also on a second Play of the same lecture.
        (deck.player as? RecordingPlayerController)?.configureLectureFullscreen(recordings: self,
            model: deck.recording?.id == recording.id ? route.map { lectureModel(for: $0) } : nil)
        // A double click: the lookup under way serves this one too (#194).
        // Before the engine's first snapshot too: `opening` lasts until the lookup ends or the command is refused.
        if openingAction(for: recording) == .play, deck.requested == identity { return true }
        deck.menu = nil
        // The exact place of what plays now, before the engine lets go of it: its ticks are ~30 s apart.
        if let position = deck.player?.playbackPosition { report(.paused, position: position, duration: nil) }
        let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear)
        var chosen: Int64?
        if case .course(let id) = study.destination, snapshot.keys[id] == key { chosen = id }
        let course = courseID ?? route?.courseID ?? chosen ?? snapshot.keys.filter { $0.value == key }.keys.min()
        PlaybackTimeline.shared.begin()
        openingFailure = nil
        copiedRecordingIdentity = nil
        deck.link = nil
        deck.metadata = nil
        deck.requested = identity
        deck.courseID = course
        guard engine.submit(.recordings(.play(lessonID: identity, courseID: course))) == .ok else {
            opening = nil
            openingFailure = (identity, .play, OpeningProblem(message: RecordingsProblem.playbackUnavailable.message))
            return false
        }
        opening = (recording, .play)
        Task { [weak self, engine] in
            await engine.settleRecordings()
            // Refused by the engine's actor: the spinner must not stay.
            // Also over an earlier playback of this lecture that stopped or is still up: only one being
            // looked up has something left to end the spinner.
            guard let self, self.openingAction(for: recording) == .play,
                  !(self.snapshot.playback?.lessonID == identity && self.snapshot.playback?.phase == .opening) else { return }
            self.opening = nil
        }
        return true
    }

    /// Plays `recording` for a click on its course's menu bar line, without opening the Recordings window. Returns
    /// false when only the window can help: the feature is off, the Polimi session needs a sign-in, or the stored
    /// lecture fails `validatedNext` (it was read back from UserDefaults, so it is untrusted). True means handled
    /// here, including a stale click built for another account (`owner`), which does nothing.
    func playFromMenu(_ recording: RecmanRecording, owner: Int, courseID: Int64? = nil) -> Bool {
        guard isEnabled, access == .ready else { return false }
        guard progressOwner == owner else { return true }
        guard let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear),
              Self.validatedNext(recording, for: key) else { return false }
        let native = deck.player as? RecordingPlayerController
        // An already embedded lecture belongs to its visible page; a menu re-Play must keep that route's cleanup.
        if stillShowing(recording), let native, native.prefersInlinePlayback {
            native.bringToFront()
            return true
        }
        deck.route = nil
        native?.configureLectureFullscreen(recordings: self, model: nil)
        if stillShowing(recording) {
            // The player's own front API: a minimized window has to be restored from the Dock (#193).
            deck.player?.bringToFront()
            return true
        }
        guard start(recording, courseID: courseID, route: nil) else { return false }
        deck.menu = (RecordingsStudyState.identity(recording), key)
        return true
    }

    /// After `recordings play` of the agent CLI, which plays through the engine: the window comes forward,
    /// over the terminal that asked. Call with the engine's current snapshot applied. The stream may still be
    /// on its way, with or without a player: then the player is raised again when it gets it (#603).
    func showAgentPlayback() {
        if deck.player?.isOpen == true { deck.player?.raise() }
        deck.raisesNextStream = snapshot.playback?.phase == .opening
    }

    /// «Prossime lezioni» reads the selected course's loaded archive. A lecture opened from Home or the Watchlist
    /// arrives without it (#335, bug 18): ask for it.
    func ensureLectureScope(_ route: LectureRoute) {
        guard isEnabled, access == .ready, route.owner == manualLessonOwner, let key = snapshot.keys[route.courseID ?? 0],
              let courseID = route.courseID, listings[key]?.recordings == nil, listings[key]?.isLoading != true else { return }
        engine.submit(.recordings(.refresh(courseIDs: [courseID], force: false)))
    }

    /// Leaving the shell lecture ends the search or the playback, so a late stream cannot start invisible (#335).
    func leaveInlineLecture(_ route: LectureRoute) {
        guard deck.route == route else { return }
        deck.route = nil
        presentedLecture = nil
        copiedRecordingIdentity = nil
        deck.requested = nil
        deck.link = nil
        opening = nil
        // While it is still being looked up there is no player to report the end.
        if let shown = snapshot.playback {
            engine.submit(.recordings(.report(.closed, streamID: shown.streamID, position: deck.player?.playbackPosition ?? -1, duration: nil)))
        }
        closePlayer()
    }

    /// Applies a shell menu study action to the shown route, with current write and account guards.
    func performLectureStudy(_ command: ShellCommand, route: LectureRoute) {
        guard route.owner == manualLessonOwner else { return }
        let progress = RecordingsPresentation.WatchValues(watchProgress, canEdit: canEditProgress).row(for: route.recording)
        switch command {
        case .markDone:
            if progress.checkboxEnabled { setDone(route.recording, !progress.isOn) }
        case .addToWatchlist:
            if LectureControlPolicy.canEditWatchlist(canEditStudy: canEditStudy &&
                LectureWatchlistPolicy.canToggle(route.recording, manual: manualLessons, canEditManual: canAddManualLesson), progress: progress) {
                toggleWatchlist(route.recording, courseName: lectureModel(for: route).courseName)
            }
        default: break
        }
    }

    // MARK: Links

    /// Opens the recording's Webex page in the default browser, without trying BeepBar's own player.
    func openInBrowser(_ recording: RecmanRecording) { findLink(recording, .browser) }

    func copyLink(_ recording: RecmanRecording) { findLink(recording, .copyLink) }

    private func findLink(_ recording: RecmanRecording, _ action: OpenAction) {
        guard isEnabled, access == .ready else { return }
        let identity = RecordingsStudyState.identity(recording)
        openingFailure = nil
        copiedRecordingIdentity = nil
        deck.link = (identity, action, snapshot.link)
        guard engine.submit(.recordings(.findLink(lessonID: identity))) == .ok else {
            deck.link = nil
            openingFailure = (identity, action, OpeningProblem(message: RecordingsProblem.playbackUnavailable.message))
            return
        }
        opening = (recording, action)
        // A link already known is the same snapshot value again, which is not delivered.
        Task { [weak self, engine] in
            await engine.settleRecordings()
            self?.takeLink(settled: true)
        }
    }

    /// `settled`: the engine has run the request, so what the snapshot holds answers it.
    private func takeLink(settled: Bool) {
        guard let wanted = deck.link else { return }
        guard let found = snapshot.link else {
            // Cut short.
            if settled { endLink() }
            return
        }
        guard found.lessonID == wanted.lessonID, settled || found != wanted.before else { return }
        if let url = found.url {
            endLink()
            guard wanted.action == .copyLink else { return openURL(url) }
            copy(url)
            copiedRecordingIdentity = wanted.lessonID
            deck.copies += 1
            Task { [weak self, copiedSleep, copies = deck.copies] in
                try? await copiedSleep()
                guard let self, self.deck.copies == copies else { return }
                self.copiedRecordingIdentity = nil
            }
        } else if let problem = found.problem {
            endLink()
            openingFailure = (wanted.lessonID, wanted.action, OpeningProblem(message: problem))
        }
    }

    private func endLink() {
        guard let wanted = deck.link else { return }
        deck.link = nil
        if let opening, opening.action == wanted.action, RecordingsStudyState.identity(opening.recording) == wanted.lessonID { self.opening = nil }
    }

    // MARK: The engine's playback

    func applyPlayback(_ next: RecordingsSnapshot, previous: RecordingsSnapshot) {
        applyPrepared(next.prepared)
        takeLink(settled: false)
        // The engine took the lookup away (window closed, News opened, «Dimentica»): nothing will answer it, and the
        // row would spin with its button off (#918). `previous`: just after the click the value is still nil.
        if next.link == nil, previous.link?.lessonID == deck.link?.lessonID { endLink() }
        guard let shown = next.playback else {
            guard previous.playback != nil else { return }
            if opening?.action == .play { opening = nil }
            deck.handled = nil
            // The engine let go of it: turned off, signed out, forgotten.
            if deck.recording != nil { closePlayer() }
            return
        }
        let identity = shown.lessonID
        if previous.playback?.lessonID != identity, deck.requested != identity {
            (deck.route, deck.menu, deck.metadata, deck.courseID, deck.requested) = (nil, nil, nil, shown.courseID, identity)
        }
        guard deck.handled?.streamID != shown.streamID || deck.handled?.phase != shown.phase else { return }
        guard let recording = lesson(identity) else {
            // Its list is not here yet (an agent's Play): the stream waits for it. An ending needs no lecture.
            guard shown.phase == .stopped || shown.phase == .browser else { return }
            deck.handled = (shown.streamID, shown.phase)
            endOpening(identity)
            if shown.phase == .browser, let link = shown.browserLink { openURL(link) }
            return
        }
        deck.handled = (shown.streamID, shown.phase)
        switch shown.phase {
        case .opening:
            openingFailure = nil
            opening = (recording, .play)
        case .ready:
            endOpening(identity)
            guard let url = shown.stream else { return }
            let startAt = shown.keepsPlace ? deck.player?.playbackPosition ?? shown.startAt : shown.startAt
            deck.streamID = shown.streamID
            startPlayer(RecordingStream(url: url, title: shown.title, duration: shown.duration), for: recording, startAt: startAt)
        case .recovering:
            if stillShowing(recording) { deck.player?.showProblem(Self.reopeningMessage) }
        case .stopped:
            deck.raisesNextStream = false
            endOpening(identity)
            let problem = shown.problem ?? RecordingsProblem.playbackUnavailable.message
            // A lecture that stopped half way leaves its window open: it says why (#197).
            if stillShowing(recording) { deck.player?.showProblem(problem.text) }
            else { openingFailure = (identity, .play, OpeningProblem(message: problem)) }
            if let menu = deck.menu, menu.lessonID == identity, visiblePages == 0 {
                deck.menu = nil
                onMenuPlayNeedsPage?(menu.key)
            }
        case .browser:
            deck.raisesNextStream = false
            endOpening(identity)
            guard let link = shown.browserLink else { return }
            // The window of a lecture that can't continue is no use next to the browser. Closing it reports the
            // position, so the student's place is kept.
            if stillShowing(recording) { deck.player?.close() }
            openURL(link)
        }
    }

    private func endOpening(_ identity: String) {
        if let opening, opening.action == .play, RecordingsStudyState.identity(opening.recording) == identity { self.opening = nil }
    }

    private func lesson(_ identity: String) -> RecmanRecording? {
        snapshot.added.lessons.first { RecordingsStudyState.identity($0.recording) == identity }?.recording ?? snapshot.recording(identity)
    }

    private func stillShowing(_ recording: RecmanRecording) -> Bool {
        deck.recording?.id == recording.id && deck.player?.isOpen == true
    }

    /// What the player's window says while a fresh stream is being found. Resolved when shown, never cached.
    static var reopeningMessage: String {
        tr("Riapro la lezione…", "Reopening the lecture…")
    }

    // MARK: Intent to play

    /// The pointer rests on a lecture's Play button or row, or leaves it. The engine waits out the dwell, applies
    /// the gates and finds the stream (`snapshot.prepared`).
    func lectureHovered(_ recording: RecmanRecording?, hovering: Bool) {
        engine.submit(.recordings(.intent(.hover, lessonID: hovering ? recording.map(RecordingsStudyState.identity) : nil)))
    }

    /// The Lecture page of `recording` is on screen: the strongest signal.
    func lecturePageAppeared(_ recording: RecmanRecording) {
        engine.submit(.recordings(.intent(.lecturePage, lessonID: RecordingsStudyState.identity(recording))))
    }

    /// Loads the prepared stream paused and muted in the player, so the Play finds it ready.
    private func applyPrepared(_ prepared: PreparedStream?) {
        guard prepared != deck.prepared else { return }
        deck.prepared = prepared
        guard let prepared, let recording = lesson(prepared.lessonID), !stillShowing(recording) else {
            deck.player?.discardPrepared()
            return
        }
        currentPlayer().prepare(prepared.stream, startAt: prepared.startAt, recordingID: recording.id)
    }

    // MARK: The player

    private func currentPlayer() -> RecordingPlaying {
        if let player = deck.player { return player }
        let player = makePlayer()
        // All of them arrive on the main actor (the player hops before calling them).
        player.onPositionCheckpoint = { [weak self] checkpoint in self?.playerCheckpoint(checkpoint) }
        player.onProgress = { [weak self] id, position, duration in self?.playerProgress(id: id, position: position, duration: duration) }
        player.onFailure = { [weak self] id, failure in self?.playerFailed(id: id, failure: failure) }
        player.onAudioAction = { [weak self] id, action in self?.audioActionChosen(id: id, action: action) }
        player.onClose = { [weak self] id in self?.playerClosed(id: id) }
        deck.player = player
        lecturePlayer = player as? RecordingPlayerController
        return player
    }

    private func startPlayer(_ stream: RecordingStream, for recording: RecmanRecording, startAt: TimeInterval?, enhanced: AudioSwitch? = nil) {
        // Whatever stream this is, a switch to the filter that waited for the one it replaces is moot.
        cancelEnhancedSwitch(reason: "superseded", stopSession: false)
        var startedSession: (kind: AudioEnhancementKind, key: String, address: URL)?
        if let enhanced {
            deck.enhancedInUse = enhanced.kind
        } else {
            // A new stream: whatever filtered the previous one reads an address now replaced.
            deck.enhancer?.stop()
            deck.enhancedInUse = nil
            if let owner = progressOwner {
                let key = AudioEnhancer.copyKey(owner: owner, identity: RecordingsStudyState.identity(recording))
                deck.audio = (recording.id, key, stream)
                let enhancer = currentAudioEnhancer()
                // The player starts on Webex's own stream, not on the filter's address: the filter is ready only
                // once its first segment is made (2-3 s). It switches to it then (`runEnhancedSwitch`).
                if defaults.bool(forKey: Self.prefersEnhancedAudioKey), enhancer.canStart(key),
                   let url = enhancer.start(key: key, stream: stream.url, kind: preferredEnhancedAudioKind) {
                    startedSession = (preferredEnhancedAudioKind, key, url)
                }
            } else {
                deck.audio = nil
            }
        }
        deck.enhancedStartAt = startAt
        let player = currentPlayer()
        // Before the call: the lecture this one replaces reports inside `play`.
        deck.recording = recording
        let metadata = playbackMetadata(for: recording, stream: stream)
        deck.metadata = (recording.id, metadata)
        let native = player as? RecordingPlayerController
        let installs = LectureOverlayPolicy.installs(route: deck.route, recording: recording, owner: manualLessonOwner)
        native?.prefersInlinePlayback = installs
        // A swap of audio source mid-lecture resumes exactly where it is, even in the first seconds.
        native?.exactResumeForNextPlay = enhanced != nil
        player.play(stream.url, title: recording.title.isEmpty ? (stream.title ?? "") : recording.title, cookies: [], startAt: startAt, recordingID: recording.id, metadata: metadata)
        if let native {
            let route = deck.route
            presentedLecture = installs ? route : nil
            native.configureLectureFullscreen(recordings: self, model: installs ? route.map { lectureModel(for: $0) } : nil)
        }
        if let startedSession {
            beginEnhancedSwitch(recordingID: recording.id, kind: startedSession.kind, key: startedSession.key, address: startedSession.address)
        }
        if deck.raisesNextStream {
            deck.raisesNextStream = false
            player.raise()
        }
        publishAudioState()
    }

    /// What Now Playing shows: the same as before while the lecture stays in the player (a recovery, an audio
    /// switch), else its title with the course the student chose (`playbackCourse`), read afresh.
    private func playbackMetadata(for recording: RecmanRecording, stream: RecordingStream) -> RecordingPlaybackMetadata {
        if let metadata = deck.metadata, metadata.recordingID == recording.id { return metadata.metadata }
        let course = Self.playbackCourse(for: recording, preferredID: deck.courseID, in: courses())
        return RecordingPlaybackMetadata(recording: recording, course: course, streamTitle: stream.title)
    }

    private func report(_ report: PlaybackReport, position: TimeInterval, duration: TimeInterval?) {
        guard deck.recording != nil else { return }
        engine.submit(.recordings(.report(report, streamID: deck.streamID, position: position, duration: duration)))
    }

    /// The bar and the course's summary move with the playing lecture, in memory only.
    private func showLive(_ recording: RecmanRecording, position: TimeInterval, duration: TimeInterval?) {
        guard progressOwner != nil,
              let fraction = RecordingWatchProgress.fraction(position: position, playerDuration: duration, archiveMinutes: recording.minutes) else { return }
        watchProgress.setLive(fraction, for: RecordingsStudyState.identity(recording))
        if let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear) { refreshLiveSummary(for: key) }
    }

    /// The save the lecture's last report started has to land first, or the row would jump back for a moment.
    func dropLive(_ recording: RecmanRecording) {
        let identity = RecordingsStudyState.identity(recording)
        guard watchProgress.live[identity] != nil else { return }
        Task { [weak self, engine] in
            await engine.settleRecordings()
            guard let self, self.deck.recording?.id != recording.id else { return }
            self.watchProgress.setLive(nil, for: identity)
            guard let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear) else { return }
            // The saved counts again, then those of whatever else of the course is playing.
            self.watchProgress.setSummary(self.snapshot.summaries[key], for: key)
            self.refreshLiveSummary(for: key)
        }
    }

    private func playerProgress(id: String, position: TimeInterval, duration: TimeInterval?) {
        guard let recording = deck.recording, recording.id == id else { return }
        report(.playing, position: position, duration: duration)
        showLive(recording, position: position, duration: duration)
    }

    private func playerCheckpoint(_ checkpoint: RecordingCheckpoint) {
        guard let recording = deck.recording, recording.id == checkpoint.id else { return }
        switch checkpoint.reason {
        case .paused:
            showLive(recording, position: checkpoint.position, duration: checkpoint.duration)
            report(.paused, position: checkpoint.position, duration: checkpoint.duration)
        case .closed:
            report(.closed, position: checkpoint.position, duration: checkpoint.duration)
            // Until the save lands, the row shows where the student left.
            showLive(recording, position: checkpoint.position, duration: checkpoint.duration)
        case .replaced:
            // The place went with the Play that replaced it (`start`). An agent's Play replaces the lecture in the
            // engine before the Mac hears of it: the place kept is then the last periodic one, up to ~30 s behind.
            // Accepted limit: getting it exactly would need the engine to ask the player before replacing.
            break
        case .failed:
            // `playbackFailed` carries the place: a pause here would count as the student's.
            showLive(recording, position: checkpoint.position, duration: checkpoint.duration)
        }
    }

    /// The player window closed with `id` on screen: the filter ends with the lecture.
    private func playerClosed(id: String) {
        guard deck.recording?.id == id else { return }
        // Also a lecture closed before it was ready, which sends no `.closed` checkpoint.
        if snapshot.playback?.phase == .ready { report(.closed, position: -1, duration: nil) }
        releaseLecture(reason: "closed")
    }

    /// The player no longer shows the lecture: the filter ends with it and its reports stop counting.
    private func releaseLecture(reason: String) {
        cancelEnhancedSwitch(reason: reason, stopSession: false)
        deck.enhancer?.stop()
        deck.enhancedInUse = nil
        deck.recording = nil
        deck.metadata = nil
    }

    /// `reporting`: the player's last report is still taken, so the place is saved. Otherwise it is refused, as
    /// the lecture belongs to nobody any more.
    func closePlayer(reporting: Bool = false) {
        if reporting { deck.player?.close() }
        cancelEnhancedSwitch(reason: "identity-change", stopSession: false)
        deck.enhancer?.stop()
        (deck.recording, deck.metadata, deck.audio, deck.enhancedInUse) = (nil, nil, nil, nil)
        presentedLecture = nil
        deck.player?.discardPrepared()
        if !reporting { deck.player?.close() }
    }

    private func playerFailed(id: String, failure: RecordingPlaybackFailure) {
        guard isEnabled, let recording = deck.recording, recording.id == id else { return }
        let position: TimeInterval?
        let error: Error?
        switch failure {
        case .duringPlayback(let cause, let at): (error, position) = (cause, at)
        case .beforeReady(let cause): (error, position) = (cause, nil)
        }
        // A stale address (a long pause or a sleep, `RecordingStreamError.stale`, #241).
        let isStale = position != nil && (error as? RecordingStreamError) == .stale
        // The lecture was playing through the filter; what its session reports decides
        // (`AudioEnhancer.reportedFailure`, cleared when a request succeeded since):
        // - an expired address (refused, or stale): the usual path, a fresh stream, filtered anew;
        // - Webex or the connection failing for now: mid-lecture the usual recovery, before ready Webex's own
        //   stream, since the usual path there is the browser;
        // - the filter's own failure: Webex's stream at the same place, and enhanced audio is marked as not
        //   working for the lecture;
        // - nothing reported: Webex's stream, without the mark, since the filter may not be at fault.
        // A stream started here is not filtered, so this never loops.
        var viaFilter = false
        if deck.enhancedInUse != nil, let lecture = deck.audio, lecture.recordingID == id, let enhancer = deck.enhancer {
            let reported = enhancer.reportedFailure
            enhancer.stop()
            deck.enhancedInUse = nil
            viaFilter = reported == .streamRefused || (reported == .network && position != nil) || (reported == nil && isStale)
            if !viaFilter {
                if reported == .unavailable { enhancer.markFailed(lecture.key) }
                startPlayer(lecture.stream, for: recording, startAt: position ?? deck.enhancedStartAt, enhanced: AudioSwitch(kind: nil))
                return
            }
        }
        let cause: PlaybackFailureCause = if position == nil { .unknown }
            else if isStale { .stale }
            // The player's own error is then just the local server failing: it says nothing about the cause.
            else if viaFilter { .recoverable }
            else {
                switch RecordingStreamPolicy.classify(error) {
                case .recoverable: .recoverable
                case .unclassified: .unknown
                case .permanent: .permanent
                }
            }
        PlaybackDiagnostics.log.notice("play: player failed phase=\(position == nil ? "before-ready" : "during-playback", privacy: .public) error=\(PlaybackDiagnostics.errorName(error), privacy: .public)")
        // A recovery is not a Play from the click: its first frame would be counted into a Play's total.
        PlaybackTimeline.shared.cancel()
        // Never ready: the player has closed its window without `onClose`, so the lecture leaves here. No `.closed`
        // report, which would end the engine's playback before it can fall back to the browser.
        if position == nil { releaseLecture(reason: "failed") }
        engine.submit(.recordings(.playbackFailed(cause, streamID: deck.streamID, position: position)))
    }

    var isPlayerOpen: Bool { deck.player?.isOpen ?? false }

    /// Whether the player's window is the key window: the «Lezione» menu's commands act only then (#337).
    var isPlayerWindowKey: Bool {
        guard let native = deck.player as? RecordingPlayerController else { return false }
        return native.window?.isKeyWindow == true || (native.prefersInlinePlayback && native.inlineHost?.window?.isKeyWindow == true)
    }

    /// A «Lezione» menu command for the open player (#337).
    func performPlayerShortcut(_ shortcut: PlayerShortcut) {
        guard isPlayerOpen, let player = deck.player as? RecordingPlayerController else { return }
        player.performShortcut(shortcut)
    }

    /// For code that raised BeepBar to a regular app and finds a lecture open when it is done.
    func keepPolicyAfterLecture(_ policy: NSApplication.ActivationPolicy) {
        deck.player?.adoptPolicyToRestore(policy)
    }

    /// Defaults to on; an explicit off also stops the current player's publisher and media commands.
    var controlCenterEnabled: Bool { defaults.object(forKey: Self.controlCenterKey) as? Bool ?? true }

    func setControlCenterEnabled(_ enabled: Bool) {
        guard enabled != controlCenterEnabled else { return }
        objectWillChange.send()
        defaults.set(enabled, forKey: Self.controlCenterKey)
        (deck.player as? RecordingPlayerController)?.setControlCenterEnabled(enabled)
    }

    // MARK: Enhanced audio

    /// What Settings shows for «Audio migliorato»: the kind the next lecture starts with, or nil for Spento.
    var audioPreference: AudioEnhancementKind? {
        defaults.bool(forKey: Self.prefersEnhancedAudioKey) ? preferredEnhancedAudioKind : nil
    }

    /// Written exactly as the player's selector writes it: a kind sets both keys, Spento clears only the flag.
    func setAudioPreference(_ kind: AudioEnhancementKind?) {
        if let kind { defaults.set(kind.rawValue, forKey: Self.enhancedAudioKindKey) }
        defaults.set(kind != nil, forKey: Self.prefersEnhancedAudioKey)
    }

    private var preferredEnhancedAudioKind: AudioEnhancementKind {
        Self.resolveEnhancedAudioKind(defaults.string(forKey: Self.enhancedAudioKindKey))
    }

    /// Starts waiting for the filter to be ready around where the lecture is, to switch to it. The lecture, filter
    /// session and generation are checked again at every step, so the switch never lands late.
    private func beginEnhancedSwitch(recordingID: String, kind: AudioEnhancementKind, key: String, address: URL) {
        deck.generation += 1
        let pending = PendingEnhancement(recordingID: recordingID, kind: kind, key: key, address: address,
                                         generation: deck.generation, began: ContinuousClock.now)
        deck.pending = pending
        deck.enhancement?.cancel()
        deck.enhancement = Task { @MainActor [weak self] in await self?.runEnhancedSwitch(pending) }
    }

    /// `stopSession`: also stop the filter; callers that stop or replace it anyway pass false.
    private func cancelEnhancedSwitch(reason: String, stopSession: Bool) {
        guard deck.pending != nil else { return }
        deck.pending = nil
        deck.enhancement?.cancel()
        deck.enhancement = nil
        if stopSession { deck.enhancer?.stop() }
        PlaybackDiagnostics.log.notice("player: enhanced audio switch skipped reason=\(reason, privacy: .public)")
    }

    private func isCurrentSwitch(_ pending: PendingEnhancement) -> Bool {
        deck.pending?.generation == pending.generation && !Task.isCancelled
    }

    private func abandonEnhancedSwitch(_ pending: PendingEnhancement, reason: String) {
        guard isCurrentSwitch(pending) else { return }
        deck.pending = nil
        deck.enhancement = nil
        deck.enhancer?.stop()
        PlaybackDiagnostics.log.notice("player: enhanced audio switch skipped reason=\(reason, privacy: .public)")
        publishAudioState()
    }

    /// Makes the filter ready where the lecture is and switches to it, at the position reached, paused if paused.
    /// When the position moves on while a segment is made the filter is asked again, a few times.
    private func runEnhancedSwitch(_ pending: PendingEnhancement) async {
        let margin = Self.enhancedSwitchMargin
        for _ in 0..<Self.enhancedSwitchAttempts {
            guard isCurrentSwitch(pending), let player = deck.player, player.isOpen, deck.recording?.id == pending.recordingID else { return }
            let position = player.playbackPosition ?? 0
            let preparation = await currentAudioEnhancer().prepare(key: pending.key, at: position, margin: margin)
            guard isCurrentSwitch(pending), let open = deck.player, open.isOpen, deck.recording?.id == pending.recordingID else { return }
            switch preparation {
            case .stale:
                abandonEnhancedSwitch(pending, reason: "session-replaced")
                return
            case .failed(let failure):
                // The filter's own failure marks the lecture; Webex or the connection failing for now does not.
                if failure == .unavailable { deck.enhancer?.markFailed(pending.key) }
                abandonEnhancedSwitch(pending, reason: "failed-\(failure)")
                return
            case .ready(let span):
                let now = open.playbackPosition ?? 0
                // The last segment's span is open-ended, so the end of a lecture is covered.
                guard span.contains(now), span.contains(now + margin) else { continue }
                performEnhancedSwitch(pending, player: open, position: now)
                return
            }
        }
        abandonEnhancedSwitch(pending, reason: "position-moved")
    }

    private func performEnhancedSwitch(_ pending: PendingEnhancement, player: RecordingPlaying, position: TimeInterval) {
        guard isEnabled, let lecture = deck.audio, lecture.recordingID == pending.recordingID,
              let recording = deck.recording, recording.id == pending.recordingID, progressOwner != nil else {
            abandonEnhancedSwitch(pending, reason: "lecture-changed")
            return
        }
        let wasPlaying = player.isPlaying
        let target = RecordingStream(url: pending.address, title: lecture.stream.title, duration: lecture.stream.duration, recordedAt: lecture.stream.recordedAt)
        // Done waiting: cleared here, so `startPlayer` finds nothing to log as superseded.
        deck.pending = nil
        deck.enhancement = nil
        startPlayer(target, for: recording, startAt: position, enhanced: AudioSwitch(kind: pending.kind))
        // Paused at the switch: it lands silently and the lecture stays paused.
        if !wasPlaying { player.pause() }
        let elapsed = pending.began.duration(to: ContinuousClock.now)
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        PlaybackDiagnostics.log.notice("player: enhanced audio switched after=\(ms)ms")
    }

    private func currentAudioEnhancer() -> AudioEnhancer {
        if let enhancer = deck.enhancer { return enhancer }
        let enhancer = makeAudioEnhancer()
        enhancer.onChange = { [weak self] key in
            guard let self, self.deck.audio?.key == key else { return }
            self.publishAudioState()
        }
        deck.enhancer = enhancer
        return enhancer
    }

    /// Tells the player what its audio selector (title bar) shows for the lecture on screen.
    private func publishAudioState() {
        guard let player = deck.player, let id = deck.recording?.id else { return }
        guard let lecture = deck.audio, lecture.recordingID == id, progressOwner != nil else {
            player.showAudioEnhancement(nil, recordingID: id)
            return
        }
        player.showAudioEnhancement(currentAudioEnhancer().state(for: lecture.key, inUse: deck.enhancedInUse ?? deck.pending?.kind, preferred: preferredEnhancedAudioKind), recordingID: id)
    }

    var playingLesson: RecmanRecording? { isPlayerOpen ? deck.recording : nil }
    var canFindLessonLink: Bool { isEnabled && access == .ready && playingLesson != nil }
    /// The player's audio selector has something to act on.
    var canChooseAudio: Bool { playingLesson.map { deck.audio?.recordingID == $0.id } == true && progressOwner != nil }
    /// «Lezione» › «Audio migliorato»: the same path as the player's selector.
    func chooseAudio(_ kind: AudioEnhancementKind?) {
        if let id = playingLesson?.id { audioActionChosen(id: id, action: .use(kind)) }
    }

    /// The student's choice in the player's audio selector, checked again here: the lecture or the account may have
    /// changed meanwhile. The lecture continues from the same position, playing or paused as it was.
    /// `enhancer.start` stops the running session before it can fail, so a kind that cannot start while another was
    /// playing leaves the player on a dead local address: the lecture goes back to its own stream.
    private func audioActionChosen(id: String, action: PlayerAudioAction) {
        guard isEnabled, let lecture = deck.audio, lecture.recordingID == id,
              let recording = deck.recording, recording.id == id, progressOwner != nil else { return }
        let enhancer = currentAudioEnhancer()
        // Still on Webex's audio, waiting for the filter: a choice changes what the wait is for.
        if let pending = deck.pending, pending.recordingID == id, case .use(let kind) = action, let player = deck.player, player.isOpen {
            guard kind != pending.kind else { return }
            cancelEnhancedSwitch(reason: kind == nil ? "turned-off" : "kind-changed", stopSession: true)
            if let kind {
                if let url = enhancer.start(key: lecture.key, stream: lecture.stream.url, kind: kind) {
                    defaults.set(kind.rawValue, forKey: Self.enhancedAudioKindKey)
                    beginEnhancedSwitch(recordingID: id, kind: kind, key: lecture.key, address: url)
                }
            } else {
                // "Spento" leaves the kind key alone: it stays the last kind used.
                defaults.set(false, forKey: Self.prefersEnhancedAudioKey)
            }
            publishAudioState()
            return
        }
        guard case .use(let kind) = action, kind != deck.enhancedInUse, let player = deck.player, player.isOpen else { return }
        let position = player.playbackPosition
        let wasPlaying = player.isPlaying
        let target: RecordingStream
        if let kind {
            guard let url = enhancer.start(key: lecture.key, stream: lecture.stream.url, kind: kind) else {
                if deck.enhancedInUse != nil {
                    deck.enhancedInUse = nil
                    startPlayer(lecture.stream, for: recording, startAt: position, enhanced: AudioSwitch(kind: nil))
                    if !wasPlaying { player.pause() }
                }
                publishAudioState()
                return
            }
            target = RecordingStream(url: url, title: lecture.stream.title, duration: lecture.stream.duration, recordedAt: lecture.stream.recordedAt)
            defaults.set(kind.rawValue, forKey: Self.enhancedAudioKindKey)
        } else {
            enhancer.stop()
            target = lecture.stream
        }
        defaults.set(kind != nil, forKey: Self.prefersEnhancedAudioKey)
        startPlayer(target, for: recording, startAt: position, enhanced: AudioSwitch(kind: kind))
        if !wasPlaying { player.pause() }
    }

    // MARK: Lecture page

    /// A snapshot of already-loaded data only: reading this never asks for anything; a course's linked Webex rows
    /// use its Moodle ID, not their archive code.
    func lectureModel(for route: LectureRoute) -> LectureModel {
        let loadedCourses = courses()
        let course = loadedCourses.first { $0.id == route.courseID }
        let archive = course.flatMap(RecmanCourseKey.init(course:)).flatMap { listings[$0]?.recordings } ?? []
        let linked = route.courseID.map { manualLessons.recordings(courseID: $0) } ?? []
        let name = course?.displayName ?? ""
        return lectureModelCache.resolve(.init(route: route, recording: route.recording, courseName: name,
            courseIDs: loadedCourses.map(\.id), hues: engine.courseHues, archive: archive, linked: linked))
    }
}
