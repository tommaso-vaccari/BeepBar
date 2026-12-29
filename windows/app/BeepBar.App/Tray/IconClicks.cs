namespace BeepBar.App;

/// <summary>
/// What a click on the notification area icon does. The press takes the focus from the open panel, which closes at
/// once like every flyout, so the release must not open it again. Windows does not order the two for us.
/// </summary>
internal sealed class IconClicks(TimeProvider time)
{
    /// <summary>A press this soon after the panel lost the focus is the click that took it.</summary>
    private static readonly TimeSpan SameClick = TimeSpan.FromMilliseconds(250);

    private bool _open;
    private long? _dismissed;
    private bool _pressed;
    private bool _pressClosed;

    public void Shown() => _open = true;

    public void Dismissed()
    {
        _open = false;
        _dismissed = time.GetTimestamp();
    }

    public void Pressed()
    {
        _pressed = true;
        _pressClosed = _open || (_dismissed is { } at && time.GetElapsedTime(at) < SameClick);
    }

    /// <summary>True when the click opens the panel, false when it closes it.</summary>
    public bool Released()
    {
        if (!_pressed) Pressed(); // not every input reports it
        bool closed = _pressClosed;
        _pressed = _pressClosed = false;
        _dismissed = null;
        return !closed && !_open;
    }

    /// <summary>Enter or Space on the icon: opens. Esc closes the panel, which has the focus while it is open.</summary>
    public bool Key() => !_open;
}
