import Foundation

/// How a course's files are arranged in its folder (sync-behavior §5.1).
public enum CourseLayout: String, Sendable, Equatable, CaseIterable {
    /// «Come su WeBeep»: Moodle's sections and modules, with the module folders of «Organizza
    /// cartelle».
    case webeep
    /// «Per modulo»: today's per-Moodle-module folders (decision D12); on disk it is the same
    /// arrangement as `webeep`.
    case module
    /// «Per settimana»: one folder per week the teacher published the files in.
    case week
}

/// The rules of the «Per settimana» layout (sync-behavior §5.1).
public enum WeekLayout {
    /// The date that puts a file in a week: when the teacher published it, otherwise the
    /// last-modified date Moodle reports at assignment, otherwise the persisted `firstSeen` (#370).
    /// Validate against assignment time, not first sighting: the modified date may have changed
    /// before Organize. Callers must prefer stored weeks; a later update never recomputes them.
    public static func date(of file: RemoteFileCandidate, firstSeen: Date, now: Date = Date()) -> Date {
        if let created = file.createdAt, created.timeIntervalSince1970 >= 946_684_800, created <= now { return created }
        if let modified = file.modifiedAt, modified.timeIntervalSince1970 >= 946_684_800, modified <= now.addingTimeInterval(86_400) { return modified }
        return firstSeen
    }

    /// The Monday of `date`'s week, Monday to Sunday in `timeZone`, as an ISO date
    /// (`2025-10-06`). It is stored once computed, so a later time zone change moves nothing.
    public static func weekStart(of date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        let day = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: day) // 1 = Sunday … 7 = Saturday
        let monday = calendar.date(byAdding: .day, value: -((weekday + 5) % 7), to: day) ?? day
        let parts = calendar.dateComponents([.year, .month, .day], from: monday)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    /// The week folder's name: the Monday's ISO date first, so Finder and Explorer list weeks in
    /// order (decision D9), then the mockup's name in the app's language when it is created:
    /// «2025-10-06 · Settimana del 6 ott», "2025-10-06 · Week of 6 Oct". Decided once per week
    /// and stored; a later language change renames nothing.
    public static func folderName(weekStart: String) -> String {
        let parts = weekStart.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return weekStart }
        let italian = ["gen", "feb", "mar", "apr", "mag", "giu", "lug", "ago", "set", "ott", "nov", "dic"][parts[1] - 1]
        let english = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][parts[1] - 1]
        return weekStart + " · " + tr("Settimana del \(parts[2]) \(italian)", "Week of \(parts[2]) \(english)")
    }

    /// Whether the dates fail to separate weeks: a course uploaded all at once puts every file
    /// in one or two weeks, which the preview says before going on (sync-behavior §5.1).
    public static func datesDoNotSeparateWeeks(_ weekStarts: [String]) -> Bool {
        weekStarts.count >= 5 && Set(weekStarts).count <= 2
    }
}
