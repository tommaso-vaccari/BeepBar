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
    /// <summary>The Mac's SUScheduledCheckInterval.</summary>
    public static readonly TimeSpan Interval = TimeSpan.FromHours(8);
    /// <summary>A check says nothing when it fails, for example without a network: this is when to see whether it left its time.</summary>
    public static readonly TimeSpan Again = TimeSpan.FromHours(1);
    /// <summary>How long an update waits for nobody to use BeepBar before the user is asked: some never close its window.</summary>
    public static readonly TimeSpan Patience = TimeSpan.FromDays(3);

    /// <param name="last">The last check that read the feed, null when there was none.</param>
    public static TimeSpan Wait(DateTimeOffset? last, DateTimeOffset now) =>
        last is { } then && then <= now && then + Interval > now ? then + Interval - now : TimeSpan.Zero;

    /// <param name="last">As above: it stands still while an update waits.</param>
    public static bool IsOverdue(DateTimeOffset? last, DateTimeOffset now) => !(last is { } then && then <= now && now - then < Patience);

    /// <summary>What to do with the version of the feed when updates install themselves.</summary>
    /// <param name="offered">Null when the feed was not read: WinSparkle checks, and says nothing if it cannot read it either.</param>
    /// <param name="tried">The last one that was installed without asking, or asked about. Still offered, it did not work or the user said no: from then on they are asked.</param>
    /// <param name="isOverdue">It waited long enough, and there is somebody to ask.</param>
    public static UpdateStep Next(Version? offered, Version current, string? tried, bool isIdle, bool isOverdue) =>
        offered is null || offered <= current || offered.ToString() == tried ? UpdateStep.Ask : isIdle ? UpdateStep.Install : isOverdue ? UpdateStep.Ask : UpdateStep.Later;
}
