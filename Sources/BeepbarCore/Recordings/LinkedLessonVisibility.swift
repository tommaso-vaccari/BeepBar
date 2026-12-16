import Foundation

/// Which lessons taken from a course's WeBeep page (`WeBeepLinkedRecordings`) are shown.
/// Recman is the primary source: a course's linked lessons are shown only while Recman has no
/// recordings for it. They stay stored, with their progress, and come back if Recman's list is
/// ever empty again. Lessons the student added by hand are never affected. The one place this
/// is decided.
public enum LinkedLessonVisibility {
    /// What is known of a course's Recman listing.
    public enum Recman: Equatable, Sendable {
        /// The course has no Recman entry (its names don't give a code and a year).
        case noEntry
        /// Not asked yet, or being asked, with no list to show.
        case loading
        /// The last attempt failed and there is no list.
        case failed
        /// A list is known and has no recordings.
        case empty
        /// A list with recordings, from the archive or from the on-disk cache.
        case hasRecordings

        /// `recordings` is the list as held (nil: none), `hasKey` whether the course has an entry.
        /// `storedTotal` is the course's saved watch summary total (the menu bar's source), used
        /// only when no list is held, e.g. at launch before any page loaded one.
        public init(hasKey: Bool, recordings: [RecmanRecording]?, isLoading: Bool, hasProblem: Bool, storedTotal: Int? = nil) {
            if !hasKey { self = .noEntry }
            else if let recordings { self = recordings.isEmpty ? .empty : .hasRecordings }
            else if let storedTotal, storedTotal > 0 { self = .hasRecordings }
            else if isLoading { self = .loading }
            else if hasProblem { self = .failed }
            else { self = .loading }
        }

        /// Without a list from Recman (loading, failed) the linked lessons are the only data,
        /// so they show.
        public var showsLinkedLessons: Bool { self != .hasRecordings }
    }

    /// The ids of the linked lessons to hide: those of courses whose Recman state has recordings.
    public static func hiddenIDs(_ lessons: [ManualWebexLesson], recman: (Int64) -> Recman) -> Set<String> {
        var shows: [Int64: Bool] = [:]
        var hidden: Set<String> = []
        for lesson in lessons where WeBeepLinkedRecordings.isLinked(id: lesson.id) {
            guard let courseID = lesson.courseID else { continue }
            let courseShows = shows[courseID] ?? recman(courseID).showsLinkedLessons
            shows[courseID] = courseShows
            if !courseShows { hidden.insert(lesson.id) }
        }
        return hidden
    }
}

extension ManualWebexLessons {
    /// These lessons with `hiddenIDs` worked out for `recman` (see `LinkedLessonVisibility`). A
    /// pure read: every consumer (course pages, Home, Watchlist, terminal, menu bar) asks for the
    /// state it knows and gets the same rule.
    public func applyingVisibility(_ recman: (Int64) -> LinkedLessonVisibility.Recman) -> ManualWebexLessons {
        var copy = self
        copy.hiddenIDs = LinkedLessonVisibility.hiddenIDs(lessons, recman: recman)
        return copy
    }
}
