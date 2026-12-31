import BeepbarCore
import Foundation

/// The numeric ids of `docs/windows-c-api.md` (fixed, append-only).
public enum ReadModelID: Int32, CaseIterable, Sendable {
    case home = 1, courses, course, news, settings, tray, syncStatus, account, pendingChoices, tour, notifications, organize, moduleFolders, root, watchlist, playback, sites, studyTimer

    /// The directory and schema name under `docs/windows/contract`.
    public var name: String {
        switch self {
        case .home: "home"
        case .courses: "courses"
        case .course: "course"
        case .news: "news"
        case .settings: "settings"
        case .tray: "tray"
        case .syncStatus: "syncStatus"
        case .account: "account"
        case .pendingChoices: "pendingChoices"
        case .tour: "tour"
        case .notifications: "notifications"
        case .organize: "organize"
        case .moduleFolders: "moduleFolders"
        case .root: "root"
        case .watchlist: "watchlist"
        case .playback: "playback"
        case .sites: "sites"
        case .studyTimer: "studyTimer"
        }
    }
}

/// Mac models NOT moved here (they depend on app-only types: `ShellCourseLink`/`ShellRoute`,
/// `LessonProgress`, `ProgressStatus`, `LessonRowModel`, `ComponentMetrics`, `HomeFormat`, `MovedSyncItem`,
/// `CoursePalette`, global-language `tr`); they move with the Mac switch (#464): `HomeModel`
/// (+ `HomeMarkCoordinator` and its #405 tests), `NewsModel`, `WatchlistModel`, `CourseLessonsModel`
/// (+ `CourseLessonsLive`, #438), `CourseMaterialsModel`, `MenuPanelModel`, `PagesModel`. `AppPaletteData`
/// stays per UI (RGBA colours). Ported here: `TourSteps`, `ShellSyncState.resolve`, the tray icon rule and
/// the Home counting math, `CourseLessonsModel.make`'s counts and targets, and `HomeModel.make`'s file fallback and
/// saved-summary stand-in, `NewsModel.materials` and the new and recent files (`SyncNewsModel`). Still missing (the view's job, or #464): the search query and `excluding`, the Course
/// page's filter, sort and week grouping, `canPlay`/`isOpening`/`rawDuration` of a lesson, the pending-card note
/// text, the Watchlist and MenuPanel layout models. Until #464 the app's copies and these are duplicated: change both.
///
/// Pure functions from (`EngineSnapshot`, `PresentationInputs`) to read-model documents. No clock,
/// no global language, no I/O: the same input is the same bytes. Texts that need a language use the
/// snapshot's.
public enum ReadModels {
    /// `nil` only for `.course` with an unknown id (the C layer answers `NOT_FOUND`).
    /// `inputs` is worked out only for the models that use it: SYNC_STATUS is read at every step of a sync.
    public static func build(
        _ model: ReadModelID, arg: Int64 = 0, snapshot: EngineSnapshot, inputs: @autoclosure () -> PresentationInputs = PresentationInputs()
    ) -> ReadModelJSON? {
        switch model {
        case .home: home(snapshot, inputs())
        case .courses: courses(snapshot, inputs())
        case .course: course(arg, snapshot, inputs())
        case .news: news(snapshot, inputs())
        case .settings: settings(snapshot)
        case .tray: tray(snapshot, inputs())
        case .syncStatus: syncStatus(snapshot)
        case .account: account(snapshot, inputs())
        case .pendingChoices: pendingChoices(snapshot)
        case .tour: tour(snapshot)
        case .notifications: notifications(snapshot, inputs())
        case .organize: organize(snapshot)
        case .moduleFolders: moduleFolders(snapshot)
        case .root: root(snapshot)
        case .watchlist: watchlist(snapshot)
        case .playback: playback(snapshot)
        case .sites: sites(snapshot)
        case .studyTimer: studyTimer(snapshot)
        }
    }

    // MARK: SETTINGS, ACCOUNT, SYNC_STATUS

    static func settings(_ s: EngineSnapshot) -> ReadModelJSON {
        let v = s.settings
        return .document(generation: s.generation, [
            ("language", .string(s.language.rawValue)),
            ("autoSync", .object([("enabled", .bool(v.autoSync)), ("intervalMinutes", .int(v.autoSyncInterval / 60))])),
            ("dataSaver", .bool(v.dataSaver)),
            ("notificationsEnabled", .bool(v.notificationsEnabled)),
            ("agentAccess", .bool(v.agentAccess)),
            ("agentDownloadsDir", .string(v.agentDownloadsDir ?? s.agentDownloadsDefault)),
            ("moodleSite", .string(v.moodleSite)),
            ("rootPath", .string(v.rootPath)),
            ("onboardingCompleted", .bool(v.onboardingCompleted)),
            ("credentialExpired", .bool(v.credentialExpired)),
            ("enabledCourseIds", .array(v.enabledCourses.sorted().map { .int($0) })),
            ("recordings", recordingsSettings(s)),
        ])
    }

    static func account(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        let state: String = switch s.account.state {
        case .connected: "connected"
        case .notConnected: "notConnected"
        case .expired: "expired"
        }
        return .document(generation: s.generation, [
            ("state", .string(state)),
            ("displayName", .string(inputs.displayName ?? s.account.displayName)),
            ("isAuthenticating", .bool(s.account.isAuthenticating)),
            ("feedback", .string(s.account.feedback?.text(for: s.language))),
            ("userId", .int((s.account.userID ?? s.account.recordedUserID).map(Int64.init))),
        ])
    }

    static func phase(_ state: EngineSyncState) -> String {
        switch state {
        case .starting: "starting"
        case .loginRequired: "loginRequired"
        case .needsFolder: "needsFolder"
        case .readyUnchecked: "ready"
        case .checking: "checking"
        case .syncing: "syncing"
        case .cancelling: "cancelling"
        case .synced: "synced"
        case .conflicts: "conflicts"
        case .partial: "partial"
        case .failed: "failed"
        case .recoveryBlocked: "recoveryBlocked"
        }
    }

    static func failure(_ failure: AppFailure, _ language: AppLanguage) -> ReadModelJSON {
        let (kind, message): (String, String?) = switch failure {
        case .authenticationExpired: ("authenticationExpired", nil)
        case .connectivity: ("connectivity", nil)
        case .serviceUnavailable: ("serviceUnavailable", nil)
        case .incompatibleResponse: ("incompatibleResponse", nil)
        case .credentialUnavailable: ("credentialUnavailable", nil)
        case .partialSync: ("partialSync", nil)
        case .local(let text): ("local", text.text(for: language))
        }
        return .object([("kind", .string(kind)), ("message", .string(message))])
    }

    static func summary(_ value: SyncCompletionSummary?) -> ReadModelJSON {
        guard let value else { return .null }
        return .object([
            ("completedAt", .date(value.completedAt)),
            ("added", .int(value.added)), ("updated", .int(value.updated)), ("unchanged", .int(value.unchanged)),
            ("preservedLocal", .int(value.preservedLocal)), ("conflicts", .int(value.conflicts)), ("failures", .int(value.failures)),
            ("courses", .array(value.perCourse.map { course in
                .object([
                    ("courseId", .int(course.courseID)), ("added", .int(course.added)), ("updated", .int(course.updated)),
                    ("failures", .int(course.failures)),
                ])
            })),
        ])
    }

    static func syncStatus(_ s: EngineSnapshot) -> ReadModelJSON {
        let sync = s.sync
        let progress: ReadModelJSON = sync.progress.map { p in
            .object([("done", .int(p.completed)), ("total", .int(p.total)), ("currentCourseId", .null)])
        } ?? .null
        var conflictCount = 0
        if case .conflicts(let count, _) = sync.phase { conflictCount = count }
        return .document(generation: s.generation, [
            ("phase", .string(phase(sync.phase))),
            ("progress", progress),
            ("summary", summary(sync.summary)),
            ("failure", sync.failure.map { failure($0, s.language) } ?? .null),
            ("conflictCount", .int(conflictCount)),
            ("excludedUpdateCount", .int(sync.excludedUpdates.count)),
            ("nextAutomaticRun", .date(sync.nextAutomaticRun)), ("schedule", schedule(sync.schedule, s.language)),
            ("recentRuns", .array(sync.recentRuns.suffix(recentRunsExported).map(run))),
        ])
    }

    /// How many ended runs `SYNC_STATUS` carries, newest last: a host that reads after several `RUN_ENDED` still
    /// finds each by id. Older ones are dropped; the list lives in memory only.
    static let recentRunsExported = 8

    private static func run(_ end: RunEnd) -> ReadModelJSON {
        let outcome: String = switch end.outcome {
        case .completed: "completed"
        case .pendingChoicesUnreadable: "pendingChoicesUnreadable"
        case .cancelled: "cancelled"
        case .serviceFailure: "serviceFailure"
        case .localFailure: "localFailure"
        case .unconfigured: "unconfigured"
        case .credentialUnavailable: "credentialUnavailable"
        case .pausedMidRun: "pausedMidRun"
        case .deferredWhileBusy: "deferredWhileBusy"
        }
        return .object([("operationId", .string(end.operationID.uuidString)), ("trigger", .string(end.trigger.rawValue)),
                        ("outcome", .string(outcome))])
    }

    /// The automatic schedule: what the host's timer needs, and the Data Saver pause with its words.
    static func schedule(_ value: ScheduleSnapshot, _ language: AppLanguage) -> ReadModelJSON {
        .object([("isWanted", .bool(value.isWanted)), ("intervalSeconds", .int(value.intervalSeconds)),
                 ("retryPending", .bool(value.retryPending)), ("pause", pause(value, language))])
    }

    static func pause(_ value: ScheduleSnapshot, _ language: AppLanguage) -> ReadModelJSON {
        guard let pause = value.pause, let title = value.pauseTitle, let compact = value.pauseCompactDetail, let detail = value.pauseDetail else { return .null }
        let kind: String = switch pause {
        case .dataSaver(.hotspot): "hotspot"
        case .dataSaver(.lowDataMode): "lowDataMode"
        case .metered: "metered"
        }
        return .object([("kind", .string(kind)), ("title", .string(title.text(for: language))),
                        ("compactDetail", .string(compact.text(for: language))), ("detail", .string(detail.text(for: language)))])
    }

    // MARK: COURSES, COURSE

    static func freshness(_ value: CourseListFreshness) -> (String, Date?) {
        switch value {
        case .unknown: ("unknown", nil)
        case .saved(let date): ("saved", date)
        default: ("current", nil)
        }
    }

    static func courseCard(_ c: CourseSnapshot, _ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        .object([
            ("id", .int(c.id)), ("shortName", .string(c.abbreviation)), ("displayName", .string(c.displayName)), ("title", .string(c.title)), ("sidebarName", .string(c.sidebarName)), ("folder", .string(c.folder)),
            ("isEnabled", .bool(c.isEnabled)), ("isVisible", c.isVisible.map { .bool($0) } ?? .null),
            ("startDate", .date(c.startDate)), ("endDate", .date(c.endDate)),
            ("imageUrl", .string(c.imageURL?.absoluteString)), ("hueIndex", .int(c.hueIndex)),
        ])
    }

    static func courses(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        let list = s.courses
        let (fresh, savedAt) = freshness(list.freshness)
        return .document(generation: s.generation, [
            ("freshness", .string(fresh)), ("savedAt", .date(savedAt)),
            ("isLoading", .bool(list.isLoading)), ("loadError", .string(list.loadError?.text(for: s.language))),
            ("renamingCourseId", .int(list.renamingCourseID)),
            ("renameErrors", .array(list.renameErrors.sorted { $0.key < $1.key }.map { .object([("courseId", .int($0.key)), ("message", .string($0.value.text(for: s.language)))]) })),
            ("recoveryBlocked", .bool(list.recoveryBlocked)), ("rootError", .string(list.rootError?.text(for: s.language))),
            ("courses", .array(list.courses.map { courseCard($0, s, inputs) })),
        ])
    }

    /// The Mac's `FileKindColor` taxonomy: pdf, notebook (ipynb), zip, md, and `doc` for everything else.
    static func iconKey(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "pdf": "pdf"
        case "ipynb": "notebook"
        case "zip": "zip"
        case "md": "md"
        default: "doc"
        }
    }

    /// `gated`: the Course page's row (done only when the stored state is known, progress only when
    /// started); Home's row shows the raw flags (`HomeLessonRow.rowModel`).
    static func lessonJSON(_ l: LessonInput, gated: Bool) -> ReadModelJSON {
        let fraction = min(max(l.fraction, 0), 1)
        let progress: Double? = gated ? (l.known && l.fraction > 0 && !l.isDone ? l.fraction : nil) : (l.fraction > 0 && !l.isDone ? l.fraction : nil)
        return .object([
            ("id", .string(l.id)), ("courseId", .int(l.courseID)), ("number", .int(l.number.map(Int64.init))),
            ("title", .string(l.title)), ("kind", .string(l.kind)), ("date", .date(l.date)), ("minutes", .int(l.minutes.map(Int64.init))),
            ("progress", progress.map { .number(min(max($0, 0), 1)) } ?? .null), ("isDone", .bool(gated ? l.known && l.isDone : l.isDone)),
            ("isNew", .bool(l.isNew)), ("checkboxVisible", .bool(l.known)), ("checkboxEnabled", .bool(l.known && l.canEdit)),
            ("inWatchlist", .bool(l.inWatchlist)), ("isAdded", .bool(l.isAdded)), ("fraction", .number(fraction)),
        ])
    }

    /// `(folder, name, extension)` of a course-relative path with the Mac's results
    /// (`deletingLastPathComponent`, `lastPathComponent`, `pathExtension`: `CourseMaterialsFile`). Done by
    /// hand because `NSString` is slow on Windows (most of the B4 cost with 500 files) and its
    /// `deletingLastPathComponent` traps there on single-character paths; a test compares this with `NSString`.
    /// A trailing or doubled `/` is dropped as `NSString` drops it.
    static func splitPath(_ path: String) -> (folder: String, name: String, ext: String) {
        var bytes = Substring(path).utf8[...]
        // Only slashes: `NSString` gives "/" for the name and the folder alike.
        if !bytes.isEmpty, bytes.allSatisfy({ $0 == 0x2F }) { return ("/", "/", "") }
        while bytes.count > 1, bytes.last == 0x2F { bytes = bytes.dropLast() }
        let slash = bytes.lastIndex(of: 0x2F)
        let nameStart = slash.map { bytes.index(after: $0) } ?? bytes.startIndex
        var folderEnd = slash ?? bytes.startIndex
        while folderEnd > bytes.startIndex, bytes[bytes.index(before: folderEnd)] == 0x2F { folderEnd = bytes.index(before: folderEnd) }
        // `NSString` collapses repeated slashes inside the folder ("//ab/b" gives "/ab").
        var folderBytes: [UInt8] = []
        for byte in bytes[..<folderEnd] where !(byte == 0x2F && folderBytes.last == 0x2F) { folderBytes.append(byte) }
        let folder = slash == nil ? "" : (folderEnd == bytes.startIndex ? "/" : String(decoding: folderBytes, as: UTF8.self))
        let nameBytes = bytes[nameStart...]
        let name = String(decoding: nameBytes, as: UTF8.self)
        // As on macOS: no extension after a dot that starts the name (`.hidden`), after only dots (`..a`), after a
        // trailing dot, or when it would contain a space (`a. b`).
        var ext = ""
        if let dot = nameBytes.lastIndex(of: 0x2E), dot > nameStart, nameBytes.index(after: dot) < nameBytes.endIndex,
           !nameBytes[nameStart..<dot].allSatisfy({ $0 == 0x2E }) {
            let tail = nameBytes[nameBytes.index(after: dot)...]
            if !tail.contains(0x20) { ext = String(decoding: tail, as: UTF8.self) }
        }
        return (folder, name, ext)
    }

    static func materialJSON(_ m: MaterialInput) -> ReadModelJSON {
        let (folder, name, ext) = splitPath(m.path)
        return .object([
            ("id", .string(m.id)), ("path", .string(m.path)), ("name", .string(name)), ("folder", .string(folder)),
            ("extension", .string(ext)), ("iconKey", .string(iconKey(forExtension: ext))),
            ("modified", .date(m.modified)), ("bytes", .int(m.bytes)), ("state", .string(m.state.rawValue)),
            ("updatedOnMoodle", .bool(m.updatedOnMoodle)), ("isLocallyModified", .bool(m.isLocallyModified)),
        ])
    }

    /// The state of the course's files and of the student's last action on them. The action and its Undo are the
    /// engine's, whatever course asked for them.
    static func materialsStatus(_ id: Int64, _ s: EngineSnapshot) -> ReadModelJSON {
        let m = s.materials
        return .object([
            ("isLoaded", .bool(m.files[id] != nil)), ("isLoading", .bool(m.loadingCourseID == id)), ("isBusy", .bool(m.isBusy)),
            ("problem", m.problem.map { .object([
                ("kind", .string($0 == .extensionConfirmation ? "confirmExtension" : "failed")), ("text", .string($0.message.text(for: s.language))),
            ]) } ?? .null),
            ("undo", m.undo.map { .object([("text", .string($0.text(for: s.language))), ("depth", .int(m.undoDepth))]) } ?? .null),
        ])
    }

    static func lessonOrder(_ a: LessonInput, _ b: LessonInput) -> Bool { (a.date, a.number ?? 0, a.id) < (b.date, b.number ?? 0, b.id) }

    // Port of `CourseLessonsModel.make` (counts, target, markTarget); the filter, search, weeks and sort
    // are the view's. Counts exist only when every lesson's stored state is known.
    static func course(_ id: Int64, _ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON? {
        guard let c = s.courses.courses.first(where: { $0.id == id }) else { return nil }
        let ordered = inputs.lessons.filter { $0.courseID == id }.sorted(by: lessonOrder)
        let files = s.materials.files[id] ?? []
        let known = ordered.allSatisfy(\.known)
        let countsKnown = known && !ordered.isEmpty
        let left = ordered.filter { !$0.isDone }
        let started = left.first { $0.known && $0.fraction > 0 && !$0.isDone }
        let target = known ? (started ?? left.first) : nil
        let markTarget = known ? left.last : nil
        func count(_ value: Int) -> ReadModelJSON { countsKnown ? .int(value) : .null }
        return .document(generation: s.generation, [
            ("course", courseCard(c, s, inputs)),
            ("counts", .object([
                ("total", .int(ordered.count)), ("countsKnown", .bool(countsKnown)),
                ("done", count(ordered.count - left.count)), ("toWatch", count(left.count)),
                ("hoursLeft", count(hours(fromMinutes: minutesLeft(ordered)))),
                ("status", countsKnown ? .string(status(toWatch: left.count, total: ordered.count)) : .null),
                ("files", .int(files.count)), ("newFiles", .int(files.lazy.filter { $0.state == .new }.count)),
            ])),
            ("targetLessonId", .string(target?.id)), ("markTargetLessonId", .string(markTarget?.id)),
            ("lessons", .array(ordered.map { lessonJSON($0, gated: true) })),
            ("files", .array(files.map(materialJSON))), ("materials", materialsStatus(id, s)),
            ("recordings", courseRecordings(id, s, ordered)),
        ])
    }

    // MARK: HOME, TRAY

    // Port of `HomeModel.minutesLeft`, `hours(fromMinutes:)` and `ProgressStatus.status`.
    static func minutesLeft(_ lessons: [LessonInput]) -> Int {
        lessons.filter { !$0.isDone }.reduce(0) { $0 + Int((Double($1.minutes ?? 0) * (1 - min(max($1.fraction, 0), 1))).rounded()) }
    }

    static func hours(fromMinutes minutes: Int) -> Int { minutes <= 0 ? 0 : max(1, Int((Double(minutes) / 60).rounded())) }

    static func status(toWatch: Int, total: Int) -> String {
        guard total > 0 else { return "caughtUp" }
        let left = min(max(toWatch, 0), total)
        if left == 0 { return "caughtUp" }
        if left * 100 <= 20 * total { return "almostCaughtUp" }
        if left * 100 <= 50 * total { return "aBitBehind" }
        return "behind"
    }

    static let lessonLimit = 8
    static let fileLimit = 6

    struct HomeFacts {
        var cards: [ReadModelJSON] = []
        var toWatchTotal = 0
        var minutes = 0
        var rows: [LessonInput] = []
        var newFilesTotal = 0
        /// The first ones of each course (`NewFiles.first`): enough for the rows.
        var newFiles: [(file: MaterialInput, course: Int64)] = []
        var recentFiles: [(file: MaterialInput, course: Int64)] = []
        var completed: [String] = []
    }

    // Port of `HomeModel.make` (no query, no `excluding`): the saved summary stands in for the lesson
    // list while it is not `.loaded`, and the card then offers no play target.
    static func homeFacts(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> HomeFacts {
        var f = HomeFacts()
        let byCourse = Dictionary(grouping: inputs.lessons, by: \.courseID)
        for c in s.courses.courses where c.isEnabled {
            let ordered = (byCourse[c.id] ?? []).sorted(by: lessonOrder)
            let state = inputs.lessonsStates[c.id] ?? .loaded
            f.completed += ordered.filter(\.isDone).map(\.id)
            let left = ordered.filter { !$0.isDone }
            let started = left.first { $0.fraction > 0 }
            let saved = state == .loaded ? nil : inputs.watchSummaries[c.id].flatMap { $0.total > 0 ? $0 : nil }
            let leftMinutes = saved?.remainingMinutes ?? minutesLeft(ordered)
            f.minutes += leftMinutes
            f.rows += left
            let files = inputs.newFiles[c.id] ?? NewFiles()
            f.newFilesTotal += files.count
            f.newFiles += files.first.map { ($0, c.id) }
            f.recentFiles += (inputs.recentFiles[c.id] ?? []).map { ($0, c.id) }
            let total = saved?.total ?? ordered.count
            let toWatch = saved.map { max(0, $0.total - $0.done) } ?? left.count
            f.toWatchTotal += toWatch
            let next = saved == nil ? started ?? left.first : nil
            let needsSignIn = inputs.needsPlaySignIn.contains(c.id)
            let playAction: String? = next == nil ? nil : (needsSignIn ? "signIn" : "play")
            let latestFile = files.first.max { $0.modified < $1.modified }
            f.cards.append(.object([
                ("courseId", .int(c.id)), ("shortName", .string(c.abbreviation)), ("name", .string(c.displayName)),
                ("hueIndex", .int(c.hueIndex)),
                ("total", .int(total)), ("toWatch", .int(toWatch)), ("hoursLeft", .int(hours(fromMinutes: leftMinutes))),
                ("newLessons", .int(left.filter(\.isNew).count)), ("newFiles", .int(files.count)),
                ("status", .string(status(toWatch: toWatch, total: total))),
                ("nextLessonId", .string(next?.id)), ("markTargetLessonId", .string(saved == nil ? left.last?.id : nil)),
                ("hasLessons", .bool(total > 0)), ("lastFileName", .string(latestFile.map { splitPath($0.path).name })),
                ("lessonsState", .string(state.rawValue)), ("isPending", .bool(state != .loaded)),
                ("needsPlaySignIn", .bool(needsSignIn)), ("playAction", .string(playAction)),
                ("histogram", .array(ordered.map { .object([("watched", .number($0.isDone ? 1 : min(max($0.fraction, 0), 1))), ("isNew", .bool($0.isNew && !$0.isDone))]) })),
                ("lessons", .array(ordered.map { lessonJSON($0, gated: false) })),
            ]))
        }
        f.rows.sort { (lessonOrder($1, $0)) }
        f.newFiles.sort { $0.file.modified > $1.file.modified }
        f.recentFiles.sort { ($0.file.modified, $0.file.id) > ($1.file.modified, $1.file.id) }
        return f
    }

    static func fileRow(_ item: (file: MaterialInput, course: Int64)) -> ReadModelJSON {
        .object([("courseId", .int(item.course)), ("file", materialJSON(item.file))])
    }

    static func home(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        let f = homeFacts(s, inputs)
        // «Nuovi materiali»: the new files, else the recent ones (5 while choices wait, else 6); with new
        // files, `otherFileRows` tops the list up to 5 from the recent ones that are not new.
        let shown = f.newFiles.isEmpty ? Array(f.recentFiles.prefix(s.choices.items.isEmpty ? 6 : 5)) : Array(f.newFiles.prefix(fileLimit))
        // Others are listed only below 5 new files, and then `newFiles` holds them all.
        let newIDs = Set(f.newFiles.map(\.file.id))
        let others = f.newFiles.isEmpty ? [] : Array(f.recentFiles.filter { !newIDs.contains($0.file.id) }.prefix(max(0, 5 - shown.count)))
        return .document(generation: s.generation, [
            ("cards", .array(f.cards)),
            ("toWatchTotal", .int(f.toWatchTotal)), ("hoursTotal", .int(hours(fromMinutes: f.minutes))),
            ("lessonRows", .array(f.rows.prefix(lessonLimit).map { lessonJSON($0, gated: false) })),
            ("moreLessons", .int(max(0, f.rows.count - lessonLimit))),
            ("fileRows", .array(shown.map(fileRow))), ("otherFileRows", .array(others.map(fileRow))),
            ("newFilesTotal", .int(f.newFilesTotal)),
            ("toResolve", .int(s.choices.items.count)),
            ("completedLessonIds", .array(f.completed.sorted().map { .string($0) })),
        ])
    }

    /// The pause stands in only
    /// for states the next automatic run would replace anyway (the last result, "Pronto", an earlier
    /// "Connessione assente"); anything that asks the user to act, an incomplete sync, other failures and
    /// a running sync stay in front. SYNC_STATUS keeps the raw pause.
    static func visiblePause(_ schedule: ScheduleSnapshot, phase: EngineSyncState, isActive: Bool) -> ScheduleSnapshot {
        var visible = schedule
        if !SchedulePauseCopy.stands(in: phase, isActive: isActive) { visible.pause = nil }
        return visible
    }

    static func tray(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        // The run's own count, also of files excluded since, as the Mac's panel.
        let added = Dictionary((s.sync.summary?.perCourse ?? []).map { ($0.courseID, $0.added) }, uniquingKeysWith: { first, _ in first })
        // Only the sidebar's badges forget what was looked at (#384, #933): a course's own count, and on the What's New
        // badge the file rows of NEWS. The panel's totals stay, as on the Mac. A flag, not a count: the host subtracts
        // nothing it did not read from NEWS itself.
        let identity = s.sync.summary.map(SyncSummaryIdentity.init)
        let seenCourses = s.fileNewsSeen.seenCourses(for: identity)
        let courses = s.courses.courses.filter(\.isEnabled).map { c in
            (course: c, lessons: inputs.trayLessons[c.id], newFiles: added[c.id] ?? 0)
        }
        let toWatch = courses.reduce(0) { $0 + ($1.lessons?.toWatch ?? 0) }
        let isCounted = inputs.recordingsEnabled && inputs.trayUnknown.isEmpty && courses.contains { $0.lessons != nil }
        let phase = s.sync.phase
        let visible = visiblePause(s.sync.schedule, phase: phase, isActive: s.sync.isActive)
        let icon = TrayIconState.from(phase, dataSaverPaused: visible.pause != nil, pendingChoices: !s.choices.items.isEmpty,
                                      recordingsSignInExpired: inputs.recordingsEnabled && inputs.polimiSignInNeeded)
        // A determinate fraction only while a run is syncing (`.checking` has no total yet).
        var progress: Double?
        if case .syncing = phase, icon == .syncing, let p = s.sync.progress, p.total > 0 { progress = Double(p.completed) / Double(p.total) }
        let shell = ShellSyncState.resolve(.init(
            syncState: phase, isSyncActive: s.sync.isActive, dataSaverPaused: visible.pause != nil, pendingChoices: s.choices.items.count,
            recordingsEnabled: inputs.recordingsEnabled, polimiSignInNeeded: inputs.polimiSignInNeeded,
            lessonsToWatch: isCounted ? toWatch : nil))
        // The Mac panel's rule (`MenuPanelModel.hero`, #918): a lesson already started first, else the newest,
        // else the courses' order. From `TrayLessons`, so it holds with the saved counts alone, before any
        // list. The Mac also ranks by its live percentage and its Undo, which the engine does not have.
        // One difference stays on purpose: with everything watched Windows shows the «Sei in pari» card
        // (`PanelModel.cs`), which the Mac dropped on 28 December.
        let ranked = courses.enumerated().filter { $0.element.lessons?.nextID != nil }.min { a, b in
            let (x, y) = (a.element.lessons!, b.element.lessons!)
            if x.nextStarted != y.nextStarted { return x.nextStarted }
            let (dx, dy) = (x.nextDate ?? .distantPast, y.nextDate ?? .distantPast)
            return dx != dy ? dx > dy : a.offset < b.offset
        }?.element
        let next = ranked.map { row in
            ReadModelJSON.object([("courseId", .int(row.course.id)), ("lessonId", .string(row.lessons?.nextID)), ("number", .int(row.lessons?.nextNumber.map(Int64.init))),
                                  ("title", .string(row.lessons?.nextTitle))])
        } ?? .null
        return .document(generation: s.generation, [
            ("icon", .string(icon.rawValue)), ("progress", progress.map { .number($0) } ?? .null),
            ("shellState", .string(shell.rawValue)), ("canStop", .bool(s.sync.isActive)),
            ("pendingChoices", .int(s.choices.items.count)), ("newFilesTotal", .int(courses.reduce(0) { $0 + $1.newFiles })),
            ("fileNewsSeen", .bool(s.fileNewsSeen.seesNews(for: identity))),
            ("toWatchTotal", .int(toWatch)), ("hoursTotal", .int(hours(fromMinutes: courses.reduce(0) { $0 + ($1.lessons?.minutes ?? 0) }))),
            ("lastSyncAt", .date(inputs.lastSyncAt ?? s.sync.lastSyncAt ?? s.sync.summary?.completedAt)), ("nextAutomaticRun", .date(s.sync.nextAutomaticRun)),
            ("pause", pause(visible, s.language)),
            ("nextLesson", next),
            ("courses", .array(courses.map { row in
                .object([("courseId", .int(row.course.id)), ("shortName", .string(row.course.abbreviation)), ("hueIndex", .int(row.course.hueIndex)),
                         ("newCount", .int((row.lessons?.new ?? 0) + (seenCourses.contains(row.course.id) ? 0 : row.newFiles))), ("toWatch", .int(row.lessons?.toWatch ?? 0))])
            })),
        ])
    }

    // MARK: NEWS, PENDING_CHOICES, TOUR, NOTIFICATIONS

    static func news(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        let items = inputs.news.enumerated().sorted { a, b in
            a.element.date != b.element.date ? a.element.date > b.element.date : a.offset < b.offset
        }.map(\.element)
        return .document(generation: s.generation, [
            ("counts", .object([
                ("all", .int(items.count)), ("lessons", .int(items.lazy.filter { $0.kind == .lesson }.count)),
                // The Mac's badge: new and updated files, not the notices of moves and failures.
                ("files", .int(items.lazy.filter { $0.kind == .added || $0.kind == .updated }.count)), ("toResolve", .int(s.choices.items.count)),
            ])),
            ("items", .array(items.map { n in
                .object([("id", .string(n.id)), ("courseId", .int(n.courseID)), ("kind", .string(n.kind.rawValue)), ("title", .string(n.title)),
                         ("folder", .string(n.folder)), ("detail", .string(n.detail)), ("date", .date(n.date))])
            })),
        ])
    }

    static func pendingChoices(_ s: EngineSnapshot) -> ReadModelJSON {
        .document(generation: s.generation, [
            ("count", .int(s.choices.items.count)),
            ("items", .array(s.choices.items.map { p in
                let parts = p.path.split(separator: "/").map(String.init)
                return .object([
                    ("id", .string(p.id)), ("kind", .string(p.kind.rawValue)), ("courseId", .int(p.courseID)), ("path", .string(p.path)),
                    ("name", .string(parts.last ?? p.path)), ("directory", .string(parts.dropLast().joined(separator: "/"))),
                    ("detectedAt", .date(p.detectedAt)), ("isLocallyModified", .bool(p.isLocallyModified)),
                    ("options", .array(p.options.map { .string($0) })),
                ])
            })),
            ("resolvingId", .string(s.choices.resolvingID)), ("isRecovering", .bool(s.choices.isRecovering)),
            ("hasPendingModuleMoves", .bool(s.choices.hasPendingModuleMoves)),
            ("feedback", .string(s.choices.feedback?.text(for: s.language))),
        ])
    }

    static func tour(_ s: EngineSnapshot) -> ReadModelJSON {
        let lang = s.language
        func scene(_ value: TourScene) -> String {
            switch value {
            case .home: "home"
            case .course: "course"
            case .lecture: "lecture"
            case .news: "news"
            case .settingsLook: "settingsLook"
            case .helpMenu: "helpMenu"
            }
        }
        func side(_ value: TourTagSide) -> String {
            switch value {
            case .left: "left"
            case .right: "right"
            case .neutral: "neutral"
            }
        }
        func anchor(_ value: TourAnchor) -> String {
            switch value {
            case .leading: "leading"
            case .center: "center"
            case .trailing: "trailing"
            }
        }
        func action(_ value: TourAction?) -> ReadModelJSON {
            switch value {
            case nil: .null
            case .syncNow?: .string("syncNow")
            case .demoPalette(let on)?: .string(on ? "demoPaletteOn" : "demoPaletteOff")
            }
        }
        return .document(generation: s.generation, [
            ("stepCount", .int(TourSequence.stepCount)), ("finaleIndex", .int(TourSequence.finale)),
            ("steps", .array(TourSteps.all.map { step in
                .object([
                    ("index", .int(step.index)), ("id", .string(step.id)), ("title", .string(step.title.text(for: lang))),
                    ("body", .string(step.body.text(for: lang))), ("scene", .string(scene(step.scene))),
                    ("kicker", step.isWelcome || step.isFinale ? .null : .string(TourSequence.kicker(at: step.index).text(for: lang))),
                    ("nextLabel", .string(TourSequence.nextLabel(at: step.index).text(for: lang))),
                    ("interactive", .bool(step.interactive)), ("notification", .bool(step.notification)),
                    ("anchor", .string(anchor(step.anchor))), ("dim", .number(step.dim)),
                    ("phases", .array(step.phases.map { .object([("target", .string($0.target)), ("hasCutOut", .bool($0.hasCutOut))]) })),
                    ("tags", .array(step.tags.map { tag in
                        .object([("target", .string(tag.target)), ("title", .string(tag.title.text(for: lang))), ("side", .string(side(tag.side))), ("order", .int(tag.order))])
                    })),
                    // The script without the cursor: when the cut-out moves to a phase, when a tag appears.
                    ("script", .array(step.script.filter { $0.phase != nil || $0.tag != nil || $0.ripple || $0.notification || $0.action != nil || $0.target != nil }.map { event in
                        .object([("at", .int(event.at)), ("phase", .int(event.phase.map(Int64.init))), ("tag", .int(event.tag.map(Int64.init))),
                                 ("ripple", .bool(event.ripple)), ("notification", .bool(event.notification)), ("action", action(event.action)), ("target", .string(event.target))])
                    })),
                ])
            })),
        ])
    }

    /// The pending items of `EngineSnapshot.notifications`. `excluded`, `siteID` and `rootID` are engine-internal
    /// (acknowledgement bookkeeping) and are not exported. `lastId` is the highest id ever assigned (an
    /// acknowledgement above it is invalid); the engine keeps no "last acknowledged" watermark, so none is exported.
    static func notifications(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        .document(generation: s.generation, [
            ("lastId", .int(s.notifications.lastID)),
            ("items", .array(s.notifications.items.map { n in
                .object([("id", .int(n.id)), ("kind", .string(n.kind.rawValue)),
                         ("title", .string(n.title.text(for: s.language))), ("body", .string(n.body.text(for: s.language))),
                         ("actionIds", .array(n.actionIds.map { .string($0) })), ("destination", .string(n.destination.rawValue)),
                         ("createdAt", .date(n.createdAt))])
            })),
        ])
    }
}
