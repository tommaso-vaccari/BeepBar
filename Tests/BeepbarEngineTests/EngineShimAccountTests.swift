import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

import BeepbarHeadlessSwift

extension BeepbarEngine {
    fileprivate var signInCookies: [HTTPCookie] { recordingsRuntime.candidate?.cookies ?? [] }
}

/// The account commands and model through the C functions (#463).
@Suite(.timeLimit(.minutes(1)))
struct EngineShimAccountTests {
    /// `moodlemobile://token=` + base64("fake:::fake-token").
    private let callback = "moodlemobile://token=" + Data("fake:::fake-token".utf8).base64EncodedString()
    private let ok = EngineStatus.ok.rawValue

    @Test func completeLoginStoresTheTokenAndSignOutForgetsIt() async throws {
        let harness = ShimHarness()
        harness.fakes.validator.answer("fake-token", .success(WeBeepSiteInfo(
            userID: 7, siteURL: URL(string: "https://example.invalid")!, availableFunctions: [], fullName: "Mario Rossi")))
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        #expect(harness.read(engine, .account)?["state"] as? String == "notConnected")

        #expect(beepbarAccountCompleteLogin(engine, callback) == ok)
        try await harness.until(engine, events, .account) { $0["state"] as? String == "connected" }
        #expect(harness.fakes.credentials.stored == "fake-token")
        #expect(harness.read(engine, .account)?["userId"] as? Int == 7)
        #expect(harness.read(engine, .account)?["displayName"] as? String == "Mario Rossi")
        #expect(harness.read(engine, .account)?["credentialCheck"] is NSNull)

        #expect(beepbarAccountVerify(engine) == ok)
        try await harness.until(engine, events, .account) { $0["credentialCheck"] as? String == "verified" }

        #expect(beepbarAccountSignOut(engine) == ok)
        try await harness.until(engine, events, .account) { $0["state"] as? String == "notConnected" }
        #expect(harness.fakes.credentials.stored == nil)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// A host tells "the same person signed in again" from "somebody else did" also after a relaunch (#909).
    @Test func aRelaunchStillNamesTheAccountOfTheStoredToken() async throws {
        let harness = ShimHarness()
        harness.fakes.validator.answer("fake-token", .success(FakeAccountValidator.info(userID: 7)))
        let first = try harness.create()
        try await harness.settle(first)
        let events = try harness.record(first)
        #expect(beepbarAccountCompleteLogin(first, callback) == ok)
        try await harness.until(first, events, .account) { $0["state"] as? String == "connected" }
        await harness.destroyAndWaitForRelease(first)

        let second = try harness.create()
        try await harness.settle(second)
        #expect(harness.read(second, .account)?["userId"] as? Int == 7)
        #expect(harness.read(second, .account)?["displayName"] is NSNull, "nobody has asked Moodle in this launch")
        let later = try harness.record(second)
        #expect(beepbarAccountSignOut(second) == ok)
        try await harness.until(second, later, .account) { $0["state"] as? String == "notConnected" }
        #expect(harness.read(second, .account)?["userId"] is NSNull)
        await harness.destroyAndWaitForRelease(second)

        // Another token was stored behind BeepBar: the record says nothing about it.
        try harness.fakes.credentials.save("unknown")
        let third = try harness.create()
        try await harness.settle(third)
        #expect(harness.read(third, .account)?["userId"] is NSNull)
        await harness.destroyAndWaitForRelease(third)
    }

    /// Which cookies count is not the host's to say: the tracker and the one that is over stay out.
    @Test(arguments: [true, false]) func theCookiesOfTheSignInReachTheRecordings(hasCookies: Bool) async throws {
        let harness = ShimHarness()
        harness.fakes.validator.answer("fake-token", .success(FakeAccountValidator.info(userID: 7)))
        let folder = harness.directory
        harness.recordings = RecordingsPlatform(
            makeBrowser: { preconditionFailure("nobody asked for a list") },
            session: .init(load: { nil }, save: { _, _ in }, delete: {}, expirationDate: { nil }),
            listings: .init(load: { nil }, save: { _ in }, delete: {}),
            historyDirectory: { folder }, profileEmail: { _, _ in nil })
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        let json = """
            [{"name":"SSO","value":"synthetic","domain":".polimi.it","path":"/sso","secure":true,"httpOnly":true},
             {"name":"DEAD","value":"synthetic","domain":"polimi.it","path":"/","secure":true,"httpOnly":false,"expires":1.5},
             {"name":"TRACKER","value":"synthetic","domain":"example.com","path":"/","secure":true,"httpOnly":false}]
            """
        #expect(beepbarAccountCompleteLoginWithCookies(engine, callback, hasCookies ? json : nil) == ok)
        try await harness.until(engine, events, .account) { $0["state"] as? String == "connected" }
        let held = await (try #require(engineHandle(engine))).engine.signInCookies
        #expect(held.map(\.name) == (hasCookies ? ["SSO"] : []))
        #expect(held.allSatisfy { $0.domain == ".polimi.it" && $0.path == "/sso" && $0.isSecure && $0.isHTTPOnly && $0.expiresDate == nil })
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func invalidInputAndWrongState() async throws {
        let harness = ShimHarness()
        let engine = try harness.create()
        try await harness.settle(engine)
        let invalid = EngineStatus.invalidArgument.rawValue

        #expect(beepbarAccountCompleteLogin(nil, callback) == invalid)
        #expect(beepbarAccountSignOut(nil) == invalid && beepbarAccountVerify(nil) == invalid)
        #expect(beepbarAccountVerify(engine) == EngineStatus.notSignedIn.rawValue)
        #expect(beepbarAccountCompleteLogin(engine, nil) == invalid)
        #expect(beepbarAccountCompleteLogin(engine, "") == invalid)
        let malformed: [CChar] = [CChar(bitPattern: 0xFF), 0]
        #expect(malformed.withUnsafeBufferPointer { beepbarAccountCompleteLogin(engine, $0.baseAddress) } == invalid)
        #expect(malformed.withUnsafeBufferPointer { beepbarAccountCompleteLoginWithCookies(engine, callback, $0.baseAddress) } == invalid)
        for json in ["", "null", "{}", "[{}]", "[{"] { #expect(beepbarAccountCompleteLoginWithCookies(engine, callback, json) == invalid, "\(json)") }
        #expect(beepbarAccountCompleteLoginWithCookies(engine, nil, "[]") == invalid && beepbarAccountCompleteLoginWithCookies(nil, callback, nil) == invalid)
        #expect(harness.fakes.validator.calls == 0)
        // Signing out with no account is OK and changes nothing (#521).
        #expect(beepbarAccountSignOut(engine) == ok)
        #expect(harness.read(engine, .account)?["state"] as? String == "notConnected")
        await harness.destroyAndWaitForRelease(engine)
    }

    /// What cannot be an address is refused before anything else; blank is none.
    @Test func theAddressForWebexIsCheckedAtTheCall() async throws {
        let harness = ShimHarness()
        let engine = try harness.create()
        try await harness.settle(engine)
        let invalid = EngineStatus.invalidArgument.rawValue, unsupported = EngineStatus.unsupported.rawValue
        for text in ["mario.rossi@example.com", "mario.rossi", "@polimi.it"] { #expect(beepbarRecordingsSetEmail(engine, text) == invalid, "\(text)") }
        let malformed: [CChar] = [CChar(bitPattern: 0xFF), 0]
        #expect(malformed.withUnsafeBufferPointer { beepbarRecordingsSetEmail(engine, $0.baseAddress) } == invalid)
        // This engine has no browser for the recordings.
        for text in [" Mario.Rossi@polimi.it ", "", "  "] { #expect(beepbarRecordingsSetEmail(engine, text) == unsupported, "\(text)") }
        #expect(beepbarRecordingsSetEmail(engine, nil) == unsupported)
        #expect(beepbarRecordingsShowAccount(engine) == unsupported && beepbarRecordingsForgetStudyData(engine) == unsupported)
        #expect(beepbarRecordingsRetryStudyDeletion(engine) == unsupported && beepbarRecordingsRetrySessionDeletion(engine) == unsupported)
        #expect(beepbarRecordingsRetryStudyDeletion(nil) == invalid && beepbarRecordingsRetrySessionDeletion(nil) == invalid)
        #expect(beepbarRecordingsSetEmail(nil, nil) == invalid && beepbarRecordingsShowAccount(nil) == invalid && beepbarRecordingsForgetStudyData(nil) == invalid)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// What was not deleted stays on the disk after a sign-out too. With the recordings on, the session is the one in use.
    @Test func whatWasNotDeletedIsTriedAgainAlsoWithNobodySignedIn() async throws {
        let harness = ShimHarness(token: "fake")
        let folder = harness.directory
        harness.recordings = RecordingsPlatform(
            makeBrowser: { preconditionFailure("nobody asked for a list") },
            session: .init(load: { nil }, save: { _, _ in }, delete: {}, expirationDate: { nil }),
            listings: .init(load: { nil }, save: { _ in }, delete: {}),
            historyDirectory: { folder }, profileEmail: { _, _ in nil })
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        #expect(beepbarRecordingsRetryStudyDeletion(engine) == ok)
        try await harness.until(engine, events, .settings) { ($0["recordings"] as? [String: Any])?["isEnabled"] as? Bool == true }
        #expect(beepbarRecordingsRetrySessionDeletion(engine) == EngineStatus.state.rawValue)
        #expect(beepbarAccountSignOut(engine) == ok)
        try await harness.until(engine, events, .account) { $0["state"] as? String == "notConnected" }
        #expect(beepbarRecordingsRetryStudyDeletion(engine) == ok && beepbarRecordingsRetrySessionDeletion(engine) == ok)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func afterShutdownEveryCommandIsRefused() async throws {
        let harness = ShimHarness()
        let engine = try harness.create()
        #expect(beepbarEngineRequestShutdown(engine) == ok)

        #expect(beepbarAccountCompleteLogin(engine, callback) == EngineStatus.state.rawValue)
        #expect(beepbarAccountSignOut(engine) == EngineStatus.state.rawValue)
        #expect(harness.fakes.validator.calls == 0)
        await harness.destroyAndWaitForRelease(engine)
    }
}
