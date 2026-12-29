import Foundation

/// Why an archive operation stopped, in terms the Recordings page can act on.
public enum RecmanBrowserError: Error, Equatable {
    /// The Polimi session is gone: the user has to sign in again.
    case needsSignIn
    /// Offline, a page failed to load, or Polimi didn't answer in time.
    case unavailable
    /// Polimi or the archive didn't look as BeepBar expects: a changed page or an unknown way in.
    case unrecognized
    /// The archive's pages didn't add up to the whole list.
    case incomplete
    /// The archive doesn't list that academic year (yet).
    case yearUnavailable
    /// The recording's player couldn't be found, or Webex answered in a way native playback
    /// doesn't recognize: open the player in the browser instead.
    case playbackUnavailable
    /// Native playback (#148): signed out of Webex, and there is no confirmed Polimi email to
    /// sign in with. The Recordings page asks the user to confirm it, then tries again.
    case needsEmail
}

/// A stream lookup that failed after the archive had already given the recording's player link
/// (PR #152 review). It carries the link, so the browser fallback opens it directly instead of
/// walking the archive a second time (up to another page-load timeout). `underlying` is what
/// actually failed; the controller decides on it as if it had been thrown alone.
public struct RecmanStreamFailure: Error {
    public let player: URL
    public let underlying: Error

    public init(player: URL, underlying: Error) {
        self.player = player
        self.underlying = underlying
    }
}
