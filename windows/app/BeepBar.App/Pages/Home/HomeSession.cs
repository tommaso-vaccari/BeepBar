using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>Home without its controls: reads the engine while the page is open and passes the clicks on. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="show">Opens a file, given by its full path, or shows it in Explorer.</param>
internal sealed class HomeSession(Func<Engine?> engine, HomeBuilder builder, Action<ShellPage> go, Action<string, bool> show)
{
    private static readonly HomePage.Source Nothing = new(null, null, null, null, null, new Dictionary<long, CourseModel>());

    private HomePage.Source _source = Nothing;
    private Action<HomePage>? _draw;
    private HomePage? _shown;

    /// <param name="draw">Gets the page now and whenever it changes, until <see cref="Close"/>.</param>
    public void Open(Action<HomePage> draw)
    {
        (_draw, _shown) = (draw, null);
        ReadAll();
        Refresh();
    }

    public void Close() => (_draw, _source, _shown) = (null, Nothing, null);

    /// <summary>The engine started after the page opened.</summary>
    public void EngineStarted()
    {
        if (_draw is { } draw) Open(draw);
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

    // Until the engine can play and mark a lesson for this app (#617 to #619), both open its course, as in the panel.
    public void Play(HomeCard card)
    {
        if (card.Next is { NeedsSignIn: true }) go(new(ShellPageKind.Settings));
        else OpenCourse(card.Id);
    }

    public void OpenCourse(long id) => go(ShellPage.Course(id));
    public void OpenNews() => go(new(ShellPageKind.News));
    public void OpenWatchlist() => go(new(ShellPageKind.Watchlist));

    public void Act(HomeNotice notice)
    {
        if (notice.Action is not null) go(new(ShellPageKind.Settings));
    }

    public void OpenFile(HomeFileRow file) => Show(file, CourseFiles.Opens(file.Path));
    public void Reveal(HomeFileRow file) => Show(file, false);

    private void Show(HomeFileRow file, bool open)
    {
        if (CourseFiles.Find(_source.Settings?.RootPath, _source.Courses?.Courses.FirstOrDefault(course => course.Id == file.CourseId)?.Folder, file.Path) is { } path) show(path, open);
    }

    private void ReadAll()
    {
        var home = Read<HomeModel>();
        var courses = new Dictionary<long, CourseModel>();
        foreach (var card in home?.Cards ?? [])
            if (card.NextLessonId is not null && Read<CourseModel>(card.CourseId) is { } course) courses[card.CourseId] = course;
        _source = new(home, Read<TrayModel>(), Read<CoursesModel>(), Read<SettingsModel>(), Read<AccountModel>(), courses);
    }

    private void Refresh()
    {
        if (_draw is null) return;
        var page = builder.Build(_source);
        if (page == _shown) return;
        _shown = page;
        _draw(page);
    }

    private T? Read<T>(long argument = 0) where T : class, IReadModel
    {
        try { return engine()?.Read<T>(argument, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
