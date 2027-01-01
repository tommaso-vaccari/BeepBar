import Foundation

public enum SettingValue: Sendable, Equatable {
    case string(String)
    case bool(Bool)
    case int(Int)
    case double(Double)
    case data(Data)
    case strings([String])
}

/// Synchronous and backed by memory (UserDefaults on macOS, a private JSON file on Windows, #454),
/// so the engine can read a setting without suspending.
///
/// The two stores answer alike and do not promise alike (#1049; `SettingsStoreContract` in the tests runs on both):
///
/// |                 | UserDefaults (macOS)                         | JSON file (Windows)                              |
/// |-----------------|----------------------------------------------|--------------------------------------------------|
/// | `set` accepts   | every value; handed to the system at once    | every value, in memory; written within the delay |
/// | `commit()` true | nothing is buffered here. Not proof of disk  | the file was flushed and replaced, or had nothing to write |
/// | Failure         | none is ever reported                        | `false`: previous file intact, all of it retried by the next change, flush or commit. A file that could not be read is never written. NaN and infinity fail the whole write until replaced |
/// | Not guaranteed  | surviving a crash of the system or a power cut; `nil` from `value` after a deletion, where a global or registered default has that name | the type of a whole `Double`, read back as `Int`; surviving a power cut right after the replacement, which was never tried |
///
/// In both, a value of a shape `SettingValue` lacks reads as `nil`, is listed by `keys` and stays until it is set.
public protocol SettingsStore: Sendable {
    func value(_ key: String) -> SettingValue?
    /// `nil` removes the key.
    func set(_ value: SettingValue?, for key: String)
    /// The stored keys that start with `prefix`, of the app's own settings only; `nil` when the store
    /// cannot list its keys, which is not the same as `[]`: a cleanup must then name the keys itself.
    func keys(withPrefix prefix: String) -> [String]?
    /// Writes anything still pending to its backing storage. The engine calls it on shutdown.
    func flush()
    /// Writes now what the store still holds back and answers whether that succeeded: nothing is said erased or saved
    /// before (#918). How much a `true` proves depends on the store: see the table above.
    func commit() -> Bool
    /// Deletes the copies of the settings the store set aside, and answers whether none is left (#918).
    func eraseSetAside() -> Bool
}

extension SettingsStore {
    public func keys(withPrefix prefix: String) -> [String]? { nil }
    public func flush() {}
    // Stores without an engine-managed write buffer have no queued replacement to acknowledge. This `true` is not
    // proof that anything is stored: a store that can fail, or that buffers, must answer for itself (#1049).
    public func commit() -> Bool { flush(); return true }
    // A store that keeps no copy of its own.
    public func eraseSetAside() -> Bool { true }
}
