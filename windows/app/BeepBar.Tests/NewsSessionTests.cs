using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

/// <summary>The page «Novità»: what it lists, and that a file is only touched by the option the user clicked.</summary>
public sealed class NewsSessionTests : IDisposable
{
    private static Dictionary<string, string> Texts(string language) =>
        XDocument.Load(Path.Combine(AppContext.BaseDirectory, $"Resources.{language}.resw")).Root!.Elements("data")
            .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);

    private readonly Dictionary<(int Model, long Argument), string> _documents = Documents();
    private readonly List<NewsPage> _drawn = [];
    private readonly List<ShellPage> _went = [];
    private readonly List<string> _revealed = [];
    private readonly List<(string Path, bool Open)> _files = [];
    private readonly List<long> _listed = [];
    private int _listing = Status.Ok;
    private readonly List<(string Id, int Option)> _resolved = [];
    private readonly Engine _engine;
    private readonly FakeTimeProvider _time = new();
    private static readonly TimeSpan DoubleClick = TimeSpan.FromMilliseconds(500);
    private int _answer = Status.Ok, _reads, _generation = 100;
    private Action? _settledMeanwhile;
    private bool _running = true;

    public NewsSessionTests() => _engine = Engine.Create(new FixtureNative(_documents)
    {
        Resolve = (id, option) => { _resolved.Add((id, option)); _settledMeanwhile?.Invoke(); return _answer; },
        Folders = (name, arguments) =>
        {
            if (name != nameof(IBeepbarNative.CourseShowFiles)) return Status.Ok;
            _listed.Add((long)arguments[0]!);
            return _listing;
        },
    }, new FakeDispatcher(), new ParityClock(), "{}", out _)!;

    public void Dispose()
    {
        _engine.Dispose();
        if (Directory.Exists(_root)) Directory.Delete(_root, recursive: true);
    }

    private static Dictionary<(int, long), string> Documents()
    {
        using var json = typeof(NewsSessionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json).Documents("WinNews");
    }

    private NewsSession Session(string language = "it")
    {
        var texts = Texts(language);
        var builder = new NewsBuilder(new EngineText(key => texts[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock()));
        var session = new NewsSession(() => { _reads++; return _running ? _engine : null; }, builder, _went.Add, _revealed.Add, (path, open) => _files.Add((path, open)),
            (root, path) => Task.FromResult(NewsSession.Look(root, path)), _time, DoubleClick);
        session.Open(_drawn.Add);
        _time.Advance(DoubleClick);
        return session;
    }

    private NewsPage Shown => _drawn[^1];
    private IEnumerable<NewsRow> Rows => Shown.Lines.OfType<NewsRow>();

    /// <summary>A click of its own, not the second one of a double click.</summary>
    private void Click(NewsSession session, NewsCard card, int option)
    {
        _time.Advance(DoubleClick);
        session.Resolve(card, option);
    }

    /// <summary>Changes one model as the engine would, and says so.</summary>
    private void Publish(NewsSession session, int model, int kind, Action<JsonObject> change)
    {
        Change(model, change);
        session.Published(kind);
    }

    private void Change(int model, Action<JsonObject> change)
    {
        _generation++;
        var document = JsonNode.Parse(_documents[(model, 0)])!.AsObject();
        change(document);
        _documents[(model, 0)] = document.ToJsonString();
        foreach (int each in (int[])[Model.News, Model.Tray]) // every document has the number of the last change
        {
            document = JsonNode.Parse(_documents[(each, 0)])!.AsObject();
            document["generation"] = _generation;
            _documents[(each, 0)] = document.ToJsonString();
        }
    }

    /// <summary>The engine has no event of its own for the news: they change with these.</summary>
    [Theory]
    [InlineData(EngineEventKind.Courses)]
    [InlineData(EngineEventKind.PendingChoices)]
    [InlineData(EngineEventKind.RunEnded)]
    [InlineData(EngineEventKind.Recordings)]
    public void The_news_follow_what_they_are_made_of(int kind)
    {
        var session = Session();
        Publish(session, Model.News, kind, news => news["items"] = new JsonArray());
        Assert.Empty(Rows);
    }

    /// <summary>The end of one run raises four or five events, and the document can be 2 MB.</summary>
    [Fact]
    public void The_news_are_read_once_for_all_the_events_of_one_change()
    {
        var session = Session();
        Change(Model.News, news => news["items"] = new JsonArray());
        _reads = 0;
        foreach (int kind in (int[])[EngineEventKind.RunEnded, EngineEventKind.Courses, EngineEventKind.Recordings, EngineEventKind.PendingChoices]) session.Published(kind);
        Assert.Empty(Rows);
        Assert.Equal(4 + 2 + 1, _reads); // the tray each time, the courses, the choices, and the news
        Change(Model.News, news => news["counts"]!["all"] = 1);
        _reads = 0;
        session.Published(EngineEventKind.Account);
        Assert.Equal(1 + 5, _reads); // the tray, then everything
    }

    [Fact]
    public void A_sync_that_starts_takes_the_news_of_the_last_one_away()
    {
        var session = Session();
        Change(Model.News, news => news["items"] = new JsonArray());
        session.Published(EngineEventKind.SyncStatus);
        Assert.NotEmpty(Rows); // its progress reads nothing
        Publish(session, Model.Tray, EngineEventKind.SyncStatus, tray => tray["canStop"] = true);
        Assert.Empty(Rows);
    }

    [Fact]
    public void The_list_is_grouped_by_day_as_on_the_board()
    {
        Session();
        Assert.Equal(["Oggi 4", "Ieri 6"], Shown.Lines.OfType<NewsDay>().Select(day => $"{day.Title} {day.Count}"));
        Assert.Equal(
        [
            "NAML | Lecture 24 - Graph neural networks.pdf | Slide | Nuovo | oggi 09:58",
            "NAML | Problem set 9.pdf | Problem set | Nuovo | oggi 10:41",
            "AMSC | Lab 08 - MPI collectives.pdf | Laboratori | Nuovo | oggi 09:30",
            "NMPDE | Lecture 16 - Navier-Stokes.pdf | Slide | Nuovo | oggi 08:12",
            "NAML | Lezione 24 · Graph neural networks | mar 1 dic | Lezione nuova | ieri",
            "NAML | Lecture 15 - Gradient descent.pdf | Slide | Spostato | ieri 17:05",
            "NAML | Lab 07 - Autodiff.ipynb | Esercitazioni | Nuovo | ieri 18:20",
            "NAML | Exam 2025-06-16.pdf | Esami | Aggiornato | ieri 17:05",
            "AMSC | Lezione 20 · Testing and CI | mar 1 dic | Lezione nuova | ieri",
            "NMPDE | Lezione 16 · Navier–Stokes | mar 1 dic | Lezione nuova | ieri",
        ], Rows.Select(row => $"{row.Course} | {row.Title} | {row.Detail} | {row.Status} | {row.Time}"));
        Assert.Equal((3, 6, 3), (Shown.Lessons, Shown.Files, Shown.ToResolve));
        Assert.Equal("Ultima sincronizzazione: oggi alle 10:42", Shown.LastSync);
    }

    [Fact]
    public void An_older_day_has_its_date()
    {
        var session = Session();
        Publish(session, Model.News, EngineEventKind.News, news =>
        {
            foreach (var item in news["items"]!.AsArray()) item!["date"] = "2026-11-28T08:00:00Z";
        });
        Assert.Equal("28 nov 2026", Assert.Single(Shown.Lines.OfType<NewsDay>()).Title);
        Assert.Equal("28 nov 09:00", Rows.First().Time);
        Assert.Equal("28 nov 2026", Rows.First(row => row.IsLesson).Time);
    }

    [Fact]
    public void A_file_that_failed_says_where_and_why()
    {
        var session = Session();
        Publish(session, Model.News, EngineEventKind.News, news =>
        {
            var item = news["items"]![0]!;
            (item["kind"], item["detail"]) = ("failed", "Download non riuscito");
        });
        Assert.Equal(("Slide · Download non riuscito", NewsTone.Warning, "Non aggiornato"), (Rows.First().Detail, Rows.First().Tone, Rows.First().Status));
    }

    [Theory]
    [InlineData(nameof(NewsTab.All), 3, 10)]
    [InlineData(nameof(NewsTab.Lessons), 0, 3)]
    [InlineData(nameof(NewsTab.Files), 0, 7)]
    [InlineData(nameof(NewsTab.Resolve), 3, 0)]
    public void A_tab_shows_its_own(string tab, int cards, int rows)
    {
        Session().Show(Enum.Parse<NewsTab>(tab));
        Assert.Equal((tab, cards, rows), (Shown.Tab.ToString(), Shown.Cards.Count, Rows.Count()));
        Assert.Null(Shown.Empty);
        Assert.Equal(3, Shown.ToResolve); // the count stays whatever is open
    }

    [Theory]
    [InlineData(nameof(NewsFilter.New), 8)] // a new lesson is new, as on the Mac
    [InlineData(nameof(NewsFilter.Updated), 1)]
    [InlineData(nameof(NewsFilter.Problems), 0)]
    public void A_filter_never_hides_a_choice(string filter, int rows)
    {
        Session().SetFilter(Enum.Parse<NewsFilter>(filter));
        Assert.Equal((3, rows), (Shown.Cards.Count, Rows.Count()));
        Assert.Equal(rows == 0 ? "Niente in “Problemi”" : null, Shown.Empty?.Title);
    }

    [Fact]
    public void An_empty_page_says_why()
    {
        var session = Session();
        session.Show(NewsTab.Files);
        Publish(session, Model.News, EngineEventKind.News, news => news["items"] = new JsonArray());
        Assert.Equal("Nessun corso con nuovi materiali", Shown.Empty?.Title);
        session.Show(NewsTab.Lessons);
        Assert.Equal("Nessuna lezione nuova", Shown.Empty?.Title);
        session.Show(NewsTab.All);
        Publish(session, Model.Tray, EngineEventKind.SyncStatus, tray => tray["lastSyncAt"] = null);
        Assert.Equal(("Nessuna sincronizzazione recente", ""), (Shown.Empty?.Title, Shown.LastSync));
        session.Show(NewsTab.Resolve);
        Publish(session, Model.PendingChoices, EngineEventKind.PendingChoices, choices => (choices["count"], choices["items"]) = (0, new JsonArray()));
        Assert.Equal("Nessun file da risolvere.", Shown.Empty?.Title);
    }

    [Fact]
    public void A_card_says_what_happened_and_what_each_option_does()
    {
        Session();
        Assert.Equal(
        [
            "Homework 3.ipynb (NAML · I tuoi file, 1) L’hai modificato sul PC e su WeBeep è arrivata una nuova versione. [Rilevato 10:32]",
            "Exam rules 2025.pdf (NAML · Esami, 1) Non è più su WeBeep. []",
            "Lecture 08 - Stencils.pdf (AMSC · Slide, 0) Su WeBeep ora è in un’altra cartella. L’hai modificato, quindi è rimasto qui. []",
        ], Shown.Cards.Select(card => $"{card.Name} ({card.Place}, {card.Hue}) {card.Message} [{card.Detected}]"));
        Assert.Equal(
        [
            "Mantieni la mia: La copia sul PC resta com’è", "Usa la versione remota: Sostituisce la copia locale",
            "Tieni: Resta sul PC come file tuo", "Sposta nel Cestino: Si può recuperare dal Cestino",
            "Sposta la mia versione: Con le tue modifiche; se il nome è preso, con un numero", "Lascia qui: Gli aggiornamenti arriveranno qui",
        ], Shown.Cards.SelectMany(card => card.Options).Select(option => $"{option.Title}: {option.Subtitle}"));
    }

    [Fact]
    public void The_Trash_of_a_reuploaded_file_takes_the_old_copy()
    {
        var session = Session();
        Publish(session, Model.PendingChoices, EngineEventKind.PendingChoices, choices =>
        {
            var item = choices["items"]![1]!;
            (item["kind"], item["options"]) = ("remoteReuploaded", new JsonArray("replaceNewCopy", "keepBoth", "trash"));
        });
        Assert.Equal(
        [
            "Sostituisci la copia nuova con la mia versione: La copia nuova va nel Cestino",
            "Tieni entrambe: La tua resta com’è, fuori dalla sincronizzazione",
            "Sposta la mia nel Cestino: Resta la copia nuova",
        ], Shown.Cards[1].Options.Select(option => $"{option.Title}: {option.Subtitle}"));
    }

    [Fact]
    public void Another_university_has_Moodle()
    {
        var session = Session();
        Publish(session, Model.Settings, EngineEventKind.Settings, settings => settings["moodleSite"] = "unipd-stem");
        Assert.Equal("Non è più su Moodle.", Shown.Cards[1].Message);
    }

    [Fact]
    public void Only_the_clicked_option_reaches_the_engine()
    {
        var session = Session();
        var (first, last) = (Shown.Cards[0], Shown.Cards[2]);
        foreach (int kind in Enumerable.Range(1, 9)) session.Published(kind);
        session.Show(NewsTab.Resolve);
        Assert.Empty(_resolved);
        Click(session, first, 1);
        Click(session, last, 0);
        Assert.Equal([(first.Id, 1), (last.Id, 0)], _resolved);
        Assert.Null(Shown.Problem);
        Assert.Equal(3, Shown.Cards.Count); // a card goes when the engine says that it is settled, not before
        Publish(session, Model.PendingChoices, EngineEventKind.PendingChoices, choices => choices["items"]!.AsArray().RemoveAt(0));
        Assert.Equal(["Exam rules 2025.pdf", "Lecture 08 - Stencils.pdf"], Shown.Cards.Select(card => card.Name));
    }

    [Fact]
    public void A_choice_the_engine_refuses_says_so_until_the_next_one()
    {
        var session = Session();
        _answer = Status.Busy;
        Click(session, Shown.Cards[0], 0);
        Assert.Equal("BeepBar sta finendo un’altra operazione. Riprova tra poco.", Shown.Problem);
        _answer = Status.State;
        Click(session, Shown.Cards[0], 0);
        Assert.Equal("Impossibile completare la scelta. Nessun file è stato sovrascritto o cancellato definitivamente.", Shown.Problem);
        _answer = Status.Ok;
        Click(session, Shown.Cards[0], 0);
        Assert.Null(Shown.Problem);
    }

    [Fact]
    public void A_choice_that_is_already_settled_only_leaves_the_page()
    {
        var session = Session();
        var card = Shown.Cards[0];
        Change(Model.PendingChoices, choices => choices["items"]!.AsArray().RemoveAt(0));
        session.Resolve(card, 0);
        Assert.Empty(_resolved);
        Assert.Equal((2, null), (Shown.Cards.Count, Shown.Problem));

        // Settled between the last look and the command.
        _answer = Status.NotFound;
        _settledMeanwhile = () => Change(Model.PendingChoices, choices => choices["items"]!.AsArray().RemoveAt(0));
        Click(session, Shown.Cards[0], 0);
        Assert.Equal((1, null), (Shown.Cards.Count, Shown.Problem));
    }

    [Fact]
    public void The_second_click_of_a_double_click_never_reaches_the_card_that_takes_its_place()
    {
        var session = Session();
        var first = Shown.Cards[0];
        session.Resolve(first, 1);
        Publish(session, Model.PendingChoices, EngineEventKind.PendingChoices, choices => choices["items"]!.AsArray().RemoveAt(0));
        // The engine can take its time: what counts is when the cards moved, and the last click before that.
        for (int i = 0; i < 3; i++)
        {
            _time.Advance(DoubleClick - TimeSpan.FromMilliseconds(1));
            session.Resolve(Shown.Cards[0], 1);
        }
        Assert.Equal([(first.Id, 1)], _resolved);
        Click(session, Shown.Cards[0], 1);
        Assert.Equal(2, _resolved.Count);
    }

    [Fact]
    public void The_wait_starts_when_the_cards_are_on_screen()
    {
        var session = Session();
        session.Close();
        session.Open(page => { _drawn.Add(page); _time.Advance(DoubleClick * 2); }); // a slow redraw
        session.Resolve(Shown.Cards[0], 1);
        Assert.Empty(_resolved);
        _time.Advance(DoubleClick);
        Publish(session, Model.News, EngineEventKind.News, news => news["items"]!.AsArray().Clear()); // a shorter page scrolls back
        session.Resolve(Shown.Cards[0], 1);
        Assert.Empty(_resolved);
    }

    [Fact]
    public void A_list_of_other_lines_makes_the_cards_wait_too()
    {
        // As many lines, but a day is lower than a file: the page gets shorter and can scroll the cards.
        var session = Session();
        int lines = Shown.Lines.Count;
        Publish(session, Model.News, EngineEventKind.News, news =>
        {
            var items = news["items"]!.AsArray();
            items.RemoveAt(0);
            items[^1]!["date"] = "2026-11-02T09:00:00Z";
        });
        Assert.Equal(lines, Shown.Lines.Count);
        session.Resolve(Shown.Cards[0], 1);
        Assert.Empty(_resolved);
    }

    [Fact]
    public void Nor_does_it_reach_the_option_that_a_message_pushes_under_the_pointer()
    {
        var session = Session();
        _answer = Status.Busy;
        session.Resolve(Shown.Cards[0], 0);
        _time.Advance(DoubleClick - TimeSpan.FromMilliseconds(1));
        session.Resolve(Shown.Cards[0], 1);
        Assert.Single(_resolved);

        _time.Advance(DoubleClick); // the message goes, so the cards move again
        Publish(session, Model.PendingChoices, EngineEventKind.PendingChoices, _ => { });
        session.Resolve(Shown.Cards[0], 1);
        Assert.Single(_resolved);
    }

    [Fact]
    public void Busy_is_no_longer_said_once_the_other_choice_is_settled()
    {
        var session = Session();
        _answer = Status.Busy;
        session.Resolve(Shown.Cards[1], 0);
        Publish(session, Model.PendingChoices, EngineEventKind.PendingChoices, choices => choices["items"]!.AsArray().RemoveAt(0));
        Assert.Null(Shown.Problem);
        _answer = Status.State;
        Click(session, Shown.Cards[0], 0);
        session.Published(EngineEventKind.PendingChoices);
        Assert.NotNull(Shown.Problem); // that one is about the choice, which is still there
    }

    [Fact]
    public void A_file_that_changed_after_the_card_was_drawn_is_shown_again_first()
    {
        var session = Session();
        var card = Shown.Cards[1];
        Change(Model.PendingChoices, choices => choices["items"]![1]!["isLocallyModified"] = true);
        session.Resolve(card, 1);
        Assert.Empty(_resolved);
        Assert.Contains("L’hai modificato", Shown.Cards[1].Message);
        Click(session, Shown.Cards[1], 1);
        Assert.Equal([(card.Id, 1)], _resolved);
    }

    [Fact]
    public void Choices_that_cannot_be_read_are_not_no_choices()
    {
        var session = Session();
        _documents[(Model.PendingChoices, 0)] = "{";
        session.Resolve(Shown.Cards[0], 1);
        Assert.Empty(_resolved);
        session.Published(EngineEventKind.PendingChoices);
        session.Show(NewsTab.Resolve);
        Assert.Equal("Impossibile leggere le scelte in sospeso. Riprova.", Shown.Problem);
        Assert.Equal((3, null), (Shown.ToResolve, Shown.Empty));
        _documents[(Model.PendingChoices, 0)] = Documents()[(Model.PendingChoices, 0)];
        session.Activated(true);
        Assert.Equal((3, null), (Shown.Cards.Count, Shown.Problem));
    }

    [Fact]
    public void Another_language_reads_what_the_engine_wrote_again()
    {
        var session = Session();
        Change(Model.News, news => news["items"]![0]!["title"] = "New.pdf");
        session.Published(EngineEventKind.Settings);
        Assert.Equal("New.pdf", Rows.First().Title);
    }

    [Fact]
    public void Choices_wait_for_another_one_or_a_recovery_and_then_say_how_it_went()
    {
        var session = Session();
        Publish(session, Model.PendingChoices, EngineEventKind.PendingChoices, choices => choices["resolvingId"] = "conflict-1");
        Assert.True(Shown.Locked);
        Publish(session, Model.PendingChoices, EngineEventKind.PendingChoices, choices => (choices["resolvingId"], choices["isRecovering"]) = (null, true));
        Assert.True(Shown.Locked);
        Publish(session, Model.PendingChoices, EngineEventKind.PendingChoices, choices => (choices["isRecovering"], choices["feedback"]) = (false, "Il file è cambiato."));
        Assert.Equal((false, "Il file è cambiato."), (Shown.Locked, Shown.Problem));
        _answer = Status.Busy;
        Click(session, Shown.Cards[0], 0);
        Assert.StartsWith("BeepBar sta finendo", Shown.Problem); // the newest reason
    }

    [Fact]
    public void Choices_wait_while_a_sync_runs_and_its_progress_draws_nothing()
    {
        var session = Session();
        Assert.False(Shown.Locked);
        Publish(session, Model.Tray, EngineEventKind.SyncStatus, tray => (tray["shellState"], tray["canStop"]) = ("syncing", true));
        Assert.True(Shown.Locked);
        session.Resolve(Shown.Cards[0], 1);
        Assert.Empty(_resolved);
        int drawn = _drawn.Count;
        for (int i = 1; i <= 9; i++) Publish(session, Model.Tray, EngineEventKind.SyncStatus, tray => tray["progress"] = i / 10.0);
        Assert.Equal(drawn, _drawn.Count);
    }

    [Fact]
    public void Signing_out_takes_the_news_away()
    {
        var session = Session();
        Change(Model.News, news => news["items"] = new JsonArray());
        session.Published(EngineEventKind.Account); // the only event the engine sends for it
        Assert.Empty(Rows);
    }

    [Fact]
    public void A_row_opens_its_course_only_while_the_window_lists_it()
    {
        var session = Session();
        session.Open(Rows.First(row => row.Course == "AMSC"));
        Assert.Equal([ShellPage.Course(102)], _went);
        Publish(session, Model.Courses, EngineEventKind.Courses, courses => courses["courses"]!.AsArray().Single(course => (long)course!["id"]! == 102)!["isEnabled"] = false);
        session.Open(Rows.First(row => row.CourseId == 102));
        Assert.Single(_went);
    }

    // ----- A click on what arrived (#932) -----

    private readonly string _root = Directory.CreateTempSubdirectory("news-").FullName;
    private string Lecture => Path.GetFullPath(Path.Combine(_root, "NAML", "Slide", "lezione.pdf"));

    /// <summary>The news of one thing, with the id the engine gives it, of a course that is not synced.</summary>
    private NewsSession Arrived(string id, string kind)
    {
        Change(Model.Settings, settings => settings["rootPath"] = _root);
        Directory.CreateDirectory(Path.GetDirectoryName(Lecture)!);
        File.WriteAllText(Lecture, "");
        Change(Model.Courses, courses => courses["courses"]!.AsArray().Single(course => (long)course!["id"]! == 101)!["isEnabled"] = false);
        Change(Model.News, news =>
        {
            var item = news["items"]![0]!.DeepClone();
            (item["id"], item["courseId"], item["kind"]) = (id, 101, kind);
            news["items"] = new JsonArray(item);
        });
        return Session();
    }

    /// <summary>The engine read the files of the course, as its page would show them.</summary>
    private void Listed(NewsSession session, string? state = "synced", bool isLoading = false, ulong? generation = null, string path = "Slide/lezione.pdf", bool failed = false)
    {
        _generation++;
        var document = JsonNode.Parse(_documents[(Model.Course, 101)])!.AsObject();
        document["generation"] = generation ?? (ulong)_generation;
        (document["course"]!["id"], document["course"]!["folder"]) = (101, "NAML");
        document["materials"] = new JsonObject { ["isLoaded"] = !isLoading, ["isLoading"] = isLoading, ["isBusy"] = false, ["problem"] = failed ? new JsonObject { ["kind"] = "failed", ["text"] = "x" } : null, ["undo"] = null, ["excludedUpdates"] = new JsonArray() };
        document["files"] = state is null ? [] : new JsonArray(new JsonObject
        {
            ["id"] = "r/9", ["path"] = path, ["name"] = "lezione.pdf", ["folder"] = "Slide", ["extension"] = "pdf", ["iconKey"] = "pdf",
            ["modified"] = "2026-12-01T10:00:00Z", ["bytes"] = 1, ["state"] = state, ["updatedOnMoodle"] = false, ["isLocallyModified"] = false,
        });
        _documents[(Model.Course, 101)] = document.ToJsonString();
        session.Published(EngineEventKind.Courses);
    }

    [Fact]
    public void A_lesson_plays()
    {
        var session = Arrived("101/lesson/rec/1", "lesson");
        session.Open(Assert.Single(Rows));
        Assert.Equal([ShellPage.Lesson("rec/1", 101)], _went);
        Assert.Empty(_listed);
    }

    [Theory]
    [InlineData("101/file/r/9", "added")]
    [InlineData("101/file/r/9#2", "updated")]
    [InlineData("101/moved/r/9", "moved")]
    public void A_file_opens_from_where_it_is_now(string id, string kind)
    {
        var session = Arrived(id, kind);
        session.Open(Assert.Single(Rows));
        Assert.Equal([101L], _listed);
        Listed(session, isLoading: true);
        Assert.Empty(_files);
        Listed(session);
        Assert.Equal([(Lecture, true)], _files);
        Assert.Equal([101L, 0L], _listed); // given up once answered
        Assert.Empty(_went);
        Listed(session);
        Assert.Single(_files);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("trashed")]
    [InlineData("excluded")]
    public void A_file_that_is_not_there_any_more_says_so_and_opens_nothing(string? state)
    {
        var session = Arrived("101/file/r/9", "added");
        session.Open(Assert.Single(Rows));
        Listed(session, state);
        Assert.Empty(_files);
        Assert.Equal(Texts("it")["it_s_no_longer_where_beepbar_put_it_you_may_have_228011"], Shown.Problem);
    }

    [Fact]
    public void A_listing_of_before_the_click_is_not_used()
    {
        var session = Arrived("101/file/r/9", "added");
        Listed(session);
        session.Open(Assert.Single(Rows));
        Listed(session, generation: 1);
        Assert.Empty(_files);
    }

    private string Said(string key) => Texts("it")[key];
    private const string Gone = "it_s_no_longer_where_beepbar_put_it_you_may_have_228011", NoFolder = "the_materials_folder_can_t_be_reached_it_may_be_5d06a4",
        Unchecked = "beepbar_couldn_t_check_this_file_try_again_short_47afa8";

    [Fact]
    public void A_file_deleted_by_hand_after_the_listing_is_not_there()
    {
        var session = Arrived("101/file/r/9", "added");
        session.Open(Assert.Single(Rows));
        File.Delete(Lecture);
        Listed(session);
        Assert.Empty(_files);
        Assert.Equal(Said(Gone), Shown.Problem);
    }

    [Fact]
    public void A_path_that_leads_out_of_the_course_is_not_there_and_not_a_folder_problem()
    {
        var session = Arrived("101/file/r/9", "added");
        session.Open(Assert.Single(Rows));
        Listed(session, path: "../../segreto.pdf");
        Assert.Empty(_files);
        Assert.Equal(Said(Gone), Shown.Problem);
    }

    [Fact]
    public void A_folder_that_went_away_says_so()
    {
        var session = Arrived("101/file/r/9", "added");
        session.Open(Assert.Single(Rows));
        Directory.Delete(_root, recursive: true);
        Listed(session, state: null);
        Assert.Equal(Said(NoFolder), Shown.Problem);
    }

    [Fact]
    public void A_listing_that_failed_says_so_and_an_old_failure_of_a_course_page_does_not()
    {
        var session = Arrived("101/file/r/9", "added");
        session.Open(Assert.Single(Rows));
        Listed(session, state: null, failed: true);
        Assert.Equal(Said(Unchecked), Shown.Problem);
        session.Open(Assert.Single(Rows));
        Listed(session, failed: true);
        Assert.Single(_files);
        Assert.Null(Shown.Problem);
    }

    [Fact]
    public void A_click_during_a_sync_says_to_try_again_and_asks_nothing()
    {
        var session = Arrived("101/file/r/9", "added");
        var row = Assert.Single(Rows);
        Change(Model.Tray, tray => tray["canStop"] = true);
        session.Open(row);
        Assert.Empty(_listed);
        Assert.Equal(Said("NewsBusy"), Shown.Problem);
    }

    [Fact]
    public void A_sync_that_starts_before_the_answer_gives_the_file_up_and_says_so()
    {
        var session = Arrived("101/file/r/9", "added");
        session.Open(Assert.Single(Rows));
        Publish(session, Model.Tray, EngineEventKind.SyncStatus, tray => tray["canStop"] = true);
        Assert.Equal([101L, 0L], _listed);
        Assert.Equal(Said("NewsBusy"), Shown.Problem);
        Listed(session);
        Assert.Empty(_files);
        Assert.Equal(Said("NewsBusy"), Shown.Problem); // not gone with the next event of the sync
    }

    [Fact]
    public void A_folder_that_cannot_be_used_says_so()
    {
        var session = Arrived("101/file/r/9", "added");
        Directory.Delete(_root, recursive: true);
        _listing = Status.State;
        session.Open(Assert.Single(Rows));
        Assert.Equal(Texts("it")["the_materials_folder_can_t_be_reached_it_may_be_5d06a4"], Shown.Problem);
    }

    [Fact]
    public void Leaving_before_the_answer_gives_the_listing_up()
    {
        var session = Arrived("101/file/r/9", "added");
        session.Open(Assert.Single(Rows));
        session.Close();
        Assert.Equal([101L, 0L], _listed);
    }

    [Fact]
    public void A_card_shows_its_file_and_nothing_outside_the_courses_folder()
    {
        var session = Session();
        Publish(session, Model.Settings, EngineEventKind.Settings, settings => settings["rootPath"] = @"C:\Corsi");
        session.Reveal(Shown.Cards[0]);
        Assert.Equal([@"C:\Corsi\NAML\I tuoi file\Homework 3.ipynb"], _revealed);
        session.Reveal(Shown.Cards[0] with { Path = "../Altro/x.pdf" });
        session.Reveal(Shown.Cards[0] with { Path = "C:/Windows/x.pdf" });
        Assert.Single(_revealed);
        Publish(session, Model.Settings, EngineEventKind.Settings, settings => settings["rootPath"] = @"D:\");
        session.Reveal(Shown.Cards[0]);
        Assert.Equal(@"D:\NAML\I tuoi file\Homework 3.ipynb", _revealed[^1]);
    }

    [Fact]
    public void A_closed_page_reads_nothing_and_opens_on_everything()
    {
        var session = Session();
        session.Show(NewsTab.Resolve);
        session.SetFilter(NewsFilter.New);
        var card = Shown.Cards[0];
        session.Close();
        int drawn = _drawn.Count;
        _reads = 0;
        foreach (int kind in Enumerable.Range(1, 9)) session.Published(kind);
        session.EngineStarted();
        Assert.Equal((drawn, 0), (_drawn.Count, _reads));
        Click(session, card, 0);
        Assert.Empty(_resolved);
        session.Open(_drawn.Add);
        Assert.Equal((NewsTab.All, NewsFilter.All), (Shown.Tab, Shown.Filter));
    }

    [Fact]
    public void Without_an_engine_the_page_is_empty_and_a_click_is_harmless()
    {
        _running = false;
        var session = Session();
        Assert.True(Shown.Locked);
        Assert.Equal("Nessuna sincronizzazione recente", Shown.Empty?.Title);
        session.Resolve(new NewsCard("x", "x", "x", "", null, "", null, []), 0);
        Assert.Empty(_resolved);
        _running = true;
        session.EngineStarted();
        Assert.Equal(3, Shown.Cards.Count);
    }

    [Fact]
    public void In_English_too()
    {
        Session("en");
        Assert.Equal("You edited it on your PC and a new version arrived on WeBeep.", Shown.Cards[0].Message);
        Assert.Equal("Last sync: today at 10:42", Shown.LastSync);
        Assert.Equal("Tue 1 Dec", Rows.ElementAt(4).Detail);
    }
}
