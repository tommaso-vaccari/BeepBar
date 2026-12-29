using System.Diagnostics;
using System.Runtime.InteropServices;
using Windows.ApplicationModel.DataTransfer;

namespace BeepBar.App;

internal static class ClipboardText
{
    public static void Copy(string words)
    {
        var text = new DataPackage();
        text.SetText(words);
        // Another program can hold the clipboard, and nothing catches an error in a click.
        try { Clipboard.SetContent(text); }
        catch (COMException error) { Debug.WriteLine(error); }
    }
}
