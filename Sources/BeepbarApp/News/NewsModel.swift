import BeepbarEngine
import Foundation
import BeepbarCore

/// The board tabs are independent of the retained last-sync filter: neither ever filters choices.
nonisolated enum NewsTab: String, CaseIterable {
    case all, lessons, files, resolve
    var title: String {
        switch self {
        case .all: tr("Tutte", "All")
        case .lessons: tr("Lezioni", "Lessons")
        case .files: tr("File", "Files")
        case .resolve: tr("Da risolvere", "To resolve")
        }
    }
}

/// One known change. Live materials retain the original Activity row so opening, failures and
/// filter membership keep exactly today's meaning. Dates are sync dates, never invented file dates.
nonisolated struct NewsItem: Identifiable, Equatable {
    let id: String
    let courseID: Int64
    let title: String
    let subtitle: String
    let date: Date
    let activity: ActivityTableRow?
    var lessonID: String? = nil
    var isLesson: Bool { lessonID != nil }
    /// New lessons use the existing new-item filter policy, including exclusion from Problems.
    var filterContent: ActivityRow.Content {
        activity?.row.content ?? .file(SyncedItem(id: id, name: title, kind: .added))
    }
    /// Keep the folder even when the subtitle carries a move explanation or failure reason.
    var folder: String { activity?.folder ?? "" }
    var detailText: String {
        folder.isEmpty || folder == subtitle ? subtitle : "\(folder) · \(subtitle)"
    }
    /// Reuse the calendar-day labels and localized clock format; never show just a clock for a lesson.
    func timeText(now: Date, calendar: Calendar) -> String {
        let clock = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened,
            locale: BeepbarStyle.locale, calendar: calendar, timeZone: calendar.timeZone))
        guard isLesson else { return clock }
        if calendar.isDate(date, inSameDayAs: now) { return tr("oggi \(clock)", "today \(clock)") }
        return NewsGroup(id: calendar.startOfDay(for: date), items: []).title(now: now, calendar: calendar)
            .lowercased(with: BeepbarStyle.locale)
    }
    var change: ActivityChange { activity.map { ActivityChange.of($0.row.content) } ?? .new }
    var file: ShellSelectedFile? {
        guard let activity, let id = NewsFileIdentity.fileID(of: activity.row.content),
              let name = NewsFileIdentity.fileName(of: activity.row.content) else { return nil }
        return ShellSelectedFile(id: id, name: name)
    }
}

/// A calendar-day group, newest day first; source order is stable inside a day, as on the board.
nonisolated struct NewsGroup: Identifiable, Equatable {
    let id: Date
    let items: [NewsItem]
    func title(now: Date, calendar: Calendar) -> String {
        if calendar.isDate(id, inSameDayAs: now) { return tr("Oggi", "Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(id, inSameDayAs: yesterday) {
            return tr("Ieri", "Yesterday")
        }
        return id.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted,
            locale: BeepbarStyle.locale, calendar: calendar, timeZone: calendar.timeZone))
    }
}

/// Presentation only: it never refreshes, resolves a choice or looks at the filesystem.
nonisolated enum NewsModel {
    enum Empty: Equatable { case noSync, upToDate, filtered, noLessons, none }

    static func materials(summary: SyncCompletionSummary?, courseNames: [Int64: String], platform: String) -> [NewsItem] {
        guard let summary else { return [] }
        return summary.affectedCourses.flatMap { course in
            ActivityTableModel.rows(summary: SyncCompletionSummary(completedAt: summary.completedAt, added: 0, updated: 0,
                unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [course]), filter: .all, courseNames: courseNames).map { row in
                let title: String
                let detail: String
                switch row.row.content {
                case .file(let item): title = item.name; detail = row.folder
                case .moved(let item): title = item.name; detail = item.explanation(platform: platform)
                case .failed(let item): title = item.name; detail = item.reason
                case .courseFailure(let reason): title = tr("Corso non raggiungibile", "Course could not be read"); detail = reason
                }
                return NewsItem(id: row.id, courseID: course.courseID, title: title, subtitle: detail,
                                date: summary.completedAt, activity: row)
            }
        }
    }

    static func groups(items: [NewsItem], tab: NewsTab, filter: ActivityFilter, calendar: Calendar) -> [NewsGroup] {
        let visible = items.filter { item in
            if tab == .resolve { return false }
            if tab == .lessons && !item.isLesson { return false }
            if tab == .files && item.isLesson { return false }
            return ActivityFilter.includes(filter, item.filterContent)
        }
        let days = Dictionary(grouping: visible) { calendar.startOfDay(for: $0.date) }
        return days.keys.sorted(by: >).map { NewsGroup(id: $0, items: days[$0] ?? []) }
    }

    /// «Lezione 3 · Title»; the title alone for a lesson added by hand, which has no number (#918).
    static func lessonTitle(_ recording: RecmanRecording, number: Int?) -> String {
        let name = RecmanPresentation.title(recording)
        guard let number else { return name }
        return tr("Lezione \(number) · \(name)", "Lesson \(number) · \(name)")
    }

    /// File badge follows the board: new/updated materials, excluding failure and move notices.
    static func fileCount(_ items: [NewsItem]) -> Int {
        items.filter { !$0.isLesson && ($0.change == .new || $0.change == .updated) }.count
    }

    static func empty(hasSync: Bool, items: [NewsItem], visible: [NewsGroup], tab: NewsTab = .all) -> Empty {
        if !visible.isEmpty { return .none }
        if tab == .lessons && !items.contains(where: \.isLesson) { return .noLessons }
        if !items.isEmpty { return .filtered }
        return hasSync ? .upToDate : .noSync
    }

    static func nextSelection(_ selected: String?, step: Int, items: [NewsItem]) -> String? {
        guard !items.isEmpty else { return nil }
        let index = selected.flatMap { id in items.firstIndex { $0.id == id } } ?? (step > 0 ? -1 : items.count)
        return items[min(max(index + step, 0), items.count - 1)].id
    }
}

/// Each visible option owns its exact existing action, rather than a separate button-index map.
/// No confirmation is added: the old rows dispatch both kinds straight to the controller (#343).
nonisolated enum NewsChoice: Equatable, Identifiable {
    case conflict(ConflictResolution)
    case remote(RemoteChangeAction)
    var id: String {
        switch self { case .conflict(let value): "conflict/\(value.rawValue)"; case .remote(let value): "remote/\(value.rawValue)" }
    }
    var title: String {
        switch self {
        case .conflict(.keepLocal): tr("Mantieni la mia", "Keep Mine")
        case .conflict(.useRemote): tr("Usa la versione remota", "Use Remote")
        case .remote(.moveMine): tr("Sposta la mia versione", "Move my version")
        case .remote(.leaveHere): tr("Lascia qui", "Leave it here")
        case .remote(.keep): tr("Tieni", "Keep")
        case .remote(.trash): tr("Sposta nel Cestino", "Move to the Trash")
        case .remote(.replaceNewCopy): tr("Sostituisci la copia nuova con la mia versione", "Replace the new copy with my version")
        case .remote(.keepBoth): tr("Tieni entrambe", "Keep both")
        }
    }
    func subtitle(for pending: NewsPending) -> String {
        switch self {
        case .conflict(.keepLocal): tr("La copia sul Mac resta com’è", "The copy on your Mac stays as it is")
        case .conflict(.useRemote): tr("Sostituisce la copia locale", "Replaces the local copy")
        case .remote(.moveMine): tr("Con le tue modifiche; se il nome è preso, con un numero", "With your edits; numbered if the name is taken")
        case .remote(.leaveHere): tr("Gli aggiornamenti arriveranno qui", "Updates will arrive here")
        case .remote(.keep): tr("Resta sul Mac come file tuo", "Stays on your Mac as your own file")
        case .remote(.trash):
            if case .remote(let change) = pending, change.kind == .reuploaded {
                tr("Resta la copia nuova", "The new copy stays")
            } else {
                tr("Si può recuperare dal Cestino", "You can recover it from the Trash")
            }
        case .remote(.replaceNewCopy): tr("La copia nuova va nel Cestino", "The new copy goes to the Trash")
        case .remote(.keepBoth): tr("La tua resta com’è, fuori dalla sincronizzazione", "Yours stays as it is, no longer synced")
        }
    }
    func title(for pending: NewsPending) -> String {
        if case .remote(.trash) = self, case .remote(let change) = pending, change.kind == .reuploaded {
            return tr("Sposta la mia nel Cestino", "Move mine to the Trash")
        }
        return title
    }
}

/// Keeps the complete original record as the action argument, including the root and snapshot.
nonisolated enum NewsPending: Equatable, Identifiable {
    case conflict(ConflictRecord)
    case remote(RemoteChange)
    var id: UUID { switch self { case .conflict(let record): record.id; case .remote(let record): record.id } }
    var path: RelativePath { switch self { case .conflict(let record): record.relativePath; case .remote(let record): record.relativePath } }
    var name: String { path.components.last ?? path.value }
    var directory: String { path.components.dropLast().joined(separator: "/") }
    var cardSubtitle: String { path.components.dropLast().joined(separator: " · ") }
    /// Only conflicts had a detection label in Activity; preserve its existing relative formatter.
    var detectedText: String? {
        guard case .conflict(let record) = self else { return nil }
        return tr("Rilevato \(record.detectedAt.relativeText)", "Detected \(record.detectedAt.relativeText)")
    }
    static var footer: String {
        tr("BeepBar non sposta né cancella un file che hai modificato, e non cancella mai niente da solo: scegli tu.", "BeepBar never moves a file you edited or deletes anything by itself: you choose.")
    }
    var choices: [NewsChoice] {
        switch self {
        case .conflict: [.conflict(.keepLocal), .conflict(.useRemote)]
        case .remote(let record): RemoteChangeAction.available(for: record.kind).map(NewsChoice.remote)
        }
    }
    func message(platform: String) -> String {
        switch self {
        case .conflict:
            tr("L’hai modificato sul Mac e su \(platform) è arrivata una nuova versione.", "You edited it on your Mac and a new version arrived on \(platform).")
        case .remote(let change):
            switch change.kind {
            case .removed:
                change.isLocallyModified
                    ? tr("Non è più su \(platform). L’hai modificato.", "It is no longer on \(platform). You edited it.")
                    : tr("Non è più su \(platform).", "It is no longer on \(platform).")
            case .moved:
                tr("Su \(platform) ora è in “\(targetFolder)”. L’hai modificato, quindi è rimasto qui.", "On \(platform) it is now in “\(targetFolder)”. You edited it, so it stayed here.")
            case .reuploaded:
                tr("Su \(platform) è stato ricaricato in “\(targetFolder)”. La tua copia è modificata. Prima di spostarla nel Cestino o sostituire quella nuova, BeepBar verifica che il download sia disponibile.", "On \(platform) it was uploaded again to “\(targetFolder)”. Your copy is edited. Before moving it to the Trash or replacing the new copy, BeepBar checks that the download is available.")
            }
        }
    }
    var targetFolder: String {
        if case .remote(let change) = self { return change.targetPath?.components.dropLast().last ?? "" }
        return ""
    }
    static func list(conflicts: [ConflictRecord], changes: [RemoteChange]) -> [NewsPending] {
        conflicts.map(NewsPending.conflict) + changes.map(NewsPending.remote)
    }
    /// Used by the button and by recording tests: a choice from another kind cannot dispatch.
    func perform(_ choice: NewsChoice, conflict: (ConflictRecord, ConflictResolution) -> Void, remote: (RemoteChange, RemoteChangeAction) -> Void) {
        guard choices.contains(choice) else { return }
        switch (self, choice) {
        case (.conflict(let record), .conflict(let resolution)): conflict(record, resolution)
        case (.remote(let record), .remote(let action)): remote(record, action)
        default: break
        }
    }
}

extension MovedSyncItem {
    /// Where the file went, or why it stayed. Built at display time so it follows a language switch.
    nonisolated func explanation(platform: String) -> String {
        let place = folder.isEmpty ? tr("nella cartella del corso", "in the course folder") : tr("in “\(folder)”", "to “\(folder)”")
        switch outcome {
        case .moved:
            return tr("Spostato \(place), come su \(platform)", "Moved \(place), as on \(platform)")
        case .keptEdited:
            let location = folder.isEmpty ? tr("nella cartella del corso", "in the course folder") : tr("in “\(folder)”", "in “\(folder)”")
            return tr("Su \(platform) ora è \(location). L’hai modificato: scegli in Novità, sotto Da risolvere, se spostarlo", "Now \(location) on \(platform). You edited it: choose whether to move it under To Resolve in What’s New")
        }
    }
}
