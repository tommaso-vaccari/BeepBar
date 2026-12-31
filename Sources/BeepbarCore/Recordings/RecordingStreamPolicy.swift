import Foundation

/// Why a stream that was playing can no longer be trusted, as the player reports it through
/// `RecordingPlaybackFailure.duringPlayback` (#241). Webex's stream addresses are short-lived: a
/// lecture paused for a while, or left across a sleep, resumes into an address that no longer
/// answers, and the old behaviour was an error banner for a lecture that a fresh address would
/// play. The controller treats every case as recoverable (`RecordingStreamPolicy.classify`).
public enum RecordingStreamError: Error, Equatable {
    /// The student started playback after a long pause or a wake from sleep
    /// (`RecordingStreamPolicy.isStale`), so the player did not even try the old address.
    case stale
    /// The player sat in `waitingToPlayAtSpecifiedRate` for `RecordingStreamPolicy.stallThreshold`.
    case stalled
    /// The server answered the item's request with this HTTP status (from the item's error log,
    /// where AVFoundation's own error only says "-11800" with the status buried underneath).
    case http(Int)
}

/// The pure decisions about a stream that stopped or may have expired (#241), apart from the
/// player and the controller so tests read them as a table. Every number here has a reason and
/// is a named constant, not a literal at the point of use.
public enum RecordingStreamPolicy {
    /// A lecture paused this long is assumed to hold an expired address. Webex's HLS addresses
    /// are short-lived (minutes to tens of minutes, not documented), so a long pause is the
    /// common way to meet one; a shorter pause keeps playing the same address.
    public static let staleAfterPause: TimeInterval = 10 * 60
    /// How long the player may sit waiting for data, once playing had started, before the stream
    /// is treated as gone. A dead address often stalls rather than failing (AVFoundation retries
    /// quietly); 15 s is longer than a normal rebuffer on a slow connection and short enough that
    /// the student is not left staring at a frozen picture.
    public static let stallThreshold: TimeInterval = 15
    /// How long a lecture that is meant to be playing may take to start, or to reach the place it
    /// was sent to (#918 P2-4, Tom's choice of 30 s). `stallThreshold` covers only a lecture that
    /// was already playing: a stream that never loads, or a seek that never lands, otherwise kept
    /// the student on a spinner with no end. Twice the stall wait, because a first load also opens
    /// the playlist and fills the first buffer. Windows keeps its own copy in `LectureSession`.
    public static let startThreshold: TimeInterval = 30
    /// How many fresh streams one failure episode may ask for before the banner and the browser.
    /// The first is immediate (as before #241); the others wait (`delays`).
    public static let maximumAttempts = 4
    /// Seconds to wait before attempt n (index n-1). The first attempt is immediate, so a plain
    /// mid-lecture expiry is not slowed down; the later ones, 1 + 3 + 8 s in all, cover a network
    /// that is still coming back after a wake and give a slow Webex or Polimi time to answer.
    public static let delays: [TimeInterval] = [0, 1, 3, 8]
    /// The longest one failure episode (first failure to the last attempt) may last, measured
    /// from its first failure. It bounds the chain even when plays between failures are short.
    public static let episodeTimeout: TimeInterval = 90
    /// Seconds of lecture played after a recovery for the episode to count as over: its attempts
    /// are forgotten, so the next sleep in the same session gets a full budget again. Measured
    /// in media time, not by a clock. Known limitation: it is the difference of two positions, so
    /// a seek forward of 30 s or more also counts as played time.
    public static let stablePlayback: TimeInterval = 30
    /// HTTP statuses a fresh stream fixes or that pass: an expired or refused address (401, 403,
    /// 404, 410: the same four `LiveAudioFailure.streamRefused` treats as an expired address) and
    /// a gateway or server hiccup (any 5xx, consistent with `LiveAudioFailure.network`).
    public static func isRecoverableStatus(_ status: Int) -> Bool {
        [401, 403, 404, 410].contains(status) || (500...599).contains(status)
    }
    /// URLSession errors that mean "the network is not there right now".
    public static let transientURLErrors: Set<Int> = [
        NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost,
        NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
    ]
    /// The only causes known not to be fixed by asking for another stream: the address itself is
    /// not a URL this player can open (the resolver builds it the same way each time). Kept
    /// minimal on purpose: everything else not recognised is `unclassified`, which still gets
    /// the one fresh stream the app always gave.
    public static let permanentURLErrors: Set<Int> = [NSURLErrorBadURL, NSURLErrorUnsupportedURL]

    /// How much a failure's cause says about whether a fresh stream helps (#241).
    public enum Cause: Equatable {
        /// Known to be fixed, or passed, by a fresh stream: the full budget (`maximumAttempts`).
        case recoverable
        /// Not recognised (no error, an unknown domain or code, an HTTP status in neither list, a
        /// missing status; real Webex expiry can arrive like this, wrapped by AVFoundation): exactly
        /// one fresh stream, then the browser.
        case unclassified
        /// Positively not fixable by a fresh stream: the browser at once.
        case permanent

        /// How many attempts one episode may spend on a failure of this class.
        public var attemptLimit: Int {
            switch self {
            case .recoverable: return RecordingStreamPolicy.maximumAttempts
            case .unclassified: return 1
            case .permanent: return 0
            }
        }
    }

    /// Whether playback started now would use an address that has probably expired: the lecture
    /// has been paused for `staleAfterPause` or more, or the Mac woke up after it was paused.
    /// `pausedSince` is nil while playing (never stale). Timestamps only: nothing runs while
    /// the lecture is paused.
    public static func isStale(pausedSince: Date?, lastWake: Date?, now: Date) -> Bool {
        guard let pausedSince else { return false }
        if now.timeIntervalSince(pausedSince) >= staleAfterPause { return true }
        if let lastWake, lastWake >= pausedSince { return true }
        return false
    }

    /// Classifies `error` (see `Cause`). AVFoundation wraps the real cause (an `NSURLError`) under
    /// `NSUnderlyingErrorKey`, so the chain is followed; the first level that says something
    /// decides, and a chain that says nothing is `unclassified`.
    public static func classify(_ error: Error?) -> Cause {
        var current = error
        var depth = 0
        while let error = current, depth < 5 {
            if let stream = error as? RecordingStreamError {
                switch stream {
                case .stale, .stalled: return .recoverable
                case .http(let status): return isRecoverableStatus(status) ? .recoverable : .unclassified
                }
            }
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain {
                if transientURLErrors.contains(ns.code) { return .recoverable }
                if permanentURLErrors.contains(ns.code) { return .permanent }
            }
            current = ns.userInfo[NSUnderlyingErrorKey] as? Error
            depth += 1
        }
        return .unclassified
    }

    /// The wait before attempt `attempt` (1-based), nil once the budget is spent.
    public static func delay(beforeAttempt attempt: Int) -> TimeInterval? {
        guard attempt >= 1, attempt <= maximumAttempts, attempt <= delays.count else { return nil }
        return delays[attempt - 1]
    }

    /// Whether another attempt may start: some budget is left and the episode is not too old.
    public static func mayRetry(attemptsUsed: Int, episodeAge: TimeInterval) -> Bool {
        attemptsUsed < maximumAttempts && episodeAge < episodeTimeout
    }

    /// The failure to report for an item that failed: the HTTP status from its error log when it
    /// has one, else AVFoundation's own error. Known limitation: the status is the last event of the
    /// item's error log, which may belong to an earlier request than the one that failed it.
    public static func cause(error: Error?, httpStatus: Int?) -> Error? {
        if let httpStatus, httpStatus >= 400 { return RecordingStreamError.http(httpStatus) }
        return error
    }
}
