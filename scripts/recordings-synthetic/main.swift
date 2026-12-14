import AppKit
import Darwin
import Foundation
import WebKit

final class MemorySampler: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: UInt64 = 0
    private let baseline: Set<pid_t>
    private let responsible: (@convention(c) (pid_t) -> pid_t)? = {
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(p, to: (@convention(c) (pid_t) -> pid_t).self)
    }()
    private static func processes() -> [(pid_t, UInt64)] {
        var pids = [pid_t](repeating: 0, count: 4096)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return [] }
        return pids.prefix(count).compactMap { pid in
            var path = [CChar](repeating: 0, count: 4096)
            let n = Int(proc_pidpath(pid, &path, UInt32(path.count)))
            guard n > 0, String(decoding: path.prefix(n).map { UInt8(bitPattern: $0) }, as: UTF8.self).contains("com.apple.WebKit.") else { return nil }
            var info = proc_taskinfo()
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size)) == Int32(MemoryLayout<proc_taskinfo>.size) else { return nil }
            return (pid, info.pti_resident_size)
        }
    }
    init() { baseline = Set(Self.processes().map(\.0)) }
    func sample() {
        let owner = responsible?(getpid())
        let bytes = Self.processes().filter { pid, _ in
            !baseline.contains(pid) && (responsible == nil || owner == nil || responsible?(pid) == owner)
        }.reduce(UInt64(0)) { $0 + $1.1 }
        lock.lock(); peak = max(peak, bytes); lock.unlock()
    }
    func reset() { lock.lock(); peak = 0; lock.unlock() }
    var peakMB: Double { lock.lock(); defer { lock.unlock() }; return Double(peak) / 1_048_576 }
}

@MainActor final class Fixture: NSObject, WKNavigationDelegate {
    let view: WKWebView
    var loads = 0
    var failure: Error?
    override init() {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        super.init(); view.navigationDelegate = self
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loads += 1 }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failure = error }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.host == "127.0.0.1" ? .allow : .cancel)
    }
    func wait(after prior: Int) async throws {
        for _ in 0..<1000 {
            if let failure { throw failure }
            if loads > prior { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NSError(domain: "fixture timeout", code: 1)
    }
    func run(_ script: String, arguments: [String: Any]? = nil) async -> String? {
        await withCheckedContinuation { c in
            let done: @MainActor @Sendable (Result<Any, Error>) -> Void = { c.resume(returning: (try? $0.get()) as? String) }
            if let arguments { view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient, completionHandler: done) }
            else { view.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: done) }
        }
    }
    func submit(_ script: String, arguments: [String: Any]? = nil) async throws -> String {
        let prior = loads
        guard let result = await run(script, arguments: arguments) else { throw NSError(domain: "script failed", code: 2) }
        if result == "submitted" { try await wait(after: prior) }
        return result
    }
}

@main struct Main {
    @MainActor static func main() async throws {
        let port = Int(CommandLine.arguments[1])!, courses = Int(CommandLine.arguments[2])!, pages = Int(CommandLine.arguments[3])!, runs = Int(CommandLine.arguments[4])!
        _ = NSApplication.shared
        let sampler = MemorySampler()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        timer.schedule(deadline: .now(), repeating: .milliseconds(100)); timer.setEventHandler { sampler.sample() }; timer.resume()
        let fixture = Fixture()
        fixture.view.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/?pages=\(pages)")!))
        try await fixture.wait(after: 0)
        var samples: [[String: Any]] = []
        for run in 0...runs {
            sampler.reset()
            let start = ContinuousClock.now
            let priorLoads = fixture.loads
            var total = 0
            for index in 1...courses {
                let code = String(format: "%06d", index), key = RecmanCourseKey(courseCode: code, academicYear: 2026)!
                guard try await fixture.submit(RecmanScripts.clearColumnFilters) == "clean",
                      try await fixture.submit(RecmanScripts.search, arguments: ["code": code, "year": "2026"]) == "submitted" else { throw NSError(domain: "search", code: 3) }
                let perPage = try await fixture.submit(RecmanScripts.hundredPerPage)
                guard ["submitted", "unchanged"].contains(perPage) else { throw NSError(domain: "page size", code: 4) }
                var listing = RecmanArchiveListing(key: key)
                while true {
                    guard let json = await fixture.run(RecmanScripts.resultsPage) else { throw NSError(domain: "results", code: 5) }
                    let more = try listing.add(RecmanResultsPage.decode(json))
                    if !more { break }
                    guard try await fixture.submit(RecmanScripts.nextPage) == "submitted" else { throw NSError(domain: "next", code: 6) }
                }
                guard listing.recordings.count == pages else { throw NSError(domain: "incomplete", code: 7) }
                total += listing.recordings.count
            }
            sampler.sample()
            let components = (ContinuousClock.now - start).components
            let ms = Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
            samples.append(["run": run, "milliseconds": ms, "peakWebKitRSSMiB": sampler.peakMB, "recordings": total, "loads": fixture.loads - priorLoads])
        }
        timer.cancel()
        let data = try JSONSerialization.data(withJSONObject: samples)
        print(String(decoding: data, as: UTF8.self))
    }
}
