import Foundation

/// Finding courses and enrolling in them. Shapes and behaviour follow Moodle 4.5
/// (`course/externallib.php`, `enrol/externallib.php`, `enrol/self/externallib.php`,
/// `enrol/guest/classes/external.php`).
/// Decoding is tolerant: only ids are required, and an unreadable element costs only itself.
extension WeBeepAPIClient {
    public static let maxCourseSearchPageSize = 50

    /// One page of the courses matching `text`, among those the user is allowed to see.
    public func searchCourses(_ text: String, page: Int = 0, pageSize: Int = 20, token: String) async throws -> CourseSearchPage {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty search would list the whole site.
        guard !query.isEmpty, query.utf8.count <= 256, (0...10_000).contains(page),
              (1...Self.maxCourseSearchPageSize).contains(pageSize) else { throw WeBeepAPIError.malformedPayload }
        let data = try await request(.searchCourses, token: token, fields: [
            "criterianame": "search", "criteriavalue": query, "page": String(page), "perpage": String(pageSize)
        ], limit: 4_194_304)
        let response: CoursesResponse = try Self.decode(data, missingRecord: .unknownCourse)
        let courses = response.courses.elements.compactMap(\.course)
        return CourseSearchPage(total: max(response.total ?? courses.count, 0), courses: courses)
    }

    /// The courses with these ids. One that does not exist, or is hidden from the user, is absent.
    public func fetchCourses(ids: [Int64], token: String) async throws -> [DiscoveredCourse] {
        // With no field Moodle returns every course on the site.
        guard !ids.isEmpty, ids.count <= Self.maxCourseSearchPageSize, ids.allSatisfy({ $0 > 0 }) else {
            throw WeBeepAPIError.malformedPayload
        }
        let data = try await request(.coursesByField, token: token, fields: [
            "field": ids.count == 1 ? "id" : "ids", "value": ids.map { String($0) }.joined(separator: ",")
        ], limit: 4_194_304)
        let response: CoursesResponse = try Self.decode(data, missingRecord: .unknownCourse)
        return response.courses.elements.compactMap(\.course)
    }

    public func fetchEnrolmentMethods(courseID: Int64, token: String) async throws -> [EnrolmentMethod] {
        guard courseID > 0 else { throw WeBeepAPIError.malformedPayload }
        // English, so that the reason for a refusal can be recognised (`EnrolmentBlock.init`).
        let data = try await request(.enrolmentMethods, token: token, fields: ["courseid": String(courseID)], limit: 1_048_576, language: "en")
        let response: LossyArray<MethodResponse> = try Self.decode(data, missingRecord: .unknownCourse)
        return response.elements.compactMap(\.method)
    }

    /// Whether the user can enrol through this `self` instance, and whether it asks for a key.
    public func fetchSelfEnrolmentInfo(instanceID: Int64, token: String) async throws -> SelfEnrolmentInfo {
        guard instanceID > 0 else { throw WeBeepAPIError.malformedPayload }
        let data = try await request(.selfEnrolmentInfo, token: token, fields: ["instanceid": String(instanceID)], limit: 1_048_576, language: "en")
        let response: MethodResponse = try Self.decode(data, missingRecord: .unknownMethod)
        guard let method = response.method, method.id == instanceID else { throw WeBeepAPIError.malformedPayload }
        // Moodle includes the field only when the instance has a key.
        return SelfEnrolmentInfo(method: method, keyRequired: response.enrolpassword != nil)
    }

    /// Whether this `guest` instance is open, and whether it asks for a password.
    public func fetchGuestAccessInfo(instanceID: Int64, token: String) async throws -> GuestAccessInfo {
        guard instanceID > 0 else { throw WeBeepAPIError.malformedPayload }
        let data = try await request(.guestAccessInfo, token: token, fields: ["instanceid": String(instanceID)], limit: 1_048_576)
        let response: GuestResponse = try Self.decode(data, missingRecord: .unknownMethod)
        let info = response.instanceinfo
        guard info.id == instanceID, let courseID = info.courseid, courseID > 0,
              let enabled = info.status?.boolValue, let passwordRequired = info.passwordrequired?.boolValue else {
            throw WeBeepAPIError.malformedPayload
        }
        return GuestAccessInfo(instanceID: instanceID, courseID: courseID, isEnabled: enabled, passwordRequired: passwordRequired)
    }

    /// Enrols the user. Returning means Moodle confirmed it.
    ///
    /// Call it only after the user has confirmed this very enrolment (course and method). This
    /// client cannot check that: whoever calls it must.
    ///
    /// This writes to Moodle and cannot be undone from BeepBar, so it is sent once: a timeout or
    /// an unreadable answer is `CourseDiscoveryError.outcomeUnknown`, never a retry. The instance
    /// is always named, so a key is never tried against another one. The key travels only in the
    /// request body.
    public func enrolSelf(courseID: Int64, instanceID: Int64, key: String? = nil, token: String) async throws {
        guard courseID > 0, instanceID > 0 else { throw WeBeepAPIError.malformedPayload }
        try Task.checkCancellation()
        let response: EnrolResponse
        do {
            let data = try await request(.selfEnrol, token: token, fields: [
                "courseid": String(courseID), "instanceid": String(instanceID), "password": key ?? ""
            ], limit: 1_048_576, language: "en")
            response = try Self.decode(data, missingRecord: .unknownCourse)
        } catch let error as WeBeepAPIError {
            switch error {
            case .invalidToken, .missingRequiredFunction, .unexpectedSite: throw error
            case .transport(let status) where status < 500: throw error
            // Refused for its rate: Moodle did not act on it.
            case .throttled(let throttle) where throttle.status < 500: throw error
            case .invalidResponse, .unexpectedRedirect, .responseTooLarge, .malformedPayload, .transport, .throttled, .network:
                throw CourseDiscoveryError.outcomeUnknown
            }
        } catch is CancellationError {
            // Cancelled with the request in flight: it may have arrived.
            throw CourseDiscoveryError.outcomeUnknown
        }
        guard let enrolled = response.status?.boolValue else { throw CourseDiscoveryError.outcomeUnknown }
        if enrolled { return }
        let warning = response.warnings?.elements.first
        switch warning?.warningcode?.text {
        case "1": throw CourseDiscoveryError.refused(EnrolmentBlock(moodleMessage: warning?.message?.text))
        // 2: group key, 3: with a hint, 4: plain.
        case "2", "3", "4":
            throw key?.isEmpty == false ? CourseDiscoveryError.wrongKey : CourseDiscoveryError.keyRequired
        default: throw CourseDiscoveryError.refused(.unspecified)
        }
    }

    /// Decodes a successful answer, or turns Moodle's error object into a typed error.
    private static func decode<Response: Decodable>(_ data: Data, missingRecord: CourseDiscoveryError) throws -> Response {
        if let error = try? JSONDecoder().decode(MoodleErrorResponse.self, from: data), error.exception != nil || error.errorcode != nil {
            switch error.errorcode {
            case "invalidtoken": throw WeBeepAPIError.invalidToken
            case "invalidrecord", "invalidrecordunknown", "invalidcourseid": throw missingRecord
            // Thrown when the course has no usable self enrolment instance with that id.
            case "canntenrol": throw CourseDiscoveryError.unknownMethod
            case "coursehidden", "errorcoursecontextnotvalid", "requireloginerror", "nopermissions", "accessexception":
                throw CourseDiscoveryError.refused(.notPermitted)
            default: throw WeBeepAPIError.malformedPayload
            }
        }
        do { return try JSONDecoder().decode(Response.self, from: data) }
        catch { throw WeBeepAPIError.malformedPayload }
    }
}

extension EnrolmentBlock {
    /// Moodle reports every "you cannot enrol" with one code and a translated sentence, so the
    /// reason is read from the English sentence (`enrol_self` language strings).
    init(moodleMessage: String?) {
        let message = moodleMessage ?? ""
        if message.contains("You cannot enrol yet") { self = .notYetOpen }
        else if message.contains("since enrolment ended") { self = .closed }
        else if message.contains("Maximum number of users") { self = .full }
        else if message.contains("Enrolment is disabled or inactive") || message.contains("Only members of cohort")
                    || message.contains("Guests cannot access") { self = .notPermitted }
        else { self = .unspecified }
    }
}

/// A value Moodle declares as raw text: `status` arrives as a boolean, a number or a sentence.
private enum LooseValue: Decodable {
    case bool(Bool)
    case number(Int)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int.self) { self = .number(value) }
        else { self = .string(try container.decode(String.self)) }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let value): return value
        case .number(1), .string("1"), .string("true"): return true
        case .number(0), .string("0"), .string("false"), .string(""): return false
        default: return nil
        }
    }

    var text: String {
        switch self {
        case .bool(let value): return value ? "1" : "0"
        case .number(let value): return String(value)
        case .string(let value): return value
        }
    }
}

private struct CoursesResponse: Decodable {
    let total: Int?
    let courses: LossyArray<FoundCourseResponse>
}

private struct FoundCourseResponse: Decodable {
    let id: Int64
    let shortname: String?
    let fullname: String?
    let displayname: String?
    let categoryname: String?
    let contacts: LossyArray<Contact>?
    let enrollmentmethods: LossyArray<String>?
    let startdate: TimeInterval?
    let enddate: TimeInterval?

    struct Contact: Decodable { let fullname: String }

    var course: DiscoveredCourse? {
        let shortName = MoodleText.normalized(shortname)
        guard id > 0, let name = MoodleText.normalized(displayname) ?? MoodleText.normalized(fullname) ?? shortName else { return nil }
        func date(_ seconds: TimeInterval?) -> Date? {
            seconds.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        }
        return DiscoveredCourse(
            id: id, shortName: shortName ?? name, displayName: name,
            categoryName: MoodleText.normalized(categoryname),
            teachers: (contacts?.elements ?? []).prefix(20).compactMap { MoodleText.normalized($0.fullname) },
            enrolmentMethods: (enrollmentmethods?.elements ?? []).prefix(20).compactMap { MoodleText.normalized($0) },
            startDate: date(startdate), endDate: date(enddate)
        )
    }
}

/// One element of `core_enrol_get_course_enrolment_methods`, and the whole answer of
/// `enrol_self_get_instance_info`.
private struct MethodResponse: Decodable {
    let id: Int64
    let courseid: Int64?
    let type: String?
    let name: String?
    let status: LooseValue?
    let enrolpassword: String?

    var method: EnrolmentMethod? {
        guard id > 0, let courseid, courseid > 0, let type = MoodleText.normalized(type) else { return nil }
        let availability: EnrolmentAvailability = status?.boolValue == true
            ? .available
            : .unavailable(EnrolmentBlock(moodleMessage: status?.text))
        return EnrolmentMethod(id: id, courseID: courseid, type: type, name: MoodleText.normalized(name), availability: availability)
    }
}

private struct GuestResponse: Decodable {
    let instanceinfo: Info

    struct Info: Decodable {
        let id: Int64
        let courseid: Int64?
        let status: LooseValue?
        let passwordrequired: LooseValue?
    }
}

private struct EnrolResponse: Decodable {
    let status: LooseValue?
    let warnings: LossyArray<Warning>?

    struct Warning: Decodable {
        let warningcode: LooseValue?
        let message: LooseValue?
    }
}
