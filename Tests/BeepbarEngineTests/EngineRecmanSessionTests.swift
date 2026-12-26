import BeepbarCore
@_spi(Testing) @testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

private let archiveURL = URL(string: "https://\(RecmanURLPolicy.archiveHost)\(RecmanURLPolicy.archivePath)")!
private let loginURL = URL(string: "https://aunicalogin.polimi.it/aunicalogin/login.do")!
private let playerURL = URL(string: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/0123456789abcdef0123456789abcdef")!
private let webexLoginURL = URL(string: "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/login?siteurl=politecnicomilano")!
private let webexIDBrokerURL = URL(string: "https://idbroker-eu.webex.com/idb/login")!
private let key = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!

private func previewURL(_ id: String) -> URL { URL(string: "\(archiveURL.absoluteString)?evn_preview_link&transfer_id=\(id)")! }

private let recording = RecmanRecording(id: "a1", courseCode: "058167", academicYear: 2026, title: "Fixture",
                                        recordedAt: Date(timeIntervalSince1970: 0), kind: "", duration: "97 min", size: nil,
                                        previewURL: previewURL("a1"))

private func ticket() -> HTTPCookie {
    HTTPCookie(properties: [.name: "ticket", .value: "fixture", .domain: ".webex.com", .path: "/", .secure: "TRUE"])!
}

private func facts(archive: Bool = false, credentials: Bool = false) -> String {
    #"{"hasArchiveForm":\#(archive),"hasAutomaticRedirectForm":false,"asksForCredentials":\#(credentials),"hasServiceError":false}"#
}

private func results(ids: [String], total: Int, hasNext: Bool) -> String {
    let rows = ids.enumerated().map { index, id in
        #"{"cells":["","2026 / 27","\#(30 - index)/09/2026 12:29","058167 - COURSE (TEACHER)","Lezione","Title \#(id)","","97 min",""],"previewURL":"\#(previewURL(id).absoluteString)"}"#
    }
    return #"{"rows":[\#(rows.joined(separator: ","))],"total":\#(total),"hasNext":\#(hasNext),"saysEmpty":false,"searchedCode":"058167","searchedYear":"2026"}"#
}

private final class FakeWebexTransport: WebexHTTPTransport {
    let answer: @Sendable (URLRequest) -> WebexHTTPResponse

    init(answer: @escaping @Sendable (URLRequest) -> WebexHTTPResponse = { _ in WebexHTTPResponse(status: 403, location: nil, body: Data("{}".utf8)) }) {
        self.answer = answer
    }

    func send(_ request: URLRequest, limit: Int) async throws -> WebexHTTPResponse { answer(request) }
}

/// One session over one fake page, with a clock the test moves.
@PageActor private struct Harness {
    let page = FakeScriptedPage()
    let clock = FakeClock(now: Date(timeIntervalSinceReferenceDate: 0))
    let log = FakeEngineLog()
    let session: RecmanSession

    init(transport: any WebexHTTPTransport = FakeWebexTransport()) {
        let page = page
        session = RecmanSession(makePage: { page }, transport: transport, clock: clock, log: log)
    }

    /// A signed-in Polimi: the entry address redirects to the archive, whose search form answers.
    func serveArchive(pages: [String] = [results(ids: ["a1"], total: 1, hasNext: false)]) {
        var remaining = pages
        page.onLoad = { page, url in
            if url == PolimiPage.entryURL { page.navigate(to: archiveURL) }
            else if RecmanURLPolicy.previewTransferID(url) != nil { page.navigate(to: playerURL) }
        }
        page.onRun = { page, script, answer in
            switch script.source {
            case RecmanScripts.pageFacts: answer(facts(archive: page.url == archiveURL))
            case RecmanScripts.clearColumnFilters: answer("clean")
            case RecmanScripts.search:
                page.navigate(to: archiveURL)
                answer("submitted")
            case RecmanScripts.hundredPerPage: answer("unchanged")
            case RecmanScripts.resultsPage: answer(remaining.removeFirst())
            case RecmanScripts.nextPage:
                page.navigate(to: archiveURL)
                answer("submitted")
            default: answer("")
            }
        }
    }
}

/// The recordings flow over the scripted-page seam: what both hosts get, without a browser.
@PageActor @Suite struct EngineRecmanSessionTests {
    @Test func listingEntersSearchesAndTurnsEveryPage() async throws {
        let harness = Harness()
        harness.serveArchive(pages: [results(ids: ["a1", "a2"], total: 3, hasNext: true), results(ids: ["a3"], total: 3, hasNext: false)])
        await harness.session.open(cookies: [])

        let recordings = try await harness.session.recordings(for: key)

        #expect(Set(recordings.map(\.id)) == ["a1", "a2", "a3"])
        #expect(harness.page.loads == [PolimiPage.entryURL])
        #expect(harness.page.runs.first { $0.source == RecmanScripts.search }?.arguments == ["code": "058167", "year": "2026"])
        #expect(harness.page.shows == 0)
        harness.session.close()
        #expect(harness.page.closed)
        #expect(harness.session.isOpen == false)
    }

    @Test func resultsReadFromAPageThatLeftPolimiAreRefused() async throws {
        let harness = Harness()
        harness.serveArchive()
        let serve = harness.page.onRun
        harness.page.onRun = { page, script, answer in
            if script.source == RecmanScripts.resultsPage { page.url = URL(string: "https://example.com/") }
            serve(page, script, answer)
        }
        await harness.session.open(cookies: [])

        await #expect(throws: RecmanBrowserError.unrecognized) { try await harness.session.recordings(for: key) }
    }

    @Test func aBackgroundListingThatMeetsASignInPageAsksForSignInWithoutAWindow() async throws {
        let harness = Harness()
        harness.page.onLoad = { page, _ in page.navigate(to: loginURL) }
        harness.page.onRun = { _, _, answer in answer(facts(credentials: true)) }
        await harness.session.open(cookies: [])

        await #expect(throws: RecmanBrowserError.needsSignIn) { try await harness.session.recordings(for: key) }
        #expect(harness.page.shows == 0)
    }

    @Test func anInteractiveSignInShowsTheWindowUntilTheArchiveIsReached() async throws {
        let harness = Harness()
        harness.page.onLoad = { page, _ in page.navigate(to: loginURL) }
        harness.page.onRun = { page, _, answer in answer(facts(archive: page.url == archiveURL, credentials: page.url == loginURL)) }
        await harness.session.open(cookies: [])
        let signIn = Task { try await harness.session.signIn() }

        await harness.page.wait(for: .show)
        harness.page.navigate(to: archiveURL)

        try await signIn.value
        #expect(harness.page.shows == 1)
        #expect(harness.page.hides > 0)
    }

    @Test func closingTheSignInWindowCancels() async throws {
        let harness = Harness()
        harness.page.onLoad = { page, _ in page.navigate(to: loginURL) }
        harness.page.onRun = { _, _, answer in answer(facts(credentials: true)) }
        await harness.session.open(cookies: [])
        let signIn = Task { try await harness.session.signIn() }

        await harness.page.wait(for: .show)
        harness.session.page(harness.page, didReport: .windowClosed)

        await #expect(throws: CancellationError.self) { try await signIn.value }
    }

    @Test(.timeLimit(.minutes(1))) func aHungEntryRestartsTwiceThenEndsAtItsDeadline() async throws {
        let harness = Harness()
        await harness.session.open(cookies: [])
        let listing = Task { try await harness.session.recordings(for: key) }
        await harness.page.wait(for: .load)

        // The deadline and the stall timer.
        for _ in 0..<2 {
            await harness.clock.waitForSleepers(2)
            harness.clock.advance(by: 8)
            await harness.page.wait(for: .load)
        }
        await harness.clock.waitForSleepers(2)
        harness.clock.advance(by: 14)

        await #expect(throws: RecmanBrowserError.unavailable) { try await listing.value }
        #expect(harness.page.loads == Array(repeating: PolimiPage.entryURL, count: 3))
    }

    @Test(.timeLimit(.minutes(1))) func aScriptThatNeverAnswersEndsAtItsTimeoutAndItsLateAnswerIsDropped() async throws {
        let harness = Harness()
        var late: (@PageActor (String?) -> Void)?
        harness.page.onRun = { _, _, answer in late = answer }
        await harness.session.open(cookies: [])
        let script = Task { try await harness.session.runScript(PageScript("never")) }

        await harness.clock.waitForSleepers(1)
        harness.clock.advance(by: 10)

        await #expect(throws: RecmanBrowserError.unavailable) { try await script.value }
        late?("too late")
    }

    @Test(.timeLimit(.minutes(1))) func closingEndsAScriptInFlight() async throws {
        let harness = Harness()
        await harness.session.open(cookies: [])
        let script = Task { try await harness.session.runScript(PageScript("never")) }
        await harness.page.wait(for: .run)

        harness.session.close()

        await #expect(throws: CancellationError.self) { try await script.value }
    }

    @Test func aPreviewThatLeadsToWebexGivesThePlayerLinkWithoutLoadingIt() async throws {
        let harness = Harness()
        harness.serveArchive()
        await harness.session.open(cookies: [])

        let player = try await harness.session.playbackURL(for: recording)

        #expect(player == playerURL)
        #expect(harness.page.url == archiveURL)
    }

    @Test func aServerErrorOnAnOldArchivePageEntersAgainOnce() async throws {
        let harness = Harness()
        harness.serveArchive()
        let serve = harness.page.onLoad
        var previews = 0
        harness.page.onLoad = { page, url in
            if RecmanURLPolicy.previewTransferID(url) != nil {
                previews += 1
                if previews == 1 { return page.failWithServerError(500) }
            }
            serve(page, url)
        }
        await harness.session.open(cookies: [])
        // Already on the archive, as a page left from before a sleep is.
        harness.page.url = archiveURL

        let player = try await harness.session.playbackURL(for: recording)

        #expect(player == playerURL)
        #expect(harness.page.loads == [previewURL("a1"), PolimiPage.entryURL, previewURL("a1")])
    }

    @Test func aLoneNavigationOutsidePolimiIsRefused() async throws {
        let harness = Harness()
        var allowed: Bool?
        harness.page.onLoad = { page, _ in
            allowed = page.navigate(to: URL(string: "https://example.com/")!)
        }
        await harness.session.open(cookies: [])

        await #expect(throws: RecmanBrowserError.unrecognized) { try await harness.session.recordings(for: key) }
        #expect(allowed == false)
    }

    @Test func aHiddenWebexSignInEndsOnTheTicketAndNeverLoadsThePlayer() async throws {
        let harness = Harness()
        var reachedPlayer: Bool?
        harness.page.onLoad = { page, url in
            guard url == webexLoginURL else { return }
            page.navigate(to: webexIDBrokerURL)
            page.jar.append(ticket())
            reachedPlayer = page.navigate(to: playerURL)
        }
        harness.page.onRun = { _, _, answer in answer(facts()) }
        await harness.session.open(cookies: [])

        try await harness.session.runWebexSignIn(loginURL: webexLoginURL, interactive: false)

        #expect(reachedPlayer == false)
        #expect(harness.page.shows == 0)
        #expect(harness.page.loads.last == URL(string: "about:blank"))
    }

    @Test func aQuietWebexSignInThatNeedsCredentialsFailsWithoutAWindow() async throws {
        let harness = Harness()
        harness.page.onLoad = { page, url in if url == webexLoginURL { page.navigate(to: webexIDBrokerURL) } }
        harness.page.onRun = { _, _, answer in answer(facts(credentials: true)) }
        await harness.session.open(cookies: [])

        await #expect(throws: RecmanBrowserError.needsSignIn) {
            try await harness.session.runWebexSignIn(loginURL: webexLoginURL, interactive: false)
        }
        #expect(harness.page.shows == 0)
    }

    @Test func anInteractiveWebexSignInFinishesWhenTheUserGetsATicket() async throws {
        let harness = Harness()
        harness.page.onLoad = { page, url in if url == webexLoginURL { page.navigate(to: webexIDBrokerURL) } }
        harness.page.onRun = { _, _, answer in answer(facts(credentials: true)) }
        await harness.session.open(cookies: [])
        let signIn = Task { try await harness.session.runWebexSignIn(loginURL: webexLoginURL, interactive: true) }

        await harness.page.wait(for: .show)
        harness.page.addCookie(ticket())

        try await signIn.value
    }

    @Test func aPreparedStreamNeverSignsInAndKeepsTheSignedOutReason() async throws {
        let harness = Harness()
        await harness.session.open(cookies: [])

        let failure = await #expect(throws: RecmanBrowserError.self) {
            try await harness.session.prepareStream(for: recording, player: playerURL)
        }

        #expect(failure == .needsEmail)
        #expect(harness.page.loads.isEmpty)
        #expect(harness.page.shows == 0)
    }

    @Test func aSignedInLookupReturnsTheStreamAndLogsNeitherAddressNorCookie() async throws {
        let hls = "https://nfg1wss.webex.com/nbr/hls.m3u8?trackingID=secret"
        let harness = Harness(transport: FakeWebexTransport { _ in
            WebexHTTPResponse(status: 200, location: nil, body: Data(#"{"downloadRecordingInfo":{"downloadInfo":{"hlsURL":"\#(hls)"}}}"#.utf8))
        })
        await harness.session.open(cookies: [ticket()])

        let stream = try await harness.session.prepareStream(for: recording, player: playerURL)

        #expect(stream.url.absoluteString == hls)
        #expect(stream.player == playerURL)
        let lines = harness.log.entries.map(\.1).joined(separator: "\n")
        for secret in ["secret", "fixture", "0123456789abcdef", "?"] {
            #expect(!lines.contains(secret), "\(secret) reached the log")
        }
    }

    @Test func scriptArgumentsCannotBecomeCode() {
        let script = PageScript("return code;", arguments: ["code": "\"; alert(1); \""])
        #expect(script.expression == "(() => {\nconst code = \"\\\"; alert(1); \\\"\";\nreturn code;\n})()")
        #expect(PageScript("1 + 1").expression == "1 + 1")
    }
}
