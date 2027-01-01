import Foundation
import SwiftUI
import BeepbarCore

/// Which of a course's files belong to a lesson: `LessonFiles` over the page's rows.
/// Files the user excluded or trashed are never offered.
nonisolated enum LectureMaterials {
    typealias Key = LessonFiles.Key

    /// `layout`: the one `files` were listed with (`courseMaterialsLayouts`).
    static func files(for recording: RecmanRecording, in files: [CourseMaterialsFile], layout: CourseLayout?,
                      timeZone: TimeZone = PreviewClock.calendar.timeZone) -> [CourseMaterialsFile] {
        LessonFiles.files(title: recording.title, recordedAt: recording.recordedAt, in: files.filter { !$0.isExcluded },
                          layout: layout, timeZone: timeZone) { $0.path }
    }

    static func key(of name: String) -> Key? { LessonFiles.key(of: name) }
}

/// Feeds the Lecture page with its lesson's files: reads the course's listing (the same one the
/// course's Materials pane uses, refreshed on entry), keeps the files of the lesson and
/// hands the page `showsMaterials == false` when there are none.
struct LectureMaterialsHost<Content: View>: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    let route: LectureRoute
    @ViewBuilder let content: (_ showsMaterials: Bool, _ source: CourseMaterialsSource?) -> Content

    private var matched: [CourseMaterialsFile] {
        guard let id = route.courseID, let files = authentication.courseMaterialsFiles[id] else { return [] }
        return LectureMaterials.files(for: route.recording, in: files, layout: authentication.courseMaterialsLayouts[id])
    }

    var body: some View {
        let files = matched
        let source: CourseMaterialsSource? = route.courseID.flatMap { id in
            guard !files.isEmpty, var source = authentication.courseMaterialsSource(courseID: id) else { return nil }
            source.files = files
            return source
        }
        content(source != nil, source)
            .task(id: "\(authentication.courseMaterialsIdentity)-\(route.courseID ?? -1)-\(authentication.canLoadCourseMaterials)") {
                guard let id = route.courseID else { return }
                await authentication.refreshCourseMaterials(courseID: id)
            }
    }
}
