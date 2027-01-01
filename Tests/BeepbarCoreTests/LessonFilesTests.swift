import Foundation
import Testing
@testable import BeepbarCore

/// The files of a lesson (`LessonFiles`); the Mac's page has its own cases in `LectureMaterialsTests`.
struct LessonFilesTests {
    private static let utc = TimeZone(identifier: "UTC")!

    private static let rome = TimeZone(identifier: "Europe/Rome")!

    private func files(_ title: String, _ date: String, _ paths: [String], _ layout: CourseLayout?, timeZone: TimeZone = utc) -> [String] {
        LessonFiles.files(title: title, recordedAt: ISO8601DateFormatter().date(from: date)!, in: paths, layout: layout, timeZone: timeZone) { $0 }
    }

    /// #1052: both rules used to run whatever the layout was, the week first and then the name.
    @Test(arguments: [
        (CourseLayout.week, ["2026-11-23/readme.pdf"], []),
        (.module, ["lab-04.pdf"], ["lab-04.pdf"]),
        (.webeep, ["lab-04.pdf"], ["lab-04.pdf"]),
        (nil, [], []),
    ] as [(CourseLayout?, [String], [String])])
    func onlyTheRuleOfTheLayoutApplies(layout: CourseLayout?, both: [String], named: [String]) {
        // Sunday 22 in UTC, Monday 23 in Rome.
        let date = "2026-11-22T23:30:00Z"
        #expect(files("Lab 4", date, ["2026-11-23/readme.pdf", "lab-04.pdf"], layout, timeZone: Self.rome) == both)
        #expect(files("Lab 4", date, ["lab-04.pdf"], layout, timeZone: Self.rome) == named)
    }

    @Test func theWeekIsTheOneOfTheGivenTimeZone() {
        let paths = ["2026-11-16 · Settimana del 16 nov/a.pdf", "2026-11-23 · Settimana del 23 nov/b.pdf"]
        #expect(files("Lab 4", "2026-11-22T23:30:00Z", paths, .week) == [paths[0]])
        #expect(files("Lab 4", "2026-11-22T23:30:00Z", paths, .week, timeZone: Self.rome) == [paths[1]])
        #expect(files("Lab 4", "2026-11-22T22:59:59Z", paths, .week, timeZone: Self.rome) == [paths[0]], "the last second of Sunday")
    }

    /// The folder is matched at the root of the course, with any name after its date: the student can rename it.
    @Test func aWeekShowsItsFolderInOrderAndNothingElse() {
        let paths = ["2026-11-23 · Settimana del 23 nov/b.pdf", "2026-11-16 · Settimana del 16 nov/lab-04.pdf", "2026-11-23 my week/a/lab-05.pdf",
                     "lab-04/main.cpp", "2026-11-23.pdf", "2026-11-234/x.pdf", "Lezioni/2026-11-23/x.pdf"]
        #expect(files("Lab 4", "2026-11-24T10:00:00Z", paths, .week) == [paths[0], paths[2]])
        #expect(files("Lab 4", "2020-01-08T10:00:00Z", paths, .week).isEmpty, "an empty week borrowed the files of another one")
    }

    @Test(arguments: [CourseLayout.module, .webeep])
    func aFolderWinsOverFilesAndTwoFoldersMatchNothing(layout: CourseLayout) {
        func named(_ title: String, _ paths: [String]) -> [String] { files(title, "2026-11-24T10:00:00Z", paths, layout) }
        #expect(named("Lab 4", ["lab-04/code/lab-04-solution/a.cpp", "lab-04/notes.pdf", "lab_04.pdf"]) == ["lab-04/code/lab-04-solution/a.cpp", "lab-04/notes.pdf"])
        #expect(named("Lab 4", ["lab_04.pdf", "x/lab 4 slides.pdf", "lab-14.pdf"]) == ["lab_04.pdf", "x/lab 4 slides.pdf"])
        // The folder of the lesson's Monday never settles what the name leaves in doubt.
        let week = "2026-11-23 · Settimana del 23 nov/x.cpp"
        #expect(named("Lab 4", ["a/lab-04/x.cpp", "b/lab-04/x.cpp", week]).isEmpty)
        #expect(named("Heat equation", ["lab-04/x.cpp", week]).isEmpty)
    }

    @Test(arguments: [("Esercitazione n. 3", LessonFiles.Key(kind: .exercise, number: 3)), ("Laboratory lecture 12", .init(kind: .lecture, number: 12)), ("Lab 4 · Lecture 2", nil), ("lab4x", nil), ("Lab", nil)])
    func aNameSaysOneKindAndNumber(name: String, key: LessonFiles.Key?) {
        #expect(LessonFiles.key(of: name) == key)
    }
}
