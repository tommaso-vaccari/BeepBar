import SwiftUI
import BeepbarCore

/// Slice 3b (issue #337 skeleton): a course's lessons. Until 3b lands it is today's Recordings
/// page on that course: the window controller points Recordings at the course
/// (`RecordingsController.selectDestination(.course(id))`) on every navigation, before this draws,
/// so the course's lessons, the sign-in banner and the Webex «+» are all where they were.
struct CourseLessonsScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController

    var body: some View {
        RecordingsPage(authentication: authentication, recordings: recordings)
    }
}
