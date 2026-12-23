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
        Place(this, 1328, 808);
        shell.Loaded += (_, _) =>
        {
            LimitSize(shell.XamlRoot.RasterizationScale);
            shell.XamlRoot.Changed += (root, _) => LimitSize(root.RasterizationScale);
        };
        Activated += OnFirstActivated;
    }

    /// <summary>That size, smaller on a small screen, in the middle of it.</summary>
    internal static void Place(Window window, double wide, double high)
    {
        double scale = GetDpiForWindow(WindowNative.GetWindowHandle(window)) / 96.0;
        var area = DisplayArea.GetFromWindowId(window.AppWindow.Id, DisplayAreaFallback.Nearest).WorkArea;
        int width = (int)Math.Min(wide * scale, area.Width * .95), height = (int)Math.Min(high * scale, area.Height * .95);
        window.AppWindow.MoveAndResize(new RectInt32(area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height));
    }

    /// <summary>In physical pixels, so again for each screen.</summary>
    private void LimitSize(double scale)
    {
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
