import SwiftUI
import BeepbarCore

// Shared presentation values used by the new Lessons and Watchlist panes.
// This file contains no legacy table or table cells.

// MARK: - Pure rules

extension RecordingsPresentation {
    /// The lesson kind as the table's Type column writes it, in both languages. Recman's own kinds
    /// are Italian words ("Lezione", "Laboratorio", "Esercitazione") and a lesson added by link is
    /// "Webex"; the English forms are accepted too, so a kind that already is English isn't
    /// translated back. Anything else is shown as Recman wrote it (the new kind of a future term
    /// is better read raw than hidden), and an empty kind stays empty.
    nonisolated static func kindLabel(_ kind: String) -> BilingualText {
        let names = RecmanPresentation.kindNames(kind)
        return BilingualText(names.italian, names.english)
    }

    /// What the Progress column draws. The view renders this and decides nothing.
    enum ProgressDisplay: Equatable, Sendable {
        /// The stored state isn't loaded for this lesson (a Watchlist row offline, signed out or
        /// loading): nothing is drawn, so the column never claims "—" for a lecture that may be done.
        case unknown
        /// Nothing watched yet: an em dash.
        case notStarted
        /// Started and not done: a bar at `fraction` and the whole `percent` (1...99).
        case partial(fraction: Double, percent: Int)
        /// Done, watched or attended in person (ticking at 0 % completes it).
        case watched
        /// The lesson is gone from the archive: it can't be watched whatever was saved.
        case unavailable
    }

    /// Chooses the progress display. Unavailable wins over everything saved; then an unknown state;
    /// then done (whatever the furthest point); otherwise by the whole percent `WatchRow` shows:
    /// below 1 % is still "not started" (a bar and "0%" would claim progress the row can't read).
    nonisolated static func progressDisplay(_ watch: WatchRow, unavailable: Bool) -> ProgressDisplay {
        if unavailable { return .unavailable }
        guard watch.known else { return .unknown }
        if watch.completed { return .watched }
        let percent = watch.percent
        return percent == 0 ? .notStarted : .partial(fraction: watch.barValue ?? 0, percent: percent)
    }

    /// "Thu 19 Nov, 10:30", with the year ("Thu 19 Nov 2025, 10:30") only when it isn't the
    /// current one. A verbatim pattern, so the order and the 24-hour time are the same in both
    /// languages (the locale only supplies the names); the pieces are the spec's, not the locale's.
    nonisolated static func dateText(_ date: Date, now: Date, calendar: Calendar, locale: Locale, compact: Bool = false) -> String {
        if compact {
            // The narrow-column form, without the weekday: "19 Nov, 10:30". Another year's date
            // would not fit 86 pt with its time, so it drops the time instead of being clipped:
            // "4 Dec 2025".
            let withYear = calendar.component(.year, from: date) != calendar.component(.year, from: now)
            let format: Date.FormatString = withYear
                ? "\(day: .defaultDigits) \(month: .abbreviated) \(year: .defaultDigits)"
                : "\(day: .defaultDigits) \(month: .abbreviated), \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
            return date.formatted(Date.VerbatimFormatStyle(format: format, locale: locale, timeZone: calendar.timeZone, calendar: calendar))
        }
        let withYear = calendar.component(.year, from: date) != calendar.component(.year, from: now)
        let format: Date.FormatString = withYear
            ? "\(weekday: .abbreviated) \(day: .defaultDigits) \(month: .abbreviated) \(year: .defaultDigits), \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
            : "\(weekday: .abbreviated) \(day: .defaultDigits) \(month: .abbreviated), \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
        return date.formatted(Date.VerbatimFormatStyle(format: format, locale: locale, timeZone: calendar.timeZone, calendar: calendar))
    }

    /// The Length column: "1 h 42 min" from Recman's "102 min"; a duration that doesn't parse is
    /// shown as it is, and a lesson added by link has none (empty).
    nonisolated static func lengthText(duration: String) -> String {
        RecmanRecording.minutes(inDuration: duration).map { RecmanPresentation.durationText(minutes: $0) } ?? duration
    }

    /// The week section's left header, "Week of 16 November" / "Settimana del 16 novembre", with the
    /// year when it isn't the current one. `start` is the week's first day.
    nonisolated static func weekHeader(start: Date, now: Date, calendar: Calendar) -> BilingualText {
        let withYear = calendar.component(.year, from: start) != calendar.component(.year, from: now)
        func date(_ locale: Locale) -> String {
            let format: Date.FormatString = withYear ? "\(day: .defaultDigits) \(month: .wide) \(year: .defaultDigits)" : "\(day: .defaultDigits) \(month: .wide)"
            return start.formatted(Date.VerbatimFormatStyle(format: format, locale: locale, timeZone: calendar.timeZone, calendar: calendar))
        }
        return BilingualText("Settimana del \(date(AppLanguage.italian.locale))", "Week of \(date(AppLanguage.english.locale))")
    }

    /// The section header's right side: "2 recordings · 3 h 31 min". The length is left out when no
    /// duration of the section parses (linked lessons have none).
    nonisolated static func sectionSummary(count: Int, minutes: Int) -> BilingualText {
        let base = recordingCount(count)
        guard minutes > 0 else { return base }
        let length = RecmanPresentation.durationText(minutes: minutes)
        return BilingualText("\(base.italian) · \(length)", "\(base.english) · \(length)")
    }
}

// MARK: - Section layout

/// One week (or one course, in the Watchlist) of the table, its header already written. Built by
/// the pages through a `DerivedValueCache`, never in a view body that a progress tick reaches.
struct RecordingsTableSection<Value: Identifiable & Equatable>: Identifiable, Equatable {
    let id: String
    let header: RecordingsTableHeader
    let rows: [Value]
}

/// A section header's two texts, written once per layout (a calendar lookup and a date format each).
struct RecordingsTableHeader: Equatable {
    let title: String
    let summary: String
}

extension RecordingsPresentation {
    /// The course's week sections as table sections: "Week of …" and the section's own count and
    /// length on the header. `ascending` (the Date column's sort) reverses the weeks and the rows
    /// of each week; the default is newest first, as `weekSections` delivers.
    nonisolated static func courseTableSections(_ sections: [WeekSection], ascending: Bool, now: Date, calendar: Calendar) -> [RecordingsTableSection<RecmanRecording>] {
        let built = sections.compactMap { section -> RecordingsTableSection<RecmanRecording>? in
            guard let first = section.recordings.first,
                  let start = calendar.dateInterval(of: .weekOfYear, for: first.recordedAt)?.start else { return nil }
            let title = weekHeader(start: start, now: now, calendar: calendar).text
            let minutes = section.recordings.compactMap { minutes($0.duration) }.reduce(0, +)
            let summary = sectionSummary(count: section.recordings.count, minutes: minutes).text
            return RecordingsTableSection(id: "week-\(start.timeIntervalSince1970)", header: RecordingsTableHeader(title: title, summary: summary),
                                          rows: ascending ? section.recordings.reversed() : section.recordings)
        }
        return ascending ? built.reversed() : built
    }
}

extension RecordingsPresentation {
    /// Use the same whitespace rule as Watchlist filtering.
    nonisolated static func isSearching(_ query: String) -> Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Keep section summaries intact while hiding rows, except during search.
    nonisolated static func visibleWatchlistSections<Value>(_ sections: [RecordingsTableSection<Value>], collapsed: Set<String>, query: String) -> [RecordingsTableSection<Value>] {
        guard !isSearching(query), !collapsed.isEmpty else { return sections }
        return sections.map { section in
            collapsed.contains(section.id) ? RecordingsTableSection(id: section.id, header: section.header, rows: []) : section
        }
    }

    /// Drop a selection when filtering or restoring a collapsed section hides its row.
    nonisolated static func visibleSelection<Value>(_ selection: String?, in sections: [RecordingsTableSection<Value>]) -> String? where Value.ID == String {
        guard let selection, sections.contains(where: { $0.rows.contains(where: { $0.id == selection }) }) else { return nil }
        return selection
    }

    /// The Watchlist's sections (one per course, from `watchlistSections`) as table sections, each
    /// header carrying the course's name, count and length. `ascending` reverses the rows of each
    /// course; the courses keep their order.
    nonisolated static func watchlistTableSections(_ sections: [RecordingsStudyState.WatchlistSection], ascending: Bool) -> [RecordingsTableSection<RecordingsStudyState.Bookmark>] {
        sections.map { section in
            let minutes = section.bookmarks.compactMap { minutes($0.recording.duration) }.reduce(0, +)
            return RecordingsTableSection(id: "\(section.id)",
                                          header: RecordingsTableHeader(title: section.title, summary: sectionSummary(count: section.bookmarks.count, minutes: minutes).text),
                                          rows: ascending ? section.bookmarks.reversed() : section.bookmarks)
        }
    }
}

// MARK: - Row value

/// What one table row shows and does, as a plain value: the cells draw from it and the probes hand
/// it over. `Equatable` on purpose (see `WatchProgressReader`): `==` compares every value a cell
/// shows and ignores `actions`. Invariant: the actions capture only the controller (one per
/// page), `recording`, `watchlistCourseName` and the page's delete-request state, all compared or
/// constant, so a cell skipped as equal can never hold an action aimed at another recording or
/// course name. Add any new captured value as a compared field.
struct RecordingRow: Equatable {
    /// What the row's controls do. Closures, so the cells need no controller and tests can host them.
    struct Actions {
        let toggleWatchlist: () -> Void
        let play: () -> Void
        /// Ticks (true) or un-ticks the lecture: `RecordingsController.setDone`.
        let setDone: (Bool) -> Void
        /// The context menu's items (`RecordingsPresentation.menuEntries`). Defaults keep hosts
        /// that don't exercise the menu short.
        var openInBrowser: () -> Void = {}
        var copyLink: () -> Void = {}
        /// Asks to delete a linked lesson; the page confirms before anything is removed.
        var requestDelete: () -> Void = {}

        func perform(_ item: RecordingsPresentation.RecordingMenuItem) {
            switch item {
            case .openInBrowser: openInBrowser()
            case .copyLink: copyLink()
            case .addToWatchlist, .removeFromWatchlist: toggleWatchlist()
            case .deleteLesson: requestDelete()
            }
        }
    }

    let recording: RecmanRecording
    let number: Int?
    let isNew: Bool
    let isOpening: Bool
    let isWatchlisted: Bool
    let canEdit: Bool
    let canPlay: Bool
    /// "Open in browser" and "Copy link" can be used (compared: it enables the menu's items).
    var canUseLinks = false
    var canToggleLinkedBookmark = false
    var courseName: String? = nil
    var unavailable = false
    /// The row is the table's selection: its Title cell shows Play instead of the new-lesson dot.
    var isSelected = false
    /// The course name a bookmark made from this row stores (the page's name in a course list,
    /// the bookmark's own in the Watchlist). Captured by `actions.toggleWatchlist`.
    let watchlistCourseName: String
    let watch: RecordingsPresentation.WatchRow
    let actions: Actions

    nonisolated static func == (lhs: RecordingRow, rhs: RecordingRow) -> Bool {
        lhs.recording == rhs.recording && lhs.number == rhs.number && lhs.isNew == rhs.isNew
            && lhs.isOpening == rhs.isOpening && lhs.isWatchlisted == rhs.isWatchlisted
            && lhs.canEdit == rhs.canEdit && lhs.canPlay == rhs.canPlay && lhs.canUseLinks == rhs.canUseLinks && lhs.courseName == rhs.courseName
            && lhs.unavailable == rhs.unavailable && lhs.isSelected == rhs.isSelected && lhs.watchlistCourseName == rhs.watchlistCourseName
            && lhs.canToggleLinkedBookmark == rhs.canToggleLinkedBookmark
            && lhs.watch == rhs.watch
    }

    /// The checkbox's binding: reads the committed value only (`WatchRow.isOn`, no optimistic
    /// flip) and forwards exactly the value the student asked for.
    @MainActor static func doneBinding(watch: RecordingsPresentation.WatchRow, setDone: @escaping @MainActor (Bool) -> Void) -> Binding<Bool> {
        Binding(get: { watch.isOn }, set: { setDone($0) })
    }

    /// VoiceOver's label of the bookmark button. It names the lecture, like Play's label, so a
    /// VoiceOver user moving between rows knows which lecture the button adds or removes (#196);
    /// the tooltip stays short because the row is next to it on screen.
    static func watchlistAccessibilityLabel(isWatchlisted: Bool, title: String) -> BilingualText {
        isWatchlisted ? BilingualText("Rimuovi \(title) dalla watchlist", "Remove \(title) from watchlist")
            : BilingualText("Aggiungi \(title) alla watchlist", "Add \(title) to watchlist")
    }

    /// Keep a linked lesson reachable when it has no visible course to return to.
    enum BookmarkSlot: Equatable { case toggle, pinned }

    static func bookmarkSlot(for recording: RecmanRecording, canToggleLinkedBookmark: Bool = false) -> BookmarkSlot {
        ManualWebexLesson.isManual(recording) && !canToggleLinkedBookmark ? .pinned : .toggle
    }

    static func watchlistSymbol(for recording: RecmanRecording, isWatchlisted: Bool, canToggleLinkedBookmark: Bool = false) -> String {
        isWatchlisted || bookmarkSlot(for: recording, canToggleLinkedBookmark: canToggleLinkedBookmark) == .pinned ? "bookmark.fill" : "bookmark"
    }

    static let pinnedBookmarkHelp = BilingualText("Questa lezione non ha un corso visibile e resta nella watchlist", "This lesson has no visible course and stays in the Watchlist")

    /// The Title cell's tooltip: the full title (the cell truncates) and, for an archive lesson, its
    /// number on a second line. The number has no column of its own.
    static func titleHelp(title: String, number: Int?) -> String { number.map { "\(title)\n#\($0)" } ?? title }

    var title: String { RecordingsPresentation.title(recording) }
    var progressDisplay: RecordingsPresentation.ProgressDisplay { RecordingsPresentation.progressDisplay(watch, unavailable: unavailable) }
}

/// Builds each row's `RecordingRow` once per render of the table: the columns of a row ask for it
/// seven times, and building it reads the progress copy and the controller. A cache, not state: a
/// new one comes with every render of the table's closure, so it never outlives the values it read.
@MainActor final class RecordingRowMemo<Value: RecordingsTableValue> {
    private let make: (Value) -> RecordingRow
    private var rows: [String: RecordingRow] = [:]

    init(_ make: @escaping (Value) -> RecordingRow) { self.make = make }

    func row(_ value: Value) -> RecordingRow {
        if let row = rows[value.id] { return row }
        let row = make(value)
        rows[value.id] = row
        return row
    }
}

/// A table row's value: a course's recording, or a Watchlist bookmark.
protocol RecordingsTableValue: Identifiable, Equatable where ID == String {
    var recording: RecmanRecording { get }
}

extension RecordingsTableValue {
    /// The Date column's sort key.
    var recordedAt: Date { recording.recordedAt }
}

extension RecmanRecording: RecordingsTableValue {
    var recording: RecmanRecording { self }
}

extension RecordingsStudyState.Bookmark: RecordingsTableValue {}

/// The clock and calendar the table writes dates with, taken once per render of the page.
struct RecordingsTableContext {
    let now: Date
    let calendar: Calendar
    let locale: Locale

    /// What a date's text depends on besides the date: the year of `now` (the year is written only
    /// when it differs), the zone and the locale.
    struct FormatKey: Equatable {
        let year: Int
        let timeZone: String
        let locale: String
    }
    var formatKey: FormatKey { FormatKey(year: calendar.component(.year, from: now), timeZone: calendar.timeZone.identifier, locale: locale.identifier) }

    init(now: Date = PreviewClock.now, timeZone: TimeZone = PreviewClock.calendar.timeZone, locale: Locale = BeepbarStyle.locale) {
        self.now = now
        calendar = RecmanPresentation.calendar(timeZone: timeZone)
        self.locale = locale
    }
}

/// The slim inline strip above the table: one line of text, an optional action, no card. For the
/// sign-in invitation, a failed listing, a refused opening and the archive's note.
struct RecordingsBanner<Accessory: View>: View {
    let text: String
    var systemImage = "exclamationmark.triangle"
    var tint: Color = .orange
    @ViewBuilder var accessory: Accessory

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: systemImage).foregroundStyle(tint)
                // No line limit: a long message wraps in full, never truncated (no vertical `fixedSize` in detail content).
                Text(text).font(.callout)
                Spacer(minLength: 8)
                accessory
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            Divider()
        }
    }
}

extension RecordingsBanner where Accessory == EmptyView {
    init(text: String, systemImage: String = "exclamationmark.triangle", tint: Color = .orange) {
        self.init(text: text, systemImage: systemImage, tint: tint) { EmptyView() }
    }
}
