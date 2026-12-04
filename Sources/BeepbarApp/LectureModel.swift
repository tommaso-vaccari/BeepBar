import Foundation
import BeepbarCore

/// Value-only lecture header and neighbours. Input is the loaded course list, never a search
/// result: filtering a table must not change what Previous and Next mean (#341). The caller
/// supplies a single Moodle course, including its linked Webex lessons, or just the current
/// recording for an unassigned Webex lesson. Webex rows use a reserved archive code/year, so
/// filtering by those fields would incorrectly remove linked lessons from a course.
nonisolated struct LectureModel: Equatable {
    let recording: RecmanRecording
    let courseName: String
    let abbreviation: String
    let hueIndex: Int
    let previous: RecmanRecording?
    let next: RecmanRecording?
    let upcoming: [RecmanRecording]

    static func make(recording: RecmanRecording, courseName: String, abbreviation: String,
                     hueIndex: Int, lessons: [RecmanRecording]) -> Self {
        let identity = RecordingsStudyState.identity(recording)
        let ordered = lessons.sorted { $0.recordedAt == $1.recordedAt ? $0.id < $1.id : $0.recordedAt < $1.recordedAt }
        let index = ordered.firstIndex { RecordingsStudyState.identity($0) == identity }
        let previous = index.flatMap { $0 > 0 ? ordered[$0 - 1] : nil }
        let next = index.flatMap { $0 + 1 < ordered.count ? ordered[$0 + 1] : nil }
        let upcoming = index.map { Array(ordered.dropFirst($0 + 1)) } ?? []
        return Self(recording: recording, courseName: courseName, abbreviation: abbreviation,
                    hueIndex: hueIndex, previous: previous, next: next, upcoming: upcoming)
    }

    var title: String { RecmanPresentation.title(recording) }
    var date: String { Self.day(recording.recordedAt) }
    var duration: String { recording.minutes.map(Self.minutes) ?? recording.duration }

    static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: BeepbarStyle.locale).weekday(.abbreviated).day().month(.abbreviated))
    }

    static func minutes(_ minutes: Int) -> String {
        let value = max(0, minutes)
        return value >= 60 ? "\(value / 60) h \(String(format: "%02d", value % 60))" : "\(value) min"
    }

    /// Unknown or non-finite times never become a misleading zero-length recording or trap.
    static func clock(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        let value = Int(seconds)
        let tail = String(format: "%02d:%02d", value / 60 % 60, value % 60)
        return value >= 3600 ? "\(value / 3600):\(tail)" : "\(value / 60):" + String(format: "%02d", value % 60)
    }

    /// Completion is the committed mark, not a rounded percentage. An un-ticked lecture stays
    /// below 100%, including one whose playback reached its end.
    static func status(_ progress: RecordingsPresentation.WatchRow, minutes: Int?) -> String {
        guard progress.known else { return tr("Progresso non disponibile", "Progress unavailable") }
        if progress.isOn { return tr("Fatta", "Done") }
        if let minutes, progress.fraction > 0 {
            let fraction = progress.fraction.isFinite ? min(1, max(0, progress.fraction)) : 0
            let left = Self.minutes(Int((Double(minutes) * (1 - fraction)).rounded()))
            return tr("\(left) rimasti", "\(left) left")
        }
        return tr("Da guardare", "To watch")
    }
}

/// Every chrome action has one dispatch entry. Keyboard input retains the existing key parser,
/// including layout fallback, repeat policy, digit jumps, long skips and all zoom chords.
nonisolated enum LecturePlayerAction: Equatable {
    case shortcut(PlayerShortcut)
    case speed(Float)
    case audio(Int)
    case nativeControls

    @MainActor func perform(on player: some LecturePlayerActionTarget) {
        switch self {
        case .shortcut(let shortcut): player.performShortcut(shortcut)
        case .speed(let value): player.selectSpeed(value)
        case .audio(let index): player.audioSegmentClicked(index)
        case .nativeControls: player.bringToFront()
        }
    }
}

/// Pure enablement shared by the rendered controls and proving tests. Fullscreen/native
/// controls remain reachable during loading and failure; transport requires a ready item.
nonisolated enum LectureControlPolicy {
    enum State: Equatable { case signedOut, loading, paused, playing, failed }

    static func enabled(_ action: LecturePlayerAction, state: State) -> Bool {
        switch action {
        case .nativeControls, .shortcut(.toggleFullScreen): return state != .signedOut
        default: return state == .paused || state == .playing
        }
    }

    static func canEditWatchlist(canEditStudy: Bool, progress: RecordingsPresentation.WatchRow) -> Bool {
        canEditStudy && progress.known && !progress.pending
    }
}

/// The exact existing controller surface used by the chrome. Conformance contains no new
/// implementation: each action calls today's method, and a recording spy can prove dispatch.
@MainActor protocol LecturePlayerActionTarget: AnyObject {
    func performShortcut(_ shortcut: PlayerShortcut)
    func selectSpeed(_ speed: Float)
    func audioSegmentClicked(_ index: Int)
    func bringToFront()
}

extension RecordingPlayerController: LecturePlayerActionTarget {}

/// The three transport buttons are data consumed by the view, rather than a second manually
/// maintained action map. Tests exercise every case through the same dispatch as a click.
nonisolated enum LectureTransportControl: String, CaseIterable, Identifiable {
    case playPause, backward, forward
    var id: String { rawValue }
    var action: LecturePlayerAction {
        switch self {
        case .playPause: .shortcut(.togglePlayPause)
        case .backward: .shortcut(.skip(-RecordingPlayerPolicy.shortSkip))
        case .forward: .shortcut(.skip(RecordingPlayerPolicy.shortSkip))
        }
    }
    func symbol(playing: Bool) -> String {
        switch self {
        case .playPause: playing ? "pause.fill" : "play.fill"
        case .backward: "gobackward.10"
        case .forward: "goforward.10"
        }
    }
    func label(playing: Bool) -> String {
        switch self {
        case .playPause: playing ? tr("Pausa", "Pause") : tr("Riproduci", "Play")
        case .backward: tr("Indietro di 10 secondi (←)", "Back 10 seconds (←)")
        case .forward: tr("Avanti di 10 secondi (→)", "Forward 10 seconds (→)")
        }
    }
}

/// Linked Webex lessons store membership separately from archive bookmarks. Unassigned
/// lessons stay in Watchlist and cannot be removed by its toggle (existing controller rule).
nonisolated enum LectureWatchlistPolicy {
    static func contains(_ recording: RecmanRecording, study: RecordingsStudyState, manual: ManualWebexLessons) -> Bool {
        ManualWebexLesson.isManual(recording) ? manual.lesson(id: recording.id)?.isWatchlisted == true : study.contains(recording)
    }
    static func canToggle(_ recording: RecmanRecording, manual: ManualWebexLessons, canEditManual: Bool) -> Bool {
        guard ManualWebexLesson.isManual(recording) else { return true }
        return canEditManual && manual.lesson(id: recording.id)?.courseID != nil
    }
}
