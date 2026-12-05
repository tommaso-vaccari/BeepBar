import Foundation
import SwiftUI
import BeepbarCore

/// Which of a course's files belong to a lesson (the Lecture page's «Materiali di questa lezione»).
///
/// The only link between a lesson and a file is the week: with the course organized «Per
/// settimana» (`CourseLayout.week`), the files sit in a folder named after the Monday of the week
/// the teacher published them in (`WeekLayout.folderName`, «2026-11-23 · Settimana del 23 nov»).
/// A lesson belongs to the week of its recording date, so its materials are the files in that
/// week's folder. A course in any other layout has no week folders, so no lesson has materials
/// and the box is hidden. Files the user excluded or trashed are not offered.
nonisolated enum LectureMaterials {
    static func files(for recording: RecmanRecording, in files: [CourseMaterialsFile],
                      timeZone: TimeZone = .current) -> [CourseMaterialsFile] {
        let week = WeekLayout.weekStart(of: recording.recordedAt, timeZone: timeZone)
        return files.filter { file in
            guard !file.isExcluded, let folder = file.path.split(separator: "/", maxSplits: 1).first,
                  file.path.contains("/") else { return false }
            return folder == Substring(week) || folder.hasPrefix(week + " ")
        }
    }
}

/// Feeds the Lecture page with its lesson's files: reads the course's listing (the same one the
/// course's Materials pane uses, refreshed on entry), keeps the files of the lesson's week and
/// hands the page `showsMaterials == false` when there are none.
struct LectureMaterialsHost<Content: View>: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    let route: LectureRoute
    @ViewBuilder let content: (_ showsMaterials: Bool, _ source: CourseMaterialsSource?) -> Content

    private var matched: [CourseMaterialsFile] {
        guard let id = route.courseID, let files = authentication.courseMaterialsFiles[id] else { return [] }
        return LectureMaterials.files(for: route.recording, in: files)
    }

    var body: some View {
        let files = matched
        let source: CourseMaterialsSource? = route.courseID.flatMap { id in
            guard !files.isEmpty, var source = authentication.courseMaterialsSource(courseID: id) else { return nil }
            source.files = files
            return source
        }
        content(source != nil, source)
            .task(id: "\(authentication.courseMaterialsIdentity)-\(route.courseID ?? -1)") {
                guard let id = route.courseID else { return }
                await authentication.refreshCourseMaterials(courseID: id)
            }
    }
}
