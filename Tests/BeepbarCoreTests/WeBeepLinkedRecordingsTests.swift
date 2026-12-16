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

    @Test func listsSavedBeforeTheDismissedSetStillDecode() throws {
        struct Old: Codable { var lessons: [ManualWebexLesson] }
        let data = try PropertyListEncoder().encode(Old(lessons: []))
        #expect(try PropertyListDecoder().decode(ManualWebexLessons.self, from: data).dismissedLinkedIDs.isEmpty)
    }
}
