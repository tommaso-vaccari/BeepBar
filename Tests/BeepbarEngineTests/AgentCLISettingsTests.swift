@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// `settings` and `settings set` (#603): the allowlist, then the gates and effects on a real engine.
@Suite(.timeLimit(.minutes(2)))
struct AgentCLISettingsTests {
    private func allow(_ h: RunHarness) -> AgentCLI {
        h.install.fakes.settings.set(.bool(true), for: AgentCLI.allowedSettingsKey)
        return AgentCLI(
            engine: h.engine, database: h.install.database, downloadsFolder: FileManager.default.temporaryDirectory, logFile: nil,
            moodle: { _ in FakeMoodle() })
    }

    @Test func onlyTheAllowlistAndItsValuesParse() throws {
        #expect(AgentCLISetting.allCases.map(\.rawValue) == ["auto-sync", "sync-interval", "data-saver", "notifications"])
        #expect(try AgentCLICommand(["settings"]) == .settings)
        for setting in AgentCLISetting.allCases {
            for value in setting.values {
                #expect(try AgentCLICommand(["settings", "set", setting.rawValue, value]) == .setSetting(setting, value: value, dryRun: false))
                var settings = EngineSettings()
                settings.apply(try #require(setting.change(to: value)))
                #expect(setting.value(in: settings) == value, "what is written is what is read back")
            }
        }
        #expect(try AgentCLICommand(["settings", "set", "--dry-run", "data-saver", "on"]) == .setSetting(.dataSaver, value: "on", dryRun: true))
        var refused = [
            ["settings", "x"], ["settings", "--dry-run"], ["settings", "set"], ["settings", "set", "auto-sync"],
            ["settings", "set", "auto-sync", "true"], ["settings", "set", "auto-sync", "on", "off"],
            ["settings", "set", "sync-interval", "45"], ["settings", "set", "sync-interval", "1800"],
            ["settings", "get", "auto-sync"], ["settings", "set", "notifications", "off"],
            ["settings", "set", "notifications", "off", "--dry-run"],
        ]
        refused += ["agent-access", "root", "root-path", "site", "university", "language", "download-folder", "enabled-courses", "credential-expired"]
            .map { ["settings", "set", $0, "on"] }
        for arguments in refused {
            #expect(throws: AgentCLIError.invalidArguments, "\(arguments)") { try AgentCLICommand(arguments) }
        }
    }

    @Test func nothingIsReadOrWrittenWithAgentsOffOrWithoutAFolder() async throws {
        let world = World()
        #expect(try cliCode(await world.makeCLI().execute(["settings", "set", "auto-sync", "on"])) == "not_ready")
        #expect(await world.makeCLI().execute(["settings"]).exitCode == 0)
        world.context.isAllowed = false
        world.context.root = AgentCLIRoot(id: UUID(), path: "/synced")
        for arguments in [["settings"], ["settings", "set", "auto-sync", "on"]] {
            #expect(try cliCode(await world.makeCLI().execute(arguments)) == "agent_access_disabled")
        }
        #expect(world.settingChanges.isEmpty)
    }

    @Test func aChangeIsPublishedAndStoredAndADryRunIsNot() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let cli = allow(h)
        let generation = h.snapshot.generation

        #expect(try cliObject(await cli.execute(["settings", "set", "sync-interval", "30", "--dry-run"]))["changed"] as? Bool == true)
        #expect(try cliObject(await cli.execute(["settings", "set", "auto-sync", "off"]))["changed"] as? Bool == false)
        #expect(h.snapshot.generation == generation)

        #expect(await cli.execute(["settings", "set", "sync-interval", "30"]).exitCode == 0)
        #expect(h.snapshot.settings.autoSyncInterval == 1_800)
        #expect(h.snapshot.sync.schedule.intervalSeconds == 1_800)
        #expect(h.install.fakes.settings.value(EngineSettings.Key.autoSyncInterval) == .int(1_800))
    }

    @Test func notificationsCanOnlyBeTurnedOn() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let cli = allow(h)
        #expect(try cliCode(await cli.execute(["settings", "set", "notifications", "off"])) == "invalid_arguments")
        #expect(h.snapshot.settings.notificationsEnabled)

        #expect(h.engine.submit(.updateSettings([.notificationsEnabled(false)])) == .ok)
        await h.until { !$0.settings.notificationsEnabled }
        #expect(try cliObject(await cli.execute(["settings", "set", "notifications", "on"]))["changed"] as? Bool == true)
        #expect(h.snapshot.settings.notificationsEnabled)
    }

    @Test func automaticSyncDoesNotChangeDuringASync() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let cli = allow(h)
        let run = RunGate()
        h.runner.script { _, _ in try await run.wait(); return FakeSyncRunner.progress() }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.until { $0.sync.isActive }

        for arguments in [["auto-sync", "on"], ["sync-interval", "30"], ["sync-interval", "30", "--dry-run"]] {
            #expect(try cliCode(await cli.execute(["settings", "set"] + arguments)) == "busy")
        }
        // As in Settings, the others can be changed while a sync runs.
        #expect(await cli.execute(["settings", "set", "data-saver", "on"]).exitCode == 0)
        #expect(!h.snapshot.settings.autoSync && h.snapshot.settings.dataSaver)

        run.open()
        await h.until { $0.sync.recentRuns.count == 1 && !$0.sync.isActive }
    }

    @Test func anotherAccountEpochAndAQuitWriteNothing() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let epoch = h.snapshot.account.accountEpoch
        #expect(await h.engine.agentChangeSetting(.autoSync(true), accountEpoch: epoch + 1, apply: true).0 == .state)
        h.engine.requestShutdown()
        #expect(await h.engine.agentChangeSetting(.autoSync(true), accountEpoch: epoch, apply: true).0 == .state)
        #expect(h.install.fakes.settings.value(EngineSettings.Key.autoSync) == nil)
    }
}
