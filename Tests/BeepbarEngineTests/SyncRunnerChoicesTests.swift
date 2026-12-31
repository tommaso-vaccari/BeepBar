@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// What a pending choice carries from the database: all that `beepbar conflicts` prints (#918, step 2.1).
@Suite(.timeLimit(.minutes(1)))
struct SyncRunnerChoicesTests {
    @Test func everyKindOfChoiceCarriesItsFileAndPaths() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Choices-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try SyncDatabase(url: directory.appendingPathComponent("state.sqlite"), durability: .unflushed)
        let root = UUID()
        let hash = String(repeating: "a", count: 64)
        try await database.upsertBaseline(rootID: root, baseline: Baseline(
            remoteID: "conflicted", relativePath: try RelativePath("Course/a.pdf"), sha256: hash, remoteRevision: "1", courseID: 101, moduleID: 1))
        try await database.insertConflict(ConflictRecord(
            id: UUID(), rootID: root, remoteID: "conflicted", relativePath: try RelativePath("Course/a.pdf"),
            incomingPath: try RelativePath("Course/a (incoming).pdf"), baseSHA256: hash, localSHA256: hash, remoteSHA256: hash,
            remoteRevision: "2", detectedAt: Date(timeIntervalSince1970: 1), status: .open))
        let kinds: [(RemoteChange.Kind, String, String?)] = [
            (.moved, "moved", "Course/new/moved.pdf"), (.removed, "removed", nil), (.reuploaded, "reuploaded", "Course/copy.pdf"),
        ]
        _ = try await database.reconcileRemoteChanges(rootID: root, courseIDs: [101], desired: try kinds.enumerated().map { index, entry in
            RemoteChange(
                rootID: root, courseID: 101, remoteID: entry.1, kind: entry.0, relativePath: try RelativePath("Course/\(entry.1).pdf"),
                targetPath: try entry.2.map { try RelativePath($0) }, newRemoteID: entry.0 == .reuploaded ? "copy" : nil,
                localSHA256: hash, isLocallyModified: true, detectedAt: Date(timeIntervalSince1970: Double(index + 2)))
        })
        let policy = MoodleSite.site(id: nil).serverPolicy
        let transport = FixtureHTTPTransport(response: { request in
            Issue.record("reading the choices needs no network")
            return (HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        })
        let runner = EngineRootServices(database: database, gate: RootOperationGate()).runner(
            apiClient: WeBeepAPIClient(policy: policy, transport: transport),
            downloader: RemoteDownloader(transport: transport, policy: policy))

        let choices = try await runner.pendingChoices(rootID: root).choices

        #expect(choices.map(\.remoteID) == ["conflicted", "moved", "removed", "reuploaded"])
        #expect(choices.map(\.courseID) == [101, 101, 101, 101])
        #expect(choices.map(\.incomingPath) == ["Course/a (incoming).pdf", nil, nil, nil])
        #expect(choices.map(\.targetPath) == [nil, "Course/new/moved.pdf", nil, "Course/copy.pdf"])
    }
}
