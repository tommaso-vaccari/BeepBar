import BeepbarCore
import Foundation

// Which of the last sync's file news the student has already looked at (#384), for both apps (#933): the engine holds
// it, the Mac's sidebar and TRAY read it. In memory only, never persisted: there is no stored badge to migrate.

/// A cheap stand-in for "the same summary": comparing two summaries walks every file of every
/// course, which a body evaluation must not do. A sync stamps its own completion time, so two
/// different summaries never share all of these.
public struct SyncSummaryIdentity: Sendable, Equatable {
    public let completedAt: Date
    public let added: Int
    public let updated: Int
    public let unchanged: Int
    public let preservedLocal: Int
    public let conflicts: Int
    public let failures: Int
    public let courseCount: Int

    public init(_ summary: SyncCompletionSummary) {
        completedAt = summary.completedAt
        added = summary.added
        updated = summary.updated
        unchanged = summary.unchanged
        preservedLocal = summary.preservedLocal
        conflicts = summary.conflicts
        failures = summary.failures
        courseCount = summary.perCourse.count
    }
}

/// The file badges (a course row, the What's New count) have no stored seen state: they are tied to
/// ONE sync summary, so opening a course or Novità clears what that summary showed and a later
/// sync (another identity) makes them show again. A summary that is gone (logout, site or account
/// change) matches nothing, so stale marks are never applied.
public struct FileNewsSeen: Sendable, Equatable {
    public private(set) var summary: SyncSummaryIdentity?
    public private(set) var courses: Set<Int64> = []
    public private(set) var news = false

    public init() {}

    /// Courses whose news were seen, for `current`'s summary only.
    public func seenCourses(for current: SyncSummaryIdentity?) -> Set<Int64> {
        current != nil && current == summary ? courses : []
    }
    public func seesNews(for current: SyncSummaryIdentity?) -> Bool { current != nil && current == summary && news }

    public mutating func openCourse(_ id: Int64, summary current: SyncSummaryIdentity?) {
        guard rebase(current) else { return }
        courses.insert(id)
    }
    public mutating func openNews(summary current: SyncSummaryIdentity?) {
        guard rebase(current) else { return }
        news = true
    }
    /// Starts over when the summary changed; false when there is no summary to mark. A nil summary
    /// (a sync running) keeps the marks: a cancelled sync republishes the same summary, and reads
    /// already compare against the identity, so stale marks never apply to another summary.
    private mutating func rebase(_ current: SyncSummaryIdentity?) -> Bool {
        guard let current else { return false }
        if summary != current { self = FileNewsSeen(); summary = current }
        return true
    }
}
