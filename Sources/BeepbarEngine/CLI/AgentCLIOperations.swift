import BeepbarCore
import Foundation

// `operations`: the downloads and enrolments of this run of the app.

extension AgentCLI {
    func operationReport(id: UUID?, wait: Bool, in session: Session) async throws -> AgentCLIResponse {
        expireDue()
        guard let id else {
            let items = enrolments.reversed().map(\.fields) + operations.reversed().map(\.summary)
            return .success(["items": items, "total": items.count, "nextOffset": NSNull()])
        }
        if wait {
            await operations.first(where: { $0.id == id })?.task?.value
            // Ends at the latest when the dialog expires.
            if let index = enrolments.firstIndex(where: { $0.request.id == id }), !enrolments[index].state.isSettled {
                await withCheckedContinuation { enrolments[index].waiting.append($0) }
            }
        }
        // Only the course list says whether the user finished on the site's page.
        if enrolments.contains(where: { $0.request.id == id && $0.state == .pendingApproval }) {
            let courses = try await enrolledCourses(in: session, refresh: true).value
            settlePendingPages(with: Set(courses.map(\.id)))
        }
        if let enrolment = enrolments.first(where: { $0.request.id == id }) {
            return .success(enrolment.fields, exitCode: enrolment.state.exitCode)
        }
        guard let operation = operations.first(where: { $0.id == id }) else { throw AgentCLIError.notFound }
        return .success(operation.fields, exitCode: operation.exitCode)
    }
}
