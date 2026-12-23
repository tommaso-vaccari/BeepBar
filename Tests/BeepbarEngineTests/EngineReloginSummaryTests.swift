import BeepbarCore
import Foundation
import Testing
@testable import BeepbarEngine

/// The first sign-in after a relaunch holds no account id: who the saved sync result belongs to comes
/// from what is on disk (#464).
@Suite(.timeLimit(.minutes(1))) struct EngineReloginSummaryTests {
    private typealias Install = EngineCoursesTests.Install

    private static let site = MoodleSite.site(id: nil).id

    private struct Relaunch {
        let install: Install
        let engine: BeepbarEngine
        let recorder: EventRecorder

        var summaryKey: String { EngineSettings.Key.lastSuccessfulSummaryPrefix + install.rootID.uuidString }
        var savedResult: SettingValue? { install.fakes.settings.value(summaryKey) }

        func signIn(_ token: String, user: Int) async {
            install.fakes.validator.answer(token, .success(FakeAccountValidator.info(userID: user)))
            let epoch = engine.snapshot().account.accountEpoch
            #expect(engine.submit(.completeLogin(callbackURL: callback(token), cookies: [])) == .ok)
            while engine.snapshot().account.accountEpoch == epoch, !Task.isCancelled {
                await recorder.waitForGeneration(engine.snapshot().generation + 1)
            }
        }
    }

    /// A launch with a saved result on disk and no validation yet.
    private func relaunch(_ install: Install, prior: Int64? = nil, priorSite: String = site) async -> Relaunch {
        var platform = install.platform(withAccess: true)
        platform.syncRunner = { _ in FakeSyncRunner() }
        if let prior {
            let account = PriorAccount(siteID: priorSite, accountID: prior)
            platform.priorAccount = { account }
        }
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await engine.settleLaunch()
        let relaunch = Relaunch(install: install, engine: engine, recorder: recorder)
        install.fakes.settings.set(.data(Data([1])), for: relaunch.summaryKey)
        return relaunch
    }

    /// What an earlier run of this version left after validating `user` with the stored token "A".
    private func recordValidated(_ install: Install, user: Int64, token: String = "A") throws {
        let record = VerifiedIdentityRecord(
            siteID: Self.site, userID: user,
            fingerprint: CourseListSnapshot.credentialFingerprint(token: token, siteID: Self.site))
        install.fakes.settings.set(.data(try JSONEncoder().encode(record)), for: EngineSettings.Key.verifiedIdentity)
    }

    @Test func theSameAccountAsTheLastValidationKeepsTheSavedResult() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try recordValidated(install, user: 1)
        let app = await relaunch(install)
        await app.signIn("B", user: 1)
        #expect(app.savedResult == .data(Data([1])))
        #expect(await app.engine.lastSignInKeptSavedResults)
    }

    @Test func anotherAccountThanTheLastValidationClearsIt() async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try recordValidated(install, user: 1)
        // What 4.0.x accepted earlier is older than the validation and does not count.
        let app = await relaunch(install, prior: 2)
        await app.signIn("B", user: 2)
        #expect(app.savedResult == nil)
        #expect(await !app.engine.lastSignInKeptSavedResults)
    }

    /// An install from 4.0.x holds no validation of this version (`owned: false`).
    @Test(arguments: [(Int64(1), true), (Int64(2), false)])
    func anUpgradeComparesWithTheAccount4xAccepted(prior: Int64, kept: Bool) async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        let app = await relaunch(install, prior: prior)
        await app.signIn("B", user: 1)
        #expect((app.savedResult != nil) == kept)
    }

    /// 4.0.x stored another token since the validation (a rollback): its own record counts.
    @Test(arguments: [(1, false), (2, true)])
    func aTokenStoredSinceTheValidationIsJudgedByWhat4xAccepted(user: Int, kept: Bool) async throws {
        let install = try await Install.make()
        defer { install.remove() }
        try recordValidated(install, user: 1, token: "before-the-rollback")
        let app = await relaunch(install, prior: 2)
        await app.signIn("B", user: user)
        #expect((app.savedResult != nil) == kept)
    }

    /// With the stored token gone nothing ties what 4.0.x accepted to the results saved since.
    @Test func aValidationWithoutItsTokenClearsTheSavedResult() async throws {
        let install = try await Install.make(token: nil)
        defer { install.remove() }
        try recordValidated(install, user: 2)
        let app = await relaunch(install, prior: 1)
        await app.signIn("B", user: 1)
        #expect(app.savedResult == nil)
    }

    @Test(arguments: [false, true])
    func withNothingOnDiskForThisSiteTheSavedResultIsCleared(otherSite: Bool) async throws {
        let install = try await Install.make(owned: false)
        defer { install.remove() }
        let app = await relaunch(install, prior: otherSite ? 1 : nil, priorSite: "another-site")
        await app.signIn("B", user: 1)
        #expect(app.savedResult == nil)
    }
}

private func callback(_ token: String) -> URL {
    URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
}
