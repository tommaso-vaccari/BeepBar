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
@testable import BeepbarEngine
import enum BeepbarApp.LiveAudioFailure
import class BeepbarApp.LiveAudioSession

/// A Recman browser that answers from a script. An operation can be held at a gate, so a test can
/// act while it is in flight (turn the feature off, close the window) and then let the answer
/// arrive late, as a slow Polimi page would.
@MainActor final class FakeRecmanBrowser: RecordingsBrowser {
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

    func renewWebexTicket(email: PolimiEmail) async throws { calls.append("renew") }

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
    private(set) var raised = 0
    func raise() { if isOpen { raised += 1 } }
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

    /// The stream never starts: the window closes itself, without `onClose`, and then the failure is reported.
    /// `RecordingPlayerControllerTests` pins this order on the real player (#918 A10-F01).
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
class CountingDefaults: UserDefaults {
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
final class MemoryCountingDefaults: CountingDefaults {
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
