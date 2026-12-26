@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// «Abandon» is on the page whose materials may be listing: it waits for that short read, as the
/// recovery it precedes does, instead of failing with `busy`, which no screen reports (#823).
@Suite(.timeLimit(.minutes(1)))
struct SyncRunnerAbandonTests {
    private actor Held {
        var lease: Lease?
        private(set) var waited = false
        func hold(_ lease: Lease) { self.lease = lease }
        func release() async {
            waited = true
            await lease?.release()
        }
    }

    @Test func abandonWaitsForTheMaterialsListing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Abandon-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let held = Held()
        // The wait itself ends the listing: no clock involved.
        let gate = RootOperationGate(sleep: { _ in await held.release() })
        let database = try SyncDatabase(url: directory.appendingPathComponent("state.sqlite"), durability: .unflushed)
        let policy = MoodleSite.site(id: nil).serverPolicy
        let transport = FixtureHTTPTransport(response: { request in
            Issue.record("abandoning needs no network")
            return (HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        })
        let runner = EngineRootServices(database: database, gate: gate).runner(
            apiClient: WeBeepAPIClient(policy: policy, transport: transport),
            downloader: RemoteDownloader(transport: transport, policy: policy))
        await held.hold(try await gate.acquire(.listingMaterials(UUID())))

        try await runner.abandonPendingModuleMoves(rootID: UUID(), rootPath: directory.path)

        #expect(await held.waited)
        #expect(await gate.currentOperation() == nil)
    }
}
