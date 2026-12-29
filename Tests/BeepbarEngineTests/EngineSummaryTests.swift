import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Ports of the app's `SyncCopyTests` and the pure part of `SingleCourseSyncTests` onto the engine's
/// copies of the summary types (#457). The assertions are the app's, character for character; the
/// only change is `AppSyncState` -> `EngineSyncState`. The originals stay in `BeepbarAppTests`
/// until the Mac switch (#464) removes the app's copies. The controller-bound tests of those files
/// (`automaticTargets`, `moduleFolderErrorMessage`, and the ones that start a controller) are not
/// ported: the run logic they cover is `EngineRunsTests` and `EngineRunOutcomeTests`.
struct EngineSummaryTests {
    @Test func conflictTitleUsesSingularForOne() {
        #expect(SyncCopy.conflictsTitle(1) == "1 conflitto da risolvere")
        #expect(SyncCopy.conflictsTitle(3) == "3 conflitti da risolvere")
        #expect(EngineSyncState.conflicts(1, nil).title == "1 conflitto da risolvere")
    }

    @Test func notificationBodiesUseSingularAndPlural() {
        #expect(SyncCopy.conflictNotificationBody(1) == "BeepBar ha conservato separatamente 1 versione remota.")
        #expect(SyncCopy.conflictNotificationBody(2) == "BeepBar ha conservato separatamente 2 versioni remote.")
        #expect(SyncCopy.newMaterialsNotificationBody(1) == "BeepBar ha aggiunto 1 materiale nella cartella scelta.")
        #expect(SyncCopy.newMaterialsNotificationBody(4) == "BeepBar ha aggiunto 4 materiali nella cartella scelta.")
    }

    @Test func partialDetailSeparatesInaccessibleCoursesFromFailedFiles() {
        let course = CourseSyncCount(courseID: 2, courseFolder: "Analisi", added: 0, updated: 0, courseFailure: "Corso non accessibile su WeBeep.")
        let summary = SyncCompletionSummary(completedAt: Date(), added: 3, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 3, perCourse: [course])
        #expect(summary.partialDetail == "1 corso non accessibile. 2 materiali non aggiornati. I file esistenti sono al sicuro.")
        #expect(summary.affectedCourses.map(\.courseID) == [2])
        #expect(SyncCopy.partialDetail(failedFiles: 1, failedCourses: 0) == "1 materiale non aggiornato. I file esistenti sono al sicuro.")
        #expect(SyncCopy.partialDetail(failedFiles: 0, failedCourses: 2) == "2 corsi non accessibili. I file esistenti sono al sicuro.")
    }

    @Test func filesMovedToFollowMoodleAreCountedButKeptOnesAreNot() {
        let moved = (0..<3).map { MovedSyncItem(id: "m\($0)", name: "\($0).pdf", folder: "Lab 0", outcome: .moved) }
        let kept = MovedSyncItem(id: "k", name: "k.pdf", folder: "Lab 0", outcome: .keptEdited)
        let course = CourseSyncCount(courseID: 1, courseFolder: "Analisi", added: 0, updated: 0, movedItems: moved + [kept])
        let summary = SyncCompletionSummary(completedAt: Date(), added: 0, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [course])
        #expect(summary.moved == 3)
        #expect(summary.compactDetail == "Nessuna novità")
        #expect(summary.detail == "Nessun nuovo materiale. 3 file spostati nella loro nuova cartella.")
        #expect(summary.affectedCourses.map(\.courseID) == [1])
        #expect(course.movedLabel == "3 spostati")
        #expect(course.keptInPlaceLabel == "1 da scegliere in Novità")
    }

    @Test func summarySavedByAnOlderVersionStillDecodes() throws {
        let json = #"{"completedAt":0,"added":1,"updated":0,"unchanged":0,"preservedLocal":0,"conflicts":0,"failures":0,"perCourse":[{"courseID":1,"courseFolder":"A","added":1,"updated":0}]}"#
        let summary = try JSONDecoder().decode(SyncCompletionSummary.self, from: Data(json.utf8))
        #expect(summary.perCourse.first?.courseFailure == nil)
    }

    // MARK: The fold of a one-course run (#365), pure

    private static let earlier = Date(timeIntervalSince1970: 1_800_000_000)

    private static func count(_ id: Int64, folder: String, added: Int, updated: Int = 0, failedItems: [FailedSyncItem] = []) -> CourseSyncCount {
        CourseSyncCount(courseID: id, courseFolder: folder, added: added, updated: updated, failedItems: failedItems)
    }

    private static func run(_ courses: [CourseSyncCount], failures: Int = 0) -> SyncProgress {
        SyncProgress(completed: 0, total: 0, added: courses.reduce(0) { $0 + $1.added }, updated: courses.reduce(0) { $0 + $1.updated },
                     preservedLocal: 0, unchanged: 0, conflicts: 0, failures: failures, perCourse: courses)
    }

    /// Only the synced course's entry and its share of the totals change; the time of the last
    /// complete run and every other course stay.
    @Test func foldingAOneCourseRunKeepsTheOtherCoursesAndTheTime() {
        let previous = SyncCompletionSummary(completedAt: Self.earlier, added: 5, updated: 1, unchanged: 40, preservedLocal: 2, conflicts: 0, failures: 0,
                                             perCourse: [Self.count(1, folder: "A", added: 2), Self.count(2, folder: "B", added: 3, updated: 1)])
        let folded = previous.replacingCourse(2, with: Self.run([Self.count(2, folder: "B", added: 1)]))
        #expect(folded.completedAt == Self.earlier)
        #expect(folded.perCourse.map(\.courseID) == [1, 2])
        #expect(folded.perCourse.first { $0.courseID == 1 } == previous.perCourse.first { $0.courseID == 1 })
        #expect(folded.perCourse.first { $0.courseID == 2 }?.added == 1)
        #expect(folded.added == 3)      // 5 - 3 + 1
        #expect(folded.updated == 0)    // 1 - 1 + 0
        #expect(folded.unchanged == 40)
        #expect(folded.failures == 0)
    }

    /// A course with nothing new has no entry in the run: the old one goes, the others stay.
    @Test func foldingAQuietRunDropsTheCoursesOldEntry() {
        let previous = SyncCompletionSummary(completedAt: Self.earlier, added: 2, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0,
                                             perCourse: [Self.count(1, folder: "A", added: 2)])
        let folded = previous.replacingCourse(1, with: Self.run([]))
        #expect(folded.perCourse.isEmpty)
        #expect(folded.added == 0)
        #expect(folded.completedAt == Self.earlier)
    }

    /// The failures of the synced course are replaced, those of other courses stay.
    @Test func foldingReplacesTheCoursesFailuresOnly() {
        let failed = FailedSyncItem(id: "r1", name: "x.pdf", reason: "r")
        let previous = SyncCompletionSummary(completedAt: Self.earlier, added: 0, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 2,
                                             perCourse: [Self.count(1, folder: "A", added: 0, failedItems: [failed]), Self.count(2, folder: "B", added: 0, failedItems: [failed])])
        let folded = previous.replacingCourse(1, with: Self.run([], failures: 0))
        #expect(folded.failures == 1)
        #expect(folded.perCourse.map(\.courseID) == [2])
    }

    /// A file the site refuses was never in the count, so its course takes none away (#441).
    @Test func foldingDoesNotCountRefusedFiles() {
        let failed = FailedSyncItem(id: "r1", name: "x.pdf", reason: "r")
        let refused = FailedSyncItem(id: "r2", name: "README.txt", reason: "r", refused: true)
        let previous = SyncCompletionSummary(completedAt: Self.earlier, added: 0, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 1,
                                             perCourse: [Self.count(1, folder: "A", added: 0, failedItems: [refused]), Self.count(2, folder: "B", added: 0, failedItems: [failed])])
        #expect(previous.replacingCourse(1, with: Self.run([], failures: 0)).failures == 1)
    }

    /// A complete sync still says that something is missing (#441).
    @Test(arguments: [(1, "1 file elencato ma non disponibile sul sito."), (3, "3 file elencati ma non disponibili sul sito.")])
    func refusedFilesAreSaidInACompleteResult(_ count: Int, _ said: String) {
        let refused = (0..<count).map { FailedSyncItem(id: "\($0)", name: "\($0).txt", reason: "r", refused: true) }
        let summary = SyncCompletionSummary(completedAt: Self.earlier, added: 0, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0,
                                            perCourse: [Self.count(1, folder: "A", added: 0, failedItems: refused)])
        #expect(summary.detail == "Nessun nuovo materiale. " + said)
        #expect(summary.refusedNote == String(said.dropLast()))
    }

    /// 4.1.0 wrote no `refused`, and reads what is written now.
    @Test func theRefusedMarkIsWrittenOnlyWhenSet() throws {
        let plain = try JSONEncoder().encode(FailedSyncItem(id: "a", name: "b", reason: "c"))
        #expect(!String(decoding: plain, as: UTF8.self).contains("refused"))
        #expect(try JSONDecoder().decode(FailedSyncItem.self, from: Data(#"{"id":"a","name":"b","reason":"c"}"#.utf8)).refused == nil)
    }

    // MARK: Encoding

    /// A new result is encoded off the main thread, and the bytes are the summary's (R01, #109).
    @Test func aNewResultIsEncodedOffTheMainThread() async throws {
        let summary = SyncCompletionSummary(completedAt: Self.earlier, added: 50, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)
        let encoded = await EncodedSyncSummary.encode(summary)
        #expect(encoded.summary == summary)
        #expect(encoded.encodedOnMainThread == false)
        #expect(try JSONDecoder().decode(SyncCompletionSummary.self, from: try #require(encoded.data)) == summary)
    }

    /// #277: a run that repeats the stored counts differs only by its time, and keeps the later time.
    @Test func aRunWithNothingNewDiffersOnlyByItsTime() {
        let first = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 100), added: 0, updated: 0, unchanged: 40, preservedLocal: 0, conflicts: 0, failures: 0)
        let second = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 200), added: 0, updated: 0, unchanged: 40, preservedLocal: 0, conflicts: 0, failures: 0)
        #expect(first.hasSameOutcome(as: second))
        #expect(first.withCompletionTime(atLeast: second.completedAt) == second)
        #expect(second.withCompletionTime(atLeast: first.completedAt) == second)
        let third = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 300), added: 2, updated: 0, unchanged: 40, preservedLocal: 0, conflicts: 0, failures: 0)
        #expect(!second.hasSameOutcome(as: third))
    }
}
