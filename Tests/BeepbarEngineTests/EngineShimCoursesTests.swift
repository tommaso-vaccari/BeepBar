import BeepbarCore
import BeepbarEngine
import Foundation
import Testing

import BeepbarHeadlessSwift

/// The course and root commands and the COURSES model through the C functions (#463).
@Suite(.timeLimit(.minutes(1)))
struct EngineShimCoursesTests {
    private let ok = EngineStatus.ok.rawValue
    private let invalid = EngineStatus.invalidArgument.rawValue

    private func signedIn() async throws -> (ShimHarness, UnsafeMutableRawPointer, EventRecorder) {
        let harness = ShimHarness(token: "fake")
        harness.api.answer("fake", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let engine = try harness.create()
        try await harness.settle(engine)
        return (harness, engine, try harness.record(engine))
    }

    private func course(_ id: Int, in document: [String: Any]) -> [String: Any]? {
        (document["courses"] as? [[String: Any]])?.first { $0["id"] as? Int == id }
    }

    @Test func rootRefreshEnableAndRename() async throws {
        let (harness, engine, events) = try await signedIn()

        try #require(beepbarRootSet(engine, shimRoot) == ok)
        try await harness.until(engine, events, .settings) { $0["rootPath"] as? String == shimRoot }
        try #require(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { $0["freshness"] as? String == "current" }

        try #require(beepbarCourseSetEnabled(engine, 2, 1) == ok)
        try await harness.until(engine, events, .courses) { course(2, in: $0)?["isEnabled"] as? Bool == true }
        try #require(beepbarCourseRenameFolder(engine, 2, "Fisica 1") == ok)
        try await harness.until(engine, events, .courses) { course(2, in: $0)?["folder"] as? String == "Fisica 1" }
        await harness.destroyAndWaitForRelease(engine)
    }

    /// The path also carries spaces and a non-ASCII letter: altered on the way, it would name an unknown folder.
    @Test func aFolderOfAnotherAccountShowsInRootError() async throws {
        let (harness, engine, events) = try await signedIn()
        let other = shimRoot + " di un'altra è"
        harness.scopes.give(other, to: try #require(SyncRootOwner(siteID: MoodleSite.site(id: nil).id, userID: 999)))
        // Ownership is checked against a validated identity: without one the folder would only be noted.
        try #require(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { $0["freshness"] as? String == "current" }

        try #require(beepbarRootSet(engine, other) == ok)
        try await harness.until(engine, events, .courses) { $0["rootError"] as? String != nil }
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func invalidInput() async throws {
        let (harness, engine, _) = try await signedIn()

        #expect(beepbarRootSet(nil, "/a") == invalid)
        #expect(beepbarCourseRefresh(nil) == invalid)
        #expect(beepbarCourseSetEnabled(nil, 1, 1) == invalid)
        #expect(beepbarCourseRenameFolder(nil, 1, "A") == invalid)
        #expect(beepbarRootSet(engine, nil) == invalid)
        #expect(beepbarRootSet(engine, "relative") == invalid)
        #expect(beepbarCourseSetEnabled(engine, 0, 1) == invalid)
        #expect(beepbarCourseSetEnabled(engine, 1, 2) == invalid)
        #expect(beepbarCourseRenameFolder(engine, 1, nil) == invalid)
        #expect(beepbarCourseRenameFolder(engine, 1, ".beepbar") == invalid)
        // The ABI's name rule. Elsewhere the engine follows 4.0.2 and refuses a path later, as a failed rename.
#if os(Windows)
        #expect(beepbarCourseRenameFolder(engine, 1, "a/b") == invalid)
        #expect(beepbarCourseRenameFolder(engine, 1, "..") == invalid)
#endif
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func wrongState() async throws {
        let (harness, engine, _) = try await signedIn()
        #expect(beepbarCourseSetEnabled(engine, 99, 1) == EngineStatus.notFound.rawValue)
        #expect(beepbarCourseRenameFolder(engine, 99, "A") == EngineStatus.notFound.rawValue)
        await harness.destroyAndWaitForRelease(engine)

        let signedOut = ShimHarness()
        let other = try signedOut.create()
        #expect(beepbarCourseRefresh(other) == EngineStatus.notSignedIn.rawValue)
        #expect(beepbarCourseSetEnabled(other, 1, 1) == EngineStatus.notSignedIn.rawValue)
        #expect(beepbarCourseRenameFolder(other, 1, "A") == EngineStatus.notSignedIn.rawValue)
        await signedOut.destroyAndWaitForRelease(other)
    }

    @Test func afterShutdownEveryCommandIsRefused() async throws {
        let (harness, engine, _) = try await signedIn()
        #expect(beepbarEngineRequestShutdown(engine) == ok)
        let state = EngineStatus.state.rawValue

        #expect(beepbarRootSet(engine, shimRoot) == state)
        #expect(beepbarCourseRefresh(engine) == state)
        #expect(beepbarCourseSetEnabled(engine, 1, 1) == state)
        #expect(beepbarCourseRenameFolder(engine, 1, "A") == state)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// Through the C functions: a destroyed engine whose root adoption is still running keeps the slot.
    @Test func destroyDuringARootAdoptionKeepsTheSlot() async throws {
        let harness = ShimHarness()
        let access = SignallingRootAccess()
        harness.rootAccess = access
        let engine = try harness.create()
        try await harness.settle(engine)
        try #require(beepbarRootSet(engine, shimRoot) == ok)
        // Without this, destroy could drop the command before it starts, and nothing would be pending.
        await access.waitUntilEntered()
        beepbarEngineDestroy(engine)

        #expect(harness.slot.isHeld)
        access.gate.open()
        await withCheckedContinuation { continuation in harness.slot.whenFree { continuation.resume() } }
        #expect(!harness.slot.isHeld)
    }
}
