import Foundation
import Testing
@testable import BeepbarApp
@testable import BeepbarEngine
@testable import BeepbarCore

/// #365: «Sincronizza solo questo corso» syncs that course alone and never reads as a sync of
/// every course. The summary fold is pure and tested directly; the controller tests use the
/// local Moodle of `CourseOrganizeTests.Install`. No sleeps: they wait for the sync task.
@MainActor struct SingleCourseSyncTests {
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

    /// With an earlier complete result, a one-course run keeps its time (the saved
    /// «last synced» is not touched) and downloads the course.
    @Test(.timeLimit(.minutes(1))) func aOneCourseRunKeepsTheTimeOfTheLastCompleteSync() async throws {
        let install = try await CourseOrganizeTests.Install.make(files: ["a.pdf"])
        defer { install.remove() }
        let controller = install.controller
        controller.setEnabledCourseIDsForTesting([1])
        let earlier = AppSyncState.synced(SyncCompletionSummary(completedAt: Self.earlier, added: 0, updated: 0, unchanged: 7, preservedLocal: 0, conflicts: 0, failures: 0))
        // The engine folds the course into its own last result: it must hold the one on screen.
        await controller.settleEngineForTesting()
        await controller.engineHostForTesting.engine.showResultForSingleCourseTest(earlier)
        controller.setSyncStateForTesting(earlier)
        #expect(controller.canSynchronizeCourse(1))
        controller.synchronizeCourse(1)
        await controller.waitForSyncForTesting()
        #expect(install.listing().contains { $0.hasSuffix("a.pdf") })
        let summary = try #require(controller.lastSyncSummary)
        #expect(summary.completedAt == Self.earlier)
        #expect(summary.perCourse.map(\.courseID) == [1])
        #expect(summary.unchanged == 7)
    }

    /// Without an earlier complete result a one-course run publishes none: it cannot stand for
    /// a sync of every course. The files still arrive.
    @Test(.timeLimit(.minutes(1))) func aOneCourseRunWithNoEarlierResultPublishesNoSummary() async throws {
        let install = try await CourseOrganizeTests.Install.make(files: ["a.pdf"])
        defer { install.remove() }
        let controller = install.controller
        controller.setEnabledCourseIDsForTesting([1])
        controller.setSyncStateForTesting(.readyUnchecked)
        controller.synchronizeCourse(1)
        await controller.waitForSyncForTesting()
        #expect(install.listing().contains { $0.hasSuffix("a.pdf") })
        #expect(controller.lastSyncSummary == nil)
    }

    /// The menu offers the action only for a synced course, and the run of any other course id
    /// downloads nothing.
    @Test(.timeLimit(.minutes(1))) func aCourseThatIsNotSyncedCannotBeSyncedAlone() async throws {
        let install = try await CourseOrganizeTests.Install.make(files: ["a.pdf"])
        defer { install.remove() }
        let controller = install.controller
        controller.setEnabledCourseIDsForTesting([1])
        #expect(!controller.canSynchronizeCourse(2))
        controller.synchronizeCourse(2)
        await controller.waitForSyncForTesting()
        #expect(install.listing().isEmpty)
    }
}

private extension BeepbarEngine {
    func showResultForSingleCourseTest(_ phase: EngineSyncState) {
        state.sync.phase = phase
        publish([.syncStatus], rejection: nil)
    }
}
