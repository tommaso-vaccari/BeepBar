using System.Text.Json.Nodes;
using BeepBar.App;
using BeepBar.Core.Interop;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

public sealed class EngineHostTests
{
    private static readonly DateTimeOffset Start = new(2026, 12, 22, 9, 0, 0, TimeSpan.Zero);
    private readonly FakeBeepbarNative _native = new();
    private readonly FakeDispatcher _ui = new();
    private readonly FakeTimeProvider _time = new(Start);

    private EngineHost NewHost(TimeSpan? limit = null, bool network = true)
    {
        var engine = Engine.Create(_native, _ui, _time, "{}", out int status) ?? throw new Xunit.Sdk.XunitException($"create failed {status}");
        var host = new EngineHost(engine, _ui, _time, limit);
        if (!network) return host;
        host.SetNetwork(true, false);
        _native.Signals.Clear();
        return host;
    }

    /// <summary>What the engine would publish; <paramref name="next"/> is minutes from <see cref="Start"/>.</summary>
    private void Schedule(bool wanted, int? next = null, bool retry = false, bool paused = false)
    {
        var model = JsonNode.Parse(ContractTests.Fixture("syncStatus", paused ? "TraySaver" : "Tray"))!.AsObject();
        model["nextAutomaticRun"] = next is { } m ? Start.AddMinutes(m).ToString("yyyy-MM-ddTHH:mm:ssZ") : null;
        model["schedule"]!["isWanted"] = wanted;
        model["schedule"]!["retryPending"] = retry;
        Assert.Equal(paused, model["schedule"]!["pause"] is not null);
        _native.ModelJson = model.ToJsonString();
    }

    private void Publish(bool wanted, int? next = null, bool retry = false, bool paused = false)
    {
        Schedule(wanted, next, retry, paused);
        _native.Raise(EngineEventKind.SyncStatus, 1);
        _ui.Pump();
    }

    private void Advance(double minutes) { _time.Advance(TimeSpan.FromMinutes(minutes)); _ui.Pump(); }

    // ----- Automatic sync timer -----

    [Fact]
    public void Ticks_once_when_the_automatic_run_is_due()
    {
        Schedule(wanted: true, next: 30);
        _ = NewHost();
        Advance(29);
        Assert.Equal(0, _native.Ticks);
        Advance(1);
        Assert.Equal(1, _native.Ticks);
    }

    [Fact]
    public void A_run_already_due_waits_for_the_first_network_report()
    {
        // The engine would take an unknown network for one without limits, also with Data Saver on.
        Schedule(wanted: true, next: -5);
        var host = NewHost(network: false);
        host.Resumed();
        Advance(0);
        Publish(wanted: true, next: -5);
        Advance(0);
        Assert.Empty(_native.Signals);
        host.SetNetwork(true, true);
        Advance(0);
        Assert.Equal(["network reachable=True metered=True", "tick"], _native.Signals);
    }

    [Fact]
    public void No_schedule_means_no_timer()
    {
        Schedule(wanted: false, next: 30);
        _ = NewHost();
        Advance(24 * 60);
        Assert.Equal(0, _native.Ticks);
        Assert.Equal(0, _ui.Pending);
    }

    [Fact]
    public void A_new_date_replaces_the_old_one()
    {
        Schedule(wanted: true, next: 30);
        _ = NewHost();
        Publish(wanted: true, next: 120);
        Advance(119);
        Assert.Equal(0, _native.Ticks);
        Advance(1);
        Assert.Equal(1, _native.Ticks);
    }

    [Fact]
    public void A_date_that_moves_while_the_tick_is_queued_does_not_tick_early()
    {
        Schedule(wanted: true, next: 30);
        _ = NewHost();
        _native.Raise(EngineEventKind.SyncStatus, 1); // queued before the timer's own hop to the UI thread
        Schedule(wanted: true, next: 60);
        _time.Advance(TimeSpan.FromMinutes(30));
        _ui.Pump();
        Assert.Equal(0, _native.Ticks);
        Advance(30);
        Assert.Equal(1, _native.Ticks);
    }

    [Fact]
    public void Sleeping_past_the_date_ticks_on_resume()
    {
        Schedule(wanted: true, next: 30);
        // A Windows timer does not count time asleep: the clock moves, the timer does not.
        var asleep = new SleepingTimeProvider(_time);
        var engine = Engine.Create(_native, _ui, asleep, "{}", out _)!;
        var host = new EngineHost(engine, _ui, asleep);
        host.SetNetwork(true, false);
        asleep.Sleep(TimeSpan.FromHours(8));
        _ui.Pump();
        Assert.Equal(0, _native.Ticks);
        host.Resumed();
        asleep.FireDueTimers();
        _ui.Pump();
        Assert.Equal(1, _native.Ticks);
    }

    /// <summary>The date was counted while the clock was ahead. .NET takes no timer longer than about 49 days.</summary>
    [Theory]
    [InlineData(60, false)]
    [InlineData(60, true)]
    [InlineData(5, false)]
    [InlineData(5, true)]
    public void A_clock_put_back_does_not_hold_the_run(int days, bool retry)
    {
        Schedule(wanted: true, next: retry ? null : 30, retry: retry);
        var host = NewHost();
        _time.AdjustTime(_time.GetUtcNow() - TimeSpan.FromDays(days));
        host.Resumed();
        Advance(0);
        Assert.Equal(1, _native.Ticks);
        // The engine still publishes the old date while it is busy: it is offered once, then every 15 minutes.
        Publish(wanted: true, next: retry ? null : 30, retry: retry);
        Advance(14);
        Assert.Equal(1, _native.Ticks);
        Advance(1);
        Assert.Equal(2, _native.Ticks);
    }

    [Fact]
    public void A_deferred_run_is_retried_and_other_events_do_not_postpone_it()
    {
        Schedule(wanted: true, next: 30);
        _ = NewHost();
        Advance(30);
        Publish(wanted: true, retry: true);
        Advance(10);
        Publish(wanted: true, retry: true); // an unrelated status change
        Advance(5);
        Assert.Equal(2, _native.Ticks);
    }

    [Fact]
    public void A_retry_the_engine_answers_without_an_event_is_retried_again()
    {
        Schedule(wanted: true, retry: true);
        _ = NewHost();
        Advance(15);
        Advance(15);
        Assert.Equal(2, _native.Ticks);
    }

    [Fact]
    public void A_running_sync_leaves_no_timer()
    {
        Schedule(wanted: true, next: 30);
        _ = NewHost();
        Advance(30);
        Publish(wanted: true); // running: no date, nothing to retry
        Advance(600);
        Assert.Equal(1, _native.Ticks);
    }

    [Fact]
    public void A_data_saver_pause_is_retried_too()
    {
        // The engine can stop watching the network and still publish the pause: a tick it put off for energy saver
        // or a running sync does that. Without the retry no automatic sync would ever run again.
        Schedule(wanted: true, retry: true, paused: true);
        var host = NewHost();
        Advance(15);
        Assert.Equal(1, _native.Ticks);
        host.SetPower(true);
        Advance(24 * 60);
        Assert.Equal(1, _native.Ticks);
        host.SetPower(false);
        Advance(0);
        Assert.Equal(2, _native.Ticks);
    }

    [Theory]
    [InlineData(Status.Ok)]
    [InlineData(Status.Unsupported)]
    public void A_status_that_still_has_the_old_date_does_not_tick_again(int status)
    {
        Schedule(wanted: true, next: 30);
        _native.TickStatus = status;
        var host = NewHost();
        Advance(30);
        for (int i = 0; i < 5; i++) Publish(wanted: true, next: 30);
        Advance(0);
        host.SetPower(true);
        host.SetPower(false);
        Advance(0);
        Assert.Equal(status == Status.Ok ? 2 : 1, _native.Ticks); // leaving energy saver offers an accepted, unanswered tick again
        Publish(wanted: true, next: 60);
        Advance(30);
        Assert.Equal(status == Status.Ok ? 3 : 2, _native.Ticks);
    }

    [Fact]
    public void Energy_saver_holds_the_retry_and_leaving_it_retries_at_once()
    {
        Schedule(wanted: true, retry: true);
        var host = NewHost();
        host.SetPower(true);
        Advance(24 * 60);
        Assert.Equal(0, _native.Ticks);
        host.SetPower(false);
        Advance(0);
        Assert.Equal(["power low=True", "power low=False", "tick"], _native.Signals);
    }

    [Theory]
    [InlineData(Status.State)]
    [InlineData(Status.Unsupported)]
    public void A_refused_tick_is_not_repeated(int status)
    {
        Schedule(wanted: true, next: 30);
        _native.TickStatus = status;
        _ = NewHost();
        Advance(30);
        Advance(24 * 60);
        Assert.Equal(1, _native.Ticks);
    }

    [Fact]
    public void An_unreadable_status_stops_the_timer_and_does_not_throw()
    {
        Schedule(wanted: true, next: 30);
        _ = NewHost();
        _native.ModelJson = "{\"schemaVersion\":99}";
        _native.Raise(EngineEventKind.SyncStatus, 2);
        _ui.Pump();
        Advance(60);
        Assert.Equal(0, _native.Ticks);
    }

    // ----- Network and power -----

    [Fact]
    public void Network_and_power_reach_the_engine_only_when_they_change()
    {
        Schedule(wanted: false);
        var host = NewHost(network: false);
        host.SetNetwork(true, false);
        host.SetNetwork(true, false);
        host.SetNetwork(true, true);
        host.SetNetwork(false, false);
        host.SetPower(true);
        host.SetPower(true);
        Assert.Equal(["network reachable=True metered=False", "network reachable=True metered=True",
            "network reachable=False metered=False", "power low=True"], _native.Signals);
    }

    // ----- Panel -----

    [Fact]
    public void Changes_are_passed_on_after_the_tray_state_but_notifications_are_not()
    {
        Schedule(wanted: false);
        var host = NewHost();
        List<string> seen = [];
        host.TrayChanged += _ => seen.Add("tray");
        host.Published += kind => seen.Add($"{kind}");
        _native.Raise(EngineEventKind.Courses, 1);
        _native.Raise(EngineEventKind.Notification, 2);
        _ui.Pump();
        Assert.Equal(["tray", $"{EngineEventKind.Courses}"], seen);
    }

    [Fact]
    public void Stop_cancels_the_running_sync()
    {
        Schedule(wanted: false);
        NewHost().Engine.CancelSync();
        Assert.Equal(["cancel"], _native.Signals);
    }

    // ----- Quit -----

    [Fact]
    public async Task Quit_waits_for_the_engine_then_destroys_it()
    {
        Schedule(wanted: true, next: 30);
        var host = NewHost();
        Task quit = host.ShutdownAsync();
        Assert.False(quit.IsCompleted);
        Assert.Equal(0, _native.Destroyed);
        _native.Raise(EngineEventKind.ShutdownReady, 9); // the UI queue is never pumped
        await quit;
        Assert.Equal(1, _native.Destroyed);
        Advance(60);
        Assert.Equal(0, _native.Ticks);
    }

    [Fact]
    public async Task Quit_does_not_wait_longer_than_the_limit()
    {
        Schedule(wanted: false);
        var host = NewHost();
        Task quit = host.ShutdownAsync();
        _time.Advance(EngineHost.DrainLimit - TimeSpan.FromMilliseconds(1));
        Assert.False(quit.IsCompleted);
        _time.Advance(TimeSpan.FromMilliseconds(1));
        await quit;
        Assert.Equal(1, _native.Destroyed);
    }

    [Fact]
    public async Task Quit_does_not_wait_for_an_engine_that_refused_the_request()
    {
        Schedule(wanted: false);
        _native.ShutdownStatus = Status.Unsupported;
        await NewHost().ShutdownAsync();
        Assert.Equal(1, _native.Destroyed);
    }

    [Fact]
    public async Task A_second_quit_joins_the_first()
    {
        Schedule(wanted: false);
        var host = NewHost();
        Task first = host.ShutdownAsync(), second = host.ShutdownAsync();
        _native.Raise(EngineEventKind.ShutdownReady, 1);
        await Task.WhenAll(first, second);
        Assert.Equal(1, _native.ShutdownRequests);
        Assert.Equal(1, _native.Destroyed);
    }

    [Fact]
    public void Session_end_drains_without_the_ui_thread()
    {
        Schedule(wanted: false);
        _native.OnShutdownRequest = () => _native.Raise(EngineEventKind.ShutdownReady, 1);
        NewHost().ShutdownNow();
        Assert.Equal(1, _native.ShutdownRequests);
        Assert.Equal(1, _native.Destroyed);
    }

    [Fact]
    public void Session_end_gives_up_at_the_limit()
    {
        Schedule(wanted: false);
        NewHost(TimeSpan.Zero).ShutdownNow();
        Assert.Equal(1, _native.Destroyed);
    }

    [Fact]
    public async Task Session_end_during_a_quit_does_not_ask_twice()
    {
        Schedule(wanted: false);
        var host = NewHost(TimeSpan.Zero);
        Task quit = host.ShutdownAsync();
        host.ShutdownNow();
        await quit;
        Assert.Equal(1, _native.ShutdownRequests);
        Assert.Equal(1, _native.Destroyed);
    }

    [Fact]
    public async Task Signals_after_a_quit_are_dropped()
    {
        Schedule(wanted: false);
        _native.ShutdownStatus = Status.State;
        var host = NewHost();
        await host.ShutdownAsync();
        host.SetNetwork(true, true);
        host.SetPower(true);
        host.Resumed();
        Assert.Empty(_native.Signals);
    }

    /// <summary>A clock that moves during sleep while its timers stand still, as Windows timers do.</summary>
    private sealed class SleepingTimeProvider(FakeTimeProvider clock) : TimeProvider
    {
        private readonly List<Timer> _timers = [];
        private DateTimeOffset _now = clock.GetUtcNow();
        public override DateTimeOffset GetUtcNow() => _now;
        public void Sleep(TimeSpan duration) => _now += duration;
        public void FireDueTimers() { foreach (var timer in _timers) timer.FireIfDue(); }
        public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
        {
            var timer = new Timer(() => callback(state)) { Due = dueTime };
            _timers.Add(timer);
            return timer;
        }

        private sealed class Timer(Action fire) : ITimer
        {
            public TimeSpan Due;
            public void FireIfDue() { if (Due == TimeSpan.Zero) fire(); }
            public bool Change(TimeSpan dueTime, TimeSpan period) { Due = dueTime; return true; }
            public void Dispose() { }
            public ValueTask DisposeAsync() => ValueTask.CompletedTask;
        }
    }
}
