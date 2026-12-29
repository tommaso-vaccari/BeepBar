import BeepbarCore
import Testing
@testable import BeepbarApp
@testable import BeepbarEngine
import enum BeepbarApp.RecordingsAccess

struct RecordingsViewMappingTests {
    @Test func theAccessCarriesWhyTheSignInFailed() {
        var snapshot = RecordingsSnapshot()
        #expect(RecordingsAccess(snapshot) == .off)
        snapshot.access = .needsSignIn
        snapshot.signInProblem = .unavailable
        #expect(RecordingsAccess(snapshot) == .needsSignIn(.unavailable))
    }

    @Test func aListingSaysWhenItsHistoryCouldNotBeRead() {
        var listing = CourseRecordings()
        listing.recordings = []
        listing.isCached = true
        #expect(RecordingsListing(listing) == RecordingsListing(recordings: [], isCached: true))
        listing.problem = .historyUnavailable
        #expect(RecordingsListing(listing).historyReadFailed)
    }
}
