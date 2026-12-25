using System.Runtime.InteropServices;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>
/// Skips only when BEEPBAR_CORE_DIR is unset on a local run. Under CI ("CI" = "true") it never skips: the test body
/// then fails with a message, so a CI job that lost its Core folder cannot go green.
/// xunit v2 has no dynamic skip, so the attribute sets Skip.
/// </summary>
public sealed class FactRealCoreAttribute : FactAttribute
{
    public const string Variable = "BEEPBAR_CORE_DIR";
    public static bool InCi => Environment.GetEnvironmentVariable("CI") == "true";

    public FactRealCoreAttribute()
    {
        if (string.IsNullOrEmpty(Environment.GetEnvironmentVariable(Variable)) && !InCi)
            Skip = $"{Variable} is not set: no BeepbarCore.dll to load (CI sets it to a folder with the DLL, the Swift runtime and sqlite3.dll)";
    }
}

public class RealCoreTests
{
    // Registered once, and only when the variable is set. Scoped to the Interop assembly: only BeepbarCore is redirected.
    static RealCoreTests()
    {
        var dir = Environment.GetEnvironmentVariable(FactRealCoreAttribute.Variable);
        if (string.IsNullOrEmpty(dir)) return;
        NativeLibrary.SetDllImportResolver(typeof(BeepbarNative).Assembly, (name, _, _) =>
            name == "BeepbarCore" ? NativeLibrary.Load(Path.Combine(dir, "BeepbarCore.dll")) : 0);
    }

    [FactRealCore]
    public void RealCoreAbiVersionMatches()
    {
        Assert.False(string.IsNullOrEmpty(Environment.GetEnvironmentVariable(FactRealCoreAttribute.Variable)),
            $"{FactRealCoreAttribute.Variable} must name the folder with BeepbarCore.dll, the Swift runtime and sqlite3.dll (CI={FactRealCoreAttribute.InCi})");
        Assert.Equal(AbiCheck.Expected, new BeepbarNative().AbiVersion());
        Assert.Equal(AbiCheckResult.Compatible, AbiCheck.Run(new BeepbarNative(), out _));
    }

    /// <summary>The switch and the setter it must reach: everywhere else one of the two is a fake.</summary>
    [FactRealCore]
    public async Task AgentsAreOffUntilTheSwitchAllowsThem()
    {
        var home = Directory.CreateTempSubdirectory("beepbar-agents-");
        try
        {
            string config = JsonSerializer.Serialize(new { schemaVersion = 1, appDataDir = Path.Combine(home.FullName, "data"), logDir = Path.Combine(home.FullName, "logs"), language = "it", channel = "beta" });
            using var engine = Engine.Create(new BeepbarNative(), new PoolDispatcher(), TimeProvider.System, config, out int created);
            Assert.True(engine is not null, $"status {created}");
            var changed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            engine.EventReceived += _ => { if (Allowed()) changed.TrySetResult(); };
            Assert.False(Allowed());
            Assert.Equal(Status.Ok, engine.Set(EngineSetting.AgentAccess, 1));
            await changed.Task.WaitAsync(TimeSpan.FromSeconds(30));
            Assert.Equal(Status.Ok, engine.RequestShutdown());
            await engine.ShutdownReady.WaitAsync(TimeSpan.FromSeconds(30));

            bool Allowed() => engine.Read<SettingsModel>(0, out var settings) == Status.Ok && settings!.AgentAccess;
        }
        finally { Remove(home); }
    }

    /// <summary>The exports of the enrolment question and of the folder of the agents' downloads exist and take what the app sends.</summary>
    [FactRealCore]
    public async Task TheAgentsFolderIsSavedAndTheEnrolmentQuestionIsHosted()
    {
        var home = Directory.CreateTempSubdirectory("beepbar-agents-");
        try
        {
            string config = JsonSerializer.Serialize(new { schemaVersion = 1, appDataDir = Path.Combine(home.FullName, "data"), logDir = Path.Combine(home.FullName, "logs"), language = "it", channel = "beta" });
            using var engine = Engine.Create(new BeepbarNative(), new PoolDispatcher(), TimeProvider.System, config, out int created);
            Assert.True(engine is not null, $"status {created}");
            string chosen = Path.Combine(home.FullName, "Agenti è"), usual = Folder();
            var changed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            engine.EventReceived += _ => { if (Folder() == chosen) changed.TrySetResult(); };
            Assert.True(Path.IsPathFullyQualified(usual), usual);
            Assert.Equal(Status.InvalidArgument, engine.SetAgentDownloads("Agenti"));
            Assert.Equal(Status.Ok, engine.SetAgentDownloads(chosen));
            await changed.Task.WaitAsync(TimeSpan.FromSeconds(30));

            Assert.Equal(Status.Ok, engine.HostEnrolment(_ => { }, _ => false));
            Assert.Equal(Status.Ok, engine.AnswerEnrolment(Guid.NewGuid().ToString(), true, "chiave")); // nobody asked: nothing happens
            Assert.Equal(Status.InvalidArgument, engine.AnswerEnrolment("x", false, null));
            Assert.Equal(Status.Ok, engine.RequestShutdown());
            await engine.ShutdownReady.WaitAsync(TimeSpan.FromSeconds(30));

            string Folder() => engine.Read<SettingsModel>(0, out var settings) == Status.Ok ? settings!.AgentDownloadsDir : "";
        }
        finally { Remove(home); }
    }

    /// <summary><c>beepbar_engine_destroy</c> does not wait for the last work, which can still have the database open, and nothing says when it is over.</summary>
    private static void Remove(DirectoryInfo home)
    {
        Assert.True(SpinWait.SpinUntil(() =>
        {
            try { home.Delete(true); return true; }
            catch (IOException) { return false; }
        }, TimeSpan.FromSeconds(30)), $"{home.FullName} is still in use");
    }

    /// <summary>The Core refuses a read from inside its callback.</summary>
    private sealed class PoolDispatcher : IUiDispatcher
    {
        public bool TryEnqueue(Action action) => ThreadPool.QueueUserWorkItem(_ => action());
    }
}
