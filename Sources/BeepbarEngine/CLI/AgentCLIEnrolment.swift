import BeepbarCore
import Foundation

// Enrolment (#600, shared with #602). This file holds the only call to `enrolSelf` outside Core,
// and it is reached only through `confirmEnrolment`, which the app calls when the user confirms in
// its own dialog. Nothing in the command grammar confirms.

/// The one write BeepBar makes on Moodle. `WeBeepAPIClient` is the production one.
public protocol AgentCLIEnrolment: Sendable {
    func enrolSelf(courseID: Int64, instanceID: Int64, key: String?, token: String) async throws
}

extension WeBeepAPIClient: AgentCLIEnrolment {}

/// What a host that can show the confirmation dialog provides.
public struct AgentCLIEnrolmentHost: Sendable {
    public var api: @Sendable (MoodleSite) -> any AgentCLIEnrolment
    /// Returns at the deadline; throws when cancelled.
    public var sleep: @Sendable (Date) async throws -> Void
    /// A confirmation was asked or withdrawn: read `pendingEnrolment()` again.
    public var confirmationsChanged: @Sendable () -> Void
    /// Moodle confirmed an enrolment: the course list is out of date.
    public var enrolled: @Sendable () -> Void

    public init(
        api: @escaping @Sendable (MoodleSite) -> any AgentCLIEnrolment,
        sleep: @escaping @Sendable (Date) async throws -> Void,
        confirmationsChanged: @escaping @Sendable () -> Void,
        enrolled: @escaping @Sendable () -> Void
    ) {
        self.api = api
        self.sleep = sleep
        self.confirmationsChanged = confirmationsChanged
        self.enrolled = enrolled
    }
}

/// What the app's dialog shows. Every string is text written by someone else.
public struct AgentCLIPendingEnrolment: Sendable, Equatable {
    public let id: UUID
    public let courseID: Int64
    public let courseName: String
    public let teachers: [String]
    public let keyRequired: Bool
    public let expiresAt: Date
}

public enum AgentCLIEnrolmentState: Sendable, Equatable {
    case awaitingConfirmation
    /// Confirmed and on its way to Moodle.
    case enrolling
    case enrolled
    case denied
    case expired
    /// The account, the site or the switch changed, and nothing was sent.
    case cancelled
    /// The reason is a code of the schema (`wrong_key`, `full`, `outcome_unknown`, ...).
    case failed(String)

    var name: String {
        switch self {
        case .awaitingConfirmation: "awaiting_confirmation"
        case .enrolling: "enrolling"
        case .enrolled: "enrolled"
        case .denied: "denied"
        case .expired: "expired"
        case .cancelled: "cancelled"
        case .failed: "failed"
        }
    }

    var error: String? {
        switch self {
        case .denied: "confirmation_denied"
        case .expired: "confirmation_expired"
        case .failed(let reason): reason
        case .awaitingConfirmation, .enrolling, .enrolled, .cancelled: nil
        }
    }

    var isSettled: Bool { self != .awaitingConfirmation && self != .enrolling }

    var exitCode: Int32 {
        switch self {
        case .awaitingConfirmation, .enrolling, .enrolled: 0
        case .denied, .expired, .cancelled: 4
        case .failed: 1
        }
    }
}

extension AgentCLI {
    /// A dialog left unanswered this long expires.
    static let confirmationLifetime: TimeInterval = 600
    static let maximumConfirmationsPerHour = 10
    static let keptEnrolments = 32

    struct Enrolment {
        let request: AgentCLIPendingEnrolment
        let instanceID: Int64
        let siteID: String
        let accountEpoch: UInt64
        var state: AgentCLIEnrolmentState = .awaitingConfirmation
        var expiry: Task<Void, Never>?
        var waiting: [CheckedContinuation<Void, Never>] = []

        var fields: [String: Any] {
            var fields: [String: Any] = [
                "operationId": request.id.uuidString, "kind": "enrolment", "courseId": String(request.courseID), "state": state.name,
            ]
            fields["error"] = state.error
            return fields
        }
    }

    // MARK: Command

    func enrol(_ id: Int64, dryRun: Bool, in session: Session) async throws -> AgentCLIResponse {
        if try await enrolledCourses(in: session).value.contains(where: { $0.id == id }) {
            return .success(["courseId": String(id), "state": "enrolled", "changed": false])
        }
        expireDue()
        if !dryRun, let pending = try pendingAnswer(for: id) { return pending }
        let course = try await discoveredCourse(id, in: session).value
        let methods = try await enrolmentDetails(id, in: session).value
        // Approval by the teacher and other methods go through the site's own page (#602).
        guard let method = methods.first(where: { $0.method.type == "self" && $0.method.availability == .available }),
              let keyRequired = method.keyRequired else { throw AgentCLIError.enrolmentUnavailable }
        try requireCurrent(session)
        if dryRun {
            return .success([
                "dryRun": true, "courseId": String(id), "method": "self", "keyRequired": keyRequired, "confirmationRequired": true,
            ])
        }
        // No suspension from here on: one dialog at a time.
        guard !isShutDown else { throw AgentCLIError.cancelled }
        if let pending = try pendingAnswer(for: id) { return pending }
        guard let host = dependencies.enrolmentHost else { throw AgentCLIError.enrolmentUnavailable }
        let now = dependencies.now()
        confirmationsAsked.removeAll { $0 <= now.addingTimeInterval(-3_600) || $0 > now }
        if confirmationsAsked.count >= Self.maximumConfirmationsPerHour {
            let wait = confirmationsAsked[0].addingTimeInterval(3_600).timeIntervalSince(now)
            throw AgentCLIError.rateLimited(retryAfter: max(1, Int(wait.rounded(.up))))
        }
        confirmationsAsked.append(now)
        let request = AgentCLIPendingEnrolment(
            id: UUID(), courseID: id, courseName: course.displayName, teachers: course.teachers, keyRequired: keyRequired,
            expiresAt: now.addingTimeInterval(Self.confirmationLifetime))
        var enrolment = Enrolment(
            request: request, instanceID: method.method.id, siteID: session.scope.siteID, accountEpoch: session.scope.accountEpoch)
        let sleep = host.sleep
        enrolment.expiry = Task {
            do { try await sleep(request.expiresAt) } catch { return }
            self.expireDue()
        }
        enrolments.append(enrolment)
        if enrolments.count > Self.keptEnrolments, let index = enrolments.firstIndex(where: { $0.state.isSettled }) {
            enrolments.remove(at: index)
        }
        host.confirmationsChanged()
        return .success(enrolment.fields)
    }

    /// The answer to an `enrol` while a dialog is open: the same operation for the same course,
    /// `busy` for another.
    private func pendingAnswer(for courseID: Int64) throws -> AgentCLIResponse? {
        guard let open = enrolments.first(where: { !$0.state.isSettled }) else { return nil }
        guard open.request.courseID == courseID else { throw AgentCLIError.busy }
        return .success(open.fields)
    }

    // MARK: Host

    /// The confirmation the app has to ask for now, if any. One that can no longer be sent is
    /// cancelled here, so its dialog closes.
    public func pendingEnrolment() -> AgentCLIPendingEnrolment? {
        expireDue()
        let context = dependencies.context()
        for enrolment in enrolments where enrolment.state == .awaitingConfirmation && !canSend(enrolment, in: context) {
            settle(enrolment.request.id, .cancelled)
        }
        return enrolments.first { $0.state == .awaitingConfirmation }?.request
    }

    private func canSend(_ enrolment: Enrolment, in context: AgentCLIContext) -> Bool {
        context.isAllowed && context.account == .connected && context.siteID == enrolment.siteID
            && context.accountEpoch == enrolment.accountEpoch
    }

    /// The user closed or refused the dialog.
    public func denyEnrolment(_ id: UUID) {
        expireDue()
        guard state(of: id) == .awaitingConfirmation else { return }
        settle(id, .denied)
    }

    /// The user confirmed this very enrolment in the app. Sends it once; `key` is used for this
    /// request and kept nowhere. Answers the state it ended in, `nil` for an unknown operation.
    @discardableResult
    public func confirmEnrolment(_ id: UUID, key: String?) async -> AgentCLIEnrolmentState? {
        expireDue()
        guard let index = enrolments.firstIndex(where: { $0.request.id == id }),
              enrolments[index].state == .awaitingConfirmation else { return state(of: id) }
        let enrolment = enrolments[index]
        guard let host = dependencies.enrolmentHost else { return settle(id, .cancelled) }
        // Before any suspension: a second confirmation finds it taken.
        enrolments[index].state = .enrolling
        enrolments[index].expiry?.cancel()

        await acquire()
        defer { release() }
        // Again after waiting for the turn: nothing is sent for an account that has gone.
        let context = dependencies.context()
        guard !isShutDown, canSend(enrolment, in: context), let token = try? dependencies.token() else {
            return conclude(enrolment, .cancelled)
        }
        do { try throttle.record(at: dependencies.now()) } catch {
            return conclude(enrolment, .failed(AgentCLIError(error).code))
        }
        let site = MoodleSite.site(id: enrolment.siteID)
        let courseID = enrolment.request.courseID
        let result: AgentCLIEnrolmentState
        do {
            try await host.api(site).enrolSelf(
                courseID: courseID, instanceID: enrolment.instanceID, key: key?.isEmpty == true ? nil : key, token: token)
            result = .enrolled
        } catch CourseDiscoveryError.outcomeUnknown {
            // Never sent again: the course list says whether it took effect.
            result = await isEnrolled(courseID, site: site, token: token) ? .enrolled : .failed("outcome_unknown")
        } catch {
            result = .failed(Self.reason(error))
        }
        // Also when unknown: the user may be in, so the course list is read again.
        if result == .enrolled || result == .failed("outcome_unknown") {
            cache[.enrolled] = nil
            host.enrolled()
        }
        return conclude(enrolment, result)
    }

    /// Ends a confirmed operation. One dropped with its account meanwhile is no longer reported to
    /// anyone, but what happened to it is still logged.
    private func conclude(_ enrolment: Enrolment, _ state: AgentCLIEnrolmentState) -> AgentCLIEnrolmentState {
        if settle(enrolment.request.id, state) == nil {
            log("enrolment", ids: [String(enrolment.request.courseID)], outcome: state.error ?? state.name)
        }
        return state
    }

    private func isEnrolled(_ courseID: Int64, site: MoodleSite, token: String) async -> Bool {
        let api = dependencies.moodle(site)
        guard let user = try? await api.validateToken(token).userID,
              let courses = try? await api.fetchCourses(userID: user, token: token) else { return false }
        return courses.contains { $0.id == courseID }
    }

    private static func reason(_ error: any Error) -> String {
        switch error as? CourseDiscoveryError {
        case .wrongKey?: "wrong_key"
        case .keyRequired?: "key_required"
        case .refused(.notYetOpen)?: "not_yet_open"
        case .refused(.closed)?: "closed"
        case .refused(.full)?: "full"
        case .refused?: "not_permitted"
        default: AgentCLIError(error).code
        }
    }

    // MARK: State

    private func state(of id: UUID) -> AgentCLIEnrolmentState? {
        enrolments.first { $0.request.id == id }?.state
    }

    /// Ends an operation, wakes whoever waits for it and tells the host its dialog is over.
    @discardableResult
    private func settle(_ id: UUID, _ state: AgentCLIEnrolmentState) -> AgentCLIEnrolmentState? {
        guard let index = enrolments.firstIndex(where: { $0.request.id == id }) else { return nil }
        enrolments[index].state = state
        enrolments[index].expiry?.cancel()
        enrolments[index].expiry = nil
        let waiting = enrolments[index].waiting
        enrolments[index].waiting = []
        log("enrolment", ids: [String(enrolments[index].request.courseID)], outcome: state.error ?? state.name)
        for continuation in waiting { continuation.resume() }
        dependencies.enrolmentHost?.confirmationsChanged()
        return state
    }

    func expireDue() {
        let now = dependencies.now()
        for enrolment in enrolments where enrolment.state == .awaitingConfirmation && enrolment.request.expiresAt <= now {
            settle(enrolment.request.id, .expired)
        }
    }

    /// The account or site changed: nothing asked for the old one stays. A confirmed one may already
    /// be on its way, so it is not called cancelled: `conclude` logs how it really ended.
    func dropEnrolments() {
        for enrolment in enrolments where enrolment.state == .awaitingConfirmation { settle(enrolment.request.id, .cancelled) }
        for enrolment in enrolments { for continuation in enrolment.waiting { continuation.resume() } }
        enrolments = []
    }
}
