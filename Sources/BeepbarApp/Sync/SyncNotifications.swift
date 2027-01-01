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
    /// The identifiers of BeepBar's notifications macOS holds, pending and delivered.
    func identifiers() async -> [String]
    /// Takes these back, pending or delivered. One macOS doesn't hold is ignored.
    func withdraw(identifiers: [String]) async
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

    /// Asked at every launch, also by a bare binary (the UI harness), where `current()` asserts.
    private static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    func identifiers() async -> [String] {
        guard Self.isAvailable else { return [] }
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier)
        return await pending + center.deliveredNotifications().map(\.request.identifier)
    }

    func withdraw(identifiers: [String]) async {
        guard Self.isAvailable, !identifiers.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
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
    func identifiers() async -> [String] { [] }
    func withdraw(identifiers: [String]) async {}
}

/// How BeepBar names its notifications (#1046): `<name>@<scope>` for one about an account, where the scope
/// is the random id `NotificationOwnership` gave that account's alerts. Nothing in it names the person, the
/// university or a file. Versions before #1046 sent the bare name, which proves no owner.
enum NotificationIdentifier {
    private static let studyTimerPrefix = "beepbar-study-timer-"

    /// 4.0.x's identifier where it had one. Never change a name: an alert still in Notification Centre
    /// would then stack next to the new one.
    static func name(of item: EngineNotificationItem) -> String {
        switch item.kind {
        case .newMaterials, .excludedUpdates, .agentKeptBoth: "\(name(of: item.kind))-\(item.id)"
        default: name(of: item.kind)
        }
    }

    private static func name(of kind: EngineNotificationKind) -> String {
        switch kind {
        case .conflicts, .authenticationExpired, .serviceUnavailable, .incompatibleResponse, .partialSync: "beepbar-\(kind.rawValue)"
        case .newMaterials: "beepbar-new-files"
        case .excludedUpdates: "beepbar-excluded-updates"
        case .agentKeptBoth: "beepbar-agent-kept-both"
        // Fixed, so a later post replaces the one still in Notification Centre instead of stacking
        // "1 nuova registrazione" after every sync: the Recordings page's dots list every unseen lecture anyway.
        case .newRecordings: "beepbar-new-recordings"
        // Its own, so it neither replaces nor is replaced by "N nuove registrazioni" (#295, #190: both may be
        // delivered after one sync). When each is queued is the engine's (`announceExpiry`, `endSynced`).
        case .recordingsSignInExpired: "beepbar-recordings-session-expired"
        }
    }

    static func scoped(_ name: String, _ scope: UUID) -> String { "\(name)@\(scope.uuidString)" }

    static func scope(of identifier: String) -> UUID? {
        guard let separator = identifier.lastIndex(of: "@") else { return nil }
        return UUID(uuidString: String(identifier[identifier.index(after: separator)...]))
    }

    static func studyTimer(_ id: Int64) -> String { studyTimerPrefix + String(id) }
    static func isStudyTimer(_ identifier: String) -> Bool { identifier.hasPrefix(studyTimerPrefix) }

    /// An account's alert sent by a version before #1046. By name, so anything unknown is left alone.
    static func isUnscopedAccountAlert(_ identifier: String) -> Bool {
        EngineNotificationKind.allCases.contains { kind in
            let name = name(of: kind)
            return switch kind {
            case .newMaterials, .excludedUpdates, .agentKeptBoth: identifier.hasPrefix(name + "-") && Int64(identifier.dropFirst(name.count + 1)) != nil
            default: identifier == name
            }
        }
    }
}

/// Whose alerts are the current ones (#1046). Each stay of an account gets a random scope that its
/// notifications carry; a sign-out, another account or another university ends it. Random and not a hash of
/// the account: a user id is small enough to guess from one, and A's alerts must stay dead after A, B, A.
///
/// The scope is stored with the account it was given to (the ids the engine already keeps in
/// `verifiedIdentity`, no credential), so a click that starts BeepBar can still be checked, and removed at sign-out.
@MainActor final class NotificationOwnership {
    static let key = "io.github.tvaccari.beepbar.notification-scope.v1"

    private struct Record: Codable, Equatable {
        var scope: UUID
        var siteID: String
        /// `nil` until Moodle has named the account.
        var userID: Int?
    }

    private enum Holder {
        /// The launch has not learnt whose token is stored.
        case unknown
        case signedOut
        case account(Record, epoch: UInt64)
    }

    enum Change: Equatable {
        /// Alerts of other scopes may still be shown.
        case otherScopesEnded
        /// So may those without a scope: whoever they were for is gone.
        case previousAccountGone
    }

    private let defaults: UserDefaults
    private var holder = Holder.unknown
    /// Called in the turn that finds out, before the new scope is used.
    var onChange: ((Change) -> Void)?

    init(defaults: UserDefaults) { self.defaults = defaults }

    /// The scope of the last account `update` saw; `nil` when nobody is known to be signed in.
    var scope: UUID? {
        if case .account(let record, _) = holder { record.scope } else { nil }
    }

    /// Takes in what the engine says now and returns the current scope. Asked at every use and not only
    /// when the host hears of a change: the engine changes account first.
    func update(_ account: AccountSnapshot, siteID: String) -> UUID? {
        // Neither gone nor known: nothing is withdrawn and nothing counts as proven.
        guard !account.credentialUnreadable else { return nil }
        guard account.state != .notConnected else {
            if case .signedOut = holder { return nil }
            holder = .signedOut
            if defaults.object(forKey: Self.key) != nil { defaults.removeObject(forKey: Self.key) }
            onChange?(.previousAccountGone)
            return nil
        }
        let userID = account.userID ?? account.validatedUserID ?? account.recordedUserID
        let fresh = Record(scope: UUID(), siteID: siteID, userID: userID)
        switch holder {
        case .account(var record, let epoch):
            if record.siteID == siteID {
                // One epoch is one credential: Moodle may only add who it belongs to.
                if epoch == account.accountEpoch, record.userID == nil || userID == nil || record.userID == userID {
                    if record.userID == nil, userID != nil {
                        record.userID = userID
                        hold(record, epoch: epoch)
                    }
                    return record.scope
                }
                // The same person signed in again over an expired sign-in: their alerts stay. One epoch further
                // only, as a sign-out and a sign-in can both pass between two looks.
                if epoch + 1 == account.accountEpoch, let userID, record.userID == userID {
                    holder = .account(record, epoch: account.accountEpoch)
                    return record.scope
                }
            }
            hold(fresh, epoch: account.accountEpoch)
            onChange?(.previousAccountGone)
        case .signedOut:
            hold(fresh, epoch: account.accountEpoch)
        case .unknown:
            let stored = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
            if let stored, let userID, stored.siteID == siteID, stored.userID == userID {
                holder = .account(stored, epoch: account.accountEpoch)
                // A quit can come between an account's end and the withdrawal of its alerts.
                onChange?(.otherScopesEnded)
                return stored.scope
            }
            hold(fresh, epoch: account.accountEpoch)
            // Nothing stored is the first launch of a version with scopes: the alerts without one are
            // probably this account's, so they stay, though a click on them opens nothing.
            onChange?(stored == nil ? .otherScopesEnded : .previousAccountGone)
        }
        return fresh.scope
    }

    private func hold(_ record: Record, epoch: UInt64) {
        holder = .account(record, epoch: epoch)
        if let data = try? JSONEncoder().encode(record) { defaults.set(data, forKey: Self.key) }
    }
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
    let ownership: NotificationOwnership
    /// The last withdrawal asked for; each waits for the one before.
    private(set) var withdrawal: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, center: NotificationCenterClient = SystemNotificationCenter()) {
        self.defaults = defaults
        self.center = center
        deduplication = NotificationDeduplicationStore(defaults: defaults, prefix: Self.prefix)
        ownership = NotificationOwnership(defaults: defaults)
        ownership.onChange = { [weak self] in self?.withdrawOthers(includingUnscoped: $0 == .previousAccountGone) }
    }

    /// Takes back the alerts of every account but the current one. The switch does not matter: these were
    /// sent while it was on. What to keep is decided once macOS has answered, by the scope of that moment,
    /// so an alert the next account got meanwhile stays.
    private func withdrawOthers(includingUnscoped: Bool) {
        withdrawal = Task { [center, ownership, previous = withdrawal] in
            await previous?.value
            let held = await center.identifiers()
            let current = ownership.scope
            let others = held.filter { identifier in
                if let scope = NotificationIdentifier.scope(of: identifier) { return scope != current }
                return includingUnscoped && NotificationIdentifier.isUnscopedAccountAlert(identifier)
            }
            if !others.isEmpty { await center.withdraw(identifiers: others) }
        }
    }

    /// Takes back one alert that reached macOS after its account was gone.
    func withdraw(_ item: EngineNotificationItem, scope: UUID) async {
        await center.withdraw(identifiers: [NotificationIdentifier.scoped(NotificationIdentifier.name(of: item), scope)])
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
    /// suspension before the send. `scope` is the one of the account it is about.
    func deliver(_ item: EngineNotificationItem, scope: UUID, isCurrent: @MainActor () -> Bool = { true }) async -> Bool {
        guard await canSend(), isCurrent(), isEnabled else { return false }
        let name = NotificationIdentifier.name(of: item)
        guard await center.send(identifier: NotificationIdentifier.scoped(name, scope), title: item.title.text, body: item.body.text, destination: item.destination) else { return false }
        // The one a version before #1046 left under this name: replaced, as it was when the names were equal.
        await center.withdraw(identifiers: [name])
        return true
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
        return await center.sendWithSound(identifier: NotificationIdentifier.studyTimer(alert.id), title: alert.title.text, body: alert.body.text, destination: .home)
    }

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
/// - A click on a notification opens BeepBar on the page it is about (`NotificationDestination`), unless it
///   belongs to an account that is no longer the current one (#1046).
/// - A notification arriving while BeepBar's window is in front is still shown as a banner; without
///   a delegate macOS drops it.
/// The callbacks come from the notification center, off the main actor: they only read the
/// notification's plain values and hop to the main actor with `Task { @MainActor in … }`, never
/// touching main-actor state synchronously (AGENTS.md hard rule, issue #30).
final class NotificationResponder: NSObject, UNUserNotificationCenterDelegate, Sendable {
    /// Whether the notification of this identifier may still open something (`NotificationDelivery.accepts`).
    private let accepts: @MainActor @Sendable (String) -> Bool
    private let open: @MainActor @Sendable (NotificationDestination) -> Void

    init(accepts: @escaping @MainActor @Sendable (String) -> Bool, open: @escaping @MainActor @Sendable (NotificationDestination) -> Void) {
        self.accepts = accepts
        self.open = open
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // macOS drops the sound of a notification arriving in front unless asked for (#951).
        completionHandler(notification.request.content.sound == nil ? [.banner, .list] : [.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let request = response.notification.request
        respond(isDefaultAction: response.actionIdentifier == UNNotificationDefaultActionIdentifier, identifier: request.identifier,
                userInfo: request.content.userInfo, completionHandler: completionHandler)
    }

    /// The click path without `UNNotificationResponse` (which tests can't build). macOS gets its one answer
    /// before anything is looked at, whatever the click opens.
    func respond(isDefaultAction: Bool, identifier: String, userInfo: [AnyHashable: Any], completionHandler: () -> Void) {
        completionHandler()
        route(isDefaultAction: isDefaultAction, identifier: identifier, userInfo: userInfo)
    }

    /// Reads the destination from the notification's plain values and opens it inside the main-actor hop.
    /// A destination this build doesn't know (sent by a newer build, clicked after a rollback)
    /// opens Courses (`NotificationPolicy.destination`); a dismissal opens nothing. Whose it is, is asked
    /// after the hop, with no suspension before the page opens: the account can change until then.
    private func route(isDefaultAction: Bool, identifier: String, userInfo: [AnyHashable: Any]) {
        guard let destination = NotificationPolicy.destination(isDefaultAction: isDefaultAction, userInfo: userInfo) else { return }
        Task { @MainActor [accepts, open] in
            guard accepts(identifier) else { return }
            open(destination)
        }
    }
}
