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
    private readonly Action<NotificationTarget> _clicked;
    private Task<bool> _registered;
    private bool _listening;

    /// <param name="clicked">Called on a Windows thread.</param>
    public WindowsNotifications(Func<string, string> text, Action<NotificationTarget> clicked)
    {
        (_text, _clicked) = (text, clicked);
        _registered = Task.Run(Register);
    }

    /// <summary>Before the first window, or the taskbar shows it under another id.</summary>
    public static void Identify() => _ = SetCurrentProcessExplicitAppUserModelID(AppId);

    /// <summary>Windows started this process for a click on a notification.</summary>
    public static bool StartedByClick() => Environment.GetCommandLineArgs().Any(a => a.StartsWith("----AppNotificationActivated:", StringComparison.Ordinal));

    /// <summary>The user or an administrator turned them off in Windows. Unknown counts as shown.</summary>
    public async Task<bool> BlockedAsync() => await _registered && await Task.Run(() =>
    {
        try { return AppNotificationManager.Default.Setting is AppNotificationSetting.DisabledForApplication or AppNotificationSetting.DisabledForUser or AppNotificationSetting.DisabledByGroupPolicy; }
        catch (Exception error) { Debug.WriteLine(error); return false; }
    });

    /// <summary>One at a time, as <see cref="NotificationDelivery"/> does.</summary>
    public async Task<bool> ShowAsync(NotificationsItemsItem item)
    {
        if (!await _registered) await (_registered = Task.Run(Register)); // Windows may not have been ready at logon
        return await _registered && await Task.Run(() => Show(item));
    }

    /// <summary>
    /// The toast of a study timer alert (#951), with the sound of Windows. False when nothing was shown, and the caller then
    /// sounds by itself: each alert gets exactly one sound. Apart from <see cref="NotificationDelivery"/>: these belong to
    /// no account, are not switched off with the sync notifications and are not the engine's to acknowledge.
    /// </summary>
    public async Task<bool> ShowTimerAsync(string title, string body)
    {
        if (!await _registered) await (_registered = Task.Run(Register));
        return await _registered && await Task.Run(() =>
        {
            try
            {
                var manager = AppNotificationManager.Default;
                if (manager.Setting is not (AppNotificationSetting.Enabled or AppNotificationSetting.Unsupported)) return false;
                // The same tag each time: the next phase takes the place of the one before, and is shown and heard again.
                var notification = new AppNotification(NotificationPayload.Timer(title, body)) { Tag = "StudyTimer" };
                manager.Show(notification);
                return notification.Id != 0;
            }
            catch (Exception error) { Debug.WriteLine(error); return false; }
        });
    }

    /// <summary>Takes away every notification of BeepBar that Windows still shows.</summary>
    public async Task ClearAsync()
    {
        if (!await _registered && !await (_registered = Task.Run(Register))) return;
        try { await Task.Run(async () => await AppNotificationManager.Default.RemoveAllAsync()); }
        catch (Exception error) { Debug.WriteLine(error); }
    }

    /// <summary>From here on a click starts BeepBar again.</summary>
    public void Close()
    {
        if (_registered is not { IsCompletedSuccessfully: true, Result: true }) return;
        // On a pool thread, like Register: COM takes the registration back from the apartment that made it.
        Task.Run(() =>
        {
            try { AppNotificationManager.Default.Unregister(); }
            catch (Exception error) { Debug.WriteLine(error); }
        }).Wait(TimeSpan.FromSeconds(1));
    }

    private bool Register()
    {
        try
        {
            if (!AppNotificationManager.IsSupported()) return false; // run as administrator, for one
            var manager = AppNotificationManager.Default;
            // Before Register, or Windows starts a second process for a click.
            if (!_listening) manager.NotificationInvoked += (_, e) => _clicked(NotificationPayload.Target(e.Argument));
            _listening = true;
            manager.Register();
        }
        catch (Exception error) { Debug.WriteLine(error); return false; } // BeepBar works without
        try
        {
            // The click that started the process raises no event: it waits here, and only after Register.
            if (StartedByClick() && AppInstance.GetCurrent().GetActivatedEventArgs().Data is AppNotificationActivatedEventArgs click)
                _clicked(NotificationPayload.Target(click.Argument));
        }
        catch (Exception error) { Debug.WriteLine(error); } // the window is open, on Home
        return true;
    }

    private bool Show(NotificationsItemsItem item)
    {
        try
        {
            var manager = AppNotificationManager.Default;
            // Turned off in Windows: taken and not shown. Kept, they would all come at once the day they are turned on.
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
