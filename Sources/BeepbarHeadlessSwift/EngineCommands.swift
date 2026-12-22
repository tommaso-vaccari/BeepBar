// 0.2 commands that reach the engine (#463). The ones whose slice has not landed are in EngineUnsupported.swift.
//
// Same precedence as there: NULL engine gives E_INVALID_ARGUMENT, a call from inside the observer and any
// command after request_shutdown give E_STATE, anything else is the engine's own synchronous answer.

import BeepbarEngine
import Foundation

private func submit(_ command: EngineCommand, to engine: UnsafeMutableRawPointer?) -> Int32 {
    guard let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() || handle.isShuttingDown { return EngineStatus.state.rawValue }
    return handle.engine.submit(command).rawValue
}

@_cdecl("beepbar_recovery_retry")
public func beepbarRecoveryRetry(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.retryRecovery, to: engine)
}

@_cdecl("beepbar_recovery_abandon_moves")
public func beepbarRecoveryAbandonMoves(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.abandonPendingMoves, to: engine)
}
