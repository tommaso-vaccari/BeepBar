// 0.2 commands that reach the engine (#463).
//
// Precedence: NULL engine gives E_INVALID_ARGUMENT, a call from inside the observer and any
// command after request_shutdown give E_STATE, anything else is the engine's own synchronous answer.

import BeepbarEngine
import Foundation

func submit(_ command: EngineCommand, to engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(to: engine) { command }
}

/// For commands with arguments of their own: `command` runs after the handle checks, and nil means one
/// was invalid. Nothing here logs: an argument can carry a token.
func submit(to engine: UnsafeMutableRawPointer?, _ command: () -> EngineCommand?) -> Int32 {
    guard let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() || handle.isShuttingDown { return EngineStatus.state.rawValue }
    guard let command = command() else { return EngineStatus.invalidArgument.rawValue }
    return handle.engine.submit(command).rawValue
}

// MARK: Account

@_cdecl("beepbar_account_complete_login")
public func beepbarAccountCompleteLogin(_ engine: UnsafeMutableRawPointer?, _ callbackURL: UnsafePointer<CChar>?) -> Int32 {
    beepbarAccountCompleteLoginWithCookies(engine, callbackURL, nil)
}

/// The cookies are for the recordings (#849). The host passes what it read: which ones count is the engine's to say.
@_cdecl("beepbar_account_complete_login_with_cookies")
public func beepbarAccountCompleteLoginWithCookies(
    _ engine: UnsafeMutableRawPointer?, _ callbackURL: UnsafePointer<CChar>?, _ cookiesJSON: UnsafePointer<CChar>?
) -> Int32 {
    submit(to: engine) {
        guard let url = EngineFactory.string(fromC: callbackURL).flatMap({ URL(string: $0) }) else { return nil }
        guard cookiesJSON != nil else { return .completeLogin(callbackURL: url, cookies: []) }
        return EngineFactory.string(fromC: cookiesJSON).flatMap(EngineCookie.decode).map { .completeLogin(callbackURL: url, cookies: $0) }
    }
}

@_cdecl("beepbar_account_sign_out")
public func beepbarAccountSignOut(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.signOut, to: engine)
}

@_cdecl("beepbar_account_verify")
public func beepbarAccountVerify(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.verifyCredential, to: engine)
}

// MARK: Courses and root

@_cdecl("beepbar_root_set")
public func beepbarRootSet(_ engine: UnsafeMutableRawPointer?, _ absolutePath: UnsafePointer<CChar>?) -> Int32 {
    submit(to: engine) { EngineFactory.string(fromC: absolutePath).map { .setRoot($0) } }
}

/// The engine takes back the whole question; the host only names it, and an older one names nothing.
@_cdecl("beepbar_root_confirm")
public func beepbarRootConfirm(_ engine: UnsafeMutableRawPointer?, _ confirmationID: Int64) -> Int32 {
    guard let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() || handle.isShuttingDown { return EngineStatus.state.rawValue }
    guard let id = UInt64(exactly: confirmationID), id > 0 else { return EngineStatus.invalidArgument.rawValue }
    guard let question = handle.engine.snapshot().root.confirmation, question.generation == id else { return EngineStatus.state.rawValue }
    return handle.engine.submit(.confirmRootOwnership(question)).rawValue
}

@_cdecl("beepbar_course_refresh")
public func beepbarCourseRefresh(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.refreshCourses, to: engine)
}

@_cdecl("beepbar_course_set_enabled")
public func beepbarCourseSetEnabled(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ enabled: Int32) -> Int32 {
    submit(to: engine) { boolean(enabled).map { .setCourseEnabled(id: courseID, enabled: $0) } }
}

@_cdecl("beepbar_course_rename_folder")
public func beepbarCourseRenameFolder(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ name: UnsafePointer<CChar>?) -> Int32 {
    submit(to: engine) { EngineFactory.string(fromC: name).map { .renameCourseFolder(id: courseID, name: $0) } }
}

/// ABI booleans are exactly 0 or 1.
func boolean(_ value: Int32) -> Bool? {
    switch value {
    case 0: false
    case 1: true
    default: nil
    }
}

// MARK: Agent access

/// The only way to change "Allow agents": no command of the agent CLI does.
@_cdecl("beepbar_settings_set_agent_access")
public func beepbarSettingsSetAgentAccess(_ engine: UnsafeMutableRawPointer?, _ enabled: Int32) -> Int32 {
    submit(to: engine) { boolean(enabled).map { .updateSettings([.agentAccess($0)]) } }
}

/// NULL or empty is the default folder. No command of the agent CLI changes it either.
@_cdecl("beepbar_settings_set_agent_downloads")
public func beepbarSettingsSetAgentDownloads(_ engine: UnsafeMutableRawPointer?, _ path: UnsafePointer<CChar>?) -> Int32 {
    submit(to: engine) {
        guard path != nil else { return .updateSettings([.agentDownloadsDir(nil)]) }
        guard let path = EngineFactory.string(fromC: path), path.isEmpty || absolute(path) else { return nil }
        return .updateSettings([.agentDownloadsDir(path)])
    }
}

// MARK: Sync runs

@_cdecl("beepbar_engine_sync_start")
public func beepbarEngineSyncStart(_ engine: UnsafeMutableRawPointer?, _ scope: Int32, _ courseID: Int64) -> Int32 {
    submit(to: engine) {
        // BEEPBAR_SCOPE_ALL takes no course; BEEPBAR_SCOPE_COURSE takes one.
        switch (scope, courseID) {
        case (0, 0): .startSync(.all)
        case (1, 1...): .startSync(.course(courseID))
        default: nil
        }
    }
}

@_cdecl("beepbar_engine_sync_cancel")
public func beepbarEngineSyncCancel(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.cancelSync, to: engine)
}

// MARK: Choices and recovery

@_cdecl("beepbar_choice_resolve")
public func beepbarChoiceResolve(_ engine: UnsafeMutableRawPointer?, _ choiceID: UnsafePointer<CChar>?, _ option: Int32) -> Int32 {
    submit(to: engine) { EngineFactory.string(fromC: choiceID).map { .resolveChoice(choiceID: $0, option: Int(option)) } }
}

@_cdecl("beepbar_recovery_retry")
public func beepbarRecoveryRetry(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.retryRecovery, to: engine)
}

@_cdecl("beepbar_recovery_abandon_moves")
public func beepbarRecoveryAbandonMoves(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.abandonPendingMoves, to: engine)
}
