import Testing
import BeepbarCore
@testable import BeepbarApp

/// The searchable university list of onboarding and Settings (#1066).
struct UniversitySearchTests {
    private func results(_ query: String) -> [String] {
        var search = UniversitySearch()
        search.query = query
        return search.results.map(\.id)
    }

    /// Polimi has no place of its own, and no university is lost or repeated by the new order.
    @Test func allUniversitiesAreAlphabetical() {
        let list = UniversitySearch.universities
        #expect(Set(list) == Set(MoodleUniversity.allCases) && list.count == MoodleUniversity.allCases.count)
        #expect(list.first != .polimi)
        for (a, b) in zip(list, list.dropFirst()) {
            #expect(a.displayName.localizedStandardCompare(b.displayName) != .orderedDescending)
        }
        #expect(UniversitySearch().results == list)
    }

    @Test func searchIgnoresCaseAccentsAndWordOrder() {
        #expect(results("politecnico MILANO").contains("polimi"))
        #expect(results("milano politecnico").contains("polimi"))
        #expect(results("università padova") == results("UNIVERSITA padova"))
        #expect(results("universita padova").contains("unipd"))
        #expect(results("unipd") == ["unipd"])
        // Words match from their start: «ilano» is the middle of one.
        #expect(results("ilano").isEmpty)
        // Spaces and punctuation alone are not a search.
        #expect(results(" ' ").count == MoodleUniversity.allCases.count)
    }

    /// Every university is found by typing its own name, whatever apostrophes or brackets it has.
    @Test func everyUniversityIsFoundByItsName() {
        for university in MoodleUniversity.allCases {
            #expect(results(university.displayName).contains(university.id))
        }
    }

    /// Arrows only move the cursor: it starts beside the selection and stops at the ends.
    @Test func arrowsMoveTheCursorWithinTheResults() throws {
        let list = UniversitySearch.universities
        let start = try #require(list.firstIndex(of: .polimi))
        var search = UniversitySearch()
        search.move(1, selection: .polimi)
        #expect(search.cursor == list[start + 1])
        search.move(-1, selection: .polimi)
        #expect(search.cursor == .polimi)
        search.move(-1000, selection: .polimi)
        #expect(search.cursor == list.first)
        search.move(1000, selection: .polimi)
        #expect(search.cursor == list.last)
        // A new search drops a cursor that may not be listed any more; the selection is not listed either.
        search.query = "unipd"
        #expect(search.cursor == nil)
        search.move(1, selection: .polimi)
        #expect(search.cursor == .unipd)
        search.query = "zzz"
        search.move(1, selection: .polimi)
        #expect(search.cursor == nil)
    }

    /// Return is Continue at rest, and a choice as soon as the list is in use.
    @Test func returnChoosesOnlyWhileTheListIsInUse() {
        var search = UniversitySearch()
        #expect(!search.ownsReturn && search.returnChoice == nil)
        search.query = "unipd"
        #expect(search.ownsReturn && search.returnChoice == .unipd)
        search.query = "zzz"
        #expect(search.ownsReturn && search.returnChoice == nil)
        search.query = ""
        search.move(1, selection: .polimi)
        #expect(search.ownsReturn && search.returnChoice == search.cursor)
    }
}
