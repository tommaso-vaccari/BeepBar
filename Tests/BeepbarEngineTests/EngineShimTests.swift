#if os(Windows)
import BeepbarCore
import BeepbarEngine
import Foundation
import Testing
@testable import BeepbarHeadlessSwift

/// The C ABI shim (#463). Only Windows creates an engine. The engine slot is process-wide, so the
/// suite is serialized; no other suite creates an engine through the ABI.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct EngineShimTests {
    @Test func createMakesANewDataDirectoryUserOnly() async throws {
        let base = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let app = base.appendingPathComponent("app", isDirectory: true)

        let engine = try #require(create(try config(app: app, logs: base.appendingPathComponent("logs"))).engine)
        try expectOnlyUserCanAccess(app)
        await destroyAndWaitForRelease(engine)
    }

    @Test func theSlotStaysHeldUntilTheDestroyedEngineIsReleased() async throws {
        let base = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let json = try config(app: base.appendingPathComponent("app"), logs: base.appendingPathComponent("logs"))
        let first = try #require(create(json).engine)
        // Stands in for engine work that outlives `destroy`.
        var held: BeepbarEngine? = try #require(engineHandle(first)).engine
        beepbarEngineDestroy(first)

        withExtendedLifetime(held) {
            let refused = create(json)
            #expect(refused.engine == nil)
            #expect(refused.status == EngineStatus.busy.rawValue)
        }
        held = nil
        await waitForFreeSlot()

        let second = create(json)
        #expect(second.status == EngineStatus.ok.rawValue)
        await destroyAndWaitForRelease(try #require(second.engine))
    }

    /// The engine emits no command event in slice 1, so the gate delivers one here, synchronously.
    @Test func callsFromInsideTheObserverAreRefusedAndChangeNothing() async throws {
        let base = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let json = try config(app: base.appendingPathComponent("app"), logs: base.appendingPathComponent("logs"))
        let engine = try #require(create(json).engine)
        let probe = ObserverProbe(engine: engine)
        let context = Unmanaged.passUnretained(probe).toOpaque()
        #expect(beepbarEngineSetObserver(engine, reentrantObserver, context) == EngineStatus.ok.rawValue)

        try #require(engineHandle(engine)).gate.deliver(.settings, 1)

        #expect(probe.calls == 1)
        #expect(probe.statuses == Array(repeating: EngineStatus.state.rawValue, count: 6))
        #expect(probe.readLeftNull)
        // The same command outside the observer: not refused for state. The engine survived `destroy`.
        #expect(beepbarAccountSignOut(engine) == EngineStatus.unsupported.rawValue)
        #expect(create(json).status == EngineStatus.busy.rawValue)
        withExtendedLifetime(probe) {}
        await destroyAndWaitForRelease(engine)
    }

    /// The recovery commands return the engine's own answer (#582).
    @Test func recoveryCommandsReturnTheEnginesAnswer() async throws {
        #expect(beepbarRecoveryRetry(nil) == EngineStatus.invalidArgument.rawValue)
        #expect(beepbarRecoveryAbandonMoves(nil) == EngineStatus.invalidArgument.rawValue)
        let h = try await RunHarness.make()
        defer { h.remove() }
        let engine = Unmanaged.passRetained(EngineHandle(engine: h.engine, gate: EngineObserverGate())).toOpaque()
        defer { Unmanaged<EngineHandle>.fromOpaque(engine).release() }
        #expect(beepbarRecoveryRetry(engine) == EngineStatus.state.rawValue, "nothing is blocked")

        h.runner.script { _, _ in throw PendingCourseFolderRenameError() }
        await h.runToEnd(ends: 1)
        #expect(beepbarRecoveryAbandonMoves(engine) == EngineStatus.state.rawValue, "no module move is pending")
        // The retry fails with a module move pending, so without a shutdown both commands would be accepted again.
        h.runner.setPendingModuleMoves(true)
        h.runner.failRecover([FakeSyncRunner.Injected()])
        let gate = PlainGate()
        h.runner.holdRecover(gate)
        try #require(beepbarRecoveryRetry(engine) == EngineStatus.ok.rawValue)
        for await _ in h.runner.recoverHeld { break }
        #expect(beepbarRecoveryRetry(engine) == EngineStatus.busy.rawValue)
        gate.open()
        await h.until { !$0.choices.isRecovering && $0.courses.recoveryBlocked && $0.choices.hasPendingModuleMoves }

        #expect(beepbarEngineRequestShutdown(engine) == EngineStatus.ok.rawValue)
        #expect(beepbarRecoveryRetry(engine) == EngineStatus.state.rawValue)
        #expect(beepbarRecoveryAbandonMoves(engine) == EngineStatus.state.rawValue)
    }

    @Test func noCallbackAfterTheObserverIsCleared() async throws {
        let base = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let engine = try #require(create(try config(app: base.appendingPathComponent("app"), logs: base.appendingPathComponent("logs"))).engine)
        let probe = ObserverProbe(engine: engine)
        // The gate alone: holding the handle would keep the engine, and so the slot, alive past `destroy`.
        let gate = try #require(engineHandle(engine)).gate
        #expect(beepbarEngineSetObserver(engine, countingObserver, Unmanaged.passUnretained(probe).toOpaque()) == EngineStatus.ok.rawValue)
        gate.deliver(.settings, 1)
        #expect(probe.calls == 1)

        #expect(beepbarEngineSetObserver(engine, nil, nil) == EngineStatus.ok.rawValue)
        gate.deliver(.settings, 2)

        #expect(probe.calls == 1)
        withExtendedLifetime(probe) {}
        await destroyAndWaitForRelease(engine)
    }
}

/// Written by the observer on the test's own thread (`deliver` is synchronous).
private final class ObserverProbe {
    let engine: UnsafeMutableRawPointer
    var calls = 0
    var statuses: [Int32] = []
    var readLeftNull = false

    init(engine: UnsafeMutableRawPointer) { self.engine = engine }
}

private let countingObserver: EngineObserverCallback = { context, _, _ in
    guard let context else { return }
    Unmanaged<ObserverProbe>.fromOpaque(context).takeUnretainedValue().calls += 1
}

private let reentrantObserver: EngineObserverCallback = { context, _, _ in
    guard let context else { return }
    let probe = Unmanaged<ObserverProbe>.fromOpaque(context).takeUnretainedValue()
    probe.calls += 1
    var json: UnsafeMutablePointer<CChar>?
    probe.statuses = [
        beepbarEngineRead(probe.engine, ReadModelID.settings.rawValue, 0, &json),
        beepbarAccountSignOut(probe.engine),
        beepbarRecoveryRetry(probe.engine),
        beepbarRecoveryAbandonMoves(probe.engine),
        beepbarEngineSetObserver(probe.engine, nil, nil),
        beepbarEngineRequestShutdown(probe.engine),
    ]
    probe.readLeftNull = json == nil
    beepbarEngineDestroy(probe.engine)
}

extension EngineShimTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("beepbar-shim-\(UUID().uuidString)", isDirectory: true)
    }

    private func config(app: URL, logs: URL) throws -> String {
        let document: [String: Any] = [
            "schemaVersion": 1, "appDataDir": app.nativePath, "logDir": logs.nativePath, "language": "it", "channel": "stable",
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: document), as: UTF8.self)
    }

    private func create(_ config: String) -> (engine: UnsafeMutableRawPointer?, status: Int32) {
        var status: Int32 = 0
        let engine = beepbarEngineCreate(config, &status)
        return (engine, status)
    }

    /// The slot is released on whichever thread drops the old engine last; wait for that itself.
    private func destroyAndWaitForRelease(_ engine: UnsafeMutableRawPointer) async {
        beepbarEngineDestroy(engine)
        await waitForFreeSlot()
    }

    private func waitForFreeSlot() async {
        await withCheckedContinuation { continuation in
            EngineSlot.shared.whenFree { continuation.resume() }
        }
    }
}
#endif
