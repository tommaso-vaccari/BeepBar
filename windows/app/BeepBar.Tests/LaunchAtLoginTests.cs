using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Principal;
using BeepBar.App;
using Microsoft.Win32;

namespace BeepBar.Tests;

/// <summary>The Mac's LaunchAtLoginPolicyTests over the Windows registry, in a scratch key: the real Run key is never touched.</summary>
[SupportedOSPlatform("windows")]
public sealed class LaunchAtLoginTests : IDisposable
{
    private const string LocalAppData = @"C:\Users\someone\AppData\Local";
    private const string Installed = LocalAppData + @"\Programs\BeepBar\BeepBar.exe";
    private const string Elsewhere = @"C:\src\BeepBar\bin\BeepBar.exe";
    private const string Run = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string Approved = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";
    private readonly string _name = $@"Software\BeepBar.Tests\{Guid.NewGuid():N}";
    private readonly RegistryKey _user;

    public LaunchAtLoginTests() => _user = Registry.CurrentUser.CreateSubKey(_name);
    public void Dispose() { _user.Dispose(); Registry.CurrentUser.DeleteSubKeyTree(_name); }

    private LaunchAtLogin At(string path) => new(_user, path, LocalAppData);
    private string? Command { get { using var key = _user.OpenSubKey(Run); return key?.GetValue("BeepBar") as string; } }
    /// <summary>What Task Manager and Settings, Apps, Startup write: an odd first byte is off.</summary>
    private void SetInWindows(bool on) { using var key = _user.CreateSubKey(Approved); key.SetValue("BeepBar", new byte[] { (byte)(on ? 2 : 3), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }); }
    /// <summary>Makes Windows refuse writes to the Run key, as a policy does.</summary>
    private void Lock(bool locked, RegistryRights rights = RegistryRights.SetValue)
    {
        if (locked) _user.CreateSubKey(Run).Dispose();
        var rule = new RegistryAccessRule(WindowsIdentity.GetCurrent().User!, rights, AccessControlType.Deny);
        using var acl = _user.OpenSubKey(Run, RegistryKeyPermissionCheck.ReadWriteSubTree, RegistryRights.ReadPermissions | RegistryRights.ChangePermissions)!;
        var security = acl.GetAccessControl();
        if (locked) security.AddAccessRule(rule); else security.RemoveAccessRule(rule);
        acl.SetAccessControl(security);
    }

    [Fact]
    public void A_registry_that_cannot_be_read_is_not_an_error()
    {
        Lock(true, RegistryRights.QueryValues);
        try { Assert.Equal(LoginItemStatus.NotRegistered, At(Installed).Status); }
        finally { Lock(false, RegistryRights.QueryValues); }
    }

    [Theory]
    [InlineData(Installed, true)]
    [InlineData(@"c:\users\someone\appdata\local\programs\beepbar\beepbar.exe", true)]
    [InlineData(LocalAppData + @"\Programs\BeepBarOld\BeepBar.exe", false)]
    [InlineData(LocalAppData + @"\Programs\BeepBar\old\BeepBar.exe", false)]
    [InlineData(Elsewhere, false)]
    public void Only_the_installed_copy_may_turn_it_on(string path, bool allowed)
    {
        var login = At(path);
        Assert.Equal(allowed, login.CanChange);
        login.ApplyDefault();
        Assert.Equal(allowed, login.IsOn);
    }

    [Fact]
    public void First_launch_registers_the_quoted_path_in_the_background()
    {
        At(Installed).ApplyDefault();
        Assert.Equal($"\"{Installed}\" --background", Command);
    }

    [Fact]
    public void Turned_off_in_BeepBar_stays_off_at_the_next_launch()
    {
        At(Installed).ApplyDefault();
        Assert.Equal(LoginItemChange.Done, At(Installed).SetEnabled(false));
        At(Installed).ApplyDefault();
        Assert.Null(Command);
    }

    [Fact]
    public void Turned_off_before_the_first_launch_stays_off()
    {
        Assert.Equal(LoginItemChange.Done, At(Installed).SetEnabled(false));
        At(Installed).ApplyDefault();
        Assert.Null(Command);
    }

    [Fact]
    public void Removed_outside_BeepBar_is_not_added_back()
    {
        At(Installed).ApplyDefault();
        using (var key = _user.OpenSubKey(Run, writable: true)) key!.DeleteValue("BeepBar");
        At(Installed).ApplyDefault();
        Assert.Null(Command);
    }

    [Fact]
    public void Another_copy_neither_uses_up_the_default_nor_shows_the_installed_item_as_its_own()
    {
        At(Elsewhere).ApplyDefault();
        At(Installed).ApplyDefault();
        Assert.True(At(Installed).IsOn);
        Assert.False(At(Elsewhere).IsOn);
        Assert.False(At(Elsewhere).CanChange);
        Assert.Equal(LoginItemChange.Failed, At(Elsewhere).SetEnabled(false));
        Assert.True(At(Installed).IsOn);
    }

    [Fact]
    public void Turned_off_in_Windows_reads_as_off_and_needs_Windows_to_turn_it_on()
    {
        At(Installed).ApplyDefault();
        SetInWindows(on: false);
        Assert.Equal(LoginItemStatus.DisabledInWindows, At(Installed).Status);
        Assert.False(At(Installed).IsOn);
        Assert.Equal(LoginItemChange.NeedsWindowsSettings, At(Installed).SetEnabled(true));
        using var key = _user.OpenSubKey(Approved);
        Assert.Equal(3, ((byte[])key!.GetValue("BeepBar")!)[0]); // the user's choice is not overwritten
        SetInWindows(on: true);
        Assert.True(At(Installed).IsOn);
    }

    [Fact]
    public void Turning_on_again_after_Windows_turned_it_off_still_needs_Windows()
    {
        At(Installed).ApplyDefault();
        SetInWindows(on: false);
        At(Installed).SetEnabled(false);
        Assert.Equal(LoginItemChange.NeedsWindowsSettings, At(Installed).SetEnabled(true));
    }

    [Fact]
    public void A_failed_default_is_retried_at_the_next_launch()
    {
        Lock(true);
        At(Installed).ApplyDefault();
        Assert.Null(Command);
        Lock(false);
        At(Installed).ApplyDefault();
        Assert.True(At(Installed).IsOn);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void A_failed_change_is_reported(bool enable)
    {
        if (!enable) At(Installed).ApplyDefault();
        Lock(true);
        Assert.Equal(LoginItemChange.Failed, At(Installed).SetEnabled(enable));
        Assert.Equal(!enable, At(Installed).IsOn);
    }

    [Fact]
    public void A_value_of_another_type_is_not_a_login_item()
    {
        using (var key = _user.CreateSubKey(Run)) key.SetValue("BeepBar", 1);
        using (var key = _user.CreateSubKey(Approved)) key.SetValue("BeepBar", Array.Empty<byte>());
        Assert.Equal(LoginItemStatus.NotRegistered, At(Installed).Status);
    }
}
