using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

public sealed class AutomaticSyncTimerTests
{
    private readonly FakeTimeProvider _time = new();
    private readonly FakeDispatcher _ui = new();
    private int _ticks;

    private AutomaticSyncTimer Armed(TimeSpan wait)
    {
        var timer = new AutomaticSyncTimer(_time, _ui, () => { _ticks++; return Status.Ok; });
        timer.Start();
        timer.Update(_time.GetUtcNow() + wait, new SyncStatusSchedule(true, 28_800, false, null));
        _ui.Pump(); // A date taken for stale is due at once: offered before any time passes.
        return timer;
    }

    private int TicksAfter(TimeSpan passed)
    {
        _time.Advance(passed);
        _ui.Pump();
        return _ticks;
    }

    /// <summary>The longest wait the engine publishes (#866): a day of Retry-After plus a fifth, rounded up to the second.</summary>
    [Theory]
    [InlineData(25 * 3_600)]
    [InlineData(103_681)]
    public void A_wait_over_a_day_that_a_server_asked_for_is_kept(int seconds)
    {
        using var timer = Armed(TimeSpan.FromSeconds(seconds));
        Assert.Equal(0, _ticks);
        Assert.Equal(0, TicksAfter(TimeSpan.FromSeconds(seconds - 1)));
        Assert.Equal(1, TicksAfter(TimeSpan.FromSeconds(1)));
    }

    [Fact]
    public void A_date_further_than_any_wait_was_counted_before_the_clock_was_put_back()
    {
        using var timer = Armed(TimeSpan.FromSeconds(103_682));
        Assert.Equal(1, _ticks);
    }
}
