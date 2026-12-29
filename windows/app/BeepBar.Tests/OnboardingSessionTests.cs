using System.Text.Json.Nodes;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>The first run (#480): three steps over what the engine already knows.</summary>
public sealed class OnboardingSessionTests : IDisposable
{
    private readonly Dictionary<(int Model, long Argument), string> _documents = FixtureDocuments();
    private readonly List<OnboardingPage> _drawn = [];
    private readonly List<string> _sent = [];
    private readonly List<MoodleSite> _signIns = [];
    private readonly Engine _engine;
    private readonly OnboardingSession _session;
    private Task<string?> _pick = Task.FromResult<string?>(@"D:\Corsi");
    private bool _hasFiles;
    private int _status = Status.Ok, _left, _done;

    public OnboardingSessionTests()
    {
        _engine = Engine.Create(new FixtureNative(_documents)
        {
            SetRoot = path => Sent($"root {path}"),
            Set = (setting, value) => Sent($"{setting} {value}"),
            SetSite = site => Sent($"site {site}"),
            SetLanguage = language => Sent($"language {language}"),
            Folders = (name, arguments) => Sent($"{name} {string.Join(' ', arguments)}"),
        }, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
        _session = new OnboardingSession(() => _engine, (key, values) => values.Length == 0 ? key : $"{key} {string.Join(' ', values)}", new OnboardingHost
        {
            PickFolder = () => _pick, HasFiles = _ => Task.FromResult(_hasFiles), SignIn = _signIns.Add, LeaveSignIn = () => _left++, Done = () => _done++,
        }, @"C:\Users\studente");
        Settings(settings => (settings["rootPath"], settings["onboardingCompleted"]) = (null, false));
        Account("notConnected");
    }

    public void Dispose() => _engine.Dispose();

    private int Sent(string command) { _sent.Add(command); return _status; }

    private static Dictionary<(int, long), string> FixtureDocuments()
    {
        using var json = typeof(OnboardingSessionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json).Documents("WinHome");
    }

    private void Edit(int model, Action<JsonNode> edit)
    {
        var document = JsonNode.Parse(_documents[(model, 0)])!;
        edit(document);
        _documents[(model, 0)] = document.ToJsonString();
    }

    private void Settings(Action<JsonNode> edit) { Edit(Model.Settings, edit); _session.Published(EngineEventKind.Settings); }
    private void Account(string state, string? feedback = null, bool busy = false)
    {
        Edit(Model.Account, account => (account["state"], account["feedback"], account["isAuthenticating"]) = (state, feedback, busy));
        _session.Published(EngineEventKind.Account);
    }
    private void Refuse(string? why) { Edit(Model.Courses, courses => courses["rootError"] = why); _session.Published(EngineEventKind.Courses); }

    private OnboardingPage Shown => _drawn[^1];
    private void Open(int step = 1)
    {
        _session.Open(_drawn.Add);
        while (Shown.Step < step) _session.Next();
    }

    // ----- The recordings -----

    /// <summary>As the engine: what changes of the recordings is in the settings, and only Recordings is published.</summary>
    private void Recordings(bool on, string access, string? problem = null)
    {
        Edit(Model.Settings, settings => settings["recordings"] = new JsonObject { ["isEnabled"] = on, ["access"] = access, ["signInProblem"] = problem, ["enhancedAudio"] = null, ["email"] = null, ["sessionExpiresAt"] = null, ["canForgetStudyData"] = false, ["studyDeletionFailed"] = false, ["sessionDeletionFailed"] = false });
        _session.Published(EngineEventKind.Recordings);
    }

    [Theory]
    [InlineData("signingIn", null, "signing_in_to_polimi_88d6d7", false, false)]
    [InlineData("ready", null, "account_connected_ec2ace", true, true)]
    [InlineData("needsSignIn", "Il Politecnico non risponde.", "Il Politecnico non risponde.", false, true)]
    public void The_row_of_the_recordings_follows_their_sign_in(string access, string? problem, string says, bool isReady, bool canSignIn)
    {
        Settings(settings => settings["rootPath"] = @"D:\Corsi"); // the folder step needs one to be passed
        Account("connected");
        Recordings(true, "needsSignIn");
        Open(step: OnboardingPage.Steps);
        Recordings(true, access, problem);
        Assert.Equal(new OnboardingRecordings(says, isReady, canSignIn), Shown.Recordings);
    }

    [Theory]
    [InlineData(false, "off", null, false, "optional_you_can_do_this_later_from_settings_acc_e37eef", false, null)]
    [InlineData(false, "off", null, true, "optional_you_can_do_this_later_from_settings_acc_e37eef", true, "RecordingsSetEnabled")]
    [InlineData(true, "needsSignIn", null, true, "polimi_sign_in_needed_b3b265", true, "RecordingsSignIn")]
    [InlineData(true, "needsSignIn", "Il Politecnico non risponde.", true, "Il Politecnico non risponde.", true, "RecordingsSignIn")]
    [InlineData(true, "signingIn", null, true, "signing_in_to_polimi_88d6d7", false, null)]
    [InlineData(true, "ready", null, true, "account_connected_ec2ace", true, null)]
    public void The_recordings_have_their_own_sign_in(bool on, string access, string? problem, bool connected, string says, bool canSignIn, string? asks)
    {
        Account(connected ? "connected" : "notConnected");
        Recordings(on, access, problem);
        Open();
        Assert.Equal(new OnboardingRecordings(says, access == "ready", canSignIn), Shown.Recordings);
        _sent.Clear();
        _session.SignInToRecordings();
        if (asks is null) Assert.Empty(_sent);
        else Assert.StartsWith(asks, Assert.Single(_sent));
    }

    [Fact]
    public void Only_the_polimi_has_recordings()
    {
        Open();
        Assert.NotNull(Shown.Recordings);
        Settings(settings => settings["moodleSite"] = "unipd-stem");
        Assert.Null(Shown.Recordings);
    }

    // ----- Who sees it -----

    [Theory]
    [InlineData(null, false, true)]
    [InlineData(null, true, false)]
    [InlineData(@"D:\Corsi", false, false)]
    [InlineData(@"D:\Corsi", true, false)]
    public void Only_someone_with_no_folder_who_never_finished_it_needs_it(string? root, bool completed, bool needed)
    {
        Settings(settings => (settings["rootPath"], settings["onboardingCompleted"]) = (root, completed));
        Assert.Equal(needed, OnboardingSession.IsNeeded(_engine));
    }

    [Theory]
    [InlineData(false, Status.Ok, new[] { "AutoSync 0", "OnboardingCompleted 1" })] // closed after the folder step (#877)
    [InlineData(true, Status.Ok, new[] { "OnboardingCompleted 1" })] // a choice that was made stays
    [InlineData(false, Status.Busy, new[] { "AutoSync 0" })] // completed now, it would turn automatic sync on
    public void Someone_who_already_had_a_folder_is_marked_as_done_and_nothing_syncs_unasked(bool autoSync, int status, string[] sent)
    {
        Settings(settings => (settings["rootPath"], settings["autoSync"]!["enabled"]) = (@"D:\Corsi", autoSync));
        _status = status;
        Assert.False(OnboardingSession.IsNeeded(_engine));
        Assert.Equal(sent, _sent);
    }

    [Fact]
    public void Without_an_engine_nobody_can_say_yet() => Assert.Null(OnboardingSession.IsNeeded(null));

    // ----- Steps -----

    [Fact]
    public void The_folder_is_the_only_thing_that_must_be_chosen()
    {
        Open();
        Assert.Equal((1, true), (Shown.Step, Shown.CanContinue));
        _session.Back();
        Assert.Equal(1, Shown.Step);
        _session.Next();
        Assert.Equal((2, false), (Shown.Step, Shown.CanContinue));
        _session.Next();
        Assert.Equal(2, Shown.Step);
        Settings(settings => settings["rootPath"] = @"C:\Users\studente\Documenti\Polimi");
        Assert.Equal((@"Documenti\Polimi", true), (Shown.Folder, Shown.CanContinue));
        _session.Next();
        Assert.Equal((3, true, false), (Shown.Step, Shown.CanContinue, Shown.IsConnected)); // the account can wait, as on the Mac
        _session.Back();
        Assert.Equal(2, Shown.Step);
    }

    [Fact]
    public void Finishing_is_remembered_once()
    {
        Settings(settings => settings["rootPath"] = @"D:\Corsi");
        Open(3);
        _session.Next();
        _session.Next();
        Assert.Equal((1, "OnboardingCompleted 1"), (_done, Assert.Single(_sent)));
    }

    [Fact]
    public void A_folder_that_went_away_keeps_the_last_step_open()
    {
        Settings(settings => settings["rootPath"] = @"D:\Corsi");
        Open(3);
        Settings(settings => settings["rootPath"] = null);
        _session.Next();
        Assert.Equal((0, false), (_done, Shown.CanContinue));
    }

    [Fact]
    public void An_engine_that_cannot_remember_it_does_not_keep_the_user_here()
    {
        Settings(settings => settings["rootPath"] = @"D:\Corsi");
        Open(3);
        _status = Status.Unsupported;
        _session.Next();
        Assert.Equal(1, _done);
    }

    // ----- Language -----

    [Fact]
    public void The_language_is_the_engine_setting_and_what_was_chosen_stays()
    {
        Settings(settings => (settings["rootPath"], settings["moodleSite"]) = (@"D:\Corsi", "unipd-law"));
        Open(2);
        Assert.Equal(SettingsLanguage.It, Shown.Language);
        Assert.True(_session.SetLanguage(SettingsLanguage.It));
        Assert.Empty(_sent);
        Assert.True(_session.SetLanguage(SettingsLanguage.En));
        Assert.Equal(["language en"], _sent);
        int before = _drawn.Count;
        Settings(settings => settings["language"] = "en");
        Assert.Equal((before + 1, SettingsLanguage.En, 2, "unipd-law", @"D:\Corsi"), (_drawn.Count, Shown.Language, Shown.Step, Shown.Site!.Id, Shown.Folder));
        _status = Status.State;
        Assert.False(_session.SetLanguage(SettingsLanguage.It)); // refused: the switch goes back
    }

    // ----- University -----

    [Fact]
    public void Another_university_starts_from_its_first_area_and_keeps_the_one_chosen()
    {
        Open();
        Assert.True(_session.ChooseSite("unipd-stem"));
        Assert.Equal(["site unipd-stem"], _sent);
        Assert.Equal("polimi", Shown.Site!.Id); // until the engine says so
        Settings(settings => settings["moodleSite"] = "unipd-law");
        Assert.Equal("unipd-law", Shown.Site!.Id);
        _sent.Clear();
        Assert.True(_session.ChooseSite("unipd-law"));
        Assert.Empty(_sent);
        _status = Status.State;
        Assert.False(_session.ChooseSite("polimi"));
        Assert.Equal(1, _left); // only a change ends the sign-in to the university before
    }

    [Fact]
    public void A_choice_that_comes_while_the_folder_is_in_use_says_why_it_went_back()
    {
        Open();
        _status = Status.Busy;
        Assert.False(_session.ChooseSite("unibas"));
        Assert.Equal(("polimi", "another_operation_is_running_on_the_folder_try_a_8fbae6", 0), (Shown.Site!.Id, Shown.SiteProblem, _left));
        _status = Status.Ok;
        Assert.True(_session.ChooseSite("unibas"));
        Assert.Null(Shown.SiteProblem);
    }

    [Fact]
    public void A_choice_refused_for_a_credential_that_cannot_be_read_says_so()
    {
        Open();
        _status = Status.State;
        Assert.False(_session.ChooseSite("unibas"));
        Assert.Equal(("polimi", "beepbar_can_t_save_or_read_the_local_credential_3d29dd", 0), (Shown.Site!.Id, Shown.SiteProblem, _left));
        _session.Published(EngineEventKind.Account); // a sign-in that was still open has ended
        Assert.Null(Shown.SiteProblem);
        Assert.False(_session.ChooseSite("unibas"));
        _status = Status.Ok;
        Assert.True(_session.ChooseSite("unibas"));
        Assert.Null(Shown.SiteProblem);
    }

    [Fact]
    public void Settings_that_cannot_be_read_are_not_a_choice_of_the_first_university()
    {
        Settings(settings => settings["rootPath"] = @"D:\Corsi");
        Open(3);
        _documents[(Model.Settings, 0)] = "{";
        _session.SignIn();
        Assert.Empty(_signIns);
        Assert.Null(Shown.Site);
    }

    [Fact]
    public void A_site_that_this_version_does_not_know_is_no_other_one()
    {
        Settings(settings => (settings["moodleSite"], settings["rootPath"]) = ("a-university-of-tomorrow", @"D:\Corsi"));
        Open(3);
        Assert.Null(Shown.Site);
        Assert.Null(Shown.Recordings); // only the Polimi has them
        _session.SignIn();
        Assert.Empty(_signIns);
        Assert.True(_session.ChooseSite("polimi"));
        Assert.Equal(["site polimi"], _sent);
    }

    [Theory]
    [InlineData("connected", false)]
    [InlineData("notConnected", true)]
    [InlineData("expired", false)] // the engine refuses while a credential is stored
    public void An_account_holds_its_university(string state, bool busy)
    {
        Open();
        Assert.True(Shown.CanChooseSite);
        Account(state, busy: busy);
        Assert.False(Shown.CanChooseSite);
        _session.ChooseSite("unipd-stem");
        Assert.Empty(_sent);
    }

    // ----- Folder -----

    [Fact]
    public void The_reason_of_a_refused_folder_is_under_it()
    {
        Open(2);
        _session.ChooseFolder();
        Assert.Equal([@"root D:\Corsi"], _sent);
        Assert.Null(Shown.FolderProblem);
        Refuse("Il disco non è NTFS.");
        Assert.Equal(@"D:\Corsi: Il disco non è NTFS.", Shown.FolderProblem);
        _session.ChooseFolder(); // again: until the engine answers, the old reason is gone
        Assert.Null(Shown.FolderProblem);
        Refuse(null);
        Settings(settings => settings["rootPath"] = @"D:\Corsi");
        Assert.Equal((@"D:\Corsi", null), (Shown.Folder, Shown.FolderProblem));
    }

    [Fact]
    public void The_same_reason_twice_is_said_twice()
    {
        Open(2);
        _session.ChooseFolder();
        Refuse("Il disco non è NTFS.");
        _session.ChooseFolder();
        Refuse("Il disco non è NTFS."); // cleared and set again before anybody read it
        Assert.Equal(@"D:\Corsi: Il disco non è NTFS.", Shown.FolderProblem);
        _session.ChooseFolder();
        Refuse(null); // the engine clears it when it begins
        Refuse("Il disco non è NTFS.");
        Assert.Equal(@"D:\Corsi: Il disco non è NTFS.", Shown.FolderProblem);
    }

    [Fact]
    public void A_folder_with_files_that_the_engine_does_not_take_is_explained()
    {
        _hasFiles = true;
        Account("connected");
        Open(2);
        _session.ChooseFolder();
        Assert.Equal((@"D:\Corsi: OnboardingFolderHasFiles", false), (Shown.FolderProblem, Shown.CanContinue)); // #621: the engine is silent about it
        Settings(settings => settings["rootPath"] = @"D:\Corsi"); // one of BeepBar's own
        Assert.Equal((null, true), (Shown.FolderProblem, Shown.CanContinue));
    }

    [Fact]
    public void Before_the_sign_in_a_folder_with_files_is_taken_with_a_warning()
    {
        _hasFiles = true;
        Open(2);
        _session.ChooseFolder();
        Settings(settings => settings["rootPath"] = @"D:\Corsi");
        Assert.Equal(("OnboardingFolderHasFiles", true), (Shown.FolderProblem, Shown.CanContinue));
        _session.Next();
        Account("connected");
        Assert.Equal("OnboardingFolderHasFiles", Shown.FolderProblem); // now the engine has looked, and does not say
        Refuse("La cartella non è più disponibile.");
        Assert.Equal("La cartella non è più disponibile.", Shown.FolderProblem);
        (_hasFiles, _pick) = (false, Task.FromResult<string?>(@"D:\Vuota"));
        _session.ChooseFolder();
        Assert.Null(Shown.FolderProblem);
    }

    private void Root(string fixture) { _documents[(Model.Root, 0)] = ContractTests.Fixture("root", fixture); _session.Published(EngineEventKind.Courses); }

    [Fact]
    public void A_folder_with_files_is_confirmed_on_the_same_page()
    {
        _hasFiles = true;
        Root("InUse");
        Account("connected");
        Open(2);
        _session.ChooseFolder();
        Assert.Null(Shown.FolderProblem); // the engine asks by itself
        Root("Confirm");
        Assert.Equal(("Usa questa cartella", false), (Shown.Confirm, Shown.CanContinue));
        Assert.Contains("contiene già dei file", Shown.FolderProblem);
        _status = Status.Busy;
        _session.ConfirmFolder();
        Assert.StartsWith("another_operation", Shown.FolderProblem);
        Assert.NotNull(Shown.Confirm);
        _status = Status.Ok;
        _session.ConfirmFolder();
        Assert.Equal("RootConfirm 3", _sent[^1]);
        Settings(settings => settings["rootPath"] = @"D:\Corsi");
        Root("InUse");
        Assert.Equal((null, null, true), (Shown.FolderProblem, Shown.Confirm, Shown.CanContinue));
        int sent = _sent.Count;
        _session.ConfirmFolder(); // a second click
        Assert.Equal(sent, _sent.Count);
    }

    [Fact]
    public void A_folder_chosen_before_the_sign_in_is_asked_about_at_the_account()
    {
        _hasFiles = true;
        Root("InUse");
        Open(2);
        _session.ChooseFolder();
        Settings(settings => settings["rootPath"] = @"D:\Corsi");
        Assert.Null(Shown.FolderProblem);
        _session.Next();
        Account("connected");
        Root("Confirm");
        Assert.NotNull(Shown.Confirm);
        Root("OtherOwner");
        Assert.Null(Shown.Confirm);
        Assert.StartsWith("Questa cartella è collegata a un altro account.", Shown.FolderProblem);
    }

    [Fact]
    public void At_the_account_only_the_folder_in_use_matters()
    {
        Open(2);
        _session.ChooseFolder();
        Settings(settings => settings["rootPath"] = @"D:\Corsi");
        _pick = Task.FromResult<string?>(@"E:\Chiavetta");
        _session.ChooseFolder();
        Refuse("Il disco non è NTFS.");
        Assert.Equal((@"E:\Chiavetta: Il disco non è NTFS.", true), (Shown.FolderProblem, Shown.CanContinue));
        _session.Next();
        Assert.Null(Shown.FolderProblem);
        _session.Back();
        Assert.NotNull(Shown.FolderProblem);
    }

    [Theory]
    [InlineData(Status.Busy, "another_operation_is_running_on_the_folder_try_a_8fbae6")]
    [InlineData(Status.InvalidArgument, @"D:\Corsi: this_folder_couldn_t_be_used_choose_another_one_cb3b4e")]
    public void A_folder_the_engine_does_not_accept(int status, string problem)
    {
        Open(2);
        _status = status;
        _session.ChooseFolder();
        Assert.Equal(problem, Shown.FolderProblem);
    }

    [Fact]
    public void Nothing_happens_when_no_folder_is_picked_or_a_picker_is_open()
    {
        Open(2);
        var picker = new TaskCompletionSource<string?>();
        _pick = picker.Task;
        _session.ChooseFolder();
        _session.ChooseFolder();
        picker.SetResult(null);
        Assert.Empty(_sent);
        Assert.Null(Shown.FolderProblem);
    }

    [Fact]
    public void A_window_closed_under_the_picker_changes_nothing()
    {
        Open(2);
        var picker = new TaskCompletionSource<string?>();
        _pick = picker.Task;
        _session.ChooseFolder();
        _session.Close();
        picker.SetResult(@"D:\Corsi");
        Assert.Empty(_sent);
    }

    // ----- Account -----

    [Fact]
    public void The_account_goes_from_the_button_to_the_name()
    {
        Settings(settings => settings["rootPath"] = @"D:\Corsi");
        Open(3);
        Assert.Equal(("needed_to_download_your_materials_598721", false, false), (Shown.AccountDetail, Shown.IsConnected, Shown.IsSigningIn));
        _session.SignIn();
        Assert.Equal(["polimi"], _signIns.Select(site => site.Id));
        Account("notConnected", busy: true);
        Assert.True(Shown.IsSigningIn);
        Account("connected");
        Assert.Equal(("connected_as_fff934 Fabio Zorloni", true, false), (Shown.AccountDetail, Shown.IsConnected, Shown.IsSigningIn));
        Edit(Model.Account, account => account["displayName"] = null);
        _session.Published(EngineEventKind.Account);
        Assert.Equal("account_connected_ec2ace", Shown.AccountDetail);
    }

    [Fact]
    public void A_sign_in_that_failed_says_why()
    {
        Settings(settings => settings["rootPath"] = @"D:\Corsi");
        Open(3);
        Account("notConnected", "Il server non risponde.");
        Assert.Equal("Il server non risponde.", Shown.AccountProblem);
        _session.SignInFailed();
        Assert.Equal("SettingsSignInFailed", Shown.AccountProblem);
        _session.SignIn();
        Assert.Equal("Il server non risponde.", Shown.AccountProblem);
        Account("connected");
        Assert.Null(Shown.AccountProblem);
    }

    [Fact]
    public void Nothing_is_drawn_again_for_the_same_page()
    {
        Open();
        int before = _drawn.Count;
        _session.Published(EngineEventKind.Settings);
        _session.Published(EngineEventKind.News);
        Assert.Equal(before, _drawn.Count);
        _session.Close();
        Account("connected");
        Assert.Equal(before, _drawn.Count);
    }
}
