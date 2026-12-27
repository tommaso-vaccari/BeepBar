import Foundation
import Testing
@testable import BeepbarCore

/// Students look for their university by name in docs/universities.md. The page is written by hand,
/// so this keeps it in step with the catalogue.
@Suite struct UniversitiesDocTests {
    @Test func pageListsEveryUniversityInTheAppsOrder() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let page = try String(contentsOf: root.appendingPathComponent("docs/universities.md"), encoding: .utf8)
        // `isNewline` also splits a CRLF checkout on Windows.
        let rows = page.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("| ") }
        let names = rows.dropFirst().map { $0.dropFirst(2).prefix { $0 != "|" }.trimmingCharacters(in: .whitespaces) }
        #expect(Array(names) == MoodleUniversity.allCases.map(\.displayName))
    }
}
