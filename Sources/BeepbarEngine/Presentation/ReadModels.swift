import BeepbarCore
import Foundation

/// The numeric ids of `docs/windows-c-api.md` (fixed, append-only).
public enum ReadModelID: Int32, CaseIterable, Sendable {
    case home = 1, courses, course, news, settings, tray, syncStatus, account, pendingChoices, tour, notifications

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
        }
    }
}

/// Mac models NOT moved here (they depend on app-only types: `ShellCourseLink`/`ShellRoute`,
/// `LessonProgress`, `ProgressStatus`, `LessonRowModel`, `ComponentMetrics`, `HomeFormat`, `MovedSyncItem`,
/// `CoursePalette`, global-language `tr`); they move with the Mac switch (#464): `HomeModel`
/// (+ `HomeMarkCoordinator` and its #405 tests), `NewsModel`, `WatchlistModel`, `CourseLessonsModel`
/// (+ `CourseLessonsLive`, #438), `CourseMaterialsModel`, `MenuPanelModel`, `PagesModel`. `AppPaletteData`
/// stays per UI (RGBA colours). Ported here: `TourSteps`, `ShellSyncState.resolve`, the tray icon rule and
/// the Home counting math. Until #464 the app's copies and these are duplicated: change both.
///
/// Pure functions from (`EngineSnapshot`, `PresentationInputs`) to read-model documents. No clock,
/// no global language, no I/O: the same input is the same bytes. Texts that need a language use the
/// snapshot's.
public enum ReadModels {
    public static let hueCount = 10

    /// `nil` only for `.course` with an unknown id (the C layer answers `NOT_FOUND`).
    public static func build(_ model: ReadModelID, arg: Int64 = 0, snapshot: EngineSnapshot, inputs: PresentationInputs = PresentationInputs()) -> ReadModelJSON? {
        switch model {
        case .home: home(snapshot, inputs)
        case .courses: courses(snapshot, inputs)
        case .course: course(arg, snapshot, inputs)
        case .news: news(snapshot, inputs)
        case .settings: settings(snapshot)
        case .tray: tray(snapshot, inputs)
        case .syncStatus: syncStatus(snapshot)
        case .account: account(snapshot, inputs)
        case .pendingChoices: pendingChoices(snapshot, inputs)
        case .tour: tour(snapshot)
        case .notifications: notifications(snapshot, inputs)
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
            ("moodleSite", .string(v.moodleSite)),
            ("rootPath", .string(v.rootPath)),
            ("onboardingCompleted", .bool(v.onboardingCompleted)),
            ("credentialExpired", .bool(v.credentialExpired)),
            ("enabledCourseIds", .array(v.enabledCourses.sorted().map { .int($0) })),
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
            ("displayName", .string(inputs.displayName)),
            ("isAuthenticating", .bool(s.account.isAuthenticating)),
            ("feedback", .string(s.account.feedback?.text(for: s.language))),
            ("userId", .int(s.account.userID.map(Int64.init))),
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
                    ("failures", .int(course.failedItems.count + (course.courseFailure == nil ? 0 : 1))),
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
            ("nextAutomaticRun", .date(sync.nextAutomaticRun)),
        ])
    }

    // MARK: COURSES, COURSE

    /// The student's colour, else the automatic one: the course's place among the known ids, ascending.
    // TODO(#460): the real stable assignment (CoursePalette.resolve); this rank is a stand-in.
    static func hueIndex(_ id: Int64, _ s: EngineSnapshot, _ inputs: PresentationInputs) -> Int {
        if let chosen = inputs.chosenHues[id] { return chosen }
        let rank = s.courses.courses.lazy.filter { $0.id < id }.count
        return rank % hueCount
    }

    static func freshness(_ value: CourseListFreshness) -> (String, Date?) {
        switch value {
        case .unknown: ("unknown", nil)
        case .saved(let date): ("saved", date)
        default: ("current", nil)
        }
    }

    static func courseCard(_ c: CourseSnapshot, _ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        .object([
            ("id", .int(c.id)), ("shortName", .string(c.shortName)), ("displayName", .string(c.displayName)), ("folder", .string(c.folder)),
            ("isEnabled", .bool(c.isEnabled)), ("isVisible", c.isVisible.map { .bool($0) } ?? .null),
            ("startDate", .date(c.startDate)), ("endDate", .date(c.endDate)),
            ("imageUrl", .string(c.imageURL?.absoluteString)), ("hueIndex", .int(hueIndex(c.id, s, inputs))),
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

    static func iconKey(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "pdf": "pdf"
        case "doc", "docx", "odt", "rtf": "word"
        case "ppt", "pptx", "odp", "key": "slides"
        case "xls", "xlsx", "ods", "csv": "sheet"
        case "zip", "rar", "7z", "tar", "gz": "archive"
        case "png", "jpg", "jpeg", "gif", "svg", "heic", "webp": "image"
        case "mp4", "mov", "mkv", "avi", "webm": "video"
        case "mp3", "wav", "m4a", "flac": "audio"
        case "txt", "md": "text"
        case "swift", "py", "c", "cpp", "h", "java", "js", "ipynb", "m": "code"
        default: "file"
        }
    }

    static func lessonJSON(_ l: LessonInput) -> ReadModelJSON {
        .object([
            ("id", .string(l.id)), ("courseId", .int(l.courseID)), ("number", .int(l.number.map(Int64.init))),
            ("title", .string(l.title)), ("kind", .string(l.kind)), ("date", .date(l.date)), ("minutes", .int(l.minutes.map(Int64.init))),
            ("fraction", .number(min(max(l.fraction, 0), 1))), ("isDone", .bool(l.isDone)), ("isNew", .bool(l.isNew)),
            ("checkboxVisible", .bool(l.known)), ("checkboxEnabled", .bool(l.known && l.canEdit)), ("inWatchlist", .bool(l.inWatchlist)),
        ])
    }

    static func materialJSON(_ m: MaterialInput) -> ReadModelJSON {
        let utf8 = m.path.utf8
        let slash = utf8.lastIndex(of: 0x2F)
        let nameStart = slash.map { utf8.index(after: $0) } ?? utf8.startIndex
        let name = String(m.path[nameStart...])
        let dot = name.utf8.lastIndex(of: 0x2E)
        let ext = dot.map { String(name[name.utf8.index(after: $0)...]) } ?? ""
        let folder = slash.map { String(m.path[..<$0]) } ?? ""
        return .object([
            ("id", .string(m.id)), ("path", .string(m.path)), ("name", .string(name)), ("folder", .string(folder)),
            ("extension", .string(ext.lowercased())), ("iconKey", .string(iconKey(forExtension: ext))),
            ("modified", .date(m.modified)), ("bytes", .int(m.bytes)), ("state", .string(m.state.rawValue)),
            ("updatedOnMoodle", .bool(m.updatedOnMoodle)),
        ])
    }

    static func lessonOrder(_ a: LessonInput, _ b: LessonInput) -> Bool { (a.date, a.number ?? 0, a.id) < (b.date, b.number ?? 0, b.id) }

    static func course(_ id: Int64, _ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON? {
        guard let c = s.courses.courses.first(where: { $0.id == id }) else { return nil }
        let lessons = inputs.lessons.filter { $0.courseID == id }.sorted(by: lessonOrder)
        let files = inputs.materials[id] ?? []
        return .document(generation: s.generation, [
            ("course", courseCard(c, s, inputs)),
            ("counts", .object([
                ("lessons", .int(lessons.count)), ("toWatch", .int(lessons.lazy.filter { !$0.isDone && $0.known }.count)),
                ("files", .int(files.count)), ("newFiles", .int(files.lazy.filter { $0.state == .new }.count)),
            ])),
            ("lessons", .array(lessons.map(lessonJSON))),
            ("files", .array(files.map(materialJSON))),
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
        var newFiles: [(file: MaterialInput, course: Int64)] = []
        var nextLessons: [(course: CourseSnapshot, lesson: LessonInput)] = []
        var completed: [String] = []
        var newCounts: [Int64: Int] = [:]
        var toWatch: [Int64: Int] = [:]
    }

    static func homeFacts(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> HomeFacts {
        var f = HomeFacts()
        let byCourse = Dictionary(grouping: inputs.lessons, by: \.courseID)
        for c in s.courses.courses where c.isEnabled {
            let ordered = (byCourse[c.id] ?? []).sorted(by: lessonOrder)
            f.completed += ordered.filter(\.isDone).map(\.id)
            let left = ordered.filter { !$0.isDone }
            let started = left.first { $0.fraction > 0 }
            let leftMinutes = minutesLeft(ordered)
            f.minutes += leftMinutes
            f.rows += left
            let files = (inputs.materials[c.id] ?? []).filter { $0.state == .new }
            f.newFiles += files.map { ($0, c.id) }
            f.toWatchTotal += left.count
            f.newCounts[c.id] = left.filter(\.isNew).count + files.count
            f.toWatch[c.id] = left.count
            let next = started ?? left.first
            if let next { f.nextLessons.append((c, next)) }
            let latestFile = files.max { $0.modified < $1.modified }
            f.cards.append(.object([
                ("courseId", .int(c.id)), ("shortName", .string(c.shortName)), ("name", .string(c.displayName)),
                ("hueIndex", .int(hueIndex(c.id, s, inputs))),
                ("total", .int(ordered.count)), ("toWatch", .int(left.count)), ("hoursLeft", .int(hours(fromMinutes: leftMinutes))),
                ("newLessons", .int(left.filter(\.isNew).count)), ("newFiles", .int(files.count)),
                ("status", .string(status(toWatch: left.count, total: ordered.count))),
                ("nextLessonId", .string(next?.id)), ("markTargetLessonId", .string(left.last?.id)),
                ("hasLessons", .bool(!ordered.isEmpty)), ("lastFileName", .string(latestFile.map { $0.path.split(separator: "/").last.map(String.init) ?? $0.path })),
                ("histogram", .array(ordered.map { .object([("watched", .number($0.isDone ? 1 : min(max($0.fraction, 0), 1))), ("isNew", .bool($0.isNew && !$0.isDone))]) })),
            ]))
        }
        f.rows.sort { (lessonOrder($1, $0)) }
        f.newFiles.sort { $0.file.modified > $1.file.modified }
        return f
    }

    static func home(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        let f = homeFacts(s, inputs)
        return .document(generation: s.generation, [
            ("cards", .array(f.cards)),
            ("toWatchTotal", .int(f.toWatchTotal)), ("hoursTotal", .int(hours(fromMinutes: f.minutes))),
            ("lessonRows", .array(f.rows.prefix(lessonLimit).map(lessonJSON))),
            ("moreLessons", .int(max(0, f.rows.count - lessonLimit))),
            ("fileRows", .array(f.newFiles.prefix(fileLimit).map { item in
                .object([("courseId", .int(item.course)), ("file", materialJSON(item.file))])
            })),
            ("newFilesTotal", .int(f.newFiles.count)),
            ("toResolve", .int(inputs.pendingChoices.count)),
            ("completedLessonIds", .array(f.completed.sorted().map { .string($0) })),
        ])
    }

    static func tray(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        let f = homeFacts(s, inputs)
        let phase = s.sync.phase
        let icon = TrayIconState.from(phase, dataSaverPaused: inputs.dataSaverPaused, pendingChoices: !inputs.pendingChoices.isEmpty,
                                      recordingsSignInExpired: inputs.recordingsEnabled && inputs.polimiSignInNeeded)
        var progress: Double?
        if icon == .syncing, let p = s.sync.progress, p.total > 0 { progress = Double(p.completed) / Double(p.total) }
        let shell = ShellSyncState.resolve(.init(
            syncState: phase, isSyncActive: s.sync.isActive, dataSaverPaused: inputs.dataSaverPaused, pendingChoices: inputs.pendingChoices.count,
            recordingsEnabled: inputs.recordingsEnabled, polimiSignInNeeded: inputs.polimiSignInNeeded,
            lessonsToWatch: inputs.recordingsEnabled ? f.toWatchTotal : nil))
        let next = f.nextLessons.first.map { pair in
            ReadModelJSON.object([("courseId", .int(pair.course.id)), ("lessonId", .string(pair.lesson.id)), ("number", .int(pair.lesson.number.map(Int64.init))), ("title", .string(pair.lesson.title))])
        } ?? .null
        return .document(generation: s.generation, [
            ("icon", .string(icon.rawValue)), ("progress", progress.map { .number($0) } ?? .null),
            ("shellState", .string(shell.rawValue)), ("canStop", .bool(s.sync.isActive)),
            ("pendingChoices", .int(inputs.pendingChoices.count)), ("newFilesTotal", .int(f.newFiles.count)),
            ("toWatchTotal", .int(f.toWatchTotal)), ("hoursTotal", .int(hours(fromMinutes: f.minutes))),
            ("lastSyncAt", .date(inputs.lastSyncAt ?? s.sync.summary?.completedAt)), ("nextAutomaticRun", .date(s.sync.nextAutomaticRun)),
            ("nextLesson", next),
            ("courses", .array(s.courses.courses.filter(\.isEnabled).map { c in
                .object([("courseId", .int(c.id)), ("shortName", .string(c.shortName)), ("hueIndex", .int(hueIndex(c.id, s, inputs))),
                         ("newCount", .int(f.newCounts[c.id] ?? 0)), ("toWatch", .int(f.toWatch[c.id] ?? 0))])
            })),
        ])
    }

    // MARK: NEWS, PENDING_CHOICES, TOUR, NOTIFICATIONS

    static func news(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        let items = inputs.news.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        return .document(generation: s.generation, [
            ("counts", .object([
                ("all", .int(items.count)), ("lessons", .int(items.lazy.filter { $0.kind == .lesson }.count)),
                ("files", .int(items.lazy.filter { $0.kind != .lesson }.count)), ("toResolve", .int(inputs.pendingChoices.count)),
            ])),
            ("items", .array(items.map { n in
                .object([("id", .string(n.id)), ("courseId", .int(n.courseID)), ("kind", .string(n.kind.rawValue)), ("title", .string(n.title)),
                         ("folder", .string(n.folder)), ("detail", .string(n.detail)), ("date", .date(n.date))])
            })),
        ])
    }

    static func pendingChoices(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        .document(generation: s.generation, [
            ("count", .int(inputs.pendingChoices.count)),
            ("items", .array(inputs.pendingChoices.map { p in
                let parts = p.path.split(separator: "/").map(String.init)
                return .object([
                    ("id", .string(p.id)), ("kind", .string(p.kind.rawValue)), ("courseId", .int(p.courseID)), ("path", .string(p.path)),
                    ("name", .string(parts.last ?? p.path)), ("directory", .string(parts.dropLast().joined(separator: "/"))),
                    ("detectedAt", .date(p.detectedAt)), ("isLocallyModified", .bool(p.isLocallyModified)),
                    ("options", .array(p.options.map { .string($0) })),
                ])
            })),
        ])
    }

    static func tour(_ s: EngineSnapshot) -> ReadModelJSON {
        let lang = s.language
        let sceneName: (TourScene) -> String = { scene in
            switch scene {
            case .home: "home"
            case .course: "course"
            case .lecture: "lecture"
            case .news: "news"
            case .settingsLook: "settingsLook"
            case .helpMenu: "helpMenu"
            }
        }
        return .document(generation: s.generation, [
            ("stepCount", .int(TourSequence.stepCount)), ("finaleIndex", .int(TourSequence.finale)),
            ("steps", .array(TourSteps.all.map { step in
                .object([
                    ("index", .int(step.index)), ("id", .string(step.id)), ("title", .string(step.title.text(for: lang))),
                    ("body", .string(step.body.text(for: lang))), ("scene", .string(sceneName(step.scene))),
                    ("kicker", step.isWelcome || step.isFinale ? .null : .string(TourSequence.kicker(at: step.index).text(for: lang))),
                    ("nextLabel", .string(TourSequence.nextLabel(at: step.index).text(for: lang))),
                    ("interactive", .bool(step.interactive)), ("notification", .bool(step.notification)),
                    ("tags", .array(step.tags.map { tag in
                        .object([("title", .string(tag.title.text(for: lang))), ("side", .string("\(tag.side)")), ("order", .int(tag.order))])
                    })),
                ])
            })),
        ])
    }

    static func notifications(_ s: EngineSnapshot, _ inputs: PresentationInputs) -> ReadModelJSON {
        let acked = inputs.lastAcknowledgedNotificationID ?? 0
        let pending = inputs.notifications.filter { $0.id > acked }.sorted { $0.id < $1.id }
        return .document(generation: s.generation, [
            ("lastAcknowledgedId", .int(inputs.lastAcknowledgedNotificationID)),
            ("items", .array(pending.map { n in
                .object([("id", .int(n.id)), ("kind", .string(n.kind)), ("courseId", .int(n.courseID)),
                         ("title", .string(n.title.text(for: s.language))), ("body", .string(n.body.text(for: s.language))),
                         ("createdAt", .date(n.createdAt))])
            })),
        ])
    }
}
