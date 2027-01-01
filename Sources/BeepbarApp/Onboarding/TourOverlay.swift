import AppKit
import SwiftUI
import BeepbarCore

// First-launch Tour (15 Dec mockup, "Tour al primo avvio" in `app.css`, overlay markup in `Prototipo.dc.html`):
// a dim over the real window with a cut-out that slides from target to target, a glass callout card with
// dots, labels with a thread to their target, a scripted demo cursor with a ripple, and the What's New
// notification. The steps and their sequencing are in `TourSteps.swift` (pure, tested).
//
// Keys: ← and → move between steps, Esc closes (a local key monitor while the Tour runs, so they work
// whichever of BeepBar's windows is key). No auto-advance. Reduce Motion jumps to each step's final frame.
// It is always skippable, runs once after onboarding (`TourFlag`) and opens again from Aiuto > Tour di BeepBar.
// Nothing is sent anywhere: the prototype's analytics events are not implemented.

/// What the Tour needs from the window to show a scene. The real one drives the router; tests use a fake.
@MainActor protocol TourSceneDriving: AnyObject {
    func show(_ scene: TourScene)
    func perform(_ action: TourAction)
    /// An external scene's frame in the main window's coordinates (top-left origin).
    func externalSpot(for scene: TourScene) -> CGRect?
    /// Where the tagged UI elements are now, in the main window's coordinates (top-left origin).
    func targetFrames() -> [TourTarget: CGRect]
    /// The Tour is over: back to Home, Settings closed, the palette as it was.
    func finish()
}

@MainActor final class TourController: ObservableObject {
    static let shared = TourController()
    /// Only the real app launch turns the first-launch start on (`BeepbarApp`). Tests and the
    /// `--ui-preview` harness host the shell too, and there the Tour must never start by itself:
    /// its overlay would cover the elements a test looks for and it would mark itself seen.
    static var autoStartAllowed = false

    @Published private(set) var state: TourState?
    /// Whether the Tour was on screen at any point since launch: the agents notice stays away (#985).
    @Published private(set) var ranThisLaunch = false
    /// The measured menu replica or real Settings window.
    @Published private(set) var measuredSpot: CGRect?
    /// The real elements the step points at, updated by layout changes while the Tour is active.
    @Published private(set) var targets: [TourTarget: CGRect] = [:]

    // The host creates the driver when mounted. Retain it until that host detaches.
    private(set) var driver: (any TourSceneDriving)?
    weak var menuPanel: MenuPanelController?
    private var pendingScene: TourScene?
    private var tasks: [Task<Void, Never>] = []
    private var measurementTask: Task<Void, Never>?
    private var keyMonitor: Any?
    private let defaults: UserDefaults
    private let reduceMotionProvider: @MainActor () -> Bool
    private let sleep: @Sendable (Duration) async throws -> Void

    init(defaults: UserDefaults = .standard,
         reduceMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.defaults = defaults
        self.reduceMotionProvider = reduceMotion
        self.sleep = sleep
    }

    func waitForWelcomeAnimation() async { try? await sleep(.milliseconds(1400)) }

    var isActive: Bool { state != nil }
    var reduceMotion: Bool { reduceMotionProvider() }

    // MARK: Lifecycle

    /// Registers the window that shows the scenes; a scene asked for before it existed is shown now.
    func attach(_ driver: any TourSceneDriving) {
        self.driver = driver
        if let scene = pendingScene { pendingScene = nil; show(scene) }
    }

    func detach() {
        end()
        driver = nil
        pendingScene = nil
    }

    func start() {
        ranThisLaunch = true
        cancelScript()
        measuredSpot = nil
        targets = [:]
        state = TourState.initial(step: 0, final: reduceMotion, serial: 1)
        installKeyMonitor()
        showScene(of: 0)
    }

    func go(_ requested: Int) {
        guard let current = state else { return }
        let index = TourSequence.clamp(requested)
        cancelScript()
        let calm = reduceMotion
        state = TourState.initial(step: index, final: calm, serial: current.serial + 1, direction: index >= current.step ? 1 : -1)
        measuredSpot = nil
        targets = [:]
        ranThisLaunch = true
        // Who has seen the step needs no notice about it (#985).
        if TourSteps.step(index).id == "agenti" { AgentsNotice.markHandled(defaults) }
        showScene(of: index)
        if !calm { play(TourSteps.step(index)) }
    }

    func next() {
        guard let state else { return }
        if let target = TourSequence.next(after: state.step) { go(target) } else { end() }
    }

    func back() {
        guard let state, let target = TourSequence.previous(before: state.step) else { return }
        go(target)
    }

    /// Done or skipped: the Tour never opens by itself again.
    func end() {
        guard state != nil else { return }
        cancelScript()
        state = nil
        pendingScene = nil
        measuredSpot = nil
        targets = [:]
        removeKeyMonitor()
        TourFlag.markSeen(defaults)
        driver?.finish()
    }

    func handle(_ key: TourKey) {
        switch key {
        case .previous: back()
        case .next: next()
        case .close: end()
        }
    }

    /// The isolated preview (`--tour=N`) and the harness boards: the step's final frame, nothing scheduled.
    func showForPreview(step: Int) {
        ranThisLaunch = true
        cancelScript()
        measuredSpot = nil
        targets = [:]
        state = TourState.initial(step: TourSequence.clamp(step), final: true, serial: 1)
        showScene(of: TourSequence.clamp(step))
    }

    // MARK: Scenes and script

    private func showScene(of index: Int) {
        let scene = TourSteps.step(index).scene
        if driver != nil { show(scene) } else { pendingScene = scene }
    }

    private func show(_ scene: TourScene) {
        driver?.show(scene)
        measure(scene)
    }

    /// Layout changes can arrive in batches from several hosting views. Read the current scene
    /// once on the next main-actor turn, after SwiftUI/AppKit have applied the changes.
    @discardableResult func geometryChanged() -> Task<Void, Never>? {
        guard state != nil else { return nil }
        if let measurementTask { return measurementTask }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.measurementTask = nil
            guard let state = self.state else { return }
            self.measureNow(TourSteps.step(state.step).scene)
        }
        measurementTask = task
        return task
    }

    private func play(_ step: TourStep) {
        for event in step.script {
            let index = step.index
            tasks.append(Task { @MainActor [weak self, sleep] in
                try? await sleep(.milliseconds(event.at))
                guard !Task.isCancelled, let self, let state = self.state, state.step == index else { return }
                self.state = state.applying(event)
                if let action = event.action { self.driver?.perform(action) }
            })
        }
    }

    private func measure(_ scene: TourScene) {
        measureNow(scene)
        geometryChanged()
    }

    private func measureNow(_ scene: TourScene) {
        let external = driver?.externalSpot(for: scene)
        let frames = driver?.targetFrames() ?? [:]
        let spot = scene == .menuPanel ? external ?? frames[.menuPanel] : external
        if spot != measuredSpot { measuredSpot = spot }
        if frames != targets { targets = frames }
    }

    private func cancelScript() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
    }

    // MARK: Keys

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: Self.makeKeyHandler())
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Nonisolated, as every AppKit callback here: it decides from the event alone and hops to the main
    /// actor to act. Arrows and Esc without a modifier belong to the Tour while it runs.
    nonisolated static func makeKeyHandler() -> @Sendable (NSEvent) -> NSEvent? {
        { event in
            guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let key = TourKey.action(keyCode: event.keyCode) else { return event }
            Task { @MainActor in TourController.shared.handle(key) }
            return nil
        }
    }
}

// MARK: - Scenes in the real window

/// Drives the real window and the menu panel; the two Settings steps open the real Settings window.
@MainActor final class ShellTourDriver: TourSceneDriving {
    private weak var authentication: WeBeepAuthenticationController?
    private let router: ShellRouter
    private weak var menuPanel: MenuPanelController?

    init(authentication: WeBeepAuthenticationController, router: ShellRouter, menuPanel: MenuPanelController? = nil) {
        self.authentication = authentication
        self.router = router
        self.menuPanel = menuPanel
    }

    private var settingsOpenedByTour = false
    private var annotationPanel: NSPanel?
    private var settingsPlacementFrame: CGRect?
    private var savedColumns: NavigationSplitViewVisibility?
    private var mainWindow: NSWindow? { NSApp.windows.first(where: { $0 is ConfigurationWindow }) }

    func show(_ scene: TourScene) {
        if savedColumns == nil { savedColumns = router.columnVisibility }
        router.columnVisibility = .all
        if scene != .settingsLook { demoPalette(false) }
        // Kept open between the two Settings steps: only the tab changes.
        if scene.settingsSection == nil { closeSettingsForTour() }
        if scene != .menuPanel { menuPanel?.closeForTour() }
        switch scene {
        case .home, .helpMenu: router.go(.home)
        case .menuPanel:
            // The panel is drawn inside the tour (`TourLayer.menuPanelReplica`), where it can be placed under the labels
            // and measured; the status item's own window may lie outside this one, or on another display.
            router.go(.home)
        case .news: router.go(.news)
        // The lecture page would start playback, so the player step keeps the course page behind it.
        case .course, .lecture:
            if let authentication, let first = ShellLiveState.groups(authentication).synced.first { router.go(.course(first.id)) } else { router.go(.home) }
        case .settingsLook, .settingsAgents:
            router.go(.home)
            if let section = scene.settingsSection { openSettingsForTour(section) }
        }
    }

    /// Opens the real Settings window on `section`, beside the callout (`TourLayout.settingsFrame`), as a child of
    /// the main window so clicking the callout never sends it behind. The labels and the demo cursor are drawn
    /// in a click-through panel over it: the Tour's own overlay lives in the main window, below Settings.
    private func openSettingsForTour(_ section: SettingsSection) {
        guard let authentication, let main = mainWindow else { return }
        let controller = SettingsWindowController.shared
        if annotationPanel == nil { settingsOpenedByTour = !controller.isOpen }
        let overlay = TourTargetRegistry.shared.overlayFrame(in: main)
        let placement = TourLayout.settingsFrame(in: overlay.size)
        controller.tourTopLeft = CGPoint(x: overlay.minX + placement.minX, y: overlay.maxY - placement.minY)
        settingsPlacementFrame = overlay
        controller.show(authentication, section: section)
        guard let settings = controller.windowForTour else { return }
        if settings.parent !== main { main.addChildWindow(settings, ordered: .above) }
        let panel = annotationPanel ?? makeAnnotationPanel(frame: settings.frame)
        annotationPanel = panel
        panel.setFrame(settings.frame, display: true)
        if panel.parent !== settings { settings.addChildWindow(panel, ordered: .above) }
    }

    private func makeAnnotationPanel(frame: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: TourSettingsAnnotations(tour: .shared))
        return panel
    }

    private func closeSettingsForTour() {
        if let panel = annotationPanel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            annotationPanel = nil
        }
        let controller = SettingsWindowController.shared
        controller.tourTopLeft = nil
        settingsPlacementFrame = nil
        if let settings = controller.windowForTour { settings.parent?.removeChildWindow(settings) }
        if settingsOpenedByTour { controller.close() }
        settingsOpenedByTour = false
    }

    func targetFrames() -> [TourTarget: CGRect] {
        guard let main = mainWindow else { return [:] }
        return TourTargetRegistry.shared.frames(in: main, settings: annotationPanel == nil ? nil : SettingsWindowController.shared.windowForTour)
    }

    func perform(_ action: TourAction) {
        switch action {
        case .demoPalette(let on): demoPalette(on)
        }
    }

    /// The prototype's `tourDemoPal`: shows another palette, then puts the user's back. Never persisted.
    private func demoPalette(_ on: Bool) {
        if on { PaletteController.shared.beginTourDemo() }
        else { PaletteController.shared.endTourDemo() }
    }

    func externalSpot(for scene: TourScene) -> CGRect? {
        guard let step = TourSteps.all.first(where: { $0.scene == scene }), scene.settingsSection != nil, let main = mainWindow,
              let settings = SettingsWindowController.shared.windowForTour, settings.isVisible else { return nil }
        let overlay = TourTargetRegistry.shared.overlayFrame(in: main)
        let currentSpot = TourTargetRegistry.local(settings.frame, in: overlay)
        let guide = TourLayout.guideRegion(for: step, in: overlay.size, spotlight: currentSpot)
        if settingsPlacementFrame != overlay || guide.width < 220 {
            settingsPlacementFrame = overlay
            let placement = TourLayout.settingsFrame(in: overlay.size)
            let top = CGPoint(x: overlay.minX + placement.minX, y: overlay.maxY - placement.minY)
            SettingsWindowController.shared.tourTopLeft = top
            let proposed = CGRect(x: top.x, y: top.y - settings.frame.height, width: settings.frame.width, height: settings.frame.height)
            let frame = main.screen.map { ConfigurationWindowController.constrained(proposed, toVisible: $0.visibleFrame) } ?? proposed
            if settings.frame != frame { settings.setFrame(frame, display: true) }
        }
        if let panel = annotationPanel, panel.frame != settings.frame { panel.setFrame(settings.frame, display: true) }
        return TourTargetRegistry.local(settings.frame, in: overlay)
    }

    func finish() {
        closeSettingsForTour()
        menuPanel?.closeForTour()
        demoPalette(false)
        router.go(.home)
        if let savedColumns { router.columnVisibility = savedColumns }
        savedColumns = nil
    }

}

// MARK: - Mounting

/// The only thing the window adds: the overlay, the driver and the first-launch start.
struct TourHost: ViewModifier {
    let authentication: WeBeepAuthenticationController
    let router: ShellRouter
    @ObservedObject private var tour = TourController.shared

    func body(content: Content) -> some View {
        content
            // The tour owns the main window's controls while it is showing a scene. Settings
            // is a separate native window and remains interactive during its tour step.
            .allowsHitTesting(!tour.isActive)
            .overlay {
                if !authentication.needsOnboarding {
                    TourOverlayView(tour: tour, authentication: authentication).ignoresSafeArea()
                }
            }
            // The host is outside the shell's palette/language identity. Changing a palette
            // during the Tour must not destroy the scene driver or mark the Tour as finished.
            .task(id: authentication.needsOnboarding) {
                guard !authentication.needsOnboarding else {
                    TourTargetRegistry.shared.onGeometryChange = nil
                    tour.detach()
                    return
                }
                TourTargetRegistry.shared.onGeometryChange = { TourController.shared.geometryChanged() }
                tour.attach(ShellTourDriver(authentication: authentication, router: router, menuPanel: tour.menuPanel))
                guard Self.isDue(authentication, tour: tour) else { return }
                await tour.waitForWelcomeAnimation()
                guard !Task.isCancelled, Self.isDue(authentication, tour: tour) else { return }
                tour.start()
            }
            .onDisappear {
                TourTargetRegistry.shared.onGeometryChange = nil
                tour.detach()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { notification in
                if notification.object is ConfigurationWindow || notification.object as? NSWindow === SettingsWindowController.shared.windowForTour {
                    tour.geometryChanged()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMoveNotification)) { notification in
                if notification.object is ConfigurationWindow || notification.object as? NSWindow === SettingsWindowController.shared.windowForTour {
                    tour.geometryChanged()
                }
            }
            // Closing the window mid-tour counts as leaving it: the Tour does not come back by itself.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
                if notification.object is ConfigurationWindow { tour.end() }
            }
    }
}

extension TourHost {
    @MainActor static func isDue(_ authentication: WeBeepAuthenticationController, tour: TourController) -> Bool {
        TourController.autoStartAllowed && TourFlag.shouldAutoStart(seen: TourFlag.hasSeen(), needsOnboarding: authentication.needsOnboarding,
                                 isPreview: ProcessInfo.processInfo.arguments.contains("--ui-preview"), isActive: tour.isActive)
    }
}

extension View {
    /// Mounts the first-launch Tour over the window (`TourOverlay.swift`).
    func tourOverlay(authentication: WeBeepAuthenticationController, router: ShellRouter) -> some View {
        modifier(TourHost(authentication: authentication, router: router))
    }
}

// MARK: - The overlay

struct TourOverlayView: View {
    @ObservedObject var tour: TourController
    let authentication: WeBeepAuthenticationController
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let state = tour.state {
            GeometryReader { proxy in
                TourLayer(state: state, size: proxy.size, measuredSpot: tour.measuredSpot, targets: tour.targets, reduceMotion: reduceMotion || tour.reduceMotion, tour: tour, authentication: authentication)
                    .tourTarget(.overlay)
                    .onChange(of: proxy.size) { tour.geometryChanged() }
            }
            .transition(.opacity)
        }
    }
}

/// All spotlight paint uses the same top-left window coordinates. Scaling the pulse around
/// the opening's centre must never change the placement of either permanent outline.
nonisolated struct TourSpotlightGeometry {
    var hole: CGRect
    var radius: CGFloat

    var hasHole: Bool { hole.width > 0 && hole.height > 0 }

    func contour(outset: CGFloat = 0, scale: CGFloat = 1) -> Path {
        guard hasHole else { return Path() }
        let expanded = hole.insetBy(dx: -outset, dy: -outset)
        let rect = CGRect(x: hole.midX - expanded.width * scale / 2,
                          y: hole.midY - expanded.height * scale / 2,
                          width: expanded.width * scale, height: expanded.height * scale)
        let corner = (radius + outset) * scale
        return Path(roundedRect: rect, cornerSize: CGSize(width: corner, height: corner), style: .continuous)
    }

    func mask(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addPath(contour())
        return path
    }
}

/// The hit blocker shares the same geometry as the visible dim.
private struct TourDimShape: Shape {
    var hole: CGRect
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        TourSpotlightGeometry(hole: hole, radius: radius).mask(in: rect)
    }
}

/// Draw the dim, two outlines and animated pulse together from one interpolated rectangle.
/// A Canvas always uses its own viewport origin, whether its pulse is active or paused.
struct TourSpotlight: View, Animatable {
    nonisolated var hole: CGRect
    nonisolated var radius: CGFloat
    nonisolated var dim: CGFloat
    let dark: Bool
    let focus: Color
    let pulsing: Bool
    let serial: Int
    @State private var pulseStart = Date()

    nonisolated var animatableData: AnimatablePair<CGRect.AnimatableData, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(hole.animatableData, AnimatablePair(radius, dim)) }
        set {
            hole.animatableData = newValue.first
            radius = newValue.second.first
            dim = newValue.second.second
        }
    }

    var body: some View {
        TimelineView(.animation(paused: !pulsing)) { timeline in
            Canvas { context, size in
                let geometry = TourSpotlightGeometry(hole: hole, radius: radius)
                let tint = dark ? Color.black : Color(.sRGB, red: 8 / 255, green: 16 / 255, blue: 40 / 255)
                context.fill(geometry.mask(in: CGRect(origin: .zero, size: size)), with: .color(tint.opacity(dim)), style: FillStyle(eoFill: true))
                guard geometry.hasHole else { return }
                context.stroke(geometry.contour(outset: 3), with: .color(focus), lineWidth: 3)
                context.stroke(geometry.contour(outset: 0.75), with: .color(.white.opacity(dark ? 0.7 : 0.92)), lineWidth: 1.5)
                if pulsing {
                    // The slow pulse waits one second, then repeats without changing the fixed rings.
                    let elapsed = timeline.date.timeIntervalSince(pulseStart) - 1
                    let phase = elapsed < 0 ? 1 : elapsed.truncatingRemainder(dividingBy: 2.6) / 2.6
                    let progress = BeepbarStyle.Motion.Curve.ease.value(min(phase / 0.7, 1))
                    let opacity = phase >= 0.7 ? 0 : 0.8 * (1 - progress)
                    context.stroke(geometry.contour(outset: 4, scale: 1 + 0.025 * progress),
                                   with: .color(focus.opacity(opacity)), lineWidth: 2)
                }
            }
        }
        .onChange(of: serial) { pulseStart = Date() }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct TourLayer: View {
    let state: TourState
    let size: CGSize
    let measuredSpot: CGRect?
    /// A stored copy, not read through `tour`: SwiftUI skips this body when its inputs compare equal, so a re-measure
    /// (a page settling after its entrance) must change an input.
    let targets: [TourTarget: CGRect]
    let reduceMotion: Bool
    let tour: TourController
    let authentication: WeBeepAuthenticationController
    @Environment(\.colorScheme) private var scheme

    private var step: TourStep { TourSteps.step(state.step) }
    private var phase: TourPhase { step.phases[min(state.phase, step.phases.count - 1)] }
    private var dark: Bool { scheme == .dark }
    private var menuIconFrame: CGRect { CGRect(x: size.width - 64, y: 12, width: 52, height: 26) }
    private var exampleFrame: CGRect? {
        if step.scene == .lecture || (step.scene == .course && (ShellLiveState.groups(authentication).synced.isEmpty || (step.id == "lezioni" && authentication.recordingsIfCreated?.isEnabled == false))) {
            return TourLayout.exampleFrame(in: size)
        }
        return nil
    }

    /// The real element the cut-out follows, once it is measured on screen.
    private var realHole: CGRect? {
        guard exampleFrame == nil, let target = phase.target else { return nil }
        return TourLayout.hole(for: phase, target: targets[target])
    }

    /// The example scene's frame with the design origin its coordinates are relative to.
    private var example: (frame: CGRect, design: CGPoint)? { exampleFrame.map { ($0, phase.rect.origin) } }

    private var hole: CGRect {
        let raw: CGRect
        if step.isFinale { raw = TourLayout.finaleMenu(in: size).insetBy(dx: -4, dy: -4) }
        else if step.scene.settingsSection != nil { raw = measuredSpot ?? TourLayout.settingsFrame(in: size) }
        else if let exampleFrame { raw = exampleFrame }
        else if step.scene == .menuPanel, state.phase == 0 { raw = menuIconFrame }
        else if step.scene == .menuPanel, let measuredSpot {
            raw = measuredSpot
        }
        else if !phase.hasCutOut { return .zero }
        else if let realHole { raw = realHole }
        else if phase.target != nil { return .zero }
        else { raw = TourLayout.rect(phase.rect, anchor: step.anchor, stretch: phase.stretch, in: size) }
        let clipped = raw.intersection(CGRect(origin: .zero, size: size))
        if step.scene == .menuPanel, !clipped.isNull,
           clipped.width * clipped.height < raw.width * raw.height * 0.5 { return .zero }
        return clipped.isNull ? .zero : clipped
    }

    private var slide: Animation? { reduceMotion ? nil : BeepbarStyle.Motion.ease(0.6) }
    private var usesSideGuidance: Bool { step.scene == .menuPanel || step.id == "laterale" || step.scene == .course }
    private var visibleTags: [TourTag] { step.tags.filter { tag in tag.target.map { targets[$0] != nil } ?? true } }

    var body: some View {
        let hole = hole
        ZStack(alignment: .topLeading) {
            if step.isFinale {
                let frame = TourLayout.finaleMenu(in: size)
                TourHelpMenu().offset(x: frame.minX, y: frame.minY)
            }
            if let exampleFrame {
                Group {
                    if step.scene == .lecture { TourLectureDemo() }
                    else { TourCourseDemo(materials: step.id == "materiali") }
                }
                .frame(width: exampleFrame.width, height: exampleFrame.height, alignment: .topLeading)
                // This is a separate example scene: the underlying course title must not
                // show through its surface and compete with the demonstration's own labels.
                .background(ColorToken(light: BeepbarStyle.Tokens.surface.light.with(alpha: 1),
                                       dark: BeepbarStyle.Tokens.surface.dark.with(alpha: 1)).color,
                            in: RoundedRectangle(cornerRadius: 18))
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .allowsHitTesting(false)
                .offset(x: exampleFrame.minX, y: exampleFrame.minY)
            }
            if step.scene == .menuPanel {
                menuPanelReplica
                if state.phase == 0 {
                    Image(nsImage: MenuBarIcon.image(for: .idle))
                        .foregroundStyle(BeepbarStyle.Tokens.label.color)
                        .frame(width: hole.width, height: hole.height)
                        .tourGlass(13, shadow: false)
                        .offset(x: hole.minX, y: hole.minY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            TourSpotlight(hole: hole, radius: phase.radius, dim: step.dim, dark: dark,
                          focus: BeepbarStyle.Tokens.focus.color,
                          pulsing: !reduceMotion && !state.isStatic && hole.width > 0 && hole.height > 0,
                          serial: state.serial)
                .frame(width: size.width, height: size.height)
                .animation(slide, value: state.step)
                .animation(slide, value: state.phase)
                .animation(slide, value: step.dim)
            Color.clear.contentShape(TourDimShape(hole: step.interactive ? hole : .zero, radius: phase.radius), eoFill: true).onTapGesture {}
            // Settings is its own window above this one: its labels and cursor are drawn over it (`TourSettingsAnnotations`).
            if step.scene.settingsSection == nil && !usesSideGuidance { tags }
            notification
            if step.scene.settingsSection == nil { cursor }
            guidance
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .transaction { if reduceMotion { $0.animation = nil } }
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Tour di BeepBar", "BeepBar Tour"))
        .accessibilityValue("\(TourSequence.kicker(at: state.step)): \(step.title)")
    }

    // MARK: Menu bar panel

    /// The status panel itself (same view and snapshot as the real one), at the window's top right. It appears when the
    /// script's click on the icon lands (`phase` 1), as the mockup's does.
    private var menuPanelReplica: some View {
        TourMenuPanel(authentication: authentication, maxCardsHeight: max(200, size.height - 330))
            .fixedSize()
            .frame(width: size.width - 12, height: size.height, alignment: .topTrailing)
            .offset(y: 12)
            .opacity(state.phase >= 1 ? 1 : 0)
            .animation(reduceMotion ? nil : BeepbarStyle.Motion.ease(0.28), value: state.phase)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: Tags

    private var tags: some View {
        ZStack(alignment: .topLeading) {
            ForEach(visibleTags, id: \.order) { tag in
                let origin = tagOrigin(tag)
                TourFloatingLayout(size: size, origin: origin, rightAligned: tag.side == .right) {
                    TourTagView(tag: tag, shown: state.tag >= tag.order, reduceMotion: reduceMotion)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func tagOrigin(_ tag: TourTag) -> CGPoint {
        if step.isFinale {
            let menu = TourLayout.finaleMenu(in: size)
            return CGPoint(x: menu.minX + 8, y: menu.maxY + 14)
        }
        if let target = tag.target.flatMap({ targets[$0] }) {
            if step.scene == .lecture { return CGPoint(x: target.midX - 100, y: target.minY - 34) }
            if step.scene == .news { return CGPoint(x: target.minX - TourLayout.margin, y: target.midY - 13) }
        }
        return TourLayout.tagOrigin(tag, phase: phase, hole: hole, target: tag.target.flatMap { targets[$0] },
                                    holeIsReal: realHole != nil, anchor: step.anchor, in: size, example: example)
    }

    // MARK: Notification

    private var notification: some View {
        TourNotification()
            .frame(width: size.width, alignment: .trailing)
            // The toolbar is part of the spotlight; put the notification below it.
            .offset(x: -TourLayout.margin, y: hole.maxY + TourLayout.margin)
            .opacity(state.notification ? 1 : 0)
            .offset(x: state.notification ? 0 : 408)
            .animation(reduceMotion ? nil : BeepbarStyle.Motion.springSoft(0.6), value: state.notification)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: Demo cursor

    @ViewBuilder private var cursor: some View {
        let target = state.cursorTarget.flatMap { targets[$0] }
        let design = state.cursor ?? state.cursorLast
        let point = step.scene == .menuPanel && state.cursorTarget == nil && design.y < TourLayout.designOrigin.y
            ? CGPoint(x: menuIconFrame.midX, y: menuIconFrame.midY)
            : TourLayout.cursorPoint(design: design, target: target, offset: state.cursorOffset, anchor: step.anchor, in: size, example: example)
        let visible = state.cursor != nil && !reduceMotion && (state.cursorTarget == nil || target != nil)
        TourCursor(ripple: state.ripple, isStatic: state.isStatic)
            .offset(x: point.x, y: point.y)
            .opacity(visible ? 1 : 0)
            // Animated by the script's moves only: a re-measure that nudges the target (a page settling) just snaps.
            .animation(state.snap || reduceMotion ? nil : BeepbarStyle.Motion.ease(Double(state.cursorDuration) / 1000), value: state.cursorMove)
            .animation(.easeOut(duration: 0.3), value: visible)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: Card

    private var guidance: some View {
        let spotlight = step.scene == .menuPanel ? measuredSpot : hole
        let tags = usesSideGuidance ? visibleTags : []
        let preferredY = tags.map { tag in (tag.target.flatMap { targets[$0] }?.midY ?? hole.midY) + tag.dy }
        return TourGuidanceLayout(size: size, step: step, spotlight: spotlight, example: exampleFrame, preferredY: preferredY) {
            TourCard(state: state, tour: tour, reduceMotion: reduceMotion)
            ForEach(tags, id: \.order) { tag in
                TourTagView(tag: tag, shown: state.tag >= tag.order, reduceMotion: reduceMotion,
                            sideOverride: TourLayout.guideRegion(for: step, in: size, spotlight: spotlight, example: exampleFrame).midX < (exampleFrame ?? spotlight ?? .zero).midX ? .right : .left)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : BeepbarStyle.Motion.springSoft(0.65), value: state.step)
        .transition(.opacity)
    }
}

/// Measures the translated labels and callout together so their positions stay in the free
/// space beside the real spotlight, including when a compact card needs extra lines.
private struct TourGuidanceLayout: Layout {
    let size: CGSize
    let step: TourStep
    let spotlight: CGRect?
    let example: CGRect?
    let preferredY: [CGFloat]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let card = subviews.first else { return }
        let region = TourLayout.guideRegion(for: step, in: size, spotlight: spotlight, example: example)
        let width = min(step.card.width, region.width)
        let measured = card.sizeThatFits(ProposedViewSize(width: width, height: nil))
        let labels = subviews.dropFirst()
        let onLeft = region.midX < (example ?? spotlight ?? .zero).midX
        let proposed = zip(labels, preferredY).map { label, y in
            let width = min(label.sizeThatFits(.unspecified).width, region.width)
            let measured = label.sizeThatFits(ProposedViewSize(width: width, height: nil))
            return CGRect(x: onLeft ? region.maxX - width : region.minX,
                          y: y - measured.height / 2, width: width, height: measured.height)
        }
        let frame = TourLayout.cardFrame(for: step, measuredSize: CGSize(width: width, height: measured.height), in: size,
                                         externalSpot: spotlight, example: example, labelsBottom: proposed.map(\.maxY).max())
        card.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                   proposal: ProposedViewSize(width: frame.width, height: frame.height))
        let labelRegion = CGRect(x: region.minX, y: region.minY, width: region.width, height: max(0, frame.minY - region.minY - TourLayout.margin))
        let frames = TourLayout.stackedTagFrames(proposed, in: labelRegion)
        for (label, frame) in zip(labels, frames) {
            label.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                        proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

private struct TourFloatingLayout: Layout {
    let size: CGSize
    let origin: CGPoint
    let rightAligned: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let label = subviews.first else { return }
        let measured = label.sizeThatFits(.unspecified)
        let desired = CGPoint(x: rightAligned ? origin.x - measured.width : origin.x, y: origin.y)
        let frame = TourLayout.clampedFrame(CGRect(origin: desired, size: measured), in: size)
        label.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                    proposal: ProposedViewSize(width: frame.width, height: frame.height))
    }
}

/// The Tour demonstrates an inert player with the actual production chrome. The synthetic
/// slide and its example label never touch the recording store, player or credentials.
private struct TourLectureDemo: View {
    @StateObject private var player = LecturePlayerPresentation(controller: nil, recordingID: "tour-example",
        sample: .init(state: .paused, position: 3571, duration: 5760, speed: 1.5, support: .all, audio: .on(.levelled)))

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Lezione di esempio", "Example lecture"))
                .font(BeepbarStyle.font(12, .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            Text("Gradient descent and momentum").font(BeepbarStyle.font(17, .semibold))
            ComponentLectureVideo(video: ComponentLectureSampleSlide(compact: true),
                                  controls: LecturePlayerChrome(presentation: player, hueIndex: 1, tourDemo: true))
            HStack(spacing: 12) {
                DoneCheckbox(isDone: false, label: tr("Fatta", "Done")) {}.tourTarget(.lectureDone)
                Text(tr("Fatta", "Done"))
                Spacer()
                IconButton(systemImage: "bookmark.fill", label: tr("Watchlist", "Watchlist"), isOn: true) {}.tourTarget(.lectureWatchlist)
            }.font(BeepbarStyle.font(13))
        }
        .foregroundStyle(BeepbarStyle.Tokens.label.color)
        .padding(12)
    }
}

/// First launch can have no synced courses yet. Show representative components from the
/// course pages in an explicitly labelled example rather than spotlighting an empty Home.
private struct TourCourseDemo: View {
    let materials: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Corso di esempio", "Example course")).font(BeepbarStyle.font(12, .semibold))
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            Text(materials ? tr("Materiali", "Materials") : tr("Lezioni", "Lessons"))
                .font(BeepbarStyle.font(20, .bold))
            if materials {
                ForEach(["Lecture 15 - Gradient descent.pdf", "Lab 06 - Gradient descent.ipynb", "Appunti L15.md"], id: \.self) { name in
                    HStack {
                        ComponentFileIcon(fileExtension: String(name.split(separator: ".").last ?? "pdf"))
                        Text(name).font(BeepbarStyle.font(13)).lineLimit(1)
                        Spacer()
                        IconButton(systemImage: "ellipsis", label: tr("Azioni", "Actions")) {}
                    }.padding(8)
                        .tourTarget(name.hasSuffix(".pdf") ? .materialFile : nil)
                    Divider()
                }
                HStack {
                    Image(systemName: "folder.fill").foregroundStyle(BeepbarStyle.Tokens.accent.color)
                    Text(tr("Settimana 9", "Week 9")).font(BeepbarStyle.font(13))
                    Spacer()
                }.padding(8).tourTarget(.materialFolder)
            } else {
                ComponentSegment(items: [.init(id: "todo", title: tr("Da fare", "To do")),
                                         .init(id: "all", title: tr("Tutte", "All"))], selection: .constant("todo"))
                    .tourTarget(.lessonFilter)
                ForEach(Array(["Gradient descent and momentum", "Adam and adaptive methods", "Neural networks"].enumerated()), id: \.offset) { index, title in
                    CourseLessonRow(model: CourseLessonRowModel(id: "tour-\(index)", title: title,
                        subtitle: tr("Lezione registrata", "Recorded lecture"), hueIndex: 1, progress: index == 0 ? 0.6 : nil,
                        meta: "96 min", isInWatchlist: index == 0), tourMarks: index == 0)
                }
            }
            Spacer(minLength: 0)
        }.foregroundStyle(BeepbarStyle.Tokens.label.color).padding(16)
    }
}

/// The Tour's labels and demo cursor over the real Settings window. Hosted by a click-through panel that is a
/// child of that window (`ShellTourDriver`); everything is positioned from the measured elements, in the window's
/// own coordinates (the main window's measurements minus the Settings window's origin).
private struct TourSettingsAnnotations: View {
    @ObservedObject var tour: TourController

    var body: some View {
        GeometryReader { proxy in
            if let state = tour.state, let spot = tour.measuredSpot, TourSteps.step(state.step).scene.settingsSection != nil {
                let step = TourSteps.step(state.step)
                let reduce = tour.reduceMotion
                ZStack(alignment: .topLeading) {
                    ForEach(Array(step.tags.enumerated()), id: \.offset) { _, tag in
                        if let target = tag.target.flatMap({ tour.targets[$0] }) {
                            let origin = CGPoint(x: target.minX - spot.minX, y: target.minY - spot.minY - 30)
                            TourFloatingLayout(size: proxy.size, origin: origin, rightAligned: false) {
                                TourTagView(tag: tag, shown: state.tag >= tag.order, reduceMotion: reduce)
                            }
                        }
                    }
                    cursor(state, spot: spot, reduce: reduce)
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func cursor(_ state: TourState, spot: CGRect, reduce: Bool) -> some View {
        if let target = state.cursorTarget.flatMap({ tour.targets[$0] }) {
            let point = CGPoint(x: target.midX - spot.minX + state.cursorOffset.x, y: target.midY - spot.minY + state.cursorOffset.y)
            let visible = state.cursor != nil && !reduce
            TourCursor(ripple: state.ripple, isStatic: state.isStatic)
                .offset(x: point.x, y: point.y)
                .opacity(visible ? 1 : 0)
                .animation(state.snap || reduce ? nil : BeepbarStyle.Motion.ease(Double(state.cursorDuration) / 1000), value: state.cursorMove)
                .animation(.easeOut(duration: 0.3), value: visible)
        }
    }
}

/// The Aiuto menu as the finale draws it: the menu bar is outside the window, so the first item is shown highlighted here.
private struct TourHelpMenu: View {
    private struct Row: Identifiable { let id: Int; let title: String; let shortcut: String?; let highlighted: Bool }
    private var rows: [Row?] {
        [Row(id: 0, title: tr("Tour di BeepBar", "BeepBar Tour"), shortcut: nil, highlighted: true),
         Row(id: 1, title: tr("Scorciatoie da tastiera", "Keyboard Shortcuts"), shortcut: "⌘/", highlighted: false),
         Row(id: 2, title: tr("Cosa può fare BeepBar", "What BeepBar Can Do"), shortcut: nil, highlighted: false), nil,
         Row(id: 3, title: tr("Novità di questa versione", "What's New in This Version"), shortcut: nil, highlighted: false),
         Row(id: 4, title: tr("Informativa sulla privacy", "Privacy Notice"), shortcut: nil, highlighted: false),
         Row(id: 5, title: tr("Segnala un problema…", "Report a Problem…"), shortcut: nil, highlighted: false)]
    }
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                if let row {
                    HStack {
                        Text(row.title).font(BeepbarStyle.font(13, row.highlighted ? .semibold : .regular))
                        Spacer(minLength: 12)
                        if let key = row.shortcut { Text(key).font(BeepbarStyle.font(13)).foregroundStyle(BeepbarStyle.Tokens.secondary.color) }
                    }
                    .foregroundStyle(row.highlighted ? Color.white : BeepbarStyle.Tokens.label.color)
                    .padding(.horizontal, 12).frame(height: 24)
                    .background(row.highlighted ? BeepbarStyle.Tokens.new.color : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5).padding(.vertical, 5.5).padding(.horizontal, 6)
                }
            }
        }
        .padding(6)
        .frame(width: 236)
        .tourGlass(10, shadow: true)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Pieces

/// `.lgm`: translucent glass fill over a material, the hairline rim and the long soft shadow.
private extension View {
    func tourGlass(_ radius: CGFloat, shadow: Bool = true) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(ComponentTokens.glassMenu.color, in: shape)
            .background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(BeepbarStyle.Tokens.rim.color, lineWidth: 0.5))
            .shadow(color: .black.opacity(shadow ? 0.36 : 0), radius: 22, y: 18)
    }
}

private struct TourTagView: View {
    let tag: TourTag
    let shown: Bool
    let reduceMotion: Bool
    var sideOverride: TourTagSide? = nil
    private var side: TourTagSide { sideOverride ?? tag.side }
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(tag.title)
            .font(BeepbarStyle.font(12, .semibold))
            .foregroundStyle(BeepbarStyle.Tokens.label.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .frame(minHeight: 26)
            .background(ComponentTokens.glassMenu.color, in: Capsule())
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(BeepbarStyle.Tokens.rim.color, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 9, y: 8)
            .overlay(alignment: side == .right ? .trailing : .leading) { thread }
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : 0.9, anchor: side == .right ? .trailing : .leading)
            .animation(reduceMotion ? .linear(duration: 0.2) : BeepbarStyle.Motion.spring(0.4), value: shown)
    }

    /// `.tr-tag.r::after` / `::before`: a 14 pt line leaving the label and a 5 pt dot on the target.
    @ViewBuilder private var thread: some View {
        if side != .neutral {
            let sign: CGFloat = side == .right ? 1 : -1
            let label = BeepbarStyle.Tokens.label.color
            ZStack {
                Rectangle().fill(label.opacity(0.6)).frame(width: 14, height: 1.5).offset(x: sign * 7)
                Circle().fill(label.opacity(0.8)).frame(width: 5, height: 5).offset(x: sign * 15.5)
            }
            .frame(width: 0, height: 0)
        }
    }
}

private struct TourNotification: View {
    var body: some View {
        HStack(spacing: 12) {
            ComponentBrandTile(small: true).scaleEffect(38.0 / 24).frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 0) {
                Text("BeepBar").font(BeepbarStyle.font(13, .bold))
                Text(tr("Nuovo materiale · NAML", "New material · NAML")).font(BeepbarStyle.font(12.5))
                Text("Lecture 24 - Graph neural networks.pdf").font(BeepbarStyle.font(12)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
            }
            .foregroundStyle(BeepbarStyle.Tokens.label.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(tr("ora", "now")).font(BeepbarStyle.font(11)).foregroundStyle(BeepbarStyle.Tokens.tertiary.color).alignmentGuide(VerticalAlignment.center) { $0[.top] - 8 }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(width: 340)
        .tourGlass(20)
    }
}

/// The demo pointer and its ripple. The ripple replays on every `ripple` change; `isStatic` draws the resting ring.
private struct TourCursor: View {
    let ripple: Int
    let isStatic: Bool
    @State private var progress: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topLeading) {
            ripple_
            TourPointer().frame(width: 22, height: 30).offset(x: -1, y: -1).shadow(color: .black.opacity(0.35), radius: 2, y: 3)
        }
        .frame(width: 22, height: 30, alignment: .topLeading)
        .onChange(of: ripple) {
            progress = 0
            withAnimation(BeepbarStyle.Motion.ease(0.6)) { progress = 1 }
        }
    }

    private var ripple_: some View {
        let label: Color = BeepbarStyle.Tokens.label.color
        // Typed one by one: inferred inside the modifier chain they took the type checker 2.5 s (#954).
        let fill: Color = isStatic ? Color.white.opacity(0.35) : Color.clear
        let scale: CGFloat = isStatic ? 0.9 : 0.3 + 1.2 * progress
        let fading: CGFloat = ripple == 0 ? 0 : 0.9 * (1 - progress)
        let opacity: Double = isStatic ? 0.7 : Double(fading)
        return Circle()
            .strokeBorder(label, lineWidth: 2)
            .background(Circle().fill(fill))
            .frame(width: 30, height: 30)
            .scaleEffect(scale)
            .opacity(opacity)
            .offset(x: -15, y: -15)
    }
}

private struct TourPointer: View {
    var body: some View {
        // The mockup's 16 × 22 arrow, scaled to the 22 × 30 box.
        Canvas { context, size in
            let k = size.width / 16
            var path = Path()
            path.move(to: CGPoint(x: 1.5 * k, y: 1.2 * k))
            path.addLine(to: CGPoint(x: 1.5 * k, y: 18.4 * k))
            path.addLine(to: CGPoint(x: 5.7 * k, y: 14.5 * k))
            path.addLine(to: CGPoint(x: 8.6 * k, y: 21.1 * k))
            path.addLine(to: CGPoint(x: 11.2 * k, y: 20 * k))
            path.addLine(to: CGPoint(x: 8.4 * k, y: 13.6 * k))
            path.addLine(to: CGPoint(x: 14 * k, y: 13.4 * k))
            path.closeSubpath()
            context.fill(path, with: .color(.white))
            context.stroke(path, with: .color(Color(.sRGB, red: 17 / 255, green: 17 / 255, blue: 17 / 255)), style: StrokeStyle(lineWidth: 1.3 * k, lineJoin: .round))
        }
    }
}

// MARK: - The card

private struct TourCard: View {
    let state: TourState
    let tour: TourController
    let reduceMotion: Bool

    private var step: TourStep { TourSteps.step(state.step) }

    var body: some View {
        Group {
            if step.isWelcome { welcome } else if step.isFinale { finale } else { numbered }
        }
        .padding(.top, big ? 26 : 16).padding(.bottom, big ? 20 : 14).padding(.horizontal, big ? 28 : 18)
        .frame(maxWidth: .infinity)
        .tourGlass(big ? 26 : 22)
        .id(state.serial)
        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .identity))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var big: Bool { step.isWelcome || step.isFinale }

    private func title(_ size: CGFloat, _ line: CGFloat) -> some View {
        Text(step.title).font(BeepbarStyle.font(size, .semibold)).tracking(size == 17 ? -0.19 : -0.24)
            .foregroundStyle(BeepbarStyle.Tokens.label.color).lineSpacing(line - size * 1.2).accessibilityAddTraits(.isHeader)
    }

    private func bodyText(_ size: CGFloat, _ line: CGFloat) -> some View {
        Text(step.body).font(BeepbarStyle.font(size)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            .lineSpacing(max(0, line - size * 1.2)).fixedSize(horizontal: false, vertical: true)
    }

    private var nextButton: some View {
        Button { tour.next() } label: {
            HStack(spacing: 6) {
                Text(TourSequence.nextLabel(at: state.step))
                Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold))
            }
        }
        .buttonStyle(BeepbarButtonStyle(kind: .primary))
        .keyboardShortcut(.defaultAction)
    }

    private var skipLabel: String { tr("Salta", "Skip") }

    // Welcome

    private var welcome: some View {
        VStack(spacing: 10) {
            ComponentBrandTile().padding(.bottom, 4)
            title(22, 28)
            bodyText(14, 20).multilineTextAlignment(.center).frame(maxWidth: 340)
            HStack(spacing: 10) {
                Button(skipLabel) { tour.end() }.buttonStyle(BeepbarButtonStyle(kind: .ghost))
                nextButton
            }
            .padding(.top, 10)
            HStack(spacing: 4) {
                ComponentKeycaps(keys: ["←"]); ComponentKeycaps(keys: ["→"])
                Text(tr("per muoverti · ", "to move · ")).font(BeepbarStyle.font(11.5)).foregroundStyle(BeepbarStyle.Tokens.tertiary.color)
                ComponentKeycaps(keys: ["esc"])
                Text(tr("per uscire", "to leave")).font(BeepbarStyle.font(11.5)).foregroundStyle(BeepbarStyle.Tokens.tertiary.color)
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
    }

    // Numbered steps

    private var numbered: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(TourSequence.kicker(at: state.step).uppercased()).font(BeepbarStyle.font(11, .semibold)).tracking(0.55)
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                Spacer(minLength: 0)
                Button(skipLabel) { tour.end() }.buttonStyle(TourSkipStyle())
            }
            .frame(height: 18)
            title(17, 22)
            bodyText(13, 18)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    TourDots(index: state.step).fixedSize()
                    Spacer(minLength: 0)
                    navigationButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    TourDots(index: state.step)
                    navigationButtons.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var navigationButtons: some View {
        HStack(spacing: 6) {
            if TourSequence.canGoBack(from: state.step) {
                Button(tr("Indietro", "Back")) { tour.back() }.buttonStyle(BeepbarButtonStyle(kind: .ghost))
            }
            nextButton
        }.fixedSize(horizontal: true, vertical: false)
    }

    // Finale

    private var finale: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(BeepbarStyle.Tokens.okBackground.color)
                    CheckmarkShape().stroke(BeepbarStyle.Tokens.okInk.color, style: StrokeStyle(lineWidth: 2.8 / 24 * 20, lineCap: .round, lineJoin: .round)).frame(width: 20, height: 20)
                }
                .frame(width: 34, height: 34)
                title(22, 28)
            }
            bodyText(14, 20).multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(TourSteps.finaleRows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 12) {
                        ComponentKeycaps(keys: row.keys).frame(minWidth: 128, alignment: .leading)
                        Text(row.label).font(BeepbarStyle.font(13)).foregroundStyle(BeepbarStyle.Tokens.label.color)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(BeepbarStyle.Tokens.fill.color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.top, 4)
            Button { tour.next() } label: { Text(tr("Inizia", "Let's go")) }
                .buttonStyle(BeepbarButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction).padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct TourDots: View {
    let index: Int
    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(TourSequence.dots(at: index).enumerated()), id: \.offset) { _, dot in
                Capsule()
                    .fill(dot == .current ? BeepbarStyle.Tokens.accent.color : BeepbarStyle.Tokens.label.color)
                    .opacity(dot == .current ? 1 : (dot == .past ? 0.5 : 0.16))
                    .frame(width: dot == .current ? 18 : 6, height: 6)
            }
        }
        .animation(BeepbarStyle.Motion.spring(0.4), value: index)
        .accessibilityHidden(true)
    }
}

private struct TourSkipStyle: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(BeepbarStyle.font(12, .medium))
            .foregroundStyle((hovered ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.secondary).color)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(hovered ? BeepbarStyle.Tokens.fill2.color : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .padding(.trailing, -8)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .onHover { hovered = $0 }
    }
}


/// The menu bar panel as the tour shows it: the real `MenuPanelView`, filled once when the step appears (a snapshot
/// per frame would redo the work for nothing). The screenshot harness fills it with the boards' sample data.
private struct TourMenuPanel: View {
    let authentication: WeBeepAuthenticationController
    let maxCardsHeight: CGFloat
    @State private var snapshot: MenuPanelSnapshot?

    var body: some View {
        MenuPanelView(snapshot: snapshot ?? authentication.menuBarSnapshot.panel, dispatch: { _ in },
                      maxCardsHeight: maxCardsHeight, artwork: authentication.courseArtwork)
            .task {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--shell-preview") {
                    snapshot = MenuPanelPreview.snapshot(authentication, state: .ok)
                    return
                }
                #endif
                snapshot = authentication.menuBarSnapshot.panel
            }
    }
}
