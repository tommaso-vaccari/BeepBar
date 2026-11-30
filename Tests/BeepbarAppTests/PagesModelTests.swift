import Foundation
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
        #expect(all.first { if case .moved = $0.row.content { true } else { false } }?.folder == "Sub", "a moved row shows where it went")
        #expect(all.first { if case .file = $0.row.content { true } else { false } }?.folder == "Course 1")
        let problems = ActivityTableModel.rows(summary: summary, filter: .problems, courseNames: names)
        #expect(problems.count == 2)
        #expect(ActivityTableModel.rows(summary: summary, filter: .new, courseNames: [:]).map(\.courseName) == ["Course 1", "Course 1"], "an unknown course falls back to its folder")
        #expect(ActivityTableModel.changeCount(summary) == 4)
        #expect(ActivityTableModel.changeCount(nil) == 0)
    }

    @Test func subtitlesCountAndStayEmptyWhenThereIsNothing() {
        #expect(ShellSubtitle.activity(changes: 0) == "")
        #expect(ShellSubtitle.activity(changes: 1) == "1 modifica nell’ultima sincronizzazione")
        #expect(ShellSubtitle.activity(changes: 3) == "3 modifiche nell’ultima sincronizzazione")
        #expect(ShellSubtitle.conflicts(pending: 0) == "")
        #expect(ShellSubtitle.conflicts(pending: 2) == "2 da risolvere")
    }
}
