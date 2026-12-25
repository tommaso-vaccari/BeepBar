import AppKit
import BeepbarCore
import Foundation
import Testing
@testable import BeepbarApp
@testable import BeepbarEngine

/// Rules 4.0.x kept in the Mac controller, on the view model (#488): what leaving a course reads (#238), what the
/// player is told about the lecture (#243) and what the Watchlist counts.
@MainActor struct RecordingsPortedRulesTests {
    private final class World {
        var courses: [RemoteCourseSummary] = []
        var opened: [URL] = []
    }

    private let link = RecordingsViewModelTests.Link()
    private let player = FakeRecordingPlayer()
    private let world = World()
    private let key = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
    private let lecture = RecmanRecording(id: "a", courseCode: "058167", academicYear: 2026, title: "Lezione a",
        recordedAt: Date(timeIntervalSince1970: 1_790_000_000), kind: "Lezione", duration: "90 min", size: nil,
        previewURL: URL(string: "https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link=1&transfer_id=a")!)
    private var identity: String { RecordingsStudyState.identity(lecture) }

    private func course(_ id: Int64, _ name: String) -> RemoteCourseSummary {
        RemoteCourseSummary(id: id, shortName: "058167 - \(name) [2026-27]", displayName: "058167 - \(name) [2026-27]",
                            isVisible: true, startDate: nil, endDate: nil, imageURL: URL(string: "https://webeep.polimi.it/\(id).png"))
    }

    private func makeController() -> RecordingsController {
        RecordingsController(engine: link, defaults: MemoryCountingDefaults.isolated(), isAvailable: { true },
                             openURL: { [world] in world.opened.append($0) }, copy: { _ in },
                             makePlayer: { [player] in player }, courses: { [world] in world.courses })
    }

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

    private func playing(_ phase: PlaybackSnapshot.Phase = .ready, streamID: UInt64 = 1) {
        link.deliver {
            var playback = PlaybackSnapshot(lessonID: identity, courseID: 1, title: "Lezione a", streamID: streamID)
            playback.phase = phase
            playback.stream = phase == .opening ? nil : URL(string: "https://example.com/\(streamID).mp4")
            $0.playback = playback
        }
    }

    private var marked: Int { link.commands.filter { $0 == .markSeen(courseID: 1) }.count }

    // MARK: Leaving a course (#238)

    @Test func aRebuiltPageForALanguageSwitchIsNotLeavingTheCourse() async {
        let controller = makeController()
        ready()
        controller.pageAppeared()
        controller.refresh([], selected: key)

        controller.pageDisappeared()
        controller.pageAppeared()
        for _ in 0..<10 { await Task.yield() }

        #expect(marked == 0)
        #expect(!link.commands.contains(.setPagePresence(.left)), "nor is the browser dropped")
    }

    @Test func theSignInScreenReplacingTheCourseLeavesIt() {
        let controller = makeController()
        ready()
        controller.pageAppeared()
        controller.refresh([], selected: key)

        controller.refresh([], selected: key, showing: false)

        #expect(marked == 1)
    }

    @Test func aCourseIsReadOnlyAfterItWasShownAndThenLeft() {
        let controller = makeController()
        ready()
        controller.pageAppeared()
        controller.refresh([key], selected: nil)
        controller.refresh([], selected: key)
        #expect(marked == 0, "opening it keeps the dots")

        controller.refresh([key], selected: nil)

        #expect(marked == 1)
    }

    // MARK: What the player is told (#243)

    @Test func aRecoveryKeepsTheCourseAndPicture() throws {
        let controller = makeController()
        world.courses = [course(7, "A"), course(8, "B")]
        ready()
        controller.play(lecture, courseID: 8)
        playing()

        playing(.ready, streamID: 2)

        let metadata = try player.metadatas.map { try #require($0) }
        #expect(metadata.count == 2 && metadata.allSatisfy { $0.courseName == "B" && $0.artworkURL == world.courses[1].imageURL })
    }

    /// Closed, closed before it was ready, or replaced by another account's lists: the next Play reads again.
    @Test(arguments: ["closed", "closedBeforeReady", "account"])
    func aReplayReadsTheCourseAgain(how: String) throws {
        let controller = makeController()
        world.courses = [course(7, "OLD")]
        ready()
        controller.play(lecture)
        playing(how == "closedBeforeReady" ? .opening : .ready)
        switch how {
        case "account": ready(owner: 2)
        case "closed": player.close()
        default: controller.closePlayer()
        }

        world.courses = [course(9, "NEW")]
        if how != "account" { ready() }
        controller.play(lecture)
        playing(.ready, streamID: 2)

        let metadata = try #require(player.metadatas.last ?? nil)
        #expect(metadata.courseName == "NEW" && metadata.artworkURL == world.courses[0].imageURL)
    }

    /// A menu Play that never reached the player must not choose the course of the next account's Play.
    @Test func aMenuCourseNeverPlayedDoesNotSurviveAnAccountChange() throws {
        let controller = makeController()
        world.courses = [course(7, "A"), course(8, "B")]
        ready()
        #expect(controller.playFromMenu(lecture, owner: 1, courseID: 8))
        playing(.browser)

        ready(owner: 2)
        controller.play(lecture, courseID: 7)
        playing(.ready, streamID: 2)

        #expect(try #require(player.metadatas.last ?? nil).courseName == "A")
    }

    /// `chooseRoot` puts the activation policy back only when it raised it and nothing else has changed it since,
    /// and hands it to an open lecture instead of dropping the Dock icon.
    @Test func thePanelPolicyOutcome() {
        typealias Controller = WeBeepAuthenticationController
        #expect(Controller.panelPolicyOutcome(previous: .accessory, current: .regular, playerOpen: false) == .restore)
        #expect(Controller.panelPolicyOutcome(previous: .accessory, current: .regular, playerOpen: true) == .handToPlayer)
        #expect(Controller.panelPolicyOutcome(previous: .regular, current: .regular, playerOpen: true) == .leave)
        #expect(Controller.panelPolicyOutcome(previous: .accessory, current: .accessory, playerOpen: false) == .leave)
        #expect(Controller.panelPolicyOutcome(previous: .accessory, current: .prohibited, playerOpen: false) == .leave)
    }

    // MARK: The Watchlist

    @Test func theWatchlistCountKeepsDoneLessons() {
        let controller = makeController()
        ready()

        link.deliver {
            $0.study.bookmarks = [.init(recording: lecture, courseName: "A")]
            $0.progress = [identity: RecordingWatchEntry(completed: .manual)]
        }

        #expect(controller.watchlistCount() == 1)
    }
}
