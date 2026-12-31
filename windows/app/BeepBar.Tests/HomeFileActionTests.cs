using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

/// <summary>What Home does to the files it lists, and what it says afterwards (#978). The engine does the work.</summary>
public sealed class HomeFileActionTests : IDisposable
{
    private const long Naml = 101;
    private const string ProblemSet = "Problem set 9.pdf";
    private static readonly Dictionary<string, string> Italian = XDocument.Load(Path.Combine(AppContext.BaseDirectory, "Resources.it.resw")).Root!.Elements("data")
        .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);

    private readonly Dictionary<(int Model, long Argument), string> _documents = FixtureNative.Documents("WinHome");
    private readonly List<string> _sent = [];
    private readonly List<string> _asked = [];
    private readonly List<(string Path, bool Open)> _files = [];
    private readonly Engine _engine;
    private HomeSession _session;
    private int _status = Status.Ok;
    private bool _asks = true;
    private HomePage _page = null!;
    /// <summary>The files that Home shows of the course at the start.</summary>
    private readonly JsonNode[] _rows;

    public HomeFileActionTests()
    {
        _rows = [.. JsonNode.Parse(_documents[(Model.Home, 0)])!["fileRows"]!.AsArray().Where(row => (long)row!["courseId"]! == Naml).Select(row => row!)];
        // The engine has read the folder of the course: the files that Home shows of it and some others.
        Course(course => (course["files"], course["materials"]!["isLoaded"]) = (new JsonArray(
        [
            .. _rows.Select(row => row["file"]!.DeepClone()),
            Material("x1", "Esami/Exam rules.pdf"), Material("x2", "Vecchi/Gone.pdf", "excluded"),
        ]), true));
        _engine = Engine.Create(new FixtureNative(_documents)
        {
            Folders = (name, arguments) =>
            {
                if (name.StartsWith("File", StringComparison.Ordinal)) _sent.Add($"{name}({string.Join(", ", arguments)})");
                return name.StartsWith("File", StringComparison.Ordinal) ? _status : Status.Ok;
            },
        }, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
        _session = new HomeSession(() => _engine, new HomeBuilder(new EngineText(key => Italian[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock())), _ => { },
            (path, open) => _files.Add((path, open)), _ => { }, make: make => Task.FromResult(make()))
        {
            AskExtension = name => { _asked.Add(name); return _asks; },
        };
        _session.Open(page => _page = page);
    }

    public void Dispose() => _engine.Dispose();

    private static JsonObject Material(string id, string path, string state = "synced") => new()
    {
        ["id"] = id, ["path"] = path, ["name"] = path[(path.LastIndexOf('/') + 1)..], ["folder"] = path[..path.LastIndexOf('/')], ["extension"] = "pdf", ["iconKey"] = "pdf",
        ["modified"] = "2026-11-02T09:41:00Z", ["bytes"] = 1000, ["state"] = state, ["updatedOnMoodle"] = false, ["isLocallyModified"] = false,
    };

    private HomeFileRow File(string name = ProblemSet) => _page.Files.Single(file => file.Name == name);
    private bool IsRenaming => _page.Renaming == (Naml, "f1");

    private void Change(int model, long argument, Action<JsonObject> change)
    {
        var document = JsonNode.Parse(_documents[(model, argument)])!.AsObject();
        change(document);
        _documents[(model, argument)] = document.ToJsonString();
    }

    private void Course(Action<JsonObject> change) => Change(Model.Course, Naml, change);
    private void Home(Action<JsonObject> change) => Change(Model.Home, 0, change);
    private static JsonNode Of(JsonObject course, string id) => course["files"]!.AsArray().First(file => (string)file!["id"]! == id)!;

    private void Publish(Action<JsonObject> change)
    {
        Course(change);
        _session.Published(EngineEventKind.Courses);
    }

    private void Busy() => Publish(course => (course["materials"]!["isBusy"], course["materials"]!["problem"]) = (true, null));
    /// <summary>The engine drops the files of the course after a failure too, and reads them again.</summary>
    private void Problem(string kind, string text)
    {
        Fail(kind, text);
        Read();
    }

    private void Fail(string kind, string text) => Publish(course =>
        (course["materials"]!["isBusy"], course["materials"]!["isLoaded"], course["materials"]!["problem"]) = (false, false, new JsonObject { ["kind"] = kind, ["text"] = text }));

    /// <summary>The action is over. The engine drops the files of the course, which leave Home too until it has read them again.</summary>
    private void Done(string? text, int depth)
    {
        Home(home => home["fileRows"]!.AsArray().RemoveAll(row => (long)row!["courseId"]! == Naml));
        Publish(course =>
        {
            course["materials"]!["isLoaded"] = false;
            (course["materials"]!["isBusy"], course["materials"]!["problem"]) = (false, null);
            course["materials"]!["undo"] = text is null ? null : new JsonObject { ["text"] = text, ["depth"] = depth };
        });
    }

    /// <summary>The engine has read the files again, and Home has those that are still there.</summary>
    private void Read(Action<JsonObject>? change = null) => Publish(course =>
    {
        course["materials"]!["isLoaded"] = true;
        change?.Invoke(course);
        string[] there = [.. course["files"]!.AsArray().Where(file => (string)file!["state"]! != "excluded").Select(file => (string)file!["id"]!)];
        Home(home => home["fileRows"] = new JsonArray([.. _rows.Where(row => there.Contains((string)row["file"]!["id"]!)).Select(row => row.DeepClone())]));
    });

    // ----- Readings that the files did not ask for (#918) -----

    [Fact]
    public void A_sync_that_starts_while_the_files_are_read_again_keeps_the_rows()
    {
        Rename("PS9.pdf");
        Busy();
        Done("Rinominato in «PS9.pdf»", 1);
        string[] kept = [.. _page.Files.Select(file => file.Name)];
        Change(Model.Tray, 0, tray => tray["shellState"] = "syncing");
        _session.Published(EngineEventKind.SyncStatus);
        Assert.Equal(kept, _page.Files.Select(file => file.Name));
    }

    [Fact]
    public void Midnight_keeps_the_rows_that_are_read_again_and_the_name_that_is_being_typed()
    {
        var night = new FakeTimeProvider(new DateTimeOffset(2026, 12, 31, 23, 0, 0, TimeSpan.Zero));
        var ui = new FakeDispatcher();
        _session.Close();
        _session = new HomeSession(() => _engine, new HomeBuilder(new EngineText(key => Italian[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock())), _ => { },
            (_, _) => { }, _ => { }, make: make => Task.FromResult(make()), time: night, ui: ui);
        _session.Open(page => _page = page);
        Rename("PS9.pdf");
        Busy();
        Done("Rinominato in «PS9.pdf»", 1);
        _session.StartRename(_page.Files.First(file => file.CourseId != Naml));
        var renaming = _page.Renaming;
        string[] kept = [.. _page.Files.Select(file => file.Name)];
        night.Advance(TimeSpan.FromHours(1));
        ui.Pump();
        Assert.Equal(kept, _page.Files.Select(file => file.Name));
        Assert.Equal(renaming, _page.Renaming);
    }

    // ----- The menu -----

    [Fact]
    public void The_menu_says_what_can_be_done_and_where_a_file_can_go()
    {
        var menu = _session.Menu(File());
        Assert.True(menu.CanEdit);
        Assert.Equal([("", "Cartella del corso"), ("Slide", "Slide"), ("Esercitazioni", "Esercitazioni"), ("Esami", "Esami")], menu.Folders);
        Assert.Equal((ProblemSet, "Problem set/Problem set 9.pdf"), (menu.Preview!.Name, menu.Preview.Path));
    }

    [Theory]
    [InlineData("isBusy", true)] // another action
    [InlineData("isLoaded", false)] // its files are being read
    public void Nothing_is_changed_while_the_files_are_busy(string state, bool value)
    {
        Course(course => course["materials"]![state] = value);
        Assert.False(_session.Menu(File()).CanEdit);
        _session.StartRename(File());
        _session.Move(File(), "Esami");
        _session.Trash(File());
        Assert.Empty(_sent);
        Assert.Null(_page.Renaming);
    }

    [Fact]
    public void A_file_that_the_course_does_not_have_has_no_preview_and_cannot_change()
    {
        Course(course => course["files"]!.AsArray().Remove(Of(course, "f1")));
        var menu = _session.Menu(File());
        Assert.Equal((false, null), (menu.CanEdit, menu.Preview));
        Assert.Empty(menu.Folders);
    }

    // ----- Rename -----

    private void Rename(string name)
    {
        _session.StartRename(File());
        _session.RenameText = name;
        _session.SubmitRename();
    }

    [Fact]
    public void A_file_is_renamed_in_its_row()
    {
        _session.StartRename(File());
        Assert.True(IsRenaming);
        Assert.Equal(ProblemSet, _session.RenameText);
        _session.RenameText = " PS9.pdf ";
        _session.SubmitRename();
        Assert.Equal(["FileRename(101, f1, PS9.pdf, False)"], _sent);
        Assert.Null(_page.Renaming);
        Busy();
        Done("Rinominato in «PS9.pdf»", 1);
        Assert.Equal(new HomeToast("Rinominato in «PS9.pdf»", true), _page.Toast);
    }

    [Theory]
    [InlineData(ProblemSet)]
    [InlineData("  ")]
    public void A_name_that_says_nothing_new_only_closes_the_field(string name)
    {
        Rename(name);
        Assert.Empty(_sent);
        Assert.Null(_page.Renaming);
    }

    [Fact]
    public void Esc_keeps_the_name()
    {
        _session.StartRename(File());
        _session.RenameText = "x.pdf";
        _session.CancelRename();
        Assert.Empty(_sent);
        Assert.Null(_page.Renaming);
    }

    [Fact]
    public void A_name_that_cannot_be_used_comes_back_to_the_field()
    {
        Rename("Lecture.pdf");
        Busy();
        Problem("failed", "Esiste già.");
        Assert.Equal((new HomeToast("Esiste già.", false), true, "Lecture.pdf"), (_page.Toast, IsRenaming, _session.RenameText));
        _session.CancelRename();
        Publish(_ => { });
        Assert.Null(_page.Renaming); // once is enough
    }

    [Fact]
    public void Another_extension_is_asked_first()
    {
        Rename("PS9.txt");
        Problem("confirmExtension", "Conferma prima il cambio di estensione.");
        Assert.Equal(["PS9.txt"], _asked);
        Assert.Null(_page.Toast); // it is a question, not a failure
        Assert.True(_session.IsAsking && _session.CanConfirmExtension);
        Assert.True(_session.ConfirmExtension());
        Assert.False(_session.IsAsking);
        Assert.Equal("FileRename(101, f1, PS9.txt, True)", _sent[^1]);
    }

    /// <summary>A name is refused before the page hears that the engine was busy: the same words again are a new answer.</summary>
    [Fact]
    public void The_same_failure_twice_is_said_twice()
    {
        for (int time = 0; time < 2; time++)
        {
            Rename("PS9.txt");
            Assert.Null(_page.Renaming);
            Problem("confirmExtension", "Conferma prima il cambio di estensione.");
            Assert.Equal(time + 1, _asked.Count);
        }
        for (int time = 0; time < 2; time++)
        {
            Rename("a:b.pdf");
            Assert.Null(_page.Toast);
            Problem("failed", "Nome non valido.");
            Assert.Equal((new HomeToast("Nome non valido.", false), true), (_page.Toast, IsRenaming));
        }
    }

    [Fact]
    public void The_extension_is_asked_when_the_answer_can_be_given()
    {
        Rename("PS9.txt");
        Fail("confirmExtension", "Conferma prima il cambio di estensione.");
        Assert.Empty(_asked); // the engine reads the files again, and would refuse
        Read();
        Assert.Equal(["PS9.txt"], _asked);
        Read();
        Assert.Single(_asked);
    }

    [Fact]
    public void A_question_that_cannot_be_shown_leaves_the_name_in_the_field()
    {
        _asks = false;
        Rename("PS9.txt");
        Problem("confirmExtension", "Conferma prima il cambio di estensione.");
        Assert.Equal((true, "PS9.txt", false), (IsRenaming, _session.RenameText, _session.IsAsking));
    }

    [Theory]
    [InlineData(Model.Settings, "rootPath", @"D:\Altrove", EngineEventKind.Settings)]
    [InlineData(Model.Account, "userId", "altro", EngineEventKind.Account)]
    public void Another_account_or_folder_ends_the_rename_and_the_undo(int model, string what, string value, int kind)
    {
        _session.Move(File(), "Esami");
        Done("Spostato in Esami", 1);
        Read();
        _session.StartRename(File());
        Change(model, 0, document => document[what] = value);
        _session.Published(kind);
        Assert.Equal((null, null), (_page.Renaming, _page.Toast));
        _session.Undo();
        Assert.Equal(["FileMove(101, f1, Esami)"], _sent);
    }

    [Fact]
    public void Another_page_ends_what_was_under_way()
    {
        Rename("PS9.txt");
        _session.Close();
        _session.Open(page => _page = page);
        Problem("confirmExtension", "Conferma prima il cambio di estensione.");
        Assert.Empty(_asked);
        Assert.Equal((null, null), (_page.Renaming, _page.Toast));
    }

    // ----- Move and trash -----

    [Fact]
    public void A_moved_file_can_be_taken_back()
    {
        _session.Move(File(), "Esami");
        Assert.Equal(["FileMove(101, f1, Esami)"], _sent);
        Busy();
        Done("Spostato in Esami", 1);
        Assert.Equal(new HomeToast("Spostato in Esami", true), _page.Toast);
        Read();
        _session.Undo();
        Assert.Equal("FileUndo()", _sent[^1]);
        Assert.Null(_page.Toast);
        Busy();
        Done(null, 0);
        Assert.Null(_page.Toast);
    }

    [Fact]
    public void A_binned_file_is_offered_as_a_download_once_the_engine_says_it_is_excluded()
    {
        _session.Trash(File());
        Assert.Equal(["FileTrash(101, f1)"], _sent);
        Busy();
        Done("nel Cestino", 1);
        Assert.Equal(new HomeToast("nel Cestino", false) { IsTrash = true }, _page.Toast);
        Read(course => Of(course, "f1")["state"] = "excluded");
        Assert.Equal(new HomeToast("nel Cestino", true) { IsTrash = true }, _page.Toast);
        _session.Undo();
        Assert.Equal("FileUndo()", _sent[^1]);
    }

    [Fact]
    public void A_file_of_the_user_is_only_in_the_bin()
    {
        _session.Trash(File());
        Done("nel Cestino", 1);
        Read(course => course["files"]!.AsArray().Remove(Of(course, "f1")));
        Assert.Equal(new HomeToast("nel Cestino", false) { IsTrash = true }, _page.Toast);
        _session.Undo(); // Ctrl+Z
        Assert.Equal(["FileTrash(101, f1)"], _sent);
    }

    /// <summary>The message went before the engine had read the folder again: it does not come back.</summary>
    [Fact]
    public void A_message_that_was_read_does_not_come_back()
    {
        _session.Trash(File());
        Done("nel Cestino", 1);
        _session.HideToast();
        Read(course => Of(course, "f1")["state"] = "excluded");
        Assert.Null(_page.Toast);
        _session.Undo();
        Assert.Equal(["FileTrash(101, f1)"], _sent);
    }

    [Fact]
    public void The_rows_stay_until_the_engine_has_read_the_files_again()
    {
        string[] before = [.. _page.Files.Select(file => file.Name)];
        _session.Trash(File());
        Busy();
        Done("nel Cestino", 1);
        Assert.Equal(before, _page.Files.Select(file => file.Name));
        Home(home => home["cards"]![0]!["shortName"] = "ALTRO");
        _session.Published(EngineEventKind.Courses);
        Assert.Contains(_page.Cards, card => card.ShortName == "ALTRO"); // only the files wait
        Read(course => Of(course, "f1")["state"] = "excluded");
        Assert.DoesNotContain(_page.Files, file => file.Name == ProblemSet);
    }

    /// <summary>A folder that could not be read is not announced: what was there before must not stay for ever.</summary>
    [Fact]
    public void The_end_of_a_sync_shows_the_files_that_there_are()
    {
        _session.Trash(File());
        Done("nel Cestino", 1);
        _session.Published(EngineEventKind.RunEnded);
        Assert.DoesNotContain(_page.Files, file => file.Name == ProblemSet);
        Read(course => Of(course, "f1")["state"] = "excluded");
        Assert.True(_page.Toast!.CanUndo); // the action is still followed
    }

    [Fact]
    public void Coming_back_to_the_window_shows_the_files_that_there_are()
    {
        _session.Trash(File());
        Done("nel Cestino", 1);
        _session.Activated(true);
        Assert.DoesNotContain(_page.Files, file => file.Name == ProblemSet);
    }

    [Theory]
    [InlineData(Status.NotFound, "Non è più dove BeepBar l'ha messo")]
    [InlineData(Status.State, "cartella")]
    public void A_command_that_the_engine_refuses_says_why(int status, string words)
    {
        _status = status;
        _session.Trash(File());
        Assert.Contains(words, _page.Toast!.Text.Replace('’', '\''));
        Assert.False(_page.Toast.CanUndo);
    }

    [Fact]
    public void An_undo_that_failed_says_why()
    {
        _session.Move(File(), "Esami");
        Done("Spostato in Esami", 1);
        Read();
        _session.Undo();
        Busy();
        Problem("failed", "Non si può annullare.");
        Assert.Equal(new HomeToast("Non si può annullare.", false), _page.Toast);
    }

    /// <summary>One message and one Ctrl+Z: they are about what was done last.</summary>
    [Fact]
    public void Undo_is_about_what_was_done_last()
    {
        _session.Move(File(), "Esami");
        Done("Spostato in Esami", 1);
        Read();
        _session.Tick(_page.Lessons[0], null);
        _session.Undo();
        Assert.DoesNotContain("FileUndo()", _sent);
        _session.Tick(_page.Lessons[0], null);
        _session.Move(File("Lab 07 - Autodiff.ipynb"), "Esami");
        Assert.Null(_page.Toast);
        Done("Spostato", 2);
        _session.Undo();
        Assert.Equal("FileUndo()", _sent[^1]);
    }

    /// <summary>What the page of a course did before is not Home's to announce or to take back.</summary>
    [Fact]
    public void What_was_done_elsewhere_is_not_news()
    {
        Done("Spostato", 1);
        Assert.Null(_page.Toast);
        _session.Undo();
        Assert.Empty(_sent);
    }

    // ----- Quick look -----

    [Fact]
    public void The_preview_is_of_that_file_alone_and_follows_it()
    {
        Change(Model.Settings, 0, settings => settings["rootPath"] = @"D:\Uni");
        _session.Published(EngineEventKind.Settings);
        IFilePreviews preview = _session.Preview(File())!;
        var row = Assert.Single(preview.Previews());
        Assert.Equal((ProblemSet, true, @"D:\Uni\NAML\Problem set\Problem set 9.pdf"), (row.Name, preview.CanEdit, preview.Find(row)));
        preview.OpenFile(row);
        Assert.Equal([(@"D:\Uni\NAML\Problem set\Problem set 9.pdf", true)], _files);

        Publish(course => course["materials"]!["isLoaded"] = false); // after a sync, until it is read again
        ((HomeFilePreview)preview).Update();
        Assert.Equal((1, false), (preview.Previews().Count, preview.CanEdit));
        Read(course => course["files"]!.AsArray().Remove(Of(course, "f1")));
        ((HomeFilePreview)preview).Update();
        Assert.Empty(preview.Previews());
    }

    [Fact]
    public void The_preview_renames_and_bins()
    {
        var preview = (IFilePreviews)_session.Preview(File())!;
        preview.StartRename(preview.Previews()[0]);
        Assert.True(IsRenaming);
        preview.Trash(preview.Previews()[0]);
        Assert.Equal(["FileTrash(101, f1)"], _sent);
    }
}
