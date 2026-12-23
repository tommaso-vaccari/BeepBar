using System.Text.Json.Nodes;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>The settings this computer keeps by itself: what the page shows and what a change does.</summary>
public sealed class SettingsSessionTests : IDisposable
{
    private readonly Dictionary<(int Model, long Argument), string> _documents = FixtureDocuments();
    private readonly List<SettingsPage> _drawn = [];
    private readonly Engine _engine;
    private readonly FixtureNative _native;
    private readonly List<MoodleSite> _signIns = [];
    private SettingsOptions _options = new(LoginItemStatus.NotRegistered, true, new(), ShellTheme.System, Palette.Politecnico);
    private LoginItemChange _change = LoginItemChange.Done;

    public SettingsSessionTests() => _engine = Engine.Create(_native = new FixtureNative(_documents), new FakeDispatcher(), new ParityClock(), "{}", out _)!;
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
            SignIn = _signIns.Add,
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

    private void Account(string state, string? name = null, bool authenticating = false, string? feedback = null)
    {
        var account = JsonNode.Parse(_documents[(Model.Account, 0)])!;
        (account["state"], account["displayName"], account["isAuthenticating"], account["feedback"]) = (state, name, authenticating, feedback);
        _documents[(Model.Account, 0)] = account.ToJsonString();
    }

    [Fact]
    public void The_account_offers_what_its_state_allows()
    {
        Account("notConnected");
        var session = Session();
        Assert.Null(Shown.Account); // not on this tab
        session.Show(SettingsTab.Account);
        Assert.Equal(new SettingsAccount("WeBeep", "Politecnico di Milano", "no_account_connected_2b935b", AccountState.NotConnected, false, "sign_in_30c4f4", false), Shown.Account);

        Account("notConnected", authenticating: true);
        session.Published(EngineEventKind.Account);
        Assert.Equal(("signing_in_d218b2", true), (Shown.Account!.Detail, Shown.Account.IsBusy));

        Account("connected", "Fabio Zorloni");
        session.Published(EngineEventKind.Account);
        Assert.Equal(new SettingsAccount("WeBeep", "Fabio Zorloni", "connected_726f71", AccountState.Connected, false, null, true), Shown.Account);

        // The engine keeps no name yet.
        Account("expired");
        session.Published(EngineEventKind.Account);
        Assert.Equal(new SettingsAccount("WeBeep", "WeBeep", "sign_in_expired_dd5e20", AccountState.Expired, false, "sign_in_again_3f7896", true), Shown.Account);
    }

    [Fact]
    public void A_sign_in_that_failed_says_why()
    {
        Account("notConnected", feedback: "Il server non risponde.");
        Session().Show(SettingsTab.Account);
        Assert.Equal("Il server non risponde.", Shown.Account!.Detail);
    }

    [Fact]
    public void A_sign_out_that_failed_does_not_look_connected()
    {
        Account("connected", feedback: "Impossibile eliminare il token.");
        Session().Show(SettingsTab.Account);
        Assert.Equal(("Impossibile eliminare il token.", true), (Shown.Account!.Detail, Shown.Account.CanSignOut));
    }

    [Fact]
    public void A_refused_sign_in_shows_until_the_next_one()
    {
        Account("notConnected");
        var session = Session();
        session.Show(SettingsTab.Account);
        session.SignInFailed();
        session.Activated(true); // its window just closed
        Assert.Equal("SettingsSignInFailed", Shown.Account!.Detail);
        session.SignIn();
        Assert.Equal("no_account_connected_2b935b", Shown.Account.Detail);
    }

    [Fact]
    public void Signing_in_opens_the_site_of_the_settings()
    {
        var settings = JsonNode.Parse(_documents[(Model.Settings, 0)])!;
        settings["moodleSite"] = "unipd-stem";
        _documents[(Model.Settings, 0)] = settings.ToJsonString();
        Account("notConnected");
        var session = Session();
        session.Show(SettingsTab.Account);
        Assert.Equal(("Moodle", "Macroarea STEM"), (Shown.Account!.Platform, Shown.Account.Name));
        session.SignIn();
        Assert.Equal("unipd-stem", Assert.Single(_signIns).Id);
    }

    [Fact]
    public void A_sync_holds_the_sign_out_until_it_ends()
    {
        Account("connected");
        int status = Status.Busy, calls = 0;
        _native.SignOut = () => { calls++; return status; };
        var session = Session();
        session.Show(SettingsTab.Account);
        session.SignOut();
        Assert.Equal((1, "wait_for_sync_to_finish_before_signing_out_b8e75b"), (calls, Shown.Account!.Detail));
        session.Published(EngineEventKind.RunEnded);
        Assert.Equal("connected_726f71", Shown.Account.Detail);
        session.SignOut();
        session.Close();
        session.Open(_drawn.Add); // the sync ended meanwhile
        Assert.Equal("connected_726f71", Shown.Account.Detail);
        calls = 1;
        status = Status.Ok;
        session.SignOut();
        Assert.Equal((2, "connected_726f71"), (calls, Shown.Account.Detail)); // the engine says when it is done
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
