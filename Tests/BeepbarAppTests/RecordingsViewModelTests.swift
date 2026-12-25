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
        previewURL: URL(string: "https://onlineservices.polimi.it/x?transfer_id=a")!)
    private var identity: String { RecordingsStudyState.identity(lecture) }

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

    // MARK: Added lessons

    @Test func theLessonReturnedByAnAddIsTheOneTheEngineMakes() throws {
        let controller = makeController()
        ready()
        link.deliver { $0.canAddLessons = true }
        link.forget()

        let lesson = try controller.addManualLesson(
            link: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/abc",
            title: "Lab", courseName: "A", courseID: 1).get()

        guard case .addLesson(_, _, _, let id) = link.commands.first else { return Issue.record("no command") }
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

    // MARK: The menu, with nobody listening (no window opened in this launch)

    @Test func theMenuAsksForTheViewModelOnlyWhenThereIsSomethingToShow() {
        var snapshot = RecordingsSnapshot()
        snapshot.isEnabled = true
        #expect(!EngineHost.menuShows(snapshot))
        snapshot.access = .needsSignIn
        #expect(EngineHost.menuShows(snapshot))
        snapshot.access = .ready
        snapshot.summaries = [key: CourseWatchSummary(done: 0, total: 1, remainingMinutes: 90, unknownDurationCount: 0)]
        #expect(EngineHost.menuShows(snapshot))
        snapshot.isEnabled = false
        #expect(!EngineHost.menuShows(snapshot))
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
