import AppKit
import SwiftUI
import Testing
import BeepbarCore
@testable import BeepbarApp

/// Keeps SwiftUI's process-wide accessibility tree enabled across overlapping async tests.
@MainActor enum AssistiveClient {
    private static var users = 0

    static func acquire() {
        if users == 0 { setEnabled(true) }
        users += 1
    }

    static func release() {
        precondition(users > 0)
        users -= 1
        if users == 0 { setEnabled(false) }
    }

    private static func setEnabled(_ enabled: Bool) {
        NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: enabled), with: "AXEnhancedUserInterface")
    }
}

extension ProbeHostedUI {
/// What VoiceOver finds in a Recordings row, read from the real accessibility tree of the hosted
/// cells of one `RecordingRow` (#196). SwiftUI builds that tree only for an assistive client, so the test turns
/// on `AXEnhancedUserInterface` for the app (the switch VoiceOver flips) while it runs and off
/// again afterwards, shared with other tests using the process-global switch. Text is checked in the tests'
/// Italian default, and both languages through `BilingualText`.
@Suite(.serialized) @MainActor struct RecordingRowAccessibilityTests {
    /// The title's tooltip is the full title and the lesson's number (the number has no column of its
    /// own any more; the spec numbers the archive's lessons). Read from the hosted cell's
    /// accessibility help, not only from the pure value. Mutation: tooltip the bare title and
    /// both checks fail; a lesson without a number gets no "#" line.
    @Test func titleHelpCarriesTheLessonNumber() {
        #expect(RecordingRow.titleHelp(title: "Lesson A", number: 3) == "Lesson A\n#3")
        #expect(RecordingRow.titleHelp(title: "Lesson A", number: nil) == "Lesson A")
    }

    /// The bookmark button names the lecture it acts on, in both states and both languages.
    /// Mutation: go back to the bare "Aggiungi alla watchlist" label and both checks fail.
    @Test func bookmarkLabelNamesTheLecture() {
        #expect(RecordingRow.watchlistAccessibilityLabel(isWatchlisted: false, title: "Lesson A")
                == BilingualText("Aggiungi Lesson A alla watchlist", "Add Lesson A to watchlist"))
        #expect(RecordingRow.watchlistAccessibilityLabel(isWatchlisted: true, title: "Lesson A")
                == BilingualText("Rimuovi Lesson A dalla watchlist", "Remove Lesson A from watchlist"))
    }

    /// The course row reads its status as a word before the date line and the length.
    @Test func courseRowValueSaysStatusDateAndLength() {
        var row = CourseLessonRowModel(id: "1", title: "15 · Gradient", subtitle: "Mon 3 Nov", hueIndex: 1, meta: "96 min")
        #expect(row.accessibilityValue.hasSuffix("Mon 3 Nov, 96 min"))
        row.isDone = true
        #expect(row.accessibilityValue.hasPrefix(tr("Fatta", "Done")))
        row.isDone = false; row.progress = 0.4
        #expect(row.accessibilityValue.contains("40%"))
        row.progress = nil; row.isNew = true; row.subtitle = ""
        #expect(row.accessibilityValue == [tr("Nuova", "New"), "96 min"].joined(separator: ", "))
    }

    @Test func organizeStepsAnnounceTheirPosition() {
        #expect(OrganizeStep.choose.announcement.contains("1") && OrganizeStep.done.announcement.contains("4"))
        #expect(OrganizeStep.preview.announcement.contains(tr("Anteprima", "Preview")))
    }

}
}
