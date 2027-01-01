@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Ports of the Mac's `CourseOrganizeTests` onto the engine (#460, #344): the real organizer over a throwaway
/// folder and database and a synthetic Moodle, with hooks at the points where an account or a folder could change.
/// The only real wait is Core's own 100 ms look at a busy folder.
final class HookedFolders: CourseFolderStore, @unchecked Sendable {
    typealias Hook = @Sendable () async throws -> Void
    struct Hooks: Sendable {
        var beforePreview: (@Sendable (CourseLayout) async throws -> Void)?
        /// Core has checked for the last time; the engine has not reserved yet.
        var beforeAdmission: Hook?
        /// The engine has reserved; the journal is not written yet.
        var afterAdmission: Hook?
        var apply: (@Sendable (@Sendable (Int, Int) -> Void) async throws -> Void)?
        /// Core reports a moved file, so the journal is written.
        var moved: (@Sendable () -> Void)?
        var beforeModuleRules: Hook?
        var applyModule: Hook?
        var pendingModuleMoves: Bool?
    }
    let core: CoreCourseFolderStore
    private let lock = NSLock()
    private var hooks = Hooks()
    init(_ core: CoreCourseFolderStore) { self.core = core }

    func set(_ change: (inout Hooks) -> Void) { lock.withLock { change(&hooks) } }
    private var current: Hooks { lock.withLock { hooks } }

    func contents(courseID: Int64, token: String) async throws -> RemoteCourseContents { try await core.contents(courseID: courseID, token: token) }
    func layout(courseID: Int64, rootID: UUID) async throws -> CourseLayout { try await core.layout(courseID: courseID, rootID: rootID) }
    func preview(
        _ layout: CourseLayout, courseID: Int64, folder: String, contents: RemoteCourseContents, moveEditedFiles: Bool,
        rootID: UUID, rootPath: String, check: @escaping Check
    ) async throws -> CourseLayoutPreview {
        try await current.beforePreview?(layout)
        return try await core.preview(
            layout, courseID: courseID, folder: folder, contents: contents, moveEditedFiles: moveEditedFiles, rootID: rootID, rootPath: rootPath, check: check)
    }
    func apply(
        _ plan: CourseLayoutPreview, folder: String, token: String, rootPath: String,
        check: @escaping Check, admit: @escaping Check, progress: @escaping @Sendable (Int, Int) -> Void
    ) async throws {
        let hooks = current
        if let apply = hooks.apply { return try await apply(progress) }
        try await core.apply(plan, folder: folder, token: token, rootPath: rootPath, check: check, admit: {
            try await hooks.beforeAdmission?()
            try await admit()
            try await hooks.afterAdmission?()
        }, progress: { done, total in
            hooks.moved?()
            progress(done, total)
        })
    }
    func moduleRules(courseID: Int64, token: String, rootID: UUID, rootPath: String) async throws -> [ModulePathRuleRow] {
        try await current.beforeModuleRules?()
        return try await core.moduleRules(courseID: courseID, token: token, rootID: rootID, rootPath: rootPath)
    }
    func previewModule(
        _ moduleID: Int64, rule: String?, courseID: Int64, folder: String, token: String, rootID: UUID, rootPath: String
    ) async throws -> ModuleMovePreview {
        try await core.previewModule(moduleID, rule: rule, courseID: courseID, folder: folder, token: token, rootID: rootID, rootPath: rootPath)
    }
    func applyModule(_ plan: ModuleMovePreview, folder: String, token: String, rootPath: String) async throws {
        try await current.applyModule?()
        try await core.applyModule(plan, folder: folder, token: token, rootPath: rootPath)
    }
    func deleteModuleRule(_ moduleID: Int64, courseID: Int64, token: String, rootID: UUID, rootPath: String) async throws {
        try await core.deleteModuleRule(moduleID, courseID: courseID, token: token, rootID: rootID, rootPath: rootPath)
    }
    func hasPendingModuleMoves(rootID: UUID) async -> Bool {
        if let pending = current.pendingModuleMoves { return pending }
        return await core.hasPendingModuleMoves(rootID: rootID)
    }
}

private final class OnMainThreadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var main = false
    func record() {
        let isMain = Thread.isMainThread
        lock.withLock { count += 1; main = main || isMain }
    }
    var calls: Int { lock.withLock { count } }
    var wasOnMain: Bool { lock.withLock { main } }
}

/// Course 1 with files synced from Moodle at `Analisi I/Lezioni/Dispense/file<N>.txt`.
private struct Synced {
    let real: RealRun
    let folders: HookedFolders
    var h: RunHarness { real.harness }
    var database: SyncDatabase { h.install.database }
    var rootID: UUID { h.install.rootID }
    var sheet: OrganizeSnapshot? { h.snapshot.organize }
    var modules: ModuleFoldersSnapshot? { h.snapshot.moduleFolders }

    static func make(files: Int = 2, withAccess: Bool = false) async throws -> Synced {
        nonisolated(unsafe) var folders: HookedFolders!
        let real = try await RealRun.make(files: files, withAccess: withAccess, folders: { core in
            folders = HookedFolders(core)
            return folders
        })
        await real.harness.runToEnd(ends: 1)
        let synced = Synced(real: real, folders: folders)
        #expect(synced.files.count == files)
        return synced
    }

    /// Every synced file with its bytes.
    var files: [String: String] {
        let course = h.install.root.appendingPathComponent("Analisi I")
        var result: [String: String] = [:]
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: course.path)) ?? [] where path.hasSuffix(".txt") {
            result[path.replacingOccurrences(of: "\\", with: "/")] = try? String(contentsOf: course.appendingPathComponent(path), encoding: .utf8)
        }
        return result
    }
    func layout() async throws -> CourseLayout? { try await database.scope(rootID: rootID, courseID: 1)?.layout }
    func journals() async throws -> Int { try await database.pendingLayoutMoves(rootID: rootID).count }

    func open(restore: Bool = false) async {
        #expect(await h.run(.openOrganize(courseID: 1, restore: restore)) == .ok)
        await h.until { $0.organize?.isLoading == false }
    }
    func plan(_ layout: CourseLayout = .week, moveEditedFiles: Bool = true) async throws -> CourseLayoutPreview {
        await h.run(.previewOrganize(layout, moveEditedFiles: moveEditedFiles))
        await h.until { $0.organize?.isLoading == false }
        return try #require(sheet?.plan)
    }
    /// For a hook: it runs in the task a sign-out cancels, and a cancelled `run` returns before the engine has published.
    func runApart(_ command: EngineCommand) async -> EngineStatus {
        let h = h
        return await Task { await h.run(command) }.value
    }
    /// Confirms the plan on screen and returns once the move has ended, one way or the other.
    func apply() async throws {
        let id = try #require(sheet?.planID)
        await h.run(.applyOrganize(planID: id))
        await finished()
    }
    func finished() async { await h.engine.organizeRuntime.task?.value }
    func modulesSettled() async { await h.until { $0.moduleFolders.map { !$0.isLoading && !$0.isWorking } ?? true } }
    func remove() { real.remove() }
}

@Suite(.timeLimit(.minutes(2)))
struct EngineOrganizeTests {
    // MARK: The sheet

    @Test func nothingMovesUntilThePlanOnScreenIsConfirmed() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        let before = s.files
        await s.open()
        #expect(s.sheet?.current == .webeep && s.sheet?.target == .module && s.sheet?.moduleNames == ["Lezioni"])
        let first = try await s.plan()
        #expect(first.files.count == 2 && s.sheet?.step == .preview)
        let firstID = try #require(s.sheet?.planID)
        _ = try await s.plan(.module)
        #expect(s.h.engine.submit(.applyOrganize(planID: firstID)) == .state, "a plan no longer on screen was accepted")
        await s.h.run(.backOrganize)
        #expect(s.sheet?.step == .choose && s.sheet?.plan == nil)
        await s.h.run(.closeOrganize)
        #expect(s.sheet == nil && s.files == before)
        #expect(try await s.layout() == .webeep)
    }

    @Test func applyMovesTheFilesKeepsTheLayoutAndCanBeUndone() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.h.run(.showMaterials(courseID: 1))
        await s.h.until { $0.materials.files[1]?.count == 2 }
        let before = s.files
        await s.open()
        let plan = try await s.plan()
        try await s.apply()
        #expect(s.sheet?.step == .done && s.sheet?.current == .week && s.sheet?.previous == .webeep)
        #expect(s.sheet?.movedFiles == 2 && s.sheet?.plan == nil && s.sheet?.isCommitted == false)
        let after = s.files
        for file in plan.files {
            let from = String(file.oldPath.value.dropFirst("Analisi I/".count)), to = String(file.newPath.value.dropFirst("Analisi I/".count))
            #expect(after[from] == nil && after[to] == before[from])
        }
        #expect(try await s.layout() == .week)
        #expect(try await s.journals() == 0)
        // The listing on screen follows the files.
        await s.h.until { $0.materials.loadingCourseID == nil }
        #expect(Set((s.h.snapshot.materials.files[1] ?? []).map(\.path)) == Set(s.files.keys))
        #expect(s.h.snapshot.materials.layouts[1] == .week, "a lesson open now would look for its files in the old layout (#1052)")

        // «Annulla» is a plan like any other.
        _ = try await s.plan(.webeep)
        #expect(s.files == after)
        try await s.apply()
        #expect(s.files == before)
        #expect(try await s.layout() == .webeep)
        await s.h.until { $0.materials.loadingCourseID == nil }
        #expect(s.h.snapshot.materials.layouts[1] == .webeep)
    }

    @Test func restoreOpensOnThePlanBackToMoodlesLayout() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open(restore: true)
        #expect(s.sheet?.step == .choose, "a course already as on Moodle has nothing to restore")
        _ = try await s.plan()
        try await s.apply()
        await s.open(restore: true)
        #expect(s.sheet?.step == .preview && s.sheet?.plan?.layout == .webeep && s.sheet?.plan?.files.count == 2)
    }

    @Test func editedFilesStayWhenTheStudentSaysSo() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        let edited = "Lezioni/Dispense/file0.txt"
        try Data("notes".utf8).write(to: s.h.install.root.appendingPathComponent("Analisi I/" + edited))
        await s.open()
        let all = try await s.plan()
        #expect(all.files.count == 2 && all.files.filter(\.isEdited).count == 1)
        let kept = try await s.plan(moveEditedFiles: false)
        #expect(kept.files.count == 1 && kept.keptEdited.count == 1 && s.sheet?.moveEditedFiles == false)
        try await s.apply()
        #expect(s.files[edited] == "notes")
    }

    @Test func aNewerPlanReplacesTheOneBeingMade() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        let gate = PlainGate()
        let (started, continuation) = AsyncStream.makeStream(of: Void.self)
        s.folders.set { $0.beforePreview = { layout in if layout == .week { continuation.yield(); await gate.wait() } } }
        await s.h.run(.previewOrganize(.week, moveEditedFiles: true))
        for await _ in started { break }
        await s.h.run(.previewOrganize(.module, moveEditedFiles: true))
        gate.open()
        await s.h.until { $0.organize?.isLoading == false }
        #expect(s.sheet?.plan?.layout == .module && s.sheet?.target == .module && s.sheet?.problem == nil)
    }

    @Test func theSheetIsRefusedWithoutAnAccountACourseOrADifferentLayout() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        #expect(s.h.engine.submit(.openOrganize(courseID: 99, restore: false)) == .notFound)
        #expect(s.h.engine.submit(.previewOrganize(.week, moveEditedFiles: true)) == .state)
        #expect(s.h.engine.submit(.applyOrganize(planID: 1)) == .state)
        await s.open()
        await s.h.run(.previewOrganize(.webeep, moveEditedFiles: true))
        #expect(s.sheet?.step == .choose && s.sheet?.plan == nil)
        await s.h.run(.signOut)
        #expect(s.sheet == nil)
        #expect(s.h.engine.submit(.openOrganize(courseID: 1, restore: false)) == .notSignedIn)
    }

    // MARK: Waiting for the folder

    @Test func organizeWaitsForTheSyncsGate() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        let (started, continuation) = AsyncStream.makeStream(of: Void.self)
        s.folders.set { $0.beforePreview = { _ in continuation.yield() } }
        let lease = try await s.real.services.gate.acquire(.syncing(UUID()))
        await s.h.run(.previewOrganize(.week, moveEditedFiles: true))
        for await _ in started { break }
        #expect(s.sheet?.isLoading == true && s.sheet?.plan == nil)
        await lease.release()
        await s.h.until { $0.organize?.isLoading == false }
        #expect(s.sheet?.plan?.files.count == 2)
    }

    @Test func signingOutWhileTheMoveWaitsForTheFolderMovesNothing() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        _ = try await s.plan()
        let before = s.files
        let lease = try await s.real.services.gate.acquire(.syncing(UUID()))
        await s.h.run(.applyOrganize(planID: try #require(s.sheet?.planID)))
        #expect(s.sheet?.step == .moving && s.h.snapshot.isMovingFolders == false)
        #expect(s.h.engine.submit(.closeOrganize) == .busy)
        #expect(await s.h.run(.signOut) == .ok)
        #expect(s.h.snapshot.account.state == .notConnected && s.sheet == nil)
        await lease.release()
        await s.finished()
        #expect(s.files == before && s.sheet == nil)
        #expect(try await s.journals() == 0)
        #expect(try await s.layout() == .webeep)
    }

    // MARK: Account and folder against the move (#344)

    /// The exact gap of #344: the sign-out runs after Core's last check, before the engine reserves the move.
    @Test func signOutAfterTheLastCheckWritesNoJournal() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        _ = try await s.plan()
        let before = s.files
        let h = s.h
        let baselines = try await s.database.baselines(rootID: s.rootID)
        s.folders.set { $0.beforeAdmission = {
            #expect(await s.runApart(.signOut) == .ok)
            #expect(h.snapshot.account.state == .notConnected)
        } }
        try await s.apply()
        let after = try await s.database.baselines(rootID: s.rootID)
        #expect(after.mapValues(\.relativePath) == baselines.mapValues(\.relativePath) && after.mapValues(\.sha256) == baselines.mapValues(\.sha256))
        #expect(s.files == before && s.sheet == nil && !h.snapshot.isMovingFolders)
        #expect(try await s.journals() == 0)
        #expect(try await s.layout() == .webeep)
    }

    /// Once reserved, the account and the folder cannot change until every file has moved.
    @Test func accountAndFolderAreHeldWhileFilesMove() async throws {
        let s = try await Synced.make(withAccess: true)
        defer { s.remove() }
        await s.open()
        let plan = try await s.plan()
        let h = s.h
        let login = EngineCommand.completeLogin(callbackURL: URL(string: "beepbar://token=x")!, cookies: [])
        let (reached, continuation) = AsyncStream.makeStream(of: Void.self)
        s.folders.set { $0.afterAdmission = {
            #expect(h.snapshot.isMovingFolders)
            for command in [.signOut, login, .setRoot(h.install.root.path + "-other"), .closeOrganize, .openOrganize(courseID: 1, restore: false),
                            .previewOrganize(.module, moveEditedFiles: true)] as [EngineCommand] {
                #expect(h.engine.submit(command) == .busy)
            }
            continuation.yield()
        } }
        let (journaled, journal) = AsyncStream.makeStream(of: Void.self)
        s.folders.set { $0.moved = {
            #expect(h.engine.submit(.signOut) == .busy)
            journal.yield()
        } }
        let count = s.files.count
        try await s.apply()
        for await _ in reached { break }
        for await _ in journaled { break }
        #expect(s.sheet?.step == .done && s.h.snapshot.account.state == .connected)
        for file in plan.files { #expect(s.files[String(file.newPath.value.dropFirst("Analisi I/".count))] != nil) }
        let baselines = try await s.database.baselines(rootID: s.rootID)
        for file in plan.files { #expect(baselines[file.remoteID]?.relativePath == file.newPath) }
        let left = try await s.journals()
        #expect(s.files.count == count && left == 0)
        #expect(try await s.layout() == .week)
        #expect(await h.run(.signOut) == .ok)
        #expect(h.snapshot.account.state == .notConnected)
    }

    /// The list may rename course folders: it is not loaded while files are moving.
    @Test func showingTheCourseListWaitsForTheMove() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        _ = try await s.plan()
        let h = s.h
        h.install.fakes.clock.advance(by: 301)
        let fetches = h.install.api.fetchCount
        s.folders.set { $0.afterAdmission = {
            #expect(await s.runApart(.setCourseListVisible(true)) == .ok)
            #expect(!h.snapshot.courses.isLoading && h.install.api.fetchCount == fetches)
        } }
        try await s.apply()
        await h.until { !$0.courses.isLoading && h.install.api.fetchCount == fetches + 1 }
    }

    /// The stored token turns out to be gone while files move: the account goes only when they have all moved.
    @Test func aLostCredentialWaitsForTheMove() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        let plan = try await s.plan()
        let h = s.h
        s.folders.set { $0.afterAdmission = {
            #expect(await s.runApart(.credentialStorageFailed(.absent, epoch: h.snapshot.account.accountEpoch)) == .ok)
            #expect(h.snapshot.account.state == .connected && h.snapshot.isMovingFolders)
        } }
        try await s.apply()
        #expect(h.snapshot.account.state == .notConnected && s.sheet == nil && !h.snapshot.isMovingFolders)
        for file in plan.files { #expect(s.files[String(file.newPath.value.dropFirst("Analisi I/".count))] != nil) }
        #expect(try await s.journals() == 0)
        #expect(try await s.layout() == .week)
    }

    /// Accepted before the move was reserved, a sign-out reaches the engine after it: refused there too.
    @Test func aSignOutQueuedBeforeTheReservationIsRefusedAfterIt() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        _ = try await s.plan()
        let h = s.h
        let clock = h.install.fakes.clock
        s.folders.set {
            $0.beforeAdmission = {
                // The command stream stands still behind `.wait`.
                let waiting = clock.requestedDeadlines.count
                #expect(h.engine.submit(.wait(until: clock.now().addingTimeInterval(5))) == .ok)
                while clock.requestedDeadlines.count == waiting, !Task.isCancelled { await Task.yield() }
                #expect(h.engine.submit(.signOut) == .ok)
            }
            $0.afterAdmission = {
                clock.advance(by: 6)
                await h.untilRefused(.busy)
            }
        }
        try await s.apply()
        #expect(s.sheet?.step == .done && h.snapshot.account.state == .connected)
        #expect(try await s.layout() == .week)
    }

    /// A sign-in accepted before the reservation and refused by the engine after it is still one of the
    /// host's attempts: numbered, and announced on `.account` though the account did not change.
    @Test func aSignInRefusedAsBusyIsCountedAndAnnounced() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        _ = try await s.plan()
        let h = s.h
        let clock = h.install.fakes.clock
        let attempts = h.snapshot.signIn.attempts
        let announced = await h.eventCount(.account)
        s.folders.set {
            $0.beforeAdmission = {
                let waiting = clock.requestedDeadlines.count
                #expect(h.engine.submit(.wait(until: clock.now().addingTimeInterval(5))) == .ok)
                while clock.requestedDeadlines.count == waiting, !Task.isCancelled { await Task.yield() }
                #expect(h.engine.submit(.completeLogin(callbackURL: URL(string: "beepbar://token=x")!, cookies: [])) == .ok)
            }
            $0.afterAdmission = {
                clock.advance(by: 6)
                await h.untilRefused(.busy)
                #expect(h.snapshot.signIn.attempts == attempts + 1 && h.snapshot.signIn.succeeded == nil)
                #expect(await h.eventCount(.account) == announced + 1)
            }
        }
        try await s.apply()
        #expect(s.sheet?.step == .done && h.snapshot.signIn.attempts == attempts + 1)
    }

    /// A folder registered before the move was reserved is not adopted under it, and the student is told why.
    @Test func aFolderChangeThatEndsDuringTheMoveIsDropped() async throws {
        let s = try await Synced.make(withAccess: true)
        defer { s.remove() }
        await s.open()
        _ = try await s.plan()
        let h = s.h
        let other = h.install.root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let gate = PlainGate()
        let (registered, continuation) = AsyncStream.makeStream(of: Void.self)
        h.install.scopes.afterAdopting { continuation.yield(); await gate.wait() }
        #expect(await h.run(.setRoot(other.path)) == .ok)
        for await _ in registered { break }
        s.folders.set { $0.afterAdmission = {
            gate.open()
            await h.until { $0.courses.rootError != nil }
        } }
        try await s.apply()
        #expect(h.snapshot.courses.rootError == SyncCopy.folderBusy && h.snapshot.settings.rootPath != other.path)
        #expect(s.sheet?.step == .done)
        #expect(try await s.layout() == .week)
    }

    @Test func aMoveThatFailsGivesTheAccountBack() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        _ = try await s.plan()
        s.folders.set { $0.afterAdmission = { throw ModulePathMigrationError.unresolvedMove } }
        try await s.apply()
        #expect(s.sheet?.step == .preview && s.sheet?.isLoading == false && s.sheet?.isCommitted == false)
        #expect(s.sheet?.problem == OrganizeCopy.message(for: ModulePathMigrationError.unresolvedMove, applying: true, platform: "WeBeep"))
        #expect(await s.h.run(.signOut) == .ok)
        #expect(s.h.snapshot.account.state == .notConnected)
    }

    @Test func anotherFolderRetiresTheSheet() async throws {
        let s = try await Synced.make(withAccess: true)
        defer { s.remove() }
        await s.open()
        _ = try await s.plan()
        let id = try #require(s.sheet?.planID)
        let before = s.files
        await s.h.run(.showMaterials(courseID: 1))
        await s.h.until { $0.materials.files[1]?.count == 2 }
        let other = s.h.install.root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(await s.h.run(.setRoot(other.path)) == .ok)
        await s.h.until { $0.settings.rootPath == other.path && $0.materials.files[1] != nil }
        #expect(s.h.snapshot.materials.files[1] == [], "the page on screen was not read from the new folder")
        #expect(s.sheet?.problem == OrganizeCopy.stale && s.sheet?.plan == nil && s.sheet?.moduleNames == [])
        #expect(s.h.engine.submit(.applyOrganize(planID: id)) == .state)
        #expect(s.files == before)
    }

    /// Moodle drops a file between the plan and its confirmation: nothing moves, the contents are read again and the
    /// new plan waits for its own confirmation.
    @Test func aChangeOnMoodleAsksForAnotherConfirmation() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        _ = try await s.plan()
        let old = try #require(s.sheet?.planID)
        let before = s.files
        s.real.upstream.remove(0)
        try await s.apply()
        #expect(s.files == before)
        #expect(s.sheet?.step == .preview && s.sheet?.isLoading == false && s.sheet?.plan?.files.count == 1)
        #expect(s.sheet?.problem == OrganizeCopy.message(for: ModulePathMigrationError.planChanged, applying: true, platform: "WeBeep"))
        #expect(s.h.engine.submit(.applyOrganize(planID: old)) == .state)
        try await s.apply()
        #expect(s.sheet?.step == .done && s.files["Lezioni/Dispense/file0.txt"] != nil && s.files["Lezioni/Dispense/file1.txt"] == nil)
    }

    @Test func shutdownWaitsForAMoveThatHasStarted() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        let plan = try await s.plan()
        let h = s.h
        s.folders.set { $0.afterAdmission = { #expect(h.engine.submit(.shutdown) == .ok) } }
        await h.run(.applyOrganize(planID: try #require(s.sheet?.planID)))
        await h.until { $0.isShutDown }
        for file in plan.files { #expect(s.files[String(file.newPath.value.dropFirst("Analisi I/".count))] != nil) }
        #expect(try await s.journals() == 0)
        #expect(try await s.layout() == .week)
    }

    @Test func progressIsPublishedOncePerPercent() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        _ = try await s.plan()
        let gate = RunGate()
        s.folders.set { $0.apply = { progress in
            for done in 1...5_000 { progress(done, 5_000) }
            try await gate.wait()
        } }
        let before = s.h.snapshot.generation
        await s.h.run(.applyOrganize(planID: try #require(s.sheet?.planID)))
        await s.h.until { $0.organize?.movedFiles == 5_000 }
        #expect(s.sheet?.step == .moving)
        gate.open()
        await s.finished()
        #expect(s.sheet?.step == .done)
        #expect(s.h.snapshot.generation - before <= 103)
    }

    /// Another folder picked while the move waits for the gate: the confirmed plan was for the old one.
    @Test func anotherFolderWhileTheMoveWaitsMovesNothing() async throws {
        let s = try await Synced.make(withAccess: true)
        defer { s.remove() }
        await s.open()
        _ = try await s.plan()
        let before = s.files
        let oldRoot = s.rootID
        let lease = try await s.real.services.gate.acquire(.syncing(UUID()))
        await s.h.run(.applyOrganize(planID: try #require(s.sheet?.planID)))
        let other = s.h.install.root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(await s.h.run(.setRoot(other.path)) == .ok)
        await s.h.until { $0.settings.rootPath == other.path }
        await lease.release()
        await s.finished()
        #expect(s.files == before && s.sheet?.problem == OrganizeCopy.stale && s.sheet?.plan == nil)
        #expect(try await s.database.pendingLayoutMoves(rootID: oldRoot).isEmpty)
        #expect(try await s.database.scope(rootID: oldRoot, courseID: 1)?.layout == .webeep)
    }

    /// The plan names the account and the course folder it was made for, not only the root.
    @Test(arguments: [false, true]) func anotherAccountOrCourseFolderRefusesThePlan(renamesFolder: Bool) async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.open()
        _ = try await s.plan()
        let id = try #require(s.sheet?.planID)
        let h = s.h
        if renamesFolder {
            #expect(await h.run(.renameCourseFolder(id: 1, name: "Renamed")) == .ok)
            await h.until { $0.courses.courses.first { $0.id == 1 }?.folder == "Renamed" }
        } else {
            let owner = Int(try #require(await h.engine.validatedIdentity?.owner.userID))
            h.install.fakes.validator.answer("OTHER", .success(FakeAccountValidator.info(userID: owner + 1)))
            h.install.api.answer("OTHER", userID: owner + 1, .success([remoteCourse(1, "Analisi")]))
            let epoch = h.snapshot.account.accountEpoch
            let token = Data("site:::OTHER".utf8).base64EncodedString()
            #expect(h.engine.submit(.completeLogin(callbackURL: URL(string: "moodlemobile://token=" + token)!, cookies: [])) == .ok)
            await h.until { $0.account.accountEpoch > epoch }
        }
        let course = h.install.root.appendingPathComponent(renamesFolder ? "Renamed" : "Analisi I")
        let before = try FileManager.default.subpathsOfDirectory(atPath: course.path).sorted()
        _ = h.engine.submit(.applyOrganize(planID: id))
        await s.finished()
        await h.until { $0.organize?.plan == nil }
        #expect(try FileManager.default.subpathsOfDirectory(atPath: course.path).sorted() == before)
        #expect(try await s.journals() == 0)
    }

    /// The store's disk work never runs on the thread of the caller's interface.
    @MainActor @Test func theFoldersDiskWorkIsOffTheMainThread() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        let onMain = OnMainThreadProbe()
        s.folders.set {
            $0.beforePreview = { _ in onMain.record() }
            $0.afterAdmission = { onMain.record() }
        }
        await s.open()
        _ = try await s.plan()
        try await s.apply()
        #expect(s.sheet?.step == .done && onMain.calls == 2 && !onMain.wasOnMain)
    }

    // MARK: Module folders

    @Test func aModuleGetsItsOwnFolderAndGoesBack() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        let before = s.files
        await s.h.run(.openModuleFolders(courseID: 1))
        await s.modulesSettled()
        #expect(s.modules?.rows.map(\.moduleID) == [110] && s.modules?.rows.first?.localFolder == nil)

        #expect(await s.h.run(.previewModuleFolder(moduleID: 110, folder: "Appunti")) == .ok)
        await s.modulesSettled()
        let plan = try #require(s.modules?.plan)
        #expect(plan.changedFileCount == 2 && s.files == before)
        #expect(s.h.engine.submit(.applyModuleFolder(planID: UUID())) == .state)
        #expect(await s.h.run(.applyModuleFolder(planID: plan.id)) == .ok)
        await s.modulesSettled()
        #expect(s.modules?.plan == nil && s.modules?.problem == nil && s.modules?.rows.first?.localFolder == "Appunti")
        #expect(Set(s.files.keys) == ["Appunti/file0.txt", "Appunti/file1.txt"])

        await s.h.run(.previewModuleFolder(moduleID: 110, folder: nil))
        await s.modulesSettled()
        await s.h.run(.applyModuleFolder(planID: try #require(s.modules?.plan?.id)))
        await s.modulesSettled()
        #expect(s.files == before && s.modules?.rows.first?.localFolder == nil)
    }

    @Test func theRuleOfAModuleGoneFromMoodleIsRemovedWithoutTouchingFiles() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.h.run(.openModuleFolders(courseID: 1))
        await s.modulesSettled()
        await s.h.run(.previewModuleFolder(moduleID: 110, folder: "Appunti"))
        await s.modulesSettled()
        await s.h.run(.applyModuleFolder(planID: try #require(s.modules?.plan?.id)))
        await s.modulesSettled()
        let files = s.files
        s.real.upstream.hideModule(true)
        await s.h.run(.openModuleFolders(courseID: 1))
        await s.modulesSettled()
        #expect(s.modules?.rows.first?.isAvailable == false)
        await s.h.run(.deleteModuleRule(moduleID: 110))
        await s.modulesSettled()
        #expect(s.modules?.rows.isEmpty == true && s.modules?.problem == nil && s.files == files)
    }

    @Test func aBadModuleFolderIsExplained() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.h.run(.openModuleFolders(courseID: 1))
        await s.modulesSettled()
        #expect(s.h.engine.submit(.previewModuleFolder(moduleID: 110, folder: "  ")) == .invalidArgument)
        await s.h.run(.previewModuleFolder(moduleID: 110, folder: "../fuori"))
        await s.modulesSettled()
        #expect(s.modules?.problem == ModulePathMigrationError.invalidFolder.bilingualMessage && s.modules?.plan == nil)
    }

    /// The sheet can put a plan aside («Scarta», «Annulla»). Closing it drops the plan for good.
    @Test func aPlanLeftBehindCannotBeAppliedAfterTheSheetCloses() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        let before = s.files
        await s.h.run(.openModuleFolders(courseID: 1))
        await s.modulesSettled()
        await s.h.run(.previewModuleFolder(moduleID: 110, folder: "Appunti"))
        await s.modulesSettled()
        let old = try #require(s.modules?.plan?.id)
        await s.h.run(.closeModuleFolders)
        #expect(s.modules == nil && s.h.engine.submit(.applyModuleFolder(planID: old)) == .state)
        await s.h.run(.openModuleFolders(courseID: 1))
        await s.modulesSettled()
        #expect(s.modules?.plan == nil && s.h.engine.submit(.applyModuleFolder(planID: old)) == .state)
        #expect(s.files == before)
    }

    /// A move Core could not finish blocks the folder until recovery, and its message survives the new listing.
    @Test func anUnfinishedModuleMoveBlocksTheFolder() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.h.run(.showMaterials(courseID: 1))
        await s.h.until { $0.materials.files[1]?.count == 2 }  // Reading them holds the folder.
        await s.h.run(.openModuleFolders(courseID: 1))
        await s.modulesSettled()
        await s.h.run(.previewModuleFolder(moduleID: 110, folder: "Appunti"))
        await s.modulesSettled()
        s.folders.set {
            $0.applyModule = { throw ModulePathMigrationError.unresolvedMove }
            $0.pendingModuleMoves = true
        }
        await s.h.run(.applyModuleFolder(planID: try #require(s.modules?.plan?.id)))
        await s.modulesSettled()
        #expect(s.h.snapshot.courses.recoveryBlocked && s.h.phase == .recoveryBlocked)
        #expect(s.modules?.problem == ModulePathMigrationError.unresolvedMove.bilingualMessage)
        #expect(s.h.engine.submit(.openOrganize(courseID: 1, restore: false)) == .state)

        // Recovery lifts the block and reads the page on screen again.
        await s.h.until { $0.materials.loadingCourseID == nil }
        try Data("mine".utf8).write(to: s.h.install.root.appendingPathComponent("Analisi I/extra.txt"))
        s.folders.set { $0.pendingModuleMoves = nil }
        await s.h.run(.retryRecovery)
        await s.h.until { !$0.courses.recoveryBlocked && $0.materials.files[1]?.count == 3 }
        #expect(!s.h.snapshot.courses.recoveryBlocked)
    }

    /// The course's folder is renamed while the sheet reads it: the sheet starts again instead of waiting for ever.
    @Test func aRenameUnderTheModuleSheetReadsItAgain() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        let h = s.h
        let gate = PlainGate()
        let (started, continuation) = AsyncStream.makeStream(of: Void.self)
        s.folders.set { $0.beforeModuleRules = { continuation.yield(); await gate.wait() } }
        await h.run(.openModuleFolders(courseID: 1))
        for await _ in started { break }
        await h.run(.renameCourseFolder(id: 1, name: "Nuova"))
        await h.until { $0.courses.courses.first { $0.id == 1 }?.folder == "Nuova" && $0.courses.renamingCourseID == nil }
        gate.open()
        await s.modulesSettled()
        #expect(s.modules?.rows.map(\.moduleID) == [110] && s.modules?.problem == nil)

        // A plan made for the old folder is not carried out, and the sheet says why.
        await h.run(.previewModuleFolder(moduleID: 110, folder: "Appunti"))
        await s.modulesSettled()
        let plan = try #require(s.modules?.plan)
        await h.run(.renameCourseFolder(id: 1, name: "Altra"))
        await h.until { $0.courses.courses.first { $0.id == 1 }?.folder == "Altra" && $0.courses.renamingCourseID == nil }
        await h.run(.applyModuleFolder(planID: plan.id))
        await s.modulesSettled()
        #expect(s.modules?.plan == nil && s.modules?.problem == ModulePathMigrationError.planChanged.bilingualMessage)
        #expect(FileManager.default.fileExists(atPath: h.install.root.appendingPathComponent("Altra/Lezioni/Dispense/file0.txt").path))
    }

    /// Shutdown waits for the change, not for Moodle's list after it.
    @Test func shutdownDuringAModuleChangeReadsNothingAfterIt() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        let h = s.h
        await h.run(.openModuleFolders(courseID: 1))
        await s.modulesSettled()
        await h.run(.previewModuleFolder(moduleID: 110, folder: "Appunti"))
        await s.modulesSettled()
        s.folders.set {
            $0.applyModule = {
                let serial = await h.engine.moduleFoldersRuntime.serial
                #expect(h.engine.submit(.shutdown) == .ok)
                for _ in 0..<100_000 where await h.engine.moduleFoldersRuntime.serial == serial { await Task.yield() }
            }
            $0.beforeModuleRules = { Issue.record("Moodle was asked for the modules during shutdown") }
        }
        await h.run(.applyModuleFolder(planID: try #require(s.modules?.plan?.id)))
        await h.until { $0.isShutDown }
        #expect(Set(s.files.keys) == ["Appunti/file0.txt", "Appunti/file1.txt"])
    }

    /// Closing the sheet or signing out never cuts a change short.
    @Test func aModuleChangeOutlivesItsSheet() async throws {
        let s = try await Synced.make()
        defer { s.remove() }
        await s.h.run(.openModuleFolders(courseID: 1))
        await s.modulesSettled()
        await s.h.run(.previewModuleFolder(moduleID: 110, folder: "Appunti"))
        await s.modulesSettled()
        let h = s.h
        s.folders.set { $0.applyModule = { #expect(await s.runApart(.signOut) == .ok) } }
        await h.run(.applyModuleFolder(planID: try #require(s.modules?.plan?.id)))
        await h.engine.moduleFoldersRuntime.task?.value
        #expect(s.modules == nil && Set(s.files.keys) == ["Appunti/file0.txt", "Appunti/file1.txt"])
        #expect(h.snapshot.account.state == .notConnected)
    }
}
