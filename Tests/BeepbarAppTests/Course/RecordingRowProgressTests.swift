import AppKit
import Foundation
import SwiftUI
import Testing
import BeepbarCore
@testable import BeepbarApp

extension ProbeHostedUI {
/// The Recordings window's watch progress on each row and in the course header (package E of
/// "recording view tracking"): what a row shows in every state, the percent and VoiceOver text,
/// the header line, and that a playing lecture's tick re-renders only its own row. Text is checked
/// through `BilingualText`, never by switching `AppLanguage.current`. Serialized because the
/// hosting tests share the process-global `RecordingsPageProbes`.
@Suite(.serialized) @MainActor struct RecordingRowProgressTests {
    private typealias WatchRow = RecordingsPresentation.WatchRow

    private func recording(_ id: String) -> RecmanRecording {
        RecmanRecording(id: id, courseCode: "058167", academicYear: 2026, title: "Lesson \(id)",
                        recordedAt: Date(timeIntervalSince1970: 1_791_504_000), kind: "Lezione",
                        duration: "90 min", size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/")!)
    }

    /// A row whose stored state isn't loaded (a Watchlist bookmark offline, signed out, still
    /// loading) shows no bar and accepts no tick, whatever the model holds in memory for it: the
    /// store may say "done", so neither 0 % nor an empty box may be claimed. Once known, an
    /// untouched lecture reads 0 % with a working checkbox. Mutation: drop the `known` guard in
    /// `WatchValues.row` and the unknown row gets a 50 % bar and an enabled box; make `barValue` ignore
    /// `known` and it gets a bar.
    @Test func unknownRowsShowNeitherBarNorCheckbox() {
        let model = RecordingsWatchProgressModel()
        let item = recording("a")
        let identity = RecordingsStudyState.identity(item)
        model.setLive(0.5, for: identity)
        model.setEntry(nil, for: "2026:058167:other")

        let unknown = RecordingsPresentation.WatchValues(model, canEdit: true).row(for: item)
        #expect(unknown == .unknown)
        #expect(unknown.barValue == nil)
        #expect(!unknown.checkboxEnabled)
        #expect(!unknown.checkboxVisible, "an empty box would claim \"not done\"")
        #expect(unknown.checkboxAccessibilityHidden, "VoiceOver must not read a box that isn't shown")
        #expect(!unknown.known)

        // Unknown even when the model holds a done entry it hasn't confirmed as known.
        model.setEntry(RecordingWatchEntry(furthest: 1, completed: .manual), for: "2026:058167:unrelated")
        #expect(RecordingsPresentation.WatchValues(model, canEdit: true).row(for: item) == .unknown)

        model.setLive(nil, for: identity)
        model.setEntries([:], for: [identity])
        let untouched = RecordingsPresentation.WatchValues(model, canEdit: true).row(for: item)
        #expect(untouched.known)
        #expect(untouched.barValue == 0, "a known lecture nobody watched shows an empty bar, not no bar")
        #expect(untouched.percent == 0)
        #expect(!untouched.completed)
        #expect(!untouched.isOn)
        #expect(untouched.checkboxEnabled)
        #expect(untouched.checkboxVisible)
        #expect(!untouched.checkboxAccessibilityHidden)
    }

    /// The bar follows the playing session's position, else the stored one, is full once done
    /// (a lecture ticked as attended at 0 % included), and the checkbox reflects the committed
    /// state only. Mutation: read only `entries` (not `live`) and the 0.42 tick is lost; keep
    /// the further of the two and 0.42 stays at 0.6; drop the `completed` branch of `barValue`
    /// and a manual tick at 0 % shows an empty bar.
    @Test func barFollowsTheLastPositionAndIsFullWhenDone() {
        let model = RecordingsWatchProgressModel()
        let item = recording("b")
        let identity = RecordingsStudyState.identity(item)
        model.setEntries([:], for: [identity])

        model.setLive(0.42, for: identity)
        #expect(RecordingsPresentation.WatchValues(model, canEdit: true).row(for: item).barValue == 0.42)

        model.setEntry(RecordingWatchEntry(furthest: 0.6), for: identity)
        #expect(RecordingsPresentation.WatchValues(model, canEdit: true).row(for: item).barValue == 0.42, "playing behind the stored point")
        model.setLive(nil, for: identity)
        let stored = RecordingsPresentation.WatchValues(model, canEdit: true).row(for: item)
        #expect(stored.barValue == 0.6)
        #expect(stored.percent == 60)
        #expect(!stored.completed)

        model.setLive(nil, for: identity)
        model.setEntry(RecordingWatchEntry(furthest: 0, completed: .manual), for: identity)
        let ticked = RecordingsPresentation.WatchValues(model, canEdit: true).row(for: item)
        #expect(ticked.completed)
        #expect(ticked.barValue == 1, "attended in person: done at 0 % still fills the bar")
    }

    /// The checkbox refuses clicks while its save is in flight and while ticking isn't possible
    /// (Recordings off, account unknown), and works otherwise. Mutation: drop `!pending` from
    /// `checkboxEnabled` and a second click could queue an opposite write behind the first; drop
    /// `canEdit` and a tick with no account would be silently ignored by the controller.
    @Test func checkboxIsDisabledWhilePendingOrNotEditable() {
        let model = RecordingsWatchProgressModel()
        let item = recording("c")
        let identity = RecordingsStudyState.identity(item)
        model.setEntries([identity: RecordingWatchEntry(furthest: 0.3)], for: [identity])
        #expect(RecordingsPresentation.WatchValues(model, canEdit: true).row(for: item).checkboxEnabled)
        #expect(!RecordingsPresentation.WatchValues(model, canEdit: false).row(for: item).checkboxEnabled)

        model.setPending(true, for: identity)
        let pending = RecordingsPresentation.WatchValues(model, canEdit: true).row(for: item)
        #expect(pending.pending)
        #expect(!pending.checkboxEnabled)
        #expect(!pending.isOn, "the box keeps the committed value while the tick is saved")
        #expect(pending.barValue == 0.3)

        // Un-ticking a done lecture: still ticked while the un-tick is saved.
        model.setEntry(RecordingWatchEntry(furthest: 0.3, completed: .manual), for: identity)
        #expect(RecordingsPresentation.WatchValues(model, canEdit: true).row(for: item).isOn)
    }

    /// The checkbox's binding reads the committed value and forwards exactly what the student
    /// clicked. Mutations: an optimistic get (`completed != pending`) flips the box before the
    /// save commits; forwarding `!$0` ticks when the student un-ticks.
    @Test func doneBindingReadsCommittedValueAndForwardsTheClick() {
        var sent: [Bool] = []
        let pendingTick = WatchRow(known: true, fraction: 0.4, completed: false, pending: true, canEdit: true)
        let binding = RecordingRow.doneBinding(watch: pendingTick, setDone: { sent.append($0) })
        #expect(binding.wrappedValue == false, "a pending tick isn't shown before it commits")
        binding.wrappedValue = true
        binding.wrappedValue = false
        #expect(sent == [true, false])
        #expect(binding.wrappedValue == false, "setting doesn't change what the box shows")

        let pendingUntick = WatchRow(known: true, fraction: 0.4, completed: true, pending: true, canEdit: true)
        #expect(RecordingRow.doneBinding(watch: pendingUntick, setDone: { _ in }).wrappedValue == true)
    }

    /// The done styling (green bar, check mark) follows the committed completion only. Mutations:
    /// a tint that is never green, or a check mark on rows that aren't done.
    @Test func doneStylingFollowsCompletion() {
        let done = WatchRow(known: true, fraction: 0, completed: true, pending: false, canEdit: true)
        let partial = WatchRow(known: true, fraction: 0.95, completed: false, pending: false, canEdit: true)
        #expect(done.showsDoneStyle)
        #expect(done.barTint == .green)
        #expect(!partial.showsDoneStyle)
        #expect(partial.barTint == .accentColor)
        #expect(!WatchRow.unknown.showsDoneStyle)
    }

    /// The percent is rounded down and capped at 99 until the lecture is done, so a row never
    /// says 100 % for a lecture that isn't done (played to the very end but still open, or
    /// un-ticked after watching it), and a damaged value can't read as more than 100 % or NaN.
    /// Mutation: round to nearest and 0.996 reads 100 %, 0.005 reads 1 %; drop the cap and 1.0
    /// reads 100 %; drop the epsilon and 0.29 reads 28 % (0.29 × 100 < 29 in `Double`).
    @Test func percentIsFlooredAndNeverClaimsAHundredBeforeDone() {
        func percent(_ fraction: Double) -> Int { WatchRow(known: true, fraction: fraction, completed: false, pending: false, canEdit: true).percent }
        #expect(percent(0) == 0)
        #expect(percent(0.29) == 29)
        #expect(percent(0.57) == 57)
        #expect(percent(0.289_999) == 28)
        #expect(percent(0.005) == 0)
        #expect(percent(0.5) == 50)
        #expect(percent(0.899) == 89)
        #expect(percent(0.9) == 90)
        #expect(percent(0.996) == 99)
        #expect(percent(1) == 99)
        #expect(percent(.nan) == 0)
        #expect(percent(-0.2) == 0)
        #expect(percent(3) == 99)
        #expect(WatchRow(known: true, fraction: .nan, completed: false, pending: false, canEdit: true).barValue == 0)
    }

    /// VoiceOver reads "N% visto"/"N% watched", or "Fatta"/"Done" once done (whatever the
    /// percent), in both languages. Mutation: always read the percent and a lecture ticked at 0 %
    /// is announced as "0% watched".
    @Test func accessibilityValueInBothLanguages() {
        #expect(WatchRow(known: true, fraction: 0.42, completed: false, pending: false, canEdit: true).accessibilityValue
                == BilingualText("42% visto", "42% watched"))
        #expect(WatchRow(known: true, fraction: 0, completed: true, pending: false, canEdit: true).accessibilityValue
                == BilingualText("Visto", "Watched"), "the screen says Watched, so VoiceOver does")
        #expect(WatchRow(known: true, fraction: 1, completed: false, pending: false, canEdit: true).accessibilityValue
                == BilingualText("99% visto", "99% watched"))
    }

    /// The course header's line: "N/M fatte · ~X h rimanenti", only the count when nothing is
    /// left (all done, or only lectures of unknown or zero length), nothing at all for an unknown
    /// summary or an empty course (never "0/0"). Hours round like the menu bar (Core's
    /// `remainingTimeText`). Mutation: drop the `total > 0` guard and an empty course reads
    /// "0/0 fatte"; drop the `done < total` condition and a finished course with a stale minute
    /// count still shows time left.
    @Test func headerLineInBothLanguages() {
        func text(_ done: Int, _ total: Int, _ minutes: Int) -> BilingualText? {
            RecordingsPresentation.watchSummaryText(CourseWatchSummary(done: done, total: total, remainingMinutes: minutes, unknownDurationCount: 0))
        }
        #expect(RecordingsPresentation.watchSummaryText(nil) == nil)
        #expect(text(0, 0, 0) == nil)
        #expect(text(12, 30, 840) == BilingualText("12/30 fatte · ~14 h rimanenti", "12/30 done · ~14 h left"))
        #expect(text(12, 30, 150) == BilingualText("12/30 fatte · ~3 h rimanenti", "12/30 done · ~3 h left"))
        #expect(text(29, 30, 45) == BilingualText("29/30 fatte · ~45 min rimanenti", "29/30 done · ~45 min left"))
        #expect(text(0, 30, 0) == BilingualText("0/30 fatte", "0/30 done"))
        #expect(text(30, 30, 0) == BilingualText("30/30 fatte", "30/30 done"))
        #expect(text(30, 30, 10) == BilingualText("30/30 fatte", "30/30 done"))
    }

    /// Rows compare equal regardless of their actions, and differ when any shown or captured
    /// value differs: what lets SwiftUI skip a row's body safely. A row skipped as equal keeps its
    /// old actions, so a field missing from `==` would leave Play, the bookmark or the checkbox
    /// bound to another lecture (same id in another course or year) or to the old course name.
    /// Mutation: drop any single field from `RecordingRow.==` and its line here fails.
    @Test func rowEqualityIgnoresActionsButNotShownValues() {
        let half = WatchRow(known: true, fraction: 0.5, completed: false, pending: false, canEdit: true)
        struct Fields {
            var recording: RecmanRecording
            var number: Int? = 3
            var isNew = false
            var isOpening = false
            var isWatchlisted = false
            var canEdit = true
            var canPlay = true
            var canUseLinks = false
            var isSelected = false
            var courseName: String? = nil
            var unavailable = false
            var watchlistCourseName = "Analisi"
            var watch: WatchRow
        }
        func row(_ f: Fields, action: @escaping () -> Void = {}) -> RecordingRow {
            RecordingRow(recording: f.recording, number: f.number, isNew: f.isNew, isOpening: f.isOpening, isWatchlisted: f.isWatchlisted,
                         canEdit: f.canEdit, canPlay: f.canPlay, canUseLinks: f.canUseLinks, courseName: f.courseName, unavailable: f.unavailable, isSelected: f.isSelected,
                         watchlistCourseName: f.watchlistCourseName,
                         watch: f.watch, actions: .init(toggleWatchlist: action, play: action, setDone: { _ in }))
        }
        let base = Fields(recording: recording("e"), watch: half)
        #expect(row(base) == row(base, action: { print("other") }), "actions are not compared")

        func differs(_ comment: Comment, _ change: (inout Fields) -> Void) {
            var other = base
            change(&other)
            #expect(row(base) != row(other), comment)
        }
        let original = base.recording
        differs("same id, another course") {
            $0.recording = RecmanRecording(id: original.id, courseCode: "052499", academicYear: original.academicYear, title: original.title, recordedAt: original.recordedAt, kind: original.kind, duration: original.duration, size: original.size, previewURL: original.previewURL)
        }
        differs("same id, another year") {
            $0.recording = RecmanRecording(id: original.id, courseCode: original.courseCode, academicYear: original.academicYear + 1, title: original.title, recordedAt: original.recordedAt, kind: original.kind, duration: original.duration, size: original.size, previewURL: original.previewURL)
        }
        differs("number") { $0.number = 4 }
        differs("isNew") { $0.isNew = true }
        differs("isOpening") { $0.isOpening = true }
        differs("isWatchlisted") { $0.isWatchlisted = true }
        differs("canEdit") { $0.canEdit = false }
        differs("canPlay") { $0.canPlay = false }
        differs("canUseLinks") { $0.canUseLinks = true }
        differs("isSelected") { $0.isSelected = true }
        differs("courseName") { $0.courseName = "Analisi" }
        differs("unavailable") { $0.unavailable = true }
        differs("watchlistCourseName") { $0.watchlistCourseName = "Analisi II" }
        differs("watch fraction") { $0.watch = WatchRow(known: true, fraction: 0.51, completed: false, pending: false, canEdit: true) }
        // The bookmark cell this compared (`RecordingBookmarkCell.==`, which ignored most fields but
        // had to see the captured course name) was removed in c89de24 with the legacy table.
        differs("watch pending") { $0.watch = WatchRow(known: true, fraction: 0.5, completed: false, pending: true, canEdit: true) }
    }

    /// A linked lesson's bookmark slot is a filled, inert bookmark: one click must never delete a
    /// lesson (#286). Mutation: return "trash" or `.toggle` for manual rows and this fails.
    @Test func manualRowsShowAFilledInertBookmark() {
        let archive = recording("archive")
        let manual = ManualWebexLesson(title: "Guest", courseName: "", link: URL(string: "https://politecnicomilano.webex.com/ldr.php?RCID=test")!, addedAt: .now).recording
        #expect(RecordingRow.watchlistSymbol(for: archive, isWatchlisted: true) == "bookmark.fill")
        #expect(RecordingRow.watchlistSymbol(for: archive, isWatchlisted: false) == "bookmark")
        #expect(RecordingRow.watchlistSymbol(for: manual, isWatchlisted: true) == "bookmark.fill")
        #expect(RecordingRow.watchlistSymbol(for: manual, isWatchlisted: false) == "bookmark.fill")
        #expect(RecordingRow.bookmarkSlot(for: archive) == .toggle)
        #expect(RecordingRow.bookmarkSlot(for: manual) == .pinned)
        #expect(RecordingRow.bookmarkSlot(for: manual, canToggleLinkedBookmark: true) == .toggle)
        #expect(RecordingRow.watchlistSymbol(for: manual, isWatchlisted: false, canToggleLinkedBookmark: true) == "bookmark")
    }

    /// The bulk button's cache scans the listing only when something the button reads changed
    /// (#209): never for a playback tick (`live`, `summaries`) or the same listing in new
    /// storage; once for a commit, a change of `canEdit` or another listing; and not for each
    /// commit of the course's own bulk save, during which the button stays disabled with the
    /// label of the last scan, then follows the saved state when the save ends.
    /// Mutations: scan on every call (or bump `stateRevision` from `live`) and the tick checks
    /// fail; drop the bump from `entries` and the commit leaves a stale label; drop the
    /// `pendingCourses` branch and the bulk save scans once per commit; drop `canEdit` from the
    /// comparison and the button stays enabled after editing becomes impossible.
    @Test func bulkButtonScansOnlyWhenItsInputsChange() throws {
        typealias BulkAction = RecordingsPresentation.BulkAction
        let model = RecordingsWatchProgressModel()
        let key = try #require(RecmanCourseKey(courseCode: "058167", academicYear: 2026))
        let list = (0..<3).map { recording("bulk\($0)") }
        let ids = list.map(RecordingsStudyState.identity)
        model.setEntries([:], for: ids)
        let cache = RecordingsPresentation.BulkActionCache()
        func action(_ recordings: [RecmanRecording]? = nil, canEdit: Bool = true) -> BulkAction {
            cache.action(for: key, recordings: recordings ?? list, values: RecordingsPresentation.WatchValues(model, canEdit: canEdit))
        }
        #expect(action() == BulkAction(allDone: false, enabled: true))
        #expect(cache.scans == 1)

        model.setLive(0.4, for: ids[0])
        model.setSummary(CourseWatchSummary(done: 0, total: 3, remainingMinutes: 200, unknownDurationCount: 0), for: key)
        #expect(action() == BulkAction(allDone: false, enabled: true))
        #expect(action(list.map { $0 }) == BulkAction(allDone: false, enabled: true), "same listing, new storage")
        #expect(cache.scans == 1, "a tick or an equal listing scanned the listing")

        for id in ids { model.setEntry(RecordingWatchEntry(furthest: 1, completed: .manual), for: id) }
        #expect(action() == BulkAction(allDone: true, enabled: true), "a commit is shown")
        #expect(cache.scans == 2)
        #expect(action(canEdit: false) == BulkAction(allDone: true, enabled: false))
        #expect(cache.scans == 3)
        #expect(action(Array(list.prefix(2))) == BulkAction(allDone: true, enabled: true))
        #expect(cache.scans == 4, "another listing is scanned")
        _ = action()
        #expect(cache.scans == 5)

        // The bulk un-tick of the whole course: one commit per lecture, no scan for any of them.
        model.setPending(true, for: Set(ids), course: key)
        #expect(action() == BulkAction(allDone: true, enabled: false))
        for id in ids {
            model.setEntry(RecordingWatchEntry(furthest: 1), for: id)
            #expect(action() == BulkAction(allDone: true, enabled: false), "disabled, last label kept while saving")
        }
        #expect(cache.scans == 5, "the bulk save scanned \(cache.scans - 5) time(s)")
        model.setPending(false, for: Set(ids), course: key)
        #expect(action() == BulkAction(allDone: false, enabled: true), "the label follows the saved state after the save")
        #expect(cache.scans == 6)
    }


}
}
