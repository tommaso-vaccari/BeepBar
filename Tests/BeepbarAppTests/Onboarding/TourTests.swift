import AppKit
import SwiftUI
import Foundation
import CoreGraphics
import Testing
@testable import BeepbarCore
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

    @Test func stepsRunZeroToNineAndEndAfterTheFinale() {
        #expect(TourSteps.all.count == 10 && TourSteps.all.map(\.index) == Array(0...9))
        #expect(TourSequence.stepCount == TourSteps.all.count)
        #expect(TourSequence.next(after: 0) == 1 && TourSequence.next(after: 8) == 9 && TourSequence.next(after: 9) == nil)
        #expect(TourSequence.previous(before: 0) == nil && TourSequence.previous(before: 1) == 0 && TourSequence.previous(before: 9) == 8)
        #expect(!TourSequence.canGoBack(from: 1) && TourSequence.canGoBack(from: 2))
        #expect(TourSequence.clamp(-3) == 0 && TourSequence.clamp(12) == 9)
    }

    /// Personalising comes first and agents second (#985). The UI code names steps by id.
    @Test func theStepsKeepTheirOrder() {
        #expect(TourSteps.all.map(\.id) == ["welcome", "aspetto", "agenti", "barra", "laterale", "lezioni", "materiali", "lezione", "novita", "fine"])
        #expect(TourSteps.step(id: "agenti")?.index == 2 && TourSteps.step(id: "missing") == nil)
    }

    @Test func dotsTrackTheNumberedSteps() {
        #expect(TourSequence.dots(at: 3) == [.past, .past, .current, .upcoming, .upcoming, .upcoming, .upcoming, .upcoming])
        #expect(TourSequence.dots(at: 0).allSatisfy { $0 == .upcoming })
        #expect(TourSequence.kicker(at: 8).contains("8") && TourSequence.nextLabel(at: 8) == tr("Fine", "Done") && TourSequence.nextLabel(at: 7) == tr("Avanti", "Next"))
    }

    /// The agents step only points at the real buttons: no script action, on this step or any other,
    /// can reach the setting. `TourAction` has no case for it, so this also fails to compile if one
    /// is added without a decision here (#985).
    @Test func theTourNeverChangesAgentAccess() throws {
        for step in TourSteps.all {
            for event in step.script {
                switch event.action {
                case .demoPalette?, nil: break
                }
            }
        }
        let agents = try #require(TourSteps.step(id: "agenti"))
        #expect(agents.script.allSatisfy { $0.action == nil && !$0.ripple })
        #expect(agents.scene == .settingsAgents && agents.interactive && agents.phases.count == 1)
        let overlay = try String(contentsOf: #require(appSwiftSources().first { $0.lastPathComponent == "TourOverlay.swift" }), encoding: .utf8)
        #expect(!overlay.contains("agentAccess") && !overlay.contains("AgentSetupModel"))
    }

    @Test func theAgentsNoticeShowsOnlyToWhoSawTheOldTour() {
        for tourSeen in [false, true] {
            for agentsAllowed in [false, true] {
                for ran in [false, true] {
                    for handled in [false, true] {
                        #expect(AgentsNotice.shouldShow(tourSeen: tourSeen, agentsAllowed: agentsAllowed, tourRanThisLaunch: ran, handled: handled)
                                == (tourSeen && !agentsAllowed && !ran && !handled))
                    }
                }
            }
        }
    }

    /// Seeing the step settles the notice for good; another step does not.
    @MainActor @Test func theAgentsStepMarksTheNoticeHandled() {
        let suite = "tour-notice-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let tour = TourController(defaults: defaults, reduceMotion: { true })
        #expect(!tour.ranThisLaunch)
        tour.start()
        tour.next()
        #expect(tour.ranThisLaunch && !defaults.bool(forKey: AgentsNotice.key))
        tour.next()
        #expect(defaults.bool(forKey: AgentsNotice.key))
        tour.end()
        #expect(tour.ranThisLaunch)
    }

    @Test func keysMapToArrowsAndEscape() {
        #expect(TourKey.action(keyCode: 123) == .previous && TourKey.action(keyCode: 124) == .next && TourKey.action(keyCode: 53) == .close)
        #expect(TourKey.action(keyCode: 0) == nil)
    }

    @Test func finalFrameShowsEverythingAndScriptsApplyInOrder() {
        let final = TourState.initial(step: 8, final: true)
        #expect(final.isStatic && final.notification && final.tag == 99 && final.cursor == TourSteps.step(8).cursorEnd)
        var live = TourState.initial(step: 3, final: false)
        #expect(live.cursor == nil && live.phase == 0 && !live.notification)
        for event in TourSteps.step(3).script { live = live.applying(event) }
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
        let finale = TourLayout.cardFrame(for: TourSteps.step(9), measuredSize: CGSize(width: 440, height: 360), in: size)
        #expect(bounds.contains(menu))
        #expect(bounds.contains(finale))
        #expect(!menu.intersects(finale))
        let settings = TourLayout.settingsFrame(in: size)
        #expect(bounds.contains(settings))
        for index in [1, 2] {
            let card = TourLayout.cardFrame(for: TourSteps.step(index), measuredSize: CGSize(width: 340, height: 230), in: size)
            #expect(bounds.contains(card))
            #expect(!settings.intersects(card))
        }
    }

    @Test(arguments: [CGRect(x: -200, y: 440, width: 380, height: 600), CGRect(x: 648, y: 12, width: 380, height: 500)])
    func menuGuideFitsBesideExternalPanel(spot: CGRect) {
        let size = CGSize(width: 960, height: 600)
        let frame = TourLayout.cardFrame(for: TourSteps.step(3), measuredSize: CGSize(width: 340, height: 190), in: size, externalSpot: spot)
        #expect(CGRect(origin: .zero, size: size).contains(frame))
        #expect(!spot.intersects(frame))
        #expect(frame.minY >= 186)
        let example = TourLayout.exampleFrame(in: size)
        let lecture = TourLayout.cardFrame(for: TourSteps.step(7), measuredSize: CGSize(width: 340, height: 220), in: size, example: example)
        #expect(!example.intersects(lecture))
        #expect(CGRect(origin: .zero, size: size).contains(lecture))
    }

    @Test(arguments: [CGSize(width: 960, height: 600), CGSize(width: 1280, height: 820), CGSize(width: 1600, height: 1000)])
    func guidanceStaysBesideResizedPanes(size: CGSize) {
        let sidebar = CGRect(x: 8, y: 8, width: 240, height: size.height - 16)
        let paneWidth = (size.width - 280) / 2
        let lessons = CGRect(x: 256, y: 220, width: paneWidth, height: size.height - 232)
        let materials = lessons.offsetBy(dx: paneWidth + 12, dy: 0)
        let settings = TourLayout.settingsFrame(in: size)
        #expect(settings.width == 680)
        for (index, hole) in [(4, sidebar), (5, lessons), (6, materials), (1, settings), (2, settings)] {
            let step = TourSteps.step(index)
            let region = TourLayout.guideRegion(for: step, in: size, spotlight: hole)
            let width = min(step.card.width, region.width)
            let card = TourLayout.cardFrame(for: step, measuredSize: CGSize(width: width, height: 210), in: size, externalSpot: hole)
            #expect(width >= 220)
            #expect(CGRect(origin: .zero, size: size).contains(card))
            #expect(!card.intersects(hole))
        }
    }

    @Test func spotlightMaskAndPulseShareAnOffCentreOpening() {
        let viewport = CGRect(x: 0, y: 0, width: 1400, height: 940)
        let hole = CGRect(x: 8, y: 42, width: 240, height: 880)
        let geometry = TourSpotlightGeometry(hole: hole, radius: 18)
        let mask = geometry.mask(in: viewport)
        #expect(!mask.contains(CGPoint(x: hole.midX, y: hole.midY), eoFill: true))
        #expect(mask.contains(CGPoint(x: viewport.midX, y: viewport.midY), eoFill: true))
        #expect(geometry.contour(outset: 3).boundingRect == hole.insetBy(dx: -3, dy: -3))
        let pulse = geometry.contour(outset: 4, scale: 1.025).boundingRect
        #expect(abs(pulse.midX - hole.midX) < 0.001)
        #expect(abs(pulse.midY - hole.midY) < 0.001)
        #expect(pulse.contains(hole))
    }

    @MainActor @Test(arguments: [false, true]) func spotlightPaintsItsOutlinesAtTheOpening(pulsing: Bool) throws {
        let spotlight = TourSpotlight(hole: CGRect(x: 20, y: 30, width: 220, height: 300),
                                      radius: 18, dim: 0.46, dark: true, focus: .red,
                                      pulsing: pulsing, serial: 1)
            .frame(width: 720, height: 360)
        let renderer = ImageRenderer(content: spotlight)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let pixels = (12...23).compactMap { bitmap.colorAt(x: $0, y: 180)?.usingColorSpace(.deviceRGB) }
        let centre = try #require(bitmap.colorAt(x: 250, y: 180)?.usingColorSpace(.deviceRGB))
        // Device colour profiles can change the RGB components, so look for a saturated red
        // stroke relative to its green and blue components, not an exact channel value.
        #expect(pixels.contains { $0.redComponent - $0.greenComponent > 0.4 && $0.redComponent - $0.blueComponent > 0.4 && $0.alphaComponent > 0.8 }, "\(pixels)")
        #expect(centre.redComponent < 0.3 || centre.alphaComponent < 0.1)
        let inside = try #require(bitmap.colorAt(x: 120, y: 180))
        #expect(inside.alphaComponent < 0.1)
    }

    @Test func stackedLabelsStayAboveCardAndKeepTheirTargetOrder() {
        let region = CGRect(x: 20, y: 12, width: 300, height: 210)
        let labels = [190, 160, 190, 20].map { CGRect(x: 20, y: CGFloat($0), width: 200, height: 26) }
        let frames = TourLayout.stackedTagFrames(labels, in: region)
        #expect(frames.allSatisfy { region.contains($0) })
        #expect(frames[3].maxY < frames[1].minY)
        #expect(frames[1].maxY < min(frames[0].minY, frames[2].minY))
        for i in frames.indices {
            for j in frames.indices where i != j { #expect(!frames[i].intersects(frames[j])) }
        }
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
        tour.showForPreview(step: 3)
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
        tour.go(9)
        #expect(retained?.scenes.last == .helpMenu)
        #expect(tour.state?.step == 9)
        tour.next()
        #expect(retained?.finished == true)
        #expect(tour.state == nil)
        tour.detach()
        #expect(retained == nil)
    }

    @Test func realElementsReplaceTheDesignGeometry() {
        let step = TourSteps.step(5)
        let phase = step.phases[0]
        let pane = CGRect(x: 256, y: 204, width: 498, height: 600)
        #expect(TourLayout.hole(for: phase, target: pane) == pane)
        #expect(TourLayout.hole(for: phase, target: nil) == nil)
        let page = TourSteps.step(8).phases[0]
        let hole = TourLayout.hole(for: page, target: CGRect(x: 248, y: 60, width: 1032, height: 760))
        #expect(hole?.minY == 10 && hole?.height == 320)
        let target = CGRect(x: 100, y: 200, width: 24, height: 24)
        let size = CGSize(width: 1100, height: 700)
        #expect(TourLayout.cursorPoint(design: .zero, target: target, offset: CGPoint(x: 4, y: -2), anchor: .leading, in: size) == CGPoint(x: 116, y: 210))
        #expect(TourLayout.cursorPoint(design: .zero, target: target, offset: CGPoint(x: -110, y: 108), anchor: .leading, in: size) == CGPoint(x: target.minX, y: target.maxY))
        #expect(TourLayout.cursorPoint(design: CGPoint(x: 80, y: 50), target: nil, offset: .zero, anchor: .leading, in: size) == .zero)
        let example = CGRect(x: 300, y: 100, width: 400, height: 300)
        #expect(TourLayout.cursorPoint(design: CGPoint(x: 110, y: 70), target: nil, offset: .zero, anchor: .leading, in: size, example: (example, CGPoint(x: 100, y: 60))) == CGPoint(x: 310, y: 110))
    }

    @Test func everyStepPointsAtARegisteredTargetOrFallsBackToItsDesignGeometry() {
        for index in 3...8 {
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
        tour.showForPreview(step: 5)
        let driver = Driver()
        driver.frames = [.lessonsPane: CGRect(x: 1, y: 2, width: 3, height: 4)]
        tour.attach(driver)
        #expect(tour.targets[.lessonsPane] == CGRect(x: 1, y: 2, width: 3, height: 4))
        tour.end()
        #expect(tour.targets.isEmpty)
    }

    @MainActor @Test func geometryUpdatesWithoutResizingAndUsesTheCurrentScene() async {
        let suite = "tour-geometry-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let tour = TourController(defaults: defaults, reduceMotion: { true })
        let driver = Driver()
        tour.attach(driver)
        tour.showForPreview(step: 3)
        #expect(tour.measuredSpot == driver.spot)
        tour.go(5)
        let pane = CGRect(x: 256, y: 220, width: 350, height: 320)
        driver.frames = [.lessonsPane: pane]
        await tour.geometryChanged()?.value
        #expect(tour.targets[.lessonsPane] == pane)
        #expect(tour.measuredSpot == nil)
        driver.frames = [:]
        await tour.geometryChanged()?.value
        #expect(tour.targets.isEmpty)
        tour.end()
    }

    /// Forward and back across the two Settings steps and the menu bar step after them.
    @MainActor @Test func theFirstTwoStepsOpenSettingsAndFinishingClosesThem() {
        let suite = "tour-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let tour = TourController(defaults: defaults, reduceMotion: { true })
        tour.showForPreview(step: 0)
        let driver = Driver()
        tour.attach(driver)
        for _ in 1...3 { tour.next() }
        tour.back()
        tour.back()
        #expect(driver.scenes == [.home, .settingsLook, .settingsAgents, .menuPanel, .settingsAgents, .settingsLook])
        tour.go(9)
        #expect(driver.scenes.last == .helpMenu)
        tour.next()
        #expect(driver.finished)
        #expect(tour.state == nil)
        #expect(TourFlag.hasSeen(defaults))
        #expect(TourScene.settingsLook.settingsSection == .appearance)
        #expect(SettingsTab(section: TourScene.settingsAgents.settingsSection!) == .agents)
        #expect(TourScene.menuPanel.settingsSection == nil)
    }

}
