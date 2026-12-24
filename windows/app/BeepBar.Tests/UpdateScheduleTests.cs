using BeepBar.App;

namespace BeepBar.Tests;

public sealed class UpdateScheduleTests
{
    private static readonly DateTimeOffset Now = new(2026, 12, 2, 10, 43, 0, TimeSpan.Zero);

    [Theory]
    [InlineData(null, 0)] // never
    [InlineData(0.0, 8)]
    [InlineData(3.0, 5)]
    [InlineData(8.0, 0)]
    [InlineData(100.0, 0)] // the computer was off
    [InlineData(-1.0, 0)] // the clock was put back
    public void The_next_check_is_eight_hours_after_the_last(double? hoursAgo, double hours) =>
        Assert.Equal(TimeSpan.FromHours(hours), UpdateSchedule.Wait(hoursAgo is { } ago ? Now.AddHours(-ago) : null, Now));
}
