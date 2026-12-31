import AppKit
import BeepbarCore
import Foundation
import Testing
@testable import BeepbarApp
@testable import BeepbarEngine

/// The Recordings view model (#488) on its own: snapshots in, published values and commands out. No engine,
/// window or clock.
@MainActor struct RecordingsViewModelTests {
    /// Records what the view model sends and hands it the snapshots a test makes.
    final class Link: RecordingsEngineLink {
        var recordingsSnapshot = RecordingsSnapshot()
        var onRecordings: (@MainActor (RecordingsSnapshot) -> Void)? {
            didSet { onRecordings?(recordingsSnapshot) }
        }
        var status = EngineStatus.ok
        private(set) var commands: [RecordingsCommand] = []
        func submit(_ command: EngineCommand) -> EngineStatus {
            if case .recordings(let command) = command { commands.append(command) }
            return status
        }
        func settleRecordings() async {}
        func deliver(_ change: (inout RecordingsSnapshot) -> Void) {
            change(&recordingsSnapshot)
            onRecordings?(recordingsSnapshot)
        }
        func forget() { commands = [] }
    }

    private let link = Link()
    private let player = FakeRecordingPlayer()
    private let key = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
    private let lecture = RecmanRecording(id: "a", courseCode: "058167", academicYear: 2026, title: "Lezione a",
        recordedAt: Date(timeIntervalSince1970: 1_790_000_000), kind: "Lezione", duration: "90 min", size: nil,
        previewURL: URL(string: "https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link=1&transfer_id=a")!)
    private var identity: String { RecordingsStudyState.identity(lecture) }

    private func course(_ id: Int64, _ name: String) -> RemoteCourseSummary {
        RemoteCourseSummary(id: id, shortName: "058167 - \(name) [2026-27]", displayName: "058167 - \(name) [2026-27]", isVisible: true, startDate: nil, endDate: nil)
    }

    private func makeController() -> RecordingsController {
        RecordingsController(engine: link, defaults: MemoryCountingDefaults.isolated(), isAvailable: { true },
                             openURL: { _ in }, copy: { _ in }, makePlayer: { [player] in player })
    }

    /// Account 1, signed in, one course with one lecture.
    private func ready(owner: Int = 1) {
        link.deliver {
            $0 = RecordingsSnapshot()
            $0.ownerUserID = owner
            $0.isEnabled = true
            $0.access = .ready
            $0.keys = [1: key]
            var listing = CourseRecordings()
            listing.recordings = [lecture]
            listing.seenIDs = []
            $0.listings = [key: listing]
        }
    }

    private func playing(_ phase: PlaybackSnapshot.Phase, streamID: UInt64 = 1) {
        link.deliver {
            var playback = PlaybackSnapshot(lessonID: identity, courseID: 1, title: "Lezione a", streamID: streamID)
            playback.phase = phase
            playback.stream = phase == .opening ? nil : URL(string: "https://example.com/a.mp4")
            $0.playback = playback
        }
    }

    // MARK: One account at a time (#97, #191)

    @Test func anotherAccountClosesThePlayerAndKeepsNothingOfTheOneBefore() {
        let controller = makeController()
        ready()
        controller.play(lecture)
        playing(.ready)
        controller.collapsedWatchlistSections = ["058167-2026"]
        link.forget()

        ready(owner: 2)

        #expect(!player.isOpen)
        #expect(controller.collapsedWatchlistSections.isEmpty)
        #expect(controller.progressOwner == 2)
        // The old lecture's last report belongs to nobody any more.
        #expect(link.commands.isEmpty)
    }

    @Test func anOwnerChangeWithTheSameListsStillReachesTheViewModel() {
        let controller = makeController()
        ready()
        let progress = controller.progressIdentity
        ready(owner: 2)
        #expect(controller.progressIdentity != progress)
        #expect(controller.manualLessonOwner == 2)
    }

    // MARK: Leaving a course (#238)

    /// #918, P1-5: the panel's «Annulla» takes the tick back; an untick would block automatic completion.
    @Test func thePanelsUndoAsksForAnUndoNotAnUntick() async {
        let controller = makeController()
        ready()
        link.forget()
        _ = await controller.undoDoneAfterPendingSave(lecture).value
        #expect(link.commands == [.undoDone(lessonID: identity)])
    }

    @Test func leavingTheOpenCourseMarksItSeenOnce() {
        let controller = makeController()
        ready()
        controller.pageAppeared()
        controller.refresh([], selected: key)
        link.forget()

        controller.windowClosed()
        controller.windowClosed()

        #expect(link.commands.filter { $0 == .markSeen(courseID: 1) }.count == 1)
    }

    @Test func leavingAfterAnAccountChangeMarksNothingOfTheNextAccount() {
        let controller = makeController()
        ready()
        controller.pageAppeared()
        controller.refresh([], selected: key)
        ready(owner: 2)
        link.forget()

        controller.windowClosed()

        #expect(!link.commands.contains(.markSeen(courseID: 1)))
    }

    @Test func aCourseHiddenBehindTheSignInScreenIsNotLeft() {
        let controller = makeController()
        ready()
        controller.pageAppeared()
        controller.refresh([], selected: key, showing: false)
        link.forget()

        controller.windowClosed()

        #expect(!link.commands.contains(.markSeen(courseID: 1)))
    }

    // MARK: The Watchlist

    @Test func theWatchlistCountIncludesAddedLessonsAndItsSectionsReopenOnSignOut() {
        let controller = makeController()
        ready()
        #expect(controller.watchlistCount() == 0)
        link.deliver {
            _ = try? $0.added.add(
                link: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/abc",
                title: "Guest", courseName: "", courseID: nil)
        }
        #expect(controller.watchlistCount() == 1)

        controller.collapsedWatchlistSections = ["course"]
        controller.turnOff()
        #expect(controller.collapsedWatchlistSections.isEmpty)
    }

    // MARK: The player window

    @Test func thePolicyHandOverReachesOnlyAnOpenPlayer() {
        var made = 0
        let controller = RecordingsController(engine: link, defaults: MemoryCountingDefaults.isolated(), isAvailable: { true },
                                              openURL: { _ in }, copy: { _ in }, makePlayer: { [player] in made += 1; return player })
        ready()
        controller.keepPolicyAfterLecture(.accessory)
        #expect(made == 0 && !controller.isPlayerOpen, "asking about the player never creates it")

        controller.play(lecture)
        playing(.ready)
        controller.keepPolicyAfterLecture(.accessory)

        #expect(player.adoptedPolicies == [.accessory])
    }

    // MARK: Added lessons

    @Test func theLessonReturnedByAnAddIsTheOneTheEngineMakes() throws {
        let controller = makeController()
        ready()
        link.deliver { $0.canAddLessons = true }
        link.forget()

        let lesson = try controller.addManualLesson(
            link: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/abc",
            title: "Lab", courseName: "A", courseID: 1).get()

        guard case .addLesson(_, _, _, let id) = link.commands.first else { Issue.record("no command"); return }
        #expect(id == lesson.id)
    }

    // MARK: The spinner of a Play

    @Test func aRefusedPlayOfAStoppedLectureEndsItsSpinner() async {
        let controller = makeController()
        ready()
        controller.play(lecture)
        playing(.opening)
        playing(.stopped)
        // The engine refuses on its own actor: the snapshot keeps the stopped playback.
        controller.play(lecture)
        #expect(controller.openingRecordingID == lecture.id)

        for _ in 0..<100 where controller.openingRecordingID != nil { await Task.yield() }

        #expect(controller.openingRecordingID == nil)
    }

    @Test func aDoubleClickLooksTheLectureUpOnce() {
        let controller = makeController()
        ready()
        link.forget()

        // The second click comes before the engine's first snapshot of the lookup (#194).
        controller.play(lecture)
        controller.play(lecture)

        #expect(link.commands.count { $0 == .play(lessonID: identity, courseID: 1) } == 1)
    }

    /// #918: «Copy link» and «Open in browser» end also when the engine drops the lookup without an answer.
    @Test func aLinkLookupTheEngineDropsFreesTheRow() {
        let controller = makeController()
        ready()
        controller.copyLink(lecture)
        // Just after the click the engine holds no lookup yet: the row waits.
        link.deliver { $0.email = nil }
        #expect(controller.openingRecordingID == lecture.id)
        link.deliver { $0.link = LessonLink(lessonID: identity) }
        link.deliver { $0.link = nil }
        #expect(controller.openingRecordingID == nil)
    }

    // MARK: A lecture that left the player

    @Test func theLiveValuesGoWithTheLectureWhetherReplacedOrLeft() async {
        let controller = makeController()
        ready()
        let route = LectureRoute(recording: lecture, courseID: 1, owner: 1)
        controller.playFromLecture(route)
        playing(.ready)
        player.tick(at: 1_000)
        #expect(controller.watchProgress.live[identity] != nil)

        controller.leaveInlineLecture(route)
        for _ in 0..<100 where controller.watchProgress.live[identity] != nil { await Task.yield() }

        #expect(controller.watchProgress.live[identity] == nil)
    }

    @Test func aStreamForALectureNotListedYetStartsWhenItsListArrives() {
        let controller = makeController()
        ready()
        link.deliver { $0.listings = [:] }
        // As after an agent's Play: the engine has the stream, the list is still being read.
        playing(.ready)
        #expect(player.plays.isEmpty)

        link.deliver {
            var listing = CourseRecordings()
            listing.recordings = [lecture]
            $0.listings = [key: listing]
        }

        #expect(player.plays.count == 1)
        _ = controller
    }

    // MARK: `recordings play` of the agent CLI (#603)

    @Test func anAgentsPlayRaisesThePlayerItOpens() {
        let controller = makeController()
        ready()
        // The engine has started looking the lecture up; no player exists yet.
        playing(.opening)
        controller.showAgentPlayback()
        #expect(player.plays.isEmpty)

        playing(.ready)
        #expect(player.plays.count == 1 && player.raised == 1)

        // A later stream of the same playback (a recovery) does not take the screen again.
        playing(.ready, streamID: 2)
        #expect(player.plays.count == 2 && player.raised == 1)
    }

    @Test func anAgentsPlayRaisesAPlayerAlreadyOpen() {
        let controller = makeController()
        ready()
        controller.play(lecture)
        playing(.ready)
        #expect(player.raised == 0)

        controller.showAgentPlayback()

        #expect(player.raised == 1)
    }

    // MARK: A click on a menu line

    @Test func aMenuPlayBringsTheOpenLectureForwardInsteadOfReplayingIt() {
        let controller = makeController()
        ready()
        controller.play(lecture)
        playing(.ready)
        link.forget()

        #expect(controller.playFromMenu(lecture, owner: 1))

        #expect(player.broughtToFront == 1 && player.plays.count == 1)
        #expect(link.commands.isEmpty)
    }

    @Test func aMenuPlayNeedsTheWindowWhenOffOrSignedOutAndIgnoresAnotherAccountsLine() {
        let controller = makeController()
        ready()
        link.forget()
        #expect(controller.playFromMenu(lecture, owner: 2), "handled: a stale click does nothing")
        link.deliver { $0.access = .needsSignIn }
        #expect(!controller.playFromMenu(lecture, owner: 1))
        link.deliver { $0.isEnabled = false; $0.access = .off }
        #expect(!controller.playFromMenu(lecture, owner: 1))
        #expect(link.commands.isEmpty)
    }

    @Test(arguments: [(menu: true, page: false, asks: true), (menu: true, page: true, asks: false), (menu: false, page: false, asks: false)])
    func onlyAMenuPlaysFailureWithNoPageAsksForTheCoursePage(menu: Bool, page: Bool, asks: Bool) {
        let controller = makeController()
        var asked: [RecmanCourseKey] = []
        controller.onMenuPlayNeedsPage = { asked.append($0) }
        ready()
        if page { controller.pageAppeared() }
        if menu { _ = controller.playFromMenu(lecture, owner: 1) } else { controller.play(lecture) }

        playing(.stopped)

        #expect(asked == (asks ? [key] : []))
    }

    // MARK: Now Playing (#243)

    @Test func thePlayerGetsTheCourseTheStudentPlayedFrom() throws {
        let courses = [course(7, "A"), course(8, "B")]
        let controller = RecordingsController(engine: link, defaults: MemoryCountingDefaults.isolated(), isAvailable: { true },
                                              openURL: { _ in }, copy: { _ in }, makePlayer: { [player] in player }, courses: { courses })
        ready()

        controller.play(lecture, courseID: 8)
        playing(.ready)

        let expected = RecordingPlaybackMetadata(recording: lecture, course: courses[1], streamTitle: "Lezione a")
        #expect(try #require(player.metadatas.first) == expected)
    }

    @Test func thePlaybackCourseRules() {
        let (a, b) = (course(7, "A"), course(8, "B"))
        let other = RemoteCourseSummary(id: 9, shortName: "099999 - X [2026-27]", displayName: "099999 - X [2026-27]", isVisible: true, startDate: nil, endDate: nil)
        #expect(RecordingsController.playbackCourse(for: lecture, preferredID: 8, in: [a, b]) == b)
        #expect(RecordingsController.playbackCourse(for: lecture, preferredID: nil, in: [a, b]) == nil)
        #expect(RecordingsController.playbackCourse(for: lecture, preferredID: 9, in: [a, other]) == a)
        #expect(RecordingsController.playbackCourse(for: lecture, preferredID: nil, in: [other]) == nil)
    }

    // MARK: Settings and system signals

    @Test func theEmailFieldRules() {
        let confirmed = PolimiEmail("a.b@polimi.it")
        #expect(RecordingsController.emailFieldState(draft: "  ", confirmed: nil) == .empty)
        #expect(RecordingsController.emailFieldState(draft: "", confirmed: confirmed) == .removable)
        #expect(RecordingsController.emailFieldState(draft: "A.B@polimi.it", confirmed: confirmed) == .confirmed)
        #expect(RecordingsController.emailFieldState(draft: "c.d@polimi.it", confirmed: confirmed) == .ready(PolimiEmail("c.d@polimi.it")!))
        #expect(RecordingsController.emailFieldState(draft: "c.d@gmail.com", confirmed: confirmed) == .invalid)
        #expect(RecordingsController.emailFieldState(draft: "a.b", confirmed: nil) == .invalid)
    }

    @Test func activationAndWakeWarmTheEngine() async {
        let app = NotificationCenter(), workspace = NotificationCenter()
        let controller = RecordingsController(engine: link, defaults: MemoryCountingDefaults.isolated(), isAvailable: { true },
                                              observesSystem: true, notificationCenter: app, workspaceNotificationCenter: workspace)
        app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        for _ in 0..<100 where link.commands.count < 2 { await Task.yield() }

        let signals = link.commands.compactMap { if case .warmUp(let signal, _, _) = $0 { signal } else { nil } }
        #expect(signals == [.appActivated, .wake])
        _ = controller
    }

    // MARK: Turning off

    @Test func turningOffReportsTheLecturesPlaceBeforeTheSwitch() {
        let controller = makeController()
        ready()
        controller.play(lecture)
        playing(.ready)
        link.forget()

        controller.setEnabled(false)

        let closed = link.commands.firstIndex { if case .report(.closed, _, _, _) = $0 { true } else { false } }
        let off = link.commands.firstIndex(of: .setEnabled(false))
        #expect(closed != nil && off != nil && closed! < off!)
    }
}
