namespace BeepBar.App;

/// <summary>
/// "Open BeepBar" from second launches. Windows tells the second process it succeeded even if nobody listens here yet
/// or any more, so a request is kept until it is handled. Any thread.
/// </summary>
internal sealed class LaunchRequests
{
    private readonly Lock _lock = new();
    private Action? _open;
    private bool _pending;

    public void Arrived()
    {
        Action? open;
        lock (_lock) { _pending = true; open = _open; }
        open?.Invoke();
    }

    /// <summary>Calls <paramref name="open"/> for each request, and now if one is waiting.</summary>
    public void Listen(Action open)
    {
        bool pending;
        lock (_lock) { _open = open; pending = _pending; }
        if (pending) open();
    }

    public void Handled() { lock (_lock) _pending = false; }

    /// <summary>Stops listening. True when a request is still waiting.</summary>
    public bool Close() { lock (_lock) { _open = null; return _pending; } }
}
