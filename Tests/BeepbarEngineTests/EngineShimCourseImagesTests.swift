import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

import BeepbarHeadlessSwift

/// The Moodle pictures of the courses through the C functions (#810).
@Suite(.timeLimit(.minutes(1)))
struct EngineShimCourseImagesTests {
    private let ok = EngineStatus.ok.rawValue
    private let invalid = EngineStatus.invalidArgument.rawValue
    private let notFound = EngineStatus.notFound.rawValue

    private static func address(_ id: Int64) -> URL { URL(string: "https://webeep.polimi.it/webservice/pluginfile.php/\(id)/course/overviewfiles/a.jpg")! }

    /// Signed in, with courses 1 to 5; the last one has no picture.
    private func open() async throws -> (ShimHarness, UnsafeMutableRawPointer, EventRecorder) {
        let harness = ShimHarness(token: "fake")
        harness.api.answer("fake", .success((1...5).map { id in
            RemoteCourseSummary(id: id, shortName: "\(id)", displayName: "Course \(id)", isVisible: true, startDate: nil, endDate: nil,
                                imageURL: id == 5 ? nil : Self.address(id))
        }))
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        try #require(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { $0["freshness"] as? String == "current" }
        return (harness, engine, events)
    }

    private func generation(_ engine: UnsafeMutableRawPointer) throws -> UInt64 { try #require(engineHandle(engine)).engine.snapshot().generation }

    private func take(_ engine: UnsafeMutableRawPointer, _ id: Int64) -> (status: Int32, bytes: Data?) {
        var bytes: UnsafeMutableRawPointer?
        var count: Int64 = -1
        let status = beepbarCourseTakeImage(engine, id, &bytes, &count)
        defer { beepbarStringFree(bytes) }
        #expect((bytes == nil) == (status != ok) && (status == ok || count == 0))
        return (status, bytes.map { Data(bytes: $0, count: Int(count)) })
    }

    @Test func aPictureIsLoadedAnnouncedAndHandedOverOnce() async throws {
        let (harness, engine, events) = try await open()
        // Bytes a C string could not carry.
        harness.api.images.answer(Self.address(1), Data([0xFF, 0, 0xD8, 0]))
        let before = try generation(engine)
        #expect(take(engine, 1).status == notFound, "nobody asked for it")
        #expect(beepbarCourseLoadImage(engine, 1) == ok)
        await events.wait(for: .courseImages, generation: before + 1)
        #expect(take(engine, 1).bytes == Data([0xFF, 0, 0xD8, 0]))
        #expect(take(engine, 1).status == notFound)
        #expect(harness.api.images.asked.map(\.token) == ["fake"])
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func onlyACourseWithAPictureHasOneToLoad() async throws {
        let (harness, engine, _) = try await open()
        #expect(beepbarCourseLoadImage(engine, 0) == invalid)
        #expect(beepbarCourseLoadImage(engine, 5) == notFound && beepbarCourseLoadImage(engine, 9) == notFound)
        #expect(beepbarCourseLoadImage(nil, 1) == invalid)
        var bytes: UnsafeMutableRawPointer?
        var count: Int64 = 0
        #expect(beepbarCourseTakeImage(nil, 1, &bytes, &count) == invalid && beepbarCourseTakeImage(engine, 0, &bytes, &count) == invalid)
        #expect(beepbarCourseTakeImage(engine, 1, nil, &count) == invalid && beepbarCourseTakeImage(engine, 1, &bytes, nil) == invalid)
        #expect(harness.api.images.asked.isEmpty)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// The fourth waits for one of the first three, which fails.
    @Test func threeAreLoadedAtATime() async throws {
        let (harness, engine, events) = try await open()
        let gates = (1...3).map { harness.api.images.hold(Self.address($0)) }
        harness.api.images.answer(Self.address(4), Data([4]))
        let before = try generation(engine)
        for id in [1, 2, 3, 1, 4] as [Int64] { #expect(beepbarCourseLoadImage(engine, id) == ok) }
        for _ in 1...3 { await harness.api.images.nextStart() }
        #expect(Set(harness.api.images.asked.map(\.url)) == Set((1...3).map(Self.address)), "course 1 once")
        gates[1].open()
        await events.wait(for: .courseImages, generation: before + 1)
        #expect(take(engine, 4).bytes == Data([4]) && take(engine, 2).status == notFound)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// A server that sends a byte now and then keeps no place.
    @Test func aPictureHasTenSeconds() async throws {
        let (harness, engine, _) = try await open()
        _ = harness.api.images.hold(Self.address(1))
        #expect(beepbarCourseLoadImage(engine, 1) == ok)
        await harness.api.images.nextStart()
        let loading = await engineHandle(engine)?.engine.loadingCourseImage(1)
        await harness.fakes.clock.waitForSleepers(1)
        harness.fakes.clock.advance(by: WeBeepAPIClient.courseImageTimeout)
        await loading?.value
        #expect(loading != nil && take(engine, 1).status == notFound)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// One that is ready and one still on its way: neither outlives the account.
    @Test func signingOutDropsThePictures() async throws {
        let (harness, engine, events) = try await open()
        harness.api.images.answer(Self.address(1), Data([1]))
        _ = harness.api.images.hold(Self.address(2))
        let before = try generation(engine)
        for id in [1, 2] as [Int64] { #expect(beepbarCourseLoadImage(engine, id) == ok) }
        await events.wait(for: .courseImages, generation: before + 1)
        let late = await engineHandle(engine)?.engine.loadingCourseImage(2)
        #expect(beepbarAccountSignOut(engine) == ok)
        try await harness.until(engine, events, .account) { $0["state"] as? String == "notConnected" }
        await late?.value
        #expect(late != nil)
        #expect(take(engine, 1).status == notFound && take(engine, 2).status == notFound)
        #expect(beepbarCourseLoadImage(engine, 1) == EngineStatus.notSignedIn.rawValue)
        await harness.destroyAndWaitForRelease(engine)
    }
}

private extension BeepbarEngine {
    /// Ends once the engine has dealt with the answer.
    func loadingCourseImage(_ id: Int64) -> Task<Void, Never>? { courseImages.loading[id]?.task }
}
