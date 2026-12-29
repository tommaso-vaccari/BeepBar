import BeepbarCore
import Foundation

// A copy of the app's `SyncCompletionSummary` and `EncodedSyncSummary` (#457); the Mac switch (#464)
// deletes the app's. The texts are the same `tr` pairs and the stored JSON is the same bytes, so a
// summary saved by 4.0.x decodes here and the other way round.

public struct SyncCompletionSummary: Codable, Equatable, Sendable {
    public let completedAt: Date
    public let added: Int
    public let updated: Int
    public let unchanged: Int
    public let preservedLocal: Int
    public let conflicts: Int
    public let failures: Int
    public let perCourse: [CourseSyncCount]

    public init(progress: SyncProgress, completedAt: Date = Date()) {
        self.completedAt = completedAt
        added = progress.added
        updated = progress.updated
        unchanged = progress.unchanged
        preservedLocal = progress.preservedLocal
        conflicts = progress.conflicts
        failures = progress.failures
        perCourse = progress.perCourse
    }

    public init(completedAt: Date, added: Int, updated: Int, unchanged: Int, preservedLocal: Int, conflicts: Int, failures: Int, perCourse: [CourseSyncCount] = []) {
        self.completedAt = completedAt
        self.added = added
        self.updated = updated
        self.unchanged = unchanged
        self.preservedLocal = preservedLocal
        self.conflicts = conflicts
        self.failures = failures
        self.perCourse = perCourse
    }

    /// Whether `other` reports the same run but for when it ended (#277): what decides that a run
    /// with nothing new need not rewrite the stored summary.
    public func hasSameOutcome(as other: SyncCompletionSummary) -> Bool {
        added == other.added && updated == other.updated && unchanged == other.unchanged
            && preservedLocal == other.preservedLocal && conflicts == other.conflicts
            && failures == other.failures && perCourse == other.perCourse
    }

    /// The summary with its time moved to `time` when that is later (the time key outlives the
    /// summary key on a run with nothing new, #277).
    public func withCompletionTime(atLeast time: Date) -> SyncCompletionSummary {
        guard time > completedAt else { return self }
        return SyncCompletionSummary(completedAt: time, added: added, updated: updated, unchanged: unchanged, preservedLocal: preservedLocal, conflicts: conflicts, failures: failures, perCourse: perCourse)
    }

    /// This summary after a run that synced only `courseID` (#365): that course's entry and its
    /// share of the totals are replaced by the run's; every other course, and the time of the last
    /// complete run, stay as they were, so a one-course run never reads as «all courses synced now».
    public func replacingCourse(_ courseID: Int64, with run: SyncProgress) -> SyncCompletionSummary {
        let old = perCourse.first { $0.courseID == courseID }
        let new = run.perCourse.first { $0.courseID == courseID }
        let kept = perCourse.filter { $0.courseID != courseID }
        let merged = (kept + (new.map { [$0] } ?? [])).sorted { $0.courseFolder.localizedStandardCompare($1.courseFolder) == .orderedAscending }
        return SyncCompletionSummary(
            completedAt: completedAt,
            added: max(0, added - (old?.added ?? 0)) + run.added,
            updated: max(0, updated - (old?.updated ?? 0)) + run.updated,
            unchanged: unchanged,
            preservedLocal: preservedLocal,
            conflicts: conflicts,
            failures: max(0, failures - (old?.failures ?? 0)) + run.failures,
            perCourse: merged)
    }

    public var affectedCourses: [CourseSyncCount] { perCourse.filter { $0.total > 0 } }
    public var hasDetail: Bool { !affectedCourses.isEmpty }
    /// Files moved to follow a move made on Moodle. Derived from `perCourse` rather than stored,
    /// so summaries saved before moves were followed still decode.
    public var moved: Int { perCourse.reduce(0) { $0 + $1.moved } }

    public var detail: String {
        let activity: String
        switch (added, updated) {
        case (0, 0):
            activity = tr("Nessun nuovo materiale.", "No new materials.")
        case let (a, 0):
            activity = a == 1 ? tr("1 nuovo materiale scaricato.", "1 new material downloaded.") : tr("\(a) nuovi materiali scaricati.", "\(a) new materials downloaded.")
        case let (0, u):
            activity = u == 1 ? tr("1 materiale aggiornato.", "1 material updated.") : tr("\(u) materiali aggiornati.", "\(u) materials updated.")
        case let (a, u):
            let addedPart = a == 1 ? tr("1 nuovo materiale", "1 new material") : tr("\(a) nuovi materiali", "\(a) new materials")
            let updatedPart = u == 1 ? tr("1 aggiornato", "1 updated") : tr("\(u) aggiornati", "\(u) updated")
            activity = "\(addedPart) · \(updatedPart)."
        }
        return activity + movedSuffix + preservedSuffix + refusedSuffix
    }

    /// "+12 nuovi · 4 aggiornati" — for places with room for a few words only.
    public var compactDetail: String {
        var parts: [String] = []
        if added > 0 { parts.append(added == 1 ? tr("1 nuovo", "1 new") : tr("\(added) nuovi", "\(added) new")) }
        if updated > 0 { parts.append(updated == 1 ? tr("1 aggiornato", "1 updated") : tr("\(updated) aggiornati", "\(updated) updated")) }
        // Moves are left out on purpose: this text is the menu bar's, and the sync behavior document
        // (section 7) keeps moves and removals out of the menu bar.
        return parts.isEmpty ? tr("Nessuna novità", "Nothing new") : parts.joined(separator: " · ")
    }

    public var conflictDetail: String { detail + tr(" Apri Novità e scegli quale versione mantenere sotto Da risolvere.", " Open What’s New and choose which version to keep under To Resolve.") }
    public var partialDetail: String {
        let failedCourses = perCourse.filter { $0.courseFailure != nil }.count
        return SyncCopy.partialDetail(failedFiles: max(0, failures - failedCourses), failedCourses: failedCourses)
    }
    private var movedSuffix: String {
        guard moved > 0 else { return "" }
        return moved == 1 ? tr(" 1 file spostato nella sua nuova cartella.", " 1 file moved to its new folder.") : tr(" \(moved) file spostati nella loro nuova cartella.", " \(moved) files moved to their new folder.")
    }
    /// The sentence about refused files as one part of a line, for a result with nothing else to report: they are no
    /// failure (#894), so a line built from the counts alone would say «Nessuna novità» while files are missing (#441).
    /// Cut out of the suffix, so that there is one wording and no new string. `nil` with none refused.
    public var refusedNote: String? {
        refusedSuffix.isEmpty ? nil : refusedSuffix.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    }
    private var refusedSuffix: String {
        let refused = perCourse.reduce(0) { $0 + $1.failedItems.count { $0.refused == true } }
        guard refused > 0 else { return "" }
        return refused == 1 ? tr(" 1 file elencato ma non disponibile sul sito.", " 1 file listed but not available on the site.") : tr(" \(refused) file elencati ma non disponibili sul sito.", " \(refused) files listed but not available on the site.")
    }
    private var preservedSuffix: String {
        guard preservedLocal > 0 else { return "" }
        return preservedLocal == 1 ? tr(" 1 modifica locale conservata.", " 1 local change kept.") : tr(" \(preservedLocal) modifiche locali conservate.", " \(preservedLocal) local changes kept.")
    }
}

/// A sync's new successful result with its JSON, encoded off the actor before it is published
/// (R01, #109). Encoding 15,000 file details takes about 19 ms on an M5, more than a frame, and
/// used to run on the main actor at the end of the sync. Publishing and saving still happen
/// together, in one synchronous step, so no published result ever waits to be saved and no write
/// can land after a newer one. Only `encode(_:)` builds it, so the bytes always belong to `summary`.
public struct EncodedSyncSummary: Sendable {
    public let summary: SyncCompletionSummary
    /// nil when encoding failed. As before R01, the time of the sync is still saved and the
    /// previous summary is left in place; nothing is encoded again afterwards.
    public let data: Data?
#if DEBUG
    /// Where the encode ran; the tests prove it is never the main thread.
    public let encodedOnMainThread: Bool
#endif

    private init(summary: SyncCompletionSummary, data: Data?, encodedOnMainThread: Bool) {
        self.summary = summary
        self.data = data
#if DEBUG
        self.encodedOnMainThread = encodedOnMainThread
#endif
    }

    /// Encodes on a detached task, never on the caller's actor, and keeps the sync's own priority,
    /// so an automatic sync in the background does not encode at user-initiated priority. Not
    /// interruptible: a sync cancelled meanwhile waits for it, about 20 ms at 15,000 details, and
    /// then drops the result at its own guard.
    public static func encode(_ summary: SyncCompletionSummary) async -> EncodedSyncSummary {
        await Task.detached(priority: Task.currentPriority) { encodeNow(summary) }.value
    }

    /// Synchronous, so it can tell which thread it runs on.
    private static func encodeNow(_ summary: SyncCompletionSummary) -> EncodedSyncSummary {
        EncodedSyncSummary(summary: summary, data: try? JSONEncoder().encode(summary), encodedOnMainThread: Thread.isMainThread)
    }
}
