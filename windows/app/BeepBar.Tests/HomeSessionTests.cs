using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

/// <summary>Home: what each part says, with the Mac's words, and where a click goes.</summary>
public sealed class HomeSessionTests : IDisposable
{
    private static readonly PointerSpot Spot = new(100, 200, 4);

    private static Dictionary<string, string> Texts(string language) =>
        XDocument.Load(Path.Combine(AppContext.BaseDirectory, $"Resources.{language}.resw")).Root!.Elements("data")
            .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);

    private readonly Dictionary<(int Model, long Argument), string> _documents = Documents("WinHome");
    private readonly List<HomePage> _drawn = [];
    private readonly List<ShellPage> _went = [];
    private readonly List<PanelCommand> _did = [];
    private readonly List<(string Path, bool Open)> _files = [];
    private static readonly TimeSpan DoubleClick = TimeSpan.FromMilliseconds(500);
    private readonly FakeTimeProvider _time = new();
    private readonly Engine _engine;
    private readonly List<string> _asked = [];
    private readonly List<bool> _told = [];
    /// <summary>The lists of lessons asked for, apart from what the clicks ask.</summary>
    private readonly List<string> _lookups = [];
    private int _answer = Status.Ok;
    private int _reads;
    private bool _running = true;
    /// <summary>How a page is made away from the UI thread: at once, unless a test holds it.</summary>
    private Func<Func<HomePage>, Task<HomePage>> _make = make => Task.FromResult(make());

    public HomeSessionTests() => _engine = Engine.Create(new FixtureNative(_documents)
    {
        Folders = (name, arguments) =>
        {
            if (name == "HomeShow") _told.Add((bool)arguments[0]!);
            else (name == "RecordingsRefresh" ? _lookups : _asked).Add($"{name} {string.Join(' ', arguments)}".TrimEnd());
            return _answer;
        },
    }, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
    public void Dispose() => _engine.Dispose();

    private static Dictionary<(int, long), string> Documents(string board)
    {
        using var json = typeof(HomeSessionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json).Documents(board);
    }

    private HomeSession Session(string language = "it", TimeProvider? time = null, Action<int>? beforeRead = null)
    {
        var texts = Texts(language);
        var builder = new HomeBuilder(new EngineText(key => texts[key], CultureInfo.GetCultureInfo("it-IT"), time ?? new ParityClock()));
        var session = new HomeSession(() => { _reads++; beforeRead?.Invoke(_reads); return _running ? _engine : null; }, builder, _went.Add, (file, open) => _files.Add((file, open)), _did.Add, new LessonClicks(_time, DoubleClick), make => _make(make), _time);
        session.Open(_drawn.Add);
        return session;
    }

    private HomePage Shown => _drawn[^1];

    private void Change(int model, Action<JsonObject> change, long argument = 0)
    {
        var document = JsonNode.Parse(_documents[(model, argument)])!.AsObject();
        change(document);
        _documents[(model, argument)] = document.ToJsonString();
    }

    private void Card(int index, Action<JsonObject> change) => Change(Model.Home, home => change(home["cards"]![index]!.AsObject()));

    private void Confirm(HomeSession session, string id)
    {
        Change(Model.Home, home => home["completedLessonIds"] = new JsonArray(id));
        session.Published(EngineEventKind.Recordings);
    }

    // ----- Courses -----

    [Fact]
    public void Each_course_says_what_is_left_and_offers_its_next_lesson_as_on_the_board()
    {
        Session();
        Assert.Equal("27 da guardare · ~43 h", Shown.CoursesNote);
        Assert.Equal(
        [
            "NAML | 10 da guardare · ~15 h | 1 nuova | Un po' indietro | 3 file | L15 · Gradient descent and variants | 62% | 14/24",
            "AMSC | 5 da guardare · ~8 h | 1 nuova | Un po' indietro | 1 file | L17 · MPI collective operations | 38% | 15/20",
            "Parallel Computing | 2 da guardare · ~3 h |  | Quasi in pari |  | L21 · CUDA streams | 1 h 31 | 20/22",
            "NMPDE | 10 da guardare · ~17 h | 1 nuova | Indietro | 1 file | L5 · Finite elements in 1D | 1 h 42 | 6/16",
        ], Shown.Cards.Select(card => $"{card.Title} | {card.Meta} | {card.New} | {card.StatusText} | {card.Files} | {card.Next?.Title} | {card.Next?.Amount} | {card.Done}/{card.Total}"));
        Assert.Equal(["Riprendi", "Riprendi", "Inizia", "Inizia"], Shown.Cards.Select(card => card.Next!.Verb));
        Assert.All(Shown.Cards, card => Assert.NotNull(card.MarkTarget));
    }

    // ----- Layouts -----

    /// <summary>A Home with every lesson of its courses, in the given layout.</summary>
    private HomeSession Session(HomeLayout layout)
    {
        HomeFixtures.Fill(_documents);
        var session = Session();
        session.Layout = layout;
        return session;
    }

    [Fact]
    public void Only_the_plan_of_the_layout_on_screen_is_made()
    {
        var session = Session(HomeLayout.Week);
        Assert.Equal((true, true, false, false), (Shown.Go is not null, Shown.Week is not null, Shown.Mosaic is not null, Shown.Semester is not null));
        session.Layout = HomeLayout.Mosaic;
        Assert.Equal((true, false, true, false), (Shown.Go is not null, Shown.Week is not null, Shown.Mosaic is not null, Shown.Semester is not null));
        session.Layout = HomeLayout.Semester;
        Assert.Equal((true, false, false, true), (Shown.Go is not null, Shown.Week is not null, Shown.Mosaic is not null, Shown.Semester is not null));
        int drawn = _drawn.Count;
        session.Layout = HomeLayout.Semester;
        Assert.Equal(drawn, _drawn.Count);
        session.Layout = HomeLayout.Column;
        Assert.Equal((null, null, null, null), (Shown.Go, Shown.Week, Shown.Mosaic, Shown.Semester));
    }

    [Fact]
    public void The_note_of_the_courses_follows_the_layout()
    {
        var session = Session(HomeLayout.Week);
        Assert.Equal("30 nov – 4 dic", Shown.CoursesNote);
        session.Layout = HomeLayout.Mosaic;
        Assert.Equal("ore da guardare, per corso", Shown.CoursesNote);
        session.Layout = HomeLayout.Semester;
        Assert.EndsWith("lezioni viste", Shown.CoursesNote);
    }

    [Fact]
    public void The_lessons_of_the_weeks_are_not_listed_twice()
    {
        var session = Session(HomeLayout.Column);
        var column = Shown.Lessons.ToArray();
        session.Layout = HomeLayout.Week;
        string[] shown = [.. new[] { Shown.Week!.Current, Shown.Week.Last }.SelectMany(week => week.Days).SelectMany(day => day.Slots).Select(slot => slot.Lesson?.Id).OfType<string>()];
        Assert.NotEmpty(column.Select(row => row.Id).Intersect(shown));
        Assert.Empty(Shown.Lessons.Select(row => row.Id).Intersect(shown));
        Assert.True(Shown.Lessons.Count is > 0 and <= 8);
    }

    [Fact]
    public void When_the_weeks_have_all_that_is_left_the_list_says_so()
    {
        HomeFixtures.Fill(_documents, perCourse: 3);
        Change(Model.Home, home =>
        {
            foreach (var lesson in home["cards"]!.AsArray().SelectMany(card => card!["lessons"]!.AsArray()).Where(lesson => string.CompareOrdinal((string)lesson!["date"]!, "2026-11-23") < 0))
                (lesson!["isDone"], lesson["fraction"]) = (true, 1);
        });
        Session().Layout = HomeLayout.Week;
        Assert.Equal((0, null, Texts("it")["the_rest_is_already_in_the_week_on_the_left_7ed350"]), (Shown.Lessons.Count, Shown.MoreLessons, Shown.LessonsEmpty));
    }

    [Fact]
    public void Start_here_opens_the_lesson_or_the_news()
    {
        var session = Session(HomeLayout.Mosaic);
        session.Start(Shown.Go!);
        Assert.Equal(ShellPage.Lesson(Shown.Go!.LessonId!, Shown.Go.CourseId), Assert.Single(_went));
        session.Start(new(HomeGoKind.Files, ""));
        Assert.Equal(new ShellPage(ShellPageKind.News), _went[^1]);
        session.Start(new(HomeGoKind.CaughtUp, ""));
        Assert.Equal(2, _went.Count);
    }

    [Fact]
    public void The_box_of_a_lesson_of_the_week_marks_and_unmarks()
    {
        var session = Session(HomeLayout.Week);
        var lessons = Shown.Week!.Last.Days.SelectMany(day => day.Slots).Select(slot => slot.Lesson).OfType<HomeLesson>().ToArray();
        var left = lessons.First(lesson => !lesson.IsDone);
        session.Toggle(left);
        Confirm(session, left.Id);
        Assert.True(Shown.Toast!.CanUndo);
        session.Toggle(left with { IsDone = true });
        Assert.Null(Shown.Toast);
        session.Toggle(left with { CheckboxEnabled = false });
        Assert.Equal([$"RecordingsSetDone {left.Id} True False", $"RecordingsSetDone {left.Id} False False"], _asked);
        _answer = Status.State;
        session.Toggle(left with { IsDone = true });
        Assert.False(Shown.Toast!.CanUndo);
    }

    [Fact]
    public void A_change_outside_the_courses_leaves_their_pane_alone()
    {
        Session(HomeLayout.Semester);
        var before = Shown;
        Change(Model.Home, home => home["toResolve"] = 9);
        Session().Layout = HomeLayout.Semester;
        Assert.NotEqual(before.ToResolve, Shown.ToResolve);
        Assert.True(Shown.HasCoursesOf(before));
        Card(0, card => card["lessons"]![0]!["isDone"] = false);
        Card(0, card => (card["lessons"]![0]!["fraction"], card["toWatch"]) = (0, 11));
        Session().Layout = HomeLayout.Semester;
        Assert.False(Shown.HasCoursesOf(before));
    }

    [Fact]
    public void The_courses_pane_follows_its_empty_sentence()
    {
        Change(Model.Home, home => home["cards"] = new JsonArray());
        Change(Model.Account, account => account["state"] = "notConnected");
        var session = Session();
        var before = Shown;
        Assert.NotNull(before.CoursesEmpty);
        Change(Model.Account, account => account["state"] = "connected");
        session.Published(EngineEventKind.Account);
        Assert.NotEqual(before.CoursesEmpty, Shown.CoursesEmpty);
        Assert.False(Shown.HasCoursesOf(before));
    }

    [Theory]
    [InlineData("loading", true, "10 da guardare · ~15 h", "Caricamento…")]
    [InlineData("loading", false, "Caricamento…", null)]
    [InlineData("failed", true, "10 da guardare · ~15 h", "Non aggiornato")]
    [InlineData("failed", false, "Non aggiornato", null)]
    public void A_list_that_has_not_arrived_is_never_nothing_new(string state, bool saved, string meta, string? note)
    {
        Card(0, card =>
        {
            (card["lessonsState"], card["isPending"], card["hasLessons"], card["nextLessonId"], card["markTargetLessonId"]) = (state, true, saved, null, null);
            if (!saved) (card["total"], card["toWatch"]) = (0, 0);
        });
        Session();
        var shown = Shown.Cards[0];
        Assert.Equal((meta, note), (shown.Meta, shown.PendingNote));
        Assert.Null(shown.Next);
        Assert.Null(shown.Summary);
        Assert.Null(shown.MarkTarget);
    }

    [Theory]
    [InlineData(0, "Nessuna novità", "Niente di nuovo")]
    [InlineData(1, "1 file nuovo", "1 file nuovo")]
    [InlineData(3, "3 file nuovi", "3 file nuovi")]
    public void A_course_without_lessons_speaks_of_its_files(int files, string meta, string summary)
    {
        Card(0, card =>
        {
            (card["hasLessons"], card["total"], card["toWatch"], card["newLessons"], card["newFiles"]) = (false, 0, 0, 0, files);
            (card["nextLessonId"], card["markTargetLessonId"], card["histogram"]) = (null, null, new JsonArray());
            if (files == 0) card["lastFileName"] = null;
        });
        Session();
        var card = Shown.Cards[0];
        Assert.Equal((meta, summary, files == 0 ? null : "Ultimo: Lecture 24 - Graph neural networks.pdf"), (card.Meta, card.Summary, card.LastFile));
        Assert.Null(card.StatusText);
    }

    [Fact]
    public void A_finished_course_says_so()
    {
        Card(0, card => (card["toWatch"], card["newLessons"], card["status"], card["nextLessonId"], card["markTargetLessonId"]) = (0, 0, "caughtUp", null, null));
        Session();
        var card = Shown.Cards[0];
        Assert.Equal(("24 lezioni, tutte fatte", "Tutte le 24 lezioni fatte", "In pari", ""), (card.Meta, card.Summary, card.StatusText, card.ToWatch));
        Assert.True(card.IsDone);
        Assert.Null(card.Next);
    }

    [Fact]
    public void A_lesson_that_needs_the_university_sign_in_says_so()
    {
        Card(0, card => (card["needsPlaySignIn"], card["playAction"]) = (true, "signIn"));
        var session = Session();
        Assert.Equal(("Accedi con Polimi per riprodurre", "", true), (Shown.Cards[0].Next!.Title, Shown.Cards[0].Next!.Amount, Shown.Cards[0].Next!.NeedsSignIn));
        session.Play(Shown.Cards[0]);
        Assert.Equal("RecordingsSignIn", Assert.Single(_asked));
    }

    [Theory]
    [InlineData("connected", "Nessun corso sincronizzato. Scegli quali sincronizzare dai corsi «Non sincronizzati» nella barra laterale.")]
    [InlineData("notConnected", "Accedi a WeBeep per vedere i tuoi corsi.")]
    public void Without_courses_the_page_says_what_to_do(string account, string text)
    {
        Change(Model.Home, home => home["cards"] = new JsonArray());
        Change(Model.Account, model => model["state"] = account);
        Session();
        Assert.Equal(text, Shown.CoursesEmpty);
    }

    // ----- Lessons -----

    [Fact]
    public void The_lessons_are_the_boards()
    {
        Session();
        Assert.Equal(
        [
            "NAML | Lezione 24 · Graph neural networks | Nuova · mar 1 dic | 1 h 36",
            "AMSC | Lezione 20 · Testing and CI | Nuova · lun 30 nov | 1 h 44",
            "NMPDE | Lezione 16 · Navier–Stokes | Nuova · lun 30 nov | 1 h 44",
            "PC | Lezione 22 · Multi-GPU | ven 27 nov | 1 h 32",
            "NAML | Lezione 23 · Training in practice | gio 26 nov | 1 h 35",
            "NMPDE | Lezione 15 · The inf-sup condition | gio 26 nov | 1 h 43",
        ], Shown.Lessons.Take(6).Select(row => $"{row.Course} | {row.Title} | {row.Detail} | {row.Amount}"));
        Assert.Equal("Altre 19 nei corsi", Shown.MoreLessons);
        Assert.Null(Shown.LessonsEmpty);
    }

    [Fact]
    public void A_lesson_in_progress_says_what_is_left()
    {
        Change(Model.Home, home => (home["lessonRows"]![0]!["fraction"], home["lessonRows"]![0]!["progress"]) = (.5, .5));
        Session();
        Assert.Equal(("48 min rimasti", .5), (Shown.Lessons[0].Amount, Shown.Lessons[0].Progress));
    }

    [Theory]
    [InlineData("loaded", "Nessuna lezione da guardare.")]
    [InlineData("loading", "Caricamento lezioni…")]
    [InlineData("failed", "Le lezioni non sono aggiornate.")]
    public void No_lessons_says_why(string state, string text)
    {
        Change(Model.Home, home => (home["lessonRows"], home["moreLessons"], home["cards"]![1]!["lessonsState"]) = (new JsonArray(), 0, state));
        Session();
        Assert.Equal(text, Shown.LessonsEmpty);
        Assert.Null(Shown.MoreLessons);
    }

    [Theory]
    [InlineData("norec", "polimi")]
    [InlineData("ok", "unipd-stem")]
    public void Without_recordings_there_is_no_list_of_lessons(string state, string site)
    {
        Change(Model.Tray, tray => tray["shellState"] = state);
        Change(Model.Settings, settings => settings["moodleSite"] = site);
        Session();
        Assert.False(Shown.ShowsLessons);
    }

    [Theory]
    [InlineData("syncing")]
    [InlineData("pending")]
    [InlineData("offline")]
    public void A_state_that_hides_whether_recordings_are_on_leaves_the_list_as_it_was(string state)
    {
        Change(Model.Tray, tray => tray["shellState"] = state);
        Session();
        Assert.True(Shown.ShowsLessons);
        Change(Model.Home, home =>
        {
            home["lessonRows"] = new JsonArray();
            foreach (var card in home["cards"]!.AsArray()) card!["hasLessons"] = false;
        });
        Session();
        Assert.False(Shown.ShowsLessons);
    }

    [Theory]
    [InlineData("ok")]
    [InlineData("caughtup")]
    [InlineData("polimi")]
    public void With_recordings_on_the_list_is_there_before_the_first_lesson(string state)
    {
        Change(Model.Tray, tray => tray["shellState"] = state);
        Change(Model.Home, home =>
        {
            (home["lessonRows"], home["moreLessons"]) = (new JsonArray(), 0);
            foreach (var card in home["cards"]!.AsArray()) card!["hasLessons"] = false;
        });
        Session();
        Assert.True(Shown.ShowsLessons);
    }

    [Fact]
    public void What_is_left_is_rounded_as_on_the_mac()
    {
        Change(Model.Home, home => (home["lessonRows"]![0]!["minutes"], home["lessonRows"]![0]!["fraction"], home["lessonRows"]![0]!["progress"]) = (93, .5, .5));
        Session();
        Assert.Equal("47 min rimasti", Shown.Lessons[0].Amount);
    }

    // ----- Files -----

    [Fact]
    public void The_new_files_are_the_boards()
    {
        Session();
        Assert.Equal(("Nuovi materiali", "5 da ieri", true, "3 file da risolvere"), (Shown.FilesTitle, Shown.FilesNote, Shown.HasNewFiles, Shown.ToResolve));
        Assert.Equal(
        [
            "Problem set 9.pdf | NAML · Problem set | True | oggi 10:41",
            "Lecture 24 - Graph neural networks.pdf | NAML · Slide | True | oggi 09:58",
            "Lab 08 - MPI collectives.pdf | AMSC · Laboratori | True | oggi 09:30",
            "Lecture 16 - Navier-Stokes.pdf | NMPDE · Slide | True | oggi 08:12",
            "Lab 07 - Autodiff.ipynb | NAML · Esercitazioni | True | ieri 18:20",
        ], Shown.Files.Select(file => $"{file.Name} | {file.Place} | {file.IsNew} | {file.Time}"));
    }

    [Fact]
    public void An_older_file_says_its_day()
    {
        Change(Model.Home, home => home["fileRows"]![0]!["file"]!["modified"] = "2026-11-28T17:20:00Z");
        Session();
        Assert.Equal("sab 28 nov", Shown.Files[0].Time);
    }

    [Fact]
    public void Without_new_files_the_recent_ones_take_their_place()
    {
        Change(Model.Home, home =>
        {
            home["newFilesTotal"] = 0;
            foreach (var row in home["fileRows"]!.AsArray()) row!["file"]!["state"] = "synced";
        });
        Session();
        Assert.Equal(("Materiali recenti", "niente di nuovo dalle 10:42", false), (Shown.FilesTitle, Shown.FilesNote, Shown.HasNewFiles));
        Assert.All(Shown.Files, file => Assert.False(file.IsNew));
    }

    [Fact]
    public void No_files_at_all_says_so_unless_some_wait_for_a_choice()
    {
        Change(Model.Home, home => (home["newFilesTotal"], home["fileRows"], home["toResolve"]) = (0, new JsonArray(), 0));
        Change(Model.Tray, tray => tray["lastSyncAt"] = null);
        Session();
        Assert.Equal(("Nessun materiale disponibile.", "niente di nuovo", null), (Shown.FilesEmpty, Shown.FilesNote, Shown.ToResolve));
        Change(Model.Home, home => home["toResolve"] = 1);
        Session();
        Assert.Equal((null, "1 file da risolvere"), (Shown.FilesEmpty, Shown.ToResolve));
    }

    [Fact]
    public void A_file_opens_from_the_folder_of_its_course_and_nothing_outside_it()
    {
        Change(Model.Settings, settings => settings["rootPath"] = @"D:\Uni");
        Change(Model.Courses, courses => courses["courses"]!.AsArray().First(course => (long)course!["id"]! == 101)!["folder"] = "NAML 2026");
        Change(Model.Home, home => home["fileRows"]![1]!["file"]!["path"] = "../../segreto.pdf");
        var session = Session();
        session.OpenFile(Shown.Files[0]);
        session.Reveal(Shown.Files[0]);
        session.OpenFile(Shown.Files[1]);
        Assert.Equal([(@"D:\Uni\NAML 2026\Problem set\Problem set 9.pdf", true), (@"D:\Uni\NAML 2026\Problem set\Problem set 9.pdf", false)], _files);
    }

    [Theory]
    [InlineData("setup.exe")]
    [InlineData("macro.PS1")]
    [InlineData("link.lnk")]
    [InlineData("notes")]
    public void A_file_that_can_run_is_only_shown_in_its_folder(string name)
    {
        // The teacher's upload would start with the user's rights.
        Change(Model.Settings, settings => settings["rootPath"] = @"D:\Uni");
        Change(Model.Home, home => (home["fileRows"]![0]!["file"]!["path"], home["fileRows"]![0]!["file"]!["name"]) = (name, name));
        var session = Session();
        session.OpenFile(Shown.Files[0]);
        Assert.Equal([(@"D:\Uni\NAML\" + name, false)], _files);
    }

    /// <summary>The engine reads the files of all the courses only while someone looks.</summary>
    [Fact]
    public void The_engine_knows_while_Home_is_on_screen()
    {
        _running = false;
        var session = Session();
        Assert.Empty(_told);
        _running = true;
        session.EngineStarted();
        session.Published(EngineEventKind.Courses);
        Assert.Equal([true], _told);
        session.Close();
        session.Close();
        session.EngineStarted();
        Assert.Equal([true, false], _told);
    }

    /// <summary>The engine reads the files again after every sync for a Home on screen: not for a minimised window.</summary>
    [Fact]
    public void Home_in_a_minimised_window_is_not_on_screen()
    {
        _running = false;
        var session = Session();
        session.Visible(false);
        _running = true;
        session.EngineStarted();
        Assert.DoesNotContain(true, _told);
        session.Visible(true);
        session.Visible(true);
        Assert.Equal([true], _told);
        session.Visible(false);
        session.Close();
        Assert.Equal([true, false], _told);
        session.Visible(true);
        Assert.Equal([true, false], _told); // another page is there now
    }

    // ----- The lists of the lessons -----

    private const string Lookup = "RecordingsRefresh 0 False";

    private void Loading(int card) => Card(card, item => item["lessonsState"] = "loading");

    private void Access(string access) => Change(Model.Settings, settings => settings["recordings"]!["access"] = access);

    [Fact]
    public void Opening_Home_asks_for_the_lessons_once()
    {
        Loading(0);
        Session();
        Assert.Equal([Lookup], _lookups);
    }

    [Fact]
    public void A_course_that_starts_loading_is_asked_for_and_only_once()
    {
        var session = Session();
        Loading(0);
        session.Published(EngineEventKind.Recordings);
        Assert.Equal([Lookup, Lookup], _lookups);

        // Every answer of the engine is an event: asking on each would never end.
        foreach (int kind in (int[])[EngineEventKind.Recordings, EngineEventKind.Courses, EngineEventKind.Settings, EngineEventKind.SyncStatus])
            session.Published(kind);
        Card(0, item => item["lessonsState"] = "failed");
        session.Published(EngineEventKind.Recordings);
        Loading(0);
        session.Published(EngineEventKind.Recordings);
        Assert.Equal(2, _lookups.Count);
    }

    [Fact]
    public void An_engine_that_starts_after_Home_opened_is_asked()
    {
        _running = false;
        var session = Session();
        Assert.Empty(_lookups);
        _running = true;
        session.EngineStarted();
        Assert.Equal([Lookup], _lookups);
    }

    [Fact]
    public void Home_opened_again_asks_again()
    {
        var session = Session();
        session.Close();
        session.Open(_drawn.Add);
        Assert.Equal([Lookup, Lookup], _lookups);
    }

    [Fact]
    public void A_minimised_Home_asks_only_once_it_is_on_screen()
    {
        _running = false;
        var session = Session();
        session.Visible(false);
        _running = true;
        session.EngineStarted();
        Loading(0);
        session.Published(EngineEventKind.Recordings);
        Assert.Empty(_lookups);
        session.Visible(true);
        session.Visible(false);
        session.Visible(true);
        Assert.Equal([Lookup], _lookups);
    }

    [Fact]
    public void Nothing_is_asked_while_the_archive_cannot_answer_and_everything_once_it_can()
    {
        Loading(0);
        Access("needsSignIn");
        var session = Session();
        Assert.Empty(_lookups);
        foreach (string access in (string[])["signingIn", "off"])
        {
            Access(access);
            session.Published(EngineEventKind.Recordings);
        }
        Assert.Empty(_lookups);

        Access("ready");
        session.Published(EngineEventKind.Recordings);
        Access("needsSignIn");
        session.Published(EngineEventKind.Recordings);
        Access("ready");
        session.Published(EngineEventKind.Recordings);
        Assert.Equal([Lookup, Lookup], _lookups);
    }

    [Fact]
    public void Another_account_asks_again()
    {
        var session = Session();
        Change(Model.Account, account => account["userId"] = 2);
        session.Published(EngineEventKind.Account);
        Assert.Equal([Lookup, Lookup], _lookups);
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

    // ----- Notices above the courses -----

    [Fact]
    public void A_quiet_page_has_no_notices()
    {
        Session();
        Assert.Empty(Shown.Notices);
    }

    [Fact]
    public void What_keeps_the_page_from_being_true_is_said_above_the_courses()
    {
        Change(Model.Tray, tray => tray["shellState"] = "webeep");
        Change(Model.Courses, courses => courses["loadError"] = "WeBeep non risponde.");
        var session = Session();
        Assert.Equal([("Elenco corsi non aggiornato", "WeBeep non risponde.", "Riprova"), ("Accedi di nuovo", "i materiali sono fermi", "Accedi")],
            Shown.Notices.Select(notice => (notice.Title, notice.Detail, notice.Action)));
        session.Act(Shown.Notices[1]);
        Assert.Equal([PanelCommand.SignInWeBeep], _did);
    }

    [Theory]
    [InlineData("webeep", PanelCommand.SignInWeBeep)]
    [InlineData("polimi", PanelCommand.SignInPolimi)]
    [InlineData("nofolder", PanelCommand.ChooseFolder)]
    public void A_notice_does_what_the_one_of_the_tray_panel_does(string state, object command)
    {
        Change(Model.Tray, tray => tray["shellState"] = state);
        var session = Session();
        session.Act(Assert.Single(Shown.Notices));
        Assert.Equal([(PanelCommand)command], _did);
        Assert.Empty(_went); // the settings opened on the tab they were left on, and nothing else happened
    }

    [Fact]
    public void A_course_list_that_was_not_read_can_be_asked_again() // as on the Mac, #933
    {
        Change(Model.Courses, courses => courses["loadError"] = "WeBeep non risponde.");
        var session = Session();
        session.Act(Assert.Single(Shown.Notices));
        Assert.Equal([PanelCommand.RefreshCourses], _did);
    }

    [Fact]
    public void The_saved_course_list_says_from_when_it_is_and_can_be_refreshed()
    {
        Change(Model.Courses, courses => (courses["freshness"], courses["savedAt"]) = ("saved", "2026-11-28T17:20:00Z"));
        var session = Session();
        var notice = Assert.Single(Shown.Notices);
        Assert.Equal(("Elenco salvato", "28 nov 18:20", "Aggiorna"), (notice.Title, notice.Detail, notice.Action));
        session.Act(notice);
        Assert.Equal([PanelCommand.RefreshCourses], _did);
    }

    private void SavedList(bool loading = false, string? error = null) => Change(Model.Courses, courses =>
        (courses["freshness"], courses["savedAt"], courses["isLoading"], courses["loadError"]) = ("saved", "2026-11-28T17:20:00Z", loading, error));

    [Fact]
    public void At_launch_the_saved_list_is_not_announced_while_it_is_being_read_again()
    {
        SavedList(loading: true);
        var session = Session();
        Assert.Empty(Shown.Notices);
        SavedList(); // the read ended and the list is still the saved one
        session.Published(EngineEventKind.Courses);
        Assert.Equal("Elenco salvato", Assert.Single(Shown.Notices).Title);
    }

    [Fact]
    public void A_saved_list_that_could_not_be_read_again_says_both()
    {
        SavedList(error: "WeBeep non risponde.");
        Session();
        Assert.Equal(["Elenco corsi non aggiornato", "Elenco salvato"], Shown.Notices.Select(notice => notice.Title));
    }

    [Theory]
    [InlineData(nameof(HomeLayout.Week))]
    [InlineData(nameof(HomeLayout.Mosaic))]
    [InlineData(nameof(HomeLayout.Semester))]
    public void The_saved_list_and_the_sign_in_are_only_said_with_one_card_per_course(string layout)
    {
        SavedList();
        Change(Model.Account, account => account["feedback"] = "Accesso non salvato.");
        var session = Session();
        Assert.Equal(2, Shown.Notices.Count);
        session.Layout = Enum.Parse<HomeLayout>(layout);
        Assert.Empty(Shown.Notices);
    }

    [Fact]
    public void What_the_sign_in_answered_goes_with_the_next_answer()
    {
        Change(Model.Account, account => account["feedback"] = "Accesso non salvato.");
        var session = Session();
        Change(Model.Account, account => account["feedback"] = null); // the engine takes it back as a sign-in starts
        session.Published(EngineEventKind.Account);
        Assert.Empty(Shown.Notices);
    }

    [Fact]
    public void What_the_sign_in_answered_is_said_with_a_way_to_the_account()
    {
        Change(Model.Account, account => account["feedback"] = "Accesso non salvato.");
        var session = Session();
        var notice = Assert.Single(Shown.Notices);
        Assert.Equal(("Accesso", "Accesso non salvato.", "Account"), (notice.Title, notice.Detail, notice.Action));
        session.Act(notice);
        Assert.Equal([PanelCommand.OpenAccount], _did);
    }

    // ----- The menus of the rows -----

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void A_lesson_goes_into_the_watchlist_and_out_of_it(bool listed)
    {
        Change(Model.Home, home => home["lessonRows"]![0]!["inWatchlist"] = listed);
        var session = Session();
        var lesson = Shown.Lessons[0];
        Assert.Equal(listed, lesson.InWatchlist);
        session.Watch(lesson);
        Assert.Equal([$"RecordingsSetWatchlisted {lesson.Id} {lesson.CourseId} {!listed}"], _asked);
        Assert.Null(Shown.Toast);
    }

    [Fact]
    public void A_watchlist_change_that_is_refused_is_said()
    {
        var session = Session();
        _answer = Status.State;
        session.Watch(Shown.Lessons[0]);
        Assert.Equal((false, false), (Shown.Toast is null, Shown.Toast!.CanUndo));
        Assert.Contains("watchlist", Shown.Toast.Text, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void The_path_of_a_file_is_only_given_inside_the_folder_of_its_course()
    {
        Change(Model.Home, home => home["fileRows"]![1]!["file"]!["path"] = "../../segreto.pdf");
        var session = Session();
        string path = session.PathOf(Shown.Files[0])!;
        session.Reveal(Shown.Files[0]);
        Assert.Equal((path, false), Assert.Single(_files));
        Assert.Null(session.PathOf(Shown.Files[1]));
    }

    // ----- Clicks and events -----

    [Fact]
    public void Clicks_go_where_the_mac_goes()
    {
        var session = Session();
        session.OpenCourse(Shown.Cards[1].Id);
        session.Play(Shown.Cards[2]);
        session.Play(Shown.Lessons[0]);
        session.OpenNews();
        session.OpenWatchlist();
        Assert.Equal([ShellPage.Course(102), ShellPage.Lesson(Shown.Cards[2].Next!.LessonId, 103), ShellPage.Lesson(Shown.Lessons[0].Id, Shown.Lessons[0].CourseId), new(ShellPageKind.News), new(ShellPageKind.Watchlist)], _went);
    }

    [Fact]
    public void Without_the_polimi_session_a_lesson_asks_for_it()
    {
        Change(Model.Tray, tray => tray["shellState"] = "polimi");
        var session = Session();
        session.Play(Shown.Cards[0]);
        session.Play(Shown.Lessons[0]);
        Assert.Equal(["RecordingsSignIn", "RecordingsSignIn"], _asked);
        Assert.Empty(_went);
    }

    [Fact]
    public void A_lesson_is_ticked_here_and_the_tick_can_be_taken_back()
    {
        var session = Session();
        var lesson = Shown.Lessons[0];
        session.Tick(lesson, Spot);
        Confirm(session, lesson.Id);
        Assert.Equal(($"{lesson.Title} segnata come fatta", true), (Shown.Toast?.Text, Shown.Toast?.CanUndo));
        session.Undo();
        Assert.Null(Shown.Toast);
        session.Undo();
        // The engine's undo, not an untick, which would block the automatic completion (#933).
        Assert.Equal([$"RecordingsSetDone {lesson.Id} True False", $"RecordingsUndoDone {lesson.Id}"], _asked);
    }

    [Fact]
    public void An_expired_sign_in_keeps_the_identified_owners_lesson_actions() // #918
    {
        Change(Model.Account, account => account["state"] = "expired");
        var session = Session();
        var lesson = Shown.Lessons[0];
        session.Tick(lesson, null);
        Confirm(session, lesson.Id);
        Assert.True(Shown.Toast?.CanUndo);
        session.Undo();
        session.Watch(lesson);
        Assert.Equal([$"RecordingsSetDone {lesson.Id} True False", $"RecordingsUndoDone {lesson.Id}",
            $"RecordingsSetWatchlisted {lesson.Id} {lesson.CourseId} {!lesson.InWatchlist}"], _asked);
    }

    [Theory]
    [InlineData("expired", null)]
    [InlineData("notConnected", 1)]
    public void An_unknown_lesson_owner_cannot_receive_the_click(string state, int? id) // #918
    {
        Change(Model.Account, account => (account["state"], account["userId"]) = (state, id));
        var session = Session();
        session.Mark(Shown.Cards[0], null);
        Assert.Empty(_asked);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void A_publication_between_home_and_account_reads_gets_one_retry(bool settles) // #918
    {
        bool publishing = false;
        var session = Session(beforeRead: read =>
        {
            if (!publishing || read != 2) return; // the first Home read of the event has just returned
            Change(Model.Account, account => account["generation"] = 1234);
            if (settles) Change(Model.Home, home => home["generation"] = 1234);
        });
        publishing = true;
        _reads = 0;
        session.Published(EngineEventKind.Recordings);
        Assert.Equal(7, _reads); // five models and one fresh Home/Account pair
        session.Mark(Shown.Cards[0], null);
        if (settles) Assert.Equal("RecordingsSetDone l101-24 True False", Assert.Single(_asked));
        else Assert.Empty(_asked);
    }

    [Fact]
    public void A_refused_undo_says_so_and_stays_on_offer()
    {
        var session = Session();
        session.Tick(Shown.Lessons[0], Spot);
        Confirm(session, Shown.Lessons[0].Id);
        _answer = Status.State;
        session.Undo();
        Assert.Equal(("Impossibile annullare: la lezione resta segnata come fatta", true), (Shown.Toast?.Text, Shown.Toast?.CanUndo));
        _answer = Status.Ok;
        session.Undo();
        Assert.Null(Shown.Toast);
        Assert.Equal(3, _asked.Count);
    }

    [Fact]
    public void Attended_in_class_marks_the_latest_lesson_of_the_course()
    {
        var session = Session();
        session.Mark(Shown.Cards[0], Spot);
        Assert.Equal("RecordingsSetDone l101-24 True False", Assert.Single(_asked));
        Assert.Null(Shown.Toast);
        Confirm(session, "l101-24");
        Assert.Equal("Lezione 24 segnata come fatta", Shown.Toast?.Text);
        session.HideToast();
        Assert.Null(Shown.Toast);
    }

    [Fact]
    public void An_accepted_tick_without_a_saved_completion_has_no_success_or_undo() // #918
    {
        var session = Session();
        session.Mark(Shown.Cards[0], Spot);
        session.Published(EngineEventKind.Recordings); // history write failed, lesson unchanged
        Assert.Null(Shown.Toast);
        session.Undo();
        Assert.Single(_asked);
    }

    [Fact]
    public void A_later_completion_does_not_revive_an_old_click() // #918
    {
        var session = Session();
        session.Mark(Shown.Cards[0], Spot);
        _time.Advance(TimeSpan.FromSeconds(6));
        Confirm(session, "l101-24");
        Assert.Null(Shown.Toast);
        session.Undo();
        Assert.Single(_asked);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void Another_account_inherits_neither_a_pending_tick_nor_its_undo(bool alreadySaved) // #918
    {
        var session = Session();
        session.Mark(Shown.Cards[0], Spot);
        if (alreadySaved) Confirm(session, "l101-24");
        Change(Model.Account, account => account["userId"] = 2);
        session.Published(EngineEventKind.Account);
        Confirm(session, "l101-24");
        Assert.Null(Shown.Toast);
        session.Undo();
        Assert.Single(_asked);
    }

    [Fact]
    public void Clicks_on_the_old_page_are_ignored_until_the_new_account_is_drawn() // #918
    {
        var waiting = Held();
        var session = Session();
        var card = Shown.Cards[0];
        Change(Model.Account, account => account["userId"] = 2);
        session.Mark(card, null); // the account event has not arrived yet
        session.Published(EngineEventKind.Account);
        session.Mark(card, null); // the event arrived, but the old page is still visible
        session.HideToast(); // drawing an old page must not give it the new owner
        session.Tick(Shown.Lessons[0], null);
        Assert.Empty(_asked);
        waiting.Dequeue()();
        session.Mark(Shown.Cards[0], null); // same lesson ID, now on the right page
        Assert.Equal("RecordingsSetDone l101-24 True False", Assert.Single(_asked));
    }

    [Fact]
    public void Undo_checks_the_account_even_before_the_account_event_arrives() // #918
    {
        var session = Session();
        session.Mark(Shown.Cards[0], null);
        Confirm(session, "l101-24");
        Assert.True(Shown.Toast!.CanUndo);
        Change(Model.Account, account => account["userId"] = 2);
        session.Undo();
        Assert.Null(Shown.Toast);
        Assert.Single(_asked);
    }

    [Fact]
    public void The_second_click_of_a_double_click_does_not_mark_the_lesson_that_comes_after()
    {
        var session = Session();
        session.Mark(Shown.Cards[0], Spot);
        string after = "";
        Card(0, card => card["markTargetLessonId"] = after = (string)card["lessons"]!.AsArray().First(lesson => (string)lesson!["id"]! != "l101-24")!["id"]!);
        Confirm(session, "l101-24");
        session.Mark(Shown.Cards[0], Spot);
        Assert.Equal("RecordingsSetDone l101-24 True False", Assert.Single(_asked));
        Assert.Equal("Lezione 24 segnata come fatta", Shown.Toast?.Text);
        _time.Advance(DoubleClick);
        session.Mark(Shown.Cards[0], Spot);
        Assert.Equal($"RecordingsSetDone {after} True False", _asked[^1]);

        var rows = Shown.Lessons.Where(row => row.Id != after).ToArray();
        _time.Advance(DoubleClick);
        session.Tick(rows[0], Spot);
        session.Tick(rows[1], Spot);
        Assert.Equal(3, _asked.Count);
        Assert.Equal($"RecordingsSetDone {rows[0].Id} True False", _asked[^1]);
    }

    [Fact]
    public void Quick_ticks_on_boxes_in_different_places_or_by_key_and_menu_all_count()
    {
        var session = Session();
        var rows = Shown.Lessons.ToArray();
        session.Tick(rows[0], Spot);
        session.Tick(rows[1], Spot with { Y = Spot.Y + 40 }); // another box, aimed at
        session.Tick(rows[2], null); // Space, or a command of the menu
        Assert.Equal(3, _asked.Count);
    }

    [Fact]
    public void A_tick_that_cannot_be_saved_says_so()
    {
        var session = Session();
        _answer = Status.State;
        session.Tick(Shown.Lessons[0], Spot);
        Assert.Equal(("Impossibile salvare lo stato della lezione. Riprova.", false), (Shown.Toast?.Text, Shown.Toast?.CanUndo));
    }

    [Fact]
    public void The_progress_of_a_sync_draws_nothing_and_a_change_draws_once()
    {
        var session = Session();
        (_reads, int drawn) = (0, _drawn.Count);
        session.Published(EngineEventKind.SyncStatus);
        session.Published(EngineEventKind.Notification);
        Assert.Equal(1, _reads); // the tray alone
        session.Published(EngineEventKind.News);
        Assert.Equal(drawn, _drawn.Count);
        Change(Model.Home, home => home["hoursTotal"] = 40);
        session.Published(EngineEventKind.Courses);
        Assert.Equal((drawn + 1, "27 da guardare · ~40 h"), (_drawn.Count, Shown.CoursesNote));
    }

    [Fact]
    public void Signing_out_takes_the_courses_away()
    {
        // The engine forgets the courses and publishes only the account.
        var session = Session();
        Change(Model.Home, home => (home["cards"], home["lessonRows"], home["fileRows"]) = (new JsonArray(), new JsonArray(), new JsonArray()));
        Change(Model.Account, account => account["state"] = "notConnected");
        session.Published(EngineEventKind.Account);
        Assert.Equal((0, 0, 0, "Accedi a WeBeep per vedere i tuoi corsi."), (Shown.Cards.Count, Shown.Lessons.Count, Shown.Files.Count, Shown.CoursesEmpty));
    }

    [Fact]
    public void A_closed_page_reads_nothing()
    {
        var session = Session();
        session.Close();
        (_reads, int drawn) = (0, _drawn.Count);
        foreach (int kind in Enumerable.Range(1, 9)) session.Published(kind);
        session.Activated(true);
        session.EngineStarted();
        Assert.Equal((0, drawn), (_reads, _drawn.Count));
    }

    [Fact]
    public void Without_an_engine_the_page_is_empty_until_it_starts()
    {
        _running = false;
        var session = Session();
        Assert.Equal((0, 0, null), (Shown.Cards.Count, Shown.Files.Count, Shown.CoursesEmpty));
        _running = true;
        session.EngineStarted();
        Assert.Equal(4, Shown.Cards.Count);
    }

    [Fact]
    public void In_English_too()
    {
        Session("en");
        Assert.Equal("10 to watch · ~15 h", Shown.Cards[0].Meta);
        Assert.Equal("Lesson 24 · Graph neural networks", Shown.Lessons[0].Title);
        Assert.Equal("5 since yesterday", Shown.FilesNote);
    }

    // ----- Away from the UI thread (#858) -----

    /// <summary>Pages that are ready only when the test says so.</summary>
    private Queue<Action> Held()
    {
        var waiting = new Queue<Action>();
        _make = make =>
        {
            var made = new TaskCompletionSource<HomePage>(); // it goes on in the test's thread, inside SetResult
            waiting.Enqueue(() => made.SetResult(make()));
            return made.Task;
        };
        return waiting;
    }

    [Fact]
    public void The_first_page_is_there_at_once_and_the_others_come_when_they_are_made()
    {
        var waiting = Held();
        var session = Session();
        Assert.Single(_drawn);
        Assert.Empty(waiting);
        Change(Model.Home, home => home["toResolve"] = 9);
        session.Published(EngineEventKind.News);
        Assert.Single(_drawn);
        waiting.Dequeue()();
        Assert.Equal(2, _drawn.Count);
        Assert.StartsWith("9 ", Shown.ToResolve);
    }

    [Fact]
    public void Changes_during_the_making_of_a_page_need_one_more_and_the_old_one_is_not_drawn()
    {
        var waiting = Held();
        var session = Session();
        Change(Model.Home, home => home["toResolve"] = 7);
        session.Published(EngineEventKind.News);
        Change(Model.Home, home => home["toResolve"] = 8);
        session.Published(EngineEventKind.News);
        Change(Model.Home, home => home["toResolve"] = 9);
        session.Published(EngineEventKind.News);
        session.Layout = HomeLayout.Week;
        Assert.Single(waiting);
        waiting.Dequeue()();
        Assert.Single(_drawn);
        Assert.Single(waiting);
        waiting.Dequeue()();
        Assert.Empty(waiting);
        Assert.Equal((2, HomeLayout.Week), (_drawn.Count, Shown.Layout));
        Assert.StartsWith("9 ", Shown.ToResolve);
    }

    [Fact]
    public void The_window_that_comes_back_on_another_day_shows_that_day()
    {
        HomeFixtures.Fill(_documents);
        var time = new FakeTimeProvider(new ParityClock().GetUtcNow());
        var session = Session(time: time);
        session.Layout = HomeLayout.Week;
        DateOnly Today() => Shown.Week!.Current.Days.Single(day => day.IsToday).Date;
        Assert.Equal(new(2026, 12, 2), Today());
        time.Advance(TimeSpan.FromDays(1));
        session.Activated(false);
        Assert.Equal(new(2026, 12, 2), Today());
        session.Activated(true);
        Assert.Equal(new(2026, 12, 3), Today());
    }

    [Fact]
    public void A_confirmed_tick_survives_a_refresh_already_under_way()
    {
        var waiting = Held();
        var session = Session();
        Change(Model.Home, home => home["toResolve"] = 9);
        session.Published(EngineEventKind.News);
        session.Mark(Shown.Cards[0], Spot);
        Assert.Null(Shown.Toast);
        Confirm(session, "l101-24");
        waiting.Dequeue()(); // stale page
        Assert.Single(waiting);
        waiting.Dequeue()();
        Assert.StartsWith("9 ", Shown.ToResolve);
        Assert.True(Shown.Toast!.CanUndo);
    }

    [Fact]
    public void A_page_made_for_a_closed_home_is_dropped()
    {
        var waiting = Held();
        var session = Session();
        session.Published(EngineEventKind.News);
        session.Close();
        waiting.Dequeue()();
        Assert.Single(_drawn);
        Assert.Empty(waiting);

        session.Open(_drawn.Add);
        session.Published(EngineEventKind.News);
        session.Close();
        Change(Model.Home, home => home["toResolve"] = 9);
        session.Open(_drawn.Add);
        int drawn = _drawn.Count;
        Assert.StartsWith("9 ", Shown.ToResolve);
        while (waiting.TryDequeue(out var finish)) finish(); // the one from before is not drawn over it
        Assert.Equal(drawn, _drawn.Count);
    }
}
