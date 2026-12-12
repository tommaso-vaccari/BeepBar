import BeepbarCore
import Foundation

// The Course page's Lessons pane (issue #339, slice 3b) as plain values, so every number, word
// and ordering it shows can be tested without a controller. `CourseLessonsLive` maps the existing
// controllers onto `CourseLesson`s (memory only: no network or disk work), `CourseLessonsScreen`
// draws the result with the wave 1b components.

/// One lesson of the course, archive or added by Webex link, as the page needs it.
nonisolated struct CourseLesson: Equatable, Identifiable {
    /// The recording's own id (Recman's transfer id, or the linked lesson's): the controller
    /// calls look the recording up by it.
    let id: String
    /// The place in the course's archive, oldest first, as students count lessons. Nil for a
    /// lesson added by link: it has no place in the archive's order.
    let number: Int?
    let title: String
    /// The kind as Recman wrote it («Lezione», «Laboratorio»), shown when it is not a plain lesson.
    let kind: String
    let date: Date
    let minutes: Int?
    /// Recman's own text for a length that is not a plain number of minutes.
    let rawDuration: String
    /// 0...1, the furthest point reached (the playing session included).
    let fraction: Double
    let isDone: Bool
    /// Not seen since the list was last opened.
    let isNew: Bool
    /// The stored state of this lesson has been read. False: no counts, no bar and no checkbox
    /// are claimed for it (it is never «done» nor «to watch» as far as the page knows).
    let known: Bool
    /// A click on the checkbox can be saved now.
    let canEdit: Bool
    let inWatchlist: Bool
    let isOpening: Bool
    let canPlay: Bool

    /// Words the search matches (title, kind and its Italian and English names), so it finds the
    /// same lessons as `RecmanPresentation.matches`.
    var searchKeys: [String] {
        let names = RecmanPresentation.kindNames(kind)
        return [title, kind, names.italian, names.english]
    }

    /// «15 · Gradient descent», «Lezione 15» when the teacher left no title, the title alone for a
    /// lesson without a number (`lrow` in the prototype).
    var rowTitle: String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number else { return name }
        return name.isEmpty || name == kind ? tr("Lezione \(number)", "Lesson \(number)") : "\(number) · \(name)"
    }

    var isStarted: Bool { known && fraction > 0 && !isDone }
}

nonisolated enum CourseLessonFilter: String, CaseIterable, Equatable {
    /// «Da fare»: the lessons not done, oldest first, so the next one is at the top.
    case todo
    /// «Tutte»: every lesson, newest first.
    case all
}

/// The date order the student chose from the list's header menu (today's Date column, which
/// toggles). `nil` is the page's own default: «Da fare» oldest first, so the next lesson is at
/// the top, «Tutte» newest first as the old table was.
nonisolated enum CourseLessonSort: Equatable {
    case newestFirst, oldestFirst

    /// The direction the list takes for `filter` while the student has not chosen one.
    static func isDescending(_ sort: CourseLessonSort?, filter: CourseLessonFilter) -> Bool {
        switch sort {
        case .newestFirst?: true
        case .oldestFirst?: false
        case nil: filter == .all
        }
    }
}

/// A lesson command from the app menu (Modifica, Vista, Lezione) to the open course page, which
/// owns the selection and the filter. The router carries it; the page runs it and clears it.
nonisolated enum CourseLessonCommand: Equatable {
    case selectAllToDo, deselect, markDone, addToWatchlist, showToDo, showAll
}

/// The list's own keys, as pure functions over the rows drawn so they are tested (as the
/// Watchlist's).
nonisolated enum CourseLessonsKeyboard {
    enum Step { case up, down }

    /// The row selected after an arrow key. Nothing selected: down picks the first, up the last;
    /// several selected count as none. The ends stop, they do not wrap.
    static func move(_ selection: Set<String>, _ step: Step, in ids: [String]) -> String? {
        guard !ids.isEmpty else { return nil }
        guard selection.count == 1, let current = selection.first, let index = ids.firstIndex(of: current) else {
            return step == .down ? ids.first : ids.last
        }
        return ids[min(max(index + (step == .down ? 1 : -1), 0), ids.count - 1)]
    }

    /// What Return plays: the only selected lesson, if it is drawn.
    static func playTarget(_ selection: Set<String>, in ids: [String]) -> String? {
        selection.count == 1 ? selection.first.flatMap { ids.contains($0) ? $0 : nil } : nil
    }
}

/// One week of the list (`.grp`).
nonisolated struct CourseWeek: Equatable, Identifiable {
    /// The week's Monday, as seconds since the reference date.
    let id: Double
    /// «Settimana del 26 ott».
    let title: String
    /// «1 da fare», or «fatte» when none is left.
    let note: String
    let rows: [CourseLessonRowModel]
}

nonisolated struct CourseLessonsModel: Equatable {
    let weeks: [CourseWeek]
    /// Every lesson of the course, whatever the filter and the search.
    let total: Int
    /// Counts and estimates exist only when every lesson's stored state is known: a lesson whose
    /// state is not read yet could be done, so «10 da guardare» would be a guess.
    let countsKnown: Bool
    let done: Int
    let toWatch: Int
    let hoursLeft: Int
    let status: ProgressStatus
    /// What the cover's play button resumes or starts: the lesson in progress, else the oldest left.
    let target: CourseLesson?
    /// What «In aula» marks: the most recent lesson not done.
    let markTarget: CourseLesson?
    /// Lessons listed after the filter and the search.
    let shownCount: Int
    /// Row ids, in the order they are listed, for selection and ⌘A.
    let shownIDs: [String]
    /// The lessons by id, for the actions.
    let byID: [String: CourseLesson]

    /// `lessons` in any order. `query` is the search field's text; `pinned` are the lessons whose
    /// state the student changed in this visit, kept in «Da fare» so a tick does not make the row
    /// vanish under the pointer (the prototype keeps them too). `sort` is the student's choice of date order, `nil` the filter's default.
    static func make(lessons: [CourseLesson], filter: CourseLessonFilter, query: String = "", pinned: Set<String> = [], sort: CourseLessonSort? = nil,
                     hueIndex: Int, calendar: Calendar, locale: Locale) -> CourseLessonsModel {
        let ordered = lessons.sorted { ($0.date, $0.number ?? 0, $0.id) < ($1.date, $1.number ?? 0, $1.id) }
        let known = ordered.allSatisfy(\.known)
        let left = ordered.filter { !$0.isDone }
        let leftMinutes = left.reduce(0) { $0 + Int((Double($1.minutes ?? 0) * (1 - min(max($1.fraction, 0), 1))).rounded()) }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var shown = ordered.filter { lesson in
            let passes = filter == .all || !(lesson.known && lesson.isDone) || pinned.contains(lesson.id)
            return passes && (needle.isEmpty || lesson.searchKeys.contains { $0.localizedStandardContains(needle) })
        }
        if CourseLessonSort.isDescending(sort, filter: filter) { shown.reverse() }
        var weeks: [CourseWeek] = []
        var lines: [[CourseLesson]] = []
        for lesson in shown {
            let start = calendar.dateInterval(of: .weekOfYear, for: lesson.date)?.start ?? lesson.date
            if weeks.last?.id == start.timeIntervalSinceReferenceDate {
                lines[lines.count - 1].append(lesson)
            } else {
                weeks.append(CourseWeek(id: start.timeIntervalSinceReferenceDate, title: CourseLessonsFormat.weekTitle(start, calendar: calendar, locale: locale), note: "", rows: []))
                lines.append([lesson])
            }
        }
        let built = zip(weeks, lines).map { week, group -> CourseWeek in
            let todo = group.filter { $0.known && !$0.isDone }.count
            let allKnown = group.allSatisfy(\.known)
            let note = !allKnown ? "" : (todo > 0 ? tr("\(todo) da fare", "\(todo) to do") : tr("fatte", "done"))
            return CourseWeek(id: week.id, title: week.title, note: note,
                              rows: group.map { CourseLessonsFormat.row($0, hueIndex: hueIndex, calendar: calendar, locale: locale) })
        }
        let started = left.first { $0.isStarted }
        return CourseLessonsModel(
            weeks: built, total: ordered.count, countsKnown: known && !ordered.isEmpty, done: ordered.count - left.count, toWatch: left.count,
            hoursLeft: Self.hours(fromMinutes: leftMinutes), status: ProgressStatus.status(toWatch: left.count, total: ordered.count),
            target: known ? (started ?? left.first) : nil, markTarget: known ? left.last : nil,
            shownCount: shown.count, shownIDs: shown.map(\.id), byID: Dictionary(ordered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
    }

    /// Minutes as the page writes hours: rounded, never 0 while something is left.
    static func hours(fromMinutes minutes: Int) -> Int { minutes <= 0 ? 0 : max(1, Int((Double(minutes) / 60).rounded())) }

    // MARK: Header words

    /// «24 lezioni · 14 fatte» (`.phs`); the count alone while the stored state is not known.
    var lessonCountText: String {
        let count = tr(italianCount(total, "lezione", "lezioni"), englishCount(total, "lesson", "lessons"))
        return countsKnown ? tr("\(count) · \(done) fatte", "\(count) · \(done) done") : count
    }

    /// The cover's counts (`.cm`): «10 da guardare · ~15 h», «14 di 24 fatte». Empty while unknown.
    var coverCounts: [String] {
        guard countsKnown else { return [] }
        return [toWatch > 0 ? tr("\(toWatch) da guardare · ~\(hoursLeft) h", "\(toWatch) to watch · ~\(hoursLeft) h") : tr("Tutte fatte", "All done"),
                tr("\(done) di \(total) fatte", "\(done) of \(total) done")]
    }

    /// The cover's play button: «Riprendi la lezione 15», «Inizia la lezione 16».
    var ctaTitle: String? {
        guard let target else { return nil }
        let resume = target.isStarted
        guard let number = target.number else {
            return resume ? tr("Riprendi «\(target.title)»", "Resume “\(target.title)”") : tr("Inizia «\(target.title)»", "Start “\(target.title)”")
        }
        return resume ? tr("Riprendi la lezione \(number)", "Resume lesson \(number)") : tr("Inizia la lezione \(number)", "Start lesson \(number)")
    }
}

/// Selection on the list (`select` in the prototype): a plain click selects only that lesson (a
/// second click on the only selected one clears it); ⌘, ⇧ or ⌃ click adds or removes it.
nonisolated enum CourseSelection {
    static func tap(_ id: String, current: Set<String>, extend: Bool) -> Set<String> {
        if extend {
            var next = current
            if next.contains(id) { next.remove(id) } else { next.insert(id) }
            return next
        }
        return current == [id] ? [] : [id]
    }

    /// Selection can only name lessons that are listed: a filter or a search that hides a selected
    /// lesson takes it off the selection, so «3 lezioni selezionate» never counts a hidden one.
    static func prune(_ current: Set<String>, visible: [String]) -> Set<String> {
        current.intersection(visible)
    }

    /// ⌘A «Seleziona tutte le lezioni da fare».
    static func allToDo(in model: CourseLessonsModel) -> Set<String> {
        Set(model.shownIDs.filter { model.byID[$0].map { $0.known && !$0.isDone } == true })
    }

    /// «3 lezioni selezionate».
    static func text(_ count: Int) -> String {
        count == 1 ? tr("1 lezione selezionata", "1 lesson selected") : tr("\(count) lezioni selezionate", "\(count) lessons selected")
    }

    /// The lessons «Segna come fatte» ticks: those that are not done and whose tick can be saved.
    static func toMarkDone(_ selected: Set<String>, in model: CourseLessonsModel) -> [String] {
        model.shownIDs.filter { selected.contains($0) && model.byID[$0].map { $0.known && !$0.isDone && $0.canEdit } == true }
    }

    /// The lessons «Watchlist» adds: those not in it yet.
    static func toBookmark(_ selected: Set<String>, in model: CourseLessonsModel) -> [String] {
        model.shownIDs.filter { selected.contains($0) && model.byID[$0].map { !$0.inWatchlist } == true }
    }
}

/// Dates, lengths and row lines as the page writes them.
nonisolated enum CourseLessonsFormat {
    /// «gio 29 ott», in the app's language and the calendar's time zone.
    static func day(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        date.formatted(Date.FormatStyle(locale: locale, timeZone: calendar.timeZone).weekday(.abbreviated).day().month(.abbreviated))
    }

    /// «Settimana del 26 ott» (`fmtShort` of the week's Monday).
    static func weekTitle(_ monday: Date, calendar: Calendar, locale: Locale) -> String {
        let short = monday.formatted(Date.FormatStyle(locale: locale, timeZone: calendar.timeZone).day().month(.abbreviated))
        return tr("Settimana del \(short)", "Week of \(short)")
    }

    /// «36 min», «1 h 31», «2 h 00» (`hm` in the prototype).
    static func length(minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        return hours > 0 ? "\(hours) h \(rest < 10 ? "0" : "")\(rest)" : "\(rest) min"
    }

    /// The right-hand text: what is left of a lesson in progress («36 min rimasti»), else its length.
    static func meta(_ lesson: CourseLesson) -> String {
        guard let minutes = lesson.minutes else { return lesson.rawDuration }
        guard lesson.known, !lesson.isDone, lesson.fraction > 0 else { return length(minutes: minutes) }
        let left = Int((Double(minutes) * (1 - min(max(lesson.fraction, 0), 1))).rounded())
        return tr("\(length(minutes: left)) rimasti", "\(length(minutes: left)) left")
    }

    /// The line under the title: «Nuova · gio 29 ott», plus the kind when it is not a plain
    /// lesson («gio 29 ott · Laboratorio»), which the old table showed in its own column.
    static func subtitle(_ lesson: CourseLesson, calendar: Calendar, locale: Locale) -> String {
        var line = day(lesson.date, calendar: calendar, locale: locale)
        if lesson.isNew && !lesson.isDone { line = tr("Nuova · ", "New · ") + line }
        let names = RecmanPresentation.kindNames(lesson.kind)
        if names.italian != "Lezione", !names.italian.isEmpty { line += " · " + tr(names.italian, names.english) }
        return line
    }

    static func row(_ lesson: CourseLesson, hueIndex: Int, calendar: Calendar, locale: Locale) -> CourseLessonRowModel {
        CourseLessonRowModel(
            id: lesson.id, title: lesson.rowTitle, subtitle: subtitle(lesson, calendar: calendar, locale: locale), hueIndex: hueIndex,
            isDone: lesson.known && lesson.isDone, isNew: lesson.isNew, progress: lesson.isStarted ? lesson.fraction : nil, meta: meta(lesson),
            isInWatchlist: lesson.inWatchlist, checkboxVisible: lesson.known, checkboxEnabled: lesson.known && lesson.canEdit,
            playEnabled: lesson.canPlay, isOpening: lesson.isOpening)
    }
}

extension CourseLessonsKeyboard {
    /// The command a key press runs while the list has focus: ⌘A selects the lessons to do, ⌘D
    /// adds the selection to the Watchlist, ⇧F marks it done. Handled by the list, not bound to
    /// the window: an invisible window-wide ⇧F would swallow a capital F typed in the search
    /// field. `key` is the typed character, either case.
    static func command(key: String, command: Bool, shift: Bool, option: Bool = false, control: Bool = false) -> CourseLessonCommand? {
        guard !option, !control else { return nil }
        switch (key.lowercased(), command, shift) {
        case ("a", true, false): return .selectAllToDo
        case ("d", true, false): return .addToWatchlist
        case ("f", false, true): return .markDone
        default: return nil
        }
    }
}

extension CourseLessonsModel {
    /// The slim sign-in strip above the list: shown whenever the Polimi session is missing or
    /// being restored, with cached rows (the old page's strip over a saved list), without them, and
    /// on a cover with nothing to play. Not when the pane's full-size state already is the
    /// invitation, which carries the same button.
    static func showsSignInBanner(access: RecordingsAccess, fullState: RecordingsPresentation.ArchivePart?) -> Bool {
        switch access {
        case .off, .ready: return false
        case .signingIn, .needsSignIn:
            switch fullState {
            case .signIn?, .signingIn?: return false
            default: return true
            }
        }
    }
}
