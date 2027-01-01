import BeepbarCore
import Foundation

// Everything a presentation read model needs that is not in `EngineSnapshot` (notifications and the schedule
// pause are, since #458; pending choices, since #459). The builders are pure functions of (snapshot, inputs):
// `init(_:for:)` works them out from the snapshot (lessons in `RecordingsModel`, the last sync in `SyncNewsModel`), and
// a test or a host can give its own. All defaults are empty.

public struct LessonInput: Sendable, Equatable, CountedLesson {
    public var id: String
    public var courseID: Int64
    /// Place in the course's archive, oldest first; nil for a lesson added by Webex link.
    public var number: Int?
    public var title: String
    public var kind: String
    public var date: Date
    public var minutes: Int?
    /// 0...1, the last position.
    public var fraction: Double
    public var isDone: Bool
    public var isNew: Bool
    /// The stored state has been read; false hides the checkbox.
    public var known: Bool
    public var canEdit: Bool
    /// #438 Watchlist membership.
    public var inWatchlist: Bool
    /// Added with a Webex link: it can be deleted.
    public var isAdded = false

    public init(id: String, courseID: Int64, number: Int?, title: String, kind: String = "", date: Date, minutes: Int? = nil,
                fraction: Double = 0, isDone: Bool = false, isNew: Bool = false, known: Bool = true, canEdit: Bool = true, inWatchlist: Bool = false) {
        self.id = id; self.courseID = courseID; self.number = number; self.title = title; self.kind = kind; self.date = date
        self.minutes = minutes; self.fraction = fraction; self.isDone = isDone; self.isNew = isNew; self.known = known
        self.canEdit = canEdit; self.inWatchlist = inWatchlist
    }
}

public enum MaterialState: String, Sendable, Equatable {
    case synced, new, modified, personal, excluded, trashed
}

public struct MaterialInput: Sendable, Equatable {
    public var id: String
    /// Relative to the course, with `/` separators.
    public var path: String
    public var modified: Date
    public var bytes: Int64
    public var state: MaterialState
    public var updatedOnMoodle: Bool
    /// An excluded file that held the student's own edits when it went to the Trash ("Modifiche tue").
    public var isLocallyModified: Bool
    /// Where the listing found the file and which file it was: an action on any other one is refused.
    public var rootPath: RelativePath?
    public var identity: DirectoryIdentity?
    /// When Moodle last changed an excluded file, if known.
    public var remoteUpdatedAt: Date?
    /// A file of the student's own that the system hides (a dot name or the hidden flag).
    public var isHiddenLocal: Bool

    public init(id: String, path: String, modified: Date, bytes: Int64, state: MaterialState = .synced, updatedOnMoodle: Bool = false,
                isLocallyModified: Bool = false, rootPath: RelativePath? = nil, identity: DirectoryIdentity? = nil,
                remoteUpdatedAt: Date? = nil, isHiddenLocal: Bool = false) {
        self.id = id; self.path = path; self.modified = modified; self.bytes = bytes; self.state = state; self.updatedOnMoodle = updatedOnMoodle
        self.isLocallyModified = isLocallyModified; self.rootPath = rootPath; self.identity = identity
        self.remoteUpdatedAt = remoteUpdatedAt; self.isHiddenLocal = isHiddenLocal
    }
}

public enum NewsKind: String, Sendable, Equatable {
    case lesson, added, updated, removed, moved, failed
}

public struct NewsInput: Sendable, Equatable {
    public var id: String
    public var courseID: Int64
    public var kind: NewsKind
    public var title: String
    public var folder: String
    public var detail: String
    public var date: Date

    public init(id: String, courseID: Int64, kind: NewsKind, title: String, folder: String = "", detail: String = "", date: Date) {
        self.id = id; self.courseID = courseID; self.kind = kind; self.title = title; self.folder = folder; self.detail = detail; self.date = date
    }
}

public struct TrayLessons: Sendable, Equatable {
    public var toWatch: Int
    public var minutes: Int
    public var new: Int
    public var nextID: String?
    public var nextNumber: Int?
    public var nextTitle: String?
    /// When the next lesson was recorded, and whether it is already part watched: what the tray ranks
    /// the courses by.
    public var nextDate: Date?
    public var nextStarted: Bool

    public init(toWatch: Int, minutes: Int, new: Int = 0, nextID: String? = nil, nextNumber: Int? = nil, nextTitle: String? = nil,
                nextDate: Date? = nil, nextStarted: Bool = false) {
        self.toWatch = toWatch; self.minutes = minutes; self.new = new
        self.nextID = nextID; self.nextNumber = nextNumber; self.nextTitle = nextTitle
        self.nextDate = nextDate; self.nextStarted = nextStarted
    }
}

/// Whether a course's lesson list has arrived (`HomeLessonsState`).
public enum LessonsState: String, Sendable, Equatable {
    case loaded, loading, failed
}

public struct PresentationInputs: Sendable, Equatable {
    /// The host's input source bumps it on any change to these inputs. The read-model cache keys on
    /// (snapshot generation, revision): inputs that change without a snapshot change are only seen by
    /// the cache through this number. The document's own `generation` stays the snapshot's.
    public var revision: UInt64 = 0
    public var lessons: [LessonInput] = []
    /// What the last sync added, per course, for Home.
    public var newFiles: [Int64: NewFiles] = [:]
    /// The latest files, per course, for Home's fallback when nothing is new (the Mac's `recentFiles`).
    public var recentFiles: [Int64: [MaterialInput]] = [:]
    /// Missing means `.loaded`.
    public var lessonsStates: [Int64: LessonsState] = [:]
    /// The last saved counts of a course, used by Home only while its list is not `.loaded`.
    public var watchSummaries: [Int64: CourseWatchSummary] = [:]
    /// What the tray says of each course's lessons: the saved counts, so that they stand also while the lists load.
    public var trayLessons: [Int64: TrayLessons] = [:]
    /// The synced courses whose archive was never counted. With one of them «tutto visto» would come too early.
    public var trayUnknown: Set<Int64> = []
    /// Courses whose cards offer sign-in in place of Play.
    public var needsPlaySignIn: Set<Int64> = []
    /// The last sync course by course, then the lessons course by course. NEWS sorts by exact date, newest first,
    /// and keeps this order between equal dates.
    public var news: [NewsInput] = []
    public var recordingsEnabled = false
    public var polimiSignInNeeded = false
    public var lastSyncAt: Date?
    public var displayName: String?

    public init() {}
}
