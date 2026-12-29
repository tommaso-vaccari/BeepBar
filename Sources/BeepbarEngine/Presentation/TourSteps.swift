import BeepbarCore
import Foundation

// DUPLICATION for #464: copy of `Sources/BeepbarApp/Onboarding/TourSteps.swift` for the engine. Changes from the
// original: `CG*` types are the plain `Engine*` values below (CoreGraphics is not available on
// Windows); texts are `BilingualText` (the read model resolves them with the engine language, so no
// process-global language is read); `TourFlag`'s UserDefaults helpers stay in the app (tourSeen is
// per UI); `finaleRows` stays in the app. The `TOUR` read model carries no geometry (semantic ids
// only); the rectangles stay here for the Mac view to map.

public struct EnginePoint: Equatable, Sendable { public var x: Double; public var y: Double; public init(x: Double, y: Double) { self.x = x; self.y = y } }
public struct EngineSize: Equatable, Sendable { public var width: Double; public var height: Double; public init(width: Double, height: Double) { self.width = width; self.height = height } }
public struct EngineRect: Equatable, Sendable {
    public var origin: EnginePoint
    public var size: EngineSize
    public init(x: Double, y: Double, width: Double, height: Double) { origin = EnginePoint(x: x, y: y); size = EngineSize(width: width, height: height) }
    public var minX: Double { origin.x }
    public var minY: Double { origin.y }
    public var width: Double { size.width }
    public var height: Double { size.height }
}


// First-launch Tour (15 Dec mockup, `Prototipo.dc.html` `tourSteps`, boards AppTour0..7, AppTourFine; since #985 «aspetto» comes first
// and «agenti» second):
// the pure part. The steps, their spotlight phases, labels, scripted demo cursor and the sequencing
// rules live here with no UI, so they are covered by tests. `TourOverlay.swift` draws them.
//
// Rectangles are the mockup's desktop coordinates (1440 × 900). The main window sits at (80, 50) on that
// desktop and is 1280 × 820, so `TourLayout` maps them into window coordinates and, for a window of
// another size, shifts and stretches them by the step's anchor. Nothing here is sent anywhere: the
// prototype's `track(...)` analytics events are intentionally not implemented.

/// The Tour runs once (the seen flag itself is per UI and stays out of the engine), on the first launch after onboarding.
nonisolated enum TourFlag {
    /// Whether the Tour starts by itself: the flag is absent and the user is past onboarding and sign-in.
    /// That covers a new user (right after onboarding) and an existing one on the first launch after the
    /// update that brought the Tour (4.0). Never during onboarding, never again, never in the isolated preview.
    static func shouldAutoStart(seen: Bool, needsOnboarding: Bool, isPreview: Bool, isActive: Bool) -> Bool {
        !seen && !needsOnboarding && !isPreview && !isActive
    }
}

/// How a step changes the page behind the overlay.
nonisolated enum TourScene: Equatable, Sendable {
    case home, course, lecture, news, settingsLook, settingsAgents, helpMenu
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
    /// Semantic, stable id of what the cut-out shows (`window`, `tray.panel`, `sidebar`, ...): the Windows UI
    /// maps it to its own element, so the `TOUR` read model carries no rectangle.
    let target: String
    let rect: EngineRect
    let radius: Double
    var stretch: TourStretch = []
    var hasCutOut: Bool { rect.width > 0 && rect.height > 0 }
}

nonisolated enum TourTagSide: Equatable, Sendable { case left, right, neutral }

/// A label on the cut-out with a thread to its target: `x` is the label's left edge, or its right edge for `.right`.
nonisolated struct TourTag: Equatable, Sendable {
    /// Semantic id of the element the tag points at.
    let target: String
    let x: Double
    let y: Double
    let title: BilingualText
    let side: TourTagSide
    /// The tag appears once the script's `tag` counter reaches this number.
    let order: Int
}

/// What a script event does besides moving the cursor.
nonisolated enum TourAction: Equatable, Sendable {
    case syncNow, demoPalette(Bool)
}

/// One timed event of a step's scripted demo (the prototype's `script` items).
nonisolated struct TourEvent: Equatable, Sendable {
    let at: Int
    var cursor: EnginePoint? = nil
    var snap = false
    var duration = 900
    var ripple = false
    var phase: Int? = nil
    var tag: Int? = nil
    var notification = false
    var action: TourAction? = nil
    /// Semantic id of what the Mac cursor points at when the event clicks or acts (the cursor itself is not exported).
    var target: String? = nil
}

nonisolated struct TourStep: Equatable, Sendable {
    let index: Int
    let id: String
    let title: BilingualText
    let body: BilingualText
    let scene: TourScene
    let phases: [TourPhase]
    /// Left, top and width of the card, desktop coordinates.
    let card: EngineRect
    let dim: Double
    let anchor: TourAnchor
    var cursorEnd: EnginePoint? = nil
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

    static func kicker(at index: Int) -> BilingualText {
        BilingualText("Passo \(index) di \(lastNumberedStep)", "Step \(index) of \(lastNumberedStep)")
    }

    static func nextLabel(at index: Int) -> BilingualText {
        switch index {
        case 0: BilingualText("Inizia il giro", "Start the tour")
        case lastNumberedStep: BilingualText("Fine", "Done")
        default: BilingualText("Avanti", "Next")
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
    var cursor: EnginePoint?
    var cursorLast: EnginePoint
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
                         cursor: final ? step.cursorEnd : nil, cursorLast: step.cursorEnd ?? EnginePoint(x: 720, y: 450),
                         cursorDuration: 900, snap: false, ripple: 0, notification: final && step.notification,
                         isStatic: final, direction: direction, serial: serial)
    }

    /// Applies one script event.
    func applying(_ event: TourEvent) -> TourState {
        var next = self
        if let cursor = event.cursor { next.cursor = cursor; next.cursorLast = cursor; next.cursorDuration = event.duration; next.snap = event.snap }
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
    static let designOrigin = EnginePoint(x: 80, y: 50)
    static let designSize = EngineSize(width: 1280, height: 820)

    private static func shiftX(_ anchor: TourAnchor, _ size: EngineSize) -> Double {
        let extra = size.width - designSize.width
        switch anchor {
        case .leading: return 0
        case .center: return extra / 2
        case .trailing: return extra
        }
    }

    static func point(_ desktop: EnginePoint, anchor: TourAnchor, in size: EngineSize) -> EnginePoint {
        EnginePoint(x: desktop.x - designOrigin.x + shiftX(anchor, size), y: desktop.y - designOrigin.y)
    }

    static func rect(_ desktop: EngineRect, anchor: TourAnchor, stretch: TourStretch = [], in size: EngineSize) -> EngineRect {
        var rect = EngineRect(x: desktop.minX - designOrigin.x + shiftX(anchor, size), y: desktop.minY - designOrigin.y,
                          width: desktop.width, height: desktop.height)
        if stretch.contains(.width) { rect.size.width += size.width - designSize.width; rect.origin.x -= shiftX(anchor, size) * (anchor == .leading ? 0 : 1) }
        if stretch.contains(.height) { rect.size.height += size.height - designSize.height }
        return rect
    }

    /// The card's top-left corner kept inside the window, with `margin` to spare.
    static func clampedCard(_ rect: EngineRect, height: Double, in size: EngineSize, margin: Double = 12) -> EnginePoint {
        EnginePoint(x: min(max(rect.minX, margin), max(margin, size.width - rect.width - margin)),
                y: min(max(rect.minY, margin), max(margin, size.height - height - margin)))
    }
}

nonisolated enum TourSteps {
    static func step(_ index: Int) -> TourStep { all[TourSequence.clamp(index)] }

    /// The ten steps, worded for Windows: the Mac app has its own copy. Texts through `tr` so they follow the language chosen in the app.
    static var all: [TourStep] { build() }

    private static func p(_ x: Double, _ y: Double) -> EnginePoint { EnginePoint(x: x, y: y) }
    private static func r(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> EngineRect { EngineRect(x: x, y: y, width: w, height: h) }

    private static func build() -> [TourStep] {
        var steps: [TourStep] = []
        steps.append(TourStep(
            index: 0, id: "welcome", title: BilingualText("Benvenuto in BeepBar", "Welcome to BeepBar"),
            body: BilingualText("Ti mostro dove sta tutto e come farlo tuo. Dura un minuto e puoi uscire quando vuoi.",
                     "I'll show you where everything is and how to make it yours. It takes a minute and you can leave whenever you like."),
            scene: .home, phases: [TourPhase(target: "window", rect: r(720, 450, 0, 0), radius: 0)], card: r(500, 250, 440, 0), dim: 0.42, anchor: .center))
        steps.append(TourStep(
            index: 1, id: "aspetto", title: BilingualText("Rendila tua", "Make it yours"),
            body: BilingualText("Tocca una palette: l’app cambia subito. Qui anche tema, «Crea la tua» e colori dei corsi.",
                     "Tap a palette: the app changes at once. Theme, «Create your own» and course colours are here too."),
            scene: .settingsLook, phases: [TourPhase(target: "settings.appearance", rect: r(300, 40, 760, 772), radius: 18)],
            card: r(1084, 300, 340, 0), dim: 0.24, anchor: .center, cursorEnd: p(420, 421),
            tags: [TourTag(target: "settings.themeAuto", x: 700, y: 164, title: BilingualText("Automatico segue Windows", "Automatic follows Windows"), side: .neutral, order: 1),
                   TourTag(target: "settings.palettes", x: 560, y: 332, title: BilingualText("Provale: l’app cambia subito", "Try them: the app changes at once"), side: .neutral, order: 2),
                   TourTag(target: "settings.courseColors", x: 560, y: 674, title: BilingualText("Tasto destro su un corso per il colore", "Right-click a course for its colour"), side: .neutral, order: 3)],
            script: [TourEvent(at: 600, cursor: p(1040, 300), snap: true), TourEvent(at: 800, cursor: p(767, 421), duration: 1000), TourEvent(at: 1500, tag: 1),
                     TourEvent(at: 1900, ripple: true, action: .demoPalette(true), target: "settings.palettes"), TourEvent(at: 2300, tag: 2), TourEvent(at: 3300, tag: 3),
                     TourEvent(at: 3800, cursor: p(420, 421), duration: 900), TourEvent(at: 4800, ripple: true, action: .demoPalette(false), target: "settings.palettes")],
            interactive: true))
        // The script only shows the labels: whether agents may command BeepBar changes with a click of the user alone (#985).
        steps.append(TourStep(
            index: 2, id: "agenti", title: BilingualText("Fatti aiutare da un assistente AI", "Let an AI assistant help"),
            body: BilingualText("Claude Code, Codex e simili possono trovare e leggere i tuoi materiali. È spento: lo attivi tu, qui.",
                     "Claude Code, Codex and similar assistants can find and read your material. It is off: you turn it on, here."),
            scene: .settingsAgents, phases: [TourPhase(target: "settings.agents", rect: r(300, 40, 760, 772), radius: 18)],
            card: r(1084, 300, 340, 0), dim: 0.24, anchor: .center, cursorEnd: p(767, 320),
            tags: [TourTag(target: "settings.agents.setup", x: 700, y: 214, title: BilingualText("Un clic e il comando è pronto", "One click and the command is ready"), side: .neutral, order: 1),
                   TourTag(target: "settings.agents.copy", x: 700, y: 420, title: BilingualText("Le istruzioni da incollare nell’assistente", "The instructions to paste into your assistant"), side: .neutral, order: 2)],
            script: [TourEvent(at: 600, cursor: p(1040, 300), snap: true), TourEvent(at: 1500, tag: 1), TourEvent(at: 2500, tag: 2)],
            interactive: true))
        steps.append(TourStep(
            index: 3, id: "barra", title: BilingualText("Parti dall’area di notifica", "Start from the notification area"),
            body: BilingualText("Un clic sull’icona: prossima lezione, «Fatta» e corsi. Si riempie mentre sincronizza.",
                     "One click on the icon: next lesson, «Done» and courses. It fills in while it syncs."),
            scene: .home, phases: [TourPhase(target: "tray.icon", rect: r(1243, 0, 52, 26), radius: 13), TourPhase(target: "tray.panel", rect: r(1040, 0, 392, 550), radius: 22)],
            card: r(660, 400, 340, 0), dim: 0.46, anchor: .trailing, cursorEnd: p(1394, 244),
            tags: [TourTag(target: "tray.syncButton", x: 1030, y: 60, title: BilingualText("Stato e sincronizza", "Status and sync"), side: .right, order: 1),
                   TourTag(target: "tray.nextLesson", x: 1030, y: 162, title: BilingualText("La prossima lezione", "The next lesson"), side: .right, order: 2),
                   TourTag(target: "tray.markDone", x: 1030, y: 236, title: BilingualText("«Fatta»: l’hai vista", "«Done»: you've watched it"), side: .right, order: 3),
                   TourTag(target: "tray.courses", x: 1030, y: 330, title: BilingualText("I tuoi corsi, un clic e vai", "Your courses, one click away"), side: .right, order: 4)],
            script: [TourEvent(at: 200, cursor: p(1150, 300), snap: true), TourEvent(at: 450, cursor: p(1272, 14), duration: 900),
                     TourEvent(at: 1450, ripple: true, phase: 1, target: "tray.icon"),
                     TourEvent(at: 2100, tag: 1), TourEvent(at: 2500, tag: 2), TourEvent(at: 2900, tag: 3), TourEvent(at: 3300, tag: 4),
                     TourEvent(at: 3600, cursor: p(1394, 244), duration: 800), TourEvent(at: 4500, ripple: true, target: "tray.markDone")]))
        steps.append(TourStep(
            index: 4, id: "laterale", title: BilingualText("Tutto in una colonna", "Everything in one column"),
            body: BilingualText("Home, Watchlist e Novità in alto, poi i tuoi corsi. Quelli che non sincronizzi stanno in fondo.",
                     "Home, Watchlist and What's New at the top, then your courses. The ones you don't sync sit at the bottom."),
            scene: .home, phases: [TourPhase(target: "sidebar", rect: r(88, 58, 232, 804), radius: 18, stretch: .height)],
            card: r(350, 470, 340, 0), dim: 0.46, anchor: .leading, cursorEnd: p(240, 392),
            tags: [TourTag(target: "sidebar.home", x: 334, y: 110, title: BilingualText("Home · cosa guardare oggi", "Home · what to watch today"), side: .left, order: 1),
                   TourTag(target: "sidebar.watchlist", x: 334, y: 142, title: BilingualText("Watchlist · le lezioni per dopo", "Watchlist · lessons for later"), side: .left, order: 2),
                   TourTag(target: "sidebar.news", x: 334, y: 174, title: BilingualText("Novità · cosa è arrivato", "What's New · what has arrived"), side: .left, order: 3),
                   TourTag(target: "sidebar.courses", x: 334, y: 250, title: BilingualText("I tuoi corsi · tasto destro per il colore", "Your courses · right-click for the colour"), side: .left, order: 4),
                   TourTag(target: "sidebar.unsynced", x: 334, y: 390, title: BilingualText("Non sincronizzati · li riattivi quando vuoi", "Not synced · turn them back on any time"), side: .left, order: 5)],
            script: [TourEvent(at: 200, cursor: p(240, 330), snap: true), TourEvent(at: 400, cursor: p(240, 110), duration: 700), TourEvent(at: 1100, tag: 1),
                     TourEvent(at: 1500, cursor: p(240, 142), duration: 400), TourEvent(at: 1900, tag: 2),
                     TourEvent(at: 2300, cursor: p(240, 174), duration: 400), TourEvent(at: 2700, tag: 3),
                     TourEvent(at: 3100, cursor: p(240, 250), duration: 600), TourEvent(at: 3600, tag: 4),
                     TourEvent(at: 4000, cursor: p(240, 392), duration: 700), TourEvent(at: 4700, tag: 5)]))
        steps.append(TourStep(
            index: 5, id: "lezioni", title: BilingualText("Le lezioni, una per una", "Lessons, one by one"),
            body: BilingualText("Il cerchio la segna «Fatta». La barra dice a che punto sei, i filtri tengono l’elenco corto.",
                     "The circle marks it «Done». The bar shows where you are, the filters keep the list short."),
            scene: .course, phases: [TourPhase(target: "course.lessons", rect: r(336, 254, 498, 600), radius: 18, stretch: .height)],
            card: r(862, 480, 340, 0), dim: 0.46, anchor: .leading, cursorEnd: p(368, 430),
            tags: [TourTag(target: "course.progressBar", x: 842, y: 354, title: BilingualText("Barra: a che punto sei", "Bar: where you are"), side: .left, order: 1),
                   TourTag(target: "course.filters", x: 842, y: 279, title: BilingualText("Da fare · Tutte", "To do · All"), side: .left, order: 2),
                   TourTag(target: "course.doneCircle", x: 842, y: 426, title: BilingualText("Cerchio: segna «Fatta»", "Circle: marks «Done»"), side: .left, order: 3)],
            script: [TourEvent(at: 200, cursor: p(700, 600), snap: true), TourEvent(at: 600, cursor: p(712, 362), duration: 800), TourEvent(at: 1500, tag: 1),
                     TourEvent(at: 1900, cursor: p(700, 288), duration: 600), TourEvent(at: 2600, ripple: true, tag: 2, target: "course.filters"),
                     TourEvent(at: 3100, cursor: p(368, 430), duration: 900), TourEvent(at: 4100, ripple: true, tag: 3, target: "course.doneCircle")]))
        steps.append(TourStep(
            index: 6, id: "materiali", title: BilingualText("I materiali, in ordine", "Materials, in order"),
            body: BilingualText("Spazio per l’anteprima, tasto destro per le azioni, trascina per organizzare.",
                     "Space for a preview, right-click for actions, drag to organise."),
            scene: .course, phases: [TourPhase(target: "course.materials", rect: r(846, 254, 498, 600), radius: 18, stretch: .height)],
            card: r(486, 690, 340, 0), dim: 0.46, anchor: .trailing, cursorEnd: p(982, 502),
            tags: [TourTag(target: "materials.preview", x: 838, y: 394, title: BilingualText("Spazio: anteprima rapida", "Space: quick preview"), side: .right, order: 1),
                   TourTag(target: "materials.contextMenu", x: 838, y: 514, title: BilingualText("Tasto destro: rinomina, sposta, Cestino", "Right-click: rename, move, Recycle Bin"), side: .right, order: 2),
                   TourTag(target: "materials.dragTarget", x: 838, y: 634, title: BilingualText("Trascina in una cartella", "Drag into a folder"), side: .right, order: 3)],
            script: [TourEvent(at: 200, cursor: p(1250, 560), snap: true), TourEvent(at: 500, cursor: p(960, 394), duration: 800),
                     TourEvent(at: 1400, ripple: true, tag: 1, target: "materials.preview"), TourEvent(at: 1900, cursor: p(982, 502), duration: 600),
                     TourEvent(at: 2600, ripple: true, tag: 2, target: "materials.contextMenu"), TourEvent(at: 4400, cursor: p(940, 474), duration: 500),
                     TourEvent(at: 5000, cursor: p(968, 656), duration: 800), TourEvent(at: 5900, tag: 3)]))
        steps.append(TourStep(
            index: 7, id: "lezione", title: BilingualText("Guarda, poi segna", "Watch, then mark"),
            body: BilingualText("Velocità e audio migliorato nel lettore; sotto «Fatta» e Watchlist per non perdere il filo.",
                     "Speed and enhanced audio in the player; below it «Done» and Watchlist, so you never lose your place."),
            scene: .lecture, phases: [TourPhase(target: "lecture.player", rect: r(336, 118, 660, 458), radius: 18)],
            card: r(1030, 200, 340, 0), dim: 0.46, anchor: .center, cursorEnd: p(962, 528),
            tags: [TourTag(target: "lecture.speed", x: 670, y: 405, title: BilingualText("Velocità e voce livellata", "Speed and levelled voice"), side: .neutral, order: 1)],
            script: [TourEvent(at: 700, cursor: p(900, 300), snap: true), TourEvent(at: 900, cursor: p(769, 456), duration: 900), TourEvent(at: 1900, tag: 1),
                     TourEvent(at: 2300, cursor: p(820, 528), duration: 700), TourEvent(at: 3100, ripple: true, target: "lecture.markDone"),
                     TourEvent(at: 3600, cursor: p(962, 528), duration: 500), TourEvent(at: 4200, ripple: true, target: "lecture.watchlist")]))
        steps.append(TourStep(
            index: 8, id: "novita", title: BilingualText("Novità e sincronizzazione", "What's New and sync"),
            body: BilingualText("Sincronizzo da solo. Una notifica ti avvisa se arriva qualcosa o serve una tua scelta.",
                     "I sync on my own. A notification tells you when something arrives or when you need to choose."),
            scene: .news, phases: [TourPhase(target: "news.toolbar", rect: r(330, 60, 1020, 320), radius: 18, stretch: .width)],
            card: r(500, 440, 340, 0), dim: 0.46, anchor: .center, cursorEnd: p(1076, 92),
            tags: [TourTag(target: "news.syncButton", x: 896, y: 86, title: BilingualText("Sincronizza ora · Ctrl+R", "Sync now · Ctrl+R"), side: .right, order: 1)],
            script: [TourEvent(at: 700, cursor: p(900, 300), snap: true), TourEvent(at: 900, cursor: p(1076, 92), duration: 900),
                     TourEvent(at: 1900, ripple: true, tag: 1, action: .syncNow, target: "news.syncButton"), TourEvent(at: 3800, notification: true)],
            notification: true))
        // The three things themselves (two shortcuts and where the tour is) are rows of the host's card.
        steps.append(TourStep(
            index: 9, id: "fine", title: BilingualText("Sei pronto", "You're ready"), body: BilingualText("Tre cose da ricordare:", "Three things to remember:"),
            scene: .helpMenu, phases: [TourPhase(target: "help.menu", rect: r(408, 0, 282, 204), radius: 16)],
            card: r(730, 76, 440, 0), dim: 0.42, anchor: .leading,
            tags: [TourTag(target: "help.tour", x: 702, y: 44, title: BilingualText("Rivedilo quando vuoi", "Revisit it whenever you like"), side: .left, order: 1)],
            script: [TourEvent(at: 600, tag: 1)]))
        return steps
    }

}
