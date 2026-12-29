import BeepbarCore
import BeepbarEngine
import Foundation
import Testing

import BeepbarHeadlessSwift

/// The presentation read models through the C functions (#463). Their content is the builders' (ReadModel tests).
@Suite(.timeLimit(.minutes(1)))
struct EngineShimPresentationTests {
    private func read(_ engine: UnsafeMutableRawPointer, _ model: ReadModelID, _ arg: Int64) -> (status: Int32, json: [String: Any]?) {
        var out: UnsafeMutablePointer<CChar>?
        let status = beepbarEngineRead(engine, model.rawValue, arg, &out)
        guard let out else { return (status, nil) }
        defer { beepbarStringFree(out) }
        return (status, (try? JSONSerialization.jsonObject(with: Data(String(cString: out).utf8))) as? [String: Any])
    }

    @Test func everyPresentationModelReadsTheEnrolledCourses() async throws {
        let harness = ShimHarness(token: "fake")
        harness.api.answer("fake", .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        try #require(beepbarRootSet(engine, shimRoot) == EngineStatus.ok.rawValue)
        try await harness.until(engine, events, .settings) { $0["rootPath"] as? String == shimRoot }
        try #require(beepbarCourseRefresh(engine) == EngineStatus.ok.rawValue)
        try await harness.until(engine, events, .courses) { $0["freshness"] as? String == "current" }
        try #require(beepbarCourseSetEnabled(engine, 1, 1) == EngineStatus.ok.rawValue)
        try await harness.until(engine, events, .settings) { ($0["enabledCourseIds"] as? [Int]) == [1] }

        for model in [ReadModelID.home, .news, .tray, .tour] {
            let answer = read(engine, model, 0)
            #expect(answer.status == EngineStatus.ok.rawValue && answer.json?["schemaVersion"] as? Int == 1, "\(model)")
            #expect(read(engine, model, 1).status == EngineStatus.invalidArgument.rawValue, "\(model)")
        }
        let cards = read(engine, .home, 0).json?["cards"] as? [[String: Any]]
        #expect(cards?.compactMap { $0["courseId"] as? Int } == [1])

        // The argument picks the course.
        for id in [1, 2] {
            let course = read(engine, .course, Int64(id)).json?["course"] as? [String: Any]
            #expect(course?["id"] as? Int == id)
        }
        let unknown = read(engine, .course, 99)
        #expect(unknown.status == EngineStatus.notFound.rawValue && unknown.json == nil)
        #expect(read(engine, .course, 0).status == EngineStatus.invalidArgument.rawValue)

        // Reads keep working after shutdown.
        #expect(beepbarEngineRequestShutdown(engine) == EngineStatus.ok.rawValue)
        #expect(read(engine, .tray, 0).status == EngineStatus.ok.rawValue)
        await harness.destroyAndWaitForRelease(engine)
    }
}
