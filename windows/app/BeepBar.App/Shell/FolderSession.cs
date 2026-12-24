using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>What an answer does. The order in a question is the engine's.</summary>
internal enum FolderAnswer { Confirm, PickFolder, SignIn, Retry, AbandonMoves }

internal sealed record FolderAction(FolderAnswer Answer, string Title);

/// <summary>What needs the user: a question about the courses folder, or a recovery that cannot finish.</summary>
/// <param name="Question">The same when the same thing is asked again. Null for what never opens by itself.</param>
/// <param name="MenuLine">For the menu of the icon, null while the folder in use works.</param>
/// <param name="Problem">Why the folder of this question could not be taken after all.</param>
internal sealed record FolderPrompt(string Title, string Message, Values<FolderAction> Actions, long? ConfirmationId, string? Question, string? MenuLine, FolderNotice Notice, string? Problem = null);

/// <summary>The bar over the pages and in the panel, which opens the question.</summary>
internal sealed record FolderNotice(string Title, string Detail);

/// <param name="Id">New for every dialog: an answer to one that was replaced is ignored.</param>
/// <param name="AskedFor">The user opened it. One that comes by itself has no default button.</param>
/// <param name="Problem">Why the last answer could not be carried out.</param>
internal sealed record FolderDialog(int Id, FolderPrompt Prompt, bool AskedFor, string? Problem = null);

/// <summary>
/// The question about the folder, as the Mac's RootPromptPresenter: when it is on screen and which answer goes to the engine.
/// It lives as long as BeepBar, not as its window: what the user cancelled stays cancelled until another folder is picked.
/// Nothing in it is logged: the texts name the account and the folder. UI thread only.
/// </summary>
/// <param name="pickFolder">Lets the user pick, and gives the folder to the engine.</param>
internal sealed class FolderSession(Func<Engine?> engine, Func<string, string> text, Action pickFolder, Action signIn)
{
    private FolderPrompt? _latest;
    private string? _declined;
    /// <summary>The engine took the user's yes and works on it: asked again, «Annulla» would stop nothing.</summary>
    private string? _confirmed;
    private bool _windowShown;
    private int _lastId;

    /// <summary>The dialog or the bar changed.</summary>
    public event Action? Changed;

    public FolderDialog? Dialog { get; private set; }
    /// <summary>A question that was cancelled while the folder in use works says nothing more, as the Mac's menu.</summary>
    public FolderNotice? Notice => _latest is { MenuLine: null, Problem: null, Question: { } question } && question == _declined ? null : _latest?.Notice;
    public string? MenuLine => _latest?.MenuLine;

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>, or has just started.</summary>
    public void Published(int kind)
    {
        // The language and the account's name are in the texts.
        if (kind is EngineEventKind.Settings or EngineEventKind.Courses or EngineEventKind.Account or EngineEventKind.PendingChoices or EngineEventKind.RunEnded) Refresh();
    }

    public void WindowShown()
    {
        if (_windowShown) return;
        _windowShown = true;
        _latest = Read();
        if (Dialog is null) OpenByItself();
        Changed?.Invoke();
    }

    /// <summary>Not an answer: the next window asks again. Windows does not always say that the view of a closed window is gone.</summary>
    public void WindowClosed() => (_windowShown, Dialog, Changed) = (false, null, null);

    /// <summary>The user wants the question, also one that was cancelled.</summary>
    public void Ask()
    {
        _latest = Read();
        if (Dialog?.Prompt != _latest) Dialog = _latest is null ? null : Make(_latest, askedFor: Dialog is null);
        Changed?.Invoke();
    }

    /// <summary>What the engine asks next is a new question, even in the same words.</summary>
    public void FolderPicked() => _declined = _confirmed = null;

    /// <param name="action">Null for «Annulla».</param>
    public void Answer(int id, FolderAnswer? action)
    {
        if (Dialog is not { } answered || answered.Id != id) return;
        // Only what is on screen can be answered.
        if (action is not null && Read() != answered.Prompt) { Refresh(); return; }
        int status = action switch
        {
            FolderAnswer.Confirm when answered.Prompt.ConfirmationId is { } question => engine()?.ConfirmRoot(question) ?? Status.State,
            FolderAnswer.Retry => engine()?.RetryRecovery() ?? Status.State,
            FolderAnswer.AbandonMoves => engine()?.AbandonMoves() ?? Status.State,
            _ => Status.Ok,
        };
        if (status is not (Status.Ok or Status.State)) // a sync runs: the answer can be given again
        {
            Dialog = answered with { Problem = text(status == Status.Busy ? "another_operation_is_running_on_the_folder_try_a_8fbae6" : "this_folder_couldn_t_be_used_choose_another_one_cb3b4e") };
            Changed?.Invoke();
            return;
        }
        // A picker closed without a folder leaves the question, which must not come back by itself. One that was confirmed
        // may only with the reason, when the folder could not be taken after all.
        if (action != FolderAnswer.Confirm) _declined = answered.Prompt.Question ?? _declined;
        else if (status == Status.Ok) (_declined, _confirmed) = (null, answered.Prompt.Question);
        Dialog = null;
        Refresh();
        Changed?.Invoke();
        if (action == FolderAnswer.PickFolder) pickFolder();
        else if (action == FolderAnswer.SignIn) signIn();
    }

    private void Refresh()
    {
        var latest = Read();
        if (latest == _latest) return; // only a change opens a dialog
        _latest = latest;
        if (Dialog is null) { if (_windowShown) OpenByItself(); }
        else if (Dialog.Prompt != latest) Dialog = latest is null ? null : Make(latest, askedFor: false);
        Changed?.Invoke();
    }

    private void OpenByItself()
    {
        if (_latest is { Question: { } question } prompt && question != _declined && (question != _confirmed || prompt.Problem is not null)) Dialog = Make(prompt, askedFor: false);
    }

    private FolderDialog Make(FolderPrompt prompt, bool askedFor) => new(++_lastId, prompt, askedFor, prompt.Problem);

    private FolderPrompt? Read()
    {
        var choices = Read<PendingChoicesModel>();
        if (choices?.IsRecovering == true) return null; // nothing to answer until it ends
        var (root, courses) = (Read<RootModel>(), Read<CoursesModel>());
        // A folder just picked waits for its answer, whatever became of the one before.
        if (root?.Prompt is { Question: { } question } && question != _declined) return Prompt(root.Prompt, courses);
        // The engine recovers only the folder of the account: signed out, the way out is to sign in.
        bool isBlocked = courses?.RecoveryBlocked == true && (root is null || root.State == RootState.Authorized);
        if (isBlocked && choices?.HasPendingModuleMoves == true)
            return new(text("abandon_the_module_move_0f2155"), text("no_files_are_moved_or_deleted_beepbar_records_wh_805e77"),
                new([new(FolderAnswer.AbandonMoves, text("abandon_move_1de276")), Retry()]), null, null, text("retry_recovery_c8ac50"),
                new(text("move_interrupted_196cab"), text("the_move_is_pending_3a0bb2")));
        if (!isBlocked) return root?.Prompt is { } prompt ? Prompt(prompt, courses) : null;
        string title = text("beepbar_couldn_t_recover_the_folder_57e87f");
        return new(title, text("recovering_this_folder_didn_t_work_your_files_ar_e523ab"), new([Retry()]), null, null, text("retry_recovery_c8ac50"), new(title, ""));
    }

    private static FolderPrompt Prompt(RootPrompt prompt, CoursesModel? courses)
    {
        string? problem = prompt.ConfirmationId is not null && courses?.RootError is { Length: > 0 } error ? error : null;
        return new(prompt.Title, prompt.Message, new(prompt.Actions.Select(action => new FolderAction(action.Kind switch
        {
            RootPromptActionsItemKind.Confirm => FolderAnswer.Confirm,
            RootPromptActionsItemKind.SignInWithOriginalAccount => FolderAnswer.SignIn,
            RootPromptActionsItemKind.Retry => FolderAnswer.Retry,
            _ => FolderAnswer.PickFolder,
        }, action.Title))), prompt.ConfirmationId, prompt.Question, prompt.MenuLine,
            prompt.MenuLine is { } line ? new(line, problem ?? prompt.Title) : new(prompt.Title, problem ?? ""), problem);
    }

    private FolderAction Retry() => new(FolderAnswer.Retry, text("retry_recovery_c8ac50"));

    private T? Read<T>() where T : class, IReadModel
    {
        T? model = null;
        try { engine()?.Read(0, out model); }
        catch (JsonException error) { Debug.WriteLine(error); }
        return model;
    }
}
