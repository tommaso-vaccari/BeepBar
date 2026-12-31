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
    static let key = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
    static let other = RecmanCourseKey(courseCode: "089183", academicYear: 2026)!
    static let courses = [remoteCourse(1, "058167 - ANALISI [2026-27]"), remoteCourse(2, "089183 - FISICA [2026-27]")]

    static func lecture(_ id: String, _ key: RecmanCourseKey = key, day: Int = 1) -> RecmanRecording {
        RecmanRecording(id: id, courseCode: key.courseCode, academicYear: key.academicYear, title: "Lezione \(id)",
                        recordedAt: Date(timeIntervalSince1970: 1_790_000_000 + Double(day) * 86_400), kind: "Lezione", duration: "1h 30m", size: nil,
                        previewURL: URL(string: "https://\(RecmanURLPolicy.archiveHost)\(RecmanURLPolicy.archivePath)?evn_preview_link&transfer_id=\(id)")!)
    }
    static func identity(_ id: String, _ key: RecmanCourseKey = key) -> String { RecordingsStudyState.identity(lecture(id, key)) }

    /// The archive: what it answers, and what was asked of it.
    final class Archive: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [RecmanCourseKey: Result<[RecmanRecording], RecmanBrowserError>] = [:]
        private var signIns: [Result<Void, any Error>] = []
        private var log: [String] = []
        private var listGate: PlainGate?
        private var signInGate: PlainGate?
        private var streams: [Result<RecordingStream, any Error>] = []
        private var streamGate: PlainGate?
        private var jarIsSilent = false
        private var profileGate: PlainGate?
        private var jarGates: (asked: PlainGate, answer: PlainGate)?
        /// Opens `asked` when the host is asked for the cookies, and answers after `answer`.
        func holdCookies(asked: PlainGate, answer: PlainGate) { lock.withLock { jarGates = (asked, answer) } }
        func jar() async {
            guard let gates = lock.withLock({ jarGates }) else { return }
            gates.asked.open()
            await gates.answer.wait()
        }
        /// Opens when the WeBeep profile is asked.
        let profileAsked = PlainGate()
        /// The WeBeep profile has no address.
        var profileIsBlank: Bool { get { lock.withLock { blank } } set { lock.withLock { blank = newValue } } }
        private var blank = false
        /// Holds the answer of the WeBeep profile.
        var profile: PlainGate? { get { lock.withLock { profileGate } } set { lock.withLock { profileGate = newValue } } }
        private var linkAnswer: Result<URL, any Error> = .success(EngineRecordingsTests.playerLink)

        /// The host does not answer in time when it is asked for the cookies.
        var hidesCookies: Bool { get { lock.withLock { jarIsSilent } } set { lock.withLock { jarIsSilent = newValue } } }
        private var renewed: [HTTPCookie]?
        /// What the open browser holds after Polimi renewed its cookies.
        var renewedCookies: [HTTPCookie]? { get { lock.withLock { renewed } } set { lock.withLock { renewed = newValue } } }
        func answerLink(_ result: Result<URL, any Error>) { lock.withLock { linkAnswer = result } }
        private var nextLinks: [Result<URL, any Error>] = []
        private var linkGate: PlainGate?
        /// Answers one link request, before what `answerLink` says.
        func answerLinkOnce(_ result: Result<URL, any Error>) { lock.withLock { nextLinks.append(result) } }
        func holdLinks(_ gate: PlainGate?) { lock.withLock { linkGate = gate } }
        func link(_ id: String) async throws -> URL {
            note("link \(id)")
            await lock.withLock { linkGate }?.wait()
            return try lock.withLock { nextLinks.isEmpty ? linkAnswer : nextLinks.removeFirst() }.get()
        }
        var seen: [String] { lock.withLock { log } }
        private var expected: [String: PlainGate] = [:]
        func note(_ line: String) {
            lock.withLock { log.append(line); return expected.removeValue(forKey: line) }?.open()
        }
        /// Returns once `line` has been asked of the archive.
        func wait(for line: String) async {
            let gate = lock.withLock { () -> PlainGate? in
                if log.contains(line) { return nil }
                let gate = PlainGate()
                expected[line] = gate
                return gate
            }
            await gate?.wait()
        }
        func clear() { lock.withLock { log = [] } }
        func answer(_ key: RecmanCourseKey, _ result: Result<[RecmanRecording], RecmanBrowserError>) { lock.withLock { answers[key] = result } }
        func answerSignIn(_ result: Result<Void, any Error>) { lock.withLock { signIns.append(result) } }
        func answerStream(_ result: Result<RecordingStream, any Error>) { lock.withLock { streams.append(result) } }
        func holdStreams(_ gate: PlainGate?) { lock.withLock { streamGate = gate } }
        func stream(_ what: String) async throws -> RecordingStream {
            note(what)
            await lock.withLock { streamGate }?.wait()
            return try lock.withLock { streams.isEmpty ? .failure(RecmanBrowserError.unavailable) : streams.removeFirst() }.get()
        }
        func holdLists(_ gate: PlainGate?) { lock.withLock { listGate = gate } }
        func holdSignIn(_ gate: PlainGate?) { lock.withLock { signInGate = gate } }
        func list(_ key: RecmanCourseKey) async throws -> [RecmanRecording] {
            note("list \(key.courseCode)")
            await lock.withLock { listGate }?.wait()
            return try (lock.withLock { answers[key] } ?? .success([])).get()
        }
        private var quietAnswer: Result<RecordingStream, any Error> = .failure(RecmanBrowserError.needsEmail)
        private var prepareAnswer: Result<RecordingStream, any Error>?
        private var warmAnswer: Result<Void, any Error> = .success(())
        private var renewAnswer: Result<Void, any Error> = .success(())
        private var warmGate: PlainGate?, prepareGate: PlainGate?, quietGate: PlainGate?
        func answerQuiet(_ result: Result<RecordingStream, any Error>) { lock.withLock { quietAnswer = result } }
        func answerPrepare(_ result: Result<RecordingStream, any Error>) { lock.withLock { prepareAnswer = result } }
        func answerWarm(_ result: Result<Void, any Error>) { lock.withLock { warmAnswer = result } }
        func answerRenewal(_ result: Result<Void, any Error>) { lock.withLock { renewAnswer = result } }
        func holdWarm(_ gate: PlainGate?) { lock.withLock { warmGate = gate } }
        func holdPrepare(_ gate: PlainGate?) { lock.withLock { prepareGate = gate } }
        func holdQuiet(_ gate: PlainGate?) { lock.withLock { quietGate = gate } }
        func warm() async throws {
            note("warm")
            await lock.withLock { warmGate }?.wait()
            try lock.withLock { warmAnswer }.get()
        }
        func renew() async throws { note("renew"); try lock.withLock { renewAnswer }.get() }
        func prepare(_ what: String) async throws -> RecordingStream {
            note(what)
            await lock.withLock { prepareGate }?.wait()
            try Task.checkCancellation()
            return try lock.withLock { prepareAnswer ?? .success(EngineRecordingsTests.stream("prepared")) }.get()
        }
        func quiet() async throws -> RecordingStream {
            note("quiet")
            await lock.withLock { quietGate }?.wait()
            try Task.checkCancellation()
            return try lock.withLock { quietAnswer }.get()
        }
        func signIn() async throws {
            note("signIn")
            await lock.withLock { signInGate }?.wait()
            try lock.withLock { signIns.isEmpty ? .success(()) : signIns.removeFirst() }.get()
        }
    }

    @PageActor final class Browser: RecordingsBrowser {
        let archive: Archive
        var held: [HTTPCookie] = []
        nonisolated init(_ archive: Archive) { self.archive = archive }
        func open(cookies: [HTTPCookie]) async { held = cookies; archive.note("open \(cookies.map(\.name).joined(separator: ","))") }
        func cookies() async -> [HTTPCookie] { await archive.jar(); return archive.hidesCookies ? [] : archive.renewedCookies ?? (held.isEmpty ? [EngineRecordingsTests.cookie("SSO")] : held) }
        func signIn() async throws { try await archive.signIn() }
        func recordings(for key: RecmanCourseKey) async throws -> [RecmanRecording] { try await archive.list(key) }
        func stream(for recording: RecmanRecording, email: PolimiEmail?) async throws -> RecordingStream {
            try await archive.stream("stream \(recording.id)\(email == nil ? "" : " with email")")
        }
        func recoverStream(for recording: RecmanRecording, player: URL, email: PolimiEmail?) async throws -> RecordingStream {
            try await archive.stream("recover \(recording.id)\(email == nil ? "" : " with email")")
        }
        func playbackURL(for recording: RecmanRecording) async throws -> URL {
            try await archive.link(recording.id)
        }
        func warmArchive() async throws { try await archive.warm() }
        func renewWebexTicket(email: PolimiEmail) async throws { try await archive.renew() }
        func prepareStream(for recording: RecmanRecording, player: URL?) async throws -> RecordingStream {
            try await archive.prepare("prepare \(recording.id)\(player == nil ? "" : " from its link")")
        }
        func quietStream(for recording: RecmanRecording) async throws -> RecordingStream { try await archive.quiet() }
        func close() { archive.note("close") }
    }

    static func cookie(_ name: String) -> HTTPCookie {
        HTTPCookie(properties: [.name: name, .value: "synthetic", .domain: ".polimi.it", .path: "/", .secure: "TRUE"])!
    }

    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        private var refusesDeletion = false
        private var refusesRead = false
        /// A disk error: nothing can be read for now.
        var isUnreadable: Bool { get { lock.withLock { refusesRead } } set { lock.withLock { refusesRead = newValue } } }
        private var hold: DispatchSemaphore?
        /// The next read waits for `signal`, on the reader's own queue.
        func holdNextRead(_ gate: DispatchSemaphore) { lock.withLock { hold = gate } }
        func read() -> Data? {
            lock.withLock { let gate = hold; hold = nil; return gate }?.wait()
            return value
        }
        /// A file another program holds open.
        var isLocked: Bool { get { lock.withLock { refusesDeletion } } set { lock.withLock { refusesDeletion = newValue } } }
        /// Called before each deletion: what was already true when the file went.
        var onDelete: (@Sendable () -> Void)? { get { lock.withLock { deleting } } set { lock.withLock { deleting = newValue } } }
        private var deleting: (@Sendable () -> Void)?
        func delete() throws {
            onDelete?()
            try lock.withLock {
                if refusesDeletion { throw CocoaError(.fileWriteNoPermission) }
                data = nil
            }
        }
        private var end: Date?
        /// The saved session ends then.
        var expiry: Date? { get { lock.withLock { data == nil ? nil : end } } set { lock.withLock { end = newValue } } }
        var value: Data? { get { lock.withLock { data } } set { lock.withLock { data = newValue } } }
        private var saves = 0
        /// How many times the engine has written the file, seeding by a test apart.
        var writes: Int { lock.withLock { saves } }
        func write(_ new: Data, newSignIn: Bool) { lock.withLock { data = new; saves += 1; if newSignIn { restarts += 1 } } }
        private var restarts = 0
        /// How many of those writes started the session's days again.
        var restarted: Int { lock.withLock { restarts } }
    }

    struct Setup {
        let install: EngineCoursesTests.Install
        let archive = Archive()
        let session = Box(), listings = Box()
        let runner = FakeSyncRunner()
        /// Locked, nothing of the history can be read or written.
        let disk = Box()

        func launch(audio: LiveAudioPlatform? = nil, refreshes: Bool = true) async -> (BeepbarEngine, EventRecorder) {
            var platform = install.platform()
            let folder = install.storeFolder
            let (archive, session, listings, runner, disk) = (archive, session, listings, runner, disk)
            platform.syncRunner = { _ in runner }
            platform.recordings = RecordingsPlatform(
                makeBrowser: { Browser(archive) },
                session: .init(load: {
                    if session.isUnreadable { throw CocoaError(.fileReadUnknown) }
                    return session.read()
                }, save: { session.write($0, newSignIn: $1) }, delete: { try session.delete() }, expirationDate: { session.expiry }),
                listings: .init(load: { listings.value }, save: { listings.value = $0 }, delete: { try listings.delete() }),
                historyDirectory: {
                    if disk.isLocked { throw CocoaError(.fileWriteOutOfSpace) }
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    return folder
                }, profileEmail: { id, _ in
                    archive.note("profile")
                    archive.profileAsked.open()
                    await archive.profile?.wait()
                    return id == 1 && !archive.profileIsBlank ? "nome.cognome@mail.polimi.it" : nil
                }, liveAudio: audio)
            #expect(platform.recordings?.historyDurability == .durable) // what an app gets
            platform.recordings?.historyDurability = .unflushed
            let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
            let recorder = EventRecorder()
            engine.setObserver { recorder.record($0, $1) }
            if refreshes { await EngineCoursesTests().refreshed(engine, recorder) }
            return (engine, recorder)
        }
    }

    func with(_ body: (Setup) async throws -> Void) async throws {
        let install = try await EngineCoursesTests.Install.make()
        defer { install.remove() }
        install.api.answer("A", .success(Self.courses))
        try await body(Setup(install: install))
    }

    func until(_ engine: BeepbarEngine, _ recorder: EventRecorder, _ condition: (RecordingsSnapshot) -> Bool) async {
        await untilSnapshot(engine, recorder) { condition($0.recordings) }
    }

    /// One snapshot per turn, for the check and for the generation to wait for: a publish between two reads would be
    /// waited for and never come.
    func untilSnapshot(_ engine: BeepbarEngine, _ recorder: EventRecorder, _ condition: (EngineSnapshot) -> Bool) async {
        while !Task.isCancelled {
            let snapshot = engine.snapshot()
            if condition(snapshot) { return }
            await recorder.waitForGeneration(snapshot.generation + 1)
        }
    }

    func run(_ command: RecordingsCommand, _ engine: BeepbarEngine, _ recorder: EventRecorder) async -> EngineStatus? {
        let before = engine.snapshot()
        let waits = before.waitsCompleted
        let status = engine.submit(.recordings(command))
        guard status == .ok else { return status }
        // Its own publish first: the one of the wait below would take the refusal off the snapshot.
        // Only the place of a playing lecture has none.
        if case .report = command {} else { await recorder.waitForGeneration(before.generation + 1) }
        var rejection = engine.snapshot().lastRejection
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
    func signedIn(_ setup: Setup, audio: LiveAudioPlatform? = nil) async -> (BeepbarEngine, EventRecorder) {
        setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("b", day: 2), Self.lecture("c", day: 3)]))
        let (engine, recorder) = await setup.launch(audio: audio)
        #expect(engine.submit(.recordings(.signIn)) == .ok)
        await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil }
        await engine.settleRecordings()
        return (engine, recorder)
    }

    // MARK: Enhanced audio

    private func withAudio(_ body: (Setup, LiveAudioTests.World, BeepbarEngine, EventRecorder) async throws -> Void) async throws {
        try await with { setup in
            let world = LiveAudioTests.World()
            defer { try? FileManager.default.removeItem(at: world.directory) }
            setup.install.fakes.settings.set(.bool(true), for: RecordingsKey.enhancedAudio)
            let (engine, recorder) = await signedIn(setup, audio: world.platform)
            try await body(setup, world, engine, recorder)
        }
    }

    /// Also with enhanced audio off, when no session would come to delete it.
    @Test func whatAnEarlierRunLeftOfEnhancedAudioGoesAtLaunch() async throws {
        try await with { setup in
            let world = LiveAudioTests.World()
            defer { try? FileManager.default.removeItem(at: world.directory) }
            let left = world.directory.appendingPathComponent("left", isDirectory: true)
            try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
            try Data("piece".utf8).write(to: left.appendingPathComponent("frag0.m4s"))
            let (engine, _) = await setup.launch(audio: world.platform, refreshes: false)
            await engine.settleLaunch()
            await engine.settleRecordings()
            #expect(!FileManager.default.fileExists(atPath: left.path))
        }
    }

    @Test func enhancedAudioTakesOverWhereTheLectureIs() async throws {
        try await withAudio { setup, world, engine, recorder in
            #expect(engine.snapshot().recordings.enhancedAudio == EnhancedAudioChoice(kind: .levelled, kinds: [.levelled]))
            #expect(engine.submit(.recordings(.setAudio(.isolated))) == .unsupported)
            let gate = PlainGate()
            world.hold("playlist", gate)
            setup.archive.answerStream(.success(Self.stream()))
            #expect(await run(.play(lessonID: Self.identity("a"), courseID: 1), engine, recorder) == nil)
            await until(engine, recorder) { $0.playback?.phase == .ready }
            let first = try #require(engine.snapshot().recordings.playback)
            #expect(first.stream == Self.stream().url && first.audio == .preparing && !first.keepsPlace)
            #expect(await run(.report(.paused, streamID: first.streamID, position: 100, duration: 240), engine, recorder) == nil)
            gate.open()
            await until(engine, recorder) { $0.playback?.audio == .enhanced }
            let second = try #require(engine.snapshot().recordings.playback)
            #expect(second.streamID > first.streamID && second.stream?.host == "127.0.0.1" && second.keepsPlace && second.startAt == 100)
            #expect(world.seen.contains("out3"))
            // Asked again for what is there already: the player is left alone.
            #expect(await run(.setAudio(.levelled), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.playback == second)

            #expect(await run(.report(.paused, streamID: second.streamID, position: 130, duration: 240), engine, recorder) == nil)
            #expect(await run(.setAudio(nil), engine, recorder) == nil)
            await engine.settleRecordings()
            let third = try #require(engine.snapshot().recordings.playback)
            #expect(third.stream == first.stream && third.streamID > second.streamID && third.keepsPlace && third.startAt == 130 && third.audio == .original)
            #expect(world.seen.contains("server stopped") && engine.snapshot().recordings.enhancedAudio?.kind == nil)
            #expect(setup.archive.seen.filter { $0.hasSuffix(" a") }.count == 1, "Webex is not asked again")
        }
    }

    @Test func audioThatCannotBeEnhancedStaysAsItIsUntilTheStudentAsksAgain() async throws {
        try await withAudio { setup, world, engine, recorder in
            world.refuse("playlist", ProgramFailed())
            let first = try await playing("a", setup, engine, recorder)
            await until(engine, recorder) { $0.playback?.audio == .failed }
            let shown = try #require(engine.snapshot().recordings.playback)
            #expect(shown.streamID == first.streamID && shown.stream == Self.stream().url)
            world.refuse("playlist", nil)
            #expect(await run(.setAudio(.levelled), engine, recorder) == nil)
            await until(engine, recorder) { $0.playback?.audio == .enhanced }
            #expect(await run(.report(.closed, streamID: first.streamID, position: 100, duration: 240), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.playback == nil && world.seen.filter { $0 == "server stopped" }.count == 2, "the one that failed and this one")
        }
    }

    /// A player that gives up on it goes on with Webex's stream; only an address Webex refuses needs a new one.
    @Test func enhancedAudioThatBreaksOffGivesTheLectureBack() async throws {
        try await withAudio { setup, world, engine, recorder in
            _ = try await playing("a", setup, engine, recorder)
            await until(engine, recorder) { $0.playback?.audio == .enhanced }
            var shown = try #require(engine.snapshot().recordings.playback)
            #expect(await run(.playbackFailed(.recoverable, streamID: shown.streamID, position: 50), engine, recorder) == nil)
            shown = try #require(engine.snapshot().recordings.playback)
            #expect(shown.phase == .ready && shown.stream == Self.stream().url && shown.keepsPlace && shown.startAt == 50 && shown.audio == .original)

            #expect(await run(.setAudio(.levelled), engine, recorder) == nil)
            await until(engine, recorder) { $0.playback?.audio != .preparing }
            #expect(engine.snapshot().recordings.playback?.audio == .enhanced)
            shown = try #require(engine.snapshot().recordings.playback)
            world.refuse("fetch 8", LiveAudioFetchError.refused(403))
            // Unwrapped by the test: a wait cut short by the time limit would otherwise crash the whole pass.
            let stream = try #require(shown.stream)
            #expect(await world.ask(stream.path.replacingOccurrences(of: AudioEnhancement.playlistName, with: AudioEnhancement.segmentName(7))).status == 502)
            world.refuse("fetch 8", nil)
            setup.archive.answerStream(.success(Self.stream("two")))
            #expect(await run(.playbackFailed(.recoverable, streamID: shown.streamID, position: 60), engine, recorder) == nil)
            await until(engine, recorder) { $0.playback?.audio == .enhanced && $0.playback?.streamID != shown.streamID }
            #expect(setup.archive.seen.filter { $0 == "recover a" }.count == 1)
            #expect(engine.snapshot().recordings.playback?.startAt == 60)
        }
    }

    // MARK: Playback

    static let playerLink = URL(string: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=abc123")!
    static func stream(_ name: String = "one") -> RecordingStream {
        RecordingStream(url: URL(string: "https://example.invalid/\(name).m3u8")!, title: nil, duration: 5_400, player: playerLink)
    }

    /// Plays `id` and returns the snapshot once the stream is there.
    func playing(_ id: String, _ setup: Setup, _ engine: BeepbarEngine, _ recorder: EventRecorder) async throws -> PlaybackSnapshot {
        setup.archive.answerStream(.success(Self.stream()))
        #expect(await run(.play(lessonID: Self.identity(id), courseID: 1), engine, recorder) == nil)
        await until(engine, recorder) { $0.playback?.phase == .ready && $0.playback?.lessonID == Self.identity(id) }
        await engine.settleRecordings()
        return try #require(engine.snapshot().recordings.playback)
    }

    /// The place comes back at the next Play, also in the next launch, and the end makes the lecture done.
    @Test func aLectureResumesWhereItStoppedAndIsDoneAtItsEnd() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
            let first = try await playing("a", setup, engine, recorder)
            #expect(first.startAt == nil && first.stream == Self.stream().url && first.lessonID == Self.identity("a"))
            let before = engine.snapshot().generation
            #expect(engine.submit(.recordings(.report(.playing, streamID: first.streamID, position: 600, duration: 5_400))) == .ok)
            #expect(await run(.report(.closed, streamID: first.streamID, position: 900, duration: 5_400), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.playback == nil && engine.snapshot().generation <= before + 4, "a place alone announces nothing")
            #expect(engine.snapshot().recordings.progress[Self.identity("a")]?.furthest == 900.0 / 5_400)

            let (second, secondRecorder) = await setup.launch()
            #expect(second.submit(.recordings(.refresh(courseIDs: [], force: true))) == .ok)
            await until(second, secondRecorder) { $0.listings[Self.key]?.updatedAt != nil && $0.listings[Self.key]?.isCached == false }
            await second.settleRecordings()
            let again = try await playing("a", setup, second, secondRecorder)
            #expect(again.startAt == 900)
            #expect(await run(.report(.closed, streamID: again.streamID, position: 5_399, duration: 5_400), second, secondRecorder) == nil)
            await second.settleRecordings()
            let state = second.snapshot().recordings
            #expect(state.progress[Self.identity("a")]?.isCompleted == true && state.study.bookmarks.isEmpty)
            let fromTheTop = try await playing("a", setup, second, secondRecorder)
            #expect(fromTheTop.startAt == nil)
        }
    }

    /// The session running out is not the student closing the lecture (#823).
    @Test func theEndOfTheSessionKeepsThePlaceWithoutCompletingTheLecture() async throws {
        try await with { setup in
            setup.session.expiry = setup.install.fakes.clock.now().addingTimeInterval(86_400)
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
            let shown = try await playing("a", setup, engine, recorder)
            #expect(await run(.report(.paused, streamID: shown.streamID, position: 5_399, duration: 5_400), engine, recorder) == nil)
            await engine.settleRecordings()

            setup.install.fakes.clock.advance(by: 86_400)
            await until(engine, recorder) { $0.access == .needsSignIn }
            await engine.settleRecordings()
            let state = engine.snapshot().recordings
            #expect(state.playback == nil)
            #expect(state.progress[Self.identity("a")]?.furthest == 5_399.0 / 5_400)
            #expect(state.progress[Self.identity("a")]?.isCompleted == false)
            #expect(state.study.bookmarks.count == 1)
        }
    }

    // MARK: `recordings play` (agent CLI, #603)

    private func agent(_ setup: Setup, _ engine: BeepbarEngine, shown: ShownPlayer) -> AgentCLI {
        setup.install.fakes.settings.set(.bool(true), for: AgentCLI.allowedSettingsKey)
        return AgentCLI(
            engine: engine, database: nil, downloadsFolder: FileManager.default.temporaryDirectory, logFile: nil,
            moodle: { _ in FakeMoodle() }, player: engine.agentPlayer { shown.record() })
    }

    private final class ShownPlayer: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var times: Int { lock.withLock { count } }
        func record() { lock.withLock { count += 1 } }
    }

    @Test func anAgentOpensALectureWhereItAsks() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let shown = ShownPlayer()
            let cli = agent(setup, engine, shown: shown)
            // A saved place, which `--at` overrides and a plain `play` resumes from.
            let first = try await playing("a", setup, engine, recorder)
            #expect(await run(.report(.closed, streamID: first.streamID, position: 900, duration: 5_400), engine, recorder) == nil)
            await engine.settleRecordings()

            for (arguments, start) in [(["--at", "60"], 60.0), ([], 900.0)] {
                setup.archive.answerStream(.success(Self.stream()))
                let response = await cli.execute(["recordings", "play", "a"] + arguments)
                #expect(response.exitCode == 0)
                let object = try cliObject(response)
                #expect(object["lessonId"] as? String == Self.identity("a") && object["courseId"] as? String == "1")
                #expect(object["outcome"] as? String == "opening" && object["startAt"] as? Int == (arguments.isEmpty ? nil : 60))
                await until(engine, recorder) { $0.playback?.phase == .ready }
                await engine.settleRecordings()
                let playback = try #require(engine.snapshot().recordings.playback)
                #expect(playback.startAt == start)
                #expect(await run(.report(.paused, streamID: playback.streamID, position: 900, duration: 5_400), engine, recorder) == nil)
                await engine.settleRecordings()
            }
            #expect(shown.times == 2)
        }
    }

    /// What an agent needs to find the lecture that `play` opens: archive first, then the added lessons, over all the pages.
    @Test func anAgentListsTheLecturesItCanOpen() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let cli = agent(setup, engine, shown: ShownPlayer())
            let link = "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/0123456789abcdef0123456789abcdef"
            #expect(await run(.addLesson(link: link, title: "Ospite", courseID: nil), engine, recorder) == nil)
            #expect(await run(.setDone(lessonID: Self.identity("b"), true, leavesWatchlist: false), engine, recorder) == nil)
            await engine.settleRecordings()

            func page(_ arguments: String...) async throws -> (rows: [[String: Any]], document: [String: Any]) {
                let response = await cli.execute(["recordings"] + arguments)
                #expect(response.exitCode == 0 && !String(decoding: response.json, as: UTF8.self).contains("http"))
                let document = try cliObject(response)
                return (try #require(document["items"] as? [[String: Any]]), document)
            }
            let first = try await page("--limit", "2")
            #expect(first.document["total"] as? Int == 4 && first.document["nextOffset"] as? Int == 2)
            #expect(first.document["unavailableCourseIds"] as? [String] == ["2"])
            let last = try await page("--limit", "2", "--offset", "2")
            #expect(last.document["nextOffset"] is NSNull)
            let rows = first.rows + last.rows
            #expect(rows.map { $0["source"] as? String } == ["archive", "archive", "archive", "linked"])
            #expect(Set(rows.prefix(3).compactMap { $0["id"] as? String }) == ["a", "b", "c"] && rows[3]["title"] as? String == "Ospite")
            #expect(rows.first { $0["id"] as? String == "b" }?["completed"] as? Bool == true)
            let ofTheCourse = try await page("--course", "1")
            #expect(ofTheCourse.rows.count == 3 && ofTheCourse.rows.allSatisfy { $0["courseId"] as? String == "1" })
            #expect(try cliCode(await cli.execute(["recordings", "--course", "99"])) == "not_enrolled")

            // What the list calls it, `play` opens.
            setup.archive.answerStream(.success(Self.stream()))
            let lesson = try #require(rows.first?["lessonId"] as? String)
            #expect(try cliObject(await cli.execute(["recordings", "play", lesson]))["lessonId"] as? String == lesson)
            await engine.settleRecordings()

            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            #expect(try cliCode(await cli.execute(["recordings"])) == "recordings_off")
        }
    }

    @Test func anAgentIsToldWhyALectureDoesNotOpen() async throws {
        try await with { setup in
            // The same archive id under two courses: only the full id says which.
            setup.archive.answer(Self.other, .success([Self.lecture("a", Self.other)]))
            let (engine, recorder) = await signedIn(setup)
            let shown = ShownPlayer()
            let cli = agent(setup, engine, shown: shown)
            let foundResponse = await cli.execute(["recordings", "play", "nope"])
            let foundCode = try cliCode(foundResponse)
            #expect(foundCode == "not_found")
            #expect(engine.submit(.recordings(.refresh(courseIDs: [2], force: true))) == .ok)
            await until(engine, recorder) { $0.listings[Self.other]?.updatedAt != nil }
            await engine.settleRecordings()
            let idResponse = await cli.execute(["recordings", "play", "a"])
            let idCode = try cliCode(idResponse)
            #expect(idCode == "ambiguous_id")
            setup.archive.answerStream(.success(Self.stream()))
            #expect(await cli.execute(["recordings", "play", Self.identity("a", Self.other)]).exitCode == 0)
            await engine.settleRecordings()

            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            let offResponse = await cli.execute(["recordings", "play", Self.identity("a")])
            let offCode = try cliCode(offResponse)
            #expect(offCode == "recordings_off")
            #expect(shown.times == 1)
        }
    }

    /// A report about a stream that was replaced says nothing about the one on screen.
    @Test func aLateReportOfAnEarlierStreamIsIgnored() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let first = try await playing("a", setup, engine, recorder)
            let second = try await playing("b", setup, engine, recorder)
            #expect(second.streamID != first.streamID)
            #expect(await run(.report(.closed, streamID: first.streamID, position: 1_000, duration: 5_400), engine, recorder) == nil)
            #expect(await run(.playbackFailed(.recoverable, streamID: first.streamID, position: 5), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.playback == second)
        }
    }

    @Test func aStreamThatBreaksOffIsAskedAgainWithGrowingWaitsThenLeftToTheBrowser() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            var now = try await playing("a", setup, engine, recorder)
            setup.archive.clear()
            for attempt in 0..<4 {
                setup.archive.answerStream(.success(Self.stream("\(attempt)")))
                #expect(engine.submit(.recordings(.playbackFailed(.recoverable, streamID: now.streamID, position: 700))) == .ok)
                if attempt > 0 {
                    await setup.install.fakes.clock.waitForSleepers(1)
                    setup.install.fakes.clock.advance(by: RecordingStreamPolicy.delays[attempt])
                }
                let old = now.streamID
                await until(engine, recorder) { $0.playback?.phase == .ready && $0.playback?.streamID != old }
                now = try #require(engine.snapshot().recordings.playback)
                #expect(now.startAt == 700)
                await engine.settleRecordings()
            }
            #expect(await run(.playbackFailed(.recoverable, streamID: now.streamID, position: 700), engine, recorder) == nil)
            let shown = try #require(engine.snapshot().recordings.playback)
            #expect(shown.phase == .browser && shown.browserLink == Self.playerLink && shown.stream == nil)
            #expect(setup.archive.seen.filter { $0 == "recover a" }.count == 4)
        }
    }

    /// The address is asked of WeBeep only when Webex wants it, and once.
    @Test func webexGetsTheAddressOnlyWhenItAsks() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.clear()
            setup.archive.answerStream(.failure(RecmanStreamFailure(player: Self.playerLink, underlying: RecmanBrowserError.needsEmail)))
            _ = try await playing("a", setup, engine, recorder)
            _ = try await playing("b", setup, engine, recorder)
            #expect(setup.archive.seen.filter { $0.hasPrefix("stream") || $0.hasPrefix("recover") } == ["stream a", "recover a with email", "stream b with email"])
            // The Play log says how the session was found and where the address came from, never the address.
            var starts: [String] = []
            for await message in setup.install.fakes.log.messages where message.hasPrefix("play: start") {
                starts.append(message)
                if starts.count == 2 { break }
            }
            #expect(starts == ["play: start session=cold email=none", "play: start session=cold email=profile"])
        }
    }

    @Test func whatNativePlaybackCannotDoGoesToTheBrowserAndAMissingSessionSaysSo() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answerStream(.failure(RecmanBrowserError.playbackUnavailable))
            #expect(engine.submit(.recordings(.play(lessonID: Self.identity("a"), courseID: 1))) == .ok)
            await until(engine, recorder) { $0.playback?.phase == .browser }
            #expect(engine.snapshot().recordings.playback?.browserLink == Self.playerLink)

            setup.archive.answerStream(.failure(RecmanBrowserError.needsSignIn))
            #expect(engine.submit(.recordings(.play(lessonID: Self.identity("b"), courseID: 1))) == .ok)
            await until(engine, recorder) { $0.access == .needsSignIn }
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.playback?.phase == .stopped && engine.snapshot().recordings.playback?.problem != nil)
            #expect(await run(.play(lessonID: Self.identity("b"), courseID: 1), engine, recorder) == .state)
            #expect(setup.archive.seen.last == "close")
        }
    }

    /// The host learns at the call that a sign-in is needed, and does not wait for an event.
    @Test func aLessonThatNeedsASignInIsRefusedAtTheCall() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(engine.submit(.recordings(.play(lessonID: "nobody", courseID: 1))) == .notFound)
            setup.archive.answerStream(.failure(RecmanBrowserError.needsSignIn))
            #expect(engine.submit(.recordings(.play(lessonID: Self.identity("a"), courseID: 1))) == .ok)
            await until(engine, recorder) { $0.access == .needsSignIn }
            await engine.settleRecordings()
            #expect(engine.submit(.recordings(.play(lessonID: Self.identity("a"), courseID: 1))) == .state)
            #expect(engine.submit(.recordings(.findLink(lessonID: Self.identity("a")))) == .state)
        }
    }

    @Test func theLinkOfALessonIsFoundOnceAndTheListsGoOn() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let gate = PlainGate()
            setup.archive.holdLists(gate)
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.isLoading == true }
            setup.archive.answerLink(.success(Self.playerLink))
            setup.archive.clear()
            #expect(await run(.findLink(lessonID: Self.identity("a")), engine, recorder) == nil)
            setup.archive.holdLists(nil)
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("d", day: 4)]))
            gate.open()
            await until(engine, recorder) { $0.link?.url != nil }
            #expect(engine.snapshot().recordings.link == LessonLink(lessonID: Self.identity("a"), url: Self.playerLink))
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.listings[Self.key]?.recordings?.contains { $0.id == "d" } == true)
            #expect(await run(.findLink(lessonID: Self.identity("a")), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.link?.url == Self.playerLink)
            #expect(setup.archive.seen.filter { $0 == "link a" }.count == 1)
        }
    }

    /// The stream is slow, so the student asks for the page: the answer comes with the stream, or once there is none.
    @Test func aLinkAskedWhileTheLectureOpensIsAnswered() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            for (id, stream) in [("a", Result<RecordingStream, any Error>.success(Self.stream())), ("b", .failure(RecmanBrowserError.unavailable))] {
                let gate = PlainGate()
                setup.archive.holdStreams(gate)
                setup.archive.answerStream(stream)
                #expect(await run(.play(lessonID: Self.identity(id), courseID: 1), engine, recorder) == nil)
                #expect(await run(.findLink(lessonID: Self.identity(id)), engine, recorder) == nil)
                #expect(engine.snapshot().recordings.playback?.phase == .opening)
                setup.archive.holdStreams(nil)
                gate.open()
                await until(engine, recorder) { $0.link?.lessonID == Self.identity(id) && $0.link?.url != nil }
                await engine.settleRecordings()
            }
        }
    }

    @Test func aLectureOpenedInTheBrowserIsNoLongerNew() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("n", day: 5)]))
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.listings[Self.key]?.seenIDs?.contains("n") == false)
            #expect(await run(.findLink(lessonID: Self.identity("n")), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.listings[Self.key]?.seenIDs?.contains("n") == true)
        }
    }

    @Test func aLinkThatIsNotFoundSaysWhyAndAnEndedSessionAsksForASignIn() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answerLink(.failure(RecmanBrowserError.unavailable))
            #expect(await run(.findLink(lessonID: Self.identity("a")), engine, recorder) == nil)
            await until(engine, recorder) { $0.link?.problem != nil }
            #expect(engine.snapshot().recordings.link?.url == nil && engine.snapshot().recordings.access == .ready)
            await engine.settleRecordings()
            setup.archive.answerLink(.failure(RecmanBrowserError.needsSignIn))
            #expect(await run(.findLink(lessonID: Self.identity("b")), engine, recorder) == nil)
            await until(engine, recorder) { $0.access == .needsSignIn && $0.link?.problem != nil }
            await engine.settleRecordings()
        }
    }

    /// Closing the player ends the search, and a list it had pushed aside is read after all.
    @Test func closingWhileTheStreamIsFoundEndsTheSearchAndTheListsGoOn() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let gate = PlainGate()
            setup.archive.holdLists(gate)
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.isLoading == true }
            setup.archive.holdStreams(gate)
            #expect(await run(.play(lessonID: Self.identity("a"), courseID: 1), engine, recorder) == nil)
            let opening = try #require(engine.snapshot().recordings.playback)
            #expect(await run(.report(.closed, streamID: opening.streamID, position: 0, duration: nil), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.playback == nil)
            setup.archive.holdLists(nil)
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("d", day: 4)]))
            gate.open()
            await engine.settleRecordings()
            let state = engine.snapshot().recordings
            #expect(state.playback == nil && state.listings[Self.key]?.recordings?.count == 2 && state.listings[Self.key]?.isLoading == false)
        }
    }

    private func place(_ setup: Setup) throws -> TimeInterval? {
        guard case .data(let data)? = setup.install.fakes.settings.value(RecordingsKey.resume) else { return nil }
        return try PropertyListDecoder().decode(RecordingResumePoints.self, from: data).position(for: Self.identity("a"))
    }

    /// Plays «a», leaves it at `position` and returns once that is saved.
    private func leaving(at position: TimeInterval, _ setup: Setup, _ engine: BeepbarEngine, _ recorder: EventRecorder) async throws {
        let shown = try await playing("a", setup, engine, recorder)
        #expect(await run(.report(.closed, streamID: shown.streamID, position: position, duration: 5_400), engine, recorder) == nil)
        await engine.settleRecordings()
    }

    /// Before the player has reached the saved place it stands at 0, and that is no place.
    @Test func aPlayerClosedBeforeItStartsKeepsThePlace() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            try await leaving(at: 900, setup, engine, recorder)
            let gate = PlainGate()
            setup.archive.holdStreams(gate)
            #expect(await run(.play(lessonID: Self.identity("a"), courseID: 1), engine, recorder) == nil)
            let opening = try #require(engine.snapshot().recordings.playback)
            #expect(await run(.report(.closed, streamID: opening.streamID, position: 0, duration: nil), engine, recorder) == nil)
            gate.open()
            await engine.settleRecordings()
            #expect(try place(setup) == 900)
            #expect(engine.snapshot().recordings.progress[Self.identity("a")]?.furthest == 900.0 / 5_400)

            try await leaving(at: 0, setup, engine, recorder)
            #expect(try place(setup) == 900, "ready, but not there yet")
            let shown = try await playing("a", setup, engine, recorder)
            #expect(engine.submit(.recordings(.report(.playing, streamID: shown.streamID, position: 900, duration: 5_400))) == .ok)
            #expect(await run(.report(.closed, streamID: shown.streamID, position: 300, duration: 5_400), engine, recorder) == nil)
            #expect(try place(setup) == 300, "the student went back")

            let broken = try await playing("a", setup, engine, recorder)
            #expect(await run(.playbackFailed(.permanent, streamID: broken.streamID, position: 0), engine, recorder) == nil)
            #expect(try place(setup) == 300, "it broke before it got there")
        }
    }

    /// The host closes the player while the engine is giving it another stream.
    @Test func closingAStreamThatWasJustReplacedStillCloses() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let first = try await playing("a", setup, engine, recorder)
            setup.archive.answerStream(.success(Self.stream("two")))
            #expect(engine.submit(.recordings(.playbackFailed(.recoverable, streamID: first.streamID, position: 700))) == .ok)
            await until(engine, recorder) { $0.playback?.phase == .ready && $0.playback?.streamID != first.streamID }
            #expect(await run(.report(.closed, streamID: first.streamID, position: 700, duration: 5_400), engine, recorder) == nil)
            #expect(try engine.snapshot().recordings.playback == nil && place(setup) == 700)
        }
    }

    /// The search would use the sign-in's browser and end it.
    @Test func aStreamThatBreaksOffDuringASignInWaitsForTheUser() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let shown = try await playing("a", setup, engine, recorder)
            let gate = PlainGate()
            setup.archive.holdSignIn(gate)
            #expect(await run(.signIn, engine, recorder) == nil)
            #expect(await run(.playbackFailed(.stale, streamID: shown.streamID, position: 700), engine, recorder) == nil)
            let state = engine.snapshot().recordings
            #expect(state.access == .signingIn && state.playback?.phase == .stopped && state.playback?.problem == BeepbarEngine.signInToPlay)
            gate.open()
            await until(engine, recorder) { $0.access == .ready }
            await engine.settleRecordings()
            #expect(try place(setup) == 700)
            // The player still holds the stream: what breaks now is looked at again.
            setup.archive.answerStream(.success(Self.stream("two")))
            #expect(engine.submit(.recordings(.playbackFailed(.stale, streamID: shown.streamID, position: 800))) == .ok)
            await until(engine, recorder) { $0.playback?.phase == .ready }
            #expect(engine.snapshot().recordings.playback?.startAt == 800)
        }
    }

    @Test func aSignInDuringTheWaitForAnotherStreamStopsThePlayer() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            var shown = try await playing("a", setup, engine, recorder)
            setup.archive.answerStream(.success(Self.stream("two")))
            let old = shown.streamID
            #expect(engine.submit(.recordings(.playbackFailed(.recoverable, streamID: old, position: 700))) == .ok)
            await until(engine, recorder) { $0.playback?.phase == .ready && $0.playback?.streamID != old }
            await engine.settleRecordings()
            shown = try #require(engine.snapshot().recordings.playback)
            #expect(await run(.playbackFailed(.recoverable, streamID: shown.streamID, position: 700), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.playback?.phase == .recovering, "the second waits a second")
            #expect(await run(.signIn, engine, recorder) == nil)
            #expect(engine.snapshot().recordings.playback?.phase == .stopped)
        }
    }

    @Test func switchingOffKeepsThePlaces() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let shown = try await playing("a", setup, engine, recorder)
            #expect(engine.submit(.recordings(.report(.playing, streamID: shown.streamID, position: 900, duration: 5_400))) == .ok)
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(try engine.snapshot().recordings.playback == nil && place(setup) == 900)
        }
    }

    /// Only the student ends a lecture: quitting at 95 % does not.
    @Test func quittingSavesThePlaceWithoutCompletingTheLecture() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
            let shown = try await playing("a", setup, engine, recorder)
            #expect(await run(.report(.playing, streamID: shown.streamID, position: 5_130, duration: 5_400), engine, recorder) == nil)
            engine.requestShutdown()
            await recorder.wait(for: .shutdownReady, generation: 0)
            let state = engine.snapshot().recordings
            #expect(state.progress[Self.identity("a")]?.furthest == 0.95 && state.progress[Self.identity("a")]?.isCompleted == false)
            #expect(try state.study.bookmarks.count == 1 && place(setup) == 5_130)
        }
    }

    @Test func playingTheSameLectureAgainIsNoClose() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let shown = try await playing("a", setup, engine, recorder)
            #expect(await run(.report(.playing, streamID: shown.streamID, position: 5_000, duration: 5_400), engine, recorder) == nil)
            let again = try await playing("a", setup, engine, recorder)
            #expect(again.startAt == 5_000)
            #expect(engine.submit(.recordings(.report(.playing, streamID: again.streamID, position: 5_001, duration: 5_400))) == .ok)
            #expect(engine.snapshot().recordings.progress[Self.identity("a")]?.isCompleted == false)
            _ = try await playing("b", setup, engine, recorder)
            #expect(engine.snapshot().recordings.progress[Self.identity("a")]?.isCompleted == true, "another one is")
        }
    }

    /// Closes `id` at `position` while nothing can be saved.
    private func closeUnsaved(_ id: String, at position: TimeInterval, _ setup: Setup, _ engine: BeepbarEngine, _ recorder: EventRecorder) async throws {
        let shown = try await playing(id, setup, engine, recorder)
        #expect(engine.submit(.recordings(.report(.playing, streamID: shown.streamID, position: 600, duration: 5_400))) == .ok)
        setup.disk.isLocked = true
        #expect(await run(.report(.closed, streamID: shown.streamID, position: position, duration: 5_400), engine, recorder) == nil)
        await engine.settleRecordings()
        setup.disk.isLocked = false
        #expect(engine.snapshot().recordings.progress[Self.identity(id)]?.isCompleted != true)
        #expect(engine.snapshot().recordings.listings[Self.key]?.problem == nil, "a place that waits is no problem of the page")
    }

    private func pause(_ id: String, at position: TimeInterval, _ setup: Setup, _ engine: BeepbarEngine, _ recorder: EventRecorder) async throws {
        let shown = try await playing(id, setup, engine, recorder)
        #expect(engine.submit(.recordings(.report(.playing, streamID: shown.streamID, position: position, duration: 5_400))) == .ok)
        #expect(await run(.report(.paused, streamID: shown.streamID, position: position, duration: 5_400), engine, recorder) == nil)
        await engine.settleRecordings()
    }

    @Test func aProgressThatCouldNotBeSavedIsSavedWithTheNext() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
            try await closeUnsaved("a", at: 5_300, setup, engine, recorder)
            try await pause("b", at: 700, setup, engine, recorder)
            let shown = engine.snapshot().recordings
            #expect(shown.progress[Self.identity("a")]?.isCompleted == true && shown.progress[Self.identity("b")]?.furthest == 700.0 / 5_400)
            #expect(!shown.study.bookmarks.contains { $0.id == Self.identity("a") })
        }
    }

    @Test func aLateProgressDoesNotUndoWhatTheStudentSaidMeanwhile() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            try await closeUnsaved("a", at: 5_300, setup, engine, recorder)
            #expect(await run(.setDone(lessonID: Self.identity("a"), true, leavesWatchlist: false), engine, recorder) == nil)
            #expect(await run(.setDone(lessonID: Self.identity("a"), false, leavesWatchlist: false), engine, recorder) == nil)
            try await pause("b", at: 700, setup, engine, recorder)
            #expect(engine.snapshot().recordings.progress[Self.identity("a")]?.isCompleted != true)
        }
    }

    @Test func aLateProgressLeavesTheWatchlistToWhoUntickedAll() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
            try await closeUnsaved("a", at: 5_300, setup, engine, recorder)
            #expect(await run(.setAllDone(courseID: 1, true), engine, recorder) == nil)
            #expect(await run(.setAllDone(courseID: 1, false), engine, recorder) == nil)
            try await pause("b", at: 700, setup, engine, recorder)
            let shown = engine.snapshot().recordings
            #expect(shown.progress[Self.identity("a")]?.isCompleted != true && shown.study.bookmarks.map(\.id) == [Self.identity("a")])
        }
    }

    @Test func aProgressStillWaitingIsSavedWhenBeepBarQuits() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            try await closeUnsaved("a", at: 5_300, setup, engine, recorder)
            engine.requestShutdown()
            await recorder.wait(for: .shutdownReady, generation: 0)
            #expect(engine.snapshot().recordings.progress[Self.identity("a")]?.isCompleted == true)
        }
    }

    @Test func aLateProgressDoesNotBringBackAnOlderPlace() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            try await closeUnsaved("a", at: 2_000, setup, engine, recorder)
            try await pause("a", at: 900, setup, engine, recorder)
            #expect(engine.snapshot().recordings.progress[Self.identity("a")]?.furthest == 900.0 / 5_400)
        }
    }

    /// With its Webex page known, a lecture that cannot be found again opens there. Whatever breaks later is looked at again.
    @Test func whenPolimiNoLongerAnswersTheLectureOpensInTheBrowser() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let shown = try await playing("a", setup, engine, recorder)
            #expect(engine.submit(.recordings(.playbackFailed(.recoverable, streamID: shown.streamID, position: 700))) == .ok)
            for delay in RecordingStreamPolicy.delays.dropFirst() {
                await setup.install.fakes.clock.waitForSleepers(1)
                setup.install.fakes.clock.advance(by: delay)
            }
            await until(engine, recorder) { $0.playback?.phase == .browser || $0.playback?.phase == .stopped }
            let state = engine.snapshot().recordings.playback
            #expect(state?.phase == .browser && state?.browserLink == Self.playerLink)
        }
    }

    @Test func aBrowserPageThatNeedsTheSignInSaysSo() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answerStream(.failure(RecmanBrowserError.playbackUnavailable))
            setup.archive.answerLink(.failure(RecmanBrowserError.needsSignIn))
            #expect(engine.submit(.recordings(.play(lessonID: Self.identity("a"), courseID: 1))) == .ok)
            await until(engine, recorder) { $0.playback?.phase == .stopped }
            await engine.settleRecordings()
            let state = engine.snapshot().recordings
            #expect(state.access == .needsSignIn && state.playback?.problem == BeepbarEngine.signInToPlay)
        }
    }

    /// No answer is not an empty jar, and the cookies of Webex alone are not a Polimi session.
    @Test func onlyARealSessionReplacesTheSavedOne() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let saved = setup.session.value
            #expect(saved != nil)
            setup.archive.hidesCookies = true
            _ = try await playing("a", setup, engine, recorder)
            #expect(setup.session.value == saved)

            setup.archive.hidesCookies = false
            setup.session.value = nil
            #expect(await run(.addLesson(link: Self.playerLink.absoluteString, title: "Ripasso", courseID: 1), engine, recorder) == nil)
            let id = RecordingsStudyState.identity(try #require(engine.snapshot().recordings.added.lessons.first).recording)
            let (second, secondRecorder) = await setup.launch()
            setup.archive.answerStream(.success(Self.stream()))
            #expect(second.submit(.recordings(.play(lessonID: id, courseID: 1))) == .ok)
            await until(second, secondRecorder) { $0.playback?.phase == .ready }
            await second.settleRecordings()
            #expect(setup.session.value == nil)
        }
    }

    @Test func signingOutEndsThePlayerAndKeepsThePlaces() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let shown = try await playing("a", setup, engine, recorder)
            #expect(await run(.report(.paused, streamID: shown.streamID, position: 900, duration: 5_400), engine, recorder) == nil)
            #expect(setup.install.fakes.settings.value(RecordingsKey.resume) != nil)
            #expect(engine.submit(.signOut) == .ok)
            await until(engine, recorder) { $0.access == .off }
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.playback == nil)
            #expect(try place(setup) == 900)
        }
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

    /// #918 A10-F02. The ten days run from the sign-in: signing in again starts them again, whether in
    /// BeepBar's window or with the WeBeep sign-in's cookies, and renewed cookies of a session do not.
    @Test func onlyANewSignInRestartsTheSessionsDays() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(setup.session.restarted == 1)
            func refresh() async {
                #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
                await engine.settleRecordings()
            }
            func expectRenewal(_ value: String) async {
                let (writes, restarted) = (setup.session.writes, setup.session.restarted)
                setup.archive.renewedCookies = [Self.cookie(value)]
                await refresh()
                #expect(setup.session.writes == writes + 1 && setup.session.restarted == restarted)
                setup.archive.renewedCookies = nil
            }
            await expectRenewal("SSO_RENEWED")

            setup.archive.answer(Self.key, .failure(.needsSignIn))
            await refresh()
            await until(engine, recorder) { $0.access == .needsSignIn }
            setup.archive.answer(Self.key, .success([Self.lecture("a")]))
            #expect(await run(.signIn, engine, recorder) == nil)
            await until(engine, recorder) { $0.access == .ready }
            await engine.settleRecordings()
            #expect(setup.session.restarted == 2)
            await expectRenewal("SSO_RENEWED_AGAIN")

            #expect(await run(.offerSession(cookies: [Self.cookie("SSO_WEBEEP")], owner: 1), engine, recorder) == nil)
            await refresh()
            #expect(setup.session.restarted == 3)
            await expectRenewal("SSO_RENEWED_LAST")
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

    /// One time limit after a sync is noise; three in a row, or one the user asked for, are not.
    @Test func afterASyncPolimiNotAnsweringIsSaidFromTheThirdTime() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answer(Self.key, .failure(.unavailable))
            for expected in [nil, nil, RecordingsProblem.unavailable] {
                await engine.refreshRecordings(after: .completed(conflicts: 0, failures: 0), trigger: .manual)
                await engine.settleRecordings()
                #expect(engine.snapshot().recordings.listings[Self.key]?.problem == expected)
                #expect(engine.snapshot().recordings.listings[Self.key]?.isLoading == false)
            }
            setup.archive.answer(Self.key, .success([Self.lecture("a")]))
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await engine.settleRecordings()
            setup.archive.answer(Self.key, .failure(.unavailable))
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.listings[Self.key]?.problem == .unavailable)
        }
    }

    private func sync(_ engine: BeepbarEngine, _ trigger: RunTrigger = .manual) async {
        let events = await engine.refreshRecordings(after: .completed(conflicts: 0, failures: 0), trigger: trigger)
        await engine.publish(events, rejection: nil)
        await engine.settleRecordings()
    }

    @Test func aSyncAnnouncesTheNewLecturesOnceAndThePagesDoNot() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(engine.snapshot().notifications.items.isEmpty, "the first list is not news")
            let first = [Self.lecture("a"), Self.lecture("b", day: 2), Self.lecture("c", day: 3)]
            setup.archive.answer(Self.key, .success(first + [Self.lecture("d", day: 4)]))
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().notifications.items.isEmpty, "the user is looking at it")

            setup.archive.answer(Self.key, .success(first + (4...6).map { Self.lecture("n\($0)", day: $0) }))
            await sync(engine)
            await sync(engine)
            let items = engine.snapshot().notifications.items
            #expect(items.map(\.kind) == [.newRecordings] && items.first?.destination == .recordings)
            #expect(items.first?.title.english == "3 new recordings")

            #expect(engine.submit(.updateSettings([.notificationsEnabled(false)])) == .ok)
            #expect(await run(.markSeen(courseID: 1), engine, recorder) == nil)
            setup.archive.answer(Self.key, .success(first + [Self.lecture("z", day: 9)]))
            await sync(engine)
            #expect(engine.snapshot().notifications.items.isEmpty)
        }
    }

    /// Playing a lecture takes the browser from the lists; what the sync finds afterwards is still announced.
    @Test func aStreamAskedDuringASyncDoesNotSwallowTheAnnouncement() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("d", day: 4)]))
            let gate = PlainGate()
            setup.archive.holdLists(gate)
            setup.archive.clear()
            await engine.refreshRecordings(after: .completed(conflicts: 0, failures: 0), trigger: .manual)
            setup.archive.answerStream(.success(Self.stream()))
            #expect(engine.submit(.recordings(.play(lessonID: Self.identity("a"), courseID: 1))) == .ok)
            setup.archive.holdLists(nil)
            gate.open()
            await until(engine, recorder) { $0.playback?.phase == .ready }
            await engine.settleRecordings()
            #expect(engine.snapshot().notifications.items.map(\.kind) == [.newRecordings])
        }
    }

    @Test func anExpiredPolimiSignInIsAnnouncedOncePerExpiry() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            var kinds: [EngineNotificationKind] { engine.snapshot().notifications.items.map(\.kind) }
            setup.archive.answer(Self.key, .failure(.needsSignIn))
            await sync(engine)
            #expect(engine.snapshot().recordings.access == .needsSignIn && kinds == [.recordingsSignInExpired])
            await sync(engine)
            #expect(kinds == [.recordingsSignInExpired], "the same expiry")

            setup.archive.answer(Self.key, .success([Self.lecture("a")]))
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.access == .ready && $0.listings[Self.key]?.isLoading == false }
            await engine.settleRecordings()
            setup.archive.answer(Self.key, .failure(.needsSignIn))
            await sync(engine)
            #expect(kinds == [.recordingsSignInExpired, .recordingsSignInExpired])

            // Found by a page, where the user sees it only if they look: the next sync says so.
            setup.archive.answer(Self.key, .success([Self.lecture("a")]))
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.access == .ready && $0.listings[Self.key]?.isLoading == false }
            await engine.settleRecordings()
            setup.archive.answer(Self.key, .failure(.needsSignIn))
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await until(engine, recorder) { $0.access == .needsSignIn }
            await engine.settleRecordings()
            #expect(kinds.count == 2)
            for silent in [RunOutcome.serviceFailure(.authenticationExpired), .credentialUnavailable] {
                #expect(await engine.refreshRecordings(after: silent, trigger: .automatic).isEmpty, "WeBeep's own sign-in comes first")
            }
            let events = await engine.refreshRecordings(after: .localFailure, trigger: .automatic)
            await engine.publish(events, rejection: nil)
            #expect(kinds.count == 3)
        }
    }

    /// Who never had a session, and who has started the sign-in, know.
    @Test func aMissingSignInIsNoExpiry() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch()
            await sync(engine)
            #expect(engine.snapshot().recordings.access == .needsSignIn && engine.snapshot().notifications.items.isEmpty)

            setup.archive.answer(Self.key, .success([Self.lecture("a")]))
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil }
            await engine.settleRecordings()
            setup.archive.answer(Self.key, .failure(.needsSignIn))
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await until(engine, recorder) { $0.access == .needsSignIn }
            setup.archive.answerSignIn(.failure(CancellationError()))
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.access == .needsSignIn }
            await engine.settleRecordings()
            await sync(engine)
            #expect(engine.snapshot().notifications.items.isEmpty)
        }
    }

    /// The network can have become a metered one while the sync ran.
    @Test func anAutomaticRefreshLooksAtTheNetworkAsItIsNow() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.install.fakes.clock.advance(by: 3_600)
            #expect(engine.submit(.updateSettings([.dataSaver(true)])) == .ok)
            #expect(await run(.markSeen(courseID: 1), engine, recorder) == nil)
            setup.archive.clear()
            setup.install.fakes.network.update(reachable: true, constraint: .metered)
            await engine.refreshRecordings(after: .completed(conflicts: 0, failures: 0), trigger: .automatic)
            await engine.settleRecordings()
            #expect(setup.archive.seen.isEmpty)
            setup.install.fakes.network.update(reachable: true, constraint: .none)
            await engine.refreshRecordings(after: .completed(conflicts: 0, failures: 0), trigger: .automatic)
            await engine.settleRecordings()
            #expect(setup.archive.seen.contains("list 058167"))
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
            var nothing = RecordingsSnapshot()
            nothing.canForgetStudyData = true // the Watchlist is still there
            nothing.historyID = engine.snapshot().recordings.historyID // the history was replaced
            nothing.ownerUserID = 1 // the account is still signed in
            #expect(engine.snapshot().recordings == nothing)
            #expect(setup.session.value == nil && setup.listings.value == nil)
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            #expect(await run(.signIn, engine, recorder) == .state)

            #expect(engine.submit(.recordings(.setEnabled(true))) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil }
            let state = engine.snapshot().recordings
            #expect(state.study.bookmarks.map(\.id) == [Self.identity("a")] && state.progress.values.allSatisfy { $0 == .untouched })
        }
    }

    @Test func switchingOffForgetsTheAddedLessonsProgressOfEveryAccount() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            var lesson = ManualWebexLesson(title: "Added", courseName: "", link: URL(string: "https://politecnicomilano.webex.com/x")!, addedAt: Date(timeIntervalSince1970: 0))
            lesson.progress = RecordingWatchEntry(furthest: 0.5, completed: .manual)
            let other = RecordingsKey.added(8)
            setup.install.fakes.settings.set(.data(try PropertyListEncoder().encode(ManualWebexLessons(lessons: [lesson]))), for: other)
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            guard case .data(let data)? = setup.install.fakes.settings.value(other) else { Issue.record("The list is gone"); return }
            let saved = try PropertyListDecoder().decode(ManualWebexLessons.self, from: data)
            #expect(saved.lessons.map(\.id) == [lesson.id] && saved.lessons.first?.progress != lesson.progress)
        }
    }

    /// Nobody may ever switch them on again: the next launch finishes what could not be deleted.
    @Test func whatCouldNotBeDeletedGoesAtTheNextLaunch() async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            let pending = [RecordingsKey.sessionDiscarded, RecordingsKey.listingsDeletionPending, RecordingsKey.historyDeletionPending]
            let (engine, recorder) = await signedIn(setup)
            #expect(setup.session.value != nil && setup.listings.value != nil)
            (setup.session.isLocked, setup.listings.isLocked) = (true, true)
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(setup.session.value != nil && setup.listings.value != nil)
            #expect(pending.map { settings.value($0) == .bool(true) } == [true, true, false])

            // The history, cut off by the end of the process: a file of a namespace that is gone.
            let left = setup.install.storeFolder.appendingPathComponent("recordings-seen-v2-\(UUID().uuidString).sqlite")
            try Data("old".utf8).write(to: left)
            settings.set(.bool(true), for: RecordingsKey.historyDeletionPending)
            (setup.session.isLocked, setup.listings.isLocked) = (false, false)
            let (second, _) = await setup.launch()
            await second.settleRecordings()
            #expect(setup.session.value == nil && setup.listings.value == nil && !FileManager.default.fileExists(atPath: left.path))
            #expect(pending.allSatisfy { settings.value($0) == nil })
        }
    }

    /// Another person signs in while the engine runs: nothing of the first one is on screen or on the disk.
    @Test func anotherPersonSigningInFindsNothingOfTheFirst() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
            setup.install.api.answer("B", userID: 22, .success(Self.courses))
            setup.install.fakes.validator.answer("B", .success(FakeAccountValidator.info(userID: 22)))
            _ = engine.submit(.completeLogin(callbackURL: EngineCoursesTests().loginCallback("B"), cookies: []))
            await until(engine, recorder) { $0.access == .ready && $0.study.bookmarks.isEmpty }
            await engine.settleRecordings()
            let state = engine.snapshot().recordings
            #expect(state.study.bookmarks.isEmpty && state.summaries.isEmpty && state.progress.isEmpty && state.listings.isEmpty)
            #expect(setup.session.value == nil && setup.listings.value == nil)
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
            var blank = RecordingsSnapshot()
            blank.historyID = engine.snapshot().recordings.historyID
            #expect(setup.session.value == nil && engine.snapshot().recordings == blank)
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

    /// The tick is saved after the next command: a newer choice for the lesson stands.
    @Test func aNewerChoiceKeepsTheLessonOnTheWatchlist() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
            await engine.tickThenKeep(Self.identity("a"))
            await engine.settleRecordings()
            let state = engine.snapshot().recordings
            #expect(state.progress[Self.identity("a")]?.isCompleted == true && state.study.bookmarks.map(\.id) == [Self.identity("a")])
        }
    }

    /// Before the first count nobody can say that all is seen; a saved count stands while the lists load.
    @Test func theTrayCountsWithWhatWasSaved() {
        func tray(_ edit: (inout RecordingsSnapshot) -> Void) -> String {
            var s = Fx.recordings(.english, edit)
            s.sync.phase = .synced(SyncCompletionSummary(completedAt: Date(), added: 0, updated: 0, unchanged: 1, preservedLocal: 0, conflicts: 0, failures: 0))
            return ReadModels.build(.tray, snapshot: s, inputs: PresentationInputs(s))!.compact()
        }
        let nothing = tray { r in (r.listings, r.progress, r.added) = ([:], [:], ManualWebexLessons()) }
        #expect(!nothing.contains("caughtup") && nothing.contains("\"toWatchTotal\":0"))
        let saved = tray { r in
            r.listings[Self.key]?.isCached = true
            r.progress = [:]
            r.added = ManualWebexLessons()
            r.summaries[Self.key] = CourseWatchSummary(done: 38, total: 40, remainingMinutes: 180, unknownDurationCount: 0, next: r.listings[Self.key]?.recordings?[1])
        }
        #expect(saved.contains("\"toWatchTotal\":2") && saved.contains("Gradient descent") && !saved.contains("caughtup"))
        let done = tray { r in
            r.added = ManualWebexLessons()
            r.summaries[Self.key] = CourseWatchSummary(done: 40, total: 40, remainingMinutes: 0, unknownDurationCount: 0)
        }
        #expect(done.contains("caughtup"))
    }

    /// The tray offers what the Mac panel's hero offers (#918): a lesson already started first, else the
    /// newest, not the first course with something left. From the saved counts alone, without lists. The
    /// Mac's half of this example is `theHeroFollowsTheTraysExample` in `MenuPanelHeroTests`.
    @Test func theTraysNextLessonIsTheStartedOneElseTheNewest() throws {
        let keys = [Self.key, Self.other, RecmanCourseKey(courseCode: "054301", academicYear: 2026)!]
        let lectures = [Self.lecture("r1", keys[0], day: 9), Self.lecture("r2", keys[1], day: 3), Self.lecture("r3", keys[2], day: 12)]
        let courses = (1...3).map { id in
            CourseSnapshot(id: Int64(id), shortName: "", abbreviation: "C\(id)", displayName: "", title: "", sidebarName: "", folder: "",
                           isEnabled: true, isVisible: true, startDate: nil, endDate: nil, imageURL: nil)
        }
        func next(watched: Double?) throws -> Int {
            let s = Fx.snapshot(courses: courses) {
                $0.recordings.isEnabled = true
                for (index, key) in keys.enumerated() {
                    $0.recordings.keys[Int64(index + 1)] = key
                    $0.recordings.summaries[key] = CourseWatchSummary(done: 3, total: 10, remainingMinutes: 300, unknownDurationCount: 0, next: lectures[index])
                }
                if let watched { $0.recordings.progress[Self.identity("r2", keys[1])] = RecordingWatchEntry(furthest: watched) }
            }
            let json = ReadModels.build(.tray, snapshot: s, inputs: PresentationInputs(s))!.compact()
            let tray = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return try #require((tray["nextLesson"] as? [String: Any])?["courseId"] as? Int)
        }
        #expect(try next(watched: 0.38) == 2)
        #expect(try next(watched: nil) == 3)
        // Under 1%: the panel does not call it started.
        #expect(try next(watched: 0.001) == 3)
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
                await untilSnapshot(engine, recorder) { $0.sync.recentRuns.count >= runs && !$0.sync.isActive }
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
            // What the pages hide, an agent is not given either (#918 A06-F01).
            let listed = try cliObject(await agent(setup, engine, shown: ShownPlayer()).execute(["recordings"]))
            #expect(listed["total"] as? Int == 1)
            #expect((listed["items"] as? [[String: Any]])?.map { $0["source"] as? String } == ["archive"])

            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            setup.runner.setLinks([1: RemoteCourseLinks(links: [link(3)], isComplete: true)])
            await sync(engine, recorder, runs: 3)
            #expect(await run(.setEnabled(true), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.added.lessons.count == 1)
        }
    }

    /// The links a run found before the account changed are not the next account's (#488).
    @Test func theLinksOfARunThatOutlivesItsAccountAreDropped() async throws {
        try await with { setup in
            let link = RemoteContentLink(
                moduleID: 1, moduleName: "Lecture 01 - October 25, 2026", sectionName: "Recordings",
                url: URL(string: "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/1123456789abcdef0123456789abcdef/playback")!)
            setup.runner.setLinks([1: RemoteCourseLinks(links: [link], isComplete: true)])
            let gate = PlainGate()
            setup.runner.holdLinks(gate)
            let (engine, recorder) = await setup.launch()
            #expect(engine.submit(.startSync(.all)) == .ok)
            for await _ in setup.runner.started { break }

            setup.install.fakes.validator.answer("B", .success(FakeAccountValidator.info(userID: 2)))
            setup.install.api.answer("B", userID: 2, .success(Self.courses))
            let callback = URL(string: "moodlemobile://token=" + Data("site:::B".utf8).base64EncodedString())!
            let epoch = engine.snapshot().account.accountEpoch
            #expect(engine.submit(.completeLogin(callbackURL: callback, cookies: [])) == .ok)
            await untilSnapshot(engine, recorder) { $0.account.accountEpoch > epoch && $0.account.state == .connected && !$0.courses.isLoading }
            gate.open()
            // The superseded run is over once a new one may hand its links over.
            await engine.awaitRetiredRun()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.added.lessons.isEmpty)
        }
    }

    /// What an incomplete list lacks may still be on the page: only a complete one forgets that a lesson was deleted.
    @Test(arguments: [false, true]) func onlyACompleteListForgetsADeletedLesson(isComplete: Bool) async throws {
        try await with { setup in
            func link(_ id: Int) -> RemoteContentLink {
                RemoteContentLink(
                    moduleID: Int64(id), moduleName: "Lecture 0\(id) - October 25, 2026", sectionName: "Recordings",
                    url: URL(string: "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(id)123456789abcdef0123456789abcdef/playback")!)
            }
            let (engine, recorder) = await setup.launch()
            func sync(_ links: [RemoteContentLink], isComplete: Bool, runs: Int) async -> Int {
                setup.runner.setLinks([1: RemoteCourseLinks(links: links, isComplete: isComplete)])
                #expect(engine.submit(.startSync(.all)) == .ok)
                await untilSnapshot(engine, recorder) { $0.sync.recentRuns.count >= runs && !$0.sync.isActive }
                return engine.snapshot().recordings.added.lessons.count
            }
            #expect(await sync([link(1)], isComplete: true, runs: 1) == 1)
            let lesson = try #require(engine.snapshot().recordings.added.lessons.first)
            #expect(await run(.deleteLesson(lessonID: RecordingsStudyState.identity(lesson.recording)), engine, recorder) == nil)
            #expect(await sync([], isComplete: isComplete, runs: 2) == 0)
            #expect(await sync([link(1)], isComplete: true, runs: 3) == (isComplete ? 1 : 0))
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

    /// The next launch without Moodle: what is saved is shown, but only to the sign-in it was saved for.
    @Test(arguments: ["A", "B"]) func withoutTheNetworkWhatIsSavedIsShownToTheSameSignIn(token: String) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
            await engine.settleRecordings()
            await engine.settleCourseListIO()

            setup.install.api.answer("A", .failure(URLError(.notConnectedToInternet)))
            setup.install.api.answer("B", .failure(URLError(.notConnectedToInternet)))
            try setup.install.fakes.credentials.save(token)
            // Only Moodle is offline: the archive still answers, and its fresh list replaces the saved one. Held, so
            // that the saved one can be checked; opened on every way out, as settling waits for it.
            let lists = PlainGate()
            setup.archive.holdLists(lists)
            defer { lists.open() }
            let (second, secondRecorder) = await setup.launch(refreshes: false)
            await EngineCoursesTests().askForSavedCourses(second, secondRecorder)
            #expect(second.submit(.refreshCourses) == .ok)
            await untilSnapshot(second, secondRecorder) { $0.courses.loadError != nil }
            await second.settleCourseListIO()
            _ = second.submit(.recordings(.refresh(courseIDs: [], force: false)))
            if token == "A" {
                var saved: CourseRecordings?
                await until(second, secondRecorder) { saved = $0.listings[Self.key]; return saved?.recordings?.count == 3 }
                #expect(saved?.isCached == true)
            }
            lists.open()
            await second.settleRecordings()
            if token == "A" { #expect(second.snapshot().recordings.listings[Self.key]?.isCached == false) }
            #expect(second.snapshot().recordings.study.bookmarks.count == (token == "A" ? 1 : 0))
            #expect(second.snapshot().recordings.listings.isEmpty == (token == "B"))

            // Another sign-in behind BeepBar's back, and still no answer: whose it is, nobody knows.
            try setup.install.fakes.credentials.save("B")
            await EngineCoursesTests().refreshAgain(second, secondRecorder)
            #expect(second.snapshot().recordings.listings.isEmpty && second.snapshot().recordings.study.bookmarks.isEmpty)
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
            // The list may be asked of it while it goes: the two run side by side.
            #expect(engine.snapshot().isShutDown && setup.archive.seen.contains("close"))
        }
    }

    /// A lecture ticked right before the app quits is also seen: one write asks for the other.
    @Test func shutdownWaitsForWhatATickWrites() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answer(Self.key, .success(["a", "b", "c", "d"].map { Self.lecture($0) }))
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await until(engine, recorder) { $0.summaries[Self.key]?.newCount == 1 }
            await engine.settleRecordings()
            #expect(engine.submit(.recordings(.setDone(lessonID: Self.identity("d"), true, leavesWatchlist: false))) == .ok)
            engine.requestShutdown()
            await recorder.wait(for: .shutdownReady, generation: 0)
            let state = engine.snapshot().recordings
            #expect(state.listings[Self.key]?.seenIDs?.contains("d") == true && state.summaries[Self.key]?.newCount == nil)
            #expect(state.summaries[Self.key]?.done == 1)
        }
    }

    // MARK: Forgetting the study data

    /// Watchlist, an added lesson, a tick and a place, for account 1.
    private func studied(_ setup: Setup) async throws -> (BeepbarEngine, EventRecorder) {
        let (engine, recorder) = await signedIn(setup)
        #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
        #expect(await run(.addLesson(link: Self.playerLink.absoluteString, title: "Recupero", courseID: 1), engine, recorder) == nil)
        #expect(await run(.setDone(lessonID: Self.identity("b"), true, leavesWatchlist: false), engine, recorder) == nil)
        try await leaving(at: 900, setup, engine, recorder)
        let state = engine.snapshot().recordings
        #expect(state.study.bookmarks.count == 1 && state.added.lessons.count == 1 && state.progress[Self.identity("b")]?.isCompleted == true)
        #expect(try place(setup) == 900)
        return (engine, recorder)
    }

    private func expectForgotten(_ setup: Setup, _ state: RecordingsSnapshot) throws {
        #expect(state.study.bookmarks.isEmpty && state.added.lessons.isEmpty && state.listings.isEmpty && state.progress.isEmpty && state.summaries.isEmpty)
        #expect(state.playback == nil)
        let settings = setup.install.fakes.settings
        for key in [RecordingsKey.study(1), RecordingsKey.added(1), RecordingsKey.resume, RecordingsKey.summaries] { #expect(settings.value(key) == nil, "\(key)") }
        #expect(setup.listings.value == nil)
    }

    @Test func forgettingErasesTheStudyDataOfThisAccountAlone() async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            let others = SettingValue.data(Data("another account".utf8))
            for key in [RecordingsKey.study(99), RecordingsKey.added(99)] { settings.set(others, for: key) }
            let (engine, recorder) = try await studied(setup)
            #expect(await run(.setEmail(Self.address), engine, recorder) == nil)
            await engine.settleRecordings()
            let session = setup.session.value
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            await engine.settleRecordings()

            let state = engine.snapshot().recordings
            try expectForgotten(setup, state)
            #expect(state.isEnabled && state.access == .ready && state.canEditStudy && state.canAddLessons && state.canForgetStudyData)
            #expect(session != nil && setup.session.value == session && state.email == Self.address)
            #expect(settings.value(RecordingsKey.expiryNotice) != nil)
            #expect(settings.value(RecordingsKey.historyDeletionPending) == nil)
            for key in [RecordingsKey.study(99), RecordingsKey.added(99)] { #expect(settings.value(key) == others) }

            // The next launch, with the same session.
            let (second, secondRecorder) = await setup.launch()
            setup.archive.clear()
            #expect(second.submit(.recordings(.refresh(courseIDs: [], force: true))) == .ok)
            await until(second, secondRecorder) { $0.listings[Self.key]?.updatedAt != nil }
            await second.settleRecordings()
            let again = second.snapshot().recordings
            #expect(again.study.bookmarks.isEmpty && again.added.lessons.isEmpty && !again.progress.isEmpty)
            #expect(again.progress.values.allSatisfy { $0 == .untouched })
            #expect(setup.archive.seen.first == "open SSO")
        }
    }

    /// A lecture in the player, a progress still to be saved and a list on its way: none of them brings anything back.
    @Test func whatComesLateBringsNothingBack() async throws {
        try await with { setup in
            let (engine, recorder) = try await studied(setup)
            try await closeUnsaved("c", at: 5_300, setup, engine, recorder)
            let shown = try await playing("a", setup, engine, recorder)
            #expect(engine.submit(.recordings(.report(.playing, streamID: shown.streamID, position: 1_500, duration: 5_400))) == .ok)
            let gate = PlainGate()
            setup.archive.holdLists(gate)
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.isLoading == true }

            await engine.tickThenForget(Self.identity("b"))
            #expect(await run(.report(.closed, streamID: shown.streamID, position: 5_399, duration: 5_400), engine, recorder) == nil)
            setup.archive.holdLists(nil)
            gate.open()
            await engine.settleRecordings()
            try expectForgotten(setup, engine.snapshot().recordings)

            // The next checkpoint has nothing older to save.
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await engine.settleRecordings()
            try await pause("a", at: 60, setup, engine, recorder)
            let state = engine.snapshot().recordings
            #expect(state.progress[Self.identity("b")] == .untouched && state.progress[Self.identity("c")] == .untouched)
            #expect(state.progress[Self.identity("a")]?.furthest == 60.0 / 5_400)
        }
    }

    @Test func forgettingWorksSwitchedOffAndNeedsAnAccount() async throws {
        try await with { setup in
            let (engine, recorder) = try await studied(setup)
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            #expect(engine.snapshot().recordings.canForgetStudyData)
            #expect(setup.install.fakes.settings.value(RecordingsKey.study(1)) != nil)
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            await engine.settleRecordings()
            try expectForgotten(setup, engine.snapshot().recordings)
            #expect(engine.snapshot().recordings.access == .off && !engine.snapshot().recordings.isEnabled)

            #expect(engine.submit(.signOut) == .ok)
            await until(engine, recorder) { !$0.canForgetStudyData }
            #expect(engine.submit(.recordings(.forgetStudyData)) == .notSignedIn)
        }
    }

    /// Before Moodle has said whose account it is, nobody's data can be named.
    @Test func forgettingWaitsUntilTheAccountIsKnown() async throws {
        try await with { setup in
            let (engine, _) = await setup.launch(refreshes: false)
            #expect(!engine.snapshot().recordings.canForgetStudyData)
            #expect(engine.submit(.recordings(.forgetStudyData)) == .state)
        }
    }

    @Test func forgettingDuringASignInEndsIt() async throws {
        try await with { setup in
            let gate = PlainGate()
            setup.archive.holdSignIn(gate)
            let (engine, recorder) = await setup.launch()
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.access == .signingIn }
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            #expect(engine.snapshot().recordings.access == .needsSignIn)
            gate.open()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.access == .needsSignIn && setup.session.value == nil)
        }
    }

    /// The sign-in worked, but nothing of it is on disk yet: it is not a session the next launch would find.
    @Test func forgettingBeforeTheSessionIsSavedAsksForTheSignInAgain() async throws {
        try await with { setup in
            let (asked, answer) = (PlainGate(), PlainGate())
            setup.archive.holdCookies(asked: asked, answer: answer)
            let (engine, recorder) = await setup.launch()
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await asked.wait()
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            answer.open()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.access == .needsSignIn && setup.session.value == nil)
        }
    }

    /// The old keys go with the data they would bring back, also when a claim of them is under way.
    @Test func forgettingDropsTheHistoryThatWasStillToBeImported() async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            setup.session.value = try Self.savedSession(owner: 1, setup)
            settings.set(.strings(["a", "b"]), for: RecordingsKey.acknowledged)
            settings.set(.strings(["\(Self.key.courseCode)-\(Self.key.academicYear)"]), for: RecordingsKey.baselined)
            let (engine, recorder) = await setup.launch()
            #expect(settings.value(RecordingsKey.acknowledged) != nil && settings.value(RecordingsKey.baselined) != nil)
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            #expect(settings.value(RecordingsKey.acknowledged) == nil && settings.value(RecordingsKey.baselined) == nil)
            await engine.settleRecordings()
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("b", day: 2), Self.lecture("c", day: 3)]))
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil }
            await engine.settleRecordings()
            // A first list again: with the old history, "c" would be new.
            #expect(engine.snapshot().recordings.listings[Self.key]?.seenIDs == ["a", "b", "c"])

            let (second, _) = await refreshedList(setup)
            #expect(second.snapshot().recordings.listings[Self.key]?.seenIDs == ["a", "b", "c"])
            #expect(settings.value(RecordingsKey.acknowledged) == nil && settings.value(RecordingsKey.baselined) == nil)
        }
    }

    // MARK: The address and the end of the session

    private static let address = PolimiEmail("mario.rossi@polimi.it")!, profile = PolimiEmail("nome.cognome@mail.polimi.it")!
    private func savedEmail(_ setup: Setup) -> String? {
        guard let data = setup.session.value, let saved = try? RecmanSessionCodec.decode(data, now: setup.install.fakes.clock.now()) else { return "no session" }
        return saved.email
    }

    @Test func theAddressComesFromTheProfileOnceAndTheStudentsWins() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(engine.snapshot().recordings.email == nil)
            #expect(await run(.showAccount, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.email == Self.profile)
            #expect(savedEmail(setup) == Self.profile.value)
            #expect(await run(.setEmail(Self.address), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(savedEmail(setup) == Self.address.value)
            #expect(await run(.showAccount, engine, recorder) == nil)
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.email == Self.address && setup.archive.seen.filter { $0 == "profile" }.count == 1)

            let (second, secondRecorder) = await setup.launch()
            #expect(await run(.showAccount, second, secondRecorder) == nil)
            await second.settleRecordings()
            #expect(second.snapshot().recordings.email == Self.address && setup.archive.seen.filter { $0 == "profile" }.count == 1)
            // Webex gets it at the first try.
            #expect(await run(.refresh(courseIDs: [], force: true), second, secondRecorder) == nil)
            await second.settleRecordings()
            _ = try await playing("a", setup, second, secondRecorder)
            #expect(setup.archive.seen.contains("stream a with email"))
        }
    }

    @Test func aRemovedAddressStaysRemovedForThisAccount() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setEmail(Self.address), engine, recorder) == nil)
            #expect(await run(.setEmail(nil), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(savedEmail(setup) == nil)
            #expect(engine.snapshot().recordings.email == nil)

            let (second, secondRecorder) = await setup.launch()
            #expect(await run(.showAccount, second, secondRecorder) == nil)
            await second.settleRecordings()
            setup.archive.answerStream(.failure(RecmanBrowserError.needsEmail))
            #expect(await run(.refresh(courseIDs: [], force: true), second, secondRecorder) == nil)
            await second.settleRecordings()
            #expect(await run(.play(lessonID: Self.identity("a"), courseID: 1), second, secondRecorder) == nil)
            await until(second, secondRecorder) { $0.playback?.phase == .stopped }
            await second.settleRecordings()
            #expect(second.snapshot().recordings.email == nil && !setup.archive.seen.contains("profile"))
        }
    }

    /// Nobody has read the file yet, and then while the profile is being asked.
    @Test func anAddressIsRemovedAlsoBeforeItIsKnown() async throws {
        try await with { setup in
            let (first, firstRecorder) = await signedIn(setup)
            #expect(await run(.setEmail(Self.address), first, firstRecorder) == nil)
            await first.settleRecordings()
            let (engine, recorder) = await setup.launch()
            #expect(await run(.setEmail(nil), engine, recorder) == nil)
            #expect(await run(.showAccount, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.email == nil && savedEmail(setup) == nil && !setup.archive.seen.contains("profile"))
        }
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let gate = PlainGate()
            setup.archive.profile = gate
            #expect(await run(.showAccount, engine, recorder) == nil)
            #expect(await run(.setEmail(nil), engine, recorder) == nil)
            gate.open()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.email == nil && savedEmail(setup) == nil)
        }
    }

    /// The removal was recorded, but the process ended, or the disk failed, before the file lost the address.
    @Test func aRemovedAddressStillInTheFileDoesNotComeBack() async throws {
        try await with { setup in
            let (first, firstRecorder) = await signedIn(setup)
            #expect(await run(.setEmail(Self.address), first, firstRecorder) == nil)
            await first.settleRecordings()
            #expect(savedEmail(setup) == Self.address.value)
            setup.install.fakes.settings.set(.int(1), for: RecordingsKey.emailDeclined)

            let (engine, recorder) = await setup.launch()
            #expect(await run(.showAccount, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.email == nil && savedEmail(setup) == nil)
            #expect(!setup.archive.seen.contains("profile"))
        }
    }

    /// The saved session of somebody else goes; what this student said about the address does not.
    @Test func anotherAccountsSessionLeavesTheAddressAlone() async throws {
        for email in [Self.address, nil] {
            try await with { setup in
                _ = await signedIn(setup)
                try setup.install.fakes.credentials.save("B")
                setup.install.api.answer("B", userID: 2, .success(Self.courses))
                let (engine, recorder) = await setup.launch()
                #expect(await run(.setEmail(email), engine, recorder) == nil)
                #expect(await run(.refresh(courseIDs: [1], force: false), engine, recorder) == nil)
                await until(engine, recorder) { $0.access == .needsSignIn }
                await engine.settleRecordings()
                #expect(setup.session.value == nil && engine.snapshot().recordings.email == email)
                #expect(setup.install.fakes.settings.value(RecordingsKey.emailDeclined) == (email == nil ? .int(2) : nil))
            }
        }
    }

    /// The app stayed open past the end, and nothing has asked Polimi since.
    @Test func theAccountPageSeesThatTheSessionHasEnded() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let now = setup.install.fakes.clock.now()
            setup.session.expiry = now.addingTimeInterval(60)
            #expect(await run(.showAccount, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.access == .ready && engine.snapshot().recordings.sessionExpiresAt == now.addingTimeInterval(60))
            setup.install.fakes.clock.advance(by: 60)
            #expect(await run(.showAccount, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.access == .needsSignIn)
        }
    }

    /// Typed before the first sign-in: it is saved with the session.
    @Test func anAddressWithoutASessionIsSavedWithTheNext() async throws {
        try await with { setup in
            let (engine, recorder) = await setup.launch()
            #expect(await run(.setEmail(Self.address), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(setup.session.value == nil && engine.snapshot().recordings.email == Self.address)
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil }
            await engine.settleRecordings()
            #expect(savedEmail(setup) == Self.address.value)
        }
    }

    /// Also with a file that cannot be deleted, and with the answer of the profile still on its way.
    @Test func signingOutForgetsTheAddress() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setEmail(Self.address), engine, recorder) == nil)
            #expect(await run(.setEmail(nil), engine, recorder) == nil)
            #expect(setup.install.fakes.settings.value(RecordingsKey.emailDeclined) == .int(1))
            #expect(await run(.setEmail(Self.address), engine, recorder) == nil)
            #expect(setup.install.fakes.settings.value(RecordingsKey.emailDeclined) == nil)
            await engine.settleRecordings()
            setup.session.isLocked = true
            #expect(engine.submit(.signOut) == .ok)
            await until(engine, recorder) { $0.access == .off }
            await engine.settleRecordings()
            // Nothing of the account stays; the file that could not be deleted is said.
            var blank = RecordingsSnapshot()
            blank.sessionDeletionFailed = true
            blank.historyID = engine.snapshot().recordings.historyID
            #expect(engine.snapshot().recordings == blank && setup.session.value != nil)
            #expect(engine.submit(.recordings(.setEmail(Self.address))) == .notSignedIn)
            #expect(engine.submit(.recordings(.showAccount)) == .notSignedIn)

            // The same student again: the new session does not take the address out of the file that should be gone.
            let old = setup.session.value
            setup.install.fakes.validator.answer("A", .success(FakeAccountValidator.info(userID: 1)))
            #expect(engine.submit(.completeLogin(callbackURL: EngineCoursesTests().loginCallback("A"), cookies: [])) == .ok)
            await until(engine, recorder) { $0.access == .ready }
            #expect(await run(.signIn, engine, recorder) == nil)
            await until(engine, recorder) { $0.access == .ready }
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.email == nil)
            #expect(setup.session.value != old && savedEmail(setup) == nil)
        }
    }

    @Test func aLateAnswerOfTheProfileIsNobodys() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let gate = PlainGate()
            setup.archive.profile = gate
            #expect(await run(.showAccount, engine, recorder) == nil)
            await setup.archive.profileAsked.wait()
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            #expect(engine.submit(.recordings(.setEmail(Self.address))) == .state)
            #expect(engine.submit(.recordings(.showAccount)) == .state)
            gate.open()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.email == nil && setup.session.value == nil)
        }
    }

    @Test func theEndOfTheSessionIsShownWhileItLasts() async throws {
        try await with { setup in
            let end = setup.install.fakes.clock.now().addingTimeInterval(5 * 86_400)
            setup.session.expiry = end
            let (engine, _) = await signedIn(setup)
            #expect(engine.snapshot().recordings.sessionExpiresAt == end)

            // The launch reads the end in the background: there is none to find yet.
            setup.session.expiry = nil
            let (second, secondRecorder) = await setup.launch()
            await second.settleRecordings()
            #expect(second.snapshot().recordings.sessionExpiresAt == nil)
            setup.session.expiry = end
            #expect(await run(.showAccount, second, secondRecorder) == nil)
            await second.settleRecordings()
            #expect(second.snapshot().recordings.sessionExpiresAt == end)
            func shown() -> String { ReadModels.settings(second.snapshot()).compact() }
            #expect(!shown().contains("\"sessionExpiresAt\":null"))
            setup.archive.answer(Self.key, .failure(.needsSignIn))
            #expect(await run(.refresh(courseIDs: [1], force: true), second, secondRecorder) == nil)
            await until(second, secondRecorder) { $0.access == .needsSignIn }
            #expect(shown().contains("\"sessionExpiresAt\":null"))
            await second.settleRecordings()
        }
    }

    // MARK: What 4.0.x left (#488)

    /// A session file as 4.0.x saves it.
    private static func savedSession(owner: Int, _ setup: Setup) throws -> Data {
        try RecmanSessionCodec.encode([cookie("SSO")], ownerUserID: owner, now: setup.install.fakes.clock.now())
    }

    private func refreshedList(_ setup: Setup) async -> (BeepbarEngine, EventRecorder) {
        setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("b", day: 2), Self.lecture("c", day: 3)]))
        let (engine, recorder) = await setup.launch()
        #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
        await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil && $0.listings[Self.key]?.isCached == false }
        await engine.settleRecordings()
        return (engine, recorder)
    }

    /// Once: what the old keys say afterwards, as after a crash before they were removed, changes nothing.
    @Test func theLecturesSeenBeforeTheHistoryHadAccountsAreNotNewAgain() async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            setup.session.value = try Self.savedSession(owner: 1, setup)
            settings.set(.strings(["a", "b"]), for: RecordingsKey.acknowledged)
            settings.set(.strings(["\(Self.key.courseCode)-\(Self.key.academicYear)", "damaged"]), for: RecordingsKey.baselined)
            let (first, _) = await refreshedList(setup)
            #expect(first.snapshot().recordings.listings[Self.key]?.seenIDs == ["a", "b"])
            #expect(first.snapshot().recordings.summaries[Self.key]?.newCount == 1)
            #expect(settings.value(RecordingsKey.acknowledged) == nil && settings.value(RecordingsKey.baselined) == nil)

            settings.set(.strings(["c"]), for: RecordingsKey.acknowledged)
            let (second, _) = await refreshedList(setup)
            #expect(second.snapshot().recordings.listings[Self.key]?.seenIDs == ["a", "b"])
            #expect(settings.value(RecordingsKey.acknowledged) == nil)
        }
    }

    /// The old keys go only once the history holds them.
    @Test func anImportThatCannotBeWrittenIsTriedAgain() async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            setup.session.value = try Self.savedSession(owner: 1, setup)
            settings.set(.strings(["a", "b"]), for: RecordingsKey.acknowledged)
            settings.set(.strings(["\(Self.key.courseCode)-\(Self.key.academicYear)"]), for: RecordingsKey.baselined)
            setup.disk.isLocked = true
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("b", day: 2), Self.lecture("c", day: 3)]))
            let (engine, recorder) = await setup.launch()
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.problem == .historyUnavailable }
            await engine.settleRecordings()
            #expect(settings.value(RecordingsKey.acknowledged) == .strings(["a", "b"]) && settings.value(RecordingsKey.baselined) != nil)
            setup.disk.isLocked = false
            let (second, _) = await refreshedList(setup)
            #expect(second.snapshot().recordings.listings[Self.key]?.seenIDs == ["a", "b"])
            #expect(settings.value(RecordingsKey.acknowledged) == nil)
        }
    }

    /// The lists of the last launch are on screen before the session has said whose the old history is.
    @Test func nothingIsCalledNewWhileTheOldHistoryIsClaimed() async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            _ = await signedIn(setup)
            // A history that knows nothing yet, as after 4.0.x builds without one.
            settings.set(.string(UUID().uuidString), for: RecordingsKey.historyNamespace)
            settings.set(nil, for: RecordingsKey.summaries)
            settings.set(.strings(["a", "b"]), for: RecordingsKey.acknowledged)
            settings.set(.strings(["\(Self.key.courseCode)-\(Self.key.academicYear)"]), for: RecordingsKey.baselined)
            let gate = DispatchSemaphore(value: 0)
            setup.session.holdNextRead(gate)
            let (engine, recorder) = await setup.launch()
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.isCached == true }
            let waiting = engine.snapshot().recordings
            #expect(waiting.listings[Self.key]?.seenIDs == nil && waiting.summaries[Self.key]?.newCount == nil)
            gate.signal()
            await until(engine, recorder) { $0.listings[Self.key]?.isCached == false }
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.listings[Self.key]?.seenIDs == ["a", "b"])
        }
    }

    /// `nil`: no session file, so nobody can say whose the old history is.
    @Test(arguments: [2, nil] as [Int?]) func aHistoryThatIsNotProvablyThisAccountsIsDropped(sessionOwner: Int?) async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            setup.session.value = try sessionOwner.map { try Self.savedSession(owner: $0, setup) }
            settings.set(.strings(["a"]), for: RecordingsKey.acknowledged)
            settings.set(.strings(["\(Self.key.courseCode)-\(Self.key.academicYear)"]), for: RecordingsKey.baselined)
            let (engine, recorder) = await setup.launch()
            await engine.settleRecordings()
            #expect(settings.value(RecordingsKey.acknowledged) == nil && settings.value(RecordingsKey.baselined) == nil)
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("b")]))
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil }
            // A first list: all of it is seen.
            #expect(engine.snapshot().recordings.listings[Self.key]?.seenIDs == ["a", "b"])
        }
    }

    @Test func aDamagedOldHistoryLosesOnlyItself() async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            setup.session.value = try Self.savedSession(owner: 1, setup)
            settings.set(.int(3), for: RecordingsKey.acknowledged)
            settings.set(.strings(["\(Self.key.courseCode)-\(Self.key.academicYear)"]), for: RecordingsKey.baselined)
            settings.set(.string("damaged"), for: RecordingsKey.historyNamespace)
            let (engine, _) = await refreshedList(setup)
            #expect(engine.snapshot().recordings.listings[Self.key]?.seenIDs == [])
            let name = settings.value(RecordingsKey.historyNamespace)
            #expect(name != .string("damaged") && name != nil)
        }
    }

    @Test(arguments: [false, true]) func aSessionDeletionThe4xAppStillOwedIsDone(isLocked: Bool) async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            setup.session.value = try Self.savedSession(owner: 1, setup)
            setup.session.isLocked = isLocked
            settings.set(.bool(true), for: RecordingsKey.sessionDeletionPending)
            settings.set(.strings(["a"]), for: RecordingsKey.acknowledged)
            let (engine, recorder) = await setup.launch()
            await engine.settleRecordings()
            #expect((setup.session.value == nil) != isLocked)
            // Until the file is gone the flag stays, for 4.0.x too.
            #expect((settings.value(RecordingsKey.sessionDeletionPending) != nil) == isLocked)
            #expect((settings.value(RecordingsKey.sessionDiscarded) != nil) == isLocked)
            #expect(settings.value(RecordingsKey.acknowledged) == nil)
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await until(engine, recorder) { $0.access == .needsSignIn }
            #expect(!setup.archive.seen.contains { $0.hasPrefix("open") })
            // A new sign-in replaces the file: nothing is owed any more.
            setup.session.isLocked = false
            #expect(engine.submit(.recordings(.signIn)) == .ok)
            await until(engine, recorder) { $0.access == .ready }
            await engine.settleRecordings()
            #expect(setup.session.value != nil && settings.value(RecordingsKey.sessionDeletionPending) == nil)
        }
    }

    @Test func storedNamesNeverChange() {
        #expect(RecordingsKey.emailDeclined == "io.github.tvaccari.beepbar.recordings-email-declined.v1")
        #expect(RecordingsKey.acknowledged == "io.github.tvaccari.beepbar.recordings-acknowledged.v1")
        #expect(RecordingsKey.baselined == "io.github.tvaccari.beepbar.recordings-baselined.v1")
        #expect(RecordingsKey.sessionDeletionPending == "io.github.tvaccari.beepbar.recordings-session-deletion-pending.v1")
        #expect(RecordingsKey.historyDeletionPending == "io.github.tvaccari.beepbar.study-deletion-pending.v1")
        #expect(RecordingsKey.study(7) == "io.github.tvaccari.beepbar.recordings-study.v1.7")
        #expect(RecordingsKey.added(7) == "io.github.tvaccari.beepbar.recordings-manual.v1.7")
        #expect(RecordingsKey.summaries == "io.github.tvaccari.beepbar.recordings-watch-summary.v1")
        #expect(RecordingsKey.enabled == "io.github.tvaccari.beepbar.recordings-enabled.v1")
    }
}

// MARK: - Sign-out keeps what was studied (#916)

extension EngineRecordingsTests {
    private static let lessonLink = URL(string: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=def456")!

    private func signOut(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        #expect(engine.submit(.signOut) == .ok)
        await until(engine, recorder) { $0.access == .off && !$0.canForgetStudyData }
        await engine.settleRecordings()
    }

    /// Signs in as `userID` (also straight over another account) and reads the course's list.
    private func signIn(_ token: String, userID: Int, _ setup: Setup, _ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        setup.install.api.answer(token, userID: userID, .success(Self.courses))
        setup.install.fakes.validator.answer(token, .success(FakeAccountValidator.info(userID: userID)))
        #expect(engine.submit(.completeLogin(callbackURL: EngineCoursesTests().loginCallback(token), cookies: [])) == .ok)
        await untilSnapshot(engine, recorder) { $0.account.userID == userID && $0.account.state == .connected && !$0.account.isAuthenticating }
        await EngineCoursesTests().refreshAgain(engine, recorder)
        await engine.settleRecordings()
        #expect(engine.submit(.recordings(.signIn)) == .ok)
        await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil && $0.listings[Self.key]?.isCached == false }
        await engine.settleRecordings()
    }

    /// Watchlist «a», an added lesson marked done, «b» done, «c» new and seen, «a» left at 900 s.
    private func studiedForLater(_ setup: Setup) async throws -> (BeepbarEngine, EventRecorder) {
        let (engine, recorder) = await signedIn(setup)
        #expect(await run(.setWatchlisted(lessonID: Self.identity("a"), courseID: 1, true), engine, recorder) == nil)
        #expect(await run(.addLesson(link: Self.lessonLink.absoluteString, title: "Recupero", courseID: 1), engine, recorder) == nil)
        let added = try #require(engine.snapshot().recordings.added.lessons.first)
        #expect(await run(.setDone(lessonID: RecordingsStudyState.identity(added.recording), true, leavesWatchlist: false), engine, recorder) == nil)
        #expect(await run(.setDone(lessonID: Self.identity("b"), true, leavesWatchlist: false), engine, recorder) == nil)
        try await leaving(at: 900, setup, engine, recorder)
        return (engine, recorder)
    }

    private func expectStudy(_ setup: Setup, _ state: RecordingsSnapshot) throws {
        #expect(state.study.bookmarks.map(\.id) == [Self.identity("a")])
        #expect(state.added.lessons.map(\.title) == ["Recupero"] && state.added.lessons.first?.progress?.isCompleted == true)
        #expect(state.progress[Self.identity("b")]?.isCompleted == true)
        #expect(state.progress[Self.identity("a")]?.furthest ?? 0 > 0)
        #expect(state.summaries[Self.key]?.done == 1)
        #expect(try place(setup) == 900)
    }

    private func expectNothingStudied(_ state: RecordingsSnapshot) {
        #expect(state.study.bookmarks.isEmpty && state.added.lessons.isEmpty)
        #expect(state.progress.values.allSatisfy { $0 == .untouched })
        #expect(state.summaries[Self.key]?.done ?? 0 == 0)
    }

    /// Also in a later launch: what is kept is on disk, not in memory.
    @Test(arguments: [false, true]) func theSameAccountFindsItsStudyAgain(relaunch: Bool) async throws {
        try await with { setup in
            var (engine, recorder) = try await studiedForLater(setup)
            await signOut(engine, recorder)
            let out = engine.snapshot().recordings
            #expect(out.study.bookmarks.isEmpty && out.added.lessons.isEmpty && out.progress.isEmpty && out.summaries.isEmpty && out.listings.isEmpty)
            // The session and the lists do not outlive the sign-in.
            #expect(setup.session.value == nil && setup.listings.value == nil)
            if relaunch { (engine, recorder) = await setup.launch(refreshes: false) }
            await signIn("A", userID: 1, setup, engine, recorder)
            try expectStudy(setup, engine.snapshot().recordings)
        }
    }

    /// With a sign-out in between or straight over the other one.
    @Test(arguments: [false, true]) func anotherAccountSeesNoneOfItAndTheFirstFindsItAgain(signsOut: Bool) async throws {
        try await with { setup in
            let (engine, recorder) = try await studiedForLater(setup)
            if signsOut { await signOut(engine, recorder) }
            await signIn("B", userID: 22, setup, engine, recorder)
            expectNothingStudied(engine.snapshot().recordings)
            // B's own place and tick neither show A's nor take them away.
            try await leaving(at: 300, setup, engine, recorder)
            #expect(try place(setup) == 300)
            #expect(await run(.setDone(lessonID: Self.identity("c"), true, leavesWatchlist: false), engine, recorder) == nil)
            await engine.settleRecordings()

            if signsOut { await signOut(engine, recorder) }
            await signIn("A", userID: 1, setup, engine, recorder)
            let back = engine.snapshot().recordings
            #expect(back.study.bookmarks.map(\.id) == [Self.identity("a")] && back.added.lessons.count == 1)
            #expect(back.progress[Self.identity("b")]?.isCompleted == true && back.progress[Self.identity("c")]?.isCompleted != true)
            #expect(back.summaries[Self.key]?.done == 1)
            // The next Play starts where A was, not where B was.
            _ = try await playing("a", setup, engine, recorder)
            #expect(engine.snapshot().recordings.playback?.startAt == 900)
        }
    }

    @Test func erasingOneAccountsStudyKeepsTheOthers() async throws {
        try await with { setup in
            let (engine, recorder) = try await studiedForLater(setup)
            await signIn("B", userID: 22, setup, engine, recorder)
            #expect(await run(.setDone(lessonID: Self.identity("c"), true, leavesWatchlist: false), engine, recorder) == nil)
            try await leaving(at: 300, setup, engine, recorder)
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            await engine.settleRecordings()
            expectNothingStudied(engine.snapshot().recordings)
            #expect(try place(setup) == nil)
            #expect(setup.install.fakes.settings.value(RecordingsKey.accountErasurePending) == nil)

            await signIn("A", userID: 1, setup, engine, recorder)
            let back = engine.snapshot().recordings
            #expect(back.progress[Self.identity("b")]?.isCompleted == true && back.progress[Self.identity("c")]?.isCompleted != true)
            _ = try await playing("a", setup, engine, recorder)
            #expect(engine.snapshot().recordings.playback?.startAt == 900)
        }
    }

    /// #918: the erase intent reached disk but its removal did not. Even the first listing
    /// can write a baseline that the stale marker would erase on restart.
    @Test func anUnconfirmedMarkerRemovalBlocksOnlyItsOwner() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            settings.blockErasureWrites(true, after: 1)
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.studyDeletionFailed)
            #expect(settings.value(RecordingsKey.accountErasurePending) == nil)
            #expect(await run(.refresh(courseIDs: [1], force: true), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.listings[Self.key]?.problem == .historyUnavailable)

            await signIn("B", userID: 22, setup, engine, recorder)
            let id = Self.identity("c")
            #expect(await run(.setDone(lessonID: id, true, leavesWatchlist: false), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.progress[id]?.isCompleted == true)

            // Reopen with the last acknowledged marker. A's cleanup must leave B's new tick alone.
            settings.blockErasureWrites(false)
            settings.restoreLastErasureWrite()
            #expect(settings.value(RecordingsKey.accountErasurePending) == .strings(["1"]))
            let (second, events) = await setup.launch(refreshes: false)
            await signIn("B", userID: 22, setup, second, events)
            #expect(settings.value(RecordingsKey.accountErasurePending) == nil)
            #expect(second.snapshot().recordings.progress[id]?.isCompleted == true)
        }
    }

    /// A file that cannot be written: the erasure is owed, nothing of that account is read meanwhile, and the next
    /// launch does it.
    @Test func anErasureThatFailsIsDoneAtTheNextLaunchBeforeAnythingIsRead() async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            let (engine, recorder) = try await studiedForLater(setup)
            setup.disk.isLocked = true
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.studyDeletionFailed)
            #expect(settings.value(RecordingsKey.accountErasurePending) == .strings(["1"]))
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.problem == .historyUnavailable }
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.progress.values.allSatisfy { $0 == .untouched })

            setup.disk.isLocked = false
            let (second, secondRecorder) = await setup.launch()
            await second.settleRecordings()
            #expect(settings.value(RecordingsKey.accountErasurePending) == nil)
            #expect(second.submit(.recordings(.signIn)) == .ok)
            await until(second, secondRecorder) { $0.listings[Self.key]?.isCached == false }
            await second.settleRecordings()
            expectNothingStudied(second.snapshot().recordings)
        }
    }

    /// The player is open, its last report not followed by a pause or a close.
    @Test func signingOutWithThePlayerOpenKeepsThePlaceWithoutCompleting() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let shown = try await playing("a", setup, engine, recorder)
            #expect(engine.submit(.recordings(.report(.playing, streamID: shown.streamID, position: 5_300, duration: 5_400))) == .ok)
            await signOut(engine, recorder)
            #expect(engine.snapshot().recordings.playback == nil)
            await signIn("A", userID: 1, setup, engine, recorder)
            let progress = engine.snapshot().recordings.progress[Self.identity("a")]
            #expect(progress?.furthest ?? 0 > 0.9 && progress?.isCompleted != true)
        }
    }

    /// The history is kept, so the first sync after weeks away says what was published meanwhile as one notification,
    /// as for an app that was closed that long, and says it once.
    @Test func comingBackAfterWeeksGivesOneNotificationWithTheCount() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            await signOut(engine, recorder)
            setup.archive.answer(Self.key, .success(["a", "b", "c", "d", "e"].map { Self.lecture($0) }))
            setup.install.fakes.validator.answer("A", .success(FakeAccountValidator.info(userID: 1)))
            #expect(engine.submit(.completeLogin(callbackURL: EngineCoursesTests().loginCallback("A"), cookies: [])) == .ok)
            await untilSnapshot(engine, recorder) { $0.account.userID == 1 && $0.account.state == .connected && !$0.account.isAuthenticating }
            await EngineCoursesTests().refreshAgain(engine, recorder)
            await engine.settleRecordings()
            #expect(await run(.offerSession(cookies: [Self.cookie("SSO")], owner: 1), engine, recorder) == nil)
            for _ in 0..<2 {
                let events = await engine.refreshRecordings(after: .completed(conflicts: 0, failures: 0), trigger: .manual)
                await engine.publish(events, rejection: nil)
                await engine.settleRecordings()
                let items = engine.snapshot().notifications.items.filter { $0.kind == .newRecordings }
                #expect(items.map(\.title.english) == ["2 new recordings"])
            }
        }
    }

    /// A list on its way when the account signs out, and after a sync: it brings nothing back.
    @Test func signingOutWhileAListIsReadShowsNothingLateAndKeepsTheStudy() async throws {
        try await with { setup in
            let (engine, recorder) = try await studiedForLater(setup)
            let gate = PlainGate()
            setup.archive.holdLists(gate)
            #expect(engine.submit(.recordings(.refresh(courseIDs: [1], force: true))) == .ok)
            await until(engine, recorder) { $0.listings[Self.key]?.isLoading == true }
            #expect(engine.submit(.signOut) == .ok)
            await until(engine, recorder) { $0.access == .off }
            setup.archive.holdLists(nil)
            gate.open()
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.listings.isEmpty && engine.snapshot().recordings.progress.isEmpty)
            await signIn("A", userID: 1, setup, engine, recorder)
            try expectStudy(setup, engine.snapshot().recordings)
        }
    }

    /// The tick is still to be written when the account goes: it is written to that account, and the next one to sign
    /// in does not see it (the history is no longer rotated at sign-out).
    @Test func aTickStillBeingWrittenAtSignOutReachesItsOwnAccountOnly() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            await engine.tickThenSignOut(Self.identity("b"))
            await until(engine, recorder) { $0.access == .off }
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.progress.isEmpty)
            await signIn("B", userID: 22, setup, engine, recorder)
            expectNothingStudied(engine.snapshot().recordings)
            await signIn("A", userID: 1, setup, engine, recorder)
            #expect(engine.snapshot().recordings.progress[Self.identity("b")]?.isCompleted == true)
        }
    }

    /// What 4.0.x and 4.1.0 left: a history under a namespace, one value each for places and counts. Written here as
    /// they wrote it, so a change of format or of name fails.
    @Test(arguments: [false, true]) func whatAnEarlierVersionStoredSurvivesASignOut(hasNamespace: Bool) async throws {
        try await with { setup in
            let settings = setup.install.fakes.settings
            let namespace = hasNamespace ? UUID() : nil
            if let namespace { settings.set(.string(namespace.uuidString), for: "io.github.tvaccari.beepbar.recordings-history-namespace.v2") }
            let folder = setup.install.storeFolder
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let store = RecordingsSeenStore(directory: { folder }, namespace: namespace)
            _ = try store.seen(owner: 1, key: Self.key, ids: ["a", "b"], establishBaseline: true, legacy: .init(ids: [], baselines: []))
            _ = try store.applyProgress(owner: 1, key: Self.key, id: "b", event: .manual(done: true))
            var places = RecordingResumePoints(owner: 1)
            places.apply(.remember(900), for: Self.identity("a"))
            settings.set(.data(try PropertyListEncoder().encode(places)), for: "io.github.tvaccari.beepbar.recordings-resume.v1")

            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("b", day: 2), Self.lecture("c", day: 3)]))
            let (engine, recorder) = await setup.launch()
            await signOut(engine, recorder)
            await signIn("A", userID: 1, setup, engine, recorder)
            let state = engine.snapshot().recordings
            #expect(state.progress[Self.identity("b")]?.isCompleted == true)
            #expect(state.listings[Self.key]?.seenIDs == ["a", "b"])
            #expect(try place(setup) == 900)
        }
    }
}

private extension BeepbarEngine {
    /// In one turn of the actor: the write cannot have started when the account goes.
    func tickThenSignOut(_ identity: String) {
        _ = perform(.setDone(lessonID: identity, true, leavesWatchlist: false))
        resetAccount()
        publish([.account, .recordings], rejection: nil)
    }
    /// The tick is still being written when its history goes.
    func tickThenForget(_ identity: String) {
        _ = perform(.setDone(lessonID: identity, true, leavesWatchlist: false))
        #expect(perform(.forgetStudyData).rejection == nil)
        publish([.recordings], rejection: nil)
    }
    /// In one turn of the actor: the tick cannot have been saved in between.
    func tickThenKeep(_ identity: String) {
        _ = perform(.setDone(lessonID: identity, true, leavesWatchlist: true))
        _ = perform(.setWatchlisted(lessonID: identity, courseID: 1, true))
    }
}
