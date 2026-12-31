import BeepbarCore
import Foundation
import Testing

struct RecmanSessionAgeTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    @Test func aSessionEndsTenDaysAfterTheSignIn() {
        #expect(RecmanSessionAge.expiration(signedInAt: now - day, now: now) == now + 9 * day)
        #expect(RecmanSessionAge.expiration(signedInAt: now - 11 * day, now: now) == now - day)
    }

    @Test func aDateAheadOfTheClockHasExpired() {
        #expect(RecmanSessionAge.expiration(signedInAt: now + day, now: now) == now)
    }

    /// #918 A10-F02: renewed cookies keep the date, whatever it says.
    @Test(arguments: [-11.0, -1, 1])
    func savingWithoutASignInKeepsThePreviousDate(days: Double) {
        let previous = now + days * day
        #expect(RecmanSessionAge.signInDate(previous: previous, newSignIn: false, now: now) == previous)
    }

    @Test func aSignInOrAFirstSaveStartsNow() {
        #expect(RecmanSessionAge.signInDate(previous: now - 11 * day, newSignIn: true, now: now) == now)
        #expect(RecmanSessionAge.signInDate(previous: nil, newSignIn: false, now: now) == now)
    }
}
