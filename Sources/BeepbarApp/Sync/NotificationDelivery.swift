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
                var shown = item.id == self.shownNotificationID
                if !shown {
                    // Superseded during the permission read (4.0.x `isCurrent`): the engine withdrew it, or
                    // the account or folder shown here is not the one it was queued under.
                    let engineHost = app.engineHost
                    let epoch = engineHost.engine.snapshot().account.accountEpoch
                    let (root, folder, site, credential) = (app.rootID, app.rootURL, app.selectedSite, app.hasStoredCredential)
                    shown = await app.notificationCoordinator.deliver(item) { [weak app] in
                        guard let app else { return false }
                        let now = engineHost.engine.snapshot()
                        return now.account.accountEpoch == epoch && now.notifications.items.contains { $0.id == item.id }
                            && app.rootID == root && app.rootURL == folder && app.selectedSite == site
                            && app.hasStoredCredential == credential
                    }
                }
                self.shownNotificationID = shown ? item.id : nil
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
