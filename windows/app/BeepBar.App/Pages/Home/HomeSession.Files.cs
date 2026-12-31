using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>What Home does to a file, as the page of its course (#978). The engine does it, and publishes what came of it.</summary>
internal sealed partial class HomeSession
{
    private readonly FileAction _action = new();
    /// <summary>The course whose files the engine is changing, or reads again after a change.</summary>
    private long? _acted;
    /// <summary>What the message is about, when it is about a file: its course, and the file if it went to the Recycle Bin.</summary>
    private (long Course, string? Trashed)? _fileDone;
    /// <summary>The file whose name is a field.</summary>
    private HomeFileRow? _renaming;
    /// <summary>The file of the last rename, which the engine may give back.</summary>
    private HomeFileRow? _renamed;
    /// <summary>The rename that waits for the user to accept another extension.</summary>
    private FileAction.Rename? _question;
    private bool _asks;
    /// <summary>What Home had before the last action changed it.</summary>
    private HomeModel? _heldRows;

    /// <summary>Asks whether a file may get another extension; false when no question can be shown now. The answer is <see cref="ConfirmExtension"/>.</summary>
    public Func<string, bool> AskExtension { get; set; } = _ => false;

    /// <summary>What is in the field of the file that is being renamed.</summary>
    public string RenameText { get; set; } = "";

    /// <summary>The files of a course may have changed: an open preview follows.</summary>
    public Action? FilesChanged { get; set; }

    /// <summary>Read when the menu opens: the rows need nothing of it.</summary>
    public HomeFileMenu Menu(HomeFileRow file)
    {
        if (Read<CourseModel>(file.CourseId) is not { } course) return new(false, null, []);
        return course.Files.FirstOrDefault(item => item.Id == file.Id && !CourseBuilder.IsExcluded(item)) is { } listed
            ? new(CanChange(course), builder.Row(listed), builder.Folders(course, listed))
            : new(false, null, []) { IsRead = course.Materials.IsLoaded };
    }

    public void StartRename(HomeFileRow file)
    {
        if (!CanChange(Read<CourseModel>(file.CourseId))) return;
        (RenameText, _renaming) = (file.Name, file);
        DrawToast();
    }

    public void CancelRename()
    {
        _renaming = null;
        DrawToast();
    }

    public void SubmitRename()
    {
        if (_renaming is not { } file) return;
        string name = RenameText.Trim();
        if (name.Length == 0 || name == file.Name) CancelRename();
        else Send(file, new(file.Id, name, false));
    }

    /// <summary>The question about the extension still has a name to send.</summary>
    public bool IsAsking => _question is not null;
    public bool CanConfirmExtension => _question is not null && _renamed is { } file && CanChange(Read<CourseModel>(file.CourseId));

    /// <summary>The user wants the other extension. False when the engine does not take it now.</summary>
    public bool ConfirmExtension() => _question is { } asked && _renamed is { } file && Send(file, asked with { IsConfirmed = true });

    private bool Send(HomeFileRow file, FileAction.Rename rename)
    {
        if (!Send(file.CourseId, engine => engine.RenameFile(file.CourseId, rename.Id, rename.Name, rename.IsConfirmed), rename)) return false;
        (_renamed, _renaming) = (file, null);
        DrawToast();
        return true;
    }

    /// <param name="folder">One of <see cref="HomeFileMenu.Folders"/>.</param>
    public void Move(HomeFileRow file, string folder) => Send(file.CourseId, engine => engine.MoveFile(file.CourseId, file.Id, folder));

    public void Trash(HomeFileRow file) => Send(file.CourseId, engine => engine.TrashFile(file.CourseId, file.Id), trashed: file.Id);

    /// <summary>The engine's history, whose last action is the one of the message: it also knows what to do with a binned file (#920).</summary>
    private void UndoFile()
    {
        if (_fileDone is { } done && _toast?.CanUndo == true) Send(done.Course, engine => engine.UndoFileChange(), isUndo: true);
    }

    private static bool CanChange(CourseModel? course) => course?.Materials is { IsLoaded: true, IsBusy: false };

    private bool Send(long course, Func<Engine, int> command, FileAction.Rename? rename = null, string? trashed = null, bool isUndo = false)
    {
        // An Undo needs no list of files, which the engine may still be reading after the action it takes back.
        if (engine() is not { } running || Read<CourseModel>(course) is not { } now || !(isUndo ? !now.Materials.IsBusy : CanChange(now))) return false;
        int status = command(running);
        (_question, _asks) = (null, false);
        if (status == Status.Ok) _action.Begin(now.Materials, rename, trashed);
        else _action.Forget();
        if (status == Status.Ok) (_acted, _heldRows) = (course, _source.Home);
        else (_acted, _heldRows) = (null, null);
        Say(status == Status.Ok ? null : builder.FileRefused(status));
        return status == Status.Ok;
    }

    private void ForgetFiles()
    {
        _action.Forget();
        (_acted, _renaming, _renamed, _question, _asks, _heldRows) = (null, null, null, null, false, null);
        if (_fileDone is not null) (_toast, _fileDone) = (null, null);
    }

    /// <summary>After <see cref="ReadAll"/>: what the engine published about the last action.</summary>
    /// <param name="before">What there was before it.</param>
    private void FollowFiles(HomePage.Source before, int kind)
    {
        if ((before.Account?.UserId, before.Settings?.RootPath) != (_source.Account?.UserId, _source.Settings?.RootPath)) ForgetFiles();
        if (_acted is { } id) Follow(id, isRunOver: kind == EngineEventKind.RunEnded);
        FilesChanged?.Invoke();
    }

    private void Follow(long id, bool isRunOver)
    {
        if (Read<CourseModel>(id) is not { } course)
        {
            ForgetFiles();
            return;
        }
        var came = _action.Follow(course.Materials);
        if (came?.Done is { } text) (_toast, _isTickToast, _fileDone) = (new(text, came.Trashed is null) { IsTrash = came.Trashed is not null }, false, (id, came.Trashed));
        else if (came is { Rename: { } asked, AsksExtension: true }) (_question, _asks) = (asked, true);
        else if (came is not null)
        {
            (_toast, _isTickToast, _fileDone) = (new(came.Failed!, false), false, null);
            if (came.Rename is { } rename) Reopen(rename); // the name can be corrected at once
        }
        if (_action.IsRunning)
        {
            if (course.Materials.IsLoaded) _heldRows = _source.Home;
            return;
        }
        // The engine drops the files of the course with the action and reads them again: for that moment Home keeps the
        // rows it had, or they would all go and come back. Should the reading fail nothing says so: the end of a run, which reads
        // them again, or coming back to the window ends the wait.
        if (!course.Materials.IsLoaded)
        {
            if (isRunOver) _heldRows = null;
            else HoldRows();
            return;
        }
        // Only now it is known whether the file can be downloaded again: one of the user's own cannot.
        if (_fileDone is { Trashed: { } trashed } && course.Files.Any(file => file.Id == trashed && CourseBuilder.IsExcluded(file))) _toast = _toast! with { CanUndo = true };
        (_acted, _heldRows) = (null, null);
    }

    private void HoldRows()
    {
        if (_source.Home is { } home && _heldRows is { } held) _source = _source with { Home = home with { FileRows = held.FileRows, OtherFileRows = held.OtherFileRows, NewFilesTotal = held.NewFilesTotal } };
    }

    /// <summary>After a reading that <see cref="FollowFiles"/> did not make: the rows of before stay while the course is read again.</summary>
    private void KeepRows()
    {
        if (_acted is { } id && Read<CourseModel>(id)?.Materials.IsLoaded == false) HoldRows();
    }

    /// <summary>The user looks again: no more rows of before.</summary>
    private void ShowFilesAsTheyAre()
    {
        if (_heldRows is null || _action.IsRunning) return;
        _heldRows = null;
        _source = _source with { Home = Read<HomeModel>() };
    }

    private void Reopen(FileAction.Rename rename)
    {
        if (_renamed is { } file && _renaming is null) (RenameText, _renaming) = (rename.Name, file);
    }

    /// <summary>After <see cref="Refresh"/>: a dialog comes over a page that is up to date, and once the engine would take the answer.</summary>
    private void AskIfWanted()
    {
        if (!_asks || !CanConfirmExtension) return;
        _asks = false;
        if (_question is not { } asked || AskExtension(asked.Name)) return;
        _question = null;
        Reopen(asked);
        DrawToast();
    }

    // ----- Quick look -----

    /// <summary>Null for a file that the engine has not read.</summary>
    public HomeFilePreview? Preview(HomeFileRow file) => new HomeFilePreview(this, file) is var preview && preview.Previews().Count > 0 ? preview : null;

    internal string? Find(HomeFileRow file, string path) => PathOf(file.CourseId, path);

    internal void Show(string path, bool open) => show(path, open);
}

/// <summary>The preview of one file of Home, as on the Mac: the others of the list are of other courses.</summary>
internal sealed partial class HomeFilePreview : IFilePreviews
{
    private readonly HomeSession _session;
    private readonly HomeFileRow _file;
    private IReadOnlyList<CourseFileRow> _files = [];

    public HomeFilePreview(HomeSession session, HomeFileRow file)
    {
        (_session, _file) = (session, file);
        Update();
    }

    public bool? CanEdit { get; private set; }

    /// <summary>Reads the file again.</summary>
    public void Update()
    {
        var menu = _session.Menu(_file);
        CanEdit = menu.CanEdit;
        if (menu.IsRead) _files = menu.Preview is { } row ? [row] : []; // after a sync the engine reads the files again: the old row stays till then
    }

    public IReadOnlyList<CourseFileRow> Previews() => _files;
    public string? Find(CourseFileRow file) => _session.Find(_file, file.Path);
    public void OpenFile(CourseFileRow file) => Show(file, CourseFiles.Opens(file.Path));
    public void Reveal(CourseFileRow file) => Show(file, false);
    public void Trash(CourseFileRow file) => _session.Trash(_file);
    public void StartRename(CourseFileRow file) => _session.StartRename(_file);

    private void Show(CourseFileRow file, bool open)
    {
        if (Find(file) is { } path) _session.Show(path, open);
    }
}
