import BeepbarCore
import Foundation

// The quiet work ahead of a Play (#488): the warm browser, the Webex ticket, the lecture prepared on intent and the
// details of a lesson added by link. The non-UI half of `RecordingsController.warmUp` and `lectureIntent`. The host
// only sends signals; nothing here shows a window, signs in, marks a lecture as opened or changes `access`.
//
// Order: quiet jobs run one at a time and start only while no worker runs. A worker that starts meanwhile waits for
// the job under way, so the browser never serves two at once; a job nobody should wait for is cancelled first.

enum QuietJob: Equatable {
    case warm(appIsActive: Bool, pageIsVisible: Bool, signal: BrowserWarmSignal)
    case prepare(RecmanRecording, identity: String, intent: PlaybackIntent)
    /// Date and length of a lesson added by link (4.0.x, #289).
    case learn(String)

    var isPrepare: Bool { if case .prepare = self { true } else { false } }
}

struct PreparedRuntime {
    var owner: Int
    var identity: String
    var stream: RecordingStream
    var at: Date
}

struct WarmRuntime {
    var queue: [QuietJob] = []
    var running: QuietJob?
    /// Drains `queue`. `job` is the one under way, cancellable on its own.
    var task: Task<Void, Never>?
    var job: Task<Void, Never>?
    /// A task of an identity or a sign-in that is over.
    var retired: Task<Void, Never>?
    /// Bumped when what is going on belongs to nobody any more. Unlike `RecordingsRuntime.epoch`, not by a Play:
    /// the Play waits for the job and uses what it did.
    var epoch: UInt64 = 0
    var lastSignal: Date?
    var failedAt: Date?
    /// Polimi wants the user: no more warming until a sign-in (each try walks the single sign-on).
    var stopped = false
    /// When the Webex ticket was last seen to work, and when a renewal last failed (`WebexTicketWarmPolicy`).
    var ticketConfirmedAt: Date?
    var ticketFailedAt: Date?
    var prepared: PreparedRuntime?
    var lastPrepareAt: Date?
    /// The waits: each exists only while it has something to end.
    var close: Task<Void, Never>?
    var dwell: Task<Void, Never>?
    var expiry: Task<Void, Never>?
}

extension BeepbarEngine {
    // MARK: Signals

    func warmUp(_ signal: BrowserWarmSignal, appIsActive: Bool, pageIsVisible: Bool) {
        guard recordingsRuntime.identity != nil, !state.isShutDown else { return }
        let context = warmContext(appIsActive: appIsActive, pageIsVisible: pageIsVisible)
        guard case .warm = BrowserWarmPolicy.earlyDecision(signal: signal, context: context) else { return }
        let isIdle = recordingsRuntime.worker == nil && recordingsRuntime.warm.task == nil
        // Open or busy already: the signal only moves the close out. But an idle browser whose ticket is due gets a job.
        if recordingsRuntime.browser != nil || !isIdle {
            guard isIdle, webexTicketDecision() == .renew else {
                recordingsRuntime.warm.lastSignal = platform.clock.now()
                if isIdle { releaseRecordingsBrowser() }
                return
            }
        }
        enqueueQuiet(.warm(appIsActive: appIsActive, pageIsVisible: pageIsVisible, signal: signal))
    }

    /// `lessonID` nil: the pointer left.
    func playbackIntent(_ intent: PlaybackIntent, lessonID: String?) {
        recordingsRuntime.warm.dwell?.cancel()
        recordingsRuntime.warm.dwell = nil
        guard let lessonID, !state.isShutDown else { return }
        guard intent == .hover else { return prepare(lessonID, intent: intent) }
        let clock = platform.clock
        let deadline = clock.now().addingTimeInterval(PlaybackPreparePolicy.defaultDwell)
        recordingsRuntime.warm.dwell = Task { [weak self] in
            do { try await clock.sleep(until: deadline) } catch { return }
            await self?.dwellEnded(lessonID)
        }
    }

    private func dwellEnded(_ lessonID: String) {
        guard !Task.isCancelled else { return }
        recordingsRuntime.warm.dwell = nil
        prepare(lessonID, intent: .hover)
    }

    private func prepare(_ identity: String, intent: PlaybackIntent) {
        // A Play or a recovery is the real work: never queue behind or beside it.
        guard recordingsRuntime.identity != nil, !isOpeningPlayback else { return }
        let added = state.recordings.added.lessons.first { RecordingsStudyState.identity($0.recording) == identity }
        guard let recording = added?.recording ?? state.recordings.recording(identity) else { return }
        guard case .prepare = PlaybackPreparePolicy.earlyDecision(intent: intent, context: prepareContext(identity)) else { return }
        // One at a time: whatever another lecture had queued or running gives way.
        cancelPrepare(except: identity)
        enqueueQuiet(.prepare(recording, identity: identity, intent: intent))
    }

    /// Drops the preparations queued, and stops the running one unless it is `identity`'s.
    func cancelPrepare(except identity: String?) {
        recordingsRuntime.warm.queue.removeAll { $0.isPrepare }
        if case .prepare(_, let running, _) = recordingsRuntime.warm.running, running != identity { recordingsRuntime.warm.job?.cancel() }
    }

    /// Before a worker starts: nothing waits for the lookup of an added lesson.
    func cancelQuietLearning() {
        if case .learn = recordingsRuntime.warm.running { recordingsRuntime.warm.job?.cancel() }
    }

    func learnAddedLesson(_ id: String) {
        guard state.recordings.access == .ready, !state.isShutDown else { return }
        enqueueQuiet(.learn(id))
    }

    // MARK: Gates

    private func warmContext(appIsActive: Bool, pageIsVisible: Bool) -> BrowserWarmPolicy.Context {
        let warm = recordingsRuntime.warm
        return BrowserWarmPolicy.Context(
            isEnabled: recordingsRuntime.identity != nil, isReady: state.recordings.access == .ready && usableCandidate == nil, appIsActive: appIsActive,
            pageIsVisible: pageIsVisible, lowPowerMode: false, network: nil,
            secondsSinceFailure: warm.failedAt.map { platform.clock.now().timeIntervalSince($0) }, stoppedUntilSignIn: warm.stopped)
    }

    /// Low Power Mode and the network, which takes a moment to read.
    private func measured(_ context: BrowserWarmPolicy.Context) async -> BrowserWarmPolicy.Context {
        var context = context
        context.lowPowerMode = platform.power.isLowPower
        if !context.lowPowerMode {
            let network = await platform.network.current()
            context.network = NetworkPathConditions(isSatisfied: network.isReachable,
                                                    isExpensive: network.constraint == .hotspot || network.constraint == .metered,
                                                    isConstrained: network.constraint == .lowDataMode)
        }
        return context
    }

    private func prepareContext(_ identity: String) -> PlaybackPreparePolicy.Context {
        let warm = recordingsRuntime.warm
        let now = platform.clock.now()
        let held = warm.prepared.flatMap { $0.identity == identity ? now.timeIntervalSince($0.at) : nil }
        let inFlight: Bool = if case .prepare(_, identity, _) = warm.running { true } else {
            warm.queue.contains { if case .prepare(_, identity, _) = $0 { true } else { false } }
        }
        return PlaybackPreparePolicy.Context(
            gate: warmContext(appIsActive: true, pageIsVisible: true),
            secondsSinceLastPrepare: warm.lastPrepareAt.map { now.timeIntervalSince($0) },
            heldAgeOfSame: held ?? (inFlight ? 0 : nil), isPlaying: state.recordings.playback?.lessonID == identity)
    }

    private func webexTicketDecision() -> WebexTicketWarmPolicy.Decision {
        let warm = recordingsRuntime.warm
        let now = platform.clock.now()
        return WebexTicketWarmPolicy.decision(
            confirmedAge: warm.ticketConfirmedAt.map { now.timeIntervalSince($0) },
            secondsSinceFailure: warm.ticketFailedAt.map { now.timeIntervalSince($0) },
            hasEmail: state.recordings.email != nil || platform.recordings?.profileEmail != nil)
    }

    // MARK: The queue

    private func enqueueQuiet(_ job: QuietJob) {
        if case .warm = job, recordingsRuntime.warm.queue.contains(where: { if case .warm = $0 { true } else { false } }) { return }
        recordingsRuntime.warm.queue.append(job)
        startQuiet()
    }

    /// Also when a worker ends.
    func startQuiet() {
        guard recordingsRuntime.worker == nil, recordingsRuntime.warm.task == nil, !recordingsRuntime.warm.queue.isEmpty else { return }
        let epoch = recordingsRuntime.warm.epoch
        let earlier = (recordingsRuntime.retired, recordingsRuntime.warm.retired)
        intake.beginWork()
        recordingsRuntime.warm.task = Task { [weak self, intake] in
            defer { intake.endWork() }
            await earlier.0?.value
            await earlier.1?.value
            await self?.drainQuiet(epoch: epoch)
        }
    }

    private func drainQuiet(epoch: UInt64) async {
        while epoch == recordingsRuntime.warm.epoch, recordingsRuntime.worker == nil, !recordingsRuntime.warm.queue.isEmpty {
            let job = recordingsRuntime.warm.queue.removeFirst()
            recordingsRuntime.warm.running = job
            let task = Task { await self.run(job, epoch: epoch) }
            recordingsRuntime.warm.job = task
            await task.value
            guard epoch == recordingsRuntime.warm.epoch else { return }
            recordingsRuntime.warm.running = nil
            recordingsRuntime.warm.job = nil
        }
        guard epoch == recordingsRuntime.warm.epoch else { return }
        recordingsRuntime.warm.task = nil
        if recordingsRuntime.worker == nil { releaseRecordingsBrowser() }
    }

    private func run(_ job: QuietJob, epoch: UInt64) async {
        switch job {
        case .warm(let appIsActive, let pageIsVisible, let signal): await warm(signal, appIsActive: appIsActive, pageIsVisible: pageIsVisible, epoch: epoch)
        case .prepare(let recording, let identity, let intent): await prepare(recording, identity: identity, intent: intent, epoch: epoch)
        case .learn(let id): await learn(id, epoch: epoch)
        }
    }

    /// The browser for a quiet job: the open one, or one with the saved session. `nil` without a session: a student who
    /// never signed in costs no browser. Deletes nothing and leaves `access` alone, which is the work of real requests.
    private func quietBrowser(epoch: UInt64) async -> (any RecordingsBrowser)? {
        guard epoch == recordingsRuntime.warm.epoch, !Task.isCancelled else { return nil }
        if let browser = recordingsRuntime.browser { return recordingsRuntime.browserHasSession ? browser : nil }
        guard let recordings = platform.recordings, let vault = recordingsVault(), let owner = recordingsRuntime.identity?.owner,
              state.recordings.access == .ready, usableCandidate == nil,
              platform.settings.value(RecordingsKey.sessionDiscarded) != .bool(true) else { return nil }
        guard case .session(let saved) = await vault.load(now: platform.clock.now()).value, saved.ownerUserID == owner, !saved.cookies.isEmpty,
              epoch == recordingsRuntime.warm.epoch, !Task.isCancelled else { return nil }
        let browser = await recordings.makeBrowser()
        guard epoch == recordingsRuntime.warm.epoch, recordingsRuntime.browser == nil else { await browser.close(); return nil }
        recordingsRuntime.browser = browser
        recordingsRuntime.browserHasSession = true
        recordingsRuntime.browserHasCandidate = false // the file's cookies
        recordingsRuntime.browserSignedInAnew = false
        await browser.open(cookies: saved.cookies)
        return epoch == recordingsRuntime.warm.epoch ? browser : nil
    }

    // MARK: Jobs

    private func warm(_ signal: BrowserWarmSignal, appIsActive: Bool, pageIsVisible: Bool, epoch: UInt64) async {
        let context = await measured(warmContext(appIsActive: appIsActive, pageIsVisible: pageIsVisible))
        guard epoch == recordingsRuntime.warm.epoch, case .warm = BrowserWarmPolicy.decision(signal: signal, context: context),
              let browser = await quietBrowser(epoch: epoch) else { return }
        recordingsRuntime.warm.lastSignal = platform.clock.now()
        do {
            try await browser.warmArchive()
            guard epoch == recordingsRuntime.warm.epoch else { return }
            recordingsRuntime.warm.failedAt = nil
            try await renewWebexTicket(browser, epoch: epoch)
        } catch {
            guard epoch == recordingsRuntime.warm.epoch, !(error is CancellationError) else { return }
            switch error as? RecmanBrowserError {
            case .needsSignIn, .unrecognized: recordingsRuntime.warm.stopped = true
            default: recordingsRuntime.warm.failedAt = platform.clock.now()
            }
            platform.log.log(.info, "warm-up stopped: \(PlaybackDiagnostics.errorName(error))")
            recordingsRuntime.warm.lastSignal = nil
        }
    }

    /// After the archive: the hidden Webex sign-in a Play would otherwise wait for. A failure only backs off. Capped, so
    /// that a Play behind it waits no longer than for a sign-in of its own.
    private func renewWebexTicket(_ browser: any RecordingsBrowser, epoch: UInt64) async throws {
        guard webexTicketDecision() == .renew, let owner = recordingsRuntime.identity?.owner else { return }
        if state.recordings.email == nil { await learnEmail(owner: owner) }
        guard epoch == recordingsRuntime.warm.epoch else { return }
        try Task.checkCancellation()
        guard let email = state.recordings.email else { recordingsRuntime.warm.ticketFailedAt = platform.clock.now(); return }
        let renewal = Task { try await browser.renewWebexTicket(email: email) }
        let clock = platform.clock
        let deadline = clock.now().addingTimeInterval(WebexTicketWarmPolicy.renewalCap)
        let cap = Task {
            do { try await clock.sleep(until: deadline) } catch { return }
            renewal.cancel()
        }
        let result = await withTaskCancellationHandler { await renewal.result } onCancel: { renewal.cancel(); cap.cancel() }
        cap.cancel()
        try Task.checkCancellation()
        guard epoch == recordingsRuntime.warm.epoch else { return }
        switch result {
        case .success:
            recordingsRuntime.warm.ticketConfirmedAt = platform.clock.now()
            recordingsRuntime.warm.ticketFailedAt = nil
        case .failure(let error):
            recordingsRuntime.warm.ticketFailedAt = platform.clock.now()
            platform.log.log(.info, "Webex ticket not renewed: \(PlaybackDiagnostics.errorName(error))")
        }
        // The sign-in leaves the page blank: back on the archive, so that a Play still finds it.
        do { try await browser.warmArchive() } catch is CancellationError { throw CancellationError() } catch {}
    }

    private func prepare(_ recording: RecmanRecording, identity: String, intent: PlaybackIntent, epoch: UInt64) async {
        var context = prepareContext(identity)
        // Itself: it must not count as already in flight.
        context.heldAgeOfSame = recordingsRuntime.warm.prepared.flatMap { $0.identity == identity ? platform.clock.now().timeIntervalSince($0.at) : nil }
        context.gate = await measured(context.gate)
        guard epoch == recordingsRuntime.warm.epoch, !Task.isCancelled,
              case .prepare = PlaybackPreparePolicy.decision(intent: intent, context: context),
              let owner = recordingsRuntime.identity?.owner else { return }
        recordingsRuntime.warm.lastPrepareAt = platform.clock.now()
        recordingsRuntime.warm.lastSignal = platform.clock.now()
        guard let browser = await quietBrowser(epoch: epoch) else { return }
        let remembered = recordingsRuntime.links.link(owner: owner, identity: identity, now: platform.clock.now())
        let stream: RecordingStream
        do { stream = try await browser.prepareStream(for: recording, player: remembered) } catch {
            // Silent: the next Play does the work, as it would have.
            return platform.log.log(.info, "lecture not prepared: \(PlaybackDiagnostics.errorName(error))")
        }
        guard epoch == recordingsRuntime.warm.epoch, !Task.isCancelled else { return }
        let now = platform.clock.now()
        recordingsRuntime.warm.ticketConfirmedAt = now
        if let link = stream.player { recordingsRuntime.links.store(link, owner: owner, identity: identity, now: now) }
        recordingsRuntime.warm.prepared = PreparedRuntime(owner: owner, identity: identity, stream: stream, at: now)
        state.recordings.prepared = PreparedStream(lessonID: identity, stream: stream.url, startAt: resumeStart(identity, owner: owner))
        expirePrepared(at: now.addingTimeInterval(PlaybackPreparePolicy.defaultTimeToLive))
        publish([.recordings], rejection: nil)
    }

    private func expirePrepared(at deadline: Date) {
        recordingsRuntime.warm.expiry?.cancel()
        let clock = platform.clock
        recordingsRuntime.warm.expiry = Task { [weak self] in
            do { try await clock.sleep(until: deadline) } catch { return }
            await self?.preparedExpired()
        }
    }

    private func preparedExpired() {
        guard !Task.isCancelled, recordingsRuntime.warm.prepared != nil else { return }
        forgetPrepared()
        publish([.recordings], rejection: nil)
    }

    /// Spent, expired, or of what is gone. The caller publishes.
    func forgetPrepared() {
        recordingsRuntime.warm.expiry?.cancel()
        recordingsRuntime.warm.expiry = nil
        recordingsRuntime.warm.prepared = nil
        state.recordings.prepared = nil
    }

    /// The prepared stream, if this Play may use it. Whatever is held is spent with the Play.
    func takePrepared(_ identity: String, owner: Int) -> RecordingStream? {
        let held = recordingsRuntime.warm.prepared
        let status = PlaybackPreparePolicy.status(
            heldOwner: held?.owner, heldIdentity: held?.identity, age: held.map { platform.clock.now().timeIntervalSince($0.at) },
            owner: owner, identity: identity)
        forgetPrepared()
        return status == .hit ? held?.stream : nil
    }

    private func learn(_ id: String, epoch: UInt64) async {
        guard let recording = state.recordings.added.lesson(id: id)?.recording, let browser = await quietBrowser(epoch: epoch) else { return }
        let stream: RecordingStream
        do { stream = try await browser.quietStream(for: recording) } catch {
            return platform.log.log(.info, "added lesson's Webex details not available")
        }
        guard epoch == recordingsRuntime.warm.epoch else { return }
        // Date and length only: the title stays the student's.
        updateAdded(id) { _ = $0.learn(title: nil, duration: stream.duration, recordedAt: stream.recordedAt) }
        publish([.recordings], rejection: nil)
    }

    // MARK: The browser's life

    /// Nothing wants the browser now: it stays for the rest of the warm window, else it goes.
    func releaseRecordingsBrowser() {
        recordingsRuntime.warm.close?.cancel()
        recordingsRuntime.warm.close = nil
        guard recordingsRuntime.browser != nil, recordingsRuntime.warm.queue.isEmpty else { return }
        let now = platform.clock.now()
        // A page on screen holds it.
        if recordingsRuntime.presence == .visible, state.recordings.access == .ready, recordingsRuntime.browserHasSession { return }
        let warmLeft = recordingsRuntime.warm.lastSignal.map { BrowserWarmPolicy.remaining(idleWindow: BrowserWarmPolicy.defaultIdleWindow, elapsed: now.timeIntervalSince($0)) } ?? 0
        let left = max(warmLeft, recordingsRuntime.graceUntil.map { $0.timeIntervalSince(now) } ?? 0)
        guard left > 0, state.recordings.access == .ready, recordingsRuntime.browserHasSession else { return closeRecordingsBrowser() }
        let clock = platform.clock
        let deadline = now.addingTimeInterval(left)
        recordingsRuntime.warm.close = Task { [weak self] in
            do { try await clock.sleep(until: deadline) } catch { return }
            await self?.warmWindowEnded()
        }
    }

    private func warmWindowEnded() {
        guard !Task.isCancelled else { return }
        recordingsRuntime.warm.close = nil
        // Whoever uses the browser releases it again when done.
        guard recordingsRuntime.worker == nil, recordingsRuntime.warm.task == nil else { return }
        let hadPrepared = state.recordings.prepared != nil
        closeRecordingsBrowser()
        if hadPrepared { publish([.recordings], rejection: nil) }
    }

    /// What is under way belongs to nobody any more.
    func stopQuietWork() {
        recordingsRuntime.warm.epoch += 1
        recordingsRuntime.warm.queue = []
        recordingsRuntime.warm.running = nil
        recordingsRuntime.warm.job?.cancel()
        recordingsRuntime.warm.job = nil
        if let task = recordingsRuntime.warm.task {
            task.cancel()
            recordingsRuntime.warm.retired = task
            recordingsRuntime.warm.task = nil
        }
        recordingsRuntime.warm.dwell?.cancel()
        recordingsRuntime.warm.dwell = nil
        forgetPrepared()
    }

    /// Another account, or the recordings off: nothing warm outlives the identity it was for.
    func forgetWarmState() {
        let warm = recordingsRuntime.warm
        recordingsRuntime.warm = WarmRuntime()
        recordingsRuntime.warm.epoch = warm.epoch
        recordingsRuntime.warm.retired = warm.retired
    }
}
