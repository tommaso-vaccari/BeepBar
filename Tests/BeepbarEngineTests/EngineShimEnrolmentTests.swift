import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

import BeepbarHeadlessSwift

/// The only enrolment these tests can reach.
private final class FakeSite: AgentCLIEnrolment, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [String?] = []
    /// The answer of the site waits for it. Set before the confirmation.
    var hold: PlainGate?
    var keys: [String?] { lock.withLock { sent } }
    func enrolSelf(courseID: Int64, instanceID: Int64, key: String?, token: String) async throws {
        lock.withLock { sent.append(key) }
        await hold?.wait()
    }
}

/// The shell: what the two callbacks received. It outlives its registration, as `context` must.
private final class Shell: @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [String] = []
    private let changes = AsyncStream.makeStream(of: String?.self)
    /// Set before registering. Runs on the callback's thread.
    var onChange: (@Sendable () -> Void)?
    var opens = true
    var pages: [String] { lock.withLock { opened } }
    var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    func changed(_ json: String?) {
        changes.continuation.yield(json)
        onChange?()
    }
    func open(_ url: String) -> Bool {
        lock.withLock { opened.append(url) }
        return opens
    }
    /// The next state delivered; nil is "nothing to show".
    func next() async throws -> [String: Any]? {
        var iterator = changes.stream.makeAsyncIterator()
        let json = try #require(await iterator.next())
        return try json.map { try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
    }
    func nextID() async throws -> String { try #require(try await next()?["id"] as? String) }
}

private let onChanged: EnrolmentCallback = { context, json in
    Unmanaged<Shell>.fromOpaque(context!).takeUnretainedValue().changed(json.map { String(cString: $0) })
}
private let onOpen: OpenPageCallback = { context, url in
    Unmanaged<Shell>.fromOpaque(context!).takeUnretainedValue().open(String(cString: url!)) ? 1 : 0
}

private final class ReplyBox {
    let continuation: CheckedContinuation<Data, Never>
    init(_ continuation: CheckedContinuation<Data, Never>) { self.continuation = continuation }
}

/// The answers on their way to the CLI, held.
private final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [@Sendable () async -> Void] = []
    var all: [@Sendable () async -> Void] { lock.withLock { held } }
    func add(_ answer: @escaping @Sendable () async -> Void) { lock.withLock { held.append(answer) } }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

private func cli(_ engine: UnsafeMutableRawPointer, _ line: String) async throws -> [String: Any] {
    let argv = String(decoding: try JSONEncoder().encode(line.split(separator: " ").map(String.init)), as: UTF8.self)
    let json = await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
        let box = Unmanaged.passRetained(ReplyBox(continuation))
        let status = beepbarCLIExecute(engine, argv, { context, _, json in
            Unmanaged<ReplyBox>.fromOpaque(context!).takeRetainedValue().continuation.resume(returning: Data(String(cString: json!).utf8))
        }, box.toOpaque())
        if status != 0 { box.takeRetainedValue().continuation.resume(returning: Data()) }
    }
    return try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
}

private func code(_ reply: [String: Any]) -> String? { (reply["error"] as? [String: Any])?["code"] as? String }

/// Rings at every event of the engine, through its C observer: `ShimHarness.record` would replace the
/// engine's own observer, which is what withdraws a request.
private final class Bell {
    let rings = AsyncStream.makeStream(of: Void.self)
}

/// The enrolment confirmation through the C functions (#595, #602).
@Suite(.timeLimit(.minutes(1)))
struct EngineShimEnrolmentTests {
    private let ok = EngineStatus.ok.rawValue
    private let invalid = EngineStatus.invalidArgument.rawValue
    private let state = EngineStatus.state.rawValue
    private let site = FakeSite()
    private let shell = Shell()
    private let bell = Bell()

    /// Signed in with agents allowed; courses 3 and 4 are open to self enrolment with a key, or only
    /// through the site's page.
    private func ready(method: String = "self") async throws -> (ShimHarness, UnsafeMutableRawPointer) {
        let harness = ShimHarness(token: "fake")
        harness.enrolment = site
        // Read again after an enrolment.
        harness.api.answer("fake", .success([remoteCourse(1, "Analisi")]))
        harness.moodle.found = [3, 4].map {
            DiscoveredCourse(id: $0, shortName: "C\($0)", displayName: "Course \"\($0)\"", teachers: ["Ada", "Bo"])
        }
        harness.moodle.methods = [EnrolmentMethod(id: 11, courseID: 3, type: method, availability: .available)]
        let engine = try harness.create()
        try await harness.settle(engine)
        #expect(beepbarEngineSetObserver(engine, { context, _, _ in
            Unmanaged<Bell>.fromOpaque(context!).takeUnretainedValue().rings.continuation.yield()
        }, Unmanaged.passUnretained(bell).toOpaque()) == ok)
        try await allowAgents(harness, engine)
        return (harness, engine)
    }

    /// Returns once the setting is in force.
    private func allowAgents(_ harness: ShimHarness, _ engine: UnsafeMutableRawPointer) async throws {
        #expect(beepbarSettingsSetAgentAccess(engine, 1) == ok)
        var rings = bell.rings.stream.makeAsyncIterator()
        while harness.read(engine, .settings)?["agentAccess"] as? Bool != true { try #require(await rings.next() != nil) }
    }

    private func register(_ engine: UnsafeMutableRawPointer, _ shell: Shell) {
        #expect(beepbarHostSetEnrolment(engine, onChanged, onOpen, shell.context) == ok)
    }

    @Test func theUserConfirmsWithAKey() async throws {
        let (harness, engine) = try await ready()
        register(engine, shell)
        let asked = try await cli(engine, "courses enrol 3")
        let id = try #require(asked["operationId"] as? String)
        let shown = try #require(try await shell.next())
        #expect(shown as NSDictionary == [
            "id": id, "siteName": "WeBeep", "siteArea": MoodleSite.polimi.displayName, "courseId": "3",
            "courseName": "Course \"3\"", "teachers": ["Ada", "Bo"], "keyRequired": true, "onSite": false,
        ] as NSDictionary)
        #expect(site.keys.isEmpty)

        #expect(beepbarEnrolmentAnswer(engine, id, 1, "hunter2") == ok)
        // The first answer counts, and a second one is not an error.
        #expect(beepbarEnrolmentAnswer(engine, id, 1, "hunter3") == ok)
        #expect(try await shell.next() == nil)
        let report = try await cli(engine, "operations \(id) --wait")
        #expect(report["state"] as? String == "enrolled")
        #expect(site.keys == ["hunter2"])
        let log = try String(contentsOf: harness.agentLog, encoding: .utf8)
        #expect(log.contains("enrolment") && !log.contains("hunter"))
        #expect(!"\(report)".contains("hunter"))
        await harness.destroyAndWaitForRelease(engine)
    }

    /// The dialog closes when the user answers, not when the site has: until then Cancel would say
    /// nothing was sent.
    @Test func theDialogEndsWithTheAnswer() async throws {
        let (harness, engine) = try await ready()
        let hold = PlainGate()
        defer { hold.open() }
        site.hold = hold
        register(engine, shell)
        _ = try await cli(engine, "courses enrol 3")
        let id = try await shell.nextID()
        #expect(beepbarEnrolmentAnswer(engine, id, 1, "k") == ok)
        #expect(try await shell.next() == nil)
        hold.open()
        #expect(try await cli(engine, "operations \(id) --wait")["state"] as? String == "enrolled")
        // Said once: what comes next is another request.
        let second = try await cli(engine, "courses enrol 4")
        #expect(try await shell.nextID() == second["operationId"] as? String)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// The first answer counts even when the second would reach the CLI before it. The shell is still
    /// in its callback for the request, so only that rule stands between the two.
    @Test func aRefusalNeverLosesToALaterConfirmation() async throws {
        let answers = Answers()
        let hosted = HostedEnrolment(start: { answers.add($0) })
        let world = World()
        defer { try? FileManager.default.removeItem(at: world.exports) }
        world.moodle.found = [DiscoveredCourse(id: 3, shortName: "C3", displayName: "Course 3", teachers: [])]
        world.moodle.methods = [EnrolmentMethod(id: 11, courseID: 3, type: "self", availability: .available)]
        world.enrolmentHost = AgentCLIEnrolmentHost(
            api: { [site] _ in site }, sleep: { [clock = world.clock] in try await clock.sleep(until: $0) },
            confirmationsChanged: { hosted.refresh() }, enrolled: {})
        let cli = world.makeCLI()
        hosted.serve(cli)
        let door = DispatchSemaphore(value: 0)
        defer { door.signal() }
        shell.onChange = { door.wait() }
        hosted.attach(changed: { [shell] in shell.changed($0) }, openPage: { _ in false })
        _ = await cli.execute(["courses", "enrol", "3"])
        let id = try #require(UUID(uuidString: try await shell.nextID()))
        hosted.answer(id, confirmed: false, key: nil)
        hosted.answer(id, confirmed: true, key: "k")
        for answer in answers.all.reversed() { await answer() }
        #expect(site.keys.isEmpty)
        #expect(await cli.confirmEnrolment(id, key: nil) == .denied)
        door.signal()
    }

    enum End: CaseIterable { case unregister, requestShutdown, destroy }

    /// After these the shell may free `context`: they return only when its callback has.
    @Test(arguments: End.allCases)
    func waitsForACallbackThatIsRunning(_ end: End) async throws {
        let (harness, engine) = try await ready()
        let (door, left) = (DispatchSemaphore(value: 0), Flag())
        defer { door.signal() }
        shell.onChange = {
            door.wait()
            left.set()
        }
        register(engine, shell)
        _ = try await cli(engine, "courses enrol 3")
        _ = try await shell.nextID()
        let ended = AsyncStream.makeStream(of: Bool.self)
        let pointer = UInt(bitPattern: engine)
        Thread.detachNewThread {
            let engine = UnsafeMutableRawPointer(bitPattern: pointer)!
            switch end {
            case .unregister: _ = beepbarHostSetEnrolment(engine, nil, nil, nil)
            case .requestShutdown: _ = beepbarEngineRequestShutdown(engine)
            case .destroy: beepbarEngineDestroy(engine)
            }
            ended.continuation.yield(left.isSet)
        }
        // Room for a call that does not wait to come back first: threads started after it, in turn.
        for _ in 0..<100 {
            await withCheckedContinuation { continuation in Thread.detachNewThread { continuation.resume() } }
        }
        door.signal()
        var results = ended.stream.makeAsyncIterator()
        #expect(await results.next() == true)
        if end == .destroy {
            await withCheckedContinuation { continuation in harness.slot.whenFree { continuation.resume() } }
        } else {
            await harness.destroyAndWaitForRelease(engine)
        }
    }

    @Test func theUserRefuses() async throws {
        let (harness, engine) = try await ready()
        register(engine, shell)
        _ = try await cli(engine, "courses enrol 3")
        let id = try await shell.nextID()
        #expect(beepbarEnrolmentAnswer(engine, id, 0, nil) == ok)
        // A confirmation after the refusal never wins, whatever order their tasks run in.
        #expect(beepbarEnrolmentAnswer(engine, id, 1, "k") == ok)
        #expect(try await shell.next() == nil)
        let report = try await cli(engine, "operations \(id) --wait")
        #expect(report["state"] as? String == "denied" && report["error"] as? String == "confirmation_denied")
        #expect(site.keys.isEmpty)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func turningAgentsOffWithdrawsTheRequest() async throws {
        let (harness, engine) = try await ready()
        register(engine, shell)
        _ = try await cli(engine, "courses enrol 3")
        let id = try await shell.nextID()
        #expect(beepbarSettingsSetAgentAccess(engine, 0) == ok)
        #expect(try await shell.next() == nil)
        #expect(beepbarEnrolmentAnswer(engine, id, 1, "k") == ok)
        try await allowAgents(harness, engine)
        #expect(try await cli(engine, "operations \(id)")["state"] as? String == "cancelled")
        #expect(site.keys.isEmpty)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func anExpiredSignInWithdrawsTheRequest() async throws {
        let (harness, engine) = try await ready()
        register(engine, shell)
        _ = try await cli(engine, "courses enrol 3")
        let id = try await shell.nextID()
        do {
            let core = try #require(engineHandle(engine)).engine
            #expect(core.submit(.expireCredential(epoch: core.snapshot().account.accountEpoch)) == .ok)
        }
        #expect(try await shell.next() == nil)
        #expect(beepbarEnrolmentAnswer(engine, id, 1, "k") == ok)
        await harness.destroyAndWaitForRelease(engine)
        #expect(site.keys.isEmpty)
    }

    @Test func signingOutWithdrawsTheRequest() async throws {
        let (harness, engine) = try await ready()
        register(engine, shell)
        _ = try await cli(engine, "courses enrol 3")
        let id = try await shell.nextID()
        #expect(beepbarAccountSignOut(engine) == ok)
        #expect(try await shell.next() == nil)
        #expect(beepbarEnrolmentAnswer(engine, id, 1, "k") == ok)
        await harness.destroyAndWaitForRelease(engine)
        #expect(site.keys.isEmpty)
    }

    @Test func withoutAShellNobodyEnrols() async throws {
        let (harness, engine) = try await ready()
        func unavailable() async throws {
            #expect(code(try await cli(engine, "courses enrol 3")) == "enrolment_unavailable")
            #expect(code(try await cli(engine, "courses leave 1")) == "enrolment_unavailable")
        }
        try await unavailable()
        #expect(beepbarHostSetEnrolment(engine, onChanged, nil, shell.context) == ok)
        try await unavailable()
        #expect(beepbarHostSetEnrolment(engine, nil, onOpen, shell.context) == ok)
        try await unavailable()
        register(engine, shell)
        #expect(beepbarHostSetEnrolment(engine, nil, nil, nil) == ok)
        try await unavailable()
        #expect(harness.moodle.calls.isEmpty)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// A shell that comes while a request waits is told once, and the one before it hears nothing more.
    @Test func aNewShellIsToldWhatIsPending() async throws {
        let (harness, engine) = try await ready()
        register(engine, shell)
        _ = try await cli(engine, "courses enrol 3")
        let id = try await shell.nextID()
        #expect(beepbarHostSetEnrolment(engine, nil, nil, nil) == ok)
        // Nobody shows it: an answer does nothing.
        #expect(beepbarEnrolmentAnswer(engine, id, 1, "k") == ok)
        let second = Shell()
        register(engine, second)
        #expect(try await second.nextID() == id)
        #expect(beepbarEnrolmentAnswer(engine, id, 0, nil) == ok)
        #expect(try await second.next() == nil)
        #expect(try await cli(engine, "operations \(id) --wait")["state"] as? String == "denied")
        #expect(site.keys.isEmpty)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// While the shell is still in its callback for one request, that one is refused by the engine
    /// and another is asked: next comes the newest, not what was in between.
    @Test func onlyTheNewestStateIsDelivered() async throws {
        let (harness, engine) = try await ready()
        let door = DispatchSemaphore(value: 0)
        // Whatever fails, the callback's thread is let go.
        defer { door.signal() }
        shell.onChange = { door.wait() }
        register(engine, shell)
        _ = try await cli(engine, "courses enrol 3")
        let first = try await shell.nextID()
        #expect(beepbarEnrolmentAnswer(engine, first, 0, nil) == ok)
        _ = try await cli(engine, "operations \(first) --wait")
        let second = try await cli(engine, "courses enrol 4")
        door.signal()
        #expect(try await shell.nextID() == second["operationId"] as? String)
        door.signal()
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test(arguments: [true, false])
    func whatTheSiteAloneCanDoOpensItsPage(opens: Bool) async throws {
        let (harness, engine) = try await ready(method: "apply")
        shell.opens = opens
        register(engine, shell)
        _ = try await cli(engine, "courses enrol 3")
        let shown = try #require(try await shell.next())
        #expect(shown["onSite"] as? Bool == true && shown["keyRequired"] as? Bool == false)
        let id = try #require(shown["id"] as? String)
        #expect(shell.pages.isEmpty)
        #expect(beepbarEnrolmentAnswer(engine, id, 1, nil) == ok)
        #expect(try await shell.next() == nil)
        let report = try await cli(engine, "operations \(id) --wait")
        #expect(shell.pages == [MoodleSite.polimi.baseURL.absoluteString + "/enrol/index.php?id=3"])
        #expect(report["state"] as? String == (opens ? "pending_approval" : "failed"))
        #expect(report["error"] as? String == (opens ? nil : "page_not_opened"))
        #expect(site.keys.isEmpty)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func leavingOpensThePageOfTheSite() async throws {
        let (harness, engine) = try await ready()
        register(engine, shell)
        let left = try await cli(engine, "courses leave 1")
        #expect(left["state"] as? String == "page_opened")
        #expect(shell.pages == [left["url"] as? String])
        shell.opens = false
        #expect(code(try await cli(engine, "courses leave 1")) == "page_not_opened")
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func checksItsArgumentsAndItsMoment() async throws {
        let (harness, engine) = try await ready()
        let id = UUID().uuidString
        #expect(beepbarHostSetEnrolment(nil, onChanged, onOpen, nil) == invalid)
        #expect(beepbarEnrolmentAnswer(nil, id, 1, nil) == invalid)
        #expect(beepbarEnrolmentAnswer(engine, nil, 1, nil) == invalid)
        #expect(beepbarEnrolmentAnswer(engine, "not-an-id", 1, nil) == invalid)
        #expect([CChar(bitPattern: 0xff), 0].withUnsafeBufferPointer { beepbarEnrolmentAnswer(engine, id, 1, $0.baseAddress) } == invalid)
        #expect(beepbarEnrolmentAnswer(engine, id, 1, String(repeating: "k", count: 1_025)) == invalid)
        #expect(beepbarEnrolmentAnswer(engine, id, 1, String(repeating: "k", count: 1_024)) == ok)
        let gate = try #require(engineHandle(engine)).gate
        gate.runCallback {
            #expect(beepbarHostSetEnrolment(engine, nil, nil, nil) == state)
            #expect(beepbarEnrolmentAnswer(engine, id, 1, nil) == state)
        }
        // The dialog of a shell that is quitting gets nothing more and confirms nothing.
        register(engine, shell)
        _ = try await cli(engine, "courses enrol 3")
        let pending = try await shell.nextID()
        #expect(beepbarEngineRequestShutdown(engine) == ok)
        #expect(beepbarEnrolmentAnswer(engine, pending, 1, "k") == state)
        #expect(beepbarHostSetEnrolment(engine, onChanged, onOpen, shell.context) == state)
        await harness.destroyAndWaitForRelease(engine)
        #expect(site.keys.isEmpty)
    }
}
