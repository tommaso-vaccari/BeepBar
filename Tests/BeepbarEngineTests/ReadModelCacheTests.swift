import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// B4 (#461): JSON is encoded once per generation, not per read; the largest model (a course with 500
/// files) encodes in at most 2 ms (opt-in benchmark, not a timing assertion in the parallel suite).
struct ReadModelCacheTests {
    @Test func repeatReadsAtOneGenerationEncodeOnce() {
        let cache = ReadModelCache()
        let snapshot = Fx.snapshot(generation: 5)
        var builds = 0
        let build = { () -> ReadModelJSON? in builds += 1; return ReadModels.build(.settings, snapshot: snapshot) }
        let first = cache.read(.settings, generation: 5, build: build)
        for _ in 0..<10 { #expect(cache.read(.settings, generation: 5, build: build) == first) }
        #expect(builds == 1 && cache.encodeCount == 1)
    }

    @Test func aNewGenerationEncodesAgainAndModelsAreKeptApart() {
        let cache = ReadModelCache()
        let a = cache.read(.settings, generation: 1) { ReadModels.build(.settings, snapshot: Fx.snapshot(generation: 1)) }
        let b = cache.read(.settings, generation: 2) { ReadModels.build(.settings, snapshot: Fx.snapshot(generation: 2)) }
        #expect(a != b && b?.contains("\"generation\":2") == true)
        _ = cache.read(.account, generation: 2) { ReadModels.build(.account, snapshot: Fx.snapshot(generation: 2)) }
        _ = cache.read(.course, arg: 101, generation: 2) { ReadModels.build(.course, arg: 101, snapshot: Fx.snapshot(generation: 2)) }
        _ = cache.read(.course, arg: 102, generation: 2) { ReadModels.build(.course, arg: 102, snapshot: Fx.snapshot(generation: 2)) }
        #expect(cache.encodeCount == 5)
    }

    @Test func anUnknownCourseIsCachedAsAbsent() {
        let cache = ReadModelCache()
        for _ in 0..<3 { #expect(cache.read(.course, arg: 9, generation: 1) { ReadModels.build(.course, arg: 9, snapshot: Fx.snapshot()) } == nil) }
        #expect(cache.encodeCount == 1)
    }

    @Test func cacheIsSafeUnderConcurrentReads() async {
        let cache = ReadModelCache()
        let snapshot = Fx.snapshot(generation: 3)
        await withTaskGroup(of: String?.self) { group in
            for _ in 0..<50 { group.addTask { cache.read(.home, generation: 3) { ReadModels.build(.home, snapshot: snapshot, inputs: Fx.homeInputs) } } }
            var seen = Set<String?>()
            for await value in group { seen.insert(value) }
            #expect(seen.count == 1)
        }
        #expect(cache.encodeCount == 1)
    }

    /// `BEEPBAR_READMODEL_BENCHMARK=1 swift test --filter ReadModelCacheTests/largestModelEncodeBenchmark` (docs/benchmarks.md).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BEEPBAR_READMODEL_BENCHMARK"] == "1"))
    func largestModelEncodeBenchmark() {
        let (snapshot, inputs) = Fx.largestCourse()
        let clock = ContinuousClock()
        var bytes = 0
        for _ in 0..<20 { bytes = ReadModels.build(.course, arg: 101, snapshot: snapshot, inputs: inputs)!.compact().utf8.count }  // warm-up
        func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15 }
        var total: [Double] = [], build: [Double] = []
        for _ in 0..<101 {
            var json: ReadModelJSON?
            let built = clock.measure { json = ReadModels.build(.course, arg: 101, snapshot: snapshot, inputs: inputs) }
            let encoded = clock.measure { bytes = json!.compact().utf8.count }
            build.append(ms(built)); total.append(ms(built) + ms(encoded))
        }
        total.sort(); build.sort()
        let median = total[total.count / 2], p95 = total[Int(Double(total.count) * 0.95)]
        print("READMODEL-BENCHMARK course(500 files): \(bytes) bytes, build+encode median \(median) ms, p95 \(p95) ms, build-only median \(build[build.count / 2]) ms (budget B4: 2 ms)")
        #expect(median <= 2, "B4 missed: median \(median) ms")
    }
}
