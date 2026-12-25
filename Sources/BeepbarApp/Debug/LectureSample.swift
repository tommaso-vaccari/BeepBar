#if DEBUG
import SwiftUI
import AppKit
import BeepbarCore

/// The three boards' synthetic data. Never enabled by real playback and never written to a
/// controller/store. The board hue matches HomeSample.boardHues[101] (NAML purple).
@MainActor enum LectureSample {
    static let boardHue = 1
    static let titles = ["Gradient descent and momentum", "Adam and adaptive methods", "Stochastic gradient descent", "Neural networks", "Backpropagation", "Automatic differentiation", "Physics-informed neural networks", "Convolutional networks", "Training in practice", "Graph neural networks"]
    static var lessons: [RecmanRecording] {
        let days = [(10,29), (11,3), (11,5), (11,10), (11,12), (11,17), (11,19), (11,24), (11,26), (12,1)]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        return titles.enumerated().map { index, title in
            RecmanRecording(id: "lecture-board-\(index + 15)", courseCode: "054321", academicYear: 2026,
                            title: title,
                            recordedAt: calendar.date(from: DateComponents(year: 2026, month: days[index].0, day: days[index].1, hour: 12))!,
                            kind: "", duration: "\(90 + (index + 15) % 9) min", size: nil,
                            previewURL: URL(string: "https://example.invalid/lecture/\(index + 15)")!)
        }
    }

    static var model: LectureModel {
        LectureModel.make(recording: PreviewFlags.lectureState == "course-end" ? lessons[lessons.count - 1] : lessons[0], courseName: "Numerical Analysis for Machine Learning", abbreviation: "NAML", hueIndex: boardHue, lessons: lessons, numberOffset: 14)
    }

    private static var previewWindow: NSWindow?

    /// `--page=lecture` inside the real shell (sidebar, toolbar), as AppLecture draws it: the shell's
    /// lecture page shows `LectureSampleView` instead of reaching for the recordings controller.
    static var shellMode: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--ui-preview") && arguments.contains("--shell-preview") && arguments.contains("--page=lecture")
    }

    /// The route the shell opens in `shellMode`: lesson 15 of NAML.
    static var route: LectureRoute { LectureRoute(recording: lessons[0], courseID: 101) }

    /// Isolated --page=lecture|player dispatch for ShellPreview.start to call before its
    /// standard page switch. All inputs are synthetic and --ui-preview is mandatory.
    @discardableResult static func startPreviewIfRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        guard arguments.contains("--ui-preview"), arguments.contains("--shell-preview"),
              let page = arguments.first(where: { $0 == "--page=lecture-window" || $0 == "--page=player" }) else { return false }
        let fullscreen = page == "--page=player"
        let dark = (arguments.contains("--gallery-scheme=dark") || arguments.contains("--appearance=dark"))
        let size = fullscreen ? NSSize(width: 1440, height: 900) : NSSize(width: 1020, height: 736)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: fullscreen ? [.borderless] : [.titled, .closable, .resizable], backing: .buffered, defer: false)
        // Harness only: the fullscreen player is a 1440x900 board with no title bar in the mockup; a borderless
        // window makes the capture exactly the board so the fidelity compare is not shifted by 32 pt.
        window.title = fullscreen ? tr("Player · Anteprima", "Player · Preview") : tr("Lezione · Anteprima", "Lecture · Preview")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: board(dark: dark, fullscreen: fullscreen))
        window.center()
        window.makeKeyAndOrderFront(nil)
        previewWindow = window
        fputs("lecture-preview-window \(window.windowNumber)\n", stderr)
        fputs("shell-preview-window \(window.windowNumber)\n", stderr)
        Task { @MainActor in await PreviewFlags.announceReady() }
        return true
    }

    static func board(dark: Bool = false, fullscreen: Bool = false) -> some View {
        LectureSampleView(dark: dark, fullscreen: fullscreen)
    }
}

/// The isolated harness entry. Orchestrator can host board() for --page=lecture / player.
/// State changes are in memory so marking and Watchlist can be checked without an account.
struct LectureSampleView: View {
    let dark: Bool
    let fullscreen: Bool
    @StateObject private var progress = RecordingsWatchProgressModel()
    @State private var bookmarked = true
    @State private var localPlayer: RecordingPlayerController?
    @StateObject private var player: LecturePlayerPresentation

    /// Optional local media exercises the real embedded surface without a resolver, account,
    /// course store, system Now Playing publication or installed-app defaults.
    init(dark: Bool, fullscreen: Bool) {
        self.dark = dark
        self.fullscreen = fullscreen
        let path = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--lecture-video=") }.map { String($0.dropFirst("--lecture-video=".count)) }
        if let path, path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) {
            let defaults = UserDefaults(suiteName: "BeepbarInlinePreview-" + UUID().uuidString)!
            defaults.register(defaults: [RecordingsController.controlCenterKey: false])
            let engine = RecordingPlayerController(frameAutosaveName: nil, defaults: defaults)
            engine.prefersInlinePlayback = true
            _localPlayer = State(initialValue: engine)
            _player = StateObject(wrappedValue: LecturePlayerPresentation(controller: engine, recordingID: "lecture-board-15"))
        } else {
            _localPlayer = State(initialValue: nil)
            _player = StateObject(wrappedValue: LecturePlayerPresentation(controller: nil, recordingID: "lecture-board-15",
                sample: .init(state: PreviewFlags.lectureState == "playing" ? .playing : .paused,
                              position: ["end", "course-end"].contains(PreviewFlags.lectureState) ? 5760 : 3571, duration: 5760, speed: 1.5, support: .all, audio: .on(.levelled))))
        }
    }

    @ViewBuilder private var video: some View {
        if let localPlayer { LectureInlineVideo(player: localPlayer, recordingID: "lecture-board-15", onWindowClose: { localPlayer.close() }) }
        else { ComponentLectureSampleSlide(compact: !fullscreen) }
    }

    var body: some View {
        let model = LectureSample.model
        let values = RecordingsPresentation.WatchValues(progress, canEdit: true)
        Group {
            if fullscreen {
                LectureFullscreen(model: model, presentation: player, progress: values.row(for: model.recording),
                                  inWatchlist: bookmarked, canEditWatchlist: true,
                                  mark: { mark(model.recording) }, toggleWatchlist: { bookmarked.toggle() }, open: { _ in }, video: video)
            } else {
                LecturePage(model: model, presentation: player, values: values, canEditStudy: true,
                            isWatchlisted: { _ in bookmarked }, setDone: { recording, _ in mark(recording) },
                            toggleWatchlist: { _ in bookmarked.toggle() }, open: { _ in },
                            video: video, materials: sampleMaterials, isNew: { $0.id == "lecture-board-24" }, showsAudioMenu: dark)
            }
        }
        .preferredColorScheme(dark ? .dark : .light)
        .onAppear {
            if let localPlayer, !localPlayer.isOpen,
               let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--lecture-video=") }) {
                localPlayer.makeLectureFullscreenOverlay = {
                    let overlay = LectureFullscreenOverlay(rootView: AnyView(EmptyView()))
                    overlay.rootView = AnyView(LectureFullscreen(model: model, presentation: player,
                        progress: values.row(for: model.recording), inWatchlist: bookmarked, canEditWatchlist: true,
                        mark: { mark(model.recording) }, toggleWatchlist: { bookmarked.toggle() }, open: { _ in },
                        video: EmptyView(), overlaysNativeVideo: true,
                        menuVisibility: { [weak overlay] in overlay?.menuOpen = $0; overlay?.chrome.menuOpen = $0 },
                        nativeControls: { localPlayer.showNativeFullscreenControls() }, visibility: overlay.chrome,
                        exit: { localPlayer.performShortcut(.toggleFullScreen) },
                        reportZones: { [weak overlay] in overlay?.controlFrames = $0 }))
                    return overlay
                }
                localPlayer.play(URL(fileURLWithPath: String(argument.dropFirst("--lecture-video=".count))),
                    title: model.title, cookies: [], startAt: nil, recordingID: model.recording.id, metadata: nil)
                player.start()
                if ProcessInfo.processInfo.arguments.contains("--lecture-fullscreen-sim") {
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2))
                        localPlayer.simulateLectureFullscreenForPreview()
                        if ProcessInfo.processInfo.arguments.contains("--lecture-fullscreen-sim-close") {
                            try? await Task.sleep(for: .seconds(2))
                            localPlayer.window?.close()
                        }
                    }
                }
            }
            progress.setEntries([:], for: LectureSample.lessons.map(RecordingsStudyState.identity))
            progress.setLive(["end", "course-end"].contains(PreviewFlags.lectureState) ? 1 : 0.62,
                             for: RecordingsStudyState.identity(model.recording))
            if PreviewFlags.lectureDone {
                progress.setEntry(RecordingWatchProgress.setManual(progress.entry(for: model.recording), done: true),
                                  for: RecordingsStudyState.identity(model.recording))
            }
            if let key = RecmanCourseKey(courseCode: model.recording.courseCode, academicYear: model.recording.academicYear) {
                progress.setSummary(CourseWatchSummary(done: 14, total: 24, remainingMinutes: 890, unknownDurationCount: 0, next: model.recording), for: key)
            }
        }
        .onDisappear { player.stop(); localPlayer?.close(); localPlayer?.makeLectureFullscreenOverlay = nil }
    }

    private func mark(_ recording: RecmanRecording) {
        let entry = RecordingWatchProgress.setManual(progress.entry(for: recording), done: !progress.isCompleted(recording))
        progress.setEntry(entry, for: RecordingsStudyState.identity(recording))
    }

    private var sampleMaterials: some View {
        VStack(spacing: 0) {
            material("Lecture 15 - Gradient descent.pdf", "pdf", tr("Slide · 3,1 MB", "Slides · 3.1 MB"))
            material("Lab 06 - Gradient descent.ipynb", "ipynb", tr("Esercitazioni · 420 KB", "Labs · 420 KB"))
            material("Appunti L15.md", "md", tr("I tuoi file · 12 KB", "Your files · 12 KB"))
        }
    }

    private func material(_ name: String, _ ext: String, _ detail: String) -> some View {
        HStack(spacing: ComponentMetrics.row.gap) {
            ComponentFileIcon(fileExtension: ext)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body))
                Text(detail).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            }
            Spacer(minLength: 0)
        }.frame(height: ComponentMetrics.row.height).padding(.horizontal, ComponentMetrics.header.horizontal)
    }
}

#Preview("AppLecture") { LectureSample.board().frame(width: 1020, height: 736) }
#Preview("AppLectureDark") { LectureSample.board(dark: true).frame(width: 1020, height: 736) }
#Preview("AppPlayer") { LectureSample.board(fullscreen: true).frame(width: 1440, height: 900) }
#endif
