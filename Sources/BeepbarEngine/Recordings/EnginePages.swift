import BeepbarCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The recordings pages' life and the session the WeBeep sign-in hands over (#488): the non-UI half of the Mac's
// `pageAppeared`, `pageDisappeared`, `windowClosed`, `setWindowMinimized` and `offerSessionCandidate`.

/// Where the recordings pages are. The host counts its own views; a page rebuilt at once (a language switch) has not left.
public enum RecordingsPagePresence: String, Sendable, Equatable {
    case visible
    /// The last page was left, the window stays.
    case left
    case minimized
    /// The window closed: nobody is coming straight back.
    case closed
}

/// Polimi cookies of the WeBeep sign-in (4.0.x, #234). Memory only, used once, bound to one account and to the vault's
/// epoch, so that a sign-out meanwhile drops them.
struct SessionCandidate {
    var cookies: [HTTPCookie]
    var owner: Int
    var epoch: Int
    /// Tells a newer offer from the one a browser is being opened with.
    var serial: Int
}

extension BeepbarEngine {
    /// Left for another page and back must not start the browser and enter the archive again.
    static let recordingsBrowserGrace: TimeInterval = 60

    func setPagePresence(_ presence: RecordingsPagePresence) {
        let previous = recordingsRuntime.presence
        recordingsRuntime.presence = presence
        switch presence {
        case .visible:
            recordingsRuntime.graceUntil = nil
            recordingsRuntime.warm.close?.cancel()
            recordingsRuntime.warm.close = nil
            checkSessionIfDue()
            warmUp(.pageAppeared, appIsActive: true, pageIsVisible: true)
        case .left:
            guard previous == .visible else { return }
            recordingsRuntime.graceUntil = platform.clock.now().addingTimeInterval(Self.recordingsBrowserGrace)
            suspendPages()
        case .minimized:
            recordingsRuntime.graceUntil = nil
            if recordingsRuntime.worker == nil, recordingsRuntime.warm.task == nil { releaseRecordingsBrowser() }
        case .closed:
            recordingsRuntime.graceUntil = nil
            recordingsRuntime.warm.lastSignal = nil
            suspendPages()
        }
    }

    /// The first visit of a page: the saved lists, and whether there is a session at all, before anything opens WebKit.
    private func checkSessionIfDue() {
        guard recordingsRuntime.identity != nil, state.recordings.access == .ready, !state.isShutDown,
              recordingsRuntime.worker == nil else { return }
        startRecordingsWorker { engine, epoch in
            await engine.showCachedListings(epoch: epoch)
            guard epoch == engine.recordingsRuntime.epoch, !engine.recordingsRuntime.sessionChecked,
                  engine.recordingsRuntime.browser == nil else { return }
            let cookies = await engine.savedRecordingsCookies(epoch: epoch)
            guard epoch == engine.recordingsRuntime.epoch else { return }
            engine.recordingsRuntime.sessionChecked = true
            if cookies.isEmpty { engine.sessionLapsed() }
        }
    }

    /// Nobody looks: what only the page wanted stops. A sign-in on screen is left alone, and so are a lecture being
    /// opened or recovered and the lists a sync waits for.
    private func suspendPages() {
        guard state.recordings.access != .signingIn else { return }
        recordingsRuntime.pendingLink = nil
        if state.recordings.link?.url == nil { state.recordings.link = nil }
        let dropped = recordingsRuntime.queue.filter { !recordingsRuntime.synced.contains($0) }
        recordingsRuntime.queue.removeAll { dropped.contains($0) }
        for key in dropped { state.recordings.listings[key]?.isLoading = false }
        guard !isOpeningPlayback, recordingsRuntime.synced.isEmpty else { return }
        let running = recordingsRuntime.running
        if recordingsRuntime.worker != nil {
            _ = interruptRecordings()
            recordingsRuntime.queue = []
            if let running { state.recordings.listings[running]?.isLoading = false }
        }
        stopQuietWork()
        releaseRecordingsBrowser()
    }

    // MARK: The WeBeep sign-in's session

    func offerSession(_ cookies: [HTTPCookie], owner: Int) {
        recordingsRuntime.candidate = nil
        let now = platform.clock.now()
        let kept = cookies.filter { RecmanSessionCodec.keeps($0, now: now) }
        // Nobody vouched for yet: held for that owner. Somebody else: ignored.
        guard !kept.isEmpty, areRecordingsOn, recordingsRuntime.identity.map({ $0.owner == owner }) ?? true, let vault = recordingsVault() else { return }
        recordingsRuntime.candidatesOffered += 1
        recordingsRuntime.candidate = SessionCandidate(cookies: kept, owner: owner, epoch: vault.epoch, serial: recordingsRuntime.candidatesOffered)
        returnToReadyForCandidate()
    }

    /// Drops the candidate a browser was opened with, and only that one: newer cookies, offered while that browser was
    /// being made, stay for the next opening (#234).
    func consumeCandidate(_ serial: Int) {
        if recordingsRuntime.candidate?.serial == serial { recordingsRuntime.candidate = nil }
    }

    /// Whether a candidate still describes the connected account.
    var usableCandidate: SessionCandidate? {
        guard let candidate = recordingsRuntime.candidate else { return nil }
        guard recordingsVault()?.epoch == candidate.epoch else {
            recordingsRuntime.candidate = nil
            return nil
        }
        return recordingsRuntime.identity?.owner == candidate.owner ? candidate : nil
    }

    /// A page that already asked for the sign-in has something to try.
    func returnToReadyForCandidate() {
        guard usableCandidate != nil, state.recordings.access == .needsSignIn, recordingsRuntime.worker == nil,
              recordingsRuntime.browser == nil else { return }
        state.recordings.access = .ready
        recordingsRuntime.sessionChecked = true
        if recordingsRuntime.presence == .visible { enqueueRecordings(selectedArchives, force: false) }
        publish([.recordings], rejection: nil)
    }
}
