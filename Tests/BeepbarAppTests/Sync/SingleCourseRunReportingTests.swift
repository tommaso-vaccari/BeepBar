import Foundation
import Testing
@testable import BeepbarApp
@testable import BeepbarEngine
@testable import BeepbarCore

/// Exercises the macOS and terminal surfaces together when the engine bridge replaces the
/// controller's run logic. Course B's earlier result must remain visible in the aggregate,
/// but it must not be attributed to the later course A run.
@MainActor struct SingleCourseRunReportingTests {
    /// An initial successful sync establishes a saved result. A second full run then succeeds for
    /// one B file and fails for another; an A-only run must not change the saved successful result
    /// or re-attribute B's prior changes to itself.
    @Test(.timeLimit(.minutes(1))) func consecutiveFullAndCourseRunsKeepTheirOwnHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Beepbar412-" + UUID().uuidString)
        let root = directory.appending(path: "sync")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let rootID = UUID()
        let database = try SyncDatabase(url: directory.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        for (id, name) in [(Int64(1), "A"), (Int64(2), "B")] {
            try await database.upsertScope(SyncScope(rootID: rootID, courseID: id, displayName: name, localFolder: name, enabled: true))
        }
        let token = MoodleRecordingProtocol.register(courses: [(1, "A"), (2, "B")],
            files: [1: ["first-a.pdf"], 2: ["old-b.pdf"]])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CourseDownloadProtocol.self]
        let defaults = MemoryCountingDefaults.isolated()
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID,
            apiClient: MoodleRecordingProtocol.makeClient(), downloader: RemoteDownloader(session: URLSession(configuration: configuration)),
            credentialVault: CredentialVault(read: { _ in token }, write: { _ in }), deleteCredential: {},
            defaults: defaults)
        controller.setCoursesForTesting([1, 2].map {
            RemoteCourseSummary(id: Int64($0), shortName: "\($0)", displayName: $0 == 1 ? "A" : "B", isVisible: true, startDate: nil, endDate: nil)
        })
        controller.setCourseFoldersForTesting([1: "A", 2: "B"])
        controller.setEnabledCourseIDsForTesting([1, 2])

        let successful = await controller.terminalResponse(["sync", "--wait"])
        try #require(successful.exitCode == 0)
        // The engine confirmed the folder during that run, with a URL that ends in "/": still the same
        // folder, so the run kept its history.
        #expect(controller.rootURL == root)
        let previousTime = controller.lastSuccessfulTimestampForTesting()
        try #require(previousTime > 0)
        let summaryKey = "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString
        let previousSummary = try #require(defaults.data(forKey: summaryKey))
        MoodleRecordingProtocol.setFiles(token: token,
            files: [1: ["first-a.pdf"], 2: ["old-b.pdf", "new-b.pdf", "failed-b.pdf"]])

        let first = await controller.terminalResponse(["sync", "--wait"])
        let firstJSON = try #require(JSONSerialization.jsonObject(with: first.json) as? [String: Any])
        let firstID = try #require(firstJSON["runId"] as? String)
        try #require((firstJSON["counts"] as? [String: Int])?["failures"] == 1)
        try #require(Self.containsFile("new-b.pdf", under: root.appending(path: "B")))
        #expect(controller.lastSuccessfulTimestampForTesting() == previousTime)
        #expect(defaults.data(forKey: summaryKey) == previousSummary)
        let firstChanges = await controller.terminalResponse(["changes", "--run", firstID])
        let firstChangesJSON = try #require(JSONSerialization.jsonObject(with: firstChanges.json) as? [String: Any])
        let firstRows = try #require(firstChangesJSON["items"] as? [[String: Any]])
        try #require(firstRows.contains { $0["courseId"] as? String == "2" && $0["name"] as? String == "new-b.pdf" })
        try #require(firstRows.contains { $0["courseId"] as? String == "2" && $0["name"] as? String == "failed-b.pdf" })
        MoodleRecordingProtocol.setFiles(token: token,
            files: [1: ["first-a.pdf", "new-a.pdf"], 2: ["old-b.pdf", "new-b.pdf", "failed-b.pdf"]])
        controller.synchronizeCourse(1)
        await controller.waitForSyncForTesting()
        #expect(Self.containsFile("new-a.pdf", under: root.appending(path: "A")))
        if case .partial(let aggregate) = controller.syncState {
            #expect(aggregate.failures == 1)
        } else {
            Issue.record("The course A run hid course B's failure: \(controller.syncState)")
        }
        #expect(controller.lastSuccessfulTimestampForTesting() == previousTime, "A partial aggregate must not be saved as successful")
        #expect(defaults.data(forKey: summaryKey) == previousSummary, "The last successful summary must survive a partial aggregate")
        let runs = await controller.terminalResponse(["runs"])
        let runsJSON = try #require(JSONSerialization.jsonObject(with: runs.json) as? [String: Any])
        let items = try #require(runsJSON["items"] as? [[String: Any]])
        let secondID = try #require(items.first?["runId"] as? String)
        #expect(secondID != firstID)
        let changes = await controller.terminalResponse(["changes", "--run", secondID])
        let changesJSON = try #require(JSONSerialization.jsonObject(with: changes.json) as? [String: Any])
        let rows = try #require(changesJSON["items"] as? [[String: Any]])
        #expect(rows.contains { $0["courseId"] as? String == "1" && $0["name"] as? String == "new-a.pdf" })
        #expect(!rows.contains { $0["courseId"] as? String == "2" })
    }

    private static func containsFile(_ name: String, under folder: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return false }
        for case let file as URL in enumerator where file.lastPathComponent == name {
            if (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { return true }
        }
        return false
    }

}

/// A local download endpoint; one named file returns an HTTP failure, without changing the
/// response of the Moodle course-list fixture or requiring network access.
private final class CourseDownloadProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let failed = url.lastPathComponent == "failed-b.pdf"
        let response = HTTPURLResponse(url: url, statusCode: failed ? 404 : 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Length": failed ? "0" : "1"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !failed { client?.urlProtocol(self, didLoad: Data("x".utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
