import Foundation
import BeepbarCore
import BeepbarEngine

#if DEBUG
/// Deterministic lessons for the isolated --ui-preview --watchlist-preview demo; no Polimi requests.
@MainActor final class WatchlistPreviewBrowser: RecordingsBrowser {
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
    func recoverStream(for recording: RecmanRecording, player: URL, email: PolimiEmail?) async throws -> RecordingStream { throw RecmanBrowserError.playbackUnavailable }
    func warmArchive() async throws {}
    func renewWebexTicket(email: PolimiEmail) async throws {}
    func prepareStream(for recording: RecmanRecording, player: URL?) async throws -> RecordingStream { throw RecmanBrowserError.playbackUnavailable }
    func quietStream(for recording: RecmanRecording) async throws -> RecordingStream { throw RecmanBrowserError.playbackUnavailable }
}
#endif
