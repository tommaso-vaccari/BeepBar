import BeepbarCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// What the engine keeps of the lecture recordings (#488): the non-UI half of the Mac's `RecordingsController`,
// with the same stored formats and keys, so the two can be compared entry by entry. Playback: `EnginePlayback.swift`.

public struct RecordingsPlatform: Sendable {
    public var makeBrowser: @PageActor @Sendable () -> any RecordingsBrowser
    /// The Polimi cookies between launches, private to the user.
    public var session: RecmanSessionVault.Storage
    /// The listings of the last launch.
    public var listings: RecordingsListingCache.Storage
    /// Where `recordings-seen-v2.sqlite` is.
    public var historyDirectory: @Sendable () throws -> URL
    /// The address in the WeBeep profile of this user (id, token), for the Webex sign-in. Never logged.
    public var profileEmail: (@Sendable (Int, String) async -> String?)?
    /// `nil`: no enhanced audio.
    public var liveAudio: LiveAudioPlatform?

    public init(makeBrowser: @escaping @PageActor @Sendable () -> any RecordingsBrowser, session: RecmanSessionVault.Storage,
                listings: RecordingsListingCache.Storage, historyDirectory: @escaping @Sendable () throws -> URL,
                profileEmail: (@Sendable (Int, String) async -> String?)? = nil, liveAudio: LiveAudioPlatform? = nil) {
        self.makeBrowser = makeBrowser
        self.session = session
        self.listings = listings
        self.historyDirectory = historyDirectory
        self.profileEmail = profileEmail
        self.liveAudio = liveAudio
    }
}

/// Whether BeepBar can reach Polimi's archive.
public enum RecordingsAccess: String, Sendable, Equatable {
    /// Switched off, not Polimi, or no account yet.
    case off
    /// The saved session is taken as alive until a request says otherwise.
    case ready
    case signingIn
    case needsSignIn
}

public enum RecordingsProblem: String, Sendable, Equatable {
    case unavailable, unrecognized, incomplete, yearUnavailable, playbackUnavailable, historyUnavailable

    init(_ error: any Error) {
        switch error as? RecmanBrowserError {
        case .unavailable: self = .unavailable
        case .incomplete: self = .incomplete
        case .yearUnavailable: self = .yearUnavailable
        case .playbackUnavailable, .needsEmail: self = .playbackUnavailable
        case .unrecognized, .needsSignIn, nil: self = .unrecognized
        }
    }

    public var message: BilingualText {
        switch self {
        case .unavailable: BilingualText("Il Politecnico non risponde. Controlla la connessione e riprova.", "Polimi isn't responding. Check your connection and try again.")
        case .unrecognized: BilingualText("L'archivio delle registrazioni è diverso dal solito e BeepBar non riesce a leggerlo.", "The recordings archive looks different from usual and BeepBar can't read it.")
        case .incomplete: BilingualText("L'elenco è arrivato incompleto. Riprova tra poco.", "The list came back incomplete. Try again shortly.")
        case .yearUnavailable: BilingualText("L'archivio non ha ancora le registrazioni di quest'anno accademico.", "The archive doesn't have this academic year's recordings yet.")
        case .historyUnavailable: BilingualText("Non è stato possibile salvare lo stato delle registrazioni. Riprova.", "Couldn’t save recording history. Try again.")
        case .playbackUnavailable: BilingualText("Non è stato possibile aprire questa registrazione.", "Couldn't open this recording.")
        }
    }
}

/// One course of the archive.
public struct CourseRecordings: Sendable, Equatable {
    /// `nil` until a list has arrived.
    public internal(set) var recordings: [RecmanRecording]?
    /// `nil` when what was seen is not known: nothing is then called new.
    public internal(set) var seenIDs: Set<String>?
    public internal(set) var isLoading = false
    public internal(set) var problem: RecordingsProblem?
    public internal(set) var updatedAt: Date?
    /// From the last launch, until the archive answers.
    public internal(set) var isCached = false
}

/// The stream of the lecture the student is about to play, for the host to load ahead, paused. Signed and
/// short-lived: never logged, never saved.
public struct PreparedStream: Sendable, Equatable {
    public internal(set) var lessonID: String
    public internal(set) var stream: URL
    public internal(set) var startAt: TimeInterval?
}

/// Neither a `url` nor a `problem`: it is being found.
public struct LessonLink: Sendable, Equatable {
    public internal(set) var lessonID: String
    public internal(set) var url: URL?
    public internal(set) var problem: BilingualText?
}

public struct RecordingsSnapshot: Sendable, Equatable {
    /// The switch in Settings, for a Polimi account. True also while Moodle has not said whose account it is.
    public internal(set) var isEnabled = false
    public internal(set) var access = RecordingsAccess.off
    /// Why the last sign-in failed; not set when the user closed the window.
    public internal(set) var signInProblem: RecordingsProblem?
    /// The archive's name of each course; a course that is not in it has no archive.
    public internal(set) var keys: [Int64: RecmanCourseKey] = [:]
    public internal(set) var listings: [RecmanCourseKey: CourseRecordings] = [:]
    public internal(set) var study = RecordingsStudyState()
    /// The lessons added with a Webex link, and those found on the course pages.
    public internal(set) var added = ManualWebexLessons()
    /// By `RecordingsStudyState.identity`. What is not in it is not known yet.
    public internal(set) var progress: [String: RecordingWatchEntry] = [:]
    /// The last counts of every course, also of those not listed in this launch.
    public internal(set) var summaries: [RecmanCourseKey: CourseWatchSummary] = [:]
    /// The saved Watchlist or added lessons cannot be read or written. What is on disk is left as it is.
    public internal(set) var studyProblem: BilingualText?
    public internal(set) var canEditStudy = false
    public internal(set) var canAddLessons = false
    /// `nil` without ffmpeg.
    public internal(set) var enhancedAudio: EnhancedAudioChoice?
    /// The Polimi address for the Webex sign-in: the student's, or the one in the WeBeep profile. Personal: never logged.
    /// `nil` also until something needed it (`showAccount`).
    public internal(set) var email: PolimiEmail?
    /// When the saved Polimi session ends. `nil` also until `showAccount` or a sign-in.
    public internal(set) var sessionExpiresAt: Date?
    /// The account is known, whatever the switch says: what it studied can be forgotten.
    public internal(set) var canForgetStudyData = false
    /// `nil`: no lecture in the player.
    public internal(set) var playback: PlaybackSnapshot?
    /// `nil`: no lecture prepared ahead.
    public internal(set) var prepared: PreparedStream?
    /// The last link asked for. `nil` again when the search was cut short.
    public internal(set) var link: LessonLink?

    /// Why a lesson can be neither played nor looked up now.
    func refusal(ofLesson identity: String) -> EngineStatus? {
        let isAdded = added.lessons.contains { RecordingsStudyState.identity($0.recording) == identity }
        guard isAdded || recording(identity) != nil else { return .notFound }
        return switch access {
        case .off: .state
        case .signingIn: .busy
        // A lesson added by its link does not need the archive.
        case .needsSignIn: isAdded ? nil : .state
        case .ready: nil
        }
    }

    /// The archive recording with this identity, wherever it is known from.
    func recording(_ identity: String) -> RecmanRecording? {
        for listing in listings.values {
            if let found = listing.recordings?.first(where: { RecordingsStudyState.identity($0) == identity }) { return found }
        }
        if let saved = study.bookmarks.first(where: { $0.id == identity })?.recording { return saved }
        // A course's saved next lecture. It was read back from the settings, so it is checked: of that course and year,
        // with an archive preview link for its own id, or never opened.
        for (key, summary) in summaries {
            guard let next = summary.next, RecordingsStudyState.identity(next) == identity, next.courseCode == key.courseCode,
                  next.academicYear == key.academicYear, RecmanURLPolicy.previewTransferID(next.previewURL) == next.id else { continue }
            return next
        }
        return nil
    }
}

/// What the user can do with the recordings. A lesson is named by `RecordingsStudyState.identity`.
public enum RecordingsCommand: Sendable, Equatable {
    /// The switch in Settings. On starts the Polimi sign-in at once; off forgets the session, what was seen and the progress.
    case setEnabled(Bool)
    /// «Accedi con Polimi».
    case signIn
    /// The page with the address and the end of the session has appeared: `RecordingsSnapshot.email` and `sessionExpiresAt`.
    case showAccount
    /// `nil` removes the address, and the one of the WeBeep profile does not come back for this account.
    case setEmail(PolimiEmail?)
    /// «Dimentica i dati di studio»: what was seen, the progress, the places, the Watchlist and the added lessons of this account.
    /// The Polimi session, the address and the files stay. Not undoable; the host asks first.
    case forgetStudyData
    /// Reads the lists of these courses again if they are old, the first one first; none means every selected course.
    /// `force`: also the fresh ones.
    case refresh(courseIDs: [Int64], force: Bool)
    /// The list of a course has been on screen: nothing in it is new any more.
    case markSeen(courseID: Int64)
    /// `leavesWatchlist`: the tick of the Watchlist page also takes the lesson off it.
    case setDone(lessonID: String, Bool, leavesWatchlist: Bool)
    case setAllDone(courseID: Int64, Bool)
    case setWatchlisted(lessonID: String, courseID: Int64?, Bool)
    case addLesson(link: String, title: String, courseID: Int64?)
    /// Only a lesson that was added. With its progress; the host asks first.
    case deleteLesson(lessonID: String)
    /// The page of the lesson on Webex, to open it in the browser or to copy it: `RecordingsSnapshot.link`.
    case findLink(lessonID: String)
    /// Finds the stream of a lesson: `RecordingsSnapshot.playback`. The one in the player leaves it.
    case play(lessonID: String, courseID: Int64?)
    /// The app came to the front, its menu or a recordings page appeared, the computer woke: gets the browser onto the
    /// archive ahead of a Play and keeps it for a while (`BrowserWarmPolicy`). Never opens a window.
    case warmUp(BrowserWarmSignal, appIsActive: Bool, pageIsVisible: Bool)
    /// The pointer rests on a lecture (`.hover`, `lessonID` nil when it leaves) or its page is on screen: finds its
    /// stream ahead (`RecordingsSnapshot.prepared`). Marks nothing.
    case intent(PlaybackIntent, lessonID: String?)
    /// Where the recordings pages are: the session check and the saved lists on the first visit, the browser kept
    /// while one shows, and what only they wanted stopped when they go.
    case setPagePresence(RecordingsPagePresence)
    /// The Polimi cookies of a WeBeep sign-in of `owner`, tried before the saved session. Never saved as they are.
    case offerSession(cookies: [HTTPCookie], owner: Int)
    /// Takes back the last tick of a lesson: what it was before, and its place on the Watchlist if the tick took it.
    case undoDone(lessonID: String)
    case report(PlaybackReport, streamID: UInt64, position: TimeInterval, duration: TimeInterval?)
    /// `position` nil: the stream never started.
    case playbackFailed(PlaybackFailureCause, streamID: UInt64, position: TimeInterval?)
    /// Enhanced audio, for the lecture in the player and the next ones; `nil` turns it off.
    case setAudio(AudioEnhancementKind?)
}

/// The keys of 4.0.x. This file and `RecordingsController` are the only places that spell them.
enum RecordingsKey {
    private static let prefix = "io.github.tvaccari.beepbar."
    static let enabled = prefix + "recordings-enabled.v1"
    static let listingsDeletionPending = prefix + "recordings-listing-cache-deletion-pending.v1"
    static let sessionDiscarded = prefix + "recordings-session-discarded.v1"
    static let historyNamespace = prefix + "recordings-history-namespace.v2"
    /// The files of a forgotten history are still to delete (the Mac's `studyDeletionPendingKey`).
    static let historyDeletionPending = prefix + "study-deletion-pending.v1"
    /// Where the student stopped in each lecture.
    static let resume = prefix + "recordings-resume.v1"
    static let summaries = prefix + "recordings-watch-summary.v1"
    static let enhancedAudio = prefix + "recordings-enhanced-audio"
    static let enhancedAudioKind = prefix + "recordings-enhanced-audio-kind"
    static let expiryNotice = prefix + "recordings-expiry-notice.v1"
    /// The account whose student removed the address: the one of the WeBeep profile is not taken again.
    static let emailDeclined = prefix + "recordings-email-declined.v1"
    static func study(_ owner: Int) -> String { prefix + "recordings-study.v1.\(owner)" }
    static let addedPrefix = prefix + "recordings-manual.v1."
    static func added(_ owner: Int) -> String { addedPrefix + String(owner) }
}

/// One account's counts and next lectures, by "code-year" (4.0.x `StoredWatchSummaries`).
struct StoredRecordingSummaries: Codable {
    var owner: Int
    var courses: [String: StoredCourseWatchSummary]

    init(owner: Int, summaries: [RecmanCourseKey: CourseWatchSummary]) {
        self.owner = owner
        courses = Dictionary(uniqueKeysWithValues: summaries.map { ("\($0.key.courseCode)-\($0.key.academicYear)", StoredCourseWatchSummary($0.value)) })
    }

    var summaries: [RecmanCourseKey: CourseWatchSummary] {
        var result: [RecmanCourseKey: CourseWatchSummary] = [:]
        for (id, stored) in courses {
            // The year is after the last dash, whatever the code contains.
            guard let dash = id.lastIndex(of: "-"), let year = Int(id[id.index(after: dash)...]),
                  let key = RecmanCourseKey(courseCode: String(id[..<dash]), academicYear: year) else { continue }
            result[key] = stored.summary
        }
        return result
    }
}
