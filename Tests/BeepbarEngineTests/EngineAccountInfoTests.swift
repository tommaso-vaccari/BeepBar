import BeepbarCore
@testable import BeepbarEngine  // `eventTap`: every snapshot an event is queued for
import Foundation
import Testing

/// What the snapshot says about the validated account (#464, G2) and which sign-in attempt it comes
/// from (G1, the Recordings cookies). Time never moves except where a test advances it.
@Suite(.timeLimit(.minutes(1)))
struct EngineAccountInfoTests {
    /// Answers both validations with `name`; `offline` fails the course fetch and the validation.
    private final class API: CourseListAPI, @unchecked Sendable {
        private let lock = NSLock()
        private var error: WeBeepAPIError?
        private var count = 0
        var validations: Int { lock.withLock { count } }
        func fail(_ error: WeBeepAPIError?) { lock.withLock { self.error = error } }
        func validateToken(_ token: String) async throws -> WeBeepSiteInfo {
            try lock.withLock {
                count += 1
                if let error { throw error }
            }
            return EngineAccountInfoTests.info(1, name: " Ada  Lovelace ")
        }
        func fetchCourses(userID: Int, token: String) async throws -> [RemoteCourseSummary] {
            try lock.withLock { if let error { throw error } }
            return []
        }
    }

    private static func info(_ userID: Int, name: String?, functions: Set<String> = ["fn"]) -> WeBeepSiteInfo {
        WeBeepSiteInfo(userID: userID, siteURL: URL(string: "https://example.invalid")!, availableFunctions: functions, fullName: name)
    }

    private func callback(_ token: String) -> URL {
        URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
    }

    private let cancelled = EngineCommand.completeLogin(callbackURL: URL(string: "https://example.org/cancelled")!, cookies: [])

    private func login(_ token: String) -> EngineCommand { .completeLogin(callbackURL: callback(token), cookies: []) }

    private func make(_ fakes: FakePlatform, api: API? = nil, _ recorder: EventRecorder) -> BeepbarEngine {
        var platform = fakes.platform
        if let api { platform.courseAPI = { _ in api } }
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        engine.setObserver { recorder.record($0, $1) }
        return engine
    }

    /// Returns once `condition` holds, woken by published generations.
    private func until(
        _ engine: BeepbarEngine, _ recorder: EventRecorder, _ condition: (EngineSnapshot) -> Bool
    ) async {
        // One read per turn: a publish between two reads would otherwise be waited for after it happened.
        var current = engine.snapshot()
        while !condition(current), !Task.isCancelled {
            await recorder.waitForGeneration(current.generation + 1)
            current = engine.snapshot()
        }
    }

    /// Delivers a marker behind everything published so far: every earlier event has then been recorded.
    private func drain(_ engine: BeepbarEngine, _ recorder: EventRecorder, _ language: String) async {
        _ = engine.submit(.setLanguage(language))
        await until(engine, recorder) { $0.language.rawValue == language }
        await recorder.waitForGeneration(engine.snapshot().generation)
    }

    private func signedIn(_ fakes: FakePlatform, _ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        fakes.validator.answer("TOK", .success(Self.info(7, name: nil, functions: ["a", "b"])))
        _ = engine.submit(login("TOK"))
        await until(engine, recorder) { $0.account.state == .connected }
    }

    @Test func aSignInPublishesTheNormalisedNameAndFunctions() async {
        let fakes = FakePlatform()
        fakes.validator.answer("TOK", .success(WeBeepSiteInfo(
            userID: 7, siteURL: URL(string: "https://example.invalid")!, availableFunctions: ["a", "b"],
            fullName: nil, firstName: " Ada\nMaria ", lastName: " Lovelace ")))
        let recorder = EventRecorder()
        let engine = make(fakes, recorder)
        #expect(engine.snapshot().account.displayName == nil && engine.snapshot().account.availableFunctions.isEmpty)
        _ = engine.submit(login("TOK"))
        await recorder.waitForGeneration(2)
        #expect(engine.snapshot().account.displayName == "Ada Maria Lovelace")
        #expect(engine.snapshot().account.availableFunctions == ["a", "b"])
        #expect(recorder.recorded.map(\.event) == [.account, .account])
        #expect(fakes.validator.calls == 1, "no request beyond the validation")
    }

    @Test(arguments: [EngineCommand.signOut, .credentialStorageFailed(.corrupt, epoch: 1), .credentialStorageFailed(.absent, epoch: 1)], [false, true])
    func signOutAndStorageLossClearThem(command: EngineCommand, expiredFirst: Bool) async {
            let fakes = FakePlatform()
            let recorder = EventRecorder()
            let engine = make(fakes, recorder)
            await signedIn(fakes, engine, recorder)
            #expect(engine.snapshot().account.availableFunctions == ["a", "b"])
            if expiredFirst {
                _ = engine.submit(.expireCredential(epoch: 1))
                await until(engine, recorder) { $0.account.state == .expired }
            }
            _ = engine.submit(command)
            await until(engine, recorder) { $0.account.state == .notConnected }
            #expect(engine.snapshot().account.displayName == nil && engine.snapshot().account.availableFunctions.isEmpty)
    }

    /// The account's name and id are not stored: the first refresh of a later launch asks once, so
    /// a host has them without a sign-in (#464).
    @Test func aRelaunchAsksForTheAccountAndPublishesItsID() async {
        let fakes = FakePlatform()
        let api = API()  // answers user 1, "Ada Lovelace"
        fakes.validator.answer("TOK", .success(Self.info(1, name: "Ada")))
        let firstRecorder = EventRecorder()
        let first = make(fakes, api: api, firstRecorder)
        _ = first.submit(login("TOK"))
        await until(first, firstRecorder) { $0.account.state == .connected && !$0.courses.isLoading }
        let validations = api.validations

        let recorder = EventRecorder()
        let engine = make(fakes, api: api, recorder)
        _ = engine.submit(.refreshCourses)
        await until(engine, recorder) { $0.account.displayName != nil && !$0.courses.isLoading }
        #expect(engine.snapshot().account.userID == nil)
        #expect(engine.snapshot().account.validatedUserID == 1)
        #expect(api.validations == validations + 1)
    }

    /// 4.0.x keeps `siteInfo` when the credential expires, and when a write to the store fails.
    @Test func expiryAndAFailedWriteKeepThem() async {
        let fakes = FakePlatform()
        let recorder = EventRecorder()
        let engine = make(fakes, recorder)
        fakes.validator.answer("TOK", .success(Self.info(7, name: "Ada", functions: ["a"])))
        _ = engine.submit(login("TOK"))
        await until(engine, recorder) { $0.account.state == .connected }
        _ = engine.submit(.credentialStorageFailed(.write, epoch: 1))
        _ = engine.submit(.expireCredential(epoch: 1))
        await until(engine, recorder) { $0.account.state == .expired }
        #expect(engine.snapshot().account.displayName == "Ada" && engine.snapshot().account.availableFunctions == ["a"])
    }

    /// While the next sign-in validates, the account is still the expired one; no snapshot ever pairs
    /// its name with the new account, even one with no name of its own.
    @Test(arguments: ["Bea", nil] as [String?])
    func anExpiredNameNeverReachesTheNextAccount(next: String?) async {
        let fakes = FakePlatform()
        fakes.validator.answer("A", .success(Self.info(1, name: "Ada", functions: ["a"])))
        fakes.validator.answer("B", .success(Self.info(2, name: next, functions: ["b"])), hold: true)
        let recorder = EventRecorder()
        let published = Snapshots()
        let engine = BeepbarEngine(config: EngineConfig(), platform: fakes.platform, eventTap: { published.add($2) })
        engine.setObserver { recorder.record($0, $1) }
        _ = engine.submit(login("A"))
        await until(engine, recorder) { $0.account.userID == 1 }
        _ = engine.submit(.expireCredential(epoch: 1))
        await until(engine, recorder) { $0.account.state == .expired }

        _ = engine.submit(login("B"))
        for await started in fakes.validator.started where started == "B" { break }
        // The request can start before the snapshot that says so is published.
        await until(engine, recorder) { $0.account.isAuthenticating }
        let validating = engine.snapshot().account
        #expect(validating.isAuthenticating && validating.userID == 1 && validating.displayName == "Ada")

        fakes.validator.release("B")
        await until(engine, recorder) { $0.account.userID == 2 }
        #expect(engine.snapshot().account.displayName == next && engine.snapshot().account.availableFunctions == ["b"])
        _ = await engine.state.generation  // the last snapshot is visible an instant before it is recorded here
        for account in published.all.map(\.account) where account.userID == 2 {
            #expect(account.displayName == next && account.availableFunctions == ["b"])
        }
    }

    @Test func anotherAccountNeverInheritsThem() async {
        let fakes = FakePlatform()
        let recorder = EventRecorder()
        let engine = make(fakes, recorder)
        fakes.validator.answer("A", .success(Self.info(1, name: "Ada", functions: ["a"])))
        fakes.validator.answer("B", .success(Self.info(2, name: nil, functions: [])))
        _ = engine.submit(login("A"))
        await until(engine, recorder) { $0.account.userID == 1 }
        #expect(engine.snapshot().account.displayName == "Ada")
        _ = engine.submit(login("B"))
        await until(engine, recorder) { $0.account.userID == 2 }
        #expect(engine.snapshot().account.displayName == nil && engine.snapshot().account.availableFunctions.isEmpty)
    }

    @Test func aSupersededSignInPublishesNothing() async {
        let fakes = FakePlatform()
        fakes.validator.answer("A", .success(Self.info(1, name: "Ada")), hold: true)
        fakes.validator.answer("B", .success(Self.info(2, name: "Bea")))
        let recorder = EventRecorder()
        let engine = make(fakes, recorder)
        _ = engine.submit(login("A"))
        for await started in fakes.validator.started where started == "A" { break }
        _ = engine.submit(login("B"))
        await until(engine, recorder) { $0.account.userID == 2 }
        let settled = engine.snapshot()
        fakes.validator.release("A")
        for await message in fakes.log.messages where message.contains("stale login validation discarded") { break }
        #expect(engine.snapshot() == settled)
        #expect(settled.account.displayName == "Bea" && settled.signIn.succeeded == 2)
    }

    /// The stored name is never written: an offline restart has none until Moodle validates the token.
    @Test func afterAnOfflineRestartTheNameArrivesWithTheFirstValidationAndAnEqualOneIsNotPublished() async {
        let fakes = FakePlatform(token: "TOK")
        let api = API()
        api.fail(.network(.offline))
        let recorder = EventRecorder()
        let engine = make(fakes, api: api, recorder)
        #expect(engine.snapshot().account.state == .connected && engine.snapshot().account.displayName == nil)
        _ = engine.submit(.refreshCourses)
        await until(engine, recorder) { $0.courses.loadError != nil && !$0.courses.isLoading }
        #expect(engine.snapshot().account.displayName == nil)
        api.fail(nil)
        _ = engine.submit(.refreshCourses)
        await until(engine, recorder) { $0.courses.freshness == .current && !$0.courses.isLoading }
        #expect(engine.snapshot().account.displayName == "Ada Lovelace")
        #expect(engine.snapshot().account.availableFunctions == ["fn"])
        await drain(engine, recorder, "en")
        #expect(recorder.recorded.filter { $0.event == .account }.count == 1)

        let validations = api.validations
        let generation = engine.snapshot().generation
        _ = engine.submit(.refreshCourses)
        await until(engine, recorder) { $0.generation > generation + 1 && !$0.courses.isLoading }
        await drain(engine, recorder, "it")
        #expect(api.validations == validations, "the identity is known: nothing is asked again")
        #expect(recorder.recorded.filter { $0.event == .account }.count == 1)
    }

    // MARK: Which attempt signed in (Recordings cookies)

    @Test func aFailedAttemptIsToldApartFromOneNotRunYet() async {
        let fakes = FakePlatform()
        fakes.validator.answer("BAD", .failure(WeBeepAPIError.invalidToken))
        let recorder = EventRecorder()
        let engine = make(fakes, recorder)
        #expect(engine.snapshot().signIn.attempts == 0 && engine.snapshot().signIn.succeeded == nil)
        _ = engine.submit(login("BAD"))
        await until(engine, recorder) { $0.account.feedback != nil }
        #expect(engine.snapshot().signIn.attempts == 1 && engine.snapshot().signIn.succeeded == nil)
        _ = engine.submit(.completeLogin(callbackURL: URL(string: "https://example.org/cancelled")!, cookies: []))
        await until(engine, recorder) { $0.signIn.attempts == 2 }
        #expect(!engine.snapshot().account.isAuthenticating && engine.snapshot().signIn.succeeded == nil)
    }

    /// A cancelled callback is an attempt of its own: it does not take over the success of the one in flight.
    @Test func aCancelledAttemptDoesNotTakeTheSuccessOfTheOneValidating() async {
        let fakes = FakePlatform()
        fakes.validator.answer("A", .success(Self.info(1, name: "Ada")), hold: true)
        let recorder = EventRecorder()
        let engine = make(fakes, recorder)
        _ = engine.submit(login("A"))
        for await started in fakes.validator.started where started == "A" { break }
        _ = engine.submit(cancelled)
        await until(engine, recorder) { $0.signIn.attempts == 2 }
        fakes.validator.release("A")
        await until(engine, recorder) { $0.account.state == .connected }
        #expect(engine.snapshot().signIn.attempts == 2 && engine.snapshot().signIn.succeeded == 1)
    }

    /// Attempts that leave the account as it was are announced too: a host waits on `.account` for them.
    @Test func everyAttemptIsAnnouncedOnAccount() async {
        let fakes = FakePlatform()
        fakes.validator.answer("A", .success(Self.info(1, name: "Ada")), hold: true)
        fakes.validator.answer("B", .success(Self.info(2, name: "Bea")), hold: true)
        let recorder = EventRecorder()
        let announced = Snapshots()
        let engine = BeepbarEngine(
            config: EngineConfig(), platform: fakes.platform, eventTap: { if $0 == .account { announced.add($2) } })
        engine.setObserver { recorder.record($0, $1) }
        // A repeated cancel: the second one sets the same feedback again.
        for attempt in 1...2 as ClosedRange<UInt64> {
            _ = engine.submit(cancelled)
            await until(engine, recorder) { $0.signIn.attempts == attempt }
        }
        _ = engine.submit(login("A"))
        for await started in fakes.validator.started where started == "A" { break }
        // A second sign-in while the first validates: still authenticating, nothing else moves.
        _ = engine.submit(login("B"))
        await until(engine, recorder) { $0.signIn.attempts == 4 }
        _ = await engine.state.generation  // the last snapshot is visible an instant before it is recorded here
        #expect(announced.all.map(\.signIn.attempts) == [1, 2, 3, 4])
        fakes.validator.release("A")
        fakes.validator.release("B")
    }

    /// The stored token is replaced without the engine seeing it: the next refresh drops the identity and
    /// may validate another person, while `userID` still names the previous one.
    @Test(arguments: [true, false])
    func aReplacedTokenShowsNoNameBesideTheOldID(offline: Bool) async {
        let fakes = FakePlatform()
        let api = API()  // answers user 1, "Ada Lovelace"
        fakes.validator.answer("TOK", .success(Self.info(7, name: "Tom", functions: ["a"])))
        let recorder = EventRecorder()
        let published = Snapshots()
        var platform = fakes.platform
        platform.courseAPI = { _ in api }
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform, eventTap: { published.add($2) })
        engine.setObserver { recorder.record($0, $1) }
        _ = engine.submit(login("TOK"))
        await until(engine, recorder) { $0.account.state == .connected }
        await until(engine, recorder) { !$0.courses.isLoading }
        #expect(engine.snapshot().account.displayName == "Tom")

        try? fakes.credentials.save("OTHER")
        if offline { api.fail(.network(.offline)) }
        let generation = engine.snapshot().generation
        _ = engine.submit(.refreshCourses)
        await until(engine, recorder) { $0.generation > generation && !$0.courses.isLoading }
        #expect(engine.snapshot().account.userID == 7)
        #expect(engine.snapshot().account.displayName == nil && engine.snapshot().account.availableFunctions.isEmpty)
        _ = await engine.state.generation  // the last snapshot is visible an instant before it is recorded here
        for account in published.all.map(\.account) where account.userID == 7 {
            #expect(account.displayName == nil || account.displayName == "Tom")
        }
    }

    /// The case `isAuthenticating`, `userID` and `accountEpoch` cannot tell: the first attempt ends
    /// while the second is still queued, and the host has already sent both.
    @Test func aSuccessBehindAQueuedAttemptIsNotAttributedToIt() async {
        let fakes = FakePlatform()
        fakes.validator.answer("A", .success(Self.info(1, name: "Ada")), hold: true)
        fakes.validator.answer("B", .failure(WeBeepAPIError.invalidToken))
        let recorder = EventRecorder()
        let engine = make(fakes, recorder)
        _ = engine.submit(login("A"))
        for await started in fakes.validator.started where started == "A" { break }
        _ = engine.submit(.wait(until: Date(timeIntervalSinceReferenceDate: 10)))
        await fakes.clock.waitForSleepers(1)
        _ = engine.submit(login("B"))  // queued behind the wait
        fakes.validator.release("A")
        await until(engine, recorder) { $0.account.state == .connected }
        #expect(!engine.snapshot().account.isAuthenticating)
        #expect(engine.snapshot().signIn.attempts == 1 && engine.snapshot().signIn.succeeded == 1)
        fakes.clock.advance(by: 10)
        await until(engine, recorder) { $0.signIn.attempts == 2 && !$0.account.isAuthenticating }
        #expect(engine.snapshot().signIn.succeeded == 1, "B failed; A's account and cookies stand")
        _ = engine.submit(.signOut)
        await until(engine, recorder) { $0.account.state == .notConnected }
        #expect(engine.snapshot().signIn.succeeded == nil && engine.snapshot().signIn.attempts == 2)
    }
}

private final class Snapshots: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [EngineSnapshot] = []
    func add(_ snapshot: EngineSnapshot) { lock.withLock { items.append(snapshot) } }
    var all: [EngineSnapshot] { lock.withLock { items } }
}
