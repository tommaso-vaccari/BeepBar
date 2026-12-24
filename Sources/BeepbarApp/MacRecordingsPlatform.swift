import BeepbarCore
import BeepbarEngine
import Foundation

/// The browser behind the shared recordings engine is the Mac's WebKit session.
extension RecmanWebSession: RecordingsBrowser {}

extension RecordingsPlatform {
    /// The Mac's adapters of the shared recordings engine (#488). Every file is where 4.0.x wrote it, so a build
    /// from before the engine reads the same session, lists and history.
    /// `liveAudio` stays nil: enhanced audio is the Mac player's own pipeline.
    @MainActor static func mac(store: RecordingsSessionStore,
                               makeBrowser: @escaping @PageActor @Sendable () -> any RecordingsBrowser = { RecmanWebSession() },
                               profileEmail: @escaping @Sendable (Int, String) async -> String?) -> RecordingsPlatform {
        RecordingsPlatform(
            makeBrowser: makeBrowser,
            session: .init(load: { try store.load() }, save: { try store.save($0) }, delete: { try store.delete() },
                           expirationDate: { try store.expirationDate() }),
            listings: RecordingsListingCache.fileStorage(directory: store.directory),
            historyDirectory: store.directory,
            profileEmail: profileEmail)
    }
}
