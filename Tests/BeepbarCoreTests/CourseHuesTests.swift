import BeepbarCore
import Testing

/// The rule both apps use to colour courses, and what it may change of the stored entry (#1051).
struct CourseHuesTests {
    private let known = CourseColorPreferences(hueIDs: ["10": "violet"], automaticHueIDs: ["10": "orange", "20": "blue"])

    /// The hue id each course shows.
    private func shown(_ preferences: CourseColorPreferences, _ ids: [Int64], palette: [String] = CourseHues.ids) -> [Int64: String] {
        preferences.assignment(for: ids, palette: palette).indices.mapValues { palette[$0] }
    }

    @Test func choiceThenRecordedThenTheNextFreeHue() {
        let assignment = known.assignment(for: [30, 20, 10, 20])
        #expect(assignment.indices == [10: 1, 20: 0, 30: 2] && assignment.added == [30: 2])
    }

    @Test func theOrderOfTheListDoesNotMatter() {
        for ids in [[30, 20, 10], [10, 30, 20], [20, 10, 30, 10]] as [[Int64]] {
            #expect(known.assignment(for: ids) == known.assignment(for: [10, 20, 30]))
        }
    }

    /// Stored by id: a version that reorders the hues, or adds one, leaves the recorded courses as they are.
    @Test func aReorderedOrLongerPaletteKeepsTheStoredHues() {
        let reordered = Array(CourseHues.ids.reversed())
        #expect(shown(known, [10, 20], palette: reordered) == [10: "violet", 20: "blue"])
        #expect(shown(known, [10, 20, 30], palette: reordered)[30] == "sky")
        let longer = ["turquoise-2030"] + CourseHues.ids
        #expect(shown(known, [10, 20], palette: longer) == [10: "violet", 20: "blue"])
        // The version that knows the hue shows it again.
        let unknown = CourseColorPreferences(hueIDs: ["10": "turquoise-2030"], automaticHueIDs: ["20": "turquoise-2030"])
        #expect(shown(unknown, [10, 20], palette: longer) == [10: "turquoise-2030", 20: "turquoise-2030"])
    }

    @Test func anUnknownRecordedHueIsShownAsAnotherAndNeverReplaced() {
        var preferences = CourseColorPreferences(automaticHueIDs: ["5": "turquoise-2030", "9": "violet"])
        #expect(preferences.assignment(for: [5, 9]) == CourseHues.resolve(courseIDs: [5, 9], chosen: [5: 0, 9: 1]))
        // A new course, here with a lower id, does not recolour it.
        preferences.recordAutomatic(for: [1, 5, 9])
        #expect(preferences.automaticHueIDs == ["1": "magenta", "5": "turquoise-2030", "9": "violet"])
        #expect(shown(preferences, [1, 5, 9]) == [1: "magenta", 5: "blue", 9: "violet"])
        // The student's choice for it, and the way back.
        preferences.choose(7, for: 5)
        #expect(shown(preferences, [1, 5, 9])[5] == "emerald")
        preferences.reset(courseID: 5)
        #expect(preferences.automaticHueIDs["5"] == "turquoise-2030" && preferences.hueIDs.isEmpty)
    }

    @Test func anUnknownChoiceFallsBackToTheAutomaticHueAndIsKept() {
        var preferences = CourseColorPreferences(hueIDs: ["5": "turquoise-2030", "9": "turquoise-2030"], automaticHueIDs: ["5": "olive"])
        #expect(preferences.chosen(for: [5, 9]).isEmpty)
        #expect(shown(preferences, [5, 9]) == [5: "olive", 9: "blue"])
        preferences.recordAutomatic(for: [5, 9])
        preferences.choose(3, for: 20)
        preferences.reset(courseID: 20)
        #expect(preferences == CourseColorPreferences(hueIDs: ["5": "turquoise-2030", "9": "turquoise-2030"], automaticHueIDs: ["5": "olive", "9": "blue"]))
    }

    @Test func anIndexOutsideThePaletteIsIgnored() {
        var preferences = known
        for index in [-1, CourseHues.ids.count, .max] { preferences.choose(index, for: 10) }
        #expect(preferences == known)
        #expect(CourseHues.resolve(courseIDs: [1, 2], chosen: [1: 10, 2: -1]).added == [1: 0, 2: 1])
        #expect(CourseHues.resolve(courseIDs: [1, 2], automatic: [1: 10]) == CourseHues.resolve(courseIDs: [1, 2], chosen: [1: 0]))
    }
}
