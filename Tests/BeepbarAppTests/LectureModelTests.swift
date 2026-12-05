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

    /// Header fields come from the selected cached lesson/course, not from the player title.
    @Test func headerUsesSelectedFixture() {
        let recording = lesson("15", day: 1)
        let model = LectureModel.make(recording: recording, courseName: "Numerical Analysis", abbreviation: "NAML", hueIndex: 1, lessons: [recording])
        #expect(model.title == recording.title)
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
    @Test func renderedTransportButtonsDispatchActions() async throws {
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
            for _ in 0..<50 {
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
    /// Page and fullscreen observe the very same native player. Starting twice is idempotent;
    /// hiding either releases only its token, and callbacks remain owned by Recordings.
    @Test func presentationsReuseNativePlayerAndStopIndependently() async throws {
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
        let deadline = Date().addingTimeInterval(10)
        while !controller.isStartSettled && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller.isStartSettled)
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

    @Test func closingTheNativeWindowReturnsToThePageOnlyWhileTheInlinePageIsLive() {
        #expect(RecordingPlayerController.hostsVideoInline(prefersInline: true, hostHasWindow: true, isFullScreen: false))
        #expect(!RecordingPlayerController.hostsVideoInline(prefersInline: true, hostHasWindow: false, isFullScreen: false))
        #expect(!RecordingPlayerController.hostsVideoInline(prefersInline: false, hostHasWindow: true, isFullScreen: false))
        #expect(!RecordingPlayerController.hostsVideoInline(prefersInline: true, hostHasWindow: true, isFullScreen: true))
    }
}
