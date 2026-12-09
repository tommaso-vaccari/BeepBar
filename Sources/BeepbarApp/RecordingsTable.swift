import SwiftUI
import BeepbarCore

// The Recordings table: what a course and the Watchlist show, one native `Table` grouped by week.
//
// Layout of this file: the pure text and display rules (`RecordingsPresentation` extension, covered
// by `RecordingsTableRulesTests`), the section layout the pages cache, the row value and its cells,
// and the table itself. The pages (`CourseRecordings`, `WatchlistRecordings`) own the data, the
// caches and the controller calls; nothing here observes a controller.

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
    static func doneBinding(watch: RecordingsPresentation.WatchRow, setDone: @escaping (Bool) -> Void) -> Binding<Bool> {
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

// MARK: - Cells

/// Every cell is `Equatable` and compares only what its body reads, so a change reaches only the
/// cells that show it: a progress tick of the playing lecture re-renders its Progress cell and no
/// other cell of any row (`RecordingRowProgressTests.aTickReRendersOnlyThePlayingRow`). The four
/// cells that hold a `RecordingRow` hand it to `RecordingsPageProbes.row` each time their body
/// runs, so a hosting test sees which row values reached the screen and how often.

/// Type, Date and Length: secondary text. Truncates, never wraps (a title wider than its column
/// shortens with "…" instead of overlapping the next column).
struct RecordingTextCell: View, Equatable {
    let text: String
    var monospacedDigits = false

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .monospacedDigit(monospacedDigits)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(height: RecordingsTableMetrics.cellHeight, alignment: .leading)
    }
}

/// The Type column: the lesson's kind in the language in use. The text is written in `body`, from
/// the raw kind, so it is written when this cell's values change and not for every visible row on
/// every render of the table (`RecordingsPageProbes.format`). The language is compared too, so a
/// language switch rewrites it.
struct RecordingKindCell: View, Equatable {
    let kind: String
    var language = AppLanguage.current

    var body: some View {
        #if DEBUG
        let _ = RecordingsPageProbes.format?("kind")
        #endif
        RecordingTextCell(text: RecordingsPresentation.kindLabel(kind).text)
    }
}

/// The Length column, written in `body` from the raw duration (see `RecordingKindCell`).
struct RecordingLengthCell: View, Equatable {
    let duration: String
    var language = AppLanguage.current

    var body: some View {
        #if DEBUG
        let _ = RecordingsPageProbes.format?("length")
        #endif
        RecordingTextCell(text: RecordingsPresentation.lengthText(duration: duration), monospacedDigits: true)
    }
}

/// The Date column: the full "Thu 19 Nov, 10:30", or, when the column is narrower than that, the
/// compact form (`dateText(compact:)`). `ViewThatFits` picks by the width the column actually has.
/// Written in `body` from the date; `==` compares what the text depends on (the date, the year it
/// is compared with, the zone, the locale), never the clock's second, so a page render that only
/// moves `now` doesn't rewrite every date.
struct RecordingDateCell: View, Equatable {
    let date: Date
    let context: RecordingsTableContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.date == rhs.date && lhs.context.formatKey == rhs.context.formatKey
    }

    var body: some View {
        #if DEBUG
        let _ = RecordingsPageProbes.format?("date")
        #endif
        let full = RecordingsPresentation.dateText(date, now: context.now, calendar: context.calendar, locale: context.locale)
        let compact = RecordingsPresentation.dateText(date, now: context.now, calendar: context.calendar, locale: context.locale, compact: true)
        ViewThatFits(in: .horizontal) {
            label(full)
            label(compact)
        }
        .frame(height: RecordingsTableMetrics.cellHeight, alignment: .leading)
    }

    private func label(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).truncationMode(.tail)
            .fixedSize(horizontal: true, vertical: false)
    }
}

/// Fixed numbers of the table, from the design's spec.
enum RecordingsTableMetrics {
    /// The table's row height, from the spec.
    static let rowHeight: CGFloat = 32
    /// What a cell may occupy: SwiftUI's `Table` adds 4 pt above and below a cell's content (a row
    /// whose cells were 32 pt measured 40 pt), so the cells are 8 pt shorter than the row.
    static let cellHeight: CGFloat = rowHeight - 8
    static let checkbox: CGFloat = 30
    static let type: CGFloat = 80
    static let date: CGFloat = 136
    static let length: CGFloat = 86
    static let progress: CGFloat = 116
    static let bookmark: CGFloat = 30
    /// The Title column's minimum width.
    static let titleMin: CGFloat = 94
    /// The Date and Progress widths in a narrow pane (below `roomyPaneWidth`), where the Type and
    /// Length columns are left out so the Title keeps the space: the date loses its weekday and
    /// the progress bar may shrink. 30 + 30 + 86 + 90 plus 5 × 17 pt of system space leaves the
    /// Title 259 pt at the 820 pt window.
    static let narrowDate: CGFloat = 86
    static let narrowProgress: CGFloat = 90
    /// The detail pane width from which all seven columns fit with the spec's widths (478 pt
    /// fixed, a Title of at least 94 pt, 17 pt of system space between the columns).
    static let roomyPaneWidth: CGFloat = 760
    enum Column { case type, date, length, progress }
    /// A column's width: the spec's in a roomy pane; in a narrow one only Date and Progress exist.
    static func width(_ column: Column, roomy: Bool) -> CGFloat {
        switch column {
        case .type: type
        case .date: roomy ? date : narrowDate
        case .length: length
        case .progress: roomy ? progress : narrowProgress
        }
    }
    static let barWidth: CGFloat = 54
    static let barHeight: CGFloat = 4
    /// The leading slot of the Title cell (the 7 pt dot or the Play glyph, and the gap after it).
    static let titleSlot: CGFloat = 14
}

private extension View {
    @ViewBuilder func monospacedDigit(_ on: Bool) -> some View {
        if on { monospacedDigit() } else { self }
    }
}

/// The watched checkbox. Shows the committed value only: a click asks the controller, and the box
/// flips when the saved value is published (disabled meanwhile), so a failed save never leaves a
/// box that lies. While the state is unknown the box keeps its place but is hidden: an empty box
/// would say "not done" for a lecture that may be done.
struct RecordingCheckboxCell: View, Equatable {
    let row: RecordingRow

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row.recording == rhs.row.recording && lhs.row.watch.isOn == rhs.row.watch.isOn
            && lhs.row.watch.checkboxVisible == rhs.row.watch.checkboxVisible && lhs.row.watch.checkboxEnabled == rhs.row.watch.checkboxEnabled
    }

    var body: some View {
        #if DEBUG
        let _ = RecordingsPageProbes.row?(row)
        #endif
        let label = tr("Fatta (vista o seguita in presenza)", "Done (watched or attended in person)")
        Toggle(label, isOn: RecordingRow.doneBinding(watch: row.watch, setDone: row.actions.setDone))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!row.watch.checkboxEnabled)
            .opacity(row.watch.checkboxVisible ? 1 : 0)
            .accessibilityHidden(row.watch.checkboxAccessibilityHidden)
            .help(label)
            .frame(maxWidth: .infinity, minHeight: 0)
            .frame(height: RecordingsTableMetrics.cellHeight)
    }
}

/// The title with its leading slot: the accent dot and a semibold title for a new lesson; on the
/// selected row a small Play glyph (a spinner while the player opens) that is the Play button.
struct RecordingTitleCell: View, Equatable {
    let row: RecordingRow

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row.recording == rhs.row.recording && lhs.row.number == rhs.row.number && lhs.row.isNew == rhs.row.isNew
            && lhs.row.isSelected == rhs.row.isSelected && lhs.row.isOpening == rhs.row.isOpening && lhs.row.canPlay == rhs.row.canPlay
    }

    var body: some View {
        #if DEBUG
        let _ = RecordingsPageProbes.row?(row)
        #endif
        HStack(spacing: 0) {
            leading.frame(width: RecordingsTableMetrics.titleSlot, alignment: .leading)
            Text(row.title)
                .fontWeight(row.isNew ? .semibold : nil)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(height: RecordingsTableMetrics.cellHeight, alignment: .leading)
        .help(RecordingRow.titleHelp(title: row.title, number: row.number))
    }

    @ViewBuilder private var leading: some View {
        if row.isSelected {
            Button(action: row.actions.play) {
                ZStack {
                    ProgressView().controlSize(.mini).opacity(row.isOpening ? 1 : 0)
                    Image(systemName: "play.fill").font(.system(size: 9)).opacity(row.isOpening ? 0 : 1)
                }
                .frame(width: RecordingsTableMetrics.titleSlot, height: RecordingsTableMetrics.cellHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!row.canPlay)
            // Play is BeepBar's own player since #148 (the browser only when that isn't possible);
            // "Apri nel browser" is the context menu's item.
            .help(tr("Riproduci", "Play"))
            .accessibilityLabel(tr("Riproduci \(row.title)", "Play \(row.title)"))
        } else if row.isNew {
            // Hidden from VoiceOver when clear: an empty label made the dot an unnamed element at
            // the start of every row that isn't new (#196), so a row that isn't new draws none.
            Circle()
                .fill(Color.accentColor)
                .frame(width: 7, height: 7)
                .accessibilityLabel(tr("Nuova", "New"))
        }
    }
}

/// The Progress column: renders `RecordingsPresentation.progressDisplay`, nothing else decides.

struct RecordingProgressCell: View, Equatable {
    let row: RecordingRow
    @Environment(\.backgroundProminence) private var prominence

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row.recording == rhs.row.recording && lhs.row.progressDisplay == rhs.row.progressDisplay
            && lhs.row.watch.accessibilityValue == rhs.row.watch.accessibilityValue
    }

    var body: some View {
        #if DEBUG
        let _ = RecordingsPageProbes.row?(row)
        #endif
        // On the accent selection the content is white, as the system draws the rest of the row.
        let selected = prominence == .increased
        content(selected: selected)
            .frame(height: RecordingsTableMetrics.cellHeight, alignment: .leading)
    }

    @ViewBuilder private func content(selected: Bool) -> some View {
        switch row.progressDisplay {
        case .unknown:
            Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
        case .notStarted:
            Text("—").foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tr("Avanzamento", "Progress"))
                .accessibilityValue(row.watch.accessibilityValue.text)
        case .partial(let fraction, let percent):
            HStack(spacing: 8) {
                bar(fraction: fraction, tint: selected ? .white : .accentColor, selected: selected)
                Text("\(percent)%").monospacedDigit().foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tr("Avanzamento", "Progress"))
            .accessibilityValue(row.watch.accessibilityValue.text)
        case .watched:
            HStack(spacing: 4) {
                Image(systemName: "checkmark")
                Text(tr("Visto", "Watched"))
            }
            .foregroundStyle(selected ? Color.white : .green)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tr("Avanzamento", "Progress"))
            .accessibilityValue(row.watch.accessibilityValue.text)
        case .unavailable:
            Text(tr("Non disponibile", "Unavailable")).foregroundStyle(.secondary)
                .help(tr("Non più disponibile nell’archivio", "No longer available in the archive"))
        }
    }

    /// 54 × 4 pt, a track and a fill: read-only, so no control is faked. In a narrow Progress
    /// column the track shrinks (down to 24 pt) before the percentage would be cut off.
    private func bar(fraction: Double, tint: Color, selected: Bool) -> some View {
        Capsule().fill(selected ? Color.white.opacity(0.35) : Color.secondary.opacity(0.25))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(tint).frame(width: proxy.size.width * min(1, max(0, fraction)))
                }
            }
            .frame(minWidth: 24, maxWidth: RecordingsTableMetrics.barWidth)
            .frame(height: RecordingsTableMetrics.barHeight)
    }
}

/// The bookmark: filled accent in the Watchlist, outline tertiary otherwise. Stays pinned (not a
/// button) for a linked lesson without a visible course.
struct RecordingBookmarkCell: View, Equatable {
    let row: RecordingRow
    @Environment(\.backgroundProminence) private var prominence

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row.recording == rhs.row.recording && lhs.row.isWatchlisted == rhs.row.isWatchlisted
            && lhs.row.canEdit == rhs.row.canEdit && lhs.row.canToggleLinkedBookmark == rhs.row.canToggleLinkedBookmark
            && lhs.row.watchlistCourseName == rhs.row.watchlistCourseName // captured by `toggleWatchlist`
    }

    var body: some View {
        #if DEBUG
        let _ = RecordingsPageProbes.row?(row)
        #endif
        let selected = prominence == .increased
        let filled = row.isWatchlisted
        let symbol = Image(systemName: RecordingRow.watchlistSymbol(for: row.recording, isWatchlisted: filled, canToggleLinkedBookmark: row.canToggleLinkedBookmark))
            .foregroundStyle(selected ? AnyShapeStyle(Color.white) : (filled ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary)))
            .font(.system(size: 14))
            .frame(width: 24, height: 24)
            .frame(maxWidth: .infinity)
            .frame(height: RecordingsTableMetrics.cellHeight)
            .contentShape(Rectangle())
        switch RecordingRow.bookmarkSlot(for: row.recording, canToggleLinkedBookmark: row.canToggleLinkedBookmark) {
        case .toggle:
            Button(action: row.actions.toggleWatchlist) { symbol }
                .buttonStyle(.plain).disabled(!row.canEdit)
                .help(filled ? tr("Rimuovi dalla watchlist", "Remove from watchlist") : tr("Aggiungi alla watchlist", "Add to watchlist"))
                .accessibilityLabel(RecordingRow.watchlistAccessibilityLabel(isWatchlisted: filled, title: row.title).text)
        case .pinned:
            // Not a button: nothing here changes the lesson's place in the Watchlist.
            symbol
                .help(RecordingRow.pinnedBookmarkHelp.text)
                .accessibilityLabel(RecordingRow.pinnedBookmarkHelp.text)
        }
    }
}

/// A week's header: the title on the left (12 pt semibold) and "N recordings · length" on the right
/// (11 pt, secondary).
struct RecordingsSectionHeaderView: View, Equatable {
    let header: RecordingsTableHeader

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(header.title)
            Spacer(minLength: 8)
            Text(header.summary)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

// MARK: - The table

/// The table of a course or of the Watchlist: week sections, seven columns, one selection.
///
/// Generic over the row value (`RecmanRecording` in a course, `Bookmark` in the Watchlist); every
/// cell draws from the `RecordingRow` the memo builds. Holds no controller and no model: the page
/// builds it inside its `WatchProgressReader`, with a fresh `memo` for each render, so a tick
/// re-runs the cell closures (cheap values) and re-renders only the cells whose values changed.
struct RecordingsTableView<Value: RecordingsTableValue>: View {
    let sections: [RecordingsTableSection<Value>]
    /// The third column's title and text: "Type" and the lesson's kind in a course, "Course" and the
    /// course's name in the Watchlist.
    let showsCourse: Bool
    let memo: RecordingRowMemo<Value>
    /// The sections whose expansion choice is collapsed.
    var collapsedSections: Set<String> = []
    /// Updates the stored expansion choice for a section.
    var toggleSection: ((String) -> Void)? = nil
    /// Search temporarily expands sections without changing their stored choices.
    var isSearching = false
    /// The first row, which carries the readiness marker once it is on screen.
    let firstID: String?
    let context: RecordingsTableContext
    @Binding var selection: String?
    @Binding var sortOrder: [KeyPathComparator<Value>]
    /// Whether the pane is wide enough for the spec's column widths. Flips only when the pane
    /// crosses `roomyPaneWidth` (never on each pixel of a live resize), so a resize does not
    /// rebuild the table. Narrow panes get the compact widths.
    /// `nil` until the pane has been measured: neither table is built before that (one layout
    /// pass with the pane empty), so a narrow window never builds the seven-column table just to
    /// discard it, and the readiness marker is only ever drawn by the table that stays.
    @State private var measuredRoomy: Bool?
    private var roomy: Bool { measuredRoomy ?? true }

    // The Type and Length columns drop out of a narrow pane. `if` inside a column builder needs
    // macOS 14.4 and the target is 14.0, so a narrow pane gets a second `Table` with five
    // columns (the shared ones are the helpers below); only crossing the threshold swaps them.
    var body: some View {
        Group {
            if measuredRoomy == nil {
                Color.clear
            } else if roomy {
                Table(of: Value.self, selection: $selection, sortOrder: $sortOrder) {
                    checkboxColumn
                    titleColumn
                    kindColumn
                    dateColumn
                    lengthColumn
                    progressColumn
                    bookmarkColumn
                } rows: {
                    tableRows
                }
                .onAppear { notifyBuilt(columns: 7) }
            } else {
                Table(of: Value.self, selection: $selection, sortOrder: $sortOrder) {
                    checkboxColumn
                    titleColumn
                    dateColumn
                    progressColumn
                    bookmarkColumn
                } rows: {
                    tableRows
                }
                .onAppear { notifyBuilt(columns: 5) }
            }
        }
        .alternatingRowBackgrounds(.disabled)
        .background(GeometryReader { proxy in
            Color.clear.onChange(of: proxy.size.width >= RecordingsTableMetrics.roomyPaneWidth, initial: true) { _, value in measuredRoomy = value }
        })
    }

    private func notifyBuilt(columns: Int) {
        #if DEBUG
        RecordingsPageProbes.tableBuilt?(columns)
        #endif
    }

    private var checkboxColumn: some TableColumnContent<Value, Never> {
        // The header is visually empty but named for VoiceOver (the column holds the "done" boxes).
        TableColumn(Text("").accessibilityLabel(Text(tr("Completata", "Done")))) { value in
            RecordingCheckboxCell(row: memo.row(value)).equatable()
        }
        .width(RecordingsTableMetrics.checkbox)
    }

    private var titleColumn: some TableColumnContent<Value, Never> {
        TableColumn(tr("Titolo", "Title")) { value in
            RecordingTitleCell(row: memo.row(value)).equatable()
                .uiContentReady(.recordings, enabled: value.id == firstID)
        }
        .width(min: RecordingsTableMetrics.titleMin)
    }

    private var kindColumn: some TableColumnContent<Value, Never> {
        TableColumn(showsCourse ? tr("Corso", "Course") : tr("Tipo", "Type")) { value in
            if showsCourse {
                RecordingTextCell(text: memo.row(value).courseName ?? "").equatable()
            } else {
                RecordingKindCell(kind: value.recording.kind).equatable()
            }
        }
        .width(RecordingsTableMetrics.width(.type, roomy: true))
    }

    private var dateColumn: some TableColumnContent<Value, KeyPathComparator<Value>> {
        TableColumn(tr("Data", "Date"), value: \.recordedAt) { value in
            RecordingDateCell(date: value.recordedAt, context: context).equatable()
        }
        .width(RecordingsTableMetrics.width(.date, roomy: roomy))
    }

    private var lengthColumn: some TableColumnContent<Value, Never> {
        TableColumn(tr("Durata", "Length")) { value in
            RecordingLengthCell(duration: value.recording.duration).equatable()
        }
        .width(RecordingsTableMetrics.width(.length, roomy: true))
    }

    private var progressColumn: some TableColumnContent<Value, Never> {
        TableColumn(tr("Avanzamento", "Progress")) { value in
            RecordingProgressCell(row: memo.row(value)).equatable()
        }
        .width(RecordingsTableMetrics.width(.progress, roomy: roomy))
    }

    private var bookmarkColumn: some TableColumnContent<Value, Never> {
        TableColumn(Text("").accessibilityLabel(Text(tr("Watchlist", "Watchlist")))) { value in
            RecordingBookmarkCell(row: memo.row(value)).equatable()
        }
        .width(RecordingsTableMetrics.bookmark)
    }

    @TableRowBuilder<Value> private var tableRows: some TableRowContent<Value> {
        ForEach(sections) { section in
            if let toggleSection {
                Section(isExpanded: Binding(
                    get: { isSearching || !collapsedSections.contains(section.id) },
                    set: { expanded in
                        guard !isSearching, expanded == collapsedSections.contains(section.id) else { return }
                        toggleSection(section.id)
                    }
                )) {
                    ForEach(section.rows) { TableRow($0) }
                } header: {
                    RecordingsSectionHeaderView(header: section.header).equatable()
                }
            } else {
                Section {
                    ForEach(section.rows) { TableRow($0) }
                } header: {
                    RecordingsSectionHeaderView(header: section.header).equatable()
                }
            }
        }
    }
}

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

    init(now: Date = Date(), timeZone: TimeZone = .current, locale: Locale = BeepbarStyle.locale) {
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
