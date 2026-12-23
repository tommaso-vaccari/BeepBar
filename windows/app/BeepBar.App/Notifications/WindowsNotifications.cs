using System.Diagnostics;
using System.Runtime.InteropServices;
using BeepBar.Core.Interop.Contract;
using Microsoft.Windows.AppLifecycle;
using Microsoft.Windows.AppNotifications;

namespace BeepBar.App;

/// <summary>BeepBar in the Windows notification centre. Everything runs off the UI thread: registering takes about 110 ms.</summary>
internal sealed partial class WindowsNotifications
{
    /// <summary>The installer's Start menu shortcut carries the same id (#474).</summary>
    private const string AppId =
#if DEBUG
        "BeepBar.App.Debug"; // a build under test must not take the clicks of the installed app
#else
        "BeepBar.App";
#endif

    private readonly Func<string, string> _text;
    private readonly Task<bool> _registered;

    /// <param name="clicked">Called on a Windows thread.</param>
    public WindowsNotifications(Func<string, string> text, Action<NotificationTarget> clicked)
    {
        _text = text;
        _registered = Task.Run(() => Register(clicked));
    }

    /// <summary>Before the first window, or the taskbar shows it under another id.</summary>
    public static void Identify() => _ = SetCurrentProcessExplicitAppUserModelID(AppId);

    /// <summary>Windows started this process for a click on a notification.</summary>
    public static bool StartedByClick() => Environment.GetCommandLineArgs().Any(a => a.StartsWith("----AppNotificationActivated:", StringComparison.Ordinal));

    public async Task<bool> ShowAsync(NotificationsItemsItem item) => await _registered && await Task.Run(() => Show(item));

    /// <summary>From here on a click starts BeepBar again.</summary>
    public void Close()
    {
        if (_registered is not { IsCompletedSuccessfully: true, Result: true }) return;
        try { AppNotificationManager.Default.Unregister(); }
        catch (COMException error) { Debug.WriteLine(error); }
    }

    private static bool Register(Action<NotificationTarget> clicked)
    {
        try
        {
            if (!AppNotificationManager.IsSupported()) return false; // run as administrator, for one
            var manager = AppNotificationManager.Default;
            manager.NotificationInvoked += (_, e) => clicked(NotificationPayload.Target(e.Argument)); // before Register, or Windows starts a second process
            manager.Register();
            // The click that started the process raises no event: it waits here, and only after Register.
            if (StartedByClick() && AppInstance.GetCurrent().GetActivatedEventArgs().Data is AppNotificationActivatedEventArgs click)
                clicked(NotificationPayload.Target(click.Argument));
            return true;
        }
        catch (Exception error) { Debug.WriteLine(error); return false; } // BeepBar works without
    }

    private bool Show(NotificationsItemsItem item)
    {
        try
        {
            var manager = AppNotificationManager.Default;
            // Turned off in Windows: gone, as on the Mac. Kept, they would all come at once the day they are turned on.
            if (manager.Setting is not (AppNotificationSetting.Enabled or AppNotificationSetting.Unsupported)) return true;
            var notification = new AppNotification(NotificationPayload.Xml(item, _text)) { Tag = NotificationPayload.Tag(item) };
            manager.Show(notification);
            return notification.Id != 0;
        }
        catch (Exception error) { Debug.WriteLine(error); return false; }
    }

    [LibraryImport("shell32.dll", StringMarshalling = StringMarshalling.Utf16)]
    private static partial int SetCurrentProcessExplicitAppUserModelID(string id);
}
