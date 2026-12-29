using System.Diagnostics;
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
    private static Action<string, bool>? s_downloaded;
    /// <summary>The download under way, if any, installs without asking.</summary>
    private static volatile bool s_installsAlone;
    /// <summary>
    /// The last check asks about what it finds. It turns <see cref="s_installsAlone"/> off only once it has found something:
    /// an automatic download may be under way, and until then its window goes on to install it, which must still count as
    /// not asked (#865).
    /// </summary>
    private static volatile bool s_foundAsks;
    private static volatile TaskCompletionSource? s_found, s_answered;
    private static Task? s_started;
    /// <summary>WinSparkle is set up: it can be asked from here on, also while something else waits for its turn.</summary>
    private static volatile bool s_isReady;
    /// <summary>One wake-up at a time, none while the automatic check is off. WinSparkle has a schedule too, but it ends for good at the first check without a network.</summary>
    private static Timer? s_next;
    /// <summary>What to do with the version that the feed offers; null while updates wait for the user.</summary>
    private static volatile Func<Version?, Task<UpdateStep>>? s_decide;
    private static readonly CancellationTokenSource s_stop = new();
    private static readonly Lock s_lock = new();

    /// <param name="downloaded">Gets the verified MSI, and whether the user was not asked, on a WinSparkle thread.</param>
    public static void Start(string version, string language, bool isAutomatic, Action<string, bool> downloaded)
    {
        if (Setting("BeepBarUpdateFeed") == "none") return; // a test build: it is replaced by hand (#976)
        s_downloaded = downloaded;
        // Off the UI thread: loading the DLL is not part of the start (B1).
        s_started = Task.Run(() => Init(version, language, isAutomatic));
    }

    /// <summary>False in a development or test build, and if WinSparkle could not be loaded.</summary>
    public static bool IsRunning => s_started is { IsFaulted: false, IsCanceled: false };

    /// <summary>When the feed was last read, null when it never was.</summary>
    public static DateTimeOffset? LastCheck => s_isReady && WinSparkle.GetLastCheckTime() is > 0 and var time ? DateTimeOffset.FromUnixTimeSeconds(time) : null;

    /// <summary>What the user asked for in the settings: with a window, also when there is nothing new.</summary>
    public static void Check() => Then(() =>
    {
        s_foundAsks = true;
        WinSparkle.Check();
    });

    /// <summary>
    /// For a BeepBar that cannot run, whose only cure may be a release (#865): no more automatic checks, and one like
    /// <see cref="Check"/> at once. Its window also offers a version the user skipped.
    /// </summary>
    /// <returns>Answered: the window was closed, or handed a download over. Found: there is a new version.</returns>
    public static (Task Answered, Task Found) Offer()
    {
        TaskCompletionSource answered = new(TaskCreationOptions.RunContinuationsAsynchronously), found = new(TaskCreationOptions.RunContinuationsAsynchronously);
        (s_answered, s_found, s_decide) = (answered, found, null);
        Then(() =>
        {
            lock (s_lock)
            {
                s_next?.Dispose();
                s_next = null;
            }
        });
        Check();
        return (answered.Task, found.Task);
    }

    public static void SetAutomatic(bool isAutomatic) => Then(() => Plan(isAutomatic));

    /// <param name="decide">Asked, off the UI thread, before an automatic check. Null: WinSparkle asks the user.</param>
    public static void InstallAlone(Func<Version?, Task<UpdateStep>>? decide) => s_decide = decide;

    private static void Plan(bool isAutomatic)
    {
        lock (s_lock)
        {
            s_next?.Dispose();
            s_next = isAutomatic && s_isReady ? new Timer(_ => Then(CheckIfDue), null, UpdateSchedule.Wait(LastCheck, DateTimeOffset.UtcNow), Timeout.InfiniteTimeSpan) : null;
        }
    }

    /// <summary>A timer stands still while the computer sleeps: count again from the last check.</summary>
    public static void Resumed() => Then(() =>
    {
        lock (s_lock) s_next?.Change(UpdateSchedule.Wait(LastCheck, DateTimeOffset.UtcNow), Timeout.InfiniteTimeSpan);
    });

    private static void CheckIfDue()
    {
        lock (s_lock)
        {
            if (s_next is null) return; // turned off meanwhile
            var wait = UpdateSchedule.Wait(LastCheck, DateTimeOffset.UtcNow);
            if (wait > TimeSpan.Zero)
            {
                s_next.Change(wait, Timeout.InfiniteTimeSpan);
                return;
            }
        }
        UpdateSchedule.Attempt(() =>
        {
            var step = Decide(); // not under the lock: it reads the feed
            lock (s_lock)
            {
                if (s_next is null) return;
                if (step == UpdateStep.Install)
                {
                    (s_installsAlone, s_foundAsks) = (true, false);
                    WinSparkle.CheckAndInstall();
                }
                else if (step == UpdateStep.Ask)
                {
                    s_foundAsks = true;
                    WinSparkle.CheckQuietly(); // it keeps the time of the check
                }
            }
        }, () =>
        {
            lock (s_lock) s_next?.Change(UpdateSchedule.Again, Timeout.InfiniteTimeSpan);
        });
    }

    private static UpdateStep Decide()
    {
        if (s_decide is not { } decide) return UpdateStep.Ask;
        return UpdateSchedule.OrAsk(() =>
        {
            try
            {
                var answer = decide(UpdateFeed.Read(Setting("BeepBarUpdateFeed"), s_stop.Token));
                answer.Wait(s_stop.Token); // the UI thread answers, and at the end it waits for this one
                return answer.Result;
            }
            catch (OperationCanceledException) { return UpdateStep.Later; } // BeepBar is ending
        });
    }

    /// <summary>After what is already being done, and off the UI thread.</summary>
    private static void Then(Action action)
    {
        lock (s_lock) // a timer comes here too
            if (s_started is { } started) s_started = started.ContinueWith(_ => action(), CancellationToken.None, TaskContinuationOptions.OnlyOnRanToCompletion, TaskScheduler.Default);
    }

    public static void Stop()
    {
        Task? started;
        s_stop.Cancel();
        lock (s_lock)
        {
            (started, s_started, s_downloaded) = (s_started, null, null);
            s_isReady = false;
            s_next?.Dispose();
            s_next = null;
        }
        if (started is null) return;
        try { started.Wait(); WinSparkle.Cleanup(); }
        catch (AggregateException error) { Debug.WriteLine(error); } // never started
    }

    private static string Setting(string key) => typeof(Updater).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>().First(a => a.Key == key).Value!;

    private static unsafe void Init(string version, string language, bool isAutomatic)
    {
        // Without a key WinSparkle accepts unsigned downloads: then it must not run at all.
        if (WinSparkle.SetPublicKey(Setting("BeepBarUpdateKey")) != 1) throw new InvalidOperationException("Bad update key");
        WinSparkle.SetAppcastUrl(Setting("BeepBarUpdateFeed"));
        WinSparkle.SetAppDetails("BeepBar", "BeepBar", version);
        WinSparkle.SetLanguage(language); // its windows keep it until the next start
        WinSparkle.SetAutomaticChecks(0); // set, not left unset: WinSparkle would otherwise ask on the second start
        WinSparkle.SetRunInstallerCallback(&OnDownloaded);
        WinSparkle.SetFoundCallback(&OnFound);
        WinSparkle.SetDismissedCallback(&OnDismissed);
        WinSparkle.Init();
        s_isReady = true;
#if BEEPBAR_UPDATE_TEST
        StartTest(); // the only check: another one would open a second window
#else
        Plan(isAutomatic);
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
    private static void OnFound()
    {
        if (s_foundAsks) s_installsAlone = false;
        s_found?.TrySetResult();
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    private static void OnDismissed() => s_answered?.TrySetResult();

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    private static unsafe int OnDownloaded(char* path)
    {
        try
        {
            if (s_downloaded is not { } downloaded) return -1;
#if BEEPBAR_UPDATE_TEST
            if (s_testLog is not null) Report("downloaded");
#endif
            downloaded(new string(path), s_installsAlone);
            s_answered?.TrySetResult(); // after the app has the file: it ends once it has taken it
            return 1; // WinSparkle must not run it: the app is still running
        }
        catch { return -1; /* WINSPARKLE_RETURN_ERROR; an exception must not cross into native code */ }
    }
}
