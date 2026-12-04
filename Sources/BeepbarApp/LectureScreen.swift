import SwiftUI
import BeepbarCore

/// Slice 3d (issue #337 skeleton): a lecture's page and the player. Not routed in wave 2: a
/// lecture still opens in today's player window from the lessons list, and the «Lezione» menu
/// drives that window (`ShellCommandCenter.perform`, `RecordingsController.performPlayerShortcut`).
/// 3d adds the route and replaces this placeholder.
struct LectureScreen: View {
    var body: some View {
        ContentUnavailableView(tr("Apri una lezione dall'elenco delle lezioni", "Open a lesson from the lessons list"), systemImage: "play.rectangle")
    }
}
