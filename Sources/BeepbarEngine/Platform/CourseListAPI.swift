import BeepbarCore
import Foundation

/// What the courses slice asks of Moodle: the same two calls the controller makes (`validateToken`
/// to learn the user id, `fetchCourses`). `WeBeepAPIClient` is the production one; tests pass a
/// fake. One per site, like the account validator.
public protocol CourseListAPI: AccountValidator {
    func fetchCourses(userID: Int, token: String) async throws -> [RemoteCourseSummary]
}

extension WeBeepAPIClient: CourseListAPI {}
