using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

/// <summary>The page «Watchlist»: what it lists, and what its clicks ask of the engine.</summary>
public sealed class WatchlistSessionTests : IDisposable
{
    private static readonly PointerSpot Spot = new(100, 200, 4);

    private static readonly Dictionary<string, string> Texts =
        XDocument.Load(Path.Combine(AppContext.BaseDirectory, "Resources.it.resw")).Root!.Elements("data")
            .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);

    private readonly Dictionary<(int Model, long Argument), string> _documents = Documents();
    private readonly List<WatchlistPage> _drawn = [];
    private readonly List<ShellPage> _went = [];
    private readonly List<string> _asked = [];
    /// <summary>The lists of lessons asked for, apart from what the clicks ask.</summary>
    private readonly List<string> _lookups = [];
    private bool _running = true;
    private readonly Engine _engine;
    private int _answer = Status.Ok;
    /// <summary>The one request for lessons that the engine never takes.</summary>
    private string? _refused;

    public WatchlistSessionTests() => _engine = Engine.Create(new FixtureNative(_documents)
    {
        Folders = (name, arguments) =>
        {
            string asked = $"{name} {string.Join(' ', arguments)}".TrimEnd();
            (name == "RecordingsRefresh" ? _lookups : _asked).Add(asked);
            return asked == _refused ? Status.NotFound : _answer;
        },
    }, new FakeDispatcher(), new ParityClock(), "{}", out _)!;

    public void Dispose() => _engine.Dispose();

    private static Dictionary<(int, long), string> Documents()
    {
        using var json = typeof(WatchlistSessionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json).Documents("WinWatchlist");
    }

    private readonly FakeTimeProvider _time = new();

    private WatchlistSession Session()
    {
        var text = new EngineText(key => Texts[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock());
        var session = new WatchlistSession(() => _running ? _engine : null, new WatchlistBuilder(text), _went.Add, clicks: new LessonClicks(_time, TimeSpan.FromMilliseconds(500)));
        session.Open(_drawn.Add);
        return session;
    }

    private WatchlistPage Shown => _drawn[^1];
    private WatchlistRow Row(string id) => Shown.Rows.Single(row => row.Id == id);

    private void Publish(WatchlistSession session, Action<JsonObject> change)
    {
        var document = JsonNode.Parse(_documents[(Model.Watchlist, 0)])!.AsObject();
        change(document);
        _documents[(Model.Watchlist, 0)] = document.ToJsonString();
        session.Published(EngineEventKind.Recordings);
    }

    private static JsonObject Entry(JsonObject model, string id) => model["lessons"]!.AsArray().Select(node => node!.AsObject()).Single(entry => (string)entry["lesson"]!["id"]! == id);
    private static void Remove(JsonObject model, string id) => model["lessons"]!.AsArray().Remove(Entry(model, id));

    [Fact]
    public void The_lessons_are_listed_as_on_the_board()
    {
        Session();
        Assert.Equal(
        [
            "# Da continuare 2", "NAML 1 Lezione 15 · Gradient descent and momentum | gio 29 ott | 36 min rimasti", "AMSC 0 Lezione 17 · MPI collective operations | mer 18 nov | 1 h 08 rimasti",
            "# In coda 2", "PC 8 Lezione 21 · CUDA streams | mar 24 nov | 1 h 31", "NMPDE 2 Lezione 8 · Mesh generation | lun 2 nov | 1 h 45",
            "# Aggiunte da link 1", "NAML 1 Seminario: Scientific Machine Learning | Aggiunta da link Webex · sab 28 nov | 1 h 12",
        ], Shown.Rows.Select(row => row.Id is null ? $"# {row.Title} {row.Amount}" : $"{row.Course} {row.Hue} {row.Title} | {row.Detail} | {row.Amount}"));
        Assert.Equal((.62, null), (Row("l101-15").Progress, Row("l103-21").Progress));
        Assert.True(Shown is { CanAdd: true, NeedsSignIn: false, Notice: null, Empty: null, Toast: null });
    }

    [Fact]
    public void A_lesson_that_is_gone_says_so_and_cannot_be_played()
    {
        var session = Session();
        Publish(session, model => Entry(model, "l103-21")["isUnavailable"] = true);
        Assert.Equal("Non più disponibile nell’archivio", Row("l103-21").Detail);
        session.Play(Row("l103-21"));
        Assert.Empty(_went);
        session.Play(Row("l101-15"));
        Assert.Equal([ShellPage.Lesson("l101-15", 101)], _went);
    }

    [Fact]
    public void A_group_closes_and_opens_with_a_click()
    {
        var session = Session();
        session.Fold(Shown.Rows[0]);
        Assert.Equal((false, "2", 6), (Shown.Rows[0].IsOpen, Shown.Rows[0].Amount, Shown.Rows.Count));
        session.Fold(Shown.Rows[0]);
        Assert.Equal((true, 8), (Shown.Rows[0].IsOpen, Shown.Rows.Count));
    }

    [Fact]
    public void The_order_by_date_turns_within_a_course()
    {
        var session = Session();
        Publish(session, model => (Entry(model, "l102-17")["courseId"], Entry(model, "l103-21")["group"]) = (101, "continuing"));
        IEnumerable<string?> First() => Shown.Rows.Skip(1).Take(3).Select(row => row.Id);
        Assert.Equal(["l101-15", "l102-17", "l103-21"], First());
        session.Sort(oldestFirst: true);
        Assert.Equal(["l101-15", "l102-17", "l103-21"], First());
        Publish(session, model => Entry(model, "l101-15")["lesson"]!["date"] = "2026-11-20T09:15:00Z");
        Assert.Equal(["l102-17", "l101-15", "l103-21"], First());
        session.Sort(oldestFirst: false);
        Assert.Equal(["l101-15", "l102-17", "l103-21"], First());
    }

    [Fact]
    public void A_tick_takes_the_lesson_off_and_can_be_undone()
    {
        var session = Session();
        session.Tick(Row("l101-15"), Spot);
        Assert.Equal(["RecordingsSetDone l101-15 True True"], _asked);
        Assert.Null(Shown.Toast); // not before the engine has saved it
        Publish(session, model => Remove(model, "l101-15"));
        Assert.Equal("Lezione 15 · Gradient descent and momentum segnata come fatta", Shown.Toast);
        session.Undo();
        // The engine's undo, which also puts the lesson back on the list (#933).
        Assert.Equal(["RecordingsUndoDone l101-15"], _asked[1..]);
        Assert.Null(Shown.Toast);
        session.Undo();
        Assert.Equal(2, _asked.Count);
    }

    // #918: a missing lesson can confirm a tick, but a missing or unrelated model cannot.
    [Theory]
    [InlineData("missing")]
    [InlineData("anotherOwner")]
    [InlineData("disconnected")]
    [InlineData("mixedGenerations")]
    [InlineData("unavailable")]
    public void Only_the_owner_s_readable_list_can_confirm_a_tick(string condition)
    {
        var session = Session();
        session.Tick(Row("l101-15"), Spot);
        Change(Model.Watchlist, list => Remove(list, "l101-15"));
        switch (condition)
        {
            case "missing": _documents.Remove((Model.Watchlist, 0)); break;
            case "anotherOwner": Change(Model.Account, account => account["userId"] = 2); break;
            case "disconnected": Change(Model.Account, account => account["state"] = "notConnected"); break;
            case "mixedGenerations": Change(Model.Account, account => account["generation"] = 2); break;
            case "unavailable": Change(Model.Watchlist, list => list["problem"] = "Unavailable"); break;
        }
        session.Published(EngineEventKind.Recordings);
        Assert.Null(Shown.Toast);
        session.Undo();
        Assert.Single(_asked);
    }

    [Fact]
    public void An_expired_sign_in_still_identifies_the_owner_of_a_saved_lesson()
    {
        Change(Model.Account, account => account["state"] = "expired");
        var session = Session();
        session.Tick(Row("l101-15"), Spot);
        Publish(session, model => Remove(model, "l101-15"));
        Assert.NotNull(Shown.Toast);
        session.Undo();
        Assert.Equal("RecordingsUndoDone l101-15", Assert.Single(_asked[1..]));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void Undo_checks_ownership_even_before_the_next_publication(bool switched)
    {
        var session = Session();
        session.Tick(Row("l101-15"), Spot);
        Publish(session, model => Remove(model, "l101-15"));
        Assert.NotNull(Shown.Toast);
        if (switched) Change(Model.Account, account => account["userId"] = 2);
        else _documents.Remove((Model.Watchlist, 0));
        session.Undo();
        Assert.Single(_asked);
        Assert.Null(Shown.Toast);
    }

    [Fact]
    public void A_lesson_shown_for_another_account_cannot_be_ticked()
    {
        var session = Session();
        Change(Model.Account, account => account["userId"] = 2);
        session.Tick(Row("l101-15"), Spot);
        Assert.Empty(_asked);
    }

    [Fact]
    public void A_refused_undo_says_so_and_stays_on_offer()
    {
        var session = Session();
        session.Tick(Row("l101-15"), Spot);
        Publish(session, model => Remove(model, "l101-15"));
        _answer = Status.State;
        session.Undo();
        Assert.Equal("Impossibile annullare: la lezione resta segnata come fatta", Shown.Problem);
        Assert.NotNull(Shown.Toast);
        _answer = Status.Ok;
        session.Undo();
        Assert.Null(Shown.Toast);
        Assert.Equal(3, _asked.Count);
    }

    [Fact]
    public void The_second_click_of_a_double_click_does_not_tick_the_row_that_comes_after()
    {
        var session = Session();
        session.Tick(Row("l101-15"), Spot);
        Publish(session, model => Remove(model, "l101-15"));
        var next = Shown.Rows.First(row => row is { Id: not null, CanCheck: true });
        session.Tick(next, Spot);
        Assert.Single(_asked);
        Assert.Equal("Lezione 15 · Gradient descent and momentum segnata come fatta", Shown.Toast);
        _time.Advance(TimeSpan.FromMilliseconds(300));
        session.Tick(next, Spot);
        Assert.Single(_asked);
        _time.Advance(TimeSpan.FromMilliseconds(200)); // since the click that counted
        session.Tick(next, Spot);
        Assert.Equal(2, _asked.Count);
        session.Tick(Shown.Rows.First(row => row is { Id: not null, CanCheck: true } && row.Id != next.Id), null);
        Assert.Equal(3, _asked.Count);
    }

    [Fact]
    public void A_quick_tick_on_another_row_counts()
    {
        var session = Session();
        var rows = Shown.Rows.Where(row => row is { Id: not null, CanCheck: true }).Take(2).ToArray();
        session.Tick(rows[0], Spot);
        session.Tick(rows[1], Spot with { Y = Spot.Y + 40 });
        Assert.Equal(2, _asked.Count);
    }

    /// <summary>A lesson from a link without a course is only here: its tick cannot take it off.</summary>
    [Fact]
    public void A_lesson_that_is_only_here_stays_with_its_tick()
    {
        var session = Session();
        Publish(session, model => (Entry(model, "webex-seminar")["canLeave"], Entry(model, "webex-seminar")["courseId"]) = (false, null));
        Assert.Equal(("Link Webex", (long?)null), (Row("webex-seminar").Course, Row("webex-seminar").Hue));
        session.Tick(Row("webex-seminar"), Spot);
        Assert.Equal(["RecordingsSetDone webex-seminar True False"], _asked);
        Publish(session, model => Entry(model, "webex-seminar")["lesson"]!["isDone"] = true);
        Assert.Equal((true, "Seminario: Scientific Machine Learning segnata come fatta"), (Row("webex-seminar").IsDone, Shown.Toast));
        session.Undo();
        Assert.Equal("RecordingsUndoDone webex-seminar", Assert.Single(_asked[1..]));
        session.Tick(Row("webex-seminar"), Spot);
        Assert.Equal("RecordingsSetDone webex-seminar False False", _asked[^1]);
    }

    [Fact]
    public void Removing_what_is_only_here_asks_first()
    {
        var session = Session();
        var questions = new List<string>();
        session.AskDelete = row => questions.Add(row.Title);
        session.Remove(Row("l104-8"));
        Assert.Equal(["RecordingsSetWatchlisted l104-8 104 False"], _asked);
        Publish(session, model => Entry(model, "webex-seminar")["canLeave"] = false);
        session.Remove(Row("webex-seminar"));
        Assert.Equal(("Seminario: Scientific Machine Learning", 1), (Assert.Single(questions), _asked.Count));
        session.Delete(Row("webex-seminar"));
        Assert.Equal("RecordingsDeleteLesson webex-seminar", _asked[^1]);
    }

    [Fact]
    public void The_page_of_a_lesson_on_Webex_opens_from_its_row()
    {
        var opened = new List<string>();
        int generation = 1;
        var text = new EngineText(key => Texts[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock());
        var links = new LessonLinks(() => _engine, text, opened.Add, _ => { });
        var session = new WatchlistSession(() => _engine, new WatchlistBuilder(text), _went.Add, links);
        session.Open(_drawn.Add);
        session.Link(Row("l104-8"), copies: false);
        Assert.Equal("RecordingsFindLink l104-8", _asked[^1]);
        Answer(null, "Il Politecnico non risponde.");
        Assert.Equal("Il Politecnico non risponde.", Shown.Problem);
        session.Link(Row("l104-8"), copies: false);
        Assert.Null(Shown.Problem);
        Answer("https://webex.example.invalid/8", null);
        Assert.Equal("https://webex.example.invalid/8", Assert.Single(opened));


        void Answer(string? url, string? problem)
        {
            _documents[(Model.Playback, 0)] = new JsonObject
            {
                ["schemaVersion"] = 1, ["generation"] = ++generation, ["playback"] = null, ["link"] = new JsonObject { ["lessonId"] = "l104-8", ["url"] = url, ["problem"] = problem },
            }.ToJsonString();
            links.Published(EngineEventKind.Recordings);
        }
    }

    [Fact]
    public void A_link_that_cannot_be_added_says_why()
    {
        var session = Session();
        Assert.Null(session.Add(" https://politecnicomilano.webex.com/x ", " Titolo ", 101));
        Assert.Equal("RecordingsAddLesson https://politecnicomilano.webex.com/x Titolo 101", _asked[^1]);
        foreach (var (status, says) in new[]
        {
            (Status.InvalidArgument, "Incolla il link di una registrazione Webex del Politecnico (politecnicomilano.webex.com)."),
            (Status.Busy, "Questa lezione è già nella watchlist."),
            (Status.State, "La watchlist non si può modificare ora. Accedi con il tuo account WeBeep e riprova."),
        })
        {
            _answer = status;
            Assert.Equal(says, session.Add("x", "", null));
        }
        Assert.Equal("RecordingsAddLesson x  0", _asked[^1]);
        Assert.Equal(["NAML", "AMSC", "PC", "NMPDE"], session.Courses.Select(course => course.Name));
    }

    [Fact]
    public void Without_the_polimi_session_the_list_stays_and_offers_the_sign_in()
    {
        var session = Session();
        Publish(session, model => (model["access"], model["signInProblem"]) = ("needsSignIn", "Il Politecnico non risponde."));
        Assert.True(Shown is { NeedsSignIn: true, IsSigningIn: false, Rows.Count: 8 });
        Assert.Equal(("La watchlist è salvata. Accedi con Polimi per riprodurre e aggiornare le lezioni.", "Il Politecnico non risponde."), (Shown.Notice, Shown.Problem));
        session.Play(Row("l101-15"));
        Assert.Empty(_went);
        session.SignIn();
        Assert.Equal(["RecordingsSignIn"], _asked);
        Publish(session, model => model["access"] = "signingIn");
        Assert.True(Shown is { NeedsSignIn: false, IsSigningIn: true });
    }

    [Fact]
    public void What_the_engine_refuses_is_said()
    {
        var session = Session();
        _answer = Status.State;
        session.Remove(Row("l104-8"));
        Assert.Equal("La watchlist non si può modificare ora. Accedi con il tuo account WeBeep e riprova.", Shown.Problem);
        _answer = Status.Ok;
        session.Remove(Row("l104-8"));
        Assert.Null(Shown.Problem);
    }

    [Fact]
    public void An_empty_list_says_how_to_fill_it()
    {
        var session = Session();
        Publish(session, model => model["lessons"] = new JsonArray());
        Assert.Equal("La watchlist è vuota", Shown.Empty?.Title);
        Assert.Empty(Shown.Rows);
        session.Close();
        int drawn = _drawn.Count;
        session.Published(EngineEventKind.Recordings);
        Assert.Equal(drawn, _drawn.Count);
    }

    // ----- The lists of the lessons (#933) -----

    private const string Lookup = "RecordingsRefresh 0 False";

    private void Change(int model, Action<JsonObject> change)
    {
        var document = JsonNode.Parse(_documents[(model, 0)])!.AsObject();
        change(document);
        _documents[(model, 0)] = document.ToJsonString();
    }

    private void Synced(long course, bool synced) => Change(Model.Courses, model =>
        model["courses"]!.AsArray().Single(item => (long)item!["id"]! == course)!["isEnabled"] = synced);

    [Fact]
    public void Opening_the_Watchlist_asks_for_the_lessons_once()
    {
        var session = Session();
        Assert.Equal([Lookup], _lookups);
        foreach (int kind in (int[])[EngineEventKind.Recordings, EngineEventKind.Courses, EngineEventKind.Account, EngineEventKind.Settings])
            session.Published(kind);
        Assert.Single(_lookups);
        session.Close();
        session.Open(_drawn.Add);
        Assert.Equal([Lookup, Lookup], _lookups);
    }

    [Fact]
    public void A_saved_lesson_of_a_course_that_is_not_synced_is_asked_for_too()
    {
        Synced(103, false);
        Session();
        Assert.Equal([Lookup, "RecordingsRefresh 103 False"], _lookups);
    }

    [Fact]
    public void A_course_that_is_always_refused_does_not_have_everything_asked_again()
    {
        Synced(102, false);
        Synced(103, false);
        _refused = "RecordingsRefresh 102 False";
        var session = Session();
        for (int answer = 0; answer < 3; answer++)
        {
            session.Published(EngineEventKind.Recordings);
            session.Published(EngineEventKind.Courses);
        }
        Assert.Equal([Lookup, "RecordingsRefresh 102 False", "RecordingsRefresh 103 False"], _lookups.Order());
    }

    /// <summary>A lesson added from a link is not in the list of its course.</summary>
    [Fact]
    public void A_lesson_added_from_a_link_needs_no_list()
    {
        Synced(101, false);
        Publish(Session(), model => { Remove(model, "l101-15"); });
        Assert.Equal([Lookup, "RecordingsRefresh 101 False"], _lookups);
        _lookups.Clear();
        Session(); // only the lesson from a link is left of that course
        Assert.Equal([Lookup], _lookups);
    }

    [Fact]
    public void An_engine_that_starts_after_the_Watchlist_opened_is_asked()
    {
        _running = false;
        var session = Session();
        Assert.Empty(_lookups);
        _running = true;
        session.EngineStarted();
        Assert.Equal([Lookup], _lookups);
    }

    [Fact]
    public void Nothing_is_asked_until_the_archive_can_answer()
    {
        Change(Model.Watchlist, model => model["access"] = "needsSignIn");
        var session = Session();
        foreach (string access in (string[])["signingIn", "off"])
            Publish(session, model => model["access"] = access);
        Assert.Empty(_lookups);
        Publish(session, model => model["access"] = "ready");
        Publish(session, model => model["access"] = "ready");
        Assert.Equal([Lookup], _lookups);
    }

    [Fact]
    public void A_request_the_engine_refused_is_made_again()
    {
        _answer = Status.State;
        var session = Session();
        _answer = Status.Ok;
        session.Published(EngineEventKind.Recordings);
        session.Published(EngineEventKind.Recordings);
        Assert.Equal([Lookup, Lookup], _lookups);
    }
}
