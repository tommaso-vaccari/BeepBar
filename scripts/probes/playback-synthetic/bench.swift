import AVFoundation
import AppKit
import Foundation

// Measures the parts of a Play that run without Polimi: the Webex lookup (player link, stream API)
// through the app's own resolver and transport, and AVPlayer from item to first correct frame,
// against the loopback fixture (fixture.py). The Recman archive phase needs the real Polimi site
// and is not covered. Output: one JSON line per scenario with median and p95 in milliseconds.

/// Sends the resolver's https requests for Webex to the loopback fixture, answers unchanged.
final class LoopbackProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var port = 0
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix("webex.com") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = Self.port
        var forwarded = URLRequest(url: components.url!)
        forwarded.httpMethod = request.httpMethod
        let session = URLSession(configuration: .ephemeral, delegate: Refuse(), delegateQueue: nil)
        let client = self.client
        session.dataTask(with: forwarded) { data, response, error in
            if let response { client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
            if let data { client?.urlProtocol(self, didLoad: data) }
            if let error { client?.urlProtocol(self, didFailWithError: error) } else { client?.urlProtocolDidFinishLoading(self) }
            session.finishTasksAndInvalidate()
        }.resume()
    }
    override func stopLoading() {}
    final class Refuse: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
}

func milliseconds(since start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }

func stats(_ values: [Double]) -> (median: Double, p95: Double) {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return (0, 0) }
    return (sorted[sorted.count / 2], sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)])
}

func report(_ scenario: String, delay: Int, _ values: [Double], extra: [String: Double] = [:]) {
    let s = stats(values)
    var fields = ["\"scenario\":\"\(scenario)\"", "\"delay_ms\":\(delay)", "\"runs\":\(values.count)",
                  "\"median_ms\":\(String(format: "%.0f", s.median))", "\"p95_ms\":\(String(format: "%.0f", s.p95))"]
    for (k, v) in extra.sorted(by: { $0.key < $1.key }) { fields.append("\"\(k)\":\(String(format: "%.0f", v))") }
    print("{" + fields.joined(separator: ",") + "}")
}

@MainActor func lookup(player: URL, transport: WebexURLSessionTransport) async throws -> RecordingStream {
    let resolver = WebexStreamResolver(transport: transport)
    let ticket = HTTPCookie(properties: [.name: "ticket", .value: "synthetic", .domain: ".webex.com", .path: "/", .secure: "TRUE"])!
    let driver = WebexSignInDriver(cookies: { [ticket] }, forgetTicket: {}, signIn: { _ in throw CancellationError() }, ensureCurrent: {})
    return try await resolver.stream(player: player, email: nil, driver: driver)
}

final class Flag: @unchecked Sendable { var value: Bool; init(_ value: Bool) { self.value = value } }

enum StartMode: String { case current, preSeek, fromStart }

/// Item creation to the first picture that is at the resume point and moving. `current` is what
/// RecordingPlayerController does (seek once the item is ready, then play); `preSeek` seeks at
/// once and lets AVFoundation apply it when the item loads.
@MainActor func measurePlayer(_ url: URL, mode: StartMode, resume: Double) async -> (ready: Double, frame: Double, position: Double)? {
    let player = AVPlayer()
    player.isMuted = true
    let layer = AVPlayerLayer(player: player)
    layer.frame = CGRect(x: 0, y: 0, width: 160, height: 90)
    let tolerance = CMTime(seconds: 1, preferredTimescale: 600)
    let target = CMTime(seconds: resume, preferredTimescale: 600)
    let start = DispatchTime.now().uptimeNanoseconds
    let item = AVPlayerItem(asset: AVURLAsset(url: url))
    item.preferredForwardBufferDuration = 30
    player.replaceCurrentItem(with: item)
    var ready: Double?
    let seeked = Flag(mode != .current)
    switch mode {
    case .preSeek:
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in }
        player.play()
    case .fromStart: player.play()
    case .current: break
    }
    let wanted = mode == .fromStart ? 0 : resume - 1.5
    while milliseconds(since: start) < 20_000 {
        if ready == nil, item.status == .readyToPlay {
            ready = milliseconds(since: start)
            if mode == .current {
                player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
                    Task { @MainActor in seeked.value = true; player.play() }
                }
            }
        }
        if item.status == .failed { FileHandle.standardError.write(Data("item failed: \(String(describing: item.error))\n".utf8)); return nil }
        if seeked.value, ready != nil, player.timeControlStatus == .playing, layer.isReadyForDisplay, player.currentTime().seconds >= wanted {
            let frame = milliseconds(since: start)
            let position = player.currentTime().seconds
            player.pause()
            player.replaceCurrentItem(with: nil)
            return (ready!, frame, position)
        }
        try? await Task.sleep(for: .milliseconds(2))
    }
    FileHandle.standardError.write(Data("timeout: status=\(item.status.rawValue) control=\(player.timeControlStatus.rawValue) layer=\(layer.isReadyForDisplay) t=\(player.currentTime().seconds)\n".utf8))
    return nil
}

@main struct Bench {
    @MainActor static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 5, let port = Int(args[1]), let runs = Int(args[2]), let resume = Double(args[3]), let delay = Int(args[4]) else {
            FileHandle.standardError.write(Data("usage: bench <port> <runs> <resume seconds> <delay ms>\n".utf8))
            exit(2)
        }
        _ = NSApplication.shared
        LoopbackProtocol.port = port
        let transport = WebexURLSessionTransport(protocolClasses: [LoopbackProtocol.self])
        let loader = URL(string: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=synthetic")!
        let page = URL(string: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/0123456789abcdef0123456789abcdef")!

        // Webex lookup: the link as Recman gives it (loader hop + API), then with the playback page
        // already known (API only).
        var viaLoader: [Double] = [], viaPage: [Double] = []
        var stream: RecordingStream?
        for run in 0...runs {
            var t = DispatchTime.now().uptimeNanoseconds
            stream = try? await lookup(player: loader, transport: transport)
            if run > 0 { viaLoader.append(milliseconds(since: t)) }
            t = DispatchTime.now().uptimeNanoseconds
            _ = try? await lookup(player: page, transport: transport)
            if run > 0 { viaPage.append(milliseconds(since: t)) }
        }
        guard stream != nil else { FileHandle.standardError.write(Data("lookup failed\n".utf8)); exit(1) }
        report("webex-lookup/loader+api", delay: delay, viaLoader)
        report("webex-lookup/api-only", delay: delay, viaPage)

        let hls = URL(string: "http://127.0.0.1:\(port)/hls/index.m3u8")!
        for mode in [StartMode.fromStart, .current, .preSeek] {
            var ready: [Double] = [], frame: [Double] = [], positions: [Double] = []
            for run in 0...runs {
                guard let result = await measurePlayer(hls, mode: mode, resume: resume) else { FileHandle.standardError.write(Data("player failed\n".utf8)); exit(1) }
                if run > 0 { ready.append(result.ready); frame.append(result.frame); positions.append(result.position) }
            }
            report("player/\(mode.rawValue)", delay: delay, frame, extra: ["ready_median_ms": stats(ready).median, "position_median_s": stats(positions).median])
        }
    }
}
