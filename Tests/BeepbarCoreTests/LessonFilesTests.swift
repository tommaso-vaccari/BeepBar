import Foundation
import Testing
@testable import BeepbarCore

/// The files of a lesson (`LessonFiles`); the Mac's page has its own cases in `LectureMaterialsTests`.
struct LessonFilesTests {
    private static let utc = TimeZone(identifier: "UTC")!

    private func files(_ title: String, _ date: String, _ paths: [String]) -> [String] {
        LessonFiles.files(title: title, recordedAt: ISO8601DateFormatter().date(from: date)!, in: paths, timeZone: Self.utc) { $0 }
    }

    @Test func theWeekFolderComesFirst() {
        let paths = ["2026-11-23 · Settimana del 23 nov/slides.pdf", "2026-11-16 · Settimana del 16 nov/slides.pdf", "lab-04/main.cpp", "2026-11-23.pdf"]
        #expect(files("Lab 4", "2026-11-24T10:00:00Z", paths) == [paths[0]])
        #expect(files("Lab 4", "2020-01-08T10:00:00Z", paths) == [paths[2]])
    }

    @Test func aFolderWinsOverFilesAndTwoFoldersMatchNothing() {
        #expect(files("Lab 4", "2020-01-08T10:00:00Z", ["lab-04/code/lab-04-solution/a.cpp", "lab-04/notes.pdf", "lab_04.pdf"]) == ["lab-04/code/lab-04-solution/a.cpp", "lab-04/notes.pdf"])
        #expect(files("Lab 4", "2020-01-08T10:00:00Z", ["lab_04.pdf", "x/lab 4 slides.pdf", "lab-14.pdf"]) == ["lab_04.pdf", "x/lab 4 slides.pdf"])
        #expect(files("Lab 4", "2020-01-08T10:00:00Z", ["a/lab-04/x.cpp", "b/lab-04/x.cpp"]).isEmpty)
        #expect(files("Heat equation", "2020-01-08T10:00:00Z", ["lab-04/x.cpp"]).isEmpty)
    }

    @Test(arguments: [("Esercitazione n. 3", LessonFiles.Key(kind: .exercise, number: 3)), ("Laboratory lecture 12", .init(kind: .lecture, number: 12)), ("Lab 4 · Lecture 2", nil), ("lab4x", nil), ("Lab", nil)])
    func aNameSaysOneKindAndNumber(name: String, key: LessonFiles.Key?) {
        #expect(LessonFiles.key(of: name) == key)
    }
}
