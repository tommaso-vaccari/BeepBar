import BeepbarCore
import Foundation

// The run slice's states (#457). `AppFailure` and `EngineSyncState` are copies of the 4.0.x app's
// `AppFailure` and `AppSyncState` (`WeBeepAuthenticationController.swift`), with the same `tr` pairs;
// the Mac switch (#464) deletes the app's and keeps a typealias. Do not edit one without the other.

public enum AppFailure: Equatable, Sendable {
    case authenticationExpired
    case connectivity
    case serviceUnavailable
    case incompatibleResponse
    case credentialUnavailable
    case partialSync
    case local(BilingualText)

    public var title: String {
        switch self {
        case .authenticationExpired: tr("Accesso scaduto", "Sign-in expired")
        case .connectivity: tr("Connessione assente", "No connection")
        case .serviceUnavailable: tr("Piattaforma non disponibile", "Platform unavailable")
        case .incompatibleResponse: tr("Problema con la piattaforma", "Platform problem")
        case .credentialUnavailable: tr("Credenziale non disponibile", "Credential unavailable")
        case .partialSync: tr("Sincronizzazione incompleta", "Sync incomplete")
        case .local: tr("Richiede attenzione", "Needs attention")
        }
    }

    public var compactDetail: String {
        switch self {
        case .authenticationExpired: tr("Accedi di nuovo", "Sign in again")
        case .connectivity: tr("Nessuna connessione", "No connection")
        case .serviceUnavailable: tr("Piattaforma non raggiungibile", "Platform unreachable")
        case .incompatibleResponse: tr("Risposta inattesa, riprova più tardi", "Unexpected response, try again later")
        case .credentialUnavailable: tr("Credenziale non leggibile", "Credential unreadable")
        case .partialSync: tr("Alcuni materiali non aggiornati", "Some materials not updated")
        case .local: tr("Apri BeepBar per i dettagli", "Open BeepBar for details")
        }
    }

    public var detail: String { bilingualDetail.text }

    public var bilingualDetail: BilingualText {
        switch self {
        case .authenticationExpired: BilingualText("Accedi di nuovo per riprendere la sincronizzazione.", "Sign in again to resume syncing.")
        case .connectivity: BilingualText("Controlla la connessione. BeepBar riproverà automaticamente.", "Check your connection. BeepBar will retry automatically.")
        case .serviceUnavailable: BilingualText("La piattaforma non risponde. I materiali locali restano disponibili.", "The platform isn't responding. Your local materials remain available.")
        case .incompatibleResponse: BilingualText("La piattaforma ha restituito una risposta inattesa. Riprova più tardi.", "The platform returned an unexpected response. Try again later.")
        case .credentialUnavailable: BilingualText("BeepBar non riesce a salvare o leggere la credenziale locale. Riprova più tardi.", "BeepBar can't save or read the local credential. Try again later.")
        case .partialSync: BilingualText("Alcuni materiali non sono stati aggiornati. I file esistenti sono al sicuro.", "Some materials weren't updated. Your existing files are safe.")
        case .local(let message): message
        }
    }
}

/// The app's `AppSyncState` under the engine's name (the app keeps a typealias, #464).
public enum EngineSyncState: Equatable, Sendable {
    case starting
    case loginRequired
    case needsFolder
    case readyUnchecked
    case checking
    case syncing
    case cancelling
    case synced(SyncCompletionSummary)
    case conflicts(Int, SyncCompletionSummary?)
    case partial(SyncCompletionSummary)
    case failed(AppFailure)
    case recoveryBlocked

    public var title: String {
        switch self {
        case .starting: tr("Avvio", "Starting")
        case .loginRequired: tr("Accedi", "Sign in")
        case .needsFolder: tr("Apri Impostazioni", "Open Settings")
        case .readyUnchecked: tr("Pronto", "Ready")
        case .checking: tr("Controllo aggiornamenti", "Checking for updates")
        case .syncing: tr("Sincronizzazione in corso", "Syncing")
        case .cancelling: tr("Annullamento in corso", "Cancelling")
        case .synced: tr("Sincronizzato", "Synced")
        case .conflicts(let count, _): SyncCopy.conflictsTitle(count)
        case .partial: tr("Sincronizzazione incompleta", "Sync incomplete")
        case .failed(let failure): failure.title
        case .recoveryBlocked: tr("Intervento richiesto", "Action required")
        }
    }

    public var detail: String {
        switch self {
        case .starting: tr("Preparazione dello stato locale…", "Preparing local state…")
        case .loginRequired: tr("Collega il tuo account per iniziare.", "Connect your account to get started.")
        case .needsFolder: tr("Scegli la cartella dei materiali nelle Impostazioni.", "Choose the materials folder in Settings.")
        case .readyUnchecked: tr("Controlla gli aggiornamenti quando vuoi.", "Check for updates whenever you like.")
        case .checking: tr("Verifica delle modifiche remote in corso…", "Checking for remote changes…")
        case .syncing: tr("I file locali non vengono mai sovrascritti senza una scelta.", "Local files are never overwritten without your choice.")
        case .cancelling: tr("I file incompleti non verranno installati.", "Incomplete files won't be installed.")
        case .synced(let summary): summary.detail
        case .conflicts(_, let summary): summary?.conflictDetail ?? tr("Scegli quale versione mantenere in Novità, sotto Da risolvere.", "Choose which version to keep under To Resolve in What’s New.")
        case .partial(let summary): summary.partialDetail
        case .failed(let failure): failure.detail
        case .recoveryBlocked: tr("Il recupero locale non è stato completato. Riprova dal menu o scegli un'altra cartella.", "Local recovery wasn't completed. Retry from the menu or choose another folder.")
        }
    }

    /// The complete-run summary a state carries, if any (the app's `summary(of:)`).
    public var summary: SyncCompletionSummary? {
        switch self {
        case .synced(let summary), .partial(let summary): summary
        case .conflicts(_, let summary): summary
        default: nil
        }
    }

    var isRunning: Bool {
        switch self {
        case .checking, .syncing, .cancelling: true
        default: false
        }
    }

    /// What a run stopped midway puts back on screen (the app's `stateAfterPauseMidway`): the state
    /// from before the run, except an error, which a run that got as far as downloading disproves.
    static func afterRun(restoring before: EngineSyncState?) -> EngineSyncState {
        guard let before, before != .starting else { return .readyUnchecked }
        if case .failed = before { return .readyUnchecked }
        return before
    }
}

/// What starts a run: the user (`.startSync`) or the host's timer (`.hostTick`, #458).
public enum RunTrigger: String, Sendable, Equatable {
    case manual
    case automatic
}

/// How a run ended: the engine's `MaterialsRunEnd` (the app's). The recordings follow-up maps it to
/// its outcome. `.pausedMidRun` and `.deferredWhileBusy` happen to automatic runs only.
public enum RunOutcome: Sendable, Equatable {
    case completed(conflicts: Int, failures: Int)
    case pendingChoicesUnreadable
    case cancelled
    case serviceFailure(SyncServiceFailure)
    case localFailure
    case unconfigured
    case credentialUnavailable
    /// Data Saver stopped an automatic run midway (4.0.x `pausedMidRun`).
    case pausedMidRun(SchedulePause)
    /// An automatic run found the folder busy (4.0.x `deferredWhileBusy`).
    case deferredWhileBusy
}

/// One run that recorded its end: the payload of `RUN_ENDED`. A run superseded by a sign-out, a site
/// or a folder change records nothing, so it has none (4.0.x `recordRunEnd`).
public struct RunEnd: Sendable, Equatable {
    public let operationID: UUID
    public let trigger: RunTrigger
    public let outcome: RunOutcome
    /// The generation of the snapshot that carries this record (and the `.runEnded` event).
    public internal(set) var generation: UInt64
    /// This run's own result (#412), never the aggregate the status shows; nil unless it completed.
    public let summary: SyncCompletionSummary?
    /// Conflicts plus remote changes waiting for a choice when it completed; nil unless it completed.
    public let pendingChoiceCount: Int?
    /// When it ended, and for which account and folder: what the agent CLI answers and filters by.
    var finishedAt: Date?
    var accountEpoch: UInt64 = 0
    var rootID: UUID?
}

/// The `SYNC_STATUS` read model.
///
/// The idle `phase` (login required, needs folder, recovery blocked, ready) is derived at each
/// publish and has no `.syncStatus` event of its own: a change of it always comes with an
/// `.account`, `.courses` or `.settings` event, and a host re-reads the snapshot on any event.
///
/// Limits: only the current root's saved results are cleared when an account is retired (the
/// settings store cannot enumerate keys), and a `.course(id)` run whose course is not selected once
/// Moodle confirms the list ends as `.unconfigured`.
public struct SyncStatusSnapshot: Sendable, Equatable {
    /// What the status shows. While nothing runs it follows the account, the folder and the recovery
    /// state at every publish, without an event of its own (those changes carry `.account`,
    /// `.courses` or `.settings`).
    public internal(set) var phase: EngineSyncState = .starting
    /// The running run's progress as the throttle let it through; nil when nothing runs.
    public internal(set) var progress: SyncProgress?
    /// The confirmed targets of the current transfer (#1064), empty while checking the list.
    /// File and byte counters are shared across targets, so they cannot give a course percentage.
    public internal(set) var transferringCourseIDs: Set<Int64> = []
    /// When the folder's last complete sync ended, kept while the status shows a later incomplete or failed
    /// one (#896).
    public internal(set) var lastCompleteSyncAt: Date?
    /// When the incomplete sync saved after it ended; nil once a sync is complete.
    public internal(set) var lastIncompleteSyncAt: Date?
    /// What every surface of both apps says BeepBar last synced: the last complete sync; with none ever, the
    /// incomplete one. Kept through a failure, which has no summary of its own.
    public var lastSyncAt: Date? { lastCompleteSyncAt ?? lastIncompleteSyncAt }
    /// When the next automatic run is expected, as an estimate with 4.0.x `panelNextAttempt` semantics:
    /// a whole interval after the schedule was built or an automatic run ended, nil while one runs,
    /// after a deferral (the retry is the host's to time, #347) and when no schedule is wanted. The
    /// host owns the timer and calls `.hostTick` when it fires.
    public internal(set) var nextAutomaticRun: Date?
    /// The automatic schedule's state (#458).
    public internal(set) var schedule = ScheduleSnapshot()
    /// The running run, if any.
    public internal(set) var activeOperationID: UUID?
    /// Excluded files Moodle updated, reported by the last accepted run and not yet acknowledged
    /// (`.acknowledgeExcludedUpdates`, #410).
    public internal(set) var excludedUpdates: [ExcludedUpdate] = []
    /// The same report, acknowledged or not: the course page shows it until the next run of the course ends,
    /// also when a notification was acknowledged before the page opened (#978).
    public internal(set) var reportedExcludedUpdates: [ExcludedUpdate] = []
    /// The last runs that recorded an end, oldest first, at most `Self.recentRunLimit` (4.0.x keeps 32).
    public internal(set) var recentRuns: [RunEnd] = []

    public static let recentRunLimit = 32

    public var summary: SyncCompletionSummary? { phase.summary }
    public var failure: AppFailure? { if case .failed(let failure) = phase { failure } else { nil } }
    public var isActive: Bool { activeOperationID != nil }
}

/// Which courses `.startSync` runs.
public enum SyncRunScope: Sendable, Equatable {
    case all
    case course(Int64)
}
