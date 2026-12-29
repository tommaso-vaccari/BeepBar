@testable import BeepbarCore
import Foundation
import Testing
@testable import BeepbarEngine

/// What a launch does with the folder, the saved list and the database (#464).
@Suite(.timeLimit(.minutes(1))) struct EngineLaunchTests {
    typealias Install = EngineCoursesTests.Install
    private let helpers = EngineCoursesTests()

    /// A launch that stopped in the middle of renaming "Analisi I" to "Analisi II". `conflicting`
    /// replaces the old folder afterwards, so recovery cannot tell what happened and stays unresolved.
    private func interruptRename(_ install: Install, conflicting: Bool = false) async throws {
        let store = try FileStore(root: install.root)
        let identity = try await store.ensureTopLevelDirectory("Analisi I").identity
        try await install.database.upsertScope(SyncScope(
            rootID: install.rootID, courseID: 1, displayName: "Analisi", localFolder: "Analisi I", enabled: true,
            managedDirectory: identity))
        try await install.database.beginScopeMove(PendingScopeMove(
            id: UUID(), rootID: install.rootID, courseID: 1, oldFolder: "Analisi I", newFolder: "Analisi II"))
        if conflicting {
            try FileManager.default.removeItem(at: install.root.appendingPathComponent("Analisi I"))
            try FileManager.default.createDirectory(at: install.root.appendingPathComponent("Analisi I"), withIntermediateDirectories: false)
        } else {
            try await store.renameTopLevelDirectory(from: "Analisi I", to: "Analisi II", expectedIdentity: identity)
        }
    }

    private func pendingMoves(_ install: Install) async throws -> Int {
        try await install.database.pendingScopeMoves(rootID: install.rootID).count
    }

    private func answer(_ install: Install) {
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
    }

    private func start(_ install: Install, runner: FakeSyncRunner = FakeSyncRunner()) async -> (BeepbarEngine, EventRecorder) {
        var platform = install.platform(withAccess: true)
        platform.syncRunner = { _ in runner }
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await engine.settleLaunch()
        return (engine, recorder)
    }

    private func refreshed(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        await helpers.refreshed(engine, recorder)
        await engine.courseRuntime.rootTask?.value
    }

    private func recoveryStarted(_ install: Install) async {
        for await call in install.scopes.started where call == "recover" { break }
    }

    private func scopeReads(_ install: Install) -> Int { install.scopes.log.filter { $0 == "scopes" }.count }

    /// Returns once a scope read beyond the first `reads` has started. A test that holds the next read
    /// must stop here when none does, or it would hold some other read and hang.
    private func scopeReadStarted(_ install: Install, after reads: Int) async throws {
        for await call in install.scopes.started where call == "scopes" {
            if scopeReads(install) > reads { break }
        }
        try #require(scopeReads(install) > reads)
    }

    /// Returns once every command submitted before it has run.
    private func barrier(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        let waits = engine.snapshot().waitsCompleted
        #expect(engine.submit(.wait(until: .distantPast)) == .ok)
        await helpers.until(engine, recorder) { $0.waitsCompleted > waits }
    }

    /// Lets the work already queued on the actor run.
    private func hop(_ engine: BeepbarEngine) async {
        for _ in 0..<100 {
            await engine.awaitScopeWrites()
            await Task.yield()
        }
    }

    /// Submits and returns when the run it starts has ended.
    private func run(_ command: EngineCommand, _ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        let ends = engine.snapshot().sync.recentRuns.count
        #expect(engine.submit(command) == .ok)
        await barrier(engine, recorder)
        await helpers.until(engine, recorder) { $0.sync.recentRuns.count > ends && !$0.sync.isActive }
    }

    private func folder(_ install: Install, course: Int64 = 1) async throws -> String? {
        try await install.database.scope(rootID: install.rootID, courseID: course)?.localFolder
    }

    private func targets(_ runner: FakeSyncRunner) -> [String] { runner.requests.last?.targets.map(\.localFolder) ?? [] }

    /// Another sync folder of the same account, outside the database's folder so it can go away.
    private func separateFolder(_ install: Install, configured: Bool = true) async throws -> (url: URL, id: UUID) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("EngineLaunch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let id = UUID()
        try await install.database.registerRoot(id: id, canonicalPath: url.path)
        let owner = try #require(SyncRootOwner(siteID: MoodleSite.site(id: nil).id, userID: 1))
        _ = try await install.database.bindRoot(id: id, owner: owner)
        try await install.database.upsertScope(SyncScope(rootID: id, courseID: 1, displayName: "Analisi", localFolder: "Analisi I", enabled: true))
        if configured {
            install.fakes.settings.set(.string(url.path), for: EngineSettings.Key.rootPath)
            install.fakes.settings.set(.string(id.uuidString), for: EngineSettings.Key.rootID)
        }
        return (url, id)
    }

    // MARK: A folder granted late keeps its saved names

    /// A refresh that could not recover the folder lists default names; whatever grants it later
    /// must put the saved ones back before anything is written or synced.
    @Test func aRunThatGrantsTheFolderLateUsesTheSavedNames() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        answer(install)
        let runner = FakeSyncRunner()
        let (engine, recorder) = await start(install, runner: runner)
        install.scopes.failRecovery(true)
        await refreshed(engine, recorder)
        install.scopes.failRecovery(false)
        await run(.startSync(.all), engine, recorder)
        #expect(targets(runner) == ["Analisi I"])
        #expect(try await folder(install) == "Analisi I")
        #expect(engine.snapshot().courses.courses.first { $0.id == 1 }?.folder == "Analisi I")
    }

    @Test func aFolderThatWasAwayAtTheRefreshKeepsItsNames() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let other = try await separateFolder(install)
        let away = other.url.appendingPathExtension("away")
        defer {
            try? FileManager.default.removeItem(at: other.url)
            try? FileManager.default.removeItem(at: away)
        }
        try FileManager.default.moveItem(at: other.url, to: away)
        answer(install)
        let runner = FakeSyncRunner()
        let (engine, recorder) = await start(install, runner: runner)
        await refreshed(engine, recorder)
        #expect(engine.snapshot().root.state == .unavailable(.folderNotReachable))
        try FileManager.default.moveItem(at: away, to: other.url)
        await run(.startSync(.all), engine, recorder)
        #expect(targets(runner) == ["Analisi I"])
        #expect(try await install.database.scope(rootID: other.id, courseID: 1)?.localFolder == "Analisi I")
    }

    @Test func pickingTheSameFolderAgainKeepsItsNames() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        answer(install)
        let runner = FakeSyncRunner()
        let (engine, recorder) = await start(install, runner: runner)
        install.scopes.failRecovery(true)
        await refreshed(engine, recorder)
        install.scopes.failRecovery(false)
        #expect(engine.submit(.setRoot(install.root.path)) == .ok)
        await barrier(engine, recorder)
        await engine.courseRuntime.rootTask?.value
        #expect(engine.snapshot().root.state == .authorized)
        #expect(engine.snapshot().courses.courses.first { $0.id == 1 }?.folder == "Analisi I")
        #expect(engine.submit(.setCourseEnabled(id: 1, enabled: false)) == .ok)
        await barrier(engine, recorder)
        await engine.awaitScopeWrites()
        #expect(try await folder(install) == "Analisi I")
        #expect(engine.submit(.setCourseEnabled(id: 1, enabled: true)) == .ok)
        await run(.startSync(.all), engine, recorder)
        #expect(targets(runner) == ["Analisi I"])
    }

    @Test func aRenameRepairedByALateGrantIsWhatTheRunUses() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install)
        answer(install)
        let runner = FakeSyncRunner()
        let (engine, recorder) = await start(install, runner: runner)
        install.scopes.failRecovery(true)
        await refreshed(engine, recorder)
        install.scopes.failRecovery(false)
        await run(.startSync(.all), engine, recorder)
        #expect(targets(runner) == ["Analisi II"])
        #expect(try await folder(install) == "Analisi II")
    }

    @Test func aScheduledRunThatGrantsTheFolderLateUsesTheSavedNames() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.fakes.settings.set(.bool(true), for: EngineSettings.Key.autoSync)
        answer(install)
        let runner = FakeSyncRunner()
        let (engine, recorder) = await start(install, runner: runner)
        install.scopes.failRecovery(true)
        await refreshed(engine, recorder)
        install.scopes.failRecovery(false)
        await run(.hostTick, engine, recorder)
        #expect(targets(runner) == ["Analisi I"])
        #expect(try await folder(install) == "Analisi I")
    }

    @Test func aFolderWhoseNamesCannotBeReadTakesNoRunAndNoWrite() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        answer(install)
        let runner = FakeSyncRunner()
        let (engine, recorder) = await start(install, runner: runner)
        install.scopes.failScopeReads(with: GatedCourseScopes.Injected())
        #expect(engine.submit(.refreshCourses) == .ok)
        await helpers.until(engine, recorder) { !$0.courses.isLoading && $0.courses.loadError != nil }
        #expect(engine.snapshot().courses.courses.isEmpty, "no list with invented folder names")
        #expect(engine.snapshot().root.state == .unavailable(.databaseUnavailable))
        await run(.startSync(.all), engine, recorder)
        #expect(runner.requests.isEmpty)
        #expect(engine.snapshot().sync.recentRuns.last?.outcome == .localFailure)
        #expect(!install.scopes.log.contains { $0 == "rename" || $0.hasPrefix("upsert") })
    }

    // MARK: A folder that cannot be opened

    @Test func aRunOnAFolderThatCannotBeRecoveredFailsInTheOpenAndRetryRepairsIt() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install)
        answer(install)
        let runner = FakeSyncRunner()
        let (engine, recorder) = await start(install, runner: runner)
        install.scopes.failRecovery(true)
        await refreshed(engine, recorder)
        await run(.startSync(.all), engine, recorder)
        #expect(runner.requests.isEmpty)
        #expect(engine.snapshot().sync.recentRuns.last?.outcome == .localFailure)
        guard case .failed(.local(let message)) = engine.snapshot().sync.phase else {
            Issue.record("not a visible failure: \(engine.snapshot().sync.phase)")
            return
        }
        #expect(message == engine.snapshot().root.message)
        #expect(!message.text(for: .english).contains("choose"))

        install.scopes.failRecovery(false)
        #expect(engine.submit(.retryRecovery) == .ok)
        await barrier(engine, recorder)
        await engine.choiceRuntime.task?.value
        await engine.choiceRuntime.reload?.value
        #expect(engine.snapshot().root.state == .authorized)
        #expect(engine.snapshot().courses.rootError == nil)
        #expect(!engine.snapshot().choices.isRecovering)
        #expect(engine.snapshot().sync.phase == .readyUnchecked)
        #expect(try await folder(install) == "Analisi II")
    }

    @Test func aRetryThatFailsAgainStaysUnavailable() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        answer(install)
        let (engine, recorder) = await start(install)
        install.scopes.failRecovery(true)
        await refreshed(engine, recorder)
        #expect(engine.submit(.retryRecovery) == .ok)
        await barrier(engine, recorder)
        await engine.choiceRuntime.task?.value
        await engine.choiceRuntime.reload?.value
        #expect(engine.snapshot().root.state == .unavailable(.recoveryFailed))
        #expect(!engine.snapshot().choices.isRecovering)
        #expect(install.scopes.log.filter { $0 == "recover" }.count == 2)
    }

    @Test func aScheduledRunOnAFolderThatCannotBeOpenedRecordsAFailureAndWaitsAnInterval() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.fakes.settings.set(.bool(true), for: EngineSettings.Key.autoSync)
        answer(install)
        let runner = FakeSyncRunner()
        let (engine, recorder) = await start(install, runner: runner)
        install.scopes.failRecovery(true)
        await refreshed(engine, recorder)
        await run(.hostTick, engine, recorder)
        #expect(runner.requests.isEmpty)
        #expect(engine.snapshot().sync.recentRuns.last?.outcome == .localFailure)
        #expect(engine.snapshot().sync.schedule.isWanted)
        #expect(!engine.snapshot().sync.schedule.retryPending)
        #expect(engine.snapshot().sync.nextAutomaticRun != nil)
        #expect(engine.snapshot().sync.recentRuns.count == 1)
    }

    enum NewerVerdict: CaseIterable, Sendable { case needsConfirmation, differentOwner }

    @Test(arguments: NewerVerdict.allCases) func aNewerVerdictDropsTheOldUnavailableMessage(verdict: NewerVerdict) async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        answer(install)
        switch verdict {
        case .needsConfirmation:
            install.fakes.settings.set(.data(Data("junk".utf8)), for: EngineSettings.Key.legacyRootRecord)
        case .differentOwner:
            let other = try #require(SyncRootOwner(siteID: MoodleSite.site(id: nil).id, userID: 2))
            _ = try await install.database.bindRoot(id: install.rootID, owner: other)
        }
        let (engine, recorder) = await start(install)
        install.scopes.failOwnershipReads(true)
        await refreshed(engine, recorder)
        #expect(engine.snapshot().root.state == .unavailable(.databaseUnavailable))
        #expect(engine.snapshot().courses.rootError != nil)
        install.scopes.failOwnershipReads(false)
        await helpers.refreshAgain(engine, recorder)
        await engine.courseRuntime.rootTask?.value
        await barrier(engine, recorder)
        #expect(!engine.snapshot().root.state.isUnavailable)
        if let error = engine.snapshot().courses.rootError { #expect(!RootOwnershipMessages.isUnavailable(error)) }
    }

    @Test func syncNowAfterNamesThatCannotBeReadSaysSo() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        answer(install)
        let runner = FakeSyncRunner()
        let (engine, recorder) = await start(install, runner: runner)
        install.scopes.failScopeReads(with: GatedCourseScopes.Injected())
        #expect(engine.submit(.refreshCourses) == .ok)
        await helpers.until(engine, recorder) { !$0.courses.isLoading && $0.courses.loadError != nil }
        await run(.startSync(.all), engine, recorder)
        #expect(runner.requests.isEmpty)
        #expect(engine.snapshot().sync.phase == .failed(.local(RootOwnershipMessages.unavailable(.databaseUnavailable))))
    }

    @Test func aGrantBeforeAnyListLoadsTheSavedNames() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        answer(install)
        let (engine, recorder) = await start(install)
        let first = PlainGate(), second = PlainGate()
        install.scopes.holdNextScopeRead(first)
        var reads = scopeReads(install)
        #expect(engine.submit(.refreshCourses) == .ok)
        try await scopeReadStarted(install, after: reads)
        reads = scopeReads(install)
        install.scopes.holdNextScopeRead(second)
        first.open()
        try await scopeReadStarted(install, after: reads)
        let folders = await engine.courseRuntime.folders
        #expect(folders[1] == "Analisi I")
        second.open()
        await helpers.until(engine, recorder) { !$0.courses.isLoading && $0.courses.freshness == .current }
    }

    /// What the prompt's «Riprova» sends, for a folder that was away.
    @Test func retryOpensAFolderThatIsBack() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let other = try await separateFolder(install)
        let away = other.url.appendingPathExtension("away")
        defer {
            try? FileManager.default.removeItem(at: other.url)
            try? FileManager.default.removeItem(at: away)
        }
        try FileManager.default.moveItem(at: other.url, to: away)
        answer(install)
        let (engine, recorder) = await start(install)
        await refreshed(engine, recorder)
        #expect(RootPrompt(engine.snapshot())?.actions.first == .retry(.folderNotReachable))
        #expect(engine.submit(.retryRecovery) == .ok)
        await barrier(engine, recorder)
        await engine.choiceRuntime.task?.value
        await engine.choiceRuntime.reload?.value
        #expect(engine.snapshot().root.state == .unavailable(.folderNotReachable))

        try FileManager.default.moveItem(at: away, to: other.url)
        #expect(engine.submit(.retryRecovery) == .ok)
        await barrier(engine, recorder)
        await engine.choiceRuntime.task?.value
        await engine.choiceRuntime.reload?.value
        #expect(engine.snapshot().root.state == .authorized)
        #expect(engine.snapshot().courses.rootError == nil)
        #expect(engine.snapshot().courses.courses.first { $0.id == 1 }?.folder == "Analisi I")
    }

    /// What the prompt's «Riprova» sends, for a database that did not open.
    @Test func retryOpensTheDatabaseAgain() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        answer(install)
        let opener = Opener(install.root.appendingPathComponent("state.sqlite"), failures: 1)
        var platform = install.platform(withAccess: true)
        platform.courseScopes = EngineRootServices(database: LazySyncDatabase(open: { try opener.open() })).scopes
        platform.syncRunner = { _ in FakeSyncRunner() }
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await refreshed(engine, recorder)
        #expect(RootPrompt(engine.snapshot())?.actions == [.retry(.databaseUnavailable)])
        #expect(engine.submit(.retryRecovery) == .ok)
        await barrier(engine, recorder)
        await engine.choiceRuntime.task?.value
        await engine.choiceRuntime.reload?.value
        #expect(engine.snapshot().root.state == .authorized)
        #expect(engine.snapshot().courses.rootError == nil)
        #expect(opener.opens == 2)
    }

    // MARK: Unfinished work on a granted folder

    @Test func aFolderGrantedBlockedByARunOffersToAbandonItsModuleMoves() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install, conflicting: true)
        answer(install)
        let runner = FakeSyncRunner()
        runner.setPendingModuleMoves(true)
        let (engine, recorder) = await start(install, runner: runner)
        install.scopes.failRecovery(true)
        await refreshed(engine, recorder)
        install.scopes.failRecovery(false)
        await run(.startSync(.all), engine, recorder)
        #expect(engine.snapshot().courses.recoveryBlocked)
        await hop(engine)
        #expect(engine.snapshot().choices.hasPendingModuleMoves)
        #expect(engine.submit(.abandonPendingMoves) == .ok)
    }

    @Test func confirmingTheConfiguredFolderWithUnfinishedWorkOpensItBlocked() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        install.fakes.settings.set(.data(Data("junk".utf8)), for: EngineSettings.Key.legacyRootRecord)
        try await interruptRename(install, conflicting: true)
        answer(install)
        let (engine, recorder) = await start(install)
        await refreshed(engine, recorder)
        let question = try #require(engine.snapshot().root.confirmation)
        #expect(engine.submit(.confirmRootOwnership(question)) == .ok)
        await barrier(engine, recorder)
        await engine.courseRuntime.rootTask?.value
        #expect(engine.snapshot().root.state == .authorized)
        #expect(engine.snapshot().root.confirmation == nil)
        #expect(engine.snapshot().courses.recoveryBlocked)
        #expect(engine.submit(.retryRecovery) == .ok)
    }

    @Test func anotherFolderWithUnfinishedWorkIsRefusedWithItsReason() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let other = try await separateFolder(install, configured: false)
        defer { try? FileManager.default.removeItem(at: other.url) }
        try await install.database.beginScopeMove(PendingScopeMove(
            id: UUID(), rootID: other.id, courseID: 1, oldFolder: "Analisi I", newFolder: "Analisi II"))
        for name in ["Analisi I", "Analisi II"] {
            try FileManager.default.createDirectory(at: other.url.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        answer(install)
        let (engine, recorder) = await start(install)
        await refreshed(engine, recorder)
        #expect(engine.submit(.setRoot(other.url.path)) == .ok)
        await barrier(engine, recorder)
        await engine.courseRuntime.rootTask?.value
        #expect(engine.snapshot().settings.rootPath == install.root.path)
        #expect(engine.snapshot().root.state == .authorized)
        #expect(!engine.snapshot().courses.recoveryBlocked)
        #expect(engine.snapshot().courses.rootError == RootOwnershipMessages.unfinishedFolder)
    }

    /// The recovered folder is not recovered again when it was adopted in this launch.
    @Test func anAdoptedFolderIsNotRecoveredAgainAfterANewSignIn() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let other = try await separateFolder(install, configured: false)
        defer { try? FileManager.default.removeItem(at: other.url) }
        answer(install)
        let (engine, recorder) = await start(install)
        await refreshed(engine, recorder)
        #expect(engine.submit(.setRoot(other.url.path)) == .ok)
        await helpers.until(engine, recorder) { $0.settings.rootPath == other.url.path && $0.root.state == .authorized }
        let recoveries = install.scopes.log.filter { $0 == "recover" }.count
        try await signInAgain(install, engine, recorder)
        #expect(install.scopes.log.filter { $0 == "recover" }.count == recoveries)
    }

    private func signInAgain(_ install: Install, _ engine: BeepbarEngine, _ recorder: EventRecorder) async throws {
        #expect(engine.submit(.signOut) == .ok)
        await helpers.until(engine, recorder) { $0.account.state == .notConnected }
        install.fakes.validator.answer("A", .success(FakeAccountValidator.info(userID: 1)))
        #expect(engine.submit(.completeLogin(callbackURL: callback("A"), cookies: [])) == .ok)
        await helpers.until(engine, recorder) { $0.account.state == .connected && $0.root.state == .authorized }
    }

    @Test func aBlockedFolderIsOnlyReadWhenMoodleRenamedACourse() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install, conflicting: true)
        install.api.answer("A", .success([remoteCourse(1, "Analisi matematica"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await start(install)
        await refreshed(engine, recorder)
        #expect(engine.snapshot().courses.recoveryBlocked)
        #expect(!install.scopes.log.contains { $0 == "rename" || $0.hasPrefix("upsert") })
        #expect(engine.snapshot().courses.courses.first { $0.id == 1 }?.folder == "Analisi I")
    }

    // MARK: Shutdown

    /// Submits the shutdown and returns once it waits for what was already accepted.
    private func shutdownWaiting(_ engine: BeepbarEngine) async {
        let (waiting, signal) = AsyncStream.makeStream(of: Void.self)
        await engine.setOnShutdownWait { signal.yield() }
        engine.requestShutdown()
        for await _ in waiting { break }
        await hop(engine)
    }

    @Test func noRecoveryStartsOnceShutdownWasRequested() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]), hold: true)
        let (engine, recorder) = await start(install)
        #expect(engine.submit(.refreshCourses) == .ok)
        for await _ in install.api.started { break }
        // Something for the shutdown to wait for while the refresh answers.
        let read = PlainGate()
        install.scopes.holdNextScopeRead(read)
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        let reads = scopeReads(install)
        #expect(engine.submit(.loadSavedCourses) == .ok)
        try await scopeReadStarted(install, after: reads)
        await shutdownWaiting(engine)
        install.api.release("A")
        await engine.courseRuntime.refreshTask?.value
        await engine.courseRuntime.rootTask?.value
        #expect(!install.scopes.log.contains("recover"))
        read.open()
        await helpers.until(engine, recorder) { $0.isShutDown }
    }

    @Test func noRecoveryStartsWhenShutdownArrivesWhileTheOwnerIsRead() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        answer(install)
        let gate = PlainGate()
        install.scopes.holdOwnerReads(gate)
        let (engine, recorder) = await start(install)
        #expect(engine.submit(.refreshCourses) == .ok)
        for await call in install.scopes.started where call == "owner" { break }
        await shutdownWaiting(engine)
        #expect(!engine.snapshot().isShutDown)
        gate.open()
        await helpers.until(engine, recorder) { $0.isShutDown }
        #expect(!install.scopes.log.contains("recover"))
    }

    @Test func shutdownWaitsForTheFolderReadsAndOpensNothing() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        // No saved list, so the only owner read is the read-only access's.
        let site = MoodleSite.site(id: nil).id
        let record = VerifiedIdentityRecord(
            siteID: site, userID: 1, fingerprint: CourseListSnapshot.credentialFingerprint(token: "A", siteID: site))
        install.fakes.settings.set(.data(try JSONEncoder().encode(record)), for: EngineSettings.Key.verifiedIdentity)
        let gate = PlainGate()
        install.scopes.holdOwnerReads(gate)
        let (engine, recorder) = await start(install)
        #expect(engine.submit(.loadSavedCourses) == .ok)
        for await call in install.scopes.started where call == "owner" { break }
        await shutdownWaiting(engine)
        #expect(!engine.snapshot().isShutDown)
        gate.open()
        await helpers.until(engine, recorder) { $0.isShutDown }
        #expect(engine.snapshot().root.readOnlyUserID == nil)
    }

    @Test func shutdownWaitsForARecoveryAlreadyStarted() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        answer(install)
        let gate = PlainGate()
        install.scopes.holdRecovery(gate)
        let (engine, recorder) = await start(install)
        #expect(engine.submit(.refreshCourses) == .ok)
        await recoveryStarted(install)
        await shutdownWaiting(engine)
        #expect(!engine.snapshot().isShutDown)
        gate.open()
        await helpers.until(engine, recorder) { $0.isShutDown }
    }

    @Test(arguments: [1, 2]) func shutdownWaitsForTheSavedListReads(requests: Int) async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        let (engine, recorder) = await start(install)
        let gate = PlainGate()
        install.scopes.holdNextScopeRead(gate)
        let reads = scopeReads(install)
        for _ in 0..<requests { #expect(engine.submit(.loadSavedCourses) == .ok) }
        try await scopeReadStarted(install, after: reads)
        await barrier(engine, recorder)
        await hop(engine)
        await shutdownWaiting(engine)
        #expect(!engine.snapshot().isShutDown)
        gate.open()
        await helpers.until(engine, recorder) { $0.isShutDown }
    }

    /// Counts the opens and can fail the first ones.
    private final class Opener: @unchecked Sendable {
        private let lock = NSLock()
        private let url: URL
        private var failures: Int
        private var count = 0
        private var onMain = false
        init(_ url: URL, failures: Int = 0) { (self.url, self.failures) = (url, failures) }
        var opens: Int { lock.withLock { count } }
        var openedOnMainThread: Bool { lock.withLock { onMain } }
        func open() throws -> SyncDatabase {
            let fail = lock.withLock { () -> Bool in
                count += 1
                onMain = onMain || Thread.isMainThread
                defer { failures -= 1 }
                return failures > 0
            }
            if fail { throw SyncDatabaseError.open }
            return try SyncDatabase(url: url)
        }
    }

    @Test @MainActor func buildingAnEngineOpensNoDatabase() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        answer(install)
        let opener = Opener(install.root.appendingPathComponent("state.sqlite"))
        let services = EngineRootServices(database: LazySyncDatabase(open: { try opener.open() }))
        var platform = install.platform(withAccess: true)
        platform.courseScopes = services.scopes
        platform.materials = services.materials()
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await engine.settleLaunch()
        #expect(opener.opens == 0)
        await refreshed(engine, recorder)
        #expect(engine.snapshot().root.state == .authorized)
        #expect(opener.opens == 1)
        #expect(!opener.openedOnMainThread)
    }

    @Test func usesThatArriveTogetherOpenTheDatabaseOnce() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let opener = Opener(install.root.appendingPathComponent("state.sqlite"))
        let lazy = LazySyncDatabase(open: { try opener.open() })
        async let first = lazy.database()
        async let second = lazy.database()
        let opened = try await (first, second)
        #expect(opened.0 === opened.1)
        #expect(opener.opens == 1)
    }

    /// The folder stays unchecked and says so; nothing is remembered as empty, and the next refresh opens again.
    @Test func aDatabaseThatDidNotOpenIsReportedAndTriedAgain() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        answer(install)
        let opener = Opener(install.root.appendingPathComponent("state.sqlite"), failures: 1)
        var platform = install.platform(withAccess: true)
        platform.courseScopes = EngineRootServices(database: LazySyncDatabase(open: { try opener.open() })).scopes
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await refreshed(engine, recorder)
        #expect(engine.snapshot().root.state == .unavailable(.databaseUnavailable))
        #expect(engine.snapshot().courses.rootError != nil)
        await helpers.refreshAgain(engine, recorder)
        await engine.courseRuntime.rootTask?.value
        #expect(engine.snapshot().root.state == .authorized)
        #expect(opener.opens == 2)
    }

    /// Without the database the saved list would show folder names it does not have: it waits for the next ask.
    @Test func aSavedListWhoseFoldersCannotBeReadIsReadAgain() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        let opener = Opener(install.root.appendingPathComponent("state.sqlite"), failures: 1)
        var platform = install.platform()
        platform.courseScopes = EngineRootServices(database: LazySyncDatabase(open: { try opener.open() })).scopes
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await helpers.askForSavedCourses(engine, recorder)
        #expect(engine.snapshot().courses.courses.isEmpty)
        await helpers.askForSavedCourses(engine, recorder)
        #expect(engine.snapshot().courses.courses.map(\.folder) == ["Analisi I"])
    }

    // MARK: The saved course list

    @Test func theSavedListIsNotReadUntilTheHostAsks() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        let (engine, recorder) = await start(install)
        #expect(engine.snapshot().courses.courses.isEmpty)
        #expect(engine.snapshot().courses.freshness == .unknown)
        #expect(install.scopes.log.isEmpty)
        await helpers.askForSavedCourses(engine, recorder)
        #expect(engine.snapshot().courses.courses.map(\.folder) == ["Analisi I"])
        guard case .saved = engine.snapshot().courses.freshness else {
            Issue.record("not the saved list: \(engine.snapshot().courses.freshness)")
            return
        }
    }

    @Test func aSavedListReadThatEndsAfterMoodleAnsweredChangesNothing() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(9, "Vecchio")], token: "A")
        answer(install)
        let (engine, recorder) = await start(install)
        let gate = PlainGate()
        install.scopes.holdNextScopeRead(gate)
        let reads = scopeReads(install)
        #expect(engine.submit(.loadSavedCourses) == .ok)
        try await scopeReadStarted(install, after: reads)
        await refreshed(engine, recorder)
        gate.open()
        await engine.settleLaunch()
        #expect(engine.snapshot().courses.freshness == .current)
        #expect(engine.snapshot().courses.courses.map(\.id) == [1, 2])
    }

    @Test func aHostWithoutASavedListIsToldSo() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        var platform = install.platform()
        platform.courseListCache = nil
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        #expect(engine.submit(.loadSavedCourses) == .unsupported)
    }

    // MARK: The list shown as the first command of a launch

    private func show(_ visible: Bool, _ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        #expect(engine.submit(.setCourseListVisible(visible)) == .ok)
        await barrier(engine, recorder)
    }

    /// The Windows app's launch: nothing asks for the list at start, then `.setCourseListVisible` once a window or the
    /// tray panel is there. Without that last one there is no list and the folder stays unverified (review of #823).
    @Test func aRelaunchShowsTheSavedListAndVerifiesTheFolderOnceAListIsOnScreen() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        answer(install)
        let (engine, recorder) = await start(install)
        await barrier(engine, recorder)
        await engine.settleLaunch()
        #expect(engine.snapshot().courses.courses.isEmpty && install.api.fetchCount == 0)
        #expect(engine.snapshot().root.state == .unverified)
        await show(true, engine, recorder)
        await helpers.until(engine, recorder) { $0.root.state == .authorized && !$0.courses.isLoading }
        #expect(engine.snapshot().courses.courses.map(\.id) == [1, 2])
        #expect(engine.snapshot().courses.freshness == .current && install.api.fetchCount == 1)
    }

    /// No `.loadSavedCourses`: showing the list is asking for it, and offline it is all there is.
    @Test func showingTheListAtLaunchOfflineShowsTheSavedList() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        install.api.answer("A", .failure(WeBeepAPIError.network(.offline)))
        let (engine, recorder) = await start(install)
        await show(true, engine, recorder)
        await helpers.until(engine, recorder) { $0.courses.loadError != nil && !$0.courses.courses.isEmpty }
        #expect(engine.snapshot().courses.courses.map(\.folder) == ["Analisi I"])
        guard case .saved = engine.snapshot().courses.freshness else {
            Issue.record("not the saved list: \(engine.snapshot().courses.freshness)")
            return
        }
    }

    @Test func showingTheListAgainDuringLaunchRecoveryAsksOnce() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install)
        answer(install)
        let gate = PlainGate()
        install.scopes.holdRecovery(gate)
        let (engine, recorder) = await start(install)
        await show(true, engine, recorder)
        await recoveryStarted(install)
        try #require(install.scopes.log.contains("recover"))
        await show(false, engine, recorder)
        await show(true, engine, recorder)
        gate.open()
        await helpers.until(engine, recorder) { $0.root.state == .authorized && !$0.courses.isLoading }
        await engine.courseRuntime.rootTask?.value
        #expect(install.api.fetchCount == 1)
        #expect(install.scopes.log.filter { $0 == "recover" }.count == 1)
        #expect(try await pendingMoves(install) == 0)
    }

    /// The list in error is due at every show, which is what tries the folder again.
    @Test func showingTheListAgainOpensAFolderWhoseNamesCouldNotBeRead() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        answer(install)
        let (engine, recorder) = await start(install)
        install.scopes.failScopeReads()
        await show(true, engine, recorder)
        await helpers.until(engine, recorder) { $0.courses.loadError != nil && !$0.courses.isLoading }
        #expect(engine.snapshot().root.state == .unavailable(.databaseUnavailable))
        #expect(engine.snapshot().courses.rootError != nil)
        #expect(install.api.fetchCount == 1)

        install.scopes.failScopeReads(with: nil)
        await show(false, engine, recorder)
        await show(true, engine, recorder)
        await helpers.until(engine, recorder) { $0.root.state == .authorized && !$0.courses.isLoading }
        #expect(engine.snapshot().courses.rootError == nil)
        #expect(engine.snapshot().courses.courses.map(\.folder).first == "Analisi I")
        #expect(install.api.fetchCount == 2)
    }

    // MARK: Launch recovery

    @Test func anInterruptedRenameIsRepairedAtTheNextLaunch() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install)
        answer(install)
        let (engine, recorder) = await start(install)
        #expect(try await pendingMoves(install) == 1, "nothing runs before the account is validated")
        await refreshed(engine, recorder)
        #expect(try await pendingMoves(install) == 0)
        #expect(try await install.database.scope(rootID: install.rootID, courseID: 1)?.localFolder == "Analisi II")
        #expect(engine.snapshot().root.state == .authorized)
        #expect(!engine.snapshot().courses.recoveryBlocked)
    }

    @Test func aRunStartsOnlyAfterTheRepair() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install)
        answer(install)
        let runner = FakeSyncRunner()
        let database = install.database, rootID = install.rootID
        let atSync = Counter()
        runner.script { _, _ in
            atSync.set((try? await database.pendingScopeMoves(rootID: rootID).count) ?? -1)
            return FakeSyncRunner.progress()
        }
        let (engine, recorder) = await start(install, runner: runner)
        #expect(engine.submit(.startSync(.all)) == .ok)
        await helpers.until(engine, recorder) { !runner.requests.isEmpty && !$0.sync.isActive }
        #expect(atSync.value == 0)
        #expect(runner.requests.first?.targets.first?.localFolder == "Analisi II")
    }

    @Test func unresolvedRecoveryBlocksEveryChange() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install, conflicting: true)
        answer(install)
        let runner = FakeSyncRunner()
        let (engine, recorder) = await start(install, runner: runner)
        await refreshed(engine, recorder)
        #expect(engine.snapshot().courses.recoveryBlocked)
        #expect(engine.snapshot().sync.phase == .recoveryBlocked)
        #expect(engine.submit(.startSync(.all)) == .ok)
        await barrier(engine, recorder)
        #expect(engine.snapshot().lastRejection == .state || engine.snapshot().sync.phase == .recoveryBlocked)
        await helpers.until(engine, recorder) { !$0.sync.isActive }
        #expect(runner.requests.isEmpty)
        #expect(!install.scopes.log.contains { $0 == "rename" || $0.hasPrefix("upsert") })
        #expect(try await pendingMoves(install) == 1)
    }

    /// A run that was accepted before the folder was checked must stop at the unresolved recovery.
    @Test func aRunAcceptedBeforeRecoveryDoesNotSyncABlockedFolder() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install, conflicting: true)
        answer(install)
        let runner = FakeSyncRunner()
        let (engine, recorder) = await start(install, runner: runner)
        #expect(engine.submit(.startSync(.all)) == .ok)
        await helpers.until(engine, recorder) { $0.courses.recoveryBlocked && !$0.sync.isActive }
        #expect(runner.requests.isEmpty)
        #expect(engine.snapshot().sync.phase == .recoveryBlocked)
    }

    /// A download replacing a file, journaled and then cut off before or after the two were swapped.
    /// Offline nothing is touched: journal, the file and the copy beside it wait for the account to be
    /// confirmed, and that launch finishes the replacement.
    @Test(arguments: [false, true]) func anInterruptedReplacementWaitsOutAnOfflineRestart(swapped: Bool) async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let path = try RelativePath("Analisi I/notes.txt")
        let destination = install.root.appendingPathComponent(path.value)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("base".utf8).write(to: destination)
        let store = try FileStore(root: install.root)
        guard case .present(let baseHash) = try await store.inspect(path) else {
            Issue.record("the file to replace is missing")
            return
        }
        try await install.database.upsertBaseline(
            rootID: install.rootID, baseline: Baseline(remoteID: "file", relativePath: path, sha256: baseHash, remoteRevision: "1"))
        let stage = try await store.createStage()
        try await store.write(Data("remote".utf8), to: stage)
        let artifact = try await store.finalize(stage)
        let operation = PendingOperation(
            rootID: install.rootID, remoteID: "file", destination: path, stagePath: artifact.stagePath,
            expectedLocal: .present(sha256: baseHash), remoteSHA256: artifact.sha256, remoteRevision: "2")
        try await install.database.beginOperation(operation)
        if swapped {
            guard case .installedReplacing = try await store.install(artifact, at: path, expectedLocal: operation.expectedLocal) else {
                Issue.record("expected a replacement")
                return
            }
        }
        // The swap leaves the replaced file at the stage's path. NTFS has no swap: it goes to `.displaced` beside
        // it and the stage is gone (`WindowsNTFSRoot.installReplacing`).
        #if os(Windows)
        let beside = swapped ? String(artifact.stagePath.value.dropLast(".partial".count)) + ".displaced" : artifact.stagePath.value
        #else
        let beside = artifact.stagePath.value
        #endif
        let staged = install.root.appendingPathComponent(beside)
        let journal = try await install.database.pendingOperations(rootID: install.rootID)
        let baselines = try await install.database.baselines(rootID: install.rootID)
        let file = try Data(contentsOf: destination)
        let copy = try Data(contentsOf: staged)
        #expect(Set([file, copy]) == [Data("base".utf8), Data("remote".utf8)])

        let offline = WeBeepAPIError.network(.offline)
        install.api.answer("A", .failure(offline))
        install.fakes.validator.answer("A", .failure(offline))
        let (first, firstRecorder) = await start(install)
        #expect(first.submit(.refreshCourses) == .ok)
        await helpers.until(first, firstRecorder) { $0.courses.loadError != nil && !$0.courses.isLoading }
        await first.courseRuntime.rootTask?.value
        #expect(first.snapshot().root.state != .authorized)
        first.requestShutdown()
        await helpers.until(first, firstRecorder) { $0.isShutDown }
        #expect(try await install.database.pendingOperations(rootID: install.rootID) == journal)
        #expect(try await install.database.baselines(rootID: install.rootID) == baselines)
        #expect(try Data(contentsOf: destination) == file)
        #expect(try Data(contentsOf: staged) == copy)

        answer(install)
        install.fakes.validator.answer("A", .success(FakeAccountValidator.info(userID: 1)))
        let (engine, recorder) = await start(install)
        await refreshed(engine, recorder)
        #expect(engine.snapshot().root.state == .authorized)
        #expect(!engine.snapshot().courses.recoveryBlocked)
        #expect(try await install.database.pendingOperations(rootID: install.rootID).isEmpty)
        #expect(try await install.database.baselines(rootID: install.rootID)["file"]?.sha256 == artifact.sha256)
        #expect(try String(contentsOf: destination, encoding: .utf8) == "remote")
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func theSilentBindOfAnUpgradeRepairsTheFolderToo() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        try await interruptRename(install)
        answer(install)
        let (engine, recorder) = await start(install)
        await refreshed(engine, recorder)
        #expect(engine.snapshot().root.state == .authorized)
        #expect(try await pendingMoves(install) == 0)
    }

    @Test func aRecoveryThatCannotRunGrantsNothingAndIsRetried() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install)
        answer(install)
        let (engine, recorder) = await start(install)
        install.scopes.failRecovery(true)
        await refreshed(engine, recorder)
        #expect(engine.snapshot().root.state == .unavailable(.recoveryFailed))
        #expect(engine.snapshot().courses.rootError != nil)
        #expect(try await pendingMoves(install) == 1)
        install.scopes.failRecovery(false)
        await helpers.refreshAgain(engine, recorder)
        await engine.courseRuntime.rootTask?.value
        #expect(engine.snapshot().root.state == .authorized)
        #expect(try await pendingMoves(install) == 0)
    }

    /// Offline at launch: the folder is not touched. The sign-in that follows recovers it, once for
    /// the whole launch.
    @Test func anOfflineLaunchRecoversOnceAfterTheSignIn() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install)
        install.api.answer("A", .failure(WeBeepAPIError.network(.offline)))
        let (engine, recorder) = await start(install)
        #expect(engine.submit(.refreshCourses) == .ok)
        await helpers.until(engine, recorder) { $0.courses.loadError != nil }
        #expect(install.scopes.log.isEmpty)
        #expect(try await pendingMoves(install) == 1)

        answer(install)
        await helpers.refreshAgain(engine, recorder)
        await engine.courseRuntime.rootTask?.value
        #expect(try await pendingMoves(install) == 0)

        #expect(engine.submit(.signOut) == .ok)
        await helpers.until(engine, recorder) { $0.account.state == .notConnected }
        install.fakes.validator.answer("A", .success(FakeAccountValidator.info(userID: 1)))
        #expect(engine.submit(.completeLogin(callbackURL: callback("A"), cookies: [])) == .ok)
        await helpers.until(engine, recorder) { $0.account.state == .connected && $0.root.state == .authorized }
        #expect(install.scopes.log.filter { $0 == "recover" }.count == 1)
    }

    @Test func signingOutDuringRecoveryDiscardsItsResult() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install, conflicting: true)
        answer(install)
        let gate = PlainGate()
        install.scopes.holdRecovery(gate)
        let (engine, recorder) = await start(install)
        #expect(engine.submit(.refreshCourses) == .ok)
        await recoveryStarted(install)
        try #require(install.scopes.log.contains("recover"))
        #expect(engine.submit(.signOut) == .ok)
        await helpers.until(engine, recorder) { $0.account.state == .notConnected }
        gate.open()
        await engine.courseRuntime.rootTask?.value
        #expect(!engine.snapshot().courses.recoveryBlocked)
        #expect(engine.snapshot().root.state != .authorized)
    }

    @Test func choosingAFolderDuringRecoveryDiscardsItsResult() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await interruptRename(install, conflicting: true)
        answer(install)
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("EngineLaunch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        let gate = PlainGate()
        install.scopes.holdRecovery(gate)
        let blocked = Flag()
        var platform = install.platform(withAccess: true)
        platform.syncRunner = { _ in FakeSyncRunner() }
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform) { _, _, snapshot in
            if snapshot.courses.recoveryBlocked { blocked.set() }
        }
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        #expect(engine.submit(.refreshCourses) == .ok)
        await recoveryStarted(install)
        try #require(install.scopes.log.contains("recover"))
        let before = engine.snapshot().generation
        #expect(engine.submit(.setRoot(other.path)) == .ok)
        await helpers.until(engine, recorder) { $0.generation > before }
        gate.open()
        await helpers.until(engine, recorder) { $0.settings.rootPath == other.path && !$0.courses.isLoading }
        await engine.courseRuntime.rootTask?.value
        #expect(!blocked.value)
        #expect(engine.snapshot().root.state == .authorized)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool { lock.withLock { stored } }
    func set() { lock.withLock { stored = true } }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Int?
    var value: Int? { lock.withLock { stored } }
    func set(_ value: Int) { lock.withLock { stored = value } }
}

private func callback(_ token: String) -> URL {
    URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
}
