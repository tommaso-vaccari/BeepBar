using System.Text.Json.Nodes;
using BeepBar.App;
using BeepBar.Core.Interop;

namespace BeepBar.Tests;

/// <summary>The settings this computer keeps by itself: what the page shows and what a change does.</summary>
public sealed class SettingsSessionTests : IDisposable
{
    private readonly Dictionary<(int Model, long Argument), string> _documents = FixtureDocuments();
    private readonly List<SettingsPage> _drawn = [];
    private readonly Engine _engine;
    private SettingsOptions _options = new(LoginItemStatus.NotRegistered, true, new(), ShellTheme.System, Palette.Politecnico);
    private LoginItemChange _change = LoginItemChange.Done;

    public SettingsSessionTests() => _engine = Engine.Create(new FixtureNative(_documents), new FakeDispatcher(), new ParityClock(), "{}", out _)!;
    public void Dispose() => _engine.Dispose();

    private static Dictionary<(int, long), string> FixtureDocuments()
    {
        using var json = typeof(SettingsSessionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json).Documents("WinHome");
    }

    private SettingsSession Session(bool open = true)
    {
        var session = new SettingsSession(() => _engine, key => key, new SettingsHost
        {
            Read = () => _options,
            SetLogin = on =>
            {
                if (_change == LoginItemChange.Done) _options = _options with { Login = on ? LoginItemStatus.Enabled : LoginItemStatus.NotRegistered };
                return _change;
            },
            SetPanel = panel => _options = _options with { Panel = panel },
            SetTheme = theme => _options = _options with { Theme = theme },
            SetPalette = palette => _options = _options with { Palette = palette },
            ShowFolder = () => { },
            OpenWindowsStartup = () => { },
        }, @"C:\Users\studente");
        if (open) session.Open(_drawn.Add);
        return session;
    }

    private SettingsPage Shown => _drawn[^1];

    [Fact]
    public void The_folder_is_short_and_follows_the_engine()
    {
        var session = Session();
        Assert.Equal((@"Documenti\Polimi", @"C:\Users\studente\Documenti\Polimi"), (Shown.Folder, Shown.FolderPath));
        var settings = JsonNode.Parse(_documents[(Model.Settings, 0)])!;
        settings["rootPath"] = null;
        _documents[(Model.Settings, 0)] = settings.ToJsonString();
        session.Published(EngineEventKind.Settings);
        Assert.Null(Shown.Folder);
    }

    [Fact]
    public void Each_choice_is_kept_and_drawn_once()
    {
        var session = Session();
        session.SetPalette(Palette.Carta);
        session.SetTheme(ShellTheme.Dark);
        session.SetPanel(new(Grid: true, PanelProgress.Pie));
        Assert.Equal((Palette.Carta, ShellTheme.Dark, new PanelPreferences(true, PanelProgress.Pie)), (Shown.Options.Palette, Shown.Options.Theme, Shown.Options.Panel));
        Assert.Equal(4, _drawn.Count);
        session.SetPalette(Palette.Carta);
        Assert.Equal(4, _drawn.Count);
    }

    [Fact]
    public void Opening_at_login_says_why_it_cannot()
    {
        var session = Session();
        Assert.Equal("SettingsLoginDetail", Shown.LoginDetail);
        session.SetLogin(true);
        Assert.Equal(LoginItemStatus.Enabled, Shown.Options.Login);

        _change = LoginItemChange.Failed;
        session.SetLogin(false);
        Assert.Equal((LoginItemStatus.Enabled, "SettingsLoginFailed"), (Shown.Options.Login, Shown.LoginDetail));

        // The user went to see why, and came back.
        session.Activated(true);
        Assert.Equal("SettingsLoginDetail", Shown.LoginDetail);

        // Turned off in Windows while the page was open.
        _change = LoginItemChange.Done;
        session.SetLogin(true);
        _options = _options with { Login = LoginItemStatus.DisabledInWindows };
        session.Activated(true);
        Assert.Equal((true, "SettingsLoginOffInWindows"), (Shown.LoginNeedsWindows, Shown.LoginDetail));

        _options = _options with { Login = LoginItemStatus.NotRegistered, CanChangeLogin = false };
        session.Activated(true);
        Assert.Equal("SettingsLoginNotInstalled", Shown.LoginDetail);
    }

    [Fact]
    public void A_theme_chosen_in_the_menu_shows_here()
    {
        var session = Session();
        _options = _options with { Theme = ShellTheme.Dark };
        session.Refresh();
        Assert.Equal(ShellTheme.Dark, Shown.Options.Theme);
    }

    [Fact]
    public void The_tab_stays_for_the_next_time_and_a_closed_page_is_not_drawn()
    {
        var session = Session();
        session.Show(SettingsTab.Look);
        session.Close();
        int drawn = _drawn.Count;
        session.Published(EngineEventKind.Settings);
        session.Activated(true);
        Assert.Equal(drawn, _drawn.Count);
        session.Open(_drawn.Add);
        Assert.Equal(SettingsTab.Look, Shown.Tab);
    }
}
