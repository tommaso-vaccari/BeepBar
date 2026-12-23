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
    /// <summary>WinSparkle looks for updates by itself only if it was told so when it started. Used by one task at a time.</summary>
    private static bool s_isPeriodic;

    /// <param name="downloaded">Gets the verified MSI, on a WinSparkle thread.</param>
    public static void Start(string version, bool isAutomatic, Action<string> downloaded)
    {
        s_downloaded = downloaded;
        // Off the UI thread: loading the DLL is not part of the start (B1).
        s_started = Task.Run(() => Init(version, isAutomatic));
    }

    /// <summary>False before it has started, in a development build, and if WinSparkle could not be loaded.</summary>
    public static bool IsRunning => s_started is { IsFaulted: false, IsCanceled: false };

    /// <summary>When the feed was last read, null when it never was.</summary>
    public static DateTimeOffset? LastCheck => s_started is { IsCompletedSuccessfully: true } && WinSparkle.GetLastCheckTime() is > 0 and var time ? DateTimeOffset.FromUnixTimeSeconds(time) : null;

    /// <summary>What the user asked for in the settings: with a window, also when there is nothing new.</summary>
    public static void Check() => Then(WinSparkle.Check);

    public static void SetAutomatic(bool isAutomatic) => Then(() =>
    {
        WinSparkle.SetAutomaticChecks(isAutomatic ? 1 : 0);
        // Its thread reads the choice at every turn, but there is none if the choice was «no» at the start.
        if (!isAutomatic || s_isPeriodic) return;
        s_isPeriodic = true;
        WinSparkle.Init();
    });

    /// <summary>After what is already being done, and off the UI thread.</summary>
    private static void Then(Action action)
    {
        if (s_started is { } started) s_started = started.ContinueWith(_ => action(), CancellationToken.None, TaskContinuationOptions.OnlyOnRanToCompletion, TaskScheduler.Default);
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

    private static unsafe void Init(string version, bool isAutomatic)
    {
        // Without a key WinSparkle accepts unsigned downloads: then it must not run at all.
        if (WinSparkle.SetPublicKey(Setting("BeepBarUpdateKey")) != 1) throw new InvalidOperationException("Bad update key");
        WinSparkle.SetAppcastUrl(Setting("BeepBarUpdateFeed"));
        WinSparkle.SetAppDetails("BeepBar", "BeepBar", version);
        WinSparkle.SetLanguage(CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "it" ? "it" : "en");
        // Set, not left unset: WinSparkle would otherwise ask on the second start.
#if BEEPBAR_UPDATE_TEST
        WinSparkle.SetAutomaticChecks(0); // only the check below: a periodic one would open a second window
#else
        WinSparkle.SetAutomaticChecks(isAutomatic ? 1 : 0);
        s_isPeriodic = isAutomatic;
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
