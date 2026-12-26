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
        let first = cache.read(.settings, snapshot: snapshot)
        for _ in 0..<10 { #expect(cache.read(.settings, snapshot: snapshot) == first) }
        #expect(cache.encodeCount == 1)
    }

    @Test func aNewGenerationEncodesAgainAndModelsAreKeptApart() {
        let cache = ReadModelCache()
        let a = cache.read(.settings, snapshot: Fx.snapshot(generation: 1))
        let b = cache.read(.settings, snapshot: Fx.snapshot(generation: 2))
        #expect(a != b && b?.contains("\"generation\":2") == true)
        let s2 = Fx.snapshot(generation: 2)
        _ = cache.read(.account, snapshot: s2)
        _ = cache.read(.course, arg: 101, snapshot: s2)
        _ = cache.read(.course, arg: 102, snapshot: s2)
        #expect(cache.encodeCount == 5)
    }

    @Test func aNewInputsRevisionAtTheSameGenerationRebuilds() {
        let cache = ReadModelCache()
        let snapshot = Fx.snapshot(generation: 4)
        var inputs = Fx.homeInputs
        let before = cache.read(.home, snapshot: snapshot, inputs: inputs)
        #expect(cache.read(.home, snapshot: snapshot, inputs: inputs) == before && cache.encodeCount == 1)
        inputs.lessons = []
        inputs.revision = 1
        let after = cache.read(.home, snapshot: snapshot, inputs: inputs)
        #expect(after != before && cache.encodeCount == 2)
        // The document's generation is still the snapshot's.
        #expect(after?.hasPrefix("{\"schemaVersion\":1,\"generation\":4,") == true)
    }

    @Test func aStaleReadNeverReplacesOrEvictsNewerEntries() {
        let cache = ReadModelCache()
        let newer = cache.read(.settings, snapshot: Fx.snapshot(generation: 9))
        _ = cache.read(.account, snapshot: Fx.snapshot(generation: 9))
        let stale = cache.read(.settings, snapshot: Fx.snapshot(generation: 3))
        #expect(stale?.contains("\"generation\":3") == true && newer?.contains("\"generation\":9") == true)
        // The newer entries are still served without a build.
        let count = cache.encodeCount
        #expect(cache.read(.settings, snapshot: Fx.snapshot(generation: 9)) == newer)
        #expect(cache.read(.account, snapshot: Fx.snapshot(generation: 9))?.contains("\"generation\":9") == true)
        #expect(cache.encodeCount == count)
        // An older inputs revision at the same generation is stale as well.
        var fresh = PresentationInputs(); fresh.revision = 2
        _ = cache.read(.home, snapshot: Fx.snapshot(generation: 9), inputs: fresh)
        let old = cache.read(.home, snapshot: Fx.snapshot(generation: 9), inputs: PresentationInputs())
        #expect(old != nil)
        let again = cache.encodeCount
        _ = cache.read(.home, snapshot: Fx.snapshot(generation: 9), inputs: fresh)
        #expect(cache.encodeCount == again)
    }

    @Test func anUnknownCourseIsCachedAsAbsent() {
        let cache = ReadModelCache()
        for _ in 0..<3 { #expect(cache.read(.course, arg: 9, snapshot: Fx.snapshot()) == nil) }
        #expect(cache.encodeCount == 1)
    }

    @Test func cacheIsSafeUnderConcurrentReads() async {
        let cache = ReadModelCache()
        let snapshot = Fx.snapshot(generation: 3)
        await withTaskGroup(of: String?.self) { group in
            for _ in 0..<50 { group.addTask { cache.read(.home, snapshot: snapshot, inputs: Fx.homeInputs) } }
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

    /// `HOME` carries every lesson of every card (#810), so it grows with the archives; no budget of its own.
    /// `BEEPBAR_READMODEL_BENCHMARK=1 swift test --filter ReadModelCacheTests/homeModelEncodeBenchmark` (docs/benchmarks.md).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BEEPBAR_READMODEL_BENCHMARK"] == "1"))
    func homeModelEncodeBenchmark() {
        let clock = ContinuousClock()
        func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15 }
        for (courses, perCourse) in [(6, 60), (20, 150)] {
            let (snapshot, inputs) = Fx.largeHome(courses: courses, lessonsPerCourse: perCourse)
            var bytes = 0
            for _ in 0..<20 { bytes = ReadModels.build(.home, snapshot: snapshot, inputs: inputs)!.compact().utf8.count }  // warm-up
            var total: [Double] = [], build: [Double] = []
            for _ in 0..<101 {
                var json: ReadModelJSON?
                let built = clock.measure { json = ReadModels.build(.home, snapshot: snapshot, inputs: inputs) }
                let encoded = clock.measure { bytes = json!.compact().utf8.count }
                build.append(ms(built)); total.append(ms(built) + ms(encoded))
            }
            total.sort(); build.sort()
            print("READMODEL-BENCHMARK home(\(courses) courses x \(perCourse) lessons): \(bytes) bytes, build+encode median \(total[total.count / 2]) ms, p95 \(total[Int(Double(total.count) * 0.95)]) ms, build-only median \(build[build.count / 2]) ms")
        }
    }
}
