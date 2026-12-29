#if DEBUG
import BeepbarEngine
import SwiftUI
import BeepbarCore
import Foundation

/// Synthetic board values only. --shell-preview --page=news already routes to NewsScreen;
/// actions in that mode are inert, including Finder, refresh and resolution callbacks.
@MainActor enum NewsSample {
    static var previewing = false
    static var isActive: Bool { previewing || ProcessInfo.processInfo.arguments.contains("--shell-preview") }
    private static let epoch = PreviewClock.now
    private static func at(_ hour: Int, _ minute: Int, daysAgo: Int = 0) -> Date {
        let calendar = PreviewClock.calendar
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: epoch) ?? epoch
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }
    /// Same board hues as HomeSample.boardHues: NAML violet, AMSC blue, PC lagoon, NMPDE magenta.
    static var links: [ShellCourseLink] {
        zip(ShellPreview.courses.prefix(4), [1, 0, 8, 2]).map { course, hue in
            ShellCourseLink(id: course.id, abbreviation: [101: "NAML", 102: "AMSC", 103: "PC", 104: "NMPDE"][course.id] ?? "",
                            name: course.displayName, hueIndex: hue)
        }
    }
    static var summary: SyncCompletionSummary {
        SyncCompletionSummary(completedAt: at(10, 42), added: 5, updated: 1, unchanged: 140,
                              preservedLocal: 1, conflicts: 1, failures: 0)
    }
    static var items: [NewsItem] {
        func file(_ id: String, _ course: Int64, _ name: String, _ folder: String, _ hour: Int, _ minute: Int,
                  yesterday: Bool = false, updated: Bool = false) -> NewsItem {
            let item = SyncedItem(id: id, name: name, kind: updated ? .updated : .added)
            let row = ActivityTableRow(row: ActivityRow(id: id, content: .file(item)), courseName: folder, folder: folder)
            return NewsItem(id: id, courseID: course, title: name, subtitle: folder, date: at(hour, minute, daysAgo: yesterday ? 1 : 0), activity: row)
        }
        func lesson(_ id: String, _ course: Int64, _ title: String, _ subtitle: String) -> NewsItem {
            NewsItem(id: id, courseID: course, title: title, subtitle: subtitle, date: at(17, 0, daysAgo: 1), activity: nil, lessonID: id)
        }
        let kept = ActivityTableRow(row: ActivityRow(id: "kept", content: .moved(MovedSyncItem(id: "kept", name: "Lecture 15 - Gradient descent.pdf", folder: "Slide", outcome: .keptEdited))), courseName: "NAML", folder: "Slide")
        return [
            file("l24", 101, "Lecture 24 - Graph neural networks.pdf", "Slide", 9, 58),
            file("ps9", 101, "Problem set 9.pdf", "Problem set", 10, 41),
            file("lab8", 102, "Lab 08 - MPI collectives.pdf", "Laboratori", 9, 30),
            file("l16", 104, "Lecture 16 - Navier-Stokes.pdf", "Slide", 8, 12),
            lesson("rec24", 101, tr("Lezione 24 · Graph neural networks", "Lesson 24 · Graph neural networks"), tr("mar 1 dic · 1 h 36", "Tue 1 Dec · 1 h 36")),
            NewsItem(id: "kept", courseID: 101, title: "Lecture 15 - Gradient descent.pdf",
                subtitle: tr("Su WeBeep è cambiato, ma la tua copia ha delle note: ho tenuto la tua", "It changed on WeBeep, but your copy has notes: yours was kept"),
                date: at(17, 5, daysAgo: 1), activity: kept),
            file("lab7", 101, "Lab 07 - Autodiff.ipynb", tr("Esercitazioni", "Exercises"), 18, 20, yesterday: true),
            file("exam", 101, "Exam 2025-06-16.pdf", tr("Esami · il docente ha caricato una nuova versione", "Exams · the teacher uploaded a new version"), 17, 5, yesterday: true, updated: true),
            lesson("rec20", 102, tr("Lezione 20 · Testing and CI", "Lesson 20 · Testing and CI"), tr("lun 30 nov · 1 h 44", "Mon 30 Nov · 1 h 44")),
            lesson("rec16", 104, tr("Lezione 16 · Navier-Stokes", "Lesson 16 · Navier-Stokes"), tr("lun 30 nov · 1 h 44", "Mon 30 Nov · 1 h 44"))
        ]
    }
    private static let rootID = UUID()
    static var pending: [NewsPending] {
        let specs: [(Int64, String, RemoteChange.Kind, String?)] = [
            (101, "NAML/Esami/Exam rules 2025.pdf", .removed, nil),
            (102, "AMSC/Slide/Lecture 08 - Stencils.pdf", .moved, "AMSC/Archivio/Lecture 08 - Stencils.pdf")
        ]
        return specs.compactMap { course, path, kind, target in
            guard let path = try? RelativePath(path) else { return nil }
            return .remote(RemoteChange(rootID: rootID, courseID: course, remoteID: path.value, kind: kind,
                relativePath: path, targetPath: target.flatMap { try? RelativePath($0) }, localSHA256: "synthetic", isLocallyModified: kind == .moved))
        }
    }
    /// ConflictRecord deliberately has no public initializer. Render its board presentation
    /// without constructing a Core record or making a real resolution available to the harness.
    static var conflictCard: some View {
        ComponentResolutionCard(title: "Homework 3.ipynb", subtitle: tr("NAML · I tuoi file", "NAML · Your files"),
            message: tr("L’hai modificato sul Mac e su WeBeep è arrivata una nuova versione.", "You edited it on your Mac and a new version arrived on WeBeep."), fileExtension: "ipynb", subtitleDot: ColorToken(light: CoursePalette.hues[1].light, dark: CoursePalette.hues[1].dark)) {
                ComponentOption(title: tr("Mantieni la mia", "Keep Mine"), subtitle: tr("La copia sul Mac resta com’è", "The copy on your Mac stays as it is"), recommended: NewsMetrics.recommendedIndex == 0)
                ComponentOption(title: tr("Usa la versione remota", "Use Remote"), subtitle: tr("Sostituisce la copia locale", "Replaces the local copy"), recommended: NewsMetrics.recommendedIndex == 1)
        }
    }
    static func board(dark: Bool) -> some View {
        previewing = true
        return ShellPreview.board(.news).preferredColorScheme(dark ? .dark : .light)
    }
}

#Preview("AppNews") { NewsSample.board(dark: false) }
#Preview("AppNewsDark") { NewsSample.board(dark: true) }
#endif
