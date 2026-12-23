using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

internal enum SettingsTab { General, Look }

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
    public required Action OpenWindowsStartup { get; init; }
}

/// <param name="Folder">The courses folder without the user's own one, null when none is chosen.</param>
/// <param name="LoginNeedsWindows">Only Windows can turn it back on: the page leads there.</param>
internal sealed record SettingsPage(SettingsTab Tab, SettingsOptions Options, string? Folder, string? FolderPath, string LoginDetail, bool LoginNeedsWindows);

/// <summary>The settings without their controls. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="home">The user's own folder, which says nothing in a path.</param>
internal sealed class SettingsSession(Func<Engine?> engine, Func<string, string> text, SettingsHost host, string home)
{
    private Action<SettingsPage>? _draw;
    private SettingsPage? _shown;
    public SettingsTab Tab { get; private set; }
    private string? _root;
    private bool _loginFailed;

    /// <summary>This window has the keyboard.</summary>
    public bool IsActive { get; private set; } = true;

    public void Open(Action<SettingsPage> draw)
    {
        (_draw, _shown, _loginFailed) = (draw, null, false);
        ReadRoot();
        Refresh();
    }

    /// <summary>The page is gone. The open tab stays for the next time.</summary>
    public void Close() => (_draw, _shown) = (null, null);

    public void EngineStarted() => Published(EngineEventKind.Settings);

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (_draw is null || kind is not (EngineEventKind.Settings or EngineEventKind.Account)) return;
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
        (Tab, _loginFailed) = (tab, false);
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
        var page = new SettingsPage(Tab, options, _root is { Length: > 0 } root ? Short(root) : null, _root, text(detail), needsWindows);
        if (page == _shown) return;
        _draw(_shown = page);
    }

    private string Short(string path) => path.StartsWith(home + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ? path[(home.Length + 1)..] : path;

    private void ReadRoot()
    {
        try { _root = engine()?.Read<SettingsModel>(0, out var model) == Status.Ok ? model?.RootPath : null; }
        catch (JsonException error) { Debug.WriteLine(error); _root = null; }
    }
}
