import BeepbarCore
import SwiftUI

/// How far behind a course is, from the share of its lessons still to watch (`MenuHistogram`
/// board, spec section 2). The state is always shown as a dot plus its word, never as a colour
/// alone, and never in the course colour (colour is identity, status is this).
nonisolated enum ProgressStatus: Equatable, Sendable, CaseIterable {
    /// Nothing left to watch. The prototype says «In pari»; with no lessons at all there is
    /// nothing to be behind on, so it reads the same.
    case caughtUp
    /// Up to 20% of the lessons left.
    case almostCaughtUp
    /// 21% to 50% left.
    case aBitBehind
    /// More than 50% left.
    case behind

    /// The status for `toWatch` lessons still to watch out of `total`.
    ///
    /// Integer arithmetic on purpose: with percentages rounded or computed in floating point,
    /// 1 of 5 (exactly 20%) or 1 of 2 (exactly 50%) could land on the wrong side of a boundary.
    /// A value outside 0...total (a stale count) is clamped rather than trusted.
    static func status(toWatch: Int, total: Int) -> ProgressStatus {
        guard total > 0 else { return .caughtUp }
        let left = min(max(toWatch, 0), total)
        if left == 0 { return .caughtUp }
        if left * 100 <= 20 * total { return .almostCaughtUp }
        if left * 100 <= 50 * total { return .aBitBehind }
        return .behind
    }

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
    var status: ProgressStatus { ProgressStatus.status(toWatch: toWatch, total: count) }
    /// Fraction of the whole course watched, partial lessons counted in part (the pie).
    var watchedFraction: Double {
        isEmpty ? 0 : reduce(0) { $0 + Swift.min(1, Swift.max(0, $1.watched)) } / Double(count)
    }
}
