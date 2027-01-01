import Foundation

/// How far behind a course is, from the share of its lessons still to watch. The raw value is what
/// the read models carry (`status`), so renaming a case changes the contract.
public enum CourseProgressStatus: String, Sendable, CaseIterable {
    /// Nothing left to watch, or no lessons at all.
    case caughtUp
    /// Up to 20% of the lessons left.
    case almostCaughtUp
    /// 21% to 50% left.
    case aBitBehind
    /// More than 50% left.
    case behind

    /// Integer arithmetic on purpose: with percentages rounded or computed in floating point,
    /// 1 of 5 (exactly 20%) or 1 of 2 (exactly 50%) could land on the wrong side of a boundary.
    /// A value outside 0...total (a stale count) is clamped rather than trusted.
    public static func of(toWatch: Int, total: Int) -> Self {
        guard total > 0 else { return .caughtUp }
        let left = min(max(toWatch, 0), total)
        if left == 0 { return .caughtUp }
        if left * 100 <= 20 * total { return .almostCaughtUp }
        if left * 100 <= 50 * total { return .aBitBehind }
        return .behind
    }
}

/// What a lesson must say to be counted. The engine's read models and the Mac's Home and course
/// page each have their own lesson type.
/// `SendableMetatype`: `CourseTally` hands its generic `precedes` to `sorted(by:)`, which captures the
/// lesson's type; without it a clean build of Core warns (#918). The values need not be `Sendable`.
public protocol CountedLesson: SendableMetatype {
    var id: String { get }
    var date: Date { get }
    var number: Int? { get }
    var minutes: Int? { get }
    /// 0...1, the last position.
    var fraction: Double { get }
    var isDone: Bool { get }
}

/// The counts of one course's lessons. One rule for every page (#918): Home and the course page
/// each wrote them on both the Mac and the engine, four copies that could drift. What stays with
/// the callers is what differs on purpose: search, `excluding`, layout, the saved summary that
/// stands in while a list is not loaded, and whether an unread state hides the numbers.
public struct CourseTally<Lesson: CountedLesson> {
    /// Oldest first.
    public let ordered: [Lesson]
    /// The lessons not done, in the same order.
    public let left: [Lesson]
    /// What is left to watch: a lesson in progress counts its remainder.
    public let minutesLeft: Int
    /// What play resumes or starts: the oldest lesson in progress, else the oldest left.
    public let next: Lesson?
    /// What «In aula» marks: the most recent lesson not done.
    public let markTarget: Lesson?

    public init(_ lessons: [Lesson]) {
        ordered = lessons.sorted(by: Self.precedes)
        left = ordered.filter { !$0.isDone }
        minutesLeft = left.reduce(0) { $0 + Int((Double($1.minutes ?? 0) * (1 - min(max($1.fraction, 0), 1))).rounded()) }
        next = left.first { $0.fraction > 0 } ?? left.first
        markTarget = left.last
    }

    /// The order of a course's lessons. The id breaks ties, so two lessons of the same moment
    /// (one of them added by hand, without a number) never swap between two reads.
    public static func precedes(_ a: Lesson, _ b: Lesson) -> Bool {
        (a.date, a.number ?? 0, a.id) < (b.date, b.number ?? 0, b.id)
    }
}

public enum CourseTime {
    /// Minutes as the pages write hours: rounded, never 0 while something is left.
    public static func hours(fromMinutes minutes: Int) -> Int {
        minutes <= 0 ? 0 : max(1, Int((Double(minutes) / 60).rounded()))
    }
}
