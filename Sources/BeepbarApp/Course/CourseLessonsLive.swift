import BeepbarCore
import Foundation

/// Everything the Lessons pane draws that is not the lesson list itself: what fills the pane
/// (rows, or the archive's own state), the banners, and what the pane's controls can do now.
/// A plain value so the live controllers and the harness's sample feed one view.
struct CourseLessonsSnapshot {
    var lessons: [CourseLesson]
    /// How the pane is composed (`RecordingsPresentation.coursePlan`): rows, a note, or the
    /// archive's own state. The sample states `.rows`.
    var plan: RecordingsPresentation.CoursePlan
    var listingProblem: String?
    var openingProblem: String?
    var access: RecordingsAccess
    var isLoading: Bool
    var updatedAt: Date?
    /// The course has an archive key, so a refresh can ask for it.
    var hasKey: Bool
    var canAddLesson: Bool
    /// The «segna tutte come fatte» action of the course (`RecordingsPresentation.BulkAction`).
    var bulk: RecordingsPresentation.BulkAction
    /// The folder shown on the cover, «~/Documents/Polimi/NAML», when the course has one.
    var folderText: String?
}

/// What the pane does with a lesson, by its id. The live implementation is one controller call
/// each (`CourseLessonsLive.source`); the harness's sample changes its own in-memory state.
@MainActor struct CourseLessonsSource {
    /// `values` are the watch values the page was built with (`WatchProgressReader`), so a
    /// playback tick or a pending save redraws it; nil reads the model's current ones.
    var snapshot: (_ query: String, _ values: RecordingsPresentation.WatchValues?) -> CourseLessonsSnapshot
    var play: (String) -> Void
    var setDone: (String, Bool) -> Void
    var toggleWatchlist: (String) -> Void
    /// The right-click menu's items (`RecordingsPresentation.menuEntries`).
    var menu: (String) -> [RecordingsPresentation.RecordingMenuEntry]
    /// Runs a menu item other than «Elimina lezione…», which asks first and is the page's.
    var perform: (RecordingsPresentation.RecordingMenuItem, String) -> Void
    /// The recording behind a lesson, for the delete confirmation; nil where there is none.
    var recording: (String) -> RecmanRecording?
}

/// The controllers mapped onto `CourseLesson`s and a `CourseLessonsSnapshot`. Reads memory only:
/// building a snapshot starts no network request and no disk read.
@MainActor enum CourseLessonsLive {
    /// One course's lessons from its archive listing and the lessons added by Webex link, which
    /// are one list (#289). Pure over its inputs so the mapping (numbering, the checkbox's
    /// `known` and `canEdit`, who is bookmarked) is tested.
    ///
    /// The watch values are the current account's (`RecordingsWatchProgressModel` is emptied on
    /// sign-out and account change), so a lesson ticked by another account reads as unknown, not
    /// done (principle 8).
    static func lessons(archive: [RecmanRecording], manual: [RecmanRecording], values: RecordingsPresentation.WatchValues,
                        isNew: (RecmanRecording) -> Bool, watchlisted: Set<String>, openingID: String?, canPlay: Bool) -> [CourseLesson] {
        let numbers = RecmanPresentation.numbers(archive)
        return (archive + manual).map { recording in
            let row = values.row(for: recording)
            return CourseLesson(
                id: recording.id, number: ManualWebexLesson.isManual(recording) ? nil : numbers[recording.id],
                title: RecmanPresentation.title(recording), kind: recording.kind, date: recording.recordedAt,
                minutes: RecmanPresentation.minutes(recording.duration), rawDuration: recording.duration,
                fraction: row.fraction, isDone: row.completed, isNew: isNew(recording), known: row.known,
                canEdit: row.checkboxEnabled, inWatchlist: watchlisted.contains(RecordingsStudyState.identity(recording)),
                isOpening: openingID == recording.id, canPlay: canPlay)
        }
    }

    /// The lessons that match the search, counted for the archive and for the lessons added by
    /// link, which `coursePlan` needs to choose what fills the pane.
    static func shownCounts(archive: [RecmanRecording], manual: [RecmanRecording], query: String) -> (archive: Int, manual: Int) {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (archive.count, manual.count) }
        return (archive.filter { RecmanPresentation.matches($0, query: query) }.count, manual.filter { RecmanPresentation.matches($0, query: query) }.count)
    }

    /// The course as the sidebar lists it (its archive key and name), or nil.
    static func entry(_ authentication: WeBeepAuthenticationController, courseID: Int64) -> RecmanCourseSidebar.Entry? {
        RecmanSidebarMemo.shared.sidebar(.init(courses: authentication.courses, enabledIDs: authentication.enabledCourseIDs, folders: authentication.courseFolders))
            .searchable.first { $0.course.id == courseID }
    }

    /// Reused by all menu rows. Building a dictionary or bookmark set per row made a closed
    /// lesson menu proportional to the entire course, just like the materials hang (#335).
    final class LookupCache {
        struct Inputs: Equatable {
            let archive: [RecmanRecording]
            let manual: ManualWebexLessons
            let bookmarks: [RecordingsStudyState.Bookmark]
            let courseID: Int64
        }
        struct Value { let byID: [String: RecmanRecording]; let watchlisted: Set<String> }
        let cache = DerivedValueCache<Inputs, Value>()
        @MainActor func value(archive: [RecmanRecording], recordings: RecordingsController, courseID: Int64) -> Value {
            cache.value(for: .init(archive: archive, manual: recordings.manualLessons,
                bookmarks: recordings.study.bookmarks, courseID: courseID)) { input in
                let linked = input.manual.recordings(courseID: courseID)
                let byID = Dictionary((archive + linked).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let saved = Set(input.bookmarks.map(\.id) + input.manual.lessons.compactMap {
                    $0.isWatchlisted && $0.courseID == courseID ? RecordingsStudyState.identity($0.recording) : nil
                })
                return Value(byID: byID, watchlisted: saved)
            }
        }
    }

    static func source(authentication: WeBeepAuthenticationController, recordings: RecordingsController, courseID: Int64, name: String,
                       key: RecmanCourseKey?, bulkCache: RecordingsPresentation.BulkActionCache, lookupCache: LookupCache = LookupCache()) -> CourseLessonsSource {
        func lookup() -> LookupCache.Value {
            lookupCache.value(archive: key.flatMap { recordings.listing(for: $0)?.recordings } ?? [],
                recordings: recordings, courseID: courseID)
        }
        var byID: [String: RecmanRecording] { lookup().byID }
        func watchlisted() -> Set<String> { lookup().watchlisted }
        return CourseLessonsSource(
            snapshot: { query, observed in
                let listing = key.flatMap { recordings.listing(for: $0) }
                let archive = listing?.recordings ?? []
                let manual = recordings.manualLessons.recordings(courseID: courseID)
                let values = observed ?? RecordingsPresentation.WatchValues(recordings.watchProgress, canEdit: recordings.canEditProgress)
                let shown = shownCounts(archive: archive, manual: manual, query: query)
                let part = RecordingsPresentation.archivePart(
                    hasKey: key != nil,
                    content: RecordingsPresentation.courseContent(hasList: listing?.recordings != nil, isLoading: listing?.isLoading == true,
                                                                  hasProblem: listing?.problem != nil, access: recordings.access),
                    archiveCount: archive.count, archiveShownCount: shown.archive)
                let plan = RecordingsPresentation.coursePlan(hasManual: !manual.isEmpty, manualShownCount: shown.manual,
                                                             isSearching: !query.isEmpty, archive: part)
                let folder: String? = {
                    guard let root = authentication.rootURL, let name = authentication.courseFolders[courseID] else { return nil }
                    return CoursesTableModel.displayPath(of: root.appending(path: name, directoryHint: .isDirectory))
                }()
                return CourseLessonsSnapshot(
                    lessons: lessons(archive: archive, manual: manual, values: values, isNew: recordings.isNew, watchlisted: watchlisted(),
                                     openingID: recordings.openingRecordingID, canPlay: recordings.access == .ready),
                    plan: plan, listingProblem: listing?.problem?.message.text, openingProblem: recordings.openingProblem?.message.text,
                    access: recordings.access,
                    isLoading: RecordingsPresentation.showsCourseSpinner(isLoading: listing?.isLoading == true, hasList: listing?.recordings != nil),
                    updatedAt: listing?.updatedAt, hasKey: key != nil,
                    canAddLesson: recordings.canAddManualLesson,
                    bulk: key.map { bulkCache.action(for: $0, recordings: listing?.recordings.map { manual.isEmpty ? $0 : $0 + manual }, values: values) }
                        ?? RecordingsPresentation.BulkAction(allDone: false, enabled: false),
                    folderText: folder)
            },
            play: { id in if let recording = byID[id] { recordings.play(recording, courseID: courseID) } },
            setDone: { id, done in if let recording = byID[id] { recordings.setDone(recording, done) } },
            toggleWatchlist: { id in if let recording = byID[id] { recordings.toggleWatchlist(recording, courseName: name) } },
            menu: { id in
                guard let recording = byID[id] else { return [] }
                return RecordingsPresentation.menuEntries(for: recording, isWatchlisted: watchlisted().contains(RecordingsStudyState.identity(recording)),
                                                          canEdit: recordings.canEditStudy, canUseLinks: recordings.access == .ready, canToggleLinkedBookmark: true)
            },
            perform: { item, id in
                guard let recording = byID[id] else { return }
                switch item {
                case .openInBrowser: recordings.openInBrowser(recording)
                case .copyLink: recordings.copyLink(recording)
                case .addToWatchlist, .removeFromWatchlist: recordings.toggleWatchlist(recording, courseName: name)
                case .deleteLesson: break  // asks first: the page's confirmation owns it
                }
            },
            recording: { byID[$0] })
    }
}
