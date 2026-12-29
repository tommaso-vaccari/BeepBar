import BeepbarCore
import Foundation

// Names written by others on the site, before they reach the confirmation dialog, an agent or a script (#602, #823).

extension AgentCLI {
    /// One line of plain text: control, format (bidi overrides, zero-width, tags) and separator
    /// characters become a space, and runs of spaces collapse. A zero-width joiner or non-joiner stays
    /// between two non-ASCII characters, where emoji sequences, Persian and Indic scripts need it;
    /// anywhere else it only hides something. Flags spelled with tag characters lose their tags.
    public static func displayName(_ name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        func isHidden(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator: true
            default: false
            }
        }
        func joins(_ index: Int) -> Bool {
            guard scalars[index] == "\u{200C}" || scalars[index] == "\u{200D}", index > 0, index + 1 < scalars.count else { return false }
            return [scalars[index - 1], scalars[index + 1]].allSatisfy { !$0.isASCII && !isHidden($0) }
        }
        var cleaned = String.UnicodeScalarView()
        var pendingSpace = false
        for (index, scalar) in scalars.enumerated() {
            if isHidden(scalar), !joins(index) {
                pendingSpace = !cleaned.isEmpty
                continue
            }
            if pendingSpace { cleaned.append(" ") }
            pendingSpace = false
            cleaned.append(scalar)
        }
        return String(cleaned)
    }

    /// What the dialog calls a course: it must name one, whatever the cleaning leaves.
    static func dialogName(_ course: DiscoveredCourse) -> String {
        displayNames([course.displayName, course.shortName]).first ?? String(course.id)
    }

    /// Names that are left empty by the cleaning are dropped.
    static func displayNames(_ names: [String]) -> [String] {
        names.map(displayName).filter { !$0.isEmpty }
    }
}
