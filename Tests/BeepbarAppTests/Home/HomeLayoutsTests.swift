import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// The geometry and derivations behind Home's Settimana, Mosaico and Semestre layouts. Italian is
/// the default language, never switched here.
@Suite struct HomeLayoutsTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Rome")!
        return c
    }
    private func date(_ m: Int, _ d: Int, _ h: Int = 18) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: h))! }

    private func lesson(_ course: Int64, _ n: Int, _ when: Date, done: Bool = false, fraction: Double = 0, minutes: Int = 90) -> HomeLesson {
        HomeLesson(id: "\(course):\(n)", courseID: course, number: n, title: "T\(n)", date: when, minutes: minutes,
                   fraction: done ? 1 : fraction, isDone: done, isNew: false, canEdit: true, inWatchlist: false, recording: nil)
    }

    private func course(_ id: Int64, _ lessons: [HomeLesson]) -> HomeLayoutCourse {
        let link = ShellCourseLink(id: id, abbreviation: "C\(id)", name: "Course \(id)", hueIndex: Int(id) % 10)
        let model = HomeModel.make(courses: [HomeCourseInput(link: link, lessons: lessons)], toResolve: 0)
        return HomeLayoutCourse(card: model.cards[0], lessons: lessons, calendar: cal)
    }

    // MARK: Treemap

    /// Tiles fill the box exactly and their areas follow the weights. Red if squarify drops a tile,
    /// leaves a gap, or does not scale the areas to the weights.
    /// #918 A11-F06 review: only a lesson that cannot be played leaves its segment disabled.
    @Test func semesterSegmentIsDisabledOnlyWhenItCouldDoNothing() {
        #expect(HomePlayPolicy.disabled.leavesSegmentInert(hasLesson: true, recordingsOff: false))
        #expect(!HomePlayPolicy.disabled.leavesSegmentInert(hasLesson: false, recordingsOff: false))
        #expect(!HomePlayPolicy.disabled.leavesSegmentInert(hasLesson: true, recordingsOff: true))
        #expect(!HomePlayPolicy.play.leavesSegmentInert(hasLesson: true, recordingsOff: false))
        #expect(!HomePlayPolicy.signIn.leavesSegmentInert(hasLesson: true, recordingsOff: false))
    }

    @Test func squarifyFillsTheBoxProportionally() {
        let weights = [0.4, 0.25, 0.2, 0.1, 0.05]
        let rects = HomeLayoutMath.squarify(weights: weights, width: 428, height: 420)
        #expect(rects.count == 5)
        #expect(abs(rects.reduce(0) { $0 + $1.w * $1.h } - 428 * 420) < 0.001)
        for (rect, weight) in zip(rects, weights) { #expect(abs(rect.w * rect.h / (428 * 420) - weight) < 0.0001) }
        for r in rects { #expect(r.x >= -0.001 && r.y >= -0.001 && r.x + r.w <= 428.001 && r.y + r.h <= 420.001) }
    }

    /// No two tiles overlap. Red if rows are stacked from the wrong offset.
    @Test func squarifyTilesDoNotOverlap() {
        let rects = HomeLayoutMath.squarify(weights: [0.3, 0.2, 0.2, 0.15, 0.1, 0.05], width: 428, height: 420)
        for i in rects.indices { for j in rects.indices where j > i {
            let a = rects[i], b = rects[j]
            let overlapW = min(a.x + a.w, b.x + b.w) - max(a.x, b.x), overlapH = min(a.y + a.h, b.y + b.h) - max(a.y, b.y)
            #expect(overlapW <= 0.001 || overlapH <= 0.001)
        } }
    }

    /// Four courses of 17, 8, 15 and 3 hours reproduce the mockup's board: the biggest takes the
    /// left column's top, and the same input always gives the same tiles.
    @Test func squarifyMatchesTheMockupPlacement() {
        let ordered = HomeLayoutMath.mosaicWeights(raw: [15, 8, 4, 17])  // NAML, AMSC, PC (3 h → floor 4), NMPDE
        #expect(ordered.map(\.index) == [3, 0, 1, 2])
        let first = HomeLayoutMath.squarify(weights: ordered.map(\.weight), width: 428, height: 420)
        #expect(first == HomeLayoutMath.squarify(weights: ordered.map(\.weight), width: 428, height: 420))
        #expect(first[0].x == 0 && first[0].y == 0)
        #expect(first[0].w > first[3].w)
    }

    /// Degenerate inputs give no tiles rather than a crash or NaNs.
    @Test func squarifyHandlesEmptyAndZero() {
        #expect(HomeLayoutMath.squarify(weights: [], width: 10, height: 10).isEmpty)
        #expect(HomeLayoutMath.squarify(weights: [1], width: 0, height: 10).isEmpty)
        #expect(HomeLayoutMath.squarify(weights: [0, 0], width: 10, height: 10).isEmpty)
    }

    /// The floor keeps a tiny course readable: with seven courses nobody goes below 10 %, and equal
    /// weights keep the course order (all caught up).
    @Test func mosaicWeightsFloorAndStability() {
        let seven = HomeLayoutMath.mosaicWeights(raw: [100, 1, 1, 1, 1, 1, 1])
        #expect(seven.allSatisfy { $0.weight >= 0.1 - 1e-9 })
        #expect(HomeLayoutMath.mosaicWeights(raw: [1, 1, 1, 1]).map(\.index) == [0, 1, 2, 3])
        #expect(HomeLayoutMath.mosaicWeights(raw: [0, 0]).count == 2)  // no division by zero
    }

    /// The size class thresholds, at and just under each edge.
    @Test func tileSizeClasses() {
        #expect(HomeLayoutMath.tileSize(width: 250, height: 200) == .xl)
        #expect(HomeLayoutMath.tileSize(width: 249, height: 200) == .lg)
        #expect(HomeLayoutMath.tileSize(width: 140, height: 130) == .lg)
        #expect(HomeLayoutMath.tileSize(width: 139, height: 130) == .md)
        #expect(HomeLayoutMath.tileSize(width: 100, height: 90) == .md)
        #expect(HomeLayoutMath.tileSize(width: 100, height: 89) == .sm)
    }

    // MARK: Weeks

    /// The week starts on Monday, also from a Sunday (a Sunday belongs to the week before it).
    @Test func mondayOfWeek() {
        #expect(HomeLayoutMath.monday(of: date(12, 2), cal) == cal.startOfDay(for: date(11, 30)))  // Wednesday
        #expect(HomeLayoutMath.monday(of: date(12, 6), cal) == cal.startOfDay(for: date(11, 30)))  // Sunday
        #expect(HomeLayoutMath.monday(of: date(11, 30, 1), cal) == cal.startOfDay(for: date(11, 30)))
    }

    /// Lecture days come from the lessons themselves: a one-off lesson on another day does not add one.
    @Test func lectureWeekdaysIgnoreOneOffs() {
        var lessons: [HomeLesson] = []
        for w in 0..<8 {  // Tuesdays and Thursdays from 3 Nov
            lessons.append(lesson(1, w * 2 + 1, date(11, 3 + 7 * w)))
            lessons.append(lesson(1, w * 2 + 2, date(11, 5 + 7 * w)))
        }
        lessons.append(lesson(1, 99, date(11, 10 + 3)))  // a Friday
        #expect(HomeLayoutMath.lectureWeekdays(lessons, calendar: cal) == [3, 5])  // Tue, Thu
        #expect(HomeLayoutMath.lectureWeekdays([], calendar: cal).isEmpty)
    }

    /// The grid places a course on its lecture days, classes each slot, and the right column leaves
    /// out the lessons the grid shows. Red if a slot kind is mixed up or `featured` misses a lesson.
    @Test func weekPlanSlotsAndFeatured() {
        // Mondays and Wednesdays; now = Wednesday 2 Dec 10:43.
        var lessons: [HomeLesson] = []
        let days = [(11, 16), (11, 18), (11, 23), (11, 25), (11, 30)]
        for (i, d) in days.enumerated() { lessons.append(lesson(1, i + 1, date(d.0, d.1), done: i < 3, fraction: i == 3 ? 0.5 : 0)) }
        let c = course(1, lessons)
        #expect(c.weekdays == [2, 4])
        let ctx = HomeLayoutContext(now: date(12, 2, 10), calendar: cal)
        let plan = HomeWeekPlan.make(courses: [c], context: ctx)
        let current = plan.weeks[0], last = plan.weeks[1]
        #expect(current.isCurrent && !last.isCurrent)
        #expect(current.days.count == 5)
        #expect(current.days[0].slots.first?.kind == .todo)    // Mon 30 Nov: lesson 5
        #expect(current.days[2].slots.first?.kind == .today)   // Wed 2 Dec: today, no recording yet
        #expect(last.days[2].slots.first?.kind == .part)       // Wed 25 Nov: half watched
        #expect(last.days[0].slots.first?.kind == .done)       // Mon 23 Nov
        #expect(plan.featured == ["1:3", "1:4", "1:5"])
        #expect(current.days[1].slots.isEmpty)                 // Tuesday: no lecture
    }

    /// A lesson added by hand has no number (#918): the grid slot and «Parti da qui» show its
    /// title or length instead. Red if they write "L0" (`number ?? 0` still compiles).
    @Test func unnumberedLessonsNeverReadAsLessonZero() throws {
        func linked(_ id: String, _ d: Int, done: Bool = false, fraction: Double = 0, minutes: Int? = 90) -> HomeLesson {
            HomeLesson(id: id, courseID: 1, number: nil, title: "Linked", date: date(11, d), minutes: minutes,
                       fraction: done ? 1 : fraction, isDone: done, isNew: false, canEdit: true, inWatchlist: false, recording: nil)
        }
        let c = course(1, [linked("done", 23, done: true), linked("part", 25, fraction: 0.5), linked("todo", 30)])
        let ctx = HomeLayoutContext(now: date(12, 2, 10), calendar: cal)
        let weeks = HomeWeekPlan.make(courses: [c], context: ctx).weeks
        let lines = weeks.flatMap(\.days).flatMap(\.slots).filter { $0.lesson != nil }.map(\.line)
        #expect(lines == ["1 h 30", "Fatta", "50%"])
        guard case .play(let play) = HomeGo.make(courses: [c], context: ctx) else { Issue.record("expected a lesson"); return }
        #expect(play.title == "Linked")
        // No length known yet: the slot still says which lesson it is.
        let unknown = course(1, [linked("new", 30, minutes: nil)])
        let slots = HomeWeekPlan.make(courses: [unknown], context: ctx).weeks.flatMap(\.days).flatMap(\.slots)
        #expect(slots.filter { $0.lesson != nil }.map(\.line) == ["Linked"])
    }

    /// Lessons older than last week form the backlog bar, in hours, per course; done ones do not count.
    @Test func olderBacklogCountsOnlyUndoneBeforeLastWeek() {
        let lessons = [lesson(1, 1, date(11, 9), minutes: 60), lesson(1, 2, date(11, 11), done: true), lesson(1, 3, date(11, 16), minutes: 120), lesson(1, 4, date(11, 25))]
        let plan = HomeWeekPlan.make(courses: [course(1, lessons)], context: HomeLayoutContext(now: date(12, 2, 10), calendar: cal))
        #expect(plan.older.lessons == 2)
        #expect(plan.older.roundedHours == 3)
    }

    // MARK: Semestre

    /// The chart's top is the tallest week rounded up to a multiple of 5 h, never under 5; heights are shares of it.
    @Test func semesterScale() {
        // Two lessons of 3 h in the same week: 6 h → 10.
        let lessons = [lesson(1, 1, date(11, 30), minutes: 180), lesson(1, 2, date(12, 1), minutes: 180)]
        let plan = HomeSemesterPlan.make(courses: [course(1, lessons)], context: HomeLayoutContext(now: date(12, 2, 10), calendar: cal))
        #expect(plan.maxHours == 10)
        #expect(abs(plan.columns.last!.segments.map(\.share).reduce(0, +) - 0.6) < 0.001)
        let small = HomeSemesterPlan.make(courses: [course(1, [lesson(1, 1, date(12, 1), minutes: 30)])], context: HomeLayoutContext(now: date(12, 2, 10), calendar: cal))
        #expect(small.maxHours == 5)
    }

    /// At most 14 week columns, the last being the current week.
    @Test func semesterKeepsTheLatestFourteenWeeks() {
        let lessons = (0..<20).map { lesson(1, $0 + 1, cal.date(byAdding: .day, value: -7 * (19 - $0), to: date(12, 2))!) }
        let plan = HomeSemesterPlan.make(courses: [course(1, lessons)], context: HomeLayoutContext(now: date(12, 2, 10), calendar: cal))
        #expect(plan.columns.count == 14)
        #expect(plan.columns.last?.isCurrent == true)
    }

    // MARK: Parti da qui, Mosaico

    /// «Parti da qui» is the course furthest behind and names its next lesson; caught up gives the calm line.
    @Test func goPicksTheMostBehindCourse() {
        let behind = course(1, (1...10).map { lesson(1, $0, date(11, $0 + 1), done: $0 <= 2) })
        let almost = course(2, (1...10).map { lesson(2, $0, date(11, $0 + 1), done: $0 <= 9) })
        let ctx = HomeLayoutContext(now: date(12, 2, 10), calendar: cal)
        guard case .play(let play) = HomeGo.make(courses: [almost, behind], context: ctx) else { Issue.record("expected a lesson"); return }
        #expect(play.courseID == 1)
        #expect(play.lesson.number == 3)
        let done = course(3, (1...3).map { lesson(3, $0, date(11, $0 + 1), done: true) })
        guard case .calm = HomeGo.make(courses: [done], context: ctx) else { Issue.record("expected calm"); return }
    }

    /// All caught up: equal tiles, no hot tile, «In pari». Red if the caught-up state still weights by hours.
    @Test func mosaicAllCaughtUp() {
        let a = course(1, (1...3).map { lesson(1, $0, date(11, $0 + 1), done: true) })
        let b = course(2, (1...3).map { lesson(2, $0, date(11, $0 + 1), done: true) })
        let ctx = HomeLayoutContext(now: date(12, 2, 10), calendar: cal)
        let plan = HomeMosaicPlan.make(courses: [a, b], go: HomeGo.make(courses: [a, b], context: ctx), context: ctx)
        #expect(plan.allCaughtUp)
        #expect(plan.tiles.count == 2)
        #expect(abs(plan.tiles[0].frame.w * plan.tiles[0].frame.h - plan.tiles[1].frame.w * plan.tiles[1].frame.h) < 1e-9)
        #expect(plan.tiles.allSatisfy { !$0.hot })
        #expect(plan.bigNumber == "In pari")
    }

    @Test func pendingSummaryContributesToMosaicWithoutCreatingPlayAction() {
        let link = ShellCourseLink(id: 1, abbreviation: "C1", name: "Course 1", hueIndex: 1)
        let input = HomeCourseInput(link: link, lessonsState: .loading,
                                    summary: CourseWatchSummary(done: 1, total: 7, remainingMinutes: 360, unknownDurationCount: 0))
        let card = HomeModel.make(courses: [input], toResolve: 0).cards[0]
        let pending = HomeLayoutCourse(card: card, lessons: [], calendar: cal)
        let ctx = HomeLayoutContext(now: date(12, 2, 10), calendar: cal)
        let go = HomeGo.make(courses: [pending], context: ctx)
        guard case .pending(let title) = go else { Issue.record("expected pending state"); return }
        #expect(title == card.pendingNote)
        let plan = HomeMosaicPlan.make(courses: [pending], go: go, context: ctx)
        #expect(plan.tiles.map(\.courseID) == [1])
        #expect(plan.bigNumber == "6")
        #expect(plan.caption.contains("6"))
        #expect(!plan.allCaughtUp)

        let loaded = course(2, [lesson(2, 1, date(11, 1), minutes: 60)])
        let mixed = [pending, loaded]
        let mixedGo = HomeGo.make(courses: mixed, context: ctx)
        guard case .play(let play) = mixedGo else { Issue.record("expected loaded lesson"); return }
        #expect(play.courseID == 2)
        #expect(play.why.contains("Lezione disponibile"))
        let mixedPlan = HomeMosaicPlan.make(courses: mixed, go: mixedGo, context: ctx)
        #expect(mixedPlan.tiles.map(\.courseID) == [1, 2])
        #expect(mixedPlan.bigNumber == "7")
        #expect(mixedPlan.caption.contains("7"))

        let unknownCard = HomeModel.make(courses: [HomeCourseInput(link: link, lessonsState: .failed)], toResolve: 0).cards[0]
        let unknown = HomeLayoutCourse(card: unknownCard, lessons: [], calendar: cal)
        let unknownGo = HomeGo.make(courses: [unknown], context: ctx)
        let unknownPlan = HomeMosaicPlan.make(courses: [unknown], go: unknownGo, context: ctx)
        #expect(unknownPlan.bigNumber == "—")
        #expect(!unknownPlan.allCaughtUp)
        let completed = course(2, [lesson(2, 1, date(11, 1), done: true)])
        let mixedUnknown = [completed, unknown]
        let mixedUnknownGo = HomeGo.make(courses: mixedUnknown, context: ctx)
        let mixedUnknownPlan = HomeMosaicPlan.make(courses: mixedUnknown, go: mixedUnknownGo, context: ctx)
        #expect(mixedUnknownPlan.bigNumber == "—")
        #expect(!mixedUnknownPlan.allCaughtUp)
    }

    // MARK: Choice

    /// An existing user (nothing stored) and an unknown stored value both get today's Home.
    @Test func layoutDefaultsToTodaysHome() {
        #expect(HomeLayout.resolve(nil) == .colonna)
        #expect(HomeLayout.resolve("") == .colonna)
        #expect(HomeLayout.resolve("quadrato-futuro") == .colonna)
        #expect(HomeLayout.resolve("mosaico") == .mosaico)
        #expect(HomeLayout.allCases.allSatisfy { HomeLayout.resolve($0.rawValue) == $0 })
    }
}
