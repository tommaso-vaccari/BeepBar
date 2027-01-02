import BeepbarCore
import BeepbarEngine
import Foundation

/// What NotificationDelivery reads of the app.
@MainActor protocol NotificationDeliveryHost: AnyObject {
    var isTerminating: Bool { get }
    var engineHost: EngineHost { get }
    var notificationCoordinator: SyncNotificationCoordinator { get }
    var rootID: UUID? { get }
    var rootURL: URL? { get }
    var selectedSite: MoodleSite { get }
    var hasStoredCredential: Bool { get }
}

/// Delivers the notifications the engine queued, to macOS, and tells the engine what was shown.
@MainActor final class NotificationDelivery {
    private unowned let host: any NotificationDeliveryHost
    /// The delivery under way: one at a time.
    private(set) var task: Task<Void, Never>?
    /// A notification shown whose acknowledgement the engine has not taken yet.
    private var shownNotificationID: Int64?

    init(host: any NotificationDeliveryHost) {
        self.host = host
    }

    /// The account may have changed: the alerts of one that is gone are withdrawn (#1046). Also once at
    /// launch, for what the last one left. It does not ask for a delivery: when a token becomes readable, this
    /// comes before Moodle has said whose it is and before the app shows an account, so an item that waited
    /// would be taken for superseded and lost. `showStoredCredential` asks, after both.
    func accountChanged() { _ = currentScope() }

    /// Whether a click on this notification may open its page: the current account's, or a study timer's,
    /// which belongs to nobody. Anything else opens nothing, also an alert of a version before #1046, which
    /// does not say whose it is.
    func accepts(identifier: String) -> Bool {
        if NotificationIdentifier.isStudyTimer(identifier) { return true }
        guard let scope = NotificationIdentifier.scope(of: identifier) else { return false }
        return scope == currentScope()
    }

    private func currentScope() -> UUID? {
        let now = host.engineHost.engine.snapshot()
        return host.notificationCoordinator.ownership.update(now.account, siteID: MoodleSite.site(id: now.settings.moodleSite).id)
    }

    /// Shows what the engine queued, one at a time and in order: a shown item is acknowledged, one that
    /// could not be shown is discarded (4.0.x dropped it), so nothing old appears later.
    func deliver() {
        guard task == nil else { return }
        task = Task { [weak self] in
            defer { self?.task = nil }
            var refused: Int64?
            while let self, !self.host.isTerminating, let item = self.host.engineHost.engine.snapshot().notifications.items.first {
                // The controller owns this object: it stays alive across the awaits of one item.
                let app = self.host
                defer { withExtendedLifetime(app) {} }
                // No account to send it for (its token cannot be read yet): it stays queued for when there is one.
                guard let scope = self.currentScope() else { return }
                let engineHost = app.engineHost
                let epoch = engineHost.engine.snapshot().account.accountEpoch
                var shown = item.id == self.shownNotificationID
                if !shown {
                    // Superseded during the permission read (4.0.x `isCurrent`): the engine withdrew it, or
                    // the account or folder shown here is not the one it was queued under.
                    let (root, folder, site, credential) = (app.rootID, app.rootURL, app.selectedSite, app.hasStoredCredential)
                    shown = await app.notificationCoordinator.deliver(item, scope: scope) { [weak app] in
                        guard let app else { return false }
                        let now = engineHost.engine.snapshot()
                        return now.account.accountEpoch == epoch && now.notifications.items.contains { $0.id == item.id }
                            && app.rootID == root && app.rootURL == folder && app.selectedSite == site
                            && app.hasStoredCredential == credential
                    }
                    // The account went while macOS was taking it: the withdrawal may have looked before it was there (#1046).
                    if shown, self.currentScope() != scope {
                        await app.notificationCoordinator.withdraw(item, scope: scope)
                        shown = false
                    }
                }
                self.shownNotificationID = shown ? item.id : nil
                // Neither taken nor refused for the account that is here now, whose queue this answer is not about:
                // the engine dropped the item with the old one.
                guard engineHost.engine.snapshot().account.accountEpoch == epoch else { continue }
                let command: EngineCommand = shown ? .acknowledgeNotifications(upToID: item.id) : .discardNotification(id: item.id)
                guard app.engineHost.submit(command) == .ok else { return }
                await app.engineHost.settle()
                let engine = app.engineHost.engine.snapshot()
                guard engine.notifications.items.contains(where: { $0.id == item.id }) else { continue }
                // A run is active: the next run end asks again, without showing this one twice.
                if engine.sync.isActive { return }
                // Asked once more in case a run has just ended. An excluded update that still cannot be
                // recorded leaves the queue, so it does not hold back the others; a later session reports it.
                if refused == item.id {
                    guard app.engineHost.submit(.discardNotification(id: item.id)) == .ok else { return }
                    await app.engineHost.settle()
                }
                refused = item.id
            }
        }
    }
}
