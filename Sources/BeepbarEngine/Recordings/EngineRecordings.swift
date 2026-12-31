import BeepbarCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Whose recordings are in memory.
struct RecordingsIdentity: Equatable {
    var owner: Int
    var site: String
}

/// What is known of `RecordingsSnapshot.email`. It is kept in the file of the Polimi session, and nowhere else.
struct RecordingsAddress {
    /// The file has said what it holds.
    var isLoaded = false
    /// The student's word of this launch wins over the file and the profile.
    var isEdited = false
    /// Not in the file yet, perhaps.
    var isFromProfile = false
    /// `showAccount` asks WeBeep once.
    var wasAsked = false
    /// The one question to WeBeep of this account, per vault epoch: a Play and Settings share it while it runs, and
    /// none asks again after it answered, also with nothing (4.0.x `suggestionAttempted`, #148).
    var suggestion: (epoch: Int, task: Task<Void, Never>)?
}

struct RecordingsRuntime {
    var identity: RecordingsIdentity?
    /// Whom Moodle once named for the very sign-in the saved course list belongs to: enough to show what is saved while Moodle
    /// does not answer.
    var savedOwner: (owner: SyncRootOwner, fingerprint: String, stamp: CourseStamp)?
    /// The last one known in this process, also while nobody is.
    var lastOwner: Int?
    /// Bumped whenever what is going on belongs to nobody any more: a new identity, off, a sign-in, shutdown.
    var epoch: UInt64 = 0
    var vault: RecmanSessionVault?
    var cache: RecordingsListingCache?
    var history: RecordingsSeenHistory?
    var queue: [RecmanCourseKey] = []
    var running: RecmanCourseKey?
    var worker: Task<Void, Never>?
    /// Work of an earlier epoch that has been told to end.
    var retired: Task<Void, Never>?
    var browser: (any RecordingsBrowser)?
    /// It was opened with the saved Polimi session, or the user signed in there: only then its cookies are one.
    var browserHasSession = false
    /// The browser that was told to go.
    var closing: Task<Void, Never>?
    var cacheLoaded = false
    /// Whether the saved session says that the 4.0.x history is `owner`'s.
    var legacyHistory: (owner: Int, isOwners: Task<Bool, Never>)?
    /// Unreadable saved data is shown as none and never written over.
    var studyUnreadable = false, addedUnreadable = false
    /// Bumped by each write to the history, so that a list read meanwhile asks again.
    var revision: UInt64 = 0
    /// Writes to the history, one after the other.
    var writes: Task<Void, Never>?
    /// The files of an identity that is gone.
    var cleanup: Task<Void, Never>?
    var playback: PlaybackRuntime?
    var checkpoints = CheckpointRuntime()
    /// The wait before another try at a stream.
    var retry: Task<Void, Never>?
    /// The worker is looking for a stream, not reading lists.
    var isFindingStream = false
    /// How many streams were shown: the last one's name.
    var streams: UInt64 = 0
    var links = PlayerLinkMemory(capacity: 32)
    var address = RecordingsAddress()
    /// What `showAccount` started.
    var lookup: Task<Void, Never>?
    /// Lists only a sync waits for: when Polimi does not answer, nobody is told at once.
    var quiet: Set<RecmanCourseKey> = []
    /// The lists a sync asked for and has not got yet, and the new lectures in those it got: announced together at the end.
    var synced: Set<RecmanCourseKey> = []
    /// A manual sync waits for `synced` too: a dropped schedule does not stop it (RB-001 of #188).
    var syncedServesManual = false
    /// The Data Saver look at the network before an automatic run's refresh is under way.
    var isCheckingNetwork = false
    var published = 0
    /// The lesson whose link was asked for while a lecture was being opened, which goes first.
    var pendingLink: String?
    var audio = EnhancedAudioRuntime()
    var warm = WarmRuntime()
    var presence = RecordingsPagePresence.closed
    /// A page left a moment ago keeps the browser until then.
    var graceUntil: Date?
    /// Whether this identity's saved session was looked for.
    var sessionChecked = false
    var studyDeletionFailed = false
    var unconfirmedErasures: Set<Int> = []
    /// Recordings switched off and the settings not on the disk yet. Its own flag: no account is owed an erasure, so
    /// `unconfirmedErasures` stays empty. Any write that succeeds clears it (#918).
    var viewingErasureUnconfirmed = false
    /// An added-lessons entry that could not be read, so its progress is still in it. Not a write owed: only reading
    /// it again clears this (#918).
    var addedProgressUnreadable = false
    var studyErasureShown: Bool { studyDeletionFailed || !unconfirmedErasures.isEmpty || viewingErasureUnconfirmed || addedProgressUnreadable }
    var sessionDeletionFailed = false
    var historyID = RecordingsSnapshot.firstHistoryID
    var candidate: SessionCandidate?
    var candidatesOffered = 0
    /// The one deadline at the saved session's end.
    var sessionEnd: Task<Void, Never>?
    /// The open browser has the candidate's cookies and the archive has not accepted them yet: they are not saved.
    /// Webex playing is no proof, it serves a lesson's link without the archive.
    var browserHasCandidate = false
    /// The open browser did not start from the saved session: what it holds is a new sign-in, and the
    /// first save of it restarts the session's days (#918 A10-F02).
    var browserSignedInAnew = false
    /// The bookmarks taken off last, by identity. Forgotten with the account.
    var unbookmarked: [String: RecordingsStudyState.Bookmark] = [:]
    /// By lesson, what the last tick replaced.
    var undos: [String: TickUndo] = [:]
    var lastUndo: UInt64 = 0
    /// The numbers of `TickResults`, never reset in this process: a host compares them across accounts.
    var lastTick: UInt64 = 0
    /// Refreshes of that kind in a row that Polimi did not answer.
    var unanswered = 0
    /// The network is being asked whether an automatic refresh may go on.
    var followUp: Task<Void, Never>?
    /// The lessons a tick will take off the Watchlist once it is saved, unless the user chooses again meanwhile.
    var removals: [String: UInt64] = [:]
    var lastRemoval: UInt64 = 0
    var keys: (courses: [RemoteCourseSummary], keys: [Int64: RecmanCourseKey]) = ([], [:])
}

extension BeepbarEngine {
    /// A list younger than this is not asked for again (4.0.x `freshness`).
    static let recordingsFreshness: TimeInterval = 300
    /// From which refresh in a row that nobody asked for the page says that Polimi does not answer (4.0.x `automaticFailuresBeforeBanner`).
    static let recordingsQuietFailures = 3

    // MARK: Identity

    /// Every publish: the recordings on screen are always those of the account, the site and the switch as they stand.
    func reconcileRecordings() {
        guard platform.recordings != nil else { return }
        defer {
            state.recordings.isEnabled = areRecordingsOn
            state.recordings.enhancedAudio = enhancedAudioChoice
            // Also signed out or switched off: what could not be deleted is still on the disk.
            state.recordings.studyDeletionFailed = recordingsRuntime.studyErasureShown
            state.recordings.sessionDeletionFailed = recordingsRuntime.sessionDeletionFailed
            state.recordings.historyID = recordingsRuntime.historyID
            state.recordings.isRefreshingAfterSync = !recordingsRuntime.synced.isEmpty || recordingsRuntime.isCheckingNetwork
            state.recordings.canForgetStudyData = knownRecordingsOwner != nil
            state.recordings.ownerUserID = knownRecordingsOwner
            if recordingsRuntime.identity != nil { state.recordings.keys = recordingsKeys }
        }
        let identity = wantedRecordingsIdentity
        guard identity != recordingsRuntime.identity else { return forgetAnotherAccount() }
        // A sign-in's cookies can come before Moodle has vouched for its account: they wait for it, unless a sign-out
        // moved the vault's epoch meanwhile.
        let held = recordingsRuntime.candidate.flatMap { $0.epoch == recordingsVault()?.epoch ? $0 : nil }
        clearRecordings()
        forgetAddress()
        recordingsRuntime.identity = identity
        if held?.owner == identity?.owner { recordingsRuntime.candidate = held }
        forgetAnotherAccount()
        guard let identity else { return }
        loadStudy(owner: identity.owner)
        claimLegacyHistory(owner: identity.owner)
        readSavedSession()
    }

    /// Somebody else's account: the session and the address of the one before go, also with the recordings switched
    /// off, when there is no identity to change (4.0.x `accountChanged`). What that account studied stays on the disk
    /// under its own name, and nothing here reads it for the newcomer (#916).
    private func forgetAnotherAccount() {
        guard let owner = knownRecordingsOwner else { return }
        if let last = recordingsRuntime.lastOwner, last != owner {
            // The newcomer's own cookies are not part of what goes: that was not a sign-out of theirs.
            let kept = recordingsRuntime.candidate
            leaveRecordingsAccount(last)
            if var kept, kept.owner == owner, let vault = recordingsVault() {
                kept.epoch = vault.epoch
                recordingsRuntime.candidate = kept
            }
        }
        recordingsRuntime.lastOwner = owner
    }

    /// Nothing of the recordings stays in memory, and what is going on ends without a result.
    private func clearRecordings() {
        stopRecordingsWork()
        stopAudio()
        recordingsRuntime.audio.failed = []
        state.recordings = RecordingsSnapshot()
        recordingsRuntime.lastTick += 1
        state.recordings.ticks.since = recordingsRuntime.lastTick
        state.recordings.ticks.last = recordingsRuntime.lastTick
        recordingsRuntime.playback = nil
        recordingsRuntime.checkpoints.forget() // never written for another account
        recordingsRuntime.links.removeAll()
        forgetWarmState()
        (recordingsRuntime.quiet, recordingsRuntime.unanswered, recordingsRuntime.removals) = ([], 0, [:])
        (recordingsRuntime.synced, recordingsRuntime.published, recordingsRuntime.pendingLink) = ([], 0, nil)
        recordingsRuntime.followUp?.cancel()
        recordingsRuntime.isCheckingNetwork = false
        recordingsRuntime.cacheLoaded = false
        recordingsRuntime.sessionChecked = false
        recordingsRuntime.undos = [:]
        recordingsRuntime.unbookmarked = [:]
        recordingsRuntime.candidate = nil // cookies do not outlive the identity
    }

    var areRecordingsOn: Bool { isRecordingsAccount && platform.settings.value(RecordingsKey.enabled) != .bool(false) }
    private var isRecordingsAccount: Bool { courseSite.id == MoodleSite.polimi.id && state.account.state != .notConnected }

    /// `nil` until Moodle has vouched for the account, in this process or for this very token before: nothing personal is
    /// read or written for nobody. `account.userID` is not enough, it can still name the previous person.
    private var knownRecordingsOwner: Int? {
        guard isRecordingsAccount else { return nil }
        let saved = recordingsRuntime.savedOwner.flatMap { $0.stamp.account == state.account.accountEpoch && $0.stamp.site == courseSite.id && $0.stamp.authorization == ownership.generation ? $0.owner : nil }
        return (validatedIdentity?.owner ?? saved).map { Int($0.userID) }
    }

    private var wantedRecordingsIdentity: RecordingsIdentity? {
        guard areRecordingsOn, let owner = knownRecordingsOwner else { return nil }
        return RecordingsIdentity(owner: owner, site: courseSite.id)
    }

    /// Whatever is going on ends without a result. What it was asked to write is written.
    private func stopRecordingsWork(keepingQuiet: Bool = false) {
        if !keepingQuiet { stopQuietWork() }
        recordingsRuntime.epoch += 1
        recordingsRuntime.queue = []
        recordingsRuntime.running = nil
        recordingsRuntime.isFindingStream = false
        state.recordings.link = nil
        recordingsRuntime.retry?.cancel()
        recordingsRuntime.retry = nil
        if let worker = recordingsRuntime.worker {
            worker.cancel()
            recordingsRuntime.retired = worker
            recordingsRuntime.worker = nil
        }
        closeRecordingsBrowser()
    }

    /// Makes room for a stream and returns the lists still to read. The browser stays.
    func interruptRecordings() -> [RecmanCourseKey] {
        let lists = (recordingsRuntime.running.map { [$0] } ?? []) + recordingsRuntime.queue
        let browser = recordingsRuntime.browser
        recordingsRuntime.browser = nil
        stopRecordingsWork(keepingQuiet: true)
        recordingsRuntime.browser = browser
        return lists
    }

    /// After a search for a stream that nobody waits for any more.
    func resumeLists(_ lists: [RecmanCourseKey]) {
        closeRecordingsBrowser()
        enqueueRecordings(lists, force: true)
    }

    func closeRecordingsBrowser() {
        guard let browser = recordingsRuntime.browser else { return }
        // Its Webex ticket and what was prepared with it go too.
        recordingsRuntime.warm.close?.cancel()
        recordingsRuntime.warm.close = nil
        recordingsRuntime.warm.ticketConfirmedAt = nil
        forgetPrepared()
        recordingsRuntime.browser = nil
        let earlier = recordingsRuntime.closing
        recordingsRuntime.closing = Task { @PageActor in
            await earlier?.value
            browser.close()
        }
    }

    func stopRecordings() async {
        leavePlayback(closes: false)
        saveAgain() // the last chance
        recordingsRuntime.followUp?.cancel()
        recordingsRuntime.lookup?.cancel()
        disarmSessionEnd()
        stopRecordingsWork()
        await settleRecordings()
    }

    /// Returns once the history writes accepted so far have landed, or failed. A screen that disables a tick while
    /// it is saved waits for this, and not for `settleRecordings`: a list being read can take a minute (#488).
    public func settleRecordingWrites() async {
        var last: Task<Void, Never>?
        while let write = recordingsRuntime.writes, write != last {
            await write.value
            last = write
        }
    }

    /// Returns when nothing asked for so far is going on any more.
    func settleRecordings() async {
        await recordingsRuntime.followUp?.value
        while let worker = recordingsRuntime.worker { await worker.value }
        await recordingsRuntime.retired?.value
        while let quiet = recordingsRuntime.warm.task { await quiet.value }
        await recordingsRuntime.warm.retired?.value
        await recordingsRuntime.closing?.value
        _ = await recordingsRuntime.legacyHistory?.isOwners.value
        await recordingsRuntime.audio.stopping?.value
        await recordingsRuntime.lookup?.value
        // One write can ask for another: what is done is also seen.
        var last: Task<Void, Never>?
        while let write = recordingsRuntime.writes, write != last {
            await write.value
            last = write
        }
        last = nil
        while let cleanup = recordingsRuntime.cleanup, cleanup != last {
            await cleanup.value
            last = cleanup
        }
        await recordingsRuntime.vault?.settle()
        await recordingsRuntime.cache?.settle()
    }

    /// Signed out, or another university. The session and the address go; what the student studied (seen, progress,
    /// places, counts, Watchlist, added lessons) stays on the disk for when the same account is back (#916).
    /// Called before the engine forgets the account itself.
    func forgetRecordings() {
        // The place in the lecture that is playing is the account's to keep. Not the student's close: nothing completes.
        leavePlayback(closes: false)
        leaveRecordingsAccount(recordingsOwner)
    }

    private var recordingsOwner: Int? {
        recordingsRuntime.lastOwner ?? storedRecord(VerifiedIdentityRecord.self, EngineSettings.Key.verifiedIdentity)
            .flatMap { $0.siteID == MoodleSite.polimi.id ? Int($0.userID) : nil }
    }

    /// What must not outlive a sign-in: the Polimi session, the address, what was told about the session's end and
    /// the saved lists (read again at the next one).
    /// `turningOff`: the switch and what it erases go into the same write as the sign-out's own marks, before the
    /// first file is deleted (#918).
    private func leaveRecordingsAccount(_ owner: Int?, turningOff: Bool = false) {
        guard platform.recordings != nil else { return }
        recordingsRuntime.candidate = nil
        // Written before the deletions, which can fail or be cut off: nothing left behind is ever read again.
        platform.settings.set(.bool(true), for: RecordingsKey.sessionDiscarded)
        platform.settings.set(nil, for: RecordingsKey.expiryNotice)
        platform.settings.set(.bool(true), for: RecordingsKey.listingsDeletionPending)
        // What the student here now said of the address outlives the traces of somebody else.
        if owner == nil || platform.settings.value(RecordingsKey.emailDeclined) == owner.map({ .int($0) }) {
            platform.settings.set(nil, for: RecordingsKey.emailDeclined)
        }
        if owner == nil || recordingsRuntime.identity.map({ $0.owner == owner }) ?? true { forgetAddress() }
        // 4.0.x's older history names no account: only the session that goes now could say whose it is.
        dropLegacyHistory()
        var obsolete: ObsoleteHistory?
        if turningOff {
            obsolete = forgetViewingState()
            // Last: a coalesced write that ran in between then never says off without the rest.
            platform.settings.set(.bool(false), for: RecordingsKey.enabled)
        }
        // On the disk before the first file goes: a process cut off in between would read the old session again, or
        // keep half of the erasure with nothing left to retry it (#918). A failure does not stop the deletions, which
        // have their own notice.
        let committed = commitSettings()
        discardCachedListings()
        discardRecordingsSession()
        guard let obsolete else { return }
        // «Riprova» then repeats the write only: repeating the erasure would take what was studied after the
        // recordings came back on.
        if !committed { recordingsRuntime.viewingErasureUnconfirmed = true }
        deleteObsoleteHistory(after: obsolete.previous, keeping: obsolete.current)
    }

    /// Recordings switched off: what was seen, the progress and the counts go for every account, as the privacy
    /// notice says. The places, the Watchlists and the added lessons stay.
    /// Writes the settings only; the caller commits them and then deletes what it returns.
    private func forgetViewingState() -> ObsoleteHistory? {
        recordingsRuntime.addedProgressUnreadable = !forgetAddedProgress(owner: recordingsOwner)
        let settings = platform.settings
        let parked = settings.keys(withPrefix: RecordingsKey.parkedPrefix(RecordingsKey.summaries)) ?? []
        for key in parked + [RecordingsKey.summaries] { settings.set(nil, for: key) }
        return replaceHistory()
    }

    /// The Mac's `forgetStudyData`: this account's only, also with the recordings switched off. The Polimi session and the address stay.
    private func forgetStudyData() -> CourseOutcome {
        guard let owner = knownRecordingsOwner else { return .rejected(.state) }
        let shown = state.recordings
        platform.settings.set(nil, for: RecordingsKey.study(owner))
        platform.settings.set(nil, for: RecordingsKey.added(owner))
        for key in [RecordingsKey.resume, RecordingsKey.summaries] {
            RecordingsAccountSlot.remove(key, owner: owner, read: settingsData, write: setSettingsData)
        }
        eraseHistory(of: owner)
        // The lecture in the player goes without a checkpoint.
        clearRecordings()
        guard recordingsRuntime.identity != nil else { return CourseOutcome() }
        loadStudy(owner: owner)
        // A sign-in under way has just been ended.
        state.recordings.access = shown.access == .signingIn ? .needsSignIn : shown.access
        state.recordings.signInProblem = shown.signInProblem
        state.recordings.email = shown.email
        state.recordings.sessionExpiresAt = shown.sessionExpiresAt
        state.recordings.enhancedAudio = shown.enhancedAudio
        return CourseOutcome()
    }

    private func settingsData(_ key: String) -> Data? {
        if case .data(let data)? = platform.settings.value(key) { data } else { nil }
    }

    private func setSettingsData(_ key: String, _ data: Data?) {
        platform.settings.set(data.map { .data($0) }, for: key)
    }

    private var accountsToErase: Set<Int> {
        guard case .strings(let owners)? = platform.settings.value(RecordingsKey.accountErasurePending) else { return [] }
        return Set(owners.compactMap(Int.init))
    }

    private func setAccountsToErase(_ owners: Set<Int>) {
        platform.settings.set(owners.isEmpty ? nil : .strings(owners.sorted().map(String.init)), for: RecordingsKey.accountErasurePending)
    }

    /// One account's rows of the history and its counts. The file stays, with the other accounts in it (#916). Said
    /// first: a deletion that fails or is cut off is done before anything of theirs is read (4.0.x, #200).
    private func eraseHistory(of owner: Int) {
        guard let recordings = platform.recordings else { return }
        setAccountsToErase(accountsToErase.union([owner]))
        let previous = recordingsHistory()
        previous?.invalidate() // a write still on its way finds its history gone
        let current = recordings.seenHistory(namespace: historyNamespace(), erasing: accountsToErase, after: previous)
        recordingsRuntime.history = current
        recordingsRuntime.historyID = UUID()
        recordingsRuntime.checkpoints.forget() // part of what is forgotten
        dropLegacyHistory()
        platform.settings.set(.bool(true), for: RecordingsKey.listingsDeletionPending)
        // Commit the owner-scoped removals and retry marker together before asynchronous cleanup.
        // The ordinary coalescing timer can outlive the process (#918).
        commitSettings()
        discardCachedListings()
        eraseOwedAccounts(current)
    }

    private typealias ObsoleteHistory = (previous: RecordingsSeenHistory?, current: RecordingsSeenHistory)

    /// A new, empty file under a new name; the old one is for the caller to delete, also when the write of the name
    /// fails. A write still on its way finds its history gone.
    private func replaceHistory() -> ObsoleteHistory? {
        guard let recordings = platform.recordings else { return nil }
        let settings = platform.settings
        let namespace = UUID()
        let previous = recordingsHistory()
        settings.set(.string(namespace.uuidString), for: RecordingsKey.historyNamespace)
        settings.set(.bool(true), for: RecordingsKey.historyDeletionPending)
        // The whole file goes, and what was still to erase from it with it.
        setAccountsToErase([])
        previous?.invalidate()
        let current = recordings.seenHistory(namespace: namespace)
        recordingsRuntime.history = current
        recordingsRuntime.historyID = UUID()
        recordingsRuntime.checkpoints.forget() // part of what is forgotten
        dropLegacyHistory()
        return (previous, current)
    }

    /// At launch: what a deletion that failed, or was cut off by the end of the process, left on the disk (4.0.x, #200).
    /// Nobody may ever sign in again to have it done later.
    func retryRecordingsDeletions() {
        guard platform.recordings != nil else { return }
        let settings = platform.settings
        adoptPendingSessionDeletion()
        if settings.value(RecordingsKey.sessionDiscarded) == .bool(true) {
            if let vault = recordingsVault() { confirmDiscard(vault.retryDiscard(), of: vault) }
        } else {
            discardExpiredSession()
        }
        if settings.value(RecordingsKey.listingsDeletionPending) == .bool(true) { discardCachedListings() }
        if settings.value(RecordingsKey.historyDeletionPending) == .bool(true), let history = recordingsHistory() {
            deleteObsoleteHistory(after: nil, keeping: history)
        }
        if !accountsToErase.isEmpty, let history = recordingsHistory() { eraseOwedAccounts(history) }
    }

    /// Each deletion after the one before. Its flag goes only once the files are gone.
    private func cleanUpRecordings(_ work: @escaping @Sendable (isolated BeepbarEngine) async -> Void) {
        let earlier = recordingsRuntime.cleanup
        intake.beginWork()
        recordingsRuntime.cleanup = Task { [weak self, intake] in
            defer { intake.endWork() }
            await earlier?.value
            guard let self else { return }
            await work(self)
        }
    }

    private func deleteObsoleteHistory(after previous: RecordingsSeenHistory?, keeping current: RecordingsSeenHistory) {
        cleanUpRecordings { engine in
            // Its files are obsolete too: what fails here is tried again below.
            try? await previous?.invalidateAndDelete()
            var failed = false
            do { try await current.removeObsoleteFiles() } catch {
                failed = true
                engine.platform.log.log(.error, "obsolete recording history not deleted")
            }
            let copiesGone = engine.platform.settings.eraseSetAside()
            guard engine.recordingsRuntime.history === current else { return }
            // Written also if it was not there: «Riprova» and the next launch come back here for the copies (#918).
            if !copiesGone {
                failed = true
                engine.platform.settings.set(.bool(true), for: RecordingsKey.historyDeletionPending)
            }
            if !failed { engine.platform.settings.set(nil, for: RecordingsKey.historyDeletionPending) }
            engine.sayStudyDeletion(failed: failed)
        }
    }

    private func eraseOwedAccounts(_ current: RecordingsSeenHistory) {
        cleanUpRecordings { engine in
            var failed = false
            do { try await current.erasePending() } catch {
                failed = true
                engine.platform.log.log(.error, "recording history of an account not erased")
            }
            let copiesGone = engine.platform.settings.eraseSetAside()
            guard engine.recordingsRuntime.history === current else { return }
            if !failed {
                engine.recordingsRuntime.unconfirmedErasures.formUnion(engine.accountsToErase)
                engine.setAccountsToErase([])
            }
            // A copy that stays is owed by the history's marker, never by the account's: that one refuses every list
            // and tick of the account (`awaitErasure`), also after a restart (#918).
            if !copiesGone { engine.platform.settings.set(.bool(true), for: RecordingsKey.historyDeletionPending) }
            // A stale marker would replay deletion on the next launch (#918).
            if !failed || !copiesGone { engine.commitSettings() }
            engine.sayStudyDeletion(failed: failed || !copiesGone)
        }
    }

    // A successful replacement covers every owner in the same settings snapshot (#918).
    @discardableResult private func commitSettings() -> Bool {
        guard platform.settings.commit() else {
            recordingsRuntime.unconfirmedErasures.formUnion(accountsToErase)
            return false
        }
        recordingsRuntime.unconfirmedErasures.removeAll()
        recordingsRuntime.viewingErasureUnconfirmed = false
        return true
    }

    private struct PendingStudyErasure: Error {}

    /// A read can also write a baseline. Until the on-disk marker is cleared a restart could
    /// erase new rows, even after SQLite succeeded. Only the affected account waits (#918).
    private func awaitErasure(of owner: Int, in history: RecordingsSeenHistory) async throws {
        guard accountsToErase.contains(owner) || recordingsRuntime.unconfirmedErasures.contains(owner) else { return }
        await recordingsRuntime.cleanup?.value
        guard recordingsRuntime.history === history else { throw CancellationError() }
        if accountsToErase.contains(owner) || recordingsRuntime.unconfirmedErasures.contains(owner) {
            throw PendingStudyErasure()
        }
    }

    /// One flag for both deletions: while either is still owed, Settings offers to try again.
    private func sayStudyDeletion(failed: Bool) {
        // A success of one says nothing of the other.
        let stillFailed = failed || recordingsRuntime.studyDeletionFailed
            && (platform.settings.value(RecordingsKey.historyDeletionPending) == .bool(true) || !accountsToErase.isEmpty)
        recordingsRuntime.studyDeletionFailed = stillFailed
        let visible = recordingsRuntime.studyErasureShown
        guard state.recordings.studyDeletionFailed != visible else { return }
        publish([.recordings], rejection: nil)
    }

    /// As 4.0.x at launch: a session past its end does not wait on the disk for a first use that may never come. On
    /// the vault's own queue, off the launch path.
    private func discardExpiredSession() {
        guard let vault = recordingsVault() else { return }
        let deletion = vault.discardExpired(now: platform.clock.now())
        cleanUpRecordings { engine in
            guard case .failed(let type) = await deletion.value else { return }
            engine.platform.log.log(.error, "expired Polimi session not deleted: \(type)")
            engine.platform.settings.set(.bool(true), for: RecordingsKey.sessionDiscarded)
            engine.recordingsRuntime.sessionDeletionFailed = true
            engine.publish([.recordings], rejection: nil)
        }
    }

    private func discardRecordingsSession() {
        disarmSessionEnd()
        guard let vault = recordingsVault() else { return }
        confirmDiscard(vault.discard(), of: vault)
    }

    private func confirmDiscard(_ deletion: Task<RecmanSessionVault.DeleteOutcome, Never>, of vault: RecmanSessionVault) {
        let epoch = vault.epoch
        cleanUpRecordings { engine in
            let outcome = await deletion.value
            if case .failed(let type) = outcome { engine.platform.log.log(.error, "saved Polimi session not deleted: \(type)") }
            // A newer discard has a deletion of its own.
            guard vault.epoch == epoch else { return }
            let before = engine.recordingsRuntime.sessionDeletionFailed
            if outcome == .deleted { engine.forgetSessionDeletion() }
            if case .failed = outcome { engine.recordingsRuntime.sessionDeletionFailed = true }
            if engine.recordingsRuntime.sessionDeletionFailed != before { engine.publish([.recordings], rejection: nil) }
        }
    }

    private func discardCachedListings() {
        let (settings, log) = (platform.settings, platform.log)
        recordingsCache()?.discard { deleted in
            if deleted { settings.set(nil, for: RecordingsKey.listingsDeletionPending) } else { log.log(.error, "saved recording lists not deleted") }
        }
    }

    func recordingsVault() -> RecmanSessionVault? {
        if recordingsRuntime.vault == nil { recordingsRuntime.vault = platform.recordings.map { RecmanSessionVault(storage: $0.session) } }
        return recordingsRuntime.vault
    }

    private func recordingsCache() -> RecordingsListingCache? {
        if recordingsRuntime.cache == nil { recordingsRuntime.cache = platform.recordings.map { RecordingsListingCache(storage: $0.listings) } }
        return recordingsRuntime.cache
    }

    private func historyNamespace() -> UUID? {
        var namespace: UUID?
        if let saved = platform.settings.value(RecordingsKey.historyNamespace) {
            if case .string(let name) = saved { namespace = UUID(uuidString: name) }
            // A damaged name must not lead back to the database of before a reset.
            if namespace == nil {
                let replacement = UUID()
                platform.settings.set(.string(replacement.uuidString), for: RecordingsKey.historyNamespace)
                namespace = replacement
            }
        }
        return namespace
    }

    private func recordingsHistory() -> RecordingsSeenHistory? {
        if recordingsRuntime.history == nil, let recordings = platform.recordings {
            recordingsRuntime.history = recordings.seenHistory(namespace: historyNamespace(), erasing: accountsToErase)
        }
        return recordingsRuntime.history
    }

    // MARK: Commands

    func perform(_ command: RecordingsCommand) -> CourseOutcome {
        guard platform.recordings != nil else { return .rejected(.unsupported) }
        if case .setEnabled(let on) = command { return setRecordingsEnabled(on) }
        // Signals, not requests: with nothing to do they are not refused.
        if case .warmUp(let signal, let active, let visible) = command { warmUp(signal, appIsActive: active, pageIsVisible: visible); return CourseOutcome() }
        if case .intent(let intent, let id) = command { playbackIntent(intent, lessonID: id); return CourseOutcome() }
        if command == .forgetStudyData { return forgetStudyData() }
        // Harmless with nothing under way.
        if command == .cancelSyncRefresh { cancelSyncRefresh(); return CourseOutcome() }
        // From Settings, also with nobody signed in.
        if command == .retryStudyDeletion {
            // Retry only the pending snapshot. Repeating forgetStudyData would target whoever
            // happens to be signed in now, and could erase new progress (#918).
            // Read again only while the recordings are still off: once on, the progress in it may be new.
            if recordingsRuntime.addedProgressUnreadable, !areRecordingsOn {
                recordingsRuntime.addedProgressUnreadable = !forgetAddedProgress(owner: recordingsOwner)
                if !commitSettings() { recordingsRuntime.viewingErasureUnconfirmed = true }
            } else if !recordingsRuntime.unconfirmedErasures.isEmpty || recordingsRuntime.viewingErasureUnconfirmed {
                commitSettings()
            }
            if let history = recordingsHistory() {
                deleteObsoleteHistory(after: nil, keeping: history)
                if !accountsToErase.isEmpty { eraseOwedAccounts(history) }
            }
            return CourseOutcome()
        }
        if command == .retrySessionDeletion {
            guard !areRecordingsOn else { return .rejected(.state) }
            if recordingsRuntime.sessionDeletionFailed { discardRecordingsSession() }
            return CourseOutcome()
        }
        // Also with nobody there yet: the presence is remembered.
        if case .setPagePresence(let presence) = command { setPagePresence(presence); return CourseOutcome() }
        // Kept for its account also when Moodle has not vouched for it yet.
        if case .offerSession(let cookies, let owner) = command { offerSession(cookies, owner: owner); return CourseOutcome() }
        guard recordingsRuntime.identity != nil else { return .rejected(state.account.state == .notConnected ? .notSignedIn : .state) }
        switch command {
        case .setEnabled, .forgetStudyData, .warmUp, .intent, .setPagePresence, .offerSession, .retryStudyDeletion, .retrySessionDeletion, .cancelSyncRefresh: break
        case .undoDone(let id): return undoDone(id)
        case .setDestination(let destination): return changeStudy(confirmed: false) { $0.destination = destination }
        case .showAccount: showRecordingsAccount()
        case .setEmail(let email): setEmail(email)
        case .signIn: return beginRecordingsSignIn()
        case .refresh(let ids, let force):
            let keys = ids.isEmpty ? selectedArchives : ids.compactMap { recordingsKeys[$0] }
            guard state.recordings.access != .signingIn else { return .rejected(.busy) }
            enqueueRecordings(keys, force: force)
        case .markSeen(let id):
            guard let key = recordingsKeys[id] else { return .rejected(.notFound) }
            acknowledgeRecordings(state.recordings.listings[key]?.recordings?.map(\.id) ?? [], in: key)
        case .setDone(let id, let done, let leaves): return setDone(id, done, leavesWatchlist: leaves)
        case .setAllDone(let id, let done): return setAllDone(courseID: id, done)
        case .setWatchlisted(let id, let courseID, let on): return setWatchlisted(id, courseID: courseID, on)
        case .addLesson(let link, let title, let courseID, let id): return addLesson(link: link, title: title, courseID: courseID, id: id)
        case .deleteLesson(let id):
            guard let lesson = addedLesson(id) else { return .rejected(.notFound) }
            if recordingsRuntime.playback?.identity == id { leavePlayback(closes: true) }
            return changeAdded(confirmed: true) { $0.remove(id: lesson.id) }
        case .findLink(let id): return findLink(id)
        case .play(let id, let courseID): return play(id, courseID: courseID)
        case .report(let kind, let stream, let position, let duration): _ = report(kind, streamID: stream, position: position, duration: duration)
        case .setAudio(let kind): return setAudio(kind)
        case .playbackFailed(let cause, let stream, let position): return playbackFailed(cause, streamID: stream, position: position)
        }
        return CourseOutcome()
    }

    /// What `submit` can already say from the last snapshot.
    nonisolated func refusal(of command: RecordingsCommand) -> EngineStatus? {
        guard platform.recordings != nil else { return .unsupported }
        let current = snapshot()
        // What is left to delete is left also after a sign-out.
        if command == .retryStudyDeletion { return nil }
        if command == .retrySessionDeletion { return current.recordings.isEnabled ? .state : nil }
        guard current.account.state != .notConnected else { return .notSignedIn }
        switch command {
        // Said at the call: the host asks for the sign-in then.
        case .setAudio(let kind):
            guard let audio = current.recordings.enhancedAudio, kind.map(audio.kinds.contains) ?? true else { return .unsupported }
            return nil
        case .play(let id, _), .findLink(let id): return current.recordings.refusal(ofLesson: id)
        case .forgetStudyData: return current.recordings.canForgetStudyData ? nil : .state
        case .showAccount, .setEmail: return current.recordings.access == .off ? .state : nil
        default: break
        }
        guard case .addLesson(let link, let title, let courseID, _) = command else { return nil }
        if let courseID, !current.courses.courses.contains(where: { $0.id == courseID }) { return .notFound }
        var added = current.recordings.added
        do { _ = try added.add(link: link, title: title, courseName: "", courseID: courseID) }
        catch ManualWebexLessons.AddError.duplicate { return .busy }
        catch { return .invalidArgument }
        return current.recordings.canAddLessons ? nil : .state
    }

    private func setRecordingsEnabled(_ on: Bool) -> CourseOutcome {
        let wasOn = platform.settings.value(RecordingsKey.enabled) != .bool(false)
        guard on != wasOn else { return CourseOutcome() }
        if on {
            guard courseSite.id == MoodleSite.polimi.id else { return .rejected(.state) }
            guard state.account.state != .notConnected else { return .rejected(.notSignedIn) }
            guard validatedIdentity != nil else { return .rejected(.state) }
            platform.settings.set(.bool(true), for: RecordingsKey.enabled)
            // What could not be erased is in use again: the request no longer stands (#918).
            recordingsRuntime.addedProgressUnreadable = false
            reconcileRecordings()
            return beginRecordingsSignIn()
        }
        leavePlayback(closes: true)
        // No platform, no recordings to leave: the switch is all there is.
        if platform.recordings == nil { platform.settings.set(.bool(false), for: RecordingsKey.enabled) }
        leaveRecordingsAccount(recordingsOwner, turningOff: true)
        reconcileRecordings()
        return CourseOutcome()
    }

    /// The archive's name of each course, worked out once per course list: it takes regular expressions.
    var recordingsKeys: [Int64: RecmanCourseKey] {
        if recordingsRuntime.keys.courses != courseRuntime.list {
            recordingsRuntime.keys = (courseRuntime.list, Dictionary(courseRuntime.list.compactMap { course in RecmanCourseKey(course: course).map { (course.id, $0) } },
                                                                     uniquingKeysWith: { first, _ in first }))
        }
        return recordingsRuntime.keys.keys
    }

    var selectedArchives: [RecmanCourseKey] { state.courses.courses.filter(\.isEnabled).compactMap { recordingsKeys[$0.id] } }

    // MARK: Session

    private func beginRecordingsSignIn() -> CourseOutcome {
        guard state.recordings.access != .signingIn else { return .rejected(.busy) }
        // The saved session has just been refused: trying it again would only cost time.
        let isFresh = state.recordings.access == .needsSignIn
        stopLoading()
        stopRecordingsWork()
        (recordingsRuntime.synced, recordingsRuntime.published, recordingsRuntime.pendingLink) = ([], 0, nil)
        // Who starts the sign-in knows that the session is over, also when nothing comes of it.
        if isFresh { changeExpiryNotice(RecordingsSessionExpiryNotice.afterUserStartedSignIn) }
        // Also between two attempts, when nothing is being asked: the next one has just been cancelled.
        if let phase = state.recordings.playback?.phase, phase == .opening || phase == .recovering { stopPlayback(Self.signInToPlay) }
        state.recordings.access = .signingIn
        state.recordings.signInProblem = nil
        state.recordings.sessionExpiresAt = nil // the end of the session this one replaces
        disarmSessionEnd()
        startRecordingsWorker { engine, epoch in await engine.signInToArchive(epoch: epoch, fresh: isFresh) }
        return CourseOutcome()
    }

    private func signInToArchive(epoch: UInt64, fresh: Bool) async {
        guard let browser = await openRecordingsBrowser(epoch: epoch, cookies: fresh ? [] : nil) else { return }
        do { try await browser.signIn() } catch {
            guard epoch == recordingsRuntime.epoch else { return }
            state.recordings.access = .needsSignIn
            // Closing the window is the user's way to give up: nothing to say about that.
            state.recordings.signInProblem = error is CancellationError ? nil : RecordingsProblem(error)
            closeRecordingsBrowser()
            publish([.recordings], rejection: nil)
            return
        }
        guard epoch == recordingsRuntime.epoch else { return }
        recordingsRuntime.browserHasSession = true
        recordingsRuntime.browserHasCandidate = false // the archive opened
        (recordingsRuntime.warm.stopped, recordingsRuntime.warm.failedAt) = (false, nil)
        sessionWorks()
        // Ready only once it is saved: `forgetStudyData` can end this work in between, and then there is no session to come back to.
        await saveRecordingsSession(browser, epoch: epoch)
        guard epoch == recordingsRuntime.epoch else { return }
        state.recordings.access = .ready
        queueRecordings(selectedArchives, force: true)
        publish([.recordings], rejection: nil)
        await drainRecordings(epoch: epoch)
    }

    /// A browser with the saved session in it. `nil` when the work is over: somebody else's now, or nobody has signed in.
    /// `mayBeEmpty`: also without a session, for a lesson that has its own Webex link.
    func openRecordingsBrowser(epoch: UInt64, cookies given: [HTTPCookie]?, mayBeEmpty: Bool = false) async -> (any RecordingsBrowser)? {
        guard let recordings = platform.recordings else { return nil }
        // A warm one, with its session.
        if given == nil, let browser = recordingsRuntime.browser, recordingsRuntime.browserHasSession { return epoch == recordingsRuntime.epoch ? browser : nil }
        var cookies: [HTTPCookie]
        if let given { cookies = given } else { cookies = await savedRecordingsCookies(epoch: epoch) }
        guard epoch == recordingsRuntime.epoch else { return nil }
        // Also for a sign-in that starts fresh: the candidate is newer than what was refused.
        let candidate = usableCandidate
        if let candidate, given?.isEmpty != false { cookies = candidate.cookies }
        // Without a session every request would end at the sign-in: no browser for that.
        if cookies.isEmpty, state.recordings.access != .signingIn, !mayBeEmpty {
            sessionLapsed()
            return nil
        }
        closeRecordingsBrowser() // one without a session, if any
        let browser = await recordings.makeBrowser()
        guard epoch == recordingsRuntime.epoch else { await browser.close(); return nil }
        recordingsRuntime.browser = browser
        recordingsRuntime.browserHasSession = !cookies.isEmpty
        recordingsRuntime.browserHasCandidate = candidate != nil && given?.isEmpty != false
        // The WeBeep window's cookies are a sign-in just made; with none at all, the next one is.
        recordingsRuntime.browserSignedInAnew = recordingsRuntime.browserHasCandidate || cookies.isEmpty
        if let candidate { consumeCandidate(candidate.serial) } // used once, whatever comes of it
        await browser.open(cookies: cookies)
        return epoch == recordingsRuntime.epoch ? browser : nil
    }

    func savedRecordingsCookies(epoch: UInt64) async -> [HTTPCookie] {
        // The sign-in the student has just made comes before the file, which is still read for its owner.
        let fromFile = await savedFileCookies(epoch: epoch)
        guard epoch == recordingsRuntime.epoch else { return [] }
        return usableCandidate?.cookies ?? fromFile
    }

    private func savedFileCookies(epoch: UInt64) async -> [HTTPCookie] {
        guard let vault = recordingsVault(), let owner = recordingsRuntime.identity?.owner else { return [] }
        if platform.settings.value(RecordingsKey.sessionDiscarded) == .bool(true) {
            discardUnusableSession { discardRecordingsSession() }
            return []
        }
        let outcome = await vault.load(now: platform.clock.now()).value
        guard epoch == recordingsRuntime.epoch else { return [] }
        adoptEmail(outcome, owner: owner)
        switch outcome {
        case .none: return []
        case .unreadable:
            platform.log.log(.error, "saved Polimi session not readable")
            return []
        case .undecodable:
            discardUnusableSession { discardRecordingsSession() }
            return []
        case .session(let saved):
            guard saved.ownerUserID == owner else {
                platform.log.log(.info, "saved Polimi session of another account dropped")
                discardUnusableSession { leaveRecordingsAccount(saved.ownerUserID) }
                return []
            }
            // Read, so its end is known from now on: it does not wait for Settings to ask.
            if recordingsRuntime.sessionEnd == nil { cleanUpRecordings { await $0.readSessionEnd(owner: owner) } }
            return saved.cookies
        }
    }

    /// The engine's own clean-up of a saved session nobody here can use moves the vault's epoch without the account
    /// having changed: a sign-in's cookies for this account outlive it (4.0.x `discardUnusableFile`, #234).
    private func discardUnusableSession(_ discard: () -> Void) {
        let kept = usableCandidate
        discard()
        guard var kept, let vault = recordingsVault() else { return }
        kept.epoch = vault.epoch
        recordingsRuntime.candidate = kept
    }

    /// Every write of the cookies goes through here. A sign-in's cookies the archive has not accepted are not written,
    /// so that they never replace a saved session that works.
    func saveRecordingsSession(_ browser: any RecordingsBrowser, epoch: UInt64) async {
        guard !recordingsRuntime.browserHasCandidate, let vault = recordingsVault(), let owner = recordingsRuntime.identity?.owner else { return }
        let vaultEpoch = vault.epoch
        let cookies = await browser.cookies()
        // After a page that needed the session there are some: none means that the host did not answer.
        guard !cookies.isEmpty else { return }
        // The vault refuses by itself what was discarded meanwhile; this only spares it the work.
        guard epoch == recordingsRuntime.epoch else { return }
        // An address nobody has read yet stays in the file, but not in one that should be gone.
        let address = recordingsRuntime.address
        let keepsEmail = !address.isLoaded && !address.isEdited && platform.settings.value(RecordingsKey.sessionDiscarded) != .bool(true)
        let outcome = await vault.save(cookies, ownerUserID: owner, email: state.recordings.email?.value, keepingFileEmail: keepsEmail, newSignIn: recordingsRuntime.browserSignedInAnew, epoch: vaultEpoch, now: platform.clock.now()).value
        switch outcome {
        case .saved, .unchanged:
            // The file now holds a session at least as new.
            // Saves from here on renew it.
            if epoch == recordingsRuntime.epoch { recordingsRuntime.browserSignedInAnew = false }
            if vault.epoch == vaultEpoch {
                forgetSessionDeletion()
                if recordingsRuntime.candidate?.owner == owner { recordingsRuntime.candidate = nil }
            }
            if outcome == .saved || state.recordings.sessionExpiresAt == nil { await readSessionEnd(owner: owner) }
        case .stale: break
        case .failed(let type): platform.log.log(.error, "Polimi session not saved: \(type)")
        }
    }

    // MARK: The address for Webex and the end of the session (the Mac's Settings, #148)

    /// 4.0.x read the saved session at launch: the menu says when it ends, and the deadline is armed, with no page
    /// open. WeBeep is not asked. Off the launch path.
    private func readSavedSession() {
        cleanUpRecordings { await $0.lookUpAccount(asksProfile: false) }
    }

    private func showRecordingsAccount() {
        let previous = recordingsRuntime.lookup
        intake.beginWork()
        recordingsRuntime.lookup = Task { [weak self, intake] in
            defer { intake.endWork() }
            await previous?.value
            await self?.lookUpAccount(asksProfile: true)
        }
    }

    private func lookUpAccount(asksProfile: Bool) async {
        guard !Task.isCancelled, let owner = recordingsRuntime.identity?.owner else { return }
        await loadEmail(owner: owner)
        if state.recordings.email != snapshot().recordings.email { publish([.recordings], rejection: nil) }
        if recordingsRuntime.address.isLoaded { await readSessionEnd(owner: owner) }
        guard asksProfile, !Task.isCancelled, !recordingsRuntime.address.wasAsked, recordingsRuntime.identity?.owner == owner else { return }
        recordingsRuntime.address.wasAsked = true
        await learnEmail(owner: owner)
    }

    /// Takes the address of the WeBeep profile, unless there is one or the student removed it. Without one nothing is said.
    func learnEmail(owner: Int) async {
        await loadEmail(owner: owner)
        guard !Task.isCancelled, mayLearnEmail(owner: owner), let vault = recordingsVault() else { return }
        if let asked = recordingsRuntime.address.suggestion, asked.epoch == vault.epoch { return await asked.task.value }
        guard let fetch = platform.recordings?.profileEmail, let token = try? loadRunToken() else { return }
        let epoch = vault.epoch
        let question = Task { [weak self] in
            let email = await fetch(owner, token).flatMap(PolimiEmail.init)
            await self?.takeSuggestion(email, owner: owner, vault: vault, epoch: epoch)
        }
        recordingsRuntime.address.suggestion = (epoch, question)
        await question.value
    }

    private func takeSuggestion(_ email: PolimiEmail?, owner: Int, vault: RecmanSessionVault, epoch: Int) {
        // A sign-out, or the student's own choice, came first.
        guard let email, vault.epoch == epoch, mayLearnEmail(owner: owner) else { return }
        state.recordings.email = email
        recordingsRuntime.address.isFromProfile = true
        storeEmail()
        publish([.recordings], rejection: nil)
    }

    private func mayLearnEmail(owner: Int) -> Bool {
        recordingsRuntime.identity?.owner == owner && state.recordings.email == nil && !recordingsRuntime.address.isEdited
            && platform.settings.value(RecordingsKey.emailDeclined) != .int(owner)
    }

    private func setEmail(_ email: PolimiEmail?) {
        guard let owner = recordingsRuntime.identity?.owner, email == nil || email != state.recordings.email else { return } // a removal can come before the address is known
        state.recordings.email = email
        (recordingsRuntime.address.isEdited, recordingsRuntime.address.isFromProfile) = (true, false)
        platform.settings.set(email == nil ? .int(owner) : nil, for: RecordingsKey.emailDeclined)
        storeEmail()
    }

    /// Into the saved session, with its cookies. Without one the next sign-in saves it.
    private func storeEmail() {
        guard let vault = recordingsVault(), let owner = recordingsRuntime.identity?.owner,
              platform.settings.value(RecordingsKey.sessionDiscarded) != .bool(true) else { return }
        let update = vault.updateEmail(state.recordings.email?.value, ownerUserID: owner, epoch: vault.epoch, now: platform.clock.now())
        cleanUpRecordings { engine in
            if case .failed(let type) = await update.value { engine.platform.log.log(.error, "address for Webex not saved: \(type)") }
        }
    }

    private func loadEmail(owner: Int) async {
        guard !recordingsRuntime.address.isLoaded, let vault = recordingsVault(), platform.settings.value(RecordingsKey.sessionDiscarded) != .bool(true) else { return }
        let epoch = vault.epoch
        let outcome = await vault.load(now: platform.clock.now()).value
        guard vault.epoch == epoch, recordingsRuntime.identity?.owner == owner else { return }
        adoptEmail(outcome, owner: owner)
    }

    /// The file of another account, or one that cannot be read, says nothing.
    private func adoptEmail(_ outcome: RecmanSessionVault.LoadOutcome, owner: Int) {
        switch outcome {
        case .none: recordingsRuntime.address.isLoaded = true
        case .session(let saved) where saved.ownerUserID == owner:
            recordingsRuntime.address.isLoaded = true
            let email = saved.email.flatMap(PolimiEmail.init)
            guard !recordingsRuntime.address.isEdited, !(recordingsRuntime.address.isFromProfile && email == nil) else { return }
            // Removed by the student, but the file could not be written then: it loses the address now.
            if email != nil, platform.settings.value(RecordingsKey.emailDeclined) == .int(owner) {
                state.recordings.email = nil
                return storeEmail()
            }
            state.recordings.email = email
        case .session, .undecodable, .unreadable: break
        }
    }

    private func forgetAddress() {
        disarmSessionEnd() // the next account's session has an end of its own
        recordingsRuntime.address.suggestion?.task.cancel()
        recordingsRuntime.address = RecordingsAddress()
        recordingsRuntime.lookup?.cancel()
        (state.recordings.email, state.recordings.sessionExpiresAt) = (nil, nil)
    }

    /// Only once the file is known to be this account's.
    func readSessionEnd(owner: Int) async {
        guard let vault = recordingsVault(), platform.settings.value(RecordingsKey.sessionDiscarded) != .bool(true) else { return }
        let epoch = vault.epoch
        let end = await vault.expirationDate().value
        guard vault.epoch == epoch, recordingsRuntime.identity?.owner == owner else { return }
        // Whoever is asking Polimi right now finds out by itself.
        if let end, end <= platform.clock.now(), state.recordings.access == .ready, recordingsRuntime.worker == nil { return sessionLapsed() }
        armSessionEnd(end, vaultEpoch: epoch)
        guard end != state.recordings.sessionExpiresAt else { return }
        state.recordings.sessionExpiresAt = end
        publish([.recordings], rejection: nil)
    }

    /// 4.0.x `scheduleSessionExpiration`: at the saved session's end the lecture is left, the file goes and the sign-in
    /// is asked for, without waiting for Polimi to refuse something. One sleep to a date, nothing polled.
    private func armSessionEnd(_ end: Date?, vaultEpoch: Int) {
        disarmSessionEnd()
        let clock = platform.clock
        guard let end, end > clock.now() else { return }
        recordingsRuntime.sessionEnd = Task { [weak self] in
            do { try await clock.sleep(until: end) } catch { return }
            await self?.savedSessionEnded(vaultEpoch: vaultEpoch)
        }
    }

    private func disarmSessionEnd() {
        recordingsRuntime.sessionEnd?.cancel()
        recordingsRuntime.sessionEnd = nil
    }

    private func savedSessionEnded(vaultEpoch: Int) {
        // Signed out, or somebody else, since it was armed.
        guard !Task.isCancelled, recordingsVault()?.epoch == vaultEpoch, recordingsRuntime.identity != nil else { return }
        // Not the student's close: the place is kept, but the lecture is not completed (#823).
        leavePlayback(closes: false)
        stopRecordingsWork()
        sessionLapsed()
        forgetAddress() // it lived in the file
        // Said before the deletion, which can fail or be cut off.
        platform.settings.set(.bool(true), for: RecordingsKey.sessionDiscarded)
        discardUnusableSession { discardRecordingsSession() }
        returnToReadyForCandidate()
        publish([.recordings], rejection: nil)
    }

    /// Nothing more can be read until the user signs in. The caller publishes.
    func sessionLapsed() {
        state.recordings.access = .needsSignIn
        stopLoading()
        recordingsRuntime.queue = []
        recordingsRuntime.running = nil
        closeRecordingsBrowser()
        let expiry = recordingsRuntime.synced.isEmpty ? [] : announceExpiry()
        publish([.recordings] + endSynced(recordingsRuntime.synced) + expiry, rejection: nil)
    }

    private var expiryNotice: RecordingsSessionExpiryNotice.Record? {
        guard case .data(let data)? = platform.settings.value(RecordingsKey.expiryNotice) else { return nil }
        return try? JSONDecoder().decode(RecordingsSessionExpiryNotice.Record.self, from: data)
    }

    private func changeExpiryNotice(_ change: (RecordingsSessionExpiryNotice.Record?, Int) -> RecordingsSessionExpiryNotice.Record?) {
        guard let owner = recordingsRuntime.identity?.owner else { return }
        let (old, new) = (expiryNotice, change(expiryNotice, owner))
        guard new != old, let new, let data = try? JSONEncoder().encode(new) else { return }
        platform.settings.set(.data(data), for: RecordingsKey.expiryNotice)
    }

    /// The archive answered: the next time it wants a sign-in is news.
    private func sessionWorks() {
        changeExpiryNotice { RecordingsSessionExpiryNotice.afterSignIn(owner: $1) }
    }

    /// Once per expiry, and never to who had no session (4.0.x, #295).
    private func announceExpiry() -> [EngineEvent] {
        guard RecordingsSessionExpiryNotice.shouldNotify(for: .needsSignIn(newlyPublished: 0), record: expiryNotice, owner: recordingsRuntime.identity?.owner,
                                                         notificationsEnabled: state.settings.notificationsEnabled) else { return [] }
        changeExpiryNotice(RecordingsSessionExpiryNotice.afterNotified)
        return notifyRecordings(.recordingsSignInExpired)
    }

    /// The sync got its answer for `keys`. With the last one, all it found is announced at once (4.0.x, #190).
    private func endSynced(_ keys: some Sequence<RecmanCourseKey>) -> [EngineEvent] {
        guard !recordingsRuntime.synced.isEmpty else { return [] }
        recordingsRuntime.synced.subtract(Array(keys))
        guard recordingsRuntime.synced.isEmpty else { return [] }
        defer { recordingsRuntime.published = 0 }
        return recordingsRuntime.published > 0 ? notifyRecordings(.newRecordings, count: recordingsRuntime.published) : []
    }

    private func stopLoading() {
        for key in state.recordings.listings.keys { state.recordings.listings[key]?.isLoading = false }
    }

    // MARK: Lists

    /// After a sync that reached WeBeep (`RecordingsSyncPolicy`). Apart from the run: it changes neither its outcome nor its end.
    /// Returns the events for the caller to publish.
    @discardableResult func refreshRecordings(after outcome: RunOutcome, trigger: RunTrigger) -> [EngineEvent] {
        if recordingsRuntime.identity != nil, state.recordings.access == .needsSignIn {
            // One sign-in at a time: WeBeep's comes first.
            return outcome == .serviceFailure(.authenticationExpired) || outcome == .credentialUnavailable ? [] : announceExpiry()
        }
        switch outcome {
        case .completed, .serviceFailure(.serviceUnavailable), .serviceFailure(.incompatibleResponse): break
        default: return []
        }
        guard trigger == .automatic, state.settings.dataSaver else {
            enqueueSynced(force: trigger == .manual)
            // The list a manual sync asks for can be the one already on its way.
            if trigger == .manual, !recordingsRuntime.synced.isEmpty { recordingsRuntime.syncedServesManual = true }
            return []
        }
        // The network can have changed while the run went.
        guard let identity = recordingsRuntime.identity, state.recordings.access == .ready else { return [] }
        let network = platform.network
        recordingsRuntime.followUp?.cancel()
        recordingsRuntime.isCheckingNetwork = true
        intake.beginWork()
        recordingsRuntime.followUp = Task { [weak self, intake] in
            defer { intake.endWork() }
            let now = await network.current()
            guard !Task.isCancelled else { return }
            await self?.refreshRecordings(on: now, for: identity)
        }
        return []
    }

    private func enqueueSynced(force: Bool) {
        let keys = selectedArchives
        if recordingsRuntime.synced.isEmpty { recordingsRuntime.syncedServesManual = false }
        enqueueRecordings(keys, force: force, quiet: true)
        recordingsRuntime.synced.formUnion(keys.filter { $0 == recordingsRuntime.running || recordingsRuntime.queue.contains($0) })
    }

    private func refreshRecordings(on network: NetworkSnapshot, for identity: RecordingsIdentity) {
        // Again, on the actor: a cancel, or a newer look, can have come between the task's own check and this hop.
        guard !Task.isCancelled else { return }
        recordingsRuntime.isCheckingNetwork = false
        if identity == recordingsRuntime.identity, !(state.settings.dataSaver && Self.pause(on: network) != nil) { enqueueSynced(force: false) }
        publish([.recordings], rejection: nil)
    }

    /// The system wants background work to yield (#188), or the schedule was dropped: the lists an automatic sync
    /// asked for are not read, and nothing is announced. Not while a manual sync waits for them (RB-001). What a page
    /// asked for, and a lecture being opened, stay.
    private func cancelSyncRefresh() {
        recordingsRuntime.followUp?.cancel()
        recordingsRuntime.isCheckingNetwork = false
        guard !recordingsRuntime.synced.isEmpty, !recordingsRuntime.syncedServesManual else { return }
        let dropped = recordingsRuntime.synced.intersection(recordingsRuntime.quiet)
        (recordingsRuntime.synced, recordingsRuntime.published) = ([], 0)
        for key in recordingsRuntime.queue where dropped.contains(key) { state.recordings.listings[key]?.isLoading = false }
        recordingsRuntime.queue.removeAll { dropped.contains($0) }
        guard let running = recordingsRuntime.running, dropped.contains(running), recordingsRuntime.worker != nil,
              !isOpeningPlayback, recordingsRuntime.pendingLink == nil else { return }
        let rest = interruptRecordings().filter { $0 != running }
        state.recordings.listings[running]?.isLoading = false
        resumeLists(rest)
    }

    /// Also when a page that shows them appears.
    func enqueueRecordings(_ keys: [RecmanCourseKey], force: Bool, quiet: Bool = false) {
        guard state.recordings.access == .ready, !state.isShutDown else { return }
        queueRecordings(keys, force: force, quiet: quiet)
        guard recordingsRuntime.worker == nil, !recordingsRuntime.queue.isEmpty else { return }
        startRecordingsWorker { engine, epoch in
            await engine.showCachedListings(epoch: epoch)
            guard await engine.openRecordingsBrowser(epoch: epoch, cookies: nil) != nil else { return }
            await engine.drainRecordings(epoch: epoch)
        }
    }

    /// The asked ones come first, those with nothing to show before the others.
    func queueRecordings(_ keys: [RecmanCourseKey], force: Bool, quiet: Bool = false) {
        if !quiet { recordingsRuntime.quiet.subtract(keys) }
        var wanted: [RecmanCourseKey] = []
        for key in keys where !wanted.contains(key) && key != recordingsRuntime.running && (force || isStale(key)) { wanted.append(key) }
        if quiet { recordingsRuntime.quiet.formUnion(wanted.filter { !recordingsRuntime.queue.contains($0) }) }
        let first = wanted.first
        let isEmpty: (RecmanCourseKey) -> Bool = { $0 == first || self.state.recordings.listings[$0]?.recordings == nil }
        wanted = wanted.filter(isEmpty) + wanted.filter { !isEmpty($0) }
        recordingsRuntime.queue = wanted + recordingsRuntime.queue.filter { !wanted.contains($0) }
        for key in wanted {
            state.recordings.listings[key, default: CourseRecordings()].isLoading = true
            state.recordings.listings[key]?.problem = nil
        }
    }

    func isStale(_ key: RecmanCourseKey) -> Bool {
        guard let listing = state.recordings.listings[key], !listing.isCached, listing.problem != .unavailable, listing.problem != .historyUnavailable,
              let updatedAt = listing.updatedAt else { return true }
        return platform.clock.now().timeIntervalSince(updatedAt) > Self.recordingsFreshness
    }

    func startRecordingsWorker(_ work: @escaping @Sendable (isolated BeepbarEngine, UInt64) async -> Void) {
        let epoch = recordingsRuntime.epoch
        let previous = recordingsRuntime.retired
        cancelQuietLearning()
        let quiet = (recordingsRuntime.warm.task, recordingsRuntime.warm.retired)
        intake.beginWork()
        recordingsRuntime.worker = Task { [weak self, intake] in
            defer { intake.endWork() }
            // One browser at a time: the one before has been told to end.
            await previous?.value
            await quiet.0?.value
            await quiet.1?.value
            await self?.runRecordings(epoch, work)
        }
    }

    private func runRecordings(_ epoch: UInt64, _ work: @Sendable (isolated BeepbarEngine, UInt64) async -> Void) async {
        guard epoch == recordingsRuntime.epoch else { return }
        await work(self, epoch)
        guard epoch == recordingsRuntime.epoch else { return }
        recordingsRuntime.worker = nil
        findPendingLink()
        // Asked for while the session was being saved.
        if !recordingsRuntime.queue.isEmpty { enqueueRecordings([], force: false) }
        // Cookies offered during a sign-in that was given up, or failed: only now is nothing running (#234).
        returnToReadyForCandidate()
        startQuiet()
    }

    /// The lists of the last launch, so that the pages are not empty while the archive answers.
    func showCachedListings(epoch: UInt64) async {
        guard !recordingsRuntime.cacheLoaded, let identity = recordingsRuntime.identity, let cache = recordingsCache() else { return }
        recordingsRuntime.cacheLoaded = true
        if platform.settings.value(RecordingsKey.listingsDeletionPending) == .bool(true) { return discardCachedListings() }
        let entries = await cache.load(owner: identity.owner, site: identity.site)
        // Cut short: the next one reads it.
        guard epoch == recordingsRuntime.epoch else { recordingsRuntime.cacheLoaded = false; return }
        guard !entries.isEmpty else { return }
        for entry in entries where state.recordings.listings[entry.key]?.recordings == nil {
            state.recordings.listings[entry.key, default: CourseRecordings()].recordings = entry.recordings
            state.recordings.listings[entry.key]?.updatedAt = entry.updatedAt
            state.recordings.listings[entry.key]?.isCached = true
        }
        publish([.recordings], rejection: nil)
    }

    func drainRecordings(epoch: UInt64) async {
        var succeeded = false, reopened = false
        while epoch == recordingsRuntime.epoch, let browser = recordingsRuntime.browser, !recordingsRuntime.queue.isEmpty {
            let key = recordingsRuntime.queue.removeFirst()
            recordingsRuntime.running = key
            do {
                let recordings = try await browser.recordings(for: key)
                guard epoch == recordingsRuntime.epoch else { return }
                recordingsRuntime.browserHasCandidate = false
                await record(recordings, for: key, epoch: epoch)
                guard epoch == recordingsRuntime.epoch else { return }
                succeeded = true
            } catch {
                guard epoch == recordingsRuntime.epoch else { return }
                if case RecmanBrowserError.needsSignIn = error {
                    // A browser that died took its cookies with it: once, the saved session gets another try.
                    guard !reopened else { return sessionLapsed() }
                    reopened = true
                    closeRecordingsBrowser()
                    guard await openRecordingsBrowser(epoch: epoch, cookies: nil) != nil else { return }
                    recordingsRuntime.queue.insert(key, at: 0)
                    continue
                }
                fail(key, RecordingsProblem(error))
            }
            recordingsRuntime.running = nil
            // Those that still wait are in the queue; a list that was not read has nothing to announce.
            let answered = recordingsRuntime.synced.subtracting(recordingsRuntime.queue)
            publish([.recordings] + endSynced(answered), rejection: nil)
        }
        guard epoch == recordingsRuntime.epoch else { return }
        if succeeded, let browser = recordingsRuntime.browser { await saveRecordingsSession(browser, epoch: epoch) }
        guard epoch == recordingsRuntime.epoch else { return }
        // Nothing stays in memory for a list that has been read, unless the browser is kept warm.
        releaseRecordingsBrowser()
    }

    /// What was on screen stays. When Polimi does not answer, the others would only wait for the same time limit.
    private func fail(_ key: RecmanCourseKey, _ problem: RecordingsProblem) {
        platform.log.log(.error, "recordings not read: \(problem.rawValue)")
        let failed = problem == .unavailable ? [key] + recordingsRuntime.queue : [key]
        if problem == .unavailable {
            recordingsRuntime.queue = []
            if recordingsRuntime.quiet.contains(key) { recordingsRuntime.unanswered += 1 }
        }
        for key in failed {
            // One time limit after a sync is noise, not news.
            let isQuiet = problem == .unavailable && recordingsRuntime.quiet.contains(key) && recordingsRuntime.unanswered < Self.recordingsQuietFailures
            if !isQuiet { state.recordings.listings[key]?.problem = problem }
            recordingsRuntime.quiet.remove(key)
            state.recordings.listings[key]?.isLoading = recordingsRuntime.queue.contains(key)
        }
    }

    /// The list, what was seen and the progress appear together: never a list with nobody's progress.
    private func record(_ recordings: [RecmanRecording], for key: RecmanCourseKey, epoch: UInt64) async {
        guard let identity = recordingsRuntime.identity, let history = recordingsHistory() else { return }
        let cacheEpoch = recordingsCache()?.epoch
        let legacy = await legacyHistory(owner: identity.owner)
        guard epoch == recordingsRuntime.epoch else { return }
        let snapshot: RecordingsHistorySnapshot
        do {
            var read: RecordingsHistorySnapshot
            var revision: UInt64
            repeat {
                revision = recordingsRuntime.revision
                try await awaitErasure(of: identity.owner, in: history)
                read = try await history.seenAndProgress(owner: identity.owner, key: key, ids: recordings.map(\.id), legacy: legacy ?? .init(ids: [], baselines: []))
                guard epoch == recordingsRuntime.epoch else { return }
            } while revision != recordingsRuntime.revision
            snapshot = read
            if legacy != nil { dropLegacyHistory() }
        } catch {
            guard epoch == recordingsRuntime.epoch else { return }
            return fail(key, .historyUnavailable)
        }
        recordingsRuntime.unanswered = 0
        recordingsRuntime.quiet.remove(key)
        sessionWorks()
        if recordingsRuntime.synced.contains(key) {
            recordingsRuntime.published += RecordingsSyncPolicy.newlyPublishedCount(
                previousIDs: state.recordings.listings[key]?.recordings.map { Set($0.map(\.id)) }, currentIDs: Set(recordings.map(\.id)),
                seenIDs: snapshot.seen, isBaseline: false, storedTotal: state.recordings.summaries[key]?.total)
        }
        let now = platform.clock.now()
        state.recordings.listings[key] = CourseRecordings(
            recordings: recordings, seenIDs: snapshot.seen, isLoading: recordingsRuntime.queue.contains(key), updatedAt: now)
        for recording in recordings { state.recordings.progress[RecordingsStudyState.identity(recording)] = snapshot.progress[recording.id] ?? .untouched }
        if let cacheEpoch { recordingsCache()?.store(recordings, for: key, updatedAt: now, owner: identity.owner, site: identity.site, epoch: cacheEpoch) }
        updateSummary(key)
        _ = changeStudy(confirmed: false) { $0.reconcile(recordings, for: key) }
    }

    // MARK: Seen and done

    /// False: there is no history to write to, and `write` will not run.
    @discardableResult private func writeHistory(_ write: @escaping @Sendable (isolated BeepbarEngine, RecordingsSeenHistory, Int) async -> Void) -> Bool {
        guard let history = recordingsHistory(), let owner = recordingsRuntime.identity?.owner else { return false }
        let previous = recordingsRuntime.writes
        intake.beginWork()
        recordingsRuntime.writes = Task { [weak self, intake] in
            defer { intake.endWork() }
            await previous?.value
            guard let self else { return }
            await write(self, history, owner)
        }
        return true
    }

    /// Whether what `history` said may still be shown.
    private func isCurrent(_ history: RecordingsSeenHistory, _ owner: Int) -> Bool {
        recordingsRuntime.history === history && recordingsRuntime.identity?.owner == owner
    }

    private func historyWorks(for key: RecmanCourseKey) {
        if state.recordings.listings[key]?.problem == .historyUnavailable { state.recordings.listings[key]?.problem = nil }
    }

    func acknowledgeRecordings(_ ids: [String], in key: RecmanCourseKey) {
        guard let seen = state.recordings.listings[key]?.seenIDs else { return }
        let new = ids.filter { !seen.contains($0) }
        guard !new.isEmpty else { return }
        writeHistory { engine, history, owner in
            let legacy = await engine.legacyHistory(owner: owner)
            do {
                try await engine.awaitErasure(of: owner, in: history)
                try await history.acknowledge(owner: owner, key: key, ids: new, legacy: legacy ?? .init(ids: [], baselines: []))
                if legacy != nil, engine.isCurrent(history, owner) { engine.dropLegacyHistory() }
            } catch {
                guard engine.isCurrent(history, owner), !(error is CancellationError) else { return }
                engine.platform.log.log(.error, "seen recordings not saved")
                engine.state.recordings.listings[key, default: CourseRecordings()].problem = .historyUnavailable
                engine.publish([.recordings], rejection: nil)
                return
            }
            guard engine.isCurrent(history, owner) else { return }
            engine.recordingsRuntime.revision += 1
            engine.historyWorks(for: key)
            engine.state.recordings.listings[key]?.seenIDs?.formUnion(new)
            engine.updateSummary(key)
            engine.publish([.recordings], rejection: nil)
        }
    }

    private func undoDone(_ identity: String) -> CourseOutcome {
        guard let undo = recordingsRuntime.undos[identity] else { return .rejected(.notFound) }
        if var lesson = addedLesson(identity) {
            recordingsRuntime.undos[identity] = nil
            forgetCrossing([identity])
            var restored = false
            let outcome = changeAdded(confirmed: true) { lessons in
                // Done by playback meanwhile: that stays, and so does the lesson's place.
                guard let entry = RecordingWatchProgress.restoreManual(lesson.progress, prior: undo.prior) else { return }
                restored = true
                lesson.progress = entry
                if undo.leftWatchlist { lesson.isWatchlisted = true }
                lessons.replace(lesson)
            }
            if outcome.rejection != nil { restoreUndo(identity, ifStill: nil, previous: undo) } else { tickEnded(identity, saved: restored) }
            return outcome
        }
        guard let recording = state.recordings.recording(identity) ?? undo.removed?.recording,
              let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear) else { return .rejected(.notFound) }
        recordingsRuntime.undos[identity] = nil
        // Also calls off a removal still waiting for the tick to be saved.
        forgetCrossing([identity])
        // Behind the tick's own write, so that an undo pressed at once waits for it.
        write([recording], in: key, event: .restoreManual(prior: undo.prior), ineffective: { engine in
            engine.restoreUndo(identity, ifStill: nil, previous: undo)
            engine.tickEnded(identity, saved: false)
        }) { engine in
            // Not what it was before: playback finished the lesson meanwhile, and that stays.
            var saved = engine.state.recordings.progress[identity]?.completed == (undo.prior ?? .untouched).completed
            if saved, let removed = undo.removed {
                let outcome = engine.changeStudy(confirmed: true) { if !$0.contains(removed.recording) { $0.bookmarks.append(removed) } }
                // The history is back and the bookmark is not: pressing again must still find it.
                if outcome.rejection != nil {
                    engine.restoreUndo(identity, ifStill: nil, previous: undo)
                    saved = false
                }
            }
            engine.tickEnded(identity, saved: saved)
        }
        return CourseOutcome()
    }

    /// The one place an outcome is written (#918). Every accepted `setDone` and `undoDone` ends here once, before it is
    /// published, or its history is cleared (`clearRecordings`): a host waits for one of the two, with no clock.
    func tickEnded(_ identity: String, saved: Bool) {
        recordingsRuntime.lastTick += 1
        state.recordings.ticks.last = recordingsRuntime.lastTick
        state.recordings.ticks.lessons[identity] = .init(serial: recordingsRuntime.lastTick, saved: saved, canUndo: recordingsRuntime.undos[identity] != nil)
    }

    /// A command `perform` refused: it failed, whatever the reason.
    func tickRefused(_ command: RecordingsCommand) {
        switch command {
        case .setDone(let id, _, _), .undoDone(let id): tickEnded(id, saved: false)
        default: break
        }
    }

    /// No limit: at most one small value for each lesson of the account, gone with it. Dropping them took the «Annulla»
    /// off lessons still on screen (#918).
    private func rememberTick(_ identity: String, _ undo: TickUndo) -> UInt64 {
        recordingsRuntime.lastUndo += 1
        var undo = undo
        undo.serial = recordingsRuntime.lastUndo
        recordingsRuntime.undos[identity] = undo
        return undo.serial
    }

    /// The command had no effect: the «Annulla» from before it is back, unless somebody changed it since. `expected`
    /// is the serial the command left there, nil when it left none: two ticks of a lesson can be equal in all else.
    private func restoreUndo(_ identity: String, ifStill expected: UInt64?, previous: TickUndo?) {
        if recordingsRuntime.undos[identity]?.serial == expected { recordingsRuntime.undos[identity] = previous }
    }

    private func setDone(_ identity: String, _ done: Bool, leavesWatchlist: Bool) -> CourseOutcome {
        if !done {
            forgetCrossing([identity])
        }
        let previous = recordingsRuntime.undos[identity]
        recordingsRuntime.undos[identity] = nil
        if let lesson = addedLesson(identity) {
            let serial = done ? rememberTick(identity, TickUndo(prior: lesson.progress, leftWatchlist: leavesWatchlist && lesson.courseID != nil && lesson.isWatchlisted)) : nil
            let outcome = changeAdded(confirmed: true) { lessons in
                var lesson = lesson
                lesson.progress = RecordingWatchProgress.setManual(lesson.progress, done: done)
                if done, leavesWatchlist, lesson.courseID != nil { lesson.isWatchlisted = false }
                lessons.replace(lesson)
            }
            if outcome.rejection != nil { restoreUndo(identity, ifStill: serial, previous: previous) } else { tickEnded(identity, saved: true) }
            return outcome
        }
        guard let recording = state.recordings.recording(identity),
              let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear) else {
            recordingsRuntime.undos[identity] = previous
            return .rejected(.notFound)
        }
        let removal = done && leavesWatchlist ? planRemoval(identity) : nil
        let serial = done ? rememberTick(identity, TickUndo(prior: state.recordings.progress[identity],
                                                            removed: removal == nil ? nil : state.recordings.study.bookmarks.first { $0.id == identity })) : nil
        write([recording], in: key, event: .manual(done: done), ineffective: { engine in
            engine.restoreUndo(identity, ifStill: serial, previous: previous)
            engine.tickEnded(identity, saved: false)
        }) { engine in
            if let removal { engine.takeOffWatchlist(identity, removal) }
            // Saved also when the bookmark stays: WATCHLIST says so.
            engine.tickEnded(identity, saved: true)
        }
        return CourseOutcome()
    }

    /// All of the course or nothing: the added lessons follow once the archive's are saved.
    private func setAllDone(courseID: Int64, _ done: Bool) -> CourseOutcome {
        guard let key = recordingsKeys[courseID] else { return .rejected(.notFound) }
        // A list of the last launch can lack lectures: «all» must be all of them.
        guard let listing = state.recordings.listings[key], !listing.isCached, let recordings = listing.recordings else { return .rejected(.state) }
        if !done { forgetCrossing(recordings.map(RecordingsStudyState.identity)) }
        write(recordings, in: key, event: .manual(done: done)) { engine in
            let ids = Set(engine.state.recordings.visibleLessons.recordings(courseID: courseID).map(\.id))
            guard !ids.isEmpty else { return }
            let outcome = engine.changeAdded(confirmed: true) { lessons in
                for var lesson in lessons.lessons where ids.contains(lesson.id) {
                    lesson.progress = RecordingWatchProgress.setManual(lesson.progress, done: done)
                    lessons.replace(lesson)
                }
            }
            // No outcome in TICKS for «all»: the course says it, as when the archive's part is not saved (#918).
            if outcome.rejection != nil { engine.state.recordings.listings[key, default: CourseRecordings()].problem = .historyUnavailable }
        }
        return CourseOutcome()
    }

    /// They are not done any more: only passing the end again makes them so, and until then they stay on the Watchlist.
    private func forgetCrossing(_ identities: [String]) {
        if let playing = recordingsRuntime.playback?.identity, identities.contains(playing) { recordingsRuntime.playback?.session.resetCrossing() }
        for identity in identities {
            recordingsRuntime.checkpoints.unticked[identity] = recordingsRuntime.checkpoints.count
            recordingsRuntime.removals[identity] = nil
        }
    }

    /// The Watchlist changes once the tick is saved. What the user chooses for this lesson meanwhile is newer (4.0.x `pendingWatchlistTickRemoval`).
    func planRemoval(_ identity: String) -> UInt64 {
        recordingsRuntime.lastRemoval += 1
        recordingsRuntime.removals[identity] = recordingsRuntime.lastRemoval
        return recordingsRuntime.lastRemoval
    }

    func takeOffWatchlist(_ identity: String, _ removal: UInt64) {
        guard recordingsRuntime.removals[identity] == removal else { return }
        recordingsRuntime.removals[identity] = nil
        _ = changeStudy(confirmed: true) { $0.bookmarks.removeAll { $0.id == identity } }
    }

    func updateAdded(_ id: String, _ change: (inout ManualWebexLesson) -> Void) {
        _ = changeAdded(confirmed: false) { lessons in
            guard var lesson = lessons.lessons.first(where: { $0.id == id }) else { return }
            change(&lesson)
            lessons.replace(lesson)
        }
    }

    /// `failed`: instead of showing it as a problem of the course. `ineffective`: nothing was written and the history
    /// is still the one shown. Never after «Dimentica» or the account changed: what it would bring back was erased.
    func write(_ recordings: [RecmanRecording], in key: RecmanCourseKey, event: RecordingProgressEvent, failed: (@Sendable (isolated BeepbarEngine) -> Void)? = nil,
               ineffective: (@Sendable (isolated BeepbarEngine) -> Void)? = nil, then: @escaping @Sendable (isolated BeepbarEngine) -> Void) {
        let started = writeHistory { engine, history, owner in
            let results: [RecordingProgressResult]
            do {
                try await engine.awaitErasure(of: owner, in: history)
                results = try await history.applyProgress(owner: owner, key: key, ids: recordings.map(\.id), event: event)
            } catch {
                guard engine.isCurrent(history, owner) else { return }
                if error is CancellationError {
                    // Nothing else publishes on this way out, and somebody waits for the outcome.
                    if let ineffective {
                        ineffective(engine)
                        engine.publish([.recordings], rejection: nil)
                    }
                    return
                }
                if let failed { return failed(engine) }
                ineffective?(engine)
                engine.state.recordings.listings[key, default: CourseRecordings()].problem = .historyUnavailable
                engine.publish([.recordings], rejection: nil)
                return
            }
            guard engine.isCurrent(history, owner) else { return }
            engine.recordingsRuntime.revision += 1
            engine.historyWorks(for: key)
            for (recording, result) in zip(recordings, results) { engine.state.recordings.progress[RecordingsStudyState.identity(recording)] = result.entry ?? .untouched }
            engine.updateSummary(key)
            let done = zip(recordings, results).filter { $1.entry?.isCompleted == true }.map(\.0)
            if !done.isEmpty {
                engine.dropCompletedNext(done, in: key)
                engine.acknowledgeRecordings(done.map(\.id), in: key)
            }
            then(engine)
            engine.publish([.recordings], rejection: nil)
        }
        if !started { ineffective?(self) }
    }

    private func updateSummary(_ key: RecmanCourseKey) {
        guard let listing = state.recordings.listings[key], !listing.isCached, let recordings = listing.recordings else { return }
        var entries: [String: RecordingWatchEntry] = [:]
        for recording in recordings { entries[recording.id] = state.recordings.progress[RecordingsStudyState.identity(recording)] }
        let new = listing.seenIDs.map { seen in recordings.count { !seen.contains($0.id) && entries[$0.id]?.isCompleted != true } }
        saveSummary(RecordingWatchProgress.courseSummary(recordings: recordings, entries: entries, live: [:], newCount: new), for: key)
    }

    /// Without the list the counts cannot be worked out, but a lecture that is done is not the next one.
    private func dropCompletedNext(_ recordings: [RecmanRecording], in key: RecmanCourseKey) {
        let listing = state.recordings.listings[key]
        guard listing?.recordings == nil || listing?.isCached == true, let saved = state.recordings.summaries[key],
              recordings.contains(where: { $0.id == saved.next?.id }) else { return }
        saveSummary(CourseWatchSummary(done: saved.done, total: saved.total, remainingMinutes: saved.remainingMinutes,
                                       unknownDurationCount: saved.unknownDurationCount, next: nil, newCount: saved.newCount), for: key)
    }

    /// Compared as they are saved: the saved one lacks details of the next lecture (4.0.x, #189).
    private func saveSummary(_ summary: CourseWatchSummary, for key: RecmanCourseKey) {
        guard let owner = recordingsRuntime.identity?.owner,
              state.recordings.summaries[key].map({ StoredCourseWatchSummary($0).persisted }) != StoredCourseWatchSummary(summary).persisted else { return }
        state.recordings.summaries[key] = summary
        guard let data = try? PropertyListEncoder().encode(StoredWatchSummaries(owner: owner, summaries: state.recordings.summaries)) else { return }
        RecordingsAccountSlot.store(data, in: RecordingsKey.summaries, owner: owner, read: settingsData, write: setSettingsData)
    }

    // MARK: Watchlist and added lessons

    private func loadStudy(owner: Int) {
        (recordingsRuntime.studyUnreadable, recordingsRuntime.addedUnreadable) = (false, false)
        state.recordings.access = .ready
        if case .data(let data)? = platform.settings.value(RecordingsKey.added(owner)) {
            if let saved = try? PropertyListDecoder().decode(ManualWebexLessons.self, from: data) { state.recordings.added = saved } else {
                recordingsRuntime.addedUnreadable = true
            }
        }
        if case .data(let data)? = platform.settings.value(RecordingsKey.study(owner)) {
            if let saved = try? PropertyListDecoder().decode(RecordingsStudyState.self, from: data) { state.recordings.study = saved } else {
                recordingsRuntime.studyUnreadable = true
            }
        }
        if let data = RecordingsAccountSlot.data(RecordingsKey.summaries, owner: owner, read: settingsData),
           let saved = try? PropertyListDecoder().decode(StoredWatchSummaries.self, from: data) {
            state.recordings.summaries = saved.summaries
        }
        if let notice = unreadableNotice { state.recordings.studyProblem = notice }
        state.recordings.canEditStudy = !recordingsRuntime.studyUnreadable
        state.recordings.canAddLessons = !recordingsRuntime.studyUnreadable && !recordingsRuntime.addedUnreadable
    }

    /// Of a saved list that could not be read, the Watchlist's first; nil when both were.
    private var unreadableNotice: BilingualText? {
        if recordingsRuntime.studyUnreadable {
            return BilingualText("La watchlist salvata non è leggibile. I dati originali sono stati conservati.", "The saved watchlist couldn't be read. The original data has been preserved.")
        }
        if recordingsRuntime.addedUnreadable {
            return BilingualText("Le lezioni aggiunte con un link Webex non sono leggibili. I dati originali sono stati conservati.", "The lessons added with a Webex link couldn't be read. The original data has been preserved.")
        }
        return nil
    }

    private static let watchlistNotSaved = BilingualText("Non è stato possibile salvare la watchlist. Riprova.", "Couldn't save the watchlist. Try again.")

    /// `confirmed`: what the student asked for is on the disk, or nothing changed and it is said (#918). One rewrite of
    /// a small file for each such command. What the app learns by itself goes with the coalesced write. False: the
    /// previous value goes back, or the screen would show what a restart forgets.
    private func store(_ data: Data, for key: String, confirmed: Bool) -> Bool {
        let previous = platform.settings.value(key)
        platform.settings.set(.data(data), for: key)
        guard confirmed else { return true }
        guard commitSettings() else {
            platform.settings.set(previous, for: key)
            state.recordings.studyProblem = Self.watchlistNotSaved
            return false
        }
        // Only its own notice goes. It had taken the place of an unreadable list's, which is still unreadable.
        if state.recordings.studyProblem == Self.watchlistNotSaved { state.recordings.studyProblem = unreadableNotice }
        return true
    }

    private func changeStudy(confirmed: Bool, _ change: (inout RecordingsStudyState) -> Void) -> CourseOutcome {
        guard let owner = recordingsRuntime.identity?.owner, state.recordings.canEditStudy else { return .rejected(.state) }
        var updated = state.recordings.study
        change(&updated)
        guard updated != state.recordings.study else { return CourseOutcome() }
        guard let data = try? PropertyListEncoder().encode(updated) else {
            state.recordings.studyProblem = Self.watchlistNotSaved
            return .rejected(.io)
        }
        guard store(data, for: RecordingsKey.study(owner), confirmed: confirmed) else { return .rejected(.io) }
        state.recordings.study = updated
        return CourseOutcome()
    }

    private func changeAdded(confirmed: Bool, _ change: (inout ManualWebexLessons) -> Void) -> CourseOutcome {
        guard let owner = recordingsRuntime.identity?.owner, state.recordings.canAddLessons else { return .rejected(.state) }
        var updated = state.recordings.added
        change(&updated)
        guard updated != state.recordings.added else { return CourseOutcome() }
        guard let data = try? PropertyListEncoder().encode(updated) else {
            state.recordings.studyProblem = Self.watchlistNotSaved
            return .rejected(.io)
        }
        guard store(data, for: RecordingsKey.added(owner), confirmed: confirmed) else { return .rejected(.io) }
        state.recordings.added = updated
        return CourseOutcome()
    }

    /// The recordings a sync found linked on the course pages. Refused, so dropped, while the recordings are off.
    func adoptLinkedLessons(_ found: [ManualWebexLesson], coursesRead: Set<Int64>) {
        guard !found.isEmpty || !coursesRead.isEmpty else { return }
        let before = state.recordings
        _ = changeAdded(confirmed: false) { $0.adopt(found, coursesRead: coursesRead) }
        if state.recordings != before { publish([.recordings], rejection: nil) }
    }

    private func addedLesson(_ identity: String) -> ManualWebexLesson? {
        state.recordings.added.lessons.first { RecordingsStudyState.identity($0.recording) == identity }
    }

    private func setWatchlisted(_ identity: String, courseID: Int64?, _ on: Bool) -> CourseOutcome {
        recordingsRuntime.removals[identity] = nil
        if var lesson = addedLesson(identity) {
            // One without a course is nowhere else: it can only be deleted.
            guard lesson.courseID != nil else { return .rejected(.state) }
            lesson.isWatchlisted = on
            return changeAdded(confirmed: true) { $0.replace(lesson) }
        }
        guard on else {
            // Kept for an «Annulla»: a lesson the archive no longer lists is known only by its bookmark.
            if let removed = state.recordings.study.bookmarks.first(where: { $0.id == identity }) {
                if recordingsRuntime.unbookmarked.count >= 20 { recordingsRuntime.unbookmarked = [:] }
                recordingsRuntime.unbookmarked[identity] = removed
            }
            return changeStudy(confirmed: true) { $0.bookmarks.removeAll { $0.id == identity } }
        }
        let removed = recordingsRuntime.unbookmarked[identity]
        guard let recording = state.recordings.recording(identity) ?? removed?.recording else { return .rejected(.notFound) }
        let name = courseRuntime.list.first { $0.id == courseID }.map(RecmanCourseSidebar.courseName) ?? removed?.courseName ?? recording.courseCode
        return changeStudy(confirmed: true) { if !$0.contains(recording) { $0.bookmarks.append(removed ?? .init(recording: recording, courseName: name)) } }
    }

    private func addLesson(link: String, title: String, courseID: Int64?, id: String?) -> CourseOutcome {
        let course = courseRuntime.list.first { $0.id == courseID }
        if courseID != nil, course == nil { return .rejected(.notFound) }
        var updated = state.recordings.added
        let now = platform.clock.now()
        let lesson: ManualWebexLesson
        do { lesson = try updated.add(link: link, title: title, courseName: course.map(RecmanCourseSidebar.courseName) ?? "", courseID: courseID, now: now, id: id) }
        catch ManualWebexLessons.AddError.duplicate { return .rejected(.busy) }
        catch { return .rejected(.invalidArgument) }
        let outcome = changeAdded(confirmed: true) { $0 = updated }
        // Saved already: Webex is only asked to improve it, so adding never waits.
        if outcome.rejection == nil { learnAddedLesson(lesson.id) }
        return outcome
    }

    /// Recordings switched off: the progress saved inside every account's added lessons, keeping the lessons (4.0.x
    /// `forgetManualProgress`): it is not in the history whose namespace rotates. `owner`'s also where the store cannot list its keys. What can't be read stays:
    /// it holds the lessons too. False then (#918).
    private func forgetAddedProgress(owner: Int?) -> Bool {
        var complete = true
        var keys = Set(platform.settings.keys(withPrefix: RecordingsKey.addedPrefix) ?? [])
        if let owner { keys.insert(RecordingsKey.added(owner)) }
        for key in keys {
            guard let value = platform.settings.value(key) else { continue }
            guard case .data(let data) = value,
                  let saved = try? PropertyListDecoder().decode(ManualWebexLessons.self, from: data) else { complete = false; continue }
            let forgotten = saved.forgettingProgress()
            guard forgotten != saved else { continue }
            guard let encoded = try? PropertyListEncoder().encode(forgotten) else { complete = false; continue }
            platform.settings.set(.data(encoded), for: key)
        }
        return complete
    }
}

/// What a tick replaced: the lesson's progress, and its bookmark if the tick took it off the Watchlist.
struct TickUndo {
    /// Set when it is remembered.
    var serial: UInt64 = 0
    var prior: RecordingWatchEntry?
    var removed: RecordingsStudyState.Bookmark?
    /// An added lesson's place on the Watchlist, taken by the tick.
    var leftWatchlist = false
}
