using System.Runtime.InteropServices;

namespace BeepBar.App;

internal static partial class NativeDialog
{
    [LibraryImport("user32.dll", EntryPoint = "MessageBoxW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial int MessageBox(nint hWnd, string text, string caption, uint type);

    /// <summary>Modal error box with no owner window (MB_OK | MB_ICONERROR), usable before any window exists.</summary>
    public static void Error(string text) => MessageBox(0, text, "BeepBar", 0x10);

    /// <summary>The same box with Yes and No, in the words of Windows.</summary>
    public static bool Ask(string text) => MessageBox(0, text, "BeepBar", 0x10 | 0x4) == 6;
}
