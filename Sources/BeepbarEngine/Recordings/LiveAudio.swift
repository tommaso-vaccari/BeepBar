import BeepbarCore
import Foundation

// Enhanced audio while a lecture plays (`AudioEnhancement`), as on the Mac (`LiveAudioSession`): a server on the
// loopback that the player plays instead of Webex, and behind it the pipeline that fetches each segment, filters its
// audio with ffmpeg and hands it over as MPEG-TS.
//
// Bounds: one session at a time, and only while enhanced audio is on for the lecture on screen; segments are kept only
// around the one that plays (`LivePipeline.keptWork`); every fetch has the segment's own length as its limit, every
// ffmpeg run a time limit. Privacy: the server listens on 127.0.0.1 and answers only paths with the session's random
// token; neither the token nor a Webex address is ever logged.

/// What enhanced audio needs from the platform.
public struct LiveAudioPlatform: Sendable {
    /// `nil` where BeepBar has no ffmpeg: enhanced audio is not offered.
    public var ffmpeg: @Sendable () -> URL?
    /// Holds the sessions' folders and nothing else: what an earlier run left is deleted at launch.
    public var directory: URL
    /// The whole resource, or exactly the bytes of the range; and the address that answered.
    public var fetch: @Sendable (URL, AudioEnhancement.ByteRangeLecture.Span?) async throws -> (Data, URL)
    /// Runs a program in a folder until it ends, or ends it when the task is cancelled. Throws unless it exits with 0.
    public var run: @Sendable (_ program: URL, _ arguments: [String], _ folder: URL) async throws -> Void
    public var serve: @Sendable (@escaping LoopbackHTTP.Handler) throws -> any LoopbackServing

    public init(ffmpeg: @escaping @Sendable () -> URL?, directory: URL,
                fetch: @escaping @Sendable (URL, AudioEnhancement.ByteRangeLecture.Span?) async throws -> (Data, URL),
                run: @escaping @Sendable (URL, [String], URL) async throws -> Void,
                serve: @escaping @Sendable (@escaping LoopbackHTTP.Handler) throws -> any LoopbackServing) {
        (self.ffmpeg, self.directory, self.fetch, self.run, self.serve) = (ffmpeg, directory, fetch, run, serve)
    }
}

public protocol LoopbackServing: Sendable {
    var port: UInt16 { get }
    func stop()
}

public enum LiveAudioFetchError: Error, Equatable {
    /// 401, 403, 404, 410: the address expired.
    case refused(Int)
    /// 429 or 5xx: later.
    case unavailableNow(Int)
    case unexpected
}

/// The program did not do its work: a bad exit, no output, or too long.
public struct ProgramFailed: Error { public init() {} }

/// Why enhanced audio stopped serving (4.0.x `LiveAudioFailure`).
enum LiveAudioFailure: Sendable, Equatable {
    /// A fresh stream solves it.
    case streamRefused
    /// Webex or the connection, for now.
    case network
    /// The filter: it would fail again.
    case unavailable

    init(_ error: any Error) {
        self = switch error {
        case LiveAudioFetchError.refused: .streamRefused
        case LiveAudioFetchError.unavailableNow, is URLError: .network
        default: .unavailable
        }
    }
}

/// One lecture filtered while it plays: the server and its pipeline, stopped together.
final class LiveAudioSession: Sendable {
    let playlist: URL
    private let server: any LoopbackServing
    private let pipeline: LiveAudioPipeline

    /// `report`: each failure of a request, and `nil` when one succeeds after it.
    init(stream: URL, ffmpeg: URL, platform: LiveAudioPlatform, report: @escaping @Sendable (LiveAudioFailure?) async -> Void) throws {
        let (token, name) = (Self.token(), Self.token())
        // Not the token: the folder is one other programs can see.
        let pipeline = LiveAudioPipeline(stream: stream, ffmpeg: ffmpeg, folder: platform.directory.appendingPathComponent(name, isDirectory: true),
                                         platform: platform, report: report)
        let prefix = "/\(token)/"
        server = try platform.serve { path in
            guard path.hasPrefix(prefix) else { return .notFound }
            let name = String(path.dropFirst(prefix.count))
            do {
                if name == AudioEnhancement.playlistName { return .init(status: 200, contentType: "application/vnd.apple.mpegurl", body: try await pipeline.playlist()) }
                guard let index = AudioEnhancement.segmentIndex(name) else { return .notFound }
                return .init(status: 200, contentType: "video/mp2t", body: try await pipeline.segment(index))
            } catch LiveAudioPipeline.Problem.notFound { return .notFound } catch { return .init(status: 502) }
        }
        self.pipeline = pipeline
        playlist = URL(string: "http://127.0.0.1:\(server.port)\(prefix)\(AudioEnhancement.playlistName)")!
    }

    /// Makes what the player will ask for from `position` to `position + margin`, and returns the span that is ready.
    func prepare(at position: Double, margin: Double) async throws -> ClosedRange<Double> {
        try await pipeline.prepare(at: position, margin: margin)
    }

    func stop() async {
        server.stop()
        await pipeline.stop()
    }

    private static func token() -> String {
        (0..<4).map { _ in String(UInt64.random(in: 0...UInt64.max), radix: 36) }.joined()
    }
}

/// The work behind the server. The Mac's `LiveAudioPipeline` without voice isolation, which Windows has not got yet: both
/// kinds of enhanced audio go through `AudioEnhancement.filterChain`, as on a Mac that lacks it.
actor LiveAudioPipeline {
    enum Problem: Error { case notFound, stopped }
    private typealias Lecture = AudioEnhancement.ByteRangeLecture

    private let stream: URL, ffmpeg: URL, folder: URL
    private let platform: LiveAudioPlatform
    private let report: @Sendable (LiveAudioFailure?) async -> Void
    private var opening: Task<Lecture, any Error>?
    private var fragments: [Int: Task<String, any Error>] = [:]
    private var starts: [Int: Task<Double, any Error>] = [:]
    private var outputs: [Int: Task<Data, any Error>] = [:]
    private var runs = 0
    /// Work that was ended and has not finished yet: `stop` waits for it too. Each leaves when it does.
    private var ending: [Int: Task<Void, Never>] = [:]
    private var dropped = 0
    private var latestRequest = 0
    private var stopped = false
    private var reported: LiveAudioFailure?

    init(stream: URL, ffmpeg: URL, folder: URL, platform: LiveAudioPlatform, report: @escaping @Sendable (LiveAudioFailure?) async -> Void) {
        (self.stream, self.ffmpeg, self.folder, self.platform, self.report) = (stream, ffmpeg, folder, platform, report)
    }

    func playlist() async throws -> Data {
        try await reporting { Data(AudioEnhancement.proxyPlaylist(try await lecture()).utf8) }
    }

    /// The segment, made now or ahead; the one after it is started.
    func segment(_ index: Int) async throws -> Data {
        // Before any wait: a request that waited for the playlist must not take the place of a later one.
        latestRequest = index
        return try await reporting {
            let lecture = try await lecture()
            guard lecture.segments.indices.contains(index) else { throw Problem.notFound }
            keep(around: index)
            var retriedEarlierWork = false
            for _ in 0..<3 {
                let earlier = outputs[index] != nil
                let task = output(index, of: lecture)
                if index + 1 < lecture.segments.count { _ = output(index + 1, of: lecture) }
                do { return try await task.value } catch let error where Self.isCancellation(error) {
                    // Cancelled by the seek logic of another request: made again only while the player is still near.
                    try checkRunning()
                    if outputs[index] == task { outputs[index] = nil }
                    guard AudioEnhancement.keptSegments(around: latestRequest).contains(index) else { throw error }
                } catch {
                    if outputs[index] == task { outputs[index] = nil }
                    // Work begun before this request can have failed for something long over.
                    guard earlier, !retriedEarlierWork else { throw error }
                    retriedEarlierWork = true
                }
            }
            throw CancellationError()
        }
    }

    func prepare(at position: Double, margin: Double) async throws -> ClosedRange<Double> {
        let lecture = try await lecture()
        guard let cover = LivePipeline.cover(position: position, margin: margin, durations: lecture.segments.map(\.duration)) else { throw Problem.notFound }
        for index in cover.segments { _ = try await segment(index) }
        return cover.span
    }

    func stop() async {
        stopped = true
        if let opening { drop(opening) }
        for task in fragments.values { drop(task) }
        for task in starts.values { drop(task) }
        for task in outputs.values { drop(task) }
        (opening, fragments, starts, outputs) = (nil, [:], [:], [:])
        // An ffmpeg that is ending still holds the folder, and Windows would not delete it.
        for task in Array(ending.values) { await task.value }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Steps

    private func lecture() async throws -> Lecture {
        try checkRunning()
        let task = opening ?? Task {
            let (data, url) = try await platform.fetch(stream, nil)
            guard let text = String(data: data, encoding: .utf8), let lecture = AudioEnhancement.byteRangeLecture(playlist: text, at: url)
            else { throw LiveAudioFetchError.unexpected }
            try prepareFolder()
            try write(try await platform.fetch(lecture.file, lecture.initSection).0, to: Self.initFile)
            return lecture
        }
        opening = task
        do { return try await task.value } catch {
            if opening == task { opening = nil }
            throw error
        }
    }

    private static let initFile = "init.mp4"

    private func prepareFolder() throws {
        try checkRunning()
        // Only its own: this can be a replaced session that is not stopped yet, and the others can be running.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func write(_ data: Data, to name: String) throws {
        try Task.checkCancellation()
        try checkRunning()
        // Not atomic: nobody reads the file before this returns, and on a busy Windows the rename can be refused.
        try data.write(to: folder.appendingPathComponent(name))
    }

    private func output(_ index: Int, of lecture: Lecture) -> Task<Data, any Error> {
        if let existing = outputs[index] { return existing }
        let hasPrevious = fragments[index - 1] != nil || outputs[index - 1] != nil
        let task = Task { try await produce(index, of: lecture, hasPrevious: hasPrevious) }
        outputs[index] = task
        return task
    }

    private func produce(_ index: Int, of lecture: Lecture, hasPrevious: Bool) async throws -> Data {
        // Here and before each new task below: work that was ended must start none, nothing would cancel it.
        try Task.checkCancellation()
        try checkRunning()
        let context = AudioEnhancement.audioContext(for: index, count: lecture.segments.count, hasPrevious: hasPrevious)
        for k in context { _ = fragment(k, of: lecture) } // side by side
        var files: [String] = []
        for k in context { files.append(try await fragmentFile(k, of: lecture)) }
        let start = try await audioStart(index, of: lecture)
        let next = index + 1 < lecture.segments.count ? try await audioStart(index + 1, of: lecture) : nil
        let end = AudioEnhancement.audioEnd(index: index, start: start, nextStart: next, lecture: lecture)
        guard AudioEnhancement.canRenderAudio(from: start, to: end) else { throw ProgramFailed() }
        return try await run("out\(index)", "ts") {
            AudioEnhancement.segmentArguments(video: AudioEnhancement.concatInput([Self.initFile, files[index - context.lowerBound]]),
                                              audio: AudioEnhancement.concatInput([Self.initFile] + files), start: start, end: end, output: $0)
        }
    }

    /// Runs ffmpeg in the session's folder, with plain file names, and returns what it wrote.
    private func run(_ name: String, _ ext: String, _ arguments: (String) -> [String]) async throws -> Data {
        try Task.checkCancellation()
        try checkRunning()
        runs += 1
        let output = "\(name)-\(runs).\(ext)"
        let file = folder.appendingPathComponent(output)
        defer { try? FileManager.default.removeItem(at: file) }
        try await platform.run(ffmpeg, arguments(output), folder)
        try Task.checkCancellation()
        // Not `try?`: the log names why a read was refused.
        let data = try Data(contentsOf: file)
        guard !data.isEmpty else { throw ProgramFailed() }
        return data
    }

    private func fragment(_ k: Int, of lecture: Lecture) -> Task<String, any Error> {
        if let existing = fragments[k] { return existing }
        let task = Task {
            let name = "frag\(k).m4s"
            try write(try await platform.fetch(lecture.file, lecture.segments[k].span).0, to: name)
            return name
        }
        fragments[k] = task
        return task
    }

    private func fragmentFile(_ k: Int, of lecture: Lecture) async throws -> String {
        for _ in 0..<2 {
            try Task.checkCancellation()
            try checkRunning()
            let task = fragment(k, of: lecture)
            do { return try await task.value } catch let error where Self.isCancellation(error) {
                if fragments[k] == task { fragments[k] = nil }
            } catch {
                if fragments[k] == task { fragments[k] = nil }
                throw error
            }
        }
        throw CancellationError()
    }

    /// Where the audio of fragment `k` starts, looked up once.
    private func audioStart(_ k: Int, of lecture: Lecture) async throws -> Double {
        try Task.checkCancellation()
        try checkRunning()
        let task = starts[k] ?? Task {
            let file = try await fragmentFile(k, of: lecture)
            let packets = try await run("probe\(k)", "txt") { AudioEnhancement.probeArguments(input: AudioEnhancement.concatInput([Self.initFile, file]), output: $0) }
            guard let seconds = AudioEnhancement.firstPacketSeconds(framecrc: String(decoding: packets, as: UTF8.self)) else { throw ProgramFailed() }
            return seconds
        }
        starts[k] = task
        do { return try await task.value } catch {
            if starts[k] == task { starts[k] = nil }
            throw error
        }
    }

    /// Ends the work for the place left behind and deletes its files, but none that the work that stays still reads.
    private func keep(around index: Int) {
        let kept = LivePipeline.keptWork(around: index)
        for (k, task) in outputs where !kept.outputs.contains(k) { drop(task); outputs[k] = nil }
        let files = LivePipeline.keptFragments(around: index, outputs: outputs.keys, isolations: [])
        for (k, task) in starts where !files.contains(k) { drop(task); starts[k] = nil }
        for (k, task) in fragments where !files.contains(k) {
            drop(task)
            fragments[k] = nil
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("frag\(k).m4s"))
        }
    }

    private func drop<T: Sendable>(_ task: Task<T, any Error>) {
        task.cancel()
        dropped += 1
        let id = dropped
        // On this actor, so it cannot remove itself before it is stored.
        ending[id] = Task {
            _ = await task.result
            ending[id] = nil
        }
    }

    private func checkRunning() throws { if stopped { throw Problem.stopped } }

    private func reporting(_ body: () async throws -> Data) async throws -> Data {
        do {
            let value = try await body()
            if reported != nil { reported = nil; await report(nil) }
            return value
        } catch {
            if stopped || Self.isCancellation(error) { throw error }
            if case Problem.notFound = error { throw error }
            let failure = LiveAudioFailure(error)
            if failure != reported { reported = failure; await report(failure) }
            throw error
        }
    }

    static func isCancellation(_ error: any Error) -> Bool { error is CancellationError || (error as? URLError)?.code == .cancelled }
}
