import BeepbarCore
import Foundation

/// Same cases as the app's `AccountState`.
public enum AccountState: Sendable, Equatable {
    case notConnected, connected, expired
}

/// How the latest `.verifyCredential` of this account is going.
public enum CredentialCheck: Sendable, Equatable {
    case running
    /// Moodle accepted the stored token. `accountEpoch` moved when it turned out to be another user's.
    case verified
    /// Moodle did not: `nil` when the failure was not one of its answers.
    case failed(WeBeepAPIError?)
}

/// The `ACCOUNT` read model.
public struct AccountSnapshot: Sendable, Equatable {
    public internal(set) var state: AccountState
    /// What the last sign-in or sign-out attempt wants to tell the user; cleared by the next attempt.
    public internal(set) var feedback: BilingualText?
    public internal(set) var isAuthenticating: Bool
    /// The Moodle user id of the validated token; `nil` until a sign-in in this launch validates one.
    public internal(set) var userID: Int?
    /// The Moodle user id the current token was validated as, by a sign-in, a check or a course
    /// refresh, in this launch or an earlier one; `nil` when the token was never validated. A host
    /// that needs the account's id without a sign-in in this launch reads this (#464).
    public internal(set) var validatedUserID: Int? = nil
    /// Whose token the launch found stored, from the record of its last validation; `nil` with no such record
    /// and after any sign-in or sign-out. Good for "is it still the same person", not a validation.
    public internal(set) var recordedUserID: Int? = nil
    /// Bumped when a login succeeds and when the account is signed out or reset. A report about an
    /// account (`.expireCredential`, `.credentialStorageFailed`) carries the epoch it saw.
    public internal(set) var accountEpoch: UInt64
    /// The name Moodle returned when it validated this account's token (`WeBeepSiteInfo.displayName`),
    /// kept while that credential is expired. Never stored: after a restart it waits for the next validation.
    /// Personal data: never log it.
    public internal(set) var displayName: String? = nil
    /// The Moodle web service functions of that same answer; empty when `displayName` could not be set either.
    public internal(set) var availableFunctions: Set<String> = []
    /// `nil` until a `.verifyCredential`; cleared by a sign-in attempt, a sign-out and an account change.
    /// Back to `nil` after `.running`, the answer was dropped: the check has no outcome.
    public internal(set) var credentialCheck: CredentialCheck? = nil
    /// The launch could not read the stored credential, and nothing has said since what it holds: the
    /// account reads `.notConnected` and `.verifyCredential` tries again.
    public internal(set) var credentialUnreadable = false
}

/// Which `.completeLogin` the account comes from, so a host can keep what it passed with one (the
/// cookies) until it knows that very attempt succeeded. Attempts are numbered from 1 in the order the
/// engine runs them, which is the order of the `submit` calls that returned `.ok`. A `submit` that does not
/// return `.ok` is not numbered; one accepted and then refused by the actor (`lastRejection`) is. So one
/// place in the host must both submit sign-ins and count them.
///
/// Attempt `n` succeeded when `succeeded == n`. It failed, or was superseded by a later one
/// (`attempts > n`), when `attempts >= n`, `account.isAuthenticating` is false and `succeeded != n`.
/// While `attempts < n` the engine has not run it yet.
public struct SignInSnapshot: Sendable, Equatable {
    public internal(set) var attempts: UInt64 = 0
    /// The latest attempt that signed in; `nil` once that account is signed out or forgotten.
    public internal(set) var succeeded: UInt64? = nil
}

/// A cookie of the sign-in window, for the recordings: `offerSession` decides which ones count (#849).
public struct EngineCookie: Sendable, Equatable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expiresAt: Date?
    public var isSecure: Bool
    public var isHTTPOnly: Bool

    public init(name: String, value: String, domain: String, path: String = "/", expiresAt: Date? = nil, isSecure: Bool = true, isHTTPOnly: Bool = false) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresAt = expiresAt
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
    }
}

extension EngineCookie: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { "EngineCookie(name: \(name), domain: \(domain), value: <redacted>)" }
    public var debugDescription: String { description }
}

/// The user-facing sentences, the same `tr` pairs as `WeBeepAuthenticationController`.
enum AccountFeedback {
    static let invalidToken = BilingualText(
        "Il token ricevuto non è valido. Accedi di nuovo alla piattaforma.",
        "The received token isn't valid. Sign in to the platform again.")
    static let notSaved = BilingualText(
        "Impossibile verificare l'accesso alla piattaforma. Il token non è stato salvato.",
        "Couldn't verify access to the platform. The token wasn't saved.")
    static let signOutFailed = BilingualText(
        "Impossibile eliminare il token salvato. Riprova a disconnetterti.",
        "Couldn't remove the stored token. Try disconnecting again.")
}
