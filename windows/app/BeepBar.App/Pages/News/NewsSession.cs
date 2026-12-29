using System.Diagnostics;
using System.Text.Json;
using System.Text.RegularExpressions;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>What is on the disk where a file of the news should be.</summary>
internal enum NewsPlace { File, Gone, NoFolder }

/// <summary>The page «Novità» without its controls: reads the engine while the page is open and passes the choices on. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="reveal">Shows a file, given by its full path, in Explorer.</param>
/// <param name="show">Opens a file with the user's app when the flag says so, otherwise marks it in Explorer.</param>
/// <param name="look">Given the courses folder and the full path of a file in it, or null; off the UI thread in the app (<see cref="Look"/>).</param>
/// <param name="doubleClick">How long the second click of a double click can take.</param>
internal sealed class NewsSession(Func<Engine?> engine, NewsBuilder builder, Action<ShellPage> go, Action<string> reveal, Action<string, bool> show,
    Func<string?, string?, Task<NewsPlace>> look, TimeProvider time, TimeSpan doubleClick)
{
    private const string Busy = "NewsBusy", Failed = "couldn_t_carry_out_the_choice_no_file_was_overwr_98dcf7";
    // As the Mac says them (ActivityItemProblem).
    private const string Missing = "it_s_no_longer_where_beepbar_put_it_you_may_have_228011", NoFolder = "the_materials_folder_can_t_be_reached_it_may_be_5d06a4",
        Unchecked = "beepbar_couldn_t_check_this_file_try_again_short_47afa8";
    private static readonly NewsPage.Source Nothing = new(null, null, null, null, null);

    private NewsPage.Source _source = Nothing;
    private Action<NewsPage>? _draw;
    private NewsTab _tab;
    private NewsFilter _filter;
    public NewsTab Tab => _tab;
    public NewsFilter Filter => _filter;
    private string? _problem;
    private NewsPage? _shown;
    /// <summary>The file of the row that was clicked, while the engine reads where it is. <c>Since</c> is the generation of the click.</summary>
    private (long Course, string File, ulong Since)? _opening;
    private int _clicks;
    /// <summary>The last click on an option, or the last time the options moved.</summary>
    private long _touched;

    /// <param name="draw">Gets the page now and whenever it changes, until <see cref="Close"/>.</param>
    public void Open(Action<NewsPage> draw)
    {
        _draw = draw;
        ReadAll();
        Refresh();
    }

    private void ReadAll() => _source = new(Read<NewsModel>(), Read<PendingChoicesModel>(), Read<CoursesModel>(), Read<SettingsModel>(), Read<TrayModel>());

    /// <summary>As on the Mac, the page opens again on everything.</summary>
    public void Close()
    {
        _clicks++;
        StopOpening(); // before the next page names the course it shows
        (_draw, _source, _tab, _filter, _problem, _shown) = (null, Nothing, NewsTab.All, NewsFilter.All, null, null);
    }

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (_draw is null) return;
        var before = _source.Tray;
        var tray = Read<TrayModel>();
        switch (kind)
        {
            // The progress of a sync arrives ten times a second, and is not on this page.
            case EngineEventKind.SyncStatus:
                if (NewsBuilder.IsLocked(before, _source.Choices) == NewsBuilder.IsLocked(tray, _source.Choices) && before?.LastSyncAt == tray?.LastSyncAt) return;
                break;
            case EngineEventKind.RunEnded or EngineEventKind.News or EngineEventKind.Recordings: break;
            case EngineEventKind.PendingChoices:
                _source = _source with { Choices = Read<PendingChoicesModel>() };
                if (_problem == Busy) _problem = null; // what it was busy with may be this
                break;
            case EngineEventKind.Courses:
                _source = _source with { Courses = Read<CoursesModel>() };
                if (_problem == Busy && !IsSyncing(tray)) _problem = null;
                FinishOpening(); // the files of a course are part of its page, and so of Courses
                break;
            // Signing out forgets the news and publishes the account alone.
            case EngineEventKind.Account: ReadAll(); break;
            case EngineEventKind.Settings: ReadAll(); break; // in another language the engine writes other texts
            default: return;
        }
        // The engine makes the news from all of these and has no event for them. One change raises several events: the same
        // generation is the same document, which can be 2 MB.
        if (_source.News is not { } news || tray is null || news.Generation < tray.Generation) _source = _source with { News = Read<NewsModel>() };
        _source = _source with { Tray = tray };
        // The listing waits for a sync to leave the folder: the file would open by itself minutes after the click.
        if (_opening is not null && IsSyncing(tray)) { StopOpening(); _problem = Busy; }
        else if (kind == EngineEventKind.Account) StopOpening();
        Refresh();
    }

    /// <summary>The window came to the front: «today» may be another day by now.</summary>
    public void Activated(bool active)
    {
        IsActive = active;
        if (!active || _draw is null) return;
        if (_source.Choices is null) _source = _source with { Choices = Read<PendingChoicesModel>() }; // could not be read before
        Refresh();
    }

    /// <summary>False while another window has the keyboard, which a redraw must not take.</summary>
    public bool IsActive { get; private set; } = true;

    /// <summary>The engine started after the page opened.</summary>
    public void EngineStarted()
    {
        if (_draw is { } draw) Open(draw);
    }

    public void Show(NewsTab tab)
    {
        _tab = tab;
        Refresh();
    }

    public void SetFilter(NewsFilter filter)
    {
        _filter = filter;
        Refresh();
    }

    public void ShowAll()
    {
        (_tab, _filter) = (NewsTab.All, NewsFilter.All);
        Refresh();
    }

    /// <summary>
    /// Carries out one option of a choice: the only thing on this page that can touch a file, and only for the option that was
    /// clicked. The card stays until the engine says that the choice is settled.
    /// <para>A settled card goes at once and the next one takes its place, with the same options where the pointer is. So the
    /// clicks of one burst count as one, and none counts right after the options moved. The Mac keeps the settled card there,
    /// dead to clicks, while it leaves.</para>
    /// </summary>
    public void Resolve(NewsCard card, int option)
    {
        if (NewsBuilder.IsLocked(_source.Tray, _source.Choices) || engine() is not { } live) return;
        bool sameBurst = time.GetElapsedTime(_touched) < doubleClick;
        _touched = time.GetTimestamp();
        if (sameBurst) return;
        // The file can have changed since the card was drawn, and then the card says something else.
        _source = _source with { Choices = Read<PendingChoicesModel>() };
        if (!builder.Build(_source, NewsTab.Resolve, NewsFilter.All, null).Cards.Contains(card)) { _problem = null; Refresh(); return; }
        int status = live.ResolveChoice(card.Id, option);
        _problem = status switch
        {
            Status.Ok or Status.NotFound => null, // not found: settled meanwhile
            Status.Busy => Busy,
            _ => Failed,
        };
        if (status == Status.NotFound) _source = _source with { Choices = Read<PendingChoicesModel>() };
        Refresh();
    }

    /// <summary>As on the Mac, a lesson plays and a file opens, also of a course that is not synced.</summary>
    public void Open(NewsRow row)
    {
        if (!row.Opens) return;
        _clicks++;
        StopOpening();
        if (_problem is Missing or NoFolder or Unchecked or Busy) _problem = null;
        if (row.LessonId is { } lesson) go(ShellPage.Lesson(lesson, row.CourseId));
        else if (row.FileId is { } file) OpenFile(row.CourseId, file);
        else go(ShellPage.Course(row.CourseId));
        Refresh();
    }

    /// <summary>
    /// The news names a file by its id. Where it is now, after the renames and moves of the student, only a listing
    /// of the course knows: it is asked for as by the course page, and given up as soon as it has answered.
    /// </summary>
    private void OpenFile(long course, string file)
    {
        if (engine() is not { } live) return;
        if (IsSyncing(Read<TrayModel>())) { _problem = Busy; return; }
        ulong since = Read<CourseModel>(course)?.Generation ?? 0;
        int status = live.ShowCourseFiles(course);
        if (status == Status.Ok) _opening = (course, file, since);
        // «State» is also a recovery that blocks the folder: only the disk says whether the folder is there.
        else Tell(status == Status.State ? NoFolder : Unchecked);
    }

    private async void Tell(string problem)
    {
        int click = _clicks;
        if (problem == NoFolder && await look(_source.Settings?.RootPath, null) != NewsPlace.NoFolder) problem = Unchecked;
        if (click != _clicks) return;
        _problem = problem;
        Refresh();
    }

    private async void FinishOpening()
    {
        // An older generation still holds the listing of before the click.
        if (_opening is not var (course, id, since) || Read<CourseModel>(course) is not { } model || model.Generation <= since) return;
        var materials = model.Materials;
        if (materials.IsLoading || !materials.IsLoaded && materials.Problem is null) return;
        StopOpening();
        // A file that the sync names twice has «#2» after its id. The problem of the model is also that of an earlier
        // action of a course page, so it counts only when the file is not in the list.
        var found = model.Files.FirstOrDefault(file => file.Id == id) ?? model.Files.FirstOrDefault(file => file.Id == Regex.Replace(id, "#[0-9]+$", ""));
        if (found is null && materials.Problem is not null) { Tell(Unchecked); return; }
        if (found?.State is CourseMaterialState.Excluded or CourseMaterialState.Trashed) found = null;
        string? root = _source.Settings?.RootPath;
        // Null also for a path that leads out of the folder of the course: for the Mac that file is just not there.
        string? path = found is null ? null : CourseFiles.Find(root, model.Course.Folder, found.Path);
        int click = _clicks;
        var place = await look(root, path); // it may have been deleted since the listing
        if (click != _clicks) return;
        if (place == NewsPlace.File) show(path!, CourseFiles.Opens(found!.Path));
        else
        {
            _problem = place == NewsPlace.NoFolder ? NoFolder : Missing;
            Refresh();
        }
    }

    public static NewsPlace Look(string? root, string? path) =>
        root is not { Length: > 0 } || !Directory.Exists(root) ? NewsPlace.NoFolder : path is not null && File.Exists(path) ? NewsPlace.File : NewsPlace.Gone;

    private static bool IsSyncing(TrayModel? tray) => tray is { CanStop: true } or { ShellState: TrayShellState.Syncing };

    private void StopOpening()
    {
        if (_opening is null) return;
        _opening = null;
        engine()?.ShowCourseFiles(0);
    }

    public void Reveal(NewsCard card)
    {
        if (_source.Settings?.RootPath is not { Length: > 0 } folder) return;
        string root = Path.GetFullPath(folder);
        if (!Path.EndsInDirectorySeparator(root)) root += Path.DirectorySeparatorChar; // the root of a drive has one already
        string file = Path.GetFullPath(Path.Combine(root, card.Path));
        if (file.StartsWith(root, StringComparison.OrdinalIgnoreCase)) reveal(file);
    }

    private void Refresh()
    {
        if (_draw is null) return;
        var (before, page) = (_shown, builder.Build(_source, _tab, _filter, _problem));
        _shown = page;
        _draw(page);
        // After the drawing, which can take longer than a double click. Another list can scroll the cards too.
        if (before is null || before.Problem != page.Problem || !before.Cards.SequenceEqual(page.Cards) || !before.Lines.SequenceEqual(page.Lines)) _touched = time.GetTimestamp();
    }

    private T? Read<T>(long argument = 0) where T : class, IReadModel
    {
        try { return engine()?.Read<T>(argument, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
