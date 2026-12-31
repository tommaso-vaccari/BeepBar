import BeepbarCore
import Foundation

// The recordings as the read models show them (#488): the lessons of a course (the Mac's `CourseLessonsLive`),
// what Home needs of them (`HomeLive`) and WATCHLIST (`WatchlistScreen.lessons`). Pure functions of the snapshot.

extension PresentationInputs {
    /// What the engine itself knows. `model`: work out only what that model reads (a sync result can hold 15,000
    /// files); `nil` for everything.
    public init(_ s: EngineSnapshot, for model: ReadModelID? = nil) {
        self.init()
        if model == nil || model == .news { news = Self.news(s) }
        if model == .news { return }
        if model == nil || model == .home { (newFiles, recentFiles) = (Self.newFiles(s), Self.recentFiles(s)) }
        let r = s.recordings
        recordingsEnabled = r.isEnabled
        guard r.isEnabled else { return }
        polimiSignInNeeded = r.access == .needsSignIn
        let added = r.visibleLessons
        let marked = Set(r.study.bookmarks.map(\.id))
        let addedCounts = added.summaries()
        for course in s.courses.courses {
            let key = r.keys[course.id]
            let listing = key.flatMap { r.listings[$0] }
            let archive = listing?.recordings
            if polimiSignInNeeded { needsPlaySignIn.insert(course.id) }
            // A course without an archive has nothing to wait for.
            if let key, archive == nil {
                lessonsStates[course.id] = listing?.isLoading == true ? .loading : listing?.problem != nil || polimiSignInNeeded ? .failed : .loading
                watchSummaries[course.id] = r.summaries[key]
            }
            let numbers = RecmanPresentation.numbers(archive ?? [])
            let counted = key.flatMap { r.summaries[$0] }
            if key != nil, counted == nil, course.isEnabled { trayUnknown.insert(course.id) }
            if let counts = addedCounts[course.id].map({ counted?.including($0) ?? $0 }) ?? counted {
                // The saved one is checked again before it is offered (4.0.x `validatedNext`).
                let next = counts.next.flatMap { next in
                    key == RecmanCourseKey(courseCode: next.courseCode, academicYear: next.academicYear)
                        && RecmanURLPolicy.previewTransferID(next.previewURL) == next.id ? next : nil
                }
                trayLessons[course.id] = TrayLessons(
                    toWatch: max(0, counts.total - counts.done), minutes: counts.remainingMinutes, new: counts.newCount ?? 0,
                    nextID: next.map(RecordingsStudyState.identity), nextNumber: next.flatMap { numbers[$0.id] }, nextTitle: next.map(RecmanPresentation.title))
            }
            lessons += (archive ?? []).map { Self.lesson($0, courseID: course.id, number: numbers[$0.id], r, isMarked: marked.contains(RecordingsStudyState.identity($0))) }
            lessons += added.recordings(courseID: course.id).map {
                Self.lesson($0, courseID: course.id, number: nil, r, isMarked: added.lesson(id: $0.id)?.isWatchlisted == true)
            }
        }
    }

    static func lesson(_ recording: RecmanRecording, courseID: Int64, number: Int?, _ r: RecordingsSnapshot, isMarked: Bool) -> LessonInput {
        let entry = r.entry(of: recording)
        var lesson = LessonInput(
            id: RecordingsStudyState.identity(recording), courseID: courseID, number: number, title: RecmanPresentation.title(recording),
            kind: recording.kind, date: recording.recordedAt, minutes: RecmanRecording.minutes(inDuration: recording.duration),
            fraction: entry?.furthest ?? 0, isDone: entry?.isCompleted == true, isNew: r.isNew(recording), known: entry != nil,
            canEdit: r.access != .off, inWatchlist: isMarked)
        lesson.isAdded = ManualWebexLesson.isManual(recording)
        return lesson
    }
}

extension RecordingsSnapshot {
    /// The stored progress, `nil` while it is not known: an empty box would say «not done».
    func entry(of recording: RecmanRecording) -> RecordingWatchEntry? {
        if ManualWebexLesson.isManual(recording) { return added.lesson(id: recording.id).map { $0.progress ?? .untouched } }
        return progress[RecordingsStudyState.identity(recording)]
    }

    func isNew(_ recording: RecmanRecording) -> Bool {
        guard let key = RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear), let seen = listings[key]?.seenIDs else { return false }
        return !seen.contains(recording.id)
    }

    /// An added lesson hides while the archive has the course's own recordings (`LinkedLessonVisibility`).
    public var visibleLessons: ManualWebexLessons {
        guard added.lessons.contains(where: { WeBeepLinkedRecordings.isLinked(id: $0.id) }) else { return added }
        return added.applyingVisibility { courseID in
            let key = keys[courseID]
            let listing = key.flatMap { listings[$0] }
            return .init(hasKey: key != nil, recordings: listing?.recordings, isLoading: listing?.isLoading == true,
                         hasProblem: listing?.problem != nil, storedTotal: key.flatMap { summaries[$0]?.total })
        }
    }
}

extension ReadModels {
    /// COURSE's `recordings`: what the page can say and do about the archive behind the lessons.
    static func courseRecordings(_ id: Int64, _ s: EngineSnapshot, _ lessons: [LessonInput]) -> ReadModelJSON {
        let r = s.recordings
        let listing = r.keys[id].flatMap { r.listings[$0] }
        // «All» must be all of them: not with a list of the last launch, nor with a lesson whose state is not known.
        let canMark = r.access != .off && listing?.recordings != nil && listing?.isCached == false && !lessons.isEmpty && lessons.allSatisfy(\.known)
        return .object([
            ("isEnabled", .bool(r.isEnabled)), ("access", .string(r.access.rawValue)), ("hasArchive", .bool(r.keys[id] != nil)),
            ("isListed", .bool(listing?.recordings != nil)), ("isLoading", .bool(listing?.isLoading == true)),
            ("problem", .string(listing?.problem?.message.text(for: s.language))), ("updatedAt", .date(listing?.updatedAt)),
            ("canAddLessons", .bool(r.canAddLessons)), ("canMarkAll", .bool(canMark)), ("allDone", .bool(canMark && lessons.allSatisfy(\.isDone))),
        ])
    }

    /// SETTINGS' `recordings`.
    static func recordingsSettings(_ s: EngineSnapshot) -> ReadModelJSON {
        .object([
            ("isEnabled", .bool(s.recordings.isEnabled)), ("access", .string(s.recordings.access.rawValue)),
            ("signInProblem", .string(s.recordings.signInProblem?.message.text(for: s.language))),
            ("enhancedAudio", s.recordings.enhancedAudio.map { audio in
                .object([("choice", .string(audio.kind?.rawValue ?? "off")), ("kinds", .array(audio.kinds.map { .string($0.rawValue) }))])
            } ?? .null),
            ("email", .string(s.recordings.email?.value)),
            ("sessionExpiresAt", .date(s.recordings.access == .ready ? s.recordings.sessionExpiresAt : nil)),
            ("canForgetStudyData", .bool(s.recordings.canForgetStudyData)),
            ("studyDeletionFailed", .bool(s.recordings.studyDeletionFailed)), ("sessionDeletionFailed", .bool(s.recordings.sessionDeletionFailed)),
        ])
    }

    static func playback(_ s: EngineSnapshot) -> ReadModelJSON {
        let shown = s.recordings.playback.map { p -> ReadModelJSON in
            .object([
                ("streamId", .int(Int64(p.streamID))), ("lessonId", .string(p.lessonID)), ("courseId", .int(p.courseID)), ("title", .string(p.title)),
                ("phase", .string(p.phase.rawValue)), ("streamUrl", .string(p.stream?.absoluteString)),
                ("startAt", p.startAt.map { .number($0) } ?? .null), ("duration", p.duration.map { .number($0) } ?? .null),
                ("browserUrl", .string(p.browserLink?.absoluteString)), ("problem", .string(p.problem?.text(for: s.language))),
                ("keepsPlace", .bool(p.keepsPlace)), ("audio", .string(p.audio.rawValue)),
                ("fileIds", .array(fileIDs(of: p, s).map { .string($0) })),
            ])
        }
        let link = s.recordings.link.map { link -> ReadModelJSON in
            .object([("lessonId", .string(link.lessonID)), ("url", .string(link.url?.absoluteString)), ("problem", .string(link.problem?.text(for: s.language)))])
        }
        return .document(generation: s.generation, [("playback", shown ?? .null), ("link", link ?? .null)])
    }

    /// Of the course's files, the ones of this lesson (`LessonFiles`).
    private static func fileIDs(of playback: PlaybackSnapshot, _ s: EngineSnapshot) -> [String] {
        guard let id = playback.courseID, let files = s.materials.files[id], !files.isEmpty,
              let recording = s.recordings.added.lessons.first(where: { RecordingsStudyState.identity($0.recording) == playback.lessonID })?.recording
                ?? s.recordings.recording(playback.lessonID) else { return [] }
        return LessonFiles.files(title: recording.title, recordedAt: recording.recordedAt, in: files.filter { $0.state != .excluded && $0.state != .trashed }) { $0.path }.map(\.id)
    }

    /// Only numbers and lesson ids, by `serial` so that the same snapshot is the same bytes (#918).
    static func ticks(_ s: EngineSnapshot) -> ReadModelJSON {
        let ticks = s.recordings.ticks
        return .document(generation: s.generation, [
            ("since", .int(Int64(ticks.since))),
            ("last", .int(Int64(ticks.last))),
            ("lessons", .array(ticks.lessons.sorted { $0.value.serial < $1.value.serial }.map { id, outcome in
                .object([("lessonId", .string(id)), ("serial", .int(Int64(outcome.serial))), ("saved", .bool(outcome.saved)), ("canUndo", .bool(outcome.canUndo))])
            })),
        ])
    }

    static func watchlist(_ s: EngineSnapshot) -> ReadModelJSON {
        let r = s.recordings
        let enabled = s.courses.courses.filter(\.isEnabled)
        var owners: [RecmanCourseKey: [Int64]] = [:]
        for (id, key) in r.keys { owners[key, default: []].append(id) }
        let added = r.visibleLessons
        let names = Dictionary(s.courses.courses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ranks = Dictionary(enabled.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let bookmarks = r.study.watchlistEntries(
            manual: added, visibleCourseIDs: Set(enabled.map(\.id)), fallbackCourseName: BilingualText("Link Webex", "Webex link").text(for: s.language), query: "")
        var numbers: [RecmanCourseKey: [String: Int]] = [:]
        var remaining = RemainingWatchTime()
        let rows = bookmarks.map { bookmark -> (rank: Int, date: Date, title: String, json: ReadModelJSON) in
            let recording = bookmark.recording
            let manual = ManualWebexLesson.isManual(recording) ? added.lesson(id: recording.id) : nil
            let key = manual == nil ? RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear) : nil
            // An archive two courses share says nothing about which of them the lesson is of.
            let course = (manual?.courseID ?? key.flatMap { owners[$0]?.count == 1 ? owners[$0]?.first : nil }).flatMap { names[$0] }
            if let key, numbers[key] == nil { numbers[key] = RecmanPresentation.numbers(r.listings[key]?.recordings ?? []) }
            var lesson = PresentationInputs.lesson(recording, courseID: course?.id ?? 0, number: key.flatMap { numbers[$0]?[recording.id] }, r, isMarked: true)
            lesson.canEdit = r.canEditStudy
            let group = manual != nil ? "added" : lesson.fraction > 0 && !lesson.isDone ? "continuing" : "queued"
            if !lesson.isDone, !bookmark.unavailable {
                remaining.add(minutes: lesson.minutes.flatMap { $0 > 0 ? $0 : nil }, watched: lesson.known ? lesson.fraction : nil)
            }
            return (course.flatMap { ranks[$0.id] } ?? (course == nil ? enabled.count + 1 : enabled.count), lesson.date, lesson.title, .object([
                ("lesson", lessonJSON(lesson, gated: true)), ("courseId", .int(course?.id)), ("courseName", .string(bookmark.courseName)),
                ("group", .string(group)), ("addedAt", .date(manual?.addedAt)), ("isUnavailable", .bool(bookmark.unavailable)),
                // The Watchlist is the only place of a lesson without a course: it can be deleted, not taken off.
                ("canLeave", .bool(manual.map { lesson in lesson.courseID.map { ranks[$0] != nil } ?? false } ?? true)),
            ]))
        }
        return .document(generation: s.generation, [
            ("isEnabled", .bool(r.isEnabled)), ("access", .string(r.access.rawValue)),
            ("signInProblem", .string(r.signInProblem?.message.text(for: s.language))), ("problem", .string(r.studyProblem?.text(for: s.language))),
            ("canEdit", .bool(r.canEditStudy)), ("canAddLessons", .bool(r.canAddLessons)),
            ("remainingText", .string(remaining.text?.text(for: s.language))),
            // Course by course as the sidebar has them, the newest first in each.
            ("lessons", .array(rows.sorted { a, b in
                if a.rank != b.rank { return a.rank < b.rank }
                return a.date != b.date ? a.date > b.date : a.title < b.title
            }.map(\.json))),
        ])
    }
}
