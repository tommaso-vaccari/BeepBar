import AppKit
import SwiftUI
import BeepbarCore

// First-launch Tour (15 Dec mockup, "Tour al primo avvio" in `app.css`, overlay markup in `Prototipo.dc.html`):
// a dim over the real window with a cut-out that slides from target to target, a glass callout card with
// dots, labels with a thread to their target, a scripted demo cursor with a ripple, and the step 6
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
    /// Step 1 follows the actual menu panel when it is open.
    @Published private(set) var measuredSpot: CGRect?

    // The host creates the driver when mounted. Retain it until that host detaches.
    private(set) var driver: (any TourSceneDriving)?
    weak var menuPanel: MenuPanelController?
    private var pendingScene: TourScene?
    private var tasks: [Task<Void, Never>] = []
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
        cancelScript()
        measuredSpot = nil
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
        cancelScript()
        measuredSpot = nil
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
        if scene == .menuPanel {
            measure(scene)
        }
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
        measuredSpot = driver?.externalSpot(for: scene)
        tasks.append(Task { @MainActor [weak self, sleep] in
            // Allow the external window's entrance/layout to finish; never poll at rest.
            try? await sleep(.milliseconds(300))
            guard !Task.isCancelled, let self,
                  self.state.map({ TourSteps.step($0.step).scene }) == scene else { return }
            self.measuredSpot = self.driver?.externalSpot(for: scene)
        })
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

/// Drives the real window and the menu panel; the Appearance step is hosted in the overlay.
@MainActor final class ShellTourDriver: TourSceneDriving {
    private weak var authentication: WeBeepAuthenticationController?
    private let router: ShellRouter
    private weak var menuPanel: MenuPanelController?

    init(authentication: WeBeepAuthenticationController, router: ShellRouter, menuPanel: MenuPanelController? = nil) {
        self.authentication = authentication
        self.router = router
        self.menuPanel = menuPanel
    }

    func show(_ scene: TourScene) {
        if scene != .settingsLook { demoPalette(false) }
        if scene != .menuPanel { menuPanel?.closeForTour() }
        switch scene {
        case .home, .helpMenu: router.go(.home)
        case .menuPanel:
            router.go(.home)
            menuPanel?.showForTour()
        case .news: router.go(.news)
        // The lecture page would start playback, so the player step keeps the course page behind it.
        case .course, .lecture:
            if let authentication, let first = ShellLiveState.groups(authentication).synced.first { router.go(.course(first.id)) } else { router.go(.home) }
        case .settingsLook:
            // The live Appearance controls are hosted by the Tour in the main window.
            // A second Settings window could cover the callout on compact displays.
            break
        }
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
        let frame: CGRect?
        switch scene {
        case .menuPanel: frame = menuPanel?.tourFrame
        default: return nil
        }
        guard let frame, let main = NSApp.windows.first(where: { $0 is ConfigurationWindow }) else { return nil }
        let m = main.frame
        return CGRect(x: frame.minX - m.minX, y: m.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    func finish() {
        menuPanel?.closeForTour()
        demoPalette(false)
        router.go(.home)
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
            .overlay {
                if !authentication.needsOnboarding {
                    TourOverlayView(tour: tour, authentication: authentication).ignoresSafeArea()
                }
            }
            // The host is outside the shell's palette/language identity. Changing a palette
            // during the Tour must not destroy the scene driver or mark the Tour as finished.
            .task(id: authentication.needsOnboarding) {
                guard !authentication.needsOnboarding else { tour.detach(); return }
                tour.attach(ShellTourDriver(authentication: authentication, router: router, menuPanel: tour.menuPanel))
                guard Self.isDue(authentication, tour: tour) else { return }
                await tour.waitForWelcomeAnimation()
                guard !Task.isCancelled, Self.isDue(authentication, tour: tour) else { return }
                tour.start()
            }
            .onDisappear { tour.detach() }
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
                TourLayer(state: state, size: proxy.size, measuredSpot: tour.measuredSpot, reduceMotion: reduceMotion || tour.reduceMotion, tour: tour, authentication: authentication)
            }
            .transition(.opacity)
        }
    }
}

/// The animated shape of the dim: the window minus the rounded cut-out.
private struct TourDimShape: Shape {
    var hole: CGRect
    var radius: CGFloat

    var animatableData: AnimatablePair<CGRect.AnimatableData, CGFloat> {
        get { AnimatablePair(hole.animatableData, radius) }
        set { hole.animatableData = newValue.first; radius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect.insetBy(dx: -4000, dy: -4000))
        path.addRoundedRect(in: hole, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        return path
    }
}

private struct TourLayer: View {
    let state: TourState
    let size: CGSize
    let measuredSpot: CGRect?
    let reduceMotion: Bool
    let tour: TourController
    let authentication: WeBeepAuthenticationController
    @Environment(\.colorScheme) private var scheme

    private var step: TourStep { TourSteps.step(state.step) }
    private var phase: TourPhase { step.phases[min(state.phase, step.phases.count - 1)] }
    private var dark: Bool { scheme == .dark }
    private var exampleFrame: CGRect? {
        if step.scene == .lecture || (step.scene == .course && ShellLiveState.groups(authentication).synced.isEmpty) {
            return TourLayout.exampleFrame(in: size)
        }
        return nil
    }

    private var hole: CGRect {
        let raw: CGRect
        if step.isFinale { raw = TourLayout.finaleMenu(in: size).insetBy(dx: -4, dy: -4) }
        else if step.scene == .settingsLook { raw = TourLayout.settingsFrame(in: size) }
        else if let exampleFrame { raw = exampleFrame }
        else if step.scene == .menuPanel, let measuredSpot {
            raw = measuredSpot
        }
        else if !phase.hasCutOut { return .zero }
        else { raw = TourLayout.rect(phase.rect, anchor: step.anchor, stretch: phase.stretch, in: size) }
        let clipped = raw.intersection(CGRect(origin: .zero, size: size))
        if step.scene == .menuPanel, !clipped.isNull,
           clipped.width * clipped.height < raw.width * raw.height * 0.5 { return .zero }
        return clipped.isNull ? .zero : clipped
    }

    private var slide: Animation? { reduceMotion ? nil : BeepbarStyle.Motion.ease(0.6) }

    var body: some View {
        let hole = hole
        ZStack(alignment: .topLeading) {
            if step.isFinale {
                let frame = TourLayout.finaleMenu(in: size)
                TourHelpMenu().offset(x: frame.minX, y: frame.minY)
            }
            if step.scene == .settingsLook {
                TourSettingsDemo(authentication: authentication, frame: TourLayout.settingsFrame(in: size))
            }
            if let exampleFrame {
                Group {
                    if step.scene == .lecture { TourLectureDemo() }
                    else { TourCourseDemo(materials: state.step == 4) }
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
            // The dim and its click blocker: clicks go through the cut-out only where the step is interactive.
            TourDimShape(hole: hole, radius: phase.radius)
                .fill(dark ? Color.black.opacity(step.dim) : Color(.sRGB, red: 8 / 255, green: 16 / 255, blue: 40 / 255, opacity: step.dim), style: FillStyle(eoFill: true))
                .animation(slide, value: hole)
                .animation(slide, value: step.dim)
            Color.clear.contentShape(TourDimShape(hole: step.interactive ? hole : .zero, radius: phase.radius), eoFill: true).onTapGesture {}
            if hole.width > 0, hole.height > 0 { spotlightRings(hole) }
            tags
            notification
            cursor
            card
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .transaction { if reduceMotion { $0.animation = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Tour di BeepBar", "BeepBar Tour"))
        .accessibilityValue(tr("Passo \(state.step) di 7: \(step.title)", "Step \(state.step) of 7: \(step.title)"))
    }

    // MARK: Cut-out

    /// `0 0 0 1.5px rgba(255,255,255,.92), 0 0 0 4.5px var(--focus)` around the cut-out, and the slow pulse.
    private func spotlightRings(_ hole: CGRect) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: phase.radius + 3, style: .continuous)
                .strokeBorder(BeepbarStyle.Tokens.focus.color, lineWidth: 3)
                .frame(width: hole.width + 9, height: hole.height + 9)
                .offset(x: hole.minX - 4.5, y: hole.minY - 4.5)
            RoundedRectangle(cornerRadius: phase.radius + 1.5, style: .continuous)
                .strokeBorder(Color.white.opacity(dark ? 0.7 : 0.92), lineWidth: 1.5)
                .frame(width: hole.width + 3, height: hole.height + 3)
                .offset(x: hole.minX - 1.5, y: hole.minY - 1.5)
            if !reduceMotion && !state.isStatic { TourPulse(radius: phase.radius, hole: hole).id(state.serial) }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .animation(slide, value: hole)
        .allowsHitTesting(false)
    }

    // MARK: Tags

    private var tags: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(step.tags.enumerated()), id: \.offset) { _, tag in
                let origin = tagOrigin(tag)
                TourFloatingLayout(size: size, origin: origin, rightAligned: tag.side == .right) {
                    TourTagView(tag: displayTag(tag), shown: state.tag >= tag.order, reduceMotion: reduceMotion)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func displayTag(_ tag: TourTag) -> TourTag {
        guard step.scene == .menuPanel else { return tag }
        // The real panel may lie outside the window. The companion labels belong in the
        // callout rather than pretending their thread can reach another AppKit window.
        return TourTag(x: tag.x, y: tag.y, title: tag.title, side: .neutral, order: tag.order)
    }

    private func tagOrigin(_ tag: TourTag) -> CGPoint {
        if step.isFinale {
            let menu = TourLayout.finaleMenu(in: size)
            return CGPoint(x: menu.minX + 8, y: menu.maxY + 14)
        }
        if step.scene == .menuPanel {
            return CGPoint(x: TourLayout.menuGuideX(in: size, externalSpot: measuredSpot) + 340,
                           y: 22 + CGFloat(tag.order - 1) * 38)
        }
        if step.scene == .settingsLook {
            let frame = TourLayout.settingsFrame(in: size)
            return CGPoint(x: frame.minX + 12, y: frame.minY + frame.height * CGFloat(tag.order) / 4)
        }
        return TourLayout.point(CGPoint(x: tag.x, y: tag.y - 13), anchor: step.anchor, in: size)
    }

    // MARK: Notification (step 6)

    private var notification: some View {
        TourNotification()
            .frame(width: size.width, alignment: .trailing)
            .padding(.trailing, 16)
            .offset(y: 8)
            .opacity(state.notification ? 1 : 0)
            .offset(x: state.notification ? 0 : 408)
            .animation(reduceMotion ? nil : BeepbarStyle.Motion.springSoft(0.6), value: state.notification)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: Demo cursor

    @ViewBuilder private var cursor: some View {
        let point = TourLayout.point(state.cursor ?? state.cursorLast, anchor: step.anchor, in: size)
        let visible = state.cursor != nil && !reduceMotion
        TourCursor(ripple: state.ripple, isStatic: state.isStatic)
            .offset(x: point.x, y: point.y)
            .opacity(visible ? 1 : 0)
            .animation(state.snap || reduceMotion ? nil : BeepbarStyle.Motion.ease(Double(state.cursorDuration) / 1000), value: point)
            .animation(.easeOut(duration: 0.3), value: visible)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: Card

    private var card: some View {
        TourCalloutLayout(size: size, step: step, externalSpot: measuredSpot, example: exampleFrame) {
            TourCard(state: state, tour: tour, reduceMotion: reduceMotion)
        }
        .animation(reduceMotion ? nil : BeepbarStyle.Motion.springSoft(0.65), value: state.step)
        .transition(.opacity)
    }
}

/// Measures the actual SwiftUI content before placing it, including translated text and
/// longer labels. A full-size layout layer proposes only the card's natural width to it.
private struct TourCalloutLayout: Layout {
    let size: CGSize
    let step: TourStep
    let externalSpot: CGRect?
    let example: CGRect?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let card = subviews.first else { return }
        let width = min(step.card.width, max(0, size.width - 2 * TourLayout.margin))
        let measured = card.sizeThatFits(ProposedViewSize(width: width, height: nil))
        let frame = TourLayout.cardFrame(for: step, measuredSize: CGSize(width: width, height: measured.height), in: size, externalSpot: externalSpot, example: example)
        card.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                   proposal: ProposedViewSize(width: frame.width, height: frame.height))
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
                                  controls: LecturePlayerChrome(presentation: player, hueIndex: 1))
            HStack(spacing: 12) {
                DoneCheckbox(isDone: false, label: tr("Fatta", "Done")) {}
                Text(tr("Fatta", "Done"))
                Spacer()
                IconButton(systemImage: "bookmark.fill", label: tr("Watchlist", "Watchlist"), isOn: true) {}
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
                    Divider()
                }
            } else {
                ForEach(Array(["Gradient descent and momentum", "Adam and adaptive methods", "Neural networks"].enumerated()), id: \.offset) { index, title in
                    CourseLessonRow(model: CourseLessonRowModel(id: "tour-\(index)", title: title,
                        subtitle: tr("Lezione registrata", "Recorded lecture"), hueIndex: 1, meta: "96 min", isInWatchlist: index == 0))
                }
            }
            Spacer(minLength: 0)
        }.foregroundStyle(BeepbarStyle.Tokens.label.color).padding(16)
    }
}

/// The same live Settings screen as the separate window, embedded for this one step so
/// a floating window can never obscure the Tour's controls. A smaller area scrolls.
private struct TourSettingsDemo: View {
    let authentication: WeBeepAuthenticationController
    let frame: CGRect
    @StateObject private var model: SettingsScreenModel

    init(authentication: WeBeepAuthenticationController, frame: CGRect) {
        self.authentication = authentication
        self.frame = frame
        let model = SettingsScreenModel()
        model.tab = .look
        model.lockedHeight = max(0, frame.height / max(0.01, frame.width / SettingsScreen.width) - 12)
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        let scale = max(0.01, frame.width / SettingsScreen.width)
        let height = max(0, frame.height / scale - 12)
        SettingsScreen(authentication: authentication, model: model)
            .frame(width: SettingsScreen.width, height: height)
            .padding(.top, 12)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
            .clipped()
            .offset(x: frame.minX, y: frame.minY)
            .onChange(of: height, initial: true) { _, height in model.lockedHeight = height }
            .onChange(of: model.tab) { _, _ in model.lockedHeight = height }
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

private struct TourPulse: View {
    let radius: CGFloat
    let hole: CGRect
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation) { timeline in
            // `tr-pulse 2.6s var(--ease) 1s infinite`: 0% .8 / scale 1, 70% and 100% 0 / scale 1.025.
            let elapsed = timeline.date.timeIntervalSince(start) - 1
            let phase = elapsed < 0 ? 1 : (elapsed.truncatingRemainder(dividingBy: 2.6)) / 2.6
            let k = BeepbarStyle.Motion.Curve.ease.value(min(phase / 0.7, 1))
            RoundedRectangle(cornerRadius: radius + 5, style: .continuous)
                .strokeBorder(BeepbarStyle.Tokens.focus.color, lineWidth: 2)
                .frame(width: hole.width + 10, height: hole.height + 10)
                .scaleEffect(1 + 0.025 * k)
                .opacity(phase >= 0.7 ? 0 : 0.8 * (1 - k))
                .offset(x: hole.minX - 5, y: hole.minY - 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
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
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(tag.title)
            .font(BeepbarStyle.font(12, .semibold))
            .foregroundStyle(BeepbarStyle.Tokens.label.color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(ComponentTokens.glassMenu.color, in: Capsule())
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(BeepbarStyle.Tokens.rim.color, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 9, y: 8)
            .overlay(alignment: tag.side == .right ? .trailing : .leading) { thread }
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : 0.9, anchor: tag.side == .right ? .trailing : .leading)
            .animation(reduceMotion ? .linear(duration: 0.2) : BeepbarStyle.Motion.spring(0.4), value: shown)
    }

    /// `.tr-tag.r::after` / `::before`: a 14 pt line leaving the label and a 5 pt dot on the target.
    @ViewBuilder private var thread: some View {
        if tag.side != .neutral {
            let sign: CGFloat = tag.side == .right ? 1 : -1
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
        let label = BeepbarStyle.Tokens.label.color
        return Circle()
            .strokeBorder(label, lineWidth: 2)
            .background(Circle().fill(isStatic ? Color.white.opacity(0.35) : .clear))
            .frame(width: 30, height: 30)
            .scaleEffect(isStatic ? 0.9 : 0.3 + 1.2 * progress)
            .opacity(isStatic ? 0.7 : (ripple == 0 ? 0 : 0.9 * (1 - progress)))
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

    // Steps 1 to 7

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
            HStack(spacing: 6) {
                TourDots(index: state.step)
                Spacer(minLength: 0)
                if TourSequence.canGoBack(from: state.step) {
                    Button(tr("Indietro", "Back")) { tour.back() }.buttonStyle(BeepbarButtonStyle(kind: .ghost))
                }
                nextButton
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
