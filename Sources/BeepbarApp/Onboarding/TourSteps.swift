import CoreGraphics
import Foundation
import BeepbarCore

// First-launch Tour (15 Dec mockup, `Prototipo.dc.html` `tourSteps`, boards AppTour0..7, AppTourFine; order and «agenti» step #985):
// the pure part. The steps, their spotlight phases, labels, scripted demo cursor and the sequencing
// rules live here with no UI, so they are covered by tests. `TourOverlay.swift` draws them.
//
// Rectangles are the mockup's desktop coordinates (1440 × 900). The main window sits at (80, 50) on that
// desktop and is 1280 × 820, so `TourLayout` maps them into window coordinates and, for a window of
// another size, shifts and stretches them by the step's anchor. Nothing here is sent anywhere: the
// prototype's `track(...)` analytics events are intentionally not implemented.

/// The UserDefaults flag: the Tour runs once, on the first launch after onboarding.
nonisolated enum TourFlag {
    static let key = "io.github.tvaccari.beepbar.tourSeen.v1"

    static func hasSeen(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key) }
    static func markSeen(_ defaults: UserDefaults = .standard) { defaults.set(true, forKey: key) }

    /// Whether the Tour starts by itself: the flag is absent and the user is past onboarding and sign-in.
    /// That covers a new user (right after onboarding) and an existing one on the first launch after the
    /// update that brought the Tour (4.0). Never during onboarding, never again, never in the isolated preview.
    static func shouldAutoStart(seen: Bool, needsOnboarding: Bool, isPreview: Bool, isActive: Bool) -> Bool {
        !seen && !needsOnboarding && !isPreview && !isActive
    }
}

/// The one-time Home notice about AI agents, for people who saw the Tour before it had that step (#985).
nonisolated enum AgentsNotice {
    /// Kept beside `TourFlag.key`. Set once the notice was opened or closed, the Tour showed its
    /// agents step, or the student used the «Allow agents» switch: never shown again.
    static let key = "io.github.tvaccari.beepbar.agentsNoticeSeen.v1"

    static func markHandled(_ defaults: UserDefaults = .standard) { defaults.set(true, forKey: key) }

    /// `tourRanThisLaunch` also covers a Tour running now.
    static func shouldShow(tourSeen: Bool, agentsAllowed: Bool, tourRanThisLaunch: Bool, handled: Bool) -> Bool {
        tourSeen && !agentsAllowed && !tourRanThisLaunch && !handled
    }
}

/// How a step changes the page behind the overlay.
nonisolated enum TourScene: Equatable, Sendable {
    case home, menuPanel, course, lecture, news, settingsLook, settingsAgents, helpMenu

    /// The Settings tab a scene opens the real Settings window on; `nil` for the scenes of the main window.
    var settingsSection: SettingsSection? {
        switch self {
        case .settingsLook: .appearance
        case .settingsAgents: .terminal
        case .home, .menuPanel, .course, .lecture, .news, .helpMenu: nil
        }
    }
}

/// How a step's geometry follows a window that is not the design's 1280 × 820.
nonisolated enum TourAnchor: Equatable, Sendable { case leading, center, trailing }

/// Which sides of the spotlight grow with the window.
nonisolated struct TourStretch: OptionSet, Sendable {
    let rawValue: Int
    static let width = TourStretch(rawValue: 1)
    static let height = TourStretch(rawValue: 2)
}

/// One spotlight position: a rectangle (desktop coordinates) with a corner radius. A zero width means
/// no cut-out (the welcome card dims the whole window).
nonisolated struct TourPhase: Equatable, Sendable {
    let rect: CGRect
    let radius: CGFloat
    var stretch: TourStretch = []
    /// The real element the cut-out follows. `rect` is only the fallback (and the design reference for the
    /// card and the labels) when the element is not on screen.
    var target: TourTarget? = nil
    /// Growth of the target's rectangle, as the mockup's cut-out surrounds its element: left, top, right, bottom.
    var outset = TourOutset.zero
    /// A fixed height from the (outset) top, for a cut-out that is not a whole element (Novità's header and cards).
    var height: CGFloat? = nil
    var hasCutOut: Bool { rect.width > 0 && rect.height > 0 }
}

nonisolated struct TourOutset: Equatable, Sendable {
    var left: CGFloat = 0, top: CGFloat = 0, right: CGFloat = 0, bottom: CGFloat = 0
    static let zero = TourOutset()
}

nonisolated enum TourTagSide: Equatable, Sendable { case left, right, neutral }

/// A label on the cut-out with a thread to its target: `x` is the label's left edge, or its right edge for `.right`.
nonisolated struct TourTag: Equatable, Sendable {
    let x: CGFloat
    let y: CGFloat
    let title: String
    let side: TourTagSide
    /// The tag appears once the script's `tag` counter reaches this number.
    let order: Int
    /// The element its thread points at: the label sits on the target's vertical centre, plus `dy`.
    var target: TourTarget? = nil
    var dy: CGFloat = 0
    /// When set, the label's anchor edge is this far from the target's centre (instead of following the cut-out's edge).
    var dx: CGFloat? = nil
}

/// What a script event does besides moving the cursor.
nonisolated enum TourAction: Equatable, Sendable {
    case demoPalette(Bool)
}

/// One timed event of a step's scripted demo (the prototype's `script` items).
nonisolated struct TourEvent: Equatable, Sendable {
    let at: Int
    var cursor: CGPoint? = nil
    var snap = false
    var duration = 900
    var ripple = false
    /// The real element the cursor goes to (its centre plus `offset`); `cursor` is the design point when it is absent.
    var target: TourTarget? = nil
    var offset = CGPoint.zero
    var phase: Int? = nil
    var tag: Int? = nil
    var notification = false
    var action: TourAction? = nil
}

nonisolated struct TourStep: Equatable, Sendable {
    let index: Int
    let id: String
    let title: String
    let body: String
    let scene: TourScene
    let phases: [TourPhase]
    /// Left, top and width of the card, desktop coordinates.
    let card: CGRect
    let dim: Double
    let anchor: TourAnchor
    var cursorEnd: CGPoint? = nil
    var cursorEndTarget: TourTarget? = nil
    var cursorEndOffset = CGPoint.zero
    var tags: [TourTag] = []
    var script: [TourEvent] = []
    var notification = false
    /// Clicks pass through the cut-out (Settings: «Tocca una palette»).
    var interactive = false

    var isWelcome: Bool { index == 0 }
    var isFinale: Bool { index == TourSequence.finale }
}

nonisolated enum TourSequence {
    /// 0 welcome, 1 to 8 the steps, 9 the finale.
    static let finale = 9
    static let lastNumberedStep = 8
    static let stepCount = 10

    static func clamp(_ index: Int) -> Int { max(0, min(finale, index)) }
    /// `nil` after the finale: the Tour ends.
    static func next(after index: Int) -> Int? { index >= finale ? nil : index + 1 }
    /// `nil` on the welcome. The arrow key goes back to the welcome from step 1, though the card has no «Indietro» there.
    static func previous(before index: Int) -> Int? { index > 1 ? index - 1 : (index == 1 ? 0 : nil) }
    static func canGoBack(from index: Int) -> Bool { index > 1 }

    /// The progress dots, one per numbered step: `.past`, `.current` or `.upcoming`.
    enum Dot: Equatable { case past, current, upcoming }
    static func dots(at index: Int) -> [Dot] {
        (1...lastNumberedStep).map { $0 == index ? .current : ($0 < index ? .past : .upcoming) }
    }

    static func kicker(at index: Int) -> String {
        tr("Passo \(index) di \(lastNumberedStep)", "Step \(index) of \(lastNumberedStep)")
    }

    static func nextLabel(at index: Int) -> String {
        switch index {
        case 0: tr("Inizia il giro", "Start the tour")
        case lastNumberedStep: tr("Fine", "Done")
        default: tr("Avanti", "Next")
        }
    }
}

/// The keys the card answers to: ← and → move between steps, Esc closes.
nonisolated enum TourKey: Equatable, Sendable {
    case previous, next, close

    static func action(keyCode: UInt16) -> TourKey? {
        switch keyCode {
        case 123: .previous
        case 124: .next
        case 53: .close
        default: nil
        }
    }
}

/// The overlay's moving parts for one step, frame by frame (the prototype's `s.tour`).
nonisolated struct TourState: Equatable, Sendable {
    var step: Int
    var phase: Int
    var tag: Int
    var cursor: CGPoint?
    var cursorLast: CGPoint
    var cursorTarget: TourTarget? = nil
    var cursorOffset = CGPoint.zero
    /// Changes exactly when the script moves the cursor, not when the element it rests on is measured again.
    var cursorMove: String { "\(cursor?.x ?? -1),\(cursor?.y ?? -1),\(cursorTarget.map { "\($0)" } ?? "")" }
    var cursorDuration: Int
    var snap: Bool
    var ripple: Int
    var notification: Bool
    /// The step's final frame, shown at once (Reduce Motion, the harness, a board).
    var isStatic: Bool
    /// +1 going forward, -1 going back.
    var direction: Int
    /// Counts steps shown, to replay the card's entrance on each one.
    var serial: Int

    /// `final`: the last frame of the step's script (cut-out on its last phase, every tag on, the cursor at rest).
    static func initial(step index: Int, final: Bool, serial: Int = 1, direction: Int = 1) -> TourState {
        let step = TourSteps.step(index)
        return TourState(step: index, phase: final ? step.phases.count - 1 : 0, tag: final ? 99 : 0,
                         cursor: final ? step.cursorEnd : nil, cursorLast: step.cursorEnd ?? CGPoint(x: 720, y: 450),
                         cursorTarget: step.cursorEndTarget, cursorOffset: step.cursorEndOffset,
                         cursorDuration: 900, snap: false, ripple: 0, notification: final && step.notification,
                         isStatic: final, direction: direction, serial: serial)
    }

    /// Applies one script event.
    func applying(_ event: TourEvent) -> TourState {
        var next = self
        if let cursor = event.cursor { next.cursor = cursor; next.cursorLast = cursor; next.cursorTarget = event.target; next.cursorOffset = event.offset; next.cursorDuration = event.duration; next.snap = event.snap }
        if event.ripple { next.ripple += 1 }
        if let phase = event.phase { next.phase = phase }
        if let tag = event.tag { next.tag = tag }
        if event.notification { next.notification = true }
        return next
    }
}

/// Maps the mockup's desktop coordinates into the window.
nonisolated enum TourLayout {
    /// The mockup's window on its 1440 × 900 desktop.
    static let designOrigin = CGPoint(x: 80, y: 50)
    static let designSize = CGSize(width: 1280, height: 820)

    private static func shiftX(_ anchor: TourAnchor, _ size: CGSize) -> CGFloat {
        let extra = size.width - designSize.width
        switch anchor {
        case .leading: return 0
        case .center: return extra / 2
        case .trailing: return extra
        }
    }

    static func point(_ desktop: CGPoint, anchor: TourAnchor, in size: CGSize) -> CGPoint {
        CGPoint(x: desktop.x - designOrigin.x + shiftX(anchor, size), y: desktop.y - designOrigin.y)
    }

    static func rect(_ desktop: CGRect, anchor: TourAnchor, stretch: TourStretch = [], in size: CGSize) -> CGRect {
        var rect = CGRect(x: desktop.minX - designOrigin.x + shiftX(anchor, size), y: desktop.minY - designOrigin.y,
                          width: desktop.width, height: desktop.height)
        if stretch.contains(.width) { rect.size.width += size.width - designSize.width; rect.origin.x -= shiftX(anchor, size) * (anchor == .leading ? 0 : 1) }
        if stretch.contains(.height) { rect.size.height += size.height - designSize.height }
        return rect
    }

    static let margin: CGFloat = 12

    // MARK: Real anchors

    /// The cut-out: the target's rectangle grown by the phase's outset, or the design rectangle when the
    /// element is not on screen. A `nil` result means the design rectangle applies.
    static func hole(for phase: TourPhase, target: CGRect?) -> CGRect? {
        guard let target, phase.target != nil else { return nil }
        var rect = CGRect(x: target.minX - phase.outset.left, y: target.minY - phase.outset.top,
                          width: target.width + phase.outset.left + phase.outset.right,
                          height: target.height + phase.outset.top + phase.outset.bottom)
        if let height = phase.height { rect.size.height = min(height, max(0, target.maxY + phase.outset.bottom - rect.minY)) }
        return rect
    }

    /// Where the demo cursor's tip goes: the target's centre plus `offset` when the element is on screen,
    /// else the design point mapped into the window (or into the example scene, relative to its origin).
    static func cursorPoint(design: CGPoint, target: CGRect?, offset: CGPoint, anchor: TourAnchor, in size: CGSize, example: (frame: CGRect, design: CGPoint)? = nil) -> CGPoint {
        if let target { return CGPoint(x: min(max(target.midX + offset.x, target.minX), target.maxX), y: min(max(target.midY + offset.y, target.minY), target.maxY)) }
        if let example { return CGPoint(x: example.frame.minX + design.x - example.design.x, y: example.frame.minY + design.y - example.design.y) }
        return point(design, anchor: anchor, in: size)
    }

    /// A label's anchor point. `.left` labels sit to the right of the cut-out with their left edge `x`;
    /// `.right` ones to its left with their right edge at `x`. The gap to the cut-out is the mockup's.
    static func tagOrigin(_ tag: TourTag, phase: TourPhase, hole: CGRect, target: CGRect?, holeIsReal: Bool = true, anchor: TourAnchor, in size: CGSize, example: (frame: CGRect, design: CGPoint)? = nil) -> CGPoint {
        if holeIsReal, target == nil, phase.target != nil {
            // The element is missing (no lesson in progress, say): keep the design offset from the cut-out.
            let x: CGFloat
            switch tag.side {
            case .left: x = hole.maxX + (tag.x - phase.rect.maxX)
            case .right: x = hole.minX - (phase.rect.minX - tag.x)
            case .neutral: x = hole.minX + (tag.x - phase.rect.minX)
            }
            return CGPoint(x: x, y: hole.minY + (tag.y - 13 - phase.rect.minY))
        }
        if let target, phase.target != nil {
            let x: CGFloat
            switch tag.side {
            case .left: x = hole.maxX + (tag.x - phase.rect.maxX)
            case .right: x = hole.minX - (phase.rect.minX - tag.x)
            case .neutral: x = hole.minX + (tag.x - phase.rect.minX)
            }
            return CGPoint(x: tag.dx.map { target.midX + $0 } ?? x, y: target.midY - 13 + tag.dy)
        }
        if let example { return CGPoint(x: example.frame.minX + tag.x - example.design.x, y: example.frame.minY + tag.y - 13 - example.design.y) }
        return point(CGPoint(x: tag.x, y: tag.y - 13), anchor: anchor, in: size)
    }

    /// Keep a floating element inside the visible window after measuring its actual size.
    static func clampedFrame(_ proposed: CGRect, in size: CGSize, margin: CGFloat = TourLayout.margin) -> CGRect {
        let width = min(proposed.width, max(0, size.width - 2 * margin))
        let height = min(proposed.height, max(0, size.height - 2 * margin))
        return CGRect(x: min(max(proposed.minX, margin), max(margin, size.width - width - margin)),
                      y: min(max(proposed.minY, margin), max(margin, size.height - height - margin)),
                      width: width, height: height)
    }

    /// The Help menu lives outside the desktop mockup's window. Bring it within the real
    /// viewport and leave room for the finale card, including at the minimum window width.
    static func finaleMenu(in size: CGSize) -> CGRect {
        let desiredX = point(CGPoint(x: 446, y: 27), anchor: .leading, in: size).x
        let x = min(desiredX, max(margin, size.width - 236 - 440 - 3 * margin))
        return clampedFrame(CGRect(x: x, y: margin, width: 236, height: 168), in: size)
    }

    /// Settings uses a fixed native window width. Reserve room for a narrower wrapping card
    /// at compact sizes, and keep the window aligned with the same region as the overlay.
    static func settingsFrame(in size: CGSize) -> CGRect {
        let width: CGFloat = 680
        let desiredX = point(CGPoint(x: 300, y: 40), anchor: .center, in: size).x
        let cardWidth = min(340, max(0, size.width - width - 3 * margin))
        let x = min(max(margin, desiredX), max(margin, size.width - width - cardWidth - 2 * margin))
        return CGRect(x: x, y: margin, width: width, height: min(772, max(0, size.height - 2 * margin)))
    }

    static func exampleFrame(in size: CGSize) -> CGRect {
        let width = min(660, max(0, size.width - 340 - 4 * margin))
        let x = min(256, max(margin, size.width - width - 340 - 2 * margin))
        return CGRect(x: x, y: 80, width: width, height: min(492, max(0, size.height - 80 - margin)))
    }

    /// Available space for the card and the side labels, derived from the actual spotlight.
    /// Course panes change width with the sidebar and the window; settings keeps its real width.
    static func guideRegion(for step: TourStep, in size: CGSize, spotlight: CGRect? = nil, example: CGRect? = nil) -> CGRect {
        let viewport = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin)
        if step.isWelcome { return viewport }
        let raw = example ?? spotlight ?? (step.scene.settingsSection != nil ? settingsFrame(in: size) : rect(step.phases.last!.rect, anchor: step.anchor, stretch: step.phases.last!.stretch, in: size))
        let hole = raw.intersection(CGRect(origin: .zero, size: size))
        if hole.isNull || hole.isEmpty { return viewport }
        if step.isFinale {
            let x = finaleMenu(in: size).maxX + 2 * margin
            return CGRect(x: x, y: viewport.minY, width: max(0, viewport.maxX - x), height: viewport.height)
        }
        if step.scene == .news {
            let y = min(viewport.maxY, hole.maxY + margin)
            return CGRect(x: viewport.minX, y: y, width: viewport.width, height: max(0, viewport.maxY - y))
        }
        let left = CGRect(x: viewport.minX, y: viewport.minY, width: max(0, hole.minX - 2 * margin), height: viewport.height)
        let rightX = min(viewport.maxX, hole.maxX + margin)
        let right = CGRect(x: rightX, y: viewport.minY, width: max(0, viewport.maxX - rightX), height: viewport.height)
        let prefersLeft = example == nil && (step.id == "materiali" || step.scene == .menuPanel)
        let preferred = prefersLeft ? left : right
        let alternate = prefersLeft ? right : left
        return preferred.width >= min(step.card.width, 220) || preferred.width >= alternate.width ? preferred : alternate
    }

    static func cardFrame(for step: TourStep, measuredSize: CGSize, in size: CGSize, externalSpot: CGRect? = nil,
                          example: CGRect? = nil, labelsBottom: CGFloat? = nil) -> CGRect {
        let region = guideRegion(for: step, in: size, spotlight: externalSpot, example: example)
        let width = min(measuredSize.width, region.width)
        var proposed = rect(CGRect(origin: step.card.origin, size: CGSize(width: width, height: measuredSize.height)), anchor: step.anchor, in: size)
        if step.isWelcome {
            proposed.origin = CGPoint(x: region.midX - width / 2, y: region.midY - measuredSize.height / 2)
        } else if step.scene.settingsSection != nil {
            proposed.origin = CGPoint(x: region.minX, y: region.midY - measuredSize.height / 2)
        } else if step.isFinale {
            proposed.origin = CGPoint(x: region.minX, y: 60)
        } else if step.scene == .news {
            proposed.origin.y = region.minY + (region.height - measuredSize.height) / 2
        } else if step.scene == .lecture {
            proposed.origin.x = region.minX
        } else {
            proposed.origin.x = step.id == "materiali" || step.scene == .menuPanel ? region.maxX - width : region.minX
            // Move the card down when the measured rows reach it. At smaller heights the label
            // layout uses the remaining room above the clamped card.
            if let labelsBottom { proposed.origin.y = max(proposed.minY, labelsBottom + margin) }
        }
        proposed.origin.x = min(max(proposed.minX, region.minX), region.maxX - width)
        proposed.origin.y = min(max(proposed.minY, region.minY), max(region.minY, region.maxY - measuredSize.height))
        return clampedFrame(proposed, in: size)
    }

    /// Place labels in target order along a shared column, preserving their preferred vertical centres
    /// where possible. Work backwards from the bottom to keep the last label above the callout.
    static func stackedTagFrames(_ proposed: [CGRect], in region: CGRect, gap: CGFloat = 6) -> [CGRect] {
        var frames = proposed
        let order = frames.indices.sorted { frames[$0].midY < frames[$1].midY }
        var bottom = region.maxY
        for index in order.reversed() {
            frames[index].origin.y = min(frames[index].minY, bottom - frames[index].height)
            bottom = frames[index].minY - gap
        }
        var top = region.minY
        for index in order {
            frames[index].origin.y = max(frames[index].minY, top)
            top = frames[index].maxY + gap
        }
        return frames
    }

}

nonisolated enum TourSteps {
    static func step(_ index: Int) -> TourStep { all[TourSequence.clamp(index)] }

    /// Nil for an unknown id.
    static func step(id: String) -> TourStep? { all.first { $0.id == id } }

    /// The ten steps, texts through `tr` so they follow the language chosen in the app.
    static var all: [TourStep] { build() }

    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    private static func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

    private static func build() -> [TourStep] {
        var steps: [TourStep] = []
        steps.append(TourStep(
            index: 0, id: "welcome", title: tr("Benvenuto in BeepBar", "Welcome to BeepBar"),
            body: tr("Ti mostro dove sta tutto e come farlo tuo. Dura un minuto e puoi uscire quando vuoi.",
                     "I'll show you where everything is and how to make it yours. It takes a minute and you can leave whenever you like."),
            scene: .home, phases: [TourPhase(rect: r(720, 450, 0, 0), radius: 0)], card: r(500, 250, 440, 0), dim: 0.42, anchor: .center))
        steps.append(TourStep(
            index: 1, id: "aspetto", title: tr("Rendila tua", "Make it yours"),
            body: tr("Tocca una palette: l’app cambia subito. Qui anche tema, «Crea la tua» e colori dei corsi.",
                     "Tap a palette: the app changes at once. Theme, «Create your own» and course colours are here too."),
            scene: .settingsLook, phases: [TourPhase(rect: r(300, 40, 760, 772), radius: 18)],
            card: r(1084, 300, 340, 0), dim: 0.24, anchor: .center, cursorEnd: p(420, 421), cursorEndTarget: .paletteFirst, cursorEndOffset: p(0, -20),
            tags: [TourTag(x: 700, y: 164, title: tr("Automatico segue il Mac", "Automatic follows the Mac"), side: .neutral, order: 1, target: .settingsTheme),
                   TourTag(x: 560, y: 332, title: tr("Provale: l’app cambia subito", "Try them: the app changes at once"), side: .neutral, order: 2, target: .settingsPalettes),
                   TourTag(x: 560, y: 674, title: tr("Tasto destro su un corso per il colore", "Right-click a course for its colour"), side: .neutral, order: 3, target: .settingsCourseColours)],
            script: [TourEvent(at: 600, cursor: p(1040, 300), snap: true), TourEvent(at: 800, cursor: p(767, 421), duration: 1000, target: .paletteThird, offset: p(0, -20)), TourEvent(at: 1500, tag: 1),
                     TourEvent(at: 1900, ripple: true, action: .demoPalette(true)), TourEvent(at: 2300, tag: 2), TourEvent(at: 3300, tag: 3),
                     TourEvent(at: 3800, cursor: p(420, 421), duration: 900, target: .paletteFirst, offset: p(0, -20)), TourEvent(at: 4800, ripple: true, action: .demoPalette(false))],
            interactive: true))
        // The real tab, clickable, and a script that only points (#985): nothing the Tour does turns agents on.
        steps.append(TourStep(
            index: 2, id: "agenti", title: tr("Fatti aiutare da un assistente AI", "Let an AI assistant help"),
            body: tr("Claude Code, Codex e simili possono trovare e leggere i tuoi materiali. È spento: lo attivi tu, qui.",
                     "Claude Code, Codex and similar assistants can find and read your material. It is off: you turn it on, here."),
            scene: .settingsAgents, phases: [TourPhase(rect: r(300, 40, 760, 772), radius: 18)],
            card: r(1084, 300, 340, 0), dim: 0.24, anchor: .center, cursorEnd: p(420, 250), cursorEndTarget: .settingsAgentsSetup,
            tags: [TourTag(x: 560, y: 250, title: tr("Un clic e il comando è pronto", "One click and the command is ready"), side: .neutral, order: 1, target: .settingsAgentsSetup),
                   TourTag(x: 560, y: 420, title: tr("Le istruzioni da incollare nell’assistente", "The instructions to paste into your assistant"), side: .neutral, order: 2, target: .settingsAgentsCopy)],
            script: [TourEvent(at: 600, cursor: p(900, 300), snap: true), TourEvent(at: 800, cursor: p(420, 250), duration: 900, target: .settingsAgentsSetup),
                     TourEvent(at: 1800, tag: 1), TourEvent(at: 2600, cursor: p(420, 420), duration: 900, target: .settingsAgentsCopy),
                     TourEvent(at: 3600, tag: 2), TourEvent(at: 4600, cursor: p(420, 250), duration: 900, target: .settingsAgentsSetup)],
            interactive: true))
        steps.append(TourStep(
            index: 3, id: "barra", title: tr("Parti dalla barra dei menu", "Start from the menu bar"),
            body: tr("Un clic sull’icona: prossima lezione, «Fatta» e corsi. Si riempie mentre sincronizza.",
                     "One click on the icon: next lesson, «Done» and courses. It fills in while it syncs."),
            scene: .menuPanel, phases: [TourPhase(rect: r(1243, 0, 52, 26), radius: 13), TourPhase(rect: r(1040, 0, 392, 550), radius: 22)],
            card: r(660, 400, 340, 0), dim: 0.46, anchor: .trailing, cursorEnd: p(1394, 244), cursorEndTarget: .panelDone,
            tags: [TourTag(x: 1030, y: 60, title: tr("Stato e sincronizza", "Status and sync"), side: .right, order: 1, target: .panelStatus),
                   TourTag(x: 1030, y: 162, title: tr("La prossima lezione", "The next lesson"), side: .right, order: 2, target: .panelResume),
                   TourTag(x: 1030, y: 236, title: tr("«Fatta»: l’hai vista", "«Done»: you've watched it"), side: .right, order: 3, target: .panelDone),
                   TourTag(x: 1030, y: 330, title: tr("I tuoi corsi, un clic e vai", "Your courses, one click away"), side: .right, order: 4, target: .panelCourses)],
            script: [TourEvent(at: 200, cursor: p(1150, 300), snap: true), TourEvent(at: 450, cursor: p(1272, 14), duration: 900),
                     TourEvent(at: 1450, ripple: true, phase: 1),
                     TourEvent(at: 2100, tag: 1), TourEvent(at: 2500, tag: 2), TourEvent(at: 2900, tag: 3), TourEvent(at: 3300, tag: 4),
                     TourEvent(at: 3600, cursor: p(1394, 244), duration: 800, target: .panelDone), TourEvent(at: 4500, ripple: true)]))
        steps.append(TourStep(
            index: 4, id: "laterale", title: tr("Tutto in una colonna", "Everything in one column"),
            body: tr("Home, Watchlist e Novità in alto, poi i tuoi corsi. Quelli che non sincronizzi stanno in fondo.",
                     "Home, Watchlist and What's New at the top, then your courses. The ones you don't sync sit at the bottom."),
            scene: .home, phases: [TourPhase(rect: r(88, 58, 232, 804), radius: 18, stretch: .height, target: .sidebar)],
            card: r(350, 470, 340, 0), dim: 0.46, anchor: .leading, cursorEnd: p(240, 392), cursorEndTarget: .sidebarUnsynced,
            tags: [TourTag(x: 334, y: 110, title: tr("Home · cosa guardare oggi", "Home · what to watch today"), side: .left, order: 1, target: .sidebarHome),
                   TourTag(x: 334, y: 142, title: tr("Watchlist · le lezioni per dopo", "Watchlist · lessons for later"), side: .left, order: 2, target: .sidebarWatchlist),
                   TourTag(x: 334, y: 174, title: tr("Novità · cosa è arrivato", "What's New · what has arrived"), side: .left, order: 3, target: .sidebarNews),
                   TourTag(x: 334, y: 250, title: tr("I tuoi corsi · tasto destro per il colore", "Your courses · right-click for the colour"), side: .left, order: 4, target: .sidebarCourse),
                   TourTag(x: 334, y: 390, title: tr("Non sincronizzati · li riattivi quando vuoi", "Not synced · turn them back on any time"), side: .left, order: 5, target: .sidebarUnsynced)],
            script: [TourEvent(at: 200, cursor: p(240, 330), snap: true), TourEvent(at: 400, cursor: p(240, 110), duration: 700, target: .sidebarHome), TourEvent(at: 1100, tag: 1),
                     TourEvent(at: 1500, cursor: p(240, 142), duration: 400, target: .sidebarWatchlist), TourEvent(at: 1900, tag: 2),
                     TourEvent(at: 2300, cursor: p(240, 174), duration: 400, target: .sidebarNews), TourEvent(at: 2700, tag: 3),
                     TourEvent(at: 3100, cursor: p(240, 250), duration: 600, target: .sidebarCourse), TourEvent(at: 3600, tag: 4),
                     TourEvent(at: 4000, cursor: p(240, 392), duration: 700, target: .sidebarUnsynced), TourEvent(at: 4700, tag: 5)]))
        steps.append(TourStep(
            index: 5, id: "lezioni", title: tr("Le lezioni, una per una", "Lessons, one by one"),
            body: tr("Il cerchio la segna «Fatta». La barra dice a che punto sei, i filtri tengono l’elenco corto.",
                     "The circle marks it «Done». The bar shows where you are, the filters keep the list short."),
            scene: .course, phases: [TourPhase(rect: r(336, 254, 498, 600), radius: 18, stretch: .height, target: .lessonsPane)],
            card: r(862, 480, 340, 0), dim: 0.46, anchor: .leading, cursorEnd: p(368, 430), cursorEndTarget: .lessonCheckbox,
            tags: [TourTag(x: 842, y: 354, title: tr("Barra: a che punto sei", "Bar: where you are"), side: .left, order: 1, target: .lessonProgress),
                   TourTag(x: 842, y: 279, title: tr("Da fare · Tutte", "To do · All"), side: .left, order: 2, target: .lessonFilter),
                   TourTag(x: 842, y: 426, title: tr("Cerchio: segna «Fatta»", "Circle: marks «Done»"), side: .left, order: 3, target: .lessonCheckbox)],
            script: [TourEvent(at: 200, cursor: p(700, 600), snap: true), TourEvent(at: 600, cursor: p(712, 362), duration: 800, target: .lessonProgress), TourEvent(at: 1500, tag: 1),
                     TourEvent(at: 1900, cursor: p(700, 288), duration: 600, target: .lessonFilter), TourEvent(at: 2600, ripple: true, tag: 2),
                     TourEvent(at: 3100, cursor: p(368, 430), duration: 900, target: .lessonCheckbox), TourEvent(at: 4100, ripple: true, tag: 3)]))
        steps.append(TourStep(
            index: 6, id: "materiali", title: tr("I materiali, in ordine", "Materials, in order"),
            body: tr("Spazio per l’anteprima, tasto destro per le azioni, trascina per organizzare.",
                     "Space for a preview, right-click for actions, drag to organise."),
            scene: .course, phases: [TourPhase(rect: r(846, 254, 498, 600), radius: 18, stretch: .height, target: .materialsPane)],
            card: r(486, 690, 340, 0), dim: 0.46, anchor: .trailing, cursorEnd: p(982, 502), cursorEndTarget: .materialFile, cursorEndOffset: p(-90, 108),
            tags: [TourTag(x: 838, y: 394, title: tr("Spazio: anteprima rapida", "Space: Quick Look"), side: .right, order: 1, target: .materialFile),
                   TourTag(x: 838, y: 514, title: tr("Tasto destro: rinomina, sposta, Cestino", "Right-click: rename, move, Trash"), side: .right, order: 2, target: .materialFile),
                   TourTag(x: 838, y: 634, title: tr("Trascina in una cartella", "Drag into a folder"), side: .right, order: 3, target: .materialFolder)],
            script: [TourEvent(at: 200, cursor: p(1250, 560), snap: true), TourEvent(at: 500, cursor: p(960, 394), duration: 800, target: .materialFile, offset: p(-110, 0)),
                     TourEvent(at: 1400, ripple: true, tag: 1), TourEvent(at: 1900, cursor: p(982, 502), duration: 600, target: .materialFile, offset: p(-90, 108)),
                     TourEvent(at: 2600, ripple: true, tag: 2), TourEvent(at: 4400, cursor: p(940, 474), duration: 500, target: .materialFile, offset: p(-130, 80)),
                     TourEvent(at: 5000, cursor: p(968, 656), duration: 800, target: .materialFolder, offset: p(-120, 0)), TourEvent(at: 5900, tag: 3)]))
        steps.append(TourStep(
            index: 7, id: "lezione", title: tr("Guarda, poi segna", "Watch, then mark"),
            body: tr("Velocità e audio migliorato nel lettore; sotto «Fatta» e Watchlist per non perdere il filo.",
                     "Speed and enhanced audio in the player; below it «Done» and Watchlist, so you never lose your place."),
            scene: .lecture, phases: [TourPhase(rect: r(336, 118, 660, 458), radius: 18)],
            card: r(1030, 200, 340, 0), dim: 0.46, anchor: .center, cursorEnd: p(962, 528), cursorEndTarget: .lectureWatchlist,
            tags: [TourTag(x: 670, y: 405, title: tr("Velocità e voce livellata", "Speed and levelled voice"), side: .neutral, order: 1, target: .lectureSpeed)],
            script: [TourEvent(at: 700, cursor: p(900, 300), snap: true), TourEvent(at: 900, cursor: p(769, 456), duration: 900, target: .lectureSpeed), TourEvent(at: 1900, tag: 1),
                     TourEvent(at: 2300, cursor: p(820, 528), duration: 700, target: .lectureDone), TourEvent(at: 3100, ripple: true),
                     TourEvent(at: 3600, cursor: p(962, 528), duration: 500, target: .lectureWatchlist), TourEvent(at: 4200, ripple: true)]))
        steps.append(TourStep(
            index: 8, id: "novita", title: tr("Novità e sincronizzazione", "What's New and sync"),
            body: tr("Sincronizzo da solo. Una notifica ti avvisa se arriva qualcosa o serve una tua scelta.",
                     "I sync on my own. A notification tells you when something arrives or when you need to choose."),
            scene: .news, phases: [TourPhase(rect: r(330, 60, 1020, 320), radius: 18, stretch: .width, target: .page, outset: TourOutset(top: 50), height: 320)],
            card: r(500, 440, 340, 0), dim: 0.46, anchor: .center, cursorEnd: p(1076, 92), cursorEndTarget: .syncButton,
            tags: [TourTag(x: 896, y: 86, title: tr("Sincronizza ora · ⌘R", "Sync now · ⌘R"), side: .right, order: 1, target: .syncButton, dx: -180)],
            script: [TourEvent(at: 700, cursor: p(900, 300), snap: true), TourEvent(at: 900, cursor: p(1076, 92), duration: 900, target: .syncButton),
                     TourEvent(at: 1900, ripple: true, tag: 1), TourEvent(at: 3800, notification: true)],
            notification: true))
        steps.append(TourStep(
            index: 9, id: "fine", title: tr("Sei pronto", "You're ready"), body: tr("Tre cose da ricordare:", "Three things to remember:"),
            scene: .helpMenu, phases: [TourPhase(rect: r(408, 0, 282, 204), radius: 16)],
            card: r(730, 76, 440, 0), dim: 0.42, anchor: .leading,
            tags: [TourTag(x: 702, y: 44, title: tr("Rivedilo quando vuoi", "Revisit it whenever you like"), side: .left, order: 1)],
            script: [TourEvent(at: 600, tag: 1)]))
        return steps
    }

    /// The finale's three reminders: the keys (or menu path) and what they do.
    static var finaleRows: [(keys: [String], label: String)] {
        [(["⌘", "R"], tr("Sincronizza ora", "Sync now")),
         (["⌘", "/"], tr("Tutte le scorciatoie", "All shortcuts")),
         ([tr("Aiuto", "Help"), tr("Tour di BeepBar", "BeepBar Tour")], tr("Rivedi questo giro", "Watch this tour again"))]
    }
}
