public func probePick(_ value: Any) -> String { "any" }
public protocol ProbeNamed {}
extension ProbeNamed { public func probeName() -> String { "default" } }
public struct ProbeThing: ProbeNamed { public init() {} }
