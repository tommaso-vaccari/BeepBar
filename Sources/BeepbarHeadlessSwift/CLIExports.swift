// `beepbar_cli_execute` (#595): the one export for the agent CLI's grammar, a recorded exception to
// the typed commands (#440 D2). Confirming or denying an operation is not reachable from here.
// Contract: docs/windows-c-api.md, "Agent CLI".

import BeepbarEngine
import Foundation

/// C signature of `beepbar_cli_callback_t`: (context, exit code, JSON document).
public typealias AgentCLICallback = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?) -> Void

/// The host's callback and context, only handed back to the host.
private struct CLITarget: @unchecked Sendable {
    let callback: AgentCLICallback
    let context: UnsafeMutableRawPointer?
}

@_cdecl("beepbar_cli_execute")
public func beepbarCLIExecute(
    _ engine: UnsafeMutableRawPointer?, _ argvJSON: UnsafePointer<CChar>?, _ callback: AgentCLICallback?,
    _ context: UnsafeMutableRawPointer?
) -> Int32 {
    guard let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() || handle.isShuttingDown { return EngineStatus.state.rawValue }
    guard let callback, let arguments = EngineFactory.string(fromC: argvJSON) else { return EngineStatus.invalidArgument.rawValue }
    let target = CLITarget(callback: callback, context: context)
    let accepted = handle.cli.execute(Data(arguments.utf8)) { exitCode, json in
        String(decoding: json, as: UTF8.self).withCString { target.callback(target.context, exitCode, $0) }
    }
    return (accepted ? EngineStatus.ok : EngineStatus.state).rawValue
}
