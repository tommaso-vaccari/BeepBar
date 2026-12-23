using System.Runtime.InteropServices;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Windows.Graphics;
using WinRT.Interop;

namespace BeepBar.App;

/// <summary>The window around <see cref="ShellView"/>: its size and its system parts.</summary>
public sealed partial class MainWindow : Window
{
    internal MainWindow(ShellView shell)
    {
        InitializeComponent();
        Title = "BeepBar";
        Content = shell;
        shell.Attach(this);
        AppWindow.SetIcon("Assets/AppIcon/BeepBar.ico");
        Place();
        Activated += OnFirstActivated;
    }

    /// <summary>The size of the boards, smaller on a small screen, in the middle of it.</summary>
    private void Place()
    {
        double scale = GetDpiForWindow(WindowNative.GetWindowHandle(this)) / 96.0;
        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest).WorkArea;
        int width = (int)Math.Min(1328 * scale, area.Width * .95), height = (int)Math.Min(808 * scale, area.Height * .95);
        AppWindow.MoveAndResize(new RectInt32(area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height));
        if (AppWindow.Presenter is OverlappedPresenter presenter)
            (presenter.PreferredMinimumWidth, presenter.PreferredMinimumHeight) = ((int)(560 * scale), (int)(400 * scale));
    }

    // B1 (#440): process start to the first window activation.
    private void OnFirstActivated(object sender, WindowActivatedEventArgs e)
    {
        Activated -= OnFirstActivated;
        StartupLog.Reached("startup-to-first-activation");
    }

    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForWindow(nint window);
}
