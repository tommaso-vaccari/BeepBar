import SwiftUI
import BeepbarCore

/// A course's page (spec §3, mockup `course`): the cover, then its lessons on the left and its
/// materials on the right, side by side, with no tabs. Slice 3b draws the cover and the lessons
/// (`CourseLessonsScreen`); slice 3c replaces the materials pane. With Recordings off the
/// materials take the whole page.
struct CourseScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var router: ShellRouter
    let courseID: Int64
    var compactLayout = false

    /// A window-width decision shared by the shell toolbar, course cover and lesson header (#339).
    nonisolated static func usesCompactLayout(windowWidth: CGFloat) -> Bool {
        windowWidth < BeepbarStyle.CourseLayout.fullToolbarMinimumWidth
    }

    /// The count yields to the primary pane's filter controls at compact widths (#339).
    nonisolated static func lessonHeaderNote(_ countText: String, compactLayout: Bool) -> String? {
        compactLayout ? nil : countText
    }

    /// The harness's sample lessons (DEBUG only; nil in Release and outside the harness).
    private var sampleSource: CourseLessonsSource? {
        #if DEBUG
        CourseLessonsSample.active?.source(courseID: courseID)
        #else
        nil
        #endif
    }

    /// The course as the sidebar lists it: its colour and abbreviation.
    private var link: ShellCourseLink? {
        let groups = ShellLiveState.groups(authentication)
        return (groups.synced + groups.unsynced).first { $0.id == courseID }
    }

    var body: some View {
        if recordings.isEnabled {
            CourseLessonsScreen(authentication: authentication, recordings: recordings, router: router, link: link, courseID: courseID, compactLayout: compactLayout,
                                materials: { CourseMaterialsScreen(authentication: authentication, router: router, courseID: courseID) },
                                sampleSource: sampleSource)
                // A new course starts with its own selection, filter and pinned rows.
                .id(courseID)
        } else {
            CourseMaterialsScreen(authentication: authentication, router: router, courseID: courseID)
        }
    }
}
