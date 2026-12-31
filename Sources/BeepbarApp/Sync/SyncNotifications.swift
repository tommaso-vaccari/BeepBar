import AppKit
import BeepbarCore
import BeepbarEngine
@preconcurrency import UserNotifications

/// The part of macOS's notification center BeepBar uses. `SystemNotificationCenter` in the app;
/// tests use a fake, so they can prove what reaches macOS without a real notification center
/// (which a test process doesn't have).
protocol NotificationCenterClient: Sendable {
    func authorization() async -> NotificationAuthorization
    func requestAuthorization() async
    /// `false` when macOS did not take the notification.
    func send(identifier: String, title: String, body: String, destination: NotificationDestination) async -> Bool
    /// The same with the system's notification sound: a study timer's end (#951).
    func sendWithSound(identifier: String, title: String, body: String, destination: NotificationDestination) async -> Bool
}

extension NotificationCenterClient {
    func sendWithSound(identifier: String, title: String, body: String, destination: NotificationDestination) async -> Bool { false }
}

/// BeepBar's notifications through `UNUserNotificationCenter`.
struct SystemNotificationCenter: NotificationCenterClient {
    func authorization() async -> NotificationAuthorization {
        Self.authorization(from: await UNUserNotificationCenter.current().notificationSettings().authorizationStatus)
    }

    /// `.provisional` counts as allowed: macOS delivers those notifications, quietly. BeepBar never
    /// asks for provisional permission, but a user or MDM profile may have set it.
    static func authorization(from status: UNAuthorizationStatus) -> NotificationAuthorization {
        switch status {
        case .notDetermined: .notDetermined
        case .authorized, .provisional: .allowed
        default: .denied
        }
    }

    func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    /// What a notification carries for its click: read back by `NotificationResponder.route`.
    /// Only the destination's raw value, which older and newer builds both read safely.
    static func userInfo(for destination: NotificationDestination) -> [AnyHashable: Any] {
        [NotificationPolicy.destinationKey: destination.rawValue]
    }

    func send(identifier: String, title: String, body: String, destination: NotificationDestination) async -> Bool {
        await add(identifier: identifier, title: title, body: body, destination: destination, sound: nil)
    }

    func sendWithSound(identifier: String, title: String, body: String, destination: NotificationDestination) async -> Bool {
        await add(identifier: identifier, title: title, body: body, destination: destination, sound: .default)
    }

    private func add(identifier: String, title: String, body: String, destination: NotificationDestination, sound: UNNotificationSound?) async -> Bool {
        let content = UNMutableNotificationContent()
        content.sound = sound
        content.title = title
        content.body = body
        content.userInfo = Self.userInfo(for: destination)
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            return true
        } catch { return false }
    }
}

/// Stands in for the notification center where none may be touched: test controllers that don't
/// pass their own, so no test can reach the real one, and UI previews, which report `.allowed` so
/// Settings doesn't show a misleading "blocked" warning. Never prompts, sends nothing.
struct InertNotificationCenter: NotificationCenterClient {
    var reportedAuthorization: NotificationAuthorization = .denied
    init(authorization: NotificationAuthorization = .denied) { reportedAuthorization = authorization }
    func authorization() async -> NotificationAuthorization { reportedAuthorization }
    func requestAuthorization() async {}
    func send(identifier: String, title: String, body: String, destination: NotificationDestination) async -> Bool { false }
}

/// Sends the notifications the engine queued: the materials results of a sync, "N nuove registrazioni" and the
/// expired Polimi sign-in. Each send checks the "Notifiche" switch
/// (`NotificationPolicy.enabledKey` in `defaults`) and macOS's permission before recording
/// anything as notified: with the switch off nothing reaches the notification center and nothing
/// is recorded, so a conflict still open when notifications come back on is still announced (#64).
/// Clearing a record is different: when a run finds no conflicts, the conflicts record is
/// cleared even while off, so conflicts that come back later are announced as new.
@MainActor final class SyncNotificationCoordinator {
    private static let prefix = "io.github.tvaccari.beepbar.notification.v2"
    private let deduplication: NotificationDeduplicationStore
    private let defaults: UserDefaults
    private let center: NotificationCenterClient

    init(defaults: UserDefaults = .standard, center: NotificationCenterClient = SystemNotificationCenter()) {
        self.defaults = defaults
        self.center = center
        deduplication = NotificationDeduplicationStore(defaults: defaults, prefix: Self.prefix)
    }

    var isEnabled: Bool { NotificationPolicy.isEnabled(storedValue: defaults.object(forKey: NotificationPolicy.enabledKey)) }

    func authorization() async -> NotificationAuthorization {
        await center.authorization()
    }

    func requestAuthorizationIfNeeded() async {
        guard isEnabled else { return }
        let authorization = await center.authorization()
        // Re-checked after the read: the user may have turned the switch off while it was pending,
        // and macOS's prompt must not appear after that.
        guard NotificationPolicy.shouldRequestAuthorization(enabled: isEnabled, authorization: authorization) else { return }
        await center.requestAuthorization()
    }

    /// Shows one notification the engine queued and deduplicated; `false` when it was not shown
    /// (the switch off, macOS refusing, superseded). `isCurrent` is asked after the permission read, with no
    /// suspension before the send. The identifiers are 4.0.x's where it had one.
    func deliver(_ item: EngineNotificationItem, isCurrent: @MainActor () -> Bool = { true }) async -> Bool {
        guard await canSend(), isCurrent(), isEnabled else { return false }
        let identifier = switch item.kind {
        case .conflicts, .authenticationExpired, .serviceUnavailable, .incompatibleResponse, .partialSync: "beepbar-\(item.kind.rawValue)"
        case .newMaterials: "beepbar-new-files-\(item.id)"
        case .excludedUpdates: "beepbar-excluded-updates-\(item.id)"
        case .agentKeptBoth: "beepbar-agent-kept-both-\(item.id)"
        case .newRecordings: Self.recordingsIdentifier
        case .recordingsSignInExpired: Self.recordingsSessionExpiredIdentifier
        }
        return await center.send(identifier: identifier, title: item.title.text, body: item.body.text, destination: item.destination)
    }

    /// The permission a study timer needs (#951). Not behind the "Notifiche" switch, which is about what a sync
    /// finds: the student started this timer and expects its end (C API, "Study timer"; the same on Windows).
    func requestStudyTimerAuthorizationIfNeeded() async {
        guard await center.authorization() == .notDetermined else { return }
        await center.requestAuthorization()
    }

    /// A study timer's end (#951), with its sound, when macOS allows it, whatever the switch says. Not queued
    /// or deduplicated here: the engine raises each end once and the host announces each id once.
    func deliverStudyTimer(_ alert: StudyTimerAlert) async -> Bool {
        guard await center.authorization() == .allowed else { return false }
        return await center.sendWithSound(identifier: "beepbar-study-timer-\(alert.id)", title: alert.title.text, body: alert.body.text, destination: .home)
    }

    /// Identifier of the new-recordings notification. Fixed, so a later post replaces the one
    /// still in Notification Centre instead of stacking "1 nuova registrazione" after every sync:
    /// the Recordings page's dots list every unseen lecture anyway. Never change it: an older
    /// notification would then stack next to the new one.
    static let recordingsIdentifier = "beepbar-new-recordings"

    /// Identifier of the "Polimi sign-in expired" notification: its own, so it neither replaces nor
    /// is replaced by "N nuove registrazioni" (#295, #190: both may be delivered after one sync). When each is queued is
    /// the engine's (`announceExpiry`, `endSynced`); both are sent by `deliver`.
    static let recordingsSessionExpiredIdentifier = "beepbar-recordings-session-expired"

    /// A sign-out: the next account hears about a failure again.
    func clearFailure() {
        for kind in [EngineNotificationKind.authenticationExpired, .serviceUnavailable, .incompatibleResponse, .partialSync] {
            deduplication.resolve(condition: kind.rawValue)
        }
    }

    /// The switch first: when it is off, macOS isn't even asked for its permission status. Checked
    /// again once macOS answers, since the user may have turned it off meanwhile. Every send is
    /// also preceded by a synchronous `isEnabled` check with no suspension in between, because a
    /// run can send twice (conflicts, then new materials) with an await between the two.
    private func canSend() async -> Bool {
        guard isEnabled else { return false }
        let authorization = await center.authorization()
        return NotificationPolicy.canSend(enabled: isEnabled, authorization: authorization)
    }
}

/// BeepBar's `UNUserNotificationCenterDelegate`, set at launch.
/// - A click on a notification opens BeepBar on the page it is about (`NotificationDestination`).
/// - A notification arriving while BeepBar's window is in front is still shown as a banner; without
///   a delegate macOS drops it.
/// The callbacks come from the notification center, off the main actor: they only read the
/// notification's plain values and hop to the main actor with `Task { @MainActor in … }`, never
/// touching main-actor state synchronously (AGENTS.md hard rule, issue #30).
final class NotificationResponder: NSObject, UNUserNotificationCenterDelegate, Sendable {
    private let open: @MainActor @Sendable (NotificationDestination) -> Void

    init(open: @escaping @MainActor @Sendable (NotificationDestination) -> Void) {
        self.open = open
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // macOS drops the sound of a notification arriving in front unless asked for (#951).
        completionHandler(notification.request.content.sound == nil ? [.banner, .list] : [.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let isDefaultAction = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        let userInfo = response.notification.request.content.userInfo
        completionHandler()
        route(isDefaultAction: isDefaultAction, userInfo: userInfo)
    }

    /// The click path without `UNNotificationResponse` (which tests can't build): reads the
    /// destination from the notification's plain values and opens it inside the main-actor hop.
    /// A destination this build doesn't know (sent by a newer build, clicked after a rollback)
    /// opens Courses (`NotificationPolicy.destination`); a dismissal opens nothing.
    func route(isDefaultAction: Bool, userInfo: [AnyHashable: Any]) {
        guard let destination = NotificationPolicy.destination(isDefaultAction: isDefaultAction, userInfo: userInfo) else { return }
        let open = open
        Task { @MainActor in open(destination) }
    }
}
