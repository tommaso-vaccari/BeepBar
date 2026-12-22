import SwiftUI
import BeepbarCore

/// A course's page (spec §3, mockup `course`): the cover, then its lessons on the left and its
/// materials on the right, side by side, with no tabs. Slice 3b draws the cover and the lessons
/// (`CourseLessonsScreen`); slice 3c replaces the materials pane. With Recordings off the
/// materials take the whole page.
struct CourseScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    let router: ShellRouter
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

    /// Whether the page has the lessons pane. `RecordingsController.isEnabled` is the single source:
    /// it is false with the switch off and for a university without recordings (#403).
    nonisolated static func showsLessons(recordingsEnabled: Bool) -> Bool { recordingsEnabled }

    var body: some View {
        if Self.showsLessons(recordingsEnabled: recordings.isEnabled) {
            CourseLessonsScreen(authentication: authentication, recordings: recordings, router: router, link: link, courseID: courseID, compactLayout: compactLayout,
                                materials: { CourseMaterialsScreen(authentication: authentication, router: router, courseID: courseID) },
                                sampleSource: sampleSource)
                // A new course starts with its own selection, filter and pinned rows.
                .id(courseID)
        } else {
            materialsOnly
        }
    }

    /// Recordings off (switch off, or a university without them): the page is the cover and the
    /// materials pane at full width, with the same insets and gap as the two-pane page, so the
    /// cover stays and the pane takes the room the lessons would have had (#403).
    private var materialsOnly: some View {
        let hue = link?.hueIndex ?? 1
        let course = authentication.courses.first { $0.id == courseID }
        let title = course?.displayName ?? link?.name ?? ""
        let folder: String? = {
            guard let root = authentication.rootURL, let name = authentication.courseFolders[courseID] else { return nil }
            return CoursesTableModel.displayPath(of: root.appending(path: name, directoryHint: .isDirectory))
        }()
        return VStack(spacing: ComponentMetrics.courseGap) {
            ComponentCourseCover(title: title, detail: "", courseID: courseID, hueIndex: hue,
                                 meta: folder.map { [$0] } ?? [], compactLayout: compactLayout) { EmptyView() }
                .courseEntrance(token: courseID)
            ComponentSurface {
                CourseMaterialsScreen(authentication: authentication, router: router, courseID: courseID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .clipShape(RoundedRectangle(cornerRadius: ComponentMetrics.pane.radius))
            .tourTarget(.materialsPane)
            .courseEntrance(token: courseID, delay: 0.07)
        }
        .padding(ComponentMetrics.contentPadding)
        .id(courseID)
    }
}
