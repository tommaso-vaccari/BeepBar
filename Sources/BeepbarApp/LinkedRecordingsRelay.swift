import BeepbarCore
import BeepbarEngine
import Combine
import Foundation

/// Hands a run's linked recordings to the controller, which does not exist yet when the engine's
/// platform is built.
@MainActor final class LinkedRecordingsRelay {
    weak var controller: WeBeepAuthenticationController?

    nonisolated init() {}

    nonisolated func deliver(_ links: [Int64: RemoteCourseLinks], accountEpoch: UInt64) async {
        // Worked out off the main actor.
        let lessons = WeBeepLinkedRecordings.lessons(byCourse: links)
        let complete = Set(links.filter { $0.value.isComplete }.keys)
        await adopt(lessons, completeCourses: complete, accountEpoch: accountEpoch)
    }

    private func adopt(_ lessons: [ManualWebexLesson], completeCourses: Set<Int64>, accountEpoch: UInt64) {
        controller?.adoptLinkedRecordings(lessons, completeCourses: completeCourses, accountEpoch: accountEpoch)
    }
}
