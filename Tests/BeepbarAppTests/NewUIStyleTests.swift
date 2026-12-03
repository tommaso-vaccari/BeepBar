import Foundation
import SwiftUI
import Testing
@testable import BeepbarApp

/// The decisions behind the new visual system (issue #336): course colours, their stored
/// preference, the progress words and a few token invariants. Italian default language.
struct NewUIStyleTests {
    // MARK: Palette assignment

    /// With nothing stored, courses are allocated in ascending ID order through the ten colours
    /// and wrap after the tenth. Fails if the order, the count or the wrap-around changes.
    @Test func assignmentFollowsPaletteOrderAndWraps() {
        let ids = (1...12).map { Int64($0) * 10 }
        let resolved = CoursePalette.resolve(courseIDs: ids).indices
        #expect(CoursePalette.hues.count == 10)
        #expect(ids.prefix(10).map { resolved[$0] } == Array(0..<10))
        #expect(resolved[110] == 0)
        #expect(resolved[120] == 1)
        // The input order does not matter for a first allocation.
        #expect(CoursePalette.resolve(courseIDs: ids.reversed()).indices == resolved)
    }

    /// A course keeps its recorded colour when another course is removed, when the list is
    /// filtered, and when a course with a lower ID appears (review of #336, P1-1). Fails if colours
    /// were recomputed from the ranks of the current set.
    @Test func recordedColoursSurviveRemovalFilteringAndLowerIDs() {
        let first = CoursePalette.resolve(courseIDs: [5, 9, 20])
        #expect(first.indices == [5: 0, 9: 1, 20: 2])
        let recorded = first.indices
        // Removing 9 does not recolour 20.
        #expect(CoursePalette.resolve(courseIDs: [5, 20], automatic: recorded).indices == [5: 0, 20: 2])
        // A filtered list (a subset) gives the same colours.
        #expect(CoursePalette.resolve(courseIDs: [20], automatic: recorded).indices == [20: 2])
        // A new, lower ID takes the next free colour and moves nobody.
        let inserted = CoursePalette.resolve(courseIDs: [1, 5, 9, 20], automatic: recorded)
        #expect(inserted.indices == [1: 3, 5: 0, 9: 1, 20: 2])
        #expect(inserted.added == [1: 3])
    }

    /// A removed course frees its colour for the next new course; once all ten are used the
    /// least-used colour, lowest index first, is given (the wrap-around). Fails if a freed colour
    /// stayed reserved or the wrap picked a busy colour.
    @Test func newCoursesTakeTheNextFreeColourThenWrap() {
        let ids = (1...10).map { Int64($0) }
        let full = CoursePalette.resolve(courseIDs: ids).indices
        // All ten used: the eleventh wraps to the first colour.
        #expect(CoursePalette.resolve(courseIDs: ids + [11], automatic: full).indices[11] == 0)
        // Course 4 (colour 3) is gone: the new course reuses its freed colour.
        let without4 = ids.filter { $0 != 4 }
        #expect(CoursePalette.resolve(courseIDs: without4 + [11], automatic: full).indices[11] == 3)
    }

    /// A chosen colour applies to that course only and never moves the others. Fails if choosing
    /// shifted the colours of other courses.
    @Test func chosenColourDoesNotMoveOthers() {
        let plain = CoursePalette.resolve(courseIDs: [1, 2, 3]).indices
        let chosen = CoursePalette.resolve(courseIDs: [1, 2, 3], chosen: [2: 7], automatic: plain).indices
        #expect(chosen[2] == 7 && chosen[1] == plain[1] && chosen[3] == plain[3])
        // An out-of-range stored index is ignored, not trusted.
        #expect(CoursePalette.resolve(courseIDs: [1, 2], chosen: [2: 99]).indices[2] == 1)
    }

    /// Light mode uses variant A and dark mode variant B (spec section 2). Fails if they swap.
    @Test func lightUsesAAndDarkUsesB() {
        let blue = CoursePalette.hues[0]
        #expect(blue.solid(for: .light) == RGBA(hex: 0x426DD7))
        #expect(blue.solid(for: .dark) == RGBA(hex: 0x95B6FE))
        #expect(CoursePalette.hues.allSatisfy { $0.light != $0.dark })
        #expect(Set(CoursePalette.hues.map(\.id)).count == 10)
    }

    // MARK: Stored preference

    private func makeDefaults() -> UserDefaults {
        let name = "NewUIStyleTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private let scope = CourseColorScope(siteID: "polimi", accountID: 42)

    /// A choice survives a new store on the same defaults. Fails if nothing is persisted.
    @Test func preferenceRoundTrips() {
        let defaults = makeDefaults()
        #expect(CourseColorStore(defaults: defaults).choose(paletteIndex: 6, for: 7, in: scope))
        let loaded = CourseColorStore(defaults: defaults).load(scope)
        #expect(loaded.chosenIndex(for: 7) == 6)
        CourseColorStore(defaults: defaults).reset(courseID: 7, in: scope)
        #expect(CourseColorStore(defaults: defaults).load(scope).chosenIndex(for: 7) == nil)
    }

    /// Another account or site never sees a choice. Fails if the key ignored either part.
    @Test func preferenceIsScopedToAccountAndSite() {
        let store = CourseColorStore(defaults: makeDefaults())
        store.choose(paletteIndex: 3, for: 7, in: scope)
        #expect(store.load(CourseColorScope(siteID: "polimi", accountID: 43)).chosenIndex(for: 7) == nil)
        #expect(store.load(CourseColorScope(siteID: "other", accountID: 42)).chosenIndex(for: 7) == nil)
    }

    /// Upgrading from today (nothing stored) gives deterministic colours, and a read with nothing
    /// new writes nothing. Fails if a second read wrote again or the colours changed between launches.
    @Test func nothingStoredIsDeterministicAndOnlyNewCoursesWrite() {
        let defaults = makeDefaults()
        let store = CourseColorStore(defaults: defaults)
        let ids: [Int64] = [3, 8, 15]
        #expect(defaults.data(forKey: scope.defaultsKey) == nil)
        let first = store.resolve(courseIDs: ids, in: scope)
        #expect(first == CoursePalette.resolve(courseIDs: ids).indices)
        let written = defaults.data(forKey: scope.defaultsKey)
        #expect(written != nil)
        // Same colours on the next launch, and no write: the bytes are untouched.
        #expect(CourseColorStore(defaults: defaults).resolve(courseIDs: ids, in: scope) == first)
        #expect(defaults.data(forKey: scope.defaultsKey) == written)
    }

    /// Recorded colours persist across store instances and survive a course leaving and a lower
    /// one arriving (the P1-1 scenario end to end). Fails if the automatic colour was not stored.
    @Test func recordedColoursPersistAcrossLaunches() {
        let defaults = makeDefaults()
        _ = CourseColorStore(defaults: defaults).resolve(courseIDs: [5, 9, 20], in: scope)
        let later = CourseColorStore(defaults: defaults).resolve(courseIDs: [1, 5, 20], in: scope)
        #expect(later[20] == 2 && later[5] == 0)
        #expect(later[1] == 1, "course 9 left, so its colour is the next free one")
    }

    /// An entry written before automatic colours existed (only choices) still decodes. Fails if
    /// the new field made old entries unreadable.
    @Test func entryWithoutAutomaticColoursStillDecodes() throws {
        struct Old: Codable { var hueIDs: [String: String] }
        let defaults = makeDefaults()
        defaults.set(try PropertyListEncoder().encode(Old(hueIDs: ["7": "sky"])), forKey: scope.defaultsKey)
        let loaded = CourseColorStore(defaults: defaults).load(scope)
        #expect(loaded.chosenIndex(for: 7) == 9)
        #expect(loaded.automaticHueIDs.isEmpty)
    }

    /// A hue written by a future version is ignored for that course only, other choices still
    /// apply, and saving another choice keeps the unknown one. Fails on a crash, a reset of the
    /// others, or the unknown value being erased.
    @Test func unknownFutureHueIsIgnoredAndPreserved() throws {
        let defaults = makeDefaults()
        let future = CourseColorPreferences(hueIDs: ["1": "turquoise-2030", "2": "sky"])
        defaults.set(try PropertyListEncoder().encode(future), forKey: scope.defaultsKey)
        let store = CourseColorStore(defaults: defaults)
        let loaded = store.load(scope)
        #expect(loaded.chosenIndex(for: 1) == nil)
        #expect(loaded.chosenIndex(for: 2) == 9)
        #expect(CoursePalette.resolve(courseIDs: [1, 2], chosen: loaded.chosen(for: [1, 2])).indices == [1: 0, 2: 9])
        store.choose(paletteIndex: 0, for: 3, in: scope)
        #expect(store.load(scope).hueIDs["1"] == "turquoise-2030")
    }

    /// An entry of an unreadable shape reads as empty and is not overwritten. Fails if a choice
    /// replaced the original data.
    @Test func unreadableEntryIsKept() {
        let defaults = makeDefaults()
        let garbage = Data("not a plist".utf8)
        defaults.set(garbage, forKey: scope.defaultsKey)
        let store = CourseColorStore(defaults: defaults)
        #expect(store.load(scope) == CourseColorPreferences())
        #expect(!store.choose(paletteIndex: 1, for: 1, in: scope))
        #expect(defaults.data(forKey: scope.defaultsKey) == garbage)
    }

    /// After an account change the previous account's entry is dropped, the new one and other
    /// sites stay. Fails if forgetting removed too much or too little.
    @Test func accountChangeForgetsOtherAccounts() {
        let store = CourseColorStore(defaults: makeDefaults())
        let other = CourseColorScope(siteID: "polimi", accountID: 1)
        let otherSite = CourseColorScope(siteID: "unibo", accountID: 1)
        store.choose(paletteIndex: 2, for: 5, in: other)
        store.choose(paletteIndex: 2, for: 5, in: scope)
        store.choose(paletteIndex: 2, for: 5, in: otherSite)
        store.forget(notOwnedBy: 42, on: "polimi")
        #expect(store.load(other).chosenIndex(for: 5) == nil)
        #expect(store.load(scope).chosenIndex(for: 5) == 2)
        #expect(store.load(otherSite).chosenIndex(for: 5) == 2)
    }

    // MARK: Progress status

    /// The words change exactly at 20/21 and 50/51 percent left, with exact fractions on the
    /// boundary. Fails if a threshold moves or rounding creeps in.
    @Test func statusThresholds() {
        #expect(ProgressStatus.status(toWatch: 20, total: 100) == .almostCaughtUp)
        #expect(ProgressStatus.status(toWatch: 21, total: 100) == .aBitBehind)
        #expect(ProgressStatus.status(toWatch: 50, total: 100) == .aBitBehind)
        #expect(ProgressStatus.status(toWatch: 51, total: 100) == .behind)
        #expect(ProgressStatus.status(toWatch: 1, total: 5) == .almostCaughtUp)
        #expect(ProgressStatus.status(toWatch: 1, total: 2) == .aBitBehind)
        #expect(ProgressStatus.status(toWatch: 2, total: 3) == .behind)
        #expect(ProgressStatus.status(toWatch: 0, total: 10) == .caughtUp)
        #expect(ProgressStatus.status(toWatch: 10, total: 10) == .behind)
    }

    /// No lessons is not "behind", and a stale count out of range is clamped, never a crash.
    @Test func statusEdgeCases() {
        #expect(ProgressStatus.status(toWatch: 0, total: 0) == .caughtUp)
        #expect(ProgressStatus.status(toWatch: 3, total: 0) == .caughtUp)
        #expect(ProgressStatus.status(toWatch: 99, total: 10) == .behind)
        #expect(ProgressStatus.status(toWatch: -4, total: 10) == .caughtUp)
    }

    /// The prototype's sample courses land on the words the mockup shows (NAML 10/24 left, AMSC
    /// 4/20, NMPDE 9/16). Italian words copied from the prototype.
    @Test func prototypeSamplesAndWords() {
        #expect(ProgressStatus.status(toWatch: 10, total: 24) == .aBitBehind)
        #expect(ProgressStatus.status(toWatch: 4, total: 20) == .almostCaughtUp)
        #expect(ProgressStatus.status(toWatch: 9, total: 16) == .behind)
        #expect(ProgressStatus.almostCaughtUp.word == "Quasi in pari")
        #expect(ProgressStatus.aBitBehind.word == "Un po' indietro")
        #expect(ProgressStatus.behind.word == "Indietro")
    }

    /// A started lesson shows at least a sliver, a new one is flagged, and the pie counts partial
    /// lessons in part.
    @Test func lessonProgressBars() {
        #expect(LessonProgress(watched: 0).barFill == 0)
        #expect(LessonProgress(watched: 0.05).barFill == 0.14)
        #expect(LessonProgress(watched: 0.62).isStarted)
        let lessons = [LessonProgress(watched: 1), LessonProgress(watched: 0.5), LessonProgress(watched: 0), LessonProgress(watched: 0)]
        #expect(lessons.watchedFraction == 0.375)
        #expect(lessons.toWatch == 3)
    }

    // MARK: Tokens

    /// Light and dark differ where the spec says they do, and a few exact values match app.css.
    /// Fails if a token lost its dark variant or a value drifted from the stylesheet.
    @Test func tokensMatchTheSpec() {
        typealias T = BeepbarStyle.Tokens
        for token in [T.label, T.secondary, T.accent, T.onAccent, T.new, T.ok, T.warn, T.bad, T.surface2, T.window, T.fill] {
            #expect(token.light != token.dark)
        }
        #expect(T.accent.light == RGBA(hex: 0x1d1d1f) && T.accent.dark == RGBA(hex: 0xf2f2f7))
        #expect(T.new.light == RGBA(hex: 0x0a7aff) && T.new.dark == RGBA(hex: 0x3b9bff))
        #expect(T.label.light == .black(0.88) && T.label.dark == .white(0.93))
        #expect(T.selectionStrong.light.alpha == 0.11 && T.selectionStrong.dark.alpha == 0.15)
        #expect(BeepbarStyle.TypeSize.scale == [10, 10.5, 11, 12, 13, 15, 17, 22, 26])
        #expect(BeepbarStyle.space(3) == 12)
    }

    // MARK: Row actions, tile styling, gallery sample

    /// The row's actions show on hover, selection and keyboard focus within the row (`.row:focus-within`),
    /// and stay hidden otherwise (review of #336, P1-2). Fails if focus no longer reveals them.
    @Test func rowActionsShowOnHoverSelectionAndFocus() {
        #expect(!LessonRow.actionsVisible(hovering: false, selected: false, focusWithin: false))
        #expect(LessonRow.actionsVisible(hovering: true, selected: false, focusWithin: false))
        #expect(LessonRow.actionsVisible(hovering: false, selected: true, focusWithin: false))
        #expect(LessonRow.actionsVisible(hovering: false, selected: false, focusWithin: true))
    }

    /// The grid card and the list row have their own radius and icon, as in app.css (`.pcard`: 16 pt,
    /// 34 pt icon with a 9 pt radius; `.cc`: 14 pt, 40 pt, 10 pt) (review of #336, P1-3).
    @Test func gridAndListTilesHaveTheirOwnMetrics() {
        let list = CourseTile.metrics(for: .list), grid = CourseTile.metrics(for: .grid)
        #expect(list.radius == 14 && list.icon == 40 && list.iconRadius == 10)
        #expect(grid.radius == 16 && grid.icon == 34 && grid.iconRadius == 9)
    }

    /// The gallery shows the prototype's states: lesson 5 of AMSC and NMPDE was skipped, so AMSC has
    /// 5 of 20 left («Un po' indietro») and NMPDE 10 of 16 (review of #336, P1-4).
    @Test func gallerySamplesKeepSkippedLessons() {
        let courses = Dictionary(uniqueKeysWithValues: StyleGallerySamples.courses.map { ($0.abbreviation, $0) })
        #expect(courses["AMSC"]?.lessons.toWatch == 5)
        #expect(courses["AMSC"]?.lessons.status == .aBitBehind)
        #expect(courses["NMPDE"]?.lessons.toWatch == 10)
        #expect(courses["NAML"]?.lessons.toWatch == 10)
        #expect(courses["PC"]?.lessons.status == .almostCaughtUp)
        #expect(courses["QP"]?.lessons.status == .caughtUp)
    }
}
