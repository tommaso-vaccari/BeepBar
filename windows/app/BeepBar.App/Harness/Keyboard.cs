using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace BeepBar.App;

/// <summary>Real keys for a check: XAML has no other way to raise them. They go to the window of the page alone, never to the one the user is in.</summary>
internal static partial class Keyboard
{
    private const uint KeyDown = 0x0100, KeyUp = 0x0101;

    /// <summary>One press of an arrow, back when the page has seen it.</summary>
    public static async Task PressAsync(UIElement page, VirtualKey arrow)
    {
        var arrived = new TaskCompletionSource();
        KeyEventHandler seen = (_, e) => { if (e.Key == arrow) arrived.TrySetResult(); };
        page.AddHandler(UIElement.KeyDownEvent, seen, handledEventsToo: true);
        var window = Microsoft.UI.Win32Interop.GetWindowFromWindowId(page.XamlRoot.ContentIslandEnvironment.AppWindowId);
        nint input = FindWindowEx(FindWindowEx(window, 0, "Microsoft.UI.Content.DesktopChildSiteBridge", null), 0, null, null);
        PostMessage(input, KeyDown, (nuint)arrow, 1 | 1 << 24);
        try { await arrived.Task.WaitAsync(TimeSpan.FromSeconds(5)); }
        finally
        {
            PostMessage(input, KeyUp, (nuint)arrow, unchecked((nint)0xC1000001));
            page.RemoveHandler(UIElement.KeyDownEvent, seen);
        }
    }

    [LibraryImport("user32.dll", EntryPoint = "FindWindowExW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial nint FindWindowEx(nint parent, nint after, string? type, string? title);

    [LibraryImport("user32.dll", EntryPoint = "PostMessageW")]
    private static partial int PostMessage(nint window, uint message, nuint wParam, nint lParam);
}
