import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The decisions a Recman session takes about what its browser reports, kept apart from the
/// browser so the Mac's `RecmanWebSession` and the engine's `RecmanSession` share them.
public enum RecmanSessionRules {
    /// Whether probing the page could find the archive. Not while a load is under way, and not
    /// on a web view with no page yet, as right after the browser opens: `PolimiPage.classify`
    /// never calls a missing URL the archive, so the script could not change the answer, yet as
    /// the first script of a fresh web process it could miss its timeout under load and end
    /// the first listing or preview as `unavailable` before it even tried to enter (#174; seen on
    /// CI with the same fresh session). Any page with an address is still probed: a stalled one
    /// there is `unavailable` on purpose.
    public static func archiveProbeCanAnswer(url: URL?, isLoading: Bool) -> Bool {
        url != nil && !isLoading
    }

    /// What a finished load tells the entry's navigator, given how its page probe ended.
    ///
    /// A probe that answered, even with something unreadable, is a page with those facts (an
    /// unreadable one has none). A probe that timed out or was interrupted says nothing about the
    /// page, so nothing is fed: the entry then ends as it did before page scripts were bounded,
    /// at `RecmanEntryNavigator.deadline` for a background entry ("Polimi isn't responding") or
    /// with the window for an interactive one. Feeding empty facts instead would classify a
    /// stalled login page as "sign in again", or the archive as "looks different" (#112 review).
    public static func entryEvent(afterProbe probe: Result<PolimiPageFacts, Error>, load id: Int, url: URL?) -> RecmanEntryNavigator.Event? {
        switch probe {
        case .success(let facts): .loadFinished(id: id, url: url, facts: facts)
        case .failure(RecmanBrowserError.unrecognized): .loadFinished(id: id, url: url, facts: PolimiPageFacts())
        case .failure: nil
        }
    }

    public static func mainFrameServerErrorStatus(_ response: URLResponse, isMainFrame: Bool) -> Int? {
        guard isMainFrame, let response = response as? HTTPURLResponse,
              (500...599).contains(response.statusCode) else { return nil }
        return response.statusCode
    }

    /// The label a failed re-entry carries in the diagnostics: the error's case only, never more.
    public static func reentryResult(_ error: Error) -> String {
        switch error {
        case is CancellationError: "cancelled"
        case RecmanBrowserError.needsSignIn: "needs-user"
        case RecmanBrowserError.unavailable: "unavailable"
        case RecmanBrowserError.unrecognized: "unrecognized"
        default: "failed"
        }
    }

    /// An address as it may be traced: scheme and host only. Polimi's query strings carry login
    /// tickets.
    public static func redacted(_ url: URL?) -> String {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "(none)" }
        return "\(components.scheme ?? "?")://\(components.host ?? "?")"
    }
}
