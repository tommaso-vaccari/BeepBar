using System.Diagnostics;
using System.Numerics;
using System.Runtime.InteropServices;
using BeepBar.Core.Interop.Contract;
using Microsoft.UI.Composition;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using VirtualKey = Windows.System.VirtualKey;
using WinRT.Interop;

namespace BeepBar.App;

/// <summary>The notification area icon, its short menu and the window that hosts the panel. UI thread only.</summary>
internal sealed partial class TrayHost : IDisposable
{
    private readonly DispatcherQueue _queue = DispatcherQueue.GetForCurrentThread();
    private readonly NativeTrayIcon _icon;
    private readonly DispatcherQueueTimer _retry, _frames, _doubleClick;
    private readonly TrayIconMotion _motion = new(TimeProvider.System);
    private readonly Func<string, string> _text;
    private readonly Func<TrayHost, FrameworkElement> _content;
    private readonly Action _open, _sync, _quit, _ask;
    private readonly Func<string?> _notice;
    private readonly IconClicks _clicks = new(TimeProvider.System);
    private readonly IconRetry _registration;
    private TrayModel? _model;
    private string _tip = "BeepBar";
    private Window? _panel;
    private TaskbarEdge _edge;
    private RectInt32 _iconBounds;
    private TaskbarEdge _taskbar;
    private bool _closing;
    private bool _preparing;
    private bool _placing;
    private bool _disposed, _isTipDue;

    /// <summary>False while Windows has not accepted the icon, as early during sign-in.</summary>
    public bool IsVisible => _icon.IsRegistered;
    public bool IsPanelOpen => _panel?.AppWindow.IsVisible == true;
    /// <summary>The panel exists and is not shown: its memory is not needed now.</summary>
    public event Action? PanelIdle;
    /// <summary>The panel is about to show, or was dismissed: its content follows the engine only in between.</summary>
    public event Action? PanelOpening, PanelClosed;
    /// <summary>The user has the panel on screen, or no longer. Unlike <see cref="PanelOpening"/>, not raised when it is only made ready.</summary>
    public event Action<bool>? PanelShown;
    /// <summary>Opens the page of Windows where the user keeps the icon next to the clock. No app can do it by itself.</summary>
    public required Action KeepInSight { get; init; }
    /// <summary>The study timer's line while a session is there (#951), with the time of now.</summary>
    public required Func<string?> Timer { get; init; }

    public TrayHost(nint window, Func<string, string> text, Func<TrayHost, FrameworkElement> content, Action open, Action sync, Action quit, Func<string?> notice, Action ask)
    {
        (_text, _content, _open, _sync, _quit, _notice, _ask) = (text, content, open, sync, quit, notice, ask);
        _icon = new NativeTrayIcon(window, "BeepBar", () => Queue(Clicked), () => _queue.TryEnqueue(ShowMenu))
        {
            Lost = () => _registration!.Lost(),
            Hover = Hovered,
            Press = () => _queue.TryEnqueue(_clicks.Pressed),
            Key = () => Queue(started => { if (_clicks.Key()) Open(started); }),
        };
        _retry = _queue.CreateTimer();
        _retry.Interval = TimeSpan.FromSeconds(2);
        _retry.IsRepeating = false;
        _frames = _queue.CreateTimer(); // runs only while the icon moves
        _frames.Interval = TimeSpan.FromMilliseconds(33);
        _frames.Tick += (_, _) => { _motion.Step(); DrawIcon(); };
        _doubleClick = _queue.CreateTimer();
        _doubleClick.Interval = TimeSpan.FromMilliseconds(GetDoubleClickTime());
        _doubleClick.IsRepeating = false;
        _doubleClick.Tick += (_, _) => { if (!_disposed && _panel is { } shown) shown.Content.IsHitTestVisible = true; };
        _registration = new(() => _disposed || _icon.Listen(), _retry.Start);
        _retry.Tick += (_, _) => _registration.Try();
        _registration.Try();
    }

    private void Queue(Action<long> action)
    {
        long started = Stopwatch.GetTimestamp();
        _queue.TryEnqueue(() => { if (!_disposed) action(started); });
    }

    public void Update(TrayModel? model)
    {
        _model = model;
        var icon = model?.Icon ?? TrayIcon.Idle;
        _tip = Tip();
        _motion.Show(icon, model?.Progress, model?.LastSyncAt, _icon.IsRegistered && new Windows.UI.ViewManagement.UISettings().AnimationsEnabled);
        DrawIcon();
        _registration.Shows(icon.ToString(), _tip, _icon.IsRegistered);
    }

    /// <summary>The status line stays under the timer's when there is something to say about the sync.</summary>
    private string Tip()
    {
        string status = TrayState.Tooltip(_model, _text);
        if (Timer() is not { } timer) return status;
        return _model?.Icon is null or TrayIcon.Idle ? timer : $"{timer}\n{status}";
    }

    /// <summary>The session changed.</summary>
    public void UpdateTip()
    {
        if (_disposed) return;
        string tip = Tip();
        if (tip == _tip) return;
        _tip = tip;
        DrawIcon();
    }

    /// <summary>
    /// The pointer is on the icon: the time in the tooltip is brought up to now, before Windows shows it. No clock runs
    /// for it (B2): while nobody points at the icon nobody reads the time.
    /// </summary>
    private void Hovered()
    {
        Prepare();
        // Queued: the Shell must not be asked from inside its own message.
        if (_isTipDue || Timer() is null) return;
        _isTipDue = _queue.TryEnqueue(() =>
        {
            _isTipDue = false;
            UpdateTip();
        });
    }

    private void DrawIcon()
    {
        if (_disposed) return;
        if (!_motion.IsMoving) _frames.Stop();
        else if (!_frames.IsRunning) _frames.Start();
        _icon.Show(_motion.Frame, _tip);
    }

    public void OpenMain() { Hide(); _open(); }
    public void Quit() { Hide(); _quit(); }

    /// <summary>
    /// The first window loads WinUI, about 100 ms. The pointer reaches the icon before it clicks, so that is when the
    /// panel is made: at start it would cost memory for a panel the user may never open.
    /// </summary>
    private void Prepare()
    {
        if (_panel is not null || _preparing) return;
        _preparing = _queue.TryEnqueue(() =>
        {
            if (_disposed || _panel is not null) return;
            _panel = CreatePanel();
            // Drawn once now, so that the click finds everything but the latest changes made.
            PanelOpening?.Invoke();
            PanelClosed?.Invoke();
            PanelIdle?.Invoke();
        });
    }

    private void Clicked(long started)
    {
        if (_clicks.Released()) Open(started);
        else { Hide(); _icon.ReturnFocus(); }
    }

    /// <param name="started">When the click arrived.</param>
    private void Open(long started)
    {
        var panel = _panel ??= CreatePanel();
        _closing = false;
        PanelOpening?.Invoke();
        _clicks.Shown();
        // Read once: the overflow area closes, and its icon goes, when the panel takes the focus.
        PointInt32 anchor = _icon.Anchor();
        if (!_icon.TryGetBounds(out _iconBounds)) _iconBounds = new RectInt32(anchor.X, anchor.Y, 0, 0);
        _taskbar = NativeTrayIcon.Edge();
        Place(panel);
        // The panel covers the overflow area: the second click of a double click would press what is there, even Quit.
        bool covers = IsInOverflow(_iconBounds, _taskbar);
        _doubleClick.Stop();
        panel.Content.IsHitTestVisible = !covers;
        if (covers) _doubleClick.Start();
        Animate((FrameworkElement)panel.Content, opening: true);
        panel.Activate();
        SetForegroundWindow(WindowNative.GetWindowHandle(panel));
        PanelShown?.Invoke(true);
        // B6 (#440): click to the first rendered frame.
        StartupLog.NextFrame("panel-open-to-first-frame", started);
    }

    public void Hide()
    {
        if (!IsPanelOpen || _closing) return;
        _closing = true;
        _clicks.Dismissed();
        PanelClosed?.Invoke();
        PanelShown?.Invoke(false);
        var panel = _panel!;
        Animate((FrameworkElement)panel.Content, opening: false, () =>
        {
            if (!_closing || _disposed) return; // opened again meanwhile
            _closing = false;
            panel.AppWindow.Hide();
            PanelIdle?.Invoke();
        });
    }

    /// <summary>The content of the open panel changed its height.</summary>
    public void Resize()
    {
        if (_placing || !IsPanelOpen) return;
        _placing = _queue.TryEnqueue(() =>
        {
            _placing = false;
            if (!_disposed && IsPanelOpen && !_closing) Place(_panel!);
        });
    }

    private Window CreatePanel()
    {
        var window = new Window { Title = "BeepBar", Content = _content(this), SystemBackdrop = new DesktopAcrylicBackdrop() };
        // Not CreateForToolWindow: it keeps a 3 pixel frame, light on the dark panel and taken from the content.
        var presenter = OverlappedPresenter.CreateForContextMenu();
        presenter.SetBorderAndTitleBar(false, false);
        presenter.IsResizable = presenter.IsMaximizable = presenter.IsMinimizable = false;
        presenter.IsAlwaysOnTop = true;
        window.AppWindow.SetPresenter(presenter);
        try { window.AppWindow.IsShownInSwitchers = false; }
        catch (NotImplementedException) { } // Explorer is not running, so there is no taskbar to be on
        int round = 2; // DWMWCP_ROUND: a window without a border gets no rounded corners by itself
        _ = DwmSetWindowAttribute(WindowNative.GetWindowHandle(window), 33, ref round, sizeof(int));
        window.Activated += (_, e) =>
        {
            if (e.WindowActivationState == WindowActivationState.Deactivated) Hide();
        };
        window.AppWindow.Closing += (_, e) =>
        {
            if (_disposed) return;
            e.Cancel = true; // Alt+F4
            Hide();
        };
        var content = (FrameworkElement)window.Content;
        var escape = new KeyboardAccelerator { Key = VirtualKey.Escape };
        escape.Invoked += (_, e) => { e.Handled = true; Hide(); _queue.TryEnqueue(_icon.ReturnFocus); }; // the Shell later: see Place
        content.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        content.KeyboardAccelerators.Add(escape);
        // Controls get their templates, and so their real height, only once they are in a shown window.
        content.Loaded += (_, _) => { if (!_disposed && IsPanelOpen) Place(window); };
        return window;
    }

    /// <summary>Runs inside XAML's layout too, so it must not ask the Shell: that handles other messages meanwhile, and WinUI ends the process.</summary>
    private void Place(Window window)
    {
        PixelRect icon = Pixels(_iconBounds);
        var display = DisplayArea.GetFromPoint(new PointInt32(icon.CenterX, icon.CenterY), DisplayAreaFallback.Primary);
        // Moving first gives the window the scale of the monitor that shows the icon.
        if (DisplayArea.GetFromWindowId(window.AppWindow.Id, DisplayAreaFallback.Primary).DisplayId != display.DisplayId)
            window.AppWindow.Move(new PointInt32(display.WorkArea.X, display.WorkArea.Y));
        uint dpi = GetDpiForWindow(WindowNative.GetWindowHandle(window));
        double scale = dpi == 0 ? 1 : dpi / 96.0;
        var content = (FrameworkElement)window.Content;
        content.Measure(new Windows.Foundation.Size(TrayPanel.Width, display.WorkArea.Height / scale));
        (PixelRect bounds, _edge) = FlyoutPlacement.Place(icon, Pixels(display.WorkArea), Pixels(display.OuterBounds),
            TrayPanel.Width, content.DesiredSize.Height, scale, _taskbar);
        window.AppWindow.MoveAndResize(new RectInt32(bounds.X, bounds.Y, bounds.Width, bounds.Height));
    }

    /// <summary>The Fluent flyout motion: in from the taskbar's side and decelerating, out faster. Nothing when animations are off in Windows.</summary>
    private void Animate(FrameworkElement content, bool opening, Action? done = null)
    {
        var visual = ElementCompositionPreview.GetElementVisual(content);
        ElementCompositionPreview.SetIsTranslationEnabled(content, true);
        if (!new Windows.UI.ViewManagement.UISettings().AnimationsEnabled)
        {
            visual.StopAnimation("Opacity");
            visual.StopAnimation("Translation"); // the last close may have left it moved
            visual.Opacity = 1;
            visual.Properties.InsertVector3("Translation", Vector3.Zero);
            done?.Invoke();
            return;
        }
        Vector3 away = _edge switch
        {
            TaskbarEdge.Top => new(0, -40, 0),
            TaskbarEdge.Left => new(-40, 0, 0),
            TaskbarEdge.Right => new(40, 0, 0),
            _ => new(0, 40, 0),
        };
        var compositor = visual.Compositor;
        var ease = opening ? compositor.CreateCubicBezierEasingFunction(new(0, 0), new(0, 1)) : compositor.CreateCubicBezierEasingFunction(new(1, 0), new(1, 1));
        var duration = TimeSpan.FromMilliseconds(opening ? 187 : 120);
        var slide = compositor.CreateVector3KeyFrameAnimation();
        slide.Duration = duration;
        slide.InsertKeyFrame(0, opening ? away : Vector3.Zero);
        slide.InsertKeyFrame(1, opening ? Vector3.Zero : away, ease);
        var fade = compositor.CreateScalarKeyFrameAnimation();
        fade.Duration = duration;
        fade.InsertKeyFrame(0, opening ? 0 : 1);
        fade.InsertKeyFrame(1, opening ? 1 : 0, ease);
        var batch = compositor.CreateScopedBatch(CompositionBatchTypes.Animation);
        visual.StartAnimation("Translation", slide);
        visual.StartAnimation("Opacity", fade);
        batch.End();
        if (done is not null) batch.Completed += (_, _) => done();
    }

    private void ShowMenu()
    {
        if (_disposed) return;
        Hide();
        string? keep = _icon.TryGetBounds(out var bounds) && IsInOverflow(bounds, NativeTrayIcon.Edge()) ? _text("TourKeepInSight") : null;
        switch (_icon.ShowMenu(_text("open_beepbar_769d77"), _text("sync_now_875b23"), _text("quit_beepbar_337fc3"), TrayState.CanSync(_model), _notice(), keep))
        {
            case 1: _open(); break;
            case 2: _sync(); break;
            case 3: _quit(); break;
            case 4: _ask(); break;
            case 5: KeepInSight(); break;
        }
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        _retry.Stop();
        _frames.Stop();
        _doubleClick.Stop();
        _icon.Dispose();
        _panel?.Close();
    }

    private static bool IsInOverflow(RectInt32 bounds, TaskbarEdge edge)
    {
        var icon = Pixels(bounds);
        var display = DisplayArea.GetFromPoint(new PointInt32(icon.CenterX, icon.CenterY), DisplayAreaFallback.Primary);
        return FlyoutPlacement.IsInOverflow(icon, Pixels(display.WorkArea), Pixels(display.OuterBounds), edge);
    }

    private static PixelRect Pixels(RectInt32 r) => new(r.X, r.Y, r.Width, r.Height);

    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForWindow(nint window);
    [LibraryImport("user32.dll")]
    private static partial uint GetDoubleClickTime();
    [LibraryImport("user32.dll")]
    private static partial int SetForegroundWindow(nint window);
    [LibraryImport("dwmapi.dll")]
    private static partial int DwmSetWindowAttribute(nint window, uint attribute, ref int value, int size);
}
