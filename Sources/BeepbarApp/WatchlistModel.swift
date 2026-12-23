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
    /// 0...1, the last position.
    let fraction: Double
    /// The saved position, without the playing session's: the page's total follows this, so it
    /// changes when a position is saved and not on every playback tick. Nil: same as `fraction`.
    var savedFraction: Double? = nil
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
            checkboxVisible: known, checkboxEnabled: known && canEdit,
            courseAccessibilityName: courseName.isEmpty || courseName == courseAbbreviation
                ? courseAbbreviation : "\(courseAbbreviation), \(courseName)")
    }
}

/// The three groups of the board, in this order.
nonisolated enum WatchlistGroup: Equatable, CaseIterable {
    /// Started and not done.
    case continuing
    /// Not started, or done (a lesson bookmarked after it was watched): the rest of the archive's lessons.
    case queued
    /// Added from a Webex link, whatever their progress.
    case added

    /// The id kept in `RecordingsController.collapsedWatchlistSections`: the same set today's page
    /// stores its collapsed course sections in (in memory, cleared when the account changes), so a
    /// collapsed group follows the same lifetime and identity rules. Course ids are numbers, so a
    /// group key never clashes with one.
    var key: String {
        switch self {
        case .continuing: "group-continuing"
        case .queued: "group-queued"
        case .added: "group-added"
        }
    }

    var title: String {
        switch self {
        case .continuing: tr("Da continuare", "Continue watching")
        case .queued: tr("In coda", "Up next")
        case .added: tr("Aggiunte da link", "Added from a link")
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
    /// The rows drawn: none while the group is collapsed.
    let rows: [WatchlistLesson]
    /// How many lessons the group holds, collapsed or not, done ones included: every bookmark is a
    /// row (see `WatchlistModel.make`), so the header, the page's subtitle and the sidebar agree.
    let count: Int
    let isCollapsed: Bool
    /// `.grp span`: how many lessons the group holds.
    var note: String { "\(count)" }
}

/// The date order inside each course, as today's Date column: newest first until the student
/// chooses otherwise. Today it is the page's own state (not stored), so it is again here.
nonisolated enum WatchlistSort: Equatable {
    case newestFirst, oldestFirst
    static let `default` = WatchlistSort.newestFirst
}

/// What the arrow keys and Return do on the list, as decisions apart from the view (today's table
/// selects with the arrows and plays with Return).
nonisolated enum WatchlistKeyboard {
    enum Step { case up, down }

    /// The row selected after an arrow key, over the rows drawn (collapsed ones are not in `ids`).
    /// Nothing selected: down picks the first, up the last. The ends stop, they do not wrap. A
    /// selection no longer drawn counts as none.
    static func move(_ selection: String?, _ step: Step, in ids: [String]) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let selection, let index = ids.firstIndex(of: selection) else { return step == .down ? ids.first : ids.last }
        return ids[min(max(index + (step == .down ? 1 : -1), 0), ids.count - 1)]
    }

    /// What Return plays: the selected row, if it is drawn and still in the archive.
    static func playTarget(_ selection: String?, in rows: [WatchlistLesson]) -> String? {
        rows.first { $0.id == selection && !$0.unavailable }?.id
    }
}

/// What a click on a Watchlist row's checkbox does, apart from the view.
nonisolated enum WatchlistTick: Equatable {
    /// Not done and the lesson can be taken off the list: it is marked done and its bookmark is
    /// removed after the save, so it strikes through, closes and stays gone after a relaunch.
    /// Undo puts both back.
    case doneAndRemove
    /// Not done, but the lesson cannot leave (a lesson added by link with no course in the sidebar
    /// is the Watchlist's only copy of it): it is marked done and stays, ticked.
    case doneAndStay
    /// Already done (bookmarked after it was watched, or done elsewhere): the click un-ticks it, as
    /// in every other list; it stays on the Watchlist.
    case undo

    static func of(_ lesson: WatchlistLesson, removable: Bool) -> WatchlistTick {
        if lesson.isDone { return .undo }
        return removable ? .doneAndRemove : .doneAndStay
    }
}

/// The rows the pane keeps on screen for their strike-and-close after a tick took them off the
/// Watchlist (`LessonCompletionPresentation`'s `completed`).
nonisolated enum WatchlistLeaving {
    /// What is still leaving once the model holds `rows`: a lesson the model lists again (Undo, or
    /// bookmarked again from elsewhere) is back, never leaving, or it would be hidden while listed.
    static func pending(_ leaving: Set<String>, rows: [WatchlistLesson]) -> Set<String> {
        guard !leaving.isEmpty else { return leaving }
        return leaving.subtracting(rows.map(\.id))
    }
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
    /// Formatted row text belongs to this language-scoped projection, not selection redraws.
    var rowModels: [String: LessonRowModel] = [:]
    var visibleIDs: [String] = []
    /// What is left to watch over every lesson of the Watchlist, whatever the search.
    var remaining = RemainingWatchTime()

    /// Lessons drawn (a collapsed group draws none).
    var shown: Int { sections.reduce(0) { $0 + $1.rows.count } }
    var rows: [WatchlistLesson] { sections.flatMap(\.rows) }

    /// «5 lezioni · ~14 h»: the window's subtitle (`.tbtitle small`), with the time left to watch.
    var subtitle: String {
        [WatchlistFormat.count(total), remaining.text?.text].compactMap { $0 }.joined(separator: " · ")
    }

    /// Done lessons and those gone from the archive (they can't be played) add nothing. A lesson
    /// whose saved progress hasn't been read counts as unknown, never as not started.
    static func remainingTime(_ lessons: [WatchlistLesson]) -> RemainingWatchTime {
        var result = RemainingWatchTime()
        for lesson in lessons where !lesson.isDone && !lesson.unavailable {
            result.add(minutes: lesson.minutes.flatMap { $0 > 0 ? $0 : nil },
                       watched: lesson.known ? lesson.savedFraction ?? lesson.fraction : nil)
        }
        return result
    }

    /// Groups, orders and filters. A group with no lessons is not drawn. Within a group lessons
    /// run course by course in the sidebar's order, by date in `sort`'s direction (today's default:
    /// newest first); a tie falls back to the title and the id so the list never reshuffles.
    /// `collapsed` holds `WatchlistGroup.key`s: such a group keeps its header and count but draws no
    /// rows, except while searching (as today, a search must show what it finds).
    static func make(lessons: [WatchlistLesson], query: String, sort: WatchlistSort = .default, collapsed: Set<String> = []) -> WatchlistModel {
        let ordered = lessons.sorted { a, b in
            if a.courseRank != b.courseRank { return a.courseRank < b.courseRank }
            if a.date != b.date { return sort == .newestFirst ? a.date > b.date : a.date < b.date }
            return (a.title, a.id) < (b.title, b.id)
        }
        let matching = ordered.filter { $0.matches(query) }
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Every lesson given is a row, done or not. Being on the Watchlist is the bookmark (or a
        // linked lesson's own flag), never the progress: a lesson bookmarked after it was watched,
        // or watched to its end from the Lecture page, stays listed with its tick until the student
        // takes it off. Ticking a row *on this page* is what takes it off (spec 02: «checking a
        // lesson removes it from the watchlist»): the page removes the bookmark with the tick
        // (`WatchlistTick`), so the row leaves because it is no longer given here.
        // Filtering done lessons out at this point was the «Your watchlist is empty» bug of 6 Dec
        // 2026: every bookmark of an already-watched lesson was saved but never drawn, and a
        // Watchlist of watched lessons read as empty.
        let sections = WatchlistGroup.allCases.compactMap { group -> WatchlistSection? in
            let rows = matching.filter { WatchlistGroup.of($0) == group }
            guard !rows.isEmpty else { return nil }
            let hidden = !searching && collapsed.contains(group.key)
            return WatchlistSection(group: group, rows: hidden ? [] : rows, count: rows.count, isCollapsed: hidden)
        }
        // Empty only when nothing is on the Watchlist; a search that matches nothing says so.
        let empty: WatchlistEmpty? = lessons.isEmpty ? .nothingSaved
            : matching.isEmpty ? .noMatches(query: query.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
        var result = WatchlistModel(sections: sections, total: lessons.count, empty: empty)
        result.rowModels = Dictionary(sections.flatMap(\.rows).map { ($0.id, $0.rowModel) }, uniquingKeysWith: { first, _ in first })
        result.visibleIDs = sections.flatMap(\.rows).map(\.id)
        result.remaining = remainingTime(lessons)
        return result
    }
}

/// The page's words, from the values. Never cached: a language switch changes them.
nonisolated enum WatchlistFormat {
    /// «5 lezioni», «1 lezione».
    static func count(_ number: Int) -> String {
        number == 1 ? tr("1 lezione", "1 lesson") : tr("\(number) lezioni", "\(number) lessons")
    }

    /// «gio 29 ott»: the weekday, the day and the month, in the app's language (`fmtDay`).
    static func day(_ date: Date, calendar: Calendar = PreviewClock.calendar) -> String {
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
    /// Kept as `BilingualText`, never resolved here: the sheet stores it and resolves at render, so
    /// an error on screen follows a language switch.
    static func problem(for result: Result<Void, RecordingsController.ManualLessonFailure>) -> BilingualText? {
        if case .failure(let failure) = result { return failure.message }
        return nil
    }
}

/// The sheet's state and its one action, apart from the view: what is typed, the refusal on screen
/// and what a submit does. The view holds one in `@State` and only draws it.
nonisolated struct AddWebexFlow {
    var link: String
    var title = ""
    var course: Int64?
    /// The store's refusal, unresolved (see `AddWebexForm.problem`).
    private(set) var problem: BilingualText?

    init(link: String = "", course: Int64? = nil) { self.link = link; self.course = course }

    var canSubmit: Bool { AddWebexForm.canSubmit(link: link) }

    /// Editing the link or the course makes the old refusal stale.
    mutating func edited() { problem = nil }

    /// Calls the store once; true when the sheet should close. A refusal stays on screen with the
    /// typed values kept; a blank link never reaches the store.
    mutating func submit(_ add: (String, String, Int64?) -> Result<Void, RecordingsController.ManualLessonFailure>) -> Bool {
        guard canSubmit else { return false }
        let result = add(link, title, course)
        problem = AddWebexForm.problem(for: result)
        if case .success = result { return true }
        return false
    }
}
