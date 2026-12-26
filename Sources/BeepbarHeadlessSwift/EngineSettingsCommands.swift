// The `beepbar_settings_set_*` commands (#463). Same precedence as EngineCommands.swift. Each one queues one
// change; the engine persists it, and publishes SETTINGS only when the value differs.

import BeepbarCore
import BeepbarEngine
import Foundation

@_cdecl("beepbar_settings_set_language")
public func beepbarSettingsSetLanguage(_ engine: UnsafeMutableRawPointer?, _ language: UnsafePointer<CChar>?) -> Int32 {
    submit(to: engine) { EngineFactory.string(fromC: language).flatMap(AppLanguage.init(rawValue:)).map { .setLanguage($0.rawValue) } }
}

@_cdecl("beepbar_settings_set_auto_sync_enabled")
public func beepbarSettingsSetAutoSyncEnabled(_ engine: UnsafeMutableRawPointer?, _ enabled: Int32) -> Int32 {
    submit(to: engine) { boolean(enabled).map { .updateSettings([.autoSync($0)]) } }
}

/// The engine would turn an interval outside the set into the default, as for a stored value: the ABI refuses it.
@_cdecl("beepbar_settings_set_auto_sync_interval")
public func beepbarSettingsSetAutoSyncInterval(_ engine: UnsafeMutableRawPointer?, _ minutes: Int32) -> Int32 {
    submit(to: engine) {
        let seconds = Int(minutes) * 60
        return EngineSettings.automaticIntervals.contains(seconds) ? .updateSettings([.autoSyncInterval(seconds)]) : nil
    }
}

@_cdecl("beepbar_settings_set_data_saver")
public func beepbarSettingsSetDataSaver(_ engine: UnsafeMutableRawPointer?, _ enabled: Int32) -> Int32 {
    submit(to: engine) { boolean(enabled).map { .updateSettings([.dataSaver($0)]) } }
}

@_cdecl("beepbar_settings_set_notifications_enabled")
public func beepbarSettingsSetNotificationsEnabled(_ engine: UnsafeMutableRawPointer?, _ enabled: Int32) -> Int32 {
    submit(to: engine) { boolean(enabled).map { .updateSettings([.notificationsEnabled($0)]) } }
}

/// The engine refuses another site while an account is stored only when the command runs. The host is told
/// at once, from the last published state.
@_cdecl("beepbar_settings_set_moodle_site")
public func beepbarSettingsSetMoodleSite(_ engine: UnsafeMutableRawPointer?, _ site: UnsafePointer<CChar>?) -> Int32 {
    guard let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() || handle.isShuttingDown { return EngineStatus.state.rawValue }
    guard let id = EngineFactory.string(fromC: site), MoodleSite.all.contains(where: { $0.id == id }) else {
        return EngineStatus.invalidArgument.rawValue
    }
    let current = handle.engine.snapshot()
    if id != MoodleSite.site(id: current.settings.moodleSite).id,
       current.account.state != .notConnected || current.account.isAuthenticating {
        return EngineStatus.state.rawValue
    }
    return handle.engine.submit(.updateSettings([.moodleSite(id)])).rawValue
}

@_cdecl("beepbar_settings_set_onboarding_completed")
public func beepbarSettingsSetOnboardingCompleted(_ engine: UnsafeMutableRawPointer?, _ completed: Int32) -> Int32 {
    submit(to: engine) { boolean(completed).map { .updateSettings([.onboardingCompleted($0)]) } }
}
