#if canImport(BeepbarCore)
// The Mac's probe scripts compile this file into one module with Core's sources.
import BeepbarCore
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The seam between the recordings engine and a browser (#488): a WKWebView on the Mac, a
// WebView2 on Windows (#489). The host only carries out commands and reports events; which page
// is loaded, which script runs and what an answer means are decided by `RecmanSession`.
//
// There is deliberately no page-to-host message channel: the only thing that comes out of a page
// is the answer to a script the engine asked for, so a page cannot speak unprompted.

/// A script for the page, and the values it takes.
public struct PageScript: Sendable, Equatable {
    /// Without `arguments`, an expression. With them, the body of a function that reads them as
    /// local constants and `return`s its answer.
    public let source: String
    public let arguments: [String: String]

    public init(_ source: String, arguments: [String: String] = [:]) {
        self.source = source
        self.arguments = arguments
    }

    /// The script as one expression, for a host that cannot pass arguments beside the source
    /// (WebView2's `ExecuteScriptAsync`). The values go in as JSON string literals, so nothing in
    /// them can end the literal and run as code. Argument names are the engine's own.
    public var expression: String {
        guard !arguments.isEmpty else { return source }
        let constants = arguments.sorted { $0.key < $1.key }
            .map { "const \($0.key) = \(Self.literal($0.value));" }
            .joined(separator: "\n")
        return "(() => {\n\(constants)\n\(source)\n})()"
    }

    private static func literal(_ value: String) -> String {
        // Encoding a string cannot fail; the empty literal only keeps this total.
        (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }
}

/// A navigation the page is about to make.
public struct PageNavigation: Sendable, Equatable {
    public let url: URL
    public let isMainFrame: Bool

    public init(url: URL, isMainFrame: Bool) {
        self.url = url
        self.isMainFrame = isMainFrame
    }
}

public enum PageNavigationDecision: Sendable, Equatable { case allow, cancel }

/// What happened in the page. `navigation` numbers a main-frame load: the host gives each one its
/// own number and repeats it in every event about that load.
public enum PageEvent: Sendable, Equatable {
    case loadStarted(navigation: UInt64)
    case loadRedirected(navigation: UInt64)
    case loadFinished(navigation: UInt64)
    /// A network failure only. A load cancelled because a newer one took over, or because the
    /// engine refused it, is not reported.
    case loadFailed(navigation: UInt64)
    /// The web content process ended; the page is blank.
    case processEnded
    case cookiesChanged
    /// The user closed the window `showToUser` put up.
    case windowClosed
}

/// The engine's side of the seam.
@PageActor public protocol ScriptedPageDelegate: AnyObject {
    /// Asked before every navigation, and answered at once: both browsers need the decision before
    /// their callback returns. A link meant for a new window is asked about here too.
    func page(_ page: any ScriptedPage, decide navigation: PageNavigation) -> PageNavigationDecision
    /// Asked when a main-frame response is a 5xx, before the error page is shown.
    func page(_ page: any ScriptedPage, decideServerError status: Int) -> PageNavigationDecision
    /// A link wants a new window. True: the host loads that request in this page instead.
    func page(_ page: any ScriptedPage, shouldLoadNewWindow url: URL, hasTargetFrame: Bool) -> Bool
    func page(_ page: any ScriptedPage, didReport event: PageEvent)
}

/// One hidden browser page with its own non-persistent cookie store.
///
/// Created when the recordings need it and `close()`d when they no longer do: nothing of it may
/// stay alive afterwards. Scripts run apart from the page's own scripts where the browser can
/// (WKWebView's content world); where it cannot, the engine still treats every answer as
/// untrusted input.
@PageActor public protocol ScriptedPage: AnyObject {
    var delegate: (any ScriptedPageDelegate)? { get set }
    var url: URL? { get }
    var isLoading: Bool { get }

    func load(_ url: URL)
    func stopLoading()
    /// Starts `script`. `completion` is called at most once, with the string the script answered,
    /// or nil if it threw or answered something else. The browser may never call back: the engine
    /// bounds the wait, so the host adds no timeout of its own. `completion` must not keep the
    /// page alive.
    func run(_ script: PageScript, completion: @escaping @PageActor (String?) -> Void)

    func cookies() async -> [HTTPCookie]
    /// Returns once the store holds them all.
    func setCookies(_ cookies: [HTTPCookie]) async
    func deleteCookie(_ cookie: HTTPCookie) async

    /// Puts the page in a window in front of the user, for a sign-in.
    func showToUser()
    func hide()
    /// Discards the page, its window and its cookies.
    func close()
}
