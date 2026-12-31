import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Ports of the controller's course-list behaviour (`SavedCourseListTests`, `CourseSelectionDuringRefreshTests`)
/// onto the engine, plus the epoch and stale-result rules. A real `SyncDatabase` and a real
/// `CourseListSnapshotStore` over a throwaway folder; the API, the clock and the root access are fakes.
/// Time never moves and nothing sleeps: every wait is on a gate, a stream or an event.
@Suite(.timeLimit(.minutes(1)))
struct EngineCoursesTests {
    /// One install: a sync folder with its database (course 1 enabled in "Analisi I", course 2 off) and
    /// the folder the saved list lives in. Each `launch` is one start of the engine.
    struct Install {
        let root: URL
        let database: SyncDatabase
        let rootID: UUID
        let storeFolder: URL
        let fakes: FakePlatform
        let api = FakeCourseAPI()
        let scopes: GatedCourseScopes
        let access = FakeRootAccess()

        /// `owned: false` is a 4.0.x installation: the records carry no owner.
        static func make(token: String? = "A", seed: Bool = true, owned: Bool = true) async throws -> Install {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("EngineCoursesTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let database = try SyncDatabase(url: root.appendingPathComponent("state.sqlite"), durability: .unflushed)
            let gate = RootOperationGate()
            let rootID = UUID()
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            // The folder is the account's (#581): the user `FakeCourseAPI` answers with by default.
            let owner = try #require(SyncRootOwner(siteID: MoodleSite.site(id: nil).id, userID: 1))
            if owned { _ = try await database.bindRoot(id: rootID, owner: owner) }
            if seed {
                try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Analisi", localFolder: "Analisi I", enabled: true))
                try await database.upsertScope(SyncScope(rootID: rootID, courseID: 2, displayName: "Fisica", localFolder: "Fisica", enabled: false))
            }
            let fakes = FakePlatform(token: token)
            fakes.settings.set(.string(root.path), for: EngineSettings.Key.rootPath)
            fakes.settings.set(.string(rootID.uuidString), for: EngineSettings.Key.rootID)
            // User 1 signed in here before with token "A" (#581): its saved list shows folder names.
            let verified = VerifiedIdentityRecord(
                siteID: owner.siteID, userID: owner.userID,
                fingerprint: CourseListSnapshot.credentialFingerprint(token: "A", siteID: owner.siteID))
            if owned { fakes.settings.set(.data(try JSONEncoder().encode(verified)), for: EngineSettings.Key.verifiedIdentity) }
            if seed { fakes.settings.set(.strings(["1"]), for: EngineSettings.Key.enabledCourses) }
            return Install(
                root: root, database: database, rootID: rootID, storeFolder: root.appendingPathComponent("support", isDirectory: true),
                fakes: fakes, scopes: GatedCourseScopes(SyncDatabaseCourseScopes(database: database, gate: gate)))
        }

        var file: URL { storeFolder.appendingPathComponent(CourseListSnapshotStore.fileName) }
        func cache() -> CourseListSnapshotStore {
            let folder = storeFolder
            return CourseListSnapshotStore(durability: .unflushed) { folder }
        }
        func identity(_ token: String) -> CourseListSnapshot.Identity {
            CourseListSnapshot.Identity(siteID: MoodleSite.site(id: nil).id, rootID: rootID, token: token)
        }
        /// Writes a saved list directly, as an earlier launch would have.
        func save(_ courses: [RemoteCourseSummary], token: String) async throws {
            try await cache().save(courses, identity: identity(token), now: fakes.clock.now())
        }
        func platform(withAccess: Bool = false) -> EnginePlatform {
            fakes.coursePlatform(api: api, cache: cache(), scopes: scopes, rootAccess: withAccess ? access : nil)
        }
        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    /// Starts an engine (one launch) whose host shows the courses, and waits for the saved list.
    func launch(
        _ install: Install, withAccess: Bool = false, tap: (@Sendable (EngineEvent, UInt64, EngineSnapshot) -> Void)? = nil
    ) async -> (BeepbarEngine, EventRecorder) {
        let engine = BeepbarEngine(config: EngineConfig(), platform: install.platform(withAccess: withAccess), eventTap: tap)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await askForSavedCourses(engine, recorder)
        return (engine, recorder)
    }

    /// What the host does when its window opens; returns when the read is over.
    func askForSavedCourses(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        let waits = engine.snapshot().waitsCompleted
        #expect(engine.submit(.loadSavedCourses) == .ok)
        // Commands run in order: once this one has run, the read has been started.
        #expect(engine.submit(.wait(until: .distantPast)) == .ok)
        await until(engine, recorder) { $0.waitsCompleted > waits }
        await engine.settleLaunch()
    }

    /// Returns once `condition` holds for a published snapshot, waiting on delivered events only.
    func until(_ engine: BeepbarEngine, _ recorder: EventRecorder, _ condition: (EngineSnapshot) -> Bool) async {
        while true {
            // One snapshot for both the check and the generation to wait for: a publish between two
            // reads would otherwise be waited for after it was missed.
            let current = engine.snapshot()
            if condition(current) { return }
            await recorder.waitForGeneration(current.generation + 1)
            if Task.isCancelled { return }
        }
    }

    /// Another refresh of an already confirmed list: returns when it has ended.
    func refreshAgain(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        let before = engine.snapshot().generation
        _ = engine.submit(.refreshCourses)
        await until(engine, recorder) { $0.generation > before && !$0.courses.isLoading }
        await engine.settleCourseListIO()
    }

    func refreshed(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        _ = engine.submit(.refreshCourses)
        await until(engine, recorder) { $0.courses.freshness == .current }
        await engine.settleCourseListIO()
    }

    func staleMessage(_ install: Install, _ text: String) async {
        for await message in install.fakes.log.messages where message.contains(text) { return }
    }

    // MARK: the list

    /// Was `aRelaunchShowsTheSavedListBeforeAskingMoodle`.
    @Test func aRelaunchShowsTheSavedListBeforeAskingMoodle() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (first, firstRecorder) = await launch(install)
        #expect(first.snapshot().courses.freshness == .unknown)
        await refreshed(first, firstRecorder)
        #expect(FileManager.default.fileExists(atPath: install.file.path))
        let fetchesBefore = install.api.fetchCount

        let (relaunched, recorder) = await launch(install)
        let saved = relaunched.snapshot().courses
        guard case .saved = saved.freshness else {
            Issue.record("The first list shown was not the saved one: \(saved.freshness)")
            return
        }
        #expect(saved.courses.map(\.id) == [1, 2])
        #expect(saved.courses.first?.folder == "Analisi I", "the saved list's folder did not come from the database")
        #expect(install.api.fetchCount == fetchesBefore, "the saved list waited for the network")
        await refreshed(relaunched, recorder)
        #expect(relaunched.snapshot().courses.freshness == .current)
        #expect(install.api.fetchCount > fetchesBefore)
        #expect(relaunched.snapshot().courses.courses.map(\.id) == [1, 2])
    }

    /// Was `anOfflineLaunchKeepsTheSavedListAndReportsTheFailure`.
    @Test func anOfflineLaunchKeepsTheSavedListAndReportsTheFailure() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")], token: "A")
        install.api.answer("A", .failure(WeBeepAPIError.network(.offline)))
        let (engine, recorder) = await launch(install)
        _ = engine.submit(.refreshCourses)
        await until(engine, recorder) { !$0.courses.isLoading && $0.courses.loadError != nil }
        let courses = engine.snapshot().courses
        #expect(courses.courses.map(\.id) == [1, 2])
        guard case .saved = courses.freshness else {
            Issue.record("Offline, the saved list was not kept as saved: \(courses.freshness)")
            return
        }
        #expect(courses.loadError != nil && !courses.isLoading)
        #expect(FileManager.default.fileExists(atPath: install.file.path))
        let error = await engine.lastCourseRefreshError
        guard case .network(.offline)? = error as? WeBeepAPIError else {
            Issue.record("a host cannot tell the connection failed: \(String(describing: error))")
            return
        }
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        await refreshed(engine, recorder)
        #expect(await engine.lastCourseRefreshError == nil, "an old failure outlived the refresh that worked")
    }

    /// Was `anotherSignInNeverSeesTheSavedList`.
    @Test func anotherSignInNeverSeesTheSavedList() async throws {
        let install = try await Install.make(token: "B")
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")], token: "A")
        let (engine, _) = await launch(install)
        #expect(engine.snapshot().courses.courses.isEmpty)
        #expect(engine.snapshot().courses.freshness == .unknown)
        #expect(!FileManager.default.fileExists(atPath: install.file.path), "account A's list was left on disk")
    }

    /// Was `signingOutDeletesTheSavedList`.
    @Test func signingOutDeletesTheSavedList() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        #expect(FileManager.default.fileExists(atPath: install.file.path))
        _ = engine.submit(.signOut)
        await until(engine, recorder) { $0.account.state == .notConnected }
        await engine.settleCourseListIO()
        #expect(engine.snapshot().courses.courses.isEmpty)
        #expect(engine.snapshot().courses.freshness == .unknown)
        #expect(!FileManager.default.fileExists(atPath: install.file.path))
    }

    /// Was `aLaunchWithoutACredentialDeletesTheSavedList`.
    @Test func aLaunchWithoutACredentialDeletesTheSavedList() async throws {
        let install = try await Install.make(token: nil)
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        _ = await launch(install)
        #expect(!FileManager.default.fileExists(atPath: install.file.path))
    }

    /// Was `aLaunchDeletesAnExpiredListWithoutTheWindow`: written 31 days before the engine's clock.
    @Test func aLaunchDeletesAnExpiredList() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.cache().save(
            [remoteCourse(1, "Analisi")], identity: install.identity("A"), now: install.fakes.clock.now().addingTimeInterval(-31 * 86_400))
        let (engine, _) = await launch(install)
        #expect(!FileManager.default.fileExists(atPath: install.file.path))
        #expect(engine.snapshot().courses.freshness == .unknown)
    }

    /// Was `anUnchangedRefreshWritesNothing`.
    @Test func anUnchangedRefreshWritesNothing() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        let original = try Data(contentsOf: install.file)
        let savedAt = try CourseListSnapshotCodec.decode(original, expecting: install.identity("A"), now: install.fakes.clock.now()).savedAt
        for _ in 0..<3 { await refreshAgain(engine, recorder) }
        #expect(try Data(contentsOf: install.file) == original, "an unchanged list was rewritten")
        let again = try CourseListSnapshotCodec.decode(Data(contentsOf: install.file), expecting: install.identity("A"), now: install.fakes.clock.now())
        #expect(again.savedAt == savedAt)

        // A changed list is written at once.
        install.api.answer("A", .success([remoteCourse(1, "Analisi matematica"), remoteCourse(2, "Fisica")]))
        await refreshAgain(engine, recorder)
        let changed = try CourseListSnapshotCodec.decode(Data(contentsOf: install.file), expecting: install.identity("A"), now: install.fakes.clock.now())
        #expect(changed.summaries.map(\.displayName) == ["Analisi matematica", "Fisica"])
    }

    /// Was `restoringASavedListRecordsNothing`, and the #98 rule: a restored list selects nothing.
    @Test func aRestoredListRecordsNothingAndSelectsNothing() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi matematica"), remoteCourse(2, "Fisica")], token: "A")
        let before = try await install.database.scopes(rootID: install.rootID)
        let (engine, recorder) = await launch(install)
        var courses = engine.snapshot().courses
        guard case .saved = courses.freshness else {
            Issue.record("not restored")
            return
        }
        #expect(courses.courses.map(\.displayName).contains("Analisi matematica"))
        #expect(courses.courses.first { $0.id == 1 }?.folder == "Analisi I")
        #expect(courses.courses.first { $0.id == 1 }?.isEnabled == true, "the saved selection is shown")
        #expect(courses.selectedForSync.isEmpty, "a list restored from disk selected something to sync")
        let after = try await install.database.scopes(rootID: install.rootID)
        #expect(after.map(\.displayName) == before.map(\.displayName))
        #expect(after.map(\.localFolder) == before.map(\.localFolder))

        // Switches and renames wait for Moodle's list.
        let generation = engine.snapshot().generation
        #expect(engine.submit(.setCourseEnabled(id: 2, enabled: true)) == .ok)
        await recorder.waitForGeneration(generation + 1)
        #expect(engine.snapshot().lastRejection == .state)
        #expect(engine.snapshot().settings.enabledCourses == [1])
        try FileManager.default.createDirectory(at: install.root.appendingPathComponent("Analisi I"), withIntermediateDirectories: true)
        #expect(engine.submit(.renameCourseFolder(id: 1, name: "Analisi rinominata")) == .ok)
        await recorder.waitForGeneration(generation + 2)
        #expect(engine.snapshot().lastRejection == .state)
        courses = engine.snapshot().courses
        #expect(courses.renamingCourseID == nil && courses.renameErrors.isEmpty)
        #expect(try await install.database.scopes(rootID: install.rootID).map(\.enabled) == before.map(\.enabled))
        #expect(try await install.database.scopes(rootID: install.rootID).map(\.localFolder) == before.map(\.localFolder))
        #expect(!FileManager.default.fileExists(atPath: install.root.appendingPathComponent("Analisi rinominata").path))
    }

    /// Was `aSyncThatCannotRefreshNeverSyncsTheSavedList`: until Moodle confirms, nothing is selected.
    @Test func theSelectionForASyncIsEmptyUntilMoodleConfirms() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")], token: "A")
        install.api.answer("A", .failure(WeBeepAPIError.network(.offline)))
        let (engine, recorder) = await launch(install)
        #expect(engine.snapshot().courses.selectedForSync.isEmpty)
        _ = engine.submit(.refreshCourses)
        await until(engine, recorder) { !$0.courses.isLoading && $0.courses.loadError != nil }
        #expect(engine.snapshot().courses.selectedForSync.isEmpty, "a failed refresh left the saved list selecting courses")
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        await refreshed(engine, recorder)
        #expect(engine.snapshot().courses.selectedForSync == [1])
    }

    /// Was `choosingAFolderOverASavedListUsesMoodlesList`.
    @Test func choosingAFolderOverASavedListUsesMoodlesList() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica"), remoteCourse(9, "Corso finito")], token: "A")
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await launch(install, withAccess: true)
        #expect(engine.snapshot().courses.courses.map(\.id).contains(9))
        let newRoot = FileManager.default.temporaryDirectory.appendingPathComponent("EngineCoursesTests-new-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: newRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: newRoot) }
        #expect(engine.submit(.setRoot(newRoot.path)) == .ok)
        await until(engine, recorder) { $0.courses.freshness == .current }
        let newRootID = try #require(try await install.database.rootID(canonicalPath: newRoot.path))
        let scopes = try await install.database.scopes(rootID: newRootID)
        #expect(!scopes.contains { $0.courseID == 9 }, "the saved list created records in the new folder")
        #expect(engine.snapshot().courses.courses.map(\.id) == [1, 2])
        #expect(engine.snapshot().settings.rootPath == newRoot.path)
        #expect(engine.snapshot().settings.rootID == newRootID)
        #expect(engine.snapshot().courses.rootEpoch == 1)
    }

    // MARK: enablement

    /// A course joined from outside the app, by the agent CLI or on the site, is listed and not synced
    /// until the user selects it (#602).
    @Test func aCourseThatAppearsLaterIsNotSelected() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(3, "Chimica")]))
        _ = engine.submit(.refreshCourses)
        await until(engine, recorder) { $0.courses.courses.count == 2 && !$0.courses.isLoading }
        await engine.settleCourseListIO()
        #expect(engine.snapshot().settings.enabledCourses == [1])
        #expect(install.fakes.settings.value(EngineSettings.Key.enabledCourses) == .strings(["1"]))
    }

    @Test func issue1064PickerDefersDownloadsAndOptInOnlyAddsUnseenCourses() async throws {
        let install = try await Install.make(seed: false)
        defer { install.remove() }
        var platform = install.platform()
        platform.offersCoursePicker = true
        let key = EngineSettings.Key.courseEnrollment(site: MoodleSite.site(id: nil).id, user: 1, root: install.rootID)
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        let courses = (1...4).map {
            RemoteCourseSummary(id: Int64($0), shortName: String($0), displayName: "Course \($0)", isVisible: true,
                                startDate: install.fakes.clock.now() - 86_400, endDate: nil)
        }
        install.api.answer("A", .success([courses[0]]))
        await refreshed(engine, recorder)
        #expect(engine.snapshot().settings.enabledCourses.isEmpty)
        #expect(install.fakes.settings.value(key) == .string("pending"))
        // Course 2 was already visible at opt-in but has no scope. Course 1 is explicitly off.
        install.fakes.settings.set(.strings(["1", "2"]), for: key)
        install.api.answer("A", .success(Array(courses.prefix(3))))
        await refreshAgain(engine, recorder)
        #expect(engine.snapshot().settings.enabledCourses == [3])
        install.fakes.settings.set(nil, for: key)
        install.api.answer("A", .success(courses))
        await refreshAgain(engine, recorder)
        #expect(engine.snapshot().settings.enabledCourses == [3])
    }

    /// The first confirmed list selects this year's courses, once, on macOS and Windows alike (#872, #891).
    @Test func aNewInstallationStartsWithTheCurrentCourses() async throws {
        let install = try await Install.make(seed: false)
        defer { install.remove() }
        let now = install.fakes.clock.now()
        func course(_ id: Int64, startedDaysAgo days: Double) -> RemoteCourseSummary {
            RemoteCourseSummary(id: id, shortName: String(id), displayName: "Course \(id)", isVisible: true, startDate: now - days * 86_400, endDate: nil)
        }
        install.api.answer("A", .success([]))
        let engine = BeepbarEngine(config: EngineConfig(), platform: install.platform())
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        // Not in any course yet: the empty list does not use up the first selection.
        await refreshed(engine, recorder)
        #expect(install.fakes.settings.value(EngineSettings.Key.enabledCourses) == nil)
        install.api.answer("A", .success([course(1, startedDaysAgo: 100), course(2, startedDaysAgo: 900)]))
        await refreshAgain(engine, recorder)
        let first: Set<Int64> = [1]
        #expect(engine.snapshot().settings.enabledCourses == first)
        #expect(Set(engine.snapshot().courses.courses.filter(\.isEnabled).map(\.id)) == first)
        #expect(Set(try await install.database.scopes(rootID: install.rootID).filter(\.enabled).map(\.courseID)) == first)

        // The user turns it off: a refresh does not turn it on again.
        #expect(engine.submit(.setCourseEnabled(id: 1, enabled: false)) == .ok)
        await until(engine, recorder) { $0.settings.enabledCourses.isEmpty }
        await refreshAgain(engine, recorder)
        #expect(engine.snapshot().settings.enabledCourses.isEmpty)
        #expect(install.fakes.settings.value(EngineSettings.Key.enabledCourses) == .strings([]))
    }

    /// An upgrade, a new folder: whoever has a stored selection, also an empty one, has chosen (#891).
    @Test(arguments: [[String](), ["2"]]) func aStoredSelectionIsNeverReplaced(stored: [String]) async throws {
        let install = try await Install.make(seed: false)
        defer { install.remove() }
        install.fakes.settings.set(.strings(stored), for: EngineSettings.Key.enabledCourses)
        let now = install.fakes.clock.now()
        install.api.answer("A", .success([1, 2].map {
            RemoteCourseSummary(id: $0, shortName: String($0), displayName: "Course \($0)", isVisible: true, startDate: now - 86_400, endDate: nil)
        }))
        let engine = BeepbarEngine(config: EngineConfig(), platform: install.platform())
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await refreshed(engine, recorder)
        #expect(engine.snapshot().settings.enabledCourses == Set(stored.compactMap(Int64.init)))
        #expect(install.fakes.settings.value(EngineSettings.Key.enabledCourses) == .strings(stored))
    }

    /// Enabling writes `enabled-courses.v1` and the scope; disabling keeps the local files (#386).
    @Test func enablingAndDisablingKeepsLocalFiles() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        let notes = install.root.appendingPathComponent("Fisica/notes.txt")
        try FileManager.default.createDirectory(at: notes.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("local".utf8).write(to: notes)

        var generation = engine.snapshot().generation
        #expect(engine.submit(.setCourseEnabled(id: 2, enabled: true)) == .ok)
        await recorder.waitForGeneration(generation + 1)
        #expect(engine.snapshot().courses.courses.first { $0.id == 2 }?.isEnabled == true)
        #expect(engine.snapshot().settings.enabledCourses == [1, 2])
        #expect(install.fakes.settings.value(EngineSettings.Key.enabledCourses) == .strings(["1", "2"]))
        await engine.awaitScopeWrites()
        #expect(try await install.database.scope(rootID: install.rootID, courseID: 2)?.enabled == true)

        generation = engine.snapshot().generation
        #expect(engine.submit(.setCourseEnabled(id: 2, enabled: false)) == .ok)
        await recorder.waitForGeneration(generation + 1)
        await engine.awaitScopeWrites()
        #expect(try await install.database.scope(rootID: install.rootID, courseID: 2)?.enabled == false)
        #expect(try String(contentsOf: notes, encoding: .utf8) == "local")
        #expect(engine.snapshot().courses.selectedForSync == [1])
    }

    /// The `scopeWriteTask` rule: writes run in order, and `awaitScopeWrites` (what a run awaits) only
    /// returns after the last one.
    @Test func scopeWritesRunInOrderAndCanBeAwaited() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        install.scopes.holdNextUpserts(1)
        let generation = engine.snapshot().generation
        _ = engine.submit(.setCourseEnabled(id: 2, enabled: true))
        _ = engine.submit(.setCourseEnabled(id: 1, enabled: false))
        await recorder.waitForGeneration(generation + 2)
        for await message in install.scopes.started where message == "upsert:2" { break }
        // The second write must not have started while the first is held.
        #expect(!install.scopes.log.contains("upsert:1:false"))
        let waiting = Task { await engine.awaitScopeWrites() }
        install.scopes.releaseUpsert()
        await waiting.value
        let log = install.scopes.log.filter { $0.hasPrefix("upsert") }
        #expect(log == ["upsert:2:true", "upsert-done:2", "upsert:1:false", "upsert-done:1"])
    }

    /// Was `courseSelectionCannotChangeDuringRefresh`.
    @Test func courseSelectionCannotChangeDuringARefresh() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]), hold: true)
        _ = engine.submit(.refreshCourses)
        for await _ in install.api.started { if install.api.fetchCount == 2 { break } }
        // The request can start before the snapshot that says so is published.
        await until(engine, recorder) { $0.courses.isLoading }
        let generation = engine.snapshot().generation
        _ = engine.submit(.setCourseEnabled(id: 1, enabled: false))
        await recorder.waitForGeneration(generation + 1)
        #expect(engine.snapshot().lastRejection == .busy)
        #expect(engine.snapshot().settings.enabledCourses == [1])
        install.api.release("A")
    }

    // MARK: renames

    /// Was `renamingARestoredCourseFolderNeedsNoPrompt`.
    @Test func renamingARestoredCourseFolderNeedsNoPrompt() async throws {
        let install = try await Install.make(seed: false)
        defer { install.remove() }
        let store = try FileStore(root: install.root)
        let identity = try await store.ensureTopLevelDirectory("Course").identity
        try await install.database.upsertScope(SyncScope(
            rootID: install.rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true,
            managedDirectory: DirectoryIdentity(device: identity.device + 1, inode: identity.inode + 1)))
        try Data("local notes".utf8).write(to: install.root.appendingPathComponent("Course/notes.txt"))
        install.api.answer("A", .success([remoteCourse(1, "Course")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        #expect(engine.submit(.renameCourseFolder(id: 1, name: "Renamed")) == .ok)
        await until(engine, recorder) { $0.courses.courses.first?.folder == "Renamed" && $0.courses.renamingCourseID == nil }
        let courses = engine.snapshot().courses
        #expect(courses.courses.first?.sidebarName == "Renamed" && courses.courses.first?.title == "Course", "a sidebar follows the student's name")
        #expect(courses.renameErrors.isEmpty)
        #expect(try String(contentsOf: install.root.appendingPathComponent("Renamed/notes.txt"), encoding: .utf8) == "local notes")
        #expect(try await install.database.scope(rootID: install.rootID, courseID: 1)?.managedDirectory == identity)
    }

    /// Was `automaticLegacyFolderRenameKeepsTheRestoredIdentity`.
    @Test func anAutomaticLegacyFolderRenameKeepsTheRestoredIdentity() async throws {
        let install = try await Install.make(seed: false)
        defer { install.remove() }
        let store = try FileStore(root: install.root)
        let identity = try await store.ensureTopLevelDirectory("Numerical Analysis").identity
        try await install.database.upsertScope(SyncScope(
            rootID: install.rootID, courseID: 1, displayName: "Numerical Analysis", localFolder: "Numerical Analysis", enabled: true,
            managedDirectory: DirectoryIdentity(device: identity.device + 1, inode: identity.inode + 1)))
        install.api.answer("A", .success([remoteCourse(1, "Numerical Analysis")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        #expect(engine.snapshot().courses.courses.first?.folder == "numerical-analysis")
        #expect(try await install.database.scope(rootID: install.rootID, courseID: 1)?.managedDirectory == identity)
        #expect(FileManager.default.fileExists(atPath: install.root.appendingPathComponent("numerical-analysis").path))
    }

    /// Adapted from `unreadableScopesFailRefreshInsteadOfUsingGeneratedFolders` (the table is not dropped;
    /// the scope read throws): the refresh fails, nothing is confirmed, no folder is invented.
    @Test func unreadableScopesFailTheRefreshInsteadOfUsingGeneratedFolders() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Course")]))
        install.scopes.failScopeReads()
        let (engine, recorder) = await launch(install)
        _ = engine.submit(.refreshCourses)
        await until(engine, recorder) { !$0.courses.isLoading && $0.courses.loadError != nil }
        let courses = engine.snapshot().courses
        #expect(courses.freshness == .unknown && courses.courses.isEmpty)
        #expect(engine.snapshot().settings.enabledCourses == [1])
        #expect(courses.selectedForSync.isEmpty)
    }

    @Test func renameAndRootArgumentsAreValidatedAtSubmit() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        let (engine, recorder) = await launch(install, withAccess: true)
        await refreshed(engine, recorder)
        let tooLong = String(repeating: "x", count: 256)
        for bad in ["", "  ", ".beepbar", ".BeepBar-x"] {
            #expect(engine.submit(.renameCourseFolder(id: 1, name: bad)) == .invalidArgument, "accepted \(bad.debugDescription)")
        }
        let onlyWindowsRefuses = ["a\\b", "CON", "con.txt", "COM1", "lpt9.log", "NUL", "a:b", "a?", "name.", "tab\tname", tooLong]
        for bad in ["", "  ", ".", "..", "a/b", ".beepbar", ".BeepBar-x"] + onlyWindowsRefuses {
            #expect(CourseFolders.validatedName(bad, rules: .windows) == nil, "accepted \(bad.debugDescription)")
        }
        for name in onlyWindowsRefuses {
            #expect(CourseFolders.validatedName(name, rules: .posix) == name, "refused \(name.debugDescription)")
        }
        for bad in ["", "  ", ".beepbar", " .BeepBar-backup "] {
            #expect(CourseFolders.validatedName(bad, rules: .posix) == nil, "accepted \(bad.debugDescription)")
        }
        for good in ["Analisi 2", "  trimmed  ", "COM10", "CONSOLE", "a.b", "è"] {
            #expect(CourseFolders.validatedName(good, rules: .windows) != nil, "refused \(good.debugDescription)")
        }
        #expect(CourseFolders.validatedName("  trimmed  ", rules: .windows) == "trimmed")
        #expect(CourseFolders.validatedName("  CON. ", rules: .posix) == "CON.")
        #expect(engine.submit(.renameCourseFolder(id: 0, name: "x")) == .invalidArgument)
        #expect(engine.submit(.renameCourseFolder(id: 99, name: "x")) == .notFound)
        #expect(engine.submit(.setCourseEnabled(id: 99, enabled: true)) == .notFound)
        #expect(engine.submit(.setCourseEnabled(id: -1, enabled: true)) == .invalidArgument)
        for bad in ["", "relative/path", "C:", "\u{0}", "C:folder"] + Self.invalidHere {
            #expect(engine.submit(.setRoot(bad)) == .invalidArgument, "accepted \(bad.debugDescription)")
        }
        for good in Self.validHere {
            #expect(BeepbarEngine.isAbsolutePath(good), "refused \(good)")
        }
    }

#if os(Windows)
    static let validHere = ["C:\\Users\\x\\BeepBar", "C:/x", "\\\\server\\share", "\\\\server\\share\\x"]
    static let invalidHere = ["/x", "\\\\server", "\\\\", "\\x"]
#else
    static let validHere = ["/tmp/x", "/"]
    static let invalidHere = ["C:\\x", "\\\\server\\share"]
#endif

    @Test func commandsNeedAnAccountAndTheirSeams() async throws {
        let install = try await Install.make(token: nil)
        defer { install.remove() }
        let (engine, _) = await launch(install)
        #expect(engine.submit(.refreshCourses) == .notSignedIn)
        #expect(engine.submit(.setCourseEnabled(id: 1, enabled: true)) == .notSignedIn)
        let bare = BeepbarEngine(config: EngineConfig(), platform: FakePlatform(token: "A").platform)
        #expect(bare.submit(.refreshCourses) == .unsupported)
        #expect(bare.submit(.setRoot("C:\\x")) == .unsupported)
    }

    // MARK: events

    /// One publish per command; `.courses` only when the read model changed.
    @Test func coursesEventsFollowActualChanges() async throws {
        // Not owned yet: no confirmed sign-in, so the launch opens no folder for reading and publishes nothing.
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]), hold: true)
        // No host asks for the saved list here: only the commands below publish.
        let engine = BeepbarEngine(config: EngineConfig(), platform: install.platform())
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await engine.settleLaunch()
        _ = engine.submit(.refreshCourses)
        await recorder.waitForGeneration(1)
        for await _ in install.api.started { break }
        // A second refresh while one runs changes nothing.
        _ = engine.submit(.refreshCourses)
        await recorder.waitForGeneration(2)
        install.api.release("A")
        await until(engine, recorder) { $0.courses.freshness == .current }
        // The answer also says which account the token is: announced with the list, in one publish.
        // `.account` is the last event of that publish and shares its generation with `.courses`: wait for it by name.
        await recorder.wait(for: .account, generation: engine.snapshot().generation)
        #expect(recorder.recorded.map(\.event) == [.courses, .status, .courses, .account])
        #expect(recorder.recorded.map(\.generation) == [1, 2, 3, 3])
    }

    // MARK: epochs and stale results

    func loginCallback(_ token: String) -> URL {
        URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
    }

    /// Was `aRefreshThatAnswersAfterANewSignInIsDropped`.
    @Test func aRefreshThatAnswersAfterANewSignInIsDropped() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", userID: 11, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]), hold: true)
        install.api.answer("B", userID: 22, .success([remoteCourse(3, "Chimica")]))
        install.fakes.validator.answer("B", .success(FakeAccountValidator.info(userID: 22)))
        let seen = PublishedCourses()
        let (engine, recorder) = await launch(install, tap: { _, _, snapshot in seen.add(snapshot.courses.courses.map(\.id)) })
        _ = engine.submit(.refreshCourses)
        for await token in install.api.started where token == "A" { break }
        _ = engine.submit(.completeLogin(callbackURL: loginCallback("B"), cookies: []))
        await until(engine, recorder) { $0.account.accountEpoch == 1 && !$0.account.isAuthenticating }
        install.api.release("A")
        await staleMessage(install, "stale course refresh discarded")
        #expect(engine.snapshot().courses.courses.isEmpty && !engine.snapshot().courses.isLoading, "account A's late list reached the engine")
        await refreshed(engine, recorder)
        #expect(install.api.fetchedUserID("B") == 22, "the previous account's Moodle id came back")
        #expect(seen.all.allSatisfy { !$0.contains(1) && !$0.contains(2) }, "account A's late list reached the engine: \(seen.all)")
        #expect(engine.snapshot().courses.courses.map(\.id) == [3])
        #expect(engine.snapshot().courses.loadError == nil)
        let saved = try CourseListSnapshotCodec.decode(Data(contentsOf: install.file), expecting: install.identity("B"), now: install.fakes.clock.now())
        #expect(saved.summaries.map(\.id) == [3])
    }

    /// Was `aLateFailureOfThePreviousTokenDoesNotExpireTheNewSignIn`.
    @Test func aLateFailureOfThePreviousTokenDoesNotExpireTheNewSignIn() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .failure(WeBeepAPIError.invalidToken), hold: true)
        install.fakes.validator.answer("B", .success(FakeAccountValidator.info(userID: 22)))
        let (engine, recorder) = await launch(install)
        _ = engine.submit(.refreshCourses)
        for await token in install.api.started where token == "A" { break }
        _ = engine.submit(.completeLogin(callbackURL: loginCallback("B"), cookies: []))
        await until(engine, recorder) { $0.account.accountEpoch == 1 && !$0.account.isAuthenticating }
        install.api.release("A")
        await staleMessage(install, "stale course refresh discarded")
        #expect(engine.snapshot().account.state == .connected, "the previous token's rejection expired the new sign-in")
        #expect(engine.snapshot().courses.loadError == nil)
    }

    /// Was `aSignOutDuringTheFolderReadDropsTheRefresh`: the second check in a refresh.
    @Test func aSignOutDuringTheFolderReadDropsTheRefresh() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        install.scopes.holdScopeReads()
        let seen = PublishedCourses()
        let (engine, recorder) = await launch(install, tap: { _, _, snapshot in seen.add(snapshot.courses.courses.map(\.id)) })
        // The launch restore found no file, so the first scope read is the refresh's.
        _ = engine.submit(.refreshCourses)
        for await message in install.scopes.started where message == "scopes" { break }
        _ = engine.submit(.signOut)
        await until(engine, recorder) { $0.account.state == .notConnected }
        install.scopes.releaseScopeReads()
        await staleMessage(install, "stale course refresh discarded")
        await engine.settleCourseListIO()
        let nothingPublished = seen.all.allSatisfy { $0.isEmpty }
        #expect(nothingPublished, "a refresh that began for the previous account was published: \(seen.all)")
        #expect(engine.snapshot().courses.courses.isEmpty)
        #expect(engine.snapshot().courses.freshness == .unknown)
        #expect(!FileManager.default.fileExists(atPath: install.file.path))
    }

    /// New: a refresh that answers after the root changed is dropped (root epoch).
    @Test func aRefreshThatAnswersAfterTheRootChangedIsDropped() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]), hold: true)
        let (engine, recorder) = await launch(install, withAccess: true)
        _ = engine.submit(.refreshCourses)
        for await _ in install.api.started { break }
        let first = try #require(install.api.gate("A"))
        // The new folder gets the list asked for again (#464): it is held apart from the old answer.
        install.api.answer("A", .success([remoteCourse(2, "Fisica")]), hold: true)
        let newRoot = FileManager.default.temporaryDirectory.appendingPathComponent("EngineCoursesTests-new-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: newRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: newRoot) }
        #expect(engine.submit(.setRoot(newRoot.path)) == .ok)
        await until(engine, recorder) { $0.courses.rootEpoch == 1 }
        first.open()
        await staleMessage(install, "stale course refresh discarded")
        #expect(engine.snapshot().courses.courses.isEmpty)
        #expect(engine.snapshot().courses.freshness == .unknown)
        install.api.release("A")
        await until(engine, recorder) { !$0.courses.isLoading }
        #expect(engine.snapshot().courses.courses.map(\.id) == [2] && install.api.fetchCount == 2)
    }

    /// New: a refresh that answers after the site changed is dropped (site epoch). The site can only
    /// change with no account, so the test changes it through the actor.
    @Test func aRefreshThatAnswersAfterTheSiteChangedIsDropped() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]), hold: true)
        let (engine, _) = await launch(install)
        _ = engine.submit(.refreshCourses)
        for await _ in install.api.started { break }
        _ = await engine.updateSettings([.moodleSite("unipd-stem")])
        install.api.release("A")
        await staleMessage(install, "stale course refresh discarded")
        #expect(engine.snapshot().courses.freshness == .unknown)
    }

    /// New: a saved-list restore that finishes after the account changed is dropped.
    @Test func aRestoreThatFinishesAfterTheAccountChangedIsDropped() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        install.scopes.holdScopeReads()
        let engine = BeepbarEngine(config: EngineConfig(), platform: install.platform())
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        #expect(engine.submit(.loadSavedCourses) == .ok)
        for await message in install.scopes.started where message == "scopes" { break }
        _ = engine.submit(.signOut)
        await until(engine, recorder) { $0.account.state == .notConnected }
        install.scopes.releaseScopeReads()
        await engine.settleLaunch()
        #expect(engine.snapshot().courses.courses.isEmpty)
        #expect(engine.snapshot().courses.freshness == .unknown)
    }

    /// New: a second `.setRoot` supersedes a first one that is still resolving.
    @Test func aNewerRootSupersedesAnOlderOne() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let (engine, recorder) = await launch(install, withAccess: true)
        let rootA = FileManager.default.temporaryDirectory.appendingPathComponent("EngineCoursesTests-A-\(UUID().uuidString)", isDirectory: true)
        let rootB = FileManager.default.temporaryDirectory.appendingPathComponent("EngineCoursesTests-B-\(UUID().uuidString)", isDirectory: true)
        for url in [rootA, rootB] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }
        _ = engine.submit(.setRoot(rootA.path))
        _ = engine.submit(.setRoot(rootB.path))
        await until(engine, recorder) { $0.settings.rootPath == rootB.path }
        await engine.settleCourseListIO()
        #expect(engine.snapshot().settings.rootPath == rootB.path)
    }

    // MARK: 4.0.x fixture

    /// A course-list file as 4.0.x writes it (`CourseListSnapshotCodec.encode`: sorted keys, dates as
    /// seconds since 1970, an image address kept bare). No file from a real install is checked in, so
    /// this one is spelled out by hand in that layout; it must decode and be restored by the engine.
    @Test func aFileWrittenBy40xIsRestored() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let credential = CourseListSnapshot.credentialFingerprint(token: "A", siteID: "polimi")
        let savedAt = install.fakes.clock.now().timeIntervalSince1970 - 3_600.5  // real files carry fractions
        let image = "https:\\/\\/webeep.polimi.it\\/webservice\\/pluginfile.php\\/1\\/course\\/overviewfiles\\/a.png"
        let first = "{\"displayName\":\"054221 - FONDAMENTI DI CALCOLO (2025-26)\",\"endDate\":1780000000,\"id\":1,\"imageURL\":\"\(image)\",\"isVisible\":true,\"shortName\":\"FDC\",\"startDate\":1760000000}"
        let second = "{\"displayName\":\"Fisica\",\"id\":2,\"shortName\":\"FIS\"}"
        let identity = "{\"credential\":\"\(credential)\",\"rootID\":\"\(install.rootID.uuidString)\",\"siteID\":\"polimi\"}"
        let json = "{\"courses\":[\(first),\(second)],\"identity\":\(identity),\"savedAt\":\(savedAt),\"version\":1}"
        try FileManager.default.createDirectory(at: install.storeFolder, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: install.file)
        let (engine, _) = await launch(install)
        let courses = engine.snapshot().courses
        guard case .saved = courses.freshness else {
            Issue.record("the 4.0.x file was not restored: \(courses.freshness)")
            return
        }
        #expect(courses.courses.map(\.id).sorted() == [1, 2])
        let one = try #require(courses.courses.first { $0.id == 1 })
        #expect(one.displayName == "054221 - FONDAMENTI DI CALCOLO (2025-26)" && one.isVisible == true)
        #expect(one.imageURL?.host == "webeep.polimi.it")
        #expect(courses.courses.first { $0.id == 2 }?.isVisible == nil)
    }

    /// WeBeep's short name is the code and a cut name: both apps show «NAML», and the read models give it
    /// as `shortName` (the Windows app draws that field in the sidebar, Home, the tray and every badge).
    @Test func theReadModelsGiveTheAbbreviationAndNotMoodlesShortName() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let credential = CourseListSnapshot.credentialFingerprint(token: "A", siteID: "polimi")
        let savedAt = install.fakes.clock.now().timeIntervalSince1970 - 3_600
        let first = "{\"displayName\":\"055697 - NUMERICAL ANALYSIS FOR MACHINE LEARNING (ROSSI ADA) [2025-26]\",\"id\":1,\"shortName\":\"055697 - NUMERICAL ANALYSIS F... 865354\"}"
        let second = "{\"displayName\":\"[2025-26]\",\"id\":2,\"shortName\":\"X-2\"}"  // no word to shorten
        let identity = "{\"credential\":\"\(credential)\",\"rootID\":\"\(install.rootID.uuidString)\",\"siteID\":\"polimi\"}"
        let json = "{\"courses\":[\(first),\(second)],\"identity\":\(identity),\"savedAt\":\(savedAt),\"version\":1}"
        try FileManager.default.createDirectory(at: install.storeFolder, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: install.file)
        let (engine, _) = await launch(install)
        var snapshot = engine.snapshot()
        #expect(snapshot.courses.courses.first { $0.id == 1 }?.shortName == "055697 - NUMERICAL ANALYSIS F... 865354")
        for index in snapshot.courses.courses.indices { snapshot.courses.courses[index].isEnabled = true }
        for model in [ReadModelID.courses, .home, .tray] {
            let text = try #require(ReadModels.build(model, snapshot: snapshot)).compact()
            #expect(text.contains("\"shortName\":\"NAML\"") && text.contains("\"shortName\":\"X-2\""), "\(model)")
            #expect(!text.contains("865354"), "\(model)")
        }
        // The name without its code and its year, as the Mac's headings; whole where nothing would be left.
        let list = try #require(ReadModels.build(.courses, snapshot: snapshot)).compact()
        #expect(list.contains("\"title\":\"NUMERICAL ANALYSIS FOR MACHINE LEARNING (ROSSI ADA)\"") && list.contains("\"title\":\"[2025-26]\""))
    }

    // MARK: budget

    /// Restore from disk for 30 courses: file read, decode, the database's folders, the published list.
    /// Printed so the PR can report it; the assertion is the budget (20 ms). A measurement, so it runs
    /// only on request, on a quiet machine (AGENTS.md "Performance"): inside the parallel suite or on a
    /// shared CI runner the timing measures the load, not the restore. See docs/benchmarks.md.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BEEPBAR_COURSE_RESTORE_BENCHMARK"] == "1"))
    func restoringThirtyCoursesFromDiskTakesUnder20ms() async throws {
        let install = try await Install.make(seed: false)
        defer { install.remove() }
        let list = (1...30).map { remoteCourse(Int64($0), "0542\($0) - CORSO NUMERO \($0) (2025-26)") }
        for course in list {
            try await install.database.upsertScope(SyncScope(
                rootID: install.rootID, courseID: course.id, displayName: course.displayName, localFolder: "corso-numero-\(course.id)", enabled: course.id % 2 == 0))
        }
        try await install.save(list, token: "A")
        var runs: [Duration] = []
        for _ in 0..<5 {
            let clock = ContinuousClock()
            let start = clock.now
            let engine = BeepbarEngine(config: EngineConfig(), platform: install.platform())
            await engine.settleLaunch()
            _ = engine.submit(.loadSavedCourses)
            _ = engine.submit(.wait(until: .distantPast))
            let recorder = EventRecorder()
            engine.setObserver { recorder.record($0, $1) }
            await until(engine, recorder) { $0.waitsCompleted > 0 }
            await engine.settleLaunch()
            let elapsed = clock.now - start
            #expect(engine.snapshot().courses.courses.count == 30)
            runs.append(elapsed)
        }
        let best = runs.min() ?? .zero
        let median = runs.sorted()[runs.count / 2]
        print("COURSE-RESTORE-30 cold \(runs[0]) best \(best) median \(median) of \(runs.count) (engine init to published list)")
        // A launch is a cold restore: the first run is the real case, the best shows the steady cost.
        #expect(runs[0] < .milliseconds(20))
        #expect(best < .milliseconds(20))
    }
}
