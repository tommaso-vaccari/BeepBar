using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>Home without its controls: reads the engine while the page is open and passes the clicks on. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
/// <param name="show">Opens a file, given by its full path, or shows it in Explorer.</param>
/// <param name="perform">Does what the button of a notice says, as in the tray panel.</param>
/// <param name="make">Makes a page away from the UI thread (#858).</param>
internal sealed class HomeSession(Func<Engine?> engine, HomeBuilder builder, Action<ShellPage> go, Action<string, bool> show, Action<PanelCommand> perform, LessonClicks? clicks = null, Func<Func<HomePage>, Task<HomePage>>? make = null)
{
    private static readonly HomePage.Source Nothing = new(null, null, null, null, null);

    private HomePage.Source _source = Nothing;
    private Action<HomePage>? _draw;
    private HomePage? _shown;
    private HomeToast? _toast;
    /// <summary>The lesson that was marked last, which can be taken back.</summary>
    private string? _marked;
    /// <summary>A page is being made, and since then something changed.</summary>
    private bool _isMaking, _isStale;
    private bool _isVisible = true;
    /// <summary>What the engine knows.</summary>
    private bool _told;
    /// <summary>For whom the lessons were asked, and every course that was loading then; null until they were.</summary>
    private (long? Account, HashSet<long> Loading)? _lessonsAsked;

    /// <summary>What is on screen.</summary>
    public HomePage? Page => _shown;

    public HomeLayout Layout
    {
        get;
        set
        {
            if (field == value) return;
            field = value;
            Refresh();
        }
    }

    /// <param name="draw">Gets the page now and whenever it changes, until <see cref="Close"/>.</param>
    public void Open(Action<HomePage> draw)
    {
        (_draw, _shown, _lessonsAsked) = (draw, null, null);
        Tell(_isVisible);
        ReadAll();
        AskForLessons();
        _isStale = true;
        Draw(builder.Build(_source, Layout)); // here: there is nothing else to show meanwhile
    }

    /// <summary>False while the window is minimised: the engine then reads no files for the page.</summary>
    public void Visible(bool visible)
    {
        _isVisible = visible;
        Tell(visible && _draw is not null);
        AskForLessons(); // what came up while nobody was looking
    }

    private void Tell(bool shown)
    {
        if (shown != _told && engine()?.ShowHome(shown) is not null) _told = shown;
    }

    public void Close()
    {
        Tell(false);
        (_draw, _source, _shown, _toast, _marked, _lessonsAsked) = (null, Nothing, null, null, null, null);
    }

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
            case EngineEventKind.Account or EngineEventKind.Courses or EngineEventKind.News or EngineEventKind.PendingChoices or EngineEventKind.RunEnded or EngineEventKind.Settings or EngineEventKind.Recordings: ReadAll(); AskForLessons(); break;
            default: return;
        }
        Refresh();
    }

    /// <summary>What «Parti da qui» does.</summary>
    public void Start(HomeGo go)
    {
        if (go.Kind == HomeGoKind.Files) OpenNews();
        else if (go.LessonId is { } lesson) Play(lesson, go.CourseId);
    }

    public void Play(HomeCard card)
    {
        if (card.Next is { } next) Play(next.LessonId, card.Id);
    }

    public void Play(HomeLessonRow lesson) => Play(lesson.Id, lesson.CourseId);

    public void Play(string lesson, long course)
    {
        if (_source.Home?.Cards.FirstOrDefault(card => card.CourseId == course) is { } card && PanelModelBuilder.NeedsSignIn(card, _source.Tray)) engine()?.SignInToRecordings();
        else go(ShellPage.Lesson(lesson, course));
    }

    /// <summary>«In aula»: the latest lesson of the course was seen there.</summary>
    public void Mark(HomeCard card, PointerSpot? at)
    {
        if (card.MarkTarget is { } id && _source.Home?.Cards.FirstOrDefault(item => item.CourseId == card.Id)?.Lessons.FirstOrDefault(lesson => lesson.Id == id) is { } lesson && clicks?.Counts(id, at) != false) Mark(id, builder.Marked(lesson));
    }

    public void Tick(HomeLessonRow lesson, PointerSpot? at)
    {
        if (lesson.CanCheck && clicks?.Counts(lesson.Id, at) != false) Mark(lesson.Id, builder.Marked(lesson));
    }

    /// <summary>The box of a lesson that stays where it is when it is done.</summary>
    public void Toggle(HomeLesson lesson)
    {
        if (!lesson.CheckboxEnabled) return;
        if (!lesson.IsDone) { Mark(lesson.Id, builder.Marked(lesson)); return; }
        bool taken = engine()?.SetLessonDone(lesson.Id, false, leavesWatchlist: false) == Status.Ok;
        (_marked, _toast) = (null, taken ? null : builder.Refused);
        DrawToast();
    }

    private void Mark(string lesson, HomeToast done)
    {
        bool taken = engine()?.SetLessonDone(lesson, true, leavesWatchlist: false) == Status.Ok;
        (_marked, _toast) = taken ? (lesson, done) : (null, builder.Refused);
        DrawToast();
    }

    /// <summary>The Watchlist button of the Mac's row, here an item of its menu (#933).</summary>
    public void Watch(HomeLessonRow lesson)
    {
        if (engine() is not { } running || running.SetLessonWatchlisted(lesson.Id, lesson.CourseId, !lesson.InWatchlist) == Status.Ok) return;
        (_marked, _toast) = (null, builder.WatchlistRefused);
        DrawToast();
    }

    public void Undo()
    {
        if (_marked is { } lesson) engine()?.SetLessonDone(lesson, false, leavesWatchlist: false);
        HideToast();
    }

    public void HideToast()
    {
        (_marked, _toast) = (null, null);
        DrawToast();
    }

    public void OpenCourse(long id) => go(ShellPage.Course(id));
    public void OpenNews() => go(new(ShellPageKind.News));
    public void OpenWatchlist() => go(new(ShellPageKind.Watchlist));

    public void Act(HomeNotice notice)
    {
        if (notice.Action is not null) perform(notice.Command);
    }

    public void OpenFile(HomeFileRow file) => Show(file, CourseFiles.Opens(file.Path));
    public void Reveal(HomeFileRow file) => Show(file, false);

    private void Show(HomeFileRow file, bool open)
    {
        if (PathOf(file) is { } path) show(path, open);
    }

    /// <summary>The full path of a file, null for one that is not in the folder of its course.</summary>
    public string? PathOf(HomeFileRow file) =>
        CourseFiles.Find(_source.Settings?.RootPath, _source.Courses?.Courses.FirstOrDefault(course => course.Id == file.CourseId)?.Folder, file.Path);

    /// <summary>
    /// The engine reads the lists of the lessons only when a page asks, also the ones it has saved: without this a course
    /// says «loading» until the next sync (#925). As the Mac's Home: when the page opens, then only for a course that
    /// starts loading, another account, or the archive being reachable again. Never on every event: asking again queues
    /// the lists that have not arrived. The engine skips the fresh ones and opens no window.
    /// </summary>
    private void AskForLessons()
    {
        // Off, signing in or waiting for the sign-in: nothing to ask, and all of it again once that is over.
        if (_source.Settings?.Recordings.Access != SettingsRecordingsAccess.Ready) { _lessonsAsked = null; return; }
        if (_draw is null || !_isVisible) return;
        long? account = _source.Account?.UserId;
        var loading = (_source.Home?.Cards ?? []).Where(card => card.LessonsState == HomeCardsItemLessonsState.Loading).Select(card => card.CourseId).ToHashSet();
        if (_lessonsAsked is { } asked && asked.Account == account)
        {
            if (loading.IsSubsetOf(asked.Loading)) return;
            loading.UnionWith(asked.Loading);
        }
        if (engine()?.RefreshRecordings(0, force: false) == Status.Ok) _lessonsAsked = (account, loading);
    }

    private void ReadAll() => _source = new(Read<HomeModel>(), Read<TrayModel>(), Read<CoursesModel>(), Read<SettingsModel>(), Read<AccountModel>());

    /// <summary>One page at a time: what changes meanwhile asks for one more, and the old one is not drawn.</summary>
    private async void Refresh()
    {
        _isStale = true;
        if (_isMaking) return;
        _isMaking = true;
        try
        {
            while (_isStale && _draw is not null)
            {
                _isStale = false;
                var (source, layout) = (_source, Layout);
                var page = await (make ?? Task.Run)(() => builder.Build(source, layout));
                if (!_isStale && _draw is not null) Draw(page);
            }
        }
        finally { _isMaking = false; }
    }

    private void DrawToast()
    {
        if (_shown is { } page) Draw(page);
    }

    private void Draw(HomePage page)
    {
        page = page with { Toast = _toast };
        if (_draw is null || page == _shown) return;
        _shown = page;
        _draw(page);
    }

    private T? Read<T>(long argument = 0) where T : class, IReadModel
    {
        try { return engine()?.Read<T>(argument, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
