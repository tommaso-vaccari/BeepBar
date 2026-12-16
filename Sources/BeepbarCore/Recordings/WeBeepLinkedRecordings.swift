import Foundation

/// Lecture recordings a course publishes as links on its WeBeep page (`url` modules, usually in
/// a "Recordings" / "Registrazioni" section) rather than in Recman. Each Polimi Webex link
/// becomes a `ManualWebexLesson` with an id derived from the course and the canonical link,
/// so the rest of Recordings (rows, player, progress, Watchlist) treats it like a lesson added
/// by link, and a re-sync finds the same lesson again.
///
/// Only Polimi Webex recording links are taken (`ManualWebexLesson.normalizedLink`); `url`
/// modules to other hosts are ignored. Everything here is pure: the sync hands over the links
/// its contents request already returned, no request is made for this.
public enum WeBeepLinkedRecordings {
    /// `manual-` (so `ManualWebexLesson.isManual` and the player path apply) + a marker no
    /// random lesson id can have, since those are UUIDs.
    public static let idPrefix = ManualWebexLesson.idPrefix + "webeep-"

    public static func isLinked(id: String) -> Bool { id.hasPrefix(idPrefix) }

    /// The lessons `links` of course `courseID` stand for, in module order, one per canonical
    /// link (the first module naming it wins). Links in `existing` are skipped.
    public static func lessons(courseID: Int64, links: [RemoteContentLink], skipping existing: Set<URL> = [], now: Date = Date()) -> [ManualWebexLesson] {
        var seen = existing
        var result: [ManualWebexLesson] = []
        for link in links {
            guard let canonical = ManualWebexLesson.normalizedLink(link.url.absoluteString), seen.insert(canonical).inserted else { continue }
            let name = parseName(link.moduleName)
            var lesson = ManualWebexLesson(id: id(courseID: courseID, link: canonical), title: name.title, courseName: "", link: canonical, addedAt: now, courseID: courseID)
            lesson.recordedAt = name.date
            // Not in the Watchlist until the student bookmarks it: adopting a whole course page
            // must not fill it.
            lesson.isWatchlisted = false
            result.append(lesson)
        }
        return result
    }

    /// Stable across runs: FNV-1a (64-bit) of the canonical link, not `hashValue`, which is
    /// seeded per process.
    static func id(courseID: Int64, link: URL) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in link.absoluteString.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return idPrefix + String(courseID) + "-" + String(hash, radix: 16)
    }

    /// What a module name like "Lecture 03 - October 25, 2026" says. The title is "Lecture 3"
    /// when both a number and a date were read (the date is the row's date already), else the
    /// whole name; the date is nil when none was found.
    static func parseName(_ name: String) -> (title: String, date: Date?) {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let date = parseDate(text)
        if date != nil, let range = text.range(of: #"(?i)\b(lecture|lezione|lez\.?|lesson)\s*0*(\d+)"#, options: .regularExpression) {
            let label = text[range].replacingOccurrences(of: #"\s+0*"#, with: " ", options: .regularExpression)
            return (label, date)
        }
        return (text, date)
    }

    private static let months: [String: Int] = [
        "january": 1, "jan": 1, "gennaio": 1, "gen": 1, "february": 2, "feb": 2, "febbraio": 2, "march": 3, "mar": 3, "marzo": 3,
        "april": 4, "apr": 4, "aprile": 4, "may": 5, "mag": 5, "maggio": 5, "june": 6, "jun": 6, "giugno": 6, "giu": 6,
        "july": 7, "jul": 7, "luglio": 7, "lug": 7, "august": 8, "aug": 8, "agosto": 8, "ago": 8,
        "september": 9, "sep": 9, "sept": 9, "settembre": 9, "set": 9, "october": 10, "oct": 10, "ottobre": 10, "ott": 10,
        "november": 11, "nov": 11, "novembre": 11, "december": 12, "dec": 12, "dicembre": 12, "dic": 12,
    ]

    /// "October 25, 2026", "25 ottobre 2026" and "25/10/2026" (day first, as in Italy), at noon
    /// Rome time so the day is the same in any zone a student travels to.
    static func parseDate(_ text: String) -> Date? {
        var day: Int?, month: Int?, year: Int?
        if let match = firstMatch(#"(?i)\b([a-zà-ù]{3,9})\.?\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})\b"#, in: text), let m = months[match[0].lowercased()] {
            (month, day, year) = (m, Int(match[1]), Int(match[2]))
        } else if let match = firstMatch(#"(?i)\b(\d{1,2})(?:st|nd|rd|th|°)?\s+([a-zà-ù]{3,9})\.?,?\s+(\d{4})\b"#, in: text), let m = months[match[1].lowercased()] {
            (month, day, year) = (m, Int(match[0]), Int(match[2]))
        } else if let match = firstMatch(#"\b(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})\b"#, in: text) {
            (day, month, year) = (Int(match[0]), Int(match[1]), Int(match[2]))
        }
        guard let day, let month, let year, (1...31).contains(day), (1...12).contains(month), (2000...2100).contains(year) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        guard let rome = TimeZone(identifier: "Europe/Rome") else { return nil }
        calendar.timeZone = rome
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
              calendar.component(.day, from: date) == day else { return nil }
        return date
    }

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }
}
