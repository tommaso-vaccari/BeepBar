import Foundation

/// Why the Recordings page can't show something, in words for the user.
public enum RecordingsProblem: String, Sendable, Equatable {
    case unavailable, unrecognized, incomplete, yearUnavailable, playbackUnavailable, historyUnavailable

    public init(_ error: any Error) {
        switch error as? RecmanBrowserError {
        case .unavailable: self = .unavailable
        case .incomplete: self = .incomplete
        case .yearUnavailable: self = .yearUnavailable
        // `needsEmail` comes only from `stream(for:email:)` (native playback, #148): the product
        // decision is the same sentence as for any recording that can't be opened, with no
        // Webex email page shown to the user. It reaches the page only when Webex needs a
        // sign-in and no Polimi email was confirmed in Settings.
        case .playbackUnavailable, .needsEmail: self = .playbackUnavailable
        case .unrecognized, .needsSignIn, nil: self = .unrecognized
        }
    }

    public var message: BilingualText {
        switch self {
        case .unavailable: BilingualText("Il Politecnico non risponde. Controlla la connessione e riprova.", "Polimi isn't responding. Check your connection and try again.")
        case .unrecognized: BilingualText("L'archivio delle registrazioni è diverso dal solito e BeepBar non riesce a leggerlo.", "The recordings archive looks different from usual and BeepBar can't read it.")
        case .incomplete: BilingualText("L'elenco è arrivato incompleto. Riprova tra poco.", "The list came back incomplete. Try again shortly.")
        case .yearUnavailable: BilingualText("L'archivio non ha ancora le registrazioni di quest'anno accademico.", "The archive doesn't have this academic year's recordings yet.")
        case .historyUnavailable: BilingualText("Non è stato possibile salvare lo stato delle registrazioni. Riprova.", "Couldn’t save recording history. Try again.")
        case .playbackUnavailable: BilingualText("Non è stato possibile aprire questa registrazione.", "Couldn't open this recording.")
        }
    }
}
