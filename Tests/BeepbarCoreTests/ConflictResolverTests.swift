import Foundation
import Testing
@testable import BeepbarCore

struct ConflictResolverTests {
    @Test func keepsLocalAndAdvancesBaseline() async throws {
        let fixture = try await conflictFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try await fixture.resolver.keepLocal(id: fixture.conflict.id)
        #expect(try String(contentsOf: fixture.destination, encoding: .utf8) == "local")
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).isEmpty)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: "file")?.sha256 == fixture.conflict.remoteSHA256)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: ".beepbar/conflicts/\(fixture.conflict.id.uuidString)").path))
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: ".beepbar/conflicts").path))
    }

    /// Only emptied folders go (#511): anything else in the conflict's folder stays, and so do its parents.
    @Test func discardingAConflictKeepsAFolderThatHoldsAnotherFile() async throws {
        let fixture = try await conflictFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let folder = fixture.root.appending(path: ".beepbar/conflicts/\(fixture.conflict.id.uuidString)")
        try Data("mine".utf8).write(to: folder.appending(path: "other.txt"))
        try await fixture.resolver.keepLocal(id: fixture.conflict.id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["other.txt"])
    }

    @Test func usesRemoteOnlyWhenLocalIsUnchanged() async throws {
        let fixture = try await conflictFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(remoteID: fixture.conflict.remoteID, relativePath: fixture.conflict.relativePath, sha256: "old-base", remoteRevision: "1", courseID: 12, moduleID: 34))
        #expect(try await fixture.resolver.useRemote(id: fixture.conflict.id) == .installedReplacing)
        #expect(try String(contentsOf: fixture.destination, encoding: .utf8) == "remote")
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).isEmpty)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.conflict.remoteID)?.courseID == 12)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: fixture.conflict.remoteID)?.moduleID == 34)
    }

    #if os(Windows)
    /// "Use the teacher's version" with the file open in a reader: refused with nothing changed, and it works once closed.
    @Test func usesRemoteOnceTheFileOpenElsewhereIsClosed() async throws {
        let fixture = try await conflictFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try await whileOpenElsewhere(fixture.destination, forWriting: false) {
            await #expect(throws: FileStoreError.fileInUse) { _ = try await fixture.resolver.useRemote(id: fixture.conflict.id) }
        }
        #expect(try String(contentsOf: fixture.destination, encoding: .utf8) == "local")
        #expect(try await fixture.database.pendingOperations().isEmpty)
        #expect(try stagedFiles(fixture.root).isEmpty)
        #expect(try await fixture.resolver.useRemote(id: fixture.conflict.id) == .installedReplacing)
        #expect(try String(contentsOf: fixture.destination, encoding: .utf8) == "remote")
    }
    #else
    /// The refusal Windows gives for a file open elsewhere, raised before the swap: every attempt left its staged copy behind.
    @Test func aRefusedUseRemoteLeavesNoStagedCopyBehind() async throws {
        let fixture = try await conflictFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let failure = InstallFailure(.fileInUse)
        let resolver = try resolver(fixture.root, fixture.database, failingInstallWith: failure)

        for _ in 1...2 {
            await #expect(throws: FileStoreError.fileInUse) { _ = try await resolver.useRemote(id: fixture.conflict.id) }
        }
        #expect(try stagedFiles(fixture.root).isEmpty)
        #expect(try await fixture.database.pendingOperations().isEmpty)
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).map(\.id) == [fixture.conflict.id])
        #expect(try await fixture.store.conflictArtifact(at: fixture.conflict.incomingPath)?.sha256 == fixture.conflict.remoteSHA256)
        #expect(try String(contentsOf: fixture.destination, encoding: .utf8) == "local")

        failure.clear()
        #expect(try await resolver.useRemote(id: fixture.conflict.id) == .installedReplacing)
        #expect(try String(contentsOf: fixture.destination, encoding: .utf8) == "remote")
        #expect(try stagedFiles(fixture.root).isEmpty)
    }

    /// Any other failure leaves the journal row, and recovery finishes the install from the staged copy.
    @Test func anInterruptedUseRemoteKeepsWhatRecoveryNeeds() async throws {
        let fixture = try await conflictFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let resolver = try resolver(fixture.root, fixture.database, failingInstallWith: InstallFailure(.ioFailure))

        await #expect(throws: FileStoreError.ioFailure) { _ = try await resolver.useRemote(id: fixture.conflict.id) }
        let pending = try await fixture.database.pendingOperations()
        #expect(pending.count == 1)
        #expect(try stagedFiles(fixture.root).map { ".beepbar/staging/" + $0 } == pending.map(\.stagePath.value))

        let report = try await RecoveryCoordinator(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.store).recover()
        #expect(report.unresolved.isEmpty)
        #expect(try String(contentsOf: fixture.destination, encoding: .utf8) == "remote")
    }
    #endif

    private func stagedFiles(_ root: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.appending(path: ".beepbar/staging").path)
    }

    @Test func usesRemoteAfterAnotherLocalEditLeavesExactlyOneOpenConflict() async throws {
        let fixture = try await conflictFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try Data("local again".utf8).write(to: fixture.destination)

        let outcome = try await fixture.resolver.useRemote(id: fixture.conflict.id)
        guard case .conflict(let replacement) = outcome else {
            Issue.record("expected a new conflict for the re-edited file, got \(outcome)")
            return
        }

        #expect(replacement.id != fixture.conflict.id)
        #expect(try String(contentsOf: fixture.destination, encoding: .utf8) == "local again")
        #expect(try await fixture.store.inspect(fixture.conflict.relativePath) == .present(sha256: try #require(replacement.localSHA256)))

        let open = try await fixture.database.conflicts(rootID: fixture.rootID)
        #expect(open.map(\.id) == [replacement.id])
        #expect(try await fixture.database.conflict(id: fixture.conflict.id) == nil)
        #expect(try await fixture.database.pendingOperations(rootID: fixture.rootID).isEmpty)

        #expect(try await fixture.store.conflictArtifact(at: fixture.conflict.incomingPath) == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: fixture.conflict.incomingPath.value).path))
        #expect(try await fixture.store.conflictArtifact(at: replacement.incomingPath)?.sha256 == replacement.remoteSHA256)
        #expect(try String(contentsOf: fixture.root.appending(path: replacement.incomingPath.value), encoding: .utf8) == "remote")
    }

    private func conflictFixture() async throws -> (root: URL, rootID: UUID, database: SyncDatabase, store: FileStore, destination: URL, conflict: ConflictRecord, resolver: ConflictResolver) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let destination = root.appending(path: "Course/notes.txt")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("local".utf8).write(to: destination)
        let store = try FileStore(root: root)
        let stage = try await store.createStage()
        try await store.write(Data("remote".utf8), to: stage)
        let artifact = try await store.finalize(stage)
        let coordinator = SyncTransactionCoordinator(database: database, fileStore: store)
        let outcome = try await coordinator.install(rootID: rootID, remoteID: "file", destination: RelativePath("Course/notes.txt"), expectedLocal: .missing, remote: RemoteState(sha256: artifact.sha256, revision: "2"), artifact: artifact)
        guard case .conflict(let conflict) = outcome else { throw FixtureError.missingConflict }
        return (root, rootID, database, store, destination, conflict, ConflictResolver(database: database, fileStore: store, gate: RootOperationGate()))
    }

    #if !os(Windows)
    private func resolver(_ root: URL, _ database: SyncDatabase, failingInstallWith failure: InstallFailure) throws -> ConflictResolver {
        let store = try FileStore(root: root, beforeMove: nil, beforeSwap: { _ in try failure.fire() })
        return ConflictResolver(database: database, fileStore: store, gate: RootOperationGate())
    }
    #endif

    private enum FixtureError: Error { case missingConflict }
}

#if !os(Windows)
/// What the next install throws just before it swaps the two files, until cleared.
private final class InstallFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var error: FileStoreError?
    init(_ error: FileStoreError) { self.error = error }
    func clear() { lock.withLock { error = nil } }
    func fire() throws { if let error = lock.withLock({ self.error }) { throw error } }
}
#endif
