import Foundation

/// What predicts that a lecture is about to be played: the student's pointer rests on its Play
/// button or row, or its Lecture page is on screen. Never a scroll past a row, a timer or launch.
public enum PlaybackIntent: String, Sendable, CaseIterable {
    /// The pointer rested on the lecture's Play button or row (after the dwell).
    case hover
    /// The Lecture page of this recording appeared: the strongest signal.
    case lecturePage
}

/// Why an intent did not prepare a lecture. Names only: they go to the log.
public enum PlaybackPrepareSkip: Sendable, Equatable {
    /// The same gating the browser warm-up uses (feature off, not ready, Low Power Mode, hotspot...).
    case gate(BrowserWarmSkip)
    /// Another lecture was prepared a moment ago (`minimumInterval`): hovering many rows must not
    /// hammer Webex. The Lecture page is exempt.
    case rateLimited
    /// This lecture is prepared already, or being prepared, and the held answer is still fresh.
    case alreadyPrepared
    /// This lecture is the one in the player.
    case alreadyPlaying
    /// The lecture is manual or has no archive identity to prepare.
    case noIdentity

    public var name: String {
        switch self {
        case .gate(let reason): "gate-\(reason.rawValue)"
        case .rateLimited: "rate-limited"
        case .alreadyPrepared: "already-prepared"
        case .alreadyPlaying: "already-playing"
        case .noIdentity: "no-identity"
        }
    }
}

public enum PlaybackPrepareDecision: Sendable, Equatable {
    case prepare
    case skip(PlaybackPrepareSkip)
}

/// How a Play found the lecture prepared ahead (`prepared=` of the `play: timing` line).
public enum PreparedPlayStatus: String, Sendable, Equatable {
    /// A prepared stream for this very recording and account, inside its time to live: used.
    case hit
    /// Nothing was prepared for it.
    case miss
    /// Something was prepared for it but is too old, or belongs to another account: dropped.
    case stale
}

/// When a lecture is prepared ahead of its Play (stream resolved, player item loading paused),
/// how long that preparation is kept and when a Play may use it. Pure, so every combination is
/// tested without a browser, a player or a clock. See `RecordingsController.lectureIntent`.
///
/// One prepared lecture exists at a time. It is dropped after `defaultTimeToLive`, on any account
/// or identity change, a turn-off, a browser close, a reset or a sign-out. The Webex stream
/// address is short-lived and tied to a sign-in, which is why the time to live is short.
public enum PlaybackPreparePolicy {
    /// How long the pointer must rest before an intent counts.
    public static let defaultDwell: TimeInterval = 0.25
    /// How long a prepared lecture is kept (3 minutes).
    public static let defaultTimeToLive: TimeInterval = 180
    /// The shortest time between two preparations of different lectures started by a hover.
    public static let defaultMinimumInterval: TimeInterval = 5

    public struct Context: Sendable, Equatable {
        /// The warm-up's gating inputs (`BrowserWarmPolicy`).
        public var gate: BrowserWarmPolicy.Context
        /// Seconds since the last preparation was started, if any.
        public var secondsSinceLastPrepare: TimeInterval?
        /// The age of the held preparation for the same recording and account, if there is one.
        public var heldAgeOfSame: TimeInterval?
        /// Whether this lecture is in the player now.
        public var isPlaying: Bool
        public var hasIdentity: Bool

        public init(gate: BrowserWarmPolicy.Context, secondsSinceLastPrepare: TimeInterval?, heldAgeOfSame: TimeInterval?,
                    isPlaying: Bool = false, hasIdentity: Bool = true) {
            self.gate = gate
            self.secondsSinceLastPrepare = secondsSinceLastPrepare
            self.heldAgeOfSame = heldAgeOfSame
            self.isPlaying = isPlaying
            self.hasIdentity = hasIdentity
        }
    }

    /// The part decided before the network is read (the caller reads Low Power Mode and the
    /// network afterwards and asks `decision`).
    public static func earlyDecision(intent: PlaybackIntent, context: Context,
                                     timeToLive: TimeInterval = defaultTimeToLive,
                                     minimumInterval: TimeInterval = defaultMinimumInterval) -> PlaybackPrepareDecision {
        guard context.hasIdentity else { return .skip(.noIdentity) }
        if context.isPlaying { return .skip(.alreadyPlaying) }
        // The warm-up's own gate. A prepare is never a wake or a page: any real signal passes.
        if case .skip(let reason) = BrowserWarmPolicy.earlyDecision(signal: .pageAppeared, context: context.gate) {
            return .skip(.gate(reason))
        }
        if let age = context.heldAgeOfSame, age >= 0, age < timeToLive { return .skip(.alreadyPrepared) }
        if intent == .hover, let since = context.secondsSinceLastPrepare, since >= 0, since < minimumInterval {
            return .skip(.rateLimited)
        }
        return .prepare
    }

    /// The full decision: the early one, then the network.
    public static func decision(intent: PlaybackIntent, context: Context,
                                timeToLive: TimeInterval = defaultTimeToLive,
                                minimumInterval: TimeInterval = defaultMinimumInterval) -> PlaybackPrepareDecision {
        let early = earlyDecision(intent: intent, context: context, timeToLive: timeToLive, minimumInterval: minimumInterval)
        guard early == .prepare else { return early }
        if case .skip(let reason) = BrowserWarmPolicy.decision(signal: .pageAppeared, context: context.gate) {
            return .skip(.gate(reason))
        }
        return .prepare
    }

    /// What a Play finds. `held` is the one prepared lecture: its owner (the account), recording
    /// identity and age. A different recording is a miss (the held one stays for its own Play);
    /// the same recording of another account, or past the time to live, is stale.
    public static func status(heldOwner: Int?, heldIdentity: String?, age: TimeInterval?,
                              owner: Int?, identity: String, timeToLive: TimeInterval = defaultTimeToLive) -> PreparedPlayStatus {
        guard let heldIdentity, heldIdentity == identity, let age else { return .miss }
        guard let owner, heldOwner == owner, age >= 0, age < timeToLive else { return .stale }
        return .hit
    }

    // MARK: Light start (lever 2)

    // Webex serves a lecture as one fragmented MP4 sliced by EXT-X-BYTERANGE (`ByteRangeLecture`:
    // the enhanced audio refuses a master playlist, and works on every lecture it was tried on),
    // so the stream is a single variant and a `preferredPeakBitRate` cap would choose nothing.
    // The start-up is shortened by asking for a small forward buffer instead.

    /// How far ahead the first item buffers while it starts (seconds of media), instead of the
    /// ordinary `RecordingPlayerController.forwardBufferDuration`.
    public static let startUpForwardBuffer: TimeInterval = 6
    /// How long after the first frame the ordinary forward buffer is restored.
    public static let defaultQualityLiftDelay: TimeInterval = 4
}
