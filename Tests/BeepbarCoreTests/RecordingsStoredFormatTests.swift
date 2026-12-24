import Foundation
import Testing
@testable import BeepbarCore

/// What 4.0.x left in the settings, spelled out: a typo in the one place that names it would lose a user's data.
struct RecordingsStoredFormatTests {
    @Test func everyKeyIsThe40xOne() {
        let prefix = "io.github.tvaccari.beepbar."
        let keys = [
            (RecordingsKey.enabled, "recordings-enabled.v1"),
            (RecordingsKey.listingsDeletionPending, "recordings-listing-cache-deletion-pending.v1"),
            (RecordingsKey.sessionDeletionPending, "recordings-session-deletion-pending.v1"),
            (RecordingsKey.sessionDiscarded, "recordings-session-discarded.v1"),
            (RecordingsKey.acknowledged, "recordings-acknowledged.v1"),
            (RecordingsKey.baselined, "recordings-baselined.v1"),
            (RecordingsKey.historyNamespace, "recordings-history-namespace.v2"),
            (RecordingsKey.historyDeletionPending, "study-deletion-pending.v1"),
            (RecordingsKey.resume, "recordings-resume.v1"),
            (RecordingsKey.summaries, "recordings-watch-summary.v1"),
            (RecordingsKey.enhancedAudio, "recordings-enhanced-audio"),
            (RecordingsKey.enhancedAudioKind, "recordings-enhanced-audio-kind"),
            (RecordingsKey.expiryNotice, "recordings-expiry-notice.v1"),
            (RecordingsKey.emailDeclined, "recordings-email-declined.v1"),
            (RecordingsKey.study(7), "recordings-study.v1.7"),
            (RecordingsKey.added(7), "recordings-manual.v1.7"),
        ]
        for (key, stored) in keys { #expect(key == prefix + stored) }
        #expect(RecordingsKey.addedPrefix == prefix + "recordings-manual.v1.")
    }

    @Test func a40xWatchSummaryStillReads() throws {
        let saved = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
          <key>owner</key><integer>42</integer>
          <key>courses</key><dict>
            <key>058167-2026</key><dict>
              <key>done</key><integer>1</integer>
              <key>total</key><integer>5</integer>
              <key>remainingMinutes</key><integer>360</integer>
              <key>unknownDurationCount</key><integer>0</integer>
              <key>newCount</key><integer>3</integer>
              <key>next</key><dict>
                <key>id</key><string>t1</string>
                <key>courseCode</key><string>058167</string>
                <key>academicYear</key><integer>2026</integer>
                <key>title</key><string>Lecture</string>
                <key>duration</key><string>01:30:00</string>
              </dict>
            </dict>
          </dict>
        </dict></plist>
        """.utf8)
        let stored = try PropertyListDecoder().decode(StoredWatchSummaries.self, from: saved)
        #expect(stored.owner == 42)
        let key = try #require(RecmanCourseKey(courseCode: "058167", academicYear: 2026))
        let summary = try #require(stored.summaries[key])
        #expect(summary.done == 1)
        #expect(summary.total == 5)
        #expect(summary.remainingMinutes == 360)
        #expect(summary.unknownDurationCount == 0)
        #expect(summary.newCount == 3)
        #expect(summary.next?.id == "t1")
        #expect(summary.next?.title == "Lecture")
    }
}
