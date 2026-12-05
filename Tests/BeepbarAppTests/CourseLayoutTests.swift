import Foundation
import Testing
@testable import BeepbarApp

/// Width policy shared by the course hero, toolbar and lesson header (#339); no window or account is needed.
struct CourseLayoutTests {
    /// The minimum window must drop Organizza's title and narrow search instead of overflowing.
    @Test func minimumWindowUsesCompactLayout() {
        #expect(CourseScreen.usesCompactLayout(windowWidth: 960))
        #expect(BeepbarStyle.CourseLayout.compactSearchWidth < BeepbarStyle.CourseLayout.searchWidth)
    }

    /// The board keeps its full toolbar and single-line, fixed-height cover.
    @Test func boardWindowUsesFullLayout() {
        #expect(!CourseScreen.usesCompactLayout(windowWidth: 1280))
        #expect(BeepbarStyle.CourseLayout.searchWidth == 200)
    }

    /// At minimum width, the optional count yields room before the lesson filter labels shrink.
    @Test func minimumWindowHidesLessonHeaderCount() {
        #expect(CourseScreen.lessonHeaderNote("24 lezioni · 14 fatte",
            compactLayout: CourseScreen.usesCompactLayout(windowWidth: 960)) == nil)
    }

    /// At board width, the complete count stays available beside the lesson filters.
    @Test func boardWindowKeepsLessonHeaderCount() {
        let count = "24 lezioni · 14 fatte"
        #expect(CourseScreen.lessonHeaderNote(count,
            compactLayout: CourseScreen.usesCompactLayout(windowWidth: 1280)) == count)
    }

    /// Exact equality belongs to the full layout; the immediately smaller width is compact.
    /// Guards against an inclusive comparison moving the board into the compact variant.
    @Test func thresholdBelongsToFullLayout() {
        let threshold = BeepbarStyle.CourseLayout.fullToolbarMinimumWidth
        #expect(threshold == 1280)
        #expect(CourseScreen.usesCompactLayout(windowWidth: threshold.nextDown))
        #expect(!CourseScreen.usesCompactLayout(windowWidth: threshold))
        #expect(!CourseScreen.usesCompactLayout(windowWidth: threshold.nextUp))
    }
}
