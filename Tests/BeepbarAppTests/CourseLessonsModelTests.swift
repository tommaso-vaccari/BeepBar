import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// The course page's Lessons pane as plain values (issue #339, slice 3b). Text is compared as
/// `BilingualText` or through the Italian default (`AppLanguage.current` is never switched).
@MainActor struct CourseLessonsModelTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        calendar.firstWeekday = 2
        return calendar
    }()
    private let locale = Locale(identifier: "it_IT")

    private func date(_ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 10))!
    }

    private func lesson(_ number: Int?, _ date: Date, done: Bool = false, fraction: Double? = nil, known: Bool = true, canEdit: Bool = true,
                        minutes: Int = 90, kind: String = "Lezione", isNew: Bool = false, title: String = "T") -> CourseLesson {
        CourseLesson(id: "L\(number ?? 99)-\(Int(date.timeIntervalSince1970))", number: number, title: title, kind: kind, date: date, minutes: minutes,
                     rawDuration: "\(minutes)", fraction: fraction ?? (done ? 1 : 0), isDone: done, isNew: isNew, known: known, canEdit: canEdit,
                     inWatchlist: false, isOpening: false, canPlay: true)
    }

    private func make(_ lessons: [CourseLesson], _ filter: CourseLessonFilter = .todo, query: String = "", pinned: Set<String> = []) -> CourseLessonsModel {
        CourseLessonsModel.make(lessons: lessons, filter: filter, query: query, pinned: pinned, hueIndex: 1, calendar: calendar, locale: locale)
    }

    /// A course of four lessons over two weeks, the second watched and the third half watched.
    private var course: [CourseLesson] {
        [lesson(1, date(11, 3), done: true), lesson(2, date(11, 5), done: true), lesson(3, date(11, 10), fraction: 0.5), lesson(4, date(11, 12))]
    }

    /// «Da fare» lists what is left, oldest first, grouped by week with each week's own count;
    /// «Tutte» lists everything, newest first. Guards against a list that hides the next lesson
    /// at the bottom, or counts done lessons in a week's «da fare».
    @Test func ordersAndGroupsByWeek() {
        let todo = make(course)
        #expect(todo.weeks.count == 1)
        #expect(todo.weeks[0].rows.map(\.title) == ["3 · T", "4 · T"])
        #expect(todo.weeks[0].note == "2 da fare")
        let all = make(course, .all)
        #expect(all.weeks.map(\.rows.count) == [2, 2])
        #expect(all.weeks[0].rows.map(\.title) == ["4 · T", "3 · T"], "newest week first, newest lesson first")
        #expect(all.weeks[1].note == "fatte")
        #expect(all.shownIDs.count == 4)
    }

    /// The header and cover counts, the hours left (the half-watched lesson counts for what is
    /// left of it) and the status word come from the same lessons. Guards against counts that
    /// ignore partial progress or drift from the list.
    @Test func countsEstimateAndStatus() {
        let model = make(course)
        #expect(model.done == 2 && model.toWatch == 2 && model.total == 4)
        #expect(model.hoursLeft == 2, "45 + 90 minutes left, rounded to hours")
        #expect(model.lessonCountText == "4 lezioni · 2 fatte")
        #expect(model.coverCounts == ["2 da guardare · ~2 h", "2 di 4 fatte"])
        #expect(model.status == ProgressStatus.status(toWatch: 2, total: 4))
        #expect(CourseLessonsModel.hours(fromMinutes: 5) == 1, "never 0 while something is left")
        #expect(CourseLessonsModel.hours(fromMinutes: 0) == 0)
    }

    /// The cover's play button resumes the lesson in progress, else starts the oldest one left;
    /// «In aula» marks the most recent one left. Guards against resuming the wrong lesson.
    @Test func targetsFollowProgress() {
        let model = make(course)
        #expect(model.target?.number == 3)
        #expect(model.ctaTitle == "Riprendi la lezione 3")
        #expect(model.markTarget?.number == 4)
        let fresh = make([lesson(1, date(11, 3), done: true), lesson(2, date(11, 5))])
        #expect(fresh.ctaTitle == "Inizia la lezione 2")
        #expect(fresh.target?.number == 2 && fresh.markTarget?.number == 2)
        let finished = make([lesson(1, date(11, 3), done: true)])
        #expect(finished.target == nil && finished.ctaTitle == nil && finished.markTarget == nil)
        #expect(finished.coverCounts == ["Tutte fatte", "1 di 1 fatte"])
    }

    /// While a lesson's stored state is unknown no count, estimate, button or checkbox claims it
    /// (principle 7): a lesson that may be done is not «da guardare». Guards against «10 da
    /// guardare» for a course whose watch state is still loading, or after another account.
    @Test func unknownStateClaimsNothing() {
        let model = make([lesson(1, date(11, 3), known: false), lesson(2, date(11, 5), done: true)])
        #expect(!model.countsKnown)
        #expect(model.coverCounts.isEmpty)
        #expect(model.target == nil && model.markTarget == nil && model.ctaTitle == nil)
        #expect(model.lessonCountText == "2 lezioni")
        let unknown = make([lesson(1, date(11, 3), known: false)], .all).weeks.flatMap(\.rows).first { !$0.checkboxVisible }
        #expect(unknown != nil)
        #expect(unknown?.checkboxEnabled == false && unknown?.isDone == false)
        #expect(model.weeks[0].note.isEmpty, "a week with an unknown lesson has no «da fare» count")
        #expect(model.shownCount == 1, "an unknown lesson stays listed under «Da fare», the known done one does not")
    }

    /// A course with no recordings at all, and a course whose lessons are all done under «Da fare».
    @Test func emptyAndFinishedCourses() {
        let empty = make([])
        #expect(empty.total == 0 && empty.shownCount == 0 && empty.weeks.isEmpty)
        #expect(!empty.countsKnown, "no lessons: no «0 di 0 fatte»")
        #expect(empty.lessonCountText == "0 lezioni")
        let done = make([lesson(1, date(11, 3), done: true)])
        #expect(done.total == 1 && done.shownCount == 0)
        #expect(make([lesson(1, date(11, 3), done: true)], .all).shownCount == 1)
    }

    /// A lesson ticked during the visit stays listed under «Da fare» until the filter changes, so
    /// the row does not vanish under the pointer. Guards against rows jumping on click.
    @Test func pinnedLessonsStayListed() {
        let lessons = course
        let ticked = lesson(3, date(11, 10), done: true)
        #expect(make([lessons[0], ticked]).shownCount == 0)
        #expect(make([lessons[0], ticked], pinned: [ticked.id]).shownIDs == [ticked.id])
    }

    /// The search finds a lesson by title or by kind, in either language, and an empty search
    /// changes nothing. Guards against a search that ignores the kind the old table matched.
    @Test func searchMatchesTitleAndKind() {
        let lessons = [lesson(1, date(11, 3), kind: "Laboratorio", title: "Gradient"), lesson(2, date(11, 5), title: "Adam")]
        #expect(make(lessons, query: "adam").shownCount == 1)
        #expect(make(lessons, query: "laborat").shownCount == 1)
        #expect(make(lessons, query: "lab").shownCount == 1)
        #expect(make(lessons, query: "  ").shownCount == 2)
        #expect(make(lessons, query: "zzz").shownCount == 0)
    }

    /// A row shows the number, the progress bar only for a lesson in progress, what is left of
    /// it, «Nuova» only until it is done, and the kind when it is not a plain lesson (the old
    /// table's Type column). Guards against losing any of them in the new row.
    @Test func rowShowsProgressNewAndKind() {
        let started = CourseLessonsFormat.row(lesson(15, date(10, 29), fraction: 0.62, minutes: 100, title: "Gradient"), hueIndex: 1, calendar: calendar, locale: locale)
        #expect(started.title == "15 · Gradient")
        #expect(started.progress == 0.62)
        #expect(started.meta == "38 min rimasti")
        let new = CourseLessonsFormat.row(lesson(24, date(12, 1), kind: "Laboratorio", isNew: true), hueIndex: 1, calendar: calendar, locale: locale)
        #expect(new.progress == nil && new.isNew)
        #expect(new.subtitle.hasPrefix("Nuova · ") && new.subtitle.hasSuffix(" · Laboratorio"))
        #expect(new.meta == "1 h 30")
        let seen = CourseLessonsFormat.row(lesson(24, date(12, 1), done: true, isNew: true), hueIndex: 1, calendar: calendar, locale: locale)
        #expect(seen.isDone && !seen.subtitle.contains("Nuova"))
        #expect(CourseLessonsFormat.length(minutes: 121) == "2 h 01")
        #expect(CourseLessonsFormat.length(minutes: 36) == "36 min")
        let untitled = lesson(7, date(11, 3), title: "Lezione")
        #expect(untitled.rowTitle == "Lezione 7")
        #expect(lesson(nil, date(11, 3), title: "Webex").rowTitle == "Webex", "a lesson added by link has no number")
    }

    /// A click selects only that lesson (again to clear it), ⌘/⇧/⌃ extend it, a hidden lesson
    /// leaves the selection, and the bar's actions touch only what they can: «Segna come fatte»
    /// skips done, unknown and unsaveable lessons, «Watchlist» skips those already in it.
    @Test func selectionAndBulkActions() {
        let lessons = [lesson(1, date(11, 3), done: true), lesson(2, date(11, 5)), lesson(3, date(11, 10), canEdit: false), lesson(4, date(11, 12), known: false)]
        let model = make(lessons, .all)
        let ids = lessons.map(\.id)
        #expect(CourseSelection.tap(ids[1], current: [], extend: false) == [ids[1]])
        #expect(CourseSelection.tap(ids[1], current: [ids[1]], extend: false).isEmpty)
        #expect(CourseSelection.tap(ids[2], current: [ids[1]], extend: false) == [ids[2]])
        #expect(CourseSelection.tap(ids[2], current: [ids[1]], extend: true) == [ids[1], ids[2]])
        #expect(CourseSelection.tap(ids[1], current: [ids[1], ids[2]], extend: true) == [ids[2]])
        #expect(CourseSelection.prune(Set(ids), visible: [ids[0]]) == [ids[0]])
        #expect(CourseSelection.allToDo(in: model) == [ids[1], ids[2]])
        #expect(CourseSelection.toMarkDone(Set(ids), in: model) == [ids[1]])
        #expect(CourseSelection.toBookmark(Set(ids), in: model).count == 4)
        #expect(CourseSelection.text(1) == "1 lezione selezionata")
        #expect(CourseSelection.text(3) == "3 lezioni selezionate")
    }

    // MARK: Mapping from the controllers

    private func recording(_ id: String, _ date: Date, kind: String = "Lezione", title: String = "T") -> RecmanRecording {
        RecmanRecording(id: id, courseCode: "058167", academicYear: 2026, title: title, recordedAt: date, kind: kind, duration: "90 min", size: nil,
                        previewURL: URL(string: "https://onlineservices.polimi.it/")!)
    }

    /// Numbering follows the archive (oldest first), a lesson added by link has none, and the
    /// checkbox and counts come only from the stored state of the current account: another
    /// account's ticks are not in the model, so the lesson reads as unknown, never as done
    /// (principle 8). Guards against a done mark leaking across accounts.
    @Test func liveMappingIsScopedToTheStoredState() {
        let first = recording("a", date(11, 3)), second = recording("b", date(11, 5)), linked = recording("m", date(11, 6), kind: "Webex")
        let model = RecordingsWatchProgressModel()
        model.setEntries([RecordingsStudyState.identity(first): RecordingWatchEntry(furthest: 1, completed: .manual)], for: [RecordingsStudyState.identity(first), RecordingsStudyState.identity(second)])
        let values = RecordingsPresentation.WatchValues(model, canEdit: true)
        let lessons = CourseLessonsLive.lessons(archive: [second, first], manual: [linked], values: values, isNew: { $0.id == "b" },
                                               watchlisted: [RecordingsStudyState.identity(second)], openingID: "b", canPlay: true)
        #expect(lessons.map(\.id) == ["b", "a", "m"])
        #expect(lessons.map(\.number) == [2, 1, nil])
        #expect(lessons[1].isDone && lessons[1].known)
        #expect(!lessons[0].isDone && lessons[0].known && lessons[0].isNew && lessons[0].inWatchlist && lessons[0].isOpening)
        #expect(!lessons[2].known, "never read: not claimed")

        // After sign-out or an account change the model is emptied: nothing is claimed.
        model.reset()
        let after = CourseLessonsLive.lessons(archive: [first], manual: [], values: RecordingsPresentation.WatchValues(model, canEdit: true),
                                              isNew: { _ in false }, watchlisted: [], openingID: nil, canPlay: false)
        #expect(!after[0].known && !after[0].isDone && !after[0].canPlay)
        #expect(!make(after).countsKnown)
    }

    /// Search counts feed `coursePlan`, which decides what fills the pane: archive and linked
    /// lessons are counted apart, and no search counts everything.
    @Test func shownCountsSplitArchiveAndLinked() {
        let archive = [recording("a", date(11, 3), title: "Gradient"), recording("b", date(11, 5), title: "Adam")]
        let manual = [recording("m", date(11, 6), title: "Adam bis")]
        #expect(CourseLessonsLive.shownCounts(archive: archive, manual: manual, query: "") == (2, 1))
        #expect(CourseLessonsLive.shownCounts(archive: archive, manual: manual, query: "adam") == (1, 1))
        #expect(CourseLessonsLive.shownCounts(archive: archive, manual: manual, query: "zzz") == (0, 0))
    }

    // MARK: Sort

    /// «Da fare» is oldest first and «Tutte» newest first until the student chooses; the choice
    /// holds for either filter and both directions reverse the weeks and the rows inside them.
    /// Guards against a fixed sort the student cannot change (the old table's Date column toggled).
    @Test func sortDefaultsPerFilterAndReverses() {
        let lessons = [lesson(1, date(11, 3)), lesson(2, date(11, 5)), lesson(3, date(11, 10))]
        #expect(make(lessons).shownIDs == lessons.map(\.id))
        #expect(make(lessons, .all).shownIDs == lessons.reversed().map(\.id))
        for filter in CourseLessonFilter.allCases {
            let newest = CourseLessonsModel.make(lessons: lessons, filter: filter, sort: .newestFirst, hueIndex: 1, calendar: calendar, locale: locale)
            let oldest = CourseLessonsModel.make(lessons: lessons, filter: filter, sort: .oldestFirst, hueIndex: 1, calendar: calendar, locale: locale)
            #expect(newest.shownIDs == lessons.reversed().map(\.id))
            #expect(oldest.shownIDs == lessons.map(\.id))
            #expect(newest.weeks.map(\.id) == oldest.weeks.map(\.id).reversed())
        }
        #expect(CourseLessonSort.isDescending(nil, filter: .todo) == false)
        #expect(CourseLessonSort.isDescending(nil, filter: .all))
    }

    // MARK: Keys and commands

    /// ↑ ↓ move over the lessons listed, stop at the ends, start from the first (down) or the last
    /// (up) with nothing or several selected, and Return plays only a single listed selection.
    @Test func keyboardMovesAndPlays() {
        let ids = ["a", "b", "c"]
        #expect(CourseLessonsKeyboard.move([], .down, in: ids) == "a")
        #expect(CourseLessonsKeyboard.move([], .up, in: ids) == "c")
        #expect(CourseLessonsKeyboard.move(["a", "b"], .down, in: ids) == "a")
        #expect(CourseLessonsKeyboard.move(["b"], .down, in: ids) == "c")
        #expect(CourseLessonsKeyboard.move(["c"], .down, in: ids) == "c")
        #expect(CourseLessonsKeyboard.move(["a"], .up, in: ids) == "a")
        #expect(CourseLessonsKeyboard.move(["gone"], .down, in: ids) == "a")
        #expect(CourseLessonsKeyboard.move([], .down, in: []) == nil)
        #expect(CourseLessonsKeyboard.playTarget(["b"], in: ids) == "b")
        #expect(CourseLessonsKeyboard.playTarget(["b", "c"], in: ids) == nil)
        #expect(CourseLessonsKeyboard.playTarget(["gone"], in: ids) == nil)
        #expect(CourseLessonsKeyboard.playTarget([], in: ids) == nil)
    }

    /// ⌘A, ⌘D and ⇧F are the list's keys; a plain F, ⌘⇧A or an Option chord are not (a capital F
    /// typed in the search field must never mark lessons).
    @Test func keysMapToLessonCommands() {
        #expect(CourseLessonsKeyboard.command(key: "a", command: true, shift: false) == .selectAllToDo)
        #expect(CourseLessonsKeyboard.command(key: "d", command: true, shift: false) == .addToWatchlist)
        #expect(CourseLessonsKeyboard.command(key: "F", command: false, shift: true) == .markDone)
        #expect(CourseLessonsKeyboard.command(key: "f", command: false, shift: false) == nil)
        #expect(CourseLessonsKeyboard.command(key: "a", command: true, shift: true) == nil)
        #expect(CourseLessonsKeyboard.command(key: "d", command: true, shift: false, option: true) == nil)
    }

    /// The menu commands reach the course page: each maps to its lesson command, and the policy
    /// enables them only where something answers (a course page with Recordings; the selection
    /// ones with lessons selected; never the player window's). Guards against an advertised
    /// «Seleziona tutte» or «Segna come fatta» that does nothing.
    @Test func menuCommandsAreWiredOnlyOnTheCoursePage() {
        #expect(ShellCommandCenter.lessonCommand(.selectAllToWatch) == .selectAllToDo)
        #expect(ShellCommandCenter.lessonCommand(.deselect) == .deselect)
        #expect(ShellCommandCenter.lessonCommand(.markDone) == .markDone)
        #expect(ShellCommandCenter.lessonCommand(.addToWatchlist) == .addToWatchlist)
        #expect(ShellCommandCenter.lessonCommand(.lessonsToWatch) == .showToDo)
        #expect(ShellCommandCenter.lessonCommand(.lessonsAll) == .showAll)
        #expect(ShellCommandCenter.lessonCommand(.home) == nil)
        var context = MenuCommandContext(hasWindow: true, page: .course(1), showsRecordings: true)
        for command: ShellCommand in [.selectAllToWatch, .lessonsToWatch, .lessonsAll] { #expect(MenuCommandPolicy.isEnabled(command, in: context)) }
        for command: ShellCommand in [.deselect, .markDone, .addToWatchlist] { #expect(!MenuCommandPolicy.isEnabled(command, in: context), "nothing selected") }
        context.lessonsSelected = 2
        for command: ShellCommand in [.deselect, .markDone, .addToWatchlist] { #expect(MenuCommandPolicy.isEnabled(command, in: context)) }
        context.keyWindow = .player
        #expect(!MenuCommandPolicy.isEnabled(.deselect, in: context))
        var home = context
        home.keyWindow = .main
        home.page = .home
        for command: ShellCommand in [.selectAllToWatch, .deselect, .markDone, .lessonsAll] { #expect(!MenuCommandPolicy.isEnabled(command, in: home)) }
    }

    // MARK: Sign-in banner

    /// The sign-in strip shows whenever the session is missing or being restored, whatever the
    /// pane holds (cached rows, an all-done cover), except where the pane's own full-size
    /// invitation already carries the button. Guards against a signed-out course with cached
    /// lessons offering no way to sign in.
    @Test func signInBannerShowsWithCachedRows() {
        #expect(CourseLessonsModel.showsSignInBanner(access: .needsSignIn(nil), fullState: nil))
        #expect(CourseLessonsModel.showsSignInBanner(access: .signingIn, fullState: nil))
        #expect(CourseLessonsModel.showsSignInBanner(access: .needsSignIn(nil), fullState: .emptyArchive))
        #expect(!CourseLessonsModel.showsSignInBanner(access: .needsSignIn(nil), fullState: .signIn))
        #expect(!CourseLessonsModel.showsSignInBanner(access: .signingIn, fullState: .signingIn))
        #expect(!CourseLessonsModel.showsSignInBanner(access: .ready, fullState: nil))
        #expect(!CourseLessonsModel.showsSignInBanner(access: .off, fullState: nil))
    }
}
