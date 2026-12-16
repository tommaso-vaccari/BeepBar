import AppKit
@preconcurrency import AVFoundation
import BeepbarCore
import Testing
import SwiftUI
@testable import BeepbarApp

/// Fixtures exercise presentation only: no account, player window, persisted state or language
/// mutation. Each assertion pins a boundary that the page can encounter with a cached listing.
struct LectureModelTests {
    private func lesson(_ id: String, day: Int, code: String = "054321", year: Int = 2026, duration: String = "96 min") -> RecmanRecording {
        RecmanRecording(id: id, courseCode: code, academicYear: year, title: "Gradient descent and momentum",
                        recordedAt: Date(timeIntervalSince1970: Double(day) * 86400), kind: "", duration: duration, size: nil,
                        previewURL: URL(string: "https://example.invalid/lecture/\(id)")!)
    }

    /// Header fields come from the selected cached lesson/course, not from the player title. The
    /// title carries the lesson's place in its course («Lezione 1 · …», 7 Dec header; rows use
    /// «1 · …»); a lesson outside the listing keeps its plain title. Mutation: drop `numbers`.
    @Test func headerUsesSelectedFixture() {
        let recording = lesson("15", day: 1)
        let model = LectureModel.make(recording: recording, courseName: "Numerical Analysis", abbreviation: "NAML", hueIndex: 1, lessons: [recording])
        #expect(model.title == "Lezione 1 · Gradient descent and momentum")
        #expect(model.rowTitle(recording) == "1 · Gradient descent and momentum")
        #expect(LectureModel.make(recording: recording, courseName: "N", abbreviation: "N", hueIndex: 1, lessons: []).title == recording.title)
        #expect(model.courseName == "Numerical Analysis")
        #expect(model.abbreviation == "NAML")
        #expect(model.hueIndex == 1)
        #expect(model.date == LectureModel.day(recording.recordedAt))
        #expect(model.duration == "1 h 36")
    }

    /// Reversed table order, missing current lesson and both ends cannot wrap. The source
    /// is the route's complete loaded course, including linked Webex lessons.
    @Test func neighboursUseChronologyAndStopAtEnds() {
        let first = lesson("14", day: 1), middle = lesson("15", day: 2), last = lesson("16", day: 3)
        let source = [last, middle, first]
        func model(_ recording: RecmanRecording) -> LectureModel {
            .make(recording: recording, courseName: "NAML", abbreviation: "NAML", hueIndex: 1, lessons: source)
        }
        #expect(model(middle).previous == first)
        #expect(model(middle).next == last)
        #expect(model(middle).upcoming == [last])
        #expect(model(first).previous == nil)
        #expect(model(last).next == nil)
        #expect(model(last).upcoming.isEmpty)
        #expect(model(lesson("missing", day: 2)).previous == nil)
        #expect(model(lesson("missing", day: 2)).next == nil)
    }

    /// Linked Webex rows use archive code "manual"/year 0 but belong in the same chronological
    /// sequence as their Moodle course. An unassigned lesson supplies a singleton scope.
    @Test func linkedWebexNeighboursStayInCourseSequence() {
        let first = lesson("first", day: 1), last = lesson("last", day: 3)
        let linked = ManualWebexLesson(title: "Linked Webex", courseName: "NAML",
            link: URL(string: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/fixture")!,
            addedAt: Date(timeIntervalSince1970: 2 * 86400), courseID: 101).recording
        let model = LectureModel.make(recording: linked, courseName: "NAML", abbreviation: "NAML", hueIndex: 1, lessons: [last, linked, first])
        #expect(model.previous == first)
        #expect(model.next == last)
        #expect(LectureModel.make(recording: linked, courseName: "", abbreviation: "", hueIndex: 1, lessons: [linked]).next == nil)
    }

    /// A reused transfer ID or player reference cannot preserve the old StateObject owner.
    @Test func pageIdentityIncludesRecordingScopeAndPlayer() {
        let firstPlayer = NSObject(), secondPlayer = NSObject()
        let row = lesson("same", day: 1)
        let otherYear = lesson("same", day: 1, year: 2025)
        let key = LecturePageIdentity(recording: RecordingsStudyState.identity(row), player: ObjectIdentifier(firstPlayer))
        #expect(key != LecturePageIdentity(recording: RecordingsStudyState.identity(otherYear), player: ObjectIdentifier(firstPlayer)))
        #expect(key != LecturePageIdentity(recording: RecordingsStudyState.identity(row), player: ObjectIdentifier(secondPlayer)))
    }

    /// The archive bookmark set cannot describe a linked Webex lesson's membership, and an
    /// unassigned lesson cannot be removed using a toggle its controller would refuse.
    @Test func manualWatchlistMembershipAndUnassignedEditability() {
        var linked = ManualWebexLesson(title: "Linked", courseName: "NAML",
            link: URL(string: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/fixture")!,
            addedAt: Date(), courseID: 101)
        var manual = ManualWebexLessons(lessons: [linked])
        #expect(LectureWatchlistPolicy.contains(linked.recording, study: RecordingsStudyState(), manual: manual))
        #expect(LectureWatchlistPolicy.canToggle(linked.recording, manual: manual, canEditManual: true))
        #expect(!LectureWatchlistPolicy.canToggle(linked.recording, manual: manual, canEditManual: false))
        linked.isWatchlisted = false
        manual.replace(linked)
        #expect(!LectureWatchlistPolicy.contains(linked.recording, study: RecordingsStudyState(), manual: manual))
        linked.courseID = nil
        manual.replace(linked)
        #expect(!LectureWatchlistPolicy.canToggle(linked.recording, manual: manual, canEditManual: true))
    }

    /// Unknown/malformed duration and time are retained or represented explicitly; formatting
    /// never traps on NaN/infinity, truncates seconds, and carries hours correctly.
    @Test func durationAndClockHandleUnknownAndBoundaries() {
        #expect(LectureModel.minutes(0) == "0 min")
        #expect(LectureModel.minutes(59) == "59 min")
        #expect(LectureModel.minutes(60) == "1 h 00")
        #expect(LectureModel.clock(3571.9) == "59:31")
        #expect(LectureModel.clock(5760) == "1:36:00")
        let invalidTimes: [Double?] = [nil, .nan, .infinity, -1, Double(Int.max)]
        for time in invalidTimes { #expect(LectureModel.clock(time) == "—") }
        let recording = lesson("unknown", day: 1, duration: "unknown")
        #expect(LectureModel.make(recording: recording, courseName: "", abbreviation: "", hueIndex: 1, lessons: []).duration == "unknown")
    }

    /// Committed completion wins over live position; unknown never claims untouched. Board
    /// 62% of 96 minutes shows 36 minutes left (the prototype rounds remaining minutes).
    @Test func progressUsesCommittedDoneAndLiveFraction() {
        let partial = RecordingsPresentation.WatchRow(known: true, fraction: 0.62, completed: false, pending: false, canEdit: true)
        #expect(LectureModel.status(partial, minutes: 96) == tr("36 min rimasti", "36 min left"))
        let done = RecordingsPresentation.WatchRow(known: true, fraction: 0, completed: true, pending: false, canEdit: true)
        #expect(LectureModel.status(done, minutes: 96) == tr("Fatta", "Done"))
        #expect(LectureModel.status(.unknown, minutes: 96) == tr("Progresso non disponibile", "Progress unavailable"))
    }

    /// Loading/failure must not seek or change rate, signed-out pages control nothing. Native
    /// controls/fullscreen stay reachable with an open player even if transport is not ready.
    @Test func controlsRespectEveryPlayerState() {
        let transport: [LecturePlayerAction] = [.shortcut(.togglePlayPause), .shortcut(.skip(-10)), .shortcut(.jump(0.5)), .speed(1.5), .audio(1), .shortcut(.zoomIn)]
        let unavailable: [LectureControlPolicy.State] = [.loading, .failed, .signedOut]
        for state in unavailable {
            for action in transport { #expect(!LectureControlPolicy.enabled(action, state: state)) }
        }
        let available: [LectureControlPolicy.State] = [.paused, .playing]
        for state in available {
            for action in transport { #expect(LectureControlPolicy.enabled(action, state: state)) }
        }
        #expect(LectureControlPolicy.enabled(.nativeControls, state: .failed))
        #expect(LectureControlPolicy.enabled(.shortcut(.toggleFullScreen), state: .loading))
        #expect(!LectureControlPolicy.enabled(.nativeControls, state: .signedOut))
    }

    /// The reader's value snapshot reflects live progress, individual writes, bulk writes and account
    /// reset. Both Done and Watchlist must stop accepting edits while a mark is pending.
    @MainActor @Test func readerValuesKeepProgressAndEditabilityLive() throws {
        let recording = lesson("15", day: 1)
        let identity = RecordingsStudyState.identity(recording)
        let progress = RecordingsWatchProgressModel()
        func row() -> RecordingsPresentation.WatchRow { RecordingsPresentation.WatchValues(progress, canEdit: true).row(for: recording) }
        #expect(!row().checkboxEnabled)
        progress.setEntry(nil, for: identity)
        progress.setLive(0.62, for: identity)
        #expect(row().fraction == 0.62)
        #expect(row().checkboxEnabled)
        #expect(LectureControlPolicy.canEditWatchlist(canEditStudy: true, progress: row()))
        progress.setPending(true, for: identity)
        #expect(!row().checkboxEnabled)
        #expect(!LectureControlPolicy.canEditWatchlist(canEditStudy: true, progress: row()))
        progress.setPending(false, for: identity)
        let key = try #require(RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear))
        progress.setPending(true, for: [], course: key)
        #expect(!row().checkboxEnabled)
        #expect(!LectureControlPolicy.canEditWatchlist(canEditStudy: true, progress: row()))
        progress.setPending(false, for: [], course: key)
        #expect(row().checkboxEnabled)
        #expect(!LectureControlPolicy.canEditWatchlist(canEditStudy: false, progress: row()))
        progress.reset()
        #expect(!row().known)
        #expect(!LectureControlPolicy.canEditWatchlist(canEditStudy: true, progress: row()))
    }
}

/// The exact protocol conformed to by today's controller; no alternate fake implementation
/// of action mapping. Removing/changing a switch arm loses its recorded dispatch.
@MainActor struct LecturePlayerDispatchTests {
    private final class Target: LecturePlayerActionTarget {
        var received: [LecturePlayerAction] = []
        func performShortcut(_ shortcut: PlayerShortcut) { received.append(.shortcut(shortcut)) }
        func selectSpeed(_ speed: Float) { received.append(.speed(speed)) }
        func audioSegmentClicked(_ index: Int) { received.append(.audio(index)) }
        func bringToFront() { received.append(.nativeControls) }
    }

    /// Every existing shortcut and every speed/audio choice reaches its controller method.
    @Test func everyActionReachesTodaysControllerSurface() {
        let shortcuts: [PlayerShortcut] = [.togglePlayPause, .pause, .skip(-10), .skip(10), .skip(-30), .skip(30),
            .slower, .faster, .toggleFullScreen, .toggleMute, .zoomIn, .zoomOut, .zoomReset] + (0...9).map { .jump(Double($0) / 10) }
        let actions: [LecturePlayerAction] = shortcuts.map(LecturePlayerAction.shortcut) + RecordingPlayerPolicy.speeds.map(LecturePlayerAction.speed)
            + (0...2).map(LecturePlayerAction.audio) + [.nativeControls]
        let target = Target()
        for action in actions { action.perform(on: target) }
        #expect(target.received == actions)
    }

    /// Legacy keyboard events still use the existing layout-aware parser before the same
    /// controller dispatch. This covers the actions hidden behind keys rather than chrome.
    @Test func legacyKeyMapReachesSameControllerActions() throws {
        let keys: [(String, PlayerShortcut)] = [(" ", .togglePlayPause), ("k", .pause), ("j", .skip(-10)), ("l", .skip(10)),
            ("<", .slower), (">", .faster), ("f", .toggleFullScreen), ("m", .toggleMute)]
        let target = Target()
        for (key, expected) in keys {
            let shortcut = try #require(RecordingPlayerPolicy.shortcut(characters: key, charactersIgnoringModifiers: key, specialKey: nil, modifiers: []))
            LecturePlayerAction.shortcut(shortcut).perform(on: target)
            #expect(target.received.last == .shortcut(expected))
        }
        for digit in 0...9 {
            let key = String(digit)
            let shortcut = try #require(RecordingPlayerPolicy.shortcut(characters: key, charactersIgnoringModifiers: key, specialKey: nil, modifiers: []))
            LecturePlayerAction.shortcut(shortcut).perform(on: target)
            #expect(target.received.last == .shortcut(.jump(Double(digit) / 10)))
        }
        let zoomKeys: [(String, PlayerShortcut)] = [("+", .zoomIn), ("-", .zoomOut), ("0", .zoomReset)]
        for (key, expected) in zoomKeys {
            let shortcut = try #require(RecordingPlayerPolicy.shortcut(characters: key, charactersIgnoringModifiers: key, specialKey: nil, modifiers: .command))
            LecturePlayerAction.shortcut(shortcut).perform(on: target)
            #expect(target.received.last == .shortcut(expected))
        }
    }

    /// The rendered transport iterates this catalog: dropping or swapping one control changes
    /// this expected sequence and fails, rather than silently leaving a decorative button.
    @Test func renderedTransportCatalogIsFullyWired() {
        #expect(LectureTransportControl.allCases.map(\.action) == [.shortcut(.togglePlayPause), .shortcut(.skip(-10)), .shortcut(.skip(10))])
        let target = Target()
        for control in LectureTransportControl.allCases { control.action.perform(on: target) }
        #expect(target.received == [.shortcut(.togglePlayPause), .shortcut(.skip(-10)), .shortcut(.skip(10))])
    }
}

/// Observer teardown is tested with a silent AVPlayer, without any media/network/window.
@MainActor struct LecturePlayerLifetimeTests {
    /// Losing the SwiftUI owner without onDisappear still removes exactly its own token.
    @Test func releasingObservationRemovesPeriodicToken() {
        let player = CountingPlayer()
        weak var weakLease: LectureTimeObservation?
        var lease: LectureTimeObservation? = LectureTimeObservation(player: player) { _ in }
        weakLease = lease
        #expect(player.active == 1)
        lease = nil
        #expect(weakLease == nil)
        #expect(player.active == 0)
    }
}

#if DEBUG
/// Exercises rendered buttons, rather than only testing the data catalog. An omitted control
/// or a decorative button whose action is removed fails this test before any player is needed.
@MainActor @Suite(.serialized) struct LecturePlayerRenderedTests {
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func movingAndResizingInlineVideoKeepsPlayback() async throws {
        let controller = RecordingPlayerController(present: { _ in }, makePlayerView: { FakePlayerView() },
            activationPolicy: ActivationPolicyControl(current: { .accessory }, set: { _ in }),
            frameAutosaveName: nil, defaults: PlayerTestDefaults.throwaway(), nowPlaying: SilentNowPlaying())
        controller.prefersInlinePlayback = true
        let media = try await TestMedia.shared.url()
        controller.play(media, title: "Fixture", cookies: [], startAt: 20, recordingID: LectureSample.model.recording.id, metadata: nil)
        defer { controller.close() }
        let deadline = Date().addingTimeInterval(30)
        while !controller.isStartSettled && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller.isStartSettled)
        let player = try #require(controller.player)
        let item = try #require(player.currentItem)
        let video = try #require(controller.playerView)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let host = NSHostingView(rootView: TransitionFixture(controller: controller))
        window.contentView = host
        AssistiveClient.acquire()
        window.makeKeyAndOrderFront(nil)
        defer { window.close(); AssistiveClient.release() }

        func waitForHost(expanded: Bool, line: Int = #line) async throws {
            for _ in 0..<750 {
                host.layoutSubtreeIfNeeded()
                if let surface = controller.inlineHost, surface.window === window,
                   surface.isLectureFullscreen == expanded, video.superview === surface { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            Issue.record("Line \(line): expected expanded=\(expanded), actual=\(String(describing: controller.inlineHost?.isLectureFullscreen)), attached=\(video.superview === controller.inlineHost), in window=\(controller.inlineHost?.window === window)")
            throw CocoaError(.coderValueNotFound)
        }
        func sendKey(_ key: String, _ code: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            let surface = try #require(controller.inlineHost)
            #expect(surface.events.handle(event) == nil)
        }
        try await waitForHost(expanded: false)
        for paused in [false, true] {
            if paused { player.pause() }
            let position = player.currentTime().seconds
            try sendKey("f", 3)
            try await waitForHost(expanded: true)
            window.setContentSize(NSSize(width: paused ? 960 : 1100, height: 660))
            host.layoutSubtreeIfNeeded()
            if paused {
                // The bars fade in before the chip takes clicks, and under the parallel suite's load
                // that can take longer than a fixed delay: keep pressing the chip until it accepts.
                var pressed = false
                for _ in 0..<250 where !pressed {
                    host.layoutSubtreeIfNeeded()
                    if let chip = elements(window).first(where: { $0.accessibilityIdentifier?() == "lecture-exit" }) {
                        pressed = chip.accessibilityPerformPress?() == true
                    }
                    if !pressed { try await Task.sleep(for: .milliseconds(20)) }
                }
                #expect(pressed)
            } else {
                try sendKey("\u{1b}", 53)
            }
            try await waitForHost(expanded: false)
            #expect(controller.player === player)
            #expect(player.currentItem === item)
            #expect((player.rate == 0) == paused)
            #expect(player.currentTime().seconds >= position - 0.1)
            if paused { #expect(abs(player.currentTime().seconds - position) < 0.1) }
        }
    }

    private struct TransitionFixture: View {
        let controller: RecordingPlayerController
        @State private var expanded = false

        var body: some View {
            let model = LectureSample.model
            let video = LectureInlineVideo(player: controller, recordingID: model.recording.id,
                toggleFullscreen: { _ in expanded.toggle() }, isLectureFullscreen: expanded)
            if expanded {
                LectureFullscreen(model: model,
                    presentation: LecturePlayerPresentation(controller: controller, recordingID: model.recording.id),
                    progress: RecordingsPresentation.WatchValues(RecordingsWatchProgressModel(), canEdit: true).row(for: model.recording),
                    inWatchlist: false, canEditWatchlist: true, mark: {}, toggleWatchlist: {}, open: { _ in },
                    video: video, fillsAvailableSpace: true, exit: { expanded = false })
            } else {
                video
            }
        }
    }

    @Test func expandedPlayerLeavesModifiedEscapeToTheWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = LectureInlineHost(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let events = LectureInlineEvents()
        events.host = host
        events.isLectureFullscreen = true
        events.fullscreenToggle = {}
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                     isARepeat: false, keyCode: 53)!
        #expect(events.handle(event) != nil)
    }

    /// The click is confirmed through the exit callback itself, not a fixed pause: in the parallel
    /// pass the main thread is busy with other hosted windows for seconds at a time, so a 200 ms
    /// sleep after `sendEvent` could end before SwiftUI delivered the click (seen failing once with
    /// `exits == 1` on a quiet machine). The click is repeated until the callback has run, and the
    /// time limit still bounds the whole wait.
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2"), .timeLimit(.minutes(2)), arguments: [CGFloat(960), CGFloat(1440)]) func fullscreenExitRespondsToWindowMouseEvents(width: CGFloat) async throws {
        let model = LectureSample.model
        let presentation = LecturePlayerPresentation(controller: nil, recordingID: model.recording.id,
            sample: .init(state: .paused, position: 10, duration: 100))
        let progress = RecordingsWatchProgressModel()
        let row = RecordingsPresentation.WatchValues(progress, canEdit: true).row(for: model.recording)
        var exits = 0
        let root = LectureFullscreen(model: model, presentation: presentation, progress: row,
            inWatchlist: false, canEditWatchlist: true, mark: {}, toggleWatchlist: {}, open: { _ in },
            video: LectureInlineVideo(player: nil, recordingID: model.recording.id, isLectureFullscreen: true),
            fillsAvailableSpace: true, exit: { exits += 1 })
        let host = NSHostingView(rootView: root.ignoresSafeArea())
        let window = ConfigurationWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.customTitleBar = true
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: width == 960 ? .aqua : .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        AssistiveClient.acquire()
        window.makeKeyAndOrderFront(nil)
        defer { window.close(); AssistiveClient.release() }
        host.layoutSubtreeIfNeeded()
        // Under the parallel suite's main-thread load the first render can come later than a fixed
        // delay (verify.sh, 15 Dec), so keep looking for the chip instead of failing on the first read.
        var exitChip = elements(window).first { $0.accessibilityIdentifier?() == "lecture-exit" }
        for _ in 0..<750 where exitChip == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            exitChip = elements(window).first { $0.accessibilityIdentifier?() == "lecture-exit" }
        }
        let button = try #require(exitChip)
        let frame = window.convertFromScreen(try #require(button.accessibilityFrame?()))
        // #385: the focus mode lives in its own full-screen Space, which has no traffic lights, so the
        // chip sits at the mockup's 20 pt inset instead of clearing the window controls. Mutation:
        // let the chip start at the window's edge, or push it back behind a title-bar clearance.
        #expect(abs(frame.minX - LectureMetrics.fullscreenHorizontal) < 1)
        #expect(frame.maxX < window.frame.width)
        let point = NSPoint(x: frame.midX, y: frame.midY)
        // A click that reaches the window before SwiftUI has made the chip hit-testable is dropped,
        // so the click is repeated until the exit callback reports it (each try is awaited, not slept
        // through). Mutation: a chip that never exits fails after the attempts run out.
        var attempts = 0
        while exits == 0 && attempts < 40 {
            attempts += 1
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            for _ in 0..<75 where exits == 0 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        #expect(exits == 1)
    }

    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func renderedTransportButtonsDispatchActions() async throws {
        let presentation = LecturePlayerPresentation(controller: nil, recordingID: "fixture",
            sample: .init(state: .paused, position: 10, duration: 100))
        var received: [LecturePlayerAction] = []
        presentation.onSampleAction = { received.append($0) }
        let host = NSHostingView(rootView: LecturePlayerChrome(presentation: presentation, hueIndex: 1).frame(width: 860))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        AssistiveClient.acquire()
        window.orderFront(nil)
        defer { window.close(); AssistiveClient.release() }
        let expected: [(String, LecturePlayerAction)] = [("playPause", .shortcut(.togglePlayPause)),
            ("backward", .shortcut(.skip(-10))), ("forward", .shortcut(.skip(10)))]
        for (id, action) in expected {
            var button: AnyObject?
            for _ in 0..<750 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
                button = elements(window).first { $0.accessibilityIdentifier?() == "lecture-transport-" + id }
                if button != nil { break }
            }
            let rendered = try #require(button)
            #expect(rendered.accessibilityPerformPress?() == true)
            #expect(received.last == action)
        }
        #expect(received == expected.map { $0.1 })
    }

    private func elements(_ element: Any, depth: Int = 0) -> [AnyObject] {
        guard depth < 40 else { return [] }
        let object = element as AnyObject
        let children: [Any] = (object.accessibilityChildren?() ?? nil) ?? []
        return [object] + children.flatMap { elements($0, depth: depth + 1) }
    }
}
#endif

/// Routing tests use values and the actual router, never synthetic gestures or Text accessibility.
struct LectureRoutingTests {
    private func recording(_ id: String) -> RecmanRecording {
        RecmanRecording(id: id, courseCode: "054321", academicYear: 2026, title: id,
                        recordedAt: .distantPast, kind: "", duration: "60 min", size: nil,
                        previewURL: URL(string: "https://example.invalid/\(id)")!)
    }

    /// Hidden courses remain playable from Watchlist, but routes cannot return after account change.
    @Test @MainActor func lectureRouteKeepsSelectionAndBackHistory() {
        let router = ShellRouter()
        let route = LectureRoute(recording: recording("selected"), courseID: 101, owner: 42)
        router.go(.watchlist)
        router.go(.lecture(route))
        #expect(router.page == .lecture(route))
        #expect(ShellPage.shown(router.page, syncedCourseIDs: [], showsRecordings: true, lectureOwner: 42) == .lecture(route))
        #expect(ShellPage.shown(router.page, syncedCourseIDs: [101], showsRecordings: true, lectureOwner: 43) == .home)
        #expect(ShellPage.shown(router.page, syncedCourseIDs: [101], showsRecordings: false, lectureOwner: 42) == .home)
        router.back()
        #expect(router.page == .watchlist)
    }

    /// Scope is one Moodle course; an unassigned Webex lesson ignores every supplied list.
    @Test func scopeIncludesLinkedRowsAndDeduplicatesSelection() {
        let selected = recording("selected"), linked = recording("linked")
        #expect(LectureRoute.scope(recording: selected, courseID: 101, archive: [selected], linked: [linked, selected]) == [selected, linked])
        #expect(LectureRoute.scope(recording: linked, courseID: nil, archive: [selected], linked: [selected]) == [linked])
    }

    /// Legacy entry, another course year and another account must never inherit shell chrome.
    @Test func fullscreenOverlayRequiresTheMatchingShellRoute() {
        let selected = recording("selected")
        let route = LectureRoute(recording: selected, courseID: 101, owner: 42)
        #expect(LectureOverlayPolicy.installs(route: route, recording: selected, owner: 42))
        #expect(!LectureOverlayPolicy.installs(route: nil, recording: selected, owner: 42))
        #expect(!LectureOverlayPolicy.installs(route: route, recording: recording("other"), owner: 42))
        #expect(!LectureOverlayPolicy.installs(route: route, recording: selected, owner: 43))
        #expect(!LectureOverlayPolicy.installs(route: route, recording: selected, owner: nil))
    }

    /// The overlay never consumes F/Shift-F, so both still reach the native fullscreen parser.
    @Test func fullscreenStudyChordsDoNotConsumeNativeShortcuts() {
        #expect(LectureStudyShortcut.resolve(key: "F", modifiers: .shift) == nil)
        for modifiers: NSEvent.ModifierFlags in [[], .shift, .capsLock] {
            #expect(RecordingPlayerPolicy.shortcut(characters: "F", charactersIgnoringModifiers: "f",
                specialKey: nil, modifiers: modifiers) == .toggleFullScreen)
        }
        #expect(LectureStudyShortcut.resolve(key: "d", modifiers: .command) == .watchlist)
        #expect(LectureStudyShortcut.resolve(key: "f", modifiers: []) == nil)
        #expect(LectureStudyShortcut.resolve(key: "+", modifiers: .command) == nil)
        #expect(LectureStudyShortcut.resolve(key: "f", modifiers: [.control, .shift]) == nil)
    }
}

extension LecturePlayerLifetimeTests {
    @Test func startingForDifferentRecordingClearsStaleSnapshot() {
        let controller = RecordingPlayerController(present: { _ in }, makePlayerView: { FakePlayerView() },
            activationPolicy: ActivationPolicyControl(current: { .accessory }, set: { _ in }),
            frameAutosaveName: nil, defaults: PlayerTestDefaults.throwaway(), nowPlaying: SilentNowPlaying())
        let presentation = LecturePlayerPresentation(controller: controller, recordingID: "fixture",
            sample: .init(state: .playing, position: 20))
        presentation.start()
        #expect(presentation.snapshot == .init())
    }

    /// Page and fullscreen observe the very same native player. Starting twice is idempotent;
    /// hiding either releases only its token, and callbacks remain owned by Recordings.
    @Test(.timeLimit(.minutes(2))) func presentationsReuseNativePlayerAndStopIndependently() async throws {
        let avPlayer = CountingPlayer()
        var made = 0
        var reported: [String] = []
        let controller = RecordingPlayerController(present: { _ in }, makePlayerView: { FakePlayerView() },
            makePlayer: { made += 1; return avPlayer },
            activationPolicy: ActivationPolicyControl(current: { .accessory }, set: { _ in }),
            frameAutosaveName: nil, defaults: PlayerTestDefaults.throwaway(), nowPlaying: SilentNowPlaying())
        controller.onProgress = { id, _, _ in reported.append(id) }
        let media = try await TestMedia.shared.url()
        controller.play(media, title: "Fixture", cookies: [], startAt: nil, recordingID: "fixture", metadata: nil)
        defer { controller.close() }
        // The presentations only tick a clock for an item that is really ready, so await
        // AVFoundation's own report, with no deadline of ours: loading the clip can take
        // arbitrarily long on a busy machine (#401). A stream, so the time limit can cancel it.
        let (statuses, status) = AsyncStream.makeStream(of: AVPlayerItem.Status.self)
        let item = try #require(avPlayer.currentItem)
        let observation = item.observe(\.status, options: [.initial, .new]) { item, _ in status.yield(item.status) }
        defer { observation.invalidate() }
        for await value in statuses where value != .unknown { break }
        try #require(item.status == .readyToPlay)
        // The controller's own hop for this report may not have run yet; a repeat is ignored.
        controller.itemBecameReady(generation: controller.generation)
        try #require(controller.isStartSettled)
        let page = LecturePlayerPresentation(controller: controller, recordingID: "fixture")
        let fullscreen = LecturePlayerPresentation(controller: controller, recordingID: "fixture")
        let baseline = avPlayer.active
        page.start(); page.start()
        #expect(avPlayer.active == baseline + 1)
        fullscreen.start()
        #expect(avPlayer.active == baseline + 2)
        #expect(controller.player === avPlayer)
        #expect(made == 1)
        fullscreen.stop(); fullscreen.stop()
        #expect(avPlayer.active == baseline + 1)
        page.stop()
        #expect(avPlayer.active == baseline)
        // Deliver through the production tick path, rather than invoking the closure under
        // test itself: replacing/clearing Recordings' callback now makes the assertion fail.
        reported.removeAll()
        let observer = try #require(controller.progressObserverSerial)
        controller.progressTicked(generation: controller.generation, observer: observer, position: 12)
        #expect(reported == ["fixture"])
    }
}

extension LectureRoutingTests {
    /// Archive twins require the selected Moodle ID; manual lessons use saved assignment even
    /// when their reserved archive fields cannot match any course. No assignment means singleton.
    @Test func routeUsesMoodleSelectionAndSavedWebexAssignment() {
        let courses = [101, 102].map { id in
            RemoteCourseSummary(id: Int64(id), shortName: "054321 - Analysis [2026-27]",
                displayName: "054321 - Analysis [2026-27]", isVisible: true, startDate: nil, endDate: nil)
        }
        let archive = recording("archive")
        #expect(LectureRoute.make(recording: archive, preferredID: 102, courses: courses, manual: .init()).courseID == 102)
        #expect(LectureRoute.make(recording: archive, preferredID: nil, courses: courses, manual: .init()).courseID == nil)
        var linked = ManualWebexLesson(title: "Linked", courseName: "Analysis",
            link: URL(string: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/linked-fixture")!,
            addedAt: .distantPast, courseID: 101)
        #expect(LectureRoute.make(recording: linked.recording, preferredID: 102, courses: courses,
                                 manual: ManualWebexLessons(lessons: [linked])).courseID == 101)
        linked.courseID = nil
        #expect(LectureRoute.make(recording: linked.recording, preferredID: 102, courses: courses,
                                 manual: ManualWebexLessons(lessons: [linked])).courseID == nil)
    }
}


extension LectureRoutingTests {
    /// A menu above the transport bar must receive clicks instead of falling through to AVKit;
    /// with menus closed the video center remains available to the original native view.
    @Test func fullscreenMenuReceivesInputAboveTheBar() {
        #expect(!LectureFullscreenOverlay.containsControl(x: 500, top: 500, width: 1000, height: 800))
        #expect(LectureFullscreenOverlay.containsControl(x: 500, top: 500, width: 1000, height: 800, menuOpen: true))
        #expect(LectureFullscreenOverlay.containsControl(x: 500, top: 780, width: 1000, height: 800))
    }
}

@MainActor
extension LectureRoutingTests {
    /// A superview-hosted overlay at a known size, like the one added over AVPlayerView.
    private func overlay(width: CGFloat = 1000, height: CGFloat = 800) -> (LectureFullscreenOverlay, NSView) {
        let parent = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let overlay = LectureFullscreenOverlay(rootView: AnyView(Button("x") {}.frame(maxWidth: .infinity, maxHeight: .infinity)))
        overlay.frame = parent.bounds
        parent.addSubview(overlay)
        // SwiftUI only hit-tests once laid out in a window; never shown, so nothing reaches the display.
        let window = NSWindow(contentRect: parent.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = parent
        Self.keep.append(window)
        parent.layoutSubtreeIfNeeded()
        return (overlay, parent)
    }

    nonisolated(unsafe) private static var keep: [NSWindow] = []

    /// AppKit hands `hitTest` a point in the superview's space (bottom-left origin here).
    private func hit(_ overlay: LectureFullscreenOverlay, parent: NSView, x: CGFloat, top: CGFloat) -> NSView? {
        let y = overlay.isFlipped == parent.isFlipped ? top : parent.bounds.height - top
        return overlay.hitTest(NSPoint(x: x, y: y))
    }

    /// #382: a control laid out away from the fixed zones (e.g. shifted by a safe-area inset)
    /// must still be hit; the reported frame wins over the constants, and the video stays clear.
    @Test func hitTestFollowsReportedControlFrames() {
        let (overlay, parent) = overlay()
        // Old behaviour: the exit chip centre at top 100 is outside the fixed 0...56 zone.
        #expect(!LectureFullscreenOverlay.containsControl(x: 60, top: 100, width: 1000, height: 800))
        overlay.controlFrames = [CGRect(x: 20, y: 80, width: 120, height: 40), CGRect(x: 70, y: 700, width: 860, height: 52)]
        #expect(overlay.containsControl(x: 80, top: 100))
        #expect(overlay.containsControl(x: 500, top: 726))
        #expect(overlay.containsControl(x: 80, top: 100 + LectureFullscreenOverlay.hitSlop))
        #expect(!overlay.containsControl(x: 500, top: 400))
        // Outside every reported frame the click reaches AVKit, even in the old constant zones.
        #expect(!overlay.containsControl(x: 500, top: 20))
        overlay.menuOpen = true
        #expect(overlay.containsControl(x: 500, top: 400))
        _ = parent
    }

    /// Hidden chrome never swallows a click; once shown again the same point is hit again.
    @Test func hiddenChromeIsClickThroughAndPokeRestoresIt() async {
        let (overlay, parent) = overlay()
        overlay.controlFrames = [CGRect(x: 20, y: 700, width: 960, height: 52)]
        overlay.chrome.onChange = { [weak overlay] visible in overlay?.chromeHidden = !visible }
        overlay.chrome.canHide = { true }
        #expect(hit(overlay, parent: parent, x: 500, top: 726) === overlay)
        // Real idle auto-hide (3 s while "playing"), not a hand-set flag.
        overlay.chrome.poke()
        let deadline = ContinuousClock.now + .seconds(30)
        while !overlay.chromeHidden && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(overlay.chromeHidden)
        #expect(hit(overlay, parent: parent, x: 500, top: 726) == nil)
        // Pointer or key activity shows it again, and the hit test follows.
        overlay.chrome.poke()
        #expect(!overlay.chromeHidden)
        #expect(hit(overlay, parent: parent, x: 500, top: 726) === overlay)
        overlay.chrome.stop()
    }

    /// The auto-hide never strands the chrome: while it is hidden, `poke` (any activity) shows it.
    @Test func pokeAfterAutoHideShowsChromeAgain() {
        let chrome = LectureChromeVisibility()
        var states: [Bool] = []
        chrome.onChange = { states.append($0) }
        chrome.canHide = { false }
        chrome.poke()
        #expect(chrome.visible && states.isEmpty)
        chrome.menuOpen = true
        chrome.menuOpen = false
        #expect(chrome.visible)
        chrome.stop()
    }

    /// Esc leaves full screen directly, whatever the chrome shows, and only while in full screen.
    @Test func escapeLeavesFullScreenOnlyInFullScreen() {
        func key(_ code: UInt16, _ type: NSEvent.EventType = .keyDown, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                             characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: code)!
        }
        #expect(RecordingPlayerWindow.isFullScreenEscape(key(53), fullScreen: true))
        #expect(RecordingPlayerWindow.isFullScreenEscape(key(53, flags: .capsLock), fullScreen: true))
        #expect(!RecordingPlayerWindow.isFullScreenEscape(key(53), fullScreen: false))
        #expect(!RecordingPlayerWindow.isFullScreenEscape(key(53, flags: .command), fullScreen: true))
        #expect(!RecordingPlayerWindow.isFullScreenEscape(key(53, .keyUp), fullScreen: true))
        #expect(!RecordingPlayerWindow.isFullScreenEscape(key(36), fullScreen: true))
    }
}

/// Inline lecture player chrome (#383): popover placement, audio rows and the loading surface.
@MainActor @Suite(.serialized) struct LectureInlineChromeTests {
    private struct VideoProbe: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func inlineVideoFitsWideViewport() async throws {
        let model = LectureSample.model
        let presentation = LecturePlayerPresentation(controller: nil, recordingID: model.recording.id,
            sample: .init(state: .paused, position: 10, duration: 100))
        let video = NSView()
        let page = LecturePage(model: model, presentation: presentation,
            values: RecordingsPresentation.WatchValues(RecordingsWatchProgressModel(), canEdit: true),
            canEditStudy: true, isWatchlisted: { _ in false }, setDone: { _, _ in },
            toggleWatchlist: { _ in }, open: { _ in }, video: VideoProbe(view: video), materials: EmptyView())
        let host = NSHostingView(rootView: page)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1600, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        for _ in 0..<750 {
            host.layoutSubtreeIfNeeded()
            if video.window === window && video.bounds.height > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(video.bounds.height > 0)
        #expect(video.bounds.height <= host.bounds.height + 1)
        #expect(abs(video.bounds.width / video.bounds.height - LectureMetrics.videoRatio) < 0.02)
    }

    private func elements(_ element: Any, depth: Int = 0) -> [AnyObject] {
        guard depth < 40 else { return [] }
        let object = element as AnyObject
        let children: [Any] = (object.accessibilityChildren?() ?? nil) ?? []
        return [object] + children.flatMap { elements($0, depth: depth + 1) }
    }

    /// Hosts `view` in an invisible window and polls the accessibility tree until `ready`.
    private func hosted<V: View>(_ view: V, size: NSSize, ready: ([AnyObject]) -> Bool) async throws -> [AnyObject] {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        window.orderFront(nil)
        AssistiveClient.acquire()
        defer { window.close(); AssistiveClient.release() }
        var found: [AnyObject] = []
        for _ in 0..<750 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            found = elements(window)
            if ready(found) { break }
        }
        return found
    }

    #if DEBUG
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2"), arguments: [CGFloat(316), CGFloat(640)]) func scrubberFrameStaysStableAsPlaybackLoads(width: CGFloat) async throws {
        let loading = LecturePlayerPresentation(controller: nil, recordingID: "fixture",
            sample: .init(state: .loading))
        let loaded = LecturePlayerPresentation(controller: nil, recordingID: "fixture",
            sample: .init(state: .paused, position: 100, duration: 7200, audio: .off(preferred: .levelled)))
        let host = NSHostingView(rootView: LecturePlayerChrome(presentation: loading, hueIndex: 1).frame(width: width))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        AssistiveClient.acquire()
        window.orderFront(nil)
        defer { window.close(); AssistiveClient.release() }

        func frame() async throws -> CGRect {
            for _ in 0..<750 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
                if let scrubber = elements(window).first(where: { $0.accessibilityIdentifier?() == "lecture-scrubber" }),
                   let frame = scrubber.accessibilityFrame?(), frame.width > 0 { return frame }
            }
            throw CocoaError(.coderValueNotFound)
        }
        let before = try await frame()
        host.rootView = LecturePlayerChrome(presentation: loaded, hueIndex: 1).frame(width: width)
        let after = try await frame()
        #expect(abs(before.minX - after.minX) < 1)
        #expect(abs(before.width - after.width) < 1)
        #expect(after.width >= 60)
        let contentFrame = window.convertToScreen(host.convert(host.bounds, to: nil))
        for id in ["lecture-transport-playPause", "lecture-transport-backward", "lecture-transport-forward",
                   "lecture-speed", "lecture-audio", "lecture-fullscreen"] {
            let control = try #require(elements(window).first { $0.accessibilityIdentifier?() == id })
            let bounds = try #require(control.accessibilityFrame?())
            #expect(bounds.minX >= contentFrame.minX - 1 && bounds.maxX <= contentFrame.maxX + 1, "clipped \(id): \(bounds)")
        }
    }
    #endif

    /// Inline the popover is centred over its chip and kept inside the bar; the old code left it at
    /// the far left whatever chip opened it. Fullscreen keeps its original centring.
    @Test func inlinePopoverSitsOverItsChipInsideTheBar() {
        let width = ComponentVideoMenu.width
        let bar: CGFloat = 700
        func x(_ chip: CGRect?, fullscreen: Bool = false) -> CGFloat {
            LecturePlayerChrome.popoverX(chip: chip, barWidth: bar, fullscreen: fullscreen)
        }
        #expect(x(CGRect(x: 400, y: 0, width: 60, height: 28)) == 430 - width / 2)
        #expect(x(CGRect(x: 0, y: 0, width: 40, height: 28)) == 0)
        #expect(x(CGRect(x: 650, y: 0, width: 40, height: 28)) == bar - width)
        #expect(x(nil) == bar - width)
        #expect(LecturePlayerChrome.popoverX(chip: CGRect(x: 0, y: 0, width: 10, height: 10), barWidth: 100, fullscreen: false) == 0)
        #expect(x(CGRect(x: 650, y: 0, width: 40, height: 28), fullscreen: true) == 670 - width / 2)
        #expect(x(CGRect(x: 0, y: 0, width: 40, height: 28), fullscreen: true) == 0)
    }

    /// The tooltip begins with «feature: name», the row's own title: only what follows is shown.
    @Test func audioRowSubtitleDropsTheRepeatedTitle() {
        #expect(LecturePlayerChrome.audioSubtitle("Enhanced audio: Off") == nil)
        #expect(LecturePlayerChrome.audioSubtitle("Enhanced audio: Off\n") == nil)
        #expect(LecturePlayerChrome.audioSubtitle("Enhanced audio: Off\nInstall ffmpeg to enable it.") == "Install ffmpeg to enable it.")
        let failed = RecordingPlayerPolicy.audioSelector(.failed(BilingualText("Errore", "Failed"), preferred: .levelled))
        let subtitles = failed?.segments.map { LecturePlayerChrome.audioSubtitle($0.toolTip) }
        #expect(subtitles?.allSatisfy { $0 != nil } == true)
        #expect(RecordingPlayerPolicy.audioSelector(.off(preferred: .levelled))?.segments.allSatisfy { LecturePlayerChrome.audioSubtitle($0.toolTip) == nil } == true)
    }

    /// The popover is laid over a 44 pt bar and so proposed only that height; rows with a subtitle
    /// must still get their own height and stay one under the other.
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func menuRowsDoNotOverlapInABarSizedProposal() async throws {
        let items: [ComponentMenu.Item] = (0..<3).map {
            .init(id: "r\($0)", title: "Title \($0)", subtitle: "A subtitle that is long enough to wrap onto a second line in the menu \($0)")
        }
        let view = ComponentVideoMenu(heading: "Heading", items: items)
            .frame(width: 300, height: ComponentMetrics.player.height, alignment: .bottomLeading)
            .frame(width: 300, height: 400, alignment: .bottomLeading)
        func isRow(_ element: AnyObject) -> Bool { (element.accessibilityIdentifier?() ?? "").hasPrefix("component-menu-item-") }
        let rows = try await hosted(view, size: NSSize(width: 300, height: 400)) { $0.filter(isRow).count == 3 }.filter(isRow)
        try #require(rows.count == 3)
        var frames: [CGRect] = []
        for row in rows { frames.append(try #require(row.accessibilityFrame?())) }
        frames.sort { $0.minY < $1.minY }
        for (a, b) in zip(frames, frames.dropFirst()) { #expect(a.intersection(b).height < 0.5, "rows overlap: \(a) \(b)") }
        // A title over a wrapped subtitle needs well over the single-line minimum; squeezed to it
        // (24 pt), the two texts drew over each other.
        for frame in frames { #expect(frame.height > ComponentMetrics.menuItem.height + 20, "row squeezed to \(frame.height)") }
    }

    /// The spinner exists only while the item loads, with its own accessible name.
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func loadingSpinnerOnlyWhileLoading() async throws {
        func spinners(loading: Bool) async throws -> [AnyObject] {
            let view = ComponentLectureVideo(video: Color.black, controls: EmptyView(), loading: loading).frame(width: 320, height: 200)
            return try await hosted(view, size: NSSize(width: 320, height: 200)) { _ in false }
                .filter { ($0.accessibilityIdentifier?() ?? "") == "lecture-loading" }
        }
        let shown = try await spinners(loading: true)
        #expect(!shown.isEmpty)
        #expect(shown.contains { ($0.accessibilityLabel?() ?? "").isEmpty == false })
        #expect(try await spinners(loading: false).isEmpty)
    }

    #if DEBUG
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func inlineOpeningAndReadinessShowLoadingOnlyWhilePending() async throws {
        func shows(_ state: LectureControlPolicy.State, opening: Bool, problem: String? = nil) async throws -> Bool {
            let presentation = LecturePlayerPresentation(controller: nil, recordingID: "fixture",
                sample: .init(state: state, problem: problem))
            let view = LectureLoadingOverlay(presentation: presentation, isOpening: opening).frame(width: 100, height: 100)
            return try await hosted(view, size: NSSize(width: 100, height: 100)) { elements in
                elements.contains { $0.accessibilityIdentifier?() == "lecture-loading" }
            }.contains { $0.accessibilityIdentifier?() == "lecture-loading" }
        }
        #expect(try await shows(.signedOut, opening: true))
        #expect(try await shows(.loading, opening: false))
        #expect(try await !shows(.paused, opening: false))
        #expect(try await !shows(.signedOut, opening: false))
        #expect(try await !shows(.failed, opening: true, problem: "Unavailable"))
    }
    #endif

    /// VoiceOver reads the scrubber as elapsed of total, and drops what it cannot say.
    @Test func spokenPositionReadsElapsedOfTotal() {
        let text = LectureModel.spokenPosition(725, duration: 5400)
        #expect(text.contains("12 min 5 s") && text.contains("1 h 30 min"))
        #expect(LectureModel.spokenPosition(3600, duration: 7200).contains("1 h") )
        #expect(LectureModel.spokenPosition(42, duration: nil) == "42 s")
        #expect(!LectureModel.spokenPosition(.nan, duration: nil).isEmpty)
        #expect(LectureModel.spokenPosition(-1, duration: .infinity) == LectureModel.spokenPosition(nil, duration: nil))
    }
}
