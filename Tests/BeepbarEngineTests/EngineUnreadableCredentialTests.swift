import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// A stored credential that cannot be read is not an absent one (#464): nothing is recorded or deleted
/// over it, and the next launch that can read it goes on as if this one never happened.
@Suite(.timeLimit(.minutes(1)))
struct EngineUnreadableCredentialTests {
    private typealias Install = EngineCoursesTests.Install
    private let engines = EngineCoursesTests()

    private func start(_ install: Install) async -> (BeepbarEngine, EventRecorder) {
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        install.api.answer("B", .success([remoteCourse(1, "Analisi")]))
        var platform = install.platform(withAccess: true)
        platform.syncRunner = { _ in FakeSyncRunner() }
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await engines.askForSavedCourses(engine, recorder)
        return (engine, recorder)
    }

    private func barrier(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        let waits = engine.snapshot().waitsCompleted
        #expect(engine.submit(.wait(until: .distantPast)) == .ok)
        await engines.until(engine, recorder) { $0.waitsCompleted > waits }
    }

    private func refresh(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        await engines.refreshed(engine, recorder)
        await engine.courseRuntime.rootTask?.value
    }

    private func legacy(_ install: Install) -> LegacyRootRecord? {
        guard case .data(let data)? = install.fakes.settings.value(EngineSettings.Key.legacyRootRecord) else { return nil }
        return try? JSONDecoder().decode(LegacyRootRecord.self, from: data)
    }

    private func signIn(_ engine: BeepbarEngine, _ recorder: EventRecorder, _ install: Install, _ token: String) async throws {
        install.fakes.validator.answer(token, .success(FakeAccountValidator.info(userID: 1)))
        let url = try #require(URL(string: "moodlemobile://token=" + Data("x:::\(token):::y".utf8).base64EncodedString()))
        #expect(engine.submit(.completeLogin(callbackURL: url, cookies: [])) == .ok)
        await engines.until(engine, recorder) { $0.account.state == .connected }
        await barrier(engine, recorder)
        await engine.courseRuntime.rootTask?.value
    }

    @Test func anUnreadableFirstLaunchLeavesTheUpgradeForTheNextOne() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        install.fakes.credentials.failLoads(with: .write)

        let (engine, recorder) = await start(install)
        #expect(engine.snapshot().account.state == .notConnected)
        #expect(engine.snapshot().sync.phase == .failed(.credentialUnavailable))
        #expect(engine.submit(.startSync(.all)) == .notSignedIn)
        #expect(engine.submit(.updateSettings([.language(.english)])) == .ok)
        await barrier(engine, recorder)
        #expect(engine.snapshot().sync.phase == .failed(.credentialUnavailable), "a later publish hid the problem")
        #expect(legacy(install) == nil)
        #expect(FileManager.default.fileExists(atPath: install.file.path))

        install.fakes.credentials.failLoads(with: nil)
        let (next, nextRecorder) = await start(install)
        #expect(next.snapshot().account.state == .connected)
        await refresh(next, nextRecorder)
        #expect(next.snapshot().root.state == .authorized)
        #expect(next.snapshot().root.confirmation == nil)
    }

    @Test func anUnreadableLaterLaunchKeepsTheSavedListAndTheRecords() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        _ = await start(install)
        let recorded = legacy(install)
        #expect(recorded?.fingerprint != nil)

        install.fakes.credentials.failLoads(with: .write)
        let (engine, _) = await start(install)
        #expect(engine.snapshot().courses.courses.isEmpty)
        #expect(FileManager.default.fileExists(atPath: install.file.path))
        #expect(legacy(install) == recorded)

        install.fakes.credentials.failLoads(with: nil)
        let (next, _) = await start(install)
        #expect(next.snapshot().courses.courses.map(\.id) == [1])
    }

    @Test(arguments: [nil, CredentialStoreError.corrupt])
    func noCredentialStillMeansSignedOut(failure: CredentialStoreError?) async throws {
        let install = try await Install.make(token: failure == nil ? nil : "A", owned: false)
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        install.fakes.credentials.failLoads(with: failure)
        let (engine, _) = await start(install)
        #expect(engine.snapshot().account.state == .notConnected)
        #expect(engine.snapshot().sync.phase == .loginRequired)
        #expect(legacy(install) != nil && legacy(install)?.fingerprint == nil)
        #expect(!FileManager.default.fileExists(atPath: install.file.path))
    }

    private func verify(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        #expect(engine.submit(.verifyCredential) == .ok)
        await barrier(engine, recorder)
    }

    @Test func retryRestoresTheAccountOnceTheCredentialIsReadable() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        install.fakes.credentials.failLoads(with: .write)
        let (engine, recorder) = await start(install)

        await verify(engine, recorder)
        #expect(engine.snapshot().account.credentialCheck == .failed(nil))
        #expect(engine.snapshot().account.credentialUnreadable)
        #expect(engine.snapshot().sync.phase == .failed(.credentialUnavailable))
        #expect(legacy(install) == nil)
        #expect(FileManager.default.fileExists(atPath: install.file.path))

        install.fakes.credentials.failLoads(with: nil)
        install.fakes.validator.answer("A", .success(FakeAccountValidator.info(userID: 1)))
        #expect(engine.submit(.verifyCredential) == .ok)
        await engines.until(engine, recorder) { $0.account.credentialCheck == .verified && $0.root.state == .authorized }
        await barrier(engine, recorder)
        #expect(engine.snapshot().account.state == .connected)
        #expect(!engine.snapshot().account.credentialUnreadable)
        #expect(engine.snapshot().account.accountEpoch == 0)
        #expect(engine.snapshot().root.confirmation == nil)
        // The record written now bound the folder without asking, and is retired once it has its owner.
        #expect(try await install.database.rootOwner(id: install.rootID) != nil)
        #expect(legacy(install) != nil && legacy(install)?.fingerprint == nil)
    }

    @Test(arguments: [CredentialStoreError.absent, .corrupt])
    func retryFindingNoUsableCredentialIsSignedOut(failure: CredentialStoreError) async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        install.fakes.credentials.failLoads(with: .write)
        let (engine, recorder) = await start(install)

        install.fakes.credentials.failLoads(with: failure)
        await verify(engine, recorder)
        #expect(engine.snapshot().account.state == .notConnected)
        #expect(!engine.snapshot().account.credentialUnreadable)
        #expect(engine.snapshot().sync.phase == .loginRequired)
        #expect(legacy(install) != nil && legacy(install)?.fingerprint == nil)
        #expect(engine.submit(.verifyCredential) == .notSignedIn)
    }

    /// A sign-in works over an unreadable credential, and like any later sign-in it never binds the
    /// folder by itself, at this launch or the next.
    @Test func signingInOverAnUnreadableCredentialAsksAboutTheFolder() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        install.fakes.credentials.failLoads(with: .write)
        let (engine, recorder) = await start(install)
        install.fakes.credentials.failLoads(with: nil)
        try await signIn(engine, recorder, install, "B")
        #expect(engine.snapshot().sync.phase == .readyUnchecked, "the old problem stayed on screen")
        #expect(engine.snapshot().root.confirmation != nil)
        #expect(legacy(install) != nil && legacy(install)?.fingerprint == nil)

        let (next, nextRecorder) = await start(install)
        await refresh(next, nextRecorder)
        #expect(next.snapshot().root.state != .authorized)
        #expect(next.snapshot().root.confirmation != nil)
    }

    /// The token is still stored: another university would be sent it at the next read (#823).
    @Test func theUniversityStaysWhileTheCredentialCannotBeRead() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.fakes.credentials.failLoads(with: .write)
        let (engine, recorder) = await start(install)

        #expect(engine.submit(.updateSettings([.moodleSite("unipd-stem")])) == .state)
        #expect(engine.submit(.updateSettings([.moodleSite(nil)])) == .ok, "the same university is no change")
        await barrier(engine, recorder)
        #expect(MoodleSite.site(id: engine.snapshot().settings.moodleSite).id == MoodleSite.site(id: nil).id)
    }

    @Test func signingOutIsTheWayOutOfAnUnreadableCredential() async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        // A launch that read the token has recorded it as the one the folder binds to by itself.
        _ = await start(install)
        #expect(legacy(install)?.fingerprint != nil)
        install.fakes.credentials.failLoads(with: .write)
        let (engine, recorder) = await start(install)

        #expect(engine.submit(.signOut) == .ok)
        await engines.until(engine, recorder) { !$0.account.credentialUnreadable }
        #expect(install.fakes.credentials.stored == nil)
        #expect(engine.snapshot().sync.phase == .loginRequired)
        #expect(legacy(install) != nil && legacy(install)?.fingerprint == nil)
        #expect(engine.submit(.updateSettings([.moodleSite("unipd-stem")])) == .ok)
        await barrier(engine, recorder)
        #expect(engine.snapshot().settings.moodleSite == "unipd-stem")
    }
}
