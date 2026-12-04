import BeepbarCore
import Foundation

// The Watchlist page's data (issue #342, slice 3e) as plain values, so every group, order,
// count, word and empty state the page shows can be tested without a controller.
// `WatchlistScreen` maps today's controllers onto `WatchlistLesson`s (cached data only: reading
// them starts no network or disk work) and draws `WatchlistModel` with the wave 1b components.

/// One lesson of the Watchlist: a bookmarked archive lecture or a lesson added by Webex link.
nonisolated struct WatchlistLesson: Equatable, Identifiable {
    /// The study-state identity (`RecordingsStudyState.identity`): unique across courses.
    let id: String
    /// The row's title: the lecture's own title, or its kind when the teacher left it empty. A
    /// linked lesson without a title is named after Webex's recording at its first Play.
    let title: String
    /// The course the lesson belongs to (the label before the title, `.cab`).
    let courseAbbreviation: String
    let courseName: String
    /// `CoursePalette.hues` index of the course.
    let hueIndex: Int
    /// The course's place in the sidebar: lessons are listed course by course, as the sidebar lists them.
    let courseRank: Int
    /// When the lesson was recorded (a linked lesson: the day it was added, until Webex says).
    let date: Date
    /// When a lesson added by link was added; the subtitle of a linked lesson says so.
    let addedAt: Date?
    let minutes: Int?
    /// 0...1, the furthest point reached.
    let fraction: Double
    let isDone: Bool
    let isNew: Bool
    /// The lesson was added by a Webex link («Aggiunte da link»).
    let isLinked: Bool
    /// The stored state of this lesson has been read. False: the checkbox keeps its place but is
    /// hidden, because an empty box would say «not done» for a lesson the store may say is done.
    let known: Bool
    /// A click on the checkbox can be saved now (known, signed in, and no save of it in flight).
    let canEdit: Bool
    /// Gone from the archive: shown, never played.
    let unavailable: Bool
    /// Other words a search matches: the lesson kind in both languages.
    var extraSearchTerms: [String] = []

    var hasStarted: Bool { fraction > 0 && !isDone }

    /// `.row .ttl2 small` for an archive lecture: the day, preceded by «Nuova» when not seen yet.
    var subtitle: String {
        if unavailable { return tr("Non più disponibile nell’archivio", "No longer available in the archive") }
        if isLinked { return tr("Aggiunta da link Webex · ", "Added from a Webex link · ") + WatchlistFormat.day(date) }
        return (isNew && !isDone ? tr("Nuova · ", "New · ") : "") + WatchlistFormat.day(date)
    }

    /// What the search field matches: the title, the course's name and short name, the lesson kind.
    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return ([title, courseName, courseAbbreviation] + extraSearchTerms).contains { $0.localizedStandardContains(needle) }
    }

    /// The `LessonRow` for it. The checkbox follows today's Recordings table: hidden (it keeps
    /// its place) while the stored state is unknown, disabled while ticks are not allowed.
    var rowModel: LessonRowModel {
        LessonRowModel(
            id: id, title: title.isEmpty ? tr("Lezione Webex", "Webex lesson") : title, subtitle: subtitle,
            courseAbbreviation: courseAbbreviation, hueIndex: hueIndex, isDone: isDone, isNew: isNew,
            progress: hasStarted ? fraction : nil, meta: WatchlistFormat.meta(self),
            checkboxVisible: known, checkboxEnabled: known && canEdit)
    }
}

/// The three groups of the board, in this order.
nonisolated enum WatchlistGroup: Equatable, CaseIterable {
    /// Started and not done.
    case continuing
    /// Not started, or done: the rest of the archive's lessons.
    case queued
    /// Added from a Webex link, whatever their progress.
    case added

    var title: String {
        switch self {
        case .continuing: tr("Da continuare", "Continue")
        case .queued: tr("In coda", "Up next")
        case .added: tr("Aggiunte da link", "Added from links")
        }
    }

    /// Where a lesson goes. Pure, so the rule the board's prototype uses is tested.
    static func of(_ lesson: WatchlistLesson) -> WatchlistGroup {
        if lesson.isLinked { return .added }
        return lesson.hasStarted ? .continuing : .queued
    }
}

nonisolated struct WatchlistSection: Equatable, Identifiable {
    var id: WatchlistGroup { group }
    let group: WatchlistGroup
    let rows: [WatchlistLesson]
    /// `.grp span`: how many lessons the group holds.
    var note: String { "\(rows.count)" }
}

/// Why the list is empty, when it is.
nonisolated enum WatchlistEmpty: Equatable {
    /// Nothing bookmarked and nothing added: an invitation to add.
    case nothingSaved
    /// Something is saved but the search matches none of it.
    case noMatches(query: String)
}

/// The whole page.
nonisolated struct WatchlistModel: Equatable {
    let sections: [WatchlistSection]
    /// Every lesson of the Watchlist, whatever the search: the sidebar's «5» and the window subtitle.
    let total: Int
    let empty: WatchlistEmpty?

    var shown: Int { sections.reduce(0) { $0 + $1.rows.count } }
    var rows: [WatchlistLesson] { sections.flatMap(\.rows) }

    /// «5 lezioni»: the window's subtitle (`.tbtitle small`).
    var subtitle: String { WatchlistFormat.count(total) }

    /// Groups, orders and filters. A group with no lessons is not drawn. Within a group lessons
    /// run course by course in the sidebar's order, oldest first (the order one watches them in);
    /// a tie falls back to the title and the id so the list never reshuffles between two drawings.
    static func make(lessons: [WatchlistLesson], query: String) -> WatchlistModel {
        let ordered = lessons.sorted {
            ($0.courseRank, $0.date, $0.title, $0.id) < ($1.courseRank, $1.date, $1.title, $1.id)
        }
        let matching = ordered.filter { $0.matches(query) }
        let sections = WatchlistGroup.allCases.compactMap { group -> WatchlistSection? in
            let rows = matching.filter { WatchlistGroup.of($0) == group }
            return rows.isEmpty ? nil : WatchlistSection(group: group, rows: rows)
        }
        let empty: WatchlistEmpty? = lessons.isEmpty ? .nothingSaved
            : matching.isEmpty ? .noMatches(query: query.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
        return WatchlistModel(sections: sections, total: lessons.count, empty: empty)
    }
}

/// The page's words, from the values. Never cached: a language switch changes them.
nonisolated enum WatchlistFormat {
    /// «5 lezioni», «1 lezione».
    static func count(_ number: Int) -> String {
        number == 1 ? tr("1 lezione", "1 lesson") : tr("\(number) lezioni", "\(number) lessons")
    }

    /// «gio 29 ott»: the weekday, the day and the month, in the app's language (`fmtDay`).
    static func day(_ date: Date, calendar: Calendar = .current) -> String {
        Date.FormatStyle(timeZone: calendar.timeZone).weekday(.abbreviated).day().month(.abbreviated)
            .locale(BeepbarStyle.locale).format(date)
    }

    /// «36 min», «1 h 31», «1 h 08»: minutes as the page writes them. Under an hour just minutes.
    static func duration(minutes: Int) -> String {
        guard minutes >= 60 else { return tr("\(minutes) min", "\(minutes) min") }
        return "\(minutes / 60) h " + String(format: "%02d", minutes % 60)
    }

    /// The right-hand text of a row: what is left for a lesson in progress («36 min rimasti»), else
    /// its length; empty while the length is not known (a linked lesson before its first Play).
    static func meta(_ lesson: WatchlistLesson) -> String {
        guard let minutes = lesson.minutes, minutes > 0 else { return "" }
        guard lesson.hasStarted else { return duration(minutes: minutes) }
        let left = max(1, Int((Double(minutes) * (1 - min(max(lesson.fraction, 0), 1))).rounded()))
        return tr("\(duration(minutes: left)) rimasti", "\(duration(minutes: left)) left")
    }
}

/// The «Aggiungi» sheet's rules, apart from the view: what the button needs and how today's
/// store answers read to the student.
nonisolated enum AddWebexForm {
    /// The button waits for a link: only the link is needed, the title and the course are optional.
    static func canSubmit(link: String) -> Bool {
        !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The line under the form when the store refused the link (`ManualLessonFailure.message`):
    /// «link non valido», «già nella watchlist», «non modificabile», «salvataggio non riuscito».
    @MainActor static func problem(for result: Result<Void, RecordingsController.ManualLessonFailure>) -> String? {
        if case .failure(let failure) = result { return failure.message.text }
        return nil
    }
}
