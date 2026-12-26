import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Review round on #456: site change, root adoption, shutdown drain, ordering of scope writes, newest
/// root wins, the persisted-selection repair. Same fakes and helpers as `EngineCoursesTests`.
extension EngineCoursesTests {
    private func newRoot(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("EngineCoursesTests-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: site change (4.0.x `selectSite`)

    /// Was `changingSiteClearsPreparedStatementsAfterPendingScopeWrites` (the statement cache is the
    /// database layer's): a scope write pending at the change lands first, then every scope ends
    /// disabled, so the new site's course with the same id is not enabled.
    @Test func changingTheSiteTurnsTheFoldersCoursesOff() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        install.scopes.holdNextUpserts(1)
        _ = engine.submit(.setCourseEnabled(id: 2, enabled: true))
        for await message in install.scopes.started where message == "upsert:2" { break }
        _ = engine.submit(.signOut)
        await until(engine, recorder) { $0.account.state == .notConnected }

        let before = engine.snapshot().generation
        #expect(engine.submit(.updateSettings([.moodleSite("unipd-stem")])) == .ok)
        await until(engine, recorder) { $0.generation > before }
        #expect(engine.snapshot().settings.moodleSite == "unipd-stem")
        #expect(engine.snapshot().settings.enabledCourses.isEmpty, "the previous site's selection survived")
        #expect(install.fakes.settings.value(EngineSettings.Key.enabledCourses) == .strings([]))
        install.scopes.releaseUpsert()
        await engine.awaitScopeWrites()
        #expect(install.scopes.log.filter { $0.hasPrefix("upsert") } == ["upsert:2:true", "upsert-done:2"])
        let scopes = try await install.database.scopes(rootID: install.rootID)
        // The selection written before the change is turned off with the rest, not after it.
        #expect(scopes.count == 2 && !scopes.contains(where: \.enabled), "a selection outlived the change: \(scopes.map(\.enabled))")
        #expect(scopes.allSatisfy { !$0.localFolder.isEmpty })

        // Back to the default site by nil is a change too: the reset runs again, still on settings only.
        let back = engine.snapshot().generation
        #expect(engine.submit(.updateSettings([.moodleSite(nil)])) == .ok)
        await until(engine, recorder) { $0.generation > back }
        await engine.awaitScopeWrites()
        #expect(engine.snapshot().settings.moodleSite == nil)
    }

    /// `courses enable|disable` of the agent CLI (#603): asking for what is already so changes nothing and
    /// writes nothing, and a dry run only says what would change.
    @Test func anAgentEnablingOrDisablingTwiceChangesNothingTheSecondTime() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        let epoch = engine.snapshot().account.accountEpoch
        func select(_ enabled: Bool, apply: Bool = true) async -> String {
            let (status, changed) = await engine.agentSelectCourse(2, enabled: enabled, accountEpoch: epoch, apply: apply)
            return "\(status) \(changed)"
        }
        #expect(await select(true, apply: false) == "ok true")
        #expect(!engine.snapshot().settings.enabledCourses.contains(2))
        for enabled in [true, false] {
            #expect(await select(enabled) == "ok true")
            #expect(await select(enabled) == "ok false")
            #expect(engine.snapshot().settings.enabledCourses.contains(2) == enabled)
        }
        await engine.awaitScopeWrites()
        #expect(install.scopes.log.filter { $0.hasPrefix("upsert:2") } == ["upsert:2:true", "upsert:2:false"])
    }

    // MARK: command surface

    /// 4.0.x compares resolved sites: nil, an unknown id and "polimi" are one site, so naming it keeps
    /// the selection, the scopes and the list.
    @Test func namingTheDefaultSiteChangesNothing() async throws {
        let install = try await Install.make(token: nil)
        defer { install.remove() }
        let (engine, recorder) = await launch(install)
        #expect(engine.snapshot().settings.moodleSite == nil && engine.snapshot().settings.enabledCourses == [1])
        let before = engine.snapshot().generation
        #expect(engine.submit(.updateSettings([.moodleSite("polimi")])) == .ok)
        await until(engine, recorder) { $0.generation > before }
        #expect(engine.snapshot().settings.moodleSite == "polimi")
        #expect(engine.snapshot().settings.enabledCourses == [1], "the selection was wiped")
        await engine.awaitScopeWrites()
        let scopes = try await install.database.scopes(rootID: install.rootID)
        #expect(scopes.filter(\.enabled).map(\.courseID) == [1])
        // An unknown id is the default site too.
        let unknown = engine.snapshot().generation
        _ = engine.submit(.updateSettings([.moodleSite("nowhere")]))
        await until(engine, recorder) { $0.generation > unknown }
        #expect(engine.snapshot().settings.enabledCourses == [1])
        // A batch that ends on the same site is no change: only its last site counts.
        let batch = engine.snapshot().generation
        _ = engine.submit(.updateSettings([.moodleSite("unipd-stem"), .moodleSite("polimi")]))
        await until(engine, recorder) { $0.generation > batch }
        #expect(engine.snapshot().settings.enabledCourses == [1])
    }

    @Test func updateSettingsRefusesTheSettingsOfTheCourseAndRootCommands() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let (engine, _) = await launch(install)
        #expect(engine.submit(.updateSettings([.rootPath("/x")])) == .invalidArgument)
        #expect(engine.submit(.updateSettings([.rootID(UUID())])) == .invalidArgument)
        #expect(engine.submit(.updateSettings([.enabledCourses([5])])) == .invalidArgument)
        #expect(engine.submit(.updateSettings([.dataSaver(true), .enabledCourses([5])])) == .invalidArgument, "refused whole")
        #expect(engine.submit(.updateSettings([.dataSaver(true)])) == .ok)
    }

    // MARK: root adoption

    /// While a root's records are restored, course changes wait (`.busy`).
    @Test func courseChangesWaitWhileARootIsBeingAdopted() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await launch(install, withAccess: true)
        await refreshed(engine, recorder)
        let root = try newRoot("busy")
        defer { try? FileManager.default.removeItem(at: root) }
        install.scopes.holdScopeReads()
        // `started` is buffered: count the reads, so the refresh's own earlier read is not taken for this one.
        let reads = install.scopes.log.filter { $0 == "scopes" }.count
        #expect(engine.submit(.setRoot(root.path)) == .ok)
        for await message in install.scopes.started where message == "scopes" {
            if install.scopes.log.filter({ $0 == "scopes" }).count > reads { break }
        }
        var generation = engine.snapshot().generation
        #expect(engine.submit(.setCourseEnabled(id: 2, enabled: true)) == .ok)
        await until(engine, recorder) { $0.generation > generation }
        #expect(engine.snapshot().lastRejection == .busy)
        generation = engine.snapshot().generation
        #expect(engine.submit(.renameCourseFolder(id: 1, name: "Nuovo")) == .ok)
        await until(engine, recorder) { $0.generation > generation }
        #expect(engine.snapshot().lastRejection == .busy)
        #expect(engine.snapshot().settings.enabledCourses == [1])
        // The snapshots published while the records are restored already show the new root; the one
        // that ends the adoption is the next one.
        generation = engine.snapshot().generation
        install.scopes.releaseScopeReads()
        await until(engine, recorder) { $0.generation > generation && $0.courses.rootEpoch == 1 }
        generation = engine.snapshot().generation
        #expect(engine.submit(.setCourseEnabled(id: 2, enabled: true)) == .ok)
        await until(engine, recorder) { $0.generation > generation }
        #expect(engine.snapshot().lastRejection == nil, "course changes stayed blocked after the adoption")
    }

    /// The root was adopted but its records could not be read: the list is set aside and Moodle's is
    /// loaded again; the root is not reported as unusable.
    @Test func aRecordsFailureAfterAdoptingARootReloadsTheList() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        let (engine, recorder) = await launch(install, withAccess: true)
        await refreshed(engine, recorder)
        let root = try newRoot("fail")
        defer { try? FileManager.default.removeItem(at: root) }
        install.scopes.failScopeReads()
        let fetches = install.api.fetchCount
        _ = engine.submit(.setRoot(root.path))
        await until(engine, recorder) { $0.courses.rootEpoch == 1 && !$0.courses.isLoading && $0.courses.loadError != nil }
        let courses = engine.snapshot().courses
        #expect(engine.snapshot().settings.rootPath == root.path, "the root was adopted")
        // The folder takes no write until its names can be read, and says so.
        #expect(courses.rootError == RootOwnershipMessages.unavailable(.databaseUnavailable))
        #expect(engine.snapshot().root.state == .unavailable(.databaseUnavailable))
        #expect(courses.freshness == .unknown && courses.courses.isEmpty && !courses.recoveryBlocked)
        #expect(install.api.fetchCount == fetches + 1, "no new refresh was started")
    }

    /// An unfinished folder rename blocks course changes (#459) and keeps the list.
    @Test func anUnfinishedRenameAfterAdoptingARootBlocksCourseChanges() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        let (engine, recorder) = await launch(install, withAccess: true)
        await refreshed(engine, recorder)
        let root = try newRoot("pending")
        defer { try? FileManager.default.removeItem(at: root) }
        install.scopes.failScopeReads(with: PendingCourseFolderRenameError())
        _ = engine.submit(.setRoot(root.path))
        await until(engine, recorder) { $0.courses.rootEpoch == 1 && $0.courses.recoveryBlocked }
        let courses = engine.snapshot().courses
        #expect(courses.rootError == nil && courses.freshness == .current && courses.courses.map(\.id) == [1])
        let generation = engine.snapshot().generation
        _ = engine.submit(.setCourseEnabled(id: 1, enabled: false))
        await until(engine, recorder) { $0.generation > generation }
        #expect(engine.snapshot().lastRejection == .state)
    }

    /// A root that cannot be used is reported, and a sign-out clears the report with the account's data.
    @Test func anUnusableRootIsReportedAndForgottenWithTheAccount() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let (engine, recorder) = await launch(install, withAccess: true)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("EngineCoursesTests-missing-\(UUID().uuidString)")
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        await refreshed(engine, recorder)
        _ = engine.submit(.setRoot(missing.path))
        await until(engine, recorder) { $0.courses.rootError != nil }
        #expect(engine.snapshot().settings.rootPath == install.root.path)
        _ = engine.submit(.signOut)
        await until(engine, recorder) { $0.account.state == .notConnected }
        #expect(engine.snapshot().courses.rootError == nil)
    }

    /// A folder the platform refuses says why, and the one in use stays.
    @Test(arguments: RootRefusal.allCases)
    func aRefusedFolderSaysWhy(_ refusal: RootRefusal) async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let picked = install.root.path + "-refused"
        install.access.refuse(picked, as: refusal)
        let (engine, recorder) = await launch(install, withAccess: true)
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        await refreshed(engine, recorder)
        _ = engine.submit(.setRoot(picked))
        await until(engine, recorder) { $0.courses.rootError == refusal.message }
        #expect(engine.snapshot().settings.rootPath == install.root.path)
    }

    /// A newer `.setRoot` wins over an older one still resolving: the older never reaches the settings.
    /// Removing the `rootSerial` check in `finishSetRoot` makes this fail (rootEpoch 2, A in settings).
    @Test func theNewestRootWinsOverAnOlderOneStillResolving() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let rootA = try newRoot("A")
        let rootB = try newRoot("B")
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }
        install.access.hold(rootA.path)
        let seen = PublishedRoots()
        let (engine, recorder) = await launch(install, withAccess: true, tap: { _, _, snapshot in seen.add(snapshot.settings.rootPath) })
        let before = engine.snapshot().generation
        _ = engine.submit(.setRoot(rootA.path))
        _ = engine.submit(.setRoot(rootB.path))
        await until(engine, recorder) { $0.generation >= before + 2 }
        install.access.release(rootA.path)
        await until(engine, recorder) { $0.settings.rootPath == rootB.path }
        #expect(engine.snapshot().courses.rootEpoch == 1)
        #expect(!seen.all.contains(rootA.path), "the older root reached the settings")
        #expect(install.access.pickedPaths == [rootA.path, rootB.path])
    }

    /// 4.0.x finds a root registered under the path it was picked with, before paths were resolved.
    @Test func aRootRegisteredUnderThePickedPathIsFoundAndMoved() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let resolved = try newRoot("resolved")
        defer { try? FileManager.default.removeItem(at: resolved) }
        install.access.map(install.root.path, to: AccessibleRoot(path: resolved.path, legacyPath: install.root.path))
        let (engine, recorder) = await launch(install, withAccess: true)
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        await refreshed(engine, recorder)
        _ = engine.submit(.setRoot(install.root.path))
        await until(engine, recorder) { $0.settings.rootPath == resolved.path }
        #expect(engine.snapshot().settings.rootID == install.rootID, "a second root was created for the same folder")
        #expect(try await install.database.rootID(canonicalPath: resolved.path) == install.rootID)
    }

    // MARK: ordering of scope writes

    /// Was `refreshWaitsForPendingCourseSelectionWrite`. The refresh reaches `restoreScopes` while the
    /// tick's write is held; it must wait for it, else the stale scope overrides the tick. Removing the
    /// `await scopeWriteTask` in `restoreScopes` makes this fail.
    @Test func aRefreshWaitsForAPendingCourseSelectionWrite() async throws {
        let install = try await Install.make(seed: false)
        defer { install.remove() }
        try await install.database.upsertScope(SyncScope(rootID: install.rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: false))
        install.api.answer("A", .success([remoteCourse(1, "Course")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        #expect(engine.snapshot().settings.enabledCourses.isEmpty)

        install.scopes.holdNextUpserts(1)
        _ = engine.submit(.setCourseEnabled(id: 1, enabled: true))
        for await message in install.scopes.started where message == "upsert:1" { break }
        let (reached, reachedContinuation) = AsyncStream.makeStream(of: Void.self)
        await engine.setBeforeScopeRestore { reachedContinuation.yield() }
        let generation = engine.snapshot().generation
        _ = engine.submit(.refreshCourses)
        for await _ in reached { break }
        // The actor is free again once the refresh is parked (on the write, or on the scope read).
        await engine.settleCourseListIO()
        install.scopes.releaseUpsert()
        await until(engine, recorder) { $0.generation > generation + 1 && !$0.courses.isLoading }
        #expect(engine.snapshot().settings.enabledCourses == [1], "the stale scope overrode the tick")
        #expect(try await install.database.scope(rootID: install.rootID, courseID: 1)?.enabled == true)
    }

    /// The rename waits for the scope write of the course ticked just before.
    @Test func aRenameWaitsForAPendingCourseSelectionWrite() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        install.scopes.holdNextUpserts(1)
        _ = engine.submit(.setCourseEnabled(id: 2, enabled: true))
        for await message in install.scopes.started where message == "upsert:2" { break }
        #expect(engine.submit(.renameCourseFolder(id: 2, name: "Fisica 2")) == .ok)
        await engine.settleCourseListIO()
        install.scopes.releaseUpsert()
        await until(engine, recorder) { $0.courses.courses.first { $0.id == 2 }?.folder == "Fisica 2" && $0.courses.renamingCourseID == nil }
        #expect(install.scopes.log.filter { $0.hasPrefix("upsert") || $0 == "rename" } == ["upsert:2:true", "upsert-done:2", "rename"])
    }

    // MARK: shutdown

    /// A toggle's scope write lands before `.shutdownReady`.
    @Test func aScopeWriteLandsBeforeShutdownReady() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        install.scopes.holdNextUpserts(1)
        _ = engine.submit(.setCourseEnabled(id: 2, enabled: true))
        for await message in install.scopes.started where message == "upsert:2" { break }
        engine.requestShutdown()
        #expect(!engine.snapshot().isShutDown)
        install.scopes.releaseUpsert()
        await until(engine, recorder) { $0.isShutDown }
        // The snapshot says shut down before the event is delivered.
        await recorder.wait(for: .shutdownReady, generation: 1)
        #expect(recorder.recorded.last?.event == .shutdownReady)
        #expect(install.scopes.log.contains("upsert-done:2"), "shutdown was announced before the write finished")
        #expect(try await install.database.scope(rootID: install.rootID, courseID: 2)?.enabled == true)
    }

    // MARK: refresh details

    /// A cancelled fetch ends the loading state and publishes.
    @Test func aCancelledRefreshEndsTheLoadingState() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .failure(CancellationError()))
        let (engine, recorder) = await launch(install)
        let before = engine.snapshot().generation
        _ = engine.submit(.refreshCourses)
        await until(engine, recorder) { $0.generation > before + 1 && !$0.courses.isLoading }
        #expect(engine.snapshot().courses.loadError == nil)
    }

    /// Was `restoreRepairsPersistedSelectionOnce`: a missing or noncanonical persisted selection is
    /// repaired once, even when the in-memory set is unchanged; later restores leave it alone.
    @Test(arguments: [nil, ["1", "1"], ["99"]] as [[String]?])
    func restoreRepairsPersistedSelectionOnce(_ saved: [String]?) async throws {
        let install = try await Install.make(seed: false)
        defer { install.remove() }
        try await install.database.upsertScope(SyncScope(rootID: install.rootID, courseID: 1, displayName: "A", localFolder: "A", enabled: true))
        try await install.database.upsertScope(SyncScope(rootID: install.rootID, courseID: 2, displayName: "B", localFolder: "B", enabled: false))
        install.api.answer("A", .success([remoteCourse(1, "A"), remoteCourse(2, "B")]))
        install.fakes.settings.set(saved.map(SettingValue.strings), for: EngineSettings.Key.enabledCourses)
        let baseline = install.fakes.settings.writes.filter { $0 == EngineSettings.Key.enabledCourses }.count
        let (engine, recorder) = await launch(install)
        await refreshed(engine, recorder)
        await refreshAgain(engine, recorder)
        #expect(install.fakes.settings.value(EngineSettings.Key.enabledCourses) == .strings(["1"]))
        #expect(install.fakes.settings.writes.filter { $0 == EngineSettings.Key.enabledCourses }.count - baseline == 1)
    }
}

/// The root path of every publish, in order.
final class PublishedRoots: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    func add(_ path: String?) { if let path { lock.withLock { paths.append(path) } } }
    var all: [String] { lock.withLock { paths } }
}
