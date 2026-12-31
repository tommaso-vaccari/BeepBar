import Foundation
import AppKit
import BeepbarCore
import BeepbarEngine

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
    /// Each archive lesson's place in its course (`RecmanPresentation.numbers`), the number the
    /// course page's rows and the header write. Linked (manual) lessons have none.
    var numbers: [String: Int] = [:]

    static func make(recording: RecmanRecording, courseName: String, abbreviation: String,
                     hueIndex: Int, lessons: [RecmanRecording], numberOffset: Int = 0) -> Self {
        let identity = RecordingsStudyState.identity(recording)
        let ordered = lessons.sorted { $0.recordedAt == $1.recordedAt ? $0.id < $1.id : $0.recordedAt < $1.recordedAt }
        let index = ordered.firstIndex { RecordingsStudyState.identity($0) == identity }
        let previous = index.flatMap { $0 > 0 ? ordered[$0 - 1] : nil }
        let next = index.flatMap { $0 + 1 < ordered.count ? ordered[$0 + 1] : nil }
        let upcoming = index.map { Array(ordered.dropFirst($0 + 1)) } ?? []
        // `numberOffset` lets a synthetic fixture that lists only the tail of a course number from its real place.
        let numbers = RecmanPresentation.numbers(lessons.filter { !ManualWebexLesson.isManual($0) }).mapValues { $0 + numberOffset }
        return Self(recording: recording, courseName: courseName, abbreviation: abbreviation,
                    hueIndex: hueIndex, previous: previous, next: next, upcoming: upcoming, numbers: numbers)
    }

    /// «15 · Gradient descent», or «Lezione 15» when the title is empty (`lrow`, course mode: the
    /// «Prossime lezioni» rows, like the course page's). A lesson without a number keeps its title.
    func rowTitle(_ lesson: RecmanRecording) -> String {
        let name = lesson.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = numbers[lesson.id] else { return RecmanPresentation.title(lesson) }
        return name.isEmpty || name == lesson.kind ? tr("Lezione \(number)", "Lesson \(number)") : "\(number) · \(name)"
    }

    /// «Lezione 15 · Gradient descent»: the page header's and the full-screen bar's long form.
    func fullTitle(_ lesson: RecmanRecording) -> String {
        let name = lesson.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = numbers[lesson.id], !name.isEmpty, name != lesson.kind else { return RecmanPresentation.title(lesson) }
        return tr("Lezione \(number) · \(name)", "Lesson \(number) · \(name)")
    }

    var title: String { fullTitle(recording) }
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

    /// The position as VoiceOver should say it: "12 min 5 s of 1 h 30 min". Unknown or invalid
    /// times drop the part they cannot say, so the scrubber never announces a bogus "0".
    static func spokenPosition(_ position: TimeInterval?, duration: TimeInterval?) -> String {
        func say(_ seconds: TimeInterval?) -> String? {
            guard let seconds, seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return nil }
            let total = Int(seconds)
            let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
            if h > 0 { return m == 0 && s == 0 ? "\(h) h" : s == 0 ? "\(h) h \(m) min" : "\(h) h \(m) min \(s) s" }
            if m > 0 { return s == 0 ? "\(m) min" : "\(m) min \(s) s" }
            return "\(s) s"
        }
        switch (say(position), say(duration)) {
        case let (now?, total?): return tr("\(now) su \(total)", "\(now) of \(total)")
        case let (now?, nil): return now
        case let (nil, total?): return tr("durata \(total)", "duration \(total)")
        default: return tr("Posizione non disponibile", "Position unavailable")
        }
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

/// A shell route retains the selected value, not a row index in a filtered search result.
/// Moodle ID disambiguates courses sharing the same archive; unassigned links stay singletons.
nonisolated struct LectureRoute: Hashable, Sendable {
    let recording: RecmanRecording
    let courseID: Int64?
    var owner: Int? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        RecordingsStudyState.identity(lhs.recording) == RecordingsStudyState.identity(rhs.recording) && lhs.courseID == rhs.courseID && lhs.owner == rhs.owner
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(RecordingsStudyState.identity(recording))
        hasher.combine(courseID)
        hasher.combine(owner)
    }

    static func make(recording: RecmanRecording, preferredID: Int64?, courses: [RemoteCourseSummary], manual: ManualWebexLessons, owner: Int? = nil) -> Self {
        let id: Int64?
        if ManualWebexLesson.isManual(recording) {
            id = manual.lesson(id: recording.id)?.courseID
        } else {
            id = RecordingsController.playbackCourse(for: recording, preferredID: preferredID, in: courses)?.id
        }
        return Self(recording: recording, courseID: id, owner: owner)
    }

    /// Only the selected course's loaded archive and linked rows participate. A missing selected
    /// row (e.g. an old bookmark) remains playable without inventing a neighbour in another course.
    static func scope(recording: RecmanRecording, courseID: Int64?, archive: [RecmanRecording], linked: [RecmanRecording]) -> [RecmanRecording] {
        guard courseID != nil else { return [recording] }
        var identities = Set<String>()
        return (archive + linked + [recording]).filter { identities.insert(RecordingsStudyState.identity($0)).inserted }
    }
}

/// Watchlist is additive only while Lecture fullscreen chrome exists. Done is button-only
/// in the native window: F and Shift-F both belong to the existing fullscreen parser.
nonisolated enum LectureStudyShortcut: Equatable {
    case done, watchlist

    static func resolve(key: String?, modifiers: NSEvent.ModifierFlags) -> Self? {
        let chord = modifiers.intersection([.command, .shift, .control, .option])
        if key?.lowercased() == "d", chord == .command { return .watchlist }
        return nil
    }
}

/// Only an explicit shell Play opts into Lecture chrome; identity/account checks also cover
/// recovery and audio restarts. A legacy Play clears the route before any async lookup.
nonisolated enum LectureOverlayPolicy {
    static func installs(route: LectureRoute?, recording: RecmanRecording, owner: Int?) -> Bool {
        guard let route, let owner else { return false }
        return route.owner == owner && RecordingsStudyState.identity(route.recording) == RecordingsStudyState.identity(recording)
    }
}

/// One bounded, value-keyed snapshot. Progress ticks do not sort lessons or allocate a palette;
/// changed metadata, loaded listings, linked lessons, course IDs or account invalidate it.
nonisolated struct LectureModelCache {
    struct Input: Equatable {
        let route: LectureRoute
        let recording: RecmanRecording
        let courseName: String
        let courseIDs: [Int64]
        /// The engine's colours (#918 B05-F02); a course it has not published falls back to ID order.
        let hues: [Int64: Int]
        let archive: [RecmanRecording]
        let linked: [RecmanRecording]
    }
    private var input: Input?
    private var model: LectureModel?

    mutating func resolve(_ next: Input) -> LectureModel {
        if input == next, let model { return model }
        let hues = CoursePalette.resolve(courseIDs: next.courseIDs, chosen: next.hues).indices
        let result = LectureModel.make(recording: next.recording, courseName: next.courseName,
            abbreviation: CourseAbbreviation.make(next.courseName), hueIndex: next.route.courseID.flatMap { hues[$0] } ?? 0,
            lessons: LectureRoute.scope(recording: next.recording, courseID: next.route.courseID, archive: next.archive, linked: next.linked))
        input = next
        model = result
        return result
    }
}
