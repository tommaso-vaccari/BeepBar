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

/// The pipeline of enhanced audio with a Webex and an ffmpeg made up here.
@Suite(.timeLimit(.minutes(1)))
struct LiveAudioTests {
    private static let playlistURL = URL(string: "https://example.invalid/lecture/index.m3u8?token=synthetic")!

    final class World: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        private var refusals: [String: any Error] = [:]
        private var gates: [String: PlainGate] = [:]
        private var served: LoopbackHTTP.Handler?
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("beepbar-live-\(UUID().uuidString)", isDirectory: true)
        let segments: Int
        init(segments: Int = 8) { self.segments = segments }

        var seen: [String] { lock.withLock { log } }
        private let noted = AsyncStream.makeStream(of: String.self)
        func note(_ line: String) {
            lock.withLock { log.append(line) }
            noted.continuation.yield(line)
        }
        /// Returns once `line` is noted; one waiter at a time. The suite's time limit ends the wait for one that never is.
        func until(_ line: String) async {
            if seen.contains(line) { return }
            for await next in noted.stream where next == line { return }
        }
        func refuse(_ what: String, _ error: (any Error)?) { lock.withLock { refusals[what] = error } }
        func hold(_ what: String, _ gate: PlainGate?) { lock.withLock { gates[what] = gate } }
        func ask(_ path: String) async -> LoopbackHTTP.Response { await lock.withLock { served }!(path) }
        private func pass(_ what: String) async throws {
            note(what)
            let gate = lock.withLock { gates[what] }
            await withTaskCancellationHandler { await gate?.wait() } onCancel: { note("cancelled \(what)") }
            try Task.checkCancellation()
            if let error = lock.withLock({ refusals[what] }) { throw error }
        }

        private struct Server: LoopbackServing { let port: UInt16 = 4242; let world: World; func stop() { world.note("server stopped") } }

        var platform: LiveAudioPlatform {
            LiveAudioPlatform(
                ffmpeg: { URL(fileURLWithPath: "ffmpeg") }, directory: directory,
                fetch: { [self] url, range in
                    guard let range else {
                        try await pass("playlist")
                        let list = (0..<segments).map { "#EXTINF:30.0,\n#EXT-X-BYTERANGE:100@\(($0 + 1) * 100)\nlecture.mp4\n" }.joined()
                        return (Data("#EXTM3U\n#EXT-X-MAP:URI=\"lecture.mp4\",BYTERANGE=\"100@0\"\n\(list)#EXT-X-ENDLIST\n".utf8), url)
                    }
                    try await pass("fetch \(range.offset / 100)")
                    return (Data("piece \(range.offset / 100)".utf8), url)
                },
                run: { [self] _, arguments, folder in
                    // A probe answers with where the fragment starts, a segment with what went into it.
                    let output = arguments.last!
                    let input = arguments[arguments.firstIndex(of: "-i")! + 1]
                    if output.hasPrefix("probe") {
                        let k = Int(output.dropFirst(5).prefix { $0.isNumber })!
                        try Data("#tb 0: 1/1\n0, \(k * 30), 0, 1, 1, 0x0\n".utf8).write(to: folder.appendingPathComponent(output))
                    } else {
                        try await pass(String(output.prefix { $0 != "-" }))
                        let filter = arguments[arguments.firstIndex(of: "-af")! + 1]
                        let trim = filter[filter.range(of: "atrim=")!.lowerBound...]
                        try Data("\(input) \(arguments[arguments.lastIndex(of: "-i")! + 1]) \(trim)".utf8).write(to: folder.appendingPathComponent(output))
                    }
                },
                serve: { [self] handler in
                    lock.withLock { served = handler }
                    return Server(world: self)
                })
        }
    }

    private actor Reports {
        private(set) var all: [LiveAudioFailure?] = []
        func add(_ failure: LiveAudioFailure?) { all.append(failure) }
    }

    private func with(_ world: World = World(), _ body: (World, LiveAudioSession, String, Reports) async throws -> Void) async throws {
        defer { try? FileManager.default.removeItem(at: world.directory) }
        let reports = Reports()
        let session = try LiveAudioSession(stream: Self.playlistURL, ffmpeg: URL(fileURLWithPath: "ffmpeg"), platform: world.platform) { await reports.add($0) }
        #expect(session.playlist.host == "127.0.0.1" && session.playlist.port == 4242)
        try await body(world, session, String(session.playlist.path.dropLast(AudioEnhancement.playlistName.count)), reports)
        await session.stop()
    }

    private func text(_ response: LoopbackHTTP.Response) -> String { String(decoding: response.body, as: UTF8.self) }

    @Test func theSegmentsComeFilteredWithTheirNeighbours() async throws {
        try await with { world, session, root, _ in
            let playlist = await world.ask(root + "index.m3u8")
            #expect(playlist.status == 200 && text(playlist).contains("seg7.ts") && !text(playlist).contains("example.invalid"))
            let segment = await world.ask(root + "seg3.ts")
            #expect(segment.status == 200 && segment.contentType == "video/mp2t")
            #expect(text(segment) == "concat:init.mp4|frag3.m4s concat:init.mp4|frag3.m4s|frag4.m4s atrim=start=90.000000:end=120.000000")
            // Made ahead, with the voice before it, which is here anyway.
            let next = await world.ask(root + "seg4.ts")
            #expect(text(next).contains("concat:init.mp4|frag3.m4s|frag4.m4s|frag5.m4s"))
            #expect(world.seen.filter { $0 == "out4" }.count == 1)
            let ready = try await session.prepare(at: 100, margin: 3)
            #expect(ready == 90...120)
        }
    }

    @Test func onlyTheTokenOpensTheServer() async throws {
        try await with { world, _, root, _ in
            for path in ["/index.m3u8", "/wrong/index.m3u8", root + "seg99.ts", root + "../seg1.ts", root + "lecture.mp4"] {
                #expect(await world.ask(path) == .notFound)
            }
        }
    }

    @Test func aSeekLeavesNoWorkAndNoFilesBehind() async throws {
        try await with(World(segments: 40)) { world, _, root, _ in
            #expect(await world.ask(root + "seg0.ts").status == 200)
            let gate = PlainGate()
            world.hold("out5", gate)
            async let left = world.ask(root + "seg5.ts")
            await world.until("out5")
            #expect(await world.ask(root + "seg30.ts").status == 200)
            gate.open()
            #expect(await left.status == 502, "nobody waits for it any more")
            #expect(await world.ask(root + "seg31.ts").status == 200)
            let folder = try #require(try FileManager.default.contentsOfDirectory(at: world.directory, includingPropertiesForKeys: nil).first)
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(!files.contains("frag0.m4s") && !files.contains("frag5.m4s") && files.contains("frag30.m4s"))
        }
    }

    @Test func aFailureIsReportedOnceWithItsCauseAndASuccessAfterItClearsIt() async throws {
        try await with { world, _, root, reports in
            world.refuse("fetch 1", LiveAudioFetchError.refused(403))
            #expect(await world.ask(root + "seg0.ts").status == 502)
            #expect(await world.ask(root + "seg0.ts").status == 502)
            #expect(await reports.all == [.streamRefused])
            world.refuse("fetch 1", nil)
            #expect(await world.ask(root + "seg0.ts").status == 200)
            #expect(await reports.all == [.streamRefused, nil])
        }
        #expect(LiveAudioFailure(URLError(.timedOut)) == .network && LiveAudioFailure(LiveAudioFetchError.unavailableNow(503)) == .network)
        #expect(LiveAudioFailure(ProgramFailed()) == .unavailable)
    }

    /// The folder of a program that still runs cannot be deleted on Windows.
    @Test func stoppingWaitsForTheProgramThatIsEnding() async throws {
        try await with { world, session, root, _ in
            let gate = PlainGate()
            world.hold("out0", gate)
            async let left = world.ask(root + "seg0.ts")
            await world.until("out0")
            let stopping = Task { await session.stop(); world.note("stopped") }
            // The server stops first: only once the held program is cancelled has the pipeline begun to stop.
            await world.until("cancelled out0")
            world.note("program ends")
            gate.open()
            await stopping.value
            #expect(world.seen.last == "stopped" && world.seen.contains("program ends"))
            #expect(await left.status == 502)
            let files = try FileManager.default.contentsOfDirectory(atPath: world.directory.path)
            #expect(files.isEmpty)
        }
    }

    /// A seek ends a program that stopping must still wait for.
    @Test func stoppingAlsoWaitsForTheProgramThatASeekEnded() async throws {
        try await with(World(segments: 40)) { world, session, root, _ in
            let gate = PlainGate()
            world.hold("out5", gate)
            async let left = world.ask(root + "seg5.ts")
            await world.until("out5")
            // The last one: nothing is made ahead of it.
            #expect(await world.ask(root + "seg39.ts").status == 200)
            let stopping = Task { await session.stop(); world.note("stopped") }
            // The first refusal comes after stopping has ended, or while it waits.
            let deadline = ContinuousClock.now + .seconds(10)
            while await world.ask(root + "index.m3u8").status == 200 {
                guard ContinuousClock.now < deadline else { Issue.record("stopping never refused a request"); break }
                await Task.yield()
            }
            #expect(!world.seen.contains("stopped"))
            let held = try FileManager.default.contentsOfDirectory(atPath: world.directory.path)
            #expect(!held.isEmpty)
            gate.open()
            await stopping.value
            #expect(await left.status == 502)
            let files = try FileManager.default.contentsOfDirectory(atPath: world.directory.path)
            #expect(files.isEmpty)
        }
    }

    /// A session is stopped later than it is replaced: its playlist can still arrive meanwhile.
    @Test func aReplacedSessionLeavesTheFilesOfTheNewOneAlone() async throws {
        let world = World()
        defer { try? FileManager.default.removeItem(at: world.directory) }
        let folders = ["old", "new"].map { world.directory.appendingPathComponent($0, isDirectory: true) }
        let pipelines = folders.map {
            LiveAudioPipeline(stream: Self.playlistURL, ffmpeg: URL(fileURLWithPath: "ffmpeg"), folder: $0, platform: world.platform) { _ in }
        }
        let gate = PlainGate()
        world.hold("playlist", gate)
        let replaced = Task { try await pipelines[0].playlist() }
        await world.until("playlist")
        world.hold("playlist", nil)
        _ = try await pipelines[1].segment(0)
        gate.open()
        _ = try await replaced.value
        let files = try FileManager.default.contentsOfDirectory(atPath: folders[1].path)
        #expect(files.contains("init.mp4") && files.contains("frag0.m4s"))
        for pipeline in pipelines { await pipeline.stop() }
    }

    /// A seek backwards drops the output of segment 10 and keeps its fragment, so it wakes up and would fetch
    /// fragment 11, dropped by then, with a download nobody cancels and `stop` waits for.
    @Test func anOutputThatASeekEndedFetchesNothingMore() async throws {
        try await with(World(segments: 40)) { world, session, root, _ in
            let gate = PlainGate()
            world.hold("fetch 11", gate)
            async let left = world.ask(root + "seg10.ts")
            await world.until("fetch 11")
            #expect(await world.ask(root + "seg7.ts").status == 200)
            gate.open()
            let folder = try #require(try FileManager.default.contentsOfDirectory(at: world.directory, includingPropertiesForKeys: nil).first)
            let deadline = ContinuousClock.now + .seconds(10)
            while !FileManager.default.fileExists(atPath: folder.appendingPathComponent("frag10.m4s").path) {
                guard ContinuousClock.now < deadline else { Issue.record("fragment 10 never arrived"); break }
                await Task.yield()
            }
            // One more turn of the pipeline: what waited for the fragment has run before the stop.
            _ = await world.ask(root + "index.m3u8")
            await session.stop()
            #expect(await left.status == 502)
            #expect(world.seen.filter { $0 == "fetch 12" }.count == 1, "\(world.seen)")
        }
    }

    @Test func stoppingDeletesTheFiles() async throws {
        let world = World()
        try await with(world) { world, session, root, reports in
            _ = await world.ask(root + "seg0.ts")
            await session.stop()
            #expect(world.seen.contains("server stopped"))
            #expect(await world.ask(root + "seg1.ts").status == 502)
            #expect(await reports.all.isEmpty)
        }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: world.directory.path)) ?? []
        #expect(left.isEmpty)
    }

    @Test func requestsAndRanges() {
        let request = LoopbackHTTP.request(Data("GET /a/seg1.ts?x=1 HTTP/1.1\r\nHost: x\r\nrange: bytes=2-\r\n\r\n".utf8))
        #expect(request == .init(method: "GET", path: "/a/seg1.ts", range: "bytes=2-"))
        #expect(LoopbackHTTP.request(Data("nonsense\r\n\r\n".utf8)) == nil)
        let answer = String(decoding: LoopbackHTTP.answer(.init(status: 200, body: Data("12345".utf8)), to: request!), as: UTF8.self)
        #expect(answer.hasPrefix("HTTP/1.1 206 ") && answer.contains("Content-Range: bytes 2-4/5\r\n") && answer.hasSuffix("\r\n\r\n345"))
        #expect(LoopbackHTTP.byteRange("bytes=-2", length: 5) == 3...4 && LoopbackHTTP.byteRange("bytes=9-", length: 5) == nil && LoopbackHTTP.byteRange("bytes=0-1,3-4", length: 5) == nil)
    }

    #if os(Windows)
    @Test func aRealSocketAnswersAndStops() async throws {
        let server = try WindowsLoopbackServer { .init(status: $0 == "/yes" ? 200 : 404, body: Data(repeating: 7, count: 3_000_000)) }
        let (body, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(server.port)/yes")!)
        #expect((response as? HTTPURLResponse)?.statusCode == 200 && body.count == 3_000_000)
        server.stop()
        // Not URLSession: a refused connection keeps it for the whole of its time limit.
        let client = socket(AF_INET, SOCK_STREAM, 0)
        defer { closesocket(client) }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_port = server.port.bigEndian
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, Int32(MemoryLayout<sockaddr_in>.size)) } }
        #expect(connected != 0)
    }

    /// What the refusal of a piece that starts elsewhere reads.
    @Test func theTransportHandsOverContentRange() async throws {
        let server = try WindowsLoopbackServer { _ in .init(status: 200, body: Data("12345".utf8)) }
        defer { server.stop() }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/piece")!)
        request.setValue("bytes=1-2", forHTTPHeaderField: "Range")
        let receiver = BoundedMetadataResponse(limit: 16, acceptsAnyStatus: true, acceptsContentType: { _ in true })
        #expect(try await receiver.run(request, using: WindowsHTTPTransport(defaultTimeout: 30)) == Data("23".utf8))
        #expect(receiver.response?.value(forHTTPHeaderField: "Content-Range") == "bytes 1-2/5")
    }

    /// The time on the first audio packet (stream C0): the minimal ffmpeg does not read what it writes.
    private static func audioStart(ofTransportStream bytes: [UInt8]) -> Double? {
        for at in stride(from: 0, to: bytes.count - 188, by: 1) where bytes[at] == 0 && bytes[at + 1] == 0 && bytes[at + 2] == 1 && bytes[at + 3] == 0xC0 {
            let b = bytes[(at + 9)..<(at + 14)].map(Int.init)
            return Double((b[0] >> 1 & 7) << 30 | b[1] << 22 | (b[2] >> 1) << 15 | b[3] << 7 | b[4] >> 1) / 90_000
        }
        return nil
    }

    private static let real = ProcessInfo.processInfo.environment
    /// With the ffmpeg.exe of `scripts/build-ffmpeg.ps1` in `BEEPBAR_FFMPEG` and the folder `windows/ffmpeg/fixtures` in `BEEPBAR_FFMPEG_FIXTURES`.
    @Test(.enabled(if: real["BEEPBAR_FFMPEG"] != nil && real["BEEPBAR_FFMPEG_FIXTURES"] != nil))
    func theRealProgramMakesSegmentsThatFollowEachOther() async throws {
        let fixtures = URL(fileURLWithPath: Self.real["BEEPBAR_FFMPEG_FIXTURES"]!, isDirectory: true)
        let pieces = try ["init.mp4", "seg0.m4s", "seg1.m4s", "seg2.m4s"].map { try Data(contentsOf: fixtures.appendingPathComponent($0)) }
        let file = pieces.reduce(Data(), +)
        var (list, offset) = ("#EXTM3U\n#EXT-X-MAP:URI=\"lecture.mp4\",BYTERANGE=\"\(pieces[0].count)@0\"\n", pieces[0].count)
        for piece in pieces.dropFirst() {
            list += "#EXTINF:30.0,\n#EXT-X-BYTERANGE:\(piece.count)@\(offset)\nlecture.mp4\n"
            offset += piece.count
        }
        let playlist = Data((list + "#EXT-X-ENDLIST\n").utf8)
        // A name with a space and an accent, as a user's folder can have.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("beepbar è live \(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let program = URL(fileURLWithPath: Self.real["BEEPBAR_FFMPEG"]!)
        var platform = LiveAudioPlatform.windows(directory: directory)
        platform.fetch = { url, range in (range.map { file.subdata(in: Int($0.offset)..<Int($0.offset + $0.length)) } ?? playlist, url) }
        let pipeline = LiveAudioPipeline(stream: Self.playlistURL, ffmpeg: program, folder: directory.appendingPathComponent("one"), platform: platform) { _ in }
        for index in 0..<3 {
            let began = ContinuousClock.now
            let segment = try await pipeline.segment(index)
            let took = ContinuousClock.now - began
            #expect(segment.count > 100_000 && segment.count % 188 == 0 && segment.first == 0x47)
            let start = try #require(Self.audioStart(ofTransportStream: [UInt8](segment)))
            print("segment \(index): \(segment.count) bytes in \(took), voice from \(start)")
            // Where the voice of each piece starts in the recording, less the frame an AAC encoder puts before it.
            #expect(abs(start - ([0.378, 30.01, 60.004667][index] - 1024.0 / 48_000)) < 0.001, "\(start)")
        }
        await pipeline.stop()
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("one").path))
    }

    @Test func aProgramThatFailsOrTakesTooLongIsEnded() async throws {
        let system = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows").appendingPathComponent("System32")
        let (shell, waits) = (system.appendingPathComponent("cmd.exe"), system.appendingPathComponent("PING.EXE"))
        let folder = FileManager.default.temporaryDirectory
        try await WindowsProgram.run(shell, ["/c", "exit 0"], in: folder)
        await #expect(throws: ProgramFailed.self) { try await WindowsProgram.run(shell, ["/c", "exit 3"], in: folder) }
        await #expect(throws: ProgramFailed.self) { try await WindowsProgram.run(waits, ["-n", "600", "127.0.0.1"], in: folder, timeLimit: 0.05) }
        let task = Task { try await WindowsProgram.run(waits, ["-n", "600", "127.0.0.1"], in: folder) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(WindowsProgram.commandLine(["a b", "c\\", "d \"e\"", "f \\"]) == #""a b" c\ "d \"e\"" "f \\""#)
    }
    #endif
}
