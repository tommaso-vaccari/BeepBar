import Foundation
import Testing
@testable import BeepbarCore

struct RecordingsProblemTests {
    @Test func everyFailureHasAMessage() {
        #expect(RecordingsProblem(RecmanBrowserError.needsSignIn) == .unrecognized)
        #expect(RecordingsProblem(CocoaError(.fileReadUnknown)) == .unrecognized)
        #expect(RecordingsProblem(RecmanBrowserError.incomplete) == .incomplete)
        for problem in [RecordingsProblem.unavailable, .unrecognized, .incomplete, .yearUnavailable, .playbackUnavailable, .historyUnavailable] {
            #expect(!problem.message.italian.isEmpty && !problem.message.english.isEmpty)
        }
    }
}
