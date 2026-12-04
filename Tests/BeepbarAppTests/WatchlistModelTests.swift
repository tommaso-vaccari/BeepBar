import BeepbarCore
import Foundation
import Testing
@testable import BeepbarApp

/// The Watchlist page and its «Aggiungi» sheet (issue #342, slice 3e), as plain values. Italian default language.
struct WatchlistModelTests {
    private static func lesson(_ id: String, title: String = "Lezione", course: String = "NAML", name: String = "Numerical Analysis",
                               rank: Int = 0, day: Double = 0, minutes: Int? = 90, fraction: Double = 0, done: Bool = false,
                               linked: Bool = false, terms: [String] = []) -> WatchlistLesson {
        WatchlistLesson(id: id, title: title, courseAbbreviation: course, courseName: name, hueIndex: 0, courseRank: rank,
                        date: Date(timeIntervalSince1970: day * 86_400), addedAt: nil, minutes: minutes, fraction: fraction,
                        isDone: done, isNew: false, isLinked: linked, known: true, canEdit: true, unavailable: false,
                        extraSearchTerms: terms)
    }

    private static let sample = [
        lesson("a", title: "A", rank: 1, day: 5, fraction: 0.4),
        lesson("b", title: "B", rank: 0, day: 9),
        lesson("c", title: "C", rank: 0, day: 2, done: true, linked: false),
        lesson("d", title: "D", rank: 2, day: 1, fraction: 0.2, linked: true),
    ]

    /// Started lessons go to «Da continuare», the rest (not started, or done) to «In coda», linked
    /// ones to «Aggiunte da link» whatever their progress; groups keep this order. Fails if a rule or the order changes.
    @Test func groupsFollowTheBoard() {
        let model = WatchlistModel.make(lessons: Self.sample, query: "")
        #expect(model.sections.map(\.group) == [.continuing, .queued, .added])
        #expect(model.sections.map { $0.rows.map(\.id) } == [["a"], ["c", "b"], ["d"]])
        #expect(model.sections.map(\.note) == ["1", "2", "1"])
        #expect(model.total == 4 && model.shown == 4 && model.empty == nil)
    }

    /// Lessons run course by course in the sidebar order, then oldest first; a full tie falls back to id so the
    /// list never reshuffles. Fails if the sort key changes.
    @Test func orderIsCourseThenDateThenStable() {
        let rows = [Self.lesson("z", rank: 1, day: 1), Self.lesson("y", rank: 0, day: 3), Self.lesson("x", rank: 0, day: 3, ), Self.lesson("w", rank: 0, day: 2)]
        #expect(WatchlistModel.make(lessons: rows, query: "").rows.map(\.id) == ["w", "x", "y", "z"])
    }

    /// An empty group is not drawn. Fails if empty headers appear.
    @Test func emptyGroupsAreOmitted() {
        let model = WatchlistModel.make(lessons: [Self.lesson("b")], query: "")
        #expect(model.sections.map(\.group) == [.queued])
    }

    /// Nothing saved is an invitation to add; a search with no hits keeps the total (the sidebar's count)
    /// and says «no matches». Fails if the two empty states are confused or the total follows the filter.
    @Test func emptyStates() {
        #expect(WatchlistModel.make(lessons: [], query: "").empty == .nothingSaved)
        #expect(WatchlistModel.make(lessons: [], query: "x").empty == .nothingSaved)
        let none = WatchlistModel.make(lessons: Self.sample, query: "  zzz ")
        #expect(none.empty == .noMatches(query: "zzz") && none.shown == 0 && none.total == 4)
    }

    /// Search matches the title, the course name, its short name and the lesson kind, ignoring case and
    /// accents, and a blank query matches all. Fails if a field stops being searched.
    @Test func searchFilters() {
        let rows = [Self.lesson("a", title: "Gradient descent", course: "NAML", name: "Numerical Analysis"),
                    Self.lesson("b", title: "Streams", course: "PC", name: "Parallel Computing", terms: ["Esercitazione"])]
        func ids(_ q: String) -> [String] { WatchlistModel.make(lessons: rows, query: q).rows.map(\.id) }
        #expect(ids("gradient") == ["a"] && ids("PARALLEL") == ["b"] && ids("pc") == ["b"])
        #expect(ids("esercitazione") == ["b"] && ids("naml") == ["a"])
        #expect(ids("   ").count == 2 && ids("qqq").isEmpty)
    }

    /// Counts and durations as the page writes them. Fails if singular/plural or the hour format changes.
    @Test func words() {
        #expect(WatchlistFormat.count(1) == "1 lezione" && WatchlistFormat.count(5) == "5 lezioni" && WatchlistFormat.count(0) == "0 lezioni")
        #expect(WatchlistFormat.duration(minutes: 36) == "36 min" && WatchlistFormat.duration(minutes: 68) == "1 h 08" && WatchlistFormat.duration(minutes: 91) == "1 h 31")
        #expect(WatchlistFormat.meta(Self.lesson("a", minutes: 90, fraction: 0.6)) == "36 min rimasti")
        #expect(WatchlistFormat.meta(Self.lesson("a", minutes: 91)) == "1 h 31")
        #expect(WatchlistFormat.meta(Self.lesson("a", minutes: nil)) == "")
        #expect(WatchlistFormat.meta(Self.lesson("a", minutes: 90, fraction: 1, done: true)) == "1 h 30")
    }

    /// The checkbox keeps its place but hides while the stored state is unknown and disables when ticks
    /// are not allowed (as today's table). Fails if an unknown lesson shows an empty box.
    @Test func checkboxFollowsKnownState() {
        var unknown = Self.lesson("a")
        #expect(unknown.rowModel.checkboxVisible && unknown.rowModel.checkboxEnabled)
        unknown = WatchlistLesson(id: "a", title: "t", courseAbbreviation: "N", courseName: "n", hueIndex: 0, courseRank: 0, date: .now, addedAt: nil,
                                  minutes: nil, fraction: 0, isDone: false, isNew: false, isLinked: false, known: false, canEdit: true, unavailable: false)
        #expect(!unknown.rowModel.checkboxVisible && !unknown.rowModel.checkboxEnabled)
    }

    // MARK: «Aggiungi» sheet

    /// Only the link is required; blank or whitespace keeps the button off. Fails if title or course become required.
    @Test func addNeedsOnlyALink() {
        #expect(!AddWebexForm.canSubmit(link: "") && !AddWebexForm.canSubmit(link: " \n "))
        #expect(AddWebexForm.canSubmit(link: "x"))
    }

    /// Each store refusal reaches the student as its own line; success shows none. Fails if a case loses its message.
    @MainActor @Test func problemsMapToStoreMessages() {
        let all: [RecordingsController.ManualLessonFailure] = [.invalidLink, .duplicate, .notEditable, .saveFailed]
        let lines = all.compactMap { AddWebexForm.problem(for: .failure($0)) }
        #expect(lines.count == 4 && Set(lines).count == 4)
        #expect(AddWebexForm.problem(for: .success(())) == nil)
    }

    /// The store the sheet is bound to: an invalid link is refused, a valid one saved, the same one again is a duplicate.
    /// Fails if the sheet's mapping (invalid/duplicate) stops matching `ManualWebexLessons.add`.
    @Test func storeValidatesInvalidSuccessDuplicate() throws {
        var store = ManualWebexLessons()
        #expect(throws: ManualWebexLessons.AddError.invalidLink) { try store.add(link: "https://example.com/x", title: "", courseName: "") }
        let link = "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=abc123"
        _ = try store.add(link: link, title: "T", courseName: "NAML", courseID: 1)
        #expect(throws: ManualWebexLessons.AddError.duplicate) { try store.add(link: link, title: "", courseName: "") }
        #expect(store.lessons.count == 1)
    }

    // MARK: ⌘N and colours

    /// ⌘N adds a lesson only where Recordings and a signed-in, editable account exist. Fails if the shortcut works elsewhere.
    @Test func commandNRouting() {
        var context = MenuCommandContext(hasWindow: true, page: .watchlist, courses: [], canSynchronize: true, hasRoot: true,
                                         showsRecordings: true, canAddWebexLesson: true)
        #expect(MenuCommandPolicy.isEnabled(.addWebexLesson, in: context))
        context.canAddWebexLesson = false
        #expect(!MenuCommandPolicy.isEnabled(.addWebexLesson, in: context))
    }

    /// The new page files draw only with tokens and components: no literal colours. Fails if a `Color(` or `.white` slips in.
    @Test func newFilesHaveNoLiteralColours() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BeepbarApp")
        for name in ["WatchlistModel.swift", "WatchlistScreen.swift", "WatchlistAddSheet.swift"] {
            let text = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
            for line in text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                for bad in ["Color(", "Color.white", "Color.black", ".foregroundColor(.", "NSColor("] {
                    #expect(!line.contains(bad), "\(name): \(line)")
                }
            }
        }
    }
}
