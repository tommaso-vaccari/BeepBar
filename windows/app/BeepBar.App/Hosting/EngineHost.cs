using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>
/// The process side of the live engine: forwards what only Windows knows (network, energy saver, resume, the due
/// automatic sync) and winds the engine down before exit. UI thread only, as the C ABI requires serialized calls.
/// </summary>
internal sealed class EngineHost
{
    /// <summary>How long a quit waits for a running sync to stop: the Mac's limit, and B8. An interrupted run is recovered from its journal.</summary>
    internal static readonly TimeSpan DrainLimit = TimeSpan.FromSeconds(5);

    private readonly TimeProvider _time;
    private readonly TimeSpan _drainLimit;
    private readonly AutomaticSyncTimer _timer;
    private (bool Reachable, bool Metered)? _network;
    private bool? _lowPower;
    private bool _stopping;
    private bool _accepted;
    private Task? _shutdown;

    public Engine Engine { get; }
    /// <summary>A run is under way: quitting now would cut it short.</summary>
    public bool SyncRunning { get; private set; }
    public event Action<TrayModel?>? TrayChanged;
    /// <summary>The engine published something: the <see cref="EngineEventKind"/>, for what an open window or panel reads itself.</summary>
    public event Action<int>? Published;

    public EngineHost(Engine engine, IUiDispatcher ui, TimeProvider time, TimeSpan? drainLimit = null)
    {
        Engine = engine;
        _time = time;
        _drainLimit = drainLimit ?? DrainLimit;
        _timer = new AutomaticSyncTimer(time, ui, engine.HostTick);
        engine.EventReceived += OnEvent;
        ReadSchedule(); // what was published before the subscription
    }

    public void SetNetwork(bool reachable, bool metered)
    {
        // Windows raises several notifications for one change.
        if (_stopping || _network == (reachable, metered)) return;
        bool first = _network is null;
        _network = (reachable, metered);
        Engine.SetNetwork(reachable, metered);
        if (first) _timer.Start();
    }

    public void SetPower(bool lowPower)
    {
        if (_stopping || _lowPower == lowPower) return;
        _lowPower = lowPower;
        Engine.SetPower(lowPower); // before the timer: a retry must find the new state
        _timer.SetLowPower(lowPower);
    }

    public void Resumed()
    {
        if (!_stopping) _timer.Arm();
    }

    /// <summary>Stops new work, waits for the running sync to stop (at most the limit) and destroys the engine. Repeated calls join the first.</summary>
    public Task ShutdownAsync() => _shutdown ??= DrainAsync();

    /// <summary>The same for the end of the Windows session, where the process ends as soon as the message returns.</summary>
    public void ShutdownNow()
    {
        RequestShutdown();
        // Completed on a Core thread, so blocking the UI thread here cannot deadlock.
        if (_accepted) Engine.ShutdownReady.Wait(_drainLimit);
        Engine.Dispose();
    }

    private async Task DrainAsync()
    {
        RequestShutdown();
        if (_accepted)
        {
            try { await Engine.ShutdownReady.WaitAsync(_drainLimit, _time); }
            catch (TimeoutException) { Debug.WriteLine("The engine did not stop in time."); }
        }
        Engine.Dispose();
    }

    private void RequestShutdown()
    {
        if (_stopping) return;
        _stopping = true;
        Engine.EventReceived -= OnEvent;
        _timer.Dispose();
        _accepted = Engine.RequestShutdown() == Status.Ok;
    }

    private void OnEvent(EngineEvent e)
    {
        if (e.Kind is EngineEventKind.SyncStatus or EngineEventKind.RunEnded) ReadSchedule();
        if (e.Kind == EngineEventKind.Notification) return;
        ReadTray();
        Published?.Invoke(e.Kind);
    }

    private void ReadSchedule()
    {
        var status = Read<SyncStatusModel>();
        SyncRunning = status?.Phase is SyncStatusPhase.Checking or SyncStatusPhase.Syncing or SyncStatusPhase.Cancelling;
        _timer.Update(status?.NextAutomaticRun, status?.Schedule);
    }

    /// <summary>Raises <see cref="TrayChanged"/> with what the notification area shows, null when the engine cannot tell.</summary>
    public void ReadTray() => TrayChanged?.Invoke(Read<TrayModel>());

    private T? Read<T>() where T : class, IReadModel
    {
        try { return Engine.Read<T>(0, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
