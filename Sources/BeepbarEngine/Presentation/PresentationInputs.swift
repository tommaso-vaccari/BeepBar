import BeepbarCore
import Foundation

// Everything a presentation read model needs that is not in `EngineSnapshot`. The builders are pure
// functions of (snapshot, inputs): the engine has no source yet for lessons, materials, news,
// pending choices (#459/#460) or notifications (#458), so the host or a later slice fills these.
// Each field is marked with the issue that will provide it. All defaults are empty.

public struct LessonInput: Sendable, Equatable {
    public var id: String
    public var courseID: Int64
    /// Place in the course's archive, oldest first; nil for a lesson added by Webex link.
    public var number: Int?
    public var title: String
    public var kind: String
    public var date: Date
    public var minutes: Int?
    /// 0...1, the furthest point reached.
    public var fraction: Double
    public var isDone: Bool
    public var isNew: Bool
    /// The stored state has been read; false hides the checkbox.
    public var known: Bool
    public var canEdit: Bool
    /// #438 Watchlist membership.
    public var inWatchlist: Bool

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

    public init(id: String, path: String, modified: Date, bytes: Int64, state: MaterialState = .synced, updatedOnMoodle: Bool = false) {
        self.id = id; self.path = path; self.modified = modified; self.bytes = bytes; self.state = state; self.updatedOnMoodle = updatedOnMoodle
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

public enum PendingChoiceKind: String, Sendable, Equatable {
    case conflict, remoteRemoved, remoteMoved, remoteReuploaded
}

/// Option ids are the Mac's `ConflictResolution` and `RemoteChangeAction` raw values.
public struct PendingChoiceInput: Sendable, Equatable {
    public var id: String
    public var kind: PendingChoiceKind
    public var courseID: Int64?
    public var path: String
    public var detectedAt: Date
    public var isLocallyModified: Bool
    public var options: [String]

    public init(id: String, kind: PendingChoiceKind, courseID: Int64? = nil, path: String, detectedAt: Date, isLocallyModified: Bool = true, options: [String]) {
        self.id = id; self.kind = kind; self.courseID = courseID; self.path = path; self.detectedAt = detectedAt
        self.isLocallyModified = isLocallyModified; self.options = options
    }
}

/// The notification schema, stubbed until #458 owns the store. Ids are stable and increasing.
public struct NotificationInput: Sendable, Equatable {
    public var id: Int64
    public var kind: String
    public var courseID: Int64?
    public var title: BilingualText
    public var body: BilingualText
    public var createdAt: Date

    public init(id: Int64, kind: String, courseID: Int64? = nil, title: BilingualText, body: BilingualText, createdAt: Date) {
        self.id = id; self.kind = kind; self.courseID = courseID; self.title = title; self.body = body; self.createdAt = createdAt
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
    /// Per course (#460 provides the listing).
    public var materials: [Int64: [MaterialInput]] = [:]
    /// The files the last syncs added, per course, for Home's fallback when nothing is new (the Mac's `recentFiles`).
    public var recentFiles: [Int64: [MaterialInput]] = [:]
    /// Missing means `.loaded`.
    public var lessonsStates: [Int64: LessonsState] = [:]
    /// The last saved counts of a course, used by Home only while its list is not `.loaded`.
    public var watchSummaries: [Int64: CourseWatchSummary] = [:]
    /// Courses whose cards offer sign-in in place of Play.
    public var needsPlaySignIn: Set<Int64> = []
    public var news: [NewsInput] = []
    public var pendingChoices: [PendingChoiceInput] = []
    public var notifications: [NotificationInput] = []
    /// The highest notification id the host acknowledged; items up to it are not pending.
    public var lastAcknowledgedNotificationID: Int64?
    /// A course's colour index chosen by the student (#460). Missing: the automatic one.
    public var chosenHues: [Int64: Int] = [:]
    public var recordingsEnabled = false
    public var polimiSignInNeeded = false
    /// The Data Saver pause the user sees (the host knows the network).
    public var dataSaverPaused = false
    public var lastSyncAt: Date?
    public var displayName: String?

    public init() {}
}
