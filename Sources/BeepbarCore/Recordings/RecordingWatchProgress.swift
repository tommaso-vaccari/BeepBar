import Foundation

// How much of each lecture recording the student has watched in BeepBar's own player, and when a
// lecture counts as done. Everything here is a pure value or a pure static function: the app owns
// the storage (`RecordingsSeenStore`'s `progress` table), the player reports and the UI, and asks
// these rules what every report means. Foundation-only and free of app types, so the decisions are
// covered by Core tests and `scripts/recman-probe` keeps compiling this folder on its own.
//
// Product rules (approved 2026-10-11, position rule changed 2026-12-23, #635):
// - Every lecture starts at 0 %. Progress is where the student last was, so seeking back lowers
//   it. Within `RecordingPlaybackProgress.startMargin` of the start it is 0 %: not started.
// - A lecture is completed by playback only when the player is closed (window closed, `close()`,
//   or replaced by a different lecture) at or past `completionThreshold`, or by the student
//   ticking it ("done / attended in person"). Seeking past the threshold and back changes
//   nothing. Pausing, a playback failure and quitting never complete it.
// - Un-ticking keeps the progress but blocks automatic completion: from then on only a crossing
//   seen in one session (below the threshold, then at or past it, then a close there) completes
//   it, so reopening a lecture that resumes at 92 % and closing it doesn't undo the choice.
// - Watching a completed lecture again keeps it completed.
// - A bookmarked lecture leaves the Watchlist at a close at or past `watchlistRemovalThreshold`.

/// What is stored for one recording of one account: the last saved position and whether the
/// lecture is done. A recording without an entry is untouched (0 %, not done).
public struct RecordingWatchEntry: Codable, Equatable, Sendable {
    /// How a lecture became done. The raw values are persisted (`progress.completed`) and must
    /// never change: an older or newer build reads the same numbers.
    ///
    /// A reader that meets a non-null value it doesn't know (written by a newer build that added
    /// another way of completing) must treat the lecture as done, never as not done, and must not
    /// rewrite that row: turning it into nil or a known case would silently undo the student's
    /// completion once they go back to the newer build.
    public enum Completion: Int, Codable, Sendable {
        /// Closed the player at or past `RecordingWatchProgress.completionThreshold`.
        case playback = 1
        /// Ticked by the student (watched elsewhere or attended in person).
        case manual = 2
    }

    /// The position at the last checkpoint, as a fraction of the lecture in 0...1. It can go
    /// down. The name is historical (it used to be the furthest point reached) and stays because
    /// the `progress.furthest` column and the Codable key are persisted; rows written by older
    /// builds keep their value until the lecture is next played.
    public let furthest: Double
    /// Nil while the lecture is not done.
    public let completed: Completion?
    /// Set when the student un-ticks a done lecture, cleared when it becomes done again. While set,
    /// automatic completion needs an ordered crossing in one session (see `RecordingWatchSession`).
    public let autoCompletionBlocked: Bool

    /// `furthest` is clamped to 0...1 (NaN becomes 0), so a damaged stored value can't show more
    /// than 100 % or poison the remaining-hours sum.
    public init(furthest: Double = 0, completed: Completion? = nil, autoCompletionBlocked: Bool = false) {
        self.furthest = RecordingWatchProgress.clampedFraction(furthest) ?? 0
        self.completed = completed
        self.autoCompletionBlocked = autoCompletionBlocked
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(furthest: try container.decode(Double.self, forKey: .furthest),
                  completed: try container.decodeIfPresent(Completion.self, forKey: .completed),
                  autoCompletionBlocked: try container.decode(Bool.self, forKey: .autoCompletionBlocked))
    }

    /// The state of a recording nobody has watched or ticked: what a missing entry means.
    public static let untouched = RecordingWatchEntry()

    public var isCompleted: Bool { completed != nil }
}

/// What one playback session of one lecture has seen, from the moment the player opens it until it
/// is closed or replaced. Lives in memory only (the app keeps one per playing recording); the
/// stored entry changes only at checkpoints, through `RecordingWatchProgress.applyCheckpoint`.
///
/// The crossing flags exist for the un-tick rule: a lecture resumed at 92 % has never been below
/// the threshold in this session, so closing it is not a fresh "watched to the end".
public struct RecordingWatchSession: Equatable, Sendable {
    /// The latest fraction observed in this session, nil before any usable observation.
    public private(set) var lastFraction: Double?
    /// An observation below `completionThreshold` happened (since the start or the last reset).
    public private(set) var sawBelowThreshold = false
    /// After such an observation, one at or past the threshold followed.
    public private(set) var crossedAfterBelow = false
    /// The order in which the app recorded this checkpoint, to tell a retried save from a newer one.
    public private(set) var sequence = 0
    /// A newer checkpoint of the same recording exists (see `supersedePosition`).
    public private(set) var isPositionSuperseded = false

    /// `start` is the fraction where playback begins (0 from the beginning, the resume position
    /// otherwise), or nil when the length is unknown; a known start counts as an observation.
    public init(start: Double?) {
        if let start { observe(start) }
    }

    /// One position report (periodic tick, seek or checkpoint), as a fraction. Values that are not
    /// finite are ignored; others are clamped to 0...1.
    public mutating func observe(_ fraction: Double) {
        guard let value = RecordingWatchProgress.clampedFraction(fraction) else { return }
        lastFraction = value
        if value < RecordingWatchProgress.completionThreshold {
            sawBelowThreshold = true
        } else if sawBelowThreshold {
            crossedAfterBelow = true
        }
    }

    public mutating func stamp(_ sequence: Int) {
        self.sequence = sequence
    }

    /// For a save that failed and is retried after a newer checkpoint of the same recording: it
    /// may still complete the lecture (its close happened), but must not move the position back.
    public mutating func supersedePosition() {
        isPositionSuperseded = true
    }

    /// Forget any crossing seen so far: called when the student un-ticks the lecture while it is
    /// playing, so a crossing that happened before the un-tick can't complete it at close. The
    /// position stays.
    public mutating func resetCrossing() {
        sawBelowThreshold = false
        crossedAfterBelow = false
    }
}

/// Why the player reported its position. Mirrors the player's checkpoints (#148): only `.closed`,
/// and `.replaced` by a different lecture, can complete a lecture.
public enum RecordingCheckpointReason: String, Sendable, CaseIterable {
    case paused
    case closed
    case replaced
    case failed
}

/// What a course's recordings add up to: shown as "12/30 · ~14 h" in the window and the menu bar,
/// plus the lecture a click on the course's menu line plays (`next`). The app persists its menu
/// copy through `StoredCourseWatchSummary`, retaining only the playback target and counts.
///
/// Persistence: the app saves `[course: CourseWatchSummary]` under the UserDefaults key
/// `io.github.tvaccari.beepbar.recordings-watch-summary.v1` (`RecordingsController.StoredWatchSummaries`)
/// and deletes the whole value at launch when it can't be decoded. `next` was added after that key
/// shipped, without bumping it, so every combination of builds keeps working:
/// - a new build reading data written by an old one finds no `next` and decodes it as nil (the
///   menu line has nothing to play until the course's listing is loaded again);
/// - an old build reading data written by a new one ignores the extra key, as synthesized
///   `Decodable` does;
/// - rolling back and forth therefore only degrades the menu to lines without a lecture to play,
///   never to lost summaries.
/// That is also why `next` is decoded leniently: a damaged or future-shaped `next` must cost only
/// the shortcut, never the whole summary (and with it every course's saved line).
///
/// `newCount` was added the same way, later still (refreshing listings at every sync): optional,
/// written only when there is something new, decoded leniently. Old data reads as "nothing new",
/// and an old build reading new data ignores the key, exactly as for `next`.
public struct CourseWatchSummary: Codable, Equatable, Sendable {
    /// Recordings that are done (by playback or ticked).
    public let done: Int
    /// Every recording of the course in the archive, including those of unknown length.
    public let total: Int
    /// Minutes left to watch over the recordings that are not done, rounded once at the end.
    public let remainingMinutes: Int
    /// Recordings not done whose length is unknown: they add nothing to `remainingMinutes`, so it
    /// is an underestimate when this is above zero.
    public let unknownDurationCount: Int
    /// The lecture to play next (`RecordingWatchProgress.nextToWatch`), nil when every lecture is
    /// done, the course has none, or it wasn't known when the summary was made (old data, or a
    /// summary built from rows only). Part of equality, so a saved summary is rewritten when only
    /// the next lecture changes.
    ///
    /// When decoded from storage this is untrusted input (UserDefaults can be edited, or written
    /// by another build): a caller must re-validate it before use, e.g. check it belongs to the
    /// course and that `previewURL` passes `RecmanURLPolicy`, never open it as is.
    public let next: RecmanRecording?
    /// Recordings of the course the student hasn't seen yet (the "new" dot), shown in the menu bar
    /// as " · N nuove". Nil means none, or not known (old data, a summary built from rows only).
    ///
    /// Normalised in `init`: zero or a negative value is stored as nil. So "nothing new" has one
    /// representation, which keeps equality honest (a 0 and a nil summary don't trigger a rewrite
    /// of the saved value) and keeps such a summary byte-for-byte what the older versions wrote.
    public let newCount: Int?

    public init(done: Int, total: Int, remainingMinutes: Int, unknownDurationCount: Int, next: RecmanRecording? = nil, newCount: Int? = nil) {
        self.done = done
        self.total = total
        self.remainingMinutes = remainingMinutes
        self.unknownDurationCount = unknownDurationCount
        self.next = next
        self.newCount = newCount.flatMap { $0 > 0 ? $0 : nil }
    }

    /// The same summary with `newCount` replaced (normalised as in `init`): the app knows the
    /// unseen count from the seen store, separately from the counts `courseSummary` computes.
    public func withNewCount(_ newCount: Int?) -> CourseWatchSummary {
        CourseWatchSummary(done: done, total: total, remainingMinutes: remainingMinutes,
                           unknownDurationCount: unknownDurationCount, next: next, newCount: newCount)
    }

    /// This summary with the counts of a course's linked lessons (`ManualWebexLessons.summaries`)
    /// added, for the course header and the sidebar only. `next` and `newCount` stay the
    /// archive's: they feed the menu bar and the notifications, which linked lessons never reach,
    /// so the result must never be saved.
    public func including(_ linked: CourseWatchSummary) -> CourseWatchSummary {
        CourseWatchSummary(done: done + linked.done, total: total + linked.total,
                           remainingMinutes: remainingMinutes + linked.remainingMinutes,
                           unknownDurationCount: unknownDurationCount + linked.unknownDurationCount, next: next, newCount: newCount)
    }

    private enum CodingKeys: String, CodingKey {
        case done, total, remainingMinutes, unknownDurationCount, next, newCount
    }

    /// The four counts are required as before; `next` is optional and lenient (see the type's
    /// comment): missing, null or malformed all decode as nil instead of failing the summary.
    /// `try?` flattens the optional (SE-0230), so no `?? nil` is needed.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(done: try container.decode(Int.self, forKey: .done),
                  total: try container.decode(Int.self, forKey: .total),
                  remainingMinutes: try container.decode(Int.self, forKey: .remainingMinutes),
                  unknownDurationCount: try container.decode(Int.self, forKey: .unknownDurationCount),
                  next: try? container.decodeIfPresent(RecmanRecording.self, forKey: .next),
                  newCount: try? container.decodeIfPresent(Int.self, forKey: .newCount))
    }

    /// Writes `next` and `newCount` only when there is one, so a summary without them is
    /// byte-for-byte what the four-field version wrote.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(done, forKey: .done)
        try container.encode(total, forKey: .total)
        try container.encode(remainingMinutes, forKey: .remainingMinutes)
        try container.encode(unknownDurationCount, forKey: .unknownDurationCount)
        try container.encodeIfPresent(next, forKey: .next)
        try container.encodeIfPresent(newCount, forKey: .newCount)
    }
}

public struct StoredCourseWatchSummary: Codable {
    public let summary: CourseWatchSummary

    public init(_ summary: CourseWatchSummary) { self.summary = summary }

    /// `summary` as it reads back after a save and a relaunch: `next` keeps only what `Target`
    /// stores (id, course, year, title, duration; the date, kind and size are rebuilt as
    /// placeholders, and an invalid target is dropped). Compare through this, never the raw
    /// value, to tell whether a summary changed: a freshly computed `next` never equals a
    /// decoded one, so a raw comparison rewrote every course's summary after each relaunch (#189).
    public var persisted: CourseWatchSummary {
        CourseWatchSummary(done: summary.done, total: summary.total, remainingMinutes: summary.remainingMinutes,
                           unknownDurationCount: summary.unknownDurationCount,
                           next: summary.next.flatMap(Target.init)?.recording, newCount: summary.newCount)
    }

    private struct Target: Codable {
        let id: String
        let courseCode: String
        let academicYear: Int
        let title: String
        let duration: String

        init?(_ recording: RecmanRecording) {
            guard RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear) != nil,
                  RecmanURLPolicy.previewTransferID(recording.previewURL) == recording.id else { return nil }
            id = recording.id
            courseCode = recording.courseCode
            academicYear = recording.academicYear
            title = recording.title
            duration = recording.duration
        }

        var recording: RecmanRecording? {
            guard RecmanCourseKey(courseCode: courseCode, academicYear: academicYear) != nil,
                  id.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else { return nil }
            var url = URLComponents()
            url.scheme = "https"
            url.host = RecmanURLPolicy.archiveHost
            url.path = RecmanURLPolicy.archivePath
            url.queryItems = [URLQueryItem(name: "evn_preview_link", value: nil), URLQueryItem(name: "transfer_id", value: id)]
            guard let previewURL = url.url else { return nil }
            return RecmanRecording(id: id, courseCode: courseCode, academicYear: academicYear, title: title,
                                   recordedAt: Date(timeIntervalSince1970: 0), kind: "", duration: duration,
                                   size: nil, previewURL: previewURL)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case done, total, remainingMinutes, unknownDurationCount, next, newCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let target = try? container.decodeIfPresent(Target.self, forKey: .next)
        summary = CourseWatchSummary(done: try container.decode(Int.self, forKey: .done),
                                     total: try container.decode(Int.self, forKey: .total),
                                     remainingMinutes: try container.decode(Int.self, forKey: .remainingMinutes),
                                     unknownDurationCount: try container.decode(Int.self, forKey: .unknownDurationCount),
                                     next: target?.recording,
                                     newCount: try? container.decodeIfPresent(Int.self, forKey: .newCount))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(summary.done, forKey: .done)
        try container.encode(summary.total, forKey: .total)
        try container.encode(summary.remainingMinutes, forKey: .remainingMinutes)
        try container.encode(summary.unknownDurationCount, forKey: .unknownDurationCount)
        try container.encodeIfPresent(summary.next.flatMap(Target.init), forKey: .next)
        try container.encodeIfPresent(summary.newCount, forKey: .newCount)
    }
}

/// The time left to watch over a set of lectures that are not done: the one sum behind a course's
/// summary and the Watchlist's total (#636). Done lectures are never added.
public struct RemainingWatchTime: Equatable, Sendable {
    /// Unrounded, so many partly watched lectures don't each lose half a minute.
    private var minutes = 0.0
    /// Lectures that added nothing because their length or their progress isn't known.
    public private(set) var unknownCount = 0

    public init() {}

    /// `watched` is the fraction already watched, nil when the stored progress hasn't been read. A
    /// length outside `0...RecmanRecording.maxPlausibleMinutes` is treated as unknown, whatever
    /// the caller passed, so a damaged row can't make the sum overflow (see `maxPlausibleMinutes`).
    public mutating func add(minutes length: Int?, watched: Double?) {
        guard let length, (0...RecmanRecording.maxPlausibleMinutes).contains(length),
              let watched = watched.flatMap(RecordingWatchProgress.clampedFraction) else {
            unknownCount += 1
            return
        }
        minutes += Double(length) * (1 - watched)
    }

    /// Whole minutes, rounded once over the sum. With every lecture capped the sum can't reach
    /// `Int.max` in practice; the saturating conversion is a second guard, because `Int(_:)` traps
    /// on an out-of-range Double and this runs on every listing and menu refresh.
    public var roundedMinutes: Int { Self.whole(minutes.rounded()) }

    /// "~45 min" or "~14 h", as `remainingTimeText`. With unknown lectures the sum is only a lower
    /// bound and reads "at least 45 min" or "at least 14 h", rounded down so the bound holds.
    /// Nil when there is nothing to show.
    public var text: BilingualText? {
        guard unknownCount > 0 else {
            return RecordingWatchProgress.remainingTimeText(minutes: roundedMinutes).map { BilingualText($0, $0) }
        }
        let least = Self.whole(minutes.rounded(.down))
        guard least > 0 else { return nil }
        let time = least < 60 ? "\(least) min" : "\(least / 60) h"
        return BilingualText("almeno " + time, "at least " + time)
    }

    private static func whole(_ value: Double) -> Int {
        value < Double(Int.max) ? Int(value) : Int.max
    }
}

/// The rules that turn player reports and the student's ticks into stored progress.
public enum RecordingWatchProgress {
    /// At or past this fraction (inclusive) a closed lecture counts as watched: the last minutes
    /// of a recording are often questions, greetings or an empty room.
    public static let completionThreshold = 0.9

    /// A close at or past this fraction (inclusive) takes a bookmarked lecture off the Watchlist.
    public static let watchlistRemovalThreshold = 0.98

    public static func removesFromWatchlist(_ session: RecordingWatchSession, closes: Bool) -> Bool {
        closes && (session.lastFraction ?? 0) >= watchlistRemovalThreshold
    }

    /// The fraction to show: the playing session's position when there is one, else the saved one.
    public static func currentFraction(stored: Double, live: Double?) -> Double {
        live.flatMap(clampedFraction) ?? stored
    }

    /// Where `position` is in the lecture, as a fraction in 0...1, or nil when it can't be told.
    /// Within `RecordingPlaybackProgress.startMargin` of the start it is 0 (not started).
    /// The player's own duration is preferred (it is the real stream length); Recman's minutes are
    /// the fallback while the player doesn't know it yet. Nil for a negative or non-finite
    /// position, and when neither length is usable, so an unknown length never reads as 0 % or 100 %.
    public static func fraction(position: TimeInterval, playerDuration: TimeInterval?, archiveMinutes: Int?) -> Double? {
        guard position.isFinite, position >= 0 else { return nil }
        let length: TimeInterval
        if let playerDuration, playerDuration.isFinite, playerDuration > 0 {
            length = playerDuration
        } else if let archiveMinutes, archiveMinutes > 0 {
            length = TimeInterval(archiveMinutes) * 60
        } else {
            return nil
        }
        if position < RecordingPlaybackProgress.startMargin { return 0 }
        return min(1, position / length)
    }

    /// The new entry after a player checkpoint, or nil when nothing changed (the caller then
    /// writes nothing). `session` must already include the checkpoint's own position.
    ///
    /// - The stored position becomes the session's latest one, unless it is superseded.
    /// - A done lecture stays done, whatever this session saw.
    /// - Otherwise only a close (`closes`) can complete it, and only with the latest position at
    ///   or past the threshold; when blocked by an un-tick, also only with a crossing in this
    ///   session. Completing clears the block.
    public static func applyCheckpoint(_ entry: RecordingWatchEntry?, session: RecordingWatchSession, closes: Bool) -> RecordingWatchEntry? {
        let old = entry ?? .untouched
        let latest = session.lastFraction ?? old.furthest
        let position = session.isPositionSuperseded ? old.furthest : latest
        var completed = old.completed
        var blocked = old.autoCompletionBlocked
        if completed == nil, closes {
            let qualifies = latest >= completionThreshold && (!blocked || session.crossedAfterBelow)
            if qualifies {
                completed = .playback
                blocked = false
            }
        }
        let new = RecordingWatchEntry(furthest: position, completed: completed, autoCompletionBlocked: blocked)
        return new == old ? nil : new
    }

    /// The new entry after the student ticks (`done`) or un-ticks the lecture, or nil when nothing
    /// changed. Ticking keeps the position (an untouched lecture is done at 0 %); un-ticking
    /// keeps it too and blocks automatic completion, so the next close doesn't immediately undo it.
    public static func setManual(_ entry: RecordingWatchEntry?, done: Bool) -> RecordingWatchEntry? {
        let old = entry ?? .untouched
        let new: RecordingWatchEntry
        if done {
            guard old.completed == nil else { return nil }
            new = RecordingWatchEntry(furthest: old.furthest, completed: .manual, autoCompletionBlocked: false)
        } else {
            guard old.completed != nil else { return nil }
            new = RecordingWatchEntry(furthest: old.furthest, completed: nil, autoCompletionBlocked: true)
        }
        return new
    }

    /// The entry after taking back a tick, or nil when nothing should change. `prior` is the entry
    /// before the tick (nil: the lecture had no row). Applies only while the stored entry is still
    /// what a tick leaves (done by hand, not blocked): a lecture completed by playback meanwhile,
    /// or already un-ticked by the student, is never touched. The position stays the stored one
    /// (playback may have moved it since the tick); the completion and the block come back
    /// exactly as they were.
    public static func restoreManual(_ entry: RecordingWatchEntry?, prior: RecordingWatchEntry?) -> RecordingWatchEntry? {
        guard let entry, entry.completed == .manual, !entry.autoCompletionBlocked else { return nil }
        let before = prior ?? .untouched
        return RecordingWatchEntry(furthest: entry.furthest, completed: before.completed, autoCompletionBlocked: before.autoCompletionBlocked)
    }

    /// Whether a checkpoint closes the session, which is the only moment a lecture can be completed
    /// by playback. A replacement closes only when a different lecture takes its place: recovery
    /// that re-plays the same recording, or Play pressed again on it, is not a close. A replacement
    /// whose successor is unknown (`nextID` nil) is treated as a different lecture.
    public static func checkpointCloses(reason: RecordingCheckpointReason, reportedID: String, nextID: String?) -> Bool {
        switch reason {
        case .closed: true
        case .replaced: nextID != reportedID
        case .paused, .failed: false
        }
    }

    /// The summary of one course's archive rows. `entries` are the stored entries by recording id,
    /// `live` the in-memory fractions of lectures playing now (they replace the stored
    /// position). Every row counts in `total`; a row of unknown length adds no minutes and, when
    /// not done, counts in `unknownDurationCount` (see `RemainingWatchTime`). Rows are expected
    /// to have distinct ids, as the parser guarantees. Rows carry no date, so `next` is nil here:
    /// callers that have the recordings use `courseSummary(recordings:entries:live:newCount:)`.
    public static func courseSummary(_ rows: [(id: String, minutes: Int?)], entries: [String: RecordingWatchEntry], live: [String: Double]) -> CourseWatchSummary {
        var done = 0
        var remaining = RemainingWatchTime()
        for row in rows {
            let entry = entries[row.id] ?? .untouched
            if entry.isCompleted {
                done += 1
                continue
            }
            remaining.add(minutes: row.minutes, watched: currentFraction(stored: entry.furthest, live: live[row.id]))
        }
        return CourseWatchSummary(done: done, total: rows.count, remainingMinutes: remaining.roundedMinutes,
                                  unknownDurationCount: remaining.unknownCount)
    }

    /// The rows-based `courseSummary` over full archive rows, with `next` filled in by
    /// `nextToWatch`. The window and the saved summary both go through here, so their counts and
    /// their next lecture can never disagree. `entries` are keyed by recording id (`RecmanRecording.id`),
    /// exactly like the rows-based overload: the caller translates its own storage identity
    /// (the app's `RecordingsStudyState.identity`, "year:course:id") before calling, once for both.
    /// `live` affects only `remainingMinutes`, never `next` (see `nextToWatch`). Labelled, unlike
    /// the rows overload, so a call can't silently resolve to the rows version and lose `next`.
    ///
    /// `newCount` is passed through as is (normalised by `CourseWatchSummary.init`): this function
    /// can't know which lectures are unseen, so every recompute (a progress checkpoint, a tick) must
    /// hand over the current count, or the " · N nuove" suffix silently disappears from the menu.
    /// Required, with no default, for that reason: a caller has to decide, and pass nil only when
    /// it really has no count.
    public static func courseSummary(recordings: [RecmanRecording], entries: [String: RecordingWatchEntry], live: [String: Double], newCount: Int?) -> CourseWatchSummary {
        let counts = courseSummary(recordings.map { (id: $0.id, minutes: $0.minutes) }, entries: entries, live: live)
        return CourseWatchSummary(done: counts.done, total: counts.total, remainingMinutes: counts.remainingMinutes,
                                  unknownDurationCount: counts.unknownDurationCount, next: nextToWatch(recordings, entries: entries),
                                  newCount: newCount)
    }

    /// The lecture a click on a course's menu line plays: "the first recording I'm missing".
    /// Product rules (approved 2026-10-12):
    /// 1. A partially watched lecture (not done, `furthest > 0`) wins over untouched ones; among
    ///    several, the oldest by (`recordedAt`, `id`) ascending.
    /// 2. Otherwise the oldest lecture that is not done, by the same order.
    /// 3. Done lectures (by playback or ticked) are never picked; a missing entry means untouched.
    ///    An un-ticked lecture is not done and keeps its furthest point, so with `furthest > 0` it
    ///    is partial (whatever `autoCompletionBlocked` says) and wins like any other partial one.
    ///    Lectures of unknown or zero length are kept: they are playable.
    /// 4. Nil when every lecture is done or there are none.
    ///
    /// Only stored entries count, never the player's in-memory fractions, and only whether a
    /// lecture is done, partial or untouched, never how far into it the student is. So the choice
    /// doesn't move on a periodic progress tick, and the saved summary isn't rewritten every ~30 s.
    /// It does change at a checkpoint (pause, close, replacement) when an untouched lecture is first
    /// stored with `furthest > 0` and becomes partial: that is a real change in what is missing.
    ///
    /// The order is total (the id breaks equal dates), so the result doesn't depend on the order of
    /// `recordings`. `entries` are keyed by recording id, as in `courseSummary`.
    public static func nextToWatch(_ recordings: [RecmanRecording], entries: [String: RecordingWatchEntry]) -> RecmanRecording? {
        var partial: RecmanRecording?
        var untouched: RecmanRecording?
        for recording in recordings {
            let entry = entries[recording.id] ?? .untouched
            if entry.isCompleted { continue }
            if entry.furthest > 0 {
                if partial.map({ precedes(recording, $0) }) ?? true { partial = recording }
            } else if untouched.map({ precedes(recording, $0) }) ?? true {
                untouched = recording
            }
        }
        return partial ?? untouched
    }

    /// Whether `a` comes before `b` in the archive: older first, then by id, so equal dates
    /// still give one answer whatever the input order.
    static func precedes(_ a: RecmanRecording, _ b: RecmanRecording) -> Bool {
        (a.recordedAt, a.id) < (b.recordedAt, b.id)
    }

    /// One menu bar line, e.g. "Analisi 2 — 12/30 · ~14 h", in both languages so the caller can
    /// rebuild the menu after a language switch without recomputing anything. Under an hour the
    /// time left reads "~45 min"; from 60 minutes on it reads whole hours, rounded half away from
    /// zero (150 min → "~3 h"); with nothing left to watch only the count is shown; a course with
    /// every lecture done says so; a course with no recordings never reads "0/0".
    ///
    /// - Lectures of unknown length (`unknownDurationCount`) add nothing to "~N h", so the
    ///   estimate can understate the time left; the "~" is the only hint.
    /// - The empty-course text exists so this function is total, but the menu bar (package F)
    ///   omits courses with `total == 0` instead of showing it.
    /// - With new recordings (`newCount` above zero) the line ends with " · 2 nuove" /
    ///   " · 2 new" (" · 1 nuova" in the singular). Without them the line is exactly what it was
    ///   before `newCount` existed. An empty course never gets the suffix, and neither does a
    ///   course with every lecture done: "30/30 · tutte fatte · 3 nuove" would contradict itself.
    ///   `RecordingsController`, which stores the summary, counts `newCount` as lectures unseen AND not completed, so a lecture
    ///   ticked as attended in person without being opened isn't "new"; the done guard here is the
    ///   backstop for a summary where the two disagree.
    public static func menuLine(courseName: String, _ summary: CourseWatchSummary) -> BilingualText {
        let head = "\(courseName) — "
        if summary.total == 0 {
            return BilingualText(head + "nessuna registrazione", head + "no recordings")
        }
        let count = "\(summary.done)/\(summary.total)"
        if summary.done >= summary.total {
            return BilingualText(head + count + " · tutte fatte", head + count + " · all done")
        }
        let base: BilingualText
        if let left = remainingTimeText(minutes: summary.remainingMinutes) {
            base = BilingualText(head + count + " · " + left, head + count + " · " + left)
        } else {
            base = BilingualText(head + count, head + count)
        }
        guard let suffix = newSuffix(summary.newCount) else { return base }
        return BilingualText(base.italian + suffix.italian, base.english + suffix.english)
    }

    /// " · 2 nuove" / " · 2 new" for the menu line, nil when there is nothing new. Italian agrees
    /// in number ("1 nuova"); English "new" is invariable but still goes through `englishCount`
    /// like every English count, so a later wording change can't forget the singular.
    static func newSuffix(_ newCount: Int?) -> BilingualText? {
        guard let newCount, newCount > 0 else { return nil }
        return BilingualText(" · \(newCount) \(newCount == 1 ? "nuova" : "nuove")", " · " + englishCount(newCount, "new", "new"))
    }

    /// The time left as the menu bar and the Recordings window both show it: "~45 min" under an
    /// hour, whole hours from 60 minutes on, rounded half away from zero (150 min → "~3 h"), nil
    /// when nothing is left. The same in both languages. One function so the two places can never
    /// round differently.
    public static func remainingTimeText(minutes: Int) -> String? {
        if minutes <= 0 { return nil }
        if minutes < 60 { return "~\(minutes) min" }
        return "~\(Int((Double(minutes) / 60).rounded())) h"
    }

    /// `value` clamped to 0...1, or nil when it is not finite.
    static func clampedFraction(_ value: Double) -> Double? {
        guard value.isFinite else { return nil }
        return min(1, max(0, value))
    }
}
