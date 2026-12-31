@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

import BeepbarHeadlessSwift

#if os(Windows)
let shimRoot = "C:\\picked"
#else
let shimRoot = "/picked"
#endif

/// A C ABI engine over fakes, on any platform: what `beepbar_engine_create` does on Windows, with its own slot.
final class ShimHarness: @unchecked Sendable {
    let slot: EngineSlot
    let fakes: FakePlatform
    let api = FakeCourseAPI()
    let access = FakeRootAccess()
    /// Replaces `access` when a test needs to know the resolution started.
    var rootAccess: (any RootAccess)?
    /// Set both before `create` to test what the host reports; `fakes` otherwise.
    var hostNetwork: HostNetworkStatus?
    var hostPower: HostPowerStatus?
    let runner = FakeSyncRunner()
    /// Set before `create`; the file commands are unsupported otherwise.
    var materials: (any MaterialsStore)?
    /// Set before `create`; the organize commands are unsupported otherwise.
    var folders: (@Sendable (MoodleSite) -> any CourseFolderStore)?
    /// Set before `create`; the recordings are unsupported otherwise.
    var recordings: RecordingsPlatform?
    /// The agent CLI's site: never the real one. An enrolment nobody set is a failure.
    let moodle = FakeMoodle()
    var enrolment: any AgentCLIEnrolment = NeverEnrols()
    let scopes = MemoryCourseScopes()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("beepbar-shim-\(UUID().uuidString)", isDirectory: true)
    let settingsFile = CountingSettingsFile()
    /// One element per delivered RUN_ENDED, after `record`. Waiting on it cannot miss one, as a wait on a
    /// generation can: several events share a generation.
    let runsEnded = AsyncStream.makeStream(of: Void.self)

    init(slot: EngineSlot = EngineSlot(), token: String? = nil) {
        self.slot = slot
        fakes = FakePlatform(token: token)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    var environment: EngineEnvironment {
        let directory = directory
        var environment = EngineEnvironment(
            clock: fakes.clock, log: fakes.log, network: hostNetwork ?? fakes.network, power: hostPower ?? fakes.power, credentials: fakes.credentials,
            settingsFile: settingsFile, accountValidator: { [validator = fakes.validator] _ in validator },
            courseAPI: { [api] _ in api }, courseListDirectory: { directory }, courseScopes: scopes, rootAccess: rootAccess ?? access,
            syncRunner: { [runner] _ in runner }, materials: materials,
            courseFolders: folders)
        if let recordings { environment.recordings = { _ in recordings } }
        environment.agentMoodle = { [moodle] _ in moodle }
        environment.agentDownloader = { _ in
            RemoteDownloader(transport: FixtureHTTPTransport(response: { request in
                (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "10"])!, Data("0123456789".utf8))
            }))
        }
        environment.agentEnrolment = { [enrolment] _ in enrolment }
        return environment
    }

    var agentDownloads: URL { directory.appendingPathComponent("downloads", isDirectory: true) }
    var agentLog: URL { directory.appendingPathComponent("agent.log") }

    func create() throws -> UnsafeMutableRawPointer {
        let handle = try EngineFactory.make(language: .italian, slot: slot, downloadsFolder: agentDownloads, logFile: agentLog) { environment }.get()
        return Unmanaged.passRetained(handle).toOpaque()
    }

    /// Waits for the engine's start-up work, so a command cannot race the restore.
    func settle(_ engine: UnsafeMutableRawPointer) async throws {
        await (try #require(engineHandle(engine))).engine.settleLaunch()
    }

    /// The model's document, decoded, or nil when the read failed.
    func read(_ engine: UnsafeMutableRawPointer, _ model: ReadModelID, arg: Int64 = 0) -> [String: Any]? {
        var out: UnsafeMutablePointer<CChar>?
        guard beepbarEngineRead(engine, model.rawValue, arg, &out) == EngineStatus.ok.rawValue, let out else { return nil }
        defer { beepbarStringFree(out) }
        return (try? JSONSerialization.jsonObject(with: Data(String(cString: out).utf8))) as? [String: Any]
    }

    /// Waits on delivered events (not on the clock) until the model satisfies `condition`.
    func until(
        _ engine: UnsafeMutableRawPointer, _ events: EventRecorder, _ model: ReadModelID, arg: Int64 = 0, on event: EngineEvent? = nil, _ condition: ([String: Any]) -> Bool
    ) async throws {
        while true {
            let document = try #require(read(engine, model, arg: arg))
            if condition(document) { return }
            // With `event`, only what a host is told to read the model again for: a change without it never ends the wait.
            let next = UInt64(try #require(document["generation"] as? Int)) + 1
            if let event { await events.wait(for: event, generation: next) } else { await events.waitForGeneration(next) }
            try Task.checkCancellation()
        }
    }

    /// Records what the engine delivers, beside the C observer.
    func record(_ engine: UnsafeMutableRawPointer) throws -> EventRecorder {
        let handle = try #require(engineHandle(engine))
        let recorder = EventRecorder()
        let gate = handle.gate
        let ended = runsEnded.continuation
        handle.engine.setObserver { event, generation in
            gate.deliver(event, generation)
            if event == .runEnded { ended.yield() }
            recorder.record(event, generation)
        }
        return recorder
    }

    func destroyAndWaitForRelease(_ engine: UnsafeMutableRawPointer) async {
        beepbarEngineDestroy(engine)
        await withCheckedContinuation { continuation in slot.whenFree { continuation.resume() } }
    }
}

struct NeverEnrols: AgentCLIEnrolment {
    func enrolSelf(courseID: Int64, instanceID: Int64, key: String?, token: String) async throws {
        Issue.record("nothing was confirmed")
    }
}

/// The sync database's side of the courses slice, in memory.
final class MemoryCourseScopes: CourseScopeStore, @unchecked Sendable {
    private let lock = NSLock()
    private var roots: [String: UUID] = [:]
    private var rows: [UUID: [Int64: SyncScope]] = [:]
    private var owners: [UUID: SyncRootOwner] = [:]
    /// Folders `createOwnedRoot` refuses when it requires an empty one.
    var nonEmptyPaths: Set<String> = []

    /// Records `path` as the folder of another account.
    func give(_ path: String, to owner: SyncRootOwner) {
        lock.withLock {
            let id = UUID()
            roots[path] = id
            owners[id] = owner
        }
    }

    func adoptRoot(_ root: AccessibleRoot) async throws -> UUID {
        lock.withLock {
            let id = roots[root.path] ?? UUID()
            roots[root.path] = id
            return id
        }
    }
    func recoverRoot(rootID: UUID, rootPath: String) async throws -> Bool { true }
    func scopes(rootID: UUID) async throws -> [SyncScope] { lock.withLock { (rows[rootID]?.values).map(Array.init) ?? [] } }
    func upsertScope(_ scope: SyncScope) async throws { lock.withLock { rows[scope.rootID, default: [:]][scope.courseID] = scope } }
    func disableScopes(rootID: UUID) async throws {
        lock.withLock {
            rows[rootID] = rows[rootID]?.mapValues {
                SyncScope(rootID: $0.rootID, courseID: $0.courseID, displayName: $0.displayName, localFolder: $0.localFolder, enabled: false)
            }
        }
    }
    func renameFolder(rootPath: String, rootID: UUID, courseID: Int64, from: String, to: String) async throws {}
    func hasPendingFolderRename(rootID: UUID) async -> Bool { false }
    func hasPendingRecovery(rootID: UUID) async throws -> Bool { false }
    func canonicalRoot(for root: AccessibleRoot) async throws -> AccessibleRoot { root }
    func classifyRoot(_ root: AccessibleRoot, owner: SyncRootOwner?) async throws -> SyncRootAccess {
        lock.withLock {
            guard let id = roots[root.path] ?? root.legacyPath.flatMap({ roots[$0] }) else { return .unregistered }
            guard let recorded = owners[id] else { return .unowned(id) }
            return recorded == owner ? .owned(id) : .differentOwner(id)
        }
    }
    func rootID(rootPath: String) async throws -> UUID? { lock.withLock { roots[rootPath] } }
    func rootOwner(rootID: UUID) async throws -> SyncRootOwner? { lock.withLock { owners[rootID] } }
    func createOwnedRoot(
        _ root: AccessibleRoot, owner: SyncRootOwner, requireEmpty: Bool, stillValid: @Sendable () async -> Bool
    ) async throws -> UUID? {
        guard await stillValid() else { return nil }
        return lock.withLock { () -> UUID? in
            guard roots[root.path] == nil, root.legacyPath.flatMap({ roots[$0] }) == nil,
                  !(requireEmpty && nonEmptyPaths.contains(root.path)) else { return nil }
            let id = UUID()
            roots[root.path] = id
            owners[id] = owner
            return id
        }
    }
    func bindRoot(id: UUID, owner: SyncRootOwner, stillValid: @Sendable () async -> Bool) async throws -> SyncRootAccess? {
        guard await stillValid() else { return nil }
        return lock.withLock {
            guard roots.values.contains(id) else { return .unregistered }
            if let recorded = owners[id] { return recorded == owner ? .owned(id) : .differentOwner(id) }
            owners[id] = owner
            return .owned(id)
        }
    }
}

/// `resolve` waits on `gate`, and says when it got there.
final class SignallingRootAccess: RootAccess, Sendable {
    let gate = PlainGate()
    private let entered = AsyncStream.makeStream(of: Void.self)

    func waitUntilEntered() async {
        var iterator = entered.stream.makeAsyncIterator()
        _ = await iterator.next()
    }
    func resolve(pickedPath: String) async throws -> AccessibleRoot {
        entered.continuation.yield()
        await gate.wait()
        return AccessibleRoot(path: pickedPath)
    }
}

/// Blocks the writing thread inside `replace` until opened: the write is synchronous, so only a thread can wait.
final class BlockingSettingsFile: SettingsFile, Sendable {
    private let door = DispatchSemaphore(value: 0)
    private let entered = AsyncStream.makeStream(of: Void.self)

    func waitUntilEntered() async {
        var iterator = entered.stream.makeAsyncIterator()
        _ = await iterator.next()
    }
    func open() { door.signal() }
    func read() throws -> Data? { nil }
    func replace(with data: Data) throws {
        entered.continuation.yield()
        door.wait()
    }
    func moveAsideCorrupt() throws {}
    func removeSetAside() throws {}
}

/// The saved list's folder, asked for synchronously by the store: the first request blocks until opened.
final class BlockingDirectory: @unchecked Sendable {
    private let door = DispatchSemaphore(value: 0)
    private let entered = AsyncStream.makeStream(of: Void.self)
    private let lock = NSLock()
    private var blocked = false
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("beepbar-list-\(UUID().uuidString)", isDirectory: true)

    func waitUntilEntered() async {
        var iterator = entered.stream.makeAsyncIterator()
        _ = await iterator.next()
    }
    func open() { door.signal() }
    func remove() { try? FileManager.default.removeItem(at: url) }
    func wait() -> URL {
        let first = lock.withLock { () -> Bool in
            defer { blocked = true }
            return !blocked
        }
        if first {
            entered.continuation.yield()
            door.wait()
        }
        return url
    }
}
