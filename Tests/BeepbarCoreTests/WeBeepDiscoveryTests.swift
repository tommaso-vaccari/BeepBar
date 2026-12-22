import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import BeepbarCore

@Suite struct WeBeepDiscoveryTests {
    private let key = "Zq-secret key&1"
    private let token = "tok+secret"

    // MARK: Search and courses

    @Test func searchSendsTheQueryAndDecodesCourses() async throws {
        let sent = Requests()
        let client = makeClient(sent, body: #"{"total":12,"courses":[{"id":5,"shortname":"AM2","fullname":"Analisi &amp; Geometria","displayname":"Analisi &amp; Geometria","categoryname":"2025-26","contacts":[{"id":3,"fullname":"Ada Lovelace"}],"enrollmentmethods":["manual","self"],"startdate":1700000000,"enddate":0},{"id":"bad"},{"id":0,"shortname":"x"},{"id":6,"shortname":"Bare"}],"warnings":[]}"#)
        let page = try await client.searchCourses("  analisi 2 ", page: 1, pageSize: 10, token: token)
        #expect(page == CourseSearchPage(total: 12, courses: [
            DiscoveredCourse(id: 5, shortName: "AM2", displayName: "Analisi & Geometria", categoryName: "2025-26", teachers: ["Ada Lovelace"], enrolmentMethods: ["manual", "self"], startDate: Date(timeIntervalSince1970: 1_700_000_000)),
            DiscoveredCourse(id: 6, shortName: "Bare", displayName: "Bare")
        ]))
        let body = try #require(sent.bodies.first)
        #expect(body.contains("wsfunction=core_course_search_courses"))
        #expect(body.contains("criterianame=search"))
        #expect(body.contains("criteriavalue=analisi%202&"))
        #expect(body.contains("page=1&"))
        #expect(body.contains("perpage=10"))
    }

    @Test func coursesByIDNamesTheFieldAndNeverListsTheWholeSite() async throws {
        let sent = Requests()
        let client = makeClient(sent, body: #"{"courses":[{"id":5,"shortname":"AM2"}]}"#)
        let one = try await client.fetchCourses(ids: [5], token: token)
        #expect(one.map(\.id) == [5])
        _ = try await client.fetchCourses(ids: [5, 6], token: token)
        #expect(sent.bodies[0].contains("field=id&"))
        #expect(sent.bodies[1].contains("field=ids&"))
        #expect(sent.bodies[1].contains("value=5%2C6&"))
        await #expect(throws: WeBeepAPIError.malformedPayload) { try await client.fetchCourses(ids: [], token: token) }
        await #expect(throws: WeBeepAPIError.malformedPayload) { try await client.searchCourses("  ", token: token) }
        #expect(sent.bodies.count == 2)
    }

    // MARK: Enrolment information

    @Test func decodesMethodsWithTheReasonForARefusal() async throws {
        let sent = Requests()
        let statuses = [
            "true", #""1""#,
            #""You cannot enrol yet; enrolment starts on Monday.""#,
            #""You cannot enrol any more, since enrolment ended on Monday.""#,
            #""Maximum number of users allowed to self-enrol was already reached.""#,
            #""Enrolment is disabled or inactive""#,
            #""<p>Only members of cohort 'x' can self-enrol.</p>""#,
            "false", "null", #""Testo riscritto dal sito""#
        ]
        let elements = statuses.enumerated().map { #"{"id":\#($0.offset + 1),"courseid":9,"type":"self","name":"Self","status":\#($0.element)}"# }
        let client = makeClient(sent, body: "[" + elements.joined(separator: ",") + #",{"id":99},{"type":"self"}]"#)
        let methods = try await client.fetchEnrolmentMethods(courseID: 9, token: token)
        #expect(methods.map(\.availability) == [
            .available, .available,
            .unavailable(.notYetOpen), .unavailable(.closed), .unavailable(.full),
            .unavailable(.notPermitted), .unavailable(.notPermitted),
            .unavailable(.unspecified), .unavailable(.unspecified), .unavailable(.unspecified)
        ])
        #expect(sent.bodies[0].contains("wsfunction=core_enrol_get_course_enrolment_methods"))
        #expect(sent.bodies[0].contains("moodlewssettinglang=en"))
    }

    @Test(arguments: [(#","enrolpassword":"Enrolment key""#, true), ("", false)])
    func selfInfoSaysWhetherAKeyIsNeeded(_ field: String, _ required: Bool) async throws {
        let client = makeClient(Requests(), body: #"{"id":4,"courseid":9,"type":"self","name":"Self","status":true\#(field)}"#)
        let info = try await client.fetchSelfEnrolmentInfo(instanceID: 4, token: token)
        #expect(info.keyRequired == required)
        #expect(info.method == EnrolmentMethod(id: 4, courseID: 9, type: "self", name: "Self", availability: .available))
    }

    @Test func guestInfoSaysWhetherAPasswordIsNeeded() async throws {
        let sent = Requests()
        let client = makeClient(sent, body: #"{"instanceinfo":{"id":4,"courseid":9,"type":"guest","name":"Guest","status":true,"passwordrequired":false},"warnings":[]}"#)
        let info = try await client.fetchGuestAccessInfo(instanceID: 4, token: token)
        #expect(info == GuestAccessInfo(instanceID: 4, courseID: 9, isEnabled: true, passwordRequired: false))
        #expect(sent.bodies[0].contains("wsfunction=enrol_guest_get_instance_info"))
        let incomplete = makeClient(Requests(), body: #"{"instanceinfo":{"id":4,"courseid":9}}"#)
        await #expect(throws: WeBeepAPIError.malformedPayload) { try await incomplete.fetchGuestAccessInfo(instanceID: 4, token: token) }
    }

    // MARK: Enrolment

    @Test func enrolsOnceWithTheKeyOnlyInTheBody() async throws {
        let sent = Requests()
        let client = makeClient(sent, body: #"{"status":true,"warnings":[{"warningcode":"4","message":"other instance"}]}"#)
        try await client.enrolSelf(courseID: 9, instanceID: 4, key: key, token: token)
        #expect(sent.bodies.count == 1)
        #expect(sent.urls == [WeBeepAPIClient.endpoint])
        let body = sent.bodies[0]
        #expect(body.contains("wsfunction=enrol_self_enrol_user"))
        #expect(body.contains("courseid=9"))
        #expect(body.contains("instanceid=4"))
        #expect(body.contains("password=Zq-secret%20key%261"))
    }

    @Test(arguments: [
        ("1", "You cannot enrol any more, since enrolment ended on Monday.", CourseDiscoveryError.refused(.closed)),
        ("1", "Maximum number of users allowed to self-enrol was already reached.", .refused(.full)),
        ("1", "Enrolment is disabled or inactive", .refused(.notPermitted)),
        ("2", "Incorrect enrolment key, please try again", .wrongKey),
        ("3", "That enrolment key was incorrect, please try again (Here's a hint - it starts with 'Z')", .wrongKey),
        ("4", "Incorrect enrolment key, please try again", .wrongKey),
        ("77", "Something new", .refused(.unspecified))
    ])
    func mapsEachWarningWithoutItsText(_ code: String, _ message: String, _ expected: CourseDiscoveryError) async throws {
        let body = #"{"status":false,"warnings":[{"item":"instance","itemid":4,"warningcode":"\#(code)","message":"\#(message)"}]}"#
        let client = makeClient(Requests(), body: body)
        do {
            try await client.enrolSelf(courseID: 9, instanceID: 4, key: key, token: token)
            Issue.record("enrolment should have been refused")
        } catch {
            #expect(error as? CourseDiscoveryError == expected)
            let described = String(reflecting: error)
            #expect(!described.contains(key) && !described.contains(token) && !described.contains("hint"))
        }
    }

    @Test func aMissingKeyIsReportedAsRequired() async {
        let client = makeClient(Requests(), body: #"{"status":false,"warnings":[{"warningcode":4,"message":"Incorrect enrolment key"}]}"#)
        await #expect(throws: CourseDiscoveryError.keyRequired) {
            try await client.enrolSelf(courseID: 9, instanceID: 4, token: token)
        }
    }

    @Test(arguments: [
        ("canntenrol", CourseDiscoveryError.unknownMethod),
        ("invalidrecord", .unknownCourse),
        ("coursehidden", .refused(.notPermitted))
    ])
    func mapsMoodleExceptions(_ code: String, _ expected: CourseDiscoveryError) async {
        let client = makeClient(Requests(), body: #"{"exception":"moodle_exception","errorcode":"\#(code)","message":"x"}"#)
        await #expect(throws: expected) { try await client.enrolSelf(courseID: 9, instanceID: 4, token: token) }
    }

    @Test func anUnknownInstanceIsAnUnknownMethod() async {
        let client = makeClient(Requests(), body: #"{"exception":"dml_missing_record_exception","errorcode":"invalidrecord"}"#)
        await #expect(throws: CourseDiscoveryError.unknownMethod) { try await client.fetchSelfEnrolmentInfo(instanceID: 4, token: token) }
    }

    @Test(arguments: [
        "not json", "{}", "[]", #"{"status":"maybe"}"#,
        #"{"exception":"moodle_exception","errorcode":"somethingelse"}"#
    ])
    func anUnreadableAnswerToAnEnrolmentLeavesTheOutcomeUnknown(_ body: String) async {
        let sent = Requests()
        let client = makeClient(sent, body: body)
        await #expect(throws: CourseDiscoveryError.outcomeUnknown) {
            try await client.enrolSelf(courseID: 9, instanceID: 4, key: key, token: token)
        }
        #expect(sent.bodies.count == 1)
    }

    @Test func aTimeoutIsNeverRetried() async {
        let transport = TimingOutTransport()
        let client = WeBeepAPIClient(transport: transport)
        await #expect(throws: CourseDiscoveryError.outcomeUnknown) {
            try await client.enrolSelf(courseID: 9, instanceID: 4, key: key, token: token)
        }
        #expect(transport.requests.bodies.count == 1)
    }

    @Test func httpAndSessionFailuresKeepTheirType() async {
        let forbidden = makeClient(Requests(), body: "{}", status: 403)
        await #expect(throws: WeBeepAPIError.transport(403)) { try await forbidden.enrolSelf(courseID: 9, instanceID: 4, token: token) }
        let unavailable = makeClient(Requests(), body: "{}", status: 503)
        await #expect(throws: CourseDiscoveryError.outcomeUnknown) { try await unavailable.enrolSelf(courseID: 9, instanceID: 4, token: token) }
        await #expect(throws: WeBeepAPIError.transport(503)) { try await unavailable.searchCourses("a", token: token) }
        let expired = makeClient(Requests(), body: #"{"exception":"moodle_exception","errorcode":"invalidtoken"}"#)
        await #expect(throws: WeBeepAPIError.invalidToken) { try await expired.enrolSelf(courseID: 9, instanceID: 4, token: token) }
        await #expect(throws: WeBeepAPIError.invalidToken) { try await expired.searchCourses("a", token: token) }
        await #expect(throws: WeBeepAPIError.invalidToken) { try await expired.fetchEnrolmentMethods(courseID: 9, token: token) }
    }

    @Test(arguments: ["not json", "{}", #"{"courses":7}"#])
    func rejectsMalformedReads(_ body: String) async {
        let client = makeClient(Requests(), body: body)
        await #expect(throws: WeBeepAPIError.malformedPayload) { try await client.searchCourses("a", token: token) }
        await #expect(throws: WeBeepAPIError.malformedPayload) { try await client.fetchSelfEnrolmentInfo(instanceID: 4, token: token) }
    }

    // MARK: Page files

    /// Page files are listed apart; everything sync reads is what it was without them.
    @Test func pageFilesAreKeptWithoutChangingWhatSyncSees() async throws {
        func contents(_ pageContents: String) async throws -> RemoteCourseContents {
            let body = #"[{"id":1,"name":"Esami","modules":[{"id":7,"name":"Temi","modname":"page","contents":[\#(pageContents)]},{"id":8,"name":"Slides","modname":"resource","contents":[{"type":"file","filename":"a.pdf","filepath":"/","filesize":1,"timemodified":1,"fileurl":"https://webeep.polimi.it/webservice/pluginfile.php/1/a.pdf"}]}]}]"#
            return try await makeClient(Requests(), body: body).fetchContents(courseID: 9, token: token)
        }
        let url = "https://webeep.polimi.it/webservice/pluginfile.php/7/mod_page/content/2"
        let html = #"{"type":"file","filename":"index.html","filepath":"/","filesize":0,"timemodified":1,"fileurl":"\#(url)/index.html"}"#
        let exam = #"{"type":"file","filename":"tde.pdf","filepath":"/","filesize":5,"timemodified":1,"fileurl":"\#(url)/tde.pdf"}"#
        let broken = #"{"type":"file","filename":"broken.pdf"}"#
        let with = try await contents([exam, html, broken].joined(separator: ","))
        let without = try await contents([html, html, html].joined(separator: ","))

        #expect(with.pageFiles.map(\.id) == ["9:7:/:tde.pdf"])
        #expect(with.pageFiles.first?.moduleType == "page")
        #expect(with.pageFiles.first?.isSupported == true)
        #expect(without.pageFiles.isEmpty)
        #expect(with.sections == without.sections)
        #expect(with.sections[0].modules.flatMap(\.files).map(\.filename) == ["a.pdf"])
        #expect(with.issueCount == without.issueCount)
        #expect(with.modulesWithDroppedEntries == [7])
        #expect(with.isComplete)
    }

    // MARK: Support

    private func makeClient(_ sent: Requests, body: String, status: Int = 200) -> WeBeepAPIClient {
        WeBeepAPIClient(transport: FixtureHTTPTransport(response: { request in
            sent.record(request)
            let headers = HTTPURLResponse(url: WeBeepAPIClient.endpoint, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (headers, Data(body.utf8))
        }))
    }
}

private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []

    func record(_ request: URLRequest) { lock.withLock { recorded.append(request) } }
    var bodies: [String] { lock.withLock { recorded.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) } } }
    var urls: [URL] { lock.withLock { recorded.compactMap(\.url) } }
}

/// Fails every request with a timeout, without any clock.
private struct TimingOutTransport: HTTPTransport {
    let requests = Requests()

    private struct Attempt: HTTPTransportTask, @unchecked Sendable {
        let receiver: any HTTPReceiver
        func resume() { receiver.complete(with: URLError(.timedOut)) }
        func cancel() {}
    }

    func makeTask(request: URLRequest, delegate: any HTTPReceiver) -> any HTTPTransportTask {
        requests.record(request)
        return Attempt(receiver: delegate)
    }
}
