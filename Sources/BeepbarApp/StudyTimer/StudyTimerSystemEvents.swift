import AppKit

/// The system's notifications for the study timer (#951). They arrive right after a wake, where the app
/// crashed in an executor check under an AppKit callback (#30, #241, #793): every block is built in a
/// `nonisolated` factory and only hops with `Task { @MainActor in … }`.
///
/// The lock screen is not followed: its distributed notifications are undocumented and held back from an
/// inactive app, so an unlock could be missed and leave the menu bar time frozen (#951 review). Behind a lock
/// screen the time counts until the display sleeps.
@MainActor final class StudyTimerSystemEvents {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    func observe(_ model: StudyTimerModel) {
        guard tokens.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let sources: [(NotificationCenter, Notification.Name, StudyTimerSystemEvent)] = [
            (workspace, NSWorkspace.didWakeNotification, .woke),
            (workspace, NSWorkspace.screensDidSleepNotification, .screensSlept),
            (workspace, NSWorkspace.screensDidWakeNotification, .screensWoke),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, .sessionResigned),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, .sessionBecameActive),
            (NotificationCenter.default, .NSSystemClockDidChange, .clockChanged),
        ]
        for (center, name, event) in sources {
            tokens.append((center, center.addObserver(forName: name, object: nil, queue: nil, using: Self.makeObserver(model, event))))
        }
    }

    nonisolated static func makeObserver(_ model: StudyTimerModel, _ event: StudyTimerSystemEvent) -> @Sendable (Notification) -> Void {
        { [weak model] _ in Task { @MainActor in model?.handle(event) } }
    }
}
