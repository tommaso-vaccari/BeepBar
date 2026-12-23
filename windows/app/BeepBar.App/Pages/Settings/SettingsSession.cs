using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

internal enum SettingsTab { General, Look, Account }

/// <summary>What this computer keeps by itself, without the engine.</summary>
internal sealed record SettingsOptions(LoginItemStatus Login, bool CanChangeLogin, PanelPreferences Panel, ShellTheme Theme, Palette Palette);

/// <summary>What the page asks the app for.</summary>
internal sealed class SettingsHost
{
    public required Func<SettingsOptions> Read { get; init; }
    public required Func<bool, LoginItemChange> SetLogin { get; init; }
    public required Action<PanelPreferences> SetPanel { get; init; }
    public required Action<ShellTheme> SetTheme { get; init; }
    public required Action<Palette> SetPalette { get; init; }
    public required Action ShowFolder { get; init; }
    /// <summary>Null when the user cancels.</summary>
    public required Func<Task<string?>> PickFolder { get; init; }
    public required Action OpenWindowsStartup { get; init; }
    public required Action<MoodleSite> SignIn { get; init; }
}

/// <param name="SignIn">What the button to sign in says, null when there is nothing to sign in to.</param>
internal sealed record SettingsAccount(string Platform, string Name, string Detail, AccountState State, bool IsBusy, string? SignIn, bool CanSignOut);

/// <param name="Folder">The courses folder without the user's own one, null when none is chosen.</param>
/// <param name="FolderDetail">Why the last folder was refused, or what the folder is for.</param>
/// <param name="LoginNeedsWindows">Only Windows can turn it back on: the page leads there.</param>
internal sealed record SettingsPage(SettingsTab Tab, SettingsOptions Options, string? Folder, string? FolderPath, string FolderDetail, string LoginDetail, bool LoginNeedsWindows, SettingsAccount? Account);

/// <summary>The settings without their controls. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="home">The user's own folder, which says nothing in a path.</param>
internal sealed class SettingsSession(Func<Engine?> engine, Func<string, string> text, SettingsHost host, string home)
{
    private Action<SettingsPage>? _draw;
    private SettingsPage? _shown;
    public SettingsTab Tab { get; private set; }
    private string? _root, _rootError;
    private MoodleSite _site = MoodleSite.With(null);
    private bool _loginFailed, _signOutHeld, _signInFailed, _folderHeld, _picking;

    /// <summary>This window has the keyboard.</summary>
    public bool IsActive { get; private set; } = true;

    public void Open(Action<SettingsPage> draw)
    {
        (_draw, _shown, _loginFailed, _signOutHeld, _folderHeld) = (draw, null, false, false, false); // a sign-in may have failed before the page was there
        ReadRoot();
        Refresh();
    }

    /// <summary>The page is gone. The open tab stays for the next time.</summary>
    public void Close() => (_draw, _shown) = (null, null);

    public void EngineStarted() => Published(EngineEventKind.Settings);

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (_draw is null || kind is not (EngineEventKind.Settings or EngineEventKind.Courses or EngineEventKind.Account or EngineEventKind.RunEnded)) return;
        if (kind == EngineEventKind.RunEnded) _signOutHeld = _folderHeld = false;
        if (kind == EngineEventKind.Account) _signInFailed = false;
        ReadRoot();
        Refresh();
    }

    /// <summary>The window came to the front: the login item may have changed in Windows meanwhile.</summary>
    public void Activated(bool active)
    {
        IsActive = active;
        if (!active) return;
        _loginFailed = false;
        Refresh();
    }

    public void Show(SettingsTab tab)
    {
        (Tab, _loginFailed, _signOutHeld, _signInFailed, _folderHeld) = (tab, false, false, false, false);
        Refresh();
    }

    public void SetLogin(bool enabled)
    {
        _loginFailed = host.SetLogin(enabled) == LoginItemChange.Failed;
        Refresh();
    }

    public void SetPanel(PanelPreferences panel) => Do(() => host.SetPanel(panel));
    public void SetTheme(ShellTheme theme) => Do(() => host.SetTheme(theme));
    public void SetPalette(Palette palette) => Do(() => host.SetPalette(palette));
    public void ShowFolder() => host.ShowFolder();

    /// <summary>From the panel too. The engine publishes the folder, or why it cannot be used.</summary>
    public async void ChooseFolder()
    {
        if (_picking) return;
        _picking = true;
        try
        {
            if (await host.PickFolder() is { } folder) _folderHeld = engine()?.SetRoot(folder) == Status.Busy;
        }
        finally { _picking = false; }
        Refresh();
    }

    /// <summary>From the panel too, before the page has read anything.</summary>
    public void SignIn()
    {
        _signInFailed = false;
        ReadRoot();
        Refresh();
        host.SignIn(_site);
    }

    /// <summary>The browser did not start, or the engine refused what it brought.</summary>
    public void SignInFailed()
    {
        _signInFailed = true;
        Refresh();
    }

    /// <summary>The user said yes. The engine publishes the account when it is done.</summary>
    public void SignOut()
    {
        _signOutHeld = engine()?.SignOut() == Status.Busy;
        Refresh();
    }

    public void OpenWindowsStartup() => host.OpenWindowsStartup();

    private void Do(Action change)
    {
        change();
        Refresh();
    }

    /// <summary>One of the options changed, here or in a menu.</summary>
    public void Refresh()
    {
        if (_draw is null) return;
        var options = host.Read();
        bool needsWindows = options.Login == LoginItemStatus.DisabledInWindows;
        string detail = _loginFailed ? "SettingsLoginFailed" : needsWindows ? "SettingsLoginOffInWindows" : options.CanChangeLogin ? "SettingsLoginDetail" : "SettingsLoginNotInstalled";
        var page = new SettingsPage(Tab, options, _root is { Length: > 0 } root ? Short(root) : null, _root, FolderDetail(), text(detail), needsWindows, Tab == SettingsTab.Account ? ReadAccount() : null);
        if (page == _shown) return;
        _draw(_shown = page);
    }

    private string FolderDetail() =>
        _folderHeld ? text("stop_syncing_before_changing_folders_45263a")
        : _rootError is { Length: > 0 } reason ? reason
        : text(_root is { Length: > 0 } ? "SettingsFolderDetail" : "beepbar_will_create_a_subfolder_for_each_enabled_09ef28");

    private SettingsAccount ReadAccount()
    {
        AccountModel? account = null;
        try { engine()?.Read(0, out account); }
        catch (JsonException error) { Debug.WriteLine(error); }
        var state = account?.State ?? AccountState.NotConnected;
        bool busy = account?.IsAuthenticating == true;
        string detail = busy ? text("signing_in_d218b2")
            : _signOutHeld ? text("wait_for_sync_to_finish_before_signing_out_b8e75b")
            : _signInFailed ? text("SettingsSignInFailed")
            : account?.Feedback is { Length: > 0 } feedback ? feedback // always something that went wrong, a sign-out included
            : text(state switch { AccountState.Connected => "connected_726f71", AccountState.Expired => "sign_in_expired_dd5e20", _ => "no_account_connected_2b935b" });
        string name = state == AccountState.NotConnected ? _site.Name : account?.DisplayName is { Length: > 0 } user ? user : _site.Platform;
        string? signIn = state switch { AccountState.Connected => null, AccountState.Expired => text("sign_in_again_3f7896"), _ => text("sign_in_30c4f4") };
        return new(_site.Platform, name, detail, state, busy, signIn, state != AccountState.NotConnected);
    }

    private string Short(string path) => path.StartsWith(home + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ? path[(home.Length + 1)..] : path;

    private void ReadRoot()
    {
        SettingsModel? model = null;
        CoursesModel? courses = null;
        try { engine()?.Read(0, out model); engine()?.Read(0, out courses); }
        catch (JsonException error) { Debug.WriteLine(error); }
        (_root, _rootError, _site) = (model?.RootPath, courses?.RootError, MoodleSite.With(model?.MoodleSite));
    }
}
