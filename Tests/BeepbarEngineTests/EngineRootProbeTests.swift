import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Which folders answer, decided by the test: a dead one is asked and, once its gate opens, says no. A gate
/// left closed is a probe that has not ended yet.
final class FolderAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private var gates: [String: PlainGate] = [:]
    private var asked: [String] = []
    private let firstAsk = AsyncStream<String>.makeStream()

    /// `path` does not answer from now on. The probe of it ends when the returned gate opens.
    @discardableResult
    func kill(_ path: String, ended: Bool = true) -> PlainGate {
        let gate = PlainGate()
        if ended { gate.open() }
        lock.withLock { gates[path] = gate }
        return gate
    }

    func answers(_ path: String) async -> Bool {
        let gate = lock.withLock { asked.append(path); return gates[path] }
        firstAsk.continuation.yield(path)
        guard let gate else { return true }
        await gate.wait()
        return false
    }

    var paths: [String] { lock.withLock { asked } }

    /// Returns once `path` has been asked.
    func wasAsked(_ path: String) async {
        for await asked in firstAsk.stream where asked == path { return }
    }
}

/// A folder on a dead drive is given up on instead of keeping BeepBar busy until the restart (#918 C3).
@Suite(.timeLimit(.minutes(1)))
struct EngineRootProbeTests {
    private let unreachable = RootOwnershipMessages.unavailable(.folderNotReachable)

    private func folder(_ h: RunHarness, _ name: String) throws -> String {
        let url = h.install.root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    @Test func aDeadConfiguredFolderIsSaidUnreachableAndNothingStaysBusy() async throws {
        let answers = FolderAnswers()
        let h = try await RunHarness.make(withAccess: true, prepare: { answers.kill($0.root.path) }, folderAnswers: answers)
        defer { h.remove() }
        #expect(h.snapshot.root.state == .unavailable(.folderNotReachable))
        #expect(h.snapshot.courses.rootError == unreachable)
        #expect(h.engine.submit(.startSync(.all)) != .busy)
    }

    /// The case that had no way out: the choice waits behind the probe of the configured folder, and wins.
    @Test func aFolderChosenWhileTheConfiguredOneIsSilentIsAdopted() async throws {
        let answers = FolderAnswers()
        var gate: PlainGate?
        let h = try await RunHarness.make(confirm: false, withAccess: true, prepare: { gate = answers.kill($0.root.path, ended: false) }, folderAnswers: answers)
        defer { h.remove() }
        let other = try folder(h, "other")
        try #require(h.engine.submit(.refreshCourses) == .ok)
        await answers.wasAsked(h.install.root.path)

        try #require(h.engine.submit(.setRoot(other)) == .ok)
        #expect(h.engine.submit(.startSync(.all)) == .busy)
        gate?.open()
        await h.until { $0.settings.rootPath == other && $0.root.state == .authorized }
    }

    @Test func aDeadFolderChosenLeavesTheOpenOneAndTheNextChoiceWorks() async throws {
        let answers = FolderAnswers()
        let h = try await RunHarness.make(withAccess: true, folderAnswers: answers)
        defer { h.remove() }
        let dead = try folder(h, "dead")
        let alive = try folder(h, "alive")
        answers.kill(dead)

        try #require(h.engine.submit(.setRoot(dead)) == .ok)
        await h.until { $0.courses.rootError == unreachable }
        #expect(h.snapshot.settings.rootPath == h.install.root.path)
        #expect(h.snapshot.root.state == .authorized)
        #expect(h.install.access.pickedPaths.contains(dead) == false)

        try #require(h.engine.submit(.setRoot(alive)) == .ok)
        await h.until { $0.settings.rootPath == alive }
    }

    @Test func aConfirmationOfADeadFolderCanBeGivenAgain() async throws {
        let answers = FolderAnswers()
        let h = try await RunHarness.make(withAccess: true, folderAnswers: answers)
        defer { h.remove() }
        let other = try folder(h, "not-empty")
        try Data("x".utf8).write(to: URL(fileURLWithPath: other).appendingPathComponent("notes.txt"))
        try #require(h.engine.submit(.setRoot(other)) == .ok)
        await h.until { $0.root.confirmation != nil }
        let confirmation = try #require(h.snapshot.root.confirmation)
        answers.kill(other)

        try #require(h.engine.submit(.confirmRootOwnership(confirmation)) == .ok)
        await h.until { $0.courses.rootError == unreachable }
        #expect(h.snapshot.root.confirmation == confirmation)
    }

    @Test func theSilentConfiguredFolderChosenWithoutAnIdentitySaysSo() async throws {
        let answers = FolderAnswers()
        let h = try await RunHarness.make(confirm: false, withAccess: true, prepare: { answers.kill($0.root.path) }, folderAnswers: answers)
        defer { h.remove() }
        try #require(h.engine.submit(.setRoot(h.install.root.path)) == .ok)
        await h.until { $0.courses.rootError == unreachable }
    }

    /// The part a fake scope store would hide: the folders already recorded are examined, a silent one is not.
    @Test func aSilentRecordedFolderIsNeverExamined() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        let new = try folder(h, "new")
        let answers = FolderAnswers()
        answers.kill(h.install.root.path)
        let examined = ExaminedPaths()
        let scopes = SyncDatabaseCourseScopes(
            database: h.install.database, gate: RootOperationGate(), rootAnswers: { await answers.answers($0) },
            identity: { examined.add($0); return FileStore.directoryIdentity(atPath: $0) })

        let root = try await scopes.canonicalRoot(for: AccessibleRoot(path: new))

        #expect(root.path == new)
        #expect(answers.paths == [h.install.root.path])
        #expect(examined.paths == [new])
    }

    @Test func theProbeGivesUpOnAFolderThatDoesNotAnswer() async {
        let blocked = DispatchSemaphore(value: 0)
        #expect(await RootProbe.answers("/anything", within: 0.005, touch: { _ in blocked.wait() }) == false)
        blocked.signal()
        #expect(await RootProbe.answers("/anything", touch: { _ in }) == true)
    }

    /// Both apps must ask the real drive: only tests replace the answer.
    @Test func noHostReplacesTheAnswer() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        var found: [String] = []
        for case let file as URL in FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)! where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            if text.contains("rootAnswers"), !["Engine.swift", "Root.swift", "Ownership.swift"].contains(file.lastPathComponent) { found.append(file.lastPathComponent) }
        }
        #expect(found.isEmpty)
    }
}

private final class ExaminedPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func add(_ path: String) { lock.withLock { all.append(path) } }
    var paths: [String] { lock.withLock { all } }
}
