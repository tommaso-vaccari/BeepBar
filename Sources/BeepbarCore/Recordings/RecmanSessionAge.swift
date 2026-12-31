import Foundation

/// How long a saved Polimi session of the recordings lasts, for both stores (the Mac's `RecordingsSessionStore` and
/// Windows' `DPAPIRecordingsSession`). They kept a rule each and drifted: Windows restarted the ten days when cookies
/// were saved over an expired session, with no new sign-in (#918 A10-F02).
public enum RecmanSessionAge {
    public static let maximum: TimeInterval = 10 * 24 * 60 * 60

    /// The end of a session signed in at `signedInAt`. A date after `now` means that the clock went back: expired,
    /// rather than a session that outlives its ten days.
    public static func expiration(signedInAt: Date, now: Date) -> Date {
        signedInAt > now ? now : signedInAt.addingTimeInterval(maximum)
    }

    /// The date a save records. Only a new sign-in moves it: renewed cookies keep the previous one even when it is
    /// expired or ahead of the clock, otherwise a process left open would put the end off by rewriting the file.
    public static func signInDate(previous: Date?, newSignIn: Bool, now: Date) -> Date {
        newSignIn ? now : previous ?? now
    }
}
