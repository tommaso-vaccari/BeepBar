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
// engine's `SyncCopy`. Recordings notifications (#446) are not here yet.

public enum EngineNotificationKind: String, Sendable, Equatable, CaseIterable {
    case conflicts
    case newMaterials
    /// An excluded file Moodle updated (#410).
    case excludedUpdates
    // The four failure issues. The raw values are the 4.0.x `AutomaticNotificationIssue` ones and the
    // deduplication conditions: they must not change.
    case authenticationExpired
    case serviceUnavailable
    case incompatibleResponse
    case partialSync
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
        case .excludedUpdates:
            count == 1 ? BilingualText("Materiale escluso aggiornato", "Excluded material updated") : BilingualText("Materiali esclusi aggiornati", "Excluded materials updated")
        }
    }

    static func body(_ kind: EngineNotificationKind, count: Int = 1) -> BilingualText {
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
        case .excludedUpdates:
            // New text (4.0.x has no excluded-update notification, #410): to be confirmed by the owner.
            count == 1
                ? BilingualText("Moodle ha una nuova versione di un file che hai escluso.", "Moodle has a new version of a file you excluded.")
                : BilingualText("Moodle ha nuove versioni di \(count) file che hai escluso.", "Moodle has new versions of \(count) files you excluded.")
        }
    }

    static func destination(_ kind: EngineNotificationKind) -> NotificationDestination {
        switch kind {
        case .conflicts: .conflicts
        case .newMaterials, .excludedUpdates: .activity
        case .authenticationExpired, .serviceUnavailable, .incompatibleResponse, .partialSync: .home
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
                excluded: item.excluded.map { ExcludedUpdate(remoteID: $0.remoteID, courseID: $0.courseID, fileName: $0.fileName, revision: $0.revision) }))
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
                    excluded: $0.excluded.map { StoredQueue.Excluded(remoteID: $0.remoteID, courseID: $0.courseID, fileName: $0.fileName, revision: $0.revision) })
            })
        guard let data = try? JSONEncoder().encode(stored) else { return }
        platform.settings.set(.data(data), for: EngineSettings.Key.notificationQueue)
    }

    // MARK: Queueing

    private func enqueueNotification(_ kind: EngineNotificationKind, count: Int = 1, excluded: [ExcludedUpdate] = []) {
        state.notifications.lastID += 1
        state.notifications.items.append(EngineNotificationItem(
            id: state.notifications.lastID, kind: kind, title: NotificationCopy.title(kind, count: count), body: NotificationCopy.body(kind, count: count),
            actionIds: ["open"], destination: NotificationCopy.destination(kind), createdAt: platform.clock.now(), excluded: excluded))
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

    /// 4.0.x `clearFailure`: a good run, a sign-out or a new sign-in lets the issues be announced again.
    func clearFailureRecords() {
        for kind in [EngineNotificationKind.authenticationExpired, .serviceUnavailable, .incompatibleResponse, .partialSync] {
            deduplication.resolve(condition: kind.rawValue)
        }
    }

    // MARK: Acknowledgement

    /// `.acknowledgeNotifications` (#462): every pending item with `id <= upToID` is acknowledged; an id that
    /// is not pending acknowledges only what is at or below it. Idempotent. An acknowledged excluded-update item
    /// records its files as notified (#410), unless a run is going: a run replaces what is pending, and the next
    /// run reports them again (the deduplication record keeps that from notifying twice within a day). A failed
    /// write there is logged and does not hold the acknowledgement back.
    func acknowledgeNotifications(upTo upToID: Int64) async -> CourseOutcome {
        guard upToID >= 0, upToID <= state.notifications.lastID else { return .rejected(.invalidArgument) }
        guard upToID > 0 else { return CourseOutcome() }
        let excluded = state.notifications.items.filter { $0.id <= upToID }.flatMap(\.excluded)
        if !excluded.isEmpty, !state.sync.isActive {
            let outcome = await acknowledgeExcluded(excluded)
            if outcome.rejection != nil { platform.log.log(.warning, "excluded updates not recorded as notified; the next run reports them again") }
        }
        // After the await: anything queued meanwhile has a higher id and stays.
        let before = state.notifications.items.count
        state.notifications.items.removeAll { $0.id <= upToID }
        if state.notifications.items.count != before { persistNotifications() }
        return CourseOutcome()
    }
}
