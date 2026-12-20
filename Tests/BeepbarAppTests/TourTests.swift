import Foundation
import CoreGraphics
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

    @Test(arguments: [CGSize(width: 960, height: 600), CGSize(width: 1280, height: 820)])
    func finaleAndAppearanceFitMeasuredCallouts(size: CGSize) {
        let bounds = CGRect(origin: .zero, size: size)
        let menu = TourLayout.finaleMenu(in: size)
        let finale = TourLayout.cardFrame(for: TourSteps.step(8), measuredSize: CGSize(width: 440, height: 360), in: size)
        #expect(bounds.contains(menu))
        #expect(bounds.contains(finale))
        #expect(!menu.intersects(finale))
        let settings = TourLayout.settingsFrame(in: size)
        let card = TourLayout.cardFrame(for: TourSteps.step(7), measuredSize: CGSize(width: 340, height: 230), in: size)
        #expect(bounds.contains(settings))
        #expect(bounds.contains(card))
        #expect(!settings.intersects(card))
    }

    @Test(arguments: [CGRect(x: -200, y: 440, width: 380, height: 600), CGRect(x: 648, y: 12, width: 380, height: 500)])
    func menuGuideFitsBesideExternalPanel(spot: CGRect) {
        let size = CGSize(width: 960, height: 600)
        let frame = TourLayout.cardFrame(for: TourSteps.step(1), measuredSize: CGSize(width: 340, height: 190), in: size, externalSpot: spot)
        #expect(CGRect(origin: .zero, size: size).contains(frame))
        #expect(!spot.intersects(frame))
        #expect(frame.minY >= 186)
        let example = TourLayout.exampleFrame(in: size)
        let lecture = TourLayout.cardFrame(for: TourSteps.step(5), measuredSize: CGSize(width: 340, height: 220), in: size, example: example)
        #expect(!example.intersects(lecture))
        #expect(CGRect(origin: .zero, size: size).contains(lecture))
    }

    @MainActor private final class Driver: TourSceneDriving {
        var scenes: [TourScene] = []
        var finished = false
        let spot = CGRect(x: 650, y: -8, width: 300, height: 400)
        func show(_ scene: TourScene) { scenes.append(scene) }
        func perform(_ action: TourAction) {}
        func externalSpot(for scene: TourScene) -> CGRect? { scene == .menuPanel ? spot : nil }
        func finish() { finished = true }
        var frames: [TourTarget: CGRect] = [:]
        func targetFrames() -> [TourTarget: CGRect] { frames }
    }

    @MainActor @Test func menuSceneOpensAfterLateAttachAndDriverSurvivesNavigation() {
        let suite = "tour-driver-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let tour = TourController(defaults: defaults, reduceMotion: { true })
        tour.showForPreview(step: 1)
        weak var retained: Driver?
        do {
            let driver = Driver()
            retained = driver
            tour.attach(driver)
        }
        #expect(retained?.scenes == [.menuPanel])
        #expect(tour.measuredSpot == retained?.spot)
        tour.next()
        #expect(retained?.scenes == [.menuPanel, .home])
        tour.go(8)
        #expect(retained?.scenes.last == .helpMenu)
        #expect(tour.state?.step == 8)
        tour.next()
        #expect(retained?.finished == true)
        #expect(tour.state == nil)
        tour.detach()
        #expect(retained == nil)
    }

    @Test func realElementsReplaceTheDesignGeometry() {
        let step = TourSteps.step(3)
        let phase = step.phases[0]
        let pane = CGRect(x: 256, y: 204, width: 498, height: 600)
        #expect(TourLayout.hole(for: phase, target: pane) == pane)
        #expect(TourLayout.hole(for: phase, target: nil) == nil)
        let page = TourSteps.step(6).phases[0]
        let hole = TourLayout.hole(for: page, target: CGRect(x: 248, y: 60, width: 1032, height: 760))
        #expect(hole?.minY == 10 && hole?.height == 320)
        let target = CGRect(x: 100, y: 200, width: 24, height: 24)
        let size = CGSize(width: 1100, height: 700)
        #expect(TourLayout.cursorPoint(design: .zero, target: target, offset: CGPoint(x: 4, y: -2), anchor: .leading, in: size) == CGPoint(x: 116, y: 210))
        #expect(TourLayout.cursorPoint(design: CGPoint(x: 80, y: 50), target: nil, offset: .zero, anchor: .leading, in: size) == .zero)
        let example = CGRect(x: 300, y: 100, width: 400, height: 300)
        #expect(TourLayout.cursorPoint(design: CGPoint(x: 110, y: 70), target: nil, offset: .zero, anchor: .leading, in: size, example: (example, CGPoint(x: 100, y: 60))) == CGPoint(x: 310, y: 110))
    }

    @Test func everyStepPointsAtARegisteredTargetOrFallsBackToItsDesignGeometry() {
        for index in 1...6 {
            let step = TourSteps.step(index)
            for tag in step.tags where tag.target != nil {
                let origin = TourLayout.tagOrigin(tag, phase: step.phases[0], hole: CGRect(x: 10, y: 10, width: 200, height: 200), target: nil,
                                                  anchor: step.anchor, in: TourLayout.designSize)
                #expect(origin.x.isFinite && origin.y.isFinite)
            }
        }
    }

    @Test func screenFramesBecomeTopLeftWindowCoordinates() {
        let window = CGRect(x: 100, y: 50, width: 800, height: 600)
        let screen = CGRect(x: 160, y: 500, width: 80, height: 40)
        #expect(TourTargetRegistry.local(screen, in: window) == CGRect(x: 60, y: 110, width: 80, height: 40))
    }

    @MainActor @Test func targetsAreMeasuredWithTheSceneAndClearedWhenItChanges() {
        let suite = "tour-targets-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let tour = TourController(defaults: defaults, reduceMotion: { true })
        tour.showForPreview(step: 3)
        let driver = Driver()
        driver.frames = [.lessonsPane: CGRect(x: 1, y: 2, width: 3, height: 4)]
        tour.attach(driver)
        #expect(tour.targets[.lessonsPane] == CGRect(x: 1, y: 2, width: 3, height: 4))
        tour.end()
        #expect(tour.targets.isEmpty)
    }

    @MainActor @Test func theLastNumberedStepOpensSettingsAndFinishingClosesThem() {
        let suite = "tour-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let tour = TourController(defaults: defaults, reduceMotion: { true })
        tour.showForPreview(step: 6)
        let driver = Driver()
        tour.attach(driver)
        tour.next()
        #expect(driver.scenes.last == .settingsLook)
        tour.next()
        #expect(driver.scenes.last == .helpMenu)
        tour.next()
        #expect(driver.finished)
        #expect(tour.state == nil)
        #expect(TourFlag.hasSeen(defaults))
    }

}
