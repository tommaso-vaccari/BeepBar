import BeepbarCore
import Foundation

// The notifications slice (#458): which notification a run or a failure produces, deduplicated, queued
// in the `NOTIFICATIONS` read model (model 11) for the host to deliver, and the acknowledgement rules of
// docs/windows-c-api.md ("Notifications"). Decisions ported from `SyncNotificationCoordinator`
// (`notifyAutomaticRun`, `notifyManualRun`, `notify(issue:)`, `clearFailure`); delivery stays in each UI.
// The macOS permission check is the host's: the engine decides on the "Notifiche" switch only.
//
// Persistence: the queue and the highest id ever assigned are one JSON document under
// `EngineSettings.Key.notificationQueue`, written on every change, so ids are never reused and pending
// items survive a restart (delivery is at least once).
//
// DUPLICATION (#464): the texts of the four issues are the app's `AutomaticNotificationIssue`
// (`SyncNotifications.swift`), same `tr` pairs; the conflicts and new-materials texts come from the
// engine's `SyncCopy`, those of the recordings from the Core.

public enum EngineNotificationKind: String, Sendable, Equatable, CaseIterable {
    case conflicts
    case newMaterials
    /// An excluded file Moodle updated (#410).
    case excludedUpdates
    /// An agent kept both versions of conflicting files (#603).
    case agentKeptBoth
    // The four failure issues. The raw values are the 4.0.x `AutomaticNotificationIssue` ones and the
    // deduplication conditions: they must not change.
    case authenticationExpired
    case serviceUnavailable
    case incompatibleResponse
    case partialSync
    case newRecordings
    case recordingsSignInExpired
}

/// One pending notification.
public struct EngineNotificationItem: Sendable, Equatable {
    public let id: Int64
    public let kind: EngineNotificationKind
    /// Both languages; the reader picks one (`BilingualText.text(for:)`) with `EngineSnapshot.language`.
    public let title: BilingualText
    public let body: BilingualText
    /// What the host may offer next to a click on the notification. `"open"` is the click itself.
    public let actionIds: [String]
    public let destination: NotificationDestination
    public let createdAt: Date
    /// The excluded updates this item reports; acknowledging the item records them as notified (#410).
    let excluded: [ExcludedUpdate]
    /// The site and folder `excluded` was reported for: its acknowledgement records them only while both
    /// still hold (the account is covered by the purge on retirement), and is dropped otherwise.
    let siteID: String?
    let rootID: UUID?
}

/// The `NOTIFICATIONS` read model.
public struct NotificationsSnapshot: Sendable, Equatable {
    /// Pending (unacknowledged) items in ascending id order, at most `BeepbarEngine.notificationCap`.
    public internal(set) var items: [EngineNotificationItem] = []
    /// The highest id ever assigned, also after an item was acknowledged or dropped at the cap; 0 when none.
    /// An acknowledgement above it is invalid.
    public internal(set) var lastID: Int64 = 0
}

private struct StoredQueue: Codable {
    struct Excluded: Codable {
        var remoteID: String
        var courseID: Int64?
        var fileName: String
        var revision: String
    }

    struct Item: Codable {
        var id: Int64
        var kind: String
        var titleIt: String
        var titleEn: String
        var bodyIt: String
        var bodyEn: String
        var actionIds: [String]
        var destination: String
        var createdAt: Double
        var excluded: [Excluded]
        var siteID: String?
        var rootID: String?
    }

    var schemaVersion = 1
    var lastID: Int64
    var items: [Item]
}

enum NotificationCopy {
    static func title(_ kind: EngineNotificationKind, count: Int = 1) -> BilingualText {
        switch kind {
        case .authenticationExpired: BilingualText("Accesso scaduto", "Sign-in expired")
        case .serviceUnavailable: BilingualText("Piattaforma non disponibile", "Platform unavailable")
        case .incompatibleResponse: BilingualText("Problema con la piattaforma", "Platform problem")
        case .partialSync: BilingualText("Sincronizzazione incompleta", "Sync incomplete")
        case .conflicts:
            count == 1 ? BilingualText("Conflitto da risolvere", "Conflict to resolve") : BilingualText("Conflitti da risolvere", "Conflicts to resolve")
        case .newMaterials:
            count == 1 ? BilingualText("Nuovo materiale disponibile", "New material available") : BilingualText("Nuovi materiali disponibili", "New materials available")
        case .agentKeptBoth:
            count == 1 ? BilingualText("Conflitto risolto da un agente", "Conflict resolved by an agent") : BilingualText("Conflitti risolti da un agente", "Conflicts resolved by an agent")
        case .excludedUpdates:
            count == 1 ? BilingualText("Materiale escluso aggiornato", "Excluded material updated") : BilingualText("Materiali esclusi aggiornati", "Excluded materials updated")
        case .newRecordings, .recordingsSignInExpired: recordings(kind, count: count).title
        }
    }

    static func body(_ kind: EngineNotificationKind, count: Int = 1, excluded: [ExcludedUpdate] = []) -> BilingualText {
        switch kind {
        case .authenticationExpired:
            BilingualText("Apri BeepBar e accedi di nuovo per riprendere la sincronizzazione.", "Open BeepBar and sign in again to resume syncing.")
        case .serviceUnavailable:
            BilingualText("La piattaforma non risponde. I materiali locali restano disponibili.", "The platform isn't responding. Your local materials remain available.")
        case .incompatibleResponse:
            BilingualText("La piattaforma ha restituito una risposta inattesa. Apri BeepBar per i dettagli.", "The platform returned an unexpected response. Open BeepBar for details.")
        case .partialSync:
            BilingualText("Alcuni materiali non sono stati aggiornati. Apri BeepBar per i dettagli.", "Some materials weren't updated. Open BeepBar for details.")
        case .conflicts: SyncCopy.conflictNotificationText(count)
        case .newMaterials: SyncCopy.newMaterialsNotificationText(count)
        case .agentKeptBoth:
            // One file is named by `agentKeptBoth(file:course:)`.
            BilingualText("Un agente ha tenuto entrambe le versioni di \(count) file.", "An agent kept both versions of \(count) files.")
        case .excludedUpdates:
            // One file: the Activity's own line for an excluded file with a new version
            // (`CourseMaterialsScreen`, `tr("«\(name)» (escluso) è stato aggiornato su WeBeep", ...)`). The
            // Activity has no plural, so several files keep a plain count (new text, #410).
            count == 1
                ? BilingualText("«\(excluded.first?.fileName ?? "")» (escluso) è stato aggiornato su WeBeep", "“\(excluded.first?.fileName ?? "")” (excluded) was updated on WeBeep")
                : BilingualText("Moodle ha nuove versioni di \(count) file che hai escluso.", "Moodle has new versions of \(count) files you excluded.")
        case .newRecordings, .recordingsSignInExpired: recordings(kind, count: count).body
        }
    }

    static func agentKeptBoth(file: String, course: String?) -> BilingualText {
        guard let course else {
            return BilingualText("Un agente ha tenuto entrambe le versioni di «\(file)».", "An agent kept both versions of “\(file)”.")
        }
        return BilingualText(
            "Un agente ha tenuto entrambe le versioni di «\(file)» (\(course)).", "An agent kept both versions of “\(file)” (\(course)).")
    }

    private static func recordings(_ kind: EngineNotificationKind, count: Int) -> NotificationText {
        (kind == .newRecordings ? NotificationPolicy.recordingsNotification(newCount: count) : nil) ?? RecordingsSessionExpiryNotice.text()
    }

    static func destination(_ kind: EngineNotificationKind) -> NotificationDestination {
        switch kind {
        case .conflicts: .conflicts
        case .newMaterials, .excludedUpdates, .agentKeptBoth: .activity
        case .authenticationExpired, .serviceUnavailable, .incompatibleResponse, .partialSync: .home
        case .newRecordings, .recordingsSignInExpired: .recordings
        }
    }
}

extension BeepbarEngine {
    /// At most this many items stay pending; beyond it the oldest is dropped and the drop is logged.
    public static let notificationCap = 100

    var deduplication: SettingsDeduplicationStore {
        SettingsDeduplicationStore(settings: platform.settings, prefix: EngineSettings.Key.notificationDeduplicationPrefix)
    }

    // MARK: Storage

    static func loadNotifications(from store: any SettingsStore) -> NotificationsSnapshot {
        guard case .data(let data)? = store.value(EngineSettings.Key.notificationQueue),
              let stored = try? JSONDecoder().decode(StoredQueue.self, from: data), stored.schemaVersion == 1 else { return NotificationsSnapshot() }
        var items: [EngineNotificationItem] = []
        for item in stored.items {
            // An unknown kind or destination (a newer build wrote it) is dropped, never shown wrong.
            guard let kind = EngineNotificationKind(rawValue: item.kind), let destination = NotificationDestination(rawValue: item.destination) else { continue }
            items.append(EngineNotificationItem(
                id: item.id, kind: kind, title: BilingualText(item.titleIt, item.titleEn), body: BilingualText(item.bodyIt, item.bodyEn),
                actionIds: item.actionIds, destination: destination, createdAt: Date(timeIntervalSince1970: item.createdAt),
                excluded: item.excluded.map { ExcludedUpdate(remoteID: $0.remoteID, courseID: $0.courseID, fileName: $0.fileName, revision: $0.revision) },
                siteID: item.siteID, rootID: item.rootID.flatMap(UUID.init(uuidString:))))
        }
        items.sort { $0.id < $1.id }
        let lastID = max(stored.lastID, items.last?.id ?? 0)
        return NotificationsSnapshot(items: Array(items.suffix(notificationCap)), lastID: lastID)
    }

    private func persistNotifications() {
        let stored = StoredQueue(
            lastID: state.notifications.lastID,
            items: state.notifications.items.map {
                StoredQueue.Item(
                    id: $0.id, kind: $0.kind.rawValue, titleIt: $0.title.italian, titleEn: $0.title.english, bodyIt: $0.body.italian,
                    bodyEn: $0.body.english, actionIds: $0.actionIds, destination: $0.destination.rawValue,
                    createdAt: $0.createdAt.timeIntervalSince1970,
                    excluded: $0.excluded.map { StoredQueue.Excluded(remoteID: $0.remoteID, courseID: $0.courseID, fileName: $0.fileName, revision: $0.revision) },
                    siteID: $0.siteID, rootID: $0.rootID?.uuidString)
            })
        guard let data = try? JSONEncoder().encode(stored) else { return }
        platform.settings.set(.data(data), for: EngineSettings.Key.notificationQueue)
    }

    // MARK: Queueing

    func enqueueAgentNotice(count: Int, file: String, course: String?) {
        enqueueNotification(.agentKeptBoth, count: count, body: count == 1 ? NotificationCopy.agentKeptBoth(file: file, course: course) : nil)
    }

    private func enqueueNotification(
        _ kind: EngineNotificationKind, count: Int = 1, excluded: [ExcludedUpdate] = [], body: BilingualText? = nil
    ) {
        state.notifications.lastID += 1
        state.notifications.items.append(EngineNotificationItem(
            id: state.notifications.lastID, kind: kind, title: NotificationCopy.title(kind, count: count), body: body ?? NotificationCopy.body(kind, count: count, excluded: excluded),
            actionIds: ["open"], destination: NotificationCopy.destination(kind), createdAt: platform.clock.now(), excluded: excluded,
            siteID: excluded.isEmpty ? nil : courseSite.id, rootID: excluded.isEmpty ? nil : state.settings.rootID))
        while state.notifications.items.count > Self.notificationCap {
            let dropped = state.notifications.items.removeFirst()
            platform.log.log(.warning, "notification \(dropped.id) dropped at the cap of \(Self.notificationCap)")
        }
        persistNotifications()
    }

    /// 4.0.x `notify(issue:)`: the switch, then the deduplication record (not recorded while the switch is off,
    /// so an issue from while off is announced once back on).
    func notifyIssue(_ kind: EngineNotificationKind) -> [EngineEvent] {
        guard state.settings.notificationsEnabled,
              deduplication.shouldNotify(condition: kind.rawValue, fingerprint: kind.rawValue, now: platform.clock.now()) else { return [] }
        enqueueNotification(kind)
        return [.notification]
    }

    /// What a finished run announces: 4.0.x `notifyAutomaticRun` (conflicts, then the incomplete sync or the
    /// new materials) for an automatic run, `notifyManualRun` (new materials) for a manual one, and the
    /// excluded files Moodle updated (#410) for either. Called after the run is gone and in its publish,
    /// so no suspension separates the checks from the queue. Returns the events to publish.
    func notificationsAfterRun(trigger: RunTrigger, progress: SyncProgress, pending: PendingChoiceCounts) -> [EngineEvent] {
        if progress.failures == 0 { clearFailureRecords() }
        // Clearing is not gated by the switch: conflicts that come back later are announced as new.
        if trigger == .automatic, pending.conflicts == 0 { deduplication.resolve(condition: "conflicts") }
        guard state.settings.notificationsEnabled else { return [] }
        let now = platform.clock.now()
        var queued = false
        if trigger == .automatic {
            if pending.conflicts > 0, deduplication.shouldNotify(condition: "conflicts", fingerprint: pending.conflictFingerprint, now: now) {
                enqueueNotification(.conflicts, count: pending.conflicts)
                queued = true
            }
            if progress.failures > 0 {
                queued = !notifyIssue(.partialSync).isEmpty || queued
            } else if progress.installed > 0 {
                enqueueNotification(.newMaterials, count: progress.installed)
                queued = true
            }
        } else if progress.added > 0 {
            enqueueNotification(.newMaterials, count: progress.added)
            queued = true
        }
        let updates = progress.excludedUpdates
        if !updates.isEmpty {
            let fingerprint = updates.map { "\($0.remoteID):\($0.revision)" }.sorted().joined(separator: "|")
            if deduplication.shouldNotify(condition: "excludedUpdates", fingerprint: fingerprint, now: now) {
                enqueueNotification(.excludedUpdates, count: updates.count, excluded: updates)
                queued = true
            }
        }
        return queued ? [.notification] : []
    }

    /// The new lectures a sync found, or that the Polimi session is over. The caller decides whether it is news.
    func notifyRecordings(_ kind: EngineNotificationKind, count: Int = 1) -> [EngineEvent] {
        guard state.settings.notificationsEnabled else { return [] }
        enqueueNotification(kind, count: count)
        return [.notification]
    }

    /// 4.0.x `clearFailure`: a good run, a sign-out or a new sign-in lets the issues be announced again.
    func clearFailureRecords() {
        for kind in [EngineNotificationKind.authenticationExpired, .serviceUnavailable, .incompatibleResponse, .partialSync] {
            deduplication.resolve(condition: kind.rawValue)
        }
    }

    /// Drops every pending item and its payload: an account was retired, or the switch went off. `lastID`
    /// stays, so an id is never reused.
    func purgeNotifications() {
        dropAgentNotice()
        guard !state.notifications.items.isEmpty else { return }
        state.notifications.items = []
        persistNotifications()
    }

    // MARK: Acknowledgement

    private enum ExcludedRecording { case recorded, busy, failed }

    /// `.acknowledgeNotifications` (#462): every pending item with `id <= upToID` is acknowledged, in
    /// order, and the first one that cannot be stops it: that item and the later ones stay pending, so
    /// delivery is at least once. Idempotent; an id that is not pending acknowledges only what is at or
    /// below it. An excluded-update item records its own payload as notified (#410) before it goes; that
    /// is refused while a run is active (`.busy`, a run replaces what is reported) and a failed write is
    /// `.io`. The earlier items are acknowledged either way, and the rejection says why it stopped.
    func acknowledgeNotifications(upTo upToID: Int64) async -> CourseOutcome {
        guard upToID >= 0, upToID <= state.notifications.lastID else { return .rejected(.invalidArgument) }
        guard upToID > 0 else { return CourseOutcome() }
        var through = upToID
        var stopped: EngineStatus?
        // The queue and the account are read again after every await: a sign-in that completed meanwhile
        // purged the items, and what is left of this list belongs to the old account.
        let epoch = state.account.accountEpoch
        let candidates = state.notifications.items.filter { $0.id <= upToID && !$0.excluded.isEmpty }
        for item in candidates {
            guard state.account.accountEpoch == epoch, state.notifications.items.contains(where: { $0.id == item.id }) else { break }
            switch await recordExcluded(of: item) {
            case .recorded: continue
            case .busy: stopped = .busy
            case .failed: stopped = .io
            }
            through = item.id - 1
            break
        }
        // After the awaits: anything queued meanwhile has a higher id and stays.
        let before = state.notifications.items.count
        state.notifications.items.removeAll { $0.id <= through }
        if state.notifications.items.count != before { persistNotifications() }
        if stopped != nil { platform.log.log(.warning, "notification acknowledgement stopped at the first item that could not be recorded") }
        return stopped.map { .rejected($0) } ?? CourseOutcome()
    }

    private func recordExcluded(of item: EngineNotificationItem) async -> ExcludedRecording {
        guard !state.sync.isActive else { return .busy }
        // Another site or folder than the one it was reported for: nothing to record, the item just goes.
        guard item.siteID == courseSite.id, let rootID = item.rootID, rootID == state.settings.rootID,
              state.account.state != .notConnected else { return .recorded }
        // Kept until the folder has been checked again.
        guard authorizedRoot?.id == rootID, let runner = platform.syncRunner?(courseSite) else { return .failed }
        let stamp = courseStamp
        do {
            try await runner.acknowledgeExcludedUpdates(item.excluded, rootID: rootID)
        } catch {
            return .failed
        }
        // What is shown as pending goes only if it still is theirs.
        if isCurrent(stamp) { state.sync.excludedUpdates.removeAll { item.excluded.contains($0) } }
        return .recorded
    }
}
