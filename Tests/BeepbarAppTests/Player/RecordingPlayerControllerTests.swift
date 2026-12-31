import AppKit
@preconcurrency import AVFoundation
import Foundation
import SwiftUI
import Testing
import BeepbarCore
@testable import BeepbarEngine
@testable import BeepbarApp

/// The native recordings player (issue #148, package C). The player must exist only while it is
/// used (quiet at rest), keep a single window, stop and release everything on close, and report a
/// failed stream once, in the right phase, so the Recordings flow can resume or fall back to the
/// browser. Every test injects a `present` that does nothing and a fake activation policy, so no
/// window reaches the screen and the test process never becomes a regular, active app.
///
/// AVKit is deliberately not imported here either: the view is reached as `NSView` and through
/// key-value coding, exactly as the app does.
@MainActor
@Suite(.serialized)
struct RecordingPlayerControllerTests {
    /// Records activation-policy changes instead of applying them to the test process.
    @MainActor final class FakePolicy {
        var policy: NSApplication.ActivationPolicy
        var changes: [NSApplication.ActivationPolicy] = []
        init(_ policy: NSApplication.ActivationPolicy) { self.policy = policy }
        var control: ActivationPolicyControl {
            ActivationPolicyControl(current: { self.policy }, set: { self.policy = $0; self.changes.append($0) })
        }
    }

    /// Every controller gets throwaway defaults, so no test reads or writes the real speed
    /// preference.
    private func makeController(policy: FakePolicy = FakePolicy(.accessory),
                                makePlayerView: @escaping @MainActor () -> NSView? = AVKitLoader.makePlayerView,
                                makePlayer: @escaping @MainActor () -> AVPlayer = { AVPlayer() },
                                frameAutosaveName: String? = nil,
                                defaults: UserDefaults = PlayerTestDefaults.throwaway(),
                                notificationCenter: NotificationCenter = .default,
                                toggleFullScreen: @escaping @MainActor (NSWindow) -> Void = { _ in }) -> RecordingPlayerController {
        RecordingPlayerController(present: { _ in }, makePlayerView: makePlayerView, makePlayer: makePlayer, activationPolicy: policy.control,
                                  frameAutosaveName: frameAutosaveName, defaults: defaults, notificationCenter: notificationCenter,
                                  toggleFullScreen: toggleFullScreen, nowPlaying: SilentNowPlaying())
    }

    private static func player(of view: NSView?) -> AVPlayer? {
        view?.value(forKey: "player") as? AVPlayer
    }

    // MARK: Lifetime

    /// `init` creates nothing and changes no app state: no window, view or AVPlayer until the
    /// first Play. Guards against building the player eagerly, which would cost every user at
    /// launch.
    @Test func initCreatesNothing() {
        let policy = FakePolicy(.accessory)
        let controller = makeController(policy: policy)
        #expect(controller.isOpen == false)
        #expect(controller.window == nil)
        #expect(controller.playerView == nil)
        #expect(controller.player == nil)
        #expect(policy.changes.isEmpty)
    }

    /// Play opens one window titled after the recording, with the player attached to its view; a
    /// second Play reuses that window and player and only replaces the item and the title. Guards
    /// against a second window (two lectures playing at once) or a leaked first player.
    @Test func aSecondPlayReusesTheWindowAndReplacesTheItem() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        controller.play(media, title: "Lezione 1", cookies: [])
        let window = try #require(controller.window)
        let player = try #require(controller.player)
        let firstItem = try #require(player.currentItem)
        #expect(controller.isOpen)
        #expect(window.pageTitle == "Lezione 1")
        #expect(window.contentView is NSHostingView<LecturePlayerWindowContent>)
        #expect(Self.player(of: controller.playerView) === player)
        // A Play starts on the short start-up buffer (`PlaybackPreparePolicy.startUpForwardBuffer`).
        #expect(firstItem.preferredForwardBufferDuration == PlaybackPreparePolicy.startUpForwardBuffer)

        controller.play(media, title: "Lezione 2", cookies: [])
        #expect(controller.window === window)
        #expect(controller.player === player)
        #expect(player.currentItem !== firstItem)
        #expect(player.currentItem != nil)
        #expect(window.pageTitle == "Lezione 2")
        controller.close()
    }

    /// A prepared item (`prepare`) loads with no window, no player of the lecture and no sound, and the
    /// Play of the same stream and recording takes that very item over; a Play of anything else drops
    /// it and builds its own. Mutations: build a new item in `play` always (the identity check
    /// fails); open a window in `prepare` (`window` is not nil).
    @Test func aPreparedItemIsTakenOverByThePlayOfTheSameStream() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        controller.prepare(media, startAt: nil, recordingID: "Lezione 1")
        let item = try #require(controller.preparedItem)
        #expect(controller.window == nil && controller.player == nil && !controller.isOpen, "preparing opened the player")

        controller.play(media, title: "Lezione 1", cookies: [])
        #expect(controller.player?.currentItem === item, "the Play built a new item")
        #expect(controller.preparedItem == nil)
        controller.close()

        controller.prepare(media, startAt: nil, recordingID: "Lezione 1")
        let other = try #require(controller.preparedItem)
        controller.play(media, title: "Lezione 2", cookies: [])
        #expect(controller.player?.currentItem !== other, "another lecture took a prepared item")
        #expect(controller.preparedItem == nil, "the item stayed prepared after a Play of another lecture")
        controller.close()
    }

    /// A preparation never survives what it was prepared for: `discardPrepared` empties it, a prepare of
    /// another stream replaces it, and a resume position that changed means a new item.
    @Test func aPreparationIsDroppedWhenReplacedDiscardedOrMoved() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        controller.prepare(media, startAt: 120, recordingID: "a")
        let first = try #require(controller.preparedItem)
        controller.prepare(media, startAt: 120, recordingID: "a")
        #expect(controller.preparedItem === first, "the same preparation was rebuilt")
        controller.prepare(media, startAt: 120, recordingID: "b")
        #expect(controller.preparedItem !== first)
        controller.discardPrepared()
        #expect(controller.preparedItem == nil)

        controller.prepare(media, startAt: 120, recordingID: "a")
        let moved = try #require(controller.preparedItem)
        controller.play(media, title: "a", cookies: [], startAt: 300)
        #expect(controller.player?.currentItem !== moved, "an item loaded at another position was reused")
        controller.close()
    }

    /// The start-up forward buffer returns to its ordinary size once playback moved and the lift delay
    /// passed: asked of the injected sleeper, no real wait. The audio swap never gets the short buffer.
    @Test func theStartUpBufferIsRestoredAfterTheFirstFrame() async throws {
        let media = try await TestMedia.shared.url()
        let lifter = LiftSleeper()
        let controller = RecordingPlayerController(present: { _ in }, makePlayerView: AVKitLoader.makePlayerView, activationPolicy: FakePolicy(.accessory).control,
                                                   frameAutosaveName: nil, defaults: PlayerTestDefaults.throwaway(), sleep: { try await lifter.sleep($0) },
                                                   toggleFullScreen: { _ in }, nowPlaying: SilentNowPlaying(), qualityLiftDelay: 3)
        defer { controller.close() }
        controller.play(media, title: "Lezione", cookies: [])
        let item = try #require(controller.player?.currentItem)
        #expect(item.preferredForwardBufferDuration == PlaybackPreparePolicy.startUpForwardBuffer)
        for _ in 0..<300_000 where lifter.requests.isEmpty { await Task.yield() }
        try #require(lifter.requests.contains(3), "the lift was never scheduled (playback never started)")
        lifter.release()
        for _ in 0..<300_000 where item.preferredForwardBufferDuration != RecordingPlayerController.forwardBufferDuration { await Task.yield() }
        #expect(item.preferredForwardBufferDuration == RecordingPlayerController.forwardBufferDuration)

        controller.exactResumeForNextPlay = true
        controller.play(media, title: "Lezione", cookies: [], startAt: 20)
        #expect(controller.player?.currentItem?.preferredForwardBufferDuration == RecordingPlayerController.forwardBufferDuration, "a swap of audio started on the short buffer")
    }

    /// `bringToFront` restores a minimized player window and orders it front through `present`,
    /// on a real `NSWindow` (issue #193: `NSApp.activate()` alone left it in the Dock, so a menu
    /// Play of the open lecture looked dead), and does nothing once the player is closed.
    /// Mutations: drop the `deminiaturize` (stays minimized when `present` is a no-op, as here);
    /// drop the `present` call (never presented).
    @Test func bringToFrontRestoresAMinimizedWindow() async throws {
        let media = try await TestMedia.shared.url()
        var presented: [NSWindow] = []
        let controller = RecordingPlayerController(present: { presented.append($0) }, makePlayerView: { FakePlayerView() },
                                                   activationPolicy: FakePolicy(.accessory).control, frameAutosaveName: nil,
                                                   defaults: PlayerTestDefaults.throwaway(), toggleFullScreen: { _ in }, nowPlaying: SilentNowPlaying())
        defer { controller.close() }
        controller.play(media, title: "Lezione", cookies: [])
        let window = try #require(controller.window)
        presented.removeAll()
        // On screen without activating the test process, then into the Dock.
        window.orderFront(nil)
        window.miniaturize(nil)
        for _ in 0..<3_000 where !window.isMiniaturized { try await Task.sleep(for: .milliseconds(5)) }
        try #require(window.isMiniaturized, "the window server must minimize the window for this test to mean anything")

        controller.bringToFront()
        // AppKit restores the window asynchronously (the Dock animation).
        for _ in 0..<3_000 where window.isMiniaturized { try await Task.sleep(for: .milliseconds(5)) }
        #expect(window.isMiniaturized == false)
        #expect(presented.count == 1 && presented.first === window)

        controller.close()
        controller.bringToFront()
        #expect(presented.count == 1, "a closed player has nothing to bring forward")
    }

    /// macOS defaults sleep prevention off: every newly created player must opt in, including
    /// one opened after closing the previous lecture. AVFoundation owns the playback assertion.
    @Test func videoPlaybackPreventsIdleSleepAcrossReplacementAndReopen() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController(makePlayerView: { FakePlayerView() }, makePlayer: {
            let player = AVPlayer()
            player.preventsDisplaySleepDuringVideoPlayback = false
            return player
        })
        defer { controller.close() }
        controller.play(media, title: "Lezione 1", cookies: [])
        let first = try #require(controller.player)
        #expect(first.preventsDisplaySleepDuringVideoPlayback)
        controller.play(media, title: "Lezione 2", cookies: [])
        #expect(controller.player === first)
        #expect(first.preventsDisplaySleepDuringVideoPlayback)
        controller.close()
        #expect(first.rate == 0)
        #expect(first.currentItem == nil)
        controller.play(media, title: "Lezione 3", cookies: [])
        let reopened = try #require(controller.player)
        #expect(reopened !== first)
        #expect(reopened.preventsDisplaySleepDuringVideoPlayback)
    }

    /// `close()` releases the AVPlayer, its view, its item and the window, and is idempotent.
    /// Guards against a closed player keeping AVFoundation (and its buffers) alive at rest.
    @Test func closeReleasesEverythingAndIsIdempotent() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        weak var weakPlayer: AVPlayer?
        weak var weakView: NSView?
        weak var weakWindow: NSWindow?
        weak var weakItem: AVPlayerItem?
        autoreleasepool {
            controller.play(media, title: "Lezione", cookies: [])
            weakPlayer = controller.player
            weakView = controller.playerView
            weakWindow = controller.window
            weakItem = controller.player?.currentItem
            controller.close()
        }
        #expect(controller.isOpen == false)
        controller.close()
        #expect(controller.isOpen == false)
        try await Self.expectReleased { weakPlayer == nil && weakView == nil && weakWindow == nil && weakItem == nil }
    }

    /// The user closing the window (its close button ends in `windowWillClose`) releases exactly
    /// what `close()` does, and a later `close()` is harmless. Guards against the common path,
    /// closing with the red button, leaving the player playing or retained.
    @Test func closingTheWindowReleasesEverything() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        weak var weakPlayer: AVPlayer?
        weak var weakView: NSView?
        weak var weakWindow: NSWindow?
        autoreleasepool {
            controller.play(media, title: "Lezione", cookies: [])
            weakPlayer = controller.player
            weakView = controller.playerView
            weakWindow = controller.window
            controller.window?.close()
        }
        // The close finishes one main-actor turn after `windowWillClose` (#241).
        try await Self.waitUntil { !controller.isOpen }
        await Self.settle()
        #expect(controller.isOpen == false)
        #expect(controller.player == nil)
        controller.close()
        try await Self.expectReleased { weakPlayer == nil && weakView == nil && weakWindow == nil && controller.window == nil }
    }

    /// Closing stops playback even for a player someone else still holds: paused and emptied, so
    /// no sound or download can outlive the window. Covers both `close()` and the user closing
    /// the window. Guards against relying on deallocation alone to stop the stream.
    @Test(arguments: [false, true]) func closingStopsAPlayerStillHeld(byUser: Bool) async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        controller.play(media, title: "Lezione", cookies: [])
        let player = try #require(controller.player)
        #expect(player.rate != 0)
        if byUser { controller.window?.close() } else { controller.close() }
        // A user close stops playback on the hop that follows `windowWillClose` (#241).
        if byUser {
            try await Self.waitUntil { player.currentItem == nil }
            await Self.settle()
        }
        #expect(player.rate == 0)
        #expect(player.currentItem == nil)
    }

    /// Closing detaches the player from the view and the view from the window, so AVFoundation is
    /// released even while something else (AppKit's window list, a close animation) still holds
    /// the window or the view. Guards against the player's lifetime silently depending on when
    /// AppKit lets go of its views.
    @Test func closingDetachesThePlayerFromAWindowStillHeld() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        weak var weakPlayer: AVPlayer?
        var heldWindow: NSWindow?
        var heldView: NSView?
        autoreleasepool {
            controller.play(media, title: "Lezione", cookies: [])
            weakPlayer = controller.player
            heldWindow = controller.window
            heldView = controller.playerView
            controller.close()
        }
        #expect(Self.player(of: heldView) == nil)
        #expect(heldWindow?.contentView == nil)
        #expect(heldWindow?.delegate == nil)
        try await Self.expectReleased { weakPlayer == nil }
        withExtendedLifetime((heldWindow, heldView)) {}
    }

    /// When the user closes the window, `windowWillClose` only hops to the main actor (#241): the
    /// hop stops playback, and the view leaves the window on the turn after that, once AppKit has
    /// finished closing it (as the configuration window does). Guards against tearing the
    /// content view out mid-close, or releasing it inside the callback itself.
    @Test func aUserCloseDetachesTheViewOnTheNextTurn() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        controller.play(media, title: "Lezione", cookies: [])
        let window = try #require(controller.window)
        let view = try #require(controller.playerView)
        window.close()
        // Nothing has happened inside the callback: the hop has not run yet.
        #expect(controller.isOpen)
        // One yield runs the hop queued by `windowWillClose` (playback stops) and returns here
        // before the release it queues.
        await Task.yield()
        #expect(Self.player(of: view) == nil)
        #expect(window.contentView is NSHostingView<LecturePlayerWindowContent>)
        try await Self.expectReleased { window.contentView == nil && window.delegate == nil && controller.window == nil }
    }

    /// After closing, Play starts over with a new window and player. Guards against teardown
    /// leaving the controller unable to play again.
    @Test(arguments: [false, true]) func playAfterCloseStartsOver(byUser: Bool) async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        controller.play(media, title: "Uno", cookies: [])
        let first = controller.window
        if byUser { first?.close() } else { controller.close() }
        controller.play(media, title: "Due", cookies: [])
        #expect(controller.isOpen)
        #expect(controller.window != nil && controller.window !== first)
        #expect(controller.player?.currentItem != nil)
        #expect(Self.player(of: controller.playerView) === controller.player)
        // The previous window's deferred release must not take the new one with it.
        let second = controller.window
        // The release has run once the old window has lost its content.
        try await Self.waitUntil { first?.contentView is NSHostingView<LecturePlayerWindowContent> == false }
        await Self.settle()
        #expect(controller.window != nil && controller.window === second)
        #expect(controller.playerView != nil && controller.window?.contentView is NSHostingView<LecturePlayerWindowContent>)
        #expect(controller.isOpen)
        controller.close()
    }

    /// The window keeps its size and position under an autosave name, and a window reopened
    /// right after the user closed the previous one still gets the name (AppKit refuses a name
    /// another live window holds). Guards against the player forgetting its frame every time.
    @Test func theWindowKeepsItsFrameAcrossOpens() async throws {
        let media = try await TestMedia.shared.url()
        let name = "BeepbarTestPlayer-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(name)") }
        let controller = makeController(frameAutosaveName: name)
        controller.play(media, title: "Uno", cookies: [])
        #expect(controller.window?.frameAutosaveName == name)
        controller.window?.setFrame(NSRect(x: 120, y: 140, width: 700, height: 420), display: false)
        controller.window?.close()
        controller.play(media, title: "Due", cookies: [])
        #expect(controller.window?.frameAutosaveName == name)
        #expect(controller.window?.frame.size == NSSize(width: 700, height: 420))
        controller.close()
        #expect(RecordingPlayerController.defaultFrameAutosaveName.isEmpty == false)
    }

    // MARK: Activation policy

    /// While the player is open BeepBar is a regular app (Dock icon, Cmd-Tab), and closing it,
    /// either way, returns to the menu bar. A second Play changes nothing. Guards against a lecture
    /// window that cannot be found again after switching apps, or a Dock icon left behind.
    @Test(arguments: [false, true]) func theAppIsRegularWhileThePlayerIsOpen(byUser: Bool) async throws {
        let media = try await TestMedia.shared.url()
        let policy = FakePolicy(.accessory)
        let controller = makeController(policy: policy)
        controller.play(media, title: "Uno", cookies: [])
        #expect(policy.policy == .regular)
        controller.play(media, title: "Due", cookies: [])
        #expect(policy.changes == [.regular])
        if byUser { controller.window?.close() } else { controller.close() }
        if byUser {
            try await Self.waitUntil { policy.policy == .accessory }
            await Self.settle()
        }
        #expect(policy.policy == .accessory)
        #expect(policy.changes == [.regular, .accessory])
        controller.close()
        #expect(policy.changes == [.regular, .accessory])
    }

    /// The player restores only what it changed: an app that was already regular stays so, and a
    /// policy someone else changed in the meantime is not overwritten.
    @Test func thePlayerRestoresOnlyItsOwnPolicyChange() async throws {
        let media = try await TestMedia.shared.url()
        let alreadyRegular = FakePolicy(.regular)
        let first = makeController(policy: alreadyRegular)
        first.play(media, title: "Uno", cookies: [])
        first.close()
        #expect(alreadyRegular.changes.isEmpty)

        let changedElsewhere = FakePolicy(.accessory)
        let second = makeController(policy: changedElsewhere)
        second.play(media, title: "Uno", cookies: [])
        changedElsewhere.policy = .prohibited
        second.close()
        #expect(changedElsewhere.policy == .prohibited)
        #expect(changedElsewhere.changes == [.regular])
    }

    // MARK: Failures

    /// A stream that never becomes playable reports `.beforeReady` exactly once, on the main
    /// actor, after the player has closed its window and returned to the menu bar. Guards against
    /// the browser fallback never happening, happening twice, or leaving an empty player behind.
    @Test(.timeLimit(.minutes(2))) func aStreamThatNeverPlaysReportsBeforeReadyAndCloses() async throws {
        let policy = FakePolicy(.accessory)
        let controller = makeController(policy: policy)
        var failures: [RecordingPlaybackFailure] = []
        var openWhenReported: Bool?
        // AVFoundation's own report is what is under test: await it, with no deadline of ours, as
        // a busy machine can take arbitrarily long to fail the file (#401). A stream rather than a
        // continuation, so the time limit can still cancel the wait if no report ever comes.
        let (reports, reported) = AsyncStream.makeStream(of: Void.self)
        controller.onFailure = { _, failure in
            MainActor.preconditionIsolated()
            openWhenReported = controller.isOpen
            failures.append(failure)
            reported.yield()
        }
        var closes = 0
        controller.onClose = { _ in closes += 1 }
        controller.play(TestMedia.missing, title: "Mancante", cookies: [])
        for await _ in reports { break }
        await Self.settle()
        #expect(failures.count == 1)
        // `onClose` would make the owner drop the lecture before the failure arrives (#918 A10-F01).
        #expect(closes == 0)
        guard case .beforeReady(let error)? = failures.first else {
            Issue.record("Expected beforeReady, got \(String(describing: failures.first))")
            return
        }
        #expect(error != nil)
        #expect(openWhenReported == false)
        #expect(controller.isOpen == false)
        #expect(controller.window == nil)
        #expect(policy.policy == .accessory)
    }

    /// AVKit failing to load is a before-ready failure: nothing is created and the browser
    /// fallback runs, once. Guards against a missing framework crashing or leaving Play silent.
    @Test(.timeLimit(.minutes(2))) func aPlayerViewThatCannotLoadReportsBeforeReady() async throws {
        let policy = FakePolicy(.accessory)
        let controller = makeController(policy: policy, makePlayerView: { nil })
        var failures: [RecordingPlaybackFailure] = []
        controller.onFailure = { failures.append($1) }
        controller.play(URL(fileURLWithPath: "/nonexistent.mp4"), title: "Lezione", cookies: [])
        #expect(failures.isEmpty, "Reported on a later turn, never from inside play")
        try await Self.waitUntil { !failures.isEmpty }
        await Self.settle()
        #expect(failures.count == 1)
        guard case .beforeReady(let error)? = failures.first else {
            Issue.record("Expected beforeReady")
            return
        }
        #expect(error is RecordingPlayerError)
        #expect(controller.isOpen == false)
        #expect(controller.window == nil)
        #expect(policy.changes.isEmpty)
    }

    /// A playable file becomes ready and never reports a failure: the fallback opens only when
    /// needed.
    @Test(.timeLimit(.minutes(2))) func aPlayableFileBecomesReadyWithoutFailure() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        var failures = 0
        controller.onFailure = { _, _ in failures += 1 }
        controller.play(media, title: "Lezione", cookies: [])
        try await Self.waitUntil { controller.isCurrentItemReady }
        await Self.settle()
        #expect(controller.player?.currentItem?.status == .readyToPlay)
        #expect(failures == 0)
        controller.close()
    }

    /// A seek while paused gets no tick and no new pause: it reports its own position (#635).
    /// Mutation: drop `checkpointPausedSeek` and only the pause is reported.
    @Test(.timeLimit(.minutes(2))) func aSeekWhilePausedReportsWhereItLands() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        var checkpoints: [RecordingCheckpoint] = []
        controller.onPositionCheckpoint = { checkpoints.append($0) }
        controller.play(media, title: "Lezione", cookies: [])
        try await Self.waitUntil { controller.isCurrentItemReady }
        controller.pause()
        try await Self.waitUntil { controller.player?.timeControlStatus == .paused }
        await Self.settle()
        let before = checkpoints.count
        controller.performShortcut(.jump(0.5))
        try await Self.waitUntil { checkpoints.count > before }
        let last = try #require(checkpoints.last)
        let duration = try #require(last.duration)
        #expect(last.reason == .paused)
        let tolerance = RecordingPlayerController.seekTolerance.seconds
        #expect(abs(last.position - duration / 2) <= tolerance + 0.1, "landed at \(last.position)")
        controller.close()
    }

    /// A seek made on the `AVPlayer` itself, as AVKit's own scrubber does, saves nothing on its
    /// own; closing the window or the player right after reports where it went.
    @Test(.timeLimit(.minutes(2)), arguments: [false, true]) func closingAfterANativeSeekWhilePausedReportsTheNewPosition(byUser: Bool) async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        var checkpoints: [RecordingCheckpoint] = []
        controller.onPositionCheckpoint = { checkpoints.append($0) }
        controller.play(media, title: "Lezione", cookies: [])
        try await Self.waitUntil { controller.isCurrentItemReady }
        controller.pause()
        try await Self.waitUntil { controller.player?.timeControlStatus == .paused }
        await Self.settle()
        let player = try #require(controller.player)
        await withCheckedContinuation { continuation in
            player.seek(to: CMTime(seconds: 30, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in continuation.resume() }
        }
        if byUser { controller.window?.close() } else { controller.close() }
        try await Self.waitUntil { !controller.isOpen }
        let last = try #require(checkpoints.last)
        #expect(last.reason == .closed)
        #expect(abs(last.position - 30) < 1)
    }

    /// Leaving while a replacement item of the same lecture (recovery, audio switch) is still
    /// loading reports the position it was resuming at, instead of nothing (#635).
    /// Mutation: drop `checkpointReplacedLecture` and no close is reported.
    @Test(.timeLimit(.minutes(2))) func closingBeforeAReplacementIsReadyStillReports() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        var checkpoints: [RecordingCheckpoint] = []
        controller.onPositionCheckpoint = { checkpoints.append($0) }
        controller.play(media, title: "Lezione", cookies: [], startAt: nil, recordingID: "a", metadata: nil)
        try await Self.waitUntil { controller.isCurrentItemReady }
        controller.play(media, title: "Lezione", cookies: [], startAt: 30, recordingID: "a", metadata: nil)
        controller.close()
        let last = try #require(checkpoints.last)
        #expect(last.reason == .closed)
        #expect(last.position == 30)
    }

    /// A stream that stops after it started (AVFoundation's failed-to-play-to-end notification)
    /// reports `.duringPlayback` once, with the position, and leaves the window open and paused so
    /// the caller can resume with a fresh stream URL. Guards against closing the lecture on a
    /// network blip, or missing mid-playback failures altogether.
    @Test(.timeLimit(.minutes(2))) func aFailureDuringPlaybackKeepsTheWindowPaused() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        var failures: [RecordingPlaybackFailure] = []
        controller.onFailure = { failures.append($1) }
        controller.play(media, title: "Lezione", cookies: [])
        try await Self.waitUntil { controller.isCurrentItemReady }
        let item = try #require(controller.player?.currentItem)
        let streamError = URLError(.networkConnectionLost)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: streamError])
        try await Self.waitUntil { !failures.isEmpty }
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: streamError])
        await Self.settle()
        #expect(failures.count == 1)
        guard case .duringPlayback(let error, let position)? = failures.first else {
            Issue.record("Expected duringPlayback, got \(String(describing: failures.first))")
            return
        }
        #expect((error as? URLError)?.code == .networkConnectionLost)
        #expect(position >= 0 && position.isFinite)
        #expect(controller.isOpen)
        #expect(controller.window != nil)
        #expect(controller.player?.rate == 0)
        controller.close()
    }

    /// After a mid-lecture failure the window can show why the lecture stopped (`showProblem`, in
    /// place of the course name), and when the student starts the paused item again the course
    /// name comes back and a later failure of that same item is reported again (issue #197: the
    /// once-per-item flag stayed set, so a second stall left a frozen window nobody explained).
    /// Mutations: drop the `failureReported = false` reset in `timeControlStatusChanged` (one
    /// failure only); drop the subtitle restore there (the problem stays); make `showProblem` a
    /// no-op (subtitle never changes).
    @Test(.timeLimit(.minutes(2))) func resumingAfterAFailureReportsTheNextOneAgain() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        var failures = 0
        controller.onFailure = { _, _ in failures += 1 }
        controller.play(media, title: "Lezione", cookies: [], startAt: nil, recordingID: "a",
                        metadata: RecordingPlaybackMetadata(title: "Lezione", courseName: "Analisi", artworkURL: nil))
        try await Self.waitUntil { controller.isCurrentItemReady }
        let window = try #require(controller.window)
        #expect(window.subtitle == "Analisi")
        controller.fail(generation: controller.generation, error: nil)
        #expect(failures == 1)
        controller.showProblem("Il Politecnico non risponde.")
        #expect(window.subtitle == "Il Politecnico non risponde.")

        let player = try #require(controller.player)
        player.play()
        try await Self.waitUntil { window.subtitle == "Analisi" }
        controller.fail(generation: controller.generation, error: nil)
        #expect(failures == 2, "a stall after the student resumed is reported again")
        controller.close()
        controller.showProblem("dopo la chiusura")
        #expect(controller.window == nil)
    }

    /// The failed-to-play-to-end notification of an item a newer Play replaced, or of the item
    /// playing when the player was closed, is ignored: the observer belongs to the current item.
    @Test(.timeLimit(.minutes(2))) func notificationsForOldItemsAreIgnored() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        var failures = 0
        controller.onFailure = { _, _ in failures += 1 }
        controller.play(media, title: "Uno", cookies: [])
        let replaced = try #require(controller.player?.currentItem)
        controller.play(media, title: "Due", cookies: [])
        let current = try #require(controller.player?.currentItem)
        try await Self.waitUntil { controller.isCurrentItemReady }
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: replaced)
        await Self.settle()
        #expect(failures == 0)
        // The same notification for the current item does arrive, so the silence above is real.
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: current)
        try await Self.waitUntil { failures == 1 }
        controller.close()
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: current)
        await Self.settle()
        #expect(failures == 1)
    }

    /// A failure report that lands after the player was closed is dropped: closing must not open
    /// the browser behind the user's back. The report is delivered by hand, as an observer hop
    /// would deliver it late, because a closed item stops loading and never fails on its own.
    @Test func noFailureIsReportedAfterClose() {
        let controller = makeController()
        var failures = 0
        controller.onFailure = { _, _ in failures += 1 }
        controller.play(TestMedia.missing, title: "Mancante", cookies: [])
        let observed = controller.generation
        controller.close()
        controller.fail(generation: observed, error: nil)
        #expect(failures == 0)
    }

    /// The student closing the window just before the stream fails: their close is reported, the failure is not,
    /// so no browser opens behind their back.
    @Test func aCloseBeforeTheFailureWins() throws {
        let controller = makeController()
        var closes = 0
        var failures = 0
        controller.onClose = { _ in closes += 1 }
        controller.onFailure = { _, _ in failures += 1 }
        controller.play(TestMedia.missing, title: "Mancante", cookies: [])
        // AppKit's own close: its hop to the main actor has not run when the failure arrives.
        try #require(controller.window).close()
        controller.fail(generation: controller.generation, error: nil)
        #expect(closes == 1)
        #expect(failures == 0)
        #expect(controller.window == nil)
    }

    /// Both halves together, as the app wires them: a stream that never starts ends in the browser, once. With
    /// `onClose` sent first the player vanished with no browser and no message (#918 A10-F01).
    @Test(.timeLimit(.minutes(2))) func aStreamThatNeverStartsEndsInTheBrowser() async throws {
        let native = makeController()
        let link = ScriptedRecordingsLink()
        let defaults = MemoryCountingDefaults.isolated()
        var opened: [URL] = []
        let recordings = RecordingsController(engine: link, defaults: defaults, isAvailable: { true },
                                              openURL: { opened.append($0) }, copy: { _ in }, makePlayer: { native },
                                              makeAudioEnhancer: { AudioEnhancer(locateFFmpeg: { nil }, legacyCopies: nil) })
        let key = try #require(RecmanCourseKey(courseCode: "058167", academicYear: 2026))
        let lecture = RecmanRecording(id: "gone", courseCode: key.courseCode, academicYear: key.academicYear, title: "Lezione",
                                      recordedAt: Date(timeIntervalSince1970: 1_790_000_000), kind: "Lezione", duration: "90 min",
                                      size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/x?transfer_id=gone")!)
        let browser = URL(string: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=gone")!
        link.streamResults[lecture.id] = [.success(RecordingStream(url: TestMedia.missing, title: nil, duration: nil))]
        link.browserLinks[lecture.id] = browser
        link.start(owner: 42, lessons: [lecture], key: key)
        await link.settleRecordings()
        recordings.play(lecture)
        await link.settleRecordings()
        #expect(native.isOpen)
        // By hand, so the test does not wait on AVFoundation; its own report, if it comes, is dropped.
        native.fail(generation: native.generation, error: URLError(.badServerResponse))
        await link.settleRecordings()
        #expect(opened == [browser])
        #expect(link.failurePositions == [nil])
        #expect(!native.isOpen)
        recordings.turnOff()
    }

    /// The failure of an item that a newer Play replaced is dropped, and the current item still
    /// reports at most once: only the stream on screen may trigger the fallback, and only once.
    @Test func onlyTheCurrentItemReportsAndOnlyOnce() async throws {
        let media = try await TestMedia.shared.url()
        let controller = makeController()
        var failures = 0
        controller.onFailure = { _, _ in failures += 1 }
        controller.play(TestMedia.missing, title: "Mancante", cookies: [])
        let replaced = controller.generation
        controller.play(media, title: "Lezione", cookies: [])
        controller.fail(generation: replaced, error: nil)
        #expect(failures == 0)
        controller.fail(generation: controller.generation, error: nil)
        controller.fail(generation: controller.generation, error: nil)
        #expect(failures == 1)
        controller.close()
    }

    // MARK: Stream options and AVKit

    /// Cookies reach the asset options only when there are some: a stream that needs none is
    /// requested as a plain URL, and one that needs them gets exactly the given cookies.
    @Test func cookiesGoInTheAssetOptionsOnlyWhenPresent() throws {
        #expect(RecordingPlayerController.assetOptions(cookies: []) == nil)
        let cookie = try #require(HTTPCookie(properties: [.name: "ticket", .value: "v", .domain: "example.webex.com", .path: "/"]))
        let options = try #require(RecordingPlayerController.assetOptions(cookies: [cookie]))
        #expect(options.count == 1)
        #expect((options[AVURLAssetHTTPCookiesKey] as? [HTTPCookie]) == [cookie])
    }

    /// The runtime loader really produces an `AVPlayerView` that accepts a player, and the
    /// controls configuration really reaches it: inline style and every optional button off.
    /// A fresh view reports AVKit's default style, which the header defines as Inline, so this
    /// also pins `inlineControlsStyle` to the number AVKit means by it (the enum cannot be named
    /// without importing AVKit). Guards against a wrong path, class name or key silently turning
    /// every Play into a browser fallback, and against a wrong number bringing back the floating
    /// panel (or hiding the controls).
    @Test func theRuntimeLoaderBuildsAnInlinePlayerView() throws {
        let view = try #require(AVKitLoader.makePlayerView())
        #expect(NSStringFromClass(type(of: view)) == "AVPlayerView")
        #expect(view.value(forKey: "controlsStyle") as? Int == AVKitLoader.inlineControlsStyle, "AVPlayerViewControlsStyleDefault is Inline")
        view.setValue(AVKitLoader.floatingControlsStyle, forKey: "controlsStyle")
        view.setValue(true, forKey: "showsFrameSteppingButtons")
        view.setValue(true, forKey: "showsSharingServiceButton")
        view.setValue(true, forKey: "showsFullScreenToggleButton")
        AVKitLoader.configureControls(of: view)
        #expect(view.value(forKey: "controlsStyle") as? Int == AVKitLoader.inlineControlsStyle)
        for key in ["showsFrameSteppingButtons", "showsSharingServiceButton", "showsFullScreenToggleButton", "showsTimecodes", "allowsMagnification"] {
            #expect(view.value(forKey: key) as? Bool == false, "\(key)")
        }
        let player = AVPlayer()
        view.setValue(player, forKey: "player")
        #expect(Self.player(of: view) === player)
        view.setValue(nil, forKey: "player")
    }

    /// The app never links AVKit: no source file imports it and neither build system links it.
    /// Linking it would make every launch load ~335 more images (see `AVKitLoader`) for users who
    /// never press Play. The Release binary was checked with `otool -L` as well.
    @Test func theAppDoesNotLinkAVKit() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for file in try appSwiftSources() {
            let text = try String(contentsOf: file, encoding: .utf8)
            let importsAVKit = text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces).range(of: #"^(@\w+\s+)*import\s+(\w+\s+)?AVKit\b"#, options: .regularExpression) != nil }
            #expect(!importsAVKit, "\(file.lastPathComponent) imports AVKit")
        }
        let project = try String(contentsOf: root.appendingPathComponent("Beepbar.xcodeproj/project.pbxproj"), encoding: .utf8)
        #expect(!project.contains("AVKit"))
        let manifest = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
        #expect(!manifest.contains("AVKit"))
    }

    // MARK: Helpers

    /// Polls `condition` on the main actor; the deadline turns a hang into a failure.
    private static func waitUntil(seconds: Double = 20, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { Issue.record("Condition not met in time"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Lets queued main-actor hops and observer deliveries run, so a stray extra report would
    /// show.
    private static func settle() async {
        await drainMainQueue()
    }

    /// Releases can complete on a later main-actor or run-loop turn (the deferred window release,
    /// AVFoundation and AppKit autorelease), so let the main queue drain before deciding
    /// something leaked.
    private static func expectReleased(_ released: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !released() {
            if Date() > deadline { break }
            autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            await Task.yield()
        }
        #expect(released())
    }
}

/// A tiny playable MP4 written once per test process, so the tests need neither network nor a
/// checked-in binary fixture.
///
/// The file lives in a directory named after the test process and is deleted when the process
/// exits (`atexit`). A run that crashes leaves its directory behind, so the next run sweeps every
/// `beepbar-player-<pid>` directory whose process is gone, plus the loose
/// `beepbar-player-*.mp4` files earlier versions of this helper left in the temporary folder.
actor TestMedia {
    static let shared = TestMedia()
    /// The clip's length: long enough for ±30 s skips and resume positions to land inside it.
    static let duration: TimeInterval = 60
    /// A file URL that does not exist: AVFoundation fails it quickly and locally.
    static let missing = FileManager.default.temporaryDirectory.appendingPathComponent("beepbar-missing-\(UUID().uuidString).mp4")
    /// This process's fixture directory.
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)\(getpid())", isDirectory: true)
    private static let prefix = "beepbar-player-"

    /// The one write of this process. Shared rather than a cached URL: the actor is reentrant
    /// across the write's `await`, so two suites asking at once would otherwise both write the
    /// same file and the second would fail with "file name already in use".
    private var creation: Task<URL, Error>?

    func url() async throws -> URL {
        if let creation { return try await creation.value }
        let creation = Task {
            Self.sweepLeftovers()
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            atexit { try? FileManager.default.removeItem(at: TestMedia.directory) }
            let url = Self.directory.appendingPathComponent("clip.mp4")
            try? FileManager.default.removeItem(at: url)
            try await Self.write(to: url)
            return url
        }
        self.creation = creation
        return try await creation.value
    }

    /// Removes fixtures of test processes that no longer run, and legacy loose files.
    private static func sweepLeftovers() {
        let fileManager = FileManager.default
        let temporary = fileManager.temporaryDirectory
        guard let names = try? fileManager.contentsOfDirectory(atPath: temporary.path) else { return }
        for name in names where name.hasPrefix(prefix) {
            let suffix = name.dropFirst(prefix.count)
            if name.hasSuffix(".mp4") {
                try? fileManager.removeItem(at: temporary.appendingPathComponent(name))
            } else if let pid = Int32(suffix), pid != getpid(), kill(pid, 0) != 0, errno == ESRCH {
                try? fileManager.removeItem(at: temporary.appendingPathComponent(name))
            }
        }
    }

    /// Writes sixty 64×64 H.264 frames at 1 fps: sixty seconds, so a test that checks playback
    /// was paused cannot pass because the clip simply ended, and seeks have room on both sides.
    private static func write(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 64,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<Int(duration) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, Int32(frame * 4), CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 1))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}

/// The lift's wait, recorded and released by the test.
final class LiftSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [TimeInterval] = []
    private var waiters: [CheckedContinuation<Void, Error>] = []
    var requests: [TimeInterval] { lock.withLock { asked } }
    func sleep(_ seconds: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.withLock { asked.append(seconds); waiters.append(continuation) }
        }
    }
    func release() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Error>] in defer { waiters = [] }; return waiters }
        all.forEach { $0.resume() }
    }
}
