import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// A lesson's materials are the files of its week's folder (`LectureMaterials`).
struct LectureMaterialsTests {
    private static let utc = TimeZone(identifier: "UTC")!

    private static func recording(_ date: String) -> RecmanRecording {
        let formatter = ISO8601DateFormatter()
        return RecmanRecording(id: "r", courseCode: "1", academicYear: 2026, title: "Lab 4",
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
        let webeep = [Self.file("Lezioni/slides.pdf"), Self.file("Lab/lab4.zip")]
        #expect(LectureMaterials.files(for: Self.recording("2026-11-24T10:00:00Z"), in: webeep, timeZone: Self.utc).isEmpty)
        let excluded = [Self.file("2026-11-23 · Settimana del 23 nov/old.pdf", state: .excluded)]
        #expect(LectureMaterials.files(for: Self.recording("2026-11-24T10:00:00Z"), in: excluded, timeZone: Self.utc).isEmpty)
    }
}
