import Testing
import BeepbarCore

@Test func probeOverloadResolution() { #expect(probeOverload() == "any") }
@Test func probeConformanceResolution() { #expect(probeConformance() == "default") }
