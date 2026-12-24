import BeepbarCore
import Foundation
import os

/// What RecordingMenu reads of the app.
@MainActor protocol RecordingMenuHost: AnyObject {
    var recordings: RecordingsController { get }
    var recordingsIfCreated: RecordingsController? { get }
    var recordingsOwnerUserID: Int? { get }
    var operationDefaults: UserDefaults { get }
    var selectedSite: MoodleSite { get }
    var enabledCourseIDs: Set<Int64> { get }
    var courses: [RemoteCourseSummary] { get }
    var watchSummaries: [RecmanCourseKey: CourseWatchSummary] { get }
#if DEBUG
    var showRecordingsPageForTesting: (@MainActor (Int64?) -> Void)? { get }
#endif
    func showRecordingsWindow()
}

/// The menu's recordings lines and what a click on one does.
@MainActor final class RecordingMenu {
    private unowned let host: any RecordingMenuHost

    init(host: any RecordingMenuHost) {
        self.host = host
    }

    /// The most recordings lines the menu shows: past ten courses the menu would outgrow its
    /// purpose (a glance), and the window has them all.
    nonisolated static let maxRecordingMenuLines = 10

    /// The menu's recordings lines: the synced courses (`enabledIDs`) in sidebar order (`courses`,
    /// as the Recordings page lists them) that have an archive key and a known summary, named as
    /// the Recordings page names them, at most `maxRecordingMenuLines`.
    /// - A course with no known summary is left out, never shown as "0/0" (nothing before a page
    ///   has loaded it once); so is one with `total == 0` (see `RecordingWatchProgress.menuLine`).
    /// - Two WeBeep courses with the same archive key (two sections of one course) show the same
    ///   recordings and the same summary: one line, the first course's. The Recordings page
    ///   (`RecordingsPresentation.syncedCourses`) still lists both rows, so either can be opened;
    ///   the menu is a glance, where the same numbers twice would read as two courses. The
    ///   difference between page and menu is intentional.
    /// - A line is clickable (has a `target` and a "Riproduci: «…»" hint) only when its summary
    ///   has a `next` lecture that `RecordingsController.validatedNext` accepts and the account
    ///   (`owner`) is known; otherwise it stays grey (every lecture done, nothing known to play,
    ///   or a stored `next` that couldn't be played anyway). The click re-checks all of it
    ///   (`menuPlayRecording`): the line only tells the student what a click would do.
    /// - The line's name is the course's renamed local folder (`folders`), else its name without
    ///   the part in parentheses at the end (`RecmanCourseSidebar.menuName`).
    nonisolated static func recordingMenuLines(courses: [RemoteCourseSummary], enabledIDs: Set<Int64>, summaries: [RecmanCourseKey: CourseWatchSummary], owner: Int?, folders: [Int64: String] = [:]) -> [RecordingMenuEntry] {
        guard !summaries.isEmpty, !enabledIDs.isEmpty else { return [] }
        var lines: [RecordingMenuEntry] = []
        var shown: Set<RecmanCourseKey> = []
        for course in courses where enabledIDs.contains(course.id) {
            guard let key = RecmanCourseKey(course: course), let summary = summaries[key], summary.total > 0,
                  shown.insert(key).inserted else { continue }
            let name = RecmanCourseSidebar.menuName(courseName: RecordingsPresentation.courseName(course), courseDisplayName: course.displayName, courseID: course.id, localFolderName: folders[course.id])
            let text = RecordingWatchProgress.menuLine(courseName: name, summary)
            if let owner, let next = summary.next, RecordingsController.validatedNext(next, for: key) {
                lines.append(RecordingMenuEntry(
                    text: text,
                    hint: recordingMenuHint(title: RecordingsPresentation.title(next)),
                    target: RecordingMenuTarget(owner: owner, courseID: course.id, key: key)
                ))
            } else {
                lines.append(RecordingMenuEntry(text: text, hint: nil, target: nil))
            }
            if lines.count == maxRecordingMenuLines { break }
        }
        return lines
    }

    /// The tooltip of a clickable recordings line: "Riproduci: «title»" / "Play: “title”". The
    /// archive's title can carry line breaks and runs of spaces, which a one-line tooltip would
    /// show as gaps or extra lines, so every run of whitespace becomes one space; an empty title
    /// (nothing left after that) gives just "Riproduci" / "Play" rather than empty quotes.
    nonisolated static func recordingMenuHint(title: String) -> BilingualText {
        let clean = title.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !clean.isEmpty else { return BilingualText("Riproduci", "Play") }
        return BilingualText("Riproduci: «\(clean)»", "Play: “\(clean)”")
    }

    /// The recordings section's header and lines in `language`. Takes the language explicitly
    /// (the app passes `AppLanguage.current`) so tests can check both without switching the
    /// process-global language; resolved at every snapshot refresh, never cached, so
    /// `setLanguage(_:)` rebuilds it (title and tooltip alike; the target has no text).
    nonisolated static func recordingMenuSection(_ lines: [RecordingMenuEntry], language: AppLanguage) -> (title: String, lines: [RecordingMenuLine]) {
        let pick = { (text: BilingualText) in language == .italian ? text.italian : text.english }
        return (pick(BilingualText("Registrazioni", "Recordings")), lines.map {
            RecordingMenuLine(title: pick($0.text), toolTip: $0.hint.map(pick), target: $0.target)
        })
    }

    /// A click on a course's recordings line, delivered on the main actor by
    /// `StatusItemController.dispatchRecordingClick` (after its `Task { @MainActor in … }` hop).
    /// Plays the course's current next lecture through the Play button's path, without opening
    /// the window. The click is a stale snapshot (the menu may have been drawn before a sign-out,
    /// an account change, a turn-off, a deselection or a checkpoint), so everything is re-checked
    /// here (`menuPlayRecording`); a click that no longer applies does nothing and, in particular,
    /// never creates the Recordings controller. Only an accepted click uses `recordings` (lazy:
    /// an explicit user action). When the controller can't play without the window (Recordings
    /// off for it, the Polimi session needs a sign-in), the course's Recordings page opens,
    /// where the usual message or "Accedi con Polimi" shows.
    func playNextRecording(_ target: RecordingMenuTarget) {
        let switchOn = host.recordingsIfCreated?.isEnabled ?? RecordingsController.isSwitchedOn(in: host.operationDefaults)
        guard let recording = Self.menuPlayRecording(target: target, owner: host.recordingsOwnerUserID, isPolimi: host.selectedSite.university == .polimi,
                                                     switchOn: switchOn, enabledIDs: host.enabledCourseIDs, summaries: host.watchSummaries) else {
            BeepbarLog.lifecycle.notice("Menu recording click ignored: no longer applies")
            return
        }
        BeepbarLog.lifecycle.notice("Menu recording click: playing the course's next lecture")
        if !startMenuPlay(recording, owner: target.owner, courseID: target.courseID) {
            showRecordingsCourse(target.courseID)
        }
    }

    /// The lecture a menu click on `target` may play, or nil when the click no longer applies:
    /// - another account than the one the line was drawn for (`owner`), or none;
    /// - not Polimi, or Recordings switched off;
    /// - the course no longer synced;
    /// - no known next lecture for the key (all done since, or a reset);
    /// - a stored next that fails `RecordingsController.validatedNext`: it was read back from
    ///   UserDefaults and is untrusted (another course or year, a foreign link).
    /// Pure, so each rejection is tested without a controller or a window.
    nonisolated static func menuPlayRecording(target: RecordingMenuTarget, owner: Int?, isPolimi: Bool, switchOn: Bool,
                                              enabledIDs: Set<Int64>, summaries: [RecmanCourseKey: CourseWatchSummary]) -> RecmanRecording? {
        guard let owner, owner == target.owner, isPolimi, switchOn, enabledIDs.contains(target.courseID),
              let next = summaries[target.key]?.next, RecordingsController.validatedNext(next, for: target.key) else { return nil }
        return next
    }

    /// The single call into the Recordings controller's menu Play, so the controller's signature
    /// can change in one place. `owner` is the account the click was made for; the controller
    /// ignores (true, nothing happens) a click whose owner isn't its own resume owner, and
    /// answers false when it can't play without the window (off, sign-in needed or running, an
    /// invalid stored next): the caller then shows the course's page.
    private func startMenuPlay(_ recording: RecmanRecording, owner: Int, courseID: Int64) -> Bool {
        host.recordings.playFromMenu(recording, owner: owner, courseID: courseID)
    }

    /// Opens BeepBar on the Recordings page of WeBeep course `courseID`: the page a menu Play
    /// needs when it can't go on without the window (sign-in, a lecture that can't be opened).
    private func showRecordingsCourse(_ courseID: Int64) {
        host.recordings.selectDestination(.course(courseID))
#if DEBUG
        if let show = host.showRecordingsPageForTesting { show(courseID); return }
#endif
        host.showRecordingsWindow()
    }

    /// `onMenuPlayNeedsPage` hands over an archive key: the synced course with that key that the
    /// menu showed (the first in sidebar order, as `recordingMenuLines` picks it), else any course
    /// with it; with none (the course left the list meanwhile) the Recordings page opens as it was.
    func showRecordingsCourse(for key: RecmanCourseKey) {
        let matching = host.courses.filter { RecmanCourseKey(course: $0) == key }
        if let course = matching.first(where: { host.enabledCourseIDs.contains($0.id) }) ?? matching.first {
            showRecordingsCourse(course.id)
            return
        }
#if DEBUG
        if let show = host.showRecordingsPageForTesting { show(nil); return }
#endif
        host.showRecordingsWindow()
    }
}
