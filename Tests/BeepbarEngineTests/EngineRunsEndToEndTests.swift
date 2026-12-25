@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Windows)
import WinSDK
#endif

/// The engine over the real Core coordinator, a real database and folder, and a synthetic Moodle
/// (the sync oracle's shape): cancel mid-transfer, a restart after a cancelled run, the excluded
/// update acknowledgement of #410, and the opt-in B5 measurements. No network, no timers.
final class RunUpstream: @unchecked Sendable {
    private let lock = NSLock()
    /// course * 1_000_000 + file index. The tests that name a bare index mean course 1.
    private var contents: [Int: String] = [:]
    private var stalled: Set<Int> = []
    private var downloads = 0
    private var hidesModule = false
    private let stallStarted = AsyncStream<Int>.makeStream()

    let host: String

    init(files: Int, courses: Int = 1, size: Int = 8, host: String) {
        self.host = host
        for course in 1...courses { for index in 0..<files { contents[course * 1_000_000 + index] = Self.text(index, size: size) } }
    }

    static func text(_ index: Int, size: Int, version: Int = 1) -> String {
        "f\(index)v\(version)" + String(repeating: "x", count: size)
    }

    /// Files Moodle no longer lists; `hidesModule` leaves the whole module out.
    func remove(_ index: Int) { lock.withLock { contents[1_000_000 + index] = nil } }
    func hideModule(_ hidden: Bool) { lock.withLock { hidesModule = hidden } }
    func set(_ index: Int, _ text: String) { lock.withLock { contents[1_000_000 + index] = text } }
    func stall(_ indexes: Set<Int>) { lock.withLock { stalled = indexes } }
    var downloadCount: Int { lock.withLock { downloads } }
    var stalls: AsyncStream<Int> { stallStarted.stream }
    func yieldStall(_ index: Int) { stallStarted.continuation.yield(index) }

    static func hash(_ text: String) -> String {
        let hex = text.utf8.map { String($0, radix: 16) }.joined()
        return String((String(repeating: "0", count: 40) + hex).suffix(40))
    }

    /// nil = never answers (a transfer in progress until it is cancelled).
    func respond(_ request: URLRequest) -> (HTTPURLResponse, Data)? {
        let url = request.url!
        let json = ["Content-Type": "application/json"]
        if request.httpMethod == "POST" {
            let body = String(decoding: request.httpBody ?? Self.read(request.httpBodyStream), as: UTF8.self)
            if body.contains("core_webservice_get_site_info") {
                let info = #"{"userid":7,"siteurl":"https://\#(host)","functions":[{"name":"core_enrol_get_users_courses"},{"name":"core_course_get_contents"}]}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: json)!, Data(info.utf8))
            }
            let course = body.split(separator: "&").first { $0.hasPrefix("courseid=") }.flatMap { Int($0.dropFirst(9)) } ?? 1
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: json)!, listing(course: course))
        }
        let parts = url.path.split(separator: "/")
        guard parts.count >= 4, let course = Int(parts[2]), let index = Int(parts[3].split(separator: ".")[0]) else {
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: ["Content-Length": "0"])!, Data())
        }
        let (text, isStalled): (String?, Bool) = lock.withLock {
            downloads += 1
            return (contents[course * 1_000_000 + index], course == 1 && stalled.contains(index))
        }
        if isStalled { yieldStall(index); return nil }
        let data = Data((text ?? "").utf8)
        return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "\(data.count)"])!, data)
    }

    private static func read(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result
    }

    private func listing(course: Int) -> Data {
        let files = lock.withLock { contents.filter { $0.key / 1_000_000 == course }.sorted { $0.key < $1.key } }
        if lock.withLock({ hidesModule }) {
            return try! JSONSerialization.data(withJSONObject: [["id": course * 1_000 + 1, "name": "Lezioni", "modules": [[String: Any]]()]])
        }
        let entries: [[String: Any]] = files.map { key, text in
            let index = key % 1_000_000
            return [
                "type": "file", "filename": "file\(index).txt", "filepath": "/", "filesize": text.utf8.count, "timemodified": 1,
                "fileurl": "https://\(host)/webservice/pluginfile.php/\(course)/\(index).bin", "contenthash": Self.hash(text),
            ]
        }
        let module: [String: Any] = ["id": course * 100 + 10, "name": "Dispense", "modname": "folder", "contents": entries]
        return try! JSONSerialization.data(withJSONObject: [["id": course * 1_000 + 1, "name": "Lezioni", "modules": [module]]])
    }
}

private final class RunProtocol: FixtureHTTPProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var upstreams: [String: RunUpstream] = [:]
    static let lock = NSLock()

    override func startLoading() {
        let key = request.url?.host ?? ""
        guard let upstream = Self.lock.withLock({ Self.upstreams[key] }), let (response, data) = upstream.respond(request) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// CPU time of this process, user plus kernel.
func processCPUSeconds() -> Double {
    #if os(Windows)
    var creation = FILETIME(), exit = FILETIME(), kernel = FILETIME(), user = FILETIME()
    GetProcessTimes(GetCurrentProcess(), &creation, &exit, &kernel, &user)
    func seconds(_ value: FILETIME) -> Double { Double((UInt64(value.dwHighDateTime) << 32) | UInt64(value.dwLowDateTime)) / 10_000_000 }
    return seconds(kernel) + seconds(user)
    #else
    Double(clock()) / Double(CLOCKS_PER_SEC)
    #endif
}

struct RealRun {
    let harness: RunHarness
    let upstream: RunUpstream
    let fileStore: FileStore
    let runner: any SyncRunner
    let trash: URL
    let services: EngineRootServices

    static func make(
        files: Int, courses: Int = 1, size: Int = 8, withAccess: Bool = false,
        folders: @escaping (CoreCourseFolderStore) -> any CourseFolderStore = { $0 },
        materials: @escaping (CoreMaterialsStore) -> CoreMaterialsStore = { $0 },
        followsFolder: Bool = false
    ) async throws -> RealRun {
        let host = "runs-\(UUID().uuidString.lowercased().prefix(8)).beepbar.test"
        let upstream = RunUpstream(files: files, courses: courses, size: size, host: host)
        RunProtocol.lock.withLock { RunProtocol.upstreams[host] = upstream }
        let policy = WeBeepServerPolicy(endpoint: URL(string: "https://\(host)/webservice/rest/server.php")!, siteURL: URL(string: "https://\(host)")!, scheme: "https", host: host, port: 443)
        let transport = FixtureHTTPTransport(RunProtocol.self)
        let client = WeBeepAPIClient(policy: policy, transport: transport)
        let downloader = RemoteDownloader(transport: transport, policy: policy)
        let trash = FileManager.default.temporaryDirectory.appendingPathComponent("runs-trash-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let box = StoreBox()
        let harness = try await RunHarness.make(withAccess: withAccess, prepare: { install in
            guard courses > 1 else { return }
            for id in 2...courses {
                try await install.database.upsertScope(SyncScope(rootID: install.rootID, courseID: Int64(id), displayName: "Course \(id)", localFolder: "Course \(id)", enabled: true))
            }
            install.fakes.settings.set(.strings((1...courses).map(String.init)), for: EngineSettings.Key.enabledCourses)
            install.api.answer(RunHarness.token, .success((1...courses).map { remoteCourse(Int64($0), "Course \($0)") }))
        }, realRunner: { install in
            let store = try! FileStore(root: install.root, trash: { url in try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString)) })
            box.store = store
            box.services = EngineRootServices(database: install.database)
            let runner = box.services.runner(apiClient: client, downloader: downloader, fileStore: followsFolder ? nil : store)
            box.runner = runner
            return runner
        }, materials: { _ in materials(box.services.materials(fileStore: box.store)) }, folders: { _ in
            folders(box.services.folders(apiClient: client, fileStore: box.store))
        })
        return RealRun(harness: harness, upstream: upstream, fileStore: box.store, runner: box.runner, trash: trash, services: box.services)
    }

    final class StoreBox: @unchecked Sendable { nonisolated(unsafe) var store: FileStore!
        nonisolated(unsafe) var runner: (any SyncRunner)!
        nonisolated(unsafe) var services: EngineRootServices! }

    func contents(_ index: Int) -> String? {
        try? String(contentsOf: harness.install.root.appendingPathComponent("Analisi I/Lezioni/Dispense/file\(index).txt"), encoding: .utf8)
    }

    func remove() { harness.remove(); try? FileManager.default.removeItem(at: trash) }
}

@Suite(.timeLimit(.minutes(2)))
struct EngineRunsEndToEndTests {
    @Test func aRealRunDownloadsEveryFileAndSavesItsSummary() async throws {
        let real = try await RealRun.make(files: 3)
        defer { real.remove() }
        let h = real.harness
        await h.runToEnd(ends: 1)
        guard case .synced(let summary) = h.phase else {
            Issue.record("not synced: \(h.phase)")
            return
        }
        #expect(summary.added == 3)
        for index in 0..<3 { #expect(real.contents(index) == RunUpstream.text(index, size: 8)) }
        #expect(h.savedSummary == summary)
        // The next run has nothing to download.
        let downloads = real.upstream.downloadCount
        await h.runToEnd(ends: 2)
        #expect(real.upstream.downloadCount == downloads)
        #expect(h.snapshot.sync.summary?.added == 0)
    }

    /// Fault injection: the second file never finishes; the cancel unwinds the transfer, nothing is
    /// saved, no partial file stays, and a fresh engine over the same folder completes the run
    /// (the recovery of a run that was cut off, here by a cancel and by dropping the engine).
    @Test func cancellingMidTransferLeavesNoPartialFileAndARestartCompletes() async throws {
        let real = try await RealRun.make(files: 3)
        defer { real.remove() }
        let h = real.harness
        real.upstream.stall([1])
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        for await _ in real.upstream.stalls { break }
        #expect(h.engine.submit(.cancelSync) == .ok)
        await h.until { $0.sync.recentRuns.count == 1 && !$0.sync.isActive }
        #expect(h.snapshot.sync.recentRuns[0].outcome == .cancelled)
        #expect(h.phase == .readyUnchecked)
        #expect(h.savedSummary == nil && h.install.fakes.settings.value(h.timeKey) == nil)
        #expect(real.contents(1) == nil, "a cancelled transfer left a file")
        let leftovers = try FileManager.default.subpathsOfDirectory(atPath: h.install.root.path).filter { $0.hasSuffix(".partial") || $0.contains(".beepbar-tmp") }
        #expect(leftovers.isEmpty, "temporary files left: \(leftovers)")
        #expect(try await h.install.database.pendingOperations(rootID: h.install.rootID).isEmpty)

        // Files that finished before the cancel stay, and each one is whole; the others are not there.
        let kept = (0..<3).filter { real.contents($0) != nil }
        for index in kept { #expect(real.contents(index) == RunUpstream.text(index, size: 8), "file \(index) is incomplete") }

        // Restart: a new engine over the same folder, database and settings.
        real.upstream.stall([])
        var platform = h.install.platform()
        let runner = real.runner
        platform.syncRunner = { _ in runner }
        let second = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        second.setObserver { recorder.record($0, $1) }
        await second.settleLaunch()
        _ = second.submit(.startSync(.all))
        while true {  // one snapshot per check, so a publish between two reads cannot be skipped
            let current = second.snapshot()
            if !current.sync.recentRuns.isEmpty && !current.sync.isActive { break }
            await recorder.waitForGeneration(current.generation + 1)
        }
        guard case .synced(let summary) = second.snapshot().sync.phase else {
            Issue.record("the restart did not sync: \(second.snapshot().sync.phase)")
            return
        }
        #expect(summary.added == 3 - kept.count)
        for index in 0..<3 { #expect(real.contents(index) == RunUpstream.text(index, size: 8)) }
    }

    /// #410 through the real coordinator: a trashed file whose upstream changed is reported by each run
    /// until the host acknowledges it, and never again afterwards; a cancelled run neither delivers nor records.
    @Test func anUpdatedExcludedFileIsReportedUntilTheHostAcknowledgesIt() async throws {
        let real = try await RealRun.make(files: 2)
        defer { real.remove() }
        let h = real.harness
        await h.runToEnd(ends: 1)
        let root = h.install.root
        let known = try await h.install.database.baselines(rootID: h.install.rootID)
        let baseline = try #require(known.values.sorted { $0.remoteID < $1.remoteID }.first)
        let actions = LocalFileActions(rootID: h.install.rootID, rootURL: root, database: h.install.database, fileStore: real.fileStore, gate: RootOperationGate())
        _ = try await actions.moveToTrash(baseline.relativePath, expectedIdentity: nil)
        let index = try #require(Int(baseline.relativePath.components.last!.dropFirst(4).prefix(while: \.isNumber)))
        real.upstream.set(index, RunUpstream.text(index, size: 8, version: 2))

        // A run cancelled before the host sees anything delivers nothing: the other file changed too and stalls.
        let other = 1 - index
        real.upstream.set(other, RunUpstream.text(other, size: 8, version: 2))
        real.upstream.stall([other])
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        for await _ in real.upstream.stalls { break }
        #expect(h.engine.submit(.cancelSync) == .ok)
        await h.until { $0.sync.recentRuns.count == 2 && !$0.sync.isActive }
        #expect(h.snapshot.sync.excludedUpdates.isEmpty && h.snapshot.sync.recentRuns[1].outcome == .cancelled)
        real.upstream.stall([])

        await h.runToEnd(ends: 3)
        let delivered = h.snapshot.sync.excludedUpdates
        #expect(delivered.count == 1 && delivered[0].remoteID == baseline.remoteID)
        await h.runToEnd(ends: 4)
        #expect(h.snapshot.sync.excludedUpdates == delivered, "an unacknowledged update was dropped")
        await h.run(.acknowledgeExcludedUpdates(delivered))
        #expect(h.snapshot.sync.excludedUpdates.isEmpty)
        await h.runToEnd(ends: 5)
        #expect(h.snapshot.sync.excludedUpdates.isEmpty, "an acknowledged update was announced again")
    }

    /// #621: confirming a folder that already holds a file named as one of the course's does not make it
    /// BeepBar's to overwrite. The first sync keeps the user's bytes and saves the server's under another name.
    @Test func aConfirmedFolderNeverHasItsSameNamedFileOverwritten() async throws {
        let real = try await RealRun.make(files: 1, withAccess: true, followsFolder: true)
        defer { real.remove() }
        let h = real.harness
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("runs-own-" + UUID().uuidString, isDirectory: true)
        // Where the run puts file 0 in a folder with no records: the course by its own name (lower case here;
        // Linux tells the two apart).
        let file = folder.appendingPathComponent("analisi/Lezioni/Dispense/file0.txt")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: folder) }

        await h.run(.setRoot(folder.path))
        await h.engine.courseRuntime.rootTask?.value
        await h.run(.confirmRootOwnership(try #require(h.snapshot.root.confirmation)))
        await h.engine.courseRuntime.rootTask?.value
        #expect(h.snapshot.settings.rootPath == folder.path && h.snapshot.root.state == .authorized)
        await h.runToEnd(ends: 1)

        #expect(try Data(contentsOf: file) == Data("mine".utf8))
        // The run did meet that file: the server's version waits beside it for the user's choice.
        // The run did meet that file: the server's version is beside it, under a free name.
        let copy = file.deletingLastPathComponent().appendingPathComponent("file0 (1).txt")
        #expect(try String(contentsOf: copy, encoding: .utf8) == RunUpstream.text(0, size: 8))
    }

    // MARK: B5 (opt-in: BEEPBAR_RUN_BENCHMARK=1), budget of #440

    private static func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
    private static func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    /// Throughput of a first sync of 500 files, 64 KiB each (about 31 MiB, not 1 GB: the synthetic
    /// Moodle holds every file in memory), and the publishes it made. Prints `RUN-B5-THROUGHPUT`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BEEPBAR_RUN_BENCHMARK"] == "1"))
    func runThroughput() async throws {
        let count = 500, size = 64 * 1024
        let real = try await RealRun.make(files: count, size: size)
        defer { real.remove() }
        let h = real.harness
        let before = h.snapshot.generation
        let cpu0 = processCPUSeconds(), t0 = ContinuousClock.now
        await h.runToEnd(ends: 1)
        let wall = Self.seconds(t0.duration(to: .now)), cpu = processCPUSeconds() - cpu0
        let publishes = h.snapshot.generation - before
        guard case .synced = h.phase else { Issue.record("first run: \(h.phase)"); return }
        let mb = Double(count * size) / 1_048_576
        print("RUN-B5-THROUGHPUT files=\(count) bytes/file=\(size) total=\(String(format: "%.0f", mb))MiB wall=\(String(format: "%.2f", wall))s cpu=\(String(format: "%.2f", cpu))s \(String(format: "%.1f", Double(count) / wall)) files/s \(String(format: "%.1f", mb / wall)) MiB/s publishes=\(publishes) (\(String(format: "%.1f", Double(publishes) / wall))/s)")
        #expect(Double(publishes) / wall <= 10, "progress publishes above the budget")
    }

    /// A no-change sync of 20 courses of 25 files (500 files): median of 5 of process CPU and wall time.
    /// Prints `RUN-B5-NOCHANGE`; the budget is 500 ms CPU.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BEEPBAR_RUN_BENCHMARK"] == "1"))
    func noChangeSyncOfTwentyCourses() async throws {
        let real = try await RealRun.make(files: 25, courses: 20)
        defer { real.remove() }
        let h = real.harness
        await h.runToEnd(ends: 1)
        guard case .synced = h.phase else { Issue.record("first run: \(h.phase)"); return }
        var wall: [Double] = [], cpu: [Double] = []
        for run in 2...6 {
            let c = processCPUSeconds(), t = ContinuousClock.now
            await h.runToEnd(ends: run)
            wall.append(Self.seconds(t.duration(to: .now)))
            cpu.append(processCPUSeconds() - c)
        }
        print("RUN-B5-NOCHANGE courses=20 files=500 wall median=\(String(format: "%.0f", Self.median(wall) * 1000))ms cpu median=\(String(format: "%.0f", Self.median(cpu) * 1000))ms all cpu ms=\(cpu.map { String(format: "%.0f", $0 * 1000) })")
    }
}
