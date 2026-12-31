import BeepbarCore
import SwiftUI

/// How far behind a course is, with its words and colours. The rule that picks the case is Core's
/// (`CourseProgressStatus.of`), shared with the engine's read models (#918). The state is always
/// shown as a dot plus its word, never as a colour alone, and never in the course colour (colour is
/// identity, status is this).
typealias ProgressStatus = CourseProgressStatus

nonisolated extension CourseProgressStatus {
    var word: String {
        switch self {
        case .caughtUp: tr("In pari", "Caught up")
        case .almostCaughtUp: tr("Quasi in pari", "Almost caught up")
        case .aBitBehind: tr("Un po' indietro", "A bit behind")
        case .behind: tr("Indietro", "Behind")
        }
    }

    /// The dot colour: green for the first two (the prototype uses green for «Quasi in pari» too),
    /// amber, red.
    var dot: ColorToken {
        switch self {
        case .caughtUp, .almostCaughtUp: BeepbarStyle.Tokens.ok
        case .aBitBehind: BeepbarStyle.Tokens.warn
        case .behind: BeepbarStyle.Tokens.bad
        }
    }

    /// The word's colour where it appears as text (`MenuHistogram`'s `text`).
    var ink: ColorToken {
        switch self {
        case .caughtUp, .almostCaughtUp: BeepbarStyle.Tokens.okInk
        case .aBitBehind: BeepbarStyle.Tokens.warnInk
        case .behind: BeepbarStyle.Tokens.badInk
        }
    }
}

/// What one lesson contributes to a progress bar or pie.
nonisolated struct LessonProgress: Equatable, Sendable {
    /// 0...1: how much of the lesson was watched.
    var watched: Double
    /// A lesson new since the student last looked: a blue outline on its bar.
    var isNew = false

    var isDone: Bool { watched >= 1 }
    var isStarted: Bool { watched > 0 && watched < 1 }

    /// The bar's fill height, 0...1. Any progress shows at least 14% so a started lesson is
    /// visible (a half bar means started); an unwatched lesson stays empty.
    var barFill: Double { watched <= 0 ? 0 : min(1, max(watched, 0.14)) }
}

extension Array where Element == LessonProgress {
    /// Lessons not yet watched to the end: the number the status word is based on.
    var toWatch: Int { filter { !$0.isDone }.count }
    var status: ProgressStatus { ProgressStatus.of(toWatch: toWatch, total: count) }
    /// Fraction of the whole course watched, partial lessons counted in part (the pie).
    var watchedFraction: Double {
        isEmpty ? 0 : reduce(0) { $0 + Swift.min(1, Swift.max(0, $1.watched)) } / Double(count)
    }
}
