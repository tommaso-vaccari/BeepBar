using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;

namespace BeepBar.Tests;

/// <summary>What the page of a course does to its files, and what it says afterwards (#482). The engine does the work.</summary>
public sealed class CourseFileActionTests : IDisposable
{
    private static readonly Dictionary<string, string> Italian = XDocument.Load(Path.Combine(AppContext.BaseDirectory, "Resources.it.resw")).Root!.Elements("data")
        .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);

    private readonly Dictionary<(int Model, long Argument), string> _documents;
    private readonly List<string> _sent = [];
    private readonly List<string> _asked = [];
    private readonly Engine _engine;
    private readonly CourseSession _session;
    private int _status = Status.Ok;
    private bool _asks = true;
    private ulong _generation = 1;

    public CourseFileActionTests()
    {
        using var json = typeof(CourseFileActionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        _documents = new ParityFixtures(json).Documents("WinCourse");
        _engine = Engine.Create(new FixtureNative(_documents) { Folders = (name, arguments) => { if (!name.StartsWith("Recordings", StringComparison.Ordinal)) _sent.Add($"{name}({string.Join(", ", arguments)})"); return _status; } }, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
        _session = new CourseSession(() => _engine, new CourseBuilder(new EngineText(key => Italian[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock()), @"C:\Users\studente"), _ => { }, (_, _) => { })
        {
            AskExtension = name => { _asked.Add(name); return _asks; },
        };
    }

    public void Dispose() => _engine.Dispose();

    private CoursePage Page => _session.Shown!;
    private CourseFileRow File(string name) => Page.Files.Concat(Page.Excluded).First(row => row.Id is not null && row.Name == name);
    private const string Adam = "Lecture 16 - Adam.pdf";

    private void Open()
    {
        _session.Open(101, _ => { });
        _sent.Clear();
    }

    /// <summary>The engine publishes something new about the files.</summary>
    private void Publish(Action<JsonObject> change)
    {
        var key = (Model.Course, 101L);
        var document = JsonNode.Parse(_documents[key])!.AsObject();
        change(document);
        document["generation"] = ++_generation;
        _documents[key] = document.ToJsonString();
        _session.Published(EngineEventKind.Courses);
    }

    private void Busy() => Publish(course => (course["materials"]!["isBusy"], course["materials"]!["problem"]) = (true, null));
    private void Problem(string kind, string text) => Publish(course => (course["materials"]!["isBusy"], course["materials"]!["problem"]) = (false, new JsonObject { ["kind"] = kind, ["text"] = text }));
    private void Done(string text, int depth, Action<JsonObject>? change = null) => Publish(course =>
    {
        (course["materials"]!["isBusy"], course["materials"]!["problem"], course["materials"]!["undo"]) = (false, null, new JsonObject { ["text"] = text, ["depth"] = depth });
        change?.Invoke(course);
    });
    private static JsonNode Of(JsonObject course, string name) => course["files"]!.AsArray().First(file => (string)file!["name"]! == name)!;

    // ----- Which course the engine lists -----

    [Fact]
    public void The_engine_lists_the_course_that_is_on_screen()
    {
        _session.Open(101, _ => { });
        _session.Close();
        Assert.Equal(["CourseShowFiles(101)", "CourseShowFiles(0)"], _sent);
    }

    [Fact]
    public void A_listing_that_was_refused_is_asked_for_again()
    {
        _status = Status.State;
        Open();
        _status = Status.Ok;
        _session.Published(EngineEventKind.Settings);
        _session.Published(EngineEventKind.Settings);
        Assert.Equal(["CourseShowFiles(101)"], _sent);
    }

    [Fact]
    public void A_listing_that_the_engine_dropped_is_asked_for_again()
    {
        Open();
        Publish(course => (course["files"], course["materials"]!["isLoaded"]) = (new JsonArray(), false));
        Assert.Equal(["CourseShowFiles(101)"], _sent);
        Assert.True(Page.FilesLoading);
        _sent.Clear();
        Publish(course => course["materials"]!["isLoading"] = true);
        Problem("failed", "Cartella non leggibile.");
        Publish(course => course["materials"]!["isLoading"] = false);
        Assert.Empty(_sent); // reading it again would fail again, for ever
        Assert.Equal(("Cartella non leggibile.", false), (Page.Problem, Page.FilesLoading));
    }

    // ----- Rename -----

    [Fact]
    public void A_file_is_renamed_in_its_row()
    {
        Open();
        _session.StartRename(File(Adam));
        Assert.True(File(Adam).IsRenaming);
        Assert.Equal(Adam, _session.RenameText);
        string id = File(Adam).Id!;
        _session.RenameText = " Adam.pdf ";
        _session.SubmitRename();
        Assert.Equal([$"FileRename(101, {id}, Adam.pdf, False)"], _sent);
        Assert.False(File(Adam).IsRenaming);
        Busy();
        Assert.False(Page.CanEdit);
        Done("Rinominato in «Adam.pdf» · resta sincronizzato", 1, course => Of(course, Adam)["name"] = "Adam.pdf");
        Assert.Equal(new CourseToast("Rinominato in «Adam.pdf» · resta sincronizzato", CourseToastAction.Undo, IsTrash: false), Page.Toast);
        Assert.True(Page.CanEdit);
    }

    [Theory]
    [InlineData(Adam)]
    [InlineData("  ")]
    public void A_name_that_says_nothing_new_only_closes_the_field(string name)
    {
        Open();
        _session.StartRename(File(Adam));
        _session.RenameText = name;
        _session.SubmitRename();
        Assert.Empty(_sent);
        Assert.False(File(Adam).IsRenaming);
    }

    [Fact]
    public void Esc_keeps_the_name()
    {
        Open();
        _session.StartRename(File(Adam));
        _session.RenameText = "x.pdf";
        _session.CancelRename();
        Assert.Empty(_sent);
        Assert.False(File(Adam).IsRenaming);
    }

    [Fact]
    public void A_name_that_cannot_be_used_comes_back_to_the_field()
    {
        Open();
        _session.StartRename(File(Adam));
        _session.RenameText = "Lecture 05.pdf";
        _session.SubmitRename();
        Busy();
        Problem("failed", "Esiste già.");
        Assert.Equal(("Esiste già.", true, "Lecture 05.pdf"), (Page.Problem, File(Adam).IsRenaming, _session.RenameText));
        _session.CancelRename();
        Publish(_ => { });
        Assert.False(File(Adam).IsRenaming); // once is enough
    }

    [Fact]
    public void Another_extension_is_asked_first()
    {
        Open();
        string id = File(Adam).Id!;
        _session.StartRename(File(Adam));
        _session.RenameText = "Adam.txt";
        _session.SubmitRename();
        Problem("confirmExtension", "Conferma prima il cambio di estensione.");
        Assert.Equal(["Adam.txt"], _asked);
        Assert.Null(Page.Problem); // it is a question, not a failure
        Assert.True(_session.ConfirmExtension());
        Assert.Equal($"FileRename(101, {id}, Adam.txt, True)", _sent[^1]);
        Problem("confirmExtension", "Conferma prima il cambio di estensione.");
        Assert.Single(_asked);
    }

    [Fact]
    public void A_question_that_cannot_be_shown_leaves_the_name_in_the_field()
    {
        _asks = false;
        Open();
        _session.StartRename(File(Adam));
        _session.RenameText = "Adam.txt";
        _session.SubmitRename();
        Problem("confirmExtension", "Conferma prima il cambio di estensione.");
        Assert.Equal((true, "Adam.txt"), (File(Adam).IsRenaming, _session.RenameText));
    }

    [Fact]
    public void News_from_elsewhere_do_not_close_the_field()
    {
        Open();
        _session.StartRename(File(Adam));
        var before = File(Adam);
        _session.RenameText = "Ad";
        Publish(course => Of(course, "Lecture 24 - Graph neural networks.pdf")["bytes"] = 1);
        Assert.Equal(before, File(Adam)); // the same row is not drawn again
        Assert.Equal("Ad", _session.RenameText);
    }

    // ----- Quick look -----

    [Fact]
    public void The_preview_goes_through_every_file_that_the_filter_shows()
    {
        Open();
        string[] all = [.. _session.Previews().Select(file => file.Name)];
        Assert.Equal((14, "Lecture 05 - Principal component analysis.pdf"), (all.Length, all[0]));
        Assert.Contains("Exam rules 2025.pdf", all); // its folder is closed
        _session.Fold(Page.Files.First(row => row is { Id: null, Name: "Slide" }));
        Assert.Equal(all, _session.Previews().Select(file => file.Name));
        _session.Show(FileFilter.Mine);
        Assert.Equal(["Lecture 15 - Gradient descent.pdf", "Appunti L15.md"], _session.Previews().Select(file => file.Name));
    }

    [Fact]
    public void The_file_last_seen_in_the_preview_has_a_row_even_if_its_folder_was_closed()
    {
        Open();
        var exam = _session.Previews().Single(file => file.Name == "Exam rules 2025.pdf");
        _session.Fold(Page.Files.First(row => row is { Id: null, Name: "Slide" }));
        Assert.DoesNotContain(Page.Files, row => row.Id == exam.Id);
        _session.Unfold(exam);
        Assert.Contains(Page.Files, row => row.Id == exam.Id);
        Assert.DoesNotContain(Page.Files, row => row.Name == Adam); // the other folder stays closed
    }

    // ----- Move, trash, download again -----

    [Fact]
    public void A_file_can_go_to_every_other_folder_with_files()
    {
        Open();
        Assert.Equal([("", "Cartella del corso"), ("Esercitazioni", "Esercitazioni"), ("Problem set", "Problem set"), ("Esami", "Esami"), ("I tuoi file", "I tuoi file")], _session.MoveTargets(File(Adam)));
        _session.Move(File(Adam), "Esami");
        Assert.Equal([$"FileMove(101, {File(Adam).Id}, Esami)"], _sent);
    }

    [Fact]
    public void A_file_is_dropped_on_a_folder_or_beside_another_file()
    {
        Open();
        var folder = Page.Files.First(row => row is { Id: null, Name: "Esercitazioni" });
        Assert.Equal("Esercitazioni", _session.DropFolder(File(Adam), folder));
        Assert.Equal("Esercitazioni", _session.DropFolder(File(Adam), File("Lab 06 - Gradient descent.ipynb")));
        Assert.Null(_session.DropFolder(File(Adam), File("Lecture 24 - Graph neural networks.pdf"))); // it is there already
        _session.ToggleExcluded();
        Assert.Null(_session.DropFolder(File(Adam), Page.Excluded[0]));
        Assert.Null(_session.DropFolder(Page.Excluded[0], folder));
    }

    [Fact]
    public void Undo_cannot_take_a_synced_file_out_of_the_bin_so_it_is_downloaded_again()
    {
        Open();
        string id = File(Adam).Id!;
        _session.Trash(File(Adam));
        Assert.Equal([$"FileTrash(101, {id})"], _sent);
        Done("«Lecture 16 - Adam.pdf» nel Cestino · non verrà più scaricato", 1, course => Of(course, Adam)["state"] = "excluded");
        Assert.Equal((CourseToastAction.DownloadAgain, true), (Page.Toast!.Action, Page.Toast.IsTrash));
        _session.Undo();
        Assert.Equal($"FileDownloadAgain(101, {id})", _sent[^1]);
        Assert.Null(Page.Toast);
    }

    [Fact]
    public void Undo_after_a_binned_file_came_back_is_the_engines()
    {
        Open();
        _session.Trash(File(Adam));
        Done("trash", 1, course => Of(course, Adam)["state"] = "excluded");
        _session.Undo(); // download again
        Publish(course => course["materials"]!["undo"] = null); // the engine drops the trash from the history
        Publish(course => Of(course, Adam)["state"] = "synced"); // a sync brings it back
        _session.Move(File("Lab 06 - Gradient descent.ipynb"), "Esami");
        Done("moved", 1);
        _sent.Clear();
        _session.Undo();
        Assert.Equal(["FileUndo()"], _sent);
    }

    [Fact]
    public void Two_binned_files_come_back_one_after_the_other()
    {
        const string Other = "Lecture 24 - Graph neural networks.pdf";
        Open();
        string adam = File(Adam).Id!, other = File(Other).Id!;
        _session.Trash(File(Adam));
        Done("trash Adam", 1, course => Of(course, Adam)["state"] = "excluded");
        _session.Trash(File(Other));
        Done("trash other", 2, course => Of(course, Other)["state"] = "excluded");
        _sent.Clear();
        _session.Undo();
        Done("trash Adam", 1, course => Of(course, Other)["state"] = "synced");
        _session.Undo();
        Assert.Equal([$"FileDownloadAgain(101, {other})", $"FileDownloadAgain(101, {adam})"], _sent);
    }

    [Fact]
    public void A_file_of_the_user_is_only_in_the_bin()
    {
        Open();
        var mine = Page.Files.First(row => row.State == BeepBar.Core.Interop.Contract.CourseMaterialState.Personal);
        _session.Trash(mine);
        Done("nel Cestino", 1, course => course["files"]!.AsArray().Remove(Of(course, mine.Name)));
        Assert.Equal(CourseToastAction.None, Page.Toast!.Action);
    }

    [Fact]
    public void What_was_done_before_the_page_opened_is_not_news()
    {
        Publish(course => course["materials"]!["undo"] = new JsonObject { ["text"] = "Spostato", ["depth"] = 2 });
        Open();
        Assert.Null(Page.Toast);
        _session.Undo(); // Ctrl+Z still does it
        Assert.Equal(["FileUndo()"], _sent);
    }

    [Fact]
    public void Undo_takes_the_last_action_back_and_says_nothing_new()
    {
        Open();
        _session.Move(File(Adam), "Esami");
        Done("Spostato in Esami", 1);
        _session.Undo();
        Assert.Equal("FileUndo()", _sent[^1]);
        Publish(course => course["materials"]!["undo"] = null);
        Assert.Null(Page.Toast);
        _sent.Clear();
        _session.Undo();
        Assert.Empty(_sent);
    }

    [Fact]
    public void The_message_goes_when_it_was_read()
    {
        Open();
        _session.Move(File(Adam), "Esami");
        Done("Spostato in Esami", 1);
        _session.HideToast();
        Assert.Null(Page.Toast);
        Publish(_ => { });
        Assert.Null(Page.Toast);
    }

    [Fact]
    public void One_action_at_a_time()
    {
        Open();
        var adam = File(Adam);
        Busy();
        _session.StartRename(adam);
        _session.Trash(adam);
        _session.Move(adam, "Esami");
        _session.Undo();
        Assert.Empty(_sent);
        Assert.False(File(Adam).IsRenaming);
    }

    [Fact]
    public void An_excluded_file_only_comes_back()
    {
        Open();
        _session.ToggleExcluded();
        var away = Page.Excluded[0];
        _session.StartRename(away);
        _session.Trash(away);
        _session.Move(away, "Esami");
        Assert.Empty(_sent);
        _session.DownloadAgain(away);
        Assert.Equal([$"FileDownloadAgain(101, {away.Id})"], _sent);
        Assert.Equal("Escluso · torna alla prossima sincronizzazione con «Scarica di nuovo»", away.Detail);
    }

    [Theory]
    [InlineData(Status.NotFound, "Non è più dove BeepBar l’ha messo: forse l’hai spostato, rinominato o eliminato.")]
    [InlineData(Status.State, "Scegli la cartella dei materiali")]
    public void An_action_that_is_refused_says_why(int status, string says)
    {
        Open();
        _status = status;
        _session.Trash(File(Adam));
        Assert.StartsWith(says, Page.Problem);
        _status = Status.Ok;
        _session.Trash(File(Adam));
        Assert.Null(Page.Problem);
    }

    // ----- Whose answer it is -----

    [Fact]
    public void A_later_failure_is_not_about_a_name_that_was_taken()
    {
        Open();
        _session.StartRename(File(Adam));
        _session.RenameText = "Adam.pdf";
        _session.SubmitRename();
        Busy();
        Done("Rinominato", 1);
        Problem("failed", "Cartella non leggibile.");
        Assert.DoesNotContain(Page.Files, row => row.IsRenaming);
        Assert.Equal("Cartella non leggibile.", Page.Problem);
    }

    [Fact]
    public void The_failure_of_the_last_action_is_not_the_answer_to_this_one()
    {
        Open();
        Problem("confirmExtension", "Conferma prima il cambio di estensione.");
        _session.StartRename(File(Adam));
        _session.RenameText = "Adam.pdf";
        _session.SubmitRename();
        Publish(_ => { }); // about something else, before the engine began
        Assert.Empty(_asked);
        Busy();
        Problem("confirmExtension", "Conferma prima il cambio di estensione.");
        Assert.Equal(["Adam.pdf"], _asked);
    }

    [Fact]
    public void What_another_course_left_behind_is_not_shown_here()
    {
        Open();
        _session.Trash(File(Adam));
        Busy();
        _session.Close();
        _session.Open(101, _ => { });
        Done("«Lecture 16 - Adam.pdf» nel Cestino", 1);
        Assert.Null(Page.Toast);
        _session.Close();
        Problem("failed", "Non riuscito.");
        _session.Open(101, _ => { });
        Assert.Null(Page.Problem);
        Problem("failed", "Un altro.");
        Assert.Equal("Un altro.", Page.Problem);
    }

    [Fact]
    public void A_folder_that_cannot_be_read_is_said_also_when_the_last_one_could_not()
    {
        void Unread(bool loading) => Publish(course => (course["files"], course["materials"]!["isLoaded"], course["materials"]!["isLoading"], course["materials"]!["problem"]) =
            (new JsonArray(), false, loading, new JsonObject { ["kind"] = "failed", ["text"] = "Cartella non leggibile." }));
        Unread(false);
        _session.Open(101, _ => { });
        Assert.Equal((null, true), (Page.Problem, Page.FilesLoading)); // from before
        Unread(true);
        Unread(false);
        Assert.Equal(("Cartella non leggibile.", false), (Page.Problem, Page.FilesLoading));
        _session.HideProblem();
        Assert.Equal((null, false), (Page.Problem, Page.FilesLoading));
    }

    [Fact]
    public void The_button_comes_with_the_listing_and_the_message_stays_the_same()
    {
        Open();
        string id = File(Adam).Id!;
        _session.Trash(File(Adam));
        Busy();
        Done("nel Cestino", 1); // the listing is read after this
        Assert.Equal(CourseToastAction.None, Page.Toast!.Action);
        _sent.Clear();
        _session.Undo();
        Assert.Empty(_sent); // it would fail, and forget the file
        Publish(course => Of(course, Adam)["state"] = "excluded");
        Assert.Equal(CourseToastAction.DownloadAgain, Page.Toast!.Action);
        _session.HideToast();
        _session.Undo();
        Assert.Equal([$"FileDownloadAgain(101, {id})"], _sent); // Ctrl+Z still knows
    }

    [Fact]
    public void Ctrl_Z_after_a_file_of_the_user_went_to_the_bin_lets_the_engine_explain()
    {
        Open();
        var mine = Page.Files.First(row => row.State == BeepBar.Core.Interop.Contract.CourseMaterialState.Personal);
        _session.Trash(mine);
        Done("nel Cestino", 1, course => course["files"]!.AsArray().Remove(Of(course, mine.Name)));
        _sent.Clear();
        _session.Undo();
        Assert.Equal(["FileUndo()"], _sent);
    }

    [Fact]
    public void A_question_ends_when_its_name_can_no_longer_be_sent()
    {
        Open();
        _session.StartRename(File(Adam));
        _session.RenameText = "Adam.txt";
        _session.SubmitRename();
        Problem("confirmExtension", "Conferma prima il cambio di estensione.");
        Assert.True(_session.IsAsking);
        _status = Status.NotFound;
        Assert.False(_session.ConfirmExtension());
        Assert.False(_session.IsAsking);
    }

    [Fact]
    public void A_failure_can_be_put_away()
    {
        Open();
        Problem("failed", "Non riuscito.");
        _session.HideProblem();
        Assert.Null(Page.Problem);
        Problem("failed", "Un altro.");
        Assert.Equal("Un altro.", Page.Problem);
    }
}
