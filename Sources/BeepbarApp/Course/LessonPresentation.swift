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

    /// Whether the course toolbar shows its busy spinner. A refresh behind a list already on
    /// screen is silent: the new rows swap in when they arrive, so a slow or stuck Polimi never
    /// shows as an endless spinner next to rows the student can already use.
    nonisolated static func showsCourseSpinner(isLoading: Bool, hasList: Bool) -> Bool {
        isLoading && !hasList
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
        /// position: ticking a lecture attended in person completes it at 0 %.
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
        /// (`fraction(for:)`: the live position, else the stored one).
        func row(for recording: RecmanRecording) -> WatchRow {
            let identity = RecordingsStudyState.identity(recording)
            guard known.contains(identity) else { return .unknown }
            let entry = entries[identity] ?? .untouched
            return WatchRow(known: true, fraction: RecordingWatchProgress.currentFraction(stored: entry.furthest, live: live[identity]), completed: entry.isCompleted,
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

struct RecordingsSignInPage: View {
    @ObservedObject var recordings: RecordingsController

    var body: some View {
        VStack(spacing: 0) {
            if let problem = recordings.studyProblem {
                RecordingsBanner(text: problem.text)
            }
            if case .needsSignIn(let problem?) = recordings.access {
                RecordingsBanner(text: problem.message.text, systemImage: "wifi.exclamationmark")
            }
            PagePlaceholder {
                Label(tr("Registrazioni delle lezioni", "Lecture recordings"), systemImage: "play.rectangle.fill")
            } description: {
                Text(tr("Trova le registrazioni dei corsi che sincronizzi, cerca una lezione e riproducila in BeepBar. Accedi con Polimi per iniziare. Se non ti serve questa funzione, disattiva Registrazioni in Impostazioni.",
                        "Find recordings for the courses you sync, search for a lecture and play it in BeepBar. Sign in with Polimi to get started. If you don't need this feature, turn off Recordings in Settings."))
            } actions: {
                if recordings.access == .signingIn {
                    HStack(spacing: 8) {
                        ComponentSpinner()
                        Text(tr("Accesso in corso… Se si apre la finestra del Politecnico, completa l'accesso lì.", "Signing in… If Polimi's window opens, finish signing in there."))
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                } else {
                    Button(tr("Accedi con Polimi", "Sign in with Polimi")) { recordings.signIn() }
                        .buttonStyle(BeepbarButtonStyle(kind: .primary))
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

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
enum RecordingMenuItems {
    static func playInWindow(enabled: Bool, action: @escaping () -> Void) -> ComponentMenu.Item {
        ComponentMenu.Item(id: "playInWindow", title: tr("Riproduci in una finestra separata", "Play in a separate window"),
                           disabled: !enabled, action: action)
    }

    /// The same entries as `.dd` items, for the in-window dropdown (right-click menus).
    static func dropdownItems(_ entries: [RecordingsPresentation.RecordingMenuEntry],
                              perform: @escaping (RecordingsPresentation.RecordingMenuItem) -> Void) -> [ComponentMenu.Item] {
        entries.map { entry in
            ComponentMenu.Item(id: "\(entry.item)", title: entry.title.text, destructive: entry.isDestructive, disabled: !entry.enabled,
                               action: { perform(entry.item) })
        }
    }

}

/// Asks before a linked lesson is deleted (with its progress, from the course and the Watchlist).
/// `lesson` is set by the menu's "Delete lesson…"; `confirm` runs only on the destructive button.
struct DeleteLessonConfirmation: ViewModifier {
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
            .overlayAlert(
                isPresented: Binding(get: { lesson != nil }, set: { if !$0 { lesson = nil } }),
                title: tr("Eliminare «\(title)»?", "Delete “\(title)”?"),
                message: tr("La lezione e i suoi progressi vengono rimossi da BeepBar.", "The lesson and its progress are removed from BeepBar."),
                symbol: "trash", confirmTitle: tr("Elimina", "Delete"), destructive: true,
                confirm: { if let lesson { confirm(lesson) } })
    }
}

extension View {
    func deleteLessonConfirmation(_ lesson: Binding<RecmanRecording?>, confirm: @escaping (RecmanRecording) -> Void) -> some View {
        modifier(DeleteLessonConfirmation(lesson: lesson, confirm: confirm))
    }
}

/// The "no results" placeholder, written with the app's own text so it follows `AppLanguage`
/// so its message follows the app language, including after a language switch.
struct RecordingsNoMatches: View {
    let query: String

    var body: some View {
        PagePlaceholder {
            Label(tr("Nessun risultato", "No results"), systemImage: "magnifyingglass")
        } description: {
            Text(tr("Nessuna corrispondenza per \u{201C}\(query)\u{201D}.", "No matches for \u{201C}\(query)\u{201D}."))
        }
    }
}


/// Empty and unavailable content stays inside the new pane, with the mockup's body typography.
/// Callers keep their existing messages and actions; this view owns no controller or loading work.
struct PagePlaceholder: View {
    private let label: AnyView
    private let description: AnyView
    private let actions: AnyView

    init<L: View, D: View, A: View>(@ViewBuilder label: () -> L, @ViewBuilder description: () -> D, @ViewBuilder actions: () -> A) {
        self.label = AnyView(label())
        self.description = AnyView(description())
        self.actions = AnyView(actions())
    }
    init<L: View, D: View>(@ViewBuilder label: () -> L, @ViewBuilder description: () -> D) {
        self.init(label: label, description: description, actions: { EmptyView() })
    }
    init<L: View, A: View>(@ViewBuilder label: () -> L, @ViewBuilder actions: () -> A) {
        self.init(label: label, description: { EmptyView() }, actions: actions)
    }
    init(_ title: String, systemImage: String, description: Text) {
        self.init(label: { Label(title, systemImage: systemImage) }, description: { description })
    }
    var body: some View {
        VStack(spacing: 12) {
            label.font(.system(size: 13, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color)
            description.font(.system(size: 13)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            actions
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
