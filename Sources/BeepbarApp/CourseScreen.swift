import SwiftUI
import BeepbarCore

/// A course's page (spec §3, mockup `course`): its lessons on the left and its materials on the
/// right, side by side, with no tabs. Slices 3b and 3c replace each side; the container stays.
/// With Recordings off the materials take the whole page.
struct CourseScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var router: ShellRouter
    let courseID: Int64

    var body: some View {
        if recordings.isEnabled {
            HSplitView {
                CourseLessonsScreen(authentication: authentication, recordings: recordings)
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                CourseMaterialsScreen(authentication: authentication, router: router, courseID: courseID)
                    .frame(minWidth: 240, idealWidth: 300, maxWidth: 420, maxHeight: .infinity)
            }
        } else {
            CourseMaterialsScreen(authentication: authentication, router: router, courseID: courseID)
        }
    }
}
