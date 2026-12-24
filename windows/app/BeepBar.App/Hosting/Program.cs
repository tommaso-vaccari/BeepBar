using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.Windows.ApplicationModel.Resources;
using Microsoft.Windows.AppLifecycle;
using Windows.ApplicationModel.Activation;

namespace BeepBar.App;

/// <summary>Replaces the entry point XAML generates: a second launch must hand over before it loads WinUI or the Core.</summary>
internal static partial class Program
{
    /// <summary>Listening starts with the key: Windows counts a launch as handed over from that moment on.</summary>
    public static LaunchRequests Launches { get; } = new();

    /// <summary>Held until the process ends. A field, or the garbage collector would give the folder away.</summary>
    private static DataFolderLock? s_folder;

    [STAThread]
    private static void Main(string[] args)
    {
        WinRT.ComWrappersSupport.InitializeComWrappers();
        if (!IsPreview(args))
        {
            WindowsNotifications.Identify();
            if (!IsFirstInstance(WindowsNotifications.StartedByClick())) return;
            // The wait is for an instance that is ending and has already given up its key.
            s_folder = DataFolderLock.Take(AppHost.DataDirectory, TimeSpan.FromSeconds(5));
            if (s_folder is null)
            {
                if (!AppHost.IsBackground(Environment.CommandLine)) NativeDialog.Error(new ResourceLoader().GetString("AlreadyRunningElsewhere"));
                return;
            }
        }
        Application.Start(parameters =>
        {
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            _ = new App();
        });
        // Windows.Data.Pdf lets go of its graphics device while the process ends. Without a graphics card (a virtual machine, a
        // server) that device needs threads which Windows has stopped by then, and the process ends with 0xC000000D. By now the
        // engine is down and everything is saved, so the libraries need no goodbye.
        if (GetModuleHandle("Windows.Data.Pdf.dll") != 0) TerminateProcess(GetCurrentProcess(), Environment.ExitCode);
    }

    /// <param name="clicked">Windows started this process for a click on a notification.</param>
    private static bool IsFirstInstance(bool clicked)
    {
        // Windows has no arguments for a click until BeepBar registers for them, and waits for them here.
        var activation = clicked ? null : AppInstance.GetCurrent().GetActivatedEventArgs();
        // More than one attempt only when the first instance ends while this one hands over: the launch must not be lost.
        for (int attempt = 0; attempt < 3; attempt++)
        {
            AppInstance? first = AppInstance.FindOrRegisterForKey("BeepBar");
            if (first is null) continue; // its owner ended between the two halves of the call
            if (first.IsCurrent)
            {
                first.Activated += (_, e) =>
                {
                    if (!AppHost.IsBackground((e.Data as ILaunchActivatedEventArgs)?.Arguments)) Launches.Arrived();
                };
                return true;
            }
            if (activation is null)
            {
                // Clicked while the first instance starts or ends: a plain launch still brings its window.
                Process.Start(Environment.ProcessPath!)?.Dispose();
                return false;
            }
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
        return true; // each owner was gone; if one is not, the data folder is still taken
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

    [LibraryImport("kernel32.dll", EntryPoint = "GetModuleHandleW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial nint GetModuleHandle(string name);

    [LibraryImport("kernel32.dll")]
    private static partial nint GetCurrentProcess();

    [LibraryImport("kernel32.dll")]
    private static partial int TerminateProcess(nint process, int exitCode);

    [LibraryImport("user32.dll")]
    private static partial int AllowSetForegroundWindow(uint processId);
}
