using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;

namespace BeepBar.App;

/// <summary>Replaces the entry point XAML generates: a second launch must hand over before it loads WinUI or the Core.</summary>
internal static partial class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        WinRT.ComWrappersSupport.InitializeComWrappers();
        if (!IsPreview(args) && !IsFirstInstance()) return;
        Application.Start(parameters =>
        {
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            _ = new App();
        });
    }

    private static bool IsFirstInstance()
    {
        var activation = AppInstance.GetCurrent().GetActivatedEventArgs();
        // More than one attempt only when the first instance ends while this one hands over: the launch must not be lost.
        for (int attempt = 0; attempt < 3; attempt++)
        {
            var first = AppInstance.FindOrRegisterForKey("BeepBar");
            if (first.IsCurrent) return true;
            Process owner;
            try { owner = Process.GetProcessById((int)first.ProcessId); }
            catch (ArgumentException) { continue; } // already gone
            using (owner)
            {
                // Windows lets only the process the user just started bring a window to the front.
                AllowSetForegroundWindow(first.ProcessId);
                // Not awaited on this STA thread, which has no message loop yet.
                Task redirect = Task.Run(() => first.RedirectActivationToAsync(activation).AsTask());
                int ended = Task.WaitAny([redirect, owner.WaitForExitAsync()], TimeSpan.FromSeconds(10));
                // Handed over, or the first instance hangs: a second engine on the same data is never the answer.
                if (redirect.IsCompletedSuccessfully || ended < 0) return false;
                if (!owner.WaitForExit(TimeSpan.FromSeconds(10))) return false; // refused by an instance that is ending
            }
        }
        return true; // each owner was gone: nobody else runs
    }

    /// <summary>The design previews show fixture data, run next to the app and never count as an instance of it.</summary>
    private static bool IsPreview(string[] args)
    {
#if BEEPBAR_STANDALONE_PREVIEW
        return true;
#elif DEBUG
        return args.Any(a => a.StartsWith("--preview-", StringComparison.Ordinal) || a is "--parity" or "--check-tray-controls");
#else
        return false;
#endif
    }

    [LibraryImport("user32.dll")]
    private static partial int AllowSetForegroundWindow(uint processId);
}
