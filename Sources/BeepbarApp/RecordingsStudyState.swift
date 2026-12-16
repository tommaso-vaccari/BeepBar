import Foundation
import BeepbarCore

/// A navigation choice inside Registrazioni; unlike a course ID, Watchlist spans all courses.
enum RecordingsDestination: Codable, Hashable {
    case watchlist
    case course(Int64)
}

/// Personal study choices belong to an account, not to the expiring Polimi browser session.
/// Bookmarks retain metadata so the global list is useful before courses are loaded again.
struct RecordingsStudyState: Codable, Equatable {
    struct Bookmark: Codable, Equatable, Identifiable {
        var recording: RecmanRecording
        var courseName: String
        var unavailable = false
        var id: String { RecordingsStudyState.identity(recording) }
    }

    var bookmarks: [Bookmark] = []
    var destination: RecordingsDestination?

    /// Course and year keep reused remote identifiers from sharing personal state.
    nonisolated static func identity(_ recording: RecmanRecording) -> String {
        "\(recording.academicYear):\(recording.courseCode):\(recording.id)"
    }

    nonisolated func contains(_ recording: RecmanRecording) -> Bool {
        bookmarks.contains { $0.id == Self.identity(recording) }
    }

    /// Search includes the course name and preserves bookmarks outside the current results.
    nonisolated func visibleBookmarks(query: String) -> [Bookmark] {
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
    nonisolated func watchlistEntries(manual: ManualWebexLessons, visibleCourseIDs: Set<Int64> = [], fallbackCourseName: String, query: String) -> [Bookmark] {
        var combined = self
        combined.bookmarks += manual.lessons.filter { Self.showsInWatchlist($0, visibleCourseIDs: visibleCourseIDs, hiddenIDs: manual.hiddenIDs) }.map {
            Bookmark(recording: $0.recording, courseName: $0.courseName.isEmpty ? fallbackCourseName : $0.courseName)
        }
        return combined.visibleBookmarks(query: query)
    }

    struct WatchlistSection: Identifiable {
        enum ID: Hashable { case archive(String, Int), course(Int64), unassigned }
        let id: ID
        let title: String
        var bookmarks: [Bookmark]
    }

    /// Keep archive identities distinct even when course titles coincide; only map a course ID
    /// to an archive key when that mapping is unambiguous.
    nonisolated static func watchlistSections(_ entries: [Bookmark], manual: ManualWebexLessons,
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
    nonisolated static func showsInWatchlist(_ lesson: ManualWebexLesson, visibleCourseIDs: Set<Int64>, hiddenIDs: Set<String> = []) -> Bool {
        if hiddenIDs.contains(lesson.id) { return false }
        if WeBeepLinkedRecordings.isLinked(id: lesson.id) { return lesson.isWatchlisted }
        guard let courseID = lesson.courseID else { return true }
        return lesson.isWatchlisted || !visibleCourseIDs.contains(courseID)
    }

    /// Only a complete, successful listing can mark an old bookmark unavailable. Never delete it.
    nonisolated mutating func reconcile(_ recordings: [RecmanRecording], for key: RecmanCourseKey) {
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

#if DEBUG
/// Deterministic lessons for the isolated --ui-preview --watchlist-preview demo; no Polimi requests.
@MainActor final class WatchlistPreviewBrowser: RecmanBrowsing {
    /// The demo student's courses, in the order the sidebar lists them. The first is the one the
    /// design shows: its five lessons carry every state (new, started, watched, not bookmarked).
    static let courseNames = ["055002 - NUMERICAL ANALYSIS FOR MATHEMATICAL ENGINEERING [2026-27]", "055003 - PARALLEL COMPUTING [2026-27]",
                              "055001 - ADVANCED METHODS FOR SCIENTIFIC COMPUTING [2026-27]", "055004 - NUMERICAL METHODS FOR PARTIAL DIFFERENTIAL EQUATIONS [2026-27]",
                              "055005 - QUANTUM PHYSICS [2026-27]"]
    /// The demo course with the full set of states and its address for the student.
    static let showcaseCourseCode = "055001"
    static let studentEmail = "max.kernel@mail.polimi.it"
    var isOpen = false
    func open(cookies: [HTTPCookie]) async { isOpen = true }
    func cookies() async -> [HTTPCookie] { [] }
    func signIn() async throws {}
    func close() { isOpen = false }

    private struct Lesson {
        let title: String
        let kind: String
        /// Seconds since 1970 (Europe/Rome wall clock converted once, so the demo reads the same
        /// on any machine).
        let at: TimeInterval
        let minutes: Int
    }

    private static let showcase: [Lesson] = [
        Lesson(title: "End the lecture on MPI and the lecture on libraries.", kind: "Lezione", at: 1_795_080_600, minutes: 102),
        Lesson(title: "Lab 07: The cluster and PBS, parallel algorithms, a first MPI program", kind: "Laboratorio", at: 1_794_562_080, minutes: 106),
        Lesson(title: "Introduction to parallel computing and MPI (beginning)", kind: "Lezione", at: 1_794_475_200, minutes: 105),
        Lesson(title: "Lab 06: More STL algorithms and recursive templates: derivatives of any order", kind: "Laboratorio", at: 1_793_957_400, minutes: 17),
        Lesson(title: "Lab 05: Sparse matrices (map-based and COO) and STL algorithms", kind: "Laboratorio", at: 1_793_353_260, minutes: 19),
    ]

    static func lessons(for key: RecmanCourseKey) -> [RecmanRecording] {
        key.courseCode == showcaseCourseCode ? showcaseLessons(for: key) : makeLessons(["Sparse matrices and CSR", "Krylov methods", "Preconditioning"].enumerated().map { index, title in
            Lesson(title: title, kind: "Lezione", at: 1_795_000_000 - Double(index) * 86_400, minutes: 60 + index * 15)
        }, key: key)
    }

    /// The five lessons of the design's course, under whatever course `key` names (the test
    /// fixture's course has another code).
    static func showcaseLessons(for key: RecmanCourseKey) -> [RecmanRecording] { makeLessons(showcase, key: key) }

    private static func makeLessons(_ items: [Lesson], key: RecmanCourseKey) -> [RecmanRecording] {
        items.enumerated().map { index, item in
            let id = "demo-\(key.courseCode)-\(index)"
            return RecmanRecording(id: id, courseCode: key.courseCode, academicYear: key.academicYear,
                title: item.title, recordedAt: Date(timeIntervalSince1970: item.at),
                kind: item.kind, duration: "\(item.minutes) min", size: nil,
                previewURL: URL(string: "https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link=&transfer_id=\(id)")!)
        }
    }

    /// Indices (in the showcase) of the lessons the demo bookmarks, and of those it leaves unseen.
    static let showcaseBookmarkedIndices = [0, 1, 3]
    static let showcaseUnseenIndices = [0]

    /// The demo's saved watch progress, by lesson identity: started (38 %, 72 %) and watched.
    static func progress(for key: RecmanCourseKey) -> [String: RecordingWatchEntry] {
        let lessons = showcaseLessons(for: key)
        func identity(_ index: Int) -> String { RecordingsStudyState.identity(lessons[index]) }
        return [identity(1): RecordingWatchEntry(furthest: 0.38), identity(2): RecordingWatchEntry(furthest: 1, completed: .playback),
                identity(3): RecordingWatchEntry(furthest: 1, completed: .playback), identity(4): RecordingWatchEntry(furthest: 0.72)]
    }
    /// The ids the demo shows as new.
    static func unseen(for key: RecmanCourseKey) -> Set<String> {
        let lessons = showcaseLessons(for: key)
        return Set(showcaseUnseenIndices.map { lessons[$0].id })
    }
    func recordings(for key: RecmanCourseKey) async throws -> [RecmanRecording] { Self.lessons(for: key) }
    func playbackURL(for recording: RecmanRecording) async throws -> URL { throw RecmanBrowserError.playbackUnavailable }
    func stream(for recording: RecmanRecording, email: PolimiEmail?) async throws -> RecordingStream { throw RecmanBrowserError.playbackUnavailable }
}
#endif
