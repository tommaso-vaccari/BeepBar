using System.Text.Json.Nodes;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>What the menus of a course offer and what a click does, without a menu (#483).</summary>
public sealed class CourseMenuTests : IDisposable
{
    private static readonly Dictionary<string, string> Italian = XDocument.Load(Path.Combine(AppContext.BaseDirectory, "Resources.it.resw")).Root!.Elements("data")
        .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);

    private readonly Dictionary<(int Model, long Argument), string> _documents;
    private readonly List<string> _sent = [];
    private readonly List<string> _opened = [];
    private readonly Engine _engine;
    private readonly CourseMenuSession _menus;
    private int _status = Status.Ok;
    private int _changes;

    public CourseMenuTests()
    {
        using var json = typeof(CourseMenuTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        _documents = new ParityFixtures(json).Documents("WinHome");
        var native = new FixtureNative(_documents) { Folders = (name, arguments) => { _sent.Add($"{name}({string.Join(", ", arguments)})"); return _status; } };
        _engine = Engine.Create(native, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
        _menus = new CourseMenuSession(() => _engine, key => Italian[key], @"C:\Users\studente", (path, open) => _opened.Add($"{path} {open}"), uri => _opened.Add(uri));
        _menus.Changed += () => _changes++;
    }

    public void Dispose() => _engine.Dispose();

    private void Change(int model, Action<JsonObject> change, int kind = EngineEventKind.Courses)
    {
        var document = JsonNode.Parse(_documents[(model, 0)])!.AsObject();
        change(document);
        _documents[(model, 0)] = document.ToJsonString();
        _menus.Published(kind);
    }

    private static JsonNode Naml(JsonObject courses) => courses["courses"]!.AsArray().Single(course => (long)course!["id"]! == 101)!;

    private CourseActions Naml() => _menus.Actions(101)!;

    [Fact]
    public void An_engine_at_rest_offers_everything()
    {
        Assert.Equal(new CourseActions(101, "NAML", "Numerical Analysis for Machine Learning", 1, "NAML", @"Documenti\Polimi\NAML", CanReveal: true, CanSync: true, CanChange: true), Naml());
        Assert.False(_menus.Actions(105)!.CanSync); // not synced
        Assert.Null(_menus.Actions(999));
    }

    [Theory]
    [InlineData("isLoading", "true")]
    [InlineData("recoveryBlocked", "true")]
    [InlineData("freshness", "\"saved\"")]
    [InlineData("renamingCourseId", "102")]
    public void What_the_engine_would_ignore_is_not_offered(string field, string value)
    {
        Change(Model.Courses, courses => courses[field] = JsonNode.Parse(value));
        Assert.False(Naml().CanChange);
    }

    [Fact]
    public void Nothing_changes_while_files_arrive()
    {
        Change(Model.Tray, tray => (tray["icon"], tray["canStop"]) = ("syncing", true));
        Assert.Equal((false, false, true), (Naml().CanChange, Naml().CanSync, Naml().CanReveal));
    }

    [Fact]
    public void Without_a_folder_there_is_nothing_to_show()
    {
        Change(Model.Settings, settings => settings["rootPath"] = null);
        Assert.False(Naml().CanReveal);
        _menus.Reveal(101);
        Assert.Empty(_opened);
    }

    [Fact]
    public void Each_click_does_its_own_thing()
    {
        _menus.Reveal(101);
        _menus.OpenSite(101);
        _menus.Sync(101);
        _menus.SetColour(101, 7);
        Assert.Equal([@"C:\Users\studente\Documenti\Polimi\NAML False", "https://webeep.polimi.it/course/view.php?id=101"], _opened);
        Assert.Equal(["EngineSyncStart(1, 101)", "CourseSetColor(101, 7)"], _sent);
    }

    [Fact]
    public void The_colour_it_has_is_not_sent_again()
    {
        _menus.SetColour(101, 1);
        Assert.Empty(_sent);
    }

    [Fact]
    public void Another_university_has_its_own_site()
    {
        Change(Model.Settings, settings => settings["moodleSite"] = "unipd-law");
        _menus.OpenSite(101);
        Assert.Equal(["https://giuri.elearning.unipd.it/course/view.php?id=101"], _opened);
        Change(Model.Settings, settings => settings["moodleSite"] = "a-university-of-tomorrow");
        _menus.OpenSite(101);
        Assert.Single(_opened); // the course has no page on another site
    }

    [Fact]
    public void Stopping_asks_the_engine_only_while_it_would_listen()
    {
        Change(Model.Tray, tray => (tray["icon"], tray["canStop"]) = ("syncing", true));
        Assert.False(_menus.SetSynced(101, false));
        Assert.Empty(_sent);
        Change(Model.Tray, tray => (tray["icon"], tray["canStop"]) = ("idle", false));
        Assert.True(_menus.SetSynced(101, false));
        Assert.Equal(["CourseSetEnabled(101, False)"], _sent);
    }

    [Fact]
    public void A_course_that_is_turned_on_gets_its_files_at_once()
    {
        Assert.True(_menus.SetSynced(105, true));
        Assert.Equal(["CourseSetEnabled(105, True)", "EngineSyncStart(0, 0)"], _sent);
    }

    [Fact]
    public void A_refused_course_does_not_start_a_sync()
    {
        _status = Status.NotSignedIn;
        Assert.False(_menus.SetSynced(105, true));
        Assert.Equal(["CourseSetEnabled(105, True)"], _sent);
    }

    [Fact]
    public void An_open_question_follows_the_engine()
    {
        Change(Model.Tray, tray => tray["canStop"] = true, EngineEventKind.SyncStatus);
        Assert.Equal(1, _changes);
        _menus.Published(EngineEventKind.News);
        Assert.Equal(1, _changes);
    }

    // ----- «Rinomina la cartella di NAML» -----

    private CourseRename Rename => _menus.Renaming!;

    [Fact]
    public void Renaming_starts_from_the_folder_and_ends_when_it_has_moved()
    {
        _menus.OpenRename(101);
        Assert.Equal(new CourseRename("Rinomina la cartella di NAML", "NAML", null, IsBusy: false, CanRename: true), Rename);
        _menus.SubmitRename("  Analisi ");
        Assert.Equal(["CourseRenameFolder(101, Analisi)"], _sent);
        Change(Model.Courses, courses => courses["renamingCourseId"] = 101);
        Assert.Equal((true, false), (Rename.IsBusy, Rename.CanRename));
        Change(Model.Courses, courses => (courses["renamingCourseId"], Naml(courses)["folder"]) = (null, "Analisi"));
        Assert.Null(_menus.Renaming);
    }

    [Fact]
    public void A_rename_that_failed_says_why_and_can_be_tried_again()
    {
        _menus.OpenRename(101);
        _menus.SubmitRename("AMSC");
        Change(Model.Courses, courses => courses["renamingCourseId"] = 101);
        Change(Model.Courses, courses => (courses["renamingCourseId"], courses["renameErrors"]) = (null, JsonNode.Parse("""[{"courseId": 101, "message": "Esiste già."}]""")));
        Assert.Equal(("Esiste già.", false, true), (Rename.Problem, Rename.IsBusy, Rename.CanRename));
        Assert.Equal("NAML", Rename.Folder);
    }

    [Fact]
    public void An_old_failure_is_not_the_answer_to_a_new_name()
    {
        Change(Model.Courses, courses => courses["renameErrors"] = JsonNode.Parse("""[{"courseId": 101, "message": "Esiste già."}]"""));
        _menus.OpenRename(101);
        Assert.Null(Rename.Problem);
    }

    [Fact]
    public void A_name_that_no_folder_can_have_stays_in_the_question()
    {
        _status = Status.InvalidArgument;
        _menus.OpenRename(101);
        _menus.SubmitRename("a/b");
        Assert.Equal("Nome cartella non valido.", Rename.Problem);
        _status = Status.State;
        _menus.SubmitRename("ab");
        Assert.Equal("Rinomina non riuscita.", Rename.Problem);
    }

    [Theory]
    [InlineData("NAML")]
    [InlineData(" NAML ")]
    public void The_same_name_only_closes(string name)
    {
        _menus.OpenRename(101);
        _menus.SubmitRename(name);
        Assert.Null(_menus.Renaming);
        Assert.Empty(_sent);
    }

    [Fact]
    public void An_empty_name_is_not_sent()
    {
        _menus.OpenRename(101);
        _menus.SubmitRename("  ");
        Assert.NotNull(_menus.Renaming);
        Assert.Empty(_sent);
    }

    [Fact]
    public void A_sync_holds_the_rename_back()
    {
        _menus.OpenRename(101);
        Change(Model.Tray, tray => tray["canStop"] = true, EngineEventKind.SyncStatus);
        Assert.False(Rename.CanRename);
        _menus.SubmitRename("Analisi");
        Assert.Empty(_sent);
    }

    [Fact]
    public void A_course_that_leaves_takes_the_question_with_it()
    {
        _menus.OpenRename(101);
        Change(Model.Courses, courses => courses["courses"] = new JsonArray());
        Assert.Null(_menus.Renaming);
    }
}
