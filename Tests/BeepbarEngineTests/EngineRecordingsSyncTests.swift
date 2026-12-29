import BeepbarCore
@testable import BeepbarEngine
import Testing

/// The lists read after a sync. Ported from the Mac's controller tests (#488).
extension EngineRecordingsTests {
    private func followUp(_ engine: BeepbarEngine) async {
        let events = await engine.refreshRecordings(after: .completed(conflicts: 0, failures: 0), trigger: .manual)
        await engine.publish(events, rejection: nil)
        await engine.settleRecordings()
    }

    /// What the earlier courses had is announced also when a later one ends the round (#190).
    @Test(arguments: [RecmanBrowserError.unavailable, .needsSignIn]) func aRoundCutShortStillAnnouncesWhatItFound(_ error: RecmanBrowserError) async throws {
        try await with { setup in
            let (engine, _) = await signedIn(setup)
            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("d", day: 4)]))
            setup.archive.answer(Self.other, .failure(error))
            await followUp(engine)
            let items = engine.snapshot().notifications.items.filter { $0.kind == .newRecordings }
            #expect(items.map(\.title.english) == ["1 new recording"])
        }
    }

    @Test func aSyncAsksNothingWithTheRecordingsOff() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            setup.archive.clear()
            await followUp(engine)
            #expect(setup.archive.seen.isEmpty)
        }
    }
}
