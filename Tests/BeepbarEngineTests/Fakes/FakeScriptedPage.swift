import BeepbarCore
import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A browser that goes where the test tells it: `onLoad` plays the server and `onRun` the page.
/// Nothing happens by itself and nothing waits for the clock.
@MainActor final class FakeScriptedPage: ScriptedPage {
    enum Event: Equatable { case load, run, show, cookies }

    weak var delegate: (any ScriptedPageDelegate)?
    var url: URL?
    var isLoading = false
    var jar: [HTTPCookie] = []
    private(set) var loads: [URL] = []
    private(set) var runs: [PageScript] = []
    private(set) var shows = 0
    private(set) var hides = 0
    private(set) var closed = false
    private var navigation: UInt64 = 0

    var onLoad: (FakeScriptedPage, URL) -> Void = { _, _ in }
    var onRun: (FakeScriptedPage, PageScript, @escaping @MainActor (String?) -> Void) -> Void = { _, _, _ in }

    /// What the session did, in order, for a test to await.
    let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation

    init() { (events, continuation) = AsyncStream.makeStream(of: Event.self) }

    func wait(for event: Event) async {
        for await seen in events where seen == event { return }
    }

    func load(_ url: URL) {
        loads.append(url)
        onLoad(self, url)
        continuation.yield(.load)
    }

    func stopLoading() {}

    func run(_ script: PageScript, completion: @escaping @MainActor (String?) -> Void) {
        runs.append(script)
        onRun(self, script, completion)
        continuation.yield(.run)
    }

    func cookies() async -> [HTTPCookie] { jar }
    func setCookies(_ cookies: [HTTPCookie]) async { jar += cookies }
    func deleteCookie(_ cookie: HTTPCookie) async { jar.removeAll { $0.name == cookie.name && $0.domain == cookie.domain } }
    func showToUser() { shows += 1; continuation.yield(.show) }
    func hide() { hides += 1 }
    func close() { closed = true }

    /// A whole main-frame load of `url`, as a browser reports it: the policy first, then the events.
    @discardableResult func navigate(to url: URL) -> Bool {
        guard delegate?.page(self, decide: PageNavigation(url: url, isMainFrame: true)) == .allow else { return false }
        navigation += 1
        delegate?.page(self, didReport: .loadStarted(navigation: navigation))
        self.url = url
        delegate?.page(self, didReport: .loadFinished(navigation: navigation))
        return true
    }

    /// A load whose main-frame response is a server error.
    func failWithServerError(_ status: Int) {
        navigation += 1
        delegate?.page(self, didReport: .loadStarted(navigation: navigation))
        _ = delegate?.page(self, decideServerError: status)
    }

    func addCookie(_ cookie: HTTPCookie) {
        jar.append(cookie)
        continuation.yield(.cookies)
        delegate?.page(self, didReport: .cookiesChanged)
    }
}
