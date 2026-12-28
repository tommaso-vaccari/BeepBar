import BeepbarCore
@testable import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

/// What the quiet work of one account may not leave to the next. Ported from the Mac's warm-up and prepare tests (#488).
extension EngineRecordingsTests {
    enum Leaving: CaseIterable { case signOut, forget }

    private func leave(_ how: Leaving, _ engine: BeepbarEngine) {
        #expect(engine.submit(how == .signOut ? .signOut : .recordings(.forgetStudyData)) == .ok)
    }

    @Test(arguments: Leaving.allCases) func aWarmUpUnderWayEndsWithTheAccount(_ how: Leaving) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let gate = PlainGate()
            setup.archive.holdWarm(gate)
            setup.archive.clear()
            #expect(engine.submit(.recordings(.warmUp(.menuOpened, appIsActive: true, pageIsVisible: false))) == .ok)
            await setup.archive.wait(for: "warm")
            let waits = engine.snapshot().waitsCompleted
            leave(how, engine)
            // Commands run in order: a counted wait says the engine has handled the one before it. Without it the
            // warm-up can be released while the account is still there.
            #expect(engine.submit(.wait(until: .distantPast)) == .ok)
            await untilSnapshot(engine, recorder) { $0.waitsCompleted > waits }
            if how == .signOut { await until(engine, recorder) { $0.access == .off } }
            gate.open()
            await engine.settleRecordings()
            #expect(!setup.archive.seen.contains("renew") && setup.archive.seen.last == "close")
        }
    }

    /// A lecture made ready for one account is gone with it: the next never plays it.
    @Test(arguments: Leaving.allCases) func aPreparedLectureGoesWithTheAccount(_ how: Leaving) async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.archive.answerPrepare(.success(Self.stream("prepared")))
            #expect(engine.submit(.recordings(.intent(.lecturePage, lessonID: Self.identity("a")))) == .ok)
            await until(engine, recorder) { $0.prepared != nil }
            await engine.settleRecordings()
            leave(how, engine)
            await until(engine, recorder) { $0.prepared == nil }
            await engine.settleRecordings()
        }
    }

    /// Cookies of a new sign-in waiting to be used are never warmed over with the saved session.
    @Test func aWaitingSignInIsNotWarmedOver() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            #expect(await run(.offerSession(cookies: [Self.cookie("WEBEEP")], owner: 1), engine, recorder) == nil)
            await engine.settleRecordings()
            setup.archive.clear()
            // A signal publishes nothing: the wait says when it has been handled.
            let waits = engine.snapshot().waitsCompleted
            #expect(engine.submit(.recordings(.warmUp(.menuOpened, appIsActive: true, pageIsVisible: false))) == .ok)
            #expect(engine.submit(.wait(until: .distantPast)) == .ok)
            await untilSnapshot(engine, recorder) { $0.waitsCompleted > waits }
            await engine.settleRecordings()
            #expect(setup.archive.seen.isEmpty)
        }
    }
}
