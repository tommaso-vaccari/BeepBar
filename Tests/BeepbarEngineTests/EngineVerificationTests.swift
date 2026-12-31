import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// `.verifyCredential` (#464): asking Moodle about the stored token again, without a new sign-in.
@Suite(.timeLimit(.minutes(1)))
struct EngineVerificationTests {
    private typealias Install = EngineCoursesTests.Install
    private let engines = EngineCoursesTests()

    private struct App {
        let install: Install
        let engine: BeepbarEngine
        let recorder: EventRecorder
    }

    /// Signed in with token "A" of user 1, the list confirmed and the folder authorized.
    private func start(_ install: Install) async -> App {
        install.fakes.validator.answer("A", .success(FakeAccountValidator.info(userID: 1)))
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await engines.launch(install, withAccess: true)
        return App(install: install, engine: engine, recorder: recorder)
    }

    private func refresh(_ app: App) async {
        await engines.refreshed(app.engine, app.recorder)
        await app.engine.courseRuntime.rootTask?.value
        await app.engine.awaitScopeWrites()
    }

    private func verify(_ app: App) async {
        #expect(app.engine.submit(.verifyCredential) == .ok)
        await engines.until(app.engine, app.recorder) {
            $0.account.credentialCheck != nil && $0.account.credentialCheck != .running
        }
    }

    private func expire(_ app: App) async {
        let epoch = app.engine.snapshot().account.accountEpoch
        #expect(app.engine.submit(.expireCredential(epoch: epoch)) == .ok)
        await engines.until(app.engine, app.recorder) { $0.account.state == .expired }
    }

    private func held(_ app: App) async {
        app.install.fakes.validator.answer("A", .success(FakeAccountValidator.info(userID: 1)), hold: true)
        #expect(app.engine.submit(.verifyCredential) == .ok)
        for await token in app.install.fakes.validator.started where token == "A" { break }
        // The request can start before the snapshot that says so is published.
        await engines.until(app.engine, app.recorder) { $0.account.credentialCheck == .running }
    }

    private func signIn(_ app: App, _ token: String) throws {
        let url = try #require(URL(string: "moodlemobile://token=" + Data("x:::\(token):::y".utf8).base64EncodedString()))
        #expect(app.engine.submit(.completeLogin(callbackURL: url, cookies: [])) == .ok)
    }

    @Test func anExpiredAccountIsConnectedAgainAndALaterExpiryIsSavedAgain() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        await expire(app)
        #expect(app.engine.snapshot().settings.credentialExpired)
        let epoch = app.engine.snapshot().account.accountEpoch

        await verify(app)

        let account = app.engine.snapshot().account
        #expect(account.credentialCheck == .verified)
        #expect(account.state == .connected)
        #expect(account.accountEpoch == epoch)
        #expect(account.userID == 1)
        #expect(!app.engine.snapshot().settings.credentialExpired)
        #expect(app.engine.snapshot().root.state == .authorized)
        #expect(app.engine.snapshot().courses.courses.count == 2)
        #expect(install.fakes.credentials.saves == 0)

        await expire(app)
        #expect(app.engine.snapshot().settings.credentialExpired)
    }

    /// The expiry was recorded in an earlier launch: nothing in memory names the account.
    @Test func anExpiryOfAnEarlierLaunchIsLifted() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.fakes.settings.set(.bool(true), for: EngineSettings.Key.credentialExpired)
        let app = await start(install)
        #expect(app.engine.snapshot().account.state == .expired)

        await verify(app)
        await engines.until(app.engine, app.recorder) { $0.root.state == .authorized }

        #expect(app.engine.snapshot().account.state == .connected)
        #expect(!app.engine.snapshot().settings.credentialExpired)
    }

    @Test func aRejectedTokenExpiresTheAccount() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        install.fakes.validator.answer("A", .failure(WeBeepAPIError.invalidToken))

        await verify(app)

        #expect(app.engine.snapshot().account.state == .expired)
        #expect(app.engine.snapshot().account.credentialCheck == .failed(.invalidToken))
        #expect(app.engine.snapshot().settings.credentialExpired)
    }

    @Test func anUnreachablePlatformChangesNothing() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        await expire(app)
        install.fakes.validator.answer("A", .failure(WeBeepAPIError.network(.timedOut)))

        await verify(app)

        #expect(app.engine.snapshot().account.state == .expired)
        #expect(app.engine.snapshot().account.credentialCheck == .failed(.network(.timedOut)))
        #expect(app.engine.snapshot().settings.credentialExpired)
        #expect(app.engine.snapshot().courses.courses.count == 2)
    }

    /// The token was replaced behind the engine: what was on screen belongs to someone else.
    @Test(arguments: [true, false])
    func anotherUsersTokenIsAnAccountChange(_ inThisLaunch: Bool) async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        if inThisLaunch { await refresh(app) }
        let epoch = app.engine.snapshot().account.accountEpoch
        install.fakes.validator.answer("A", .success(FakeAccountValidator.info(userID: 2)))

        await verify(app)
        await engines.until(app.engine, app.recorder) { $0.root.state == .differentOwner }

        let account = app.engine.snapshot().account
        #expect(account.accountEpoch == epoch + 1)
        #expect(account.userID == 2)
        #expect(account.state == .connected)
        #expect(app.engine.snapshot().courses.courses.isEmpty)
        #expect(app.engine.snapshot().courses.freshness == .unknown)
        #expect(install.fakes.credentials.stored == "A")
    }

    @Test func anAnswerAfterASignOutIsDropped() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        await held(app)

        #expect(app.engine.submit(.signOut) == .ok)
        await engines.until(app.engine, app.recorder) { $0.account.state == .notConnected }
        install.fakes.validator.release("A")
        await engines.staleMessage(install, "stale credential check discarded")

        #expect(app.engine.snapshot().account.state == .notConnected)
        #expect(app.engine.snapshot().account.credentialCheck == nil)
        #expect(app.engine.snapshot().account.userID == nil)
        #expect(install.fakes.settings.value(EngineSettings.Key.verifiedIdentity) == nil)
    }

    @Test func anAnswerAfterANewSignInIsDropped() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        await held(app)
        install.fakes.validator.answer("B", .success(FakeAccountValidator.info(userID: 1)))
        install.api.answer("B", .success([remoteCourse(1, "Analisi")]))

        try signIn(app, "B")
        await engines.until(app.engine, app.recorder) { $0.signIn.succeeded == 1 }
        let epoch = app.engine.snapshot().account.accountEpoch
        install.fakes.validator.release("A")
        await engines.staleMessage(install, "stale credential check discarded")

        #expect(app.engine.snapshot().account.accountEpoch == epoch)
        #expect(app.engine.snapshot().account.credentialCheck == nil)
        #expect(install.fakes.credentials.stored == "B")
        let stored = install.fakes.settings.value(EngineSettings.Key.verifiedIdentity)
        guard case .data(let data) = stored else { Issue.record("no verified identity"); return }
        let verified = try JSONDecoder().decode(VerifiedIdentityRecord.self, from: data)
        #expect(verified.fingerprint == CourseListSnapshot.credentialFingerprint(token: "B", siteID: MoodleSite.site(id: nil).id))
    }

    /// The token is replaced behind the engine during the check: the answer about the old one neither
    /// names nor expires the account of the new one.
    @Test(arguments: [true, false])
    func anAnswerAboutATokenNoLongerStoredIsDropped(_ accepted: Bool) async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        let result: Result<WeBeepSiteInfo, any Error> = accepted
            ? .success(FakeAccountValidator.info(userID: 1)) : .failure(WeBeepAPIError.invalidToken)
        install.fakes.validator.answer("A", result, hold: true)
        #expect(app.engine.submit(.verifyCredential) == .ok)
        for await token in install.fakes.validator.started where token == "A" { break }
        install.fakes.validator.answer("B", .success(FakeAccountValidator.info(userID: 2)))
        install.api.answer("B", userID: 2, .success([remoteCourse(7, "Chimica")]))
        try install.fakes.credentials.save("B")
        #expect(app.engine.submit(.refreshCourses) == .ok)
        await engines.until(app.engine, app.recorder) { $0.root.state == .differentOwner }
        let userID = app.engine.snapshot().account.userID

        install.fakes.validator.release("A")
        await engines.staleMessage(install, "stale credential check discarded")

        let snapshot = app.engine.snapshot()
        #expect(snapshot.account.credentialCheck == nil)
        #expect(snapshot.account.state == .connected)
        #expect(snapshot.account.userID == userID)
        #expect(!snapshot.settings.credentialExpired)
        #expect(snapshot.root.state == .differentOwner)
    }

    /// Replaced and put back during the check: the answer holds, but the list on screen is the other user's.
    @Test func anAnswerAboutATokenPutBackIsAnAccountChange() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        let epoch = app.engine.snapshot().account.accountEpoch
        await held(app)
        install.fakes.validator.answer("B", .success(FakeAccountValidator.info(userID: 2)))
        install.api.answer("B", userID: 2, .success([remoteCourse(7, "Chimica")]))
        try install.fakes.credentials.save("B")
        #expect(app.engine.submit(.refreshCourses) == .ok)
        await engines.until(app.engine, app.recorder) { $0.root.state == .differentOwner && $0.courses.courses.map(\.id) == [7] }
        try install.fakes.credentials.save("A")

        install.fakes.validator.release("A")
        await engines.until(app.engine, app.recorder) { $0.account.credentialCheck == .verified && $0.root.state == .authorized }

        #expect(app.engine.snapshot().account.accountEpoch == epoch + 1)
        #expect(app.engine.snapshot().account.userID == 1)
        #expect(!app.engine.snapshot().courses.courses.contains { $0.id == 7 })
    }

    /// The list became visible while the sign-in was expired, so it could not load.
    @Test func aVisibleListLoadsOnceTheExpiryIsLifted() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        install.fakes.settings.set(.bool(true), for: EngineSettings.Key.credentialExpired)
        let app = await start(install)
        #expect(app.engine.submit(.setCourseListVisible(true)) == .ok)

        await verify(app)
        await engines.until(app.engine, app.recorder) { $0.courses.freshness == .current && !$0.courses.isLoading }
        #expect(app.engine.snapshot().courses.courses.count == 2)
        #expect(install.api.fetchCount == 1)

        // Held, so the second check is seen running before its answer is waited for.
        await held(app)
        install.fakes.validator.release("A")
        await engines.until(app.engine, app.recorder) { $0.account.credentialCheck == .verified }
        #expect(!app.engine.snapshot().courses.isLoading, "a current list was asked for again")
        #expect(install.api.fetchCount == 1)
    }

    @Test func aCheckIsRefusedWithoutAnAccountOrWhileOneRuns() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await held(app)
        #expect(app.engine.submit(.verifyCredential) == .busy)
        install.fakes.validator.release("A")
        await engines.until(app.engine, app.recorder) { $0.account.credentialCheck == .verified }

        #expect(app.engine.submit(.signOut) == .ok)
        await engines.until(app.engine, app.recorder) { $0.account.state == .notConnected }
        #expect(app.engine.submit(.verifyCredential) == .notSignedIn)
    }

    /// Another program holds the file, say: the account stays, and an older answer does not stand in for this one.
    @Test func aCredentialThatCannotBeReadNowFailsTheCheck() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        await refresh(app)
        await verify(app)
        #expect(app.engine.snapshot().account.credentialCheck == .verified)
        install.fakes.credentials.failLoads(with: .write)

        #expect(app.engine.submit(.verifyCredential) == .ok)
        await engines.until(app.engine, app.recorder) { $0.account.credentialCheck == .failed(nil) }

        #expect(app.engine.snapshot().account.state == .connected)
        install.fakes.credentials.failLoads(with: nil)
    }

    @Test func anUnreadableCredentialForgetsTheAccount() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        let app = await start(install)
        install.fakes.credentials.failLoads(with: .corrupt)

        #expect(app.engine.submit(.verifyCredential) == .ok)
        await engines.until(app.engine, app.recorder) { $0.account.state == .notConnected }

        #expect(app.engine.snapshot().account.credentialCheck == nil)
    }
}
