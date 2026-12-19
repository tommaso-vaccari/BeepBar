#if DEBUG
import Foundation
import SwiftUI
import BeepbarCore

/// Tests inject the same fixture state consumed by the command-line harness, without mutating
/// process arguments or global state. The live/Release page has no fixture environment.
private struct CourseMaterialsPreviewStateKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

@MainActor final class QuickLookLayoutProbe {
    var frame: CGRect? { didSet { changed?(frame) } }
    var changed: ((CGRect?) -> Void)?
}

extension EnvironmentValues {
    @Entry var quickLookProbe: QuickLookLayoutProbe? = nil

    var courseMaterialsPreviewState: String? {
        get { self[CourseMaterialsPreviewStateKey.self] }
        set { self[CourseMaterialsPreviewStateKey.self] = newValue }
    }
}

/// Board fixtures only; activated exclusively inside the isolated shell preview. No account,
/// file URLs or sample actions can reach a real file. Course 101 uses HomeSample.boardHues' NAML=1.
@MainActor enum CourseMaterialsSample {
    static let identity = UUID()
    static var isActive: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--ui-preview") && args.contains("--shell-preview") && args.contains("--page=course")
    }
    static var state: String {
        ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--materials-state=") }
            .map { String($0.dropFirst("--materials-state=".count)) } ?? "normal"
    }
    static func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = PreviewClock.calendar.timeZone
        return calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }
    static func source(state: String) -> CourseMaterialsSource {
        func file(_ id: String, _ path: String, _ month: Int, _ day: Int, _ bytes: Int64, _ status: CourseMaterialsFile.State = .synced) -> CourseMaterialsFile {
            CourseMaterialsFile(id: id, path: path, modified: date(month, day), bytes: bytes, state: status)
        }
        var files: [CourseMaterialsFile] = [
            file("l5", "Slide/Lecture 05 - Principal component analysis.pdf", 10, 6, 1_800_000),
            file("l15", "Slide/Lecture 15 - Gradient descent.pdf", 10, 29, 3_100_000, .modified),
            file("l16", "Slide/Lecture 16 - Adam.pdf", 11, 3, 2_200_000),
            file("l22", "Slide/Lecture 22 - Convolutional networks.pdf", 11, 24, 4_000_000),
            file("l23", "Slide/Lecture 23 - Training in practice.pdf", 11, 26, 2_700_000),
            file("l24", "Slide/Lecture 24 - Graph neural networks.pdf", 12, 2, 3_300_000, .new),
            file("lab6", "Esercitazioni/Lab 06 - Gradient descent.ipynb", 10, 30, 420_000),
            file("lab7", "Esercitazioni/Lab 07 - Autodiff.ipynb", 12, 1, 380_000, .new),
            file("p8", "Problem set/Problem set 8.pdf", 11, 24, 310_000, state == "trash" ? .trashed : .synced),
            file("p9", "Problem set/Problem set 9.pdf", 12, 2, 290_000, .new),
            file("exam", "Esami/Exam 2025-06-16.pdf", 12, 1, 1_100_000),
            file("rules", "Esami/Exam rules 2025.pdf", 9, 22, 95_000),
            file("notes", "I tuoi file/Appunti L15.md", 10, 29, 12_000, .personal),
            file("hw3", "I tuoi file/Homework 3.ipynb", 12, 2, 64_000),
            file("excluded7", "Problem set/Problem set 7.pdf", 11, 18, 0, .excluded),
            file("excluded1", "Slide/Lecture 01 - Introduction.pdf", 10, 2, 0, .excluded),
        ]
        files = files.map { entry in
            let clock: (Int, Int)? = switch entry.id {
            case "l24": (9, 58)
            case "lab7": (18, 20)
            case "p9": (10, 41)
            default: nil
            }
            guard let clock else { return entry }
            let day = entry.id == "lab7" ? 1 : 2
            return CourseMaterialsFile(id: entry.id, path: entry.path, modified: date(12, day, clock.0, clock.1), bytes: entry.bytes, state: entry.state)
        }
        if state == "empty" { files = [] }
        return CourseMaterialsSource(files: files, syncedAt: date(12, 2, 10, 42), hueIndex: 1, isPreviewFixture: true, referenceDate: date(12, 2, 10, 43),
                                     identity: identity, resolve: { _ in .missing })
    }
    static var source: CourseMaterialsSource { source(state: state) }
    static func content(state: String) -> CourseMaterialsContent {
        CourseMaterialsContent(source: source(state: state),
                               initialFilter: state == "new" ? .new : state == "mine" ? .mine : .all,
                               initiallyShowsExcluded: state == "excluded",
                               renameExampleID: state == "rename" ? "l23" : nil,
                               contextExampleID: state == "context" ? "l22" : nil,
                               quickLookExample: state == "quicklook", trashExample: state == "trash")
    }
}

#Preview("AppCourse · materials") { CourseMaterialsSample.content(state: "normal").modifier(ComponentMaterialsOverlayHost()) }
#Preview("AppCourseRename") { CourseMaterialsSample.content(state: "rename").modifier(ComponentMaterialsOverlayHost()) }
#Preview("AppCourseCtx") { CourseMaterialsSample.content(state: "context").modifier(ComponentMaterialsOverlayHost()) }
#Preview("AppCourseTrash") { CourseMaterialsSample.content(state: "trash").modifier(ComponentMaterialsOverlayHost()) }
#Preview("AppCourseExcluded") { CourseMaterialsSample.content(state: "excluded").modifier(ComponentMaterialsOverlayHost()).preferredColorScheme(.dark) }
#Preview("AppQuickLook") { CourseMaterialsSample.content(state: "quicklook").modifier(ComponentMaterialsOverlayHost()) }
#Preview("AppQuickLookDark") { CourseMaterialsSample.content(state: "quicklook").modifier(ComponentMaterialsOverlayHost()).preferredColorScheme(.dark) }
#endif
