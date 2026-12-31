import Foundation
import Testing
@testable import BeepbarCore

/// The one rule for a course's counts (#918), used by the engine's read models and the Mac.
@Suite struct CourseTallyTests {
    private struct Lesson: CountedLesson {
        var id: String
        var day: Int
        var number: Int? = nil
        var minutes: Int? = 60
        var fraction: Double = 0
        var isDone = false
        var date: Date { Date(timeIntervalSince1970: Double(day) * 86_400) }
    }

    /// Oldest first whatever the input order; the started lesson wins over an older untouched one;
    /// «In aula» takes the most recent left. A done lesson counts no minutes, a started one its rest.
    @Test func countsOrderAndTargets() {
        let tally = CourseTally([
            Lesson(id: "d", day: 4, number: 4, minutes: nil),
            Lesson(id: "a", day: 1, number: 1, fraction: 1, isDone: true),
            Lesson(id: "c", day: 3, number: 3, minutes: 90, fraction: 0.5),
            Lesson(id: "b", day: 2, number: 2),
        ])
        #expect(tally.ordered.map(\.id) == ["a", "b", "c", "d"])
        #expect(tally.left.map(\.id) == ["b", "c", "d"])
        #expect(tally.minutesLeft == 105)
        #expect(tally.next?.id == "c")
        #expect(tally.markTarget?.id == "d")
    }

    /// Same moment: the unnumbered lesson first, then by id, so two reads give the same order.
    @Test func tiesBreakOnNumberThenID() {
        let tally = CourseTally([Lesson(id: "z", day: 1, number: 1), Lesson(id: "n", day: 1), Lesson(id: "m", day: 1)])
        #expect(tally.ordered.map(\.id) == ["m", "n", "z"])
        #expect(tally.next?.id == "m")
    }

    /// A damaged position outside 0...1 is clamped, and an empty or finished course has no target.
    @Test func edges() {
        #expect(CourseTally([Lesson(id: "a", day: 1, fraction: -2)]).minutesLeft == 60)
        #expect(CourseTally([Lesson(id: "a", day: 1, fraction: 3)]).minutesLeft == 0)
        let done = CourseTally([Lesson(id: "a", day: 1, isDone: true)])
        #expect(done.next == nil && done.markTarget == nil && done.minutesLeft == 0)
        #expect(CourseTally([Lesson]()).next == nil)
    }

    /// The boundaries at 20% and 50% are inclusive; stale counts are clamped.
    @Test(arguments: [
        (0, 0, CourseProgressStatus.caughtUp), (3, 0, .caughtUp), (0, 10, .caughtUp), (-4, 10, .caughtUp),
        (20, 100, .almostCaughtUp), (21, 100, .aBitBehind), (1, 5, .almostCaughtUp),
        (50, 100, .aBitBehind), (51, 100, .behind), (1, 2, .aBitBehind), (2, 3, .behind), (99, 10, .behind),
    ])
    func status(toWatch: Int, total: Int, expected: CourseProgressStatus) {
        #expect(CourseProgressStatus.of(toWatch: toWatch, total: total) == expected)
    }

    @Test func hoursNeverZeroWhileSomethingIsLeft() {
        #expect([0, 1, 89, 90, 510].map(CourseTime.hours(fromMinutes:)) == [0, 1, 1, 2, 9])
    }
}
