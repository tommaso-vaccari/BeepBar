// 0.2 commands that reach the engine (#463). The ones whose slice has not landed are in EngineUnsupported.swift.
//
// Same precedence as there: NULL engine gives E_INVALID_ARGUMENT, a call from inside the observer and any
// command after request_shutdown give E_STATE, anything else is the engine's own synchronous answer.

import BeepbarEngine
import Foundation

private func submit(_ command: EngineCommand, to engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(to: engine) { command }
}

/// For commands with arguments of their own: `command` runs after the handle checks, and nil means one
/// was invalid. Nothing here logs: an argument can carry a token.
private func submit(to engine: UnsafeMutableRawPointer?, _ command: () -> EngineCommand?) -> Int32 {
    guard let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() || handle.isShuttingDown { return EngineStatus.state.rawValue }
    guard let command = command() else { return EngineStatus.invalidArgument.rawValue }
    return handle.engine.submit(command).rawValue
}

// MARK: Account

/// The Polimi cookies the engine can carry are not part of this signature; they come with recordings.
@_cdecl("beepbar_account_complete_login")
public func beepbarAccountCompleteLogin(_ engine: UnsafeMutableRawPointer?, _ callbackURL: UnsafePointer<CChar>?) -> Int32 {
    submit(to: engine) {
        EngineFactory.string(fromC: callbackURL).flatMap { URL(string: $0) }.map { .completeLogin(callbackURL: $0, cookies: []) }
    }
}

@_cdecl("beepbar_account_sign_out")
public func beepbarAccountSignOut(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.signOut, to: engine)
}
