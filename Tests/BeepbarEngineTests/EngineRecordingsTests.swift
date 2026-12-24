import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// The recordings behind the engine's commands (#488): sign-in, lists, progress, Watchlist, added lessons, and what
/// an account leaves behind.
@Suite(.timeLimit(.minutes(1)))
struct EngineRecordingsTests {
    private static let key = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
    private static let other = RecmanCourseKey(courseCode: "089183", academicYear: 2026)!
    private static let courses = [remoteCourse(1, "058167 - ANALISI [2026-27]"), remoteCourse(2, "089183 - FISICA [2026-27]")]

    private static func lecture(_ id: String, _ key: RecmanCourseKey = key, day: Int = 1) -> RecmanRecording {
        RecmanRecording(id: id, courseCode: key.courseCode, academicYear: key.academicYear, title: "Lezione \(id)",
                        recordedAt: Date(timeIntervalSince1970: 1_790_000_000 + Double(day) * 86_400), kind: "Lezione", duration: "1h 30m", size: nil,
                        previewURL: URL(string: "https://\(RecmanURLPolicy.archiveHost)\(RecmanURLPolicy.archivePath)?evn_preview_link&transfer_id=\(id)")!)
    }
    private static func identity(_ id: String, _ key: RecmanCourseKey = key) -> String { RecordingsStudyState.identity(lecture(id, key)) }

    /// The archive: what it answers, and what was asked of it.
    private final class Archive: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [RecmanCourseKey: Result<[RecmanRecording], RecmanBrowserError>] = [:]
        private var signIns: [Result<Void, any Error>] = []
        private var log: [String] = []
        private var listGate: PlainGate?
        private var signInGate: PlainGate?

        var seen: [String] { lock.withLock { log } }
        func note(_ line: String) { lock.withLock { log.append(line) } }
        func clear() { lock.withLock { log = [] } }
        func answer(_ key: RecmanCourseKey, _ result: Result<[RecmanRecording], RecmanBrowserError>) { lock.withLock { answers[key] = result } }
        func answerSignIn(_ result: Result<Void, any Error>) { lock.withLock { signIns.append(result) } }
        func holdLists(_ gate: PlainGate?) { lock.withLock { listGate = gate } }
        func holdSignIn(_ gate: PlainGate?) { lock.withLock { signInGate = gate } }
        func list(_ key: RecmanCourseKey) async throws -> [RecmanRecording] {
            note("list \(key.courseCode)")
            await lock.withLock { listGate }?.wait()
            return try (lock.withLock { answers[key] } ?? .success([])).get()
        }
        func signIn() async throws {
            note("signIn")
            await lock.withLock { signInGate }?.wait()
            try lock.withLock { signIns.isEmpty ? .success(()) : signIns.removeFirst() }.get()
        }
    }

    @PageActor private final class Browser: RecordingsBrowser {
        let archive: Archive
        var held: [HTTPCookie] = []
        nonisolated init(_ archive: Archive) { self.archive = archive }
        func open(cookies: [HTTPCookie]) async { held = cookies; archive.note("open \(cookies.map(\.name).joined(separator: ","))") }
        func cookies() async -> [HTTPCookie] { held.isEmpty ? [EngineRecordingsTests.cookie("SSO")] : held }
        func signIn() async throws { try await archive.signIn() }
        func recordings(for key: RecmanCourseKey) async throws -> [RecmanRecording] { try await archive.list(key) }
        func close() { archive.note("close") }
    }

    private static func cookie(_ name: String) -> HTTPCookie {
        HTTPCookie(properties: [.name: name, .value: "synthetic", .domain: ".polimi.it", .path: "/", .secure: "TRUE"])!
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        var value: Data? { get { lock.withLock { data } } set { lock.withLock { data = newValue } } }
    }

    private struct Setup {
        let install: EngineCoursesTests.Install
        let archive = Archive()
        let session = Box(), listings = Box()
        let runner = FakeSyncRunner()

        func launch() async -> (BeepbarEngine, EventRecorder) {
            var platform = install.platform()
            let folder = install.storeFolder
            let (archive, session, listings, runner) = (archive, session, listings, runner)
            platform.syncRunner = { _ in runner }
            platform.recordings = RecordingsPlatform(
                makeBrowser: { Browser(archive) },
                session: .init(load: { session.value }, save: { session.value = $0 }, delete: { session.value = nil }),
                listings: .init(load: { listings.value }, save: { listings.value = $0 }, delete: { listings.value = nil }),
                historyDirectory: {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    return folder
                })
            let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
            let recorder = EventRecorder()
            engine.setObserver { recorder.record($0, $1) }
            await EngineCoursesTests().refreshed(engine, recorder)
            return (engine, recorder)
        }
    }

    private func with(_ body: (Setup) async throws -> Void) async throws {
        let install = try await EngineCoursesTests.Install.make()
        defer { install.remove() }
        install.api.answer("A", .success(Self.courses))
        try await body(Setup(install: install))
    }

    private func until(_ engine: BeepbarEngine, _ recorder: EventRecorder, _ condition: (RecordingsSnapshot) -> Bool) async {
        while !Task.isCancelled {
            let snapshot = engine.snapshot()
            if condition(snapshot.recordings) { return }
            await recorder.waitForGeneration(snapshot.generation + 1)
        }
    }

    private func run(_ command: RecordingsCommand, _ engine: BeepbarEngine, _ recorder: EventRecorder) async -> EngineStatus? {
        let waits = engine.snapshot().waitsCompleted
        let status = engine.submit(.recordings(command))
        guard status == .ok else { return status }
        var rejection: EngineStatus?
        #expect(engine.submit(.wait(until: .distantPast)) == .ok)
        while !Task.isCancelled {
            let snapshot = engine.snapshot()
            if let refused = snapshot.lastRejection { rejection = refused }
            if snapshot.waitsCompleted > waits { break }
            await recorder.waitForGeneration(snapshot.generation + 1)
        }
        return rejection
    }

    /// Signed in, with the list of the selected course: three lectures, all seen.
    private func signedIn(_ setup: Setup) async -> (BeepbarEngine, EventRecorder) {
        setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("b", day: 2), Self.lecture("c", day: 3)]))
        let (engine, recorder) = await setup.launch()
        #expect(engine.submit(.recordings(.signIn)) == .ok)
        await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil }
        await engine.settleRecordings()
        return (engine, recorder)
    }

    // MARK: Session

    @Test func signingInReadsTheSelectedCoursesAndKeepsTheSession() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let state = engine.snapshot().recordings
            #expect(state.access == .ready && state.listings[Self.key]?.recordings?.map(\.id) == ["a", "b", "c"])
            // A first list is no news, and no news is written as none.
            #expect(state.listings[Self.key]?.seenIDs == ["a", "b", "c"] && state.summaries[Self.key]?.total == 3 && state.summaries[Self.key]?.newCount == nil)
            #expect(setup.archive.seen == ["open ", "signIn", "list 058167", "close"], "one browser, gone afterwards")
            #expect(recorder.recorded.contains { $0.event == .recordings })
            #expect(setup.session.value != nil && setup.listings.value != nil)

            setup.archive.clear()
            let (second, secondRecorder) = await setup.launch()
            #expect(await run(.refresh(courseIDs: [1], force: false), second, secondRecorder) == nil)
            await until(second, secondRecorder) { $0.listings[Self.key].map { !$0.isCached && !$0.isLoading } == true }
            await second.settleRecordings()
            #expect(setup.archive.seen == ["open SSO", "list 058167", "close"], "the saved session is enough")
        }
    }

    @Test func withoutASessionNoBrowserIsOpened() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch()
            #expect(engine.snapshot().recordings.access == .ready)
            #expect(await run(.refresh(courseIDs: [1], force: false), engine, recorder) == nil)
            await until(engine, recorder) { $0.access == .needsSignIn }
            #expect(setup.archive.seen.isEmpty)
            #expect(engine.snapshot().recordings.listings[Self.key]?.isLoading == false)
        }
    }

    @Test func aSignInThatFailsSaysWhyAndOneThatIsGivenUpDoesNot() async throws {
        try await with { setup in
            setup.archive.answerSignIn(.failure(RecmanBrowserError.unavailable))
            setup.archive.answerSignIn(.failure(CancellationError()))
            let (engine, recorder) = await setup.launch()
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.access == .needsSignIn }
            #expect(engine.snapshot().recordings.signInProblem == .unavailable)
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.access == .needsSignIn && $0.signInProblem == nil }
            #expect(setup.session.value == nil)
        }
    }

    /// A browser that died took its cookies along: the saved ones get one more try, not more.
    @Test func aLapsedSessionIsTriedOnceMoreThenAsksForTheUser() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.clear()
            setup.archive.answer(Self.key, .failure(.needsSignIn))
            #expect(await run(.refresh(courseIDs: [1, 2], force: true), engine, recorder) == nil)
            await until(engine, recorder) { $0.access == .needsSignIn }
            await engine.settleRecordings()
            #expect(setup.archive.seen.filter { $0.hasPrefix("list") } == ["list 058167", "list 058167"])
            let state = engine.snapshot().recordings
            #expect(state.listings[Self.key]?.recordings?.count == 3, "what was on screen stays")
            #expect(state.listings.values.allSatisfy { !$0.isLoading })
        }
    }

    @Test func polimiNotAnsweringEndsTheRound() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.clear()
            setup.archive.answer(Self.key, .failure(.unavailable))
            #expect(await run(.refresh(courseIDs: [1, 2], force: true), engine, recorder) == nil)
            await until(engine, recorder) { $0.listings[Self.other]?.problem != nil }
            await engine.settleRecordings()
            let state = engine.snapshot().recordings
            #expect(state.listings[Self.key]?.problem == .unavailable && state.listings[Self.other]?.problem == .unavailable && state.access == .ready)
            #expect(setup.archive.seen.filter { $0.hasPrefix("list") } == ["list 058167"], "the other course would only wait too")
        }
    }

    // MARK: What the account leaves

    @Test func switchingOffForgetsAllButTheWatchlist() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
            #expect(await run(.setDone(lessonID: Self.identity("b"), true, leavesWatchlist: false), engine, recorder) == nil)
            await until(engine, recorder) { $0.progress[Self.identity("b")]?.isCompleted == true }
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings == RecordingsSnapshot())
            #expect(setup.session.value == nil && setup.listings.value == nil)
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            #expect(await run(.signIn, engine, recorder) == .state)

            #expect(engine.submit(.recordings(.setEnabled(true))) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil }
            let state = engine.snapshot().recordings
            #expect(state.study.bookmarks.map(\.id) == [Self.identity("a")] && state.progress.values.allSatisfy { $0 == .untouched })
        }
    }

    @Test func signingOutDuringASignInLeavesNothing() async throws {
        try await with { setup in
            let gate = PlainGate()
            setup.archive.holdSignIn(gate)
            let (engine, recorder) = await setup.launch()
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.access == .signingIn }
            #expect(engine.submit(.signOut) == .ok)
            await until(engine, recorder) { $0.access == .off }
            gate.open()
            await engine.settleRecordings()
            #expect(setup.session.value == nil && engine.snapshot().recordings == RecordingsSnapshot())
            #expect(engine.submit(.recordings(.signIn)) == .notSignedIn)
        }
    }

    /// The file says whose session it is, whatever the engine believes.
    @Test func anotherAccountsSessionIsNeverUsed() async throws {
        try await with { setup in
            _ = await signedIn(setup)
            #expect(setup.session.value != nil)
            setup.archive.clear()
            try setup.install.fakes.credentials.save("B")
            setup.install.api.answer("B", userID: 2, .success(Self.courses))
            let (engine, recorder) = await setup.launch()
            #expect(engine.snapshot().recordings.summaries.isEmpty)
            #expect(await run(.refresh(courseIDs: [1], force: false), engine, recorder) == nil)
            await until(engine, recorder) { $0.access == .needsSignIn }
            await engine.settleRecordings()
            #expect(setup.archive.seen.isEmpty && setup.session.value == nil && setup.listings.value == nil)
            #expect(engine.snapshot().recordings.listings[Self.key]?.recordings == nil)
        }
    }

    // MARK: Progress and Watchlist

    @Test func newLecturesCountUntilTheyAreSeenOrDone() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answer(Self.key, .success(["a", "b", "c", "d", "e"].map { Self.lecture($0) }))
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await until(engine, recorder) { $0.summaries[Self.key]?.newCount == 2 }
            #expect(await run(.setDone(lessonID: Self.identity("d"), true, leavesWatchlist: false), engine, recorder) == nil)
            await until(engine, recorder) { $0.summaries[Self.key]?.newCount == 1 && $0.summaries[Self.key]?.done == 1 }
            #expect(await run(.markSeen(courseID: 1), engine, recorder) == nil)
            await until(engine, recorder) { $0.summaries[Self.key]?.total == 5 && $0.summaries[Self.key]?.newCount == nil }
            #expect(await run(.setAllDone(courseID: 1, true), engine, recorder) == nil)
            await until(engine, recorder) { $0.summaries[Self.key]?.done == 5 }

            let (second, _) = await setup.launch()
            #expect(second.snapshot().recordings.summaries[Self.key]?.done == 5, "the counts are there before any list")
        }
    }

    @Test func theTickOfTheWatchlistTakesTheLessonOffIt() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            for id in ["a", "b"] { #expect(await run(.setWatchlisted(lessonID: Self.identity(id), courseID: 1, true), engine, recorder) == nil) }
            #expect(engine.snapshot().recordings.study.bookmarks.map(\.courseName) == ["ANALISI", "ANALISI"])
            #expect(await run(.setDone(lessonID: Self.identity("a"), true, leavesWatchlist: true), engine, recorder) == nil)
            #expect(await run(.setDone(lessonID: Self.identity("b"), true, leavesWatchlist: false), engine, recorder) == nil)
            await until(engine, recorder) { $0.progress[Self.identity("b")]?.isCompleted == true }
            #expect(engine.snapshot().recordings.study.bookmarks.map(\.id) == [Self.identity("b")])
            #expect(await run(.setWatchlisted(lessonID: "2026:058167:nobody", courseID: 1, true), engine, recorder) == .notFound)
        }
    }

    @Test func addedLessonsAreCheckedKeptAndDeleted() async throws {
        try await with { setup in
            let link = "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=abc123"
            let (engine, recorder) = await setup.launch()
            #expect(engine.submit(.recordings(.addLesson(link: "https://example.com/x", title: "", courseID: nil))) == .invalidArgument)
            #expect(engine.submit(.recordings(.addLesson(link: link, title: "", courseID: 99))) == .notFound)
            #expect(await run(.addLesson(link: link, title: "Ripasso", courseID: 1), engine, recorder) == nil)
            #expect(engine.submit(.recordings(.addLesson(link: link, title: "", courseID: nil))) == .busy)
            let lesson = try #require(engine.snapshot().recordings.added.lessons.first)
            #expect(lesson.title == "Ripasso" && lesson.courseName == "ANALISI" && lesson.courseID == 1)
            let id = RecordingsStudyState.identity(lesson.recording)
            #expect(await run(.setDone(lessonID: id, true, leavesWatchlist: true), engine, recorder) == nil)

            let (second, secondRecorder) = await setup.launch()
            let kept = try #require(second.snapshot().recordings.added.lessons.first)
            #expect(kept.progress?.isCompleted == true && !kept.isWatchlisted)
            #expect(await run(.deleteLesson(lessonID: id), second, secondRecorder) == nil)
            #expect(second.snapshot().recordings.added.lessons.isEmpty)
        }
    }

    /// The links on a course page become its lessons, once, and hide while the archive lists its own.
    @Test func aSyncKeepsTheRecordingsLinkedOnTheCoursePages() async throws {
        try await with { setup in
            func link(_ id: Int) -> RemoteContentLink {
                RemoteContentLink(
                    moduleID: Int64(id), moduleName: "Lecture 0\(id) - October 25, 2026", sectionName: "Recordings",
                    url: URL(string: "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(id)123456789abcdef0123456789abcdef/playback")!)
            }
            setup.runner.setLinks([1: RemoteCourseLinks(links: [link(1), link(2)], isComplete: true)])
            func sync(_ engine: BeepbarEngine, _ recorder: EventRecorder, runs: Int) async {
                #expect(engine.submit(.startSync(.all)) == .ok)
                while engine.snapshot().sync.recentRuns.count < runs || engine.snapshot().sync.isActive, !Task.isCancelled {
                    await recorder.waitForGeneration(engine.snapshot().generation + 1)
                }
            }
            func shown(_ engine: BeepbarEngine) -> [String] { PresentationInputs(engine.snapshot()).lessons.filter { $0.courseID == 1 }.map(\.title) }

            let (engine, recorder) = await setup.launch()
            await sync(engine, recorder, runs: 1)
            #expect(engine.snapshot().recordings.added.lessons.count == 2 && shown(engine).count == 2)

            // One the student deletes stays away as long as the page links it.
            let gone = try #require(engine.snapshot().recordings.added.lessons.first)
            #expect(await run(.deleteLesson(lessonID: RecordingsStudyState.identity(gone.recording)), engine, recorder) == nil)
            await sync(engine, recorder, runs: 2)
            #expect(engine.snapshot().recordings.added.lessons.count == 1)

            setup.archive.answer(Self.key, .success([Self.lecture("a")]))
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil }
            #expect(shown(engine) == [RecmanPresentation.title(Self.lecture("a"))])
            #expect(engine.snapshot().recordings.added.lessons.count == 1, "hidden, not removed")

            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            setup.runner.setLinks([1: RemoteCourseLinks(links: [link(3)], isComplete: true)])
            await sync(engine, recorder, runs: 3)
            #expect(await run(.setEnabled(true), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.added.lessons.count == 1)
        }
    }

    @Test func unreadableSavedDataIsShownAsAProblemAndKept() async throws {
        try await with { setup in
            let garbage = SettingValue.data(Data("not a plist".utf8))
            setup.install.fakes.settings.set(garbage, for: RecordingsKey.study(1))
            let (engine, recorder) = await signedIn(setup)
            #expect(engine.snapshot().recordings.studyProblem != nil && !engine.snapshot().recordings.canEditStudy)
            #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == .state)
            #expect(setup.install.fakes.settings.value(RecordingsKey.study(1)) == garbage)
        }
    }

    // MARK: Lifetime

    @Test func shutdownDoesNotWaitForTheUserToSignIn() async throws {
        try await with { setup in
            let gate = PlainGate()
            setup.archive.holdLists(gate)
            let (engine, recorder) = await setup.launch()
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.access == .ready && $0.listings[Self.key]?.isLoading == true }
            engine.requestShutdown()
            // A real browser ends what it was asked when it is closed.
            gate.open()
            await recorder.wait(for: .shutdownReady, generation: 0)
            #expect(engine.snapshot().isShutDown && setup.archive.seen.last == "close")
        }
    }

    @Test func storedNamesNeverChange() {
        #expect(RecordingsKey.study(7) == "io.github.tvaccari.beepbar.recordings-study.v1.7")
        #expect(RecordingsKey.added(7) == "io.github.tvaccari.beepbar.recordings-manual.v1.7")
        #expect(RecordingsKey.summaries == "io.github.tvaccari.beepbar.recordings-watch-summary.v1")
        #expect(RecordingsKey.enabled == "io.github.tvaccari.beepbar.recordings-enabled.v1")
    }
}
