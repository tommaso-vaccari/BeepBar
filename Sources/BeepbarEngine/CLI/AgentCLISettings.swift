import BeepbarCore
import Foundation

// `settings` and `settings set` (#603). This enum is the whole allowlist: a setting without a case
// here can be neither read nor written by an agent. The agent switch, the folder, the university,
// sign-in and the download folder never get one.

enum AgentCLISetting: String, CaseIterable, Sendable {
    case autoSync = "auto-sync"
    /// In minutes.
    case syncInterval = "sync-interval"
    case dataSaver = "data-saver"
    case notifications

    /// What `settings set` accepts, which is also what `settings` answers.
    var values: [String] {
        switch self {
        case .syncInterval: EngineSettings.automaticIntervals.sorted().map { String($0 / 60) }
        case .autoSync, .dataSaver: ["on", "off"]
        // On only: keep-both runs without a confirmation because the user is notified of it
        // (#603), so an agent must not be able to silence the notice.
        case .notifications: ["on"]
        }
    }

    func value(in settings: EngineSettings) -> String {
        switch self {
        case .autoSync: settings.autoSync ? "on" : "off"
        case .syncInterval: String(settings.autoSyncInterval / 60)
        case .dataSaver: settings.dataSaver ? "on" : "off"
        case .notifications: settings.notificationsEnabled ? "on" : "off"
        }
    }

    /// The engine change for `value`; nil outside `values`, so nothing is left to the engine's
    /// fallback (which would turn an unknown interval into the default).
    func change(to value: String) -> SettingsChange? {
        guard values.contains(value) else { return nil }
        return switch self {
        case .autoSync: .autoSync(value == "on")
        case .syncInterval: Int(value).map { .autoSyncInterval($0 * 60) }
        case .dataSaver: .dataSaver(value == "on")
        case .notifications: .notificationsEnabled(value == "on")
        }
    }
}

extension AgentCLI {
    func settingsList() -> AgentCLIResponse {
        let settings = dependencies.settings()
        let items: [[String: Any]] = AgentCLISetting.allCases.map {
            ["key": $0.rawValue, "value": $0.value(in: settings), "values": $0.values]
        }
        return .success(["items": items, "total": items.count, "nextOffset": NSNull()])
    }

    /// `value` passed the grammar, so it has a change.
    func setSetting(_ setting: AgentCLISetting, to value: String, dryRun: Bool, in session: Session) async throws -> AgentCLIResponse {
        guard session.context.root != nil else { throw AgentCLIError.notReady }
        guard let change = setting.change(to: value) else { throw AgentCLIError.invalidArguments }
        let (status, changed) = await dependencies.changeSetting(change, session.scope.accountEpoch, !dryRun)
        switch status {
        case .ok: break
        case .busy: throw AgentCLIError.busy
        default: throw AgentCLIError.notReady
        }
        var payload: [String: Any] = ["key": setting.rawValue, "value": value, "changed": changed]
        if dryRun {
            payload["dryRun"] = true
            payload["confirmationRequired"] = false
        }
        return .success(payload)
    }
}

extension BeepbarEngine {
    /// `settings set` for the agent CLI: what `.updateSettings` does, with an answer. `changed` says
    /// whether the setting differs from what was asked; with `apply` false nothing is written.
    func agentChangeSetting(_ change: SettingsChange, accountEpoch: UInt64, apply: Bool) -> (EngineStatus, changed: Bool) {
        guard !state.isShutDown, !intake.isClosing, state.account.accountEpoch == accountEpoch,
              state.root.state == .authorized else { return (.state, false) }
        var new = state.settings
        new.apply(change)
        guard new != state.settings else { return (.ok, false) }
        if Self.changesAutomaticSync([change]), state.sync.isActive { return (.busy, false) }
        guard apply else { return (.ok, true) }
        _ = updateSettings([change])
        publish([.settings], rejection: nil)
        return (.ok, true)
    }
}
