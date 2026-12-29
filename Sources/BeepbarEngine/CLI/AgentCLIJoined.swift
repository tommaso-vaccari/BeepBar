import BeepbarCore
import Foundation

// `courses joined` (#602): the courses the user was enrolled in through the CLI, kept so they can be
// found again and left on the site. Ids and dates only, per site and user.

extension AgentCLI {
    static let joinedSettingsKey = EngineSettings.Key.prefix + "agent-joined.v1"
    /// Over every account; the oldest go first.
    static let joinedCapacity = 200

    struct JoinedCourse: Codable, Equatable {
        var siteID: String
        var userID: Int
        var courseID: Int64
        var joinedAt: Date
    }

    private func storedJoined() -> [JoinedCourse] {
        dependencies.loadJoined().flatMap { try? JSONDecoder().decode([JoinedCourse].self, from: $0) } ?? []
    }

    /// Written even if the account has changed meanwhile: it is filed under the one that enrolled.
    func recordJoined(_ enrolment: Enrolment) {
        let entry = JoinedCourse(
            siteID: enrolment.request.siteID, userID: enrolment.userID, courseID: enrolment.request.courseID, joinedAt: dependencies.now())
        var joined = storedJoined().filter {
            ($0.siteID, $0.userID, $0.courseID) != (entry.siteID, entry.userID, entry.courseID)
        }
        joined.append(entry)
        if let data = try? JSONEncoder().encode(Array(joined.suffix(Self.joinedCapacity))) { dependencies.saveJoined(data) }
    }

    /// Newest first. `enrolled` is false for a course the user has left since.
    func joinedCourses(in session: Session) async throws -> AgentCLIResponse {
        let userID = try await userID(in: session)
        let courses = try await enrolledCourses(in: session).value
        let names = Dictionary(courses.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        try requireCurrent(session)
        settlePendingPages(with: Set(names.keys))
        let items: [[String: Any]] = storedJoined()
            .filter { $0.siteID == session.scope.siteID && $0.userID == userID }
            .reversed()
            .map {
                var fields: [String: Any] = [
                    "courseId": String($0.courseID), "joinedAt": Self.text($0.joinedAt), "enrolled": names[$0.courseID] != nil,
                    "url": Self.page("course/view.php", "id", $0.courseID, siteID: $0.siteID).absoluteString,
                ]
                fields["name"] = names[$0.courseID].map(Self.displayName)
                return fields
            }
        return .success(["items": items, "total": items.count, "nextOffset": NSNull()])
    }
}
