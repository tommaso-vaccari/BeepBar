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

struct AgentCLIDownloadRequest: Equatable {
    /// Material ids as `materials` lists them. Order kept, no duplicates.
    var ids: [String]
    var dryRun = false
    var wait = false
}

enum AgentCLICommand: Equatable {
    case searchCourses(text: String, paging: AgentCLIPaging)
    case courseInfo(id: Int64)
    case enrol(id: Int64, dryRun: Bool)
    case leaveCourse(id: Int64, dryRun: Bool)
    case joinedCourses
    case selectCourse(id: Int64, enabled: Bool, dryRun: Bool)
    case sync(courseID: Int64?, wait: Bool)
    case cancelSync(runID: UUID)
    case status
    case runs(id: UUID?)
    case settings
    case setSetting(AgentCLISetting, value: String, dryRun: Bool)
    case materials(AgentCLIMaterialsRequest)
    case download(AgentCLIDownloadRequest)
    /// Without an id, every operation of this run of the app.
    case operations(id: UUID?, wait: Bool)
    case listConflicts(AgentCLIPaging)
    /// Keep-both is the only way an agent can settle a conflict, so it is not a value here.
    case keepBoth(conflict: UUID, dryRun: Bool)
    /// The lectures BeepBar has in memory, of one course or of all.
    case listRecordings(courseID: Int64?, AgentCLIPaging)
    /// `id` as a listing gives it; `at` in seconds, nil to resume where the user stopped.
    case playRecording(id: String, at: Int?)

    /// Host transports cap the same way; the engine does not rely on them.
    static let maximumArguments = 256
    static let maximumBytes = 65_536
    static let defaultSearchLimit = 20
    static let maximumSearchLimit = WeBeepAPIClient.maxCourseSearchPageSize
    static let maximumSearchOffset = 100_000
    static let defaultConflictLimit = 50
    static let maximumConflictLimit = 200
    /// Those of the Mac's own `recordings`.
    static let defaultRecordingLimit = 50
    static let maximumRecordingLimit = 200
    /// A day: longer than any lecture.
    static let maximumStartPosition = 86_400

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
        case "download": self = .download(try Self.download(&rest))
        case "operations": self = try Self.operations(&rest)
        case "conflicts": self = try Self.conflicts(&rest)
        case "settings": self = try Self.settings(&rest)
        case "recordings": self = try Self.recordings(&rest)
        case "sync": self = try Self.sync(&rest)
        case "status":
            guard rest.isEmpty else { throw AgentCLIError.invalidArguments }
            self = .status
        case "runs":
            let id = try rest.popFirst().map(Self.uuid)
            guard rest.isEmpty else { throw AgentCLIError.invalidArguments }
            self = .runs(id: id)
        case "courses":
            switch rest.popFirst() {
            case "search": self = try Self.search(&rest)
            case "info": self = .courseInfo(id: try Self.onlyID(&rest))
            case "enrol":
                let dryRun = Self.flag("--dry-run", &rest)
                self = .enrol(id: try Self.onlyID(&rest), dryRun: dryRun)
            case "leave":
                let dryRun = Self.flag("--dry-run", &rest)
                self = .leaveCourse(id: try Self.onlyID(&rest), dryRun: dryRun)
            case "joined":
                guard rest.isEmpty else { throw AgentCLIError.invalidArguments }
                self = .joinedCourses
            case "enable":
                let dryRun = Self.flag("--dry-run", &rest)
                self = .selectCourse(id: try Self.onlyID(&rest), enabled: true, dryRun: dryRun)
            case "disable":
                let dryRun = Self.flag("--dry-run", &rest)
                self = .selectCourse(id: try Self.onlyID(&rest), enabled: false, dryRun: dryRun)
            default: throw AgentCLIError.invalidArguments
            }
        default: throw AgentCLIError.invalidArguments
        }
    }

    /// Takes `name` out, once: a second one is left and refused with the rest.
    private static func flag(_ name: String, _ rest: inout ArraySlice<String>) -> Bool {
        guard let index = rest.firstIndex(of: name) else { return false }
        rest.remove(at: index)
        return true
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

    /// The course a material id belongs to: `m:<course>:<module>:<hash>`.
    static func courseID(ofMaterial id: String) -> Int64? {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "m", let course = Int64(parts[1]), course > 0 else { return nil }
        return course
    }

    private static func download(_ rest: inout ArraySlice<String>) throws -> AgentCLIDownloadRequest {
        var request = AgentCLIDownloadRequest(ids: [])
        var seen: Set<String> = []
        while let argument = rest.popFirst() {
            switch argument {
            case "--dry-run" where !request.dryRun: request.dryRun = true
            case "--wait" where !request.wait: request.wait = true
            default:
                guard courseID(ofMaterial: argument) != nil else { throw AgentCLIError.invalidArguments }
                if seen.insert(argument).inserted { request.ids.append(argument) }
            }
        }
        guard !request.ids.isEmpty else { throw AgentCLIError.invalidArguments }
        return request
    }

    private static func operations(_ rest: inout ArraySlice<String>) throws -> AgentCLICommand {
        var id: UUID?
        var wait = false
        while let argument = rest.popFirst() {
            if argument == "--wait", !wait { wait = true }
            else if id == nil, let value = UUID(uuidString: argument) { id = value }
            else { throw AgentCLIError.invalidArguments }
        }
        // There is nothing to wait for without naming the operation.
        guard id != nil || !wait else { throw AgentCLIError.invalidArguments }
        return .operations(id: id, wait: wait)
    }

    /// `list`, or `resolve ID --keep-both [--dry-run]`: without `--keep-both`, or with any other
    /// choice, nothing is resolved.
    private static func conflicts(_ rest: inout ArraySlice<String>) throws -> AgentCLICommand {
        switch rest.popFirst() {
        case "list":
            var offset: Int?
            var limit: Int?
            while let argument = rest.popFirst() {
                switch argument {
                case "--offset" where offset == nil: offset = try number(rest.popFirst(), in: 0...maximumSearchOffset)
                case "--limit" where limit == nil: limit = try number(rest.popFirst(), in: 1...maximumConflictLimit)
                default: throw AgentCLIError.invalidArguments
                }
            }
            return .listConflicts(AgentCLIPaging(offset: offset ?? 0, limit: limit ?? defaultConflictLimit))
        case "resolve":
            let dryRun = flag("--dry-run", &rest)
            guard flag("--keep-both", &rest), let text = rest.popFirst(), rest.isEmpty,
                  case .conflict(let id)? = PendingChoice(id: text, kind: .conflict, path: "", detectedAt: .distantPast, options: []).target
            else { throw AgentCLIError.invalidArguments }
            return .keepBoth(conflict: id, dryRun: dryRun)
        default: throw AgentCLIError.invalidArguments
        }
    }

    /// `[--course ID] [--offset N] [--limit N]`, or `play ID [--at SECONDS]`.
    private static func recordings(_ rest: inout ArraySlice<String>) throws -> AgentCLICommand {
        guard rest.first == "play" else {
            var courseID: Int64?
            var offset: Int?
            var limit: Int?
            while let argument = rest.popFirst() {
                switch argument {
                case "--course" where courseID == nil: courseID = try positiveID(rest.popFirst())
                case "--offset" where offset == nil: offset = try number(rest.popFirst(), in: 0...maximumSearchOffset)
                case "--limit" where limit == nil: limit = try number(rest.popFirst(), in: 1...maximumRecordingLimit)
                default: throw AgentCLIError.invalidArguments
                }
            }
            return .listRecordings(courseID: courseID, AgentCLIPaging(offset: offset ?? 0, limit: limit ?? defaultRecordingLimit))
        }
        rest.removeFirst()
        var id: String?
        var at: Int?
        while let argument = rest.popFirst() {
            if argument == "--at", at == nil { at = try number(rest.popFirst(), in: 0...maximumStartPosition) }
            else if id == nil, !argument.isEmpty, !argument.hasPrefix("--"), argument.utf8.count <= 256 { id = argument }
            else { throw AgentCLIError.invalidArguments }
        }
        guard let id else { throw AgentCLIError.invalidArguments }
        return .playRecording(id: id, at: at)
    }

    /// Bare, or `set KEY VALUE [--dry-run]` with a key and a value of the allowlist.
    private static func settings(_ rest: inout ArraySlice<String>) throws -> AgentCLICommand {
        guard let verb = rest.popFirst() else { return .settings }
        let dryRun = flag("--dry-run", &rest)
        guard verb == "set", let key = rest.popFirst(), let setting = AgentCLISetting(rawValue: key),
              let value = rest.popFirst(), rest.isEmpty, setting.change(to: value) != nil
        else { throw AgentCLIError.invalidArguments }
        return .setSetting(setting, value: value, dryRun: dryRun)
    }

    private static func uuid(_ text: String) throws -> UUID {
        guard let id = UUID(uuidString: text) else { throw AgentCLIError.invalidArguments }
        return id
    }

    /// `[--course ID] [--wait]`, or `cancel RUN_ID`.
    private static func sync(_ rest: inout ArraySlice<String>) throws -> AgentCLICommand {
        if rest.first == "cancel" {
            rest.removeFirst()
            guard let text = rest.popFirst(), rest.isEmpty else { throw AgentCLIError.invalidArguments }
            return .cancelSync(runID: try uuid(text))
        }
        var courseID: Int64?
        var wait = false
        while let argument = rest.popFirst() {
            switch argument {
            case "--course" where courseID == nil: courseID = try positiveID(rest.popFirst())
            case "--wait" where !wait: wait = true
            default: throw AgentCLIError.invalidArguments
            }
        }
        return .sync(courseID: courseID, wait: wait)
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
