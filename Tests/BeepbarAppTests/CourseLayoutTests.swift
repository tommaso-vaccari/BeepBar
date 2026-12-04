import Foundation
import Testing
@testable import BeepbarApp

/// Width policy shared by the course hero and toolbar (#339); no window or account is needed.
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
