import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Changing university (#464, G6). Course ids are unique within one site only: course 1 exists on both
/// sites here, enabled on the first. Like 4.0.2, the change clears the selection and turns the courses
/// of the configured folder off in its records, when that folder has an owner; folder names and exclusions stay.
@Suite(.timeLimit(.minutes(1)))
struct EngineSiteChangeTests {
    private typealias Install = EngineCoursesTests.Install
    private static let secondSite = "unipd-stem"
    private let engines = EngineCoursesTests()

    private struct App {
        let install: Install
        let engine: BeepbarEngine
        let recorder: EventRecorder
    }

    private func start(_ install: Install) async -> App {
        for (token, user) in [("A", 1), ("U", 7)] {
            install.fakes.validator.answer(token, .success(FakeAccountValidator.info(userID: user)))
            install.api.answer(token, userID: user, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        }
        let (engine, recorder) = await engines.launch(install, withAccess: true)
        return App(install: install, engine: engine, recorder: recorder)
    }

    private func run(_ app: App, _ command: EngineCommand) async {
        let before = app.engine.snapshot().generation
        #expect(app.engine.submit(command) == .ok)
        await engines.until(app.engine, app.recorder) { $0.generation > before }
    }

    private func signIn(_ app: App, _ token: String) async throws {
        let url = try #require(URL(string: "moodlemobile://token=" + Data("x:::\(token):::y".utf8).base64EncodedString()))
        let epoch = app.engine.snapshot().account.accountEpoch
        #expect(app.engine.submit(.completeLogin(callbackURL: url, cookies: [])) == .ok)
        await engines.until(app.engine, app.recorder) { $0.account.accountEpoch > epoch && $0.account.state == .connected }
        await app.engine.courseRuntime.rootTask?.value
    }

    private func refresh(_ app: App) async {
        await engines.refreshed(app.engine, app.recorder)
        await app.engine.courseRuntime.rootTask?.value
        await app.engine.awaitScopeWrites()
    }

    private func enabledOnScreen(_ app: App) -> [Int64] { app.engine.snapshot().courses.courses.filter(\.isEnabled).map(\.id) }

    private func enabledScopes(_ install: Install) async throws -> [Int64] {
        try await install.database.scopes(rootID: install.rootID).filter(\.enabled).map(\.courseID)
    }

    private func changeSite(_ app: App, to site: String?) async {
        await run(app, .signOut)
        await run(app, .updateSettings([.moodleSite(site)]))
    }

    @Test func theNewSitesCoursesAreNotEnabledByTheOldSite() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        #expect(enabledOnScreen(app) == [1])

        await changeSite(app, to: Self.secondSite)
        #expect(app.engine.snapshot().settings.enabledCourses.isEmpty)
        try await signIn(app, "U")
        await refresh(app)

        #expect(app.engine.snapshot().root.state == .differentOwner)
        #expect(enabledOnScreen(app).isEmpty)
        #expect(app.engine.snapshot().settings.enabledCourses.isEmpty)
        #expect(app.engine.snapshot().courses.selectedForSync.isEmpty)
        #expect(try await enabledScopes(install).isEmpty)
        let folders = try await install.database.scopes(rootID: install.rootID).map(\.localFolder)
        #expect(!folders.isEmpty && folders.allSatisfy { !$0.isEmpty }, "the folder names went with the selection")
    }

    @Test func returningToTheFirstUniversityWithItsFolderEnablesNothing() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        await changeSite(app, to: Self.secondSite)
        try await signIn(app, "U")
        await refresh(app)

        await changeSite(app, to: nil)
        try await signIn(app, "A")
        await refresh(app)

        #expect(app.engine.snapshot().root.state == .authorized)
        #expect(enabledOnScreen(app).isEmpty)
        #expect(app.engine.snapshot().settings.enabledCourses.isEmpty)
    }

    /// A folder of another university than the one being left keeps its records: its owner did not leave it.
    @Test func leavingAnotherUniversityDoesNotTouchTheFolder() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        await changeSite(app, to: Self.secondSite)
        await app.engine.awaitScopeWrites()
        let scope = try #require(try await install.database.scopes(rootID: install.rootID).first { $0.courseID == 1 })
        try await install.database.upsertScope(SyncScope(
            rootID: scope.rootID, courseID: scope.courseID, displayName: scope.displayName, localFolder: scope.localFolder, enabled: true))

        await run(app, .updateSettings([.moodleSite(nil)]))
        await app.engine.awaitScopeWrites()

        #expect(try await enabledScopes(install) == [1])
    }

    /// The records are turned off before anything reads them again, however slow the write is.
    @Test func aSlowWriteIsStillSeenByTheNextReadOfTheRecords() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        let gate = PlainGate()
        install.scopes.holdNextDisable(gate)
        await changeSite(app, to: Self.secondSite)
        await run(app, .updateSettings([.moodleSite(nil)]))

        let url = try #require(URL(string: "moodlemobile://token=" + Data("x:::A:::y".utf8).base64EncodedString()))
        #expect(app.engine.submit(.completeLogin(callbackURL: url, cookies: [])) == .ok)
        await engines.until(app.engine, app.recorder) { $0.account.state == .connected }
        _ = app.engine.submit(.refreshCourses)
        // Drains the engine's queue, so the sign-in and the refresh reach their read of the records.
        for saver in [true, false, true] { await run(app, .updateSettings([.dataSaver(saver)])) }
        let log = install.scopes.log
        let disable = try #require(log.lastIndex(of: "disable"))
        #expect(!log[disable...].contains("scopes"), "the records were read before they were turned off")

        gate.open()
        await refresh(app)
        #expect(enabledOnScreen(app).isEmpty)
        #expect(try await enabledScopes(install).isEmpty)
    }

    /// The change of university does not depend on the database answering.
    @Test func aFailedWriteStillChangesUniversityAndClearsTheSelection() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        install.scopes.failNextDisable()

        await changeSite(app, to: Self.secondSite)
        await app.engine.awaitScopeWrites()

        #expect(app.engine.snapshot().settings.moodleSite == Self.secondSite)
        #expect(app.engine.snapshot().settings.enabledCourses.isEmpty)
        #expect(try await enabledScopes(install) == [1])
    }

    /// Known limit (#464, docs/sync-behavior.en.md "Folder ownership"): a folder from before owners were
    /// recorded, confirmed for another site than its records are from, keeps its stored selection, so a
    /// course with the same id on the new site is enabled. The student can turn it off.
    @Test func anUnownedFolderConfirmedForAnotherSiteKeepsItsStoredSelection() async throws {
        let install = try await Install.make(token: nil, owned: false)
        defer { install.remove() }
        let app = await start(install)
        await run(app, .updateSettings([.moodleSite(Self.secondSite)]))
        try await signIn(app, "U")
        await refresh(app)
        let confirmation = try #require(app.engine.snapshot().root.confirmation)
        #expect(enabledOnScreen(app).isEmpty)

        await run(app, .confirmRootOwnership(confirmation))
        await app.engine.courseRuntime.rootTask?.value

        #expect(app.engine.snapshot().root.state == .authorized)
        // The grant reconciles the confirmed list with the folder's records, as a refresh does.
        #expect(enabledOnScreen(app) == [1])
        #expect(app.engine.snapshot().settings.enabledCourses == [1])

        await run(app, .setCourseEnabled(id: 1, enabled: false))
        await app.engine.awaitScopeWrites()
        await engines.refreshAgain(app.engine, app.recorder)
        #expect(enabledOnScreen(app).isEmpty)
        #expect(try await enabledScopes(install).isEmpty)
    }
}
