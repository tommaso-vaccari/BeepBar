import BeepbarEngine
import Foundation
import BeepbarCore

/// The eleven sync states of the new UI (issue #337; the prototype's «stato della
/// sincronizzazione» table). One state is shown at a time, in the toolbar, the sidebar footer and,
/// from wave 4, the menu bar panel; all three read `ShellSyncState.resolve` and
/// `ShellSyncPresentation`, so they can never disagree. The menu bar's own text still goes
/// through `MenuBarSnapshot` (hard rule), which wave 4 builds from this same state.
enum ShellSyncState: String, CaseIterable, Equatable, Sendable {
    /// Up to date, with something to watch or new files.
    case ok
    /// A sync is running (or winding down after «Ferma»).
    case syncing
    /// Files wait for the student's choice («Da risolvere»).
    case pending
    /// The Polimi sign-in of Recordings expired; materials still sync.
    case polimi
    /// The WeBeep (Moodle) sign-in expired: materials stopped.
    case webeep
    /// No connection: the last sync failed for the network.
    case offline
    /// Data Saver paused the sync (expensive or constrained network).
    case saver
    /// The last sync finished with some courses or files not updated.
    case incomplete
    /// The courses folder is missing: sync cannot run.
    case nofolder
    /// Up to date, but Recordings is off: no lessons to count (the panel shows files instead).
    case norec
    /// Up to date with nothing new and nothing left to watch.
    case caughtup

    /// The plain facts the state is decided from, read from the controllers by the caller.
    struct Inputs: Equatable {
        var syncState: AppSyncState
        /// A sync is running (`WeBeepAuthenticationController.isSyncActive`).
        var isSyncActive = false
        /// The Data Saver pause the user sees (`visibleDataSaverPause != nil`).
        var dataSaverPaused = false
        /// Conflicts plus remote changes waiting for a choice.
        var pendingChoices = 0
        var recordingsEnabled = false
        /// Recordings is on and its Polimi session needs a new sign-in.
        var polimiSignInNeeded = false
        /// Lessons left to watch across synced courses; `nil` when not known yet.
        var lessonsToWatch: Int?
    }

    /// The state to show, by precedence:
    /// 1. `syncing`: work in progress always shows (a pause or an old error never hides it);
    /// 2. `nofolder` and `webeep`: nothing can sync until the student acts;
    /// 3. `pending`: files wait for a choice;
    /// 4. `polimi`: lessons cannot refresh, materials still can;
    /// 5. `offline`, then `saver`: the sync waits by itself;
    /// 6. `incomplete`: the last run left something behind;
    /// 7. otherwise up to date: `norec` without Recordings, `caughtup` when the last sync brought
    ///    nothing and nothing is left to watch, else `ok`.
    /// A sync blocked on recovery (`recoveryBlocked`) and local failures show as `incomplete`, the
    /// nearest state of the mockup (it has none for them); their detail stays on the pages.
    nonisolated static func resolve(_ inputs: Inputs) -> ShellSyncState {
        switch inputs.syncState {
        case .syncing, .checking, .cancelling: return .syncing
        default: break
        }
        if inputs.isSyncActive { return .syncing }
        switch inputs.syncState {
        case .needsFolder: return .nofolder
        case .loginRequired, .failed(.authenticationExpired), .failed(.credentialUnavailable): return .webeep
        default: break
        }
        if inputs.pendingChoices > 0 { return .pending }
        if case .conflicts = inputs.syncState { return .pending }
        if inputs.recordingsEnabled && inputs.polimiSignInNeeded { return .polimi }
        if case .failed(.connectivity) = inputs.syncState { return .offline }
        if inputs.dataSaverPaused { return .saver }
        switch inputs.syncState {
        case .partial, .failed, .recoveryBlocked: return .incomplete
        default: break
        }
        guard inputs.recordingsEnabled else { return .norec }
        let summary: SyncCompletionSummary? = if case .synced(let value) = inputs.syncState { value } else { nil }
        if let summary, summary.added == 0, summary.updated == 0, inputs.lessonsToWatch == 0 { return .caughtup }
        return .ok
    }
}

/// What the toolbar, the sidebar footer and (wave 4) the panel show for a state, with the
/// prototype's copy. Values the app does not know yet are optional and their part of the line is
/// left out (the next attempt's time is derived in wave 4, `parity.md` #15).
struct ShellSyncPresentation: Equatable {
    /// The dot's colour: green, blue while syncing, amber when the student is needed, grey when
    /// the sync waits by itself. Always beside a word (`line`), never alone.
    enum Tone: Equatable { case ok, syncing, warning, muted }

    /// What a banner's button does.
    enum Action: Equatable { case resolve, signInPolimi, signInWeBeep, chooseFolder }

    struct Banner: Equatable {
        var title: String
        var subtitle: String
        var button: String
        var action: Action
    }

    /// The values a line may carry, already formatted.
    struct Details: Equatable {
        /// When the last sync finished («10:42»).
        var lastSync: String?
        /// Files added by the last sync.
        var newFiles = 0
        var pendingChoices = 0
        /// The running sync's progress («7 di 11 file · NAML»).
        var progress: String?
        /// When the next attempt runs («11:42»).
        var retryAt: String?
        /// The course the site did not answer for.
        var failedCourse: String?
        /// The missing folder, as the student knows it («~/Documents/Polimi»).
        var folder: String?
        /// The site's `platformName`. The literal "WeBeep" pairs stay whole: Windows uses their keys (#823).
        var platform = "WeBeep"
    }

    var tone: Tone
    /// The short line of the toolbar capsule and the sidebar footer (`syncLine`).
    var line: String
    /// The panel's title and subtitle (wave 4).
    var title: String
    var subtitle: String
    var banner: Banner?
    /// Whether the toolbar offers «Ferma» (⌘.) instead of «Sincronizza ora» (⌘R).
    var showsStop: Bool

    nonisolated static func make(_ state: ShellSyncState, _ details: Details) -> ShellSyncPresentation {
        let updated = details.lastSync.map { tr("Aggiornato alle \($0)", "Updated at \($0)") } ?? tr("Non ancora sincronizzato", "Not synced yet")
        let at = details.lastSync.map { tr("alle \($0)", "at \($0)") }
        let retry = details.retryAt.map { tr(" · riprovo alle \($0)", " · retrying at \($0)") } ?? ""
        let upToDate = tr("Tutto aggiornato", "Up to date")
        let newFiles = details.newFiles > 0 ? tr(italianCount(details.newFiles, "file nuovo", "file nuovi"), englishCount(details.newFiles, "new file", "new files")) : nil
        let signIn = tr("Accedi", "Sign in")
        func joined(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: " · ") }

        switch state {
        case .syncing:
            return .init(tone: .syncing, line: tr("Sincronizzazione…", "Syncing…"), title: tr("Sincronizzazione in corso…", "Syncing…"),
                         subtitle: details.progress ?? "", banner: nil, showsStop: true)
        case .pending:
            let count = max(details.pendingChoices, 1)
            return .init(tone: .warning, line: updated, title: upToDate, subtitle: joined(at, newFiles),
                         banner: Banner(title: tr("\(count) file da risolvere", englishCount(count, "file to resolve", "files to resolve")),
                                        subtitle: tr("scegli cosa tenere", "choose what to keep"), button: tr("Risolvi", "Resolve"), action: .resolve),
                         showsStop: false)
        case .polimi:
            return .init(tone: .ok, line: updated, title: upToDate, subtitle: joined(at, newFiles),
                         banner: Banner(title: tr("Accesso Polimi scaduto", "Polimi sign-in expired"), subtitle: tr("le lezioni restano qui", "your lessons stay here"),
                                        button: signIn, action: .signInPolimi),
                         showsStop: false)
        case .webeep:
            let stale = details.lastSync.map { tr("materiali fermi a \($0)", "materials as of \($0)") } ?? ""
            let expired = details.platform == "WeBeep" ? tr("Accesso a WeBeep scaduto", "WeBeep sign-in expired")
                : tr("Accesso a \(details.platform) scaduto", "\(details.platform) sign-in expired")
            return .init(tone: .warning, line: expired, title: expired,
                         subtitle: stale,
                         banner: Banner(title: tr("Accedi di nuovo", "Sign in again"), subtitle: tr("i materiali sono fermi", "materials are on hold"), button: signIn, action: .signInWeBeep),
                         showsStop: false)
        case .offline:
            return .init(tone: .muted, line: tr("Offline · riprovo", "Offline · retrying"), title: tr("Nessuna connessione", "No connection"),
                         subtitle: tr("riprovo appena torna la rete", "retrying when the network is back"), banner: nil, showsStop: false)
        case .saver:
            return .init(tone: .muted, line: tr("In pausa · Risparmio dati", "Paused · Data Saver"), title: tr("In pausa · Risparmio dati", "Paused · Data Saver"),
                         subtitle: tr("aspetto il Wi-Fi", "waiting for Wi-Fi"), banner: nil, showsStop: false)
        case .incomplete:
            let reason = details.failedCourse.map { course in
                details.platform == "WeBeep" ? tr("WeBeep non risponde per \(course)", "WeBeep isn't answering for \(course)")
                    : tr("\(details.platform) non risponde per \(course)", "\(details.platform) isn't answering for \(course)")
            }
            return .init(tone: .warning, line: tr("Incompleta", "Incomplete") + retry, title: tr("Sincronizzazione incompleta", "Sync incomplete"),
                         subtitle: (reason ?? tr("alcuni file non sono aggiornati", "some files aren't up to date")) + retry, banner: nil, showsStop: false)
        case .nofolder:
            let folder = details.folder ?? tr("la cartella dei corsi", "the courses folder")
            return .init(tone: .warning, line: tr("Manca la cartella", "Folder missing"), title: tr("Sincronizzazione ferma", "Sync stopped"),
                         subtitle: tr("manca la cartella", "the folder is missing"),
                         banner: Banner(title: tr("Non trovo \(folder)", "Can't find \(folder)"), subtitle: tr("spostata nel Finder?", "moved in Finder?"),
                                        button: tr("Scegli…", "Choose…"), action: .chooseFolder),
                         showsStop: false)
        case .caughtup:
            return .init(tone: .ok, line: updated, title: upToDate, subtitle: joined(at, tr("nessuna novità", "nothing new")), banner: nil, showsStop: false)
        case .ok, .norec:
            return .init(tone: .ok, line: updated, title: upToDate, subtitle: joined(at, newFiles), banner: nil, showsStop: false)
        }
    }
}
