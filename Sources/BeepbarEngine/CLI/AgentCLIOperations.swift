import BeepbarCore
import Foundation

// `operations`: the downloads and enrolments of this run of the app.

extension AgentCLI {
    func operationReport(id: UUID?, wait: Bool) async throws -> AgentCLIResponse {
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
        if let enrolment = enrolments.first(where: { $0.request.id == id }) {
            return .success(enrolment.fields, exitCode: enrolment.state.exitCode)
        }
        guard let operation = operations.first(where: { $0.id == id }) else { throw AgentCLIError.notFound }
        return .success(operation.fields, exitCode: operation.exitCode)
    }
}
