// TEMP probe, removed before the PR.
func probePick(_ value: Any) -> String { "any" }
protocol ProbeNaming {}
extension ProbeNaming { func probeName() -> String { "default" } }
struct ProbeThing: ProbeNaming {}
