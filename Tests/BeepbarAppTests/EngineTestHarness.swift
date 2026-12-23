import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing
@testable import BeepbarApp

/// Puts a test controller's engine in the state a signed-in installation has, through fakes (#464).
///
/// The controller's test initializer stores the folder, its id and the selection (course 1) where
/// the engine reads them. A test that needs the engine to know the courses too builds its controller
/// with a `FakeAccount` and awaits `loadEngineCoursesForTesting()`: the engine then validates the
/// token, takes the folder as that account's (as at the upgrade from 4.0.x, when the database and
/// the folder id are the controller's) and reconciles the folder names with the database.
struct FakeAccount: Sendable {
    let token: String

    init(courses: [(id: Int64, name: String)], files: [Int64: [String]] = [:], userID: Int = 7) {
        token = MoodleRecordingProtocol.register(courses: courses, files: files, userID: userID)
    }

    var client: WeBeepAPIClient { MoodleRecordingProtocol.makeClient() }
    var downloader: RemoteDownloader { MoodleRecordingProtocol.makeDownloader() }
    var vault: CredentialVault {
        CredentialVault(read: { [token] _ in token }, write: { _ in })
    }

    func revoke() { MoodleRecordingProtocol.revoke(token: token) }
}

extension BeepbarEngine {
    /// The refresh in flight and the scope writes it queued.
    func finishCourseWorkForTesting() async {
        await courseRuntime.refreshTask?.value
        await awaitScopeWrites()
    }
}

extension WeBeepAuthenticationController {
    /// Asks the engine, not the controller, for Moodle's list, and waits for the answer to be applied.
    @discardableResult
    func loadEngineCoursesForTesting(sourceLocation: SourceLocation = #_sourceLocation) async -> EngineSnapshot {
        let host = engineHostForTesting
        #expect(host.submit(.refreshCourses) == .ok, sourceLocation: sourceLocation)
        await host.settle()
        await host.engine.finishCourseWorkForTesting()
        await host.settle()
        return host.engine.snapshot()
    }
}
