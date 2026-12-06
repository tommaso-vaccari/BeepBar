#if DEBUG
import BeepbarCore
import SwiftUI

/// The prototype's Watchlist data (`wlGroups` in `docs/new-ui/design/Prototipo.dc.html`) for the
/// screenshot harness and the Xcode previews, debug builds only. The harness controller has no
/// Polimi session and no saved lessons, so the page takes this instead of the controllers
/// (`WatchlistScreen`); `WatchlistSample.active` is set only by `--shell-preview`, so the real app
/// never has one. Nothing is written anywhere: adding a lesson only reports success.
@MainActor final class WatchlistSample {
    static var active: WatchlistSample?

    /// Opens the «Aggiungi» sheet over the page once it shows, for the AppSheetAdd board.
    let opensAddSheet: Bool

    init(opensAddSheet: Bool) { self.opensAddSheet = opensAddSheet }

    static func start(addSheet: Bool) { active = WatchlistSample(opensAddSheet: addSheet) }

    /// The courses the sheet's «Corso» popup offers: the board's NAML is selected.
    static var addCourses: [AddWebexCourse] {
        ShellPreview.courses.prefix(4).map { AddWebexCourse(id: $0.id, label: $0.displayName, abbreviation: CourseAbbreviation.make($0.displayName)) }
    }

    /// Palette indices as on the boards: NAML violet 1, AMSC blue 0, PC lagoon 8, NMPDE magenta 2.
    private static let courses: [(id: Int64, abbreviation: String, name: String, hue: Int)] = [
        (101, "NAML", "Numerical Analysis for Machine Learning", 1), (102, "AMSC", "Advanced Methods for Scientific Computing", 0),
        (103, "PC", "Parallel Computing", 8), (104, "NMPDE", "Numerical Methods for Partial Differential Equations", 2),
    ]

    /// The board's five lessons: two in progress, two waiting, one added from a link. Minutes and
    /// progress are the prototype's (`base + n·37 % 9 − 4`, and the partial marks of its `Spec`s).
    static func lessons() -> [WatchlistLesson] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome") ?? .current
        func day(_ month: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 18))! }
        func lesson(_ course: Int, _ number: Int, _ title: String, _ date: Date, minutes: Int, fraction: Double = 0) -> WatchlistLesson {
            let c = courses[course]
            return WatchlistLesson(
                id: "\(c.id):\(number)", title: "Lezione \(number) · \(title)", courseAbbreviation: c.abbreviation, courseName: c.name, hueIndex: c.hue,
                courseRank: course, date: date, addedAt: nil, minutes: minutes, fraction: fraction, isDone: false, isNew: false,
                isLinked: false, known: true, canEdit: true, unavailable: false)
        }
        let naml = courses[0]
        return [
            lesson(0, 15, "Gradient descent and momentum", day(10, 29), minutes: 96, fraction: 0.62),
            lesson(1, 17, "MPI collective operations", day(11, 18), minutes: 110, fraction: 0.38),
            lesson(2, 21, "CUDA streams", day(11, 24), minutes: 91),
            lesson(3, 8, "Mesh generation", day(11, 2), minutes: 105),
            WatchlistLesson(id: "link:1", title: "Seminario: Scientific Machine Learning", courseAbbreviation: naml.abbreviation, courseName: naml.name,
                            hueIndex: naml.hue, courseRank: 0, date: day(11, 28), addedAt: day(11, 28), minutes: 72, fraction: 0, isDone: false,
                            isNew: false, isLinked: true, known: true, canEdit: true, unavailable: false),
        ]
    }
}

/// The page on the sample: the shell's search field filters it, a tick is kept in memory.
struct WatchlistSampleScreen: View {
    let sample: WatchlistSample
    @ShellSearchQuery private var query
    @State private var done: Set<String> = []
    @State private var removed: Set<String> = []
    @State private var addingLesson = false
    @State private var collapsed: Set<String> = []
    /// The board lists each course's lessons oldest first; the live page's default is newest first
    /// (today's Date column), so only the sample asks for this order.
    @State private var sort = WatchlistSort.oldestFirst

    var body: some View {
        let lessons = WatchlistSample.lessons().filter { !removed.contains($0.id) }.map { lesson -> WatchlistLesson in
            guard done.contains(lesson.id) else { return lesson }
            return WatchlistLesson(id: lesson.id, title: lesson.title, courseAbbreviation: lesson.courseAbbreviation, courseName: lesson.courseName,
                                   hueIndex: lesson.hueIndex, courseRank: lesson.courseRank, date: lesson.date, addedAt: lesson.addedAt, minutes: lesson.minutes,
                                   fraction: 1, isDone: true, isNew: lesson.isNew, isLinked: lesson.isLinked, known: true, canEdit: true, unavailable: false)
        }
        let model = WatchlistModel.make(lessons: lessons, query: query, sort: sort, collapsed: collapsed)
        WatchlistPane(
            model: model, addLesson: { addingLesson = true },
            actions: WatchlistActions(toggleDone: { id, value in if value { done.insert(id) } else { done.remove(id) } },
                                      remove: { removed.insert($0) }),
            sort: sort, setSort: { sort = $0 }, toggleGroup: { WatchlistCollapse.toggle($0, in: &collapsed, query: query) })
            .padding(.horizontal, ComponentMetrics.contentGap).padding(.bottom, ComponentMetrics.contentGap)
            .navigationSubtitle(model.subtitle)
            .sheet(isPresented: $addingLesson) {
                AddWebexSheet(courses: WatchlistSample.addCourses,
                              initialLink: sample.opensAddSheet ? "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/4f2c" : "",
                              initialCourse: sample.opensAddSheet ? 101 : nil) { _, _, _ in .success(()) }
            }
            .task { if sample.opensAddSheet { addingLesson = true } }
            // Harness only: `--auto-done=<id,id>` ticks lessons 1.5 s after opening, `--auto-undo` unticks them 4 s later
            // (for screenshots of the strike-and-close and of Undo without driving the UI).
            .task {
                guard let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--auto-done=") }) else { return }
                let ids = arg.dropFirst("--auto-done=".count).split(separator: ",").map(String.init)
                try? await Task.sleep(for: .seconds(1.5))
                for id in ids { done.insert(id) }
                guard CommandLine.arguments.contains("--auto-undo") else { return }
                let wait = CommandLine.arguments.first(where: { $0.hasPrefix("--undo-after=") }).flatMap { Double($0.dropFirst(13)) } ?? 4
                try? await Task.sleep(for: .seconds(wait))
                for id in ids { done.remove(id) }
            }
    }
}

#Preview("AppWatchlist") {
    WatchlistPane(model: WatchlistModel.make(lessons: WatchlistSample.lessons(), query: "", sort: .oldestFirst), actions: WatchlistActions())
        .frame(width: 1100, height: 700).padding(12)
}

#Preview("AppWatchlistDark") {
    WatchlistPane(model: WatchlistModel.make(lessons: WatchlistSample.lessons(), query: "", sort: .oldestFirst), actions: WatchlistActions())
        .frame(width: 1100, height: 700).padding(12).preferredColorScheme(.dark)
}
#endif
