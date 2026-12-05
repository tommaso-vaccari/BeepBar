import BeepbarCore
import SwiftUI

// What fills a course's Lessons pane when the archive has no rows to list, or stands in for them
// above the lessons added by link. Moved out of `CourseRecordings` unchanged (issue #339) so the
// Watchlist-era course table and the new Lessons pane say the same things.

/// The archive's state filling the pane: what a course without linked lessons shows.
struct CourseArchiveState: View {
    let part: RecordingsPresentation.ArchivePart
    let name: String
    let query: String
    @ObservedObject var recordings: RecordingsController

    @ViewBuilder var body: some View {
        let part = self.part
        switch part {
        case .rows:
            EmptyView()
        case .noKey:
            ContentUnavailableView {
                Label(name, systemImage: "questionmark.folder")
            } description: {
                Text(tr("Il nome del corso su WeBeep non riporta codice e anno accademico, quindi BeepBar non sa quali registrazioni cercare.",
                        "The course's name on WeBeep doesn't carry its code and academic year, so BeepBar can't tell which recordings to look for."))
            }
        case .emptyArchive:
            ContentUnavailableView {
                Label(tr("Ancora nessuna registrazione", "No recordings yet"), systemImage: "video.slash")
            } description: {
                Text(tr("Quando ne viene pubblicata una, la trovi qui.", "When one is published, you'll find it here."))
            }
        case .noSearchResults:
            RecordingsNoMatches(query: query)
        case .loading:
            ContentUnavailableView {
                ProgressView().controlSize(.large)
                    .accessibilityLabel(tr("Caricamento", "Loading"))
            } description: {
                Text(tr("Cerco le registrazioni nell'archivio del Politecnico…", "Looking for recordings in Polimi's archive…"))
            }
        case .signIn, .signingIn:
            ContentUnavailableView {
                Label(tr("Accedi con Polimi per vedere le lezioni", "Sign in with Polimi to see the lessons"), systemImage: "person.badge.key")
            } description: {
                Text(tr("BeepBar non ha ancora un elenco di questo corso.", "BeepBar doesn't have this course's list yet."))
            } actions: {
                if recordings.access == .signingIn {
                    ProgressView().controlSize(.small)
                } else {
                    Button(tr("Accedi con Polimi", "Sign in with Polimi")) { recordings.signIn() }
                        .buttonStyle(.borderedProminent)
                }
            }
        case .unavailable:
            ContentUnavailableView {
                Label(tr("Elenco non disponibile", "List unavailable"), systemImage: "wifi.exclamationmark")
            } description: {
                Text(tr("Riprova con il pulsante di aggiornamento.", "Try again with the refresh button."))
            }
        }
    }
}

/// The archive's state as a slim banner above the linked lessons, which keep the pane. The
/// sign-in stays reachable here as in the full-size state.
struct CourseArchiveBanner: View {
    let part: RecordingsPresentation.ArchivePart
    @ObservedObject var recordings: RecordingsController

    @ViewBuilder var body: some View {
        switch part {
        case .rows:
            EmptyView()
        case .emptyArchive:
            RecordingsBanner(text: tr("Nessuna registrazione in archivio", "No archived recordings"), systemImage: "video.slash", tint: .secondary)
        case .noSearchResults:
            RecordingsBanner(text: tr("Nessun risultato in archivio", "No archive results"), systemImage: "magnifyingglass", tint: .secondary)
        case .noKey:
            RecordingsBanner(text: tr("Il nome del corso su WeBeep non riporta codice e anno accademico: BeepBar non può cercare registrazioni in archivio.",
                                      "The course's name on WeBeep doesn't carry its code and academic year, so BeepBar can't look for archived recordings."),
                             systemImage: "questionmark.folder", tint: .secondary)
        case .loading:
            RecordingsBanner(text: tr("Cerco le registrazioni nell'archivio del Politecnico…", "Looking for recordings in Polimi's archive…"),
                             systemImage: "film", tint: .secondary) { ProgressView().controlSize(.small) }
        case .signIn, .signingIn:
            RecordingsBanner(text: tr("Accedi con Polimi per vedere le lezioni in archivio.", "Sign in with Polimi to see the archived lessons."),
                             systemImage: "person.badge.key", tint: .secondary) {
                if recordings.access == .signingIn {
                    ProgressView().controlSize(.small)
                } else {
                    Button(tr("Accedi con Polimi", "Sign in with Polimi")) { recordings.signIn() }
                }
            }
        case .unavailable:
            RecordingsBanner(text: tr("Elenco dell'archivio non disponibile. Riprova con il pulsante di aggiornamento.",
                                      "The archive's list is unavailable. Try again with the refresh button."),
                             systemImage: "wifi.exclamationmark", tint: .secondary)
        }
    }
}
