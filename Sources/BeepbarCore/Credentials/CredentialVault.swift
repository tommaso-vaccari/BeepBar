import Foundation

public enum CredentialAccess: Sendable, Equatable {
    case interactive
    case nonInteractive
}

public actor CredentialVault {
    private let read: @Sendable (CredentialAccess) throws -> String
    private let write: @Sendable (String) throws -> Void
    private var cachedToken: String?

    public init(
        read: @escaping @Sendable (CredentialAccess) throws -> String,
        write: @escaping @Sendable (String) throws -> Void
    ) {
        self.read = read
        self.write = write
    }

    public func load(_ access: CredentialAccess = .interactive) throws -> String {
        if let cachedToken { return cachedToken }
        let token = try read(access)
        cachedToken = token
        return token
    }

    public func save(_ token: String) throws {
        try write(token)
        cachedToken = token
    }

    /// The backing store itself, past the cache: for a second owner of the same token (the engine's
    /// `CredentialStore` in a controller given a vault).
    public nonisolated func readStored(_ access: CredentialAccess) throws -> String { try read(access) }
    public nonisolated func writeStored(_ token: String) throws { try write(token) }

    /// Takes a token its other owner has already stored: nothing is written or read.
    public func adopt(_ token: String) {
        cachedToken = token
    }

    public func invalidate() {
        cachedToken = nil
    }
}
