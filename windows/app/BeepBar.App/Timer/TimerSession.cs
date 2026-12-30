using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>
/// The study timer of the app (#951): one for the process, shared by the tray panel and Home. It reads STUDY_TIMER when
/// the engine says it changed, passes the clicks on, sounds each alert once and ticks only while the time is on screen.
/// UI thread only.
/// </summary>
/// <param name="engine">Null until the engine runs.</param>
/// <param name="alert">Sounds and shows one alert.</param>
/// <param name="time">The clock, and the one timer of the tick.</param>
internal sealed class TimerSession(Func<Engine?> engine, Func<string, string> text, Action<StudyTimerAlert> alert, TimeProvider time, IUiDispatcher ui)
{
    private readonly HashSet<object> _home = [];
    private bool _panel, _windowShown = true, _locked;
    private ITimer? _tick;
    private long _sounded;

    public StudyTimerModel? Model { get; private set; }
    public TimerContent? Content => TimerModel.Content(Model, text);
    public DateTimeOffset Now => time.GetUtcNow();
    public bool IsTicking => _tick is not null;

    /// <summary>STUDY_TIMER was read again.</summary>
    public event Action? Changed;
    /// <summary>Only the time moved: nothing is read and nothing is made again.</summary>
    public event Action? Ticked;

    /// <summary>The engine started: an alert of the launch can precede the observer.</summary>
    public void EngineStarted() => Read();

    public void Published(int kind)
    {
        // The language of the texts is a setting.
        if (kind is EngineEventKind.Timer or EngineEventKind.TimerAlert or EngineEventKind.Settings) Read();
    }

    /// <summary>The computer woke or its clock changed: the engine's sleeping timer may not have counted that time.</summary>
    public void ClockMoved()
    {
        engine()?.RefreshTimer();
        if (IsShown) Ticked?.Invoke();
        Schedule();
    }

    public void SetPanelShown(bool shown)
    {
        bool was = IsShown;
        _panel = shown;
        Follow(was);
    }

    /// <summary>A button of Home is in the window. By owner: WinUI can unload the old page after it has loaded the new one.</summary>
    public void SetHomeShown(object owner, bool shown)
    {
        bool was = IsShown;
        if (shown) _home.Add(owner); else _home.Remove(owner);
        Follow(was);
    }

    /// <summary>The main window was minimised or restored: Home goes with it.</summary>
    public void SetWindowShown(bool shown)
    {
        bool was = IsShown;
        _windowShown = shown;
        Follow(was);
    }

    /// <summary>Nobody reads a locked screen.</summary>
    public void SetLocked(bool locked)
    {
        bool was = IsShown;
        _locked = locked;
        Follow(was);
    }

    private bool IsShown => !_locked && (_panel || (_windowShown && _home.Count > 0));

    private void Follow(bool was)
    {
        if (was == IsShown) return;
        if (!was) Ticked?.Invoke(); // it shows the time of when it was last seen
        Schedule();
    }

    private void Read()
    {
        try
        {
            if (engine()?.Read<StudyTimerModel>(0, out var model) != Status.Ok) return;
            Model = model;
        }
        catch (JsonException error) { Debug.WriteLine(error); return; }
        // Once for each id: the event of an alert, the one of the change and the read at launch all carry it.
        if (Model!.Alert is { } rang && rang.Id != _sounded)
        {
            _sounded = rang.Id;
            alert(rang);
        }
        Schedule();
        Changed?.Invoke();
    }

    private void Schedule()
    {
        if (!IsShown || Model is not { State: StudyTimerState.Running } model)
        {
            _tick?.Dispose();
            _tick = null;
            return;
        }
        var wait = TimerModel.UntilNext(model, Now);
        if (_tick is null) _tick = time.CreateTimer(_ => ui.TryEnqueue(Tick), null, wait, Timeout.InfiniteTimeSpan);
        else _tick.Change(wait, Timeout.InfiniteTimeSpan);
    }

    private void Tick()
    {
        if (_tick is null) return; // hidden or stopped while the tick was on its way
        Ticked?.Invoke();
        Schedule();
    }

    // ----- Clicks. What they changed comes back as an event of the engine. -----

    /// <summary>False when a session is there: ask, naming <see cref="Current"/>, then <see cref="Replace"/>.</summary>
    public bool Start(TimerMode mode, int minutes) => engine()?.StartTimer(mode, minutes) != Status.Busy;

    public void Replace(TimerMode mode, int minutes) => engine()?.ReplaceTimer(mode, minutes);

    public string Current => Model is { } model ? TimerModel.Current(model, text) : "";

    public void Press(TimerButton button)
    {
        var live = engine();
        // The finished countdown again, at the length the engine remembers.
        if (button == TimerButton.StartAgain)
        {
            if (Model is { } done) live?.StartTimer(TimerMode.Countdown, (int)done.CountdownMinutes);
            return;
        }
        _ = button switch
        {
            TimerButton.Pause => live?.PauseTimer(),
            TimerButton.Resume or TimerButton.StartStudying => live?.ResumeTimer(),
            TimerButton.Skip => live?.SkipTimerPhase(),
            _ => live?.StopTimer(),
        };
    }

    public void SetPomodoro(int study, int shortBreak, int longBreak, int every)
    {
        if (Model?.Pomodoro != new StudyTimerPomodoro(study, shortBreak, longBreak, every)) engine()?.SetPomodoro(study, shortBreak, longBreak, every);
    }

    public string? Tooltip => TimerModel.Tooltip(Model, Now, text);
}
