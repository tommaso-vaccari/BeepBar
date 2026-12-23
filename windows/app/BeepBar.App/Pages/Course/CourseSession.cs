using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>The page of a course without its controls: reads the engine while the page is open and passes the clicks on. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="show">Opens a file, given by its full path, or shows it in Explorer.</param>
internal sealed class CourseSession(Func<Engine?> engine, CourseBuilder builder, Action<ShellPage> go, Action<string, bool> show)
{
    private static readonly CoursePage.Source Nothing = new(null, null, null, null);
    private CoursePage.Source _source = Nothing;
    private CourseChoices _choices = new();
    private Action<CoursePage?>? _draw;
    private bool _drawn;

    /// <summary>What is on the page now.</summary>
    public CoursePage? Shown { get; private set; }

    /// <summary>The open course, 0 without a page.</summary>
    public long Id { get; private set; }

    /// <param name="draw">Gets the page now and whenever it changes, until <see cref="Close"/>; null for a course the engine does not have.</param>
    public void Open(long id, Action<CoursePage?> draw)
    {
        // Another course starts with its own filters, as on the Mac.
        if (id != Id) _choices = new();
        (Id, _draw, _drawn) = (id, draw, false);
        ReadAll();
        Refresh();
    }

    public void Close() => (Id, _draw, _source, Shown, _choices) = (0, null, Nothing, null, new());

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
            // Signing out forgets the courses and publishes the account alone.
            case EngineEventKind.Account or EngineEventKind.Courses or EngineEventKind.News or EngineEventKind.PendingChoices or EngineEventKind.RunEnded or EngineEventKind.Settings: ReadAll(); break;
            default: return;
        }
        Refresh();
    }

    public void Show(LessonFilter filter) => Choose(_choices with { Lessons = filter });
    public void Show(FileFilter filter) => Choose(_choices with { Files = filter });
    public void ToggleExcluded() => Choose(_choices with { Excluded = !_choices.Excluded });

    /// <summary>The column that sorts already turns the order round.</summary>
    public void Sort(FileSort sort) => Choose(_choices with { Sort = sort, Descending = _choices.Sort == sort && !_choices.Descending });

    public void Fold(CourseFileRow folder)
    {
        if (_choices.Files == FileFilter.All) // a filter shows what it found, in every folder
            Choose(_choices with { Folded = new(_choices.Folded.Contains(folder.Path) ? _choices.Folded.Where(path => path != folder.Path) : _choices.Folded.Append(folder.Path)) });
    }

    public void SignIn() => go(new(ShellPageKind.Settings));

    public void OpenFile(CourseFileRow file) => Show(file, CourseFiles.Opens(file.Path));
    public void Reveal(CourseFileRow file) => Show(file, false);

    public void OpenFolder()
    {
        if (CourseFiles.Find(_source.Settings?.RootPath, _source.Course?.Course.Folder, "") is { } folder) show(Path.TrimEndingDirectorySeparator(folder), false);
    }

    /// <summary>The full path of a file, null for one that is not in the folder of the course.</summary>
    public string? Find(CourseFileRow file) =>
        file.State is CourseMaterialState.Excluded or CourseMaterialState.Trashed ? null : CourseFiles.Find(_source.Settings?.RootPath, _source.Course?.Course.Folder, file.Path);

    private void Show(CourseFileRow file, bool open)
    {
        if (Find(file) is { } path) show(path, open);
    }

    private void Choose(CourseChoices choices)
    {
        _choices = choices;
        Refresh();
    }

    private void ReadAll() => _source = new(Read<CourseModel>(Id), Read<HomeModel>(), Read<TrayModel>(), Read<SettingsModel>());

    private void Refresh()
    {
        if (_draw is null) return;
        var page = builder.Build(_source, _choices);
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
