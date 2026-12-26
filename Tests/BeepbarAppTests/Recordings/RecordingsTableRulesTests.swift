import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// The pure rules behind the Recordings table (kind, progress, date, section headers and the
/// section layout). Text is compared through `BilingualText` so both languages are checked
/// without switching `AppLanguage`. The views only render these results.
@Suite struct RecordingsTableRulesTests {
    /// Collapse hides only the chosen section; search temporarily reveals its matching rows.
    @Test func watchlistVisibilityPreservesCollapseDuringSearch() {
        struct Row: Identifiable, Equatable { let id: String }
        let header = RecordingsTableHeader(title: "Course", summary: "1 recording")
        let sections = [RecordingsTableSection(id: "a", header: header, rows: [Row(id: "1")]),
                        RecordingsTableSection(id: "b", header: header, rows: [Row(id: "2")])]
        let collapsed: Set<String> = ["a", "unknown"]
        #expect(RecordingsPresentation.visibleWatchlistSections(sections, collapsed: [], query: "") == sections)
        let hidden = RecordingsPresentation.visibleWatchlistSections(sections, collapsed: collapsed, query: "")
        #expect(hidden[0].rows.isEmpty)
        #expect(hidden[0].header == header)
        #expect(hidden[1] == sections[1])
        #expect(RecordingsPresentation.visibleWatchlistSections(sections, collapsed: collapsed, query: "match") == sections)
        #expect(RecordingsPresentation.visibleWatchlistSections(sections, collapsed: collapsed, query: "") == hidden)
        #expect(RecordingsPresentation.visibleWatchlistSections(sections, collapsed: collapsed, query: "  ") == hidden)
        // Clearing search must clear a selection that becomes invisible again.
        #expect(RecordingsPresentation.visibleSelection("1", in: sections) == "1")
        #expect(RecordingsPresentation.visibleSelection("1", in: hidden) == nil)
        #expect(RecordingsPresentation.visibleSelection("2", in: hidden) == "2")
    }

    private typealias P = RecordingsPresentation
    private typealias WatchRow = RecordingsPresentation.WatchRow

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 10, _ minute: Int = 30) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func recording(_ id: String, at date: Date, duration: String = "90 min", kind: String = "Lezione") -> RecmanRecording {
        RecmanRecording(id: id, courseCode: "058167", academicYear: 2026, title: "Lesson \(id)", recordedAt: date, kind: kind,
                        duration: duration, size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/")!)
    }

    /// Every kind the code knows is translated in both languages, an unknown kind is shown as
    /// Recman wrote it, and an empty one stays empty. Mutation: return the raw kind for the known
    /// cases (or drop one case) and the first checks fail; translate unknown kinds to a fixed
    /// word and the fallback check fails.
    @Test func kindsAreTranslatedAndUnknownOnesKeptRaw() {
        #expect(P.kindLabel("Lezione") == BilingualText("Lezione", "Lecture"))
        #expect(P.kindLabel("lecture") == BilingualText("Lezione", "Lecture"))
        #expect(P.kindLabel("Laboratorio") == BilingualText("Laboratorio", "Lab"))
        #expect(P.kindLabel("LAB") == BilingualText("Laboratorio", "Lab"))
        #expect(P.kindLabel("Esercitazione") == BilingualText("Esercitazione", "Exercise"))
        #expect(P.kindLabel("Esercitazioni") == BilingualText("Esercitazione", "Exercise"))
        #expect(P.kindLabel("Webex") == BilingualText("Webex", "Webex"))
        #expect(P.kindLabel("  Lezione \n") == BilingualText("Lezione", "Lecture"))
        #expect(P.kindLabel("Seminario") == BilingualText("Seminario", "Seminario"))
        #expect(P.kindLabel("") == BilingualText("", ""))
    }

    /// Search finds a lesson by the Type label the table shows, in both languages, besides the raw
    /// kind Recman wrote. Mutation: match only `recording.kind` and "lecture"/"esercizio" fail.
    @Test func searchMatchesTheTranslatedKind() {
        let lesson = recording("k", at: date(2026, 11, 19), kind: "Lezione")
        let exercise = recording("x", at: date(2026, 11, 19), kind: "Esercitazione")
        #expect(RecmanPresentation.matches(lesson, query: "lecture"))
        #expect(RecmanPresentation.matches(lesson, query: "lezione"))
        #expect(RecmanPresentation.matches(exercise, query: "Exercise"))
        #expect(!RecmanPresentation.matches(lesson, query: "exercise"))
    }

    /// The progress policy and its boundaries: unavailable beats everything, an unknown state
    /// draws nothing, done beats the saved fraction, below 1 % is "not started", 1...99 is a bar
    /// with the whole percent, and a row never reads 100 % before it is done.
    /// Mutation: test `fraction == 0` instead of the whole percent, or check `completed` before
    /// `unavailable`, and the matching lines fail.
    @Test func progressPolicyCoversEveryBoundary() {
        func watch(known: Bool = true, _ fraction: Double, completed: Bool = false) -> WatchRow {
            WatchRow(known: known, fraction: fraction, completed: completed, pending: false, canEdit: true)
        }
        #expect(P.progressDisplay(watch(0.5, completed: true), unavailable: true) == .unavailable)
        #expect(P.progressDisplay(.unknown, unavailable: false) == .unknown)
        #expect(P.progressDisplay(watch(known: false, 0.5), unavailable: false) == .unknown)
        #expect(P.progressDisplay(watch(0), unavailable: false) == .notStarted)
        #expect(P.progressDisplay(watch(0.004), unavailable: false) == .notStarted, "below 1 % claims no progress")
        #expect(P.progressDisplay(watch(0.01), unavailable: false) == .partial(fraction: 0.01, percent: 1))
        #expect(P.progressDisplay(watch(0.38), unavailable: false) == .partial(fraction: 0.38, percent: 38))
        #expect(P.progressDisplay(watch(0.995), unavailable: false) == .partial(fraction: 0.995, percent: 99))
        #expect(P.progressDisplay(watch(1), unavailable: false) == .partial(fraction: 1, percent: 99), "100 % only once it is marked done")
        #expect(P.progressDisplay(watch(1, completed: true), unavailable: false) == .watched)
        #expect(P.progressDisplay(watch(0, completed: true), unavailable: false) == .watched, "ticked in person, nothing watched")
        #expect(P.progressDisplay(watch(0.2, completed: true), unavailable: true) == .unavailable)
    }

    /// "Thu 19 Nov, 10:30" in the current year, with the year when it differs, 24-hour in both
    /// languages and the names of the language. Mutation: always add (or never add) the year, or
    /// use the locale's own short style, and the lines fail.
    @Test func dateShowsTheYearOnlyWhenItDiffers() {
        let now = date(2026, 11, 30)
        let it = AppLanguage.italian.locale, en = AppLanguage.english.locale
        #expect(P.dateText(date(2026, 11, 19), now: now, calendar: calendar, locale: en) == "Thu 19 Nov, 10:30")
        #expect(P.dateText(date(2026, 11, 19), now: now, calendar: calendar, locale: it).hasSuffix(", 10:30"))
        #expect(P.dateText(date(2026, 11, 19), now: now, calendar: calendar, locale: it).contains("19"))
        #expect(P.dateText(date(2025, 12, 4, 9, 5), now: now, calendar: calendar, locale: en) == "Thu 4 Dec 2025, 09:05")
        #expect(P.dateText(date(2026, 1, 2, 18, 0), now: now, calendar: calendar, locale: en) == "Fri 2 Jan, 18:00")
        // The narrow-column form drops the weekday and keeps the year rule.
        #expect(P.dateText(date(2026, 11, 19), now: now, calendar: calendar, locale: en, compact: true) == "19 Nov, 10:30")
        #expect(P.dateText(date(2025, 12, 4, 9, 5), now: now, calendar: calendar, locale: en, compact: true) == "4 Dec 2025")
    }

    @Test func lengthReadsHoursAndKeepsUnparsableText() {
        #expect(P.lengthText(duration: "102 min") == "1 h 42 min")
        #expect(P.lengthText(duration: "17 min") == "17 min")
        #expect(P.lengthText(duration: "") == "")
    }

    /// The section header texts, both languages: the week's first day, the year only when it
    /// isn't the current one, and the count with the summed length (left out when nothing parses).
    @Test func sectionHeaderTexts() {
        let now = date(2026, 11, 30)
        #expect(P.weekHeader(start: date(2026, 11, 16), now: now, calendar: calendar)
                == BilingualText("Settimana del 16 novembre", "Week of 16 November"))
        #expect(P.weekHeader(start: date(2025, 12, 29), now: now, calendar: calendar)
                == BilingualText("Settimana del 29 dicembre 2025", "Week of 29 December 2025"))
        #expect(P.sectionSummary(count: 2, minutes: 211) == BilingualText("2 registrazioni · 3 h 31 min", "2 recordings · 3 h 31 min"))
        #expect(P.sectionSummary(count: 1, minutes: 0) == BilingualText("1 registrazione", "1 recording"))
    }

    /// The course layout: header texts from the week, newest first by default, reversed weeks and
    /// rows when the Date column sorts ascending, and the section ids stable across sorts.
    /// Mutation: ignore `ascending` or drop the reversal of the rows and the order checks fail.
    @Test func courseSectionsFollowTheDateSort() {
        let now = date(2026, 11, 30)
        let a = recording("a", at: date(2026, 11, 19), duration: "102 min")
        let b = recording("b", at: date(2026, 11, 17), duration: "60 min")
        let c = recording("c", at: date(2026, 11, 6), duration: "17 min")
        let weeks = [RecmanPresentation.WeekSection(title: "w47", recordings: [a, b]), .init(title: "w45", recordings: [c])]
        let down = P.courseTableSections(weeks, ascending: false, now: now, calendar: calendar)
        #expect(down.map(\.rows.count) == [2, 1])
        #expect(down[0].rows.map(\.id) == ["a", "b"])
        #expect(down[0].header.title == BilingualText("Settimana del 16 novembre", "Week of 16 November").text)
        #expect(down[0].header.summary == P.sectionSummary(count: 2, minutes: 162).text)
        let up = P.courseTableSections(weeks, ascending: true, now: now, calendar: calendar)
        #expect(up.map(\.id) == down.map(\.id).reversed())
        #expect(up[1].rows.map(\.id) == ["b", "a"])
        #expect(P.courseTableSections([], ascending: false, now: now, calendar: calendar).isEmpty)
    }

    /// A progress tick must not change the layout: the same inputs give equal sections (the layout
    /// cache compares them), while another sort gives different ones.
    @Test func layoutIsEqualForEqualInputs() {
        let now = date(2026, 11, 30)
        let weeks = [RecmanPresentation.WeekSection(title: "w", recordings: [recording("a", at: date(2026, 11, 19)), recording("b", at: date(2026, 11, 18))])]
        let one = P.courseTableSections(weeks, ascending: false, now: now, calendar: calendar)
        #expect(one == P.courseTableSections(weeks, ascending: false, now: now, calendar: calendar))
        #expect(one != P.courseTableSections(weeks, ascending: true, now: now, calendar: calendar))
    }
}
