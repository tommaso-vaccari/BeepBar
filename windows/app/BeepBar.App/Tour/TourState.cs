using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>What the overlay shows now.</summary>
/// <param name="Phase">Which of the step's cut-outs.</param>
/// <param name="Tag">The labels up to this order are there.</param>
/// <param name="Cursor">The element the drawn cursor goes to, null for no cursor.</param>
/// <param name="CursorTime">How long it takes to get there.</param>
/// <param name="Ripple">One more for each click that it shows.</param>
/// <param name="IsFinal">Everything of the step is there at once.</param>
internal sealed record TourFrame(TourStepsItem Step, int Phase = 0, long Tag = 0, string? Cursor = null, TimeSpan CursorTime = default, int Ripple = 0, bool Notification = false, bool IsFinal = false);

/// <summary>The guided tour without its drawing: the open step, and the script that plays on it (#480). UI thread only.</summary>
/// <param name="calm">Windows shows no animations: a step is there as it ends, without its script.</param>
internal sealed class TourState(TourModel tour, TimeProvider time, IUiDispatcher ui, Func<bool> calm)
{
    /// <summary>The longest the cursor takes to a place. The script says when it is there, not when it leaves.</summary>
    internal const long Travel = 900;

    private readonly record struct Cue(long At, TourStepsItemScriptItem? Event, string? Cursor = null, long Time = 0);

    private Cue[] _cues = [];
    private int _next, _run;
    private long _started;
    private ITimer? _timer;
    private bool _demo;

    /// <summary>Null before the start and after the end.</summary>
    public TourFrame? Shown { get; private set; }

    public event Action<TourFrame>? Changed;
    /// <summary>Another palette is shown, or the user's own again. On only while the script says so.</summary>
    public event Action<bool>? Demo;
    public event Action? Ended;

    public void Start() => Go(0);

    /// <summary>After the last step the tour is over.</summary>
    public void Next()
    {
        if (Shown is not { } shown) return;
        if (shown.Step.Index >= tour.Steps.Length - 1) End();
        else Go((int)shown.Step.Index + 1);
    }

    public void Back()
    {
        if (Shown is { Step.Index: > 0 and var index }) Go((int)index - 1);
    }

    /// <summary>Finished or skipped.</summary>
    public void End()
    {
        if (Shown is null) return;
        Stop();
        Shown = null;
        Ended?.Invoke();
    }

    /// <summary>The user has taken over: the step stays as it ends, and what they chose is not undone by the script.</summary>
    public void Settle()
    {
        if (Shown is not { IsFinal: false } shown) return;
        Stop();
        Show(Final(shown.Step));
    }

    private void Go(int index)
    {
        Stop();
        var step = tour.Steps[index];
        if (calm()) { Show(Final(step)); return; }
        (_cues, _next, _started) = ([.. Timeline(step)], 0, time.GetTimestamp());
        Show(new(step));
        Wait();
    }

    private static TourFrame Final(TourStepsItem step) =>
        new(step, Math.Max(0, step.Phases.Length - 1), step.Tags.Length == 0 ? 0 : step.Tags.Max(tag => tag.Order), Notification: step.Notification, IsFinal: true);

    /// <summary>The script, with the way of the cursor to each place that it names or labels.</summary>
    private static IEnumerable<Cue> Timeline(TourStepsItem step)
    {
        long from = 0;
        string? at = null;
        foreach (var cue in step.Script.OrderBy(cue => cue.At))
        {
            string? to = cue.Target ?? (cue.Tag is { } order ? step.Tags.FirstOrDefault(tag => tag.Order == order)?.Target : null);
            if (to is not null && to != at)
            {
                long leaves = Math.Max(from, cue.At - Travel);
                yield return new(leaves, null, to, cue.At - leaves);
                at = to;
            }
            yield return new(cue.At, cue);
            from = cue.At;
        }
    }

    private long Elapsed => (long)time.GetElapsedTime(_started).TotalMilliseconds;

    /// <summary>One timer, for the next cue only: none is left when the script is over.</summary>
    private void Wait()
    {
        _timer?.Dispose();
        _timer = null;
        if (_next == _cues.Length) return;
        int run = _run;
        _timer = time.CreateTimer(_ => ui.TryEnqueue(() => Play(run)), null, TimeSpan.FromMilliseconds(Math.Max(0, _cues[_next].At - Elapsed)), Timeout.InfiniteTimeSpan);
    }

    private void Play(int run)
    {
        if (run != _run || Shown is not { } frame) return; // of a step that was left while the timer was on its way here
        long now = Math.Max(Elapsed, _cues[_next].At); // a timer may come a little early
        bool? demo = null;
        for (; _next < _cues.Length && _cues[_next].At <= now; _next++)
        {
            var cue = _cues[_next];
            if (cue.Event is not { } said) { frame = frame with { Cursor = cue.Cursor, CursorTime = TimeSpan.FromMilliseconds(cue.Time) }; continue; }
            frame = frame with
            {
                Phase = (int)(said.Phase ?? frame.Phase), Tag = Math.Max(frame.Tag, said.Tag ?? 0),
                Ripple = frame.Ripple + (said.Ripple ? 1 : 0), Notification = frame.Notification || said.Notification,
            };
            // «SyncNow» is the gesture alone: a tour starts no sync.
            if (said.Action is TourStepsItemScriptItemAction.DemoPaletteOn or TourStepsItemScriptItemAction.DemoPaletteOff) demo = said.Action == TourStepsItemScriptItemAction.DemoPaletteOn;
        }
        Show(frame);
        Wait();
        if (demo is { } on) Try(on);
    }

    private void Show(TourFrame frame)
    {
        Shown = frame;
        Changed?.Invoke(frame);
    }

    private void Try(bool on)
    {
        if (on == _demo) return;
        _demo = on;
        Demo?.Invoke(on);
    }

    private void Stop()
    {
        _run++;
        _timer?.Dispose();
        _timer = null;
        Try(false);
    }
}
