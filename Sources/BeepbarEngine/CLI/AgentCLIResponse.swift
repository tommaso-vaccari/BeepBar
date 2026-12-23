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
        if case .rateLimited(let seconds) = error { body["retryAfter"] = seconds }
        return AgentCLIResponse(exitCode: error.exitCode, json: encode(["schemaVersion": schemaVersion, "error": body]))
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
    case enrolmentUnavailable
    case rateLimited(retryAfter: Int)
    case offline
    case serviceUnavailable
    case incompatibleResponse
    /// The account or the site changed while the command ran; nothing of the old one is answered.
    case stateChanged
    case cancelled

    public var code: String {
        switch self {
        case .invalidArguments: "invalid_arguments"
        case .tooManyArguments: "limit_exceeded"
        case .agentAccessDisabled: "agent_access_disabled"
        case .signInExpired: "sign_in_expired"
        case .credentialUnavailable: "credential_unavailable"
        case .notFound: "not_found"
        case .notEnrolled: "not_enrolled"
        case .enrolmentUnavailable: "enrolment_unavailable"
        case .rateLimited: "rate_limited"
        case .offline: "offline"
        case .serviceUnavailable: "service_unavailable"
        case .incompatibleResponse: "incompatible_response"
        case .stateChanged: "state_changed"
        case .cancelled: "cancelled"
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
        case .enrolmentUnavailable: BilingualText(
            "L’iscrizione richiede una conferma in BeepBar, non ancora disponibile.",
            "Enrolling needs a confirmation in BeepBar, which isn't available yet.")
        case .rateLimited: BilingualText("Troppe richieste. Riprova più tardi.", "Too many requests. Try again later.")
        case .offline: BilingualText("Connessione assente o non riuscita.", "No connection, or it failed.")
        case .serviceUnavailable: BilingualText("Il sito non offre o non sta fornendo questo servizio.", "The site doesn't offer or isn't serving this.")
        case .incompatibleResponse: BilingualText("Risposta del sito non riconosciuta.", "Unrecognised answer from the site.")
        case .stateChanged: BilingualText("L’account è cambiato durante il comando.", "The account changed while the command ran.")
        case .cancelled: BilingualText("Comando annullato.", "Command cancelled.")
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
            case .transport(429): self = .rateLimited(retryAfter: 60)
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
        default: self = .incompatibleResponse
        }
    }
}
