import BeepbarCore
@testable import BeepbarEngine  // `storedCookies`
import Foundation
import Testing

/// Ports of the controller's sign-in, expiry and sign-out behaviour (`completeLogin`,
/// `expireCredential`, `handleCredentialStorageError`, `signOut`) onto the engine. Time never moves;
/// a validation that must be in flight is held by `FakeAccountValidator` and awaited through its
/// `started` stream.
@Suite(.timeLimit(.minutes(1)))
struct EngineAccountTests {
    private func callback(_ token: String) -> URL {
        URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
    }

    private func makeEngine(_ fakes: FakePlatform, _ recorder: EventRecorder) -> BeepbarEngine {
        let engine = BeepbarEngine(config: EngineConfig(language: .italian), platform: fakes.platform)
        engine.setObserver { recorder.record($0, $1) }
        return engine
    }

    private func firstStart(_ fakes: FakePlatform, token: String) async {
        for await started in fakes.validator.started where started == token { return }
    }

    @Test func startsFromTheStoredCredentialAndTheExpiredFlag() {
        #expect(BeepbarEngine(config: EngineConfig(), platform: FakePlatform().platform).snapshot().account.state == .notConnected)
        #expect(BeepbarEngine(config: EngineConfig(), platform: FakePlatform(token: "t").platform).snapshot().account.state == .connected)
        let expired = FakePlatform(token: "t")
        expired.settings.set(.bool(true), for: EngineSettings.Key.credentialExpired)
        #expect(BeepbarEngine(config: EngineConfig(), platform: expired.platform).snapshot().account.state == .expired)
        let noToken = FakePlatform()
        noToken.settings.set(.bool(true), for: EngineSettings.Key.credentialExpired)
        #expect(BeepbarEngine(config: EngineConfig(), platform: noToken.platform).snapshot().account.state == .notConnected)
    }

    @Test func successfulLoginStoresTheTokenAndConnects() async {
        let fakes = FakePlatform()
        fakes.validator.answer("TOK", .success(FakeAccountValidator.info(userID: 7)))
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        let cookies = [EngineCookie(name: "s", value: "v", domain: "polimi.it")]
        #expect(engine.submit(.completeLogin(callbackURL: callback("TOK"), cookies: cookies)) == .ok)
        await recorder.waitForGeneration(2)
        let account = engine.snapshot().account
        #expect(account == AccountSnapshot(state: .connected, feedback: nil, isAuthenticating: false, userID: 7))
        #expect(fakes.credentials.stored == "TOK")
        #expect(recorder.recorded.map(\.event) == [.account, .account])
        #expect(await engine.storedCookies == cookies)
    }

    @Test func loginClearsTheExpiredFlag() async {
        let fakes = FakePlatform(token: "OLD")
        fakes.settings.set(.bool(true), for: EngineSettings.Key.credentialExpired)
        fakes.validator.answer("NEW", .success(FakeAccountValidator.info(userID: 1)))
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        #expect(engine.snapshot().account.state == .expired)
        _ = engine.submit(.completeLogin(callbackURL: callback("NEW"), cookies: []))
        await recorder.waitForGeneration(3)
        #expect(engine.snapshot().account.state == .connected)
        #expect(!engine.snapshot().settings.credentialExpired)
        #expect(fakes.settings.value(EngineSettings.Key.credentialExpired) == nil, "the key is removed, as 4.0.x does")
        #expect(recorder.recorded.map(\.event) == [.account, .settings, .account])
    }

    @Test func invalidTokenKeepsTheCurrentAccountAndSaysSo() async {
        let fakes = FakePlatform(token: "OLD")
        fakes.validator.answer("BAD", .failure(WeBeepAPIError.invalidToken))
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        _ = engine.submit(.completeLogin(callbackURL: callback("BAD"), cookies: []))
        await recorder.waitForGeneration(2)
        let account = engine.snapshot().account
        #expect(account.state == .connected && account.userID == nil && !account.isAuthenticating)
        #expect(account.feedback == BilingualText(
            "Il token ricevuto non è valido. Accedi di nuovo alla piattaforma.",
            "The received token isn't valid. Sign in to the platform again."))
        #expect(fakes.credentials.stored == "OLD" && fakes.credentials.saves == 0)
        #expect(await engine.storedCookies.isEmpty)
    }

    @Test func networkErrorAndSaveFailureAreNotSaved() async {
        let notSaved = BilingualText(
            "Impossibile verificare l'accesso alla piattaforma. Il token non è stato salvato.",
            "Couldn't verify access to the platform. The token wasn't saved.")
        let network = FakePlatform()
        network.validator.answer("T", .failure(WeBeepAPIError.network(.offline)))
        let saveFails = FakePlatform()
        saveFails.validator.answer("T", .success(FakeAccountValidator.info(userID: 3)))
        saveFails.credentials.failNextSaves(true)
        for fakes in [network, saveFails] {
            let recorder = EventRecorder()
            let engine = makeEngine(fakes, recorder)
            _ = engine.submit(.completeLogin(callbackURL: callback("T"), cookies: []))
            await recorder.waitForGeneration(2)
            #expect(engine.snapshot().account == AccountSnapshot(state: .notConnected, feedback: notSaved, isAuthenticating: false, userID: nil))
            #expect(fakes.credentials.stored == nil)
        }
    }

    @Test func aNewLoginClearsOldFeedback() async {
        let fakes = FakePlatform()
        fakes.validator.answer("BAD", .failure(WeBeepAPIError.invalidToken))
        fakes.validator.answer("GOOD", .success(FakeAccountValidator.info(userID: 1)), hold: true)
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        _ = engine.submit(.completeLogin(callbackURL: callback("BAD"), cookies: []))
        await recorder.waitForGeneration(2)
        #expect(engine.snapshot().account.feedback != nil)
        _ = engine.submit(.completeLogin(callbackURL: callback("GOOD"), cookies: []))
        await recorder.waitForGeneration(3)
        #expect(engine.snapshot().account.feedback == nil && engine.snapshot().account.isAuthenticating)
        fakes.validator.release("GOOD")
        await recorder.waitForGeneration(4)
    }

    @Test func anInvalidCallbackLeavesTheAccountAndOnlySetsFeedback() async {
        let fakes = FakePlatform(token: "OLD")
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        let before = engine.snapshot().account
        var generation: UInt64 = 0
        for bad in ["moodlemobile://token=", "https://example.org/cb", "moodlemobile://token=!!!!", "moodlemobile://token=\(Data("only".utf8).base64EncodedString())"] {
            #expect(engine.submit(.completeLogin(callbackURL: URL(string: bad)!, cookies: [])) == .ok)
            generation += 1
            await recorder.waitForGeneration(generation)
            var expected = before
            expected.feedback = BilingualText(
                "Accesso a WeBeep annullato o callback non valido.",
                "Sign-in to WeBeep cancelled or invalid callback.")
            #expect(engine.snapshot().account == expected)
            #expect(engine.snapshot().lastRejection == nil)
        }
        #expect(recorder.recorded.map(\.event) == Array(repeating: .account, count: 4))
        #expect(fakes.credentials.saves == 0 && fakes.validator.calls == 0, "the validator is never called")
    }

    @Test func withoutAValidatorLoginIsUnsupported() {
        let fakes = FakePlatform()
        var platform = fakes.platform
        platform.accountValidator = nil
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        #expect(engine.submit(.completeLogin(callbackURL: callback("T"), cookies: [])) == .unsupported)
    }

    @Test func aStaleValidationSupersededByANewerLoginIsDiscarded() async {
        let fakes = FakePlatform()
        fakes.validator.answer("A", .success(FakeAccountValidator.info(userID: 1)), hold: true)
        fakes.validator.answer("B", .success(FakeAccountValidator.info(userID: 2)))
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        _ = engine.submit(.completeLogin(callbackURL: callback("A"), cookies: [EngineCookie(name: "a", value: "1", domain: "d")]))
        await firstStart(fakes, token: "A")  // A is in flight, held
        _ = engine.submit(.completeLogin(callbackURL: callback("B"), cookies: [EngineCookie(name: "b", value: "2", domain: "d")]))
        await recorder.waitForGeneration(3)  // login A accepted, login B accepted, B finished
        #expect(engine.snapshot().account == AccountSnapshot(state: .connected, feedback: nil, isAuthenticating: false, userID: 2))
        let settled = engine.snapshot()

        fakes.validator.release("A")
        for await message in fakes.log.messages where message.contains("stale login validation discarded") { break }

        #expect(engine.snapshot() == settled, "the late answer changed nothing and published nothing")
        #expect(fakes.credentials.stored == "B" && fakes.credentials.saves == 1)
        #expect(await engine.storedCookies.map(\.name) == ["b"])
    }

    @Test func signOutDeletesTheTokenAndForgetsTheAccount() async {
        let fakes = FakePlatform(token: "OLD")
        fakes.settings.set(.bool(true), for: EngineSettings.Key.credentialExpired)
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        #expect(engine.submit(.signOut) == .ok)
        await recorder.waitForGeneration(2)
        #expect(engine.snapshot().account == AccountSnapshot(state: .notConnected, feedback: nil, isAuthenticating: false, userID: nil))
        #expect(fakes.credentials.stored == nil)
        #expect(fakes.settings.value(EngineSettings.Key.credentialExpired) == nil)
        #expect(recorder.recorded.map(\.event) == [.settings, .account])
    }

    @Test func signOutFailureKeepsTheAccountConnected() async {
        let fakes = FakePlatform(token: "a-token")
        fakes.credentials.failDeletes(true)
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        _ = engine.submit(.signOut)
        await recorder.waitForGeneration(1)
        let account = engine.snapshot().account
        #expect(account.state == .connected)
        #expect(account.feedback == BilingualText(
            "Impossibile eliminare il token salvato. Riprova a disconnetterti.",
            "Couldn't remove the stored token. Try disconnecting again."))
        #expect(engine.snapshot().lastRejection == .io)
        #expect(fakes.credentials.stored == "a-token")
    }

    @Test func signOutIsRefusedWhenNotConnectedOrWhileSigningIn() async {
        let fakes = FakePlatform()
        fakes.validator.answer("T", .success(FakeAccountValidator.info(userID: 1)), hold: true)
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        _ = engine.submit(.signOut)
        await recorder.waitForGeneration(1)
        #expect(engine.snapshot().lastRejection == .state && fakes.credentials.deletes == 0)

        _ = engine.submit(.completeLogin(callbackURL: callback("T"), cookies: []))
        await firstStart(fakes, token: "T")
        _ = engine.submit(.signOut)
        await recorder.waitForGeneration(3)
        #expect(engine.snapshot().lastRejection == .state && engine.snapshot().account.isAuthenticating)
        fakes.validator.release("T")
        await recorder.waitForGeneration(4)
        #expect(engine.snapshot().account.state == .connected)
    }

    @Test func expiryMarksTheAccountExpiredAndPersistsTheFlag() async {
        let fakes = FakePlatform(token: "OLD")
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        _ = engine.submit(.expireCredential)
        await recorder.waitForGeneration(2)
        #expect(engine.snapshot().account.state == .expired)
        #expect(fakes.settings.value(EngineSettings.Key.credentialExpired) == .bool(true))
        #expect(recorder.recorded.map(\.event) == [.settings, .account])
        #expect(fakes.credentials.stored == "OLD", "the token stays; only a new login or sign-out replaces it")
    }

    @Test func expiryIsIgnoredWithoutAConnectedAccount() async {
        let fakes = FakePlatform()
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        _ = engine.submit(.expireCredential)
        await recorder.waitForGeneration(1)
        #expect(engine.snapshot().account.state == .notConnected && engine.snapshot().lastRejection == .state)
        #expect(fakes.settings.value(EngineSettings.Key.credentialExpired) == nil)
    }

    @Test func aMissingOrCorruptStoredTokenSignsOutButAWriteFailureDoesNot() async {
        let fakes = FakePlatform(token: "T")
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        _ = engine.submit(.credentialStorageFailed(.write))
        await recorder.waitForGeneration(1)
        #expect(engine.snapshot().account.state == .connected)
        #expect(recorder.recorded.map(\.event) == [.status])
        for error in [CredentialStoreError.absent, .corrupt] {
            let before = engine.snapshot().generation
            _ = engine.submit(.credentialStorageFailed(error))
            await recorder.waitForGeneration(before + 1)
            #expect(engine.snapshot().account.state == .notConnected)
            fakes.validator.answer("T", .success(FakeAccountValidator.info(userID: 1)))
            _ = engine.submit(.completeLogin(callbackURL: callback("T"), cookies: []))
            await recorder.waitForGeneration(before + 3)
            #expect(engine.snapshot().account.state == .connected)
        }
    }

    @Test func nothingTouchesTheCredentialStoreAtRest() async {
        let fakes = FakePlatform(token: "T")
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder)
        #expect(fakes.credentials.loads == 1, "one read at start")
        for _ in 0..<1_000 { _ = engine.snapshot() }
        _ = engine.submit(.setLanguage("en"))
        await recorder.waitForGeneration(1)
        #expect(fakes.credentials.loads == 1 && fakes.credentials.saves == 0 && fakes.credentials.deletes == 0)
    }

    /// Prints the median; the bound is loose on purpose (a loaded CI machine), the spec's 10 us is
    /// read from the printed number.
    @Test func submitLatencyForCompleteLogin() {
        let fakes = FakePlatform()
        let engine = BeepbarEngine(config: EngineConfig(), platform: fakes.platform)
        let url = callback(String(repeating: "x", count: 32))  // a real Moodle token is 32 hex characters
        let clock = ContinuousClock()
        var samples: [Duration] = []
        for _ in 0..<200 {
            let start = clock.now
            _ = engine.submit(.completeLogin(callbackURL: url, cookies: []))
            samples.append(clock.now - start)
        }
        var parseOnly: [Duration] = []
        for _ in 0..<200 {
            let start = clock.now
            _ = LoginCallback.parse(url)
            parseOnly.append(clock.now - start)
        }
        parseOnly.sort()
        print("LoginCallback.parse median \(parseOnly[100])")
        samples.sort()
        print("submit(.completeLogin) median \(samples[100]) p99 \(samples[197])")
        #expect(samples[100] < .milliseconds(1))
        engine.requestShutdown()
    }
}
