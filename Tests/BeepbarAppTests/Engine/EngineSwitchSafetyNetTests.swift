import Combine
import Foundation
import BeepbarEngine
import Testing
@testable import BeepbarCore
@testable import BeepbarApp

/// Behaviour of today's controller that the switch to `BeepbarEngine` must keep (#464), for what
/// the other suites do not already cover. Run over a synthetic 4.0.2 installation.
///
/// Elsewhere: the window-open refresh and its 300 s freshness and the window-scoped network watch
/// are in `SavedCourseListTests`; a manual sync waiting for a launch recovery that blocks is in
/// `SyncFinalizationTests`.
@MainActor struct EngineSwitchSafetyNetTests {
    private struct Harness {
        let install: Upgrade402Fixture
        let token: String
        let database: SyncDatabase
        let controller: WeBeepAuthenticationController

        @MainActor static func make(syncRunner: (any SyncRunner)? = nil) throws -> Harness {
            let token = MoodleRecordingProtocol.register(courses: Upgrade402Fixture.courses, userID: Upgrade402Fixture.accountID)
            let install = try Upgrade402Fixture.make(.signedIn, token: token)
            let database = try SyncDatabase(url: install.databaseFile)
            let support = install.support
            let controller = WeBeepAuthenticationController(
                testRootURL: install.syncFolder, database: database, rootID: Upgrade402Fixture.rootID,
                apiClient: MoodleRecordingProtocol.makeClient(), downloader: MoodleRecordingProtocol.makeDownloader(),
                credentialVault: CredentialVault(read: { _ in token }, write: { _ in }), deleteCredential: {},
                defaults: install.defaults, courseListStore: CourseListSnapshotStore { support }, syncRunner: syncRunner
            )
            return Harness(install: install, token: token, database: database, controller: controller)
        }

        func remove() {
            MoodleRecordingProtocol.revoke(token: token)
            install.remove()
        }
    }

    // MARK: Launch recovery

    /// Unresolved work found at launch keeps the automatic run off. The account is checked and the
    /// courses are listed, as folder ownership asks (docs/sync-behavior.en.md, "Folder ownership"),
    /// but no course is read or downloaded and the folder is left as it was.
    @Test func anAutomaticRunAfterALaunchWithUnresolvedRecoveryDownloadsNothing() async throws {
        let runner = ScriptedSyncRunner()
        runner.setAutomaticResult(.success(ScriptedSyncRunner.progress()))
        let harness = try Harness.make(syncRunner: runner)
        defer { harness.remove() }
        let controller = harness.controller
        try await leaveAnUnresolvedModuleMove(in: harness.database, root: harness.install.syncFolder, rootID: Upgrade402Fixture.rootID)
        let folder = { try harness.install.contents().files.filter { $0.key.hasPrefix("Materiali/") } }
        let before = try folder()

        await controller.settleCoursesForTesting()
        let outcome = await controller.runAutomaticSyncForTesting()
        await controller.settleRunsForTesting()

        #expect(outcome == .finished)
        #expect(controller.recoveryBlocked)
        #expect(controller.syncState == .recoveryBlocked)
        #expect(!controller.isSyncActive)
        #expect(runner.requests.isEmpty)
        let asked = MoodleRecordingProtocol.requests(token: harness.token).map(\.function)
        #expect(!asked.contains("core_course_get_contents"))
        #expect(!asked.contains(MoodleRecordingProtocol.downloadFunction))
        #expect(try folder() == before)
    }

    // MARK: Saved course list

    /// A launch that stays in the menu bar does not read the saved list: it is read when the window
    /// opens, here with Moodle unreachable so that only the file can fill the window.
    @Test func theSavedListIsReadWhenTheWindowOpensNotAtLaunch() async throws {
        let harness = try Harness.make()
        defer { harness.remove() }
        let controller = harness.controller
        MoodleRecordingProtocol.setOffline(token: harness.token, true)

        await controller.waitForCourseListWriteForTesting()

        #expect(controller.courses.isEmpty)
        #expect(controller.courseListFreshness == .unknown)
        #expect(MoodleRecordingProtocol.requests(token: harness.token).isEmpty)

        await controller.refreshOnWindowOpen().value

        #expect(controller.courses.map(\.id).sorted() == [1, 2, 3])
        #expect(controller.isShowingSavedCourseList)
    }

    // MARK: Site change

    /// Course ids belong to one university: changing it turns every course of the current folder
    /// off, on screen, in the preferences and in the database, and keeps their folders.
    @Test func changingUniversityTurnsOffTheCoursesOfTheCurrentFolderOnly() async throws {
        let harness = try Harness.make()
        defer { harness.remove() }
        let controller = harness.controller
        let database = harness.database
        let enabledKey = harness.install.key("enabled-courses.v1")
        let otherRoot = UUID()
        try await database.registerRoot(id: otherRoot, canonicalPath: harness.install.base.appending(path: "other").path)
        try await database.upsertScope(SyncScope(rootID: otherRoot, courseID: 1, displayName: "Analisi", localFolder: "analisi", enabled: true))
        await controller.refreshOnWindowOpen().value
        await controller.waitForScopeWritesForTesting()
        let other = try #require(MoodleSite.all.first { $0.id != Upgrade402Fixture.siteID })

        // Signed in, the university cannot change.
        controller.selectSite(other)
        #expect(controller.enabledCourseIDs == Upgrade402Fixture.enabledCourseIDs)

        await controller.signOut()
        // Choosing the current one changes nothing.
        controller.selectSite(.site(id: Upgrade402Fixture.siteID))
        await controller.waitForScopeWritesForTesting()
        #expect(harness.install.defaults.stringArray(forKey: enabledKey) == ["1", "2"])
        #expect(Set(try await database.scopes(rootID: Upgrade402Fixture.rootID).filter(\.enabled).map(\.courseID)) == Upgrade402Fixture.enabledCourseIDs)

        controller.selectSite(other)
        await controller.waitForSiteChangeForTesting()
        await controller.waitForScopeWritesForTesting()

        #expect(controller.enabledCourseIDs.isEmpty)
        #expect(harness.install.defaults.stringArray(forKey: enabledKey) == [])
        #expect(harness.install.defaults.string(forKey: harness.install.key("moodle-site.v1")) == other.id)
        let scopes = try await database.scopes(rootID: Upgrade402Fixture.rootID)
        #expect(scopes.filter(\.enabled).isEmpty)
        #expect(Dictionary(uniqueKeysWithValues: scopes.map { ($0.courseID, $0.localFolder) }) == Upgrade402Fixture.folders)
        #expect(try await database.scopes(rootID: otherRoot).map(\.enabled) == [true])
    }

    // MARK: Course folder names

    /// Names refused before anything is touched.
    @Test(arguments: ["", "   ", ".beepbar", " .BeepBar-backup "])
    func emptyAndReservedFolderNamesAreInvalid(_ name: String) async throws {
        let harness = try Harness.make()
        defer { harness.remove() }
        let course = try await loadedCourse(harness)

        harness.controller.renameFolder(for: course, to: name)

        #expect(harness.controller.renamingCourseID == nil)
        #expect(harness.controller.courseRenameErrors[2] == tr("Nome cartella non valido.", "Invalid folder name."))
        #expect(harness.controller.courseFolders == Upgrade402Fixture.folders)
    }

    /// Names the rename itself refuses: the current one (in any case), paths and dot directories.
    @Test(arguments: ["Appunti di Fisica", "appunti di fisica", "a/b", ".", ".."])
    func unchangedAndPathLikeFolderNamesFail(_ name: String) async throws {
        let harness = try Harness.make()
        defer { harness.remove() }
        let course = try await loadedCourse(harness)

        await rename(course, to: name, in: harness.controller)

        #expect(harness.controller.courseRenameErrors[2] == tr("Rinomina non riuscita.", "Rename failed."))
        #expect(harness.controller.courseFolders == Upgrade402Fixture.folders)
        #expect(!harness.controller.recoveryBlocked)
        #expect(try harness.install.contents().files.keys.contains("Materiali/Appunti di Fisica/Materiali/Lezioni/esercizi.txt"))
    }

    /// Another course's folder, or any folder already there, is never taken over.
    @Test(arguments: ["analisi-matematica", "chimica", "Cartella mia"])
    func anExistingFolderNameIsRefused(_ name: String) async throws {
        let harness = try Harness.make()
        defer { harness.remove() }
        try FileManager.default.createDirectory(at: harness.install.syncFolder.appending(path: "Cartella mia"), withIntermediateDirectories: true)
        let course = try await loadedCourse(harness)

        await rename(course, to: name, in: harness.controller)

        #expect(harness.controller.courseRenameErrors[2] == CourseRenameError.folderAlreadyExists.errorDescription)
        #expect(harness.controller.courseFolders == Upgrade402Fixture.folders)
    }

    /// Names 4.0.x accepts on the Mac, trimmed of surrounding spaces. Some are refused by the
    /// engine's rules (characters Windows forbids, reserved device names, a trailing dot): a
    /// folder already named this way must keep working after the switch.
    @Test(arguments: [
        ("  Analisi 1  ", "Analisi 1"), (#"Analisi <1>: "A" | B? *"#, #"Analisi <1>: "A" | B? *"#),
        (#"Analisi\1"#, #"Analisi\1"#), ("Analisi.", "Analisi."), ("CON", "CON"), (".analisi", ".analisi"),
    ])
    func otherFolderNamesAreAccepted(_ typed: String, _ stored: String) async throws {
        let harness = try Harness.make()
        defer { harness.remove() }
        let course = try await loadedCourse(harness)

        await rename(course, to: typed, in: harness.controller)

        #expect(harness.controller.courseRenameErrors[2] == nil)
        #expect(harness.controller.folder(for: course) == stored)
        let scopes = try await harness.database.scopes(rootID: Upgrade402Fixture.rootID)
        #expect(scopes.first { $0.courseID == 2 }?.localFolder == stored)
        let moved = harness.install.syncFolder.appending(path: stored).appending(path: "Materiali/Lezioni/esercizi.txt")
        #expect(try Data(contentsOf: moved) == Data("fake exercises".utf8))
    }

    /// A course with a file waiting for the user's choice keeps its folder.
    @Test func aCourseWithAnOpenConflictCannotBeRenamed() async throws {
        let harness = try Harness.make()
        defer { harness.remove() }
        await harness.controller.refreshOnWindowOpen().value
        let course = try #require(harness.controller.courses.first { $0.id == 1 })

        await rename(course, to: "Analisi nuova", in: harness.controller)

        #expect(harness.controller.courseRenameErrors[1] == tr("Rinomina non riuscita.", "Rename failed."))
        #expect(harness.controller.courseFolders == Upgrade402Fixture.folders)
    }

    private func loadedCourse(_ harness: Harness) async throws -> RemoteCourseSummary {
        await harness.controller.refreshOnWindowOpen().value
        await harness.controller.waitForScopeWritesForTesting()
        return try #require(harness.controller.courses.first { $0.id == 2 })
    }

    /// Starts a rename and waits for the controller to say it is over.
    private func rename(_ course: RemoteCourseSummary, to name: String, in controller: WeBeepAuthenticationController) async {
        controller.renameFolder(for: course, to: name)
        var observation: AnyCancellable?
        await withCheckedContinuation { continuation in
            observation = controller.$renamingCourseID.filter { $0 == nil }.first().sink { _ in continuation.resume() }
        }
        observation?.cancel()
    }
}
