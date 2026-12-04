import SwiftUI
import BeepbarCore

/// The rules of what the Recordings page shows, kept out of the views so tests can pin them.
/// The list rules live in Core (`RecmanPresentation`, `RecmanCourseSidebar`), where the page's
/// cached derivations use them (#100); these forward to them, so the page and its tests can never
/// disagree with what the cache derives.
enum RecordingsPresentation {
    typealias WeekSection = RecmanPresentation.WeekSection

    static func syncedCourses(_ courses: [RemoteCourseSummary], enabledIDs: Set<Int64>) -> [RemoteCourseSummary] {
        RecmanCourseSidebar(.init(courses: courses, enabledIDs: enabledIDs)).courses
    }

    static func selectedCourse(_ courses: [RemoteCourseSummary], selectedID: Int64?) -> RemoteCourseSummary? {
        RecmanCourseSidebar(.init(courses: courses, enabledIDs: Set(courses.map(\.id)))).selectedCourse(id: selectedID)
    }

    /// A sheet belongs to the account that opened it and may only name a still-selected course.
    nonisolated static func canSubmitManualLesson(owner: Int?, currentOwner: Int?, courseID: Int64?, availableIDs: Set<Int64>) -> Bool {
        guard let owner, owner == currentOwner else { return false }
        return courseID.map { availableIDs.contains($0) } ?? true
    }

    /// A cached course snapshot can repeat an ID; the first entry owns the picker option.
    static func manualPickerCourses(_ courses: [RemoteCourseSummary]) -> [RemoteCourseSummary] {
        var seen = Set<Int64>()
        return courses.filter { seen.insert($0.id).inserted }
    }

    /// Full names retain code and year; identical names also need a stable course ID.
    static func manualCourseLabels(_ courses: [RemoteCourseSummary]) -> [Int64: String] {
        let unique = manualPickerCourses(courses)
        let names = unique.map { course in
            let name = course.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? course.shortName : name
        }
        let counts = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)
        return zip(unique, names).reduce(into: [Int64: String]()) { result, pair in
            let (course, name) = pair
            result[course.id] = counts[name, default: 0] > 1 ? "\(name) (ID \(course.id))" : name
        }
    }

    /// Hide recognized archive identifiers without changing the course's wording or acronyms.
    static func courseName(_ course: RemoteCourseSummary) -> String {
        RecmanCourseSidebar.courseName(course)
    }

    /// Weeks start on Monday, as Polimi's timetable does, whatever the Mac's region says.
    static func calendar(timeZone: TimeZone = .current) -> Calendar {
        RecmanPresentation.calendar(timeZone: timeZone)
    }

    /// The minutes in Recman's duration ("97 min"); the parser accepts no other shape. Delegates to
    /// Core so the row, the course header and the hours-left estimate read the same number.
    static func minutes(_ duration: String) -> Int? {
        RecmanRecording.minutes(inDuration: duration)
    }

    static func durationText(minutes: Int) -> String { RecmanPresentation.durationText(minutes: minutes) }

    static func weekSections(_ recordings: [RecmanRecording], now: Date, calendar: Calendar, locale: Locale) -> [WeekSection] {
        RecmanPresentation.weekSections(recordings, now: now, calendar: calendar, locale: locale)
    }

    static func weekRange(from start: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        RecmanPresentation.weekRange(from: start, now: now, calendar: calendar, locale: locale)
    }

    static func numbers(_ recordings: [RecmanRecording]) -> [String: Int] { RecmanPresentation.numbers(recordings) }

    static func title(_ recording: RecmanRecording) -> String { RecmanPresentation.title(recording) }

    static func matches(_ recording: RecmanRecording, query: String) -> Bool { RecmanPresentation.matches(recording, query: query) }

    /// The sidebar row's title: the course name, or the renamed local folder plus the part in
    /// parentheses at the end of the WeBeep name (usually the teacher).
    /// See `RecmanCourseSidebar.sidebarName`.
    static func sidebarName(courseName: String, courseDisplayName: String, courseID: Int64 = 0, localFolderName: String?) -> String {
        RecmanCourseSidebar.sidebarName(courseName: courseName, courseDisplayName: courseDisplayName, courseID: courseID, localFolderName: localFolderName)
    }

    /// "3 da guardare" / "3 to watch": the lectures of a course not done yet, said in words at
    /// the end of the sidebar row's subtitle. Nil when there is nothing to say: an unknown
    /// summary (the listing was never loaded, another account) claims nothing; a course with
    /// none (0/0) or all done says nothing. `next` is not used: it is nil for old saved data that
    /// still has counts.
    ///
    /// Words, not a marker: the row had an orange dot for this beside the blue count of new
    /// lectures, and two dots of two colours read as clutter whose meaning had to be guessed
    /// (2026-11-09). The only badge left on a row is the count of new lectures.
    ///
    /// `linked`: the counts of the course's lessons added by link (`ManualWebexLessons.summaries`),
    /// said together with the archive's, since they are lessons of the same course. They are
    /// known whatever the archive's state, so they count even before its listing has loaded.
    static func lecturesToWatchText(summary: CourseWatchSummary?, linked: CourseWatchSummary? = nil) -> BilingualText? {
        let left = lecturesToWatchCount(summary: summary, linked: linked)
        guard left > 0 else { return nil }
        return BilingualText("\(left) da guardare", "\(left) to watch")
    }

    /// The lectures still to watch, archive and linked lessons together: the count behind
    /// `lecturesToWatchText` and the badge of a course in the window's sidebar (0 hides it).
    nonisolated static func lecturesToWatchCount(summary: CourseWatchSummary?, linked: CourseWatchSummary? = nil) -> Int {
        let combined = linked.map { summary?.including($0) ?? $0 } ?? summary
        guard let summary = combined, summary.done < summary.total else { return 0 }
        return summary.total - summary.done
    }

    /// "1 registrazione" / "3 registrazioni": the course's recording count, in the sidebar
    /// subtitle and the course header. Both languages agree in number (#195).
    static func recordingCount(_ count: Int) -> BilingualText {
        BilingualText(italianCount(count, "registrazione", "registrazioni"), englishCount(count, "recording", "recordings"))
    }

    /// Whether the page shows its two panes (sidebar and course or Watchlist) rather than the
    /// full-page sign-in. Without a session the saved Watchlist is still worth showing; with
    /// none, there is nothing to show but the invitation to sign in. The course pane is on screen
    /// only in the two panes, which is what makes a course "open" for #238.
    nonisolated static func showsBrowser(access: RecordingsAccess, hasBookmarks: Bool) -> Bool {
        switch access {
        case .ready: true
        case .signingIn, .needsSignIn: hasBookmarks
        case .off: false
        }
    }

    /// What the course pane shows below its header and toolbar (#237). Every case draws
    /// something that fills the pane: an empty pane let the header float to mid-height.
    enum CourseContent: Equatable {
        /// The listing: its rows, "no recordings yet" or no search match.
        case list
        /// Asked, or about to be asked (the page enqueues on its next turn, or the saved
        /// session is still being read).
        case loading
        /// No Polimi session and no list kept in memory: nothing can be loaded until sign-in.
        case signIn
        /// The sign-in is running.
        case signingIn
        /// Signed in, but the last request failed with nothing to show; its banner says why.
        case unavailable
    }

    /// Chooses `CourseContent`. A list in memory always wins, signed in or not: its saved rows
    /// are useful content even when they can't be refreshed.
    nonisolated static func courseContent(hasList: Bool, isLoading: Bool, hasProblem: Bool, access: RecordingsAccess) -> CourseContent {
        if hasList { return .list }
        if isLoading { return .loading }
        switch access {
        case .off, .needsSignIn: return .signIn
        case .signingIn: return .signingIn
        case .ready: return hasProblem ? .unavailable : .loading
        }
    }

    /// One action of a recording's right-click menu (the table has no per-row button). The menu is
    /// built from `menuEntries(for:)`, so every surface offers the same things (#286).
    enum RecordingMenuItem: Hashable, Sendable {
        case openInBrowser, copyLink, addToWatchlist, removeFromWatchlist
        /// Linked lessons only; always behind a confirmation (`DeleteLessonConfirmation`).
        case deleteLesson
    }

    struct RecordingMenuEntry: Equatable, Sendable {
        let item: RecordingMenuItem
        let title: BilingualText
        let enabled: Bool
        var isDestructive: Bool { item == .deleteLesson }
    }

    /// The items a recording's menus offer, in order, with whether each can be used now.
    ///
    /// - An archive lesson: open in the browser, copy the link, then the watchlist toggle.
    /// - A lesson added by link also offers "Delete lesson…". Its bookmark can be toggled
    ///   if the lesson can be reached from a course.
    /// - `canUseLinks`: a Polimi session is ready (and the bookmark's archive entry still exists);
    ///   `canEdit`: the account is known and the study state writable.
    nonisolated static func menuEntries(for recording: RecmanRecording, isWatchlisted: Bool, canEdit: Bool, canUseLinks: Bool, canToggleLinkedBookmark: Bool = false) -> [RecordingMenuEntry] {
        var entries = [
            RecordingMenuEntry(item: .openInBrowser, title: BilingualText("Apri nel browser", "Open in browser"), enabled: canUseLinks),
            RecordingMenuEntry(item: .copyLink, title: BilingualText("Copia link", "Copy link"), enabled: canUseLinks),
        ]
        let isManual = ManualWebexLesson.isManual(recording)
        if !isManual || canToggleLinkedBookmark {
            if isWatchlisted {
                entries.append(RecordingMenuEntry(item: .removeFromWatchlist, title: BilingualText("Rimuovi dalla watchlist", "Remove from watchlist"), enabled: canEdit))
            } else {
                entries.append(RecordingMenuEntry(item: .addToWatchlist, title: BilingualText("Aggiungi alla watchlist", "Add to watchlist"), enabled: canEdit))
            }
        }
        if isManual {
            entries.append(RecordingMenuEntry(item: .deleteLesson, title: BilingualText("Elimina lezione…", "Delete lesson…"), enabled: canEdit))
        }
        return entries
    }

    /// What fills the archive's place in a course (the rows aside): its own state, or a note.
    enum ArchivePart: Equatable, Sendable {
        /// Archive rows to list.
        case rows
        /// The listing is empty.
        case emptyArchive
        /// The search matches nothing in the archive.
        case noSearchResults
        /// The course has no code and year, so there is no archive to ask.
        case noKey
        case loading, signIn, signingIn, unavailable
    }

    /// The archive part of a course from what the page knows. `courseContent` decides among the
    /// listing states; this adds the empty and no-match cases of a listing in memory.
    nonisolated static func archivePart(hasKey: Bool, content: CourseContent, archiveCount: Int, archiveShownCount: Int) -> ArchivePart {
        guard hasKey else { return .noKey }
        switch content {
        case .list: return archiveCount == 0 ? .emptyArchive : (archiveShownCount == 0 ? .noSearchResults : .rows)
        case .loading: return .loading
        case .signIn: return .signIn
        case .signingIn: return .signingIn
        case .unavailable: return .unavailable
        }
    }

    /// How a course pane is composed.
    struct CoursePlan: Equatable, Sendable {
        /// The week sections are present: the archive's recordings and the course's lessons added
        /// by link, in one list by date (#289).
        let showsRows: Bool
        /// A compact note inside the list standing for the archive's state, shown only when
        /// linked lessons are listed (otherwise the archive's own full-size state fills the
        /// pane). Only states the student can act on or wait for: loading, sign in,
        /// unavailable, no key. An empty archive or a search with no archive match is not worth a
        /// note once the lessons are listed with everything else.
        let inlineNote: ArchivePart?
        /// The search matched nothing in the list while a note stands in for the archive: the
        /// list says so, so the pane never looks like the search ignored the lessons.
        var noMatches = false
        /// The archive's full-size state, as before linked lessons existed.
        let fullState: ArchivePart?
    }

    /// One list per course: the archive's recordings and the lessons added by link share the week
    /// sections (#289). Without any linked lessons, nothing changes: the archive's state fills the
    /// pane as it always did. With some, an archive that has no rows to show (empty, loading,
    /// signed out…) leaves the lessons listed, with a compact note for what the archive is doing
    /// (`inlineNote`), so they stay visible and the pane is not covered by a full-size empty state.
    /// `hasManual`: the course has linked lessons at all; `manualShownCount`: those the search
    /// leaves. A search matching nothing anywhere keeps the usual "no results" state.
    nonisolated static func coursePlan(hasManual: Bool, manualShownCount: Int, isSearching: Bool = false, archive: ArchivePart) -> CoursePlan {
        guard hasManual else {
            return CoursePlan(showsRows: archive == .rows, inlineNote: nil, fullState: archive == .rows ? nil : archive)
        }
        if manualShownCount == 0, archive == .noSearchResults {
            return CoursePlan(showsRows: false, inlineNote: nil, fullState: .noSearchResults)
        }
        let showsRows = archive == .rows || manualShownCount > 0
        let note: ArchivePart? = switch archive {
        case .rows, .emptyArchive, .noSearchResults: nil
        case .noKey, .loading, .signIn, .signingIn, .unavailable: archive
        }
        // Only a search can leave the lessons and the archive both without a row while a note
        // stands in; an empty archive with no lessons shown has nothing to say either.
        let noMatches = !showsRows && isSearching
        return CoursePlan(showsRows: showsRows, inlineNote: note, noMatches: noMatches, fullState: nil)
    }

    /// VoiceOver's label of the sidebar badge counting new lectures: "1 nuova" / "3 nuove" (#195).
    static func newCountLabel(_ count: Int) -> BilingualText {
        BilingualText(italianCount(count, "nuova", "nuove"), "\(count) new")
    }

    // MARK: Watch progress

    /// What one row shows of its watch progress, as plain values: the row compares it with `==`,
    /// so a ~30 s tick of the playing lecture (`RecordingsWatchProgressModel.live`) runs the body
    /// of that lecture's row only, never every row (principle 6).
    ///
    /// `known == false` means the store's state is not loaded for this recording (a Watchlist row
    /// offline, signed out or still loading): the store may well say "done", so the row shows no
    /// bar and no checkbox rather than claiming 0 % or "not done". All other fields are zero then,
    /// so changes the row can't show don't re-render it either.
    struct WatchRow: Equatable, Sendable {
        /// The stored state of this recording is known (see `RecordingsWatchProgressModel.known`).
        let known: Bool
        /// Furthest point reached, in 0...1, live session included.
        let fraction: Double
        let completed: Bool
        /// A tick or un-tick of this recording is being saved.
        let pending: Bool
        /// The student can tick lectures now (`RecordingsController.canEditProgress`).
        let canEdit: Bool

        static let unknown = WatchRow(known: false, fraction: 0, completed: false, pending: false, canEdit: false)

        // The row's view reads only the fields below (never `known`, `completed` or `pending`
        // directly), so every visible decision is pinned by `RecordingRowProgressTests`.

        /// The checkbox is ticked: the committed state only, never the value being saved, so a
        /// failed save can't leave a box that lies (no optimistic flip while `pending`).
        var isOn: Bool { completed }

        /// The checkbox is drawn: only when the stored state is known. An empty box for an
        /// unknown row would say "not done" for a lecture the store may say is done. Hidden rows
        /// keep their slot (opacity), so the layout doesn't jump when the listing loads.
        var checkboxVisible: Bool { known }

        /// The checkbox is hidden from VoiceOver, for the same reason it is hidden on screen.
        var checkboxAccessibilityHidden: Bool { !known }

        /// The checkbox accepts a click: known, editable, and no save of it in flight.
        var checkboxEnabled: Bool { known && canEdit && !pending }

        /// The bar's value, nil when there is no bar (unknown state). Full once done, whatever the
        /// furthest point: ticking a lecture attended in person completes it at 0 %.
        var barValue: Double? {
            guard known else { return nil }
            return completed ? 1 : Self.clamped(fraction)
        }

        /// The "done" styling: green bar and a check mark after it.
        var showsDoneStyle: Bool { known && completed }

        /// The bar's colour: green once done, the accent colour otherwise.
        var barTint: Color { showsDoneStyle ? .green : .accentColor }

        /// The whole percent shown for a lecture that is not done: rounded down and never above
        /// 99, so the row never claims 100 % before the lecture is done (a lecture played to the
        /// very end but still open, or un-ticked after being watched, reads 99 %). Rounding down
        /// also keeps 0.4 % from reading as 1 %. The tiny epsilon absorbs binary representation
        /// error before flooring: 0.29 × 100 is 28.999999999999996 in `Double` and must read 29.
        var percent: Int { min(99, Int((Self.clamped(fraction) * 100 + 1e-9).rounded(.down))) }

        /// VoiceOver's value for the bar: "Fatta"/"Done" once done, otherwise "N% visto"/"N%
        /// watched". Both languages, so tests can check each without switching the app language.
        var accessibilityValue: BilingualText {
            completed ? BilingualText("Visto", "Watched") : BilingualText("\(percent)% visto", "\(percent)% watched")
        }

        private static func clamped(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
    }

    /// A copy of what `RecordingsWatchProgressModel` publishes, taken once per update by
    /// `WatchProgressReader` and handed to the list as a value.
    ///
    /// Why a value and not the model: a `List`'s rows are built lazily, outside the reader's body,
    /// and SwiftUI rebuilds them only when the row-building closure's captured values change. With
    /// the model captured (a reference that never changes) a tick re-ran the reader and left every
    /// row as it was, bar included; with these values captured, the closure changes with the model.
    /// The dictionaries are copy-on-write, so taking the copy costs nothing per row. Deliberately
    /// not `Equatable`: comparing it would walk every entry.
    struct WatchValues {
        let entries: [String: RecordingWatchEntry]
        let live: [String: Double]
        let pending: Set<String>
        let pendingCourses: Set<RecmanCourseKey>
        let known: Set<String>
        /// Each loaded course's summary, live position included: the course header's line.
        let summaries: [RecmanCourseKey: CourseWatchSummary]
        /// `RecordingsController.canEditProgress` when the reader was built (see
        /// `WatchProgressReader.init` on why a stale value is harmless).
        let canEdit: Bool
        /// `RecordingsWatchProgressModel.stateRevision` when the copy was taken.
        let stateRevision: Int

        @MainActor init(_ model: RecordingsWatchProgressModel, canEdit: Bool) {
            entries = model.entries
            live = model.live
            pending = model.pending
            pendingCourses = model.pendingCourses
            known = model.known
            summaries = model.summaries
            stateRevision = model.stateRevision
            self.canEdit = canEdit
        }

        /// The row values of `recording`: `.unknown` when its stored state isn't known, whatever
        /// is in memory for it; otherwise the rules of `RecordingsWatchProgressModel`'s accessors
        /// (`fraction(for:)`: the further of stored and live).
        func row(for recording: RecmanRecording) -> WatchRow {
            let identity = RecordingsStudyState.identity(recording)
            guard known.contains(identity) else { return .unknown }
            let entry = entries[identity] ?? .untouched
            return WatchRow(known: true, fraction: max(entry.furthest, live[identity] ?? 0), completed: entry.isCompleted,
                            pending: pending.contains(identity) || RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear).map(pendingCourses.contains) == true, canEdit: canEdit)
        }

        /// Uses the whole loaded listing, never search results; unknown or pending entries
        /// cannot authorize a bulk change. The label follows committed entries only. A course
        /// with a bulk save in flight is covered through `row(for:)`, which counts every row of a
        /// `pendingCourses` course as pending, also rows a refresh added meanwhile.
        /// One `row(for:)` per recording: the page asks through `BulkActionCache`, never on each
        /// publication (#209).
        func bulkAction(for key: RecmanCourseKey, recordings: [RecmanRecording]?) -> BulkAction {
            guard let recordings, !recordings.isEmpty else { return BulkAction(allDone: false, enabled: false) }
            var allDone = true
            var enabled = canEdit
            for recording in recordings {
                let value = row(for: recording)
                allDone = allDone && value.known && value.completed
                enabled = enabled && value.checkboxEnabled
            }
            return BulkAction(allDone: allDone, enabled: enabled)
        }

        /// The course header's summary line: `base` ("2026/27 · 30 registrazioni · 36 h"), then
        /// the progress line of `key` when there is one (`watchSummaryText`).
        /// `linked`: the course's lessons added by link, counted with the archive's (#289), only
        /// once the archive's own summary is known: before its listing loads, "0 of 3 done"
        /// would claim an archive of nothing.
        func headerLine(_ base: String, for key: RecmanCourseKey, linked: CourseWatchSummary? = nil) -> String {
            guard let archive = summaries[key], let watched = RecordingsPresentation.watchSummaryText(linked.map(archive.including) ?? archive) else { return base }
            return "\(base) · \(watched.text)"
        }
    }

    /// The course toolbar's bulk button, scanned again only when something it reads changed.
    ///
    /// Why: the button sits in a `WatchProgressReader`, whose closure runs on every publication
    /// of the progress model, a playing lecture's ~30 s tick included, and `bulkAction` visits
    /// every recording of the listing. Scanning on each run made the tick's cost proportional to
    /// the listing (and a bulk save of N lectures cost N scans of N rows), against principle 6
    /// and `WatchProgressReader`'s flat-cost design (#209). The scan's inputs are the model's
    /// committed state (tracked by `stateRevision`, which a tick doesn't change), `canEdit` and
    /// the listing.
    ///
    /// While the course's own bulk save runs (`pendingCourses`), every commit of it changes the
    /// entries, but the button stays disabled whatever they say (every row is pending): the
    /// label of the last scan is kept, without a scan, until the save ends; the save's end
    /// changes `pendingCourses` and so rescans, and the label follows the saved state again.
    ///
    /// A class, held in the page's `@State` and filled during `body` like `DerivedValueCache`:
    /// a cache, not state SwiftUI observes. One per course page, on the main actor.
    @MainActor final class BulkActionCache {
        /// How many times the listing was scanned, so tests can prove that a tick costs none.
        private(set) var scans = 0
        private var stored: (key: RecmanCourseKey, revision: Int, canEdit: Bool, recordings: [RecmanRecording], action: BulkAction)?

        func action(for key: RecmanCourseKey, recordings: [RecmanRecording]?, values: WatchValues) -> BulkAction {
            guard let recordings, !recordings.isEmpty else { return BulkAction(allDone: false, enabled: false) }
            if let stored, stored.key == key, stored.recordings == recordings {
                // Keep the caller's array, so the next comparison hits the shared-storage fast
                // path instead of comparing a refetched listing element by element each time.
                self.stored?.recordings = recordings
                if values.pendingCourses.contains(key) { return BulkAction(allDone: stored.action.allDone, enabled: false) }
                if stored.revision == values.stateRevision, stored.canEdit == values.canEdit { return stored.action }
            }
            scans += 1
            #if DEBUG
            RecordingsPageProbes.bulkScan?(recordings.count)
            #endif
            let action = values.bulkAction(for: key, recordings: recordings)
            stored = (key, values.stateRevision, values.canEdit, recordings, action)
            return action
        }
    }

    struct BulkAction: Equatable {
        let allDone: Bool
        let enabled: Bool
        /// Covers every lesson of the course, linked ones included (#289).
        var label: BilingualText {
            allDone ? BilingualText("Segna tutte come non viste", "Mark all as unseen") :
                BilingualText("Segna tutte come completate", "Mark all as completed")
        }
    }

    /// The course header's progress line, "12/30 fatte · ~14 h rimanenti" / "12/30 done · ~14 h
    /// left", or nil when there is nothing to say: the summary is unknown (listing not loaded,
    /// account unknown) or the course has no recordings, which never reads "0/0". The time left
    /// comes from Core (`remainingTimeText`) so it rounds exactly like the menu bar; it is left
    /// out when nothing is left to watch.
    static func watchSummaryText(_ summary: CourseWatchSummary?) -> BilingualText? {
        guard let summary, summary.total > 0 else { return nil }
        let count = "\(summary.done)/\(summary.total)"
        guard let left = RecordingWatchProgress.remainingTimeText(minutes: summary.remainingMinutes), summary.done < summary.total else {
            return BilingualText("\(count) fatte", "\(count) done")
        }
        return BilingualText("\(count) fatte · \(left) rimanenti", "\(count) done · \(left) left")
    }
}

/// Registrazioni: the chosen course's (or the Watchlist's) recordings, grouped by week, newest
/// first. The choice is made in the window's sidebar (`ShellSidebar`), which writes it through
/// `RecordingsController.selectDestination`; this page shows only the detail. A double click, Return or the play button opens the Webex
/// player in the default browser.
///
/// The page drives `RecordingsController`'s lifetime: it reports appearing and disappearing, and
/// asks for its courses; the controller decides what actually needs a request.
struct RecordingsPage: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    /// The sidebar derived from the synced courses (#100). The page observes every publication of
    /// both controllers (a spinner, a row opening, a bookmark), and each archive key costs two
    /// regular expressions per course name and each display name two more: they are worked out
    /// again only when the course list or the courses chosen for syncing change. The course shown
    /// on the right is not part of the key: picking it is a lookup in the result. A cache, not
    /// view state: filling it during `body` changes nothing SwiftUI observes.
    @State private var sidebarCache = DerivedValueCache<RecmanCourseSidebar.Inputs, RecmanCourseSidebar>()

    /// Every use in one `body` after the first is an equality check of the inputs. For arrays the
    /// controllers republish unchanged it is a storage comparison; equal content in new storage
    /// is compared once, after which the cache holds the new array.
    private var model: RecmanCourseSidebar {
        sidebarCache.value(for: .init(courses: authentication.courses, enabledIDs: authentication.enabledCourseIDs, folders: authentication.courseFolders), compute: RecmanCourseSidebar.init)
    }

    static func initialWindowTitle(authentication: WeBeepAuthenticationController) -> String {
        let model = RecmanCourseSidebar(.init(courses: authentication.courses, enabledIDs: authentication.enabledCourseIDs))
        let stored = authentication.recordings.study.destination
        if case .watchlist = stored { return tr("Watchlist", "Watchlist") }
        let id: Int64?
        if case .course(let courseID) = stored { id = courseID } else { id = nil }
        return model.selectedCourse(id: id).map(RecordingsPresentation.courseName) ?? tr("Watchlist", "Watchlist")
    }

    private var keys: [RecmanCourseKey] { model.keys }

    private var selectedCourseID: Int64? {
        if case .course(let id) = recordings.study.destination { return id }
        return nil
    }

    private var destination: RecordingsDestination {
        RecordingsPresentation.resolvedDestination(stored: recordings.study.destination, resolvedCourseID: selectedCourse?.id)
    }

    private var selectedCourse: RemoteCourseSummary? {
        model.selectedCourse(id: selectedCourseID)
    }

    /// The selected course's archive entry, nil when its name carries no code and year.
    private var selectedEntry: RecmanCourseSidebar.Entry? {
        guard let selectedCourse else { return nil }
        return model.searchable.first { $0.course.id == selectedCourse.id }
    }

    var body: some View {
#if DEBUG
        let _ = UIBodyProbe.hit?("RecordingsPage")
#endif
        Group {
            if showsBrowser {
                browser
            } else {
                signIn.navigationTitle(
                    destination == .watchlist ? tr("Watchlist", "Watchlist") :
                        selectedCourse.map(RecordingsPresentation.courseName) ?? tr("Watchlist", "Watchlist")
                )
            }
        }
        .onAppear {
            authentication.seedWatchSummariesIfNeeded()
            recordings.pageAppeared()
            refresh()
        }
        .onDisappear { recordings.pageDisappeared() }
        .onChange(of: keys) { refresh() }
        .onChange(of: destination) { refresh() }
        // The course becomes open (#238) when the panes replace the sign-in screen, and stops
        // being open when the sign-in screen replaces them.
        .onChange(of: showsBrowser) { refresh() }
        .onChange(of: recordings.study.bookmarks.map(\.id)) { refresh() }
    }

    private func refresh(force: Bool = false) {
        let savedKeys = recordings.study.bookmarks.compactMap { RecmanCourseKey(courseCode: $0.recording.courseCode, academicYear: $0.recording.academicYear) }
        let requested = destination == .watchlist ? Array(Set(keys + savedKeys)).sorted { ($0.academicYear, $0.courseCode) < ($1.academicYear, $1.courseCode) } : keys
        recordings.refresh(requested, selected: destination == .watchlist ? nil : selectedEntry?.key, force: force, showing: showsBrowser)
    }

    private var showsBrowser: Bool {
        RecordingsPresentation.showsBrowser(access: recordings.access, hasBookmarks: !recordings.study.bookmarks.isEmpty || !recordings.manualLessons.lessons.isEmpty)
    }

    // MARK: Sign-in

    /// The full-page invitation: nothing is saved and there is no session. A centered
    /// `ContentUnavailableView`, with the failures (the saved-data problem, the sign-in's own) as
    /// slim banners above it.
    private var signIn: some View {
        VStack(spacing: 0) {
            if let problem = recordings.studyProblem {
                RecordingsBanner(text: problem.text)
            }
            if case .needsSignIn(let problem?) = recordings.access {
                RecordingsBanner(text: problem.message, systemImage: "wifi.exclamationmark")
            }
            ContentUnavailableView {
                Label(tr("Registrazioni delle lezioni", "Lecture recordings"), systemImage: "play.rectangle.fill")
            } description: {
                Text(tr("Trova le registrazioni dei corsi che sincronizzi, cerca una lezione e riproducila in BeepBar. Accedi con Polimi per iniziare. Se non ti serve questa funzione, disattiva Registrazioni in Impostazioni.",
                        "Find recordings for the courses you sync, search for a lecture and play it in BeepBar. Sign in with Polimi to get started. If you don't need this feature, turn off Recordings in Settings."))
            } actions: {
                if recordings.access == .signingIn {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(tr("Accesso in corso… Se si apre la finestra del Politecnico, completa l'accesso lì.", "Signing in… If Polimi's window opens, finish signing in there."))
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                } else {
                    Button(tr("Accedi con Polimi", "Sign in with Polimi")) { recordings.signIn() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Two panes

    /// The detail with its slim banners above: the sign-in strip (a saved Watchlist without a
    /// session) and the saved-data problem. The listing's own problems sit in each pane.
    private var browser: some View {
        VStack(spacing: 0) {
            if recordings.access != .ready {
                RecordingsBanner(text: tr("La watchlist è salvata. Accedi con Polimi per riprodurre e aggiornare le lezioni.", "Your watchlist is saved. Sign in with Polimi to play and refresh lessons."),
                                 systemImage: "person.badge.key", tint: .secondary) {
                    if recordings.access == .signingIn { ProgressView().controlSize(.small) }
                    else { Button(tr("Accedi con Polimi", "Sign in with Polimi")) { recordings.signIn() } }
                }
                if case .needsSignIn(let problem?) = recordings.access {
                    RecordingsBanner(text: problem.message, systemImage: "wifi.exclamationmark")
                }
            }
            if let problem = recordings.studyProblem {
                RecordingsBanner(text: problem.text)
            }
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var detail: some View {
        if destination == .watchlist {
            WatchlistRecordings(recordings: recordings, courses: model.courses, currentCourses: { model.courses }) { refresh(force: true) }
        } else if let course = selectedCourse {
            CourseRecordings(name: selectedEntry?.name ?? RecordingsPresentation.courseName(course), courseID: course.id,
                             key: selectedEntry?.key, recordings: recordings, currentCourses: { model.courses }) {
                refresh(force: true)
            }
            .id(course.id)
        }
    }
}

/// The right pane: one course's recordings, searchable, grouped by week.
struct CourseRecordings: View {
    private func playLecture(_ recording: RecmanRecording) {
        if let openLecture { openLecture(recording, courseID) }
        else { recordings.play(recording) }
    }

    @Environment(\.openLecture) private var openLecture
    let name: String
    let courseID: Int64
    let key: RecmanCourseKey?
    @ObservedObject var recordings: RecordingsController
    var currentCourses: () -> [RemoteCourseSummary] = { [] }
    let refresh: () -> Void
    @State private var addingLesson = false
    @State private var addingOwner: Int?
    @ShellSearchQuery private var query
    @State private var selection: String?
    /// The Date column's sort: newest first until the student clicks the header. Only its
    /// direction is used (`RecordingsPresentation.courseTableSections`), and it is part of the
    /// layout cache's key, so changing it re-orders once, never on a progress tick.
    @State private var sortOrder = [KeyPathComparator(\RecmanRecording.recordedAt, order: .reverse)]
    /// The linked lesson whose deletion waits for the student's confirmation (#286).
    @State private var deleting: RecmanRecording?
    /// The pane's rows and week sections (#100). The pane observes the whole controller, so its
    /// `body` runs again when a spinner flips, a row starts opening or another course's listing
    /// arrives; the search and the grouping by week (a calendar lookup per recording) are redone
    /// only when the listing, the search, the language, the time zone or the day changes.
    /// `RecmanCourseListDerivation.Inputs` says why each is there.
    @State private var derivation = DerivedValueCache<RecmanCourseListDerivation.Inputs, RecmanCourseListDerivation>()
    /// Lesson numbers and total minutes, which depend on the listing alone: typing in the search
    /// doesn't sort the whole list again.
    @State private var summaryCache = DerivedValueCache<[RecmanRecording], RecmanCourseListSummary>()
    /// The bulk button's last scan, so a progress tick doesn't scan the listing (#209).
    @State private var bulkCache = RecordingsPresentation.BulkActionCache()
    /// The table's sections with their headers written ("Week of 16 November", "2 recordings ·
    /// 3 h 31 min"), in the Date column's order. Redone only when the derivation's inputs or the
    /// sort direction change: a calendar lookup and a date format per week must not run on a tick.
    @State private var layoutCache = DerivedValueCache<TableLayoutInputs, [RecordingsTableSection<RecmanRecording>]>()

    private struct TableLayoutInputs: Equatable {
        let list: RecmanCourseListDerivation.Inputs
        let ascending: Bool
    }

    private var listing: RecordingsListing? { key.flatMap { recordings.listing(for: $0) } }
    private var manual: [RecmanRecording] { recordings.manualLessons.recordings(courseID: courseID) }

    /// The course's list as the student sees it: the archive's recordings and the lessons added
    /// by link, together (#289). The archive's own array when there are no linked lessons, so
    /// a course without any keeps the cheap shared-storage comparisons of the caches below.
    private func combined(_ archive: [RecmanRecording]) -> [RecmanRecording] {
        manual.isEmpty ? archive : archive + manual
    }

    private func derivationInputs(_ list: [RecmanRecording]) -> RecmanCourseListDerivation.Inputs {
        .init(recordings: list, query: query, language: AppLanguage.current, timeZone: .current, now: Date())
    }

    private func summary(_ list: [RecmanRecording]) -> RecmanCourseListSummary {
        summaryCache.value(for: list, compute: RecmanCourseListSummary.init)
    }

    var body: some View {
#if DEBUG
        let _ = UIBodyProbe.hit?("CourseRecordings")
#endif
        // Resolve the listing summary outside the progress reader. A playback tick only joins
        // it with the current watch progress.
        let summary = summary
        let linked = recordings.manualLessons.summaries()[courseID]
        let pageContent = pageContent
        WatchProgressReader(recordings: recordings) { progress in
            let line = key.map { progress.headerLine(summary, for: $0, linked: linked) } ?? summary
#if DEBUG
            let _ = RecordingsPageProbes.header?(line)
#endif
            pageContent.navigationSubtitle(line)
        }
        .navigationTitle(name)
        // In the page, not the window toolbar: the shell's toolbar is the window's only one
        // (`PageActionBar`, issue #337).
        .pageActions {
            addLessonButton
            refreshButton
            if let key {
                bulkMenu(key)
            }
        }
        .modifier(ToolbarSearch(text: $query, prompt: tr("Cerca lezioni", "Search lessons"), isShown: !_query.isShared))
#if DEBUG
        .onAppear { RecordingsPageProbes.beginCourseManualLesson = beginManualLesson }
        .onDisappear { RecordingsPageProbes.beginCourseManualLesson = nil }
#endif
        .sheet(isPresented: $addingLesson) {
            AddWebexLessonSheet(courses: [], fixedCourse: (courseID, name), add: submitManualLesson)
#if DEBUG
                .onAppear { RecordingsPageProbes.submitCourseManualLesson = submitManualLesson }
                .onDisappear { RecordingsPageProbes.submitCourseManualLesson = nil }
#endif
        }
    }

    private var pageContent: some View {
        VStack(spacing: 0) {
            if let problem = listing?.problem {
                RecordingsBanner(text: problem.message, systemImage: "wifi.exclamationmark")
            }
            if let problem = recordings.openingProblem {
                RecordingsBanner(text: problem.message, systemImage: "play.slash")
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func beginManualLesson() {
        addingOwner = recordings.manualLessonOwner
        addingLesson = true
    }

    private func submitManualLesson(link: String, title: String, courseID _: Int64?) -> Result<Void, RecordingsController.ManualLessonFailure> {
        let current = currentCourses()
        guard RecordingsPresentation.canSubmitManualLesson(owner: addingOwner, currentOwner: recordings.manualLessonOwner,
                                                            courseID: courseID, availableIDs: Set(current.map(\.id))),
              let course = current.first(where: { $0.id == courseID }) else { return .failure(.notEditable) }
        let result = recordings.addManualLesson(link: link, title: title, courseName: RecordingsPresentation.courseName(course), courseID: courseID)
        if case .success = result { query = "" }
        return result.map { _ in () }
    }

    private var addLessonButton: some View {
        Button(action: beginManualLesson) { Image(systemName: "plus") }
            .help(tr("Aggiungi una lezione con un link Webex", "Add a lesson with a Webex link"))
            .accessibilityLabel(tr("Aggiungi una lezione con un link Webex", "Add a lesson with a Webex link"))
            .disabled(!recordings.canAddManualLesson)
    }

    private var refreshButton: some View {
        let isLoading = listing?.isLoading == true
        let help = tr("Aggiorna le registrazioni", "Refresh the recordings")
        let updated = listing?.updatedAt.map { tr("Aggiornato \($0.relativeText)", "Updated \($0.relativeText)") }
        return Button(action: refresh) {
            ZStack {
                ProgressView().controlSize(.small).opacity(isLoading ? 1 : 0)
                Image(systemName: "arrow.clockwise").opacity(isLoading ? 0 : 1)
            }
        }
        .disabled(key == nil || isLoading || recordings.access != .ready)
        .help(updated.map { help + "\n" + $0 } ?? help)
        .accessibilityLabel(tr("Aggiorna registrazioni", "Refresh recordings"))
    }

    private func bulkMenu(_ key: RecmanCourseKey) -> some View {
        // Capture the combined list once so progress ticks compare the same storage (#209).
        let bulkRecordings = listing?.recordings.map(combined)
        return WatchProgressReader(recordings: recordings) { progress in
            let action = bulkCache.action(for: key, recordings: bulkRecordings, values: progress)
            Menu {
                Button(action.label.text) { recordings.toggleAllDone(key, courseID: courseID) }
                    .disabled(!action.enabled)
            } label: {
                Image(systemName: "ellipsis")
                    .accessibilityLabel(tr("Altre azioni", "More actions"))
            }
            .menuIndicator(.hidden)
            .help(tr("Altre azioni", "More actions"))
        }
    }

    private var summary: String {
        let year = key?.academicYearLabel ?? ""
        guard let list = listing?.recordings else {
            let lessons = manual
            if listing?.isLoading == true {
                // Loading: the lessons already known are counted beside the archive's state.
                let count = lessons.isEmpty ? nil : RecordingsPresentation.recordingCount(lessons.count).text
                return [year, count, tr("caricamento…", "loading…")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            }
            // No archive list (no key, signed out, unavailable): the linked lessons still count.
            guard !lessons.isEmpty else { return year }
            let minutes = lessons.compactMap { RecordingsPresentation.minutes($0.duration) }.reduce(0, +)
            var parts = [year, RecordingsPresentation.recordingCount(lessons.count).text].filter { !$0.isEmpty }
            if minutes > 0 { parts.append(RecordingsPresentation.durationText(minutes: minutes)) }
            return parts.joined(separator: " · ")
        }
        // Linked lessons are lessons of the course like the archive's: counted and summed with it.
        let minutes = summary(list).totalMinutes + manual.compactMap { RecordingsPresentation.minutes($0.duration) }.reduce(0, +)
        var parts = [year, RecordingsPresentation.recordingCount(list.count + manual.count).text].filter { !$0.isEmpty }
        if minutes > 0 { parts.append(RecordingsPresentation.durationText(minutes: minutes)) }
        return parts.joined(separator: " · ")
    }

    private var content: some View {
        // One list: the archive's recordings and the linked lessons by week (#289). Derived and
        // cached once (`derivedList`); `RecordingsPresentation.coursePlan` decides what the pane
        // shows.
        let archiveList = listing?.recordings ?? []
        let manual = manual
        let inputs = derivationInputs(manual.isEmpty ? archiveList : archiveList + manual)
        let model = derivation.value(for: inputs, compute: RecmanCourseListDerivation.init)
        let manualShown = manual.isEmpty ? 0 : model.shown.reduce(0) { $0 + (ManualWebexLesson.isManual($1) ? 1 : 0) }
        let part = RecordingsPresentation.archivePart(
            hasKey: key != nil,
            content: RecordingsPresentation.courseContent(hasList: listing?.recordings != nil, isLoading: listing?.isLoading == true,
                                                          hasProblem: listing?.problem != nil, access: recordings.access),
            archiveCount: archiveList.count, archiveShownCount: model.shown.count - manualShown)
        let plan = RecordingsPresentation.coursePlan(hasManual: !manual.isEmpty, manualShownCount: manualShown, isSearching: !query.isEmpty, archive: part)
        return Group {
            if let full = plan.fullState {
                fullState(full)
            } else {
                VStack(spacing: 0) {
                    if let note = plan.inlineNote { archiveBanner(note) }
                    if plan.noMatches {
                        RecordingsNoMatches(query: query)
                    } else {
                        // Numbers are the archive's lesson order: linked lessons have none.
                        recordingTable(model: model, inputs: inputs, numbers: plan.showsRows ? summary(archiveList).numbers : [:])
                    }
                }
            }
        }
        .deleteLessonConfirmation($deleting) { recordings.deleteManualLesson($0) }
    }

    /// The archive's state filling the pane: what a course without linked lessons shows.
    @ViewBuilder private func fullState(_ part: RecordingsPresentation.ArchivePart) -> some View {
        switch part {
        case .rows:
            EmptyView()
        case .noKey:
            ContentUnavailableView {
                Label(name, systemImage: "questionmark.folder")
            } description: {
                Text(tr("Il nome del corso su WeBeep non riporta codice e anno accademico, quindi BeepBar non sa quali registrazioni cercare.",
                        "The course's name on WeBeep doesn't carry its code and academic year, so BeepBar can't tell which recordings to look for."))
            }
        case .emptyArchive:
            ContentUnavailableView {
                Label(tr("Ancora nessuna registrazione", "No recordings yet"), systemImage: "video.slash")
            } description: {
                Text(tr("Quando ne viene pubblicata una, la trovi qui.", "When one is published, you'll find it here."))
            }
        case .noSearchResults:
            RecordingsNoMatches(query: query)
        case .loading:
            ContentUnavailableView {
                ProgressView().controlSize(.large)
                    .accessibilityLabel(tr("Caricamento", "Loading"))
            } description: {
                Text(tr("Cerco le registrazioni nell'archivio del Politecnico…", "Looking for recordings in Polimi's archive…"))
            }
        case .signIn, .signingIn:
            ContentUnavailableView {
                Label(tr("Accedi con Polimi per vedere le lezioni", "Sign in with Polimi to see the lessons"), systemImage: "person.badge.key")
            } description: {
                Text(tr("BeepBar non ha ancora un elenco di questo corso.", "BeepBar doesn't have this course's list yet."))
            } actions: {
                if recordings.access == .signingIn {
                    ProgressView().controlSize(.small)
                } else {
                    Button(tr("Accedi con Polimi", "Sign in with Polimi")) { recordings.signIn() }
                        .buttonStyle(.borderedProminent)
                }
            }
        case .unavailable:
            ContentUnavailableView {
                Label(tr("Elenco non disponibile", "List unavailable"), systemImage: "wifi.exclamationmark")
            } description: {
                Text(tr("Riprova con il pulsante di aggiornamento.", "Try again with the refresh button."))
            }
        }
    }

    /// The archive's state as a slim banner above the linked lessons, which keep the pane. The
    /// sign-in stays reachable here as in the full-size state.
    @ViewBuilder private func archiveBanner(_ part: RecordingsPresentation.ArchivePart) -> some View {
        switch part {
        case .rows:
            EmptyView()
        case .emptyArchive:
            RecordingsBanner(text: tr("Nessuna registrazione in archivio", "No archived recordings"), systemImage: "video.slash", tint: .secondary)
        case .noSearchResults:
            RecordingsBanner(text: tr("Nessun risultato in archivio", "No archive results"), systemImage: "magnifyingglass", tint: .secondary)
        case .noKey:
            RecordingsBanner(text: tr("Il nome del corso su WeBeep non riporta codice e anno accademico: BeepBar non può cercare registrazioni in archivio.",
                                      "The course's name on WeBeep doesn't carry its code and academic year, so BeepBar can't look for archived recordings."),
                             systemImage: "questionmark.folder", tint: .secondary)
        case .loading:
            RecordingsBanner(text: tr("Cerco le registrazioni nell'archivio del Politecnico…", "Looking for recordings in Polimi's archive…"),
                             systemImage: "film", tint: .secondary) { ProgressView().controlSize(.small) }
        case .signIn, .signingIn:
            RecordingsBanner(text: tr("Accedi con Polimi per vedere le lezioni in archivio.", "Sign in with Polimi to see the archived lessons."),
                             systemImage: "person.badge.key", tint: .secondary) {
                if recordings.access == .signingIn {
                    ProgressView().controlSize(.small)
                } else {
                    Button(tr("Accedi con Polimi", "Sign in with Polimi")) { recordings.signIn() }
                }
            }
        case .unavailable:
            RecordingsBanner(text: tr("Elenco dell'archivio non disponibile. Riprova con il pulsante di aggiornamento.",
                                      "The archive's list is unavailable. Try again with the refresh button."),
                             systemImage: "wifi.exclamationmark", tint: .secondary)
        }
    }

    /// The one handler behind the row's right-click menu (`RecordingsPresentation.menuEntries`). Deleting only asks: `deleteLessonConfirmation` runs it.
    private func perform(_ item: RecordingsPresentation.RecordingMenuItem, on recording: RecmanRecording) {
        switch item {
        case .openInBrowser: recordings.openInBrowser(recording)
        case .copyLink: recordings.copyLink(recording)
        case .addToWatchlist, .removeFromWatchlist: recordings.toggleWatchlist(recording, courseName: name)
        case .deleteLesson: deleting = recording
        }
    }

    private func courseRow(_ recording: RecmanRecording, number: Int?, watchlisted: Set<String>, selected: String?, progress: RecordingsPresentation.WatchValues) -> RecordingRow {
        RecordingRow(
            recording: recording,
            number: number,
            isNew: recordings.isNew(recording),
            isOpening: recordings.openingRecordingID == recording.id,
            isWatchlisted: watchlisted.contains(RecordingsStudyState.identity(recording)),
            canEdit: recordings.canEditStudy,
            canPlay: recordings.access == .ready,
            canUseLinks: recordings.access == .ready,
            canToggleLinkedBookmark: true,
            isSelected: selected == recording.id,
            watchlistCourseName: name,
            watch: progress.row(for: recording),
            actions: RecordingRow.Actions(
                toggleWatchlist: { recordings.toggleWatchlist(recording, courseName: name) },
                play: { playLecture(recording) },
                setDone: { recordings.setDone(recording, $0) },
                openInBrowser: { recordings.openInBrowser(recording) },
                copyLink: { recordings.copyLink(recording) },
                requestDelete: { deleting = recording }
            )
        )
    }

    private func recordingTable(model: RecmanCourseListDerivation, inputs: RecmanCourseListDerivation.Inputs, numbers: [String: Int]) -> some View {
        let ascending = sortOrder.first?.order == .forward
        let zone = TimeZone(identifier: inputs.timeZoneIdentifier) ?? .current
        let sections = layoutCache.value(for: TableLayoutInputs(list: inputs, ascending: ascending)) { layout in
            #if DEBUG
            let _ = RecordingsPageProbes.layout?(model.sections.reduce(0) { $0 + $1.recordings.count })
            #endif
            return RecordingsPresentation.courseTableSections(model.sections, ascending: layout.ascending, now: layout.list.day, calendar: RecmanPresentation.calendar(timeZone: zone))
        }
        let firstID = sections.first?.rows.first?.id
        let context = RecordingsTableContext(timeZone: zone)
        // Read here, in this view's body, not inside the row closure below: the Table runs that
        // closure from another view's body, which this @State would not invalidate, and the
        // selected row's Play glyph would stay stale. A selection is a user action (a tick is not
        // one), and only the two rows whose `isSelected` changed re-render.
        let selected = selection
        // One set per `body` instead of a scan of every bookmark for every row.
        let watchlisted = Set(recordings.study.bookmarks.map(\.id) + recordings.manualLessons.lessons.compactMap {
            $0.isWatchlisted && $0.courseID == courseID ? RecordingsStudyState.identity($0.recording) : nil
        })
        // Sections, sorting, filtering and numbering stay here (this view doesn't observe the
        // progress model); a tick re-runs only the reader's closure below, see `WatchProgressReader`.
        return WatchProgressReader(recordings: recordings) { progress in
            RecordingsTableView(
                sections: sections, showsCourse: false,
                memo: RecordingRowMemo { courseRow($0, number: numbers[$0.id], watchlisted: watchlisted, selected: selected, progress: progress) },
                firstID: firstID, context: context, selection: $selection, sortOrder: $sortOrder)
        }
        // Double click and Return open the player, the way Finder opens a file. The modifier
        // sits on the reader, not on the table inside it; SwiftUI still hands it to the table
        // (`courseListMenuAndPrimaryActionReachTheList` drives the real AppKit table, #198).
        .contextMenu(forSelectionType: String.self) { ids in
            if let recording = ids.first.flatMap({ model.byID[$0] }) {
                // Really the browser: Play (double click, Return, the Title cell's button) is
                // BeepBar's own player since #148, and this item is the way around it.
                RecordingMenuItems(
                    entries: RecordingsPresentation.menuEntries(for: recording, isWatchlisted: watchlisted.contains(RecordingsStudyState.identity(recording)),
                                                                canEdit: recordings.canEditStudy, canUseLinks: recordings.access == .ready,
                                                                canToggleLinkedBookmark: true),
                    perform: { perform($0, on: recording) })
            }
        } primaryAction: { ids in
            if let recording = ids.first.flatMap({ model.byID[$0] }) { playLecture(recording) }
        }
    }
}

/// The global queue uses saved snapshots, so choosing what to watch never requires visiting each course.
private struct WatchlistRecordings: View {
    private func playLecture(_ recording: RecmanRecording) {
        if let openLecture { openLecture(recording, nil) }
        else { recordings.play(recording) }
    }

    @Environment(\.openLecture) private var openLecture
    @ObservedObject var recordings: RecordingsController
    let courses: [RemoteCourseSummary]
    let currentCourses: () -> [RemoteCourseSummary]
    let refresh: () -> Void
    @ShellSearchQuery private var query
    @State private var selection: String?
    /// The Date column's sort: newest first until the student clicks the header; only its direction
    /// is used, inside the layout cache's key (see `CourseRecordings.sortOrder`).
    @State private var sortOrder = [KeyPathComparator(\RecordingsStudyState.Bookmark.recordedAt, order: .reverse)]
    /// The table's sections, headers written, in the Date column's order (#100): redone only when
    /// the bookmarks, the courses, the language, the search, the sort direction or collapse state change.
    @State private var layoutCache = DerivedValueCache<LayoutInputs, [RecordingsTableSection<RecordingsStudyState.Bookmark>]>()
    /// The bookmarks matching the search, newest first (#100): filtered and sorted again only when
    /// the bookmarks or the search change, not on every publication of the controller.
    @State private var shownCache = DerivedValueCache<ShownInputs, [RecordingsStudyState.Bookmark]>()

    @State private var addingLesson = false
    @State private var addingOwner: Int?
    /// The linked lesson whose deletion waits for the student's confirmation (#286).
    @State private var deleting: RecmanRecording?

    private struct ShownInputs: Equatable {
        let bookmarks: [RecordingsStudyState.Bookmark]
        let manual: ManualWebexLessons
        let visibleCourseIDs: Set<Int64>
        /// The language the fallback course label was resolved in: a switch must redo it.
        let language: AppLanguage
        let query: String
    }

    private struct LayoutInputs: Equatable {
        let shown: ShownInputs
        let courses: [RemoteCourseSummary]
        let ascending: Bool
        let collapsed: Set<String>
    }

    private func shownInputs(visibleCourseIDs: Set<Int64>) -> ShownInputs {
        ShownInputs(bookmarks: recordings.study.bookmarks, manual: recordings.manualLessons, visibleCourseIDs: visibleCourseIDs, language: AppLanguage.current, query: query)
    }

    private func shown(visibleCourseIDs: Set<Int64>) -> [RecordingsStudyState.Bookmark] {
        let study = recordings.study
        let inputs = shownInputs(visibleCourseIDs: visibleCourseIDs)
        return shownCache.value(for: inputs) {
            study.watchlistEntries(manual: $0.manual, visibleCourseIDs: $0.visibleCourseIDs, fallbackCourseName: tr("Link Webex", "Webex link"), query: $0.query)
        }
    }

    private var listings: [RecordingsListing] {
        let keys = Set(recordings.study.bookmarks.compactMap {
            RecmanCourseKey(courseCode: $0.recording.courseCode, academicYear: $0.recording.academicYear)
        })
        return keys.sorted { ($0.academicYear, $0.courseCode) < ($1.academicYear, $1.courseCode) }
            .compactMap { recordings.listing(for: $0) }
    }

    // `listings` looks up every bookmarked course, and depends on listings the controller updates
    // all the time: worked out once per `body` and passed down, not once per use (#100).
    var body: some View {
#if DEBUG
        let _ = UIBodyProbe.hit?("WatchlistRecordings")
#endif
        let courseIDs = Set(courses.map(\.id))
        let shown = shown(visibleCourseIDs: courseIDs)
        let ascending = sortOrder.first?.order == .forward
        let sections = layoutCache.value(for: LayoutInputs(shown: shownInputs(visibleCourseIDs: courseIDs), courses: courses, ascending: ascending, collapsed: recordings.collapsedWatchlistSections)) { _ in
            let all = RecordingsPresentation.watchlistTableSections(
                RecordingsStudyState.watchlistSections(shown, manual: recordings.manualLessons, courses: courses, fallback: tr("Senza corso", "Unassigned")),
                ascending: ascending)
            return RecordingsPresentation.visibleWatchlistSections(all, collapsed: recordings.collapsedWatchlistSections, query: query)
        }
        let listings = self.listings
        let isLoading = listings.contains { $0.isLoading }
        let toggleableLinkedIDs = Set(recordings.manualLessons.lessons.compactMap { lesson in
            lesson.courseID.flatMap { courseIDs.contains($0) ? lesson.id : nil }
        })
        let context = RecordingsTableContext()
        // Read in this body so a selection re-renders the Play glyph (see the course table).
        let selected = selection
        VStack(spacing: 0) {
            if let problem = listings.compactMap(\.problem).first {
                RecordingsBanner(text: problem.message, systemImage: "wifi.exclamationmark")
            }
            if let problem = recordings.openingProblem {
                RecordingsBanner(text: problem.message, systemImage: "play.slash")
            }
            if shown.isEmpty { empty(visibleCourseIDs: courseIDs).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                // Same split as the course table: only the reader observes the progress model.
                // A bookmark whose course listing isn't loaded is unknown to the model and shows
                // neither bar nor checkbox (`RecordingsPresentation.WatchRow.unknown`).
                WatchProgressReader(recordings: recordings) { progress in
                    RecordingsTableView(
                        sections: sections, showsCourse: true,
                        memo: RecordingRowMemo { watchlistRow($0, toggleableLinkedIDs: toggleableLinkedIDs, selected: selected, progress: progress) },
                        collapsedSections: recordings.collapsedWatchlistSections,
                        toggleSection: { id in
                            if recordings.collapsedWatchlistSections.contains(id) {
                                recordings.collapsedWatchlistSections.remove(id)
                            } else {
                                // Clear selection before hiding the row so Return cannot play it invisibly.
                                let hidden = RecordingsPresentation.visibleWatchlistSections(sections, collapsed: [id], query: "")
                                selection = RecordingsPresentation.visibleSelection(selection, in: hidden)
                                recordings.collapsedWatchlistSections.insert(id)
                            }
                        },
                        isSearching: RecordingsPresentation.isSearching(query),
                        firstID: sections.lazy.flatMap(\.rows).first?.id, context: context, selection: $selection, sortOrder: $sortOrder)
                }
                // On the reader like the course table's; pinned by
                // `watchlistMenuAndPrimaryActionReachTheList` (#198).
                .contextMenu(forSelectionType: String.self) { ids in
                    if let bookmark = sections.lazy.flatMap(\.rows).first(where: { ids.contains($0.id) }) {
                        RecordingMenuItems(
                            entries: RecordingsPresentation.menuEntries(for: bookmark.recording, isWatchlisted: true, canEdit: recordings.canEditStudy,
                                                                        canUseLinks: recordings.access == .ready && !bookmark.unavailable,
                                                                        canToggleLinkedBookmark: toggleableLinkedIDs.contains(bookmark.recording.id)),
                            perform: { perform($0, on: bookmark) })
                    }
                } primaryAction: { ids in
                    if let bookmark = sections.lazy.flatMap(\.rows).first(where: { ids.contains($0.id) }), !bookmark.unavailable {
                        playLecture(bookmark.recording)
                    }
                }
            }
        }
        .onChange(of: query) { _, _ in
            selection = RecordingsPresentation.visibleSelection(selection, in: sections)
        }
        .navigationTitle(tr("Watchlist", "Watchlist"))
        .navigationSubtitle(tr("Le lezioni che hai scelto, da tutti i corsi", "Lessons you picked, from all your courses"))
        // In the page, not the window toolbar (`PageActionBar`, issue #337).
        .pageActions {
            Group {
                Button(action: beginManualLesson) { Image(systemName: "plus") }
                    .help(tr("Aggiungi una lezione con un link Webex", "Add a lesson with a Webex link"))
                    .accessibilityLabel(tr("Aggiungi una lezione con un link Webex", "Add a lesson with a Webex link"))
                    .disabled(!recordings.canAddManualLesson)
                Button(action: refresh) {
                    ZStack {
                        Image(systemName: "arrow.clockwise").opacity(isLoading ? 0 : 1)
                        if isLoading { ProgressView().controlSize(.small) }
                    }
                }
                .help(tr("Aggiorna la watchlist", "Refresh watchlist"))
                .accessibilityLabel(tr("Aggiorna la watchlist", "Refresh watchlist"))
                .disabled(recordings.access != .ready || isLoading)
            }
        }
        .deleteLessonConfirmation($deleting) { recordings.deleteManualLesson($0) }
        .sheet(isPresented: $addingLesson) {
            AddWebexLessonSheet(courses: courses, add: submitManualLesson)
#if DEBUG
                .onAppear { RecordingsPageProbes.submitManualLesson = submitManualLesson }
                .onDisappear { RecordingsPageProbes.submitManualLesson = nil }
#endif
        }
        // Outside `#if DEBUG`: the Watchlist's search is a product feature, only the probes are
        // debug-only (a release build once shipped without it).
        .modifier(ToolbarSearch(text: $query, prompt: tr("Cerca lezioni o corsi", "Search lessons or courses"), isShown: !_query.isShared))
#if DEBUG
        .onAppear { RecordingsPageProbes.beginManualLesson = beginManualLesson }
        .onDisappear { RecordingsPageProbes.beginManualLesson = nil }
#endif
    }

    private func watchlistRow(_ bookmark: RecordingsStudyState.Bookmark, toggleableLinkedIDs: Set<String>, selected: String?, progress: RecordingsPresentation.WatchValues) -> RecordingRow {
        let item = bookmark.recording
        return RecordingRow(
            recording: item, number: nil, isNew: recordings.isNew(item),
            isOpening: recordings.openingRecordingID == item.id,
            isWatchlisted: true,
            canEdit: recordings.canEditStudy, canPlay: recordings.access == .ready && !bookmark.unavailable,
            canUseLinks: recordings.access == .ready && !bookmark.unavailable,
            canToggleLinkedBookmark: toggleableLinkedIDs.contains(item.id),
            courseName: bookmark.courseName, unavailable: bookmark.unavailable,
            isSelected: selected == bookmark.id,
            watchlistCourseName: bookmark.courseName,
            watch: progress.row(for: item),
            actions: RecordingRow.Actions(
                toggleWatchlist: { perform(.removeFromWatchlist, on: bookmark) },
                play: { playLecture(item) },
                setDone: { recordings.setDone(item, $0) },
                openInBrowser: { recordings.openInBrowser(item) },
                copyLink: { recordings.copyLink(item) },
                requestDelete: { deleting = item }
            ))
    }

    /// The handler behind the right-click menu (same
    /// `RecordingsPresentation.menuEntries`). Deleting only asks: `deleteLessonConfirmation` runs it.
    private func perform(_ item: RecordingsPresentation.RecordingMenuItem, on bookmark: RecordingsStudyState.Bookmark) {
        let recording = bookmark.recording
        switch item {
        case .openInBrowser: recordings.openInBrowser(recording)
        case .copyLink: recordings.copyLink(recording)
        case .addToWatchlist, .removeFromWatchlist:
            if ManualWebexLesson.isManual(recording) {
                guard let courseID = recordings.manualLessons.lesson(id: recording.id)?.courseID,
                      currentCourses().contains(where: { $0.id == courseID }) else { return }
            }
            recordings.toggleWatchlist(recording, courseName: bookmark.courseName)
        case .deleteLesson: deleting = recording
        }
    }

    private func beginManualLesson() {
        addingOwner = recordings.manualLessonOwner
        addingLesson = true
    }

    private func submitManualLesson(link: String, title: String, courseID: Int64?) -> Result<Void, RecordingsController.ManualLessonFailure> {
        let current = currentCourses()
        guard RecordingsPresentation.canSubmitManualLesson(owner: addingOwner, currentOwner: recordings.manualLessonOwner,
                                                            courseID: courseID, availableIDs: Set(current.map(\.id))) else { return .failure(.notEditable) }
        let name = current.first { $0.id == courseID }.map(RecordingsPresentation.courseName) ?? ""
        return recordings.addManualLesson(link: link, title: title, courseName: name, courseID: courseID).map { _ in () }
    }

    @ViewBuilder private func empty(visibleCourseIDs: Set<Int64>) -> some View {
        if recordings.watchlistCount(visibleCourseIDs: visibleCourseIDs) == 0 {
            ContentUnavailableView {
                Label(tr("La watchlist è vuota", "Your watchlist is empty"), systemImage: "bookmark")
            } description: {
                Text(tr("Scegli un corso e usa il segnalibro accanto a una lezione per aggiungerla qui, oppure aggiungi una lezione con il suo link Webex (+).", "Choose a course and bookmark a lesson to add it here, or add a lesson by its Webex link (+)."))
            }
        } else {
            RecordingsNoMatches(query: query)
        }
    }
}

/// The form behind the Watchlist's "+": a Webex link, an optional title and course label. Only
/// the link is needed: an untitled lesson is named after Webex's recording at its first Play
/// (`ManualWebexLesson.learn`).
/// `add` saves and answers; the sheet closes only on success, so a refused link stays in the
/// field with the reason under it.
struct AddWebexLessonSheet: View {
    let courses: [RemoteCourseSummary]
    var fixedCourse: (id: Int64, name: String)? = nil
    let add: (_ link: String, _ title: String, _ course: Int64?) -> Result<Void, RecordingsController.ManualLessonFailure>
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var title = ""
    @State private var course: Int64? = nil
    @State private var problem: BilingualText?

    var body: some View {
        let options = RecordingsPresentation.manualPickerCourses(courses)
        let labels = RecordingsPresentation.manualCourseLabels(options)
        return VStack(alignment: .leading, spacing: 14) {
            Text(tr("Aggiungi una lezione Webex", "Add a Webex lesson")).font(.headline)
            Text(tr("Incolla il link della registrazione Webex. Senza titolo, prende quello di Webex e la durata alla prima riproduzione. La lezione resta nella watchlist finché non la rimuovi.", "Paste the Webex recording link. Without a title, it takes Webex's title and length the first time you play it. The lesson stays in your watchlist until you remove it."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField(tr("Link Webex", "Webex link"), text: $link, prompt: Text(verbatim: "https://politecnicomilano.webex.com/…"))
                TextField(tr("Titolo (facoltativo)", "Title (optional)"), text: $title)
                if let fixedCourse {
                    LabeledContent(tr("Corso", "Course"), value: fixedCourse.name)
                } else {
                    Picker(tr("Corso (facoltativo)", "Course (optional)"), selection: $course) {
                        Text(tr("Nessuno", "None")).tag(Int64?.none)
                        ForEach(options, id: \.id) { course in
                            Text(labels[course.id] ?? course.displayName).tag(Optional(course.id))
                        }
                    }
                }
            }
            .formStyle(.columns)
            if let problem {
                Label(problem.text, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(tr("Annulla", "Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Aggiungi", "Add")) {
                    switch add(link, title, fixedCourse?.id ?? course) {
                    case .success: dismiss()
                    case .failure(let failure): problem = failure.message
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onChange(of: link) { problem = nil }
    }
}

/// Observes the watch progress model once for a whole list (or header) and hands its content a
/// copy of the model's values (`RecordingsPresentation.WatchValues`) to build plain row values
/// from.
///
/// Why: a playing lecture's ~30 s tick re-renders every view observing the model. The parent
/// pages observe only the controller and build the list's data (filtering, week sections,
/// numbers) in their own body, which a tick never reaches; the tick re-runs only this reader's
/// closure, `List` builds the visible rows again (the content must capture the values, see
/// `WatchValues`), and `RecordingRow` being `Equatable` keeps SwiftUI from running the body of
/// any row whose values didn't change: in practice the playing lecture's row. Never observe the
/// model in a row (one subscription per row, every row's body on each tick) or in the pages
/// themselves (sections recomputed on each tick).
///
/// Cost per tick, measured on the isolated fixture at 5eb7199 (a temporary counter in
/// `WatchValues.row`, `aTickReRendersOnlyThePlayingRow`, 1000×700 window): 302 `row` calls with
/// 1,000 recordings and 326 with 5,000 (the rows `List` keeps built around the visible ones,
/// nearly flat in the listing's size), and one row body in both. Package G records these numbers
/// with the rest of the delivery evidence. Every reader closure must keep that property: the
/// course toolbar's bulk button, added later, scanned the whole listing on each tick until it
/// went through `RecordingsPresentation.BulkActionCache` (#209; `aTickDoesNotScanTheListing`
/// pins zero scans per tick). Nothing in a reader may visit every recording on a publication.
struct WatchProgressReader<Content: View>: View {
    @ObservedObject var progress: RecordingsWatchProgressModel
    /// `RecordingsController.canEditProgress` when the page built this reader. It can go stale
    /// until the page's next update (it isn't published), and that is harmless: `setDone`
    /// checks the account again and does nothing without one, and the checkbox draws only the
    /// committed value, so a click that was refused leaves the box as it was.
    let canEdit: Bool
    @ViewBuilder let content: (RecordingsPresentation.WatchValues) -> Content

    init(recordings: RecordingsController, @ViewBuilder content: @escaping (RecordingsPresentation.WatchValues) -> Content) {
        progress = recordings.watchProgress
        canEdit = recordings.canEditProgress
        self.content = content
    }

    /// What the content receives; a property so tests can read it without rendering.
    var values: RecordingsPresentation.WatchValues { RecordingsPresentation.WatchValues(progress, canEdit: canEdit) }

    var body: some View { content(values) }
}

#if DEBUG
/// Test seams of the Recordings page, nil (no cost beyond the check) outside tests: each row
/// body hands over the row it draws, and the course subtitle the line it shows, so a hosting test
/// can prove what was presented and how often.
@MainActor enum RecordingsPageProbes {
    static var row: ((RecordingRow) -> Void)?
    static var header: ((String) -> Void)?
    /// The delete dialog was asked for a lesson: its confirm and cancel actions, the same ones the
    /// dialog's buttons run (a test can't click a system dialog).
    static var deleteRequest: ((_ lesson: RecmanRecording, _ confirm: @escaping () -> Void, _ cancel: @escaping () -> Void) -> Void)?
    static var beginCourseManualLesson: (() -> Void)?
    static var submitCourseManualLesson: ((String, String, Int64?) -> Result<Void, RecordingsController.ManualLessonFailure>)?
    static var beginManualLesson: (() -> Void)?
    static var submitManualLesson: ((String, String, Int64?) -> Result<Void, RecordingsController.ManualLessonFailure>)?
    /// A scan of the listing by the course toolbar's bulk button, with the listing's size.
    static var bulkScan: ((Int) -> Void)?
    /// The course table's sections were rebuilt (sorted and grouped into weeks), with the number
    /// of lessons laid out. A progress tick must never fire it.
    static var layout: ((Int) -> Void)?
    /// A date, kind or length text was written for a cell (what it formatted: "date", "kind",
    /// "length"). A progress tick must never fire it: the texts are written when a cell's own
    /// values change, not for every visible row on every render.
    static var format: ((String) -> Void)?
    /// A Recordings table was built (appeared) with this many columns. In a narrow pane only the
    /// five-column one may ever appear, never the seven-column one first.
    static var tableBuilt: ((Int) -> Void)?
    /// A sidebar course row's body: its name and its to-watch badge count.
    static var sidebarRow: ((_ name: String, _ toWatch: String) -> Void)?
}
#endif

/// The items of a recording's menus, built from `RecordingsPresentation.menuEntries` by the row's
/// right-click menus of both pages, so they can't drift apart (#286).
struct RecordingMenuItems: View {
    let entries: [RecordingsPresentation.RecordingMenuEntry]
    let perform: (RecordingsPresentation.RecordingMenuItem) -> Void

    var body: some View {
        ForEach(entries, id: \.item) { entry in
            Button(entry.title.text, role: entry.isDestructive ? .destructive : nil) { perform(entry.item) }
                .disabled(!entry.enabled)
        }
    }
}

/// Asks before a linked lesson is deleted (with its progress, from the course and the Watchlist).
/// `lesson` is set by the menu's "Delete lesson…"; `confirm` runs only on the destructive button.
private struct DeleteLessonConfirmation: ViewModifier {
    @Binding var lesson: RecmanRecording?
    let confirm: (RecmanRecording) -> Void
    /// The title of the last lesson asked about: while the dialog dismisses, `lesson` is already
    /// nil and the title would flash as "Eliminare «»?".
    @State private var lastTitle = ""

    func body(content: Content) -> some View {
        let title = lesson.map(RecordingsPresentation.title) ?? lastTitle
        content
            .onChange(of: lesson) {
                guard let lesson else { return }
                lastTitle = RecordingsPresentation.title(lesson)
                #if DEBUG
                RecordingsPageProbes.deleteRequest?(lesson, { confirm(lesson) }, { self.lesson = nil })
                #endif
            }
            .confirmationDialog(
                tr("Eliminare «\(title)»?", "Delete “\(title)”?"),
                isPresented: Binding(get: { lesson != nil }, set: { if !$0 { lesson = nil } }),
                titleVisibility: .visible, presenting: lesson
            ) { lesson in
                Button(tr("Elimina", "Delete"), role: .destructive) { confirm(lesson) }
                Button(tr("Annulla", "Cancel"), role: .cancel) {}
            } message: { _ in
                Text(tr("La lezione e i suoi progressi vengono rimossi da BeepBar.", "The lesson and its progress are removed from BeepBar."))
            }
    }
}

private extension View {
    func deleteLessonConfirmation(_ lesson: Binding<RecmanRecording?>, confirm: @escaping (RecmanRecording) -> Void) -> some View {
        modifier(DeleteLessonConfirmation(lesson: lesson, confirm: confirm))
    }
}

/// The "no results" placeholder, written with the app's own text so it follows `AppLanguage`
/// (the system's `ContentUnavailableView.search` follows the OS language instead).
struct RecordingsNoMatches: View {
    let query: String

    var body: some View {
        ContentUnavailableView {
            Label(tr("Nessun risultato", "No results"), systemImage: "magnifyingglass")
        } description: {
            Text(tr("Nessuna corrispondenza per \u{201C}\(query)\u{201D}.", "No matches for \u{201C}\(query)\u{201D}."))
        }
    }
}
