#if DEBUG
import BeepbarCore
import BeepbarEngine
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

    /// The «Aggiungi» sheet with the board's values, drawn by the shell like the live one (`BeepbarShellView`
    /// `overlaySheet`): a system `.sheet` from the page sat mid-window instead of 60 pt from the top.
    static func addSheet(_ sample: WatchlistSample) -> AddWebexSheet {
        AddWebexSheet(courses: addCourses,
                      initialLink: sample.opensAddSheet ? "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/4f2c" : "",
                      initialCourse: sample.opensAddSheet ? 101 : nil) { _, _, _ in .success(()) }
    }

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
            model: model, addLesson: { ConfigurationWindowController.shared.router.addingWebexLesson = true },
            // As the live page: a tick marks the lesson done and takes it off the list (the linked
            // one stays, ticked, as an unassigned linked lesson does); Undo puts both back.
            actions: WatchlistActions(toggleDone: { id, value in if value { done.insert(id) } else { done.remove(id) }; return true },
                                      canTakeOff: { !$0.hasPrefix("link:") },
                                      complete: { id, takeOff, onSave in
                                          done.insert(id)
                                          if takeOff { removed.insert(id) }
                                          onSave(true, takeOff)
                                          return true
                                      },
                                      captureDoneUndo: { id in { wasRemoved in if wasRemoved { removed.remove(id) }; done.remove(id); return true } },
                                      remove: { removed.insert($0) }),
            sort: sort, setSort: { sort = $0 }, toggleGroup: { WatchlistCollapse.toggle($0, in: &collapsed, query: query) })
            .padding(.horizontal, ComponentMetrics.contentGap).padding(.bottom, ComponentMetrics.contentGap)
            .navigationSubtitle(model.subtitle)
            // Harness only: `--auto-done=<id,id>` ticks lessons 1.5 s after opening, `--auto-undo` unticks them 4 s later
            // (for screenshots of the strike-and-close and of Undo without driving the UI).
            .task {
                guard let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--auto-done=") }) else { return }
                let ids = arg.dropFirst("--auto-done=".count).split(separator: ",").map(String.init)
                try? await Task.sleep(for: .seconds(1.5))
                // Through the pane's own checkbox path (`WatchlistHarness`), so the capture shows what a click does.
                for id in ids { WatchlistHarness.tick(id) }
                guard CommandLine.arguments.contains("--auto-undo") else { return }
                let wait = CommandLine.arguments.first(where: { $0.hasPrefix("--undo-after=") }).flatMap { Double($0.dropFirst(13)) } ?? 4
                try? await Task.sleep(for: .seconds(wait))
                WatchlistHarness.undo()
            }
    }
}

/// Debug-only remote for the Watchlist pane, so the harness drives the same code a click does
/// (the checkbox's `markDone`, the banner's Undo) without synthesizing mouse events, and logs what
/// the pane draws. Used by the sample's `--auto-done` and by the real-path
/// `--ui-preview --watchlist-preview --watchlist-e2e` script (`WatchlistE2EScript`).
@MainActor enum WatchlistHarness {
    static let tickNotification = Notification.Name("BeepbarWatchlistHarnessTick")
    static let undoNotification = Notification.Name("BeepbarWatchlistHarnessUndo")
    /// `--watchlist-trace`: every model and every change of the rows drawn goes to stderr.
    static let traces = CommandLine.arguments.contains("--watchlist-trace") || CommandLine.arguments.contains { $0.hasPrefix("--watchlist-e2e") }

    /// Clicks the checkbox of the row `id` (as drawn), as the student would.
    static func tick(_ id: String) { NotificationCenter.default.post(name: tickNotification, object: id) }
    /// Presses the Undo banner's button.
    static func undo() { NotificationCenter.default.post(name: undoNotification, object: nil) }

    static func log(_ line: String) {
        guard traces else { return }
        FileHandle.standardError.write(Data("watchlist-trace \(line)\n".utf8))
    }
}

/// The Watchlist's real data path end to end, in the isolated `--ui-preview --watchlist-preview`
/// demo (its own defaults suite and a temporary session/progress folder; the fixture browser
/// makes no request). `--watchlist-e2e=seed` drives, from a fresh demo: bookmark a lesson that is
/// already done, bookmark a lesson of a course no sidebar entry has, tick a row (it must leave),
/// Undo (it must come back), tick it again and leave it. `--watchlist-e2e=check`, on the next
/// launch, only reports. Every step logs the controller's side (`watchlist-trace step=…`) and the
/// pane logs what it draws (`WatchlistHarness`), so the run is read from stderr.
@MainActor enum WatchlistE2EScript {
    static func start(_ controller: RecordingsController, courses: [RemoteCourseSummary], visible: Set<Int64>) {
        guard let phase = CommandLine.arguments.first(where: { $0.hasPrefix("--watchlist-e2e=") })?.dropFirst("--watchlist-e2e=".count) else { return }
        guard let course = courses.first(where: { RecmanCourseKey(course: $0)?.courseCode == WatchlistPreviewBrowser.showcaseCourseCode }),
              let key = RecmanCourseKey(course: course) else { return WatchlistHarness.log("step=abort no showcase course") }
        let lessons = WatchlistPreviewBrowser.showcaseLessons(for: key)
        let name = RecordingsPresentation.courseName(course)
        func report(_ step: String) {
            let ids = controller.study.bookmarks.map { $0.id + (controller.watchProgress.entry(for: $0.recording).isCompleted ? "[done]" : "") }
            WatchlistHarness.log("step=\(step) sidebarCount=\(controller.watchlistCount(visibleCourseIDs: visible)) bookmarks=\(ids.sorted())")
        }
        func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        Task { @MainActor in
            await pause(2)
            // The demo opens on its stored destination; the script looks at the Watchlist page.
            ConfigurationWindowController.shared.router.go(.watchlist)
            await pause(4)
            report("loaded")
            guard phase == "seed" else { return }
            // Lesson 2 is watched (the demo's progress) and not bookmarked: bookmarking it must list it.
            controller.toggleWatchlist(lessons[2], courseName: name)
            // A lesson of a course no longer in the sidebar, whose listing the page has never loaded.
            let orphan = RecmanRecording(id: "orphan-1", courseCode: "099999", academicYear: 2025, title: "Lesson of a course no longer synced",
                                         recordedAt: Date(timeIntervalSince1970: 1_790_000_000), kind: "Lezione", duration: "45 min", size: nil,
                                         previewURL: URL(string: "https://example.invalid/orphan-1")!)
            controller.toggleWatchlist(orphan, courseName: "Old course")
            await pause(3); report("bookmarked-done-and-orphan")
            let first = RecordingsStudyState.identity(lessons[0])
            WatchlistHarness.tick(first); await pause(3); report("ticked-\(first)")
            WatchlistHarness.undo(); await pause(3); report("undone")
            WatchlistHarness.tick(first); await pause(3); report("ticked-again")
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
