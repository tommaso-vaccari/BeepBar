using Microsoft.UI.Dispatching;
using Windows.UI.ViewManagement;

namespace BeepBar.App;

/// <summary>Reads the contrast theme of Windows now and whenever its colours change (#850). Nothing runs in between. UI thread only.</summary>
internal sealed class ContrastWatch
{
    /// <summary>In a field: it says nothing more once it is collected.</summary>
    private readonly UISettings _colours = new();
    private readonly DispatcherQueue _queue;
    private bool _isReading; // Windows sends several messages for one change
    /// <summary>The last read ended a contrast theme. It may have come before WinUI's colours, so the next one draws once more.</summary>
    private bool _hasEnded;

    public ContrastWatch(HostWindow window, DispatcherQueue queue)
    {
        _queue = queue;
        Read();
        window.ColoursChanged += Later;
        // WinUI puts the new system colours in the resources after this event, on the UI thread, and the message above can come
        // before it. What was drawn from the message alone could keep the old ones. The event is on another thread.
        _colours.ColorValuesChanged += (_, _) => queue.TryEnqueue(Later);
    }

    /// <summary>Low: after WinUI, when it has heard of the change.</summary>
    private void Later() => _isReading = _isReading || _queue.TryEnqueue(DispatcherQueuePriority.Low, () =>
    {
        _isReading = false;
        Read();
    });

    private void Read()
    {
        bool isOn = new AccessibilitySettings().HighContrast, wasOn = Contrast.IsOn;
        if (isOn || wasOn || _hasEnded) Look.ReadContrastTheme();
        Contrast.Read(isOn, _hasEnded);
        _hasEnded = wasOn && !isOn;
    }
}
