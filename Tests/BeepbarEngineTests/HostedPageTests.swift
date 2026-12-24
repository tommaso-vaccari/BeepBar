import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// The recordings page on the other side of the C ABI (#489): what is sent, and what an answer that comes late may do.
@Suite struct HostedPageTests {
    /// What the host was told, in order.
    private final class Host: @unchecked Sendable {
        struct Sent: Equatable { let command: HostedPageCommand; let number: UInt64; let text: String? }
        private let lock = NSLock()
        private var log: [Sent] = []
        private let (commands, continuation) = AsyncStream.makeStream(of: HostedPageCommand.self)
        var sent: [Sent] { lock.withLock { log } }
        var last: Sent { sent.last! }
        func note(_ command: HostedPageCommand, _ number: UInt64, _ text: String?) {
            lock.withLock { log.append(Sent(command: command, number: number, text: text)) }
            continuation.yield(command)
        }
        /// The next one of this kind since the last wait.
        func wait(for command: HostedPageCommand) async { for await sent in commands where sent == command { return } }
    }

    @PageActor private final class Delegate: ScriptedPageDelegate {
        var events: [PageEvent] = []
        var asked: [String] = []
        nonisolated init() {}
        func page(_ page: any ScriptedPage, decide navigation: PageNavigation) -> PageNavigationDecision {
            asked.append("\(navigation.url.absoluteString) \(navigation.isMainFrame)")
            return navigation.url.host == "good.polimi.it" ? .allow : .cancel
        }
        func page(_ page: any ScriptedPage, decideServerError status: Int) -> PageNavigationDecision { status == 503 ? .cancel : .allow }
        func page(_ page: any ScriptedPage, shouldLoadNewWindow url: URL, hasTargetFrame: Bool) -> Bool { !hasTargetFrame }
        func page(_ page: any ScriptedPage, didReport event: PageEvent) { events.append(event) }
    }

    @PageActor private final class Answers {
        var all: [String?] = []
        nonisolated init() {}
    }

    private let host = Host()
    private let pages = HostedPages()
    private let delegate = Delegate()
    private let good = URL(string: "https://good.polimi.it/a?b=1")!

    init() {
        let host = self.host
        pages.attach { host.note($0, $1, $2) }
    }

    /// A host that is there but never answers.
    @Test func aQuestionWithoutAnAnswerEnds() async {
        let pages = HostedPages(sleep: { _ in })
        pages.attach { _, _, _ in }
        let page = await silentPage(pages)
        #expect(await page.cookies().isEmpty)
        await page.setCookies([HTTPCookie(properties: [.name: "a", .value: "b", .domain: ".polimi.it", .path: "/"])!])
    }

    @PageActor private func silentPage(_ pages: HostedPages) -> HostedPage { pages.makePage() as! HostedPage }

    @PageActor private func open() -> HostedPage {
        let page = pages.makePage() as! HostedPage
        page.delegate = delegate
        return page
    }

    /// Everything the host said before this is with the page.
    private func settle() { _ = pages.decide(.serverError(status: 200), command: 0) }

    @Test func commandsGoOutInOrderAndEventsKeepThePagesAddress() async {
        let page = await open()
        await page.load(good)
        #expect(host.sent.map(\.command) == [.open, .load] && host.last.text == good.absoluteString)
        #expect(await page.isLoading, "as a browser of our own, from the moment it is asked")
        let load = host.last.number
        pages.received(.loadStarted(navigation: 1), command: load, url: good.absoluteString, isLoading: true)
        pages.received(.loadFinished(navigation: 1), command: load, url: "https://good.polimi.it/end", isLoading: false)
        settle()
        #expect(await delegate.events == [.loadStarted(navigation: 1), .loadFinished(navigation: 1)])
        #expect(await page.url?.path == "/end")
        #expect(await !page.isLoading)
    }

    @Test func anEventOfALoadThatWasReplacedIsDropped() async {
        let page = await open()
        await page.load(good)
        let first = host.last.number
        await page.stopLoading()
        await page.load(URL(string: "https://good.polimi.it/second")!)
        pages.received(.loadFinished(navigation: 1), command: first, url: good.absoluteString, isLoading: false)
        pages.received(.cookiesChanged, command: first, url: good.absoluteString, isLoading: false)
        #expect(!pages.decide(.navigation(url: good.absoluteString, isMainFrame: true), command: first), "nor does it go on loading")
        #expect(await delegate.events == [.cookiesChanged], "the cookies are the page's, not the load's")
        #expect(await page.url?.path == "/second")
        #expect(await page.isLoading)
        #expect(await delegate.asked.isEmpty)
    }

    @Test func theDecisionIsThereWhenTheCallReturns() async {
        _ = await open()
        let number = host.last.number
        #expect(pages.decide(.navigation(url: good.absoluteString, isMainFrame: false), command: number))
        #expect(!pages.decide(.navigation(url: "https://evil.example/", isMainFrame: true), command: number))
        #expect(!pages.decide(.navigation(url: "", isMainFrame: true), command: number))
        #expect(!pages.decide(.serverError(status: 503), command: number))
        #expect(pages.decide(.newWindow(url: good.absoluteString, hasTargetFrame: false), command: number))
        #expect(await delegate.asked == ["\(good.absoluteString) false", "https://evil.example/ true"])
    }

    @Test func aScriptIsAnsweredOnceAndClosingAnswersTheRest() async {
        let page = await open()
        let answers = Answers()
        await page.run(PageScript("1 + 1")) { answers.all.append($0) }
        await page.run(PageScript("return a;", arguments: ["a": "\"</x>"])) { answers.all.append($0) }
        let numbers = host.sent.suffix(2).map(\.number)
        #expect(host.last.text?.contains("const a = ") == true)
        pages.answered(numbers[0], "2", url: nil, isLoading: false)
        pages.answered(numbers[0], "3", url: nil, isLoading: false)
        settle()
        #expect(await answers.all == ["2"])
        await page.close()
        #expect(await answers.all == ["2", nil])
        await page.run(PageScript("late")) { answers.all.append($0) }
        #expect(await answers.all == ["2", nil, nil])
        #expect(host.last.command == .close, "a closed page asks for nothing")
    }

    @Test func cookiesMakeTheRoundTrip() async throws {
        let page = await open()
        // Within the 400 days that macOS leaves a cookie.
        let expires = Int(Date().timeIntervalSince1970) + 30 * 86_400
        let json = #"[{"name":"SSO","value":"a=b;c","domain":".polimi.it","path":"/","secure":true,"httpOnly":true},{"name":"WBX","value":"é","domain":"politecnicomilano.webex.com","path":"/x","expires":\#(expires),"secure":false,"httpOnly":false}]"#
        async let read = page.cookies()
        await host.wait(for: .cookies)
        pages.answered(host.last.number, json, url: nil, isLoading: false)
        let cookies = await read
        #expect(cookies.map(\.name) == ["SSO", "WBX"] && cookies.map(\.isSecure) == [true, false] && cookies.map(\.isHTTPOnly) == [true, false])
        #expect(cookies.map(\.expiresDate?.timeIntervalSince1970) == [nil, Double(expires)])

        async let written: Void = page.setCookies(cookies)
        await host.wait(for: .setCookies)
        let sent = try JSONDecoder().decode([HostedCookie].self, from: Data(host.last.text!.utf8))
        #expect(try sent == JSONDecoder().decode([HostedCookie].self, from: Data(json.utf8)))
        pages.answered(host.last.number, nil, url: nil, isLoading: false)
        await written
        async let none = page.cookies()
        await host.wait(for: .cookies)
        pages.answered(host.last.number, "not json", url: nil, isLoading: false)
        #expect(await none.isEmpty)
    }

    @Test func aHostThatLeavesKeepsNobodyWaiting() async {
        let page = await open()
        async let read = page.cookies()
        await host.wait(for: .cookies)
        pages.detach()
        #expect(await read.isEmpty)
        let count = host.sent.count
        await page.load(good)
        #expect(host.sent.count == count)
        #expect(!pages.decide(.navigation(url: good.absoluteString, isMainFrame: true), command: 99))
        #expect(await open().cookies().isEmpty, "nobody to ask")
    }

    /// A browser that died answers nothing of what it had been asked; what was asked later is the next one's.
    @Test func aBrowserThatDiesAnswersWhatItWasAsked() async {
        let page = await open()
        let answers = Answers()
        await page.run(PageScript("1")) { answers.all.append($0) }
        let asked = host.last.number
        await page.run(PageScript("2")) { answers.all.append($0) }
        pages.received(.processEnded, command: asked, url: nil, isLoading: false)
        settle()
        #expect(await answers.all == [nil])
        #expect(await delegate.events == [.processEnded])
        pages.answered(asked + 1, "two", url: nil, isLoading: false)
        settle()
        #expect(await answers.all == [nil, "two"])
    }

    @Test func aSecondPageEndsTheFirst() async {
        let first = await open()
        let old = host.last.number
        let second = await open()
        pages.received(.windowClosed, command: old, url: nil, isLoading: false)
        settle()
        #expect(await delegate.events.isEmpty)
        #expect(first !== second)
        #expect(host.sent.map(\.command) == [.open, .close, .open])
    }
}
