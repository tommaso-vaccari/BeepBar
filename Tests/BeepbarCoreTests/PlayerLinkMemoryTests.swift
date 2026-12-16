import Foundation
import Testing
@testable import BeepbarCore

struct PlayerLinkMemoryTests {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let link = URL(string: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=a")!

    @Test func aStoredLinkIsFoundUntilItExpires() {
        var memory = PlayerLinkMemory(capacity: 4, timeToLive: 100)
        memory.store(link, owner: 1, identity: "2026:058167:a", now: t0)
        #expect(memory.link(owner: 1, identity: "2026:058167:a", now: t0.addingTimeInterval(99)) == link)
        #expect(memory.link(owner: 1, identity: "2026:058167:a", now: t0.addingTimeInterval(100)) == nil)
    }

    @Test func aLinkIsScopedToAccountAndRecording() {
        var memory = PlayerLinkMemory(capacity: 4)
        memory.store(link, owner: 1, identity: "2026:058167:a", now: t0)
        #expect(memory.link(owner: 2, identity: "2026:058167:a", now: t0) == nil, "another account saw the link")
        #expect(memory.link(owner: 1, identity: "2025:058167:a", now: t0) == nil, "another year saw the link")
        #expect(memory.link(owner: 1, identity: "2026:099999:a", now: t0) == nil, "another course saw the link")
    }

    @Test func aClockGoingBackwardsDistrustsTheLink() {
        var memory = PlayerLinkMemory(capacity: 4)
        memory.store(link, owner: 1, identity: "x", now: t0)
        #expect(memory.link(owner: 1, identity: "x", now: t0.addingTimeInterval(-1)) == nil)
    }

    @Test func discardAndResetForgetLinks() {
        var memory = PlayerLinkMemory(capacity: 4)
        memory.store(link, owner: 1, identity: "x", now: t0)
        memory.store(link, owner: 1, identity: "y", now: t0)
        memory.discard(owner: 1, identity: "x")
        #expect(memory.link(owner: 1, identity: "x", now: t0) == nil)
        #expect(memory.link(owner: 1, identity: "y", now: t0) == link)
        memory.removeAll()
        #expect(memory.count == 0)
    }

    @Test func theMemoryIsBounded() {
        var memory = PlayerLinkMemory(capacity: 2)
        for id in ["a", "b", "c"] { memory.store(link, owner: 1, identity: id, now: t0) }
        #expect(memory.count == 2)
        #expect(memory.link(owner: 1, identity: "a", now: t0) == nil, "the oldest link outlived the bound")
    }
}

struct PlaybackTimelineTests {
    /// A clock the test advances by hand: no waiting.
    private final class Clock: @unchecked Sendable {
        var nanos: UInt64 = 1_000
        func advance(milliseconds: Double) { nanos += UInt64(milliseconds * 1_000_000) }
    }

    @Test func aPlayReportsEachPhaseOnceAndTheTotal() {
        let clock = Clock()
        let timeline = PlaybackTimeline(clock: { clock.nanos })
        timeline.begin()
        clock.advance(milliseconds: 10); #expect(timeline.mark(.browserOpen) == nil)
        clock.advance(milliseconds: 300); #expect(timeline.mark(.streamLookup) == nil)
        clock.advance(milliseconds: 200); #expect(timeline.mark(.playerReady) == nil)
        clock.advance(milliseconds: 50)
        let done = timeline.mark(.firstFrame)
        #expect(done?.map(\.phase) == [.browserOpen, .streamLookup, .playerReady, .firstFrame])
        #expect(done?.map { Int($0.milliseconds.rounded()) } == [10, 300, 200, 50])
        #expect(PlaybackTimeline.summary(done ?? []) == "play: timing browserOpen=10ms streamLookup=300ms playerReady=200ms firstFrame=50ms total=560ms")
        #expect(timeline.mark(.firstFrame) == nil, "a finished Play reported twice")
    }

    @Test func marksOutOfOrderOrWithoutAPlayAreIgnored() {
        let clock = Clock()
        let timeline = PlaybackTimeline(clock: { clock.nanos })
        #expect(timeline.mark(.playerReady) == nil)
        timeline.begin()
        // A recovery's ready item must not report a Play whose lookup never finished.
        #expect(timeline.mark(.firstFrame) == nil)
        clock.advance(milliseconds: 5)
        timeline.mark(.browserOpen)
        #expect(timeline.mark(.firstFrame) == nil)
    }

    @Test func aNewPlayReplacesTheOneInFlight() {
        let clock = Clock()
        let timeline = PlaybackTimeline(clock: { clock.nanos })
        timeline.begin()
        clock.advance(milliseconds: 900); timeline.mark(.browserOpen)
        timeline.begin()
        clock.advance(milliseconds: 20); timeline.mark(.browserOpen)
        timeline.mark(.streamLookup); timeline.mark(.playerReady)
        let done = timeline.mark(.firstFrame)
        #expect(done?.first.map { Int($0.milliseconds.rounded()) } == 20, "the replaced Play's time leaked in")
    }

    /// A Play that failed, or a window that closed, drops the timeline: nothing is reported, and
    /// the recovery that follows (its own stream, ready item and first frame) cannot complete it.
    @Test func aCancelledPlayReportsNothingEvenWhenARecoveryPlays() {
        let clock = Clock()
        let timeline = PlaybackTimeline(clock: { clock.nanos })
        timeline.begin()
        clock.advance(milliseconds: 10); timeline.mark(.browserOpen)
        clock.advance(milliseconds: 10); timeline.mark(.streamLookup)
        timeline.cancel()
        clock.advance(milliseconds: 5_000)
        #expect(timeline.mark(.playerReady) == nil)
        #expect(timeline.mark(.firstFrame) == nil)
        // The next Play starts clean: nothing of the cancelled one is in its total.
        timeline.begin()
        clock.advance(milliseconds: 7); timeline.mark(.browserOpen)
        timeline.mark(.streamLookup); timeline.mark(.playerReady)
        let done = timeline.mark(.firstFrame)
        #expect(PlaybackTimeline.summary(done ?? []) == "play: timing browserOpen=7ms streamLookup=0ms playerReady=0ms firstFrame=0ms total=7ms")
    }
}
