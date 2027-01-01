using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;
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
    private int _left;
    private SettingsOptions _options = new(LoginItemStatus.NotRegistered, true, new(), ShellTheme.System, Palette.Politecnico);
    private LoginItemChange _change = LoginItemChange.Done;
    private Task<string?> _pick = Task.FromResult<string?>(@"D:\Corsi");
    private readonly List<string> _roots = [], _set = [], _opened = [], _folders = [];
    private bool _blocked, _running = true;
    private int _refreshes, _refreshStatus = Status.Ok;
    private int _setStatus = Status.Ok, _checks;
    private UpdateStatus _updates = new("4.1.0", CanCheck: true, IsAutomatic: true, LastCheck: null);
    /// <summary>The keys themselves, with a place for what is put in.</summary>
    private static readonly EngineText Keys = new(key => key switch
    {
        "LanguageTag" => "it-IT",
        "last_sync_today_at_7f54b7" => "today {0}",
        "SettingsUpdatesChecked" => "checked {0}",
        "today_at_fb64e5" => "today {0}",
        "last_sync_on_at_594099" => "on {0} at {1}",
        "synced_not_turn_a_course_off_or_on_with_a_right_a21455" => "{0} on, {1} off",
        "SettingsSessionExpiresOne" => "SettingsSessionExpiresOne {0}",
        "SettingsSessionExpiresOther" => "SettingsSessionExpiresOther {0}",
        _ => key,
    }, CultureInfo.GetCultureInfo("it-IT"), new ParityClock());
    private int _rootStatus = Status.Ok;
    private Task<string?> _command = Task.FromResult<string?>(@"C:\Users\Mario Rossi\AppData\Local\Programs\BeepBar\beepbar-cli.exe");
    private readonly List<string> _copied = [];
    private bool _copies = true;
    private int _agentsChosen;

    public SettingsSessionTests() => _engine = Engine.Create(_native = new FixtureNative(_documents) { Folders = (name, values) => { _folders.Add($"{name}({string.Join(", ", values)})"); return Status.Ok; }, SetRoot = path => { _roots.Add(path); return _rootStatus; }, Set = (setting, value) => { _set.Add($"{setting} {value}"); return _setStatus; }, RefreshCourses = () => { _refreshes++; return _refreshStatus; } }, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
    public void Dispose() => _engine.Dispose();

    private static Dictionary<(int, long), string> FixtureDocuments()
    {
        using var json = typeof(SettingsSessionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json).Documents("WinHome");
    }

    private SettingsSession Session(bool open = true, EngineText? texts = null)
    {
        var session = new SettingsSession(() => _running ? _engine : null, texts ?? Keys, new SettingsHost
        {
            Read = () => _options,
            SetLogin = on =>
            {
                if (_change == LoginItemChange.Done) _options = _options with { Login = on ? LoginItemStatus.Enabled : LoginItemStatus.NotRegistered };
                return _change;
            },
            SetPanel = panel => _options = _options with { Panel = panel },
            SetPlayer = player => _options = _options with { Player = player },
            SetTheme = theme => _options = _options with { Theme = theme },
            SetPalette = palette => _options = _options with { Palette = palette },
            SaveCustom = custom => _options = _options with { Palette = Palette.Custom, Custom = custom },
            ShowFolder = () => { },
            AgentCommand = () => _command,
            Copy = words =>
            {
                _copied.Add(words);
                return _copies;
            },
            AgentsChosen = () => _agentsChosen++,
            OpenWindowsStartup = () => { },
            SignIn = _signIns.Add, LeaveSignIn = () => _left++, ShowExcluded = id => _opened.Add($"excluded {id}"), Organize = id => _opened.Add($"organize {id}"),
            PickFolder = () => _pick, PickAgentDownloads = () => _pick,
            NotificationsBlocked = () => Task.FromResult(_blocked),
            OpenWindowsNotifications = () => { },
            Updates = () => _updates, CheckForUpdates = () => _checks++, SetAutomaticUpdates = isOn => _updates = _updates with { IsAutomatic = isOn }, SetInstallsUpdates = isOn => _updates = _updates with { Installs = isOn },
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
    public void The_updates_say_when_they_were_last_looked_for()
    {
        var session = Session();
        Assert.Null(Shown.Updates); // WinSparkle is asked only when its tab is open
        session.Show(SettingsTab.Advanced);
        Assert.Equal(new SettingsUpdates("4.1.0", "SettingsUpdatesNever", true, true, false), Shown.Updates);
        session.CheckForUpdates();
        Assert.Equal(1, _checks);
        _updates = _updates with { LastCheck = new ParityClock().GetUtcNow() };
        session.Activated(true); // its window closed
        Assert.StartsWith("checked today ", Shown.Updates!.Detail, StringComparison.Ordinal);
        session.SetInstallsUpdates(true);
        Assert.True(Shown.Updates.Installs);
        session.SetAutomaticUpdates(false);
        Assert.False(Shown.Updates.IsAutomatic || Shown.Updates.Installs); // nothing is looked for, so nothing installs
        _updates = _updates with { CanCheck = false, IsAutomatic = true };
        session.Refresh();
        Assert.Equal(new SettingsUpdates("4.1.0", "SettingsUpdatesNone", false, false, false), Shown.Updates);
    }

    [Fact]
    public void Agents_are_allowed_only_by_the_engine()
    {
        var session = Session();
        Assert.Null(Shown.Agents);
        session.Show(SettingsTab.Agents);
        Assert.False(Shown.Agents);
        session.SetAgents(true);
        Assert.Equal((true, "AgentAccess 1", 1), (Shown.Agents, _set[^1], _agentsChosen));
        _setStatus = Status.Io;
        int drawn = _drawn.Count;
        session.SetAgents(false);
        Assert.Equal((true, drawn + 1, 1), (Shown.Agents, _drawn.Count, _agentsChosen)); // drawn back: the switch already shows it
        session.Published(EngineEventKind.Settings); // the engine still says no
        Assert.False(Shown.Agents);
        Change(Model.Settings, "agentAccess", true);
        session.Published(EngineEventKind.Settings);
        Assert.True(Shown.Agents);
        _running = false;
        session.Refresh();
        Assert.Null(Shown.Agents);
    }

    [Fact]
    public void A_refused_setup_leaves_agents_off() // #985
    {
        var session = Session();
        session.Show(SettingsTab.Agents);
        _setStatus = Status.Io;
        session.SetAgents(true);
        Assert.Equal((false, 0), (Shown.Agents, _agentsChosen));
    }

    [Theory]
    [InlineData("it", "Il comando è: ")]
    [InlineData("en", "The command is: ")]
    public void The_instructions_name_the_command_with_its_full_path(string language, string lead) // #985
    {
        var words = XDocument.Load(Path.Combine(AppContext.BaseDirectory, $"Resources.{language}.resw")).Root!.Elements("data")
            .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);
        var session = Session(texts: new EngineText(key => words[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock()));
        session.Show(SettingsTab.Agents);
        session.CopyInstructions();
        const string run = @"& ""C:\Users\Mario Rossi\AppData\Local\Programs\BeepBar\beepbar-cli.exe""";
        string copied = Assert.Single(_copied);
        Assert.Contains($"{lead}{run}", copied, StringComparison.Ordinal);
        Assert.Contains($"`{run} capabilities`", copied, StringComparison.Ordinal);
        Assert.Contains($"`{run} help`", copied, StringComparison.Ordinal);
        Assert.DoesNotContain("{0}", copied, StringComparison.Ordinal);
        Assert.True(Shown.Copied);
        Assert.Empty(_set); // copying allows nothing
        session.Show(SettingsTab.General);
        Assert.False(Shown.Copied);
    }

    [Fact]
    public void Without_the_command_next_to_the_app_there_is_nothing_to_copy() // #985
    {
        _command = Task.FromResult<string?>(null);
        var session = Session();
        session.Show(SettingsTab.Agents);
        Assert.Equal(new SettingsCommand(null), Shown.Command);
        session.CopyInstructions();
        Assert.Empty(_copied);
        _command = Task.FromResult<string?>(@"C:\BeepBar\beepbar-cli.exe");
        session.Activated(true); // reinstalled meanwhile
        Assert.Equal(@"C:\BeepBar\beepbar-cli.exe", Shown.Command!.Path);
        _copies = false;
        session.CopyInstructions();
        Assert.False(Shown.Copied); // the clipboard did not take it
    }

    [Fact]
    public void The_command_is_looked_for_next_to_the_app_and_quoted_for_PowerShell() // #985
    {
        string folder = Directory.CreateTempSubdirectory("beepbar agents ").FullName;
        try
        {
            Assert.Null(AgentSetup.Find(folder));
            File.WriteAllBytes(Path.Combine(folder, "beepbar-cli.exe"), []);
            Assert.Equal(Path.Combine(folder, "beepbar-cli.exe"), AgentSetup.Find(folder));
        }
        finally { Directory.Delete(folder, recursive: true); }
        Assert.Equal("& \"C:\\a `$b ``c\\beepbar-cli.exe\"", AgentSetup.CommandLine(@"C:\a $b `c\beepbar-cli.exe"));
    }

    [Fact]
    public void The_folder_of_the_agents_is_chosen_like_the_one_of_the_materials()
    {
        var session = Session();
        Assert.Null(Shown.Downloads);
        session.Show(SettingsTab.Agents);
        Assert.Equal((@"Downloads\BeepBar", @"C:\Users\studente\Downloads\BeepBar"), (Shown.Downloads, Shown.DownloadsPath));

        session.ChooseDownloads();
        Assert.Equal((@"D:\Corsi", @"D:\Corsi"), (Shown.Downloads, Shown.DownloadsPath)); // SETTINGS comes later
        Assert.Equal([@"SettingsSetAgentDownloads(D:\Corsi)"], _folders);
        Assert.Empty(_roots);
        Change(Model.Settings, "agentDownloadsDir", @"D:\Corsi\Agenti");
        session.Published(EngineEventKind.Settings); // the engine has the last word
        Assert.Equal(@"D:\Corsi\Agenti", Shown.Downloads);

        _pick = Task.FromResult<string?>(null); // cancelled
        session.ChooseDownloads();
        _pick = Task.FromException<string?>(new System.Runtime.InteropServices.COMException());
        session.ChooseDownloads();
        Assert.Single(_folders);
        _native.Folders = (name, _) => { _folders.Add(name); return Status.InvalidArgument; };
        _pick = Task.FromResult<string?>(@"E:\Altro");
        session.ChooseDownloads();
        Assert.Equal(2, _folders.Count);
        Assert.Equal(@"D:\Corsi\Agenti", Shown.Downloads); // refused

        _running = false;
        session.Refresh();
        Assert.Null(Shown.Downloads);
        Assert.Null(Shown.DownloadsPath);
    }

    [Fact]
    public void A_folder_that_comes_when_the_page_shows_another_tab_changes_nothing_on_it()
    {
        var session = Session();
        session.Show(SettingsTab.Agents);
        var pick = new TaskCompletionSource<string?>();
        _pick = pick.Task;
        session.ChooseDownloads();
        session.ChooseDownloads(); // one picker at a time
        session.Show(SettingsTab.General);
        int drawn = _drawn.Count;
        pick.SetResult(@"D:\Agenti");
        Assert.Equal([@"SettingsSetAgentDownloads(D:\Agenti)"], _folders);
        Assert.Equal(drawn, _drawn.Count);
        Assert.Null(Shown.Downloads);
    }

    [Fact]
    public void The_colours_are_those_of_the_engine()
    {
        var session = Session();
        Assert.Null(Shown.Colours);
        session.Show(SettingsTab.Look);
        var first = Shown.Colours![0];
        Assert.Equal(Course(first.Id)["hueIndex"]!.GetValue<long>(), first.Hue);
        Assert.Equal(_documents[(Model.Courses, 0)].Split("\"isEnabled\":true").Length - 1, Shown.Colours.Count);
        session.SetColour(first.Id, (int)first.Hue); // the one it has
        session.SetColour(first.Id, 9);
        Assert.Equal([$"CourseSetColor({first.Id}, 9)"], _folders);
        Assert.Equal(first.Hue, Shown.Colours[0].Hue); // the engine did not take it
        Change(Model.Courses, "courses", Courses(course => { if (course["id"]!.GetValue<long>() == first.Id) course["hueIndex"] = 9; }));
        session.Published(EngineEventKind.Courses);
        Assert.Equal(9, Shown.Colours[0].Hue);
        session.ResetColours();
        Assert.Equal("CourseResetColors()", _folders[^1]);
    }

    [Fact]
    public void Folders_are_organized_only_when_nothing_is_in_the_way()
    {
        var session = Session();
        Change(Model.Courses, "freshness", "current");
        Change(Model.SyncStatus, "phase", "idle");
        session.Show(SettingsTab.Sync);
        Assert.Equal((true, "courses_follow_webeeps_sections_you_can_organize_ba3f13", "SettingsExcludedDetail"), (Shown.Sync!.CanOrganize, Shown.Sync.Organize, Shown.Sync.Excluded));
        long id = Shown.Sync.Synced[0].Id;
        session.Organize(id);
        session.ShowExcluded(id);
        Assert.Equal([$"organize {id}", $"excluded {id}"], _opened);

        session.Organize(id + 1000); // turned off while its menu was open
        session.ShowExcluded(id + 1000);
        Assert.Equal(2, _opened.Count);
        string closed = _documents[(Model.Organize, 0)];
        _documents[(Model.Organize, 0)] = ContractTests.Fixture("organize", "Organize3"); // the files of a course are moving
        session.Published(EngineEventKind.Courses);
        Assert.Equal((false, "wait_for_the_folder_move_to_finish_4020c4"), (Shown.Sync.CanOrganize, Shown.Sync.Organize));
        _documents[(Model.Organize, 0)] = closed;

        Change(Model.Courses, "freshness", "saved");
        session.Published(EngineEventKind.Courses);
        Assert.Equal((false, "wait_for_a_current_course_list_and_for_local_rec_5d9539"), (Shown.Sync.CanOrganize, Shown.Sync.Organize));
        session.Organize(id);
        Assert.Equal(2, _opened.Count);
        Change(Model.Settings, "rootPath", null);
        session.Published(EngineEventKind.Settings);
        Assert.Equal("choose_the_materials_folder_in_general_first_2174d7", Shown.Sync.Organize);
        Change(Model.SyncStatus, "phase", "syncing");
        session.Published(EngineEventKind.SyncStatus);
        Assert.Equal("stop_syncing_before_changing_folders_45263a", Shown.Sync.Organize);
        Change(Model.SyncStatus, "phase", "idle");
        Change(Model.Courses, "courses", Courses(course => course["isEnabled"] = false));
        session.Published(EngineEventKind.Courses);
        Assert.Equal(("choose_a_course_to_sync_first_2b34a4", "sync_a_course_first_to_view_its_excluded_files_7838cd", 0), (Shown.Sync.Organize, Shown.Sync.Excluded, Shown.Sync.Synced.Count));
    }

    private JsonArray Courses(Action<JsonNode> change)
    {
        var courses = JsonNode.Parse(_documents[(Model.Courses, 0)])!["courses"]!.AsArray();
        foreach (var course in courses) change(course!);
        return (JsonArray)courses.DeepClone();
    }

    private JsonNode Course(long id) => Courses(_ => { }).First(course => course!["id"]!.GetValue<long>() == id)!;

    [Fact]
    public void The_language_is_the_engines()
    {
        var session = Session();
        Assert.Equal(SettingsLanguage.It, Shown.Language);
        string asked = "";
        int status = Status.Unsupported;
        _native.SetLanguage = language => { asked = language; return status; };
        int drawn = _drawn.Count;
        session.SetLanguage(SettingsLanguage.En); // refused: the control goes back
        Assert.Equal(("en", drawn + 1, SettingsLanguage.It), (asked, _drawn.Count, Shown.Language));
        status = Status.Ok;
        session.SetLanguage(SettingsLanguage.En);
        Assert.Equal((drawn + 2, SettingsLanguage.En), (_drawn.Count, Shown.Language)); // before SETTINGS: a change back is one too
        Change(Model.Settings, "language", "en");
        session.Published(EngineEventKind.Settings);
        Assert.Equal(SettingsLanguage.En, Shown.Language);
        session.Show(SettingsTab.Look);
        Assert.Null(Shown.Language); // another tab is not made again for it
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

    private SettingsSync ShownSync => Shown.Sync!;

    [Fact]
    public void The_sync_tab_shows_what_the_engine_keeps()
    {
        Change(Model.Settings, "autoSync", new JsonObject { ["enabled"] = true, ["intervalMinutes"] = 240 });
        Change(Model.Settings, "dataSaver", true);
        Change(Model.Settings, "notificationsEnabled", true);
        var session = Session();
        Assert.Null(Shown.Sync);
        session.Show(SettingsTab.Sync);
        Assert.Equal((240, true, true, false), (ShownSync.Minutes, ShownSync.DataSaver, ShownSync.Notifications, ShownSync.NotificationsBlocked));
        Change(Model.Settings, "autoSync", new JsonObject { ["enabled"] = false, ["intervalMinutes"] = 240 });
        session.Published(EngineEventKind.Settings);
        Assert.Equal(0, ShownSync.Minutes);
    }

    [Fact]
    public void A_change_goes_to_the_engine_and_manual_keeps_the_interval()
    {
        var session = Session();
        session.Show(SettingsTab.Sync);
        session.SetMinutes(120);
        session.SetMinutes(0);
        session.SetDataSaver(true);
        session.SetNotifications(false);
        Assert.Equal(["AutoSyncMinutes 120", "AutoSync 1", "AutoSync 0", "DataSaver 1", "Notifications 0"], _set);
    }

    [Fact]
    public void A_change_the_engine_refuses_is_drawn_back()
    {
        var session = Session();
        session.Show(SettingsTab.Sync);
        _setStatus = Status.State;
        var (drawn, before) = (_drawn.Count, Shown);
        session.SetDataSaver(!ShownSync.DataSaver);
        session.SetMinutes(120);
        Assert.Equal(drawn + 2, _drawn.Count);
        Assert.Equal(before, Shown);
        Assert.DoesNotContain("AutoSync 1", _set);
    }

    [Fact]
    public void A_second_change_counts_from_the_first_before_the_engine_publishes_it()
    {
        Change(Model.Settings, "dataSaver", false);
        var session = Session();
        session.Show(SettingsTab.Sync);
        session.SetDataSaver(true);
        Assert.True(ShownSync.DataSaver);
        session.SetDataSaver(false);
        session.SetMinutes(120);
        Assert.Equal((false, 120), (ShownSync.DataSaver, ShownSync.Minutes));
        session.SetMinutes(0);
        Assert.Equal(0, ShownSync.Minutes);
    }

    [Fact]
    public void The_last_sync_restored_after_the_start_is_shown()
    {
        Change(Model.SyncStatus, "phase", "ready");
        Change(Model.Tray, "lastSyncAt", null);
        var session = Session();
        session.Show(SettingsTab.Sync);
        Change(Model.SyncStatus, "phase", "synced");
        Change(Model.Tray, "lastSyncAt", "2026-12-02T09:42:00Z");
        session.Published(EngineEventKind.SyncStatus);
        Assert.StartsWith("today ", ShownSync.LastSync);
    }

    [Fact]
    public void A_list_that_cannot_be_read_now_says_so_until_the_engine_publishes_one()
    {
        Change(Model.SyncStatus, "phase", "ready");
        var session = Session();
        session.Show(SettingsTab.Sync);
        string list = ShownSync.Courses;
        session.RefreshCourses();
        Assert.Equal((1, list), (_refreshes, ShownSync.Courses));
        _refreshStatus = Status.Busy;
        session.RefreshCourses();
        Assert.StartsWith("another_operation", ShownSync.Courses);
        session.Published(EngineEventKind.Courses);
        Assert.Equal(list, ShownSync.Courses);
    }

    [Fact]
    public void Without_an_engine_the_sync_tab_is_still_a_page()
    {
        var session = Session();
        _running = false;
        session.Show(SettingsTab.Sync);
        session.SetDataSaver(true);
        session.RefreshCourses();
        Assert.Equal((0, false, false), (ShownSync.Minutes, ShownSync.DataSaver, ShownSync.CanRefresh));
    }

    [Theory]
    [InlineData(null, "not_synced_yet_a749df")]
    [InlineData(0, "today ")]
    [InlineData(3, "on ")]
    public void The_last_sync_is_told_by_its_day(int? daysAgo, string text)
    {
        Change(Model.Tray, "lastSyncAt", daysAgo is { } days ? new ParityClock().GetUtcNow().AddDays(-days).ToString("yyyy-MM-ddTHH:mm:ssZ", CultureInfo.InvariantCulture) : null);
        Session().Show(SettingsTab.Sync);
        Assert.StartsWith(text, ShownSync.LastSync);
    }

    [Fact]
    public void Notifications_that_Windows_does_not_show_say_so_only_when_they_are_on()
    {
        _blocked = true;
        Change(Model.Settings, "notificationsEnabled", true);
        var session = Session();
        session.Show(SettingsTab.Sync);
        Assert.True(ShownSync.NotificationsBlocked);
        Change(Model.Settings, "notificationsEnabled", false);
        session.Published(EngineEventKind.Settings);
        Assert.False(ShownSync.NotificationsBlocked);
    }

    [Fact]
    public void The_list_of_courses_waits_for_a_sync_and_is_not_drawn_at_every_step_of_it()
    {
        Change(Model.SyncStatus, "phase", "ready");
        var session = Session();
        session.Show(SettingsTab.Sync);
        Assert.True(ShownSync.CanRefresh);
        Assert.Matches("^[0-9]+ on, [0-9]+ off$", ShownSync.Courses);
        Change(Model.SyncStatus, "phase", "syncing");
        session.Published(EngineEventKind.SyncStatus);
        Assert.Equal((false, "wait_for_sync_to_finish_before_refreshing_course_e2fa5a"), (ShownSync.CanRefresh, ShownSync.Courses));
        int drawn = _drawn.Count;
        session.Published(EngineEventKind.SyncStatus);
        Assert.Equal(drawn, _drawn.Count);
        Change(Model.SyncStatus, "phase", "synced");
        session.Published(EngineEventKind.SyncStatus);
        Assert.True(ShownSync.CanRefresh);
    }

    [Fact]
    public void The_list_of_courses_needs_an_account_and_says_what_went_wrong()
    {
        Change(Model.SyncStatus, "phase", "ready");
        Change(Model.Courses, "loadError", "Politecnico non risponde. Riprova.");
        var session = Session();
        session.Show(SettingsTab.Sync);
        Assert.Equal((true, "Politecnico non risponde. Riprova."), (ShownSync.CanRefresh, ShownSync.Courses));
        Change(Model.Account, "state", "notConnected");
        session.Published(EngineEventKind.Account);
        Assert.Equal((false, "sign_in_under_account_to_refresh_courses_7f201d"), (ShownSync.CanRefresh, ShownSync.Courses));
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
        Assert.Equal(new SettingsAccount("WeBeep", "Politecnico di Milano", "no_account_connected_2b935b", AccountState.NotConnected, false, "sign_in_30c4f4", false, MoodleSites.Of(_engine).With("polimi")), Shown.Account);

        Account("notConnected", authenticating: true);
        session.Published(EngineEventKind.Account);
        Assert.Equal(("signing_in_d218b2", true), (Shown.Account!.Detail, Shown.Account.IsBusy));

        Account("connected", "Fabio Zorloni");
        session.Published(EngineEventKind.Account);
        Assert.Equal(new SettingsAccount("WeBeep", "Fabio Zorloni", "connected_726f71", AccountState.Connected, false, null, true, MoodleSites.Of(_engine).With("polimi")), Shown.Account);

        // The engine keeps no name yet.
        Account("expired");
        session.Published(EngineEventKind.Account);
        Assert.Equal(new SettingsAccount("WeBeep", "WeBeep", "sign_in_expired_dd5e20", AccountState.Expired, false, "sign_in_again_3f7896", true, MoodleSites.Of(_engine).With("polimi")), Shown.Account);
    }

    private void Recordings(bool on, string access, string? problem = null, JsonObject? audio = null) =>
        Change(Model.Settings, "recordings", new JsonObject { ["isEnabled"] = on, ["access"] = access, ["signInProblem"] = problem, ["enhancedAudio"] = audio, ["email"] = null, ["sessionExpiresAt"] = null, ["canForgetStudyData"] = false, ["studyDeletionFailed"] = false, ["sessionDeletionFailed"] = false });

    /// <summary>The engine says what changed of the recordings, also of their settings, with their own event.</summary>
    [Fact]
    public void The_recordings_settings_follow_the_engine()
    {
        Account("connected");
        Recordings(false, "off");
        var session = Session();
        session.Show(SettingsTab.Lessons);
        Assert.Null(Shown.Lessons!.Audio);
        Recordings(true, "ready", audio: new JsonObject { ["choice"] = "off", ["kinds"] = new JsonArray("levelled") });
        session.Published(EngineEventKind.Recordings);
        Assert.True(Shown.Lessons.IsOn);
        Assert.Equal(new LectureAudio(AudioKind.Off, new([AudioKind.Levelled])), Shown.Lessons.Audio);
        _folders.Clear();
        session.SetAudio(AudioKind.Levelled);
        Assert.StartsWith("PlaybackSetAudio", Assert.Single(_folders));
        int drawn = _drawn.Count;
        session.Show(SettingsTab.General);
        drawn = _drawn.Count;
        session.Published(EngineEventKind.Recordings);
        Assert.Equal(drawn, _drawn.Count); // a page without them is left alone
    }

    [Fact]
    public void The_recordings_wait_for_the_account_and_go_to_the_engine()
    {
        Account("notConnected");
        Recordings(false, "off");
        var session = Session();
        Assert.Null(Shown.Lessons); // not on this tab
        session.Show(SettingsTab.Lessons);
        Assert.Equal((false, false, "connect_your_webeep_account_first_65f379"), (Shown.Lessons!.IsOn, Shown.Lessons.CanChange, Shown.Lessons.Detail));
        Account("connected");
        session.Published(EngineEventKind.Account);
        Assert.Equal((true, "needs_the_polimi_sign_in_see_account_without_it_33b2d4"), (Shown.Lessons.CanChange, Shown.Lessons.Detail));
        _folders.Clear();
        session.SetRecordings(true);
        Assert.Equal("RecordingsSetEnabled", Assert.Single(_folders)[.."RecordingsSetEnabled".Length]);
        Assert.False(Shown.Lessons.IsOn); // until the engine says so
        Recordings(true, "signingIn");
        session.Published(EngineEventKind.Settings);
        Assert.True(Shown.Lessons.IsOn);
    }

    [Fact]
    public void A_switch_that_the_engine_refuses_is_drawn_back()
    {
        var session = Session();
        session.Show(SettingsTab.Lessons);
        _running = false;
        int drawn = _drawn.Count;
        session.SetRecordings(false);
        Assert.Equal(drawn + 1, _drawn.Count);
    }

    [Theory]
    [InlineData("off", null, "turn_on_show_recorded_lectures_in_lessons_to_sig_bb408e")]
    [InlineData("signingIn", null, "signing_in_to_polimi_88d6d7")]
    [InlineData("needsSignIn", null, "polimi_sign_in_needed_lessons_stay_but_to_play_t_1bad45")]
    [InlineData("needsSignIn", "Il Politecnico non risponde.", "Il Politecnico non risponde.")]
    [InlineData("ready", null, "connected_726f71")]
    public void The_account_says_how_the_polimi_sign_in_is(string access, string? problem, string says)
    {
        Recordings(access != "off", access, problem);
        var session = Session();
        session.Show(SettingsTab.Account);
        Assert.Equal(says, Shown.Lessons!.AccessDetail);
        _folders.Clear();
        session.SignInToRecordings();
        Assert.StartsWith("RecordingsSignIn", Assert.Single(_folders));
    }

    private void Polimi(string access, string? email = null, string? expires = null, bool isOn = true, bool canForget = true, bool historyLeft = false, bool sessionLeft = false) =>
        Change(Model.Settings, "recordings", new JsonObject { ["isEnabled"] = isOn, ["access"] = access, ["signInProblem"] = null, ["enhancedAudio"] = null, ["email"] = email, ["sessionExpiresAt"] = expires, ["canForgetStudyData"] = canForget, ["studyDeletionFailed"] = historyLeft, ["sessionDeletionFailed"] = sessionLeft });

    private SettingsSession OnAccount()
    {
        var session = Session();
        session.Show(SettingsTab.Account);
        return session;
    }

    // The clock of the boards is 2026-12-02T09:43Z.
    [Theory]
    [InlineData("2026-12-10T09:43:00Z", SettingsRecordingsAccess.Ready, false, "connected_726f71")]
    [InlineData("2026-12-10T09:42:00Z", SettingsRecordingsAccess.Ready, true, "SettingsSessionExpiresOther 7")]
    [InlineData("2026-12-03T09:43:00Z", SettingsRecordingsAccess.Ready, true, "SettingsSessionExpiresOne 1")]
    [InlineData("2026-12-02T09:44:00Z", SettingsRecordingsAccess.Ready, true, "SettingsSessionExpiresSoon")]
    [InlineData("2026-12-02T09:43:00Z", SettingsRecordingsAccess.NeedsSignIn, false, "polimi_sign_in_needed_lessons_stay_but_to_play_t_1bad45")]
    [InlineData("2026-11-30T09:43:00Z", SettingsRecordingsAccess.NeedsSignIn, false, "polimi_sign_in_needed_lessons_stay_but_to_play_t_1bad45")]
    public void The_end_of_the_polimi_session_is_said_in_the_last_week(string end, SettingsRecordingsAccess access, bool expiring, string says)
    {
        Polimi("ready", expires: end);
        OnAccount();
        Assert.Equal((access, expiring, says), (Shown.Lessons!.Access, Shown.Lessons.Expiring, Shown.Lessons.AccessDetail));
    }

    [Fact]
    public void The_account_is_asked_for_each_time_its_page_appears()
    {
        var session = Session();
        Assert.Empty(_folders);
        session.Show(SettingsTab.Account);
        session.Published(EngineEventKind.Recordings);
        session.Activated(true);
        Assert.Equal("RecordingsShowAccount()", Assert.Single(_folders));
        session.Close();
        session.Open(_drawn.Add);
        Assert.Equal(2, _folders.Count);
        session.Close();
        session.Show(SettingsTab.Account); // the page is not there yet
        Assert.Equal(2, _folders.Count);
    }

    [Fact]
    public void The_address_is_shown_changed_and_removed()
    {
        Polimi("ready", "a@polimi.it");
        var session = OnAccount();
        Assert.Equal(("a@polimi.it", (string?)null, "to_recognise_the_recordings_courses_161e2b", true), (Shown.Polimi!.Draft, Shown.Polimi.Confirm, Shown.Polimi.Note, Shown.Polimi.CanEdit));
        _folders.Clear();
        session.TypeEmail(" b@polimi.it ");
        Assert.Equal(("confirm_da13d2", "SettingsEmailStays"), (Shown.Polimi.Confirm, Shown.Polimi.Note));
        session.ConfirmEmail();
        Assert.Equal("RecordingsSetEmail(b@polimi.it)", Assert.Single(_folders));
        Polimi("ready", "b@polimi.it");
        session.Published(EngineEventKind.Recordings);
        Assert.Equal(("b@polimi.it", (string?)null), (Shown.Polimi.Draft, Shown.Polimi.Confirm));
        session.TypeEmail("");
        Assert.Equal("remove_246bfd", Shown.Polimi.Confirm);
        _folders.Clear();
        session.ConfirmEmail();
        Assert.Equal("RecordingsSetEmail()", Assert.Single(_folders));
    }

    [Fact]
    public void What_was_typed_stays_when_it_is_not_valid_or_the_engine_speaks()
    {
        Polimi("ready", "a@polimi.it");
        var session = OnAccount();
        _native.Folders = (name, _) => name == "RecordingsSetEmail" ? Status.InvalidArgument : Status.Ok;
        session.TypeEmail("a@gmail.com");
        session.ConfirmEmail();
        Assert.Equal(("a@gmail.com", "a_polimi_address_is_needed_mail_polimi_it_or_pol_226405", (string?)null), (Shown.Polimi!.Draft, Shown.Polimi.Note, Shown.Polimi.Confirm));
        Polimi("ready", "c@polimi.it"); // the profile's came meanwhile
        session.Published(EngineEventKind.Recordings);
        Assert.Equal("a@gmail.com", Shown.Polimi.Draft);
        session.TypeEmail("a@gmail.co");
        Assert.Equal("confirm_da13d2", Shown.Polimi.Confirm);
        session.Show(SettingsTab.General);
        session.Show(SettingsTab.Account);
        Assert.Equal("c@polimi.it", Shown.Polimi.Draft);
    }

    [Fact]
    public void The_address_waits_for_the_account_and_needs_the_recordings()
    {
        Polimi("off");
        var session = OnAccount();
        Assert.False(Shown.Polimi!.CanEdit);
        Assert.Equal("sign_in_to_webeep_again_to_enter_the_address_5e9622", Shown.Polimi.Note);
        session.TypeEmail("a@polimi.it");
        Assert.Null(Shown.Polimi.Confirm);
        Polimi("off", isOn: false);
        session.Published(EngineEventKind.Recordings);
        Assert.False(Shown.Polimi.HasEmail);
        Change(Model.Settings, "moodleSite", "unipd-stem");
        session.Published(EngineEventKind.Settings);
        Assert.Null(Shown.Polimi);
    }

    private void User(long? id) => Change(Model.Account, "userId", id is { } user ? JsonValue.Create(user) : null);

    [Theory]
    [InlineData(1L, 2L)]
    [InlineData(null, 2L)]
    [InlineData(1L, null)]
    public void A_yes_for_one_account_does_nothing_for_another(long? asked, long? answered)
    {
        User(asked);
        var session = OnAccount();
        int done = 0;
        var yes = session.Guarded(() => done++);
        User(answered);
        yes();
        Assert.Equal(0, done);
        User(asked);
        yes();
        Assert.Equal(1, done);
        Assert.Equal(asked, Shown.User);
    }

    [Fact]
    public void The_typed_address_does_not_pass_to_another_account()
    {
        User(1);
        Polimi("ready", "a@polimi.it");
        var session = OnAccount();
        session.TypeEmail("mine@polimi.it");
        User(2);
        session.Published(EngineEventKind.Account);
        Assert.Equal("a@polimi.it", Shown.Polimi!.Draft);
        session.TypeEmail("mine@polimi.it");
        Polimi("off");
        session.Published(EngineEventKind.Recordings);
        Assert.Equal("", Shown.Polimi.Draft);
    }

    [Fact]
    public void The_account_is_asked_again_once_when_it_is_confirmed()
    {
        Polimi("off");
        var session = OnAccount();
        _folders.Clear();
        session.Published(EngineEventKind.Recordings);
        Polimi("ready");
        session.Published(EngineEventKind.Recordings);
        session.Published(EngineEventKind.Settings);
        session.Published(EngineEventKind.Recordings);
        Assert.Equal("RecordingsShowAccount()", Assert.Single(_folders));
        session.Show(SettingsTab.General);
        Polimi("off");
        session.Published(EngineEventKind.Settings);
        Polimi("ready");
        session.Published(EngineEventKind.Settings);
        Assert.Single(_folders);
        session.Show(SettingsTab.Account);
        Assert.Equal(2, _folders.Count);
    }

    [Fact]
    public void The_case_of_an_address_changes_nothing()
    {
        Polimi("ready", "a@polimi.it");
        var session = OnAccount();
        session.TypeEmail("A@Polimi.it");
        Assert.Null(Shown.Polimi!.Confirm);
    }

    [Fact]
    public void An_address_that_could_not_be_saved_can_be_tried_again()
    {
        Polimi("ready", "a@polimi.it");
        var session = OnAccount();
        _native.Folders = (name, _) => name == "RecordingsSetEmail" ? Status.Busy : Status.Ok;
        session.TypeEmail("b@polimi.it");
        session.ConfirmEmail();
        Assert.Equal(("b@polimi.it", "operation_failed_try_again_d9a59d", "confirm_da13d2"), (Shown.Polimi!.Draft, Shown.Polimi.Note, Shown.Polimi.Confirm));
    }

    [Fact]
    public void The_study_data_is_forgotten_only_when_the_engine_can()
    {
        Polimi("off", isOn: false, canForget: false);
        var session = OnAccount();
        Assert.Equal((false, "connect_your_webeep_account_first_65f379"), (Shown.Polimi!.CanForget, Shown.Polimi.ForgetDetail));
        Polimi("off", isOn: false);
        session.Published(EngineEventKind.Recordings);
        Assert.Equal((true, "SettingsStudyDataLocal"), (Shown.Polimi.CanForget, Shown.Polimi.ForgetDetail));
        _folders.Clear();
        session.ForgetStudyData();
        Assert.Equal(["RecordingsForgetStudyData()", "RecordingsRefresh(0, False)"], _folders);
        _folders.Clear();
        _native.Folders = (name, _) => { _folders.Add(name); return Status.State; };
        session.ForgetStudyData();
        Assert.Equal("RecordingsForgetStudyData", Assert.Single(_folders));
    }

    [Fact]
    public void What_could_not_be_deleted_is_said_and_tried_again()
    {
        Polimi("ready");
        var session = OnAccount();
        Assert.Null(Shown.Leftovers);
        Polimi("ready", historyLeft: true, sessionLeft: true);
        session.Published(EngineEventKind.Recordings);
        Assert.Equal(new SettingsLeftovers(History: true, Session: true, CanRetrySession: false), Shown.Leftovers);
        Polimi("off", isOn: false, historyLeft: true, sessionLeft: true);
        session.Published(EngineEventKind.Recordings);
        Assert.Equal(new SettingsLeftovers(History: true, Session: true, CanRetrySession: true), Shown.Leftovers);
        _folders.Clear();
        session.RetryStudyDeletion();
        session.RetrySessionDeletion();
        Assert.Equal(["RecordingsRetryStudyDeletion()", "RecordingsRetrySessionDeletion()"], _folders);
        Polimi("off", isOn: false);
        session.Published(EngineEventKind.Recordings);
        Assert.Null(Shown.Leftovers);
    }

    /// <summary>The files are on this PC whatever the account is now.</summary>
    [Fact]
    public void What_could_not_be_deleted_is_said_with_another_university_too()
    {
        Polimi("off", isOn: false, sessionLeft: true);
        Change(Model.Settings, "moodleSite", "unipd-stem");
        OnAccount();
        Assert.Null(Shown.Polimi);
        Assert.Equal(new SettingsLeftovers(History: false, Session: true, CanRetrySession: true), Shown.Leftovers);
    }

    [Fact]
    public void Another_university_has_no_recordings()
    {
        Change(Model.Settings, "moodleSite", "unipd-stem");
        var session = Session();
        session.Show(SettingsTab.Lessons);
        Assert.Null(Shown.Lessons);
    }

    [Fact]
    public void The_player_keeps_its_choices()
    {
        var session = Session();
        session.Show(SettingsTab.Lessons);
        session.SetPlayer(new(1.5, false));
        Assert.Equal(new PlayerPreferences(1.5, false), Shown.Options.Player);
        Assert.Equal(new PlayerPreferences(1, false), PlayerPreferences.Known(new(7, false)));
        Assert.Equal(("1,5×", "1×", "1.25×"), (PlayerPreferences.Label(1.5, CultureInfo.GetCultureInfo("it-IT")), PlayerPreferences.Label(1, CultureInfo.InvariantCulture), PlayerPreferences.Label(1.25, CultureInfo.InvariantCulture)));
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

    /// <summary>The engine calls it "not connected", but the token is still on this PC: signing out is the way out.</summary>
    [Fact]
    public void A_saved_credential_that_cannot_be_read_can_be_signed_out_of()
    {
        Account("notConnected");
        Change(Model.SyncStatus, "phase", "failed");
        Change(Model.SyncStatus, "failure", JsonNode.Parse("""{"kind":"credentialUnavailable","message":null}"""));
        int calls = 0;
        _native.SignOut = () => { calls++; return Status.Ok; };
        var session = Session();
        session.Show(SettingsTab.Account);
        Assert.Equal((true, "beepbar_can_t_save_or_read_the_local_credential_3d29dd", 0), (Shown.Account!.CanSignOut, Shown.Account.Detail, calls));
        Assert.Equal("sign_in_30c4f4", Shown.Account.SignIn);
        session.SignOut();
        Assert.Equal(1, calls);

        Account("notConnected", feedback: "Impossibile eliminare il token."); // not deleted: it can be tried again
        session.Published(EngineEventKind.Account);
        Assert.Equal((true, "Impossibile eliminare il token."), (Shown.Account.CanSignOut, Shown.Account.Detail));

        Account("notConnected");
        Change(Model.SyncStatus, "phase", "loginRequired"); // what the engine publishes once the token is gone
        Change(Model.SyncStatus, "failure", null);
        session.Published(EngineEventKind.Account);
        Assert.Equal((false, "no_account_connected_2b935b"), (Shown.Account.CanSignOut, Shown.Account.Detail));
    }

    private const string NotVerified = "the_platform_couldn_t_be_verified_try_again_late_0d0e99";

    private void Check(string? result, string state = "connected", string? feedback = null)
    {
        Account(state, feedback: feedback);
        Change(Model.Account, "credentialCheck", result);
    }

    [Theory]
    [InlineData("verified", "connected", "connected_726f71")]
    [InlineData("rejected", "expired", "sign_in_expired_dd5e20")]
    [InlineData("failed", "expired", "the_platform_couldn_t_be_verified_try_again_late_0d0e99")]
    [InlineData(null, "connected", "connected_726f71")]
    public void Verify_asks_the_site_and_says_how_it_went(string? result, string state, string detail)
    {
        Account(state);
        int calls = 0;
        _native.Verify = () => { calls++; return Status.Ok; };
        var session = Session();
        session.Show(SettingsTab.Account);
        session.Verify();
        Check("running", state);
        session.Published(EngineEventKind.Account);
        Assert.Equal((1, true, "verifying_account_836698"), (calls, Shown.Account!.IsBusy, Shown.Account.Detail));
        Check(result, state);
        session.Published(EngineEventKind.Account);
        Assert.Equal((false, detail), (Shown.Account.IsBusy, Shown.Account.Detail));
    }

    [Fact]
    public void An_older_failed_check_is_not_said_again()
    {
        Check("failed");
        var session = Session();
        session.Show(SettingsTab.Account);
        Assert.Equal("connected_726f71", Shown.Account!.Detail);
        session.Verify(); // the engine has not started yet
        Assert.Equal((true, "verifying_account_836698"), (Shown.Account.IsBusy, Shown.Account.Detail));
        session.Published(EngineEventKind.Account); // it failed at once: the start was never seen
        Assert.Equal((false, NotVerified), (Shown.Account.IsBusy, Shown.Account.Detail));
        RunEnded(session, "completed"); // a sync that went well knows better
        Assert.Equal("connected_726f71", Shown.Account.Detail);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void A_check_that_fails_is_said_also_after_a_sync_ended_or_the_page_changed_during_it(bool sync)
    {
        Account("connected");
        var session = Session();
        session.Show(SettingsTab.Account);
        session.Verify();
        Check("running");
        session.Published(EngineEventKind.Account);
        if (sync) RunEnded(session, "completed");
        else
        {
            session.Show(SettingsTab.General);
            session.Show(SettingsTab.Account);
        }
        Assert.Equal("verifying_account_836698", Shown.Account!.Detail);
        Check("failed");
        session.Published(EngineEventKind.Account);
        Assert.Equal(NotVerified, Shown.Account.Detail);
    }

    private void RunEnded(SettingsSession session, string outcome)
    {
        Change(Model.SyncStatus, "recentRuns", JsonNode.Parse($$"""[{"operationId":"1","trigger":"manual","outcome":"{{outcome}}"}]"""));
        session.Published(EngineEventKind.RunEnded);
    }

    [Theory]
    [InlineData("serviceFailure")]
    [InlineData("cancelled")]
    public void A_sync_that_did_not_get_through_leaves_the_failed_check(string outcome)
    {
        var session = Session();
        session.Show(SettingsTab.Account);
        session.Verify();
        Check("failed");
        session.Published(EngineEventKind.Account);
        RunEnded(session, outcome);
        Assert.Equal(NotVerified, Shown.Account!.Detail);
    }

    [Theory]
    [InlineData("failed", NotVerified)]
    [InlineData("rejected", "sign_in_expired_dd5e20")]
    public void A_check_says_its_own_outcome_and_not_an_older_failure(string result, string detail)
    {
        const string older = "Il token ricevuto non è valido.";
        Account("expired", feedback: older);
        var session = Session();
        session.Show(SettingsTab.Account);
        Assert.Equal(older, Shown.Account!.Detail);
        session.Verify();
        Check(result, "expired", older);
        session.Published(EngineEventKind.Account);
        Assert.Equal(detail, Shown.Account.Detail);
        session.SignOut(); // what goes wrong now is newer than the check
        session.Published(EngineEventKind.Account);
        Assert.Equal(older, Shown.Account.Detail);
    }

    [Fact]
    public void A_sign_in_that_expires_after_a_failed_check_says_so()
    {
        Account("connected");
        var session = Session();
        session.Show(SettingsTab.Account);
        session.Verify();
        Check("failed");
        session.Published(EngineEventKind.Account);
        Check("failed", "expired");
        session.Published(EngineEventKind.Account);
        Assert.Equal("sign_in_expired_dd5e20", Shown.Account!.Detail);
    }

    [Fact]
    public void Verify_reads_again_a_credential_that_could_not_be_read()
    {
        Account("notConnected");
        Change(Model.SyncStatus, "phase", "failed");
        Change(Model.SyncStatus, "failure", JsonNode.Parse("""{"kind":"credentialUnavailable","message":null}"""));
        var session = Session();
        session.Show(SettingsTab.Account);
        session.Verify();
        Check("failed", "notConnected"); // still not readable
        session.Published(EngineEventKind.Account);
        Assert.Equal((true, "beepbar_can_t_save_or_read_the_local_credential_3d29dd"), (Shown.Account!.CanSignOut, Shown.Account.Detail));

        session.Verify();
        Check("verified");
        Change(Model.SyncStatus, "phase", "ready");
        Change(Model.SyncStatus, "failure", null);
        session.Published(EngineEventKind.Account);
        Assert.Equal((true, "connected_726f71"), (Shown.Account.CanSignOut, Shown.Account.Detail));
    }

    [Fact]
    public void A_check_refused_during_a_move_of_folders_says_so()
    {
        Account("connected");
        _native.Verify = () => Status.Busy;
        var session = Session();
        session.Show(SettingsTab.Account);
        session.Verify();
        Assert.Equal("another_operation_is_running_on_the_folder_try_a_8fbae6", Shown.Account!.Detail);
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
    public void Another_university_can_be_chosen_until_there_is_an_account()
    {
        List<string> sent = [];
        int status = Status.Ok;
        _native.SetSite = site => { sent.Add(site); return status; };
        Account("notConnected");
        var session = Session();
        session.Show(SettingsTab.Account);
        Assert.Equal("polimi", Shown.Account!.Site!.Id);
        Assert.True(session.ChooseSite("polimi"));
        Assert.Empty(sent);
        Assert.True(session.ChooseSite("unito-medicina"));
        Assert.Equal(("unito-medicina", 1), (Assert.Single(sent), _left)); // the page of the university before goes away
        Assert.Equal("polimi", Shown.Account!.Site!.Id); // until the engine says so
        Change(Model.Settings, "moodleSite", "unito-medicina");
        session.Published(EngineEventKind.Settings);
        Assert.Equal(("unito-medicina", "Medicina"), (Shown.Account!.Site!.Id, Shown.Account.Name));
        status = Status.State;
        Assert.False(session.ChooseSite("polimi"));
        Assert.Equal((1, "beepbar_can_t_save_or_read_the_local_credential_3d29dd"), (_left, Shown.Account!.Detail)); // the saved credential cannot be read
        session.Published(EngineEventKind.Account);
        Assert.Equal("no_account_connected_2b935b", Shown.Account!.Detail);
        status = Status.Busy;
        Assert.False(session.ChooseSite("polimi"));
        Assert.Equal("another_operation_is_running_on_the_folder_try_a_8fbae6", Shown.Account!.Detail); // why it went back
        session.Published(EngineEventKind.Courses); // the folder change has ended
        Assert.Equal("no_account_connected_2b935b", Shown.Account!.Detail);
        Assert.False(session.ChooseSite("polimi"));
        session.Close();
        session.Open(_drawn.Add);
        Assert.Equal("no_account_connected_2b935b", Shown.Account!.Detail);
        status = Status.Ok;
        Assert.True(session.ChooseSite("polimi"));
        Assert.Equal("no_account_connected_2b935b", Shown.Account!.Detail);
    }

    [Fact]
    public void Settings_that_cannot_be_read_are_not_a_choice_of_the_first_university()
    {
        Account("notConnected");
        var session = Session();
        session.Show(SettingsTab.Account);
        _documents[(Model.Settings, 0)] = "{";
        session.SignIn();
        Assert.Empty(_signIns);
        Assert.Null(Shown.Account!.Site);
    }

    [Fact]
    public void A_token_is_for_the_site_that_the_engine_has_now()
    {
        var sites = MoodleSites.Of(_engine);
        Assert.True(MoodleSites.IsChosen(_engine, sites.With("polimi")!));
        Change(Model.Settings, "moodleSite", "unito-medicina"); // before any page has heard of it
        Assert.False(MoodleSites.IsChosen(_engine, sites.With("polimi")!));
        Assert.True(MoodleSites.IsChosen(_engine, sites.With("unito-medicina")!));
        Assert.False(MoodleSites.IsChosen(null, sites.With("polimi")!));
    }

    [Fact]
    public void A_site_that_this_version_does_not_know_is_not_signed_in_to()
    {
        Change(Model.Settings, "moodleSite", "a-university-of-tomorrow");
        Account("notConnected");
        var session = Session();
        session.Show(SettingsTab.Account);
        session.SignIn();
        Assert.Empty(_signIns);
        Assert.Null(Shown.Account!.Site);
        Assert.Equal("SettingsSignInFailed", Shown.Account.Detail);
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
