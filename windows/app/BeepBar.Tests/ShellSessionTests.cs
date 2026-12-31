using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>What the main window shows around its pages, and where clicks lead, without a window.</summary>
public sealed class ShellSessionTests : IDisposable
{
    private static readonly Dictionary<string, string> Italian = Texts("it");

    private static Dictionary<string, string> Texts(string language) =>
        XDocument.Load(Path.Combine(AppContext.BaseDirectory, $"Resources.{language}.resw")).Root!.Elements("data")
            .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);

    private readonly Dictionary<(int Model, long Argument), string> _documents = Documents("WinShortcuts");
    private readonly List<ShellContent> _shown = [];
    private readonly Engine _engine;
    private int _reads, _generation = 100;

    public ShellSessionTests() => _engine = Engine.Create(new FixtureNative(_documents), new FakeDispatcher(), new ParityClock(), "{}", out _)!;

    public void Dispose() => _engine.Dispose();

    private static Dictionary<(int, long), string> Documents(string board)
    {
        using var json = typeof(ShellSessionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json).Documents(board);
    }

    private ShellSession Session(bool engine = true)
    {
        var builder = new ShellModelBuilder(new EngineText(key => Italian[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock()));
        var session = new ShellSession(() => { _reads++; return engine ? _engine : null; }, builder);
        session.Changed += _shown.Add;
        session.Open();
        return session;
    }

    private ShellContent Shown => _shown[^1];

    /// <summary>Changes one model as the engine would, and says so.</summary>
    private void Publish(ShellSession session, int model, int kind, Action<JsonObject> change)
    {
        var document = JsonNode.Parse(_documents[(model, 0)])!.AsObject();
        change(document);
        _documents[(model, 0)] = document.ToJsonString();
        _generation++;
        foreach (int each in (int[])[Model.News, Model.Tray]) // every document has the number of the last change
        {
            document = JsonNode.Parse(_documents[(each, 0)])!.AsObject();
            document["generation"] = _generation;
            _documents[(each, 0)] = document.ToJsonString();
        }
        session.Published(kind);
    }

    /// <summary>The Mac's rule (#384), now the engine's (#933): opening a course or What's New says so, and so does a
    /// result that arrives with the page open. The tour only walks past.</summary>
    [Fact]
    public void Opening_a_course_or_whats_new_reads_its_file_news()
    {
        var marked = new List<long>();
        var native = new FixtureNative(_documents) { Folders = (name, args) => { if (name == nameof(IBeepbarNative.NewsMarkSeen)) marked.Add((long)args[0]!); return Status.Ok; } };
        using var engine = Engine.Create(native, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
        var session = new ShellSession(() => engine, new ShellModelBuilder(new EngineText(key => Italian[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock())));
        session.Open();
        Assert.Empty(marked); // Home reads nothing
        session.Go(ShellPage.Course(101));
        session.Published(EngineEventKind.SyncStatus);
        Assert.Equal([101L], marked);
        session.Published(EngineEventKind.RunEnded);
        session.Go(new(ShellPageKind.News));
        session.Go(new(ShellPageKind.Settings));
        session.Published(EngineEventKind.RunEnded);
        session.Replace(ShellPage.Course(102));
        Assert.Equal([101L, 101L, 0L], marked);
        session.Close();
        session.Published(EngineEventKind.RunEnded);
        Assert.Equal(3, marked.Count);
    }

    [Fact]
    public void Once_whats_new_was_opened_its_badge_counts_only_the_lessons()
    {
        var session = Session();
        Publish(session, Model.Tray, EngineEventKind.SyncStatus, tray => tray["fileNewsSeen"] = true);
        Assert.Equal(4, Shown.Model.News);
    }

    [Fact]
    public void The_navigation_lists_the_courses_with_what_is_new()
    {
        Session();
        Assert.Equal(["NAML 4", "AMSC 2", "PC 0", "NMPDE 2"], Shown.Model.Courses.Select(course => $"{course.ShortName} {course.New}"));
        Assert.Equal(["Fisica Tecnica", "Economia e organizzazione aziendale"], Shown.Model.Unsynced.Select(course => course.Name));
        Assert.Equal((9, 3), (Shown.Model.News, Shown.Model.ToResolve));
        Assert.Equal(("Fabio Zorloni", "FZ"), (Shown.Model.AccountName, Shown.Model.Initials));
    }

    [Fact]
    public void A_retry_after_midnight_has_only_its_time()
    {
        foreach (var (key, json) in Documents("WinTrayIncomplete")) _documents[key] = json;
        var tray = JsonNode.Parse(_documents[(Model.Tray, 0)])!;
        tray["nextAutomaticRun"] = "2026-12-02T23:10:00Z";
        _documents[(Model.Tray, 0)] = tray.ToJsonString();
        Session();
        Assert.Equal("Incompleta · riprovo alle 00:10", Shown.Model.Sync.Line);
    }

    [Fact]
    public void A_sync_of_another_day_has_no_time_of_today()
    {
        var tray = JsonNode.Parse(_documents[(Model.Tray, 0)])!;
        tray["lastSyncAt"] = "2026-11-30T09:42:00Z";
        _documents[(Model.Tray, 0)] = tray.ToJsonString();
        Session();
        Assert.Equal("Aggiornato 30 nov 10:42", Shown.Model.Sync.Line);
    }

    [Theory]
    [InlineData("WinTray", "Ok", "Aggiornato alle 10:42", false, true)]
    [InlineData("WinTraySyncing", "Syncing", "Sincronizzazione…", true, true)]
    [InlineData("WinTrayPending", "Warning", "Aggiornato alle 10:42", false, true)]
    [InlineData("WinTrayPolimi", "Ok", "Aggiornato alle 10:42", false, true)]
    [InlineData("WinTrayWebeep", "Warning", "Accesso a WeBeep scaduto", false, true)]
    [InlineData("WinTrayOffline", "Paused", "Offline · riprovo", false, true)]
    [InlineData("WinTraySaver", "Paused", "In pausa · Risparmio dati", false, true)]
    [InlineData("WinTrayIncomplete", "Warning", "Incompleta · riprovo alle 11:42", false, true)]
    [InlineData("WinTrayNoFolder", "Warning", "Manca la cartella", false, false)]
    [InlineData("WinTrayNoRec", "Ok", "Aggiornato alle 10:42", false, true)]
    public void The_sync_line_is_the_Macs(string board, string tone, string line, bool stop, bool enabled)
    {
        foreach (var (key, json) in Documents(board)) _documents[key] = json;
        Session();
        var sync = Shown.Model.Sync;
        Assert.Equal((tone, line, stop, enabled), (sync.Tone.ToString(), sync.Line, sync.ShowsStop, sync.ButtonEnabled));
    }

    [Fact]
    public void A_sync_that_is_stopping_cannot_be_stopped_again()
    {
        var session = Session();
        Publish(session, Model.Tray, EngineEventKind.SyncStatus, tray => (tray["icon"], tray["shellState"], tray["canStop"]) = ("cancelling", "syncing", true));
        Assert.Equal((true, false), (Shown.Model.Sync.ShowsStop, Shown.Model.Sync.ButtonEnabled));
    }

    [Fact]
    public void Each_page_has_its_title()
    {
        var session = Session();
        Assert.Equal("Home", Shown.Title);
        session.Go(ShellPage.Course(102));
        Assert.Equal("Advanced Methods for Scientific Computing", Shown.Title);
        session.Go(new(ShellPageKind.News));
        Assert.Equal("Novità", Shown.Title);
        session.Go(new(ShellPageKind.Settings));
        Assert.Equal(("Impostazioni", true), (Shown.Title, Shown.CanGoBack));
        session.Back();
        Assert.Equal("Novità", Shown.Title);
    }

    [Fact]
    public void A_course_keeps_its_whole_name_when_it_is_synced_and_takes_the_one_the_user_gives()
    {
        var session = Session();
        string Label() => Shown.Model.Courses.Concat(Shown.Model.Unsynced).Single(course => course.Id == 101).Label;
        foreach (bool synced in new[] { false, true })
        {
            Publish(session, Model.Courses, EngineEventKind.Courses, courses => courses["courses"]![0]!["isEnabled"] = synced);
            Assert.Equal("Numerical Analysis for Machine Learning", Label());
        }
        Publish(session, Model.Courses, EngineEventKind.Courses, courses => courses["courses"]![0]!["sidebarName"] = "Analisi (Rossi)");
        Assert.Equal("Analisi (Rossi)", Label());
        Assert.Single(session.Search("rossi"));
    }

    [Fact]
    public void A_course_that_stops_syncing_while_open_gives_way_to_Home()
    {
        var session = Session();
        session.Go(ShellPage.Course(101));
        Publish(session, Model.Courses, EngineEventKind.Courses, courses => courses["courses"]![0]!["isEnabled"] = false);
        Assert.Equal((ShellPage.Home, "Home"), (Shown.Page, Shown.Title));
        Assert.Equal(["AMSC", "PC", "NMPDE"], Shown.Model.Courses.Select(course => course.ShortName));
    }

    [Fact]
    public void The_watchlist_belongs_to_Polimi()
    {
        var session = Session();
        Assert.True(Shown.Model.HasWatchlist);
        session.Go(new(ShellPageKind.Watchlist));
        Publish(session, Model.Settings, EngineEventKind.Settings, settings => settings["moodleSite"] = "unipd-stem");
        Assert.Equal((false, ShellPage.Home), (Shown.Model.HasWatchlist, Shown.Page));
    }

    [Fact]
    public void The_watchlist_needs_the_recordings_and_counts_its_lessons()
    {
        var session = Session();
        session.Go(new(ShellPageKind.Watchlist));
        Assert.Equal(0, Shown.Model.InWatchlist);
        var lessons = new ParityFixtures(typeof(ShellSessionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!).Documents("WinWatchlist")[(Model.Watchlist, 0)];
        Publish(session, Model.Watchlist, EngineEventKind.Recordings, watchlist => (watchlist["lessons"], watchlist["remainingText"]) = (JsonNode.Parse(lessons)!["lessons"]!.DeepClone(), "~6 h"));
        Assert.Equal(5, Shown.Model.InWatchlist);
        Publish(session, Model.Watchlist, EngineEventKind.Recordings, watchlist => (watchlist["lessons"], watchlist["remainingText"]) = (new JsonArray(watchlist["lessons"]![0]!.DeepClone()), null));
        Assert.Equal(1, Shown.Model.InWatchlist);
        Publish(session, Model.Settings, EngineEventKind.Recordings, settings => settings["recordings"]!["isEnabled"] = false);
        Assert.Equal((false, ShellPage.Home), (Shown.Model.HasWatchlist, Shown.Page));
    }

    /// <summary>The button of Home comes and goes with this alone: the page itself has nothing new to draw (#911).</summary>
    [Fact]
    public void A_lesson_can_be_added_while_the_watchlist_takes_one()
    {
        var session = Session();
        void Set(bool can) => Publish(session, Model.Watchlist, EngineEventKind.Recordings, watchlist => watchlist["canAddLessons"] = can);
        Set(true);
        Assert.True(Shown.Model.CanAddLesson);
        Set(false);
        Assert.False(Shown.Model.CanAddLesson);
        Set(true);
        Publish(session, Model.Settings, EngineEventKind.Settings, settings => settings["moodleSite"] = "unipd-stem");
        Assert.False(Shown.Model.CanAddLesson);
    }

    [Fact]
    public void The_digits_4_to_9_open_the_courses_in_order()
    {
        var session = Session();
        session.OpenCourse(1);
        Assert.Equal(ShellPage.Course(102), Shown.Page);
        session.OpenCourse(4); // only four courses
        Assert.Equal(ShellPage.Course(102), Shown.Page);
    }

    [Theory]
    [InlineData("naml", "NAML")]
    [InlineData(" METHODS ", "AMSC,NMPDE")]
    [InlineData("fisica", "")] // not synced: it has no page
    [InlineData("", "")]
    public void Search_finds_courses_by_name(string query, string found) =>
        Assert.Equal(found, string.Join(',', Opened().Search(query).Select(course => course.ShortName)));

    private ShellSession Opened() => Session();

    [Fact]
    public void Progress_reads_only_the_sync_state()
    {
        var session = Session();
        _reads = 0;
        session.Published(EngineEventKind.SyncStatus);
        Assert.Equal(1, _reads);
        session.Published(EngineEventKind.Notification);
        Assert.Equal(1, _reads);
        session.Close();
        session.Published(EngineEventKind.SyncStatus);
        Assert.Equal(1, _reads);
    }

    [Fact]
    public void A_choice_made_or_found_changes_the_count_at_once()
    {
        var session = Session();
        Publish(session, Model.Tray, EngineEventKind.PendingChoices, tray => tray["pendingChoices"] = 1);
        Assert.Equal(1, Shown.Model.ToResolve);
    }

    [Fact]
    public void The_news_are_counted_again_after_a_run()
    {
        var session = Session();
        Publish(session, Model.News, EngineEventKind.RunEnded, news => news["counts"]!["all"] = 12);
        Assert.Equal(12, Shown.Model.News);
        _reads = 0;
        foreach (int kind in (int[])[EngineEventKind.PendingChoices, EngineEventKind.RunEnded]) session.Published(kind);
        Assert.Equal(2, _reads); // the same change again: only the tray says so, the news can be 2 MB
    }

    [Fact]
    public void Nothing_is_drawn_when_nothing_changed()
    {
        var session = Session();
        _shown.Clear();
        Publish(session, Model.Tray, EngineEventKind.SyncStatus, tray => tray["generation"] = 99);
        session.Published(EngineEventKind.Courses);
        Assert.Empty(_shown);
    }

    [Fact]
    public void An_engine_that_starts_later_fills_the_window()
    {
        bool runs = false;
        var session = new ShellSession(() => runs ? _engine : null, new ShellModelBuilder(new EngineText(key => Italian[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock())));
        session.Changed += _shown.Add;
        session.Open();
        session.Go(ShellPage.Course(102)); // asked for by the panel before the course is known
        Assert.Equal(ShellPage.Home, Shown.Page);
        runs = true;
        session.EngineStarted();
        Assert.Equal((ShellPage.Course(102), 4), (Shown.Page, Shown.Model.Courses.Count));
    }

    [Fact]
    public void Back_never_leads_to_the_page_already_on_screen()
    {
        var session = Session();
        session.Go(new(ShellPageKind.News));
        session.Go(ShellPage.Home);
        session.Go(ShellPage.Course(101));
        Publish(session, Model.Courses, EngineEventKind.Courses, courses => courses["courses"]![0]!["isEnabled"] = false);
        Assert.Equal(ShellPage.Home, Shown.Page);
        session.Back();
        Assert.Equal(ShellPageKind.News, Shown.Page.Kind);
    }

    [Theory]
    [InlineData(EngineEventKind.Courses)]
    [InlineData(EngineEventKind.PendingChoices)]
    [InlineData(EngineEventKind.Recordings)]
    public void The_count_of_the_news_follows_what_they_are_made_of(int kind)
    {
        var session = Session();
        Publish(session, Model.News, kind, news => news["counts"]!["all"] = 12);
        Assert.Equal(12, Shown.Model.News);
    }

    [Fact]
    public void A_sync_that_starts_counts_the_news_again()
    {
        var session = Session();
        Publish(session, Model.News, EngineEventKind.SyncStatus, news => news["counts"]!["all"] = 0);
        Assert.Equal(9, Shown.Model.News); // its progress reads nothing
        Publish(session, Model.Tray, EngineEventKind.SyncStatus, tray => tray["canStop"] = true);
        Assert.Equal(0, Shown.Model.News);
    }

    [Fact]
    public void There_is_no_way_back_when_it_leads_nowhere()
    {
        var session = Session();
        session.Go(ShellPage.Course(101));
        Assert.True(Shown.CanGoBack);
        Publish(session, Model.Courses, EngineEventKind.Courses, courses => courses["courses"]![0]!["isEnabled"] = false);
        Assert.Equal((ShellPage.Home, false), (Shown.Page, Shown.CanGoBack));
    }

    [Fact]
    public void Without_an_engine_the_window_still_opens()
    {
        Session(engine: false);
        Assert.Equal("Home", Shown.Title);
        Assert.Equal((PanelTone.None, "", false), (Shown.Model.Sync.Tone, Shown.Model.Sync.Line, Shown.Model.Sync.ButtonEnabled));
        Assert.Equal(("Non connesso", ""), (Shown.Model.AccountName, Shown.Model.Initials));
        Assert.Empty(Shown.Model.Courses);
    }

    [Fact]
    public void Every_shortcut_in_the_sheet_has_a_text_in_both_languages()
    {
        var groups = ShellShortcuts.Groups(key => Italian[key]);
        Assert.Equal([9, 6, 9], groups.Select(group => group.Rows.Count));
        Assert.Contains(groups[0].Rows, row => row.Label == "Sincronizza ora" && row.Keys.SequenceEqual(["Ctrl", "R"]));
        Assert.All(groups.Concat(ShellShortcuts.Groups(key => Texts("en")[key])).SelectMany(group => group.Rows), row => Assert.True(row.Label.Length > 0 && row.Keys.Count > 0));
    }
}
