import BeepbarCore
import BeepbarEngine
import Combine
import Foundation
import Testing
@testable import BeepbarApp

/// The Watchlist page and its «Aggiungi» sheet (issue #342, slice 3e), as plain values. Italian default language.
struct WatchlistModelTests {
    @Test @MainActor func completionPresentationPublishesCoherentChangesOnce() {
        let presentation = LessonCompletionPresentation<WatchlistLesson>()
        let lesson = Self.lesson("a")
        var snapshots: [(ids: [String], groups: [String], active: [String])] = []
        let subscription = presentation.$entries.dropFirst().sink { entries in
            snapshots.append((entries.map(\.id), presentation.groups.keys.sorted(), presentation.activeIDs))
        }
        presentation.update([lesson], completed: [], reduceMotion: true, group: { _ in "one" })
        presentation.update([lesson], completed: [], reduceMotion: true, group: { _ in "one" })
        presentation.update([lesson], completed: [], reduceMotion: true, group: { _ in "two" })
        presentation.update([lesson], completed: ["a"], reduceMotion: true, group: { _ in "two" })
        presentation.update([lesson], completed: [], reduceMotion: true, group: { _ in "two" })
        presentation.cancel()
        presentation.cancel()
        #expect(snapshots.count == 5)
        #expect(snapshots.map(\.groups) == [["one"], ["two"], ["two"], ["two"], []])
        #expect(snapshots.map(\.active) == [["a"], ["a"], [], ["a"], []])
        #expect(snapshots.map(\.ids) == [["a"], ["a"], ["a"], ["a"], []])
        withExtendedLifetime(subscription) {}
    }
    private static func lesson(_ id: String, title: String = "Lezione", course: String = "NAML", name: String = "Numerical Analysis",
                               rank: Int = 0, day: Double = 0, minutes: Int? = 90, fraction: Double = 0, done: Bool = false,
                               linked: Bool = false, terms: [String] = []) -> WatchlistLesson {
        WatchlistLesson(id: id, title: title, courseAbbreviation: course, courseName: name, hueIndex: 0, courseRank: rank,
                        date: Date(timeIntervalSince1970: day * 86_400), addedAt: nil, minutes: minutes, fraction: fraction,
                        isDone: done, isNew: false, isLinked: linked, known: true, canEdit: true, unavailable: false,
                        extraSearchTerms: terms)
    }

    private static func failure(_ r: Result<Void, RecordingsController.ManualLessonFailure>) -> RecordingsController.ManualLessonFailure? {
        if case .failure(let f) = r { return f }
        return nil
    }

    private static let sample = [
        lesson("a", title: "A", rank: 1, day: 5, fraction: 0.4),
        lesson("b", title: "B", rank: 0, day: 9),
        lesson("c", title: "C", rank: 0, day: 2, done: true, linked: false),
        lesson("d", title: "D", rank: 2, day: 1, fraction: 0.2, linked: true),
    ]

    /// The subtitle's total: full length of a lesson not started, the rest of one in progress,
    /// nothing for done or unavailable ones; the saved position counts, not the playing one; the
    /// search doesn't change it.
    @Test func subtitleTotalsTheTimeLeftToWatch() {
        var playing = Self.lesson("b", minutes: 120, fraction: 0.9)
        playing.savedFraction = 0.5
        let lessons = [Self.lesson("a", minutes: 90), playing, Self.lesson("c", done: true)]
        #expect(WatchlistModel.make(lessons: lessons, query: "").subtitle == "3 lezioni · ~3 h")
        #expect(WatchlistModel.make(lessons: lessons, query: "zzz").subtitle == "3 lezioni · ~3 h")
        #expect(WatchlistModel.make(lessons: lessons + [Self.lesson("d", minutes: nil)], query: "").subtitle == "4 lezioni · almeno 2 h")
        #expect(WatchlistModel.make(lessons: [Self.lesson("d", minutes: 0)], query: "").subtitle == "1 lezione")
    }

    /// Started lessons go to «Da continuare», the rest (not started, or done) to «In coda», linked
    /// ones to «Aggiunte da link» whatever their progress; groups keep this order. Fails if a rule or the order changes.
    @Test func groupsFollowTheBoard() {
        let model = WatchlistModel.make(lessons: Self.sample, query: "")
        #expect(model.sections.map(\.group) == [.continuing, .queued, .added])
        #expect(model.sections.map { $0.rows.map(\.id) } == [["a"], ["b", "c"], ["d"]])
        #expect(model.sections.map(\.note) == ["1", "2", "1"])
        #expect(model.total == 4 && model.shown == 4 && model.empty == nil)
    }

    /// Lessons run course by course in the sidebar order, then by date; today's Date column starts newest first
    /// (the default), and the header menu flips it. A full tie falls back to id so the list never reshuffles.
    /// Fails if the default flips to oldest first, the direction is ignored, or the course order is lost.
    @Test func orderIsCourseThenDateThenStable() {
        let rows = [Self.lesson("z", rank: 1, day: 1), Self.lesson("y", rank: 0, day: 3), Self.lesson("x", rank: 0, day: 3), Self.lesson("w", rank: 0, day: 2)]
        #expect(WatchlistSort.default == .newestFirst)
        #expect(WatchlistModel.make(lessons: rows, query: "").rows.map(\.id) == ["x", "y", "w", "z"])
        #expect(WatchlistModel.make(lessons: rows, query: "", sort: .oldestFirst).rows.map(\.id) == ["w", "x", "y", "z"])
    }

    /// A collapsed group keeps its header and count and draws no rows; the others are untouched; a search shows
    /// the matches anyway (as today). Fails if collapsing drops the count, hides the wrong group, or hides search hits.
    @Test func collapsedGroupsKeepHeaderAndCount() {
        let model = WatchlistModel.make(lessons: Self.sample, query: "", collapsed: [WatchlistGroup.queued.key])
        let queued = model.sections.first { $0.group == .queued }
        #expect(queued?.rows.isEmpty == true && queued?.count == 2 && queued?.note == "2" && queued?.isCollapsed == true)
        #expect(model.sections.first { $0.group == .continuing }?.rows.count == 1)
        #expect(model.shown == 2 && model.total == 4 && model.empty == nil)
        let searching = WatchlistModel.make(lessons: Self.sample, query: "naml", collapsed: [WatchlistGroup.queued.key])
        #expect(searching.sections.first { $0.group == .queued }?.rows.count == 2)
    }

    /// The header click flips the group in the stored set, twice returns it. Fails if the key or the flip changes.
    @Test func headerClickTogglesTheStoredKey() {
        var set: Set<String> = []
        WatchlistCollapse.toggle(.added, in: &set, query: "")
        #expect(set == [WatchlistGroup.added.key])
        WatchlistCollapse.toggle(.added, in: &set, query: "")
        #expect(set.isEmpty)
        #expect(Set(WatchlistGroup.allCases.map(\.key)).count == 3)
    }

    /// While a search is active a header click changes nothing (matches stay expanded, as today); a blank query
    /// counts as no search. Fails if a click during a search is stored, which collapses the wrong groups later.
    @Test func headerClickDuringSearchIsIgnored() {
        var set: Set<String> = [WatchlistGroup.queued.key]
        WatchlistCollapse.toggle(.added, in: &set, query: "naml")
        WatchlistCollapse.toggle(.queued, in: &set, query: "naml")
        #expect(set == [WatchlistGroup.queued.key])
        WatchlistCollapse.toggle(.added, in: &set, query: "  ")
        #expect(set.contains(WatchlistGroup.added.key))
    }

    /// Arrow keys move over the drawn rows only, stop at the ends, start from the first (down) or last (up), and
    /// treat a selection no longer drawn as none; Return plays only a drawn, available row. Fails if keyboard
    /// selection or Return-to-play is lost (the regression of the first 3e commit).
    @Test func keyboardSelectionAndReturn() {
        let ids = ["a", "b", "c"]
        #expect(WatchlistKeyboard.move(nil, .down, in: ids) == "a" && WatchlistKeyboard.move(nil, .up, in: ids) == "c")
        #expect(WatchlistKeyboard.move("a", .down, in: ids) == "b" && WatchlistKeyboard.move("b", .up, in: ids) == "a")
        #expect(WatchlistKeyboard.move("c", .down, in: ids) == "c" && WatchlistKeyboard.move("a", .up, in: ids) == "a")
        #expect(WatchlistKeyboard.move("gone", .down, in: ids) == "a" && WatchlistKeyboard.move("a", .down, in: []) == nil)
        let rows = [Self.lesson("a"), Self.lesson("b")]
        #expect(WatchlistKeyboard.playTarget("b", in: rows) == "b")
        #expect(WatchlistKeyboard.playTarget(nil, in: rows) == nil && WatchlistKeyboard.playTarget("x", in: rows) == nil)
        let gone = WatchlistLesson(id: "g", title: "t", courseAbbreviation: "N", courseName: "n", hueIndex: 0, courseRank: 0, date: .now, addedAt: nil,
                                   minutes: nil, fraction: 0, isDone: false, isNew: false, isLinked: false, known: true, canEdit: true, unavailable: true)
        #expect(WatchlistKeyboard.playTarget("g", in: [gone]) == nil)
        // A collapsed group's rows are not drawn, so the arrows skip them.
        let model = WatchlistModel.make(lessons: Self.sample, query: "", collapsed: [WatchlistGroup.queued.key])
        #expect(WatchlistKeyboard.move("a", .down, in: model.rows.map(\.id)) == "d")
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

    // MARK: Being on the Watchlist is the bookmark, not the progress (6 Dec 2026 «watchlist is empty» bug)

    /// A Watchlist whose every lesson is done (bookmarked after it was watched, or watched from the Lecture
    /// page) lists them all, counts them and is not empty. Guards the reported bug: `make` dropped done lessons,
    /// so the owner's saved bookmarks of watched lessons read «La watchlist è vuota» and the sidebar 0.
    @Test func doneBookmarksAreListedAndCounted() {
        let lessons = [Self.lesson("x", rank: 0, day: 3, fraction: 1, done: true), Self.lesson("y", rank: 1, day: 1, fraction: 1, done: true)]
        let model = WatchlistModel.make(lessons: lessons, query: "")
        #expect(model.empty == nil)
        #expect(model.rows.map(\.id) == ["x", "y"] && model.visibleIDs == ["x", "y"])
        #expect(model.total == 2 && model.subtitle == "2 lezioni")
        #expect(model.sections.map(\.group) == [.queued] && model.sections.map(\.count) == [2])
    }

    /// The empty state means nothing is on the Watchlist: only no lessons at all is «nothing saved»; a search
    /// that matches only a done lesson shows it, not «no matches». Fails if emptiness is judged on not-done lessons.
    @Test func emptyMeansNoLessonsAtAll() {
        let done = [Self.lesson("x", title: "Krylov", done: true)]
        #expect(WatchlistModel.make(lessons: done, query: "").empty == nil)
        let found = WatchlistModel.make(lessons: done + [Self.lesson("y", title: "Streams")], query: "krylov")
        #expect(found.empty == nil && found.rows.map(\.id) == ["x"] && found.total == 2)
        #expect(WatchlistModel.make(lessons: done, query: "zzz").empty == .noMatches(query: "zzz"))
    }

    /// A click on a row's box: a not-done lesson that can leave is ticked and taken off; one that cannot (a linked
    /// lesson with no course in the sidebar) is ticked and stays; a done one is un-ticked and stays. Fails if a done
    /// row's click ticks again (the old pane always ticked) or a removable lesson is only ticked.
    @Test func tickDecision() {
        let open = Self.lesson("a"), done = Self.lesson("b", fraction: 1, done: true)
        #expect(WatchlistTick.of(open, removable: true) == .doneAndRemove)
        #expect(WatchlistTick.of(open, removable: false) == .doneAndStay)
        #expect(WatchlistTick.of(done, removable: true) == .undo && WatchlistTick.of(done, removable: false) == .undo)
    }

    /// A row stays «leaving» (drawn for its strike-and-close) only while the model no longer lists it: listed again
    /// (Undo, bookmarked again elsewhere) it is an ordinary row. Fails if a returned lesson stays hidden as leaving.
    @Test func leavingEndsWhenTheLessonIsListedAgain() {
        let rows = [Self.lesson("a"), Self.lesson("b")]
        #expect(WatchlistLeaving.pending(["c"], rows: rows) == ["c"])
        #expect(WatchlistLeaving.pending(["a", "c"], rows: rows) == ["c"])
        #expect(WatchlistLeaving.pending([], rows: rows).isEmpty)
    }

    /// The live mapping never drops a bookmark: one whose course no sidebar course owns and whose listing is not
    /// loaded (state unknown) is still a row, named from its saved course name, after the known courses; a known,
    /// done one is a done row. Fails if a bookmark without loaded metadata or a done bookmark is filtered out.
    @MainActor @Test func mappingKeepsEveryBookmark() {
        func recording(_ id: String, code: String) -> RecmanRecording {
            RecmanRecording(id: id, courseCode: code, academicYear: 2026, title: "Lezione \(id)", recordedAt: Date(timeIntervalSince1970: 1_790_000_000),
                            kind: "Lezione", duration: "90 min", size: nil, previewURL: URL(string: "https://example.invalid/\(id)")!)
        }
        let known = recording("k", code: "058167"), orphan = recording("o", code: "099999")
        let bookmarks = [RecordingsStudyState.Bookmark(recording: known, courseName: "Numerical Analysis"),
                         RecordingsStudyState.Bookmark(recording: orphan, courseName: "Old course", unavailable: true)]
        let progress = RecordingsWatchProgressModel()
        progress.setEntries([RecordingsStudyState.identity(known): RecordingWatchEntry(furthest: 1, completed: .manual)],
                            for: [RecordingsStudyState.identity(known)])
        let course = RemoteCourseSummary(id: 7, shortName: "NAML", displayName: "058167 - NUMERICAL ANALYSIS [2026-27]", isVisible: true, startDate: nil, endDate: nil)
        let lessons = WatchlistMapping.lessons(bookmarks: bookmarks, manual: ManualWebexLessons(), allCourses: [course], links: [:], syncedOrder: [7],
                                               numbers: [:], values: .init(progress, canEdit: true), isNew: { _ in false })
        #expect(lessons.map(\.id) == bookmarks.map(\.id))
        #expect(lessons[0].isDone && lessons[0].known)
        #expect(!lessons[1].known && !lessons[1].isDone && lessons[1].unavailable && lessons[1].courseAbbreviation == CourseAbbreviation.make("Old course"))
        let model = WatchlistModel.make(lessons: lessons, query: "")
        #expect(model.total == 2 && model.empty == nil && Set(model.rows.map(\.id)) == Set(bookmarks.map(\.id)))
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
        #expect(lines.count == 4 && Set(lines.map(\.italian)).count == 4 && Set(lines.map(\.english)).count == 4)
        #expect(AddWebexForm.problem(for: .success(())) == nil)
    }

    /// A refusal is stored unresolved (both languages), so it follows a language switch: the stored value carries
    /// both texts and differs between them. Fails if `problem` goes back to a resolved String. Never switches
    /// `AppLanguage.current`.
    @Test func storedProblemKeepsBothLanguages() {
        var flow = AddWebexFlow(link: "x")
        _ = flow.submit { _, _, _ in .failure(.duplicate) }
        let stored: BilingualText? = flow.problem
        #expect(stored?.italian == RecordingsController.ManualLessonFailure.duplicate.message.italian)
        #expect(stored?.english == RecordingsController.ManualLessonFailure.duplicate.message.english)
        #expect(stored?.italian != stored?.english)
    }

    /// The sheet's submission boundary: a blank link never reaches the store; success asks to close and shows no
    /// error; a refusal keeps the sheet open, the typed values and the store's reason; editing clears it. Fails if
    /// the sheet closes on failure, loses the values, or calls the store without a link.
    @Test func flowSubmitDismissAndKeep() {
        var calls: [(String, String, Int64?)] = []
        var flow = AddWebexFlow()
        #expect(!flow.submit { l, t, c in calls.append((l, t, c)); return .success(()) } && calls.isEmpty)
        flow.link = "https://x"; flow.title = "T"; flow.course = 7
        #expect(!flow.submit { l, t, c in calls.append((l, t, c)); return .failure(.invalidLink) })
        #expect(flow.problem?.italian == RecordingsController.ManualLessonFailure.invalidLink.message.italian)
        #expect(flow.link == "https://x" && flow.title == "T" && flow.course == 7 && calls.count == 1 && calls[0].2 == 7)
        flow.edited()
        #expect(flow.problem == nil)
        #expect(flow.submit { _, _, _ in .success(()) } && flow.problem == nil)
    }

    /// The live sheet's rule: another account than the one open at sheet time, or a course the sheet did not offer,
    /// is «not editable» and the store is never called; otherwise the store gets the course's name. Fails if the
    /// account check is dropped (a lesson written under another account).
    @MainActor @Test func submissionChecksAccountAndCourse() {
        var stored: [String] = []
        let store: (String) -> Result<Void, RecordingsController.ManualLessonFailure> = { stored.append($0); return .success(()) }
        let other = WatchlistMapping.submit(owner: 1, currentOwner: 2, courseID: nil, courses: [], store: store)
        #expect(Self.failure(other) == .notEditable && stored.isEmpty)
        let unknown = WatchlistMapping.submit(owner: 1, currentOwner: 1, courseID: 99, courses: [], store: store)
        #expect(Self.failure(unknown) == .notEditable && stored.isEmpty)
        #expect(Self.failure(WatchlistMapping.submit(owner: 1, currentOwner: 1, courseID: nil, courses: [], store: store)) == nil && stored == [""])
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

    /// ⌘N raises the shell's sheet flag, and closing the window clears it so the next window does not open on the
    /// sheet. Fails if the flag is not the one the shell's `.sheet` binds, or reset forgets it.
    @MainActor @Test func commandNRaisesTheSheetFlag() {
        let router = ShellRouter()
        #expect(!router.addingWebexLesson)
        router.addingWebexLesson = true
        #expect(router.addingWebexLesson)
        router.reset()
        #expect(!router.addingWebexLesson)
    }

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
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BeepbarApp")
        for name in ["Watchlist/WatchlistModel.swift", "Watchlist/WatchlistScreen.swift", "Watchlist/WatchlistAddSheet.swift"] {
            let text = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
            for line in text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                for bad in ["Color(", "Color.white", "Color.black", ".foregroundColor(.", "NSColor("] {
                    #expect(!line.contains(bad), "\(name): \(line)")
                }
            }
        }
    }
}
