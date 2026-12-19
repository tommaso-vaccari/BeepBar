import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// 4.0.x `watchForNetworkReturn` (#168): a course list that failed for the connection is asked for once
/// more when the network returns. Event-driven: no watch at rest, none after any other ending.
@Suite(.timeLimit(.minutes(1)))
struct EngineCourseWatchTests {
    private func failing(_ h: RunHarness, _ error: WeBeepAPIError) async {
        h.install.api.answer(RunHarness.token, .failure(error))
        #expect(h.engine.submit(.refreshCourses) == .ok)
        await h.until { !$0.courses.isLoading && $0.courses.loadError != nil }
    }

    @Test func aConnectionFailureWatchesAndTheNetworkReturningRefreshesOnce() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        #expect(h.fakes.network.subscriptionCount == 0, "no watch at rest")
        await failing(h, .network(.offline))
        await h.fakes.network.waitForWatchers(1)

        h.install.api.answer(RunHarness.token, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let fetches = h.install.api.fetchCount
        // Two quick changes: the watch sends one refresh and ends.
        h.fakes.network.update(reachable: true, metered: false)
        h.fakes.network.update(reachable: true, metered: false)
        await h.until { $0.courses.freshness == .current }
        await h.fakes.network.waitForWatchers(0)
        #expect(h.snapshot.courses.loadError == nil)
        #expect(h.install.api.fetchCount == fetches + 1)
    }

    @Test func aTimeoutWatchesToo() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        await failing(h, .network(.timedOut))
        await h.fakes.network.waitForWatchers(1)
    }

    @Test func aServerErrorDoesNotWatch() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        await failing(h, .transport(503))
        #expect(h.fakes.network.subscriptionCount == 0)
        await failing(h, .malformedPayload)
        #expect(h.fakes.network.subscriptionCount == 0)
    }

    @Test func aRetryThatFailsAgainWatchesAgainAndAConfirmedListEndsTheWatch() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        await failing(h, .network(.offline))
        await h.fakes.network.waitForWatchers(1)
        let fetches = h.install.api.fetchCount
        h.fakes.network.update(reachable: true, metered: false)
        await h.until { _ in h.install.api.fetchCount > fetches }
        await h.until { !$0.courses.isLoading }
        await h.fakes.network.waitForWatchers(1)
        #expect(h.fakes.network.subscriptionCount == 2, "one watch per failure episode")
        h.install.api.answer(RunHarness.token, .success([remoteCourse(1, "Analisi")]))
        h.fakes.network.update(reachable: true, metered: false)
        await h.until { $0.courses.freshness == .current }
        await h.fakes.network.waitForWatchers(0)
    }

    @Test func offlineChangesAreNotAReturnAndSignOutEndsTheWatch() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        await failing(h, .network(.offline))
        await h.fakes.network.waitForWatchers(1)
        h.fakes.network.update(reachable: false, metered: false)
        let fetches = h.install.api.fetchCount
        await h.run(.signOut)
        await h.fakes.network.waitForWatchers(0)
        #expect(h.install.api.fetchCount == fetches, "going offline asked for nothing")
    }

    @Test func shuttingDownEndsTheWatch() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        await failing(h, .network(.offline))
        await h.fakes.network.waitForWatchers(1)
        h.engine.requestShutdown()
        await h.until { $0.isShutDown }
        await h.fakes.network.waitForWatchers(0)
    }
}
