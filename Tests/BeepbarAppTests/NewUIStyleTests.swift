import Foundation
import SwiftUI
import Testing
@testable import BeepbarApp

/// The decisions behind the new visual system (issue #336): course colours, their stored
/// preference, the progress words and a few token invariants. Italian default language.
struct NewUIStyleTests {
    // MARK: Palette assignment

    /// Courses get the ten colours in order, by ascending course ID, and wrap after the tenth.
    /// Fails if the order, the count or the wrap-around changes.
    @Test func assignmentFollowsPaletteOrderAndWraps() {
        let ids = (1...12).map { Int64($0) * 10 }
        let resolved = CoursePalette.resolve(courseIDs: ids)
        #expect(CoursePalette.hues.count == 10)
        #expect(ids.prefix(10).map { resolved[$0] } == Array(0..<10))
        #expect(resolved[110] == 0)
        #expect(resolved[120] == 1)
    }

    /// A course keeps its colour when the list order changes or a newer course is added: the
    /// rank comes from the sorted IDs, not from the list position. Fails if the assignment used
    /// the position in the given array.
    @Test func existingCoursesAreStable() {
        let before = CoursePalette.resolve(courseIDs: [5, 9, 20])
        #expect(CoursePalette.resolve(courseIDs: [20, 5, 9]) == before)
        let after = CoursePalette.resolve(courseIDs: [20, 100, 5, 9])
        for id: Int64 in [5, 9, 20] { #expect(after[id] == before[id]) }
        #expect(after[100] == 3)
    }

    /// A chosen colour applies to that course only and never moves the others. Fails if choosing
    /// shifted the automatic colours of the courses after it.
    @Test func chosenColourDoesNotMoveOthers() {
        let plain = CoursePalette.resolve(courseIDs: [1, 2, 3])
        let chosen = CoursePalette.resolve(courseIDs: [1, 2, 3], chosen: [2: 7])
        #expect(chosen[2] == 7 && chosen[1] == plain[1] && chosen[3] == plain[3])
        // An out-of-range stored index is ignored, not trusted.
        #expect(CoursePalette.resolve(courseIDs: [1, 2], chosen: [2: 99])[2] == 1)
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

    /// Upgrading from today (nothing stored) gives the automatic colours, creates no entry, and
    /// is the same on every launch. Fails if reading wrote something or changed the colours.
    @Test func nothingStoredFallsBackToAutomaticWithoutWriting() {
        let defaults = makeDefaults()
        let store = CourseColorStore(defaults: defaults)
        let ids: [Int64] = [3, 8, 15]
        let first = CoursePalette.resolve(courseIDs: ids, chosen: store.load(scope).chosen(for: ids))
        let second = CoursePalette.resolve(courseIDs: ids, chosen: CourseColorStore(defaults: defaults).load(scope).chosen(for: ids))
        #expect(first == second && first == CoursePalette.resolve(courseIDs: ids))
        #expect(defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix(CourseColorStore.keyPrefix) })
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
        #expect(CoursePalette.resolve(courseIDs: [1, 2], chosen: loaded.chosen(for: [1, 2])) == [1: 0, 2: 9])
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
}
