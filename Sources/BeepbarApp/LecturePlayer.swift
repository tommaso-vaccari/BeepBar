import AppKit
import AVFoundation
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
        guard let controller, controller.recordingID == recordingID else { return }
        guard let player = controller.player else { refresh(); return }
        if observedPlayer === player { refresh(); return }
        stop()
        observedPlayer = player
        let token = serial
        timeObservation = LectureTimeObservation(player: player) { [weak self] _ in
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
        observeItem(token: token)
        refresh()
    }

    /// Removing the token from the same player that issued it avoids both retained tasks and
    /// AVFoundation's exception after a stream/player replacement.
    func stop() {
        serial &+= 1
        observations.removeAll()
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
            if snapshot != Snapshot() { snapshot = Snapshot() }
            return
        }
        let state: LectureControlPolicy.State
        if player.currentItem?.status == .failed { state = .failed }
        else if player.currentItem?.status != .readyToPlay { state = .loading }
        else { state = controller.isPlaying ? .playing : .paused }
        let duration = player.currentItem?.duration.seconds
        let new = Snapshot(state: state, position: controller.playbackPosition,
                           duration: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                           // AVKit can change defaultRate while paused before the controller
                           // adopts it; read the actual next-play rate, not its later mirror.
                           speed: player.defaultRate,
                           support: RateSupport(fastForward: player.currentItem?.canPlayFastForward == true,
                                                slowForward: player.currentItem?.canPlaySlowForward == true), audio: controller.audioState)
        if snapshot != new { snapshot = new }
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
        action.perform(on: controller)
        refresh()
    }
}

/// The same chrome in the lecture page and fullscreen. Every transport button goes through
/// LecturePlayerAction; the native window retains its keyboard, PiP, pinch/pan and media keys.
struct LecturePlayerChrome: View {
    @ObservedObject var presentation: LecturePlayerPresentation
    var hueIndex: Int
    var fullscreen = false
    var done = false
    var canMark = false
    var mark: () -> Void = {}
    var menuVisibility: (Bool) -> Void = { _ in }
    @State private var menu: MenuKind?
    private enum MenuKind: Equatable { case speed, audio, zoom, keys }

    init(presentation: LecturePlayerPresentation, hueIndex: Int, fullscreen: Bool = false,
         done: Bool = false, canMark: Bool = false, mark: @escaping () -> Void = {}, initialAudioOpen: Bool = false, menuVisibility: @escaping (Bool) -> Void = { _ in }) {
        self.presentation = presentation
        self.hueIndex = hueIndex
        self.fullscreen = fullscreen
        self.done = done
        self.canMark = canMark
        self.mark = mark
        self.menuVisibility = menuVisibility
        _menu = State(initialValue: initialAudioOpen ? .audio : nil)
    }

    var body: some View {
        Group {
            if fullscreen { ComponentFullscreenPlayerBar { controls } }
            else { ComponentPlayerBar { controls } }
        }
        .overlay(alignment: .bottomTrailing) {
            if let menu {
                ComponentVideoMenu(heading: heading(menu), items: items(menu))
                    // `.vpop`: .2 s ease from scale .94 and 6 pt down, origin at its bottom right.
                    .modifier(MenuEntrance(anchor: UnitPoint(x: 0.75, y: 1), scale: 0.94, dy: 6))
                    .id(menu)
                    .padding(.bottom, ComponentMetrics.player.height + LectureMetrics.gap)
            }
        }
        .onChange(of: menu) { _, value in menuVisibility(value != nil) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Controlli del video", "Video controls"))
    }

    private var controls: some View {
        let value = presentation.snapshot
        return HStack(spacing: ComponentMetrics.player.gap) {
            ForEach(LectureTransportControl.allCases) { transport in
                control(transport.symbol(playing: value.state == .playing), transport.label(playing: value.state == .playing), transport.action,
                        swaps: transport == .playPause, rotation: transport == .backward ? -30 : transport == .forward ? 30 : 0)
                    .accessibilityIdentifier("lecture-transport-\(transport.rawValue)")
            }
            ComponentPlayerTime(text: LectureModel.clock(value.position))
            ComponentScrubber(fraction: Binding(get: {
                guard let duration = value.duration, let position = value.position else { return 0 }
                return min(1, max(0, position / duration))
            }, set: { presentation.perform(.shortcut(.jump($0))) }), hueIndex: hueIndex)
                .disabled(value.duration == nil || !LectureControlPolicy.enabled(.shortcut(.jump(0)), state: value.state))
            ComponentPlayerTime(text: LectureModel.clock(value.duration))
            ComponentVideoChip(title: RecordingPlayerPolicy.speedLabel(value.speed), ticks: true) { toggle(.speed) }
                .disabled(!LectureControlPolicy.enabled(.speed(value.speed), state: value.state))
            if let audio = RecordingPlayerPolicy.audioSelector(value.audio) {
                ComponentVideoChip(title: audio.segments[audio.selected].label, symbol: "waveform", ticks: true) { toggle(.audio) }
                    .help(audio.segments[audio.selected].toolTip)
            }
            if fullscreen {
                IconButton(systemImage: "plus.magnifyingglass", label: tr("Zoom (⌘+ ⌘−)", "Zoom (⌘+ ⌘−)")) { toggle(.zoom) }
                ComponentVideoChip(title: done ? tr("Fatta", "Done") : tr("Segna come fatta", "Mark as done"), symbol: "checkmark", done: done, action: mark).disabled(!canMark)
                IconButton(systemImage: "keyboard", label: tr("Scorciatoie (⌘/)", "Shortcuts (⌘/)")) { toggle(.keys) }
            } else {
                control("pip", tr("Apri il player e i controlli nativi", "Open player and native controls"), .nativeControls)
                control("arrow.up.left.and.arrow.down.right", tr("Schermo intero (F)", "Full screen (F)"), .shortcut(.toggleFullScreen))
            }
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

    /// The audio menu uses today's policy verbatim: missing ffmpeg disables choices and failed
    /// audio retains its error and retry hint. Selecting the current segment remains a no-op.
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
                .init(id: String(index), title: segment.label, subtitle: segment.toolTip,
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


/// The standalone player uses the same video controls as AppPlayer, without legacy titlebar menus.
/// Playback, progress, keyboard shortcuts and zoom remain owned by the existing controller.
struct LecturePlayerWindowContent: View {
    let controller: RecordingPlayerController
    let video: NSView
    @State private var presentation: LecturePlayerPresentation
    @State private var systemControls = false

    init(controller: RecordingPlayerController, video: NSView, recordingID: String) {
        self.controller = controller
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
                }
                Spacer()
            }.padding(20).environment(\.componentVideoControls, true).environment(\.colorScheme, .dark)
            LecturePlayerChrome(presentation: presentation, hueIndex: 0, fullscreen: true)
                .padding(20)
                .padding(.bottom, systemControls ? 48 : 0)
        }
        .modifier(DropdownHost())
        .onAppear { presentation.start() }
        .onDisappear { presentation.stop() }
    }
}

/// Hosts the controller's existing video view; it never creates another player or stream.
private struct LectureWindowVideo: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
