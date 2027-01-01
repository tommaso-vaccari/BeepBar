import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

let repositoryRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

@Suite struct AgentCLIGrammarTests {
    fileprivate func parse(_ line: String) throws -> AgentCLICommand {
        try AgentCLICommand(line.split(separator: " ").map(String.init))
    }

    /// A host with a command set of its own sends the engine only what that set does not name.
    @Test(arguments: [
        ("courses search analisi", true), ("courses info 1", true), ("courses enrol 1", true), ("courses enable 1", true),
        ("courses disable 1", true), ("--json materials --all-enrolled", true), ("download", true), ("operations", true),
        ("settings set auto-sync on", true), ("conflicts list", true), ("conflicts resolve x --keep-both", true),
        ("sync --course 1 --wait", true), ("sync cancel x", true),
        ("sync", false), ("sync --wait --json", false), ("status", false), ("runs", false), ("courses", false),
        ("courses 12", false), ("conflicts", false), ("capabilities", false), ("recordings --course 1", false), ("recordings", false),
        ("recordings play a --at 5", true), ("", false),
        ("courses serch x", true), ("--json conflicts resolv x", true), ("recordings pla x", true), ("sync cancle x", true),
        ("courses 1234", false), ("courses 0", false), ("courses -1", false), ("courses nonsense", false), ("conflicts 12", false),
        ("conflicts 00000000-0000-0000-0000-000000000001", false), ("recordings 1234", false), ("recordings stop", false),
        ("recordings --play", false), ("sync --cancel", false), ("sync --wait cancle", false), ("runs lst", false), ("status set", false),
    ])
    func commandsOnlyTheAgentGrammarHas(_ line: String, _ expected: Bool) {
        #expect(AgentCLI.isAgentOnly(line.split(separator: " ").map(String.init)) == expected)
    }

    @Test func discoveryListsEveryParsedForm() throws {
        let id = "00000000-0000-0000-0000-000000000001"
        let lines = [
            "courses search analysis", "courses info 1", "courses enrol 1", "courses leave 1", "courses joined",
            "courses enable 1", "courses disable 1", "sync", "sync --course 1", "sync cancel \(id)",
            "status", "runs", "settings", "settings set auto-sync on", "materials --all-enrolled", "download m:1:2:a",
            "operations", "conflicts list", "conflicts resolve conflict-\(id) --keep-both", "recordings", "recordings play a",
        ]
        let forms = try lines.map { line in
            let command = try parse(line)
            let form: AgentCLICommand.Form = switch command {
            case .searchCourses: .search
            case .courseInfo: .info
            case .enrol: .enrol
            case .leaveCourse: .leave
            case .joinedCourses: .joined
            case .selectCourse(_, let enabled, _): enabled ? .enable : .disable
            case .sync: .sync
            case .cancelSync: .cancel
            case .status: .status
            case .runs: .runs
            case .settings: .settings
            case .setSetting: .set
            case .materials: .materials
            case .download: .download
            case .operations: .operations
            case .listConflicts: .listConflicts
            case .keepBoth: .resolve
            case .listRecordings: .recordings
            case .playRecording: .play
            }
            return form
        }
        let engine = Set(forms.map(\.usage))
        let mac = Set(zip(lines, forms).compactMap { line, form in
            AgentCLI.isAgentOnly(line.split(separator: " ").map(String.init)) ? form.macAgentUsage : nil
        })
        #expect(engine.count == AgentCLI.commandSyntax.count)
        #expect(engine == Set(AgentCLI.commandSyntax))
        #expect(mac.count == AgentCLI.agentCommandSyntax.count)
        #expect(mac == Set(AgentCLI.agentCommandSyntax))
        #expect(mac.contains("sync --course COURSE_ID [--wait]"))
    }

    @Test(arguments: [
        (["status --json"], CLIArgumentError.Reason.unknownCommand, "status --json", nil as String?),
        (["sync", "--bogus"], .unknownOption, "--bogus", "sync [--course COURSE_ID] [--wait]"),
        (["courses", "search"], .missingValue, "TEXT", "courses search TEXT [--offset N] [--limit N]"),
        (["runs", "NOPE"], .invalidValue, "NOPE", "runs [RUN_ID]"),
        (["download", "m:1:2:a", "--wait", "--wait"], .duplicateOption, "--wait", "download ID... [--dry-run] [--wait]"),
        (["courses", "info", "1", "2"], .unexpectedArgument, "2", "courses info COURSE_ID"),
        (["courses", "serch", "x"], .invalidValue, "serch", "courses search TEXT [--offset N] [--limit N]"),
        (["courses", "nonsense"], .invalidValue, "nonsense", "courses search|info|enrol|leave|joined|enable|disable"),
        (["conflicts", "resolv", "X"], .invalidValue, "resolv", "conflicts resolve CONFLICT_ID --keep-both [--dry-run]"),
        (["recordings", "pla", "x"], .unexpectedArgument, "pla", "recordings play ID [--at SECONDS]"),
        (["sync", "cancle", "x"], .unexpectedArgument, "cancle", "sync cancel RUN_ID"),
    ])
    func argumentErrors(
        _ arguments: [String], _ reason: CLIArgumentError.Reason, _ argument: String, _ usage: String?
    ) async throws {
        let response = await World().makeCLI().execute(arguments)
        let document = try cliObject(response)
        let error = try #require(document["error"] as? [String: Any])
        #expect(response.exitCode == 2)
        #expect(document["schemaVersion"] as? Int == 1)
        #expect(error["code"] as? String == "invalid_arguments")
        #expect(error["reason"] as? String == reason.rawValue)
        #expect(error["argument"] as? String == argument)
        #expect(error["usage"] as? String == usage)
        #expect(document["commands"] as? [String] == (reason == .unknownCommand ? AgentCLI.commandSyntax : nil))
    }

    /// #853. Every word one edit away from a subcommand is still refused, with that subcommand's usage.
    @Test func misspelledSubcommandsAreRefusedWithTheirOwnUsage() throws {
        let letters = Array("abcdefghijklmnopqrstuvwxyz0")
        for verb in ["courses", "conflicts", "recordings", "sync"] {
            let subcommands = AgentCLICommand.Form.subcommands(of: verb)
            #expect(!subcommands.isEmpty)
            let names = Set(subcommands.map(\.name))
            for (name, form) in subcommands {
                let word = Array(name)
                var typos: Set<String> = []
                for index in word.indices {
                    typos.insert(String(word[..<index] + word[(index + 1)...]))
                    for letter in letters {
                        typos.insert(String(word[..<index] + [letter] + word[(index + 1)...]))
                        typos.insert(String(word[..<index] + [letter] + word[index...]))
                    }
                    if index > 0 {
                        var swapped = word
                        swapped.swapAt(index - 1, index)
                        typos.insert(String(swapped))
                    }
                }
                for typo in typos.subtracting(names) {
                    for arguments in [[verb, typo], [verb, typo, "1"], [verb, typo, "--limit", "1"], [verb, "--json", typo]] {
                        #expect(AgentCLI.isAgentOnly(arguments), "\(arguments)")
                        let error = #expect(throws: CLIArgumentError.self, "\(arguments)") { try AgentCLICommand(arguments) }
                        #expect(error?.usage == form.usage && error?.argument == typo, "\(arguments)")
                    }
                }
            }
        }
        // What a subcommand takes is not read as one.
        #expect(try parse("recordings play play") == .playRecording(id: "play", at: nil))
        #expect(try parse("courses search serch") == .searchCourses(text: "serch", paging: .init(offset: 0, limit: 20)))
    }

    @Test func argumentEchoIsBoundedAndLocalized() {
        let error = CLIArgumentError(.invalidValue, argument: "7\n\u{001B}\u{202E}" + String(repeating: "x", count: 200),
            usage: "settings set KEY VALUE [--dry-run]", allowed: ["30", "60", "120", "240", "480"])
        let echo = "7 " + String(repeating: "x", count: 116) + "…"
        #expect(error.argument == echo)
        #expect(error.message.italian.contains("Valore non valido ‘\(echo)’."))
        #expect(error.message.italian.contains("Valori ammessi: 30, 60, 120, 240, 480."))
        #expect(error.message.english.contains("Allowed values: 30, 60, 120, 240, 480."))
    }

    @Test func coursesCommands() throws {
        #expect(try parse("courses search analisi") == .searchCourses(text: "analisi", paging: .init(offset: 0, limit: 20)))
        #expect(try parse("courses search analisi --offset 40 --limit 50 --json")
            == .searchCourses(text: "analisi", paging: .init(offset: 40, limit: 50)))
        #expect(try parse("courses info 4821") == .courseInfo(id: 4821))
        #expect(try parse("courses enrol 4821") == .enrol(id: 4821, dryRun: false))
        #expect(try parse("courses enrol --dry-run 4821") == .enrol(id: 4821, dryRun: true))
        #expect(try parse("courses leave 4821") == .leaveCourse(id: 4821, dryRun: false))
        #expect(try parse("courses leave 4821 --dry-run") == .leaveCourse(id: 4821, dryRun: true))
        #expect(try parse("courses joined --json") == .joinedCourses)
        // The Mac hands these to the engine; `courses 12` stays its own.
        for words in [["courses", "leave", "1"], ["courses", "joined"]] { #expect(AgentCLI.isAgentOnly(words)) }
        #expect(try parse("courses enable 3") == .selectCourse(id: 3, enabled: true, dryRun: false))
        #expect(try parse("courses disable 3 --dry-run") == .selectCourse(id: 3, enabled: false, dryRun: true))
    }

    @Test func materialsOptions() throws {
        let command = try parse("materials --course 2 1 --course 2 --match TdE --match appello --ext .pdf --since 2026-09-01 --kind file --offset 3 --limit 200 --refresh")
        var expected = AgentCLIMaterialsRequest(courseIDs: [2, 1], refresh: true)
        expected.query = MaterialQuery(
            terms: ["TdE", "appello"], extensions: [".pdf"], since: Date(timeIntervalSince1970: 1_788_220_800),
            kind: .file, offset: 3, limit: 200)
        #expect(command == .materials(expected))
        var all = AgentCLIMaterialsRequest()
        all.query.since = Date(timeIntervalSince1970: 1_788_224_400)
        #expect(try parse("materials --all-enrolled --since 2026-09-01T01:00:00Z") == .materials(all))
    }

    @Test func downloadAndOperations() throws {
        #expect(try parse("download m:1:2:ab m:1:2:ab m:3:4:cd~2 --wait --dry-run")
            == .download(.init(ids: ["m:1:2:ab", "m:3:4:cd~2"], dryRun: true, wait: true)))
        #expect(try parse("operations") == .operations(id: nil, wait: false))
        let id = UUID()
        #expect(try parse("operations \(id.uuidString) --wait") == .operations(id: id, wait: true))
    }

    /// Everything outside the grammar is an argument error, the commands an agent must never have
    /// included (#600).
    @Test(arguments: [
        "", "unknown", "courses", "courses 12", "courses search", "courses search a b", "courses search a --limit 51",
        "courses info", "courses info 0", "courses info x", "courses info 1 2", "courses enrol", "courses enrol 1 --yes", "courses enrol 1 --key abc",
        "courses leave", "courses leave 1 --yes", "courses joined 1", "courses enable", "courses disable 1 2", "courses enable 1 --dry-run --dry-run",
        "materials", "materials --all-enrolled --course 1", "materials --course", "materials --course -1",
        "materials --all-enrolled --limit 201", "materials --all-enrolled --limit 1 --limit 2", "materials --all-enrolled --kind page",
        "materials --all-enrolled --since yesterday", "materials --all-enrolled --match", "materials --all-enrolled --match --refresh",
        "download", "download --wait", "download 12", "download m:0:1:a", "download m:1:2:a --to /tmp",
        "operations --wait", "operations nope",
        "conflicts resolve 1 --use-remote", "conflicts resolve 1 --keep-local", "trash m:1:2:3", "settings set root /tmp",
        "sign-in", "sign-out", "settings set agent-access true",
    ])
    func rejected(_ line: String) {
        #expect(throws: CLIArgumentError.self) { try parse(line) }
    }

    @Test func argumentsAreAJSONArrayWithinTheLimits() throws {
        #expect(try AgentCLICommand.arguments(fromJSON: Data(#"["courses","search","analisi 2"]"#.utf8)) == ["courses", "search", "analisi 2"])
        for text in ["", "{}", "[1]", #""materials""#] {
            #expect(throws: AgentCLIError.invalidArguments) { try AgentCLICommand.arguments(fromJSON: Data(text.utf8)) }
        }
        #expect(throws: AgentCLIError.tooManyArguments) {
            try AgentCLICommand.arguments(fromJSON: JSONEncoder().encode(Array(repeating: "a", count: 257)))
        }
        #expect(throws: AgentCLIError.tooManyArguments) {
            try AgentCLICommand.arguments(fromJSON: JSONEncoder().encode([String(repeating: "a", count: 65_536)]))
        }
    }

    @Test func errorTable() {
        let table: [(AgentCLIError, String, Int32)] = [
            (.invalidArguments, "invalid_arguments", 2), (.tooManyArguments, "limit_exceeded", 2),
            (.agentAccessDisabled, "agent_access_disabled", 1), (.signInExpired, "sign_in_expired", 1),
            (.credentialUnavailable, "credential_unavailable", 1), (.notFound, "not_found", 1),
            (.notEnrolled, "not_enrolled", 1), (.enrolmentUnavailable, "enrolment_unavailable", 1), (.pageNotOpened, "page_not_opened", 1),
            (.rateLimited(retryAfter: 7), "rate_limited", 1), (.offline, "offline", 1),
            (.serviceUnavailable, "service_unavailable", 1), (.incompatibleResponse, "incompatible_response", 1),
            (.stateChanged, "state_changed", 4), (.cancelled, "cancelled", 4), (.busy, "busy", 1),
            (.limitExceeded, "limit_exceeded", 1), (.destinationRefused(.insideSyncRoot), "destination_refused", 1),
            (.folderUnavailable, "folder_unavailable", 1), (.notReady, "not_ready", 1), (.saveFailed, "save_failed", 1),
        ]
        for (error, code, exitCode) in table {
            #expect(error.code == code)
            #expect(error.exitCode == exitCode)
        }
    }

    @Test func errorDocument() {
        let response = AgentCLIResponse.failure(.rateLimited(retryAfter: 7), language: .english)
        #expect(String(decoding: response.json, as: UTF8.self)
            == #"{"error":{"code":"rate_limited","message":"Too many requests. Wait and run the same command without --refresh: what was already read is kept for a few minutes.","retryAfter":7},"schemaVersion":1}"#)
    }

    @Test func requestLimitsOverSlidingWindows() throws {
        var throttle = AgentCLIThrottle()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        for _ in 0..<60 { try throttle.record(at: start) }
        #expect(throws: AgentCLIError.rateLimited(retryAfter: 45)) { try throttle.record(at: start + 15) }
        for minute in 1..<10 {
            for _ in 0..<60 { try throttle.record(at: start + Double(minute * 60)) }
        }
        // 600 in the hour: the first leaves it 3600 s after it was sent.
        #expect(throws: AgentCLIError.rateLimited(retryAfter: 3_000)) { try throttle.record(at: start + 600) }
        try throttle.record(at: start + 3_600)
        // A clock set back drops what is now in the future.
        try throttle.record(at: start - 10)
    }
}

/// `help` (#985): what asks for it, and that the table explains the whole grammar.
extension AgentCLIGrammarTests {
    private struct Request: Decodable {
        let arguments: [String]
        let topic: String?
    }

    /// `CliTests.cs` reads the same file, so both programs take the same words as a request for help.
    @Test func requestsForHelpAreTheOnesBothProgramsKnow() throws {
        let file = repositoryRoot.appendingPathComponent("windows/app/BeepBar.Tests/Fixtures/cli-help-requests.json")
        let requests = try JSONDecoder().decode([Request].self, from: Data(contentsOf: file))
        #expect(requests.count > 30)
        for request in requests {
            #expect(CLIHelp.topic(in: request.arguments, host: .windows) == request.topic, "\(request.arguments)")
            #expect(CLIHelp.topic(in: request.arguments, host: .mac) == request.topic, "\(request.arguments)")
            // Whatever is not a request for help reaches the grammar unchanged.
            #expect((CLIHelp.response(to: request.arguments, host: .windows, language: .english) == nil) == (request.topic == nil))
        }
        #expect(try parse("materials --all-enrolled --match -h") == .materials({
            var all = AgentCLIMaterialsRequest()
            all.query.terms = ["-h"]
            return all
        }()))
    }

    @Test(arguments: [CLIHelp.Host.mac, .windows]) func everyCommandIsExplained(_ host: CLIHelp.Host) throws {
        let entries = CLIHelp.entries(for: host)
        let agent = entries.filter(\.needsAgentAccess).map(\.usage)
        #expect(agent == (host == .mac ? AgentCLI.agentCommandSyntax : AgentCLI.commandSyntax))
        for entry in entries {
            for language in AppLanguage.allCases {
                #expect(!entry.summary.text(for: language).isEmpty)
                let arguments = ["help"] + entry.name.split(separator: " ").map(String.init)
                let answer = try #require(CLIHelp.response(to: arguments, host: host, language: language))
                #expect(answer.exitCode == 0)
                let commands = try #require(try cliObject(answer)["commands"] as? [[String: Any]])
                #expect(commands.contains { $0["usage"] as? String == entry.usage }, "\(entry.usage)")
            }
            // Every option and value the usage names has its meaning.
            let named = entry.usage.dropFirst(entry.name.count).split { " []()|.".contains($0) }.map(String.init)
            let explained = Set(entry.options.flatMap { $0.name.split { " .".contains($0) }.map(String.init) } + ["file", "link"])
            if entry.name != "help" { #expect(Set(named).isSubset(of: explained), "\(entry.usage)") }
        }
    }

    @Test func examplesAreAcceptedByTheGrammar() throws {
        for entry in CLIHelp.entries(for: .windows) where entry.needsAgentAccess {
            for example in entry.examples {
                // Double quotes hold an argument together, as in a shell.
                let arguments = example.split(separator: "\"", omittingEmptySubsequences: false).enumerated().flatMap { index, part in
                    index % 2 == 1 ? [String(part)] : part.split(separator: " ").map(String.init)
                }
                #expect(throws: Never.self, "\(example)") { try AgentCLICommand(arguments) }
            }
        }
    }

    @Test func anUnknownTopicListsTheKnownOnes() throws {
        for host in [CLIHelp.Host.mac, .windows] {
            let answer = try #require(CLIHelp.response(to: ["help", "nonsense"], host: host, language: .english))
            #expect(answer.exitCode == 2)
            let error = try #require(try cliObject(answer)["error"] as? [String: Any])
            #expect(error["code"] as? String == "invalid_arguments")
            let allowed = try #require(error["allowed"] as? [String])
            #expect(allowed == CLIHelp.topics(for: host))
            #expect(allowed.contains("courses") && allowed.contains("courses search"))
            #expect(allowed.contains("doctor") == (host == .mac))
        }
    }
}
