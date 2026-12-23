import BeepbarCore
import Foundation
import Testing

/// The study state is stored per account as a binary property list; moving the type between
/// modules must not change what earlier releases wrote.
@Suite struct RecordingsStudyStateTests {
    @Test func readsTheStoredShape() throws {
        let recording = RecmanRecording(
            id: "7", courseCode: "055001", academicYear: 2026, title: "MPI", recordedAt: Date(timeIntervalSince1970: 1_795_000_000),
            kind: "Lezione", duration: "60 min", size: nil, previewURL: try #require(URL(string: "https://example.invalid/7")))
        var row = try #require(PropertyListSerialization.propertyList(
            from: PropertyListEncoder().encode(recording), format: nil) as? [String: Any])
        row["id"] = "7"
        let stored: [String: Any] = [
            "bookmarks": [["recording": row, "courseName": "Parallel Computing", "unavailable": true]],
            "destination": ["course": ["_0": 42]],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: stored, format: .binary, options: 0)

        let state = try PropertyListDecoder().decode(RecordingsStudyState.self, from: data)

        #expect(state.destination == .course(42))
        #expect(state.bookmarks == [.init(recording: recording, courseName: "Parallel Computing", unavailable: true)])
        #expect(state.contains(recording))
    }
}
