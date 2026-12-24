// The host's timer and OS signals (#463). The engine owns the schedule policy; these only tell it what
// the host saw.

import BeepbarEngine
import Foundation

@_cdecl("beepbar_host_tick")
public func beepbarHostTick(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.hostTick, to: engine)
}

@_cdecl("beepbar_host_set_network")
public func beepbarHostSetNetwork(_ engine: UnsafeMutableRawPointer?, _ reachable: Int32, _ metered: Int32) -> Int32 {
    report(to: engine) { handle in
        guard let reachable = boolean(reachable), let metered = boolean(metered) else { return .invalidArgument }
        guard let network = handle.hostNetwork else { return .unsupported }
        network.report(NetworkSnapshot(isReachable: reachable, constraint: metered ? .metered : .none))
        return .ok
    }
}

@_cdecl("beepbar_host_set_power")
public func beepbarHostSetPower(_ engine: UnsafeMutableRawPointer?, _ lowPower: Int32) -> Int32 {
    report(to: engine) { handle in
        guard let lowPower = boolean(lowPower) else { return .invalidArgument }
        guard let power = handle.hostPower else { return .unsupported }
        power.report(lowPower: lowPower)
        return .ok
    }
}

/// The handle checks every command makes, for the reports that do not go through the command queue:
/// the value must be in place before the tick the host sends next.
private func report(to engine: UnsafeMutableRawPointer?, _ apply: (EngineHandle) -> EngineStatus) -> Int32 {
    guard let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() || handle.isShuttingDown { return EngineStatus.state.rawValue }
    return apply(handle).rawValue
}
