import BeepbarEngine
import Foundation

/// `EnginePlatform.priorAccount` on the Mac: the account 4.0.x last accepted, from the file next to
/// `sync.sqlite`. Read only: nothing is created, written or migrated, and a missing or unreadable file
/// (or no Application Support folder) is `nil`, "unknown".
///
/// The wiring must not pass the real provider with `--ui-preview`: a preview must not read the installed
/// app's files.
enum MacPriorAccount {
    static func provider(
        applicationSupport: @escaping @Sendable () throws -> URL = {
            try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        }
    ) -> @Sendable () -> PriorAccount? {
        {
            guard let support = try? applicationSupport() else { return nil }
            return PriorAccount.read(databaseDirectory: WeBeepAuthenticationController.installedDatabaseDirectory(applicationSupport: support))
        }
    }
}
