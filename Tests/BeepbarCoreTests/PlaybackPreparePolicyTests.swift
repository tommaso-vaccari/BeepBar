import Foundation
import Testing
@testable import BeepbarCore

struct PlaybackPreparePolicyTests {
    private func context(enabled: Bool = true, ready: Bool = true, lowPower: Bool = false,
                         network: NetworkPathConditions? = .unrestricted, stopped: Bool = false,
                         sinceLast: TimeInterval? = nil, heldAge: TimeInterval? = nil,
                         playing: Bool = false, identity: Bool = true) -> PlaybackPreparePolicy.Context {
        .init(gate: .init(isEnabled: enabled, isReady: ready, appIsActive: true, pageIsVisible: true, lowPowerMode: lowPower,
                          network: network, secondsSinceFailure: nil, stoppedUntilSignIn: stopped),
              secondsSinceLastPrepare: sinceLast, heldAgeOfSame: heldAge, isPlaying: playing, hasIdentity: identity)
    }

    @Test func anOrdinaryIntentPrepares() {
        for intent in PlaybackIntent.allCases {
            #expect(PlaybackPreparePolicy.decision(intent: intent, context: context()) == .prepare)
        }
    }

    @Test func theWarmUpGateApplies() {
        let skip = { (c: PlaybackPreparePolicy.Context) in PlaybackPreparePolicy.decision(intent: .hover, context: c) }
        #expect(skip(context(enabled: false)) == .skip(.gate(.recordingsOff)))
        #expect(skip(context(ready: false)) == .skip(.gate(.notReady)))
        #expect(skip(context(stopped: true)) == .skip(.gate(.needsUser)))
        #expect(skip(context(lowPower: true)) == .skip(.gate(.lowPowerMode)))
        #expect(skip(context(network: .hotspot)) == .skip(.gate(.expensiveNetwork)))
        #expect(skip(context(network: .lowDataMode)) == .skip(.gate(.constrainedNetwork)))
        #expect(skip(context(network: .offline)) == .skip(.gate(.offline)))
        #expect(skip(context(identity: false)) == .skip(.noIdentity))
    }

    @Test func aHoverIsRateLimitedButTheLecturePageIsNot() {
        #expect(PlaybackPreparePolicy.decision(intent: .hover, context: context(sinceLast: 1)) == .skip(.rateLimited))
        #expect(PlaybackPreparePolicy.decision(intent: .hover, context: context(sinceLast: PlaybackPreparePolicy.defaultMinimumInterval)) == .prepare)
        #expect(PlaybackPreparePolicy.decision(intent: .lecturePage, context: context(sinceLast: 1)) == .prepare)
        #expect(PlaybackPreparePolicy.decision(intent: .hover, context: context(sinceLast: 1), minimumInterval: 0.5) == .prepare)
    }

    @Test func aFreshPreparationOfTheSameLectureIsKeptAndAnOldOneIsRedone() {
        #expect(PlaybackPreparePolicy.decision(intent: .hover, context: context(heldAge: 10)) == .skip(.alreadyPrepared))
        #expect(PlaybackPreparePolicy.decision(intent: .lecturePage, context: context(heldAge: 10)) == .skip(.alreadyPrepared))
        #expect(PlaybackPreparePolicy.decision(intent: .hover, context: context(heldAge: PlaybackPreparePolicy.defaultTimeToLive)) == .prepare)
        #expect(PlaybackPreparePolicy.decision(intent: .hover, context: context(heldAge: 50), timeToLive: 30) == .prepare)
    }

    @Test func theLectureInThePlayerIsNotPrepared() {
        #expect(PlaybackPreparePolicy.decision(intent: .lecturePage, context: context(playing: true)) == .skip(.alreadyPlaying))
    }

    @Test func theEarlyDecisionReadsNoNetwork() {
        #expect(PlaybackPreparePolicy.earlyDecision(intent: .hover, context: context(network: .hotspot)) == .prepare)
    }

    @Test func aPlayFindsHitMissOrStale() {
        let ttl = PlaybackPreparePolicy.defaultTimeToLive
        func status(heldOwner: Int? = 1, heldIdentity: String? = "a", age: TimeInterval? = 5, owner: Int? = 1, identity: String = "a") -> PreparedPlayStatus {
            PlaybackPreparePolicy.status(heldOwner: heldOwner, heldIdentity: heldIdentity, age: age, owner: owner, identity: identity)
        }
        #expect(status() == .hit)
        #expect(status(heldIdentity: nil, age: nil) == .miss)
        #expect(status(identity: "b") == .miss, "another lecture's preparation is not this one's")
        #expect(status(age: ttl) == .stale)
        #expect(status(heldOwner: 2) == .stale, "another account's")
        #expect(status(owner: nil) == .stale)
        #expect(status(age: -1) == .stale)
    }
}

struct PlaybackTimelineDetailTests {
    private final class Clock: @unchecked Sendable {
        var nanos: UInt64 = 1_000
        func advance(milliseconds: Double) { nanos += UInt64(milliseconds * 1_000_000) }
    }

    @Test func aPlayReportsItsFinerMarksAndPreparedStatus() {
        let clock = Clock()
        let timeline = PlaybackTimeline(clock: { clock.nanos })
        timeline.begin()
        clock.advance(milliseconds: 10); timeline.mark(.browserOpen)
        clock.advance(milliseconds: 100); timeline.detail("link")
        clock.advance(milliseconds: 200); timeline.detail("loader")
        timeline.detail("loader")
        clock.advance(milliseconds: 300); timeline.detail("api")
        timeline.notePrepared("miss")
        clock.advance(milliseconds: 5); timeline.mark(.streamLookup)
        clock.advance(milliseconds: 20); timeline.mark(.playerReady)
        clock.advance(milliseconds: 10)
        let done = timeline.mark(.firstFrame)
        let line = PlaybackTimeline.summary(done ?? [], extras: timeline.lastFinishedExtras())
        #expect(line == "play: timing browserOpen=10ms streamLookup=605ms playerReady=20ms firstFrame=10ms total=645ms link=100ms loader=200ms api=300ms prepared=miss")
    }

    @Test func marksWithNoPlayAreIgnoredAndANewPlayStartsClean() {
        let clock = Clock()
        let timeline = PlaybackTimeline(clock: { clock.nanos })
        timeline.detail("link"); timeline.notePrepared("hit")
        #expect(timeline.extras().isEmpty)
        timeline.begin(); timeline.detail("link"); timeline.notePrepared("hit")
        timeline.begin()
        #expect(timeline.extras().isEmpty)
    }
}
