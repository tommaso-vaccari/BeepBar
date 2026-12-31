namespace BeepBar.App;

internal enum UpdateStep
{
    /// <summary>A check of WinSparkle, which asks when there is something new.</summary>
    Ask,
    /// <summary>Without asking.</summary>
    Install,
    /// <summary>There is something new, but not now.</summary>
    Later,
}

/// <summary>When BeepBar looks for updates by itself.</summary>
internal static class UpdateSchedule
{
    /// Recheck both preferences after downloading. Disabling checks retains the installation
    /// preference for later, but Settings shows unattended installation as off meanwhile (#918).
    /// On purpose unlike the Mac, where turning «install by itself» on also turns the check on: Windows keeps the two choices.
    public static bool CanInstallAlone(ShellPreferences current) => current.ChecksForUpdates && current.InstallsUpdates;

    /// <summary>The Mac's SUScheduledCheckInterval.</summary>
    public static readonly TimeSpan Interval = TimeSpan.FromHours(8);
    /// <summary>A check says nothing when it fails, for example without a network: this is when to see whether it left its time.</summary>
    public static readonly TimeSpan Again = TimeSpan.FromHours(1);
    /// <summary>How long an update waits for nobody to use BeepBar before the user is asked: some never close its window.</summary>
    public static readonly TimeSpan Patience = TimeSpan.FromDays(3);

    /// <param name="last">The last check that read the feed, null when there was none.</param>
    public static TimeSpan Wait(DateTimeOffset? last, DateTimeOffset now) =>
        last is { } then && then <= now && then + Interval > now ? then + Interval - now : TimeSpan.Zero;

    /// <summary>True after <see cref="Patience"/>, and when the time is unknown or ahead of the clock.</summary>
    public static bool IsOverdue(DateTimeOffset? since, DateTimeOffset now) => !(since is { } then && then <= now && now - then < Patience);

    /// <summary>
    /// How long a BeepBar that cannot run waits for the feed before it ends: without a network the check says nothing that
    /// would end the wait (#865).
    /// </summary>
    public static readonly TimeSpan OfferLimit = TimeSpan.FromMinutes(1);

    /// <summary>
    /// The wait of a BeepBar that looked for the release that may cure it. Until a new version is found the check has
    /// <paramref name="limit"/>; from then on the user has a window in front of them and takes the time they want (#865).
    /// </summary>
    public static async Task Answered(Task answered, Task found, Task limit)
    {
        await Task.WhenAny(answered, found, limit);
        if (found.IsCompleted) await answered;
    }

    /// <summary>
    /// An update was put off, now or by an earlier process: a waiting time is saved until one goes in or the user is asked.
    /// Without the saved one, sessions that always end before the second try would put it off for ever (#865).
    /// </summary>
    public static bool WasPutOff(bool inThisProcess, DateTimeOffset? since) => inThisProcess || since is not null;

    /// <summary>What to do with the version of the feed when updates install themselves.</summary>
    /// <param name="offered">Null when the feed was not read: WinSparkle checks, and says nothing if it cannot read it either.</param>
    /// <param name="tried">The last one that was installed without asking, or asked about. Still offered, it did not work or the user said no: from then on they are asked.</param>
    /// <param name="isSeen">A window or the panel is open: somebody is there to ask.</param>
    /// <param name="wasPutOff">See <see cref="WasPutOff"/>.</param>
    /// <param name="isOverdue">It waited long enough.</param>
    /// <remarks>
    /// Overdue, it asks also with nothing open (#865): BeepBar can stay busy for ever without anything to see (no engine,
    /// a paused lecture, a sign-in left open). Not at the first try though: after days with the computer off BeepBar starts
    /// in the background, not ready yet, and an hour later it could install without asking.
    /// </remarks>
    public static UpdateStep Next(Version? offered, Version current, string? tried, bool isIdle, bool isSeen, bool wasPutOff, bool isOverdue) =>
        offered is null || offered <= current || offered.ToString() == tried ? UpdateStep.Ask : isIdle ? UpdateStep.Install : isOverdue && (isSeen || wasPutOff) ? UpdateStep.Ask : UpdateStep.Later;

    /// <summary>
    /// Since when an update has been waiting, after <paramref name="step"/>; null when none is. The last check alone does
    /// not say it: a download that is dropped because BeepBar is in use again moves it (#865). A newer version does not
    /// start the wait again, or releases closer than <see cref="Patience"/> would be put off for ever.
    /// </summary>
    public static DateTimeOffset? Since(UpdateStep step, Version? offered, DateTimeOffset? since, DateTimeOffset? last, DateTimeOffset now) =>
        offered is null ? since : step == UpdateStep.Ask ? null : since ?? (step == UpdateStep.Later ? last ?? now : now);

    /// <summary>
    /// A download that was to install by itself found BeepBar in use. False after <see cref="Patience"/>: the version then
    /// stays tried, so the next check asks, instead of downloading it again and again (#865).
    /// </summary>
    public static bool TriesAgain(DateTimeOffset? since, DateTimeOffset now) => since is null || !IsOverdue(since, now);

    /// <summary>
    /// A downloaded installer that will not be installed: WinSparkle has handed it over and forgets it at the next download,
    /// so it would stay in the temporary folder, 90 MB each time. Its folder stays: WinSparkle removes the last one itself.
    /// </summary>
    public static void Discard(string installer)
    {
        try { File.Delete(installer); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { System.Diagnostics.Debug.WriteLine(error); }
    }

    /// <summary>
    /// A decision that fails means the user is asked: nothing installs without asking, and one that fails every time does
    /// not put the update off for ever. Its thread waits for an answer, and an exception there would leave none (#865).
    /// </summary>
    public static UpdateStep OrAsk(Func<UpdateStep> decide)
    {
        try { return decide(); }
        catch (Exception error)
        {
            System.Diagnostics.Debug.WriteLine(error);
            return UpdateStep.Ask;
        }
    }

    /// <summary>
    /// Runs <paramref name="action"/> after <paramref name="before"/>, only if that one succeeded. What fails in an action
    /// stops here: the next one still runs, so that a failed action does not end the updates until BeepBar starts again,
    /// and the condition then depends on the start of WinSparkle alone (#918).
    /// </summary>
    public static Task After(Task before, Action action) => before.ContinueWith(
        _ =>
        {
            try { action(); }
            catch (Exception error) { System.Diagnostics.Debug.WriteLine(error); }
        }, CancellationToken.None, TaskContinuationOptions.OnlyOnRanToCompletion, TaskScheduler.Default);

    /// <summary>
    /// The wake-up is set again whatever <paramref name="check"/> does, and nothing is thrown: the updater does one thing
    /// after the other, and after one that failed it would do nothing more until BeepBar starts again (#865).
    /// </summary>
    public static void Attempt(Action check, Action again)
    {
        try { check(); }
        catch (Exception error) { System.Diagnostics.Debug.WriteLine(error); }
        finally { again(); }
    }
}
