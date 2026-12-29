using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>
/// The host's half of the scheduler split (docs/windows-c-api.md): the engine decides when an automatic run is due,
/// this holds one one-shot timer for it. Nothing is armed while there is nothing to wait for (B2). UI thread only.
/// </summary>
internal sealed class AutomaticSyncTimer : IDisposable
{
    /// <summary>When to offer a deferred run again. macOS picks this itself; the engine leaves it to the host.</summary>
    internal static readonly TimeSpan RetryDelay = TimeSpan.FromMinutes(15);
    /// <summary>
    /// The longest wait the engine publishes: after a refusal, <c>Retry-After</c> (at most 24 h) plus up to a fifth, rounded
    /// up to the second (#866, <c>ServerBackoff</c>). A date further away than this was counted before the clock was put back.
    /// It counts as due, or automatic sync would stand still until then; a .NET timer does not even take more than about 49 days.
    /// </summary>
    private static readonly TimeSpan LongestWait = TimeSpan.FromSeconds(86_400 * 6 / 5 + 1);

    private TimeSpan Left(DateTimeOffset due) => due - _time.GetUtcNow() is var left && left > TimeSpan.Zero && left <= LongestWait ? left : TimeSpan.Zero;

    private readonly TimeProvider _time;
    private readonly Func<int> _tick;
    private readonly ITimer _timer;
    private DateTimeOffset? _due;
    private DateTimeOffset? _ticked;
    private bool _retry;
    private bool _lowPower;
    private bool _started;

    public AutomaticSyncTimer(TimeProvider time, IUiDispatcher ui, Func<int> tick)
    {
        _time = time;
        _tick = tick;
        _timer = time.CreateTimer(_ => ui.TryEnqueue(Fire), null, Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan);
    }

    public void Update(DateTimeOffset? nextRun, SyncStatusSchedule? schedule)
    {
        // Still the date that has already been offered: what Fire decided stands until the engine publishes a new one.
        if (nextRun is not null && nextRun == _ticked && schedule is { IsWanted: true, RetryPending: false }) return;
        // Also during a Data Saver pause. The engine watches the network then, but not after a tick it put off for
        // energy saver or a running sync, and the status looks the same.
        _retry = schedule is { IsWanted: true, RetryPending: true };
        // A retry keeps the time it already has: other status changes must not postpone it.
        _due = _retry ? _due ?? _time.GetUtcNow() + RetryDelay
            : schedule is { IsWanted: true, RetryPending: false } ? nextRun : null;
        Arm();
    }

    /// <summary>Nothing is offered before this: the engine takes a network it has not heard of for one without limits.</summary>
    public void Start()
    {
        _started = true;
        Arm();
    }

    /// <summary>The engine defers every automatic run in energy saver, so a retry waits for it to end.</summary>
    public void SetLowPower(bool lowPower)
    {
        if (_lowPower && !lowPower && _retry) _due = _time.GetUtcNow();
        _lowPower = lowPower;
        Arm();
    }

    /// <summary>Counts the time again from the clock. Windows timers stand still while the PC sleeps.</summary>
    public void Arm()
    {
        TimeSpan wait = Timeout.InfiniteTimeSpan;
        if (_started && _due is { } due && !(_retry && _lowPower))
            // Whole milliseconds, rounded up: a timer that fires a fraction early would only be armed again.
            wait = TimeSpan.FromMilliseconds(Math.Ceiling(Left(due).TotalMilliseconds));
        _timer.Change(wait, Timeout.InfiniteTimeSpan);
    }

    private void Fire()
    {
        // The date may have moved between the timer's thread and this one.
        if (_due is not { } due || (_retry && _lowPower)) return;
        if (Left(due) > TimeSpan.Zero) { Arm(); return; }
        if (!_retry) _ticked = due;
        // A tick that is deferred again changes nothing the engine would announce, so the retry is set here.
        _retry = true;
        _due = _time.GetUtcNow() + RetryDelay;
        if (_tick() is not (Status.Ok or Status.Busy)) { _due = null; _retry = false; } // no schedule wanted: the next status says when
        Arm();
    }

    public void Dispose() { _due = null; _timer.Dispose(); }
}
