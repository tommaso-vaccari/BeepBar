import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// A lesson's materials are the files of its week's folder (`LectureMaterials`).
struct LectureMaterialsTests {
    private static let utc = TimeZone(identifier: "UTC")!

    private static func recording(_ date: String, title: String = "Lab 4") -> RecmanRecording {
        let formatter = ISO8601DateFormatter()
        return RecmanRecording(id: "r", courseCode: "1", academicYear: 2026, title: title,
                               recordedAt: formatter.date(from: date)!, kind: "video", duration: "90 min", size: nil,
                               previewURL: URL(string: "https://example.com")!)
    }

    private static func file(_ path: String, state: CourseMaterialsFile.State = .synced) -> CourseMaterialsFile {
        CourseMaterialsFile(id: path, path: path, modified: .distantPast, bytes: 1, state: state)
    }

    @Test func keepsTheFilesOfTheLessonsWeekOnly() {
        let files = [Self.file("2026-11-23 · Settimana del 23 nov/slides.pdf"), Self.file("2026-11-23 · Settimana del 23 nov/lab4.zip"),
                     Self.file("2026-11-16 · Settimana del 16 nov/slides.pdf"), Self.file("loose.pdf"), Self.file("Esami/2026-11-23.pdf")]
        // Tuesday 24 Nov 2026 belongs to the week of Monday 23 Nov.
        let result = LectureMaterials.files(for: Self.recording("2026-11-24T10:00:00Z"), in: files, timeZone: Self.utc)
        #expect(result.map(\.path) == ["2026-11-23 · Settimana del 23 nov/slides.pdf", "2026-11-23 · Settimana del 23 nov/lab4.zip"])
    }

    @Test func otherLayoutsAndExcludedFilesHaveNoMaterials() {
        let webeep = [Self.file("Lezioni/slides.pdf"), Self.file("Lab/heat.zip")]
        #expect(LectureMaterials.files(for: Self.recording("2026-11-24T10:00:00Z"), in: webeep, timeZone: Self.utc).isEmpty)
        let excluded = [Self.file("2026-11-23 · Settimana del 23 nov/old.pdf", state: .excluded)]
        #expect(LectureMaterials.files(for: Self.recording("2026-11-24T10:00:00Z"), in: excluded, timeZone: Self.utc).isEmpty)
    }

    // MARK: Name rule

    @Test(arguments: [
        ("NMPDE lab4", LectureMaterials.Key(kind: .lab, number: 4)),
        ("Lab 04 · Heat equation", .init(kind: .lab, number: 4)),
        ("lab-04-heat equation", .init(kind: .lab, number: 4)),
        ("Laboratory lecture 12", .init(kind: .lecture, number: 12)),
        ("Lezione 7 · Introduzione", .init(kind: .lecture, number: 7)),
        ("Esercitazione n. 3", .init(kind: .exercise, number: 3)),
        ("Exercise_09", .init(kind: .exercise, number: 9)),
    ])
    func readsKindAndNumber(name: String, key: LectureMaterials.Key) {
        #expect(LectureMaterials.key(of: name) == key)
    }

    @Test(arguments: ["Heat equation", "Lab", "Lecture notes", "Laboratory lectures", "Lab 4 · Lecture 2", "collab 4", "lab4x"])
    func namesWithoutOneClearKeyMatchNothing(name: String) {
        // «lab4x»: letters glued to the number are not a number.
        #expect(LectureMaterials.key(of: name) == nil)
    }

    private func names(_ title: String, _ paths: [String]) -> [String] {
        // Dated at 2020: no week folder in these fixtures, so only the name rule can answer.
        let lesson = Self.recording("2020-01-08T10:00:00Z", title: title)
        return LectureMaterials.files(for: lesson, in: paths.map { Self.file($0) }, timeZone: Self.utc).map(\.path)
    }

    @Test func aMatchingFolderShowsAllItsFiles() {
        let paths = ["Laboratory lectures/lab-04-heat equation/main.cpp", "Laboratory lectures/lab-04-heat equation/src/a.hpp",
                     "Laboratory lectures/lab-14-other/x.cpp", "Laboratory lectures/lab-03-pre/y.cpp", "Lecture notes/lecture-04.pdf"]
        #expect(names("NMPDE lab4", paths) == [paths[0], paths[1]], "lab 4 is not lab 14, nor lecture 4")
        #expect(names("Lezione 4", paths) == ["Lecture notes/lecture-04.pdf"], "lecture 4 is not lab 4")
    }

    @Test func nothingWhenTheTitleHasNoNumberOrTwoFoldersMatch() {
        let paths = ["Laboratory lectures/lab-04-heat/main.cpp", "my-labs/lab-04-heat/main.cpp"]
        #expect(names("NMPDE lab4", paths).isEmpty, "two separate folders: ambiguous")
        #expect(names("Heat equation", paths).isEmpty, "no number")
        #expect(names("NMPDE lab5", paths).isEmpty)
    }

    @Test func aFolderBeatsFilesAndNestedFoldersCountOnce() {
        let paths = ["lab-04/code/lab-04-solution/a.cpp", "lab-04/notes.pdf", "lab_04.pdf"]
        #expect(names("Lab 4", paths) == ["lab-04/code/lab-04-solution/a.cpp", "lab-04/notes.pdf"])
        #expect(names("Lab 4", ["lab_04.pdf", "lab 4 slides.pdf", "lab-14.pdf"]) == ["lab_04.pdf", "lab 4 slides.pdf"])
    }

    @Test func theWeekRuleStillComesFirst() {
        let paths = ["2026-11-23 · Settimana del 23 nov/slides.pdf", "lab-04/main.cpp"]
        let lesson = Self.recording("2026-11-24T10:00:00Z", title: "Lab 4")
        #expect(LectureMaterials.files(for: lesson, in: paths.map { Self.file($0) }, timeZone: Self.utc).map(\.path) == [paths[0]])
    }
}
