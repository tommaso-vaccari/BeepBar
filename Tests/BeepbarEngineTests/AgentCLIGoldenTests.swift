@testable import BeepbarCore  // `MaterialCatalog.shortID`
@testable import BeepbarEngine
import Foundation
import Testing

// One document per command and per error code (#600). The schema is version 1 and only grows: a
// change here is a change agents see. `materials` has its own in `AgentCLITests.materialsDocument`.

/// The document as text, with what differs from run to run replaced.
private func golden(_ response: AgentCLIResponse) throws -> String {
    func redacted(_ value: Any) -> Any {
        if let array = value as? [Any] { return array.map(redacted) }
        guard var object = value as? [String: Any] else { return value }
        for (key, entry) in object { object[key] = redacted(entry) }
        if object["operationId"] is String { object["operationId"] = "ID" }
        if object["path"] is String { object["path"] = "PATH" }
        return object
    }
    let object = redacted(try JSONSerialization.jsonObject(with: response.json))
    return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
}

private struct NeverSent: AgentCLIEnrolment {
    func enrolSelf(courseID: Int64, instanceID: Int64, key: String?, token: String) async throws {
        Issue.record("nothing was confirmed")
    }
}

private func makeWorld() -> World {
    let world = World()
    world.moodle.found = [DiscoveredCourse(id: 3, shortName: "C3", displayName: "Course 3", teachers: ["T"])]
    world.moodle.methods = [EnrolmentMethod(id: 11, courseID: 3, type: "self", availability: .available)]
    world.moodle.contents[1] = RemoteCourseContents(sections: [], issueCount: 0, pageFiles: [pageFile("a.pdf")])
    let clock = world.clock
    world.enrolmentHost = AgentCLIEnrolmentHost(
        api: { _ in NeverSent() }, sleep: { try await clock.sleep(until: $0) }, confirmationsChanged: {}, enrolled: {})
    return world
}

@Suite(.timeLimit(.minutes(1)))
struct AgentCLIGoldenTests {
    private let course = #""enrolled":false,"enrolmentMethods":[],"id":"3","name":"Course 3","shortName":"C3","teachers":["T"]"#

    @Test func courses() async throws {
        let cli = makeWorld().makeCLI()
        #expect(try golden(await cli.execute(["courses", "search", "course"]))
            == #"{"fetchedAt":"2001-01-01T00:00:00Z","items":[{\#(course)}],"nextOffset":null,"schemaVersion":1,"total":1}"#)
        #expect(try golden(await cli.execute(["courses", "info", "3"]))
            == #"{"course":{\#(course),"url":"https://webeep.polimi.it/course/view.php?id=3"},"enrolment":[{"available":true,"keyRequired":true,"method":"self"}],"fetchedAt":"2001-01-01T00:00:00Z","schemaVersion":1}"#)
        #expect(try golden(await cli.execute(["courses", "disable", "1"]))
            == #"{"changed":true,"courseId":"1","enabled":false,"schemaVersion":1}"#)
        #expect(try golden(await cli.execute(["courses", "enable", "1", "--dry-run"]))
            == #"{"changed":true,"confirmationRequired":false,"courseId":"1","dryRun":true,"enabled":true,"schemaVersion":1}"#)
    }

    @Test func enrolment() async throws {
        let cli = makeWorld().makeCLI()
        #expect(try golden(await cli.execute(["courses", "enrol", "1"]))
            == #"{"changed":false,"courseId":"1","schemaVersion":1,"state":"enrolled"}"#)
        #expect(try golden(await cli.execute(["courses", "enrol", "3", "--dry-run"]))
            == #"{"confirmationRequired":true,"courseId":"3","dryRun":true,"keyRequired":true,"method":"self","schemaVersion":1}"#)
        #expect(try golden(await cli.execute(["courses", "enrol", "3"]))
            == #"{"courseId":"3","kind":"enrolment","operationId":"ID","schemaVersion":1,"state":"awaiting_confirmation"}"#)
    }

    @Test func downloadAndOperations() async throws {
        let world = makeWorld()
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let cli = world.makeCLI()
        let id = MaterialCatalog.shortID(courseID: 1, moduleID: 5, identity: "1:5:/:a.pdf")
        #expect(try golden(await cli.execute(["download", id, "--dry-run"]))
            == #"{"bytes":10,"confirmationRequired":false,"dryRun":true,"items":[{"id":"\#(id)","path":"PATH","size":10,"status":"planned"}],"schemaVersion":1}"#)
        #expect(try golden(await cli.execute(["download", id, "--wait"]))
            == #"{"bytes":10,"items":[{"id":"\#(id)","path":"PATH","size":10,"status":"downloaded"}],"kind":"download","operationId":"ID","schemaVersion":1,"state":"done"}"#)
        #expect(try golden(await cli.execute(["operations"]))
            == #"{"items":[{"bytes":10,"files":1,"kind":"download","operationId":"ID","state":"done"}],"nextOffset":null,"schemaVersion":1,"total":1}"#)
    }

    @Test func everyError() {
        let documents: [(AgentCLIError, String)] = [
            (.invalidArguments, #"{"error":{"code":"invalid_arguments","message":"Invalid command or arguments."},"schemaVersion":1}"#),
            (.tooManyArguments, #"{"error":{"code":"limit_exceeded","message":"Too many arguments."},"schemaVersion":1}"#),
            (.agentAccessDisabled, #"{"error":{"code":"agent_access_disabled","message":"Agent access is turned off in BeepBar's settings."},"schemaVersion":1}"#),
            (.signInExpired, #"{"error":{"code":"sign_in_expired","message":"Sign in again from BeepBar."},"schemaVersion":1}"#),
            (.credentialUnavailable, #"{"error":{"code":"credential_unavailable","message":"Couldn't read the saved credential."},"schemaVersion":1}"#),
            (.notFound, #"{"error":{"code":"not_found","message":"Not found."},"schemaVersion":1}"#),
            (.notEnrolled, #"{"error":{"code":"not_enrolled","message":"You aren't enrolled in this course."},"schemaVersion":1}"#),
            (.enrolmentUnavailable, #"{"error":{"code":"enrolment_unavailable","message":"Enrolling in this course isn't possible here: BeepBar can't ask for confirmation, or self-enrolment isn't available."},"schemaVersion":1}"#),
            (.rateLimited(retryAfter: 7), #"{"error":{"code":"rate_limited","message":"Too many requests. Wait and run the same command without --refresh: what was already read is kept for a few minutes.","retryAfter":7},"schemaVersion":1}"#),
            (.offline, #"{"error":{"code":"offline","message":"No connection, or it failed."},"schemaVersion":1}"#),
            (.serviceUnavailable, #"{"error":{"code":"service_unavailable","message":"The site doesn't offer or isn't serving this."},"schemaVersion":1}"#),
            (.incompatibleResponse, #"{"error":{"code":"incompatible_response","message":"Unrecognised answer from the site."},"schemaVersion":1}"#),
            (.stateChanged, #"{"error":{"code":"state_changed","message":"The account changed while the command ran."},"schemaVersion":1}"#),
            (.cancelled, #"{"error":{"code":"cancelled","message":"Command cancelled."},"schemaVersion":1}"#),
            (.busy, #"{"error":{"code":"busy","message":"Another operation is running (download, enrolment or sync). Try again when it has finished."},"schemaVersion":1}"#),
            (.notReady, #"{"error":{"code":"not_ready","message":"BeepBar hasn't confirmed the courses or the folder yet. Open BeepBar and try again."},"schemaVersion":1}"#),
            (.saveFailed, #"{"error":{"code":"save_failed","message":"Couldn't save the course selection."},"schemaVersion":1}"#),
            (.limitExceeded, #"{"error":{"code":"limit_exceeded","message":"Too many files or too much data: at most 200 files or 1 GiB per operation and 5 GiB per day."},"schemaVersion":1}"#),
            (.destinationRefused(.insideSyncRoot), #"{"error":{"code":"destination_refused","message":"The download folder is inside the synced folder."},"schemaVersion":1}"#),
            (.destinationRefused(.containsSyncRoot), #"{"error":{"code":"destination_refused","message":"The download folder contains the synced folder."},"schemaVersion":1}"#),
            (.destinationRefused(.unverifiable), #"{"error":{"code":"destination_refused","message":"The download folder can't be verified: check that the synced folder is reachable. Windows network paths aren't supported."},"schemaVersion":1}"#),
            (.folderUnavailable, #"{"error":{"code":"folder_unavailable","message":"The download folder couldn't be used."},"schemaVersion":1}"#),
        ]
        for (error, document) in documents {
            let response = AgentCLIResponse.failure(error, language: .english)
            #expect(String(decoding: response.json, as: UTF8.self) == document)
        }
    }
}
