import Foundation

public enum MaterialField: String, Sendable, CaseIterable {
    case fileName
    case module
    case section
    case folderPath
}

public struct MaterialQuery: Sendable, Equatable {
    public static let defaultLimit = 50
    public static let maximumLimit = 200

    /// A row matches when any term does. No term at all matches every row.
    public var terms: [String]
    /// Extensions, with or without the dot. Empty means every type.
    public var extensions: [String]
    /// Keeps rows modified at or after this instant; rows without a date (all links) are left out.
    public var since: Date?
    public var kind: MaterialKind?
    public var offset: Int
    public var limit: Int

    public init(terms: [String] = [], extensions: [String] = [], since: Date? = nil, kind: MaterialKind? = nil,
                offset: Int = 0, limit: Int = MaterialQuery.defaultLimit) {
        self.terms = terms
        self.extensions = extensions
        self.since = since
        self.kind = kind
        self.offset = offset
        self.limit = limit
    }
}

public struct MaterialMatch: Sendable, Equatable {
    public let row: MaterialRow
    /// In `MaterialField.allCases` order; empty when the query has no terms.
    public let matchedIn: [MaterialField]
}

public struct MaterialPage: Sendable, Equatable {
    public let items: [MaterialMatch]
    public let total: Int
    /// The offset and limit actually applied, after clamping.
    public let offset: Int
    public let limit: Int
}

/// Filtering and paging over catalog rows, keeping their order: no ranking and no presets.
///
/// Text is compared without case, accents, apostrophe shape or punctuation, with no locale, so
/// every platform answers alike. A term of `shortTermLength` characters or fewer ("TdE") has to be
/// a whole word, where a change between letters and digits also ends a word ("TdE2023").
public enum MaterialSearch {
    static let shortTermLength = 4

    public static func search(_ rows: [MaterialRow], query: MaterialQuery) -> MaterialPage {
        let offset = max(0, query.offset)
        let limit = min(max(1, query.limit), MaterialQuery.maximumLimit)
        let terms = query.terms.map(fold).filter { !$0.isEmpty }
        // Terms were given but none has anything to look for: that is no match, not every row.
        if terms.isEmpty && !query.terms.isEmpty { return MaterialPage(items: [], total: 0, offset: offset, limit: limit) }
        let extensions = Set(query.extensions.map { String($0.drop(while: { $0 == "." })).lowercased() }.filter { !$0.isEmpty })

        // Section, module and folder names repeat across rows: each is folded once.
        var folded: [String: [Unicode.Scalar]] = [:]
        func matches(_ text: String?) -> Bool {
            guard let text else { return false }
            let value: [Unicode.Scalar]
            if let cached = folded[text] {
                value = cached
            } else {
                value = fold(text)
                folded[text] = value
            }
            return terms.contains { occurs($0, in: value) }
        }

        var items: [MaterialMatch] = []
        var total = 0
        for row in rows {
            if let kind = query.kind, row.kind != kind { continue }
            if !extensions.isEmpty, row.type.map({ extensions.contains($0) }) != true { continue }
            if let since = query.since, row.modifiedAt.map({ $0 >= since }) != true { continue }
            var fields: [MaterialField] = []
            if !terms.isEmpty {
                if matches(row.fileName) { fields.append(.fileName) }
                if matches(row.moduleName) { fields.append(.module) }
                if matches(row.sectionName) { fields.append(.section) }
                if matches(row.folderPath) { fields.append(.folderPath) }
                if fields.isEmpty { continue }
            }
            if total >= offset && items.count < limit { items.append(MaterialMatch(row: row, matchedIn: fields)) }
            total += 1
        }
        return MaterialPage(items: items, total: total, offset: offset, limit: limit)
    }

    /// Lowercased, accent-free words separated by single spaces. Everything that is not a letter,
    /// a digit, `+` or `#` separates words, apostrophes of every shape included.
    static func fold(_ text: String) -> [Unicode.Scalar] {
        var result: [Unicode.Scalar] = []
        result.reserveCapacity(text.unicodeScalars.count)
        var pendingSpace = false
        for decomposed in text.decomposedStringWithCanonicalMapping.unicodeScalars {
            for scalar in decomposed.properties.lowercaseMapping.unicodeScalars {
                switch scalar.properties.generalCategory {
                case .nonspacingMark, .spacingMark, .enclosingMark: continue
                default: break
                }
                // U+02BC, the modifier apostrophe, counts as a letter in Unicode.
                if scalar != "\u{02BC}" && (characterClass(scalar) != 0 || scalar == "+" || scalar == "#") {
                    if pendingSpace && !result.isEmpty { result.append(" ") }
                    pendingSpace = false
                    result.append(scalar)
                } else {
                    pendingSpace = true
                }
            }
        }
        return result
    }

    /// 1 for a letter, 2 for a digit, 0 for anything else.
    private static func characterClass(_ scalar: Unicode.Scalar) -> Int {
        if scalar.properties.isAlphabetic { return 1 }
        return scalar.properties.generalCategory == .decimalNumber ? 2 : 0
    }

    /// Both arguments folded; `term` is not empty.
    private static func occurs(_ term: [Unicode.Scalar], in text: [Unicode.Scalar]) -> Bool {
        guard term.count <= text.count else { return false }
        let wholeWord = term.count <= shortTermLength
        func isBoundary(_ inside: Unicode.Scalar, _ outside: Unicode.Scalar) -> Bool {
            let kind = characterClass(inside)
            return kind == 0 || kind != characterClass(outside)
        }
        for start in 0...(text.count - term.count) {
            let end = start + term.count
            guard text[start] == term[0], text[start..<end].elementsEqual(term) else { continue }
            if !wholeWord { return true }
            if (start == 0 || isBoundary(text[start], text[start - 1])) &&
                (end == text.count || isBoundary(text[end - 1], text[end])) { return true }
        }
        return false
    }
}
