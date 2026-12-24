namespace BeepBar.App;

/// <summary>When BeepBar looks for updates by itself.</summary>
internal static class UpdateSchedule
{
    /// <summary>The Mac's SUScheduledCheckInterval.</summary>
    public static readonly TimeSpan Interval = TimeSpan.FromHours(8);
    /// <summary>A check says nothing when it fails, for example without a network: this is when to see whether it left its time.</summary>
    public static readonly TimeSpan Again = TimeSpan.FromHours(1);

    /// <param name="last">The last check that read the feed, null when there was none.</param>
    public static TimeSpan Wait(DateTimeOffset? last, DateTimeOffset now) =>
        last is { } then && then <= now && then + Interval > now ? then + Interval - now : TimeSpan.Zero;
}
