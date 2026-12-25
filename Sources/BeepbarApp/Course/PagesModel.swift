import BeepbarEngine
import Foundation
import BeepbarCore

// The decisions behind the Courses and Activity pages, kept as pure `nonisolated`
// functions on plain values so Swift Testing covers them without SwiftUI. The pages only draw
// what these return. Nothing here reads a controller, so a sync progress tick cannot reach it.

// MARK: - Courses

/// How a course's row says it fared in the last sync (the Status column).
enum CourseStatus: Equatable {
    /// No sync yet, or the course is not syncing: the cell stays blank.
    case unknown
    case upToDate
    /// New files, updated files and files moved to follow Moodle, in that order.
    case changes(added: Int, updated: Int, moved: Int)
    /// Only files whose local copy was kept (edited here, moved or changed on Moodle).
    case keptCopy(Int)
    /// Some files could not be updated.
    case notUpdated(Int)
    /// The course's contents could not be read at all.
    case notSynced

    /// Orange statuses are the ones that need a look.
    var needsAttention: Bool {
        switch self {
        case .notSynced, .notUpdated, .keptCopy: true
        default: false
        }
    }

    /// Resolved at display time, never stored, so it follows a language switch.
    var title: String {
        switch self {
        case .unknown: ""
        case .upToDate: tr("Aggiornato", "Up to date")
        case .notSynced: tr("Non sincronizzato", "Not synced")
        case .notUpdated(let count): tr(italianCount(count, "non aggiornato", "non aggiornati"), "\(count) not updated")
        case .keptCopy(let count): count == 1 ? tr("1 tua copia tenuta", "1 copy of yours kept") : tr("\(count) tue copie tenute", "\(count) copies of yours kept")
        case .changes(let added, let updated, let moved):
            [
                added > 0 ? (added == 1 ? tr("1 nuovo file", "1 new file") : tr("\(added) nuovi file", "\(added) new files")) : nil,
                updated > 0 ? (updated == 1 ? tr("1 file aggiornato", "1 updated file") : tr("\(updated) file aggiornati", "\(updated) updated files")) : nil,
                moved > 0 ? (moved == 1 ? tr("1 spostato", "1 moved") : tr("\(moved) spostati", "\(moved) moved")) : nil,
            ].compactMap { $0 }.joined(separator: " · ")
        }
    }
}

enum CoursesTableModel {
    /// The course's human name: the WeBeep full name without its leading code and trailing year
    /// label, exactly as the Recordings sidebar shows it (`RecmanCourseSidebar.courseName`; it
    /// keeps the original casing and applies no casing rule). The full name when the pattern
    /// does not match.
    nonisolated static func displayName(of course: RemoteCourseSummary) -> String {
        RecmanCourseSidebar.courseName(course)
    }

    /// The second line of a course: "058001 · 2026-27", built from whichever of the code and
    /// the academic year the names carry. Nil when they carry neither.
    nonisolated static func codeLine(of course: RemoteCourseSummary) -> String? {
        var code: String?
        var year: Int?
        if let key = RecmanCourseKey(course: course) {
            code = key.courseCode
            year = key.academicYear
        } else {
            for name in [course.shortName, course.displayName] {
                if code == nil, let match = name.range(of: #"^\s*[0-9]{6}(?=\s*-)"#, options: .regularExpression) {
                    code = name[match].trimmingCharacters(in: .whitespaces)
                }
                if year == nil, let match = name.range(of: #"(?<![0-9])20[0-9]{2}(?=\s*[-/]\s*(?:20[0-9]{2}|[0-9]{2})(?![0-9]))"#, options: .regularExpression) {
                    year = Int(name[match])
                }
            }
        }
        let yearLabel = year.map { "\($0)-" + String(format: "%02d", ($0 + 1) % 100) }
        let line = [code, yearLabel].compactMap { $0 }.joined(separator: " · ")
        return line.isEmpty ? nil : line
    }

    /// "1 corso" / "5 courses": the count shown beside a section title.
    nonisolated static func courseCountText(_ count: Int) -> String {
        tr(italianCount(count, "corso", "corsi"), englishCount(count, "course", "courses"))
    }

    /// The status of one course from the last sync's per-course counts. `perCourse` lists only the
    /// courses the sync had something to say about (changes, failures, kept files), so an enabled
    /// course missing from it reads "up to date". That includes a course enabled after the last
    /// sync, which has not been synced yet: no signal in the summary tells the two apart, so
    /// it shows "up to date" until the next sync.
    nonisolated static func status(courseID: Int64, isEnabled: Bool, perCourse: [CourseSyncCount]?) -> CourseStatus {
        status(isEnabled: isEnabled, hasSummary: perCourse != nil, count: perCourse?.first { $0.courseID == courseID })
    }

    /// Table callers index a summary once, avoiding a scan of all courses for every row.
    nonisolated static func status(isEnabled: Bool, hasSummary: Bool, count: CourseSyncCount?) -> CourseStatus {
        guard isEnabled, hasSummary else { return .unknown }
        guard let count else { return .upToDate }
        if count.courseFailure != nil { return .notSynced }
        if !count.failedItems.isEmpty { return .notUpdated(count.failedItems.count) }
        if count.added > 0 || count.updated > 0 || count.moved > 0 {
            return .changes(added: count.added, updated: count.updated, moved: count.moved)
        }
        let kept = count.movedItems.count - count.moved
        return kept > 0 ? .keptCopy(kept) : .upToDate
    }

    /// What the Courses table lets the user do to one row, from the state the controller exposes.
    struct RowAvailability: Equatable {
        let toggle: Bool
        let rename: Bool
        let organize: Bool
    }

    /// Which row actions are available. The course whose folder is being renamed is locked
    /// entirely (switch, Organize, Rename): changing its scope under the move would race the
    /// rename. Rename is also off on every other row while any rename runs, since the controller
    /// does one at a time and would silently ignore it.
    nonisolated static func availability(courseID: Int64, renamingCourseID: Int64?, isSyncActive: Bool, isLoadingCourses: Bool, isShowingSavedCourseList: Bool, recoveryBlocked: Bool, isConnected: Bool, hasRoot: Bool) -> RowAvailability {
        let busy = renamingCourseID == courseID
        return RowAvailability(
            toggle: !(isSyncActive || isLoadingCourses || isShowingSavedCourseList || busy),
            rename: !(isSyncActive || recoveryBlocked || isShowingSavedCourseList || renamingCourseID != nil),
            organize: !(isSyncActive || recoveryBlocked || !isConnected || !hasRoot || busy)
        )
    }

    /// The line under the status lines: the progress while a sync runs, otherwise the last result.
    enum SyncLine: Equatable { case progress, summary, pausedSince, detail, none }

    /// A Data Saver pause replaces the counts and the state's detail (spec, Home row), but "after a
    /// completed sync it still shows when that was": with a summary the line is `.pausedSince`,
    /// only the time headline, no counts and no Details. A pause with no summary draws nothing.
    /// A running sync is never paused, so its progress always shows.
    nonisolated static func syncLine(isSyncActive: Bool, hasSummary: Bool, dataSaverPauseVisible: Bool) -> SyncLine {
        if isSyncActive { return .progress }
        if dataSaverPauseVisible { return hasSummary ? .pausedSince : .none }
        return hasSummary ? .summary : .detail
    }

    /// Whether "Not syncing" has opened itself, kept from then on. It opens when the list has
    /// courses and none of them syncs (and no search is filtering), and stays open once opened:
    /// turning a course on from that list must not close the list under the pointer. A page that
    /// appears with a syncing course starts closed. Pure so the latch can be tested.
    nonisolated static func notSyncingLatch(current: Bool, syncingCount: Int, notSyncingCount: Int, query: String) -> Bool {
        current || (query.isEmpty && syncingCount == 0 && notSyncingCount > 0)
    }

    /// Whether the "Not syncing" section is open now: opened before (by the user or by itself),
    /// being searched, or the only section there is.
    nonisolated static func notSyncingIsOpen(latched: Bool, query: String, syncingCount: Int) -> Bool {
        latched || !query.isEmpty || syncingCount == 0
    }

    /// The search field is part of the toolbar only for a long list, and for as long as a query is
    /// active, so a filter can never linger unseen.
    nonisolated static func showsSearch(courseCount: Int, query: String) -> Bool {
        courseCount > 6 || !query.isEmpty
    }

    /// Courses matching the search text on folder, name or short name; all of them for a blank one.
    nonisolated static func matches(_ course: RemoteCourseSummary, folder: String, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return folder.localizedStandardContains(needle)
            || course.displayName.localizedStandardContains(needle)
            || course.shortName.localizedStandardContains(needle)
    }

    /// "5 of 12 courses syncing into ~/Polimi". The folder is left out when none is chosen.
    nonisolated static func subtitle(enabled: Int, total: Int, root: String?) -> String {
        guard total > 0 else { return "" }
        // The noun and the participle follow the total ("1 su 1 corso sincronizzato", "1 su 12 corsi sincronizzati").
        let italian = total == 1 ? "\(enabled) su 1 corso sincronizzato" : "\(enabled) su \(total) corsi sincronizzati"
        let english = "\(enabled) of \(englishCount(total, "course", "courses")) syncing"
        guard let root, !root.isEmpty else { return tr(italian, english) }
        return tr("\(italian) in \(root)", "\(english) into \(root)")
    }

    /// The sync folder as the user knows it: under the home folder as "~/Polimi".
    nonisolated static func displayPath(of url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}

/// One line of the Courses table; plain values only, so a row is redrawn only when its own
/// values change. Ids are the course ids Moodle gives.
struct CourseTableRow: Identifiable, Equatable {
    let course: RemoteCourseSummary
    /// The two lines of the Course column, worked out once when the row is built (a cell body
    /// must not run a regular expression per redraw).
    let name: String
    let codeLine: String?
    let folder: String
    let isEnabled: Bool
    let status: CourseStatus
    var id: Int64 { course.id }
}

/// The two sections of the Courses table, derived once per change of their inputs.
struct CourseTableSections: Equatable {
    var syncing: [CourseTableRow] = []
    var notSyncing: [CourseTableRow] = []
    var isEmpty: Bool { syncing.isEmpty && notSyncing.isEmpty }
}

// MARK: - Sync summary line

/// One fragment of the one-line summary ("3 new · 1 updated"), shared by Courses and Activity.
struct SyncSummaryPart: Equatable {
    /// The figure shown in heavier type; nil when the whole text is the fragment.
    let count: Int?
    let text: String
    let isProblem: Bool
}

/// A cheap stand-in for "the same summary": comparing two summaries walks every file of every
/// course, which a body evaluation must not do. A sync stamps its own completion time, so two
/// different summaries never share all of these.
struct SyncSummaryIdentity: Equatable {
    let completedAt: Date
    let added: Int
    let updated: Int
    let unchanged: Int
    let preservedLocal: Int
    let conflicts: Int
    let failures: Int
    let courseCount: Int

    init(_ summary: SyncCompletionSummary) {
        completedAt = summary.completedAt
        added = summary.added
        updated = summary.updated
        unchanged = summary.unchanged
        preservedLocal = summary.preservedLocal
        conflicts = summary.conflicts
        failures = summary.failures
        courseCount = summary.perCourse.count
    }
}

/// Which of the last sync's file news the student has already looked at (#384). The file badges
/// (a course row, Home's tile, the What's New count) have no stored seen state: they are tied to
/// ONE sync summary, so opening a course or Novità clears what that summary showed and a later
/// sync (another identity) makes them show again. In memory only, never persisted; a summary that
/// is gone (logout, site or account change) matches nothing, so stale marks are never applied.
struct FileNewsSeen: Equatable {
    private(set) var summary: SyncSummaryIdentity?
    private(set) var courses: Set<Int64> = []
    private(set) var news = false

    /// Courses whose news were seen, for `current`'s summary only.
    func seenCourses(for current: SyncSummaryIdentity?) -> Set<Int64> {
        current != nil && current == summary ? courses : []
    }
    func seesNews(for current: SyncSummaryIdentity?) -> Bool { current != nil && current == summary && news }

    mutating func openCourse(_ id: Int64, summary current: SyncSummaryIdentity?) {
        guard rebase(current) else { return }
        courses.insert(id)
    }
    mutating func openNews(summary current: SyncSummaryIdentity?) {
        guard rebase(current) else { return }
        news = true
    }
    /// Starts over when the summary changed; false when there is no summary to mark. A nil summary
    /// (a sync running) keeps the marks: a cancelled sync republishes the same summary, and reads
    /// already compare against the identity, so stale marks never apply to another summary.
    private mutating func rebase(_ current: SyncSummaryIdentity?) -> Bool {
        guard let current else { return false }
        if summary != current { self = FileNewsSeen(); summary = current }
        return true
    }
}

enum SyncSummaryLine {
    /// "Sync finished at 10:42" for today, "… on 29 Nov at 10:42" for another day this year and
    /// "… on 29 Nov 2025" for an earlier year, so an old result never reads as today's. `now`,
    /// the calendar and the locale come from the caller, which keeps this pure; the line is
    /// recomputed when the page is, never by a timer.
    nonisolated static func headline(completedAt: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        func style() -> Date.FormatStyle { Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone) }
        if calendar.isDate(completedAt, inSameDayAs: now) {
            let time = ClockText.time(completedAt, calendar: calendar)
            return tr("Sincronizzazione completata alle \(time)", "Sync finished at \(time)")
        }
        if calendar.component(.year, from: completedAt) == calendar.component(.year, from: now) {
            let day = completedAt.formatted(style().day().month(.abbreviated))
            let time = ClockText.time(completedAt, calendar: calendar)
            return tr("Sincronizzazione completata il \(day) alle \(time)", "Sync finished on \(day) at \(time)")
        }
        let day = completedAt.formatted(style().day().month(.abbreviated).year())
        return tr("Sincronizzazione completata il \(day)", "Sync finished on \(day)")
    }

    nonisolated static func parts(_ summary: SyncCompletionSummary) -> [SyncSummaryPart] {
        func part(_ value: Int, _ one: String, _ many: String, problem: Bool = false) -> SyncSummaryPart {
            SyncSummaryPart(count: value, text: " " + (value == 1 ? one : many), isProblem: problem)
        }
        var parts: [SyncSummaryPart] = []
        if summary.added > 0 { parts.append(part(summary.added, tr("nuovo", "new"), tr("nuovi", "new"))) }
        if summary.updated > 0 { parts.append(part(summary.updated, tr("aggiornato", "updated"), tr("aggiornati", "updated"))) }
        if summary.moved > 0 { parts.append(part(summary.moved, tr("spostato", "moved"), tr("spostati", "moved"))) }
        if summary.preservedLocal > 0 { parts.append(part(summary.preservedLocal, tr("tua modifica protetta", "local change kept"), tr("tue modifiche protette", "local changes kept"))) }
        // `failures` also counts whole courses that failed; split them like `partialDetail` does.
        let failedCourses = summary.perCourse.filter { $0.courseFailure != nil }.count
        let failedFiles = max(0, summary.failures - failedCourses)
        if failedCourses > 0 {
            parts.append(SyncSummaryPart(count: nil, text: failedCourses == 1 ? tr("1 corso non accessibile", "1 course not accessible") : tr("\(failedCourses) corsi non accessibili", "\(failedCourses) courses not accessible"), isProblem: true))
        }
        if failedFiles > 0 {
            parts.append(SyncSummaryPart(count: nil, text: tr(italianCount(failedFiles, "non aggiornato", "non aggiornati"), "\(failedFiles) not updated"), isProblem: true))
        }
        if parts.isEmpty { parts.append(SyncSummaryPart(count: nil, text: tr("Nessuna novità", "Nothing new"), isProblem: false)) }
        return parts
    }
}

// MARK: - Activity

/// The toolbar's segmented filter.
enum ActivityFilter: Hashable, CaseIterable, Identifiable {
    case all, new, updated, problems

    var id: Self { self }

    var title: String {
        switch self {
        case .all: tr("Tutto", "All")
        case .new: tr("Nuovi", "New")
        case .updated: tr("Aggiornati", "Updated")
        case .problems: tr("Problemi", "Problems")
        }
    }

    /// Whether a row belongs under `filter`. Problems are what needs a look: files that could
    /// not be updated, a course that could not be read, and files whose local copy was kept.
    /// Files moved to follow Moodle are neither new nor a problem: only "All" lists them.
    nonisolated static func includes(_ filter: ActivityFilter, _ content: ActivityRow.Content) -> Bool {
        switch filter {
        case .all: return true
        case .new:
            if case .file(let item) = content { return item.kind == .added }
            return false
        case .updated:
            if case .file(let item) = content { return item.kind == .updated }
            return false
        case .problems:
            switch content {
            case .courseFailure, .failed: return true
            case .moved(let item): return item.outcome == .keptEdited
            case .file: return false
            }
        }
    }
}

/// What the Change column says about a row, and the icon in front of it.
enum ActivityChange: Equatable {
    case new, updated, moved, keptCopy, failed, courseFailure

    nonisolated static func of(_ content: ActivityRow.Content) -> ActivityChange {
        switch content {
        case .courseFailure: .courseFailure
        case .failed: .failed
        case .file(let item): item.kind == .added ? .new : .updated
        case .moved(let item): item.outcome == .moved ? .moved : .keptCopy
        }
    }

    var title: String {
        switch self {
        case .new: tr("Nuovo", "New")
        case .updated: tr("Aggiornato", "Updated")
        case .moved: tr("Spostato", "Moved")
        case .keptCopy: tr("Tua copia tenuta", "Kept your copy")
        case .failed: tr("Non aggiornato", "Not updated")
        case .courseFailure: tr("Non sincronizzato", "Not synced")
        }
    }

    var systemImage: String {
        switch self {
        case .new: "plus.circle"
        case .updated: "arrow.triangle.2.circlepath.circle"
        case .moved: "arrow.right.circle"
        case .keptCopy, .failed, .courseFailure: "exclamationmark.triangle"
        }
    }
}

/// One line of the Activity table: the row Core decided on (with its stable id) plus the two
/// names it is shown with. Plain values, so no row observes anything.
struct ActivityTableRow: Identifiable, Equatable {
    let row: ActivityRow
    let courseName: String
    /// The course's folder; a file that was moved shows where it went instead.
    let folder: String
    var id: String { row.id }
}

enum ActivityTableModel {
    /// Every row of the last sync that `filter` keeps, in display order (course by course, as the
    /// summary lists them). The table's own virtualization decides what gets built, so this walks
    /// the summary once per change of its inputs and never per redraw.
    nonisolated static func rows(summary: SyncCompletionSummary, filter: ActivityFilter, courseNames: [Int64: String]) -> [ActivityTableRow] {
        var result: [ActivityTableRow] = []
        for course in summary.affectedCourses {
            let name = courseNames[course.courseID] ?? course.courseFolder
            for row in ActivityRowLayout.page(for: course, visible: ActivityRowLayout.rowCount(for: course)).rows where ActivityFilter.includes(filter, row.content) {
                var folder = course.courseFolder
                // Only a file that was moved is now in the folder Moodle gave it; a kept file
                // (edited here) is still where it was, in the course's own folder.
                if case .moved(let item) = row.content, item.outcome == .moved, !item.folder.isEmpty { folder = item.folder }
                result.append(ActivityTableRow(row: row, courseName: name, folder: folder))
            }
        }
        return result
    }

    /// How many changes the last sync lists, whatever the filter: the window's subtitle.
    nonisolated static func changeCount(_ summary: SyncCompletionSummary?) -> Int {
        summary?.affectedCourses.reduce(0) { $0 + ActivityRowLayout.rowCount(for: $1) } ?? 0
    }
}

// MARK: - Window subtitles

/// The subtitle under each library page's title in the window toolbar.
enum ShellSubtitle {
    /// Home's subtitle (mockup `.ttl small`): «mercoledì 2 dicembre · 27 lezioni da guardare ·
    /// 5 file nuovi». The lessons part only when it is known (Recordings on and its summaries
    /// read), the files part only when the last sync brought any: the line never claims a zero
    /// it has not counted.
    nonisolated static func home(date: Date, lessonsToWatch: Int?, newFiles: Int, locale: Locale, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        style = style.weekday(.wide).day().month(.wide)
        var parts = [date.formatted(style)]
        if let lessonsToWatch, lessonsToWatch > 0 {
            parts.append(tr("\(italianCount(lessonsToWatch, "lezione", "lezioni")) da guardare", "\(englishCount(lessonsToWatch, "lesson", "lessons")) to watch"))
        }
        if newFiles > 0 {
            parts.append(tr("\(italianCount(newFiles, "file nuovo", "file nuovi"))", "\(englishCount(newFiles, "new file", "new files"))"))
        }
        return parts.joined(separator: " · ")
    }

    /// Novità's subtitle as the board writes it (`AppNews`): «9 dall'ultima sincronizzazione ·
    /// 3 da risolvere». Each part only when it is not zero.
    nonisolated static func activity(changes: Int, pending: Int) -> String {
        let lastSync = changes == 0 ? "" : tr("\(changes) dall’ultima sincronizzazione", "\(changes) since the last sync")
        guard pending > 0 else { return lastSync }
        let toResolve = tr("\(pending) da risolvere", "\(pending) to resolve")
        return lastSync.isEmpty ? toResolve : "\(lastSync) · \(toResolve)"
    }
}

/// Counts the choices shown under To resolve and in the Activity badge.
enum PendingChoicesSection {
    nonisolated static func count(conflicts: Int, remoteChanges: Int) -> Int {
        conflicts + remoteChanges
    }
}
