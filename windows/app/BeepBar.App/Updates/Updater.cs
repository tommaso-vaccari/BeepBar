using System.Diagnostics;
using System.Globalization;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

namespace BeepBar.App;

/// <summary>
/// WinSparkle for this process: checks the Windows feed, shows its own windows, downloads and verifies the MSI, then
/// hands the file to the app. Feed and key are build properties (BeepBar.App.csproj), so a test build can point
/// at a local feed signed with a throwaway key and a shipped build has no way to be redirected.
/// </summary>
internal static class Updater
{
    /// <summary>The Mac's SUScheduledCheckInterval.</summary>
    private const int IntervalSeconds = 8 * 60 * 60;

    private static Action<string>? s_downloaded;
    private static Task? s_started;

    /// <param name="downloaded">Gets the verified MSI, on a WinSparkle thread.</param>
    public static void Start(string version, Action<string> downloaded)
    {
        s_downloaded = downloaded;
        // Off the UI thread: loading the DLL is not part of the start (B1).
        s_started = Task.Run(() => Init(version));
    }

    public static void Stop()
    {
        if (s_started is not { } started) return;
        s_started = null;
        s_downloaded = null;
        try { started.Wait(); WinSparkle.Cleanup(); }
        catch (AggregateException error) { Debug.WriteLine(error); } // never started
    }

    private static string Setting(string key) => typeof(Updater).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>().First(a => a.Key == key).Value!;

    private static unsafe void Init(string version)
    {
        // Without a key WinSparkle accepts unsigned downloads: then it must not run at all.
        if (WinSparkle.SetPublicKey(Setting("BeepBarUpdateKey")) != 1) throw new InvalidOperationException("Bad update key");
        WinSparkle.SetAppcastUrl(Setting("BeepBarUpdateFeed"));
        WinSparkle.SetAppDetails("BeepBar", "BeepBar", version);
        WinSparkle.SetLanguage(CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "it" ? "it" : "en");
        // Set, not left unset: WinSparkle would otherwise ask on the second start. The Mac checks by default.
#if BEEPBAR_UPDATE_TEST
        WinSparkle.SetAutomaticChecks(0); // only the check below: a periodic one would open a second window
#else
        WinSparkle.SetAutomaticChecks(1);
#endif
        WinSparkle.SetCheckInterval(IntervalSeconds);
        WinSparkle.SetRunInstallerCallback(&OnDownloaded);
        WinSparkle.Init();
#if BEEPBAR_UPDATE_TEST
        StartTest();
#endif
    }

#if BEEPBAR_UPDATE_TEST
    /// <summary>One check that installs what it finds; its outcomes are appended to the file the test watches.</summary>
    private static unsafe void StartTest()
    {
        // The version relaunched after a failed install must not try the same feed again.
        if (s_testLog is null || Environment.CommandLine.Contains(UpdateHelper.FailedArgument, StringComparison.Ordinal)) return;
        WinSparkle.SetErrorCallback(&OnError);
        WinSparkle.SetNoUpdateCallback(&OnNoUpdate);
        Report("check");
        WinSparkle.CheckAndInstall();
    }

    private static readonly string? s_testLog = Environment.GetEnvironmentVariable("BEEPBAR_TEST_UPDATE_LOG");

    private static void Report(string outcome)
    {
        try { File.AppendAllText(s_testLog!, $"{outcome} {typeof(Updater).Assembly.GetName().Version!.ToString(3)} {Environment.ProcessId}{Environment.NewLine}"); }
        catch (Exception error) { Debug.WriteLine(error); }
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    private static void OnError() => Report("error");

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    private static void OnNoUpdate() => Report("no-update");
#endif

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    private static unsafe int OnDownloaded(char* path)
    {
        try
        {
            if (s_downloaded is not { } downloaded) return -1;
#if BEEPBAR_UPDATE_TEST
            if (s_testLog is not null) Report("downloaded");
#endif
            downloaded(new string(path));
            return 1; // WinSparkle must not run it: the app is still running
        }
        catch { return -1; /* WINSPARKLE_RETURN_ERROR; an exception must not cross into native code */ }
    }
}
