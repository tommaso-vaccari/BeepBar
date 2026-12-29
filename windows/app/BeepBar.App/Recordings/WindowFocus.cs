using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

namespace BeepBar.App;

/// <summary>A plain window with nothing of its own to type in: the keyboard goes on to what is inside, also when the user comes back to it.</summary>
internal static unsafe partial class WindowFocus
{
    private const uint SetFocus = 0x0007, NonClientDestroy = 0x0082;

    public static void Attach(nint window, Action focus)
    {
        var handle = GCHandle.Alloc(focus);
        if (SetWindowSubclass(window, &OnMessage, 1, (nuint)(nint)GCHandle.ToIntPtr(handle)) == 0) handle.Free();
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static nint OnMessage(nint window, uint message, nuint wParam, nint lParam, nuint id, nuint reference)
    {
        try
        {
            var handle = GCHandle.FromIntPtr((nint)reference);
            if (message == SetFocus) ((Action)handle.Target!)();
            else if (message == NonClientDestroy)
            {
                RemoveWindowSubclass(window, &OnMessage, id);
                handle.Free();
            }
        }
        catch (Exception error) { Debug.WriteLine(error); } // an exception must not cross into Windows
        return DefSubclassProc(window, message, wParam, lParam);
    }

    [LibraryImport("comctl32.dll")]
    private static partial int SetWindowSubclass(nint window, delegate* unmanaged[Stdcall]<nint, uint, nuint, nint, nuint, nuint, nint> callback, nuint id, nuint reference);
    [LibraryImport("comctl32.dll")]
    private static partial int RemoveWindowSubclass(nint window, delegate* unmanaged[Stdcall]<nint, uint, nuint, nint, nuint, nuint, nint> callback, nuint id);
    [LibraryImport("comctl32.dll")]
    private static partial nint DefSubclassProc(nint window, uint message, nuint wParam, nint lParam);
}
