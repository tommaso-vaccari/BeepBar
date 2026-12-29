@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// #581: a 4.0.x root has no recorded owner. A matching course-list credential does not
/// establish the ownership of its existing database rows, conflict artifacts or journals.
@Suite(.timeLimit(.minutes(1)))
struct EngineLegacyRootIsolationTests {
    private struct LegacyRoot {
        let directory: URL
        let root: URL
        let database: SyncDatabase
        let rootID: UUID
        let scope: SyncScope
        let baseline: Baseline
        let conflict: ConflictRecord
        let operation: PendingOperation

        static func make() async throws -> LegacyRoot {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-root-\(UUID())", isDirectory: true)
            let root = directory.appendingPathComponent("materials", isDirectory: true)
            try FileManager.default.createDirectory(at: root.appending(path: "Owner A course"), withIntermediateDirectories: true)
            do {
                let database = try SyncDatabase(url: directory.appending(path: "state.sqlite"), durability: .unflushed)
                let rootID = UUID()
                try await database.registerRoot(id: rootID, canonicalPath: root.path)
                let scope = SyncScope(rootID: rootID, courseID: 1, displayName: "Course", localFolder: "Owner A course", enabled: true)
                try await database.upsertScope(scope)
                let store = try FileStore(root: root)
                let tracked = try RelativePath("Owner A course/tracked.txt")
                try Data("A's tracked material".utf8).write(to: root.appending(path: tracked.value))
                guard case .present(let trackedHash) = try await store.inspect(tracked) else { throw FixtureError.missingTrackedFile }
                let baseline = Baseline(remoteID: "tracked-file", relativePath: tracked, sha256: trackedHash, remoteRevision: "1")
                try await database.upsertBaseline(rootID: rootID, baseline: baseline)
                let destination = try RelativePath("Owner A course/notes.txt")
                try Data("A's edit".utf8).write(to: root.appending(path: destination.value))
                let conflictStage = try await store.createStage()
                try await store.write(Data("A's remote version".utf8), to: conflictStage)
                let conflictArtifact = try await store.finalize(conflictStage)
                let outcome = try await SyncTransactionCoordinator(database: database, fileStore: store).install(
                    rootID: rootID, remoteID: "conflicting-file", destination: destination,
                    expectedLocal: .missing, remote: RemoteState(sha256: conflictArtifact.sha256, revision: "2"), artifact: conflictArtifact)
                guard case .conflict(let createdConflict) = outcome,
                      let conflict = try await database.conflicts(rootID: rootID).first(where: { $0.id == createdConflict.id }) else {
                    throw FixtureError.missingConflict
                }
                let stage = try await store.createStage()
                try await store.write(Data("A's interrupted download".utf8), to: stage)
                let artifact = try await store.finalize(stage)
                let operation = PendingOperation(rootID: rootID, remoteID: "interrupted-file",
                    destination: try RelativePath("Owner A course/interrupted.txt"), stagePath: artifact.stagePath,
                    expectedLocal: .missing, remoteSHA256: artifact.sha256, remoteRevision: "2")
                try await database.beginOperation(operation)
                return LegacyRoot(directory: directory, root: root, database: database, rootID: rootID,
                                  scope: scope, baseline: baseline, conflict: conflict, operation: operation)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }

        enum FixtureError: Error { case missingConflict, missingTrackedFile }

        func platform(_ fakes: FakePlatform, cache: CourseListSnapshotStore? = nil) -> EnginePlatform {
            var platform = fakes.platform
            let services = EngineRootServices(database: database)
            platform.courseListCache = cache
            platform.courseScopes = services.scopes
            platform.rootAccess = IdentityRootAccess()
            let transport = FixtureHTTPTransport { request in
                Issue.record("Unexpected network request for legacy-root test")
                return (HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
            }
            platform.syncRunner = { site in
                let policy = site.serverPolicy
                return services.runner(apiClient: WeBeepAPIClient(policy: policy, transport: transport),
                                       downloader: RemoteDownloader(transport: transport, policy: policy))
            }
            return platform
        }

        func verifyPreserved(since before: SyncDatabaseWriteCounters) async throws {
            let after = await database.writeCounters()
            #expect(after.since(before) == SyncDatabaseWriteCounters())
            #expect(try await database.scopes(rootID: rootID) == [scope])
            #expect(try await database.baselines(rootID: rootID) == [baseline.remoteID: baseline])
            #expect(try await database.conflicts(rootID: rootID) == [conflict])
            #expect(try await database.pendingOperations(rootID: rootID) == [operation])
            #expect((try? String(contentsOf: root.appending(path: baseline.relativePath.value), encoding: .utf8)) == "A's tracked material")
            #expect((try? String(contentsOf: root.appending(path: conflict.relativePath.value), encoding: .utf8)) == "A's edit")
            #expect((try? String(contentsOf: root.appending(path: conflict.incomingPath.value), encoding: .utf8)) == "A's remote version")
            #expect((try? String(contentsOf: root.appending(path: operation.stagePath.value), encoding: .utf8)) == "A's interrupted download")
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: operation.destination.value).path))
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }

    private func shutdown(_ engine: BeepbarEngine, _ events: EventRecorder) async {
        engine.requestShutdown()
        await EngineCoursesTests().until(engine, events) { $0.isShutDown }
        #expect(engine.snapshot().isShutDown)
    }

    @Test func launchDoesNotExposeLegacyScopesOrChoices() async throws {
        let fixture = try await LegacyRoot.make()
        defer { fixture.remove() }
        let fakes = FakePlatform(token: "synthetic-B")
        fakes.settings.set(.string(fixture.root.path), for: EngineSettings.Key.rootPath)
        fakes.settings.set(.string(fixture.rootID.uuidString), for: EngineSettings.Key.rootID)
        let support = fixture.directory.appendingPathComponent("support", isDirectory: true)
        let cache = CourseListSnapshotStore(durability: .unflushed) { support }
        // B's credential and course IDs can match the cache while the folder state is A's.
        try await cache.save([remoteCourse(1, "Course")],
            identity: CourseListSnapshot.Identity(siteID: MoodleSite.polimi.id, rootID: fixture.rootID, token: "synthetic-B"),
            now: fakes.clock.now())
        let before = await fixture.database.writeCounters()
        let engine = BeepbarEngine(config: EngineConfig(), platform: fixture.platform(fakes, cache: cache))
        let events = EventRecorder()
        engine.setObserver { events.record($0, $1) }
        await EngineCoursesTests().askForSavedCourses(engine, events)
        #expect(!engine.snapshot().courses.courses.isEmpty)
        #expect(!engine.snapshot().courses.courses.contains { $0.folder == fixture.scope.localFolder })
        if case .conflicts = engine.snapshot().sync.phase {
            Issue.record("The unknown legacy owner's conflicts were restored on launch")
        }
        await shutdown(engine, events)
        try await fixture.verifyPreserved(since: before)
    }

    @Test func selectingLegacyRootAfterValidatedLoginDoesNotRecoverIt() async throws {
        let fixture = try await LegacyRoot.make()
        defer { fixture.remove() }
        let fakes = FakePlatform()
        fakes.validator.answer("synthetic-B", .success(WeBeepSiteInfo(userID: 2, siteURL: MoodleSite.polimi.baseURL, availableFunctions: [])))
        let engine = BeepbarEngine(config: EngineConfig(), platform: fixture.platform(fakes))
        let events = EventRecorder()
        engine.setObserver { events.record($0, $1) }
        await engine.settleLaunch()
        let callback = try #require(URL(string: "moodlemobile://token=" + Data("site:::synthetic-B".utf8).base64EncodedString()))
        #expect(engine.submit(.completeLogin(callbackURL: callback, cookies: [])) == .ok)
        await EngineCoursesTests().until(engine, events) { $0.account.userID == 2 }
        try #require(engine.snapshot().account.state == .connected)

        let before = await fixture.database.writeCounters()
        let generation = engine.snapshot().generation
        if engine.submit(.setRoot(fixture.root.path)) == .ok {
            await events.waitForGeneration(generation + 1)
            await engine.courseRuntime.rootTask?.value
        }
        #expect(engine.snapshot().settings.rootID != fixture.rootID)
        await shutdown(engine, events)
        try await fixture.verifyPreserved(since: before)
    }

    @Test func switchingSiteDoesNotDisableLegacyScopes() async throws {
        let fixture = try await LegacyRoot.make()
        defer { fixture.remove() }
        let fakes = FakePlatform()
        fakes.settings.set(.string(fixture.root.path), for: EngineSettings.Key.rootPath)
        fakes.settings.set(.string(fixture.rootID.uuidString), for: EngineSettings.Key.rootID)
        let engine = BeepbarEngine(config: EngineConfig(), platform: fixture.platform(fakes))
        let events = EventRecorder()
        engine.setObserver { events.record($0, $1) }
        await engine.settleLaunch()
        let before = await fixture.database.writeCounters()
        let generation = engine.snapshot().generation
        #expect(engine.submit(.updateSettings([.moodleSite(MoodleSite.unipd[0].id)])) == .ok)
        await events.waitForGeneration(generation + 1)
        await engine.awaitScopeWrites()
        await shutdown(engine, events)
        try await fixture.verifyPreserved(since: before)
    }
}
