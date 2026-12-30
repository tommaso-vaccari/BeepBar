using System.Text.Json.Nodes;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

/// <summary>The study timer without a window (#951): what it shows, when it ticks and when it sounds. The clock is the test's.</summary>
public sealed class TimerTests : IDisposable
{
    private readonly Dictionary<(int Model, long Argument), string> _documents = [];
    private readonly List<string> _asked = [];
    private readonly List<long> _rang = [];
    private readonly FakeTimeProvider _time = new(DateTimeOffset.Parse("2026-12-18T13:00:00Z"));
    private readonly FakeDispatcher _ui = new();
    private readonly Engine _engine;
    private readonly TimerSession _session;
    private int _answer = Status.Ok, _ticks, _changes;

    public TimerTests()
    {
        _engine = Engine.Create(new FixtureNative(_documents)
        {
            Folders = (name, arguments) => { _asked.Add($"{name} {string.Join(' ', arguments)}".TrimEnd()); return _answer; },
        }, new FakeDispatcher(), _time, "{}", out _)!;
        _session = new(() => _engine, key => key, alert => _rang.Add(alert.Id), _time, _ui);
        _session.Ticked += () => _ticks++;
        _session.Changed += () => _changes++;
    }

    public void Dispose() => _engine.Dispose();

    private static JsonObject Fixture(string name) =>
        JsonNode.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "ContractFixtures", "studyTimer", $"{name}.json")))!.AsObject();

    private void Publish(JsonObject document)
    {
        _documents[(Model.StudyTimer, 0)] = document.ToJsonString();
        _session.Published(EngineEventKind.Timer);
    }

    private void Publish(string name) => Publish(Fixture(name));

    private void Elapse(double seconds)
    {
        _time.Advance(TimeSpan.FromSeconds(seconds));
        _ui.Pump();
    }

    private StudyTimerModel Shown => _session.Model!;

    [Fact]
    public void The_time_comes_from_the_dates_rounded_up_and_within_the_length()
    {
        Publish("CountdownRunning"); // ends 13:50, 3000 s
        Assert.Equal(3000, TimerModel.Seconds(Shown, _time.GetUtcNow()));
        Assert.Equal(1501, TimerModel.Seconds(Shown, DateTimeOffset.Parse("2026-12-18T13:24:59.5Z")));
        Assert.Equal(3000, TimerModel.Seconds(Shown, DateTimeOffset.Parse("2026-12-18T12:00:00Z"))); // a clock set back
        Assert.Equal(0, TimerModel.Seconds(Shown, DateTimeOffset.Parse("2026-12-18T14:00:00Z")));
        Assert.Equal("50:00", TimerModel.Clock(3000));
        Assert.Equal("1:05:00", TimerModel.Clock(3900));
        Assert.Equal("00:09", TimerModel.Clock(9));
    }

    [Fact]
    public void It_ticks_once_a_second_only_while_the_time_is_on_screen()
    {
        Publish("CountdownRunning");
        Assert.False(_session.IsTicking);

        _session.SetPanelShown(true);
        Assert.True(_session.IsTicking);
        _ticks = 0;
        Elapse(1.02);
        Elapse(1.02);
        Assert.Equal(2, _ticks);

        _session.SetPanelShown(false);
        Assert.False(_session.IsTicking);
        Elapse(10);
        Assert.Equal(2, _ticks);
    }

    [Fact]
    public void A_locked_screen_or_a_minimised_window_stops_the_tick()
    {
        Publish("CountdownRunning");
        var button = new object();
        _session.SetHomeShown(button, true);
        Assert.True(_session.IsTicking);
        _session.SetWindowShown(false);
        Assert.False(_session.IsTicking);
        _session.SetWindowShown(true);
        _session.SetLocked(true);
        Assert.False(_session.IsTicking);
        _ticks = 0;
        _session.SetLocked(false);
        Assert.Equal((1, true), (_ticks, _session.IsTicking)); // at once: the time on screen is old
        // The page that goes away unloads after the new one is there.
        var next = new object();
        _session.SetHomeShown(next, true);
        _session.SetHomeShown(button, false);
        Assert.True(_session.IsTicking);
    }

    [Theory]
    [InlineData("Idle")]
    [InlineData("StopwatchPaused")]
    [InlineData("PomodoroAwaiting")]
    public void Nothing_ticks_while_no_time_runs(string fixture)
    {
        _session.SetPanelShown(true);
        Publish(fixture);
        Assert.False(_session.IsTicking);
    }

    [Fact]
    public void A_change_of_state_stops_the_tick_and_a_tick_reads_nothing()
    {
        _session.SetPanelShown(true);
        Publish("CountdownRunning");
        _changes = 0;
        _documents.Clear(); // a read would now fail the test below
        Elapse(1.02);
        Assert.Equal(0, _changes);
        Assert.Equal(StudyTimerState.Running, Shown.State);
        Publish("Idle");
        Assert.False(_session.IsTicking);
    }

    [Fact]
    public void Each_alert_sounds_once_whatever_event_brings_it()
    {
        var document = Fixture("PomodoroBreak"); // alert 7
        _documents[(Model.StudyTimer, 0)] = document.ToJsonString();
        _session.EngineStarted();
        _session.Published(EngineEventKind.TimerAlert);
        _session.Published(EngineEventKind.Timer);
        Assert.Equal([7L], _rang);
        document["alert"]!["id"] = 8;
        Publish(document);
        Assert.Equal([7L, 8L], _rang);
        Publish("Idle");
        Assert.Equal(2, _rang.Count);
    }

    [Fact]
    public void A_busy_engine_is_asked_again_with_replace()
    {
        Publish("CountdownRunning");
        _answer = Status.Busy;
        Assert.False(_session.Start(TimerMode.Stopwatch, 0));
        Assert.Equal("timer_330437", _session.Current);
        _answer = Status.Ok;
        _session.Replace(TimerMode.Stopwatch, 0);
        Assert.Equal(["TimerStart Stopwatch 0", "TimerReplace Stopwatch 0"], _asked);
    }

    [Fact]
    public void Buttons_reach_the_engine_and_the_clock_is_refreshed_after_a_wake()
    {
        Publish("CountdownRunning");
        foreach (var button in new[] { TimerButton.Pause, TimerButton.Resume, TimerButton.StartStudying, TimerButton.Skip, TimerButton.Stop, TimerButton.Reset, TimerButton.Close })
            _session.Press(button);
        _session.ClockMoved();
        Assert.Equal(["TimerPause", "TimerResume", "TimerResume", "TimerSkip", "TimerStop", "TimerStop", "TimerStop", "TimerRefresh"], _asked);
    }

    [Fact]
    public void A_finished_countdown_offers_the_same_length_again()
    {
        var document = Fixture("CountdownRunning");
        (document["state"], document["endsAt"], document["remainingSeconds"]) = ("finished", null, 0);
        Publish(document);
        Assert.Equal("time_is_up_ccfe50", _session.Content!.Head);
        Assert.Equal([TimerButton.StartAgain, TimerButton.Close], _session.Content.Buttons);
        _session.Press(TimerButton.StartAgain);
        Assert.Equal([$"TimerStart Countdown {Shown.CountdownMinutes}"], _asked);
    }

    [Fact]
    public void A_typed_length_starts_only_within_the_limits()
    {
        Publish("Idle");
        var range = Shown.Limits.CountdownMinutes;
        Assert.Equal(600, TimerModel.CustomMinutes("600", range));
        foreach (var typed in new[] { "0", "601", "2.5", "abc", "" })
            Assert.Null(TimerModel.CustomMinutes(typed, range));
        Assert.Null(TimerModel.CustomMinutes(double.NaN, range));
    }

    [Theory]
    [InlineData("CountdownRunning", true)]
    [InlineData("PomodoroAwaiting", true)]
    [InlineData("Idle", false)]
    public void Only_a_session_under_way_is_asked_about(string fixture, bool replaceable)
    {
        Publish(fixture);
        Assert.Equal(replaceable, TimerModel.IsReplaceable(Shown));
    }

    [Fact]
    public void Unchanged_lengths_are_not_sent()
    {
        Publish("Idle");
        _session.SetPomodoro(25, 5, 15, 4);
        _session.SetPomodoro(50, 10, 20, 3);
        Assert.Equal(["TimerSetPomodoro 50 10 20 3"], _asked);
    }

    [Fact]
    public void A_pomodoro_says_where_it_is_and_what_follows()
    {
        TimerContent Content(string fixture) { Publish(fixture); return _session.Content!; }

        var waiting = Content("PomodoroAwaiting");
        Assert.Equal(("break_is_over_fd229d", "", ""), (waiting.Head, waiting.State, waiting.Next));
        Assert.Equal([TimerButton.StartStudying, TimerButton.Stop], waiting.Buttons);

        var longBreak = Content("PomodoroBreak");
        Assert.Equal(("long_break_5416ae", "", "then_study_when_you_start_it_678461"), (longBreak.Head, longBreak.State, longBreak.Next));
        Assert.Equal([TimerButton.Pause, TimerButton.Skip, TimerButton.Stop], longBreak.Buttons);

        var document = Fixture("PomodoroBreak");
        (document["phase"], document["completedStudies"]) = ("study", 3);
        Publish(document);
        Assert.Equal("then_min_long_break_starts_by_itself_4bba29", _session.Content!.Next);
        document["completedStudies"] = 1;
        Publish(document);
        Assert.Equal("then_min_short_break_starts_by_itself_b6cec5", _session.Content!.Next);
    }

    [Fact]
    public void A_stopwatch_resets_and_has_no_bar()
    {
        Publish("StopwatchPaused");
        Assert.Equal([TimerButton.Resume, TimerButton.Reset], _session.Content!.Buttons);
        Assert.Null(TimerModel.Progress(Shown, _time.GetUtcNow()));
    }

    [Fact]
    public void The_tooltip_is_as_before_while_idle()
    {
        Publish("Idle");
        Assert.Null(_session.Tooltip);
        Publish("CountdownRunning");
        Assert.Equal("BeepBar · timer_330437 50:00", _session.Tooltip);
        _time.Advance(TimeSpan.FromSeconds(61));
        Assert.Equal("BeepBar · timer_330437 48:59", _session.Tooltip);
    }
}
