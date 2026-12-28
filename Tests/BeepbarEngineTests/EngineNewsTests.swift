import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// NEWS, and the new files of HOME and TRAY, from the last sync's result (`EngineSnapshot.sync.summary`).
@Suite(.timeLimit(.minutes(1)))
struct EngineNewsTests {
    private static func added(_ id: String, _ name: String? = nil) -> SyncedItem { SyncedItem(id: id, name: name ?? "\(id).pdf", kind: .added) }
    private static func updated(_ id: String) -> SyncedItem { SyncedItem(id: id, name: "\(id).pdf", kind: .updated) }

    private static func course(_ id: Int64, _ folder: String, _ items: [SyncedItem] = [], failed: [FailedSyncItem] = [], failure: String? = nil,
                               moved: [MovedSyncItem] = []) -> CourseSyncCount {
        CourseSyncCount(courseID: id, courseFolder: folder, added: items.count { $0.kind == .added }, updated: items.count { $0.kind == .updated },
                        items: items, failedItems: failed, courseFailure: failure, movedItems: moved)
    }

    private static func summary(_ courses: [CourseSyncCount]) -> SyncCompletionSummary {
        SyncCompletionSummary(completedAt: Fx.ago(2), added: courses.reduce(0) { $0 + $1.added }, updated: courses.reduce(0) { $0 + $1.updated },
                              unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: courses)
    }

    private static func synced(_ courses: [CourseSyncCount], language: AppLanguage = .italian, files: [Int64: [MaterialInput]] = [:],
                               _ edit: (inout EngineSnapshot) -> Void = { _ in }) -> EngineSnapshot {
        Fx.snapshot(language: language, phase: .synced(summary(courses))) { s in
            s.materials.files = files
            edit(&s)
        }
    }

    /// As a host reads it: through the cache, with the engine's own inputs.
    private static func read(_ model: ReadModelID, _ s: EngineSnapshot) throws -> [String: Any] {
        let json = try #require(ReadModelCache().read(model, snapshot: s))
        return try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private static func rows(_ document: [String: Any], _ key: String = "items") throws -> [[String: Any]] { try #require(document[key] as? [[String: Any]]) }
    private static func texts(_ rows: [[String: Any]], _ key: String) -> [String] { rows.compactMap { $0[key] as? String } }
    private static func files(_ home: [String: Any], _ key: String = "fileRows") throws -> [[String: Any]] {
        try rows(home, key).map { try #require($0["file"] as? [String: Any]) }
    }

    // MARK: NEWS

    @Test func everyKindOfChangeIsANewsItemInTheOrderOfTheResult() throws {
        let moved = [MovedSyncItem(id: "m", name: "m.pdf", folder: "Lab 1", outcome: .moved), MovedSyncItem(id: "r", name: "r.pdf", folder: "", outcome: .moved),
                     MovedSyncItem(id: "k", name: "k.pdf", folder: "Lab 2", outcome: .keptEdited)]
        let s = Self.synced([
            Self.course(101, "NAML", [Self.added("a"), Self.updated("b")], failed: [FailedSyncItem(id: "f", name: "f.pdf", reason: "Disco pieno")], moved: moved),
            Self.course(102, "AMSC", failure: "Corso non accessibile"), Self.course(103, "PC"),
        ])
        let news = try Self.read(.news, s)
        let items = try Self.rows(news)
        #expect(Self.texts(items, "kind") == ["added", "updated", "moved", "moved", "moved", "failed", "failed"])
        #expect(Self.texts(items, "title") == ["a.pdf", "b.pdf", "m.pdf", "r.pdf", "k.pdf", "f.pdf", "Corso non raggiungibile"])
        #expect(Self.texts(items, "folder") == ["NAML", "NAML", "Lab 1", "NAML", "NAML", "NAML", "AMSC"])
        #expect(Self.texts(items, "detail") == [
            "NAML", "NAML", "Spostato in “Lab 1”, come su WeBeep", "Spostato nella cartella del corso, come su WeBeep",
            "Su WeBeep ora è in “Lab 2”. L’hai modificato: scegli in Novità, sotto Da risolvere, se spostarlo", "Disco pieno", "Corso non accessibile",
        ])
        #expect(Self.texts(items, "id") == ["101/file/a", "101/file/b", "101/moved/m", "101/moved/r", "101/moved/k", "101/failed/f", "102/failure/"])
        #expect(items.compactMap { $0["courseId"] as? Int } == [101, 101, 101, 101, 101, 101, 102])
        #expect(Set(Self.texts(items, "date")) == [ReadModelJSON.iso8601(Fx.ago(2))])
        // The badge of the files leaves out moves and failures.
        let counts = try #require(news["counts"] as? [String: Int])
        #expect(counts == ["all": 7, "lessons": 0, "files": 2, "toResolve": 0])
    }

    @Test func theTextsFollowTheLanguageAndThePlatformOfTheSnapshot() throws {
        let moved = [MovedSyncItem(id: "m", name: "m.pdf", folder: "Lab 1", outcome: .moved), MovedSyncItem(id: "k", name: "k.pdf", folder: "", outcome: .keptEdited)]
        let s = Self.synced([Self.course(101, "NAML", failure: "x", moved: moved)], language: .english)
        let items = try Self.rows(try Self.read(.news, s))
        #expect(items.first?["title"] as? String == "Course could not be read")
        #expect(Self.texts(items, "detail") == [
            "x", "Moved to “Lab 1”, as on WeBeep", "Now in the course folder on WeBeep. You edited it: choose whether to move it under To Resolve in What’s New",
        ])
    }

    @Test func idsAreUniqueAndTheSameAtEveryBuild() throws {
        // The same remote id twice in a run, both updated and moved, and in two courses.
        let s = Self.synced([
            Self.course(101, "NAML", [Self.added("x"), Self.added("x"), Self.updated("y")], moved: [MovedSyncItem(id: "y", name: "y.pdf", folder: "", outcome: .moved)]),
            Self.course(102, "AMSC", [Self.added("x")]),
        ])
        let ids = Self.texts(try Self.rows(try Self.read(.news, s)), "id")
        #expect(ids.count == 5 && Set(ids).count == 5)
        #expect(ids == Self.texts(try Self.rows(try Self.read(.news, s)), "id"))
    }

    /// The Windows app splits an id at its first two slashes and plays or opens what follows (#932): the format is a
    /// contract, also for an id with slashes of its own and for the `#2` of a repeat.
    @Test func anIdIsCourseKindAndTheIdOfTheThingItNames() throws {
        let s = Self.synced([
            Self.course(101, "NAML", [Self.added("a/b"), Self.added("a/b")], failed: [FailedSyncItem(id: "f/1", name: "f.pdf", reason: "x")],
                        moved: [MovedSyncItem(id: "m/2", name: "m.pdf", folder: "", outcome: .moved)]),
            Self.course(102, "AMSC", failure: "x"),
        ])
        #expect(Self.texts(try Self.rows(try Self.read(.news, s)), "id")
            == ["101/file/a/b", "101/file/a/b#2", "101/moved/m/2", "101/failed/f/1", "102/failure/"])
    }

    @Test func withoutAResultThereIsNoNews() throws {
        for phase: EngineSyncState in [.readyUnchecked, .syncing, .failed(.connectivity), .loginRequired] {
            let news = try Self.read(.news, Fx.snapshot(phase: phase))
            #expect(try Self.rows(news).isEmpty, "\(phase)")
        }
    }

    @Test func aNewLessonIsNewsWithItsNumberAndDay() throws {
        let day = Fx.ago(100).formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(AppLanguage.english.locale))
        var s = Fx.recordings(.english)
        s.sync.phase = .synced(Self.summary([Self.course(101, "NAML", [Self.added("a")])]))
        let news = try Self.read(.news, s)
        let items = try Self.rows(news)
        #expect(Self.texts(items, "id") == ["101/file/a", "101/lesson/2026:058167:c"], "the newest first")
        try #require(items.count == 2)
        #expect(items[1]["title"] as? String == "Lesson 3 · Graph neural networks" && items[1]["detail"] as? String == day)
        #expect(items[1]["kind"] as? String == "lesson" && items[1]["date"] as? String == ReadModelJSON.iso8601(Fx.ago(100)))
        #expect((news["counts"] as? [String: Int])?["lessons"] == 1)
        // Two courses with one archive list the same lesson twice.
        s.recordings.keys[102] = s.recordings.keys[101]
        #expect(Self.texts(try Self.rows(try Self.read(.news, s)), "id") == ["101/file/a", "101/lesson/2026:058167:c", "102/lesson/2026:058167:c"])
        s.recordings.isEnabled = false
        #expect(try Self.rows(try Self.read(.news, s)).count == 1)
    }

    // MARK: HOME

    @Test func homeCountsTheNewFilesOfCoursesNobodyOpened() throws {
        let s = Self.synced([
            Self.course(101, "NAML", (0..<9).map { Self.added("a\($0)") } + [Self.updated("u")]), Self.course(102, "AMSC", [Self.added("b", "notes.ipynb")]),
        ])
        let home = try Self.read(.home, s)
        #expect(home["newFilesTotal"] as? Int == 10)
        let files = try Self.files(home)
        #expect(Self.texts(files, "id") == (0..<6).map { "a\($0)" } && Set(Self.texts(files, "state")) == ["new"])
        #expect(Set(Self.texts(files, "modified")) == [ReadModelJSON.iso8601(Fx.ago(2))], "a new file carries the time of the sync")
        let cards = try Self.rows(home, "cards")
        #expect(cards.compactMap { $0["newFiles"] as? Int } == [9, 1, 0])
        #expect(cards.map { $0["lastFileName"] as? String } == ["a0.pdf", "notes.ipynb", nil])
    }

    /// Once the listing is read it says where the file is, and leaves out what was excluded or is gone.
    @Test func aListingGivesThePathAndLeavesOutExcludedFiles() throws {
        let listing = [Fx.material("a", "Slide/renamed.pdf", ageHours: 1), Fx.material("b", "Slide/b.pdf", .excluded), Fx.material("old", "Slide/old.pdf", ageHours: 90)]
        let s = Self.synced([Self.course(101, "NAML", [Self.added("a"), Self.added("b"), Self.added("gone")])], files: [101: listing])
        let home = try Self.read(.home, s)
        #expect(home["newFilesTotal"] as? Int == 1)
        let files = try Self.files(home)
        #expect(Self.texts(files, "path") == ["Slide/renamed.pdf"] && Self.texts(files, "modified") == [ReadModelJSON.iso8601(Fx.ago(2))])
        #expect(files.first?["bytes"] as? Int == 120_000)
        #expect(Self.texts(try Self.files(home, "otherFileRows"), "id") == ["old"], "the recent ones top it up")
    }

    @Test func withNothingNewHomeShowsTheRecentFiles() throws {
        var pending = Fx.material("p", "Slide/pending.pdf", ageHours: 1)
        pending.rootPath = try RelativePath("NAML/Slide/pending.pdf")
        let listing = (0..<8).map { Fx.material("r\($0)", "Slide/r\($0).pdf", ageHours: Double(20 - $0)) }
            + [Fx.material("x", "Slide/x.pdf", .excluded, ageHours: 1), Fx.material("local:.git/config", ".git/config", .personal, ageHours: 1), pending]
        let choice = PendingChoice(id: "c", kind: .conflict, courseID: 101, path: "NAML/Slide/pending.pdf", detectedAt: Fx.ago(1), options: [])
        // 102 was never opened: what the sync updated there is all that is known.
        let s = Self.synced([Self.course(102, "AMSC", [Self.updated("u")])], files: [101: listing]) { $0.choices.items = [choice] }
        let home = try Self.read(.home, s)
        #expect(home["newFilesTotal"] as? Int == 0)
        #expect(Self.texts(try Self.files(home), "id") == ["u", "r7", "r6", "r5", "r4"])
    }

    // MARK: TRAY

    @Test func theTrayCountsWhatTheSyncAdded() throws {
        let s = Self.synced([Self.course(101, "NAML", [Self.added("a"), Self.added("b"), Self.updated("u")]), Self.course(104, "NMPDE", [Self.added("c")])],
                            files: [101: [Fx.material("b", "b.pdf", .excluded)]])
        let tray = try Self.read(.tray, s)
        // 104 is not synced any more. The panel's count is the run's, exclusions or not (4.0.x).
        #expect(tray["newFilesTotal"] as? Int == 2)
        #expect(try Self.rows(tray, "courses").compactMap { $0["newCount"] as? Int } == [2, 0, 0])
    }

    /// All lessons seen and nothing added; a file that moved is not a new one.
    @Test func whenAllIsSeenTheTrayCountsNothing() throws {
        var s = Fx.recordings { r in
            r.keys = [101: r.keys[101]!]
            r.added = ManualWebexLessons()
            for recording in r.listings.values.flatMap({ $0.recordings ?? [] }) { r.progress[RecordingsStudyState.identity(recording)] = RecordingWatchProgress.setManual(nil, done: true) }
            r.summaries[r.keys[101]!] = CourseWatchSummary(done: 3, total: 3, remainingMinutes: 0, unknownDurationCount: 0)
        }
        s.sync.phase = .synced(Self.summary([Self.course(101, "NAML", moved: [MovedSyncItem(id: "m", name: "m.pdf", folder: "", outcome: .moved)])]))
        let tray = try Self.read(.tray, s)
        try #require(tray["shellState"] as? String == "caughtup")
        #expect(tray["newFilesTotal"] as? Int == 0)
        #expect(try Self.rows(tray, "courses").compactMap { $0["newCount"] as? Int } == [0, 0, 0])
    }

    /// What was opened leaves the sidebar's badges only (#384, #933): the panel's and Home's counts stay.
    @Test func whatWasLookedAtLeavesTheBadgesButNotTheTotals() throws {
        let courses = [Self.course(101, "NAML", [Self.added("a"), Self.added("b"), Self.updated("u")]), Self.course(102, "AMSC", [Self.added("c")])]
        let identity = SyncSummaryIdentity(Self.summary(courses))
        let s = Self.synced(courses) { $0.fileNewsSeen.openCourse(101, summary: identity) }
        var tray = try Self.read(.tray, s)
        #expect(try Self.rows(tray, "courses").compactMap { $0["newCount"] as? Int }.prefix(2) == [0, 1])
        #expect(tray["newFilesTotal"] as? Int == 3 && tray["fileNewsSeen"] as? Bool == false)
        #expect(try Self.read(.home, s)["newFilesTotal"] as? Int == 3)

        var opened = s
        opened.fileNewsSeen.openNews(summary: identity)
        tray = try Self.read(.tray, opened)
        #expect(tray["fileNewsSeen"] as? Bool == true)
        #expect(try Self.rows(try Self.read(.news, opened)).count == 4, "the page still lists them")

        // Another result: what was looked at says nothing about it.
        var next = opened
        next.sync.phase = .synced(Self.summary([Self.course(101, "NAML", [Self.added("d")])]))
        tray = try Self.read(.tray, next)
        #expect(try Self.rows(tray, "courses").compactMap { $0["newCount"] as? Int }.first == 1)
        #expect(tray["fileNewsSeen"] as? Bool == false)
    }

    /// What's New's badge is then `counts.lessons`, so every row of the sync, whatever its course or kind, must be one of
    /// the others: a course not synced any more, a failure without a file, an excluded file, the same id twice.
    @Test func theRowsOfTheSyncAreAllButTheLessons() throws {
        var s = Fx.recordings()
        s.sync.phase = .synced(Self.summary([
            Self.course(101, "NAML", [Self.added("a"), Self.added("a")], failed: [FailedSyncItem(id: "f", name: "f.pdf", reason: "x")]),
            Self.course(104, "NMPDE", [Self.added("c")]), Self.course(102, "AMSC", failure: "x"),
        ]))
        s.materials.files = [101: [Fx.material("a", "a.pdf", .excluded)]]
        let counts = try #require(try Self.read(.news, s)["counts"] as? [String: Int])
        let lessons = try #require(counts["lessons"]), all = try #require(counts["all"])
        #expect(lessons > 0 && all - lessons == 5)
    }

    // MARK: The engine

    @Test func theEngineKeepsWhatWasOpenedAndIgnoresARepeat() async throws {
        let saved = Self.summary([Self.course(1, "Analisi I", [Self.added("a")])])
        let h = try await RunHarness.make { install in
            EngineSettings.setLastSuccessfulSummary(try JSONEncoder().encode(saved), in: install.fakes.settings, root: install.rootID)
            EngineSettings.setLastSuccessfulReconciliation(saved.completedAt, in: install.fakes.settings, root: install.rootID)
        }
        defer { h.remove() }
        await h.until { $0.sync.summary != nil }
        #expect(h.engine.submit(.markFileNewsSeen(courseID: 0)) == .invalidArgument)

        await h.run(.markFileNewsSeen(courseID: 1))
        await h.run(.markFileNewsSeen(courseID: nil))
        #expect(try Self.read(.tray, h.snapshot)["fileNewsSeen"] as? Bool == true)
        let generation = h.snapshot.generation
        #expect(h.engine.submit(.markFileNewsSeen(courseID: 1)) == .ok)
        #expect(h.engine.submit(.markFileNewsSeen(courseID: nil)) == .ok)
        await h.run(.wait(until: .distantPast))
        #expect(h.snapshot.generation == generation + 1, "only the barrier publishes: a repeat has nothing to announce")
    }


    @Test func aRestoredResultIsNewsAtLaunchAndASignOutTakesItAway() async throws {
        let saved = Self.summary([Self.course(1, "Analisi I", [Self.added("a")])])
        let h = try await RunHarness.make { install in
            EngineSettings.setLastSuccessfulSummary(try JSONEncoder().encode(saved), in: install.fakes.settings, root: install.rootID)
            EngineSettings.setLastSuccessfulReconciliation(saved.completedAt, in: install.fakes.settings, root: install.rootID)
        }
        defer { h.remove() }
        // The saved result is decoded off the engine: the launch does not wait for it.
        await h.until { $0.sync.summary != nil }
        #expect(Self.texts(try Self.rows(try Self.read(.news, h.snapshot)), "id") == ["1/file/a"])
        #expect(try Self.read(.home, h.snapshot)["newFilesTotal"] as? Int == 1)
        #expect(try Self.read(.tray, h.snapshot)["newFilesTotal"] as? Int == 1)

        await h.run(.signOut)
        await h.until { $0.account.state == .notConnected }
        #expect(try Self.rows(try Self.read(.news, h.snapshot)).isEmpty)
        #expect(try Self.read(.home, h.snapshot)["newFilesTotal"] as? Int == 0)
        #expect(try Self.read(.tray, h.snapshot)["newFilesTotal"] as? Int == 0)

        // Another account finds nothing of the first.
        h.install.fakes.validator.answer("other", .success(FakeAccountValidator.info(userID: 77)))
        let callback = URL(string: "moodlemobile://token=" + Data("site:::other".utf8).base64EncodedString())!
        #expect(h.engine.submit(.completeLogin(callbackURL: callback, cookies: [])) == .ok)
        await h.until { $0.account.state == .connected }
        #expect(h.snapshot.account.userID == 77)
        #expect(try Self.rows(try Self.read(.news, h.snapshot)).isEmpty)
        #expect(try Self.read(.home, h.snapshot)["newFilesTotal"] as? Int == 0)
    }

    /// `BEEPBAR_READMODEL_BENCHMARK=1`: 15,000 items in 30 courses.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BEEPBAR_READMODEL_BENCHMARK"] == "1"))
    func largestSummaryBenchmark() {
        let list = (1...30).map { Fx.course(Int64($0) + 100, "C\($0)", "Course \($0)") }
        let s = Fx.snapshot(phase: .synced(Self.summary(list.map { c in Self.course(c.id, c.folder, (0..<500).map { Self.added("\(c.id)-\($0)") }) })), courses: list)
        let clock = ContinuousClock()
        for model in [ReadModelID.news, .home, .tray, .notifications] {
            var bytes = 0
            let times = (0..<21).map { _ in clock.measure { bytes = ReadModelCache().read(model, snapshot: s)?.utf8.count ?? 0 } }.sorted()
            print("READMODEL-BENCHMARK \(model.name)(15,000 items): \(bytes) bytes, median \(times[10])")
        }
    }
}
