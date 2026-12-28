import Foundation

/// The short name of a course (NAML for «Numerical Analysis for Machine Learning»), for the
/// sidebar, the tiles and the menus of both apps. Moodle has no such field: Polimi short names are the
/// code and the start of the name («055697 - NUMERICAL ANALYSIS F... 865354»). The rule: drop the code
/// before « - », anything in brackets (the academic year, the teacher) and connecting words, then take the
/// initials of what is left (at most five); a single word gives its first four letters.
public enum CourseAbbreviation {
    /// Words that never make an initial; also read by the Mac's `MenuPanelModel.cardTitle`.
    public static let connectives: Set<String> = [
        "a", "al", "and", "da", "dei", "del", "della", "delle", "degli", "di", "e", "ed", "for", "in",
        "of", "on", "per", "the", "to", "with", "con", "su", "nel", "nella", "lo", "la", "il", "le", "i", "gli",
    ]

    public static func make(_ name: String) -> String {
        var text = name
        if let dash = text.range(of: " - "), text[..<dash.lowerBound].allSatisfy({ $0.isNumber || $0.isWhitespace }) {
            text = String(text[dash.upperBound...])
        }
        text = text.replacingOccurrences(of: "\\[[^\\]]*\\]|\\([^)]*\\)", with: " ", options: .regularExpression)
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let meaningful = words.filter { !connectives.contains($0.lowercased()) }
        guard let first = meaningful.first ?? words.first else { return "" }
        if meaningful.count <= 1 { return String(first.prefix(4)).uppercased() }
        return String(meaningful.prefix(5).compactMap(\.first)).uppercased()
    }
}
