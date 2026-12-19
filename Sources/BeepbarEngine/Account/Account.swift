import BeepbarCore
import Foundation

/// Same cases as the app's `AccountState`.
public enum AccountState: Sendable, Equatable {
    case notConnected, connected, expired
}

/// The `ACCOUNT` read model.
public struct AccountSnapshot: Sendable, Equatable {
    public internal(set) var state: AccountState
    /// What the last sign-in or sign-out attempt wants to tell the user; cleared by the next attempt.
    public internal(set) var feedback: BilingualText?
    public internal(set) var isAuthenticating: Bool
    /// The Moodle user id of the validated token; `nil` until a sign-in in this launch validates one.
    public internal(set) var userID: Int?
    /// Bumped when a login succeeds and when the account is signed out or reset. A report about an
    /// account (`.expireCredential`, `.credentialStorageFailed`) carries the epoch it saw.
    public internal(set) var accountEpoch: UInt64
}

/// A Polimi session cookie handed over at sign-in. The engine keeps it opaque for Recordings (#446).
public struct EngineCookie: Sendable, Equatable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expiresAt: Date?
    public var isSecure: Bool

    public init(name: String, value: String, domain: String, path: String = "/", expiresAt: Date? = nil, isSecure: Bool = true) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresAt = expiresAt
        self.isSecure = isSecure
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
