import Foundation

/// One row of an expanded course in Attività (#99). The app draws it; this type only decides
/// what the row is and which id identifies it, so the decision can be tested without SwiftUI.
public struct ActivityRow: Equatable, Sendable, Identifiable {
    public enum Content: Equatable, Sendable {
        /// The course's contents could not be read at all; shown first, before any file.
        case courseFailure(String)
        /// A file that arrived or was replaced (`SyncedItem.kind` says which).
        case file(SyncedItem)
        /// A file whose place on Moodle changed: moved to follow it, or left where the user edited it.
        case moved(MovedSyncItem)
        /// A file that could not be updated; there is nothing to open.
        case failed(FailedSyncItem)
    }

    /// Unique across every course and every kind of row of a summary, and the same on every
    /// refresh of the same summary (see `ActivityRowLayout.page`).
    public let id: String
    public let content: Content

    public init(id: String, content: Content) {
        self.id = id
        self.content = content
    }
}

/// The first rows of a course, plus how many follow.
public struct ActivityRowPage: Equatable, Sendable {
    /// The first `rows.count` rows of the course, in display order.
    public let rows: [ActivityRow]
    /// Rows after the last shown one. Zero when the last element is on screen.
    public let hiddenCount: Int

    public var isComplete: Bool { hiddenCount == 0 }

    public init(rows: [ActivityRow], hiddenCount: Int) {
        self.rows = rows
        self.hiddenCount = hiddenCount
    }
}

/// The rows of one course in Attività (#99), in display order, with stable ids. The page is a
/// native `Table`, which virtualizes by itself, so rows are no longer paged: callers ask for
/// `visible: rowCount(for:)`. Everything is pure and `nonisolated` so Swift Testing covers
/// ordering and ids on any platform.
public enum ActivityRowLayout {
    /// Everything the course would show, in display order: the course failure, then new and
    /// updated files, then moved files, then failed ones, each group in Core's order (by name).
    public nonisolated static func rowCount(for course: CourseSyncCount) -> Int {
        (course.courseFailure == nil ? 0 : 1) + course.items.count + course.movedItems.count + course.failedItems.count
    }

    /// The first `visible` rows of the course, with what remains hidden. Only those rows are
    /// built: the four source lists are walked just as far as needed, so the cost is proportional
    /// to what is shown, not to the course. `visible` beyond the course clamps to all of it.
    ///
    /// Ids are `"<courseID>/<kind>/<item id>"`: the course keeps two courses' rows apart, the
    /// kind keeps the same remote id apart when a file is both updated and moved in one sync, and
    /// the item id is the remote id Core already uses. Should the same id still repeat inside one
    /// kind (a file reported twice in one run), the repeat gets a `#2`, `#3`… suffix so SwiftUI
    /// never sees two rows with one id; counting repeats over the prefix keeps the suffix the same
    /// whatever the visible count.
    ///
    /// The format is a contract: NEWS exports these ids and the Windows app splits them to open the file (#932,
    /// `docs/windows-c-api.md`, test `anIdIsCourseKindAndTheIdOfTheThingItNames`).
    public nonisolated static func page(for course: CourseSyncCount, visible: Int) -> ActivityRowPage {
        let total = rowCount(for: course)
        let shown = min(max(visible, 0), total)
        var rows: [ActivityRow] = []
        rows.reserveCapacity(shown)
        var seen: [String: Int] = [:]

        func append(_ kind: String, _ itemID: String, _ content: ActivityRow.Content) {
            var id = "\(course.courseID)/\(kind)/\(itemID)"
            let repeats = (seen[id] ?? 0) + 1
            seen[id] = repeats
            if repeats > 1 { id += "#\(repeats)" }
            rows.append(ActivityRow(id: id, content: content))
        }

        // `prefix` stops each walk at the rows still missing, so the hidden tail of a large group
        // is never visited, not just skipped.
        if let failure = course.courseFailure, rows.count < shown {
            append("failure", "", .courseFailure(failure))
        }
        for item in course.items.prefix(shown - rows.count) {
            append("file", item.id, .file(item))
        }
        for item in course.movedItems.prefix(shown - rows.count) {
            append("moved", item.id, .moved(item))
        }
        for item in course.failedItems.prefix(shown - rows.count) {
            append("failed", item.id, .failed(item))
        }

        let hidden = total - shown
        return ActivityRowPage(rows: rows, hiddenCount: hidden)
    }
}
