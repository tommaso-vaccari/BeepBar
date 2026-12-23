using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>«Organizza le cartelle» and «Cartelle dei moduli»: what the sheets say on the contract's documents, and which command each click sends.</summary>
public sealed class OrganizeSessionTests : IDisposable
{
    private readonly Dictionary<(int Model, long Argument), string> _documents = Documents();
    private readonly List<string> _sent = [];
    private readonly List<string> _shownFolders = [];
    private readonly List<OrganizePage?> _pages = [];
    private readonly List<ModuleFoldersPage?> _folders = [];
    private readonly Engine _engine;
    private int _status = Status.Ok;

    public OrganizeSessionTests()
    {
        var native = new FixtureNative(_documents) { Folders = (name, arguments) => { _sent.Add($"{name}({string.Join(", ", arguments.Select(argument => argument ?? "null"))})"); return _status; } };
        _engine = Engine.Create(native, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
    }

    public void Dispose() => _engine.Dispose();

    private static Dictionary<(int, long), string> Documents()
    {
        using var json = typeof(OrganizeSessionTests).Assembly.GetManifestResourceStream("BeepBar.Harness.Fixtures.json")!;
        return new ParityFixtures(json).Documents("WinCourse");
    }

    private static EngineText Texts(string language)
    {
        var texts = XDocument.Load(Path.Combine(AppContext.BaseDirectory, $"Resources.{language}.resw")).Root!.Elements("data")
            .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);
        return new EngineText(key => texts[key], CultureInfo.GetCultureInfo("it-IT"), new ParityClock());
    }

    private OrganizeSession Organize(string? document = "SheetOrganize", bool open = true, string language = "it")
    {
        Put(document);
        var session = new OrganizeSession(() => _engine, new OrganizeBuilder(Texts(language)), (path, _) => _shownFolders.Add(path));
        session.Changed += _pages.Add;
        if (open) session.Open(101, restore: false);
        return session;
    }

    private ModuleFoldersSession Folders(string document = "Rules")
    {
        _documents[(Model.ModuleFolders, 0)] = ContractTests.Fixture("moduleFolders", document);
        var session = new ModuleFoldersSession(() => _engine, new OrganizeBuilder(Texts("it")));
        session.Changed += _folders.Add;
        session.Open(101);
        return session;
    }

    private void Put(string? document) => _documents[(Model.Organize, 0)] = ContractTests.Fixture("organize", document ?? "Closed");
    private void Publish(OrganizeSession session, string document, Action<JsonObject>? change = null)
    {
        Put(document);
        Change(Model.Organize, change);
        session.Published(EngineEventKind.Courses);
    }

    private void Change(int model, Action<JsonObject>? change)
    {
        var root = JsonNode.Parse(_documents[(model, 0)])!.AsObject();
        change?.Invoke(root["sheet"]!.AsObject());
        _documents[(model, 0)] = root.ToJsonString();
    }

    private OrganizePage Page => _pages[^1]!;
    private ModuleFoldersPage Sheet => _folders[^1]!;

    [Fact]
    public void The_choice_is_the_boards()
    {
        Organize();
        Assert.Equal("Come vuoi organizzare le cartelle di NAML?", Page.Title);
        Assert.Equal(
        [
            "Per modulo|1 · Slides, 2 · Esercizi, come nel programma del corso|Consigliato|True",
            "Per settimana|Una cartella per ogni settimana di lezione: comodo per ripassare in ordine||True",
            "Come su WeBeep|Le sezioni della pagina del corso|Adesso|True",
        ], Page.Choices.Select(choice => $"{choice.Title}|{choice.Detail}|{string.Join(',', choice.Badges)}|{choice.IsEnabled}"));
        Assert.Equal((LayoutChoice.Module, true), (Page.Target, Page.CanContinue));
        Assert.Equal(["OrganizeOpen(101, False)"], _sent);
    }

    [Fact]
    public void Only_another_layout_can_be_previewed()
    {
        var session = Organize();
        session.Choose(LayoutChoice.Webeep);
        Assert.False(Page.CanContinue);
        session.Continue();
        session.Choose(LayoutChoice.Week);
        Assert.True(Page.CanContinue);
        session.Continue();
        Assert.Equal(["OrganizeOpen(101, False)", "OrganizePreview(2, True)"], _sent);
    }

    [Fact]
    public void Nothing_can_be_chosen_while_the_course_is_read()
    {
        var session = Organize("Loading");
        Assert.True(Page.IsLoading);
        Assert.False(Page.CanContinue);
        session.Continue();
        Assert.Single(_sent);
    }

    [Fact]
    public void The_preview_shows_the_plan_and_only_that_plan_is_carried_out()
    {
        var session = Organize("Organize2");
        Assert.Equal(("Anteprima: per settimana", "Organizza", true), (Page.Title, Page.ApplyText, Page.CanApply));
        Assert.StartsWith("5 di 8 file cambiano cartella.", Page.Detail);
        Assert.Equal(["Esercizi · 2 file", "NAML · 1 file", "Settimana 01 · 1 file", "Slides · 4 file"], Page.Before.Select(folder => $"{folder.Name} · {folder.Count}"));
        var week = Page.After[2];
        Assert.Equal(("Settimana 01", "5 file", "+ altri 2"), (week.Name, week.Count, week.More));
        Assert.All(week.Files, file => Assert.True(file.IsMoved));
        Assert.Null(Page.After[0].More);
        Assert.Equal(3, Page.Notes.Count);
        session.MoveEditedFiles(false);
        session.Back();
        session.Apply();
        Assert.Equal(["OrganizePreview(2, False)", "OrganizeBack()", "OrganizeApply(3)"], _sent.Skip(1));
    }

    [Fact]
    public void English_has_its_own_plurals()
    {
        Organize("Organize2English", language: "en");
        Assert.Equal("Preview: by week", Page.Title);
        Assert.Equal(["2 files", "1 file"], Page.Before.Take(2).Select(folder => folder.Count));
    }

    [Fact]
    public void Going_back_to_webeep_is_called_restoring()
    {
        var session = Organize("Organize2");
        Publish(session, "Organize2", sheet => (sheet["target"], sheet["plan"]!["layout"]) = ("webeep", "webeep"));
        Assert.Equal(("Anteprima: come su WeBeep", "Ripristina"), (Page.Title, Page.ApplyText));
    }

    [Fact]
    public void Moving_says_how_many_files_and_how_far_it_is()
    {
        Organize("Organize3");
        Assert.Equal((OrganizeSheetStep.Moving, "Sposto i file…", "Sposto 5 file di NAML nelle nuove cartelle.", .4), (Page.Step, Page.Title, Page.Detail, Page.Progress));
    }

    [Fact]
    public void The_end_says_what_was_done_and_can_be_undone_through_a_preview()
    {
        var session = Organize("Organize4");
        Assert.Equal(("5 file organizzati per settimana", true), (Page.Title, Page.CanUndo));
        session.Undo();
        Assert.Equal("OrganizePreview(0, True)", _sent[^1]);
        Publish(session, "Organize4", sheet => (sheet["current"], sheet["previous"]) = ("webeep", null));
        Assert.Equal(("NAML segue di nuovo WeBeep", "Le cartelle sono di nuovo le sezioni della pagina del corso.", false), (Page.Title, Page.Detail, Page.CanUndo));
    }

    [Fact]
    public void The_end_shows_the_folder_of_the_course_and_closes()
    {
        var session = Organize("Organize4");
        session.ShowFolder();
        Assert.EndsWith(@"\NAML", Assert.Single(_shownFolders));
        Assert.Equal("OrganizeClose()", _sent[^1]);
        Assert.Null(_pages[^1]);
    }

    [Fact]
    public void Closing_the_sheet_before_the_move_changes_nothing_and_it_stays_closed()
    {
        var session = Organize("Organize2");
        session.Dismiss();
        Assert.Null(_pages[^1]);
        Assert.Equal("OrganizeClose()", _sent[^1]);
        int drawn = _pages.Count;
        Publish(session, "Organize2"); // published before the engine got to the close
        Assert.Equal(drawn, _pages.Count);
    }

    [Fact]
    public void A_move_goes_on_in_the_background_and_ends_in_silence()
    {
        var session = Organize("Organize3");
        session.Dismiss();
        Assert.Null(_pages[^1]);
        Assert.Single(_sent); // files that move are not stopped
        int drawn = _pages.Count;
        Publish(session, "Organize3", sheet => sheet["movedFiles"] = 4);
        Publish(session, "Organize4");
        Assert.Equal(drawn, _pages.Count);
        Assert.Equal("OrganizeClose()", _sent[^1]);
    }

    [Fact]
    public void A_move_that_fails_in_the_background_comes_back_to_say_so()
    {
        var session = Organize("Organize3");
        session.Dismiss();
        Publish(session, "Organize2", sheet => sheet["problem"] = "Organizzazione non riuscita.");
        Assert.Equal((OrganizeSheetStep.Preview, "Organizzazione non riuscita."), (Page.Step, Page.Problem));
    }

    [Fact]
    public void Another_course_waits_for_the_files_that_are_moving()
    {
        var session = Organize("Organize3");
        session.Dismiss();
        _status = Status.Busy;
        session.Open(102, restore: false);
        Assert.Equal((OrganizeSheetStep.Moving, "Sposto 5 file di NAML nelle nuove cartelle."), (Page.Step, Page.Detail));
    }

    [Fact]
    public void A_new_window_finds_the_move_that_an_old_one_began()
    {
        var session = Organize("Organize3", open: false);
        session.Start();
        Assert.Empty(_pages);
        Publish(session, "OrganizeProblem");
        Assert.NotNull(Page.Problem);
    }

    [Fact]
    public void A_new_window_shows_a_move_that_failed_while_there_was_none()
    {
        Organize("OrganizeProblem", open: false).Start();
        Assert.NotNull(Page.Problem);
        Assert.Empty(_sent);
    }

    [Fact]
    public void A_new_window_closes_a_sheet_nobody_sees()
    {
        Organize("Organize4", open: false).Start();
        Assert.Empty(_pages);
        Assert.Equal(["OrganizeClose()"], _sent);
    }

    [Theory]
    [InlineData(Status.NotSignedIn, "Accedi a WeBeep")]
    [InlineData(Status.State, "Scegli la cartella dei materiali nelle Impostazioni.")]
    [InlineData(Status.NotFound, "Corso non raggiungibile")]
    public void A_refusal_is_said_in_the_sheet(int status, string problem)
    {
        _status = status;
        var session = Organize("Closed");
        Assert.Equal((problem, false, 0), (Page.Problem, Page.CanContinue, Page.Choices.Count));
        int sent = _sent.Count;
        session.Dismiss();
        Assert.Null(_pages[^1]);
        Assert.Equal(sent, _sent.Count);
    }

    [Fact]
    public void An_interrupted_move_is_not_a_missing_folder()
    {
        _status = Status.State;
        _documents[(Model.Courses, 0)] = _documents[(Model.Courses, 0)].Replace("\"recoveryBlocked\":false", "\"recoveryBlocked\":true");
        Organize("Closed");
        Folders();
        const string recovering = "BeepBar sta completando un'operazione interrotta su questa cartella. Riprova dopo la prossima sincronizzazione.";
        Assert.Equal((recovering, recovering), (Page.Problem, Sheet.Problem));
    }

    [Fact]
    public void The_sheet_of_another_course_is_never_shown()
    {
        var session = Organize("Organize2", open: false);
        session.Open(102, restore: true);
        Assert.Empty(_pages);
        Assert.Equal(["OrganizeOpen(102, True)"], _sent);
    }

    [Fact]
    public void What_did_not_change_is_not_drawn_again_and_other_events_are_not_read()
    {
        var session = Organize();
        session.Published(EngineEventKind.Courses);
        Publish(session, "SheetOrganize", sheet => sheet["isLoading"] = false);
        Put("Organize2");
        session.Published(EngineEventKind.SyncStatus);
        Assert.Single(_pages);
    }

    // ----- Module folders -----

    [Fact]
    public void The_modules_and_the_rules_left_behind()
    {
        Folders();
        Assert.Equal("Numerical Analysis for Machine Learning", Sheet.Course);
        Assert.Equal(["Slides||12 file esposti · 10 tracciati", "Esercizi|materiali/esercizi|1 file esposti · 1 tracciati", "Modulo senza nome · ID 112||0 file esposti · 0 tracciati"],
            Sheet.Modules.Select(module => $"{module.Name}|{module.Folder}|{module.Detail}"));
        Assert.Equal("Laboratorio 2025", Assert.Single(Sheet.Gone).Name);
        Assert.Equal(("Anteprima · Slides", "2 file da spostare; 1 con modifiche locali preservate.", 2), (Sheet.Plan!.Title, Sheet.Plan.Summary, Sheet.Plan.Notes.Count));
    }

    [Fact]
    public void A_discarded_plan_is_not_shown_and_cannot_be_carried_out()
    {
        var session = Folders();
        session.Discard();
        Assert.Null(Sheet.Plan);
        session.Apply();
        session.Published(EngineEventKind.Courses);
        Assert.Null(Sheet.Plan);
        Assert.Single(_sent);
        Change(Model.ModuleFolders, sheet => sheet["plan"]!["id"] = "another");
        session.Published(EngineEventKind.Courses);
        session.Apply();
        Assert.Equal("ModuleFoldersApply(another)", _sent[^1]);
    }

    [Fact]
    public void A_folder_is_written_previewed_and_then_the_field_goes()
    {
        var session = Folders();
        session.Edit(111);
        Assert.Equal((111L, "materiali/esercizi", null), (Sheet.Editing, session.Draft, Sheet.Plan));
        session.Draft = "  ";
        session.Preview();
        Assert.Single(_sent);
        session.Draft = "lab/uno";
        session.Preview();
        Assert.Equal("ModuleFoldersPreview(111, lab/uno)", _sent[^1]);
        Change(Model.ModuleFolders, sheet => { (sheet["plan"], sheet["problem"]) = (null, "Il percorso non è valido."); });
        session.Published(EngineEventKind.Courses);
        Assert.Equal((111L, "Il percorso non è valido."), (Sheet.Editing, Sheet.Problem)); // to correct it
        _documents[(Model.ModuleFolders, 0)] = ContractTests.Fixture("moduleFolders", "Rules");
        Change(Model.ModuleFolders, sheet => (sheet["plan"]!["id"], sheet["plan"]!["moduleId"]) = ("next", 111));
        session.Published(EngineEventKind.Courses);
        Assert.Null(Sheet.Editing);
        Assert.NotNull(Sheet.Plan);
    }

    [Fact]
    public void Restoring_moodles_layout_and_deleting_a_rule()
    {
        var session = Folders();
        session.Restore(111);
        session.DeleteRule(90);
        session.Close();
        Assert.Equal(["ModuleFoldersPreview(111, null)", "ModuleFoldersDeleteRule(90)", "ModuleFoldersClose()"], _sent.Skip(1));
        Assert.Null(_folders[^1]);
        session.Published(EngineEventKind.Courses);
        Assert.Null(_folders[^1]);
    }

    [Fact]
    public void While_it_works_nothing_else_can_be_asked()
    {
        var session = Folders("Working");
        Assert.False(Sheet.CanChange);
        int sent = _sent.Count;
        session.Restore(111);
        session.Apply();
        session.DeleteRule(90);
        Assert.Equal(sent, _sent.Count);
    }

    [Fact]
    public void A_refusal_is_said_in_the_modules_sheet_too()
    {
        _status = Status.State;
        Folders("Closed");
        Assert.Equal("Scegli la cartella dei materiali nelle Impostazioni.", Sheet.Problem);
    }
}
