import Foundation

/// The one encoder behind every read model (#461). `JSONEncoder` cannot put `schemaVersion` and
/// `generation` first (`.sortedKeys` is alphabetical), so documents are built as ordered values and
/// written by hand. Convention, fixed once: camelCase keys, ISO-8601 UTC dates with a `Z`, enums as
/// strings, absent values written as `null` (no key is omitted), `schemaVersion` then `generation`
/// first. Output is deterministic: key order is insertion order, no locale is consulted.
public enum ReadModelJSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    /// Finite only; a non-finite value is written as `null`.
    case number(Double)
    case string(String)
    case array([ReadModelJSON])
    case object([(key: String, value: ReadModelJSON)])

    public static func == (lhs: ReadModelJSON, rhs: ReadModelJSON) -> Bool { lhs.compact() == rhs.compact() }

    public static func int(_ value: Int) -> ReadModelJSON { .int(Int64(value)) }
    public static func string(_ value: String?) -> ReadModelJSON { value.map { .string($0) } ?? .null }
    public static func int(_ value: Int64?) -> ReadModelJSON { value.map { .int($0) } ?? .null }
    public static func date(_ value: Date?) -> ReadModelJSON { value.map { .string(ReadModelJSON.iso8601($0)) } ?? .null }

    /// The document every model starts from: `schemaVersion`, then `generation`, then the fields.
    public static func document(generation: UInt64, _ fields: [(String, ReadModelJSON)], schemaVersion: Int = 1) -> ReadModelJSON {
        .object([("schemaVersion", .int(schemaVersion)), ("generation", .int(Int64(clamping: generation)))] + fields.map { (key: $0.0, value: $0.1) })
    }

    /// `2026-12-18T10:00:00Z`: whole seconds, UTC, no locale, no calendar object (so it is cheap and
    /// the same on every platform).
    public static func iso8601(_ date: Date) -> String {
        let total = Int64(date.timeIntervalSince1970.rounded(.down))
        var days = total / 86_400
        var rest = total % 86_400
        if rest < 0 { rest += 86_400; days -= 1 }
        // Howard Hinnant's civil-from-days.
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        let year = yoe + era * 400 + (month <= 2 ? 1 : 0)
        func two(_ v: Int64) -> String { v < 10 ? "0\(v)" : "\(v)" }
        let yearText = year >= 0 && year < 1_000 ? String(repeating: "0", count: 4 - String(year).count) + String(year) : String(year)
        return "\(yearText)-\(two(month))-\(two(day))T\(two(rest / 3_600)):\(two(rest % 3_600 / 60)):\(two(rest % 60))Z"
    }

    public func compact() -> String {
        var out = ""
        write(into: &out, indent: nil, level: 0)
        return out
    }

    /// Two-space indented, with a final newline: the form the golden fixtures are stored in.
    public func pretty() -> String {
        var out = ""
        write(into: &out, indent: "  ", level: 0)
        return out + "\n"
    }

    func write(into out: inout String, indent: String?, level: Int) {
        switch self {
        case .null: out += "null"
        case .bool(let v): out += v ? "true" : "false"
        case .int(let v): out += String(v)
        case .number(let v): out += v.isFinite ? "\(v)" : "null"
        case .string(let v): Self.writeString(v, into: &out)
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                Self.newline(&out, indent, level + 1)
                item.write(into: &out, indent: indent, level: level + 1)
            }
            Self.newline(&out, indent, level)
            out += "]"
        case .object(let fields):
            if fields.isEmpty { out += "{}"; return }
            out += "{"
            for (index, field) in fields.enumerated() {
                if index > 0 { out += "," }
                Self.newline(&out, indent, level + 1)
                Self.writeString(field.key, into: &out)
                out += indent == nil ? ":" : ": "
                field.value.write(into: &out, indent: indent, level: level + 1)
            }
            Self.newline(&out, indent, level)
            out += "}"
        }
    }

    private static func newline(_ out: inout String, _ indent: String?, _ level: Int) {
        guard let indent else { return }
        out += "\n"
        for _ in 0..<level { out += indent }
    }

    private static func writeString(_ value: String, into out: inout String) {
        out += "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    let hex = String(scalar.value, radix: 16)
                    out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }
}
