import BeepbarCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the engine tells the host's browser (#489). The raw values are `BEEPBAR_PAGE_*` of the C ABI.
public enum HostedPageCommand: Int32, Sendable {
    /// A new, empty browser without saved data. The number is the page's.
    case open = 1
    /// The text is the address.
    case load = 2
    case stop = 3
    /// The text is one JavaScript expression. Answered with the string it gives, or nothing.
    case run = 4
    /// Answered with every cookie, as JSON.
    case cookies = 5
    /// The text is an array of cookies. Answered once the browser holds them.
    case setCookies = 6
    /// The text is one cookie. Answered once it is gone.
    case deleteCookie = 7
    case show = 8
    case hide = 9
    /// Discards the browser, its window and its data.
    case close = 10
}

/// The browser of the host behind `ScriptedPage`. The host's thread owns the browser and only carries
/// out what `send` brings; its events and answers come back through `HostedPages`.
///
/// Every command has a number, one sequence for all pages. The host repeats the number of the last
/// command it carried out in every event, so what was still on its way when the engine stopped a load,
/// started another or closed the page is told apart and dropped: with a browser on the engine's own
/// thread, as on the Mac, such an event does not exist.
@PageActor final class HostedPage: ScriptedPage {
    weak var delegate: (any ScriptedPageDelegate)?
    private(set) var url: URL?
    private(set) var isLoading = false

    private let host: HostedPages
    /// The page's own number: its `open`.
    private var opened: UInt64 = 0
    /// The last command that ends a load. An event from before it is about a page that is gone.
    private var current: UInt64 = 0
    private var answers: [UInt64: @PageActor (String?) -> Void] = [:]
    private var isClosed = false

    init(host: HostedPages) {
        self.host = host
        opened = host.send(.open, nil)
        current = opened
    }

    // MARK: ScriptedPage

    func load(_ url: URL) {
        guard !isClosed else { return }
        current = host.send(.load, url.absoluteString)
        (self.url, isLoading) = (url, true)
    }

    func stopLoading() {
        guard !isClosed else { return }
        current = host.send(.stop, nil)
        isLoading = false
    }

    func run(_ script: PageScript, completion: @escaping @PageActor (String?) -> Void) {
        ask(.run, script.expression, completion)
    }

    func cookies() async -> [HTTPCookie] {
        HostedCookie.decode(await answer(.cookies, nil))
    }

    func setCookies(_ cookies: [HTTPCookie]) async {
        guard !cookies.isEmpty else { return }
        _ = await answer(.setCookies, HostedCookie.encode(cookies.map(HostedCookie.init)))
    }

    func deleteCookie(_ cookie: HTTPCookie) async {
        _ = await answer(.deleteCookie, HostedCookie.encode(HostedCookie(cookie)))
    }

    func showToUser() { if !isClosed { host.send(.show, nil) } }
    func hide() { if !isClosed { host.send(.hide, nil) } }

    func close() {
        guard !isClosed else { return }
        host.send(.close, nil)
        end()
    }

    // MARK: From the host

    /// Nobody will answer any more: whoever waits gets nothing instead of waiting for ever.
    func end() {
        isClosed = true
        isLoading = false
        let waiting = answers
        answers = [:]
        waiting.values.forEach { $0(nil) }
    }

    func received(_ event: PageEvent, command: UInt64, url: URL?, isLoading: Bool) {
        guard !isClosed, command >= opened else { return }
        switch event {
        // Not about a load: also true while a newer command is on its way.
        case .cookiesChanged, .windowClosed, .processEnded: break
        case .loadStarted, .loadRedirected, .loadFinished, .loadFailed: guard command >= current else { return }
        }
        if command >= current { (self.url, self.isLoading) = (url, isLoading) }
        if event == .processEnded {
            // What it had been asked died with it, and only scripts have a time limit in the engine.
            for request in answers.keys.sorted() where request <= command { answers.removeValue(forKey: request)?(nil) }
        }
        delegate?.page(self, didReport: event)
    }

    func answered(_ request: UInt64, _ text: String?, url: URL?, isLoading: Bool) {
        guard let answer = answers.removeValue(forKey: request) else { return }
        // A script is asked for after the load it reads: what the page shows now is what it read.
        if request >= current { (self.url, self.isLoading) = (url, isLoading) }
        answer(text)
    }

    func decides(_ command: UInt64) -> Bool { !isClosed && command >= current }

    /// The number of the question, `nil` when it was answered with nothing at once.
    @discardableResult private func ask(_ command: HostedPageCommand, _ text: String?, _ answer: @escaping @PageActor (String?) -> Void) -> UInt64? {
        guard !isClosed, host.isAttached else { answer(nil); return nil }
        // The host answers from its own thread, through this actor: never before this returns.
        let request = host.send(command, text)
        answers[request] = answer
        return request
    }

    /// Scripts and loads have a time limit in `RecmanSession`, the rest has it here: a host that never answers must not
    /// keep a list loading for ever.
    private func answer(_ command: HostedPageCommand, _ text: String?) async -> String? {
        let sleep = host.sleep
        var limit: Task<Void, Never>?
        defer { limit?.cancel() }
        return await withCheckedContinuation { continuation in
            guard let request = ask(command, text, { continuation.resume(returning: $0) }) else { return }
            limit = Task { @PageActor [weak self] in
                do { try await sleep(HostedPages.answerLimit) } catch { return }
                self?.answers.removeValue(forKey: request)?(nil)
            }
        }
    }
}

/// The one door between the engine's recordings page and the host. The host's calls may come from any
/// thread; `decide` alone waits for its answer, because a browser wants it before its callback returns.
public final class HostedPages: Sendable {
    /// Command, number, text. Called on the page's actor: it must return at once and not call back.
    public typealias Send = @Sendable (HostedPageCommand, UInt64, String?) -> Void

    static let answerLimit: Duration = .seconds(10)

    private let state = PageState()
    fileprivate let sleep: @Sendable (Duration) async throws -> Void

    public init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) { self.sleep = sleep }

    /// The host has a browser from now on. Another one before it is gone, with its page.
    /// Never call this or `detach` from `PageActor`: both wait for its queue.
    public func attach(_ send: @escaping Send) {
        detach()
        sync { $0.send = send }
    }

    /// Without a host nothing loads and every question is answered with nothing.
    @PageActor public var isAttached: Bool { state.send != nil }

    /// The browser for a `RecmanSession`. One at a time: a second one ends the first.
    @PageActor public func makePage() -> any ScriptedPage {
        state.page?.close()
        let page = HostedPage(host: self)
        state.page = page
        return page
    }

    /// `url` and `isLoading` are the browser's at the moment of the event.
    public func received(_ event: PageEvent, command: UInt64, url: String?, isLoading: Bool) {
        onPage { $0.received(event, command: command, url: url.flatMap { URL(string: $0) }, isLoading: isLoading) }
    }

    public func answered(_ request: UInt64, _ text: String?, url: String?, isLoading: Bool) {
        onPage { $0.answered(request, text, url: url.flatMap { URL(string: $0) }, isLoading: isLoading) }
    }

    public enum Question: Sendable, Equatable {
        case navigation(url: String, isMainFrame: Bool)
        case serverError(status: Int)
        case newWindow(url: String, hasTargetFrame: Bool)
    }

    /// Whether the browser goes on. An address the engine cannot read, and a load it no longer wants, never do.
    public func decide(_ question: Question, command: UInt64) -> Bool {
        onPageNow { page in
            guard page.decides(command), let delegate = page.delegate else { return false }
            switch question {
            case .navigation(let address, let isMainFrame):
                guard let url = URL(string: address) else { return false }
                return delegate.page(page, decide: PageNavigation(url: url, isMainFrame: isMainFrame)) == .allow
            case .serverError(let status):
                return delegate.page(page, decideServerError: status) == .allow
            case .newWindow(let address, let hasTargetFrame):
                guard let url = URL(string: address) else { return false }
                return delegate.page(page, shouldLoadNewWindow: url, hasTargetFrame: hasTargetFrame)
            }
        } ?? false
    }

    /// The host is going: nothing more is sent, and whoever waits for it gets no answer.
    public func detach() {
        sync { state in
            state.send = nil
            state.page?.end()
            state.page = nil
        }
    }

    @PageActor @discardableResult fileprivate func send(_ command: HostedPageCommand, _ text: String?) -> UInt64 {
        state.last += 1
        state.send?(command, state.last, text)
        return state.last
    }

    private func onPage(_ work: @escaping @PageActor @Sendable (HostedPage) -> Void) {
        let state = self.state
#if os(Windows)
        PageActor.async { if let page = state.page { work(page) } }
#else
        // Order matters, and a `Task` per call does not keep it.
        DispatchQueue.main.async { PageActor.assumeIsolated { if let page = state.page { work(page) } } }
#endif
    }

    private func onPageNow<T: Sendable>(_ work: @PageActor (HostedPage) -> T) -> T? { sync { $0.page.map(work) } }

    private func sync<T: Sendable>(_ work: @PageActor (PageState) -> T) -> T {
        let state = self.state
#if os(Windows)
        return PageActor.sync { work(state) }
#else
        if Thread.isMainThread { return PageActor.assumeIsolated { work(state) } }
        return DispatchQueue.main.sync { PageActor.assumeIsolated { work(state) } }
#endif
    }

    @PageActor private final class PageState {
        var send: Send?
        var page: HostedPage?
        var last: UInt64 = 0
        nonisolated init() {}
    }
}

/// A cookie as the host reads and writes it. `expires` is in seconds since 1970, absent for a session cookie.
struct HostedCookie: Codable, Equatable {
    var name: String
    var value: String
    var domain: String
    var path: String
    var expires: Double?
    var secure: Bool
    var httpOnly: Bool

    init(_ cookie: HTTPCookie) {
        (name, value, domain, path) = (cookie.name, cookie.value, cookie.domain, cookie.path)
        (expires, secure, httpOnly) = (cookie.expiresDate?.timeIntervalSince1970, cookie.isSecure, cookie.isHTTPOnly)
    }

    var cookie: HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
        if let expires { properties[.expires] = Date(timeIntervalSince1970: expires) }
        // Present means true for Foundation, whatever the value.
        if secure { properties[.secure] = "TRUE" }
        if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        return HTTPCookie(properties: properties)
    }

    static func encode(_ value: some Encodable) -> String {
        // Strings, numbers and flags: this cannot fail, and an empty text is refused by the host.
        (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    static func decode(_ json: String?) -> [HTTPCookie] {
        guard let json, let cookies = try? JSONDecoder().decode([HostedCookie].self, from: Data(json.utf8)) else { return [] }
        return cookies.compactMap(\.cookie)
    }
}

extension EngineCookie {
    /// From the JSON the host writes for its page too (`HostedCookie`); `nil` when the text is not an array of them.
    public static func decode(_ json: String) -> [EngineCookie]? {
        (try? JSONDecoder().decode([HostedCookie].self, from: Data(json.utf8)))?.map {
            EngineCookie(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path,
                         expiresAt: $0.expires.map { Date(timeIntervalSince1970: $0) }, isSecure: $0.secure, isHTTPOnly: $0.httpOnly)
        }
    }

    var httpCookie: HTTPCookie? { HostedCookie(self).cookie }
}

extension HostedCookie {
    fileprivate init(_ cookie: EngineCookie) {
        (name, value, domain, path) = (cookie.name, cookie.value, cookie.domain, cookie.path)
        (expires, secure, httpOnly) = (cookie.expiresAt?.timeIntervalSince1970, cookie.isSecure, cookie.isHTTPOnly)
    }
}
