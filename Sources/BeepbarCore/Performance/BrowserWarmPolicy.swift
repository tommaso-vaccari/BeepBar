import Foundation

/// What predicts that the student is about to use Recordings: each is a user-driven moment, never
/// a timer. See `RecordingsController.warmUp`.
public enum BrowserWarmSignal: String, Sendable, CaseIterable {
    /// BeepBar became the active application.
    case appActivated
    /// The menu bar panel was opened.
    case menuOpened
    /// A Recordings or Lecture page appeared.
    case pageAppeared
    /// The Mac woke from sleep. Counts only while BeepBar is being used (see the policy).
    case wake
}

/// Why a signal did not warm the browser. Names only: they go to the log.
public enum BrowserWarmSkip: String, Sendable, Equatable {
    case recordingsOff = "recordings-off"
    case notReady = "not-ready"
    case wakeWhileUnused = "wake-while-unused"
    case coolingDown = "cooling-down"
    case needsUser = "needs-user"
    case lowPowerMode = "low-power-mode"
    case offline
    case expensiveNetwork = "expensive-network"
    case constrainedNetwork = "constrained-network"
}

public enum BrowserWarmDecision: Sendable, Equatable {
    case warm
    case skip(BrowserWarmSkip)
}

/// When the hidden Recman browser may be opened ahead of a Play, and how long it then stays.
/// Pure, so every combination is tested without a browser or a clock.
///
/// The browser stays open for `idleWindow` after the last signal, then closes (the controller's
/// browser grace, extended: `RecordingsController.scheduleBrowserGraceClose`). A failed warm-up
/// (the Polimi session needs the user, Polimi did not answer) pauses warming for `failureCooldown`
/// so a lapsed session is not retried at every window activation; the user's next Play or sign-in
/// is what deals with it.
public enum BrowserWarmPolicy {
    /// How long after the last signal the warm browser is kept (12 minutes).
    public static let defaultIdleWindow: TimeInterval = 12 * 60
    public static let failureCooldown: TimeInterval = 5 * 60

    public struct Context: Sendable, Equatable {
        public var isEnabled: Bool
        public var isReady: Bool
        public var appIsActive: Bool
        public var pageIsVisible: Bool
        public var lowPowerMode: Bool
        /// `nil`: macOS gave no answer; not a reason to skip.
        public var network: NetworkPathConditions?
        public var secondsSinceFailure: TimeInterval?
        /// A warm-up found the Polimi session needing the user: no more until a sign-in, a new
        /// session or an account reset (each walk of the single sign-on is a request to Polimi).
        public var stoppedUntilSignIn: Bool

        public init(isEnabled: Bool, isReady: Bool, appIsActive: Bool, pageIsVisible: Bool, lowPowerMode: Bool,
                    network: NetworkPathConditions?, secondsSinceFailure: TimeInterval?, stoppedUntilSignIn: Bool = false) {
            self.stoppedUntilSignIn = stoppedUntilSignIn
            self.isEnabled = isEnabled
            self.isReady = isReady
            self.appIsActive = appIsActive
            self.pageIsVisible = pageIsVisible
            self.lowPowerMode = lowPowerMode
            self.network = network
            self.secondsSinceFailure = secondsSinceFailure
        }
    }

    /// The cheap, synchronous part: what can be decided before the network is read.
    public static func earlyDecision(signal: BrowserWarmSignal, context: Context) -> BrowserWarmDecision {
        guard context.isEnabled else { return .skip(.recordingsOff) }
        guard context.isReady else { return .skip(.notReady) }
        // A wake alone says nothing about use: the Mac woke in a bag. It counts while the app is
        // in front or a page is showing.
        if context.stoppedUntilSignIn { return .skip(.needsUser) }
        if signal == .wake, !context.appIsActive, !context.pageIsVisible { return .skip(.wakeWhileUnused) }
        if let since = context.secondsSinceFailure, since >= 0, since < failureCooldown { return .skip(.coolingDown) }
        if context.lowPowerMode { return .skip(.lowPowerMode) }
        return .warm
    }

    /// The full decision: the early one, then the network. An unusable network skips (nothing to
    /// warm); a hotspot or Low Data Mode skips whatever "Risparmio dati" says, since this work is
    /// optional and the browser costs data.
    public static func decision(signal: BrowserWarmSignal, context: Context) -> BrowserWarmDecision {
        let early = earlyDecision(signal: signal, context: context)
        guard early == .warm else { return early }
        guard let network = context.network else { return .warm }
        if !network.isSatisfied { return .skip(.offline) }
        if network.isExpensive { return .skip(.expensiveNetwork) }
        if network.isConstrained { return .skip(.constrainedNetwork) }
        return .warm
    }

    /// How much of the idle window is left `elapsed` seconds after the last signal.
    public static func remaining(idleWindow: TimeInterval, elapsed: TimeInterval) -> TimeInterval {
        guard elapsed >= 0 else { return 0 }
        return max(0, idleWindow - elapsed)
    }
}
