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
    private Task<string?> _pick = Task.FromResult<string?>(@"D:\Corsi");
    private readonly List<string> _roots = [];
    private int _rootStatus = Status.Ok;

    public SettingsSessionTests() => _engine = Engine.Create(_native = new FixtureNative(_documents) { SetRoot = path => { _roots.Add(path); return _rootStatus; } }, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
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
            PickFolder = () => _pick,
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

    private void Change(int model, string key, JsonNode? value)
    {
        var document = JsonNode.Parse(_documents[(model, 0)])!;
        document[key] = value;
        _documents[(model, 0)] = document.ToJsonString();
    }

    [Fact]
    public void The_chosen_folder_goes_to_the_engine_as_it_is()
    {
        var session = Session();
        Assert.Equal("SettingsFolderDetail", Shown.FolderDetail);
        session.ChooseFolder();
        _pick = Task.FromResult<string?>(null); // cancelled
        session.ChooseFolder();
        Assert.Equal([@"D:\Corsi"], _roots);
        Assert.Single(_drawn);
        _pick = Task.FromResult<string?>(@"E:\Altro");
        session.ChooseFolder();
        Assert.Equal([@"D:\Corsi", @"E:\Altro"], _roots);
    }

    [Fact]
    public void Only_one_picker_is_open_at_a_time()
    {
        var open = new TaskCompletionSource<string?>();
        _pick = open.Task;
        var session = Session();
        session.ChooseFolder();
        _pick = Task.FromResult<string?>(@"E:\Altro");
        session.ChooseFolder();
        open.SetResult(@"D:\Corsi");
        Assert.Equal([@"D:\Corsi"], _roots);
    }

    [Theory]
    [InlineData(EngineEventKind.RunEnded)]
    [InlineData(EngineEventKind.PendingChoices)]
    public void Another_operation_holds_the_change_of_folder_until_it_ends(int ended)
    {
        _rootStatus = Status.Busy;
        var session = Session();
        session.ChooseFolder();
        Assert.Equal("another_operation_is_running_on_the_folder_try_a_8fbae6", Shown.FolderDetail);
        session.Published(ended);
        Assert.Equal("SettingsFolderDetail", Shown.FolderDetail);
    }

    [Theory]
    [InlineData(Status.State)]
    [InlineData(Status.InvalidArgument)]
    public void A_folder_the_engine_does_not_take_is_not_silent(int status)
    {
        _rootStatus = status;
        Session().ChooseFolder();
        Assert.Equal(@"D:\Corsi: this_folder_couldn_t_be_used_choose_another_one_cb3b4e", Shown.FolderDetail);
    }

    [Fact]
    public void A_picker_that_does_not_open_says_so_and_can_be_tried_again()
    {
        _pick = Task.FromException<string?>(new System.Runtime.InteropServices.COMException());
        var session = Session();
        session.ChooseFolder();
        Assert.Equal("this_folder_couldn_t_be_used_choose_another_one_cb3b4e", Shown.FolderDetail);
        _pick = Task.FromResult<string?>(@"D:\Corsi");
        session.ChooseFolder();
        Assert.Equal([@"D:\Corsi"], _roots);
        Assert.Equal("SettingsFolderDetail", Shown.FolderDetail);
    }

    [Fact]
    public void A_refused_folder_is_named_with_the_engine_s_reason_until_the_page_is_left()
    {
        var session = Session();
        session.ChooseFolder();
        Change(Model.Courses, "rootError", "Serve un disco NTFS.");
        session.Published(EngineEventKind.Courses);
        Assert.Equal((@"Documenti\Polimi", @"D:\Corsi: Serve un disco NTFS."), (Shown.Folder, Shown.FolderDetail));
        session.Show(SettingsTab.General);
        Assert.Equal("SettingsFolderDetail", Shown.FolderDetail);
        session.Published(EngineEventKind.Settings);
        Assert.Equal("SettingsFolderDetail", Shown.FolderDetail);
        session.ChooseFolder(); // the same folder, for the same reason
        session.Published(EngineEventKind.Courses);
        Assert.Equal(@"D:\Corsi: Serve un disco NTFS.", Shown.FolderDetail);
    }

    [Fact]
    public void What_is_wrong_with_the_folder_in_use_stays()
    {
        var session = Session();
        Change(Model.Courses, "rootError", "Non raggiungibile.");
        session.Published(EngineEventKind.Courses);
        session.Show(SettingsTab.General);
        Assert.Equal("Non raggiungibile.", Shown.FolderDetail);
        Change(Model.Courses, "rootError", null);
        Change(Model.Settings, "rootPath", null);
        session.Published(EngineEventKind.Settings);
        Assert.Equal((null, "beepbar_will_create_a_subfolder_for_each_enabled_09ef28"), (Shown.Folder, Shown.FolderDetail));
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
