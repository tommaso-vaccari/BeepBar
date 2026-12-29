namespace BeepBar.App;

/// <summary>The moment every board shows: 2 December 2026, 10:43 in Italy, on any machine.</summary>
internal sealed class ParityClock : TimeProvider
{
    public override DateTimeOffset GetUtcNow() => new(2026, 12, 2, 9, 43, 0, TimeSpan.Zero);
    public override TimeZoneInfo LocalTimeZone { get; } = TimeZoneInfo.CreateCustomTimeZone("Board", TimeSpan.FromHours(1), "Board", "Board");
}
