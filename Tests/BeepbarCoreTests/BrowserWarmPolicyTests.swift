import Foundation
import Testing
@testable import BeepbarCore

struct BrowserWarmPolicyTests {
    private func context(enabled: Bool = true, ready: Bool = true, active: Bool = true, page: Bool = false,
                         lowPower: Bool = false, network: NetworkPathConditions? = .unrestricted,
                         sinceFailure: TimeInterval? = nil) -> BrowserWarmPolicy.Context {
        .init(isEnabled: enabled, isReady: ready, appIsActive: active, pageIsVisible: page, lowPowerMode: lowPower,
              network: network, secondsSinceFailure: sinceFailure)
    }

    @Test func anOrdinaryContextWarmsOnEverySignal() {
        for signal in BrowserWarmSignal.allCases {
            #expect(BrowserWarmPolicy.decision(signal: signal, context: context()) == .warm)
        }
    }

    @Test func eachBlockerSkipsWithItsReason() {
        #expect(BrowserWarmPolicy.decision(signal: .appActivated, context: context(enabled: false)) == .skip(.recordingsOff))
        #expect(BrowserWarmPolicy.decision(signal: .appActivated, context: context(ready: false)) == .skip(.notReady))
        #expect(BrowserWarmPolicy.decision(signal: .appActivated, context: context(lowPower: true)) == .skip(.lowPowerMode))
        #expect(BrowserWarmPolicy.decision(signal: .appActivated, context: context(network: .hotspot)) == .skip(.expensiveNetwork))
        #expect(BrowserWarmPolicy.decision(signal: .appActivated, context: context(network: .lowDataMode)) == .skip(.constrainedNetwork))
        #expect(BrowserWarmPolicy.decision(signal: .appActivated, context: context(network: .offline)) == .skip(.offline))
        #expect(BrowserWarmPolicy.decision(signal: .appActivated, context: context(network: nil)) == .warm)
    }

    @Test func aWakeNeedsTheAppInUse() {
        #expect(BrowserWarmPolicy.decision(signal: .wake, context: context(active: false, page: false)) == .skip(.wakeWhileUnused))
        #expect(BrowserWarmPolicy.decision(signal: .wake, context: context(active: true)) == .warm)
        #expect(BrowserWarmPolicy.decision(signal: .wake, context: context(active: false, page: true)) == .warm)
        #expect(BrowserWarmPolicy.decision(signal: .menuOpened, context: context(active: false)) == .warm)
    }

    @Test func aFailurePausesWarmingForTheCooldown() {
        let cooldown = BrowserWarmPolicy.failureCooldown
        #expect(BrowserWarmPolicy.decision(signal: .menuOpened, context: context(sinceFailure: 0)) == .skip(.coolingDown))
        #expect(BrowserWarmPolicy.decision(signal: .menuOpened, context: context(sinceFailure: cooldown - 1)) == .skip(.coolingDown))
        #expect(BrowserWarmPolicy.decision(signal: .menuOpened, context: context(sinceFailure: cooldown)) == .warm)
        // A clock that went backwards must not pause warming for good.
        #expect(BrowserWarmPolicy.decision(signal: .menuOpened, context: context(sinceFailure: -10)) == .warm)
    }

    @Test func theRemainingWindowShrinksAndNeverGoesNegative() {
        #expect(BrowserWarmPolicy.remaining(idleWindow: 720, elapsed: 0) == 720)
        #expect(BrowserWarmPolicy.remaining(idleWindow: 720, elapsed: 300) == 420)
        #expect(BrowserWarmPolicy.remaining(idleWindow: 720, elapsed: 900) == 0)
        #expect(BrowserWarmPolicy.remaining(idleWindow: 720, elapsed: -5) == 0)
    }

    @Test func aStoppedWarmUpStaysStoppedWhateverTheTime() {
        var stopped = context(sinceFailure: 100_000)
        stopped.stoppedUntilSignIn = true
        #expect(BrowserWarmPolicy.decision(signal: .appActivated, context: stopped) == .skip(.needsUser))
    }
}
