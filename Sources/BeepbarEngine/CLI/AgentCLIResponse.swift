import BeepbarCore
import Foundation

/// What a host writes out: the JSON document on standard output and the process exit code.
public struct AgentCLIResponse: Sendable, Equatable {
    /// Changes to the output are additive only.
    public static let schemaVersion = 1

    /// 0 done or accepted, 1 blocked, 2 arguments, 3 finished with some failures,
    /// 4 cancelled, denied or expired.
    public let exitCode: Int32
    public let json: Data

    /// Same envelope as the terminal API of the Mac app: `schemaVersion` beside the payload's keys.
    static func success(_ payload: [String: Any], exitCode: Int32 = 0) -> AgentCLIResponse {
        var envelope = payload
        envelope["schemaVersion"] = schemaVersion
        return AgentCLIResponse(exitCode: exitCode, json: encode(envelope))
    }

    static func failure(_ error: AgentCLIError, language: AppLanguage) -> AgentCLIResponse {
        var body: [String: Any] = ["code": error.code, "message": error.message.text(for: language)]
        switch error {
        case .rateLimited(let seconds): body["retryAfter"] = seconds
        // What keep-both left next to the user's file although the conflict stays open.
        case .localChanged(let copies), .copyChanged(let copies): body["copies"] = copies
        default: break
        }
        return AgentCLIResponse(exitCode: error.exitCode, json: encode(["schemaVersion": schemaVersion, "error": body]))
    }

    static func failure(_ error: CLIArgumentError, language: AppLanguage) -> AgentCLIResponse {
        var envelope: [String: Any] = ["schemaVersion": schemaVersion, "error": error.errorBody(language: language)]
        if error.reason == .unknownCommand { envelope["commands"] = AgentCLI.commandSyntax }
        return AgentCLIResponse(exitCode: AgentCLIError.invalidArguments.exitCode, json: encode(envelope))
    }

    /// Sorted keys, so a document can be compared as text. Every string goes through the encoder:
    /// names written by others on the site cannot change the structure of the output.
    private static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data(#"{"error":{"code":"encoding_failed"},"schemaVersion":1}"#.utf8)
    }
}

/// Every `error.code` the CLI answers. Codes are part of the schema: never renamed.
public enum AgentCLIError: Error, Sendable, Equatable {
    case invalidArguments
    case tooManyArguments
    case agentAccessDisabled
    case signInExpired
    case credentialUnavailable
    case notFound
    case notEnrolled
    /// The course is not selected for sync.
    case notSelected
    case enrolmentUnavailable
    /// The site's page could not be shown to the user.
    case pageNotOpened
    case rateLimited(retryAfter: Int)
    case offline
    case serviceUnavailable
    case incompatibleResponse
    /// The account or the site changed while the command ran; nothing of the old one is answered.
    case stateChanged
    case cancelled
    /// One download operation runs at a time.
    case busy
    /// The operation asks for more files or bytes than allowed, or the day's bytes are used up.
    case limitExceeded
    /// The download folder is inside or around the sync folder, or that cannot be ruled out.
    case destinationRefused(ExportDestinationError)
    case folderUnavailable
    /// BeepBar has not confirmed the course list or the sync folder, so nothing can change yet.
    case notReady
    case saveFailed
    /// The user's file is missing or changed while keep-both ran; the conflict stays open.
    case localChanged(copies: [String])
    /// A copy changed before the choice was saved; the conflict stays open.
    case copyChanged(copies: [String])
    /// A download of the file is unfinished; recovery has to settle it first.
    case downloadUnfinished
    /// Keep-both could not read or write what it needed; the conflict stays open.
    case conflictFailed
    /// The host has no player to open a lecture in.
    case playerUnavailable
    /// The id names more than one lecture: the full `year:course:id` says which.
    case ambiguousID
    /// The recordings are switched off, or the university has none.
    case recordingsOff
    /// The user has to sign in with Polimi in BeepBar first.
    case recordingsSignInRequired

    public var code: String {
        switch self {
        case .invalidArguments: "invalid_arguments"
        case .tooManyArguments: "limit_exceeded"
        case .agentAccessDisabled: "agent_access_disabled"
        case .signInExpired: "sign_in_expired"
        case .credentialUnavailable: "credential_unavailable"
        case .notFound: "not_found"
        case .notEnrolled: "not_enrolled"
        case .notSelected: "not_selected"
        case .enrolmentUnavailable: "enrolment_unavailable"
        case .pageNotOpened: "page_not_opened"
        case .rateLimited: "rate_limited"
        case .offline: "offline"
        case .serviceUnavailable: "service_unavailable"
        case .incompatibleResponse: "incompatible_response"
        case .stateChanged: "state_changed"
        case .cancelled: "cancelled"
        case .busy: "busy"
        case .limitExceeded: "limit_exceeded"
        case .destinationRefused: "destination_refused"
        case .folderUnavailable: "folder_unavailable"
        case .notReady: "not_ready"
        case .saveFailed: "save_failed"
        case .localChanged: "local_changed"
        case .copyChanged: "copy_changed"
        case .downloadUnfinished: "download_unfinished"
        case .conflictFailed: "conflict_failed"
        case .playerUnavailable: "player_unavailable"
        case .ambiguousID: "ambiguous_id"
        case .recordingsOff: "recordings_off"
        case .recordingsSignInRequired: "recordings_sign_in_required"
        }
    }

    public var exitCode: Int32 {
        switch self {
        case .invalidArguments, .tooManyArguments: 2
        case .stateChanged, .cancelled: 4
        default: 1
        }
    }

    var message: BilingualText {
        switch self {
        case .invalidArguments: BilingualText("Comando o argomenti non validi.", "Invalid command or arguments.")
        case .tooManyArguments: BilingualText("Troppi argomenti.", "Too many arguments.")
        case .agentAccessDisabled: BilingualText(
            "L’accesso degli agenti è disattivato nelle impostazioni di BeepBar.", "Agent access is turned off in BeepBar's settings.")
        case .signInExpired: BilingualText("Accedi di nuovo da BeepBar.", "Sign in again from BeepBar.")
        case .credentialUnavailable: BilingualText("Impossibile leggere le credenziali salvate.", "Couldn't read the saved credential.")
        case .notFound: BilingualText("Non trovato.", "Not found.")
        case .notEnrolled: BilingualText("Non sei iscritto a questo corso.", "You aren't enrolled in this course.")
        case .notSelected: BilingualText("Questo corso non è selezionato per la sincronizzazione.", "This course isn't selected for sync.")
        case .enrolmentUnavailable: BilingualText(
            "Qui non è possibile iscriversi a questo corso: manca la conferma in BeepBar o l’iscrizione autonoma non è disponibile.",
            "Enrolling in this course isn't possible here: BeepBar can't ask for confirmation, or self-enrolment isn't available.")
        case .pageNotOpened: BilingualText("Impossibile aprire la pagina del sito.", "The site's page couldn't be opened.")
        // Said to agents too: starting over with `--refresh` could keep a long listing from ever finishing.
        case .rateLimited: BilingualText(
            "Troppe richieste. Attendi e ripeti lo stesso comando senza --refresh: quanto già letto resta in memoria per qualche minuto.",
            "Too many requests. Wait and run the same command without --refresh: what was already read is kept for a few minutes.")
        case .offline: BilingualText("Connessione assente o non riuscita.", "No connection, or it failed.")
        case .serviceUnavailable: BilingualText("Il sito non offre o non sta fornendo questo servizio.", "The site doesn't offer or isn't serving this.")
        case .incompatibleResponse: BilingualText("Risposta del sito non riconosciuta.", "Unrecognised answer from the site.")
        case .stateChanged: BilingualText("L’account è cambiato durante il comando.", "The account changed while the command ran.")
        case .cancelled: BilingualText("Comando annullato.", "Command cancelled.")
        case .busy: BilingualText(
            "È in corso un’altra operazione (download, iscrizione o sincronizzazione). Riprova quando è finita.",
            "Another operation is running (download, enrolment or sync). Try again when it has finished.")
        case .notReady: BilingualText(
            "BeepBar non ha ancora confermato i corsi o la cartella. Apri BeepBar e riprova.",
            "BeepBar hasn't confirmed the courses or the folder yet. Open BeepBar and try again.")
        case .saveFailed: CourseMessages.saveSelectionFailed
        case .localChanged: BilingualText(
            "Il file è cambiato o manca: conflitto lasciato aperto. Riprova.", "The file changed or is missing: the conflict was left open. Try again.")
        case .copyChanged: BilingualText(
            "La copia è cambiata prima del salvataggio: conflitto lasciato aperto. Riprova.",
            "The copy changed before it was saved: the conflict was left open. Try again.")
        case .downloadUnfinished: BilingualText(
            "Un download di questo file non è concluso. Aggiorna da BeepBar e riprova.",
            "A download of this file is unfinished. Sync in BeepBar and try again.")
        case .conflictFailed: SyncCopy.conflictFailed
        case .playerUnavailable: BilingualText("Qui non è possibile aprire il lettore di BeepBar.", "BeepBar's player can't be opened from here.")
        case .ambiguousID: BilingualText(
            "L’id indica più di una lezione: usa la forma completa anno:corso:id.", "The id names more than one lecture: use the full year:course:id.")
        case .recordingsOff: BilingualText("Le registrazioni non sono attive in BeepBar.", "Recordings aren't turned on in BeepBar.")
        case .recordingsSignInRequired: BilingualText(
            "Accedi con Polimi nella pagina Registrazioni di BeepBar.", "Sign in with Polimi on BeepBar's Recordings page.")
        case .limitExceeded: BilingualText(
            "Troppi file o troppi dati: al massimo 200 file o 1 GiB per operazione e 5 GiB al giorno.",
            "Too many files or too much data: at most 200 files or 1 GiB per operation and 5 GiB per day.")
        case .destinationRefused(.insideSyncRoot): BilingualText(
            "La cartella dei download è dentro la cartella sincronizzata.", "The download folder is inside the synced folder.")
        case .destinationRefused(.containsSyncRoot): BilingualText(
            "La cartella dei download contiene la cartella sincronizzata.", "The download folder contains the synced folder.")
        case .destinationRefused(.unverifiable): BilingualText(
            "Impossibile verificare la cartella dei download: controlla che la cartella sincronizzata sia raggiungibile. Su Windows i percorsi di rete non sono supportati.",
            "The download folder can't be verified: check that the synced folder is reachable. Windows network paths aren't supported.")
        case .folderUnavailable: BilingualText("Impossibile usare la cartella dei download.", "The download folder couldn't be used.")
        }
    }

    /// A failure from Core, without any of the site's text.
    init(_ error: any Error) {
        switch error {
        case let error as AgentCLIError: self = error
        case is CancellationError: self = .cancelled
        case let error as WeBeepAPIError:
            switch error {
            case .invalidToken: self = .signInExpired
            case .network: self = .offline
            case .throttled(let throttle): self = .rateLimited(retryAfter: throttle.retryAfter.map { max(1, Int($0.rounded(.up))) } ?? 60)
            case .transport, .missingRequiredFunction: self = .serviceUnavailable
            case .invalidResponse, .unexpectedRedirect, .responseTooLarge, .malformedPayload, .unexpectedSite:
                self = .incompatibleResponse
            }
        case let error as CourseDiscoveryError:
            switch error {
            case .unknownCourse, .unknownMethod: self = .notFound
            // The site refused the call itself, e.g. a function its mobile service does not allow.
            case .refused: self = .serviceUnavailable
            case .keyRequired, .wrongKey, .outcomeUnknown: self = .incompatibleResponse
            }
        case let error as MaterialExportError:
            switch error {
            case .destination(let reason): self = .destinationRefused(reason)
            case .limitExceeded: self = .limitExceeded
            case .busy: self = .busy
            case .folderUnavailable: self = .folderUnavailable
            }
        default: self = .incompatibleResponse
        }
    }
}
