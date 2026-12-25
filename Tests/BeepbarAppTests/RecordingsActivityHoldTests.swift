import Foundation
import os
import Testing
@testable import BeepbarApp

/// What the scheduler's callback does with the recordings refresh that follows its run (#187, #188). That a
/// manual sync keeps its refresh (RB-001) is the engine's, behind `cancel`.
@MainActor struct RecordingsActivityHoldTests {
    private let cancels = OSAllocatedUnfairLock(initialState: 0)

    private func hold(drop: Bool = false, isRefreshing: Bool = true, atMost: Duration = .seconds(60),
                      finished: @escaping @MainActor @Sendable () async -> Void) async {
        await SyncRuns.holdForRecordings(drop: drop, isRefreshing: isRefreshing, atMost: atMost,
                                         cancel: { [cancels] in cancels.withLock { $0 += 1 } }, finished: finished)
    }

    @Test func aDroppedRefreshIsCancelledAndNotWaitedFor() async {
        var waited = false
        await hold(drop: true) { waited = true }
        #expect(cancels.withLock { $0 } == 1 && !waited)
    }

    @Test func theCallbackWaitsForTheRefreshAndOnlyThen() async {
        var waited = 0
        await hold { waited += 1 }
        await hold(isRefreshing: false) { waited += 1 }
        #expect(waited == 1 && cancels.withLock { $0 } == 0)
    }

    @Test func theHoldIsBounded() async {
        let (blocked, release) = AsyncStream<Void>.makeStream()
        await hold(atMost: .milliseconds(1)) { for await _ in blocked {} }
        release.finish()
        #expect(cancels.withLock { $0 } == 0)
    }

    @Test func droppingTheScheduleDuringTheWaitCancels() async {
        let (blocked, release) = AsyncStream<Void>.makeStream()
        let (started, entered) = AsyncStream<Void>.makeStream()
        let callback = Task { [cancels] in
            await SyncRuns.holdForRecordings(drop: false, isRefreshing: true, atMost: .seconds(60),
                                             cancel: { cancels.withLock { $0 += 1 }; release.finish() },
                                             finished: { entered.finish(); for await _ in blocked {} })
        }
        for await _ in started {}
        callback.cancel()
        await callback.value
        #expect(cancels.withLock { $0 } == 1)
    }
}
