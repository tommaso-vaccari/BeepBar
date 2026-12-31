@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation

/// The contract fixture states (#461). Names follow the boards in `scripts/windows/parity-boards.json` (#520)
/// without the `Win` prefix, and the Mac mockup boards (`docs/new-ui/design/boards`, `design` branch)
/// of the same name; a state with no board says so where it is built; `Fx.catalog` is the single list the recorder and the comparing test both read.
enum Fx {
    struct Entry {
        let model: ReadModelID
        let state: String
        let arg: Int64
        let json: ReadModelJSON
        var path: String { "\(model.name)/\(state).json" }
    }

    static let t0 = Date(timeIntervalSince1970: 1_797_600_000)  // 2026-12-18T13:20:00Z
    static func ago(_ hours: Double) -> Date { t0.addingTimeInterval(-hours * 3_600) }

    static func course(_ id: Int64, _ short: String, _ name: String, enabled: Bool = true) -> CourseSnapshot {
        CourseSnapshot(id: id, shortName: "\(id) - \(name)", abbreviation: short, displayName: name, title: name, sidebarName: name, folder: short, isEnabled: enabled, isVisible: true,
                       startDate: Date(timeIntervalSince1970: 1_790_000_000), endDate: nil, imageURL: nil, hueIndex: Int(id - 101))
    }

    static let courseList = [
        course(101, "NAML", "Numerical Analysis for Machine Learning"), course(102, "AMSC", "Advanced Methods for Scientific Computing"),
        course(103, "PC", "Parallel Computing"), course(104, "NMPDE", "Numerical Methods for PDEs", enabled: false),
    ]

    static func snapshot(generation: UInt64 = 7, language: AppLanguage = .italian, account: AccountState = .connected,
                         phase: EngineSyncState = .readyUnchecked, courses: [CourseSnapshot] = courseList,
                         edit: (inout EngineSnapshot) -> Void = { _ in }) -> EngineSnapshot {
        var settings = EngineSettings()
        settings.apply(.onboardingCompleted(true))
        settings.apply(.rootPath("C:\\Users\\student\\BeepBar"))
        settings.apply(.moodleSite("polimi"))
        settings.apply(.autoSync(true))
        settings.apply(.autoSyncInterval(3_600))
        settings.apply(.enabledCourses(Set(courses.filter(\.isEnabled).map(\.id))))
        var list = CoursesSnapshot()
        list.courses = courses
        list.freshness = .current
        var sync = SyncStatusSnapshot(phase: phase)
        sync.nextAutomaticRun = t0.addingTimeInterval(3_600)
        var snapshot = EngineSnapshot(
            generation: generation, language: language, settings: settings,
            account: AccountSnapshot(state: account, feedback: nil, isAuthenticating: false, userID: account == .connected ? 4242 : nil, accountEpoch: 1),
            courses: list, sync: sync, notifications: NotificationsSnapshot(), waitsCompleted: 0, lastRejection: nil, isShutDown: false)
        snapshot.materials.files = materials
        snapshot.agentDownloadsDefault = "C:\\Users\\student\\Downloads\\BeepBar"
        edit(&snapshot)
        return snapshot
    }

    static func lesson(_ id: String, _ course: Int64, _ n: Int, _ title: String, ageHours: Double, minutes: Int = 90, fraction: Double = 0,
                       done: Bool = false, new: Bool = false, known: Bool = true, watchlist: Bool = false) -> LessonInput {
        LessonInput(id: id, courseID: course, number: n, title: title, kind: "Lezione", date: ago(ageHours), minutes: minutes, fraction: fraction,
                    isDone: done, isNew: new, known: known, canEdit: known, inWatchlist: watchlist)
    }

    static func material(_ id: String, _ path: String, _ state: MaterialState = .synced, ageHours: Double = 30, bytes: Int64 = 120_000) -> MaterialInput {
        MaterialInput(id: id, path: path, modified: ago(ageHours), bytes: bytes, state: state, updatedOnMoodle: state == .new)
    }

    static var lessons: [LessonInput] {
        [lesson("l101-1", 101, 1, "Introduction", ageHours: 400, done: true),
         lesson("l101-2", 101, 2, "Gradient descent", ageHours: 300, fraction: 0.4, watchlist: true),
         lesson("l101-3", 101, 3, "Graph neural networks", ageHours: 100, new: true),
         lesson("l102-1", 102, 1, "Finite elements", ageHours: 200, done: true),
         lesson("l102-2", 102, 2, "Mesh generation", ageHours: 50, known: false)]
    }

    static var materials: [Int64: [MaterialInput]] {
        [101: [material("f1", "Slide/lezione-1.pdf", .new, ageHours: 5), material("f2", "Slide/lezione-2.pdf"), material("f3", "Esercizi/es1.zip")],
         102: [material("f4", "Dispense/notes.pdf", .new, ageHours: 3)],
         103: [material("f5", "Lab/main.cpp", .personal)]]
    }

    static var homeInputs: PresentationInputs {
        var inputs = PresentationInputs()
        inputs.lessons = lessons
        inputs.recordingsEnabled = true
        inputs.lastSyncAt = ago(2)
        inputs.newFiles = materials.mapValues { files in
            let new = files.filter { $0.state == .new }
            return NewFiles(count: new.count, first: new)
        }
        count(&inputs)
        return inputs
    }

    /// The tray's counts, as the saved summaries of these lessons would give them.
    static func count(_ inputs: inout PresentationInputs) {
        inputs.trayLessons = Dictionary(grouping: inputs.lessons, by: \.courseID).mapValues { lessons in
            let tally = CourseTally(lessons)
            let left = tally.left
            let next = tally.next
            return TrayLessons(toWatch: left.count, minutes: tally.minutesLeft, new: left.count { $0.isNew },
                               nextID: next?.id, nextNumber: next?.number, nextTitle: next?.title)
        }
    }

    static var pendingHomeInputs: PresentationInputs {
        var inputs = homeInputs
        inputs.lessonsStates[102] = .loading
        inputs.watchSummaries[102] = CourseWatchSummary(done: 4, total: 10, remainingMinutes: 540, unknownDurationCount: 0)
        inputs.needsPlaySignIn = [101]
        return inputs
    }

    static let choices: [PendingChoice] = [
        PendingChoice(id: "c1", kind: .conflict, courseID: 101, path: "NAML/Slide/lezione-2.pdf", detectedAt: ago(4), options: ["keepLocal", "useRemote"]),
        PendingChoice(id: "c2", kind: .remoteMoved, courseID: 102, path: "AMSC/Dispense/notes.pdf", detectedAt: ago(1), options: ["moveMine", "leaveHere"]),
    ]

    static func notification(_ id: Int64, _ kind: EngineNotificationKind, _ it: String, _ en: String, destination: NotificationDestination = .activity) -> EngineNotificationItem {
        EngineNotificationItem(id: id, kind: kind, title: BilingualText("Nuovi materiali", "New materials"), body: BilingualText(it, en), actionIds: ["open"],
                               destination: destination, createdAt: ago(Double(10 - id)), excluded: [], siteID: nil, rootID: nil)
    }

    static func summary(added: Int = 3, failures: Int = 0) -> SyncCompletionSummary {
        SyncCompletionSummary(completedAt: ago(2), added: added, updated: 1, unchanged: 120, preservedLocal: 0, conflicts: 0, failures: failures,
                              perCourse: [CourseSyncCount(courseID: 101, courseFolder: "NAML", added: added, updated: 1)])
    }

    static func endedRuns() -> [RunEnd] {
        [(2, RunTrigger.automatic, RunOutcome.serviceFailure(.connectivity)), (3, .manual, .completed(conflicts: 0, failures: 0))].map { n, trigger, outcome in
            RunEnd(operationID: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(n)")!, trigger: trigger, outcome: outcome,
                   generation: 7, summary: nil, pendingChoiceCount: nil)
        }
    }

    static func progress() -> SyncProgress {
        SyncProgress(completed: 120, total: 480, added: 3, updated: 1, preservedLocal: 0, unchanged: 116, conflicts: 0, failures: 0)
    }

    /// 500 files in one course: the B4 worst case.
    static func largestCourse() -> (EngineSnapshot, PresentationInputs) {
        let files = (0..<500).map { material("big\($0)", "Cartella \($0 % 20)/documento-\($0).pdf", $0 % 7 == 0 ? .new : .synced, ageHours: Double($0), bytes: Int64($0) * 1_024) }
        return (snapshot { $0.materials.files[101] = files }, homeInputs)
    }

    static func largeHome(courses: Int, lessonsPerCourse: Int) -> (EngineSnapshot, PresentationInputs) {
        var inputs = PresentationInputs()
        inputs.recordingsEnabled = true
        // Plain loops with typed values: as one expression the Windows compiler gives up on it.
        var enrolled: [CourseSnapshot] = []
        for c in 0..<courses {
            let courseId = Int64(101 + c)
            enrolled.append(course(courseId, "C\(c)", "Numerical Analysis for Machine Learning \(c)"))
            for n in 0..<lessonsPerCourse {
                let id: String = "2026:0\(58_000 + c):\(n)"
                let title: String = "Graph neural networks and message passing, part \(n)"
                let ageHours: Double = Double(lessonsPerCourse - n) * 12
                let fraction: Double = n % 5 == 0 ? 0.4 : 0
                inputs.lessons.append(lesson(id, courseId, n + 1, title, ageHours: ageHours, fraction: fraction, done: n % 3 == 0, new: n % 7 == 0))
            }
        }
        return (snapshot { $0.courses.courses = enrolled }, inputs)
    }

    static func entry(_ model: ReadModelID, _ state: String, arg: Int64 = 0, _ s: EngineSnapshot, _ inputs: PresentationInputs = PresentationInputs()) -> Entry {
        Entry(model: model, state: state, arg: arg, json: ReadModels.build(model, arg: arg, snapshot: s, inputs: inputs)!)
    }

    /// A plan of course 101 (folder NAML) by week. Paths are from the sync folder, as Core gives them.
    static func organizePlan(
        _ layout: CourseLayout = .week,
        moves: [(from: String, to: String)] = [
            ("Slides/lezione-1.pdf", "Settimana 01/lezione-1.pdf"), ("Slides/lezione-2.pdf", "Settimana 01/lezione-2.pdf"),
            ("Esercizi/es1.zip", "Settimana 01/es1.zip"), ("Slides/note.ipynb", "Settimana 01/note.ipynb"), ("Slides/lezione-10.pdf", "Settimana 10/lezione-10.pdf"),
        ],
        unmoved: [String] = ["programma.pdf", "Esercizi/miei appunti.md", "Settimana 01/es0.pdf"], waiting: Int = 0, kept: Int = 0, sameWeek: Bool = false
    ) -> CourseLayoutPreview {
        func path(_ inside: String) -> RelativePath { try! RelativePath("NAML/" + inside) }
        let rootID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        return CourseLayoutPreview(
            rootID: rootID, courseID: 101, layout: layout, moveEditedFiles: true,
            files: moves.enumerated().map { .init(remoteID: "r\($0.offset)", oldPath: path($0.element.from), newPath: path($0.element.to), isEdited: false) },
            trackedCount: moves.count + unmoved.count, waitingForAChoice: (0..<waiting).map { path("w\($0).pdf") }, keptEdited: (0..<kept).map { path("k\($0).pdf") },
            datesDoNotSeparateWeeks: sameWeek, unmoved: unmoved.map(path),
            move: PendingLayoutMove(id: rootID, rootID: rootID, courseID: 101, layout: layout, files: []), weekFolders: [:], fingerprint: "")
    }

    /// Course 101 with an archive of three lectures, two of them on the Watchlist with one the archive lost and a lesson added by link.
    static func recordings(_ language: AppLanguage = .italian, _ edit: (inout RecordingsSnapshot) -> Void = { _ in }) -> EngineSnapshot {
        let key = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
        func lecture(_ id: String, _ title: String, ageHours: Double) -> RecmanRecording {
            RecmanRecording(
                id: id, courseCode: key.courseCode, academicYear: key.academicYear, title: title, recordedAt: ago(ageHours), kind: "Lezione", duration: "90 min", size: nil,
                previewURL: URL(string: "https://\(RecmanURLPolicy.archiveHost)\(RecmanURLPolicy.archivePath)?evn_preview_link&transfer_id=\(id)")!)
        }
        let list = [lecture("a", "Introduction", ageHours: 400), lecture("b", "Gradient descent", ageHours: 300), lecture("c", "Graph neural networks", ageHours: 100)]
        return snapshot(language: language) { s in
            var r = RecordingsSnapshot()
            (r.isEnabled, r.access, r.canEditStudy, r.canAddLessons, r.keys) = (true, .ready, true, true, [101: key])
            r.listings[key] = CourseRecordings(recordings: list, seenIDs: ["a", "b"], updatedAt: ago(1))
            let entries = [RecordingWatchProgress.setManual(nil, done: true), RecordingWatchEntry(furthest: 0.4), RecordingWatchEntry.untouched]
            for (recording, entry) in zip(list, entries) { r.progress[RecordingsStudyState.identity(recording)] = entry }
            r.study.bookmarks = [list[1], list[2], lecture("gone", "Seminar", ageHours: 500)].map { .init(recording: $0, courseName: "NUMERICAL ANALYSIS") }
            r.study.bookmarks[2].unavailable = true
            r.added = ManualWebexLessons(lessons: [ManualWebexLesson(
                id: ManualWebexLesson.idPrefix + "1", title: "Recovery lecture", courseName: "ADVANCED METHODS",
                link: URL(string: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=abc123")!, addedAt: ago(20), courseID: 102)])
            edit(&r)
            s.recordings = r
        }
    }

    static func organize(_ language: AppLanguage = .italian, _ edit: (inout OrganizeSnapshot) -> Void) -> EngineSnapshot {
        snapshot(language: language) { s in
            var sheet = OrganizeSnapshot(courseID: 101, folder: "NAML")
            sheet.isLoading = false
            sheet.canPlan = true
            sheet.moduleNames = ["Slides", "Esercizi"]
            edit(&sheet)
            s.organize = sheet
        }
    }

    /// Module 110 of course 101: two files to move, one of them edited.
    static func modulePlan(_ folder: String? = "materiali/slide", name: String = "Slides", excluded: Int = 0, older: Int = 0) -> ModuleMovePreview {
        func file(_ name: String, edited: Bool) -> ModuleMoveFile {
            .init(
                remoteID: name, oldPath: try! RelativePath("NAML/Slides/" + name), newPath: try! RelativePath("NAML/\(folder ?? "Moodle")/" + name),
                source: .present(FileSnapshot(device: 1, inode: 1, sha256: edited ? "b" : "a")), baselineSHA256: "a", baselineRevision: "1", observedRevision: "1")
        }
        return ModuleMovePreview(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!, rootID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            courseID: 101, moduleID: 110, action: folder == nil ? .remove : .set, oldFolder: nil, newFolder: folder, lastKnownName: name,
            files: [file("lezione-1.pdf", edited: false), file("lezione-2.pdf", edited: true)],
            excludedRemoteIDs: (0..<excluded).map { "x\($0)" }, ownerlessBaselineCount: older, fingerprint: "")
    }

    static func moduleFolders(_ language: AppLanguage = .italian, _ edit: (inout ModuleFoldersSnapshot) -> Void) -> EngineSnapshot {
        snapshot(language: language) { s in
            var sheet = ModuleFoldersSnapshot(courseID: 101)
            sheet.isLoading = false
            sheet.rows = [
                ModulePathRuleRow(moduleID: 110, name: "Slides", moduleType: "folder", exposedFileCount: 12, trackedFileCount: 10, localFolder: nil, isAvailable: true),
                ModulePathRuleRow(moduleID: 111, name: "Esercizi", moduleType: "resource", exposedFileCount: 1, trackedFileCount: 1, localFolder: "materiali/esercizi", isAvailable: true),
                ModulePathRuleRow(moduleID: 90, name: "Laboratorio 2025", moduleType: "", exposedFileCount: 0, trackedFileCount: 1, localFolder: "lab", isAvailable: false),
                ModulePathRuleRow(moduleID: 112, name: "", placeholder: BilingualText("Modulo senza nome · ID 112", "Untitled module · ID 112"), moduleType: "url", exposedFileCount: 0, trackedFileCount: 0, localFolder: nil, isAvailable: true),
            ]
            edit(&sheet)
            s.moduleFolders = sheet
            // A usable folder, or nothing could be changed.
            s.settings.apply(.rootID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!))
            s.root.state = .authorized
        }
    }

    static var catalog: [Entry] {
        var out: [Entry] = []
        // HOME: AppHome / WinHome; HomeNoNew: WinHomeNoNew; Marked: AppMarked / WinMarked (#405 tick, #438 watchlist).
        out.append(entry(.home, "Home", snapshot(), homeInputs))
        var noNew = homeInputs
        noNew.newFiles = [:]
        noNew.recentFiles = [101: [material("r1", "Slide/lezione-2.pdf", ageHours: 30), material("r2", "Esercizi/es1.zip", ageHours: 52)],
                             102: [material("r3", "Dispense/notes.pdf", ageHours: 26)]]
        noNew.lessons = noNew.lessons.map { var l = $0; l.isNew = false; return l }
        out.append(entry(.home, "HomeNoNew", snapshot { $0.materials.files = [:] }, noNew))
        var marked = homeInputs
        marked.lessons = marked.lessons.map { var l = $0; if l.id == "l101-3" { l.isDone = true; l.fraction = 1; l.isNew = false; l.inWatchlist = true }; return l }
        out.append(entry(.home, "Marked", snapshot(), marked))
        // HomePending: no board; course 102 has no list yet and shows its saved counts (no play target), 101 needs sign-in.
        out.append(entry(.home, "HomePending", snapshot(), pendingHomeInputs))
        // COURSES: Unsync (AppUnsync), CourseRename (AppCourseRename), Loading (WinLoading).
        out.append(entry(.courses, "Unsync", snapshot(), homeInputs))
        out.append(entry(.courses, "CourseRename", snapshot { s in
            s.courses.renamingCourseID = 101
            s.courses.renameErrors[102] = BilingualText("Il nome è già in uso", "That name is already taken")
        }, homeInputs))
        out.append(entry(.courses, "Loading", snapshot(courses: []) { s in s.courses.freshness = .unknown; s.courses.isLoading = true }))
        // COURSE(id): Course (AppCourse), CourseExcluded, CourseOrganized.
        out.append(entry(.course, "Course", arg: 101, snapshot(), homeInputs))
        var edited = material("f1", "Slide/lezione-1.pdf", .excluded)
        edited.isLocallyModified = true
        let excluded = [edited, material("f2", "Slide/lezione-2.pdf", .trashed), material("f3", "Esercizi/es1.zip")]
        out.append(entry(.course, "CourseExcluded", arg: 101, snapshot { s in
            s.materials.files[101] = excluded
            s.materials.undo = BilingualText("«lezione-1.pdf» nel Cestino · non verrà più scaricato", "“lezione-1.pdf” in Trash · will no longer be downloaded")
            s.materials.undoDepth = 2
            // The one of another course is not this page's.
            s.sync.reportedExcludedUpdates = [
                ExcludedUpdate(remoteID: "f1", courseID: 101, fileName: "lezione-1.pdf", revision: "v2"),
                ExcludedUpdate(remoteID: "f2", courseID: 101, fileName: "lezione-2.pdf", revision: "v5"),
                ExcludedUpdate(remoteID: "f9", courseID: 102, fileName: "altro.pdf", revision: "v3"),
            ]
            s.sync.excludedUpdates = [s.sync.reportedExcludedUpdates[0], s.sync.reportedExcludedUpdates[2]]
        }, homeInputs))
        let organized = [material("f1", "Slide/Settimana 1/lezione-1.pdf"), material("f2", "Slide/Settimana 2/lezione-2.pdf"), material("f3", "Esercizi/Soluzioni/es1.zip")]
        out.append(entry(.course, "CourseOrganized", arg: 101, snapshot { $0.materials.files[101] = organized }, homeInputs))
        // CourseRenameExtension and CourseActionFailed: no board; the page's own words for a refused action, and a listing not read yet.
        out.append(entry(.course, "CourseRenameExtension", arg: 101, snapshot { $0.materials.problem = .extensionConfirmation }, homeInputs))
        out.append(entry(.course, "CourseActionFailed", arg: 101, snapshot(language: .english) { s in
            s.materials.files = [:]
            s.materials.loadingCourseID = 101
            s.materials.isBusy = true
            s.materials.problem = .local(.fileInUse)
        }, homeInputs))
        // CourseUnknownState: no board; one lesson state is unread, so counts and targets are hidden.
        out.append(entry(.course, "CourseUnknownState", arg: 102, snapshot(), homeInputs))
        // NEWS: AppNews / WinNews.
        var news = PresentationInputs()
        news.news = [
            NewsInput(id: "n2", courseID: 101, kind: .added, title: "lezione-1.pdf", folder: "Slide", detail: "Slide", date: ago(5)),
            NewsInput(id: "n1", courseID: 101, kind: .lesson, title: "Graph neural networks", detail: "Lezione 3", date: ago(5)),
            NewsInput(id: "n3", courseID: 102, kind: .updated, title: "notes.pdf", folder: "Dispense", detail: "Dispense", date: ago(27)),
            NewsInput(id: "n4", courseID: 103, kind: .failed, title: "main.cpp", folder: "Lab", detail: "Download non riuscito", date: ago(30)),
        ]
        out.append(entry(.news, "News", snapshot { $0.choices.items = choices }, news))
        // NewsSynced, HomeSynced: no board; as the engine fills them from the result of a sync, 101's listing read and 102's not.
        let synced = snapshot(phase: .partial(SyncCompletionSummary(
            completedAt: ago(2), added: 2, updated: 1, unchanged: 120, preservedLocal: 0, conflicts: 0, failures: 2, perCourse: [
                CourseSyncCount(courseID: 101, courseFolder: "NAML", added: 1, updated: 1, items: [
                    SyncedItem(id: "f1", name: "lezione-1.pdf", kind: .added), SyncedItem(id: "f2", name: "lezione-2.pdf", kind: .updated),
                ], failedItems: [FailedSyncItem(id: "f6", name: "lezione-3.pdf", reason: "Download non riuscito")],
                movedItems: [MovedSyncItem(id: "f3", name: "es1.zip", folder: "Esercizi", outcome: .moved),
                             MovedSyncItem(id: "f7", name: "es2.zip", folder: "Esercizi", outcome: .keptEdited)]),
                CourseSyncCount(courseID: 102, courseFolder: "AMSC", added: 1, updated: 0, items: [SyncedItem(id: "f8", name: "notes.pdf", kind: .added)]),
                CourseSyncCount(courseID: 103, courseFolder: "PC", added: 0, updated: 0, courseFailure: "Corso non accessibile su WeBeep."),
            ]))) { $0.materials.files[102] = nil }
        out.append(entry(.news, "NewsSynced", synced, PresentationInputs(synced, for: .news)))
        out.append(entry(.home, "HomeSynced", synced, PresentationInputs(synced, for: .home)))
        // PENDING_CHOICES: TrayPending (WinTrayPending, parity-boards.json); Empty has no board.
        out.append(entry(.pendingChoices, "TrayPending", snapshot(phase: .conflicts(2, nil)) { $0.choices.items = choices }))
        out.append(entry(.pendingChoices, "Empty", snapshot()))
        out.append(entry(.pendingChoices, "Resolving", snapshot(phase: .conflicts(2, nil)) { $0.choices.items = choices; $0.choices.resolvingID = choices[0].id }))
        out.append(entry(.pendingChoices, "LeftOpen", snapshot(phase: .conflicts(2, nil)) { s in
            s.choices.items = choices
            s.choices.feedback = BilingualText("Il file locale è cambiato. Conflitto lasciato aperto.", "The local file changed. Conflict left open.")
        }))
        out.append(entry(.pendingChoices, "Recovering", snapshot(phase: .starting) { $0.choices.isRecovering = true; $0.choices.hasPendingModuleMoves = true }))
        // SETTINGS: AppSettings / WinSettings, AppSettingsSync.
        out.append(entry(.settings, "Settings", snapshot()))
        out.append(entry(.settings, "SettingsSync", snapshot(language: .english) { s in
            var settings = s.settings
            settings.apply(.autoSync(false)); settings.apply(.dataSaver(true)); settings.apply(.notificationsEnabled(false)); settings.apply(.autoSyncInterval(28_800))
            settings.apply(.agentDownloadsDir("D:\\Agent"))
            s.settings = settings
        }))
        out.append(entry(.settings, "SettingsRecordings", recordings { r in
            (r.email, r.sessionExpiresAt, r.canForgetStudyData) = (PolimiEmail("mario.rossi@mail.polimi.it"), ago(-120), true)
            r.studyDeletionFailed = true
        }))
        // ACCOUNT: SettingsAccount, Onboarding1 (not connected), TrayWebeep (expired).
        var named = PresentationInputs()
        named.displayName = "Mario Rossi"
        out.append(entry(.account, "SettingsAccount", snapshot(), named))
        let checks: [(String, CredentialCheck)] = [("CheckRunning", .running), ("CheckVerified", .verified), ("CheckFailed", .failed(.network(.offline)))]
        for (name, check) in checks { out.append(entry(.account, name, snapshot { $0.account.credentialCheck = check }, named)) }
        out.append(entry(.account, "CheckRejected", snapshot(account: .expired) { $0.account.credentialCheck = .failed(.invalidToken) }))
        out.append(entry(.account, "Onboarding1", snapshot(account: .notConnected, phase: .loginRequired)))
        out.append(entry(.account, "TrayWebeep", snapshot(account: .expired) { s in s.account.feedback = BilingualText("Accesso scaduto", "Sign-in expired") }))
        // SYNC_STATUS and TRAY share the MenuPanel / WinTray boards.
        let states: [(String, EngineSyncState, (inout EngineSnapshot) -> Void, (inout PresentationInputs) -> Void)] = [
            ("Tray", .synced(summary()), { _ in }, { _ in }),
            ("TraySyncing", .syncing, { s in s.sync.progress = progress(); s.sync.activeOperationID = UUID(uuidString: "00000000-0000-0000-0000-000000000001"); s.sync.recentRuns = endedRuns() }, { _ in }),
            ("TrayPending", .conflicts(2, summary()), { $0.choices.items = choices }, { _ in }),
            ("TrayPolimi", .synced(summary()), { _ in }, { $0.polimiSignInNeeded = true }),
            ("TrayWebeep", .failed(.authenticationExpired), { _ in }, { _ in }),
            ("TrayOffline", .failed(.connectivity), { s in s.sync.schedule.isWanted = true; s.sync.schedule.retryPending = true }, { _ in }),
            ("TraySaver", .readyUnchecked, { s in s.sync.schedule.isWanted = true; s.sync.schedule.retryPending = true; s.sync.schedule.pause = .dataSaver(.hotspot) }, { _ in }),
            ("TrayIncomplete", .partial(summary(failures: 2)), { _ in }, { _ in }),
            ("TrayNoFolder", .needsFolder, { _ in }, { _ in }),
            ("TrayNoRec", .synced(summary()), { _ in }, { $0.recordingsEnabled = false }),
            ("TrayCaughtUp", .synced(SyncCompletionSummary(completedAt: ago(2), added: 0, updated: 0, unchanged: 100, preservedLocal: 0, conflicts: 0, failures: 0)), { $0.materials.files = [:] },
             { $0.lessons = $0.lessons.map { var l = $0; l.isDone = true; return l } }),
        ]
        for (name, phase, editSnapshot, editInputs) in states {
            var inputs = homeInputs
            editInputs(&inputs)
            count(&inputs)
            let s = snapshot(phase: phase, edit: editSnapshot)
            out.append(entry(.tray, name, s, inputs))
            out.append(entry(.syncStatus, name, s, inputs))
        }
        // TrayCancelling has no board of its own (the tray boards show no cancelling state).
        out.append(entry(.syncStatus, "TrayCancelling", snapshot(phase: .cancelling) { s in s.sync.progress = progress() }))
        // TOUR: no board exists (parity-boards.json has no tour board); one document per language.
        out.append(entry(.tour, "Tour", snapshot()))
        out.append(entry(.tour, "TourEnglish", snapshot(language: .english)))
        // SITES: the catalogue itself, so a new university shows up in the review of its fixture.
        out.append(entry(.sites, "Sites", snapshot()))
        // STUDY_TIMER (#951): one state each of the three modes, with the alert a deadline leaves.
        func timer(_ state: String, language: AppLanguage = .italian, _ edit: (inout StudyTimerSnapshot) -> Void) {
            out.append(entry(.studyTimer, state, snapshot(language: language) { edit(&$0.studyTimer) }))
        }
        timer("Idle") { _ in }
        timer("CountdownRunning") {
            $0.session = StudyTimerSession(mode: .countdown, status: .running, duration: 3_000)
            $0.session?.endsAt = t0.addingTimeInterval(1_800)
            $0.countdownMinutes = 50
        }
        timer("StopwatchPaused") {
            $0.session = StudyTimerSession(mode: .stopwatch, status: .paused)
            $0.session?.elapsed = 754
        }
        timer("PomodoroBreak", language: .english) {
            $0.session = StudyTimerSession(mode: .pomodoro, status: .running, phase: .longBreak, duration: 900)
            $0.session?.endsAt = t0.addingTimeInterval(900)
            $0.session?.completedStudies = 4
            $0.alert = StudyTimerAlert(id: 7, kind: .studyFinished, nextPhase: .longBreak, at: t0)
        }
        timer("PomodoroAwaiting") {
            $0.session = StudyTimerSession(mode: .pomodoro, status: .awaitingStart, phase: .study, duration: 1_500)
            $0.session?.remaining = 1_500
            $0.session?.completedStudies = 1
        }
        // NOTIFICATIONS (#462): empty, pending, multiple, acknowledged. WinNotifica is the toast board.
        out.append(entry(.notifications, "Empty", snapshot()))
        let first = notification(1, .newMaterials, "3 nuovi file in NAML", "3 new files in NAML")
        let second = notification(2, .excludedUpdates, "1 file aggiornato in AMSC", "1 file updated in AMSC")
        let third = notification(3, .conflicts, "Serve una tua scelta", "Your choice is needed", destination: .conflicts)
        out.append(entry(.notifications, "Pending", snapshot { s in s.notifications.items = [first]; s.notifications.lastID = 1 }))
        out.append(entry(.notifications, "Multiple", snapshot { s in s.notifications.items = [first, second, third]; s.notifications.lastID = 3 }))
        out.append(entry(.notifications, "Recordings", snapshot { s in
            s.notifications.items = [notification(4, .newRecordings, "2 nuove registrazioni", "2 new recordings", destination: .recordings),
                                     notification(5, .recordingsSignInExpired, "Accesso al Politecnico scaduto", "Polimi sign-in expired", destination: .recordings)]
            s.notifications.lastID = 5
        }))
        // After the host acknowledged ids 1 and 2: the engine drops them and keeps `lastId`.
        out.append(entry(.notifications, "Acknowledged", snapshot { s in s.notifications.items = [third]; s.notifications.lastID = 3 }))
        // ORGANIZE (#658): the steps of AppSheetOrganize and AppOrganize2 to 4. No board shows a closed sheet, the
        // first read or a problem.
        out.append(entry(.organize, "Closed", snapshot()))
        out.append(entry(.organize, "Loading", organize { $0.isLoading = true; $0.canPlan = false; $0.moduleNames = [] }))
        out.append(entry(.organize, "SheetOrganize", organize { _ in }))
        for (state, language) in [("Organize2", AppLanguage.italian), ("Organize2English", .english)] {
            out.append(entry(.organize, state, organize(language) {
                $0.step = .preview; $0.target = .week; $0.plan = organizePlan(waiting: 1, kept: 2, sameWeek: true); $0.planID = 3
            }))
        }
        out.append(entry(.organize, "OrganizeProblem", organize { $0.step = .preview; $0.target = .week; $0.problem = OrganizeCopy.stale; $0.canPlan = false; $0.moduleNames = [] }))
        out.append(entry(.organize, "Organize3", organize {
            $0.step = .moving; $0.target = .week; $0.plan = organizePlan(); $0.planID = 3; $0.isLoading = true; $0.movedFiles = 2; $0.isCommitted = true
        }))
        out.append(entry(.organize, "Organize4", organize { $0.step = .done; $0.current = .week; $0.target = .week; $0.movedFiles = 5; $0.previous = .webeep }))
        // TICKS (#918): one lesson saved, one failed whose «Annulla» can be pressed again.
        out.append(entry(.ticks, "Ticks", snapshot { s in
            s.recordings.ticks.since = 2
            s.recordings.ticks.last = 4
            s.recordings.ticks.lessons = ["2026:058167:a": .init(serial: 3, saved: true, canUndo: true), "2026:058167:b": .init(serial: 4, saved: false, canUndo: true)]
        }))
        out.append(entry(.ticks, "TicksNone", snapshot()))
        // WATCHLIST, and what the archive says on the course page (#488).
        out.append(entry(.watchlist, "Watchlist", recordings()))
        out.append(entry(.watchlist, "WatchlistEmpty", snapshot { ($0.recordings.isEnabled, $0.recordings.access, $0.recordings.canEditStudy, $0.recordings.canAddLessons) = (true, .ready, true, true) }))
        out.append(entry(.watchlist, "WatchlistSignIn", recordings(.english) { ($0.access, $0.signInProblem, $0.listings, $0.progress) = (.needsSignIn, .unavailable, [:], [:]) }))
        out.append(entry(.watchlist, "WatchlistOff", snapshot()))
        let listed = recordings()
        let failed = recordings { r in
            for key in r.listings.keys {
                r.listings[key]?.recordings = nil
                r.listings[key]?.problem = .unavailable
            }
        }
        out.append(entry(.course, "CourseRecordings", arg: 101, listed, PresentationInputs(listed)))
        out.append(entry(.course, "CourseRecordingsFailed", arg: 101, failed, PresentationInputs(failed)))
        out.append(entry(.home, "HomeRecordings", listed, PresentationInputs(listed)))
        // PLAYBACK (#488).
        let player = PlaybackSnapshot(lessonID: "2026:058167:b", courseID: 101, title: "Gradient descent", streamID: 3)
        var playing = recordings { r in
            r.playback = player
            r.playback?.phase = .ready
            r.playback?.stream = URL(string: "https://example.invalid/stream.m3u8")
            (r.playback!.startAt, r.playback!.duration) = (900, 5_400)
            r.link = LessonLink(lessonID: player.lessonID, url: URL(string: "https://example.invalid/recording/b/playback"))
        }
        let week = WeekLayout.weekStart(of: playing.recordings.recording(player.lessonID)!.recordedAt)
        playing.materials.files[101] = [("in", "\(week) · Settimana/slides.pdf", MaterialState.synced), ("trashed", "\(week) · Settimana/old.pdf", .trashed), ("other", "Esami/slides.pdf", .synced)]
            .map { MaterialInput(id: $0.0, path: $0.1, modified: .distantPast, bytes: 1, state: $0.2) }
        out.append(entry(.playback, "Playback", playing))
        out.append(entry(.playback, "PlaybackOpening", recordings { ($0.playback, $0.link) = (player, LessonLink(lessonID: "2026:058167:a")) }))
        out.append(entry(.playback, "PlaybackStopped", recordings(.english) { r in
            r.playback = player
            r.playback?.phase = .stopped
            r.playback?.problem = RecordingsProblem.unavailable.message
            r.link = LessonLink(lessonID: player.lessonID, problem: RecordingsProblem.unavailable.message)
        }))
        out.append(entry(.playback, "PlaybackNone", snapshot()))
        // MODULE_FOLDERS (#658), after the Mac's ModuleDestinationsSheet: no board shows it.
        out.append(entry(.moduleFolders, "Closed", snapshot()))
        out.append(entry(.moduleFolders, "Loading", moduleFolders { $0.isLoading = true; $0.rows = [] }))
        for (state, language) in [("Rules", AppLanguage.italian), ("RulesEnglish", .english)] {
            out.append(entry(.moduleFolders, state, moduleFolders(language) { $0.plan = modulePlan(excluded: 1, older: 2) }))
        }
        out.append(entry(.moduleFolders, "Working", moduleFolders { $0.plan = modulePlan(nil, name: ""); $0.isWorking = true }))
        out.append(entry(.moduleFolders, "Problem", moduleFolders { $0.problem = ModulePathMigrationError.planChanged.bilingualMessage }))
        // ROOT (#670), after the Mac's RootPromptDialog.
        out.append(entry(.root, "InUse", snapshot { $0.root.state = .authorized }))
        for (state, language) in [("Confirm", AppLanguage.italian), ("ConfirmEnglish", .english)] {
            out.append(entry(.root, state, snapshot(language: language) { s in
                s.root.state = .needsConfirmation(.folderNotEmpty)
                s.root.confirmation = RootConfirmation(path: "/Users/test/Università", reason: .folderNotEmpty, userID: 4242, siteID: "polimi", generation: 3)
                s.account.displayName = "Ada Prova"
            }))
        }
        out.append(entry(.root, "OtherOwner", snapshot { $0.root.state = .differentOwner }))
        out.append(entry(.root, "RecoveryFailed", snapshot { $0.root.state = .unavailable(.recoveryFailed) }))
        return out
    }
}
