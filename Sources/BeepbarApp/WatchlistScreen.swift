import SwiftUI
import BeepbarCore

/// Slice 3e (issue #337 skeleton): the Watchlist. Until 3e lands it is today's Recordings page on
/// its Watchlist destination (`RecordingsController.selectDestination(.watchlist)`, done by the
/// window controller on every navigation).
struct WatchlistScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController

    var body: some View {
        RecordingsPage(authentication: authentication, recordings: recordings)
    }
}

/// «Aggiungi lezione da link Webex…» (⌘N) from the app menu, which can come from any page: the
/// shell presents today's form itself with today's rule (`canSubmitManualLesson`): the lesson is
/// added only for the account that was signed in when the form opened.
struct ShellAddWebexLessonSheet: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    /// Captured when the sheet opens.
    @State private var owner: Int?

    private var courses: [RemoteCourseSummary] {
        RecmanCourseSidebar(.init(courses: authentication.courses, enabledIDs: authentication.enabledCourseIDs, folders: authentication.courseFolders)).courses
    }

    var body: some View {
        AddWebexLessonSheet(courses: courses) { link, title, courseID in
            let current = courses
            guard RecordingsPresentation.canSubmitManualLesson(owner: owner, currentOwner: recordings.manualLessonOwner,
                                                                courseID: courseID, availableIDs: Set(current.map(\.id))) else { return .failure(.notEditable) }
            let name = current.first { $0.id == courseID }.map(RecordingsPresentation.courseName) ?? ""
            return recordings.addManualLesson(link: link, title: title, courseName: name, courseID: courseID).map { _ in () }
        }
        .onAppear { owner = recordings.manualLessonOwner }
    }
}
