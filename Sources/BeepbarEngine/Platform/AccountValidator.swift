import BeepbarCore
import Foundation

/// Asks the platform whether a token is accepted. `WeBeepAPIClient` is the production one; tests
/// pass a fake that throws `WeBeepAPIError`.
public protocol AccountValidator: Sendable {
    func validateToken(_ token: String) async throws -> WeBeepSiteInfo
}

extension WeBeepAPIClient: AccountValidator {}
