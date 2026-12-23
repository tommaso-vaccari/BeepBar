import Foundation

/// A navigation choice inside Registrazioni; unlike a course ID, Watchlist spans all courses.
public enum RecordingsDestination: Codable, Hashable, Sendable {
    case watchlist
    case course(Int64)
}

/// Personal study choices belong to an account, not to the expiring Polimi browser session.
/// Bookmarks retain metadata so the global list is useful before courses are loaded again.
public struct RecordingsStudyState: Codable, Equatable, Sendable {
    public struct Bookmark: Codable, Equatable, Identifiable, Sendable {
        public var recording: RecmanRecording
        public var courseName: String
        public var unavailable: Bool
        public var id: String { RecordingsStudyState.identity(recording) }

        public init(recording: RecmanRecording, courseName: String, unavailable: Bool = false) {
            self.recording = recording
            self.courseName = courseName
            self.unavailable = unavailable
        }
    }

    public var bookmarks: [Bookmark] = []
    public var destination: RecordingsDestination?

    public init(bookmarks: [Bookmark] = [], destination: RecordingsDestination? = nil) {
        self.bookmarks = bookmarks
        self.destination = destination
    }

    /// Course and year keep reused remote identifiers from sharing personal state.
    public static func identity(_ recording: RecmanRecording) -> String {
        "\(recording.academicYear):\(recording.courseCode):\(recording.id)"
    }

    public func contains(_ recording: RecmanRecording) -> Bool {
        bookmarks.contains { $0.id == Self.identity(recording) }
    }

    /// Search includes the course name and preserves bookmarks outside the current results.
    public func visibleBookmarks(query: String) -> [Bookmark] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return bookmarks.filter {
            (needle.isEmpty || $0.courseName.localizedStandardContains(needle) || RecordingsPresentation.matches($0.recording, query: needle))
        }.sorted {
            if $0.recording.recordedAt != $1.recording.recordedAt { return $0.recording.recordedAt > $1.recording.recordedAt }
            return $0.id < $1.id
        }
    }

    /// What the Watchlist lists: the archive bookmarks plus the bookmarked Webex lessons, each
    /// as a `Bookmark` of its synthetic row, filtered and sorted like `visibleBookmarks`. A manual
    /// lesson without a course label shows `fallbackCourseName` ("Link Webex", resolved by the
    /// caller in the current language), which search matches too.
    public func watchlistEntries(manual: ManualWebexLessons, visibleCourseIDs: Set<Int64> = [], fallbackCourseName: String, query: String) -> [Bookmark] {
        var combined = self
        combined.bookmarks += manual.lessons.filter { Self.showsInWatchlist($0, visibleCourseIDs: visibleCourseIDs, hiddenIDs: manual.hiddenIDs) }.map {
            Bookmark(recording: $0.recording, courseName: $0.courseName.isEmpty ? fallbackCourseName : $0.courseName)
        }
        return combined.visibleBookmarks(query: query)
    }

    public struct WatchlistSection: Identifiable, Sendable {
        public enum ID: Hashable, Sendable { case archive(String, Int), course(Int64), unassigned }
        public let id: ID
        public let title: String
        public var bookmarks: [Bookmark]
    }

    /// Keep archive identities distinct even when course titles coincide; only map a course ID
    /// to an archive key when that mapping is unambiguous.
    public static func watchlistSections(_ entries: [Bookmark], manual: ManualWebexLessons,
                                               courses: [RemoteCourseSummary], fallback: String) -> [WatchlistSection] {
        let manualByID = Dictionary(manual.lessons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var archiveByCourse: [Int64: RecmanCourseKey] = [:]
        var owners: [RecmanCourseKey: Set<Int64>] = [:]
        for course in courses {
            guard let key = RecmanCourseKey(course: course) else { continue }
            archiveByCourse[course.id] = key
            owners[key, default: []].insert(course.id)
        }
        var sections: [WatchlistSection.ID: WatchlistSection] = [:]
        for bookmark in entries {
            let id: WatchlistSection.ID
            if let lesson = manualByID[bookmark.recording.id], ManualWebexLesson.isManual(bookmark.recording) {
                if let courseID = lesson.courseID {
                    if let key = archiveByCourse[courseID], owners[key]?.count == 1 {
                        id = .archive(key.courseCode, key.academicYear)
                    } else { id = .course(courseID) }
                } else { id = .unassigned }
            } else {
                id = .archive(bookmark.recording.courseCode, bookmark.recording.academicYear)
            }
            if sections[id] == nil {
                let title = id == .unassigned ? fallback : bookmark.courseName
                sections[id] = WatchlistSection(id: id, title: title, bookmarks: [])
            }
            sections[id]?.bookmarks.append(bookmark)
        }
        return sections.values.sorted {
            let comparison = $0.title.localizedStandardCompare($1.title)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            return $0.bookmarks[0].id < $1.bookmarks[0].id
        }
    }

    /// A linked lesson without a visible course needs a row even if it was previously unbookmarked.
    /// A lesson taken from the course page (`WeBeepLinkedRecordings`) is only ever there when
    /// bookmarked, and never while hidden (Recman has the course's recordings).
    public static func showsInWatchlist(_ lesson: ManualWebexLesson, visibleCourseIDs: Set<Int64>, hiddenIDs: Set<String> = []) -> Bool {
        if hiddenIDs.contains(lesson.id) { return false }
        if WeBeepLinkedRecordings.isLinked(id: lesson.id) { return lesson.isWatchlisted }
        guard let courseID = lesson.courseID else { return true }
        return lesson.isWatchlisted || !visibleCourseIDs.contains(courseID)
    }

    /// Only a complete, successful listing can mark an old bookmark unavailable. Never delete it.
    public mutating func reconcile(_ recordings: [RecmanRecording], for key: RecmanCourseKey) {
        let current = Dictionary(recordings.map { (Self.identity($0), $0) }, uniquingKeysWith: { first, _ in first })
        for index in bookmarks.indices where bookmarks[index].recording.courseCode == key.courseCode && bookmarks[index].recording.academicYear == key.academicYear {
            if let fresh = current[bookmarks[index].id] {
                bookmarks[index].recording = fresh
                bookmarks[index].unavailable = false
            } else {
                bookmarks[index].unavailable = true
            }
        }
    }
}
