import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Golden fixtures and schemas of the read models (#461). The fixtures live in
/// `docs/windows/contract/<model>/<state>.json`; `BEEPBAR_CONTRACT_RECORD=1` rewrites them, otherwise
/// any difference (or a missing or stale file) fails, byte for byte. Pure functions of values, off the
/// main actor, no clock.
struct ReadModelContractTests {
    static let root: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/windows/contract")
    static var recording: Bool { ProcessInfo.processInfo.environment["BEEPBAR_CONTRACT_RECORD"] == "1" }

    @Test func fixturesMatchTheRecordedBytes() throws {
        let entries = Fx.catalog
        var expected = Set<String>()
        var problems: [String] = []
        for entry in entries {
            expected.insert(entry.path)
            let url = Self.root.appendingPathComponent(entry.path)
            let bytes = Data(entry.json.pretty().utf8)
            if Self.recording {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: url)
            } else if let recorded = try? Data(contentsOf: url) {
                if recorded != bytes { problems.append("\(entry.path) differs (re-record with BEEPBAR_CONTRACT_RECORD=1 if the change is intended)") }
            } else {
                problems.append("\(entry.path) is not recorded")
            }
        }
        // A file nobody produces any more is a stale contract.
        let models = (try? FileManager.default.contentsOfDirectory(atPath: Self.root.path)) ?? []
        for dir in models where ReadModelID.allCases.contains(where: { $0.name == dir }) {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: Self.root.appendingPathComponent(dir).path)) ?? [] where !expected.contains("\(dir)/\(file)") {
                if Self.recording { try FileManager.default.removeItem(at: Self.root.appendingPathComponent("\(dir)/\(file)")) } else { problems.append("\(dir)/\(file) is stale") }
            }
        }
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
    }

    @Test func everyModelHasFixturesAndEveryFixtureMatchesItsSchema() throws {
        let entries = Fx.catalog
        for model in ReadModelID.allCases { #expect(entries.contains { $0.model == model }, "\(model.name) has no fixture") }
        for model in ReadModelID.allCases {
            let schemaURL = Self.root.appendingPathComponent("\(model.name).schema.json")
            let schema = try JSONSerialization.jsonObject(with: Data(contentsOf: schemaURL))
            let validator = SchemaValidator(root: schema)
            for entry in entries where entry.model == model {
                let value = try JSONSerialization.jsonObject(with: Data(entry.json.compact().utf8))
                #expect(validator.errors(value).isEmpty, "\(entry.path): \(validator.errors(value).joined(separator: "; "))")
            }
        }
    }

    @Test func documentsStartWithSchemaVersionThenGenerationAndAreDeterministic() {
        for entry in Fx.catalog {
            #expect(entry.json.compact().hasPrefix("{\"schemaVersion\":1,\"generation\":7,"), "\(entry.path)")
        }
        let a = Fx.catalog.map { $0.json.pretty() }
        #expect(a == Fx.catalog.map { $0.json.pretty() })
    }

    @Test func compactAndPrettyAreTheSameDocument() throws {
        for entry in Fx.catalog {
            let compact = try JSONSerialization.jsonObject(with: Data(entry.json.compact().utf8)) as? NSDictionary
            let pretty = try JSONSerialization.jsonObject(with: Data(entry.json.pretty().utf8)) as? NSDictionary
            #expect(compact != nil && compact == pretty, "\(entry.path)")
        }
    }

    @Test func fixturesHoldNoPlatformValues() {
        // Semantic ids only (#462): no colours, glyph names, geometry or file URLs.
        let banned = ["rgba", "SF", "Segoe", "CGRect", "file://", "systemImage", "\"color\"", "\"font\"", "\"frame\""]
        for entry in Fx.catalog {
            let text = entry.json.compact()
            for word in banned where text.contains(word) { Issue.record("\(entry.path) contains \(word)") }
        }
    }

    @Test func datesAreIso8601UtcWithZ() {
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00Z")
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: 1_000_000_000)) == "2001-09-09T01:46:40Z")
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: 951_782_400)) == "2000-02-29T00:00:00Z")
        #expect(ReadModelJSON.iso8601(Date(timeIntervalSince1970: -1)) == "1969-12-31T23:59:59Z")
        #expect(ReadModelJSON.iso8601(Fx.t0) == "2026-12-18T13:20:00Z")
    }

    @Test func absentValuesAreNullAndNeverOmitted() throws {
        let json = Fx.entry(.account, "x", Fx.snapshot(account: .notConnected)).json.compact()
        #expect(json == "{\"schemaVersion\":1,\"generation\":7,\"state\":\"notConnected\",\"displayName\":null,\"isAuthenticating\":false,\"feedback\":null,\"userId\":null}")
    }

    @Test func stringsAreEscaped() {
        #expect(ReadModelJSON.string("a\"b\\c\n\u{1}é").compact() == "\"a\\\"b\\\\c\\n\\u0001é\"")
    }

    @Test func unknownCourseHasNoDocument() {
        #expect(ReadModels.build(.course, arg: 999, snapshot: Fx.snapshot()) == nil)
    }

    @Test func languageDecidesTheTexts() {
        let it = ReadModels.build(.tour, snapshot: Fx.snapshot(language: .italian))!.compact()
        let en = ReadModels.build(.tour, snapshot: Fx.snapshot(language: .english))!.compact()
        #expect(it.contains("Benvenuto in BeepBar") && en.contains("Welcome to BeepBar") && it != en)
    }

    @Test func acknowledgedNotificationsLeaveThePendingList() {
        var inputs = PresentationInputs()
        inputs.notifications = [Fx.notification(1, "a", "a"), Fx.notification(2, "b", "b"), Fx.notification(3, "c", "c")]
        let before = ReadModels.build(.notifications, snapshot: Fx.snapshot(), inputs: inputs)!.compact()
        inputs.lastAcknowledgedNotificationID = 2
        let after = ReadModels.build(.notifications, snapshot: Fx.snapshot(), inputs: inputs)!.compact()
        #expect(before.contains("\"id\":1") && !after.contains("\"id\":1") && !after.contains("\"id\":2") && after.contains("\"id\":3"))
    }

    @Test func aChosenHueWinsOverTheAutomaticOne() {
        let s = Fx.snapshot()
        var inputs = PresentationInputs()
        #expect(ReadModels.hueIndex(102, s, inputs) == 1)
        inputs.chosenHues[102] = 7
        #expect(ReadModels.hueIndex(102, s, inputs) == 7)
        #expect(ReadModels.build(.courses, snapshot: s, inputs: inputs)!.compact().contains("\"hueIndex\":7"))
    }

    @Test func shellStateResolvesLikeTheMac() {
        func shell(_ phase: EngineSyncState, pending: Int = 0, saver: Bool = false, rec: Bool = true, polimi: Bool = false, toWatch: Int? = nil) -> ShellSyncState {
            ShellSyncState.resolve(.init(syncState: phase, dataSaverPaused: saver, pendingChoices: pending, recordingsEnabled: rec, polimiSignInNeeded: polimi, lessonsToWatch: toWatch))
        }
        #expect(shell(.syncing, pending: 3) == .syncing)
        #expect(shell(.needsFolder, pending: 3) == .nofolder)
        #expect(shell(.failed(.authenticationExpired)) == .webeep)
        #expect(shell(.readyUnchecked, pending: 1) == .pending)
        #expect(shell(.readyUnchecked, polimi: true) == .polimi)
        #expect(shell(.failed(.connectivity)) == .offline)
        #expect(shell(.readyUnchecked, saver: true) == .saver)
        #expect(shell(.partial(Fx.summary())) == .incomplete)
        #expect(shell(.readyUnchecked, rec: false) == .norec)
        let none = SyncCompletionSummary(completedAt: Fx.t0, added: 0, updated: 0, unchanged: 5, preservedLocal: 0, conflicts: 0, failures: 0)
        #expect(shell(.synced(none), toWatch: 0) == .caughtup)
        #expect(shell(.synced(Fx.summary()), toWatch: 0) == .ok)
    }
}

/// The JSON Schema subset the contract schemas use: `type` (name or list), `properties`, `required`,
/// `additionalProperties: false`, `items`, `enum`, `$ref` to `#/$defs/<name>`, `minimum`.
struct SchemaValidator {
    let root: Any
    func errors(_ value: Any) -> [String] {
        var out: [String] = []
        check(value, root, "$", &out)
        return out
    }

    private func resolve(_ schema: [String: Any]) -> [String: Any] {
        guard let ref = schema["$ref"] as? String, let defs = (root as? [String: Any])?["$defs"] as? [String: Any],
              let target = defs[String(ref.dropFirst("#/$defs/".count))] as? [String: Any] else { return schema }
        return target
    }

    private func typeName(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if let number = value as? NSNumber {
            if String(cString: number.objCType) == "c" { return "boolean" }
            return Double(number.int64Value) == number.doubleValue ? "integer" : "number"
        }
        if value is String { return "string" }
        if value is [Any] { return "array" }
        if value is [String: Any] { return "object" }
        return "unknown"
    }

    private func check(_ value: Any, _ raw: Any, _ path: String, _ out: inout [String]) {
        guard let rawSchema = raw as? [String: Any] else { out.append("\(path): bad schema"); return }
        let schema = resolve(rawSchema)
        let actual = typeName(value)
        if let type = schema["type"] {
            let allowed = (type as? [String]) ?? [type as? String ?? ""]
            if !(allowed.contains(actual) || (actual == "integer" && allowed.contains("number"))) { out.append("\(path): \(actual) is not \(allowed)"); return }
        }
        if let options = schema["enum"] as? [Any], !options.contains(where: { "\($0)" == "\(value)" }) { out.append("\(path): \(value) not in enum") }
        if let minimum = schema["minimum"] as? Double, let number = value as? Double, number < minimum { out.append("\(path): below minimum") }
        if let object = value as? [String: Any] {
            let properties = schema["properties"] as? [String: Any] ?? [:]
            for key in schema["required"] as? [String] ?? [] where object[key] == nil { out.append("\(path): missing \(key)") }
            for (key, child) in object {
                if let sub = properties[key] { check(child, sub, "\(path).\(key)", &out) }
                else if schema["additionalProperties"] as? Bool == false { out.append("\(path): unexpected \(key)") }
            }
        }
        if let array = value as? [Any], let items = schema["items"] {
            for (index, child) in array.enumerated() { check(child, items, "\(path)[\(index)]", &out) }
        }
    }
}
