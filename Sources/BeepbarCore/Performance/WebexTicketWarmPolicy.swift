import Foundation

/// Whether the warm-up (`RecordingsController.warmUp`) should renew the Webex ticket ahead of a
/// Play. Measured live: the ticket has usually lapsed by the time of a Play, and the hidden Webex
/// single sign-on that then runs inside the click costs ~3.7 s. There is no cheap request that
/// tells a valid ticket from a lapsed one without naming a recording (the ticket cookie is
/// present and unexpired in the store even when Webex refuses it), so the policy goes by when
/// BeepBar last saw the ticket work (a Play's stream answer, or a renewal), in memory only.
///
/// Pure, so every combination is tested without a browser or a clock.
public enum WebexTicketWarmPolicy {
    /// How long after a confirmation the ticket is trusted without another sign-in. Its real
    /// lifetime is not known (not readable from the cookie, which carries no useful expiry), so
    /// this is conservative: a renewal that was not needed costs one hidden background sign-in
    /// of a few seconds, a lapse costs the same inside a Play.
    public static let freshWindow: TimeInterval = 10 * 60
    /// After a failed renewal (Webex or Polimi did not answer, or the sign-in needs the user)
    /// nothing is retried for this long: each try is another single sign-on walk.
    public static let failureCooldown: TimeInterval = 10 * 60
    /// The most a renewal may hold the worker, so a Play queued behind it never waits longer than
    /// the sign-in it would have run itself.
    public static let renewalCap: TimeInterval = 15

    public enum Skip: String, Sendable, Equatable {
        /// No confirmed Polimi email to hint the sign-in with: it could only need the user.
        case noEmail = "no-email"
        case coolingDown = "cooling-down"
    }

    public enum Decision: Sendable, Equatable {
        /// Confirmed recently: nothing to do.
        case fresh
        case renew
        case skip(Skip)
    }

    /// - Parameters:
    ///   - confirmedAge: seconds since the ticket last worked; nil when never seen this session.
    ///     A negative age (the clock went back) counts as unconfirmed.
    ///   - secondsSinceFailure: seconds since the last failed renewal, if any.
    public static func decision(confirmedAge: TimeInterval?, secondsSinceFailure: TimeInterval?, hasEmail: Bool) -> Decision {
        if let age = confirmedAge, age >= 0, age < freshWindow { return .fresh }
        guard hasEmail else { return .skip(.noEmail) }
        if let since = secondsSinceFailure, since >= 0, since < failureCooldown { return .skip(.coolingDown) }
        return .renew
    }
}
