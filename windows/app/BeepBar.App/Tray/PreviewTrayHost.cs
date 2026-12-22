#if DEBUG
using System.Runtime.InteropServices;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Input;
using Windows.Graphics;
using Windows.System;
using WinRT.Interop;

namespace BeepBar.App;

internal sealed partial class PreviewTrayHost
{
    internal const int PanelWidth = 404; // Final win.css .pnl rule
    private const int AnchorGap = 8;
    private readonly Window main;
    private readonly NativeTrayIcon icon;
    private readonly Func<string, string> localize;
    private readonly Func<Action<Action?>, Action, Action, FrameworkElement> buildPanel;
    private Window? panel;
    private bool exiting;
    private bool relayoutQueued;
    private bool keepOpenForControlCheck;

    internal PreviewTrayHost(Window main, Func<string, string> localize, Func<Action<Action?>, Action, Action, FrameworkElement> buildPanel,
        string iconName = "idle")
    {
        this.main = main;
        this.localize = localize;
        this.buildPanel = buildPanel;
        icon = new NativeTrayIcon(WindowNative.GetWindowHandle(main), localize("beepbar_34eb1f"),
            () => main.DispatcherQueue.TryEnqueue(TogglePanel),
            () => main.DispatcherQueue.TryEnqueue(ShowMenu), iconName);
    }

    internal bool Attach()
    {
        if (!icon.Attach()) return false;
        main.AppWindow.Closing += (_, e) =>
        {
            if (exiting || !icon.IsRegistered) return;
            e.Cancel = true;
            HidePanel();
            main.AppWindow.Hide();
        };
        main.Closed += (_, _) =>
        {
            exiting = true;
            icon.Dispose();
            panel?.Close();
        };
        return true;
    }

    internal void OpenForControlCheck()
    {
        // An external UI Automation client may activate another window before invoking a control.
        keepOpenForControlCheck = true;
        main.AppWindow.Hide();
        TogglePanel();
    }

    private void TogglePanel()
    {
        if (exiting) return;
        if (panel?.AppWindow.IsVisible == true)
        {
            HidePanel();
            icon.ReturnFocus();
            return;
        }

        panel ??= CreatePanel();
        PositionPanel(icon.Anchor(), panel);
        panel.Activate();
    }

    private Window CreatePanel()
    {
        var window = new Window { Title = localize("beepbar_34eb1f"), Content = buildPanel(OpenMain, Quit, RequestRelayout) };
        var presenter = OverlappedPresenter.CreateForToolWindow();
        presenter.SetBorderAndTitleBar(false, false);
        presenter.IsResizable = false;
        presenter.IsMaximizable = false;
        presenter.IsMinimizable = false;
        presenter.IsAlwaysOnTop = true;
        window.AppWindow.SetPresenter(presenter);
        window.AppWindow.IsShownInSwitchers = false;
        window.Activated += (_, e) =>
        {
            if (!keepOpenForControlCheck && e.WindowActivationState == WindowActivationState.Deactivated && !icon.CursorIsOverIcon())
                HidePanel();
        };
        window.AppWindow.Closing += (_, e) =>
        {
            if (exiting) return;
            e.Cancel = true;
            HidePanel();
        };
        var escape = new KeyboardAccelerator { Key = VirtualKey.Escape };
        escape.Invoked += (_, e) =>
        {
            e.Handled = true;
            HidePanel();
            icon.ReturnFocus();
        };
        var content = (FrameworkElement)window.Content;
        content.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        content.KeyboardAccelerators.Add(escape);
        return window;
    }

    private void RequestRelayout()
    {
        if (exiting || relayoutQueued || panel?.AppWindow.IsVisible != true) return;
        relayoutQueued = main.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            relayoutQueued = false;
            if (!exiting && panel?.AppWindow.IsVisible == true) PositionPanel(icon.Anchor(), panel);
        });
    }

    private void PositionPanel(PointInt32 anchor, Window window)
    {
        var display = DisplayArea.GetFromPoint(anchor, DisplayAreaFallback.Primary);
        RectInt32 work = display.WorkArea;
        // Moving first updates the popup HWND's DPI when the tray is on another display.
        if (DisplayArea.GetFromWindowId(window.AppWindow.Id, DisplayAreaFallback.Primary).DisplayId != display.DisplayId)
            window.AppWindow.Move(new PointInt32(work.X, work.Y));
        uint dpi = GetDpiForWindow(WindowNative.GetWindowHandle(window));
        double scale = dpi > 0 ? dpi / 96.0 : 1;
        var root = (FrameworkElement)window.Content;
        double contentWidth = Math.Min(PanelWidth, work.Width / scale);
        root.Measure(new Windows.Foundation.Size(contentWidth, work.Height / scale));
        int width = Math.Min((int)Math.Round(contentWidth * scale), work.Width);
        int height = Math.Min((int)Math.Ceiling(root.DesiredSize.Height * scale), work.Height);
        int gap = (int)Math.Round(AnchorGap * scale);
        icon.TryGetBounds(out RectInt32 iconBounds);
        if (iconBounds.Width == 0) iconBounds = new RectInt32(anchor.X, anchor.Y, 0, 0);

        int workRight = work.X + work.Width;
        int workBottom = work.Y + work.Height;
        int x = anchor.X - width / 2;
        int y = Math.Min(workBottom, iconBounds.Y - gap) - height;
        if (anchor.Y < work.Y) y = Math.Max(work.Y, iconBounds.Y + iconBounds.Height + gap);
        else if (anchor.X < work.X || anchor.X >= workRight)
        {
            x = anchor.X < work.X ? work.X : workRight - width;
            y = anchor.Y - height / 2;
        }
        x = Math.Clamp(x, work.X, workRight - width);
        y = Math.Clamp(y, work.Y, workBottom - height);
        if (window.AppWindow.IsVisible)
        {
            // The borderless panel has the same client and window bounds. A single native
            // resize and move keeps the open panel focused during an accordion change.
            const uint noZOrderOrActivation = 0x0004 | 0x0010;
            if (SetWindowPos(WindowNative.GetWindowHandle(window), 0, x, y, width, height, noZOrderOrActivation) != 0) return;
        }
        window.AppWindow.ResizeClient(new SizeInt32(width, height));
        window.AppWindow.Move(new PointInt32(x, y));
    }

    private void HidePanel()
    {
        if (panel?.AppWindow.IsVisible == true) panel.AppWindow.Hide();
    }

    private void OpenMain(Action? navigate = null)
    {
        if (exiting) return;
        HidePanel();
        navigate?.Invoke();
        main.AppWindow.Show();
        if (main.AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized }) icon.RestoreWindow();
        main.Activate();
    }

    private void ShowMenu()
    {
        if (exiting) return;
        HidePanel();
        uint command = icon.ShowMenu(localize("open_beepbar_769d77"), localize("sync_now_875b23"),
            localize("quit_beepbar_337fc3"), canSync: false);
        if (command == 1) OpenMain();
        if (command == 3) Quit();
    }

    private void Quit()
    {
        if (exiting) return;
        exiting = true;
        main.Close();
    }

    internal async Task CheckAndCapture(string? snapshot)
    {
        var closing = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        try
        {
            if (!icon.TryGetBounds(out _)) throw new InvalidOperationException("Explorer did not register the BeepBar notification icon.");
            main.AppWindow.Closing += SignalClosing;
            icon.RequestClose();
            try { await closing.Task.WaitAsync(TimeSpan.FromSeconds(4)); }
            finally { main.AppWindow.Closing -= SignalClosing; }
            if (main.AppWindow.IsVisible || !icon.TryGetBounds(out _)) throw new InvalidOperationException("Closing the main window should keep the icon registered.");

            TogglePanel();
            if (panel?.AppWindow.IsVisible != true) throw new InvalidOperationException("The tray panel did not open.");
            if (snapshot is not null)
            {
                var content = (FrameworkElement)panel.Content;
                if (!content.IsLoaded)
                {
                    var loaded = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                    void OnLoaded(object sender, RoutedEventArgs e) => loaded.TrySetResult();
                    content.Loaded += OnLoaded;
                    try { await loaded.Task.WaitAsync(TimeSpan.FromSeconds(4)); }
                    finally { content.Loaded -= OnLoaded; }
                }
                await PreviewCapture.Save(content, Path.GetFullPath(snapshot), includeBounds: true);
            }
            TogglePanel();
            if (panel.AppWindow.IsVisible) throw new InvalidOperationException("The second activation did not dismiss the tray panel.");
            TogglePanel();
            OpenMain();
            if (!main.AppWindow.IsVisible || panel.AppWindow.IsVisible) throw new InvalidOperationException("The tray action did not restore the main window.");
        }
        catch (Exception error) { Console.Error.WriteLine(error); Environment.ExitCode = 1; }
        finally { Quit(); }

        void SignalClosing(AppWindow sender, AppWindowClosingEventArgs e) => closing.TrySetResult();
    }

    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForWindow(nint window);

    [LibraryImport("user32.dll")]
    private static partial int SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint flags);
}
#endif
