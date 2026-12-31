import BeepbarCore
import Foundation
import SwiftUI

// Home's «I tuoi corsi» pane in its several dispositions (design revision of 15 Dec, `homeLayout`
// in `docs/new-ui/design/Prototipo.dc.html`, `h2build` and friends). Everything that decides what
// a layout shows (which courses sit on which day, how big a mosaic tile is, which lessons a
// semester column stacks) lives here as pure `nonisolated` values and functions, so it is tested
// without a window; `HomeLayoutViews.swift` only draws these values.

/// The dispositions of Home's course pane.
///
/// - `colonna` is today's Home (the prototype's default, `homeLayout: colonna`): one card per
///   course. It stays the default for everybody, including users updating from a release that had
///   no choice: their Home does not change under them.
/// - `settimana`, `mosaico` and `semestre` are the three new proposals (A time, B quantity, C
///   history); the design recommends `mosaico`.
///
/// The choice is offered in the Home course pane and the Vista menu, «Disposizione dei corsi»,
/// and stored in `UserDefaults` under `storageKey`. An unknown stored value resolves to `standard`.
nonisolated enum HomeLayout: String, CaseIterable, Sendable {
    case colonna, settimana, mosaico, semestre

    static let storageKey = "io.github.tvaccari.beepbar.homeLayout.v1"
    /// What a user who never chose sees: today's Home.
    static let standard: HomeLayout = .colonna

    /// The layout stored under `raw`, `standard` for nothing or a value this version does not know.
    static func resolve(_ raw: String?) -> HomeLayout { raw.flatMap(HomeLayout.init(rawValue:)) ?? standard }

    /// The layout in force: the stored choice, or in a debug harness the `--home-layout=` flag,
    /// which never writes anything.
    static var current: HomeLayout {
#if DEBUG
        if let flag = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--home-layout=") }) {
            return resolve(String(flag.dropFirst("--home-layout=".count)))
        }
#endif
        return resolve(UserDefaults.standard.string(forKey: storageKey))
    }

    var title: String {
        switch self {
        case .colonna: tr("Una scheda per corso", "One card per course")
        case .settimana: tr("Settimana", "Week")
        case .mosaico: tr("Mosaico", "Mosaic")
        case .semestre: tr("Il semestre", "The semester")
        }
    }

    /// The pane's title in the mockup's header (`.ph`).
    var paneTitle: String {
        switch self {
        case .colonna: tr("I tuoi corsi", "Your courses")
        case .settimana: tr("Questa settimana", "This week")
        case .mosaico: tr("Arretrato", "Backlog")
        case .semestre: tr("Il semestre", "The semester")
        }
    }

    func paneNote(_ model: HomeModel) -> String {
        switch self {
        case .colonna: model.summary
        case .settimana: ""
        case .mosaico: tr("ore da guardare, per corso", "hours to watch, per course")
        case .semestre: tr("ore di lezione per settimana", "lecture hours per week")
        }
    }

    /// The columns of the page (`.home` grid): 2fr / 3fr, and 5fr / 6fr for the three new ones.
    var columns: (left: CGFloat, right: CGFloat) {
        switch self {
        case .colonna: ComponentMetrics.homeColumns
        case .settimana, .mosaico, .semestre: (5, 6)
        }
    }
}

// MARK: Course inputs

/// A synced course as the layouts see it: its card (counts, status, next lesson) and its lessons.
nonisolated struct HomeLayoutCourse: Equatable, Identifiable {
    let card: HomeCard
    /// Oldest first.
    let lessons: [HomeLesson]
    /// A lesson of the course is shown on the days it is usually given (see `lectureWeekdays`).
    let weekdays: Set<Int>

    var id: Int64 { card.link.id }
    var link: ShellCourseLink { card.link }
    /// Lessons are left and the list is real (a pending list says nothing about «in pari»).
    var isLive: Bool { !card.isPending && card.hasLessons && card.toWatch > 0 }
    /// New files, as the mosaic counts them when recordings are off.
    var files: Int { card.newFiles }
    var hasBacklog: Bool { card.hasLessons && card.toWatch > 0 }
    var hours: Int { hasBacklog ? card.hoursLeft : 0 }
    /// How urgent the course is for «Parti da qui»: the status first (behind > a bit behind > almost),
    /// then the hours left; -1 for a course with nothing to catch up on.
    var rank: Int { isLive ? Self.severity(card.status) * 1000 + hours : -1 }

    static func severity(_ status: ProgressStatus) -> Int {
        switch status {
        case .behind: 3
        case .aBitBehind: 2
        case .almostCaughtUp: 1
        case .caughtUp: 0
        }
    }

    init(card: HomeCard, lessons: [HomeLesson], calendar: Calendar) {
        self.card = card
        self.lessons = lessons.sorted { ($0.date, $0.number ?? 0, $0.id) < ($1.date, $1.number ?? 0, $1.id) }
        self.weekdays = HomeLayoutMath.lectureWeekdays(self.lessons, calendar: calendar)
    }
}

/// Everything a layout needs besides the courses.
nonisolated struct HomeLayoutContext: Equatable {
    var now: Date
    var calendar: Calendar
    /// Recordings are off: no lessons, the layouts speak of files and days only.
    var recordingsOff = false
}

// MARK: Pure math

nonisolated enum HomeLayoutMath {
    /// «30 nov – 4 dic»: Monday to Friday of the week starting `monday` (`fmtShort`).
    static func weekRange(monday: Date, calendar: Calendar) -> String {
        let style = Date.FormatStyle(locale: BeepbarStyle.locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.abbreviated)
        let friday = addDays(monday, 4, calendar)
        return monday.formatted(style).replacingOccurrences(of: ".", with: "") + " – " + friday.formatted(style).replacingOccurrences(of: ".", with: "")
    }

    /// A day as a sortable number (`h2k`).
    static func dayKey(_ date: Date, _ calendar: Calendar) -> Int {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return (c.year ?? 0) * 10_000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }

    static func addDays(_ date: Date, _ n: Int, _ calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: n, to: calendar.startOfDay(for: date)) ?? date
    }

    /// The Monday of the week of `date` (`h2mon`), at the start of the day.
    static func monday(of date: Date, _ calendar: Calendar) -> Date {
        let weekday = calendar.component(.weekday, from: date)  // 1 = Sunday
        return addDays(date, -((weekday + 5) % 7), calendar)
    }

    /// The weekdays (`Calendar` numbering, 1 = Sunday) a course is usually given on, learned from
    /// its recent lessons: the app has no timetable, so the days that account for at least a fifth
    /// of the last 16 lessons count. A rescheduled one-off lesson does not add a day; a course whose
    /// lessons moved to other days follows them within a few weeks.
    static func lectureWeekdays(_ lessons: [HomeLesson], calendar: Calendar) -> Set<Int> {
        let recent = lessons.sorted { $0.date < $1.date }.suffix(16)
        guard !recent.isEmpty else { return [] }
        var counts: [Int: Int] = [:]
        for lesson in recent { counts[calendar.component(.weekday, from: lesson.date), default: 0] += 1 }
        return Set(counts.filter { $0.value * 5 >= recent.count }.keys)
    }

    // MARK: Treemap

    /// A rectangle in the unit-less box the treemap is computed in.
    struct Rect: Equatable {
        var x: Double, y: Double, w: Double, h: Double
    }

    /// The «squarified» treemap (Bruls, Huizing, van Wijk): `weights` in descending order become
    /// rectangles filling `width` × `height`, areas proportional to the weights, as square as the
    /// algorithm can make them. The same function as the prototype's `h2squarify`, including its
    /// row-by-row choice along the shorter side, so tiles land where the mockup puts them.
    static func squarify(weights: [Double], width: Double, height: Double) -> [Rect] {
        guard !weights.isEmpty, width > 0, height > 0 else { return [] }
        let total = weights.reduce(0, +)
        guard total > 0 else { return [] }
        let areas = weights.map { $0 / total * width * height }
        var out: [Rect] = []
        var index = 0
        var x = 0.0, y = 0.0, w = width, h = height
        func worst(_ row: ArraySlice<Double>, _ side: Double) -> Double {
            let sum = row.reduce(0, +)
            let mx = row.max() ?? 0, mn = row.min() ?? 0
            return max(side * side * mx / (sum * sum), sum * sum / (side * side * mn))
        }
        while index < areas.count {
            let side = min(w, h)
            var end = index + 1
            while end < areas.count, worst(areas[index...end], side) <= worst(areas[index..<end], side) { end += 1 }
            let row = areas[index..<end]
            let sum = row.reduce(0, +)
            if w >= h {
                let columnWidth = sum / h
                var cy = y
                for a in row { let rh = a / columnWidth; out.append(Rect(x: x, y: cy, w: columnWidth, h: rh)); cy += rh }
                x += columnWidth; w -= columnWidth
            } else {
                let rowHeight = sum / w
                var cx = x
                for a in row { let rw = a / rowHeight; out.append(Rect(x: cx, y: y, w: rw, h: rowHeight)); cx += rw }
                y += rowHeight; h -= rowHeight
            }
            index = end
        }
        return out
    }

    /// The share a course takes of the mosaic: its hours left (never below 4 h, so a nearly caught
    /// up course keeps a readable tile), normalised, and never under a floor so that with many
    /// courses no tile shrinks below a readable size (`fl`: 20 % for up to 3 courses, 0.7 / n
    /// beyond, so 7 courses get ≥ 10 % each). Sorted descending, ties keeping the course order
    /// (a stable sort: with every course in pari the tiles are equal and keep the list order).
    static func mosaicWeights(raw: [Double]) -> [(index: Int, weight: Double)] {
        let sum = raw.reduce(0, +)
        let total = sum > 0 ? sum : 1
        let floorShare = min(0.2, 0.7 / Double(max(1, raw.count)))
        return raw.enumerated().map { (index: $0.offset, weight: max($0.element / total, floorShare)) }
            .sorted { $0.weight != $1.weight ? $0.weight > $1.weight : $0.index < $1.index }
    }

    /// The tile's content class from its size in the 428 × 420 reference box (`size` in `h2mosaic`).
    enum TileSize: Equatable { case xl, lg, md, sm }
    static func tileSize(width: Double, height: Double) -> TileSize {
        if width >= 250, height >= 200 { return .xl }
        if width >= 140, height >= 130 { return .lg }
        if width >= 100, height >= 90 { return .md }
        return .sm
    }
}

// MARK: Parti da qui

/// The action under Settimana and Semestre (and the hot tile of Mosaico): the course furthest
/// behind, with the lesson to resume or start (`h2go`).
nonisolated enum HomeGo: Equatable {
    case play(Play)
    /// Recordings are off and files are waiting.
    case files(count: Int)
    /// Nothing to catch up on: «Tutto in pari» (or «Niente di nuovo» without recordings).
    case calm(title: String, why: String)
    case pending(title: String)

    struct Play: Equatable {
        let courseID: Int64
        let abbreviation: String
        let hueIndex: Int
        let lesson: HomeLesson
        let polimi: Bool
        /// «Il più indietro · ~17 h».
        let why: String
        var eyebrow: String { tr("Parti da \(abbreviation)", "Start from \(abbreviation)") }
        var title: String {
            guard let number = lesson.number else { return lesson.title }
            return "L\(number)" + (lesson.title.isEmpty ? "" : " · \(lesson.title)")
        }
        var button: String {
            polimi ? tr("Accedi", "Sign in") : lesson.fraction > 0 ? tr("Riprendi", "Resume") : tr("Inizia", "Start")
        }
    }

    static func make(courses: [HomeLayoutCourse], context: HomeLayoutContext) -> HomeGo {
        let live = courses.enumerated().filter { $0.element.isLive }
            .sorted { $0.element.rank != $1.element.rank ? $0.element.rank > $1.element.rank : $0.offset < $1.offset }
            .map(\.element)
        let today = HomeToday.make(courses: courses, context: context)
        if context.recordingsOff {
            let n = courses.reduce(0) { $0 + $1.files }
            return n > 0 ? .files(count: n) : .calm(title: tr("Niente di nuovo", "Nothing new"), why: today.today)
        }
        guard let first = live.first, let lesson = first.card.next else {
            if let pending = courses.first(where: { $0.card.isPending }) {
                return .pending(title: pending.card.pendingNote ?? "")
            }
            return .calm(title: tr("Tutto in pari", "All caught up"),
                         why: today.next.isEmpty ? tr("Hai visto tutte le lezioni", "You have watched every lesson") : tr("Prossima lezione · \(today.next)", "Next lesson · \(today.next)"))
        }
        let lead: String
        if courses.contains(where: { $0.card.isPending }) {
            lead = tr("Lezione disponibile", "Available lesson")
        } else if live.count > 1 {
            lead = first.card.status == .behind ? tr("Il più indietro", "Furthest behind") : tr("Il più da recuperare", "Most to catch up")
        } else {
            lead = tr("Ti resta solo questo", "This is all that is left")
        }
        return .play(Play(courseID: first.id, abbreviation: first.link.abbreviation, hueIndex: first.link.hueIndex, lesson: lesson,
                          polimi: first.card.needsPlaySignIn, why: lead + " · ~\(first.card.hoursLeft) h"))
    }
}

/// «Oggi in aula · AMSC, QP» and «Domani · NAML, NMPDE» (`todayText`, `nextText`): which courses
/// have a lecture today and on the next day that has one, from the learned weekdays.
nonisolated struct HomeToday: Equatable {
    let today: String
    /// «Domani · NAML, NMPDE», empty when no course has a lecture day.
    let next: String

    static func make(courses: [HomeLayoutCourse], context: HomeLayoutContext) -> HomeToday {
        let cal = context.calendar
        func on(_ date: Date) -> [String] {
            let weekday = cal.component(.weekday, from: date)
            return courses.filter { $0.weekdays.contains(weekday) }.map(\.link.abbreviation)
        }
        let todayOn = on(context.now)
        let today = todayOn.isEmpty ? tr("Oggi niente lezioni", "No lectures today") : tr("Oggi in aula · ", "In class today · ") + todayOn.joined(separator: ", ")
        var next = ""
        for k in 1..<8 {
            let date = HomeLayoutMath.addDays(context.now, k, cal)
            let names = on(date)
            if !names.isEmpty { next = (k == 1 ? tr("Domani", "Tomorrow") : HomeFormat.day(date, calendar: cal)) + " · " + names.joined(separator: ", "); break }
        }
        return HomeToday(today: today, next: next)
    }
}

// MARK: Settimana

nonisolated struct HomeWeekSlot: Equatable, Identifiable {
    enum Kind: Equatable { case done, part, todo, wait, today, next, past }
    var id: String { "\(courseID)@\(dayKey)" }
    let courseID: Int64
    let dayKey: Int
    let kind: Kind
    let lesson: HomeLesson?
    /// «L24 · Fatta», «L20 · 1 h 44», «L15 · 62%», «In arrivo», «Oggi in aula», or nothing.
    let line: String
    let isNew: Bool
    /// A lesson of an earlier week the grid shows compactly.
    let compact: Bool
}

nonisolated struct HomeWeekDay: Equatable, Identifiable {
    var id: Int { key }
    let key: Int
    let date: Date
    let isToday: Bool
    let slots: [HomeWeekSlot]
}

nonisolated struct HomeWeek: Equatable, Identifiable {
    var id: Date { monday }
    let monday: Date
    let isCurrent: Bool
    let days: [HomeWeekDay]
    /// Any day with more than two courses: the slots shrink their padding and hide the new chip's room (`.dn`).
    var isDense: Bool { days.contains { $0.slots.count > 2 } }
}

/// The older backlog bar under the weeks (`older`): one segment per course, its width the hours.
nonisolated struct HomeOlder: Equatable {
    struct Segment: Equatable, Identifiable {
        var id: Int64 { courseID }
        let courseID: Int64
        let lessons: Int
        let hours: Double
    }
    let segments: [Segment]
    var lessons: Int { segments.reduce(0) { $0 + $1.lessons } }
    var roundedHours: Int { Int(segments.reduce(0) { $0 + $1.hours }.rounded()) }
    var text: String {
        let n = lessons
        return n == 1 ? tr("1 lezione più indietro · ~\(roundedHours) h", "1 lesson further behind · ~\(roundedHours) h")
                      : tr("\(n) lezioni più indietro · ~\(roundedHours) h", "\(n) lessons further behind · ~\(roundedHours) h")
    }
}

nonisolated struct HomeWeekPlan: Equatable {
    let weeks: [HomeWeek]
    let older: HomeOlder
    /// Lessons the grid already shows, so the right column leaves them out («nessun doppione»).
    let featured: Set<String>

    static func make(courses: [HomeLayoutCourse], context: HomeLayoutContext) -> HomeWeekPlan {
        let cal = context.calendar
        let todayKey = HomeLayoutMath.dayKey(context.now, cal)
        let mon0 = HomeLayoutMath.monday(of: context.now, cal)
        var featured = Set<String>()
        func slot(_ course: HomeLayoutCourse, _ date: Date, _ key: Int, compact: Bool) -> HomeWeekSlot {
            let lesson = context.recordingsOff ? nil : course.lessons.first { HomeLayoutMath.dayKey($0.date, cal) == key }
            if let lesson { featured.insert(lesson.id) }
            let kind: HomeWeekSlot.Kind
            if let lesson { kind = lesson.isDone ? .done : lesson.fraction > 0 ? .part : .todo }
            else if context.recordingsOff { kind = key < todayKey ? .past : key == todayKey ? .today : .next }
            else { kind = key < todayKey ? .wait : key == todayKey ? .today : .next }
            let line: String
            switch kind {
            // A lesson added by hand has no number (#918): its slot says only the state.
            case .done: line = lesson?.number.map { tr("L\($0) · Fatta", "L\($0) · Done") } ?? tr("Fatta", "Done")
            case .todo:
                let length = lesson?.minutes.map(HomeFormat.hm) ?? ""
                // A linked lesson often has no length yet (learnt later from Webex): with neither,
                // the slot would be empty, so it says the title.
                line = lesson?.number.map { "L\($0) · " + length } ?? (length.isEmpty ? lesson?.title ?? "" : length)
            case .part:
                let watched = "\(Int(((lesson?.fraction ?? 0) * 100).rounded()))%"
                line = lesson?.number.map { "L\($0) · " + watched } ?? watched
            case .wait: line = tr("In arrivo", "Coming")
            case .today: line = tr("Oggi in aula", "In class today")
            case .next, .past: line = ""
            }
            return HomeWeekSlot(courseID: course.id, dayKey: key, kind: kind, lesson: lesson, line: line,
                                isNew: lesson.map { $0.isNew && !$0.isDone } ?? false, compact: compact)
        }
        let weeks = (0..<2).map { back -> HomeWeek in
            let monday = HomeLayoutMath.addDays(mon0, -7 * back, cal)
            let days = (0..<5).map { offset -> HomeWeekDay in
                let date = HomeLayoutMath.addDays(monday, offset, cal)
                let key = HomeLayoutMath.dayKey(date, cal)
                let weekday = cal.component(.weekday, from: date)
                let slots = courses.filter { $0.weekdays.contains(weekday) }.map { slot($0, date, key, compact: back > 0) }
                return HomeWeekDay(key: key, date: date, isToday: key == todayKey, slots: slots)
            }
            return HomeWeek(monday: monday, isCurrent: back == 0, days: days)
        }
        // The backlog older than the previous week, per course.
        let cut = HomeLayoutMath.dayKey(HomeLayoutMath.addDays(mon0, -7, cal), cal)
        let segments: [HomeOlder.Segment] = context.recordingsOff ? [] : courses.compactMap { course in
            let old = course.lessons.filter { !$0.isDone && HomeLayoutMath.dayKey($0.date, cal) < cut }
            guard !old.isEmpty else { return nil }
            let hours = old.reduce(0.0) { $0 + Double($1.minutes ?? 0) * (1 - min(max($1.fraction, 0), 1)) } / 60
            return HomeOlder.Segment(courseID: course.id, lessons: old.count, hours: hours)
        }
        return HomeWeekPlan(weeks: weeks, older: HomeOlder(segments: segments), featured: featured)
    }
}

// MARK: Mosaico

nonisolated struct HomeMosaicTile: Equatable, Identifiable {
    var id: Int64 { courseID }
    let courseID: Int64
    /// Position and size as fractions (0...1) of the mosaic box.
    let frame: HomeLayoutMath.Rect
    let size: HomeLayoutMath.TileSize
    /// The tile of «Parti da qui» (never when everything is in pari).
    let hot: Bool
    /// The tile writes the course's full name rather than its abbreviation (`size xl` or wider than 200).
    let fullName: Bool
}

nonisolated struct HomeMosaicPlan: Equatable {
    /// The reference box the treemap is computed in (`W`, `H` in `h2mosaic`): the real box only
    /// scales the result, so the tiles' proportions do not depend on the window's size.
    static let referenceWidth = 428.0
    static let referenceHeight = 420.0

    let tiles: [HomeMosaicTile]
    /// Every course is in pari: equal tiles, a check on each, no hours.
    let allCaughtUp: Bool
    /// The big number's text and unit («43» + «h»), or «In pari».
    let bigNumber: String
    let bigUnit: String
    let caption: String
    let caption2: String
    /// Courses with nothing left, shown as chips under the tiles (not when all are).
    let caughtUp: [Int64]
    let subtitle: String
    let today: HomeToday
    let isEmpty: Bool

    static func make(courses: [HomeLayoutCourse], go: HomeGo, context: HomeLayoutContext) -> HomeMosaicPlan {
        let off = context.recordingsOff
        let allDone = !courses.isEmpty && courses.allSatisfy { $0.card.toWatch == 0 && !$0.card.isPending }
        let pariAll = !off && allDone
        let pool = courses.filter { off ? $0.files > 0 : pariAll ? true : $0.hasBacklog }
        let raw = pool.map { off ? Double(max($0.files, 1)) : pariAll ? 1 : Double(max($0.hours, 4)) }
        let ordered = HomeLayoutMath.mosaicWeights(raw: raw)
        let rects = HomeLayoutMath.squarify(weights: ordered.map(\.weight), width: referenceWidth, height: referenceHeight)
        var hotID: Int64?
        if case .play(let play) = go, !pariAll { hotID = play.courseID }
        var tiles: [HomeMosaicTile] = []
        for (position, rect) in rects.enumerated() {
            let course = pool[ordered[position].index]
            let size = HomeLayoutMath.tileSize(width: rect.w, height: rect.h)
            tiles.append(HomeMosaicTile(
                courseID: course.id,
                frame: HomeLayoutMath.Rect(x: rect.x / referenceWidth, y: rect.y / referenceHeight, w: rect.w / referenceWidth, h: rect.h / referenceHeight),
                size: size, hot: course.id == hotID, fullName: size == .xl || rect.w >= 200))
        }
        // The tiles keep the course order for a stable identity, whatever the treemap's order.
        let order = Dictionary(uniqueKeysWithValues: courses.enumerated().map { ($0.element.id, $0.offset) })
        tiles.sort { (order[$0.courseID] ?? 0) < (order[$1.courseID] ?? 0) }
        let today = HomeToday.make(courses: courses, context: context)
        let files = courses.reduce(0) { $0 + $1.files }
        let hours = courses.reduce(0) { $0 + $1.hours }
        let lessons = courses.reduce(0) { $0 + ($1.hasBacklog ? $1.card.toWatch : 0) }
        let weekMinutes = Double(courses.reduce(0) { $0 + $1.weekdays.count * typicalMinutes($1) }) / 60
        let weeks = weekMinutes > 0 ? Double(hours) / weekMinutes : 0
        let weeksText: String = weeks < 0.75 ? tr("meno di una settimana di lezioni", "less than a week of lectures")
            : weeks.rounded() <= 1 ? tr("circa una settimana di lezioni", "about a week of lectures")
            : tr("circa \(Int(weeks.rounded())) settimane di lezioni", "about \(Int(weeks.rounded())) weeks of lectures")
        let big: String, unit: String, cap: String, cap2: String, sub: String
        if off {
            big = "\(files)"; unit = files == 1 ? tr("file nuovo", "new file") : tr("file nuovi", "new files")
            cap = files > 0 ? tr("Registrazioni non attive", "Recordings are off") : tr("Niente di nuovo", "Nothing new")
            cap2 = files > 0 ? tr("solo materiali", "materials only") : tr("dall'ultima sincronizzazione", "since the last sync")
            sub = tr("solo materiali", "materials only")
        } else if allDone {
            big = tr("In pari", "All caught up"); unit = ""
            cap = tr("Hai visto tutte le lezioni", "You have watched every lesson")
            cap2 = today.next.isEmpty ? "" : tr("Prossima lezione · \(today.next)", "Next lesson · \(today.next)")
            sub = tr("in pari", "caught up")
        } else if lessons == 0, let unknown = courses.first(where: { $0.card.isPending && !$0.card.hasLessons }) {
            big = "—"; unit = ""
            cap = unknown.card.pendingNote ?? ""; cap2 = ""
            sub = tr("ore da guardare, per corso", "hours to watch, per course")
        } else {
            big = "\(hours)"; unit = "h"
            cap = lessons == 1 ? tr("1 lezione da guardare", "1 lesson to watch") : tr("\(lessons) lezioni da guardare", "\(lessons) lessons to watch")
            cap2 = weeksText
            sub = tr("ore da guardare, per corso", "hours to watch, per course")
        }
        let chips = off || pariAll ? [] : courses.filter { $0.card.toWatch == 0 && !$0.card.isPending }.map(\.id)
        return HomeMosaicPlan(tiles: tiles, allCaughtUp: pariAll, bigNumber: big, bigUnit: unit, caption: cap, caption2: cap2, caughtUp: chips,
                              subtitle: sub, today: today, isEmpty: tiles.isEmpty)
    }

    /// A course's usual lecture length in minutes (the median of its lessons', 90 when unknown).
    static func typicalMinutes(_ course: HomeLayoutCourse) -> Int {
        let values = course.lessons.compactMap(\.minutes).sorted()
        return values.isEmpty ? 90 : values[values.count / 2]
    }
}

// MARK: Semestre

nonisolated struct HomeSemesterSegment: Equatable, Identifiable {
    enum State: Equatable { case done, part, todo, wait, future, none }
    let id: String
    let courseID: Int64
    let state: State
    /// Height as a share (0...1) of the chart's tallest value.
    let share: Double
    let lesson: HomeLesson?
    let isNew: Bool
    /// The watched share of a started lesson (0...1), for the fill.
    let progress: Double
    let dayKey: Int
}

nonisolated struct HomeSemesterColumn: Equatable, Identifiable {
    var id: Date { monday }
    let monday: Date
    let isCurrent: Bool
    let segments: [HomeSemesterSegment]
}

nonisolated struct HomeSemesterPlan: Equatable {
    /// The chart's top in hours: the tallest week rounded up to a multiple of 5, at least 5.
    let maxHours: Int
    let columns: [HomeSemesterColumn]
    /// Gridlines (hours) drawn inside the chart.
    let gridHours: [Int]
    /// Month labels with the column index they start at.
    let months: [(label: String, column: Int)]
    let subtitle: String

    static func == (l: HomeSemesterPlan, r: HomeSemesterPlan) -> Bool {
        l.maxHours == r.maxHours && l.columns == r.columns && l.gridHours == r.gridHours && l.subtitle == r.subtitle
            && l.months.map(\.label) == r.months.map(\.label) && l.months.map(\.column) == r.months.map(\.column)
    }

    /// At most this many weeks fit the chart (`wm.slice(-14)`).
    static let maxWeeks = 14

    static func make(courses: [HomeLayoutCourse], context: HomeLayoutContext) -> HomeSemesterPlan {
        let cal = context.calendar
        let todayKey = HomeLayoutMath.dayKey(context.now, cal)
        let mon0 = HomeLayoutMath.monday(of: context.now, cal)
        var first = mon0
        for course in courses { for lesson in course.lessons {
            let m = HomeLayoutMath.monday(of: lesson.date, cal)
            if m < first { first = m }
        } }
        var mondays: [Date] = []
        var m = first
        while m <= mon0 { mondays.append(m); m = HomeLayoutMath.addDays(m, 7, cal) }
        mondays = Array(mondays.suffix(maxWeeks))
        struct Item { let course: HomeLayoutCourse; let lesson: HomeLesson?; let key: Int; let minutes: Int; let index: Int }
        let weeksItems: [(monday: Date, items: [Item])] = mondays.map { monday in
            let lo = HomeLayoutMath.dayKey(monday, cal), hi = HomeLayoutMath.dayKey(HomeLayoutMath.addDays(monday, 6, cal), cal)
            var items: [Item] = []
            for (index, course) in courses.enumerated() {
                for lesson in course.lessons {
                    let key = HomeLayoutMath.dayKey(lesson.date, cal)
                    if key >= lo, key <= hi { items.append(Item(course: course, lesson: lesson, key: key, minutes: lesson.minutes ?? HomeMosaicPlan.typicalMinutes(course), index: index)) }
                }
                // The current week also shows the lecture days with no recording yet, as dashed blocks.
                if lo == HomeLayoutMath.dayKey(mon0, cal) {
                    for offset in 0..<5 {
                        let date = HomeLayoutMath.addDays(monday, offset, cal)
                        let key = HomeLayoutMath.dayKey(date, cal)
                        if course.weekdays.contains(cal.component(.weekday, from: date)), !course.lessons.contains(where: { HomeLayoutMath.dayKey($0.date, cal) == key }) {
                            items.append(Item(course: course, lesson: nil, key: key, minutes: HomeMosaicPlan.typicalMinutes(course), index: index))
                        }
                    }
                }
            }
            items.sort { $0.key != $1.key ? $0.key < $1.key : $0.index < $1.index }
            return (monday, items)
        }
        let tallest = weeksItems.map { Double($0.items.reduce(0) { $0 + $1.minutes }) / 60 }.max() ?? 0
        let maxHours = max(5, Int((tallest / 5).rounded(.up)) * 5)
        let columns = weeksItems.map { week in
            HomeSemesterColumn(monday: week.monday, isCurrent: week.monday == mon0, segments: week.items.map { item in
                let state: HomeSemesterSegment.State
                if context.recordingsOff { state = .none }
                else if let lesson = item.lesson { state = lesson.isDone ? .done : lesson.fraction > 0 ? .part : .todo }
                else { state = item.key < todayKey ? .wait : .future }
                return HomeSemesterSegment(id: "\(item.course.id)@\(item.key)", courseID: item.course.id, state: state,
                                           share: Double(item.minutes) / 60 / Double(maxHours), lesson: item.lesson,
                                           isNew: item.lesson.map { $0.isNew && !$0.isDone } ?? false,
                                           progress: item.lesson?.fraction ?? 0, dayKey: item.key)
            })
        }
        let step = maxHours <= 10 ? 2 : 5
        let grid = Array(stride(from: step, to: maxHours, by: step))
        var months: [(String, Int)] = []
        for (i, monday) in mondays.enumerated() where i == 0 || cal.component(.month, from: monday) != cal.component(.month, from: mondays[i - 1]) {
            months.append((monday.formatted(Date.FormatStyle(locale: BeepbarStyle.locale, calendar: cal, timeZone: cal.timeZone).month(.abbreviated)), i))
        }
        let total = courses.reduce(0) { $0 + $1.card.total }, done = courses.reduce(0) { $0 + $1.card.doneCount }
        let sub = context.recordingsOff ? tr("solo il ritmo delle lezioni", "lecture rhythm only")
            : tr("\(done) di \(total) lezioni viste", "\(done) of \(total) lessons watched")
        return HomeSemesterPlan(maxHours: maxHours, columns: columns, gridHours: grid, months: months, subtitle: sub)
    }
}
