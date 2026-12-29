import SwiftUI
import BeepbarCore

/// The one-time notice that AI agents exist, for people who saw the Tour before it said so (#985).
/// Its rule is `AgentsNotice.shouldShow`; it never turns agents on.
struct AgentsNoticeBanner: View {
    let authentication: WeBeepAuthenticationController
    let open: (ShellRoute) -> Void
    @ObservedObject private var tour = TourController.shared
    /// Bumped to draw again after a change to the handled flag. `@AppStorage` does not: its key has
    /// dots, which UserDefaults' key-value observing reads as a path.
    @State private var changes = 0

    private var isDue: Bool {
        _ = changes
        // The engine is asked last: once handled or before the Tour, there is nothing to read.
        guard AgentsNotice.shouldShow(tourSeen: TourFlag.hasSeen(), agentsAllowed: false,
                                      tourRanThisLaunch: tour.ranThisLaunch,
                                      handled: UserDefaults.standard.bool(forKey: AgentsNotice.key)) else { return false }
        return !authentication.engineHost.engine.snapshot().settings.agentAccess
    }

    var body: some View {
        if isDue {
            RecordingsBanner(text: tr("Novità: un assistente AI può aiutarti con i materiali dei corsi.",
                                      "New: an AI assistant can help you with your course material."),
                             systemImage: "sparkles", tint: .secondary) {
                ComponentButton(title: tr("Scopri come", "See how")) {
                    handle()
                    open(.settings(.terminal))
                }
                IconButton(systemImage: "xmark", label: tr("Chiudi", "Close")) { handle() }
            }
            // The Settings switch also handles it. Delivered on the main thread: the notification
            // is posted on whichever thread wrote, and the view's closure must not run there (#793).
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
                changes += 1
            }
        }
    }

    private func handle() {
        AgentsNotice.markHandled()
        changes += 1
    }
}
