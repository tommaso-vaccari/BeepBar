import BeepbarCore
import Foundation

// Enrolment (#600, #602). This file holds the only call to `enrolSelf` outside Core, and it is
// reached only through `confirmEnrolment`, which the app calls when the user confirms in its own
// dialog. Nothing in the command grammar confirms. Where BeepBar cannot enrol by itself (approval by
// a teacher, another method) the same confirmation opens the site's page, and the user clicks there.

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
    /// Shows a page of the site to the user; `false` if it could not be opened.
    public var openPage: @Sendable (URL) async -> Bool
    /// Whether the user can be asked now: the shell of the C ABI may come later, or go.
    public var isAvailable: @Sendable () -> Bool

    public init(
        api: @escaping @Sendable (MoodleSite) -> any AgentCLIEnrolment,
        sleep: @escaping @Sendable (Date) async throws -> Void,
        confirmationsChanged: @escaping @Sendable () -> Void,
        enrolled: @escaping @Sendable () -> Void,
        openPage: @escaping @Sendable (URL) async -> Bool = { _ in false },
        isAvailable: @escaping @Sendable () -> Bool = { true }
    ) {
        self.api = api
        self.sleep = sleep
        self.confirmationsChanged = confirmationsChanged
        self.enrolled = enrolled
        self.openPage = openPage
        self.isAvailable = isAvailable
    }
}

/// What the app's dialog shows. Every string is text written by someone else.
public struct AgentCLIPendingEnrolment: Sendable, Equatable {
    public let id: UUID
    public let siteID: String
    public let courseID: Int64
    public let courseName: String
    public let teachers: [String]
    public let keyRequired: Bool
    /// Confirming only opens the site's enrolment page: nothing is sent, and no key is asked.
    public let onSite: Bool
    public let expiresAt: Date
}

public enum AgentCLIEnrolmentState: Sendable, Equatable {
    case awaitingConfirmation
    /// Confirmed and on its way to Moodle.
    case enrolling
    case enrolled
    /// The user confirmed, and the site's page was opened for them to finish there.
    case pendingApproval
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
        case .pendingApproval: "pending_approval"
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
        case .awaitingConfirmation, .enrolling, .enrolled, .pendingApproval, .cancelled: nil
        }
    }

    var isSettled: Bool { self != .awaitingConfirmation && self != .enrolling }

    var exitCode: Int32 {
        switch self {
        case .awaitingConfirmation, .enrolling, .enrolled, .pendingApproval: 0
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
    /// Enrolment methods nobody enrols in by themselves: the site's page offers the user nothing.
    static let automaticMethods: Set<String> = [
        "self", "guest", "manual", "cohort", "meta", "database", "flatfile", "ldap", "imsenterprise", "category", "lti", "mnet",
    ]

    struct Enrolment {
        let request: AgentCLIPendingEnrolment
        /// `nil` when the user finishes on the site.
        let instanceID: Int64?
        let userID: Int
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
            settlePendingPages(with: [id])
            return .success(["courseId": String(id), "state": "enrolled", "changed": false])
        }
        expireDue()
        if !dryRun, let pending = try pendingAnswer(for: id) { return pending }
        let course = try await discoveredCourse(id, in: session).value
        let methods: [EnrolmentDetail]
        // A site that does not offer the call still has its own page.
        do { methods = try await enrolmentDetails(id, in: session).value }
        catch CourseDiscoveryError.refused { methods = [] }
        catch WeBeepAPIError.missingRequiredFunction { methods = [] }
        let direct = methods.first {
            $0.method.type == "self" && $0.method.availability == .available && $0.keyRequired != nil
        }
        let onSite = direct == nil && Self.needsSitePage(course, methods)
        guard direct != nil || onSite else { throw AgentCLIError.enrolmentUnavailable }
        let keyRequired = direct?.keyRequired ?? false
        let userID = try await userID(in: session)
        try requireCurrent(session)
        if dryRun {
            return .success([
                "dryRun": true, "courseId": String(id), "method": onSite ? "site_page" : "self", "keyRequired": keyRequired,
                "confirmationRequired": true,
            ])
        }
        // No suspension from here on: one dialog at a time.
        guard !isShutDown else { throw AgentCLIError.cancelled }
        if let pending = try pendingAnswer(for: id) { return pending }
        guard let host = dependencies.enrolmentHost else { throw AgentCLIError.enrolmentUnavailable }
        let now = try countInterruption()
        let request = AgentCLIPendingEnrolment(
            id: UUID(), siteID: session.scope.siteID, courseID: id, courseName: Self.dialogName(course),
            teachers: Self.displayNames(course.teachers), keyRequired: keyRequired,
            onSite: onSite, expiresAt: now.addingTimeInterval(Self.confirmationLifetime))
        var enrolment = Enrolment(
            request: request, instanceID: direct?.method.id, userID: userID, accountEpoch: session.scope.accountEpoch)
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

    private static func needsSitePage(_ course: DiscoveredCourse, _ methods: [EnrolmentDetail]) -> Bool {
        // A self enrolment whose key question the site would not answer.
        if methods.contains(where: { $0.method.type == "self" && $0.method.availability == .available }) { return true }
        if methods.isEmpty, course.enrolmentMethods.contains("self") { return true }
        return (course.enrolmentMethods + methods.map(\.method.type)).contains { !automaticMethods.contains($0) }
    }

    /// Counts one thing put on the user's screen, over the last hour, or refuses it.
    func countInterruption() throws -> Date {
        let now = dependencies.now()
        confirmationsAsked.removeAll { $0 <= now.addingTimeInterval(-3_600) || $0 > now }
        if confirmationsAsked.count >= Self.maximumConfirmationsPerHour {
            let wait = confirmationsAsked[0].addingTimeInterval(3_600).timeIntervalSince(now)
            throw AgentCLIError.rateLimited(retryAfter: max(1, Int(wait.rounded(.up))))
        }
        confirmationsAsked.append(now)
        return now
    }

    // MARK: Leave

    /// Opens the page where the user leaves the course by themselves: BeepBar never unenrols.
    func leave(_ id: Int64, dryRun: Bool, in session: Session) async throws -> AgentCLIResponse {
        guard let host = dependencies.enrolmentHost else { throw AgentCLIError.enrolmentUnavailable }
        guard try await enrolledCourses(in: session).value.contains(where: { $0.id == id }) else { throw AgentCLIError.notEnrolled }
        // Moodle answers an unenrol page the user may not use with the course's page.
        var instance: Int64?
        do {
            instance = try await fetch(.enrolment(id), in: session) { api, token in
                try await api.fetchEnrolmentMethods(courseID: id, token: token).map { EnrolmentDetail(method: $0, keyRequired: nil) }
            }.value.first { $0.method.type == "self" }?.method.id
        } catch WeBeepAPIError.missingRequiredFunction {} catch is CourseDiscoveryError {}
        let url = instance.map { Self.page("enrol/self/unenrolself.php", "enrolid", $0, siteID: session.scope.siteID) }
            ?? Self.page("course/view.php", "id", id, siteID: session.scope.siteID)
        var payload: [String: Any] = ["courseId": String(id), "url": url.absoluteString, "changed": false]
        if dryRun {
            try requireCurrent(session)
            payload["dryRun"] = true
            payload["confirmationRequired"] = false
            return .success(payload)
        }
        try requireCurrent(session)
        guard !isShutDown else { throw AgentCLIError.cancelled }
        _ = try countInterruption()
        guard await host.openPage(url) else { throw AgentCLIError.pageNotOpened }
        // The user may leave on that page: the next command reads the list again.
        cache[.enrolled] = nil
        payload["state"] = "page_opened"
        return .success(payload)
    }

    static func page(_ path: String, _ name: String, _ value: Int64, siteID: String) -> URL {
        MoodleSite.site(id: siteID).baseURL.appending(path: path).appending(queryItems: [URLQueryItem(name: name, value: String(value))])
    }

    func userID(in session: Session) async throws -> Int {
        try await fetch(.userID, in: session) { try await $0.validateToken($1).userID }.value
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
        context.isAllowed && context.account == .connected && context.siteID == enrolment.request.siteID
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

        if enrolment.instanceID == nil { return await openEnrolmentPage(enrolment, host: host) }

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
        guard let instanceID = enrolment.instanceID else { return conclude(enrolment, .cancelled) }
        let site = MoodleSite.site(id: enrolment.request.siteID)
        let courseID = enrolment.request.courseID
        let result: AgentCLIEnrolmentState
        do {
            try await host.api(site).enrolSelf(
                courseID: courseID, instanceID: instanceID, key: key?.isEmpty == true ? nil : key, token: token)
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
        if result == .enrolled { recordJoined(enrolment) }
        return conclude(enrolment, result)
    }

    private func openEnrolmentPage(_ enrolment: Enrolment, host: AgentCLIEnrolmentHost) async -> AgentCLIEnrolmentState {
        guard !isShutDown, canSend(enrolment, in: dependencies.context()) else { return conclude(enrolment, .cancelled) }
        let url = Self.page("enrol/index.php", "id", enrolment.request.courseID, siteID: enrolment.request.siteID)
        guard await host.openPage(url) else { return conclude(enrolment, .failed("page_not_opened")) }
        cache[.enrolled] = nil
        return conclude(enrolment, .pendingApproval)
    }

    /// The course list shows these courses: whoever finished on the site's page is enrolled.
    func settlePendingPages(with enrolled: Set<Int64>) {
        for enrolment in enrolments where enrolment.state == .pendingApproval && enrolled.contains(enrolment.request.courseID) {
            recordJoined(enrolment)
            settle(enrolment.request.id, .enrolled)
            dependencies.registeredHost?.enrolled()
        }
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

    static func reason(_ error: any Error) -> String {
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
