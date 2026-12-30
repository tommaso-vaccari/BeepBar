import Foundation
import Testing
@testable import BeepbarCore

/// Recordings a course links on its WeBeep page: synthetic course data and addresses only.
struct WeBeepLinkedRecordingsTests {
    private let uuidA = "0123456789abcdef0123456789abcdef"
    private let uuidB = "fedcba9876543210fedcba9876543210"

    private func link(_ name: String, _ url: String, module: Int64 = 1, section: String = "Recordings") -> RemoteContentLink {
        RemoteContentLink(moduleID: module, moduleName: name, sectionName: section, url: URL(string: url)!)
    }

    private func rome(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    @Test func playbackAndShareFormsBecomeStableDatedLessons() {
        let links = [
            link("Lecture 01 - October 25, 2026", "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(uuidA)/playback", module: 1),
            link("Lecture 10 - December 2, 2026", "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/\(uuidB)/playback", module: 2),
        ]
        let lessons = WeBeepLinkedRecordings.lessons(courseID: 42, links: links)
        #expect(lessons.map(\.title) == ["Lecture 1", "Lecture 10"])
        #expect(lessons.map(\.recordedAt) == [rome(2026, 10, 25), rome(2026, 12, 2)])
        #expect(lessons.allSatisfy { $0.courseID == 42 && ManualWebexLesson.isManual($0.recording) && WeBeepLinkedRecordings.isLinked(id: $0.id) })
        #expect(lessons[0].link.absoluteString == "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/\(uuidA)")
        // The same links again, in another order and from a later run: the same ids.
        #expect(WeBeepLinkedRecordings.lessons(courseID: 42, links: links.reversed(), now: .distantFuture).map(\.id).sorted() == lessons.map(\.id).sorted())
        #expect(WeBeepLinkedRecordings.lessons(courseID: 43, links: links).map(\.id) != lessons.map(\.id))
    }

    @Test func ignoresOtherHostsAndDuplicates() {
        let webex = "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(uuidA)/playback"
        let links = [
            link("Lecture 01", "https://www.youtube.com/watch?v=abc"),
            link("Lecture 02", "https://politecnicomilano.webex.com.evil.test/webappng/sites/politecnicomilano/recording/\(uuidA)/playback"),
            link("Lecture 03", webex, module: 3),
            link("Lecture 03 again", webex + "?utm=1", module: 4),
        ]
        let lessons = WeBeepLinkedRecordings.lessons(courseID: 1, links: links)
        #expect(lessons.count == 1)
        #expect(WeBeepLinkedRecordings.lessons(courseID: 1, links: links, skipping: [lessons[0].link]).isEmpty)
    }

    @Test func toleratesItalianNamesAndMissingParts() {
        #expect(WeBeepLinkedRecordings.parseName("Lezione 03 - 25 ottobre 2026").title == "Lezione 3")
        #expect(WeBeepLinkedRecordings.parseName("Lezione 03 - 25 ottobre 2026").date == rome(2026, 10, 25))
        #expect(WeBeepLinkedRecordings.parseName("Lecture 2 - 03/11/2026").date == rome(2026, 11, 3))
        let noDate = WeBeepLinkedRecordings.parseName("Lecture 04")
        #expect(noDate.title == "Lecture 04" && noDate.date == nil)
        let noNumber = WeBeepLinkedRecordings.parseName("Guest talk - November 3, 2026")
        #expect(noNumber.title == "Guest talk - November 3, 2026" && noNumber.date == rome(2026, 11, 3))
        #expect(WeBeepLinkedRecordings.parseName("Lecture 9 - Febtember 40, 2026").date == nil)
    }

    /// #918 A04-F01: two courses link one recording; each keeps its own lesson.
    @Test func twoCoursesLinkingOneRecordingBothKeepIt() {
        let links = [link("Lecture 01", "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(uuidA)/playback")]
        var lessons = ManualWebexLessons()
        lessons.adopt(WeBeepLinkedRecordings.lessons(courseID: 5, links: links))
        lessons.adopt(WeBeepLinkedRecordings.lessons(courseID: 6, links: links))
        #expect(lessons.lessons.map(\.courseID) == [5, 6])
        let again = lessons.adopt(WeBeepLinkedRecordings.lessons(courseID: 6, links: links))
        #expect(!again)
    }

    @Test func adoptKeepsProgressAndRespectsDeletion() throws {
        let links = [link("Lecture 01 - October 25, 2026", "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(uuidA)/playback")]
        let found = WeBeepLinkedRecordings.lessons(courseID: 5, links: links)
        var lessons = ManualWebexLessons()
        let first = lessons.adopt(found)
        #expect(first)
        lessons.lessons[0].durationSeconds = 3_600
        let second = lessons.adopt(found)
        #expect(!second)
        #expect(lessons.lessons[0].durationSeconds == 3_600)
        // A lesson already added by hand with the same link is not duplicated.
        var manual = ManualWebexLessons()
        try manual.add(link: found[0].link.absoluteString, title: "Mine", courseName: "")
        let duplicate = manual.adopt(found)
        #expect(!duplicate)
        // Deleted once, not brought back; the deletion survives storage and a reset of progress.
        lessons.remove(id: found[0].id)
        let afterDelete = lessons.adopt(found)
        #expect(!afterDelete && lessons.lessons.isEmpty)
        var restored = try PropertyListDecoder().decode(ManualWebexLessons.self, from: PropertyListEncoder().encode(lessons.forgettingProgress()))
        let afterRestore = restored.adopt(found)
        #expect(!afterRestore)
    }

    private func recording(_ id: String) -> RecmanRecording {
        RecmanRecording(id: id, courseCode: "058168", academicYear: 2026, title: "t", recordedAt: Date(timeIntervalSince1970: 0),
                        kind: "Webex", duration: "", size: nil, previewURL: URL(string: "https://example.test/")!)
    }

    /// ISO dates parse, and two lectures of one day keep their part, so they stay distinct rows.
    @Test func isoDatesAndPartsAreRead() {
        let links = [
            link("Lecture 3 - Part A - 2026-11-04", "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(uuidA)/playback"),
            link("Lecture 3 - Part B - 2026-11-04", "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(uuidB)/playback"),
        ]
        let lessons = WeBeepLinkedRecordings.lessons(courseID: 1, links: links)
        #expect(lessons.map(\.title) == ["Lecture 3 – Part A", "Lecture 3 – Part B"])
        #expect(lessons.allSatisfy { $0.recordedAt == rome(2026, 11, 4) })
    }

    /// Per-course and total caps hold, and deleted ids of a course read in full that no longer
    /// name a link are forgotten, while those of courses not read stay.
    @Test func adoptIsBoundedAndPrunesDeletedIDs() {
        func many(_ course: Int64, _ count: Int) -> [ManualWebexLesson] {
            (0..<count).flatMap { n in
                WeBeepLinkedRecordings.lessons(courseID: course, links: [link("Lecture \(n + 1) - October 25, 2026", "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(String(format: "%032x", Int(course) * 100_000 + n))/playback")])
            }
        }
        var lessons = ManualWebexLessons()
        _ = lessons.adopt(many(1, ManualWebexLessons.maxLinkedPerCourse + 20))
        #expect(lessons.lessons.count == ManualWebexLessons.maxLinkedPerCourse)
        var total = ManualWebexLessons()
        for course in Int64(1)...5 { _ = total.adopt(many(course, ManualWebexLessons.maxLinkedPerCourse)) }
        #expect(total.lessons.count == ManualWebexLessons.maxLinkedTotal)

        var pruned = ManualWebexLessons()
        let one = many(1, 1), two = many(2, 1)
        _ = pruned.adopt(one + two)
        pruned.remove(id: one[0].id)
        pruned.remove(id: two[0].id)
        #expect(pruned.dismissedLinkedIDs == [one[0].id, two[0].id])
        _ = pruned.adopt([], coursesRead: [1])
        #expect(pruned.dismissedLinkedIDs == [two[0].id], "course 1 was read and no longer links it; course 2 was not read")
        let stillThere = pruned.adopt(two, coursesRead: [2])
        #expect(!stillThere && pruned.dismissedLinkedIDs == [two[0].id], "a link still on the page stays deleted")
    }

    /// A stored total stands in for the list until it arrives, so the first paint after launch
    /// already hides linked lessons; a held list wins over it.
    @Test func storedTotalStandsInForTheListAtLaunch() {
        typealias State = LinkedLessonVisibility.Recman
        #expect(State(hasKey: true, recordings: nil, isLoading: false, hasProblem: false, storedTotal: 3) == .hasRecordings)
        #expect(State(hasKey: true, recordings: nil, isLoading: false, hasProblem: false, storedTotal: 0) == .loading)
        #expect(State(hasKey: true, recordings: [], isLoading: false, hasProblem: false, storedTotal: 3) == .empty)
        #expect(State(hasKey: false, recordings: nil, isLoading: false, hasProblem: false, storedTotal: 3) == .noEntry)
    }

    @Test func applyingVisibilityHidesOnlyLinkedLessonsOfCoursesWithRecman() throws {
        let found = WeBeepLinkedRecordings.lessons(courseID: 1, links: [link("Lecture 01", "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(uuidA)/playback")])
        var stored = ManualWebexLessons()
        _ = stored.adopt(found)
        let byHand = try stored.add(link: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=abc123", title: "Guest", courseName: "", courseID: 1)
        let hidden = stored.applyingVisibility { _ in .hasRecordings }
        #expect(hidden.hiddenIDs == [found[0].id] && hidden.recordings(courseID: 1).map(\.id) == [byHand.id])
        #expect(stored.hiddenIDs.isEmpty, "the stored list is not changed")
        #expect(stored.applyingVisibility { _ in .empty }.recordings(courseID: 1).count == 2)
    }

    @Test func recmanIsPrimaryAndLinkedLessonsFillIn() throws {
        typealias State = LinkedLessonVisibility.Recman
        #expect(State(hasKey: false, recordings: nil, isLoading: false, hasProblem: false) == .noEntry)
        #expect(State(hasKey: false, recordings: [recording("a")], isLoading: false, hasProblem: false) == .noEntry)
        #expect(State(hasKey: true, recordings: nil, isLoading: true, hasProblem: false) == .loading)
        #expect(State(hasKey: true, recordings: nil, isLoading: false, hasProblem: false) == .loading)
        #expect(State(hasKey: true, recordings: nil, isLoading: false, hasProblem: true) == .failed)
        #expect(State(hasKey: true, recordings: [], isLoading: true, hasProblem: false) == .empty)
        // A list with recordings, loaded or from the cache, refreshing or after a failed refresh, hides them.
        #expect(State(hasKey: true, recordings: [recording("a")], isLoading: true, hasProblem: true) == .hasRecordings)
        let shows: [State: Bool] = [.noEntry: true, .loading: true, .failed: true, .empty: true, .hasRecordings: false]
        for (state, expected) in shows { #expect(state.showsLinkedLessons == expected) }

        let found = WeBeepLinkedRecordings.lessons(courseID: 1, links: [link("Lecture 01", "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(uuidA)/playback")])
            + WeBeepLinkedRecordings.lessons(courseID: 2, links: [link("Lecture 01", "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(uuidB)/playback")])
        var lessons = ManualWebexLessons()
        _ = lessons.adopt(found)
        let byHand = try lessons.add(link: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=abc123", title: "Guest", courseName: "", courseID: 1)
        #expect(found.allSatisfy { !$0.isWatchlisted } && byHand.isWatchlisted)
        // Course 1 has Recman recordings, course 2 has none: only course 1's linked lesson is hidden.
        lessons.hiddenIDs = LinkedLessonVisibility.hiddenIDs(lessons.lessons) { $0 == 1 ? .hasRecordings : .empty }
        #expect(lessons.hiddenIDs == [found[0].id])
        #expect(lessons.recordings(courseID: 1).map(\.id) == [byHand.id])
        #expect(lessons.recordings(courseID: 2).map(\.id) == [found[1].id])
        #expect(lessons.summaries()[2] != nil)
        // Hidden lessons stay stored with their progress, and are not stored as hidden.
        #expect(lessons.lessons.count == 3)
        let restored = try PropertyListDecoder().decode(ManualWebexLessons.self, from: PropertyListEncoder().encode(lessons))
        #expect(restored.hiddenIDs.isEmpty && restored.lessons.count == 3)
        // Recman's list going away brings them back.
        #expect(LinkedLessonVisibility.hiddenIDs(lessons.lessons) { _ in .failed }.isEmpty)
    }

    @Test func listsSavedBeforeTheDismissedSetStillDecode() throws {
        struct Old: Codable { var lessons: [ManualWebexLesson] }
        let data = try PropertyListEncoder().encode(Old(lessons: []))
        #expect(try PropertyListDecoder().decode(ManualWebexLessons.self, from: data).dismissedLinkedIDs.isEmpty)
    }
}
