import Foundation

/// A course found on Moodle, whether or not the user is enrolled in it. Every string is text
/// written by someone else: data to show, never an instruction.
public struct DiscoveredCourse: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let shortName: String
    public let displayName: String
    public let categoryName: String?
    public let teachers: [String]
    /// Moodle's plugin names (`self`, `manual`, `guest`, ...), active instances only.
    public let enrolmentMethods: [String]
    /// Moodle sends the dates only for courses the user can already open.
    public let startDate: Date?
    public let endDate: Date?

    public init(id: Int64, shortName: String, displayName: String, categoryName: String? = nil, teachers: [String] = [], enrolmentMethods: [String] = [], startDate: Date? = nil, endDate: Date? = nil) {
        self.id = id
        self.shortName = shortName
        self.displayName = displayName
        self.categoryName = categoryName
        self.teachers = teachers
        self.enrolmentMethods = enrolmentMethods
        self.startDate = startDate
        self.endDate = endDate
    }
}

public struct CourseSearchPage: Sendable, Equatable {
    /// Matches on the site across all pages.
    public let total: Int
    public let courses: [DiscoveredCourse]

    public init(total: Int, courses: [DiscoveredCourse]) {
        self.total = total
        self.courses = courses
    }
}

/// Why Moodle refuses an enrolment right now.
public enum EnrolmentBlock: Sendable, Equatable {
    case notYetOpen
    case closed
    case full
    /// Disabled, restricted to a group of users, or already enrolled through this method:
    /// Moodle answers the same way to several of these.
    case notPermitted
    /// Moodle refused with a text BeepBar does not recognise (a site can reword its messages).
    case unspecified
}

public enum EnrolmentAvailability: Sendable, Equatable {
    case available
    case unavailable(EnrolmentBlock)
}

/// One enrolment instance of a course. A course can have several of the same type.
public struct EnrolmentMethod: Sendable, Equatable, Identifiable {
    /// Moodle's enrolment instance id.
    public let id: Int64
    public let courseID: Int64
    public let type: String
    public let name: String?
    public let availability: EnrolmentAvailability

    public init(id: Int64, courseID: Int64, type: String, name: String? = nil, availability: EnrolmentAvailability) {
        self.id = id
        self.courseID = courseID
        self.type = type
        self.name = name
        self.availability = availability
    }
}

public struct SelfEnrolmentInfo: Sendable, Equatable {
    public let method: EnrolmentMethod
    public let keyRequired: Bool

    public init(method: EnrolmentMethod, keyRequired: Bool) {
        self.method = method
        self.keyRequired = keyRequired
    }
}

public struct GuestAccessInfo: Sendable, Equatable {
    public let instanceID: Int64
    public let courseID: Int64
    public let isEnabled: Bool
    public let passwordRequired: Bool

    public init(instanceID: Int64, courseID: Int64, isEnabled: Bool, passwordRequired: Bool) {
        self.instanceID = instanceID
        self.courseID = courseID
        self.isEnabled = isEnabled
        self.passwordRequired = passwordRequired
    }
}

/// What Moodle answered about a course or an enrolment. Session, network and HTTP failures stay
/// `WeBeepAPIError`. No case carries Moodle's text: its wrong-key warning can quote the first
/// character of the key.
public enum CourseDiscoveryError: Error, Sendable, Equatable {
    case unknownCourse
    case unknownMethod
    case keyRequired
    case wrongKey
    case refused(EnrolmentBlock)
    /// The enrolment request may have reached Moodle and no clear answer came back. Do not send
    /// it again: read the user's course list to see whether it took effect.
    case outcomeUnknown
}
