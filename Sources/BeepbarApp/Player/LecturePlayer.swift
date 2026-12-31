import AppKit
import AVFoundation
import Combine
import SwiftUI
import BeepbarCore

/// AVFoundation observation lease. removeTimeObserver is thread-safe and must use the exact
/// issuing player. RAII also covers teardown without a SwiftUI onDisappear callback.
final class LectureTimeObservation: @unchecked Sendable {
    private let player: AVPlayer
    private let token: Any
    init(player: AVPlayer, update: @escaping @Sendable (CMTime) -> Void) {
        self.player = player
        token = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main, using: update)
    }
    deinit { player.removeTimeObserver(token) }
}

/// Observable presentation of today's controller. It never replaces checkpoint/progress
/// callbacks, starts playback, changes audio routing, or persists a value. Observation exists
/// only while the page is visible; a stale page cannot control the next lecture (#341).
@MainActor final class LecturePlayerPresentation: ObservableObject {
    struct Snapshot: Equatable {
        var state: LectureControlPolicy.State = .signedOut
        var position: TimeInterval? = nil
        var duration: TimeInterval? = nil
        var speed: Float = 1
        var support = RateSupport.unknown
        var audio: AudioEnhancementState? = nil
        var problem: String? = nil
        var muted = false
    }
    @Published private(set) var snapshot: Snapshot
#if DEBUG
    /// In-memory dispatch observer for hosted proving tests; never set by a live route.
    var onSampleAction: ((LecturePlayerAction) -> Void)?
#endif
    private weak var controller: RecordingPlayerController?
    private let recordingID: String
    private var observedPlayer: AVPlayer?
    private var timeObservation: LectureTimeObservation?
    private var observations: [NSKeyValueObservation] = []
    private var audioObservation: AnyCancellable?
    private var itemObservations: [NSKeyValueObservation] = []
    private var serial = 0

    init(controller: RecordingPlayerController?, recordingID: String, sample: Snapshot? = nil) {
        self.controller = controller
        self.recordingID = recordingID
        snapshot = sample ?? Snapshot()
    }

    /// Idempotent across body updates. Player replacement reconnects observation, while item
    /// replacement (stream recovery) stays on the same player and the same observer.
    func start() {
        guard let controller else { return }
        guard controller.recordingID == recordingID else { refresh(); return }
        guard let player = controller.player else { stop(); refresh(); return }
        if observedPlayer === player { refresh(); return }
        stop()
        observedPlayer = player
        let token = serial
        audioObservation = controller.$audioState.sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.serial == token else { return }
                self.refresh()
            }
        }
        observations = [player.observe(\.rate, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.serial == token else { return }
                self.refresh()
            }
        }, player.observe(\.isMuted, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.serial == token else { return }
                self.refresh()
            }
        }, player.observe(\.defaultRate, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.serial == token else { return }
                self.refresh()
            }
        }, player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.serial == token else { return }
                self.observeItem(token: token)
                self.refresh()
            }
        }]
        if let window = controller.window {
            observations.append(window.observe(\.subtitle, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.serial == token else { return }
                    self.refresh()
                }
            })
        }
        observeItem(token: token)
        refresh()
    }

    /// Removing the token from the same player that issued it avoids both retained tasks and
    /// AVFoundation's exception after a stream/player replacement.
    func stop() {
        serial &+= 1
        observations.removeAll()
        audioObservation = nil
        itemObservations.removeAll()
        timeObservation = nil
        observedPlayer = nil
    }

    /// Readiness can change while paused, when no periodic time callback is due.
    private func observeItem(token: Int) {
        guard let item = observedPlayer?.currentItem else { itemObservations.removeAll(); return }
        let refresh: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.serial == token else { return }
                self.refresh()
            }
        }
        itemObservations = [item.observe(\.status, options: [.new]) { _, _ in refresh() },
                            item.observe(\.canPlayFastForward, options: [.new]) { _, _ in refresh() },
                            item.observe(\.canPlaySlowForward, options: [.new]) { _, _ in refresh() }]
    }

    func refresh() {
        guard let controller else { return } // DEBUG sample has no live player.
        guard controller.recordingID == recordingID, let player = controller.player else {
            stop()
            if snapshot != Snapshot() { snapshot = Snapshot() }
            return
        }
        let state: LectureControlPolicy.State
        if player.currentItem?.status == .failed { state = .failed }
        else if player.currentItem?.status != .readyToPlay { state = .loading }
        else { state = controller.isPlaying ? .playing : .paused }
        // A paused page needs KVO only; no periodic clock survives pause or teardown.
        if state == .playing, timeObservation == nil {
            let token = serial
            timeObservation = LectureTimeObservation(player: player) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.serial == token else { return }
                    self.refresh()
                }
            }
        } else if state != .playing { timeObservation = nil }
        let duration = player.currentItem?.duration.seconds
        let new = Snapshot(state: state, position: controller.playbackPosition,
                           duration: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                           // AVKit can change defaultRate while paused before the controller
                           // adopts it; read the actual next-play rate, not its later mirror.
                           speed: player.defaultRate,
                           support: RateSupport(fastForward: player.currentItem?.canPlayFastForward == true,
                                                slowForward: player.currentItem?.canPlaySlowForward == true), audio: controller.audioState,
                           problem: controller.inlineProblemMessage, muted: player.isMuted)
        if snapshot != new { snapshot = new }
    }

    func controlsMenuChanged(_ open: Bool, dismiss: (@MainActor @Sendable () -> Void)? = nil) {
        controller?.inlineHost?.controlsOpen = open
        controller?.inlineHost?.events.dismissControls = dismiss
    }

    /// Keyboard focus is on one of the chrome's buttons: Space then presses it (#918 A10-F03).
    func controlsFocusChanged(_ focused: Bool) {
        controller?.inlineHost?.events.controlFocused = focused
    }

    func standaloneControlsNeedSpace(_ needed: Bool) {
        (controller?.window as? RecordingPlayerWindow)?.playerControlsNeedSpace = needed
    }

    /// Recheck identity and readiness at click time, rather than trusting the last drawn state.
    func perform(_ action: LecturePlayerAction) {
#if DEBUG
        if controller == nil, let onSampleAction, LectureControlPolicy.enabled(action, state: snapshot.state) {
            onSampleAction(action)
            return
        }
#endif
        refresh()
        guard let controller, controller.recordingID == recordingID,
              LectureControlPolicy.enabled(action, state: snapshot.state) else { return }
        if action == .nativeControls { controller.presentNativeVideo() }
        else { action.perform(on: controller) }
        refresh()
    }
}

/// The same chrome in the lecture page and fullscreen. Every transport button goes through
/// LecturePlayerAction; inline and fullscreen share the controller's shortcuts, zoom and media keys.
struct LecturePlayerChrome: View {
    @ObservedObject var presentation: LecturePlayerPresentation
    var hueIndex: Int
    var fullscreen = false
    var tourDemo = false
    var menuContainerWidth: CGFloat? = nil
    var done = false
    var canMark = false
    var mark: () -> Void = {}
    var menuVisibility: (Bool) -> Void = { _ in }
    var controlFocusChanged: (Bool) -> Void = { _ in }
    @State private var menu: MenuKind?
    /// Where each menu-opening control sits in the bar, so the fullscreen popover can stand over it.
    @State private var chipFrames: [String: CGRect] = [:]
    @State private var compactInline = false
    @Environment(\.colorScheme) private var scheme
    private static let space = "lecture-chrome"
    @FocusState private var focusedControl: String?
    private enum MenuKind: String, Equatable { case speed, audio, zoom, keys }

    init(presentation: LecturePlayerPresentation, hueIndex: Int, fullscreen: Bool = false, tourDemo: Bool = false,
         menuContainerWidth: CGFloat? = nil, done: Bool = false, canMark: Bool = false, mark: @escaping () -> Void = {}, initialAudioOpen: Bool = false,
         menuVisibility: @escaping (Bool) -> Void = { _ in }, controlFocusChanged: @escaping (Bool) -> Void = { _ in }) {
        self.presentation = presentation
        self.hueIndex = hueIndex
        self.fullscreen = fullscreen
        self.tourDemo = tourDemo
        self.menuContainerWidth = menuContainerWidth
        self.done = done
        self.canMark = canMark
        self.mark = mark
        self.menuVisibility = menuVisibility
        self.controlFocusChanged = controlFocusChanged
        var initial: MenuKind? = initialAudioOpen ? .audio : nil
        #if DEBUG
        // Harness only: `--lecture-menu-sim=speed|zoom|keys|audio` opens that popover at launch.
        if let simulated = PreviewFlags.lectureMenu {
            initial = MenuKind(rawValue: simulated)
        }
        #endif
        _menu = State(initialValue: initial)
    }

    var body: some View {
        Group {
            if fullscreen { ComponentFullscreenPlayerBar { controls } }
            else { ComponentPlayerBar(height: compactInline ? 88 : ComponentMetrics.player.height) { controls } }
        }
        .background {
            GeometryReader { proxy in
                Color.clear.onAppear { compactInline = proxy.size.width < 500 }
                    .onChange(of: proxy.size.width) { _, width in compactInline = width < 500 }
            }
        }
        .coordinateSpace(name: Self.space)
        .onPreferenceChange(ChipFramesKey.self) { chipFrames = $0 }
        .overlay(alignment: .bottomLeading) {
            HeldPresence(isPresented: menu != nil, exitDuration: 0.12) {
            if let menu {
                // The overlay is exactly the bar, so its width is the clamp range for the popover.
                GeometryReader { proxy in
                    menuView(menu, barWidth: proxy.size.width)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottomLeading)
                }
            }
            } held: { view, shown in
                view.dropdownVisibility(shown).allowsHitTesting(shown)
            }
        }
        .onAppear { menuChanged(menu != nil) }
        .onChange(of: menu) { _, value in menuChanged(value != nil) }
        .onChange(of: focusedControl) { _, value in
            presentation.controlsFocusChanged(value != nil)
            controlFocusChanged(value != nil)
        }
        .onDisappear {
            presentation.controlsMenuChanged(false)
            presentation.controlsFocusChanged(false)
            menuVisibility(false)
            controlFocusChanged(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Controlli del video", "Video controls"))
    }


    /// Split out of `body`: with the dismiss closure inline the type checker timed out. Esc closes
    /// the open menu through `dismiss` before it can leave full screen (#385).
    private func menuChanged(_ open: Bool) {
        menuVisibility(open)
        var dismiss: (@MainActor @Sendable () -> Void)?
        if open {
            let binding = $menu
            dismiss = { @MainActor @Sendable in binding.wrappedValue = nil }
        }
        presentation.controlsMenuChanged(open, dismiss: dismiss)
    }

    /// `.vpop`: the popover stands above the bar and over the chip that opened it. Inline the bar is
    /// 44 pt high; fullscreen it is 52 pt, centred and wider (#335 bug 16, #383).
    @ViewBuilder private func menuView(_ kind: MenuKind, barWidth: CGFloat) -> some View {
        let bar = fullscreen ? LectureMetrics.fullscreenHeight : compactInline ? 88 : ComponentMetrics.player.height
        let gap: CGFloat = fullscreen ? 8 : 28 // .vpop bottom:84 minus the inline 12 pt inset and 44 pt bar
        ComponentVideoMenu(heading: heading(kind), items: items(kind), audio: kind == .audio, dismiss: { menu = nil })
            .modifier(MenuEntrance(anchor: UnitPoint(x: 0.75, y: 1), scale: 0.96, dy: 0))
            .id(kind)
            .padding(.bottom, bar + gap)
            // Leading-aligned by the caller's frame, then moved by a plain offset: a second
            // full-width frame around an already full-width view cannot move it (#383).
            .offset(x: kind == .audio
                    ? max(0, (fullscreen ? (barWidth + (menuContainerWidth ?? barWidth)) / 2 : barWidth + 12) - 150 - ComponentVideoMenu.width)
                    : Self.popoverX(chip: chipFrames[kind.rawValue], barWidth: barWidth, fullscreen: fullscreen))
    }

    /// Leading edge of the popover inside the bar. Fullscreen keeps the original centring over the
    /// chip. Inline the popover is also centred over its chip, clamped so it stays inside the bar;
    /// without a measured chip it falls back to the bar's trailing corner.
    nonisolated static func popoverX(chip: CGRect?, barWidth: CGFloat, fullscreen: Bool,
                                     menuWidth: CGFloat = ComponentVideoMenu.width) -> CGFloat {
        let furthest = max(0, barWidth - menuWidth)
        guard let chip else { return fullscreen ? 0 : furthest }
        let centred = chip.midX - menuWidth / 2
        return fullscreen ? max(0, centred) : min(furthest, max(0, centred))
    }

    /// What the audio row says beyond its title. The tooltip starts with «feature: name», which
    /// repeats the row's title; only the lines after it (missing ffmpeg, failed audio and the retry
    /// hint) are information, so a tooltip with nothing else gives no subtitle.
    nonisolated static func audioSubtitle(_ toolTip: String) -> String? {
        guard let newline = toolTip.firstIndex(of: "\n") else { return nil }
        let rest = toolTip[toolTip.index(after: newline)...].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }

    private var controls: some View {
        let value = presentation.snapshot
        return Group {
            if compactInline && !fullscreen {
                VStack(spacing: 0) {
                    HStack(spacing: ComponentMetrics.player.gap) { timeline(value) }
                    HStack(spacing: ComponentMetrics.player.gap) { transport(value); Spacer(minLength: 0); options(value) }
                }
            } else {
                HStack(spacing: ComponentMetrics.player.gap) { transport(value); timeline(value); options(value) }
            }
        }
    }

    @ViewBuilder private func transport(_ value: LecturePlayerPresentation.Snapshot) -> some View {
            ForEach(LectureTransportControl.allCases) { transport in
                control(transport.symbol(playing: value.state == .playing), transport.label(playing: value.state == .playing), transport.action,
                        swaps: transport == .playPause, rotation: transport == .backward ? -30 : transport == .forward ? 30 : 0)
                    .accessibilityIdentifier("lecture-transport-\(transport.rawValue)")
                    .focused($focusedControl, equals: transport.rawValue)
            }
    }

    @ViewBuilder private func timeline(_ value: LecturePlayerPresentation.Snapshot) -> some View {
            ComponentPlayerTime(text: LectureModel.clock(value.position)).accessibilityHidden(true)
            ComponentScrubber(fraction: Binding(get: {
                guard let duration = value.duration, let position = value.position else { return 0 }
                return min(1, max(0, position / duration))
            }, set: { presentation.perform(.shortcut(.jump($0))) }), hueIndex: hueIndex,
                              showsThumb: value.duration != nil && LectureControlPolicy.enabled(.shortcut(.jump(0)), state: value.state),
                              valueText: LectureModel.spokenPosition(value.position, duration: value.duration))
                .disabled(value.duration == nil || !LectureControlPolicy.enabled(.shortcut(.jump(0)), state: value.state))
                .accessibilityIdentifier("lecture-scrubber")
            ComponentPlayerTime(text: LectureModel.clock(value.duration)).accessibilityHidden(true)
    }

    @ViewBuilder private func options(_ value: LecturePlayerPresentation.Snapshot) -> some View {
            ComponentVideoChip(title: RecordingPlayerPolicy.speedLabel(value.speed), ticks: true,
                               accessibilityName: tr("Velocità di riproduzione", "Playback speed")) { toggle(.speed) }
                .accessibilityIdentifier("lecture-speed")
                .disabled(!LectureControlPolicy.enabled(.speed(value.speed), state: value.state))
                .focused($focusedControl, equals: "speed")
                .reportChip("speed")
                .tourTarget(tourDemo ? .lectureSpeed : nil)
            ZStack {
                if compactInline && !fullscreen {
                    IconButton(systemImage: "waveform", label: RecordingPlayerPolicy.audioFeatureName()) { toggle(.audio) }
                        .accessibilityIdentifier("lecture-audio")
                        .opacity(value.audio == nil ? 0 : 1)
                        .disabled(value.audio == nil)
                        .accessibilityHidden(value.audio == nil)
                        .help(RecordingPlayerPolicy.audioSelector(value.audio).map { $0.segments[$0.selected].toolTip } ?? "")
                        .focused($focusedControl, equals: "audio")
                        .reportChip("audio")
                } else {
                    ComponentVideoChip(title: tr("Spento", "Off"), symbol: "waveform").hidden().accessibilityHidden(true)
                    ComponentVideoChip(title: AudioEnhancementKind.levelled.displayName, symbol: "waveform").hidden().accessibilityHidden(true)
                    ComponentVideoChip(title: AudioEnhancementKind.isolated.displayName, symbol: "waveform").hidden().accessibilityHidden(true)
                    if let audio = RecordingPlayerPolicy.audioSelector(value.audio) {
                    ComponentVideoChip(title: audio.segments[audio.selected].label, symbol: "waveform", ticks: true,
                                       accessibilityName: RecordingPlayerPolicy.audioFeatureName()) { toggle(.audio) }
                        .accessibilityIdentifier("lecture-audio")
                        .help(audio.segments[audio.selected].toolTip)
                        .focused($focusedControl, equals: "audio")
                        .reportChip("audio")
                    }
                }
            }
            if fullscreen {
                IconButton(systemImage: "plus.magnifyingglass", label: tr("Zoom (⌘+ ⌘−)", "Zoom (⌘+ ⌘−)")) { toggle(.zoom) }
                    .focused($focusedControl, equals: "zoom")
                    .reportChip("zoom")
                // No «Segna come fatta» here: the fullscreen bar carries transport, speed, audio, zoom and
                // shortcuts only; marking a lesson done belongs to the page (#335 bug 15).
                IconButton(systemImage: "keyboard", label: tr("Scorciatoie (⌘/)", "Shortcuts (⌘/)")) { toggle(.keys) }
                    .focused($focusedControl, equals: "keys")
                    .reportChip("keys")
            } else {
                // `.vctl` Picture in Picture: opens the controller's native video surface, which carries AVKit's PiP.
                control("pip", tr("Picture in Picture", "Picture in Picture"), .nativeControls)
                    .accessibilityIdentifier("lecture-pip")
                control("arrow.up.left.and.arrow.down.right", tr("Schermo intero (F)", "Full screen (F)"), .shortcut(.toggleFullScreen))
                    .accessibilityIdentifier("lecture-fullscreen")
            }
    }

    private func control(_ symbol: String, _ label: String, _ action: LecturePlayerAction, swaps: Bool = false, rotation: Double = 0) -> some View {
        IconButton(systemImage: symbol, label: label, swapsSymbol: swaps, pressRotation: rotation) { presentation.perform(action) }
            .disabled(!LectureControlPolicy.enabled(action, state: presentation.snapshot.state))
    }

    private func toggle(_ kind: MenuKind) { menu = menu == kind ? nil : kind }

    private func heading(_ kind: MenuKind) -> String {
        switch kind {
        case .speed: tr("Velocità", "Speed")
        case .audio: tr("Audio migliorato", "Enhanced audio")
        case .zoom: tr("Zoom", "Zoom")
        case .keys: tr("Scorciatoie da tastiera", "Keyboard shortcuts")
        }
    }

    /// `.mi.au` descriptions; policy failures take precedence so retry/install guidance survives.
    private func audioDescription(_ index: Int) -> String? {
        switch index {
        case 1: tr("Volume costante anche quando il docente si allontana", "Constant volume even when the lecturer moves away")
        case 2: tr("Toglie brusio e ventole dell'aula", "Removes classroom chatter and fan noise")
        default: nil
        }
    }

    /// Missing ffmpeg disables choices; selected audio remains a controller-level no-op.
    private func items(_ kind: MenuKind) -> [ComponentMenu.Item] {
        switch kind {
        case .speed:
            return RecordingPlayerPolicy.availableSpeeds(presentation.snapshot.support).map { speed in
                .init(id: String(speed), title: RecordingPlayerPolicy.speedLabel(speed), checked: speed == presentation.snapshot.speed,
                      action: { presentation.perform(.speed(speed)); menu = nil })
            }
        case .audio:
            guard let audio = RecordingPlayerPolicy.audioSelector(presentation.snapshot.audio) else { return [] }
            return audio.segments.enumerated().map { index, segment in
                .init(id: String(index), title: segment.label, subtitle: Self.audioSubtitle(segment.toolTip) ?? audioDescription(index),
                      checked: index == audio.selected, disabled: segment.action == nil,
                      action: { presentation.perform(.audio(index)); menu = nil })
            }
        case .zoom:
            let actions: [(PlayerShortcut, String)] = [(.zoomIn, tr("Ingrandisci", "Zoom in")), (.zoomOut, tr("Riduci", "Zoom out")),
                    (.zoomReset, tr("Adatta alla finestra", "Fit to window"))]
            return actions.enumerated().map { index, pair in
                .init(id: String(index), title: pair.1, action: { presentation.perform(.shortcut(pair.0)); menu = nil })
            }
        case .keys:
            return RecordingPlayerPolicy.shortcutHelp().enumerated().map { index, help in
                .init(id: String(index), title: help.action, shortcut: help.keys, disabled: true)
            }
        }
    }
}

/// Reparents the controller's single AVKit surface into `.video`; no native chrome and no
/// second AVPlayer. SwiftUI replacements detach only their own host, never the next lecture.
struct LectureInlineVideo: NSViewRepresentable {
    let player: RecordingPlayerController?
    let recordingID: String
    var onWindowClose: @MainActor @Sendable () -> Void = {}
    var toggleFullscreen: (@MainActor (NSWindow) -> Void)? = nil
    var isLectureFullscreen = false
    var fullscreenControlFrames: [CGRect] = []
    var fullscreenActivity: (@MainActor () -> Void)? = nil

    func makeNSView(context: Context) -> LectureInlineHost { LectureInlineHost() }
    func updateNSView(_ host: LectureInlineHost, context: Context) {
        guard !host.isSuperseded else { return }
        host.onWindowClose = onWindowClose
        host.isLectureFullscreen = isLectureFullscreen
        host.fullscreenControlFrames = fullscreenControlFrames
        host.fullscreenActivity = fullscreenActivity
        if isLectureFullscreen, let toggleFullscreen { host.setFullscreenToggle(toggleFullscreen) }
        host.observeWindowClose()
        guard let player, player.recordingID == recordingID || !player.isOpen else { return }
        if let previous = player.inlineHost, previous !== host {
            previous.supersede()
        }
        player.inlineHost = host
        if let toggleFullscreen {
            player.toggleInlineFullscreen = { [weak host] in
                guard let window = host?.window else { return }
                toggleFullscreen(window)
            }
        }
        player.attachInlineVideo()
    }
    static func dismantleNSView(_ host: LectureInlineHost, coordinator: ()) {
        host.disconnect()
    }
}

/// A window-scoped input lease. The callback reads only AppKit geometry and pushed snapshots;
/// all player work crosses a Task main-actor hop, just like RecordingPlayerWindow (#30).
final class LectureInlineEvents: @unchecked Sendable {
    weak var host: LectureInlineHost?
    var zoomed = false
    var controlsOpen = false
    var controlFocused = false
    var dismissControls: (@MainActor @Sendable () -> Void)?
    var isLectureFullscreen = false
    var fullscreenControlFrames: [CGRect] = []
    var fullscreenToggle: (@MainActor @Sendable () -> Void)?
    var fullscreenActivity: (@MainActor @Sendable () -> Void)?
    var gestures = PlayerGestureTracker()
    var shortcut: (@MainActor @Sendable (PlayerShortcut) -> Void)?
    var zoom: (@MainActor @Sendable (PlayerZoomInput) -> Void)?
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .magnify, .scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        gestures = PlayerGestureTracker()
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    // Runs inside AppKit's event monitor: AppKit state is read through AppKitMainThread.swift,
    // never `@MainActor` or `assumeIsolated` here (crash after wake, #30, #241).
    func handle(_ event: NSEvent) -> NSEvent? {
        guard let host, let window = host.onMainThread.window, window.onMainThread.isVisible,
              event.windowNumber == window.onMainThread.windowNumber, !host.onMainThread.isHiddenOrHasHiddenAncestor else { return event }
        if event.type == .keyDown, event.keyCode == 53, controlsOpen, let dismissControls {
            Task { @MainActor in dismissControls() }
            return nil
        }
        if isLectureFullscreen {
            if let fullscreenActivity { Task { @MainActor in fullscreenActivity() } }
            if event.type == .keyDown, !(window.onMainThread.firstResponder is NSTextView), window.onMainThread.attachedSheet == nil,
               let fullscreenToggle,
               (!controlsOpen && RecordingPlayerWindow.isFullScreenEscape(event, fullScreen: true)) || RecordingPlayerPolicy.keyDecision(for: event)?.shortcut == .toggleFullScreen {
                let dismiss = dismissControls
                if !event.isARepeat { Task { @MainActor in dismiss?(); fullscreenToggle() } }
                return nil
            }
        }
        guard !host.onMainThread.subviews.isEmpty else { return event }
        // Typing in search, sheets and text fields must retain normal editing shortcuts.
        if event.type == .keyDown {
            guard !controlsOpen, !(window.onMainThread.firstResponder is NSTextView), window.onMainThread.attachedSheet == nil,
                  let shortcut, let decision = RecordingPlayerPolicy.keyDecision(for: event) else { return event }
            // Space presses the focused button, as in the separate window
            // (`playerControlsNeedSpace`); the arrows and the other keys stay the player's.
            if controlFocused, event.characters == " " { return event }
            if decision.perform { Task { @MainActor in shortcut(decision.shortcut) } }
            return nil
        }
        guard let pointer = PlayerPointerEvent(event), let zoom else { return event }
        let local = host.onMainThread.convert(pointer.location, from: nil)
        // Custom controls float 12 pt above the bottom; gestures belong only to the slide.
        let content = window.onMainThread.contentView
        let contentPoint = content?.onMainThread.convert(pointer.location, from: nil) ?? pointer.location
        let topPoint = CGPoint(x: contentPoint.x, y: (content?.onMainThread.bounds.height ?? 0) - contentPoint.y)
        let overControl = isLectureFullscreen && fullscreenControlFrames.contains { $0.contains(topPoint) }
        let controlsHeight: CGFloat = !isLectureFullscreen && host.onMainThread.bounds.width < 524 ? 112 : 68
        let overVideo = !controlsOpen && !overControl && host.onMainThread.visibleRect.contains(local) && local.y > controlsHeight
        if case .take(let input) = gestures.handle(pointer, isZoomed: zoomed, isOverVideo: { overVideo }) {
            if let input { Task { @MainActor in zoom(input) } }
            return nil
        }
        return event
    }
}

/// Holds only the visible surface and an input lease. Layout callbacks enqueue geometry work;
/// closing its shell window checkpoints/releases playback without touching the app quit path.
final class LectureInlineHost: NSView {
    private static var mouseWindows: [ObjectIdentifier: (count: Int, previous: Bool)] = [:]
    let events = LectureInlineEvents()
    private(set) var isSuperseded = false
    private weak var controller: RecordingPlayerController?
    private weak var mouseWindow: NSWindow?
    private var closingObserver: NSObjectProtocol?
    var onWindowClose: (@MainActor @Sendable () -> Void)?
    var isLectureFullscreen: Bool {
        get { events.isLectureFullscreen }
        set { events.isLectureFullscreen = newValue }
    }
    var fullscreenControlFrames: [CGRect] {
        get { events.fullscreenControlFrames }
        set { events.fullscreenControlFrames = newValue }
    }
    var fullscreenActivity: (@MainActor @Sendable () -> Void)? {
        get { events.fullscreenActivity }
        set { events.fullscreenActivity = newValue }
    }
    func setFullscreenToggle(_ toggle: @escaping @MainActor @Sendable (NSWindow) -> Void) {
        events.host = self
        events.fullscreenToggle = { [weak self] in if let window = self?.window { toggle(window) } }
        events.start()
        updateMouseWindow()
    }

    private func updateMouseWindow() {
        let next = isLectureFullscreen ? window : nil
        guard mouseWindow !== next else { return }
        if let old = mouseWindow {
            let key = ObjectIdentifier(old)
            if let lease = Self.mouseWindows[key] {
                if lease.count == 1 { old.acceptsMouseMovedEvents = lease.previous; Self.mouseWindows[key] = nil }
                else { Self.mouseWindows[key] = (lease.count - 1, lease.previous) }
            }
        }
        mouseWindow = next
        if let next {
            let key = ObjectIdentifier(next)
            let lease = Self.mouseWindows[key] ?? (0, next.acceptsMouseMovedEvents)
            Self.mouseWindows[key] = (lease.0 + 1, lease.1)
            next.acceptsMouseMovedEvents = true
        }
    }
    var controlsOpen: Bool {
        get { events.controlsOpen }
        set { events.controlsOpen = newValue }
    }
    var isVideoZoomed: Bool {
        get { events.zoomed }
        set { events.zoomed = newValue }
    }

    func connect(to controller: RecordingPlayerController) {
        self.controller = controller
        events.host = self
        events.zoomed = controller.zoom.isZoomed
        let id = controller.recordingID
        events.shortcut = { [weak controller, weak self] shortcut in
            guard let controller, controller.recordingID == id, controller.inlineHost === self else { return }
            controller.performShortcut(shortcut)
        }
        events.zoom = { [weak controller, weak self] input in
            guard let controller, controller.recordingID == id, controller.inlineHost === self else { return }
            controller.handleZoomInput(input)
        }
        events.start()
        observeWindowClose()
    }

    func observeWindowClose() {
        guard closingObserver == nil, let window else { return }
        let close = onWindowClose
        closingObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { _ in
            // Capture the route action, not the view: dismantling during close must not swallow
            // cancellation of a stream/sign-in that has not created its AVPlayer yet.
            Task { @MainActor in close?() }
        }
    }

    // SwiftUI can update the outgoing host once more after its replacement claimed the video.
    func supersede() {
        isSuperseded = true
        disconnect()
    }

    func disconnect() {
        events.stop()
        isLectureFullscreen = false
        updateMouseWindow()
        if let closingObserver { NotificationCenter.default.removeObserver(closingObserver) }
        closingObserver = nil
        if controller?.inlineHost === self { controller?.inlineHost = nil }
        subviews.forEach { $0.removeFromSuperview() }
    }

    nonisolated static var appKitSuperclass: AnyClass { NSView.self }

    // AppKit callbacks: no isolation or executor check (#30, #241), see AppKitMainThread.swift.
    nonisolated override func layout() {
        AppKitSuper.layout(self, superclass: Self.appKitSuperclass)
        Task { @MainActor [weak self] in self?.controller?.zoomGeometryChanged() }
    }

    nonisolated override func viewDidMoveToWindow() {
        AppKitSuper.viewDidMoveToWindow(self, superclass: Self.appKitSuperclass)
        Task { @MainActor [weak self] in
            guard let self, !self.isSuperseded, self.window != nil else { return }
            self.updateMouseWindow()
            self.observeWindowClose()
            if let controller = self.controller {
                self.connect(to: controller)
                // The host now has a window and a real size: re-pin the video if the first pass
                // (when it was 0 x 0) left it elsewhere (#335 bug 17). Idempotent when already attached.
                if controller.inlineHost === self { controller.attachInlineVideo() }
            }
        }
    }
}

/// The standalone player uses the same video controls as AppPlayer, without legacy titlebar menus.
/// Playback, progress, keyboard shortcuts and zoom remain owned by the existing controller.
struct LecturePlayerWindowContent: View {
    let video: NSView
    @State private var presentation: LecturePlayerPresentation
    @State private var systemControls = false
    @State private var menuOpen = false
    @State private var chromeFocused = false
    @FocusState private var systemButtonFocused: Bool

    init(controller: RecordingPlayerController, video: NSView, recordingID: String) {
        self.video = video
        _presentation = State(initialValue: LecturePlayerPresentation(controller: controller, recordingID: recordingID))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            LectureWindowVideo(view: video)
            // Preserve AVKit's volume, AirPlay and picture-in-picture affordances on request.
            // This system surface supplements the mockup chrome, replacing no app page.
            VStack {
                HStack {
                    Spacer()
                    IconButton(systemImage: "speaker.wave.2", label: tr("Audio, AirPlay e Picture in Picture", "Audio, AirPlay and Picture in Picture")) {
                        systemControls.toggle()
                        if video.responds(to: NSSelectorFromString("setControlsStyle:")) {
                            video.setValue(systemControls ? AVKitLoader.inlineControlsStyle : 0, forKey: "controlsStyle")
                        }
                    }
                    .focused($systemButtonFocused)
                }
                Spacer()
            }.padding(20).environment(\.componentVideoControls, true).environment(\.colorScheme, .dark)
            LecturePlayerChrome(presentation: presentation, hueIndex: 0, fullscreen: true,
                                menuVisibility: { menuOpen = $0 }, controlFocusChanged: { chromeFocused = $0 })
                .padding(20)
                .padding(.bottom, systemControls ? 48 : 0)
        }
        .modifier(DropdownHost())
        .onAppear { presentation.start() }
        .onChange(of: menuOpen || chromeFocused || systemButtonFocused) { _, needed in presentation.standaloneControlsNeedSpace(needed) }
        .onDisappear {
            presentation.standaloneControlsNeedSpace(false)
            presentation.stop()
        }
    }
}

/// Hosts the controller's existing video view; it never creates another player or stream.
private struct LectureWindowVideo: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct ChipFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { $1 } }
}

private extension View {
    func reportChip(_ id: String) -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: ChipFramesKey.self, value: [id: proxy.frame(in: .named("lecture-chrome"))])
        })
    }
}
