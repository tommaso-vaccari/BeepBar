import AppKit

/// The system's notifications for the study timer (#951). They arrive right after a wake, where the app
/// crashed in an executor check under an AppKit callback (#30, #241, #793): every block is built in a
/// `nonisolated` factory and only hops with `Task { @MainActor in … }`.
@MainActor final class StudyTimerSystemEvents {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    func observe(_ model: StudyTimerModel) {
        guard tokens.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed: NotificationCenter = DistributedNotificationCenter.default()
        let sources: [(NotificationCenter, Notification.Name, StudyTimerSystemEvent)] = [
            (workspace, NSWorkspace.didWakeNotification, .woke),
            (workspace, NSWorkspace.screensDidSleepNotification, .screensSlept),
            (workspace, NSWorkspace.screensDidWakeNotification, .screensWoke),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, .sessionResigned),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, .sessionBecameActive),
            (NotificationCenter.default, .NSSystemClockDidChange, .clockChanged),
            // The lock screen has no public notification; these names are the system's long-standing ones.
            (distributed, Notification.Name("com.apple.screenIsLocked"), .locked),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), .unlocked),
        ]
        for (center, name, event) in sources {
            tokens.append((center, center.addObserver(forName: name, object: nil, queue: nil, using: Self.makeObserver(model, event))))
        }
    }

    nonisolated static func makeObserver(_ model: StudyTimerModel, _ event: StudyTimerSystemEvent) -> @Sendable (Notification) -> Void {
        { [weak model] _ in Task { @MainActor in model?.handle(event) } }
    }
}
