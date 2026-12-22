using System.Runtime.InteropServices;
using BeepBar.Core.Interop;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Windows.Graphics;
using WinRT.Interop;

namespace BeepBar.App;

/// <summary>What a page gets from the app, here with a fixed state: the engine, the time and the texts.</summary>
internal sealed record ParityContext(Engine Engine, TimeProvider Time, Func<string, string> Text);

/// <summary>
/// "--parity BOARD --snapshot FILE.png" for the pages of the real app (#477): the engine is a fixture, everything above
/// it is the code that ships. Boards that are not listed here are still drawn by <see cref="HomePreview"/>; a page
/// moves over when its screen is built. Debug builds only: the project leaves this folder out of a release.
/// </summary>
internal static partial class ParityHarness
{
    private sealed record Page(Func<ParityContext, FrameworkElement> Build, double Width, double Height, bool Dark = false);

    private static readonly Dictionary<string, Page> Pages = new(StringComparer.Ordinal)
    {
        ["SelfTest"] = new(SelfTestPage.Build, 400, 300),
    };

    public static bool TryLaunch(out Window? window)
    {
        window = null;
        string[] args = Environment.GetCommandLineArgs();
        if (Value("--parity") is not { } board || !Pages.TryGetValue(board, out var page)) return false;
        if (Value("--snapshot") is not { } snapshot || !snapshot.EndsWith(".png", StringComparison.OrdinalIgnoreCase))
        {
            Console.Error.WriteLine("--parity requires --snapshot with a PNG file path.");
            Environment.ExitCode = 2;
            Application.Current.Exit();
            return true;
        }

        try { window = Show(board, page, snapshot); }
        catch (Exception error)
        {
            Console.Error.WriteLine(error);
            Environment.ExitCode = 1;
            Application.Current.Exit();
        }
        return true;

        string? Value(string option)
        {
            int index = Array.IndexOf(args, option);
            return index >= 0 && index + 1 < args.Length ? args[index + 1] : null;
        }
    }

    private static Window Show(string board, Page page, string snapshot)
    {
        using var json = typeof(ParityHarness).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        var native = new FixtureNative(new ParityFixtures(json).Documents(board));
        var clock = new ParityClock();
        var engine = Engine.Create(native, new DispatcherQueueDispatcher(DispatcherQueue.GetForCurrentThread()), clock, "{}", out _)!;
        var content = page.Build(new ParityContext(engine, clock, HomePreview.ItalianTexts()));
        content.RequestedTheme = page.Dark ? ElementTheme.Dark : ElementTheme.Light;
        (content.Width, content.Height) = (page.Width, page.Height);
        content.HorizontalAlignment = HorizontalAlignment.Left;
        content.VerticalAlignment = VerticalAlignment.Top;

        var window = new Window { Content = content };
        double scale = GetDpiForWindow(WindowNative.GetWindowHandle(window)) / 96.0;
        window.AppWindow.ResizeClient(new SizeInt32((int)Math.Ceiling(page.Width * scale), (int)Math.Ceiling(page.Height * scale)));
        HomePreview.CaptureOnLoad(window, content, snapshot, includeBounds: true);
        window.Activate();
        return window;
    }

    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForWindow(nint window);
}
