import SwiftUI
import BeepbarCore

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

    var body: some View {
        LectureBoundScreen(recordings: recordings, model: model, player: player, open: open,
                           video: { video }, materials: { materials })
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

    init(recordings: RecordingsController, model: LectureModel, player: RecordingPlayerController?,
         open: @escaping (RecmanRecording) -> Void,
         @ViewBuilder video: () -> Video, @ViewBuilder materials: () -> Materials) {
        self.recordings = recordings
        self.model = model
        self.open = open
        self.video = video()
        self.materials = materials()
        _presentation = State(initialValue: LecturePlayerPresentation(controller: player, recordingID: model.recording.id))
    }

    var body: some View {
        WatchProgressReader(recordings: recordings) { values in
            LecturePage(model: model, presentation: presentation, values: values,
                        canEditStudy: recordings.canEditStudy && LectureWatchlistPolicy.canToggle(model.recording, manual: recordings.manualLessons, canEditManual: recordings.canAddManualLesson),
                        isWatchlisted: { LectureWatchlistPolicy.contains($0, study: recordings.study, manual: recordings.manualLessons) },
                        setDone: { recordings.setDone($0, $1) },
                        toggleWatchlist: { recordings.toggleWatchlist($0, courseName: model.courseName) },
                        open: open, video: video, materials: materials, problem: recordings.studyProblem)
        }
        .onAppear { visible = true; presentation.start() }
        .onDisappear { visible = false; presentation.stop() }
        // Audio recovery/state changes publish through the existing recordings controller.
        .onReceive(recordings.objectWillChange) { _ in
            Task { @MainActor in
                guard visible else { return }
                presentation.start()
            }
        }
    }
}

/// The board composition receives values/callbacks only, so DEBUG fixtures use exactly the
/// same page as live content. The loaded ordering is prepared outside the progress reader.
struct LecturePage<Video: View, Materials: View>: View {
    let model: LectureModel
    let presentation: LecturePlayerPresentation
    let values: RecordingsPresentation.WatchValues
    let canEditStudy: Bool
    let isWatchlisted: (RecmanRecording) -> Bool
    let setDone: (RecmanRecording, Bool) -> Void
    let toggleWatchlist: (RecmanRecording) -> Void
    let open: (RecmanRecording) -> Void
    let video: Video
    let materials: Materials
    var showsAudioMenu = false
    var problem: BilingualText? = nil

    private var progress: RecordingsPresentation.WatchRow { values.row(for: model.recording) }

    var body: some View {
        HStack(alignment: .top, spacing: LectureMetrics.gap) {
            ScrollView {
                VStack(alignment: .leading, spacing: LectureMetrics.gap) {
                    ComponentLectureVideo(video: video, controls: LecturePlayerChrome(presentation: presentation, hueIndex: model.hueIndex, initialAudioOpen: showsAudioMenu))
                    header
                    if let problem {
                        ComponentWarningBanner(title: problem.text, subtitle: "") {}.help(problem.text)
                    }
                    ComponentSurface {
                        VStack(spacing: 0) {
                            ComponentPaneHeader(title: tr("Materiali di questa lezione", "Materials for this lesson"),
                                                note: tr("doppio clic per l'anteprima", "double-click to preview")) {}
                            materials.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    }.frame(minHeight: LectureMetrics.sidebar)
                    navigation
                }
            }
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
        }
        .padding(.horizontal, LectureMetrics.gap).padding(.bottom, LectureMetrics.gap)
        .foregroundStyle(BeepbarStyle.Tokens.label.color)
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
            ComponentButton(title: progress.isOn ? tr("Fatta", "Done") : tr("Segna come fatta", "Mark as done"), systemImage: "checkmark") {
                setDone(model.recording, !progress.isOn)
            }.disabled(!progress.checkboxEnabled)
                .keyboardShortcut("f", modifiers: .shift)
            ComponentButton(title: isWatchlisted(model.recording) ? tr("In watchlist", "In watchlist") : tr("Watchlist", "Watchlist"),
                            systemImage: isWatchlisted(model.recording) ? "bookmark.fill" : "bookmark") {
                toggleWatchlist(model.recording)
            }.disabled(!LectureControlPolicy.canEditWatchlist(canEditStudy: canEditStudy, progress: progress))
                .keyboardShortcut("d", modifiers: .command)
        }
    }

    private var navigation: some View {
        HStack(spacing: LectureMetrics.metaGap) {
            ComponentButton(title: tr("Lezione precedente", "Previous lesson"), systemImage: "chevron.left") {
                if let previous = model.previous { open(previous) }
            }.disabled(model.previous == nil)
            Spacer(minLength: 0)
            ComponentButton(title: tr("Lezione successiva", "Next lesson"), systemImage: "chevron.right") {
                if let next = model.next { open(next) }
            }.disabled(model.next == nil)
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
                        Text(RecmanPresentation.title(recording)).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body)).lineLimit(1)
                        Text(LectureModel.day(recording.recordedAt)).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption))
                            .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(recording.minutes.map(LectureModel.minutes) ?? recording.duration)
                        .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.frame(height: ComponentMetrics.row.height).padding(.horizontal, ComponentMetrics.row.horizontal)
    }
}

/// Fullscreen board chrome, using the same controller/actions and committed progress as the
/// page. The caller supplies the existing video surface; fullscreen never starts a second stream.
struct LectureFullscreen<Video: View>: View {
    let model: LectureModel
    let presentation: LecturePlayerPresentation
    let progress: RecordingsPresentation.WatchRow
    let inWatchlist: Bool
    let canEditWatchlist: Bool
    let mark: () -> Void
    let toggleWatchlist: () -> Void
    let open: (RecmanRecording) -> Void
    let video: Video

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                LectureMetrics.fullscreenBackground.color
                video.padding(.top, LectureMetrics.slideTop)
                    .padding(.bottom, LectureMetrics.slideBottom)
                    .padding(.horizontal, min(LectureMetrics.slideHorizontal, proxy.size.width * LectureMetrics.gap / LectureMetrics.fullscreenTop))
                HStack(spacing: LectureMetrics.gap) {
                    ComponentVideoChip(title: tr("Esci da schermo intero", "Exit full screen"), symbol: "chevron.left") {
                        presentation.perform(.shortcut(.toggleFullScreen))
                    }
                    Text(model.title).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, .bold)).lineLimit(1)
                    Text("\(model.abbreviation) · \(model.date)").font(BeepbarStyle.font(LectureMetrics.meta)).foregroundStyle(LectureMetrics.timeInk.color)
                    Spacer(minLength: 0)
                    ComponentVideoChip(title: inWatchlist ? tr("In watchlist", "In watchlist") : tr("Watchlist", "Watchlist"), symbol: "bookmark", action: toggleWatchlist)
                        .disabled(!canEditWatchlist).keyboardShortcut("d", modifiers: .command)
                }.frame(height: LectureMetrics.fullscreenTop).padding(.horizontal, LectureMetrics.fullscreenHorizontal)
                if let next = model.next {
                    ComponentNextCard(title: RecmanPresentation.title(next), subtitle: tr("Prossima", "Next")) { open(next) }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.top, LectureMetrics.slideTop).padding(.trailing, LectureMetrics.fullscreenHorizontal)
                }
                VStack {
                    Spacer(minLength: 0)
                    LecturePlayerChrome(presentation: presentation, hueIndex: model.hueIndex, fullscreen: true,
                                        done: progress.isOn, canMark: progress.checkboxEnabled, mark: mark)
                        .padding(.horizontal, LectureMetrics.fullscreenHorizontal).padding(.bottom, LectureMetrics.fullscreenBottom)
                }
            }.foregroundStyle(ComponentTokens.white.color)
        }
    }
}
