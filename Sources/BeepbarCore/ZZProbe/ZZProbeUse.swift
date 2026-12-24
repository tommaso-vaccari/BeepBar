// TEMP probe, removed before the PR.
func probeUseOverload() -> String {
    let value = probePick(1)
    let text: String = value
    return text
}
func probeUseConformance() -> String {
    let value = ProbeThing().probeName()
    let text: String = value
    return text
}
