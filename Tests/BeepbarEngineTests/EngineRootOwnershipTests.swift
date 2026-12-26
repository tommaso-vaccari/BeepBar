import BeepbarCore
import Foundation
import Testing

@testable import BeepbarEngine

/// Root ownership (#581): the folder opens only for the account recorded as its owner.
@Suite(.timeLimit(.minutes(1)))
struct EngineRootOwnershipTests {
    // MARK: Fixtures

    private typealias Install = EngineCoursesTests.Install

    private struct App {
        let install: Install
        let engine: BeepbarEngine
        let runner: FakeSyncRunner
        let recorder: EventRecorder

        var snapshot: EngineSnapshot { engine.snapshot() }

        func until(_ condition: (EngineSnapshot) -> Bool) async {
            while true {
                let current = engine.snapshot()
                if condition(current) || Task.isCancelled { return }
                await recorder.waitForGeneration(current.generation + 1)
            }
        }

        /// Submits a command and returns once the actor has published for it.
        @discardableResult func run(_ command: EngineCommand) async -> EngineStatus {
            let before = snapshot.generation
            let status = engine.submit(command)
            if status == .ok { await until { $0.generation > before } }
            return status
        }

        func refresh() async {
            #expect(engine.submit(.refreshCourses) == .ok)
            await until { $0.courses.freshness == .current && !$0.courses.isLoading }
            await engine.settleCourseListIO()
        }

        func signIn(_ token: String, user: Int) async {
            install.answer(token, user: user)
            let epoch = snapshot.account.accountEpoch
            #expect(engine.submit(.completeLogin(callbackURL: callback(token), cookies: [])) == .ok)
            await until { $0.account.accountEpoch > epoch && $0.account.state == .connected && !$0.courses.isLoading }
            await engine.courseRuntime.rootTask?.value
            await engine.settleCourseListIO()
        }

        func signOut() async {
            #expect(engine.submit(.signOut) == .ok)
            await until { $0.account.state == .notConnected }
        }

        /// `.setRoot`, returning once the adoption is over.
        func choose(_ folder: URL) async {
            #expect(await run(.setRoot(folder.path)) == .ok)
            await engine.courseRuntime.rootTask?.value
        }
    }

    private func start(
        _ install: Install, runner: FakeSyncRunner = FakeSyncRunner(),
        configure: (inout EnginePlatform) -> Void = { _ in }
    ) async -> App {
        install.answer("A", user: 1)
        var platform = install.platform(withAccess: true)
        platform.syncRunner = { _ in runner }
        configure(&platform)
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await engine.settleLaunch()
        return App(install: install, engine: engine, runner: runner, recorder: recorder)
    }

    private func folder(_ name: String, files: [String] = []) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("EngineOwnership-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for file in files { try Data("local".utf8).write(to: url.appendingPathComponent(file)) }
        return url
    }

    private static let owner = SyncRootOwner(siteID: MoodleSite.site(id: nil).id, userID: 1)

    /// The database and the folder's files, byte for byte (the engine's own list cache aside).
    private func contents(_ root: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) where !path.hasPrefix("support") && !path.hasSuffix("-shm") {
            let url = root.appendingPathComponent(path)
            var isDirectory: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            result[path] = isDirectory.boolValue ? Data() : try Data(contentsOf: url)
        }
        return result
    }

    // MARK: Upgrade

    @Test func aSingleAccountUpgradeBindsWithoutAsking() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        let app = await start(install)
        #expect(app.snapshot.root.state == .unverified)
        #expect(try await install.database.rootOwner(id: install.rootID) == nil)
        await app.refresh()
        #expect(app.snapshot.root.state == .authorized && app.snapshot.root.confirmation == nil && app.snapshot.root.message == nil)
        #expect(try await install.database.rootOwner(id: install.rootID) == Self.owner)
        #expect(app.snapshot.courses.courses.first { $0.id == 1 }?.folder == "Analisi I")
    }

    /// No credential at the first launch: whoever signs in later must say the folder is theirs.
    @Test func anUpgradeWhileSignedOutAsksBeforeBinding() async throws {
        let install = try await Install.make(token: nil, owned: false)
        defer { install.remove() }
        let app = await start(install)
        await app.signIn("A", user: 1)
        #expect(app.snapshot.root.state == .needsConfirmation(.unownedRecords))
        #expect(try await install.database.rootOwner(id: install.rootID) == nil)
        #expect(app.engine.submit(.startSync(.all)) == .state)
    }

    /// What a host shows and sends for that question (#621): the answer in the prompt opens the folder.
    @Test func theAnswerInThePromptOpensTheFolder() async throws {
        let install = try await Install.make(token: nil, owned: false)
        defer { install.remove() }
        let app = await start(install)
        await app.signIn("A", user: 1)
        let prompt = try #require(RootPrompt(app.snapshot))
        #expect(prompt.menuLine != nil && prompt.opensByItself(declined: nil))
        let confirmation = try #require(prompt.confirmation)
        #expect(await app.run(.confirmRootOwnership(confirmation)) == .ok)
        await app.engine.courseRuntime.rootTask?.value
        #expect(app.snapshot.root.state == .authorized)
        #expect(RootPrompt(app.snapshot) == nil)
        #expect(try await install.database.rootOwner(id: install.rootID) == Self.owner)
    }

    /// Picking another folder withdraws the question; what the prompt then says to do brings it back (#621).
    @Test func pickingTheFolderAgainBringsAWithdrawnQuestionBack() async throws {
        let install = try await Install.make(token: nil, owned: false)
        defer { install.remove() }
        let app = await start(install)
        await app.signIn("A", user: 1)
        let path = try #require(app.snapshot.root.path)
        let refused = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)", isDirectory: true)
        await app.choose(refused)
        #expect(app.snapshot.root.confirmation == nil)
        #expect(RootPrompt(app.snapshot)?.actions == [.chooseFolder])
        await app.choose(URL(fileURLWithPath: path, isDirectory: true))
        #expect(RootPrompt(app.snapshot)?.confirmation != nil)
    }

    @Test func aLaterSignInNeverBindsByItself() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        install.fakes.settings.set(.bool(true), for: EngineSettings.Key.credentialExpired)
        let app = await start(install)
        await app.signIn("B", user: 1)
        #expect(app.snapshot.root.state == .needsConfirmation(.unownedRecords))
        #expect(try await install.database.rootOwner(id: install.rootID) == nil)
    }

    /// A sign-out drops the upgrade credential: even the same token no longer binds silently.
    @Test func signingOutBeforeValidationDropsTheSilentBinding() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        let app = await start(install)
        await app.signOut()
        await app.signIn("A", user: 1)
        #expect(app.snapshot.root.state == .needsConfirmation(.unownedRecords))
    }

    /// The process ends between validation and binding: the record is still there at the next launch.
    @Test func aBindingThatDidNotHappenIsRetriedAtTheNextLaunch() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        let first = await start(install) { $0.courseScopes = UnboundScopes(install.scopes) }
        #expect(first.engine.submit(.refreshCourses) == .ok)
        await first.until { $0.courses.freshness == .current }
        #expect(try await install.database.rootOwner(id: install.rootID) == nil)
        first.engine.requestShutdown()
        await first.until { $0.isShutDown }

        let second = await start(install)
        await second.refresh()
        #expect(second.snapshot.root.state == .authorized)
        #expect(try await install.database.rootOwner(id: install.rootID) == Self.owner)
    }

    // MARK: Contradicting evidence

    /// Another token was stored in between (a build without owners, another account): the sign-in of
    /// the upgrade no longer proves anything.
    @Test func aDifferentStoredSignInEndsTheSilentBinding() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        for token in ["A", "B"] {
            try install.fakes.credentials.save(token)
            let launch = await start(install)
            launch.engine.requestShutdown()
            await launch.until { $0.isShutDown }
        }
        try install.fakes.credentials.save("A")
        let app = await start(install)
        await app.refresh()
        #expect(app.snapshot.root.state == .needsConfirmation(.unownedRecords))
        #expect(try await install.database.rootOwner(id: install.rootID) == nil)
    }

    @Test func anotherAcceptedAccountRefusesTheUpgrade() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        let prior = PriorAccount(siteID: MoodleSite.site(id: nil).id, accountID: 2)
        let app = await start(install) { $0.priorAccount = { prior } }
        await app.refresh()
        #expect(app.snapshot.root.state == .conflictingEvidence && app.snapshot.root.confirmation == nil)
        #expect(try await install.database.rootOwner(id: install.rootID) == nil)
        #expect(app.engine.submit(.startSync(.all)) == .state)
        // Choosing the folder again does not get around it.
        await app.choose(install.root)
        #expect(app.snapshot.root.state == .conflictingEvidence)
        #expect(try await install.database.rootOwner(id: install.rootID) == nil)
    }

    /// Signed out at the update with the picker left on another university than the one 4.0.x had accepted:
    /// that account, not the picker, is the evidence about the folder (#823).
    @Test(arguments: [
        (accepted: true, user: 1, back: true), (accepted: true, user: 2, back: true),
        (accepted: true, user: 1, back: false), (accepted: false, user: 1, back: true),
    ])
    func theAcceptedAccountDecidesOverThePickerAtTheUpdate(accepted: Bool, user: Int, back: Bool) async throws {
        let install = try await Install.make(token: nil, owned: false)
        defer { install.remove() }
        install.fakes.settings.set(.string("unipd-stem"), for: EngineSettings.Key.moodleSite)
        let prior = accepted ? PriorAccount(siteID: MoodleSite.site(id: nil).id, accountID: 1) : nil
        let app = await start(install) { $0.priorAccount = { prior } }
        if back { #expect(await app.run(.updateSettings([.moodleSite(nil)])) == .ok) }
        await app.signIn("A", user: user)

        // Only its own account, at its own university, may still be asked.
        if accepted && user == 1 && back {
            #expect(app.snapshot.root.state == .needsConfirmation(.unownedRecords))
        } else {
            #expect(app.snapshot.root.state == .conflictingEvidence && app.snapshot.root.confirmation == nil)
        }
        #expect(try await install.database.rootOwner(id: install.rootID) == nil)
    }

    /// A match is not enough for an account that signed in after the upgrade.
    @Test func matchingEvidenceDoesNotBindALaterSignIn() async throws {
        let install = try await Install.make(token: nil, owned: false)
        defer { install.remove() }
        let prior = PriorAccount(siteID: MoodleSite.site(id: nil).id, accountID: 1)
        let app = await start(install) { $0.priorAccount = { prior } }
        await app.signIn("A", user: 1)
        #expect(app.snapshot.root.state == .needsConfirmation(.unownedRecords))
    }

    @Test func thePriorAccountFileIsReadOnlyAndStrict() throws {
        let directory = try folder("prior")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("materials-accepted-account-v1.json")
        #expect(PriorAccount.read(databaseDirectory: directory) == nil)
        let valid = Data(#"{"version":1,"siteID":"polimi","accountID":7}"#.utf8)
        try valid.write(to: file)
        #expect(PriorAccount.read(databaseDirectory: directory) == PriorAccount(siteID: "polimi", accountID: 7))
        #expect(try Data(contentsOf: file) == valid)
        for bad in [#"{"version":2,"siteID":"polimi","accountID":7}"#, "not json", #"{"version":1,"siteID":"polimi","accountID":0}"#] {
            try Data(bad.utf8).write(to: file)
            #expect(PriorAccount.read(databaseDirectory: directory) == nil)
        }
    }

    // MARK: Spellings of one folder

    /// The folder as the file system sees it decides, not the text of the path.
    @Test(arguments: ["case", "slash", "dot", "parentAlias"]) func anotherSpellingOfAFolderIsThatFolder(kind: String) async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let links = try folder("links")
        defer { try? FileManager.default.removeItem(at: links) }
        let path = install.root.path
        let alias: String
        switch kind {
        case "case":
            alias = install.root.deletingLastPathComponent().appendingPathComponent(install.root.lastPathComponent.uppercased()).path
            // A case-sensitive volume has two folders here.
            guard FileManager.default.fileExists(atPath: alias) else { return }
        case "slash": alias = path + "/"
        case "dot": alias = path + "/."
        default:
            let link = links.appendingPathComponent("parent")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: install.root.deletingLastPathComponent())
            alias = link.path + "/" + install.root.lastPathComponent
        }
        let app = await start(install)
        await app.refresh()
        await app.signOut()

        await app.signIn("B", user: 2)
        await app.refresh()
        await app.run(.setRoot(alias))
        await app.engine.courseRuntime.rootTask?.value
        #expect(app.snapshot.root.state == .differentOwner && app.snapshot.root.confirmation == nil)
        #expect(app.snapshot.settings.rootPath == path)
        #expect(try await install.database.rootID(canonicalPath: alias) == nil)
        #expect(app.engine.submit(.startSync(.all)) == .state)
        #expect(app.runner.requests.isEmpty)

        await app.signOut()
        await app.signIn("A2", user: 1)
        await app.refresh()
        await app.run(.setRoot(alias))
        await app.engine.courseRuntime.rootTask?.value
        #expect(app.snapshot.root.state == .authorized && app.snapshot.settings.rootPath == path)
        #expect(try await install.database.rootID(canonicalPath: alias) == nil)
    }

    /// Picked before the identity is validated, the alias is kept as picked and refused as such.
    @Test func anAliasPickedWhileSignedOutIsRefusedForAnotherUser() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await app.signOut()
        let alias = install.root.path + "/"
        await app.run(.setRoot(alias))
        await app.engine.courseRuntime.rootTask?.value
        await app.signIn("B", user: 2)
        await app.refresh()
        #expect(app.snapshot.root.state == .differentOwner)
        #expect(try await install.database.rootID(canonicalPath: alias) == nil)
        #expect(app.engine.submit(.startSync(.all)) == .state)
    }

    @Test(arguments: ["", "/", "/."]) func aSymbolicLinkIsRefusedBeforeAnyRecord(suffix: String) async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let target = try folder("target"), links = try folder("links")
        defer { for url in [target, links] { try? FileManager.default.removeItem(at: url) } }
        let link = links.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let app = await start(install)
        await app.refresh()
        await app.run(.setRoot(link.path + suffix))
        await app.engine.courseRuntime.rootTask?.value
        #expect(app.snapshot.settings.rootPath == install.root.path && app.snapshot.courses.rootError != nil)
        for path in [link.path, link.path + suffix, target.path] {
            #expect(try await install.database.rootID(canonicalPath: path) == nil)
        }
    }

    /// The settings name a record and a folder that do not belong together: neither is opened or bound.
    @Test(arguments: [true, false]) func aFolderAndARecordThatDoNotMatchAreRefused(owned: Bool) async throws {
        let install = try await Install.make(owned: owned)
        defer { install.remove() }
        let other = try folder("other", files: ["a.pdf"])
        defer { try? FileManager.default.removeItem(at: other) }
        install.fakes.settings.set(.string(other.path), for: EngineSettings.Key.rootPath)
        let app = await start(install)
        await app.refresh()
        #expect(app.snapshot.root.state == .unusable)
        #expect(app.engine.submit(.startSync(.all)) == .state)
        #expect(app.runner.requests.isEmpty)
        #expect(try await install.database.rootOwner(id: install.rootID) == (owned ? Self.owner : nil))
    }

    #if os(Windows)
    private static let recordedLinks = ["parent"]
    #else
    private static let recordedLinks = ["folder", "parent"]
    #endif

    /// 4.0.x could record a folder through a link. Picking the folder itself finds that record, under
    /// the same owner rules, and moves it to the real path. Windows keeps the recorded path, and never
    /// opens a folder that is itself a link, so no record can name one there.
    @Test(arguments: recordedLinks, [1, 2]) func aRecordMadeThroughALinkIsFoundByTheRealFolder(link: String, user: Int) async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let base = try folder("linked")
        defer { try? FileManager.default.removeItem(at: base) }
        let real = base.appendingPathComponent("real/sync", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try Data("local".utf8).write(to: real.appendingPathComponent("a.pdf"))
        let alias = base.appendingPathComponent("alias")
        let destination = link == "folder" ? real : real.deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: destination)
        let recorded = link == "folder" ? alias.path : alias.appendingPathComponent("sync").path
        let id = UUID()
        try await install.database.registerRoot(id: id, canonicalPath: recorded)
        _ = try await install.database.bindRoot(id: id, owner: try #require(Self.owner))

        let app = await start(install)
        await app.refresh()
        if user == 2 {
            await app.signOut()
            await app.signIn("B", user: 2)
        }
        await app.run(.setRoot(real.path))
        await app.engine.courseRuntime.rootTask?.value
        if user == 1 {
            #if os(Windows)
            let kept = recorded
            #else
            let kept = real.path
            #endif
            await app.until { $0.settings.rootPath == kept }
            #expect(app.snapshot.root.state == .authorized && app.snapshot.settings.rootID == id)
            #expect(try await install.database.rootID(canonicalPath: kept) == id)
        } else {
            #expect(app.snapshot.settings.rootPath == install.root.path && app.snapshot.courses.rootError != nil)
            #expect(try await install.database.rootID(canonicalPath: recorded) == id)
            #expect(try await install.database.rootID(canonicalPath: real.path) == nil)
        }
    }

    @Test func aLinkToARecordedFolderIsRefusedAndTheRecordStays() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let links = try folder("links")
        defer { try? FileManager.default.removeItem(at: links) }
        let link = links.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: install.root)
        let app = await start(install)
        await app.refresh()
        await app.run(.setRoot(link.path))
        await app.engine.courseRuntime.rootTask?.value
        #expect(app.snapshot.courses.rootError != nil && app.snapshot.settings.rootPath == install.root.path)
        #expect(try await install.database.rootID(canonicalPath: install.root.path) == install.rootID)
        #expect(try await install.database.rootID(canonicalPath: link.path) == nil)
    }

    // MARK: Another account

    @Test func anotherUserChangesNothingAndTheOwnerGetsEverythingBack() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try Data("mine".utf8).write(to: install.root.appendingPathComponent("notes.txt"))
        let app = await start(install)
        await app.refresh()
        #expect(app.snapshot.root.state == .authorized)
        await app.signOut()
        let before = try contents(install.root)

        await app.signIn("B", user: 2)
        await app.refresh()
        #expect(app.snapshot.root.state == .differentOwner && app.snapshot.root.message != nil)
        #expect(app.snapshot.courses.courses.count == 2)
        #expect(app.snapshot.choices == ChoicesSnapshot())
        #expect(app.snapshot.courses.courses.first { $0.id == 1 }?.folder != "Analisi I", "the owner's folder names were shown")
        #expect(app.engine.submit(.startSync(.all)) == .state)
        await app.run(.showMaterials(courseID: 1))
        #expect(app.snapshot.materials.files.isEmpty)
        #expect(app.engine.submit(.setCourseEnabled(id: 2, enabled: true)) == .ok)
        await app.choose(install.root)
        #expect(app.snapshot.root.state == .differentOwner)
        #expect(!app.snapshot.settings.enabledCourses.contains(2), "a course of a closed folder was changed")
        #expect(app.runner.requests.isEmpty && app.runner.recoverCount == 0 && app.runner.resolutions.isEmpty)
        await app.engine.awaitScopeWrites()
        #expect(try contents(install.root) == before)

        await app.signOut()
        await app.signIn("A2", user: 1)
        await app.refresh()
        #expect(app.snapshot.root.state == .authorized)
        #expect(app.snapshot.courses.courses.first { $0.id == 1 }?.folder == "Analisi I")
    }

    /// The same user id on another site is another account.
    @Test func theSameUserIDOnAnotherSiteIsRefused() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await app.signOut()
        await app.run(.updateSettings([.moodleSite("unipd-stem")]))
        await app.signIn("B", user: 1)
        #expect(app.snapshot.root.state == .differentOwner)
        let scopes = try await install.database.scopes(rootID: install.rootID)
        #expect(!scopes.isEmpty && !scopes.contains(where: \.enabled))
    }

    @Test func aSignInOfAnotherUserDuringARunDiscardsItAndClosesTheFolder() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let runner = FakeSyncRunner()
        let gate = PlainGate()
        runner.script { _, _ in await gate.wait(); return FakeSyncRunner.progress(added: 9) }
        let app = await start(install, runner: runner)
        await app.refresh()
        #expect(app.engine.submit(.startSync(.all)) == .ok)
        for await _ in runner.started { break }
        install.answer("B", user: 2)
        #expect(app.engine.submit(.completeLogin(callbackURL: callback("B"), cookies: [])) == .ok)
        await app.until { $0.root.state == .differentOwner }
        gate.open()
        await app.until { !$0.sync.isActive }
        #expect(app.snapshot.sync.summary == nil && app.snapshot.sync.recentRuns.isEmpty)
    }

    @Test func aSignInDuringAnAdoptionNeverOpensTheFolderForTheWrongAccount() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let other = try folder("other")
        defer { try? FileManager.default.removeItem(at: other) }
        let app = await start(install)
        await app.refresh()
        let gate = PlainGate()
        let (registered, continuation) = AsyncStream.makeStream(of: Void.self)
        install.scopes.afterAdopting { continuation.yield(); await gate.wait() }
        #expect(app.engine.submit(.setRoot(other.path)) == .ok)
        for await _ in registered { break }
        install.scopes.afterAdopting {}
        install.answer("B", user: 2)
        let epoch = app.snapshot.account.accountEpoch
        #expect(app.engine.submit(.completeLogin(callbackURL: callback("B"), cookies: [])) == .ok)
        await app.until { $0.account.accountEpoch > epoch }
        gate.open()
        await app.until { !$0.courses.isLoading && $0.root.state == .differentOwner }
        await app.engine.courseRuntime.rootTask?.value
        #expect(app.snapshot.root.state != .authorized)
        #expect(app.snapshot.settings.rootPath == install.root.path, "the folder of the previous account was adopted")
    }

    // MARK: Folders

    @Test func aNewEmptyFolderIsAdoptedSilently() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let empty = try folder("empty", files: [".DS_Store", "desktop.ini"])
        defer { try? FileManager.default.removeItem(at: empty) }
        let app = await start(install)
        await app.refresh()
        await app.choose(empty)
        #expect(app.snapshot.settings.rootPath == empty.path && app.snapshot.root.state == .authorized)
        let id = try #require(app.snapshot.settings.rootID)
        #expect(try await install.database.rootOwner(id: id) == Self.owner)
        #expect(try await install.database.rootOwner(id: install.rootID) == Self.owner)
    }

    @Test func aNonEmptyFolderNeedsTheConfirmationOnScreen() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let full = try folder("full", files: ["a.pdf"])
        defer { try? FileManager.default.removeItem(at: full) }
        let app = await start(install)
        await app.refresh()
        await app.choose(full)
        let first = try #require(app.snapshot.root.confirmation)
        #expect(first.reason == .folderNotEmpty && first.path == full.path && first.userID == 1)
        #expect(app.snapshot.settings.rootPath == install.root.path && app.snapshot.root.state == .authorized)
        #expect(try await install.database.rootID(canonicalPath: full.path) == nil)

        // Asked again, the earlier question is stale.
        await app.choose(full)
        let second = try #require(app.snapshot.root.confirmation)
        #expect(second != first)
        #expect(app.engine.submit(.confirmRootOwnership(first)) == .state)
        #expect(try await install.database.rootID(canonicalPath: full.path) == nil)

        await app.run(.confirmRootOwnership(second))
        await app.engine.courseRuntime.rootTask?.value
        #expect(app.snapshot.settings.rootPath == full.path && app.snapshot.root.state == .authorized)
        #expect(try Data(contentsOf: full.appendingPathComponent("a.pdf")) == Data("local".utf8))
    }

    @Test func aConfirmationFromBeforeASignInIsRefused() async throws {
        let install = try await Install.make(token: nil, owned: false)
        defer { install.remove() }
        let app = await start(install)
        await app.signIn("A", user: 1)
        let question = try #require(app.snapshot.root.confirmation)
        await app.signOut()
        #expect(app.engine.submit(.confirmRootOwnership(question)) == .state)
        await app.signIn("B", user: 2)
        #expect(app.engine.submit(.confirmRootOwnership(question)) == .state)
        #expect(try await install.database.rootOwner(id: install.rootID) == nil)
    }

    @Test func confirmingUnownedRecordsBindsThem() async throws {
        let install = try await Install.make(token: nil, owned: false)
        defer { install.remove() }
        let app = await start(install)
        await app.signIn("A", user: 1)
        await app.run(.confirmRootOwnership(try #require(app.snapshot.root.confirmation)))
        await app.until { $0.root.state == .authorized }
        #expect(try await install.database.rootOwner(id: install.rootID) == Self.owner)
        #expect(app.snapshot.settings.rootID == install.rootID)
    }

    @Test func aFolderThatCannotBeListedIsNotTakenForEmpty() throws {
        let parent = try folder("unlisted")
        defer { try? FileManager.default.removeItem(at: parent) }
        let file = parent.appendingPathComponent("file")
        try Data().write(to: file)
        #expect(!SyncDatabaseCourseScopes.isEmptyFolder(file.path))
        #expect(!SyncDatabaseCourseScopes.isEmptyFolder(parent.appendingPathComponent("missing").path))
    }

    #if !os(Windows) // POSIX permissions do not stop Windows from listing a folder.
    @Test func anUnreadableFolderIsNotTakenForEmpty() throws {
        let locked = try folder("locked")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: locked)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        #expect(!SyncDatabaseCourseScopes.isEmptyFolder(locked.path))
    }
    #endif

    // MARK: Signed out

    @Test func aFolderChosenWhileSignedOutIsAdoptedAtSignIn() async throws {
        let install = try await Install.make(token: nil)
        defer { install.remove() }
        let empty = try folder("later")
        defer { try? FileManager.default.removeItem(at: empty) }
        let app = await start(install)
        let before = try contents(install.root)
        await app.choose(empty)
        #expect(app.snapshot.settings.rootPath == empty.path && app.snapshot.settings.rootID == nil)
        #expect(app.snapshot.root.state == .unverified)
        #expect(try FileManager.default.contentsOfDirectory(atPath: empty.path).isEmpty)
        #expect(try contents(install.root) == before)
        await app.signIn("A", user: 1)
        #expect(app.snapshot.root.state == .authorized && app.snapshot.settings.rootID != nil)
    }

    /// Its drive or its cloud service changed meanwhile: only another folder helps, not another try.
    @Test func aFolderChosenWhileSignedOutAndRefusedAtSignInIsUnusable() async throws {
        let install = try await Install.make(token: nil)
        defer { install.remove() }
        let empty = try folder("later")
        defer { try? FileManager.default.removeItem(at: empty) }
        let app = await start(install)
        await app.choose(empty)
        install.access.refuse(empty.path, as: .cloud)
        await app.signIn("A", user: 1)
        #expect(app.snapshot.root.state == .unusable && app.snapshot.settings.rootID == nil)
    }

    /// Moodle has not confirmed the stored sign-in yet. The chosen folder is only remembered, and the
    /// status does not ask for a folder again, also after a restart; "Sync now" checks it (#581).
    @Test func aFolderChosenBeforeTheAccountIsConfirmedIsNotAskedForAgain() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let empty = try folder("unconfirmed")
        defer { try? FileManager.default.removeItem(at: empty) }
        let first = await start(install)
        await first.choose(empty)
        #expect(first.snapshot.settings.rootPath == empty.path && first.snapshot.settings.rootID == nil)
        #expect(first.snapshot.root.state == .unverified)
        #expect(first.snapshot.sync.phase == .readyUnchecked)

        let runner = FakeSyncRunner()
        let app = await start(install, runner: runner)
        #expect(app.snapshot.sync.phase == .readyUnchecked)
        #expect(await app.run(.startSync(.all)) == .ok)
        await app.until { !$0.sync.isActive && !$0.sync.recentRuns.isEmpty }
        #expect(app.snapshot.root.state == .authorized && app.snapshot.settings.rootID != nil)
        #expect(runner.requests.count == 1)
    }

    // MARK: Offline restart

    @Test func anOfflineRestartShowsFolderNamesOnlyForTheSameSignIn() async throws {
        for (token, names) in [("A", true), ("B", false)] {
            let install = try await Install.make(token: token)
            defer { install.remove() }
            try await install.save([remoteCourse(1, "Analisi")], token: token)
            let app = await start(install)
            await EngineCoursesTests().askForSavedCourses(app.engine, app.recorder)
            #expect((app.snapshot.courses.courses.first?.folder == "Analisi I") == names)
            #expect(app.snapshot.root.state == .unverified)
            #expect(app.engine.submit(.setCourseEnabled(id: 1, enabled: false)) == .ok)
            await app.until { $0.lastRejection == .state }
            #expect(app.snapshot.settings.enabledCourses == [1])
            #expect(app.runner.requests.isEmpty)
        }
    }

    // MARK: Confirming a folder that moved

    /// A 4.0.x folder apart from the database, with records and no owner, waiting for a confirmation.
    private func unconfirmed() async throws -> (app: App, install: Install, folder: URL, id: UUID) {
        let install = try await Install.make(token: nil, owned: false)
        let content = try folder("content", files: ["a.pdf"])
        let id = UUID()
        try await install.database.registerRoot(id: id, canonicalPath: content.path)
        try await install.database.upsertScope(SyncScope(rootID: id, courseID: 1, displayName: "Analisi", localFolder: "Mine", enabled: true))
        install.fakes.settings.set(.string(content.path), for: EngineSettings.Key.rootPath)
        install.fakes.settings.set(.string(id.uuidString), for: EngineSettings.Key.rootID)
        let app = await start(install)
        await app.signIn("A", user: 1)
        #expect(app.snapshot.root.state == .needsConfirmation(.unownedRecords))
        return (app, install, content, id)
    }

    private func confirm(_ app: App) async throws {
        #expect(await app.run(.confirmRootOwnership(try #require(app.snapshot.root.confirmation))) == .ok)
        await app.engine.courseRuntime.rootTask?.value
    }

    @Test func aFolderThatMovedCanStillBeConfirmedAndKeepsItsRecords() async throws {
        let (app, install, content, id) = try await unconfirmed()
        let moved = content.deletingLastPathComponent().appendingPathComponent(content.lastPathComponent + "-moved")
        defer { install.remove(); for url in [content, moved] { try? FileManager.default.removeItem(at: url) } }
        try FileManager.default.moveItem(at: content, to: moved)
        install.access.map(content.path, to: AccessibleRoot(path: moved.path))

        try await confirm(app)
        await app.until { $0.root.state == .authorized }
        #expect(app.snapshot.settings.rootPath == moved.path && app.snapshot.settings.rootID == id)
        #expect(try await install.database.rootID(canonicalPath: moved.path) == id)
        #expect(try await install.database.scopes(rootID: id).first?.localFolder == "Mine")
    }

    @Test func aFailedConfirmationCanBeRepeated() async throws {
        let (app, install, content, id) = try await unconfirmed()
        let elsewhere = try folder("elsewhere")
        defer { install.remove(); for url in [content, elsewhere] { try? FileManager.default.removeItem(at: url) } }
        install.access.map(content.path, to: AccessibleRoot(path: elsewhere.path))

        try await confirm(app)
        #expect(app.snapshot.courses.rootError != nil && app.snapshot.root.state == .needsConfirmation(.unownedRecords))
        #expect(try await install.database.rootOwner(id: id) == nil)
        #expect(try await install.database.rootID(canonicalPath: elsewhere.path) == nil, "a folder never shown was recorded")

        install.access.map(content.path, to: AccessibleRoot(path: content.path))
        try await confirm(app)
        await app.until { $0.root.state == .authorized }
        #expect(try await install.database.rootOwner(id: id) == Self.owner)
    }

    @Test func aFolderReplacedUnderTheQuestionIsAskedAboutAgain() async throws {
        let (app, install, content, id) = try await unconfirmed()
        let aside = content.deletingLastPathComponent().appendingPathComponent(content.lastPathComponent + "-aside")
        defer { install.remove(); for url in [content, aside] { try? FileManager.default.removeItem(at: url) } }
        let shown = try #require(app.snapshot.root.confirmation)
        try FileManager.default.moveItem(at: content, to: aside)
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)

        try await confirm(app)
        #expect(try await install.database.rootOwner(id: id) == nil, "a folder never shown was bound")
        let again = try #require(app.snapshot.root.confirmation)
        #expect(again != shown && again.path == content.path)
        try await confirm(app)
        await app.until { $0.root.state == .authorized }
        #expect(try await install.database.rootOwner(id: id) == Self.owner)
    }

    @Test func aConfirmationOvertakenByAnotherSignInBindsNothing() async throws {
        let (app, install, content, id) = try await unconfirmed()
        defer { install.remove(); try? FileManager.default.removeItem(at: content) }
        install.access.hold(content.path)
        #expect(await app.run(.confirmRootOwnership(try #require(app.snapshot.root.confirmation))) == .ok)
        install.answer("B", user: 2)
        #expect(app.engine.submit(.completeLogin(callbackURL: callback("B"), cookies: [])) == .ok)
        await app.until { $0.account.accountEpoch > 1 && $0.account.state == .connected }
        install.access.release(content.path)
        await app.engine.courseRuntime.rootTask?.value
        #expect(try await install.database.rootOwner(id: id) == nil)
        #expect(app.snapshot.root.state != .authorized)
    }

    // MARK: A database that cannot answer

    @Test func aFailedOwnerReadIsRetriedAtTheNextRefresh() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.scopes.failOwnershipReads(true)
        let app = await start(install)
        await app.refresh()
        #expect(app.snapshot.root.state != .authorized && app.snapshot.courses.rootError != nil)
        #expect(app.snapshot.courses.courses.first { $0.id == 1 }?.folder != "Analisi I")

        install.scopes.failOwnershipReads(false)
        #expect(app.engine.submit(.refreshCourses) == .ok)
        await app.until { $0.root.state == .authorized }
        #expect(app.snapshot.courses.rootError == nil)
        #expect(app.snapshot.courses.courses.first { $0.id == 1 }?.folder == "Analisi I")
    }

    @Test func aFailedClassificationOfAPendingFolderIsRetried() async throws {
        let install = try await Install.make(token: nil)
        defer { install.remove() }
        let empty = try folder("later")
        defer { try? FileManager.default.removeItem(at: empty) }
        let app = await start(install)
        await app.choose(empty)
        install.scopes.failOwnershipReads(true)
        await app.signIn("A", user: 1)
        await app.refresh()
        #expect(app.snapshot.root.state != .authorized && app.snapshot.settings.rootID == nil)

        install.scopes.failOwnershipReads(false)
        #expect(app.engine.submit(.refreshCourses) == .ok)
        await app.until { $0.root.state == .authorized }
        #expect(app.snapshot.settings.rootID != nil)
    }

    // MARK: An identity that changes under the work

    @Test func aTokenSwappedOutsideTheEngineReachesNoRun() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await app.refresh()
        #expect(app.snapshot.root.state == .authorized)
        install.answer("C", user: 2)
        try install.fakes.credentials.save("C")
        #expect(app.engine.submit(.startSync(.all)) == .ok)
        await app.until { $0.root.state != .authorized && !$0.sync.isActive }
        #expect(app.runner.requests.isEmpty)
        #expect(app.runner.prepareCount == 0, "the run outlived the identity it started under")
        #expect(app.snapshot.sync.recentRuns.isEmpty, "a superseded run records nothing")
    }

    @Test(arguments: [true, false]) func noOwnerIsWrittenForAnIdentityThatJustChanged(emptyFolder: Bool) async throws {
        // `true`: a new empty folder is being adopted. `false`: an upgrade is binding its own folder.
        let install = try await Install.make(owned: emptyFolder)
        defer { install.remove() }
        let empty = try folder("new")
        defer { try? FileManager.default.removeItem(at: empty) }
        let app = await start(install)
        install.answer("B", user: 2)
        let engine = app.engine, recorder = app.recorder
        install.scopes.beforeOwnerWrite {
            let epoch = engine.snapshot().account.accountEpoch
            _ = engine.submit(.completeLogin(callbackURL: callback("B"), cookies: []))
            while engine.snapshot().account.accountEpoch == epoch, !Task.isCancelled {
                await recorder.waitForGeneration(engine.snapshot().generation + 1)
            }
        }
        if emptyFolder {
            await app.refresh()
            await app.choose(empty)
            let id = try #require(try await install.database.rootID(canonicalPath: empty.path))
            #expect(try await install.database.rootOwner(id: id)?.userID == 2)
        } else {
            #expect(app.engine.submit(.refreshCourses) == .ok)
            await app.until { $0.account.accountEpoch > 0 && !$0.courses.isLoading }
            await app.engine.courseRuntime.rootTask?.value
            #expect(try await install.database.rootOwner(id: install.rootID) == nil)
        }
    }

    /// A question asked of one account is not shown to, or answered by, another.
    @Test func aQuestionIsGoneOnceAnotherAccountSignsIn() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let full = try folder("full", files: ["a.pdf"])
        defer { try? FileManager.default.removeItem(at: full) }
        let app = await start(install)
        await app.refresh()
        await app.choose(full)
        let question = try #require(app.snapshot.root.confirmation)
        await app.signIn("B", user: 2)
        #expect(app.snapshot.root.confirmation == nil)
        #expect(app.engine.submit(.confirmRootOwnership(question)) == .state)
    }

    // MARK: Closed folder

    @Test func aClosedFolderTakesNoFileCommand() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        let app = await start(install) { $0.materials = FakeMaterialsStore(files: [], undo: EngineMaterialsTests.renamed) }
        await EngineCoursesTests().askForSavedCourses(app.engine, app.recorder)
        #expect(!app.snapshot.courses.courses.isEmpty)
        #expect(app.snapshot.root.state == .unverified)
        // A folder not checked yet can at most be open for reading (`EngineReadOnlyFolderTests`): nothing changes in it.
        #expect(app.engine.submit(.changeMaterial(courseID: 1, id: "remote", .trash)) == .state)
        #expect(app.engine.submit(.undoMaterialChange) == .state)
    }

    @Test func anExcludedUpdateIsNotRecordedInAClosedFolder() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let update = ExcludedUpdate(remoteID: "r1", courseID: 1, fileName: "a.pdf", revision: "2")
        h.runner.script { _, _ in FakeSyncRunner.progress(excluded: [update]) }
        await h.runToEnd(ends: 1)
        h.engine.requestShutdown()
        // The next launch has not checked the folder yet.
        var platform = h.install.platform()
        let runner = h.runner
        platform.syncRunner = { _ in runner }
        let again = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        again.setObserver { recorder.record($0, $1) }
        await again.settleLaunch()
        #expect(again.submit(.acknowledgeNotifications(upToID: 1)) == .ok)
        while true {
            let current = again.snapshot()
            if current.lastRejection != nil || current.notifications.items.isEmpty || Task.isCancelled { break }
            await recorder.waitForGeneration(current.generation + 1)
        }
        #expect(again.snapshot().lastRejection == .io && again.snapshot().notifications.items.count == 1)
        #expect(h.runner.acknowledged.isEmpty)
        again.requestShutdown()
    }

    /// The saved list shows the folder's names only to the account the records belong to.
    @Test func aSavedListNeverShowsAnotherOwnersFolderNames() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        let owner = try #require(Self.owner)
        let other = try #require(SyncRootOwner(siteID: owner.siteID, userID: 2))
        _ = try await install.database.bindRoot(id: install.rootID, owner: other)
        let verified = VerifiedIdentityRecord(
            siteID: owner.siteID, userID: 1,
            fingerprint: CourseListSnapshot.credentialFingerprint(token: "A", siteID: owner.siteID))
        install.fakes.settings.set(.data(try JSONEncoder().encode(verified)), for: EngineSettings.Key.verifiedIdentity)
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        let app = await start(install)
        await EngineCoursesTests().askForSavedCourses(app.engine, app.recorder)
        #expect(!app.snapshot.courses.courses.isEmpty)
        #expect(app.snapshot.courses.courses.first?.folder != "Analisi I")
    }

    // MARK: Schedule

    /// A Data Saver pause waits for the network; closing the folder ends that wait too.
    @Test func closingTheFolderEndsADataSaverWait() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        network.update(reachable: true, constraint: .hotspot)
        await h.tick()
        await network.waitForWatchers(1)
        h.install.answer("B", user: 2)
        #expect(h.engine.submit(.completeLogin(callbackURL: callback("B"), cookies: [])) == .ok)
        await h.until { $0.root.state == .differentOwner }
        await network.waitForWatchers(0)
        #expect(!h.snapshot.sync.schedule.isWanted && h.snapshot.sync.schedule.pause == nil)
        network.update(reachable: true, constraint: .none)
        await h.run(.hostTick)
        #expect(h.runner.requests.isEmpty)
    }

    /// The launch's permission is for the launch's sign-in only.
    @Test func aSignInAfterLaunchArmsNothingUntilTheFolderIsChecked() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.fakes.settings.set(.bool(true), for: EngineSettings.Key.autoSync)
        let app = await start(install)
        #expect(app.snapshot.sync.schedule.isWanted)
        install.scopes.failOwnershipReads(true)
        await app.signIn("B", user: 2)
        #expect(app.snapshot.root.state == .unavailable(.databaseUnavailable))
        #expect(!app.snapshot.sync.schedule.isWanted && app.snapshot.sync.nextAutomaticRun == nil)
    }

    /// 4.0.2 keeps its schedule across a new sign-in. Here it does for a folder already seen to be
    /// this account's, and each run checks the owner again.
    @Test func aFolderThatCannotBeOpenedAfterANewSignInIsStillRetriedByTheSchedule() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.fakes.settings.set(.bool(true), for: EngineSettings.Key.autoSync)
        let app = await start(install)
        install.scopes.failRecovery(true)
        await app.refresh()
        await app.signIn("B", user: 1)
        #expect(app.snapshot.account.accountEpoch > 0)
        #expect(app.snapshot.root.state == .unavailable(.recoveryFailed))
        #expect(app.snapshot.sync.schedule.isWanted && app.snapshot.sync.nextAutomaticRun != nil)

        install.scopes.failOwnershipReads(true)
        await app.signIn("C", user: 2)
        #expect(app.snapshot.root.state == .unavailable(.databaseUnavailable))
        #expect(!app.snapshot.sync.schedule.isWanted && app.snapshot.sync.nextAutomaticRun == nil)
        install.scopes.failOwnershipReads(false)
        await app.refresh()
        #expect(app.snapshot.root.state == .differentOwner)
        #expect(!app.snapshot.sync.schedule.isWanted && app.runner.requests.isEmpty)
    }

    @Test func aRefusedFolderArmsNothing() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.fakes.settings.set(.bool(true), for: EngineSettings.Key.autoSync)
        let app = await start(install)
        #expect(app.snapshot.sync.schedule.isWanted, "the same sign-in as before keeps its schedule")
        await app.signOut()
        await app.signIn("B", user: 2)
        #expect(!app.snapshot.sync.schedule.isWanted && app.snapshot.sync.nextAutomaticRun == nil)
        await app.run(.hostTick)
        #expect(!app.snapshot.sync.isActive && app.runner.requests.isEmpty)
    }
}

private func callback(_ token: String) -> URL {
    URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
}

private extension EngineCoursesTests.Install {
    func answer(_ token: String, user: Int) {
        fakes.validator.answer(token, .success(FakeAccountValidator.info(userID: user)))
        api.answer(token, userID: user, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
    }
}

/// The process stops before the owner is written.
private final class UnboundScopes: CourseScopeStore, @unchecked Sendable {
    private let inner: any CourseScopeStore
    init(_ inner: any CourseScopeStore) { self.inner = inner }
    func adoptRoot(_ root: AccessibleRoot) async throws -> UUID { try await inner.adoptRoot(root) }
    func recoverRoot(rootID: UUID, rootPath: String) async throws -> Bool { try await inner.recoverRoot(rootID: rootID, rootPath: rootPath) }
    func scopes(rootID: UUID) async throws -> [SyncScope] { try await inner.scopes(rootID: rootID) }
    func upsertScope(_ scope: SyncScope) async throws { try await inner.upsertScope(scope) }
    func disableScopes(rootID: UUID) async throws { try await inner.disableScopes(rootID: rootID) }
    func renameFolder(rootPath: String, rootID: UUID, courseID: Int64, from: String, to: String) async throws {
        try await inner.renameFolder(rootPath: rootPath, rootID: rootID, courseID: courseID, from: from, to: to)
    }
    func hasPendingFolderRename(rootID: UUID) async -> Bool { await inner.hasPendingFolderRename(rootID: rootID) }
    func hasPendingRecovery(rootID: UUID) async throws -> Bool { try await inner.hasPendingRecovery(rootID: rootID) }
    func canonicalRoot(for root: AccessibleRoot) async throws -> AccessibleRoot { try await inner.canonicalRoot(for: root) }
    func classifyRoot(_ root: AccessibleRoot, owner: SyncRootOwner?) async throws -> SyncRootAccess {
        try await inner.classifyRoot(root, owner: owner)
    }
    func createOwnedRoot(
        _ root: AccessibleRoot, owner: SyncRootOwner, requireEmpty: Bool, stillValid: @Sendable () async -> Bool
    ) async throws -> UUID? {
        try await inner.createOwnedRoot(root, owner: owner, requireEmpty: requireEmpty, stillValid: stillValid)
    }
    func rootID(rootPath: String) async throws -> UUID? { try await inner.rootID(rootPath: rootPath) }
    func rootOwner(rootID: UUID) async throws -> SyncRootOwner? { try await inner.rootOwner(rootID: rootID) }
    func bindRoot(id: UUID, owner: SyncRootOwner, stillValid: @Sendable () async -> Bool) async throws -> SyncRootAccess? { nil }
}
