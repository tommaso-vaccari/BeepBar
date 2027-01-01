import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Golden fixtures and schemas of the read models (#461). The fixtures live in
/// `docs/windows/contract/<model>/<state>.json`; `BEEPBAR_CONTRACT_RECORD=1` rewrites them, otherwise
/// any difference (or a missing or stale file) fails, byte for byte. Pure functions of values, off the
/// main actor, no clock.
struct ReadModelContractTests {
    static let root: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/windows/contract")
    static var recording: Bool { ProcessInfo.processInfo.environment["BEEPBAR_CONTRACT_RECORD"] == "1" }

    @Test func fixturesMatchTheRecordedBytes() throws {
        let entries = Fx.catalog
        var expected = Set<String>()
        var problems: [String] = []
        for entry in entries {
            expected.insert(entry.path)
            let url = Self.root.appendingPathComponent(entry.path)
            let bytes = Data(entry.json.pretty().utf8)
            if Self.recording {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: url)
            } else if let recorded = try? Data(contentsOf: url) {
                if recorded != bytes { problems.append("\(entry.path) differs (re-record with BEEPBAR_CONTRACT_RECORD=1 if the change is intended)") }
            } else {
                problems.append("\(entry.path) is not recorded")
            }
        }
        // A file nobody produces any more is a stale contract.
        let models = (try? FileManager.default.contentsOfDirectory(atPath: Self.root.path)) ?? []
        for dir in models where ReadModelID.allCases.contains(where: { $0.name == dir }) {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: Self.root.appendingPathComponent(dir).path)) ?? [] where !expected.contains("\(dir)/\(file)") {
                if Self.recording { try FileManager.default.removeItem(at: Self.root.appendingPathComponent("\(dir)/\(file)")) } else { problems.append("\(dir)/\(file) is stale") }
            }
        }
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
    }

    @Test func everyModelHasFixturesAndEveryFixtureMatchesItsSchema() throws {
        let entries = Fx.catalog
        for model in ReadModelID.allCases { #expect(entries.contains { $0.model == model }, "\(model.name) has no fixture") }
        for model in ReadModelID.allCases {
            let schemaURL = Self.root.appendingPathComponent("\(model.name).schema.json")
            let schema = try JSONSerialization.jsonObject(with: Data(contentsOf: schemaURL))
            let validator = SchemaValidator(root: schema)
            for entry in entries where entry.model == model {
                let value = try JSONSerialization.jsonObject(with: Data(entry.json.compact().utf8))
                #expect(validator.errors(value).isEmpty, "\(entry.path): \(validator.errors(value).joined(separator: "; "))")
            }
        }
    }

    @Test func documentsStartWithSchemaVersionThenGenerationAndAreDeterministic() {
        for entry in Fx.catalog {
            #expect(entry.json.compact().hasPrefix("{\"schemaVersion\":1,\"generation\":7,"), "\(entry.path)")
        }
        let a = Fx.catalog.map { $0.json.pretty() }
        #expect(a == Fx.catalog.map { $0.json.pretty() })
    }

    @Test func compactAndPrettyAreTheSameDocument() throws {
        for entry in Fx.catalog {
            let compact = try JSONSerialization.jsonObject(with: Data(entry.json.compact().utf8)) as? NSDictionary
            let pretty = try JSONSerialization.jsonObject(with: Data(entry.json.pretty().utf8)) as? NSDictionary
            #expect(compact != nil && compact == pretty, "\(entry.path)")
        }
    }

    @Test func fixturesHoldNoPlatformValues() {
        // Semantic ids only (#462): no colours, glyph names, geometry or file URLs.
        let banned = ["rgba", "SF", "Segoe", "CGRect", "file://", "systemImage", "\"color\"", "\"font\"", "\"frame\""]
        for entry in Fx.catalog {
            let text = entry.json.compact()
            for word in banned where text.contains(word) { Issue.record("\(entry.path) contains \(word)") }
        }
    }

    @Test func datesAreIso8601UtcWithZ() {
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00Z")
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: 1_000_000_000)) == "2001-09-09T01:46:40Z")
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: 951_782_400)) == "2000-02-29T00:00:00Z")
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: -1)) == "1969-12-31T23:59:59Z")
        #expect(ReadModelJSON.iso8601(Fx.t0) == "2026-12-18T13:20:00Z")
    }

    @Test func absentValuesAreNullAndNeverOmitted() throws {
        let json = Fx.entry(.account, "x", Fx.snapshot(account: .notConnected)).json.compact()
        #expect(json == "{\"schemaVersion\":1,\"generation\":7,\"state\":\"notConnected\",\"displayName\":null,\"isAuthenticating\":false,\"feedback\":null,\"userId\":null,\"credentialCheck\":null}")
    }

    @Test func stringsAreEscaped() {
        #expect(ReadModelJSON.string("a\"b\\c\n\u{1}é").compact() == "\"a\\\"b\\\\c\\n\\u0001é\"")
    }

    @Test func syncStatusCarriesTheLastEightRunsNewestLast() throws {
        let ids = (0..<10).map { _ in UUID() }
        let snapshot = Fx.snapshot { s in
            s.sync.recentRuns = ids.map {
                RunEnd(operationID: $0, trigger: .manual, outcome: .cancelled, generation: 7, summary: nil, pendingChoiceCount: nil)
            }
        }
        let json = try #require(ReadModels.build(.syncStatus, arg: 0, snapshot: snapshot)).compact()
        let document = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let runs = try #require(document["recentRuns"] as? [[String: String]])
        #expect(runs.map { $0["operationId"] } == ids.suffix(8).map(\.uuidString))
        #expect(runs.first?["trigger"] == "manual" && runs.first?["outcome"] == "cancelled")
    }

    @Test func homeCardsCarryEveryLessonInHistogramOrder() throws {
        func cards(_ snapshot: EngineSnapshot, _ inputs: PresentationInputs) throws -> [[String: Any]] {
            let json = try #require(ReadModels.build(.home, snapshot: snapshot, inputs: inputs)).compact()
            let document = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return try #require(document["cards"] as? [[String: Any]])
        }
        var inputs = Fx.homeInputs
        inputs.lessons.reverse()  // The card sorts them itself.
        let card = try #require(try cards(Fx.snapshot(), inputs).first { $0["courseId"] as? Int == 101 })
        let lessons = try #require(card["lessons"] as? [[String: Any]])
        let histogram = try #require(card["histogram"] as? [[String: Any]])
        #expect(lessons.map { $0["id"] as? String } == ["l101-1", "l101-2", "l101-3"])
        #expect(lessons.map { $0["isDone"] as? Bool } == [true, false, false])
        #expect(lessons.map { $0["fraction"] as? Double } == [0, 0.4, 0])
        // A done lesson's bar is full whatever its fraction.
        #expect(histogram.map { $0["watched"] as? Double } == [1, 0.4, 0])
        #expect(lessons.map { $0["minutes"] as? Int } == [90, 90, 90])
        #expect(lessons.map { $0["date"] as? String } == [400.0, 300, 100].map { ReadModelJSON.iso8601(Fx.ago($0)) })

        // Archives that could not be read, as the engine fills them: no lessons and no bars.
        let failed = Fx.recordings { r in
            for key in r.listings.keys {
                r.listings[key]?.recordings = nil
                r.listings[key]?.problem = .unavailable
            }
        }
        let pending = try cards(failed, PresentationInputs(failed)).filter { $0["isPending"] as? Bool == true }
        #expect(!pending.isEmpty)
        for card in pending {
            #expect((card["lessons"] as? [Any])?.isEmpty == true)
            #expect((card["histogram"] as? [Any])?.isEmpty == true)
        }
    }

    @Test func theOrganizeTreesCountEveryFileOnce() throws {
        func plan(_ preview: CourseLayoutPreview) throws -> [String: Any] {
            let json = ReadModels.build(.organize, snapshot: Fx.organize { $0.step = .preview; $0.plan = preview; $0.planID = 1 })!.compact()
            let document = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return try #require((document["sheet"] as? [String: Any])?["plan"] as? [String: Any])
        }
        func rows(_ plan: [String: Any], _ tree: String) throws -> [[String: Any]] { try #require(plan[tree] as? [[String: Any]]) }
        let some = try plan(Fx.organizePlan())
        #expect(try rows(some, "before").map { "\($0["name"]!) \($0["count"]!)" } == ["Esercizi 2", "NAML 1", "Settimana 01 1", "Slides 4"])
        let after = try rows(some, "after")
        #expect(after.map { "\($0["name"]!) \($0["count"]!) +\($0["more"]!)" } == ["Esercizi 1 +0", "NAML 1 +0", "Settimana 01 5 +2", "Settimana 10 1 +0"])
        #expect(try #require(after[2]["files"] as? [[String: Any]]).allSatisfy { $0["isMoved"] as? Bool == true }, "a file that stays came before a moved one")
        let none = try plan(Fx.organizePlan(moves: [], unmoved: ["a.pdf"]))
        #expect(none["summary"] as? String == "Nessuno dei 1 file cambia cartella. I file restano tutti sincronizzati.")
    }

    @Test func unknownCourseHasNoDocument() {
        #expect(ReadModels.build(.course, arg: 999, snapshot: Fx.snapshot()) == nil)
    }

    @Test func languageDecidesTheTexts() {
        let it = ReadModels.build(.tour, snapshot: Fx.snapshot(language: .italian))!.compact()
        let en = ReadModels.build(.tour, snapshot: Fx.snapshot(language: .english))!.compact()
        #expect(it.contains("Benvenuto in BeepBar") && en.contains("Welcome to BeepBar") && it != en)
    }

    @Test func sitesAreTheWholeCatalogueInPickerOrder() throws {
        let document = try JSONSerialization.jsonObject(with: Data(ReadModels.build(.sites, snapshot: Fx.snapshot())!.compact().utf8)) as? [String: Any]
        let universities = try #require(document?["universities"] as? [[String: Any]])
        #expect(universities.map { $0["id"] as? String } == MoodleUniversity.allCases.map(\.id))
        let sites = try universities.flatMap { try #require($0["sites"] as? [[String: Any]]) }
        #expect(Set(sites.compactMap { $0["id"] as? String }) == Set(MoodleSite.all.map(\.id)) && sites.count == MoodleSite.all.count)
        let medicine = try #require(sites.first { $0["baseUrl"] as? String == "https://elearning.unito.it/medicina" })
        #expect(medicine["loginUrl"] as? String == "https://elearning.unito.it/medicina/login/index.php")
        #expect((medicine["landingPaths"] as? [String])?.contains("/medicina/my") == true)
        #expect(medicine["needsNewSessionToStartAgain"] as? Bool == true)
        let polimi = try #require(sites.first)
        #expect(polimi["landingPaths"] as? [String] == ["/my"] && polimi["needsNewSessionToStartAgain"] as? Bool == false)
    }

    @Test func notificationsComeFromTheSnapshotWithoutEngineInternals() {
        let s = Fx.snapshot(language: .english) { $0.notifications.items = [Fx.notification(4, .newMaterials, "x", "3 new files")]; $0.notifications.lastID = 9 }
        let json = ReadModels.build(.notifications, snapshot: s)!.compact()
        #expect(json.contains("\"lastId\":9") && json.contains("\"id\":4,\"kind\":\"newMaterials\"") && json.contains("\"body\":\"3 new files\""))
        #expect(json.contains("\"actionIds\":[\"open\"]") && json.contains("\"destination\":\"activity\""))
        for word in ["excluded", "siteID", "rootID", "lastAcknowledged"] { #expect(!json.contains(word), "\(word)") }
    }

    @Test func theSchedulePauseIsExportedWithItsWords() {
        let s = Fx.snapshot(language: .english) { $0.sync.schedule.pause = .metered; $0.sync.schedule.isWanted = true }
        let json = ReadModels.build(.syncStatus, snapshot: s)!.compact()
        #expect(json.contains("\"schedule\":{\"isWanted\":true,\"intervalSeconds\":28800,\"retryPending\":false,\"pause\":{\"kind\":\"metered\""))
        #expect(json.contains("Paused by Data Saver") && json.contains("Waiting for an unmetered network"))
        #expect(ReadModels.build(.tray, snapshot: s, inputs: Fx.homeInputs)!.compact().contains("\"shellState\":\"saver\""))
    }

    @Test func theTrayShowsThePauseOnlyWhereTheMacDoes() {
        func tray(_ phase: EngineSyncState, active: Bool = false) -> String {
            ReadModels.build(.tray, snapshot: Fx.snapshot(phase: phase) { $0.sync.schedule.pause = .dataSaver(.hotspot); if active { $0.sync.activeOperationID = UUID() } },
                             inputs: Fx.homeInputs)!.compact()
        }
        for phase: EngineSyncState in [.readyUnchecked, .synced(Fx.summary())] {
            #expect(tray(phase).contains("\"icon\":\"dimmed\"") && tray(phase).contains("\"shellState\":\"saver\""), "\(phase)")
            #expect(!tray(phase).contains("\"pause\":null"), "\(phase)")
        }
        // An earlier "Connessione assente" keeps its shell state (it ranks above the pause on the Mac too),
        // but the icon dims and the pause is shown.
        let offline = tray(.failed(.connectivity))
        #expect(offline.contains("\"icon\":\"dimmed\"") && offline.contains("\"shellState\":\"offline\"") && !offline.contains("\"pause\":null"))
        // An incomplete sync and conflicts stay in front of the pause, as on the Mac.
        #expect(tray(.partial(Fx.summary())).contains("\"icon\":\"retrying\"") && tray(.partial(Fx.summary())).contains("\"shellState\":\"incomplete\""))
        #expect(tray(.conflicts(2, Fx.summary())).contains("\"icon\":\"needsYou\"") && tray(.conflicts(2, Fx.summary())).contains("\"pause\":null"))
        #expect(tray(.failed(.serviceUnavailable)).contains("\"pause\":null"))
        // A running sync hides it too; SYNC_STATUS still carries the raw pause.
        #expect(tray(.synced(Fx.summary()), active: true).contains("\"pause\":null"))
        let raw = Fx.snapshot(phase: .partial(Fx.summary())) { $0.sync.schedule.pause = .dataSaver(.hotspot) }
        #expect(!ReadModels.build(.syncStatus, snapshot: raw)!.compact().contains("\"pause\":null"))
    }

    @Test func datesOutsideYears1To9999AreClamped() {
        #expect(ReadModelJSON.iso8601(.distantPast) == "0001-01-01T00:00:00Z")
        #expect(ReadModelJSON.iso8601(.distantFuture) == "4001-01-01T00:00:00Z")
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: 1e18)) == "9999-12-31T23:59:59Z")
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: -1e18)) == "0001-01-01T00:00:00Z")
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: .nan)) == "0001-01-01T00:00:00Z")
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: .infinity)) == "9999-12-31T23:59:59Z")
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: -.infinity)) == "0001-01-01T00:00:00Z")
    }

    @Test func extensionsFollowTheMacAndIconKeysItsFileKinds() {
        func file(_ path: String) -> String { ReadModels.materialJSON(Fx.material("x", path)).compact() }
        #expect(file(".hidden").contains("\"extension\":\"\"") && file(".hidden").contains("\"iconKey\":\"doc\""))
        #expect(file("a/b.PDF").contains("\"extension\":\"PDF\"") && file("a/b.PDF").contains("\"iconKey\":\"pdf\""))
        #expect(file("n.ipynb").contains("\"iconKey\":\"notebook\""))
        #expect(file("z.zip").contains("\"iconKey\":\"zip\"") && file("r.md").contains("\"iconKey\":\"md\""))
        #expect(file("noext").contains("\"extension\":\"\"") && file("a/b/c.tar.gz").contains("\"extension\":\"gz\""))
        #expect(file("a/b/c.txt").contains("\"folder\":\"a/b\"") && file("c.txt").contains("\"folder\":\"\""))
    }

    /// The expected values are what `NSString` returns on macOS, checked on Mac CI by the Darwin comparison below
    /// over the whole table and a generated corpus (the folder, `..a`, `a. b` and `//ab/b` rules came from that run). swift-corelibs `NSString` is not a reference on Windows: it differs (`"//"`)
    /// and traps (`deletingLastPathComponent` on `"a/"` and single characters, `lastPathComponent` on some strings),
    /// so off Apple platforms only the table is checked.
    @Test func pathSplitGivesTheMacResults() {
        let table: [(String, String, String, String)] = [
            ("", "", "", ""), (".hidden", "", ".hidden", ""), ("a.", "", "a.", ""), ("a/.b", "a", ".b", ""), ("a/b.c/d", "a/b.c", "d", ""),
            ("a.b.c", "", "a.b.c", "c"), ("/a.b", "/", "a.b", "b"), ("a//b.c", "a", "b.c", "c"), ("a/", "", "a", ""), ("x.tar.gz", "", "x.tar.gz", "gz"),
            ("..a.b", "", "..a.b", "b"), ("a. b", "", "a. b", ""), ("..a", "", "..a", ""), ("b/..é", "b", "..é", ""),
            ("//ab/b", "/ab", "b", ""), (".//./é", "./.", "é", ""), ("a.b c", "", "a.b c", ""), ("c", "", "c", ""), ("a/b/c.txt", "a/b", "c.txt", "txt"), ("é/ü.PDF", "é", "ü.PDF", "PDF"),
            ("/", "/", "/", ""), ("//", "/", "/", ""),
        ]
        for (path, folder, name, ext) in table {
            let got = ReadModels.splitPath(path)
            #expect(got.folder == folder && got.name == name && got.ext == ext, "\(path): \(got)")
        }
        #if canImport(Darwin)
        var corpus = table.map(\.0)
        let alphabet: [Character] = ["a", "b", ".", "/", " ", "é"]
        var state: UInt64 = 1
        for length in 1...6 {
            for _ in 0..<400 {
                var text = ""
                for _ in 0..<length { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; text.append(alphabet[Int(state >> 33) % alphabet.count]) }
                corpus.append(text)
            }
        }
        for path in corpus {
            let ns = path as NSString
            let ours = ReadModels.splitPath(path)
            #expect(ours.folder == ns.deletingLastPathComponent && ours.name == ns.lastPathComponent && ours.ext == (ns.lastPathComponent as NSString).pathExtension, "\(path): \(ours)")
        }
        #endif
    }

    @Test func courseCountsAreHiddenUnlessEveryLessonStateIsKnown() {
        let known = ReadModels.build(.course, arg: 101, snapshot: Fx.snapshot(), inputs: Fx.homeInputs)!.compact()
        #expect(known.contains("\"countsKnown\":true") && known.contains("\"done\":1,\"toWatch\":2,\"hoursLeft\":2,\"status\":\"behind\""))
        #expect(known.contains("\"targetLessonId\":\"l101-2\"") && known.contains("\"markTargetLessonId\":\"l101-3\""))
        let unknown = ReadModels.build(.course, arg: 102, snapshot: Fx.snapshot(), inputs: Fx.homeInputs)!.compact()
        #expect(unknown.contains("\"countsKnown\":false") && unknown.contains("\"done\":null,\"toWatch\":null,\"hoursLeft\":null,\"status\":null"))
        #expect(unknown.contains("\"targetLessonId\":null,\"markTargetLessonId\":null"))
        // An unread lesson is neither done nor started, and its checkbox is hidden.
        #expect(unknown.contains("\"isDone\":false,\"isNew\":false,\"checkboxVisible\":false"))
        // A started lesson shows progress, a ticked one does not.
        #expect(known.contains("\"progress\":0.4"))
        var done = Fx.homeInputs
        done.lessons = done.lessons.map { var l = $0; if l.id == "l101-2" { l.isDone = true }; return l }
        #expect(!ReadModels.build(.course, arg: 101, snapshot: Fx.snapshot(), inputs: done)!.compact().contains("\"progress\":0.4"))
        let empty = ReadModels.build(.course, arg: 103, snapshot: Fx.snapshot(), inputs: Fx.homeInputs)!.compact()
        #expect(empty.contains("\"countsKnown\":false"))
    }

    @Test func homeFallsBackToRecentFilesWhenNothingIsNew() {
        func rows(_ json: ReadModelJSON, _ key: String) -> Int {
            guard case .object(let fields) = json, let field = fields.first(where: { $0.key == key }), case .array(let items) = field.value else { return -1 }
            return items.count
        }
        var inputs = Fx.homeInputs
        inputs.newFiles = [:]
        inputs.recentFiles = [101: (0..<8).map { Fx.material("r\($0)", "a/f\($0).pdf", ageHours: Double($0)) }]
        let none = ReadModels.build(.home, snapshot: Fx.snapshot { $0.materials.files = [:] }, inputs: inputs)!
        #expect(rows(none, "fileRows") == 6 && rows(none, "otherFileRows") == 0)
        #expect(rows(ReadModels.build(.home, snapshot: Fx.snapshot { $0.materials.files = [:]; $0.choices.items = Fx.choices }, inputs: inputs)!, "fileRows") == 5)
        // With one new file, the list tops up to 5 with recent files that are not new.
        inputs.newFiles = [101: NewFiles(count: 1, first: [Fx.material("r0", "a/f0.pdf", .new, ageHours: 1)])]
        let some = ReadModels.build(.home, snapshot: Fx.snapshot(), inputs: inputs)!
        #expect(rows(some, "fileRows") == 1 && rows(some, "otherFileRows") == 4)
        #expect(!some.compact().contains("\"otherFileRows\":[{\"courseId\":101,\"file\":{\"id\":\"r0\""))
    }

    @Test func homeUsesTheSavedSummaryWhileTheListIsNotLoaded() {
        let json = ReadModels.build(.home, snapshot: Fx.snapshot(), inputs: Fx.pendingHomeInputs)!.compact()
        #expect(json.contains("\"lessonsState\":\"loading\",\"isPending\":true"))
        // 102: saved 4 of 10 done, so 6 to watch, 9 h, no play target and no mark target.
        #expect(json.contains("\"total\":10,\"toWatch\":6,\"hoursLeft\":9"))
        #expect(json.contains("\"nextLessonId\":null,\"markTargetLessonId\":null"))
        // 101 needs a sign-in: its next lesson is offered as signIn, not play.
        #expect(json.contains("\"needsPlaySignIn\":true,\"playAction\":\"signIn\""))
    }

    @Test func trayProgressOnlyWhileSyncing() {
        func progress(_ phase: EngineSyncState) -> String {
            ReadModels.build(.tray, snapshot: Fx.snapshot(phase: phase) { $0.sync.progress = Fx.progress() }, inputs: Fx.homeInputs)!.compact()
        }
        #expect(progress(.syncing).contains("\"progress\":0.25"))
        #expect(progress(.checking).contains("\"progress\":null"))
        #expect(progress(.cancelling).contains("\"progress\":null"))
    }

    /// The engine's tour is the one of Windows.
    @Test func tourDoesNotSpeakOfTheMac() {
        for language in [AppLanguage.italian, .english] {
            let json = ReadModels.build(.tour, snapshot: Fx.snapshot(language: language))!.compact()
            for word in ["Mac", "⌘", "Quick Look", "Trash", "Finder", "menu bar", "barra dei menu"] { #expect(!json.contains(word), "\(word)") }
        }
    }

    @Test func tourCarriesSemanticTargetsAndNoGeometry() {
        let json = ReadModels.build(.tour, snapshot: Fx.snapshot())!.compact()
        #expect(json.contains("\"phases\":[{\"target\":\"tray.icon\"") && json.contains("\"target\":\"sidebar.courses\""))
        for word in ["\"x\"", "\"y\"", "\"rect\"", "\"cursor\"", "\"radius\"", "\"width\""] { #expect(!json.contains(word), "\(word)") }
        let targets = TourSteps.all.flatMap { $0.phases.map(\.target) + $0.tags.map(\.target) }
        #expect(Set(targets).count == targets.count && targets.allSatisfy { !$0.isEmpty })
    }

    /// #985: the look first, the agents second, then the steps as they were.
    @Test func tourStartsWithTheLookAndTheAgents() {
        #expect(TourSteps.all.map(\.id) == ["welcome", "aspetto", "agenti", "barra", "laterale", "lezioni", "materiali", "lezione", "novita", "fine"])
        #expect(TourSteps.all.map(\.index) == Array(0..<TourSequence.stepCount))
        #expect(TourSequence.finale == 9 && TourSequence.lastNumberedStep == 8)
    }

    /// #985: nothing that the tour does by itself touches the access of the agents.
    @Test func tourNeverActsOnTheAgentStep() throws {
        let step = try #require(TourSteps.all.first { $0.id == "agenti" })
        #expect(step.scene == .settingsAgents && step.interactive)
        #expect(step.phases.map(\.target) == ["settings.agents"] && step.tags.map(\.target) == ["settings.agents.setup", "settings.agents.copy"])
        #expect(step.script.allSatisfy { $0.action == nil })
    }

    @Test func everyModelCarriesTheCourseHueOfTheSnapshot() {
        let s = Fx.snapshot { $0.courses.courses[1].hueIndex = 7 }
        for model in [ReadModelID.courses, .home, .tray] {
            #expect(ReadModels.build(model, snapshot: s, inputs: Fx.homeInputs)!.compact().contains("\"hueIndex\":7"), "\(model)")
        }
    }

    @Test func shellStateResolvesLikeTheMac() {
        func shell(_ phase: EngineSyncState, pending: Int = 0, saver: Bool = false, rec: Bool = true, polimi: Bool = false, toWatch: Int? = nil) -> ShellSyncState {
            ShellSyncState.resolve(.init(syncState: phase, dataSaverPaused: saver, pendingChoices: pending, recordingsEnabled: rec, polimiSignInNeeded: polimi, lessonsToWatch: toWatch))
        }
        #expect(shell(.syncing, pending: 3) == .syncing)
        #expect(shell(.needsFolder, pending: 3) == .nofolder)
        #expect(shell(.failed(.authenticationExpired)) == .webeep)
        #expect(shell(.readyUnchecked, pending: 1) == .pending)
        #expect(shell(.readyUnchecked, polimi: true) == .polimi)
        #expect(shell(.failed(.connectivity)) == .offline)
        #expect(shell(.readyUnchecked, saver: true) == .saver)
        #expect(shell(.partial(Fx.summary())) == .incomplete)
        #expect(shell(.readyUnchecked, rec: false) == .norec)
        let none = SyncCompletionSummary(completedAt: Fx.t0, added: 0, updated: 0, unchanged: 5, preservedLocal: 0, conflicts: 0, failures: 0)
        #expect(shell(.synced(none), toWatch: 0) == .caughtup)
        #expect(shell(.synced(Fx.summary()), toWatch: 0) == .ok)
    }
}

/// The JSON Schema subset the contract schemas use, and the only one this validator checks: `type` (a name or a
/// list), `properties`, `required`, `additionalProperties: false`, `items`, `enum`, `$ref` to `#/$defs/<name>`,
/// `minimum` and `maximum`. Annotation keywords (`$schema`, `title`, `$defs`, `format`) are ignored. Any other
/// keyword makes the schema fail, so a constraint written in a schema can never be silently unchecked.
struct SchemaValidator {
    let root: Any
    func errors(_ value: Any) -> [String] {
        var out: [String] = []
        check(value, root, "$", &out)
        return out
    }

    private func resolve(_ schema: [String: Any]) -> [String: Any] {
        guard let ref = schema["$ref"] as? String, let defs = (root as? [String: Any])?["$defs"] as? [String: Any],
              let target = defs[String(ref.dropFirst("#/$defs/".count))] as? [String: Any] else { return schema }
        return target
    }

    private func typeName(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if let number = value as? NSNumber {
            if String(cString: number.objCType) == "c" { return "boolean" }
            return Double(number.int64Value) == number.doubleValue ? "integer" : "number"
        }
        if value is String { return "string" }
        if value is [Any] { return "array" }
        if value is [String: Any] { return "object" }
        return "unknown"
    }

    private func check(_ value: Any, _ raw: Any, _ path: String, _ out: inout [String]) {
        guard let rawSchema = raw as? [String: Any] else { out.append("\(path): bad schema"); return }
        let schema = resolve(rawSchema)
        let actual = typeName(value)
        if let type = schema["type"] {
            let allowed = (type as? [String]) ?? [type as? String ?? ""]
            if !(allowed.contains(actual) || (actual == "integer" && allowed.contains("number"))) { out.append("\(path): \(actual) is not \(allowed)"); return }
        }
        if let options = schema["enum"] as? [Any], !options.contains(where: { "\($0)" == "\(value)" }) { out.append("\(path): \(value) not in enum") }
        let known: Set<String> = ["$schema", "title", "$defs", "format", "$ref", "type", "properties", "required", "additionalProperties", "items", "enum", "minimum", "maximum"]
        for key in schema.keys where !known.contains(key) { out.append("\(path): unsupported schema keyword \(key)") }
        if let number = (value as? NSNumber).flatMap({ typeName($0) == "boolean" ? nil : $0.doubleValue }) {
            if let minimum = (schema["minimum"] as? NSNumber)?.doubleValue, number < minimum { out.append("\(path): below minimum") }
            if let maximum = (schema["maximum"] as? NSNumber)?.doubleValue, number > maximum { out.append("\(path): above maximum") }
        }
        if let object = value as? [String: Any] {
            let properties = schema["properties"] as? [String: Any] ?? [:]
            for key in schema["required"] as? [String] ?? [] where object[key] == nil { out.append("\(path): missing \(key)") }
            for (key, child) in object {
                if let sub = properties[key] { check(child, sub, "\(path).\(key)", &out) }
                else if schema["additionalProperties"] as? Bool == false { out.append("\(path): unexpected \(key)") }
            }
        }
        if let array = value as? [Any], let items = schema["items"] {
            for (index, child) in array.enumerated() { check(child, items, "\(path)[\(index)]", &out) }
        }
    }
}
