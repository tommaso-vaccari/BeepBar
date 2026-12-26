import BeepbarCore
import Foundation

/// A rejected invocation, shared by the engine and host grammars.
public struct CLIArgumentError: Error, Sendable, Equatable {
    public enum Reason: String, Sendable {
        case unknownCommand = "unknown_command"
        case unknownOption = "unknown_option"
        case missingValue = "missing_value"
        case invalidValue = "invalid_value"
        case duplicateOption = "duplicate_option"
        case unexpectedArgument = "unexpected_argument"
    }

    public let reason: Reason
    public let argument: String?
    public let usage: String?
    public let allowed: [String]?
    private let expected: BilingualText?

    public init(
        _ reason: Reason, argument: String? = nil, usage: String? = nil, allowed: [String]? = nil,
        expected: BilingualText? = nil
    ) {
        self.reason = reason
        self.argument = argument.map(Self.echo)
        self.usage = usage
        self.allowed = allowed
        self.expected = expected
    }

    /// Limit the input before cleaning it so a large argument stays cheap to report.
    private static func echo(_ argument: String) -> String {
        let scalars = argument.unicodeScalars.prefix(121)
        var prefix = String.UnicodeScalarView()
        prefix.append(contentsOf: scalars.prefix(120))
        let cleaned = AgentCLI.displayName(String(prefix))
        return scalars.count == 121 ? cleaned + "…" : cleaned
    }

    public var message: BilingualText {
        let token = argument.map { " ‘\($0)’" } ?? ""
        let base: BilingualText = switch reason {
        case .unknownCommand: BilingualText("Comando sconosciuto\(token).", "Unknown command\(token).")
        case .unknownOption: BilingualText("Opzione sconosciuta\(token).", "Unknown option\(token).")
        case .missingValue: BilingualText("Valore mancante\(token).", "Missing value\(token).")
        case .invalidValue: BilingualText("Valore non valido\(token).", "Invalid value\(token).")
        case .duplicateOption: BilingualText("Opzione duplicata\(token).", "Duplicate option\(token).")
        case .unexpectedArgument: BilingualText("Argomento inatteso\(token).", "Unexpected argument\(token).")
        }
        var italian = base.italian
        var english = base.english
        if let expected {
            italian += " Atteso: \(expected.italian)."
            english += " Expected: \(expected.english)."
        }
        if let allowed {
            let values = allowed.joined(separator: ", ")
            italian += " Valori ammessi: \(values)."
            english += " Allowed values: \(values)."
        }
        if let usage {
            italian += " Uso: \(usage)."
            english += " Usage: \(usage)."
        }
        return BilingualText(italian, english)
    }

    public func errorBody(language: AppLanguage) -> [String: Any] {
        var body: [String: Any] = [
            "code": AgentCLIError.invalidArguments.code, "message": message.text(for: language), "reason": reason.rawValue
        ]
        body["argument"] = argument
        body["usage"] = usage
        body["allowed"] = allowed
        return body
    }
}
