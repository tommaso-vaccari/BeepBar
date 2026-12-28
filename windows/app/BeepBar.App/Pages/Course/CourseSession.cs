using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>The page of a course without its controls: reads the engine while the page is open and passes the clicks on. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="show">Opens a file, given by its full path, or shows it in Explorer.</param>
internal sealed class CourseSession(Func<Engine?> engine, CourseBuilder builder, Action<ShellPage> go, Action<string, bool> show, LessonLinks? links = null,
    CourseFileLayout fileLayout = default, Action<CourseFileLayout>? saveFileLayout = null, LessonClicks? clicks = null) : IFilePreviews
{
    private static readonly CoursePage.Source Nothing = new(null, null, null);
    private CoursePage.Source _source = Nothing;
    private CourseChoices _choices = new();
    private CourseFileLayout _fileLayout = fileLayout;
    private Action<CoursePage?>? _draw;
    private bool _drawn;
    private CourseEdits _edits = new();
    /// <summary>The action that this page asked for, until the engine says how it went.</summary>
    private Doing? _doing;
    /// <summary>The rename that waits for the user to accept another extension.</summary>
    private Rename? _question;
    private bool _asks;
    /// <summary>
    /// The synced files that this page sent to the Recycle Bin, with what the engine said of each action: the next one
    /// to be undone is one of them when the engine says the same again. Not the depth of the history, which other
    /// actions reach again after an undo (#823).
    /// </summary>
    private readonly List<(long Course, string File, string Text)> _binned = [];
    private bool _isReading;
    private long _wantsExcluded;
    /// <summary>How many actions could be undone at the last look. More means that one has just succeeded.</summary>
    private long? _depth;
    /// <summary>Why the engine did not take the last command on a lesson, the key of its text.</summary>
    private string? _lessonsProblem;
    private readonly LessonLists _lessons = new();

    private sealed record Rename(string Id, string Name, bool IsConfirmed);
    /// <param name="Before">What the engine said of the action before, null once it began with this one.</param>
    private sealed record Doing(Rename? Rename, string? Trashed, CourseMaterialsStatusProblem? Before);

    /// <summary>Asks whether a file may get another extension; false when no question can be shown now. The answer is <see cref="ConfirmExtension"/>.</summary>
    public Func<string, bool> AskExtension { get; set; } = _ => false;

    /// <summary>What is on the page now.</summary>
    public CoursePage? Shown { get; private set; }

    /// <summary>The open course, 0 without a page.</summary>
    public long Id { get; private set; }

    /// <param name="draw">Gets the page now and whenever it changes, until <see cref="Close"/>; null for a course the engine does not have.</param>
    public void Open(long id, Action<CoursePage?> draw)
    {
        Leave();
        // Another course starts with its own filters, as on the Mac.
        if (id != Id) _choices = new() { Excluded = id == _wantsExcluded, FileLayout = _fileLayout };
        _wantsExcluded = 0;
        (_edits, _doing, _question, _depth, _isReading) = (new(), null, null, null, false);
        (Id, _draw, _drawn) = (id, draw, false);
        List();
        ReadAll();
        _lessons.Forget();
        _edits = _edits with { Old = _source.Course?.Materials.Problem };
        Refresh();
        AskForLessons();
    }

    /// <summary>
    /// Also with the page open (#933): access or the archive of the course can arrive after it, and nothing else would
    /// end «loading». The engine knows whether its list is old.
    /// </summary>
    private void AskForLessons()
    {
        if (_source.Course?.Recordings is not { Access: CourseRecordingsAccess.Ready } archive) { _lessons.Forget(); return; }
        _lessons.Ask(Read<AccountModel>()?.UserId, archive.HasArchive ? [Id] : [], () => engine()?.RefreshRecordings(Id, force: false) == Status.Ok);
    }

    /// <summary>What was new on the page is not any more.</summary>
    private void Leave()
    {
        _lessonsProblem = null;
        links?.Quiet();
        if (_source.Course is { Recordings.IsEnabled: true } left && left.Lessons.Any(lesson => lesson.IsNew)) engine()?.MarkRecordingsSeen(left.Course.Id);
    }

    public void Close()
    {
        Leave();
        if (Id != 0) engine()?.ShowCourseFiles(0);
        (Id, _draw, _source, Shown, _choices, _edits, _doing, _question, _depth) = (0, null, Nothing, null, new(), new(), null, null, null);
    }

    /// <summary>The engine started after the page opened.</summary>
    public void EngineStarted()
    {
        if (_draw is { } draw) Open(Id, draw);
    }

    /// <summary>The window came to the front: «oggi» may be another day by now.</summary>
    public void Activated(bool active)
    {
        IsActive = active;
        if (active) Refresh();
    }

    /// <summary>False while another window has the keyboard, which a redraw must not take.</summary>
    public bool IsActive { get; private set; } = true;

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (_draw is null) return;
        switch (kind)
        {
            // The progress of a sync arrives ten times a second; what it brings comes with the end of the run.
            case EngineEventKind.SyncStatus:
                var (before, tray) = (_source.Tray, Read<TrayModel>());
                if (before?.ShellState == tray?.ShellState && before?.LastSyncAt == tray?.LastSyncAt) return;
                _source = _source with { Tray = tray };
                break;
            case EngineEventKind.Recordings: _source = _source with { Course = Read<CourseModel>(Id) }; break;
            // Signing out forgets the courses and publishes the account alone.
            case EngineEventKind.Account or EngineEventKind.Courses or EngineEventKind.News or EngineEventKind.PendingChoices or EngineEventKind.RunEnded or EngineEventKind.Settings:
                ReadAll();
                // Refused before, or dropped with the folder it was in. One that failed is not tried again: it would fail for ever.
                if (!_edits.IsListing || _source.Course?.Materials is { IsLoaded: false, IsLoading: false, Problem: null }) List();
                break;
            default: return;
        }
        if (kind != EngineEventKind.SyncStatus) AskForLessons();
        Refresh();
        if (!_asks) return;
        _asks = false;
        if (_question is not { } asked || AskExtension(asked.Name)) return;
        Reopen(asked);
        Refresh();
    }

    public void Show(LessonFilter filter) => Choose(_choices with { Lessons = filter });
    public void Show(FileFilter filter) => Choose(_choices with { Files = filter });

    /// <param name="selected">The view opens on its folder, as on the Mac.</param>
    public void ShowFilesAs(CourseFileLayout layout, CourseFileRow? selected = null)
    {
        if (_choices.FileLayout == layout && _choices.ShownLayout == layout) return;
        if (_fileLayout != layout)
        {
            _fileLayout = layout;
            saveFileLayout?.Invoke(layout);
        }
        Choose(_choices with
        {
            FileLayout = layout, FileFolder = selected is { Id: not null, IsAway: false } ? CourseFiles.Folder(selected.Path) : "",
            Excluded = _choices.Excluded && layout == CourseFileLayout.List,
        });
    }

    public void ShowFileFolder(string folder)
    {
        if (_choices.ShownLayout == CourseFileLayout.List || folder == _choices.FileFolder) return;
        _edits = _edits with { Renaming = null };
        Choose(_choices with { FileFolder = folder });
    }

    /// <summary>For a page that may not be open yet: it opens itself later, with the first layout.</summary>
    public void ShowExcluded(long course)
    {
        if (course == Id) Choose(_choices with { Excluded = true, Files = FileFilter.All });
        else _wantsExcluded = course;
    }
    public void ToggleExcluded() => Choose(_choices with { Excluded = !_choices.Excluded });

    /// <summary>The column that sorts already turns the order round.</summary>
    public void Sort(FileSort sort) => Choose(_choices with { Sort = sort, Descending = _choices.Sort == sort && !_choices.Descending });

    /// <summary>Opens the folders that a file is in, so that it has a row.</summary>
    public void Unfold(CourseFileRow file)
    {
        if (_choices.ShownLayout != CourseFileLayout.List)
        {
            ShowFileFolder(CourseFiles.Folder(file.Path));
            return;
        }
        var open = _choices.Folded.Where(folder => !file.Path.StartsWith(folder + "/", StringComparison.Ordinal)).ToArray();
        if (open.Length < _choices.Folded.Count) Choose(_choices with { Folded = new(open) });
    }

    public void Fold(CourseFileRow folder)
    {
        if (_choices.Files == FileFilter.All) // a filter shows what it found, in every folder
            Choose(_choices with { Folded = new(_choices.Folded.Contains(folder.Path) ? _choices.Folded.Where(path => path != folder.Path) : _choices.Folded.Append(folder.Path)) });
    }

    // ----- Lessons -----

    public void SignIn() => engine()?.SignInToRecordings();
    public void SortLessons(bool oldestFirst) => Choose(_choices with { OldestFirst = oldestFirst });

    public void Play(CourseLessonRow lesson)
    {
        if (lesson is { Id: { } id, CanPlay: true }) go(ShellPage.Lesson(id, Id));
    }

    /// <summary>The button of the cover.</summary>
    public void PlayNext()
    {
        if (Shown?.NeedsSignIn == true) SignIn();
        else if (_source.Course is { TargetLessonId: { } id, Recordings.Access: CourseRecordingsAccess.Ready }) go(ShellPage.Lesson(id, Id));
    }

    public void Tick(CourseLessonRow lesson)
    {
        if (lesson is { Id: { } id, CanCheck: true }) Mark([id], !lesson.IsDone);
    }

    public void MarkDone(IEnumerable<CourseLessonRow> lessons) => Mark([.. lessons.Where(lesson => lesson is { Id: not null, CanCheck: true, IsDone: false }).Select(lesson => lesson.Id!)], true);

    /// <summary>«In aula»: the latest lesson was seen there.</summary>
    public void Attend(PointerSpot? at)
    {
        if (_source.Course is { MarkTargetLessonId: { } id } course && course.Lessons.Any(lesson => lesson.Id == id && lesson.CheckboxEnabled) && clicks?.Counts(id, at) != false) Mark([id], true);
    }

    public void Watch(CourseLessonRow lesson)
    {
        if (lesson.Id is { } id) Ask([id], "couldn_t_save_the_watchlist_try_again_3740d8", (engine, id) => engine.SetLessonWatchlisted(id, Id, !lesson.InWatchlist));
    }

    public void AddToWatchlist(IEnumerable<CourseLessonRow> lessons) =>
        Ask([.. lessons.Where(lesson => lesson is { Id: not null, InWatchlist: false }).Select(lesson => lesson.Id!)], "couldn_t_save_the_watchlist_try_again_3740d8", (engine, id) => engine.SetLessonWatchlisted(id, Id, true));

    private void Mark(string[] lessons, bool done)
    {
        _choices = _choices with { Ticked = new(_choices.Ticked.Union(lessons)) };
        Ask(lessons, "couldn_t_save_the_lesson_status_try_again_f8727e", (engine, id) => engine.SetLessonDone(id, done, leavesWatchlist: false));
    }

    private void Ask(string[] lessons, string refused, Func<Engine, string, int> command)
    {
        if (lessons.Length == 0 || engine() is not { } running) return;
        _lessonsProblem = lessons.Count(id => command(running, id) != Status.Ok) > 0 ? builder[refused] : null;
        Refresh();
    }

    /// <summary>Its page on Webex, in the browser or on the clipboard.</summary>
    public void Link(CourseLessonRow lesson, bool copies)
    {
        if (lesson is not { Id: { } id, CanPlay: true }) return;
        Say(null);
        links?.Ask(id, copies, Say);

        void Say(string? problem)
        {
            _lessonsProblem = problem;
            Refresh();
        }
    }

    /// <summary>Asks before a lesson that was added with a link is deleted. The answer is <see cref="Delete"/>.</summary>
    public Action<CourseLessonRow> AskDelete { get; set; } = _ => { };

    public void Delete(CourseLessonRow lesson)
    {
        if (lesson is { Id: { } id, IsAdded: true }) Ask([id], "couldn_t_save_the_lesson_try_again_ee48cc", (engine, id) => engine.DeleteLesson(id));
    }

    // ----- Files -----

    bool? IFilePreviews.CanEdit => Shown?.CanEdit == true;
    public void OpenFile(CourseFileRow file) => Show(file, CourseFiles.Opens(file.Path));
    public void Reveal(CourseFileRow file) => Show(file, false);

    public void OpenFolder()
    {
        if (CourseFiles.Find(_source.Settings?.RootPath, _source.Course?.Course.Folder, "") is { } folder) show(Path.TrimEndingDirectorySeparator(folder), false);
    }

    /// <summary>The full path of a file, null for one that is not in the folder of the course.</summary>
    public string? Find(CourseFileRow file) =>
        file.IsAway ? null : CourseFiles.Find(_source.Settings?.RootPath, _source.Course?.Course.Folder, file.Path);

    /// <summary>The files that Quick Look goes through, in the chosen order. List includes the closed folders.</summary>
    public IReadOnlyList<CourseFileRow> Previews() => builder.Build(_source, _choices with { Folded = new([]), Excluded = false })?.Files.Where(row => row.Id is not null).ToArray() ?? [];

    // ----- What is done to a file. The engine does it, and publishes what came of it. -----

    /// <summary>What is in the field of the file that is being renamed.</summary>
    public string RenameText { get; set; } = "";

    public void StartRename(CourseFileRow file)
    {
        if (!CanChange(file)) return;
        (RenameText, _edits) = (file.Name, _edits with { Renaming = file.Id });
        Refresh();
    }

    public void CancelRename()
    {
        _edits = _edits with { Renaming = null };
        Refresh();
    }

    public void SubmitRename()
    {
        if (_edits.Renaming is not { } id) return;
        string name = RenameText.Trim();
        if (name.Length == 0 || name == Material(id)?.Name) CancelRename();
        else if (Shown?.CanEdit == true) Send(new Rename(id, name, false));
    }

    /// <summary>The question about the extension still has a name to send.</summary>
    public bool IsAsking => _question is not null;

    /// <summary>The user wants the other extension. False when the engine does not take it now.</summary>
    public bool ConfirmExtension() => _question is { } asked && Shown?.CanEdit == true && Send(asked with { IsConfirmed = true });

    private bool Send(Rename rename)
    {
        if (!Send(engine => engine.RenameFile(Id, rename.Id, rename.Name, rename.IsConfirmed), rename: rename)) return false;
        _edits = _edits with { Renaming = null };
        Refresh();
        return true;
    }

    /// <summary>The folders a file can go to: the path that <see cref="Move"/> takes, and the name.</summary>
    public IReadOnlyList<(string Path, string Name)> MoveTargets(CourseFileRow file) => _source.Course is { } model ? builder.Folders(model, CourseFiles.Folder(file.Path)) : [];

    public void Move(CourseFileRow file, string folder)
    {
        if (CanChange(file)) Send(engine => engine.MoveFile(Id, file.Id!, folder));
    }

    /// <summary>Where a file goes when it is dropped on a row, null when it cannot or is there already.</summary>
    public string? DropFolder(CourseFileRow file, CourseFileRow target) =>
        !CanChange(file) || target.IsAway || (target.Id is null ? target.Path : CourseFiles.Folder(target.Path)) is var folder && folder == CourseFiles.Folder(file.Path) ? null : folder;

    public void Trash(CourseFileRow file)
    {
        if (CanChange(file)) Send(engine => engine.TrashFile(Id, file.Id!), trashed: file.Id);
    }

    public void DownloadAgain(CourseFileRow file)
    {
        if (file is { IsAway: true, Id: { } id } && Shown?.CanEdit == true) Send(engine => engine.DownloadFileAgain(Id, id));
    }

    /// <summary>The button of the message, or Ctrl+Z.</summary>
    public void Undo()
    {
        if (Shown?.CanEdit != true || _source.Course?.Materials.Undo is not { } last) return;
        // Windows does not say where a file went in the bin, so the engine cannot take it back: a synced one is downloaded again.
        bool isUnread = false;
        for (int i = _binned.Count - 1; i >= 0; i--) // two files of one name say the same: the later one goes first
        {
            if (_binned[i] is var bin && (bin.Course != Id || bin.Text != last.Text) || Material(bin.File) is not { } file) continue;
            if (file.State != CourseMaterialState.Excluded)
            {
                isUnread = true;
                continue;
            }
            Send(engine => engine.DownloadFileAgain(Id, file.Id));
            return;
        }
        // A file that is still here may be one whose new state is not read yet: the engine could only refuse, and forget it.
        if (!isUnread) Send(engine => engine.UndoFileChange());
    }

    public void HideToast()
    {
        _edits = _edits with { Last = null };
        Refresh();
    }

    public void HideProblem()
    {
        _edits = _edits with { Refused = Status.Ok, Hidden = _source.Course?.Materials.Problem };
        Refresh();
    }

    private bool CanChange(CourseFileRow file) => file is { Id: not null, IsAway: false } && Shown?.CanEdit == true;
    private CourseMaterial? Material(string id) => _source.Course?.Files.FirstOrDefault(file => file.Id == id);

    private bool Send(Func<Engine, int> command, string? trashed = null, Rename? rename = null)
    {
        if (engine() is not { } running) return false;
        int status = command(running);
        (_doing, _question) = (status == Status.Ok ? new Doing(rename, trashed, _source.Course?.Materials.Problem) : null, null);
        _edits = _edits with { Refused = status, Hidden = null, Last = null };
        Refresh();
        return status == Status.Ok;
    }

    /// <summary>What the engine published about the last action.</summary>
    private void Follow()
    {
        if (_source.Course is not { Materials: var files }) return;
        if (files.IsLoading) _isReading = true;
        else if (_isReading)
        {
            _isReading = false;
            if (!files.IsLoaded) _edits = _edits with { Old = null }; // the same words, but about this folder and now
        }
        long depth = files.Undo?.Depth ?? 0;
        bool succeeded = depth > _depth;
        _depth = depth;
        if (files.Problem is null) _edits = _edits with { Hidden = null, Old = null };
        if (_doing is not { } doing) return;
        if (succeeded)
        {
            _doing = null;
            _edits = _edits with { Last = new(files.Undo!.Text, doing.Trashed) };
            if (doing.Trashed is { } trashed)
            {
                _binned.RemoveAll(bin => bin.File == trashed);
                _binned.Add((Id, trashed, files.Undo.Text));
            }
            return;
        }
        // Until the engine begins, it still says how the action before this one went.
        if (files.IsBusy || files.Problem != doing.Before) _doing = doing = doing with { Before = null };
        if (files.IsBusy || files.Problem is not { } problem || problem == doing.Before) return;
        _doing = null;
        if (doing.Rename is not { } rename) return;
        if (problem.Kind == CourseMaterialsStatusProblemKind.ConfirmExtension && !rename.IsConfirmed) (_question, _asks) = (rename, true);
        else Reopen(rename); // the name can be corrected at once
    }

    private void Reopen(Rename rename)
    {
        if (Material(rename.Id) is { State: not (CourseMaterialState.Excluded or CourseMaterialState.Trashed) }) (RenameText, _edits) = (rename.Name, _edits with { Renaming = rename.Id });
    }

    /// <summary>The engine reads the files of the course that is on screen, now and after every sync.</summary>
    private void List() => _edits = _edits with { IsListing = engine()?.ShowCourseFiles(Id) == Status.Ok };

    private void Show(CourseFileRow file, bool open)
    {
        if (Find(file) is { } path) show(path, open);
    }

    private void Choose(CourseChoices choices)
    {
        _choices = choices;
        Refresh();
    }

    private void ReadAll()
    {
        _source = new(Read<CourseModel>(Id), Read<TrayModel>(), Read<SettingsModel>());
        Follow();
    }

    private void Refresh()
    {
        if (_draw is null) return;
        var page = builder.Build(_source, _choices, _edits, _lessonsProblem);
        if (page is not null) _choices = page.Choices;
        if (_drawn && page == Shown) return;
        (Shown, _drawn) = (page, true);
        _draw(page);
    }

    private T? Read<T>(long argument = 0) where T : class, IReadModel
    {
        try { return engine()?.Read<T>(argument, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
