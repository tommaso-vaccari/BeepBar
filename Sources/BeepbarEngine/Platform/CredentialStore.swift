import Foundation

public protocol CredentialStore: Sendable {
    func load() throws -> String?
    func save(_ token: String) throws
    func delete() throws
}
