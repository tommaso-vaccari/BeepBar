import Foundation
import Testing
@testable import BeepbarApp

/// The first-launch Tour's pure rules: when it starts, how the steps follow each other, the keys.
struct TourTests {
    @Test func startsOnlyPastOnboardingWhenTheFlagIsAbsent() {
        typealias F = TourFlag
        // A fresh install in the middle of onboarding or sign-in: no.
        #expect(!F.shouldAutoStart(seen: false, needsOnboarding: true, isPreview: false, isActive: false))
        // A user updating from an older version (flag absent, onboarding long done), or a new user who has just finished it: yes.
        #expect(F.shouldAutoStart(seen: false, needsOnboarding: false, isPreview: false, isActive: false))
        // Seen, running, or the isolated preview: no.
        #expect(!F.shouldAutoStart(seen: true, needsOnboarding: false, isPreview: false, isActive: false))
        #expect(!F.shouldAutoStart(seen: false, needsOnboarding: false, isPreview: false, isActive: true))
        #expect(!F.shouldAutoStart(seen: false, needsOnboarding: false, isPreview: true, isActive: false))
    }

    @Test func theFlagIsPersistedUnderItsKey() {
        let suite = "tour-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(TourFlag.key == "io.github.tvaccari.beepbar.tourSeen.v1")
        #expect(!TourFlag.hasSeen(defaults))
        TourFlag.markSeen(defaults)
        #expect(TourFlag.hasSeen(defaults) && defaults.bool(forKey: TourFlag.key))
    }

    /// The shell hosted by tests and the harness must never start the Tour by itself: only the
    /// real launch turns this on. Mutation: default it to true and the UI suites hosting the
    /// shell find the overlay over their elements.
    @MainActor @Test func autoStartIsOffUnlessTheAppLaunchTurnsItOn() {
        #expect(!TourController.autoStartAllowed)
    }

    @Test func stepsRunZeroToEightAndEndAfterTheFinale() {
        #expect(TourSteps.all.count == 9 && TourSteps.all.map(\.index) == Array(0...8))
        #expect(TourSequence.next(after: 0) == 1 && TourSequence.next(after: 7) == 8 && TourSequence.next(after: 8) == nil)
        #expect(TourSequence.previous(before: 0) == nil && TourSequence.previous(before: 1) == 0 && TourSequence.previous(before: 8) == 7)
        #expect(!TourSequence.canGoBack(from: 1) && TourSequence.canGoBack(from: 2))
        #expect(TourSequence.clamp(-3) == 0 && TourSequence.clamp(12) == 8)
    }

    @Test func dotsTrackTheNumberedSteps() {
        #expect(TourSequence.dots(at: 3) == [.past, .past, .current, .upcoming, .upcoming, .upcoming, .upcoming])
        #expect(TourSequence.dots(at: 0).allSatisfy { $0 == .upcoming })
    }

    @Test func keysMapToArrowsAndEscape() {
        #expect(TourKey.action(keyCode: 123) == .previous && TourKey.action(keyCode: 124) == .next && TourKey.action(keyCode: 53) == .close)
        #expect(TourKey.action(keyCode: 0) == nil)
    }

    @Test func finalFrameShowsEverythingAndScriptsApplyInOrder() {
        let final = TourState.initial(step: 6, final: true)
        #expect(final.isStatic && final.notification && final.tag == 99 && final.cursor == TourSteps.step(6).cursorEnd)
        var live = TourState.initial(step: 1, final: false)
        #expect(live.cursor == nil && live.phase == 0 && !live.notification)
        for event in TourSteps.step(1).script { live = live.applying(event) }
        #expect(live.phase == 1 && live.tag == 4 && live.ripple == 2)
    }

    @Test func layoutMapsDesktopCoordinatesIntoTheWindow() {
        let design = TourLayout.designSize
        #expect(TourLayout.point(CGPoint(x: 80, y: 50), anchor: .leading, in: design) == .zero)
        let wide = CGSize(width: 1480, height: 820)
        #expect(TourLayout.point(CGPoint(x: 80, y: 50), anchor: .trailing, in: wide).x == 200)
        #expect(TourLayout.point(CGPoint(x: 80, y: 50), anchor: .center, in: wide).x == 100)
        let grown = TourLayout.rect(CGRect(x: 330, y: 60, width: 1020, height: 320), anchor: .center, stretch: .width, in: wide)
        #expect(grown.minX == 250 && grown.width == 1220)
    }
}
