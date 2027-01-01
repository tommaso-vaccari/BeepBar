import BeepbarEngine
import Foundation
import Testing

/// What every `SettingsStore` must do, run by `JSONSettingsStoreTests` and `UserDefaultsSettingsStoreTests` (#1049).
/// Two test targets cannot share a source and a target of its own would be one more folder that `verify.sh`
/// counts as a test run, so this file is in both (BeepbarEngineTests/Fakes, BeepbarAppTests/Support), byte for
/// byte: `UserDefaultsSettingsStoreTests.theContractIsTheSameInBothTargets` fails when they differ.
///
/// `open` opens the same storage again at each call, as a relaunch would. That storage starts with
/// `foreignKey` only, holding a value no `SettingValue` can represent.
enum SettingsStoreContract: String, CaseIterable {
    case everyValueSurvivesReopening
    case aWholeDoubleKeepsItsNumber
    case aNewTypeReplacesAnEqualNumber
    case nilDeletesThatKeyOnly
    case listsTheStoredKeysAndAnswersEmptyForNone
    case aForeignValueIsListedIgnoredAndKept

    static let foreignKey = "contract.foreign"

    private static let values: [String: SettingValue] = [
        "string": .string("caffè / \"x\"\n"), "string.empty": .string(""),
        "true": .bool(true), "false": .bool(false),
        "one": .int(1), "zero": .int(0), "max": .int(.max), "min": .int(.min),
        "double": .double(1234.5), "negative": .double(-0.1),
        "data": .data(Data([0, 255, 7])), "data.empty": .data(Data()),
        "strings": .strings(["2", "", "1"]), "strings.empty": .strings([]),
    ]

    func check(_ open: () -> any SettingsStore) {
        let store = open()
        switch self {
        case .everyValueSurvivesReopening:
            for (key, value) in Self.values { store.set(value, for: key) }
            for (key, value) in Self.values { #expect(store.value(key) == value, "\(key)") }
            #expect(store.commit())
            let reopened = open()
            for (key, value) in Self.values { #expect(reopened.value(key) == value, "\(key)") }
            #expect(reopened.value("absent") == nil)

        case .aWholeDoubleKeepsItsNumber:
            store.set(.double(5), for: "whole")
            #expect(store.value("whole") == .double(5))
            #expect(store.commit())
            // JSON writes 5.0 as 5 and reads back an integer: whoever reads a Double accepts both.
            let value = open().value("whole")
            #expect(value == .double(5) || value == .int(5))

        case .aNewTypeReplacesAnEqualNumber:
            let changes: [(SettingValue, SettingValue)] = [
                (.int(1), .bool(true)), (.bool(true), .int(1)), (.int(0), .bool(false)), (.bool(false), .int(0)),
                (.int(1), .double(1)), (.double(1), .int(1)), (.double(0), .bool(false)),
            ]
            for (old, new) in changes {
                store.set(old, for: "number")
                store.set(new, for: "number")
                #expect(store.value("number") == new, "\(old) to \(new)")
            }
            #expect(store.commit())
            #expect(open().value("number") == .bool(false))

        case .nilDeletesThatKeyOnly:
            store.set(.int(1), for: "gone")
            store.set(.int(2), for: "gone.not")
            #expect(store.commit())
            store.set(nil, for: "gone")
            store.set(nil, for: "never-stored")
            #expect(store.value("gone") == nil)
            #expect(store.commit())
            let reopened = open()
            #expect(reopened.value("gone") == nil)
            #expect(reopened.value("gone.not") == .int(2))

        case .listsTheStoredKeysAndAnswersEmptyForNone:
            #expect(store.keys(withPrefix: "list.") == [], "none stored is not «cannot list», which is nil")
            for key in ["list.a", "list.b", "other.list."] { store.set(.bool(false), for: key) }
            store.set(nil, for: "list.b")
            #expect(store.keys(withPrefix: "list.") == ["list.a"])
            #expect(store.commit())
            #expect(open().keys(withPrefix: "list.") == ["list.a"])

        case .aForeignValueIsListedIgnoredAndKept:
            #expect(store.value(Self.foreignKey) == nil)
            #expect(store.keys(withPrefix: Self.foreignKey) == [Self.foreignKey], "a cleanup must find it")
            store.set(.int(1), for: "contract.other")
            #expect(store.commit())
            #expect(open().keys(withPrefix: Self.foreignKey) == [Self.foreignKey])
            store.set(nil, for: Self.foreignKey)
            #expect(store.commit())
            #expect(open().keys(withPrefix: "contract.") == ["contract.other"])
        }
    }
}
