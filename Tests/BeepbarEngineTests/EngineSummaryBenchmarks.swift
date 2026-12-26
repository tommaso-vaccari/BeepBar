import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// On-demand measurements of the saved Activity summary (docs/benchmarks.md, "Persisted Activity
/// summary save" and "restore"), moved from the app tests with the code they measure (#465). Synthetic
/// details, ids of the coordinator's `course:module:/folder:name` form.
struct EngineSummaryBenchmarks {
    private static func summary(details: Int, courses: Int, completedAt: Date) -> SyncCompletionSummary {
        let perCourse = (0..<courses).map { index -> CourseSyncCount in
            let course = index + 1
            let items = stride(from: index, to: details, by: courses).map { SyncedItem(id: "\(course):100:/:file-\($0).pdf", name: "file-\($0).pdf", kind: .added) }
            return CourseSyncCount(courseID: Int64(course), courseFolder: "Course \(course)", added: items.count, updated: 0, items: items)
        }
        let progress = SyncProgress(completed: details, total: details, added: details, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0, perCourse: perCourse)
        return SyncCompletionSummary(progress: progress, completedAt: completedAt)
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    /// `encode` and `writes` (a throwaway preferences file) alone, and `off_main_encode` as a run pays it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BEEPBAR_PERSIST_BENCHMARK"] == "1"))
    func benchmarkSummaryPersist() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("EngineSummaryBench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try #require(UserDefaults(suiteName: folder.appendingPathComponent("defaults").path))
        let runs = 5
        for details in [0, 1000, 5000, 15000] {
            var samples: [String: [Double]] = [:]
            var bytes = 0
            // One warm-up, then `runs` samples, each with its own date as every real sync has.
            for run in 0...runs {
                let parts = Self.summary(details: details, courses: details == 0 ? 0 : 10, completedAt: Date(timeIntervalSince1970: Double(run * 2 + 1)))
                var start = ContinuousClock.now
                let data = try JSONEncoder().encode(parts)
                let encodeEnd = ContinuousClock.now
                defaults.set(parts.completedAt.timeIntervalSince1970, forKey: "time")
                defaults.set(data, forKey: "summary")
                var timings = ["encode": Self.milliseconds(encodeEnd - start), "writes": Self.milliseconds(ContinuousClock.now - encodeEnd)]
                let next = Self.summary(details: details, courses: details == 0 ? 0 : 10, completedAt: Date(timeIntervalSince1970: Double(run * 2 + 2)))
                start = ContinuousClock.now
                let encoded = await EncodedSyncSummary.encode(next)
                timings["off_main_encode"] = Self.milliseconds(ContinuousClock.now - start)
                #expect(!encoded.encodedOnMainThread)
                #expect(try JSONDecoder().decode(SyncCompletionSummary.self, from: try #require(encoded.data)) == next)
                bytes = encoded.data?.count ?? 0
                guard run > 0 else { continue }
                for (name, value) in timings { samples[name, default: []].append(value) }
                print("PERSIST_BENCH details=\(details) bytes=\(bytes) " + timings.keys.sorted().map { "\($0)_ms=\(String(format: "%.3f", timings[$0]!))" }.joined(separator: " "))
            }
            func stats(_ values: [Double]) -> String {
                let sorted = values.sorted()
                // Nearest rank: with five samples the p95 is the maximum.
                let p95 = sorted[min(sorted.count - 1, Int((0.95 * Double(sorted.count)).rounded(.up)) - 1)]
                return String(format: "median=%.3f p95=%.3f", sorted[sorted.count / 2], p95)
            }
            print("PERSIST_SUMMARY details=\(details) bytes=\(bytes) runs=\(runs) " + ["encode", "writes", "off_main_encode"].map { "\($0)_ms[\(stats(samples[$0]!))]" }.joined(separator: " "))
        }
    }

    /// The engine's actual restore of a saved result.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BEEPBAR_RESTORE_BENCHMARK"] == "1"))
    func benchmarkSummaryRestore() async throws {
        for count in [1000, 15000] {
            let saved = Self.summary(details: count, courses: 1, completedAt: Date(timeIntervalSince1970: 123))
            let bytes = try JSONEncoder().encode(saved)
            for run in 0..<8 {
                let h = try await RunHarness.make()
                defer { h.remove() }
                EngineSettings.setLastSuccessfulSummary(bytes, in: h.install.fakes.settings, root: h.install.rootID)
                var start = ContinuousClock.now
                let decoded = try JSONDecoder().decode(SyncCompletionSummary.self, from: bytes)
                let decodeTime = ContinuousClock.now - start
                start = ContinuousClock.now
                _ = try JSONEncoder().encode(decoded)
                let encodeTime = ContinuousClock.now - start
                let written = h.install.fakes.settings.writes.count
                start = ContinuousClock.now
                await h.engine.restoreSyncResult()
                let elapsed = ContinuousClock.now - start
                #expect(h.snapshot.sync.summary == saved)
                if run > 0 { print("RESTORE_BENCH files=\(count) bytes=\(bytes.count) ms=\(Self.milliseconds(elapsed)) writes=\(h.install.fakes.settings.writes.count - written) decode_ms=\(Self.milliseconds(decodeTime)) encode_ms=\(Self.milliseconds(encodeTime))") }
            }
        }
    }
}
