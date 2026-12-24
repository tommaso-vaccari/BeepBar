import BeepbarCore
import BeepbarEngine
import Foundation
import Testing

/// The engine slot stays claimed while anything can still write the data directory (#463). One test per
/// writer: hold its write on a gate, drop every other reference, the slot is busy; open the gate, it frees.
/// Each test has its own slot, so nothing here touches the process's one.
// Serialized: two tests block a cooperative-pool thread on a semaphore, and both at once can deadlock a small machine.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct EngineLeaseTests {
    @Test func aPendingScopeWriteHoldsTheSlot() async throws {
        let scopes = GatedCourseScopes(MemoryCourseScopes())
        scopes.holdNextUpserts(1)
        var started = scopes.started.makeAsyncIterator()
        try await holdsSlot(
            write: { platform in
                let store = try #require(platform.courseScopes)
                return Task { try? await store.upsertScope(SyncScope(rootID: UUID(), courseID: 1, displayName: "A", localFolder: "A", enabled: true)) }
            },
            environment: { $0.courseScopes = scopes },
            entered: { _ = await started.next() },
            open: { scopes.releaseUpsert() })
    }

    @Test func aPendingRootResolutionHoldsTheSlot() async throws {
        let access = SignallingRootAccess()
        try await holdsSlot(
            write: { platform in
                let root = try #require(platform.rootAccess)
                return Task { _ = try? await root.resolve(pickedPath: "/picked") }
            },
            environment: { $0.rootAccess = access },
            entered: { await access.waitUntilEntered() },
            open: { access.gate.open() })
    }

    @Test func aRunningSyncHoldsTheSlot() async throws {
        let runner = FakeSyncRunner()
        let gate = PlainGate()
        runner.script { _, _ in
            await gate.wait()
            return FakeSyncRunner.progress()
        }
        var started = runner.started.makeAsyncIterator()
        try await holdsSlot(
            write: { platform in
                let factory = try #require(platform.syncRunner)
                let adapter = factory(.polimi)
                let request = SyncRunRequest(rootID: UUID(), rootPath: "/root", token: "fake", targets: [], platformName: "WeBeep")
                return Task { _ = try? await adapter.synchronize(request, links: { _ in }, progress: { _ in }) }
            },
            environment: { $0.syncRunner = { _ in runner } },
            entered: { _ = await started.next() },
            open: { gate.open() })
    }

    @Test func aPendingFileActionHoldsTheSlot() async throws {
        let store = FakeMaterialsStore(files: [], undo: EngineMaterialsTests.renamed)
        let gate = PlainGate()
        store.holdActions(gate)
        try await holdsSlot(
            write: { platform in
                let materials = try #require(platform.materials)
                return Task { _ = try? await materials.perform(.downloadAgain("id"), rootID: UUID(), rootPath: "/root") }
            },
            environment: { $0.materials = store },
            entered: { for await _ in store.held { break } },
            open: { gate.open() })
    }

    @Test func aPendingLayoutMoveHoldsTheSlot() async throws {
        let store = FakeCourseFolders()
        let gate = PlainGate()
        store.holdMoves(gate)
        try await holdsSlot(
            write: { platform in
                let make = try #require(platform.courseFolders)
                let folders = make(.polimi)
                return Task { try? await folders.apply(Fx.organizePlan(), folder: "NAML", token: "fake", rootPath: "/root", check: {}, admit: {}, progress: { _, _ in }) }
            },
            environment: { $0.courseFolders = { _ in store } },
            entered: { for await _ in store.held { break } },
            open: { gate.open() })
    }

    @Test func aPendingModuleMoveHoldsTheSlot() async throws {
        let store = FakeCourseFolders()
        let gate = PlainGate()
        store.holdMoves(gate)
        try await holdsSlot(
            write: { platform in
                let make = try #require(platform.courseFolders)
                let folders = make(.polimi)
                return Task { try? await folders.applyModule(Fx.modulePlan(), folder: "NAML", token: "fake", rootPath: "/root") }
            },
            environment: { $0.courseFolders = { _ in store } },
            entered: { for await _ in store.held { break } },
            open: { gate.open() })
    }

    @Test func aPendingSettingsWriteHoldsTheSlot() async throws {
        let file = BlockingSettingsFile()
        try await holdsSlot(
            write: { platform in
                let settings = platform.settings
                settings.set(.bool(true), for: "key")
                return Task.detached { settings.flush() }
            },
            environment: { $0.settingsFile = file },
            entered: { await file.waitUntilEntered() },
            open: { file.open() })
    }

    @Test func aPendingCourseListWriteHoldsTheSlot() async throws {
        let directory = BlockingDirectory()
        defer { directory.remove() }
        try await holdsSlot(
            write: { platform in
                let store = try #require(platform.courseListCache)
                let identity = CourseListSnapshot.Identity(siteID: "polimi", rootID: UUID(), token: "fake")
                return Task.detached { _ = try? await store.save([remoteCourse(1, "A")], identity: identity) }
            },
            environment: { $0.courseListDirectory = { directory.wait() } },
            entered: { await directory.waitUntilEntered() },
            open: { directory.open() })
    }

    @Test func theResourceIsReleasedBeforeTheSlot() {
        let slot = EngineSlot()
        #expect(slot.claim())
        let seen = Flag()
        var leased: Leased<DeinitProbe>? = Leased(DeinitProbe { seen.value = slot.isHeld }, EngineSlotLease(slot))
        withExtendedLifetime(leased) {}
        leased = nil
        #expect(seen.value)
        #expect(slot.claim())
    }

    @Test func aSecondEngineIsBusyUntilTheFirstIsDestroyedAndAFailedCreateFreesTheSlot() async throws {
        let slot = EngineSlot()
        let failed = EngineFactory.make(language: .italian, slot: slot) { throw CocoaError(.fileWriteNoPermission) }
        #expect(failed.status == .io)
        let harness = ShimHarness(slot: slot)
        let engine = try harness.create()
        #expect(EngineFactory.make(language: .italian, slot: slot) { harness.environment }.status == .busy)
        await harness.destroyAndWaitForRelease(engine)
        #expect(slot.claim())
    }

    private func holdsSlot(
        write: (EnginePlatform) throws -> Task<Void, Never>,
        environment configure: (inout EngineEnvironment) -> Void,
        entered: () async -> Void, open: () -> Void
    ) async throws {
        let slot = EngineSlot()
        #expect(slot.claim())
        var environment = ShimHarness(slot: slot).environment
        configure(&environment)
        // The platform is a temporary of this call: afterwards only the write holds an adapter.
        let task = try write(environment.platform(leasedBy: EngineSlotLease(slot)))
        await entered()
        #expect(slot.isHeld)
        open()
        await task.value
        await withCheckedContinuation { continuation in slot.whenFree { continuation.resume() } }
        #expect(slot.claim())
    }
}

private extension Result where Success == EngineHandle, Failure == EngineCreateError {
    var status: EngineStatus { if case .failure(let error) = self { error.status } else { .ok } }
}

private final class Flag: @unchecked Sendable { var value = false }

private final class DeinitProbe: Sendable {
    let onDeinit: @Sendable () -> Void
    init(_ onDeinit: @escaping @Sendable () -> Void) { self.onDeinit = onDeinit }
    deinit { onDeinit() }
}

/// What a test's C observer and the forwarding saw, in order.
private final class Forwarded: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    var seen: [String] { lock.withLock { all } }
    func add(_ entry: String) { lock.withLock { all.append(entry) } }
}

@Suite struct EngineObserverForwardingTests {
    @Test func accountEventsReachTheCLIAndEveryEventReachesTheHost() {
        let seen = Forwarded()
        let gate = EngineObserverGate()
        gate.set({ context, code, generation in
            Unmanaged<Forwarded>.fromOpaque(context!).takeUnretainedValue().add("host \(code) \(generation)")
        }, context: Unmanaged.passUnretained(seen).toOpaque())
        let observer = EngineFactory.forwarding(to: gate) { seen.add("cli") }
        observer(.account, 1)
        observer(.courses, 2)
        #expect(seen.seen == ["cli", "host 4 1", "host 2 2"])
        gate.set(nil, context: nil)
    }
}
