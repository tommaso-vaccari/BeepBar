import AppKit
import SwiftUI
import BeepbarCore

/// Whether the Lecture page shows the «Prossime lezioni» card. One process-wide, non-identity
/// preference (UserDefaults, no account or course data) shared by every lecture: the toolbar
/// button, the Vista menu item and ⌥⌘L all call `toggle()`, the page and the button read it.
enum LectureLayoutDefaults {
    nonisolated static let key = "lecture.nextLessonsHidden"
    /// Read by the pure menu catalog (not main-actor) to word the Vista item.
    nonisolated static var nextLessonsHidden: Bool { UserDefaults.standard.bool(forKey: key) }
}

@MainActor
final class LectureLayoutPreference: ObservableObject {
    static let shared = LectureLayoutPreference()
    /// The isolated harness never reads or writes the app's defaults (it shares the bundle id).
    private let persists: Bool

    @Published private(set) var nextLessonsHidden: Bool
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let arguments = ProcessInfo.processInfo.arguments
        persists = !arguments.contains("--ui-preview")
        nextLessonsHidden = persists ? defaults.bool(forKey: LectureLayoutDefaults.key) : false
#if DEBUG
        // Harness only: `--next-lessons=hidden` starts with the card hidden and
        // `--next-lessons-toggle-after=SECONDS` flips it once after that delay.
        if !persists {
            if arguments.contains("--next-lessons=hidden") { nextLessonsHidden = true }
            if let value = arguments.first(where: { $0.hasPrefix("--next-lessons-toggle-after=") })?.split(separator: "=").last,
               let seconds = Double(value) {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    self?.toggle()
                }
            }
        }
#endif
    }

    /// Animated with the shared selection spring (the card slides out while the video column
    /// widens in the same transaction); Reduce Motion falls back to a short fade.
    func toggle() { set(hidden: !nextLessonsHidden) }

    func set(hidden: Bool) {
        guard hidden != nextLessonsHidden else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduced ? nil : BeepbarStyle.Motion.selection) { nextLessonsHidden = hidden }
        if persists { defaults.set(hidden, forKey: LectureLayoutDefaults.key) }
    }
}

/// Identity of one presentation owner. A new course/year or player creates a fresh StateObject.
struct LecturePageIdentity: Hashable {
    let recording: String
    let player: ObjectIdentifier?
}

/// Lecture page (#341). The route supplies its loaded course/recording and video/material
/// surfaces; this view never loads a listing, creates a player, or guesses file associations.
/// Progress includes pending course-wide writes, rather than a value captured by the route.
struct LectureScreen<Video: View, Materials: View>: View {
    let recordings: RecordingsController
    let model: LectureModel
    let player: RecordingPlayerController?
    let open: (RecmanRecording) -> Void
    @ViewBuilder let video: Video
    @ViewBuilder let materials: Materials
    /// False hides the whole «Materiali di questa lezione» box: a lesson with no files has no
    /// box, rather than a titled empty one (`LectureMaterials`).
    var showsMaterials = true

    var body: some View {
        LectureBoundScreen(recordings: recordings, model: model, player: player, open: open,
                           showsMaterials: showsMaterials, video: { video }, materials: { materials })
            .id(LecturePageIdentity(recording: RecordingsStudyState.identity(model.recording),
                                    player: player.map { ObjectIdentifier($0) }))
    }
}

private struct LectureBoundScreen<Video: View, Materials: View>: View {
    @ObservedObject var recordings: RecordingsController
    let model: LectureModel
    @State private var visible = false
    @State private var presentation: LecturePlayerPresentation
    @ViewBuilder let video: Video
    @ViewBuilder let materials: Materials
    let open: (RecmanRecording) -> Void
    let showsMaterials: Bool

    init(recordings: RecordingsController, model: LectureModel, player: RecordingPlayerController?,
         open: @escaping (RecmanRecording) -> Void, showsMaterials: Bool,
         @ViewBuilder video: () -> Video, @ViewBuilder materials: () -> Materials) {
        self.recordings = recordings
        self.model = model
        self.open = open
        self.showsMaterials = showsMaterials
        self.video = video()
        self.materials = materials()
        _presentation = State(initialValue: LecturePlayerPresentation(controller: player, recordingID: model.recording.id))
    }

    var body: some View {
        VStack(spacing: LectureMetrics.gap) {
            LecturePlaybackStatus(recordings: recordings, presentation: presentation, recording: model.recording, open: open)
            WatchProgressReader(recordings: recordings) { values in
                // Read once per body, not once per row the page asks.
                let manual = recordings.manualLessons
                let study = recordings.study
                LecturePage(model: model, presentation: presentation, values: values,
                            isOpening: recordings.isOpeningLecture(model.recording),
                            hasOpeningProblem: recordings.lectureFailure(for: model.recording)?.action == .play || recordings.access != .ready,
                            canEditStudy: recordings.canEditStudy && LectureWatchlistPolicy.canToggle(model.recording, manual: manual, canEditManual: recordings.canAddManualLesson),
                            isWatchlisted: { LectureWatchlistPolicy.contains($0, study: study, manual: manual) },
                            setDone: { recordings.setDone($0, $1) },
                            toggleWatchlist: { recordings.toggleWatchlist($0, courseName: model.courseName) },
                            open: open, video: video, materials: materials, isNew: { recordings.isNew($0) }, showsMaterials: showsMaterials, problem: recordings.studyProblem)
            }
        }
        .onAppear { visible = true; recordings.pageAppeared(); presentation.start(); recordings.lecturePageAppeared(model.recording) }
        .onDisappear { visible = false; presentation.stop(); recordings.pageDisappeared() }
        // Audio recovery/state changes publish through the existing recordings controller.
        .onReceive(recordings.objectWillChange) { _ in
            Task { @MainActor in
                guard visible else { return }
                presentation.start()
            }
        }
    }
}

/// Keep recovery and sign-in messages visible when the native title bar is offscreen.
private struct LecturePlaybackStatus: View {
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var presentation: LecturePlayerPresentation
    let recording: RecmanRecording
    let open: (RecmanRecording) -> Void

    private func retry() {
        switch recordings.lectureFailure(for: recording)?.action {
        case .browser: recordings.openInBrowser(recording)
        case .copyLink: recordings.copyLink(recording)
        case .play, nil: open(recording)
        }
    }

    var body: some View {
        if recordings.access != .ready {
            let message = if case .needsSignIn(let problem?) = recordings.access {
                problem.message.text
            } else {
                tr("Accedi con Polimi per riprodurre questa lezione.", "Sign in with Polimi to play this lesson.")
            }
            RecordingsBanner(text: message, systemImage: "person.badge.key", tint: .secondary) {
                if recordings.access == .signingIn { ComponentSpinner() }
                else { Button(tr("Accedi con Polimi", "Sign in with Polimi")) { recordings.signIn() } }
            }
        } else if let message = recordings.lectureFailure(for: recording)?.problem.message.text ?? presentation.snapshot.problem {
            RecordingsBanner(text: message, systemImage: "play.slash") {
                Button(tr("Riprova", "Retry"), action: retry)
                    .accessibilityIdentifier("lecture-retry")
            }
        } else if presentation.snapshot.state == .signedOut, recordings.openingAction(for: recording) == nil {
            RecordingsBanner(text: tr("La riproduzione è ferma.", "Playback is stopped."), systemImage: "play") {
                Button(tr("Riproduci", "Play")) { open(recording) }
            }
        }
    }
}

/// The video stays out of any observer: `LecturePlayerChrome` observes the presentation itself and
/// only the overlay follows the loading state, so the 1 Hz playback position never rebuilds
/// `ComponentLectureVideo` or the inline video host. The spinner is centred on the same frame.
private struct LectureVideoStage<Video: View>: View {
    let presentation: LecturePlayerPresentation
    let video: Video
    let hueIndex: Int
    let showsAudioMenu: Bool
    let isOpening: Bool
    let hasOpeningProblem: Bool
    var body: some View {
        ComponentLectureVideo(video: video, controls: LecturePlayerChrome(presentation: presentation, hueIndex: hueIndex, initialAudioOpen: showsAudioMenu))
            .overlay { LectureLoadingOverlay(presentation: presentation, isOpening: isOpening, hasOpeningProblem: hasOpeningProblem).allowsHitTesting(false) }
    }
}

/// The only observer of the presentation in the stage; draws the spinner while loading.
struct LectureLoadingOverlay: View {
    @ObservedObject var presentation: LecturePlayerPresentation
    var isOpening = false
    var hasOpeningProblem = false
    nonisolated static func shows(isOpening: Bool, state: LectureControlPolicy.State, hasProblem: Bool) -> Bool {
        !hasProblem && (state == .loading || (isOpening && state == .signedOut))
    }
    var body: some View {
        if Self.shows(isOpening: isOpening, state: presentation.snapshot.state, hasProblem: hasOpeningProblem || presentation.snapshot.problem != nil) {
            ComponentLectureLoading()
        }
    }
}

/// The board composition receives values/callbacks only, so DEBUG fixtures use exactly the
/// same page as live content. The loaded ordering is prepared outside the progress reader.
struct LecturePage<Video: View, Materials: View>: View {
    let model: LectureModel
    let presentation: LecturePlayerPresentation
    let values: RecordingsPresentation.WatchValues
    var isOpening = false
    var hasOpeningProblem = false
    let canEditStudy: Bool
    let isWatchlisted: (RecmanRecording) -> Bool
    let setDone: (RecmanRecording, Bool) -> Void
    let toggleWatchlist: (RecmanRecording) -> Void
    let open: (RecmanRecording) -> Void
    let video: Video
    let materials: Materials
    /// A lesson not seen since the list was last opened gets «Nuova · » before its date.
    var isNew: (RecmanRecording) -> Bool = { _ in false }
    var showsMaterials = true
    var showsAudioMenu = false
    var problem: BilingualText? = nil

    @ObservedObject private var layout = LectureLayoutPreference.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var progress: RecordingsPresentation.WatchRow { values.row(for: model.recording) }

    var body: some View {
        // The card is removed from layout (not just faded) so the video column takes the width.
        // The video column keeps its identity in both states, so the AppKit-hosted player view
        // is resized in place, never re-created or detached.
        HStack(alignment: .top, spacing: layout.nextLessonsHidden ? 0 : LectureMetrics.gap) {
            GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: LectureMetrics.gap) {
                    LectureVideoStage(presentation: presentation, video: video, hueIndex: model.hueIndex, showsAudioMenu: showsAudioMenu, isOpening: isOpening, hasOpeningProblem: hasOpeningProblem)
                        .frame(maxWidth: Self.videoWidth(viewportHeight: viewport.size.height))
                        // The flexible materials card must never take height from the 16:9 video: its
                        // height is the one its width gives (ideal size under a definite width).
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                    header
                    if let problem {
                        ComponentWarningBanner(title: problem.text, subtitle: "") {}.help(problem.text)
                    }
                    if showsMaterials {
                        ComponentSurface {
                            VStack(spacing: 0) {
                                ComponentPaneHeader(title: tr("Materiali di questa lezione", "Materials for this lesson"),
                                                    note: tr("doppio clic per l'anteprima", "double-click to preview")) {}
                                materials.frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                            // `.pane` with `flex: 1` in `.lcol`: the card runs down to the column's bottom edge.
                            .frame(maxHeight: .infinity, alignment: .top)
                        }
                    }
                }
                // The column is at least as tall as the viewport, so the flexible materials card has room to fill.
                .frame(minHeight: viewport.size.height, alignment: .top)
            }
            }
            if !layout.nextLessonsHidden {
            ComponentSurface {
                VStack(spacing: 0) {
                    ComponentPaneHeader(title: tr("Prossime lezioni", "Next lessons"), note: upcomingNote) {}
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            // Read only rows SwiftUI needs. A playback tick never scans the
                            // whole listing or computes a new course summary (#209).
                            ForEach(model.upcoming) { recording in
                                nextRow(recording, progress: values.row(for: recording))
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }.frame(width: LectureMetrics.sidebar)
                .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.horizontal, LectureMetrics.gap).padding(.bottom, LectureMetrics.gap)
        .foregroundStyle(BeepbarStyle.Tokens.label.color)
        .modifier(EntranceModifier(duration: BeepbarStyle.Motion.pageDuration, pageOnly: false))
        .respectReducedMotion()
    }

    nonisolated static func videoWidth(viewportHeight: CGFloat) -> CGFloat {
        max(0, viewportHeight) * LectureMetrics.videoRatio
    }

    /// Summary lookup is constant-time on a playback tick; do not scan upcoming lessons here.
    private var upcomingNote: String {
        guard let key = RecmanCourseKey(courseCode: model.recording.courseCode, academicYear: model.recording.academicYear),
              let summary = values.summaries[key] else { return model.abbreviation }
        let count = max(0, summary.total - summary.done)
        return model.abbreviation + " · " + (count > 0 ? tr("\(count) da guardare", "\(count) to watch") : tr("tutte fatte", "all done"))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: LectureMetrics.gap) {
            VStack(alignment: .leading, spacing: LectureMetrics.titleGap) {
                Text(model.title).font(BeepbarStyle.font(LectureMetrics.title, .bold)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: LectureMetrics.metaGap) {
                    CourseAbbreviationBadge(text: model.abbreviation, hueIndex: model.hueIndex)
                    Text([model.date, model.duration, LectureModel.status(progress, minutes: model.recording.minutes)].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(BeepbarStyle.font(LectureMetrics.meta)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            // `.lacts`: the two buttons are 8 pt apart (the 12 pt gap is `.lmeta`'s, title to buttons).
            HStack(spacing: 8) {
            ComponentButton(title: progress.isOn ? tr("Fatta", "Done") : tr("Segna come fatta", "Mark as done"), systemImage: "checkmark") {
                setDone(model.recording, !progress.isOn)
            }.disabled(!progress.checkboxEnabled)
                .modifier(DonePulseModifier(done: progress.isOn))

            ComponentButton(title: isWatchlisted(model.recording) ? tr("In watchlist", "In watchlist") : tr("Watchlist", "Watchlist"),
                            systemImage: isWatchlisted(model.recording) ? "bookmark.fill" : "bookmark") {
                toggleWatchlist(model.recording)
            }.disabled(!LectureControlPolicy.canEditWatchlist(canEditStudy: canEditStudy, progress: progress))
            }.fixedSize()
        }
    }

    private func nextRow(_ recording: RecmanRecording, progress: RecordingsPresentation.WatchRow) -> some View {
        HStack(spacing: ComponentMetrics.row.gap) {
            DoneCheckbox(isDone: progress.isOn, label: tr("Segna come fatta", "Mark as done")) { setDone(recording, !progress.isOn) }
                .disabled(!progress.checkboxEnabled).opacity(progress.checkboxVisible ? 1 : 0)
                .accessibilityHidden(progress.checkboxAccessibilityHidden)
            Button { open(recording) } label: {
                HStack(spacing: ComponentMetrics.row.gap) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model.rowTitle(recording)).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, isNew(recording) && !progress.isOn ? .bold : .medium)).lineLimit(1)
                        Text((isNew(recording) && !progress.isOn ? tr("Nuova · ", "New · ") : "") + LectureModel.day(recording.recordedAt)).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption))
                            .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    // Tabular digits in a right-aligned column (`.row .m`), so the lengths line up.
                    Text(recording.minutes.map(LectureModel.minutes) ?? recording.duration)
                        .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).monospacedDigit().lineLimit(1)
                        .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                        .frame(minWidth: 44, alignment: .trailing)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.frame(height: ComponentMetrics.row.height).padding(.horizontal, ComponentMetrics.row.horizontal)
    }
}

private enum LectureZoneSpace { static let name = "lecture-fullscreen-zones" }

private struct LectureZonesKey: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

private extension View {
    /// Reports this view's laid-out frame to `LectureFullscreenOverlay.controlFrames`.
    func reportZone() -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: LectureZonesKey.self, value: [proxy.frame(in: .named(LectureZoneSpace.name))])
        })
    }
}

/// Fullscreen board chrome, using the same controller/actions and committed progress as the
/// page. The caller supplies the existing video surface; fullscreen never starts a second stream.
struct LectureFullscreen<Video: View>: View {
    let model: LectureModel
    @ObservedObject var presentation: LecturePlayerPresentation
    let progress: RecordingsPresentation.WatchRow
    let inWatchlist: Bool
    let canEditWatchlist: Bool
    let mark: () -> Void
    let toggleWatchlist: () -> Void
    let open: (RecmanRecording) -> Void
    let video: Video
    var overlaysNativeVideo = false
    var fillsAvailableSpace = false
    var menuVisibility: (Bool) -> Void = { _ in }
    var nativeControls: (() -> Void)? = nil
    /// Idle auto-hide of the chrome while playing; nil keeps it always visible (the sample board).
    var visibility: LectureChromeVisibility? = nil
    /// Exit chip action. The native overlay passes the controller's own toggle, which does not
    /// depend on the presentation still matching the playing recording: leaving full screen must
    /// work in every state (#382).
    var exit: (() -> Void)? = nil
    /// Real laid-out frames of the controls, top-left origin in this view's space, for the AppKit
    /// overlay's hit test (a hand-kept constant zone drifted from the layout, #382).
    var reportZones: (([CGRect]) -> Void)? = nil

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if !overlaysNativeVideo { LectureMetrics.fullscreenBackground.color }
                // `.pfull`: fade .28 s; `.slide` zoomin .42 s; `.ptop` fade .3 s after .12 s; `.vctl` rise .36 s after .1 s;
                // `.nxt` nxtin .4 s after .28 s (all `--ease`). Played once, when the fullscreen chrome appears.
                video.padding(.top, fillsAvailableSpace ? 0 : LectureMetrics.slideTop)
                    .padding(.bottom, fillsAvailableSpace ? 0 : LectureMetrics.slideBottom)
                    .padding(.horizontal, fillsAvailableSpace ? 0 : min(LectureMetrics.slideHorizontal, proxy.size.width * LectureMetrics.gap / LectureMetrics.fullscreenTop))
                    .appearMotion(.zoomIn, duration: 0.42)
                // The real recording fills the screen (letterboxed by AVKit), so the chrome floats
                // over footage that can be as bright as a slide: soft scrims keep it legible where
                // the mockup's black frame did that by itself.
                if overlaysNativeVideo || fillsAvailableSpace {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.black.opacity(0.82), .black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: LectureMetrics.fullscreenTop + 36)
                        Spacer(minLength: 0)
                        LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom)
                            .frame(height: LectureMetrics.fullscreenHeight + LectureMetrics.fullscreenBottom + 48)
                    }.allowsHitTesting(false).chromeFade(visibility)
                }
                topBar.reportZone().chromeFade(visibility)
                // The prototype keeps `.nxt` visible in playing, paused and ended states,
                // and uses «Fine del corso» when there is no following lesson.
                ComponentNextCard(title: model.next.map(model.fullTitle) ?? tr("Fine del corso", "End of course"),
                                  subtitle: tr("Prossima", "Next"),
                                  detail: model.next.map { $0.minutes.map(LectureModel.minutes) ?? $0.duration },
                                  hueIndex: model.hueIndex) { if let next = model.next { open(next) } }
                        .disabled(model.next == nil)
                        .reportZone()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.top, LectureMetrics.slideTop).padding(.trailing, LectureMetrics.fullscreenHorizontal)
                        .appearMotion(.slide(16), delay: 0.28, duration: 0.4)
                        .chromeFade(visibility)
                // Full width, so the capped glass bar centres in the window: a VStack inside a
                // top-leading ZStack otherwise shrinks to the bar's width and sits at the left.
                VStack {
                    Spacer(minLength: 0)
                    LecturePlayerChrome(presentation: presentation, hueIndex: model.hueIndex, fullscreen: true, menuContainerWidth: proxy.size.width,
                                        done: progress.isOn, canMark: progress.checkboxEnabled, mark: mark, menuVisibility: menuVisibility,
                                        controlFocusChanged: { visibility?.controlFocused = $0 })
                        .reportZone()
                        .padding(.horizontal, LectureMetrics.fullscreenHorizontal).padding(.bottom, LectureMetrics.fullscreenBottom)
                        .frame(maxWidth: .infinity)
                        .appearMotion(.rise, delay: 0.1, duration: 0.36)
                }.frame(maxWidth: .infinity).chromeFade(visibility)
            }.foregroundStyle(ComponentTokens.white.color)
                .appearMotion(.fadeIn, duration: 0.28)
                .coordinateSpace(name: LectureZoneSpace.name)
                .onPreferenceChange(LectureZonesKey.self) { reportZones?($0) }
                .onChange(of: presentation.snapshot.state) { _, _ in visibility?.poke() }
        }
    }

    /// `.ptop`: exit chip, title and course on the left, the secondary actions on the right.
    /// Only the watchlist chip has a text label (as in the mockup); mute and the native controls
    /// are icon buttons, so the row never outgrows a narrow window and the last button is never cut.
    private var topBar: some View {
        let muted = presentation.snapshot.muted
        return HStack(spacing: LectureMetrics.gap) {
            ComponentVideoChip(title: tr("Esci da schermo intero", "Exit full screen"), symbol: "chevron.left") {
                if let exit { exit() } else { presentation.perform(.shortcut(.toggleFullScreen)) }
            }.fixedSize()
                .accessibilityIdentifier("lecture-exit")
                .background(.black.opacity(0.55), in: Capsule())
            Text(model.title).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, .bold)).lineLimit(1)
                .truncationMode(.tail).layoutPriority(-1)
            Text("\(model.abbreviation) · \(model.date)").font(BeepbarStyle.font(LectureMetrics.meta)).foregroundStyle(LectureMetrics.timeInk.color)
                .lineLimit(1).fixedSize().layoutPriority(0)
            Spacer(minLength: 0)
            HStack(spacing: ComponentMetrics.player.gap) {
                IconButton(systemImage: muted ? "speaker.slash.fill" : "speaker.wave.2",
                           label: muted ? tr("Riattiva l'audio (M)", "Unmute (M)") : tr("Silenzia (M)", "Mute (M)")) {
                    presentation.perform(.shortcut(.toggleMute))
                }
                if let nativeControls {
                    ComponentVideoChip(title: tr("Picture in Picture", "Picture in Picture"), symbol: "pip", action: nativeControls)
                }
            }.environment(\.componentVideoControls, true).fixedSize()
            ComponentVideoChip(title: inWatchlist ? tr("In watchlist", "In watchlist") : tr("Watchlist", "Watchlist"),
                               symbol: inWatchlist ? "bookmark.fill" : "bookmark", done: inWatchlist,
                               // `.ptop .vchip` of the prototype: the saved chip is filled with the course colour (--c0).
                               doneTint: inWatchlist ? CoursePalette.hues[model.hueIndex].light.color : nil, action: toggleWatchlist)
                .disabled(!canEditWatchlist).fixedSize()
        }.frame(height: LectureMetrics.fullscreenTop)
            .padding(.leading, LectureMetrics.fullscreenHorizontal)
            .padding(.trailing, LectureMetrics.fullscreenHorizontal)
            .appearMotion(.fadeCSS, delay: 0.12, duration: 0.3)
    }
}

private struct OpenLectureKey: EnvironmentKey {
    static let defaultValue: (@MainActor (RecmanRecording, Int64?) -> Void)? = nil
}

extension EnvironmentValues {
    /// Shell-only row routing; older standalone hosts retain their native playback action.
    var openLecture: (@MainActor (RecmanRecording, Int64?) -> Void)? {
        get { self[OpenLectureKey.self] }
        set { self[OpenLectureKey.self] = newValue }
    }
}

/// The observation owner follows the fullscreen overlay's visible lifetime. Values continue
/// to come from the committed progress reader; no playback callback is reassigned.
struct ShellLectureFullscreen: View {
    @ObservedObject var recordings: RecordingsController
    let route: LectureRoute
    let window: NSWindow
    let open: (RecmanRecording) -> Void
    let toggle: @MainActor @Sendable (NSWindow) -> Void
    let exit: @MainActor @Sendable () -> Void
    let nativeControls: @MainActor () -> Void

    var body: some View {
        ShellLectureFullscreenContent(recordings: recordings, route: route, window: window, open: open, toggle: toggle, exit: exit, nativeControls: nativeControls)
            .id(LecturePageIdentity(recording: RecordingsStudyState.identity(route.recording),
                                    player: recordings.lecturePlayer.map { ObjectIdentifier($0) }))
    }
}

private struct ShellLectureFullscreenContent: View {
    @ObservedObject var recordings: RecordingsController
    let route: LectureRoute
    let window: NSWindow
    let open: (RecmanRecording) -> Void
    let toggle: @MainActor @Sendable (NSWindow) -> Void
    let exit: @MainActor @Sendable () -> Void
    let nativeControls: @MainActor () -> Void
    @State private var presentation: LecturePlayerPresentation
    @State private var controlFrames: [CGRect] = []
    @State private var visibility = LectureChromeVisibility()
    @State private var visible = false

    init(recordings: RecordingsController, route: LectureRoute, window: NSWindow, open: @escaping (RecmanRecording) -> Void,
         toggle: @escaping @MainActor @Sendable (NSWindow) -> Void, exit: @escaping @MainActor @Sendable () -> Void, nativeControls: @escaping @MainActor () -> Void) {
        self.recordings = recordings
        self.route = route
        self.window = window
        self.open = open
        self.toggle = toggle
        self.exit = exit
        self.nativeControls = nativeControls
        _presentation = State(initialValue: LecturePlayerPresentation(controller: recordings.lecturePlayer, recordingID: route.recording.id))
    }

    var body: some View {
        let model = recordings.lectureModel(for: route)
        WatchProgressReader(recordings: recordings) { values in
            let progress = values.row(for: model.recording)
            LectureFullscreen(model: model, presentation: presentation, progress: progress,
                inWatchlist: LectureWatchlistPolicy.contains(model.recording, study: recordings.study, manual: recordings.manualLessons),
                canEditWatchlist: LectureControlPolicy.canEditWatchlist(
                    canEditStudy: recordings.canEditStudy && LectureWatchlistPolicy.canToggle(model.recording, manual: recordings.manualLessons, canEditManual: recordings.canAddManualLesson), progress: progress),
                mark: { recordings.setDone(model.recording, !progress.isOn) },
                toggleWatchlist: { recordings.toggleWatchlist(model.recording, courseName: model.courseName) },
                open: open,
                video: LectureInlineVideo(player: recordings.lecturePlayer, recordingID: route.recording.id,
                    onWindowClose: { recordings.leaveInlineLecture(route) }, toggleFullscreen: toggle, isLectureFullscreen: true,
                    fullscreenControlFrames: controlFrames, fullscreenActivity: { visibility.poke() })
                    .overlay {
                        LectureLoadingOverlay(presentation: presentation,
                            isOpening: recordings.isOpeningLecture(route.recording),
                            hasOpeningProblem: recordings.lectureFailure(for: route.recording)?.action == .play || recordings.access != .ready)
                            .allowsHitTesting(false)
                    }
                    .overlay {
                        LecturePlaybackStatus(recordings: recordings, presentation: presentation, recording: route.recording, open: open)
                            .environment(\.colorScheme, .dark)
                            .background(.black.opacity(0.85))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .reportZone()
                            .frame(maxWidth: 600)
                            .padding(.horizontal, LectureMetrics.fullscreenHorizontal)
                    },
                fillsAvailableSpace: true,
                menuVisibility: { visibility.menuOpen = $0 }, nativeControls: nativeControls, visibility: visibility, exit: exit,
                reportZones: { controlFrames = $0 })
        }
        .onAppear {
            visible = true
            presentation.start()
            visibility.canHide = { presentation.snapshot.state == .playing }
            visibility.pointerOverControls = {
                guard let content = window.contentView else { return false }
                let point = content.convert(window.mouseLocationOutsideOfEventStream, from: nil)
                let topPoint = CGPoint(x: point.x, y: content.bounds.height - point.y)
                return controlFrames.contains { $0.contains(topPoint) }
            }
            visibility.poke()
        }
        .onDisappear { visible = false; presentation.stop(); visibility.stop() }
        .onChange(of: presentation.snapshot.state) { _, _ in visibility.poke() }
        .onReceive(recordings.objectWillChange) { _ in Task { @MainActor in if visible { presentation.start() } } }
    }
}

private struct LectureNativeFullscreen: View {
    @ObservedObject var recordings: RecordingsController
    let model: LectureModel
    var menuVisibility: (Bool) -> Void
    let player: RecordingPlayerController
    let visibility: LectureChromeVisibility
    var reportZones: ([CGRect]) -> Void = { _ in }
    @State private var visible = false
    @State private var presentation: LecturePlayerPresentation

    init(recordings: RecordingsController, model: LectureModel, player: RecordingPlayerController,
         visibility: LectureChromeVisibility, menuVisibility: @escaping (Bool) -> Void,
         reportZones: @escaping ([CGRect]) -> Void = { _ in }) {
        self.visibility = visibility
        self.reportZones = reportZones
        self.recordings = recordings
        self.model = model
        self.menuVisibility = menuVisibility
        self.player = player
        _presentation = State(initialValue: LecturePlayerPresentation(controller: player, recordingID: model.recording.id))
    }

    var body: some View {
        WatchProgressReader(recordings: recordings) { values in
            let progress = values.row(for: model.recording)
            LectureFullscreen(model: model, presentation: presentation, progress: progress,
                              inWatchlist: LectureWatchlistPolicy.contains(model.recording, study: recordings.study, manual: recordings.manualLessons),
                              canEditWatchlist: LectureControlPolicy.canEditWatchlist(
                                canEditStudy: recordings.canEditStudy && LectureWatchlistPolicy.canToggle(model.recording, manual: recordings.manualLessons, canEditManual: recordings.canAddManualLesson), progress: progress),
                              mark: { recordings.setDone(model.recording, !progress.isOn) },
                              toggleWatchlist: { recordings.toggleWatchlist(model.recording, courseName: model.courseName) },
                              open: { recordings.playNextFromLecture($0) }, video: EmptyView(), overlaysNativeVideo: true, menuVisibility: menuVisibility, nativeControls: { player.showNativeFullscreenControls() },
                              visibility: visibility, exit: { player.performShortcut(.toggleFullScreen) }, reportZones: reportZones)
        }
        .onAppear { visible = true; presentation.start() }
        .onDisappear { visible = false; presentation.stop() }
        // Pause shows the chrome for good; resuming restarts the idle countdown.
        .onChange(of: presentation.snapshot.state) { _, _ in visibility.poke() }
        .onReceive(recordings.objectWillChange) { _ in
            Task { @MainActor in
                guard visible else { return }
                presentation.start()
            }
        }
    }
}

/// Idle auto-hide of the fullscreen chrome (mockup: the bar and the top row leave the video alone
/// while it plays). Shown by any pointer or key activity; hidden after `delay` without activity
/// only while the lecture is playing, no menu is open and the pointer is not over a control.
/// One cancellable sleeping task, so nothing runs while the chrome is hidden or the player paused.
@MainActor final class LectureChromeVisibility: ObservableObject {
    @Published private(set) var visible = true
    static let delay: Duration = .seconds(3)
    var menuOpen = false { didSet { if !menuOpen { poke() } } }
    /// A chrome control has keyboard focus: the bar stays up, or a keyboard user would be left
    /// on an invisible, unclickable control. Leaving the control restarts the countdown.
    var controlFocused = false { didSet { if controlFocused { poke() } else if oldValue { poke() } } }
    /// Playing and nothing else needs the chrome; set by the owner from the presentation state.
    var canHide: () -> Bool = { false }
    var pointerOverControls: () -> Bool = { false }
    /// Pushes the state to the AppKit overlay, whose hit test must let everything through while hidden.
    var onChange: (Bool) -> Void = { _ in }
    private var task: Task<Void, Never>?
    private let sleep: @Sendable (Duration) async throws -> Void

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// Activity: show, and restart the idle countdown when hiding is possible.
    func poke() {
        task?.cancel()
        set(true)
        guard canHide(), !menuOpen, !controlFocused else { return }
        let sleep = self.sleep
        task = Task { @MainActor [weak self] in
            try? await sleep(Self.delay)
            guard !Task.isCancelled, let self else { return }
            if self.canHide(), !self.menuOpen, !self.controlFocused, !self.pointerOverControls() {
                self.set(false)
                NSCursor.setHiddenUntilMouseMoves(true)
            } else { self.poke() }
        }
    }

    func stop() { task?.cancel(); task = nil; set(true) }

    private func set(_ value: Bool) {
        guard visible != value else { return }
        visible = value
        onChange(value)
    }
}

private struct ChromeFade: ViewModifier {
    @ObservedObject var visibility: LectureChromeVisibility
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.opacity(visibility.visible ? 1 : 0).allowsHitTesting(visibility.visible)
            .animation(reduceMotion ? nil : BeepbarStyle.Motion.ease(0.3), value: visibility.visible)
    }
}

extension View {
    @ViewBuilder func chromeFade(_ visibility: LectureChromeVisibility?) -> some View {
        if let visibility { modifier(ChromeFade(visibility: visibility)) } else { self }
    }
}

/// Transparent outside the board's controls, so AVKit still receives pointer input. The window
/// intercepts its existing key, pinch and pan events before hit testing, as it always did.
final class LectureFullscreenOverlay: NSHostingView<AnyView> {
    nonisolated(unsafe) var menuOpen = false
    /// Mirrors `chrome.visible` for the hit test: a hidden bar must not swallow clicks meant for the video.
    nonisolated(unsafe) var chromeHidden = false
    /// Laid-out control frames (top-left origin, this view's space) reported by the chrome. Empty
    /// until the first layout; then `containsControl(x:top:)` uses them instead of the fixed zones.
    nonisolated(unsafe) var controlFrames: [CGRect] = []
    let chrome = LectureChromeVisibility()

    /// The chrome's own layout is the source of truth; the fixed zones remain only as the
    /// pre-layout fallback. The tolerance keeps a click that lands a hair off a button working.
    nonisolated func containsControl(x: CGFloat, top: CGFloat) -> Bool {
        if menuOpen { return true }
        guard !controlFrames.isEmpty else {
            return Self.containsControl(x: x, top: top, width: onMainThread.bounds.width, height: onMainThread.bounds.height, menuOpen: false)
        }
        return controlFrames.contains { $0.insetBy(dx: -Self.hitSlop, dy: -Self.hitSlop).contains(CGPoint(x: x, y: top)) }
    }
    nonisolated static let hitSlop: CGFloat = 8

    /// The fullscreen window may not be key right after the transition (observed in a synthetic
    /// run); the first click on a control must act, not just focus the window.
    nonisolated override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    nonisolated static var appKitSuperclass: AnyClass { NSHostingView<AnyView>.self }

    // AppKit callback: no isolation or executor check (#30, #241), see AppKitMainThread.swift.
    nonisolated override func hitTest(_ point: NSPoint) -> NSView? {
        guard !chromeHidden else { return nil }
        let local = onMainThread.convert(point, from: onMainThread.superview)
        let top = onMainThread.isFlipped ? local.y : onMainThread.bounds.height - local.y
        guard containsControl(x: local.x, top: top) else { return nil }
        // The overlay itself, not SwiftUI's inner hit view: AppKit asks the view under the pointer
        // `acceptsFirstMouse`, and an inner view says no, so the first click after the Space
        // transition only focused the window and the controls looked dead (#335 bug 14). The
        // hosting view routes the event to the SwiftUI control either way.
        return AppKitSuper.hitTest(self, point, superclass: Self.appKitSuperclass) == nil ? nil : self
    }

    /// Wires the idle timer to the player window's activity and the presentation's state.
    /// Called on the main actor right after the overlay is added to the video view.
    @MainActor func startAutoHide(isPlaying: @escaping @MainActor () -> Bool, window: RecordingPlayerWindow?) {
        // The chrome is laid out from the view's real bounds: a safe-area inset (notch, auto-hidden
        // menu bar) would shift the controls away from where the hit zones were computed (#382).
        safeAreaRegions = []
        chrome.onChange = { [weak self] visible in self?.chromeHidden = !visible }
        chrome.canHide = isPlaying
        chrome.pointerOverControls = { [weak self] in
            guard let self, let window = self.window else { return false }
            let local = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let top = self.isFlipped ? local.y : self.bounds.height - local.y
            return self.containsControl(x: local.x, top: top)
        }
        window?.acceptsMouseMovedEvents = true
        window?.activityHandler = { [weak chrome] in chrome?.poke() }
        chrome.poke()
    }

    @MainActor func stopAutoHide(window: RecordingPlayerWindow?) {
        window?.activityHandler = nil
        chrome.stop()
    }

    nonisolated static func containsControl(x: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat, menuOpen: Bool = false) -> Bool {
        menuOpen || top <= LectureMetrics.fullscreenTop || top >= height - LectureMetrics.fullscreenBottom - LectureMetrics.fullscreenHeight ||
            (x >= width - ComponentMetrics.nextCard.width - LectureMetrics.fullscreenHorizontal && top >= LectureMetrics.slideTop && top <= LectureMetrics.slideTop + LectureMetrics.slideBottom)
    }
}

extension RecordingPlayerController {
    /// Rebuild chrome for the new recording, including when Next is used in fullscreen. The
    /// exact same AVPlayerView stays attached to the exact same RecordingPlayerWindow.
    func configureLectureFullscreen(recordings: RecordingsController, model: LectureModel?) {
        showNativeFullscreenControls()
        makeLectureFullscreenOverlay = nil
        guard let model else { return }
        makeLectureFullscreenOverlay = { [weak self, weak recordings] in
            guard let self, let recordings else { return NSView() }
            self.installLectureStudyCommands(recordings: recordings, model: model)
            let overlay = LectureFullscreenOverlay(rootView: AnyView(EmptyView()))
            overlay.rootView = AnyView(LectureNativeFullscreen(recordings: recordings, model: model, player: self, visibility: overlay.chrome,
                menuVisibility: { [weak overlay] in overlay?.menuOpen = $0; overlay?.chrome.menuOpen = $0 },
                reportZones: { [weak overlay] in overlay?.controlFrames = $0 }))
            return overlay
        }
        updateLectureFullscreenOverlay()
    }

    /// Restore AVKit's exact controls style before exposing its panel, including native PiP.
    /// macOS AVPlayerView has no public start-PiP API; the dedicated PiP chip exposes that
    /// system control directly rather than using an undocumented selector. Reentry restores chrome.
    func showNativeFullscreenControls() {
        (lectureFullscreenOverlay as? LectureFullscreenOverlay)?.stopAutoHide(window: window as? RecordingPlayerWindow)
        lectureFullscreenOverlay?.removeFromSuperview()
        lectureFullscreenOverlay = nil
        if let style = lectureNativeControlsStyle, let view = playerView,
           view.responds(to: NSSelectorFromString("setControlsStyle:")) {
            view.setValue(style, forKey: "controlsStyle")
        }
        lectureNativeControlsStyle = nil
        (window as? RecordingPlayerWindow)?.lectureStudyHandler = nil
    }

    private func installLectureStudyCommands(recordings: RecordingsController, model: LectureModel) {
        let owner = recordings.manualLessonOwner
        (window as? RecordingPlayerWindow)?.lectureStudyHandler = { [weak self, weak recordings] command in
            guard let self, self.recordingID == model.recording.id, let recordings,
                  recordings.manualLessonOwner == owner else { return }
            let progress = RecordingsPresentation.WatchValues(recordings.watchProgress, canEdit: recordings.canEditProgress).row(for: model.recording)
            switch command {
            case .done:
                if progress.checkboxEnabled { recordings.setDone(model.recording, !progress.isOn) }
            case .watchlist:
                if LectureControlPolicy.canEditWatchlist(canEditStudy: recordings.canEditStudy &&
                    LectureWatchlistPolicy.canToggle(model.recording, manual: recordings.manualLessons, canEditManual: recordings.canAddManualLesson), progress: progress) {
                    recordings.toggleWatchlist(model.recording, courseName: model.courseName)
                }
            }
        }
    }

    /// Fullscreen notifications carry no synchronous access to main-actor state (#30).
    nonisolated func windowDidEnterFullScreen(_ notification: Notification) {
        guard let entered = notification.object as? NSWindow else { return }
        Task { @MainActor [weak self] in
            guard let self, self.window === entered else { return }
            self.updateLectureFullscreenOverlay()
        }
    }

    nonisolated func windowDidExitFullScreen(_ notification: Notification) {
        guard let exited = notification.object as? NSWindow else { return }
        Task { @MainActor [weak self] in
            guard let self, self.window === exited, !exited.styleMask.contains(.fullScreen) else { return }
            self.showNativeFullscreenControls()
            self.sessionEvent(.fullscreenExited)
        }
    }

#if DEBUG
    /// Harness only (`--lecture-fullscreen-sim`): the fullscreen chrome in an ordinary window, so a
    /// screenshot never takes the Mac's display into a full-screen Space.
    func simulateLectureFullscreenForPreview() {
        presentNativeVideo(keepingNativeControls: false)
        window?.setContentSize(NSSize(width: 1440, height: 900))
        window?.center()
        updateLectureFullscreenOverlay(simulated: true)
        fputs("lecture-fullscreen-window \(window?.windowNumber ?? 0)\n", stderr)
    }
#endif

    private func updateLectureFullscreenOverlay(simulated: Bool = false) {
        showNativeFullscreenControls()
        guard simulated || window?.styleMask.contains(.fullScreen) == true, let view = playerView,
              let overlay = makeLectureFullscreenOverlay?() else { return }
        // AVKit uses a floating fullscreen panel even with inline style. Hide it only
        // for the lifetime of our chrome, and restore the exact style on every removal.
        guard view.responds(to: NSSelectorFromString("controlsStyle")),
              view.responds(to: NSSelectorFromString("setControlsStyle:")) else { return }
        lectureNativeControlsStyle = view.value(forKey: "controlsStyle") as? Int
        view.setValue(0, forKey: "controlsStyle")
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.width, .height]
        view.addSubview(overlay)
        lectureFullscreenOverlay = overlay
        (overlay as? LectureFullscreenOverlay)?.startAutoHide(isPlaying: { [weak self] in self?.isPlaying == true },
                                                              window: window as? RecordingPlayerWindow)
        // Controls and key shortcuts need the key window; fullscreen can leave focus elsewhere
        // (bug 14): activate the app too, since the Space transition may leave another app active.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
