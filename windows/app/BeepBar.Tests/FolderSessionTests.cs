using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>When the question about the courses folder is on screen, and which answer goes to the engine.</summary>
public sealed class FolderSessionTests : IDisposable
{
    private readonly Dictionary<(int Model, long Argument), string> _documents = new()
    {
        [(Model.Root, 0)] = ContractTests.Fixture("root", "InUse"),
        [(Model.PendingChoices, 0)] = ContractTests.Fixture("pendingChoices", "Empty"),
        [(Model.Courses, 0)] = ContractTests.Fixture("courses", "Loading"),
    };
    private readonly List<string> _sent = [];
    private readonly Engine _engine;
    private readonly FolderSession _session;
    private int _status = Status.Ok, _changes;

    public FolderSessionTests()
    {
        var texts = XDocument.Load(Path.Combine(AppContext.BaseDirectory, "Resources.it.resw")).Root!.Elements("data")
            .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);
        var native = new FixtureNative(_documents) { Folders = (name, arguments) => { _sent.Add($"{name}({string.Join(", ", arguments)})"); return _status; } };
        _engine = Engine.Create(native, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
        _session = new FolderSession(() => _engine, key => texts[key], () => _sent.Add("pick"), () => _sent.Add("sign in"));
        _session.Changed += () => _changes++;
    }

    public void Dispose() => _engine.Dispose();

    private void Root(string fixture, Action<JsonObject>? change = null)
    {
        Put(Model.Root, "root", fixture, change);
        _session.Published(EngineEventKind.Courses);
    }

    private void Put(int model, string schema, string fixture, Action<JsonObject>? change)
    {
        var document = JsonNode.Parse(ContractTests.Fixture(schema, fixture))!.AsObject();
        change?.Invoke(document);
        _documents[(model, 0)] = document.ToJsonString();
    }

    private void Blocked(bool moves, bool recovering = false)
    {
        Put(Model.Courses, "courses", "Loading", courses => courses["recoveryBlocked"] = true);
        Put(Model.PendingChoices, "pendingChoices", "Empty", choices => (choices["hasPendingModuleMoves"], choices["isRecovering"]) = (moves, recovering));
        _session.Published(EngineEventKind.PendingChoices);
    }

    private FolderDialog Dialog => _session.Dialog!;

    [Fact]
    public void It_opens_by_itself_only_over_a_window_and_says_who_and_which_folder()
    {
        Root("Confirm");
        Assert.Null(_session.Dialog);
        Assert.Equal("Conferma la cartella per sincronizzare", _session.MenuLine);
        Assert.Equal(new FolderNotice("Conferma la cartella per sincronizzare", "Vuoi usare questa cartella con il tuo account?"), _session.Notice);
        _session.WindowShown();
        Assert.False(Dialog.AskedFor);
        Assert.Contains("Ada Prova", Dialog.Prompt.Message);
        Assert.Contains("I file già presenti restano", Dialog.Prompt.Message);
        Assert.Equal([FolderAnswer.Confirm, FolderAnswer.PickFolder], Dialog.Prompt.Actions.Select(action => action.Answer));
        _session.Answer(Dialog.Id, FolderAnswer.Confirm);
        Assert.Equal(["RootConfirm(3)"], _sent);
        Assert.Null(_session.Dialog);
        Root("InUse");
        Assert.Equal((null, null), (_session.Notice, _session.MenuLine));
    }

    [Fact]
    public void A_folder_that_could_not_be_taken_after_all_asks_again_and_says_why()
    {
        _session.WindowShown();
        Root("Confirm");
        _session.Answer(Dialog.Id, FolderAnswer.Confirm);
        Assert.Null(_session.Dialog);
        Put(Model.Courses, "courses", "Loading", courses => courses["rootError"] = "La cartella è cambiata.");
        _session.Published(EngineEventKind.Courses);
        Assert.Equal("La cartella è cambiata.", Dialog.Problem);
        Assert.Equal("La cartella è cambiata.", _session.Notice!.Detail);
    }

    private void Failure(string? reason)
    {
        Put(Model.Courses, "courses", "Loading", courses => courses["rootError"] = reason);
        _session.Published(EngineEventKind.Courses);
    }

    [Fact]
    public void A_confirmed_question_does_not_come_back_while_the_folder_is_being_taken()
    {
        _session.WindowShown();
        Root("Confirm");
        _session.Answer(Dialog.Id, FolderAnswer.Confirm);
        Failure("La cartella è cambiata.");
        _session.Answer(Dialog.Id, FolderAnswer.Confirm);
        Failure(null); // the engine tries again
        Assert.Null(_session.Dialog);
        _session.WindowClosed();
        _session.WindowShown();
        Assert.Null(_session.Dialog);
        Failure("La cartella è cambiata.");
        Assert.Equal("La cartella è cambiata.", Dialog.Problem);
    }

    [Fact]
    public void After_a_confirmation_the_next_picked_folder_is_asked_about()
    {
        _session.WindowShown();
        Root("Confirm");
        _session.Answer(Dialog.Id, FolderAnswer.Confirm);
        _session.FolderPicked();
        Root("Confirm", root => root["prompt"]!["confirmationId"] = 4);
        Assert.NotNull(_session.Dialog);
    }

    [Fact]
    public void A_question_cancelled_and_then_confirmed_says_why_it_failed()
    {
        _session.WindowShown();
        Root("Confirm");
        _session.Answer(Dialog.Id, null);
        _session.Ask();
        _session.Answer(Dialog.Id, FolderAnswer.Confirm);
        Failure("La cartella è cambiata.");
        Assert.Equal("La cartella è cambiata.", Dialog.Problem);
    }

    [Fact]
    public void Another_folder_cancelled_while_the_one_in_use_works_is_forgotten()
    {
        _session.WindowShown();
        Root("Confirm", root => root["prompt"]!["menuLine"] = null);
        Assert.NotNull(_session.Notice);
        _session.Answer(Dialog.Id, null);
        Assert.Null(_session.Notice);
        _session.FolderPicked();
        Root("Confirm", root => (root["prompt"]!["menuLine"], root["prompt"]!["confirmationId"]) = (null, 4));
        Assert.NotNull(_session.Dialog);
    }

    [Fact]
    public void A_new_folder_is_asked_about_also_while_the_old_one_is_blocked()
    {
        _session.WindowShown();
        Root("InUse");
        Blocked(moves: true);
        Assert.Equal("Spostamento interrotto", _session.Notice!.Title);
        Root("Confirm", root => root["state"] = "authorized");
        Assert.NotNull(Dialog.Prompt.ConfirmationId);
        _session.Answer(Dialog.Id, null);
        Assert.Equal("Spostamento interrotto", _session.Notice!.Title); // and then the old one can be recovered
        Blocked(moves: false);
        _session.Ask();
        Assert.Equal(FolderAnswer.Retry, Dialog.Prompt.Actions[0].Answer);
    }

    [Fact]
    public void Signed_out_no_recovery_is_offered_that_the_engine_would_refuse()
    {
        Root("InUse", root => root["state"] = "unverified");
        Blocked(moves: true);
        Assert.Equal((null, null), (_session.Notice, _session.MenuLine));
        Blocked(moves: false);
        Assert.Null(_session.Notice);
    }

    [Fact]
    public void A_refusal_is_not_an_answer()
    {
        _session.WindowShown();
        Root("Confirm");
        _status = Status.State;
        _session.Answer(Dialog.Id, FolderAnswer.Confirm);
        Assert.Null(_session.Dialog);
        Root("Confirm", root => root["prompt"]!["confirmationId"] = 4);
        Assert.NotNull(_session.Dialog);
    }

    [Fact]
    public void A_cancelled_question_sends_nothing_and_comes_back_only_when_asked_for_or_after_another_folder()
    {
        _session.WindowShown();
        Root("Confirm");
        _session.Answer(Dialog.Id, null);
        Assert.Empty(_sent);
        Assert.Null(_session.Dialog);
        Root("Confirm", root => root["prompt"]!["confirmationId"] = 4); // asked again in the same words
        Assert.Null(_session.Dialog);
        _session.WindowClosed();
        _session.WindowShown();
        Assert.Null(_session.Dialog);
        Assert.NotNull(_session.Notice);

        _session.Ask();
        Assert.True(Dialog.AskedFor);
        _session.Answer(Dialog.Id, null);
        Root("Confirm", root => root["prompt"]!["question"] = "folderNotEmpty|polimi|4242|/another");
        Assert.NotNull(_session.Dialog); // another question
        _session.Answer(Dialog.Id, null);

        _session.FolderPicked();
        Root("Confirm", root => root["prompt"]!["confirmationId"] = 5);
        Assert.False(Dialog.AskedFor);
    }

    [Fact]
    public void Only_what_is_on_screen_is_answered()
    {
        _session.WindowShown();
        Root("Confirm");
        var first = Dialog;
        Put(Model.Root, "root", "Confirm", root => root["prompt"]!["confirmationId"] = 4); // the event is on its way
        _session.Answer(first.Id, FolderAnswer.Confirm);
        Assert.Empty(_sent);
        Assert.NotEqual(first.Id, Dialog.Id);
        _session.Answer(first.Id, FolderAnswer.Confirm);
        Assert.Empty(_sent);
        _session.Answer(Dialog.Id, FolderAnswer.Confirm);
        Assert.Equal(["RootConfirm(4)"], _sent);
    }

    [Fact]
    public void While_the_engine_is_busy_the_question_stays_and_says_why()
    {
        _session.WindowShown();
        Root("Confirm");
        int id = Dialog.Id;
        _status = Status.Busy;
        _session.Answer(id, FolderAnswer.Confirm);
        Assert.Equal(id, Dialog.Id);
        Assert.StartsWith("Un'altra operazione", Dialog.Problem);
        _status = Status.Ok;
        _session.Answer(id, FolderAnswer.Confirm);
        Assert.Null(_session.Dialog);
    }

    [Fact]
    public void A_window_that_closes_is_not_an_answer()
    {
        _session.WindowShown();
        Root("Confirm");
        int id = Dialog.Id;
        _session.WindowClosed();
        _session.Answer(id, null); // what the dialog says when its window goes
        _session.WindowShown();
        Assert.NotNull(_session.Dialog);
    }

    [Fact]
    public void The_folder_of_another_account_is_only_a_notice_with_two_ways_out()
    {
        _session.WindowShown();
        Root("OtherOwner");
        Assert.Null(_session.Dialog);
        _session.Ask();
        Assert.Equal([FolderAnswer.PickFolder, FolderAnswer.SignIn], Dialog.Prompt.Actions.Select(action => action.Answer));
        _session.Answer(Dialog.Id, FolderAnswer.SignIn);
        _session.Ask();
        _session.Answer(Dialog.Id, FolderAnswer.PickFolder);
        Assert.Equal(["sign in", "pick"], _sent);
    }

    [Fact]
    public void A_recovery_that_failed_can_be_tried_again_and_its_moves_given_up()
    {
        _session.WindowShown();
        Root("RecoveryFailed");
        _session.Ask();
        _session.Answer(Dialog.Id, FolderAnswer.Retry);
        Assert.Equal(["RecoveryRetry()"], _sent);

        Root("InUse"); // the engine recovers, or gives up moves, only in a folder that is the account's
        Blocked(moves: true);
        Assert.Equal("Spostamento interrotto", _session.Notice!.Title);
        Assert.Equal("Riprova recupero", _session.MenuLine); // the engine's texts send the user to it
        _session.Ask();
        Assert.Equal([FolderAnswer.AbandonMoves, FolderAnswer.Retry], Dialog.Prompt.Actions.Select(action => action.Answer));
        _session.Answer(Dialog.Id, FolderAnswer.AbandonMoves);
        Assert.Equal("RecoveryAbandonMoves()", _sent[^1]);
        Blocked(moves: true, recovering: true);
        Assert.Equal((null, null), (_session.Notice, _session.MenuLine));

        Root("InUse");
        Blocked(moves: false); // a rename left halfway: ROOT has nothing to say
        Assert.Equal("BeepBar non è riuscito a recuperare la cartella", _session.Notice!.Title);
    }

    [Fact]
    public void Nothing_is_said_when_nothing_changed_nor_by_a_core_without_the_model()
    {
        Root("Confirm");
        int changes = _changes;
        _session.Published(EngineEventKind.Courses);
        _session.Published(EngineEventKind.SyncStatus);
        Assert.Equal(changes, _changes);
        _documents.Clear();
        _session.Published(EngineEventKind.Courses);
        Assert.Null(_session.Notice);
        _session.Ask();
        Assert.Null(_session.Dialog);
    }
}
