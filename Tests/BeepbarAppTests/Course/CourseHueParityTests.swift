import BeepbarCore
@testable import BeepbarApp
import Foundation
import Testing

/// The Mac's colour store and the engine's give the same hues, and leave the same entry on disk, for the same
/// stored entry and the same courses (#1051).
struct CourseHueParityTests {
    struct Fixture: Sendable, CustomTestStringConvertible {
        enum Entry: Sendable {
            case absent
            case hues(chosen: [String: String], automatic: [String: String]?)
            case garbage, text, dictionary
        }
        let testDescription: String
        let courses: [Int64]
        let entry: Entry
        let shown: [Int64: String]
        /// The automatic colours stored afterwards; nil: the entry is left as it was, byte for byte.
        var recorded: [String: String]?

        init(_ name: String, _ courses: [Int64], _ entry: Entry, shown: [Int64: String], recorded: [String: String]? = nil) {
            (testDescription, self.courses, self.entry, self.shown, self.recorded) = (name, courses, entry, shown, recorded)
        }
    }

    static let fixtures: [Fixture] = [
        Fixture("the case of the #918 probe", [30, 20, 10, 20], .hues(chosen: ["10": "violet"], automatic: ["10": "orange", "20": "blue"]),
                shown: [10: "violet", 20: "blue", 30: "magenta"], recorded: ["10": "orange", "20": "blue", "30": "magenta"]),
        Fixture("first launch", [9, 5], .absent, shown: [5: "blue", 9: "violet"], recorded: ["5": "blue", "9": "violet"]),
        Fixture("more courses than hues", (1...11).reversed().map { $0 }, .absent,
                shown: [1: "blue", 2: "violet", 3: "magenta", 4: "raspberry", 5: "orange", 6: "mustard", 7: "olive", 8: "emerald", 9: "lagoon", 10: "sky", 11: "blue"],
                recorded: ["1": "blue", "2": "violet", "3": "magenta", "4": "raspberry", "5": "orange", "6": "mustard", "7": "olive", "8": "emerald", "9": "lagoon", "10": "sky", "11": "blue"]),
        Fixture("a course left", [20], .hues(chosen: [:], automatic: ["5": "blue", "20": "magenta"]), shown: [20: "magenta"]),
        Fixture("entry older than automatic colours", [7], .hues(chosen: ["7": "sky"], automatic: nil), shown: [7: "sky"]),
        Fixture("unknown automatic", [9, 5], .hues(chosen: [:], automatic: ["5": "turquoise-2030", "9": "violet"]), shown: [5: "blue", 9: "violet"]),
        Fixture("unknown automatic and a new course with a lower id", [1, 5], .hues(chosen: [:], automatic: ["5": "turquoise-2030"]),
                shown: [1: "violet", 5: "blue"], recorded: ["1": "violet", "5": "turquoise-2030"]),
        Fixture("unknown choice, nothing automatic", [1, 2], .hues(chosen: ["1": "turquoise-2030", "2": "sky"], automatic: [:]),
                shown: [1: "blue", 2: "sky"], recorded: ["1": "blue"]),
        Fixture("unknown choice over a known automatic", [1], .hues(chosen: ["1": "turquoise-2030"], automatic: ["1": "olive"]), shown: [1: "olive"]),
        Fixture("unknown choice and unknown automatic", [1], .hues(chosen: ["1": "turquoise-2030"], automatic: ["1": ""]), shown: [1: "blue"]),
        Fixture("unreadable data", [1, 2], .garbage, shown: [1: "blue", 2: "violet"]),
        Fixture("text in place of the entry", [1, 2], .text, shown: [1: "blue", 2: "violet"]),
        Fixture("a dictionary in place of the entry", [1, 2], .dictionary, shown: [1: "blue", 2: "violet"]),
    ]

    private static let scope = CourseColorScope(siteID: "polimi", accountID: 42)
    private static let other = CourseColorScope(siteID: "polimi", accountID: 4)

    private func withDefaults(_ fixture: Fixture, _ body: (UserDefaults) throws -> [Int64: Int]) throws {
        let name = "CourseHueParityTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let before: Any? = switch fixture.entry {
        case .absent: nil
        case .hues(let chosen, let automatic):
            try PropertyListSerialization.data(fromPropertyList: automatic.map { ["hueIDs": chosen, "automaticHueIDs": $0] } ?? ["hueIDs": chosen], format: .binary, options: 0)
        case .garbage: Data("not a plist".utf8)
        case .text: "wrong type"
        case .dictionary: ["hueIDs": ["1": "sky"]]
        }
        defaults.set(before, forKey: Self.scope.defaultsKey)
        // The same course ids under another account of the same site.
        let others = try PropertyListSerialization.data(fromPropertyList: ["hueIDs": ["1": "olive"], "automaticHueIDs": ["5": "turquoise-2030"]], format: .binary, options: 0)
        defaults.set(others, forKey: Self.other.defaultsKey)

        // Twice: what is shown again, or at the next launch, is the same.
        for _ in 0..<2 {
            let shown = try body(defaults)
            #expect(shown.mapValues { CoursePalette.hues[$0].id } == fixture.shown)
        }

        let after = defaults.object(forKey: Self.scope.defaultsKey)
        if let recorded = fixture.recorded {
            let stored = try PropertyListDecoder().decode([String: [String: String]].self, from: try #require(after as? Data))
            #expect(stored["automaticHueIDs"] == recorded)
            if case .hues(let chosen, _) = fixture.entry { #expect(stored["hueIDs"] == chosen) }
        } else {
            #expect((after as? NSObject) == (before as? NSObject))
        }
        #expect(defaults.data(forKey: Self.other.defaultsKey) == others)
    }

    @Test(arguments: fixtures) func macStore(_ fixture: Fixture) throws {
        try withDefaults(fixture) { CourseColorStore(defaults: $0).resolve(courseIDs: fixture.courses, in: Self.scope) }
    }

    @Test(arguments: fixtures) func engineStore(_ fixture: Fixture) throws {
        try withDefaults(fixture) {
            EngineCourseColorsProbe.resolve(fixture.courses, settings: UserDefaultsSettingsStore($0), siteID: Self.scope.siteID, accountID: Self.scope.accountID)
        }
    }

    /// The engine publishes a position and the Mac draws the hue at it, so every palette has the hues in the
    /// shared order. A palette in another order would recolour every course.
    @Test(arguments: AppPaletteID.builtIn) func everyPaletteHasTheSharedOrder(_ id: AppPaletteID) {
        #expect(AppPalette.builtIn(id).courseHues.map(\.id) == CourseHues.ids)
    }
}
