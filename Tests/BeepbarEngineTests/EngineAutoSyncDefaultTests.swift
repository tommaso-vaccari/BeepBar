import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// A new installation gets automatic sync when onboarding completes; an existing one keeps what it had.
/// `platform.settings` is memory and nothing here waits on a clock.
@Suite(.timeLimit(.minutes(1)))
struct EngineAutoSyncDefaultTests {
    private typealias Key = EngineSettings.Key

    private struct App {
        let engine: BeepbarEngine
        let recorder = EventRecorder()

        init(_ fakes: FakePlatform) {
            engine = BeepbarEngine(config: EngineConfig(), platform: fakes.platform)
            engine.setObserver { [recorder] in recorder.record($0, $1) }
        }

        /// Submits, then a marker behind it: when the marker is published, the change has run.
        func submit(_ changes: [SettingsChange]) async {
            await send(.updateSettings(changes))
        }

        func send(_ command: EngineCommand) async {
            let marker = "/marker/\(UUID().uuidString)"
            #expect(engine.submit(command) == .ok)
            #expect(engine.submit(.updateSettings([.agentDownloadsDir(marker)])) == .ok)
            while !Task.isCancelled {
                let current = engine.snapshot()
                if current.settings.agentDownloadsDir == marker { return }
                await recorder.waitForGeneration(current.generation + 1)
            }
        }

        var settings: EngineSettings { engine.snapshot().settings }
    }

    @Test func aNewInstallationStartsWithAutomaticSyncEveryEightHours() async {
        let fakes = FakePlatform()
        let app = App(fakes)
        #expect(!app.settings.autoSync)
        await app.submit([.onboardingCompleted(true)])
        let settings = app.settings
        #expect(settings.autoSync && settings.autoSyncInterval == 28_800)
        #expect(fakes.settings.value(Key.autoSync) == .bool(true))
        #expect(!settings.dataSaver)
    }

    @Test(arguments: [true, false])
    func aStoredChoiceSurvivesOnboarding(_ stored: Bool) async {
        let fakes = FakePlatform()
        fakes.settings.set(.bool(stored), for: Key.autoSync)
        let app = App(fakes)
        await app.submit([.onboardingCompleted(true)])
        #expect(app.settings.autoSync == stored)
    }

    @Test func anUpgradeWithoutTheKeyStaysOff() async {
        let fakes = FakePlatform()
        fakes.settings.set(.bool(true), for: Key.onboardingCompleted)
        let app = App(fakes)
        // Both apps may say "completed" again; only the change from not completed counts.
        await app.submit([.onboardingCompleted(true)])
        #expect(!app.settings.autoSync)
        #expect(fakes.settings.value(Key.autoSync) == nil)
    }

    @Test func manualOnlyChosenBeforeAnyKeyExistsIsKeptWhenOnboardingRunsAgain() async {
        let fakes = FakePlatform()
        let app = App(fakes)
        await app.submit([.autoSync(false)])
        #expect(fakes.settings.value(Key.autoSync) == .bool(false))
        await app.submit([.onboardingCompleted(true)])
        await app.submit([.onboardingCompleted(false)])
        await app.submit([.onboardingCompleted(true)])
        #expect(!app.settings.autoSync)
    }

    @Test func turningItOffSurvivesSignOutAndAnotherRunOfOnboarding() async {
        let fakes = FakePlatform()
        let app = App(fakes)
        await app.submit([.onboardingCompleted(true)])
        await app.submit([.autoSync(false)])
        await app.send(.signOut)
        await app.submit([.onboardingCompleted(false)])
        await app.submit([.onboardingCompleted(true)])
        #expect(!app.settings.autoSync)
    }
}
