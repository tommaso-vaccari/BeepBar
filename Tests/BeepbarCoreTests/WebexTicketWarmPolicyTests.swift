import Foundation
import Testing
@testable import BeepbarCore

struct WebexTicketWarmPolicyTests {
    typealias Policy = WebexTicketWarmPolicy

    @Test func aRecentlyConfirmedTicketIsFreshEvenWithoutEmail() {
        #expect(Policy.decision(confirmedAge: 60, secondsSinceFailure: nil, hasEmail: false) == .fresh)
    }

    @Test func anUnseenOrOldTicketIsRenewed() {
        #expect(Policy.decision(confirmedAge: nil, secondsSinceFailure: nil, hasEmail: true) == .renew)
        #expect(Policy.decision(confirmedAge: Policy.freshWindow, secondsSinceFailure: nil, hasEmail: true) == .renew)
        #expect(Policy.decision(confirmedAge: -5, secondsSinceFailure: nil, hasEmail: true) == .renew)
    }

    @Test func noEmailNeverRenews() {
        #expect(Policy.decision(confirmedAge: nil, secondsSinceFailure: nil, hasEmail: false) == .skip(.noEmail))
    }

    @Test func aFailureBacksOffUntilTheCooldownEnds() {
        #expect(Policy.decision(confirmedAge: nil, secondsSinceFailure: 30, hasEmail: true) == .skip(.coolingDown))
        #expect(Policy.decision(confirmedAge: nil, secondsSinceFailure: Policy.failureCooldown, hasEmail: true) == .renew)
    }
}
