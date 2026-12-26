import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing
import os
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
    /// The refresh and folder change in flight and the saved-list and scope writes they queued.
    func finishCourseWorkForTesting() async {
        await courseRuntime.rootTask?.value
        await courseRuntime.refreshTask?.value
        await courseRuntime.renameTask?.value
        await courseRuntime.savedListTask?.value
        await settleCourseListIO()
        await awaitScopeWrites()
    }
}

extension WeBeepAuthenticationController {
    /// Waits for what the engine was told to do, until it is mirrored by the controller.
    func settleCoursesForTesting() async {
        let host = engineHostForTesting
        await host.settle()
        await host.engine.finishCourseWorkForTesting()
        await host.settle()
        await waitForRootChangeForTesting()
    }

    /// Returns once a university change asked of the engine has turned the old records off: the
    /// engine takes the command first and writes them on a task of its own, which
    /// `waitForScopeWritesForTesting()` (the app's own writes) does not wait for.
    func waitForSiteChangeForTesting() async {
        await settleEngineForTesting()
        await engineHostForTesting.engine.awaitScopeWrites()
    }

    func waitForCourseListWriteForTesting() async {
        await courseListPruneForTesting?.value
        await settleCoursesForTesting()
    }

    /// The saved list read again, as a window that opens during a run reads it.
    func restoreSavedCourseListForTesting() async {
        _ = engineHostForTesting.submit(.loadSavedCourses)
        await settleCoursesForTesting()
    }

    /// A run as the app sees one: the engine's snapshot says it is going, then that it ended
    /// with these notices. Returns once the listing asked for at its end has been read.
    func endRunForTesting(excludedUpdates: [ExcludedUpdate] = []) async {
        let host = engineHostForTesting
        var next = host.engine.snapshot()
        next.sync.activeOperationID = UUID()
        host.apply(next)
        next.sync.activeOperationID = nil
        next.sync.excludedUpdates = excludedUpdates
        host.apply(next)
        await host.finishMaterialsReads()
    }

    /// What picking `url` in the panel does.
    func useRootForTesting(_ url: URL) async {
        await useRoot(url.standardizedFileURL)
        await settleCoursesForTesting()
    }

    /// Asks the engine, not the controller, for Moodle's list, and waits for the answer to be applied.
    @discardableResult
    func loadEngineCoursesForTesting(sourceLocation: SourceLocation = #_sourceLocation) async -> EngineSnapshot {
        let host = engineHostForTesting
        #expect(host.submit(.refreshCourses) == .ok, sourceLocation: sourceLocation)
        await settleCoursesForTesting()
        return host.engine.snapshot()
    }
}

/// The engine's wall clock, moved by hand. A sleep that is already due returns at once, as the
/// engine's barriers need; any other ends only when cancelled.
final class ManualEngineClock: EngineClock {
    private let time = OSAllocatedUnfairLock(initialState: Date())

    func advance(by seconds: TimeInterval) { time.withLock { $0 += seconds } }
    func now() -> Date { time.withLock { $0 } }
    func sleep(until deadline: Date) async throws {
        if deadline <= now() { return }
        for await _ in AsyncStream<Never>.makeStream().stream {}
        try Task.checkCancellation()
    }
}

/// The text the module folder sheet shows for an error.
func engineModuleFolderMessage(_ error: any Error) -> String { BeepbarEngine.moduleFoldersMessage(error).text }

/// The message «Organizza le cartelle» shows for an error.
func engineOrganizeMessage(_ error: any Error, applying: Bool) -> BilingualText? { OrganizeCopy.message(for: error, applying: applying, platform: "WeBeep") }
