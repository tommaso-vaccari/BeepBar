import Foundation
import BeepbarEngine
import Testing
@testable import BeepbarApp
@testable import BeepbarCore

/// The decisions behind the Courses and Activity pages, as pure functions on plain values.
/// Italian, the language tests run in (`AppLanguage.current` must not be switched here).
struct PagesModelTests {
    private func count(_ id: Int64, added: Int = 0, updated: Int = 0, failed: [FailedSyncItem] = [], failure: String? = nil, moved: [MovedSyncItem] = []) -> CourseSyncCount {
        let items = (0..<added).map { SyncedItem(id: "a\($0)", name: "new\($0).pdf", kind: .added) }
            + (0..<updated).map { SyncedItem(id: "u\($0)", name: "upd\($0).pdf", kind: .updated) }
        return CourseSyncCount(courseID: id, courseFolder: "Course \(id)", added: added, updated: updated, items: items, failedItems: failed, courseFailure: failure, movedItems: moved)
    }

    private func sync(at seconds: TimeInterval, _ courses: [CourseSyncCount]) -> SyncCompletionSummary {
        SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: seconds), added: courses.reduce(0) { $0 + $1.added }, updated: 0, unchanged: 0,
                              preservedLocal: 0, conflicts: 0, failures: 0, perCourse: courses)
    }

    /// #384: file news are read by opening their course or Novità, per sync summary.
    @Test func openingACourseReadsItsFileBadgeUntilANewSync() {
        let first = sync(at: 1_000, [count(1, added: 2), count(2, added: 1)])
        var seen = FileNewsSeen()
        #expect(ShellLiveState.newCounts(summary: first, seen: seen) == [1: 2, 2: 1])
        seen.openCourse(1, summary: SyncSummaryIdentity(first))
        #expect(ShellLiveState.newCounts(summary: first, seen: seen)[1] ?? 0 == 0)
        #expect(ShellLiveState.newCounts(summary: first, seen: seen)[2] == 1, "other courses keep their badge")
        let second = sync(at: 2_000, [count(1, added: 3)])
        #expect(ShellLiveState.newCounts(summary: second, seen: seen)[1] == 3, "a new sync shows the badge again")
        #expect(ShellLiveState.newCounts(summary: nil, seen: seen).isEmpty)
        // A sync running has no summary: marks survive it, and the same summary coming back
        // (cancelled sync) keeps them; another identity (account/site, new sync) never inherits.
        let before = seen
        seen.openCourse(2, summary: nil)
        #expect(seen == before, "no summary, nothing to mark and nothing reset")
        #expect(ShellLiveState.newCounts(summary: first, seen: seen)[1] ?? 0 == 0, "the same summary coming back keeps its marks")
        #expect(ShellLiveState.newCounts(summary: second, seen: seen)[1] == 3, "another summary still shows its badge")
    }

    @Test func openingNewsReadsTheFileCountButNotTheSummaryAfter() {
        let first = sync(at: 1_000, [count(1, added: 2)])
        var seen = FileNewsSeen()
        let before = ShellLiveState.newsCount(summary: first, seen: seen)
        #expect(before > 0)
        seen.openNews(summary: SyncSummaryIdentity(first))
        #expect(ShellLiveState.newsCount(summary: first, seen: seen) == 0)
        #expect(ShellLiveState.newsCount(summary: sync(at: 2_000, [count(1, added: 1)]), seen: seen) > 0)
        #expect(!seen.seesNews(for: nil))
    }

    private let failedItem = FailedSyncItem(id: "f", name: "bad.pdf", reason: "x")
    private let movedItem = MovedSyncItem(id: "m", name: "m.pdf", folder: "Sub", outcome: .moved)
    private let keptItem = MovedSyncItem(id: "k", name: "k.pdf", folder: "Sub", outcome: .keptEdited)

    // MARK: Course name

    private func course(_ short: String, _ display: String) -> RemoteCourseSummary {
        RemoteCourseSummary(id: 1, shortName: short, displayName: display, isVisible: true, startDate: nil, endDate: nil)
    }

    /// The Courses and Activity pages show the human name with "code · year" under it, instead of
    /// the raw WeBeep full name; fails if the raw name came back or the year label were lost.
    @Test func courseNameAndCodeLineSplitTheRawName() {
        let full = course("058001", "058001 - Analisi Matematica 1 [2026-27]")
        #expect(CoursesTableModel.displayName(of: full) == "Analisi Matematica 1")
        #expect(CoursesTableModel.codeLine(of: full) == "058001 · 2026-27")
    }

    /// No year label: the code alone; no code: the year alone. The name is cleaned only when both
    /// are recognised (the Recordings rule), so a partial match keeps the full name.
    @Test func codeLineKeepsWhicheverPartExists() {
        #expect(CoursesTableModel.codeLine(of: course("058001", "058001 - Fisica")) == "058001")
        #expect(CoursesTableModel.codeLine(of: course("FIS", "Fisica [2026-27]")) == "2026-27")
        #expect(CoursesTableModel.displayName(of: course("058001", "058001 - Fisica")) == "058001 - Fisica")
    }

    /// Neither pattern: the full name, and no second line.
    @Test func unparseableNameFallsBackToTheFullName() {
        let plain = course("AN1", "Analisi Matematica")
        #expect(CoursesTableModel.displayName(of: plain) == "Analisi Matematica")
        #expect(CoursesTableModel.codeLine(of: plain) == nil)
    }

    /// "1 corso" / "5 corsi" beside a section title.
    @Test func sectionCountUsesTheRightPlural() {
        #expect(CoursesTableModel.courseCountText(1) == "1 corso")
        #expect(CoursesTableModel.courseCountText(5) == "5 corsi")
    }

    // MARK: Course status

    /// Before the first sync, and for a course that is not syncing, the cell stays blank.
    @Test func statusIsBlankBeforeAnySyncAndForDisabledCourses() {
        #expect(CoursesTableModel.status(courseID: 1, isEnabled: true, perCourse: nil) == .unknown)
        #expect(CoursesTableModel.status(courseID: 1, isEnabled: false, perCourse: [count(1, added: 2)]) == .unknown)
        #expect(CourseStatus.unknown.title == "")
    }

    @Test func statusReadsNewUpdatedAndUpToDate() {
        #expect(CoursesTableModel.status(courseID: 1, isEnabled: true, perCourse: [count(1, added: 3)]) == .changes(added: 3, updated: 0, moved: 0))
        #expect(CoursesTableModel.status(courseID: 1, isEnabled: true, perCourse: [count(1, added: 3)]).title == "3 nuovi file")
        #expect(CoursesTableModel.status(courseID: 1, isEnabled: true, perCourse: [count(1, added: 1, updated: 2)]).title == "1 nuovo file · 2 file aggiornati")
        // A course the last sync listed without changes, or did not list, reads up to date.
        #expect(CoursesTableModel.status(courseID: 1, isEnabled: true, perCourse: [count(1)]) == .upToDate)
        #expect(CoursesTableModel.status(courseID: 9, isEnabled: true, perCourse: [count(1, added: 3)]) == .upToDate)
        #expect(CourseStatus.upToDate.title == "Aggiornato")
    }

    /// A course that could not be read is "not synced", ahead of anything else it carries.
    @Test func aCourseFailureWinsOverEverything() {
        let status = CoursesTableModel.status(courseID: 1, isEnabled: true, perCourse: [count(1, added: 2, failed: [failedItem], failure: "boom")])
        #expect(status == .notSynced)
        #expect(status.title == "Non sincronizzato")
        #expect(status.needsAttention)
    }

    @Test func failedFilesComeBeforeChangesAndAreCounted() {
        let status = CoursesTableModel.status(courseID: 1, isEnabled: true, perCourse: [count(1, added: 2, failed: [failedItem, failedItem])])
        #expect(status == .notUpdated(2))
        #expect(status.title == "2 non aggiornati")
        #expect(status.needsAttention)
    }

    /// Moved files count as changes; files left in place (the user's copy kept) are a quiet
    /// attention state, only when nothing else changed.
    @Test func movedAndKeptFilesAreTold() {
        #expect(CoursesTableModel.status(courseID: 1, isEnabled: true, perCourse: [count(1, moved: [movedItem])]) == .changes(added: 0, updated: 0, moved: 1))
        #expect(CoursesTableModel.status(courseID: 1, isEnabled: true, perCourse: [count(1, moved: [movedItem])]).title == "1 spostato")
        let kept = CoursesTableModel.status(courseID: 1, isEnabled: true, perCourse: [count(1, moved: [keptItem, movedItem])])
        #expect(kept == .changes(added: 0, updated: 0, moved: 1), "a move that did happen is the change to show")
        let onlyKept = CoursesTableModel.status(courseID: 1, isEnabled: true, perCourse: [count(1, moved: [keptItem])])
        #expect(onlyKept == .keptCopy(1))
        #expect(onlyKept.title == "1 tua copia tenuta")
        #expect(onlyKept.needsAttention)
        #expect(!CourseStatus.upToDate.needsAttention)
    }

    // MARK: Search

    @Test func searchShowsOnlyForLongListsOrAnActiveQuery() {
        #expect(!CoursesTableModel.showsSearch(courseCount: 0, query: ""))
        #expect(!CoursesTableModel.showsSearch(courseCount: 6, query: ""))
        #expect(CoursesTableModel.showsSearch(courseCount: 7, query: ""))
        #expect(CoursesTableModel.showsSearch(courseCount: 2, query: "ana"), "an active filter must stay visible")
    }

    @Test func searchMatchesFolderNameAndShortName() {
        let course = RemoteCourseSummary(id: 1, shortName: "AN1", displayName: "Analisi Matematica", isVisible: true, startDate: nil, endDate: nil)
        #expect(CoursesTableModel.matches(course, folder: "Appunti", query: "  "))
        #expect(CoursesTableModel.matches(course, folder: "Appunti", query: "analisi"))
        #expect(CoursesTableModel.matches(course, folder: "Appunti", query: "an1"))
        #expect(CoursesTableModel.matches(course, folder: "Appunti", query: "appu"))
        #expect(!CoursesTableModel.matches(course, folder: "Appunti", query: "fisica"))
    }

    @Test func subtitleCountsCoursesAndNamesTheFolder() {
        #expect(CoursesTableModel.subtitle(enabled: 1, total: 12, root: "~/Polimi") == "1 su 12 corsi sincronizzati in ~/Polimi")
        #expect(CoursesTableModel.subtitle(enabled: 5, total: 12, root: nil) == "5 su 12 corsi sincronizzati")
        #expect(CoursesTableModel.subtitle(enabled: 0, total: 0, root: "~/x") == "")
        #expect(CoursesTableModel.subtitle(enabled: 1, total: 1, root: nil) == "1 su 1 corso sincronizzato", "one course is singular")
        #expect(CoursesTableModel.subtitle(enabled: 0, total: 1, root: "~/x") == "0 su 1 corso sincronizzato in ~/x")
        #expect(CoursesTableModel.displayPath(of: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Polimi")) == "~/Polimi")
    }

    // MARK: Summary line

    @Test func summaryLineSplitsCoursesFromFilesAndFlagsProblems() {
        let summary = SyncCompletionSummary(completedAt: Date(), added: 3, updated: 1, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 3, perCourse: [count(1, failure: "x"), count(2, failed: [failedItem, failedItem])])
        let parts = SyncSummaryLine.parts(summary)
        #expect(parts.map(\.text) == [" nuovi", " aggiornato", "1 corso non accessibile", "2 non aggiornati"])
        #expect(parts.map(\.isProblem) == [false, false, true, true])
        let quiet = SyncSummaryLine.parts(SyncCompletionSummary(completedAt: Date(), added: 0, updated: 0, unchanged: 4, preservedLocal: 0, conflicts: 0, failures: 0))
        #expect(quiet == [SyncSummaryPart(count: nil, text: "Nessuna novità", isProblem: false)])
    }

    // MARK: Activity filter

    private var allContents: [String: ActivityRow.Content] {
        [
            "new": .file(SyncedItem(id: "1", name: "a.pdf", kind: .added)),
            "updated": .file(SyncedItem(id: "2", name: "b.pdf", kind: .updated)),
            "moved": .moved(movedItem),
            "kept": .moved(keptItem),
            "failed": .failed(failedItem),
            "courseFailure": .courseFailure("boom"),
        ]
    }

    private func members(_ filter: ActivityFilter) -> Set<String> {
        Set(allContents.filter { ActivityFilter.includes(filter, $0.value) }.keys)
    }

    @Test func eachFilterKeepsItsOwnRows() {
        #expect(members(.all) == Set(allContents.keys))
        #expect(members(.new) == ["new"])
        #expect(members(.updated) == ["updated"])
    }

    /// Problems are failed files, unreadable courses and kept-your-copy rows. A moved file is not
    /// a problem and is listed only under All.
    @Test func problemsHoldFailuresAndKeptCopiesButNotMoves() {
        #expect(members(.problems) == ["failed", "courseFailure", "kept"])
        #expect(!members(.new).contains("moved") && !members(.updated).contains("moved") && !members(.problems).contains("moved"))
        #expect(members(.all).contains("moved"))
    }

    @Test func changeKindsMatchTheirRows() {
        #expect(allContents.mapValues(ActivityChange.of) == ["new": .new, "updated": .updated, "moved": .moved, "kept": .keptCopy, "failed": .failed, "courseFailure": .courseFailure])
        #expect(ActivityChange.new.systemImage == "plus.circle")
        #expect(ActivityChange.updated.systemImage == "arrow.triangle.2.circlepath.circle")
        #expect(ActivityChange.keptCopy.systemImage == "exclamationmark.triangle")
    }

    // MARK: Activity rows

    @Test func rowsFollowTheFilterNamesAndStableIDs() {
        let summary = SyncCompletionSummary(completedAt: Date(), added: 2, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 1, perCourse: [count(1, added: 2, failed: [failedItem], moved: [keptItem]), count(2)])
        let names: [Int64: String] = [1: "Analisi"]
        let all = ActivityTableModel.rows(summary: summary, filter: .all, courseNames: names)
        #expect(all.count == 4)
        #expect(all.allSatisfy { $0.courseName == "Analisi" })
        #expect(Set(all.map(\.id)).count == 4)
        #expect(all.first { if case .moved(let item) = $0.row.content { item.outcome == .moved } else { false } } == nil, "this summary holds a kept file, not a moved one")
        #expect(all.first { if case .moved = $0.row.content { true } else { false } }?.folder == "Course 1", "a kept file is still in its course's folder")
        #expect(all.first { if case .file = $0.row.content { true } else { false } }?.folder == "Course 1")
        let movedSummary = SyncCompletionSummary(completedAt: Date(), added: 0, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [count(1, moved: [movedItem, keptItem])])
        let movedRows = ActivityTableModel.rows(summary: movedSummary, filter: .all, courseNames: names)
        #expect(movedRows.first { if case .moved(let item) = $0.row.content { item.outcome == .moved } else { false } }?.folder == "Sub", "a moved file shows where it went")
        #expect(movedRows.first { if case .moved(let item) = $0.row.content { item.outcome == .keptEdited } else { false } }?.folder == "Course 1", "a kept file shows where it still is")
        let problems = ActivityTableModel.rows(summary: summary, filter: .problems, courseNames: names)
        #expect(problems.count == 2)
        #expect(ActivityTableModel.rows(summary: summary, filter: .new, courseNames: [:]).map(\.courseName) == ["Course 1", "Course 1"], "an unknown course falls back to its folder")
        #expect(ActivityTableModel.changeCount(summary) == 4)
        #expect(ActivityTableModel.changeCount(nil) == 0)
    }

    /// Activity keeps the last-sync count, adding pending choices only when there are any.
    @Test func subtitlesCountAndStayEmptyWhenThereIsNothing() {
        #expect(ShellSubtitle.activity(changes: 0, pending: 0) == "")
        #expect(ShellSubtitle.activity(changes: 1, pending: 0) == "1 dall’ultima sincronizzazione")
        #expect(ShellSubtitle.activity(changes: 3, pending: 1) == "3 dall’ultima sincronizzazione · 1 da risolvere")
        #expect(ShellSubtitle.activity(changes: 1, pending: 3) == "1 dall’ultima sincronizzazione · 3 da risolvere")
        #expect(ShellSubtitle.activity(changes: 0, pending: 2) == "2 da risolvere")
    }

    /// Home's toolbar subtitle is the mockup's «date · lessons to watch · new files», each count
    /// only when known and above zero, singular at one. Fails if a part is dropped or reordered,
    /// if an unknown lesson count reads «0», or if the date loses its weekday.
    @Test func homeSubtitleSaysTheDateTheLessonsAndTheNewFiles() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "it_IT")
        let date = Date(timeIntervalSince1970: 1_796_212_800) // Wednesday 2 December 2026, 12:00 UTC
        #expect(ShellSubtitle.home(date: date, lessonsToWatch: 27, newFiles: 5, locale: locale, calendar: calendar) == "mercoledì 2 dicembre · 27 lezioni da guardare · 5 file nuovi")
        #expect(ShellSubtitle.home(date: date, lessonsToWatch: 1, newFiles: 1, locale: locale, calendar: calendar) == "mercoledì 2 dicembre · 1 lezione da guardare · 1 file nuovo")
        #expect(ShellSubtitle.home(date: date, lessonsToWatch: nil, newFiles: 0, locale: locale, calendar: calendar) == "mercoledì 2 dicembre")
        #expect(ShellSubtitle.home(date: date, lessonsToWatch: 0, newFiles: 2, locale: locale, calendar: calendar) == "mercoledì 2 dicembre · 2 file nuovi")
    }

    // MARK: Singular and plural

    @Test func oneFileNotUpdatedIsSingularInItalian() {
        #expect(CourseStatus.notUpdated(1).title == "1 non aggiornato")
        #expect(CourseStatus.notUpdated(3).title == "3 non aggiornati")
        let one = SyncCompletionSummary(completedAt: Date(), added: 0, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 1, perCourse: [count(1, failed: [failedItem])])
        #expect(SyncSummaryLine.parts(one).map(\.text) == ["1 non aggiornato"])
    }

    /// A refused file is no failure (#894): the News line must still not say that nothing happened.
    @Test func onlyRefusedFilesAreNeverNothingNew() {
        let refused = FailedSyncItem(id: "r", name: "x.pdf", reason: "r", refused: true)
        let summary = SyncCompletionSummary(completedAt: Date(), added: 0, updated: 0, unchanged: 1, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [count(1, failed: [refused])])
        #expect(SyncSummaryLine.parts(summary) == [SyncSummaryPart(count: nil, text: "1 file elencato ma non disponibile sul sito", isProblem: true)])
    }

    // MARK: Row actions

    private func availability(_ id: Int64, renaming: Int64?, sync: Bool = false, loading: Bool = false, saved: Bool = false, blocked: Bool = false, connected: Bool = true, root: Bool = true) -> CoursesTableModel.RowAvailability {
        CoursesTableModel.availability(courseID: id, renamingCourseID: renaming, isSyncActive: sync, isLoadingCourses: loading, isShowingSavedCourseList: saved, recoveryBlocked: blocked, isConnected: connected, hasRoot: root)
    }

    /// The course being renamed loses its switch, Organize and Rename; the others keep their switch
    /// and Organize but cannot start a second rename. Fails when the lock is missing.
    @Test func theCourseBeingRenamedIsLockedAndOthersCannotRename() {
        #expect(availability(1, renaming: nil) == .init(toggle: true, rename: true, organize: true))
        #expect(availability(1, renaming: 1) == .init(toggle: false, rename: false, organize: false))
        #expect(availability(2, renaming: 1) == .init(toggle: true, rename: false, organize: true))
    }

    @Test func rowActionsFollowTheControllersOwnGuards() {
        #expect(availability(1, renaming: nil, sync: true) == .init(toggle: false, rename: false, organize: false))
        #expect(availability(1, renaming: nil, loading: true) == .init(toggle: false, rename: true, organize: true))
        #expect(availability(1, renaming: nil, saved: true) == .init(toggle: false, rename: false, organize: true))
        #expect(availability(1, renaming: nil, blocked: true) == .init(toggle: true, rename: false, organize: false))
        #expect(availability(1, renaming: nil, connected: false) == .init(toggle: true, rename: true, organize: false))
        #expect(availability(1, renaming: nil, root: false) == .init(toggle: true, rename: true, organize: false))
    }

    // MARK: The line under the status lines

    /// Under a Data Saver pause the banner replaces the counts and the state's detail, but the time
    /// of the last result stays (Home row); a running sync is never paused. Fails when the
    /// pause hides the time, or when the counts show beside it.
    @Test func aDataSaverPauseReplacesTheResultLine() {
        // The pause replaces the counts, not the time: spec "after a completed sync it still shows when that was".
        #expect(CoursesTableModel.syncLine(isSyncActive: false, hasSummary: true, dataSaverPauseVisible: true) == .pausedSince)
        #expect(CoursesTableModel.syncLine(isSyncActive: false, hasSummary: false, dataSaverPauseVisible: true) == .none)
        #expect(CoursesTableModel.syncLine(isSyncActive: false, hasSummary: true, dataSaverPauseVisible: false) == .summary)
        #expect(CoursesTableModel.syncLine(isSyncActive: false, hasSummary: false, dataSaverPauseVisible: false) == .detail)
        #expect(CoursesTableModel.syncLine(isSyncActive: true, hasSummary: true, dataSaverPauseVisible: false) == .progress)
        #expect(CoursesTableModel.syncLine(isSyncActive: true, hasSummary: true, dataSaverPauseVisible: true) == .progress)
    }

    // MARK: When the last sync finished

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// Today shows the time alone; another day names the day, so an old result never reads as
    /// today's; an earlier year names the year and drops the time. Fails with a time-only line.
    @Test func theResultLineSaysWhenWhenItIsNotToday() {
        let it = Locale(identifier: "it_IT")
        let now = date("2026-11-30T12:00:00Z")
        func line(_ completed: String) -> String { SyncSummaryLine.headline(completedAt: date(completed), now: now, calendar: utc, locale: it) }
        #expect(line("2026-11-30T10:42:00Z") == "Sincronizzazione completata alle 10:42")
        #expect(line("2026-11-29T10:42:00Z") == "Sincronizzazione completata il 29 nov alle 10:42")
        #expect(line("2025-12-31T10:42:00Z") == "Sincronizzazione completata il 31 dic 2025")
        #expect(line("2026-11-30T23:59:00Z") == "Sincronizzazione completata alle 23:59", "a clock a little ahead is still today")
    }

    // MARK: Not syncing

    /// Starts closed with a syncing course, opens by itself when nothing syncs, and then stays
    /// open when a course is turned on. An empty list or a search never latches it.
    @Test func notSyncingLatchesOpenAndStaysOpen() {
        func latch(_ current: Bool, syncing: Int, notSyncing: Int, query: String = "") -> Bool {
            CoursesTableModel.notSyncingLatch(current: current, syncingCount: syncing, notSyncingCount: notSyncing, query: query)
        }
        #expect(!latch(false, syncing: 2, notSyncing: 3), "a page appearing with syncing courses starts closed")
        #expect(latch(false, syncing: 0, notSyncing: 3), "nothing syncs: it opens by itself")
        #expect(latch(true, syncing: 1, notSyncing: 3), "once open it stays open when a course is turned on")
        #expect(!latch(false, syncing: 0, notSyncing: 0), "an empty list opens nothing")
        #expect(!latch(false, syncing: 0, notSyncing: 3, query: "fis"), "a search shows it without latching it")
        #expect(CoursesTableModel.notSyncingIsOpen(latched: false, query: "", syncingCount: 0))
        #expect(CoursesTableModel.notSyncingIsOpen(latched: false, query: "fis", syncingCount: 2))
        #expect(!CoursesTableModel.notSyncingIsOpen(latched: false, query: "", syncingCount: 2))
        #expect(CoursesTableModel.notSyncingIsOpen(latched: true, query: "", syncingCount: 2))
    }

    @Test func summaryIdentityTellsSummariesApartWithoutWalkingThem() {
        let one = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 100), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [count(1, added: 1)])
        let later = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 200), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [count(1, added: 1)])
        #expect(SyncSummaryIdentity(one) == SyncSummaryIdentity(one))
        #expect(SyncSummaryIdentity(one) != SyncSummaryIdentity(later))
    }
}

extension PagesModelTests {
    /// Codex review P1-3 (#337): the Novità row selected in the table becomes the file «Apri»
    /// (⌘↓) and «Mostra nel Finder» (⌥⌘R) act on: a file row gives its remote id and name, a
    /// failure row and an unknown or empty selection give nothing. Fails if the menu's selection
    /// stops following the table, or a row without a file enables the commands.
    @Test func activitySelectionNamesTheFileForTheMenus() {
        let summary = SyncCompletionSummary(completedAt: Date(), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 1,
                                            perCourse: [count(1, added: 1, failed: [failedItem], moved: [movedItem])])
        let rows = ActivityTableModel.rows(summary: summary, filter: .all, courseNames: [1: "Analisi"])
        let file = rows.first { if case .file = $0.row.content { true } else { false } }
        let failure = rows.first { if case .failed = $0.row.content { true } else { false } }
        let moved = rows.first { if case .moved = $0.row.content { true } else { false } }
        // Novità rows are `NewsItem`s now: the menu's selection is `NewsItem.file`. The table-selection
        // cases of the removed ActivityPage (nil id, an id the filter hid) have no counterpart there.
        func item(_ row: ActivityTableRow?) -> NewsItem? {
            row.map { NewsItem(id: $0.id, courseID: 1, title: "", subtitle: "", date: Date(), activity: $0) }
        }
        #expect(item(file)?.file == ShellSelectedFile(id: "a0", name: "new0.pdf"))
        #expect(item(moved)?.file == ShellSelectedFile(id: "m", name: "m.pdf"))
        #expect(item(failure)?.file == nil)
    }
}
