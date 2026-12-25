import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// The tree, the destination list and the path helpers derive once per distinct input.
/// Pure model tests: no window, no wait, no global language change.
@Suite struct CourseMaterialsDerivationTests {
    private func file(_ id: String, _ path: String, _ seconds: Double = 0, _ bytes: Int64 = 10,
                      _ state: CourseMaterialsFile.State = .synced) -> CourseMaterialsFile {
        CourseMaterialsFile(id: id, path: path, modified: Date(timeIntervalSince1970: seconds), bytes: bytes, state: state)
    }
    private var files: [CourseMaterialsFile] {
        [file("a", "Slide/A.pdf"), file("b", "Slide/Sub/B.pdf"), file("c", "Notes/C.md"), file("d", "Root.pdf"),
         file("x", "Gone/X.pdf", 0, 10, .excluded)]
    }

    @Test func rowsAndListingDeriveOncePerInput() {
        let list = files
        let model = CourseMaterialsModel(files: list)
        for _ in 0..<5 { _ = model.rows; _ = model.destinations(for: list[0]); _ = model.excluded }
        #expect(model.derivationCounts.rows == 1)
        #expect(model.derivationCounts.listing == 1)
        // Copies share the derivations.
        let copy = model
        _ = copy.rows
        #expect(model.derivationCounts.rows == 1)
    }

    @Test func changedInputsDeriveAgainOnANewModel() {
        let list = files
        let first = CourseMaterialsModel(files: list)
        _ = first.rows
        // The view builds a new model when files, sort, filter or collapsed folders change: it
        // starts with its own counters and never sees the previous model's destinations.
        let changed = CourseMaterialsModel(files: list + [file("n", "New/N.pdf")])
        #expect(changed.destinations(for: list[3]).contains("New"))
        #expect(!first.destinations(for: list[3]).contains("New"))
        #expect(changed.derivationCounts.listing == 1)
    }

    @Test func destinationsExcludeOwnFolderAndExcludedFiles() {
        let list = files
        let model = CourseMaterialsModel(files: list)
        #expect(model.destinations(for: list[0]) == ["", "Slide/Sub", "Notes"])
        #expect(model.destinations(for: list[3]) == ["Slide", "Slide/Sub", "Notes"])
        #expect(!model.destinationFolders.contains("Gone"))
    }
}
