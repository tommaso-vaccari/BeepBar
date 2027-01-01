@testable import BeepbarCore  // `MaterialCatalog.shortID`
@testable import BeepbarEngine
import Foundation
import Testing

// The bytes of every command and every code of the schema (#600). The schema is version 1 and only
// grows: a change here is a change agents see. More of `materials` is in
// `AgentCLITests.materialsDocument`. The exhaustive switches make a new command, error, state or
// failure stop the build of this file until it has a document.

/// The document as it was written, with only what differs from run to run replaced: parsing and
/// encoding it again would hide a change of key order or escaping.
private func golden(_ response: AgentCLIResponse) -> String {
    String(decoding: response.json, as: UTF8.self)
        .replacingOccurrences(of: #""operationId":"[0-9A-F-]{36}""#, with: #""operationId":"ID""#, options: .regularExpression)
        // Absolute paths only: a path inside the sync folder is part of the document.
        .replacingOccurrences(of: #""path":"(/|[A-Za-z]:)(\\.|[^"\\])*""#, with: #""path":"PATH""#, options: .regularExpression)
}

private struct Scripted: AgentCLIEnrolment {
    func enrolSelf(courseID: Int64, instanceID: Int64, key: String?, token: String) async throws {
        Issue.record("nothing was confirmed")
    }
}

private func makeWorld() -> World {
    let world = World()
    world.moodle.found = [DiscoveredCourse(id: 3, shortName: "C3", displayName: "Course 3", teachers: ["T"])]
    world.moodle.methods = [EnrolmentMethod(id: 11, courseID: 3, type: "self", availability: .available)]
    world.moodle.contents[1] = RemoteCourseContents(sections: [], issueCount: 0, pageFiles: [pageFile("a.pdf")])
    world.context.root = AgentCLIRoot(id: UUID(), path: "/synced")
    world.openConflicts = [AgentCLIConflict(id: conflictUUID, courseID: 1, path: "C/a.pdf", detectedAt: Date(timeIntervalSince1970: 0))]
    world.keepBothAnswer = .success(KeepBothResult(outcome: .kept(copies: [try! RelativePath("C/a (1).pdf")]), path: "C/a.pdf"))
    world.player = { _, _, _ in AgentCLIPlayedRecording(lessonID: "2026:058167:a", courseID: 1, title: "Lezione") }
    var courses = CoursesSnapshot()
    courses.courses = [1, 2].map { CourseSnapshot(id: $0, shortName: "", abbreviation: "", displayName: "", title: "", sidebarName: "", folder: "", isEnabled: true, isVisible: true, startDate: nil, endDate: nil, imageURL: nil) }
    courses.freshness = .current
    let archive = EngineRecordingsTests.key
    var recordings = RecordingsSnapshot()
    (recordings.isEnabled, recordings.ownerUserID, recordings.keys) = (true, 1, [1: archive])
    recordings.listings[archive] = CourseRecordings(recordings: [EngineRecordingsTests.lecture("a")], updatedAt: world.clock.now())
    recordings.progress[EngineRecordingsTests.identity("a")] = RecordingWatchEntry(furthest: 0.5)
    world.recordings = (courses, recordings)
    let clock = world.clock
    world.enrolmentHost = AgentCLIEnrolmentHost(
        api: { _ in Scripted() }, sleep: { try await clock.sleep(until: $0) }, confirmationsChanged: {}, enrolled: {}, openPage: { _ in true })
    return world
}

private let conflictUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
private let conflictID = "conflict-00000000-0000-0000-0000-000000000001"
private let fetched = #""fetchedAt":"2001-01-01T00:00:00Z""#
private let course = #""enrolled":false,"enrolmentMethods":[],"id":"3","name":"Course 3","shortName":"C3","teachers":["T"]"#
private let courseURL = #""url":"https://webeep.polimi.it/course/view.php?id=3""#

private func fileID(_ name: String) -> String {
    MaterialCatalog.shortID(courseID: 1, moduleID: 5, identity: "1:5:/:\(name)")
}

private func fileRow(_ name: String, id: String, ambiguous: Bool = false) -> String {
    (ambiguous ? #"{"ambiguous":true,"courseId":"1","downloadable":false,"# : #"{"courseId":"1","downloadable":true,"#)
        + #""fileName":"\#(name)","folderPath":"/","id":"\#(id)","kind":"file","localPath":null,"matchedIn":[],"#
        + #""modifiedAt":"2023-11-14T22:13:20Z","module":"Temi d'esame","section":"Esami","size":10,"type":"pdf"}"#
}

/// One per case of `AgentCLICommand`.
private enum Command: CaseIterable {
    case searchCourses, courseInfo, enrol, leaveCourse, joinedCourses, selectCourse, materials, download, operations, listConflicts, keepBoth, listRecordings, playRecording, settings, setSetting, sync, cancelSync, status, runs

    init(_ command: AgentCLICommand) {
        switch command {
        case .searchCourses: self = .searchCourses
        case .courseInfo: self = .courseInfo
        case .enrol: self = .enrol
        case .leaveCourse: self = .leaveCourse
        case .joinedCourses: self = .joinedCourses
        case .selectCourse: self = .selectCourse
        case .materials: self = .materials
        case .download: self = .download
        case .operations: self = .operations
        case .listConflicts: self = .listConflicts
        case .sync: self = .sync
        case .cancelSync: self = .cancelSync
        case .status: self = .status
        case .runs: self = .runs
        case .settings: self = .settings
        case .setSetting: self = .setSetting
        case .keepBoth: self = .keepBoth
        case .listRecordings: self = .listRecordings
        case .playRecording: self = .playRecording
        }
    }

    var example: (arguments: [String], document: String) {
        switch self {
        case .searchCourses:
            (["courses", "search", "course"], #"{\#(fetched),"items":[{\#(course)}],"nextOffset":null,"schemaVersion":1,"total":1}"#)
        case .courseInfo:
            (["courses", "info", "3"],
             #"{"course":{\#(course),\#(courseURL)},"enrolment":[{"available":true,"keyRequired":true,"method":"self"}],\#(fetched),"schemaVersion":1}"#)
        case .enrol:
            (["courses", "enrol", "3"],
             #"{"courseId":"3","kind":"enrolment","operationId":"ID","schemaVersion":1,"state":"awaiting_confirmation"}"#)
        case .leaveCourse:
            (["courses", "leave", "1"],
             #"{"changed":false,"courseId":"1","schemaVersion":1,"state":"page_opened","url":"https://webeep.polimi.it/enrol/self/unenrolself.php?enrolid=11"}"#)
        case .joinedCourses:
            (["courses", "joined"], #"{"items":[],"nextOffset":null,"schemaVersion":1,"total":0}"#)
        case .selectCourse:
            (["courses", "disable", "1"], #"{"changed":true,"courseId":"1","enabled":false,"schemaVersion":1}"#)
        case .materials:
            (["materials", "--course", "2"], #"{\#(fetched),"items":[],"nextOffset":null,"schemaVersion":1,"total":0}"#)
        case .download:
            (["download", fileID("a.pdf"), "--dry-run"],
             #"{"bytes":10,"confirmationRequired":false,"dryRun":true,"items":[{"id":"\#(fileID("a.pdf"))","path":"PATH","size":10,"status":"planned"}],"schemaVersion":1}"#)
        case .operations:
            (["operations"], #"{"items":[],"nextOffset":null,"schemaVersion":1,"total":0}"#)
        case .sync:
            (["sync"], #"{"outcome":"started","runId":"\#(World.runID.uuidString)","schemaVersion":1}"#)
        case .cancelSync:
            (["sync", "cancel", World.runID.uuidString],
             #"{"outcome":"cancelling","runId":"\#(World.runID.uuidString)","schemaVersion":1}"#)
        case .status:
            (["status"], #"{"lastRun":null,"pendingChoiceCount":0,"progress":null,"runId":null,"schemaVersion":1,"state":"starting"}"#)
        case .runs:
            (["runs"], #"{"items":[],"nextOffset":null,"schemaVersion":1,"total":0}"#)
        case .settings:
            (["settings"],
             #"{"items":[{"key":"auto-sync","value":"off","values":["on","off"]},{"key":"sync-interval","value":"480","values":["30","60","120","240","480"]},{"key":"data-saver","value":"off","values":["on","off"]},{"key":"notifications","value":"on","values":["on"]}],"nextOffset":null,"schemaVersion":1,"total":4}"#)
        case .setSetting:
            (["settings", "set", "auto-sync", "on"], #"{"changed":true,"key":"auto-sync","schemaVersion":1,"value":"on"}"#)
        case .listConflicts:
            (["conflicts", "list"],
             #"{"items":[{"courseId":"1","detectedAt":"1970-01-01T00:00:00Z","id":"\#(conflictID)","path":"C/a.pdf"}],"nextOffset":null,"schemaVersion":1,"total":1}"#)
        case .keepBoth:
            (["conflicts", "resolve", conflictID, "--keep-both"],
             #"{"alsoClosed":[],"changed":true,"copies":["C/a (1).pdf"],"id":"\#(conflictID)","path":"C/a.pdf","schemaVersion":1}"#)
        case .listRecordings:
            (["recordings"],
             #"{"courseListAvailable":true,"items":[{"completed":false,"courseId":"1","duration":"1h 30m","freshness":"current","id":"a","kind":"Lezione","lessonId":"2026:058167:a","progress":0.5,"recordedAt":"2026-09-22T14:13:20Z","source":"archive","title":"Lezione a","updatedAt":"2001-01-01T00:00:00Z"}],"listingCoverage":[{"courseId":"1","freshness":"current","updatedAt":"2001-01-01T00:00:00Z"}],"nextOffset":null,"schemaVersion":1,"total":1,"unavailableCourseIds":["2"]}"#)
        case .playRecording:
            (["recordings", "play", "a", "--at", "90"],
             #"{"courseId":"1","lessonId":"2026:058167:a","outcome":"opening","schemaVersion":1,"startAt":90,"title":"Lezione"}"#)
        }
    }
}

/// Each case names the next one, so the chain from the first visits all of them.
private func document(of error: AgentCLIError) -> (code: String, message: String, exitCode: Int32, next: AgentCLIError?) {
    switch error {
    case .invalidArguments: ("invalid_arguments", "Invalid command or arguments.", 2, .tooManyArguments)
    case .tooManyArguments: ("limit_exceeded", "Too many arguments.", 2, .agentAccessDisabled)
    case .agentAccessDisabled: ("agent_access_disabled", "Agent access is turned off in BeepBar's settings.", 1, .signInExpired)
    case .signInExpired: ("sign_in_expired", "Sign in again from BeepBar.", 1, .credentialUnavailable)
    case .credentialUnavailable: ("credential_unavailable", "Couldn't read the saved credential.", 1, .notFound)
    case .notFound: ("not_found", "Not found.", 1, .notEnrolled)
    case .notEnrolled: ("not_enrolled", "You aren't enrolled in this course.", 1, .notSelected)
    case .notSelected: ("not_selected", "This course isn't selected for sync.", 1, .enrolmentUnavailable)
    case .enrolmentUnavailable:
        ("enrolment_unavailable",
         "Enrolling in this course isn't possible here: BeepBar can't ask for confirmation, or self-enrolment isn't available.",
         1, .pageNotOpened)
    case .pageNotOpened: ("page_not_opened", "The site's page couldn't be opened.", 1, .rateLimited(retryAfter: 7))
    case .rateLimited:
        ("rate_limited",
         "Too many requests. Wait and run the same command without --refresh: what was already read is kept for a few minutes.",
         1, .offline)
    case .offline: ("offline", "No connection, or it failed.", 1, .serviceUnavailable)
    case .serviceUnavailable: ("service_unavailable", "The site doesn't offer or isn't serving this.", 1, .incompatibleResponse)
    case .incompatibleResponse: ("incompatible_response", "Unrecognised answer from the site.", 1, .stateChanged)
    case .stateChanged: ("state_changed", "The account changed while the command ran.", 4, .cancelled)
    case .cancelled: ("cancelled", "Command cancelled.", 4, .busy)
    case .busy:
        ("busy", "Another operation is running (download, enrolment or sync). Try again when it has finished.", 1, .limitExceeded)
    case .limitExceeded:
        ("limit_exceeded", "Too many files or too much data: at most 200 files or 1 GiB per operation and 5 GiB per day.",
         1, .destinationRefused(.insideSyncRoot))
    case .destinationRefused(.insideSyncRoot):
        ("destination_refused", "The download folder is inside the synced folder.", 1, .destinationRefused(.containsSyncRoot))
    case .destinationRefused(.containsSyncRoot):
        ("destination_refused", "The download folder contains the synced folder.", 1, .destinationRefused(.unverifiable))
    case .destinationRefused(.unverifiable):
        ("destination_refused",
         "The download folder can't be verified: check that the synced folder is reachable. Windows network paths aren't supported.",
         1, .folderUnavailable)
    case .folderUnavailable: ("folder_unavailable", "The download folder couldn't be used.", 1, .notReady)
    case .notReady:
        ("not_ready", "BeepBar hasn't confirmed the courses or the folder yet. Open BeepBar and try again.", 1, .saveFailed)
    case .saveFailed: ("save_failed", "Couldn't save the course selection.", 1, .localChanged(copies: []))
    case .localChanged:
        ("local_changed", "The file changed or is missing: the conflict was left open. Try again.", 1, .copyChanged(copies: []))
    case .copyChanged:
        ("copy_changed", "The copy changed before it was saved: the conflict was left open. Try again.", 1, .downloadUnfinished)
    case .downloadUnfinished:
        ("download_unfinished", "A download of this file is unfinished. Sync in BeepBar and try again.", 1, .conflictFailed)
    case .conflictFailed:
        ("conflict_failed", "Couldn't finish resolving this conflict. Check the file and refresh before retrying.", 1, .playerUnavailable)
    case .playerUnavailable: ("player_unavailable", "BeepBar's player can't be opened from here.", 1, .ambiguousID)
    case .ambiguousID:
        ("ambiguous_id", "The id names more than one lecture: use the full year:course:id.", 1, .recordingsOff)
    case .recordingsOff: ("recordings_off", "Recordings aren't turned on in BeepBar.", 1, .recordingsSignInRequired)
    case .recordingsSignInRequired: ("recordings_sign_in_required", "Sign in with Polimi on BeepBar's Recordings page.", 1, nil)
    }
}

private func document(of state: AgentCLIEnrolmentState) -> (fields: String, exitCode: Int32, next: AgentCLIEnrolmentState?) {
    switch state {
    case .awaitingConfirmation: (#""state":"awaiting_confirmation""#, 0, .enrolling)
    case .enrolling: (#""state":"enrolling""#, 0, .enrolled)
    case .enrolled: (#""state":"enrolled""#, 0, .pendingApproval)
    case .pendingApproval: (#""state":"pending_approval""#, 0, .denied)
    case .denied: (#""state":"denied""#, 4, .expired)
    case .expired: (#""state":"expired""#, 4, .cancelled)
    case .cancelled: (#""state":"cancelled""#, 4, .failed("wrong_key"))
    case .failed: (#""state":"failed""#, 1, nil)
    }
}

private func reason(of error: CourseDiscoveryError) -> (code: String, next: CourseDiscoveryError?) {
    switch error {
    case .unknownCourse: ("not_found", .unknownMethod)
    case .unknownMethod: ("not_found", .keyRequired)
    case .keyRequired: ("key_required", .wrongKey)
    case .wrongKey: ("wrong_key", .refused(.notYetOpen))
    case .refused(.notYetOpen): ("not_yet_open", .refused(.closed))
    case .refused(.closed): ("closed", .refused(.full))
    case .refused(.full): ("full", .refused(.notPermitted))
    case .refused(.notPermitted): ("not_permitted", .refused(.unspecified))
    case .refused(.unspecified): ("not_permitted", .outcomeUnknown)
    // `confirmEnrolment` handles this one itself and answers `outcome_unknown`.
    case .outcomeUnknown: ("incompatible_response", nil)
    }
}

private func reason(of block: EnrolmentBlock) -> (code: String, next: EnrolmentBlock?) {
    switch block {
    case .notYetOpen: ("not_yet_open", .closed)
    case .closed: ("closed", .full)
    case .full: ("full", .notPermitted)
    case .notPermitted: ("not_permitted", .unspecified)
    case .unspecified: ("unspecified", nil)
    }
}

private func code(of failure: MaterialExportFailure) -> (code: String, next: MaterialExportFailure?) {
    switch failure {
    case .invalidName: ("invalid_name", .missingURL)
    case .missingURL: ("missing_url", .invalidSize)
    case .invalidSize: ("invalid_size", .unsafeURL)
    case .unsafeURL: ("unsafe_url", .unexpectedRedirect)
    case .unexpectedRedirect: ("unexpected_redirect", .server(500))
    case .server: ("service_unavailable", .network(.offline))
    case .network: ("offline", .invalidResponse)
    case .invalidResponse: ("incompatible_response", .tooLarge)
    case .tooLarge: ("too_large", .disk)
    case .disk: ("disk", .noFreeName)
    case .noFreeName: ("no_free_name", nil)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct AgentCLIGoldenTests {
    @Test(arguments: Command.allCases)
    private func everyCommand(_ command: Command) async throws {
        let world = makeWorld()
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let example = command.example
        let parsed = try AgentCLICommand(example.arguments)
        #expect(Command(parsed) == command)
        let response = await world.makeCLI().execute(example.arguments)
        #expect(golden(response) == example.document)
        #expect(response.exitCode == 0)
    }

    @Test func courseSearchPagesAndOptionalFields() async {
        let world = makeWorld()
        world.moodle.found = [
            DiscoveredCourse(
                id: 3, shortName: "C3", displayName: "Course 3", categoryName: "Cat", teachers: ["T", "U"],
                enrolmentMethods: ["self", "manual"], startDate: Date(timeIntervalSince1970: 1_700_000_000),
                endDate: Date(timeIntervalSince1970: 1_700_003_600)),
            DiscoveredCourse(id: 4, shortName: "C4", displayName: "Course 4"),
        ]
        let full = #""category":"Cat","endDate":"2023-11-14T23:13:20Z","enrolled":false,"enrolmentMethods":["self","manual"],"id":"3","name":"Course 3","shortName":"C3","startDate":"2023-11-14T22:13:20Z","teachers":["T","U"]"#
        let cli = world.makeCLI()
        #expect(golden(await cli.execute(["courses", "search", "course", "--limit", "1"]))
            == #"{\#(fetched),"items":[{\#(full)}],"nextOffset":1,"schemaVersion":1,"total":2}"#)
        #expect(golden(await cli.execute(["courses", "info", "3"]))
            == #"{"course":{\#(full),\#(courseURL)},"enrolment":[{"available":true,"keyRequired":true,"method":"self"}],\#(fetched),"schemaVersion":1}"#)
        world.moodle.found = []
        #expect(golden(await cli.execute(["courses", "search", "nothing"]))
            == #"{\#(fetched),"items":[],"nextOffset":null,"schemaVersion":1,"total":0}"#)
    }

    @Test func unavailableEnrolmentMethods() async {
        for block in sequence(first: EnrolmentBlock.notYetOpen, next: { reason(of: $0).next }) {
            let world = makeWorld()
            world.moodle.methods = [EnrolmentMethod(id: 12, courseID: 3, type: "manual", name: "N", availability: .unavailable(block))]
            #expect(golden(await world.makeCLI().execute(["courses", "info", "3"]))
                == #"{"course":{\#(course),\#(courseURL)},"enrolment":[{"available":false,"keyRequired":null,"method":"manual","name":"N","reason":"\#(reason(of: block).code)"}],\#(fetched),"schemaVersion":1}"#)
        }
    }

    @Test func dryRunsAndAlreadyEnrolled() async {
        let cli = makeWorld().makeCLI()
        #expect(golden(await cli.execute(["courses", "enable", "1", "--dry-run"]))
            == #"{"changed":true,"confirmationRequired":false,"courseId":"1","dryRun":true,"enabled":true,"schemaVersion":1}"#)
        #expect(golden(await cli.execute(["courses", "enrol", "1"]))
            == #"{"changed":false,"courseId":"1","schemaVersion":1,"state":"enrolled"}"#)
        #expect(golden(await cli.execute(["courses", "enrol", "3", "--dry-run"]))
            == #"{"confirmationRequired":true,"courseId":"3","dryRun":true,"keyRequired":true,"method":"self","schemaVersion":1}"#)
    }

    @Test func everyRunOutcome() async {
        let summary = SyncCompletionSummary(
            progress: SyncProgress(completed: 3, total: 3, installed: 2, preservedLocal: 0, unchanged: 1, conflicts: 0, failures: 0),
            completedAt: Date(timeIntervalSince1970: 0))
        let cases: [(RunOutcome, String, String?, Int32)] = [
            (.completed(conflicts: 0, failures: 0), "completed", nil, 0),
            (.completed(conflicts: 1, failures: 0), "completed_with_issues", nil, 3),
            (.completed(conflicts: 0, failures: 1), "completed_with_issues", nil, 3),
            (.cancelled, "cancelled", nil, 4),
            (.serviceFailure(.authenticationExpired), "failed", "sign_in_expired", 1),
            (.serviceFailure(.connectivity), "failed", "offline", 1),
            (.serviceFailure(.serviceUnavailable), "failed", "service_unavailable", 1),
            (.serviceFailure(.incompatibleResponse), "failed", "incompatible_response", 1),
            (.pendingChoicesUnreadable, "failed", "pending_choices_unreadable", 1),
            (.localFailure, "failed", "local_failure", 1),
            (.pausedMidRun(.dataSaver(.hotspot)), "paused", "hotspot", 1),
            (.pausedMidRun(.dataSaver(.lowDataMode)), "paused", "low_data_mode", 1),
            (.pausedMidRun(.metered), "paused", "metered", 1),
            (.unconfigured, "blocked", "unconfigured", 1),
            (.deferredWhileBusy, "blocked", "folder_busy", 1),
            (.credentialUnavailable, "blocked", "credential_unavailable", 1),
        ]
        let world = makeWorld()
        world.context.root = AgentCLIRoot(id: UUID(), path: "/synced")
        let cli = world.makeCLI()
        for (outcome, name, reason, exit) in cases {
            world.syncEnd = RunEnd(
                operationID: World.runID, trigger: .manual, outcome: outcome, generation: 1, summary: nil, pendingChoiceCount: nil)
            let response = await cli.execute(["sync", "--wait"])
            let why = reason.map { #""reason":"\#($0)","# } ?? ""
            #expect(golden(response)
                == #"{"outcome":"\#(name)",\#(why)"runId":"\#(World.runID.uuidString)","schemaVersion":1,"trigger":"manual"}"#)
            #expect(response.exitCode == exit)
        }

        world.sync.phase = .syncing
        world.sync.activeRunID = World.runID
        world.sync.progress = SyncProgress(completed: 1, total: 3, installed: 1, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0)
        world.sync.pendingChoiceCount = 2
        world.sync.runs = [RunEnd(
            operationID: World.runID, trigger: .automatic, outcome: .completed(conflicts: 0, failures: 0), generation: 1,
            summary: summary, pendingChoiceCount: 0, finishedAt: Date(timeIntervalSince1970: 0))]
        let run = #"{"counts":{"added":\#(summary.added),"conflicts":0,"failures":0,"moved":0,"preservedLocal":0,"unchanged":1,"updated":\#(summary.updated)},"finishedAt":"1970-01-01T00:00:00Z","outcome":"completed","pendingChoiceCount":0,"runId":"\#(World.runID.uuidString)","trigger":"automatic"}"#
        #expect(golden(await cli.execute(["status"]))
            == #"{"lastRun":\#(run),"pendingChoiceCount":2,"progress":{"completed":1,"total":3},"runId":"\#(World.runID.uuidString)","schemaVersion":1,"state":"syncing"}"#)
        #expect(golden(await cli.execute(["runs", World.runID.uuidString]))
            == #"{"items":[\#(run)],"nextOffset":null,"schemaVersion":1,"total":1}"#)

        world.syncStart = .alreadyRunning(World.runID)
        #expect(golden(await cli.execute(["sync"]))
            == #"{"outcome":"already_running","runId":"\#(World.runID.uuidString)","schemaVersion":1}"#)
        world.syncStart = .started(World.runID)
        world.syncEnd = nil
        #expect(golden(await cli.execute(["sync", "--wait"]))
            == #"{"outcome":"superseded","reason":"identity_changed","runId":"\#(World.runID.uuidString)","schemaVersion":1}"#)
    }

    @Test func settingDryRunAndAValueAlreadySet() async {
        let world = makeWorld()
        world.context.root = AgentCLIRoot(id: UUID(), path: "/synced")
        let cli = world.makeCLI()
        #expect(golden(await cli.execute(["settings", "set", "sync-interval", "30", "--dry-run"]))
            == #"{"changed":true,"confirmationRequired":false,"dryRun":true,"key":"sync-interval","schemaVersion":1,"value":"30"}"#)
        world.settingAnswer = (.ok, false)
        #expect(golden(await cli.execute(["settings", "set", "notifications", "on"]))
            == #"{"changed":false,"key":"notifications","schemaVersion":1,"value":"on"}"#)
        world.settings.apply(.notificationsEnabled(false))
        let off = golden(await cli.execute(["settings"]))
        #expect(off.contains(#"{"key":"notifications","value":"off","values":["on"]}"#))
        #expect(golden(await cli.execute(["settings", "set", "notifications", "off"]))
            == #"{"error":{"allowed":["on"],"argument":"off","code":"invalid_arguments","message":"Invalid value ‘off’. Allowed values: on. Usage: settings set KEY VALUE [--dry-run].","reason":"invalid_value","usage":"settings set KEY VALUE [--dry-run]"},"schemaVersion":1}"#)
    }

    @Test func keepBothDryRunAndAConflictWithoutACourse() async {
        let world = makeWorld()
        world.openConflicts[0].courseID = nil
        let cli = world.makeCLI()
        #expect(golden(await cli.execute(["conflicts", "list"]))
            == #"{"items":[{"courseId":null,"detectedAt":"1970-01-01T00:00:00Z","id":"\#(conflictID)","path":"C/a.pdf"}],"nextOffset":null,"schemaVersion":1,"total":1}"#)
        #expect(golden(await cli.execute(["conflicts", "resolve", conflictID, "--keep-both", "--dry-run"]))
            == #"{"alsoClosed":[],"changed":true,"confirmationRequired":false,"copies":["C/a (1).pdf"],"dryRun":true,"id":"\#(conflictID)","path":"C/a.pdf","schemaVersion":1}"#)
    }

    @Test func materialPagesLinksAndAmbiguousRows() async {
        let world = makeWorld()
        world.moodle.contents[1] = RemoteCourseContents(
            sections: [], issueCount: 0,
            links: [RemoteContentLink(moduleID: 6, moduleName: "Archivio", sectionName: "Esami", url: URL(string: "https://example.com/slides.PDF")!)],
            pageFiles: [pageFile("a.pdf"), pageFile("b.pdf"), pageFile("b.pdf")])
        let cli = world.makeCLI()
        #expect(golden(await cli.execute(["materials", "--course", "1", "--limit", "1"]))
            == #"{\#(fetched),"items":[\#(fileRow("a.pdf", id: fileID("a.pdf")))],"nextOffset":1,"schemaVersion":1,"total":4}"#)
        let twins = [1, 2].map { fileRow("b.pdf", id: "\(fileID("b.pdf"))~\($0)", ambiguous: true) }.joined(separator: ",")
        let link = MaterialCatalog.shortID(courseID: 1, moduleID: 6, identity: "1:6:https://example.com/slides.PDF")
        #expect(golden(await cli.execute(["materials", "--course", "1", "--offset", "1"]))
            == #"{\#(fetched),"items":[\#(twins),{"courseId":"1","downloadable":false,"fileName":null,"folderPath":"/","id":"\#(link)","kind":"link","localPath":null,"matchedIn":[],"modifiedAt":null,"module":"Archivio","section":"Esami","size":null,"type":"pdf","url":"https://example.com/slides.PDF"}],"nextOffset":null,"schemaVersion":1,"total":4}"#)
    }

    @Test func downloadFromStartToListing() async throws {
        let world = makeWorld()
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let cli = world.makeCLI()
        let id = fileID("a.pdf")
        func report(_ status: String, bytes: Int, state: String) -> String {
            #"{"bytes":\#(bytes),"items":[{"id":"\#(id)","path":"PATH","size":10,"status":"\#(status)"}],"kind":"download","operationId":"ID","schemaVersion":1,"state":"\#(state)"}"#
        }
        let started = await cli.execute(["download", id])
        #expect(golden(started) == report("pending", bytes: 10, state: "running"))
        let operation = try #require(try cliObject(started)["operationId"] as? String)
        #expect(golden(await cli.execute(["operations", operation, "--wait"])) == report("downloaded", bytes: 10, state: "done"))
        #expect(golden(await cli.execute(["download", id, "--wait"])) == report("already_present", bytes: 0, state: "done"))
        _ = await cli.execute(["courses", "enrol", "3"])
        let listed = #"{"bytes":0,"files":1,"kind":"download","operationId":"ID","state":"done"},{"bytes":10,"files":1,"kind":"download","operationId":"ID","state":"done"}"#
        #expect(golden(await cli.execute(["operations"]))
            == #"{"items":[{"courseId":"3","kind":"enrolment","operationId":"ID","state":"awaiting_confirmation"},\#(listed)],"nextOffset":null,"schemaVersion":1,"total":3}"#)
    }

    @Test func everyDownloadState() {
        // `status` of an item and `state` of its operation are strings in the code, not an enum.
        for (state, exitCode) in [("running", Int32(0)), ("done", 0), ("partial", 3), ("failed", 1), ("cancelled", 4)] {
            let operation = AgentCLI.DownloadOperation(
                id: UUID(), items: [AgentCLI.Item(id: "m", status: state, path: nil, size: 10)], bytes: 10, state: state)
            let response = AgentCLIResponse.success(operation.fields, exitCode: operation.exitCode)
            #expect(golden(response)
                == #"{"bytes":10,"items":[{"id":"m","path":null,"size":10,"status":"\#(state)"}],"kind":"download","operationId":"ID","schemaVersion":1,"state":"\#(state)"}"#)
            #expect(response.exitCode == exitCode)
        }
    }

    @Test func everyFailedFileCode() {
        var codes = ["not_downloadable"]
        for failure in sequence(first: MaterialExportFailure.invalidName, next: { code(of: $0).next }) {
            #expect(AgentCLI.code(failure) == code(of: failure).code)
            codes.append(code(of: failure).code)
        }
        for value in codes {
            let item = AgentCLI.Item(id: "m", status: "failed", path: nil, size: 10, error: value)
            #expect(golden(.success(AgentCLI.fields(item)))
                == #"{"error":"\#(value)","id":"m","path":null,"schemaVersion":1,"size":10,"status":"failed"}"#)
        }
    }

    @Test func everyEnrolmentState() {
        let request = AgentCLIPendingEnrolment(
            id: UUID(), siteID: "polimi", courseID: 3, courseName: "Course 3", teachers: [], keyRequired: false, onSite: false,
            expiresAt: Date(timeIntervalSinceReferenceDate: 600))
        for state in sequence(first: AgentCLIEnrolmentState.awaitingConfirmation, next: { document(of: $0).next }) {
            let enrolment = AgentCLI.Enrolment(request: request, instanceID: 11, userID: 7, accountEpoch: 1, state: state)
            let error: String? = switch state {
            case .denied: "confirmation_denied"
            case .expired: "confirmation_expired"
            case .failed: "wrong_key"
            default: nil
            }
            let expected = #"{"courseId":"3",\#(error.map { #""error":"\#($0)","# } ?? "")"kind":"enrolment","operationId":"ID","schemaVersion":1,\#(document(of: state).fields)}"#
            let response = AgentCLIResponse.success(enrolment.fields, exitCode: state.exitCode)
            #expect(golden(response) == expected)
            #expect(response.exitCode == document(of: state).exitCode)
        }
    }

    @Test func everyEnrolmentRefusal() {
        for error in sequence(first: CourseDiscoveryError.unknownCourse, next: { reason(of: $0).next }) {
            #expect(AgentCLI.reason(error) == reason(of: error).code)
        }
    }

    @Test func everyError() {
        for error in sequence(first: AgentCLIError.invalidArguments, next: { document(of: $0).next }) {
            let expected = document(of: error)
            let retry = expected.code == "rate_limited" ? #","retryAfter":7"# : ""
            let response = AgentCLIResponse.failure(error, language: .english)
            let copies = ["local_changed", "copy_changed"].contains(expected.code) ? #""copies":[],"# : ""
            #expect(golden(response)
                == #"{"error":{"code":"\#(expected.code)",\#(copies)"message":"\#(expected.message)"\#(retry)},"schemaVersion":1}"#)
            #expect(response.exitCode == expected.exitCode)
        }
    }
}

/// `help` (#985).
extension AgentCLIGoldenTests {
    @Test func helpDocuments() throws {
        let topic = try #require(CLIHelp.response(to: ["sync", "cancel", "--help"], host: .windows, language: .english))
        #expect(topic.exitCode == 0)
        #expect(golden(topic)
            == #"{"commands":[{"changes":true,"examples":["sync cancel 00000000-0000-0000-0000-000000000001"],"needsAgentAccess":true,"options":[{"meaning":"the runId sync answered","name":"RUN_ID"}],"summary":"Stops the sync under way.","usage":"sync cancel RUN_ID"}],"schemaVersion":1}"#)

        // On the Mac a shared name shows both commands, and which one needs agents.
        let shared = try cliObject(try #require(CLIHelp.response(to: ["sync", "--help"], host: .mac, language: .italian)))
        let commands = try #require(shared["commands"] as? [[String: Any]])
        #expect(commands.map { $0["usage"] as? String } == ["sync [--wait]", "sync --course COURSE_ID [--wait]"])
        #expect(commands.map { $0["needsAgentAccess"] as? Bool } == [false, true])
        #expect((shared["subcommands"] as? [[String: Any]])?.map { $0["usage"] as? String } == ["sync cancel RUN_ID"])

        for host in [CLIHelp.Host.mac, .windows] {
            let answer = try #require(CLIHelp.response(to: ["help"], host: host, language: .english))
            let overview = try cliObject(answer)
            #expect(Set(overview.keys) == ["schemaVersion", "summary", "start", "safety", "exitCodes", "commands"])
            #expect((overview["exitCodes"] as? [String: String])?.keys.sorted() == ["0", "1", "2", "3", "4"])
            // An agent pays for every byte: about 1,800 tokens at most.
            #expect(answer.json.count < 7_000, "\(answer.json.count)")
        }
    }

    /// `beepbar-cli.exe` embeds this file and has no text of its own. `BEEPBAR_CONTRACT_RECORD=1`
    /// rewrites it. Compared as JSON: line ends and spacing depend on the platform.
    @Test func theWindowsProgramEmbedsTheseTexts() throws {
        let file = repositoryRoot.appendingPathComponent("windows/app/BeepBar.Cli/cli-help.json")
        let resource = try CLIHelp.windowsResource()
        if ReadModelContractTests.recording {
            let data = try JSONSerialization.data(withJSONObject: resource, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try (data + Data("\n".utf8)).write(to: file)
        }
        let recorded = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary
        #expect(recorded == resource as NSDictionary, "cli-help.json is out of date: run this test with BEEPBAR_CONTRACT_RECORD=1")
    }
}
