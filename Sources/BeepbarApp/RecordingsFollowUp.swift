import BeepbarCore
import BeepbarEngine
import Foundation
import os

/// What the recordings follow-up reads of the app.
@MainActor protocol RecordingsFollowUpSource: AnyObject {
    var isTerminating: Bool { get }
    var courses: [RemoteCourseSummary] { get }
    var lastRunCourses: [RemoteCourseSummary] { get }
    var enabledCourseIDs: Set<Int64> { get }
    var recordingsIfCreated: RecordingsController? { get }
    var operationDefaults: UserDefaults { get }
    var selectedSite: MoodleSite { get }
    var recordingsOwnerUserID: Int? { get }
    var dataSaverEnabled: Bool { get }
    var automaticSyncEnvironment: AutomaticSyncEnvironment { get }
    var notificationCoordinator: SyncNotificationCoordinator { get }
    /// Creates the Recordings controller: only a follow-up that really refreshes uses it.
    var recordings: RecordingsController { get }
}

/// How one materials run ended, named after the app's own code paths, so each path records what
/// happened and the mapping to `RecordingsMaterialsOutcome` stays one pure, table-tested function
/// (`WeBeepAuthenticationController.recordingsOutcome(for:)`). A run that never ended for its own
/// operation (superseded, never started) records nothing at all: there is deliberately no case
/// that a forgotten path could fall into by default.
enum MaterialsRunEnd: Equatable, Sendable {
    /// `completeSync` finished and published its result.
    case completed(conflicts: Int, failures: Int)
    /// `completeSync`: `finishReconciliation` threw (the pending choices couldn't be read).
    case pendingChoicesUnreadable
    /// `cancelledSync`, from any path ("Annulla", a cancelled task, quit).
    case cancelled
    /// `failedSync` with a WeBeep error.
    case serviceFailure(SyncServiceFailure)
    /// A local failure: `failedSync(error: nil)`, `busySync`, the enabled scopes unreadable.
    case localFailure
    /// `pausedMidRun`: Data Saver stopped an automatic run midway.
    case pausedMidRun(DataSaverPause)
    /// `runAutomaticSync`: `AutomaticSyncPolicy.decision` held the run back.
    case notRun(AutomaticSyncDecision)
    /// `runAutomaticSync`: the schedule was rebuilt while the network was read.
    case scheduleChanged
    /// Nothing to sync with: no root or database, no enabled course, nothing selected, no folder.
    case unconfigured
    /// `deferredAutomaticSync`: the folder was busy (`RootOperationGateError`) for an automatic run.
    case deferredWhileBusy
    /// `handleCredentialStorageError`, from a manual or an automatic run.
    case credentialUnavailable
    /// Superseded (sign-out, site or folder change mid-run) or never started (another operation
    /// was active): nothing ended for this operation.
    case superseded
}

/// The Recordings listings refresh that follows a materials run, outside the run itself.
@MainActor final class RecordingsFollowUp {
    private unowned let host: any RecordingsFollowUpSource

    init(host: any RecordingsFollowUpSource) {
        self.host = host
    }

    private var isTerminating: Bool { host.isTerminating }
    private var courses: [RemoteCourseSummary] { host.courses }
    private var lastRunCourses: [RemoteCourseSummary] { host.lastRunCourses }
    private var enabledCourseIDs: Set<Int64> { host.enabledCourseIDs }
    private var recordingsIfCreated: RecordingsController? { host.recordingsIfCreated }
    private var operationDefaults: UserDefaults { host.operationDefaults }
    private var selectedSite: MoodleSite { host.selectedSite }
    private var recordingsOwnerUserID: Int? { host.recordingsOwnerUserID }
    private var dataSaverEnabled: Bool { host.dataSaverEnabled }
    private var automaticSyncEnvironment: AutomaticSyncEnvironment { host.automaticSyncEnvironment }
    private var notificationCoordinator: SyncNotificationCoordinator { host.notificationCoordinator }

    /// The Recordings listings refresh that follows a sync run (owner decision 2026-10-12, see
    /// `RecordingsSyncPolicy`). Deliberately OUTSIDE the run: "Esci" and a quit from outside
    /// wait for the engine's shutdown (`prepareForTermination`), and a WebKit listing must never hold a quit
    /// (AGENTS.md, quit path). For the same reason `prepareForTermination` neither returns nor
    /// touches it: the process simply exits under it. It never calls `setSyncState`, never touches
    /// `activeOperationID` and never notifies a failure, so the menu and Home keep showing the
    /// materials result only. At most one runs: a sync ending while it runs merges into it.
    /// Cancelled with the identity it was started for (`cancelRecordingsFollowUp`).
    private(set) var task: Task<Void, Never>?

    /// Identifies `recordingsFollowUp`, so a finishing task clears only itself.
    private var taskID: UUID?

    /// Whether a "Sincronizza ora" relies on `recordingsFollowUp` (started it or merged into it),
    /// so dropping the schedule never stops it (RB-001 of #188). Replaced with each new follow-up.
    private(set) var reliance = FollowUpReliance()

    /// Bumped by `cancelRecordingsFollowUp`: a follow-up that resumes under an older value belongs
    /// to an account, site or folder that is gone and publishes nothing.
    private var generationCount = 0

    /// The "sign-in expired" notification of a skipped follow-up (`announceRecordingsSessionExpiry`).
    private(set) var expiryAnnouncement: Task<Void, Never>?

    /// How the last recordings follow-up ended, memory only (for the "N nuove registrazioni"
    /// notification and the menu, package D). Nil until one ends, and again with the account.
    var lastOutcome: RecordingsSyncOutcome?

    /// Refreshes the Recordings listings of `keys` for a sync follow-up; the Bool is `force`
    /// (ignore the 300 s freshness window: manual sync only). A seam so the integration is tested
    /// with a fake, without WebKit.
    /// Nil in production: the follow-up then calls `recordings.refreshForSync(keys, force:)`.
    /// Tests set it to a fake so no WebKit or Polimi request is involved.
    var refresh: (@MainActor (Set<RecmanCourseKey>, Bool) async -> RecordingsSyncOutcome)?

    /// The mapping table of `RecordingsMaterialsOutcome`, as one pure function. nil means nothing
    /// ended for the operation: no follow-up, not even a skipping one.
    nonisolated static func recordingsOutcome(for end: MaterialsRunEnd) -> RecordingsMaterialsOutcome? {
        switch end {
        case .completed(let conflicts, let failures):
            if conflicts > 0 { return .conflicts }
            return failures > 0 ? .partial : .synced
        case .pendingChoicesUnreadable, .localFailure: return .localFailure
        case .cancelled, .scheduleChanged: return .cancelled
        case .serviceFailure(let failure): return .failed(failure)
        case .pausedMidRun(let pause): return .pausedByDataSaver(pause)
        case .notRun(let decision): return .notRun(decision)
        case .unconfigured: return .notRun(.skipUnconfigured)
        case .deferredWhileBusy: return .notRun(.deferWhileBusy)
        case .credentialUnavailable: return .accountUnavailable
        case .superseded: return nil
        }
    }

    /// The Recman keys the follow-up refreshes: the selected courses, deduplicated. A manual sync
    /// has loaded `courses` by now; an automatic one uses what its refresh returned
    /// (`lastRunCourses`), so no extra WeBeep request is made.
    private func recordingsSyncKeys(trigger: RecordingsSyncTrigger) -> Set<RecmanCourseKey> {
        let source = trigger == .manual ? courses : lastRunCourses
        return Set(RecordingsPresentation.syncedCourses(source, enabledIDs: enabledCourseIDs).compactMap { RecmanCourseKey(course: $0) })
    }

    /// The gate's inputs, read without creating `RecordingsController`: with no controller the
    /// switch is read from defaults and access can only be `.ready` (a missing session is found
    /// by the refresh itself, never here).
    private func recordingsSyncDecision(after outcome: RecordingsMaterialsOutcome, trigger: RecordingsSyncTrigger, network: NetworkPathConditions?) -> (RecordingsSyncDecision, Set<RecmanCourseKey>) {
        let switchedOn = recordingsIfCreated?.isEnabled ?? RecordingsController.isSwitchedOn(in: operationDefaults)
        let access: RecordingsSyncAccess
        switch recordingsIfCreated?.access {
        case nil, .ready?: access = switchedOn ? .ready : .off
        case .off?: access = .off
        case .signingIn?: access = .signingIn
        case .needsSignIn?: access = .needsSignIn
        }
        // The keys are only computed when the cheap standing reasons don't already skip.
        let keys = switchedOn && selectedSite.university == .polimi ? recordingsSyncKeys(trigger: trigger) : []
        let decision = RecordingsSyncPolicy.decision(switchedOn: switchedOn, university: selectedSite.university, ownerKnown: recordingsOwnerUserID != nil, courseKeys: keys, outcome: outcome, trigger: trigger, dataSaverEnabled: dataSaverEnabled, currentNetwork: network, access: access)
        return (decision, keys)
    }

    /// Starts the Recordings listings refresh that follows a materials run, or nothing when the
    /// gate skips it (silently: a skip is never a failure). Returns the running task (new, or the
    /// one it merges into), nil when skipped.
    ///
    /// Never calls `setSyncState`, never touches `activeOperationID`, never notifies a failure and
    /// is not returned by `prepareForTermination`: the materials result stays what the menu and
    /// Home show, and a quit never waits for WebKit (AGENTS.md, quit path). The decision is taken
    /// twice: now without the network (cheap skips, and the merge), and again inside the task right
    /// before the refresh, for an automatic run with Data Saver on with the network read then,
    /// since the Mac may have moved to a hotspot during the run. Merge: a refresh already running
    /// serves this request too (a manual request does not upgrade a running automatic one to
    /// `force`; the next manual sync will).
    @discardableResult
    func start(after end: MaterialsRunEnd, trigger: RecordingsSyncTrigger) -> Task<Void, Never>? {
        // A run that ends while the app quits (a quit from outside waits for the run, which can
        // still finish successfully) must not start WebKit listings on the way out.
        guard !isTerminating else { return nil }
        guard let materials = Self.recordingsOutcome(for: end) else { return nil }
        let early = recordingsSyncDecision(after: materials, trigger: trigger, network: nil).0
        guard case .refresh = early else {
            // The skip because the Polimi session is already expired is the common ending of #295:
            // announce it (once per expiry), with no refresh task and nothing to merge into.
            if case .skip(.needsSignIn) = early, RecordingsSessionExpiryNotice.allowsSkipAnnouncement(after: materials),
               RecordingsSessionExpiryNotice.shouldNotify(for: .skipped(.needsSignIn), record: RecordingsController.expiryNotice(in: operationDefaults), owner: recordingsOwnerUserID, notificationsEnabled: true) {
                // Only when the record says it could notify: no task otherwise (principle 3).
                announceRecordingsSessionExpiry(.skipped(.needsSignIn))
            }
            return nil
        }
        // A follow-up the dropped schedule already cancelled can still be unwinding (a refresh
        // that ignores cancellation for a while): merging into it would leave this request with no
        // refresh at all, so it counts as absent. The old task's `defer` compares ids, so it
        // clears only itself (RB-104 of #225).
        if let task, !task.isCancelled {
            if trigger == .manual { reliance.markManual() }
            return task
        }
        let generation = generationCount
        let id = UUID()
        taskID = id
        reliance = FollowUpReliance()
        if trigger == .manual { reliance.markManual() }
        let started = Task { @MainActor [weak self] in
            guard let self else { return }
            // The app outlives the refresh it started.
            let owner = self.host
            defer { withExtendedLifetime(owner) {} }
            defer { if self.taskID == id { self.task = nil; self.taskID = nil } }
            // Only an automatic run with Data Saver on cares about the network now; a nil network
            // (unknown) never pauses.
            let network: NetworkPathConditions? = trigger == .automatic && self.dataSaverEnabled ? await self.automaticSyncEnvironment.currentNetwork() : nil
            guard !Task.isCancelled, self.generationCount == generation else { return }
            let (decision, keys) = self.recordingsSyncDecision(after: materials, trigger: trigger, network: network)
            guard case .refresh(let force) = decision else {
                // The session lapsed while this task waited (the network read): same as the early skip.
                if case .skip(.needsSignIn) = decision, RecordingsSessionExpiryNotice.allowsSkipAnnouncement(after: materials) { await self.sendRecordingsSessionExpiry(.skipped(.needsSignIn), generation: generation) }
                return
            }
            let result: RecordingsSyncOutcome
            if let refresh = self.refresh {
                result = await refresh(keys, force)
            } else {
                result = await self.host.recordings.refreshForSync(keys, force: force)
            }
            // An account, site or folder change meanwhile: the result belongs to a world that is gone.
            guard self.generationCount == generation else { return }
            self.lastOutcome = result
            // One aggregated notification for the lectures first seen by this refresh, including those
            // published before an outage or an expired session cut it short (#190); nothing for a
            // baseline or a cancellation. The coordinator applies the Notifiche switch.
            await self.notificationCoordinator.announceRecordingsRefresh(result, isCurrent: { [weak self] in self?.generationCount == generation })
            // And, separately, the one "Polimi sign-in expired" notice when the refresh met an
            // expired session (#295); the pure rules decide, so it is at most once per expiry.
            await self.sendRecordingsSessionExpiry(result, generation: generation)
        }
        task = started
        return started
    }

    /// Runs `sendRecordingsSessionExpiry` for a skipped follow-up, which has no task of its own.
    /// Kept in `recordingsExpiryAnnouncement` (not merged into `recordingsFollowUp`): the follow-up
    /// the caller waits on is unchanged. A stale generation (account change) stops it at send time.
    private func announceRecordingsSessionExpiry(_ outcome: RecordingsSyncOutcome) {
        let generation = generationCount
        expiryAnnouncement = Task { @MainActor [weak self] in
            guard let self else { return }
            let owner = self.host
            await self.sendRecordingsSessionExpiry(outcome, generation: generation)
            withExtendedLifetime(owner) {}
        }
    }

    /// The "Polimi sign-in expired" notification of #295 for a follow-up that ended with `outcome`.
    /// The record lives in UserDefaults (`RecordingsController.expiryNoticeKey`), read here without
    /// creating `RecordingsController`; a follow-up from another account (`generation`) sends nothing.
    private func sendRecordingsSessionExpiry(_ outcome: RecordingsSyncOutcome, generation: Int) async {
        guard RecordingsSessionExpiryNotice.isExpiry(outcome), let owner = recordingsOwnerUserID else { return }
        let defaults = operationDefaults
        await notificationCoordinator.announceRecordingsSessionExpiry(
            outcome, owner: owner,
            record: { RecordingsController.expiryNotice(in: defaults) },
            markNotified: { RecordingsController.setExpiryNotice(RecordingsSessionExpiryNotice.afterNotified(RecordingsController.expiryNotice(in: defaults), owner: owner), in: defaults) },
            isCurrent: { [weak self] in
                guard let self, self.generationCount == generation, self.recordingsOwnerUserID == owner else { return false }
                // A quick sign-in (or the switch turned off) while macOS's permission was read
                // makes "expired" stale. No controller (a test seam) means nothing to contradict.
                switch self.recordingsIfCreated?.access {
                case .ready?, .signingIn?, .off?: return false
                case .needsSignIn?, nil: return true
                }
            })
    }

    /// Stops the follow-up of a context that no longer exists (sign-out, site, account, folder
    /// change): it publishes nothing and the seam is told through task cancellation.
    func cancel() {
        generationCount += 1
        task?.cancel()
        task = nil
        taskID = nil
        expiryAnnouncement?.cancel()
        expiryAnnouncement = nil
    }

    /// Whether a sync run's linked-recordings batch may be written: the run's account is still the
    /// current one, the site is Polimi's, and the owner is known.
    nonisolated static func mayAdoptLinkedRecordings(operationIsCurrent: Bool, university: MoodleUniversity, startOwner: Int?, currentOwner: Int?) -> Bool {
        operationIsCurrent && university == .polimi && startOwner != nil && startOwner == currentOwner
    }
}

/// Whether a "Sincronizza ora" relies on a recordings follow-up: marked when a manual run starts
/// it or merges into it, never cleared. Read by the automatic run's cancellation handler, which
/// runs synchronously off the main actor, hence the lock (RB-001 of #188).
final class FollowUpReliance: Sendable {
    private let manual = OSAllocatedUnfairLock(initialState: false)
    func markManual() { manual.withLock { $0 = true } }
    var servesManualSync: Bool { manual.withLock { $0 } }
}
