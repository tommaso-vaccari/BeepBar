using System.Globalization;
using System.Text.Json.Nodes;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>What the panel does with clicks and events, without a window.</summary>
public sealed class PanelSessionTests : IDisposable
{
    private readonly string _folder = Directory.CreateTempSubdirectory("beepbar-panel-").FullName;
    private readonly Dictionary<(int Model, long Argument), string> _documents = Documents("WinTray");
    private readonly List<PanelAction> _performed = [];
    private readonly List<PanelContent> _shown = [];
    private readonly Engine _engine;
    private bool _performs = true;
    private int _hidden;
    /// <summary>What the engine was asked to do with the lessons.</summary>
    private readonly List<string> _asked = [];
    private int _answer = Status.Ok;
    /// <summary>The session asks for the engine once for each read.</summary>
    private int _reads;

    public PanelSessionTests() =>
        _engine = Engine.Create(new FixtureNative(_documents)
        {
            Folders = (name, arguments) => { _asked.Add($"{name} {string.Join(' ', arguments)}".TrimEnd()); return _answer; },
        }, new FakeDispatcher(), new ParityClock(), "{}", out _)!;

    public void Dispose()
    {
        _engine.Dispose();
        Directory.Delete(_folder, recursive: true);
    }

    private static Dictionary<(int, long), string> Documents(string board)
    {
        using var json = typeof(PanelSessionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json).Documents(board);
    }

    private string Preferences => Path.Combine(_folder, "new", "panel.json");
    private PanelContent Shown => _shown[^1];

    private PanelSession Session(Func<Engine?>? engine = null)
    {
        var builder = new PanelModelBuilder(key => key == "LanguageTag" ? "it-IT" : key, CultureInfo.InvariantCulture, new ParityClock());
        var session = new PanelSession(engine ?? (() => { _reads++; return _engine; }), builder, () => PanelPreferences.Load(Preferences), look => look.Save(Preferences), action => { _performed.Add(action); return _performs; }, () => _hidden++);
        session.Changed += _shown.Add;
        return session;
    }

    private PanelSession Opened()
    {
        var session = Session();
        session.Open();
        return session;
    }

    /// <summary>The engine ends a tick or an «Annulla».</summary>
    private void Ended(PanelSession session, bool saved = true, bool done = true)
    {
        HomeFixtures.Ticked(_documents, "l101-15", saved, done: done);
        session.Published(EngineEventKind.Recordings);
    }

    private void Show(string board)
    {
        foreach (var (key, json) in Documents(board)) _documents[key] = json;
    }

    [Fact]
    public void Nothing_is_read_or_drawn_while_the_panel_is_closed()
    {
        var session = Session();
        session.Published(EngineEventKind.Courses);
        session.Open();
        session.Close();
        int reads = _reads;
        session.Published(EngineEventKind.Courses);
        Assert.Single(_shown);
        Assert.Equal(reads, _reads);
    }

    [Fact]
    public void A_course_is_read_again_when_courses_change_but_not_for_the_progress_of_a_sync()
    {
        var session = Opened();
        session.Toggle(Shown.Model.Courses[1]);
        string first = Shown.Detail!.Main!.Text;
        _documents[(Model.Course, 102)] = _documents[(Model.Course, 102)].Replace("MPI collective", "OpenMP");
        session.Published(EngineEventKind.SyncStatus);
        Assert.Equal(first, Shown.Detail!.Main!.Text);
        session.Published(EngineEventKind.Courses);
        Assert.NotEqual(first, Shown.Detail!.Main!.Text);
    }

    [Fact]
    public void An_event_updates_the_open_panel()
    {
        var session = Opened();
        Show("WinTraySyncing");
        session.Published(EngineEventKind.SyncStatus);
        Assert.Equal(PanelButton.Stop, Shown.Model.Header.Button);
    }

    [Fact]
    public void The_progress_of_a_sync_reads_the_tray_and_the_sync_and_home_only_when_the_state_changes() // #918 A14-F05
    {
        var session = Opened();
        _reads = 0;
        session.Published(EngineEventKind.SyncStatus);
        Assert.Equal(2, _reads);
        Show("WinTraySyncing");
        _reads = 0;
        session.Published(EngineEventKind.SyncStatus);
        Assert.Equal(3, _reads);
        _reads = 0;
        session.Published(EngineEventKind.SyncStatus);
        Assert.Equal(2, _reads);
    }

    [Fact]
    public void One_course_is_open_at_a_time_and_a_second_click_closes_it()
    {
        var session = Opened();
        session.Toggle(Shown.Model.Courses[0]);
        Assert.Equal((101L, true), (Shown.Expanded, Shown.Detail is not null));
        session.Toggle(Shown.Model.Courses[1]);
        Assert.Equal(102, Shown.Expanded);
        session.Toggle(Shown.Model.Courses[1]);
        Assert.Equal((null, null), (Shown.Expanded, Shown.Detail));
        Assert.Empty(_performed);
    }

    [Fact]
    public void A_finished_course_opens_its_page()
    {
        Show("WinTrayCaughtUp");
        var session = Opened();
        session.Toggle(Shown.Model.Courses[0]);
        Assert.Equal([new PanelAction(PanelCommand.OpenCourse, 101)], _performed);
        Assert.Equal((null, 1), (Shown.Expanded, _hidden));
    }

    [Fact]
    public void An_open_course_that_is_finished_or_gone_closes()
    {
        var session = Opened();
        session.Toggle(Shown.Model.Courses[1]);
        Show("WinTrayCaughtUp");
        session.Published(EngineEventKind.Courses);
        Assert.Null(Shown.Expanded);
    }

    [Fact]
    public void Sync_and_stop_keep_the_panel_open_and_the_rest_closes_it_first()
    {
        var session = Opened();
        session.Perform(new(PanelCommand.Sync));
        session.Perform(new(PanelCommand.Stop));
        Assert.Equal(0, _hidden);
        foreach (var command in Enum.GetValues<PanelCommand>().Except([PanelCommand.Sync, PanelCommand.Stop, PanelCommand.MarkDone, PanelCommand.Undo]))
        {
            int before = _hidden;
            session.Perform(new(command));
            Assert.Equal((before + 1, command), (_hidden, _performed[^1].Command));
        }
    }

    [Fact]
    public void A_mark_can_be_undone_until_the_panel_closes()
    {
        var session = Opened();
        PanelLink? Mark() => Assert.IsType<PanelLesson>(Shown.Model.Hero).Mark;
        session.Perform(Mark()!.Action);
        Assert.Equal(PanelCommand.MarkDone, Mark()!.Action.Command); // accepted is not saved (#918 P2-1)
        Ended(session);
        Assert.Equal(new PanelAction(PanelCommand.Undo, 101, "l101-15"), Mark()!.Action);
        session.Perform(Mark()!.Action);
        Assert.Equal(PanelCommand.MarkDone, Mark()!.Action.Command);
        Ended(session, done: false);

        session.Perform(Mark()!.Action);
        Ended(session);
        session.Close();
        session.Open();
        Assert.Equal(PanelCommand.MarkDone, Mark()!.Action.Command);
        Assert.Equal(0, _hidden);
    }

    [Fact]
    public void A_mark_that_is_not_saved_leaves_the_row_as_it_is() // #918 P2-1
    {
        var session = Opened();
        session.Perform(new(PanelCommand.MarkDone, 101, "l101-15"));
        Ended(session, saved: false);
        Assert.Equal(PanelCommand.MarkDone, Assert.IsType<PanelLesson>(Shown.Model.Hero).Mark!.Action.Command);
        Assert.Equal(0, _hidden);
    }

    [Fact]
    public void A_mark_that_was_not_made_offers_no_undo()
    {
        _performs = false;
        var session = Opened();
        session.Perform(new(PanelCommand.MarkDone, 101, "l101-15"));
        Assert.Equal(PanelCommand.MarkDone, Assert.IsType<PanelLesson>(Shown.Model.Hero).Mark!.Action.Command);
        Assert.Equal(1, _hidden);
    }

    [Fact]
    public void A_refused_undo_keeps_the_panel_and_the_offer()
    {
        var session = Opened();
        session.Perform(new(PanelCommand.MarkDone, 101, "l101-15"));
        Ended(session);
        _performs = false;
        session.Perform(new(PanelCommand.Undo, 101, "l101-15"));
        Assert.Equal(PanelCommand.Undo, Assert.IsType<PanelLesson>(Shown.Model.Hero).Mark!.Action.Command);
        Assert.Equal(0, _hidden);
    }

    [Fact]
    public void The_layout_is_remembered()
    {
        var session = Opened();
        Assert.False(Shown.Look.Grid);
        session.SetGrid(true);
        Assert.True(Shown.Look.Grid);
        Session().Open();
        Assert.True(Shown.Look.Grid);
    }

    [Fact]
    public void The_settings_change_the_panel_while_it_is_closed_and_while_it_is_open()
    {
        var session = Session();
        session.SetPreferences(session.Preferences with { Progress = PanelProgress.Pie });
        session.Open();
        Assert.Equal(PanelProgress.Pie, Shown.Look.Progress);
        session.SetPreferences(new(Grid: true));
        Assert.Equal((new PanelPreferences(Grid: true), new PanelPreferences(Grid: true)), (Shown.Look, Session().Preferences));
    }

    [Theory]
    [InlineData("not json")]
    [InlineData("null")]
    [InlineData("""{"Grid":true,"Progress":9}""")]
    public void Unreadable_preferences_are_the_defaults(string text)
    {
        string path = Path.Combine(_folder, "panel.json");
        File.WriteAllText(path, text);
        Assert.Equal(new PanelPreferences(), PanelPreferences.Load(path));
        Assert.Equal(new PanelPreferences(), PanelPreferences.Load(Path.Combine(_folder, "missing", "panel.json")));
    }

    [Fact]
    public void Without_an_engine_the_panel_is_empty_but_open()
    {
        Session(() => null).Open();
        Assert.Equal(("BeepBar", 0, null), (Shown.Model.Header.Title, Shown.Model.Courses.Count, Shown.Model.Hero));
    }

    // ----- The lists of the lessons (#933) -----

    private const string Lookup = "RecordingsRefresh 0 False";

    private void Change(int model, Action<JsonNode> change)
    {
        var document = JsonNode.Parse(_documents[(model, 0)])!;
        change(document);
        _documents[(model, 0)] = document.ToJsonString();
    }

    private void Lessons(string state) => Change(Model.Home, home => home["cards"]![0]!["lessonsState"] = state);
    private void Access(string access) => Change(Model.Settings, settings => settings["recordings"]!["access"] = access);

    [Fact]
    public void Opening_the_panel_asks_for_nothing_it_has()
    {
        Opened();
        Lessons("failed"); // not tried again from here: the panel opens many times a day
        Opened();
        Assert.Empty(_asked);
    }

    [Fact]
    public void A_list_that_is_not_there_is_asked_for_once_per_opening()
    {
        Lessons("loading");
        var session = Opened();
        Assert.Equal([Lookup], _asked);
        foreach (int kind in (int[])[EngineEventKind.Recordings, EngineEventKind.Courses, EngineEventKind.Settings, EngineEventKind.SyncStatus])
            session.Published(kind);
        session.SetGrid(true);
        Assert.Single(_asked);
        session.Close();
        session.Open();
        Assert.Equal([Lookup, Lookup], _asked);
    }

    [Fact]
    public void The_panel_asks_only_while_the_archive_can_answer()
    {
        Lessons("loading");
        Access("signingIn");
        var session = Opened();
        foreach (string access in (string[])["needsSignIn", "off"])
        {
            Access(access);
            session.Published(EngineEventKind.Recordings);
        }
        Assert.Empty(_asked);
        Access("ready");
        session.Published(EngineEventKind.Recordings);
        Assert.Equal([Lookup], _asked);
    }
}
