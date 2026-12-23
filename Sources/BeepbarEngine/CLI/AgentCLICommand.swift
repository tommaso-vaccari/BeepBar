import BeepbarCore
import Foundation

// The command grammar of the agent CLI (#600). Hosts forward the arguments as they received them;
// this file is the only place that reads them, so macOS and Windows accept the same commands.

struct AgentCLIPaging: Equatable {
    var offset = 0
    var limit: Int
}

struct AgentCLIMaterialsRequest: Equatable {
    /// Empty means every enrolled course (`--all-enrolled`). Order kept, no duplicates.
    var courseIDs: [Int64] = []
    var query = MaterialQuery()
    var refresh = false
}

enum AgentCLICommand: Equatable {
    case searchCourses(text: String, paging: AgentCLIPaging)
    case courseInfo(id: Int64)
    case enrol(id: Int64)
    case materials(AgentCLIMaterialsRequest)

    /// Host transports cap the same way; the engine does not rely on them.
    static let maximumArguments = 256
    static let maximumBytes = 65_536
    static let defaultSearchLimit = 20
    static let maximumSearchLimit = WeBeepAPIClient.maxCourseSearchPageSize
    static let maximumSearchOffset = 100_000

    /// The arguments as a host forwards them: a JSON array of strings, without the program name.
    static func arguments(fromJSON data: Data) throws -> [String] {
        guard data.count <= maximumBytes else { throw AgentCLIError.tooManyArguments }
        guard let arguments = try? JSONDecoder().decode([String].self, from: data) else {
            throw AgentCLIError.invalidArguments
        }
        guard arguments.count <= maximumArguments else { throw AgentCLIError.tooManyArguments }
        return arguments
    }

    init(_ arguments: [String]) throws {
        // `--json` is accepted anywhere for explicit scripts: the output is always JSON.
        var rest = arguments.filter { $0 != "--json" }[...]
        switch rest.popFirst() {
        case "materials": self = .materials(try Self.materials(&rest))
        case "courses":
            switch rest.popFirst() {
            case "search": self = try Self.search(&rest)
            case "info": self = .courseInfo(id: try Self.onlyID(&rest))
            case "enrol":
                rest = rest.filter { $0 != "--dry-run" }[...]
                self = .enrol(id: try Self.onlyID(&rest))
            default: throw AgentCLIError.invalidArguments
            }
        default: throw AgentCLIError.invalidArguments
        }
    }

    private static func positiveID(_ text: String?) throws -> Int64 {
        guard let text, let value = Int64(text), value > 0 else { throw AgentCLIError.invalidArguments }
        return value
    }

    private static func number(_ text: String?, in range: ClosedRange<Int>) throws -> Int {
        guard let text, let value = Int(text), range.contains(value) else { throw AgentCLIError.invalidArguments }
        return value
    }

    private static func value(_ rest: inout ArraySlice<String>) throws -> String {
        guard let value = rest.popFirst(), !value.hasPrefix("--") else { throw AgentCLIError.invalidArguments }
        return value
    }

    private static func onlyID(_ rest: inout ArraySlice<String>) throws -> Int64 {
        let id = try positiveID(rest.popFirst())
        guard rest.isEmpty else { throw AgentCLIError.invalidArguments }
        return id
    }

    private static func search(_ rest: inout ArraySlice<String>) throws -> AgentCLICommand {
        var text: String?
        var offset: Int?
        var limit: Int?
        while let argument = rest.popFirst() {
            switch argument {
            case "--offset" where offset == nil: offset = try number(rest.popFirst(), in: 0...maximumSearchOffset)
            case "--limit" where limit == nil: limit = try number(rest.popFirst(), in: 1...maximumSearchLimit)
            default:
                guard text == nil, !argument.hasPrefix("--") else { throw AgentCLIError.invalidArguments }
                text = argument.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard let text, !text.isEmpty, text.utf8.count <= 256 else { throw AgentCLIError.invalidArguments }
        return .searchCourses(text: text, paging: AgentCLIPaging(offset: offset ?? 0, limit: limit ?? defaultSearchLimit))
    }

    private static func materials(_ rest: inout ArraySlice<String>) throws -> AgentCLIMaterialsRequest {
        var request = AgentCLIMaterialsRequest()
        var allEnrolled = false
        var seenCourses: Set<Int64> = []
        var seen: Set<String> = []
        while let option = rest.popFirst() {
            // `--course`, `--match` and `--ext` repeat; every other option is given once.
            if !["--course", "--match", "--ext"].contains(option) {
                guard seen.insert(option).inserted else { throw AgentCLIError.invalidArguments }
            }
            switch option {
            case "--course":
                // One or more ids: `--course 1 2` and `--course 1 --course 2` are the same.
                repeat {
                    let course = try positiveID(rest.popFirst())
                    if seenCourses.insert(course).inserted { request.courseIDs.append(course) }
                } while rest.first.map { !$0.hasPrefix("--") } ?? false
            case "--all-enrolled": allEnrolled = true
            case "--refresh": request.refresh = true
            case "--match": request.query.terms.append(try value(&rest))
            case "--ext": request.query.extensions.append(try value(&rest))
            case "--since":
                guard let date = date(try value(&rest)) else { throw AgentCLIError.invalidArguments }
                request.query.since = date
            case "--kind":
                guard let kind = MaterialKind(rawValue: try value(&rest)) else { throw AgentCLIError.invalidArguments }
                request.query.kind = kind
            case "--offset": request.query.offset = try number(rest.popFirst(), in: 0...Int.max)
            case "--limit": request.query.limit = try number(rest.popFirst(), in: 1...MaterialQuery.maximumLimit)
            default: throw AgentCLIError.invalidArguments
            }
        }
        // Exactly one of the two says which courses.
        guard allEnrolled == request.courseIDs.isEmpty else { throw AgentCLIError.invalidArguments }
        return request
    }

    /// `2026-09-01` (midnight UTC) or a full ISO 8601 instant.
    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = text.utf8.count == 10 ? [.withFullDate] : [.withInternetDateTime]
        return formatter.date(from: text)
    }
}
