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

    /// The course a material id belongs to: `m:<course>:<module>:<hash>`.
    static func courseID(ofMaterial id: String) -> Int64? {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "m", let course = Int64(parts[1]), course > 0 else { return nil }
        return course
    }

    init(_ arguments: [String]) throws {
        var parser = Parser(arguments)
        self = try parser.parse()
    }

    /// The documented forms, shared by discovery and argument errors.
    enum Form: String, CaseIterable {
        case search = "courses search"
        case info = "courses info"
        case enrol = "courses enrol"
        case leave = "courses leave"
        case joined = "courses joined"
        case enable = "courses enable"
        case disable = "courses disable"
        case sync
        case cancel = "sync cancel"
        case status
        case runs
        case settings
        case set = "settings set"
        case materials
        case download
        case operations
        case listConflicts = "conflicts list"
        case resolve = "conflicts resolve"
        case recordings
        case play = "recordings play"

        var usage: String {
            switch self {
            case .search: "courses search TEXT [--offset N] [--limit N]"
            case .info: "courses info COURSE_ID"
            case .enrol, .leave, .enable, .disable: "\(rawValue) COURSE_ID [--dry-run]"
            case .joined, .status, .settings: rawValue
            case .sync: "sync [--course COURSE_ID] [--wait]"
            case .cancel: "sync cancel RUN_ID"
            case .runs: "runs [RUN_ID]"
            case .set: "settings set KEY VALUE [--dry-run]"
            case .materials:
                "materials (--course COURSE_ID... | --all-enrolled) [--match TEXT]... [--ext EXT]... [--kind file|link] [--since DATE] [--refresh] [--offset N] [--limit N]"
            case .download: "download ID... [--dry-run] [--wait]"
            case .operations: "operations [OPERATION_ID [--wait]]"
            case .listConflicts: "conflicts list [--offset N] [--limit N]"
            case .resolve: "conflicts resolve CONFLICT_ID --keep-both [--dry-run]"
            case .recordings: "recordings [--course COURSE_ID] [--offset N] [--limit N]"
            case .play: "recordings play ID [--at SECONDS]"
            }
        }

        var macAgentUsage: String? {
            switch self {
            case .status, .runs, .recordings: nil
            case .sync: "sync --course COURSE_ID [--wait]"
            default: usage
            }
        }

        /// The second words `verb` takes, with the form each one names.
        static func subcommands(of verb: String) -> [(name: String, form: Form)] {
            allCases.compactMap { form in
                let words = form.rawValue.split(separator: " ")
                return words.count == 2 && words[0] == verb ? (String(words[1]), form) : nil
            }
        }

        /// The subcommand of `verb` that `argument` names or most likely misspells: one edit in three
        /// letters at most, so an id or an option never matches.
        static func subcommand(of verb: String, near argument: String) -> Form? {
            guard !argument.hasPrefix("--") else { return nil }
            return subcommands(of: verb)
                .compactMap { name, form in
                    editDistance(argument, name, atMost: name.count / 3).map { (distance: $0, form: form) }
                }
                .min { $0.distance < $1.distance }?.form
        }

        /// Insertions, deletions, substitutions and swaps of neighbours between two words, nil beyond `limit`.
        private static func editDistance(_ first: String, _ second: String, atMost limit: Int) -> Int? {
            let a = Array(first.utf8), b = Array(second.utf8)
            // Also keeps a long argument cheap.
            guard abs(a.count - b.count) <= limit else { return nil }
            var beforeLast: [Int] = []
            var last = Array(0...b.count)
            for i in a.indices {
                var row = [i + 1]
                for j in b.indices {
                    var best = min(last[j + 1] + 1, row[j] + 1, last[j] + (a[i] == b[j] ? 0 : 1))
                    if i > 0, j > 0, a[i] == b[j - 1], a[i - 1] == b[j] { best = min(best, beforeLast[j - 1] + 1) }
                    row.append(best)
                }
                (beforeLast, last) = (last, row)
            }
            return last[b.count] <= limit ? last[b.count] : nil
        }
    }

    /// Each form owns its operands and options. A duplicate is rejected when its option is read.
    private struct Parser {
        var rest: ArraySlice<String>
        var form: Form?
        var options: Set<String> = []

        init(_ arguments: [String]) {
            // Output is always JSON. Keep accepting the explicit marker anywhere.
            rest = arguments.filter { $0 != "--json" }[...]
        }

        mutating func parse() throws -> AgentCLICommand {
            let verb = rest.popFirst()
            let parsed: Form
            switch verb {
            case "courses":
                parsed = try subcommand("courses")
            case "conflicts":
                parsed = try subcommand("conflicts")
            case "settings" where !rest.isEmpty:
                parsed = try subcommand("settings")
            case "sync" where rest.first == "cancel":
                rest.removeFirst()
                parsed = .cancel
            case "recordings" where rest.first == "play":
                rest.removeFirst()
                parsed = .play
            default:
                guard let verb else { throw error(.missingValue, "COMMAND") }
                guard let value = Form(rawValue: verb), !verb.contains(" ") else {
                    throw error(.unknownCommand, verb)
                }
                // A verb that also stands alone takes only options, so a first word is refused either way.
                if let argument = rest.first, let near = Form.subcommand(of: verb, near: argument) {
                    form = near
                    throw unexpected(argument)
                }
                parsed = value
            }
            form = parsed

            switch parsed {
            case .search: return try search()
            case .info: return .courseInfo(id: try onlyCourseID())
            case .enrol, .leave, .enable, .disable:
                let dryRun = try takeFlag("--dry-run")
                let id = try onlyCourseID()
                switch parsed {
                case .enrol: return .enrol(id: id, dryRun: dryRun)
                case .leave: return .leaveCourse(id: id, dryRun: dryRun)
                default: return .selectCourse(id: id, enabled: parsed == .enable, dryRun: dryRun)
                }
            case .joined:
                try requireEnd()
                return .joinedCourses
            case .sync: return try sync()
            case .cancel:
                let text = try positional("RUN_ID")
                let id = try uuid(text)
                try requireEnd()
                return .cancelSync(runID: id)
            case .status:
                try requireEnd()
                return .status
            case .runs:
                let id = try rest.popFirst().map { argument in
                    guard !argument.hasPrefix("--") else { throw unexpected(argument) }
                    return try uuid(argument)
                }
                try requireEnd()
                return .runs(id: id)
            case .settings: return .settings
            case .set: return try setting()
            case .materials: return .materials(try materials())
            case .download: return .download(try download())
            case .operations: return try operations()
            case .listConflicts:
                return .listConflicts(try paging(defaultLimit: defaultConflictLimit, maxLimit: maximumConflictLimit))
            case .resolve: return try resolveConflict()
            case .recordings: return try recordings()
            case .play: return try play()
            }
        }

        mutating func subcommand(_ verb: String) throws -> Form {
            let argument = rest.popFirst()
            if let argument, let value = Form(rawValue: "\(verb) \(argument)") { return value }
            let allowed = Form.subcommands(of: verb).map(\.name)
            let near = argument.flatMap { Form.subcommand(of: verb, near: $0) }
            let usage = near?.usage ?? "\(verb) \(allowed.joined(separator: "|"))"
            let reason: CLIArgumentError.Reason
            if let argument { reason = argument.hasPrefix("--") ? .unknownOption : .invalidValue }
            else { reason = .missingValue }
            throw CLIArgumentError(reason, argument: argument ?? "SUBCOMMAND", usage: usage, allowed: allowed)
        }

        func error(
            _ reason: CLIArgumentError.Reason, _ argument: String, allowed: [String]? = nil, expected: BilingualText? = nil
        ) -> CLIArgumentError {
            CLIArgumentError(reason, argument: argument, usage: form?.usage, allowed: allowed, expected: expected)
        }

        func unexpected(_ argument: String) -> CLIArgumentError {
            error(argument.hasPrefix("--") ? .unknownOption : .unexpectedArgument, argument)
        }

        func requireEnd() throws {
            if let argument = rest.first { throw unexpected(argument) }
        }

        mutating func value(_ name: String) throws -> String {
            guard let argument = rest.first, !argument.hasPrefix("--") else { throw error(.missingValue, name) }
            rest.removeFirst()
            return argument
        }

        mutating func positional(_ name: String) throws -> String {
            guard let argument = rest.popFirst() else { throw error(.missingValue, name) }
            guard !argument.hasPrefix("--") else { throw unexpected(argument) }
            return argument
        }

        mutating func markOption(_ option: String) throws {
            guard options.insert(option).inserted else { throw error(.duplicateOption, option) }
        }

        /// Some flags can appear on either side of the positional arguments.
        mutating func takeFlag(_ option: String) throws -> Bool {
            guard let index = rest.firstIndex(of: option) else { return false }
            rest.remove(at: index)
            if rest.contains(option) { throw error(.duplicateOption, option) }
            return true
        }

        func positiveID(_ text: String) throws -> Int64 {
            guard let value = Int64(text), value > 0 else {
                throw error(.invalidValue, text, expected: BilingualText("un intero positivo", "a positive integer"))
            }
            return value
        }

        mutating func number(_ option: String, in range: ClosedRange<Int>) throws -> Int {
            try markOption(option)
            let text = try value(option)
            guard let number = Int(text), range.contains(number) else {
                throw error(.invalidValue, text, expected: BilingualText(
                    "un intero tra \(range.lowerBound) e \(range.upperBound)",
                    "an integer from \(range.lowerBound) to \(range.upperBound)"))
            }
            return number
        }

        mutating func onlyCourseID() throws -> Int64 {
            let text = try positional("COURSE_ID")
            let id = try positiveID(text)
            try requireEnd()
            return id
        }

        func uuid(_ text: String) throws -> UUID {
            guard let id = UUID(uuidString: text) else {
                throw error(.invalidValue, text, expected: BilingualText("un UUID", "a UUID"))
            }
            return id
        }

        mutating func search() throws -> AgentCLICommand {
            var text: String?
            var page = AgentCLIPaging(limit: defaultSearchLimit)
            while let argument = rest.popFirst() {
                switch argument {
                case "--offset": page.offset = try number(argument, in: 0...maximumSearchOffset)
                case "--limit": page.limit = try number(argument, in: 1...maximumSearchLimit)
                default:
                    guard text == nil, !argument.hasPrefix("--") else { throw unexpected(argument) }
                    let trimmed = argument.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, trimmed.utf8.count <= 256 else {
                        throw error(.invalidValue, argument, expected: BilingualText(
                            "testo da 1 a 256 byte UTF-8", "text of 1 to 256 UTF-8 bytes"))
                    }
                    text = trimmed
                }
            }
            guard let text else { throw error(.missingValue, "TEXT") }
            return .searchCourses(text: text, paging: page)
        }

        mutating func download() throws -> AgentCLIDownloadRequest {
            var request = AgentCLIDownloadRequest(ids: [])
            var seen: Set<String> = []
            while let argument = rest.popFirst() {
                switch argument {
                case "--dry-run":
                    try markOption(argument)
                    request.dryRun = true
                case "--wait":
                    try markOption(argument)
                    request.wait = true
                default:
                    guard !argument.hasPrefix("--") else { throw unexpected(argument) }
                    guard courseID(ofMaterial: argument) != nil else {
                        throw error(.invalidValue, argument, expected: BilingualText(
                            "un ID restituito da materials", "an ID returned by materials"))
                    }
                    if seen.insert(argument).inserted { request.ids.append(argument) }
                }
            }
            guard !request.ids.isEmpty else { throw error(.missingValue, "ID") }
            return request
        }

        mutating func operations() throws -> AgentCLICommand {
            var id: UUID?
            var wait = false
            while let argument = rest.popFirst() {
                if argument == "--wait" {
                    try markOption(argument)
                    wait = true
                } else {
                    guard id == nil, !argument.hasPrefix("--") else { throw unexpected(argument) }
                    id = try uuid(argument)
                }
            }
            guard id != nil || !wait else { throw error(.missingValue, "OPERATION_ID") }
            return .operations(id: id, wait: wait)
        }

        mutating func paging(defaultLimit: Int, maxLimit: Int) throws -> AgentCLIPaging {
            var page = AgentCLIPaging(limit: defaultLimit)
            while let argument = rest.popFirst() {
                switch argument {
                case "--offset": page.offset = try number(argument, in: 0...maximumSearchOffset)
                case "--limit": page.limit = try number(argument, in: 1...maxLimit)
                default: throw unexpected(argument)
                }
            }
            return page
        }

        mutating func resolveConflict() throws -> AgentCLICommand {
            let dryRun = try takeFlag("--dry-run")
            let keepBoth = try takeFlag("--keep-both")
            let text = try positional("CONFLICT_ID")
            try requireEnd()
            guard keepBoth else { throw error(.missingValue, "--keep-both", allowed: ["--keep-both"]) }
            guard case .conflict(let id)? = PendingChoice(
                id: text, kind: .conflict, path: "", detectedAt: .distantPast, options: []).target
            else {
                throw error(.invalidValue, text, expected: BilingualText(
                    "un ID restituito da conflicts list", "an ID returned by conflicts list"))
            }
            return .keepBoth(conflict: id, dryRun: dryRun)
        }

        mutating func recordings() throws -> AgentCLICommand {
            var course: Int64?
            var page = AgentCLIPaging(limit: defaultRecordingLimit)
            while let argument = rest.popFirst() {
                switch argument {
                case "--course":
                    try markOption(argument)
                    let text = try value(argument)
                    course = try positiveID(text)
                case "--offset": page.offset = try number(argument, in: 0...maximumSearchOffset)
                case "--limit": page.limit = try number(argument, in: 1...maximumRecordingLimit)
                default: throw unexpected(argument)
                }
            }
            return .listRecordings(courseID: course, page)
        }

        mutating func play() throws -> AgentCLICommand {
            var id: String?
            var at: Int?
            while let argument = rest.popFirst() {
                if argument == "--at" {
                    at = try number(argument, in: 0...maximumStartPosition)
                } else {
                    guard id == nil, !argument.hasPrefix("--") else { throw unexpected(argument) }
                    guard !argument.isEmpty, argument.utf8.count <= 256 else {
                        throw error(.invalidValue, argument, expected: BilingualText(
                            "un ID restituito da recordings", "an ID returned by recordings"))
                    }
                    id = argument
                }
            }
            guard let id else { throw error(.missingValue, "ID") }
            return .playRecording(id: id, at: at)
        }

        mutating func setting() throws -> AgentCLICommand {
            let dryRun = try takeFlag("--dry-run")
            let key = try positional("KEY")
            guard let setting = AgentCLISetting(rawValue: key) else {
                throw error(.invalidValue, key, allowed: AgentCLISetting.allCases.map(\.rawValue))
            }
            let value = try positional("VALUE")
            guard setting.change(to: value) != nil else { throw error(.invalidValue, value, allowed: setting.values) }
            try requireEnd()
            return .setSetting(setting, value: value, dryRun: dryRun)
        }

        mutating func sync() throws -> AgentCLICommand {
            var course: Int64?
            var wait = false
            while let argument = rest.popFirst() {
                switch argument {
                case "--course":
                    try markOption(argument)
                    let text = try value(argument)
                    course = try positiveID(text)
                case "--wait":
                    try markOption(argument)
                    wait = true
                default: throw unexpected(argument)
                }
            }
            return .sync(courseID: course, wait: wait)
        }

        mutating func materials() throws -> AgentCLIMaterialsRequest {
            var request = AgentCLIMaterialsRequest()
            var allEnrolled = false
            var seenCourses: Set<Int64> = []
            while let option = rest.popFirst() {
                // `--course`, `--match` and `--ext` repeat; every other option is given once.
                switch option {
                case "--course":
                    guard !allEnrolled else { throw conflictingCourseSelector(option) }
                    // One or more ids: `--course 1 2` and `--course 1 --course 2` are the same.
                    repeat {
                        let text = try value(option)
                        let course = try positiveID(text)
                        if seenCourses.insert(course).inserted { request.courseIDs.append(course) }
                    } while rest.first.map { !$0.hasPrefix("--") } ?? false
                case "--all-enrolled":
                    try markOption(option)
                    guard request.courseIDs.isEmpty else { throw conflictingCourseSelector(option) }
                    allEnrolled = true
                case "--refresh":
                    try markOption(option)
                    request.refresh = true
                case "--match": request.query.terms.append(try value(option))
                case "--ext": request.query.extensions.append(try value(option))
                case "--since":
                    try markOption(option)
                    let text = try value(option)
                    guard let date = date(text) else {
                        throw error(.invalidValue, text, expected: BilingualText(
                            "una data ISO 8601", "an ISO 8601 date"))
                    }
                    request.query.since = date
                case "--kind":
                    try markOption(option)
                    let text = try value(option)
                    guard let kind = MaterialKind(rawValue: text) else {
                        throw error(.invalidValue, text, allowed: MaterialKind.allCases.map(\.rawValue))
                    }
                    request.query.kind = kind
                case "--offset": request.query.offset = try number(option, in: 0...Int.max)
                case "--limit": request.query.limit = try number(option, in: 1...MaterialQuery.maximumLimit)
                default: throw unexpected(option)
                }
            }
            guard allEnrolled || !request.courseIDs.isEmpty else {
                throw error(.missingValue, "COURSE", allowed: ["--course", "--all-enrolled"])
            }
            return request
        }

        func conflictingCourseSelector(_ option: String) -> CLIArgumentError {
            error(.unexpectedArgument, option, expected: BilingualText(
                "solo una tra --course e --all-enrolled", "only one of --course and --all-enrolled"))
        }
    }

    /// `2026-09-01` (midnight UTC) or a full ISO 8601 instant.
    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = text.utf8.count == 10 ? [.withFullDate] : [.withInternetDateTime]
        return formatter.date(from: text)
    }
}
