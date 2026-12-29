@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

import BeepbarHeadlessSwift

/// The `settings_set_*` commands through the C functions (#463).
@Suite(.timeLimit(.minutes(1)))
struct EngineShimSettingsTests {
    private let ok = EngineStatus.ok.rawValue
    private let invalid = EngineStatus.invalidArgument.rawValue
    private let state = EngineStatus.state.rawValue

    private func make(token: String? = nil) async throws -> (ShimHarness, UnsafeMutableRawPointer, EventRecorder) {
        let harness = ShimHarness(token: token)
        if let token { harness.api.answer(token, .success([])) }
        let engine = try harness.create()
        try await harness.settle(engine)
        return (harness, engine, try harness.record(engine))
    }

    private func autoSync(_ document: [String: Any]) -> [String: Any]? { document["autoSync"] as? [String: Any] }

    @Test func eachSetterShowsInSettings() async throws {
        let (harness, engine, events) = try await make()

        try #require(beepbarSettingsSetLanguage(engine, "en") == ok)
        try await harness.until(engine, events, .settings) { $0["language"] as? String == "en" }
        try #require(beepbarSettingsSetAutoSyncEnabled(engine, 1) == ok)
        try await harness.until(engine, events, .settings) { autoSync($0)?["enabled"] as? Bool == true }
        try #require(beepbarSettingsSetAutoSyncInterval(engine, 30) == ok)
        try await harness.until(engine, events, .settings) { autoSync($0)?["intervalMinutes"] as? Int == 30 }
        try #require(beepbarSettingsSetDataSaver(engine, 1) == ok)
        try await harness.until(engine, events, .settings) { $0["dataSaver"] as? Bool == true }
        try #require(beepbarSettingsSetNotificationsEnabled(engine, 0) == ok)
        try await harness.until(engine, events, .settings) { $0["notificationsEnabled"] as? Bool == false }
        try #require(beepbarSettingsSetMoodleSite(engine, "unipd-law") == ok)
        try await harness.until(engine, events, .settings) { $0["moodleSite"] as? String == "unipd-law" }
        try #require(beepbarSettingsSetOnboardingCompleted(engine, 1) == ok)
        try await harness.until(engine, events, .settings) { $0["onboardingCompleted"] as? Bool == true }
        await harness.destroyAndWaitForRelease(engine)
    }

    /// The document of one agent command.
    private func agent(_ engine: UnsafeMutableRawPointer, _ arguments: [String]) async throws -> [String: Any] {
        let bridge = try #require(engineHandle(engine)).cli
        let json = await withCheckedContinuation { continuation in
            if !bridge.execute(Data(HostedCookie.encode(arguments).utf8), completion: { continuation.resume(returning: $1) }) {
                continuation.resume(returning: Data())
            }
        }
        return try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
    }

    @Test func theFolderOfAgentDownloads() async throws {
        let (harness, engine, events) = try await make(token: "fake")
        harness.moodle.contents[1] = RemoteCourseContents(sections: [], issueCount: 0, pageFiles: [pageFile("a.pdf")])
        let file = MaterialCatalog.shortID(courseID: 1, moduleID: 5, identity: "1:5:/:a.pdf")
        let key = EngineSettings.Key.agentDownloadsDir
        // Read each time: whoever keeps the store keeps the slot.
        func saved() async throws -> SettingValue? { await (try #require(engineHandle(engine))).engine.platform.settings.value(key) }
        func shown() -> String? { harness.read(engine, .settings)?["agentDownloadsDir"] as? String }
        func native(_ url: URL) -> String {
#if os(Windows)
            url.withUnsafeFileSystemRepresentation { String(cString: $0!) }.replacingOccurrences(of: "/", with: "\\")
#else
            url.path
#endif
        }
        let standard = native(harness.agentDownloads)
        let chosen = harness.directory.appendingPathComponent("chosen", isDirectory: true)
        func files(_ folder: URL) -> [String] {
            (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix("a.pdf") }
        }
        try #require(beepbarSettingsSetAgentAccess(engine, 1) == ok)
        try await harness.until(engine, events, .settings) { $0["agentAccess"] as? Bool == true }
        #expect(shown() == standard)

        try #require(beepbarSettingsSetAgentDownloads(engine, native(chosen)) == ok)
        try await harness.until(engine, events, .settings, on: .settings) { $0["agentDownloadsDir"] as? String == native(chosen) }
        #expect(try await saved() == .string(native(chosen)))
        let started = try await agent(engine, ["download", file, "--wait"])
        #expect(started["error"] == nil, "\(started)")
        #expect(files(chosen).count == 1 && files(harness.agentDownloads).isEmpty)

        for refused in ["relative", "..\\up"] { #expect(beepbarSettingsSetAgentDownloads(engine, refused) == invalid) }
        #expect([CChar(bitPattern: 0xff), 0].withUnsafeBufferPointer { beepbarSettingsSetAgentDownloads(engine, $0.baseAddress) } == invalid)
        #expect(beepbarSettingsSetAgentDownloads(nil, nil) == invalid)
        #expect(shown() == native(chosen))

        try #require(beepbarSettingsSetAgentDownloads(engine, nil) == ok)
        try await harness.until(engine, events, .settings) { $0["agentDownloadsDir"] as? String == standard }
        #expect(try await saved() == nil)
        try #require(beepbarSettingsSetAgentDownloads(engine, native(chosen)) == ok)
        try #require(beepbarSettingsSetAgentDownloads(engine, "") == ok)
        try #require(beepbarSettingsSetDataSaver(engine, 1) == ok)
        try await harness.until(engine, events, .settings) { $0["dataSaver"] as? Bool == true }
        #expect(shown() == standard)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func invalidInput() async throws {
        let (harness, engine, _) = try await make()

        #expect(beepbarSettingsSetDataSaver(nil, 1) == invalid)
        #expect(beepbarSettingsSetLanguage(nil, "it") == invalid)
        #expect(beepbarSettingsSetMoodleSite(nil, "polimi") == invalid)
        #expect(beepbarSettingsSetLanguage(engine, nil) == invalid)
        #expect(beepbarSettingsSetLanguage(engine, "fr") == invalid)
        #expect(beepbarSettingsSetMoodleSite(engine, nil) == invalid)
        #expect(beepbarSettingsSetMoodleSite(engine, "nowhere") == invalid)
        for minutes: Int32 in [0, -30, 45, 1_800, .max] {
            #expect(beepbarSettingsSetAutoSyncInterval(engine, minutes) == invalid)
        }
        for value: Int32 in [-1, 2] {
            #expect(beepbarSettingsSetAutoSyncEnabled(engine, value) == invalid)
            #expect(beepbarSettingsSetDataSaver(engine, value) == invalid)
            #expect(beepbarSettingsSetNotificationsEnabled(engine, value) == invalid)
            #expect(beepbarSettingsSetOnboardingCompleted(engine, value) == invalid)
        }
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func anotherSiteIsRefusedWhileAnAccountIsStored() async throws {
        let (harness, engine, _) = try await make(token: "fake")
        #expect(beepbarSettingsSetMoodleSite(engine, "unipd-law") == state)
        #expect(beepbarSettingsSetMoodleSite(engine, "polimi") == ok)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func theSiteWaitsForAPendingRootChange() async throws {
        let (harness, engine, events) = try await make()
        harness.access.hold(shimRoot)

        try #require(beepbarRootSet(engine, shimRoot) == ok)
        #expect(beepbarSettingsSetMoodleSite(engine, "unipd-law") == EngineStatus.busy.rawValue)
        harness.access.release(shimRoot)
        try await harness.until(engine, events, .settings) { $0["rootPath"] as? String == shimRoot }
        #expect(beepbarSettingsSetMoodleSite(engine, "unipd-law") == ok)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func afterShutdownEverySetterIsRefused() async throws {
        let (harness, engine, _) = try await make()
        try #require(beepbarEngineRequestShutdown(engine) == ok)

        #expect(beepbarSettingsSetLanguage(engine, "en") == state)
        #expect(beepbarSettingsSetAutoSyncEnabled(engine, 1) == state)
        #expect(beepbarSettingsSetAutoSyncInterval(engine, 30) == state)
        #expect(beepbarSettingsSetDataSaver(engine, 1) == state)
        #expect(beepbarSettingsSetAgentDownloads(engine, nil) == state)
        #expect(beepbarSettingsSetNotificationsEnabled(engine, 1) == state)
        #expect(beepbarSettingsSetMoodleSite(engine, "polimi") == state)
        #expect(beepbarSettingsSetOnboardingCompleted(engine, 1) == state)
        await harness.destroyAndWaitForRelease(engine)
    }
}
