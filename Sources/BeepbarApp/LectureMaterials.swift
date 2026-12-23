import Foundation
import SwiftUI
import BeepbarCore

/// Which of a course's files belong to a lesson (the Lecture page's «Materiali di questa lezione»).
///
/// Two rules, the first that finds something wins; a wrong association is worse than an empty box,
/// so anything doubtful shows nothing (and the box is hidden):
/// 1. The week. With the course organized «Per settimana» (`CourseLayout.week`) the files sit in a
///    folder named after the Monday of the week the teacher published them in
///    (`WeekLayout.folderName`, «2026-11-23 · Settimana del 23 nov»); a lesson belongs to the week
///    of its recording date.
/// 2. The name. Any other layout: the lesson's title says «Lab 4», «Lezione 7»… and a folder or file
///    is called «lab-04-heat equation». Same kind (lab, lecture, exercise) and same number match;
///    no fuzzy comparison, no date. A folder wins over single files; two separate matching
///    folders, or a title without a number, match nothing.
/// Files the user excluded or trashed are never offered.
nonisolated enum LectureMaterials {
    enum Kind: String, Sendable { case lab, lecture, exercise }
    struct Key: Hashable, Sendable { let kind: Kind; let number: Int }

    static func files(for recording: RecmanRecording, in files: [CourseMaterialsFile],
                      timeZone: TimeZone = PreviewClock.calendar.timeZone) -> [CourseMaterialsFile] {
        let visible = files.filter { !$0.isExcluded }
        let week = weekFiles(week: WeekLayout.weekStart(of: recording.recordedAt, timeZone: timeZone), in: visible)
        return week.isEmpty ? nameFiles(title: recording.title, in: visible) : week
    }

    private static func weekFiles(week: String, in files: [CourseMaterialsFile]) -> [CourseMaterialsFile] {
        files.filter { file in
            guard let slash = file.path.firstIndex(of: "/") else { return false }
            let folder = file.path[..<slash]
            return folder == Substring(week) || folder.hasPrefix(week + " ")
        }
    }

    /// The (kind, number) a title or a path component names, only when it names exactly one.
    static func key(of name: String) -> Key? {
        let keys = keys(in: name)
        return keys.count == 1 ? keys.first : nil
    }

    private static let pattern = try! NSRegularExpression(
        pattern: "(?<![a-z])(laboratory|laboratorio|lab|lecture|lezione|lesson|esercitazione|exercise|esercizio)s?(?![a-z])[\\s._#:\\-nº°]*0*([0-9]+)(?![0-9a-z])")

    private static func keys(in name: String) -> Set<Key> {
        let text = name.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let range = NSRange(text.startIndex..., in: text)
        var result: Set<Key> = []
        for match in pattern.matches(in: text, range: range) {
            guard let word = Range(match.range(at: 1), in: text), let digits = Range(match.range(at: 2), in: text),
                  let number = Int(text[digits]) else { continue }
            let kind: Kind = switch text[word] {
            case "lab", "laboratory", "laboratorio": .lab
            case "lecture", "lezione", "lesson": .lecture
            default: .exercise
            }
            result.insert(Key(kind: kind, number: number))
        }
        return result
    }

    private static func nameFiles(title: String, in files: [CourseMaterialsFile]) -> [CourseMaterialsFile] {
        guard let wanted = key(of: title) else { return [] }
        // A matching folder: the outermost one, at any depth. Two unrelated ones are ambiguous.
        var folders: Set<[String]> = []
        for file in files {
            let parts = file.path.split(separator: "/").map(String.init).dropLast()
            for end in parts.indices where key(of: parts[end]) == wanted { folders.insert(Array(parts[...end])) }
        }
        let outermost = folders.filter { folder in
            !folders.contains { $0.count < folder.count && Array(folder.prefix($0.count)) == $0 }
        }
        if outermost.count > 1 { return [] }
        if let folder = outermost.first {
            return files.filter { Array($0.path.split(separator: "/").map(String.init).prefix(folder.count)) == folder }
        }
        return files.filter { key(of: ($0.path as NSString).lastPathComponent) == wanted }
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
            .task(id: "\(authentication.courseMaterialsIdentity)-\(route.courseID ?? -1)-\(authentication.canLoadCourseMaterials)") {
                guard let id = route.courseID else { return }
                await authentication.refreshCourseMaterials(courseID: id)
            }
    }
}
