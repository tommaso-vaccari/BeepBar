import Foundation

public protocol CredentialStore: Sendable {
    /// `nil` when nothing is stored; throws `CredentialStoreError.corrupt` for contents that are not a
    /// token, and `.write` when what is stored cannot be read now.
    func load() throws -> String?
    func save(_ token: String) throws
    func delete() throws
}

/// Same three cases as the app's `CredentialStorageError`. A store reports `.corrupt` and `.write`;
/// `.absent` is `load() == nil`, and exists here for `EngineCommand.credentialStorageFailed`.
public enum CredentialStoreError: Error, Sendable, Equatable {
    case write
    case absent
    case corrupt
}
