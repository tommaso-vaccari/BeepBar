import XCTest
import AppKit
import Combine
import AVFoundation
import Foundation
import os
import Testing
import SwiftUI
@testable import BeepbarCore
@testable import BeepbarApp

/// A Recman browser that answers from a script. An operation can be held at a gate, so a test can
/// act while it is in flight (turn the feature off, close the window) and then let the answer
/// arrive late, as a slow Polimi page would.
@MainActor final class FakeRecmanBrowser: RecmanBrowsing {
    /// Holds an operation until `release()`. Closing the browser doesn't release it: the late
    /// answer is exactly what the stale-answer tests want to deliver.
    @MainActor final class Gate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var released = false
        private(set) var isWaiting = false

        func wait() async {
            if released { return }
            isWaiting = true
            await withCheckedContinuation { waiters.append($0) }
        }

        func release() {
            released = true
            isWaiting = false
            waiters.forEach { $0.resume() }
            waiters = []
            cancellable.values.forEach { $0.resume() }
            cancellable = [:]
        }

        private var cancellable: [UUID: CheckedContinuation<Void, Error>] = [:]
        /// How many `waitOrCancel` calls ended because their task was cancelled.
        private(set) var cancelledWaits = 0

        /// Like `wait`, but ends with `CancellationError` as soon as the awaiting task is
        /// cancelled, as the real browser's operations do (`RecmanWebSession.stream`, its Webex
        /// sign-in included).
        func waitOrCancel() async throws {
            if released { return }
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        cancelledWaits += 1
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    isWaiting = true
                    cancellable[id] = continuation
                }
            } onCancel: {
                Task { @MainActor in self.cancelWait(id) }
            }
        }

        private func cancelWait(_ id: UUID) {
            guard let continuation = cancellable.removeValue(forKey: id) else { return }
            cancelledWaits += 1
            if cancellable.isEmpty && waiters.isEmpty { isWaiting = false }
            continuation.resume(throwing: CancellationError())
        }
    }

    private(set) var isOpen = false
    private(set) var calls: [String] = [] {
        didSet {
            if let waiter = callWaiter, calls.contains(waiter.call) {
                callWaiter = nil
                waiter.expectation.fulfill()
            }
        }
    }
    private var callWaiter: (call: String, expectation: XCTestExpectation)?

    func waitForCall(_ call: String) async throws {
        if calls.contains(call) { return }
        let expectation = XCTestExpectation(description: call)
        callWaiter = (call, expectation)
        defer { callWaiter = nil }
        let result = await XCTWaiter.fulfillment(of: [expectation], timeout: 10)
        try #require(result == .completed, "Browser never received \(call)")
    }
    /// The cookie names each `open(cookies:)` received.
    private(set) var openedWith: [[String]] = []
    private var jar: [HTTPCookie] = []
    /// What the jar holds after a successful sign-in.
    var signedInCookies = [FakeRecmanBrowser.cookie("SSO_LOGIN", value: "fresh")]
    var signInError: Error?
    /// Cookie names that make a listing answer `needsSignIn`, as Polimi refusing that session (#234).
    var rejectedCookieNames: Set<String> = []
    var signInGate: Gate?
    var listResults: [String: Result<[RecmanRecording], Error>] = [:]
    var listGates: [String: Gate] = [:]
    /// When set, a successful listing leaves these cookies in the jar, as Polimi renewing one.
    var cookiesAfterListing: [HTTPCookie]?
    var playbackResults: [String: Result<URL, Error>] = [:]
    var playbackGates: [String: Gate] = [:]
    var playbackHonorsCancellation = false
    /// What `stream(for:email:)` answers for a recording, one entry per call, in order; once they
    /// are used up (or when none are set) the stream is unavailable and Play falls back to the
    /// browser.
    var streamResults: [String: [Result<RecordingStream, Error>]] = [:]
    var recoveredPlayer: URL?
    var directRecovery: RecordingStream?
    var streamGates: [String: Gate] = [:]
    /// Whether a held stream ends with `CancellationError` when its task is cancelled, as the real
    /// browser does; off by default, so older tests keep a held stream held.
    var streamHonorsCancellation = false
    /// The email each `stream(for:email:)` call received (nil: none).
    private(set) var streamEmails: [String?] = []

    /// What `quietStream(for:)` (the lookup made when a lesson is added by link, #289) answers
    /// for a lesson, and what holds it; unset, it is unavailable, as a Webex session that is gone.
    var quietResults: [String: Result<RecordingStream, Error>] = [:]
    var quietGates: [String: Gate] = [:]
    var quietCalls: [String] { calls.filter { $0.hasPrefix("quiet ") } }

    func quietStream(for recording: RecmanRecording) async throws -> RecordingStream {
        calls.append("quiet \(recording.id)")
        try await quietGates[recording.id]?.waitOrCancel()
        guard let result = quietResults[recording.id] else { throw RecmanBrowserError.playbackUnavailable }
        return try result.get()
    }

    /// What `prepareStream(for:player:)` (a lecture prepared ahead of its Play) answers for a
    /// recording, and what holds it; unset, it is unavailable. Every call is in `calls` as `prepare <id>`.
    var prepareResults: [String: Result<RecordingStream, Error>] = [:]
    var prepareGates: [String: Gate] = [:]
    var prepareCalls: [String] { calls.filter { $0.hasPrefix("prepare ") }.map { String($0.dropFirst(8)) } }
    /// The remembered player link each prepare received (nil: none).
    private(set) var preparePlayers: [URL?] = []

    func prepareStream(for recording: RecmanRecording, player: URL?) async throws -> RecordingStream {
        calls.append("prepare \(recording.id)")
        preparePlayers.append(player)
        try await prepareGates[recording.id]?.waitOrCancel()
        guard let result = prepareResults[recording.id] else { throw RecmanBrowserError.playbackUnavailable }
        return try result.get()
    }

    static func cookie(_ name: String, value: String = "v", domain: String = "aunicalogin.polimi.it") -> HTTPCookie {
        HTTPCookie(properties: [.name: name, .value: value, .domain: domain, .path: "/", .secure: "TRUE"])!
    }

    var listCalls: [String] { calls.filter { $0.hasPrefix("list ") }.map { String($0.dropFirst(5)) } }
    var playCalls: [String] { calls.filter { $0.hasPrefix("play ") } }
    var streamCalls: [String] { calls.filter { $0.hasPrefix("stream ") } }

    func open(cookies: [HTTPCookie]) async {
        calls.append("open")
        isOpen = true
        jar = cookies
        openedWith.append(cookies.map(\.name).sorted())
    }

    func cookies() async -> [HTTPCookie] { jar }

    /// What `warmArchive()` does: nothing (the archive was entered), or throws this error.
    var warmError: Error?
    var warmGate: Gate?
    var warmCalls: Int { calls.filter { $0 == "warm" }.count }

    func warmArchive() async throws {
        calls.append("warm")
        try await warmGate?.waitOrCancel()
        if let warmError { throw warmError }
    }

    func signIn() async throws {
        calls.append("signIn")
        await signInGate?.wait()
        if let signInError { throw signInError }
        jar = signedInCookies
    }

    func recordings(for key: RecmanCourseKey) async throws -> [RecmanRecording] {
        calls.append("list \(key.courseCode)")
        await listGates[key.courseCode]?.wait()
        if jar.contains(where: { rejectedCookieNames.contains($0.name) }) { throw RecmanBrowserError.needsSignIn }
        guard let result = listResults[key.courseCode] else { throw RecmanBrowserError.unrecognized }
        let recordings = try result.get()
        if let cookiesAfterListing { jar = cookiesAfterListing }
        return recordings
    }

    func playbackURL(for recording: RecmanRecording) async throws -> URL {
        calls.append("play \(recording.id)")
        if playbackHonorsCancellation { try await playbackGates[recording.id]?.waitOrCancel() }
        else { await playbackGates[recording.id]?.wait() }
        guard let result = playbackResults[recording.id] else { throw RecmanBrowserError.playbackUnavailable }
        return try result.get()
    }

    func stream(for recording: RecmanRecording, email: PolimiEmail?) async throws -> RecordingStream {
        calls.append("stream \(recording.id)")
        streamEmails.append(email?.value)
        if streamHonorsCancellation { try await streamGates[recording.id]?.waitOrCancel() } else { await streamGates[recording.id]?.wait() }
        guard var results = streamResults[recording.id], !results.isEmpty else { throw RecmanBrowserError.playbackUnavailable }
        let result = results.removeFirst()
        streamResults[recording.id] = results
        return try result.get()
    }

    func recoverStream(for recording: RecmanRecording, player: URL, email: PolimiEmail?) async throws -> RecordingStream {
        recoveredPlayer = player
        if let directRecovery { return directRecovery }
        return try await stream(for: recording, email: email)
    }

    func close() {
        calls.append("close")
        isOpen = false
        jar = []
    }
}

/// The native player as the controller sees it, without AVFoundation. Behaves like the real one
/// where the controller depends on it: a newer `play` first reports the lecture it replaces
/// (`.replaced`), `close()` reports the lecture on screen before it goes (`.closed`), a pause
/// reports `.paused`, a mid-lecture failure `.failed`, and `tick(at:)` reaches `onProgress` only.
@MainActor final class FakeRecordingPlayer: RecordingPlaying {
    struct Play: Equatable {
        let url: URL
        let title: String
        let startAt: TimeInterval?
        let recordingID: String
        let cookies: Int
    }

    private(set) var isOpen = false
    var onPositionCheckpoint: ((RecordingCheckpoint) -> Void)?
    var onProgress: ((String, TimeInterval, TimeInterval?) -> Void)?
    var onFailure: ((String, RecordingPlaybackFailure) -> Void)?
    private(set) var plays: [Play] = []
    /// The Now Playing metadata of each play, in order (nil: the caller gave none).
    private(set) var metadatas: [RecordingPlaybackMetadata?] = []
    /// The `index`th play, or a recorded failure instead of a crash when the controller started
    /// fewer: an out-of-range index would end the whole test process and hide every other result.
    func play(_ index: Int, sourceLocation: SourceLocation = #_sourceLocation) throws -> Play {
        try #require(plays.indices.contains(index) ? plays[index] : nil, sourceLocation: sourceLocation)
    }
    private(set) var closes = 0
    private(set) var adoptedPolicies: [NSApplication.ActivationPolicy] = []
    /// The lecture on screen and where it is: what the real player would report.
    private var current: (id: String, position: TimeInterval, duration: TimeInterval?)?
    /// The duration the fake lecture reports.
    var duration: TimeInterval? = 6_000

    func play(_ url: URL, title: String, cookies: [HTTPCookie], startAt: TimeInterval?, recordingID: String, metadata: RecordingPlaybackMetadata?) {
        metadatas.append(metadata)
        report(.replaced)
        plays.append(Play(url: url, title: title, startAt: startAt, recordingID: recordingID, cookies: cookies.count))
        if current?.id != recordingID { audioState = nil }
        isOpen = true
        isPlaying = true
        current = (recordingID, startAt ?? 0, duration)
        afterPlay?()
    }

    /// What the controller asked to prepare ahead, in order, and how many times it dropped it.
    private(set) var prepared: [Play] = []
    private(set) var discards = 0
    func prepare(_ url: URL, startAt: TimeInterval?, recordingID: String) {
        prepared.append(Play(url: url, title: "", startAt: startAt, recordingID: recordingID, cookies: 0))
    }
    func discardPrepared() { discards += 1 }

    /// Runs at the end of each `play`, inside the controller's call: lets a test act in the exact
    /// main-actor turn the player started.
    var afterPlay: (() -> Void)?

    func pause() { isPlaying = false }

    var onAudioAction: ((String, PlayerAudioAction) -> Void)?
    /// What the audio selector shows now, as the real player keeps it: reset by a different lecture,
    /// ignored for any lecture but the one on screen.
    private(set) var audioState: AudioEnhancementState?
    func showAudioEnhancement(_ state: AudioEnhancementState?, recordingID: String) {
        guard isOpen, current?.id == recordingID else { return }
        audioState = state
    }
    var playbackPosition: TimeInterval? { current?.position }
    private(set) var isPlaying = false
    /// The student picks `action` in the audio selector of the lecture on screen.
    func chooseAudio(_ action: PlayerAudioAction) {
        guard let id = current?.id else { return }
        onAudioAction?(id, action)
    }

    func close() {
        closes += 1
        // The real player reports a position only for a lecture that got ready.
        if isReady { report(.closed) }
        if isOpen, let id = current?.id { onClose?(id) }
        isOpen = false
        current = nil
    }
    var onClose: ((String) -> Void)?
    /// False models a lecture still loading: no checkpoint on close, as the real player sends
    /// none before its item is ready; `onClose` still comes.
    var isReady = true

    func adoptPolicyToRestore(_ policy: NSApplication.ActivationPolicy) { adoptedPolicies.append(policy) }

    /// How many times the controller brought the open window forward (`bringToFront`).
    private(set) var broughtToFront = 0
    func bringToFront() { if isOpen { broughtToFront += 1 } }
    /// What the controller told the open window about a lecture that can't continue
    /// (`showProblem`), in order.
    private(set) var problems: [String] = []
    func showProblem(_ message: String) { if isOpen { problems.append(message); shownProblem = message } }
    /// What the window's subtitle says now: the last problem shown, nil once cleared.
    private(set) var shownProblem: String?
    func clearProblem(_ message: String) { if isOpen, shownProblem == message { shownProblem = nil } }

    /// Reports the lecture on screen, if any, with `reason`: what the real player's checkpoint
    /// carries.
    private func report(_ reason: RecordingCheckpoint.Reason) {
        guard isOpen, let current else { return }
        onPositionCheckpoint?(RecordingCheckpoint(id: current.id, position: current.position, duration: current.duration, reason: reason))
    }

    /// The student moves the cursor while paused: the real player reports once the seek lands.
    func seekWhilePaused(to position: TimeInterval) {
        current?.position = position
        report(.paused)
    }

    /// The lecture plays on to `position` without any report, as it does between pauses.
    func move(to position: TimeInterval) { current?.position = position }

    /// The lecture plays on to `position` and the periodic observer ticks there: `onProgress`
    /// only, never a checkpoint, as the real player does while playing.
    func tick(at position: TimeInterval) {
        guard let current else { return }
        self.current?.position = position
        onProgress?(current.id, position, current.duration)
    }

    /// The student pauses at `position`: the report the real player makes.
    func pause(at position: TimeInterval) {
        guard current != nil else { return }
        current?.position = position
        isPlaying = false
        report(.paused)
    }

    /// The stream dies mid-lecture at `position`, as the real player reports it: the position
    /// first, then the failure, the window staying open.
    /// The default error is one a fresh stream fixes (`RecordingStreamPolicy.classify`).
    func failDuringPlayback(at position: TimeInterval, error: Error? = URLError(.timedOut)) {
        guard let id = current?.id else { return }
        current?.position = position
        report(.failed)
        onFailure?(id, .duringPlayback(error, position: position))
    }

    /// The student closes the window before the stream is ready: the real player reports nothing
    /// then (no settled position), and no failure either.
    func closeBeforeReady() {
        isOpen = false
        current = nil
    }

    /// The stream never starts: the window closes itself and the failure is reported.
    func failBeforeReady() {
        guard let id = current?.id else { return }
        isOpen = false
        current = nil
        onFailure?(id, .beforeReady(nil))
    }

    var currentPosition: TimeInterval? { current?.position }
}

/// A stand-in live filter (`LiveAudioSession`): records the stream and ffmpeg it was given and
/// whether it was stopped, and lets a test report a failure as the real pipeline does before it
/// answers the player with an error.
@MainActor final class FakeLiveAudio: LiveAudioStreaming {
    static let address = URL(string: "http://127.0.0.1:1/token/index.m3u8")!
    let stream: URL
    let ffmpeg: URL
    /// The filter the session was asked for.
    let kind: AudioEnhancementKind
    let onFailure: @MainActor (LiveAudioFailure?) -> Void
    private(set) var stops = 0
    var playlistURL: URL { Self.address }
    init(stream: URL, ffmpeg: URL, kind: AudioEnhancementKind = .isolated, onFailure: @escaping @MainActor (LiveAudioFailure?) -> Void) {
        self.stream = stream
        self.ffmpeg = ffmpeg
        self.kind = kind
        self.onFailure = onFailure
    }
    func stop() {
        stops += 1
        releasePrepare()
    }
    var isStopped: Bool { stops > 0 }

    // `prepare`: ready at once unless a test holds it, so a test decides when the filter has
    // made the segment the player waits for, with no clock involved.
    private(set) var prepareCalls: [(position: TimeInterval, margin: TimeInterval)] = []
    var holdPrepare = false
    var prepareSpan: ClosedRange<TimeInterval> = 0...TimeInterval.infinity
    /// Answers given first, one per call, before `prepareSpan`.
    var prepareSpans: [ClosedRange<TimeInterval>] = []
    var prepareError: Error?
    private var held: [CheckedContinuation<Void, Never>] = []
    func prepare(at position: TimeInterval, margin: TimeInterval) async throws -> ClosedRange<TimeInterval> {
        prepareCalls.append((position, margin))
        if holdPrepare { await withCheckedContinuation { held.append($0) } }
        if let prepareError { throw prepareError }
        return prepareSpans.isEmpty ? prepareSpan : prepareSpans.removeFirst()
    }
    /// Lets the held `prepare` calls answer, and the ones after them answer at once.
    func releasePrepare() {
        holdPrepare = false
        let waiting = held
        held = []
        waiting.forEach { $0.resume() }
    }
}

/// Settings that record every write, to prove that a visit with nothing new writes nothing.
class CountingDefaults: UserDefaults, @unchecked Sendable {
    /// The engine reads and writes its settings off the main actor, as the real `UserDefaults` allows.
    let lock = NSRecursiveLock()
    private var written: [String] = []
    var writes: [String] { lock.withLock { written } }

    static func throwaway() -> CountingDefaults {
        CountingDefaults(suiteName: WeBeepAuthenticationController.throwawayDefaultsSuite())!
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        recordWrite(defaultName)
        super.set(value, forKey: defaultName)
    }

    override func removeObject(forKey defaultName: String) {
        recordWrite(defaultName)
        super.removeObject(forKey: defaultName)
    }

    func recordWrite(_ key: String) { lock.withLock { written.append(key) } }

    func resetWrites() { lock.withLock { written = [] } }
}

/// Controller tests share settings across reconstructed controllers without involving cfprefsd.
/// Disk-backed defaults remain in the persistence tests that open separate suite handles.
final class MemoryCountingDefaults: CountingDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]

    static func isolated() -> MemoryCountingDefaults {
        MemoryCountingDefaults(suiteName: FileManager.default.temporaryDirectory.appending(path: "BeepbarMemoryDefaults-\(UUID().uuidString)").path)!
    }

    override func set(_ value: Any?, forKey key: String) {
        lock.withLock { values[key] = value }
        recordWrite(key)
    }
    override func removeObject(forKey key: String) {
        lock.withLock { _ = values.removeValue(forKey: key) }
        recordWrite(key)
    }
    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func dictionaryRepresentation() -> [String: Any] { lock.withLock { values } }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func bool(forKey key: String) -> Bool { (object(forKey: key) as? NSNumber)?.boolValue ?? false }
    override func integer(forKey key: String) -> Int { (object(forKey: key) as? NSNumber)?.intValue ?? 0 }
    override func double(forKey key: String) -> Double { (object(forKey: key) as? NSNumber)?.doubleValue ?? 0 }
}

/// Guards controller fixtures against accidentally going back to asynchronous disk preferences.
@MainActor struct MemoryCountingDefaultsTests {
    @Test func valuesStayLocalAndTypedWithoutPersistentWrites() throws {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = try #require(MemoryCountingDefaults(suiteName: suite))
        let other = MemoryCountingDefaults.isolated()
        defaults.set(true, forKey: "enabled")
        defaults.set([], forKey: "selection")
        defaults.set("namespace", forKey: "namespace")
        defaults.set(Data([1, 2]), forKey: "data")
        defaults.set(42, forKey: "integer")
        defaults.set(1.5, forKey: "double")
        #expect(defaults.bool(forKey: "enabled"))
        #expect(defaults.stringArray(forKey: "selection") == [])
        #expect(defaults.string(forKey: "namespace") == "namespace")
        #expect(defaults.data(forKey: "data") == Data([1, 2]))
        #expect(defaults.integer(forKey: "integer") == 42)
        #expect(defaults.double(forKey: "double") == 1.5)
        #expect(other.object(forKey: "enabled") == nil)
        #expect(defaults.persistentDomain(forName: suite)?.isEmpty != false)
        #expect(defaults.writes == ["enabled", "selection", "namespace", "data", "integer", "double"])
        defaults.resetWrites()
        defaults.removeObject(forKey: "enabled")
        #expect(defaults.object(forKey: "enabled") == nil)
        #expect(!defaults.bool(forKey: "enabled"))
        #expect(defaults.writes == ["enabled"])
    }
}

/// Thread-safe fixture faults/probe for the history executor; session counters stay separate.
final class HistoryFileProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var removalFails = false
    private var mainThreadReads: [Bool] = []
    func setRemovalFailure(_ value: Bool) { lock.withLock { removalFails = value } }
    func recordIO() { lock.withLock { mainThreadReads.append(Thread.isMainThread) } }
    var allIOWasOffMain: Bool { lock.withLock { !mainThreadReads.isEmpty && !mainThreadReads.contains(true) } }
    func remove(_ url: URL) throws {
        if lock.withLock({ removalFails }) { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.removeItem(at: url)
    }
}

/// The controller's accesses to the session file, counted from whatever thread the vault runs
/// them on. Any made on the main thread is recorded too: every test checks there are none (#97).
/// `hold(access:)` parks that access (counted from 1) until `release()`, as a slow disk would.
final class SessionFileProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var onMain = 0
    private var holdAt: Int?
    private var held = false
    func record() {
        let parks = lock.withLock { () -> Bool in
            count += 1
            if Thread.isMainThread { onMain += 1 }
            if count == holdAt { held = true }
            return held
        }
        // Never park the main thread: that is the failure this probe reports, not one to hang on.
        // Parking blocks the vault's file thread, never a cooperative one (see `RecmanSessionVault`
        // on the CI deadlock); the deadline makes a regression or a missing release fail, not hang.
        // A hang detector, not a timing bound: CI tests here take up to ~33 s, and 10 s failed there.
        guard parks, !Thread.isMainThread else { return }
        let deadline = Date().addingTimeInterval(120)
        while lock.withLock({ held }) {
            guard Date() < deadline else {
                Issue.record("a held session file access was never released")
                return
            }
            usleep(500)
        }
    }
    func hold(access: Int) { lock.withLock { holdAt = access } }
    var isHolding: Bool { lock.withLock { held } }
    func release() { lock.withLock { holdAt = nil; held = false } }
    var accesses: Int {
        get { lock.withLock { count } }
        set { lock.withLock { count = newValue } }
    }
    var mainThreadAccesses: Int { lock.withLock { onMain } }
}

/// Mutable from a test: the WeBeep account, Polimi or not, the clock, and what was opened.
@MainActor final class RecordingsWorld {
    /// The ffmpeg the audio enhancer finds; nil: none installed.
    var ffmpeg: URL?
    /// The live filters the enhancer started, in order (`FakeLiveAudio`): no server, no ffmpeg.
    var liveSessions: [FakeLiveAudio] = []
    /// Whether starting a live filter throws, as when no local port can be had.
    var liveSessionFails = false
    /// New filter sessions hold their `prepare` until the test releases it.
    var holdLivePrepare = false
    var owner: Int? = 42
    var polimi = true
    var now = Date(timeIntervalSince1970: 1_790_000_000)
    /// The waits the controller asked for before each recovery attempt (#241), in order. They
    /// return at once unless `holdSleeps`, so no test depends on the wall clock.
    var sleeps: [TimeInterval] = []
    /// While true a wait lasts until it is cancelled: a recovery sitting in its backoff.
    var holdSleeps = false
    var opened: [URL] = []
    var copied: [URL] = []
    let sessionFiles = SessionFileProbe()
    /// How many times the controller resolved the session file's folder: once per read, write or delete.
    var storeAccesses: Int {
        get { sessionFiles.accesses }
        set { sessionFiles.accesses = newValue }
    }
    var browsersMade = 0
    /// The native player, a fake that never touches AVFoundation, and how many were made.
    let player = FakeRecordingPlayer()
    var playersMade = 0
    /// How many audio enhancers the controller created: one only when a lecture needs it.
    var enhancersMade = 0
    /// The WeBeep course list the controller reads when a lecture starts (Now Playing metadata).
    var courses: [RemoteCourseSummary] = []
    /// What the WeBeep profile answers for the user's email (nil: the profile has none, or it
    /// can't be read), and how often it was asked.
    var profileEmail: String?
    var profileEmailCalls = 0
    /// Holds the profile read until released, to answer it late.
    var profileGate: FakeRecmanBrowser.Gate?
    let historyFiles = HistoryFileProbe()
    var historyActors: [RecordingsSeenHistory] = []
    var historyReadGate: FakeRecmanBrowser.Gate?
    var historyAcknowledgeGate: FakeRecmanBrowser.Gate?
    var historyAfterReadGate: FakeRecmanBrowser.Gate?
    var historyAcknowledgementsStarted = 0
    func waitAfterHistoryRead() async { await historyAfterReadGate?.wait() }
    func waitForHistoryRead() async { await historyReadGate?.wait() }
    func waitForHistoryAcknowledge() async { historyAcknowledgementsStarted += 1; await historyAcknowledgeGate?.wait() }
}

/// The Recordings controller against a scripted browser, a throwaway session folder and throwaway
/// settings. Each test names the promise of `RecordingsController` it guards.
@MainActor
struct RecordingsControllerTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recordings-controller-\(UUID().uuidString)", isDirectory: true)
    private let defaults = MemoryCountingDefaults.isolated()
    private let browser = FakeRecmanBrowser()
    private let world = RecordingsWorld()
    private let course = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
    private let other = RecmanCourseKey(courseCode: "052499", academicYear: 2026)!
    private let third = RecmanCourseKey(courseCode: "099999", academicYear: 2026)!

    /// The controller's store: counts its accesses and the threads they ran on.
    private var controllerStore: RecordingsSessionStore {
        let folder = folder
        let probe = world.sessionFiles
        return RecordingsSessionStore {
            probe.record()
            return folder
        }
    }
    /// The same file for the test's own reads and writes, which run on the main thread on purpose.
    private var store: RecordingsSessionStore {
        let folder = folder
        return RecordingsSessionStore { folder }
    }
    private var sessionFile: URL { folder.appendingPathComponent(RecordingsSessionStore.fileName) }

    private func makeController(useDefault: Bool = false, listingCapacity: Int = RecordingsController.listingCapacity, playbackURLCapacity: Int = RecordingsController.playbackURLCapacity) -> RecordingsController {
        if !useDefault && defaults.object(forKey: RecordingsController.enabledKey) == nil {
            defaults.set(false, forKey: RecordingsController.enabledKey)
            defaults.resetWrites()
        }
        let world = world
        let browser = browser
        return RecordingsController(
            makeBrowser: { world.browsersMade += 1; return browser },
            store: controllerStore,
            defaults: defaults,
            makeSeenHistory: { namespace in
                let files = world.historyFiles
                let folder = self.folder
                let storage = RecordingsSeenStore(directory: { files.recordIO(); return folder }, namespace: namespace, removeFile: { try files.remove($0) })
                let history = RecordingsSeenHistory(store: storage, beforeRead: { await world.waitForHistoryRead() }, beforeAcknowledge: { await world.waitForHistoryAcknowledge() }, afterRead: { await world.waitAfterHistoryRead() })
                world.historyActors.append(history)
                return history
            },
            ownerUserID: { world.owner },
            isAvailable: { world.polimi },
            openURL: { world.opened.append($0) },
            copy: { world.copied.append($0) },
            now: { MainActor.assumeIsolated { world.now } },
            recoverySleep: { delay in
                await MainActor.run { world.sleeps.append(delay) }
                if await MainActor.run(body: { world.holdSleeps }) { try await Task.sleep(for: .seconds(3600)) }
            },
            makePlayer: { world.playersMade += 1; return world.player },
            makeAudioEnhancer: { world.enhancersMade += 1; return AudioEnhancer(locateFFmpeg: { world.ffmpeg }, makeSession: { stream, ffmpeg, kind, onFailure in
                struct NoPort: Error {}
                if world.liveSessionFails { throw NoPort() }
                let session = FakeLiveAudio(stream: stream, ffmpeg: ffmpeg, kind: kind, onFailure: onFailure)
                session.holdPrepare = world.holdLivePrepare
                world.liveSessions.append(session)
                return session
            }, legacyCopies: nil) },
            courses: { world.courses },
            fetchProfileEmail: {
                world.profileEmailCalls += 1
                await world.profileGate?.wait()
                return world.profileEmail
            },
            listingCapacity: listingCapacity,
            playbackURLCapacity: playbackURLCapacity
        )
    }

    private func recording(_ id: String, _ key: RecmanCourseKey? = nil, daysAgo: Double = 1) -> RecmanRecording {
        let key = key ?? course
        return RecmanRecording(id: id, courseCode: key.courseCode, academicYear: key.academicYear, title: "Lezione \(id)", recordedAt: world.now.addingTimeInterval(-daysAgo * 86_400), kind: "Lezione", duration: "90 min", size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/x?transfer_id=\(id)")!)
    }

    private func saveSession(owner: Int, cookies: [HTTPCookie] = [FakeRecmanBrowser.cookie("SSO_LOGIN", value: "saved")]) throws {
        try store.save(RecmanSessionCodec.encode(cookies, ownerUserID: owner, now: world.now))
    }

    private func savedSession() throws -> RecmanSessionCodec.Snapshot? {
        guard let data = try store.load() else { return nil }
        return try RecmanSessionCodec.decode(data, now: world.now)
    }

    /// The session file's inode: a save replaces the file, so a changed number means it was written.
    private func sessionFileNumber() -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: sessionFile.path))?[.systemFileNumber] as? Int
    }

    /// Waits for the controller's tasks; records a failure instead of hanging.
    private func settle(_ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
        for _ in 0..<15_000 {
            if condition() { return }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("never happened: \(comment)", sourceLocation: sourceLocation)
    }

    /// Lets every pending main-actor task run, before checking that something did *not* happen.
    private func drainTasks() async {
        for _ in 0..<50 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
        for _ in 0..<50 { await Task.yield() }
    }

    /// Turned on, signed in, session saved, browser closed again, then the page shown: the state
    /// after enabling the switch and opening Registrazioni.
    private func readyController(listingCapacity: Int = RecordingsController.listingCapacity, playbackURLCapacity: Int = RecordingsController.playbackURLCapacity) async -> RecordingsController {
        let controller = makeController(listingCapacity: listingCapacity, playbackURLCapacity: playbackURLCapacity)
        controller.setEnabled(true)
        await settle("sign-in finished and browser closed") { controller.access == .ready && !browser.isOpen }
        controller.pageAppeared()
        return controller
    }

    private func cleanUp() {
        #expect(world.sessionFiles.mainThreadAccesses == 0, "the session file was read, written or deleted on the main thread")
        let actors = world.historyActors
        actors.forEach { $0.invalidate() }
        let folder = folder
        Task {
            for history in actors { try? await history.invalidateAndDelete() }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: Switch

    /// An explicitly disabled feature stays quiet.
    /// Settings' «Audio migliorato» popup (3h, #345) reads and writes the same two keys as the
    /// player's selector: a kind sets both, Spento clears only the flag and keeps the last kind.
    /// Fails if Settings and the player ever disagree on what "on" means.
    @Test func settingsAudioChoiceSharesTheKeysOfThePlayerSelector() {
        let controller = makeController()
        #expect(controller.audioPreference == nil)
        controller.setAudioPreference(.levelled)
        #expect(controller.audioPreference == .levelled)
        #expect(defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == AudioEnhancementKind.levelled.rawValue)
        controller.setAudioPreference(nil)
        #expect(controller.audioPreference == nil)
        #expect(!defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == AudioEnhancementKind.levelled.rawValue, "Spento forgot the last kind")
        // A choice made in the player (its selector writes these two keys) is what Settings reads
        // next, with no stored copy in between: a snapshot taken at open would still say Spento.
        defaults.set(AudioEnhancementKind.isolated.rawValue, forKey: RecordingsController.enhancedAudioKindKey)
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        #expect(LessonsSettingsModel.AudioChoice(preference: controller.audioPreference) == .isolated)
    }

    @Test func disabledCreationTouchesNothing() async {
        defer { cleanUp() }
        let controller = makeController()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        controller.play(recording("a"))
        await drainTasks()
        #expect(!controller.isEnabled)
        #expect(controller.access == .off)
        #expect(world.storeAccesses == 1)
        #expect(world.browsersMade == 0)
        #expect(defaults.writes.isEmpty)
    }

    @Test func enabledByDefaultWithoutStartingWorkAndExplicitOptOutPersists() async {
        defer { cleanUp() }
        let controller = makeController(useDefault: true)
        #expect(controller.isEnabled)
        await drainTasks()
        #expect(world.storeAccesses == 1)
        #expect(world.browsersMade == 0)
        #expect(defaults.writes.isEmpty)
        controller.setEnabled(false)
        #expect(!controller.isEnabled)
        #expect(!makeController(useDefault: true).isEnabled)
        defaults.removeObject(forKey: RecordingsController.enabledKey)
        world.polimi = false
        #expect(!makeController(useDefault: true).isEnabled)
    }

    /// The switch only turns on for Polimi with a known WeBeep account, since the session is saved
    /// under that account. Turning on signs in at once and saves the session for that account.
    @Test func turningOnNeedsPolimiAndAKnownAccount() async throws {
        defer { cleanUp() }
        world.polimi = false
        let controller = makeController()
        #expect(!controller.canTurnOn)
        controller.setEnabled(true)
        #expect(!controller.isEnabled)
        world.polimi = true
        world.owner = nil
        #expect(!controller.canTurnOn)
        controller.setEnabled(true)
        #expect(!controller.isEnabled)
        #expect(browser.calls.isEmpty)
        #expect(defaults.writes.isEmpty)

        world.owner = 42
        controller.setEnabled(true)
        #expect(controller.isEnabled)
        #expect(controller.access == .signingIn)
        #expect(defaults.bool(forKey: RecordingsController.enabledKey))
        // The page isn't shown, so the browser goes once the session is saved.
        await settle("signed in and closed") { controller.access == .ready && !browser.isOpen }
        #expect(browser.calls == ["open", "signIn", "close"])
        #expect(try savedSession()?.ownerUserID == 42)
        #expect(try savedSession()?.cookies.map(\.value) == ["fresh"])
    }

    /// A switch saved on comes back on after a relaunch, ready, with no sign-in until the page
    /// asks for something. Another university never shows Polimi's feature.
    @Test func theSwitchSurvivesARelaunch() async {
        defer { cleanUp() }
        defaults.set(true, forKey: RecordingsController.enabledKey)
        let controller = makeController()
        #expect(controller.isEnabled)
        #expect(controller.access == .ready)
        await drainTasks()
        #expect(browser.calls.isEmpty)
        world.polimi = false
        #expect(!makeController().isEnabled)
    }

    /// Closing the Polimi window leaves the switch on with the sign-in still to do, and no message;
    /// a real failure says why; a later success saves the session.
    @Test func anUnfinishedSignInKeepsTheSwitchOnAndSaysWhy() async throws {
        defer { cleanUp() }
        browser.signInError = CancellationError()
        let controller = makeController()
        controller.setEnabled(true)
        await settle("cancelled") { controller.access == .needsSignIn(nil) }
        #expect(controller.isEnabled)
        #expect(try store.load() == nil)
        #expect(!browser.isOpen)

        browser.signInError = RecmanBrowserError.unavailable
        controller.signIn()
        await settle("failed with a reason") { controller.access == .needsSignIn(.unavailable) }
        browser.signInError = nil
        controller.signIn()
        await settle("signed in and closed") { controller.access == .ready && !browser.isOpen }
        #expect(try savedSession()?.cookies.map(\.value) == ["fresh"])
    }

    /// Off means forgotten: browser closed, session file deleted, every setting removed, lists gone.
    /// Guards against a Polimi session lingering after the user turned the feature off.
    @Test func turningOffForgetsEverything() async throws {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("a")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings != nil }
        #expect(try store.load() != nil)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(RecordingsSeenStore.fileName).path))

        controller.setEnabled(false)
        #expect(!controller.isEnabled)
        #expect(controller.access == .off)
        #expect(!browser.isOpen)
        #expect(controller.listings.isEmpty)
        await controller.settleSessionFile()
        #expect(try store.load() == nil)
        await settle("history cleanup finished") { !FileManager.default.fileExists(atPath: folder.appendingPathComponent(RecordingsSeenStore.fileName).path) }
        #expect(defaults.string(forKey: RecordingsController.historyNamespaceKey) != nil)
        #expect(defaults.object(forKey: RecordingsController.enabledKey) as? Bool == false)
        for key in [RecordingsController.acknowledgedKey, RecordingsController.baselinedKey] {
           #expect(defaults.object(forKey: key) == nil, "\(key) left behind")
        }
        // Nothing to do while off: the page asking again starts nothing.
        controller.refresh([course], selected: course, force: true)
        await drainTasks()
        #expect(!browser.isOpen)
    }

    // MARK: Session file and account

    /// First use shows the explanation before any archive request, even with no synced courses.
    /// Rebuilding or reopening the page keeps the introduction without rereading the session.
    /// The page asks for its courses at once, while the session file is still being read off the
    /// main actor: that request must wait for the answer and never open a browser (#97).
    @Test func firstVisitWithoutASessionShowsSignInWithoutOpeningABrowser() async {
        defer { cleanUp() }
        let controller = makeController(useDefault: true)
        #expect(world.storeAccesses <= 1)
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("the missing session asks for a sign-in") { controller.access == .needsSignIn(nil) }
        #expect(world.storeAccesses == 2)
        #expect(controller.listings.isEmpty)
        controller.pageDisappeared()
        controller.pageAppeared()
        controller.windowClosed()
        controller.pageAppeared()
        await drainTasks()
        #expect(controller.access == .needsSignIn(nil))
        #expect(controller.listings.isEmpty)
        #expect(world.storeAccesses == 2)
        #expect(world.browsersMade == 0)
        #expect(browser.calls.isEmpty)
        #expect(defaults.writes.isEmpty)
    }

    /// Offline bootstrap can validate a saved session before the WeBeep owner is known. When
    /// that same owner arrives, publish the cached expiry without another disk read (#347).
    @Test func savedExpiryPublishesWhenItsOwnerBecomesKnown() async throws {
        defer { cleanUp() }
        try saveSession(owner: 42)
        world.owner = nil
        world.storeAccesses = 0
        let controller = makeController(useDefault: true)
        controller.pageAppeared()
        await settle("offline session read") { world.storeAccesses >= 2 }
        await drainTasks()
        #expect(controller.sessionExpiration == nil)
        let reads = world.storeAccesses
        world.owner = 42
        controller.webBeepAccountChanged(to: 42)
        await settle("saved owner's expiry published") { controller.sessionExpiration != nil }
        #expect(world.storeAccesses == reads, "learning the owner reuses the existing lifecycle read")
        controller.turnOff()
    }

    /// A matching saved session still loads automatically; page reconstruction keeps its browser.
    @Test func firstVisitReusesASavedSession() async throws {
        defer { cleanUp() }
        try saveSession(owner: 42)
        world.storeAccesses = 0
        browser.listResults[course.courseCode] = .success([recording("a")])
        let controller = makeController(useDefault: true)
        #expect(world.storeAccesses <= 1)
        controller.pageAppeared()
        #expect(controller.access == .ready)
        #expect(world.browsersMade == 0)
        controller.refresh([course], selected: course)
        await settle("saved session loaded") { controller.listing(for: course)?.recordings != nil }
        #expect(browser.openedWith == [["SSO_LOGIN"]])
        #expect(!browser.calls.contains("signIn"))
        // The first visit's check and the worker opening the browser share one read (#97); the
        // unchanged session is not written back.
        #expect(world.storeAccesses == 2)
        let accesses = world.storeAccesses
        controller.pageDisappeared()
        controller.pageAppeared()
        await drainTasks()
        #expect(world.storeAccesses == accesses)
        #expect(browser.isOpen)
    }

    /// A completed explicit sign-in stays usable even when an unknown owner prevented saving it.
    @Test func signInBeforeFirstVisitDoesNotRequireASavedSession() async {
        defer { cleanUp() }
        let controller = makeController(useDefault: true)
        world.owner = nil
        controller.signIn()
        await settle("signed in and closed") { controller.access == .ready && !browser.isOpen }
        let accesses = world.storeAccesses
        controller.pageAppeared()
        #expect(controller.access == .ready)
        #expect(world.storeAccesses == accesses)
    }

    /// A saved file containing no reusable cookies asks for sign-in without probing Polimi.
    @Test(arguments: [false, true])
    func anEmptyOrExpiredSessionShowsSignIn(expired: Bool) async throws {
        defer { cleanUp() }
        let cookie = HTTPCookie(properties: [.name: "SSO_LOGIN", .value: "saved", .domain: "aunicalogin.polimi.it", .path: "/", .expires: world.now.addingTimeInterval(60)])!
        try saveSession(owner: 42, cookies: expired ? [cookie] : [])
        if expired { world.now = world.now.addingTimeInterval(120) }
        let controller = makeController(useDefault: true)
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("asks for a sign-in") { controller.access == .needsSignIn(nil) }
        await drainTasks()
        #expect(world.browsersMade == 0)
        #expect(browser.calls.isEmpty)
        #expect(controller.listings.isEmpty)
    }

    /// A slow disk holding the first visit's read of the session leaves the main actor free, and
    /// nothing the page asks for meanwhile (its courses, Play on a bookmark) opens a browser before
    /// the answer is known. With no session the answer is the sign-in; with one, a single read
    /// serves the check and the worker. Guards the deferred refresh and the worker gate (#97).
    @Test(arguments: [false, true])
    func aSlowSessionReadDefersThePageUntilItAnswers(hasSession: Bool) async throws {
        defer { cleanUp() }
        if hasSession { try saveSession(owner: 42) }
        browser.listResults[course.courseCode] = .success([recording("a")])
        browser.playbackResults["a"] = .success(URL(string: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=a")!)
        world.sessionFiles.hold(access: 1)
        let controller = makeController(useDefault: true)
        controller.toggleWatchlist(recording("a"), courseName: "NLA")
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        controller.play(recording("a"))
        await settle("the read is held by the slow disk") { world.sessionFiles.isHolding }
        await drainTasks()
        #expect(controller.access == .ready)
        #expect(world.browsersMade == 0)
        #expect(browser.calls.isEmpty)
        #expect(controller.listings.isEmpty)
        world.sessionFiles.release()
        if hasSession {
            await settle("listed with the saved session") { controller.listing(for: course)?.recordings != nil }
            await settle("the queued Play ran") { world.opened.count == 1 }
            #expect(browser.openedWith == [["SSO_LOGIN"]])
            #expect(world.storeAccesses == 2)
        } else {
            await settle("asks for a sign-in") { controller.access == .needsSignIn(nil) }
            await drainTasks()
            #expect(world.browsersMade == 0)
            #expect(controller.listings.isEmpty)
            #expect(controller.openingRecordingID == nil)
            #expect(world.opened.isEmpty)
        }
    }

    /// Restoring the account's manual lessons while the session read is pending must let the
    /// saved session open the archive without another sign-in (#263).
    @Test func aSameAccountAppearingDuringTheFirstReadKeepsTheSessionWithManualLessons() async throws {
        defer { cleanUp() }
        let owner = 42
        try saveSession(owner: owner)
        var lessons = ManualWebexLessons()
        let lesson = try lessons.add(link: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/0123456789abcdef0123456789abcdef", title: "Guest", courseName: "")
        defaults.set(try PropertyListEncoder().encode(lessons), forKey: RecordingsController.manualLessonsKey(owner: owner))
        world.owner = nil
        browser.listResults[course.courseCode] = .success([recording("a")])
        let controller = makeController(useDefault: true)

        // Initialization checks expiry asynchronously; wait for it before holding the page's
        // read, otherwise it may consume access 1 before the hold is armed.
        await controller.settleSessionFile()
        world.sessionFiles.hold(access: world.sessionFiles.accesses + 1)
        defer { world.sessionFiles.release() }
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("the saved session read is held") { world.sessionFiles.isHolding }
        try #require(world.sessionFiles.isHolding)
        #expect(controller.manualLessons.lessons.isEmpty)

        world.owner = owner
        controller.webBeepAccountChanged(to: owner)
        world.sessionFiles.release()
        await settle("the archive is listed or sign-in is requested") {
            controller.listing(for: course)?.recordings != nil || controller.access == .needsSignIn(nil)
        }
        await controller.settleSessionFile()
        #expect(controller.manualLessons.lesson(id: lesson.id) != nil)
        try #require(controller.access == .ready, "loading the account's manual lessons must not trigger a Polimi sign-in")
        #expect(controller.listing(for: course)?.recordings?.map(\.id) == ["a"])
        #expect(browser.openedWith == [["SSO_LOGIN"]])
        #expect(!browser.calls.contains("signIn"))
    }

    /// Turning the feature off while the session is being written to a slow disk ends with no
    /// session file: the delete runs after the write, never before it. Turning on again with the
    /// very same Polimi cookies writes them: the controller must not believe the deleted file still
    /// holds them, or the user would be asked to sign in at every launch (#97).
    @Test func turningOffDuringASlowSaveLeavesNoSessionAndASignInSavesAgain() async throws {
        defer { cleanUp() }
        let controller = makeController()
        // Access 1 reads the (missing) file for the sign-in, access 2 is the save after it.
        world.sessionFiles.hold(access: 2)
        controller.setEnabled(true)
        await settle("the save is held by the slow disk") { world.sessionFiles.isHolding }
        controller.setEnabled(false)
        world.sessionFiles.release()
        await controller.settleSessionFile()
        #expect(try store.load() == nil, "the late write outlived the turn-off")

        controller.setEnabled(true)
        await settle("signed in again and closed") { controller.access == .ready && !browser.isOpen }
        await controller.settleSessionFile()
        #expect(try savedSession()?.cookies.map(\.value) == ["fresh"], "the same cookies were not saved again")
    }

    /// A read of the saved session that finishes after a turn-off (or a disconnect) must not adopt
    /// that session's account: a later sign-in that completes while the WeBeep account is unknown
    /// would otherwise be saved under the account whose session was just deleted. Guards the
    /// epoch check applied to a finished read (#97).
    @Test func aReadFinishingAfterTurnOffDoesNotAdoptItsOwner() async throws {
        defer { cleanUp() }
        try saveSession(owner: 42)
        let controller = makeController(useDefault: true)
        await controller.settleSessionFile()
        world.sessionFiles.hold(access: world.sessionFiles.accesses + 1)
        controller.pageAppeared()
        await settle("the read is held by the slow disk") { world.sessionFiles.isHolding }
        controller.turnOff()
        world.sessionFiles.release()
        await controller.settleSessionFile()
        await drainTasks()
        #expect(try store.load() == nil)

        let gate = FakeRecmanBrowser.Gate()
        browser.signInGate = gate
        controller.setEnabled(true)
        await settle("sign-in on screen") { gate.isWaiting }
        world.owner = nil
        gate.release()
        await settle("signed in") { controller.access == .ready }
        await drainTasks()
        await controller.settleSessionFile()
        #expect(try store.load() == nil, "the sign-in was saved under the account of a discarded session")
    }

    /// The WeBeep account changing while the first visit is still reading the saved session: the
    /// read used to be synchronous, so this window is new (#97). The account change can't drop a
    /// session whose owner isn't known yet; the finished read must then compare the file's owner
    /// with the account connected *now*, not when the read began, and drop it unused.
    @Test func anAccountChangeDuringTheFirstReadDropsTheSession() async throws {
        defer { cleanUp() }
        try saveSession(owner: 42)
        defaults.set(true, forKey: RecordingsController.enabledKey)
        defaults.set(["old"], forKey: RecordingsController.acknowledgedKey)
        let controller = makeController()
        world.sessionFiles.hold(access: 1)
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("the read is held by the slow disk") { world.sessionFiles.isHolding }
        world.owner = 7
        controller.webBeepAccountChanged(to: 7)
        world.sessionFiles.release()
        await settle("asks for the sign-in") { controller.access == .needsSignIn(nil) }
        await controller.settleSessionFile()
        #expect(try store.load() == nil, "another account's session was kept")
        #expect(world.browsersMade == 0)
        #expect(browser.calls.isEmpty)
        #expect(defaults.object(forKey: RecordingsController.acknowledgedKey) == nil)
    }

    /// The cycle's shared read is forgotten when it no longer describes the file, so the next
    /// caller reads again: after a read error (the disk recovered, and the session there is used
    /// by the sign-in instead of an empty one) and after a save (a sign-in reopening the browser
    /// gets the renewed cookies, not the ones read before them) (#97).
    @Test(arguments: ["read error", "save"])
    func aSharedReadIsForgottenWhenTheFileChanges(after event: String) async throws {
        defer { cleanUp() }
        defaults.set(true, forKey: RecordingsController.enabledKey)
        let controller = makeController()
        if event == "read error" {
            try FileManager.default.createDirectory(at: sessionFile, withIntermediateDirectories: true)
            controller.pageAppeared()
            await settle("asks for the sign-in") { controller.access == .needsSignIn(nil) }
            try FileManager.default.removeItem(at: sessionFile)
            try saveSession(owner: 42, cookies: [FakeRecmanBrowser.cookie("SSO_LOGIN", value: "saved"), FakeRecmanBrowser.cookie("JSESSIONID", value: "kept", domain: "onlineservices.polimi.it")])
        } else {
            try saveSession(owner: 42)
            browser.listResults[course.courseCode] = .success([recording("a")])
            browser.cookiesAfterListing = [FakeRecmanBrowser.cookie("SSO_LOGIN", value: "renewed"), FakeRecmanBrowser.cookie("JSESSIONID", value: "next", domain: "onlineservices.polimi.it")]
            controller.pageAppeared()
            controller.refresh([course], selected: course)
            await settle("renewed session saved") { (try? savedSession())?.cookies.count == 2 }
            await drainTasks()
        }
        let opens = browser.openedWith.count
        controller.signIn()
        await settle("the sign-in opened the browser") { browser.openedWith.count == opens + 1 }
        #expect(browser.openedWith.last == (event == "read error" ? [] : ["JSESSIONID", "SSO_LOGIN"]), "a failed session check starts fresh; a renewed session reuses the current file")
    }

    /// A session saved for another WeBeep account is deleted unused, with what that account had
    /// seen: a shared Mac must not show one student's archive to the next.
    @Test func anotherAccountsSessionIsDroppedUnused() async throws {
        defer { cleanUp() }
        try saveSession(owner: 7)
        defaults.set(true, forKey: RecordingsController.enabledKey)
        defaults.set(["old"], forKey: RecordingsController.acknowledgedKey)
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.needsSignIn)
        let controller = makeController()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("asks for the sign-in") { controller.access == .needsSignIn(nil) }
        await controller.settleSessionFile()
        #expect(browser.calls.isEmpty)
        #expect(world.browsersMade == 0)
        #expect(try store.load() == nil)
        #expect(defaults.object(forKey: RecordingsController.acknowledgedKey) == nil)
    }

    /// Dropping that session forgets the history, and with it the progress inside this
    /// account's lessons added by link, on disk and in memory: nothing reloads the lessons on
    /// this path, so a stale copy in memory would be shown and written back by the next save.
    /// Mutation: clear only the saved copy (not `manualLessons`) and the row keeps its mark.
    @Test func droppingAnotherAccountsSessionForgetsAddedLessonsProgress() async throws {
        defer { cleanUp() }
        var lessons = ManualWebexLessons()
        var lesson = try lessons.add(link: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/0123456789abcdef0123456789abcdef", title: "Guest", courseName: "")
        lesson.progress = RecordingWatchEntry(furthest: 0.5, completed: .manual)
        lessons.replace(lesson)
        defaults.set(try PropertyListEncoder().encode(lessons), forKey: RecordingsController.manualLessonsKey(owner: 42))
        try saveSession(owner: 7)
        defaults.set(true, forKey: RecordingsController.enabledKey)
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.needsSignIn)
        let controller = makeController()
        controller.pageAppeared()
        #expect(controller.manualLessons.lesson(id: lesson.id)?.progress != nil, "the lesson's progress must load before the session is read")
        controller.refresh([course], selected: course)
        await settle("asks for the sign-in") { controller.access == .needsSignIn(nil) }
        await controller.settleSessionFile()
        #expect(controller.manualLessons.lesson(id: lesson.id)?.progress == nil, "a stale copy stayed in memory")
        let row = RecordingsPresentation.WatchValues(controller.watchProgress, canEdit: true).row(for: lesson.recording)
        #expect(row.known && row.fraction == 0 && !row.completed, "the row still shows the forgotten progress: \(row)")
        let saved = try #require(defaults.data(forKey: RecordingsController.manualLessonsKey(owner: 42)))
        #expect(try PropertyListDecoder().decode(ManualWebexLessons.self, from: saved).lesson(id: lesson.id)?.progress == nil)
    }

    /// Before WeBeep answers (an offline launch) the account is unknown: the saved session is used,
    /// and a renewed cookie is saved under the file's owner, never under "nobody".
    @Test func anUnknownAccountUsesTheSavedSessionAndKeepsItsOwner() async throws {
        defer { cleanUp() }
        try saveSession(owner: 7)
        defaults.set(true, forKey: RecordingsController.enabledKey)
        world.owner = nil
        browser.listResults[course.courseCode] = .success([recording("a")])
        browser.cookiesAfterListing = [FakeRecmanBrowser.cookie("SSO_LOGIN", value: "renewed")]
        let controller = makeController()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("renewed session saved") { (try? savedSession())?.cookies.map(\.value) == ["renewed"] }
        #expect(browser.openedWith == [["SSO_LOGIN"]])
        #expect(try savedSession()?.ownerUserID == 7)
    }

    /// When the WeBeep account turns out to be someone else's while the page is open, the live
    /// session, the lists and the seen recordings go too; the same account changes nothing.
    @Test func aDifferentAccountAppearingDropsTheLiveSession() async throws {
        defer { cleanUp() }
        try saveSession(owner: 7)
        defaults.set(true, forKey: RecordingsController.enabledKey)
        world.owner = nil
        browser.listResults[course.courseCode] = .success([recording("a")])
        let controller = makeController()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings?.count == 1 }

        controller.webBeepAccountChanged(to: 7)
        await controller.settleSessionFile()
        #expect(try store.load() != nil)
        #expect(controller.listing(for: course) != nil)
        controller.webBeepAccountChanged(to: 8)
        await controller.settleSessionFile()
        #expect(try store.load() == nil)
        #expect(!browser.isOpen)
        #expect(controller.listings.isEmpty)
        #expect(controller.access == .needsSignIn(nil))
        #expect(defaults.object(forKey: RecordingsController.acknowledgedKey) == nil)
    }

    /// A Polimi sign-in completed while the WeBeep account was unknown has no session owner, so
    /// nothing was saved. When an account then appears with that browser still open, the live
    /// session can't be attributed: it goes, and the page asks for a sign-in (#191). Only memory
    /// goes: the seen history's namespace is not rotated (the history is scoped by owner and
    /// would hold the same student's progress if the account merely became known).
    /// Guards a second student using the first one's Polimi login.
    /// Mutation: restore `guard let sessionOwner, sessionOwner != userID` (browser stays open).
    @Test func anAccountAppearingDropsALiveSessionWithNoOwner() async throws {
        defer { cleanUp() }
        defaults.set(true, forKey: RecordingsController.enabledKey)
        world.owner = nil
        let controller = makeController()
        let namespace = defaults.string(forKey: RecordingsController.historyNamespaceKey)
        controller.pageAppeared()
        controller.signIn()
        await settle("signed in, page open") { controller.access == .ready && browser.isOpen }
        await controller.settleSessionFile()
        #expect(try store.load() == nil, "fixture: an unknown owner saves nothing")

        world.owner = 8
        controller.webBeepAccountChanged(to: 8)
        #expect(!browser.isOpen)
        #expect(controller.access == .needsSignIn(nil))
        #expect(defaults.string(forKey: RecordingsController.historyNamespaceKey) == namespace, "the seen history is untouched")
    }

    /// With no session owner, listings recorded under the account WeBeep reported at the time
    /// (`ownerUserID()` fallback) and their watch progress go when the account changes (#191);
    /// with nothing in memory, the account becoming known changes nothing (a normal launch
    /// stays free and a sign-in made meanwhile stays usable).
    /// Mutations: restore `guard let sessionOwner, sessionOwner != userID` (the listing and its
    /// progress stay for account 8); drop the `unattributedMemory` emptiness checks (the first
    /// `webBeepAccountChanged(to: 7)` asks for a sign-in).
    @Test func anAccountChangeWithNoSessionOwnerDropsListingsInMemory() async throws {
        defer { cleanUp() }
        defaults.set(true, forKey: RecordingsController.enabledKey)
        world.owner = nil
        let controller = makeController()
        controller.signIn()
        await settle("signed in and closed") { controller.access == .ready && !browser.isOpen }
        world.owner = 7
        controller.webBeepAccountChanged(to: 7)
        #expect(controller.access == .ready, "nothing in memory: nothing dropped")

        browser.listResults[course.courseCode] = .success([recording("a")])
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("listed under the reported account") { controller.listing(for: course)?.recordings?.count == 1 }
        #expect(!controller.watchProgress.known.isEmpty, "fixture: the listing's progress is known")
        await controller.settleSessionFile()
        #expect(try store.load() == nil, "fixture: still no session owner")

        world.owner = 8
        controller.webBeepAccountChanged(to: 8)
        #expect(controller.listings.isEmpty)
        #expect(controller.watchProgress.known.isEmpty)
        #expect(!browser.isOpen)
        #expect(controller.access == .needsSignIn(nil))
    }

    /// A file that can't be decoded (damage, a future version) is deleted and the user signs in
    /// again; one that can't be read right now (a disk error) is kept for the next try.
    @Test func anUndecodableSessionIsDeletedButAnUnreadableOneIsKept() async throws {
        defer { cleanUp() }
        defaults.set(true, forKey: RecordingsController.enabledKey)
        try store.save(Data("garbage".utf8))
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.needsSignIn)
        let controller = makeController()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("asks for the sign-in") { controller.access == .needsSignIn(nil) }
        // The delete runs after the answer: wait for it, or it could remove the folder below.
        await controller.settleSessionFile()
        #expect(browser.calls.isEmpty)
        #expect(world.browsersMade == 0)
        #expect(try store.load() == nil)

        // A folder where the file should be: reading fails, and nothing is deleted.
        try FileManager.default.createDirectory(at: sessionFile, withIntermediateDirectories: true)
        let second = makeController()
        second.pageAppeared()
        second.refresh([course], selected: course)
        await settle("asks for the sign-in") { second.access == .needsSignIn(nil) }
        await second.settleSessionFile()
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: sessionFile.path, isDirectory: &isDirectory) && isDirectory.boolValue)
    }

    /// Without a known account a session is never written: nothing could tell later whose it is.
    @Test func noSessionIsSavedWithoutAnOwner() async throws {
        defer { cleanUp() }
        let controller = makeController()
        controller.setEnabled(true)
        // The account becomes unknown before the sign-in task runs.
        world.owner = nil
        await settle("signed in and closed") { controller.access == .ready && !browser.isOpen }
        #expect(try store.load() == nil)
    }

    /// A visit with nothing new writes nothing: neither the session (same cookies) nor the
    /// settings (no recording seen for the first time). A renewed cookie is saved.
    @Test func aVisitWithNothingNewWritesNothing() async throws {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("a")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("first listing") { controller.listing(for: course)?.recordings != nil }
        await drainTasks()
        let fileBefore = try #require(sessionFileNumber())
        defaults.resetWrites()

        controller.refresh([course], selected: course, force: true)
        await settle("second listing") { browser.listCalls.count == 2 && controller.listing(for: course)?.isLoading == false }
        await drainTasks()
        #expect(sessionFileNumber() == fileBefore, "the same session was written again")
        #expect(defaults.writes.isEmpty)

        browser.cookiesAfterListing = [FakeRecmanBrowser.cookie("SSO_LOGIN", value: "fresh"), FakeRecmanBrowser.cookie("JSESSIONID", value: "next", domain: "onlineservices.polimi.it")]
        controller.refresh([course], selected: course, force: true)
        await settle("renewed session saved") { sessionFileNumber() != fileBefore }
        #expect(try savedSession()?.cookies.map(\.name).sorted() == ["JSESSIONID", "SSO_LOGIN"])
    }

    // MARK: Loading

    /// The selected course goes first, then the others for their badges. A course loaded a moment
    /// ago isn't asked for again unless the user refreshes or it has grown old.
    @Test func selectedFirstThenOthersAndRecentOnesAreSkipped() async throws {
        defer { cleanUp() }
        for key in [course, other, third] { browser.listResults[key.courseCode] = .success([recording("r\(key.courseCode)", key)]) }
        let controller = await readyController()
        controller.refresh([course, other, third], selected: third)
        await settle("all listed") { [course, other, third].allSatisfy { controller.listing(for: $0)?.recordings != nil } }
        #expect(browser.listCalls == ["099999", "058167", "052499"])

        controller.refresh([course, other, third], selected: course)
        await drainTasks()
        #expect(browser.listCalls.count == 3)

        controller.refresh([course, other, third], selected: course, force: true)
        await settle("refreshed") { browser.listCalls.count == 6 }
        #expect(Array(browser.listCalls.suffix(3)) == ["058167", "052499", "099999"])
        world.now.addTimeInterval(RecordingsController.freshness + 1)
        controller.refresh([course], selected: course)
        await settle("stale course asked again") { browser.listCalls.count == 7 }
    }

    /// Bounded retention (#100): listings of courses that left the page are forgotten past the
    /// bound, oldest first, while the page's own courses are pinned and kept even beyond it, so
    /// going back to one of them is immediate. A forgotten course is simply asked for again.
    /// Fails with the old unbounded dictionary (the first courses stay) and if pins are ignored
    /// (the page's second course evicts its first before both are listed).
    @Test func listingsOffThePageAreBoundedWhileThePageKeepsItsOwn() async throws {
        defer { cleanUp() }
        for key in [course, other, third] { browser.listResults[key.courseCode] = .success([recording("r\(key.courseCode)", key)]) }
        let controller = await readyController(listingCapacity: 1)
        controller.refresh([course, other], selected: course)
        await settle("both listed") { [course, other].allSatisfy { controller.listing(for: $0)?.recordings != nil } }
        #expect(controller.listings.count == 2, "the page's own courses exceed the bound rather than vanish")

        controller.refresh([third], selected: third)
        await settle("third listed") { controller.listing(for: third)?.recordings != nil }
        #expect(controller.listing(for: course) == nil)
        #expect(controller.listing(for: other) == nil)
        #expect(controller.listings.count == 1)

        let calls = browser.listCalls.count
        controller.refresh([course], selected: course)
        await settle("forgotten course listed again") { controller.listing(for: course)?.recordings != nil }
        #expect(browser.listCalls.count == calls + 1)
    }

    /// The selected course is pinned with the page's keys even when it is not among them (#100):
    /// its listing, loaded earlier, stays while the page lists other courses past the bound.
    /// Fails if `refresh` pins only `keys`: listing `other` would then evict the selected course.
    @Test func theSelectedCourseIsKeptEvenWhenNotAmongThePageKeys() async throws {
        defer { cleanUp() }
        for key in [course, other] { browser.listResults[key.courseCode] = .success([recording("r\(key.courseCode)", key)]) }
        let controller = await readyController(listingCapacity: 1)
        controller.refresh([course], selected: course)
        await settle("selected listed") { controller.listing(for: course)?.recordings != nil }

        controller.refresh([other], selected: course)
        await settle("other listed") { controller.listing(for: other)?.recordings != nil }
        #expect(controller.listing(for: course)?.recordings != nil, "the selected course was evicted")
        #expect(controller.listings.pinnedKeys == [course, other])
    }

    /// Asking again for an unchanged page publishes nothing (#100): `listings` is published and
    /// the page asks for its courses on every appearance and change, so re-pinning the same keys
    /// would redraw the whole page for nothing. Fails if the pins are rewritten unconditionally.
    @Test func refreshingTheSamePageDoesNotRepublish() async throws {
        defer { cleanUp() }
        for key in [course, other] { browser.listResults[key.courseCode] = .success([recording("r\(key.courseCode)", key)]) }
        let controller = await readyController()
        controller.refresh([course, other], selected: course)
        await settle("both listed") { [course, other].allSatisfy { controller.listing(for: $0)?.recordings != nil } }
        await drainTasks()
        var changes = 0
        let subscription = controller.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        controller.refresh([course, other], selected: course)
        #expect(changes == 0, "an unchanged page republished the controller")
        #expect(controller.listings.pinnedKeys == [course, other])
    }

    /// Remembered Webex players are bounded too (#100): within the bound a second opening needs
    /// no lookup, past it the least recently found player is looked up again. Fails with the old
    /// unbounded dictionary, which never looks a player up twice.
    @Test func rememberedPlayersAreBounded() async throws {
        defer { cleanUp() }
        let a = recording("a")
        let b = recording("b")
        browser.listResults[course.courseCode] = .success([a, b])
        browser.playbackResults["a"] = .success(URL(string: "https://politecnicomilano.webex.com/a")!)
        browser.playbackResults["b"] = .success(URL(string: "https://politecnicomilano.webex.com/b")!)
        let controller = await readyController(playbackURLCapacity: 1)
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings != nil }

        controller.play(a)
        await settle("a opened") { world.opened.count == 1 }
        controller.play(a)
        await settle("a opened again") { world.opened.count == 2 }
        #expect(browser.playCalls == ["play a"], "a remembered player was looked up again")
        controller.play(b)
        await settle("b opened") { world.opened.count == 3 }
        controller.play(a)
        await settle("a opened once more") { world.opened.count == 4 }
        #expect(browser.playCalls == ["play a", "play b", "play a"], "past the bound the oldest player is forgotten")
    }

    /// A lapsed Polimi session stops the batch and asks for the sign-in, without saving; signing
    /// in again reloads the page's courses.
    @Test func aLapsedSessionAsksForSignInThenReloads() async throws {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.needsSignIn)
        browser.listResults[other.courseCode] = .success([recording("b", other)])
        let controller = await readyController()
        controller.refresh([course, other], selected: course)
        await settle("asks for the sign-in") { controller.access == .needsSignIn(nil) }
        #expect(browser.listCalls == ["058167"])
        #expect(controller.listing(for: other)?.isLoading == false)
        #expect(!browser.isOpen)

        browser.listResults[course.courseCode] = .success([recording("a")])
        controller.signIn()
        await settle("both reloaded") { controller.listing(for: other)?.recordings != nil && controller.listing(for: course)?.recordings != nil }
        #expect(controller.access == .ready)
        #expect(browser.openedWith.last == [], "a new sign-in must not reload the rejected session")
        #expect(try savedSession()?.cookies.map(\.value) == ["fresh"])
    }

    /// Offline: the first timeout ends the batch, and every waiting course says why instead of each
    /// waiting for its own timeout.
    @Test func beingOfflineStopsTheBatch() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.unavailable)
        browser.listResults[other.courseCode] = .success([recording("b", other)])
        let controller = await readyController()
        controller.refresh([course, other], selected: course)
        await settle("both marked") { controller.listing(for: other)?.problem == .unavailable }
        #expect(browser.listCalls == ["058167"])
        #expect(controller.listing(for: course)?.problem == .unavailable)
        #expect(controller.listing(for: other)?.isLoading == false)
        #expect(controller.access == .ready)
    }

    /// A failed refresh that happened within the freshness window used to hide the course from
    /// every later automatic refresh: the "Polimi isn't responding" banner stayed up, with Polimi
    /// answering, until the window lapsed (seen live on 2026-12-05 after a sync-time timeout).
    /// The next ordinary refresh tries again and clears it.
    @Test func anUnavailableCourseIsRetriedByTheNextRefreshEvenWhenItsListIsFresh() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("a")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings != nil }

        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.unavailable)
        controller.refresh([course], selected: course, force: true)
        await settle("failed") { controller.listing(for: course)?.problem == .unavailable }
        #expect(controller.listing(for: course)?.recordings?.map(\.id) == ["a"], "the earlier list stays under the warning")

        browser.listResults[course.courseCode] = .success([recording("a"), recording("b")])
        controller.refresh([course], selected: course)
        await settle("retried") { controller.listing(for: course)?.recordings?.count == 2 }
        #expect(controller.listing(for: course)?.problem == nil)
    }

    /// Any other failure stays with its course: the rest still load, and an earlier list stays on
    /// screen under the warning.
    @Test func otherFailuresStayWithTheirCourse() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("a")])
        browser.listResults[other.courseCode] = .success([recording("b", other)])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings != nil }

        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.yearUnavailable)
        controller.refresh([course, other], selected: course, force: true)
        await settle("other listed") { controller.listing(for: other)?.recordings != nil }
        #expect(controller.listing(for: course)?.problem == .yearUnavailable)
        #expect(controller.listing(for: course)?.recordings?.map(\.id) == ["a"])
        #expect(controller.listing(for: course)?.isLoading == false)
    }

    /// Trying again clears the last failure while the new attempt runs. Guards against the
    /// warning staying next to the spinner, which reads as the new attempt having failed already
    /// (seen live on 2026-10-06: every course "Loading…" under "Polimi isn't responding").
    @Test func aNewAttemptReplacesTheLastFailure() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.unavailable)
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("failed") { controller.listing(for: course)?.problem == .unavailable }

        let gate = FakeRecmanBrowser.Gate()
        browser.listGates[course.courseCode] = gate
        browser.listResults[course.courseCode] = .success([recording("a")])
        controller.refresh([course], selected: course)
        #expect(controller.listing(for: course)?.isLoading == true)
        #expect(controller.listing(for: course)?.problem == nil)
        await settle("second request in flight") { gate.isWaiting }
        gate.release()
        await settle("listed") { controller.listing(for: course)?.recordings != nil }
        #expect(controller.listing(for: course)?.problem == nil)
    }

    /// Removing a queued course must stop its request and spinner without cancelling an
    /// explicit playback action or the currently running listing; reselecting loads it once.
    @Test(arguments: [false, true], [false, true])
    func removedQueuedCourseDoesNotLoad(copy: Bool, staleSelection: Bool) async {
        defer { cleanUp() }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.listGates[course.courseCode] = gate
        browser.listResults[course.courseCode] = .success([])
        browser.listResults[other.courseCode] = .success([])
        let player = URL(string: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=x")!
        browser.playbackResults["x"] = .success(player)
        let controller = await readyController()
        defer { controller.windowClosed() }
        controller.refresh([course, other], selected: course)
        await settle("first listing blocked") { gate.isWaiting }
        if copy { controller.copyLink(recording("x")) }
        else { controller.play(recording("x")) }
        controller.refresh([course], selected: staleSelection ? other : course)
        #expect(controller.listing(for: other)?.isLoading == false)
        #expect(controller.listing(for: course)?.isLoading == true)
        gate.release()
        await settle("explicit action completed") { controller.openingRecordingID == nil }
        await drainTasks()
        #expect(browser.listCalls == [course.courseCode])
        #expect(copy ? world.copied == [player] : world.opened == [player])
        controller.refresh([course, other], selected: other)
        controller.refresh([other, course], selected: other)
        await settle("reselected course loaded") { controller.listing(for: other)?.recordings != nil }
        await drainTasks()
        #expect(browser.listCalls == [course.courseCode, other.courseCode])
    }

    /// A Play clicked while a course is loading waits behind it; when that load finds Polimi
    /// unreachable, the Play is dropped with the rest of the batch and says why. Guards against
    /// the click doing nothing at all, as in the live check of 2026-10-06.
    @Test func aPlayDroppedWithTheBatchSaysWhy() async {
        defer { cleanUp() }
        let gate = FakeRecmanBrowser.Gate()
        browser.listGates[course.courseCode] = gate
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.unavailable)
        browser.playbackResults["x"] = .success(URL(string: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=x")!)
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("request in flight") { gate.isWaiting }
        controller.play(recording("x"))
        #expect(controller.openingRecordingID == "x")
        #expect(controller.openingProblem == nil)
        gate.release()
        await settle("play dropped") { controller.openingRecordingID == nil }
        #expect(controller.openingProblem == .unavailable)
        #expect(browser.playCalls.isEmpty)
        #expect(world.opened.isEmpty)
    }

    // MARK: Stale answers

    /// An answer that arrives after the feature was turned off changes nothing and writes nothing:
    /// the switch and the deleted session stay as the user left them.
    @Test func aLateAnswerAfterTurningOffIsIgnored() async throws {
        defer { cleanUp() }
        let gate = FakeRecmanBrowser.Gate()
        browser.listGates[course.courseCode] = gate
        browser.listResults[course.courseCode] = .success([recording("a")])
        browser.cookiesAfterListing = [FakeRecmanBrowser.cookie("SSO_LOGIN", value: "late")]
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("request in flight") { gate.isWaiting }
        controller.setEnabled(false)
        gate.release()
        await drainTasks()
        await controller.settleSessionFile()
        #expect(controller.listings.isEmpty)
        #expect(try store.load() == nil)
        #expect(defaults.object(forKey: RecordingsController.acknowledgedKey) == nil)
        #expect(defaults.object(forKey: RecordingsController.baselinedKey) == nil)
        #expect(!controller.isEnabled)
    }

    /// Closing the window stops the work and drops the browser at once; what was loading no longer
    /// spins, and a late answer isn't applied.
    @Test func closingTheWindowStopsWorkAndDropsTheBrowser() async {
        defer { cleanUp() }
        let gate = FakeRecmanBrowser.Gate()
        browser.listGates[course.courseCode] = gate
        browser.listResults[course.courseCode] = .success([recording("a")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("request in flight") { gate.isWaiting }
        controller.windowClosed()
        #expect(!browser.isOpen)
        #expect(controller.listing(for: course)?.isLoading == false)
        gate.release()
        await drainTasks()
        #expect(controller.listing(for: course)?.recordings == nil)
        #expect(controller.access == .ready)
        #expect(!browser.isOpen)
    }

    /// A language switch rebuilds the page (it disappears and appears in the same turn): the browser
    /// and its live session survive it. Leaving the page for real drops them.
    @Test func minimizingReleasesTheIdleBrowserAndKeepsThePage() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("a")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings != nil }
        controller.setWindowMinimized(true)
        await settle("browser released") { !browser.isOpen }
        #expect(controller.listing(for: course)?.recordings?.first?.id == "a")
        controller.setWindowMinimized(false)
        controller.refresh([course], selected: course, force: true)
        await settle("browser reopened") { browser.isOpen }
        // Leaving a page keeps the browser for the grace period (`RecordingsListingCacheControllerTests`);
        // closing the window drops it at once.
        controller.windowClosed()
        #expect(!browser.isOpen)
    }

    @Test func aRebuiltPageKeepsTheBrowserButClosingTheWindowDropsIt() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("a")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings != nil }
        await drainTasks()
        #expect(browser.isOpen)
        controller.pageDisappeared()
        controller.pageAppeared()
        await drainTasks()
        #expect(browser.isOpen)
        controller.windowClosed()
        #expect(!browser.isOpen)
        // The lists stay, so the page shows them at once next time.
        #expect(controller.listing(for: course)?.recordings != nil)
    }

    /// A sign-in on screen survives the BeepBar window closing (the user may be typing in Polimi's
    /// window), and the browser goes once it ends.
    @Test func aSignInSurvivesTheWindowClosing() async throws {
        defer { cleanUp() }
        let gate = FakeRecmanBrowser.Gate()
        browser.signInGate = gate
        let controller = makeController()
        controller.pageAppeared()
        controller.setEnabled(true)
        await settle("sign-in on screen") { gate.isWaiting }
        controller.windowClosed()
        #expect(browser.isOpen)
        #expect(controller.access == .signingIn)
        gate.release()
        await settle("signed in and closed") { controller.access == .ready && !browser.isOpen }
        #expect(try savedSession()?.ownerUserID == 42)
    }

    // MARK: Opening

    /// Play opens the player in the browser and copy puts its link on the clipboard; the player is
    /// looked up once per recording, and opening clears the "new" dot.
    @Test func playAndCopyOpenTheRightPlayerOnce() async throws {
        defer { cleanUp() }
        let player = URL(string: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=abc")!
        browser.listResults[course.courseCode] = .success([recording("a")])
        browser.playbackResults["b"] = .success(player)
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings != nil }
        let fresh = recording("b", daysAgo: 0)
        browser.listResults[course.courseCode] = .success([fresh, recording("a")])
        controller.refresh([course], selected: course, force: true)
        await settle("new recording") { controller.newCount(for: course) == 1 }

        controller.play(fresh)
        #expect(controller.openingRecordingID == "b")
        await settle("opened") { world.opened == [player] }
        #expect(controller.openingRecordingID == nil)
        await settle("opened recording durably acknowledged") { controller.newCount(for: course) == 0 }
        controller.copyLink(fresh)
        #expect(world.copied == [player])
        #expect(browser.playCalls == ["play b"])
    }

    @Test func browserCanReplaceAnUnfinishedWebexSignIn() async {
        defer { cleanUp() }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.streamHonorsCancellation = true
        browser.streamGates["a"] = gate
        browser.streamResults["a"] = [.success(stream("a"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("waiting for Webex") { gate.isWaiting }
        controller.openInBrowser(recording("a"))
        await settle("opened browser") { world.opened == [playerLink("a")] }
        #expect(gate.cancelledWaits == 1)
        #expect(world.player.plays.isEmpty)
    }

    @Test func newerLinkCancelsSlowLookup() async {
        defer { cleanUp() }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.playbackHonorsCancellation = true
        browser.playbackGates["a"] = gate
        let link = URL(string: "https://politecnicomilano.webex.com/ldr.php?RCID=b")!
        browser.playbackResults["b"] = .success(link)
        let controller = await readyController()
        controller.openInBrowser(recording("a"))
        await settle("first lookup held") { gate.isWaiting }
        #expect(controller.openingAction(for: recording("a")) == .browser)
        #expect(controller.openingAction(for: recording("a", other)) == nil)
        controller.copyLink(recording("b"))
        await settle("new link copied") { world.copied == [link] }
        #expect(gate.cancelledWaits == 1)
        #expect(controller.copiedRecordingIdentity == RecordingsStudyState.identity(recording("b")))
        #expect(controller.openingProblem == nil)
        #expect(world.opened.isEmpty)
    }

    @Test func supersededLinkDoesNotPopulateCache() async {
        defer { cleanUp() }
        let old = URL(string: "https://politecnicomilano.webex.com/ldr.php?RCID=old")!
        let fresh = URL(string: "https://politecnicomilano.webex.com/ldr.php?RCID=fresh")!
        let other = URL(string: "https://politecnicomilano.webex.com/ldr.php?RCID=other")!
        browser.playbackResults["a"] = .success(old)
        browser.playbackResults["b"] = .success(other)
        let controller = await readyController()
        controller.copyLink(recording("b"))
        await settle("other cached") { world.copied == [other] }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.playbackGates["a"] = gate
        controller.copyLink(recording("a"))
        await settle("old lookup held") { gate.isWaiting }
        controller.copyLink(recording("b"))
        gate.release()
        browser.listResults[course.courseCode] = .success([])
        controller.refresh([course], selected: course)
        await settle("old lookup finished") { controller.listing(for: course)?.recordings != nil }
        browser.playbackResults["a"] = .success(fresh)
        controller.copyLink(recording("a"))
        await settle("fresh link copied") { world.copied.last == fresh }
        #expect(browser.playCalls.filter { $0 == "play a" }.count == 2)
    }

    /// A player that can't be found says so, and the row stops spinning; nothing is opened.
    @Test func aMissingPlayerSaysSo() async {
        defer { cleanUp() }
        let controller = await readyController()
        controller.play(recording("x"))
        await settle("problem shown") { controller.openingProblem == .playbackUnavailable }
        #expect(controller.openingRecordingID == nil)
        #expect(world.opened.isEmpty)
        #expect(world.copied.isEmpty)
    }

    /// A slow old lookup must not overwrite a newer cached copy, or show its error after the
    /// newer choice succeeded. Both Play and Copy share this request ordering.
    @Test(arguments: [false, true])
    func aSlowOpeningCannotReplaceANewerCachedChoice(fails: Bool) async throws {
        defer { cleanUp() }
        let first = URL(string: "https://politecnicomilano.webex.com/ldr.php?RCID=a")!
        let latest = URL(string: "https://politecnicomilano.webex.com/ldr.php?RCID=b")!
        browser.playbackResults["a"] = fails ? .failure(RecmanBrowserError.playbackUnavailable) : .success(first)
        browser.playbackResults["b"] = .success(latest)
        let controller = await readyController()
        controller.copyLink(recording("b"))
        await settle("latest player cached") { world.copied == [latest] }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.playbackGates["a"] = gate
        controller.copyLink(recording("a"))
        await settle("old lookup held") { gate.isWaiting }
        controller.copyLink(recording("b"))
        #expect(world.copied == [latest, latest])
        gate.release()
        // A subsequent list is a barrier: it runs only after the old opening finishes.
        browser.listResults[course.courseCode] = .success([])
        controller.refresh([course], selected: course)
        await settle("old lookup finished") { controller.listing(for: course)?.recordings != nil }
        #expect(world.copied == [latest, latest])
        #expect(controller.openingRecordingID == nil)
        #expect(controller.openingProblem == nil)
        #expect(controller.isNew(recording("a")))
    }

    /// A second Play while lookup is held opens only the last choice, including a repeated Play
    /// of the same recording. The held request may cache its URL, but never opens a stale tab.
    @Test(arguments: ["a", "b"])
    func onlyTheLatestPlayOpensWhileALookupIsRunning(latestID: String) async {
        defer { cleanUp() }
        let first = URL(string: "https://politecnicomilano.webex.com/ldr.php?RCID=a")!
        let other = URL(string: "https://politecnicomilano.webex.com/ldr.php?RCID=b")!
        browser.playbackResults["a"] = .success(first)
        browser.playbackResults["b"] = .success(other)
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.playbackGates["a"] = gate
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("first lookup held") { gate.isWaiting }
        controller.play(recording(latestID))
        gate.release()
        browser.listResults[course.courseCode] = .success([])
        controller.refresh([course], selected: course)
        await settle("openings finished") { controller.listing(for: course)?.recordings != nil }
        #expect(world.opened == [latestID == "a" ? first : other])
        #expect(browser.playCalls == (latestID == "a" ? ["play a"] : ["play a", "play b"]))
        #expect(controller.openingRecordingID == nil)
    }

    // MARK: New recordings

    /// The first listing of a course marks everything as seen; later arrivals are new until opened
    /// or marked seen, and stay new after a relaunch.
    @Test func onlyRecordingsPublishedLaterAreNew() async throws {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("a"), recording("b")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings != nil }
        #expect(controller.newCount(for: course) == 0)
        #expect(controller.listing(for: course)?.seenIDs == ["a", "b"])

        browser.listResults[course.courseCode] = .success([recording("c", daysAgo: 0), recording("a"), recording("b")])
        controller.refresh([course], selected: course, force: true)
        await settle("new recording") { controller.newCount(for: course) == 1 }
        #expect(controller.isNew(recording("c")))
        #expect(controller.listing(for: course)?.seenIDs == ["a", "b"], "a new recording was marked seen without being opened")

        let relaunched = makeController()
        relaunched.pageAppeared()
        relaunched.refresh([course], selected: course)
        await settle("relaunch history loaded") { relaunched.listing(for: course)?.recordings != nil }
        #expect(relaunched.isNew(recording("c")))
        #expect(!relaunched.isNew(recording("a")))
        // A course never listed has no baseline, so nothing in it counts as new.
        #expect(!relaunched.isNew(recording("z", other)))

        relaunched.markSeen(course)
        await settle("acknowledgement committed") { relaunched.newCount(for: course) == 0 }
        let acknowledgedRelaunch = makeController()
        acknowledgedRelaunch.pageAppeared()
        acknowledgedRelaunch.refresh([course], selected: course)
        await settle("acknowledged relaunch loaded") { acknowledgedRelaunch.listing(for: course)?.recordings != nil }
        #expect(!acknowledgedRelaunch.isNew(recording("c")))
    }

    /// The ways of leaving the course on screen (#238).
    enum Leave: CaseIterable, Sendable { case watchlist, otherCourse, pageClosed, windowClosed }

    /// Guards #238: a recording that arrives while its course is open keeps its dot for as long
    /// as the course stays open (no acknowledgement is even started), and every way of leaving the
    /// course makes it read durably, so a relaunch doesn't show it as new again. Mutation: drop
    /// `leaveOpenCourse()` from `refresh`, `pageDisappeared` or `windowClosed` and the matching
    /// case never settles; acknowledge on opening instead and the dot check fails.
    @Test(arguments: Leave.allCases) func leavingTheOpenCourseMarksItsNewRecordingsRead(_ leave: Leave) async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("a")])
        browser.listResults[other.courseCode] = .success([recording("o", other)])
        let controller = await readyController()
        controller.refresh([course, other], selected: course)
        await settle("both listed") { controller.listing(for: course)?.recordings != nil && controller.listing(for: other)?.recordings != nil }

        browser.listResults[course.courseCode] = .success([recording("c", daysAgo: 0), recording("a")])
        controller.refresh([course, other], selected: course, force: true)
        await settle("new recording while the course is open") { controller.newCount(for: course) == 1 }
        await drainTasks()
        #expect(controller.isNew(recording("c")), "the dot must stay while the course is open")
        #expect(world.historyAcknowledgementsStarted == 0, "nothing is read before the student leaves the course")

        switch leave {
        case .watchlist: controller.refresh([course, other], selected: nil)
        case .otherCourse: controller.refresh([course, other], selected: other)
        case .pageClosed: controller.pageDisappeared()
        case .windowClosed: controller.windowClosed()
        }
        await settle("acknowledged on leaving") { controller.newCount(for: course) == 0 }
        #expect(!controller.isNew(recording("c")))

        let relaunched = makeController()
        relaunched.pageAppeared()
        relaunched.refresh([course], selected: nil)
        await settle("relaunch history loaded") { relaunched.listing(for: course)?.recordings != nil }
        #expect(!relaunched.isNew(recording("c")), "leaving the course must be saved, not only shown")
    }

    /// Lists `course` (baseline "a"), then "c" while the course is not open: one new recording
    /// waiting, and nothing acknowledged yet.
    private func controllerWithANewRecording() async -> RecordingsController {
        browser.listResults[course.courseCode] = .success([recording("a")])
        let controller = await readyController()
        controller.refresh([course], selected: nil)
        await settle("baseline") { controller.listing(for: course)?.recordings != nil }
        browser.listResults[course.courseCode] = .success([recording("c", daysAgo: 0), recording("a")])
        controller.refresh([course], selected: nil, force: true)
        await settle("new recording") { controller.newCount(for: course) == 1 }
        return controller
    }

    /// Guards the #238 review's P0: with no session and an empty Watchlist the page is the
    /// full sign-in screen and passes `showing: false`; the remembered course is still asked
    /// for first, but it is not on screen, so closing the window acknowledges nothing.
    /// Mutation: ignore `showing` and the close acknowledges "c", which nobody saw.
    @Test func aCourseHiddenBehindTheSignInScreenIsNotLeft() async {
        defer { cleanUp() }
        let controller = await controllerWithANewRecording()
        controller.refresh([course], selected: course, showing: false)
        controller.windowClosed()
        await drainTasks()
        #expect(world.historyAcknowledgementsStarted == 0)
        #expect(controller.newCount(for: course) == 1)
    }

    /// Guards #238: a language switch rebuilds the page (it disappears and appears in the same
    /// turn), which is not leaving the course: its dots stay. Mutation: call `leaveOpenCourse()`
    /// in `pageDisappeared` before the deferred visibility check and "c" is acknowledged.
    @Test func aLanguageSwitchIsNotLeavingTheCourse() async {
        defer { cleanUp() }
        let controller = await controllerWithANewRecording()
        controller.refresh([course], selected: course)
        controller.pageDisappeared()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await drainTasks()
        #expect(world.historyAcknowledgementsStarted == 0)
        #expect(controller.isNew(recording("c")))
    }

    /// Guards #238's isolation rule: an acknowledgement started by leaving a course, still
    /// waiting for its write when the WeBeep account changes, never clears the next account's
    /// dots; and a course open across the account change acknowledges nothing when left.
    /// Mutation: drop the identity check before `history.acknowledge` and the held write lands
    /// after the change. The last part (a course open across a change, then left) holds because
    /// the change removes the listings, so there is nothing new to acknowledge.
    @Test func leavingAcrossAnAccountChangeTouchesNothingOfTheNextAccount() async {
        defer { cleanUp() }
        let controller = await controllerWithANewRecording()
        controller.refresh([course], selected: course)
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        world.historyAcknowledgeGate = gate
        controller.refresh([course], selected: nil)
        await settle("leave acknowledgement held") { gate.isWaiting }

        world.owner = 8
        controller.webBeepAccountChanged(to: 8)
        #expect(controller.listings.isEmpty)
        // History I/O is serial: the reset behind the account change waits for the held write,
        // so it is released here, after the change and before the next account's history exists.
        gate.release()
        await drainTasks()
        // Before the sign-in, which reloads the page's courses by itself: the next account's
        // baseline must be "a" alone, whichever listing runs first.
        browser.listResults[course.courseCode] = .success([recording("a")])
        controller.signIn()
        await settle("next account signed in") { controller.access == .ready }
        controller.refresh([course], selected: course)
        await settle("next account baseline") { controller.listing(for: course)?.seenIDs == ["a"] }
        browser.listResults[course.courseCode] = .success([recording("c", daysAgo: 0), recording("a")])
        controller.refresh([course], selected: course, force: true)
        await settle("next account's new recording") { controller.newCount(for: course) == 1 }

        await drainTasks()
        #expect(controller.isNew(recording("c")), "the old account's late acknowledgement reached the next account's history")
        world.owner = 9
        controller.webBeepAccountChanged(to: 9)
        controller.refresh([course], selected: nil)
        controller.windowClosed()
        await drainTasks()
        #expect(world.historyAcknowledgementsStarted == 1, "only the held acknowledgement of the first account ever started")
    }

    /// Guards #238: when the session lapses with an empty Watchlist the page switches to the full
    /// sign-in screen (`showing: false`), so the course is no longer on screen and its shown
    /// list becomes read, as when leaving it any other way. Mutation: keep `openCourse` while
    /// `showing` is false and nothing is acknowledged.
    @Test func switchingToTheSignInScreenLeavesTheCourse() async {
        defer { cleanUp() }
        let controller = await controllerWithANewRecording()
        controller.refresh([course], selected: course)
        controller.refresh([course], selected: course, showing: false)
        await settle("acknowledged when the sign-in screen replaced the course") { controller.newCount(for: course) == 0 }
    }

    /// Guards #238's cost rule: opening a course with nothing new and leaving it starts no
    /// acknowledgement, and a refresh of the same course (a bookmark added, the course list
    /// republished) is not leaving it. Mutation: drop `newCount > 0` together with
    /// `scheduleAcknowledge`'s filter, or treat every refresh as leaving, and a write starts.
    @Test func openingAndLeavingACourseWithNothingNewWritesNothing() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("a"), recording("b")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings != nil }
        controller.refresh([course], selected: course)
        controller.refresh([course], selected: nil)
        controller.windowClosed()
        await drainTasks()
        #expect(world.historyAcknowledgementsStarted == 0)
        #expect(controller.newCount(for: course) == 0)
    }

    /// Guards #238: closing the window ends the open course. Recordings that arrive afterwards,
    /// while the page shows the Watchlist, were never on screen and stay new; only opening their
    /// course and leaving it reads them. Mutation: keep `openCourse` when the window closes and
    /// the next refresh "leaves" the course, acknowledging a recording nobody saw; acknowledge
    /// on opening and the dot is gone while the course is open.
    @Test func recordingsArrivingAfterLeavingStayNewUntilShown() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("a")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings != nil }
        controller.windowClosed()

        browser.listResults[course.courseCode] = .success([recording("c", daysAgo: 0), recording("a")])
        controller.pageAppeared()
        controller.refresh([course], selected: nil, force: true)
        await settle("new recording listed for the badge") { controller.newCount(for: course) == 1 }
        controller.refresh([course], selected: nil)
        await drainTasks()
        #expect(controller.newCount(for: course) == 1)
        #expect(world.historyAcknowledgementsStarted == 0)

        // Opening the course keeps the dot (the sidebar hides its badge instead): acknowledging
        // on opening would leave the student no way to see which lectures are new.
        controller.refresh([course], selected: course)
        await drainTasks()
        #expect(controller.isNew(recording("c")))
        #expect(world.historyAcknowledgementsStarted == 0)
        controller.refresh([course], selected: nil)
        await settle("read after being shown") { controller.newCount(for: course) == 0 }
    }

    /// Guards #106: first baseline, cumulative cross-course history, mark seen and restart
    /// must not rotate an old recording into New when the former global cap is exceeded.
    @Test func historyBeyondFiveThousandSurvivesOtherCoursesAndRelaunch() async {
        defer { cleanUp() }
        let many = (0..<5_010).map { recording("id\($0)") }
        browser.listResults[course.courseCode] = .success(many)
        browser.listResults[other.courseCode] = .success((0..<3_000).map { recording("other\($0)", other) })
        let controller = await readyController()
        controller.refresh([course, other], selected: course)
        await settle("both listed") { controller.listing(for: other)?.recordings != nil }
        #expect(controller.newCount(for: course) == 0)
        #expect(controller.newCount(for: other) == 0)
        #expect(controller.listing(for: course)?.seenIDs?.count == 5_010)
        #expect(controller.listing(for: other)?.seenIDs?.count == 3_000)
        // An old lecture published later is still a new ID: lecture dates aren't checkpoints.
        let late = recording("late", daysAgo: 500)
        browser.listResults[course.courseCode] = .success(many + [late])
        controller.refresh([course], selected: course, force: true)
        await settle("late publication") { controller.newCount(for: course) == 1 }
        #expect(controller.isNew(late))
        controller.markSeen(course)
        await settle("all acknowledged") { controller.newCount(for: course) == 0 }
        let relaunched = makeController()
        relaunched.pageAppeared()
        relaunched.refresh([course, other], selected: course)
        await settle("all history reloaded") { relaunched.listing(for: other)?.recordings != nil }
        #expect(!relaunched.isNew(recording("id0")))
        #expect(!relaunched.isNew(late))
        #expect(!relaunched.isNew(recording("other0", other)))
        browser.listResults[course.courseCode] = .success(many + [late, recording("really-new")])
        relaunched.refresh([course], selected: course, force: true)
        await settle("real arrival") { relaunched.newCount(for: course) == 1 }
        #expect(relaunched.isNew(recording("really-new")))
        // Disappearance from a refresh must not prune history needed on reappearance.
        browser.listResults[course.courseCode] = .success([])
        controller.refresh([course], selected: course, force: true)
        await settle("empty refresh") { controller.listing(for: course)?.recordings == [] }
        browser.listResults[course.courseCode] = .success(many)
        controller.refresh([course], selected: course, force: true)
        await settle("old recordings return") { controller.listing(for: course)?.recordings?.count == many.count }
        #expect(controller.newCount(for: course) == 0)
    }

    /// A v1 upgrade preserves surviving IDs and baselines; previously evicted IDs are
    /// indistinguishable from new publications and stay New until explicitly acknowledged.
    @Test func migrationPreservesSurvivorsWithoutInventingLostHistory() async throws {
        defer { cleanUp() }
        defaults.set(true, forKey: RecordingsController.enabledKey)
        defaults.set(["survivor"], forKey: RecordingsController.acknowledgedKey)
        defaults.set([RecordingsController.baselineID(courseCode: course.courseCode, academicYear: course.academicYear)], forKey: RecordingsController.baselinedKey)
        try saveSession(owner: 42)
        browser.listResults[course.courseCode] = .success([recording("survivor"), recording("lost"), recording("new", daysAgo: 300)])
        let controller = makeController()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("migrated listing") { controller.listing(for: course)?.recordings != nil }
        #expect(!controller.isNew(recording("survivor")))
        #expect(controller.newCount(for: course) == 2)
        #expect(defaults.object(forKey: RecordingsController.acknowledgedKey) == nil)
        let relaunched = makeController()
        relaunched.pageAppeared()
        relaunched.refresh([course], selected: course)
        await settle("migrated relaunch loaded") { relaunched.listing(for: course)?.recordings != nil }
        #expect(!relaunched.isNew(recording("survivor")))
        #expect(relaunched.isNew(recording("lost")))
        relaunched.markSeen(course)
        await settle("migrated recordings acknowledged") { relaunched.newCount(for: course) == 0 }
        let acknowledgedRelaunch = makeController()
        acknowledgedRelaunch.pageAppeared()
        acknowledgedRelaunch.refresh([course], selected: course)
        await settle("migrated acknowledgement reloaded") { acknowledgedRelaunch.listing(for: course)?.recordings != nil }
        #expect(!acknowledgedRelaunch.isNew(recording("lost")))
    }

    /// v1 preferences contain no account ID. A missing saved session cannot prove whose
    /// history survived, so a new account's first listing must establish a clean baseline.
    @Test func migrationWithoutOwnedSessionDoesNotInheritLegacyBaseline() async {
        defer { cleanUp() }
        defaults.set(true, forKey: RecordingsController.enabledKey)
        defaults.set(["old-owner"], forKey: RecordingsController.acknowledgedKey)
        defaults.set([RecordingsController.baselineID(courseCode: course.courseCode, academicYear: course.academicYear)], forKey: RecordingsController.baselinedKey)
        let controller = makeController()
        controller.pageAppeared()
        await settle("unowned legacy history dropped") { defaults.object(forKey: RecordingsController.acknowledgedKey) == nil }
        controller.signIn()
        await settle("signed in") { controller.access == .ready }
        browser.listResults[course.courseCode] = .success([recording("fresh-owner")])
        controller.refresh([course], selected: course)
        await settle("clean first listing") { controller.listing(for: course)?.recordings != nil }
        #expect(controller.newCount(for: course) == 0)
        #expect(controller.listing(for: course)?.seenIDs == ["fresh-owner"])
    }

    /// Disk failure leaves legacy data available for retry and reports it instead of
    /// publishing a false saved baseline. Recovery must preserve the surviving v1 IDs.
    @Test func failedMigrationPreservesLegacyForRetry() async throws {
        defer { cleanUp() }
        defaults.set(true, forKey: RecordingsController.enabledKey)
        defaults.set(["survivor"], forKey: RecordingsController.acknowledgedKey)
        defaults.set([RecordingsController.baselineID(courseCode: course.courseCode, academicYear: course.academicYear)], forKey: RecordingsController.baselinedKey)
        try saveSession(owner: 42)
        let database = folder.appendingPathComponent(RecordingsSeenStore.fileName)
        try Data("not sqlite".utf8).write(to: database)
        browser.listResults[course.courseCode] = .success([recording("survivor"), recording("lost")])
        let controller = makeController()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("history failure") { controller.listing(for: course)?.problem == .historyUnavailable }
        #expect(defaults.stringArray(forKey: RecordingsController.acknowledgedKey) == ["survivor"])
        try FileManager.default.removeItem(at: database)
        controller.refresh([course], selected: course, force: true)
        await settle("retry recovered") { controller.newCount(for: course) == 1 }
        #expect(!controller.isNew(recording("survivor")))
        #expect(controller.isNew(recording("lost")))
    }

    /// Slow disk work must neither run on main nor delay page close. A late history result
    /// from the closed page's generation must not replace its previous successful listing.
    @Test func historyRunsOffMainAndLateResultCannotReviveClosedPage() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("old")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("baseline") { controller.listing(for: course)?.recordings != nil }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        world.historyReadGate = gate
        browser.listResults[course.courseCode] = .success([recording("old"), recording("late")])
        controller.refresh([course], selected: course, force: true)
        await settle("history worker held") { gate.isWaiting }
        #expect(controller.listing(for: course)?.recordings == [recording("old")])
        controller.windowClosed()
        #expect(!browser.isOpen)
        #expect(controller.listing(for: course)?.isLoading == false)
        gate.release()
        await drainTasks()
        #expect(controller.listing(for: course)?.recordings == [recording("old")])
        #expect(controller.newCount(for: course) == 0)
        #expect(world.historyFiles.allIOWasOffMain)
    }

    /// A transient history read error must keep the list and its matching seen snapshot
    /// together. A fresh network list paired with the old snapshot would invent new dots.
    @Test func transientHistoryFailureRetainsPreviousListAndRetries() async throws {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("old"), recording("seenPreviously")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("baseline") { controller.listing(for: course)?.recordings != nil }
        // This seen ID disappears from the current snapshot but remains in durable history.
        browser.listResults[course.courseCode] = .success([recording("old")])
        controller.refresh([course], selected: course, force: true)
        await settle("only old remains visible") { controller.listing(for: course)?.recordings?.count == 1 }
        let database = folder.appendingPathComponent(RecordingsSeenStore.fileName)
        let backup = folder.appendingPathComponent("saved-history.fixture")
        try FileManager.default.moveItem(at: database, to: backup)
        try Data("broken database".utf8).write(to: database)
        browser.listResults[course.courseCode] = .success([recording("old"), recording("seenPreviously"), recording("arrival")])
        controller.refresh([course], selected: course, force: true)
        await settle("history failure") { controller.listing(for: course)?.problem == .historyUnavailable }
        #expect(controller.listing(for: course)?.recordings == [recording("old")])
        #expect(controller.listing(for: course)?.seenIDs == ["old"])
        #expect(controller.newCount(for: course) == 0)
        try FileManager.default.removeItem(at: database)
        try FileManager.default.moveItem(at: backup, to: database)
        // A failed history load is retryable even within the normal five-minute freshness.
        controller.refresh([course], selected: course)
        await settle("retry classified arrival") { controller.newCount(for: course) == 1 }
        #expect(!controller.isNew(recording("old")))
        #expect(!controller.isNew(recording("seenPreviously")))
        #expect(controller.isNew(recording("arrival")))
        #expect(controller.listing(for: course)?.problem == nil)
    }

    /// Saving visible acknowledgements after recovering the disk must not clear a failed
    /// list refresh's error/freshness state; the next refresh still needs to classify new IDs.
    @Test func acknowledgementSuccessDoesNotHideFailedListRefresh() async throws {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("old")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("baseline") { controller.listing(for: course)?.recordings != nil }
        browser.listResults[course.courseCode] = .success([recording("old"), recording("first")])
        controller.refresh([course], selected: course, force: true)
        await settle("first arrival") { controller.newCount(for: course) == 1 }
        let database = folder.appendingPathComponent(RecordingsSeenStore.fileName)
        let backup = folder.appendingPathComponent("saved-history.fixture")
        try FileManager.default.moveItem(at: database, to: backup)
        try Data("broken".utf8).write(to: database)
        browser.listResults[course.courseCode] = .success([recording("old"), recording("first"), recording("second")])
        controller.refresh([course], selected: course, force: true)
        await settle("failed read") { controller.listing(for: course)?.problem == .historyUnavailable }
        try FileManager.default.removeItem(at: database)
        try FileManager.default.moveItem(at: backup, to: database)
        controller.markSeen(course)
        await settle("visible recordings acknowledged") { controller.newCount(for: course) == 0 }
        #expect(controller.listing(for: course)?.problem == .historyUnavailable)
        #expect(controller.listing(for: course)?.recordings?.count == 2)
        controller.refresh([course], selected: course)
        await settle("failed refresh still retryable") { controller.newCount(for: course) == 1 }
        #expect(controller.isNew(recording("second")))
    }

    /// Failed cleanup leaves an obsolete file, but the persisted namespace tombstone keeps
    /// it inaccessible on same-account re-enable and relaunch. Later work retries deletion.
    @Test func failedCleanupNeverReusesOldBaselineAfterReenableAndRelaunch() async {
        defer { world.historyFiles.setRemovalFailure(false); cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("old")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("old baseline") { controller.listing(for: course)?.recordings != nil }
        let oldDatabase = folder.appendingPathComponent(RecordingsSeenStore.fileName)
        world.historyFiles.setRemovalFailure(true)
        controller.setEnabled(false)
        await drainTasks()
        #expect(FileManager.default.fileExists(atPath: oldDatabase.path))
        #expect(defaults.string(forKey: RecordingsController.historyNamespaceKey) != nil)
        browser.listResults[course.courseCode] = .success([recording("fresh")])
        controller.setEnabled(true)
        await settle("reenabled sign-in") { controller.access == .ready }
        controller.refresh([course], selected: course)
        await settle("new namespace baseline") { controller.listing(for: course)?.recordings != nil }
        #expect(controller.newCount(for: course) == 0)
        #expect(controller.listing(for: course)?.seenIDs == ["fresh"])
        controller.windowClosed()
        let relaunched = makeController()
        relaunched.pageAppeared()
        relaunched.refresh([course], selected: course)
        await settle("new namespace relaunched") { relaunched.listing(for: course)?.recordings != nil }
        #expect(relaunched.newCount(for: course) == 0)
        browser.listResults[course.courseCode] = .success([recording("fresh"), recording("arrival")])
        relaunched.refresh([course], selected: course, force: true)
        await settle("new namespace arrival") { relaunched.newCount(for: course) == 1 }
        world.historyFiles.setRemovalFailure(false)
        relaunched.refresh([course], selected: course, force: true)
        await settle("obsolete file removal retried") { !FileManager.default.fileExists(atPath: oldDatabase.path) }
        #expect(relaunched.newCount(for: course) == 1)
    }

    /// A user action held before its disk write must be rejected after reset; releasing it
    /// must not recreate the deleted old file or put its acknowledgement in the new namespace.
    @Test func heldAcknowledgementCannotRecreateHistoryAfterReset() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("old")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("baseline") { controller.listing(for: course)?.recordings != nil }
        browser.listResults[course.courseCode] = .success([recording("old"), recording("new")])
        controller.refresh([course], selected: course, force: true)
        await settle("new recording") { controller.newCount(for: course) == 1 }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        world.historyAcknowledgeGate = gate
        controller.markSeen(course)
        await settle("acknowledgement held") { gate.isWaiting }
        controller.setEnabled(false)
        let oldDatabase = folder.appendingPathComponent(RecordingsSeenStore.fileName)
        await settle("old namespace removed") { !FileManager.default.fileExists(atPath: oldDatabase.path) }
        controller.setEnabled(true)
        await settle("reenabled") { controller.access == .ready }
        browser.listResults[course.courseCode] = .success([recording("fresh")])
        controller.refresh([course], selected: course)
        await settle("new baseline") { controller.listing(for: course)?.recordings != nil }
        gate.release()
        await drainTasks()
        #expect(!FileManager.default.fileExists(atPath: oldDatabase.path))
        #expect(controller.listing(for: course)?.seenIDs == ["fresh"])
    }

    /// Page closure changes the generation but a requested, scoped acknowledgement is still
    /// durable. Reopening while it commits must eventually show the committed seen state.
    @Test func pendingAcknowledgementSurvivesPageCloseAndReopen() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("old")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("baseline") { controller.listing(for: course)?.recordings != nil }
        browser.listResults[course.courseCode] = .success([recording("old"), recording("new")])
        controller.refresh([course], selected: course, force: true)
        await settle("new recording") { controller.newCount(for: course) == 1 }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        world.historyAcknowledgeGate = gate
        controller.markSeen(course)
        await settle("acknowledgement held") { gate.isWaiting }
        controller.windowClosed()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("reopened listing loaded") { controller.listing(for: course)?.isLoading == false }
        gate.release()
        await settle("pending acknowledgement published") { controller.newCount(for: course) == 0 }
        let relaunched = makeController()
        relaunched.pageAppeared()
        relaunched.refresh([course], selected: course)
        await settle("durable acknowledgement after relaunch") { relaunched.listing(for: course)?.recordings != nil }
        #expect(relaunched.newCount(for: course) == 0)
    }

    /// Repeated Mark as seen clicks while storage is slow must share the pending IDs,
    /// rather than queue one identical task and retained list per click.
    @Test func repeatedAcknowledgementsAreCoalescedWhileDiskIsSlow() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("old")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("baseline") { controller.listing(for: course)?.recordings != nil }
        browser.listResults[course.courseCode] = .success([recording("old"), recording("new")])
        controller.refresh([course], selected: course, force: true)
        await settle("new recording") { controller.newCount(for: course) == 1 }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        world.historyAcknowledgeGate = gate
        for _ in 0..<100 { controller.markSeen(course) }
        await settle("one acknowledgement held") { gate.isWaiting }
        await drainTasks()
        #expect(world.historyAcknowledgementsStarted == 1)
        gate.release()
        await settle("acknowledgement committed") { controller.newCount(for: course) == 0 }
        #expect(world.historyAcknowledgementsStarted == 1)
    }

    /// A read snapshot can return after a newer acknowledgement. Revision validation must
    /// requery rather than resurrect that recording's dot with the earlier snapshot.
    @Test func delayedReadCannotOverwriteNewerAcknowledgement() async {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("old")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("baseline") { controller.listing(for: course)?.recordings != nil }
        browser.listResults[course.courseCode] = .success([recording("old"), recording("new")])
        controller.refresh([course], selected: course, force: true)
        await settle("new recording") { controller.newCount(for: course) == 1 }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        world.historyAfterReadGate = gate
        controller.refresh([course], selected: course, force: true)
        await settle("old snapshot held") { gate.isWaiting }
        controller.markSeen(course)
        await settle("new acknowledgement committed") { controller.newCount(for: course) == 0 }
        gate.release()
        await settle("delayed refresh finished") { controller.listing(for: course)?.isLoading == false }
        #expect(controller.newCount(for: course) == 0)
    }

    /// Every Recman failure maps to a message; a lapsed session or an unknown error reads as an
    /// unrecognized archive, never as an empty list.
    @Test func everyFailureHasAMessage() {
        #expect(RecordingsProblem(RecmanBrowserError.needsSignIn) == .unrecognized)
        #expect(RecordingsProblem(CocoaError(.fileReadUnknown)) == .unrecognized)
        #expect(RecordingsProblem(RecmanBrowserError.incomplete) == .incomplete)
        for problem in [RecordingsProblem.unavailable, .unrecognized, .incomplete, .yearUnavailable, .playbackUnavailable] {
            #expect(!problem.message.text.isEmpty)
        }
    }
    @Test func playbackRemovesOnlyTheWatchedBookmark() async {
        defer { cleanUp() }
        let controller = await readyController()
        let lesson = recording("a")
        controller.toggleWatchlist(lesson, courseName: "A")
        controller.toggleWatchlist(recording("b"), courseName: "A")
        browser.streamResults["a"] = [.success(stream("a"))]
        controller.play(lesson)
        await settle("playing") { world.player.plays.count == 1 }
        world.player.tick(at: 5900)
        world.player.pause(at: 5900)
        await controller.settleWatchProgress()
        #expect(controller.study.contains(lesson), "neither a tick nor a pause removes")
        world.player.close()
        await settle("bookmark removed") { !controller.study.contains(lesson) }
        #expect(controller.watchProgress.entry(for: lesson).furthest >= 0.98)
        #expect(controller.study.contains(recording("b")))
        controller.turnOff()
    }

    @Test(arguments: [true, false]) func automaticRemovalKeepsManualLessons(assigned: Bool) async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let lesson = try controller.addManualLesson(link: manualLink, title: "Lab", courseName: "A", courseID: assigned ? 1 : nil).get()
        browser.streamResults[lesson.id] = [.success(stream(lesson.id))]
        controller.play(lesson.recording)
        await settle("playing") { world.player.plays.count == 1 }
        world.player.tick(at: 100)
        world.player.move(to: 5900)
        world.player.close()
        let saved = try #require(controller.manualLessons.lesson(id: lesson.id))
        #expect(saved.isWatchlisted == !assigned)
        #expect((saved.progress?.furthest ?? 0) >= 0.98)
        controller.turnOff()
    }

    @Test func courseLessonLookupTracksBookmarkChanges() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let lesson = recording("lesson", course)
        let cache = CourseLessonsLive.LookupCache()

        // Keep the course's lookup cache alive while another surface updates the controller.
        func row() throws -> CourseLessonRowModel {
            let watchlisted = cache.value(archive: [lesson], recordings: controller, courseID: 1).watchlisted
            let lessons = CourseLessonsLive.lessons(archive: [lesson], manual: [],
                values: RecordingsPresentation.WatchValues(controller.watchProgress, canEdit: controller.canEditProgress),
                isNew: { _ in false }, watchlisted: watchlisted, openingID: nil, canPlay: true)
            return CourseLessonsFormat.row(try #require(lessons.first), hueIndex: 1, calendar: .current, locale: .current)
        }

        let before = try row()
        #expect(!before.isInWatchlist && before.watchlistSymbol == "bookmark")
        controller.toggleWatchlist(lesson, courseName: "NLA")
        let saved = try row()
        #expect(saved.isInWatchlist && saved.watchlistSymbol == "bookmark.fill")
        controller.toggleWatchlist(lesson, courseName: "NLA")
        let removed = try row()
        #expect(!removed.isInWatchlist && removed.watchlistSymbol == "bookmark")
    }

    /// Explicit study choices survive a restart without waiting for any course listing.
    @Test func watchlistRestoresMetadataAndNavigationWithoutNetwork() async {
        defer { cleanUp() }
        let controller = await readyController()
        let a = recording("lesson", course)
        let b = recording("other", other)
        controller.toggleWatchlist(a, courseName: "NLA")
        controller.toggleWatchlist(b, courseName: "HPC")
        controller.selectDestination(.watchlist)
        let restored = makeController(useDefault: true)
        let calls = browser.calls
        restored.pageAppeared()
        #expect(restored.study.bookmarks.map(\.courseName) == ["NLA", "HPC"])
        #expect(restored.study.bookmarks.first?.recording == a)
        #expect(Set(restored.study.visibleBookmarks(query: "").map(\.recording.id)) == ["lesson", "other"])
        #expect(restored.study.destination == .watchlist)
        #expect(restored.listings.isEmpty)
        #expect(browser.calls == calls)
        restored.turnOff()
    }

    /// Collapse choices belong to the study owner and disappear when study data is forgotten.
    @Test func collapsedWatchlistResetsForOwnerAndForget() async {
        defer { cleanUp() }
        let controller = await readyController()
        controller.collapsedWatchlistSections.insert("course")
        world.owner = 99
        controller.webBeepAccountChanged(to: 99)
        #expect(controller.collapsedWatchlistSections.isEmpty)
        controller.collapsedWatchlistSections.insert("course")
        controller.forgetStudyData()
        #expect(controller.collapsedWatchlistSections.isEmpty)
    }

    @Test(arguments: [false, true])
    func forgettingStudyDataOnlyErasesTheCurrentAccount(disabled: Bool) async throws {
        defer { cleanUp() }
        browser.streamResults["lesson"] = [.success(stream("lesson"))]
        let controller = await readyController()
        controller.toggleWatchlist(recording("lesson"), courseName: "NLA")
        controller.play(recording("lesson"))
        await settle("lecture playing") { world.player.plays.count == 1 }
        world.player.pause(at: 1_234)
        #expect(try storedResumePoints()?.position(for: RecordingsStudyState.identity(recording("lesson"))) == 1_234)
        let material = folder.appendingPathComponent("downloaded-material.pdf")
        let materialData = Data("synthetic material".utf8)
        try materialData.write(to: material)
        let otherKey = RecordingsController.studyKey(owner: 99)
        let otherData = Data("other-account-synthetic-data".utf8)
        defaults.set(otherData, forKey: otherKey)
        if disabled { controller.setEnabled(false) }
        controller.forgetStudyData()
        await controller.settleSessionFile()
        #expect(controller.study.bookmarks.isEmpty)
        #expect(defaults.data(forKey: RecordingsController.studyKey(owner: 42)) == nil)
        #expect(defaults.data(forKey: otherKey) == otherData)
        #expect(try storedResumePoints() == nil)
        #expect(controller.isEnabled == !disabled)
        #expect(try Data(contentsOf: material) == materialData)
        world.player.pause(at: 2_000)
        #expect(try storedResumePoints() == nil)
        let reopened = makeController(useDefault: true)
        reopened.pageAppeared()
        #expect(reopened.study.bookmarks.isEmpty)
        reopened.turnOff()
    }

    @Test func forgettingStudyDataDoesNotGrantAccess() async {
        defer { cleanUp() }
        let controller = makeController(useDefault: true)
        controller.pageAppeared()
        await settle("sign in required") { controller.access == .needsSignIn(nil) }
        controller.forgetStudyData()
        #expect(controller.access == .needsSignIn(nil))
        #expect(world.browsersMade == 0)
    }

    @Test func expiredSessionIsDeletedAtStartupWithoutOpeningABrowser() async throws {
        defer { cleanUp() }
        try store.save(Data("expired synthetic session".utf8), now: Date().addingTimeInterval(-RecordingsSessionStore.maximumAge))
        let controller = makeController(useDefault: true)
        await settle("expired file removed") { !FileManager.default.fileExists(atPath: sessionFile.path) }
        await controller.settleSessionFile()
        #expect(controller.access == .needsSignIn(nil))
        #expect(world.browsersMade == 0)
        #expect(!controller.sessionDeletionFailed)
    }

    @Test func studyErasureFailureIsVisibleAcrossRelaunchAndRetryable() async {
        defer { world.historyFiles.setRemovalFailure(false); cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("old")])
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("old baseline") { controller.listing(for: course)?.recordings != nil }
        let oldDatabase = folder.appendingPathComponent(RecordingsSeenStore.fileName)
        world.historyFiles.setRemovalFailure(true)
        controller.forgetStudyData()
        await settle("erasure failure reported") { controller.studyDeletionFailed }
        #expect(FileManager.default.fileExists(atPath: oldDatabase.path))
        let reopened = makeController(useDefault: true)
        await drainTasks()
        #expect(reopened.studyDeletionFailed)
        world.historyFiles.setRemovalFailure(false)
        reopened.retryStudyDeletion()
        await settle("erasure retry completed") { !reopened.studyDeletionFailed }
        #expect(!FileManager.default.fileExists(atPath: oldDatabase.path))
        reopened.turnOff()
    }

    /// Reused recording IDs in another course or year never share bookmarked state.
    @Test func studyIdentitySeparatesCoursesYearsAndSupportsReversibleActions() async {
        defer { cleanUp() }
        let controller = await readyController()
        let a = recording("shared", course)
        let b = recording("shared", other)
        let c = recording("shared", RecmanCourseKey(courseCode: course.courseCode, academicYear: 2025)!)
        controller.toggleWatchlist(a, courseName: "NLA")
        controller.toggleWatchlist(b, courseName: "HPC")
        #expect(controller.study.contains(a) && controller.study.contains(b))
        #expect(!controller.study.contains(c))
        controller.toggleWatchlist(a, courseName: "NLA")
        #expect(!controller.study.contains(a) && controller.study.contains(b))
        controller.toggleWatchlist(a, courseName: "NLA")
        #expect(controller.study.bookmarks.count == 2)
        controller.turnOff()
    }

    // MARK: Lessons added by their Webex link

    private let manualLink = "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/0123456789abcdef0123456789abcdef/playback"
    private let manualPlayer = URL(string: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/0123456789abcdef0123456789abcdef")!

    /// A lesson added by its link is saved under the account's own key before it shows, comes
    /// back after a restart without any archive request, and is never seen by another account.
    /// Guards against a manual lesson living only in memory, or leaking across accounts.
    @Test func aManualLessonPersistsPerAccountWithoutArchiveRequests() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let calls = browser.calls
        let lesson = try controller.addManualLesson(link: "  \(manualLink) ", title: "Guest lecture", courseName: "").get()
        #expect(lesson.link == manualPlayer)
        #expect(controller.manualLessons.lessons == [lesson])
        #expect(defaults.data(forKey: RecordingsController.manualLessonsKey(owner: 42)) != nil)
        #expect(controller.study.bookmarks.isEmpty, "a manual lesson must not become a study bookmark")
        let entries = controller.study.watchlistEntries(manual: controller.manualLessons, fallbackCourseName: "Link Webex", query: "")
        #expect(entries.map(\.recording) == [lesson.recording])
        #expect(entries.first?.courseName == "Link Webex")
        #expect(controller.study.watchlistEntries(manual: controller.manualLessons, fallbackCourseName: "Link Webex", query: "guest").count == 1)
        #expect(browser.calls == calls, "adding a lesson must not reach Polimi")

        let restored = makeController(useDefault: true)
        restored.pageAppeared()
        #expect(restored.manualLessons.lessons == [lesson])
        #expect(restored.listings.isEmpty)
        restored.turnOff()

        world.owner = 99
        let otherAccount = makeController(useDefault: true)
        otherAccount.pageAppeared()
        #expect(otherAccount.manualLessons.lessons.isEmpty)
        #expect(otherAccount.addManualLesson(link: manualLink, title: "", courseName: "").isSuccess)
        #expect(defaults.data(forKey: RecordingsController.manualLessonsKey(owner: 42)) != nil)
        otherAccount.turnOff()
        controller.turnOff()
    }

    /// Lessons linked on a course's WeBeep page show while Recman has nothing for the course and
    /// hide, stored with their bookmark, once it lists recordings: not on the course page, not in
    /// the Watchlist or its count. Guards the read-time rule (`LinkedLessonVisibility`) in the
    /// controller. Mutation: read `storedManualLessons` where `manualLessons` is read.
    @Test func linkedLessonsHideWhenRecmanListsRecordingsAndStayOutOfTheWatchlist() async throws {
        defer { cleanUp() }
        world.courses = [webeepCourse(7, name: "NUMERICAL LINEAR ALGEBRA", picture: nil)]
        let controller = await readyController()
        let link = RemoteContentLink(moduleID: 1, moduleName: "Lecture 01 - October 25, 2026", sectionName: "Recordings",
                                     url: URL(string: "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/0123456789abcdef0123456789abcdef/playback")!)
        let found = WeBeepLinkedRecordings.lessons(courseID: 7, links: [link])
        controller.adoptLinkedLessons(found, coursesRead: [7])
        #expect(controller.manualLessons.recordings(courseID: 7).count == 1)
        let row = try #require(controller.manualLessons.recordings(courseID: 7).first)
        #expect(controller.setWatchlisted(.init(recording: row, courseName: "A"), true))
        #expect(controller.watchlistCount(visibleCourseIDs: [7]) == 1)

        browser.listResults["058167"] = .success([recording("a")])
        controller.refresh([course], selected: course, force: true)
        await settle("Recman's list arrived") { controller.listing(for: course)?.recordings != nil }
        #expect(controller.manualLessons.recordings(courseID: 7).isEmpty)
        #expect(controller.storedManualLessons.lessons.map(\.id) == found.map(\.id), "hidden, not deleted")
        #expect(controller.storedManualLessons.lessons.first?.isWatchlisted == true)
        #expect(controller.watchlistCount(visibleCourseIDs: [7]) == controller.study.bookmarks.count, "hidden and bookmarked: not counted")
        #expect(controller.study.watchlistEntries(manual: controller.manualLessons, visibleCourseIDs: [7], fallbackCourseName: "W", query: "")
                    .allSatisfy { !WeBeepLinkedRecordings.isLinked(id: $0.recording.id) })
        controller.turnOff()
    }

    /// At launch the only evidence that Recman has recordings is the saved summary: a course with
    /// one must not show its linked lessons before the first listing arrives. Mutation: drop the
    /// `loadWatchSummaries` call from `loadStudy`.
    @Test func linkedLessonsStayHiddenAtLaunchFromTheSavedSummary() async throws {
        defer { cleanUp() }
        world.courses = [webeepCourse(7, name: "NUMERICAL LINEAR ALGEBRA", picture: nil)]
        let first = await readyController()
        let link = RemoteContentLink(moduleID: 1, moduleName: "Lecture 01 - October 25, 2026", sectionName: "Recordings",
                                     url: URL(string: "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/0123456789abcdef0123456789abcdef/playback")!)
        first.adoptLinkedLessons(WeBeepLinkedRecordings.lessons(courseID: 7, links: [link]), coursesRead: [7])
        #expect(first.manualLessons.recordings(courseID: 7).count == 1, "no Recman data yet: the linked lesson fills in")
        browser.listResults["058167"] = .success([recording("a")])
        first.refresh([course], selected: course, force: true)
        await settle("the summary was saved") { RecordingsController.storedWatchSummaries(in: defaults, owner: 42)?[course] != nil }

        let restored = makeController(useDefault: true)
        restored.pageAppeared()
        #expect(restored.listings.isEmpty, "no listing yet")
        #expect(restored.storedManualLessons.lessons.count == 1)
        #expect(restored.manualLessons.recordings(courseID: 7).isEmpty, "hidden by the saved summary alone")
        restored.turnOff()
        first.turnOff()
    }

    /// While the Recordings switch is off a batch is dropped without writing the account's key.
    @Test func linkedBatchesAreDroppedWhileRecordingsIsOff() async {
        defer { cleanUp() }
        let controller = await readyController()
        controller.turnOff()
        let link = RemoteContentLink(moduleID: 1, moduleName: "Lecture 01 - October 25, 2026", sectionName: "Recordings",
                                     url: URL(string: "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/0123456789abcdef0123456789abcdef/playback")!)
        controller.adoptLinkedLessons(WeBeepLinkedRecordings.lessons(courseID: 7, links: [link]), coursesRead: [7])
        #expect(controller.storedManualLessons.lessons.isEmpty)
        #expect(defaults.data(forKey: RecordingsController.manualLessonsKey(owner: 42)) == nil)
    }

    /// With 2,000 linked lessons, reading `manualLessons` many times (every row of a page does)
    /// computes the visibility once; a changed input computes it again. Counts, not time.
    /// Mutation: drop the memo, or forget a `didSet` that bumps `manualInputsRevision`.
    @Test func manualLessonsAreComputedOncePerChangeOfTheirInputs() async {
        defer { cleanUp() }
        world.courses = [webeepCourse(7, name: "NUMERICAL LINEAR ALGEBRA", picture: nil)]
        let controller = await readyController()
        let found = (1...4).flatMap { courseID in
            (0..<ManualWebexLessons.maxLinkedPerCourse).flatMap { n in
                WeBeepLinkedRecordings.lessons(courseID: Int64(courseID), links: [RemoteContentLink(moduleID: Int64(n + 1), moduleName: "Lecture \(n + 1) - October 25, 2026", sectionName: "R",
                    url: URL(string: "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/\(String(format: "%032x", courseID * 10_000 + n))/playback")!)])
            }
        }
        controller.adoptLinkedLessons(found, coursesRead: [])
        #expect(controller.storedManualLessons.lessons.count == ManualWebexLessons.maxLinkedTotal)
        _ = controller.manualLessons
        let base = controller.manualLessonsComputations
        for _ in 0..<500 { _ = controller.manualLessons }
        #expect(controller.manualLessonsComputations == base, "unchanged inputs: no recomputation")
        browser.listResults["058167"] = .success([recording("a")])
        controller.refresh([course], selected: course, force: true)
        await settle("Recman's list arrived") { controller.listing(for: course)?.recordings != nil }
        _ = controller.manualLessons
        let afterListing = controller.manualLessonsComputations
        #expect(afterListing > base, "a changed listing recomputes")
        for _ in 0..<500 { _ = controller.manualLessons }
        #expect(controller.manualLessonsComputations == afterListing)
        controller.turnOff()
    }

    /// Lessons are written only for the signed-in account: with none (signed out or switched), the
    /// adoption is dropped. Mutation: skip the `studyOwner == ownerUserID()` check.
    @Test func linkedLessonsOfAnotherAccountAreDroppedWithoutAnAccount() async {
        defer { cleanUp() }
        let controller = await readyController()
        world.owner = nil
        let link = RemoteContentLink(moduleID: 1, moduleName: "Lecture 01 - October 25, 2026", sectionName: "Recordings",
                                     url: URL(string: "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/0123456789abcdef0123456789abcdef/playback")!)
        controller.adoptLinkedLessons(WeBeepLinkedRecordings.lessons(courseID: 7, links: [link]), coursesRead: [7])
        #expect(controller.storedManualLessons.lessons.isEmpty)
        #expect(defaults.data(forKey: RecordingsController.manualLessonsKey(owner: 42)) == nil)
        controller.turnOff()
    }

    /// Refused links and duplicates write nothing, and say why; without a known account nothing
    /// is written at all.
    @Test func refusedManualLessonsWriteNothing() async {
        defer { cleanUp() }
        let controller = await readyController()
        #expect(controller.addManualLesson(link: "https://example.com/video", title: "", courseName: "").failure == .invalidLink)
        #expect(defaults.data(forKey: RecordingsController.manualLessonsKey(owner: 42)) == nil)
        #expect(controller.addManualLesson(link: manualLink, title: "", courseName: "").isSuccess)
        #expect(controller.addManualLesson(link: manualPlayer.absoluteString, title: "", courseName: "").failure == .duplicate)
        #expect(controller.manualLessons.lessons.count == 1)
        controller.turnOff()

        world.owner = nil
        let signedOut = makeController(useDefault: true)
        signedOut.pageAppeared()
        #expect(signedOut.addManualLesson(link: manualLink, title: "", courseName: "").failure == .notEditable)
        signedOut.turnOff()
    }

    /// Unreadable saved lessons are reported and never overwritten: adding is refused and the
    /// original bytes stay.
    @Test func unreadableManualLessonsAreKept() async {
        defer { cleanUp() }
        let garbage = Data("not a property list".utf8)
        defaults.set(garbage, forKey: RecordingsController.manualLessonsKey(owner: 42))
        let controller = await readyController()
        controller.pageAppeared()
        #expect(controller.studyProblem != nil)
        #expect(!controller.canAddManualLesson)
        #expect(controller.addManualLesson(link: manualLink, title: "", courseName: "").failure == .notEditable)
        #expect(defaults.data(forKey: RecordingsController.manualLessonsKey(owner: 42)) == garbage)
        controller.turnOff()
    }

    /// Deleting a manual lesson forgets it (it has no course to be found in again); the bookmark
    /// toggle no longer does (#286). "Forget study data" erases manual lessons with the rest of
    /// the watchlist. Mutation: let `toggleWatchlist` delete again and the first expectation fails;
    /// and "Forget study data" erases manual lessons with the rest of the watchlist.
    @Test func removingAndForgettingManualLessons() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let first = try controller.addManualLesson(link: manualLink, title: "", courseName: "").get()
        controller.toggleWatchlist(first.recording, courseName: "")
        #expect(controller.manualLessons.lessons.count == 1, "the bookmark toggle must not delete a linked lesson")
        controller.deleteManualLesson(first.recording)
        #expect(controller.manualLessons.lessons.isEmpty)
        #expect(controller.study.bookmarks.isEmpty, "the toggle must not bookmark a manual row")
        _ = try controller.addManualLesson(link: manualLink, title: "", courseName: "").get()
        controller.forgetStudyData()
        await controller.settleSessionFile()
        #expect(controller.manualLessons.lessons.isEmpty)
        #expect(defaults.data(forKey: RecordingsController.manualLessonsKey(owner: 42)) == nil)
        controller.turnOff()
    }

    /// Play of a manual lesson goes straight to the stream of its own link; when native playback
    /// isn't available, the browser opens that link, never an archive lookup. Copy link answers
    /// from the lesson itself too. Guards the controller's `playerLink` short-circuit: without it
    /// the fallback asks the archive (`playbackURL(for:)`), which has no row for this lesson.
    @Test func aManualLessonPlaysAndFallsBackToItsOwnLink() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let lesson = try controller.addManualLesson(link: manualLink, title: "", courseName: "").get()
        browser.streamResults[lesson.id] = [.success(stream(lesson.id))]
        controller.play(lesson.recording)
        await settle("lecture playing") { world.player.plays.count == 1 }
        #expect(browser.streamCalls == ["stream \(lesson.id)"])
        world.player.pause(at: 321)
        #expect(try storedResumePoints()?.position(for: RecordingsStudyState.identity(lesson.recording)) == 321)

        controller.play(lesson.recording)
        await settle("browser fallback") { world.opened.contains(manualPlayer) }
        #expect(browser.playCalls.isEmpty, "the archive was asked for a manual lesson")
        controller.copyLink(lesson.recording)
        await settle("copied") { world.copied.contains(manualPlayer) }
        #expect(browser.playCalls.isEmpty)
        controller.turnOff()
    }

    /// The student only pastes the link: the first Play names an untitled lesson after Webex's
    /// recording and gives it its length, saved, so the row reads them from then on (also after
    /// a restart). A title the student typed stays. Guards against a lesson that stays "Webex"
    /// with no length forever, and against Webex's name overwriting the student's.
    @Test func aPlayNamesAnUntitledLessonAndGivesItsLength() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let lesson = try controller.addManualLesson(link: manualLink, title: "", courseName: "").get()
        browser.streamResults[lesson.id] = [.success(stream(lesson.id))]
        controller.play(lesson.recording)
        await settle("lecture playing") { world.player.plays.count == 1 }
        let learned = try #require(controller.manualLessons.lesson(id: lesson.id))
        #expect(learned.title == "Webex \(lesson.id)")
        #expect(learned.recording.duration == "100 min")
        #expect(RecordingsStudyState.identity(learned.recording) == RecordingsStudyState.identity(lesson.recording))
        let restored = makeController(useDefault: true)
        restored.pageAppeared()
        #expect(restored.manualLessons.lesson(id: lesson.id) == learned)
        restored.turnOff()

        let typedLink = manualLink.replacingOccurrences(of: "0123456789abcdef0123456789abcdef", with: "fedcba9876543210fedcba9876543210")
        let typed = try controller.addManualLesson(link: typedLink, title: "Guest lecture", courseName: "").get()
        browser.streamResults[typed.id] = [.success(stream(typed.id))]
        controller.play(typed.recording)
        await settle("second lecture playing") { world.player.plays.count == 2 }
        #expect(controller.manualLessons.lesson(id: typed.id)?.title == "Guest lecture")
        #expect(controller.manualLessons.lesson(id: typed.id)?.recording.minutes == 100)
        controller.turnOff()
    }

    /// A Play also saves when the recording was made (`gmtCreateTime`), so an old recording is
    /// listed on its own date and not under "This week" for being added today; the date is kept
    /// across a restart and not replaced by a later Play. Guards against the row's date staying
    /// the day it was added.
    @Test func aPlaySavesTheRecordingDateOfALinkedLesson() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let lesson = try controller.addManualLesson(link: manualLink, title: "lab1", courseName: "").get()
        let recorded = Date(timeIntervalSince1970: 1_793_717_389)
        browser.streamResults[lesson.id] = [.success(RecordingStream(url: stream(lesson.id).url, title: "x", duration: 8_402, recordedAt: recorded))]
        controller.play(lesson.recording)
        await settle("lecture playing") { world.player.plays.count == 1 }
        let learned = try #require(controller.manualLessons.lesson(id: lesson.id))
        #expect(learned.recording.recordedAt == recorded)
        #expect(learned.recording.duration == "140 min")
        #expect(learned.title == "lab1")
        let restored = makeController(useDefault: true)
        restored.pageAppeared()
        #expect(restored.manualLessons.lesson(id: lesson.id)?.recordedAt == recorded)
        restored.turnOff()
        controller.turnOff()
    }

    /// Adding a lesson by link saves it at once with its added-date, then asks Webex quietly (no
    /// sign-in, no window) for the recording's real date and length and saves them when it
    /// answers, also across a restart. Guards against an old recording sitting under "This week"
    /// until its first Play.
    @Test func addingALinkedLessonLearnsItsDateAndLengthFromWebex() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let lesson = try controller.addManualLesson(link: manualLink, title: "lab1", courseName: "").get()
        #expect(controller.manualLessons.lesson(id: lesson.id)?.recordedAt == nil, "saved at once, before Webex answered")
        let recorded = Date(timeIntervalSince1970: 1_793_717_389)
        browser.quietResults[lesson.id] = .success(RecordingStream(url: stream(lesson.id).url, title: "Webex name", duration: 8_402, recordedAt: recorded))
        await settle("details learned") { controller.manualLessons.lesson(id: lesson.id)?.recordedAt == recorded }
        let learned = try #require(controller.manualLessons.lesson(id: lesson.id))
        #expect(learned.recording.duration == "140 min")
        #expect(learned.title == "lab1")
        #expect(browser.streamCalls.isEmpty && !world.opened.contains(manualPlayer), "no Play, no window")
        let restored = makeController(useDefault: true)
        restored.pageAppeared()
        #expect(restored.manualLessons.lesson(id: lesson.id)?.recordedAt == recorded)
        restored.turnOff()
        controller.turnOff()
    }

    /// Webex not answering (no session, a request that fails) never blocks or fails the add: the
    /// lesson keeps its added-date, nothing is shown, no sign-in is asked, and the first Play
    /// still fills the date in later. Guards against an add that reports an error or a lesson
    /// lost because the details could not be fetched.
    @Test func aFailedLookupAtAddKeepsTheLessonAndLeavesItToThePlay() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let signIns = browser.calls.filter { $0 == "signIn" }.count
        let lesson = try controller.addManualLesson(link: manualLink, title: "lab1", courseName: "").get()
        browser.quietResults[lesson.id] = .failure(RecmanBrowserError.needsEmail)
        await settle("lookup made") { browser.quietCalls == ["quiet \(lesson.id)"] }
        await drainTasks()
        let kept = try #require(controller.manualLessons.lesson(id: lesson.id))
        #expect(kept.recordedAt == nil && kept.recording.recordedAt == lesson.addedAt)
        #expect(controller.openingProblem == nil && controller.studyProblem == nil)
        #expect(browser.calls.filter { $0 == "signIn" }.count == signIns, "adding never starts a sign-in")
        let recorded = Date(timeIntervalSince1970: 1_793_717_389)
        browser.streamResults[lesson.id] = [.success(RecordingStream(url: stream(lesson.id).url, title: nil, duration: 8_402, recordedAt: recorded))]
        controller.play(lesson.recording)
        await settle("lecture playing") { world.player.plays.count == 1 }
        #expect(controller.manualLessons.lesson(id: lesson.id)?.recordedAt == recorded)
        controller.turnOff()
    }

    /// An answer that arrives after the lesson was deleted, or after the WeBeep account changed,
    /// is dropped: it brings nobody's lesson back and writes nothing for the new account.
    @Test(arguments: ["delete", "account change"])
    func aLateAnswerForAnAddedLessonIsDropped(change: String) async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let lesson = try controller.addManualLesson(link: manualLink, title: "lab1", courseName: "").get()
        let gate = FakeRecmanBrowser.Gate()
        browser.quietGates[lesson.id] = gate
        browser.quietResults[lesson.id] = .success(RecordingStream(url: stream(lesson.id).url, title: nil, duration: 8_402, recordedAt: Date(timeIntervalSince1970: 1_793_717_389)))
        await settle("lookup held") { gate.isWaiting }
        if change == "delete" { controller.deleteManualLesson(lesson.recording) }
        else { world.owner = 7; controller.webBeepAccountChanged(to: 7) }
        gate.release()
        await drainTasks()
        #expect(controller.manualLessons.lesson(id: lesson.id)?.recordedAt == nil)
        if change == "delete" { #expect(controller.manualLessons.lessons.isEmpty) }
        else {
            let saved = try #require(defaults.data(forKey: RecordingsController.manualLessonsKey(owner: 42)))
            let old = try PropertyListDecoder().decode(ManualWebexLessons.self, from: saved)
            #expect(old.lesson(id: lesson.id)?.recordedAt == nil, "the old account's lesson is untouched")
            #expect(defaults.data(forKey: RecordingsController.manualLessonsKey(owner: 7)) == nil)
        }
        controller.turnOff()
    }

    /// The quiet lookup made at add never delays anything the student asks for: a Play, Copy link,
    /// Open in browser or a listing cancels it, so the serial worker is free at once (a stalled
    /// Webex would otherwise hold it for up to a minute). Guards against a Play waiting behind it.
    @Test(arguments: ["play", "copy link", "open in browser", "list"])
    func aStudentRequestCancelsTheQuietLookup(action: String) async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let lesson = try controller.addManualLesson(link: manualLink, title: "lab1", courseName: "").get()
        let gate = FakeRecmanBrowser.Gate()
        browser.quietGates[lesson.id] = gate
        await settle("lookup held") { gate.isWaiting }
        switch action {
        case "play":
            browser.streamResults[lesson.id] = [.success(stream(lesson.id))]
            controller.play(lesson.recording)
        case "copy link": controller.copyLink(lesson.recording)
        case "open in browser": controller.openInBrowser(lesson.recording)
        default:
            browser.listResults[course.courseCode] = .success([recording("a")])
            controller.refresh([course], selected: course)
        }
        await settle("lookup cancelled") { gate.cancelledWaits == 1 }
        switch action {
        case "play": await settle("lecture playing") { world.player.plays.count == 1 }
        case "copy link": await settle("copied") { world.copied.contains(manualPlayer) }
        case "open in browser": await settle("opened") { world.opened.contains(manualPlayer) }
        default: await settle("listed") { controller.listing(for: course)?.recordings != nil }
        }
        #expect(controller.manualLessons.lesson(id: lesson.id)?.recordedAt == nil, "a cancelled lookup saves nothing")
        controller.turnOff()
    }

    /// The owner changing without any reset (the history is the same, the worker is not
    /// invalidated) still drops a late answer: `applyAddedLessonDetails` checks the owner itself.
    /// Guards that check, which the account-change case above never reaches (it cancels the worker).
    @Test func aLateAnswerAfterASilentOwnerChangeIsDropped() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let lesson = try controller.addManualLesson(link: manualLink, title: "lab1", courseName: "").get()
        let gate = FakeRecmanBrowser.Gate()
        browser.quietGates[lesson.id] = gate
        browser.quietResults[lesson.id] = .success(RecordingStream(url: stream(lesson.id).url, title: nil, duration: 8_402, recordedAt: Date(timeIntervalSince1970: 1_793_717_389)))
        await settle("lookup held") { gate.isWaiting }
        world.owner = 7
        gate.release()
        await drainTasks()
        #expect(controller.manualLessons.lesson(id: lesson.id)?.recordedAt == nil)
        let saved = try #require(defaults.data(forKey: RecordingsController.manualLessonsKey(owner: 42)))
        #expect(try PropertyListDecoder().decode(ManualWebexLessons.self, from: saved).lesson(id: lesson.id)?.recordedAt == nil)
        controller.turnOff()
    }

    /// When Webex's answer has no usable length (a changed answer: it was once read in the wrong
    /// unit and every real length was dropped), the player's own length at the first checkpoint
    /// is saved, so a played lesson never stays without one. A length already known is kept.
    @Test func aLinkedLessonWithoutALengthTakesItFromThePlayer() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let lesson = try controller.addManualLesson(link: manualLink, title: "lab1", courseName: "").get()
        browser.streamResults[lesson.id] = [.success(RecordingStream(url: stream(lesson.id).url, title: nil, duration: nil))]
        controller.play(lesson.recording)
        await settle("lecture playing") { world.player.plays.count == 1 }
        #expect(controller.manualLessons.lesson(id: lesson.id)?.durationSeconds == nil)
        world.player.pause(at: 3_900)
        let learned = try #require(controller.manualLessons.lesson(id: lesson.id))
        #expect(learned.durationSeconds == 6_000)
        #expect(learned.recording.duration == "100 min")
        #expect(learned.progress != nil, "the checkpoint's own progress must still be saved")
        controller.turnOff()
    }


    // MARK: Enhanced audio

    private let fakeFFmpegPath = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")

    private func playing(_ controller: RecordingsController, _ id: String) async -> RecmanRecording {
        let lecture = recording(id)
        browser.streamResults[lecture.id] = [.success(stream(lecture.id))]
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        return lecture
    }

    /// The main path: "Audio migliorato" starts a live filter on the lecture's own stream with
    /// the ffmpeg found, and the player switches to the filter's local address at the same
    /// position, still playing, the same lecture (resume point and watch session continue);
    /// turned off, the filter stops and the player is back on Webex's stream where the student
    /// was, paused if they had paused. Guards against a filter fed the wrong address, a switch
    /// that restarts the lecture or resumes a paused one, a filter left running after "off",
    /// and a new stream asked of Webex for a mere switch.
    @Test func theSwitchFiltersLiveAtTheSamePosition() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        #expect(world.player.audioState == .off(preferred: .isolated))
        #expect(world.liveSessions.isEmpty, "a filter started before the student asked")

        world.player.move(to: 1_234)
        world.player.chooseAudio(.use(.isolated))
        let session = try #require(world.liveSessions.last)
        #expect(world.liveSessions.count == 1)
        #expect(session.stream == stream(lecture.id).url)
        #expect(session.ffmpeg == fakeFFmpegPath)
        let filtered = try world.player.play(world.player.plays.count - 1)
        #expect(filtered.url == FakeLiveAudio.address)
        #expect(filtered.startAt == 1_234)
        #expect(filtered.recordingID == lecture.id)
        #expect(world.player.audioState == .on(.isolated))
        #expect(world.player.isPlaying)
        #expect(defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        #expect(try storedResumePoints()?.position(for: RecordingsStudyState.identity(lecture)) == 1_234)

        world.player.pause(at: 2_000)
        world.player.chooseAudio(.use(nil))
        #expect(session.isStopped, "the filter kept running after it was turned off")
        let back = try world.player.play(world.player.plays.count - 1)
        #expect(back.url == stream(lecture.id).url)
        #expect(back.startAt == 2_000)
        #expect(world.player.audioState == .off(preferred: .isolated))
        #expect(!world.player.isPlaying, "a paused lecture started playing when the audio changed")
        #expect(!defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        #expect(browser.streamCalls == ["stream \(lecture.id)"], "switching asked Webex for a new stream")

        // The same choice twice does nothing: no second filter, no replay.
        let plays = world.player.plays.count
        world.player.chooseAudio(.use(nil))
        #expect(world.player.plays.count == plays)
        controller.turnOff()
    }

    /// Waits for a Play started with enhanced audio on to have switched to the filter (the fake
    /// filter is ready at once), the state most filter tests start from.
    private func settleOnTheFilter() async {
        await settle("switched to the filter") { world.player.plays.last?.url == FakeLiveAudio.address }
    }

    /// Plays `id` with "Audio migliorato" left on and the filter held before its first segment:
    /// the lecture is on Webex's own stream, the filter session exists and waits.
    private func playingWithFilterHeld(_ controller: RecordingsController, _ id: String) async throws -> (RecmanRecording, FakeLiveAudio) {
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        let lecture = recording(id)
        browser.streamResults[lecture.id] = [.success(stream(lecture.id))]
        world.holdLivePrepare = true
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        let session = try #require(world.liveSessions.last)
        await settle("the filter asked to prepare") { !session.prepareCalls.isEmpty }
        return (lecture, session)
    }

    /// A Play with enhanced audio on starts on Webex's own stream at once (not on the filter's
    /// address, which waits for its first segment) and switches to the filter, at the position
    /// the lecture has reached, once the filter has made it. Guards against a Play that waits
    /// for the filter again, and a switch that restarts the lecture or never happens.
    @Test func aPlayStartsOnTheOriginalAndSwitchesWhenTheFilterIsReady() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let (lecture, session) = try await playingWithFilterHeld(controller, "audio")
        #expect(world.player.plays.last?.url == stream(lecture.id).url, "the Play waited for the filter")
        #expect(world.player.audioState == .on(.isolated), "the selector doesn't show what was asked for")
        #expect(session.stream == stream(lecture.id).url)
        let plays = world.player.plays.count

        world.player.move(to: 42)
        session.releasePrepare()
        await settle("switched to the filter") { world.player.plays.last?.url == FakeLiveAudio.address }
        #expect(world.player.plays.count == plays + 1)
        #expect(world.player.plays.last?.startAt == 42)
        #expect(world.player.plays.last?.recordingID == lecture.id)
        #expect(world.player.isPlaying)
        #expect(world.player.audioState == .on(.isolated))
        #expect(!session.isStopped)
        #expect(browser.streamCalls == ["stream \(lecture.id)"], "the switch asked Webex for a new stream")
        controller.turnOff()
    }

    /// A lecture paused when the filter is ready switches silently and stays paused.
    @Test func aPausedLectureSwitchesAndStaysPaused() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let (_, session) = try await playingWithFilterHeld(controller, "audio")
        world.player.pause(at: 77)
        session.releasePrepare()
        await settle("switched to the filter") { world.player.plays.last?.url == FakeLiveAudio.address }
        #expect(world.player.plays.last?.startAt == 77)
        #expect(!world.player.isPlaying, "a paused lecture started playing at the switch")
        controller.turnOff()
    }

    /// The student seeks while the filter works on the old position: the filter is asked again
    /// for the new one, and the switch lands there, not at the old position.
    @Test func aSeekBeforeTheSwitchRetargetsTheFilter() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let (_, session) = try await playingWithFilterHeld(controller, "audio")
        world.player.move(to: 600)
        session.prepareSpans = [0...30]
        session.prepareSpan = 570...630
        session.releasePrepare()
        await settle("asked again for the new position") { session.prepareCalls.count == 2 }
        #expect(session.prepareCalls.last?.position == 600)
        await settle("switched to the filter") { world.player.plays.last?.url == FakeLiveAudio.address }
        #expect(world.player.plays.last?.startAt == 600)
        controller.turnOff()
    }

    /// Enhanced audio turned off before the switch: the filter stops, nothing switches, the
    /// lecture is not reloaded.
    @Test func turningOffBeforeTheSwitchCancelsIt() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let (lecture, session) = try await playingWithFilterHeld(controller, "audio")
        let plays = world.player.plays.count
        world.player.chooseAudio(.use(nil))
        #expect(session.isStopped)
        #expect(world.player.audioState == .off(preferred: .isolated))
        #expect(!defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        session.releasePrepare()
        await drainTasks()
        #expect(world.player.plays.count == plays, "the lecture was reloaded or switched late")
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        controller.turnOff()
    }

    /// Another lecture played before the switch: the first filter is stopped and its late
    /// answer never switches the new lecture.
    @Test func aNewLectureBeforeTheSwitchNeverSwitchesLate() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let (_, first) = try await playingWithFilterHeld(controller, "audio")
        let (other, second) = try await playingWithFilterHeld(controller, "other")
        #expect(first.isStopped)
        let plays = world.player.plays.count
        first.releasePrepare()
        await drainTasks()
        #expect(world.player.plays.count == plays, "the first lecture's filter switched late")
        #expect(world.player.plays.last?.url == stream(other.id).url)
        second.releasePrepare()
        await settle("the new lecture switched") { world.player.plays.last?.url == FakeLiveAudio.address }
        #expect(world.player.plays.last?.recordingID == other.id)
        controller.turnOff()
    }

    /// The filter failing before the switch leaves the lecture on Webex's audio, with no
    /// reload and no recovery; its own failure is marked for the lecture, a passing network
    /// one is not.
    @Test(arguments: [LiveAudioFailure.unavailable, .network])
    func aFilterFailingBeforeTheSwitchLeavesTheOriginal(failure: LiveAudioFailure) async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let (lecture, session) = try await playingWithFilterHeld(controller, "audio")
        let plays = world.player.plays.count
        session.onFailure(failure)
        session.prepareError = URLError(failure == .network ? .timedOut : .badServerResponse)
        session.releasePrepare()
        await settle("the filter stopped") { session.isStopped }
        await drainTasks()
        #expect(world.player.plays.count == plays)
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        if case .failed = world.player.audioState { #expect(failure == .unavailable) } else { #expect(failure == .network) }
        #expect(world.opened.isEmpty, "the browser opened")
        controller.turnOff()
    }

    /// The kind the student left on decides what a Play starts: the bool alone (what the switch
    /// stored before there was a choice) starts `.isolated`; with the kind key set to
    /// `levelled`, `.levelled`; an unrecognised value falls back to `.isolated`. Guards against
    /// a Play that ignores the stored kind, and a student who had the switch on hearing a
    /// different filter after updating.
    @Test(arguments: [(String?.none, AudioEnhancementKind.isolated), ("levelled", .levelled), ("isolated", .isolated), ("garbage", .isolated)])
    func aPlayStartsTheStoredKind(stored: String?, expected: AudioEnhancementKind) async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        if let stored { defaults.set(stored, forKey: RecordingsController.enhancedAudioKindKey) }
        let controller = await readyController()
        _ = await playing(controller, "audio")
        #expect(world.liveSessions.last?.kind == expected)
        #expect(world.player.audioState == .on(expected))
        controller.turnOff()
    }

    /// Choosing a kind from Off stores both keys and starts that kind; "Spento" stores the
    /// bool false and keeps the kind key, so the selector's kinds and a later Play bring back
    /// the last kind used. Guards against "Spento" forgetting the kind (the switch would turn
    /// on the wrong filter) and a kind choice that does not turn the preference on.
    @Test func theKindChosenIsKeptAcrossOff() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        _ = await playing(controller, "audio")
        world.player.chooseAudio(.use(.levelled))
        #expect(world.liveSessions.last?.kind == .levelled)
        #expect(defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == "levelled")

        world.player.chooseAudio(.use(nil))
        #expect(!defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == "levelled", "Spento forgot the last kind")
        #expect(world.player.audioState == .off(preferred: .levelled))

        // The title-bar selector's Levelled voice segment: what its action in this state is.
        let asked = try #require(RecordingPlayerPolicy.audioSelector(world.player.audioState)?.segments[1].action)
        world.player.chooseAudio(asked)
        #expect(world.liveSessions.last?.kind == .levelled)
        #expect(world.liveSessions.count == 2)
        #expect(world.player.audioState == .on(.levelled))
        controller.turnOff()
    }

    /// Switching kinds mid-lecture starts a new session of the new kind from the same position
    /// (the old one stopped), keeps a paused lecture paused and the same lecture, and choosing
    /// the kind already playing starts nothing. Guards against a switch that restarts the
    /// lecture, resumes a paused one, leaves two filters running, or replays for no change.
    @Test func switchingKindsKeepsThePositionAndThePause() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let isolated = try #require(world.liveSessions.last)

        world.player.pause(at: 777)
        world.player.chooseAudio(.use(.levelled))
        let levelled = try #require(world.liveSessions.last)
        #expect(levelled !== isolated)
        #expect(levelled.kind == .levelled)
        #expect(isolated.isStopped, "the old kind kept running")
        #expect(levelled.stream == stream(lecture.id).url, "the new filter reads the lecture's own stream")
        let switched = try world.player.play(world.player.plays.count - 1)
        #expect(switched.url == FakeLiveAudio.address)
        #expect(switched.startAt == 777)
        #expect(switched.recordingID == lecture.id)
        #expect(!world.player.isPlaying, "a paused lecture started playing")
        #expect(world.player.audioState == .on(.levelled))
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == "levelled")
        #expect(browser.streamCalls == ["stream \(lecture.id)"], "switching asked Webex for a new stream")

        let plays = world.player.plays.count, sessions = world.liveSessions.count
        world.player.chooseAudio(.use(.levelled))
        #expect(world.player.plays.count == plays)
        #expect(world.liveSessions.count == sessions, "the kind already playing started a session")
        controller.turnOff()
    }

    /// A kind that cannot start while another was playing: the old session is already stopped,
    /// so the lecture goes back to Webex's stream at the same position (paused stays paused),
    /// the state says it failed, and the preferences stay as they were. Guards against the
    /// player left on the dead local address of the stopped session.
    @Test func aKindThatCannotStartFallsBackToTheStreamAtTheSamePosition() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let isolated = try #require(world.liveSessions.last)
        world.player.pause(at: 640)
        world.liveSessionFails = true
        world.player.chooseAudio(.use(.levelled))
        #expect(isolated.isStopped)
        let back = try world.player.play(world.player.plays.count - 1)
        #expect(back.url == stream(lecture.id).url, "the player stayed on the dead local address")
        #expect(back.startAt == 640)
        #expect(!world.player.isPlaying)
        #expect({ if case .failed = world.player.audioState { true } else { false } }(), "\(String(describing: world.player.audioState))")
        #expect(defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey), "the preference changed for a start that failed")
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == "isolated")

        // From the stream, choosing "Spento" again or the kind that works recovers normally.
        world.liveSessionFails = false
        world.player.chooseAudio(.use(.levelled))
        #expect(world.liveSessions.last?.kind == .levelled)
        #expect(world.player.audioState == .on(.levelled))
        controller.turnOff()
    }

    /// The player failing mid-lecture with the filter of a kind the student chose, and a
    /// recovery that rebuilds the filter from a fresh stream, restarts with the stored kind.
    /// Guards against a recovery that falls back to `.isolated` whatever was chosen.
    @Test func aRecoveryRestartsTheStoredKind() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.levelled))
        let session = try #require(world.liveSessions.last)
        let fresh = RecordingStream(url: URL(string: "https://media.example.test/fresh/\(lecture.id).m3u8")!, title: nil, duration: nil)
        browser.streamResults[lecture.id] = [.success(fresh)]
        session.onFailure(.streamRefused)
        world.player.failDuringPlayback(at: 900)
        await settle("recovered") { world.liveSessions.count == 2 }
        #expect(world.liveSessions.last?.kind == .levelled)
        #expect(world.liveSessions.last?.stream == fresh.url)
        #expect(world.player.audioState == .on(.levelled))
        controller.turnOff()
    }

    /// Left on, enhanced audio is what every later Play starts on, each lecture with its own
    /// new filter (the previous one stopped); turned off, the next Play is Webex's stream with no
    /// filter at all. Guards against a preference that isn't kept, a filter of the previous
    /// lecture left running, and a filter started while the student has it off.
    @Test func aLaterPlayStartsFilteredWhenLeftOn() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        _ = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let first = try #require(world.liveSessions.last)

        let other = await playing(controller, "other")
        // The new lecture starts on Webex's own audio and switches once its filter is ready.
        await settleOnTheFilter()
        #expect(first.isStopped, "the previous lecture's filter outlived it")
        let second = try #require(world.liveSessions.last)
        #expect(world.liveSessions.count == 2)
        #expect(second.stream == stream(other.id).url)
        #expect(world.player.plays.last?.url == FakeLiveAudio.address)
        #expect(world.player.audioState == .on(.isolated))

        world.player.chooseAudio(.use(nil))
        #expect(second.isStopped)
        let again = await playing(controller, "audio")
        #expect(world.liveSessions.count == 2, "a filter started with enhanced audio off")
        #expect(world.player.plays.last?.url == stream(again.id).url)
        #expect(world.player.audioState == .off(preferred: .isolated))
        controller.turnOff()
    }

    /// The filter failing on its own (not Webex's layout, ffmpeg failing) mid-lecture: the
    /// lecture goes on from Webex's stream at the same place, with no recovery (no new stream
    /// asked of the archive), and the menu says it didn't work; a later Play of that lecture
    /// doesn't try the filter again, though the preference stays on; choosing it again does.
    /// Guards against a failing filter replayed in a loop and a recovery spent on it.
    @Test func aFailingFilterFallsBackToTheStreamWithoutALoop() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let session = try #require(world.liveSessions.last)
        let plays = world.player.plays.count

        session.onFailure(.unavailable)
        world.player.failDuringPlayback(at: 600)
        #expect(session.isStopped)
        #expect(world.player.plays.count == plays + 1)
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        #expect(world.player.plays.last?.startAt == 600)
        guard case .failed(let message, _) = world.player.audioState else {
            Issue.record("the menu doesn't say the filter failed: \(String(describing: world.player.audioState))")
            return
        }
        #expect(message.text.contains("audio originale"))
        await drainTasks()
        #expect(browser.streamCalls == ["stream \(lecture.id)"], "the filter's failure used a recovery")
        #expect(world.player.problems.isEmpty)

        _ = await playing(controller, "other")
        _ = await playing(controller, lecture.id)
        #expect(world.player.plays.last?.url == stream(lecture.id).url, "the failed filter was tried again on its own")
        #expect(defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        let sessions = world.liveSessions.count
        world.player.chooseAudio(.use(.isolated))
        #expect(world.liveSessions.count == sessions + 1)
        #expect(world.player.audioState == .on(.isolated))
        controller.turnOff()
    }

    /// A mode that started and then failed on its lecture: from `.isolated` to `.levelled`, the
    /// new session reports `.unavailable` and the player fails. The mode is saved the moment its
    /// session started (as the old switch was), so the key says `levelled`; the menu checks
    /// "Spento" and gives the reason; the next lecture starts a `.levelled` session again. This
    /// is the case that `docs/sync-behavior` separates from a mode that cannot even start (the
    /// choice then does not change). Guards against a failure after the start that quietly
    /// restores the previous mode in the preferences, and a next lecture that forgets the choice.
    @Test func aModeThatStartsThenFailsStaysSavedAndIsTriedOnTheNextLecture() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        world.player.chooseAudio(.use(.levelled))
        let session = try #require(world.liveSessions.last)
        #expect(session.kind == .levelled)

        session.onFailure(.unavailable)
        world.player.failDuringPlayback(at: 300)
        #expect(session.isStopped)
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == "levelled")
        #expect(defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        guard case .failed(let message, let preferred) = world.player.audioState else {
            Issue.record("the selector doesn't say it failed: \(String(describing: world.player.audioState))")
            return
        }
        #expect(preferred == .levelled)
        let selector = try #require(RecordingPlayerPolicy.audioSelector(world.player.audioState))
        #expect(selector.selected == 0, "Spento is not the one selected")
        #expect(selector.segments[1...].allSatisfy { $0.toolTip.contains(message.text) })
        await drainTasks()

        let sessions = world.liveSessions.count
        _ = await playing(controller, "other")
        #expect(world.liveSessions.count == sessions + 1, "the next lecture did not try the saved mode")
        #expect(world.liveSessions.last?.kind == .levelled)
        controller.turnOff()
        await drainTasks()
    }

    /// The filter failing before the lecture ever played (the window closes itself): the lecture
    /// opens again on Webex's stream from where it was going to start, not from the beginning.
    @Test func aFilterFailingBeforeReadyPlaysTheStreamFromTheSameStart() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        let controller = await readyController()
        let lecture = recording("audio")
        browser.streamResults[lecture.id] = [.success(stream(lecture.id))]
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        await settleOnTheFilter()
        let start = world.player.plays.last?.startAt
        world.liveSessions.last?.onFailure(.unavailable)
        world.player.failBeforeReady()
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        #expect(world.player.plays.last?.startAt == start)
        #expect(world.player.isOpen)
        controller.turnOff()
    }

    /// Webex refusing the filter's address mid-lecture (it expired), or Webex or the connection
    /// failing for now, is the usual recovery: a fresh stream from the archive, filtered anew
    /// since the student left it on; the menu shows no failure. A refusal stays the reason
    /// whatever the filter reports after it (the address is dead either way). Guards against a
    /// Wi-Fi drop or an expiry taken for a broken filter, which turned enhanced audio off for
    /// the lecture with a wrong message (found in review).
    @Test(arguments: [[LiveAudioFailure.streamRefused], [.network], [.streamRefused, .unavailable], [.unavailable, .network]])
    func aPassingOrExpiredStreamIsRecoveredAndFilteredAgain(reports: [LiveAudioFailure]) async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let session = try #require(world.liveSessions.last)
        let fresh = RecordingStream(url: URL(string: "https://media.example.test/fresh/\(lecture.id).m3u8")!, title: nil, duration: nil)
        browser.streamResults[lecture.id] = [.success(fresh)]

        for report in reports { session.onFailure(report) }
        world.player.failDuringPlayback(at: 900)
        // The fresh stream starts on the original audio and switches to the filter once its
        // segment is ready: wait for that switch, not just for the new session.
        await settle("recovered") { world.liveSessions.count == 2 && world.player.plays.last?.url == FakeLiveAudio.address }
        #expect(session.isStopped)
        #expect(world.liveSessions.last?.stream == fresh.url)
        #expect(world.player.plays.last?.url == FakeLiveAudio.address)
        #expect(world.player.plays.last?.startAt == 900)
        #expect(world.player.audioState == .on(.isolated))
        #expect(browser.streamCalls.count == 2)
        controller.turnOff()
    }

    /// Webex or the connection failing before the lecture was ever ready, or AVPlayer giving
    /// up with nothing reported (or after a success cleared an earlier report): it opens on
    /// Webex's stream from the same start, enhanced audio isn't marked as failed, no browser
    /// opens, and the next Play filters again. Guards against a passing network error, or a
    /// slow fetch the filter isn't to blame for, turning the filter off for the lecture or
    /// sending the student to the browser (found in review).
    @Test(arguments: [[LiveAudioFailure?.some(.network)], [], [.unavailable, nil]])
    func aPassingFailureBeforeReadyKeepsEnhancedAudio(reports: [LiveAudioFailure?]) async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        let controller = await readyController()
        let lecture = recording("audio")
        browser.streamResults[lecture.id] = [.success(stream(lecture.id)), .success(stream(lecture.id))]
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        await settleOnTheFilter()
        let start = world.player.plays.last?.startAt
        for report in reports { world.liveSessions.last?.onFailure(report) }
        world.player.failBeforeReady()
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        #expect(world.player.plays.last?.startAt == start)
        #expect(world.player.audioState == .off(preferred: .isolated), "marked as failed: \(String(describing: world.player.audioState))")
        await drainTasks()
        #expect(world.opened.isEmpty, "the browser opened")
        let sessions = world.liveSessions.count
        _ = await playing(controller, "other")
        _ = await playing(controller, lecture.id)
        #expect(world.liveSessions.count == sessions + 2, "the next Play didn't filter")
        controller.turnOff()
    }

    /// Webex refusing the filter's address before the lecture was ever ready (it expired) takes
    /// the usual path for a lecture that never opened, the browser, rather than Webex's stream,
    /// which is the same dead address; enhanced audio isn't marked as failed. Guards against a
    /// replay of the refused address failing again in front of the student (found in review).
    @Test func aRefusalBeforeReadyTakesTheUsualPath() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        let controller = await readyController()
        let lecture = recording("audio")
        browser.streamResults[lecture.id] = [.success(stream(lecture.id))]
        browser.playbackResults[lecture.id] = .success(playerLink(lecture.id))
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        await settleOnTheFilter()
        let plays = world.player.plays.count
        let session = try #require(world.liveSessions.last)
        session.onFailure(.streamRefused)
        world.player.failBeforeReady()
        #expect(session.isStopped)
        await settle("the browser opened") { world.opened == [playerLink(lecture.id)] }
        #expect(world.player.plays.count == plays, "the refused address was played again")
        #expect({ if case .failed = world.player.audioState { false } else { true } }(), "marked as failed")
        controller.turnOff()
    }

    /// AVPlayer giving up mid-lecture with nothing reported, or after a success cleared an
    /// earlier report: the lecture goes on from Webex's stream at the same place, with no
    /// recovery and no failure shown, and the next Play filters again. Guards against a stale
    /// network error sending a later, unrelated failure into a recovery, and a failure the
    /// filter isn't known to cause turning it off for the lecture (found in review).
    @Test(arguments: [[LiveAudioFailure?](), [.network, nil], [.unavailable, nil], [.streamRefused, nil]])
    func anUnexplainedFailureMidLectureKeepsEnhancedAudio(reports: [LiveAudioFailure?]) async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let session = try #require(world.liveSessions.last)
        for report in reports { session.onFailure(report) }
        world.player.failDuringPlayback(at: 900)
        #expect(session.isStopped)
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        #expect(world.player.plays.last?.startAt == 900)
        #expect({ if case .failed = world.player.audioState { false } else { true } }(), "marked as failed")
        await drainTasks()
        #expect(browser.streamCalls == ["stream \(lecture.id)"], "a recovery was used")
        #expect(world.opened.isEmpty)
        let sessions = world.liveSessions.count
        browser.streamResults[lecture.id] = [.success(stream(lecture.id))]
        _ = await playing(controller, "other")
        _ = await playing(controller, lecture.id)
        #expect(world.liveSessions.count == sessions + 2, "the next Play didn't filter")
        controller.turnOff()
    }

    /// Closing the window while the lecture is still loading stops the filter: the real player
    /// sends no `.closed` checkpoint then, only `onClose`. Guards against the local server,
    /// ffmpeg runs and files outliving a window closed during the first second (found in
    /// review).
    @Test func closingBeforeReadyStopsTheFilter() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        let controller = await readyController()
        world.player.isReady = false
        let lecture = recording("audio")
        browser.streamResults[lecture.id] = [.success(stream(lecture.id))]
        controller.play(lecture)
        await settle("lecture playing") { world.player.plays.last?.recordingID == lecture.id }
        let session = try #require(world.liveSessions.last)
        world.player.close()
        #expect(session.isStopped, "the filter outlived a window closed before ready")
        controller.turnOff()
    }

    /// Where the filter failed is forgotten with the account: after another account and back,
    /// the same lecture filters again. An enhancer is never created just to forget: "forget
    /// study data" and turning off without a lecture played create none. Guards against
    /// failures outliving an account change (the spec promises they go), and the legacy
    /// cleanup started by a turn-off that never needed enhanced audio (found in review).
    @Test func failuresGoWithTheAccountAndNoEnhancerIsMadeToForget() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        browser.streamResults["audio"] = [.success(stream("audio")), .success(stream("audio"))]
        let controller = await readyController()
        controller.forgetStudyData()
        #expect(world.enhancersMade == 0)
        controller.play(recording("audio"))
        await settle("filtered") { world.liveSessions.count == 1 }
        await settleOnTheFilter()
        world.liveSessions.last?.onFailure(.unavailable)
        world.player.failDuringPlayback(at: 60)
        #expect({ if case .failed = world.player.audioState { true } else { false } }())

        world.owner = 9
        controller.webBeepAccountChanged(to: 9)
        world.owner = 42
        controller.webBeepAccountChanged(to: 42)
        controller.signIn()
        await settle("signed in again") { controller.access == .ready }
        controller.play(recording("audio"))
        await settle("playing again") { world.player.plays.last?.recordingID == "audio" && world.player.isOpen }
        #expect(world.liveSessions.count == 2, "the failure outlived the account change")
        controller.turnOff()
    }

    /// A filter that can't start (no local port): the lecture stays on its stream, nothing
    /// replays, and the menu says enhanced audio didn't work.
    @Test func aFilterThatCantStartLeavesTheStreamPlaying() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        world.liveSessionFails = true
        let controller = await readyController()
        _ = await playing(controller, "audio")
        let plays = world.player.plays.count
        world.player.chooseAudio(.use(.isolated))
        #expect(world.player.plays.count == plays)
        #expect({ if case .failed = world.player.audioState { true } else { false } }())
        #expect(!defaults.bool(forKey: RecordingsController.prefersEnhancedAudioKey))
        #expect(defaults.string(forKey: RecordingsController.enhancedAudioKindKey) == nil, "a kind that never started was remembered")
        controller.turnOff()
    }

    /// Without ffmpeg the menu says how to get it, choosing it starts nothing, and a preference
    /// left on plays the stream.
    @Test func withoutFFmpegTheMenuSaysHowToGetIt() async {
        defer { cleanUp() }
        defaults.set(true, forKey: RecordingsController.prefersEnhancedAudioKey)
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        #expect(world.player.plays.last?.url == stream(lecture.id).url)
        #expect(world.player.audioState == .needsFFmpeg)
        world.player.chooseAudio(.use(.isolated))
        await drainTasks()
        #expect(world.player.audioState == .needsFFmpeg)
        #expect(world.liveSessions.isEmpty)
        controller.turnOff()
    }

    /// Closing the window, "forget study data" and turning Recordings off stop the filter:
    /// nothing keeps fetching or running for a lecture no one is listening to, or for an account
    /// whose data is gone.
    @Test func theFilterEndsWithTheLectureAndTheAccount() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        _ = await playing(controller, "audio")
        world.player.chooseAudio(.use(.isolated))
        let closed = try #require(world.liveSessions.last)
        world.player.close()
        #expect(closed.isStopped, "the filter outlived the window")

        _ = await playing(controller, "second")
        let forgotten = try #require(world.liveSessions.last)
        #expect(forgotten !== closed)
        controller.forgetStudyData()
        #expect(forgotten.isStopped, "the filter outlived forget study data")

        _ = await playing(controller, "third")
        let switched = try #require(world.liveSessions.last)
        #expect(switched !== forgotten)
        controller.turnOff()
        #expect(switched.isStopped, "the filter outlived the feature being turned off")
    }

    /// A choice made in the menu of a lecture no longer on screen does nothing: the menu of the
    /// new lecture is not the old one's.
    @Test func aStaleAudioChoiceIsIgnored() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let first = await playing(controller, "first")
        _ = await playing(controller, "second")
        let plays = world.player.plays.count
        world.player.onAudioAction?(first.id, .use(.isolated))
        await drainTasks()
        #expect(world.liveSessions.isEmpty)
        #expect(world.player.plays.count == plays)
        controller.turnOff()
    }

    /// A failure reported by a filter already replaced (a late report from the previous
    /// lecture's) isn't taken for the current one's: an expiry of the new stream still recovers.
    @Test func aStaleFilterReportIsIgnored() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        _ = await playing(controller, "first")
        world.player.chooseAudio(.use(.isolated))
        let old = try #require(world.liveSessions.last)
        let second = await playing(controller, "second")
        // The second lecture starts on Webex's own audio; its filter session exists only once it
        // switches. Taking `liveSessions.last` earlier would pick the first lecture's session.
        await settleOnTheFilter()
        let current = try #require(world.liveSessions.last)
        #expect(current !== old)
        old.onFailure(.unavailable)
        current.onFailure(.streamRefused)
        browser.streamResults[second.id] = [.success(stream(second.id))]
        world.player.failDuringPlayback(at: 300)
        await settle("recovered") { world.liveSessions.count == 3 && world.player.plays.last?.url == FakeLiveAudio.address }
        #expect(world.player.audioState == .on(.isolated))
        controller.turnOff()
    }

    /// Reading novelties, copying and playing never add or remove personal bookmarks.
    @Test func playbackCopyAndBaselineNeverChangeBookmarks() async {
        defer { cleanUp() }
        let controller = await readyController()
        let a = recording("lecture")
        browser.listResults[course.courseCode] = .success([a])
        browser.playbackResults[a.id] = .success(URL(string: "https://politecnicomilano.webex.com/ldr.php?RCID=lecture")!)
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("course loaded") { controller.listing(for: course)?.recordings != nil }
        controller.toggleWatchlist(a, courseName: "NLA")
        controller.markSeen(course)
        controller.copyLink(a)
        await settle("copied") { !world.copied.isEmpty }
        controller.play(a)
        await settle("played") { !world.opened.isEmpty }
        #expect(controller.study.contains(a))
        #expect(controller.study.bookmarks.count == 1)
        controller.turnOff()
    }

    /// A different account loads its own choices even if there is no saved browser-session owner.
    @Test func studyAccountChangesNeverLeakAndReturnRestoresChoices() async {
        defer { cleanUp() }
        let controller = makeController(useDefault: true)
        controller.pageAppeared()
        let a = recording("private")
        controller.toggleWatchlist(a, courseName: "NLA")
        let b = recording("other-account")
        world.owner = 99
        controller.webBeepAccountChanged(to: 99)
        #expect(controller.study.bookmarks.isEmpty)
        controller.toggleWatchlist(b, courseName: "HPC")
        world.owner = 42
        controller.webBeepAccountChanged(to: 42)
        #expect(controller.study.contains(a))
        #expect(!controller.study.contains(b))
        world.owner = 99
        controller.webBeepAccountChanged(to: 99)
        #expect(controller.study.contains(b))
        #expect(!controller.study.contains(a))
        controller.turnOff()
    }

    /// Disabling or renewing browser credentials must not erase the personal study queue.
    @Test func disablingAndFailedSignInPreserveStudyChoices() async {
        defer { cleanUp() }
        let controller = await readyController()
        let a = recording("keep")
        controller.toggleWatchlist(a, courseName: "NLA")
        controller.turnOff()
        #expect(controller.study.bookmarks.isEmpty)
        browser.signInError = RecmanBrowserError.unavailable
        controller.setEnabled(true)
        await settle("sign-in failed") { controller.access == .needsSignIn(.unavailable) }
        controller.pageAppeared()
        #expect(controller.study.contains(a))
        #expect(controller.studyProblem == nil)
        controller.turnOff()
    }

    /// Bad saved data is reported and preserved rather than overwritten by an empty watchlist.
    @Test func unreadableStudyPreservesOriginalAndRejectsEdits() {
        defer { cleanUp() }
        let key = RecordingsController.studyKey(owner: 42)
        let original = Data("not a plist".utf8)
        defaults.set(original, forKey: key)
        let controller = makeController(useDefault: true)
        controller.pageAppeared()
        #expect(controller.studyProblem != nil)
        #expect(!controller.canEditStudy)
        controller.toggleWatchlist(recording("lost"), courseName: "NLA")
        controller.selectDestination(.course(17))
        #expect(controller.study.destination == .course(17))
        #expect(defaults.data(forKey: key) == original)
        controller.turnOff()
    }

    /// Only successful listings update snapshots or availability; failures/cancellation cannot drop a bookmark.
    @Test func refreshUpdatesBookmarksAndMarksMissingWithoutDeleting() async {
        defer { cleanUp() }
        let controller = await readyController()
        let a = recording("keep")
        controller.toggleWatchlist(a, courseName: "NLA")
        controller.pageAppeared()
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.unavailable)
        controller.refresh([course], selected: course, force: true)
        await settle("failed") { controller.listing(for: course)?.problem == .unavailable }
        #expect(controller.study.bookmarks.first?.unavailable == false)
        browser.listResults[course.courseCode] = .success([])
        controller.refresh([course], selected: course, force: true)
        await settle("missing") { controller.study.bookmarks.first?.unavailable == true }
        #expect(controller.study.contains(a))
        let updated = RecmanRecording(id: a.id, courseCode: a.courseCode, academicYear: a.academicYear, title: "Renamed", recordedAt: a.recordedAt, kind: a.kind, duration: "70 min", size: a.size, previewURL: a.previewURL)
        browser.listResults[course.courseCode] = .success([updated])
        controller.refresh([course], selected: course, force: true)
        await settle("returned") { controller.study.bookmarks.first?.recording.title == "Renamed" }
        #expect(controller.study.bookmarks.first?.unavailable == false)
        controller.turnOff()
    }

    /// No valid account means no personal state can be written or borrowed from another account.
    @Test func unknownOwnerCannotEditStudy() {
        defer { cleanUp() }
        world.owner = nil
        let controller = makeController(useDefault: true)
        controller.pageAppeared()
        defaults.resetWrites()
        controller.toggleWatchlist(recording("a"), courseName: "NLA")
        #expect(controller.study.bookmarks.isEmpty)
        #expect(defaults.writes.isEmpty)
        controller.turnOff()
    }

    // MARK: Native playback (#148)

    private func stream(_ id: String) -> RecordingStream {
        RecordingStream(url: URL(string: "https://nfg1wss.webex.com/nbr/\(id)/hls.m3u8")!, title: "Webex \(id)", duration: 6_000)
    }

    private func playerLink(_ id: String) -> URL {
        URL(string: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=\(id)")!
    }

    /// A stream that carries the player link the archive found, as the real browser's does.
    private func linkedStream(_ id: String) -> RecordingStream {
        var result = stream(id)
        result.player = playerLink(id)
        return result
    }

    // MARK: Remembered player links (Play to first frame)

    /// The second Play of a lecture goes straight to the Webex stream API with the remembered link
    /// (`recoverStream`), which is what skips the Recman archive; the stream is still fresh.
    @Test func aRepeatPlayReusesTheRememberedPlayerLink() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(linkedStream("a"))]
        browser.directRecovery = linkedStream("a")
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("first play") { world.player.plays.count == 1 }
        #expect(browser.recoveredPlayer == nil, "the first Play has no link to reuse")
        controller.play(recording("a"))
        await settle("second play") { world.player.plays.count == 2 }
        #expect(browser.recoveredPlayer == playerLink("a"))
        #expect(browser.streamCalls == ["stream a"], "the archive was walked again")
        controller.turnOff()
    }

    /// The link expires: past the time to live the next Play walks the archive again.
    @Test func anExpiredPlayerLinkIsNotReused() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(linkedStream("a")), .success(linkedStream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("first play") { world.player.plays.count == 1 }
        world.now = world.now.addingTimeInterval(PlayerLinkMemory.defaultTimeToLive + 1)
        controller.play(recording("a"))
        await settle("second play") { world.player.plays.count == 2 }
        #expect(browser.recoveredPlayer == nil)
        #expect(browser.streamCalls == ["stream a", "stream a"])
        controller.turnOff()
    }

    /// Another lecture never borrows the link, and the identity includes course and year, so a
    /// reused transfer id in another course finds nothing (account scoping: `PlayerLinkMemoryTests`).
    @Test func aPlayerLinkBelongsToItsLecture() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(linkedStream("a")), .success(linkedStream("a"))]
        browser.streamResults["b"] = [.success(linkedStream("b"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a played") { world.player.plays.count == 1 }
        controller.play(recording("b"))
        await settle("b played") { world.player.plays.count == 2 }
        #expect(browser.recoveredPlayer == nil, "b used a's link")
        controller.play(recording("a", other))
        await settle("same id in another course") { world.player.plays.count == 3 }
        #expect(browser.recoveredPlayer == nil, "a link crossed courses")
        controller.turnOff()
    }

    /// A failure that says nothing about the link keeps it: a network blip (`unavailable`), a
    /// missing email, a sign-in the student must still give. The next Play reuses it.
    @Test(arguments: [RecmanBrowserError.unavailable, .needsEmail])
    func aFailureThatIsNotTheLinksKeepsTheRememberedLink(error: RecmanBrowserError) async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(linkedStream("a"))]
        browser.directRecovery = linkedStream("a")
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("first play") { world.player.plays.count == 1 }
        browser.directRecovery = nil
        browser.streamResults["a"] = [.failure(error)]
        controller.play(recording("a"))
        await settle("second play ended") { browser.recoveredPlayer == playerLink("a") && controller.openingRecordingID == nil }
        browser.recoveredPlayer = nil
        browser.directRecovery = linkedStream("a")
        controller.play(recording("a"))
        await settle("third play") { world.player.plays.count == 2 }
        #expect(browser.recoveredPlayer == playerLink("a"), "the link was forgotten after a failure that was not its fault")
        controller.turnOff()
    }

    /// A cancelled lookup keeps the link: the student only clicked another lecture.
    @Test func aCancelledLookupKeepsTheRememberedLink() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(linkedStream("a"))]
        browser.directRecovery = linkedStream("a")
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("first play") { world.player.plays.count == 1 }
        browser.directRecovery = nil
        browser.streamResults["a"] = [.failure(CancellationError())]
        controller.play(recording("a"))
        await settle("second play ended") { browser.recoveredPlayer == playerLink("a") && controller.openingRecordingID == nil }
        browser.recoveredPlayer = nil
        browser.directRecovery = linkedStream("a")
        controller.play(recording("a"))
        await settle("third play") { world.player.plays.count == 2 }
        #expect(browser.recoveredPlayer == playerLink("a"))
        controller.turnOff()
    }

    /// A link the lookup refuses (Webex no longer knows it, and the archive could not replace it)
    /// is forgotten, so the failure costs one extra request once, and the stream that comes back
    /// is always the one asked for.
    @Test func aRefusedRememberedLinkIsForgotten() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(linkedStream("a")), .failure(RecmanBrowserError.playbackUnavailable), .success(linkedStream("a"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("first play") { world.player.plays.count == 1 }
        controller.play(recording("a"))
        await settle("second play ended") { controller.openingRecordingID == nil && browser.recoveredPlayer != nil }
        browser.recoveredPlayer = nil
        controller.play(recording("a"))
        await settle("third play") { world.player.plays.count == 2 }
        #expect(browser.recoveredPlayer == nil, "the refused link was used again")
        #expect(world.player.plays.last?.recordingID == "a")
        controller.turnOff()
    }

    private var resumeKey: String { RecordingsController.resumePointsKey }

    private func resumeWrites() -> Int { defaults.writes.filter { $0 == resumeKey }.count }

    private func storedResumePoints() throws -> RecordingResumePoints? {
        guard let data = defaults.data(forKey: resumeKey) else { return nil }
        return try PropertyListDecoder().decode(RecordingResumePoints.self, from: data)
    }

    @Test(arguments: [false, true]) func lectureRetriesUnavailabilityOnlyOnce(persistent: Bool) async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.failure(RecmanBrowserError.unavailable),
                                      persistent ? .failure(RecmanBrowserError.unavailable) : .success(stream("a"))]
        let controller = await readyController()
        controller.playFromLecture(LectureRoute(recording: recording("a"), courseID: nil, owner: world.owner))
        await settle("lecture resolved") { controller.openingRecordingID == nil }
        #expect(browser.streamCalls == ["stream a", "stream a"])
        #expect(controller.openingProblem == (persistent ? .unavailable : nil))
        #expect(world.player.plays.count == (persistent ? 0 : 1))
        #expect(world.opened.isEmpty)
        controller.turnOff()
    }

    @Test func listingTimeoutDoesNotDiscardQueuedLecture() async {
        defer { cleanUp() }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.listGates[course.courseCode] = gate
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.unavailable)
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = await readyController()
        controller.refresh([course, other], selected: course)
        await settle("listing held") { gate.isWaiting }
        controller.playFromLecture(LectureRoute(recording: recording("a"), courseID: nil, owner: world.owner))
        gate.release()
        await settle("lecture plays") { world.player.plays.count == 1 }
        #expect(controller.listing(for: other)?.problem == .unavailable)
        #expect(controller.openingProblem == nil)
        #expect(browser.streamCalls == ["stream a"])
        controller.turnOff()
    }

    @Test func retryingFailedNextOpensTheSelectedLecture() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a"))]
        browser.streamResults["b"] = [.failure(RecmanBrowserError.needsEmail), .success(stream("b"))]
        let controller = await readyController()
        let router = ShellRouter()
        let first = LectureRoute(recording: recording("a"), courseID: nil, owner: world.owner)
        let next = LectureRoute(recording: recording("b"), courseID: nil, owner: world.owner)

        router.go(.lecture(first))
        controller.playFromLecture(first)
        await settle("first lecture plays") { world.player.plays.count == 1 }
        router.go(.lecture(next))
        controller.playFromLecture(next)
        await settle("next lecture fails") { controller.openingProblem == .playbackUnavailable }
        #expect(world.player.plays.map(\.recordingID) == ["a"])
        #expect(world.player.isOpen)
        #expect(!world.player.isPlaying)

        guard case .lecture(let retry) = router.page else {
            Issue.record("Next did not leave its lecture selected")
            return
        }
        #expect(controller.lectureFailure(for: recording("b", other)) == nil)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ShellLectureFullscreen(recordings: controller, route: retry, window: window,
            open: { selected in
                let route = LectureRoute(recording: selected, courseID: nil, owner: world.owner)
                router.go(.lecture(route))
                controller.playFromLecture(route)
            }, toggle: { _ in }, exit: {}, nativeControls: {}))
        window.contentView = host
        window.alphaValue = 0
        AssistiveClient.acquire()
        window.orderFront(nil)
        defer { window.close(); AssistiveClient.release() }
        var button: AnyObject?
        await settle("expanded Retry is accessible") {
            host.layoutSubtreeIfNeeded()
            button = MeasuredShell.elements(window).first { $0.accessibilityIdentifier?() == "lecture-retry" }
            return button != nil
        }
        let rendered = try #require(button)
        #expect(rendered.accessibilityPerformPress?() == true)
        await settle("retry plays next lecture") { world.player.plays.count == 2 }
        #expect(world.player.plays.map(\.recordingID) == ["a", "b"])
        #expect(controller.openingProblem == nil)
        #expect(browser.streamCalls == ["stream a", "stream b", "stream b"])
        controller.turnOff()
    }

    /// Play streams the lecture in BeepBar's player and opens nothing in the browser; the player
    /// gets the archive's title, no cookies (the stream needs none) and no resume position the
    /// first time; the lecture stops being new and the player did not exist before the Play.
    /// Guards against Play still opening the browser, or the player being built at launch.
    /// Mutation: in `playNatively` open the link instead of `startPlayer` and `plays` stays empty.
    @Test func playStreamsInTheNativePlayerAndCreatesItOnlyThen() async throws {
        defer { cleanUp() }
        browser.listResults[course.courseCode] = .success([recording("a")])
        browser.streamResults["b"] = [.success(stream("b"))]
        let controller = await readyController()
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings != nil }
        #expect(world.playersMade == 0, "nothing of the player exists before the first Play")
        let fresh = recording("b", daysAgo: 0)
        browser.listResults[course.courseCode] = .success([fresh, recording("a")])
        controller.refresh([course], selected: course, force: true)
        await settle("new recording") { controller.newCount(for: course) == 1 }

        controller.play(fresh)
        #expect(controller.openingRecordingID == "b")
        await settle("player started") { world.player.plays.count == 1 }
        #expect(world.playersMade == 1)
        #expect(world.player.plays == [.init(url: stream("b").url, title: "Lezione b", startAt: nil, recordingID: "b", cookies: 0)])
        #expect(world.opened.isEmpty, "the browser is not opened")
        #expect(browser.playCalls.isEmpty, "the player link is not even looked up")
        #expect(browser.streamEmails == [nil])
        #expect(controller.openingRecordingID == nil)
        #expect(controller.openingProblem == nil)
        await settle("opened lecture durably acknowledged") { controller.newCount(for: course) == 0 }
        controller.turnOff()
    }

    /// Everything the native path can't do falls back to the browser, as Play always did; the
    /// failures the page already explains stay failures, and a missing confirmed email shows the
    /// product decision's sentence with no browser and no player.
    /// Mutation: map `.needsEmail` to `.browser` in `streamFailureOutcome` and the last case fails.
    @Test(arguments: ["playbackUnavailable", "unrecognized", "network error", "needsEmail", "needsSignIn", "unavailable"])
    func aStreamThatCantBeUsedFallsBackOrReports(failure: String) async throws {
        defer { cleanUp() }
        let error: Error = switch failure {
        case "playbackUnavailable": RecmanBrowserError.playbackUnavailable
        case "unrecognized": RecmanBrowserError.unrecognized
        case "network error": URLError(.notConnectedToInternet)
        case "needsEmail": RecmanBrowserError.needsEmail
        case "needsSignIn": RecmanBrowserError.needsSignIn
        default: RecmanBrowserError.unavailable
        }
        browser.streamResults["a"] = [.failure(error)]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        switch failure {
        case "playbackUnavailable", "unrecognized", "network error":
            await settle("browser opened") { world.opened == [playerLink("a")] }
            #expect(controller.openingProblem == nil)
        case "needsEmail":
            await settle("problem shown") { controller.openingProblem == .playbackUnavailable }
            #expect(controller.openingProblem?.message.text == "Non è stato possibile aprire questa registrazione.")
            #expect(world.opened.isEmpty, "no Webex page is shown to the student")
            #expect(browser.playCalls.isEmpty)
        case "needsSignIn":
            await settle("sign-in asked") { controller.access == .needsSignIn(nil) }
            #expect(world.opened.isEmpty)
        default:
            await settle("problem shown") { controller.openingProblem == .unavailable }
            #expect(world.opened.isEmpty)
        }
        #expect(world.player.plays.isEmpty)
        #expect(controller.openingRecordingID == nil)
        controller.turnOff()
    }

    /// Which failures fall back and which are reported, and what each player failure asks for.
    /// Pure, so the table is checked directly. It fails if a spent budget, or a
    /// cause no fresh stream fixes, still asks for one.
    @Test func theFailureDecisionTables() {
        typealias Controller = RecordingsController
        #expect(Controller.streamFailureOutcome(RecmanBrowserError.playbackUnavailable) == .browser)
        #expect(Controller.streamFailureOutcome(RecmanBrowserError.unrecognized) == .browser)
        #expect(Controller.streamFailureOutcome(URLError(.timedOut)) == .browser)
        #expect(Controller.streamFailureOutcome(RecmanBrowserError.needsEmail) == .report)
        #expect(Controller.streamFailureOutcome(RecmanBrowserError.needsSignIn) == .report)
        #expect(Controller.streamFailureOutcome(RecmanBrowserError.unavailable) == .report)
        #expect(Controller.streamFailureOutcome(CancellationError()) == .report)

        let expired = RecordingStreamError.http(403)
        #expect(Controller.recovery(for: .beforeReady(expired), attemptsUsed: 0) == .browser)
        #expect(Controller.recovery(for: .duringPlayback(expired, position: 321), attemptsUsed: 0) == .freshStream(at: 321))
        #expect(Controller.recovery(for: .duringPlayback(expired, position: 321), attemptsUsed: 3) == .freshStream(at: 321))
        #expect(Controller.recovery(for: .duringPlayback(expired, position: 321), attemptsUsed: 4) == .browser)
        // An unclassified cause (none, unknown) gets exactly one fresh stream, as before #241;
        // a permanent one none; a filter's own classification counts as recoverable.
        #expect(Controller.recovery(for: .duringPlayback(nil, position: 321), attemptsUsed: 0) == .freshStream(at: 321))
        #expect(Controller.recovery(for: .duringPlayback(nil, position: 321), attemptsUsed: 1) == .browser)
        #expect(Controller.recovery(for: .duringPlayback(URLError(.badURL), position: 321), attemptsUsed: 0) == .browser)
        #expect(Controller.recovery(for: .duringPlayback(nil, position: 321), attemptsUsed: 3, viaFilter: true) == .freshStream(at: 321))
        #expect(Controller.recovery(for: .duringPlayback(nil, position: 321), attemptsUsed: 4, viaFilter: true) == .browser)
    }

    /// Package F diagnostics: each way a Play can miss the player is logged under its own
    /// reason, with what happens next, and the line holds only names (no email, address or
    /// title). Before the fix all of them logged the same "opening the browser" line. Mutation:
    /// map `.needsEmail` to `.nativeUnavailable` in `playFailureReason` and the no-email row fails.
    @Test func everyPlayFailureIsLoggedUnderItsOwnReason() {
        typealias Controller = RecordingsController
        #expect(Controller.playDiagnosis(RecmanBrowserError.playbackUnavailable) == "play: fallback=browser reason=native-unavailable error=playbackUnavailable")
        #expect(Controller.playDiagnosis(RecmanBrowserError.needsEmail) == "play: fallback=none reason=no-email error=needsEmail")
        #expect(Controller.playDiagnosis(RecmanBrowserError.needsSignIn) == "play: fallback=none reason=needs-sign-in error=needsSignIn")
        #expect(Controller.playDiagnosis(RecmanBrowserError.unavailable) == "play: fallback=none reason=unreachable error=unavailable")
        #expect(Controller.playDiagnosis(RecmanBrowserError.unrecognized) == "play: fallback=browser reason=stream-error error=unrecognized")
        #expect(Controller.playDiagnosis(CancellationError()) == "play: fallback=none reason=cancelled error=cancelled")
        // A URLError's user info carries the failing address: only its code is written.
        let network = URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://nfg1wss.webex.com/nbr/secret/hls.m3u8"])
        #expect(Controller.playDiagnosis(network) == "play: fallback=browser reason=stream-error error=URLError(-1001)")

        // A stream that was found but never played: the player's failure, with AVFoundation's
        // domain and code and the underlying cause, never the address in its user info.
        let underlying = NSError(domain: "CoreMediaErrorDomain", code: -12660)
        let avError = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [
            NSUnderlyingErrorKey: underlying,
            NSURLErrorFailingURLErrorKey: URL(string: "https://nfg1wss.webex.com/nbr/secret/hls.m3u8")!,
        ])
        let beforeReady = Controller.playerFailureDiagnosis(.beforeReady(avError), recovery: .browser)
        #expect(beforeReady == "play: player failed phase=before-ready recovery=browser reason=player-failure error=AVFoundationErrorDomain(-11800) underlying=CoreMediaErrorDomain(-12660)")
        #expect(Controller.playerFailureDiagnosis(.duringPlayback(nil, position: 30), recovery: .freshStream(at: 30))
            == "play: player failed phase=during-playback recovery=fresh-stream reason=player-failure error=none")
        #expect(!beforeReady.contains("secret") && !beforeReady.contains("http"))
    }

    @Test(arguments: [false, true]) func lecturePageKeepsLinkActionDuringTransition(copy: Bool) async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release(); controller.windowClosed() }
        browser.playbackResults["a"] = .success(playerLink("a"))
        browser.playbackGates["a"] = gate
        let host = NSHostingView(rootView: LectureScreen(recordings: controller, model: LectureSample.model,
            player: nil, open: { _ in }, video: { EmptyView() }, materials: { EmptyView() }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        await drainTasks()
        controller.pageDisappeared()
        if copy { controller.copyLink(recording("a")) } else { controller.openInBrowser(recording("a")) }
        await settle("link lookup started") { gate.isWaiting }
        await drainTasks()
        gate.release()
        await settle("link action completed") { copy ? world.copied == [playerLink("a")] : world.opened == [playerLink("a")] }
    }

    /// "Apri nel browser" in a row's menu opens the Webex player in the browser and never asks
    /// for a stream; before the fix it called `play` and started BeepBar's player despite its
    /// name. A second click is answered from the cached link. Mutation: point the case's
    /// `finishOpening` at `.play`'s path (`playNatively`) and `streamCalls` is no longer empty.
    @Test func openInBrowserOpensTheBrowserWithoutTheNativePlayer() async throws {
        defer { cleanUp() }
        browser.playbackResults["a"] = .success(playerLink("a"))
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = await readyController()
        controller.openInBrowser(recording("a"))
        await settle("browser opened") { world.opened == [playerLink("a")] }
        #expect(browser.streamCalls.isEmpty, "no stream is asked for")
        #expect(world.player.plays.isEmpty)
        #expect(world.playersMade == 0)
        #expect(controller.openingRecordingID == nil)
        controller.openInBrowser(recording("a"))
        await settle("opened again") { world.opened.count == 2 }
        #expect(browser.playCalls.count == 1, "the second click uses the cached link")
        controller.turnOff()
    }

    /// A click replaced by a newer one while the stream is being found never starts the older
    /// lecture. Mutation: remove `guard request == openingRequest` in `playNatively`.
    @Test func onlyTheLatestPlayStartsTheNativePlayer() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a"))]
        browser.streamResults["b"] = [.success(stream("b"))]
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.streamGates["a"] = gate
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("first stream held") { gate.isWaiting }
        controller.play(recording("b"))
        gate.release()
        await settle("latest started") { world.player.plays.map(\.recordingID) == ["b"] }
        await drainTasks()
        #expect(world.player.plays.map(\.recordingID) == ["b"])
        controller.turnOff()
    }

    /// A newer Play stops the stale lookup instead of queueing behind it (issue #194): the first
    /// lookup, held as an interactive Webex sign-in would hold it, is cancelled, and the second
    /// starts and reaches the player while the first is still unreleased.
    /// Mutations: drop `runningPlay?.task.cancel()` in `open` (the second lookup never starts
    /// while the first is held); run `playNatively` inline in `drain` again (same).
    @Test func aNewerPlayCancelsTheStaleLookup() async {
        defer { cleanUp() }
        browser.streamHonorsCancellation = true
        browser.streamResults["a"] = [.success(stream("a"))]
        browser.streamResults["b"] = [.success(stream("b"))]
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.streamGates["a"] = gate
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("first stream held") { gate.isWaiting }
        controller.play(recording("b"))
        await settle("the newer Play reached the player") { world.player.plays.map(\.recordingID) == ["b"] }
        #expect(gate.cancelledWaits == 1, "the stale lookup was cancelled, not waited for")
        #expect(browser.streamCalls == ["stream a", "stream b"])
        #expect(world.opened.isEmpty, "a cancelled lookup opens no browser")
        #expect(controller.openingProblem == nil, "and reports nothing")
        controller.turnOff()
    }

    /// A second Play of the lecture already being looked up (a double click on the row) is served
    /// by that lookup: one stream request, one play (issue #194: it ran a second full lookup and
    /// threw the first away). Mutation: drop the same-lecture early return in `open` (a second
    /// stream request, or the first result discarded).
    @Test func aSecondPlayOfTheSameLectureJoinsTheRunningLookup() async {
        defer { cleanUp() }
        browser.streamHonorsCancellation = true
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.streamGates["a"] = gate
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("first stream held") { gate.isWaiting }
        controller.play(recording("a"))
        await drainTasks()
        #expect(gate.cancelledWaits == 0)
        gate.release()
        await settle("a playing") { world.player.plays.count == 1 }
        await drainTasks()
        #expect(browser.streamCalls == ["stream a"])
        #expect(world.player.plays.map(\.recordingID) == ["a"])
        controller.turnOff()
    }

    /// A Play again of the same lecture, clicked right after the player started but before the
    /// worker resumed from the finished lookup, restarts the lecture instead of joining a lookup
    /// that is already over (#194's same-lecture shortcut). The click is scheduled from inside
    /// the player's `play`, so it runs on the main actor after the lookup task ends and before
    /// `drain` resumes. Mutation: clear `runningPlay` only when `drain` resumes (drop the
    /// lookup task's own `defer`): the second click is swallowed.
    @Test func aPlayAgainRightAfterThePlayerStartedIsNotSwallowed() async {
        defer { cleanUp() }
        browser.streamHonorsCancellation = true
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let controller = await readyController()
        world.player.afterPlay = { [weak controller] in
            world.player.afterPlay = nil
            Task { @MainActor in controller?.play(recording("a")) }
        }
        controller.play(recording("a"))
        await settle("played again") { world.player.plays.count == 2 }
        #expect(browser.streamCalls == ["stream a", "stream a"])
        controller.turnOff()
    }

    /// A stream found after the feature was turned off starts nothing. Mutation: remove the
    /// generation guard after the stream in `playNatively`.
    @Test func aLateStreamAfterTurningOffStartsNothing() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a"))]
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.streamGates["a"] = gate
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("stream held") { gate.isWaiting }
        controller.turnOff()
        gate.release()
        await drainTasks()
        #expect(world.player.plays.isEmpty)
        #expect(world.playersMade == 0)
    }

    // MARK: Where you stopped

    /// The place is written only when the player reports it, once per change, and a later Play of
    /// the same lecture resumes there. Guards against periodic writes (nothing is written while
    /// playing), duplicate writes, and a Play that forgets the place.
    /// Mutations: drop `startAt:` in `playNatively` (the third play has no position); write in
    /// `startPlayer` (the "nothing written yet" expectation fails).
    @Test func theStoppedPlaceIsWrittenOnReportsAndResumed() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        browser.streamResults["b"] = [.success(stream("b"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        #expect(try world.player.play(0).startAt == nil)
        #expect(resumeWrites() == 0, "nothing is written until the player reports")

        world.player.pause(at: 1_800)
        #expect(resumeWrites() == 1)
        #expect(try storedResumePoints()?.position(for: RecordingsStudyState.identity(recording("a"))) == 1_800)
        world.player.pause(at: 1_800)
        #expect(resumeWrites() == 1, "the same place is not written again")

        controller.play(recording("b"))
        await settle("b playing") { world.player.plays.count == 2 }
        #expect(try world.player.play(1).startAt == nil, "another lecture starts from the beginning")
        controller.play(recording("a"))
        await settle("a again") { world.player.plays.count == 3 }
        #expect(try world.player.play(2).startAt == 1_800)
        controller.turnOff()
    }

    /// A lecture watched to its end is forgotten: it starts from the beginning next time, and
    /// stopping near the start stores nothing. Mutation: treat `.finished` like `.remember` in
    /// `RecordingResumePoints.apply` and the position stays.
    @Test func aFinishedLectureStartsOverAndLeavesNothingStored() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.pause(at: 900)
        #expect(try storedResumePoints()?.entries.count == 1)
        world.player.pause(at: 5_990)
        #expect(defaults.object(forKey: resumeKey) == nil, "the last place is forgotten, and so is an empty memory")
        controller.play(recording("a"))
        await settle("a again") { world.player.plays.count == 2 }
        #expect(try world.player.play(1).startAt == nil)
        world.player.pause(at: 2)
        #expect(defaults.object(forKey: resumeKey) == nil)
        controller.turnOff()
    }

    /// Positions stored for another WeBeep account are never used, while this account's are.
    /// Mutation: drop the `stored.owner == owner` comparison in `loadedResumePoints`.
    @Test(arguments: [7, 42])
    func positionsBelongToTheirAccount(owner: Int) async throws {
        defer { cleanUp() }
        var points = RecordingResumePoints(owner: owner)
        points.apply(.remember(999), for: RecordingsStudyState.identity(recording("a")))
        defaults.set(try PropertyListEncoder().encode(points), forKey: resumeKey)
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        #expect(try world.player.play(0).startAt == (owner == 42 ? 999 : nil))
        controller.turnOff()
    }

    /// Disconnecting and an account change forget the places and close the player, and the close's
    /// own last report is refused instead of being written and then erased: the stored place
    /// is written once and removed once, nothing in between.
    /// Mutation: call `player?.close()` before clearing `nowPlaying` in
    /// `closePlayerForIdentityChange` and the write count is 3. The address removal
    /// (`emailDeclinedKey`) goes too: drop `forgetEmailOptOut()` from `turnOff` or
    /// `webBeepAccountChanged` and the next account would never get its address pre-filled.
    @Test(arguments: ["disconnect", "account change"])
    func identityChangesCloseThePlayerAndForgetPlaces(change: String) async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.pause(at: 1_800)
        #expect(defaults.data(forKey: resumeKey) != nil)
        world.player.move(to: 2_500)
        defaults.set(42, forKey: RecordingsController.emailDeclinedKey)

        if change == "disconnect" {
            controller.turnOff()
        } else {
            world.owner = 7
            controller.webBeepAccountChanged(to: 7)
        }
        #expect(world.player.closes == 1)
        #expect(!world.player.isOpen)
        #expect(defaults.object(forKey: resumeKey) == nil)
        #expect(resumeWrites() == 2, "one write, one removal: the close's report at 2 500 s wrote nothing")
        #expect(defaults.object(forKey: RecordingsController.emailDeclinedKey) == nil, "a removed address belongs to the account that removed it")
        await controller.settleSessionFile()
        #expect(try store.load() == nil)
        controller.turnOff()
    }

    /// Disabling keeps the player's final checkpoint, including after a relaunch.
    /// Removing the preservation flag from setEnabled loses the stored position.
    @Test func disablingKeepsTheLastPlaybackPosition() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.pause(at: 1_800)
        world.player.move(to: 2_500)
        controller.setEnabled(false)
        #expect(world.player.closes == 1)
        #expect(defaults.data(forKey: resumeKey) != nil)
        await controller.settleSessionFile()
        let relaunched = makeController()
        relaunched.setEnabled(true)
        await settle("signed in again") { relaunched.access == .ready }
        relaunched.play(recording("a"))
        await settle("a resumed") { world.player.plays.count == 2 }
        #expect(try world.player.play(1).startAt == 2_500)
        relaunched.turnOff()
    }

    @Test(arguments: [42, 7])
    func accountChangeAfterDisablingChecksTheStoredPositionOwner(owner: Int) async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.pause(at: 1_800)
        controller.setEnabled(false)
        await controller.settleSessionFile()
        world.owner = owner
        controller.webBeepAccountChanged(to: owner)
        #expect((defaults.data(forKey: resumeKey) != nil) == (owner == 42))
        controller.turnOff()
    }

    /// Closing the Settings window leaves a playing lecture alone. Mutation: call
    /// `player?.close()` in `windowClosed`.
    @Test func closingTheWindowKeepsTheLecturePlaying() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        controller.windowClosed()
        await drainTasks()
        #expect(world.player.isOpen)
        #expect(world.player.closes == 0)
        controller.turnOff()
    }

    // MARK: Now Playing metadata (issue #148 follow-up)

    private static let pictureA = URL(string: "https://webeep.polimi.it/webservice/pluginfile.php/1/course/overviewfiles/a.png")!
    private static let pictureB = URL(string: "https://webeep.polimi.it/webservice/pluginfile.php/2/course/overviewfiles/b.png")!

    private func webeepCourse(_ id: Int64, name: String, picture: URL?) -> RemoteCourseSummary {
        RemoteCourseSummary(id: id, shortName: "058167 - \(name) [2026-27]", displayName: "058167 - \(name) [2026-27]", isVisible: true, startDate: nil, endDate: nil, imageURL: picture)
    }

    /// A Play hands the player the lecture's title, its course's name (without code and year) and
    /// the course picture's address. Guards against Now Playing showing "BeepBar", or the title
    /// alone, because the controller forgot to pass the metadata.
    @Test func aPlayHandsThePlayerTheLectureCourseAndPicture() async throws {
        defer { cleanUp() }
        world.courses = [webeepCourse(7, name: "NUMERICAL LINEAR ALGEBRA", picture: Self.pictureA)]
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        let metadata = try #require(world.player.metadatas.first ?? nil)
        #expect(metadata == RecordingPlaybackMetadata(title: "Lezione a", courseName: "NUMERICAL LINEAR ALGEBRA", artworkURL: Self.pictureA))
        controller.turnOff()
    }

    /// The fresh stream of a recovery keeps the same course and picture, even if the page moved
    /// to another course meanwhile. Guards against a stream recovery dropping the course and the
    /// picture from Now Playing.
    @Test func aRecoveryKeepsTheCourseAndPicture() async throws {
        defer { cleanUp() }
        world.courses = [webeepCourse(7, name: "NUMERICAL LINEAR ALGEBRA", picture: Self.pictureA)]
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.courses = []
        world.player.failDuringPlayback(at: 1_234)
        await settle("resumed") { world.player.plays.count == 2 }
        #expect(world.player.metadatas.count == 2)
        #expect(world.player.metadatas[1] == world.player.metadatas[0])
        #expect(world.player.metadatas[1]?.artworkURL == Self.pictureA)
        controller.turnOff()
    }

    /// Two WeBeep courses with the same archive key (one course split in two sections): the one
    /// the student has selected on the page names the lecture, not neither. Guards against
    /// re-matching by code and year alone, which finds two and drops course and picture.
    @Test func twoCoursesSharingAKeyUseTheSelectedOne() async throws {
        defer { cleanUp() }
        world.courses = [webeepCourse(7, name: "ALGEBRA SEZ. A", picture: Self.pictureA), webeepCourse(8, name: "ALGEBRA SEZ. B", picture: Self.pictureB)]
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = await readyController()
        controller.selectDestination(.course(8))
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        let metadata = try #require(world.player.metadatas.first ?? nil)
        #expect(metadata.courseName == "ALGEBRA SEZ. B")
        #expect(metadata.artworkURL == Self.pictureB)
        controller.turnOff()
    }

    /// A new Play of a lecture that was closed reads its course again: from another course's
    /// page it shows that course, and a picture the course list gained meanwhile (the first
    /// launch after an update has none yet) shows. A recovery keeps reusing its own metadata
    /// (`aRecoveryKeepsTheCourseAndPicture`). Guards against the metadata of the first Play
    /// sticking to the lecture for the whole session.
    /// Mutation: reuse `playbackMetadata` for any play of the same id AND stop clearing it on
    /// close (both lines: the close clear and the `recoveredLectures` condition are redundant
    /// with each other, so removing only one stays green; the other half is
    /// `aReplayAfterAWindowClosedBeforeReadyReadsTheCourseAgain`).
    @Test func aReplayAfterCloseReadsTheCourseAgain() async throws {
        defer { cleanUp() }
        world.courses = [webeepCourse(7, name: "ALGEBRA SEZ. A", picture: nil), webeepCourse(8, name: "ALGEBRA SEZ. B", picture: nil)]
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let controller = await readyController()
        controller.selectDestination(.course(7))
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        #expect(world.player.metadatas.first??.courseName == "ALGEBRA SEZ. A")
        world.player.close()
        world.courses = [webeepCourse(7, name: "ALGEBRA SEZ. A", picture: Self.pictureA), webeepCourse(8, name: "ALGEBRA SEZ. B", picture: Self.pictureB)]
        controller.selectDestination(.course(8))
        controller.play(recording("a"))
        await settle("a again") { world.player.plays.count == 2 }
        let again = try #require(world.player.metadatas.last ?? nil)
        #expect(again.courseName == "ALGEBRA SEZ. B")
        #expect(again.artworkURL == Self.pictureB)
        controller.turnOff()
    }

    /// A lecture whose window closed before the stream was ready reports nothing (no checkpoint,
    /// so the close path does not clear `playbackMetadata`), yet a later Play of it from
    /// another course's page names that course: the stored metadata is reused only for a
    /// recovery (`recoveredLectures`), never for "any later play of the same lecture". This is
    /// the test that tells the two rules apart; `aReplayAfterCloseReadsTheCourseAgain` cannot,
    /// because its normal close already clears the metadata.
    /// Mutation: drop `recoveredLectures.contains(recording.id)` from the reuse condition in
    /// `playbackMetadata(for:stream:)` and the replay names course A.
    @Test func aReplayAfterAWindowClosedBeforeReadyReadsTheCourseAgain() async throws {
        defer { cleanUp() }
        world.courses = [webeepCourse(7, name: "ALGEBRA SEZ. A", picture: Self.pictureA), webeepCourse(8, name: "ALGEBRA SEZ. B", picture: Self.pictureB)]
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let controller = await readyController()
        controller.selectDestination(.course(7))
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        #expect(world.player.metadatas.first??.courseName == "ALGEBRA SEZ. A")
        world.player.closeBeforeReady()
        #expect(!world.player.isOpen)
        #expect(world.player.closes == 0, "no normal close happened: nothing cleared the metadata")
        controller.selectDestination(.course(8))
        controller.play(recording("a"))
        await settle("a again") { world.player.plays.count == 2 }
        let again = try #require(world.player.metadatas.last ?? nil)
        #expect(again.courseName == "ALGEBRA SEZ. B")
        #expect(again.artworkURL == Self.pictureB)
        controller.turnOff()
    }

    /// The course of a menu Play whose stream was never handed to the player (the lookup ended in
    /// the browser) must not outlive an account change: the next account may list the same
    /// WeBeep course ids, and the stale preference would win over the course the student has
    /// selected. This is the one place `menuPlayCourse`'s reset is observable (the playback
    /// metadata's reset is covered by the recovery list, see `closePlayerForIdentityChange`).
    /// Mutation: drop `menuPlayCourse = nil` in `closePlayerForIdentityChange` and the replay
    /// names course B (the stale menu course) instead of the selected course A.
    @Test func aMenuCourseNeverPlayedDoesNotSurviveAnAccountChange() async throws {
        defer { cleanUp() }
        world.courses = [webeepCourse(7, name: "ALGEBRA SEZ. A", picture: nil), webeepCourse(8, name: "ALGEBRA SEZ. B", picture: nil)]
        let controller = await readyController()
        // No stream queued: the lookup fails and the Play ends in the browser, never reaching
        // `startPlayer`, which is the only place the menu course is consumed.
        // A menu Play only accepts a row whose preview link is the archive's own (`validatedNext`).
        let base = recording("a")
        let menuRow = RecmanRecording(id: base.id, courseCode: base.courseCode, academicYear: base.academicYear, title: base.title, recordedAt: base.recordedAt, kind: base.kind, duration: base.duration, size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link=1&transfer_id=a")!)
        #expect(controller.playFromMenu(menuRow, owner: 42, courseID: 8))
        await settle("the stream was looked up") { !browser.streamCalls.isEmpty }
        await drainTasks()
        #expect(world.player.plays.isEmpty)

        world.owner = 9
        controller.webBeepAccountChanged(to: 9)
        controller.signIn()
        await settle("signed in again") { controller.access == .ready }
        browser.streamResults["a"] = [.success(stream("a"))]
        controller.selectDestination(.course(7))
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        #expect(world.player.metadatas.last??.courseName == "ALGEBRA SEZ. A")
        controller.turnOff()
    }

    /// After an account change, the same lecture played again shows the new account's course
    /// and picture, never the previous account's. Guards against Now Playing metadata outliving
    /// the identity it was read for.
    @Test func anAccountChangeDropsThePlaybackMetadata() async throws {
        defer { cleanUp() }
        world.courses = [webeepCourse(7, name: "ALGEBRA VECCHIO", picture: Self.pictureA)]
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.owner = 9
        world.courses = [webeepCourse(70, name: "ALGEBRA NUOVO", picture: Self.pictureB)]
        controller.webBeepAccountChanged(to: 9)
        #expect(!world.player.isOpen)
        controller.signIn()
        await settle("signed in again") { controller.access == .ready }
        controller.play(recording("a"))
        await settle("a again") { world.player.plays.count == 2 }
        let again = try #require(world.player.metadatas.last ?? nil)
        #expect(again.courseName == "ALGEBRA NUOVO")
        #expect(again.artworkURL == Self.pictureB)
        controller.turnOff()
    }

    /// Pure: the preferred course wins only when it is the recording's own; otherwise exactly one
    /// course with the recording's key, nil for none or two.
    @Test func thePlaybackCourseRules() {
        let a = webeepCourse(7, name: "A", picture: nil)
        let b = webeepCourse(8, name: "B", picture: nil)
        let other = RemoteCourseSummary(id: 9, shortName: "099999 - X [2026-27]", displayName: "099999 - X [2026-27]", isVisible: true, startDate: nil, endDate: nil)
        let lecture = recording("a")
        #expect(RecordingsController.playbackCourse(for: lecture, preferredID: 8, in: [a, b]) == b)
        #expect(RecordingsController.playbackCourse(for: lecture, preferredID: nil, in: [a, b]) == nil)
        #expect(RecordingsController.playbackCourse(for: lecture, preferredID: 9, in: [a, other]) == a)
        #expect(RecordingsController.playbackCourse(for: lecture, preferredID: nil, in: [other]) == nil)
    }

    // MARK: Recovery

    /// The bug of #241: a lecture whose stream dies, is recovered, and dies again for a cause a
    /// fresh stream fixes (here the connection timing out) must be recovered again, not sent to
    /// the browser. Third stream request = the second recovery.
    @Test func aSecondRecoverableFailureAfterARecoveryIsRecoveredAgain() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a")), .success(stream("a"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }

        world.player.failDuringPlayback(at: 1_234)
        await settle("first recovery") { world.player.plays.count == 2 }
        world.player.failDuringPlayback(at: 2_000)
        await settle("second recovery") { world.player.plays.count == 3 }
        #expect(try world.player.play(2).startAt == 2_000)
        #expect(browser.streamCalls == ["stream a", "stream a", "stream a"])
        #expect(world.opened.isEmpty, "no browser while a fresh stream can still fix it")
        controller.turnOff()
    }

    /// A stream that keeps dying is resolved again up to four times: the first at once, the next
    /// ones after 1, 3 and 8 s, each resuming where it stopped; the failure after the fourth
    /// opens the browser and closes the dead window. Guards against a lecture left frozen,
    /// against slowing the first attempt, and against retrying for ever.
    @Test func aStreamThatKeepsDyingGetsFourFreshStreamsThenTheBrowserOpens() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = (0..<5).map { _ in .success(stream("a")) }
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }

        for round in 1...4 {
            world.player.failDuringPlayback(at: Double(1_000 + round))
            await settle("recovery \(round)") { world.player.plays.count == round + 1 }
            #expect(try world.player.play(round).startAt == Double(1_000 + round))
            #expect(try world.player.play(round).recordingID == "a")
            if round == 1 { #expect(world.sleeps.isEmpty, "the first attempt is immediate") }
        }
        #expect(world.opened.isEmpty)
        #expect(world.sleeps == [1, 3, 8])

        world.player.failDuringPlayback(at: 2_000)
        await settle("browser opened") { world.opened == [playerLink("a")] }
        #expect(browser.streamCalls == Array(repeating: "stream a", count: 5), "no sixth stream request")
        #expect(world.sleeps == [1, 3, 8], "no wait before the browser")
        #expect(!world.player.isOpen, "the dead window is closed")
        controller.turnOff()
    }

    /// An unclassified cause (no error, an unknown one, an HTTP status in neither list) gets
    /// exactly one fresh stream, at once, as before #241; if that one dies too, the browser. A
    /// permanent cause (a URL the player cannot open) goes to the browser with no second stream.
    @Test(arguments: [nil, RecordingStreamError.http(429), NSError(domain: "Other", code: 1)] as [Error?])
    func anUnclassifiedFailureGetsExactlyOneFreshStream(error: Error?) async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a")), .success(stream("a"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failDuringPlayback(at: 77, error: error)
        await settle("recovered") { world.player.plays.count == 2 }
        #expect(try world.player.play(1).startAt == 77)
        #expect(world.sleeps.isEmpty, "no wait")
        world.player.failDuringPlayback(at: 99, error: error)
        await settle("browser opened") { world.opened == [playerLink("a")] }
        #expect(browser.streamCalls == ["stream a", "stream a"], "no second fresh stream")
        #expect(world.sleeps.isEmpty)
        controller.turnOff()
    }

    @Test(arguments: [URLError(.badURL), URLError(.unsupportedURL)])
    func aPermanentFailureOpensTheBrowserAtOnce(error: URLError) async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failDuringPlayback(at: 77, error: error)
        await settle("browser opened") { world.opened == [playerLink("a")] }
        #expect(browser.streamCalls == ["stream a"])
        #expect(world.sleeps.isEmpty)
        controller.turnOff()
    }

    /// Polimi or Webex not answering while the fresh stream is looked up (the network still
    /// coming back after a wake) is retried after the next backoff, and the lecture resumes when
    /// an attempt gets through: here the third fetch of the episode (the first is immediate).
    @Test func aFreshStreamLookupThatIsOfflineIsRetriedThenPlays() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .failure(RecmanBrowserError.unavailable), .failure(RecmanBrowserError.unavailable), .success(stream("a"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failDuringPlayback(at: 640)
        await settle("resumed") { world.player.plays.count == 2 }
        #expect(try world.player.play(1).startAt == 640)
        #expect(world.sleeps == [1, 3], "the immediate first fetch failed, then 1 s and 3 s")
        #expect(world.opened.isEmpty)
        controller.turnOff()
    }

    /// The same offline lookup for good: after the fourth attempt the browser fallback runs as
    /// before, never a fourth wait.
    @Test func aFreshStreamLookupThatStaysOfflineEndsInTheBrowser() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a"))] + (0..<4).map { _ in .failure(RecmanBrowserError.unavailable) }
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failDuringPlayback(at: 640)
        await settle("browser opened") { world.opened == [playerLink("a")] }
        #expect(world.sleeps == [1, 3, 8])
        #expect(browser.streamCalls.count == 5)
        controller.turnOff()
    }

    /// A recovered stream that plays 30 s of lecture ends the episode: the next failure starts
    /// over, its first attempt immediate again, with the full budget (a second sleep in one session).
    /// One that fails again sooner keeps spending the same budget (the previous test).
    @Test func aRecoveredStreamThatPlaysAWhileRestoresTheBudget() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = (0..<3).map { _ in .success(stream("a")) }
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failDuringPlayback(at: 100)
        await settle("recovered once") { world.player.plays.count == 2 }
        world.player.onProgress?("a", 100, nil)
        world.player.onProgress?("a", 131, nil)
        world.player.failDuringPlayback(at: 131)
        await settle("recovered twice") { world.player.plays.count == 3 }
        #expect(world.sleeps.isEmpty, "each episode starts with its immediate attempt")
        controller.turnOff()
    }

    /// An episode that runs longer than its limit (90 s from its first failure) stops retrying
    /// even with attempts left, so short plays between failures can't chain for ever.
    @Test func anEpisodeThatRunsTooLongGoesToTheBrowser() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = (0..<3).map { _ in .success(stream("a")) }
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failDuringPlayback(at: 100)
        await settle("recovered once") { world.player.plays.count == 2 }
        world.now = world.now.addingTimeInterval(RecordingStreamPolicy.episodeTimeout + 1)
        world.player.failDuringPlayback(at: 105)
        await settle("browser opened") { world.opened == [playerLink("a")] }
        #expect(world.sleeps.isEmpty)
        controller.turnOff()
    }

    /// P1-B: the 90 s limit bounds the attempts of one interruption, not the later ones. A
    /// recovery succeeds, the student listens a few seconds (under the 30 s that end an episode),
    /// pauses, and returns after ten minutes: the stale start is a new interruption and gets a
    /// fresh stream at once, not the browser. Before the fix the old episode was past its limit
    /// and the budget counted as spent. (A non-stale failure past the limit still goes to the
    /// browser, above: a stream that keeps starting and dying must not retry for ever.)
    @Test func aStaleStartLongAfterARecoveryGetsAFreshStream() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = (0..<3).map { _ in .success(stream("a")) }
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failDuringPlayback(at: 100)
        await settle("recovered once") { world.player.plays.count == 2 }
        world.player.onProgress?("a", 100, nil)
        world.player.onProgress?("a", 110, nil)
        world.now = world.now.addingTimeInterval(RecordingStreamPolicy.staleAfterPause)
        world.player.failDuringPlayback(at: 110, error: RecordingStreamError.stale)
        await settle("recovered again") { world.player.plays.count == 3 }
        #expect(try world.player.play(2).startAt == 110)
        #expect(world.opened.isEmpty, "no browser for a lecture that only needs a fresh stream")
        controller.turnOff()
    }

    /// Fix 1: a stale start closes the current episode at any age, not only past the 90 s limit.
    /// Three attempts used, then 20 s later the student returns after a long pause: the stale start
    /// gets the full budget (its first attempt at once, four in all), and only the fifth failure
    /// after it reaches the browser.
    @Test func aStaleStartOpensANewEpisodeAtAnyAge() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = (0..<8).map { _ in .success(stream("a")) }
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        for round in 1...3 {
            world.player.failDuringPlayback(at: Double(100 + round))
            await settle("recovery \(round)") { world.player.plays.count == round + 1 }
        }
        #expect(world.sleeps == [1, 3])
        world.now = world.now.addingTimeInterval(20)
        world.player.failDuringPlayback(at: 110, error: RecordingStreamError.stale)
        await settle("stale recovery") { world.player.plays.count == 5 }
        #expect(world.sleeps == [1, 3], "the new episode's first attempt is immediate")
        for round in 2...4 {
            world.player.failDuringPlayback(at: Double(120 + round))
            await settle("new episode attempt \(round)") { world.player.plays.count == 4 + round }
        }
        #expect(world.sleeps == [1, 3, 1, 3, 8])
        #expect(world.opened.isEmpty)
        world.player.failDuringPlayback(at: 200)
        await settle("browser opened") { world.opened == [playerLink("a")] }
        controller.turnOff()
    }

    /// Fix 2 (a): after a recovery the student listens under 30 s, pauses for a few minutes (not
    /// stale) and resumes, and the stream drops again within 30 s of playback. The pause closed the
    /// episode, so this is a new interruption with a fresh stream, not the browser (the episode
    /// was past its 90 s limit).
    @Test func aStudentPauseAfterARecoveryOpensANewEpisode() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = (0..<3).map { _ in .success(stream("a")) }
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failDuringPlayback(at: 100)
        await settle("recovered once") { world.player.plays.count == 2 }
        world.player.tick(at: 100)
        world.player.tick(at: 110)
        world.player.pause(at: 110)
        world.now = world.now.addingTimeInterval(300)
        world.player.tick(at: 110)
        world.player.failDuringPlayback(at: 125)
        await settle("recovered again") { world.player.plays.count == 3 }
        #expect(try world.player.play(2).startAt == 125)
        #expect(world.opened.isEmpty, "the student's pause was an interruption of its own")
        controller.turnOff()
    }

    /// Fix 2 (b), the loop guard: a stream that starts, plays a few seconds and dies, over and
    /// over, with nobody pausing, keeps spending one budget: four fresh streams, then the browser.
    @Test func aStreamThatStartsAndDiesWithoutAStudentPauseStillReachesTheBrowser() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = (0..<5).map { _ in .success(stream("a")) }
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        for round in 1...4 {
            world.player.tick(at: Double(100 * round))
            world.player.failDuringPlayback(at: Double(100 * round + 10))
            await settle("recovery \(round)") { world.player.plays.count == round + 1 }
        }
        world.player.tick(at: 500)
        world.player.failDuringPlayback(at: 510)
        await settle("browser opened") { world.opened == [playerLink("a")] }
        controller.turnOff()
    }

    /// Fix 2 (c): the end of the lecture also reports `.paused`, and is not the student's pause.
    @Test func theEndOfTheLectureIsNotAStudentPause() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = (0..<3).map { _ in .success(stream("a")) }
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failDuringPlayback(at: 100)
        await settle("recovered once") { world.player.plays.count == 2 }
        world.player.tick(at: 100)
        world.player.tick(at: 110)
        world.player.pause(at: 6_000)
        world.now = world.now.addingTimeInterval(RecordingStreamPolicy.episodeTimeout + 1)
        world.player.failDuringPlayback(at: 125)
        await settle("browser opened") { world.opened == [playerLink("a")] }
        controller.turnOff()
    }

    /// A Play of the same lecture during a backoff ends the wait right then and takes its
    /// "reopening" notice off, even when that Play never reaches the player (its lookup is still
    /// running): before, the wait woke up, failed its guard and left the notice and the pending
    /// state behind.
    @Test func aPlayDuringABackoffEndsTheWaitAndItsNotice() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a")), .success(stream("a"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failDuringPlayback(at: 400)
        await settle("first recovery") { world.player.plays.count == 2 }
        world.holdSleeps = true
        world.player.failDuringPlayback(at: 500)
        await settle("waiting") { world.sleeps == [1] && world.player.shownProblem == RecordingsController.reopeningMessage }
        let lookup = FakeRecmanBrowser.Gate()
        defer { lookup.release() }
        browser.streamGates["a"] = lookup
        controller.play(recording("a"))
        await settle("the new Play looking up") { lookup.isWaiting }
        #expect(world.player.shownProblem == nil, "the notice of the cancelled wait is still shown")
        world.holdSleeps = false
        await drainTasks()
        #expect(browser.streamCalls.count == 3, "the cancelled wait fetched nothing")
        lookup.release()
        controller.turnOff()
    }

    /// A recovery whose attempt is superseded while its fetch runs (the student pressed Play on
    /// the same lecture) takes its "reopening" notice off as it gives up; the window is still
    /// this lecture's, and nothing else would clear it before the new Play reaches the player.
    @Test func aSupersededAttemptTakesItsNoticeOff() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a")), .success(stream("a"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        let first = FakeRecmanBrowser.Gate()
        defer { first.release() }
        browser.streamGates["a"] = first
        world.player.failDuringPlayback(at: 400)
        await settle("recovery fetching") { first.isWaiting }
        #expect(world.player.shownProblem == RecordingsController.reopeningMessage)
        let second = FakeRecmanBrowser.Gate()
        defer { second.release() }
        controller.play(recording("a"))
        browser.streamGates["a"] = second
        first.release()
        await settle("the new Play looking up") { second.isWaiting }
        #expect(world.player.shownProblem == nil, "the notice of the superseded attempt is still shown")
        second.release()
        controller.turnOff()
    }

    /// Closing the window, playing another lecture, or turning Recordings off during a backoff
    /// cancels the wait: no further stream request, no browser, no banner for the old lecture, and
    /// nothing of it changes after. Guards against a recovery that outlives its lecture.
    @Test(arguments: ["the student closes the window", "another lecture", "Recordings is turned off"])
    func aBackoffEndsWithItsLecture(scenario name: String) async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a")), .success(stream("a"))]
        browser.streamResults["b"] = [.success(stream("b"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        // The first attempt is immediate; the second one waits.
        world.player.failDuringPlayback(at: 400)
        await settle("first recovery") { world.player.plays.count == 2 }
        world.holdSleeps = true
        world.player.failDuringPlayback(at: 500)
        await settle("waiting") { world.sleeps == [1] }
        #expect(world.player.plays.count == 2, "nothing fetched during the wait")

        switch name {
        case "the student closes the window": world.player.close()
        case "another lecture":
            controller.play(recording("b"))
            await settle("b playing") { world.player.plays.count == 3 }
        default: controller.turnOff()
        }
        world.holdSleeps = false
        await drainTasks()
        let aStreams = browser.streamCalls.filter { $0 == "stream a" }.count
        #expect(aStreams == 2, "no further stream request for a")
        #expect(world.opened.isEmpty)
        #expect(controller.openingProblem == nil)
        #expect(world.sleeps == [1], "no later attempt was scheduled")
        if name == "another lecture" { #expect(world.player.plays.last?.recordingID == "b") }
        controller.turnOff()
    }

    /// Enhanced audio survives a recovery that takes more than one attempt: each fresh stream
    /// gets its filter again, of the kind the student chose, and the selector stays on.
    @Test func enhancedAudioStaysOnAcrossSeveralRecoveries() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        let controller = await readyController()
        let lecture = await playing(controller, "audio")
        world.player.chooseAudio(.use(.levelled))
        let fresh = RecordingStream(url: URL(string: "https://media.example.test/fresh/\(lecture.id).m3u8")!, title: nil, duration: nil)
        browser.streamResults[lecture.id] = [.success(fresh), .success(fresh)]
        try #require(world.liveSessions.last).onFailure(.streamRefused)
        world.player.failDuringPlayback(at: 900, error: nil)
        await settle("first recovery") { world.liveSessions.count == 2 }
        // The fresh stream starts on Webex's own audio: fail it only once it is on the filter again.
        await settleOnTheFilter()
        try #require(world.liveSessions.last).onFailure(.network)
        world.player.failDuringPlayback(at: 950, error: nil)
        await settle("second recovery") { world.liveSessions.count == 3 }
        #expect(world.liveSessions.last?.kind == .levelled)
        #expect(world.liveSessions.last?.stream == fresh.url)
        #expect(world.player.audioState == .on(.levelled))
        #expect(world.opened.isEmpty)
        controller.turnOff()
    }

    /// A fresh stream that can't be found goes straight to the browser; a stream that never
    /// started does too, without asking for another one.
    /// Mutation: make `.beforeReady` map to `.freshStream` in `recovery(for:)`.
    @Test(arguments: ["fresh stream unavailable", "never started"])
    func recoveryEndsInTheBrowser(scenario name: String) async {
        defer { cleanUp() }
        browser.streamResults["a"] = name == "never started" ? [.success(stream("a"))] : [.success(stream("a")), .failure(RecmanBrowserError.playbackUnavailable)]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        if name == "never started" { world.player.failBeforeReady() } else { world.player.failDuringPlayback(at: 77) }
        await settle("browser opened") { world.opened == [playerLink("a")] }
        #expect(browser.streamCalls.count == (name == "never started" ? 1 : 2))
        #expect(world.player.plays.count == 1)
        controller.turnOff()
    }

    /// A mid-lecture failure whose recovery ends with neither a new stream nor the browser tells
    /// the paused player window why, not only the Recordings page (issue #197: a lecture started
    /// from the menu bar has no page, and its window just froze). Covers each way a recovery can
    /// end like that: Webex needs a confirmed email, the second failure's browser link can't be
    /// found (Polimi offline), and the Polimi session lapsing during the lookup.
    /// Mutations: drop the `reportStoppedLecture` call of the scenario (no problem shown);
    /// drop the `stillShowing` guard in it (not caught here: the window is open throughout).
    @Test(arguments: ["needs email", "browser link unavailable", "session lapsed"])
    func aRecoveryThatEndsWithNothingTellsThePlayerWindow(scenario name: String) async throws {
        defer { cleanUp() }
        switch name {
        case "needs email":
            browser.streamResults["a"] = [.success(stream("a")), .failure(RecmanBrowserError.needsEmail)]
        case "browser link unavailable":
            browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
            browser.playbackResults["a"] = .failure(RecmanBrowserError.unavailable)
        default:
            browser.streamResults["a"] = [.success(stream("a")), .failure(RecmanBrowserError.needsSignIn)]
        }
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failDuringPlayback(at: 300)
        if name == "browser link unavailable" {
            await settle("resumed once") { world.player.plays.count == 2 }
            world.player.failDuringPlayback(at: 400)
        }
        await settle("the window was told") { world.player.problems.contains { $0 != RecordingsController.reopeningMessage } }
        let expected: String = switch name {
        case "needs email": RecordingsProblem.playbackUnavailable.message.text
        case "browser link unavailable": RecordingsProblem.unavailable.message.text
        default: RecordingsController.signInToContinueMessage
        }
        #expect(world.player.problems.filter { $0 != RecordingsController.reopeningMessage } == [expected])
        #expect(world.player.isOpen, "the paused window stays, with the reason")
        #expect(world.opened.isEmpty)
        controller.turnOff()
    }

    /// A lecture that stops while the Polimi session is gone can't be recovered: its paused
    /// window says to sign in again (issue #197) instead of sitting frozen.
    /// Mutation: drop the `.duringPlayback` report in `playerFailed`'s access guard.
    @Test func aFailureWhileSignedOutTellsThePlayerWindow() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.needsSignIn)
        controller.refresh([course], selected: course)
        await settle("signed out") { controller.access == .needsSignIn(nil) }
        world.player.failDuringPlayback(at: 300)
        #expect(world.player.problems == [RecordingsController.signInToContinueMessage])
        controller.turnOff()
    }

    /// A recovery that runs with no Recordings page on screen does not leave the browser open
    /// (nothing at rest), and the lecture keeps playing. Mutation: remove `closesBrowserWhenIdle`.
    @Test func aRecoveryWithTheWindowClosedLeavesNoBrowserBehind() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        controller.windowClosed()
        await drainTasks()
        #expect(!browser.isOpen)

        world.player.failDuringPlayback(at: 500)
        await settle("resumed") { world.player.plays.count == 2 }
        await settle("browser closed again") { !browser.isOpen }
        #expect(world.player.isOpen)
        controller.turnOff()
    }

    // MARK: Polimi email

    private func savedEmail() throws -> String? { try savedSession()?.email }

    /// The confirmed address goes into the session file at once, with the cookies, and every
    /// later save (a visit with renewed cookies) keeps it. Guards against the address being
    /// dropped by the first save after it. Mutation: pass `email: nil` to `vault.save` in
    /// `saveSession` and the final expectation fails.
    @Test func theConfirmedEmailSurvivesLaterSaves() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        #expect(try savedEmail() == nil)
        #expect(controller.confirmEmail("  Mario.Rossi@mail.polimi.it ") == .saved)
        #expect(controller.confirmedEmail?.value == "mario.rossi@mail.polimi.it")
        await controller.settleSessionFile()
        #expect(try savedEmail() == "mario.rossi@mail.polimi.it")
        #expect(try savedSession()?.cookies.map(\.value) == ["fresh"], "the cookies are kept")

        browser.listResults[course.courseCode] = .success([recording("a")])
        browser.cookiesAfterListing = [FakeRecmanBrowser.cookie("SSO_LOGIN", value: "renewed")]
        controller.refresh([course], selected: course)
        await settle("renewed session saved") { (try? self.savedSession()?.cookies.first?.value) == "renewed" }
        #expect(try savedEmail() == "mario.rossi@mail.polimi.it")
        controller.turnOff()
    }

    /// Only Polimi addresses are accepted; an empty field removes the address; neither touches
    /// the file when nothing changes. Mutation: accept any address in `emailFieldState`.
    @Test func onlyPolimiAddressesAreAcceptedAndEmptyRemoves() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        #expect(controller.confirmEmail("mario@gmail.com") == .invalid)
        #expect(controller.confirmEmail("mario.rossi@polimi.it.evil.com") == .invalid)
        #expect(controller.confirmEmail("") == .unchanged)
        #expect(controller.confirmedEmail == nil)
        #expect(controller.confirmEmail("mario.rossi@polimi.it") == .saved)
        #expect(controller.confirmEmail("MARIO.ROSSI@polimi.it") == .unchanged, "the same address again")
        #expect(controller.confirmEmail("") == .cleared)
        #expect(controller.confirmedEmail == nil)
        await controller.settleSessionFile()
        #expect(try savedEmail() == nil)
        controller.turnOff()
    }

    /// The address is read from the saved session after a relaunch, without asking WeBeep, and
    /// the Play that follows sends it to the stream lookup. Mutation: skip the email in `adopt`.
    @Test func aSavedEmailIsReadAfterARelaunchAndUsedByPlay() async throws {
        defer { cleanUp() }
        try store.save(RecmanSessionCodec.encode([FakeRecmanBrowser.cookie("SSO_LOGIN", value: "saved")], ownerUserID: 42, email: "a.b@polimi.it", now: world.now))
        world.profileEmail = "someone.else@mail.polimi.it"
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = makeController(useDefault: true)
        controller.pageAppeared()
        await controller.prepareEmailField()
        #expect(controller.confirmedEmail?.value == "a.b@polimi.it")
        #expect(!controller.emailFromProfile)
        #expect(world.profileEmailCalls == 0, "no profile read when an address is already confirmed")
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        #expect(browser.streamEmails == ["a.b@polimi.it"])
        controller.turnOff()
    }

    /// Product decision (2026-10-11): the WeBeep profile's Polimi address is in use without a
    /// confirmation step, stored in the session file like a typed one, and Play sends it. A
    /// profile failure, no address or a non-Polimi address leave none, and Play still ends on the
    /// message. Replaces the earlier "only a suggestion" test. Mutation: drop
    /// `confirmedEmail = email` in `performEmailLookup` and the Polimi row fails (no address, no
    /// file email, Play gets nil).
    @Test(arguments: ["polimi address", "personal address", "no address"])
    func theProfileAddressIsUsedWithoutConfirmation(profile: String) async throws {
        defer { cleanUp() }
        world.profileEmail = switch profile {
        case "polimi address": "Mario.Rossi@mail.polimi.it"
        case "personal address": "mario@gmail.com"
        default: nil
        }
        let usable = profile == "polimi address"
        browser.streamResults["a"] = usable ? [.success(stream("a"))] : [.failure(RecmanBrowserError.needsEmail)]
        let controller = await readyController()
        await controller.prepareEmailField()
        #expect(world.profileEmailCalls == 1)
        #expect(controller.confirmedEmail?.value == (usable ? "mario.rossi@mail.polimi.it" : nil))
        #expect(controller.emailFromProfile == usable)
        await controller.settleSessionFile()
        #expect(try savedEmail() == (usable ? "mario.rossi@mail.polimi.it" : nil), "stored like a typed address")

        controller.play(recording("a"))
        if usable {
            await settle("a playing") { world.player.plays.count == 1 }
            #expect(browser.streamEmails == ["mario.rossi@mail.polimi.it"])
        } else {
            await settle("needs an email") { controller.openingProblem == .playbackUnavailable }
            #expect(browser.streamEmails == [nil])
            #expect(world.player.plays.isEmpty)
        }
        #expect(world.profileEmailCalls == 1, "the Play doesn't ask WeBeep again in the same epoch")
        controller.turnOff()
    }

    /// The first Play works without the Settings row ever appearing: Play itself takes the
    /// profile's address, once, and the save after the Play keeps it in the file. Guards against
    /// the lookup depending on the Settings view (the user's report: "Couldn't open this
    /// recording." until the address was confirmed by hand). Mutation: remove the `learnEmail()`
    /// call in `playNatively` and `streamEmails` is `[nil]`.
    @Test func theFirstPlayUsesTheProfileAddressWithoutSettings() async throws {
        defer { cleanUp() }
        world.profileEmail = "mario.rossi@mail.polimi.it"
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let controller = await readyController()
        #expect(world.profileEmailCalls == 0, "nothing is asked at rest")
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        #expect(browser.streamEmails == ["mario.rossi@mail.polimi.it"])
        #expect(controller.emailFromProfile)
        await settle("stored") { (try? self.savedEmail()) == "mario.rossi@mail.polimi.it" }
        controller.play(recording("a"))
        await settle("played again") { world.player.plays.count == 2 }
        #expect(world.profileEmailCalls == 1)
        controller.turnOff()
    }

    /// The student's choice beats the profile: an edited address is the one used, and a removed
    /// one stays removed, in this launch and after a relaunch (`emailDeclinedKey`), so the
    /// profile is never asked again for that account; entering an address again lifts it.
    /// Mutations: drop the `emailDeclined(by:)` guard in `performEmailLookup`, or the
    /// `defaults.set(owner, forKey: emailDeclinedKey)` in `setConfirmedEmail`, and the relaunch
    /// expectations fail; drop `forgetEmailOptOut()` for a new address and the last one fails.
    /// (In the same launch the removal is also covered by the epoch's single lookup.)
    @Test func theStudentsEditOrRemovalWinsOverTheProfile() async throws {
        defer { cleanUp() }
        world.profileEmail = "mario.rossi@mail.polimi.it"
        let controller = await readyController()
        await controller.prepareEmailField()
        #expect(controller.confirmedEmail?.value == "mario.rossi@mail.polimi.it")
        #expect(controller.confirmEmail("m.rossi@polimi.it") == .saved)
        #expect(!controller.emailFromProfile)
        #expect(controller.confirmEmail("") == .cleared)
        await controller.learnEmail()
        #expect(controller.confirmedEmail == nil, "no re-prefill after a removal")
        #expect(world.profileEmailCalls == 1)
        await controller.settleSessionFile()
        #expect(try savedEmail() == nil)
        #expect(defaults.integer(forKey: RecordingsController.emailDeclinedKey) == 42)

        let relaunched = makeController()
        relaunched.pageAppeared()
        await relaunched.prepareEmailField()
        #expect(relaunched.confirmedEmail == nil, "the removal survives a relaunch")
        #expect(world.profileEmailCalls == 1, "WeBeep is not asked for a removed address")
        #expect(relaunched.confirmEmail("a.b@polimi.it") == .saved)
        #expect(defaults.object(forKey: RecordingsController.emailDeclinedKey) == nil, "an address entered again lifts the removal")
        relaunched.turnOff()
    }

    /// A Play that starts while the Settings row's lookup is still waiting for WeBeep uses its
    /// answer instead of going on without an address or asking twice. Mutation: drop the shared
    /// `emailLookup` (always start a new lookup) and the Play gets nil.
    @Test func aPlayDuringTheSettingsLookupWaitsForIt() async throws {
        defer { cleanUp() }
        world.profileEmail = "mario.rossi@mail.polimi.it"
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = await readyController()
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        world.profileGate = gate
        let settings = Task { await controller.prepareEmailField() }
        await settle("profile read held") { gate.isWaiting }
        controller.play(recording("a"))
        await drainTasks()
        #expect(browser.streamCalls.isEmpty, "the Play waits for the address")
        gate.release()
        await settings.value
        await settle("a playing") { world.player.plays.count == 1 }
        #expect(browser.streamEmails == ["mario.rossi@mail.polimi.it"])
        #expect(world.profileEmailCalls == 1)
        controller.turnOff()
    }

    /// The Play log says where the address came from and never contains it.
    /// Mutation: return "confirmed" for every address in `emailDiagnosis` and the profile row fails.
    @Test func thePlayLogNamesTheAddressSourceOnly() throws {
        let email = try #require(PolimiEmail("mario.rossi@mail.polimi.it"))
        #expect(RecordingsController.emailDiagnosis(email, fromProfile: true) == "profile")
        #expect(RecordingsController.emailDiagnosis(email, fromProfile: false) == "confirmed")
        #expect(RecordingsController.emailDiagnosis(nil, fromProfile: true) == "none")
        for fromProfile in [true, false] {
            #expect(!RecordingsController.emailDiagnosis(email, fromProfile: fromProfile).contains("mario"))
        }
    }

    /// Typed before any session exists, the address waits in memory and the sign-in writes it.
    /// Mutation: drop `email:` from the save in `saveSession` (same as the survival test).
    @Test func anAddressConfirmedBeforeSigningInIsWrittenBySignIn() async throws {
        defer { cleanUp() }
        let controller = makeController(useDefault: true)
        controller.pageAppeared()
        await controller.prepareEmailField()
        #expect(controller.confirmEmail("a.b@polimi.it") == .saved)
        await controller.settleSessionFile()
        #expect(try store.load() == nil, "nothing to write into yet")
        controller.signIn()
        await settle("signed in and saved") { controller.access == .ready && (try? self.savedEmail()) == "a.b@polimi.it" }
        controller.turnOff()
    }

    /// An account change removes the address from memory and from the file.
    /// Mutation: skip `resetEmail()` in `discardSessionFile` and the first expectation fails.
    @Test func theEmailGoesWithTheSession() async throws {
        defer { cleanUp() }
        let controller = await readyController()
        #expect(controller.confirmEmail("a.b@polimi.it") == .saved)
        await controller.settleSessionFile()
        #expect(try savedEmail() == "a.b@polimi.it")
        world.owner = 7
        controller.webBeepAccountChanged(to: 7)
        #expect(controller.confirmedEmail == nil)
        #expect(!controller.emailFromProfile)
        await controller.settleSessionFile()
        #expect(try store.load() == nil)
        controller.turnOff()
    }

    /// A profile answer that arrives after an account change is dropped instead of becoming the
    /// next account's address, whether the Settings row or a Play asked. Mutation: remove the
    /// `epoch == emailEpoch` check after `fetchProfileEmail` in `performEmailLookup` and the
    /// address appears (and reaches the file).
    @Test(arguments: [false, true])
    func aLateProfileAnswerAfterAnAccountChangeIsDropped(fromPlay: Bool) async throws {
        defer { cleanUp() }
        let controller = await readyController()
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        world.profileGate = gate
        world.profileEmail = "previous.account@mail.polimi.it"
        var settings: Task<Void, Never>?
        if fromPlay {
            controller.play(recording("a"))
        } else {
            settings = Task { await controller.prepareEmailField() }
        }
        await settle("profile read held") { gate.isWaiting }
        world.owner = 7
        controller.webBeepAccountChanged(to: 7)
        gate.release()
        await settings?.value
        await drainTasks()
        #expect(controller.confirmedEmail == nil)
        #expect(!controller.emailFromProfile)
        #expect(browser.streamEmails.allSatisfy { $0 == nil })
        await controller.settleSessionFile()
        #expect(try store.load() == nil, "nothing of the old account's answer is written")
        controller.turnOff()
    }

    /// The form's pure rules. Mutation: return `.ready` for the confirmed address.
    @Test func theEmailFieldRules() {
        let confirmed = PolimiEmail("a.b@polimi.it")
        typealias Controller = RecordingsController
        #expect(Controller.emailFieldState(draft: "", confirmed: nil) == .empty)
        #expect(Controller.emailFieldState(draft: "  ", confirmed: nil) == .empty)
        #expect(Controller.emailFieldState(draft: "", confirmed: confirmed) == .removable)
        #expect(Controller.emailFieldState(draft: "A.B@polimi.it", confirmed: confirmed) == .confirmed)
        #expect(Controller.emailFieldState(draft: "c.d@polimi.it", confirmed: confirmed) == .ready(PolimiEmail("c.d@polimi.it")!))
        #expect(Controller.emailFieldState(draft: "c.d@gmail.com", confirmed: confirmed) == .invalid)
        #expect(Controller.emailFieldState(draft: "a.b", confirmed: nil) == .invalid)
    }

    /// `chooseRoot` puts the activation policy back only when it raised it and nothing else has
    /// changed it since, and hands it to an open lecture instead of dropping the Dock icon.
    /// Mutation: ignore `playerOpen` and the third row fails.
    @Test func thePanelPolicyOutcome() {
        typealias Controller = WeBeepAuthenticationController
        #expect(Controller.panelPolicyOutcome(previous: .accessory, current: .regular, playerOpen: false) == .restore)
        #expect(Controller.panelPolicyOutcome(previous: .accessory, current: .regular, playerOpen: true) == .handToPlayer)
        #expect(Controller.panelPolicyOutcome(previous: .regular, current: .regular, playerOpen: true) == .leave)
        #expect(Controller.panelPolicyOutcome(previous: .accessory, current: .accessory, playerOpen: false) == .leave)
        #expect(Controller.panelPolicyOutcome(previous: .accessory, current: .prohibited, playerOpen: false) == .leave)
    }

    @Test(arguments: ["stream", "link"])
    func closingThePlayerRejectsALateRecoveryFallback(stage: String) async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .failure(RecmanBrowserError.playbackUnavailable)]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        if stage == "stream" { browser.streamGates["a"] = gate }
        else { browser.playbackGates["a"] = gate }
        world.player.failDuringPlayback(at: 700)
        await settle("recovery held") { gate.isWaiting }
        world.player.close()
        controller.windowClosed()
        gate.release()
        await settle("recovery finished") { !browser.isOpen }
        #expect(world.opened.isEmpty)
        #expect(world.player.plays.count == 1)
        controller.turnOff()
    }

    /// The student resumes the paused window while the first recovery is still looking up a
    /// fresh stream, and the dead item fails again (RB-002 on #197: resuming re-arms the player's
    /// failure report). That second report must not queue a second recovery: when the fresh
    /// stream arrives the lecture goes on natively, with no browser and no closed window; when it
    /// doesn't, the browser opens once, not twice.
    /// Mutations: drop the pending-recovery check in `playerFailed` and "browser" opens it twice;
    /// drop it together with the item check in `recoverPlayback` (`start == lectureStarts`) and
    /// "fresh" also closes the recovered player and opens the browser. The item check alone is
    /// masked here by the pending-recovery check, which stops the second recovery first; it has
    /// its own test, `aStaleRecoveryNeverReplacesTheNewerItemOfTheSameLecture`.
    @Test(arguments: ["fresh", "browser"])
    func aSecondFailureDuringARecoveryQueuesNoSecondRecovery(outcome: String) async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = outcome == "fresh"
            ? [.success(stream("a")), .success(stream("a"))]
            : [.success(stream("a")), .failure(RecmanBrowserError.playbackUnavailable)]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.streamGates["a"] = gate
        world.player.failDuringPlayback(at: 700)
        await settle("recovery running") { gate.isWaiting }
        // Space on the paused window, then the same dead item fails again.
        world.player.failDuringPlayback(at: 700)
        gate.release()
        await settle("first recovery finished") { outcome == "fresh" ? world.player.plays.count == 2 : !world.opened.isEmpty }
        await drainTasks()
        if outcome == "fresh" {
            #expect(world.player.plays.count == 2, "the lecture did not go on natively")
            #expect(try world.player.play(1).startAt == 700)
            #expect(world.player.closes == 0, "a second recovery closed the recovered player")
            #expect(world.opened.isEmpty, "a second recovery opened the browser")
        } else {
            #expect(world.opened == [playerLink("a")], "the browser opened more than once")
        }
        controller.turnOff()
    }

    /// RB-101 on #197: the student presses Play again on the lecture already open; the old item
    /// fails during that lookup, so a recovery of the OLD item is queued and runs after the new
    /// item starts. The new item then fails before it is ready (its window closes), either while
    /// that stale recovery is still looking up a stream ("running") or in the very turn the new
    /// item starts, the stale recovery still queued ("queued"). The new item's failure must get
    /// its own recovery, here the browser: before the fix the pending-recovery check matched the
    /// lecture id alone, ignored the report, and the stale recovery then gave up (its item was
    /// replaced), leaving no window, no browser and no message.
    /// Mutations: drop the item comparison (`start == lectureStarts`) from the running half of
    /// the pending check in `playerFailed` and "running" never opens the browser; drop it from
    /// the queued half and "queued" never does.
    @Test(arguments: ["running", "queued"])
    func aFailureOfANewerItemIsRecoveredWhileAStaleRecoveryIsPending(stage: String) async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a")), .success(stream("a"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        // A known address, as after a first Play: the recovery goes straight to the stream lookup.
        world.profileEmail = "mario.rossi@mail.polimi.it"
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        let lookup = FakeRecmanBrowser.Gate()
        defer { lookup.release() }
        browser.streamGates["a"] = lookup
        // Play again on the open lecture; the old item dies while the new stream is looked up.
        controller.play(recording("a"))
        await settle("second Play looking up") { lookup.isWaiting }
        world.player.failDuringPlayback(at: 700)
        let staleRecovery = FakeRecmanBrowser.Gate()
        defer { staleRecovery.release() }
        // Swapped in the same turn: the released lookup already holds its own gate.
        if stage == "queued" {
            // Inside the turn the new item starts: the worker hasn't taken the stale recovery yet.
            world.player.afterPlay = {
                world.player.afterPlay = nil
                world.player.failBeforeReady()
            }
        }
        lookup.release()
        browser.streamGates["a"] = staleRecovery
        if stage == "running" {
            await settle("new item playing, stale recovery looking up") { world.player.plays.count == 2 && staleRecovery.isWaiting }
            world.player.failBeforeReady()
            staleRecovery.release()
        } else {
            await settle("new item started") { world.player.plays.count == 2 }
            staleRecovery.release()
        }
        await settle("the new item's failure recovered") { !world.opened.isEmpty || !world.player.problems.isEmpty }
        await drainTasks()
        #expect(world.opened == [playerLink("a")], "the new item's failure was swallowed")
        controller.turnOff()
    }

    /// The same Play-again race, but the new item plays fine: the stale recovery of the OLD item
    /// must not restart the lecture over it when its fresh stream arrives. Every other check of
    /// `recoverPlayback`'s `isCurrent` passes here (same Play, same lecture, its window open), so
    /// only the item check stops it.
    /// Mutation: drop `start == self.lectureStarts` from `isCurrent` and the player is handed a
    /// third item at the old failure point.
    @Test func aStaleRecoveryNeverReplacesTheNewerItemOfTheSameLecture() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a")), .success(stream("a"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        // A known address, as after a first Play: the recovery goes straight to the stream lookup.
        world.profileEmail = "mario.rossi@mail.polimi.it"
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        let lookup = FakeRecmanBrowser.Gate()
        defer { lookup.release() }
        browser.streamGates["a"] = lookup
        controller.play(recording("a"))
        await settle("second Play looking up") { lookup.isWaiting }
        world.player.failDuringPlayback(at: 700)
        let staleRecovery = FakeRecmanBrowser.Gate()
        defer { staleRecovery.release() }
        lookup.release()
        browser.streamGates["a"] = staleRecovery
        await settle("new item playing, stale recovery looking up") { world.player.plays.count == 2 && staleRecovery.isWaiting }
        staleRecovery.release()
        await settle("stale recovery finished") { browser.streamResults["a"]?.isEmpty == true }
        await drainTasks()
        #expect(world.player.plays.count == 2, "the stale recovery replaced the newer item")
        #expect(world.player.closes == 0)
        #expect(world.opened.isEmpty)
        controller.turnOff()
    }

    @Test(arguments: ["duringPlayback", "beforeReady"])
    func aNewPlayRejectsALateRecoveryLink(failure: String) async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .failure(RecmanBrowserError.playbackUnavailable)]
        browser.streamResults["b"] = [.success(stream("b"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.playbackGates["a"] = gate
        if failure == "beforeReady" { world.player.failBeforeReady() }
        else { world.player.failDuringPlayback(at: 700) }
        await settle("recovery link held") { gate.isWaiting }
        controller.play(recording("b"))
        controller.windowClosed()
        gate.release()
        await settle("b played") { world.player.plays.count == 2 }
        await settle("browser closed") { !browser.isOpen }
        #expect(world.player.plays.map(\.recordingID) == ["a", "b"])
        #expect(world.opened.isEmpty)
        controller.turnOff()
    }

    @Test(arguments: [false, true])
    func aFailedSessionDeletionCannotRestoreTheDiscardedSession(relaunch: Bool) async throws {
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); cleanUp() }
        let data = try RecmanSessionCodec.encode([FakeRecmanBrowser.cookie("SSO_LOGIN", value: "obsolete")], ownerUserID: 42, email: "obsolete@mail.polimi.it", now: world.now)
        try store.save(data)
        let orphan = folder.appendingPathComponent(".recordings-session-obsolete.tmp")
        try data.write(to: orphan)
        let controller = makeController()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        controller.setEnabled(false)
        await controller.settleSessionFile()
        #expect(try store.load() == data, "failed unlink leaves a readable obsolete session")
        await settle("deletion failure shown") { controller.sessionDeletionFailed }
        let next = relaunch ? makeController() : controller
        await next.settleSessionFile()
        await settle("deletion failure survives relaunch") { next.sessionDeletionFailed }
        next.setEnabled(true)
        await settle("fresh sign-in finishes") { next.access == .ready && !browser.isOpen }
        #expect(browser.openedWith == [[]])
        #expect(next.confirmedEmail == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        next.signIn()
        await settle("replacement session saved") { next.access == .ready && !browser.isOpen }
        await next.settleSessionFile()
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(!defaults.bool(forKey: RecordingsController.sessionDeletionPendingKey))
        #expect(!next.sessionDeletionFailed)
        #expect(try savedEmail() == nil)
        #expect(try savedSession()?.cookies.first?.value == "fresh")
        let reopened = makeController(useDefault: true)
        reopened.pageAppeared()
        await drainTasks()
        #expect(reopened.access == .ready, "a successfully saved replacement can be adopted again")
        reopened.turnOff()
        await reopened.settleSessionFile()
    }

    @Test func retryingFailedSessionDeletionRemovesTheResidue() async throws {
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); cleanUp() }
        try store.save(Data("synthetic-session".utf8))
        let controller = makeController()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        controller.setEnabled(false)
        await settle("deletion failure shown") { controller.sessionDeletionFailed }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        controller.retrySessionDeletion()
        await settle("deletion retried") { !controller.sessionDeletionFailed }
        #expect(try store.load() == nil)
        let relaunched = makeController()
        #expect(!relaunched.sessionDeletionFailed)
    }

    /// A discarded session whose deletion failed is deleted later: by the next controller (a
    /// relaunch, with nothing opened) or by the next session read of the same controller, and
    /// the discard flag is cleared only once the file is gone (#200). Guards the previous
    /// account's Polimi and Webex cookies and email staying on disk for good after turn-off.
    /// Mutations: drop `retryObsoleteSessionDeletion()` from `init` (relaunch keeps the file) or
    /// from `savedCookies` (same controller keeps it); clear the flag on any outcome (the flag
    /// is gone while the file is still there after the first failure).
    @Test(arguments: [false, true])
    func aFailedSessionDeletionIsRetriedLater(relaunch: Bool) async throws {
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); cleanUp() }
        let discardedKey = "io.github.tvaccari.beepbar.recordings-session-discarded.v1"
        try store.save(RecmanSessionCodec.encode([FakeRecmanBrowser.cookie("SSO_LOGIN", value: "obsolete")], ownerUserID: 42, email: "obsolete@mail.polimi.it", now: world.now))
        defaults.set(true, forKey: RecordingsController.enabledKey)
        let controller = makeController()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        controller.setEnabled(false)
        await controller.settleSessionFile()
        await drainTasks()
        #expect(try store.load() != nil, "fixture: the first unlink failed")
        #expect(defaults.bool(forKey: discardedKey), "a failed deletion keeps the flag")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)

        let next: RecordingsController
        if relaunch {
            next = makeController()
        } else {
            // The sign-in fails, so no new session replaces the file: only the retry removes it.
            browser.signInError = RecmanBrowserError.unrecognized
            next = controller
            next.setEnabled(true)
        }
        await settle("the obsolete file is deleted") { (try? store.load()) == nil }
        await next.settleSessionFile()
        await drainTasks()
        #expect(!defaults.bool(forKey: discardedKey), "a confirmed deletion clears the flag")
        if !relaunch { next.turnOff() }
    }

    /// A session saved while a newer sign-in starts (the generation moves, the vault epoch does
    /// not) still clears the discard flag, so the next launch keeps that session instead of
    /// deleting it as obsolete (RA-002 on #200). Before the fix the flag was cleared only when the
    /// generation was unchanged: it stayed set over the new file, and the relaunch's retry deleted
    /// it, costing the student one more "Accedi con Polimi".
    /// Mutation: require `generation == self.generation` again to clear the flag on `.saved`.
    @Test func aSaveFinishingDuringANewerSignInStillClearsTheDiscardFlag() async throws {
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); cleanUp() }
        let discardedKey = "io.github.tvaccari.beepbar.recordings-session-discarded.v1"
        // An earlier discard whose unlink failed: the obsolete file and the flag are both there.
        try store.save(RecmanSessionCodec.encode([FakeRecmanBrowser.cookie("SSO_LOGIN", value: "obsolete")], ownerUserID: 42, email: nil, now: world.now))
        defaults.set(true, forKey: discardedKey)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let controller = makeController()
        let firstSignIn = FakeRecmanBrowser.Gate()
        browser.signInGate = firstSignIn
        controller.setEnabled(true)
        await settle("first sign-in on screen") { firstSignIn.isWaiting }
        await controller.settleSessionFile()
        await drainTasks()
        #expect(defaults.bool(forKey: discardedKey), "fixture: every retry so far failed")
        // The disk works again; the sign-in's save is held mid-write by a slow disk.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        world.sessionFiles.hold(access: world.storeAccesses + 1)
        firstSignIn.release()
        await settle("the save is held by the slow disk") { world.sessionFiles.isHolding }

        // "Accedi con Polimi" again while the save is still writing: a new generation, no discard.
        let secondSignIn = FakeRecmanBrowser.Gate()
        defer { secondSignIn.release() }
        browser.signInGate = secondSignIn
        controller.signIn()
        await settle("second sign-in on screen") { secondSignIn.isWaiting }
        world.sessionFiles.release()
        await controller.settleSessionFile()
        await drainTasks()
        #expect(try savedSession()?.cookies.map(\.value) == ["fresh"], "fixture: the first sign-in's session was written")
        #expect(!defaults.bool(forKey: discardedKey), "the flag stayed set over a session saved in the current epoch")
        #expect(!defaults.bool(forKey: RecordingsController.sessionDeletionPendingKey), "a successful current-epoch save must clear the privacy deletion intent")
        #expect(!controller.sessionDeletionFailed, "a successful current-epoch save must clear the stale deletion warning")

        let relaunched = makeController()
        await relaunched.settleSessionFile()
        await drainTasks()
        #expect(try savedSession()?.cookies.map(\.value) == ["fresh"], "the next launch deleted a legitimate session")
        #expect(!relaunched.sessionDeletionFailed, "a legitimate saved session must not reopen with a deletion warning")
        #expect(!defaults.bool(forKey: RecordingsController.sessionDeletionPendingKey))
        controller.turnOff()
        await controller.settleSessionFile()
    }

    // MARK: Review follow-ups (#148)

    /// Closing the Settings window (or leaving the page) while a lecture recovery is running or
    /// waiting does not cancel it: the lecture resumes at its place and the browser then closes.
    /// Guards against a lecture left paused and silent with its one retry spent.
    /// Mutation: make `suspend()` always `invalidate()` and close the browser (drop the
    /// `hasRecovery` branch) and both variants stay at one play.
    @Test(arguments: ["running", "queued"])
    func aRecoveryOutlivesTheWindowClosing(scenario: String) async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        if scenario == "running" {
            browser.streamGates["a"] = gate
            world.player.failDuringPlayback(at: 700)
            await settle("recovery running") { gate.isWaiting }
        } else {
            browser.listResults[course.courseCode] = .success([])
            browser.listGates[course.courseCode] = gate
            controller.refresh([course], selected: course)
            await settle("listing held") { gate.isWaiting }
            world.player.failDuringPlayback(at: 700)
        }
        controller.windowClosed()
        gate.release()
        await settle("resumed after the window closed") { world.player.plays.count == 2 }
        #expect(try world.player.play(1).startAt == 700)
        await settle("browser closed again") { !browser.isOpen }
        #expect(world.player.isOpen)
        controller.turnOff()
    }

    /// A fresh Webex stream resumes the active lecture even if Recman's preview is down.
    @Test func recoveryUsesActivePlayerWithoutRevisitingArchive() async throws {
        defer { cleanUp() }
        var first = stream("a")
        first.player = playerLink("a")
        var renewed = stream("a")
        renewed.player = first.player
        browser.streamResults["a"] = [.success(first), .failure(RecmanBrowserError.unavailable)]
        browser.directRecovery = renewed
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        controller.windowClosed()
        world.player.failDuringPlayback(at: 700)
        await settle("a resumed") { world.player.plays.count == 2 }
        #expect(browser.recoveredPlayer == first.player)
        #expect(browser.calls.filter { $0 == "stream a" }.count == 1)
        #expect(try world.player.play(1).startAt == 700)
        controller.turnOff()
    }

    /// A player that cannot start opens its active link even when the archive is unavailable.
    @Test func failedStartOpensActivePlayerWithoutArchive() async {
        defer { cleanUp() }
        var first = stream("a")
        first.player = playerLink("a")
        browser.streamResults["a"] = [.success(first)]
        browser.playbackResults["a"] = .failure(RecmanBrowserError.unavailable)
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failBeforeReady()
        await settle("browser opened") { world.opened == [self.playerLink("a")] }
        #expect(!browser.calls.contains("play a"))
        controller.turnOff()
    }

    /// Switching audio keeps the active player's link for the next recovery.
    @Test func audioSwitchKeepsTheRecoveryPlayer() async throws {
        defer { cleanUp() }
        world.ffmpeg = fakeFFmpegPath
        var first = stream("a")
        first.player = playerLink("a")
        browser.streamResults["a"] = [.success(first), .failure(RecmanBrowserError.unavailable)]
        browser.directRecovery = first
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.chooseAudio(.use(.levelled))
        #expect(world.player.plays.count == 2)
        try #require(world.liveSessions.last).onFailure(.streamRefused)
        world.player.failDuringPlayback(at: 700)
        // `>=`: the recovered stream starts on Webex's audio and may switch to the filter at once.
        await settle("a resumed") { world.player.plays.count >= 3 }
        #expect(browser.recoveredPlayer == first.player)
        controller.turnOff()
    }

    /// Copy link on another recording leaves a waiting recovery alone; a new Play replaces it.
    /// Mutation: remove the `.recover` exception for copy in `open` and the lecture never resumes.
    @Test func copyingALinkDoesNotCancelARecovery() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        browser.playbackResults["c"] = .success(playerLink("c"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.listResults[course.courseCode] = .success([])
        browser.listGates[course.courseCode] = gate
        controller.refresh([course], selected: course)
        await settle("listing held") { gate.isWaiting }
        world.player.failDuringPlayback(at: 700)
        controller.copyLink(recording("c"))
        gate.release()
        await settle("link copied") { world.copied == [playerLink("c")] }
        await settle("recovery still ran") { world.player.plays.count == 2 }
        controller.turnOff()
    }

    /// PR #152 review P0: an address learned while no Polimi session exists yet (sign-in never
    /// finished) belongs to the WeBeep account signed in then. After an account change it must
    /// not be shown, written into the next account's session file or sent to Webex as its
    /// sign-in hint. Mutation: remove the `emailAccount` check in `webBeepAccountChanged` and the
    /// old address stays, is saved with the new session and reaches `stream`.
    @Test(arguments: ["profile", "typed"])
    func anAddressLearnedBeforeAnyPolimiSessionStaysWithItsAccount(source: String) async throws {
        defer { cleanUp() }
        browser.signInError = CancellationError()
        world.profileEmail = "previous.account@mail.polimi.it"
        let controller = makeController()
        controller.setEnabled(true)
        await settle("sign-in cancelled") { controller.access == .needsSignIn(nil) }
        if source == "profile" {
            await controller.prepareEmailField()
        } else {
            #expect(controller.confirmEmail("previous.account@mail.polimi.it") == .saved)
        }
        #expect(controller.confirmedEmail == PolimiEmail("previous.account@mail.polimi.it"))
        #expect(try store.load() == nil, "no session file yet: the address lives in memory only")

        world.owner = 7
        world.profileEmail = nil
        controller.webBeepAccountChanged(to: 7)
        #expect(controller.confirmedEmail == nil)
        #expect(!controller.emailFromProfile)

        browser.signInError = nil
        controller.signIn()
        await settle("signed in and closed") { controller.access == .ready && !browser.isOpen }
        await controller.settleSessionFile()
        #expect(try savedEmail() == nil, "the new account's session holds no address of the old one")
        controller.pageAppeared()
        controller.play(recording("a"))
        await settle("stream asked") { browser.streamCalls.count == 1 }
        #expect(browser.streamEmails == [nil])
        controller.turnOff()
    }

    /// Closing the window while a lecture recovery runs keeps the newer Play
    /// clicked meanwhile: the student asked for "b", and closing Settings doesn't cancel a Play
    /// (menu bar Play decision, 2026-10-12, which replaced the PR #152 review's "drop it"). The
    /// browser still closes once the superseding Play has run. Guards a Play pressed just before closing the
    /// window being silently lost. Mutations: drop the queued-Play case from `hasPlayOrRecovery`
    /// or let `dropQueuedOpenings` drop Plays ("b" is never streamed).
    @Test func closingTheWindowKeepsAPlayQueuedBehindARecovery() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        browser.streamResults["b"] = [.success(stream("b"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.streamGates["a"] = gate
        world.player.failDuringPlayback(at: 700)
        await settle("recovery running") { gate.isWaiting }
        controller.play(recording("b"))
        controller.windowClosed()
        #expect(controller.openingRecordingID == "b", "the kept Play keeps spinning")
        gate.release()
        await settle("b supersedes the recovery") { world.player.plays.count == 2 }
        await settle("browser closed") { !browser.isOpen }
        #expect(world.player.plays.map(\.recordingID) == ["a", "b"])
        #expect(world.opened.isEmpty)
        controller.turnOff()
    }

    /// PR #152 review P1, still true for the clicks that aren't a Play: closing the window while
    /// a recovery runs drops a Copy link (or Open in browser) clicked meanwhile and its spinner;
    /// nobody is looking, and it would otherwise open a browser or sign-in window afterwards.
    /// Mutation: remove `dropQueuedOpenings()` from `suspend` and "b"'s link is looked up.
    @Test func closingTheWindowDropsACopyQueuedBehindARecovery() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        browser.playbackResults["b"] = .success(URL(string: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/b")!)
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.streamGates["a"] = gate
        world.player.failDuringPlayback(at: 700)
        await settle("recovery running") { gate.isWaiting }
        controller.copyLink(recording("b"))
        #expect(controller.openingRecordingID == "b")
        controller.windowClosed()
        #expect(controller.openingRecordingID == nil, "the dropped click stops spinning")
        gate.release()
        await settle("a resumed") { world.player.plays.count == 2 }
        await settle("browser closed") { !browser.isOpen }
        #expect(!browser.playCalls.contains("play b"))
        #expect(world.copied.isEmpty)
        controller.turnOff()
    }

    /// PR #152 review P1: when the stream lookup fails after the archive gave the player link,
    /// the browser fallback opens that link instead of walking the archive again, on a Play and
    /// on a failed recovery. Mutation: drop `found:` from either `playerLink` call and the
    /// archive is asked (`play a` appears) — and fails here, since it has no link to give.
    @Test(arguments: ["play", "recovery"])
    func aStreamFailureAfterTheLinkOpensThatLink(path: String) async {
        defer { cleanUp() }
        let failure = RecmanStreamFailure(player: playerLink("a"), underlying: RecmanBrowserError.playbackUnavailable)
        browser.streamResults["a"] = path == "play" ? [.failure(failure)] : [.success(stream("a")), .failure(failure)]
        let controller = await readyController()
        controller.play(recording("a"))
        if path == "recovery" {
            await settle("a playing") { world.player.plays.count == 1 }
            world.player.failDuringPlayback(at: 700)
        }
        await settle("browser opened") { world.opened == [playerLink("a")] }
        #expect(browser.playCalls.isEmpty, "the archive is not walked a second time")
        #expect(controller.openingProblem == nil)
        controller.turnOff()
    }

    /// The wrapper never changes the decision, on a Play or a recovery: a missing email found
    /// after the link shows its sentence, a lapsed Polimi session asks for a sign-in, and a
    /// cancellation stays silent — none opens the browser or walks the archive. Mutation: throw
    /// or decide on the wrapper instead of `streamFailureCause(error).cause` (either path) and
    /// the problem becomes `unrecognized`, the sign-in isn't asked or cancellation shows an error.
    @Test(arguments: ["play", "recovery"], ["needsEmail", "needsSignIn", "cancelled"])
    func aWrappedReportedFailureIsStillReported(path: String, cause: String) async {
        defer { cleanUp() }
        let underlying: Error = switch cause {
        case "needsEmail": RecmanBrowserError.needsEmail
        case "needsSignIn": RecmanBrowserError.needsSignIn
        default: CancellationError()
        }
        let failure = Result<RecordingStream, Error>.failure(RecmanStreamFailure(player: playerLink("a"), underlying: underlying))
        browser.streamResults["a"] = path == "play" ? [failure] : [.success(stream("a")), failure]
        let controller = await readyController()
        controller.play(recording("a"))
        if path == "recovery" {
            await settle("a playing") { world.player.plays.count == 1 }
            world.player.failDuringPlayback(at: 700)
        }
        await settle("stream answered") { browser.streamCalls.count == (path == "play" ? 1 : 2) }
        switch cause {
        case "needsEmail":
            await settle("sentence shown") { controller.openingProblem == .playbackUnavailable }
        case "needsSignIn":
            await settle("sign-in asked") { controller.access == .needsSignIn(nil) }
        default:
            await drainTasks()
            #expect(controller.openingProblem == nil)
            #expect(controller.access == .ready)
        }
        #expect(world.opened.isEmpty)
        #expect(browser.playCalls.isEmpty)
        controller.turnOff()
    }

    /// PR #152 review: with no WeBeep account known (expired token at launch) a typed address is
    /// refused, since it could only end up with whichever account signs in next, and the Settings
    /// field is disabled (`canConfirmEmail`). Mutation: drop the owner check in `canConfirmEmail`
    /// and the address is kept and later sent for account 7.
    @Test func anAddressIsRefusedWhileNoAccountIsKnown() async throws {
        defer { cleanUp() }
        browser.signInError = CancellationError()
        let controller = makeController()
        controller.setEnabled(true)
        await settle("sign-in cancelled") { controller.access == .needsSignIn(nil) }
        #expect(controller.canConfirmEmail)
        world.owner = nil
        #expect(!controller.canConfirmEmail, "the Settings field is disabled and says why")
        #expect(controller.confirmEmail("someone.else@mail.polimi.it") == .unchanged)
        #expect(controller.confirmedEmail == nil)
        world.owner = 7
        controller.webBeepAccountChanged(to: 7)
        browser.signInError = nil
        controller.signIn()
        await settle("signed in and closed") { controller.access == .ready && !browser.isOpen }
        controller.pageAppeared()
        controller.play(recording("a"))
        await settle("stream asked") { browser.streamCalls.count == 1 }
        #expect(browser.streamEmails == [nil])
        controller.turnOff()
    }

    /// The controller's plumbing to the player: no player until a Play, and a policy handed over
    /// reaches it. Mutation: make `keepPolicyAfterLecture` do nothing.
    @Test func thePolicyHandOverReachesTheOpenPlayer() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = await readyController()
        #expect(!controller.isPlayerOpen)
        controller.keepPolicyAfterLecture(.accessory)
        #expect(world.playersMade == 0, "asking about the player never creates it")
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        #expect(controller.isPlayerOpen)
        controller.keepPolicyAfterLecture(.accessory)
        #expect(world.player.adoptedPolicies == [.accessory])
        controller.turnOff()
    }

    /// A saved session of another account found when it is read closes the player and forgets
    /// the places and the address removal, like any account change. Mutation: remove
    /// `closePlayerForIdentityChange()`, `forgetResumePoints()` or `forgetEmailOptOut()` from the
    /// owner-mismatch branch of `adopt`.
    @Test func aSessionOfAnotherAccountFoundOnReadClosesThePlayer() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.pause(at: 1_800)
        #expect(defaults.data(forKey: resumeKey) != nil)
        defaults.set(42, forKey: RecordingsController.emailDeclinedKey)
        controller.windowClosed()
        await drainTasks()
        try store.save(RecmanSessionCodec.encode([FakeRecmanBrowser.cookie("SSO_LOGIN", value: "other")], ownerUserID: 9, now: world.now))
        controller.signIn()
        await settle("player closed by the mismatch") { world.player.closes == 1 }
        await settle("signed in again") { controller.access == .ready }
        #expect(defaults.object(forKey: resumeKey) == nil)
        #expect(resumeWrites() == 2, "one write, one removal: the close's report wrote nothing")
        #expect(defaults.object(forKey: RecordingsController.emailDeclinedKey) == nil)
    }

    /// A stream that dies mid-lecture stores where it stopped at once, from the `.failed`
    /// checkpoint alone, with no pause or close after it: if the student then quits, the place
    /// survives. Guards against handling only some checkpoint reasons now that reports carry one.
    /// Mutation: in `currentPlayer` ignore checkpoints whose reason is `.failed` and nothing is
    /// stored.
    @Test func aFailureMidLectureStoresThePlaceAtOnce() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        #expect(resumeWrites() == 0)

        world.player.failDuringPlayback(at: 1_234)
        #expect(resumeWrites() == 1, "written by the failure's own report")
        #expect(try storedResumePoints()?.position(for: RecordingsStudyState.identity(recording("a"))) == 1_234)
        await settle("resumed") { world.player.plays.count == 2 }
        controller.turnOff()
    }

    /// While the Polimi session is gone nothing can look a stream up: a lecture that stops is
    /// left alone and its one retry is not spent, so after signing in again it still recovers.
    /// Mutation: insert into `recoveredLectures` in `playerFailed` again (before the access
    /// guard) and the last expectation fails.
    @Test func aFailureWhileSignedOutDoesNotSpendTheRetry() async throws {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .success(stream("a"))]
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.needsSignIn)
        controller.refresh([course], selected: course)
        await settle("signed out") { controller.access == .needsSignIn(nil) }
        // The sign-in below reloads the page's courses: let that succeed.
        browser.listResults[course.courseCode] = .success([])
        world.player.failDuringPlayback(at: 300)
        await drainTasks()
        #expect(browser.streamCalls == ["stream a"])
        #expect(world.opened.isEmpty)
        #expect(world.player.isOpen, "the paused window stays")

        controller.signIn()
        await settle("signed in") { controller.access == .ready }
        world.player.failDuringPlayback(at: 99)
        await settle("recovered after signing in") { world.player.plays.count == 2 }
        #expect(try world.player.play(1).startAt == 99)
        controller.turnOff()
    }

    /// A lecture that never starts while the Polimi session is gone says so instead of doing
    /// nothing. Mutation: remove the `openingProblem` line in the `access == .ready` guard.
    @Test func aFailureToStartWhileSignedOutSaysSo() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a"))]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.needsSignIn)
        controller.refresh([course], selected: course)
        await settle("signed out") { controller.access == .needsSignIn(nil) }
        world.player.failBeforeReady()
        await settle("problem shown") { controller.openingProblem == .playbackUnavailable }
        #expect(world.opened.isEmpty)
        controller.turnOff()
    }

    /// The profile is asked once per session: an empty or failed answer is not asked again at
    /// every Settings appearance. Mutation: reset `suggestionAttempted` after the answer.
    @Test func theProfileIsAskedOncePerSession() async {
        defer { cleanUp() }
        world.profileEmail = nil
        let controller = await readyController()
        await controller.prepareEmailField()
        await controller.prepareEmailField()
        await controller.prepareEmailField()
        #expect(world.profileEmailCalls == 1)
        controller.turnOff()
    }

    /// A recovery that needs the email (removed meanwhile) shows the product-decision sentence
    /// and does not open Webex in the browser; the window stays. Mutation: remove the `needsEmail`
    /// branch in `recoverPlayback` and the browser opens.
    @Test func aRecoveryWithoutAnEmailOpensNoWebexPage() async {
        defer { cleanUp() }
        browser.streamResults["a"] = [.success(stream("a")), .failure(RecmanBrowserError.needsEmail)]
        browser.playbackResults["a"] = .success(playerLink("a"))
        let controller = await readyController()
        controller.play(recording("a"))
        await settle("a playing") { world.player.plays.count == 1 }
        world.player.failDuringPlayback(at: 400)
        await settle("problem shown") { controller.openingProblem == .playbackUnavailable }
        #expect(controller.openingProblem?.message.text == "Non è stato possibile aprire questa registrazione.")
        #expect(world.opened.isEmpty)
        #expect(browser.playCalls.isEmpty)
        #expect(world.player.isOpen)
        controller.turnOff()
    }

    /// A session file that could not be read when the app looked (a disk error) still has its
    /// email afterwards: the next sign-in's save keeps what the file holds instead of writing
    /// "none" over it. Mutation: pass `keepingFileEmail: false` in `saveSession`.
    /// (Needs permissions to be enforced, so it does not hold when run as root.)
    @Test func anUnreadableSessionKeepsItsEmailThroughTheNextSave() async throws {
        defer { cleanUp() }
        try store.save(RecmanSessionCodec.encode([FakeRecmanBrowser.cookie("SSO_LOGIN", value: "saved")], ownerUserID: 42, email: "a.b@polimi.it", now: world.now))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sessionFile.path)
        let controller = makeController(useDefault: true)
        controller.pageAppeared()
        await settle("unreadable file asks for a sign-in") { controller.access == .needsSignIn(nil) }
        let gate = FakeRecmanBrowser.Gate()
        defer { gate.release() }
        browser.signInGate = gate
        controller.signIn()
        await settle("sign-in held") { gate.isWaiting }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sessionFile.path)
        gate.release()
        await settle("signed in") { controller.access == .ready }
        await controller.settleSessionFile()
        #expect(try savedEmail() == "a.b@polimi.it")
        #expect(try savedSession()?.cookies.map(\.value) == ["fresh"])
        controller.turnOff()
    }
}

/// Reads a `Result` in an `#expect`. Above the account-controller suite, so the isolated seen
/// fixture (`scripts/recordings-seen-isolated-tests.py`), which keeps only this part of the
/// file, still has it.
private extension Result {
    var isSuccess: Bool { if case .success = self { true } else { false } }
    var failure: Failure? { if case .failure(let error) = self { error } else { nil } }
}

/// Recordings through the real account controller: disconnecting, switching university and a
/// different WeBeep account all delete the Polimi session, even one saved in an earlier launch.
@MainActor
struct RecordingsAccountTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("recordings-account-\(UUID().uuidString)", isDirectory: true)

    private var store: RecordingsSessionStore {
        let folder = root.appendingPathComponent("support", isDirectory: true)
        return RecordingsSessionStore { folder }
    }

    private func session(owner: Int) throws -> Data {
        try RecmanSessionCodec.encode([FakeRecmanBrowser.cookie("SSO_LOGIN")], ownerUserID: owner)
    }

    @Test func privacySettingsFindPendingStudyDeletionOutsidePolimi() async {
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = WeBeepAuthenticationController.throwawayDefaults()
        defaults.set(true, forKey: RecordingsController.studyDeletionPendingKey)
        let controller = WeBeepAuthenticationController(testRootURL: root.appendingPathComponent("sync"), defaults: defaults, recordingsStore: store, site: MoodleSite.unipd[0])
        #expect(controller.recordingsIfCreated == nil)
        #expect(controller.recordingsForPrivacy != nil)
        #expect(controller.recordingsIfCreated != nil)
        await controller.recordings.settleSessionFile()
    }

    @Test func disconnectingOrSwitchingUniversityDeletesThePolimiSession() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = WeBeepAuthenticationController.throwawayDefaults()
        defaults.set(true, forKey: RecordingsController.enabledKey)
        try store.save(session(owner: 1))
        let controller = WeBeepAuthenticationController(testRootURL: root.appendingPathComponent("sync"), deleteCredential: {}, defaults: defaults, recordingsStore: store)
        // Not touched in this launch: the sign-out must still find and delete the session.
        #expect(controller.recordingsIfCreated == nil)

        await controller.signOut()
        #expect(!controller.hasStoredCredential)
        await controller.recordings.settleSessionFile()
        #expect(try store.load() == nil)
        #expect(defaults.object(forKey: RecordingsController.enabledKey) == nil)
        #expect(!controller.recordings.isEnabled)

        // Switching university, with nothing connected, drops whatever is saved too.
        try store.save(session(owner: 1))
        controller.selectSite(MoodleSite.unipd[0])
        await controller.recordings.settleSessionFile()
        #expect(try store.load() == nil)
    }

    /// A failed disconnect keeps the account, and with it the Recordings switch and session.
    @Test func aFailedDisconnectKeepsTheSession() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = WeBeepAuthenticationController.throwawayDefaults()
        defaults.set(true, forKey: RecordingsController.enabledKey)
        let saved = try session(owner: 1)
        try store.save(saved)
        let controller = WeBeepAuthenticationController(testRootURL: root.appendingPathComponent("sync"), deleteCredential: { throw CredentialStorageError.write }, defaults: defaults, recordingsStore: store)
        await controller.signOut()
        #expect(controller.hasStoredCredential)
        #expect(try store.load() == saved)
        #expect(defaults.bool(forKey: RecordingsController.enabledKey))
    }

    /// The account controller tells Recordings who is signed in to WeBeep: a session saved for
    /// another account (used while the account was unknown) is dropped once WeBeep answers.
    /// The local Moodle answers user id 7 (`MoodleRecordingProtocol`).
    @Test func signingInToAnotherWeBeepAccountDropsTheSession() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let sync = root.appendingPathComponent("sync", isDirectory: true)
        try FileManager.default.createDirectory(at: sync, withIntermediateDirectories: true)
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: sync.path)
        let token = MoodleRecordingProtocol.register(courses: [(1, "Course")])
        let vault = CredentialVault(read: { _ in token }, write: { _ in })
        let defaults = WeBeepAuthenticationController.throwawayDefaults()
        defaults.set(true, forKey: RecordingsController.enabledKey)
        try store.save(session(owner: 9))
        let browser = FakeRecmanBrowser()
        let key = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
        browser.listResults[key.courseCode] = .success([])
        let controller = WeBeepAuthenticationController(testRootURL: sync, database: database, rootID: rootID, apiClient: MoodleRecordingProtocol.makeClient(), credentialVault: vault, defaults: defaults, recordingsStore: store, recordingsBrowser: { browser })

        let recordings = controller.recordings
        recordings.pageAppeared()
        recordings.refresh([key], selected: key)
        for _ in 0..<15_000 where recordings.listing(for: key)?.recordings == nil { try await Task.sleep(for: .milliseconds(1)) }
        #expect(browser.openedWith == [["SSO_LOGIN"]])
        #expect(try store.load() != nil)

        await controller.completeLoginForTesting(moodleLoginCallback(token: token))
        #expect(controller.courseLoadError == nil)
        await recordings.settleSessionFile()
        #expect(try store.load() == nil)
        #expect(recordings.access == .needsSignIn(nil))
        #expect(!browser.isOpen)
    }

    /// Disconnecting through the account controller closes an open lecture and forgets the
    /// places stored for it. Mutation: remove `closePlayerForIdentityChange()` or
    /// `forgetResumePoints()` from `turnOff`. (A university change calls the same `turnOff`.)
    @Test func disconnectingClosesThePlayerAndForgetsPlaces() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = WeBeepAuthenticationController.throwawayDefaults()
        defaults.set(true, forKey: RecordingsController.enabledKey)
        try store.save(session(owner: 1))
        let browser = FakeRecmanBrowser()
        let player = FakeRecordingPlayer()
        let url = URL(string: "https://nfg1wss.webex.com/nbr/a/hls.m3u8")!
        browser.streamResults["a"] = [.success(RecordingStream(url: url, title: nil, duration: nil))]
        let controller = WeBeepAuthenticationController(testRootURL: root.appendingPathComponent("sync"), deleteCredential: {}, defaults: defaults, recordingsStore: store, recordingsBrowser: { browser })
        controller.recordingsPlayerForTesting = { player }
        let recordings = controller.recordings
        recordings.pageAppeared()
        let recording = RecmanRecording(id: "a", courseCode: "058167", academicYear: 2026, title: "Lezione a", recordedAt: Date(timeIntervalSince1970: 1_790_000_000), kind: "Lezione", duration: "90 min", size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/x?transfer_id=a")!)
        recordings.play(recording)
        for _ in 0..<15_000 where player.plays.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        #expect(player.plays.count == 1)
        player.pause(at: 1_800)
        #expect(defaults.data(forKey: RecordingsController.resumePointsKey) != nil)

        await controller.signOut()
        #expect(player.closes == 1)
        #expect(!player.isOpen)
        #expect(defaults.data(forKey: RecordingsController.resumePointsKey) == nil)
        await recordings.settleSessionFile()
    }

    /// A different account signing in clears the previous account's stored places even when
    /// nothing created Recordings in this launch; the same account's are kept.
    /// Mutation: remove `forgetResumePoints(in:notOwnedBy:)` from `siteInfo.didSet`.
    @Test(arguments: [9, 7])
    func anAccountChangeForgetsPlacesEvenWithoutRecordings(storedOwner: Int) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let sync = root.appendingPathComponent("sync", isDirectory: true)
        try FileManager.default.createDirectory(at: sync, withIntermediateDirectories: true)
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: sync.path)
        let token = MoodleRecordingProtocol.register(courses: [(1, "Course")])
        let vault = CredentialVault(read: { _ in token }, write: { _ in })
        let defaults = WeBeepAuthenticationController.throwawayDefaults()
        var points = RecordingResumePoints(owner: storedOwner)
        points.apply(.remember(100), for: "2026:058167:a")
        defaults.set(try PropertyListEncoder().encode(points), forKey: RecordingsController.resumePointsKey)
        defaults.set(storedOwner, forKey: RecordingsController.emailDeclinedKey)
        let controller = WeBeepAuthenticationController(testRootURL: sync, database: database, rootID: rootID, apiClient: MoodleRecordingProtocol.makeClient(), credentialVault: vault, defaults: defaults, recordingsStore: store)
        #expect(controller.recordingsIfCreated == nil)

        // The local Moodle answers user id 7 (`MoodleRecordingProtocol`).
        await controller.completeLoginForTesting(moodleLoginCallback(token: token))
        #expect(controller.recordingsIfCreated == nil)
        #expect((defaults.data(forKey: RecordingsController.resumePointsKey) != nil) == (storedOwner == 7))
        #expect((defaults.object(forKey: RecordingsController.emailDeclinedKey) != nil) == (storedOwner == 7))
    }

    /// The profile address is asked only when WeBeep lists the function for this token, and the
    /// listed case returns the address (so the unlisted nil is not a broken fixture).
    /// Mutation: drop the `availableFunctions` check in `profileEmail` and the unlisted case
    /// sends the request.
    @Test(arguments: [true, false])
    func theProfileAddressIsAskedOnlyWhenWeBeepListsIt(listed: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (controller, token) = try await signedInAccount(userID: 7, email: "mario.rossi@mail.polimi.it", listed: listed)
        let address = await controller.profileEmailForTesting()
        #expect(address == (listed ? "mario.rossi@mail.polimi.it" : nil))
        let asked = MoodleRecordingProtocol.requests(token: token).contains { $0.function == WeBeepAPIClient.ownEmailFunction }
        #expect(asked == listed)
    }

    /// An address that arrives after another WeBeep account signed in is not offered: it is the
    /// previous account's. Mutation: return `address` without comparing `siteInfo?.userID` in
    /// `profileEmail` and the late answer is returned.
    @Test func aProfileAddressArrivingAfterAnAccountChangeIsDropped() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (controller, token) = try await signedInAccount(userID: 7, email: "mario.rossi@mail.polimi.it", listed: true)
        MoodleRecordingProtocol.holdEmails(token: token)
        let lookup = Task { await controller.profileEmailForTesting() }
        for _ in 0..<15_000 where MoodleRecordingProtocol.heldEmailCount(token: token) == 0 { try await Task.sleep(for: .milliseconds(1)) }
        #expect(MoodleRecordingProtocol.heldEmailCount(token: token) == 1)

        let other = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 8)
        await controller.completeLoginForTesting(moodleLoginCallback(token: other))
        MoodleRecordingProtocol.releaseEmails(token: token)
        #expect(await lookup.value == nil)
    }

    /// The course picture for Now Playing arrives for the account that asked; one that arrives
    /// after another account signed in is dropped (it is the previous account's). Guards against
    /// a late picture of account A showing in account B's player.
    /// Mutation: drop the `apiClient === client, siteInfo?.userID == userID` guard in
    /// `courseImage` and the late picture is returned. The picture request's own 10 s timeout is
    /// replaced by a generous timeout (`courseImageRequestTimeout`, test seam of #243): the
    /// answer is held across a login, and on a loaded machine the real timeout ran out first and
    /// the test got a timeout error instead of the guard's refusal. The request being held is
    /// awaited from the mock, not polled.
    @Test(.timeLimit(.minutes(2))) func aCoursePictureArrivingAfterAnAccountChangeIsDropped() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (controller, token) = try await signedInAccount(userID: 7, email: "mario.rossi@mail.polimi.it", listed: false, courseImageTimeout: 300)
        let picture = URL(string: "https://webeep.polimi.it/webservice/pluginfile.php/1/course/overviewfiles/a.png")!
        let delivered = try await controller.courseImageForTesting(picture)
        #expect(delivered == Data([1, 2, 3]), "the same account gets its picture")

        MoodleRecordingProtocol.holdCourseImages(token: token)
        let fetch = Task { try await controller.courseImageForTesting(picture) }
        defer { fetch.cancel(); MoodleRecordingProtocol.releaseCourseImages(token: token) }
        let held = await MoodleRecordingProtocol.waitUntilCourseImageHeld(token: token)
        guard held else { Issue.record("course image request did not reach the fixture"); return }
        #expect(MoodleRecordingProtocol.heldCourseImageCount(token: token) == 1)
        let other = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 8)
        await controller.completeLoginForTesting(moodleLoginCallback(token: other))
        MoodleRecordingProtocol.releaseCourseImages(token: token)
        // The identity guard's own refusal: any other failure (a timeout, a 404) would let this
        // pass with the guard removed. A cancelled request also surfaces as `CancellationError`,
        // so if an account change ever cancels the request, this no longer isolates the guard.
        let late = await fetch.result
        #expect(throws: CancellationError.self, "the previous account's picture was delivered") { try late.get() }
    }

    /// A controller signed in to the local Moodle as `userID`, whose profile holds `email`.
    private func signedInAccount(userID: Int, email: String, listed: Bool, courseImageTimeout: TimeInterval? = nil) async throws -> (WeBeepAuthenticationController, String) {
        let sync = root.appendingPathComponent("sync", isDirectory: true)
        try FileManager.default.createDirectory(at: sync, withIntermediateDirectories: true)
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: sync.path)
        let token = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: userID)
        MoodleRecordingProtocol.setProfileEmail(token: token, email, listed: listed)
        let current = OSAllocatedUnfairLock(initialState: token)
        let vault = CredentialVault(read: { _ in current.withLock { $0 } }, write: { new in current.withLock { $0 = new } })
        let client = MoodleRecordingProtocol.makeClient(courseImageTimeout: courseImageTimeout)
        let controller = WeBeepAuthenticationController(testRootURL: sync, database: database, rootID: rootID, apiClient: client, credentialVault: vault, defaults: WeBeepAuthenticationController.throwawayDefaults(), recordingsStore: store)
        await controller.completeLoginForTesting(moodleLoginCallback(token: token))
        #expect(controller.courseLoadError == nil)
        return (controller, token)
    }

}

/// What the player's audio selector shows and does in each state of a lecture's enhanced audio.
@MainActor
struct AudioSelectorPresentationTests {
    /// Every state shows the three segments in order (Off, Levelled voice, Isolated voice) with
    /// exactly the right one selected and the right actions: a kind playing is selected; Off and
    /// a failure select Off (a failure leaves both kinds enabled, since choosing one tries
    /// again, and the kinds' tooltips carry the reason and that); without ffmpeg every segment
    /// is disabled and the tooltips say how to get it. Guards against a wrong segment selected
    /// (the lecture would look filtered when it is not), a kind that cannot be retried after a
    /// failure, a segment enabled without ffmpeg, and a reason nobody can read.
    @Test func eachStateShowsItsSelection() throws {
        #expect(RecordingPlayerPolicy.audioSelector(nil) == nil)
        let off = AudioEnhancementKind?.none, levelled = AudioEnhancementKind?.some(.levelled), isolated = AudioEnhancementKind?.some(.isolated)
        let feature = tr("Audio migliorato", "Enhanced audio")
        let base = try #require(RecordingPlayerPolicy.audioSelector(.off(preferred: .isolated)))
        #expect(base.label == feature)
        #expect(base.segments.map(\.symbol) == ["waveform.slash", "waveform", "person.wave.2"])
        #expect(base.segments.map(\.label) == [tr("Spento", "Off"), tr("Voce livellata", "Levelled voice"), tr("Voce isolata", "Isolated voice")])
        #expect(base.segments.map(\.toolTip) == base.segments.map { "\(feature): \($0.label)" })

        let offState = try #require(RecordingPlayerPolicy.audioSelector(.off(preferred: .levelled)))
        #expect(offState.selected == 0)
        #expect(offState.segments.map(\.action) == [.use(off), .use(levelled), .use(isolated)])
        for kind in AudioEnhancementKind.allCases {
            let on = try #require(RecordingPlayerPolicy.audioSelector(.on(kind)))
            #expect(on.selected == (kind == .levelled ? 1 : 2))
            #expect(on.segments.map(\.action) == [.use(off), .use(levelled), .use(isolated)])
        }
        let failed = try #require(RecordingPlayerPolicy.audioSelector(.failed(BilingualText("motivo", "reason"), preferred: .levelled)))
        #expect(failed.selected == 0)
        #expect(failed.segments.map(\.action) == [.use(off), .use(levelled), .use(isolated)])
        #expect(failed.segments[0].toolTip == "\(feature): \(tr("Spento", "Off"))\nmotivo")
        for index in 1...2 {
            #expect(failed.segments[index].toolTip == "\(feature): \(failed.segments[index].label)\nmotivo " + tr("Fai clic per riprovare.", "Click to try again."))
        }
        let missing = try #require(RecordingPlayerPolicy.audioSelector(.needsFFmpeg))
        #expect(missing.selected == 0)
        #expect(missing.segments.map(\.action) == [nil, nil, nil])
        #expect(missing.segments.allSatisfy { $0.toolTip.hasSuffix(tr("Per l'audio migliorato installa ffmpeg (brew install ffmpeg)", "Enhanced audio needs ffmpeg (brew install ffmpeg)")) })
    }

    /// A stored kind is read back; an absent or unrecognised one is `.isolated`, what the
    /// switch did before there was a choice. Guards against a student who had it on hearing
    /// something else after updating, and against a raw value that does not round-trip.
    @Test func theStoredKindResolvesWithIsolatedAsTheDefault() {
        #expect(RecordingsController.resolveEnhancedAudioKind(nil) == .isolated)
        #expect(RecordingsController.resolveEnhancedAudioKind("garbage") == .isolated)
        #expect(RecordingsController.resolveEnhancedAudioKind("") == .isolated)
        for kind in AudioEnhancementKind.allCases {
            #expect(RecordingsController.resolveEnhancedAudioKind(kind.rawValue) == kind)
        }
    }
}


/// The pure decisions about a stream that stopped or may have expired (#241): one table per
/// question, so the thresholds and classes can be edited and read in one place.
@Suite struct RecordingStreamPolicyTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Stale = paused 10 minutes or more, or woken after the pause began; never while playing.
    /// Fails if the threshold moves, the wake rule goes, or a playing lecture counts as paused.
    @Test func staleness() {
        typealias P = RecordingStreamPolicy
        #expect(!P.isStale(pausedSince: nil, lastWake: t0, now: t0.addingTimeInterval(9_999)))
        #expect(!P.isStale(pausedSince: t0, lastWake: nil, now: t0.addingTimeInterval(P.staleAfterPause - 1)))
        #expect(P.isStale(pausedSince: t0, lastWake: nil, now: t0.addingTimeInterval(P.staleAfterPause)))
        #expect(P.isStale(pausedSince: t0, lastWake: t0.addingTimeInterval(5), now: t0.addingTimeInterval(6)))
        #expect(!P.isStale(pausedSince: t0, lastWake: t0.addingTimeInterval(-5), now: t0.addingTimeInterval(6)), "a wake before the pause says nothing about this pause")
    }

    /// Every status and error class, including AVFoundation's wrapper around the real cause.
    @Test func recoverableCauses() {
        typealias P = RecordingStreamPolicy
        // recoverable: the refused-address statuses (the same four as LiveAudioFailure.streamRefused) and every 5xx.
        for status in [401, 403, 404, 410, 500, 501, 502, 503, 504, 599] { #expect(P.classify(RecordingStreamError.http(status)) == .recoverable, "\(status)") }
        // unclassified: any other status.
        for status in [400, 402, 405, 429, 451, 499] { #expect(P.classify(RecordingStreamError.http(status)) == .unclassified, "\(status)") }
        #expect(P.classify(RecordingStreamError.stale) == .recoverable)
        #expect(P.classify(RecordingStreamError.stalled) == .recoverable)
        for code in [NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed] {
            #expect(P.classify(NSError(domain: NSURLErrorDomain, code: code)) == .recoverable, "\(code)")
        }
        // permanent: only the addresses the player cannot open.
        for code in [NSURLErrorBadURL, NSURLErrorUnsupportedURL] {
            #expect(P.classify(NSError(domain: NSURLErrorDomain, code: code)) == .permanent, "\(code)")
        }
        #expect(P.classify(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)) == .unclassified)
        #expect(P.classify(nil) == .unclassified)
        #expect(P.classify(NSError(domain: "Other", code: 1)) == .unclassified)
        #expect(P.Cause.recoverable.attemptLimit == 4 && P.Cause.unclassified.attemptLimit == 1 && P.Cause.permanent.attemptLimit == 0)
        // AVFoundation: -11800 on top, the transport error underneath.
        let wrapped = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)])
        #expect(P.classify(wrapped) == .recoverable)
        let wrappedTwice = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -12660, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)])])
        #expect(P.classify(wrappedTwice) == .recoverable)
        // Real Webex expiry can look like this, with no status and no URL error: unclassified, one fresh stream.
        #expect(P.classify(NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -12660)])) == .unclassified)
        // A permanent cause under AVFoundation's wrapper is still found.
        #expect(P.classify(NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL)])) == .permanent)
    }

    /// The error log's HTTP status wins over AVFoundation's opaque error; no status keeps it.
    @Test func theLoggedStatusIsTheCause() {
        let opaque = NSError(domain: AVFoundationErrorDomain, code: -11800)
        #expect(RecordingStreamPolicy.cause(error: opaque, httpStatus: 403) as? RecordingStreamError == .http(403))
        #expect((RecordingStreamPolicy.cause(error: opaque, httpStatus: 0) as NSError?) == opaque)
        #expect((RecordingStreamPolicy.cause(error: opaque, httpStatus: nil) as NSError?) == opaque)
    }

    /// No wait before attempt 1, then 1, 3, 8 s before attempts 2 to 4, none after; the budget
    /// needs attempts and age.
    @Test func delaysAndBudget() {
        typealias P = RecordingStreamPolicy
        #expect(P.delay(beforeAttempt: 1) == 0)
        #expect(P.delay(beforeAttempt: 2) == 1)
        #expect(P.delay(beforeAttempt: 3) == 3)
        #expect(P.delay(beforeAttempt: 4) == 8)
        #expect(P.delay(beforeAttempt: 5) == nil)
        #expect(P.delay(beforeAttempt: 0) == nil)
        #expect(P.mayRetry(attemptsUsed: 3, episodeAge: 0))
        #expect(!P.mayRetry(attemptsUsed: 4, episodeAge: 0))
        #expect(!P.mayRetry(attemptsUsed: 0, episodeAge: P.episodeTimeout))
        #expect(P.stallThreshold == 15)
    }
}

// MARK: Polimi sign-in expired notification record (#295)

/// How the controller keeps the per-account record behind the "sign-in expired" notification:
/// armed by a working session, spent by the student's own sign-in, removed with the identity.
extension RecordingsControllerTests {
    private var record: RecordingsSessionExpiryNotice.Record? { RecordingsController.expiryNotice(in: defaults) }

    /// Proves a successful sign-in arms the account that signed in, so its next expiry is notified.
    /// Mutation: drop `armExpiryNotice(afterSignIn: true)` and the record stays nil.
    @Test func aSuccessfulSignInArmsTheRecord() async {
        defer { cleanUp() }
        let controller = makeController(useDefault: true)
        controller.signIn()
        await settle("signed in") { controller.access == .ready && !browser.isOpen }
        #expect(record == RecordingsSessionExpiryNotice.Record(owner: 42, phase: .armed))
    }

    /// Proves a saved session arms the record only when it is PROVEN: a listing that succeeds arms
    /// (an account with no record, and a spent one alike), a listing that fails with "sign in
    /// again" arms nothing and leaves a spent record spent. Merely finding cookies must not arm
    /// (a session that never worked must not later be reported as expired). Mutation: arm in
    /// `answerInitialSessionCheck` when cookies are found, and the failing cases turn red.
    @Test(arguments: [(false, true), (true, true), (false, false), (true, false)])
    func aSessionArmsTheRecordOnlyOnceItReachedTheArchive(spent: Bool, works: Bool) async throws {
        defer { cleanUp() }
        try saveSession(owner: 42)
        if spent { RecordingsController.setExpiryNotice(.init(owner: 42, phase: .spent), in: defaults) }
        browser.listResults[course.courseCode] = works ? .success([recording("a")]) : .failure(RecmanBrowserError.needsSignIn)
        let controller = makeController(useDefault: true)
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("the listing ends") { works ? controller.listing(for: course)?.recordings != nil : controller.access == .needsSignIn(nil) }
        await drainTasks()
        if works {
            #expect(record == RecordingsSessionExpiryNotice.Record(owner: 42, phase: .armed))
        } else {
            #expect(record == (spent ? RecordingsSessionExpiryNotice.Record(owner: 42, phase: .spent) : nil))
        }
    }

    /// Proves the student starting the sign-in while expired spends this expiry, even when they
    /// give up (the sign-in fails): nothing is notified for an expiry they already know.
    @Test func startingTheSignInYourselfSpendsTheExpiry() async {
        defer { cleanUp() }
        RecordingsController.setExpiryNotice(.init(owner: 42, phase: .armed), in: defaults)
        let controller = makeController(useDefault: true)
        browser.signInError = CancellationError()
        controller.signIn()
        await settle("cancelled") { controller.access == .needsSignIn(nil) }
        #expect(record?.phase == .armed)
        browser.signInError = RecmanBrowserError.unavailable
        controller.signIn()
        await settle("failed") { controller.access == .needsSignIn(.unavailable) }
        #expect(record?.phase == .spent)
    }

    /// Proves turning Recordings off (the same path as logout and a university change) removes the
    /// record, and that an account change removes another account's record without a controller.
    @Test func theRecordGoesWithTheIdentity() async {
        defer { cleanUp() }
        RecordingsController.setExpiryNotice(.init(owner: 42, phase: .armed), in: defaults)
        let controller = makeController(useDefault: true)
        controller.setEnabled(false)
        #expect(record == nil)

        RecordingsController.setExpiryNotice(.init(owner: 42, phase: .armed), in: defaults)
        RecordingsController.forgetExpiryNotice(in: defaults, notOwnedBy: 42)
        #expect(record != nil)
        RecordingsController.forgetExpiryNotice(in: defaults, notOwnedBy: 43)
        #expect(record == nil)
    }

    /// Proves jobs that never ask Polimi can't arm the record: with a saved session that doesn't
    /// work (listing refused), a manual Webex lesson's copy-link and a link served from memory
    /// leave it empty. Mutation: arm after any successful job (the old behavior) and this fails.
    @Test func jobsThatNeverAskedPolimiDoNotArmTheRecord() async throws {
        defer { cleanUp() }
        try saveSession(owner: 42)
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.needsSignIn)
        browser.playbackResults["x"] = .success(URL(string: "https://politecnicomilano.webex.com/x")!)
        let controller = makeController(useDefault: true)
        let manualLink = "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/0123456789abcdef0123456789abcdef"
        let lesson = try controller.addManualLesson(link: manualLink, title: "", courseName: "").get()
        controller.copyLink(lesson.recording)
        await settle("manual link copied") { !world.copied.isEmpty }
        await drainTasks()
        #expect(browser.playCalls.isEmpty)
        #expect(record == nil, "a manual lesson never asked the archive")

        // A link from memory: first fetched (the archive answered, armed), then cleared and copied again.
        controller.copyLink(recording("x"))
        await settle("archive link copied") { world.copied.count == 2 }
        #expect(record?.phase == .armed, "an archive-backed link proves the session")
        RecordingsController.setExpiryNotice(nil, in: defaults)
        controller.copyLink(recording("x"))
        await settle("cached link copied") { world.copied.count == 3 }
        await drainTasks()
        #expect(browser.playCalls == ["play x"], "the second copy came from memory")
        #expect(record == nil, "a cached link never asked the archive")
    }

    /// Proves a listing that the archive answers arms the record even from a spent one.
    @Test func anArchiveListingArmsFromSpent() async throws {
        defer { cleanUp() }
        try saveSession(owner: 42)
        RecordingsController.setExpiryNotice(.init(owner: 42, phase: .spent), in: defaults)
        browser.listResults[course.courseCode] = .success([recording("a")])
        let controller = makeController(useDefault: true)
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("listed") { controller.listing(for: course)?.recordings != nil }
        #expect(record?.phase == .armed)
    }
}
