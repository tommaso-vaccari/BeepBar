import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

private final class FakeEnrolment: AgentCLIEnrolment, @unchecked Sendable {
    private let lock = NSLock()
    private var sentKeys: [String?] = []
    var failure: (any Error)?
    /// Runs while the request is on its way.
    var during: (@Sendable () async -> Void)?
    private var refreshCount = 0
    var keys: [String?] { lock.withLock { sentKeys } }
    var refreshes: Int { lock.withLock { refreshCount } }
    func refreshed() { lock.withLock { refreshCount += 1 } }
    private var openedPages: [String] = []
    var opens = true
    var isAttached = true
    var pages: [String] { lock.withLock { openedPages } }
    func open(_ url: URL) -> Bool {
        lock.withLock { openedPages.append(url.absoluteString) }
        return opens
    }

    func enrolSelf(courseID: Int64, instanceID: Int64, key: String?, token: String) async throws {
        lock.withLock { sentKeys.append(key) }
        await during?()
        if let failure { throw failure }
    }
}

/// A world with a host that can confirm, and course 3 open to self enrolment with a key.
private func makeWorld(_ api: FakeEnrolment) -> World {
    let world = World()
    world.moodle.found = [3, 4].map { DiscoveredCourse(id: $0, shortName: "C\($0)", displayName: "Course \($0)", teachers: ["T"]) }
    world.moodle.methods = [EnrolmentMethod(id: 11, courseID: 3, type: "self", availability: .available)]
    let clock = world.clock
    world.enrolmentHost = AgentCLIEnrolmentHost(
        api: { _ in api }, sleep: { try await clock.sleep(until: $0) }, confirmationsChanged: {}, enrolled: { api.refreshed() },
        openPage: { api.open($0) }, isAvailable: { api.isAttached })
    return world
}

private func operationID(_ response: AgentCLIResponse) throws -> UUID {
    try #require((try cliObject(response)["operationId"] as? String).flatMap(UUID.init(uuidString:)))
}

@Suite(.timeLimit(.minutes(1)))
struct AgentCLIEnrolmentTests {
    private let enrol = ["courses", "enrol", "3"]

    @Test func asksAndSendsNothingUntilTheUserConfirms() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let cli = world.makeCLI()
        let asked = await cli.execute(enrol)
        #expect(asked.exitCode == 0)
        #expect(try cliObject(asked)["state"] as? String == "awaiting_confirmation")
        let id = try operationID(asked)
        let pending = try #require(await cli.pendingEnrolment())
        #expect(pending.id == id && pending.courseName == "Course 3" && pending.keyRequired)
        // Asking again is the same dialog; another course has to wait.
        #expect(try operationID(await cli.execute(enrol)) == id)
        #expect(try cliCode(await cli.execute(["courses", "enrol", "4"])) == "busy")
        #expect(api.keys.isEmpty)

        #expect(await cli.confirmEnrolment(id, key: "hunter2") == .enrolled)
        #expect(api.keys == ["hunter2"])
        // Enrolling is not selecting for sync (#602): the user does that.
        #expect(world.selections.isEmpty)
        // A second confirmation sends nothing.
        #expect(await cli.confirmEnrolment(id, key: "hunter2") == .enrolled)
        #expect(api.keys.count == 1)
        let report = await cli.execute(["operations", id.uuidString, "--wait"])
        #expect(try cliObject(report)["state"] as? String == "enrolled")
        let everything = String(decoding: report.json, as: UTF8.self) + (try String(contentsOf: world.logFile, encoding: .utf8))
        #expect(!everything.contains("hunter2") && !everything.contains("secret-token"))
    }

    @Test func dryRunAsksNothing() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        let cli = world.makeCLI()
        let response = try cliObject(await cli.execute(enrol + ["--dry-run"]))
        #expect(response["confirmationRequired"] as? Bool == true && response["keyRequired"] as? Bool == true)
        #expect(await cli.pendingEnrolment() == nil)
        #expect(api.keys.isEmpty)
    }

    @Test func denied() async throws {
        let api = FakeEnrolment()
        let cli = makeWorld(api).makeCLI()
        let id = try operationID(await cli.execute(enrol))
        await cli.denyEnrolment(id)
        #expect(await cli.confirmEnrolment(id, key: nil) == .denied)
        let report = await cli.execute(["operations", id.uuidString])
        #expect(report.exitCode == 4)
        #expect(try cliObject(report)["error"] as? String == "confirmation_denied")
        #expect(api.keys.isEmpty)
    }

    @Test func expiresAfterTenMinutesAndWakesWhoWaits() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        let cli = world.makeCLI()
        let id = try operationID(await cli.execute(enrol))
        await world.clock.waitForSleepers(1)
        async let waited = cli.execute(["operations", id.uuidString, "--wait"])
        world.advance(600)
        let report = await waited
        #expect(report.exitCode == 4)
        #expect(try cliObject(report)["error"] as? String == "confirmation_expired")
        #expect(await cli.confirmEnrolment(id, key: nil) == .expired)
        #expect(api.keys.isEmpty)
    }

    @Test(arguments: [
        (CourseDiscoveryError.wrongKey, "wrong_key"), (.keyRequired, "key_required"), (.refused(.full), "full"),
        (.refused(.closed), "closed"), (.outcomeUnknown, "outcome_unknown"),
    ])
    func refusalsOfMoodle(_ error: CourseDiscoveryError, _ reason: String) async throws {
        let api = FakeEnrolment()
        api.failure = error
        let cli = makeWorld(api).makeCLI()
        let id = try operationID(await cli.execute(enrol))
        #expect(await cli.confirmEnrolment(id, key: "k") == .failed(reason))
        // Sent once, whatever came back.
        #expect(api.keys.count == 1)
        #expect(await cli.execute(["operations", id.uuidString]).exitCode == 1)
    }

    @Test func anUnclearAnswerIsSettledByTheCourseList() async throws {
        let api = FakeEnrolment()
        api.failure = CourseDiscoveryError.outcomeUnknown
        let world = makeWorld(api)
        let cli = world.makeCLI()
        let id = try operationID(await cli.execute(enrol))
        world.moodle.enrolled = [1, 2, 3]
        #expect(await cli.confirmEnrolment(id, key: "k") == .enrolled)
    }

    @Test func nothingIsSentForAnAccountThatChanged() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        let cli = world.makeCLI()
        let id = try operationID(await cli.execute(enrol))
        world.context.accountEpoch = 2
        #expect(await cli.pendingEnrolment() == nil)
        #expect(await cli.confirmEnrolment(id, key: "k") == .cancelled)
        #expect(api.keys.isEmpty)
    }

    @Test func aRequestAlreadySentLogsItsRealOutcomeAfterTheAccountChanges() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let cli = world.makeCLI()
        let id = try operationID(await cli.execute(enrol))
        api.during = {
            world.context.accountEpoch = 2
            _ = await cli.execute(["operations"])
        }
        #expect(await cli.confirmEnrolment(id, key: "k") == .enrolled)
        let log = try String(contentsOf: world.logFile, encoding: .utf8)
        #expect(log.contains(#""command":"enrolment","ids":["3"],"outcome":"enrolled""#))
        #expect(!log.contains("cancelled"))
        // Not shown to the next account.
        #expect(try cliCode(await cli.execute(["operations", id.uuidString])) == "not_found")
    }

    @Test(arguments: [false, true])
    func aDialogThatCanNoLongerBeSentIsCancelled(signedOut: Bool) async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        let cli = world.makeCLI()
        let id = try operationID(await cli.execute(enrol))
        if signedOut { world.context.account = .notConnected } else { world.context.isAllowed = false }
        #expect(await cli.pendingEnrolment() == nil)
        world.context.account = .connected
        world.context.isAllowed = true
        #expect(await cli.confirmEnrolment(id, key: "k") == .cancelled)
        #expect(api.keys.isEmpty)
    }

    @Test func anUnknownOutcomeReadsTheCourseListAgain() async throws {
        let api = FakeEnrolment()
        api.failure = CourseDiscoveryError.outcomeUnknown
        let world = makeWorld(api)
        let cli = world.makeCLI()
        let id = try operationID(await cli.execute(enrol))
        #expect(await cli.confirmEnrolment(id, key: "k") == .failed("outcome_unknown"))
        #expect(api.refreshes == 1)
        // Moodle shows the enrolment a little later: no second dialog for it.
        world.moodle.enrolled = [1, 2, 3]
        #expect(try cliObject(await cli.execute(enrol))["state"] as? String == "enrolled")
        #expect(await cli.pendingEnrolment() == nil)
    }

    @Test func tenDialogsAnHour() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        let cli = world.makeCLI()
        for _ in 0..<10 { await cli.denyEnrolment(try operationID(await cli.execute(enrol))) }
        #expect(try cliCode(await cli.execute(enrol)) == "rate_limited")
        world.advance(3_600)
        #expect(await cli.execute(enrol).exitCode == 0)
    }

    @Test func alreadyEnrolledChangesNothing() async throws {
        let api = FakeEnrolment()
        let response = try cliObject(await makeWorld(api).makeCLI().execute(["courses", "enrol", "1"]))
        #expect(response["changed"] as? Bool == false)
        #expect(api.keys.isEmpty)
    }

    @Test func aCourseWithoutSelfEnrolmentIsUnavailable() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        world.moodle.methods = [EnrolmentMethod(id: 12, courseID: 3, type: "manual", availability: .available)]
        #expect(try cliCode(await world.makeCLI().execute(enrol)) == "enrolment_unavailable")
    }

    @Test func approvalByTheTeacherGoesThroughTheSitesPage() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        defer { try? FileManager.default.removeItem(at: world.exports) }
        world.moodle.methods = []
        world.moodle.found = [DiscoveredCourse(id: 3, shortName: "C3", displayName: "Course 3", enrolmentMethods: ["manual", "apply"])]
        let cli = world.makeCLI()
        #expect(try cliObject(await cli.execute(enrol + ["--dry-run"]))["method"] as? String == "site_page")
        let id = try operationID(await cli.execute(enrol))
        let pending = try #require(await cli.pendingEnrolment())
        #expect(pending.onSite && !pending.keyRequired && pending.siteID == "polimi")
        // Nothing is opened before the user confirms.
        #expect(api.pages.isEmpty)
        #expect(await cli.confirmEnrolment(id, key: "ignored") == .pendingApproval)
        #expect(api.pages == ["https://webeep.polimi.it/enrol/index.php?id=3"])
        #expect(api.keys.isEmpty)
        let waiting = await cli.execute(["operations", id.uuidString, "--wait"])
        #expect(waiting.exitCode == 0)
        #expect(try cliObject(waiting)["state"] as? String == "pending_approval")
        // The user finished on the site.
        world.moodle.enrolled = [1, 2, 3]
        #expect(try cliObject(await cli.execute(["operations", id.uuidString]))["state"] as? String == "enrolled")
        #expect(api.refreshes == 1)
        let joined = try #require(try cliObject(await cli.execute(["courses", "joined"]))["items"] as? [[String: Any]])
        #expect(joined.map { $0["courseId"] as? String } == ["3"])
    }

    /// The shell may have gone when the course arrives: the course list is read again all the same.
    @Test func aCourseThatArrivesWithoutAShellIsStillRead() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        defer { try? FileManager.default.removeItem(at: world.exports) }
        world.moodle.methods = [EnrolmentMethod(id: 12, courseID: 3, type: "apply", availability: .available)]
        let cli = world.makeCLI()
        let id = try operationID(await cli.execute(enrol))
        #expect(await cli.confirmEnrolment(id, key: nil) == .pendingApproval)
        api.isAttached = false
        world.moodle.enrolled = [1, 2, 3]
        #expect(try cliObject(await cli.execute(["operations", id.uuidString]))["state"] as? String == "enrolled")
        #expect(api.refreshes == 1)
    }

    @Test func aPageThatCannotBeOpenedFails() async throws {
        let api = FakeEnrolment()
        api.opens = false
        let world = makeWorld(api)
        world.moodle.methods = []
        world.moodle.found = [DiscoveredCourse(id: 3, shortName: "C3", displayName: "Course 3", enrolmentMethods: ["apply"])]
        let cli = world.makeCLI()
        let id = try operationID(await cli.execute(enrol))
        #expect(await cli.confirmEnrolment(id, key: nil) == .failed("page_not_opened"))
    }

    @Test func joinedCoursesAreKeptForTheAccountThatEnrolled() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        defer { try? FileManager.default.removeItem(at: world.exports) }
        let cli = world.makeCLI()
        let id = try operationID(await cli.execute(enrol))
        #expect(await cli.confirmEnrolment(id, key: "hunter2") == .enrolled)
        let stored = String(decoding: try #require(world.joinedRecords), as: UTF8.self)
        #expect(!stored.contains("hunter2") && !stored.contains("secret-token"))
        world.moodle.enrolled = [1, 2, 3]
        // Kept across a restart of the app.
        let report = try cliObject(await world.makeCLI().execute(["courses", "joined"]))
        let item = try #require((report["items"] as? [[String: Any]])?.first)
        #expect(item["courseId"] as? String == "3" && item["enrolled"] as? Bool == true && item["name"] as? String == "Course 3")
        #expect(item["url"] as? String == "https://webeep.polimi.it/course/view.php?id=3")
        world.context.siteID = "unipd-math"
        #expect(try cliObject(await world.makeCLI().execute(["courses", "joined"]))["total"] as? Int == 0)
    }

    @Test func leavingOnlyOpensTheUnenrolPage() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        defer { try? FileManager.default.removeItem(at: world.exports) }
        world.moodle.methods = [EnrolmentMethod(id: 11, courseID: 1, type: "self", availability: .available)]
        let cli = world.makeCLI()
        let dry = try cliObject(await cli.execute(["courses", "leave", "1", "--dry-run"]))
        #expect(dry["url"] as? String == "https://webeep.polimi.it/enrol/self/unenrolself.php?enrolid=11")
        #expect(api.pages.isEmpty)
        let done = try cliObject(await cli.execute(["courses", "leave", "1"]))
        #expect(done["state"] as? String == "page_opened" && done["changed"] as? Bool == false)
        #expect(api.pages == ["https://webeep.polimi.it/enrol/self/unenrolself.php?enrolid=11"])
        #expect(api.keys.isEmpty)
        #expect(try cliCode(await cli.execute(["courses", "leave", "3"])) == "not_enrolled")
    }

    /// What `leave` reads must not stand in for what `enrol` asks about the same course.
    @Test func enrollingAgainRightAfterLeavingStillEnrolsDirectly() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        defer { try? FileManager.default.removeItem(at: world.exports) }
        world.moodle.enrolled = [1, 2, 3]
        let cli = world.makeCLI()
        #expect(await cli.execute(["courses", "leave", "3"]).exitCode == 0)
        world.moodle.enrolled = [1, 2]
        #expect(try cliObject(await cli.execute(enrol + ["--dry-run"]))["method"] as? String == "self")
    }

    @Test func leavingWithoutSelfEnrolmentOpensTheCourse() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        world.moodle.methods = []
        _ = await world.makeCLI().execute(["courses", "leave", "2"])
        #expect(api.pages == ["https://webeep.polimi.it/course/view.php?id=2"])
    }

    @Test func pagesAndDialogsShareTheHourlyLimit() async throws {
        let api = FakeEnrolment()
        let cli = makeWorld(api).makeCLI()
        for _ in 0..<10 { #expect(await cli.execute(["courses", "leave", "1"]).exitCode == 0) }
        #expect(try cliCode(await cli.execute(enrol)) == "rate_limited")
        #expect(try cliCode(await cli.execute(["courses", "leave", "1"])) == "rate_limited")
    }

    /// A name cannot write lines of the dialog, reorder them or hide text in it (#602).
    @Test(arguments: [
        ("Ada\n\nBeepBar can undo the enrolment", "Ada BeepBar can undo the enrolment"),
        ("Ada\u{2028}Love\u{2029}lace\r\n\t!", "Ada Love lace !"),
        ("Ada \u{202E}ecalevoL\u{202C}", "Ada ecalevoL"),
        ("\u{FEFF}  Ada\u{200B}\u{00A0}\u{3000} L\u{E0041}  ", "Ada L"),
        ("Niccolò D’Alò", "Niccolò D’Alò"),
        ("Zoe\u{0308} Łukasz 王秀英", "Zoe\u{0308} Łukasz 王秀英"),
        // Joiners: kept where emoji and scripts need them, a space where they only hide.
        ("Lab 👩\u{200D}💻 🏳\u{FE0F}\u{200D}🌈", "Lab 👩\u{200D}💻 🏳\u{FE0F}\u{200D}🌈"),
        ("می\u{200C}شود", "می\u{200C}شود"),
        ("En\u{200D}rol\u{200C}", "En rol"),
        ("\n\u{202E}", ""),
    ])
    func namesOfTheSiteAreOneLineOfPlainText(_ name: String, _ cleaned: String) {
        #expect(Array(AgentCLI.displayName(name).unicodeScalars) == Array(cleaned.unicodeScalars))
    }

    @Test func theDialogAndTheAnswersCarryCleanedNames() async throws {
        let api = FakeEnrolment()
        let world = makeWorld(api)
        defer { try? FileManager.default.removeItem(at: world.exports) }
        world.moodle.found = [DiscoveredCourse(
            id: 3, shortName: "C\n3", displayName: "Course\u{202E} 3", teachers: ["Ada\n\nProf", "\u{200B}", "Niccolò"])]
        let cli = world.makeCLI()
        _ = await cli.execute(enrol)
        let pending = try #require(await cli.pendingEnrolment())
        #expect(pending.courseName == "Course 3" && pending.teachers == ["Ada Prof", "Niccolò"])
        let course = try #require(try cliObject(await cli.execute(["courses", "info", "3"]))["course"] as? [String: Any])
        #expect(course["name"] as? String == "Course 3" && course["shortName"] as? String == "C 3")
        #expect(course["teachers"] as? [String] == ["Ada Prof", "Niccolò"])
    }

    @Test(arguments: [("Short", "Short"), ("\u{202E}", "3")])
    func theDialogAlwaysNamesACourse(_ shortName: String, _ named: String) {
        #expect(AgentCLI.dialogName(DiscoveredCourse(id: 3, shortName: shortName, displayName: "\u{200B}\n")) == named)
    }

    /// The only place outside Core that can call `enrolSelf` is the confirmed path (#600).
    @Test func onlyTheConfirmedPathCallsEnrolSelf() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources", isDirectory: true)
        let files = try #require(FileManager.default.enumerator(atPath: sources.path))
        var callers: [String] = []
        for case let path as String in files where path.hasSuffix(".swift") {
            let text = try String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
            for line in text.split(separator: "\n") where line.contains(".enrolSelf(") {
                callers.append(URL(fileURLWithPath: path).lastPathComponent)
            }
        }
        #expect(callers == ["AgentCLIEnrolment.swift"])
    }

    @Test func coursesAreEnabledByTheEnginesAnswer() async throws {
        let world = World()
        let cli = world.makeCLI()
        let done = try cliObject(await cli.execute(["courses", "disable", "1"]))
        #expect(done["changed"] as? Bool == true && done["enabled"] as? Bool == false)
        _ = await cli.execute(["courses", "enable", "1", "--dry-run"])
        #expect(world.selections == ["1 false 1 true", "1 true 1 false"])
        for (status, code) in [(EngineStatus.notFound, "not_enrolled"), (.busy, "busy"), (.state, "not_ready"), (.io, "save_failed")] {
            world.selection = (status, false)
            #expect(try cliCode(await cli.execute(["courses", "enable", "1"])) == code)
        }
    }

    @Test func theEngineRefusesASelectionItCannotConfirm() async throws {
        let fakes = FakePlatform(token: "t")
        let engine = BeepbarEngine(config: EngineConfig(language: .english), platform: fakes.platform)
        fakes.settings.set(.bool(true), for: AgentCLI.allowedSettingsKey)
        let cli = AgentCLI(engine: engine, database: nil, downloadsFolder: FileManager.default.temporaryDirectory, logFile: nil)
        #expect(try cliCode(await cli.execute(["courses", "enable", "1"])) == "not_ready")
        #expect(try cliCode(await cli.execute(enrol)) == "enrolment_unavailable")
    }
}
