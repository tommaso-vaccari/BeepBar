using System.Diagnostics;
using System.Runtime.InteropServices;
using Windows.ApplicationModel.DataTransfer;

namespace BeepBar.App;

internal static class ClipboardText
{
    public static void Copy(string words) => TryCopy(words);

    /// <summary>False when the clipboard did not take it.</summary>
    public static bool TryCopy(string words)
    {
        var text = new DataPackage();
        text.SetText(words);
        // Another program can hold the clipboard, and nothing catches an error in a click.
        try
        {
            Clipboard.SetContent(text);
            return true;
        }
        catch (COMException error)
        {
            Debug.WriteLine(error);
            return false;
        }
    }
}
