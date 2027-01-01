import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Ports of the Mac's palette and colour-store tests (`NewUIStyleTests`), plus the engine's commands (#460).
@Suite(.timeLimit(.minutes(1)))
struct EngineCourseColorsTests {
    // MARK: Assignment

    @Test func recordedColoursSurviveRemovalFilteringAndLowerIDs() {
        let first = CourseHues.resolve(courseIDs: [20, 5, 9])
        #expect(first.indices == [5: 0, 9: 1, 20: 2] && first.added == first.indices)
        let recorded = first.indices
        #expect(CourseHues.resolve(courseIDs: [5, 20], automatic: recorded).indices == [5: 0, 20: 2])
        #expect(CourseHues.resolve(courseIDs: [20], automatic: recorded).indices == [20: 2])
        let inserted = CourseHues.resolve(courseIDs: [1, 5, 9, 20], automatic: recorded)
        #expect(inserted.indices == [1: 3, 5: 0, 9: 1, 20: 2])
        #expect(inserted.added == [1: 3])
    }

    @Test func newCoursesTakeTheNextFreeColourThenWrap() {
        let ids = (1...10).map { Int64($0) }
        let full = CourseHues.resolve(courseIDs: ids).indices
        #expect(CourseHues.resolve(courseIDs: ids + [11], automatic: full).indices[11] == 0)
        #expect(CourseHues.resolve(courseIDs: ids.filter { $0 != 4 } + [11], automatic: full).indices[11] == 3)
    }

    @Test func chosenColourDoesNotMoveOthersAndAnInvalidOneIsIgnored() {
        let plain = CourseHues.resolve(courseIDs: [1, 2, 3]).indices
        #expect(CourseHues.resolve(courseIDs: [1, 2, 3], chosen: [2: 7], automatic: plain).indices == [1: 0, 2: 7, 3: 2])
        #expect(CourseHues.resolve(courseIDs: [1, 2, 3], chosen: [2: 10, 3: -1], automatic: plain).indices == plain)
    }

    // MARK: Stored entry

    /// The key and the hue ids are on users' disks since 4.0.
    static let key = "io.github.tvaccari.beepbar.course-colors.v1.polimi.1"
    private func store(_ settings: FakeSettingsStore) -> CourseColorStore { CourseColorStore(settings: settings, siteID: "polimi", userID: 1) }
    /// The shape 4.0.x writes; `automaticHueIDs` is absent in the oldest entries.
    private struct Stored: Codable, Equatable { var hueIDs: [String: String]; var automaticHueIDs: [String: String]? }
    /// A course list is read, then shown.
    private func reconciled(_ settings: FakeSettingsStore, _ ids: [Int64]) -> [Int64: Int] {
        store(settings).reconcile(ids)
        return store(settings).hues(for: ids)
    }
    private func write(_ entry: Stored, to settings: FakeSettingsStore) throws {
        settings.set(.data(try PropertyListEncoder().encode(entry)), for: Self.key)
    }
    private func read(_ settings: FakeSettingsStore) throws -> Stored {
        guard case .data(let data)? = settings.value(Self.key) else { throw CocoaError(.coderValueNotFound) }
        return try PropertyListDecoder().decode(Stored.self, from: data)
    }

    @Test func storedNamesNeverChange() {
        #expect(store(FakeSettingsStore()).key == Self.key)
        #expect(CourseHues.ids == ["blue", "violet", "magenta", "raspberry", "orange", "mustard", "olive", "emerald", "lagoon", "sky"])
    }

    @Test func onlyNewCoursesWrite() {
        let settings = FakeSettingsStore()
        let first = reconciled(settings, [3, 8, 15])
        #expect(first == [3: 0, 8: 1, 15: 2] && settings.writes.count == 1)
        #expect(reconciled(settings, [3, 8, 15]) == first)
        _ = reconciled(settings, [8])
        _ = reconciled(settings, [])
        #expect(settings.writes.count == 1)
        _ = reconciled(settings, [3, 8, 15, 16])
        #expect(settings.writes.count == 2)
    }

    @Test func anOldEntryDecodesAndAnUnknownHueIsKept() throws {
        let settings = FakeSettingsStore()
        try write(Stored(hueIDs: ["1": "turquoise-2030", "2": "sky"], automaticHueIDs: nil), to: settings)
        #expect(reconciled(settings, [1, 2]) == [1: 0, 2: 9])
        #expect(store(settings).update { $0.choose(0, for: 3) })
        #expect(try read(settings) == Stored(hueIDs: ["1": "turquoise-2030", "2": "sky", "3": "blue"], automaticHueIDs: ["1": "blue"]))
    }

    @Test(arguments: [SettingValue.data(Data("not a plist".utf8)), .string("wrong type")])
    func anUnreadableEntryIsKept(_ garbage: SettingValue) {
        let settings = FakeSettingsStore()
        settings.set(garbage, for: Self.key)
        #expect(reconciled(settings, [1, 2]) == [1: 0, 2: 1])
        #expect(!store(settings).update { $0.choose(9, for: 1) })
        #expect(settings.value(Self.key) == garbage && settings.writes.count == 1)
    }

    /// Publishing the list again (a rename, a folder change) reads only (#1051).
    @Test func showingTheColoursNeverWrites() {
        let settings = FakeSettingsStore()
        #expect(store(settings).hues(for: [3, 8]) == [3: 0, 8: 1])
        #expect(settings.writes.isEmpty)
    }

    /// The settings file cannot be written: what is on the disk stays whole, unknown hues and the other account
    /// included, and the next save that works adds the choice and nothing else (#1051).
    @Test func aFailedSaveLeavesTheFileAndTheNextOneKeepsTheRest() throws {
        func entry(_ stored: Stored) throws -> Data { try PropertyListEncoder().encode(stored) }
        let otherKey = "io.github.tvaccari.beepbar.course-colors.v1.polimi.2"
        let mine = try entry(Stored(hueIDs: [:], automaticHueIDs: ["1": "turquoise-2030"]))
        let others = SettingValue.data(try entry(Stored(hueIDs: ["1": "turquoise-2030"], automaticHueIDs: ["1": "sky"])))
        let file = CountingSettingsFile()
        func open(_ file: any SettingsFile) -> JSONSettingsStore {
            JSONSettingsStore(file: file, clock: FakeClock(now: Date(timeIntervalSinceReferenceDate: 0)), log: FakeEngineLog())
        }
        let seed = open(file)
        seed.set(.data(mine), for: Self.key)
        seed.set(others, for: otherKey)
        #expect(seed.commit())
        let before = file.contents

        let settings = open(FailingSettingsFile(wrapping: file, failures: 1))
        let colors = CourseColorStore(settings: settings, siteID: "polimi", userID: 1)
        #expect(colors.update { $0.choose(7, for: 2) })
        #expect(!settings.commit() && file.contents == before)

        #expect(settings.commit())
        let reopened = open(file)
        #expect(reopened.value(otherKey) == others)
        #expect(CourseColorStore(settings: reopened, siteID: "polimi", userID: 1).load()
            == CourseColorPreferences(hueIDs: ["2": "emerald"], automaticHueIDs: ["1": "turquoise-2030"]))
    }

    // MARK: Commands

    private let courses = EngineCoursesTests()
    private func hues(_ engine: BeepbarEngine) -> [Int64: Int] {
        Dictionary(uniqueKeysWithValues: engine.snapshot().courses.courses.map { ($0.id, $0.hueIndex) })
    }
    /// Course 1 is selected, course 2 is not.
    private func ready(_ install: EngineCoursesTests.Install) async -> (BeepbarEngine, EventRecorder) {
        install.api.answer("A", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (engine, recorder) = await courses.launch(install)
        await courses.refreshed(engine, recorder)
        return (engine, recorder)
    }
    private func run(_ command: EngineCommand, _ engine: BeepbarEngine, _ recorder: EventRecorder) async -> EngineStatus? {
        let before = engine.snapshot().generation
        let status = engine.submit(command)
        guard status == .ok else { return status }
        await recorder.waitForGeneration(before + 1)
        return engine.snapshot().lastRejection
    }

    @Test func aChosenColourIsShownStoredAndThereAfterARelaunch() async throws {
        let install = try await EngineCoursesTests.Install.make()
        defer { install.remove() }
        let (engine, recorder) = await ready(install)
        #expect(hues(engine) == [1: 0, 2: 1])

        #expect(await run(.setCourseColor(id: 1, hue: 7), engine, recorder) == nil)
        #expect(hues(engine) == [1: 7, 2: 1])
        #expect(recorder.recorded.last?.event == .courses)
        #expect(try read(install.fakes.settings).hueIDs == ["1": "emerald"])

        // The same choice again changes nothing: no write, no `.courses` event.
        let writes = install.fakes.settings.writes.count
        #expect(await run(.setCourseColor(id: 1, hue: 7), engine, recorder) == nil)
        #expect(install.fakes.settings.writes.count == writes && recorder.recorded.last?.event == .status)

        let (second, secondRecorder) = await courses.launch(install)
        await courses.refreshed(second, secondRecorder)
        #expect(hues(second) == [1: 7, 2: 1])
    }

    @Test func resetTouchesTheSelectedCoursesOnly() async throws {
        let install = try await EngineCoursesTests.Install.make()
        defer { install.remove() }
        let (engine, recorder) = await ready(install)
        #expect(await run(.setCourseColor(id: 1, hue: 7), engine, recorder) == nil)
        #expect(await run(.setCourseColor(id: 2, hue: 9), engine, recorder) == nil)
        #expect(await run(.resetCourseColors, engine, recorder) == nil)
        #expect(hues(engine) == [1: 0, 2: 9])
    }

    /// Hues of a later version, one recorded and one chosen, and the other account's entry (#1051).
    @Test func unknownHuesSurviveEveryCommandAndTheNextAccount() async throws {
        let install = try await EngineCoursesTests.Install.make()
        defer { install.remove() }
        let settings = install.fakes.settings
        let otherKey = "io.github.tvaccari.beepbar.course-colors.v1.polimi.2"
        let others = SettingValue.data(try PropertyListEncoder().encode(Stored(hueIDs: ["2": "turquoise-2030"], automaticHueIDs: ["1": "turquoise-2030", "2": "sky"])))
        settings.set(others, for: otherKey)
        try write(Stored(hueIDs: ["2": "turquoise-2030"], automaticHueIDs: ["1": "turquoise-2030", "2": "violet"]), to: settings)
        let before = settings.value(Self.key)

        let (engine, recorder) = await ready(install)
        #expect(hues(engine) == [1: 0, 2: 1])
        #expect(settings.value(Self.key) == before)
        #expect(await run(.setCourseColor(id: 1, hue: 7), engine, recorder) == nil)
        #expect(await run(.resetCourseColors, engine, recorder) == nil)
        #expect(hues(engine) == [1: 0, 2: 1])
        #expect(try read(settings) == Stored(hueIDs: ["2": "turquoise-2030"], automaticHueIDs: ["1": "turquoise-2030", "2": "violet"]))
        #expect(settings.value(otherKey) == others)

        let mine = settings.value(Self.key)
        try install.fakes.credentials.save("B")
        install.api.answer("B", userID: 2, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let (second, secondRecorder) = await courses.launch(install)
        await courses.refreshed(second, secondRecorder)
        #expect(hues(second) == [1: 0, 2: 9])
        #expect(settings.value(Self.key) == mine && settings.value(otherKey) == others)
    }

    /// A course that always had a choice gets its automatic colour when the choice is reset, and keeps it when
    /// another course then changes (#1051).
    @Test func aColourGivenByAResetIsRecorded() async throws {
        let install = try await EngineCoursesTests.Install.make()
        defer { install.remove() }
        try write(Stored(hueIDs: ["1": "emerald"], automaticHueIDs: ["2": "blue"]), to: install.fakes.settings)
        let (engine, recorder) = await ready(install)
        #expect(hues(engine) == [1: 7, 2: 0])
        #expect(await run(.resetCourseColors, engine, recorder) == nil)
        #expect(await run(.setCourseColor(id: 2, hue: 1), engine, recorder) == nil)
        #expect(hues(engine) == [1: 1, 2: 1])
        #expect(try read(install.fakes.settings) == Stored(hueIDs: ["2": "violet"], automaticHueIDs: ["1": "violet", "2": "blue"]))
    }

    @Test func anotherAccountHasItsOwnColours() async throws {
        let install = try await EngineCoursesTests.Install.make()
        defer { install.remove() }
        let (engine, recorder) = await ready(install)
        #expect(await run(.setCourseColor(id: 1, hue: 7), engine, recorder) == nil)

        try install.fakes.credentials.save("B")
        install.api.answer("B", userID: 2, .success([remoteCourse(1, "Analisi")]))
        let (second, secondRecorder) = await courses.launch(install)
        await courses.refreshed(second, secondRecorder)
        #expect(hues(second) == [1: 0])
    }

    @Test func refusals() async throws {
        let install = try await EngineCoursesTests.Install.make()
        defer { install.remove() }
        try await install.save([remoteCourse(1, "Analisi")], token: "A")
        let (engine, recorder) = await courses.launch(install)
        // The saved list is on screen, but Moodle has not said whose it is.
        #expect(await run(.setCourseColor(id: 1, hue: 3), engine, recorder) == .state)
        #expect(await run(.resetCourseColors, engine, recorder) == .state)
        #expect(install.fakes.settings.value(Self.key) == nil)

        #expect(engine.submit(.setCourseColor(id: 1, hue: 10)) == .invalidArgument)
        #expect(engine.submit(.setCourseColor(id: 1, hue: -1)) == .invalidArgument)
        #expect(engine.submit(.setCourseColor(id: 0, hue: 1)) == .invalidArgument)
        #expect(engine.submit(.setCourseColor(id: 99, hue: 1)) == .notFound)

        let garbage = SettingValue.data(Data("not a plist".utf8))
        install.fakes.settings.set(garbage, for: Self.key)
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        await courses.refreshed(engine, recorder)
        #expect(await run(.setCourseColor(id: 1, hue: 3), engine, recorder) == .io)
        #expect(install.fakes.settings.value(Self.key) == garbage && hues(engine) == [1: 0])

        #expect(await run(.signOut, engine, recorder) == nil)
        #expect(engine.submit(.setCourseColor(id: 1, hue: 1)) == .notSignedIn)
        #expect(engine.submit(.resetCourseColors) == .notSignedIn)
    }
}
