// 0.2 exports that slice 1 does not implement (#463). Each one is exported, so the symbol list is complete,
// and each returns an explicit status, never a silent success (contract: "An operation whose slice has not
// landed returns E_UNSUPPORTED"). Argument validation for these arrives with their slices.
//
// Precedence for every command: NULL engine gives E_INVALID_ARGUMENT, a call from inside the observer gives
// E_STATE, so does any command after request_shutdown returned OK, anything else gives E_UNSUPPORTED.

import BeepbarEngine
import Foundation

private func unsupportedCommand(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    guard let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() || handle.isShuttingDown { return EngineStatus.state.rawValue }
    return EngineStatus.unsupported.rawValue
}

@_cdecl("beepbar_account_complete_login")
public func beepbarAccountCompleteLogin(_ engine: UnsafeMutableRawPointer?, _ callbackURL: UnsafePointer<CChar>?) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_account_sign_out")
public func beepbarAccountSignOut(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_root_set")
public func beepbarRootSet(_ engine: UnsafeMutableRawPointer?, _ absolutePath: UnsafePointer<CChar>?) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_course_set_enabled")
public func beepbarCourseSetEnabled(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ enabled: Int32) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_course_rename_folder")
public func beepbarCourseRenameFolder(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ name: UnsafePointer<CChar>?) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_engine_sync_start")
public func beepbarEngineSyncStart(_ engine: UnsafeMutableRawPointer?, _ scope: Int32, _ courseID: Int64) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_engine_sync_cancel")
public func beepbarEngineSyncCancel(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_engine_notifications_ack")
public func beepbarEngineNotificationsAck(_ engine: UnsafeMutableRawPointer?, _ upToID: Int64) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_choice_resolve")
public func beepbarChoiceResolve(_ engine: UnsafeMutableRawPointer?, _ choiceID: UnsafePointer<CChar>?, _ option: Int32) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_settings_set_language")
public func beepbarSettingsSetLanguage(_ engine: UnsafeMutableRawPointer?, _ language: UnsafePointer<CChar>?) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_settings_set_auto_sync_enabled")
public func beepbarSettingsSetAutoSyncEnabled(_ engine: UnsafeMutableRawPointer?, _ enabled: Int32) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_settings_set_auto_sync_interval")
public func beepbarSettingsSetAutoSyncInterval(_ engine: UnsafeMutableRawPointer?, _ minutes: Int32) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_settings_set_data_saver")
public func beepbarSettingsSetDataSaver(_ engine: UnsafeMutableRawPointer?, _ enabled: Int32) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_settings_set_notifications_enabled")
public func beepbarSettingsSetNotificationsEnabled(_ engine: UnsafeMutableRawPointer?, _ enabled: Int32) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_settings_set_moodle_site")
public func beepbarSettingsSetMoodleSite(_ engine: UnsafeMutableRawPointer?, _ site: UnsafePointer<CChar>?) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_settings_set_onboarding_completed")
public func beepbarSettingsSetOnboardingCompleted(_ engine: UnsafeMutableRawPointer?, _ completed: Int32) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_host_tick")
public func beepbarHostTick(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_host_set_network")
public func beepbarHostSetNetwork(_ engine: UnsafeMutableRawPointer?, _ reachable: Int32, _ metered: Int32) -> Int32 {
    unsupportedCommand(engine)
}

@_cdecl("beepbar_host_set_power")
public func beepbarHostSetPower(_ engine: UnsafeMutableRawPointer?, _ lowPower: Int32) -> Int32 {
    unsupportedCommand(engine)
}
