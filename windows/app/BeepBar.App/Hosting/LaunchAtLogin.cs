using System.Diagnostics;
using System.Runtime.Versioning;
using System.Security;
using Microsoft.Win32;

namespace BeepBar.App;

internal enum LoginItemStatus
{
    /// <summary>Not a login item, or the item opens another copy of BeepBar.</summary>
    NotRegistered,
    Enabled,
    /// <summary>Registered, but turned off in Task Manager or Settings, Apps, Startup. Only the user can turn it back on, there.</summary>
    DisabledInWindows,
}

internal enum LoginItemChange { Done, NeedsWindowsSettings, Failed }

/// <summary>
/// "Open BeepBar at login" with the Mac's rules (LaunchAtLoginPolicy.swift): on by default for the installed copy,
/// applied once, never forced back on after the user turned it off here or in Windows. The registry is the source of
/// truth and is read each time, because the user can change it in Windows while BeepBar runs.
/// </summary>
[SupportedOSPlatform("windows")]
internal sealed class LaunchAtLogin(RegistryKey user, string executable, string localAppData)
{
    /// <summary>Opens BeepBar in the notification area only.</summary>
    public const string BackgroundArgument = "--background";
    /// <summary>Where the user turns a disabled item back on.</summary>
    public const string WindowsSettingsUri = "ms-settings:startupapps";

    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string ApprovedKey = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";
    private const string OwnKey = @"Software\BeepBar";
    private const string ItemName = "BeepBar";
    /// <summary>Set once the default was applied or the user chose. Its absence makes the default apply: never reset it.</summary>
    private const string DefaultAppliedName = "LaunchAtLoginDefaultApplied";

    private readonly string _command = $"\"{executable}\" {BackgroundArgument}";
    /// <summary>The MSI's folder (#474). Any other copy, such as a build folder, may be moved or deleted.</summary>
    private readonly bool _installed = string.Equals(Path.GetDirectoryName(executable),
        Path.Combine(localAppData, "Programs", "BeepBar"), StringComparison.OrdinalIgnoreCase);

    public LoginItemStatus Status
    {
        get
        {
            try
            {
                using var run = user.OpenSubKey(RunKey);
                if (!string.Equals(run?.GetValue(ItemName) as string, _command, StringComparison.OrdinalIgnoreCase)) return LoginItemStatus.NotRegistered;
                using var approved = user.OpenSubKey(ApprovedKey);
                return approved?.GetValue(ItemName) is byte[] { Length: > 0 } state && (state[0] & 1) == 1
                    ? LoginItemStatus.DisabledInWindows : LoginItemStatus.Enabled;
            }
            // A policy can deny it, and the settings read this each time their window comes to the front.
            catch (Exception error) when (IsRegistryFailure(error))
            {
                Debug.WriteLine(error);
                return LoginItemStatus.NotRegistered;
            }
        }
    }

    public bool IsOn => Status == LoginItemStatus.Enabled;
    /// <summary>An enabled item can always be turned off; turning it on needs the installed copy.</summary>
    public bool CanChange => _installed || IsOn;

    /// <summary>Called at every launch. A failure is silent and leaves the default pending for the next launch.</summary>
    public void ApplyDefault()
    {
        if (!_installed) return;
        try
        {
            using (var own = user.OpenSubKey(OwnKey))
                if (own?.GetValue(DefaultAppliedName) is 1) return;
            if (Status == LoginItemStatus.NotRegistered) Register();
            MarkDefaultApplied();
        }
        catch (Exception error) when (IsRegistryFailure(error)) { Debug.WriteLine(error); }
    }

    /// <summary>The user flipped the switch.</summary>
    public LoginItemChange SetEnabled(bool enabled)
    {
        try
        {
            if (!CanChange) return LoginItemChange.Failed;
            if (enabled)
            {
                if (Status == LoginItemStatus.NotRegistered) Register();
            }
            else
            {
                using var run = user.OpenSubKey(RunKey, writable: true);
                run?.DeleteValue(ItemName, throwOnMissingValue: false);
            }
            MarkDefaultApplied();
            // Also after registering: Windows remembers an item the user turned off there.
            return enabled && Status == LoginItemStatus.DisabledInWindows ? LoginItemChange.NeedsWindowsSettings : LoginItemChange.Done;
        }
        catch (Exception error) when (IsRegistryFailure(error))
        {
            Debug.WriteLine(error);
            return LoginItemChange.Failed;
        }
    }

    private void Register()
    {
        using var run = user.CreateSubKey(RunKey);
        run.SetValue(ItemName, _command);
    }

    private void MarkDefaultApplied()
    {
        using var own = user.CreateSubKey(OwnKey);
        own.SetValue(DefaultAppliedName, 1, RegistryValueKind.DWord);
    }

    private static bool IsRegistryFailure(Exception error) => error is UnauthorizedAccessException or SecurityException or IOException;
}
