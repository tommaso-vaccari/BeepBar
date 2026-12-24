import Foundation

/// Which of a course's files belong to a lesson (the Lecture page's «Materiali di questa lezione», on the Mac and on Windows).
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
public enum LessonFiles {
    public enum Kind: String, Sendable { case lab, lecture, exercise }
    public struct Key: Hashable, Sendable {
        public let kind: Kind
        public let number: Int
        public init(kind: Kind, number: Int) { self.kind = kind; self.number = number }
    }

    /// `files`: only the ones that can be offered. `path`: relative to the course, with `/`.
    public static func files<File>(title: String, recordedAt: Date, in files: [File], timeZone: TimeZone = .current, path: (File) -> String) -> [File] {
        let paths = files.map(path)
        let week = WeekLayout.weekStart(of: recordedAt, timeZone: timeZone)
        let ofWeek = files.indices.filter { index in
            guard let slash = paths[index].firstIndex(of: "/") else { return false }
            let folder = paths[index][..<slash]
            return folder == Substring(week) || folder.hasPrefix(week + " ")
        }
        return (ofWeek.isEmpty ? named(title, in: paths) : ofWeek).map { files[$0] }
    }

    /// The (kind, number) a title or a path component names, only when it names exactly one.
    public static func key(of name: String) -> Key? {
        let keys = keys(in: name)
        return keys.count == 1 ? keys.first : nil
    }

    private static let pattern = try! NSRegularExpression(
        pattern: "(?<![a-z])(laboratory|laboratorio|lab|lecture|lezione|lesson|esercitazione|exercise|esercizio)s?(?![a-z])[\\s._#:\\-nº°]*0*([0-9]+)(?![0-9a-z])")

    private static func keys(in name: String) -> Set<Key> {
        // Most names have no number, and the expression is slow on Windows.
        guard name.utf8.contains(where: { (0x30...0x39).contains($0) }) else { return [] }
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

    /// The indices of the files that belong to the lesson by name.
    private static func named(_ title: String, in paths: [String]) -> [Int] {
        guard let wanted = key(of: title) else { return [] }
        let parts = paths.map { $0.split(separator: "/").map(String.init) }
        // The files of a folder share its name, and the expression is slow on Windows.
        let matching = Set(parts.joined()).filter { key(of: $0) == wanted }
        // A matching folder: the outermost one, at any depth. Two unrelated ones are ambiguous.
        var folders: Set<[String]> = []
        for file in parts {
            for end in file.indices.dropLast() where matching.contains(file[end]) { folders.insert(Array(file[...end])) }
        }
        let outermost = folders.filter { folder in
            !folders.contains { $0.count < folder.count && Array(folder.prefix($0.count)) == $0 }
        }
        if outermost.count > 1 { return [] }
        if let folder = outermost.first { return parts.indices.filter { Array(parts[$0].prefix(folder.count)) == folder } }
        return parts.indices.filter { parts[$0].last.map(matching.contains) == true }
    }
}
