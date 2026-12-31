import Foundation
import Testing
@testable import BeepbarCore
@testable import BeepbarEngine

/// After an offline restart the files of the folder are listed, and nothing else: no writing command
/// answers, and reading leaves the folder and the database as they were.
@Suite(.timeLimit(.minutes(1)))
struct EngineReadOnlyFolderTests {
    typealias Install = EngineCoursesTests.Install
    private let helpers = EngineCoursesTests()

    /// Whether any publish after the first listing came without it.
    private final class Listings: @unchecked Sendable {
        private let lock = NSLock()
        private var seen = false
        private var lost = false
        var wasLost: Bool { lock.withLock { lost } }
        func add(_ listed: Bool) { lock.withLock { if listed { seen = true } else if seen { lost = true } } }
    }

    private func install(token: String? = "A", owned: Bool = true) async throws -> Install {
        let install = try await Install.make(token: token, owned: owned)
        let folder = install.root.appendingPathComponent("Analisi I", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: folder.appendingPathComponent("a.pdf"))
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        let offline = WeBeepAPIError.network(.offline)
        for token in ["A", "B"] {
            install.api.answer(token, .failure(offline))
            install.fakes.validator.answer(token, .failure(offline))
        }
        return install
    }

    private func launch(_ install: Install, listings: Listings? = nil) async -> (BeepbarEngine, EventRecorder) {
        var platform = install.platform(withAccess: true)
        platform.materials = CoreMaterialsStore(database: install.database, gate: RootOperationGate(), fileStore: nil)
        let engine = BeepbarEngine(
            config: EngineConfig(), platform: platform,
            eventTap: { _, _, snapshot in listings?.add(snapshot.materials.files[1] != nil) })
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await engine.settleLaunch()
        await helpers.askForSavedCourses(engine, recorder)
        return (engine, recorder)
    }

    private func show(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        #expect(engine.submit(.showMaterials(courseID: 1)) == .ok)
        await helpers.until(engine, recorder) { $0.materials.files[1] != nil && $0.materials.loadingCourseID == nil }
    }

    /// The files of the folder (the engine's own support files aside) and the database's bytes.
    private func contents(_ install: Install) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: install.root.path)
        where !path.hasPrefix("support") && !path.hasSuffix("-shm") {
            result[path] = (try? Data(contentsOf: install.root.appendingPathComponent(path))) ?? Data()
        }
        return result
    }

    @Test func offlineTheFilesAreListedAndNothingIsChanged() async throws {
        let install = try await install()
        defer { install.remove() }
        let before = try contents(install)
        let (engine, recorder) = await launch(install)
        #expect(engine.snapshot().root.state == .unverified)
        #expect(engine.snapshot().root.readOnlyUserID == 1)
        await show(engine, recorder)
        let file = try #require(engine.snapshot().materials.files[1]?.first)
        #expect(engine.submit(.listMaterials(courseIDs: [1])) == .ok)

        for change in [MaterialChange.rename("b.pdf"), .trash, .downloadAgain] {
            #expect(engine.submit(.changeMaterial(courseID: 1, id: file.id, change)) == .state)
        }
        #expect(engine.submit(.undoMaterialChange) == .state)
        for command: EngineCommand in [
            .openOrganize(courseID: 1, restore: false), .openModuleFolders(courseID: 1),
            .renameCourseFolder(id: 1, name: "Altro"), .setCourseEnabled(id: 1, enabled: false),
            .startSync(.all), .retryRecovery, .abandonPendingMoves, .resolveChoice(choiceID: "none", option: 0),
        ] {
            _ = engine.submit(command)
        }
        let waits = engine.snapshot().waitsCompleted
        #expect(engine.submit(.wait(until: .distantPast)) == .ok)
        await helpers.until(engine, recorder) { $0.waitsCompleted > waits }
        await engine.courseRuntime.rootTask?.value

        #expect(engine.snapshot().organize == nil && engine.snapshot().moduleFolders == nil)
        #expect(!install.scopes.log.contains("recover"))
        #expect(try contents(install) == before)
    }

    /// #918 R01. A host that reads the database itself asks this first: the owner gets its folder
    /// before any window asked for the saved courses, and another sign-in gets nothing.
    @Test(arguments: ["A", "B"])
    func theListableFolderIsOnlyTheSignedInAccounts(_ token: String) async throws {
        let install = try await install(token: token)
        defer { install.remove() }
        var platform = install.platform(withAccess: true)
        platform.materials = CoreMaterialsStore(database: install.database, gate: RootOperationGate(), fileStore: nil)
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        await engine.settleLaunch()
        #expect(engine.snapshot().root.readOnlyUserID == nil)
        let listable = await engine.listableRootID()
        #expect(listable == (token == "A" ? install.rootID : nil))
    }

    /// #918 C3: the records alone would open the folder for reading, and the listings would then block on it.
    @Test func offlineASilentFolderIsNotOpenedForReading() async throws {
        let install = try await install()
        defer { install.remove() }
        var platform = install.platform(withAccess: true)
        platform.rootAnswers = { _ in false }
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        await engine.settleLaunch()
        #expect(await engine.listableRootID() == nil)
        #expect(engine.snapshot().root.readOnlyUserID == nil)
    }

    @Test(arguments: [true, false])
    func offlineARetryOpensTheFilesOnlyForAnOpenWindow(_ windowOpen: Bool) async throws {
        let install = try await install()
        defer { install.remove() }
        install.fakes.credentials.failLoads(with: .write)
        let (engine, recorder) = await launch(install)
        #expect(engine.snapshot().root.readOnlyUserID == nil)
        if windowOpen { #expect(engine.submit(.setCourseListVisible(true)) == .ok) }
        install.fakes.credentials.failLoads(with: nil)
        #expect(engine.submit(.verifyCredential) == .ok)
        guard windowOpen else {
            let waits = engine.snapshot().waitsCompleted
            #expect(engine.submit(.wait(until: .distantPast)) == .ok)
            await helpers.until(engine, recorder) { $0.waitsCompleted > waits }
            await engine.settleLaunch()
            #expect(engine.snapshot().root.readOnlyUserID == nil)
            #expect(install.scopes.log.isEmpty)
            return
        }
        // The read asked before the token came back can open the folder just before the next one
        // restores the list: the files are listed once both are there.
        await helpers.until(engine, recorder) { $0.root.readOnlyUserID == 1 && !$0.courses.courses.isEmpty }
        await show(engine, recorder)
    }

    @Test(arguments: [
        "no record", "another token", "another user", "another site", "unknown version", "unowned folder",
        "another path", "pending operation", "signed out",
    ])
    func theFilesWaitForMoodle(_ condition: String) async throws {
        let install = try await install(
            token: condition == "another token" ? "B" : condition == "signed out" ? nil : "A",
            owned: condition != "unowned folder")
        defer { install.remove() }
        var record = VerifiedIdentityRecord(
            siteID: MoodleSite.site(id: nil).id, userID: 1,
            fingerprint: CourseListSnapshot.credentialFingerprint(token: "A", siteID: MoodleSite.site(id: nil).id))
        switch condition {
        case "another user": record.userID = 2
        case "another site": record.siteID = "other"
        case "unknown version": record.version = 2
        case "another path":
            install.fakes.settings.set(.string(install.root.appendingPathComponent("other").path), for: EngineSettings.Key.rootPath)
        case "pending operation":
            try await install.database.beginScopeMove(PendingScopeMove(
                id: UUID(), rootID: install.rootID, courseID: 1, oldFolder: "Analisi I", newFolder: "Analisi II"))
        default: break
        }
        // An unowned folder has a record too: only the database says whose it is.
        install.fakes.settings.set(
            condition == "no record" ? nil : .data(try JSONEncoder().encode(record)), for: EngineSettings.Key.verifiedIdentity)

        let (engine, _) = await launch(install)
        #expect(engine.snapshot().root.readOnlyUserID == nil)
        let refusal: EngineStatus = condition == "signed out" ? .notSignedIn : .state
        #expect(engine.submit(.listMaterials(courseIDs: [1])) == refusal)
    }

    @Test func theAuthorizationTakesItsPlaceWithoutAnEmptyListing() async throws {
        let install = try await install()
        defer { install.remove() }
        let listings = Listings()
        let (engine, recorder) = await launch(install, listings: listings)
        await show(engine, recorder)
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        await helpers.refreshed(engine, recorder)
        await engine.courseRuntime.rootTask?.value
        await helpers.until(engine, recorder) { $0.root.state == .authorized && $0.materials.loadingCourseID == nil }
        #expect(engine.snapshot().root.readOnlyUserID == nil)
        #expect(!listings.wasLost)
    }

    @Test(arguments: ["another user", "sign out"])
    func theListingsGoWithTheAccount(_ event: String) async throws {
        let install = try await install()
        defer { install.remove() }
        let (engine, recorder) = await launch(install)
        await show(engine, recorder)
        if event == "sign out" {
            #expect(engine.submit(.signOut) == .ok)
        } else {
            install.api.answer("A", userID: 2, .success([remoteCourse(1, "Analisi")]))
            #expect(engine.submit(.refreshCourses) == .ok)
        }
        await helpers.until(engine, recorder) { $0.root.readOnlyUserID == nil && $0.materials.files.isEmpty }
        #expect(engine.snapshot().root.state != .authorized)
    }
}
