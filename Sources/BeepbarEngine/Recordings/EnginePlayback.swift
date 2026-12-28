import BeepbarCore
import Foundation

// Playing a lecture (#488): the non-UI half of the Mac's `RecordingsController` playback. The engine finds the
// stream and keeps the place; the host plays it and says where the student is.

/// The lecture in the host's player.
public struct PlaybackSnapshot: Sendable, Equatable {
    public enum Phase: String, Sendable, Equatable {
        /// The stream is being found.
        case opening
        case ready
        /// It broke off: a fresh one is on its way. The player stays where it stopped.
        case recovering
        /// It cannot go on: `problem` says why.
        case stopped
        /// Only Webex's own page can play it: `browserLink`.
        case browser
    }

    public internal(set) var lessonID: String
    public internal(set) var courseID: Int64?
    public internal(set) var title: String
    public internal(set) var phase = Phase.opening
    /// Names the stream, or the search for one, in what the host reports: a report about an earlier one is ignored.
    public internal(set) var streamID: UInt64
    /// Signed and short-lived. Never logged, never saved.
    public internal(set) var stream: URL?
    public internal(set) var startAt: TimeInterval?
    /// The stream takes the place of another of the same lecture: the host goes on where its player is.
    public internal(set) var keepsPlace = false
    public internal(set) var audio = PlaybackAudio.original
    public internal(set) var duration: TimeInterval?
    public internal(set) var browserLink: URL?
    public internal(set) var problem: BilingualText?
}

/// What the host says of the player.
public enum PlaybackReport: Int32, Sendable, Equatable { case playing = 0, paused, closed }

/// Why the player gave up, as far as it helps to decide whether a fresh stream will do (the Mac's `RecordingStreamPolicy.Cause`).
public enum PlaybackFailureCause: Int32, Sendable, Equatable {
    case unknown = 0
    /// The network, an expired or refused address (401, 403, 404, 410), a 5xx.
    case recoverable
    case permanent
    /// The student went on after a pause so long that the address must have expired.
    case stale
}

/// How often a stream that broke off is asked for again, by `RecordingStreamPolicy`'s numbers.
struct PlaybackEpisode {
    var startedAt: Date
    var attempts = 0
    /// Where the fresh stream started counting.
    var resumedFrom: TimeInterval?
    /// Paused by the student since: what breaks next is a new interruption.
    var studentPaused = false

    static func limit(_ cause: PlaybackFailureCause) -> Int {
        switch cause {
        case .recoverable, .stale: RecordingStreamPolicy.maximumAttempts
        case .unknown: 1
        case .permanent: 0
        }
    }
    func mayRetry(_ cause: PlaybackFailureCause, now: Date) -> Bool {
        attempts < Self.limit(cause) && now.timeIntervalSince(startedAt) < RecordingStreamPolicy.episodeTimeout
    }
}

struct PlaybackRuntime {
    var recording: RecmanRecording
    var identity: String
    var session = RecordingWatchSession(start: nil)
    /// The number of `session`: playing the same lecture again goes on with it.
    var watch: UInt64
    /// The last place reported, for a lecture that goes without a word.
    var position: TimeInterval?
    var duration: TimeInterval?
    var player: URL?
    /// Webex's own stream, also while the enhanced one plays. Never logged, never saved.
    var original: URL?
    var episode: PlaybackEpisode?
    /// The first number given to this lecture: its player can close while the engine gives it another.
    var firstStream: UInt64
    /// Where the stream was told to start, until it plays: a player that is not there yet stands at 0, and that is no place.
    var awaitedStart: TimeInterval?
    /// Where the first stream is asked to start, when the caller named a place.
    var requestedStart: TimeInterval?
}

/// The progress of a lecture whose save failed, for the next checkpoint (4.0.x `unsavedCheckpoints`).
struct UnsavedCheckpoint: Sendable {
    let recording: RecmanRecording
    let key: RecmanCourseKey
    let watch: UInt64
    var session: RecordingWatchSession
    let closes: Bool
    /// It takes the lecture off the Watchlist.
    var removal: UInt64?
}

struct CheckpointRuntime {
    /// Enough for a disk that keeps failing: each lecture that ends adds one, and all are tried again at each checkpoint.
    static let limit = 20
    /// How many checkpoints there were: the number of the last one.
    var count = 0
    /// Per lecture, its last checkpoint and the last one before the student took its tick away.
    var last: [String: Int] = [:], unticked: [String: Int] = [:]
    /// Oldest first, at most one per watch session.
    var unsaved: [UnsavedCheckpoint] = []

    /// Of another account, or of a deleted history. The numbers go on: a write still on its way that fails is older than what follows.
    mutating func forget() { (last, unticked, unsaved) = ([:], [:], []) }
}

extension BeepbarEngine {
    // MARK: Commands

    /// `startAt` overrides the saved place for this opening (`recordings play --at`).
    func play(_ identity: String, courseID: Int64?, startAt: TimeInterval? = nil) -> CourseOutcome {
        let manual = state.recordings.added.lessons.first { RecordingsStudyState.identity($0.recording) == identity }
        if let refused = state.recordings.refusal(ofLesson: identity) { return .rejected(refused) }
        guard let recording = manual?.recording ?? state.recordings.recording(identity) else { return .rejected(.notFound) }
        // Play again on the same lecture does not end it.
        let isSame = recordingsRuntime.playback?.identity == identity
        let watched = isSame ? recordingsRuntime.playback : nil
        // The same lecture already being looked up serves this Play too (a double click): starting over would only
        // throw the first answer away (#194). Once the player has started, a Play starts the lecture again.
        if watched != nil, state.recordings.playback?.phase == .opening, recordingsRuntime.isFindingStream {
            if let startAt { recordingsRuntime.playback?.requestedStart = startAt }
            return CourseOutcome()
        }
        leavePlayback(closes: !isSame)
        // A preparation of this lecture is left to finish: the Play waits for it and finds it.
        recordingsRuntime.warm.dwell?.cancel()
        cancelPrepare(except: identity)
        recordingsRuntime.streams += 1
        recordingsRuntime.playback = PlaybackRuntime(recording: recording, identity: identity, watch: watched?.watch ?? recordingsRuntime.streams, firstStream: recordingsRuntime.streams)
        if let watched { recordingsRuntime.playback?.session = watched.session }
        recordingsRuntime.playback?.requestedStart = startAt
        state.recordings.playback = PlaybackSnapshot(
            lessonID: identity, courseID: manual?.courseID ?? courseID, title: RecmanPresentation.title(recording), streamID: recordingsRuntime.streams)
        // A lecture known only as a course's next one (the menu bar): its list is read after it.
        if manual == nil, let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear),
           state.recordings.listings[key]?.recordings == nil, isStale(key) { queueRecordings([key], force: false) }
        findStream(at: nil)
        return CourseOutcome()
    }

    /// `true`: something on screen changed. The place of a playing lecture is kept in memory only.
    func report(_ report: PlaybackReport, streamID: UInt64, position: TimeInterval, duration: TimeInterval?) -> Bool {
        guard var playback = recordingsRuntime.playback, let shown = state.recordings.playback,
              report == .closed ? (playback.firstStream...shown.streamID).contains(streamID) : shown.streamID == streamID else { return false }
        if let duration, duration.isFinite, duration > 0 { playback.duration = duration }
        var isKnown = position.isFinite && position >= 0 && shown.phase != .opening
        if report != .playing, let start = playback.awaitedStart, position < start { isKnown = false }
        if isKnown { playback.awaitedStart = nil }
        if isKnown { playback.position = position }
        switch report {
        case .playing:
            guard isKnown else { return false }
            if var episode = playback.episode {
                if let from = episode.resumedFrom, position - from >= RecordingStreamPolicy.stablePlayback { playback.episode = nil } else {
                    // A seek back counts from there.
                    episode.resumedFrom = min(episode.resumedFrom ?? position, position)
                    playback.episode = episode
                }
            }
            if let fraction = playback.fraction { playback.session.observe(fraction) }
            recordingsRuntime.playback = playback
            return false
        case .paused:
            if playback.episode?.resumedFrom != nil, !playback.isAtEnd { playback.episode?.studentPaused = true }
            recordingsRuntime.playback = playback
            checkpoint(closes: false)
        case .closed:
            recordingsRuntime.playback = playback
            leavePlayback(closes: true)
        }
        return true
    }

    /// `position` nil: it never started.
    func playbackFailed(_ cause: PlaybackFailureCause, streamID: UInt64, position: TimeInterval?) -> CourseOutcome {
        // A dead player can fail again while its recovery is on the way. One that was stopped can have gone on by itself.
        guard var playback = recordingsRuntime.playback, let shown = state.recordings.playback, shown.streamID == streamID,
              shown.phase == .ready || shown.phase == .stopped, shown.stream != nil else { return CourseOutcome() }
        if audioFailed(cause, position: position.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }) { return CourseOutcome() }
        guard let reported = position, reported.isFinite, reported >= 0 else {
            openInBrowser()
            return CourseOutcome()
        }
        let now = platform.clock.now()
        if cause == .stale || playback.episode?.studentPaused == true { playback.episode = nil }
        let episode = playback.episode ?? PlaybackEpisode(startedAt: now)
        playback.episode = episode
        let position = max(reported, playback.awaitedStart ?? 0)
        playback.position = position
        recordingsRuntime.playback = playback
        checkpoint(closes: false)
        // A search would take the sign-in's browser and end it.
        if state.recordings.access == .signingIn { stopPlayback(Self.signInToPlay) }
        else if episode.mayRetry(cause, now: now) { recover(at: position) } else { openInBrowser() }
        return CourseOutcome()
    }

    // MARK: The place

    /// The lecture leaves the player: its place is saved, a search for its stream ends.
    /// `closes`: by the student's choice, which completes a lecture near its end. Quitting does not.
    func leavePlayback(closes: Bool) {
        guard recordingsRuntime.playback != nil else { state.recordings.playback = nil; return }
        let phase = state.recordings.playback?.phase
        if recordingsRuntime.playback?.position != nil { checkpoint(closes: closes) }
        stopAudio()
        recordingsRuntime.playback = nil
        state.recordings.playback = nil
        recordingsRuntime.retry?.cancel()
        recordingsRuntime.retry = nil
        if phase == .opening || phase == .recovering, recordingsRuntime.isFindingStream { resumeLists(interruptRecordings()) }
    }

    /// The place is saved at once. The progress goes through the history; what cannot be saved waits for the next checkpoint.
    private func checkpoint(closes: Bool) {
        guard var playback = recordingsRuntime.playback, let position = playback.position, let owner = recordingsRuntime.identity?.owner else { return }
        if let fraction = playback.fraction { playback.session.observe(fraction) }
        recordingsRuntime.checkpoints.count += 1
        playback.session.stamp(recordingsRuntime.checkpoints.count)
        recordingsRuntime.playback = playback
        let (recording, session, identity) = (playback.recording, playback.session, playback.identity)
        let leavesWatchlist = RecordingWatchProgress.removesFromWatchlist(session, closes: closes)
        if ManualWebexLesson.isManual(recording) {
            updateAdded(recording.id) { lesson in
                if let entry = RecordingWatchProgress.applyCheckpoint(lesson.progress, session: session, closes: closes) { lesson.progress = entry }
                _ = lesson.learn(title: nil, duration: playback.duration)
                if leavesWatchlist, lesson.courseID != nil { lesson.isWatchlisted = false }
            }
        } else if let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear) {
            recordingsRuntime.checkpoints.last[identity] = session.sequence
            recordingsRuntime.checkpoints.unsaved.removeAll { $0.watch == playback.watch } // this one includes it
            saveAgain()
            save(UnsavedCheckpoint(recording: recording, key: key, watch: playback.watch, session: session, closes: closes,
                                   removal: leavesWatchlist ? planRemoval(identity) : nil))
        }
        let update = RecordingPlaybackProgress.update(position: position, duration: playback.duration)
        var points = resumePoints(owner: owner)
        if points.apply(update, for: identity) { storeResumePoints(points) }
    }

    private func save(_ checkpoint: UnsavedCheckpoint) {
        write([checkpoint.recording], in: checkpoint.key, event: .checkpoint(session: checkpoint.session, closes: checkpoint.closes), failed: { engine in
            engine.platform.log.log(.error, "recordings progress not saved, kept for the next checkpoint")
            engine.recordingsRuntime.checkpoints.unsaved.append(checkpoint)
            if engine.recordingsRuntime.checkpoints.unsaved.count > CheckpointRuntime.limit { engine.recordingsRuntime.checkpoints.unsaved.removeFirst() }
        }) { engine in
            if let removal = checkpoint.removal { engine.takeOffWatchlist(RecordingsStudyState.identity(checkpoint.recording), removal) }
        }
    }

    /// They come after what was written since they failed: a tick taken away meanwhile stays away, and a newer place stays.
    func saveAgain() {
        let waiting = recordingsRuntime.checkpoints.unsaved
        recordingsRuntime.checkpoints.unsaved = []
        for var checkpoint in waiting {
            let identity = RecordingsStudyState.identity(checkpoint.recording)
            if checkpoint.session.sequence <= recordingsRuntime.checkpoints.unticked[identity, default: 0] { checkpoint.session.resetCrossing() }
            if checkpoint.session.sequence < recordingsRuntime.checkpoints.last[identity, default: 0] {
                checkpoint.session.supersedePosition()
                checkpoint.removal = nil
            }
            save(checkpoint)
        }
    }

    /// Another account's are never read, and are kept (#916).
    private func resumePoints(owner: Int) -> RecordingResumePoints {
        guard let data = RecordingsAccountSlot.data(RecordingsKey.resume, owner: owner, read: resumeData),
              let saved = try? PropertyListDecoder().decode(RecordingResumePoints.self, from: data) else { return RecordingResumePoints(owner: owner) }
        return saved
    }

    private func storeResumePoints(_ points: RecordingResumePoints) {
        let settings = platform.settings
        let write: (String, Data?) -> Void = { settings.set($1.map { .data($0) }, for: $0) }
        if points.entries.isEmpty {
            RecordingsAccountSlot.remove(RecordingsKey.resume, owner: points.owner, read: resumeData, write: write)
        } else if let data = try? PropertyListEncoder().encode(points) {
            RecordingsAccountSlot.store(data, in: RecordingsKey.resume, owner: points.owner, read: resumeData, write: write)
        }
    }

    private func resumeData(_ key: String) -> Data? {
        if case .data(let data)? = platform.settings.value(key) { data } else { nil }
    }

    // MARK: The link

    func findLink(_ identity: String) -> CourseOutcome {
        recordingsRuntime.pendingLink = nil
        let manual = state.recordings.added.lessons.first { RecordingsStudyState.identity($0.recording) == identity }
        if let refused = state.recordings.refusal(ofLesson: identity) { return .rejected(refused) }
        guard let recording = manual?.recording ?? state.recordings.recording(identity) else { return .rejected(.notFound) }
        guard let owner = recordingsRuntime.identity?.owner else { return .rejected(.state) }
        let playing = recordingsRuntime.playback?.identity == identity ? recordingsRuntime.playback?.player : nil
        if let known = ManualWebexLesson.playerLink(for: recording) ?? playing ?? recordingsRuntime.links.link(owner: owner, identity: identity, now: platform.clock.now()) {
            state.recordings.link = LessonLink(lessonID: identity, url: known)
            seen(recording)
            return CourseOutcome()
        }
        // The lecture that is about to play goes first, and mostly brings the link with it.
        if isOpeningPlayback {
            recordingsRuntime.pendingLink = identity
            state.recordings.link = LessonLink(lessonID: identity)
            return CourseOutcome()
        }
        recordingsRuntime.queue = interruptRecordings()
        state.recordings.link = LessonLink(lessonID: identity)
        startRecordingsWorker { engine, epoch in
            await engine.lookUpLink(of: recording, identity: identity, owner: owner, epoch: epoch)
            guard epoch == engine.recordingsRuntime.epoch else { return }
            await engine.drainRecordings(epoch: epoch)
        }
        return CourseOutcome()
    }

    var isOpeningPlayback: Bool {
        guard let phase = state.recordings.playback?.phase else { return false }
        return phase == .opening || phase == .recovering
    }

    /// Nothing is being opened any more.
    func findPendingLink() {
        guard let identity = recordingsRuntime.pendingLink, !isOpeningPlayback else { return }
        if findLink(identity).rejection != nil { state.recordings.link = LessonLink(lessonID: identity, problem: Self.signInToPlay) }
        publish([.recordings], rejection: nil)
    }

    /// Opened, whatever with.
    private func seen(_ recording: RecmanRecording) {
        guard !ManualWebexLesson.isManual(recording), let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear) else { return }
        acknowledgeRecordings([recording.id], in: key)
    }

    private func lookUpLink(of recording: RecmanRecording, identity: String, owner: Int, epoch: UInt64) async {
        var browser = recordingsRuntime.browser
        if browser == nil { browser = await openRecordingsBrowser(epoch: epoch, cookies: nil) }
        guard epoch == recordingsRuntime.epoch else { return }
        var found = LessonLink(lessonID: identity)
        var isOver = false
        if let browser {
            do {
                let link = try await browser.playbackURL(for: recording)
                guard epoch == recordingsRuntime.epoch else { return }
                recordingsRuntime.browserHasCandidate = false // only an archive lecture gets here
                recordingsRuntime.links.store(link, owner: owner, identity: identity, now: platform.clock.now())
                found.url = link
                seen(recording)
                if recordingsRuntime.browserHasSession { await saveRecordingsSession(browser, epoch: epoch) }
                guard epoch == recordingsRuntime.epoch else { return }
            } catch {
                guard epoch == recordingsRuntime.epoch else { return }
                if dropRefusedCandidate(error) { return await lookUpLink(of: recording, identity: identity, owner: owner, epoch: epoch) }
                isOver = error as? RecmanBrowserError == .needsSignIn
                found.problem = isOver ? Self.signInToPlay : RecordingsProblem(error).message
            }
        } else { found.problem = Self.signInToPlay }
        if isOver { sessionLapsed() }
        state.recordings.link = found
        publish([.recordings], rejection: nil)
    }

    // MARK: The stream

    private func recover(at position: TimeInterval) {
        guard let episode = recordingsRuntime.playback?.episode else { return }
        stopAudio()
        state.recordings.playback?.phase = .recovering
        let delay = RecordingStreamPolicy.delays[min(episode.attempts, RecordingStreamPolicy.delays.count - 1)]
        guard delay > 0 else { return findStream(at: position) }
        let (clock, streamID) = (platform.clock, state.recordings.playback?.streamID)
        let deadline = clock.now().addingTimeInterval(delay)
        recordingsRuntime.retry?.cancel()
        recordingsRuntime.retry = Task { [weak self] in
            do { try await clock.sleep(until: deadline) } catch { return }
            await self?.retryStream(streamID, at: position)
        }
    }

    private func retryStream(_ streamID: UInt64?, at position: TimeInterval) {
        guard !Task.isCancelled, let shown = state.recordings.playback, shown.phase == .recovering, shown.streamID == streamID else { return }
        recordingsRuntime.retry = nil
        findStream(at: position)
    }

    /// Before any list: what was being read is read again afterwards. `at`: the place of a recovery.
    private func findStream(at position: TimeInterval?) {
        // Back in the queue at once: a search that is itself interrupted must not take them with it.
        recordingsRuntime.queue = interruptRecordings()
        recordingsRuntime.isFindingStream = true
        if position != nil { recordingsRuntime.playback?.episode?.attempts += 1 }
        startRecordingsWorker { engine, epoch in
            await engine.lookUpStream(at: position, epoch: epoch)
            guard epoch == engine.recordingsRuntime.epoch else { return }
            engine.recordingsRuntime.isFindingStream = false
            await engine.drainRecordings(epoch: epoch)
        }
    }

    private func lookUpStream(at position: TimeInterval?, epoch: UInt64) async {
        guard let playback = recordingsRuntime.playback, let owner = recordingsRuntime.identity?.owner else { return }
        let (recording, identity) = (playback.recording, playback.identity)
        let isManual = ManualWebexLesson.isManual(recording)
        var browser = recordingsRuntime.browser
        // Whether a slow Play found the browser open, and where the Webex address came from: never the address.
        if position == nil {
            let email = state.recordings.email == nil ? "none" : recordingsRuntime.address.isFromProfile ? "profile" : "confirmed"
            platform.log.log(.info, "play: start session=\(browser == nil ? "cold" : "warm") email=\(email)")
        }
        if browser == nil { browser = await openRecordingsBrowser(epoch: epoch, cookies: nil, mayBeEmpty: isManual) }
        guard epoch == recordingsRuntime.epoch else { return }
        guard let browser else { return stopPlayback(Self.signInToPlay) }
        do {
            let known = playback.player ?? recordingsRuntime.links.link(owner: owner, identity: identity, now: platform.clock.now())
            // Never for a recovery: what broke off needs a fresh one.
            var prepared: RecordingStream?
            if position == nil { prepared = takePrepared(identity, owner: owner) }
            let stream: RecordingStream
            if let prepared { stream = prepared } else { stream = try await askStream(of: recording, player: known, browser: browser, owner: owner) }
            guard epoch == recordingsRuntime.epoch else { return }
            if let player = stream.player { recordingsRuntime.links.store(player, owner: owner, identity: identity, now: platform.clock.now()) }
            recordingsRuntime.warm.ticketConfirmedAt = platform.clock.now()
            show(stream, startAt: position ?? playback.requestedStart ?? resumeStart(identity, owner: owner))
            // Asked for without a known player, an archive lecture's stream comes through the archive.
            if prepared == nil, known == nil, !isManual { recordingsRuntime.browserHasCandidate = false }
            // A refused browser is closed and nothing of it is saved, whatever has taken its place meanwhile.
            guard await checkCandidate(browser, epoch: epoch), epoch == recordingsRuntime.epoch else { return }
            if state.recordings.access == .ready, recordingsRuntime.browserHasSession { await saveRecordingsSession(browser, epoch: epoch) }
        } catch {
            guard epoch == recordingsRuntime.epoch else { return }
            let failure = error as? RecmanStreamFailure
            if dropRefusedCandidate(failure?.underlying ?? error) { return await lookUpStream(at: position, epoch: epoch) }
            await streamNotFound(failure?.underlying ?? error, player: failure?.player, at: position, browser: browser, epoch: epoch)
        }
    }

    /// A sign-in's cookies Polimi does not honour must not cost a file that still works: closes their browser, so that
    /// the next opening reads the file. True once per candidate, which the opening used up.
    private func dropRefusedCandidate(_ error: any Error) -> Bool {
        guard recordingsRuntime.browserHasCandidate, error as? RecmanBrowserError == .needsSignIn else { return false }
        closeRecordingsBrowser()
        return true
    }

    /// A stream that did not need the archive (added lesson, known player, prepared) leaves the sign-in's cookies
    /// untried, and they are used up with this browser: the archive is asked now, hidden, with the video already on.
    /// Refused, they go; unanswered, they stay unsaved until a list or a link proves them. `false`: they were refused.
    private func checkCandidate(_ browser: any RecordingsBrowser, epoch: UInt64) async -> Bool {
        guard recordingsRuntime.browserHasCandidate else { return true }
        do { try await browser.warmArchive() } catch {
            guard epoch == recordingsRuntime.epoch else { return false }
            guard dropRefusedCandidate(error) else { return true }
            // Nothing else was asked that would find out there is no session left, and a page only asks for the
            // sign-in when told (#905). A saved file, or a newer sign-in's cookies, is still to be tried: not lapsed.
            let other = await savedRecordingsCookies(epoch: epoch)
            if epoch == recordingsRuntime.epoch, other.isEmpty { sessionLapsed() }
            return false
        }
        guard epoch == recordingsRuntime.epoch else { return false }
        recordingsRuntime.browserHasCandidate = false
        return true
    }

    /// The address Webex wants is asked of WeBeep only when Webex wants it.
    private func askStream(of recording: RecmanRecording, player: URL?, browser: any RecordingsBrowser, owner: Int) async throws -> RecordingStream {
        func ask(_ player: URL?, _ email: PolimiEmail?) async throws -> RecordingStream {
            if let player { return try await browser.recoverStream(for: recording, player: player, email: email) }
            return try await browser.stream(for: recording, email: email)
        }
        do { return try await ask(player, state.recordings.email) } catch {
            let failure = error as? RecmanStreamFailure
            guard state.recordings.email == nil, (failure?.underlying ?? error) as? RecmanBrowserError == .needsEmail else { throw error }
            await learnEmail(owner: owner)
            guard recordingsRuntime.identity?.owner == owner, let email = state.recordings.email else { throw error }
            try Task.checkCancellation()
            return try await ask(failure?.player ?? player, email)
        }
    }

    func resumeStart(_ identity: String, owner: Int) -> TimeInterval? {
        RecordingPlaybackProgress.startAt(stored: resumePoints(owner: owner).position(for: identity))
    }

    private func show(_ stream: RecordingStream, startAt: TimeInterval?) {
        guard let playback = recordingsRuntime.playback else { return }
        stopAudio()
        recordingsRuntime.playback?.player = stream.player
        recordingsRuntime.playback?.original = stream.url
        recordingsRuntime.playback?.episode?.resumedFrom = nil
        recordingsRuntime.playback?.duration = playback.duration ?? stream.duration
        recordingsRuntime.playback?.awaitedStart = startAt
        if let start = RecordingWatchProgress.fraction(position: startAt ?? 0, playerDuration: stream.duration, archiveMinutes: playback.recording.minutes) {
            recordingsRuntime.playback?.session.observe(start)
        }
        recordingsRuntime.streams += 1
        state.recordings.playback?.phase = .ready
        state.recordings.playback?.streamID = recordingsRuntime.streams
        state.recordings.playback?.stream = stream.url
        state.recordings.playback?.startAt = startAt
        state.recordings.playback?.keepsPlace = false
        state.recordings.playback?.duration = stream.duration
        state.recordings.playback?.problem = nil
        if ManualWebexLesson.isManual(playback.recording) {
            updateAdded(playback.recording.id) { _ = $0.learn(title: stream.title, duration: stream.duration, recordedAt: stream.recordedAt) }
            if let lesson = state.recordings.added.lesson(id: playback.recording.id) { state.recordings.playback?.title = RecmanPresentation.title(lesson.recording) }
        } else { seen(playback.recording) }
        if recordingsRuntime.pendingLink == playback.identity, let link = stream.player {
            recordingsRuntime.pendingLink = nil
            state.recordings.link = LessonLink(lessonID: playback.identity, url: link)
        }
        startAudio()
        publish([.recordings], rejection: nil)
    }

    private func streamNotFound(_ cause: any Error, player: URL?, at position: TimeInterval?, browser: any RecordingsBrowser, epoch: UInt64) async {
        guard let playback = recordingsRuntime.playback else { return }
        // The type and never the text: it could carry an address.
        platform.log.log(.info, "stream not found: \(PlaybackDiagnostics.errorName(cause))")
        if cause is CancellationError {
            // The student closed the sign-in window.
            if position != nil { return stopPlayback(Self.signInToPlay) }
            recordingsRuntime.playback = nil
            state.recordings.playback = nil
            return publish([.recordings], rejection: nil)
        }
        switch cause as? RecmanBrowserError {
        case .needsSignIn:
            stopPlayback(Self.signInToPlay)
            if !ManualWebexLesson.isManual(playback.recording) { sessionLapsed() }
        case .unavailable:
            if let position, let episode = playback.episode, episode.mayRetry(.recoverable, now: platform.clock.now()) {
                recover(at: position)
                publish([.recordings], rejection: nil)
            } else if let link = playback.player, position != nil { showBrowserLink(link) }
            else { stopPlayback(RecordingsProblem.unavailable.message) }
        case .needsEmail: stopPlayback(RecordingsProblem.playbackUnavailable.message)
        default:
            if let owner = recordingsRuntime.identity?.owner { recordingsRuntime.links.discard(owner: owner, identity: playback.identity) }
            if let link = player ?? ManualWebexLesson.playerLink(for: playback.recording) { return showBrowserLink(link) }
            do {
                let link = try await browser.playbackURL(for: playback.recording)
                guard epoch == recordingsRuntime.epoch else { return }
                showBrowserLink(link)
            } catch {
                guard epoch == recordingsRuntime.epoch else { return }
                guard error as? RecmanBrowserError == .needsSignIn else { return stopPlayback(RecordingsProblem(error).message) }
                stopPlayback(Self.signInToPlay)
                sessionLapsed()
            }
        }
    }

    /// The stream was found, but it does not play: Webex's page of it is the last resort.
    private func openInBrowser() {
        guard let playback = recordingsRuntime.playback else { return }
        if let owner = recordingsRuntime.identity?.owner { recordingsRuntime.links.discard(owner: owner, identity: playback.identity) }
        if let link = playback.player ?? ManualWebexLesson.playerLink(for: playback.recording) { showBrowserLink(link) }
        else { stopPlayback(RecordingsProblem.playbackUnavailable.message) }
    }

    private func showBrowserLink(_ link: URL) {
        stopAudio()
        state.recordings.playback?.phase = .browser
        state.recordings.playback?.stream = nil
        state.recordings.playback?.browserLink = link
        publish([.recordings], rejection: nil)
    }

    func stopPlayback(_ problem: BilingualText) {
        guard state.recordings.playback != nil else { return }
        stopAudio()
        state.recordings.playback?.phase = .stopped
        state.recordings.playback?.problem = problem
        publish([.recordings], rejection: nil)
    }

    static let signInToPlay = BilingualText("Accedi di nuovo con Polimi per continuare.", "Sign in with Polimi again to continue.")
}

extension PlaybackRuntime {
    var fraction: Double? {
        position.flatMap { RecordingWatchProgress.fraction(position: $0, playerDuration: duration, archiveMinutes: recording.minutes) }
    }
    /// A pause that is the end of the lecture is not the student's.
    var isAtEnd: Bool {
        guard let position, let duration else { return false }
        return position > duration - RecordingPlaybackProgress.startMargin
    }
}
