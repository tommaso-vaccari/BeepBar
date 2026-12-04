import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// Home's models and its «In aula» coordinator (slice 3a, issue #338). Every test says what it
/// proves and which change turns it red. Italian is the default language, never switched here.
@MainActor
@Suite struct HomeModelTests {
    private func link(_ id: Int64, _ name: String = "Course", hue: Int = 0) -> ShellCourseLink {
        ShellCourseLink(id: id, abbreviation: CourseAbbreviation.make(name), name: name, hueIndex: hue)
    }

    private func lesson(_ course: Int64, _ n: Int, daysAgo: Int, minutes: Int = 60, fraction: Double = 0, done: Bool = false,
                        isNew: Bool = false, canEdit: Bool = true) -> HomeLesson {
        HomeLesson(id: "\(course):\(n)", courseID: course, number: n, title: "T\(n)",
                   date: Date(timeIntervalSince1970: 1_800_000_000 - Double(daysAgo) * 86_400), minutes: minutes,
                   fraction: done ? 1 : fraction, isDone: done, isNew: isNew, canEdit: canEdit, inWatchlist: false, recording: nil)
    }

    // MARK: Cards

    /// Counts, hours and the status word of one card: 10 lessons, 4 done, one half watched, so 6 left.
    /// Red if toWatch counts started lessons as done, or hours ignore the part already watched.
    @Test func cardCountsHoursAndStatus() {
        var lessons = (1...4).map { lesson(1, $0, daysAgo: 20 - $0, done: true) }
        lessons += [lesson(1, 5, daysAgo: 10, minutes: 120, fraction: 0.5)]
        lessons += (6...10).map { lesson(1, $0, daysAgo: 10 - $0, minutes: 90) }
        let model = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: lessons)], toResolve: 0)
        let card = model.cards[0]
        #expect(card.total == 10)
        #expect(card.toWatch == 6)
        // 60 min left of lesson 5 + 5 × 90 = 510 min = 8.5 h, rounded to 9.
        #expect(card.hoursLeft == 9)
        #expect(card.status == .behind)  // 6 of 10 left is above 50 %
        #expect(card.doneCount == 4)
        #expect(card.meta == "6 da guardare · ~9 h")
        #expect(model.summary == "6 da guardare · ~9 h")
        #expect(card.histogram.count == 10)
        #expect(card.histogram[4] == LessonProgress(watched: 0.5, isNew: false))
    }

    /// «N nuova»: only new lessons still to watch count, and the bar of a new lesson is outlined.
    /// Red if a done lesson that is still flagged new is counted.
    @Test func newLessonsCountOnlyThoseLeft() {
        let lessons = [lesson(1, 1, daysAgo: 3, done: true, isNew: true), lesson(1, 2, daysAgo: 2, isNew: true), lesson(1, 3, daysAgo: 1)]
        let card = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: lessons)], toResolve: 0).cards[0]
        #expect(card.newLessons == 1)
        #expect(card.histogram.map(\.isNew) == [false, true, false])
    }

    /// The play button resumes the oldest lesson in progress, else starts the oldest left; «In aula»
    /// marks the most recent one left (the prototype's `target` and `latest`).
    /// Red if next is the newest lesson or ignores progress.
    @Test func nextLessonAndMarkTarget() {
        let fresh = [lesson(1, 1, daysAgo: 9, done: true), lesson(1, 2, daysAgo: 8), lesson(1, 3, daysAgo: 7), lesson(1, 4, daysAgo: 6)]
        var card = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: fresh)], toResolve: 0).cards[0]
        #expect(card.next?.number == 2)
        #expect(card.markTarget?.number == 4)
        #expect(card.nextTitle == "L2 · T2")
        let started = fresh.map { $0.number == 3 ? lesson(1, 3, daysAgo: 7, fraction: 0.4) : $0 }
        card = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: started)], toResolve: 0).cards[0]
        #expect(card.next?.number == 3)
    }

    /// The status word follows the thresholds at their exact edges (20 % and 50 % left), through the
    /// card. Red if a boundary moves.
    @Test func statusWordAtTheThresholds() {
        func status(left: Int, of total: Int) -> ProgressStatus {
            let lessons = (1...total).map { lesson(1, $0, daysAgo: total - $0, done: $0 > left) }
            return HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: lessons)], toResolve: 0).cards[0].status
        }
        #expect(status(left: 0, of: 10) == .caughtUp)
        #expect(status(left: 2, of: 10) == .almostCaughtUp)
        #expect(status(left: 3, of: 10) == .aBitBehind)
        #expect(status(left: 5, of: 10) == .aBitBehind)
        #expect(status(left: 6, of: 10) == .behind)
    }

    /// A course with every lesson done says so and offers no play; a course without lessons
    /// (Recordings off) says what its files are instead. Red if either falls back to «0 da guardare».
    @Test func doneAndNoLessonsCards() {
        let done = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: [lesson(1, 1, daysAgo: 1, done: true), lesson(1, 2, daysAgo: 0, done: true)])], toResolve: 0).cards[0]
        #expect(done.meta == "2 lezioni, tutte fatte")
        #expect(done.doneText == "Tutte le 2 lezioni fatte")
        #expect(done.next == nil && done.markTarget == nil)
        let file = HomeFile(id: "f", name: "Slide.pdf", courseID: 2, when: Date(), isNew: true)
        let none = HomeModel.make(courses: [HomeCourseInput(link: link(2), lessons: [], newFiles: [file]), HomeCourseInput(link: link(3))], toResolve: 0).cards
        #expect(none[0].hasLessons == false)
        #expect(none[0].meta == "1 file nuovo")
        #expect(none[0].lastFileName == "Slide.pdf")
        #expect(none[1].meta == "Nessuna novità")
    }

    // MARK: Lists

    /// «Da guardare»: newest first across courses, done lessons left out, capped at 8, and the
    /// overflow counted for «Altre N nei corsi». Red if the order is per course, the cap moves, or
    /// done lessons are listed.
    @Test func lessonListOrderingAndOverflow() {
        let a = (1...6).map { lesson(1, $0, daysAgo: 30 - $0 * 2) }
        let b = (1...6).map { lesson(2, $0, daysAgo: 29 - $0 * 2) } + [lesson(2, 7, daysAgo: 0, done: true)]
        let model = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: a), HomeCourseInput(link: link(2), lessons: b)], toResolve: 0)
        #expect(model.lessonRows.count == HomeModel.lessonLimit)
        #expect(model.moreLessons == 4)
        #expect(model.moreLessonsNote == "Altre 4 nei corsi")
        let dates = model.lessonRows.map(\.lesson.date)
        #expect(dates == dates.sorted(by: >))
        #expect(!model.lessonRows.contains { $0.lesson.isDone })
        #expect(model.toWatchTotal == 12)
    }

    /// With 8 or fewer lessons left there is no overflow and no «Watchlist ›» note.
    @Test func noOverflowWhenTheyFit() {
        let model = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: (1...3).map { lesson(1, $0, daysAgo: $0) })], toResolve: 0)
        #expect(model.moreLessons == 0)
        #expect(model.moreLessonsNote == "")
    }

    /// «Nuovi materiali»: newest first across courses, capped, counted in the note.
    @Test func fileListOrdering() {
        func file(_ i: Int, _ course: Int64) -> HomeFile { HomeFile(id: "f\(i)", name: "f\(i).pdf", courseID: course, when: Date(timeIntervalSince1970: Double(i) * 1000), isNew: true) }
        let model = HomeModel.make(courses: [HomeCourseInput(link: link(1), newFiles: (1...5).map { file($0, 1) }),
                                             HomeCourseInput(link: link(2), newFiles: (6...9).map { file($0, 2) })], toResolve: 3)
        #expect(model.fileRows.map(\.file.id) == ["f9", "f8", "f7", "f6", "f5", "f4"])
        #expect(model.newFilesTotal == 9)
        #expect(model.toResolve == 3)
        #expect(model.filesNote == "9 da ieri")
    }

    /// The empty state: no courses give an empty model with zeroed totals, never a crash, and the
    /// notes still read as sentences. Red if a total divides by zero or the note is blank.
    @Test func emptyState() {
        let model = HomeModel.make(courses: [], toResolve: 0)
        #expect(model.cards.isEmpty && model.lessonRows.isEmpty && model.fileRows.isEmpty)
        #expect(model.summary == "0 da guardare · ~0 h")
        #expect(model.filesNote == "nessun file nuovo")
    }

    // MARK: Navigation

    /// The three links of the brief, and the other two Home has, go where the mockup sends them.
    /// Red if «Watchlist ›» or «Tutte le novità ›» opens another page, or the to-resolve row
    /// loses its scroll to «Da risolvere».
    @Test func linkTargets() {
        #expect(HomeTarget.watchlist.route == .page(.watchlist))
        #expect(HomeTarget.news.route == .page(.news))
        #expect(HomeTarget.toResolve.route == .resolve)
        #expect(HomeTarget.allCourses.route == .page(.unsynced))
        #expect(HomeTarget.course(7).route == .page(.course(7)))
    }

    // MARK: «In aula»

    private final class Store {
        var done: Set<String> = []
        var scope: HomeMarkCoordinator.Scope? = .init(account: 1, site: "a")
    }

    private func coordinator(_ store: Store) -> HomeMarkCoordinator {
        HomeMarkCoordinator(setDone: { lesson, done in if done { store.done.insert(lesson.id) } else { store.done.remove(lesson.id) } },
                            scope: { store.scope })
    }

    /// «In aula» marks the lesson done through the store and offers the undo; «Annulla» restores it.
    /// Red if the tick is not written, the banner state is missing, or undo leaves the lesson done.
    @Test func markThenUndo() {
        let store = Store()
        let marks = coordinator(store)
        let target = lesson(1, 4, daysAgo: 1)
        #expect(marks.mark(target))
        #expect(store.done == [target.id])
        #expect(marks.last?.lesson.number == 4)
        #expect(HomeMarkCoordinator.bannerText(marks.last!) == "Lezione 4 segnata come fatta")
        #expect(marks.canUndo)
        #expect(marks.undo())
        #expect(store.done.isEmpty)
        #expect(marks.last == nil && !marks.canUndo)
        #expect(!marks.undo(), "a second undo has nothing to take back")
    }

    /// The undo is refused under another account or site, and marking needs a writable scope.
    /// Red if a stale banner can change another account's progress (principle 8).
    @Test func scopeIsRespected() {
        let store = Store()
        let marks = coordinator(store)
        let target = lesson(1, 4, daysAgo: 1)
        marks.mark(target)
        store.scope = .init(account: 2, site: "a")
        #expect(!marks.canUndo)
        #expect(!marks.undo())
        #expect(store.done == [target.id], "the other account's undo must not un-tick")
        marks.mark(lesson(1, 5, daysAgo: 0))  // another account marks: stored under its own scope
        store.scope = .init(account: 2, site: "b")  // same account, other site
        #expect(!marks.undo())
        store.scope = nil
        #expect(!marks.mark(lesson(1, 6, daysAgo: 0)), "nothing is written while signed out or Recordings is off")
        #expect(!store.done.contains("1:6"))
    }

    /// Marking is refused for a lesson already done and for one whose stored state is unknown,
    /// so an empty box is never turned into a write. Red if either is ticked.
    @Test func markRefusals() {
        let store = Store()
        let marks = coordinator(store)
        #expect(!marks.mark(lesson(1, 1, daysAgo: 1, done: true)))
        #expect(!marks.mark(lesson(1, 2, daysAgo: 1, canEdit: false)))
        #expect(store.done.isEmpty && marks.last == nil)
    }

    /// A second mark replaces the first as the one «Annulla» takes back (the prototype's single
    /// undo slot), so ⌘Z never un-ticks a lesson the banner no longer names.
    @Test func undoTakesBackOnlyTheLastMark() {
        let store = Store()
        let marks = coordinator(store)
        marks.mark(lesson(1, 4, daysAgo: 2))
        marks.mark(lesson(1, 5, daysAgo: 1))
        marks.undo()
        #expect(store.done == ["1:4"])
    }

    // MARK: Formats

    /// The mockup's `hm` and the right-hand text of a lesson in progress.
    @Test func timeFormats() {
        #expect(HomeFormat.hm(96) == "1 h 36")
        #expect(HomeFormat.hm(125) == "2 h 05")
        #expect(HomeFormat.hm(45) == "45 min")
        #expect(HomeFormat.lessonMeta(lesson(1, 1, daysAgo: 1, minutes: 100, fraction: 0.4)) == "1 h 00 rimasti")
        #expect(HomeFormat.lessonMeta(lesson(1, 1, daysAgo: 1, minutes: 100)) == "1 h 40")
        #expect(HomeModel.hours(fromMinutes: 20) == 1, "never 0 while something is left")
        #expect(HomeModel.hours(fromMinutes: 0) == 0)
    }

    /// The card title is the full name while short, else the abbreviation.
    @Test func cardTitle() {
        #expect(HomeFormat.courseTitle(link(1, "Parallel Computing")) == "Parallel Computing")
        #expect(HomeFormat.courseTitle(link(1, "Numerical Analysis for Machine Learning")) == "NAML")
    }
}
