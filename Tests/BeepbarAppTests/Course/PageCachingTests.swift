import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// Revisiting a page must not pay again for what an unchanged account already derived, and a
/// navigation that changes nothing must not wake every observer of the router.
@MainActor @Suite struct PageCachingTests {
    private func course(_ id: Int64) -> RemoteCourseSummary {
        RemoteCourseSummary(id: id, shortName: "C\(id)", displayName: "0\(id) - COURSE \(id)", isVisible: true, startDate: nil, endDate: nil)
    }

    @Test func sidebarMemoDerivesOncePerDistinctInputsAndSurvivesInterleaving() {
        let memo = RecmanSidebarMemo()
        let courses = (1...5).map(course)
        let home = RecmanCourseSidebar.Inputs(courses: courses, enabledIDs: [1, 2])
        let page = RecmanCourseSidebar.Inputs(courses: courses, enabledIDs: [1, 2], folders: [1: "Renamed"])
        for _ in 0..<3 { _ = memo.sidebar(home); _ = memo.sidebar(page) }
        #expect(memo.computations == 2)
        // Another account's courses are a different key, never the cached sidebar.
        let other = RecmanCourseSidebar.Inputs(courses: Array(courses.dropLast()), enabledIDs: [1, 2])
        _ = memo.sidebar(other); #expect(memo.computations == 3)
        _ = memo.sidebar(home); #expect(memo.computations == 3)  // still cached
        #expect(memo.computations == 3)
    }

    @Test func sidebarMemoIsBounded() {
        let memo = RecmanSidebarMemo()
        let courses = (1...3).map(course)
        for enabled in 0..<6 { _ = memo.sidebar(.init(courses: courses, enabledIDs: [Int64(enabled)])) }
        _ = memo.sidebar(.init(courses: courses, enabledIDs: [0]))  // evicted, derived again
        #expect(memo.computations == 7)
    }

    @Test func navigationThatChangesNothingPublishesNothing() {
        let router = ShellRouter()
        var changes = 0
        let token = router.objectWillChange.sink { changes += 1 }
        var menuChanges = 0
        let menuToken = router.menuChanges.sink { menuChanges += 1 }
        router.go(.home)  // already on Home
        #expect(changes == 0)
        router.setLessonsShowAll(false)
        #expect(changes == 0 && menuChanges == 0)
        router.go(.watchlist)
        #expect(changes > 0)
        changes = 0
        router.go(.watchlist)
        #expect(changes == 0)
        router.setLessonsShowAll(true)
        #expect(changes == 0 && menuChanges == 1)
        withExtendedLifetime((token, menuToken)) {}
    }
}
