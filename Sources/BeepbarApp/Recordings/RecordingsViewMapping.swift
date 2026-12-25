import BeepbarCore
import BeepbarEngine
import Foundation

// What the screens read, built from the engine's recordings snapshot (#488). The screens keep their own two
// types: a failed sign-in travels inside the access, and a listing says when its history could not be read.

extension RecordingsAccess {
    init(_ snapshot: RecordingsSnapshot) {
        self = switch snapshot.access {
        case .off: .off
        case .ready: .ready
        case .signingIn: .signingIn
        case .needsSignIn: .needsSignIn(snapshot.signInProblem)
        }
    }
}

extension RecordingsListing {
    init(_ listing: CourseRecordings) {
        self.init(recordings: listing.recordings, isLoading: listing.isLoading, problem: listing.problem,
                  updatedAt: listing.updatedAt, seenIDs: listing.seenIDs,
                  historyReadFailed: listing.problem == .historyUnavailable, isCached: listing.isCached)
    }
}
