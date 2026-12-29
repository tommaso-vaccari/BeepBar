import BeepbarCore
import BeepbarEngine
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
struct EngineSettingsIntegrationTests {
    @Test func settingsLiveInTheSnapshotAndEventsFireOnlyOnRealChanges() async {
        let fakes = FakePlatform()
        fakes.settings.set(.bool(true), for: EngineSettings.Key.dataSaver)
        fakes.settings.set(.string("en"), for: EngineSettings.Key.language)
        let engine = BeepbarEngine(config: EngineConfig(language: .italian), platform: fakes.platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        #expect(engine.snapshot().settings.dataSaver, "loaded before any command, read without waiting")
        #expect(engine.snapshot().language == .english)

        #expect(engine.submit(.updateSettings([.autoSync(true), .autoSyncInterval(777)])) == .ok)  // 777 -> default
        #expect(engine.submit(.updateSettings([.autoSync(true)])) == .ok)  // no change
        #expect(engine.submit(.setLanguage("it")) == .ok)
        #expect(engine.submit(.setLanguage("it")) == .ok)  // no change
        await recorder.waitForGeneration(4)

        #expect(recorder.recorded.map(\.event) == [.settings, .status, .settings, .status])
        let s = engine.snapshot()
        #expect(s.settings.autoSync && s.settings.autoSyncInterval == 28_800 && s.settings.language == .italian)
        #expect(s.language == .italian)
        #expect(fakes.settings.writes.dropFirst(2).filter { $0 != EngineSettings.Key.legacyRootRecord } == [EngineSettings.Key.autoSync, EngineSettings.Key.language], "only changed keys are written")
    }
}
