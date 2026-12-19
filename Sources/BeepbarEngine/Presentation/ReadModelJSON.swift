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
        // Years 0001-9999 only: NaN, infinite and out-of-range dates (`distantPast`, `distantFuture`) clamp.
        let seconds = date.timeIntervalSince1970
        let total: Int64 = seconds.isNaN ? -62_135_596_800 : Int64(min(max(seconds.rounded(.down), -62_135_596_800), 253_402_300_799))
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
        var bytes = [UInt8](repeating: 0x30, count: 20)
        func put(_ value: Int64, at index: Int, digits: Int) {
            var v = value
            for i in stride(from: index + digits - 1, through: index, by: -1) { bytes[i] = UInt8(truncatingIfNeeded: 0x30 + v % 10); v /= 10 }
        }
        put(year, at: 0, digits: 4); bytes[4] = 0x2D
        put(month, at: 5, digits: 2); bytes[7] = 0x2D
        put(day, at: 8, digits: 2); bytes[10] = 0x54
        put(rest / 3_600, at: 11, digits: 2); bytes[13] = 0x3A
        put(rest % 3_600 / 60, at: 14, digits: 2); bytes[16] = 0x3A
        put(rest % 60, at: 17, digits: 2); bytes[19] = 0x5A
        return String(decoding: bytes, as: UTF8.self)
    }

    public func compact() -> String {
        var out = ""
        out.reserveCapacity(4_096)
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
        // Fast path: most strings need no escape, so append them whole.
        if !value.utf8.contains(where: { $0 < 0x20 || $0 == 0x22 || $0 == 0x5C }) { out += value; out += "\""; return }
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
