import BeepbarCore
import Foundation

// What the last sync brought, as NEWS and HOME show it (the Mac's `NewsModel.materials`, `NewsScreen.makeLessons`
// and `HomeScreen.courses`). Pure functions of the snapshot. While a run is on, or after a failure, there is no
// result and so no file news, as on the Mac (`lastSyncSummary`).

/// The files the last sync added to a course: how many, and the ones Home can show.
public struct NewFiles: Sendable, Equatable {
    public var count = 0
    /// The first `ReadModels.fileLimit` in the order of the result; a result can hold thousands.
    public var first: [MaterialInput] = []

    public init(count: Int = 0, first: [MaterialInput] = []) { self.count = count; self.first = first }
}

extension PresentationInputs {
    static func news(_ s: EngineSnapshot) -> [NewsInput] { materialNews(s) + lessonNews(s) }

    /// Ids are `ActivityRowLayout`'s: `<course>/<file|moved|failed|failure>/<remote id>`.
    private static func materialNews(_ s: EngineSnapshot) -> [NewsInput] {
        guard let summary = s.sync.summary else { return [] }
        let platform = MoodleSite.site(id: s.settings.moodleSite).platformName
        let unreadable = BilingualText("Corso non raggiungibile", "Course could not be read").text(for: s.language)
        return summary.affectedCourses.flatMap { course in
            ActivityRowLayout.page(for: course, visible: .max).rows.map { row in
                var news = NewsInput(id: row.id, courseID: course.courseID, kind: .failed, title: "", folder: course.courseFolder, date: summary.completedAt)
                switch row.content {
                case .courseFailure(let reason): (news.title, news.detail) = (unreadable, reason)
                case .file(let item): (news.kind, news.title, news.detail) = (item.kind == .added ? .added : .updated, item.name, news.folder)
                case .moved(let item):
                    // A kept file is still where it was, not in the folder Moodle gave it.
                    if item.outcome == .moved, !item.folder.isEmpty { news.folder = item.folder }
                    (news.kind, news.title, news.detail) = (.moved, item.name, item.explanation(platform: platform).text(for: s.language))
                case .failed(let item): (news.title, news.detail) = (item.name, item.reason)
                }
                return news
            }
        }
    }

    /// The lessons not seen yet of the archives already read. The id names the course too: two courses may share an archive.
    /// `<course>/lesson/<lesson id>`: the Windows app splits it to play the lesson (#932, `docs/windows-c-api.md`).
    private static func lessonNews(_ s: EngineSnapshot) -> [NewsInput] {
        let r = s.recordings
        guard r.isEnabled else { return [] }
        return s.courses.courses.flatMap { course -> [NewsInput] in
            guard let archive = r.keys[course.id].flatMap({ r.listings[$0]?.recordings }) else { return [] }
            let new = archive.filter(r.isNew)
            guard !new.isEmpty else { return [] }
            let numbers = RecmanPresentation.numbers(archive)
            return new.map { recording in
                let name = "\(numbers[recording.id] ?? 0) · \(RecmanPresentation.title(recording))"
                return NewsInput(
                    id: "\(course.id)/lesson/\(RecordingsStudyState.identity(recording))", courseID: course.id, kind: .lesson,
                    title: BilingualText("Lezione \(name)", "Lesson \(name)").text(for: s.language),
                    detail: recording.recordedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(s.language.locale)),
                    date: recording.recordedAt)
            }
        }
    }

    /// Per course, what the last sync added. The result names the file only, so its path is known once the course's
    /// listing has been read; the listing also says which files were excluded or are gone since.
    static func newFiles(_ s: EngineSnapshot) -> [Int64: NewFiles] {
        guard let summary = s.sync.summary else { return [:] }
        var found: [Int64: NewFiles] = [:]
        for course in summary.perCourse where course.added > 0 {
            let listing = s.materials.files[course.courseID].map { Dictionary($0.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
            var files = found[course.courseID] ?? NewFiles()
            for item in course.items where item.kind == .added {
                if let listing {
                    guard let file = listing[item.id], file.state != .excluded, file.state != .trashed else { continue }
                }
                files.count += 1
                guard files.first.count < ReadModels.fileLimit, !files.first.contains(where: { $0.id == item.id }) else { continue }
                var file = listing?[item.id] ?? MaterialInput(id: item.id, path: item.name, modified: summary.completedAt, bytes: 0)
                (file.modified, file.state) = (summary.completedAt, .new)
                files.first.append(file)
            }
            found[course.courseID] = files
        }
        return found
    }

    /// Per course, its latest files: at most as many as Home shows. Of a course whose listing has not been read only
    /// what the last sync updated is known.
    static func recentFiles(_ s: EngineSnapshot) -> [Int64: [MaterialInput]] {
        let pending = Set(s.choices.items.map(\.path))
        var recent: [Int64: [MaterialInput]] = s.materials.files.mapValues { files in
            var latest: [MaterialInput] = []
            for file in files where file.state != .excluded && file.state != .trashed {
                if latest.count == ReadModels.fileLimit, let last = latest.last, (file.modified, file.id) <= (last.modified, last.id) { continue }
                if let path = file.rootPath?.value, pending.contains(path) { continue }
                // Hide personal files on Home only. Keep dot-name handling for listings without metadata (#918).
                if file.state == .personal, file.isHiddenLocal || file.path.hasPrefix(".") || file.path.contains("/.") { continue }
                latest.insert(file, at: latest.firstIndex { (file.modified, file.id) > ($0.modified, $0.id) } ?? latest.count)
                if latest.count > ReadModels.fileLimit { latest.removeLast() }
            }
            return latest
        }
        for course in s.sync.summary?.perCourse ?? [] where course.updated > 0 && recent[course.courseID] == nil {
            recent[course.courseID] = course.items.lazy.filter { $0.kind == .updated }.prefix(ReadModels.fileLimit).map {
                MaterialInput(id: $0.id, path: $0.name, modified: s.sync.summary!.completedAt, bytes: 0)
            }
        }
        return recent
    }
}

extension MovedSyncItem {
    /// Where the file went, or why it stayed. The app's `explanation(platform:)`; #464 deletes the app's.
    func explanation(platform: String) -> BilingualText {
        switch outcome {
        case .moved:
            let place = folder.isEmpty ? BilingualText("nella cartella del corso", "in the course folder") : BilingualText("in “\(folder)”", "to “\(folder)”")
            return BilingualText("Spostato \(place.italian), come su \(platform)", "Moved \(place.english), as on \(platform)")
        case .keptEdited:
            let place = folder.isEmpty ? BilingualText("nella cartella del corso", "in the course folder") : BilingualText("in “\(folder)”", "in “\(folder)”")
            return BilingualText(
                "Su \(platform) ora è \(place.italian). L’hai modificato: scegli in Novità, sotto Da risolvere, se spostarlo",
                "Now \(place.english) on \(platform). You edited it: choose whether to move it under To Resolve in What’s New")
        }
    }
}
