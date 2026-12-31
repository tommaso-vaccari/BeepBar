using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

/// <summary>The page of a course: what each part says, with the Mac's words, and where a click goes.</summary>
public sealed class CourseSessionTests : IDisposable
{
    private static readonly PointerSpot Spot = new(100, 200, 4);

    private readonly Dictionary<(int Model, long Argument), string> _documents = Documents();
    private readonly List<CoursePage?> _drawn = [];
    private readonly List<ShellPage> _went = [];
    private readonly List<(string Path, bool Open)> _files = [];
    private readonly Engine _engine;
    private int _reads;
    private bool _running;
    private int _listing = Status.Ok;
    private int _answer = Status.Ok;
    /// <summary>What the engine was asked to do with the lessons.</summary>
    private readonly List<string> _asked = [];
    private readonly List<string> _acknowledged = [];
    private bool _syncing;

    public CourseSessionTests() => _engine = Engine.Create(new FixtureNative(_documents)
    {
        Folders = (name, arguments) =>
        {
            if (name == nameof(FixtureNative.FileExcludedUpdateShown))
            {
                _acknowledged.Add(string.Join(' ', arguments));
                return _syncing ? Status.Busy : Status.Ok;
            }
            if (!name.StartsWith("Recordings", StringComparison.Ordinal)) return _listing;
            _asked.Add($"{name} {string.Join(' ', arguments)}".TrimEnd());
            return _answer;
        },
    }, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
    public void Dispose() => _engine.Dispose();

    private static Dictionary<(int, long), string> Documents()
    {
        using var json = typeof(CourseSessionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json).Documents("WinCourse");
    }

    private readonly FakeTimeProvider _time = new();

    private CourseSession Session(string language = "it", long course = 101, bool running = true, Action<CourseFileLayout>? saveFileLayout = null)
    {
        _running = running;
        var texts = XDocument.Load(Path.Combine(AppContext.BaseDirectory, $"Resources.{language}.resw")).Root!.Elements("data")
            .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);
        var builder = new CourseBuilder(new EngineText(key => texts[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock()), @"C:\Users\studente");
        var session = new CourseSession(() => { _reads++; return _running ? _engine : null; }, builder, _went.Add, (file, open) => _files.Add((file, open)), saveFileLayout: saveFileLayout, clicks: new LessonClicks(_time, TimeSpan.FromMilliseconds(500)));
        session.Open(course, _drawn.Add);
        return session;
    }

    private CoursePage Shown => _drawn[^1]!;
    private IEnumerable<string> Lines => Shown.Files.Select(row => $"{new string(' ', row.Depth)}{row.Name}|{row.Badge}|{row.Time}|{row.Size}");

    private void Change(int model, Action<JsonObject> change)
    {
        var key = (model, model == Model.Course ? 101L : 0L);
        var document = JsonNode.Parse(_documents[key])!.AsObject();
        change(document);
        _documents[key] = document.ToJsonString();
    }

    [Fact]
    public void The_cover_is_the_boards()
    {
        Session();
        var cover = Shown.Cover;
        Assert.Equal(("Numerical Analysis for Machine Learning", "Un po' indietro", "Riprendi la lezione 15", "Seguita in aula: segna «Graph neural networks» come fatta"),
            (cover.Title, cover.StatusText, cover.Play, cover.Mark));
        Assert.Equal(["10 da guardare · ~15 h", "14 di 24 fatte", @"Documenti\Polimi\NAML"], cover.Meta);
    }

    [Fact]
    public void The_material_row_preserves_the_engine_icon_kind()
    {
        Change(Model.Course, course => course["files"]!.AsArray().Single(file => (string?)file!["id"] == "l15")!["iconKey"] = "zip");
        Session();
        var file = Shown.Files.Single(row => row.Id == "l15");
        Assert.EndsWith(".pdf", file.Name, StringComparison.OrdinalIgnoreCase);
        Assert.Equal(CourseMaterialIconKey.Zip, file.IconKey);
    }

    [Fact]
    public void File_icons_show_one_folder_and_return_to_the_root_when_it_disappears()
    {
        var session = Session();
        session.ShowFilesAs(CourseFileLayout.Icons);
        Assert.All(Shown.Files, row => Assert.DoesNotContain('/', row.Path));
        var folder = Shown.Files.First(row => row.Id is null);
        string prefix = folder.Path + "/";
        session.ShowFileFolder(folder.Path);
        Assert.Equal(folder.Path, Shown.Choices.FileFolder);
        Assert.NotEmpty(Shown.Files);
        Assert.All(Shown.Files, row => Assert.DoesNotContain('/', row.Path[prefix.Length..]));

        Change(Model.Course, course =>
        {
            var files = course["files"]!.AsArray();
            foreach (var removed in files.Where(row => ((string)row!["path"]!).StartsWith(prefix, StringComparison.Ordinal)).ToArray()) files.Remove(removed);
        });
        session.Published(EngineEventKind.Courses);
        Assert.Empty(Shown.Choices.FileFolder);
        Assert.All(Shown.Files, row => Assert.DoesNotContain('/', row.Path));
    }

    [Fact]
    public void The_gallery_shows_one_folder_as_the_icons_do()
    {
        var session = Session();
        session.ShowFilesAs(CourseFileLayout.Icons);
        var icons = Shown.Files;
        session.ShowFilesAs(CourseFileLayout.Gallery);
        Assert.Equal(icons, Shown.Files);
        Assert.Empty(Shown.Columns);
        string folder = Shown.Files.First(row => row.Id is null).Path;
        session.ShowFileFolder(folder);
        Assert.All(Shown.Files, row => Assert.Equal(folder, CourseFiles.Folder(row.Path)));
    }

    [Fact]
    public void The_columns_are_the_folders_on_the_way_to_the_open_one()
    {
        Change(Model.Course, course =>
        {
            var deep = course["files"]![0]!.DeepClone();
            (deep["id"], deep["folder"], deep["path"]) = ("deep", "Slide/Modulo 2/Aula", $"Slide/Modulo 2/Aula/{deep["name"]}");
            course["files"]!.AsArray().Add(deep);
        });
        var session = Session();
        Assert.Empty(Shown.Columns); // the list has none
        session.ShowFilesAs(CourseFileLayout.Columns);
        Assert.Equal([""], Shown.Columns.Select(column => column.Folder));
        session.ShowFileFolder("Slide/Modulo 2");
        Assert.Equal(["", "Slide", "Slide/Modulo 2"], Shown.Columns.Select(column => column.Folder));
        Assert.All(Shown.Columns, column => Assert.All(column.Files, row => Assert.Equal(column.Folder, CourseFiles.Folder(row.Path))));
        Assert.Equal(Shown.Files, Shown.Columns[^1].Files); // the preview goes through these
        // The folders on the way are marked, and no other row is.
        Assert.Equal(["Slide", "Slide/Modulo 2"], Shown.Columns.SelectMany(column => column.Files).Where(row => row.IsOpen).Select(row => row.Path));
        Assert.Contains(Shown.Columns[^1].Files, row => row.Path == "Slide/Modulo 2/Aula");

        Change(Model.Course, course => course["files"]!.AsArray().RemoveAt(course["files"]!.AsArray().Count - 1));
        session.Published(EngineEventKind.Courses);
        Assert.Equal([""], Shown.Columns.Select(column => column.Folder));
    }

    [Fact]
    public void A_filter_holds_in_every_column()
    {
        var session = Session();
        session.ShowFilesAs(CourseFileLayout.Columns);
        var file = Shown.Columns[0].Files.First(row => row.Id is null);
        session.ShowFileFolder(file.Path);
        session.Show(FileFilter.New);
        Assert.All(Shown.Columns.SelectMany(column => column.Files).Where(row => row.Id is not null), row => Assert.Equal(CourseMaterialState.New, row.State));
        var fresh = Shown.Columns[0].Files.Where(row => row.Id is null).Select(row => row.Path).ToArray();
        Assert.Equal(JsonNode.Parse(_documents[(Model.Course, 101)])!["files"]!.AsArray().Where(row => (string?)row!["state"] == "new").Select(row => ((string)row!["path"]!).Split('/')[0]).Distinct().Order(), fresh.Order());
    }

    /// <summary>A picture of a file is of one state of it.</summary>
    [Fact]
    public void A_file_that_changed_has_another_version()
    {
        Session();
        var before = Shown.Files.First(row => row.Id == "l15").Version;
        Change(Model.Course, course => course["files"]!.AsArray().Single(file => (string?)file!["id"] == "l15")!["bytes"] = 7);
        _drawn.Clear();
        Session();
        Assert.Equal((before.Modified, 7L), Shown.Files.First(row => row.Id == "l15").Version);
    }

    [Fact]
    public void Excluded_files_use_the_list_and_keep_the_icons_preference()
    {
        var session = Session();
        session.ShowFilesAs(CourseFileLayout.Icons);
        session.ToggleExcluded();
        Assert.Equal(CourseFileLayout.List, Shown.Choices.ShownLayout);
        Assert.Equal(CourseFileLayout.Icons, Shown.Choices.FileLayout);
        Assert.NotEmpty(Shown.Excluded);
        session.ToggleExcluded();
        Assert.Equal(CourseFileLayout.Icons, Shown.Choices.ShownLayout);
    }

    [Fact]
    public void The_view_of_the_files_is_saved_when_it_changes()
    {
        var saved = new List<CourseFileLayout>();
        var session = Session(saveFileLayout: saved.Add);
        session.ShowFilesAs(CourseFileLayout.List);
        Assert.Empty(saved);
        session.ShowFilesAs(CourseFileLayout.Icons);
        session.ShowFilesAs(CourseFileLayout.Icons);
        Assert.Equal([CourseFileLayout.Icons], saved);
        session.Close();
        session.Open(101, _drawn.Add);
        Assert.Equal(CourseFileLayout.Icons, Shown.Choices.ShownLayout);
        session.ShowFilesAs(CourseFileLayout.List);
        Assert.Equal([CourseFileLayout.Icons, CourseFileLayout.List], saved);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void The_list_keeps_the_excluded_files_and_the_icons_leave_them(bool icons)
    {
        var session = Session();
        session.ShowFilesAs(icons ? CourseFileLayout.Icons : CourseFileLayout.List);
        session.ToggleExcluded();
        session.ShowFilesAs(CourseFileLayout.List); // checked already: excluded files are always in the list
        Assert.NotEmpty(Shown.Excluded);
        session.ToggleExcluded();
        Assert.Equal(CourseFileLayout.List, Shown.Choices.ShownLayout);
        session.ToggleExcluded();
        session.ShowFilesAs(CourseFileLayout.Icons);
        Assert.Equal((CourseFileLayout.Icons, 0), (Shown.Choices.ShownLayout, Shown.Excluded.Count));
    }

    [Fact]
    public void Another_view_opens_the_folder_of_the_selected_file()
    {
        var session = Session();
        var file = Shown.Files.First(row => row.Id == "l22");
        session.ShowFilesAs(CourseFileLayout.Icons, file);
        Assert.Equal("Slide", Shown.Choices.FileFolder);
        Assert.Contains(Shown.Files, row => row.Id == file.Id);
        session.ShowFilesAs(CourseFileLayout.List, file);
        session.ShowFilesAs(CourseFileLayout.Icons, Shown.Files.First(row => row.Id is null));
        Assert.Empty(Shown.Choices.FileFolder);
    }

    [Fact]
    public void In_the_icons_the_order_turns_round_inside_the_folder_and_the_preview_stays_in_it()
    {
        var session = Session();
        session.ShowFilesAs(CourseFileLayout.Icons);
        session.ShowFileFolder("Slide");
        string[] names = [.. Shown.Files.Select(row => row.Name)];
        Assert.Equal("Lecture 05 - Principal component analysis.pdf", names[0]);
        session.Sort(FileSort.Name);
        Assert.Equal((true, "Slide"), (Shown.Choices.Descending, Shown.Choices.FileFolder));
        Assert.Equal(names.Reverse(), Shown.Files.Select(row => row.Name));
        Assert.Equal(Shown.Files.Where(row => row.Id is not null), session.Previews());
        Assert.All(session.Previews(), row => Assert.StartsWith("Slide/", row.Path, StringComparison.Ordinal));
        session.Sort(FileSort.Size);
        Assert.Equal((false, FileSort.Size), (Shown.Choices.Descending, Shown.Choices.Sort));
    }

    [Theory]
    [InlineData("A/B/C", "A/B", "A/B/C")]
    [InlineData("A/B/C", "A", "A/B")]
    [InlineData("A/B/C", "", "A")]
    public void The_way_back_ends_on_the_folder_just_left(string from, string to, string left) => Assert.Equal(left, CourseFiles.Child(from, to));

    [Theory]
    [InlineData("A/B/C", "A/B", true)]
    [InlineData("A", "", true)]
    [InlineData("A/B", "A/B", false)]
    [InlineData("A/Bis", "A/B", false)]
    [InlineData("", "A/B", false)] // the sync emptied the open folder before the click was handled
    [InlineData("", "", false)]
    public void The_way_back_only_goes_up(string open, string to, bool goes) => Assert.Equal(goes, CourseFiles.IsInside(open, to));

    [Fact]
    public void Lessons_to_do_go_by_week_from_the_oldest()
    {
        Session();
        Assert.Equal("24 lezioni · 14 fatte", Shown.LessonsNote);
        Assert.Equal(
        [
            "Settimana del 26 ott||1 da fare", "15 · Gradient descent and momentum|gio 29 ott|36 min rimasti",
            "Settimana del 2 nov||2 da fare", "16 · Adam and adaptive methods|mar 3 nov|1 h 37", "17 · Stochastic gradient descent|gio 5 nov|1 h 38",
        ], Shown.Lessons.Take(5).Select(row => $"{row.Title}|{row.Detail}|{row.Amount}"));
        Assert.Equal("Nuova · mar 1 dic", Shown.Lessons[^1].Detail);
        Assert.Equal(10, Shown.Lessons.Count(row => row.Id is not null));
    }

    [Fact]
    public void All_the_lessons_go_from_the_newest()
    {
        var session = Session();
        session.Show(LessonFilter.All);
        Assert.Equal(24, Shown.Lessons.Count(row => row.Id is not null));
        Assert.Equal("24 · Graph neural networks", Shown.Lessons[1].Title);
        Assert.Equal(("fatte", true), (Shown.Lessons.Last(row => row.Id is null).Amount, Shown.Lessons[^1].IsDone));
    }

    [Fact]
    public void A_lesson_whose_state_is_not_known_is_neither_done_nor_counted()
    {
        Change(Model.Course, course =>
        {
            foreach (var lesson in course["lessons"]!.AsArray()) lesson!["checkboxVisible"] = false;
            (course["counts"]!["countsKnown"], course["counts"]!["done"], course["counts"]!["toWatch"], course["counts"]!["hoursLeft"], course["counts"]!["status"]) = (false, null, null, null, null);
        });
        Session();
        Assert.Equal(("24 lezioni", null), (Shown.LessonsNote, Shown.Cover.StatusText));
        Assert.Equal([@"Documenti\Polimi\NAML"], Shown.Cover.Meta);
        Assert.Equal(24, Shown.Lessons.Count(row => row.Id is not null));
        Assert.All(Shown.Lessons, row => Assert.True(row is { IsDone: false } && row.Amount is not "fatte"));
    }

    [Theory]
    [InlineData("ready", true, true, false, null, "Ancora nessuna registrazione")]
    [InlineData("ready", false, false, false, null, "Numerical Analysis for Machine Learning")] // no code in the name of the course: no archive to ask
    [InlineData("ready", true, false, false, "Rete assente", "Elenco non disponibile")]
    [InlineData("needsSignIn", true, false, false, null, "Accedi con Polimi per vedere le lezioni")]
    [InlineData("signingIn", true, false, false, null, "Accedi con Polimi per vedere le lezioni")]
    [InlineData("ready", true, false, true, null, null)]
    [InlineData("ready", true, false, false, null, null)] // about to be read
    public void Without_lessons_the_pane_says_why(string access, bool archive, bool listed, bool loading, string? problem, string? title)
    {
        Change(Model.Course, course => course["lessons"] = new JsonArray());
        Recordings(r => (r["access"], r["hasArchive"], r["isListed"], r["isLoading"], r["problem"]) = (access, archive, listed, loading, problem));
        Session();
        Assert.Equal((title, title is null, access == "needsSignIn"), (Shown.LessonsEmpty?.Title, Shown.LessonsLoading, Shown.NeedsSignIn));
    }

    [Fact]
    public void With_the_recordings_off_there_is_no_pane_for_them()
    {
        Change(Model.Course, course => course["lessons"] = new JsonArray());
        Recordings(r => (r["isEnabled"], r["access"]) = (false, "off"));
        Session();
        Assert.False(Shown.ShowsLessons);
    }

    [Theory]
    [InlineData("needsSignIn", "Accedi con Polimi per riprodurre e aggiornare le lezioni.", "Accedi con Polimi per riprodurre")]
    [InlineData("signingIn", "Accedi con Polimi per riprodurre e aggiornare le lezioni.", null)]
    [InlineData("ready", null, "Riprendi la lezione 15")]
    public void Lessons_of_before_the_sign_in_stay_with_a_notice(string access, string? notice, string? play)
    {
        Recordings(r => r["access"] = access);
        Session();
        Assert.Equal((notice, play, access == "ready"), (Shown.LessonsNotice, Shown.Cover.Play, Lesson("l101-15").CanPlay));
    }

    [Fact]
    public void Playing_opens_the_page_of_the_lesson()
    {
        var session = Session();
        session.Play(Lesson("l101-15"));
        session.PlayNext();
        Assert.Equal([ShellPage.Lesson("l101-15", 101), ShellPage.Lesson("l101-15", 101)], _went);

        Recordings(r => r["access"] = "needsSignIn");
        session.Published(EngineEventKind.Recordings);
        _asked.Clear();
        session.Play(Lesson("l101-15"));
        session.PlayNext();
        Assert.Equal((2, "RecordingsSignIn"), (_went.Count, Assert.Single(_asked)));
    }

    [Fact]
    public void A_tick_that_is_not_saved_says_so() // #918 P2-1
    {
        var session = Session();
        session.Tick(Lesson("l101-15"));
        Assert.Null(Shown.LessonsProblem);
        HomeFixtures.Ticked(_documents, "l101-15", saved: false);
        session.Published(EngineEventKind.Recordings);
        Assert.Equal("Impossibile salvare lo stato della lezione. Riprova.", Shown.LessonsProblem);
    }

    [Fact]
    public void A_lesson_ticked_here_stays_where_it_is_until_the_page_closes()
    {
        var session = Session();
        _asked.Clear();
        session.Tick(Lesson("l101-15"));
        Assert.Equal("RecordingsSetDone l101-15 True False", Assert.Single(_asked));
        Save("l101-15", true);
        HomeFixtures.Ticked(_documents, "l101-15");
        session.Published(EngineEventKind.Recordings);
        Assert.True(Lesson("l101-15").IsDone);

        session.Tick(Lesson("l101-15"));
        Assert.Equal("RecordingsSetDone l101-15 False False", _asked[^1]);
        session.Close();
        session.Open(101, _drawn.Add);
        Assert.DoesNotContain(Shown.Lessons, row => row.Id == "l101-15");
    }

    [Fact]
    public void A_tick_that_cannot_be_saved_says_so()
    {
        var session = Session();
        _answer = Status.State;
        session.Tick(Lesson("l101-15"));
        Assert.Equal("Impossibile salvare lo stato della lezione. Riprova.", Shown.LessonsProblem);
        _answer = Status.Ok;
        session.Tick(Lesson("l101-15"));
        Assert.Null(Shown.LessonsProblem);

        Change(Model.Course, course => course["lessons"]!.AsArray().First(lesson => (string)lesson!["id"]! == "l101-15")!["checkboxEnabled"] = false);
        session.Published(EngineEventKind.Recordings);
        _asked.Clear();
        session.Tick(Lesson("l101-15"));
        Assert.Empty(_asked);
    }

    [Fact]
    public void Several_lessons_are_marked_and_listed_together()
    {
        var session = Session();
        session.Show(LessonFilter.All);
        var three = Shown.Lessons.Where(row => row.Id is "l101-15" or "l101-16" or "l101-14").ToArray();
        Assert.Equal([false, false, true], three.OrderByDescending(row => row.Id != "l101-14").Select(row => row.IsDone));
        _asked.Clear();
        session.MarkDone(three);
        Assert.Equal(["RecordingsSetDone l101-15 True False", "RecordingsSetDone l101-16 True False"], _asked.Order());

        _asked.Clear();
        bool listed = three.Single(row => row.Id == "l101-15").InWatchlist;
        session.AddToWatchlist(three);
        Assert.Equal(three.Count(row => !row.InWatchlist), _asked.Count);
        session.Watch(Lesson("l101-15"));
        Assert.Equal($"RecordingsSetWatchlisted l101-15 101 {!listed}", _asked[^1]);
    }

    [Fact]
    public void Attended_in_class_marks_the_latest_lesson()
    {
        var session = Session();
        _asked.Clear();
        session.Attend(Spot);
        Change(Model.Course, course => course["markTargetLessonId"] = "l101-15");
        session.Published(EngineEventKind.Recordings);
        session.Attend(Spot); // the second click of a double click
        Assert.Equal("RecordingsSetDone l101-24 True False", Assert.Single(_asked));
        _time.Advance(TimeSpan.FromMilliseconds(500));
        session.Attend(Spot);
        Assert.Equal("RecordingsSetDone l101-15 True False", _asked[^1]);
    }

    [Fact]
    public void Opening_the_page_reads_the_lessons_and_leaving_it_makes_the_new_ones_seen()
    {
        var session = Session();
        Assert.Equal("RecordingsRefresh 101 False", Assert.Single(_asked));
        session.Published(EngineEventKind.Recordings);
        Assert.Single(_asked);
        session.Close();
        Assert.Equal("RecordingsMarkSeen 101", _asked[^1]);

        Change(Model.Course, course => { foreach (var lesson in course["lessons"]!.AsArray()) lesson!["isNew"] = false; });
        _asked.Clear();
        session.Open(101, _drawn.Add);
        session.Close();
        Assert.Equal("RecordingsRefresh 101 False", Assert.Single(_asked));
    }

    [Fact]
    public void The_order_by_date_is_the_users()
    {
        var session = Session();
        string first = Shown.Lessons.First(row => row.Id is not null).Id!;
        session.SortLessons(oldestFirst: false);
        Assert.NotEqual(first, Shown.Lessons.First(row => row.Id is not null).Id);
        session.Show(LessonFilter.All);
        Assert.Equal((false, "l101-24"), (Shown.OldestFirst, Shown.Lessons.First(row => row.Id is not null).Id));
        session.SortLessons(oldestFirst: true);
        Assert.Equal((true, "l101-1"), (Shown.OldestFirst, Shown.Lessons.First(row => row.Id is not null).Id));
    }

    private CourseLessonRow Lesson(string id) => Shown.Lessons.First(row => row.Id == id);
    private void Recordings(Action<JsonObject> change) => Change(Model.Course, course => change(course["recordings"]!.AsObject()));
    private void Save(string id, bool done) => Change(Model.Course, course => course["lessons"]!.AsArray().First(lesson => (string)lesson!["id"]! == id)!["isDone"] = done);

    [Fact]
    public void Done_lessons_are_not_no_lessons()
    {
        Change(Model.Course, course => { foreach (var lesson in course["lessons"]!.AsArray()) lesson!["isDone"] = true; });
        Session();
        Assert.Equal("Nessuna lezione da fare", Shown.LessonsEmpty?.Title);
    }

    [Fact]
    public void The_files_are_the_boards()
    {
        Session();
        Assert.Equal(("14 file", "14 file · sincronizzati alle 10:42 · 2 esclusi", "2 esclusi"), (Shown.FilesNote, Shown.Footer, Shown.ExcludedLink));
        Assert.Equal(
        [
            "Slide||6 file|", " Lecture 05 - Principal component analysis.pdf||6 ott|1,8 MB", " Lecture 15 - Gradient descent.pdf|Modificato da te|29 ott|3,1 MB",
            " Lecture 16 - Adam.pdf||3 nov|2,2 MB", " Lecture 22 - Convolutional networks.pdf||24 nov|4,0 MB", " Lecture 23 - Training in practice.pdf||26 nov|2,7 MB",
            " Lecture 24 - Graph neural networks.pdf|Nuovo|oggi 09:58|3,3 MB", "Esercitazioni||2 file|", " Lab 06 - Gradient descent.ipynb||30 ott|420 KB",
            " Lab 07 - Autodiff.ipynb|Nuovo|ieri 18:20|380 KB",
        ], Lines.Take(10));
        Assert.False(Shown.Files.Single(row => row.Name == "Esami").IsOpen);
    }

    [Fact]
    public void A_filter_shows_what_it_finds_in_every_folder()
    {
        Change(Model.Course, course => course["files"]!.AsArray().First(file => (string)file!["id"]! == "exam")!["state"] = "new");
        var session = Session();
        session.Show(FileFilter.New);
        Assert.Equal(["Slide", "Lecture 24 - Graph neural networks.pdf", "Esercitazioni", "Lab 07 - Autodiff.ipynb", "Problem set", "Problem set 9.pdf", "Esami", "Exam 2025-06-16.pdf"], Shown.Files.Select(row => row.Name));
        session.Show(FileFilter.Mine);
        Assert.Equal(["Modificato da te", "Tuo"], Shown.Files.Where(row => row.Id is not null).Select(row => row.Badge));
    }

    [Fact]
    public void Folders_open_and_close_at_any_depth()
    {
        Change(Model.Course, course =>
        {
            foreach (var file in course["files"]!.AsArray()) file!["path"] = "A/" + (string)file["path"]!;
        });
        var session = Session();
        Assert.Equal([0, 1, 2], Shown.Files.Take(3).Select(row => row.Depth));
        session.Fold(Shown.Files[1]);
        Assert.Equal(("A/Slide", false, "Esercitazioni"), (Shown.Files[1].Path, Shown.Files[1].IsOpen, Shown.Files[2].Name));
        session.Fold(Shown.Files[0]);
        Assert.Single(Shown.Files);
        session.Fold(Shown.Files[0]);
        Assert.Equal("Esercitazioni", Shown.Files[2].Name);
    }

    [Fact]
    public void Files_sort_inside_their_folder_and_the_same_column_turns_the_order_round()
    {
        Change(Model.Course, course =>
        {
            var files = course["files"]!.AsArray();
            (files[0]!["path"], files[0]!["name"], files[2]!["path"], files[2]!["name"]) = ("Slide/Lab 10.pdf", "Lab 10.pdf", "Slide/lab 2.pdf", "lab 2.pdf");
        });
        var session = Session();
        Assert.Equal(["Slide", "lab 2.pdf", "Lab 10.pdf"], Shown.Files.Take(3).Select(row => row.Name));
        session.Sort(FileSort.Size);
        Assert.Equal("1,8 MB", Shown.Files[1].Size);
        session.Sort(FileSort.Size);
        Assert.Equal(("4,0 MB", true), (Shown.Files[1].Size, Shown.Choices.Descending));
        session.Sort(FileSort.Date);
        Assert.Equal(("6 ott", false), (Shown.Files[1].Time, Shown.Choices.Descending));
    }

    [Fact]
    public void A_folder_is_loading_only_while_the_engine_reads_it_and_an_empty_one_says_so()
    {
        Change(Model.Course, course => (course["files"], course["materials"]!["isLoaded"], course["materials"]!["isLoading"]) = (new JsonArray(), false, true));
        Session();
        Assert.Equal((true, "", null), (Shown.FilesLoading, Shown.Footer, Shown.FilesEmpty));
        // The engine does not read it: a page that waits would wait for ever.
        _listing = Status.State;
        Change(Model.Course, course => course["materials"]!["isLoading"] = false);
        var session = Session();
        Assert.Equal((false, "L’elenco dei file non è ancora disponibile qui.", true, "", ""), (Shown.FilesLoading, Shown.FilesEmpty, Shown.OffersFolder, Shown.FilesNote, Shown.Footer));
        session.OpenFolder();
        Assert.Equal([(@"C:\Users\studente\Documenti\Polimi\NAML", false)], _files);
        Change(Model.Course, course => course["materials"]!["isLoaded"] = true);
        Session();
        Assert.Equal((false, "Nessun materiale in questo corso.", false), (Shown.FilesLoading, Shown.FilesEmpty, Shown.OffersFolder));
    }

    [Fact]
    public void Excluded_files_are_listed_on_request_and_do_not_open()
    {
        var session = Session();
        Assert.Empty(Shown.Excluded);
        session.ToggleExcluded();
        Assert.Equal(["Lecture 01 - Introduction.pdf", "Problem set 7.pdf"], Shown.Excluded.Select(file => file.Name));
        session.OpenFile(Shown.Excluded[0]);
        Assert.Empty(_files);
    }

    [Fact]
    public void The_settings_show_them_whatever_was_chosen_before()
    {
        var session = Session();
        session.Show(FileFilter.New);
        session.ShowExcluded(session.Id);
        session.ShowExcluded(session.Id);
        Assert.Equal((2, FileFilter.All), (Shown.Excluded.Count, Shown.Choices.Files));
    }

    [Fact]
    public void They_can_be_asked_for_before_the_page_opens()
    {
        var session = Session();
        long id = session.Id;
        void Open() => session.Open(id, page => { });
        session.Close();
        session.ShowExcluded(id);
        Open();
        Assert.Equal(2, session.Shown!.Excluded.Count);
        session.Close();
        Open();
        Assert.Empty(session.Shown!.Excluded); // asked for once
        session.Close();
        session.ShowExcluded(id + 1);
        Open();
        Assert.False(session.Shown!.Choices.Excluded); // asked for another course
    }

    [Fact]
    public void An_excluded_file_has_no_date_or_size_and_says_where_the_edits_went()
    {
        Change(Model.Course, course =>
        {
            var file = course["files"]!.AsArray().First(file => (string)file!["id"]! == "excluded7")!;
            (file["isLocallyModified"], file["updatedOnMoodle"]) = (true, true);
        });
        Session().ToggleExcluded();
        Assert.All(Shown.Excluded, file => Assert.Equal(("", ""), (file.Time, file.Size)));
        Assert.Equal(("Modifiche tue nel Cestino", "Aggiornato su WeBeep"), (Shown.Excluded[1].Badge, Shown.Excluded[1].Note));
    }

    private void Updated(params (string Id, string Name, bool IsPending)[] updates) => Change(Model.Course, course => course["materials"]!["excludedUpdates"] =
        new JsonArray([.. updates.Select(update => new JsonObject { ["id"] = update.Id, ["name"] = update.Name, ["revision"] = "v2", ["isPending"] = update.IsPending })]));

    [Theory]
    [InlineData("it", "polimi", "«a.pdf» (escluso) è stato aggiornato su WeBeep")]
    [InlineData("en", "unipd", "“a.pdf” (excluded) was updated on Moodle")]
    public void An_update_of_an_excluded_file_is_said_and_acknowledged_once(string language, string site, string line)
    {
        Updated(("a", "a.pdf", true), ("b", "b.pdf", false));
        Change(Model.Settings, settings => settings["moodleSite"] = site);
        var session = Session(language);
        Assert.Equal(line, Shown.ExcludedUpdates[0]);
        Assert.Equal(2, Shown.ExcludedUpdates.Count); // the notification acknowledged the other one
        Assert.Equal(["a v2"], _acknowledged);
        session.Published(EngineEventKind.Courses);
        session.Sort(FileSort.Size);
        Assert.Equal(["a v2"], _acknowledged);
    }

    [Fact]
    public void An_update_is_acknowledged_only_in_the_window_in_front()
    {
        var session = Session();
        session.Activated(false);
        Updated(("a", "a.pdf", true));
        session.Published(EngineEventKind.RunEnded);
        Assert.Single(Shown.ExcludedUpdates);
        Assert.Empty(_acknowledged);
        session.Activated(true);
        Assert.Equal(["a v2"], _acknowledged);
    }

    [Fact]
    public void An_update_refused_during_a_sync_is_acknowledged_at_its_end()
    {
        Updated(("a", "a.pdf", true));
        _syncing = true;
        var session = Session();
        _syncing = false;
        session.Published(EngineEventKind.RunEnded);
        Assert.Equal(["a v2", "a v2"], _acknowledged);
        session.Published(EngineEventKind.Courses);
        Assert.Equal(2, _acknowledged.Count);
        // The engine took it and could not save it: the next sync reports it again.
        session.Published(EngineEventKind.RunEnded);
        Assert.Equal(3, _acknowledged.Count);
    }

    [Fact]
    public void A_file_whose_time_is_not_known_has_a_dash()
    {
        Change(Model.Course, course => course["files"]!.AsArray().First(file => (string)file!["id"]! == "l5")!["modified"] = "0001-01-01T00:00:00Z");
        Session();
        Assert.Equal("—", Shown.Files.Single(row => row.Id == "l5").Time);
    }

    [Theory]
    [InlineData("Slide/Thumbs.db")]
    [InlineData("Slide/DESKTOP.INI")]
    [InlineData("Slide/._Lecture.pdf")]
    [InlineData("__MACOSX/Lecture.pdf")]
    public void What_the_system_leaves_in_a_folder_is_not_a_file_of_the_course(string path)
    {
        Change(Model.Course, course => course["files"]!.AsArray().First(file => (string)file!["id"]! == "l5")!["path"] = path);
        Session();
        Assert.Equal("13 file", Shown.FilesNote);
        Assert.DoesNotContain(Shown.Files, row => row.Id == "l5" || row.Name == "__MACOSX");
    }

    [Fact]
    public void Signing_in_is_offered_also_while_the_app_says_something_else()
    {
        Change(Model.Course, course => course["lessons"] = new JsonArray());
        Recordings(r => (r["access"], r["isListed"]) = ("needsSignIn", false));
        Change(Model.Tray, tray => tray["shellState"] = "syncing");
        Session();
        Assert.Equal((true, "Accedi con Polimi per vedere le lezioni"), (Shown.NeedsSignIn, Shown.LessonsEmpty?.Title));
    }

    [Theory]
    [InlineData("2026-12-01T17:20:00Z", "sincronizzati ieri 18:20")]
    [InlineData("2026-12-02T09:42:00Z", "sincronizzati alle 10:42")]
    public void The_footer_says_when_the_files_were_synced(string at, string expected)
    {
        Change(Model.Tray, tray => tray["lastSyncAt"] = at);
        Session();
        Assert.Equal($"14 file · {expected} · 2 esclusi", Shown.Footer);
    }

    [Fact]
    public void A_week_starts_on_monday_here_and_not_in_Greenwich()
    {
        Change(Model.Course, course => course["lessons"]!.AsArray().First(lesson => (string)lesson!["id"]! == "l101-15")!["date"] = "2026-11-01T23:30:00Z");
        Session();
        Assert.Equal(("Settimana del 2 nov", "3 da fare"), (Shown.Lessons[0].Title, Shown.Lessons[0].Amount));
    }

    [Theory]
    [InlineData("it", "Laboratorio", "gio 29 ott · Laboratorio")]
    [InlineData("en", "Laboratorio", "Thu 29 Oct · Lab")]
    [InlineData("en", "Esercitazione", "Thu 29 Oct · Exercise")]
    [InlineData("en", "Lecture", "Thu 29 Oct")]
    [InlineData("en", "Seminar", "Thu 29 Oct · Seminar")]
    public void The_kind_of_a_lesson_is_in_the_language_of_the_app(string language, string kind, string expected)
    {
        Change(Model.Course, course => course["lessons"]!.AsArray().First(lesson => (string)lesson!["id"]! == "l101-15")!["kind"] = kind);
        Session(language);
        Assert.Equal(expected, Shown.Lessons[1].Detail);
    }

    [Fact]
    public void A_page_opened_before_the_engine_fills_when_it_starts()
    {
        var session = Session(running: false);
        Assert.Null(Assert.Single(_drawn));
        _running = true;
        session.EngineStarted();
        Assert.Equal("Numerical Analysis for Machine Learning", Shown.Cover.Title);
    }

    [Fact]
    public void A_file_opens_only_from_the_folder_of_the_course_and_only_when_it_cannot_run()
    {
        Change(Model.Course, course =>
        {
            var files = course["files"]!.AsArray();
            (files[1]!["path"], files[2]!["path"]) = ("Slide/../../../segreto.pdf", "Slide/setup.exe");
        });
        var session = Session();
        foreach (string id in new[] { "l5", "l15", "l16" }) session.OpenFile(Shown.Files.Single(row => row.Id == id));
        Assert.Equal([(@"C:\Users\studente\Documenti\Polimi\NAML\Slide\Lecture 05 - Principal component analysis.pdf", true), (@"C:\Users\studente\Documenti\Polimi\NAML\Slide\setup.exe", false)], _files);
    }

    [Fact]
    public void Another_course_starts_with_its_own_filters_and_an_event_keeps_them()
    {
        var session = Session();
        session.Show(LessonFilter.All);
        session.Published(EngineEventKind.Courses);
        Assert.Equal(LessonFilter.All, Shown.Choices.Lessons);
        session.Open(102, _drawn.Add);
        Assert.Equal((LessonFilter.ToDo, "Advanced Methods for Scientific Computing"), (Shown.Choices.Lessons, Shown.Cover.Title));
    }

    [Fact]
    public void An_unknown_course_has_no_page()
    {
        Session(course: 999);
        Assert.Null(Assert.Single(_drawn));
    }

    [Fact]
    public void The_progress_of_a_sync_reads_the_tray_alone_and_a_closed_page_nothing()
    {
        var session = Session();
        (_reads, int drawn) = (0, _drawn.Count);
        session.Published(EngineEventKind.SyncStatus);
        session.Published(EngineEventKind.Notification);
        Assert.Equal((1, drawn), (_reads, _drawn.Count));
        session.Close();
        _reads = 0;
        foreach (int kind in Enumerable.Range(1, 9)) session.Published(kind);
        session.EngineStarted();
        Assert.Equal((0, drawn), (_reads, _drawn.Count));
    }

    [Fact]
    public void In_English_too()
    {
        Session("en");
        Assert.Equal(("Resume lesson 15", "24 lessons · 14 done", "Week of 26 Oct"), (Shown.Cover.Play, Shown.LessonsNote, Shown.Lessons[0].Title));
        Assert.Equal("1.8 MB", Shown.Files[1].Size);
    }

    [Fact]
    public void Only_a_lesson_that_came_with_a_link_can_be_deleted()
    {
        var session = Session();
        Change(Model.Course, course => course["lessons"]![23]!["isAdded"] = true);
        session.Published(EngineEventKind.Recordings);
        var added = Assert.Single(Shown.Lessons, lesson => lesson.IsAdded);
        _asked.Clear();
        session.Delete(Shown.Lessons.First(lesson => lesson is { Id: not null, IsAdded: false }));
        Assert.Empty(_asked);
        session.Delete(added);
        Assert.Equal($"RecordingsDeleteLesson {added.Id}", Assert.Single(_asked));
        Assert.Null(Shown.LessonsProblem);
        _answer = Status.State;
        session.Delete(added);
        Assert.Equal("Non è stato possibile salvare la lezione. Riprova.", Shown.LessonsProblem);
    }

    // ----- The list of the lessons (#933) -----

    [Fact]
    public void The_list_is_asked_for_once_the_archive_can_answer_with_the_page_open()
    {
        Change(Model.Course, course => course["recordings"]!["access"] = "signingIn");
        var session = Session();
        Assert.Empty(_asked);
        Change(Model.Course, course => course["recordings"]!["access"] = "ready");
        session.Published(EngineEventKind.Recordings);
        session.Published(EngineEventKind.Recordings);
        session.Published(EngineEventKind.Courses);
        Assert.Equal("RecordingsRefresh 101 False", Assert.Single(_asked));
    }

    [Fact]
    public void The_list_is_asked_for_when_the_course_gets_an_archive()
    {
        Change(Model.Course, course => course["recordings"]!["hasArchive"] = false);
        var session = Session();
        _asked.Clear();
        session.Published(EngineEventKind.Courses);
        Assert.Empty(_asked);
        Change(Model.Course, course => course["recordings"]!["hasArchive"] = true);
        session.Published(EngineEventKind.Courses);
        session.Published(EngineEventKind.Courses);
        Assert.Equal("RecordingsRefresh 101 False", Assert.Single(_asked));
    }

    [Fact]
    public void Nothing_is_asked_with_the_lessons_off()
    {
        Change(Model.Course, course => course["recordings"]!["access"] = "off");
        Session().Published(EngineEventKind.Recordings);
        Assert.Empty(_asked);
    }
}
